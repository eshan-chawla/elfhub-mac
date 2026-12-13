//
//  FocusedFieldTextInserterTests.swift
//  elfhubTests
//
//  Where a Dictate take's words may go and how: the hard lines (password
//  fields, secure input, private apps, a locked screen, another app in
//  front), elfhub's own window, the insert → paste → type order, line breaks
//  never becoming Return, spacing against the text before the caret, the
//  paste fallback's clipboard timing, and the pill's dictation states.
//

import AppKit
import Combine
import Testing
@testable import elfhub

@MainActor
struct FocusedFieldTextInserterTests {

    private func circumstances(
        role: String? = "AXTextArea",
        isTargetElfhubItself: Bool = false,
        isTargetApplicationStillFrontmost: Bool = true,
        isSecureEventInputEnabled: Bool = false,
        isScreenLockedOrAway: Bool = false,
        isTargetApplicationPrivacyBlocked: Bool = false,
        isFocusedElementSecure: Bool = false,
        isFocusedElementInsideWebContent: Bool = false,
        isSelectedTextRangeSettable: Bool = false,
        isPasteFallbackEnabled: Bool = false
    ) -> DictationInsertionCircumstances {
        DictationInsertionCircumstances(
            isTargetElfhubItself: isTargetElfhubItself,
            isTargetApplicationStillFrontmost: isTargetApplicationStillFrontmost,
            isSecureEventInputEnabled: isSecureEventInputEnabled,
            isScreenLockedOrAway: isScreenLockedOrAway,
            isTargetApplicationPrivacyBlocked: isTargetApplicationPrivacyBlocked,
            focusedElementRole: role,
            isFocusedElementSecure: isFocusedElementSecure,
            isFocusedElementInsideWebContent: isFocusedElementInsideWebContent,
            isSelectedTextRangeSettable: isSelectedTextRangeSettable,
            isPasteFallbackEnabled: isPasteFallbackEnabled
        )
    }

    // MARK: The hard lines

