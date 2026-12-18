//
//  SpeechServiceUsage.swift
//  elfhub
//
//  How many seconds of speech-to-text and how many characters of voice
//  elfhub's speech services used, and about what they cost, in the same
//  per-provider shape as `LanguageModelUsageLedger`, so Settings › Usage and
//  limits can add a provider's models, speech and voice together.
//
//  The speech and voice clients send a `SpeechServiceUsageReport` (a count,
//  never audio or words) to a `SpeechServiceUsageReporter`; the default one
//  records into `SpeechServiceUsageLedger.shared`. Each report is priced when
//  recorded from `SpeechServicePrices.json` (dated, editable), free on this
//  Mac, or left unpriced for the user to price. Counts stay on this Mac in
//  ~/Library/Application Support/elfhub/Usage/speech-usage.json; an entry a
//  newer build wrote is kept as stored, and a file this build can't read is
//  set aside before any save (`UsageLedgerFileStorage`).
//

import Combine
import Foundation
import os

// MARK: - What is reported

/// Which of the two speech layers a send belongs to; each is priced in its own unit.
enum SpeechUsageLayer: String, Codable, CaseIterable, Sendable {
    /// Priced per hour of audio.
    case speechToText
    /// Priced per million characters spoken.
    case voice
}

/// Which service and model a speech or voice send went to.
struct SpeechServiceUsageTarget: Equatable, Sendable {
    let layer: SpeechUsageLayer
    let providerIdentity: UsageProviderIdentity
    let modelIdentifier: String

    /// What Apple's on-device speech recognition and voice are called in the ledger.
    static let appleOnDeviceModelIdentifier = "apple-on-device"

    func report(audioSeconds: Double) -> SpeechServiceUsageReport {
        SpeechServiceUsageReport(target: self, audioSeconds: audioSeconds, characters: 0)
    }

    func report(characters: Int) -> SpeechServiceUsageReport {
        SpeechServiceUsageReport(target: self, audioSeconds: 0, characters: characters)
    }

    /// The target for a speech-to-text server address; nil when the text isn't an address.
    static func speechToTextEndpoint(baseURL: String, modelName: String) -> SpeechServiceUsageTarget? {
        endpoint(layer: .speechToText, baseURL: baseURL, modelName: modelName)
    }

    /// The target for a voice server address; nil when the text isn't an address.
    static func voiceEndpoint(baseURL: String, modelName: String) -> SpeechServiceUsageTarget? {
        endpoint(layer: .voice, baseURL: baseURL, modelName: modelName)
    }

    /// A model running on this Mac (Apple's, or one elfhub downloaded): free.
    static func onThisMac(_ layer: SpeechUsageLayer, modelIdentifier: String) -> SpeechServiceUsageTarget {
        SpeechServiceUsageTarget(
            layer: layer,
            providerIdentity: .onThisMac,
            modelIdentifier: PriceListModelMatching.normalizedModelIdentifier(modelIdentifier)
        )
    }

    private static func endpoint(layer: SpeechUsageLayer, baseURL: String, modelName: String) -> SpeechServiceUsageTarget? {
        guard let providerIdentity = UsageProviderIdentity.forSpeechEndpoint(baseURL: baseURL) else { return nil }
        return SpeechServiceUsageTarget(
            layer: layer,
            providerIdentity: providerIdentity,
            modelIdentifier: PriceListModelMatching.normalizedModelIdentifier(modelName)
        )
    }
}

/// One send the service accepted: its audio seconds (speech-to-text) or characters (voice).
struct SpeechServiceUsageReport: Equatable, Sendable {
    let target: SpeechServiceUsageTarget
    let audioSeconds: Double
    let characters: Int
}

/// Where a speech or voice client sends its reports.
typealias SpeechServiceUsageReporter = @Sendable (SpeechServiceUsageReport) -> Void

// MARK: - Prices

struct SpeechToTextPriceListEntry: Codable, Equatable {
    /// A provider's `priceListName`.
    var provider: String
    var model: String
    var dollarsPerHour: Double
    /// A shorter send is billed as this long (Groq: 10 seconds).
    var minimumBilledSecondsPerSend: Double?
}

struct VoicePriceListEntry: Codable, Equatable {
    var provider: String
    var model: String
    var dollarsPerMillionCharacters: Double
}

/// The bundled speech and voice price list (`SpeechServicePrices.json`).
struct SpeechServicePriceList: Codable, Equatable {
    var pricesAsOf: String
    var speechToText: [SpeechToTextPriceListEntry]
    var voice: [VoicePriceListEntry]

