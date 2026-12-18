//
//  MouseHandOffTests.swift
//  elfhubTests
//
//  Asking for the mouse: while the user works alongside the run, a step
//  that needs the pointer or the keyboard waits on the card; "Not now" or
//  a minute without an answer pauses the run; "Go ahead" covers the steps
//  up to the next element step. No event is posted here: the tests stop at
//  the card, or check the decision.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

extension ScreenActionCoordinator {
    /// A coordinator for tests: a pretend wake guard, and action mode and
    /// the execution mode kept in a throwaway suite, never the user's own
    /// settings; no chime, no pointer put back.
    static func withThrowawayPreferences(wakeGuard: FakeComputerUseWakeGuard? = nil) -> ScreenActionCoordinator {
        let suiteName = "elfhub-tests-screen-action-preferences"
        let preferences = UserDefaults(suiteName: suiteName) ?? UserDefaults()
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: wakeGuard ?? FakeComputerUseWakeGuard(), preferences: preferences)
        screenActionCoordinator.playNeedsConfirmationChime = {}
        screenActionCoordinator.restorePointerIfUntouched = { _ in }
        return screenActionCoordinator
    }
}

@MainActor
struct MouseHandOffTests {

    private let capture = CompanionScreenCapture(
        imageData: Data(),
        label: "user's screen",
        isCursorScreen: true,
        displayWidthInPoints: 1440,
        displayHeightInPoints: 900,
        displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        screenshotWidthInPixels: 1280,
        screenshotHeightInPixels: 800,
        displayID: CGMainDisplayID()
    )

    /// A coordinator in a run, with the user working alongside; the card's
    /// minute is `minuteWait`.
    private func makeCoordinatorWithUserAlongside(minuteWait: @escaping @MainActor (TimeInterval) async throws -> Void) -> (ScreenActionCoordinator, ScreenActionTurnToken, UUID) {
        let screenActionCoordinator = ScreenActionCoordinator.withThrowawayPreferences()
        screenActionCoordinator.setActionModeEnabled(true)
        screenActionCoordinator.hasAccessibilityPermission = { true }
        screenActionCoordinator.mouseHandOffWait = minuteWait
        let turnToken = screenActionCoordinator.beginTurn()
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        screenActionCoordinator.computerUseRunInputState = ComputerUseRunInputState(userIsWorkingAlongside: true, userHandedOverTheMouse: false, lastStepWasElementStep: true)
        return (screenActionCoordinator, turnToken, runIdentifier)
    }