    @Test func nothingIsTypedPastTheHardLines() {
        let text = "meet me at noon"
        #expect(DictationInsertionPlanner.plan(text: text, circumstances: circumstances(isFocusedElementSecure: true)) == .refuse(.passwordField))
        #expect(DictationInsertionPlanner.plan(text: text, circumstances: circumstances(isSecureEventInputEnabled: true)) == .refuse(.secureEventInput))
        #expect(DictationInsertionPlanner.plan(text: text, circumstances: circumstances(isScreenLockedOrAway: true)) == .refuse(.screenLockedOrAway))
        #expect(DictationInsertionPlanner.plan(text: text, circumstances: circumstances(isTargetApplicationPrivacyBlocked: true))
                == .refuse(.privacyBlockedApplication))
        #expect(DictationInsertionPlanner.plan(text: text, circumstances: circumstances(isTargetApplicationStillFrontmost: false))
                == .refuse(.targetApplicationNoLongerInFront))
        #expect(DictationInsertionPlanner.plan(text: "  \n", circumstances: circumstances()) == .refuse(.nothingToInsert))
    }

    @Test func pasteNeverGetsPastAPasswordField() {
        let plan = DictationInsertionPlanner.plan(
            text: "hunter2",
            circumstances: circumstances(isFocusedElementSecure: true, isPasteFallbackEnabled: true)
        )
        #expect(plan == .refuse(.passwordField))
    }

    @Test func secureInputIsRefusedEvenInElfhubsOwnWindow() {
        let plan = DictationInsertionPlanner.plan(
            text: "hello",
            circumstances: circumstances(isTargetElfhubItself: true, isSecureEventInputEnabled: true)
        )
        #expect(plan == .refuse(.secureEventInput))
    }

    // MARK: The ladder

    @Test func elfhubsOwnWindowGetsTheTextDirectly() {
        let plan = DictationInsertionPlanner.plan(text: "hello", circumstances: circumstances(role: nil, isTargetElfhubItself: true))
        #expect(plan == .tryInOrder([.insertIntoElfhubTextView]))
    }

    @Test func nativeFieldsTryAccessibilityThenTyping() {
        let plan = DictationInsertionPlanner.plan(text: "short", circumstances: circumstances(role: "AXTextField"))
        #expect(plan == .tryInOrder([.accessibilityInsert, .typeCharacters]), "no 40-character minimum for dictation")
    }

    @Test func pasteGoesBetweenAccessibilityAndTypingWhenOn() {
        let plan = DictationInsertionPlanner.plan(text: "hello there", circumstances: circumstances(isPasteFallbackEnabled: true))
        #expect(plan == .tryInOrder([.accessibilityInsert, .paste, .typeCharacters]))
    }

    @Test func webPagesSkipTheAccessibilityInsert() {
        let plan = DictationInsertionPlanner.plan(text: "hello", circumstances: circumstances(isFocusedElementInsideWebContent: true))
        #expect(plan == .tryInOrder([.typeCharacters]))
    }

    @Test func anEditableAreaWithAnUnusualRoleIsTypedInto() {
        let plan = DictationInsertionPlanner.plan(
            text: "hello",
            circumstances: circumstances(role: "AXGroup", isFocusedElementInsideWebContent: true, isSelectedTextRangeSettable: true)
        )
        #expect(plan == .tryInOrder([.typeCharacters]))
    }

    @Test func somethingThatIsntATextFieldIsOnlyEverPastedInto() {
        // Typed letters there could be an app's single-key shortcuts.
        #expect(DictationInsertionPlanner.plan(text: "archive", circumstances: circumstances(role: "AXWebArea")) == .refuse(.noTextField))
        #expect(DictationInsertionPlanner.plan(text: "archive", circumstances: circumstances(role: nil, isPasteFallbackEnabled: true))
                == .tryInOrder([.paste]))
    }

    @Test func privateWebsitesAreAllowed() {
        // Nothing on the screen is seen; only private apps are refused.
        let plan = DictationInsertionPlanner.plan(text: "hello", circumstances: circumstances(isFocusedElementInsideWebContent: true))
        #expect(plan != .refuse(.privacyBlockedApplication))
    }

    @Test func typingNeverPressesReturnOrTab() {
        let typedText = DictationInsertionPlanner.textForTyping("first line\nsecond\r\nthird\tfourth \n fifth")
        #expect(!typedText.contains("\n"))
        #expect(!typedText.contains("\r"))
        #expect(!typedText.contains("\t"))
        #expect(typedText == "first line second third fourth  fifth")
    }

    // MARK: Spacing

    @Test func wordsDontRunIntoTheTextBeforeTheCaret() {
        #expect(DictationSpacing.leadingSeparator(textBeforeCaret: "Hello", lastTextInsertedIntoSameField: nil) == " ")
        #expect(DictationSpacing.leadingSeparator(textBeforeCaret: "Done.", lastTextInsertedIntoSameField: nil) == " ")
        #expect(DictationSpacing.leadingSeparator(textBeforeCaret: "Hello ", lastTextInsertedIntoSameField: nil) == "")
        #expect(DictationSpacing.leadingSeparator(textBeforeCaret: "Hello\n", lastTextInsertedIntoSameField: nil) == "")
        #expect(DictationSpacing.leadingSeparator(textBeforeCaret: "", lastTextInsertedIntoSameField: "earlier take") == "",
                "the start of a field")
        #expect(DictationSpacing.leadingSeparator(textBeforeCaret: "(", lastTextInsertedIntoSameField: nil) == "")
    }

    @Test func unknownTextBeforeTheCaretFallsBackOnTheLastTake() {
        #expect(DictationSpacing.leadingSeparator(textBeforeCaret: nil, lastTextInsertedIntoSameField: "first take") == " ")
        #expect(DictationSpacing.leadingSeparator(textBeforeCaret: nil, lastTextInsertedIntoSameField: "first take ") == "")
        #expect(DictationSpacing.leadingSeparator(textBeforeCaret: nil, lastTextInsertedIntoSameField: nil) == "")
    }

    // MARK: Paste fallback timing

    @Test func theClipboardComesBackSoonAfterTheAppReadsIt() {
        #expect(ClipboardRestoreTiming.restoreDelayMilliseconds(afterReadTookMilliseconds: 20) == 430)
        #expect(ClipboardRestoreTiming.restoreDelayMilliseconds(afterReadTookMilliseconds: 420) == 50)
        #expect(ClipboardRestoreTiming.restoreDelayMilliseconds(afterReadTookMilliseconds: 900) == 50)
        #expect(ClipboardRestoreTiming.pasteReadDeadlineMilliseconds == 1_000)
    }

    @Test func somethingCopiedMeanwhileIsNeverOverwritten() {
        #expect(ClipboardRestoreTiming.shouldRestore(currentChangeCount: 12, changeCountAfterOurWrite: 12))
        #expect(!ClipboardRestoreTiming.shouldRestore(currentChangeCount: 13, changeCountAfterOurWrite: 12))
    }

    // MARK: The pill

    @Test func theNewestHeardWordsAreSetApart() {
        let split = HeardTextDisplay.split("one two three four five six seven eight", unsettledWordCount: 6)
        #expect(split.settledText == "one two ")
        #expect(split.unsettledText == "three four five six seven eight")
        let shortSplit = HeardTextDisplay.split("  just  three words ", unsettledWordCount: 6)
        #expect(shortSplit == HeardTextDisplay.SplitText(settledText: "", unsettledText: "just three words"))
        let longText = String(repeating: "word ", count: 100)
        let longSplit = HeardTextDisplay.split(longText)
        #expect((longSplit.settledText + longSplit.unsettledText).count <= HeardTextDisplay.maximumShownCharacterCount + 2)
        #expect(longSplit.settledText.hasPrefix("…"))
    }

    @Test func dictationShowsInThePillAndEndsWithItsResult() async {
        let companionEventBus = CompanionEventBus()
        let overlayModel = ScreenGuidanceOverlayModel(
            eventBus: companionEventBus,
            audioPowerLevelPublisher: Just(CGFloat(0)).eraseToAnyPublisher(),
            scheduleDelayedAction: { _, _ in Task {} }
        )
        companionEventBus.emit(.dictationListening(handsFreeStopHint: nil))
        companionEventBus.emit(.heardTextUpdated("hello there"))
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(overlayModel.statusPillPhase == .dictating(handsFreeStopHint: nil))
        #expect(overlayModel.heardText == "hello there")

        companionEventBus.emit(.dictationListening(handsFreeStopHint: "tap fn to stop"))
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(overlayModel.statusPillPhase == .dictating(handsFreeStopHint: "tap fn to stop"))
        #expect(overlayModel.heardText == "hello there", "becoming hands-free keeps the take's words")

        companionEventBus.emit(.turnFinished)
        companionEventBus.emit(.allGuidanceDismissed)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(overlayModel.statusPillPhase == .dictating(handsFreeStopHint: "tap fn to stop"),
                "an Elf's turn ending doesn't take the pill from a take")

        companionEventBus.emit(.dictationWorking(label: "typing"))
        companionEventBus.emit(.dictationFinished(resultMessage: "typed into Notes"))
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(overlayModel.statusPillPhase == .hint("typed into Notes"))
        #expect(overlayModel.heardText.isEmpty)
    }

    @Test func pushToTalkSaysTranscribingUntilTheWordsAreIn() async {
        let companionEventBus = CompanionEventBus()
        let overlayModel = ScreenGuidanceOverlayModel(
            eventBus: companionEventBus,
            audioPowerLevelPublisher: Just(CGFloat(0)).eraseToAnyPublisher(),
            scheduleDelayedAction: { _, _ in Task {} }
        )
        companionEventBus.emit(.listeningStarted)
        companionEventBus.emit(.processingStarted)
        companionEventBus.emit(.transcribingStarted)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(overlayModel.statusPillPhase == .transcribing,
                "a long upload's wait says what it is, not \"thinking\"")

        companionEventBus.emit(.processingStarted)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(overlayModel.statusPillPhase == .thinking, "once the words are in, the Elf is thinking")
    }

    @Test func pushToTalksTranscribingNeverTakesTheDictationPill() async {
        let companionEventBus = CompanionEventBus()
        let overlayModel = ScreenGuidanceOverlayModel(
            eventBus: companionEventBus,
            audioPowerLevelPublisher: Just(CGFloat(0)).eraseToAnyPublisher(),
            scheduleDelayedAction: { _, _ in Task {} }
        )
        companionEventBus.emit(.dictationListening(handsFreeStopHint: nil))
        companionEventBus.emit(.transcribingStarted)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(overlayModel.statusPillPhase == .dictating(handsFreeStopHint: nil))
    }

    @Test func aTakeWithNoTargetStillGetsItsActionLogEntry() {
        let entryDate = Date(timeIntervalSince1970: 1_000)
        let entry = DictationActionLogEntry.make(
            insertionOutcome: .refused(.noTextField),
            textToInsert: "hello there",
            target: nil,
            wasTakeDiscarded: false,
            date: entryDate
        )
        #expect(entry.actionKind == "dictate")
        #expect(entry.actionSummary == "dictated 11 characters, not typed")
        #expect(entry.outcome == .handedToUser)
        #expect(entry.targetApplicationBundleIdentifier == nil)
        #expect(entry.date == entryDate)
        #expect(!entry.actionSummary.contains("hello"), "never the words")
    }

    @Test func aTypedTakesEntrySaysHowItWentIn() {
        let target = DictationTarget(
            processIdentifier: 42,
            bundleIdentifier: "com.apple.Notes",
            applicationName: "Notes",
            isElfhubItself: false,
            focusedTextFieldContext: nil
        )
        let entry = DictationActionLogEntry.make(
            insertionOutcome: .inserted(method: .typeCharacters, insertedText: " hi"),
            textToInsert: "hi",
            target: target,
            wasTakeDiscarded: false,
            date: Date()
        )
        #expect(entry.actionSummary == "dictated 3 characters (typed)")
        #expect(entry.outcome == .performed)
        #expect(entry.targetApplicationBundleIdentifier == "com.apple.Notes")
    }

    @Test func aTakeTypedAsItWasSaidIsStillOneEntry() {
        let typedEntry = DictationActionLogEntry.make(
            insertionOutcome: .typedAsYouSpoke(textInField: " Hello there, how are you?"),
            textToInsert: "Hello there, how are you?",
            target: nil,
            wasTakeDiscarded: false,
            date: Date()
        )
        #expect(typedEntry.actionSummary == "dictated 26 characters (as you spoke)")
        #expect(typedEntry.outcome == .performed)

        let stoppedEntry = DictationActionLogEntry.make(
            insertionOutcome: .partlyTypedAsYouSpoke(typedText: " Hello there", stopReason: .movedAway),
            textToInsert: "Hello there how are you",
            target: nil,
            wasTakeDiscarded: false,
            date: Date()
        )
        #expect(stoppedEntry.actionSummary == "dictated 23 characters, 12 typed as you spoke, the rest not typed")
        #expect(stoppedEntry.outcome == .handedToUser)
        #expect(!stoppedEntry.actionSummary.contains("Hello"), "never the words")
    }

    @Test func heardTextIsOnlyShownWhileListening() async {
        let companionEventBus = CompanionEventBus()
        let overlayModel = ScreenGuidanceOverlayModel(
            eventBus: companionEventBus,
            audioPowerLevelPublisher: Just(CGFloat(0)).eraseToAnyPublisher(),
            scheduleDelayedAction: { _, _ in Task {} }
        )
        companionEventBus.emit(.heardTextUpdated("stray words"))
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(overlayModel.heardText.isEmpty)

        companionEventBus.emit(.listeningStarted)
        companionEventBus.emit(.heardTextUpdated("open the"))
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(overlayModel.heardText == "open the")

        companionEventBus.emit(.processingStarted)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(overlayModel.heardText.isEmpty, "thinking clears it")
    }
}
