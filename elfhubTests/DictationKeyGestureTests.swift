//
//  DictationKeyGestureTests.swift
//  elfhubTests
//
//  How the Dictate key's presses start, finish or throw away a take: hold to
//  talk, tap to start and stop, shortcuts like fn + arrow, Esc, and the
//  10-minute cap.
//

import Testing
@testable import elfhub

@MainActor
struct DictationKeyGestureTests {

    @Test func holdToTalkStartsOnPressAndFinishesOnRelease() {
        var gesture = DictationKeyGesture()
        #expect(gesture.handle(.pressed, atTime: 10, keyBehavior: .holdToTalk) == .startTake)
        #expect(gesture.isTakeActive)
        #expect(gesture.handle(.released, atTime: 12, keyBehavior: .holdToTalk) == .finishTake)
        #expect(gesture.phase == .idle)
    }

    @Test func aSlipOfTheKeyIsThrownAway() {
        var gesture = DictationKeyGesture()
        _ = gesture.handle(.pressed, atTime: 10, keyBehavior: .holdToTalk)
        #expect(gesture.handle(.released, atTime: 10.1, keyBehavior: .holdToTalk) == .discardTake)
    }

    @Test func aTapStartsAHandsFreeTakeThatTheNextPressFinishes() {
        var gesture = DictationKeyGesture()
        #expect(gesture.handle(.pressed, atTime: 10, keyBehavior: .tapToStartAndStop) == .startTake)
        #expect(gesture.handle(.released, atTime: 10.1, keyBehavior: .tapToStartAndStop) == .none, "keeps recording")
        #expect(gesture.isHandsFree)
        #expect(gesture.handle(.otherKeyPressedWhileHeld, atTime: 20, keyBehavior: .tapToStartAndStop) == .none,
                "hands-free, other keys are the user's own")
        #expect(gesture.handle(.pressed, atTime: 30, keyBehavior: .tapToStartAndStop) == .finishTake)
        #expect(gesture.handle(.released, atTime: 30.1, keyBehavior: .tapToStartAndStop) == .none,
                "the release of the stopping press does nothing")
        #expect(gesture.phase == .idle)
    }

    @Test func inTapModeALongHoldStillWorksLikeHoldToTalk() {
        var gesture = DictationKeyGesture()
        _ = gesture.handle(.pressed, atTime: 10, keyBehavior: .tapToStartAndStop)
        #expect(gesture.handle(.released, atTime: 13, keyBehavior: .tapToStartAndStop) == .finishTake)
    }

    @Test func anotherKeyWhileHeldMeansAShortcutNotDictation() {
        var gesture = DictationKeyGesture()
        _ = gesture.handle(.pressed, atTime: 10, keyBehavior: .holdToTalk)
        #expect(gesture.handle(.otherKeyPressedWhileHeld, atTime: 10.05, keyBehavior: .holdToTalk) == .discardTake)
        #expect(gesture.handle(.released, atTime: 10.2, keyBehavior: .holdToTalk) == .none)
    }

    @Test func aMousePressOrScrollWhileHeldMeansAnotherGestureNotDictation() {
        var holdGesture = DictationKeyGesture()
        _ = holdGesture.handle(.pressed, atTime: 10, keyBehavior: .holdToTalk)
        #expect(holdGesture.handle(.mouseOrScrollWhileHeld, atTime: 10.4, keyBehavior: .holdToTalk) == .discardTake,
                "Option-drag in Finder is not a take")
        #expect(holdGesture.handle(.released, atTime: 11, keyBehavior: .holdToTalk) == .none)

        var tapGesture = DictationKeyGesture()
        _ = tapGesture.handle(.pressed, atTime: 10, keyBehavior: .tapToStartAndStop)
        #expect(tapGesture.handle(.mouseOrScrollWhileHeld, atTime: 10.1, keyBehavior: .tapToStartAndStop) == .discardTake,
                "a quick Option-click must not start a hands-free take")
        #expect(tapGesture.handle(.released, atTime: 10.2, keyBehavior: .tapToStartAndStop) == .none)
        #expect(!tapGesture.isTakeActive)
    }

    @Test func aMousePressInAHandsFreeTakeIsTheUsersOwn() {
        var gesture = DictationKeyGesture()
        _ = gesture.handle(.pressed, atTime: 10, keyBehavior: .tapToStartAndStop)
        _ = gesture.handle(.released, atTime: 10.1, keyBehavior: .tapToStartAndStop)
        #expect(gesture.handle(.mouseOrScrollWhileHeld, atTime: 15, keyBehavior: .tapToStartAndStop) == .none)
        #expect(gesture.isHandsFree)
    }

    @Test func escapeThrowsATakeAway() {
        var heldGesture = DictationKeyGesture()
        _ = heldGesture.handle(.pressed, atTime: 10, keyBehavior: .holdToTalk)
        #expect(heldGesture.handle(.escapePressed, atTime: 11, keyBehavior: .holdToTalk) == .discardTake)

        var handsFreeGesture = DictationKeyGesture()
        _ = handsFreeGesture.handle(.pressed, atTime: 10, keyBehavior: .tapToStartAndStop)
        _ = handsFreeGesture.handle(.released, atTime: 10.1, keyBehavior: .tapToStartAndStop)
        #expect(handsFreeGesture.handle(.escapePressed, atTime: 15, keyBehavior: .tapToStartAndStop) == .discardTake)
        #expect(!handsFreeGesture.isTakeActive)
    }

    @Test func aTakeIsFinishedAfterTenMinutes() {
        var gesture = DictationKeyGesture()
        _ = gesture.handle(.pressed, atTime: 0, keyBehavior: .tapToStartAndStop)
        _ = gesture.handle(.released, atTime: 0.1, keyBehavior: .tapToStartAndStop)
        #expect(gesture.handleTimePassing(currentTime: 300) == .none)
        #expect(gesture.handleTimePassing(currentTime: 600) == .finishTake)
        #expect(gesture.phase == .idle)

        var heldGesture = DictationKeyGesture()
        _ = heldGesture.handle(.pressed, atTime: 0, keyBehavior: .holdToTalk)
        #expect(heldGesture.handleTimePassing(currentTime: 601) == .finishTake)
        #expect(heldGesture.handle(.released, atTime: 700, keyBehavior: .holdToTalk) == .none,
                "letting go afterwards does nothing more")
    }

    @Test func aTakeEndedElsewhereWaitsForTheKeyToBeLetGo() {
        var gesture = DictationKeyGesture()
        _ = gesture.handle(.pressed, atTime: 0, keyBehavior: .holdToTalk)
        gesture.takeEndedElsewhere()
        #expect(!gesture.isTakeActive)
        #expect(gesture.handle(.released, atTime: 3, keyBehavior: .holdToTalk) == .none)
        #expect(gesture.handle(.pressed, atTime: 4, keyBehavior: .holdToTalk) == .startTake)
    }
}
