//
//  PromptCacheKeepAliveTests.swift
//  elfhub
//
//  Claude's prompt cache lasts 5 minutes from its last use. While the
//  screen agent waits longer than that, the round's request is sent again
//  every 270 s with no output (max_tokens 0, not streamed — Claude's
//  documented pre-warming), so the next round reads the cache instead of
//  writing it again. Only Claude's own API does it; Esc stops it.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct PromptCacheKeepAliveTests {

    private func waitCall(_ identifier: String, seconds: Int) -> LanguageModelToolCall {
        LanguageModelToolCall(toolCallIdentifier: identifier, toolName: "wait", argumentsJSON: #"{"duration":\#(seconds)}"#, toolsetName: "computer")
    }

    private func makeSession(screen: FakeComputerUseScreen) -> ComputerUseSession {
        ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .standard
        )
    }

    private func runLoop(provider: ScriptedLanguageModelProvider, session: ComputerUseSession) async throws {
        _ = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "you act on the screen", userText: "wait for the download"),
            languageModelProvider: provider,
            toolRegistry: ElfToolRegistry(tools: []),
            toolContext: nil,
            guidanceToolNames: [],
            maximumRounds: 4,
            computerUseExecutor: session,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
    }

    // MARK: - When

    @Test func keepAliveOffsetsForTenMinutes() {
        #expect(PromptCacheKeepAlivePlanner.keepAliveOffsets(forWaitSeconds: 600) == [270, 540])
        #expect(PromptCacheKeepAlivePlanner.keepAliveOffsets(forWaitSeconds: 300) == [270])
        // Strictly before the wait ends: the next round uses the cache itself.
        #expect(PromptCacheKeepAlivePlanner.keepAliveOffsets(forWaitSeconds: 270) == [])
        #expect(PromptCacheKeepAlivePlanner.keepAliveOffsets(forWaitSeconds: 120) == [])
        // Counted from the cache's last use, not the wait's start.
        #expect(PromptCacheKeepAlivePlanner.keepAliveOffsets(forWaitSeconds: 100, secondsSinceCacheLastUsed: 200) == [70])
        #expect(PromptCacheKeepAlivePlanner.keepAliveOffsets(forWaitSeconds: 300, secondsSinceCacheLastUsed: 280) == [0, 270])
    }

    // MARK: - What

    @Test func theKeepAliveIsTheSameRequestWithNoOutputAndNoStream() throws {
        var request = LanguageModelRequest(systemPrompt: "you act on the screen", userText: "wait for the download")
        request.reasoningEffort = .medium
        let streamedBody = ClaudeAPI.buildRequestBody(model: "claude-opus-5-5", request: request, isDirectToAnthropic: true)
        let keepAliveBody = ClaudeAPI.keepAliveRequestBody(model: "claude-opus-5-5", request: request)
        #expect(keepAliveBody["max_tokens"] as? Int == 0)
        #expect(keepAliveBody["stream"] as? Bool == false)
        // Everything the cache is keyed on — and the thinking and effort — is unchanged.
        var keepAliveBodyAsSent = keepAliveBody
        keepAliveBodyAsSent["max_tokens"] = streamedBody["max_tokens"]
        keepAliveBodyAsSent["stream"] = streamedBody["stream"]
        #expect(try LanguageModelWireFormatSupport.requestBodyData(for: keepAliveBodyAsSent) == LanguageModelWireFormatSupport.requestBodyData(for: streamedBody))
    }

    @Test func aKeepAliveResponsesUsageIsRead() {
        let usage = ClaudeAPI.usage(fromMessageResponseJSON: [
            "stop_reason": "max_tokens",
            "usage": ["input_tokens": 12, "output_tokens": 0, "cache_read_input_tokens": 40_000, "cache_creation_input_tokens": 0],
        ])
        #expect(usage == LanguageModelUsage(inputTokens: 12, outputTokens: 0, cacheReadInputTokens: 40_000, cacheCreationInputTokens: 0))
    }

    // MARK: - During a run

    @Test func aLongWaitSendsKeepAlivesWithZeroOutputTokens() async throws {
        let screen = FakeComputerUseScreen()
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([waitCall("w1", seconds: 300), waitCall("w2", seconds: 300)]),
            ScriptedLanguageModelProvider.reply("it finished downloading."),
        ])
        provider.supportsPromptCacheKeepAlive = true
        try await runLoop(provider: provider, session: makeSession(screen: screen))
        // 600 s of waiting after the first round's request: kept warm at 270 and 540.
        #expect(provider.keepAliveRequests.count == 2)
        #expect(screen.waitedSeconds == [270, 30, 240, 60])
        // Each is the round's own request, unchanged (Claude reads it as the cached prefix).
        let firstRoundRequest = try #require(provider.receivedRequests.first)
        for keepAliveRequest in provider.keepAliveRequests {
            #expect(keepAliveRequest.messages.count == firstRoundRequest.messages.count)
            #expect(keepAliveRequest.systemPrompt == firstRoundRequest.systemPrompt)
        }
        // A wait still counts as the time asked for.
        #expect(provider.receivedRequests.count == 2)
    }

    /// Time outside waits (steps, the model's own reply) counts from the
    /// request that last used the cache: a keep-alive goes 270 s after it.
    @Test func timeBeforeAWaitCountsTowardTheKeepAlive() async throws {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        var keepAlivesSent = 0
        session.modelRequestWasSent(keepingPromptCacheWarmWith: { keepAlivesSent += 1 })
        screen.advanceClock(bySeconds: 200)
        _ = await session.runStep([waitCall("w1", seconds: 100)])
        #expect(keepAlivesSent == 1)
        #expect(screen.waitedSeconds == [70, 30])
    }

    /// Past the cache's 5 minutes a keep-alive would write the cache, not
    /// read it: none is sent.
    @Test func noKeepAliveOnceTheCacheHasExpired() async throws {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        var keepAlivesSent = 0
        session.modelRequestWasSent(keepingPromptCacheWarmWith: { keepAlivesSent += 1 })
        screen.advanceClock(bySeconds: 320)
        _ = await session.runStep([waitCall("w1", seconds: 300)])
        #expect(keepAlivesSent == 0)
        #expect(screen.waitedSeconds == [300])
    }

    @Test func noKeepAliveForShortWaits() async throws {
        let screen = FakeComputerUseScreen()
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([waitCall("w1", seconds: 200)]),
            ScriptedLanguageModelProvider.toolCalls([waitCall("w2", seconds: 200)]),
            ScriptedLanguageModelProvider.reply("done."),
        ])
        provider.supportsPromptCacheKeepAlive = true
        try await runLoop(provider: provider, session: makeSession(screen: screen))
        // Each round's own request used the cache in between.
        #expect(provider.keepAliveRequests.isEmpty)
        #expect(screen.waitedSeconds == [200, 200])
    }

    @Test func escStopsKeepAlives() async throws {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        var keepAlivesSent = 0
        let waitTask = Task { @MainActor in
            await session.runStep([waitCall("w1", seconds: 300), waitCall("w2", seconds: 300)])
        }
        session.modelRequestWasSent(keepingPromptCacheWarmWith: {
            keepAlivesSent += 1
            // The user presses Esc while the first keep-alive is out.
            waitTask.cancel()
        })
        let stepResult = await waitTask.value
        #expect(keepAlivesSent == 1)
        #expect(screen.waitedSeconds == [270])
        #expect(stepResult.ending == .stopNow(spokenReason: nil))
    }

    @Test func otherProvidersSendNothing() async throws {
        let screen = FakeComputerUseScreen()
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([waitCall("w1", seconds: 300)]),
            ScriptedLanguageModelProvider.reply("done."),
        ])
        try await runLoop(provider: provider, session: makeSession(screen: screen))
        #expect(provider.keepAliveRequests.isEmpty)
        // The wait isn't split either.
        #expect(screen.waitedSeconds == [300])
    }
}
