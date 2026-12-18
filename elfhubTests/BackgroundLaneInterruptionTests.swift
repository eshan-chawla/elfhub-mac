//
//  BackgroundLaneInterruptionTests.swift
//  elfhubTests
//
//  The user's own mouse and keyboard during the background lane: an
//  element step watches only Esc, so typing in another app never stops
//  it; input between element steps marks the user as working alongside;
//  a pointer or key step still stops on input, and Esc stops everything.
//  The tap is a fake: no real events are read or posted.
//

import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
private final class FakeBackgroundLaneEventTap: InterruptionEventTap {
    func reenable() {}
    func remove() {}
}

@MainActor
struct BackgroundLaneInterruptionTests {

    private func makeMonitor() -> UserInterruptionMonitor {
        UserInterruptionMonitor(
            makeEventTap: { _, _ in FakeBackgroundLaneEventTap() },
            waitForDrainPoll: { _ in throw CancellationError() }
        )
    }

    private func keyDown(_ keyCode: Int) -> CGEvent? {
        CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true)
    }

    @Test func typingElsewhereDuringAnElementStepDoesNotStopTheRun() throws {
        let monitor = makeMonitor()
        var tookControlCount = 0
        monitor.onUserTookControl = { tookControlCount += 1 }
        monitor.start(mode: ScreenActionCoordinator.interruptionMonitorMode(forElementStep: true))
        let typedKey = try #require(keyDown(kVK_ANSI_A))
        let passedEvent = monitor.handleEventTap(eventType: .keyDown, event: typedKey)
        #expect(tookControlCount == 0)
        // The key reaches the user's own app.
        #expect(passedEvent != nil)
        monitor.stop()
    }

    @Test func inputBetweenElementStepsMarksTheUserAsWorkingAlongside() {
        var inputState = ComputerUseRunInputState()
        inputState.noteStepFired(isElementStep: true)
        #expect(inputState.noteInputBeforeStep(isElementStep: true) == .carryOn)
        #expect(inputState.userIsWorkingAlongside)
        // The next pointer step doesn't count it as taking over either (the
        // mouse card asks first).
        #expect(inputState.noteInputBeforeStep(isElementStep: false) == .carryOn)
        // Input before an element step, from the run's start: alongside too.
        var freshState = ComputerUseRunInputState()
        #expect(freshState.noteInputBeforeStep(isElementStep: true) == .carryOn)
        #expect(freshState.userIsWorkingAlongside)
    }

    @Test func inputDuringAPointerStepStillStopsTheRun() throws {
        let monitor = makeMonitor()
        var tookControlCount = 0
        monitor.onUserTookControl = { tookControlCount += 1 }
        monitor.start(mode: ScreenActionCoordinator.interruptionMonitorMode(forElementStep: false))
        let typedKey = try #require(keyDown(kVK_ANSI_A))
        _ = monitor.handleEventTap(eventType: .keyDown, event: typedKey)
        #expect(tookControlCount == 1)
        monitor.stop()
        // Between pointer steps, nobody working alongside: input is a takeover.
        var inputState = ComputerUseRunInputState()
        inputState.noteStepFired(isElementStep: false)
        #expect(inputState.noteInputBeforeStep(isElementStep: false) == .userTookOver)
        // After "Go ahead", pointer steps are the run's again: input takes over.
        var handedOverState = ComputerUseRunInputState(userIsWorkingAlongside: true, userHandedOverTheMouse: true, lastStepWasElementStep: false)
        #expect(handedOverState.noteInputBeforeStep(isElementStep: false) == .userTookOver)
    }

    @Test func escStillStopsEverything() throws {
        for isElementStep in [true, false] {
            let monitor = makeMonitor()
            var escapeCount = 0
            monitor.onEscapePressed = { escapeCount += 1 }
            monitor.start(mode: ScreenActionCoordinator.interruptionMonitorMode(forElementStep: isElementStep))
            let escapeKey = try #require(keyDown(kVK_Escape))
            _ = monitor.handleEventTap(eventType: .keyDown, event: escapeKey)
            #expect(escapeCount == 1, "element step: \(isElementStep)")
            monitor.stop()
        }
    }
}
