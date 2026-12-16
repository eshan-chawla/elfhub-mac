//
//  HardLinesHoldWhileTypingTests.swift
//  elfhubTests
//
//  A take into a web field can take seconds. The hard lines (Secure Event
//  Input, a password field, a privacy-blocked app, a locked screen) are
//  checked again right before the typing method, and Secure Event Input
//  between typed pieces: all three `shouldContinue` closures of the Dictate
//  controller stop when it turns on. Secure Event Input and the field's
//  circumstances are injected, so no test depends on the Mac's own state,
//  posts a key or calls live Accessibility.
//

import ApplicationServices
import Foundation
import Testing
@testable import elfhub

@MainActor
struct HardLinesHoldWhileTypingTests {

    // MARK: The three shouldContinue closures

    private func makeController(isSecureEventInputEnabled: @escaping () -> Bool) -> FocusedFieldDictationController {
        let controller = FocusedFieldDictationController(
            buddyDictationManager: BuddyDictationManager(),
            companionEventBus: CompanionEventBus(),
            initialKeyBehavior: .holdToTalk,
            initialIsCleanupEnabled: false
        )
        controller.isSecureEventInputEnabled = isSecureEventInputEnabled
        return controller
    }

    @Test func typingAsYouSpeakStopsWhenSecureEventInputTurnsOnMidTyping() {
        var isSecureEventInputOn = false
        let controller = makeController(isSecureEventInputEnabled: { isSecureEventInputOn })
        let takeIdentifier = controller.currentTakeIdentifier

        #expect(controller.shouldKeepTypingAsYouSpeak(takeIdentifier: takeIdentifier))
        isSecureEventInputOn = true
        #expect(!controller.shouldKeepTypingAsYouSpeak(takeIdentifier: takeIdentifier))
    }

    @Test func typingAsYouSpeakStillStopsForAnotherTake() {
        let controller = makeController(isSecureEventInputEnabled: { false })
        #expect(!controller.shouldKeepTypingAsYouSpeak(takeIdentifier: UUID()))
    }

    @Test func insertingTheFinishedTakeStopsWhenSecureEventInputTurnsOnMidTyping() {
        var isSecureEventInputOn = false
        let controller = makeController(isSecureEventInputEnabled: { isSecureEventInputOn })

        #expect(controller.shouldKeepInsertingFinishedTake())
        isSecureEventInputOn = true
        #expect(!controller.shouldKeepInsertingFinishedTake())
    }

    // MARK: Right before the typing method

    private static func circumstances(
        isSecureEventInputEnabled: Bool = false,
        isScreenLockedOrAway: Bool = false,
        isTargetApplicationPrivacyBlocked: Bool = false,
        isFocusedElementSecure: Bool = false,
        focusedElementRole: String? = "AXTextField",
        isSelectedTextRangeSettable: Bool = true,
        isPasteFallbackEnabled: Bool = false
    ) -> DictationInsertionCircumstances {
        DictationInsertionCircumstances(
            isTargetElfhubItself: false,
            isTargetApplicationStillFrontmost: true,
            isSecureEventInputEnabled: isSecureEventInputEnabled,
            isScreenLockedOrAway: isScreenLockedOrAway,
            isTargetApplicationPrivacyBlocked: isTargetApplicationPrivacyBlocked,
            focusedElementRole: focusedElementRole,
            isFocusedElementSecure: isFocusedElementSecure,
            isFocusedElementInsideWebContent: true,
            isSelectedTextRangeSettable: isSelectedTextRangeSettable,
            isPasteFallbackEnabled: isPasteFallbackEnabled
        )
    }

    @Test func theRecheckPassesWhenNothingChanged() {
        #expect(FocusedFieldTextInserter.refusalRightBeforeKeys(method: .typeCharacters, text: "hello", circumstances: Self.circumstances()) == nil)
    }

