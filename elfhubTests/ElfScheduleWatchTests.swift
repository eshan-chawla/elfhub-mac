//
//  ElfScheduleWatchTests.swift
//  elfhubTests
//
//  Watches accept only a file inside a granted folder or a page the user
//  gave, re-check both at every read, keep redacted text with a token for
//  change, and keep their baseline beside the schedule.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfScheduleWatchTests {

    private final class FakeWebPageFetcher: ElfWebPageFetcher {
        var pagesByURL: [String: ElfFetchedWebPage] = [:]

        func fetch(_ url: URL) async throws -> ElfFetchedWebPage {
            guard let fetchedPage = pagesByURL[url.absoluteString] else { throw URLError(.fileDoesNotExist) }
            return fetchedPage
        }
    }

    /// An Elf home and a folder to share, both thrown away afterwards.
    private struct Fixture {
        let rootDirectory: URL
        let elfHome: ElfHome
        let elf: Elf
        let sharedFolder: URL

        func cleanUp() { try? FileManager.default.removeItem(at: rootDirectory) }
    }

    private func makeFixture(capabilities: ElfConfiguration.Capabilities = ElfConfiguration.Capabilities()) throws -> Fixture {
        let rootDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("watch-\(UUID().uuidString)", isDirectory: true)
        let sharedFolder = rootDirectory.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedFolder, withIntermediateDirectories: true)
        let elfHome = ElfHome(directory: rootDirectory.appendingPathComponent("elf", isDirectory: true))
        try elfHome.createIfNeeded(configuration: ElfConfiguration(capabilities: capabilities))
        try elfHome.writeFolderGrants([ElfFolderGrant(path: sharedFolder.path, allowsWriting: false)])
        let elf = Elf(id: "juniper", home: elfHome, configuration: elfHome.readConfiguration())
        return Fixture(rootDirectory: rootDirectory, elfHome: elfHome, elf: elf, sharedFolder: sharedFolder)
    }

    private func write(_ text: String, named fileName: String, in folder: URL) throws -> URL {
        let fileURL = folder.appendingPathComponent(fileName)
        try Data(text.utf8).write(to: fileURL)
        return fileURL
    }

    // MARK: Making a watch

    @Test func aFileOutsideTheGrantedFoldersIsRefusedWhenTheWatchIsMade() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let outsideFile = try write("secret", named: "outside.txt", in: fixture.rootDirectory)
        let result = ElfScheduleWatchTargets.fileTarget(
            forPath: outsideFile.path, grants: fixture.elfHome.readFolderGrants(), elfHome: fixture.elfHome
        )
        #expect(result == .failure(.notInAGrantedFolder))
    }

    @Test func aFileInAGrantedFolderIsKeptAsItsFolderAndRelativePath() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        try FileManager.default.createDirectory(at: fixture.sharedFolder.appendingPathComponent("notes"), withIntermediateDirectories: true)
        let watchedFile = try write("hello", named: "notes/todo.txt", in: fixture.sharedFolder)
        let result = ElfScheduleWatchTargets.fileTarget(
            forPath: watchedFile.path, grants: fixture.elfHome.readFolderGrants(), elfHome: fixture.elfHome
        )
        #expect(result == .success(.file(grantedFolderPath: fixture.sharedFolder.path, relativePath: "notes/todo.txt")))
    }

    @Test func aFileInTheElfsOwnFolderIsRefused() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        // Even when the Elf's own folder sits inside a granted folder.
        let grantsIncludingParent = [ElfFolderGrant(path: fixture.rootDirectory.path, allowsWriting: false)]
        let ownFile = try write("soul", named: "notes.txt", in: fixture.elfHome.directory)
        let result = ElfScheduleWatchTargets.fileTarget(forPath: ownFile.path, grants: grantsIncludingParent, elfHome: fixture.elfHome)
        #expect(result == .failure(.notInAGrantedFolder))
    }

    @Test func aPageTheUserDidNotGiveIsRefused() {
        let result = ElfScheduleWatchTargets.pageTarget(
            forAddress: "https://example.com/price", userUtterance: "watch the shop page for me", isWebOn: true
        )
        #expect(result == .failure(.notGivenByTheUser))
    }

    @Test func aPageTheUserGaveIsKeptAsHttps() throws {
        let result = ElfScheduleWatchTargets.pageTarget(
            forAddress: "http://example.com/price", userUtterance: "tell me when http://example.com/price changes", isWebOn: true
        )
        #expect(result == .success(.page(url: try #require(URL(string: "https://example.com/price")))))
        #expect(
            ElfScheduleWatchTargets.pageTarget(forAddress: "http://example.com/price", userUtterance: "http://example.com/price", isWebOn: false)
                == .failure(.webIsOff)
        )
    }

    @Test func aPageOnTheLocalNetworkIsRefused() {
        let result = ElfScheduleWatchTargets.pageTarget(
            forAddress: "http://192.168.1.4/status", userUtterance: "watch http://192.168.1.4/status", isWebOn: true
        )
        #expect(result == .failure(.notGivenByTheUser) || result == .failure(.privateAddress))
    }

    // MARK: Reading

    @Test func theFileTokenIsTheSHA256OfItsBytes() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let fileText = "plain notes\nkey sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789ABCDEF"
        _ = try write(fileText, named: "a.txt", in: fixture.sharedFolder)
        let reader = ElfScheduleWatchReader(pageFetcher: FakeWebPageFetcher())
        let target = ElfScheduleWatch.Target.file(grantedFolderPath: fixture.sharedFolder.path, relativePath: "a.txt")
        let reading = try await reader.read(target, elf: fixture.elf).get()
        #expect(reading.token == ElfChangeLog.sha256(of: Data(fileText.utf8)))
        #expect(!reading.text.contains("sk-ant-"))
        #expect(reading.text.contains(ErrorReportRedactor.Replacement.key))

        _ = try write(String(repeating: "a", count: 25_000), named: "long.txt", in: fixture.sharedFolder)
        let longReading = try await reader.read(.file(grantedFolderPath: fixture.sharedFolder.path, relativePath: "long.txt"), elf: fixture.elf).get()
        #expect(longReading.text.count == ElfScheduleWatchReader.keptTextCharacterCount)
        #expect(ElfScheduleWatchReader.keptTextCharacterCount == 20_000)
    }

    @Test func aRemovedGrantMakesTheCheckFail() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        _ = try write("x", named: "a.txt", in: fixture.sharedFolder)
        let reader = ElfScheduleWatchReader(pageFetcher: FakeWebPageFetcher())
        let target = ElfScheduleWatch.Target.file(grantedFolderPath: fixture.sharedFolder.path, relativePath: "a.txt")
        #expect((try? await reader.read(target, elf: fixture.elf).get()) != nil)
        try fixture.elfHome.writeFolderGrants([])
        #expect(await reader.read(target, elf: fixture.elf) == .failure(.notInAGrantedFolder))
    }

    @Test func aMissingFileIsNotReadable() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let reader = ElfScheduleWatchReader(pageFetcher: FakeWebPageFetcher())
        let target = ElfScheduleWatch.Target.file(grantedFolderPath: fixture.sharedFolder.path, relativePath: "gone.txt")
        #expect(await reader.read(target, elf: fixture.elf) == .failure(.notAReadableFile))
    }

    @Test func thePageIsReadThroughFetchPagesPath() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let fetcher = FakeWebPageFetcher()
        let html = "<title>Shop</title><p>Price: 99</p>"
        fetcher.pagesByURL["https://example.com/price"] = ElfFetchedWebPage(finalURL: nil, mimeType: "text/html", data: Data(html.utf8))
        let reader = ElfScheduleWatchReader(pageFetcher: fetcher)
        let pageURL = try #require(URL(string: "https://example.com/price"))
        let reading = try await reader.read(.page(url: pageURL), elf: fixture.elf).get()

        // The same HTML through the real fetch_page tool, in a background session (the only place it runs).
        let toolContext = ElfToolContext(
            elf: fixture.elf, changeLog: ElfChangeLog(home: fixture.elfHome), origin: .task(taskIdentifier: UUID()),
            userUtterance: "read https://example.com/price", turnEffectLedger: ElfTurnEffectLedger()
        )
        let fetchPageTool = try #require(ElfWebTools.tools(pageFetcher: fetcher, webSearchProvider: nil).first { $0.definition.name == "fetch_page" })
        let argumentsJSON = String(decoding: try JSONSerialization.data(withJSONObject: ["url": "https://example.com/price"]), as: UTF8.self)
        let toolResultText = try await fetchPageTool.run(argumentsJSON: argumentsJSON, context: toolContext).resultText
        let openingRange = try #require(toolResultText.range(of: "<content-"))
        let afterOpeningTag = try #require(toolResultText[openingRange.lowerBound...].firstIndex(of: "\n"))
        let insideFence = toolResultText[toolResultText.index(after: afterOpeningTag)...]
        let closingRange = try #require(insideFence.range(of: "\n</content-"))
        // The fence's first line is now the page's title (one line); the text after it is what a watch reads.
        let fencedTextWithTitleLine = String(insideFence[..<closingRange.lowerBound])
        #expect(fencedTextWithTitleLine.hasPrefix("title: Shop\n"))
        #expect(reading.text == String(fencedTextWithTitleLine.dropFirst("title: Shop\n".count)))
        #expect(reading.token == ElfChangeLog.sha256(of: Data(reading.text.utf8)))

        fetcher.pagesByURL["https://example.com/go"] = ElfFetchedWebPage(
            finalURL: URL(string: "http://10.0.0.1/admin"), mimeType: "text/html", data: Data("<p>x</p>".utf8)
        )
        let redirected = await reader.read(.page(url: try #require(URL(string: "https://example.com/go"))), elf: fixture.elf)
        #expect(redirected == .failure(.fetchFailed("that page redirected somewhere you can't open.")))
    }

    @Test func aPageWatchNeedsTheWebSwitchedOn() async throws {
        let fixture = try makeFixture(capabilities: ElfConfiguration.Capabilities(webEnabled: false))
        defer { fixture.cleanUp() }
        let reader = ElfScheduleWatchReader(pageFetcher: FakeWebPageFetcher())
        let pageURL = try #require(URL(string: "https://example.com/price"))
        #expect(await reader.read(.page(url: pageURL), elf: fixture.elf) == .failure(.webIsOff))
    }

    // MARK: Storage

    @Test func watchStateRoundTripsAndIsDeletedWithItsSchedule() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let store = ElfScheduleStore(home: fixture.elfHome)
        let scheduleIdentifier = UUID()
        #expect(store.watchState(scheduleIdentifier: scheduleIdentifier) == ElfScheduleWatchState())
        let watchState = ElfScheduleWatchState(
            baselineToken: "abc", baselineText: "old", baselineCheckedAt: Date(timeIntervalSince1970: 1_000),
            pendingToken: "def", pendingText: "new", pendingTaskIdentifier: UUID()
        )
        try store.saveWatchState(watchState, scheduleIdentifier: scheduleIdentifier)
        #expect(store.watchState(scheduleIdentifier: scheduleIdentifier) == watchState)
        store.delete(scheduleIdentifier: scheduleIdentifier)
        #expect(store.watchState(scheduleIdentifier: scheduleIdentifier) == ElfScheduleWatchState())
    }

    @Test func aWatchScheduleRoundTripsAndOlderSchedulesStillLoad() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let store = ElfScheduleStore(home: fixture.elfHome)
        func makeSchedule(kind: ElfScheduleKind) -> ElfSchedule {
            ElfSchedule(
                elfIdentifier: "juniper", title: "t", instruction: "i", kind: kind,
                timing: .daily(hour: 8, minute: 0), timeZoneIdentifier: "UTC"
            )
        }
        let watchSchedule = makeSchedule(kind: .watch(ElfScheduleWatch(
            target: .file(grantedFolderPath: "/a", relativePath: "b.txt"), notifiesOnlyWhenChanged: true
        )))
        let reminderSchedule = makeSchedule(kind: .reminder(text: "call"))
        let taskSchedule = makeSchedule(kind: .task)
        for schedule in [watchSchedule, reminderSchedule, taskSchedule] { try store.save(schedule) }
        let loadedSchedules = store.schedules()
        #expect(Set(loadedSchedules.map(\.id)) == [watchSchedule.id, reminderSchedule.id, taskSchedule.id])
        #expect(loadedSchedules.first { $0.id == watchSchedule.id }?.kind == watchSchedule.kind)

        // Files from before watches existed.
        let olderTaskJSON = try String(contentsOf: store.schedulesDirectory.appendingPathComponent("\(taskSchedule.id.uuidString).json"), encoding: .utf8)
        #expect(olderTaskJSON.contains("\"task\""))
        #expect(!olderTaskJSON.contains("watch"))
        #expect(try JSONDecoder().decode(ElfSchedule.self, from: Data(olderTaskJSON.utf8)).kind == .task)
    }

    // MARK: Bounded redaction

    @Test func aKeyStraddlingTheKeepBoundaryIsRedactedNotHalfKept() {
        let key = "sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789ABCDEF"
        // Ordinary short lines, with the key starting at character 19,990 of its own line.
        let fillerLines = String(repeating: String(repeating: "x", count: 99) + "\n", count: 199) + String(repeating: "x", count: 89) + "\n"
        let text = fillerLines + key + "\n" + String(repeating: "y", count: 100)
        let keptText = ErrorReportRedactor.redactedPrefix(text, keepingCharacters: 20_000, redactingCharacters: 40_000)
        #expect(!keptText.contains("sk-ant"))
        // The placeholder itself may be cut by the keep boundary; no part of the key is.
        #expect(!keptText.contains("abcdef"))
        #expect(keptText.contains("[REDACTED"))
        #expect(keptText.count == 20_000)
    }

    @Test func aKeyInProseOnOneLongLineIsMaskedWhereverItSitsAroundAPieceBoundary() {
        let key = "sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789ABCDEF"
        for keyStartOffset in [900, 960, 980, 990, 995, 999, 1_000] {
            // Words with single spaces, so the only cut points are spaces, on one 1,500-character line.
            var line = String(repeating: "word ", count: 300)
            line.replaceSubrange(
                line.index(line.startIndex, offsetBy: keyStartOffset)..<line.index(line.startIndex, offsetBy: keyStartOffset + key.count),
                with: key
            )
            let keptText = ErrorReportRedactor.redactedPrefix(line, keepingCharacters: 1_400, redactingCharacters: 4_000)
            #expect(!keptText.contains("abcdef"), "key starting at \(keyStartOffset) survived")
            #expect(!keptText.contains("sk-ant"), "key starting at \(keyStartOffset) survived")
        }
    }

    @Test func hostileTextIsRedactedQuicklyInTheWatchAndJournalPaths() {
        let hostileText = String(repeating: "a-", count: 1_000_000)
        let startedAt = Date()
        let watchKeptText = ElfScheduleWatchReader.keptText(from: hostileText)
        let journalKeptText = ErrorReportRedactor.redactedPrefix(hostileText, keepingCharacters: 200, redactingCharacters: 2_000)
        #expect(Date().timeIntervalSince(startedAt) < 2)
        #expect(watchKeptText.count <= ElfScheduleWatchReader.keptTextCharacterCount)
        #expect(journalKeptText.count <= 200)
    }

    @Test func theTokenCoversAllOfAFileLargerThanTheRedactedMargin() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let bigText = String(repeating: "line of text\n", count: 400_000)
        _ = try write(bigText, named: "big.txt", in: fixture.sharedFolder)
        let reader = ElfScheduleWatchReader(pageFetcher: FakeWebPageFetcher())
        let reading = try await reader.read(.file(grantedFolderPath: fixture.sharedFolder.path, relativePath: "big.txt"), elf: fixture.elf).get()
        #expect(reading.token == ElfChangeLog.sha256(of: Data(bigText.utf8)))
        #expect(reading.text.count == ElfScheduleWatchReader.keptTextCharacterCount)
    }

    /// Text whose first line ends just before character 990, so the line after it crosses where a 1,000-character piece would end.
    private func textWithLine(_ straddlingLine: String) -> String {
        String(repeating: "x", count: 989) + "\n" + straddlingLine + "\n" + String(repeating: "y", count: 50)
    }

    @Test func secretsSpanningWhitespaceAreNotSplitByAPieceBoundary() {
        let secretCases: [(line: String, mustNotSurvive: String)] = [
            ("password: hunter22", "hunter22"),
            ("Authorization: Bearer abcDEF1234567890ghiJKL", "abcDEF1234567890ghiJKL"),
            ("4111 1111 1111 1111", "4111 1111"),
        ]
        for secretCase in secretCases {
            let keptText = ErrorReportRedactor.redactedPrefix(
                textWithLine(secretCase.line), keepingCharacters: 20_000, redactingCharacters: 40_000
            )
            #expect(!keptText.contains(secretCase.mustNotSurvive), "\(secretCase.line)")
        }
    }

    @Test func aPrivateKeyBlocksBodyLinesDoNotSurviveBoundedRedaction() {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
        let bodyLines = (0..<24).map { lineNumber in
            String((0..<64).map { alphabet[($0 * 7 + lineNumber * 5 + $0 / 3) % alphabet.count] })
        }
        let pemBlock = (["-----BEGIN RSA PRIVATE KEY-----"] + bodyLines + ["-----END RSA PRIVATE KEY-----"]).joined(separator: "\n")
        let keptText = ErrorReportRedactor.redactedPrefix("note\n" + pemBlock, keepingCharacters: 20_000, redactingCharacters: 40_000)
        for bodyLine in bodyLines { #expect(!keptText.contains(bodyLine)) }
    }
}
