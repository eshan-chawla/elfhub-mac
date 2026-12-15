//
//  DictateKeyStartsOnlyWhenHeldAloneTests.swift
//  elfhubTests
//
//  The Dictate key starts nothing at key-down: the Elf keeps talking and no
//  warm-up, microphone or speech session starts until the key has been held
//  alone for the delay. The delay is released by hand, so there are no sleeps.
//

import Combine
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
        counts: StartedWorkCounts,
        keyBehavior: DictationKeyBehavior = .holdToTalk,
        companionEventBus: CompanionEventBus? = nil
    ) -> FocusedFieldDictationController {
        let controller = FocusedFieldDictationController(
            buddyDictationManager: BuddyDictationManager(),
            companionEventBus: companionEventBus ?? CompanionEventBus(),
            initialKeyBehavior: keyBehavior,
            initialIsCleanupEnabled: true
        )
        controller.waitUntilKeyHasBeenHeldAlone = { await delay.wait() }
        controller.currentUptimeSeconds = { 100 }
        controller.prepareForTake = { counts.prepareForTakeCount += 1 }
        controller.warmUpCleanupModel = { counts.warmUpCleanupModelCount += 1 }
        controller.beginRecordingAndTargetCapture = { _ in counts.recordingAndTargetCaptureCount += 1 }
        return controller
    }

    @Test func aDictateKeyPressedWithAnotherKeyStartsNothing() async {
        let delay = HandReleasedDelay()
        let counts = StartedWorkCounts()
        let controller = makeController(delay: delay, counts: counts)

        controller.handle(.pressed)
        #expect(!counts.didStartAnything, "key-down alone starts nothing")
        let gateTask = controller.takeStartGateTask
        controller.handle(.otherKeyPressedWhileHeld)
        delay.release()
        await gateTask?.value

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
        let controller = makeController(delay: delay, counts: counts, keyBehavior: .tapToStartAndStop)

        controller.handle(.pressed)
        #expect(!counts.didStartAnything)
        controller.handle(.released)

        #expect(counts.prepareForTakeCount == 1, "held alone until let go: the take begins")
        #expect(counts.recordingAndTargetCaptureCount == 1)
        #expect(controller.isTakeActive)
        controller.cancelTake()
    }

    @Test func escapeDuringTheWaitStartsNothingAfterwards() async {
        let delay = HandReleasedDelay()
        let counts = StartedWorkCounts()
        let controller = makeController(delay: delay, counts: counts)

        controller.handle(.pressed)
        let gateTask = controller.takeStartGateTask
        controller.cancelTakeOnEscape()
        delay.release()
        await gateTask?.value

        #expect(!counts.didStartAnything)
        #expect(!controller.isTakeActive)
    }

    @Test func aPressWhileThePreviousTakeIsFinishingShowsNoListeningPillInHoldMode() async {
        let delay = HandReleasedDelay()
        let counts = StartedWorkCounts()
        let companionEventBus = CompanionEventBus()
        let controller = makeController(delay: delay, counts: counts, companionEventBus: companionEventBus)
        var listeningPillCount = 0
        let subscription = companionEventBus.events.sink { event in
            if case .dictationListening = event { listeningPillCount += 1 }
        }
        defer { subscription.cancel() }

        // A first take begins, then its key is let go too soon: it is thrown
        // away but stays active (as a take that is still finishing does).
        delay.release()
        controller.handle(.pressed)
        await controller.takeStartGateTask?.value
        controller.handle(.released)
        #expect(controller.isTakeActive)
        let listeningPillCountAfterFirstTake = listeningPillCount

        controller.handle(.pressed)
        await controller.takeStartGateTask?.value

        #expect(listeningPillCount == listeningPillCountAfterFirstTake, "a refused press shows no pill")
        #expect(counts.prepareForTakeCount == 1, "and starts nothing")
        controller.cancelTake()
    }

    @Test func aTapWhileThePreviousTakeIsFinishingShowsNoPillAndLeavesNoHandsFreeGesture() async {
        let delay = HandReleasedDelay()
        let counts = StartedWorkCounts()
        let companionEventBus = CompanionEventBus()
        let controller = makeController(
            delay: delay,
            counts: counts,
            keyBehavior: .tapToStartAndStop,
            companionEventBus: companionEventBus
        )
        var listeningPillCount = 0
        let subscription = companionEventBus.events.sink { event in
            if case .dictationListening = event { listeningPillCount += 1 }
        }
        defer { subscription.cancel() }

        // A hands-free take that a second press finishes; it stays active.
        controller.handle(.pressed)
        controller.handle(.released)
        controller.handle(.pressed)
        controller.handle(.released)
        #expect(controller.isTakeActive)
        let listeningPillCountAfterFirstTake = listeningPillCount

        delay.release()
        controller.handle(.pressed)
        let gateTask = controller.takeStartGateTask
        controller.handle(.released)
        #expect(!controller.keyGesture.isHandsFree, "a refused tap leaves no hands-free gesture")
        await gateTask?.value

        #expect(listeningPillCount == listeningPillCountAfterFirstTake)
        #expect(!controller.keyGesture.isHandsFree)
        #expect(counts.prepareForTakeCount == 1)
        controller.cancelTake()
    }

    @Test func aTapHeldPastTheDelayKeepsItsTakeHandsFreeAndTheNextPressFinishesIt() async {
        let delay = HandReleasedDelay()
        let counts = StartedWorkCounts()
        let companionEventBus = CompanionEventBus()
        let controller = makeController(
            delay: delay,
            counts: counts,
            keyBehavior: .tapToStartAndStop,
            companionEventBus: companionEventBus
        )
        var listeningPillStopHints: [String?] = []
        let subscription = companionEventBus.events.sink { event in
            if case let .dictationListening(handsFreeStopHint) = event { listeningPillStopHints.append(handsFreeStopHint) }
        }
        defer { subscription.cancel() }

        controller.handle(.pressed)
        delay.release()
        await controller.takeStartGateTask?.value
        #expect(controller.isTakeActive, "the delay began this press's take")

        controller.handle(.released)
        #expect(controller.isTakeActive)
        #expect(controller.keyGesture.isHandsFree, "the take is still this tap's, so it can be stopped")
        #expect(listeningPillStopHints.count == 2, "the delay's pill, then the pill after the release")
        #expect((listeningPillStopHints.first ?? "x") == nil, "the delay's own pill has no hint")
        #expect((listeningPillStopHints.dropFirst().first ?? nil) != nil, "the pill now says how to stop")
        #expect(counts.prepareForTakeCount == 1, "no second take was started")

        controller.handle(.pressed)
        #expect(controller.keyGesture.phase == .waitingForReleaseAfterHandsFreeTake, "the next press finishes the take")
        controller.cancelTake()
    }
}
