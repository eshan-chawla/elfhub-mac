//
//  LanguageModelProvider.swift
//  elfhub
//
//  A model-agnostic surface for chat/vision LLMs. CompanionManager talks only
//  to this protocol, so Anthropic, any OpenAI-compatible endpoint (OpenAI,
//  OpenRouter, vLLM, Ollama, LM Studio, llama.cpp), or Google Gemini are all
//  interchangeable — including local models, which are just an API at some
//  base URL.
//
//  Guidance (point / annotate / act) reaches elfhub one of two ways:
//   - native tool calls, for providers configured with tool calling, decoded
//     by ToolCallGuidanceDecoder; or
//   - plain-text tags in the reply, for everything else, decoded by
//     TagGuidanceDecoder.
//  Both produce the same ScreenGuidanceCommands.
//

import Foundation

// MARK: - Capabilities

struct LanguageModelCapabilities {
    /// Whether the model accepts images. When false, callers omit screenshots.
    let supportsVision: Bool
    /// Whether guidance should be requested as native tool calls instead of tags.
    let supportsToolCalling: Bool
    /// Screenshot size limits and coordinate convention for this model.
    let visionProfile: ModelVisionProfile
}

// MARK: - Normalized request model

/// One image handed to the model, with a human-readable label (e.g. the screen
/// description + coordinate space) that also becomes coordinate-space context.
struct LanguageModelImage {
    let data: Data
    let label: String
}

/// One prior plain exchange, replayed so the model has conversational memory.
struct LanguageModelHistoryTurn {
    let userText: String
    let assistantText: String
    /// The elf that answered, when it wasn't the main elf.
    var speakingElfName: String? = nil
}

/// A tool the model may call. `inputSchema` is a JSON Schema object.
struct LanguageModelToolDefinition {
    let name: String
    let description: String
    let inputSchema: [String: Any]
}

/// A tool call the model made. Arguments stay as the raw JSON string the
/// provider returned and are parsed by the consumer.
struct LanguageModelToolCall: Equatable {
    let toolCallIdentifier: String
    let toolName: String
    let argumentsJSON: String
    /// A provider's signature for the call that must be sent back with it
    /// (Gemini's `thoughtSignature`); nil for providers without one.
    var providerSignature: String? = nil
    /// The toolset a call belongs to (Claude's computer toolset calls carry
    /// `toolset_name: "computer"`, which every result must echo); nil for an
    /// ordinary tool.
    var toolsetName: String? = nil

    /// The arguments as a dictionary, or empty when they aren't valid JSON.
    var argumentsDictionary: [String: Any] {
        guard let argumentsData = argumentsJSON.data(using: .utf8),
              let argumentsObject = try? JSONSerialization.jsonObject(with: argumentsData) as? [String: Any] else {
            return [:]
        }
        return argumentsObject
    }
}

/// One piece of a message's content.
enum LanguageModelContentBlock {
    case text(String)
    case image(LanguageModelImage)
    /// A tool call the assistant made (only in assistant messages).
    case toolCall(LanguageModelToolCall)
    /// The result elfhub returns for a tool call (only in user messages).
    case toolResult(toolCallIdentifier: String, toolName: String, resultText: String)
    /// The result of one step on the user's screen during a multi-step run:
    /// what happened, and usually a fresh screenshot.
    case computerToolResult(LanguageModelComputerToolResult)
    /// A Claude content block kept verbatim (e.g. a signed thinking block) so a
    /// follow-up request can replay the assistant turn unchanged. Other
    /// providers ignore it.
    case anthropicRawBlock(String)
    /// A Responses API output item (reasoning, function call, message) kept
    /// verbatim as JSON so the tool follow-up can replay it — reasoning
    /// items carry encrypted content the model needs back. Other providers
    /// ignore it.
    case openAIResponsesRawItem(String)
}

