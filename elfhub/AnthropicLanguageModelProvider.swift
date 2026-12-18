//
//  AnthropicLanguageModelProvider.swift
//  elfhub
//
//  Adapts ClaudeAPI to the LanguageModelProvider protocol (direct calls with
//  the user's own key).
//

import Foundation

final class AnthropicLanguageModelProvider: LanguageModelProvider {
    let displayName: String
    let capabilities: LanguageModelCapabilities

    private let claudeAPI: ClaudeAPI

    init(claudeAPI: ClaudeAPI, displayName: String, capabilities: LanguageModelCapabilities) {
        self.claudeAPI = claudeAPI
        self.displayName = displayName
        self.capabilities = capabilities
    }

    /// Claude's web search tool runs on Anthropic's servers, so only when
    /// talking to the Claude API itself with the user's key.
    var supportsProviderWebSearch: Bool { claudeAPI.isDirectToAnthropic }

    /// Claude's computer toolset, for multi-step runs on the screen: only on
    /// the Claude API itself, for models that take it.
    var supportsAnthropicComputerToolset: Bool {
        claudeAPI.isDirectToAnthropic && ClaudeAPI.supportsComputerToolset(model: claudeAPI.model)
    }

    /// Claude's pre-warming (max_tokens 0) only on the Claude API itself.
    var supportsPromptCacheKeepAlive: Bool { claudeAPI.isDirectToAnthropic }

    @discardableResult
    func keepPromptCacheWarm(for request: LanguageModelRequest) async throws -> LanguageModelUsage? {
        try await claudeAPI.keepPromptCacheWarm(for: request)
    }

    func streamResponse(
        _ request: LanguageModelRequest,
        onStreamEvent: @MainActor @Sendable (LanguageModelStreamEvent) -> Void
    ) async throws -> LanguageModelResponse {
        try await claudeAPI.streamMessages(request, onStreamEvent: onStreamEvent)
    }
}
