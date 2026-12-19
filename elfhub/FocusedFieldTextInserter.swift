//
//  FocusedFieldTextInserter.swift
//  elfhub
//
//  Puts a Dictate take's words into the field the user is in. This is the
//  one place elfhub types into another app outside ScreenActionCoordinator's
//  consent gate, and it can, because the words are the user's own, typed
//  where the user is, started only by the user's own key (see the
//  Dictation rule in AGENTS.md). The hard lines stay:
//   - never into a password field, under Secure Event Input, into a
//     privacy-blocked app (owning the field or in front), or with the
//     screen locked;
//   - only into the app that was in front when the take began;
//   - never a Return or Tab key: a dictated line break must never send a
//     chat message. The only other key is ⌘V, when the user turned Paste on.
//  Private websites are allowed for typing: nothing on the screen is seen,
//  and nothing is read from them (DictationPrivacyGate).
//
//  The ladder (`DictationInsertionPlanner`, pure and tested):
//   1. elfhub's own window (onboarding's try-it box, the chat input): the
//      focused text view, directly — never Accessibility on our own process.
//   2. Accessibility insert into a native text field, checked to have
//      changed the value.
//   3. Paste (if on), checked by something reading the clipboard. Once ⌘V
//      was pressed, nothing else is tried, read or not.
//   4. Typing the characters, line breaks as spaces.
//

import AppKit
import Carbon
import Foundation

// MARK: - The plan (pure)

/// Everything the insert ladder decides on, read at the moment of inserting.
struct DictationInsertionCircumstances: Equatable {
    var isTargetElfhubItself: Bool
    /// The app in front now is still the one the take started in.
    var isTargetApplicationStillFrontmost: Bool
    var isSecureEventInputEnabled: Bool
    var isScreenLockedOrAway: Bool
    var isTargetApplicationPrivacyBlocked: Bool
    var focusedElementRole: String?
    var isFocusedElementSecure: Bool
    var isFocusedElementInsideWebContent: Bool
    var isSelectedTextRangeSettable: Bool
    var isPasteFallbackEnabled: Bool
    /// A modifier key (fn, ctrl, option, shift, command) is down, read after
    /// the wait: typed keys and ⌘V go only while none is.
    var areModifierKeysHeld: Bool
}

enum DictationInsertionMethod: Equatable {
    case insertIntoElfhubTextView
    case accessibilityInsert
    case paste
    case typeCharacters
}

enum DictationInsertionRefusal: Equatable {
    case nothingToInsert
    case screenLockedOrAway
    case targetApplicationNoLongerInFront
    case secureEventInput
    case passwordField
    case privacyBlockedApplication
    case noTextField
    /// A modifier key was still down after the wait, so no keys were pressed.
    case modifierKeysHeld
    /// Secure Event Input turned on while the characters were being typed.
    case secureEventInputStoppedTyping
    /// A modifier key went down while the characters were being typed.
    case modifierKeyHeldWhileTyping

    /// The pill's words (Paste off); the text then waits in the menu bar panel.
    var userFacingExplanation: String {
        userFacingExplanation(isPasteFallbackEnabled: false)
    }

