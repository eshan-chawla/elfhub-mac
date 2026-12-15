//
//  DictateKeyStartsOnlyWhenHeldAloneTests.swift
//  elfhubTests
//
//  The Dictate key starts nothing at key-down: the Elf keeps talking and no
//  warm-up, microphone or speech session starts until the key has been held
//  alone for the delay. The delay is released by hand, so there are no sleeps.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
private final class HandReleasedDelay {
    private var isReleased = false
    private var waitingContinuations: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isReleased { return }
        await withCheckedContinuation { waitingContinuations.append($0) }
    }

    func release() {
        isReleased = true
        waitingContinuations.forEach { $0.resume() }
        waitingContinuations.removeAll()
    }
}

@MainActor
private final class StartedWorkCounts {
    var prepareForTakeCount = 0
    var warmUpCleanupModelCount = 0
    var recordingAndTargetCaptureCount = 0
    var didStartAnything: Bool {
        prepareForTakeCount + warmUpCleanupModelCount + recordingAndTargetCaptureCount > 0
    }
}

@MainActor
struct DictateKeyStartsOnlyWhenHeldAloneTests {

    private func makeController(
        delay: HandReleasedDelay,
        counts: StartedWorkCounts
    ) -> FocusedFieldDictationController {
        let controller = FocusedFieldDictationController(
            buddyDictationManager: BuddyDictationManager(),
            companionEventBus: CompanionEventBus()
        )
        controller.waitUntilKeyHasBeenHeldAlone = { await delay.wait() }
        controller.prepareForTake = { counts.prepareForTakeCount += 1 }
        controller.warmUpCleanupModel = { counts.warmUpCleanupModelCount += 1 }
        controller.beginRecordingAndTargetCapture = { _ in counts.recordingAndTargetCaptureCount += 1 }
        return controller
    }

    @Test func aDictateKeyPressedWithAnotherKeyStartsNothing() async {
        let delay = HandReleasedDelay()
        let counts = StartedWorkCounts()
        let controller = makeController(delay: delay, counts: counts)
        let previousCleanupSetting = DictationSettings.isCleanupEnabled
        controller.setCleanupEnabled(true)
        defer { controller.setCleanupEnabled(previousCleanupSetting) }

        controller.handle(.pressed)
        #expect(!counts.didStartAnything, "key-down alone starts nothing")
        controller.handle(.otherKeyPressedWhileHeld)
        delay.release()
        await controller.takeStartGateTask?.value

        #expect(counts.prepareForTakeCount == 0, "the Elf's speech is not stopped")
        #expect(counts.warmUpCleanupModelCount == 0)
        #expect(counts.recordingAndTargetCaptureCount == 0)
        #expect(!controller.isTakeActive)
        controller.handle(.released)
        #expect(!counts.didStartAnything)
    }

    @Test func aDictateKeyHeldAloneStartsTheTakeAfterTheDelay() async {
        let delay = HandReleasedDelay()
        let counts = StartedWorkCounts()
        let controller = makeController(delay: delay, counts: counts)
        let previousCleanupSetting = DictationSettings.isCleanupEnabled
        controller.setCleanupEnabled(true)
        defer { controller.setCleanupEnabled(previousCleanupSetting) }

        controller.handle(.pressed)
        #expect(!counts.didStartAnything)
        #expect(!controller.isTakeActive)

        delay.release()
        await controller.takeStartGateTask?.value

        #expect(counts.prepareForTakeCount == 1)
        #expect(counts.warmUpCleanupModelCount == 1)
        #expect(counts.recordingAndTargetCaptureCount == 1)
        #expect(controller.isTakeActive)
        controller.cancelTake()
    }

    @Test func aQuickTapInTapModeStillStartsAHandsFreeTakeWithoutWaitingForTheDelay() async {
        let delay = HandReleasedDelay()
        let counts = StartedWorkCounts()
        let controller = makeController(delay: delay, counts: counts)
        let previousKeyBehavior = DictationSettings.keyBehavior
        controller.setKeyBehavior(.tapToStartAndStop)
        defer { controller.setKeyBehavior(previousKeyBehavior) }

        controller.handle(.pressed)
        #expect(!counts.didStartAnything)
        controller.handle(.released)

        #expect(counts.prepareForTakeCount == 1, "held alone until let go: the take begins")
        #expect(counts.recordingAndTargetCaptureCount == 1)
        #expect(controller.isTakeActive)
        controller.cancelTake()
    }
}
