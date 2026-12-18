//
//  FocusedFieldTextInserterTests.swift
//  elfhubTests
//
//  Where a Dictate take's words may go and how: the hard lines (password
//  fields, secure input, private apps, a locked screen, another app in
//  front), elfhub's own window, the insert → paste → type order, line breaks
//  never becoming Return, what's read from the field (never from a private
//  app or website, judged by the field's owner too), spacing against the
//  text before the caret, the paste fallback's clipboard timing, and the
//  pill's dictation states.
//

import AppKit
import ApplicationServices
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
            isPasteFallbackEnabled: isPasteFallbackEnabled,
            areModifierKeysHeld: false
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
        // Typed into (the words are the user's own and nothing on the screen
        // is seen), but nothing is read from them.
        let bankPageTarget = dictationTarget(frontmostBundleIdentifier: "com.google.Chrome", webPageHost: "secure.chase.com")
        let bankPageFieldFacts = bankPageTarget.focusedTextFieldContext?.elementFacts
        let isPrivacyBlocked = DictationPrivacyGate.isPrivacyBlockedApplication(
            focusedElementFacts: bankPageFieldFacts,
            frontmostBundleIdentifier: "com.google.Chrome"
        )
        #expect(!isPrivacyBlocked)
        let plan = DictationInsertionPlanner.plan(
            text: "hello",
            circumstances: circumstances(isTargetApplicationPrivacyBlocked: isPrivacyBlocked, isFocusedElementInsideWebContent: true)
        )
        #expect(plan == .tryInOrder([.typeCharacters]))

        #expect(DictationPrivacyGate.textBeforeSpeech(for: bankPageTarget) == nil)
        #expect(!DictationPrivacyGate.mayReadField(focusedElementFacts: bankPageFieldFacts, frontmostBundleIdentifier: "com.google.Chrome"),
                "not even for spacing")
        let correctionWatcher = DictationCorrectionWatcher()
        correctionWatcher.startWatching(insertedText: "hello", target: bankPageTarget, typedElementReference: typedFieldReference)
        #expect(!correctionWatcher.isWatching, "Learn from my corrections doesn't read it either")
    }

    // MARK: What's read, judged by the field's owner

    /// A take's target: `frontmostBundleIdentifier` was in front, and its
    /// focused field — "Dear Sam," before the caret — belongs to
    /// `focusedFieldOwnerBundleIdentifier` (the app in front when nil), on
    /// the page at `webPageHost` when it has one.
    /// A handle only; no Accessibility call is made on it.
    private let typedFieldReference = AccessibilityElementReference(element: AXUIElementCreateApplication(4_242))

    private func dictationTarget(
        frontmostBundleIdentifier: String = "com.apple.Notes",
        focusedFieldOwnerBundleIdentifier: String? = nil,
        webPageHost: String? = nil,
        isInsideWebContent: Bool = false
    ) -> DictationTarget {
        let focusedElementFacts = AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: nil,
            role: "AXTextArea",
            subrole: nil,
            title: nil,
            isSecureTextField: false,
            isDefaultButton: false,
            owningApplicationBundleIdentifier: focusedFieldOwnerBundleIdentifier ?? frontmostBundleIdentifier,
            webPageHost: webPageHost,
            isInsideWebContent: isInsideWebContent || webPageHost != nil
        )
        return DictationTarget(
            processIdentifier: 42,
            bundleIdentifier: frontmostBundleIdentifier,
            applicationName: nil,
            isElfhubItself: false,
            focusedTextFieldContext: FocusedTextFieldContext(
                elementFacts: focusedElementFacts,
                isSelectedTextRangeSettable: true,
                textBeforeCaret: "Dear Sam,",
                elementReference: nil
            )
        )
    }

    @Test func thePrivacyGateJudgesTheFieldsOwnerTheAppInFrontAndThePage() {
        let gateCases: [(
            name: String,
            focusedElementOwnerBundleIdentifier: String?,
            frontmostBundleIdentifier: String?,
            browserPageHost: String?,
            isBrowserFrontmost: Bool,
            isPrivateWebsiteGuardEnabled: Bool,
            mayReadOrType: Bool
        )] = [
            ("an ordinary app", "com.apple.Notes", "com.apple.Notes", nil, false, true, true),
            ("the field's owner blocked, the app in front allowed", "com.1password.1password", "com.apple.Notes", nil, false, true, false),
            ("the app in front blocked, the field's owner allowed", "com.apple.Notes", "com.1password.1password", nil, false, true, false),
            ("a private website", "com.google.Chrome", "com.google.Chrome", "secure.chase.com", true, true, false),
            ("an ordinary website", "com.google.Chrome", "com.google.Chrome", "mail.google.com", true, true, true),
            ("a browser in front whose page host can't be read", "com.google.Chrome", "com.google.Chrome", nil, true, true, false),
            ("an app that isn't a browser, with no page host", "com.tinyspeck.slackmacgap", "com.tinyspeck.slackmacgap", nil, false, true, true),
            ("an unreadable page host with Keep private websites private off", "com.google.Chrome", "com.google.Chrome", nil, true, false, true),
            ("a private website with Keep private websites private off", "com.google.Chrome", "com.google.Chrome", "secure.chase.com", true, false, true),
            ("a blocked app with Keep private websites private off", "com.1password.1password", "com.apple.Notes", nil, false, false, false),
        ]
        for gateCase in gateCases {
            let mayReadOrType = DictationPrivacyGate.mayReadOrType(
                focusedElementOwnerBundleIdentifier: gateCase.focusedElementOwnerBundleIdentifier,
                frontmostBundleIdentifier: gateCase.frontmostBundleIdentifier,
                browserPageHost: gateCase.browserPageHost,
                isBrowserFrontmost: gateCase.isBrowserFrontmost,
                isPrivateWebsiteGuardEnabled: gateCase.isPrivateWebsiteGuardEnabled
            )
            #expect(mayReadOrType == gateCase.mayReadOrType, "\(gateCase.name)")
        }
    }

    @Test func noTextBeforeTheCaretIsSentFromABlockedApp() {
        #expect(DictationPrivacyGate.textBeforeSpeech(for: dictationTarget()) == "Dear Sam,",
                "an ordinary app's text goes with the take's audio")
        #expect(DictationPrivacyGate.textBeforeSpeech(for: dictationTarget(frontmostBundleIdentifier: "com.1password.1password")) == nil)
    }

    @Test func noTextBeforeTheCaretIsSentFromAPrivateWebsite() {
        let webmailTarget = dictationTarget(frontmostBundleIdentifier: "com.google.Chrome", webPageHost: "mail.google.com")
        #expect(DictationPrivacyGate.textBeforeSpeech(for: webmailTarget) == "Dear Sam,", "an ordinary website's text goes with the audio")
        let bankPageTarget = dictationTarget(frontmostBundleIdentifier: "com.google.Chrome", webPageHost: "secure.chase.com")
        #expect(DictationPrivacyGate.textBeforeSpeech(for: bankPageTarget) == nil)
        let unknownPageTarget = dictationTarget(frontmostBundleIdentifier: "com.google.Chrome", webPageHost: nil, isInsideWebContent: true)
        #expect(DictationPrivacyGate.textBeforeSpeech(for: unknownPageTarget) == nil, "a page whose host can't be read may be private")
    }

    @Test func aPanelOverAnotherAppIsJudgedByTheFieldsOwner() {
        // 1Password's Quick Access over Notes: Notes stays in front while
        // the panel's field has the focus.
        let panelTarget = dictationTarget(
            frontmostBundleIdentifier: "com.apple.Notes",
            focusedFieldOwnerBundleIdentifier: "com.1password.1password"
        )
        #expect(DictationPrivacyGate.textBeforeSpeech(for: panelTarget) == nil)

        let isPrivacyBlocked = DictationPrivacyGate.isPrivacyBlockedApplication(
            focusedElementFacts: panelTarget.focusedTextFieldContext?.elementFacts,
            frontmostBundleIdentifier: "com.apple.Notes"
        )
        #expect(isPrivacyBlocked)
        #expect(DictationInsertionPlanner.plan(text: "hunter2", circumstances: circumstances(isTargetApplicationPrivacyBlocked: isPrivacyBlocked))
                == .refuse(.privacyBlockedApplication))

        let correctionWatcher = DictationCorrectionWatcher()
        correctionWatcher.startWatching(insertedText: "hunter2", target: panelTarget, typedElementReference: typedFieldReference)
        #expect(!correctionWatcher.isWatching)
        correctionWatcher.startWatching(insertedText: "hello", target: dictationTarget(), typedElementReference: typedFieldReference)
        #expect(correctionWatcher.isWatching, "Notes' own field is watched")
        correctionWatcher.stopWatching()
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

    @Test func thePasteHasASecondToBeReadAndTheClipboardComesBackAfterThreeSeconds() {
        #expect(ClipboardRestoreTiming.pasteReadDeadlineMilliseconds == 1_000)
        #expect(ClipboardRestoreTiming.promiseAnswersForMilliseconds == 3_000)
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

        companionEventBus.emit(.dictationListening(handsFreeStopHint: "Tap Fn to stop."))
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(overlayModel.statusPillPhase == .dictating(handsFreeStopHint: "Tap Fn to stop."))
        #expect(overlayModel.heardText == "hello there", "becoming hands-free keeps the take's words")

        companionEventBus.emit(.turnFinished)
        companionEventBus.emit(.allGuidanceDismissed)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(overlayModel.statusPillPhase == .dictating(handsFreeStopHint: "Tap Fn to stop."),
                "an Elf's turn ending doesn't take the pill from a take")

        companionEventBus.emit(.dictationWorking(label: "Typing…"))
        companionEventBus.emit(.dictationFinished(resultMessage: "Typed into Notes."))
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(overlayModel.statusPillPhase == .hint("Typed into Notes."))
        #expect(overlayModel.heardText.isEmpty)
    }

    @Test func thePillSpellsOutEachStateWithAnEllipsisAndAKeyAsTheBrandWritesIt() {
        #expect(CompanionStatusPillView.labelText(for: .listening) == "Listening…")
        #expect(CompanionStatusPillView.labelText(for: .thinking) == "Thinking…")
        #expect(CompanionStatusPillView.labelText(for: .transcribing) == "Transcribing…")
        #expect(CompanionStatusPillView.labelText(for: .dictating(handsFreeStopHint: nil)) == "Dictating…")
        #expect(CompanionStatusPillView.labelText(for: .dictating(handsFreeStopHint: "Tap Control + Option to stop."))
            == "Dictating… Tap Control + Option to stop.")
        #expect(CompanionStatusPillView.labelText(for: .dictationWorking("Cleaning up…")) == "Cleaning up…")
        #expect(CompanionStatusPillView.labelText(for: .hint("Typed into Notes.")) == "Typed into Notes.")
        // The Elf's acting pill lays its words out itself (a line and an Esc keycap); the hidden pill has none.
        #expect(CompanionStatusPillView.labelText(for: .acting(summary: "clicking Share")) == nil)
        #expect(CompanionStatusPillView.labelText(for: .hidden) == nil)
    }

    @Test func aPermissionThePillAsksForIsASentenceWithACapitalAndAFullStop() {
        // Push-to-talk that can't start says why in the pill (and a Dictate take's result).
        #expect(BuddyDictationManager.microphonePermissionRequiredMessage == "Microphone permission is required for push to talk.")
        #expect(BuddyDictationManager.speechRecognitionPermissionRequiredMessage
            == "Speech recognition permission is required for push to talk.")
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
        #expect(stoppedEntry.actionSummary == "dictated 23 characters, 12 typed as you spoke, typing stopped partway")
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
