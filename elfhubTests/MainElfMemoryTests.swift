//
//  MainElfMemoryTests.swift
//  elfhubTests
//
//  The main Elf's memory: quiet sessions of its own stream are folded into
//  user.md once, through the change log (undoable), only while the setting
//  and note taking are on, never while the user is busy.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct MainElfMemoryTests {

    /// The main Elf's stream as the keeper reads it, one chat per session; tests add and remove sessions.
    @MainActor private final class MainElfChatList {
        var chats: [MainElfMemoryChat] = []
    }

    private struct Fixture {
        let elfManager: ElfManager
        let chatConversationStore: MainElfChatList
        let userDefaults: UserDefaults
        let cleanUp: () -> Void
    }

    private func makeFixture() throws -> Fixture {
        let rootDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "MainElfMemoryTests-\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: userDefaultsSuiteName))
        let elfManager = ElfManager(
            elfsDirectory: rootDirectory.appendingPathComponent("roster", isDirectory: true),
            deletedFolderDisposal: .removePermanently
        )
        let chatConversationStore = MainElfChatList()
        return Fixture(
            elfManager: elfManager,
            chatConversationStore: chatConversationStore,
            userDefaults: userDefaults,
            cleanUp: {
                try? FileManager.default.removeItem(at: rootDirectory)
                userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
            }
        )
    }

    /// A session of the main Elf's stream with one exchange.
    private func savedChat(_ question: String, _ answer: String, in mainElfChatList: MainElfChatList) -> MainElfMemoryChat {
        let questionMessage = StoredChatMessage(role: .user, text: question)
        let answerMessage = StoredChatMessage(role: .assistant, text: answer)
        // As `MainElfMemoryChat.chats(bySessionFrom:)` builds it: last changed when its newest message came.
        let conversation = MainElfMemoryChat(
            id: UUID(),
            messages: [questionMessage, answerMessage],
            updatedAt: answerMessage.createdAt
        )
        mainElfChatList.chats.append(conversation)
        return conversation
    }

    private static let proposalReply = """
    {"add": [{"section": "about_you", "fact": "works on a Mac app called elfhub", "quote": "I work on a Mac app called elfhub"}], "remove": []}
    """

    private func makeKeeper(
        _ fixture: Fixture,
        provider: ScriptedLanguageModelProvider,
        minutesFromNow: Double = 60,
        isUserBusy: Bool = false
    ) -> MainElfMemoryKeeper {
        MainElfMemoryKeeper(
            elfManager: fixture.elfManager,
            mainElfChatsProvider: { [mainElfChatList = fixture.chatConversationStore] in mainElfChatList.chats },
            languageModelProvider: { provider },
            isUserBusy: { isUserBusy },
            now: { Date().addingTimeInterval(minutesFromNow * 60) },
            userDefaults: fixture.userDefaults
        )
    }

    // MARK: - Choosing chats

    /// A session whose messages and `updatedAt` are all dated `date`, since the planner dates a chat by its last message.
    /// Its question is its title, so tests can tell sessions apart.
    private func chat(titled title: String, lastMessageDate date: Date) -> MainElfMemoryChat {
        MainElfMemoryChat(id: UUID(), messages: [
            StoredChatMessage(role: .user, text: title, createdAt: date),
            StoredChatMessage(role: .assistant, text: "hello", createdAt: date),
        ], updatedAt: date)
    }

    @Test func onlyQuietUnfoldedChatsOfTheMainElfAreFoldedOldestFirst() throws {
        let now = Date()
        let olderQuietDated = chat(titled: "older", lastMessageDate: now.addingTimeInterval(-3 * 3600))
        let newerQuiet = chat(titled: "newer", lastMessageDate: now.addingTimeInterval(-2 * 3600))
        let stillActive = chat(titled: "active", lastMessageDate: now.addingTimeInterval(-5 * 60))
        var onlyAnError = chat(titled: "error", lastMessageDate: now.addingTimeInterval(-3 * 3600))
        onlyAnError.messages[1].isError = true
        let alreadyFolded = chat(titled: "folded", lastMessageDate: now.addingTimeInterval(-3 * 3600))

        let chosen = MainElfMemoryPlanner.conversationsToFold(
            conversations: [newerQuiet, stillActive, onlyAnError, alreadyFolded, olderQuietDated],
            foldedDateByConversationIdentifier: [alreadyFolded.id: alreadyFolded.updatedAt],
            now: now
        )
        #expect(chosen.map(\.messages[0].text) == ["older", "newer"])

        let chosenWithoutWaiting = MainElfMemoryPlanner.conversationsToFold(
            conversations: [stillActive],
            foldedDateByConversationIdentifier: [:],
            now: now,
            requiresQuietPeriod: false
        )
        #expect(chosenWithoutWaiting.map(\.messages[0].text) == ["active"])
    }

    @Test func chatsOlderThanTwoWeeksAreLeftToUpdateNow() {
        let now = Date()
        let oldChat = chat(titled: "old", lastMessageDate: now.addingTimeInterval(-30 * 24 * 3600))
        #expect(MainElfMemoryPlanner.conversationsToFold(conversations: [oldChat], foldedDateByConversationIdentifier: [:], now: now).isEmpty)
        #expect(MainElfMemoryPlanner.conversationsToFold(conversations: [oldChat], foldedDateByConversationIdentifier: [:], now: now, requiresQuietPeriod: false).map(\.messages[0].text) == ["old"])
    }

    @Test func aTaskReportDoesNotMakeAFoldedChatDueAgainButANewMessageDoes() {
        let now = Date()
        var foldedChat = chat(titled: "folded", lastMessageDate: now.addingTimeInterval(-3 * 3600))
        let foldedDate = foldedChat.updatedAt
        // A scheduled run files its report into the chat an hour ago, which moves updatedAt.
        foldedChat.messages.append(StoredChatMessage(
            role: .assistant, text: "Juniper finished: done.", createdAt: now.addingTimeInterval(-3600), kind: .taskReport, taskIdentifier: UUID()
        ))
        foldedChat.updatedAt = now.addingTimeInterval(-3600)
        #expect(MainElfMemoryPlanner.conversationsToFold(
            conversations: [foldedChat], foldedDateByConversationIdentifier: [foldedChat.id: foldedDate], now: now
        ).isEmpty)

        foldedChat.messages.append(StoredChatMessage(role: .user, text: "one more thing", createdAt: now.addingTimeInterval(-2 * 3600)))
        foldedChat.messages.append(StoredChatMessage(role: .assistant, text: "sure", createdAt: now.addingTimeInterval(-2 * 3600 + 10)))
        foldedChat.updatedAt = now.addingTimeInterval(-3600)
        #expect(MainElfMemoryPlanner.conversationsToFold(
            conversations: [foldedChat], foldedDateByConversationIdentifier: [foldedChat.id: foldedDate], now: now
        ).count == 1)
    }

    @Test func aChatWhoseOnlyRecentActivityIsTaskReportsStillAgesOut() {
        let now = Date()
        var oldChat = chat(titled: "old", lastMessageDate: now.addingTimeInterval(-30 * 24 * 3600))
        oldChat.messages.append(StoredChatMessage(role: .assistant, text: "report", createdAt: now.addingTimeInterval(-3600), kind: .taskReport))
        oldChat.updatedAt = now.addingTimeInterval(-3600)
        #expect(MainElfMemoryPlanner.conversationsToFold(conversations: [oldChat], foldedDateByConversationIdentifier: [:], now: now).isEmpty)
    }

    @Test func theTranscriptKeepsTextAndNotepadsAndLeavesOutErrors() {
        let conversation = MainElfMemoryChat(id: UUID(), messages: [
            StoredChatMessage(role: .user, text: "how do I rename files?"),
            StoredChatMessage(role: .assistant, text: "Select them first.", notepad: SavedNotepad(title: "Rename", markdownLines: ["1. Select", "2. Rename"])),
            StoredChatMessage(role: .assistant, text: "network failed", isError: true),
        ], updatedAt: Date())
        let transcript = MainElfMemoryPlanner.transcript(of: conversation, elfName: "Juniper")
        #expect(transcript.contains("user: how do I rename files?"))
        #expect(transcript.contains("Juniper: Select them first."))
        #expect(transcript.contains("1. Select / 2. Rename"))
        #expect(!transcript.contains("network failed"))
    }

    // MARK: - Running

    @Test func aQuietChatIsFoldedIntoUserMdThroughTheChangeLogOnce() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let chat = savedChat("I work on a Mac app called elfhub. how do I rename files in Finder?", "Select them, then right-click.", in: fixture.chatConversationStore)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(Self.proposalReply)], supportsToolCalling: false)
        let keeper = makeKeeper(fixture, provider: provider)
        let mainHome = fixture.elfManager.mainElf.home
        let notesBefore = mainHome.readUserNotes()

        let didChange = await keeper.foldNextQuietChatIfDue()
        #expect(didChange)
        let notesAfter = mainHome.readUserNotes()
        // Sessions have no titles: the line says it came from a chat, and when.
        let expectedLinePrefix = "- works on a Mac app called elfhub <!-- from a chat, "
        #expect(notesAfter.contains(expectedLinePrefix))
        let lastChange = try #require(ElfChangeLog(home: mainHome).entries().first)
        #expect(lastChange.path == "user.md")
        #expect(lastChange.origin == .memory(conversationIdentifier: chat.id))
        #expect(keeper.memoryState.lastUpdate?.conversationTitle == nil)
        #expect(keeper.memoryState.keeperWrittenLines.count == 1)

        // The model saw the current notes and the chat.
        let sentText = provider.receivedRequests.first?.messages.first.map { message in
            message.content.compactMap { block -> String? in if case let .text(text) = block { return text } else { return nil } }.joined()
        } ?? ""
        #expect(sentText.contains("## About you"))
        #expect(sentText.contains("how do I rename files in Finder?"))

        // Folded once: nothing more to do, and the change can be undone.
        #expect(await keeper.foldNextQuietChatIfDue() == false)
        #expect(provider.receivedRequests.count == 1)
        _ = try ElfChangeLog(home: mainHome).undo(entryIdentifier: lastChange.id, force: false)
        #expect(mainHome.readUserNotes() == notesBefore)
    }

    @Test func aContradictedKeeperLineIsRemovedThroughTheChangeLogAndUndoBringsItBack() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let mainHome = fixture.elfManager.mainElf.home
        let keeperLine = "- prefers aisle seats <!-- from a chat, 2026-12-01 -->"
        let notesWithKeeperLine = ElfHome.starterUserNotes.replacingOccurrences(of: "## About you\n", with: "## About you\n\(keeperLine)\n")
        try mainHome.writeUserNotes(notesWithKeeperLine)
        let chat = savedChat("Actually I now prefer window seats, so forget the aisle thing", "Noted.", in: fixture.chatConversationStore)
        var state = MainElfMemoryState()
        state.keeperWrittenLines[ElfChangeLog.sha256(of: Data(keeperLine.utf8))] = MainElfMemoryLineRecord(conversationTitle: nil, date: Date(), quote: "q")
        try state.write(to: mainHome)
        // The model copies the line exactly as it sees it in user.md.
        let reply = #"{"add": [], "remove": [{"fact": "- prefers aisle seats <!-- from a chat, 2026-12-01 -->", "quote": "I now prefer window seats"}]}"#
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(reply)], supportsToolCalling: false)
        let keeper = makeKeeper(fixture, provider: provider)

        #expect(await keeper.foldNextQuietChatIfDue())
        #expect(!mainHome.readUserNotes().contains("aisle"))
        #expect(keeper.memoryState.keeperWrittenLines.isEmpty)
        let lastChange = try #require(ElfChangeLog(home: mainHome).entries().first)
        #expect(lastChange.origin == .memory(conversationIdentifier: chat.id))
        _ = try ElfChangeLog(home: mainHome).undo(entryIdentifier: lastChange.id, force: false)
        #expect(mainHome.readUserNotes() == notesWithKeeperLine)
    }

    @Test func aFactQuotedOnlyFromTheElfNeverReachesUserMd() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        _ = savedChat("how do I rename files in Finder?", "Since you are a left-handed pianist, select them first.", in: fixture.chatConversationStore)
        let reply = #"{"add": [{"section": "about_you", "fact": "is a left-handed pianist", "quote": "you are a left-handed pianist"}], "remove": []}"#
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(reply)], supportsToolCalling: false)
        let keeper = makeKeeper(fixture, provider: provider)
        let mainHome = fixture.elfManager.mainElf.home
        let notesBefore = mainHome.readUserNotes()

        #expect(await keeper.foldNextQuietChatIfDue() == false)
        #expect(mainHome.readUserNotes() == notesBefore)
        #expect(keeper.memoryState.keeperWrittenLines.isEmpty)
        #expect(keeper.memoryState.foldedDateByConversationIdentifier.count == 1)
    }

    @Test func userMdChangedWhileTheModelAnsweredIsLeftAlone() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        _ = savedChat("I work on a Mac app called elfhub. hi", "hello", in: fixture.chatConversationStore)
        let mainHome = fixture.elfManager.mainElf.home
        let userEditedNotes = ElfHome.starterUserNotes + "\n- the user wrote this while the model answered\n"
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(Self.proposalReply)], supportsToolCalling: false)
        provider.beforeEachResponse = { try? mainHome.writeUserNotes(userEditedNotes) }
        let keeper = makeKeeper(fixture, provider: provider)

        #expect(await keeper.foldNextQuietChatIfDue() == false)
        #expect(mainHome.readUserNotes() == userEditedNotes)
        #expect(keeper.memoryState.foldedDateByConversationIdentifier.isEmpty, "folded again from the new file on the next check")
    }

    @Test func anUnreadableReplyChangesNothingAndMarksTheChatFolded() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let chat = savedChat("hello there", "hi", in: fixture.chatConversationStore)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply("Sure! Nothing to add.")], supportsToolCalling: false)
        let keeper = makeKeeper(fixture, provider: provider)
        let mainHome = fixture.elfManager.mainElf.home
        let notesBefore = mainHome.readUserNotes()

        #expect(await keeper.foldNextQuietChatIfDue() == false)
        #expect(mainHome.readUserNotes() == notesBefore)
        #expect(keeper.memoryState.foldedDateByConversationIdentifier[chat.id] == chat.updatedAt)
        #expect(await keeper.foldNextQuietChatIfDue() == false)
        #expect(provider.receivedRequests.count == 1)
    }

    @Test func anOlderStateFileStillReadsItsFoldedChats() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let home = fixture.elfManager.mainElf.home
        let chatIdentifier = UUID()
        let olderStateJSON = """
        {"foldedDateByConversationIdentifier": ["\(chatIdentifier.uuidString)", 1000], "consecutiveFailureCount": 2}
        """
        try FileManager.default.createDirectory(at: home.appDataDirectory, withIntermediateDirectories: true)
        try Data(olderStateJSON.utf8).write(to: MainElfMemoryState.fileURL(in: home))

        let state = MainElfMemoryState.read(from: home)
        #expect(state.foldedDateByConversationIdentifier[chatIdentifier] != nil)
        #expect(state.consecutiveFailureCount == 2)
        #expect(state.keeperWrittenLines.isEmpty)
        #expect(state.failuresByConversationIdentifier.isEmpty)
        #expect(state.serviceRetryDate == nil)

        // A file from before the failure fields (the four fields of 0.2.0's first builds) reads with no wait.
        let stateWithoutFailuresJSON = """
        {"foldedDateByConversationIdentifier": ["\(chatIdentifier.uuidString)", 1000], "consecutiveFailureCount": 0, "keeperWrittenLines": {}, \
        "lastUpdate": {"date": 1000, "conversationTitle": "t"}}
        """
        try Data(stateWithoutFailuresJSON.utf8).write(to: MainElfMemoryState.fileURL(in: home))
        let stateWithoutFailures = MainElfMemoryState.read(from: home)
        #expect(stateWithoutFailures.lastUpdate?.conversationTitle == "t")
        #expect(stateWithoutFailures.failuresByConversationIdentifier.isEmpty)
        #expect(stateWithoutFailures.serviceRetryDate == nil)

        // And the new fields survive a write and a read.
        var stateWithFailures = stateWithoutFailures
        stateWithFailures.failuresByConversationIdentifier[chatIdentifier] = MainElfMemoryState.ChatFailure(
            failureCount: 2, nextAttemptDate: Date(timeIntervalSince1970: 2_000), lastExchangeDate: Date(timeIntervalSince1970: 1_000)
        )
        stateWithFailures.serviceRetryDate = Date(timeIntervalSince1970: 3_000)
        try stateWithFailures.write(to: home)
        #expect(MainElfMemoryState.read(from: home) == stateWithFailures)
    }

    @Test func nothingRunsWhileOffBusyNotTakingNotesOrBeforeTheQuietPeriod() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        _ = savedChat("hello", "hi there", in: fixture.chatConversationStore)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(Self.proposalReply)], supportsToolCalling: false)

        #expect(await makeKeeper(fixture, provider: provider, minutesFromNow: 5).foldNextQuietChatIfDue() == false)
        #expect(await makeKeeper(fixture, provider: provider, isUserBusy: true).foldNextQuietChatIfDue() == false)

        fixture.userDefaults.set(false, forKey: MainElfMemorySettings.isEnabledKey)
        #expect(await makeKeeper(fixture, provider: provider).foldNextQuietChatIfDue() == false)
        fixture.userDefaults.set(true, forKey: MainElfMemorySettings.isEnabledKey)

        try ElfEditor(editingMainElfOf: fixture.elfManager).updateBehaviour { behaviour in behaviour.takesNotes = false }
        fixture.elfManager.reloadRoster()
        #expect(await makeKeeper(fixture, provider: provider).foldNextQuietChatIfDue() == false)

        #expect(provider.receivedRequests.isEmpty)
    }

    @Test func memoryIsOnByDefault() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        #expect(MainElfMemorySettings.isEnabled(userDefaults: fixture.userDefaults))
    }

    @Test func updateNowFoldsChatsThatAreStillActive() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        _ = savedChat("I work on a Mac app called elfhub. what's my standup time?", "10am.", in: fixture.chatConversationStore)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(Self.proposalReply)], supportsToolCalling: false)
        let keeper = makeKeeper(fixture, provider: provider, minutesFromNow: 1)
        #expect(await keeper.updateNow())
        #expect(provider.receivedRequests.count == 1)
    }

    @Test func aFullMemoryMakesNoModelCallAndLeavesTheChatUnfolded() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let home = fixture.elfManager.mainElf.home
        try home.writeUserNotes("# user\n\n## About you\n- " + String(repeating: "x", count: ElfHome.userNotesCharacterLimit - 100) + "\n\n## What we've talked about\n")
        let chat = savedChat("I work on a Mac app called elfhub", "nice.", in: fixture.chatConversationStore)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(Self.proposalReply)], supportsToolCalling: false)
        let keeper = makeKeeper(fixture, provider: provider)
        #expect(keeper.isMemoryFull)
        #expect(await keeper.foldNextQuietChatIfDue() == false)
        #expect(await keeper.updateNow() == false)
        #expect(provider.receivedRequests.isEmpty)
        #expect(keeper.memoryState.foldedDateByConversationIdentifier[chat.id] == nil)
    }

    @Test func oneUndoOfARotationWriteBringsTheRotatedLineBackAndRemovesTheAddition() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let home = fixture.elfManager.mainElf.home
        let rotatableLine = "- an old talked-about line " + String(repeating: "y", count: 100) + " <!-- from a chat, 2026-11-01 -->"
        let notesBeforeFolding = try Self.notesFillingTheLimit(leavingRoom: 20, talkedAboutLine: rotatableLine)
        try home.writeUserNotes(notesBeforeFolding)
        var state = MainElfMemoryState.read(from: home)
        state.keeperWrittenLines[ElfChangeLog.sha256(of: Data(rotatableLine.utf8))] = MainElfMemoryLineRecord(conversationTitle: nil, date: Date(), quote: "q")
        try state.write(to: home)
        _ = savedChat("I work on a Mac app called elfhub", "nice.", in: fixture.chatConversationStore)
        let reply = #"{"add": [{"section": "talked_about", "fact": "works on a Mac app called elfhub", "quote": "I work on a Mac app called elfhub"}], "remove": []}"#
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(reply)], supportsToolCalling: false)
        let keeper = makeKeeper(fixture, provider: provider)
        #expect(!keeper.isMemoryFull)

        #expect(await keeper.foldNextQuietChatIfDue())
        let notesAfterFolding = home.readUserNotes()
        #expect(notesAfterFolding.contains("works on a Mac app called elfhub"))
        #expect(!notesAfterFolding.contains(rotatableLine))
        let lastChange = try #require(ElfChangeLog(home: home).entries().first)
        _ = try ElfChangeLog(home: home).undo(entryIdentifier: lastChange.id, force: false)
        #expect(home.readUserNotes() == notesBeforeFolding)
    }

    @Test func aBatchStopsOnceMemoryFillsAndTheRestStayUnfolded() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let home = fixture.elfManager.mainElf.home
        try home.writeUserNotes(Self.notesFillingTheLimit(leavingRoom: 200, talkedAboutLine: nil))
        let firstChat = savedChat("I work on a Mac app called elfhub", "nice.", in: fixture.chatConversationStore)
        let secondChat = savedChat("I like trains a lot", "nice.", in: fixture.chatConversationStore)
        let provider = ScriptedLanguageModelProvider(
            scriptedResponses: [ScriptedLanguageModelProvider.reply(Self.proposalReply), ScriptedLanguageModelProvider.reply(Self.proposalReply)],
            supportsToolCalling: false
        )
        let keeper = makeKeeper(fixture, provider: provider)
        #expect(!keeper.isMemoryFull)
        #expect(await keeper.updateNow())
        #expect(keeper.isMemoryFull)
        #expect(provider.receivedRequests.count == 1)
        let foldedChatCount = [firstChat, secondChat].filter { keeper.memoryState.foldedDateByConversationIdentifier[$0.id] != nil }.count
        #expect(foldedChatCount == 1)
    }

    // MARK: - Failures

    @Test func aServiceFailureBacksOffAndDoesNotCountAgainstTheChat() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let chat = savedChat("I work on a Mac app called elfhub", "nice.", in: fixture.chatConversationStore)
        let failingProvider = ScriptedLanguageModelProvider(scriptedResponses: [], supportsToolCalling: false)
        failingProvider.errorToThrowOnRequestNumber = (requestNumber: 1, error: URLError(.notConnectedToInternet))
        let firstKeeper = makeKeeper(fixture, provider: failingProvider, minutesFromNow: 60)
        #expect(await firstKeeper.foldNextQuietChatIfDue() == false)
        #expect(failingProvider.receivedRequests.count == 1)
        #expect(firstKeeper.memoryState.failuresByConversationIdentifier[chat.id] == nil)
        #expect(firstKeeper.memoryState.serviceRetryDate != nil)

        let workingProvider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(Self.proposalReply)], supportsToolCalling: false)
        #expect(await makeKeeper(fixture, provider: workingProvider, minutesFromNow: 64).foldNextQuietChatIfDue() == false)
        #expect(workingProvider.receivedRequests.isEmpty, "inside the five-minute wait")
        let laterKeeper = makeKeeper(fixture, provider: workingProvider, minutesFromNow: 66)
        #expect(await laterKeeper.foldNextQuietChatIfDue())
        #expect(laterKeeper.memoryState.serviceRetryDate == nil)
        #expect(laterKeeper.memoryState.consecutiveFailureCount == 0)
    }

    @Test func aChatThatKeepsFailingIsGivenUpAfterFiveTriesAndUpdateNowStillTriesIt() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let chat = savedChat("I work on a Mac app called elfhub", "nice.", in: fixture.chatConversationStore)
        let decliningProvider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(Self.proposalReply)], supportsToolCalling: false)
        var minutesFromNow = 60.0
        for failureNumber in 1...5 {
            decliningProvider.errorToThrowOnRequestNumber = (requestNumber: failureNumber, error: LanguageModelProviderError.declined(providerName: "Test"))
            #expect(await makeKeeper(fixture, provider: decliningProvider, minutesFromNow: minutesFromNow).foldNextQuietChatIfDue() == false)
            if failureNumber == 1 {
                #expect(await makeKeeper(fixture, provider: decliningProvider, minutesFromNow: minutesFromNow + 20).foldNextQuietChatIfDue() == false)
                #expect(decliningProvider.receivedRequests.count == 1, "inside the thirty-minute wait")
            }
            minutesFromNow += 241
        }
        #expect(decliningProvider.receivedRequests.count == 5)
        let keeperAfterGivingUp = makeKeeper(fixture, provider: decliningProvider, minutesFromNow: minutesFromNow)
        #expect(keeperAfterGivingUp.memoryState.failuresByConversationIdentifier[chat.id]?.failureCount == 5)
        #expect(keeperAfterGivingUp.memoryState.consecutiveFailureCount == 0)
        #expect(await keeperAfterGivingUp.foldNextQuietChatIfDue() == false)
        #expect(decliningProvider.receivedRequests.count == 5, "given up: no sixth call")
        decliningProvider.errorToThrowOnRequestNumber = nil
        #expect(await keeperAfterGivingUp.updateNow())
        #expect(keeperAfterGivingUp.memoryState.failuresByConversationIdentifier[chat.id] == nil)
    }

    @Test func failuresAreSortedIntoServiceAndChat() {
        #expect(MainElfMemoryPlanner.failureKind(of: URLError(.timedOut)) == .service)
        #expect(MainElfMemoryPlanner.failureKind(of: LanguageModelProviderError.httpError(statusCode: 429, body: "")) == .service)
        #expect(MainElfMemoryPlanner.failureKind(of: LanguageModelProviderError.httpError(statusCode: 503, body: "")) == .service)
        #expect(MainElfMemoryPlanner.failureKind(of: LanguageModelProviderError.httpError(statusCode: 400, body: "")) == .chat)
        #expect(MainElfMemoryPlanner.failureKind(of: LanguageModelProviderError.declined(providerName: "Test")) == .chat)
        #expect(MainElfMemoryPlanner.serviceRetryDelay(afterConsecutiveFailureCount: 1) == 300)
        #expect(MainElfMemoryPlanner.serviceRetryDelay(afterConsecutiveFailureCount: 9) == 3_600)
        #expect(MainElfMemoryPlanner.chatRetryDelay(afterFailureCount: 4) == 14_400)

        // The whole service, whatever the chat: signed out of the ChatGPT plan, a model name that doesn't exist, a save that failed.
        #expect(MainElfMemoryPlanner.failureKind(of: ChatGPTPlanSignInError.signInRequired) == .service)
        #expect(MainElfMemoryPlanner.failureKind(of: ChatGPTPlanSignInError.tokenRequestFailed(statusCode: 400)) == .service)
        #expect(MainElfMemoryPlanner.failureKind(of: LanguageModelProviderError.httpError(statusCode: 404, body: "")) == .service)
        #expect(MainElfMemoryPlanner.failureKind(of: MainElfMemorySaveError(underlyingError: CocoaError(.fileWriteOutOfSpace))) == .service)
    }

    @Test func aSignedOutChatGPTPlanCountsAsTheServiceBeingDownAndSpendsNoChatTry() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let chat = savedChat("I work on a Mac app called elfhub", "nice.", in: fixture.chatConversationStore)
        var keeper = makeKeeper(fixture, provider: ScriptedLanguageModelProvider(scriptedResponses: [], supportsToolCalling: false))
        // Each try is just after the previous wait (5, then 10 minutes) ends.
        for minutesFromNow in [60.0, 66, 77] {
            let signedOutProvider = ScriptedLanguageModelProvider(scriptedResponses: [], supportsToolCalling: false)
            signedOutProvider.errorToThrowOnRequestNumber = (requestNumber: 1, error: ChatGPTPlanSignInError.signInRequired)
            keeper = makeKeeper(fixture, provider: signedOutProvider, minutesFromNow: minutesFromNow)
            #expect(await keeper.foldNextQuietChatIfDue() == false)
            #expect(signedOutProvider.receivedRequests.count == 1)
        }
        #expect(keeper.memoryState.consecutiveFailureCount == 3)
        #expect(keeper.hasRepeatedFailures, "the card shows Couldn't update")
        #expect(keeper.memoryState.serviceRetryDate != nil)
        #expect(keeper.memoryState.failuresByConversationIdentifier[chat.id] == nil)
    }

    @Test func aCancelledFoldIsNotCountedAndEndsTheBatch() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let firstChat = savedChat("I work on a Mac app called elfhub", "nice.", in: fixture.chatConversationStore)
        _ = savedChat("I like trains a lot", "nice.", in: fixture.chatConversationStore)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(Self.proposalReply)], supportsToolCalling: false)
        provider.errorToThrowOnRequestNumber = (requestNumber: 1, error: CancellationError())
        let keeper = makeKeeper(fixture, provider: provider)
        #expect(await keeper.updateNow() == false)
        #expect(provider.receivedRequests.count == 1, "the batch ends")
        #expect(keeper.memoryState.failuresByConversationIdentifier.isEmpty)
        #expect(keeper.memoryState.consecutiveFailureCount == 0)
        #expect(keeper.memoryState.serviceRetryDate == nil)
        #expect(keeper.memoryState.foldedDateByConversationIdentifier[firstChat.id] == nil)
    }

    @Test func aFoldStoppedAtASpendLimitIsNotCountedAndEndsTheBatch() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let firstChat = savedChat("I work on a Mac app called elfhub", "nice.", in: fixture.chatConversationStore)
        _ = savedChat("I like trains a lot", "nice.", in: fixture.chatConversationStore)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(Self.proposalReply)], supportsToolCalling: false)
        provider.errorToThrowOnRequestNumber = (requestNumber: 1, error: sampleSpendLimitReachedError())
        let keeper = makeKeeper(fixture, provider: provider)
        #expect(await keeper.updateNow() == false)
        #expect(provider.receivedRequests.count == 1, "the batch ends")
        #expect(keeper.memoryState.failuresByConversationIdentifier.isEmpty)
        #expect(keeper.memoryState.consecutiveFailureCount == 0)
        #expect(keeper.memoryState.serviceRetryDate == nil)
        #expect(keeper.memoryState.foldedDateByConversationIdentifier[firstChat.id] == nil)
        // The user pressed Update memory now, so the card says why nothing changed.
        #expect(keeper.updateNowStopReason == "OpenAI's monthly spend limit is reached")
    }

    @Test func onlyTheUsersOwnPressSaysWhyMemoryStoppedAtASpendLimit() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let quietChat = savedChat("I work on a Mac app called elfhub", "nice.", in: fixture.chatConversationStore)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(Self.proposalReply)], supportsToolCalling: false)
        provider.errorToThrowOnRequestNumber = (requestNumber: 1, error: sampleSpendLimitReachedError())
        let keeper = makeKeeper(fixture, provider: provider)
        // The automatic fold, half an hour after the chat went quiet, stays silent.
        #expect(await keeper.foldNextQuietChatIfDue() == false)
        #expect(keeper.updateNowStopReason == nil)
        // The user's press at the limit says why.
        provider.errorToThrowOnRequestNumber = (requestNumber: 2, error: sampleSpendLimitReachedError())
        #expect(await keeper.updateNow() == false)
        #expect(keeper.updateNowStopReason == "OpenAI's monthly spend limit is reached")
        // Once the limit allows, the next press clears the line and folds the chat.
        #expect(await keeper.updateNow())
        #expect(keeper.updateNowStopReason == nil)
        #expect(keeper.memoryState.foldedDateByConversationIdentifier[quietChat.id] != nil)
        #expect(provider.receivedRequests.count == 3)
    }

    @Test func aFailingChatIsSkippedForItsWaitButComesBackWithANewExchange() {
        let now = Date()
        var failingChat = chat(titled: "failing", lastMessageDate: now.addingTimeInterval(-3 * 3600))
        let newerChat = chat(titled: "newer", lastMessageDate: now.addingTimeInterval(-2 * 3600))
        let givenUp = MainElfMemoryState.ChatFailure(
            failureCount: MainElfMemoryPlanner.maximumChatFailureCount,
            nextAttemptDate: now.addingTimeInterval(-60),
            lastExchangeDate: MainElfMemoryPlanner.lastExchangeDate(of: failingChat)
        )
        let waiting = MainElfMemoryState.ChatFailure(
            failureCount: 1, nextAttemptDate: now.addingTimeInterval(60), lastExchangeDate: MainElfMemoryPlanner.lastExchangeDate(of: failingChat)
        )
        let waitOver = MainElfMemoryState.ChatFailure(
            failureCount: 1, nextAttemptDate: now.addingTimeInterval(-60), lastExchangeDate: MainElfMemoryPlanner.lastExchangeDate(of: failingChat)
        )
        func chosenTitles(_ failure: MainElfMemoryState.ChatFailure, requiresQuietPeriod: Bool = true) -> [String] {
            MainElfMemoryPlanner.conversationsToFold(
                conversations: [failingChat, newerChat],
                foldedDateByConversationIdentifier: [:],
                now: now,
                requiresQuietPeriod: requiresQuietPeriod,
                failuresByConversationIdentifier: [failingChat.id: failure]
            ).map(\.messages[0].text)
        }
        #expect(chosenTitles(givenUp) == ["newer"])
        #expect(chosenTitles(waiting) == ["newer"])
        #expect(chosenTitles(waitOver) == ["failing", "newer"])
        #expect(chosenTitles(givenUp, requiresQuietPeriod: false) == ["failing", "newer"], "Update memory now tries it again")

        failingChat.messages.append(StoredChatMessage(role: .user, text: "one more thing", createdAt: now.addingTimeInterval(-90 * 60)))
        #expect(chosenTitles(givenUp) == ["newer", "failing"], "a new exchange is a new chance")
    }

    @Test func aFailureOfADeletedChatIsNotKept() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let deletedChat = savedChat("I like trains a lot", "nice.", in: fixture.chatConversationStore)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply(Self.proposalReply)], supportsToolCalling: false)
        provider.errorToThrowOnRequestNumber = (requestNumber: 1, error: LanguageModelProviderError.declined(providerName: "Test"))
        let keeper = makeKeeper(fixture, provider: provider)
        #expect(await keeper.foldNextQuietChatIfDue() == false)
        #expect(keeper.memoryState.failuresByConversationIdentifier[deletedChat.id] != nil)

        fixture.chatConversationStore.chats.removeAll { $0.id == deletedChat.id }
        _ = savedChat("I work on a Mac app called elfhub", "nice.", in: fixture.chatConversationStore)
        #expect(await keeper.foldNextQuietChatIfDue())
        #expect(keeper.memoryState.failuresByConversationIdentifier.isEmpty)
        #expect(MainElfMemoryState.read(from: fixture.elfManager.mainElf.home).failuresByConversationIdentifier.isEmpty)
    }

    @Test func aChatWhoseLineCannotFitStaysUnfoldedAndMarksMemoryFullUntilUserMdChanges() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let home = fixture.elfManager.mainElf.home
        // The only rotatable line is too short to make room for the new one.
        let shortRotatableLine = "- a <!-- from a chat, 2026-11-01 -->"
        try home.writeUserNotes(Self.notesFillingTheLimit(leavingRoom: 20, talkedAboutLine: shortRotatableLine))
        var state = MainElfMemoryState.read(from: home)
        state.keeperWrittenLines[ElfChangeLog.sha256(of: Data(shortRotatableLine.utf8))] = MainElfMemoryLineRecord(conversationTitle: nil, date: Date(), quote: "q")
        try state.write(to: home)
        let chat = savedChat("I work on a Mac app called elfhub", "nice.", in: fixture.chatConversationStore)
        let provider = ScriptedLanguageModelProvider(
            scriptedResponses: [ScriptedLanguageModelProvider.reply(Self.proposalReply), ScriptedLanguageModelProvider.reply(Self.proposalReply)],
            supportsToolCalling: false
        )
        let keeper = makeKeeper(fixture, provider: provider)
        #expect(!keeper.isMemoryFull)
        let changeCountBefore = ElfChangeLog(home: home).entries().count

        #expect(await keeper.foldNextQuietChatIfDue() == false)
        #expect(provider.receivedRequests.count == 1)
        #expect(keeper.memoryState.foldedDateByConversationIdentifier[chat.id] == nil, "the chat stays unfolded")
        #expect(keeper.memoryState.lastUpdate == nil)
        #expect(ElfChangeLog(home: home).entries().count == changeCountBefore, "nothing written")
        #expect(keeper.isMemoryFull)
        #expect(makeKeeper(fixture, provider: provider).isMemoryFull, "remembered across launches")
        #expect(await keeper.foldNextQuietChatIfDue() == false)
        #expect(provider.receivedRequests.count == 1, "no call while full")

        try home.writeUserNotes(ElfHome.starterUserNotes)
        #expect(!keeper.isMemoryFull)
        #expect(await keeper.foldNextQuietChatIfDue())
        #expect(keeper.memoryState.foldedDateByConversationIdentifier[chat.id] != nil)
    }

    /// A user.md whose length is the limit minus `leavingRoom`, filled with About-you text.
    private static func notesFillingTheLimit(leavingRoom: Int, talkedAboutLine: String?) throws -> String {
        func notes(fillerLength: Int) -> String {
            "# user\n\n## About you\n- " + String(repeating: "x", count: fillerLength) + "\n\n## What we've talked about\n"
                + (talkedAboutLine.map { $0 + "\n" } ?? "")
        }
        let fillerLength = ElfHome.userNotesCharacterLimit - leavingRoom - notes(fillerLength: 0).count
        return notes(fillerLength: fillerLength)
    }
}