    /// The pill's words; "turn on Paste" is only suggested while it is off.
    func userFacingExplanation(isPasteFallbackEnabled: Bool) -> String {
        switch self {
        case .nothingToInsert:
            return String(
                localized: "Didn't catch any words.",
                comment: "Status pill when a dictation take had no words."
            )
        case .screenLockedOrAway:
            return String(
                localized: "The screen is locked, so nothing was typed.",
                comment: "Status pill when a dictation take couldn't be typed."
            )
        case .targetApplicationNoLongerInFront:
            return String(
                localized: "You switched apps, so it wasn't typed. Copy it from the menu bar.",
                comment: "Status pill when a dictation take couldn't be typed."
            )
        case .secureEventInput:
            return String(
                localized: "Secure typing is on, so it wasn't typed. Copy it from the menu bar.",
                comment: "Status pill when a dictation take couldn't be typed."
            )
        case .passwordField:
            return String(
                localized: "That's a password field, so it wasn't typed.",
                comment: "Status pill when a dictation take couldn't be typed."
            )
        case .privacyBlockedApplication:
            return String(
                localized: "That app is private, so it wasn't typed. Copy it from the menu bar.",
                comment: "Status pill when a dictation take couldn't be typed."
            )
        case .noTextField:
            return isPasteFallbackEnabled
                ? String(
                    localized: "Couldn't find a text field here. Copy it from the menu bar.",
                    comment: "Status pill when dictation found no text field (Paste on)."
                )
                : String(
                    localized: "Couldn't find a text field here. Copy it from the menu bar, or turn on Paste in Settings.",
                    comment: "Status pill when dictation found no text field (Paste off)."
                )
        case .modifierKeysHeld:
            return String(
                localized: "A key is still held, so it wasn't typed. Copy it from the menu bar.",
                comment: "Status pill when a dictation take couldn't be typed."
            )
        case .secureEventInputStoppedTyping:
            return String(
                localized: "Secure typing turned on, so typing stopped. Copy it from the menu bar.",
                comment: "Status pill when dictation typing stopped partway."
            )
        case .modifierKeyHeldWhileTyping:
            return String(
                localized: "Typing stopped: a key was held. Copy it from the menu bar.",
                comment: "Status pill when dictation typing stopped partway."
            )
        }
    }
}

enum DictationInsertionPlan: Equatable {
    case refuse(DictationInsertionRefusal)
    case tryInOrder([DictationInsertionMethod])
}

enum DictationInsertionPlanner {
    /// Roles that take inserted text in one step.
    static let accessibilityInsertionRoles = AccessibilityElementActions.textInsertionRoles
    /// Roles that take typed text (the insertion roles plus search fields).
    static let typingRoles = accessibilityInsertionRoles.union(["AXSearchField"])

    static func plan(text: String, circumstances: DictationInsertionCircumstances) -> DictationInsertionPlan {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .refuse(.nothingToInsert) }
        guard !circumstances.isScreenLockedOrAway else { return .refuse(.screenLockedOrAway) }
        guard circumstances.isTargetApplicationStillFrontmost else { return .refuse(.targetApplicationNoLongerInFront) }
        guard !circumstances.isSecureEventInputEnabled else { return .refuse(.secureEventInput) }
        if circumstances.isTargetElfhubItself {
            return .tryInOrder([.insertIntoElfhubTextView])
        }
        guard !circumstances.isFocusedElementSecure else { return .refuse(.passwordField) }
        guard !circumstances.isTargetApplicationPrivacyBlocked else { return .refuse(.privacyBlockedApplication) }

        let focusedElementRole = circumstances.focusedElementRole ?? ""
        let takesText = typingRoles.contains(focusedElementRole) || circumstances.isSelectedTextRangeSettable

        guard takesText else {
            // Typing letters into something that isn't a text field can
            // trigger an app's single-key shortcuts (Gmail's "e" archives);
            // a paste can't.
            return circumstances.isPasteFallbackEnabled ? .tryInOrder([.paste]) : .refuse(.noTextField)
        }

        var methods: [DictationInsertionMethod] = []
        if accessibilityInsertionRoles.contains(focusedElementRole) && !circumstances.isFocusedElementInsideWebContent {
            methods.append(.accessibilityInsert)
        }
        if circumstances.isPasteFallbackEnabled {
            methods.append(.paste)
        }
        methods.append(.typeCharacters)
        return .tryInOrder(methods)
    }

    /// What the typing path types: line breaks and tabs become spaces, so no
    /// Return or Tab key is ever pressed.
    static func textForTyping(_ text: String) -> String {
        var typedText = ""
        for character in text {
            if character.isNewline || character == "\t" {
                if !typedText.hasSuffix(" ") { typedText.append(" ") }
            } else {
                typedText.append(character)
            }
        }
        return typedText
    }
}

// MARK: - Spacing (pure)