    @Test func aKeyStepWhileTheUserWorksAlongsideAsksForTheMouseFirst() async {
        #expect(MouseHandOffDecision.needsToAsk(step: .key(comboString: "cmd+s"), inputState: ComputerUseRunInputState(userIsWorkingAlongside: true)))
        #expect(MouseHandOffDecision.needsToAsk(step: .type(text: "hi"), inputState: ComputerUseRunInputState(userIsWorkingAlongside: true)))
        #expect(MouseHandOffDecision.needsToAsk(step: .chooseMenuItem(path: ["File", "Save"]), inputState: ComputerUseRunInputState(userIsWorkingAlongside: true)))
        #expect(!MouseHandOffDecision.needsToAsk(step: .pressElement(identifier: "c1", title: "Save"), inputState: ComputerUseRunInputState(userIsWorkingAlongside: true)))

        let (screenActionCoordinator, turnToken, runIdentifier) = makeCoordinatorWithUserAlongside(minuteWait: { _ in
            try await Task.sleep(for: .seconds(30))
        })
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier) }
        let stepTask = Task { @MainActor in
            await screenActionCoordinator.performActionInComputerUseRun(
                .key(comboString: "cmd+s"),
                screenCapture: capture,
                userUtterance: "save it",
                turnToken: turnToken,
                runApproval: ComputerUseRunApproval(),
                stepDescription: "press cmd+s"
            )
        }
        for _ in 0..<200 where screenActionCoordinator.pendingMouseHandOff == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        // The card is up and nothing has fired: the step waits on it.
        #expect(screenActionCoordinator.pendingMouseHandOff?.stepDescription == "press cmd+s")
        #expect(!screenActionCoordinator.isRunningActions)
        screenActionCoordinator.answerMouseHandOff(goAhead: false)
        _ = await stepTask.value
    }

    /// A step the run's app level refuses before the mouse card is logged
    /// in the action log, like every other refusal.
    @Test func theLevelRefusalBeforeTheMouseCardIsLogged() async {
        let (screenActionCoordinator, turnToken, runIdentifier) = makeCoordinatorWithUserAlongside(minuteWait: { _ in
            try await Task.sleep(for: .seconds(30))
        })
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier) }
        var loggedEntries: [ComputerUseAuditEntry] = []
        screenActionCoordinator.recordComputerUseAuditEntry = { loggedEntries.append($0) }
        screenActionCoordinator.appAccessLevelOfApplication = { $0 == "com.apple.Notes" ? .lookOnly : .full }
        screenActionCoordinator.applicationDisplayName = { _ in "Notes" }
        let performance = await screenActionCoordinator.performActionInComputerUseRun(
            .key(comboString: "cmd+s"),
            screenCapture: capture,
            userUtterance: "save it",
            turnToken: turnToken,
            runApproval: ComputerUseRunApproval(),
            stepDescription: "press cmd+s",
            runApplication: ComputerUseRunApplication(processIdentifier: 502, bundleIdentifier: "com.apple.Notes", name: "Notes")
        )
        guard case .notPerformed = performance.outcome else {
            Issue.record("expected a level refusal, got \(performance.outcome)")
            return
        }
        #expect(screenActionCoordinator.pendingMouseHandOff == nil)
        #expect(loggedEntries.count == 1)
        #expect(loggedEntries.first?.outcome == .notPerformed)
    }

    @Test func aUserWhoIsntTouchingAnythingIsNotAsked() {
        let idleState = ComputerUseRunInputState()
        #expect(!MouseHandOffDecision.needsToAsk(step: .key(comboString: "cmd+s"), inputState: idleState))
        #expect(!MouseHandOffDecision.needsToAsk(step: .click(screenshotPixel: CGPoint(x: 5, y: 5), label: nil, screenNumber: nil), inputState: idleState))
    }

    @Test func actionModeIsNeverSavedToTheUsersSettings() {
        let userSettingBefore = UserDefaults.standard.object(forKey: "isScreenActionModeEnabled") as? Bool
        let screenActionCoordinator = ScreenActionCoordinator.withThrowawayPreferences()
        screenActionCoordinator.setActionModeEnabled(userSettingBefore != true)
        #expect(UserDefaults.standard.object(forKey: "isScreenActionModeEnabled") as? Bool == userSettingBefore)
    }

    @Test func notNowPausesTheRun() async {
        let (screenActionCoordinator, turnToken, runIdentifier) = makeCoordinatorWithUserAlongside(minuteWait: { _ in
            try await Task.sleep(for: .seconds(30))
        })
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier) }
        let stepTask = Task { @MainActor in
            await screenActionCoordinator.performActionInComputerUseRun(
                .click(screenshotPixel: CGPoint(x: 10, y: 10), label: "Save", screenNumber: nil),
                screenCapture: capture,
                userUtterance: "save it",
                turnToken: turnToken,
                runApproval: ComputerUseRunApproval(),
                stepDescription: "click Save"
            )
        }
        for _ in 0..<200 where screenActionCoordinator.pendingMouseHandOff == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        screenActionCoordinator.answerMouseHandOff(goAhead: false)
        let performance = await stepTask.value
        #expect(performance.outcome == .waitingForTheMouse)
        #expect(screenActionCoordinator.pendingMouseHandOff == nil)
        // The session pauses for "continue", with that reason.
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.waitingForTheMouse]
        let session = ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .standard
        )
        _ = await session.runStep([LanguageModelToolCall(toolCallIdentifier: "m", toolName: GuidanceToolDefinitions.chooseMenuItemToolName, argumentsJSON: #"{"path":"File > Save"}"#)])
        #expect(session.pauseReason == .waitingForTheMouse)
        #expect(session.hasEnded)
        // "continue" can name the step that waited for the mouse.
        #expect(session.stepLeftWaitingForApproval?.contains("Save") == true)
    }

    /// The screen locking while the card is up closes it, and the run
    /// pauses as waiting for the mouse.
    @Test func theCardClosesWhenTheScreenLocks() async {
        let wakeGuard = FakeComputerUseWakeGuard()
        let screenActionCoordinator = ScreenActionCoordinator.withThrowawayPreferences(wakeGuard: wakeGuard)
        screenActionCoordinator.setActionModeEnabled(true)
        screenActionCoordinator.hasAccessibilityPermission = { true }
        screenActionCoordinator.mouseHandOffWait = { _ in try await Task.sleep(for: .seconds(30)) }
        let turnToken = screenActionCoordinator.beginTurn()
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        screenActionCoordinator.computerUseRunInputState = ComputerUseRunInputState(userIsWorkingAlongside: true, userHandedOverTheMouse: false, lastStepWasElementStep: true)
        let stepTask = Task { @MainActor in
            await screenActionCoordinator.performActionInComputerUseRun(
                .key(comboString: "cmd+s"),
                screenCapture: capture,
                userUtterance: "save it",
                turnToken: turnToken,
                runApproval: ComputerUseRunApproval(),
                stepDescription: "press cmd+s"
            )
        }
        for _ in 0..<200 where screenActionCoordinator.pendingMouseHandOff == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(screenActionCoordinator.pendingMouseHandOff != nil)
        wakeGuard.simulate(.screenLocked)
        #expect(screenActionCoordinator.pendingMouseHandOff == nil)
        let performance = await stepTask.value
        #expect(performance.outcome == .waitingForTheMouse)
    }

    /// The input state changes only for a step that really fired: a press
    /// the app didn't take leaves the mouse handed over.
    @Test func onlyAStepThatFiredEndsTheHandOver() async {
        let (screenActionCoordinator, turnToken, runIdentifier) = makeCoordinatorWithUserAlongside(minuteWait: { _ in
            try await Task.sleep(for: .seconds(30))
        })
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        screenActionCoordinator.computerUseRunInputState = ComputerUseRunInputState(userIsWorkingAlongside: true, userHandedOverTheMouse: true, lastStepWasElementStep: false)
        let notes = ComputerUseRunApplication(processIdentifier: 502, bundleIdentifier: "com.apple.Notes", name: "Notes")
        let handle = FakeActionableElement(facts: FakeActionableElement.facts(role: "AXButton", title: "Bold", bundleIdentifier: "com.apple.Notes"))
        handle.pressSucceeds = false
        let boldButton = AccessibilityRegisteredElement(
            element: AccessibilitySnapshotElement(
                role: "AXButton",
                title: "Bold",
                value: nil,
                frameInCoreGraphicsGlobalCoordinates: CGRect(x: 100, y: 100, width: 60, height: 20),
                isEnabled: true,
                isSecureTextField: false
            ),
            application: notes,
            isInWebContent: false,
            handle: handle
        )
        let runApproval = ComputerUseRunApproval()
        runApproval.recordApproval(.userClickedConfirm, applicationBundleIdentifier: "com.apple.Notes")
        let performance = await screenActionCoordinator.performActionInComputerUseRun(
            .pressElement(identifier: "c2", title: "Bold"),
            screenCapture: capture,
            userUtterance: "make the title bold",
            turnToken: turnToken,
            runApproval: runApproval,
            stepDescription: "press “Bold”",
            registeredElement: boldButton
        )
        #expect(handle.pressCount == 1)
        guard case .notPerformed = performance.outcome else {
            Issue.record("a press the app didn't take should be not performed, not \(performance.outcome)")
            return
        }
        #expect(screenActionCoordinator.computerUseRunInputState.userHandedOverTheMouse)
        #expect(!screenActionCoordinator.computerUseRunInputState.lastStepWasElementStep)
    }

    @Test func anUnansweredCardPausesAfterSixtySeconds() async {
        var waitedSeconds: [TimeInterval] = []
        let (screenActionCoordinator, turnToken, runIdentifier) = makeCoordinatorWithUserAlongside(minuteWait: { seconds in
            waitedSeconds.append(seconds)
        })
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier) }
        let performance = await screenActionCoordinator.performActionInComputerUseRun(
            .type(text: "hello"),
            screenCapture: capture,
            userUtterance: "write hello",
            turnToken: turnToken,
            runApproval: ComputerUseRunApproval(),
            stepDescription: "type 5 characters"
        )
        #expect(waitedSeconds == [60])
        #expect(performance.outcome == .waitingForTheMouse)
        #expect(screenActionCoordinator.pendingMouseHandOff == nil)
    }

    /// After "Go ahead" the step goes to the run's app: it is brought to the
    /// front first, and a step whose app can't be brought there is refused
    /// with nothing posted.
    @Test func goAheadBringsTheRunsAppToTheFrontFirst() async {
        let notes = ComputerUseRunApplication(processIdentifier: 502, bundleIdentifier: "com.apple.Notes", name: "Notes")
        let pages = ComputerUseRunApplication(processIdentifier: 503, bundleIdentifier: "com.apple.iWork.Pages", name: "Pages")
        let (screenActionCoordinator, turnToken, runIdentifier) = makeCoordinatorWithUserAlongside(minuteWait: { _ in
            try await Task.sleep(for: .seconds(30))
        })
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier) }
        var applicationsBroughtToFront: [ComputerUseRunApplication] = []
        screenActionCoordinator.frontmostRunApplication = { pages }
        screenActionCoordinator.bringApplicationToFront = { application in
            applicationsBroughtToFront.append(application)
            return false
        }
        let stepTask = Task { @MainActor in
            await screenActionCoordinator.performActionInComputerUseRun(
                .key(comboString: "cmd+b"),
                screenCapture: capture,
                userUtterance: "make the title bold",
                turnToken: turnToken,
                runApproval: ComputerUseRunApproval(),
                stepDescription: "press cmd+b",
                runApplication: notes
            )
        }
        for _ in 0..<200 where screenActionCoordinator.pendingMouseHandOff == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        screenActionCoordinator.answerMouseHandOff(goAhead: true)
        let performance = await stepTask.value
        #expect(applicationsBroughtToFront == [notes])
        guard case let .notPerformed(reason) = performance.outcome else {
            Issue.record("a step whose app can't come to the front should be refused, not \(performance.outcome)")
            return
        }
        #expect(reason.contains("open the app first"))
        #expect(!screenActionCoordinator.isRunningActions)
    }

    /// The card's wait is the user's time, not the run's: it is reported
    /// like the approval card's, so the time limit leaves it out.
    @Test func theMouseCardsWaitIsLeftOutOfTheRunsTime() async {
        let (screenActionCoordinator, turnToken, runIdentifier) = makeCoordinatorWithUserAlongside(minuteWait: { _ in
            try await Task.sleep(for: .milliseconds(300))
        })
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier) }
        let performance = await screenActionCoordinator.performActionInComputerUseRun(
            .key(comboString: "cmd+s"),
            screenCapture: capture,
            userUtterance: "save it",
            turnToken: turnToken,
            runApproval: ComputerUseRunApproval(),
            stepDescription: "press cmd+s"
        )
        #expect(performance.outcome == .waitingForTheMouse)
        #expect(performance.approvalWaitSeconds >= 0.25)
    }

    @Test func goAheadCoversTheWholePointerStretch() async {
        let screenActionCoordinator = ScreenActionCoordinator.withThrowawayPreferences()
        screenActionCoordinator.mouseHandOffWait = { _ in try await Task.sleep(for: .seconds(30)) }
        let answerTask = Task { @MainActor in
            await screenActionCoordinator.requestMouseHandOff(stepDescription: "click Save")
        }
        for _ in 0..<200 where screenActionCoordinator.pendingMouseHandOff == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        screenActionCoordinator.answerMouseHandOff(goAhead: true)
        #expect(await answerTask.value == .goAhead)

        // After "Go ahead": pointer and key steps don't ask again…
        var inputState = ComputerUseRunInputState(userIsWorkingAlongside: true, userHandedOverTheMouse: true, lastStepWasElementStep: false)
        #expect(!MouseHandOffDecision.needsToAsk(step: .click(screenshotPixel: CGPoint(x: 5, y: 5), label: nil, screenNumber: nil), inputState: inputState))
        inputState.noteStepFired(isElementStep: false)
        #expect(!MouseHandOffDecision.needsToAsk(step: .key(comboString: "return"), inputState: inputState))
        // …until the next element step gives them back.
        inputState.noteStepFired(isElementStep: true)
        #expect(!inputState.userHandedOverTheMouse)
        #expect(MouseHandOffDecision.needsToAsk(step: .key(comboString: "return"), inputState: inputState))
    }
}
