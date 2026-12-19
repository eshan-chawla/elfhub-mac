//
//  DictationTypingLedger.swift
//  elfhub
//
//  Type as I speak (Settings › Controls › Dictate, "When to type"): a Dictate
//  take's words go into the field while the user is still talking. Only
//  words the speech service has committed (it won't change them any more)
//  are typed, never the live partials, and only what's new since the last
//  addition. The ledger remembers what was typed where, and before every
//  addition the field is read again: the same app and field must be in
//  front, with the caret right after the typed words and nothing selected.
//  Anything else — a click elsewhere, another app, a password field, Secure
//  Event Input, a locked screen — stops typing for the take, and the stop
//  holds at key-up with its own reason: nothing more is typed (the one
//  exception is earlier words the service revised, which go in by words).
//  A modifier going down mid-addition only pauses it (see below).
//
//  Keys: an Accessibility insert presses none, so it goes any time. Typed
//  characters are only sent while no modifier key is held (a held
//  ctrl + option, or fn, plus a typed letter could be an app's shortcut);
//  otherwise they wait for the next commit or for key-up. Line breaks are
//  typed as spaces, so Return is never pressed.
//
//  At key-up, with cleanup on, the typed words are replaced by the cleaned
//  text in one Accessibility step — only while they're exactly as typed
//  and the field takes such an insert (native, not a web page). Otherwise
//  the raw rest is added; after a failed swap, only if the field read again
//  still holds the words exactly as typed. Nothing is ever deleted with
//  Backspace.
//
//  Pure, so every rule is tested without Accessibility
//  (FocusedFieldLiveTyper does the reading and typing).
//

import Foundation

/// When a Dictate take's words go into the field.
enum DictationTypingTiming: String, CaseIterable, Identifiable {
    /// All at once when the take ends (the default; works with every
    /// speech service).
    case whenYouLetGo
    /// Committed words as they're said, the rest at the end.
    case asYouSpeak

    var id: String { rawValue }

    var displayText: String {
        switch self {
        case .whenYouLetGo: return String(localized: "When you let go",
            comment: "Dictation “When to type” option: type after the key is released.")
        case .asYouSpeak: return String(localized: "As you speak", comment: "Dictation “When to type” option: type while speaking.")
        }
    }

    /// As you speak needs a service that commits words during speech;
    /// others type when you let go.
    static func effectiveTiming(chosenTiming: DictationTypingTiming, canCommitTextWhileSpeaking: Bool) -> DictationTypingTiming {
        chosenTiming == .asYouSpeak && canCommitTextWhileSpeaking ? .asYouSpeak : .whenYouLetGo
    }
}

/// The field, read right before an addition.
struct LiveTypingCircumstances: Equatable {
    var isTargetApplicationStillFrontmost: Bool
    /// The focused element is the one the take started typing into.
    var isSameFocusedElement: Bool
    /// The caret, in UTF-16 units; nil when the app doesn't say.
    var caretLocation: Int?
    var selectionLength: Int
    var isSecureEventInputEnabled: Bool
    var isFocusedElementSecure: Bool
    var isScreenLockedOrAway: Bool
    var isTargetApplicationPrivacyBlocked: Bool
    /// A native text field outside web content: text can go in with one
    /// Accessibility insert.
    var takesAccessibilityInsert: Bool
    /// The element takes text at all (a text role, or a settable caret).
    var takesText: Bool
    /// A modifier key (fn, ctrl, option, shift, command) is down.
    var areModifierKeysHeld: Bool
    /// Up to 50 characters before the caret, for the first words' spacing.
    var textBeforeCaret: String?
}

enum LiveTypingStopReason: Equatable {
    case movedAway
    case fieldChanged
    case caretUnknown
    case secureInput
    case passwordField
    case screenLocked
    case privacyBlockedApplication
    case notATextField
    case revisedEarlierWords
    case insertFailed
    case modifierKeysHeld

