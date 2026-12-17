//
//  DictationTypingLedgerTests.swift
//  elfhubTests
//
//  Type as I speak: only words a speech service has committed are typed,
//  only what's new since the last addition, and only while the same app
//  and field are in front with the caret right after what was typed.
//  Anything else stops typing for the take. Typed keys wait while a
//  modifier key is held; Accessibility inserts don't need to. At key-up the
//  rest goes in, or — with cleanup — the typed words are replaced in one
//  step, but only while they're untouched.
//

import Foundation
import Testing
@testable import elfhub

struct DictationTypingLedgerTests {

    private func circumstances(
        caretLocation: Int? = 9,
        selectionLength: Int = 0,
        isTargetApplicationStillFrontmost: Bool = true,
        isSameFocusedElement: Bool = true,
        isSecureEventInputEnabled: Bool = false,
        isFocusedElementSecure: Bool = false,
        isScreenLockedOrAway: Bool = false,
        isTargetApplicationPrivacyBlocked: Bool = false,
        takesAccessibilityInsert: Bool = true,
        takesText: Bool = true,
        areModifierKeysHeld: Bool = false,
        textBeforeCaret: String? = "Dear Sam,"
    ) -> LiveTypingCircumstances {
        LiveTypingCircumstances(
            isTargetApplicationStillFrontmost: isTargetApplicationStillFrontmost,
            isSameFocusedElement: isSameFocusedElement,
            caretLocation: caretLocation,
            selectionLength: selectionLength,
            isSecureEventInputEnabled: isSecureEventInputEnabled,
            isFocusedElementSecure: isFocusedElementSecure,
            isScreenLockedOrAway: isScreenLockedOrAway,
            isTargetApplicationPrivacyBlocked: isTargetApplicationPrivacyBlocked,
            takesAccessibilityInsert: takesAccessibilityInsert,
            takesText: takesText,
            areModifierKeysHeld: areModifierKeysHeld,
            textBeforeCaret: textBeforeCaret
        )
    }

    /// A ledger that has typed " Hello there" after "Dear Sam," (caret 9).
    private func ledgerAfterTypingHelloThere() -> DictationTypingLedger {
        var ledger = DictationTypingLedger()
        ledger.recordAppend(" Hello there", committedTextNowTyped: "Hello there", caretLocationBeforeAppend: 9)
        return ledger
    }

    @Test func onlyTheNewlyCommittedWordsAreTyped() {
        var ledger = DictationTypingLedger()
        #expect(ledger.nextStep(forCommittedText: "Hello there", circumstances: circumstances(), lastTextInsertedIntoSameField: nil)
                == .append(text: " Hello there", method: .accessibilityInsert),
                "the first words get a space after \"Dear Sam,\"")
        ledger.recordAppend(" Hello there", committedTextNowTyped: "Hello there", caretLocationBeforeAppend: 9)
        #expect(ledger.expectedCaretLocation == 21)

