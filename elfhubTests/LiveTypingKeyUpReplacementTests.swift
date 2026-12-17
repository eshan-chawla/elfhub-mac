//
//  LiveTypingKeyUpReplacementTests.swift
//  elfhubTests
//
//  Type as I speak, at key-up with cleanup: the typed words are swapped for
//  the cleaned text in one Accessibility step. When that fails, nothing is
//  put in the words' place: a selection left after it collapses to its end,
//  the field is read again, and the raw rest goes in once, only while the
//  typed words are exactly as typed; a selection that can't be read stops
//  the take. So a failed swap never deletes or doubles words. A fake field
//  stands in for Accessibility throughout.
//

import ApplicationServices
import Foundation
import Testing
@testable import elfhub

/// A native text field as Accessibility shows it: its text and selection
/// (UTF-16), with calls that can be made to fail the ways apps fail them.
private final class FakeTextField {
    private(set) var text: String
    private(set) var selection: NSRange
    /// The app doesn't take the next text put in place of the selection
    /// (busy, the call timed out); later ones go in.
    var refusesTheNextSelectionReplacement = false
    /// The app says it put the text in, and changed nothing.
    var ignoresReplacingTheSelection = false
    /// Reading the text back right after the app took new text fails, once
    /// (a timeout).
    var failsTheReadRightAfterTakingText = false
    private var failsTheNextTextRead = false
    /// How many selection changes the app takes before refusing the rest.
    var selectionChangesItTakes = Int.max
    /// The next read of the selection fails (a timeout), once.
    var failsTheNextSelectionRead = false
    /// The app leaves the text it took selected, instead of a caret after it.
    var selectsTheTextItTakes = false
    /// An insert at the caret goes in but says it didn't.
    var reportsFailureAfterAnInsertGoesIn = false
    private(set) var insertCount = 0

    init(text: String) {
        self.text = text
        self.selection = NSRange(location: (text as NSString).length, length: 0)
    }

    func select(_ range: NSRange) -> Bool {
        guard selectionChangesItTakes > 0, NSMaxRange(range) <= (text as NSString).length else { return false }
        selectionChangesItTakes -= 1
        selection = range
        return true
    }

    func replaceSelection(with newText: String) -> Bool {
        if refusesTheNextSelectionReplacement {
            refusesTheNextSelectionReplacement = false
            return false
        }
        if ignoresReplacingTheSelection { return true }
        text = (text as NSString).replacingCharacters(in: selection, with: newText)
        selection = selectsTheTextItTakes
            ? NSRange(location: selection.location, length: (newText as NSString).length)
            : NSRange(location: selection.location + (newText as NSString).length, length: 0)
        if failsTheReadRightAfterTakingText {
            failsTheReadRightAfterTakingText = false
            failsTheNextTextRead = true
        }
        return true
    }

    func readSelection() -> NSRange? {
        if failsTheNextSelectionRead {
            failsTheNextSelectionRead = false
            return nil
        }
        return selection
    }

    func text(in range: NSRange) -> String? {
        if failsTheNextTextRead {
            failsTheNextTextRead = false
            return nil
        }
        guard NSMaxRange(range) <= (text as NSString).length else { return nil }
        return (text as NSString).substring(with: range)
    }

    /// An Accessibility insert: it takes the selection's place.
    func insertAtCaret(_ insertedText: String) -> Bool {
        insertCount += 1
        guard replaceSelection(with: insertedText) else { return false }
        return !reportsFailureAfterAnInsertGoesIn
    }

    /// The replacement's own steps, made on this field.
    func replace(_ range: NSRange, with replacementText: String) -> TextSpanReplacementResult {
        AccessibilityElementLocator.replaceText(
            inRange: range,
            with: replacementText,
            selectRange: { rangeToSelect in self.select(rangeToSelect) },
            replaceSelection: { selectionReplacement in self.replaceSelection(with: selectionReplacement) },
            readSelectedRange: { self.readSelection() },
            readText: { rangeToRead in self.text(in: rangeToRead) }
        )
    }

    /// The field as the take judges it: a native field in the app in front,
    /// with only the caret and selection read from it.
    var circumstances: LiveTypingCircumstances {
        LiveTypingCircumstances(
            isTargetApplicationStillFrontmost: true,
            isSameFocusedElement: true,
            caretLocation: selection.location,
            selectionLength: selection.length,
            isSecureEventInputEnabled: false,
            isFocusedElementSecure: false,
            isScreenLockedOrAway: false,
            isTargetApplicationPrivacyBlocked: false,
            takesAccessibilityInsert: true,
            takesText: true,
            areModifierKeysHeld: false,
            textBeforeCaret: nil
        )
    }

