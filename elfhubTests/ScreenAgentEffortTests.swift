//
//  ScreenAgentEffortTests.swift
//  elfhubTests
//
//  Effort is chosen per sub-task when the hand-over starts and never
//  changed mid-run: a sub-task that sends, deletes, pays or submits, or a
//  long one, thinks harder; others stay at medium. The top-level effort is
//  medium for every sub-task; a harder one gets an effort message right
//  after its first user turn, appended and never edited, sent only to the
//  Claude models that take one (with their beta) and left out everywhere
//  else.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ScreenAgentEffortTests {

    @Test func aSubtaskThatSendsDeletesOrPaysThinksHarder() {
        #expect(ScreenAgentEffortPolicy.effort(for: ScreenAgentSubtask(task: "send the draft to Sam")) == .high)
        #expect(ScreenAgentEffortPolicy.effort(for: ScreenAgentSubtask(task: "open the order page", doneWhen: "the order is submitted")) == .high)
        #expect(ScreenAgentEffortPolicy.effort(for: ScreenAgentSubtask(task: "delete the three old invoices")) == .high)
    }

    @Test func routineSubtasksUseMedium() {
        #expect(ScreenAgentEffortPolicy.effort(for: ScreenAgentSubtask(task: "open Settings", doneWhen: "Appearance shows Dark")) == .medium)
        // Quitting an app isn't a consequential effect here.
        #expect(ScreenAgentEffortPolicy.effort(for: ScreenAgentSubtask(task: "close the welcome window")) == .medium)
    }

    @Test func aLongOrManyPartSubtaskThinksHarder() {
        #expect(ScreenAgentEffortPolicy.effort(for: ScreenAgentSubtask(task: String(repeating: "open the budget sheet ", count: 12))) == .high)
        #expect(ScreenAgentEffortPolicy.effort(for: ScreenAgentSubtask(task: "open Numbers, then the budget, then sort column B")) == .high)
    }

    @Test func effortMessagesAreEncodedWithEmptyContent() throws {
        let request = LanguageModelRequest(
            systemPrompt: "screen agent",
            messages: ScreenAgentEffortPolicy.openingMessages(
                firstUserMessage: LanguageModelMessage(role: .user, content: [.text("send the draft")]),
                subtaskEffort: .high
            ),
            reasoningEffort: .medium
        )
        let body = ClaudeAPI.buildRequestBody(model: "claude-opus-5-5", request: request, isDirectToAnthropic: true)
        let messagesJSON = try #require(body["messages"] as? [[String: Any]])
        #expect(messagesJSON.count == 2)
        #expect(messagesJSON[0]["role"] as? String == "user")
        #expect(messagesJSON[1]["role"] as? String == "system")
        #expect((messagesJSON[1]["content"] as? [Any])?.isEmpty == true)
        #expect((messagesJSON[1]["output_config"] as? [String: String]) == ["effort": "high"])
        // The top level is unchanged, so the cached prefix still matches.
        #expect((body["output_config"] as? [String: String]) == ["effort": "medium"])
        #expect(ClaudeAPI.betaNames(model: "claude-opus-5-5", isDirectToAnthropic: true, requestsServerSideFallback: false,
                                    sendsEffortMessages: ClaudeAPI.sendsEffortMessages(model: "claude-opus-5-5", request: request, isDirectToAnthropic: true))
            .contains(ClaudeAPI.perMessageEffortBetaHeaderValue))
        // A routine sub-task has no effort message, and no beta.
        let routineMessages = ScreenAgentEffortPolicy.openingMessages(
            firstUserMessage: LanguageModelMessage(role: .user, content: [.text("open Settings")]), subtaskEffort: .medium)
        #expect(routineMessages.count == 1)
        #expect(!ClaudeAPI.sendsEffortMessages(model: "claude-opus-5-5", request: LanguageModelRequest(systemPrompt: "", messages: routineMessages), isDirectToAnthropic: true))
    }

    @Test func effortMessagesAreAppendedNeverEdited() async throws {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "send the draft to Sam",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([
                LanguageModelToolCall(toolCallIdentifier: "a", toolName: "left_click", argumentsJSON: #"{"coordinate":[100,200]}"#, toolsetName: "computer"),
            ]),
            ScriptedLanguageModelProvider.toolCalls([
                ScriptedLanguageModelProvider.toolCall("report_back", ["status": "done", "update": "sent", "findings": ""]),
            ]),
        ])
        _ = try await ScreenAgentRunner.runSubtask(
            ScreenAgentSubtask(task: "send the draft to Sam", doneWhen: "the draft is in Sent"),
            languageModelProvider: provider,
            screen: FakeComputerUseScreen(),
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            limits: .forSubtask(maximumSteps: 15),
            requestBudget: ComputerUseRequestBudget(totalSteps: 15, deadline: nil),
            toolContext: toolContext,
            onStepPerformed: { _ in }
        )
        let requests = provider.receivedRequests
        #expect(requests.count >= 2, "\(requests.count) requests")
        #expect(requests.allSatisfy { $0.reasoningEffort == .medium })
        let firstMessages = requests[0].messages
        let secondMessages = requests[1].messages
        #expect(firstMessages.count == 2)
        #expect(firstMessages[1].effortChange == .high)
        // The second round's conversation starts with the first's, unchanged.
        #expect(secondMessages.count > firstMessages.count)
        #expect(secondMessages[1].effortChange == .high)
        #expect(secondMessages[1].content.isEmpty)
        #expect(secondMessages.filter { $0.effortChange != nil }.count == 1)
    }

    @Test func otherProvidersNeverSeeEffortMessages() throws {
        let request = LanguageModelRequest(
            systemPrompt: "screen agent",
            messages: [LanguageModelMessage(role: .user, content: [.text("send the draft")]), .effortChange(.high)]
        )
        let openAIBody = OpenAICompatibleLanguageModelProvider.buildRequestBody(model: "gpt-5", request: request, includeImages: true)
        #expect((openAIBody["messages"] as? [[String: Any]])?.count == 2) // its own system prompt, then the user's
        let responsesBody = OpenAIResponsesLanguageModelProvider.buildRequestBody(model: "gpt-5", request: request, includeImages: true)
        #expect((responsesBody["input"] as? [Any])?.count == 1)
        let geminiBody = GeminiLanguageModelProvider.buildRequestBody(request: request, includeImages: true)
        #expect((geminiBody["contents"] as? [Any])?.count == 1)
    }

    @Test func unlistedClaudeModelsGetNoEffortMessages() throws {
        let request = LanguageModelRequest(
            systemPrompt: "screen agent",
            messages: [LanguageModelMessage(role: .user, content: [.text("send the draft")]), .effortChange(.high)],
            reasoningEffort: .medium
        )
        for unlistedModel in ["claude-fable-5", "claude-opus-5-1", "claude-sonnet-4-6"] {
            let body = ClaudeAPI.buildRequestBody(model: unlistedModel, request: request, isDirectToAnthropic: true)
            #expect((body["messages"] as? [[String: Any]])?.count == 1, "\(unlistedModel)")
            #expect(!ClaudeAPI.sendsEffortMessages(model: unlistedModel, request: request, isDirectToAnthropic: true))
        }
        // Nor does a gateway in front of a listed model.
        let gatewayBody = ClaudeAPI.buildRequestBody(model: "claude-opus-5-5", request: request, isDirectToAnthropic: false)
        #expect((gatewayBody["messages"] as? [[String: Any]])?.count == 1)
        #expect(ClaudeAPI.supportsPerMessageEffort(model: "claude-opus-5"))
        #expect(ClaudeAPI.supportsPerMessageEffort(model: "claude-haiku-5-5-20261001"))
        #expect(!ClaudeAPI.supportsPerMessageEffort(model: "claude-opus-5-1"))
    }
}