    static let bundledResourceName = "SpeechServicePrices"

    /// An unreadable file gives empty lists, so every service shows its seconds or characters unpriced.
    static let bundled: SpeechServicePriceList = {
        guard let priceListFileURL = Bundle.main.url(forResource: bundledResourceName, withExtension: "json"),
              let priceListFileData = try? Data(contentsOf: priceListFileURL),
              let decodedPriceList = try? JSONDecoder().decode(SpeechServicePriceList.self, from: priceListFileData) else {
            return SpeechServicePriceList(pricesAsOf: "", speechToText: [], voice: [])
        }
        return decodedPriceList
    }()

    func speechToTextEntry(forProvider provider: String, model: String) -> SpeechToTextPriceListEntry? {
        PriceListModelMatching.bestMatch(
            forModel: model,
            among: speechToText.filter { $0.provider == provider },
            listedModel: { $0.model }
        )
    }

    func voiceEntry(forProvider provider: String, model: String) -> VoicePriceListEntry? {
        PriceListModelMatching.bestMatch(
            forModel: model,
            among: voice.filter { $0.provider == provider },
            listedModel: { $0.model }
        )
    }
}

/// What one send cost, the audio seconds it was billed for, and how that was decided.
struct SpeechServicePricedSend: Equatable {
    var costInDollars: Double
    /// Seconds billed, which can be more than the audio (a minimum per send).
    var billedAudioSeconds: Double
    var source: LanguageModelPricingSource
}

enum SpeechServicePricing {
    static func price(_ report: SpeechServiceUsageReport, priceList: SpeechServicePriceList) -> SpeechServicePricedSend {
        let target = report.target
        if target.providerIdentity == .onThisMac {
            return SpeechServicePricedSend(costInDollars: 0, billedAudioSeconds: report.audioSeconds, source: .onThisMac)
        }
        let unpricedSend = SpeechServicePricedSend(costInDollars: 0, billedAudioSeconds: report.audioSeconds, source: .unknown)
        guard let priceListProviderName = target.providerIdentity.priceListProviderName else { return unpricedSend }

        switch target.layer {
        case .speechToText:
            guard let priceListEntry = priceList.speechToTextEntry(forProvider: priceListProviderName, model: target.modelIdentifier) else {
                return unpricedSend
            }
            let billedAudioSeconds = max(report.audioSeconds, priceListEntry.minimumBilledSecondsPerSend ?? 0)
            let secondsPerHour = 3600.0
            return SpeechServicePricedSend(
                costInDollars: billedAudioSeconds / secondsPerHour * priceListEntry.dollarsPerHour,
                billedAudioSeconds: billedAudioSeconds,
                source: .priceList
            )
        case .voice:
            guard let priceListEntry = priceList.voiceEntry(forProvider: priceListProviderName, model: target.modelIdentifier) else {
                return unpricedSend
            }
            let charactersPerPriceUnit = 1_000_000.0
            return SpeechServicePricedSend(
                costInDollars: Double(report.characters) / charactersPerPriceUnit * priceListEntry.dollarsPerMillionCharacters,
                billedAudioSeconds: report.audioSeconds,
                source: .priceList
            )
        }
    }
}

// MARK: - Prices the user set

/// Prices the user gave speech services and voices the price list doesn't have, by model key
/// (`UsageModelKey.speech`): dollars per hour for speech-to-text, per million characters for voice.
enum SpeechServiceUserPrices {
    static let userDefaultsKey = "speechServiceUserPricesByModelKey"

    static func all(in userDefaults: UserDefaults = .standard) -> [String: Double] {
        guard let storedData = userDefaults.data(forKey: userDefaultsKey),
              let decodedPrices = try? JSONDecoder().decode([String: Double].self, from: storedData) else {
            return [:]
        }
        return decodedPrices
    }

    static func setPrice(_ price: Double?, forModelKey modelKey: String, in userDefaults: UserDefaults = .standard) {
        var allPrices = all(in: userDefaults)
        allPrices[modelKey] = price
        if let encodedPrices = try? JSONEncoder().encode(allPrices) {
            userDefaults.set(encodedPrices, forKey: userDefaultsKey)
        }
    }
}

// MARK: - Totals and entries

struct SpeechServiceUsageTotals: Codable, Equatable {
    var sends = 0
    /// Billed seconds (for an unpriced service, the audio's own seconds).
    var audioSeconds = 0.0
    var characters = 0
    /// Estimated dollars, for the sends that had a price.
    var costInDollars = 0.0

