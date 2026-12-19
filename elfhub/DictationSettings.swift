//
//  DictationSettings.swift
//  elfhub
//
//  The Dictate key's settings (Settings › Controls, onboarding's Dictate
//  step): which key (right Option by default, or Off), whether it's held or tapped,
//  LLM cleanup, and the clipboard paste fallback. Also reads macOS's own
//  setting for the fn (Globe) key, which fires on its own when fn is let go
//  unless set to "Do Nothing".
//

import AppKit
import Foundation

/// How the Dictate key starts and ends a take.
enum DictationKeyBehavior: String, CaseIterable, Identifiable {
    /// Hold the key while talking; letting go types it.
    case holdToTalk
    /// A quick tap starts a hands-free take and the next tap ends it. A
    /// longer hold still works like hold to talk.
    case tapToStartAndStop

    var id: String { rawValue }

    var displayText: String {
        switch self {
        case .holdToTalk: return String(localized: "Hold to talk", comment: "Dictate key behavior option: hold the key while talking.")
        case .tapToStartAndStop: return String(localized: "Tap to start, tap to stop",
            comment: "Dictate key behavior option: tap to start and tap to stop.")
        }
    }
}

enum DictationSettings {
    private static let shortcutOptionKey = "dictationShortcutOption"
    /// Stored for "Off", so a missing value can still mean the default.
    private static let shortcutOffValue = "off"
    private static let keyBehaviorKey = "dictationKeyBehavior"
    private static let cleanupEnabledKey = "dictationCleanupEnabled"
    private static let pasteFallbackEnabledKey = "dictationPasteFallbackEnabled"
    private static let typingTimingKey = "dictationTypingTiming"
    private static let learnsFromCorrectionsKey = "dictationLearnsFromCorrections"
    private static let cleanupModelChoiceKey = "dictationCleanupModelChoice"
    private static let cleanupOllamaModelNameKey = "dictationCleanupOllamaModelName"

    /// Right Option: on every Mac keyboard, away from push-to-talk's
    /// ctrl + option on the left, and free of macOS's own fn (Globe) action.
    static let defaultShortcutOption: BuddyPushToTalkShortcut.ShortcutOption = .rightOption
    static let defaultKeyBehavior: DictationKeyBehavior = .holdToTalk
    static let defaultTypingTiming: DictationTypingTiming = .whenYouLetGo
    /// Reading a field after typing into it is the user's call.
    static let defaultLearnsFromCorrections = false
    static let defaultCleanupModelChoice: DictationCleanupModelChoice = .yourLanguageModel

    /// Only held keys: a "+ space" shortcut's Space would reach the field
    /// being dictated into.
    static let selectableShortcutOptions: [BuddyPushToTalkShortcut.ShortcutOption] =
        [.rightOption, .function] + BuddyPushToTalkShortcut.ShortcutOption.allCases.filter {
            $0.isModifierOnly && $0 != .rightOption && $0 != .function
        }

    /// The Dictate key, nil when it's off. Cached because the event tap
    /// reads it on every key event.
    private(set) static var currentShortcutOption: BuddyPushToTalkShortcut.ShortcutOption? = loadShortcutOption()

    private static func loadShortcutOption() -> BuddyPushToTalkShortcut.ShortcutOption? {
        guard let storedValue = UserDefaults.standard.string(forKey: shortcutOptionKey) else {
            return resolvedShortcutOption(
                requestedShortcutOption: defaultShortcutOption,
                pushToTalkShortcutOption: BuddyPushToTalkShortcut.currentShortcutOption
            )
        }
        guard storedValue != shortcutOffValue,
              let storedShortcutOption = BuddyPushToTalkShortcut.ShortcutOption(rawValue: storedValue) else {
            return nil
        }
        return resolvedShortcutOption(
            requestedShortcutOption: storedShortcutOption,
            pushToTalkShortcutOption: BuddyPushToTalkShortcut.currentShortcutOption
        )
    }

    /// Saves the Dictate key (nil for Off), moved off push-to-talk's keys if
    /// they clash. Returns what was saved.
    @discardableResult
    static func setShortcutOption(
        _ requestedShortcutOption: BuddyPushToTalkShortcut.ShortcutOption?,
        pushToTalkShortcutOption: BuddyPushToTalkShortcut.ShortcutOption
    ) -> BuddyPushToTalkShortcut.ShortcutOption? {
        let savedShortcutOption = requestedShortcutOption.flatMap {
            resolvedShortcutOption(requestedShortcutOption: $0, pushToTalkShortcutOption: pushToTalkShortcutOption)
        }
        currentShortcutOption = savedShortcutOption
        UserDefaults.standard.set(savedShortcutOption?.rawValue ?? shortcutOffValue, forKey: shortcutOptionKey)
        return savedShortcutOption
    }

