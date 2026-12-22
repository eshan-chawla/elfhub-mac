//
//  ElfTaskScreenTests.swift
//  elfhubTests
//
//  A background task that needs the user's screen asks for it
//  (request_screen) and waits; a yes lets its next run hand screen work to
//  the screen agent (hand_to_screen_agent) and read its reports — the
//  worker itself never sees or acts on the screen — a no lets it carry on
//  without; the user stopping it on the screen parks it with a question
//  instead of failing it; and when the screen can't be used the task is
//  told why.
//

import Combine
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfTaskScreenTests {

    @MainActor
    private final class ScreenAccessRecorder {
        var requestCount = 0
        var finishCount = 0
        var preparedCount = 0
        var screen = FakeComputerUseScreen()
        var unavailableReason: String?
        /// The screen agent's own model, apart from the worker's.
        var screenAgentProvider = ScriptedLanguageModelProvider(scriptedResponses: [])
        /// The deadline the scheduler gave the screen work.
        var screenWorkDeadlineReceived: Date?
        /// Seconds from when the screen is granted to the screen work's
        /// deadline, in place of the scheduler's (to reach it in a test).
        var screenWorkDeadlineFromNowOverride: TimeInterval?
        /// The deadline the screen work was given: the scheduler's, or the override.
        var screenWorkDeadlineUsed: Date?
        /// The login session as CompanionManager reads it (locked, or another user's).
        var sessionUnavailability: ComputerUseScreenUnavailability?
        /// What the background prepare closure returns when the screen agent's own model is at a spend limit.
        var spendLimitRefusal: ScreenWorkUnavailable?
        var elfManager: ElfManager?
    }

    private func makeScheduler(
        scriptedResponses: [LanguageModelResponse],
        recorder: ScreenAccessRecorder
    ) throws -> (scheduler: ElfTaskScheduler, provider: ScriptedLanguageModelProvider, cleanUp: () -> Void) {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        try elfManager.createElf(identity: .init(name: "Juniper"))
        recorder.elfManager = elfManager
        let provider = ScriptedLanguageModelProvider(scriptedResponses: scriptedResponses)
        let scheduler = ElfTaskScheduler(
            elfManager: elfManager,
            languageModelProviderForWorker: { _ in provider },
            screenAccessForWorker: { _, _, _, screenWorkDeadline in
                recorder.requestCount += 1
                recorder.screenWorkDeadlineReceived = screenWorkDeadline
                if let unavailableReason = recorder.unavailableReason {
                    return .unavailable(reason: unavailableReason)
                }
                let screenWorkDeadlineUsed = recorder.screenWorkDeadlineFromNowOverride.map { Date().addingTimeInterval($0) } ?? screenWorkDeadline
                recorder.screenWorkDeadlineUsed = screenWorkDeadlineUsed
                let screenWork = ScreenWorkForTurn(
                    totalStepsForRequest: 15,
                    userWords: "",
                    deadline: screenWorkDeadlineUsed,
                    prepareScreenAgent: { _ in
                        if let spendLimitRefusal = recorder.spendLimitRefusal {
                            return .failure(spendLimitRefusal)
                        }
                        recorder.preparedCount += 1
                        return .success(ScreenWorkForTurn.ScreenAgentSetup(
                            languageModelProvider: recorder.screenAgentProvider,
                            screen: recorder.screen,
                            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
                        ))
                    },
                    currentScreenUnavailability: { recorder.sessionUnavailability }
                )
                return .granted(ElfWorkerScreenAccess(
                    screenWork: screenWork,
                    finish: { recorder.finishCount += 1 }
                ))
            }
        )
        return (scheduler, provider, { try? FileManager.default.removeItem(at: elfsDirectory) })
    }

    private func requestScreenCall() -> LanguageModelToolCall {
        ScriptedLanguageModelProvider.toolCall("request_screen", ["reason": "export the sheet from Numbers"])
    }

    private func handOverCall() -> LanguageModelToolCall {
        ScriptedLanguageModelProvider.toolCall("hand_to_screen_agent", ["task": "export the sheet from Numbers as a PDF"])
    }

    private func clickCall() -> LanguageModelToolCall {
        LanguageModelToolCall(toolCallIdentifier: "toolu_click", toolName: "left_click", argumentsJSON: #"{"coordinate":[100,200]}"#, toolsetName: "computer")
    }

    private func reportBack(_ status: String = "done", _ update: String = "exported it to the Desktop") -> LanguageModelResponse {
        ScriptedLanguageModelProvider.toolCalls([
            ScriptedLanguageModelProvider.toolCall("report_back", ["status": status, "update": update]),
        ])
    }

    private func finishCall(_ summary: String) -> LanguageModelToolCall {
        ScriptedLanguageModelProvider.toolCall("finish_task", ["summary": summary])
    }

    private func hasImage(_ request: LanguageModelRequest) -> Bool {
        request.messages.contains { message in
            message.content.contains { if case .image = $0 { return true }; return false }
        }
    }

    @Test func askingForTheScreenParksTheTaskWithAQuestion() async throws {
        let recorder = ScreenAccessRecorder()
        let (scheduler, _, cleanUp) = try makeScheduler(scriptedResponses: [ScriptedLanguageModelProvider.toolCalls([requestScreenCall()])], recorder: recorder)
        defer { cleanUp() }
        var tasksNeedingInput: [ElfTask] = []
        scheduler.onTaskNeedsInput = { tasksNeedingInput.append($0) }
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "export my budget")
        await scheduler.waitUntilIdle()
        let waitingTask = try #require(scheduler.task(withIdentifier: elfTask.id))
        #expect(waitingTask.status == .needsInput)
        #expect(waitingTask.isWaitingForTheScreen)
        #expect(waitingTask.pendingQuestion?.contains("export the sheet from Numbers") == true)
        #expect(waitingTask.pendingQuestion?.hasPrefix("Juniper needs your screen for a moment, to ") == true)
        #expect(waitingTask.pendingQuestion?.hasSuffix(". Okay to go ahead?") == true)
        #expect(tasksNeedingInput.map(\.id) == [elfTask.id])
        #expect(recorder.requestCount == 0)
    }

    @Test func aGrantedTaskHandsOverInsteadOfActing() async throws {
        let recorder = ScreenAccessRecorder()
        recorder.screenAgentProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([clickCall()]),
            reportBack(),
        ])
        let (scheduler, provider, cleanUp) = try makeScheduler(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([requestScreenCall()]),
            ScriptedLanguageModelProvider.toolCalls([handOverCall()]),
            ScriptedLanguageModelProvider.toolCalls([finishCall("Exported it to your Desktop.")]),
        ], recorder: recorder)
        defer { cleanUp() }
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "export my budget")
        await scheduler.waitUntilIdle()
        try scheduler.answer(taskIdentifier: elfTask.id, answer: "yes go ahead")
        await scheduler.waitUntilIdle()

        let juniperHome = try #require(recorder.elfManager?.elf(withIdentifier: "juniper")).home
        let journalEvents = ElfTaskJournal(store: ElfTaskStore(home: juniperHome), taskIdentifier: elfTask.id).entries().map(\.event)
        #expect(journalEvents.contains(.screenGranted))
        let screenWorkEffectPosition = try #require(journalEvents.firstIndex {
            if case .outsideEffect(.screenWork, _) = $0 { return true }
            return false
        })
        #expect(screenWorkEffectPosition < (journalEvents.lastIndex(of: .runEnded(reason: .finished)) ?? -1))
        #expect(journalEvents.filter { if case .outsideEffect(.screenWork, _) = $0 { return true } else { return false } }.count == 1)

        let finishedTask = try #require(scheduler.task(withIdentifier: elfTask.id))
        #expect(finishedTask.status == .done)
        #expect(!finishedTask.screenGrantedForNextRun)
        #expect(recorder.requestCount == 1)
        #expect(recorder.finishCount == 1)
        #expect(recorder.preparedCount == 1)
        #expect(recorder.screen.performedActions.count == 1)
        #expect(!recorder.screenAgentProvider.receivedRequests.isEmpty)

        let screenRunRequest = provider.receivedRequests[1]
        let screenRunToolNames = Set(screenRunRequest.tools.map(\.name))
        #expect(screenRunToolNames.contains("hand_to_screen_agent"))
        #expect(!screenRunToolNames.contains("perform_screen_action"))
        // It doesn't ask for the screen it already has.
        #expect(!screenRunToolNames.contains("request_screen"))
        #expect(!hasImage(screenRunRequest))
        #expect(!screenRunRequest.usesAnthropicComputerToolset)
        let screenRunText = screenRunRequest.messages.last?.content.compactMap { if case let .text(text) = $0 { return text }; return nil }.joined() ?? ""
        #expect(screenRunText.contains(ElfTaskScheduler.screenGrantedNote))
    }

    @Test func aScreenYesARunNeverUsedIsKeptWhenItPausesAtASpendLimit() async throws {
        let recorder = ScreenAccessRecorder()
        let (scheduler, provider, cleanUp) = try makeScheduler(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([requestScreenCall()]),
            ScriptedLanguageModelProvider.toolCalls([finishCall("Exported it to your Desktop.")]),
        ], recorder: recorder)
        defer { cleanUp() }
        // The run the user said yes to stops at its first request, before any hand-over.
        provider.errorToThrowOnRequestNumber = (requestNumber: 2, error: sampleSpendLimitReachedError())
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "export my budget")
        await scheduler.waitUntilIdle()
        try scheduler.answer(taskIdentifier: elfTask.id, answer: "yes go ahead")
        await scheduler.waitUntilIdle()
        let pausedTask = try #require(scheduler.task(withIdentifier: elfTask.id))
        #expect(pausedTask.status == .needsInput)
        #expect(pausedTask.pendingQuestion == ElfTaskScheduler.questionAtSpendLimit(sampleSpendLimitReachedError()))
        #expect(pausedTask.screenGrantedForNextRun)
        #expect(recorder.requestCount == 1)
        #expect(recorder.preparedCount == 0)

        // "go on" once the limit is raised: the next run has the screen without asking again.
        try scheduler.answer(taskIdentifier: elfTask.id, answer: "go on")
        await scheduler.waitUntilIdle()
        #expect(scheduler.task(withIdentifier: elfTask.id)?.status == .done)
        #expect(recorder.requestCount == 2)
        let resumedRunText = provider.receivedRequests.last?.messages.last?.content.compactMap {
            if case let .text(text) = $0 { return text }
            return nil
        }.joined() ?? ""
        #expect(resumedRunText.contains(ElfTaskScheduler.screenGrantedNote))
    }

    /// The screen agent's model at its limit while the worker's isn't: the refused hand-over pauses the task with the
    /// spend-limit question at once, however often the worker would have tried again, never failing it.
    @Test func aTaskWhoseScreenAgentIsAtASpendLimitPausesInsteadOfFailing() async throws {
        let recorder = ScreenAccessRecorder()
        recorder.spendLimitRefusal = ScreenWorkForTurn.unavailableAtSpendLimit(
            screenAgentConfiguration: gpt54Configuration,
            spendLimitCheck: { _ in .stopped(sampleSpendLimitReachedError()) }
        )
        // A worker that keeps handing over after each refusal, which three failures in a row would once have failed.
        let (scheduler, provider, cleanUp) = try makeScheduler(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([requestScreenCall()]),
            ScriptedLanguageModelProvider.toolCalls([handOverCall()]),
            ScriptedLanguageModelProvider.toolCalls([handOverCall()]),
            ScriptedLanguageModelProvider.toolCalls([handOverCall()]),
            ScriptedLanguageModelProvider.toolCalls([handOverCall()]),
            ScriptedLanguageModelProvider.toolCalls([finishCall("Exported it to your Desktop.")]),
        ], recorder: recorder)
        defer { cleanUp() }
        var errorsOfFailedRuns: [Error] = []
        scheduler.onTaskRunFailedWithError = { errorsOfFailedRuns.append($0) }
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "export my budget")
        await scheduler.waitUntilIdle()
        try scheduler.answer(taskIdentifier: elfTask.id, answer: "yes go ahead")
        await scheduler.waitUntilIdle()

        let pausedTask = try #require(scheduler.task(withIdentifier: elfTask.id))
        #expect(pausedTask.status == .needsInput)
        #expect(pausedTask.pendingQuestion == ElfTaskScheduler.questionAtSpendLimit(sampleSpendLimitReachedError()))
        #expect(pausedTask.failureReason == nil)
        #expect(errorsOfFailedRuns.isEmpty)
        // The run ended on the first refusal: the request that asked for the screen, then one that handed over.
        #expect(provider.receivedRequests.count == 2)
        #expect(recorder.preparedCount == 0)
        // Nothing reached the screen, so the user's yes is kept for the run after they raise the limit.
        #expect(pausedTask.screenGrantedForNextRun)
        let juniperHome = try #require(recorder.elfManager?.elf(withIdentifier: "juniper")).home
        let journalEvents = ElfTaskJournal(store: ElfTaskStore(home: juniperHome), taskIdentifier: elfTask.id).entries().map(\.event)
        #expect(journalEvents.contains(.questionAsked(question: ElfTaskScheduler.questionAtSpendLimit(sampleSpendLimitReachedError()))))
        #expect(journalEvents.last == .runEnded(reason: .askedAQuestion))
    }

    /// Its screen work is saved with the task as it goes — open while the
    /// sub-task runs, then with its report — so the hub can show it.
    @Test func aBackgroundTaskKeepsItsScreenWorkRecord() async throws {
        let recorder = ScreenAccessRecorder()
        recorder.screenAgentProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([clickCall()]),
            reportBack("done", "exported it to the Desktop"),
        ])
        let (scheduler, _, cleanUp) = try makeScheduler(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([requestScreenCall()]),
            ScriptedLanguageModelProvider.toolCalls([handOverCall()]),
            ScriptedLanguageModelProvider.toolCalls([finishCall("Exported it to your Desktop.")]),
        ], recorder: recorder)
        defer { cleanUp() }
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "export my budget")
        await scheduler.waitUntilIdle()
        #expect(scheduler.task(withIdentifier: elfTask.id)?.screenAgentRuns.isEmpty == true)

        var publishedRuns: [[SavedScreenAgentRun]] = []
        let tasksSubscription = scheduler.$tasks.sink { publishedTasks in
            if let publishedTask = publishedTasks.first(where: { $0.id == elfTask.id }) {
                publishedRuns.append(publishedTask.screenAgentRuns)
            }
        }
        defer { tasksSubscription.cancel() }
        try scheduler.answer(taskIdentifier: elfTask.id, answer: "yes")
        await scheduler.waitUntilIdle()

        let finishedTask = try #require(scheduler.task(withIdentifier: elfTask.id))
        #expect(finishedTask.status == .done)
        #expect(finishedTask.screenAgentRuns.count == 1)
        let savedSubtask = try #require(finishedTask.screenAgentRuns.first?.subtasks.first)
        #expect(savedSubtask.task == "export the sheet from Numbers as a PDF")
        #expect(savedSubtask.status == "done")
        #expect(savedSubtask.update == "exported it to the Desktop")
        #expect(savedSubtask.ending == .reported)
        #expect(savedSubtask.steps.count == 1)
        #expect(savedSubtask.stepsTaken == 1)
        // It was stored while the sub-task was still going.
        #expect(publishedRuns.contains { runs in runs.first?.subtasks.first?.ending == nil && runs.first?.subtasks.isEmpty == false })
    }

    @Test func theWorkerReadsTheReport() async throws {
        let recorder = ScreenAccessRecorder()
        recorder.screenAgentProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([clickCall()]),
            reportBack(),
        ])
        let (scheduler, provider, cleanUp) = try makeScheduler(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([requestScreenCall()]),
            ScriptedLanguageModelProvider.toolCalls([handOverCall()]),
            ScriptedLanguageModelProvider.toolCalls([finishCall("Exported it to your Desktop.")]),
        ], recorder: recorder)
        defer { cleanUp() }
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "export my budget")
        await scheduler.waitUntilIdle()
        try scheduler.answer(taskIdentifier: elfTask.id, answer: "yes")
        await scheduler.waitUntilIdle()

        // The screen run's second request: after the hand-over.
        let requestAfterHandOver = provider.receivedRequests[2]
        let toolResultTexts = requestAfterHandOver.messages.flatMap(\.content).compactMap { block -> String? in
            if case let .toolResult(_, toolName, resultText) = block, toolName == "hand_to_screen_agent" { return resultText }
            return nil
        }
        #expect(toolResultTexts.count == 1)
        #expect(toolResultTexts.first?.hasPrefix("screen agent report") == true)
        #expect(!hasImage(requestAfterHandOver))
    }

    /// The screen work's deadline comes before the run's, so a worker whose
    /// screen agent ran out of time still reads its report and finishes.
    @Test func aWorkerWhoseScreenWorkHitsItsDeadlineStillReadsTheReportAndFinishes() async throws {
        #expect(ElfTaskScheduler.workerTimeAfterScreenWorkInSeconds == ComputerUseRunLimits.maximumSingleWaitInSeconds + 3 * 60)
        let runDeadline = Date(timeIntervalSince1970: 10_000)
        #expect(ElfTaskScheduler.screenWorkDeadline(runDeadline: runDeadline) == runDeadline.addingTimeInterval(-ElfTaskScheduler.workerTimeAfterScreenWorkInSeconds))

        let recorder = ScreenAccessRecorder()
        // The screen work's deadline passes while its screen agent thinks
        // about its first step (measured from the deadline itself, so it
        // holds however late that round starts): the step runs, and the
        // next round never starts.
        recorder.screenWorkDeadlineFromNowOverride = 5
        let screenAgentProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([clickCall()]),
            reportBack(),
        ])
        screenAgentProvider.beforeEachResponse = {
            let secondsUntilDeadline = recorder.screenWorkDeadlineUsed.map { $0.timeIntervalSinceNow } ?? 0
            screenAgentProvider.responseDelayInSeconds = screenAgentProvider.receivedRequests.count == 1
                ? max(0, secondsUntilDeadline) + 0.2
                : 0
        }
        recorder.screenAgentProvider = screenAgentProvider
        let (scheduler, provider, cleanUp) = try makeScheduler(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([requestScreenCall()]),
            ScriptedLanguageModelProvider.toolCalls([handOverCall()]),
            ScriptedLanguageModelProvider.toolCalls([finishCall("Got partway; the export itself is left.")]),
        ], recorder: recorder)
        defer { cleanUp() }
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "export my budget")
        await scheduler.waitUntilIdle()
        let answeredAt = Date()
        try scheduler.answer(taskIdentifier: elfTask.id, answer: "yes")
        await scheduler.waitUntilIdle()
        let idleAgainAt = Date()

        let finishedTask = try #require(scheduler.task(withIdentifier: elfTask.id))
        #expect(finishedTask.status == .done)
        let requestAfterHandOver = try #require(provider.receivedRequests.count > 2 ? provider.receivedRequests[2] : nil)
        let handOverResultText = requestAfterHandOver.messages.flatMap(\.content).compactMap { block -> String? in
            if case let .toolResult(_, toolName, resultText) = block, toolName == "hand_to_screen_agent" { return resultText }
            return nil
        }.joined()
        #expect(handOverResultText.contains(ScreenAgentRunner.requestTimeRanOutReason))
        #expect(recorder.screenAgentProvider.receivedRequests.count == 1, "the screen agent's report_back round never came")

        // The scheduler's own deadline for the screen work leaves the run
        // time for a wait under way and the worker's last rounds.
        let screenWorkDeadline = try #require(recorder.screenWorkDeadlineReceived)
        let expectedSecondsFromRunStart = ElfTaskScheduler.maximumDurationPerRunInSeconds
            + ComputerUseRunLimits.current().maximumWholeRunDurationInSeconds
            + Double(ComputerUseRunLimits.current().maximumSteps) * ComputerUseRequestBudget.modelSecondsAllowedPerStep
            - ElfTaskScheduler.workerTimeAfterScreenWorkInSeconds
        // Counted from the run's start, which is some time between the answer and the run's end, however slow the machine.
        let runStartedAt = screenWorkDeadline.addingTimeInterval(-expectedSecondsFromRunStart)
        #expect(runStartedAt > answeredAt.addingTimeInterval(-1))
        #expect(runStartedAt < idleAgainAt.addingTimeInterval(1))
    }

    @Test func aNoLetsItCarryOnWithoutTheScreen() async throws {
        let recorder = ScreenAccessRecorder()
        let (scheduler, provider, cleanUp) = try makeScheduler(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([requestScreenCall()]),
            ScriptedLanguageModelProvider.toolCalls([finishCall("I couldn't export it without your screen.")]),
        ], recorder: recorder)
        defer { cleanUp() }
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "export my budget")
        await scheduler.waitUntilIdle()
        try scheduler.answer(taskIdentifier: elfTask.id, answer: "no, not now")
        await scheduler.waitUntilIdle()
        #expect(recorder.requestCount == 0)
        #expect(!provider.receivedRequests[1].usesAnthropicComputerToolset)
        #expect(scheduler.task(withIdentifier: elfTask.id)?.status == .done)
    }

    @Test func withoutAGrantTheWorkerHasNoHandOver() async throws {
        let recorder = ScreenAccessRecorder()
        let (scheduler, provider, cleanUp) = try makeScheduler(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([finishCall("Done without the screen.")]),
        ], recorder: recorder)
        defer { cleanUp() }
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "summarize my notes")
        await scheduler.waitUntilIdle()
        let firstRunToolNames = Set(provider.receivedRequests[0].tools.map(\.name))
        #expect(!firstRunToolNames.contains("hand_to_screen_agent"))
        #expect(firstRunToolNames.contains("request_screen"))
        #expect(recorder.requestCount == 0)
        #expect(scheduler.task(withIdentifier: elfTask.id)?.status == .done)
    }

    @Test func stoppedOnTheScreenAsksHowToGoOn() async throws {
        let recorder = ScreenAccessRecorder()
        recorder.screen.scriptedOutcomes = [.stoppedByUser]
        recorder.screenAgentProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([clickCall()]),
            reportBack(),
        ])
        let (scheduler, _, cleanUp) = try makeScheduler(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([requestScreenCall()]),
            ScriptedLanguageModelProvider.toolCalls([handOverCall()]),
        ], recorder: recorder)
        defer { cleanUp() }
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "export my budget")
        await scheduler.waitUntilIdle()
        try scheduler.answer(taskIdentifier: elfTask.id, answer: "yes")
        await scheduler.waitUntilIdle()
        let parkedTask = try #require(scheduler.task(withIdentifier: elfTask.id))
        #expect(parkedTask.status == .needsInput)
        #expect(parkedTask.pendingQuestion == ElfTaskScheduler.stoppedOnTheScreenQuestion)
        #expect(!parkedTask.isWaitingForTheScreen)
        #expect(recorder.finishCount == 1)
    }

    @Test func theUsersStepOnTheScreenAsksHowToGoOn() async throws {
        let recorder = ScreenAccessRecorder()
        recorder.screen.scriptedOutcomes = [.handedToUser(reason: "that's a password field.")]
        recorder.screenAgentProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([clickCall()]),
            reportBack(),
        ])
        // After the report the worker only talks, so it never finishes.
        let (scheduler, _, cleanUp) = try makeScheduler(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([requestScreenCall()]),
            ScriptedLanguageModelProvider.toolCalls([handOverCall()]),
        ], recorder: recorder)
        defer { cleanUp() }
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "export my budget")
        await scheduler.waitUntilIdle()
        try scheduler.answer(taskIdentifier: elfTask.id, answer: "yes")
        await scheduler.waitUntilIdle()
        let parkedTask = try #require(scheduler.task(withIdentifier: elfTask.id))
        #expect(parkedTask.status == .needsInput)
        #expect(parkedTask.pendingQuestion == "That's a password field. Should I carry on another way, or leave it there?")
    }

    @Test func aBackgroundTaskAsksAfterTheMacSlept() async throws {
        let recorder = ScreenAccessRecorder()
        // The task's run on the screen, as CompanionManager begins it; the
        // Mac sleeps before its step, so the coordinator refuses the step.
        let wakeGuard = FakeComputerUseWakeGuard()
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: wakeGuard)
        let turnToken = screenActionCoordinator.beginTurn()
        let runIdentifier = screenActionCoordinator.beginComputerUseRun(watchesForTakeoverFromStart: true)
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: true) }
        wakeGuard.simulate(.wentToSleep)
        let runApproval = ComputerUseRunApproval(asksBeforeFirstStep: true)
        recorder.screen.performThrough = { action, capture, stepDescription in
            await screenActionCoordinator.performActionInComputerUseRun(
                action,
                screenCapture: capture,
                userUtterance: "export my budget",
                turnToken: turnToken,
                runApproval: runApproval,
                stepDescription: stepDescription
            )
        }
        recorder.screenAgentProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([clickCall()]),
            reportBack(),
        ])
        let (scheduler, _, cleanUp) = try makeScheduler(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([requestScreenCall()]),
            ScriptedLanguageModelProvider.toolCalls([handOverCall()]),
        ], recorder: recorder)
        defer { cleanUp() }
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "export my budget")
        await scheduler.waitUntilIdle()
        try scheduler.answer(taskIdentifier: elfTask.id, answer: "yes")
        await scheduler.waitUntilIdle()
        let parkedTask = try #require(scheduler.task(withIdentifier: elfTask.id))
        #expect(parkedTask.status == .needsInput)
        #expect(parkedTask.pendingQuestion == "The Mac went to sleep. Should I carry on another way, or leave it there?")
        #expect(recorder.screen.performedActions.isEmpty)
    }

    @Test func aBackgroundTaskNeverCapturesALockedScreen() async throws {
        let recorder = ScreenAccessRecorder()
        // The Mac was locked when the task's hand-over came.
        recorder.sessionUnavailability = .screenLocked
        let (scheduler, provider, cleanUp) = try makeScheduler(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([requestScreenCall()]),
            ScriptedLanguageModelProvider.toolCalls([handOverCall()]),
            ScriptedLanguageModelProvider.toolCalls([finishCall("Couldn't use the screen while it was locked.")]),
        ], recorder: recorder)
        defer { cleanUp() }
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "export my budget")
        await scheduler.waitUntilIdle()
        try scheduler.answer(taskIdentifier: elfTask.id, answer: "yes")
        await scheduler.waitUntilIdle()
        // Refused before the screen agent was prepared, so nothing was captured.
        #expect(recorder.preparedCount == 0)
        #expect(recorder.screen.captureCount == 0)
        #expect(recorder.screen.performedActions.isEmpty)
        let workerTextAfterHandOver = provider.receivedRequests.last?.messages.last?.content.compactMap { block -> String? in
            if case let .toolResult(_, _, resultText) = block { return resultText }
            return nil
        }.joined() ?? ""
        #expect(workerTextAfterHandOver.contains(ScreenWorkForTurn.screenUnavailableReason(.screenLocked)))
        #expect(scheduler.task(withIdentifier: elfTask.id)?.status == .done)
    }

    @Test func whenTheScreenCantBeUsedTheTaskIsToldWhy() async throws {
        let recorder = ScreenAccessRecorder()
        recorder.unavailableReason = "acting on the screen is switched off"
        let (scheduler, provider, cleanUp) = try makeScheduler(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([requestScreenCall()]),
            ScriptedLanguageModelProvider.toolCalls([finishCall("Couldn't use the screen.")]),
        ], recorder: recorder)
        defer { cleanUp() }
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "export my budget")
        await scheduler.waitUntilIdle()
        try scheduler.answer(taskIdentifier: elfTask.id, answer: "yes")
        await scheduler.waitUntilIdle()
        let secondRunText = provider.receivedRequests[1].messages.last?.content.compactMap { if case let .text(text) = $0 { return text }; return nil }.joined() ?? ""
        #expect(secondRunText.contains("acting on the screen is switched off"))
        #expect(scheduler.task(withIdentifier: elfTask.id)?.status == .done)
        let secondRunToolNames = Set(provider.receivedRequests[1].tools.map(\.name))
        #expect(!secondRunToolNames.contains("hand_to_screen_agent"))
    }
}
