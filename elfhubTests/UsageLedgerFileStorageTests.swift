//
//  UsageLedgerFileStorageTests.swift
//  elfhubTests
//
//  The usage files survive a newer build and an unreadable file: an entry this build can't read is written back
//  exactly as stored, a file that isn't usage (or has a newer version) is copied aside before anything is written,
//  nothing is written when that copy fails, and the months such usage may belong to are reported as unknown.
//  Every ledger here reads a throwaway folder, never the real usage files.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct UsageLedgerFileStorageTests {

    // MARK: Fixtures

    private let gpt54 = ProviderConfiguration(
        kind: .openAICompatible, displayName: "gpt-5.4", baseURL: "https://api.openai.com/v1", model: "gpt-5.4",
        supportsVision: true, presetIdentifier: "openai"
    )

    private static let readableModelEntryJSON = """
        {"day":"2026-12-03","providerIdentity":"openAI","modelIdentifier":"gpt-5.4","modelName":"gpt-5.4","category":"chat",\
        "pricingSource":"priceList","totals":{"requests":1,"requestsWithoutTokenCounts":0,"inputTokens":1000,"cacheWriteTokens":0,\
        "cacheReadTokens":0,"outputTokens":100,"webSearches":0,"costInDollars":0.004}}
        """

    /// A category this build doesn't have, and a field it has never heard of.
    private static let newerCategoryModelEntryJSON = """
        {"day":"2026-12-04","providerIdentity":"openAI","modelIdentifier":"gpt-5.4","modelName":"gpt-5.4","category":"translation",\
        "pricingSource":"priceList","totals":{"requests":2,"requestsWithoutTokenCounts":0,"inputTokens":2000,"cacheWriteTokens":0,\
        "cacheReadTokens":0,"outputTokens":200,"webSearches":0,"costInDollars":0.008},"futureField":1}
        """

    private static let newerPricingSourceModelEntryJSON = """
        {"day":"2026-10-04","providerIdentity":"openAI","modelIdentifier":"gpt-5.4","modelName":"gpt-5.4","category":"chat",\
        "pricingSource":"subscription","totals":{"requests":1,"requestsWithoutTokenCounts":0,"inputTokens":500,"cacheWriteTokens":0,\
        "cacheReadTokens":0,"outputTokens":50,"webSearches":0,"costInDollars":0}}
        """

    /// No day at all, so it could belong to any month.
    private static let undatedModelEntryJSON = """
        {"providerIdentity":"openAI","modelIdentifier":"gpt-5.4","category":"translation"}
        """

    private static let readableSpeechEntryJSON = """
        {"day":"2026-12-03","layer":"voice","providerIdentity":"openAI","modelIdentifier":"tts-1","pricingSource":"priceList",\
        "totals":{"sends":1,"audioSeconds":0,"characters":1000,"costInDollars":0.015}}
        """

    /// A layer this build doesn't have.
    private static let newerLayerSpeechEntryJSON = """
        {"day":"2026-12-05","layer":"music","providerIdentity":"elevenLabs","modelIdentifier":"music-v1","pricingSource":"priceList",\
        "totals":{"sends":1,"audioSeconds":30,"characters":0,"costInDollars":0.1}}
        """

    private static func usageFileJSON(version: Int, entries: [String]) -> String {
        "{\"version\":\(version),\"entries\":[\(entries.joined(separator: ","))]}"
    }

    private static let failingSetAsideCopier: (URL, URL) throws -> Void = { _, _ in
        throw CocoaError(.fileWriteNoPermission)
    }

    private var today: String { LanguageModelUsageLedger.dayString(for: Date()) }
    private var thisMonth: String { SpendLimitMonth.monthKey(for: Date(), calendar: .current) }
    private let monthNoUsageBelongsTo = "1999-01"

    // MARK: Helpers

    private func makeThrowawayFolder() throws -> URL {
        let folderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-tests-usage-file-storage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        return folderURL
    }

    /// A model ledger opened on a throwaway folder whose v2 file already holds `fileJSON`.
    private func ledgerReading(
        _ fileJSON: String,
        setAsideCopier: @escaping (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
    ) throws -> (LanguageModelUsageLedger, URL) {
        let folderURL = try makeThrowawayFolder()
        try Data(fileJSON.utf8).write(to: folderURL.appendingPathComponent(LanguageModelUsageLedger.storageFileName))
        let ledger = LanguageModelUsageLedger(
            storageDirectoryURL: folderURL,
            savedConfigurationsForMigration: { [] },
            setAsideCopier: setAsideCopier
        )
        return (ledger, folderURL)
    }

    /// A speech ledger opened on a throwaway folder whose file already holds `fileJSON`.
    private func speechLedgerReading(
        _ fileJSON: String,
        setAsideCopier: @escaping (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
    ) throws -> (SpeechServiceUsageLedger, URL) {
        let folderURL = try makeThrowawayFolder()
        try Data(fileJSON.utf8).write(to: folderURL.appendingPathComponent(SpeechServiceUsageLedger.storageFileName))
        return (SpeechServiceUsageLedger(storageDirectoryURL: folderURL, setAsideCopier: setAsideCopier), folderURL)
    }

    private func reopenedLedger(in folderURL: URL) -> LanguageModelUsageLedger {
        LanguageModelUsageLedger(storageDirectoryURL: folderURL, savedConfigurationsForMigration: { [] })
    }

    /// The entries a saved usage file holds (the model ledger's unless `fileName` says otherwise), each as the object
    /// JSONSerialization reads, so an entry written back is compared value for value with what was stored.
    private func savedEntryObjects(in folderURL: URL, fileName: String? = nil) throws -> [NSDictionary] {
        let savedFileName = fileName ?? LanguageModelUsageLedger.storageFileName
        let savedData = try Data(contentsOf: folderURL.appendingPathComponent(savedFileName))
        let savedFileObject = try #require(try JSONSerialization.jsonObject(with: savedData) as? [String: Any])
        return try #require(savedFileObject["entries"] as? [NSDictionary])
    }

    private func jsonObject(_ json: String) throws -> NSDictionary {
        try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary)
    }

    private func setAsideFileURL(in folderURL: URL, forFileNamed fileName: String, day: String) -> URL {
        folderURL.appendingPathComponent(UsageLedgerFileStorage.setAsideFileName(for: fileName, day: day))
    }

    private func recordOneChatRequest(into ledger: LanguageModelUsageLedger, date: Date = Date()) {
        ledger.record(usage: LanguageModelUsage(inputTokens: 1_000), webSearchCount: 0, configuration: gpt54, category: .chat, date: date)
    }

    private func openAIVoiceReport() throws -> SpeechServiceUsageReport {
        let openAIVoice = try #require(SpeechServiceUsageTarget.voiceEndpoint(baseURL: "https://api.openai.com/v1", modelName: "tts-1"))
        return openAIVoice.report(characters: 400)
    }

    // MARK: Entries a newer build wrote

    @Test func anEntryANewerBuildWroteIsKeptExactlyAsStored() throws {
        let (ledger, folderURL) = try ledgerReading(Self.usageFileJSON(
            version: 2, entries: [Self.readableModelEntryJSON, Self.newerCategoryModelEntryJSON]
        ))
        #expect(ledger.entries.count == 1)

        recordOneChatRequest(into: ledger, date: localNoon(year: 2026, month: 12, day: 10))
        ledger.saveNow()

        let savedEntries = try savedEntryObjects(in: folderURL)
        #expect(savedEntries.count == 3)
        // Value for value as it was stored, "futureField" included.
        #expect(savedEntries.contains(try jsonObject(Self.newerCategoryModelEntryJSON)))
        #expect(savedEntries.contains(try jsonObject(Self.readableModelEntryJSON)))
        #expect(ledger.hasUnreadableUsage(inMonthKey: "2026-12"))
        #expect(!ledger.hasUnreadableUsage(inMonthKey: "2026-11"))

        // Read again, it's still kept and still marks its month; a readable file is never set aside.
        let ledgerReadAgain = reopenedLedger(in: folderURL)
        #expect(ledgerReadAgain.entries.count == 2)
        #expect(ledgerReadAgain.hasUnreadableUsage(inMonthKey: "2026-12"))
        #expect(UsageLedgerFileStorage.setAsideDays(in: folderURL, forFileNamed: LanguageModelUsageLedger.storageFileName).isEmpty)
    }

    @Test func anUnknownPricingSourceKeepsItsEntry() throws {
        let (ledger, folderURL) = try ledgerReading(Self.usageFileJSON(
            version: 2, entries: [Self.readableModelEntryJSON, Self.newerPricingSourceModelEntryJSON]
        ))
        #expect(ledger.entries.count == 1)

        recordOneChatRequest(into: ledger, date: localNoon(year: 2026, month: 12, day: 10))
        ledger.saveNow()

        let savedEntries = try savedEntryObjects(in: folderURL)
        #expect(savedEntries.count == 3)
        #expect(savedEntries.contains(try jsonObject(Self.newerPricingSourceModelEntryJSON)))
        #expect(ledger.hasUnreadableUsage(inMonthKey: "2026-10"))
        #expect(!ledger.hasUnreadableUsage(inMonthKey: "2026-12"))
    }

    @Test func aSpeechEntryWithANewLayerIsKept() throws {
        let (speechLedger, folderURL) = try speechLedgerReading(Self.usageFileJSON(
            version: 1, entries: [Self.readableSpeechEntryJSON, Self.newerLayerSpeechEntryJSON]
        ))
        #expect(speechLedger.entries.count == 1)

        speechLedger.record(try openAIVoiceReport(), date: localNoon(year: 2026, month: 12, day: 10))
        speechLedger.saveNow()

        let savedEntries = try savedEntryObjects(in: folderURL, fileName: SpeechServiceUsageLedger.storageFileName)
        #expect(savedEntries.count == 3)
        #expect(savedEntries.contains(try jsonObject(Self.newerLayerSpeechEntryJSON)))
        #expect(savedEntries.contains(try jsonObject(Self.readableSpeechEntryJSON)))
        #expect(speechLedger.hasUnreadableUsage(inMonthKey: "2026-12"))
        #expect(!speechLedger.hasUnreadableUsage(inMonthKey: "2026-11"))

        let speechLedgerReadAgain = SpeechServiceUsageLedger(storageDirectoryURL: folderURL)
        #expect(speechLedgerReadAgain.entries.count == 2)
        #expect(speechLedgerReadAgain.hasUnreadableUsage(inMonthKey: "2026-12"))
    }

    @Test func anUndatedUnreadableEntryMakesEveryMonthUnknown() throws {
        let (ledger, folderURL) = try ledgerReading(Self.usageFileJSON(
            version: 2, entries: [Self.readableModelEntryJSON, Self.undatedModelEntryJSON]
        ))
        #expect(ledger.hasUnreadableUsage(inMonthKey: thisMonth))
        #expect(ledger.hasUnreadableUsage(inMonthKey: monthNoUsageBelongsTo))

        ledger.saveNow()
        #expect(try savedEntryObjects(in: folderURL).contains(try jsonObject(Self.undatedModelEntryJSON)))
    }

    @Test func entriesThatAreNotObjectsAreKeptToo() throws {
        let fileData = Data(#"{"version":1,"entries":[5,"x",{"day":"2026-12-02","layer":"music"}]}"#.utf8)
        let readResult = UsageLedgerFileStorage.read(fileData, entryType: SpeechServiceUsageEntry.self, highestKnownVersion: 1)
        #expect(!readResult.isWholeFileUnreadable)
        #expect(readResult.readableEntries.isEmpty)
        #expect(readResult.unreadableEntryData.count == 3)
        #expect(readResult.unreadableEntryDays == [nil, nil, "2026-12-02"])

        let writtenData = try UsageLedgerFileStorage.fileData(
            version: 1,
            readableEntries: [SpeechServiceUsageEntry](),
            keepingUnreadableEntries: readResult.unreadableEntryData
        )
        let writtenFileObject = try #require(try JSONSerialization.jsonObject(with: writtenData) as? NSDictionary)
        let originalFileObject = try #require(try JSONSerialization.jsonObject(with: fileData) as? NSDictionary)
        #expect(writtenFileObject == originalFileObject)
    }

    @Test func aReadableFileRoundTripsUnchanged() throws {
        let (ledger, folderURL) = try ledgerReading(Self.usageFileJSON(version: 2, entries: [Self.readableModelEntryJSON]))
        #expect(ledger.entries.count == 1)

        ledger.saveNow()

        #expect(try savedEntryObjects(in: folderURL) == [try jsonObject(Self.readableModelEntryJSON)])
        #expect(UsageLedgerFileStorage.setAsideDays(in: folderURL, forFileNamed: LanguageModelUsageLedger.storageFileName).isEmpty)
        #expect(!ledger.hasUnreadableUsage(inMonthKey: "2026-12"))
        #expect(!ledger.hasUnreadableUsage(inMonthKey: thisMonth))
        #expect(!ledger.isSavingSuspended)
    }

    // MARK: Files this build can't read

    @Test func onlyAUsageFileOfAKnownVersionIsRead() {
        let unreadableFiles = [
            "not json",
            "",
            "[]",
            #"{"version":2}"#,
            #"{"entries":[]}"#,
            #"{"version":"2","entries":[]}"#,
            #"{"version":2,"entries":{}}"#,
            #"{"version":3,"entries":[]}"#,
        ]
        for unreadableFile in unreadableFiles {
            let readResult = UsageLedgerFileStorage.read(
                Data(unreadableFile.utf8), entryType: LanguageModelUsageEntry.self, highestKnownVersion: 2
            )
            #expect(readResult.isWholeFileUnreadable, "\(unreadableFile)")
        }
        let readableResult = UsageLedgerFileStorage.read(
            Data(#"{"version":2,"entries":[]}"#.utf8), entryType: LanguageModelUsageEntry.self, highestKnownVersion: 2
        )
        #expect(!readableResult.isWholeFileUnreadable)
    }

    @Test func aFileThatIsNotUsageIsSetAsideBeforeTheFirstSave() throws {
        let (ledger, folderURL) = try ledgerReading("not json")
        let setAsideURL = setAsideFileURL(in: folderURL, forFileNamed: LanguageModelUsageLedger.storageFileName, day: today)
        #expect(setAsideURL.lastPathComponent == "language-model-usage-v2.unreadable-\(today).json")
        // Copied as soon as the ledger found it, so no save — debounced or immediate — can come first.
        #expect(try Data(contentsOf: setAsideURL) == Data("not json".utf8))
        #expect(ledger.entries.isEmpty)
        #expect(!ledger.isSavingSuspended)

        recordOneChatRequest(into: ledger)
        ledger.saveNow()

        #expect(try Data(contentsOf: setAsideURL) == Data("not json".utf8))
        let ledgerReadAgain = reopenedLedger(in: folderURL)
        #expect(ledgerReadAgain.entries.count == 1)
        #expect(ledgerReadAgain.entries == ledger.entries)
        #expect(ledger.hasUnreadableUsage(inMonthKey: thisMonth))
        #expect(ledgerReadAgain.hasUnreadableUsage(inMonthKey: thisMonth))
        #expect(!ledger.hasUnreadableUsage(inMonthKey: monthNoUsageBelongsTo))
    }

    @Test func aNewerFileVersionIsSetAside() throws {
        let newerVersionFileJSON = #"{"version":3,"entries":[]}"#
        let (ledger, folderURL) = try ledgerReading(newerVersionFileJSON)
        let setAsideURL = setAsideFileURL(in: folderURL, forFileNamed: LanguageModelUsageLedger.storageFileName, day: today)
        #expect(try Data(contentsOf: setAsideURL) == Data(newerVersionFileJSON.utf8))
        #expect(ledger.entries.isEmpty)
        #expect(ledger.hasUnreadableUsage(inMonthKey: thisMonth))
    }

    @Test func aSpeechFileThatIsNotUsageOrNewerIsSetAside() throws {
        for unreadableFileJSON in ["not json", #"{"version":2,"entries":[]}"#] {
            let (speechLedger, folderURL) = try speechLedgerReading(unreadableFileJSON)
            let setAsideURL = setAsideFileURL(in: folderURL, forFileNamed: SpeechServiceUsageLedger.storageFileName, day: today)
            #expect(setAsideURL.lastPathComponent == "speech-usage.unreadable-\(today).json")
            #expect(try Data(contentsOf: setAsideURL) == Data(unreadableFileJSON.utf8))

            speechLedger.record(try openAIVoiceReport())
            speechLedger.saveNow()

            #expect(try Data(contentsOf: setAsideURL) == Data(unreadableFileJSON.utf8))
            #expect(SpeechServiceUsageLedger(storageDirectoryURL: folderURL).entries.count == 1)
            #expect(speechLedger.hasUnreadableUsage(inMonthKey: thisMonth))
        }
    }

    @Test func whenTheCopyFailsTheFileIsNeverWritten() throws {
        let (ledger, folderURL) = try ledgerReading("not json", setAsideCopier: Self.failingSetAsideCopier)
        #expect(ledger.isSavingSuspended)

        recordOneChatRequest(into: ledger)
        ledger.saveNow()

        let storageFileURL = folderURL.appendingPathComponent(LanguageModelUsageLedger.storageFileName)
        #expect(try Data(contentsOf: storageFileURL) == Data("not json".utf8))
        #expect(UsageLedgerFileStorage.setAsideDays(in: folderURL, forFileNamed: LanguageModelUsageLedger.storageFileName).isEmpty)
        // Nobody knows which months that file held.
        #expect(ledger.hasUnreadableUsage(inMonthKey: thisMonth))
        #expect(ledger.hasUnreadableUsage(inMonthKey: monthNoUsageBelongsTo))
    }

    @Test func whenTheSpeechCopyFailsItsFileIsNeverWritten() throws {
        let (speechLedger, folderURL) = try speechLedgerReading("not json", setAsideCopier: Self.failingSetAsideCopier)
        #expect(speechLedger.isSavingSuspended)

        speechLedger.record(try openAIVoiceReport())
        speechLedger.saveNow()

        let storageFileURL = folderURL.appendingPathComponent(SpeechServiceUsageLedger.storageFileName)
        #expect(try Data(contentsOf: storageFileURL) == Data("not json".utf8))
        #expect(speechLedger.hasUnreadableUsage(inMonthKey: monthNoUsageBelongsTo))
    }

    @Test func aSetAsideCopyAlreadyMadeTodayIsNeitherOverwrittenNorLost() throws {
        // The same file found again (a launch that saved nothing since): the copy already there is enough.
        let (sameFileLedger, sameFileFolderURL) = try ledgerReading("not json")
        let sameFileLedgerReadAgain = reopenedLedger(in: sameFileFolderURL)
        #expect(!sameFileLedger.isSavingSuspended)
        #expect(!sameFileLedgerReadAgain.isSavingSuspended)
        #expect(sameFileLedgerReadAgain.hasUnreadableUsage(inMonthKey: thisMonth))

        // A different file under today's name: neither copy may be lost, so the ledger writes nothing.
        let newerVersionFileJSON = #"{"version":3,"entries":[]}"#
        let (_, folderURL) = try ledgerReading("not json")
        let storageFileURL = folderURL.appendingPathComponent(LanguageModelUsageLedger.storageFileName)
        try Data(newerVersionFileJSON.utf8).write(to: storageFileURL)
        let ledgerFindingADifferentFile = reopenedLedger(in: folderURL)
        #expect(ledgerFindingADifferentFile.isSavingSuspended)

        recordOneChatRequest(into: ledgerFindingADifferentFile)
        ledgerFindingADifferentFile.saveNow()

        let setAsideURL = setAsideFileURL(in: folderURL, forFileNamed: LanguageModelUsageLedger.storageFileName, day: today)
        #expect(try Data(contentsOf: setAsideURL) == Data("not json".utf8))
        #expect(try Data(contentsOf: storageFileURL) == Data(newerVersionFileJSON.utf8))
    }

    // MARK: The version 1 file

    @Test func anUnreadableVersion1FileIsSetAsideAndMarksItsMonth() throws {
        let folderURL = try makeThrowawayFolder()
        let version1FileURL = folderURL.appendingPathComponent(LanguageModelUsageLedger.version1StorageFileName)
        try Data("garbage".utf8).write(to: version1FileURL)

        let ledger = reopenedLedger(in: folderURL)

        let setAsideURL = setAsideFileURL(in: folderURL, forFileNamed: LanguageModelUsageLedger.version1StorageFileName, day: today)
        #expect(setAsideURL.lastPathComponent == "language-model-usage.unreadable-\(today).json")
        #expect(try Data(contentsOf: setAsideURL) == Data("garbage".utf8))
        #expect(!FileManager.default.fileExists(atPath: version1FileURL.path))
        #expect(ledger.entries.isEmpty)
        #expect(!ledger.isSavingSuspended)
        #expect(ledger.hasUnreadableUsage(inMonthKey: thisMonth))
        #expect(!ledger.hasUnreadableUsage(inMonthKey: monthNoUsageBelongsTo))
    }

    @Test func whenAVersion1CopyFailsTheOldFileStaysAndNothingIsWritten() throws {
        let folderURL = try makeThrowawayFolder()
        let version1FileURL = folderURL.appendingPathComponent(LanguageModelUsageLedger.version1StorageFileName)
        try Data("garbage".utf8).write(to: version1FileURL)

        let ledger = LanguageModelUsageLedger(
            storageDirectoryURL: folderURL,
            savedConfigurationsForMigration: { [] },
            setAsideCopier: Self.failingSetAsideCopier
        )
        recordOneChatRequest(into: ledger)
        ledger.saveNow()

        #expect(try Data(contentsOf: version1FileURL) == Data("garbage".utf8))
        // No v2 file either, so the next launch tries again rather than reading past the old file.
        #expect(!FileManager.default.fileExists(atPath: folderURL.appendingPathComponent(LanguageModelUsageLedger.storageFileName).path))
        #expect(ledger.hasUnreadableUsage(inMonthKey: monthNoUsageBelongsTo))
    }

    // MARK: Reset

    @Test func resetUsageRemovesSetAsideCopiesAndUnreadableEntries() throws {
        let (ledger, folderURL) = try ledgerReading("not json")
        recordOneChatRequest(into: ledger)
        ledger.saveNow()
        #expect(ledger.hasUnreadableUsage(inMonthKey: thisMonth))

        ledger.resetUsage()

        #expect(UsageLedgerFileStorage.setAsideDays(in: folderURL, forFileNamed: LanguageModelUsageLedger.storageFileName).isEmpty)
        #expect(!ledger.hasUnreadableUsage(inMonthKey: thisMonth))
        #expect(!reopenedLedger(in: folderURL).hasUnreadableUsage(inMonthKey: thisMonth))

        // Unreadable entries go too, and aren't written back by the next save.
        let (entryLedger, entryFolderURL) = try ledgerReading(Self.usageFileJSON(version: 2, entries: [Self.undatedModelEntryJSON]))
        #expect(entryLedger.hasUnreadableUsage(inMonthKey: thisMonth))
        entryLedger.resetUsage()
        #expect(!entryLedger.hasUnreadableUsage(inMonthKey: thisMonth))
        recordOneChatRequest(into: entryLedger)
        entryLedger.saveNow()
        #expect(try savedEntryObjects(in: entryFolderURL).count == 1)

        // The version 1 file's set-aside copies and the speech ledger's go the same way.
        let version1FolderURL = try makeThrowawayFolder()
        try Data("garbage".utf8).write(to: version1FolderURL.appendingPathComponent(LanguageModelUsageLedger.version1StorageFileName))
        let version1Ledger = reopenedLedger(in: version1FolderURL)
        version1Ledger.resetUsage()
        #expect(UsageLedgerFileStorage.setAsideDays(
            in: version1FolderURL, forFileNamed: LanguageModelUsageLedger.version1StorageFileName
        ).isEmpty)
        #expect(!version1Ledger.hasUnreadableUsage(inMonthKey: thisMonth))

        let (speechLedger, speechFolderURL) = try speechLedgerReading(Self.usageFileJSON(
            version: 1, entries: [Self.newerLayerSpeechEntryJSON]
        ))
        let novemberSetAsideURL = setAsideFileURL(
            in: speechFolderURL, forFileNamed: SpeechServiceUsageLedger.storageFileName, day: "2026-11-02"
        )
        try Data("old".utf8).write(to: novemberSetAsideURL)
        #expect(speechLedger.hasUnreadableUsage(inMonthKey: "2026-11"))
        speechLedger.resetUsage()
        #expect(UsageLedgerFileStorage.setAsideDays(in: speechFolderURL, forFileNamed: SpeechServiceUsageLedger.storageFileName).isEmpty)
        #expect(!speechLedger.hasUnreadableUsage(inMonthKey: "2026-11"))
        #expect(!speechLedger.hasUnreadableUsage(inMonthKey: "2026-12"))
    }

    @Test func resetUsageLiftsASuspension() throws {
        let (ledger, folderURL) = try ledgerReading("not json", setAsideCopier: Self.failingSetAsideCopier)
        #expect(ledger.isSavingSuspended)

        ledger.resetUsage()

        #expect(!ledger.isSavingSuspended)
        #expect(!ledger.hasUnreadableUsage(inMonthKey: thisMonth))
        recordOneChatRequest(into: ledger)
        ledger.saveNow()
        #expect(reopenedLedger(in: folderURL).entries.count == 1)

        let (speechLedger, speechFolderURL) = try speechLedgerReading("not json", setAsideCopier: Self.failingSetAsideCopier)
        speechLedger.resetUsage()
        #expect(!speechLedger.isSavingSuspended)
        speechLedger.record(try openAIVoiceReport())
        speechLedger.saveNow()
        #expect(SpeechServiceUsageLedger(storageDirectoryURL: speechFolderURL).entries.count == 1)
    }

    // MARK: Set-aside names

    @Test func theSetAsideNameKeepsTheFileNameAndAddsTheDay() {
        #expect(UsageLedgerFileStorage.setAsideFileName(for: "language-model-usage-v2.json", day: "2026-12-17")
            == "language-model-usage-v2.unreadable-2026-12-17.json")
        #expect(UsageLedgerFileStorage.setAsideFileName(for: "speech-usage.json", day: "2026-01-02")
            == "speech-usage.unreadable-2026-01-02.json")
    }

    @Test func setAsideDaysFindOnlyThatFilesCopies() throws {
        let folderURL = try makeThrowawayFolder()
        for fileName in [
            "language-model-usage-v2.unreadable-2026-12-17.json",
            "language-model-usage-v2.unreadable-2026-11-30.json",
            "language-model-usage.unreadable-2026-10-01.json",
            "speech-usage.unreadable-2026-09-09.json",
            "language-model-usage-v2.unreadable-yesterday.json",
            "language-model-usage-v2.json",
        ] {
            try Data("x".utf8).write(to: folderURL.appendingPathComponent(fileName))
        }
        #expect(UsageLedgerFileStorage.setAsideDays(in: folderURL, forFileNamed: "language-model-usage-v2.json")
            == ["2026-11-30", "2026-12-17"])
        #expect(UsageLedgerFileStorage.setAsideDays(in: folderURL, forFileNamed: "language-model-usage.json") == ["2026-10-01"])
        #expect(UsageLedgerFileStorage.setAsideDays(in: folderURL, forFileNamed: "speech-usage.json") == ["2026-09-09"])
        #expect(UsageLedgerFileStorage.setAsideDays(
            in: folderURL.appendingPathComponent("missing", isDirectory: true), forFileNamed: "speech-usage.json"
        ).isEmpty)
    }
}