    mutating func add(_ otherTotals: SpeechServiceUsageTotals) {
        sends += otherTotals.sends
        audioSeconds += otherTotals.audioSeconds
        characters += otherTotals.characters
        costInDollars += otherTotals.costInDollars
    }
}

/// One day's usage of one speech or voice model of one provider.
struct SpeechServiceUsageEntry: Codable, Equatable {
    /// The local day, "yyyy-MM-dd".
    var day: String
    var layer: SpeechUsageLayer
    var providerIdentity: UsageProviderIdentity
    /// The model id, lowercased (`PriceListModelMatching.normalizedModelIdentifier`).
    var modelIdentifier: String
    var pricingSource: LanguageModelPricingSource
    var totals: SpeechServiceUsageTotals

    /// Which model of which provider; the key a user's price is kept under.
    var modelKey: String {
        UsageModelKey.speech(layer: layer, providerIdentity: providerIdentity, modelIdentifier: modelIdentifier)
    }

    /// What this entry cost in dollars, or nil when it has no price. An entry the price list couldn't price takes the price
    /// the user set for its model (per hour of audio, or per million characters). The one place a speech entry's cost is
    /// decided, shared by the spend limits and the Usage page so they never disagree.
    func costApplyingUserPrice(_ userPricesByModelKey: [String: Double]) -> Double? {
        guard pricingSource == .unknown else { return totals.costInDollars }
        guard let userPrice = userPricesByModelKey[modelKey] else { return nil }
        let secondsPerHour = 3600.0
        let charactersPerPriceUnit = 1_000_000.0
        switch layer {
        case .speechToText: return totals.audioSeconds / secondsPerHour * userPrice
        case .voice: return Double(totals.characters) / charactersPerPriceUnit * userPrice
        }
    }
}

// MARK: - The ledger

/// Daily speech and voice totals, saved on this Mac.
@MainActor
final class SpeechServiceUsageLedger: ObservableObject {
    /// The app's ledger, in the same folder as the model ledger (a throwaway folder in the unit-test host).
    static let shared = SpeechServiceUsageLedger(storageDirectoryURL: LanguageModelUsageLedger.defaultStorageDirectoryURL)

    static let storageFileName = "speech-usage.json"

    /// What the speech and voice clients call by default: records into the shared ledger on the main actor.
    nonisolated static let reportToSharedLedger: SpeechServiceUsageReporter = { report in
        Task { @MainActor in
            SpeechServiceUsageLedger.shared.record(report)
        }
    }

    /// The `version` this build writes (`{"version": 1, "entries": [...]}`).
    private static let storageFileVersion = 1

    @Published private(set) var entries: [SpeechServiceUsageEntry] = []
    /// True when a usage file this build couldn't read couldn't be copied aside either: nothing is written this session,
    /// so the file stays as it was for a build that can read it. Reset usage lifts it.
    private(set) var isSavingSuspended = false

    /// Entries a newer build wrote that this build can't read (a new layer or pricing source), each as its JSON exactly
    /// as stored; written back after the readable ones so the file never loses them.
    private var unreadableEntryData: [Data] = []
    /// Each unreadable entry's day, nil when it has none; in the same order as `unreadableEntryData`.
    private var unreadableEntryDays: [String?] = []

    let storageFileURL: URL
    private let priceList: SpeechServicePriceList
    private let setAsideCopier: (URL, URL) throws -> Void
    private var pendingSaveTask: Task<Void, Never>?