    /// The pill's words when typing stopped and the rest couldn't go in.
    var userFacingExplanation: String {
        switch self {
        case .movedAway:
            return String(localized: "You switched apps, so typing stopped. The rest is in the menu bar.",
                comment: "Status pill when live typing stopped because the user switched apps.")
        case .fieldChanged, .revisedEarlierWords, .insertFailed:
            return String(localized: "The field changed, so typing stopped. The rest is in the menu bar.",
                comment: "Status pill when live typing stopped because the text field changed.")
        case .caretUnknown:
            return String(localized: "Couldn't follow the caret here. It's in the menu bar.",
                comment: "Status pill when live typing lost track of the caret.")
        case .secureInput:
            return DictationInsertionRefusal.secureEventInput.userFacingExplanation
        case .passwordField:
            return DictationInsertionRefusal.passwordField.userFacingExplanation
        case .screenLocked:
            return DictationInsertionRefusal.screenLockedOrAway.userFacingExplanation
        case .privacyBlockedApplication:
            return DictationInsertionRefusal.privacyBlockedApplication.userFacingExplanation
        case .notATextField:
            // Never "turn on Paste": the live typer doesn't paste the rest.
            return String(localized: "That's not a text field, so typing stopped. The rest is in the menu bar.",
                comment: "Status pill when live typing stopped outside a text field.")
        case .modifierKeysHeld:
            return String(localized: "A key is still held, so typing stopped. The rest is in the menu bar.",
                comment: "Status pill when live typing stopped because a key is held.")
        }
    }
}

enum LiveTypingMethod: Equatable {
    case accessibilityInsert
    case typeCharacters
}

enum LiveTypingStep: Equatable {
    case nothingNew
    /// Only typed keys would work, and a modifier key is held: wait.
    case holdBack
    case append(text: String, method: LiveTypingMethod)
    case stop(LiveTypingStopReason)
}

enum LiveTypingKeyUpPlan: Equatable {
    /// Everything said was already typed.
    case nothingLeft
    case appendRemainder(text: String, method: LiveTypingMethod)
    /// Swap the typed words (still exactly as typed) for the cleaned text.
    case replaceTypedSpan(range: NSRange, text: String)
    case cannotFinish(LiveTypingStopReason)
}

struct DictationTypingLedger: Equatable {
    /// Where the take's first words went in (UTF-16), once something was typed.
    private(set) var spanStartLocation: Int?
    /// Everything put into the field this take, as it went in (with the
    /// space before it, line breaks as spaces when typed).
    private(set) var typedText = ""
    /// The committed text those words came from.
    private(set) var committedTextTyped = ""
    private(set) var stopReason: LiveTypingStopReason?
    /// The last addition stopped partway (a modifier went down, or a stop):
    /// what is left of the take continues from the middle of it, so no
    /// space is put before it.
    private(set) var endsMidAddition = false

    var hasTypedAnything: Bool { !typedText.isEmpty }
    var isStopped: Bool { stopReason != nil }

    /// Where the caret should be if nobody touched the field.
    var expectedCaretLocation: Int? {
        spanStartLocation.map { $0 + typedText.utf16.count }
    }

    /// The typed words' place in the field.
    var typedSpanRange: NSRange? {
        spanStartLocation.map { NSRange(location: $0, length: typedText.utf16.count) }
    }

    mutating func stop(_ reason: LiveTypingStopReason) {
        if stopReason == nil { stopReason = reason }
    }

    mutating func recordAppend(_ appendedText: String, committedTextNowTyped: String, caretLocationBeforeAppend: Int) {
        if spanStartLocation == nil {
            spanStartLocation = caretLocationBeforeAppend
        }
        typedText += appendedText
        committedTextTyped = committedTextNowTyped
        endsMidAddition = false
    }

    /// An addition that stopped partway: records exactly the characters that
    /// went in (`typedPrefix`, the start of `addedText`), and the committed
    /// words they came from, so the rest of the take is never typed twice.
    mutating func recordPartialAppend(
        _ typedPrefix: String,
        addedText: String,
        committedTextNowTyped: String,
        caretLocationBeforeAppend: Int
    ) {
        guard !typedPrefix.isEmpty else { return }
        if spanStartLocation == nil {
            spanStartLocation = caretLocationBeforeAppend
        }
        // The addition starts with the space put before it, if any; the rest
        // of it is the committed words, from after those already typed.
        let separatorLength = addedText.prefix(while: { $0.isWhitespace }).count
        let wordCharactersTyped = max(0, typedPrefix.count - separatorLength)
        let committedPartNotYetTyped = String(committedTextNowTyped.dropFirst(committedTextTyped.count))
        let skippedWhitespaceLength = committedPartNotYetTyped.prefix(while: { $0.isWhitespace || $0.isNewline }).count
        typedText += typedPrefix
        committedTextTyped += String(committedPartNotYetTyped.prefix(skippedWhitespaceLength + wordCharactersTyped))
        endsMidAddition = true
    }