enum DictationSpacing {
    /// What goes before the dictated words so they don't run into the text
    /// before the caret: a space after a letter, digit or punctuation;
    /// nothing at the start, or after a space or line break. When the text
    /// before the caret isn't known (nil), a space only if elfhub's own last
    /// dictation into this field ended without one.
    static func leadingSeparator(
        textBeforeCaret: String?,
        lastTextInsertedIntoSameField: String?
    ) -> String {
        if let textBeforeCaret {
            guard let characterBeforeCaret = textBeforeCaret.last else { return "" }
            if characterBeforeCaret.isWhitespace || characterBeforeCaret.isNewline { return "" }
            // An opening bracket or quote wants the word right after it.
            if "([{\"'“‘«".contains(characterBeforeCaret) { return "" }
            return " "
        }
        guard let lastTextInsertedIntoSameField, let lastCharacter = lastTextInsertedIntoSameField.last else { return "" }
        return lastCharacter.isWhitespace ? "" : " "
    }
}

// MARK: - Where a take is typed

/// The app and field a take started in.
struct DictationTarget: Equatable {
    let processIdentifier: pid_t
    let bundleIdentifier: String?
    let applicationName: String?
    let isElfhubItself: Bool
    /// The field when the take began (nil in elfhub, or nothing focused).
    let focusedTextFieldContext: FocusedTextFieldContext?

    /// The app in front now and its focused field.
    @MainActor
    static func captureFrontmost(maximumCharactersBeforeCaret: Int) async -> DictationTarget? {
        guard let frontmostApplication = NSWorkspace.shared.frontmostApplication else { return nil }
        let isElfhubItself = frontmostApplication.processIdentifier == ProcessInfo.processInfo.processIdentifier
        let focusedTextFieldContext = isElfhubItself
            ? nil
            : await AccessibilityElementLocator.focusedTextFieldContext(maximumCharactersBeforeCaret: maximumCharactersBeforeCaret)
        return DictationTarget(
            processIdentifier: frontmostApplication.processIdentifier,
            bundleIdentifier: frontmostApplication.bundleIdentifier,
            applicationName: frontmostApplication.localizedName,
            isElfhubItself: isElfhubItself,
            focusedTextFieldContext: focusedTextFieldContext
        )
    }

    /// Up to 50 characters before the caret in elfhub's own focused text
    /// view (no Accessibility needed in our own process).
    @MainActor
    static func textBeforeCaretInElfhubTextView(maximumCharacterCount: Int) -> String? {
        guard let focusedTextView = NSApp.keyWindow?.firstResponder as? NSTextView else { return nil }
        let caretLocation = focusedTextView.selectedRange().location
        guard caretLocation != NSNotFound else { return nil }
        let wholeText = focusedTextView.string as NSString
        guard caretLocation <= wholeText.length else { return nil }
        let startLocation = max(0, caretLocation - maximumCharacterCount)
        return wholeText.substring(with: NSRange(location: startLocation, length: caretLocation - startLocation))
    }
}

// MARK: - Inserting

enum DictationInsertionOutcome: Equatable {
    /// `insertedText` includes the space put before it, if any.
    case inserted(method: DictationInsertionMethod, insertedText: String)
    case refused(DictationInsertionRefusal)
    /// Every method was tried and none worked (or typing was stopped).
    case failed
    /// ⌘V was pressed and the app hadn't read the paste by the deadline: it
    /// may still paste, and the words wait in the menu bar for Copy.
    case pastePressedButUnread
    /// Typed as it was said (Type as I speak); `textInField` is everything
    /// the take put in the field.
    case typedAsYouSpoke(textInField: String)
    /// Part was typed as it was said, then typing stopped; the whole take
    /// waits in the menu bar for Copy.
    case partlyTypedAsYouSpoke(typedText: String, stopReason: LiveTypingStopReason)
}

extension DictationInsertionOutcome {
    /// The pill's words after a ⌘V the app hasn't read yet.
    static let unreadPastePillMessage = String(
        localized: "It may still paste. If it doesn't, copy it from the menu bar.",
        comment: "Status pill after a dictation paste the app has not read yet."
    )
}

/// How one method of the ladder went.
enum DictationInsertionAttempt: Equatable {
    case inserted
    /// Nothing went in and nothing is left waiting: the next method may try.
    case notInserted
    /// ⌘V was pressed and the app hadn't read the paste by the deadline. It
    /// may still handle the ⌘V late, so nothing else is tried: typing now
    /// could put the words in twice.
    case pastePressedButUnread
}

@MainActor
enum FocusedFieldTextInserter {
    static let maximumCharactersBeforeCaret = 50

