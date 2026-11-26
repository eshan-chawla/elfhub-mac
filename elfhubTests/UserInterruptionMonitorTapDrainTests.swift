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

    private static let quietSeconds = 0.05
    private static let maximumDrainSeconds = 0.5

    private func makeMonitor(using fakeInterruptionEventTapMaker: FakeInterruptionEventTapMaker) -> UserInterruptionMonitor {
        UserInterruptionMonitor(
            makeEventTap: { mode, userInfo in fakeInterruptionEventTapMaker.make(mode: mode, userInfo: userInfo) },
            drainQuietSeconds: Self.quietSeconds,
            maximumDrainSeconds: Self.maximumDrainSeconds
        )
    }

    private func waitUntil(_ condition: () -> Bool, timeoutSeconds: Double = 10) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @Test func aStoppedActingTapStaysInPlaceUntilWhatIsQueuedHasPassed() async {
        let fakeInterruptionEventTapMaker = FakeInterruptionEventTapMaker()
        let userInterruptionMonitor = makeMonitor(using: fakeInterruptionEventTapMaker)

        userInterruptionMonitor.start(mode: .stopActionsOnEscapeOrUserInput)
        userInterruptionMonitor.stop()

        let actingEventTap = fakeInterruptionEventTapMaker.madeEventTaps[0].eventTap
        #expect(!actingEventTap.wasRemoved)
        #expect(userInterruptionMonitor.activeMonitoringMode == nil)

        await waitUntil { actingEventTap.wasRemoved }
        #expect(actingEventTap.wasRemoved)
    }

    @Test func eventsStillPassingKeepTheTapUntilTheyStop() async {
        let fakeInterruptionEventTapMaker = FakeInterruptionEventTapMaker()
        let userInterruptionMonitor = makeMonitor(using: fakeInterruptionEventTapMaker)

        userInterruptionMonitor.start(mode: .stopActionsOnEscapeOrUserInput)
        userInterruptionMonitor.stop()
        let actingEventTap = fakeInterruptionEventTapMaker.madeEventTaps[0].eventTap

        // Events keep arriving for longer than the quiet period.
        let eventsKeepArrivingUntil = Date().addingTimeInterval(Self.quietSeconds * 3)
        while Date() < eventsKeepArrivingUntil {
            userInterruptionMonitor.noteEventPassedThroughEventTap()
            #expect(!actingEventTap.wasRemoved)
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        await waitUntil { actingEventTap.wasRemoved }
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

    @Test func aReusedTapIsNotRemovedByTheEarlierStopsDrain() async {
        let fakeInterruptionEventTapMaker = FakeInterruptionEventTapMaker()
        let userInterruptionMonitor = makeMonitor(using: fakeInterruptionEventTapMaker)

        userInterruptionMonitor.start(mode: .stopActionsOnEscapeOrUserInput)
        userInterruptionMonitor.stop()
        userInterruptionMonitor.start(mode: .stopActionsOnEscapeOrUserInput)

        try? await Task.sleep(nanoseconds: UInt64(Self.maximumDrainSeconds * 2 * 1_000_000_000))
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
