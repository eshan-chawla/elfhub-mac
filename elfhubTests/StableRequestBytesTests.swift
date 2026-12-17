//
//  StableRequestBytesTests.swift
//  elfhubTests
//
//  A provider's prompt cache only reads back a prefix whose bytes are the
//  same as before. These tests pin that every request body serializes with
//  sorted keys (the same request gives the same bytes, on every provider),
//  that blank blocks are left out the same way every time, and that each
//  request of a growing Claude conversation starts with the bytes of the one
//  before it.
//

import Foundation
import Testing
@testable import elfhub

struct StableRequestBytesTests {

    private let pointTool = LanguageModelToolDefinition(
        name: "point_at",
        description: "Point at something on the screen",
        inputSchema: [
            "type": "object",
            "properties": [
                "x": ["type": "number", "description": "left edge"],
                "y": ["type": "number", "description": "top edge"],
                "label": ["type": "string", "description": "what it is"],
            ],
            "required": ["x", "y", "label"],
        ]
    )

    private let pointToolCall = LanguageModelToolCall(
        toolCallIdentifier: "call_1",
        toolName: "point_at",
        argumentsJSON: #"{"x":10,"y":20,"label":"save"}"#
    )

    /// History, a tool call with several arguments, its result and tools
    /// with nested schemas: every dictionary with more than one key.
    private var requestWithToolRound: LanguageModelRequest {
        LanguageModelRequest(
            systemPrompt: "you are elfhub",
            messages: [
                LanguageModelMessage(role: .user, content: [.text("hi")]),
                LanguageModelMessage(role: .assistant, content: [.text("hey")]),
                LanguageModelMessage(role: .user, content: [
                    .image(LanguageModelImage(data: Data([0xFF, 0xD8, 0xFF, 0xE0]), label: "screen 1")),
                    .text("where is save?"),
                ]),
                LanguageModelMessage(role: .assistant, content: [.text("there."), .toolCall(pointToolCall)]),
                LanguageModelMessage(role: .user, content: [.toolResult(toolCallIdentifier: "call_1", toolName: "point_at", resultText: "shown")]),
            ],
            tools: [pointTool],
            reasoningEffort: .low
        )
    }

    /// Two builds of the same request give the same bytes, whatever order
    /// each dictionary happens to keep its keys in.
    private func expectStableSortedBytes(_ buildBody: () -> [String: Any]) throws {
        let firstBodyData = try LanguageModelWireFormatSupport.requestBodyData(for: buildBody())
        let secondBodyData = try LanguageModelWireFormatSupport.requestBodyData(for: buildBody())
        #expect(firstBodyData == secondBodyData)
    }

    // MARK: - Sorted keys, one test per provider

    @Test func theSameClaudeRequestIsSerializedToTheSameBytes() throws {
        for isDirectToAnthropic in [false, true] {
            try expectStableSortedBytes {
                ClaudeAPI.buildRequestBody(model: "claude-opus-5-5", request: requestWithToolRound, isDirectToAnthropic: isDirectToAnthropic)
            }
        }
    }

    @Test func theSameOpenAICompatibleRequestIsSerializedToTheSameBytes() throws {
        try expectStableSortedBytes {
            OpenAICompatibleLanguageModelProvider.buildRequestBody(
                model: "m",
                request: requestWithToolRound,
                includeImages: true,
                requestsUsageInStream: true
            )
        }
    }

    @Test func theSameGeminiRequestIsSerializedToTheSameBytes() throws {
        try expectStableSortedBytes {
            GeminiLanguageModelProvider.buildRequestBody(request: requestWithToolRound, includeImages: true)
        }
    }

    @Test func theSameResponsesRequestIsSerializedToTheSameBytes() throws {
        try expectStableSortedBytes {
            OpenAIResponsesLanguageModelProvider.buildRequestBody(model: "m", request: requestWithToolRound, includeImages: true)
        }
    }

    // MARK: - Claude: blank text blocks

    private func claudeAssistantContentTypes(_ assistantContent: [LanguageModelContentBlock]) throws -> [String?] {
        let request = LanguageModelRequest(
            systemPrompt: "s",
            messages: [
                LanguageModelMessage(role: .user, content: [.text("where is save?")]),
                LanguageModelMessage(role: .assistant, content: assistantContent),
                LanguageModelMessage(role: .user, content: [.toolResult(toolCallIdentifier: "call_1", toolName: "point_at", resultText: "shown")]),
            ]
        )
        let messages = try #require(ClaudeAPI.buildRequestBody(model: "m", request: request)["messages"] as? [[String: Any]])
        try #require(messages.count == 3)
        let content = try #require(messages[1]["content"] as? [[String: Any]])
        return content.map { $0["type"] as? String }
    }

