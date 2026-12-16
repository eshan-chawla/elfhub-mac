//
//  UserInterruptionMonitorTapDrainTests.swift
//  elfhubTests
//
//  The acting tap sits in the path of every click elfhub posts. Removing it
//  the instant a step returns dropped the click's mouse-up still queued in
//  it, and apps (Chrome) were left thinking the button was held — every
//  later click and scroll went nowhere. These pin that the tap lets what's
//  queued through before it goes, and that back-to-back steps reuse it.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
private final class FakeInterruptionEventTap: InterruptionEventTap {
    private(set) var wasRemoved = false
    func reenable() {}
    func remove() { wasRemoved = true }
}

@MainActor
private final class FakeInterruptionEventTapMaker {
    private(set) var madeEventTaps: [(mode: UserInterruptionMonitor.MonitoringMode, eventTap: FakeInterruptionEventTap)] = []

    func make(mode: UserInterruptionMonitor.MonitoringMode, userInfo: UnsafeMutableRawPointer) -> InterruptionEventTap? {
        let eventTap = FakeInterruptionEventTap()
        madeEventTaps.append((mode, eventTap))
        return eventTap
    }
}

@MainActor
struct UserInterruptionMonitorTapDrainTests {

    private func makeMonitor(using fakeInterruptionEventTapMaker: FakeInterruptionEventTapMaker) -> UserInterruptionMonitor {
        UserInterruptionMonitor(
            makeEventTap: { mode, userInfo in fakeInterruptionEventTapMaker.make(mode: mode, userInfo: userInfo) },
            // Tests advance the clock at the poll boundary.
            waitForDrainPoll: { _ in throw CancellationError() }
        )
    }

