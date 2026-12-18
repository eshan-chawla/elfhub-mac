//
//  PausedScreenAgentRunTests.swift
//  elfhubTests
//
//  Screen work that stopped without failing is paused, not ended: a
//  takeover or an unanswered approval card keeps the sub-task, with its
//  conversation, for an hour in that chat. "continue" (the Elf's
//  hand_to_screen_agent with resume: true, or the card's Resume) carries it
//  on — by appending to the same conversation on the same model and
//  provider, or from its notes in a fresh one on another model — with the
//  new request's budget. Esc and a "no" stay full stops.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct PausedScreenAgentRunTests {

    private let chatIdentifier = UUID()

    private func makeToolContext(chatIdentifier: UUID?) throws -> (toolContext: ElfToolContext, home: ElfHome) {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: chatIdentifier),
            userUtterance: "fill in the form",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        return (toolContext, home)
    }

    private func clickRound(_ identifier: String, x: Int = 100) -> LanguageModelResponse {
        ScriptedLanguageModelProvider.toolCalls([
            LanguageModelToolCall(toolCallIdentifier: identifier, toolName: "left_click", argumentsJSON: "{\"coordinate\":[\(x),200]}", toolsetName: "computer"),
        ])
    }

    private func rememberRound(_ fact: String) -> LanguageModelResponse {
        ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("remember", ["fact": fact])])
    }

    private func reportBack(_ status: String, _ update: String) -> LanguageModelResponse {
        ScriptedLanguageModelProvider.toolCalls([
            ScriptedLanguageModelProvider.toolCall("report_back", ["status": status, "update": update, "findings": ""]),
        ])
    }

    /// One request's screen work, its model named so a resume can tell it's the same one.
    private func makeScreenWork(
        provider: ScriptedLanguageModelProvider,
        screen: FakeComputerUseScreen,
        store: PausedScreenAgentRunStore,
        modelIdentifier: String = "claude-sonnet-5-5",
        totalSteps: Int = 15
    ) -> ScreenWorkForTurn {
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: totalSteps,
            userWords: "fill in the form",
            prepareScreenAgent: { _ in
                .success(ScreenWorkForTurn.ScreenAgentSetup(
                    languageModelProvider: provider,
                    screen: screen,
                    firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
                    modelName: modelIdentifier,
                    modelIdentifier: modelIdentifier,
                    providerIdentifier: "anthropic"
                ))
            }
        )
        screenWork.pausedRunStore = store
        return screenWork
    }

    /// A sub-task the user took over at its second click, kept paused.
    private func pauseARunByTakingOver(store: PausedScreenAgentRunStore, toolContext: ElfToolContext) async throws -> (ElfToolOutcome, ScreenWorkForTurn, ScriptedLanguageModelProvider) {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            clickRound("c1"),
            rememberRound("the form has 5 pages"),
            clickRound("c2", x: 300),
            reportBack("done", "never asked"),
        ])
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.performed, .userTookOver]
        let screenWork = makeScreenWork(provider: provider, screen: screen, store: store)
        let outcome = try await HandToScreenAgentTool(screenWork: screenWork).run(
            argumentsJSON: #"{"task":"fill in the form","done_when":"the form is sent"}"#,
            context: toolContext
        )
        return (outcome, screenWork, provider)
    }

    private func requestBodyBytes(_ messages: [LanguageModelMessage]) throws -> Data {
        let request = LanguageModelRequest(systemPrompt: "system", messages: messages)
        return try LanguageModelWireFormatSupport.requestBodyData(
            for: ClaudeAPI.buildRequestBody(model: "claude-sonnet-5-5", request: request, isDirectToAnthropic: true)
        )
    }

    private func text(of message: LanguageModelMessage) -> String {
        message.content.compactMap { block -> String? in
            if case let .text(text) = block { return text }
            return nil
        }.joined(separator: "\n")
    }

    private func hasImage(_ message: LanguageModelMessage) -> Bool {
        message.content.contains { block in
            if case .image = block { return true }
            return false
        }
    }

    // MARK: - Pausing

    @Test func aTakeoverPausesTheRunAndKeepsItsConversation() async throws {
        let (toolContext, home) = try makeToolContext(chatIdentifier: chatIdentifier)
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let store = PausedScreenAgentRunStore()
        let (outcome, screenWork, provider) = try await pauseARunByTakingOver(store: store, toolContext: toolContext)

        let pausedRun = try #require(store.latest(forChat: chatIdentifier))
        #expect(pausedRun.pauseReason == .userTookOver)
        #expect(pausedRun.stepsTaken == 1)
        #expect(pausedRun.workingNotes.facts == ["the form has 5 pages"])
        #expect(pausedRun.modelIdentifier == "claude-sonnet-5-5")
        // Every round it was sent, then the last round and its results.
        let lastRequest = try #require(provider.receivedRequests.last)
        #expect(pausedRun.conversation.count == lastRequest.messages.count + 2)
        #expect(try requestBodyBytes(Array(pausedRun.conversation.prefix(lastRequest.messages.count))) == requestBodyBytes(lastRequest.messages))
        #expect(pausedRun.conversation.last?.role == .user)
        // The Elf is told it can carry on; the card shows it paused.
        #expect(outcome.resultText.contains(ScreenWorkForTurn.pausedRunNote))
        #expect(screenWork.savedRun?.subtasks.last?.ending == .paused)
    }

    @Test func anApprovalTimeoutIsNotAUserNo() async throws {
        let (toolContext, home) = try makeToolContext(chatIdentifier: chatIdentifier)
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let store = PausedScreenAgentRunStore()
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [clickRound("c1"), reportBack("done", "never asked")])
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.approvalTimedOut]
        let screenWork = makeScreenWork(provider: provider, screen: screen, store: store)
        _ = try await HandToScreenAgentTool(screenWork: screenWork).run(argumentsJSON: #"{"task":"fill in the form"}"#, context: toolContext)
        #expect(screenWork.lastReport?.ending == .approvalTimedOut)
        #expect(store.latest(forChat: chatIdentifier)?.pauseReason == .approvalTimedOut)

        // A no is still a no: nothing kept.
        let noStore = PausedScreenAgentRunStore()
        let declinedScreen = FakeComputerUseScreen()
        declinedScreen.scriptedOutcomes = [.declinedByUser]
        let declinedWork = makeScreenWork(
            provider: ScriptedLanguageModelProvider(scriptedResponses: [clickRound("c1"), reportBack("done", "never asked")]),
            screen: declinedScreen,
            store: noStore
        )
        _ = try await HandToScreenAgentTool(screenWork: declinedWork).run(argumentsJSON: #"{"task":"fill in the form"}"#, context: toolContext)
        #expect(declinedWork.lastReport?.ending == .stoppedByUser)
        #expect(noStore.latest(forChat: chatIdentifier) == nil)
    }

    @Test func nothingIsKeptWithoutAChat() async throws {
        let (toolContext, home) = try makeToolContext(chatIdentifier: nil)
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let store = PausedScreenAgentRunStore()
        let (outcome, _, _) = try await pauseARunByTakingOver(store: store, toolContext: toolContext)
        #expect(!outcome.resultText.contains(ScreenWorkForTurn.pausedRunNote))
    }

    // MARK: - Resuming

    @Test func resumingOnlyAppendsToTheSameConversation() async throws {
        let (toolContext, home) = try makeToolContext(chatIdentifier: chatIdentifier)
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let store = PausedScreenAgentRunStore()
        _ = try await pauseARunByTakingOver(store: store, toolContext: toolContext)
        let pausedRun = try #require(store.latest(forChat: chatIdentifier))

        // The next request: "continue".
        let resumedProvider = ScriptedLanguageModelProvider(scriptedResponses: [reportBack("done", "the form is sent")])
        let resumedWork = makeScreenWork(provider: resumedProvider, screen: FakeComputerUseScreen(), store: store)
        _ = try await HandToScreenAgentTool(screenWork: resumedWork).run(argumentsJSON: #"{"resume":true}"#, context: toolContext)

        let firstResumedRequest = try #require(resumedProvider.receivedRequests.first)
        #expect(firstResumedRequest.messages.count == pausedRun.conversation.count + 1)
        #expect(try requestBodyBytes(Array(firstResumedRequest.messages.prefix(pausedRun.conversation.count))) == requestBodyBytes(pausedRun.conversation))
        #expect(firstResumedRequest.systemPrompt == pausedRun.systemPrompt)
        #expect(firstResumedRequest.tools.map(\.name) == pausedRun.tools.map(\.name))
        let resumeMessage = try #require(firstResumedRequest.messages.last)
        #expect(resumeMessage.role == .user)
        #expect(text(of: resumeMessage).contains("you were paused because the user took over the mouse or keyboard"))
        #expect(hasImage(resumeMessage))
        // Resumed, so no longer kept; the sub-task finished.
        #expect(store.latest(forChat: chatIdentifier) == nil)
        #expect(resumedWork.lastReport?.status == .done)
        #expect(resumedWork.lastReport?.update == "the form is sent")
    }

    @Test func aPausedRunFromAnotherModelStartsFreshWithItsNotes() async throws {
        let (toolContext, home) = try makeToolContext(chatIdentifier: chatIdentifier)
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let store = PausedScreenAgentRunStore()
        _ = try await pauseARunByTakingOver(store: store, toolContext: toolContext)

        let otherModelProvider = ScriptedLanguageModelProvider(scriptedResponses: [reportBack("done", "the form is sent")])
        let resumedWork = makeScreenWork(provider: otherModelProvider, screen: FakeComputerUseScreen(), store: store, modelIdentifier: "gpt-5.5")
        _ = try await HandToScreenAgentTool(screenWork: resumedWork).run(argumentsJSON: #"{"resume":true}"#, context: toolContext)

        let firstRequest = try #require(otherModelProvider.receivedRequests.first)
        // No earlier message replayed: one first message, with the notes.
        #expect(firstRequest.messages.count == 1)
        let firstMessageText = text(of: try #require(firstRequest.messages.first))
        #expect(firstMessageText.contains("sub-task: fill in the form"))
        #expect(firstMessageText.contains("this sub-task was started before and paused"))
        #expect(firstMessageText.contains("the form has 5 pages"))
        #expect(firstMessageText.contains("click"))
        // The facts it kept were read from the screen: fenced.
        let fenceOpening = try #require(firstMessageText.range(of: "<content-"))
        #expect(firstMessageText.range(of: "the form has 5 pages")!.lowerBound > fenceOpening.lowerBound)
    }

    /// A run that had to drop thinking whose history no longer matched
    /// keeps doing so when it resumes: its conversation still holds them.
    @Test func aResumedRunStillDropsThinkingThatNoLongerMatches() async throws {
        let (toolContext, home) = try makeToolContext(chatIdentifier: chatIdentifier)
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let store = PausedScreenAgentRunStore()
        _ = try await pauseARunByTakingOver(store: store, toolContext: toolContext)
        var pausedRun = try #require(store.latest(forChat: chatIdentifier))
        pausedRun.dropsThinkingThatNoLongerMatchesItsHistory = true
        store.keep(pausedRun, forChat: chatIdentifier)

        let resumedProvider = ScriptedLanguageModelProvider(scriptedResponses: [reportBack("done", "sent")])
        let resumedWork = makeScreenWork(provider: resumedProvider, screen: FakeComputerUseScreen(), store: store)
        _ = try await HandToScreenAgentTool(screenWork: resumedWork).run(argumentsJSON: #"{"resume":true}"#, context: toolContext)
        #expect(resumedProvider.receivedRequests.first?.dropsThinkingThatNoLongerMatchesItsHistory == true)
    }

    @Test func aResumedRunGetsANewRequestBudget() async throws {
        let (toolContext, home) = try makeToolContext(chatIdentifier: chatIdentifier)
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let store = PausedScreenAgentRunStore()
        _ = try await pauseARunByTakingOver(store: store, toolContext: toolContext)

        let resumedProvider = ScriptedLanguageModelProvider(scriptedResponses: [reportBack("done", "sent")])
        let resumedWork = makeScreenWork(provider: resumedProvider, screen: FakeComputerUseScreen(), store: store, totalSteps: 8)
        _ = try await HandToScreenAgentTool(screenWork: resumedWork).run(argumentsJSON: #"{"resume":true}"#, context: toolContext)
        let resumeMessage = try #require(resumedProvider.receivedRequests.first?.messages.last)
        #expect(text(of: resumeMessage).contains("budget: you have up to 8 steps"))
    }

    /// "continue" in the same request after the steps ran out is refused
    /// (no steps left): the paused run stays, for a later request.
    @Test func aRefusedResumeKeepsThePausedRun() async throws {
        let (toolContext, home) = try makeToolContext(chatIdentifier: chatIdentifier)
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let store = PausedScreenAgentRunStore()
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            clickRound("c1"),
            clickRound("c2", x: 300),
            reportBack("done", "never asked"),
        ])
        let screenWork = makeScreenWork(provider: provider, screen: FakeComputerUseScreen(), store: store, totalSteps: 1)
        _ = try await HandToScreenAgentTool(screenWork: screenWork).run(
            argumentsJSON: #"{"task":"fill in the form","done_when":"the form is sent"}"#,
            context: toolContext
        )
        let pausedRun = try #require(store.latest(forChat: chatIdentifier))
        #expect(pausedRun.pauseReason == .outOfSteps)

        let refusedOutcome = try await HandToScreenAgentTool(screenWork: screenWork).run(argumentsJSON: #"{"resume":true}"#, context: toolContext)

        #expect(refusedOutcome.isFailure)
        #expect(store.latest(forChat: chatIdentifier)?.id == pausedRun.id)
    }

    /// After a refused hand-over the reply's history still says the newest
    /// sub-task is paused, as the chat says when it's reopened.
    @Test func historyAfterARefusedHandOverMatchesTheReopenedChat() async throws {
        let (toolContext, home) = try makeToolContext(chatIdentifier: chatIdentifier)
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let store = PausedScreenAgentRunStore()
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [clickRound("c1"), clickRound("c2", x: 300)])
        let screenWork = makeScreenWork(provider: provider, screen: FakeComputerUseScreen(), store: store, totalSteps: 1)
        _ = try await HandToScreenAgentTool(screenWork: screenWork).run(argumentsJSON: #"{"task":"fill in the form"}"#, context: toolContext)
        _ = try await HandToScreenAgentTool(screenWork: screenWork).run(argumentsJSON: #"{"resume":true}"#, context: toolContext)

        let liveHistoryText = CompanionTurnPipeline.assistantTextForHistory(
            spokenText: "i ran out of steps.",
            notepad: nil,
            fileChanges: [],
            screenStepDescriptions: screenWork.performedStepDescriptions,
            screenAgentFindings: screenWork.savedRun?.subtasks.map(\.findings) ?? [],
            screenAgentRunWasPaused: screenWork.newestSubtaskWasPaused
        )
        let reopenedHistoryText = CompanionTurnPipeline.assistantTextForHistory(
            spokenText: "i ran out of steps.",
            notepad: nil,
            fileChanges: [],
            screenStepDescriptions: screenWork.performedStepDescriptions,
            screenAgentFindings: screenWork.savedRun?.subtasks.map(\.findings) ?? [],
            screenAgentRunWasPaused: screenWork.savedRun?.subtasks.last?.ending == .paused
        )
        #expect(screenWork.newestSubtaskWasPaused)
        #expect(liveHistoryText == reopenedHistoryText)
    }

    @Test func resumingWithNothingPausedSaysSo() async throws {
        let (toolContext, home) = try makeToolContext(chatIdentifier: chatIdentifier)
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [])
        let screenWork = makeScreenWork(provider: provider, screen: FakeComputerUseScreen(), store: PausedScreenAgentRunStore())
        let outcome = try await HandToScreenAgentTool(screenWork: screenWork).run(argumentsJSON: #"{"resume":true}"#, context: toolContext)
        #expect(outcome.isFailure)
        #expect(outcome.resultText == HandToScreenAgentTool.nothingPausedReason)
        #expect(provider.receivedRequests.isEmpty)
    }

    // MARK: - The store and the card

    @Test func pausedRunsExpireAfterAnHour() {
        let store = PausedScreenAgentRunStore()
        let pausedAt = Date(timeIntervalSince1970: 1_000_000)
        let pausedRun = PausedScreenAgentRun(
            id: UUID(),
            subtask: ScreenAgentSubtask(task: "fill in the form", contextFromElf: "", doneWhen: ""),
            conversation: [],
            systemPrompt: "system",
            tools: [],
            usesAnthropicComputerToolset: true,
            modelIdentifier: "claude-sonnet-5-5",
            providerIdentifier: "anthropic",
            pauseReason: .userTookOver,
            pausedAt: pausedAt,
            stepsTaken: 3,
            performedStepDescriptions: [],
            workingNotes: ScreenAgentWorkingNotes()
        )
        store.keep(pausedRun, forChat: chatIdentifier)
        #expect(store.latest(forChat: chatIdentifier, now: pausedAt.addingTimeInterval(3_599))?.id == pausedRun.id)
        #expect(store.latest(forChat: chatIdentifier, now: pausedAt.addingTimeInterval(3_600)) == nil)
        // Gone for good once expired.
        #expect(store.latest(forChat: chatIdentifier, now: pausedAt) == nil)
        // Kept per chat.
        store.keep(pausedRun, forChat: chatIdentifier)
        #expect(store.latest(forChat: UUID(), now: pausedAt) == nil)
        store.remove(pausedRun.id)
        #expect(store.latest(forChat: chatIdentifier, now: pausedAt) == nil)
    }

    @Test func theStoreSaysWhetherAChatStillHasAPausedRun() async throws {
        let (toolContext, home) = try makeToolContext(chatIdentifier: chatIdentifier)
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let store = PausedScreenAgentRunStore()
        #expect(!store.hasPausedRun(forChat: chatIdentifier))
        _ = try await pauseARunByTakingOver(store: store, toolContext: toolContext)
        #expect(store.hasPausedRun(forChat: chatIdentifier))
        #expect(!store.hasPausedRun(forChat: chatIdentifier, now: Date().addingTimeInterval(PausedScreenAgentRunStore.lifetimeInSeconds + 1)))
    }

    @Test func theResumeButtonSendsContinue() {
        #expect(ScreenAgentRunWording.resumeMessageText == "continue")
        var pausedSubtask = SavedScreenAgentSubtask(task: "fill in the form", modelName: "claude-sonnet-5-5", startedAt: Date())
        pausedSubtask.ending = .paused
        let pausedRun = SavedScreenAgentRun(stepsAllowed: 15, activeSecondsAllowed: 300, waitSecondsAllowed: 600, startedAt: Date(), subtasks: [pausedSubtask])
        #expect(ScreenAgentRunWording.showsResumeButton(for: pausedRun, isLatestReply: true, pausedRunIsStillKept: true))
        #expect(!ScreenAgentRunWording.showsResumeButton(for: pausedRun, isLatestReply: false, pausedRunIsStillKept: true))
        // Expired, or gone after a relaunch: nothing to resume, no button.
        #expect(!ScreenAgentRunWording.showsResumeButton(for: pausedRun, isLatestReply: true, pausedRunIsStillKept: false))
        var finishedSubtask = pausedSubtask
        finishedSubtask.ending = .reported
        let finishedRun = SavedScreenAgentRun(stepsAllowed: 15, activeSecondsAllowed: 300, waitSecondsAllowed: 600, startedAt: Date(), subtasks: [finishedSubtask])
        #expect(!ScreenAgentRunWording.showsResumeButton(for: finishedRun, isLatestReply: true, pausedRunIsStillKept: true))
    }
}
