//
//  ElfStreamTurnTests.swift
//  elfhubTests
//
//  A typed turn through the chat view model lands in the selected Elf's own
//  stream (question and reply, written to its store, nothing in another
//  Elf's), and a turn that read a page marks both its own messages and the
//  session in that store, so later turns of the session count it.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfStreamTurnTests {
    @MainActor private struct IsolatedChatStorage {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-stream-turn-tests-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "elfhub-stream-turn-tests-\(UUID().uuidString)"

        var userDefaults: UserDefaults { UserDefaults(suiteName: userDefaultsSuiteName)! }

        func makeStore() -> ChatConversationStore {
            ChatConversationStore(storageDirectoryURL: storageDirectoryURL, userDefaults: userDefaults)
        }

        func removeEverything() {
            try? FileManager.default.removeItem(at: storageDirectoryURL)
            userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        }
    }

    private static func answer(_ spokenText: String) -> CompanionTurnPipeline.TurnResult {
        CompanionTurnPipeline.TurnResult(
            spokenText: spokenText,
            consentCardIsPending: false,
            originalScreenshotJPEGData: nil,
            shownUserInk: nil,
            shownScreenGuidance: nil,
            shownNotepad: nil
        )
    }

    private static func waitUntilNotResponding(_ textChatViewModel: TextChatViewModel) async {
        for _ in 0..<300 where textChatViewModel.isResponding {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func storedRecords(
        ofElf elfIdentifier: String,
        in chatConversationStore: ChatConversationStore
    ) async throws -> [ElfStreamMessageRecord] {
        try await chatConversationStore.streamLibrary.perform(onStreamOf: elfIdentifier) { store in
            try await store.newestMessages(limit: 50)
        }
    }

    @Test func aTurnWritesItsQuestionAndReplyToTheSelectedElfsStream() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        textChatViewModel.typedTurnResponderForTests = { _ in Self.answer("TAP leaves at nine.") }

        // Typed with the main Elf selected: the whole send path, into the main Elf's store.
        textChatViewModel.draft = "find me a flight to Porto"
        textChatViewModel.sendDraft()
        await Self.waitUntilNotResponding(textChatViewModel)
        let mainConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: ElfManager.mainElfIdentifier)
        #expect(textChatViewModel.activeConversation.id == mainConversationIdentifier)
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: mainConversationIdentifier)

        let mainRecords = try await Self.storedRecords(ofElf: ElfManager.mainElfIdentifier, in: chatConversationStore)
        #expect(mainRecords.map(\.message.role) == [.user, .assistant])
        #expect(mainRecords.first?.message.text == "find me a flight to Porto")
        #expect(mainRecords.last?.message.text.contains("TAP leaves at nine.") == true)
        // Both in one session, and a plain turn is not marked.
        #expect(Set(mainRecords.map(\.sessionIdentifier)).count == 1)
        #expect(mainRecords.allSatisfy { !$0.turnReadOutsideContent })
        #expect(!(await textChatViewModel.currentSessionHasReadOutsideContent(inConversationWithIdentifier: mainConversationIdentifier)))
        #expect(try await Self.storedRecords(ofElf: "juniper", in: chatConversationStore).isEmpty)

        // A side Elf selected and answering: its own store, and the main Elf's gets nothing more.
        textChatViewModel.selectElf(withIdentifier: "juniper")
        let juniperExchange = textChatViewModel.beginExchange(userText: "and back on Sunday?", inputSource: .typed, speakingElfIdentifier: "juniper")
        textChatViewModel.completeExchange(juniperExchange, with: Self.answer("The 18:05 has seats."))
        let juniperConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: "juniper")
        #expect(juniperExchange.conversationIdentifier == juniperConversationIdentifier)
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: juniperConversationIdentifier)
        let juniperRecords = try await Self.storedRecords(ofElf: "juniper", in: chatConversationStore)
        #expect(juniperRecords.map(\.message.text.isEmpty) == [false, false])
        #expect(juniperRecords.first?.message.text == "and back on Sunday?")
        #expect(try await Self.storedRecords(ofElf: ElfManager.mainElfIdentifier, in: chatConversationStore).count == 2)
    }

    @Test func aTurnThatReadAPageMarksItsMessagesAndTheSession() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)

        // An earlier plain turn of the same session stays unmarked itself.
        textChatViewModel.typedTurnResponderForTests = { _ in Self.answer("Hello.") }
        textChatViewModel.draft = "hi"
        textChatViewModel.sendDraft()
        await Self.waitUntilNotResponding(textChatViewModel)

        // The turn reads a page while it runs, as the pipeline tells the chat when a tool reads outside content.
        textChatViewModel.typedTurnResponderForTests = { typedTurnRequest in
            textChatViewModel.markTurnReadOutsideContent(inConversationWithIdentifier: typedTurnRequest.conversationIdentifier, kinds: [.web])
            return Self.answer("The page says the museum opens at ten.")
        }
        textChatViewModel.draft = "when does the museum open?"
        textChatViewModel.sendDraft()
        await Self.waitUntilNotResponding(textChatViewModel)
        let mainConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: ElfManager.mainElfIdentifier)
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: mainConversationIdentifier)

        let mainRecords = try await Self.storedRecords(ofElf: ElfManager.mainElfIdentifier, in: chatConversationStore)
        #expect(mainRecords.map(\.message.text.isEmpty) == [false, false, false, false])
        let markedTexts = mainRecords.filter(\.turnReadOutsideContent).map(\.message.text)
        #expect(markedTexts.count == 2)
        #expect(markedTexts.first == "when does the museum open?")
        #expect(mainRecords.prefix(2).allSatisfy { !$0.turnReadOutsideContent })

        // The session is marked in the store itself, not only in the window on screen.
        let currentSession = try await chatConversationStore.streamLibrary.perform(onStreamOf: ElfManager.mainElfIdentifier) { store in
            try await store.currentSession()
        }
        #expect(currentSession.hasReadOutsideContent)
        #expect(currentSession.outsideContentKindsRead == [.web])
        #expect(await textChatViewModel.currentSessionHasReadOutsideContent(inConversationWithIdentifier: mainConversationIdentifier))
        // Only that Elf's session: another Elf's stays clean.
        let juniperConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: "juniper")
        #expect(!(await textChatViewModel.currentSessionHasReadOutsideContent(inConversationWithIdentifier: juniperConversationIdentifier)))
    }
}