    private let rawThinkingBlock = #"{"type":"thinking","thinking":"look first","signature":"sig"}"#
    private let rawRedactedThinkingBlock = #"{"type":"redacted_thinking","data":"opaque"}"#
    private let rawEmptyTextBlock = #"{"type":"text","text":""}"#
    private let rawToolUseBlock = #"{"type":"tool_use","id":"call_1","name":"point_at","input":{"x":10}}"#

    @Test func claudesOwnBlankTextBlockAlwaysDropsWhateverFollowsIt() throws {
        // Claude refuses a blank text block, its own too, so one is never
        // sent back, even before a thinking block.
        #expect(try claudeAssistantContentTypes([
            .anthropicRawBlock(rawEmptyTextBlock),
            .anthropicRawBlock(rawThinkingBlock),
            .anthropicRawBlock(rawToolUseBlock),
        ]) == ["thinking", "tool_use"])
        #expect(try claudeAssistantContentTypes([
            .anthropicRawBlock(rawEmptyTextBlock),
            .anthropicRawBlock(rawToolUseBlock),
            .anthropicRawBlock(rawRedactedThinkingBlock),
        ]) == ["tool_use", "redacted_thinking"])
        #expect(try claudeAssistantContentTypes([
            .anthropicRawBlock(rawThinkingBlock),
            .anthropicRawBlock(rawEmptyTextBlock),
            .anthropicRawBlock(rawToolUseBlock),
        ]) == ["thinking", "tool_use"])
    }

    @Test func anAppBuiltBlankTextBlockAlwaysDropsEvenBeforeAThinkingBlock() throws {
        #expect(try claudeAssistantContentTypes([
            .text(" \n"),
            .anthropicRawBlock(rawThinkingBlock),
            .anthropicRawBlock(rawToolUseBlock),
        ]) == ["thinking", "tool_use"])
    }

    @Test func aKeptRoundOfThinkingThenEmptyTextIsSentAsItsThinkingAlone() throws {
        #expect(try claudeAssistantContentTypes([
            .anthropicRawBlock(rawThinkingBlock),
            .anthropicRawBlock(rawEmptyTextBlock),
        ]) == ["thinking"])
    }

    // MARK: - Claude: each request starts with the bytes of the one before

    /// The body's messages without their cache breakpoints, which move to
    /// the newest earlier message every round.
    private func removingCacheControl(_ jsonValue: Any) -> Any {
        if let dictionary = jsonValue as? [String: Any] {
            var dictionaryWithoutCacheControl: [String: Any] = [:]
            for (key, value) in dictionary where key != "cache_control" {
                dictionaryWithoutCacheControl[key] = removingCacheControl(value)
            }
            return dictionaryWithoutCacheControl
        }
        if let array = jsonValue as? [Any] {
            return array.map(removingCacheControl)
        }
        return jsonValue
    }

    @Test func eachDirectClaudeRequestOfAGrowingConversationStartsWithTheBytesOfTheOneBefore() throws {
        func claudeRound(thinking: String, toolCallIdentifier: String, includesEmptyText: Bool) -> LanguageModelMessage {
            var content: [LanguageModelContentBlock] = [
                .anthropicRawBlock(#"{"type":"thinking","thinking":"\#(thinking)","signature":"sig"}"#),
            ]
            if includesEmptyText {
                content.append(.anthropicRawBlock(rawEmptyTextBlock))
            }
            content.append(.anthropicRawBlock(#"{"type":"tool_use","id":"\#(toolCallIdentifier)","name":"point_at","input":{"label":"save","x":10,"y":20}}"#))
            return LanguageModelMessage(role: .assistant, content: content)
        }
        func toolResultMessage(_ toolCallIdentifier: String) -> LanguageModelMessage {
            LanguageModelMessage(role: .user, content: [.toolResult(toolCallIdentifier: toolCallIdentifier, toolName: "point_at", resultText: "shown")])
        }
        let secondRequestMessages: [LanguageModelMessage] = [
            LanguageModelMessage(role: .user, content: [
                .image(LanguageModelImage(data: Data([0xFF, 0xD8, 0xFF, 0xE0]), label: "screen 1")),
                .text("show me save, then export"),
            ]),
            claudeRound(thinking: "save first", toolCallIdentifier: "toolu_1", includesEmptyText: true),
            toolResultMessage("toolu_1"),
        ]
        let thirdRequestMessages = secondRequestMessages + [
            claudeRound(thinking: "now export", toolCallIdentifier: "toolu_2", includesEmptyText: false),
            toolResultMessage("toolu_2"),
        ]
        func serializedMessagesWithoutCacheControl(_ messages: [LanguageModelMessage]) throws -> Data {
            let request = LanguageModelRequest(systemPrompt: "s", messages: messages, tools: [pointTool])
            let body = ClaudeAPI.buildRequestBody(model: "claude-opus-5-5", request: request, isDirectToAnthropic: true)
            let messagesJSON = try #require(body["messages"] as? [[String: Any]])
            return try LanguageModelWireFormatSupport.requestBodyData(for: removingCacheControl(messagesJSON))
        }

        let secondRequestData = try serializedMessagesWithoutCacheControl(secondRequestMessages)
        let thirdRequestData = try serializedMessagesWithoutCacheControl(thirdRequestMessages)

        // The second request's array without its closing "]" is where the
        // third's starts, and a "," then begins the messages it added.
        #expect(secondRequestData.last == UInt8(ascii: "]"))
        let secondRequestDataWithoutClosingBracket = secondRequestData.dropLast()
        #expect(thirdRequestData.starts(with: secondRequestDataWithoutClosingBracket))
        #expect(thirdRequestData.count > secondRequestDataWithoutClosingBracket.count)
        if thirdRequestData.count > secondRequestDataWithoutClosingBracket.count {
            #expect(thirdRequestData[secondRequestDataWithoutClosingBracket.count] == UInt8(ascii: ","))
        }
    }

    // MARK: - Responses API

    @Test func aResponsesTurnWhoseRawItemsAreOnlyReasoningIsNotReplayed() throws {
        let rawReasoningItem = #"{"type":"reasoning","id":"rs_1","encrypted_content":"opaque","summary":[]}"#
        let request = LanguageModelRequest(
            systemPrompt: "s",
            messages: [
                LanguageModelMessage(role: .user, content: [.text("find export")]),
                LanguageModelMessage(role: .assistant, content: [.openAIResponsesRawItem(rawReasoningItem)]),
                LanguageModelMessage(role: .user, content: [.text("keep working")]),
            ]
        )
        let body = OpenAIResponsesLanguageModelProvider.buildRequestBody(model: "m", request: request, includeImages: true)
        let items = try #require(body["input"] as? [[String: Any]])
        #expect(items.map { $0["type"] as? String } == ["message", "message"])
        #expect(items.map { $0["role"] as? String } == ["user", "user"])

        // Reasoning with a call or a message after it is still replayed as it came.
        let rawFunctionCallItem = #"{"type":"function_call","call_id":"call_1","name":"point_at","arguments":"{}"}"#
        let requestWithCall = LanguageModelRequest(
            systemPrompt: "s",
            messages: [
                LanguageModelMessage(role: .user, content: [.text("find export")]),
                LanguageModelMessage(role: .assistant, content: [
                    .openAIResponsesRawItem(rawReasoningItem),
                    .openAIResponsesRawItem(rawFunctionCallItem),
                ]),
                LanguageModelMessage(role: .user, content: [.toolResult(toolCallIdentifier: "call_1", toolName: "point_at", resultText: "shown")]),
            ]
        )
        let bodyWithCall = OpenAIResponsesLanguageModelProvider.buildRequestBody(model: "m", request: requestWithCall, includeImages: true)
        let itemsWithCall = try #require(bodyWithCall["input"] as? [[String: Any]])
        #expect(itemsWithCall.map { $0["type"] as? String } == ["message", "reasoning", "function_call", "function_call_output"])
    }

    // MARK: - Gemini

    @Test func geminiLeavesOutATextPartWithOnlyWhitespace() throws {
        let request = LanguageModelRequest(
            systemPrompt: "s",
            messages: [
                LanguageModelMessage(role: .user, content: [.text("point at save")]),
                LanguageModelMessage(role: .assistant, content: [.text(" \n\t"), .toolCall(pointToolCall)]),
                LanguageModelMessage(role: .user, content: [.toolResult(toolCallIdentifier: "call_1", toolName: "point_at", resultText: "shown")]),
                LanguageModelMessage(role: .assistant, content: [.text("\n")]),
                LanguageModelMessage(role: .user, content: [.text("and export?")]),
            ]
        )
        let contents = try #require(GeminiLanguageModelProvider.buildRequestBody(request: request, includeImages: false)["contents"] as? [[String: Any]])
        #expect(contents.count == 4)
        let modelParts = try #require(contents[1]["parts"] as? [[String: Any]])
        #expect(modelParts.count == 1)
        #expect(modelParts.first?["functionCall"] != nil)
    }

    // MARK: - OpenAI-compatible: the roles alternate

    private func openAICompatibleMessages(_ messages: [LanguageModelMessage], includeImages: Bool = true) throws -> [[String: Any]] {
        let request = LanguageModelRequest(systemPrompt: "s", messages: messages)
        let body = OpenAICompatibleLanguageModelProvider.buildRequestBody(model: "m", request: request, includeImages: includeImages)
        return try #require(body["messages"] as? [[String: Any]])
    }

    private let screenImage = LanguageModelImage(data: Data([0xFF, 0xD8, 0xFF, 0xE0]), label: "screen 1")

    @Test func openAICompatiblePutsAPlaceholderReplyBetweenTwoUserMessages() throws {
        // A silent worker round leaves two user messages in a row, which
        // servers with strict alternation refuse.
        let messages = try openAICompatibleMessages([
            LanguageModelMessage(role: .user, content: [.text("find the export button")]),
            LanguageModelMessage(role: .user, content: [.text("keep working")]),
        ])
        try #require(messages.map { $0["role"] as? String } == ["system", "user", "assistant", "user"])
        #expect(messages[1]["content"] as? String == "find the export button")
        #expect(messages[2]["content"] as? String == "…")
        #expect(messages[2]["tool_calls"] == nil)
        #expect(messages[3]["content"] as? String == "keep working")
    }

    @Test func openAICompatiblePutsAPlaceholderReplyAfterAUserMessageWithAnImage() throws {
        let messages = try openAICompatibleMessages([
            LanguageModelMessage(role: .user, content: [.image(screenImage), .text("where is save?")]),
            LanguageModelMessage(role: .user, content: [.text("keep working")]),
        ])
        try #require(messages.map { $0["role"] as? String } == ["system", "user", "assistant", "user"])
        #expect(messages[1]["content"] is [[String: Any]])
        #expect(messages[2]["content"] as? String == "…")
        #expect(messages[3]["content"] as? String == "keep working")
    }

    @Test func openAICompatiblePutsNothingBetweenAToolResultAndAUserMessage() throws {
        let messages = try openAICompatibleMessages([
            LanguageModelMessage(role: .user, content: [.text("where is save?")]),
            LanguageModelMessage(role: .assistant, content: [.toolCall(pointToolCall)]),
            LanguageModelMessage(role: .user, content: [.toolResult(toolCallIdentifier: "call_1", toolName: "point_at", resultText: "shown")]),
            LanguageModelMessage(role: .user, content: [.text("what now?")]),
        ])
        #expect(messages.map { $0["role"] as? String } == ["system", "user", "assistant", "tool", "user"])
    }

    @Test func eachOpenAICompatibleRequestStartsWithTheBytesOfTheOneBeforeWhenARoundSaidNothing() throws {
        // Request N ends with the user's question; that round said nothing,
        // so request N+1 adds only the reminder after it.
        let requestNMessages: [LanguageModelMessage] = [
            LanguageModelMessage(role: .user, content: [.text("find the export button")]),
        ]
        let requestNPlusOneMessages = requestNMessages + [
            LanguageModelMessage(role: .user, content: [.text("keep working")]),
        ]
        let requestNData = try LanguageModelWireFormatSupport.requestBodyData(for: openAICompatibleMessages(requestNMessages))
        let requestNPlusOneData = try LanguageModelWireFormatSupport.requestBodyData(for: openAICompatibleMessages(requestNPlusOneMessages))

        // Request N's array without its closing "]" is where request N+1's
        // starts, and a "," then begins the messages it added.
        #expect(requestNData.last == UInt8(ascii: "]"))
        let requestNDataWithoutClosingBracket = requestNData.dropLast()
        #expect(requestNPlusOneData.starts(with: requestNDataWithoutClosingBracket))
        #expect(requestNPlusOneData.count > requestNDataWithoutClosingBracket.count)
        if requestNPlusOneData.count > requestNDataWithoutClosingBracket.count {
            #expect(requestNPlusOneData[requestNDataWithoutClosingBracket.count] == UInt8(ascii: ","))
        }
    }
}
