//
//  ScreenAgentProgressNoteTests.swift
//  elfhubTests
//
//  The screen agent's progress notes (Claude's thinking display "updates"):
//  asked for only on the models that write them, a thinking block with text
//  becomes a note (never an empty one or the interrupted sentinel, never
//  without asking), notes show under the live run and in the pill but are
//  never saved, are spoken at most every 45 s and only with spoken updates
//  on, and the thinking blocks go back to the model unchanged.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ScreenAgentProgressNoteTests {

    /// Chats in a throwaway folder and defaults suite, never the user's.
    @MainActor private struct IsolatedChatStorage {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-progress-note-tests-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "elfhub-progress-note-tests-\(UUID().uuidString)"
        var userDefaults: UserDefaults { UserDefaults(suiteName: userDefaultsSuiteName)! }
        func makeStore() -> ChatConversationStore {
            ChatConversationStore(storageDirectoryURL: storageDirectoryURL, userDefaults: userDefaults)
        }
        func removeEverything() {
            try? FileManager.default.removeItem(at: storageDirectoryURL)
            userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        }
    }

    private func thinkingBlockLines(index: Int, text: String) -> [String] {
        [
            #"data: {"type":"content_block_start","index":\#(index),"content_block":{"type":"thinking","thinking":"","signature":""}}"#,
            "data: " + String(data: try! JSONSerialization.data(withJSONObject: ["type": "content_block_delta", "index": index, "delta": ["type": "thinking_delta", "thinking": text]]), encoding: .utf8)!,
            #"data: {"type":"content_block_delta","index":\#(index),"delta":{"type":"signature_delta","signature":"sig\#(index)"}}"#,
            #"data: {"type":"content_block_stop","index":\#(index)}"#,
        ]
    }

    private func outcomes(of lines: [String], emitsProgressNotes: Bool = true) -> (outcomes: [AnthropicStreamAccumulator.ConsumeOutcome], accumulator: AnthropicStreamAccumulator) {
        var accumulator = AnthropicStreamAccumulator()
        accumulator.emitsProgressNotes = emitsProgressNotes
        let outcomes = lines.map { accumulator.consume(sseLine: $0) }.filter { $0 != .none }
        return (outcomes, accumulator)
    }

    @Test func aNonEmptyThinkingBlockBecomesAProgressNote() {
        let result = outcomes(of: thinkingBlockLines(index: 0, text: "Opening the File menu to export."))
        #expect(result.outcomes == [.progressNote("Opening the File menu to export.")])
        // Asked for only on the models that write notes, on Claude's own API.
        var request = LanguageModelRequest(systemPrompt: "agent", messages: [LanguageModelMessage(role: .user, content: [.text("go")])])
        request.wantsProgressNotes = true
        let body = ClaudeAPI.buildRequestBody(model: "claude-opus-5-5", request: request, isDirectToAnthropic: true)
        #expect((body["thinking"] as? [String: Any])?["display"] as? String == "updates")
        #expect(ClaudeAPI.betaNames(model: "claude-opus-5-5", isDirectToAnthropic: true, requestsServerSideFallback: false,
                                    asksForProgressNotes: ClaudeAPI.asksForProgressNotes(model: "claude-opus-5-5", request: request, isDirectToAnthropic: true))
            .contains(ClaudeAPI.thinkingDisplayUpdatesBetaHeaderValue))
        for modelWithoutNotes in ["claude-haiku-5-5", "claude-opus-5", "claude-sonnet-4-6"] {
            let otherBody = ClaudeAPI.buildRequestBody(model: modelWithoutNotes, request: request, isDirectToAnthropic: true)
            #expect((otherBody["thinking"] as? [String: Any])?["display"] == nil, "\(modelWithoutNotes)")
        }
        // A request that didn't ask (the Elf's own turn) never gets it.
        request.wantsProgressNotes = false
        #expect((ClaudeAPI.buildRequestBody(model: "claude-opus-5-5", request: request, isDirectToAnthropic: true)["thinking"] as? [String: Any])?["display"] == nil)
    }

    @Test func emptyBlocksAndTheInterruptedSentinelAreIgnored() {
        #expect(outcomes(of: thinkingBlockLines(index: 0, text: "")).outcomes.isEmpty)
        #expect(outcomes(of: thinkingBlockLines(index: 0, text: ClaudeAPI.interruptedProgressNoteText)).outcomes.isEmpty)
        // Thinking text in a request that didn't ask for notes is never one.
        #expect(outcomes(of: thinkingBlockLines(index: 0, text: "a summary of reasoning"), emitsProgressNotes: false).outcomes.isEmpty)
    }

    @Test func notesShowInTheStepList() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let recordedExchange = textChatViewModel.beginExchange(userText: "export this as a pdf", inputSource: .typed)
        textChatViewModel.recordScreenAgentProgress(.progressNote("Opening the File menu."), for: recordedExchange)
        #expect(textChatViewModel.liveScreenAgentProgressNote == "Opening the File menu.")
        // Never saved with the stream.
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: recordedExchange.conversationIdentifier)
        let storedRecords = try await chatConversationStore.streamLibrary.perform(onStreamOf: ElfManager.mainElfIdentifier) { store in
            try await store.newestMessages(limit: 10)
        }
        let savedReply = try #require(storedRecords.first { $0.message.id == recordedExchange.assistantMessageIdentifier }?.message)
        #expect(savedReply.screenSteps.isEmpty)

        // And in the pill while a run is on (only then).
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: FakeComputerUseWakeGuard())
        var emittedEvents: [CompanionEvent] = []
        screenActionCoordinator.emitCompanionEvent = { emittedEvents.append($0) }
        screenActionCoordinator.speaksUpdatesWhileActing = { false }
        screenActionCoordinator.showComputerUseRunProgressNote("before the run")
        #expect(emittedEvents.isEmpty)
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        screenActionCoordinator.showComputerUseRunProgressNote("Opening the File menu.")
        #expect(emittedEvents.contains { emittedEvent in
            if case let .actionsStarted(summary) = emittedEvent { return summary == "Opening the File menu." }
            return false
        })
        // Cut to one short line.
        #expect(ScreenAgentProgressNoteText.shortLine("first line\nsecond line") == "first line second line")
        #expect(ScreenAgentProgressNoteText.shortLine(String(repeating: "a", count: 200)).count == ScreenAgentProgressNoteText.maximumPillCharacters)
    }

    @Test func notesAreSpokenAtMostEveryFortyFiveSeconds() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        #expect(ScreenAgentProgressNoteSpeaker.shouldSpeak(lastSpokenAt: nil, now: start, speaksUpdatesWhileActing: true))
        #expect(!ScreenAgentProgressNoteSpeaker.shouldSpeak(lastSpokenAt: start, now: start.addingTimeInterval(44), speaksUpdatesWhileActing: true))
        #expect(ScreenAgentProgressNoteSpeaker.shouldSpeak(lastSpokenAt: start, now: start.addingTimeInterval(45), speaksUpdatesWhileActing: true))

        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: FakeComputerUseWakeGuard())
        var spokenTexts: [String] = []
        screenActionCoordinator.speak = { spokenTexts.append($0) }
        screenActionCoordinator.speaksUpdatesWhileActing = { true }
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        screenActionCoordinator.showComputerUseRunProgressNote("one", now: start)
        screenActionCoordinator.showComputerUseRunProgressNote("two", now: start.addingTimeInterval(10))
        screenActionCoordinator.showComputerUseRunProgressNote("three", now: start.addingTimeInterval(50))
        #expect(spokenTexts == ["one", "three"])
    }

    @Test func notesAreSilentWithSpokenUpdatesOff() {
        #expect(!ScreenAgentProgressNoteSpeaker.shouldSpeak(lastSpokenAt: nil, now: Date(), speaksUpdatesWhileActing: false))
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: FakeComputerUseWakeGuard())
        var spokenTexts: [String] = []
        screenActionCoordinator.speak = { spokenTexts.append($0) }
        screenActionCoordinator.speaksUpdatesWhileActing = { false }
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        screenActionCoordinator.showComputerUseRunProgressNote("one")
        #expect(spokenTexts.isEmpty)
    }

    @Test func theBlocksAreStillReplayedUnchanged() throws {
        let result = outcomes(of: thinkingBlockLines(index: 0, text: "Opening the File menu.") + thinkingBlockLines(index: 1, text: ""))
        let assistantContent = result.accumulator.assistantContentBlocks
        var request = LanguageModelRequest(systemPrompt: "agent", messages: [
            LanguageModelMessage(role: .user, content: [.text("go")]),
            LanguageModelMessage(role: .assistant, content: assistantContent),
            LanguageModelMessage(role: .user, content: [.text("next")]),
        ])
        request.wantsProgressNotes = true
        let body = ClaudeAPI.buildRequestBody(model: "claude-opus-5-5", request: request, isDirectToAnthropic: true)
        let messagesJSON = try #require(body["messages"] as? [[String: Any]])
        let replayedBlocks = try #require(messagesJSON[1]["content"] as? [[String: Any]])
        #expect(replayedBlocks.count == 2)
        #expect(replayedBlocks[0]["thinking"] as? String == "Opening the File menu.")
        #expect(replayedBlocks[0]["signature"] as? String == "sig0")
        #expect(replayedBlocks[1]["thinking"] as? String == "")
        #expect(replayedBlocks[1]["signature"] as? String == "sig1")
    }
}
