//
//  ElfTaskRequeueTests.swift
//  elfhubTests
//
//  Background screen work: a run with the screen gets the foreground's
//  allowance for the model's thinking (20 s a step) on top of the steps'
//  and waits' time, and a run that failed because the service was busy or
//  the connection dropped is queued once more, two minutes later — a
//  second such failure finishes the task as failed.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfTaskRequeueTests {

    private func makeScheduler(provider: ScriptedLanguageModelProvider) throws -> (scheduler: ElfTaskScheduler, elfManager: ElfManager, cleanUp: () -> Void) {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        try elfManager.createElf(identity: .init(name: "Juniper"))
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in provider })
        return (scheduler, elfManager, { try? FileManager.default.removeItem(at: elfsDirectory) })
    }

    private static let busyServiceError = LanguageModelProviderError.streamFailed("overloaded_error: Overloaded")

    @Test func aBackgroundRunsDeadlineAllowsForModelThinking() {
        let runStartedAt = Date(timeIntervalSince1970: 1_000_000)
        let limits = ComputerUseRunLimits.standard
        let withScreen = ElfTaskScheduler.runDeadline(startingAt: runStartedAt, withScreen: true, limits: limits)
        let withoutScreen = ElfTaskScheduler.runDeadline(startingAt: runStartedAt, withScreen: false, limits: limits)
        #expect(withoutScreen == runStartedAt.addingTimeInterval(ElfTaskScheduler.maximumDurationPerRunInSeconds))
        #expect(withScreen == withoutScreen.addingTimeInterval(
            limits.maximumWholeRunDurationInSeconds
                + Double(limits.maximumSteps) * ComputerUseRequestBudget.modelSecondsAllowedPerStep
        ))
    }

    @Test func onlyABusyServiceOrADroppedConnectionIsTriedAgain() {
        #expect(ElfTaskScheduler.isBusyServiceFailure(Self.busyServiceError))
        #expect(ElfTaskScheduler.isBusyServiceFailure(LanguageModelProviderError.httpError(statusCode: 529, body: "overloaded")))
        #expect(ElfTaskScheduler.isBusyServiceFailure(LanguageModelProviderError.httpError(statusCode: 503, body: "unavailable")))
        #expect(ElfTaskScheduler.isBusyServiceFailure(URLError(.networkConnectionLost)))
        #expect(!ElfTaskScheduler.isBusyServiceFailure(LanguageModelProviderError.httpError(statusCode: 400, body: "bad")))
        #expect(!ElfTaskScheduler.isBusyServiceFailure(LanguageModelProviderError.httpError(statusCode: 429, body: "slow down")))
        #expect(!ElfTaskScheduler.isBusyServiceFailure(ElfAgentLoopError.budgetExceeded))
        #expect(!ElfTaskScheduler.isBusyServiceFailure(CancellationError()))
    }

    @Test func aTaskThatFailedOnABusyServiceIsQueuedAgainOnceAfterTwoMinutes() async throws {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("finish_task", ["summary": "done.", "files": []])]),
        ])
        provider.errorToThrowOnRequestNumber = (requestNumber: 1, error: Self.busyServiceError)
        let (scheduler, elfManager, cleanUp) = try makeScheduler(provider: provider)
        defer { cleanUp() }
        scheduler.busyServiceRequeueDelayInSeconds = 0.2
        var finishedTasks: [ElfTask] = []
        scheduler.onTaskFinished = { finishedTasks.append($0) }
        let enqueuedAt = Date()
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "find flights")
        await scheduler.waitUntilIdle()

        let requeuedTask = try #require(scheduler.tasks.first { $0.id == elfTask.id })
        #expect(requeuedTask.status == .queued)
        #expect(requeuedTask.transientFailureRetryCount == 1)
        let notBefore = try #require(requeuedTask.notBefore)
        // Measured from when it failed, not from now: a loaded machine may
        // take longer than the delay to get here.
        #expect(notBefore >= enqueuedAt.addingTimeInterval(0.2))
        #expect(finishedTasks.isEmpty)
        // Held back until then, even with room to run.
        #expect(ElfTaskScheduler.tasksToStart(queuedTasks: [requeuedTask], runningTasks: [], maximumConcurrentTasks: 3, now: notBefore.addingTimeInterval(-0.05)).isEmpty)
        #expect(ElfTaskScheduler.tasksToStart(queuedTasks: [requeuedTask], runningTasks: [], maximumConcurrentTasks: 3, now: notBefore).count == 1)
        // The journal says why the run ended and that it will be tried again.
        let juniperHome = try #require(elfManager.elf(withIdentifier: "juniper")).home
        let journalEndings = ElfTaskJournal(store: ElfTaskStore(home: juniperHome), taskIdentifier: elfTask.id).entries().compactMap { entry -> ElfTaskRunEndReason? in
            if case let .runEnded(reason) = entry.event { return reason }
            return nil
        }
        guard case let .failed(failureText) = journalEndings.last else {
            Issue.record("expected a failed run ending, got \(String(describing: journalEndings.last))")
            return
        }
        #expect(failureText.contains("trying again in 2 minutes"))

        // Two minutes later (shortened here) it runs again and finishes.
        try await Task.sleep(nanoseconds: 600_000_000)
        await scheduler.waitUntilIdle()
        let finishedTask = try #require(scheduler.tasks.first { $0.id == elfTask.id })
        #expect(finishedTask.status == .done)
        #expect(provider.receivedRequests.count == 2)
    }

    @Test func aSecondTransientFailureFinishesTheTaskAsFailed() async throws {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [])
        provider.errorToThrowOnRequestNumbers = [1, 2]
        provider.errorToThrowOnEveryListedRequest = Self.busyServiceError
        let (scheduler, _, cleanUp) = try makeScheduler(provider: provider)
        defer { cleanUp() }
        scheduler.busyServiceRequeueDelayInSeconds = 0.1
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "find flights")
        await scheduler.waitUntilIdle()
        try await Task.sleep(nanoseconds: 500_000_000)
        await scheduler.waitUntilIdle()
        let failedTask = try #require(scheduler.tasks.first { $0.id == elfTask.id })
        #expect(failedTask.status == .failed)
        #expect(failedTask.transientFailureRetryCount == 1)
        #expect(provider.receivedRequests.count == 2)
    }

    /// The user carrying a session on is a new run: a busy service then gets its own one retry, not none because an
    /// earlier run used it.
    @Test func continuingASessionGivesItsNextRunItsOwnRetry() async throws {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [])
        provider.errorToThrowOnRequestNumbers = [1, 2]
        provider.errorToThrowOnEveryListedRequest = Self.busyServiceError
        let (scheduler, _, cleanUp) = try makeScheduler(provider: provider)
        defer { cleanUp() }
        scheduler.busyServiceRequeueDelayInSeconds = 0.1
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "find flights")
        await scheduler.waitUntilIdle()
        try await Task.sleep(nanoseconds: 500_000_000)
        await scheduler.waitUntilIdle()
        #expect(scheduler.tasks.first { $0.id == elfTask.id }?.transientFailureRetryCount == 1)

        let continuedTask = try scheduler.continueTask(taskIdentifier: elfTask.id, followUp: "try once more", usersOwnWords: "try once more")
        #expect(continuedTask.transientFailureRetryCount == 0)
        await scheduler.waitUntilIdle()
    }

    @Test func aRequeuedTaskAsksForTheScreenAgain() async throws {
        // The worker asks for the screen, the user says yes, and the run
        // that has it fails on a busy service.
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("request_screen", ["reason": "fill in the form in Safari"])]),
        ])
        provider.errorToThrowOnRequestNumber = (requestNumber: 2, error: Self.busyServiceError)
        let (scheduler, _, cleanUp) = try makeScheduler(provider: provider)
        defer { cleanUp() }
        scheduler.busyServiceRequeueDelayInSeconds = 60
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "fill in the form")
        await scheduler.waitUntilIdle()
        try scheduler.answer(taskIdentifier: elfTask.id, answer: "yes go ahead")
        await scheduler.waitUntilIdle()
        let requeuedTask = try #require(scheduler.tasks.first { $0.id == elfTask.id })
        #expect(requeuedTask.status == .queued)
        // That yes was for the run that failed: the next one asks again.
        #expect(requeuedTask.screenGrantedAt == nil)
    }

    /// A run that changed something before the service gave out (here a
    /// file it wrote) fails as before: run again, it would do it twice.
    @Test func aRunThatChangedSomethingIsNotQueuedAgain() async throws {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("write_file", ["path": "flights.md", "content": "LHR 9:40"])]),
        ])
        provider.errorToThrowOnRequestNumber = (requestNumber: 2, error: Self.busyServiceError)
        let (scheduler, _, cleanUp) = try makeScheduler(provider: provider)
        defer { cleanUp() }
        scheduler.busyServiceRequeueDelayInSeconds = 60
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "find flights")
        await scheduler.waitUntilIdle()
        let failedTask = try #require(scheduler.tasks.first { $0.id == elfTask.id })
        #expect(failedTask.status == .failed)
        #expect(failedTask.transientFailureRetryCount == 0)
    }

    /// Requeued, then elfhub quit and opened again inside the two minutes:
    /// the relaunched scheduler starts it once its time comes, not only at
    /// the next unrelated start.
    @Test func aRequeuedTaskStillStartsAfterARelaunch() async throws {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: elfsDirectory) }
        let elfTaskIdentifier = try await requeueATaskThenQuit(elfsDirectory: elfsDirectory, delayInSeconds: 60)

        let relaunchedProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("finish_task", ["summary": "done.", "files": []])]),
        ])
        let relaunchedElfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        // Its time set from here, so a slow machine can't let it pass
        // before the relaunch has even loaded.
        let juniperTaskStore = ElfTaskStore(home: try #require(relaunchedElfManager.elf(withIdentifier: "juniper")).home)
        var requeuedTask = try #require(juniperTaskStore.tasks().first { $0.id == elfTaskIdentifier })
        let notBefore = Date().addingTimeInterval(1)
        requeuedTask.notBefore = notBefore
        try juniperTaskStore.save(requeuedTask)
        let relaunchedScheduler = ElfTaskScheduler(elfManager: relaunchedElfManager, languageModelProviderForWorker: { _ in relaunchedProvider })
        relaunchedScheduler.loadTasksAndResumeInterruptedOnes()
        if Date() < notBefore {
            #expect(relaunchedScheduler.tasks.first { $0.id == elfTaskIdentifier }?.status == .queued)
        }

        // Nothing else starts it: only the wake-up set at launch.
        for _ in 0..<100 where relaunchedScheduler.tasks.first(where: { $0.id == elfTaskIdentifier })?.status != .done {
            try await Task.sleep(nanoseconds: 100_000_000)
            await relaunchedScheduler.waitUntilIdle()
        }
        #expect(relaunchedScheduler.tasks.first { $0.id == elfTaskIdentifier }?.status == .done)
    }

    /// Runs a task that fails on a busy service and is queued again; the
    /// scheduler is gone when this returns, as after a quit.
    private func requeueATaskThenQuit(elfsDirectory: URL, delayInSeconds: TimeInterval) async throws -> UUID {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [])
        provider.errorToThrowOnRequestNumber = (requestNumber: 1, error: Self.busyServiceError)
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        try elfManager.createElf(identity: .init(name: "Juniper"))
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in provider })
        scheduler.busyServiceRequeueDelayInSeconds = delayInSeconds
        let elfTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "find flights")
        await scheduler.waitUntilIdle()
        #expect(scheduler.tasks.first { $0.id == elfTask.id }?.status == .queued)
        scheduler.cancelScheduledStartChecks()
        return elfTask.id
    }

    @Test func anOldTaskFileStillDecodes() throws {
        let oldTaskJSON = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","elfIdentifier":"juniper","instruction":"find flights","status":"queued"}"#
        let decodedTask = try JSONDecoder().decode(ElfTask.self, from: Data(oldTaskJSON.utf8))
        #expect(decodedTask.transientFailureRetryCount == 0)
        #expect(decodedTask.notBefore == nil)
    }
}
