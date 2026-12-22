//
//  ComputerUseWakeGuardTests.swift
//  elfhubTests
//
//  A run on the screen keeps the Mac awake from its start to its end (one
//  assertion, released when the run ends or a newer run replaces it, and
//  never made in the unit-test host), and the Mac sleeping or locking
//  anyway stops the run safely: no step fires on a locked screen, a wait
//  ends at once, and the sub-task ends as the user's step with the reason.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

/// Counts assertions instead of holding the Mac awake, and lets a test
/// make the Mac "sleep" or "lock".
@MainActor
final class FakeComputerUseWakeGuard: ComputerUseWakeGuarding {
    private(set) var assertionsCreated = 0
    private(set) var assertionsReleased = 0
    private(set) var isHoldingAssertion = false
    private var onScreenBecameUnavailable: ((ComputerUseScreenUnavailability) -> Void)?
    var isWatching: Bool { onScreenBecameUnavailable != nil }
    /// What the session check (CGSessionCopyCurrentDictionary) finds.
    var sessionUnavailability: ComputerUseScreenUnavailability?

    func keepAwake() {
        allowSleep()
        assertionsCreated += 1
        isHoldingAssertion = true
    }

    func allowSleep() {
        guard isHoldingAssertion else { return }
        assertionsReleased += 1
        isHoldingAssertion = false
    }

    func startWatching(onScreenBecameUnavailable: @escaping (ComputerUseScreenUnavailability) -> Void) {
        self.onScreenBecameUnavailable = onScreenBecameUnavailable
    }

    func stopWatching() {
        onScreenBecameUnavailable = nil
    }

    func currentSessionUnavailability() -> ComputerUseScreenUnavailability? { sessionUnavailability }

    /// As if the system posted the sleep, lock or user-switch notification.
    func simulate(_ unavailability: ComputerUseScreenUnavailability) {
        onScreenBecameUnavailable?(unavailability)
    }
}

@MainActor
struct ComputerUseWakeGuardTests {

    private func clickAction(x: CGFloat = 100) -> CompanionScreenAction {
        .click(screenshotPixel: CGPoint(x: x, y: 200), label: "Export", screenNumber: nil)
    }

    private func firstCapture() -> CompanionScreenCapture {
        FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
    }

    /// A live screen whose pictures come from `capturer`, never the real screen.
    private func makeLiveScreen(screenActionCoordinator: ScreenActionCoordinator, capturer: ComputerUseScreenCapturer) -> ComputerUseLiveScreen {
        ComputerUseLiveScreen(
            screenActionCoordinator: screenActionCoordinator,
            visionProfile: .claudeStandardResolution,
            displayID: CGMainDisplayID(),
            userUtterance: "export my budget",
            turnToken: screenActionCoordinator.beginTurn(),
            runApproval: ComputerUseRunApproval(),
            capturer: capturer
        )
    }

    /// Never calls ScreenCaptureKit or Accessibility: every capture calls
    /// `countCapture` and returns `firstCapture()` or `Data([1])`, the window
    /// in front reads as nothing, and settling doesn't wait.
    private func countingCapturer(countCapture: @escaping @MainActor () -> Void) -> ComputerUseScreenCapturer {
        ComputerUseScreenCapturer(
            captureDisplay: { _, _, _ in
                countCapture()
                return firstCapture()
            },
            captureComparisonFrame: { _ in
                countCapture()
                return Data([1])
            },
            captureZoomedRegion: { _, _ in
                countCapture()
                return Data([1])
            },
            snapshotOfFrontmostWindow: { nil },
            sleepWhileSettling: { _ in }
        )
    }

    // MARK: - Keeping the Mac awake

