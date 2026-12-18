//
//  ScriptedLanguageModelProvider.swift
//  elfhubTests
//
//  A language model for tests: answers each request with the next scripted
//  response (streaming its text as one delta) and keeps every request it
//  was sent, so a test can check what the model saw.
//

import Foundation
@testable import elfhub

final class ScriptedLanguageModelProvider: LanguageModelProvider {
    let displayName = "Scripted model"
    let capabilities: LanguageModelCapabilities
    private var scriptedResponses: [LanguageModelResponse]
    private(set) var receivedRequests: [LanguageModelRequest] = []
    /// Runs before each response is returned (e.g. to cancel the task).
    var beforeEachResponse: (() -> Void)?
    /// How long each answer takes (to test time limits).
    var responseDelayInSeconds: Double = 0
    /// Like Claude: announce each tool call, in order, as soon as it's
    /// complete (the loop starts only the screen calls), then keep
    /// "streaming" this long before the reply ends (so work started on the
    /// announced calls can be seen).
    var announcesComputerCallsWhileStreaming = false
    var afterAnnouncingCalls: (@MainActor (_ requestNumber: Int) async throws -> Void)?
    var streamingTimeAfterAnnouncedCallsInSeconds: Double = 0
    /// How many screen steps had been done when each reply ended.
    var onReplyEnded: (() -> Void)?
    /// Fails this request (1 = the first) with this error instead of answering.
    var errorToThrowOnRequestNumber: (requestNumber: Int, error: Error)?
    /// Sent just before `errorToThrowOnRequestNumber` throws (e.g. the usage
    /// a provider had reported before the request was stopped).
    var streamEventsBeforeError: [LanguageModelStreamEvent] = []
    /// Like the real providers: report the response's usage while streaming,
    /// before the response is returned.
    var reportsUsageWhileStreaming = false
    /// Every request whose number is listed throws `errorToThrowOnEveryListedRequest`
    /// (without consuming a scripted response).
    var errorToThrowOnRequestNumbers: Set<Int> = []
    var errorToThrowOnEveryListedRequest: Error?

    /// Whether it can search the web itself (like Claude with its web
    /// search tool).
    let supportsProviderWebSearch: Bool

    init(scriptedResponses: [LanguageModelResponse], supportsToolCalling: Bool = true, supportsProviderWebSearch: Bool = false) {
        self.scriptedResponses = scriptedResponses
        self.supportsProviderWebSearch = supportsProviderWebSearch
        self.capabilities = LanguageModelCapabilities(
            supportsVision: false,
            supportsToolCalling: supportsToolCalling,
            visionProfile: .genericVisionModel(coordinateConvention: .imagePixels)
        )
    }

    func streamResponse(
        _ request: LanguageModelRequest,
        onStreamEvent: @MainActor @Sendable (LanguageModelStreamEvent) -> Void
    ) async throws -> LanguageModelResponse {
        receivedRequests.append(request)
        beforeEachResponse?()
        if let errorToThrowOnEveryListedRequest, errorToThrowOnRequestNumbers.contains(receivedRequests.count) {
            throw errorToThrowOnEveryListedRequest
        }
        if let errorToThrowOnRequestNumber, errorToThrowOnRequestNumber.requestNumber == receivedRequests.count {
            for streamEventBeforeError in streamEventsBeforeError {
                onStreamEvent(streamEventBeforeError)
            }
            throw errorToThrowOnRequestNumber.error
        }
        if responseDelayInSeconds > 0 {
            try await Task.sleep(nanoseconds: UInt64(responseDelayInSeconds * 1_000_000_000))
        }
        guard !scriptedResponses.isEmpty else {
            return Self.reply("(no more scripted replies)")
        }
        let scriptedResponse = scriptedResponses.removeFirst()
        if reportsUsageWhileStreaming, let scriptedUsage = scriptedResponse.usage {
            onStreamEvent(.usageReported(scriptedUsage, providerWebSearchCount: scriptedResponse.providerWebSearchCount))
        }
        if !scriptedResponse.text.isEmpty {
            onStreamEvent(.textDelta(scriptedResponse.text))
        }
        if announcesComputerCallsWhileStreaming {
            for toolCall in scriptedResponse.toolCalls {
                onStreamEvent(.toolCallCompleted(toolCall))
            }
            try await afterAnnouncingCalls?(receivedRequests.count)
            if streamingTimeAfterAnnouncedCallsInSeconds > 0 {
                try await Task.sleep(nanoseconds: UInt64(streamingTimeAfterAnnouncedCallsInSeconds * 1_000_000_000))
            }
        }
        onReplyEnded?()
        return scriptedResponse
    }

    /// A plain text reply.
    static func reply(_ replyText: String) -> LanguageModelResponse {
        LanguageModelResponse(text: replyText, toolCalls: [], assistantContent: [.text(replyText)], duration: 0, stopReason: .endOfTurn)
    }

    /// A reply that calls tools (with optional text before the calls).
    static func toolCalls(_ toolCalls: [LanguageModelToolCall], text replyText: String = "") -> LanguageModelResponse {
        let textBlocks: [LanguageModelContentBlock] = replyText.isEmpty ? [] : [.text(replyText)]
        return LanguageModelResponse(
            text: replyText,
            toolCalls: toolCalls,
            assistantContent: textBlocks + toolCalls.map { LanguageModelContentBlock.toolCall($0) },
            duration: 0,
            stopReason: .toolUse
        )
    }

    static func toolCall(_ toolName: String, _ arguments: [String: Any]) -> LanguageModelToolCall {
        let argumentsJSON = (try? JSONSerialization.data(withJSONObject: arguments)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return LanguageModelToolCall(toolCallIdentifier: "call-\(UUID().uuidString.prefix(8))", toolName: toolName, argumentsJSON: argumentsJSON)
    }
}