    @Test func aStoppedTapIsNeverRemovedOnItsFirstPoll() {
        #expect(!UserInterruptionMonitor.stoppedEventTapMayBeRemoved(pollsSinceStop: 1, consecutiveQuietPolls: 1))
        #expect(UserInterruptionMonitor.stoppedEventTapMayBeRemoved(pollsSinceStop: 2, consecutiveQuietPolls: 2))
        #expect(!UserInterruptionMonitor.stoppedEventTapMayBeRemoved(pollsSinceStop: 9, consecutiveQuietPolls: 0))
        #expect(UserInterruptionMonitor.stoppedEventTapMayBeRemoved(
            pollsSinceStop: UserInterruptionMonitor.maximumPollsWhileDraining, consecutiveQuietPolls: 0
        ))
    }

    @Test func aStoppedActingTapStaysInPlaceUntilWhatIsQueuedHasPassed() {
        let fakeInterruptionEventTapMaker = FakeInterruptionEventTapMaker()
        let userInterruptionMonitor = makeMonitor(using: fakeInterruptionEventTapMaker)

        userInterruptionMonitor.start(mode: .stopActionsOnEscapeOrUserInput)
        userInterruptionMonitor.stop()

        let actingEventTap = fakeInterruptionEventTapMaker.madeEventTaps[0].eventTap
        #expect(!actingEventTap.wasRemoved)
        #expect(userInterruptionMonitor.activeMonitoringMode == nil)

        userInterruptionMonitor.pollStoppedEventTap()
        #expect(!actingEventTap.wasRemoved)
        userInterruptionMonitor.pollStoppedEventTap()
        #expect(actingEventTap.wasRemoved)
    }

    @Test func eventsStillPassingKeepTheTapUntilTheyStop() {
        let fakeInterruptionEventTapMaker = FakeInterruptionEventTapMaker()
        let userInterruptionMonitor = makeMonitor(using: fakeInterruptionEventTapMaker)
        userInterruptionMonitor.start(mode: .stopActionsOnEscapeOrUserInput)
        userInterruptionMonitor.stop()
        let actingEventTap = fakeInterruptionEventTapMaker.madeEventTaps[0].eventTap

        userInterruptionMonitor.pollStoppedEventTap()
        userInterruptionMonitor.noteEventPassedThroughEventTap()
        userInterruptionMonitor.pollStoppedEventTap()
        userInterruptionMonitor.pollStoppedEventTap()
        #expect(!actingEventTap.wasRemoved)

        userInterruptionMonitor.pollStoppedEventTap()
        #expect(actingEventTap.wasRemoved)
    }

    @Test func aTapThatKeepsSeeingEventsStaysHoweverLongItTakes() {
        let fakeInterruptionEventTapMaker = FakeInterruptionEventTapMaker()
        let userInterruptionMonitor = makeMonitor(using: fakeInterruptionEventTapMaker)
        userInterruptionMonitor.start(mode: .stopActionsOnEscapeOrUserInput)
        userInterruptionMonitor.stop()
        let actingEventTap = fakeInterruptionEventTapMaker.madeEventTaps[0].eventTap
        let mouseMove = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: .zero, mouseButton: .left)!

        for _ in 0..<20 {
            #expect(userInterruptionMonitor.handleEventTap(eventType: .mouseMoved, event: mouseMove) != nil)
            userInterruptionMonitor.pollStoppedEventTap()
        }
        #expect(!actingEventTap.wasRemoved)
        userInterruptionMonitor.pollStoppedEventTap()
        #expect(!actingEventTap.wasRemoved)
        userInterruptionMonitor.pollStoppedEventTap()
        #expect(actingEventTap.wasRemoved)
    }

    @Test func theNextStepReusesTheTapStillLettingTheLastOneThrough() {
        let fakeInterruptionEventTapMaker = FakeInterruptionEventTapMaker()
        let userInterruptionMonitor = makeMonitor(using: fakeInterruptionEventTapMaker)

        userInterruptionMonitor.start(mode: .stopActionsOnEscapeOrUserInput)
        userInterruptionMonitor.stop()
        userInterruptionMonitor.start(mode: .stopActionsOnEscapeOrUserInput)

        #expect(fakeInterruptionEventTapMaker.madeEventTaps.count == 1)
        #expect(!fakeInterruptionEventTapMaker.madeEventTaps[0].eventTap.wasRemoved)
        #expect(userInterruptionMonitor.activeMonitoringMode == .stopActionsOnEscapeOrUserInput)
    }

    @Test func aReusedTapIsNotRemovedByTheEarlierStopsDrain() {
        let fakeInterruptionEventTapMaker = FakeInterruptionEventTapMaker()
        let userInterruptionMonitor = makeMonitor(using: fakeInterruptionEventTapMaker)

        userInterruptionMonitor.start(mode: .stopActionsOnEscapeOrUserInput)
        userInterruptionMonitor.stop()
        userInterruptionMonitor.start(mode: .stopActionsOnEscapeOrUserInput)

        for _ in 0..<3 { userInterruptionMonitor.pollStoppedEventTap() }
        #expect(!fakeInterruptionEventTapMaker.madeEventTaps[0].eventTap.wasRemoved)
        #expect(userInterruptionMonitor.activeMonitoringMode == .stopActionsOnEscapeOrUserInput)
    }

    @Test func aDrainingTapPassesEverythingThrough() {
        let fakeInterruptionEventTapMaker = FakeInterruptionEventTapMaker()
        let userInterruptionMonitor = makeMonitor(using: fakeInterruptionEventTapMaker)
        var userTookControlCount = 0
        var escapePressedCount = 0
        userInterruptionMonitor.onUserTookControl = { userTookControlCount += 1 }
        userInterruptionMonitor.onEscapePressed = { escapePressedCount += 1 }

        userInterruptionMonitor.start(mode: .stopActionsOnEscapeOrUserInput)
        userInterruptionMonitor.stop()

        let usersClick = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left)!
        let escapeKeyDown = CGEvent(keyboardEventSource: nil, virtualKey: 0x35, keyDown: true)!
        #expect(userInterruptionMonitor.handleEventTap(eventType: .leftMouseDown, event: usersClick) != nil)
        #expect(userInterruptionMonitor.handleEventTap(eventType: .keyDown, event: escapeKeyDown) != nil)
        #expect(userTookControlCount == 0)
        #expect(escapePressedCount == 0)
    }

    @Test func switchingToADifferentModeReplacesTheTap() {
        let fakeInterruptionEventTapMaker = FakeInterruptionEventTapMaker()
        let userInterruptionMonitor = makeMonitor(using: fakeInterruptionEventTapMaker)

        userInterruptionMonitor.start(mode: .watchEscapeWithoutConsuming)
        userInterruptionMonitor.start(mode: .stopActionsOnEscapeOrUserInput)

        #expect(fakeInterruptionEventTapMaker.madeEventTaps.count == 2)
        #expect(fakeInterruptionEventTapMaker.madeEventTaps[0].eventTap.wasRemoved)
        #expect(fakeInterruptionEventTapMaker.madeEventTaps[1].mode == .stopActionsOnEscapeOrUserInput)
    }
}