    var access: LiveTypingFieldAccess {
        LiveTypingFieldAccess(
            readCircumstances: { _, _ in self.circumstances },
            readText: { range, _ in self.text(in: range) },
            replaceText: { range, _, replacementText in self.replace(range, with: replacementText) },
            putText: { textToPut, _, _, _ in self.insertAtCaret(textToPut) ? textToPut.count : 0 },
            areModifierKeysHeld: { false },
            waitForModifierKeysToBeReleased: {},
            readWhileSpeaking: { _, _ in nil }
        )
    }
}

@MainActor
struct LiveTypingKeyUpReplacementTests {

    /// " um, the cat" was typed after "Note:" (UTF-16 5 to 17), from the
    /// committed "um, the cat"; the whole take was "um, the cat sat".
    private static let textBeforeTheTake = "Note:"
    private static let typedWords = " um, the cat"
    private static let typedSpan = NSRange(location: 5, length: 12)
    private static let finalText = "um, the cat sat"
    /// As long as the typed words, so the caret lands where they ended
    /// whether or not the swap went in.
    private static let cleanedText = "The cat sat"

    private static let target = DictationTarget(
        processIdentifier: 4242,
        bundleIdentifier: "com.example.notes",
        applicationName: "Notes",
        isElfhubItself: false,
        focusedTextFieldContext: nil
    )

    private func fieldWithTheTypedWords(_ typedWords: String = LiveTypingKeyUpReplacementTests.typedWords) -> FakeTextField {
        FakeTextField(text: Self.textBeforeTheTake + typedWords)
    }

    private func typer(
        typingInto field: FakeTextField,
        typedWords: String = LiveTypingKeyUpReplacementTests.typedWords
    ) -> FocusedFieldLiveTyper {
        var ledger = DictationTypingLedger()
        ledger.recordAppend(
            typedWords,
            committedTextNowTyped: typedWords.trimmingCharacters(in: .whitespaces),
            caretLocationBeforeAppend: 5
        )
        return FocusedFieldLiveTyper(
            targetCaptureTask: nil,
            lastTextInsertedIntoSameField: { _ in nil },
            shouldContinue: { true },
            initialLedger: ledger,
            initialTarget: Self.target,
            // Only a handle the typer carries: every read and write goes to the fake field.
            initialTypedElementReference: AccessibilityElementReference(element: AXUIElementCreateApplication(4242)),
            fieldAccess: field.access
        )
    }

    // MARK: The replacement itself

