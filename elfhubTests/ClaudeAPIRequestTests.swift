//
//  ClaudeAPIRequestTests.swift
//  elfhubTests
//
//  Claude's check on edited thinking history: on the models that run it,
//  every direct request asks for a loud failure ("error") under its beta,
//  a conversation the API found changed is sent again with its stale
//  thinking dropped ("drop_block"), and the blocks the API dropped are read
//  from the stream so a run's record can say when it lost its reasoning.
//

import Foundation
import Testing
@testable import elfhub

struct ClaudeAPIRequestTests {

    private func conversationRequest(dropsThinkingThatNoLongerMatchesItsHistory: Bool = false) -> LanguageModelRequest {
        var request = LanguageModelRequest(systemPrompt: "you're an elf", userText: "open Settings")
        request.dropsThinkingThatNoLongerMatchesItsHistory = dropsThinkingThatNoLongerMatchesItsHistory
        return request
    }

    private func prefixMismatchBehavior(inBody body: [String: Any]) -> String? {
        let thinking = body["thinking"] as? [String: Any]
        let blockBinding = thinking?["block_binding"] as? [String: Any]
        return blockBinding?["prefix_mismatch_behavior"] as? String
    }

    @Test func aSonnetFiveFiveRequestAsksForAnEditedHistoryToFailLoudlyUnderItsBeta() {
        let body = ClaudeAPI.buildRequestBody(model: "claude-sonnet-5-5", request: conversationRequest(), isDirectToAnthropic: true)
        let thinking = body["thinking"] as? [String: Any]
        #expect(thinking?["type"] as? String == "adaptive")
        #expect(prefixMismatchBehavior(inBody: body) == "error")

        let betaNamesWithFallback = ClaudeAPI.betaNames(model: "claude-sonnet-5-5", isDirectToAnthropic: true, requestsServerSideFallback: true)
        #expect(betaNamesWithFallback.contains(ClaudeAPI.thinkingBindingControlsBetaHeaderValue))
        #expect(betaNamesWithFallback.contains(ClaudeAPI.serverSideFallbackBetaHeaderValue))
        #expect(ClaudeAPI.thinkingBindingControlsBetaHeaderValue == "thinking-binding-controls-2026-08-01")
        #expect(ClaudeAPI.betaNames(model: "claude-sonnet-5-5", isDirectToAnthropic: true, requestsServerSideFallback: false)
            == [ClaudeAPI.thinkingBindingControlsBetaHeaderValue])
    }

    @Test func aConversationWhoseHistoryChangedSendsDropBlock() {
        let body = ClaudeAPI.buildRequestBody(
            model: "claude-opus-5-5",
            request: conversationRequest(dropsThinkingThatNoLongerMatchesItsHistory: true),
            isDirectToAnthropic: true
        )
        #expect(prefixMismatchBehavior(inBody: body) == "drop_block")
    }

    @Test func anOlderModelOrAnotherEndpointGetsNoBlockBinding() {
        for olderModel in ["claude-sonnet-4-6", "claude-opus-5", "claude-fable-5"] {
            let body = ClaudeAPI.buildRequestBody(model: olderModel, request: conversationRequest(), isDirectToAnthropic: true)
            #expect(body["thinking"] == nil, "\(olderModel)")
            #expect(ClaudeAPI.betaNames(model: olderModel, isDirectToAnthropic: true, requestsServerSideFallback: false).isEmpty, "\(olderModel)")
        }
        // An Anthropic-compatible endpoint that isn't Claude's own may not know the beta.
        let proxiedBody = ClaudeAPI.buildRequestBody(model: "claude-sonnet-5-5", request: conversationRequest(), isDirectToAnthropic: false)
        #expect(proxiedBody["thinking"] == nil)
        #expect(ClaudeAPI.betaNames(model: "claude-sonnet-5-5", isDirectToAnthropic: false, requestsServerSideFallback: false).isEmpty)
    }

    @Test func everyModelThatChecksEditedHistoryIsListed() {
        let checkingModels = [
            "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-1",
            "claude-fable-5-2", "claude-mythos-5-1", "claude-mythos-5-2",
        ]
        for checkingModel in checkingModels {
            #expect(ClaudeAPI.modelChecksEditedThinkingHistory(checkingModel), "\(checkingModel)")
        }
        for notCheckingModel in ["claude-opus-5", "claude-sonnet-5", "claude-fable-5", "claude-haiku-4-5", "claude-opus-4-8"] {
            #expect(!ClaudeAPI.modelChecksEditedThinkingHistory(notCheckingModel), "\(notCheckingModel)")
        }
    }

    @Test func droppedThinkingBlocksAreReadFromMessageStart() {
        var accumulator = AnthropicStreamAccumulator()
        _ = accumulator.consume(sseLine: #"data: {"type":"message_start","message":{"usage":{"input_tokens":10},"input_transformations":[{"type":"thinking_dropped","path":"messages.1.content.0","reason":"prefix_binding_mismatch"}]}}"#)
        #expect(accumulator.droppedThinkingBlocks == [
            LanguageModelDroppedThinkingBlock(messagePath: "messages.1.content.0", reason: "prefix_binding_mismatch"),
        ])
        #expect(accumulator.droppedThinkingBlocks.first?.isFromChangedHistory == true)
    }

    @Test func aFallbacksFinalMessageDeltaReplacesTheDroppedList() {
        var accumulator = AnthropicStreamAccumulator()
        _ = accumulator.consume(sseLine: #"data: {"type":"message_start","message":{"input_transformations":[{"type":"thinking_dropped","path":"messages.1.content.0","reason":"prefix_binding_mismatch"}]}}"#)
        _ = accumulator.consume(sseLine: #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":5},"input_transformations":[{"type":"thinking_dropped","path":"messages.1.content.0","reason":"model_binding_mismatch"}]}"#)
        #expect(accumulator.droppedThinkingBlocks == [
            LanguageModelDroppedThinkingBlock(messagePath: "messages.1.content.0", reason: "model_binding_mismatch"),
        ])
        #expect(accumulator.droppedThinkingBlocks.first?.isFromChangedHistory == false)

        // A message_delta without the array leaves the list as it was.
        var plainAccumulator = AnthropicStreamAccumulator()
        _ = plainAccumulator.consume(sseLine: #"data: {"type":"message_start","message":{"input_transformations":[{"type":"thinking_dropped","path":"messages.3.content.0","reason":"prefix_binding_mismatch"}]}}"#)
        _ = plainAccumulator.consume(sseLine: #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":5}}"#)
        #expect(plainAccumulator.droppedThinkingBlocks.count == 1)
    }

    @Test func unknownEntryTypesAreIgnored() {
        var accumulator = AnthropicStreamAccumulator()
        _ = accumulator.consume(sseLine: #"data: {"type":"message_start","message":{"input_transformations":[{"type":"thinking_mismatch_allowed","path":"messages.1.content.0","reason":"prefix_binding_mismatch"},{"type":"something_new","path":"messages.2.content.0"},{"type":"thinking_dropped","path":"messages.5.content.0","reason":"organization_binding_mismatch"}]}}"#)
        #expect(accumulator.droppedThinkingBlocks == [
            LanguageModelDroppedThinkingBlock(messagePath: "messages.5.content.0", reason: "organization_binding_mismatch"),
        ])
    }

    @Test func onlyTheBoundToADifferentConversationErrorIsSentAgainWithDropBlock() {
        let boundElsewhereBody = #"{"type":"error","error":{"type":"invalid_request_error","message":"messages.3.content.0: Invalid `signature` in `thinking` block. The block is bound to a different conversation. Remove the block, or set `thinking.block_binding.prefix_mismatch_behavior` to \"drop_block\"."}}"#
        #expect(ClaudeAPI.isThinkingBoundToADifferentConversationError(LanguageModelProviderError.httpError(statusCode: 400, body: boundElsewhereBody)))
        // A tampered signature, another 400, another status or another error: not this one.
        let tamperedBody = #"{"type":"error","error":{"type":"invalid_request_error","message":"messages.3.content.0: Invalid `signature` in `thinking` block"}}"#
        #expect(!ClaudeAPI.isThinkingBoundToADifferentConversationError(LanguageModelProviderError.httpError(statusCode: 400, body: tamperedBody)))
        #expect(!ClaudeAPI.isThinkingBoundToADifferentConversationError(LanguageModelProviderError.httpError(statusCode: 500, body: boundElsewhereBody)))
        #expect(!ClaudeAPI.isThinkingBoundToADifferentConversationError(ClaudeAPIError.refused))
    }

    private static let boundElsewhereError = LanguageModelProviderError.httpError(
        statusCode: 400,
        body: #"{"type":"error","error":{"type":"invalid_request_error","message":"The block is bound to a different conversation."}}"#
    )

    @Test func onlyClaudesOwnAPIOnAModelThatChecksIsSentAgain() {
        let request = LanguageModelRequest(systemPrompt: "s", messages: [])
        #expect(ClaudeAPI.shouldResendDroppingStaleThinking(after: Self.boundElsewhereError, request: request, model: "claude-sonnet-5-5", isDirectToAnthropic: true))
        // A proxy or gateway never got the setting: the same body would fail again.
        #expect(!ClaudeAPI.shouldResendDroppingStaleThinking(after: Self.boundElsewhereError, request: request, model: "claude-sonnet-5-5", isDirectToAnthropic: false))
        // A model that doesn't run the check never got it either.
        #expect(!ClaudeAPI.shouldResendDroppingStaleThinking(after: Self.boundElsewhereError, request: request, model: "claude-opus-5", isDirectToAnthropic: true))
        // A request that already dropped isn't sent a third time.
        var droppingRequest = request
        droppingRequest.dropsThinkingThatNoLongerMatchesItsHistory = true
        #expect(!ClaudeAPI.shouldResendDroppingStaleThinking(after: Self.boundElsewhereError, request: droppingRequest, model: "claude-sonnet-5-5", isDirectToAnthropic: true))
    }

    @Test func aRefusedRequestIsSentAgainExactlyOnceWithDropBlock() async throws {
        let request = LanguageModelRequest(systemPrompt: "s", messages: [])
        var sentRequests: [LanguageModelRequest] = []
        // Fails every time: the resend's own failure is thrown, never sent again.
        await #expect(throws: LanguageModelProviderError.self) {
            _ = try await ClaudeAPI.sendResendingOnceWithoutStaleThinking(request, model: "claude-sonnet-5-5", isDirectToAnthropic: true) { requestToSend in
                sentRequests.append(requestToSend)
                throw Self.boundElsewhereError
            }
        }
        #expect(sentRequests.map(\.dropsThinkingThatNoLongerMatchesItsHistory) == [false, true])

        // A resend that succeeds returns its response.
        var attemptCount = 0
        let response = try await ClaudeAPI.sendResendingOnceWithoutStaleThinking(request, model: "claude-sonnet-5-5", isDirectToAnthropic: true) { requestToSend in
            attemptCount += 1
            if !requestToSend.dropsThinkingThatNoLongerMatchesItsHistory { throw Self.boundElsewhereError }
            return LanguageModelResponse(text: "after dropping", toolCalls: [], assistantContent: [], duration: 0)
        }
        #expect(attemptCount == 2)
        #expect(response.text == "after dropping")

        // Through a proxy: sent once, the error thrown as it came.
        var proxiedAttemptCount = 0
        await #expect(throws: LanguageModelProviderError.self) {
            _ = try await ClaudeAPI.sendResendingOnceWithoutStaleThinking(request, model: "claude-sonnet-5-5", isDirectToAnthropic: false) { _ in
                proxiedAttemptCount += 1
                throw Self.boundElsewhereError
            }
        }
        #expect(proxiedAttemptCount == 1)
    }
}