extension LanguageModelContentBlock {
    /// A text block with no words (empty or only whitespace), plain or as
    /// Claude streamed it. Claude refuses one, so it's never sent, and an
    /// assistant turn made only of these said nothing. Anything else —
    /// thinking, a call, a search and its results — is content.
    var isBlankText: Bool {
        switch self {
        case let .text(text):
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case let .anthropicRawBlock(rawBlockJSON):
            guard let rawBlock = try? JSONSerialization.jsonObject(with: Data(rawBlockJSON.utf8)) as? [String: Any],
                  rawBlock["type"] as? String == "text" else { return false }
            return (rawBlock["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .image, .toolCall, .toolResult, .computerToolResult, .openAIResponsesRawItem:
            return false
        }
    }
}

/// What one screen step returns to the model: a short text (what was done
/// and whether the screen changed), optionally a screenshot, whether it
/// failed, and the toolset to echo (Claude's computer toolset).
struct LanguageModelComputerToolResult {
    let toolCallIdentifier: String
    let toolName: String
    let resultText: String
    let image: LanguageModelImage?
    let isError: Bool
    let toolsetName: String?
}

struct LanguageModelMessage {
    enum Role {
        case user
        case assistant
    }

    let role: Role
    let content: [LanguageModelContentBlock]
    /// Set only on an effort message (`effortChange(_:)`): no content, a new
    /// effort level from the next reply on. Claude renders it as a system
    /// message on the models that take one; every other provider, and
    /// other Claude models, leave it out.
    var effortChange: LanguageModelReasoningEffort? = nil

    /// Claude's per-message effort ("Per-message effort"): placed directly
    /// after a user turn with new input, the reply to it and every later one
    /// use `effort`, while the top-level value, and the cached prefix,
    /// stay as they were. Appended, never edited or moved.
    static func effortChange(_ effort: LanguageModelReasoningEffort) -> LanguageModelMessage {
        LanguageModelMessage(role: .user, content: [], effortChange: effort)
    }
}

/// How hard a reasoning model should think before answering. Lower is
/// faster; providers that don't support it ignore it.
enum LanguageModelReasoningEffort: String {
    case low
    case medium
    case high
}

/// Everything needed for a single request, independent of any provider's wire format.
struct LanguageModelRequest {
    /// Room for the reply. Generous on purpose: reasoning models spend part of
    /// it thinking, and a reply cut off mid-sentence (or mid-tool-call) is
    /// worse than a slightly larger cap, which costs nothing unless used.
    static let defaultMaxOutputTokens = 8192

    let systemPrompt: String
    /// The whole conversation in order, ending with the newest user message.
    let messages: [LanguageModelMessage]
    /// Tools the model may call. Empty means tag-based guidance.
    let tools: [LanguageModelToolDefinition]
    let maxOutputTokens: Int
    /// Optional speed/depth trade-off for models that support it (Claude's
    /// `output_config.effort`). Nil leaves the model's default.
    var reasoningEffort: LanguageModelReasoningEffort?
    /// Lets the model search the web itself (Claude's web search tool, run
    /// by the provider) — only asked of providers that support it. Nil: no
    /// built-in search.
    var providerWebSearch: LanguageModelProviderWebSearch?
    /// Offers Claude its computer toolset for a multi-step run on the
    /// user's screen — only sent where it's accepted (direct to Anthropic,
    /// on models that take it).
    var usesAnthropicComputerToolset = false
    /// What the request is for, recorded with its tokens (never sent).
    var usageCategory: LanguageModelUsageCategory = .chat
    /// Claude found this conversation's earlier messages changed since some
    /// of its thinking was written: drop that stale thinking instead of
    /// failing the request (`prefix_mismatch_behavior: "drop_block"`). Set by
    /// the loop that owns the conversation once a response reports such a
    /// drop, and kept for the rest of it; otherwise a changed history fails
    /// loudly ("error"), as Claude's docs advise. Only Claude reads it.
    var dropsThinkingThatNoLongerMatchesItsHistory = false
    /// Asks for progress notes between tool calls (the screen agent's), on
    /// the Claude models that write them; others ignore it.
    var wantsProgressNotes = false

    /// The conversation without effort messages: what providers that don't
    /// take them send.
    var messagesWithoutEffortChanges: [LanguageModelMessage] {
        messages.filter { $0.effortChange == nil }
    }

    init(
        systemPrompt: String,
        messages: [LanguageModelMessage],
        tools: [LanguageModelToolDefinition] = [],
        maxOutputTokens: Int = LanguageModelRequest.defaultMaxOutputTokens,
        reasoningEffort: LanguageModelReasoningEffort? = nil
    ) {
        self.systemPrompt = systemPrompt
        self.messages = messages
        self.tools = tools
        self.maxOutputTokens = maxOutputTokens
        self.reasoningEffort = reasoningEffort
    }

    /// Convenience for the common turn shape: prior plain exchanges, then one
    /// user message made of labeled images followed by the user's text.
    init(
        systemPrompt: String,
        history: [LanguageModelHistoryTurn] = [],
        userText: String,
        images: [LanguageModelImage] = [],
        tools: [LanguageModelToolDefinition] = [],
        maxOutputTokens: Int = LanguageModelRequest.defaultMaxOutputTokens,
        reasoningEffort: LanguageModelReasoningEffort? = nil
    ) {
        var messages: [LanguageModelMessage] = []
        for historyTurn in history {
            messages.append(LanguageModelMessage(role: .user, content: [.text(historyTurn.userText)]))
            messages.append(LanguageModelMessage(role: .assistant, content: [.text(historyTurn.assistantText)]))
        }
        let imageBlocks = images.map { LanguageModelContentBlock.image($0) }
        messages.append(LanguageModelMessage(role: .user, content: imageBlocks + [.text(userText)]))
        self.init(
            systemPrompt: systemPrompt,
            messages: messages,
            tools: tools,
            maxOutputTokens: maxOutputTokens,
            reasoningEffort: reasoningEffort
        )
    }
}

// MARK: - Streaming & response

enum LanguageModelStreamEvent: Equatable {
    /// New text since the previous event — always a delta, never accumulated.
    case textDelta(String)
    /// A screen step (Claude's computer toolset) whose call is complete
    /// while the rest of the reply is still arriving, so it can start now.
    /// It's in the response's tool calls too.
    case toolCallCompleted(LanguageModelToolCall)
    /// The token counts (and the model's own web searches) the provider has
    /// reported so far, sent whenever they change. Not output: nothing shows,
    /// speaks or starts on it. Only `UsageRecordingLanguageModelProvider`
    /// reads it, to count a request that ends without an answer (stopped,
    /// refused, broken mid-stream), which the provider bills all the same.
    case usageReported(LanguageModelUsage, providerWebSearchCount: Int)
    /// Sent once by `UsageRecordingLanguageModelProvider`, just before it
    /// throws, when a request failed after reporting usage (stopped, broken
    /// mid-stream): what it recorded for that cut-off round, priced. A
    /// response that arrives never gets it, so nothing counts it twice; the
    /// agent loop passes it to `onModelRoundUsage`.
    case cutOffRoundUsage(LanguageModelUsage, pricing: LanguageModelRequestPricing?)
    /// A short note the model wrote between tool calls about what it's
    /// doing (Claude's thinking `display: "updates"`), for the user to see.
    /// Not part of the reply's text; the block itself stays in the response.
    case progressNote(String)
    /// Claude declined partway and a fallback model restarts the reply
    /// (a `fallback` block): every tool call before it no longer exists.
    case replyRestartedOnFallbackModel
}

/// Decides when a provider's stream loop should send `.usageReported`: only
/// when the counts differ from the last ones sent, and never for no counts
/// or all zeros (a stop before any report must record nothing).
struct LanguageModelUsageReportTracker {
    private var lastReportedUsage: LanguageModelUsage?
    private var lastReportedProviderWebSearchCount = 0

    mutating func eventIfChanged(usage: LanguageModelUsage?, providerWebSearchCount: Int) -> LanguageModelStreamEvent? {
        guard let usage, usage != LanguageModelUsage() else { return nil }
        if usage == lastReportedUsage, providerWebSearchCount == lastReportedProviderWebSearchCount { return nil }
        lastReportedUsage = usage
        lastReportedProviderWebSearchCount = providerWebSearchCount
        return .usageReported(usage, providerWebSearchCount: providerWebSearchCount)
    }
}

/// Why the model stopped, normalized across providers.
/// The model's own web search, for one request.
struct LanguageModelProviderWebSearch: Equatable {
    /// How many searches the model may run within one request.
    var maximumSearchesPerRequest: Int
}

enum LanguageModelStopReason: Equatable {
    /// Finished its reply.
    case endOfTurn
    /// Stopped to wait for tool results.
    case toolUse
    /// Ran out of output tokens: the reply (or a tool call) may be cut off.
    case outputTokenLimit
    /// The server paused a long turn; sending the turn back continues it.
    case pausedByServer
    /// Declined to answer (safety filter or refusal).
    case refusal
    /// Anything else the provider reported, kept for the log.
    case other(String)
}

/// Token counts for one request, when the provider reports them. Cache
/// counts show whether prompt caching is working. The same for every
/// provider: `inputTokens` is the input that was neither read from nor
/// written to the cache (Claude reports it that way; OpenAI and Gemini count
/// cached tokens inside their input total, so their readers subtract them).
struct LanguageModelUsage: Equatable {
    var inputTokens = 0
    var outputTokens = 0
    var cacheReadInputTokens = 0
    var cacheCreationInputTokens = 0
    /// What the provider says the request cost, when it says (OpenRouter).
    var reportedCostInDollars: Double? = nil

    /// Every input token, cached or not.
    var totalInputTokens: Int { inputTokens + cacheReadInputTokens + cacheCreationInputTokens }
}

/// What a model request was for, so Settings › General can say where the
/// tokens went.
enum LanguageModelUsageCategory: String, Codable, CaseIterable, Identifiable {
    /// Questions and chats (spoken or typed).
    case chat
    /// Turns that worked on the screen step by step.
    case screenWork
    /// Elfs' background tasks.
    case backgroundTask
    /// The main Elf's memory folding chats into user.md.
    case memory
    /// Cleaning up Dictate takes before they're typed.
    case dictation
    /// Anything else (deciding whether a request is a task, …).
    case other

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .chat: return String(localized: "Chats", comment: "Settings › Usage and limits: usage category.")
        case .screenWork: return String(localized: "Screen work", comment: "Settings › Usage and limits: usage category.")
        case .backgroundTask: return String(localized: "Background tasks", comment: "Settings › Usage and limits: usage category.")
        case .memory: return String(localized: "Memory", comment: "Settings › Usage and limits: usage category.")
        case .dictation: return String(localized: "Dictation", comment: "Settings › Usage and limits: usage category.")
        case .other: return String(localized: "Other", comment: "Settings › Usage and limits: usage category.")
        }
    }
}