    /// Puts `text` into the target's focused field, by the first method of
    /// the plan that works, with a space before it when it would otherwise
    /// run into the text before the caret. `shouldContinue` is checked
    /// between typed characters (Esc, or the user moved to another app).
    /// `onElementTypedInto` is told the element the words went into: the
    /// focused one of the read made last before the words went in.
    static func insert(
        _ text: String,
        into target: DictationTarget,
        lastTextInsertedIntoSameField: String?,
        isPasteFallbackEnabled: Bool,
        shouldContinue: @escaping () -> Bool,
        onElementTypedInto: (AccessibilityElementReference) -> Void = { _ in }
    ) async -> DictationInsertionOutcome {
        let currentFocusedTextFieldContext = target.isElfhubItself
            ? nil
            : await AccessibilityElementLocator.focusedTextFieldContext(maximumCharactersBeforeCaret: maximumCharactersBeforeCaret)
        let frontmostApplication = NSWorkspace.shared.frontmostApplication
        let focusedElementFacts = currentFocusedTextFieldContext?.elementFacts
        // Nothing from a privacy-blocked app or a private website sets the
        // spacing either; the last take's words do instead.
        let mayReadFocusedField = DictationPrivacyGate.mayReadField(
            focusedElementFacts: focusedElementFacts,
            frontmostBundleIdentifier: frontmostApplication?.bundleIdentifier
        )
        let textBeforeCaret = target.isElfhubItself
            ? DictationTarget.textBeforeCaretInElfhubTextView(maximumCharacterCount: maximumCharactersBeforeCaret)
            : (mayReadFocusedField ? currentFocusedTextFieldContext?.textBeforeCaret : nil)
        let textWithSpacing = DictationSpacing.leadingSeparator(
            textBeforeCaret: textBeforeCaret,
            lastTextInsertedIntoSameField: lastTextInsertedIntoSameField
        ) + text
        let circumstances = insertionCircumstances(
            target: target,
            focusedTextFieldContext: currentFocusedTextFieldContext,
            frontmostApplication: frontmostApplication,
            isPasteFallbackEnabled: isPasteFallbackEnabled
        )

        var elementReadMostRecently = currentFocusedTextFieldContext?.elementReference
        var didModifierStopTyping = false
        switch DictationInsertionPlanner.plan(text: text, circumstances: circumstances) {
        case let .refuse(refusal):
            return .refused(refusal)
        case let .tryInOrder(methods):
            let insertionOutcome = await insertByTheFirstMethodThatWorks(
                methods,
                insertedText: textWithSpacing,
                attempt: { method in
                    await perform(
                        method,
                        text: textWithSpacing,
                        target: target,
                        shouldContinue: shouldContinue,
                        onModifierKeyHeld: { didModifierStopTyping = true }
                    )
                },
                shouldContinue: shouldContinue,
                isSecureEventInputEnabled: { IsSecureEventInputEnabled() },
                didModifierStopTyping: { didModifierStopTyping },
                refusalRightBeforeKeys: { method in
                    await refusalRightBeforeKeys(
                        method: method,
                        text: text,
                        waitForModifierKeysToBeReleased: { await waitForModifierKeysToBeReleased() },
                        readCircumstances: {
                            let freshFocusedTextFieldContext = await AccessibilityElementLocator.focusedTextFieldContext(
                                maximumCharactersBeforeCaret: maximumCharactersBeforeCaret
                            )
                            elementReadMostRecently = freshFocusedTextFieldContext?.elementReference
                            return insertionCircumstances(
                                target: target,
                                focusedTextFieldContext: freshFocusedTextFieldContext,
                                frontmostApplication: NSWorkspace.shared.frontmostApplication,
                                isPasteFallbackEnabled: isPasteFallbackEnabled
                            )
                        }
                    )
                }
            )
            if case .inserted = insertionOutcome, let elementReadMostRecently {
                onElementTypedInto(elementReadMostRecently)
            }
            return insertionOutcome
        }
    }