    /// `setAsideCopier` copies a usage file this build can't read to its set-aside name (tests make it fail).
    init(
        storageDirectoryURL: URL,
        priceList: SpeechServicePriceList = .bundled,
        setAsideCopier: @escaping (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
    ) {
        self.storageFileURL = storageDirectoryURL.appendingPathComponent(Self.storageFileName)
        self.priceList = priceList
        self.setAsideCopier = setAsideCopier
        if FileManager.default.fileExists(atPath: storageFileURL.path) {
            loadStoredFile()
        }
    }

    private var storageDirectoryURL: URL { storageFileURL.deletingLastPathComponent() }

    /// Reads the file entry by entry. A file this build can't read at all is copied aside here, before anything could
    /// be saved over it.
    private func loadStoredFile() {
        guard let storedData = try? Data(contentsOf: storageFileURL) else {
            setAsideUnreadableStoredFile()
            return
        }
        let readResult = UsageLedgerFileStorage.read(
            storedData,
            entryType: SpeechServiceUsageEntry.self,
            highestKnownVersion: Self.storageFileVersion
        )
        guard !readResult.isWholeFileUnreadable else {
            setAsideUnreadableStoredFile()
            return
        }
        entries = readResult.readableEntries
        unreadableEntryData = readResult.unreadableEntryData
        unreadableEntryDays = readResult.unreadableEntryDays
        if !unreadableEntryData.isEmpty {
            companionLogger.error("Some speech usage entries couldn't be read; they're kept as they were.")
        }
    }

    private func setAsideUnreadableStoredFile() {
        let didSetAside = UsageLedgerFileStorage.setAsideUnreadableFile(
            at: storageFileURL,
            day: LanguageModelUsageLedger.dayString(for: Date()),
            setAsideCopier: setAsideCopier
        )
        if didSetAside {
            companionLogger.error("The speech usage file couldn't be read; a copy was set aside before starting a new one.")
        } else {
            isSavingSuspended = true
            companionLogger.error("The speech usage file couldn't be read or copied aside; usage won't be saved this session.")
        }
    }

    var pricesAsOf: String { priceList.pricesAsOf }

    /// Adds one accepted send to today's totals for its model.
    func record(_ report: SpeechServiceUsageReport, date: Date = Date()) {
        let pricedSend = SpeechServicePricing.price(report, priceList: priceList)
        var sendTotals = SpeechServiceUsageTotals()
        sendTotals.sends = 1
        sendTotals.audioSeconds = pricedSend.billedAudioSeconds
        sendTotals.characters = report.characters
        sendTotals.costInDollars = pricedSend.costInDollars

        let day = LanguageModelUsageLedger.dayString(for: date)
        let target = report.target
        if let existingIndex = entries.firstIndex(where: {
            $0.day == day && $0.layer == target.layer && $0.providerIdentity == target.providerIdentity
                && $0.modelIdentifier == target.modelIdentifier && $0.pricingSource == pricedSend.source
        }) {
            entries[existingIndex].totals.add(sendTotals)
        } else {
            entries.append(SpeechServiceUsageEntry(
                day: day,
                layer: target.layer,
                providerIdentity: target.providerIdentity,
                modelIdentifier: target.modelIdentifier,
                pricingSource: pricedSend.source,
                totals: sendTotals
            ))
        }
        scheduleSave()
    }

    /// Each entry's day, provider, model and cost (nil when unpriced), for spend limits. An unpriced entry
    /// takes the price the user set for its model: per hour of audio, or per million characters.
    func spendItems(userPricesByModelKey: [String: Double]) -> [UsageSpendItem] {
        entries.map { entry in
            UsageSpendItem(
                day: entry.day,
                providerIdentity: entry.providerIdentity,
                modelKey: entry.modelKey,
                costInDollars: entry.costApplyingUserPrice(userPricesByModelKey)
            )
        }
    }

    /// Whether usage this build can't count may belong to `monthKey` ("yyyy-MM"), so that month's spend is unknown:
    /// an unreadable entry dated in that month or undated, a file set aside in that month, or a file that couldn't be
    /// set aside this session (its months are unknown, so every month).
    func hasUnreadableUsage(inMonthKey monthKey: String) -> Bool {
        if isSavingSuspended { return true }
        return UsageLedgerFileStorage.unreadableUsageMayBelong(
            toMonthKey: monthKey,
            unreadableEntryDays: unreadableEntryDays,
            setAsideDays: UsageLedgerFileStorage.setAsideDays(in: storageDirectoryURL, forFileNamed: Self.storageFileName)
        )
    }

    /// Clears everything this ledger kept: entries, unreadable entries, the file and its set-aside copies. The user
    /// chose to start from zero, so a suspension is lifted too.
    func resetUsage() {
        entries = []
        unreadableEntryData = []
        unreadableEntryDays = []
        isSavingSuspended = false
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        try? FileManager.default.removeItem(at: storageFileURL)
        UsageLedgerFileStorage.removeSetAsideCopies(in: storageDirectoryURL, forFileNamed: Self.storageFileName)
    }

    private func scheduleSave() {
        guard pendingSaveTask == nil else { return }
        pendingSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(LanguageModelUsageLedger.saveDelaySeconds))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// Writes the file at once (also used by tests, and at quit). The one place this ledger writes its file, so a
    /// suspension here holds for the debounced save and the save at quit alike.
    func saveNow() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        guard !isSavingSuspended else { return }
        guard let encodedData = try? UsageLedgerFileStorage.fileData(
            version: Self.storageFileVersion,
            readableEntries: entries,
            keepingUnreadableEntries: unreadableEntryData
        ) else { return }
        try? FileManager.default.createDirectory(at: storageFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encodedData.write(to: storageFileURL, options: .atomic)
    }
}