struct LanguageModelResponse {
    /// The full reply text.
    let text: String
    /// Tool calls the model made, in order.
    let toolCalls: [LanguageModelToolCall]
    /// The assistant turn as the provider produced it, for replaying in a
    /// follow-up request (e.g. after returning tool results).
    let assistantContent: [LanguageModelContentBlock]
    let duration: TimeInterval
    /// Why the model stopped; nil when the provider didn't say.
    var stopReason: LanguageModelStopReason? = nil
    var usage: LanguageModelUsage? = nil
    /// Searches the model ran itself (its built-in web search), and the
    /// addresses they found.
    var providerWebSearchCount = 0
    var providerWebSearchResultURLs: [URL] = []
    /// What this response cost, set by the usage-recording wrapper with the
    /// same pricing the usage ledger uses; nil when nothing priced it.
    var pricedRequest: LanguageModelRequestPricing? = nil
    /// Earlier thinking Claude dropped before the model read this request
    /// (its `input_transformations`): the model worked without that
    /// reasoning. Empty for every other provider.
    var droppedThinkingBlocks: [LanguageModelDroppedThinkingBlock] = []

}

/// One earlier thinking block Claude left out of a request, and why.
struct LanguageModelDroppedThinkingBlock: Equatable, Sendable {
    /// Claude's reason when the conversation before the block changed since
    /// it was written — elfhub's own doing, unlike a model switch
    /// ("model_binding_mismatch") or another account's block.
    static let changedHistoryReason = "prefix_binding_mismatch"