    /// What to do with the committed text so far (the whole of it).
    func nextStep(
        forCommittedText committedText: String,
        circumstances: LiveTypingCircumstances,
        lastTextInsertedIntoSameField: String?
    ) -> LiveTypingStep {
        guard !isStopped else { return .nothingNew }
        let trimmedCommittedText = committedText.trimmingCharacters(in: .whitespacesAndNewlines)
        // An earlier commit came back changed: what was typed stays as it
        // is, and the rest goes in at key-up, matched by words.
        guard trimmedCommittedText.hasPrefix(committedTextTyped) else { return .stop(.revisedEarlierWords) }
        let newCommittedPart = String(trimmedCommittedText.dropFirst(committedTextTyped.count))
        guard !newCommittedPart.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .nothingNew }

        if let hardLineReason = Self.hardLineReason(in: circumstances) {
            return .stop(hardLineReason)
        }
        if let fieldChangeReason = fieldChangeReason(in: circumstances) {
            return .stop(fieldChangeReason)
        }

        let method: LiveTypingMethod = circumstances.takesAccessibilityInsert ? .accessibilityInsert : .typeCharacters
        if method == .typeCharacters && circumstances.areModifierKeysHeld {
            return .holdBack
        }
        let textBeforeNewPart = hasTypedAnything ? typedText : circumstances.textBeforeCaret
        let textToAdd = continuedOrSpacedText(
            newCommittedPart,
            after: textBeforeNewPart,
            lastTextInsertedIntoSameField: hasTypedAnything ? nil : lastTextInsertedIntoSameField
        )
        return .append(text: Self.text(textToAdd, as: method), method: method)
    }

    /// What's left of the final transcript once the typed words are taken
    /// off. A final whose start was revised is matched by word count, so
    /// nothing is typed twice.
    func untypedRemainder(ofFinalText finalText: String) -> String {
        let trimmedFinalText = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedFinalText.hasPrefix(committedTextTyped) {
            return String(trimmedFinalText.dropFirst(committedTextTyped.count))
        }
        let typedWordCount = Self.words(of: committedTextTyped).count
        let remainingWords = Self.words(of: trimmedFinalText).dropFirst(typedWordCount)
        guard !remainingWords.isEmpty else { return "" }
        return " " + remainingWords.joined(separator: " ")
    }

    /// The text now in the typed span must be exactly what was typed.
    func isTypedSpanIntact(textInSpan: String?) -> Bool {
        hasTypedAnything && textInSpan == typedText
    }

    /// What to do when the take ends, with something already typed.
    /// `cleanedText` is the whole take cleaned up (nil without cleanup);
    /// `textInTypedSpan` is the field's text where the words were typed.
    func keyUpPlan(
        finalText: String,
        cleanedText: String?,
        circumstances: LiveTypingCircumstances,
        textInTypedSpan: String?
    ) -> LiveTypingKeyUpPlan {
        // A stop while speaking (the front app changed, Secure Event Input, ...)
        // holds at key-up, with its own reason. Revised earlier words are the
        // exception: the rest goes in at key-up, matched by words.
        if let stopReason, stopReason != .revisedEarlierWords {
            return .cannotFinish(stopReason)
        }
        if let hardLineReason = Self.hardLineReason(in: circumstances) {
            return .cannotFinish(hardLineReason)
        }
        if let fieldChangeReason = fieldChangeReason(in: circumstances) {
            return .cannotFinish(fieldChangeReason)
        }

        if let cleanedText,
           !cleanedText.isEmpty,
           cleanedText != finalText.trimmingCharacters(in: .whitespacesAndNewlines),
           circumstances.takesAccessibilityInsert,
           isTypedSpanIntact(textInSpan: textInTypedSpan),
           let typedSpanRange {
            let leadingSeparator = String(typedText.prefix(while: { $0.isWhitespace }))
            return .replaceTypedSpan(range: typedSpanRange, text: leadingSeparator + cleanedText)
        }

        let untypedRemainder = untypedRemainder(ofFinalText: finalText)
        guard !untypedRemainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .nothingLeft }
        let method: LiveTypingMethod = circumstances.takesAccessibilityInsert ? .accessibilityInsert : .typeCharacters
        let textToAdd = continuedOrSpacedText(untypedRemainder, after: typedText, lastTextInsertedIntoSameField: nil)
        return .appendRemainder(text: Self.text(textToAdd, as: method), method: method)
    }

    /// What to do once the swap to the cleaned text failed, from the field
    /// read again. The raw rest goes in only while the typed words are
    /// exactly as typed, with the caret right after them and nothing
    /// selected: the cleaned text may have gone in unseen (the rest would be
    /// typed twice), or the words may still be selected (the rest would take
    /// their place).
    func keyUpPlanAfterFailedReplacement(
        finalText: String,
        circumstances: LiveTypingCircumstances,
        textInTypedSpan: String?
    ) -> LiveTypingKeyUpPlan {
        let rawRestPlan = keyUpPlan(finalText: finalText, cleanedText: nil, circumstances: circumstances, textInTypedSpan: nil)
        if case .cannotFinish = rawRestPlan { return rawRestPlan }
        guard isTypedSpanIntact(textInSpan: textInTypedSpan) else { return .cannotFinish(.fieldChanged) }
        return rawRestPlan
    }

    // MARK: Checks

    /// The lines dictation never crosses, whatever was typed.
    static func hardLineReason(in circumstances: LiveTypingCircumstances) -> LiveTypingStopReason? {
        if circumstances.isScreenLockedOrAway { return .screenLocked }
        if !circumstances.isTargetApplicationStillFrontmost { return .movedAway }
        if circumstances.isSecureEventInputEnabled { return .secureInput }
        if circumstances.isFocusedElementSecure { return .passwordField }
        if circumstances.isTargetApplicationPrivacyBlocked { return .privacyBlockedApplication }
        if !circumstances.takesText { return .notATextField }
        return nil
    }

    /// Whether the field is still as the last addition left it.
    func fieldChangeReason(in circumstances: LiveTypingCircumstances) -> LiveTypingStopReason? {
        guard let caretLocation = circumstances.caretLocation else { return .caretUnknown }
        guard hasTypedAnything else { return nil }
        guard circumstances.isSameFocusedElement,
              caretLocation == expectedCaretLocation,
              circumstances.selectionLength == 0 else { return .fieldChanged }
        return nil
    }

    // MARK: Text

    /// The new words with the right space before them: none before
    /// punctuation; otherwise as `DictationSpacing` decides from the text
    /// they follow.
    private static func spacedText(_ newText: String, after textBefore: String?, lastTextInsertedIntoSameField: String?) -> String {
        let textWithoutLeadingSpace = String(newText.drop(while: { $0.isWhitespace || $0.isNewline }))
        if let firstCharacter = textWithoutLeadingSpace.first, ".,;:!?)]}".contains(firstCharacter) {
            return textWithoutLeadingSpace
        }
        return DictationSpacing.leadingSeparator(
            textBeforeCaret: textBefore,
            lastTextInsertedIntoSameField: lastTextInsertedIntoSameField
        ) + textWithoutLeadingSpace
    }

    /// After an addition that stopped partway, words that carry on from the
    /// middle of a word go in as they are; otherwise the usual spacing.
    private func continuedOrSpacedText(_ newText: String, after textBefore: String?, lastTextInsertedIntoSameField: String?) -> String {
        if endsMidAddition, let firstCharacter = newText.first, !firstCharacter.isWhitespace, !firstCharacter.isNewline {
            return newText
        }
        return Self.spacedText(newText, after: textBefore, lastTextInsertedIntoSameField: lastTextInsertedIntoSameField)
    }

    /// Typed characters never include a line break (that would be Return).
    private static func text(_ text: String, as method: LiveTypingMethod) -> String {
        method == .typeCharacters ? DictationInsertionPlanner.textForTyping(text) : text
    }

    private static func words(of text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
    }
}