    /// The requested Dictate key, or — when it clashes with push-to-talk —
    /// the first selectable one that doesn't (nil if none is left). Pure,
    /// so it can be tested.
    static func resolvedShortcutOption(
        requestedShortcutOption: BuddyPushToTalkShortcut.ShortcutOption,
        pushToTalkShortcutOption: BuddyPushToTalkShortcut.ShortcutOption
    ) -> BuddyPushToTalkShortcut.ShortcutOption? {
        if requestedShortcutOption.isModifierOnly && !requestedShortcutOption.conflicts(with: pushToTalkShortcutOption) {
            return requestedShortcutOption
        }
        return selectableShortcutOptions.first { !$0.conflicts(with: pushToTalkShortcutOption) }
    }

    static var keyBehavior: DictationKeyBehavior {
        get {
            UserDefaults.standard.string(forKey: keyBehaviorKey).flatMap(DictationKeyBehavior.init(rawValue:))
                ?? defaultKeyBehavior
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: keyBehaviorKey) }
    }

    /// Clean up the words with the user's language model before typing.
    /// Off by default: it sends them to the model.
    static var isCleanupEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: cleanupEnabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: cleanupEnabledKey) }
    }

    /// Which model cleans up: the user's language model, or one on this Mac
    /// (DictationCleanupOnThisMac.swift).
    static var cleanupModelChoice: DictationCleanupModelChoice {
        get {
            UserDefaults.standard.string(forKey: cleanupModelChoiceKey).flatMap(DictationCleanupModelChoice.init(rawValue:))
                ?? defaultCleanupModelChoice
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: cleanupModelChoiceKey) }
    }

    /// The Ollama model that cleans up when the choice is a model on this Mac.
    static var cleanupOllamaModelName: String? {
        get { UserDefaults.standard.string(forKey: cleanupOllamaModelNameKey) }
        set { UserDefaults.standard.set(newValue, forKey: cleanupOllamaModelNameKey) }
    }

    /// When the words go in: all at once when the take ends (the default),
    /// or as they're said (Type as I speak, DictationTypingLedger).
    static var typingTiming: DictationTypingTiming {
        get {
            UserDefaults.standard.string(forKey: typingTimingKey).flatMap(DictationTypingTiming.init(rawValue:))
                ?? defaultTypingTiming
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: typingTimingKey) }
    }

    /// Paste through the clipboard (then put it back) where elfhub can't
    /// insert or type directly. Off by default: it touches the clipboard.
    /// Learn from my corrections: read the field for 30 s after a take is
    /// typed, and add the words the user fixes to Words to recognize.
    static var learnsFromCorrections: Bool {
        get { UserDefaults.standard.object(forKey: learnsFromCorrectionsKey) as? Bool ?? defaultLearnsFromCorrections }
        set { UserDefaults.standard.set(newValue, forKey: learnsFromCorrectionsKey) }
    }

    static var isPasteFallbackEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: pasteFallbackEnabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: pasteFallbackEnabledKey) }
    }
}

// MARK: - macOS's fn (Globe) key setting

/// System Settings › Keyboard › "Press 🌐 key to". macOS acts on its own
/// when fn is let go, so with fn as the Dictate key the emoji picker or
/// Apple's dictation would open after every take. elfhub only reads this
/// setting; it never changes another app's preferences.
enum GlobeKeySystemSetting {
    enum Action: Int {
        case doNothing = 0
        case changeInputSource = 1
        case showEmojiAndSymbols = 2
        case startDictation = 3
    }

    /// The current setting, or nil when macOS hasn't stored one (its
    /// default then depends on the Mac, so it's treated as acting).
    static func currentAction() -> Action? {
        let storedValue = CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString)
        guard let storedNumber = storedValue as? NSNumber else { return nil }
        return Action(rawValue: storedNumber.intValue)
    }

    /// What to tell the user, or nil when there's nothing to fix: only when
    /// the Dictate key is fn alone and fn does something else too. Pure, so
    /// it can be tested.
    static func warning(
        forDictationShortcutOption dictationShortcutOption: BuddyPushToTalkShortcut.ShortcutOption?,
        globeKeyAction: Action?
    ) -> String? {
        guard dictationShortcutOption == .function else { return nil }
        switch globeKeyAction {
        case .doNothing:
            return nil
        case .changeInputSource:
            return String(localized: "Your Mac also switches the keyboard language when you let go of Fn. Set “Press 🌐 key to” to Do Nothing in Keyboard settings.",
                comment: "Settings › Dictation: warning when Fn also switches keyboard language.")
        case .showEmojiAndSymbols:
            return String(localized: "Your Mac also opens the emoji picker when you let go of Fn. Set “Press 🌐 key to” to Do Nothing in Keyboard settings.",
                comment: "Settings › Dictation: warning when Fn also opens the emoji picker.")
        case .startDictation:
            return String(localized: "Your Mac also starts Apple's dictation when you press Fn. Set “Press 🌐 key to” to Do Nothing in Keyboard settings.",
                comment: "Settings › Dictation: warning when Fn also starts Apple's dictation.")
        case nil:
            return String(localized: "Your Mac may also act when you let go of Fn. Set “Press 🌐 key to” to Do Nothing in Keyboard settings.",
                comment: "Settings › Dictation: warning when Fn may also trigger a system action.")
        }
    }

    static let keyboardSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!
}