    @Test func aRefusedReplacementPutsTheCaretBackAtTheEndOfTheTypedWordsAndDeletesNothing() {
        let field = fieldWithTheTypedWords()
        field.refusesTheNextSelectionReplacement = true

        #expect(field.replace(Self.typedSpan, with: " The cat sat.") == .notReplaced)
        #expect(field.text == "Note: um, the cat")
        #expect(field.selection == NSRange(location: 17, length: 0),
                "typed words left selected would be replaced by whatever goes in next")
    }

    @Test func aReplacementTheAppIgnoredLeavesNothingSelected() {
        let field = fieldWithTheTypedWords()
        field.ignoresReplacingTheSelection = true

        #expect(field.replace(Self.typedSpan, with: " The cat sat.") == .notReplaced)
        #expect(field.text == "Note: um, the cat")
        #expect(field.selection == NSRange(location: 17, length: 0))
    }

    @Test func aFailedReplacementWhoseSelectionCantBeReadIsCollapsedAndReportedAsUnknown() {
        let field = fieldWithTheTypedWords()
        field.refusesTheNextSelectionReplacement = true
        field.failsTheNextSelectionRead = true

        #expect(field.replace(Self.typedSpan, with: " The cat sat.") == .unknown,
                "a caret put back blind may sit inside new text that went in unseen")
        #expect(field.text == "Note: um, the cat")
        #expect(field.selection == NSRange(location: 17, length: 0))
    }

    @Test func newTextTheAppLeftSelectedIsCollapsedToTheEndOfThatSelection() {
        let field = fieldWithTheTypedWords()
        field.selectsTheTextItTakes = true
        field.failsTheReadRightAfterTakingText = true

        #expect(field.replace(Self.typedSpan, with: " The cat.") == .notReplaced)
        #expect(field.text == "Note: The cat.")
        #expect(field.selection == NSRange(location: 14, length: 0),
                "the end of what's selected, not where the typed words used to end")
    }

    @Test func aReplacementThatWentInUnseenLeavesTheCaretAfterTheNewText() {
        let field = fieldWithTheTypedWords()
        field.failsTheReadRightAfterTakingText = true

        #expect(field.replace(Self.typedSpan, with: " The cat.") == .notReplaced, "it couldn't be seen to go in")
        #expect(field.text == "Note: The cat.")
        #expect(field.selection == NSRange(location: 14, length: 0),
                "a caret already after the new text isn't moved to where the typed words ended")
    }

    @Test func aReplacementThatGoesInIsReported() {
        let field = fieldWithTheTypedWords()

        #expect(field.replace(Self.typedSpan, with: " The cat sat.") == .replaced)
        #expect(field.text == "Note: The cat sat.")
        #expect(field.selection == NSRange(location: 18, length: 0))
    }

    // MARK: Falling back to the raw rest

    @Test func whenTheSwapIsRefusedTheRestGoesInOnceAfterTheTypedWords() async {
        let field = fieldWithTheTypedWords()
        field.refusesTheNextSelectionReplacement = true

        let outcome = await typer(typingInto: field).finish(finalText: Self.finalText, cleanedText: Self.cleanedText)

        #expect(field.text == "Note: um, the cat sat", "nothing deleted, the rest added once")
        #expect(field.insertCount == 1)
        #expect(outcome == .finished(textInField: " um, the cat sat"))
    }

    @Test func whenTheCleanedTextWentInUnseenTheRestIsNotAddedAgain() async {
        let field = fieldWithTheTypedWords()
        field.failsTheReadRightAfterTakingText = true

        let outcome = await typer(typingInto: field).finish(finalText: Self.finalText, cleanedText: Self.cleanedText)

        #expect(field.text == "Note: The cat sat", "the field no longer holds the typed words, so nothing more goes in")
        #expect(field.insertCount == 0)
        #expect(outcome == .stoppedPartway(typedText: Self.typedWords, reason: .fieldChanged))
    }

    @Test func anUnseenSwapWhoseSelectionCantBeReadIsNeverDoubled() async {
        // Cleanup that only adds punctuation keeps the typed words at the start of the swap.
        let field = fieldWithTheTypedWords(" Hello there")
        field.failsTheReadRightAfterTakingText = true
        field.failsTheNextSelectionRead = true

        let outcome = await typer(typingInto: field, typedWords: " Hello there").finish(
            finalText: "Hello there how are you",
            cleanedText: "Hello there, how are you?"
        )

        #expect(field.text == "Note: Hello there, how are you?", "the rest isn't added inside the cleaned take")
        #expect(field.insertCount == 0)
        #expect(outcome == .stoppedPartway(typedText: " Hello there", reason: .fieldChanged))
    }

    @Test func cleanedTextTheAppLeftSelectedGetsNothingAddedAfterIt() async {
        let field = fieldWithTheTypedWords(" Hello there")
        field.selectsTheTextItTakes = true
        field.failsTheReadRightAfterTakingText = true

        let outcome = await typer(typingInto: field, typedWords: " Hello there").finish(
            finalText: "Hello there how are you",
            cleanedText: "Hello there, how are you?"
        )

        #expect(field.text == "Note: Hello there, how are you?")
        #expect(field.insertCount == 0)
        #expect(outcome == .stoppedPartway(typedText: " Hello there", reason: .fieldChanged))
    }

    @Test func whenTheTypedWordsStaySelectedNothingIsPutInTheirPlace() async {
        let field = fieldWithTheTypedWords()
        field.refusesTheNextSelectionReplacement = true
        // The typed words get selected for the swap; the caret can't be put back.
        field.selectionChangesItTakes = 1

        let outcome = await typer(typingInto: field).finish(finalText: Self.finalText, cleanedText: Self.cleanedText)

        #expect(field.text == "Note: um, the cat")
        #expect(field.insertCount == 0, "the field is read again before falling back")
        #expect(outcome == .stoppedPartway(typedText: Self.typedWords, reason: .fieldChanged))
    }

    @Test func theFallbackRunsOnceEvenWhenItsInsertSaysItFailed() async {
        let field = fieldWithTheTypedWords()
        field.refusesTheNextSelectionReplacement = true
        field.reportsFailureAfterAnInsertGoesIn = true

        let outcome = await typer(typingInto: field).finish(finalText: Self.finalText, cleanedText: Self.cleanedText)

        #expect(field.insertCount == 1, "never tried a second time")
        #expect(field.text == "Note: um, the cat sat")
        #expect(outcome == .stoppedPartway(typedText: Self.typedWords, reason: .insertFailed))
    }
}
