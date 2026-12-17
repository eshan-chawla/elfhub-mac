//
//  DictationKeyGesture.swift
//  elfhub
//
//  Turns the Dictate key's presses into what a take does: start, finish (type
//  what was said) or discard. Pure — it's given the time of each event — so
//  every rule is tested without a keyboard:
//   - Hold to talk: press starts, letting go finishes. A press shorter than
//     0.3 s is a slip and is thrown away.
//   - Tap to start, tap to stop: a quick tap starts a hands-free take that
//     the next press finishes; a longer hold works like hold to talk.
//   - Another key pressed while the Dictate key is held (fn + arrow, fn + E)
//     means the user wanted a shortcut, not dictation: the take is thrown
//     away, as does a mouse press or scroll (Option-drag). Esc throws a take
//     away too.
//   - A take is finished after 10 minutes at most.
//

import Foundation

struct DictationKeyGesture: Equatable {
    enum KeyEvent: Equatable {
        case pressed
        case released
        /// Another key went down while the Dictate key was held.
        case otherKeyPressedWhileHeld
        /// A mouse button went down or the wheel scrolled while the Dictate
        /// key was held (Option-drag in Finder): the key was part of that.
        case mouseOrScrollWhileHeld
        case escapePressed
    }

    enum TakeAction: Equatable {
        case none
        case startTake
        /// Stop recording and type what was said.
        case finishTake
        /// Stop recording and type nothing.
        case discardTake
    }

    enum Phase: Equatable {
        case idle
        /// The key is down; the take began at `takeStartTime`.
        case keyHeld(keyDownTime: TimeInterval, takeStartTime: TimeInterval)
        /// Tap mode, after a quick tap: recording until the next press.
        case handsFree(takeStartTime: TimeInterval)
        /// The press that ended a hands-free take: its release does nothing.
        case waitingForReleaseAfterHandsFreeTake
    }

    /// Shorter presses are a slip (hold to talk) or a tap (tap mode).
    static let shortestHoldSeconds: TimeInterval = 0.3
    /// Under the 600 s recording cap (`TakeRecording`), so the take's own
    /// end comes before its recording is let go.
    static let longestTakeSeconds: TimeInterval = 595

    private(set) var phase: Phase = .idle

    var isTakeActive: Bool {
        switch phase {
        case .keyHeld, .handsFree: return true
        case .idle, .waitingForReleaseAfterHandsFreeTake: return false
        }
    }

    var isHandsFree: Bool {
        if case .handsFree = phase { return true }
        return false
    }

    mutating func handle(
        _ keyEvent: KeyEvent,
        atTime eventTime: TimeInterval,
        keyBehavior: DictationKeyBehavior
    ) -> TakeAction {
        switch (phase, keyEvent) {
        case (.idle, .pressed):
            phase = .keyHeld(keyDownTime: eventTime, takeStartTime: eventTime)
            return .startTake

        case let (.keyHeld(keyDownTime, takeStartTime), .released):
            let heldSeconds = eventTime - keyDownTime
            if heldSeconds >= Self.shortestHoldSeconds {
                phase = .idle
                return .finishTake
            }
            switch keyBehavior {
            case .holdToTalk:
                phase = .idle
                return .discardTake
            case .tapToStartAndStop:
                phase = .handsFree(takeStartTime: takeStartTime)
                return .none
            }

        case (.keyHeld, .otherKeyPressedWhileHeld), (.keyHeld, .mouseOrScrollWhileHeld), (.keyHeld, .escapePressed), (.handsFree, .escapePressed):
            phase = .idle
            return .discardTake

        case (.handsFree, .pressed):
            phase = .waitingForReleaseAfterHandsFreeTake
            return .finishTake

        case (.waitingForReleaseAfterHandsFreeTake, .released):
            phase = .idle
            return .none

        default:
            return .none
        }
    }

    /// Checked now and then while a take runs: finishes it at the cap.
    mutating func handleTimePassing(currentTime: TimeInterval) -> TakeAction {
        let takeStartTime: TimeInterval
        switch phase {
        case let .keyHeld(_, startTime): takeStartTime = startTime
        case let .handsFree(startTime): takeStartTime = startTime
        case .idle, .waitingForReleaseAfterHandsFreeTake: return .none
        }
        guard currentTime - takeStartTime >= Self.longestTakeSeconds else { return .none }
        // A key still held finishes on its release, which then does nothing.
        if case .keyHeld = phase {
            phase = .waitingForReleaseAfterHandsFreeTake
        } else {
            phase = .idle
        }
        return .finishTake
    }

    /// The take ended for another reason (refused, failed, cancelled from
    /// elsewhere). A key still held then does nothing until it's let go.
    mutating func takeEndedElsewhere() {
        switch phase {
        case .keyHeld:
            phase = .waitingForReleaseAfterHandsFreeTake
        case .handsFree:
            phase = .idle
        case .idle, .waitingForReleaseAfterHandsFreeTake:
            break
        }
    }
}
