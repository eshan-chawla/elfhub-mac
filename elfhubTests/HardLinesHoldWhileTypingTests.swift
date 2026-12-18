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
            == "A key is still held, so it wasn't typed. Copy it from the menu bar.")
        #expect(LiveTypingStopReason.modifierKeysHeld.userFacingExplanation
            == "A key is still held, so typing stopped. The rest is in the menu bar.")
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
            == "Secure typing turned on, so typing stopped. Copy it from the menu bar.")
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
                return text.count
            },
            areModifierKeysHeld: { false },
            waitForModifierKeysToBeReleased: {},
            readWhileSpeaking: { _, _ in nil }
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
                return text.count
            },
            areModifierKeysHeld: { false },
            waitForModifierKeysToBeReleased: {},
            readWhileSpeaking: { _, _ in nil }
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
                return text.count
            },
            areModifierKeysHeld: { true },
            waitForModifierKeysToBeReleased: { didWait = true },
            readWhileSpeaking: { _, _ in nil }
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
            == "That's a password field, so it wasn't typed.")
        let discardedEntry = DictationActionLogEntry.make(
            insertionOutcome: .refused(.passwordField), textToInsert: "hello", target: nil, wasTakeDiscarded: true, date: Date())
        let keptEntry = DictationActionLogEntry.make(
            insertionOutcome: .refused(.passwordField), textToInsert: "hello", target: nil, wasTakeDiscarded: false, date: Date())
        #expect(discardedEntry.outcome == .stoppedByUser)
        #expect(keptEntry.outcome == .handedToUser)
    }

    @Test func theNoTextFieldPillOnlySuggestsPasteWhenPasteIsOff() {
        #expect(DictationInsertionRefusal.noTextField.userFacingExplanation(isPasteFallbackEnabled: false)
            == "Couldn't find a text field here. Copy it from the menu bar, or turn on Paste in Settings.")
        #expect(DictationInsertionRefusal.noTextField.userFacingExplanation(isPasteFallbackEnabled: true)
            == "Couldn't find a text field here. Copy it from the menu bar.")
        #expect(FocusedFieldDictationController.pillMessage(
            forRefusal: .noTextField, isPasteFallbackEnabled: true, wasTakeDiscarded: false)
            == "Couldn't find a text field here. Copy it from the menu bar.")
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
                var charactersTypedByThisPut = 0
                for _ in text {
                    guard shouldContinue() else { return charactersTypedByThisPut }
                    charactersTyped += 1
                    charactersTypedByThisPut += 1
                }
                return charactersTypedByThisPut
            },
            areModifierKeysHeld: {
                modifierChecks += 1
                return modifierChecks > 3
            },
            waitForModifierKeysToBeReleased: {},
            readWhileSpeaking: { _, _ in nil }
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
        #expect(outcome == .stoppedPartway(typedText: " hi th", reason: .modifierKeysHeld), "what went in is recorded")
    }

    @Test func typingTheFinishedTakeStopsAtTheCharacterWhereAModifierGoesDown() {
        var characterChecks = 0
        var didReportHeldKey = false
        let shouldContinueTyping = FocusedFieldTextInserter.shouldContinueTyping(
            whileTakeContinues: { true },
            isTargetApplicationStillFrontmost: { true },
            areModifierKeysHeld: {
                characterChecks += 1
                return characterChecks > 4
            },
            onModifierKeyHeld: { didReportHeldKey = true }
        )
        var charactersTyped = 0
        for _ in "hello world" {
            guard shouldContinueTyping() else { break }
            charactersTyped += 1
        }
        #expect(charactersTyped == 4)
        #expect(didReportHeldKey, "the ladder is told, so a quick tap still gets its pill")
    }

    @Test func aModifierGoingDownMidTypingEndsTheFinishedTakeAsTypingStoppedForAHeldKey() async {
        let outcome = await FocusedFieldTextInserter.insertByTheFirstMethodThatWorks(
            [.typeCharacters],
            insertedText: "hello",
            attempt: { _ in .notInserted },
            shouldContinue: { true },
            didModifierStopTyping: { true }
        )
        #expect(outcome == .refused(.modifierKeyHeldWhileTyping), "a quick tap that's already up still gets the held-key pill")
        #expect(DictationInsertionRefusal.modifierKeyHeldWhileTyping.userFacingExplanation
            == "Typing stopped: a key was held. Copy it from the menu bar.")
    }

    @Test func aDiscardedTakeWithAModifierDownStillEndsAsFailedNotAsAHeldKey() async {
        let outcome = await FocusedFieldTextInserter.insertByTheFirstMethodThatWorks(
            [.typeCharacters],
            insertedText: "hello",
            attempt: { _ in .notInserted },
            shouldContinue: { false },
            didModifierStopTyping: { true }
        )
        #expect(outcome == .failed)
    }

    // MARK: The live typer never pastes

    @Test func theLiveTypersNotATextFieldPillNeverSuggestsPaste() {
        let pill = LiveTypingStopReason.notATextField.userFacingExplanation
        #expect(!pill.contains("Paste"))
        #expect(pill == "That's not a text field, so typing stopped. The rest is in the menu bar.")
        let entry = DictationActionLogEntry.make(
            insertionOutcome: .partlyTypedAsYouSpoke(typedText: "hi", stopReason: .notATextField),
            textToInsert: "hi there", target: nil, wasTakeDiscarded: false, date: Date())
        #expect(!entry.consentDecision.contains("Paste"))
    }

    // MARK: Additions while speaking: what went in is recorded, whatever stopped it

    /// A field that takes typed keys, one character at a time, so a stop can land between two.
    @MainActor
    private final class FakeTypingField {
        var text = ""
        var isModifierHeld = false
        var isSecureEventInputOn = false
        /// After this many characters have gone in, the event happens (a modifier goes down, or Secure Event Input).
        var charactersBeforeTheEvent: Int?
        var eventIsSecureEventInput = false
        var releasesTheModifierDuringTheWait = true
        let elementReference = AccessibilityElementReference(element: AXUIElementCreateApplication(4242))

        func circumstances() -> LiveTypingCircumstances {
            LiveTypingCircumstances(
                isTargetApplicationStillFrontmost: true,
                isSameFocusedElement: true,
                caretLocation: text.utf16.count,
                selectionLength: 0,
                isSecureEventInputEnabled: isSecureEventInputOn,
                isFocusedElementSecure: false,
                isScreenLockedOrAway: false,
                isTargetApplicationPrivacyBlocked: false,
                takesAccessibilityInsert: false,
                takesText: true,
                areModifierKeysHeld: isModifierHeld,
                textBeforeCaret: nil
            )
        }

        var access: LiveTypingFieldAccess {
            LiveTypingFieldAccess(
                readCircumstances: { _, _ in self.circumstances() },
                readText: { _, _ in self.text },
                replaceText: { _, _, _ in .notReplaced },
                putText: { textToPut, _, _, shouldContinue in
                    var charactersTyped = 0
                    for character in textToPut {
                        guard shouldContinue() else { return charactersTyped }
                        self.text.append(character)
                        charactersTyped += 1
                        if let charactersBeforeTheEvent = self.charactersBeforeTheEvent, self.text.count == charactersBeforeTheEvent {
                            if self.eventIsSecureEventInput { self.isSecureEventInputOn = true } else { self.isModifierHeld = true }
                        }
                    }
                    return charactersTyped
                },
                areModifierKeysHeld: { self.isModifierHeld },
                waitForModifierKeysToBeReleased: {
                    // The stop tap's key comes up during the wait.
                    if self.releasesTheModifierDuringTheWait { self.isModifierHeld = false }
                },
                readWhileSpeaking: { _, _ in
                    LiveTypingFieldAccess.ReadWhileSpeaking(
                        circumstances: self.circumstances(),
                        elementReference: self.elementReference,
                        caretLocation: self.text.utf16.count
                    )
                }
            )
        }
    }

    private func liveTyper(typingInto field: FakeTypingField) -> FocusedFieldLiveTyper {
        FocusedFieldLiveTyper(
            targetCaptureTask: nil,
            lastTextInsertedIntoSameField: { _ in nil },
            shouldContinue: { !field.isSecureEventInputOn },
            initialTarget: Self.target,
            fieldAccess: field.access
        )
    }

    @Test func aStopTapDuringTheFirstAdditionLeavesTheTakeTypedOnceInFull() async {
        let field = FakeTypingField()
        field.charactersBeforeTheEvent = 3
        let liveTyper = liveTyper(typingInto: field)

        liveTyper.committedTextChanged("Hello, how are you?")
        await liveTyper.waitForTypingInProgress()
        #expect(field.text == "Hel", "typing paused where the modifier went down")
        #expect(liveTyper.typedText == "Hel", "exactly what went in is recorded")

        let outcome = await liveTyper.finish(finalText: "Hello, how are you?", cleanedText: nil)

        #expect(field.text == "Hello, how are you?", "the rest follows once, without a second copy or a stray space")
        #expect(outcome == .finished(textInField: "Hello, how are you?"))
    }

    @Test func aStopTapDuringALaterAdditionLeavesTheTakeTypedOnceInFull() async {
        let field = FakeTypingField()
        let liveTyper = liveTyper(typingInto: field)
        liveTyper.committedTextChanged("Hello")
        await liveTyper.waitForTypingInProgress()
        #expect(field.text == "Hello")

        field.charactersBeforeTheEvent = 8
        liveTyper.committedTextChanged("Hello, how are you?")
        await liveTyper.waitForTypingInProgress()
        #expect(field.text == "Hello, h")

        let outcome = await liveTyper.finish(finalText: "Hello, how are you?", cleanedText: nil)

        #expect(field.text == "Hello, how are you?")
        #expect(outcome == .finished(textInField: "Hello, how are you?"))
    }

    @Test func aModifierStillHeldAtKeyUpAfterAPausedAdditionTypesNothingMore() async {
        let field = FakeTypingField()
        field.charactersBeforeTheEvent = 3
        let liveTyper = liveTyper(typingInto: field)
        liveTyper.committedTextChanged("Hello, how are you?")
        await liveTyper.waitForTypingInProgress()

        // The key never comes up: the wait changes nothing.
        field.releasesTheModifierDuringTheWait = false
        let outcome = await liveTyper.finish(finalText: "Hello, how are you?", cleanedText: nil)

        #expect(field.text == "Hel")
        #expect(outcome == .stoppedPartway(typedText: "Hel", reason: .modifierKeysHeld))
    }

    @Test func aStopThatIsNotAModifierKeepsItsPrefixAndItsOwnReasonAtKeyUp() async {
        let field = FakeTypingField()
        field.charactersBeforeTheEvent = 5
        field.eventIsSecureEventInput = true
        let liveTyper = liveTyper(typingInto: field)
        liveTyper.committedTextChanged("Hello, how are you?")
        await liveTyper.waitForTypingInProgress()
        #expect(field.text == "Hello")

        let outcome = await liveTyper.finish(finalText: "Hello, how are you?", cleanedText: nil)

        #expect(field.text == "Hello", "nothing more is typed at key-up")
        #expect(outcome == .stoppedPartway(typedText: "Hello", reason: .secureInput))
        let entry = DictationActionLogEntry.make(
            insertionOutcome: .partlyTypedAsYouSpoke(typedText: "Hello", stopReason: .secureInput),
            textToInsert: "Hello, how are you?", target: nil, wasTakeDiscarded: false, date: Date())
        #expect(entry.actionSummary == "dictated 19 characters, 5 typed as you spoke, typing stopped partway")
        #expect(!entry.actionSummary.contains("Hello"), "the length only")
    }

    @Test func aTypingStopDuringAFinishedTakeIsLoggedAsStoppedPartwayWithTheLengthOnly() {
        for refusal in [DictationInsertionRefusal.secureEventInputStoppedTyping, .modifierKeyHeldWhileTyping] {
            let entry = DictationActionLogEntry.make(
                insertionOutcome: .refused(refusal), textToInsert: "Hello, how", target: nil, wasTakeDiscarded: false, date: Date())
            #expect(entry.actionSummary == "dictated 10 characters, typing stopped partway")
        }
        let pasteOnEntry = DictationActionLogEntry.make(
            insertionOutcome: .refused(.noTextField), textToInsert: "hello", target: nil, wasTakeDiscarded: false,
            isPasteFallbackEnabled: true, date: Date())
        #expect(!pasteOnEntry.consentDecision.contains("turn on Paste"))
    }
}