    /// Where the block sat in the request, e.g. "messages.7.content.0".
    let messagePath: String
    /// Claude's reason, kept as sent ("prefix_binding_mismatch", …).
    let reason: String

    var isFromChangedHistory: Bool { reason == Self.changedHistoryReason }
}

// MARK: - Provider protocol

protocol LanguageModelProvider {
    /// Shown in the picker, e.g. "Claude Sonnet" or "Llama 3 (local)".
    var displayName: String { get }
    var capabilities: LanguageModelCapabilities { get }

    /// Streams the model's reply. `onStreamEvent` fires on the main actor as
    /// text arrives (deltas only); the full text and any tool calls are
    /// returned at the end.
    func streamResponse(
        _ request: LanguageModelRequest,
        onStreamEvent: @MainActor @Sendable (LanguageModelStreamEvent) -> Void
    ) async throws -> LanguageModelResponse

    /// Whether the model can search the web itself when a request asks
    /// (`LanguageModelRequest.providerWebSearch`).
    var supportsProviderWebSearch: Bool { get }

    /// Whether the model takes Claude's computer toolset (else a run on the
    /// screen uses elfhub's own perform_screen_action).
    var supportsAnthropicComputerToolset: Bool { get }

    /// Whether `keepPromptCacheWarm` sends anything (Claude's own API only).
    var supportsPromptCacheKeepAlive: Bool { get }