    /// What the insert ladder decides on, read now. Also used right before
    /// typing, so both reads judge the same things.
    private static func insertionCircumstances(
        target: DictationTarget,
        focusedTextFieldContext: FocusedTextFieldContext?,
        frontmostApplication: NSRunningApplication?,
        isPasteFallbackEnabled: Bool
    ) -> DictationInsertionCircumstances {
        let focusedElementFacts = focusedTextFieldContext?.elementFacts
        return DictationInsertionCircumstances(
            isTargetElfhubItself: target.isElfhubItself,
            isTargetApplicationStillFrontmost: frontmostApplication?.processIdentifier == target.processIdentifier,
            isSecureEventInputEnabled: IsSecureEventInputEnabled(),
            isScreenLockedOrAway: ComputerUseWakeGuards.forThisProcess().currentSessionUnavailability() != nil,
            // The field's owner counts too: a panel over another app has
            // the focus while that app stays in front.
            isTargetApplicationPrivacyBlocked: DictationPrivacyGate.isPrivacyBlockedApplication(
                focusedElementFacts: focusedElementFacts,
                frontmostBundleIdentifier: frontmostApplication?.bundleIdentifier
            ),
            focusedElementRole: focusedElementFacts?.role,
            isFocusedElementSecure: focusedElementFacts?.isSecureTextField ?? false,
            isFocusedElementInsideWebContent: focusedElementFacts?.isInsideWebContent ?? false,
            isSelectedTextRangeSettable: focusedTextFieldContext?.isSelectedTextRangeSettable ?? false,
            isPasteFallbackEnabled: isPasteFallbackEnabled,
            // Read with the rest, after the wait: this is what the keys go on.
            areModifierKeysHeld: FocusedFieldLiveTyper.areModifierKeysHeld()
        )
    }

    /// Whether the typed characters go on, asked before each one.
    static func shouldContinueTyping(
        whileTakeContinues: @escaping () -> Bool,
        isTargetApplicationStillFrontmost: @escaping () -> Bool,
        areModifierKeysHeld: @escaping () -> Bool,
        onModifierKeyHeld: @escaping () -> Void = {}
    ) -> () -> Bool {
        // A modifier pressed after the first letters would turn the rest into
        // shortcuts (⌘W, ⌘Q), so typing stops between characters. The stop
        // is reported (not re-read after typing returns), so a quick tap that
        // is already up still gets its pill.
        {
            guard whileTakeContinues(), isTargetApplicationStillFrontmost() else { return false }
            if areModifierKeysHeld() {
                onModifierKeyHeld()
                return false
            }
            return true
        }
    }

    /// The hard lines judged again on a fresh read, right before keys are
    /// pressed (typed characters, or ⌘V): the plan's own refusals, so the
    /// pill says the same things, and a plan that no longer holds `method`.
    static func refusalRightBeforeKeys(
        method: DictationInsertionMethod,
        text: String,
        circumstances: DictationInsertionCircumstances
    ) -> DictationInsertionRefusal? {
        switch DictationInsertionPlanner.plan(text: text, circumstances: circumstances) {
        case let .refuse(refusal):
            return refusal
        case let .tryInOrder(methods):
            // A fresh read that no longer plans this method (an unreadable or
            // non-text field plans paste only) fails closed, whatever the
            // Paste setting: no keys into something the planner wouldn't type into.
            guard methods.contains(method) else { return .noTextField }
            // Typed keys and ⌘V go only while no modifier key is held: with
            // one down they would be shortcuts in the app. Said after the
            // hard lines, so those pills win.
            let pressesKeys = method == .typeCharacters || method == .paste
            return pressesKeys && circumstances.areModifierKeysHeld ? .modifierKeysHeld : nil
        }
    }

    /// The same, after the Dictate key's modifiers are waited out (typing and
    /// ⌘V), so what changed during the wait is seen, and a modifier still
    /// down after it refuses (the fresh read carries it).
    static func refusalRightBeforeKeys(
        method: DictationInsertionMethod,
        text: String,
        waitForModifierKeysToBeReleased: () async -> Void,
        readCircumstances: () async -> DictationInsertionCircumstances
    ) async -> DictationInsertionRefusal? {
        if method == .typeCharacters || method == .paste { await waitForModifierKeysToBeReleased() }
        return refusalRightBeforeKeys(method: method, text: text, circumstances: await readCircumstances())
    }