    @Test func theRecheckRefusesEachHardLine() {
        #expect(FocusedFieldTextInserter.refusalRightBeforeKeys(
            method: .typeCharacters, text: "hello", circumstances: Self.circumstances(isSecureEventInputEnabled: true)) == .secureEventInput)
        #expect(FocusedFieldTextInserter.refusalRightBeforeKeys(
            method: .typeCharacters, text: "hello", circumstances: Self.circumstances(isFocusedElementSecure: true)) == .passwordField)
        #expect(FocusedFieldTextInserter.refusalRightBeforeKeys(
            method: .typeCharacters, text: "hello", circumstances: Self.circumstances(isTargetApplicationPrivacyBlocked: true)) == .privacyBlockedApplication)
        #expect(FocusedFieldTextInserter.refusalRightBeforeKeys(
            method: .typeCharacters, text: "hello", circumstances: Self.circumstances(isScreenLockedOrAway: true)) == .screenLockedOrAway)
    }

    @Test func aHardLineThatFailsRightBeforeTypingTypesNothingAndRefuses() async {
        var attemptedMethods: [DictationInsertionMethod] = []
        let outcome = await FocusedFieldTextInserter.insertByTheFirstMethodThatWorks(
            [.accessibilityInsert, .typeCharacters],
            insertedText: "hello",
            attempt: { method in
                attemptedMethods.append(method)
                return .notInserted
            },
            shouldContinue: { true },
            refusalRightBeforeKeys: { _ in .passwordField }
        )
        #expect(outcome == .refused(.passwordField), "the existing refusal path, so the pill says why")
        #expect(attemptedMethods == [.accessibilityInsert], "typing was never attempted")
    }

    @Test func theRecheckIsAskedOnlyBeforeTypingAndTypingGoesAheadWhenItPasses() async {
        var recheckCount = 0
        var attemptedMethods: [DictationInsertionMethod] = []
        let outcome = await FocusedFieldTextInserter.insertByTheFirstMethodThatWorks(
            [.accessibilityInsert, .typeCharacters],
            insertedText: "hello",
            attempt: { method in
                attemptedMethods.append(method)
                return method == .typeCharacters ? .inserted : .notInserted
            },
            shouldContinue: { true },
            refusalRightBeforeKeys: { _ in
                recheckCount += 1
                return nil
            }
        )
        #expect(outcome == .inserted(method: .typeCharacters, insertedText: "hello"))
        #expect(recheckCount == 1)
        #expect(attemptedMethods == [.accessibilityInsert, .typeCharacters])
    }


    // MARK: The fresh plan must still type (or paste)

    @Test func withPasteOnAnUnreadableFieldIsRefusedBeforeTypingNotTypedInto() {
        // A read that timed out: no role, nothing settable. The plan is paste-only.
        let unreadableField = Self.circumstances(
            focusedElementRole: nil, isSelectedTextRangeSettable: false, isPasteFallbackEnabled: true)
        #expect(FocusedFieldTextInserter.refusalRightBeforeKeys(
            method: .typeCharacters, text: "hello", circumstances: unreadableField) == .noTextField)
    }

    @Test func withPasteOnAnElementThatIsNotATextFieldIsRefusedBeforeTyping() {
        let notATextField = Self.circumstances(
            focusedElementRole: "AXButton", isSelectedTextRangeSettable: false, isPasteFallbackEnabled: true)
        #expect(FocusedFieldTextInserter.refusalRightBeforeKeys(
            method: .typeCharacters, text: "hello", circumstances: notATextField) == .noTextField)
    }

    @Test func withPasteOnATextFieldStillMayBeTypedAndPasted() {
        let textField = Self.circumstances(isPasteFallbackEnabled: true)
        #expect(FocusedFieldTextInserter.refusalRightBeforeKeys(method: .typeCharacters, text: "hello", circumstances: textField) == nil)
        #expect(FocusedFieldTextInserter.refusalRightBeforeKeys(method: .paste, text: "hello", circumstances: textField) == nil)
    }

    // MARK: Before the keys, after the modifier wait

    @Test func theCheckReadsTheFieldAfterTheModifierWaitSoItSeesWhatChangedDuringIt() async {
        var secureEventInputTurnedOn = false
        var steps: [String] = []
        let refusal = await FocusedFieldTextInserter.refusalRightBeforeKeys(
            method: .typeCharacters,
            text: "hello",
            waitForModifierKeysToBeReleased: {
                steps.append("wait")
                secureEventInputTurnedOn = true
            },
            readCircumstances: {
                steps.append("read")
                return Self.circumstances(isSecureEventInputEnabled: secureEventInputTurnedOn)
            }
        )
        #expect(refusal == .secureEventInput)
        #expect(steps == ["wait", "read"])
    }

    @Test func pastingDoesNotWaitForModifiersButIsStillChecked() async {
        var steps: [String] = []
        let refusal = await FocusedFieldTextInserter.refusalRightBeforeKeys(
            method: .paste,
            text: "hello",
            waitForModifierKeysToBeReleased: { steps.append("wait") },
            readCircumstances: {
                steps.append("read")
                return Self.circumstances(isFocusedElementSecure: true, isPasteFallbackEnabled: true)
            }
        )
        #expect(refusal == .passwordField)
        #expect(steps == ["read"])
    }

    @Test func aHardLineFailingRightBeforeCommandVPressesNothingAndTouchesNoClipboard() async {
        var attemptedMethods: [DictationInsertionMethod] = []
        let outcome = await FocusedFieldTextInserter.insertByTheFirstMethodThatWorks(
            [.paste, .typeCharacters],
            insertedText: "hello",
            attempt: { method in
                attemptedMethods.append(method)
                return .inserted
            },
            shouldContinue: { true },
            refusalRightBeforeKeys: { _ in .passwordField }
        )
        #expect(outcome == .refused(.passwordField))
        #expect(attemptedMethods.isEmpty, "the paste (clipboard write and ⌘V) was never attempted")
    }

    @Test func secureEventInputTurningOnBetweenLadderMethodsEndsAsRefusedNotAGenericFailure() async {
        var isSecureEventInputOn = false
        let outcome = await FocusedFieldTextInserter.insertByTheFirstMethodThatWorks(
            [.accessibilityInsert, .typeCharacters],
            insertedText: "hello",
            attempt: { _ in
                isSecureEventInputOn = true
                return .notInserted
            },
            shouldContinue: { !isSecureEventInputOn },
            isSecureEventInputEnabled: { isSecureEventInputOn }
        )
        #expect(outcome == .refused(.secureEventInput))
    }

    @Test func aTakeDiscardedWithSecureEventInputOffStillEndsAsFailed() async {
        let outcome = await FocusedFieldTextInserter.insertByTheFirstMethodThatWorks(
            [.accessibilityInsert, .typeCharacters],
            insertedText: "hello",
            attempt: { _ in .notInserted },
            shouldContinue: { false },
            isSecureEventInputEnabled: { false }
        )
        #expect(outcome == .failed)
    }

    // MARK: The live typer, at key-up

    private static let target = DictationTarget(
        processIdentifier: 4242,
        bundleIdentifier: "com.example.notes",
        applicationName: "Notes",
        isElfhubItself: false,
        focusedTextFieldContext: nil
    )

    private enum HardLine: CaseIterable {
        case secureEventInput, passwordField, privacyBlockedApplication, screenLocked

        var expectedStopReason: LiveTypingStopReason {
            switch self {
            case .secureEventInput: return .secureInput
            case .passwordField: return .passwordField
            case .privacyBlockedApplication: return .privacyBlockedApplication
            case .screenLocked: return .screenLocked
            }
        }
    }

    /// " hi" was typed at 5; the caret is after it at 8.
    private static func circumstancesAfterTypedWords(breaking hardLine: HardLine?) -> LiveTypingCircumstances {
        LiveTypingCircumstances(
            isTargetApplicationStillFrontmost: true,
            isSameFocusedElement: true,
            caretLocation: 8,
            selectionLength: 0,
            isSecureEventInputEnabled: hardLine == .secureEventInput,
            isFocusedElementSecure: hardLine == .passwordField,
            isScreenLockedOrAway: hardLine == .screenLocked,
            isTargetApplicationPrivacyBlocked: hardLine == .privacyBlockedApplication,
            takesAccessibilityInsert: true,
            takesText: true,
            areModifierKeysHeld: false,
            textBeforeCaret: nil
        )
    }

    @Test(arguments: HardLine.allCases)
    private func aHardLineThatBreaksAfterTheFirstKeyUpReadTypesNothing(hardLine: HardLine) async {
        var readCount = 0
        var textsPut: [String] = []
        let fieldAccess = LiveTypingFieldAccess(
            readCircumstances: { _, _ in
                readCount += 1
                // The first read finds the field fine; the one right before typing finds the hard line.
                return Self.circumstancesAfterTypedWords(breaking: readCount == 1 ? nil : hardLine)
            },
            readText: { _, _ in nil },
            replaceText: { _, _, _ in .notReplaced },
            putText: { text, _, _, _ in
                textsPut.append(text)
                return true
            }
        )
        var ledger = DictationTypingLedger()
        ledger.recordAppend(" hi", committedTextNowTyped: "hi", caretLocationBeforeAppend: 5)
        let liveTyper = FocusedFieldLiveTyper(
            targetCaptureTask: nil,
            lastTextInsertedIntoSameField: { _ in nil },
            shouldContinue: { true },
            initialLedger: ledger,
            initialTarget: Self.target,
            initialTypedElementReference: AccessibilityElementReference(element: AXUIElementCreateApplication(4242)),
            fieldAccess: fieldAccess
        )

        let outcome = await liveTyper.finish(finalText: "hi there", cleanedText: nil)

        #expect(textsPut.isEmpty, "nothing typed once a hard line fails right before typing")
        #expect(outcome == .stoppedPartway(typedText: " hi", reason: hardLine.expectedStopReason))
    }

    @Test func aFieldChangeAfterTheModifierWaitStopsTheKeyUpAdditionWithNothingTyped() async {
        var readCount = 0
        var textsPut: [String] = []
        let fieldAccess = LiveTypingFieldAccess(
            readCircumstances: { _, _ in
                readCount += 1
                var circumstances = Self.circumstancesAfterTypedWords(breaking: nil)
                if readCount > 1 {
                    // Another field in the same app took focus.
                    circumstances.isSameFocusedElement = false
                }
                return circumstances
            },
            readText: { _, _ in nil },
            replaceText: { _, _, _ in .notReplaced },
            putText: { text, _, _, _ in
                textsPut.append(text)
                return true
            }
        )
        var ledger = DictationTypingLedger()
        ledger.recordAppend(" hi", committedTextNowTyped: "hi", caretLocationBeforeAppend: 5)
        let liveTyper = FocusedFieldLiveTyper(
            targetCaptureTask: nil,
            lastTextInsertedIntoSameField: { _ in nil },
            shouldContinue: { true },
            initialLedger: ledger,
            initialTarget: Self.target,
            initialTypedElementReference: AccessibilityElementReference(element: AXUIElementCreateApplication(4242)),
            fieldAccess: fieldAccess
        )

        let outcome = await liveTyper.finish(finalText: "hi there", cleanedText: nil)

        #expect(textsPut.isEmpty)
        #expect(outcome == .stoppedPartway(typedText: " hi", reason: .fieldChanged))
    }
}
