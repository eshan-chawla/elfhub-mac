//
//  GeminiLanguageModelProvider.swift
//  elfhub
//
//  Talks to Google's Gemini API (generativelanguage.googleapis.com), whose
//  request/response shape differs from OpenAI's: a systemInstruction block,
//  "contents" with user/model roles, inline base64 images, function calling via
//  functionDeclarations / functionCall / functionResponse parts, and SSE
//  responses under candidates[].content.parts[].
//

import Foundation

final class GeminiLanguageModelProvider: LanguageModelProvider {
    let displayName: String
    let capabilities: LanguageModelCapabilities

    private let baseURL: String
    private let apiKey: String
    private let model: String
    private let session: URLSession

    /// - Parameters:
    ///   - baseURL: e.g. "https://generativelanguage.googleapis.com/v1beta".
    init(displayName: String, baseURL: String, apiKey: String, model: String, capabilities: LanguageModelCapabilities) {
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        self.apiKey = apiKey
        self.model = model
        self.displayName = displayName
        self.capabilities = capabilities

        self.session = LanguageModelURLSession.shared
    }

    func streamResponse(
        _ request: LanguageModelRequest,
        onStreamEvent: @MainActor @Sendable (LanguageModelStreamEvent) -> Void
    ) async throws -> LanguageModelResponse {
        let startTime = Date()

        let endpoint = "\(baseURL)/models/\(model):streamGenerateContent?alt=sse"
        guard let url = URL(string: endpoint) else {
            // Not localized: the detail also goes to an Elf (`wordingForAnElf`).
            throw LanguageModelProviderError.missingConfiguration("invalid Gemini base URL")
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        let body = Self.buildRequestBody(request: request, includeImages: capabilities.supportsVision)
        urlRequest.httpBody = try LanguageModelWireFormatSupport.requestBodyData(for: body)

        let byteStream = try await LanguageModelHTTPStreaming.openStream(urlRequest, using: session, providerName: displayName)

        var accumulatedText = ""
        var toolCalls: [LanguageModelToolCall] = []
        var lastFinishReason: String?
        var usage: LanguageModelUsage?
        var usageReportTracker = LanguageModelUsageReportTracker()
        for try await line in byteStream.lines {
            try Task.checkCancellation()
            let parsedChunk = Self.parseStreamedChunk(fromSSELine: line)
            // Every chunk carries the counts so far; the last one is the total.
            if let chunkUsage = Self.usage(fromSSELine: line) {
                usage = chunkUsage
                if let usageReportedEvent = usageReportTracker.eventIfChanged(usage: chunkUsage, providerWebSearchCount: 0) {
                    onStreamEvent(usageReportedEvent)
                }
            }
            if let finishReason = Self.finishReason(fromSSELine: line) {
                lastFinishReason = finishReason
            }
            if let textDelta = parsedChunk.textDelta {
                accumulatedText += textDelta
                onStreamEvent(.textDelta(textDelta))
            }
            for functionCall in parsedChunk.functionCalls {
                // Gemini doesn't assign call ids; number them so results can be matched.
                toolCalls.append(LanguageModelToolCall(
                    toolCallIdentifier: "gemini_call_\(toolCalls.count)",
                    toolName: functionCall.name,
                    argumentsJSON: functionCall.argumentsJSON,
                    providerSignature: functionCall.thoughtSignature
                ))
            }
        }

        var assistantContent: [LanguageModelContentBlock] = []
        if !accumulatedText.isEmpty {
            assistantContent.append(.text(accumulatedText))
        }
        assistantContent.append(contentsOf: toolCalls.map { LanguageModelContentBlock.toolCall($0) })

        let normalizedStopReason = lastFinishReason.map(Self.normalizedStopReason(fromFinishReason:))
        if normalizedStopReason == .outputTokenLimit {
            print("⚠️ \(displayName) reply hit maxOutputTokens (\(request.maxOutputTokens)); it may be cut off")
        }
        try LanguageModelProviderError.throwIfDeclinedWithoutAnswer(
            stopReason: normalizedStopReason,
            text: accumulatedText,
            toolCalls: toolCalls,
            providerName: displayName
        )

        return LanguageModelResponse(
            text: accumulatedText,
            toolCalls: toolCalls,
            assistantContent: assistantContent,
            duration: Date().timeIntervalSince(startTime),
            stopReason: normalizedStopReason,
            usage: usage
        )
    }

    /// The token counts on this SSE line (`usageMetadata`), if any.
    /// `promptTokenCount` includes the cached part; thinking is billed as
    /// output.
    static func usage(fromSSELine line: String) -> LanguageModelUsage? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        guard let payloadData = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let usageMetadata = json["usageMetadata"] as? [String: Any] else { return nil }
        let promptTokens = usageMetadata["promptTokenCount"] as? Int ?? 0
        let cachedTokens = min(promptTokens, usageMetadata["cachedContentTokenCount"] as? Int ?? 0)
        let outputTokens = (usageMetadata["candidatesTokenCount"] as? Int ?? 0) + (usageMetadata["thoughtsTokenCount"] as? Int ?? 0)
        return LanguageModelUsage(
            inputTokens: promptTokens - cachedTokens,
            outputTokens: outputTokens,
            cacheReadInputTokens: cachedTokens
        )
    }

    static func normalizedStopReason(fromFinishReason finishReason: String) -> LanguageModelStopReason {
        switch finishReason {
        case "STOP": return .endOfTurn
        case "MAX_TOKENS": return .outputTokenLimit
        case "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII", "IMAGE_SAFETY": return .refusal
        default: return .other(finishReason)
        }
    }