        #expect(ledger.nextStep(
            forCommittedText: "Hello there how are you",
            circumstances: circumstances(caretLocation: 21, textBeforeCaret: "Sam, Hello there"),
            lastTextInsertedIntoSameField: nil
        ) == .append(text: " how are you", method: .accessibilityInsert))
        #expect(ledger.nextStep(
            forCommittedText: "Hello there",
            circumstances: circumstances(caretLocation: 21),
            lastTextInsertedIntoSameField: nil
        ) == .nothingNew)
    }

    @Test func aCommitThatStartsWithPunctuationGetsNoSpace() {
        let ledger = ledgerAfterTypingHelloThere()
        #expect(ledger.nextStep(
            forCommittedText: "Hello there, Sam",
            circumstances: circumstances(caretLocation: 21),
            lastTextInsertedIntoSameField: nil
        ) == .append(text: ", Sam", method: .accessibilityInsert))
    }

    @Test func segmentsJoinedWithoutASpaceStillGetOne() {
        let ledger = ledgerAfterTypingHelloThere()
        #expect(ledger.nextStep(
            forCommittedText: "Hello thereand then",
            circumstances: circumstances(caretLocation: 21),
            lastTextInsertedIntoSameField: nil
        ) == .append(text: " and then", method: .accessibilityInsert))
    }

    @Test func aRevisedEarlierCommitIsLeftAloneAndStopsTyping() {
        let ledger = ledgerAfterTypingHelloThere()
        #expect(ledger.nextStep(
            forCommittedText: "Hello, there. How",
            circumstances: circumstances(caretLocation: 21),
            lastTextInsertedIntoSameField: nil
        ) == .stop(.revisedEarlierWords))
    }

    @Test func typingStopsWhenTheCaretOrFieldMoves() {
        let ledger = ledgerAfterTypingHelloThere()
        #expect(ledger.nextStep(forCommittedText: "Hello there you", circumstances: circumstances(caretLocation: 5), lastTextInsertedIntoSameField: nil)
                == .stop(.fieldChanged), "the user clicked elsewhere in the field")
        #expect(ledger.nextStep(forCommittedText: "Hello there you", circumstances: circumstances(caretLocation: 21, selectionLength: 3), lastTextInsertedIntoSameField: nil)
                == .stop(.fieldChanged), "the user selected something")
        #expect(ledger.nextStep(forCommittedText: "Hello there you", circumstances: circumstances(caretLocation: 21, isSameFocusedElement: false), lastTextInsertedIntoSameField: nil)
                == .stop(.fieldChanged))
        #expect(ledger.nextStep(forCommittedText: "Hello there you", circumstances: circumstances(caretLocation: 21, isTargetApplicationStillFrontmost: false), lastTextInsertedIntoSameField: nil)
                == .stop(.movedAway))
        #expect(ledger.nextStep(forCommittedText: "Hello there you", circumstances: circumstances(caretLocation: nil), lastTextInsertedIntoSameField: nil)
                == .stop(.caretUnknown))
    }

    @Test func theHardLinesStopTyping() {
        let ledger = DictationTypingLedger()
        #expect(ledger.nextStep(forCommittedText: "hi", circumstances: circumstances(isSecureEventInputEnabled: true), lastTextInsertedIntoSameField: nil)
                == .stop(.secureInput))
        #expect(ledger.nextStep(forCommittedText: "hi", circumstances: circumstances(isFocusedElementSecure: true), lastTextInsertedIntoSameField: nil)
                == .stop(.passwordField))
        #expect(ledger.nextStep(forCommittedText: "hi", circumstances: circumstances(isScreenLockedOrAway: true), lastTextInsertedIntoSameField: nil)
                == .stop(.screenLocked))
        #expect(ledger.nextStep(forCommittedText: "hi", circumstances: circumstances(isTargetApplicationPrivacyBlocked: true), lastTextInsertedIntoSameField: nil)
                == .stop(.privacyBlockedApplication))
        #expect(ledger.nextStep(forCommittedText: "hi", circumstances: circumstances(takesAccessibilityInsert: false, takesText: false), lastTextInsertedIntoSameField: nil)
                == .stop(.notATextField))
        #expect(ledger.nextStep(forCommittedText: "hi", circumstances: circumstances(caretLocation: nil), lastTextInsertedIntoSameField: nil)
                == .stop(.caretUnknown), "without a caret nothing can be checked, so it types when you let go")
    }

    @Test func typedKeysWaitWhileAModifierKeyIsHeld() {
        let ledger = DictationTypingLedger()
        #expect(ledger.nextStep(
            forCommittedText: "hi",
            circumstances: circumstances(takesAccessibilityInsert: false, areModifierKeysHeld: true),
            lastTextInsertedIntoSameField: nil
        ) == .holdBack, "a held ctrl + option plus a typed letter could be a shortcut")
        #expect(ledger.nextStep(
            forCommittedText: "hi",
            circumstances: circumstances(takesAccessibilityInsert: false, areModifierKeysHeld: false),
            lastTextInsertedIntoSameField: nil
        ) == .append(text: " hi", method: .typeCharacters))
        #expect(ledger.nextStep(
            forCommittedText: "hi",
            circumstances: circumstances(takesAccessibilityInsert: true, areModifierKeysHeld: true),
            lastTextInsertedIntoSameField: nil
        ) == .append(text: " hi", method: .accessibilityInsert), "an Accessibility insert presses no key")
    }

    @Test func typedLineBreaksBecomeSpacesAndAreLedgeredAsTyped() {
        let ledger = DictationTypingLedger()
        #expect(ledger.nextStep(
            forCommittedText: "one\ntwo",
            circumstances: circumstances(takesAccessibilityInsert: false, textBeforeCaret: ""),
            lastTextInsertedIntoSameField: nil
        ) == .append(text: "one two", method: .typeCharacters))
    }

    @Test func aStoppedLedgerTypesNothingMore() {
        var ledger = ledgerAfterTypingHelloThere()
        ledger.stop(.fieldChanged)
        #expect(ledger.isStopped)
        #expect(ledger.nextStep(forCommittedText: "Hello there you", circumstances: circumstances(caretLocation: 21), lastTextInsertedIntoSameField: nil)
                == .nothingNew)
    }

    @Test func theRestAtKeyUpIsWhatWasntTyped() {
        let ledger = ledgerAfterTypingHelloThere()
        #expect(ledger.untypedRemainder(ofFinalText: "Hello there how are you") == " how are you")
        #expect(ledger.untypedRemainder(ofFinalText: "Hello there") == "")
        #expect(ledger.untypedRemainder(ofFinalText: "Hello, there! How are you") == " How are you",
                "a revised start is matched by its words, so nothing is typed twice")
    }

    @Test func keyUpAddsTheRestWhileTheFieldIsAsLeft() {
        let ledger = ledgerAfterTypingHelloThere()
        #expect(ledger.keyUpPlan(
            finalText: "Hello there how are you",
            cleanedText: nil,
            circumstances: circumstances(caretLocation: 21),
            textInTypedSpan: " Hello there"
        ) == .appendRemainder(text: " how are you", method: .accessibilityInsert))
        #expect(ledger.keyUpPlan(
            finalText: "Hello there",
            cleanedText: nil,
            circumstances: circumstances(caretLocation: 21),
            textInTypedSpan: " Hello there"
        ) == .nothingLeft)
        #expect(ledger.keyUpPlan(
            finalText: "Hello there how are you",
            cleanedText: nil,
            circumstances: circumstances(caretLocation: 3),
            textInTypedSpan: " Hello there"
        ) == .cannotFinish(.fieldChanged))
    }

    @Test func cleanupReplacesTheTypedWordsOnlyWhileUntouched() {
        let ledger = ledgerAfterTypingHelloThere()
        #expect(ledger.typedSpanRange == NSRange(location: 9, length: 12))
        #expect(ledger.keyUpPlan(
            finalText: "um hello there how are you",
            cleanedText: "Hello there, how are you?",
            circumstances: circumstances(caretLocation: 21),
            textInTypedSpan: " Hello there"
        ) == .replaceTypedSpan(range: NSRange(location: 9, length: 12), text: " Hello there, how are you?"))

        #expect(ledger.keyUpPlan(
            finalText: "Hello there how are you",
            cleanedText: "Hello there, how are you?",
            circumstances: circumstances(caretLocation: 21),
            textInTypedSpan: " Hallo there"
        ) == .appendRemainder(text: " how are you", method: .accessibilityInsert),
                "edited words are never replaced: the raw rest goes in instead")
        #expect(ledger.keyUpPlan(
            finalText: "Hello there how are you",
            cleanedText: "Hello there, how are you?",
            circumstances: circumstances(caretLocation: 21, takesAccessibilityInsert: false),
            textInTypedSpan: " Hello there"
        ) == .appendRemainder(text: " how are you", method: .typeCharacters),
                "web fields can't be replaced in one step, and are never backspaced")
    }

    @Test func afterAFailedReplacementTheRestGoesInOnlyWhileTheTypedWordsAreExactlyAsTyped() {
        let ledger = ledgerAfterTypingHelloThere()
        #expect(ledger.keyUpPlanAfterFailedReplacement(
            finalText: "Hello there how are you",
            circumstances: circumstances(caretLocation: 21),
            textInTypedSpan: " Hello there"
        ) == .appendRemainder(text: " how are you", method: .accessibilityInsert))
        #expect(ledger.keyUpPlanAfterFailedReplacement(
            finalText: "Hello there",
            circumstances: circumstances(caretLocation: 21),
            textInTypedSpan: " Hello there"
        ) == .nothingLeft)

        #expect(ledger.keyUpPlanAfterFailedReplacement(
            finalText: "Hello there how are you",
            circumstances: circumstances(caretLocation: 21),
            textInTypedSpan: " Hello, there"
        ) == .cannotFinish(.fieldChanged),
                "the cleaned text may have gone in without being seen to: the rest would be typed twice")
        #expect(ledger.keyUpPlanAfterFailedReplacement(
            finalText: "Hello there how are you",
            circumstances: circumstances(caretLocation: 21),
            textInTypedSpan: nil
        ) == .cannotFinish(.fieldChanged),
                "typed words that can't be read again aren't known to be as typed")
        #expect(ledger.keyUpPlanAfterFailedReplacement(
            finalText: "Hello there how are you",
            circumstances: circumstances(caretLocation: 9, selectionLength: 12),
            textInTypedSpan: " Hello there"
        ) == .cannotFinish(.fieldChanged),
                "typed words still selected would be replaced by the rest")
        #expect(ledger.keyUpPlanAfterFailedReplacement(
            finalText: "Hello there how are you",
            circumstances: circumstances(caretLocation: 21, isTargetApplicationStillFrontmost: false),
            textInTypedSpan: " Hello there"
        ) == .cannotFinish(.movedAway))
    }

    @Test func typingWhenYouLetGoIsTheDefault() {
        #expect(DictationSettings.defaultTypingTiming == .whenYouLetGo)
        #expect(DictationTypingTiming.effectiveTiming(chosenTiming: .asYouSpeak, canCommitTextWhileSpeaking: false) == .whenYouLetGo,
                "a service that finishes words only at the end types then")
        #expect(DictationTypingTiming.effectiveTiming(chosenTiming: .asYouSpeak, canCommitTextWhileSpeaking: true) == .asYouSpeak)
    }
}
