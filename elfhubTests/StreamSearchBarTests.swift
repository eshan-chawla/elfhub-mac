//
//  StreamSearchBarTests.swift
//  elfhubTests
//
//  The top bar's search and what a result does: the stream it opens comes on
//  screen loaded back to the message, in the stream's own order, however the
//  reads land. In-memory streams and throwaway settings only.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct StreamSearchBarTests {
    /// A view model over in-memory streams, with a settings domain of its own.
    private static func makeIsolatedTextChatViewModel() -> (textChatViewModel: TextChatViewModel, cleanUp: () -> Void) {
        let userDefaultsSuiteName = "elfhub-tests-stream-search-\(UUID().uuidString)"
        let chatConversationStore = ChatConversationStore(
            storageDirectoryURL: nil,
            userDefaults: UserDefaults(suiteName: userDefaultsSuiteName)!
        )
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        return (textChatViewModel, {
            UserDefaults().removePersistentDomain(forName: userDefaultsSuiteName)
        })
    }

    private static func record(sequence: Int64, text: String) -> ElfStreamMessageRecord {
        ElfStreamMessageRecord(
            sequence: sequence,
            sessionIdentifier: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            turnReadOutsideContent: false,
            message: StoredChatMessage(role: .user, text: text)
        )
    }

    // MARK: - Revealing a message

    @Test func theNewestPageArrivingAfterAnEarlierPageKeepsTheStreamInItsOrder() {
        var window = ChatConversation.stream(ofElf: "juniper")
        // A revealed message's neighbours were put in first…
        window.mergeEarlierPage((10...12).map { Self.record(sequence: $0, text: "old \($0)") }, pageSize: 3)
        // …and the newest page, read before them, lands after.
        window.mergeNewestPage((90...92).map { Self.record(sequence: $0, text: "new \($0)") }, pageSize: 60)

        #expect(window.messages.map(\.text) == ["old 10", "old 11", "old 12", "new 90", "new 91", "new 92"])
        #expect(window.firstLoadedSequence == 10)
    }

    @Test func aMessageSaidThisLaunchStaysAtTheEndWhenTheNewestPageLands() {
        var window = ChatConversation.stream(ofElf: "juniper")
        window.appendExchange(userText: "just asked", inputSource: .typed)
        window.mergeNewestPage((5...6).map { Self.record(sequence: $0, text: "stored \($0)") }, pageSize: 60)

        #expect(window.messages.map(\.text) == ["stored 5", "stored 6", "just asked", ""])
    }

    @Test func revealingAMessageRightAwayLoadsOneUnbrokenStretchInOrder() async throws {
        let (textChatViewModel, cleanUp) = Self.makeIsolatedTextChatViewModel()
        defer { cleanUp() }
        let storedMessages = (0..<150).map { messageIndex in
            StoredChatMessage(role: messageIndex.isMultiple(of: 2) ? .user : .assistant, text: "message \(messageIndex)")
        }
        try await textChatViewModel.streamLibrary.perform(onStreamOf: "juniper") { store in
            for storedMessage in storedMessages {
                try await store.append(storedMessage)
            }
        }

        // Asked before the Elf's newest page was even read (a search result or a notification click).
        let revealRefusal = await textChatViewModel.reveal(messageIdentifier: storedMessages[20].id, inElf: "juniper")
        #expect(revealRefusal == nil)
        await textChatViewModel.streamLibrary.waitForQueuedSteps(ofElf: "juniper")
        for _ in 0..<20 { await Task.yield() }

        #expect(textChatViewModel.activeConversation.streamIdentifier == "juniper")
        #expect(textChatViewModel.revealedMessageIdentifier == storedMessages[20].id)
        let loadedTexts = textChatViewModel.messages.map(\.text)
        let firstLoadedIndex = try #require(storedMessages.firstIndex { $0.text == loadedTexts.first })
        #expect(firstLoadedIndex <= 20)
        // Everything from there to the newest message, each once, in the stream's order.
        #expect(loadedTexts == storedMessages[firstLoadedIndex...].map(\.text))
    }

    @Test func revealingIsRefusedWhileAReplyRunsAndTheStreamOnScreenStays() async throws {
        let (textChatViewModel, cleanUp) = Self.makeIsolatedTextChatViewModel()
        defer { cleanUp() }
        let juniperMessage = StoredChatMessage(role: .user, text: "about tulips")
        try await textChatViewModel.streamLibrary.perform(onStreamOf: "juniper") { store in
            try await store.append(juniperMessage)
        }
        textChatViewModel.typedTurnResponderForTests = GuidedTourTests.answerThatStreamsUntilStopped
        textChatViewModel.draft = "what's on my screen?"
        textChatViewModel.sendDraft()
        #expect(textChatViewModel.isResponding)

        let revealRefusal = await textChatViewModel.reveal(messageIdentifier: juniperMessage.id, inElf: "juniper")
        #expect(revealRefusal == .workIsRunning)
        #expect(textChatViewModel.activeConversation.streamIdentifier == ElfManager.mainElfIdentifier)
        #expect(textChatViewModel.revealedMessageIdentifier == nil)

        textChatViewModel.stopCurrentReply()
        await GuidedTourTests.waitUntilNotResponding(textChatViewModel)
    }
}