    /// Sends `request` again with no output, only so its cached prefix stays
    /// warm through a long wait; returns the usage billed (cache reads), or
    /// nil when nothing was sent.
    @discardableResult
    func keepPromptCacheWarm(for request: LanguageModelRequest) async throws -> LanguageModelUsage?
}

extension LanguageModelProvider {
    var supportsProviderWebSearch: Bool { false }
    var supportsAnthropicComputerToolset: Bool { false }
    var supportsPromptCacheKeepAlive: Bool { false }
    @discardableResult
    func keepPromptCacheWarm(for request: LanguageModelRequest) async throws -> LanguageModelUsage? { nil }
    var supportsVision: Bool { capabilities.supportsVision }
}

// MARK: - Shared helpers

enum LanguageModelWireFormatSupport {
    /// The API rejects requests whose declared media type doesn't match the
    /// bytes: screen captures are JPEG, pasted images may be PNG.
    static func detectImageMediaType(for imageData: Data) -> String {
        if imageData.count >= 4 {
            let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
            if [UInt8](imageData.prefix(4)) == pngSignature { return "image/png" }
        }
        return "image/jpeg"
    }

    /// Joins a base URL and a path, tolerating a trailing slash on the base.
    static func url(byAppending path: String, to baseURL: String) -> URL? {
        let trimmedBaseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        return URL(string: trimmedBaseURL + path)
    }

    /// A request body's bytes, with its keys sorted. Swift doesn't keep a
    /// dictionary's keys in any set order, so two builds of the same request
    /// could differ by key order alone, and a provider's prompt cache only
    /// reads back a prefix whose bytes are the same as before.
    static func requestBodyData(for jsonObject: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: jsonObject, options: [.sortedKeys])
    }
}

// MARK: - Shared error

enum LanguageModelProviderError: LocalizedError {
    case invalidResponse
    case httpError(statusCode: Int, body: String)
    case missingConfiguration(String)
    /// The server reported an error partway through a streamed reply (for
    /// example "overloaded"), so what arrived is incomplete.
    case streamFailed(String)
    /// The model declined to answer (a safety or content filter) and said
    /// nothing at all, so there's no reply to show.
    case declined(providerName: String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return String(
                localized: "The model's answer couldn't be read. Try again, or choose another model in Settings.",
                comment: "Error shown when a model's reply can't be read."
            )
        case let .httpError(statusCode, body):
            return String(
                localized: "Model API error (\(statusCode)): \(body)",
                comment: "Error shown when a model service fails; status code and its words."
            )
        case let .missingConfiguration(detail):
            return String(
                localized: "Model provider is not configured: \(detail)",
                comment: "Error shown when the model isn't set up; what's missing."
            )
        case let .streamFailed(detail):
            return String(
                localized: "The model's reply was interrupted (\(detail)). Try again.",
                comment: "Error shown when a model's reply breaks off."
            )
        case let .declined(providerName):
            return String(
                localized: "\(providerName) declined this request. Ask in different words, or choose another model.",
                comment: "Error shown when a model refuses a request; the provider's name."
            )
        }
    }

    /// The words an Elf (a model) is given for this failure, when it is passed on to one: the wording it always
    /// had. `errorDescription` speaks to the person and tells them what to do; an Elf only needs what happened.
    nonisolated var wordingForAnElf: String {
        switch self {
        case .invalidResponse:
            return "The model returned an invalid response."
        case let .streamFailed(detail):
            return "The model's reply was interrupted: \(detail)"
        case let .declined(providerName):
            return "\(providerName) declined this request."
        case let .httpError(statusCode, body):
            return "Model API error (\(statusCode)): \(body)"
        case let .missingConfiguration(detail):
            return "Model provider is not configured: \(detail)"
        }
    }

    /// The `missingConfiguration` detail for a Claude or Gemini model with no
    /// key. Built in one place so `isMissingAPIKeyDetail` can tell it from a
    /// bad address (Add a model says "Add its API key." instead).
    // Not localized: `isMissingAPIKeyDetail` recognizes it by its English words.
    static func missingAPIKeyDetail(serviceName: String) -> String {
        "add your \(serviceName) API key in Settings, under Models"
    }

    static func isMissingAPIKeyDetail(_ detail: String) -> Bool {
        detail.hasPrefix("add your ") && detail.hasSuffix(" API key in Settings, under Models")
    }
}

