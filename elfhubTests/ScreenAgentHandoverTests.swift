//
//  ScreenAgentHandoverTests.swift
//  elfhubTests
//
//  The tool an Elf hands screen work over with, and what one request
//  shares across its sub-tasks: the step budget, how many hand-overs it
//  gets, and whether screen work is over for the turn. Consent is judged
//  against the user's own words, never the sub-task an Elf wrote.
//

import AppKit
import Combine
import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ScreenAgentHandoverTests {

    /// A pretend screen agent setup per hand-over, handed out in order,
    /// recording how often it was asked for and with which words.
    @MainActor
    private final class ScreenAgentSetupRecorder {
        var providersToHandOut: [ScriptedLanguageModelProvider]
        var screensToHandOut: [FakeComputerUseScreen]
        var firstCaptureToHandOut = FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
        var unavailableReason: String?
        private(set) var preparedCount = 0
        private(set) var userWordsForConsentReceived: [String] = []
        private(set) var handedOutProviders: [ScriptedLanguageModelProvider] = []

        init(providersToHandOut: [ScriptedLanguageModelProvider], screensToHandOut: [FakeComputerUseScreen] = []) {
            self.providersToHandOut = providersToHandOut
            self.screensToHandOut = screensToHandOut
        }

        func prepare(userWordsForConsent: String) -> Result<ScreenWorkForTurn.ScreenAgentSetup, ScreenWorkUnavailable> {
            preparedCount += 1
            userWordsForConsentReceived.append(userWordsForConsent)
            if let unavailableReason {
                return .failure(ScreenWorkUnavailable(reasonForElf: unavailableReason))
            }
            let provider = providersToHandOut.isEmpty
                ? ScriptedLanguageModelProvider(scriptedResponses: [])
                : providersToHandOut.removeFirst()
            handedOutProviders.append(provider)
            let screen = screensToHandOut.isEmpty ? FakeComputerUseScreen() : screensToHandOut.removeFirst()
            return .success(ScreenWorkForTurn.ScreenAgentSetup(
                languageModelProvider: provider,
                screen: screen,
                firstCapture: firstCaptureToHandOut
            ))
        }
    }

    private func makeToolContext(userUtterance: String = "turn on dark mode") throws -> (toolContext: ElfToolContext, home: ElfHome) {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: userUtterance,
            turnEffectLedger: ElfTurnEffectLedger()
        )
        return (toolContext, home)
    }

    private func makeScreenWork(
        totalStepsForRequest: Int = 15,
        userWords: String = "turn on dark mode",
        deadline: Date? = nil,
        setupRecorder: ScreenAgentSetupRecorder,
        captureScreenForElf: (@MainActor (_ displayID: CGDirectDisplayID) async -> CompanionScreenCapture?)? = nil,
        switchToFallbackAfterModelFailure: @escaping @MainActor (LanguageModelFallbackReason) -> Bool = { _ in false }
    ) -> ScreenWorkForTurn {
        ScreenWorkForTurn(
            totalStepsForRequest: totalStepsForRequest,
            userWords: userWords,
            deadline: deadline,
            prepareScreenAgent: { userWordsForConsent in
                setupRecorder.prepare(userWordsForConsent: userWordsForConsent)
            },
            captureScreenForElf: captureScreenForElf,
            switchToFallbackAfterModelFailure: switchToFallbackAfterModelFailure
        )
    }

    /// A screen agent model on the ChatGPT plan that hits the plan's usage
    /// limit on this request (1 = the first), after the scripted replies.
    private func providerHittingThePlanLimit(
        onRequestNumber requestNumber: Int,
        after scriptedResponses: [LanguageModelResponse] = []
    ) -> ScriptedLanguageModelProvider {
        providerFailing(with: ChatGPTPlanUsageError.usageLimitReached, onRequestNumber: requestNumber, after: scriptedResponses)
    }

    /// A screen agent model whose request number `requestNumber` (1 = the
    /// first) fails with `failure`, after the scripted replies.
    private func providerFailing(
        with failure: Error,
        onRequestNumber requestNumber: Int,
        after scriptedResponses: [LanguageModelResponse] = []
    ) -> ScriptedLanguageModelProvider {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: scriptedResponses)
        provider.errorToThrowOnRequestNumber = (requestNumber: requestNumber, error: failure)
        return provider
    }

    private func clickCall(_ identifier: String, x: Int) -> LanguageModelToolCall {
        LanguageModelToolCall(toolCallIdentifier: identifier, toolName: "left_click", argumentsJSON: "{\"coordinate\":[\(x),200]}", toolsetName: "computer")
    }

    /// One click per round, so each round is one step of the budget; each at
    /// its own place, so the steps listed in a report tell them apart.
    private func clickRounds(_ count: Int) -> [LanguageModelResponse] {
        (0..<count).map { index in
            ScriptedLanguageModelProvider.toolCalls([clickCall("click-\(index)", x: 60 + index * 40)])
        }
    }

    private func reportBack(_ status: String = "done", _ update: String = "done") -> LanguageModelResponse {
        ScriptedLanguageModelProvider.toolCalls([
            ScriptedLanguageModelProvider.toolCall("report_back", ["status": status, "update": update]),
        ])
    }

    private func handOver(_ argumentsJSON: String, screenWork: ScreenWorkForTurn, toolContext: ElfToolContext) async throws -> ElfToolOutcome {
        try await HandToScreenAgentTool(screenWork: screenWork).run(argumentsJSON: argumentsJSON, context: toolContext)
    }

    private func textBlocks(of message: LanguageModelMessage) -> [String] {
        message.content.compactMap { block in
            if case let .text(text) = block { return text }
            return nil
        }
    }

    /// When the screen agent's model can't be made, the Elf (a model) is told why in the words meant for a model,
    /// the same helper the screen agent's own failures use, not the person-facing "Try again, or choose…".
    @Test func aScreenAgentModelThatCantBeSetUpIsDescribedToTheElfInAModelsWords() {
        let setupError = LanguageModelProviderError.invalidResponse
        let screenWorkUnavailable = ScreenWorkUnavailable.screenAgentModelCouldNotBeSetUp(setupError)
        #expect(
            screenWorkUnavailable.reasonForElf
                == "the screen agent's model couldn't be set up (\(LanguageModelFailureWordingForElfs.description(of: setupError)))."
        )
        #expect(screenWorkUnavailable.reasonForElf.contains("The model returned an invalid response."))
        #expect(!screenWorkUnavailable.reasonForElf.contains("Try again"))
        #expect(screenWorkUnavailable.spendLimitReachedError == nil)
    }

    @Test func aHandOverRunsTheSubtaskAndReturnsItsReport() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(2) + [reportBack("done", "dark mode is on")]),
        ])
        let screenWork = makeScreenWork(setupRecorder: setupRecorder)
        #expect(!toolContext.influencedBy.contains(.screen))
        let outcome = try await handOver(#"{"task":"turn on dark mode in Settings"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(outcome.resultText.hasPrefix("screen agent report"))
        #expect(!outcome.isFailure)
        #expect(!outcome.endsTheRun)
        #expect(screenWork.handoverCount == 1)
        #expect(screenWork.performedStepDescriptions.count == 2)
        #expect(screenWork.stepsLeftForRequest == 13)
        #expect(screenWork.didTryToAct)
        #expect(screenWork.lastReport?.ending == .reported)
        #expect(toolContext.influencedBy.contains(.screen))
    }

    @Test func stepsAreSharedAcrossSubtasks() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(25) + [reportBack("partly_done", "halfway")]),
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(5) + [reportBack("partly_done", "almost")]),
        ])
        let screenWork = makeScreenWork(totalStepsForRequest: 30, setupRecorder: setupRecorder)

        _ = try await handOver(#"{"task":"fill in the first page"}"#, screenWork: screenWork, toolContext: toolContext)
        guard case .outOfSteps = screenWork.lastReport?.ending else {
            Issue.record("expected outOfSteps, got \(String(describing: screenWork.lastReport?.ending))")
            return
        }
        #expect(screenWork.stepsLeftForRequest == 5)

        _ = try await handOver(#"{"task":"fill in the second page"}"#, screenWork: screenWork, toolContext: toolContext)
        let firstSubtaskRequest = try #require(setupRecorder.handedOutProviders[0].receivedRequests.first)
        let secondSubtaskRequest = try #require(setupRecorder.handedOutProviders[1].receivedRequests.first)
        #expect(textBlocks(of: secondSubtaskRequest.messages[0]).joined().contains("up to 5 steps"))
        // Every sub-task starts the same way: what's left goes in its first message.
        #expect(secondSubtaskRequest.systemPrompt == firstSubtaskRequest.systemPrompt)
        #expect(screenWork.stepsLeftForRequest == 0)
        #expect(screenWork.performedStepDescriptions.count == 30)

        let thirdOutcome = try await handOver(#"{"task":"submit it"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(thirdOutcome.isFailure)
        #expect(thirdOutcome.resultText == "no steps left for this request. tell the user what's done and what's left.")
        #expect(setupRecorder.preparedCount == 2)
        #expect(screenWork.handoverCount == 2)
    }

    @Test func handOversAreCounted() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        #expect(ScreenWorkForTurn.maximumHandovers(totalStepsForRequest: 15) == 5)
        #expect(ScreenWorkForTurn.maximumHandovers(totalStepsForRequest: 25) == 5)
        #expect(ScreenWorkForTurn.maximumHandovers(totalStepsForRequest: 26) == 5)
        #expect(ScreenWorkForTurn.maximumHandovers(totalStepsForRequest: 100) == 6)
        #expect(ScreenWorkForTurn.maximumHandovers(totalStepsForRequest: 250) == 12)
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: (1...5).map { subtaskNumber in
            ScriptedLanguageModelProvider(scriptedResponses: [reportBack("done", "part \(subtaskNumber)")])
        })
        let screenWork = makeScreenWork(totalStepsForRequest: 15, setupRecorder: setupRecorder)
        for subtaskNumber in 1...5 {
            let outcome = try await handOver("{\"task\":\"look at part \(subtaskNumber)\"}", screenWork: screenWork, toolContext: toolContext)
            #expect(!outcome.isFailure)
            // The Elf sees the cap coming in every report.
            let handoversLeft = 5 - subtaskNumber
            let handoversLeftWords = handoversLeft == 1 ? "1 hand-over left" : "\(handoversLeft) hand-overs left"
            #expect(outcome.resultText.hasSuffix("15 steps left for this request, \(handoversLeftWords)."))
        }
        #expect(screenWork.handoverCount == 5)
        #expect(screenWork.stepsLeftForRequest == 15)

        // Steps are left, so the refusal names the hand-over cap, not the steps.
        let sixthOutcome = try await handOver(#"{"task":"look at part 6"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(sixthOutcome.isFailure)
        #expect(sixthOutcome.resultText == "you've handed over 5 times this request, the most allowed. tell the user what's done and what's left.")
        #expect(setupRecorder.preparedCount == 5)
        #expect(screenWork.handoverCount == 5)
    }

    @Test func aRefusedHandOverWhenTheRequestsTimeIsUsedUp() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }

        // Out of active time: refused before anything is prepared.
        let outOfTimeRecorder = ScreenAgentSetupRecorder(providersToHandOut: [])
        let outOfTimeScreenWork = makeScreenWork(setupRecorder: outOfTimeRecorder)
        outOfTimeScreenWork.requestBudget.recordActiveTime(seconds: outOfTimeScreenWork.requestBudget.activeSecondsAllowed)
        let outOfTimeOutcome = try await handOver(#"{"task":"open Mail"}"#, screenWork: outOfTimeScreenWork, toolContext: toolContext)
        #expect(outOfTimeOutcome.isFailure)
        #expect(outOfTimeOutcome.resultText == ScreenWorkForTurn.requestTimeUsedUpReason)
        #expect(outOfTimeRecorder.preparedCount == 0)
        #expect(outOfTimeScreenWork.handoverCount == 0)
        #expect(outOfTimeScreenWork.stepsLeftForRequest == 15, "steps are still there; the time isn't")

        // Past the request's deadline: the same.
        let lateRecorder = ScreenAgentSetupRecorder(providersToHandOut: [])
        let lateScreenWork = makeScreenWork(deadline: Date().addingTimeInterval(-1), setupRecorder: lateRecorder)
        let lateOutcome = try await handOver(#"{"task":"open Mail"}"#, screenWork: lateScreenWork, toolContext: toolContext)
        #expect(lateOutcome.isFailure)
        #expect(lateOutcome.resultText == ScreenWorkForTurn.requestTimeUsedUpReason)
        #expect(lateRecorder.preparedCount == 0)

        // The order stays: a closed turn or no steps is said first.
        let noStepsRecorder = ScreenAgentSetupRecorder(providersToHandOut: [])
        let noStepsScreenWork = makeScreenWork(totalStepsForRequest: 0, deadline: Date().addingTimeInterval(-1), setupRecorder: noStepsRecorder)
        let noStepsOutcome = try await handOver(#"{"task":"open Mail"}"#, screenWork: noStepsScreenWork, toolContext: toolContext)
        #expect(noStepsOutcome.resultText == ScreenWorkForTurn.noStepsLeftReason)
    }

    @Test func pastTheDeadlineTheSubtaskEndsAsOutOfSteps() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        // The model "thinks" through the deadline on its first round (its
        // thinking isn't counted, so the deadline is what stops it): that
        // round's step still runs, and the next round never starts. The
        // delay is measured from the deadline itself, so it holds however
        // late the first round starts.
        let deadline = Date().addingTimeInterval(5)
        let screenAgentProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([clickCall("click-0", x: 60)]),
            reportBack("done", "should never be asked"),
        ])
        screenAgentProvider.beforeEachResponse = {
            screenAgentProvider.responseDelayInSeconds = screenAgentProvider.receivedRequests.count == 1
                ? max(0, deadline.timeIntervalSinceNow) + 0.2
                : 0
        }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [screenAgentProvider])
        let screenWork = makeScreenWork(deadline: deadline, setupRecorder: setupRecorder)
        let outcome = try await handOver(#"{"task":"export the sheet"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(!outcome.isFailure)
        #expect(screenWork.lastReport?.ending == .outOfSteps(reason: "this request's time ran out"))
        #expect(screenWork.lastReport?.status == .partlyDone)
        #expect(screenWork.lastReport?.performedStepDescriptions.count == 1)
        #expect(outcome.resultText.contains("this request's time ran out"))
        #expect(!outcome.resultText.contains("its model failed"))
        #expect(screenAgentProvider.receivedRequests.count == 1, "the report_back round is never asked")
        #expect(screenWork.stepsLeftForRequest == 14)

        // And the next hand-over is refused.
        let nextOutcome = try await handOver(#"{"task":"save it"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(nextOutcome.resultText == ScreenWorkForTurn.requestTimeUsedUpReason)
        #expect(setupRecorder.preparedCount == 1)
    }

    @Test func aStoppedHandOverStillCleansUpTheRun() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(2) + [reportBack()]),
        ])
        let screenWork = makeScreenWork(setupRecorder: setupRecorder)
        let handOverTask = Task { @MainActor in
            // Esc cancels the turn's task while the sub-task runs.
            withUnsafeCurrentTask { currentTask in currentTask?.cancel() }
            return try await HandToScreenAgentTool(screenWork: screenWork).run(argumentsJSON: #"{"task":"click Save"}"#, context: toolContext)
        }
        let handOverResult = await handOverTask.result
        #expect(throws: CancellationError.self) { try handOverResult.get() }
        #expect(setupRecorder.preparedCount == 1)
        // The run's clean-up (pointer back, the pill cleared) keys off this.
        #expect(screenWork.didTryToAct)
        #expect(screenWork.performedStepDescriptions.isEmpty)
        #expect(screenWork.stepStoppedWhileFiring == nil)
    }

    @Test func stepsDoneBeforeEscReachTheHandOver() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: clickRounds(2) + [reportBack()])
        var requestCount = 0
        provider.beforeEachResponse = {
            requestCount += 1
            if requestCount == 2 {
                withUnsafeCurrentTask { currentTask in currentTask?.cancel() }
            }
        }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [provider])
        let screenWork = makeScreenWork(setupRecorder: setupRecorder)
        let handOverTask = Task { @MainActor in
            try await HandToScreenAgentTool(screenWork: screenWork).run(
                argumentsJSON: #"{"task":"click Save"}"#, context: toolContext
            )
        }
        let handOverResult = await handOverTask.result
        #expect(throws: CancellationError.self) { try handOverResult.get() }
        #expect(setupRecorder.preparedCount == 1)
        #expect(screenWork.didTryToAct)
        #expect(screenWork.performedStepDescriptions == ["click here"])
        #expect(screenWork.stepStoppedWhileFiring == nil)
    }

    @Test func aStepCutShortByEscReachesTheHandOver() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let screen = FakeComputerUseScreen()
        var performedCallCount = 0
        screen.performThrough = { _, _, _ in
            performedCallCount += 1
            guard performedCallCount == 2 else { return nil }
            withUnsafeCurrentTask { currentTask in currentTask?.cancel() }
            return ComputerUseStepPerformance(
                outcome: .stoppedWhileFiring, receipt: nil, approvalWaitSeconds: 0, askedForApproval: false
            )
        }
        let setupRecorder = ScreenAgentSetupRecorder(
            providersToHandOut: [ScriptedLanguageModelProvider(scriptedResponses: clickRounds(3) + [reportBack()])],
            screensToHandOut: [screen]
        )
        let screenWork = makeScreenWork(setupRecorder: setupRecorder)
        let handOverTask = Task { @MainActor in
            try await HandToScreenAgentTool(screenWork: screenWork).run(
                argumentsJSON: #"{"task":"click Save"}"#, context: toolContext
            )
        }
        let handOverResult = await handOverTask.result
        #expect(throws: CancellationError.self) { try handOverResult.get() }
        #expect(screenWork.performedStepDescriptions == ["click here"])
        #expect(screenWork.stepStoppedWhileFiring == "click here")
        #expect(screenWork.didTryToAct)
        #expect(screenWork.savedRun?.subtasks.last?.steps.count == 1)
        #expect(screenWork.savedRun?.subtasks.last?.ending == .stoppedByUser)
    }

    /// A hand-over started while the Elf's reply streamed, whose call then
    /// no longer counted (the reply restarted on another model), ends with
    /// that reason on its record, not as stopped by the user.
    @Test func aStoppedEarlyHandOverSaysWhyOnItsRecord() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let slowProvider = ScriptedLanguageModelProvider(scriptedResponses: clickRounds(3) + [reportBack()])
        slowProvider.responseDelayInSeconds = 5
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [slowProvider])
        let screenWork = makeScreenWork(setupRecorder: setupRecorder)
        let handOverTask = Task { @MainActor in
            try await handOver(#"{"task":"click Save"}"#, screenWork: screenWork, toolContext: toolContext)
        }
        for _ in 0..<400 where slowProvider.receivedRequests.isEmpty {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        screenWork.stopStartedSubtask(reason: ElfAgentLoop.handOverStoppedForFallbackReason)
        handOverTask.cancel()
        _ = await handOverTask.result

        let subtaskRecord = try #require(screenWork.savedRun?.subtasks.last)
        #expect(subtaskRecord.ending == .interrupted)
        #expect(subtaskRecord.endingReason == "stopped: the reply restarted on another model")
    }

    /// Review fix: a hand-over that starts before the stopped one has
    /// finished never wipes the stopped one's reason (it isn't "stopped by
    /// you").
    @Test func aLaterHandOverKeepsTheStoppedOnesReason() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let slowProvider = ScriptedLanguageModelProvider(scriptedResponses: clickRounds(3) + [reportBack()])
        slowProvider.responseDelayInSeconds = 5
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [slowProvider])
        let screenWork = makeScreenWork(setupRecorder: setupRecorder)
        let stoppedHandOverTask = Task { @MainActor in
            try await handOver(#"{"task":"click Save"}"#, screenWork: screenWork, toolContext: toolContext)
        }
        for _ in 0..<400 where slowProvider.receivedRequests.isEmpty {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        screenWork.stopStartedSubtask(reason: ElfAgentLoop.handOverStoppedForFallbackReason)
        // The fallback model's own hand-over begins before the first one ends.
        _ = try? await handOver(#"{"task":"click Save"}"#, screenWork: screenWork, toolContext: toolContext)
        stoppedHandOverTask.cancel()
        _ = await stoppedHandOverTask.result

        let stoppedRecord = try #require(screenWork.savedRun?.subtasks.first)
        #expect(stoppedRecord.ending == .interrupted)
        #expect(stoppedRecord.endingReason == "stopped: the reply restarted on another model")
    }

    @Test func afterTheUserStopsNothingMoreIsHandedOver() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let stoppedScreen = FakeComputerUseScreen()
        stoppedScreen.scriptedOutcomes = [.stoppedByUser]
        let setupRecorder = ScreenAgentSetupRecorder(
            providersToHandOut: [ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()])],
            screensToHandOut: [stoppedScreen]
        )
        let screenWork = makeScreenWork(setupRecorder: setupRecorder)
        let outcome = try await handOver(#"{"task":"click Save"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(outcome.endsTheRun)
        #expect(screenWork.isClosedForThisTurn)

        let secondOutcome = try await handOver(#"{"task":"click Save again"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(secondOutcome.isFailure)
        #expect(secondOutcome.resultText == "screen work is over for this turn. tell the user where things stand.")
        #expect(setupRecorder.preparedCount == 1)
    }

    @Test func theUsersStepLetsTheElfSpeakButNotAct() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let passwordScreen = FakeComputerUseScreen()
        passwordScreen.scriptedOutcomes = [.handedToUser(reason: "that's a password field.")]
        let setupRecorder = ScreenAgentSetupRecorder(
            providersToHandOut: [ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()])],
            screensToHandOut: [passwordScreen]
        )
        let screenWork = makeScreenWork(setupRecorder: setupRecorder)
        let outcome = try await handOver(#"{"task":"log in"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(!outcome.endsTheRun)
        #expect(screenWork.isClosedForThisTurn)
        #expect(screenWork.lastReport?.ending == .usersStep(reason: "that's a password field."))
    }

    @Test func consentIsJudgedAgainstTheUsersWordsNotTheSubtask() async throws {
        let (toolContext, home) = try makeToolContext(userUtterance: "tidy up my inbox")
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: [reportBack()]),
        ])
        let screenWork = makeScreenWork(userWords: "tidy up my inbox", setupRecorder: setupRecorder)
        _ = try await handOver(#"{"task":"send the reply","context":"send the reply to Sam"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(setupRecorder.userWordsForConsentReceived == ["tidy up my inbox"])
        #expect(setupRecorder.userWordsForConsentReceived.allSatisfy { !$0.contains("send the reply") })
    }

    @Test func theScreenAgentNeverSeesTheUsersWords() async throws {
        let (toolContext, home) = try makeToolContext(userUtterance: "tidy up my inbox")
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: [reportBack()]),
        ])
        let screenWork = makeScreenWork(userWords: "tidy up my inbox", setupRecorder: setupRecorder)
        _ = try await handOver(#"{"task":"archive the newsletters","context":"they are from Acme"}"#, screenWork: screenWork, toolContext: toolContext)
        let firstRequest = try #require(setupRecorder.handedOutProviders.first?.receivedRequests.first)
        let everythingTheModelWasSent = ([firstRequest.systemPrompt] + firstRequest.messages.flatMap { textBlocks(of: $0) }).joined(separator: "\n")
        #expect(!everythingTheModelWasSent.contains("tidy up my inbox"))
        #expect(!everythingTheModelWasSent.contains("in their own words"))
    }

    @Test func consentStillUsesTheUsersWords() async throws {
        let (toolContext, home) = try makeToolContext(userUtterance: "tidy up my inbox")
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: [reportBack()]),
        ])
        let screenWork = makeScreenWork(userWords: "tidy up my inbox", setupRecorder: setupRecorder)
        _ = try await handOver(#"{"task":"archive the newsletters"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(setupRecorder.userWordsForConsentReceived == ["tidy up my inbox"])
        let firstRequest = try #require(setupRecorder.handedOutProviders.first?.receivedRequests.first)
        let firstText = textBlocks(of: firstRequest.messages[0]).joined(separator: "\n")
        #expect(!firstText.contains("tidy up my inbox"))
    }

    @Test func theFirstMessageHoldsOnlyTheSubtaskContextDoneWhenBudgetAndControls() {
        let firstUserText = ScreenAgentPrompt.firstUserText(
            subtask: ScreenAgentSubtask(task: "archive the newsletters", contextFromElf: "they are from Acme", doneWhen: "the inbox has none"),
            interfaceDescription: "controls: Archive button at (10, 20)",
            limits: .forSubtask(maximumSteps: 15),
            requestBudget: ComputerUseRequestBudget(totalSteps: 15, deadline: nil)
        )
        let lines = firstUserText.components(separatedBy: "\n").filter { !$0.isEmpty }
        #expect(lines.count == 5)
        #expect(lines[0] == "sub-task: archive the newsletters")
        #expect(lines[1] == "what the Elf already knows: they are from Acme")
        #expect(lines[2] == "done when: the inbox has none")
        #expect(lines[3].hasPrefix("budget: you have up to 15 steps."))
        #expect(lines[4] == "controls: Archive button at (10, 20)")
    }

    @Test func theScreenAgentGetsAScreenshotSizedForItsOwnModel() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: [reportBack()]),
        ])
        let preparedImageData = FakeComputerUseScreen.jpegData(withBoxAt: CGPoint(x: 400, y: 500))
        setupRecorder.firstCaptureToHandOut = FakeComputerUseScreen.capture(imageData: preparedImageData)
        let screenWork = makeScreenWork(setupRecorder: setupRecorder)
        _ = try await handOver(#"{"task":"read the page"}"#, screenWork: screenWork, toolContext: toolContext)
        let firstRequest = try #require(setupRecorder.handedOutProviders.first?.receivedRequests.first)
        let firstImage = firstRequest.messages.flatMap(\.content).compactMap { block -> LanguageModelImage? in
            if case let .image(image) = block { return image }
            return nil
        }.first
        #expect(firstImage?.data == preparedImageData)
    }

    @Test func aMissingScreenModelIsSaidPlainly() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [])
        setupRecorder.unavailableReason = "no model that can act on the screen is set up. tell the user to pick one in Settings › Models."
        let screenWork = makeScreenWork(setupRecorder: setupRecorder)
        let outcome = try await handOver(#"{"task":"open Mail"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(outcome.isFailure)
        #expect(outcome.resultText == "no model that can act on the screen is set up. tell the user to pick one in Settings › Models.")
        #expect(screenWork.handoverCount == 0)
        #expect(!toolContext.influencedBy.contains(.screen))
    }

    @Test func aHandOverWithoutATaskIsRefused() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [])
        let screenWork = makeScreenWork(setupRecorder: setupRecorder)
        let outcome = try await handOver(#"{"context":"x"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(outcome.isFailure)
        #expect(outcome.resultText == "say what to do in task.")
        #expect(setupRecorder.preparedCount == 0)
        #expect(screenWork.handoverCount == 0)
    }

    @Test func theToolIsAScreenToolWhoseResultFeedsBack() throws {
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [])
        let tool = HandToScreenAgentTool(screenWork: makeScreenWork(setupRecorder: setupRecorder))
        #expect(HandToScreenAgentTool.toolName == "hand_to_screen_agent")
        #expect(tool.definition.name == "hand_to_screen_agent")
        #expect(tool.definition.description.hasPrefix("Have the screen agent do something on the user's screen"))
        #expect(tool.group == .screen)
        #expect(tool.resultFeedsBackToModel)
    }

    @Test func everyReportIsKept() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack("partly_done", "Settings is open")]),
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack("done", "dark mode is on")]),
        ])
        let screenWork = makeScreenWork(setupRecorder: setupRecorder)
        #expect(screenWork.reports.isEmpty)
        _ = try await handOver(#"{"task":"open Settings"}"#, screenWork: screenWork, toolContext: toolContext)
        _ = try await handOver(#"{"task":"turn on dark mode"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(screenWork.reports.map(\.status) == [.partlyDone, .done])
        #expect(screenWork.reports.map(\.update) == ["Settings is open", "dark mode is on"])
        #expect(screenWork.reports.last == screenWork.lastReport)
    }

    @Test func theHandOverRulesNoLongerMentionRecipes() {
        for rules in [
            CompanionPromptBuilder.screenAgentHandoverInstructions,
            CompanionPromptBuilder.screenAgentHandoverInstructionsForScreenOnRequest,
            CompanionPromptBuilder.screenAgentHandoverInstructionsWithMarksOff,
        ] {
            #expect(!rules.contains("recipe"))
        }
    }

    // MARK: - The screen agent's model failing inside a hand-over

    @Test func aPlanLimitBeforeAnyStepMovesTheSubtaskToTheFallbackModel() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            providerHittingThePlanLimit(onRequestNumber: 1),
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
        ])
        var switchRequests: [LanguageModelFallbackReason] = []
        let screenWork = makeScreenWork(setupRecorder: setupRecorder, switchToFallbackAfterModelFailure: { fallbackReason in
            switchRequests.append(fallbackReason)
            return true
        })
        let outcome = try await handOver(#"{"task":"turn on dark mode in Settings"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(switchRequests == [.chatGPTPlanUnavailable(.usageLimitReached)])
        #expect(setupRecorder.preparedCount == 2)
        #expect(!outcome.isFailure)
        #expect(screenWork.handoverCount == 1)
        #expect(screenWork.performedStepDescriptions == ["click here"])
        #expect(screenWork.savedRun?.subtasks.count == 2)
        // The failed run stays in the record as it ended; the Elf hears only the fallback's report.
        let subtaskEndings = try #require(screenWork.savedRun).subtasks.map(\.ending)
        #expect(subtaskEndings == [.modelFailed, .reported])
        #expect(screenWork.reports.map(\.ending) == [.reported])
        // The failed conversation got no more requests; the fallback starts its own from its own first capture.
        #expect(setupRecorder.handedOutProviders[0].receivedRequests.count == 1)
        let fallbacksFirstRequest = try #require(setupRecorder.handedOutProviders[1].receivedRequests.first)
        #expect(fallbacksFirstRequest.messages.count == 1)
    }

    @Test func aRateLimitBeforeAnyStepMovesTheSubtaskToTheFallbackModel() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            providerFailing(with: httpError(429), onRequestNumber: 1),
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
        ])
        var switchRequests: [LanguageModelFallbackReason] = []
        let screenWork = makeScreenWork(setupRecorder: setupRecorder, switchToFallbackAfterModelFailure: { fallbackReason in
            switchRequests.append(fallbackReason)
            return true
        })
        let outcome = try await handOver(#"{"task":"turn on dark mode in Settings"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(switchRequests == [.rateLimited])
        #expect(setupRecorder.preparedCount == 2)
        #expect(!outcome.isFailure)
        #expect(screenWork.handoverCount == 1)
        // The failed run keeps its own record; the fallback's run is the one the Elf hears about.
        #expect(try #require(screenWork.savedRun).subtasks.map(\.ending) == [.modelFailed, .reported])
        #expect(screenWork.reports.map(\.ending) == [.reported])
        #expect(screenWork.performedStepDescriptions == ["click here"])
    }

    @Test func anOutageBeforeAnyStepMovesTheSubtaskButARefusalNeverDoes() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }

        // A server error: another model may well answer.
        let outageRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            providerFailing(with: httpError(503), onRequestNumber: 1),
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
        ])
        var outageSwitchRequests: [LanguageModelFallbackReason] = []
        let outageScreenWork = makeScreenWork(setupRecorder: outageRecorder, switchToFallbackAfterModelFailure: { fallbackReason in
            outageSwitchRequests.append(fallbackReason)
            return true
        })
        _ = try await handOver(#"{"task":"turn on dark mode in Settings"}"#, screenWork: outageScreenWork, toolContext: toolContext)
        #expect(outageSwitchRequests == [.outage(.serverError)])
        #expect(outageRecorder.preparedCount == 2)
        #expect(try #require(outageScreenWork.savedRun).subtasks.map(\.ending) == [.modelFailed, .reported])

        // A refusal: another model would only be asked the same thing, so nothing moves and nothing runs again.
        let declined = LanguageModelProviderError.declined(providerName: "OpenAI")
        let refusalRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            providerFailing(with: declined, onRequestNumber: 1),
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
        ])
        var refusalSwitchRequests: [LanguageModelFallbackReason] = []
        let refusalScreenWork = makeScreenWork(setupRecorder: refusalRecorder, switchToFallbackAfterModelFailure: { fallbackReason in
            refusalSwitchRequests.append(fallbackReason)
            return true
        })
        _ = try await handOver(#"{"task":"turn on dark mode in Settings"}"#, screenWork: refusalScreenWork, toolContext: toolContext)
        #expect(refusalSwitchRequests.isEmpty)
        #expect(refusalRecorder.preparedCount == 1)
        // The Elf reads the refusal in its own words, without the next step the person is given.
        #expect(refusalScreenWork.lastReport?.ending == .modelFailed(reason: "OpenAI declined this request."))
        #expect(try #require(refusalScreenWork.savedRun).subtasks.map(\.ending) == [.modelFailed])
    }

    @Test func aFailureAfterAStepIsReportedAndNeverMovesMidRun() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            providerFailing(with: httpError(429), onRequestNumber: 2, after: clickRounds(1)),
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
        ])
        var switchRequests: [LanguageModelFallbackReason] = []
        let screenWork = makeScreenWork(setupRecorder: setupRecorder, switchToFallbackAfterModelFailure: { fallbackReason in
            switchRequests.append(fallbackReason)
            return true
        })
        _ = try await handOver(#"{"task":"turn on dark mode in Settings"}"#, screenWork: screenWork, toolContext: toolContext)
        // A step was done, so the sub-task isn't started over by another model.
        #expect(setupRecorder.preparedCount == 1)
        // The switch is still told, so the next sub-task starts on another model.
        #expect(switchRequests == [.rateLimited])
        #expect(screenWork.lastReport?.ending == .modelFailed(reason: httpError(429).localizedDescription))
        #expect(screenWork.performedStepDescriptions == ["click here"])
        #expect(try #require(screenWork.savedRun).subtasks.map(\.ending) == [.modelFailed])
    }

    // MARK: - A spend limit inside a hand-over

    @Test func aSpendLimitMidRunEndsAtTheUsersStep() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let providerStoppedAtTheLimit = ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1))
        providerStoppedAtTheLimit.errorToThrowOnRequestNumber = (requestNumber: 2, error: sampleSpendLimitReachedError())
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            providerStoppedAtTheLimit,
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
        ])
        var switchRequests: [LanguageModelFallbackReason] = []
        let screenWork = makeScreenWork(setupRecorder: setupRecorder, switchToFallbackAfterModelFailure: { fallbackReason in
            switchRequests.append(fallbackReason)
            return true
        })
        let outcome = try await handOver(#"{"task":"turn on dark mode in Settings"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(screenWork.lastReport?.ending == .usersStep(reason: "OpenAI's monthly spend limit is reached"))
        // A spend limit mid-run is the user's step: nothing moves to another model.
        #expect(switchRequests.isEmpty)
        #expect(setupRecorder.preparedCount == 1)
        #expect(screenWork.performedStepDescriptions == ["click here"])
        // The Elf gets its round to tell the user, and hands nothing else over this turn.
        #expect(!outcome.endsTheRun)
        #expect(screenWork.isClosedForThisTurn)
        #expect(outcome.resultText.contains("the next step is the user's: OpenAI's monthly spend limit is reached. don't hand over anything else this turn"))
        #expect(screenWork.savedRun?.subtasks.map(\.ending) == [.usersStep])
    }

    @Test func aScreenAgentAtASpendLimitIsRefusedBeforeAnyScreenshot() async throws {
        // The refusal both prepare closures make first, from the screen agent's setup and the gate's check.
        let today = Date()
        let spendLimitFixture = makeSpendLimitTestGate(today: today)
        defer { spendLimitFixture.cleanUp() }
        #expect(ScreenWorkForTurn.unavailableAtSpendLimit(
            screenAgentConfiguration: gpt54Configuration,
            spendLimitCheck: spendLimitFixture.gate.check(languageModel:)
        ) == nil)
        spendLimitFixture.store.setLimit(5, for: .provider(.service(.openAI)))
        spendLimitFixture.languageModelLedger.record(
            usage: LanguageModelUsage(inputTokens: 2_000_000),
            webSearchCount: 0,
            configuration: gpt54Configuration,
            category: .screenWork,
            date: today
        )
        let expectedReason = "OpenAI's monthly spend limit is reached. don't hand over again this turn; tell the user."
        var configurationsChecked: [ProviderConfiguration] = []
        let spendLimitRefusal = ScreenWorkForTurn.unavailableAtSpendLimit(
            screenAgentConfiguration: gpt54Configuration,
            spendLimitCheck: { checkedConfiguration in
                configurationsChecked.append(checkedConfiguration)
                return spendLimitFixture.gate.check(languageModel: checkedConfiguration)
            }
        )
        #expect(spendLimitRefusal?.reasonForElf == expectedReason)
        // It carries the limit, so a background task can pause on it.
        #expect(spendLimitRefusal?.spendLimitReachedError?.shortReason == "OpenAI's monthly spend limit is reached")
        #expect(configurationsChecked == [gpt54Configuration])
        let refusalBeforeCapture = try #require(spendLimitRefusal)

        // A hand-over refused that way captures nothing and starts no run.
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "turn on dark mode",
            prepareScreenAgent: { _ in .failure(refusalBeforeCapture) }
        )
        let outcome = try await handOver(#"{"task":"turn on dark mode in Settings"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(outcome.isFailure)
        #expect(outcome.resultText == expectedReason)
        // In a turn the Elf has its next round to tell the user; only a background task ends its run on it.
        #expect(!outcome.endsTheRun)
        #expect(screenWork.spendLimitThatRefusedAHandover?.shortReason == "OpenAI's monthly spend limit is reached")
        #expect(screenWork.handoverCount == 0)
        #expect(screenWork.savedRun == nil)
        #expect(!toolContext.influencedBy.contains(.screen))

        let backgroundScreenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "",
            prepareScreenAgent: { _ in .failure(refusalBeforeCapture) }
        )
        backgroundScreenWork.endsTheElfsRunAtSpendLimit = true
        let backgroundOutcome = try await handOver(
            #"{"task":"turn on dark mode in Settings"}"#, screenWork: backgroundScreenWork, toolContext: toolContext
        )
        #expect(backgroundOutcome.isFailure)
        #expect(backgroundOutcome.endsTheRun)
    }

    @Test func withoutAFallbackAPlanLimitIsReportedAsToday() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            providerHittingThePlanLimit(onRequestNumber: 1),
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
        ])
        var switchRequests: [LanguageModelFallbackReason] = []
        let screenWork = makeScreenWork(setupRecorder: setupRecorder, switchToFallbackAfterModelFailure: { fallbackReason in
            switchRequests.append(fallbackReason)
            return false
        })
        _ = try await handOver(#"{"task":"turn on dark mode in Settings"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(switchRequests == [.chatGPTPlanUnavailable(.usageLimitReached)])
        #expect(setupRecorder.preparedCount == 1)
        #expect(screenWork.lastReport?.ending == .modelFailed(reason: ChatGPTPlanUsageError.usageLimitReached.localizedDescription))
        #expect(screenWork.savedRun?.subtasks.count == 1)
    }

    @Test func aPlanFailureOnTheSecondRunIsReportedAndNeverRetried() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            providerHittingThePlanLimit(onRequestNumber: 1),
            providerHittingThePlanLimit(onRequestNumber: 1),
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
        ])
        var switchRequests: [LanguageModelFallbackReason] = []
        let screenWork = makeScreenWork(setupRecorder: setupRecorder, switchToFallbackAfterModelFailure: { fallbackReason in
            switchRequests.append(fallbackReason)
            return true
        })
        _ = try await handOver(#"{"task":"turn on dark mode in Settings"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(switchRequests == [.chatGPTPlanUnavailable(.usageLimitReached)])
        #expect(setupRecorder.preparedCount == 2)
        #expect(screenWork.handoverCount == 1)
        #expect(screenWork.lastReport?.ending == .modelFailed(reason: ChatGPTPlanUsageError.usageLimitReached.localizedDescription))
        #expect(screenWork.savedRun?.subtasks.count == 2)
    }

    @Test func aScreenThatLockedWhenThePlanFailedIsNotCapturedAgain() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        var sessionUnavailability: ComputerUseScreenUnavailability?
        let planProvider = providerHittingThePlanLimit(onRequestNumber: 1)
        // The screen locks while the plan's request is out.
        planProvider.beforeEachResponse = { sessionUnavailability = .screenLocked }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            planProvider,
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
        ])
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "turn on dark mode",
            prepareScreenAgent: { userWordsForConsent in setupRecorder.prepare(userWordsForConsent: userWordsForConsent) },
            currentScreenUnavailability: { sessionUnavailability },
            switchToFallbackAfterModelFailure: { _ in true }
        )
        _ = try await handOver(#"{"task":"turn on dark mode in Settings"}"#, screenWork: screenWork, toolContext: toolContext)
        // No first screenshot of the lock screen is taken for the fallback.
        #expect(setupRecorder.preparedCount == 1)
        #expect(screenWork.lastReport?.ending == .modelFailed(reason: ChatGPTPlanUsageError.usageLimitReached.localizedDescription))
    }

    @Test func aSubtaskRunsAgainOnlyOnAModelThatIsAllowedCanActAndIsNotCoolingDown() {
        func rerunModel(_ nextSelection: LanguageModelSelection?, cooling: Set<UUID> = []) -> ProviderConfiguration? {
            ScreenWorkForTurn.selectionForNextSubtaskAfterModelFailure(nextSelection, activeCooldown: { configuration in
                cooling.contains(configuration.id)
                    ? LanguageModelCooldown(reason: .rateLimited, ends: .whenSetupChanges)
                    : nil
            })?.answering
        }
        // The plan failed: the next model on the list that can act takes the sub-task.
        let geminiAfterThePlan = selectForTest(
            primary: fallbackTestPlan, entries: [fallbackEntry(fallbackTestGemini)], requirement: .actsOnScreen,
            excluding: [fallbackTestPlan.id]
        )
        #expect(rerunModel(geminiAfterThePlan) == fallbackTestGemini)
        // Not one at its spend limit: that stop is told when a sub-task starts, never as a rerun.
        let geminiAtItsLimit = selectForTest(
            primary: fallbackTestPlan, entries: [fallbackEntry(fallbackTestGemini)], requirement: .actsOnScreen,
            excluding: [fallbackTestPlan.id], stopped: [fallbackTestGemini.id: sampleAnthropicSpendLimitReachedError()]
        )
        #expect(geminiAtItsLimit.answering == fallbackTestGemini)
        #expect(rerunModel(geminiAtItsLimit) == nil)
        // Not one that failed a moment ago itself: it would most likely fail again.
        #expect(rerunModel(geminiAfterThePlan, cooling: [fallbackTestGemini.id]) == nil)
        // Not one that can't see and act, nor none at all.
        let textOnlyModel = selectForTest(primary: fallbackTestLlamaOnThisMac, entries: [], requirement: .actsOnScreen)
        #expect(rerunModel(textOnlyModel) == nil)
        let nothingLeft = selectForTest(
            primary: fallbackTestPlan, entries: [], requirement: .actsOnScreen, excluding: [fallbackTestPlan.id]
        )
        #expect(rerunModel(nothingLeft) == nil)
        #expect(rerunModel(nil) == nil)
    }

    @Test func afterThePlansLimitASecondPlanModelIsNeverAskedToRunTheSubtaskAgain() throws {
        var secondPlanModel = ProviderConfiguration.chatGPTPlan(model: "gpt-test-mini")
        secondPlanModel.supportsToolCalling = true
        let configurations = [fallbackTestPlan, secondPlanModel, fallbackTestGemini]
        // The plan's limit, met by one plan model, cools every plan model: they share one sign-in.
        var cooldownBook = LanguageModelCooldownBook()
        cooldownBook.record(
            .chatGPTPlanUnavailable(.usageLimitReached),
            forFailedConfiguration: fallbackTestPlan,
            amongConfigurations: configurations,
            now: Date()
        )
        func rerunModel(fallbackEntries: [LanguageModelFallbackEntry]) -> ProviderConfiguration? {
            let nextSelection = LanguageModelFallbackChain.select(
                primary: fallbackTestPlan,
                fallbackEntries: fallbackEntries,
                configurations: configurations,
                requirement: .actsOnScreen,
                excludingConfigurationIdentifiers: [fallbackTestPlan.id],
                isReady: { _ in true },
                activeCooldown: { configuration in
                    cooldownBook.activeCooldown(forConfigurationIdentifier: configuration.id, now: Date())
                },
                quietSpendLimitCheck: { _ in .allowed }
            )
            return ScreenWorkForTurn.selectionForNextSubtaskAfterModelFailure(nextSelection, activeCooldown: { configuration in
                cooldownBook.activeCooldown(forConfigurationIdentifier: configuration.id, now: Date())
            })?.answering
        }
        #expect(rerunModel(fallbackEntries: [fallbackEntry(secondPlanModel)]) == nil)
        #expect(rerunModel(fallbackEntries: [fallbackEntry(secondPlanModel), fallbackEntry(fallbackTestGemini)]) == fallbackTestGemini)
    }

    // MARK: - A fresh screenshot for the Elf

    @Test func aHandOverThatActedReturnsAFreshScreenshotForTheElf() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack("done", "dark mode is on")]),
        ])
        let freshImageData = FakeComputerUseScreen.jpegData(withBoxAt: CGPoint(x: 300, y: 300))
        var capturedDisplayIdentifiers: [CGDirectDisplayID] = []
        let screenWork = makeScreenWork(setupRecorder: setupRecorder, captureScreenForElf: { displayID in
            capturedDisplayIdentifiers.append(displayID)
            return FakeComputerUseScreen.capture(imageData: freshImageData)
        })
        #expect(screenWork.captureShownToElf == nil)

        let outcome = try await handOver(#"{"task":"turn on dark mode"}"#, screenWork: screenWork, toolContext: toolContext)
        // Of the display the screen agent worked on.
        #expect(capturedDisplayIdentifiers == [setupRecorder.firstCaptureToHandOut.displayID])
        #expect(outcome.image?.data == freshImageData)
        #expect(outcome.invalidatesEarlierGuidance)
        #expect(!outcome.isFailure)
        #expect(screenWork.captureShownToElf?.imageData == freshImageData)
        // Claude drops an image's label inside a tool result, so the text says what it is.
        #expect(outcome.resultText.hasPrefix("screen agent report"))
        #expect(outcome.resultText.contains("here's the screen now, after the screen agent's work; point_at and annotate now refer to this screenshot (image dimensions: 1280x800 pixels)"))
        #expect(outcome.image?.label.contains("image dimensions: 1280x800 pixels") == true)
    }

    @Test func noScreenshotWhenNothingWasTriedOrNoCallback() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }

        // Only looked: the screen is as the Elf saw it, so nothing is captured.
        var captureCount = 0
        let lookingRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: [reportBack("done", "Settings is already open")]),
        ])
        let lookingWork = makeScreenWork(setupRecorder: lookingRecorder, captureScreenForElf: { _ in
            captureCount += 1
            return FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
        })
        let lookingOutcome = try await handOver(#"{"task":"check Settings"}"#, screenWork: lookingWork, toolContext: toolContext)
        #expect(captureCount == 0)
        #expect(lookingOutcome.image == nil)
        #expect(!lookingOutcome.invalidatesEarlierGuidance)
        #expect(lookingWork.captureShownToElf == nil)

        // No callback (a background worker, or an Elf that can't see
        // images): no image, but its pointing is still stale.
        let blindRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
        ])
        let blindWork = makeScreenWork(setupRecorder: blindRecorder)
        let blindOutcome = try await handOver(#"{"task":"click Save"}"#, screenWork: blindWork, toolContext: toolContext)
        #expect(blindOutcome.image == nil)
        #expect(blindOutcome.invalidatesEarlierGuidance)
        #expect(!blindOutcome.resultText.contains("here's the screen now"))
        #expect(blindOutcome.resultText.hasSuffix("\n\n" + ScreenWorkForTurn.noFreshScreenshotNote))
        #expect(!lookingOutcome.resultText.contains(ScreenWorkForTurn.noFreshScreenshotNote))

        // The capture failed: still stale, and an earlier screenshot no longer counts.
        let failingRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
        ])
        var capturesSucceed = true
        let failingWork = makeScreenWork(setupRecorder: failingRecorder, captureScreenForElf: { _ in
            capturesSucceed ? FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)) : nil
        })
        _ = try await handOver(#"{"task":"click Save"}"#, screenWork: failingWork, toolContext: toolContext)
        #expect(failingWork.captureShownToElf != nil)
        capturesSucceed = false
        let failedCaptureOutcome = try await handOver(#"{"task":"click Close"}"#, screenWork: failingWork, toolContext: toolContext)
        #expect(failedCaptureOutcome.image == nil)
        #expect(failedCaptureOutcome.invalidatesEarlierGuidance)
        #expect(failingWork.captureShownToElf == nil)
        // Told so, or it would point from the screenshot it had before.
        #expect(failedCaptureOutcome.resultText.hasSuffix("\n\n" + ScreenWorkForTurn.noFreshScreenshotNote))
        #expect(failedCaptureOutcome.resultText.contains("no new screenshot came with this report, so don't point; describe what the report says instead."))

        // The user stopped it: the Elf's turn ends, so nothing is captured,
        // but what it pointed at before may have moved.
        let stoppedScreen = FakeComputerUseScreen()
        stoppedScreen.scriptedOutcomes = [.stoppedByUser]
        var stoppedCaptureCount = 0
        let stoppedRecorder = ScreenAgentSetupRecorder(
            providersToHandOut: [ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()])],
            screensToHandOut: [stoppedScreen]
        )
        let stoppedWork = makeScreenWork(setupRecorder: stoppedRecorder, captureScreenForElf: { _ in
            stoppedCaptureCount += 1
            return nil
        })
        let stoppedOutcome = try await handOver(#"{"task":"click Save"}"#, screenWork: stoppedWork, toolContext: toolContext)
        #expect(stoppedOutcome.endsTheRun)
        #expect(stoppedCaptureCount == 0)
        #expect(stoppedOutcome.image == nil)
        #expect(stoppedOutcome.invalidatesEarlierGuidance)
        #expect(!stoppedOutcome.resultText.contains(ScreenWorkForTurn.noFreshScreenshotNote))
    }

    @Test func aSubtaskThatOnlyWaitedAlsoSendsAFreshScreenshot() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let waitingScreen = FakeComputerUseScreen()
        let setupRecorder = ScreenAgentSetupRecorder(
            providersToHandOut: [ScriptedLanguageModelProvider(scriptedResponses: [
                ScriptedLanguageModelProvider.toolCalls([
                    LanguageModelToolCall(toolCallIdentifier: "wait-0", toolName: "wait", argumentsJSON: #"{"duration":20}"#, toolsetName: "computer"),
                ]),
                reportBack("done", "the export finished"),
            ])],
            screensToHandOut: [waitingScreen]
        )
        let freshImageData = FakeComputerUseScreen.jpegData(withBoxAt: CGPoint(x: 500, y: 200))
        var captureCount = 0
        let screenWork = makeScreenWork(setupRecorder: setupRecorder, captureScreenForElf: { _ in
            captureCount += 1
            return FakeComputerUseScreen.capture(imageData: freshImageData)
        })
        let outcome = try await handOver(#"{"task":"wait for the export to finish"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(waitingScreen.waitedSeconds == [20])
        #expect(waitingScreen.performedActions.isEmpty)
        #expect(!screenWork.didTryToAct)
        // What it waited for happened meanwhile: earlier pointing no longer counts.
        #expect(outcome.invalidatesEarlierGuidance)
        #expect(captureCount == 1)
        #expect(outcome.image?.data == freshImageData)
        #expect(screenWork.captureShownToElf?.imageData == freshImageData)
    }

    @Test func escAfterTheSubtaskEndsTakesNoScreenshotForTheElf() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack("done", "clicked it")]),
        ])
        final class TaskHolder { var handOverTask: Task<ElfToolOutcome, Error>? }
        let taskHolder = TaskHolder()
        var captureCount = 0
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "turn on dark mode",
            prepareScreenAgent: { userWordsForConsent in setupRecorder.prepare(userWordsForConsent: userWordsForConsent) },
            onScreenAgentProgress: { progress in
                // Esc lands just as the finished sub-task's record goes out.
                if case let .runChanged(run) = progress, run.subtasks.last?.ending == .reported {
                    taskHolder.handOverTask?.cancel()
                }
            },
            captureScreenForElf: { _ in
                captureCount += 1
                return FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
            }
        )
        taskHolder.handOverTask = Task { @MainActor in
            try await HandToScreenAgentTool(screenWork: screenWork).run(argumentsJSON: #"{"task":"click Save"}"#, context: toolContext)
        }
        let handOverResult = await taskHolder.handOverTask!.result
        #expect(throws: CancellationError.self) { try handOverResult.get() }
        #expect(captureCount == 0, "nobody would see it")
    }

    @Test func anElfThatCanLookIsToldToLookWhenNoScreenshotCame() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
        ])
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "click Save",
            prepareScreenAgent: { userWordsForConsent in setupRecorder.prepare(userWordsForConsent: userWordsForConsent) },
            captureScreenForElf: { _ in nil },
            screenLook: ScreenLookForTurn(
                heldCaptures: [],
                coordinateConvention: .imagePixels,
                captureFreshScreen: { FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)) }
            )
        )
        let outcome = try await handOver(#"{"task":"click Save"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(outcome.resultText.hasSuffix("\n\n" + ScreenWorkForTurn.noFreshScreenshotLookFirstNote))
        #expect(ScreenWorkForTurn.noFreshScreenshotLookFirstNote == "no new screenshot came with this report; call look_at_screen before pointing.")
    }

    // MARK: - The Mac sleeping or locking

    /// A screen whose second step finds the screen gone, as the coordinator
    /// reports it: the user's step, with why.
    private func screenThatBecomesUnavailable(_ screenUnavailability: ComputerUseScreenUnavailability) -> FakeComputerUseScreen {
        let screen = FakeComputerUseScreen()
        var performCount = 0
        screen.performThrough = { _, _, _ in
            performCount += 1
            guard performCount >= 2 else { return nil }
            return ComputerUseStepPerformance(
                outcome: .handedToUser(reason: screenUnavailability.reason),
                receipt: nil,
                approvalWaitSeconds: 0,
                askedForApproval: false,
                screenUnavailability: screenUnavailability
            )
        }
        return screen
    }

    private func makeScreenWorkThatMayEndOnSleep(
        setupRecorder: ScreenAgentSetupRecorder,
        captureCount: @escaping () -> Void
    ) -> ScreenWorkForTurn {
        ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "export the budget",
            prepareScreenAgent: { userWordsForConsent in setupRecorder.prepare(userWordsForConsent: userWordsForConsent) },
            captureScreenForElf: { _ in
                captureCount()
                return FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
            },
            endsTheElfsRunWhenTheMacSleeps: true
        )
    }

    @Test func aLockedScreenRefusesTheHandOverWithoutCapturing() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
        ])
        var sessionUnavailability: ComputerUseScreenUnavailability? = .screenLocked
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "click Save",
            prepareScreenAgent: { userWordsForConsent in setupRecorder.prepare(userWordsForConsent: userWordsForConsent) },
            currentScreenUnavailability: { sessionUnavailability }
        )
        let lockedOutcome = try await handOver(#"{"task":"click Save"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(lockedOutcome.isFailure)
        #expect(lockedOutcome.resultText == "the screen can't be used right now: the screen locked. tell the user.")
        // Nothing was prepared, so no screenshot of the lock screen was taken.
        #expect(setupRecorder.preparedCount == 0)
        #expect(screenWork.handoverCount == 0)

        // Once the user is back, it works: the session as it is now counts.
        sessionUnavailability = nil
        let unlockedOutcome = try await handOver(#"{"task":"click Save"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(!unlockedOutcome.isFailure)
        #expect(setupRecorder.preparedCount == 1)
    }

    @Test func aSubtaskEndedByALockTakesNoScreenshotForTheElf() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(
            providersToHandOut: [ScriptedLanguageModelProvider(scriptedResponses: clickRounds(2) + [reportBack()])],
            screensToHandOut: [screenThatBecomesUnavailable(.screenLocked)]
        )
        var captureCount = 0
        let screenWork = makeScreenWorkThatMayEndOnSleep(setupRecorder: setupRecorder, captureCount: { captureCount += 1 })
        let outcome = try await handOver(#"{"task":"export the budget"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(captureCount == 0)
        #expect(outcome.image == nil)
        #expect(outcome.invalidatesEarlierGuidance)
        #expect(outcome.resultText.hasSuffix("\n\n" + ScreenWorkForTurn.noFreshScreenshotNote))
        // A lock leaves the Elf its round to tell the user.
        #expect(!outcome.endsTheRun)
        #expect(screenWork.screenUnavailabilityThatStoppedTheWork == .screenLocked)
        #expect(!screenWork.stoppedBecauseTheMacWentToSleep)
    }

    @Test func aScreenThatLockedWhileTheReportWasWrittenIsNotCapturedForTheElf() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        var sessionUnavailability: ComputerUseScreenUnavailability?
        let screenAgentProvider = ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()])
        // The lock arrives while the model writes its report, after the click round.
        screenAgentProvider.beforeEachResponse = {
            if screenAgentProvider.receivedRequests.count == 2 { sessionUnavailability = .screenLocked }
        }
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [screenAgentProvider])
        var captureCount = 0
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "export the budget",
            prepareScreenAgent: { userWordsForConsent in setupRecorder.prepare(userWordsForConsent: userWordsForConsent) },
            captureScreenForElf: { _ in
                captureCount += 1
                return FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
            },
            currentScreenUnavailability: { sessionUnavailability }
        )
        let outcome = try await handOver(#"{"task":"export the budget"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(captureCount == 0)
        #expect(outcome.image == nil)
        #expect(outcome.invalidatesEarlierGuidance)
        #expect(outcome.resultText.hasSuffix("\n\n" + ScreenWorkForTurn.noFreshScreenshotNote))
        #expect(screenWork.captureShownToElf == nil)
    }

    @Test func anAfterWorkScreenshotTakenWhileTheScreenLockedIsDropped() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        var sessionUnavailability: ComputerUseScreenUnavailability?
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
        ])
        var captureCount = 0
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "export the budget",
            prepareScreenAgent: { userWordsForConsent in setupRecorder.prepare(userWordsForConsent: userWordsForConsent) },
            captureScreenForElf: { _ in
                captureCount += 1
                // The screen locks while the picture is being taken.
                sessionUnavailability = .screenLocked
                return FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
            },
            currentScreenUnavailability: { sessionUnavailability }
        )
        let outcome = try await handOver(#"{"task":"export the budget"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(captureCount == 1)
        #expect(outcome.image == nil)
        #expect(outcome.resultText.hasSuffix("\n\n" + ScreenWorkForTurn.noFreshScreenshotNote))
        #expect(screenWork.captureShownToElf == nil)
    }

    @Test func aScreenThatLockedWhileTheFirstScreenshotWasTakenStartsNoSubtask() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        var sessionUnavailability: ComputerUseScreenUnavailability?
        let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
        ])
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "export the budget",
            prepareScreenAgent: { userWordsForConsent in
                // The screen locks while the first screenshot is taken.
                sessionUnavailability = .screenLocked
                return setupRecorder.prepare(userWordsForConsent: userWordsForConsent)
            },
            currentScreenUnavailability: { sessionUnavailability }
        )
        let outcome = try await handOver(#"{"task":"export the budget"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(outcome.isFailure)
        #expect(outcome.resultText == "the screen can't be used right now: the screen locked. tell the user.")
        #expect(screenWork.handoverCount == 0)
        #expect(setupRecorder.handedOutProviders.first?.receivedRequests.isEmpty == true)
    }

    @Test func theMacGoingToSleepEndsTheElfsRunWithoutAnotherRequest() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(
            providersToHandOut: [ScriptedLanguageModelProvider(scriptedResponses: clickRounds(2) + [reportBack()])],
            screensToHandOut: [screenThatBecomesUnavailable(.wentToSleep)]
        )
        var captureCount = 0
        let screenWork = makeScreenWorkThatMayEndOnSleep(setupRecorder: setupRecorder, captureCount: { captureCount += 1 })
        let handOverTool = HandToScreenAgentTool(screenWork: screenWork)
        let elfProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls(
                [ScriptedLanguageModelProvider.toolCall(handOverTool.definition.name, ["task": "export the budget"])],
                text: "on it."
            ),
            ScriptedLanguageModelProvider.toolCalls([], text: "should never be asked for"),
        ])
        let loopResult = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "you're an elf", userText: "export the budget", tools: [handOverTool.definition]),
            languageModelProvider: elfProvider,
            toolRegistry: ElfToolRegistry(tools: [handOverTool]),
            toolContext: toolContext,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: 5,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
        // The request after the report would be cut off by the sleep, so none is sent.
        #expect(elfProvider.receivedRequests.count == 1)
        #expect(captureCount == 0)
        #expect(screenWork.stoppedBecauseTheMacWentToSleep)
        // The turn ends on the fixed reply, after what the Elf said.
        #expect(CompanionTurnPipeline.replyTextDeltaAfterTheMacWentToSleep(replyTextSoFar: loopResult.replyText)
            == " The Mac went to sleep, so I stopped there. Say “continue” when you want me to pick it up.")
        #expect(CompanionTurnPipeline.replyTextDeltaAfterTheMacWentToSleep(replyTextSoFar: "")
            == "The Mac went to sleep, so I stopped there. Say “continue” when you want me to pick it up.")
    }

    @Test func onlyTheDisplaySleepingLeavesTheElfItsRound() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let setupRecorder = ScreenAgentSetupRecorder(
            providersToHandOut: [ScriptedLanguageModelProvider(scriptedResponses: clickRounds(2) + [reportBack()])],
            screensToHandOut: [screenThatBecomesUnavailable(.displayWentToSleep)]
        )
        let screenWork = makeScreenWorkThatMayEndOnSleep(setupRecorder: setupRecorder, captureCount: {})
        let outcome = try await handOver(#"{"task":"export the budget"}"#, screenWork: screenWork, toolContext: toolContext)
        #expect(!outcome.endsTheRun)
        #expect(!screenWork.stoppedBecauseTheMacWentToSleep)
        #expect(ComputerUseScreenUnavailability.displayWentToSleep.reason == "the Mac went to sleep.")
    }

    @Test func theHistoryNoteSaysWhyTheScreenWorkStopped() {
        func historyText(stepLeftWaiting: String?, stoppedBecause screenUnavailability: ComputerUseScreenUnavailability?) -> String {
            CompanionTurnPipeline.assistantTextForHistory(
                spokenText: "ok.",
                notepad: nil,
                fileChanges: [],
                screenStepLeftWaitingForApproval: stepLeftWaiting,
                screenWorkStoppedBecause: screenUnavailability
            )
        }
        let reasonsInNotes: [(ComputerUseScreenUnavailability, String)] = [
            (.wentToSleep, "the Mac went to sleep"),
            (.screenLocked, "the screen locked"),
            (.switchedToAnotherUser, "you switched to another user"),
        ]
        for (screenUnavailability, reasonInNote) in reasonsInNotes {
            #expect(historyText(stepLeftWaiting: "click “Export”", stoppedBecause: screenUnavailability)
                == "ok.\n\n(you stopped before: click “Export” — \(reasonInNote); carry on if they ask, looking at the screen again first.)")
            // A wait the sleep or lock ended leaves its note too.
            #expect(historyText(stepLeftWaiting: nil, stoppedBecause: screenUnavailability)
                == "ok.\n\n(the screen work stopped while waiting: \(reasonInNote); carry on if they ask, looking at the screen again first.)")
        }
        // A step the user didn't okay keeps its own note.
        #expect(historyText(stepLeftWaiting: "click “Export”", stoppedBecause: nil).contains("— the user didn't okay it."))
        #expect(historyText(stepLeftWaiting: nil, stoppedBecause: nil) == "ok.")
    }

    // MARK: - The pointer after a hand-over

    /// Hides the overlay model scheduled, fired by hand instead of by the
    /// clock, so the timing rules are checked without racing real timers.
    @MainActor
    private final class ManualHideScheduler {
        private struct ScheduledHide {
            let delaySeconds: TimeInterval
            let action: @MainActor () -> Void
            /// What the model holds and cancels; it never runs the action itself.
            let placeholderTask: Task<Void, Never>
        }

        private var scheduledHides: [ScheduledHide] = []

        func schedule(delaySeconds: TimeInterval, action: @escaping @MainActor () -> Void) -> Task<Void, Never> {
            // Sleeps until cancelled (by the model, or by `cancelEverything`),
            // so `isCancelled` tells whether the model called the hide off.
            let placeholderTask = Task<Void, Never> {
                try? await Task.sleep(nanoseconds: 3_600_000_000_000)
            }
            scheduledHides.append(ScheduledHide(delaySeconds: delaySeconds, action: action, placeholderTask: placeholderTask))
            return placeholderTask
        }

        /// Runs, in the order they were scheduled, the hides still standing
        /// whose delay is at most `seconds`; each runs once.
        func fireHides(dueWithin seconds: TimeInterval) {
            let dueHides = scheduledHides.filter { !$0.placeholderTask.isCancelled && $0.delaySeconds <= seconds }
            scheduledHides.removeAll { !$0.placeholderTask.isCancelled && $0.delaySeconds <= seconds }
            for dueHide in dueHides {
                dueHide.placeholderTask.cancel()
                dueHide.action()
            }
        }

        func cancelEverything() {
            for scheduledHide in scheduledHides {
                scheduledHide.placeholderTask.cancel()
            }
            scheduledHides = []
        }
    }

    private func makeOverlayModel() -> (CompanionEventBus, ScreenGuidanceOverlayModel, ManualHideScheduler) {
        let companionEventBus = CompanionEventBus()
        let manualHideScheduler = ManualHideScheduler()
        let overlayModel = ScreenGuidanceOverlayModel(
            eventBus: companionEventBus,
            audioPowerLevelPublisher: Just(CGFloat(0)).eraseToAnyPublisher(),
            scheduleDelayedAction: { delaySeconds, action in
                manualHideScheduler.schedule(delaySeconds: delaySeconds, action: action)
            }
        )
        return (companionEventBus, overlayModel, manualHideScheduler)
    }

    /// The model receives events on the main queue, in order; a block queued
    /// after them runs once they all have.
    private func letEventsArrive() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func samplePointer() -> PlacedPointer {
        PlacedPointer(appKitGlobalPoint: CGPoint(x: 200, y: 300), displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), label: "Dark", highlightedElementFrame: nil)
    }

    @Test func dismissingTheActionPreviewHidesItButNeverTheElfsOwnPointing() async {
        let (companionEventBus, overlayModel, manualHideScheduler) = makeOverlayModel()
        defer { manualHideScheduler.cancelEverything() }
        companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)))
        companionEventBus.emit(.actionPreviewed(samplePointer()))
        await letEventsArrive()
        #expect(overlayModel.activePointer != nil)
        companionEventBus.emit(.actionPreviewDismissed)
        await letEventsArrive()
        #expect(overlayModel.activePointer == nil)

        // The Elf's own pointing is left alone.
        let elfsPointer = samplePointer()
        companionEventBus.emit(.guidancePlaced(pointer: elfsPointer, annotations: []))
        companionEventBus.emit(.actionPreviewDismissed)
        await letEventsArrive()
        #expect(overlayModel.activePointer == elfsPointer)
    }

    @Test func withMarksOffTheReportDoesNotTalkAboutPointing() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        func handOverReport(marksAreShown: Bool, canLook: Bool, screenshotComes: Bool) async throws -> ElfToolOutcome {
            let setupRecorder = ScreenAgentSetupRecorder(providersToHandOut: [
                ScriptedLanguageModelProvider(scriptedResponses: clickRounds(1) + [reportBack()]),
            ])
            let screenWork = ScreenWorkForTurn(
                totalStepsForRequest: 15,
                userWords: "click Save",
                prepareScreenAgent: { userWordsForConsent in setupRecorder.prepare(userWordsForConsent: userWordsForConsent) },
                captureScreenForElf: { _ in
                    screenshotComes ? FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)) : nil
                },
                screenLook: canLook ? ScreenLookForTurn(
                    heldCaptures: [],
                    coordinateConvention: .imagePixels,
                    captureFreshScreen: { FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)) }
                ) : nil
            )
            screenWork.showsMarksWhileActing = marksAreShown
            return try await handOver(#"{"task":"click Save"}"#, screenWork: screenWork, toolContext: toolContext)
        }

        let marksOffWithScreenshot = try await handOverReport(marksAreShown: false, canLook: true, screenshotComes: true)
        #expect(marksOffWithScreenshot.resultText.hasSuffix(ScreenWorkForTurn.marksAreOffNote))
        #expect(!marksOffWithScreenshot.resultText.contains("point_at"))
        #expect(!marksOffWithScreenshot.resultText.contains("look_at_screen"))
        #expect(marksOffWithScreenshot.image != nil)
        #expect(ScreenWorkForTurn.marksAreOffNote == "on-screen marks are off while acting: don't point or annotate; describe what the report says instead.")

        let marksOffWithoutScreenshot = try await handOverReport(marksAreShown: false, canLook: true, screenshotComes: false)
        #expect(marksOffWithoutScreenshot.resultText.hasSuffix("\n\n" + ScreenWorkForTurn.marksAreOffNote))
        #expect(!marksOffWithoutScreenshot.resultText.contains("look_at_screen"))

        // Marks on: exactly today's text.
        let marksOnWithScreenshot = try await handOverReport(marksAreShown: true, canLook: true, screenshotComes: true)
        #expect(marksOnWithScreenshot.resultText.contains("point_at and annotate now refer to this screenshot"))
        #expect(!marksOnWithScreenshot.resultText.contains("marks are off"))
        let marksOnWithoutScreenshot = try await handOverReport(marksAreShown: true, canLook: true, screenshotComes: false)
        #expect(marksOnWithoutScreenshot.resultText.hasSuffix("\n\n" + ScreenWorkForTurn.noFreshScreenshotLookFirstNote))
    }

    @Test func pointingAfterTheScreenAgentActedStaysUpWhileTheElfSpeaks() async {
        let (companionEventBus, overlayModel, manualHideScheduler) = makeOverlayModel()
        defer { manualHideScheduler.cancelEverything() }
        companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)))
        companionEventBus.emit(.actionsStarted(summary: "clicking Dark"))
        companionEventBus.emit(.speechStarted)
        // The Elf points on the fresh screenshot; the run ends after (the pipeline's clean-up).
        let pointer = samplePointer()
        companionEventBus.emit(.guidancePlaced(pointer: pointer, annotations: []))
        companionEventBus.emit(.actionsFinished)
        await letEventsArrive()
        manualHideScheduler.fireHides(dueWithin: 0.8)
        #expect(overlayModel.activePointer == pointer, "the action preview's 0.8 s hide is not for the Elf's own pointing")
        // While the Elf speaks, nothing hides it at all.
        manualHideScheduler.fireHides(dueWithin: 3_600)
        #expect(overlayModel.activePointer == pointer)

        // Speech ending applies the usual rules: at least a second, up to
        // the 3 s minimum since it was placed.
        companionEventBus.emit(.speechFinished)
        await letEventsArrive()
        manualHideScheduler.fireHides(dueWithin: 0.8)
        #expect(overlayModel.activePointer == pointer)
        manualHideScheduler.fireHides(dueWithin: 3)
        #expect(overlayModel.activePointer == nil)
    }

    @Test func aPointerWhoseHideCameDueWhileActingGoesByTheGuidanceRulesAfterwards() async {
        let (companionEventBus, overlayModel, manualHideScheduler) = makeOverlayModel()
        defer { manualHideScheduler.cancelEverything() }
        companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)))
        companionEventBus.emit(.actionsStarted(summary: "clicking Dark"))
        // Placed while the run is still on, with no speech: its hide is set…
        let pointer = samplePointer()
        companionEventBus.emit(.guidancePlaced(pointer: pointer, annotations: []))
        await letEventsArrive()
        // …and comes due while acting, so it's skipped.
        manualHideScheduler.fireHides(dueWithin: 3)
        #expect(overlayModel.activePointer == pointer)

        // The run ends: set again by the guidance rules, not the preview's 0.8 s.
        companionEventBus.emit(.actionsFinished)
        await letEventsArrive()
        manualHideScheduler.fireHides(dueWithin: 0.8)
        #expect(overlayModel.activePointer == pointer)
        manualHideScheduler.fireHides(dueWithin: 3)
        #expect(overlayModel.activePointer == nil, "it doesn't stay up forever")
    }

    @Test func anActionPreviewPointerGoesSoonAfterActing() async {
        let (companionEventBus, overlayModel, manualHideScheduler) = makeOverlayModel()
        defer { manualHideScheduler.cancelEverything() }
        companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)))
        companionEventBus.emit(.actionsStarted(summary: "clicking Dark"))
        companionEventBus.emit(.speechStarted)
        companionEventBus.emit(.actionPreviewed(samplePointer()))
        companionEventBus.emit(.actionsFinished)
        await letEventsArrive()
        #expect(overlayModel.activePointer != nil)
        manualHideScheduler.fireHides(dueWithin: 0.8)
        #expect(overlayModel.activePointer == nil)
    }
}
