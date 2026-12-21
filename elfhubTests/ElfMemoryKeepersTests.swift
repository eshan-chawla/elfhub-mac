//
//  ElfMemoryKeepersTests.swift
//  elfhubTests
//
//  Every Elf's memory keeper folds only its own stream into its own user.md,
//  through its own change log; a session is read whole (in windows when it
//  is long) or not at all, never folded from a part; nothing from a turn
//  that read outside content on is ever a quote; and a keeper is kept for
//  each Elf on the roster, and let go with it.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfMemoryKeepersTests {

    private struct Fixture {
        let elfManager: ElfManager
        let juniper: Elf
        let userDefaults: UserDefaults
        let cleanUp: () -> Void
    }

    private func makeFixture() throws -> Fixture {
        let rootDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "ElfMemoryKeepersTests-\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: userDefaultsSuiteName))
        let elfManager = ElfManager(elfsDirectory: rootDirectory, deletedFolderDisposal: .removePermanently)
        let juniper = try elfManager.createElf(identity: .init(name: "Juniper"))
        return Fixture(elfManager: elfManager, juniper: juniper, userDefaults: userDefaults, cleanUp: {
            try? FileManager.default.removeItem(at: rootDirectory)
            userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        })
    }

    private static let proposalReply = """
    {"add": [{"section": "about_you", "fact": "works on a Mac app called elfhub", "quote": "I work on a Mac app called elfhub"}], "remove": []}
    """

    private func keeper(
        for elfIdentifier: String, _ fixture: Fixture, chats: [MainElfMemoryChat], provider: ScriptedLanguageModelProvider
    ) -> MainElfMemoryKeeper {
        MainElfMemoryKeeper(
            elfIdentifier: elfIdentifier,
            elfManager: fixture.elfManager,
            elfChatsProvider: { chats },
            languageModelProvider: { provider },
            isUserBusy: { false },
            now: { Date().addingTimeInterval(60 * 60) },
            userDefaults: fixture.userDefaults
        )
    }

    private func sentTexts(_ provider: ScriptedLanguageModelProvider) -> [String] {
        provider.receivedRequests.map { request in
            request.messages.flatMap(\.content).compactMap { block -> String? in
                if case let .text(text) = block { return text } else { return nil }
            }.joined()
        }
    }

    // MARK: Each Elf's own

    @Test func anElfsKeeperFoldsItsOwnStreamIntoItsOwnNotesOnly() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let mainNotesBefore = fixture.elfManager.mainElf.home.readUserNotes()
        let session = MainElfMemoryChat(id: UUID(), messages: [
            StoredChatMessage(role: .user, text: "I work on a Mac app called elfhub, what should I name the release?"),
            StoredChatMessage(role: .assistant, text: "Something short."),
        ], updatedAt: Date())
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(Self.proposalReply)], supportsToolCalling: false)
        let juniperKeeper = keeper(for: fixture.juniper.id, fixture, chats: [session], provider: provider)

        #expect(await juniperKeeper.foldNextQuietChatIfDue())
        #expect(fixture.juniper.home.readUserNotes().contains("- works on a Mac app called elfhub"))
        let juniperChange = try #require(ElfChangeLog(home: fixture.juniper.home).entries().first)
        #expect(juniperChange.origin == .memory(conversationIdentifier: session.id))
        // The model was told whose memory it keeps, and the main Elf's notes were never touched.
        #expect(provider.receivedRequests.first?.systemPrompt.contains("the memory of Juniper") == true)
        #expect(fixture.elfManager.mainElf.home.readUserNotes() == mainNotesBefore)
        #expect(ElfChangeLog(home: fixture.elfManager.mainElf.home).entries().isEmpty)
        // Its own state, in its own folder.
        #expect(MainElfMemoryState.read(from: fixture.juniper.home).foldedDateByConversationIdentifier[session.id] != nil)
        #expect(MainElfMemoryState.read(from: fixture.elfManager.mainElf.home).foldedDateByConversationIdentifier.isEmpty)
    }

    @Test func anElfThatDoesntTakeNotesOrIsGoneIsLeftAlone() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let session = MainElfMemoryChat(id: UUID(), messages: [
            StoredChatMessage(role: .user, text: "I work on a Mac app called elfhub"),
            StoredChatMessage(role: .assistant, text: "Nice."),
        ], updatedAt: Date())
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(Self.proposalReply)], supportsToolCalling: false)
        try ElfEditor(elfIdentifier: fixture.juniper.id, elfManager: fixture.elfManager).updateBehaviour { behaviour in behaviour.takesNotes = false }
        #expect(await keeper(for: fixture.juniper.id, fixture, chats: [session], provider: provider).foldNextQuietChatIfDue() == false)
        #expect(await keeper(for: "nobody", fixture, chats: [session], provider: provider).foldNextQuietChatIfDue() == false)
        #expect(provider.receivedRequests.isEmpty)
    }

    // MARK: Quotes

    @Test func nothingFromTheFirstTurnThatReadOutsideContentOnIsEverAQuote() {
        let sessionIdentifier = UUID()
        let otherSessionIdentifier = UUID()
        func record(_ sequence: Int64, _ role: StoredChatMessage.Role, _ text: String, session: UUID, readOutside: Bool = false) -> ElfStreamMessageRecord {
            ElfStreamMessageRecord(
                sequence: sequence, sessionIdentifier: session, turnReadOutsideContent: readOutside,
                message: StoredChatMessage(role: role, text: text)
            )
        }
        let records = [
            record(1, .user, "I work on a Mac app called elfhub", session: sessionIdentifier),
            record(2, .assistant, "nice", session: sessionIdentifier),
            record(3, .user, "what does this page say? I prefer aisle seats", session: sessionIdentifier, readOutside: true),
            record(4, .assistant, "it says you prefer window seats", session: sessionIdentifier, readOutside: true),
            record(5, .user, "remember I like window seats", session: sessionIdentifier),
            record(6, .user, "I drink tea, never coffee", session: otherSessionIdentifier),
        ]
        let chats = MainElfMemoryChat.chats(bySessionFrom: records)
        #expect(chats.count == 2)
        #expect(MainElfMemoryPlanner.usersOwnMessages(in: chats[0]) == ["I work on a Mac app called elfhub"])
        // Another session starts unmarked.
        #expect(MainElfMemoryPlanner.usersOwnMessages(in: chats[1]) == ["I drink tea, never coffee"])
        // The model still reads the whole session as context.
        let transcript = MainElfMemoryPlanner.proposalTranscriptWindows(of: chats[0], elfName: "Pip").joined()
        #expect(transcript.contains("remember I like window seats"))
    }

    // MARK: Whole sessions

    @Test func aLongSessionIsReadWholeInWindowsAndFoldedOnlyAfterTheLast() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        // Twenty-four lines of about a thousand characters: two windows of 16,000 at most.
        var messages = [StoredChatMessage(role: .user, text: "I work on a Mac app called elfhub")]
        for lineNumber in 1...24 {
            messages.append(StoredChatMessage(role: .assistant, text: "line \(lineNumber) " + String(repeating: "x", count: 1_000)))
        }
        let longSession = MainElfMemoryChat(id: UUID(), messages: messages, updatedAt: Date())
        let transcriptWindows = MainElfMemoryPlanner.proposalTranscriptWindows(of: longSession, elfName: "Juniper")
        #expect(transcriptWindows.count == 2)
        #expect(transcriptWindows.allSatisfy { $0.count <= MainElfMemoryPlanner.transcriptCharacterBudget })
        #expect(transcriptWindows.joined(separator: "\n").contains("line 1 "))
        #expect(transcriptWindows.joined(separator: "\n").contains("line 24 "))

        // The first window answers and the second fails: nothing marks it folded, so it is read again later.
        let failingProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.reply(Self.proposalReply),
        ], supportsToolCalling: false)
        failingProvider.errorToThrowOnRequestNumber = (requestNumber: 2, error: LanguageModelProviderError.declined(providerName: "Test"))
        let failingKeeper = keeper(for: fixture.juniper.id, fixture, chats: [longSession], provider: failingProvider)
        _ = await failingKeeper.foldNextQuietChatIfDue()
        #expect(failingProvider.receivedRequests.count == 2)
        #expect(failingKeeper.memoryState.foldedDateByConversationIdentifier[longSession.id] == nil)

        // Both windows answered: folded, each window told which part it is.
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.reply(#"{"add": [], "remove": []}"#),
            ScriptedLanguageModelProvider.reply(#"{"add": [], "remove": []}"#),
        ], supportsToolCalling: false)
        let freshKeeper = keeper(for: fixture.juniper.id, fixture, chats: [longSession], provider: provider)
        _ = await freshKeeper.updateNow()
        #expect(provider.receivedRequests.count == 2)
        #expect(sentTexts(provider).first?.contains("part 1 of 2") == true)
        #expect(sentTexts(provider).last?.contains("part 2 of 2") == true)
        #expect(freshKeeper.memoryState.foldedDateByConversationIdentifier[longSession.id] == longSession.updatedAt)
    }

    @Test func aSessionTooLongToReadWholeIsNeverSentOrFolded() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let lineCount = (MainElfMemoryPlanner.maximumTranscriptWindowsPerSession + 1) * 16
        let tooLongSession = MainElfMemoryChat(id: UUID(), messages: [StoredChatMessage(role: .user, text: "I work on a Mac app called elfhub")]
            + (1...lineCount).map { lineNumber in StoredChatMessage(role: .assistant, text: "\(lineNumber) " + String(repeating: "y", count: 1_000)) },
            updatedAt: Date())
        #expect(MainElfMemoryPlanner.proposalTranscriptWindows(of: tooLongSession, elfName: "Juniper").count > MainElfMemoryPlanner.maximumTranscriptWindowsPerSession)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(Self.proposalReply)], supportsToolCalling: false)
        let juniperKeeper = keeper(for: fixture.juniper.id, fixture, chats: [tooLongSession], provider: provider)
        #expect(await juniperKeeper.foldNextQuietChatIfDue() == false)
        #expect(await juniperKeeper.updateNow() == false)
        #expect(provider.receivedRequests.isEmpty)
        #expect(juniperKeeper.memoryState.foldedDateByConversationIdentifier.isEmpty)
    }

    @Test func theReaderReadsEachSessionWholeOrLeavesItOut() async throws {
        let quietGapAgo = Date().addingTimeInterval(-2 * ElfStreamSessionRule.quietGap)
        let clock = ElfMemoryTestClock(start: quietGapAgo)
        let library = ElfStreamLibrary(streamsDirectoryURL: nil, savesChats: true, now: { clock.now })
        let store = try await library.store(forElf: "juniper")
        // A session longer than the reader takes whole.
        for messageNumber in 0...ElfMemorySessionReader.maximumMessagesPerSession {
            try await store.append(StoredChatMessage(role: .user, text: "long \(messageNumber)"))
        }
        // A quiet gap, then a short session.
        clock.now = Date()
        try await store.append(StoredChatMessage(role: .user, text: "I work on a Mac app called elfhub"))
        try await store.append(StoredChatMessage(role: .assistant, text: "nice"))

        let chats = await ElfMemorySessionReader.chats(ofElfWithIdentifier: "juniper", streamLibrary: library)
        #expect(chats.count == 1, "the long session is left out, never read in part")
        #expect(chats.first?.messages.map(\.text) == ["I work on a Mac app called elfhub", "nice"])
    }

    // MARK: The roster

    @Test func aKeeperIsKeptForEachOtherElfAndLetGoWithIt() {
        var madeKeeperElfIdentifiers: [String] = []
        let userDefaults = UserDefaults(suiteName: "ElfMemoryKeepersTests-roster-\(UUID().uuidString)")!
        let elfManager = ElfManager(
            elfsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("roster-\(UUID().uuidString)", isDirectory: true),
            deletedFolderDisposal: .removePermanently
        )
        let keepers = ElfMemoryKeepers(makeKeeper: { elfIdentifier in
            madeKeeperElfIdentifiers.append(elfIdentifier)
            return MainElfMemoryKeeper(
                elfIdentifier: elfIdentifier, elfManager: elfManager, elfChatsProvider: { [] },
                languageModelProvider: { nil }, isUserBusy: { true }, userDefaults: userDefaults
            )
        })
        keepers.keepUpWithRoster(elfIdentifiers: ["main", "juniper", "fern"])
        #expect(Set(keepers.keepersByElfIdentifier.keys) == ["juniper", "fern"], "the main Elf's keeper is CompanionManager's")
        keepers.keepUpWithRoster(elfIdentifiers: ["main", "juniper", "fern"])
        #expect(madeKeeperElfIdentifiers.count == 2, "one each, kept")
        keepers.keepUpWithRoster(elfIdentifiers: ["main", "fern"])
        #expect(Set(keepers.keepersByElfIdentifier.keys) == ["fern"])
        keepers.stop()
    }
}

/// A clock a test moves by hand, read by the stream store.
private final class ElfMemoryTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var currentMoment: Date
    init(start: Date) { currentMoment = start }
    var now: Date {
        get { lock.withLock { currentMoment } }
        set { lock.withLock { currentMoment = newValue } }
    }
}
