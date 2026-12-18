//
//  EarlyHandOverTests.swift
//  elfhubTests
//
//  The Elf's hand_to_screen_agent call starts as soon as it has fully
//  arrived, while the rest of the reply streams; a fallback restart stops it.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct EarlyHandOverTests {

    /// Stands in for hand_to_screen_agent: records when it starts, waits
    /// until released (or cancelled), and says how often it ran.
    @MainActor
    private final class PretendHandOverTool: ElfTool {
        let definition = LanguageModelToolDefinition(name: HandToScreenAgentTool.toolName, description: "hands over", inputSchema: ["type": "object"])
        let group = ElfToolGroup.worker
        let resultFeedsBackToModel = true
        var startedCount = 0
        var finishedCount = 0
        var wasCancelled = false
        var isReleased = false
        func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }
        func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
            startedCount += 1
            while !isReleased {
                do {
                    try await Task.sleep(nanoseconds: 5_000_000)
                } catch {
                    wasCancelled = true
                    throw error
                }
            }
            finishedCount += 1
            return ElfToolOutcome(resultText: "the screen agent: done (\(startedCount))")
        }
    }

    private func makeToolContext() throws -> ElfToolContext {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        return ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "turn on dark mode",
            turnEffectLedger: ElfTurnEffectLedger()
        )
    }

    private func handOverCall() -> LanguageModelToolCall {
        ScriptedLanguageModelProvider.toolCall(HandToScreenAgentTool.toolName, ["task": "turn on dark mode"])
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private func runLoop(
        provider: ScriptedLanguageModelProvider,
        tool: PretendHandOverTool,
        toolContext: ElfToolContext,
        maximumRounds: Int = 4,
        stopReasons: @escaping @MainActor (String) -> Void = { _ in }
    ) async throws -> ElfAgentLoopResult {
        try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "you're an elf", userText: "turn on dark mode"),
            languageModelProvider: provider,
            toolRegistry: ElfToolRegistry(tools: [tool]),
            toolContext: toolContext,
            guidanceToolNames: [],
            maximumRounds: maximumRounds,
            computerUseExecutor: nil,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in },
            startsHandOverWhileStreaming: true,
            stopHandOverStartedWhileStreaming: stopReasons
        )
    }

    @Test func aHandOverStartsBeforeTheElfsReplyFinishes() async throws {
        let toolContext = try makeToolContext()
        let tool = PretendHandOverTool()
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([handOverCall()], text: "on it."),
            ScriptedLanguageModelProvider.reply("dark mode is on."),
        ])
        provider.announcesComputerCallsWhileStreaming = true
        var startedBeforeTheReplyEnded = false
        provider.afterAnnouncingCalls = { requestNumber in
            guard requestNumber == 1 else { return }
            await waitUntil { tool.startedCount == 1 }
            startedBeforeTheReplyEnded = tool.startedCount == 1
            tool.isReleased = true
        }

        let loopResult = try await runLoop(provider: provider, tool: tool, toolContext: toolContext)

        #expect(startedBeforeTheReplyEnded)
        #expect(toolContext.turnEffectLedger.didActOnScreen)
        #expect(loopResult.replyText.contains("dark mode is on."))
    }

    @Test func theOutcomeIsUsedOnceTheRoundEnds() async throws {
        let toolContext = try makeToolContext()
        let tool = PretendHandOverTool()
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([handOverCall()]),
            ScriptedLanguageModelProvider.reply("done."),
        ])
        provider.announcesComputerCallsWhileStreaming = true
        provider.afterAnnouncingCalls = { _ in tool.isReleased = true }

        let loopResult = try await runLoop(provider: provider, tool: tool, toolContext: toolContext)

        // Ran once, early; its result went back to the model in the next round.
        #expect(tool.startedCount == 1)
        #expect(tool.finishedCount == 1)
        #expect(loopResult.toolOutcomes.map(\.resultText) == ["the screen agent: done (1)"])
        let secondRequest = try #require(provider.receivedRequests.dropFirst().first)
        let resultTexts = secondRequest.messages.flatMap(\.content).compactMap { block -> String? in
            if case let .toolResult(_, _, resultText) = block { return resultText }
            return nil
        }
        #expect(resultTexts == ["the screen agent: done (1)"])
    }

    @Test func onlyTheRepliesFirstCallStartsEarly() async throws {
        let toolContext = try makeToolContext()
        let tool = PretendHandOverTool()
        tool.isReleased = true
        let lookCall = ScriptedLanguageModelProvider.toolCall("look_around", [:])
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([lookCall, handOverCall()]),
            ScriptedLanguageModelProvider.reply("done."),
        ])
        provider.announcesComputerCallsWhileStreaming = true
        var startedWhileStreaming = -1
        provider.afterAnnouncingCalls = { requestNumber in
            if requestNumber == 1 { startedWhileStreaming = tool.startedCount }
        }

        _ = try await runLoop(provider: provider, tool: tool, toolContext: toolContext)

        #expect(startedWhileStreaming == 0)
        #expect(tool.startedCount == 1)
    }

    @Test func noEarlyStartOnTheLastRound() async throws {
        let toolContext = try makeToolContext()
        let tool = PretendHandOverTool()
        tool.isReleased = true
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([handOverCall()]),
        ])
        provider.announcesComputerCallsWhileStreaming = true

        _ = try await runLoop(provider: provider, tool: tool, toolContext: toolContext, maximumRounds: 1)

        #expect(tool.startedCount == 0)
        #expect(!toolContext.turnEffectLedger.didActOnScreen)
    }

    @Test func aFallbackRestartStopsAHandOverThatStartedEarly() async throws {
        let toolContext = try makeToolContext()
        let tool = PretendHandOverTool()
        // The first model's hand-over arrives, then the reply restarts on a
        // fallback model, whose own reply has no hand-over.
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.reply("i can't help with that one."),
        ])
        provider.announcesComputerCallsWhileStreaming = true
        provider.callsAnnouncedInsteadOnRequestNumber = [1: [handOverCall()]]
        provider.streamEventsAfterAnnouncedCallsOnRequestNumber = [1: [.replyRestartedOnFallbackModel]]
        var stopReasons: [String] = []

        let loopResult = try await runLoop(provider: provider, tool: tool, toolContext: toolContext) { stopReasons.append($0) }

        // Awaited before the round's tools run: by the time the loop
        // returns, the stopped hand-over has ended (two never overlap).
        #expect(tool.startedCount == 1)
        #expect(tool.wasCancelled)
        #expect(tool.finishedCount == 0)
        #expect(stopReasons == [ElfAgentLoop.handOverStoppedForFallbackReason])
        #expect(loopResult.toolOutcomes.isEmpty)
        // It may have acted: the turn is never replayed on another model.
        #expect(toolContext.turnEffectLedger.didActOnScreen)
    }

    @Test func aDeclinedReplyStopsAHandOverThatStartedEarly() async throws {
        let toolContext = try makeToolContext()
        let tool = PretendHandOverTool()
        // The hand-over arrived, then the model declined: the finished
        // reply holds no call.
        let declined = LanguageModelResponse(
            text: "", toolCalls: [], assistantContent: [], duration: 0, stopReason: .refusal
        )
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [declined])
        provider.announcesComputerCallsWhileStreaming = true
        provider.callsAnnouncedInsteadOnRequestNumber = [1: [handOverCall()]]
        var stopReasons: [String] = []

        _ = try? await runLoop(provider: provider, tool: tool, toolContext: toolContext) { stopReasons.append($0) }

        #expect(tool.finishedCount == 0)
        #expect(stopReasons == [ElfAgentLoop.handOverStoppedForRefusalReason])
    }

    /// Review fix: Esc while the Elf's reply streams stops the early
    /// hand-over as the user's stop, not as "the reply broke off".
    @Test func escDuringTheReplyIsTheUsersStopNotABrokenReply() async throws {
        let toolContext = try makeToolContext()
        let tool = PretendHandOverTool()
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([handOverCall()]),
        ])
        provider.announcesComputerCallsWhileStreaming = true
        provider.afterAnnouncingCalls = { _ in throw CancellationError() }
        var stopReasons: [String] = []

        _ = try? await runLoop(provider: provider, tool: tool, toolContext: toolContext) { stopReasons.append($0) }

        #expect(tool.finishedCount == 0)
        #expect(stopReasons.isEmpty)
        // A real failure still says so.
        let failingTool = PretendHandOverTool()
        let failingProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([handOverCall()]),
        ])
        failingProvider.announcesComputerCallsWhileStreaming = true
        failingProvider.afterAnnouncingCalls = { _ in throw URLError(.networkConnectionLost) }
        var failureStopReasons: [String] = []
        _ = try? await runLoop(provider: failingProvider, tool: failingTool, toolContext: try makeToolContext()) { failureStopReasons.append($0) }
        #expect(failureStopReasons == [ElfAgentLoop.handOverStoppedForFailedReplyReason])
    }
}