/// How a model failure is described when it reaches an Elf (a model) — a screen agent's report, a kit check, a task's
/// failure — rather than the person. The person's words say "we" for elfhub and add what to do next; a model told
/// "we couldn't…" wouldn't know who "we" is, so it keeps the wording it always had.
nonisolated enum LanguageModelFailureWordingForElfs {
    static func description(of error: Error) -> String {
        if let providerError = error as? LanguageModelProviderError {
            return providerError.wordingForAnElf
        }
        if let claudeError = error as? ClaudeAPIError {
            return claudeError.wordingForAnElf
        }
        if let planUsageError = error as? ChatGPTPlanUsageError {
            return planUsageError.wordingForAnElf
        }
        if let signInError = error as? ChatGPTPlanSignInError {
            return signInError.wordingForAnElf
        }
        return error.localizedDescription
    }
}

// MARK: - Retrying a request before anything streams

/// When and how long to wait before retrying a request that failed before
/// any reply arrived: rate limits, overloaded or briefly unavailable
/// servers, and dropped connections. Once text has streamed to the user, a
/// failure is never retried — the user would hear the start twice.
extension LanguageModelProviderError {
    /// A reply that was stopped by the model's own filter before it said
    /// anything (Gemini's SAFETY, OpenAI's content_filter) becomes an error
    /// the user can read, like Claude's refusal, instead of an empty bubble.
    static func throwIfDeclinedWithoutAnswer(
        stopReason: LanguageModelStopReason?,
        text: String,
        toolCalls: [LanguageModelToolCall],
        providerName: String
    ) throws {
        guard stopReason == .refusal,
              text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              toolCalls.isEmpty else { return }
        throw LanguageModelProviderError.declined(providerName: providerName)
    }
}

/// The one URLSession every model request goes through. Providers are
/// built fresh for each turn; a session each meant a new, never-released
/// session per turn and no connection or TLS reuse between turns.
nonisolated enum LanguageModelURLSession {
    static let shared: URLSession = {
        // .default rather than .ephemeral so TLS session tickets are kept:
        // a full handshake on every request caused transient -1200 errors
        // with large image payloads. Nothing is cached on disk, no cookies.
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 300
        // Offline, fail at once instead of showing "thinking" for up to five
        // minutes while the request waits for a connection.
        configuration.waitsForConnectivity = false
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()
}

enum LanguageModelRetryPolicy {

    /// The first try plus two retries.
    static let maximumAttemptCount = 3
    /// Never wait longer than this between tries, whatever the server asks.
    static let maximumDelayBeforeRetryInSeconds: Double = 8

    /// Errors that waiting can fix: timeouts, conflicts, rate limits and a
    /// busy or briefly unreachable server — including the 520–524 errors a
    /// CDN in front of the API returns. 501 and 505 never fix themselves.
    static func shouldRetry(statusCode: Int) -> Bool {
        [408, 409, 429, 500, 502, 503, 504, 520, 521, 522, 523, 524, 529].contains(statusCode)
    }

    static func isRetryableTransportError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        return [.timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed]
            .contains(urlError.code)
    }

    /// How long a screen round waits before it's sent again after its reply
    /// broke off mid-stream: one entry per retry (so two retries at most).
    static let screenRoundMidStreamRetryDelaysInSeconds: [Double] = [2, 6]

    /// Whether a reply that broke off after it began streaming may be asked
    /// for again unchanged: the service busy or failing for a moment
    /// (Claude's `overloaded_error`, `api_error`, `timeout_error` events) or
    /// the connection dropping. Never a rejected request, a refusal, a stop,
    /// or a rate limit (a spend cap keeps failing).
    static func isTransientStreamFailure(_ error: Error) -> Bool {
        if case let LanguageModelProviderError.streamFailed(streamErrorDetail) = error {
            let transientStreamErrorTypes = ["overloaded_error", "api_error", "timeout_error"]
            return transientStreamErrorTypes.contains { streamErrorDetail.hasPrefix($0) }
        }
        return isRetryableTransportError(error)
    }

    /// Seconds to wait before attempt `attemptNumber + 1` (attempts count
    /// from 1). Honors a numeric `retry-after` header when the server sends
    /// one, otherwise backs off 0.5 s, then 1.5 s.
    static func delayBeforeRetry(afterAttempt attemptNumber: Int, retryAfterHeaderValue: String?) -> Double {
        if let retryAfterHeaderValue,
           let retryAfterSeconds = Double(retryAfterHeaderValue.trimmingCharacters(in: .whitespaces)),
           retryAfterSeconds >= 0 {
            return min(retryAfterSeconds, maximumDelayBeforeRetryInSeconds)
        }
        let backoffSeconds = 0.5 * pow(3, Double(max(attemptNumber - 1, 0)))
        return min(backoffSeconds, maximumDelayBeforeRetryInSeconds)
    }
}

