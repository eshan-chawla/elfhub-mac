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
        isFocusedElementInsideWebContent: Bool = true,
        focusedElementRole: String? = "AXTextField",
        isSelectedTextRangeSettable: Bool = true,
        isPasteFallbackEnabled: Bool = false,
        areModifierKeysHeld: Bool = false
    ) -> DictationInsertionCircumstances {
        DictationInsertionCircumstances(
            isTargetElfhubItself: false,
            isTargetApplicationStillFrontmost: true,
            isSecureEventInputEnabled: isSecureEventInputEnabled,
            isScreenLockedOrAway: isScreenLockedOrAway,
            isTargetApplicationPrivacyBlocked: isTargetApplicationPrivacyBlocked,
            focusedElementRole: focusedElementRole,
            isFocusedElementSecure: isFocusedElementSecure,
            isFocusedElementInsideWebContent: isFocusedElementInsideWebContent,
            isSelectedTextRangeSettable: isSelectedTextRangeSettable,
            isPasteFallbackEnabled: isPasteFallbackEnabled,
            areModifierKeysHeld: areModifierKeysHeld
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

    @Test func pastingWaitsForModifiersAndIsStillChecked() async {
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
        #expect(steps == ["wait", "read"])
    }

    @Test func anInsertThatPressesNoKeysDoesNotWaitForModifiers() async {
        var steps: [String] = []
        let refusal = await FocusedFieldTextInserter.refusalRightBeforeKeys(
            method: .accessibilityInsert,
            text: "hello",
            waitForModifierKeysToBeReleased: { steps.append("wait") },
            readCircumstances: {
                steps.append("read")
                return Self.circumstances(isFocusedElementInsideWebContent: false, areModifierKeysHeld: true)
            }
        )
        #expect(refusal == nil, "a native field plans the Accessibility insert, which presses no keys")
        #expect(steps == ["read"], "no wait")
    }

    // MARK: A modifier still held after the wait

    @Test func typingIsRefusedWhileAModifierIsStillHeldAfterTheWait() async {
        var steps: [String] = []
        let refusal = await FocusedFieldTextInserter.refusalRightBeforeKeys(
            method: .typeCharacters,
            text: "hello",
            waitForModifierKeysToBeReleased: { steps.append("wait") },
            readCircumstances: {
                steps.append("read")
                return Self.circumstances(areModifierKeysHeld: true)
            }
        )
        #expect(refusal == .modifierKeysHeld)
        #expect(steps == ["wait", "read"])
    }

    @Test func commandVIsRefusedWhileAModifierIsStillHeldAfterTheWait() async {
        let refusal = await FocusedFieldTextInserter.refusalRightBeforeKeys(
            method: .paste,
            text: "hello",
            waitForModifierKeysToBeReleased: {},
            readCircumstances: { Self.circumstances(isPasteFallbackEnabled: true, areModifierKeysHeld: true) }
        )
        #expect(refusal == .modifierKeysHeld)
    }

    @Test func aHardLineIsSaidBeforeAHeldModifier() {
        #expect(FocusedFieldTextInserter.refusalRightBeforeKeys(
            method: .typeCharacters,
            text: "hello",
            circumstances: Self.circumstances(isSecureEventInputEnabled: true, areModifierKeysHeld: true)) == .secureEventInput)
    }

    @Test func aPasteBlockedByAHeldModifierPressesNothingAndLetsTheLadderGoOn() async {
        var attemptedMethods: [DictationInsertionMethod] = []
        let outcome = await FocusedFieldTextInserter.insertByTheFirstMethodThatWorks(
            [.paste, .typeCharacters],
            insertedText: "hello",
            attempt: { method in
                attemptedMethods.append(method)
                return .inserted
            },
            shouldContinue: { true },
            refusalRightBeforeKeys: { method in method == .paste ? .modifierKeysHeld : nil }
        )
        #expect(attemptedMethods == [.typeCharacters], "no clipboard write and no ⌘V; typing was next")
        #expect(outcome == .inserted(method: .typeCharacters, insertedText: "hello"))
    }

    @Test func aPasteOnlyLadderBlockedByAHeldModifierEndsAsRefusedWithNothingAttempted() async {
        var attemptedMethods: [DictationInsertionMethod] = []
        let outcome = await FocusedFieldTextInserter.insertByTheFirstMethodThatWorks(
            [.paste],
            insertedText: "hello",
            attempt: { method in
                attemptedMethods.append(method)
                return .inserted
            },
            shouldContinue: { true },
            refusalRightBeforeKeys: { _ in .modifierKeysHeld }
        )
        #expect(outcome == .refused(.modifierKeysHeld))
        #expect(attemptedMethods.isEmpty)
    }

    @Test func typingBlockedByAHeldModifierTypesNothingAndRefuses() async {
        var attemptedMethods: [DictationInsertionMethod] = []
        let outcome = await FocusedFieldTextInserter.insertByTheFirstMethodThatWorks(
            [.accessibilityInsert, .typeCharacters],
            insertedText: "hello",
            attempt: { method in
                attemptedMethods.append(method)
                return .notInserted
            },
            shouldContinue: { true },
            refusalRightBeforeKeys: { _ in .modifierKeysHeld }
        )
        #expect(outcome == .refused(.modifierKeysHeld))
        #expect(attemptedMethods == [.accessibilityInsert])
    }

    @Test func theHeldModifierPillsSayWhatWasNotTyped() {
        #expect(DictationInsertionRefusal.modifierKeysHeld.userFacingExplanation
            == "a key is still held, so it wasn't typed. copy it from the menu bar")
        #expect(LiveTypingStopReason.modifierKeysHeld.userFacingExplanation
            == "a key is still held, so typing stopped. the rest is in the menu bar")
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

    @Test func secureEventInputCuttingTypingPartwayIsSaidAsTypingStoppedNotAsNotTyped() async {
        var isSecureEventInputOn = false
        let outcome = await FocusedFieldTextInserter.insertByTheFirstMethodThatWorks(
            [.typeCharacters],
            insertedText: "hello",
            attempt: { _ in
                isSecureEventInputOn = true
                return .notInserted
            },
            shouldContinue: { !isSecureEventInputOn },
            isSecureEventInputEnabled: { isSecureEventInputOn }
        )
        #expect(outcome == .refused(.secureEventInputStoppedTyping))
        #expect(DictationInsertionRefusal.secureEventInputStoppedTyping.userFacingExplanation
            == "secure typing turned on, so typing stopped. copy it from the menu bar")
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
            },
            areModifierKeysHeld: { false },
            waitForModifierKeysToBeReleased: {}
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
            },
            areModifierKeysHeld: { false },
            waitForModifierKeysToBeReleased: {}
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

    @Test func aModifierStillHeldAtTheFreshKeyUpReadTypesNothingAndStopsTheTake() async {
        var didWait = false
        var readCount = 0
        var textsPut: [String] = []
        let fieldAccess = LiveTypingFieldAccess(
            readCircumstances: { _, _ in
                readCount += 1
                var circumstances = Self.circumstancesAfterTypedWords(breaking: nil)
                // The first read is before the wait; the one after it still finds a key down.
                circumstances.areModifierKeysHeld = readCount > 1
                // Only typed keys need the modifiers up: a web field is typed, not inserted.
                circumstances.takesAccessibilityInsert = false
                return circumstances
            },
            readText: { _, _ in nil },
            replaceText: { _, _, _ in .notReplaced },
            putText: { text, _, _, _ in
                textsPut.append(text)
                return true
            },
            areModifierKeysHeld: { true },
            waitForModifierKeysToBeReleased: { didWait = true }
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

        #expect(didWait, "the injected wait ran, not the real modifier state")
        #expect(textsPut.isEmpty, "no keys while a modifier is held")
        #expect(outcome == .stoppedPartway(typedText: " hi", reason: .modifierKeysHeld))
    }

    // MARK: What the controller shows for a refusal

    @Test func aDiscardedTakesRefusalShowsNoPillAndIsLoggedAsStoppedByTheUser() {
        #expect(FocusedFieldDictationController.pillMessage(
            forRefusal: .passwordField, isPasteFallbackEnabled: false, wasTakeDiscarded: true) == nil)
        #expect(FocusedFieldDictationController.pillMessage(
            forRefusal: .passwordField, isPasteFallbackEnabled: false, wasTakeDiscarded: false)
            == "that's a password field, so it wasn't typed")
        let discardedEntry = DictationActionLogEntry.make(
            insertionOutcome: .refused(.passwordField), textToInsert: "hello", target: nil, wasTakeDiscarded: true, date: Date())
        let keptEntry = DictationActionLogEntry.make(
            insertionOutcome: .refused(.passwordField), textToInsert: "hello", target: nil, wasTakeDiscarded: false, date: Date())
        #expect(discardedEntry.outcome == .stoppedByUser)
        #expect(keptEntry.outcome == .handedToUser)
    }

    @Test func theNoTextFieldPillOnlySuggestsPasteWhenPasteIsOff() {
        #expect(DictationInsertionRefusal.noTextField.userFacingExplanation(isPasteFallbackEnabled: false)
            == "couldn't find a text field here. copy it from the menu bar, or turn on Paste in Settings")
        #expect(DictationInsertionRefusal.noTextField.userFacingExplanation(isPasteFallbackEnabled: true)
            == "couldn't find a text field here. copy it from the menu bar")
        #expect(FocusedFieldDictationController.pillMessage(
            forRefusal: .noTextField, isPasteFallbackEnabled: true, wasTakeDiscarded: false)
            == "couldn't find a text field here. copy it from the menu bar")
    }

    // MARK: A modifier going down while characters are being typed

    @Test func theLiveTyperStopsAtTheCharacterWhereAModifierGoesDown() async {
        var readCount = 0
        var modifierChecks = 0
        var charactersTyped = 0
        let fieldAccess = LiveTypingFieldAccess(
            readCircumstances: { _, _ in
                readCount += 1
                var circumstances = Self.circumstancesAfterTypedWords(breaking: nil)
                circumstances.takesAccessibilityInsert = false
                return circumstances
            },
            readText: { _, _ in nil },
            replaceText: { _, _, _ in .notReplaced },
            putText: { text, _, _, shouldContinue in
                // A fake typist: asks before each character, as typeText does.
                for _ in text {
                    guard shouldContinue() else { return false }
                    charactersTyped += 1
                }
                return true
            },
            areModifierKeysHeld: {
                modifierChecks += 1
                return modifierChecks > 3
            },
            waitForModifierKeysToBeReleased: {}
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

        let outcome = await liveTyper.finish(finalText: "hi there friend", cleanedText: nil)

        #expect(charactersTyped == 3, "the fourth character was not typed once a modifier was down")
        #expect(outcome == .stoppedPartway(typedText: " hi", reason: .modifierKeysHeld))
    }

    @Test func typingTheFinishedTakeStopsAtTheCharacterWhereAModifierGoesDown() {
        var characterChecks = 0
        let shouldContinueTyping = FocusedFieldTextInserter.shouldContinueTyping(
            whileTakeContinues: { true },
            isTargetApplicationStillFrontmost: { true },
            areModifierKeysHeld: {
                characterChecks += 1
                return characterChecks > 4
            }
        )
        var charactersTyped = 0
        for _ in "hello world" {
            guard shouldContinueTyping() else { break }
            charactersTyped += 1
        }
        #expect(charactersTyped == 4)
    }

    @Test func aModifierGoingDownMidTypingEndsTheFinishedTakeAsTypingStoppedForAHeldKey() async {
        let outcome = await FocusedFieldTextInserter.insertByTheFirstMethodThatWorks(
            [.typeCharacters],
            insertedText: "hello",
            attempt: { _ in .notInserted },
            shouldContinue: { true },
            areModifierKeysHeld: { true }
        )
        #expect(outcome == .refused(.modifierKeyHeldWhileTyping))
        #expect(DictationInsertionRefusal.modifierKeyHeldWhileTyping.userFacingExplanation
            == "typing stopped: a key was held. copy it from the menu bar")
    }

    @Test func aDiscardedTakeWithAModifierDownStillEndsAsFailedNotAsAHeldKey() async {
        let outcome = await FocusedFieldTextInserter.insertByTheFirstMethodThatWorks(
            [.typeCharacters],
            insertedText: "hello",
            attempt: { _ in .notInserted },
            shouldContinue: { false },
            areModifierKeysHeld: { true }
        )
        #expect(outcome == .failed)
    }

    // MARK: The live typer never pastes

    @Test func theLiveTypersNotATextFieldPillNeverSuggestsPaste() {
        let pill = LiveTypingStopReason.notATextField.userFacingExplanation
        #expect(!pill.contains("Paste"))
        #expect(pill == "that's not a text field, so typing stopped. the rest is in the menu bar")
        let entry = DictationActionLogEntry.make(
            insertionOutcome: .partlyTypedAsYouSpoke(typedText: "hi", stopReason: .notATextField),
            textToInsert: "hi there", target: nil, wasTakeDiscarded: false, date: Date())
        #expect(!entry.consentDecision.contains("Paste"))
    }
}