    /// The candidate's `finishReason` on this SSE line, if it carries one.
    static func finishReason(fromSSELine line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        guard let payloadData = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]] else { return nil }
        return candidates.first?["finishReason"] as? String
    }

    // MARK: - Pure helpers (unit-tested)

    static func buildRequestBody(request: LanguageModelRequest, includeImages: Bool) -> [String: Any] {
        let contents: [[String: Any]] = request.messagesWithoutEffortChanges.compactMap { message in
            let parts = partsJSON(for: message, includeImages: includeImages)
            guard !parts.isEmpty else { return nil }
            return ["role": message.role == .user ? "user" : "model", "parts": parts]
        }

        var body: [String: Any] = [
            "system_instruction": ["parts": [["text": request.systemPrompt]]],
            "contents": contents,
            "generationConfig": ["maxOutputTokens": request.maxOutputTokens],
        ]
        if !request.tools.isEmpty {
            body["tools"] = [[
                "functionDeclarations": request.tools.map { toolDefinition in
                    [
                        "name": toolDefinition.name,
                        "description": toolDefinition.description,
                        "parameters": toolDefinition.inputSchema,
                    ] as [String: Any]
                },
            ]]
        }
        return body
    }

    /// Every function response comes first in its turn, then the rest in
    /// order — a screenshot a result returned among them — as the
    /// OpenAI-compatible and Responses providers send them: one response
    /// per call, together, before anything else.
    private static func partsJSON(for message: LanguageModelMessage, includeImages: Bool) -> [[String: Any]] {
        var functionResponseParts: [[String: Any]] = []
        var otherParts: [[String: Any]] = []
        for contentBlock in message.content {
            switch contentBlock {
            case let .text(text):
                // Gemini refuses a part with empty text; a turn left with no
                // parts isn't sent (buildRequestBody).
                guard !contentBlock.isBlankText else { continue }
                otherParts.append(["text": text])
            case let .image(image):
                guard includeImages else { continue }
                otherParts.append(contentsOf: imagePartsJSON(for: image))
            case let .toolCall(toolCall):
                var functionCallPart: [String: Any] = ["functionCall": ["name": toolCall.toolName, "args": toolCall.argumentsDictionary]]
                // Gemini 3 refuses a function call sent back without the
                // signature it came with.
                if let thoughtSignature = toolCall.providerSignature {
                    functionCallPart["thoughtSignature"] = thoughtSignature
                }
                otherParts.append(functionCallPart)
            case let .toolResult(_, toolName, resultText):
                functionResponseParts.append(["functionResponse": ["name": toolName, "response": ["result": resultText]]])
            case let .computerToolResult(computerToolResult):
                functionResponseParts.append([
                    "functionResponse": ["name": computerToolResult.toolName, "response": ["result": computerToolResult.resultText]],
                ])
                // The screenshot the step returned goes after the function responses.
                if includeImages, let image = computerToolResult.image {
                    otherParts.append(contentsOf: imagePartsJSON(for: image))
                }
            case .anthropicRawBlock, .openAIResponsesRawItem:
                continue
            }
        }
        return functionResponseParts + otherParts
    }

    private static func imagePartsJSON(for image: LanguageModelImage) -> [[String: Any]] {
        let imagePart: [String: Any] = [
            "inline_data": [
                "mime_type": LanguageModelWireFormatSupport.detectImageMediaType(for: image.data),
                "data": image.data.base64EncodedString(),
            ],
        ]
        // The label says which screen this is and that coordinates
        // are on the 0-999 grid, so it goes right after the image.
        guard !image.label.isEmpty else { return [imagePart] }
        return [imagePart, ["text": image.label]]
    }

    struct ParsedStreamChunk: Equatable {
        struct FunctionCall: Equatable {
            let name: String
            let argumentsJSON: String
            /// The part's `thoughtSignature`, which Gemini 3 needs back with
            /// the call in the next request.
            var thoughtSignature: String? = nil
        }

        let textDelta: String?
        let functionCalls: [FunctionCall]
    }

    /// Parses one Gemini SSE line into its text delta and any complete function calls.
    static func parseStreamedChunk(fromSSELine line: String) -> ParsedStreamChunk {
        let emptyChunk = ParsedStreamChunk(textDelta: nil, functionCalls: [])
        guard line.hasPrefix("data:") else { return emptyChunk }
        let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        guard let payloadData = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let firstCandidate = candidates.first,
              let content = firstCandidate["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            return emptyChunk
        }

        let text = parts.compactMap { $0["text"] as? String }.joined()
        let functionCalls: [ParsedStreamChunk.FunctionCall] = parts.compactMap { part in
            guard let functionCall = part["functionCall"] as? [String: Any],
                  let functionName = functionCall["name"] as? String else { return nil }
            let functionArguments = functionCall["args"] as? [String: Any] ?? [:]
            let argumentsData = (try? JSONSerialization.data(withJSONObject: functionArguments, options: [.sortedKeys])) ?? Data("{}".utf8)
            return ParsedStreamChunk.FunctionCall(
                name: functionName,
                argumentsJSON: String(decoding: argumentsData, as: UTF8.self),
                thoughtSignature: part["thoughtSignature"] as? String
            )
        }
        return ParsedStreamChunk(textDelta: text.isEmpty ? nil : text, functionCalls: functionCalls)
    }
}