    /// Tries the plan's methods in order until one puts the words in. A
    /// pressed ⌘V the app hasn't read ends the ladder (the words wait in the
    /// menu bar for Copy): the app may still paste them late.
    static func insertByTheFirstMethodThatWorks(
        _ methods: [DictationInsertionMethod],
        insertedText: String,
        attempt: (DictationInsertionMethod) async -> DictationInsertionAttempt,
        shouldContinue: () -> Bool,
        isSecureEventInputEnabled: () -> Bool = { false },
        didModifierStopTyping: () -> Bool = { false },
        refusalRightBeforeKeys: (DictationInsertionMethod) async -> DictationInsertionRefusal? = { _ in nil }
    ) async -> DictationInsertionOutcome {
        for method in methods {
            if method == .typeCharacters || method == .paste, let refusal = await refusalRightBeforeKeys(method) {
                // A held modifier stops only ⌘V: the ladder goes on to typing
                // (which waits and judges again), and ends here when paste is last.
                if method == .paste, refusal == .modifierKeysHeld, method != methods.last { continue }
                return .refused(refusal)
            }
            switch await attempt(method) {
            case .inserted:
                return .inserted(method: method, insertedText: insertedText)
            case .pastePressedButUnread:
                return .pastePressedButUnread
            case .notInserted:
                // Typing that stopped between characters because a modifier went down.
                if method == .typeCharacters, shouldContinue(), didModifierStopTyping() {
                    return .refused(.modifierKeyHeldWhileTyping)
                }
                guard shouldContinue() else {
                    // Secure Event Input stops the typing too: a hard line, said as one.
                    // Typed characters already started, so for them it says typing stopped.
                    guard isSecureEventInputEnabled() else { return .failed }
                    return .refused(method == .typeCharacters ? .secureEventInputStoppedTyping : .secureEventInput)
                }
            }
        }
        return .failed
    }

    private static func perform(
        _ method: DictationInsertionMethod,
        text: String,
        target: DictationTarget,
        shouldContinue: @escaping () -> Bool,
        onModifierKeyHeld: @escaping () -> Void
    ) async -> DictationInsertionAttempt {
        switch method {
        case .insertIntoElfhubTextView:
            return insertIntoElfhubTextView(text) ? .inserted : .notInserted
        case .accessibilityInsert:
            return await AccessibilityElementActions.insertTextIntoFocusedElement(text) ? .inserted : .notInserted
        case .paste:
            switch await ClipboardPasteInserter.shared.paste(text) {
            case .pasted:
                return .inserted
            case .commandVNotPressed:
                return .notInserted
            case .commandVPressedButUnread:
                return .pastePressedButUnread
            }
        case .typeCharacters:
            // The modifiers were waited out by the check right before the keys.
            let didTypeEverything = await ScreenActionSynthesizer.typeText(
                DictationInsertionPlanner.textForTyping(text),
                shouldContinue: shouldContinueTyping(
                    whileTakeContinues: shouldContinue,
                    isTargetApplicationStillFrontmost: {
                        NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier
                    },
                    areModifierKeysHeld: { FocusedFieldLiveTyper.areModifierKeysHeld() },
                    onModifierKeyHeld: onModifierKeyHeld
                )
            )
            return didTypeEverything ? .inserted : .notInserted
        }
    }

    /// elfhub's own focused text view (a SwiftUI text field or editor is
    /// backed by one). Never a secure field: those turn on Secure Event
    /// Input, which was refused before this.
    private static func insertIntoElfhubTextView(_ text: String) -> Bool {
        guard let focusedTextView = NSApp.keyWindow?.firstResponder as? NSTextView, focusedTextView.isEditable else {
            return false
        }
        focusedTextView.insertText(text, replacementRange: focusedTextView.selectedRange())
        return true
    }

    /// The user may still be letting go of the Dictate key's modifiers;
    /// typed letters or ⌘V with a modifier held could become shortcuts in
    /// some apps. Waits up to half a second; the read after it
    /// (`areModifierKeysHeld`) says whether one is still down, and then
    /// no keys go.
    private static func waitForModifierKeysToBeReleased() async {
        for _ in 0..<25 {
            if !FocusedFieldLiveTyper.areModifierKeysHeld() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