    @Test func theAssertionIsHeldForTheWholeRunAndReleased() {
        let wakeGuard = FakeComputerUseWakeGuard()
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: wakeGuard)
        #expect(!wakeGuard.isHoldingAssertion)
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        #expect(wakeGuard.isHoldingAssertion && wakeGuard.isWatching)
        // Waiting for the screen is part of the run.
        screenActionCoordinator.showComputerUseRunWaiting(summary: "waiting 30 s for the screen")
        #expect(wakeGuard.isHoldingAssertion)
        // An unknown run finishing doesn't let the Mac sleep.
        screenActionCoordinator.finishComputerUseRun(UUID(), didTryToAct: false)
        #expect(wakeGuard.isHoldingAssertion)
        screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false)
        #expect(!wakeGuard.isHoldingAssertion && !wakeGuard.isWatching)
        #expect(wakeGuard.assertionsCreated == 1 && wakeGuard.assertionsReleased == 1)
    }

    @Test func aSecondBeginReleasesTheFirstAssertion() {
        let wakeGuard = FakeComputerUseWakeGuard()
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: wakeGuard)
        let olderRunIdentifier = screenActionCoordinator.beginComputerUseRun()
        let newerRunIdentifier = screenActionCoordinator.beginComputerUseRun()
        #expect(wakeGuard.assertionsCreated == 2 && wakeGuard.assertionsReleased == 1)
        #expect(wakeGuard.isHoldingAssertion)
        // The replaced run finishing late leaves the newer one's assertion.
        screenActionCoordinator.finishComputerUseRun(olderRunIdentifier, didTryToAct: false)
        #expect(wakeGuard.isHoldingAssertion)
        screenActionCoordinator.finishComputerUseRun(newerRunIdentifier, didTryToAct: false)
        #expect(!wakeGuard.isHoldingAssertion && wakeGuard.assertionsReleased == 2)
    }

    @Test func noAssertionInTheTestHost() {
        #expect(ScreenActionCoordinator().wakeGuard is InertComputerUseWakeGuard)
        #expect(ComputerUseWakeGuards.forThisProcess() is InertComputerUseWakeGuard)
        // Even the real guard, made here, holds nothing.
        let systemWakeGuard = SystemComputerUseWakeGuard()
        systemWakeGuard.keepAwake()
        #expect(!systemWakeGuard.isHoldingAssertion)
        systemWakeGuard.allowSleep()
    }

    // MARK: - Sleeping or locking anyway

    @Test func theSessionStateNamesTheReason() {
        #expect(ComputerUseScreenUnavailability.fromSessionState(isScreenLocked: false, isOnConsole: true) == nil)
        #expect(ComputerUseScreenUnavailability.fromSessionState(isScreenLocked: true, isOnConsole: true) == .screenLocked)
        #expect(ComputerUseScreenUnavailability.fromSessionState(isScreenLocked: false, isOnConsole: false) == .switchedToAnotherUser)
        #expect(ComputerUseScreenUnavailability.wentToSleep.reason == "the Mac went to sleep.")
        #expect(ComputerUseScreenUnavailability.screenLocked.reason == "the screen locked.")
        #expect(ComputerUseScreenUnavailability.switchedToAnotherUser.reason == "you switched to another user.")
    }

    @Test func noActionFiresWhileTheScreenIsLocked() async {
        let wakeGuard = FakeComputerUseWakeGuard()
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: wakeGuard)
        let turnToken = screenActionCoordinator.beginTurn()
        // Watching for takeover from the start, as a background run does:
        // the lock is still what ends it, not "you've got it".
        let runIdentifier = screenActionCoordinator.beginComputerUseRun(watchesForTakeoverFromStart: true)
        // No notification arrived; the session check before acting finds it.
        wakeGuard.sessionUnavailability = .screenLocked
        let stepPerformance = await screenActionCoordinator.performActionInComputerUseRun(
            clickAction(),
            screenCapture: firstCapture(),
            userUtterance: "export my budget",
            turnToken: turnToken,
            runApproval: ComputerUseRunApproval(),
            stepDescription: "Step 1 of 15 · click the Export"
        )
        #expect(stepPerformance.outcome == .handedToUser(reason: "the screen locked."))
        #expect(stepPerformance.screenUnavailability == .screenLocked)
        #expect(stepPerformance.receipt == nil)
        #expect(!screenActionCoordinator.isRunningActions)
        // The rest of the run stays refused, even once the session looks fine.
        wakeGuard.sessionUnavailability = nil
        #expect(screenActionCoordinator.screenUnavailability == .screenLocked)
        screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false)

        // Another user's session is refused too; the next run starts clear.
        let nextRunIdentifier = screenActionCoordinator.beginComputerUseRun()
        #expect(screenActionCoordinator.screenUnavailability == nil)
        wakeGuard.sessionUnavailability = .switchedToAnotherUser
        let switchedAwayPerformance = await screenActionCoordinator.performActionInComputerUseRun(
            clickAction(),
            screenCapture: firstCapture(),
            userUtterance: "export my budget",
            turnToken: turnToken,
            runApproval: ComputerUseRunApproval(),
            stepDescription: "Step 1 of 15 · click the Export"
        )
        #expect(switchedAwayPerformance.outcome == .handedToUser(reason: "you switched to another user."))
        screenActionCoordinator.finishComputerUseRun(nextRunIdentifier, didTryToAct: false)

        // The refusal is in the action log as the user's step, with why.
        if ComputerUseAuditLog.shared.isLoggingEnabled {
            let loggedEntries = ComputerUseAuditLog.shared.loadEntries()
            #expect(loggedEntries.contains { entry in
                entry.outcome == .handedToUser && entry.consentDecision == "user's step: the screen locked."
            })
        }
    }

    @Test func thePointerIsNeverPutBackOnASleepingOrLockedScreen() {
        let wakeGuard = FakeComputerUseWakeGuard()
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: wakeGuard)
        var restoredPointerLocations: [CGPoint] = []
        screenActionCoordinator.restorePointerIfUntouched = { originalPointerLocation in
            restoredPointerLocations.append(originalPointerLocation)
        }
        // The Mac slept during the run: no synthetic move at its end.
        let sleptRunIdentifier = screenActionCoordinator.beginComputerUseRun()
        wakeGuard.simulate(.wentToSleep)
        screenActionCoordinator.finishComputerUseRun(sleptRunIdentifier, didTryToAct: true)
        #expect(restoredPointerLocations.isEmpty)

        // Locked with no notification seen: the session check finds it.
        let lockedRunIdentifier = screenActionCoordinator.beginComputerUseRun()
        wakeGuard.sessionUnavailability = .screenLocked
        screenActionCoordinator.finishComputerUseRun(lockedRunIdentifier, didTryToAct: true)
        #expect(restoredPointerLocations.isEmpty)

        // An ordinary run puts it back (when the pointer's place is known).
        wakeGuard.sessionUnavailability = nil
        let ordinaryRunIdentifier = screenActionCoordinator.beginComputerUseRun()
        screenActionCoordinator.finishComputerUseRun(ordinaryRunIdentifier, didTryToAct: true)
        let pointerLocationIsKnown = ScreenActionSynthesizer.currentPointerLocation() != nil
        #expect(restoredPointerLocations.count == (pointerLocationIsKnown ? 1 : 0))
    }

    @Test func sleepEndsAWaitAtOnce() async throws {
        let wakeGuard = FakeComputerUseWakeGuard()
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: wakeGuard)
        let liveScreen = makeLiveScreen(screenActionCoordinator: screenActionCoordinator, capturer: countingCapturer {})
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        let computerUseSession = ComputerUseSession(
            screen: liveScreen,
            firstCapture: firstCapture(),
            coordinateConvention: .imagePixels,
            limits: .standard
        )
        // Measured from the moment the Mac "sleeps": the full suite keeps the
        // main actor busy, so when that moment comes varies.
        let sleepTask = Task { @MainActor () -> Date in
            try? await Task.sleep(nanoseconds: 150_000_000)
            wakeGuard.simulate(.wentToSleep)
            return Date()
        }
        let requestedWaitSeconds = 120.0
        // A wait that ran out would take the whole 120 s; anything under half of it means the sleep ended it.
        // The margin absorbs the main-actor load of the parallel full suite, which delays the step's end.
        let longestSecondsThatShowsTheSleepEndedTheWait = requestedWaitSeconds / 2
        let stepResult = await computerUseSession.runStep([
            LanguageModelToolCall(toolCallIdentifier: "w", toolName: "wait", argumentsJSON: #"{"duration":120}"#, toolsetName: "computer"),
        ])
        let wentToSleepAt = await sleepTask.value
        #expect(
            Date().timeIntervalSince(wentToSleepAt) < longestSecondsThatShowsTheSleepEndedTheWait,
            "the 120 s wait should end when the Mac sleeps"
        )
        #expect(stepResult.ending == .stopNow(spokenReason: "the Mac went to sleep."))
        #expect(computerUseSession.screenUnavailabilityThatEndedTheRun == .wentToSleep)
        #expect(computerUseSession.hasEnded)
        // A wait asked for afterwards ends straight away too.
        await #expect(throws: ComputerUseScreenUnavailableError(unavailability: .wentToSleep)) {
            try await liveScreen.wait(seconds: 30)
        }
    }

    @Test func escStillEndsAWait() async {
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: FakeComputerUseWakeGuard())
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        let waitTask = Task { @MainActor in
            // Far longer than the full suite can stall the main actor, so only the cancel can end it.
            try await screenActionCoordinator.waitInComputerUseRun(seconds: 600)
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
        waitTask.cancel()
        await #expect(throws: CancellationError.self) { try await waitTask.value }
    }

    @Test func aWaitNeverStartsOnAScreenFoundLocked() async {
        let wakeGuard = FakeComputerUseWakeGuard()
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: wakeGuard)
        var sleepCount = 0
        screenActionCoordinator.sleepInComputerUseRunWait = { _ in sleepCount += 1 }
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        // No notification arrived: only the session check knows.
        wakeGuard.sessionUnavailability = .screenLocked
        await #expect(throws: ComputerUseScreenUnavailableError(unavailability: .screenLocked)) {
            try await screenActionCoordinator.waitInComputerUseRun(seconds: 30)
        }
        #expect(sleepCount == 0)
    }

    @Test func aWaitThatEndsOnALockedScreenIsTheUsersStep() async {
        let wakeGuard = FakeComputerUseWakeGuard()
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: wakeGuard)
        screenActionCoordinator.sleepInComputerUseRunWait = { _ in wakeGuard.sessionUnavailability = .switchedToAnotherUser }
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        await #expect(throws: ComputerUseScreenUnavailableError(unavailability: .switchedToAnotherUser)) {
            try await screenActionCoordinator.waitInComputerUseRun(seconds: 30)
        }
        #expect(screenActionCoordinator.screenUnavailability == .switchedToAnotherUser)
    }

    @Test func aLockedScreenIsNeverCapturedByARun() async {
        let wakeGuard = FakeComputerUseWakeGuard()
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: wakeGuard)
        var captureCount = 0
        let liveScreen = makeLiveScreen(screenActionCoordinator: screenActionCoordinator, capturer: countingCapturer { captureCount += 1 })
        // No notification arrived: only the session check knows.
        wakeGuard.sessionUnavailability = .screenLocked
        await #expect(throws: ComputerUseScreenUnavailableError(unavailability: .screenLocked)) { try await liveScreen.captureScreen() }
        await #expect(throws: ComputerUseScreenUnavailableError(unavailability: .screenLocked)) {
            try await liveScreen.captureScreenAfterSettling(previousCapture: firstCapture())
        }
        await #expect(throws: ComputerUseScreenUnavailableError(unavailability: .screenLocked)) {
            try await liveScreen.captureZoomedRegion(CGRect(x: 0, y: 0, width: 100, height: 100), of: firstCapture())
        }
        var captureWithComparisonFrame = firstCapture()
        captureWithComparisonFrame.comparisonImageData = Data([1])
        #expect(await liveScreen.targetRegionChanged(since: captureWithComparisonFrame, aroundScreenshotPixel: CGPoint(x: 100, y: 200)) == false)
        #expect(captureCount == 0)
    }

    @Test func aCaptureTakenWhileTheScreenLockedIsDropped() async {
        let wakeGuard = FakeComputerUseWakeGuard()
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: wakeGuard)
        var captureCount = 0
        var capturer = countingCapturer { captureCount += 1 }
        // The screen locks while the picture is being taken.
        capturer.captureDisplay = { _, _, _ in
            captureCount += 1
            wakeGuard.sessionUnavailability = .screenLocked
            return firstCapture()
        }
        let liveScreen = makeLiveScreen(screenActionCoordinator: screenActionCoordinator, capturer: capturer)
        await #expect(throws: ComputerUseScreenUnavailableError(unavailability: .screenLocked)) { try await liveScreen.captureScreen() }
        #expect(captureCount == 1)
    }

    @Test func aComparisonFrameTakenWhileTheScreenLockedIsDropped() async {
        let wakeGuard = FakeComputerUseWakeGuard()
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: wakeGuard)
        var captureTheModelSaw = firstCapture()
        captureTheModelSaw.comparisonImageData = FakeComputerUseScreen.jpegData(withBoxAt: nil)
        let clickTarget = CGPoint(x: 640, y: 400)
        // Something opened right where the click lands.
        let frameWithABoxOverTheTarget = FakeComputerUseScreen.jpegData(withBoxAt: CGPoint(x: 580, y: 340))
        var capturer = countingCapturer {}
        capturer.captureComparisonFrame = { _ in frameWithABoxOverTheTarget }
        let liveScreen = makeLiveScreen(screenActionCoordinator: screenActionCoordinator, capturer: capturer)
        #expect(await liveScreen.targetRegionChanged(since: captureTheModelSaw, aroundScreenshotPixel: clickTarget))
        // The same frame taken as the screen locked could be the lock screen:
        // it's dropped, and the coordinator refuses the step as the user's.
        capturer.captureComparisonFrame = { _ in
            wakeGuard.sessionUnavailability = .screenLocked
            return frameWithABoxOverTheTarget
        }
        let lockingLiveScreen = makeLiveScreen(screenActionCoordinator: screenActionCoordinator, capturer: capturer)
        #expect(await lockingLiveScreen.targetRegionChanged(since: captureTheModelSaw, aroundScreenshotPixel: clickTarget) == false)
    }

    /// The window in front as the controls reader would find it: one button.
    private func windowWithAnExportButton() -> AccessibilitySnapshot {
        AccessibilitySnapshot(
            applicationName: "Numbers",
            windowTitle: "Budget",
            elements: [
                AccessibilitySnapshotElement(
                    role: "AXButton",
                    title: "Export",
                    value: nil,
                    frameInCoreGraphicsGlobalCoordinates: CGRect(x: 100, y: 100, width: 80, height: 20),
                    isEnabled: true,
                    isSecureTextField: false
                ),
            ],
            wasTruncated: false
        )
    }

    @Test func theWindowsControlsAreNeverReadFromALockedScreen() async {
        let wakeGuard = FakeComputerUseWakeGuard()
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: wakeGuard)
        var controlsReadCount = 0
        var capturer = countingCapturer {}
        capturer.snapshotOfFrontmostWindow = {
            controlsReadCount += 1
            return windowWithAnExportButton()
        }
        let liveScreen = makeLiveScreen(screenActionCoordinator: screenActionCoordinator, capturer: capturer)
        // The run's first screenshot was taken before the run, so its
        // controls are read when the screen agent asks for them.
        #expect(await liveScreen.describeInterface(on: firstCapture())?.contains("Export") == true)
        #expect(controlsReadCount == 1)
        // No notification arrived: only the session check knows.
        wakeGuard.sessionUnavailability = .screenLocked
        #expect(await liveScreen.describeInterface(on: firstCapture()) == nil)
        #expect(controlsReadCount == 1)
    }

    @Test func controlsReadAsTheScreenLockedNeverReachTheModel() async {
        let wakeGuard = FakeComputerUseWakeGuard()
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: wakeGuard)
        var capturer = countingCapturer {}
        // The screen locks while the window is being read: what came back
        // could be the lock screen's.
        capturer.snapshotOfFrontmostWindow = {
            wakeGuard.sessionUnavailability = .screenLocked
            return windowWithAnExportButton()
        }
        let liveScreen = makeLiveScreen(screenActionCoordinator: screenActionCoordinator, capturer: capturer)
        #expect(await liveScreen.describeInterface(on: firstCapture()) == nil)
    }

    @Test func aLockMidRunEndsTheSubtaskAsTheUsersStep() async throws {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "export my budget",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        let wakeGuard = FakeComputerUseWakeGuard()
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: wakeGuard)
        let turnToken = screenActionCoordinator.beginTurn()
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: true) }
        let runApproval = ComputerUseRunApproval()

        // The first step is done by the pretend screen; the screen locks
        // while the model thinks; the second step goes to the coordinator.
        let screen = FakeComputerUseScreen()
        screen.performThrough = { [unowned screen] action, capture, stepDescription in
            guard !screen.performedActions.isEmpty else { return nil }
            wakeGuard.simulate(.screenLocked)
            return await screenActionCoordinator.performActionInComputerUseRun(
                action,
                screenCapture: capture,
                userUtterance: "export my budget",
                turnToken: turnToken,
                runApproval: runApproval,
                stepDescription: stepDescription
            )
        }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([
                LanguageModelToolCall(toolCallIdentifier: "a", toolName: "left_click", argumentsJSON: #"{"coordinate":[100,200]}"#, toolsetName: "computer"),
            ]),
            ScriptedLanguageModelProvider.toolCalls([
                LanguageModelToolCall(toolCallIdentifier: "b", toolName: "left_click", argumentsJSON: #"{"coordinate":[300,200]}"#, toolsetName: "computer"),
            ]),
            ScriptedLanguageModelProvider.toolCalls([
                ScriptedLanguageModelProvider.toolCall("report_back", ["status": "done", "update": "should never be asked for"]),
            ]),
        ])
        let runResult = try await ScreenAgentRunner.runSubtask(
            ScreenAgentSubtask(task: "export the budget"),
            languageModelProvider: provider,
            screen: screen,
            firstCapture: firstCapture(),
            limits: .forSubtask(maximumSteps: 15),
            requestBudget: ComputerUseRequestBudget(totalSteps: 15, deadline: nil),
            toolContext: toolContext,
            onStepPerformed: { _ in }
        )
        #expect(runResult.report.ending == .usersStep(reason: "the screen locked."))
        #expect(runResult.report.status == .couldNot)
        // No more hand-overs this turn: the Elf tells the user instead.
        #expect(runResult.report.closesScreenWorkForThisTurn)
        #expect(runResult.report.performedStepDescriptions.count == 1)
        #expect(screen.performedActions.count == 1)
        #expect(provider.receivedRequests.count == 2)
        #expect(runResult.screenUnavailabilityThatEndedTheRun == .screenLocked)
        // "continue" once it's unlocked picks up at the refused step.
        #expect(runResult.stepLeftWaitingForApproval != nil)
    }
}