enum LanguageModelHTTPStreaming {

    /// Opens a streaming request, retrying (per LanguageModelRetryPolicy)
    /// while the server answers with a retryable status or the connection
    /// fails before any byte of the reply arrives. A non-retryable error
    /// status throws `httpError` with the server's message.
    /// `shouldRetryErrorResponse` lets a provider refuse retries for errors
    /// that waiting won't fix even though their status is usually
    /// retryable (a ChatGPT plan's usage limit is a 429).
    static func openStream(
        _ urlRequest: URLRequest,
        using session: URLSession,
        providerName: String,
        shouldRetryErrorResponse: ((_ statusCode: Int, _ responseBody: String) -> Bool)? = nil
    ) async throws -> URLSession.AsyncBytes {
        var attemptNumber = 1
        while true {
            try Task.checkCancellation()
            let byteStream: URLSession.AsyncBytes
            let response: URLResponse
            do {
                (byteStream, response) = try await session.bytes(for: urlRequest)
            } catch {
                guard attemptNumber < LanguageModelRetryPolicy.maximumAttemptCount,
                      LanguageModelRetryPolicy.isRetryableTransportError(error) else { throw error }
                let delayInSeconds = LanguageModelRetryPolicy.delayBeforeRetry(afterAttempt: attemptNumber, retryAfterHeaderValue: nil)
                print("🔁 \(providerName): connection failed (\(error.localizedDescription)); retrying in \(delayInSeconds)s")
                try await Task.sleep(nanoseconds: UInt64(delayInSeconds * 1_000_000_000))
                attemptNumber += 1
                continue
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                throw LanguageModelProviderError.invalidResponse
            }
            if (200...299).contains(httpResponse.statusCode) {
                return byteStream
            }

            var errorBodyLines: [String] = []
            for try await line in byteStream.lines {
                errorBodyLines.append(line)
            }
            let errorBody = errorBodyLines.joined(separator: "\n")

            let isRetryableErrorResponse = shouldRetryErrorResponse?(httpResponse.statusCode, errorBody)
                ?? LanguageModelRetryPolicy.shouldRetry(statusCode: httpResponse.statusCode)
            guard attemptNumber < LanguageModelRetryPolicy.maximumAttemptCount, isRetryableErrorResponse else {
                throw LanguageModelProviderError.httpError(statusCode: httpResponse.statusCode, body: errorBody)
            }
            let delayInSeconds = LanguageModelRetryPolicy.delayBeforeRetry(
                afterAttempt: attemptNumber,
                retryAfterHeaderValue: httpResponse.value(forHTTPHeaderField: "retry-after")
            )
            print("🔁 \(providerName): HTTP \(httpResponse.statusCode); retrying in \(delayInSeconds)s")
            try await Task.sleep(nanoseconds: UInt64(delayInSeconds * 1_000_000_000))
            attemptNumber += 1
        }
    }
}
