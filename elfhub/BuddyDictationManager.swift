//
//  BuddyDictationManager.swift
//  elfhub
//
//  Shared push-to-talk dictation manager for the help chat and brainstorm buddy.
//  Captures microphone audio with AVAudioEngine, routes it into the active
//  transcription provider, and hands the final draft back to the active input bar.
//

import AppKit
import AVFoundation
import Combine
import Foundation
import Speech

enum BuddyPushToTalkShortcut {
    enum ShortcutOption: String, CaseIterable, Identifiable {
        case shiftFunction
        case controlOption
        case shiftControl
        case controlOptionSpace
        case shiftControlSpace
        /// fn (the Globe key) on its own.
        case function
        /// The right-hand Option key on its own: the Dictate key's default.
        /// The left Option key doesn't press it.
        case rightOption

        var id: String { rawValue }

        /// The keys written out the way the brand writes them ("Control + Option"). Shown in the interface and
        /// put into hints and tutorial lines; never stored (the saved choice is the case's raw value).
        var displayText: String {
            switch self {
            case .function:
                return String(localized: "Fn", comment: "Name of the Fn (Globe) key.")
            case .rightOption:
                return String(localized: "Right Option", comment: "Name of the right-hand Option key.")
            case .shiftFunction:
                return String(localized: "Shift + Fn", comment: "A push-to-talk or Dictate key combination.")
            case .controlOption:
                return String(localized: "Control + Option", comment: "A push-to-talk or Dictate key combination.")
            case .shiftControl:
                return String(localized: "Shift + Control", comment: "A push-to-talk or Dictate key combination.")
            case .controlOptionSpace:
                return String(localized: "Control + Option + Space", comment: "A push-to-talk or Dictate key combination.")
            case .shiftControlSpace:
                return String(localized: "Shift + Control + Space", comment: "A push-to-talk or Dictate key combination.")
            }
        }

        /// `displayText`, one keycap to a key.
        var keyCapsuleLabels: [String] {
            switch self {
            case .function:
                return [String(localized: "Fn", comment: "Name of the Fn (Globe) key.")]
            case .rightOption:
                return [String(localized: "Right Option", comment: "Name of the right-hand Option key.")]
            case .shiftFunction:
                return [
                    String(localized: "Shift", comment: "Name of the Shift key."),
                    String(localized: "Fn", comment: "Name of the Fn (Globe) key.")
                ]
            case .controlOption:
                return [
                    String(localized: "Control", comment: "Name of the Control key."),
                    String(localized: "Option", comment: "Name of the Option key.")
                ]
            case .shiftControl:
                return [
                    String(localized: "Shift", comment: "Name of the Shift key."),
                    String(localized: "Control", comment: "Name of the Control key.")
                ]
            case .controlOptionSpace:
                return [
                    String(localized: "Control", comment: "Name of the Control key."),
                    String(localized: "Option", comment: "Name of the Option key."),
                    String(localized: "Space", comment: "Name of the Space bar.")
                ]
            case .shiftControlSpace:
                return [
                    String(localized: "Shift", comment: "Name of the Shift key."),
                    String(localized: "Control", comment: "Name of the Control key."),
                    String(localized: "Space", comment: "Name of the Space bar.")
                ]
            }
        }

        fileprivate var modifierOnlyFlags: NSEvent.ModifierFlags? {
            switch self {
            case .function:
                return [.function]
            case .rightOption:
                return [.option]
            case .shiftFunction:
                return [.shift, .function]
            case .controlOption:
                return [.control, .option]
            case .shiftControl:
                return [.shift, .control]
            case .controlOptionSpace, .shiftControlSpace:
                return nil
            }
        }

        /// The bit macOS sets in an event's raw flags for one side's key
        /// (`NX_DEVICERALTKEYMASK` for right Option); nil when either side
        /// will do. The device-independent flags can't tell the sides apart.
        fileprivate var requiredSideSpecificFlagMask: UInt64? {
            switch self {
            case .rightOption:
                return 0x40
            case .function, .shiftFunction, .controlOption, .shiftControl, .controlOptionSpace, .shiftControlSpace:
                return nil
            }
        }

        fileprivate var spaceShortcutModifierFlags: NSEvent.ModifierFlags? {
            switch self {
            case .function, .shiftFunction, .rightOption:
                return nil
            case .controlOption:
                return nil
            case .shiftControl:
                return nil
            case .controlOptionSpace:
                return [.control, .option]
            case .shiftControlSpace:
                return [.shift, .control]
            }
        }

        /// Held keys only, no Space: nothing reaches the app in front. The
        /// Dictate key must be one of these, or its Space would be typed
        /// into the very field being dictated into (the tap only listens).
        var isModifierOnly: Bool { modifierOnlyFlags != nil }

        /// The modifier keys the shortcut needs held.
        var requiredModifierFlags: NSEvent.ModifierFlags {
            modifierOnlyFlags ?? spaceShortcutModifierFlags ?? []
        }

        /// Two shortcuts can't both be set when one's keys include the
        /// other's: holding the larger set always presses the smaller one
        /// first, so the larger one could never be reached (fn and
        /// shift + fn; ctrl + option and ctrl + option + space). A one-side
        /// key like right Option is the exception: a shortcut that also
        /// needs Option is pressed with the other Option key (ctrl + option
        /// with the left one, next to ctrl), so the two only clash when the
        /// other's keys are all held by holding the one-side key.
        func conflicts(with otherShortcutOption: ShortcutOption) -> Bool {
            if self == otherShortcutOption { return true }
            let ownModifierFlags = requiredModifierFlags
            let otherModifierFlags = otherShortcutOption.requiredModifierFlags
            switch (requiredSideSpecificFlagMask != nil, otherShortcutOption.requiredSideSpecificFlagMask != nil) {
            case (true, true):
                // Each needs its own side's key: never held by the other.
                return false
            case (true, false):
                return otherModifierFlags.isSubset(of: ownModifierFlags)
            case (false, true):
                return ownModifierFlags.isSubset(of: otherModifierFlags)
            case (false, false):
                return ownModifierFlags.isSubset(of: otherModifierFlags) || otherModifierFlags.isSubset(of: ownModifierFlags)
            }
        }

        /// Whether this shortcut's held keys are all down, from an event's
        /// raw flags (which also say which side's key it is).
        fileprivate func areModifierKeysHeld(modifierFlagsRawValue: UInt64) -> Bool {
            let heldModifierFlags = NSEvent.ModifierFlags(rawValue: UInt(modifierFlagsRawValue))
                .intersection(.deviceIndependentFlagsMask)
            guard let requiredModifierFlags = modifierOnlyFlags ?? spaceShortcutModifierFlags,
                  heldModifierFlags.isSuperset(of: requiredModifierFlags) else { return false }
            if let requiredSideSpecificFlagMask {
                return modifierFlagsRawValue & requiredSideSpecificFlagMask != 0
            }
            return true
        }
    }

    enum ShortcutTransition {
        case none
        case pressed
        case released
    }

    private enum ShortcutEventType {
        case flagsChanged
        case keyDown
        case keyUp
    }

    static let defaultShortcutOption: ShortcutOption = .controlOption
    private static let shortcutOptionKey = "pushToTalkShortcutOption"

    /// The user's push-to-talk shortcut (chosen during onboarding or in
    /// Settings). Cached in memory because the event tap reads it on every
    /// key event.
    private(set) static var currentShortcutOption: ShortcutOption =
        UserDefaults.standard.string(forKey: shortcutOptionKey).flatMap(ShortcutOption.init(rawValue:))
        ?? defaultShortcutOption

    static func setCurrentShortcutOption(_ newShortcutOption: ShortcutOption) {
        currentShortcutOption = newShortcutOption
        UserDefaults.standard.set(newShortcutOption.rawValue, forKey: shortcutOptionKey)
    }

    /// Whether the current shortcut's modifier keys are all held, read from
    /// any event's flags (mouse events carry them too). Screen ink uses it as
    /// a safety net in case a key release was missed.
    static func areShortcutModifiersHeld(modifierFlagsRawValue: UInt64) -> Bool {
        currentShortcutOption.areModifierKeysHeld(modifierFlagsRawValue: modifierFlagsRawValue)
    }

    static let pushToTalkKeyCode: UInt16 = 49 // Space
    static var pushToTalkDisplayText: String { currentShortcutOption.displayText }

    static func shortcutTransition(
        for event: NSEvent,
        wasShortcutPreviouslyPressed: Bool
    ) -> ShortcutTransition {
        guard let shortcutEventType = shortcutEventType(for: event.type) else { return .none }

        return shortcutTransition(
            for: shortcutEventType,
            keyCode: event.keyCode,
            modifierFlagsRawValue: UInt64(event.modifierFlags.rawValue),
            wasShortcutPreviouslyPressed: wasShortcutPreviouslyPressed,
            shortcutOption: currentShortcutOption
        )
    }

    static func shortcutTransition(
        for eventType: CGEventType,
        keyCode: UInt16,
        modifierFlagsRawValue: UInt64,
        wasShortcutPreviouslyPressed: Bool
    ) -> ShortcutTransition {
        shortcutTransition(
            for: eventType,
            keyCode: keyCode,
            modifierFlagsRawValue: modifierFlagsRawValue,
            wasShortcutPreviouslyPressed: wasShortcutPreviouslyPressed,
            shortcutOption: currentShortcutOption
        )
    }

    /// The same, for any shortcut (the Dictate key uses its own).
    static func shortcutTransition(
        for eventType: CGEventType,
        keyCode: UInt16,
        modifierFlagsRawValue: UInt64,
        wasShortcutPreviouslyPressed: Bool,
        shortcutOption: ShortcutOption
    ) -> ShortcutTransition {
        guard let shortcutEventType = shortcutEventType(for: eventType) else { return .none }

        return shortcutTransition(
            for: shortcutEventType,
            keyCode: keyCode,
            modifierFlagsRawValue: modifierFlagsRawValue,
            wasShortcutPreviouslyPressed: wasShortcutPreviouslyPressed,
            shortcutOption: shortcutOption
        )
    }

    private static func shortcutEventType(for eventType: NSEvent.EventType) -> ShortcutEventType? {
        switch eventType {
        case .flagsChanged:
            return .flagsChanged
        case .keyDown:
            return .keyDown
        case .keyUp:
            return .keyUp
        default:
            return nil
        }
    }

    private static func shortcutEventType(for eventType: CGEventType) -> ShortcutEventType? {
        switch eventType {
        case .flagsChanged:
            return .flagsChanged
        case .keyDown:
            return .keyDown
        case .keyUp:
            return .keyUp
        default:
            return nil
        }
    }

    private static func shortcutTransition(
        for shortcutEventType: ShortcutEventType,
        keyCode: UInt16,
        modifierFlagsRawValue: UInt64,
        wasShortcutPreviouslyPressed: Bool,
        shortcutOption: ShortcutOption
    ) -> ShortcutTransition {
        let modifierFlags = NSEvent.ModifierFlags(rawValue: UInt(modifierFlagsRawValue))
            .intersection(.deviceIndependentFlagsMask)
        if shortcutOption.isModifierOnly {
            guard shortcutEventType == .flagsChanged else { return .none }

            let isShortcutCurrentlyPressed = shortcutOption.areModifierKeysHeld(modifierFlagsRawValue: modifierFlagsRawValue)

            if isShortcutCurrentlyPressed && !wasShortcutPreviouslyPressed {
                return .pressed
            }

            if !isShortcutCurrentlyPressed && wasShortcutPreviouslyPressed {
                return .released
            }

            return .none
        }

        guard let pushToTalkModifierFlags = shortcutOption.spaceShortcutModifierFlags else {
            return .none
        }

        let matchesModifierFlags = modifierFlags.isSuperset(of: pushToTalkModifierFlags)

        if shortcutEventType == .keyDown
            && keyCode == pushToTalkKeyCode
            && matchesModifierFlags
            && !wasShortcutPreviouslyPressed {
            return .pressed
        }

        if shortcutEventType == .keyUp
            && keyCode == pushToTalkKeyCode
            && wasShortcutPreviouslyPressed {
            return .released
        }

        return .none
    }
}

enum BuddyDictationPermissionProblem {
    case microphoneAccessDenied
    case speechRecognitionDenied
}

private enum BuddyDictationStartSource {
    case microphoneButton
    case keyboardShortcut
    /// The Dictate key: the words are typed into the focused field.
    case dictationShortcut
    /// A sentence hands-free mode heard: its audio comes from
    /// `HandsFreeSession`'s microphone, never this manager's own.
    case handsFree
}

/// What a take's words are for.
enum BuddyDictationTakePurpose: Equatable {
    /// A turn to an Elf (push-to-talk, the microphone button).
    case elfTurn
    /// Typed into the field the user is in (the Dictate key).
    case typeIntoFocusedField
}

private struct BuddyDictationDraftCallbacks {
    let updateDraftText: (String) -> Void
    let submitDraftText: (String) -> Void
}

@MainActor
final class BuddyDictationManager: NSObject, ObservableObject {
    private static let defaultFinalTranscriptFallbackDelaySeconds: TimeInterval = 2.4

    @Published private(set) var isRecordingFromMicrophoneButton = false
    @Published private(set) var isRecordingFromKeyboardShortcut = false
    /// Recording for the Dictate key. Kept apart from push-to-talk's flag,
    /// which drives the Elf's voice state.
    @Published private(set) var isRecordingForFocusedFieldDictation = false
    /// A hands-free sentence is being heard (its audio handed in by
    /// `appendHandsFreeAudio`). Drives the Elf's listening state like push-to-talk.
    @Published private(set) var isRecordingForHandsFree = false
    /// The purpose of the take now running, or of the last one; kept after
    /// it ends so the end of a dictation never reads as an Elf turn's.
    @Published private(set) var currentTakePurpose: BuddyDictationTakePurpose = .elfTurn
    @Published private(set) var isFinalizingTranscript = false
    @Published private(set) var isPreparingToRecord = false
    @Published private(set) var currentAudioPowerLevel: CGFloat = 0
    @Published private(set) var transcriptionProviderDisplayName = ""
    @Published var lastErrorMessage: String?
    @Published private(set) var currentPermissionProblem: BuddyDictationPermissionProblem?

    var isDictationInProgress: Bool {
        isPreparingToRecord || isRecordingFromMicrophoneButton || isRecordingFromKeyboardShortcut
            || isRecordingForFocusedFieldDictation || isRecordingForHandsFree || isFinalizingTranscript
    }

    var needsInitialPermissionPrompt: Bool {
        if transcriptionProvider.requiresSpeechRecognitionPermission {
            return AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
                || SFSpeechRecognizer.authorizationStatus() == .notDetermined
        }

        return AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
    }

    /// Swappable at runtime (Settings > Speech recognition), but never while a
    /// dictation session is using it.
    private var transcriptionProvider: any BuddyTranscriptionProvider
    private let audioEngine = AVAudioEngine()
    /// This manager's own microphone is running (push-to-talk, Dictate). A
    /// hands-free take never starts it.
    private var isOwnMicrophoneRunning = false
    private var activeTranscriptionSession: (any BuddyStreamingTranscriptionSession)?
    /// The microphone starts before speech recognition is connected; its
    /// audio waits here until the session is ready.
    private let captureFirstAudioBuffer = CaptureFirstAudioBuffer()
    /// The microphone is recording for this take (it may still be waiting
    /// for speech recognition to connect).
    private(set) var hasMicrophoneStartedForCurrentTake = false
    /// The key was let go while speech recognition was still connecting:
    /// what the microphone caught is transcribed as soon as it's ready.
    private var isFinalTranscriptRequestedBeforeSessionStarted = false
    /// Text that comes before what's about to be said (the text before the
    /// caret, or the last thing said to the Elf), handed to the session as
    /// context when it starts — or now, if it already has.
    private var textBeforeSpeechForCurrentTake: String?
    /// How long a take let go while connecting waits for the connection.
    private static let sessionStartWaitAfterReleaseSeconds: TimeInterval = 15
    /// Shown when that wait runs out, so the take doesn't end without a word.
    private static let sessionStartWaitRanOutMessage = String(
        localized: "The speech service didn't answer in time.",
        comment: "Status pill when the speech service didn't connect in time."
    )
    private var activeStartSource: BuddyDictationStartSource?
    private var draftCallbacks: BuddyDictationDraftCallbacks?
    /// Everything heard so far, as it's heard (for the overlay).
    private var heardTextUpdateCallback: ((String) -> Void)?
    /// Called once when a Dictate take ends: with its words, or "" when
    /// nothing was heard, it was cancelled, or it never started.
    private var focusedFieldTakeEndedCallback: ((String) -> Void)?
    /// The words the latest take's speech service was told to expect, most
    /// important first, for spotting a recited list in what came back.
    private(set) var keytermsSentForLatestTake: [String] = []
    /// Called once when a Dictate take's microphone is recording (timing).
    private var focusedFieldMicrophoneStartedCallback: (() -> Void)?
    /// Type as I speak: the committed text so far, each time more is
    /// committed. Nil for takes that type when let go (and Elf turns).
    private var committedTextUpdateCallback: ((String) -> Void)?
    private var draftTextBeforeCurrentDictation = ""
    private var latestRecognizedText = ""
    private var shouldAutomaticallySubmitFinalDraft = false
    private var hasFinishedCurrentDictationSession = false
    private var finalizeFallbackWorkItem: DispatchWorkItem?
    /// Goes up every time a session is reset, so a fallback that was already
    /// on its way when its session ended can tell it's stale.
    private var dictationSessionGeneration = 0
    private var pendingStartRequestIdentifier = UUID()
    private var contextualKeyterms: [String] = []
    private var activePermissionRequestTask: Task<Bool, Never>?
    /// Timestamp of the last completed permission request, used to debounce
    /// rapid follow-up requests that arrive before macOS updates its cache.
    private var lastPermissionRequestCompletedAt: Date?

    override init() {
        // On-device until CompanionManager applies the user's saved choice.
        let transcriptionProvider = BuddyTranscriptionProviderFactory.makeProvider(for: .appleOnDevice)
        self.transcriptionProvider = transcriptionProvider
        self.transcriptionProviderDisplayName = transcriptionProvider.displayName
        super.init()
    }

    /// Switches the speech-to-text backend. Refused (returns false) while a
    /// dictation is in progress so a live session never changes underneath.
    @discardableResult
    func replaceTranscriptionProvider(_ newTranscriptionProvider: any BuddyTranscriptionProvider) -> Bool {
        guard !isDictationInProgress else { return false }
        transcriptionProvider = newTranscriptionProvider
        transcriptionProviderDisplayName = newTranscriptionProvider.displayName
        return true
    }

    /// Whether the chosen speech service commits words during speech, as
    /// Type as I speak needs.
    var canTranscriptionProviderCommitTextWhileSpeaking: Bool {
        transcriptionProvider.canCommitTextWhileSpeaking
    }

    /// Why the current backend can't be used yet (e.g. missing key), if so.
    var transcriptionProviderUnavailableExplanation: String? {
        transcriptionProvider.unavailableExplanation
    }

    func updateContextualKeyterms(_ contextualKeyterms: [String]) {
        self.contextualKeyterms = contextualKeyterms
    }

    func startPushToTalkFromKeyboardShortcut(
        currentDraftText: String,
        updateDraftText: @escaping (String) -> Void,
        submitDraftText: @escaping (String) -> Void,
        onHeardTextUpdate: ((String) -> Void)? = nil
    ) async {
        await startPushToTalk(
            startSource: .keyboardShortcut,
            currentDraftText: currentDraftText,
            updateDraftText: updateDraftText,
            submitDraftText: submitDraftText,
            shouldAutomaticallySubmitFinalDraftOnStop: currentDraftText
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty,
            onHeardTextUpdate: onHeardTextUpdate
        )
    }

    func stopPushToTalkFromKeyboardShortcut() {
        stopPushToTalk(expectedStartSource: .keyboardShortcut)
    }

    /// A Dictate take: the same recording and speech recognition as
    /// push-to-talk, but the words go to `onTakeEnded` (called exactly
    /// once, "" when there are none) instead of a turn to an Elf.
    /// `onCommittedTextUpdate` (Type as I speak) asks the speech service to
    /// commit words at pauses and gets the committed text as it grows.
    func startFocusedFieldDictation(
        onMicrophoneStarted: @escaping () -> Void = {},
        onHeardTextUpdate: @escaping (String) -> Void,
        onCommittedTextUpdate: ((String) -> Void)? = nil,
        onTakeEnded: @escaping (String) -> Void
    ) async {
        guard !isDictationInProgress else {
            onTakeEnded("")
            return
        }
        focusedFieldTakeEndedCallback = onTakeEnded
        focusedFieldMicrophoneStartedCallback = onMicrophoneStarted
        committedTextUpdateCallback = onCommittedTextUpdate
        await startPushToTalk(
            startSource: .dictationShortcut,
            currentDraftText: "",
            updateDraftText: { _ in },
            submitDraftText: { _ in },
            shouldAutomaticallySubmitFinalDraftOnStop: true,
            onHeardTextUpdate: onHeardTextUpdate
        )
        // Permission refused, the speech service failed to start, or the key
        // was let go before recording began: the take is over.
        if activeStartSource != .dictationShortcut {
            endFocusedFieldTake(withTranscriptText: "")
        }
    }

    /// A hands-free sentence: the same take as push-to-talk (speech service,
    /// keyterms, the words submitted as a turn), but its audio is what
    /// `HandsFreeSession` heard — the pre-roll first, then each buffer given
    /// to `appendHandsFreeAudio` — and this manager's microphone stays off.
    /// The take is set up at once (the next buffer may come in 20 ms) and the
    /// speech service connects meanwhile, the audio waiting for it as with
    /// push-to-talk. The mode already holds the microphone permission, so
    /// nothing is asked. Returns the task connecting the service.
    @discardableResult
    func startHandsFreeTake(
        preRollBuffers: [AVAudioPCMBuffer],
        submitTranscript: @escaping (String) -> Void,
        onHeardTextUpdate: @escaping (String) -> Void
    ) -> Task<Void, Never>? {
        guard !isDictationInProgress else { return nil }
        print("🎙️ BuddyDictationManager: start requested (handsFree)")
        currentTakePurpose = .elfTurn
        pendingStartRequestIdentifier = UUID()
        lastErrorMessage = nil
        currentPermissionProblem = nil
        captureFirstAudioBuffer.reset()
        for preRollBuffer in preRollBuffers {
            captureFirstAudioBuffer.append(preRollBuffer)
        }
        draftTextBeforeCurrentDictation = ""
        latestRecognizedText = ""
        draftCallbacks = BuddyDictationDraftCallbacks(updateDraftText: { _ in }, submitDraftText: submitTranscript)
        heardTextUpdateCallback = onHeardTextUpdate
        activeStartSource = .handsFree
        shouldAutomaticallySubmitFinalDraft = true
        hasFinishedCurrentDictationSession = false
        isFinalizingTranscript = false
        isPreparingToRecord = true
        isRecordingForHandsFree = true
        currentAudioPowerLevel = 0
        let sessionGenerationWhenStarted = dictationSessionGeneration
        return Task { @MainActor [weak self] in
            // Cancelled or ended before the service could be asked: nothing to connect.
            guard let self, self.dictationSessionGeneration == sessionGenerationWhenStarted else { return }
            await self.connectRecognitionForCurrentTake()
        }
    }

    /// The take under way (or finishing) is a hands-free sentence.
    var isHandsFreeTakeInProgress: Bool {
        isDictationInProgress && activeStartSource == .handsFree
    }

    /// The next audio of the hands-free sentence; ignored once it ended.
    func appendHandsFreeAudio(_ audioBuffer: AVAudioPCMBuffer) {
        guard activeStartSource == .handsFree, isRecordingForHandsFree else { return }
        captureFirstAudioBuffer.append(audioBuffer)
        updateAudioPowerLevel(from: audioBuffer)
    }

    /// The hands-free sentence ended: its words are asked for and submitted.
    func finishHandsFreeTake() {
        stopPushToTalk(expectedStartSource: .handsFree)
    }

    /// Context for the take now starting (or just started); only services
    /// that take it use it, and only before the first audio goes.
    func provideTextBeforeSpeechForCurrentTake(_ textBeforeSpeech: String) {
        textBeforeSpeechForCurrentTake = textBeforeSpeech
        activeTranscriptionSession?.provideTextBeforeSpeech(textBeforeSpeech)
    }

    /// Ends a Dictate take and types what was heard.
    func stopFocusedFieldDictation() {
        stopPushToTalk(expectedStartSource: .dictationShortcut)
    }

    private func endFocusedFieldTake(withTranscriptText transcriptText: String) {
        focusedFieldMicrophoneStartedCallback = nil
        committedTextUpdateCallback = nil
        guard let focusedFieldTakeEndedCallback else { return }
        self.focusedFieldTakeEndedCallback = nil
        focusedFieldTakeEndedCallback(transcriptText)
    }

    func cancelCurrentDictation(preserveDraftText: Bool = true) {
        pendingStartRequestIdentifier = UUID()

        guard isDictationInProgress else { return }

        finalizeFallbackWorkItem?.cancel()
        finalizeFallbackWorkItem = nil

        if preserveDraftText {
            let currentDraftText = composeDraftText(withTranscribedText: latestRecognizedText)
            draftCallbacks?.updateDraftText(currentDraftText)
        }

        stopOwnMicrophone()
        activeTranscriptionSession?.cancel()

        resetSessionState()
        endFocusedFieldTake(withTranscriptText: "")
    }

    /// Stops this manager's own microphone if it runs (a hands-free take's
    /// microphone belongs to `HandsFreeSession`).
    private func stopOwnMicrophone() {
        guard isOwnMicrophoneRunning else { return }
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        isOwnMicrophoneRunning = false
    }

    private func startPushToTalk(
        startSource: BuddyDictationStartSource,
        currentDraftText: String,
        updateDraftText: @escaping (String) -> Void,
        submitDraftText: @escaping (String) -> Void,
        shouldAutomaticallySubmitFinalDraftOnStop: Bool,
        onHeardTextUpdate: ((String) -> Void)? = nil
    ) async {
        guard !isDictationInProgress else { return }
        currentTakePurpose = startSource == .dictationShortcut ? .typeIntoFocusedField : .elfTurn

        print("🎙️ BuddyDictationManager: start requested (\(startSource))")

        if needsInitialPermissionPrompt {
            print("🎙️ BuddyDictationManager: requesting initial permissions")
            NSApplication.shared.activate(ignoringOtherApps: true)

            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                // If the task is cancelled while the app is being activated,
                // we can safely continue into the permission request.
            }
        }

        let startRequestIdentifier = UUID()
        pendingStartRequestIdentifier = startRequestIdentifier

        lastErrorMessage = nil
        currentPermissionProblem = nil
        isPreparingToRecord = true

        guard await requestMicrophoneAndSpeechPermissionsWithoutDuplicatePrompts() else {
            print("🎙️ BuddyDictationManager: permissions missing or denied")
            isPreparingToRecord = false
            return
        }
        guard !Task.isCancelled else {
            print("🎙️ BuddyDictationManager: start cancelled (shortcut released during permission check)")
            isPreparingToRecord = false
            return
        }
        guard pendingStartRequestIdentifier == startRequestIdentifier else {
            print("🎙️ BuddyDictationManager: start request superseded")
            isPreparingToRecord = false
            return
        }

        draftTextBeforeCurrentDictation = currentDraftText
        latestRecognizedText = ""
        draftCallbacks = BuddyDictationDraftCallbacks(
            updateDraftText: updateDraftText,
            submitDraftText: submitDraftText
        )
        heardTextUpdateCallback = onHeardTextUpdate
        activeStartSource = startSource
        shouldAutomaticallySubmitFinalDraft = shouldAutomaticallySubmitFinalDraftOnStop
        hasFinishedCurrentDictationSession = false
        isFinalizingTranscript = false
        isRecordingFromMicrophoneButton = startSource == .microphoneButton
        isRecordingFromKeyboardShortcut = startSource == .keyboardShortcut
        isRecordingForFocusedFieldDictation = startSource == .dictationShortcut
        currentAudioPowerLevel = 0

        guard !Task.isCancelled else {
            print("🎙️ BuddyDictationManager: start cancelled (shortcut released before recording began)")
            resetSessionState()
            return
        }

        await connectRecognitionForCurrentTake()
    }

    /// Starts the microphone (unless hands-free brings its own) and the
    /// speech service for the take whose state was just set up.
    private func connectRecognitionForCurrentTake() async {
        let sessionGenerationAtStart = dictationSessionGeneration
        do {
            guard try await startRecognitionSession() else {
                print("🎙️ BuddyDictationManager: the take ended while speech recognition was connecting")
                return
            }
            if isFinalTranscriptRequestedBeforeSessionStarted {
                // Let go while connecting: what the microphone caught is in
                // the session now, so ask for its transcript.
                isFinalTranscriptRequestedBeforeSessionStarted = false
                isPreparingToRecord = false
                requestFinalTranscriptAndScheduleFallback(fallbackDelaySeconds: nil)
                return
            }
            guard !Task.isCancelled else {
                print("🎙️ BuddyDictationManager: start cancelled (shortcut released during session start)")
                stopOwnMicrophone()
                activeTranscriptionSession?.cancel()
                resetSessionState()
                return
            }
            isPreparingToRecord = false
            print("🎙️ BuddyDictationManager: recognition session started")
        } catch {
            // Ended meanwhile (Esc, or the wait after release ran out): not
            // an error to show.
            guard dictationSessionGeneration == sessionGenerationAtStart else { return }
            isPreparingToRecord = false
            lastErrorMessage = userFacingErrorMessage(
                from: error,
                fallback: String(localized: "couldn't start voice input. try again.", comment: "Status pill: voice input failed to start.")
            )
            print("❌ BuddyDictationManager: failed to start recognition session (\(transcriptionProvider.displayName)): \(error)")
            resetSessionState()
        }
    }

    private func stopPushToTalk(expectedStartSource: BuddyDictationStartSource) {
        pendingStartRequestIdentifier = UUID()

        guard activeStartSource == expectedStartSource else {
            isPreparingToRecord = false
            return
        }
        guard !isFinalizingTranscript else { return }

        print("🎙️ BuddyDictationManager: stop requested (\(expectedStartSource))")

        isRecordingFromMicrophoneButton = false
        isRecordingFromKeyboardShortcut = false
        isRecordingForFocusedFieldDictation = false
        isRecordingForHandsFree = false
        isFinalizingTranscript = true

        stopOwnMicrophone()

        guard activeTranscriptionSession != nil else {
            // Still connecting: the audio waits in captureFirstAudioBuffer,
            // and the transcript is asked for once the session is ready —
            // or the take ends, saying so, if it never is.
            isFinalTranscriptRequestedBeforeSessionStarted = true
            scheduleFinalizeFallback(
                afterSeconds: Self.sessionStartWaitAfterReleaseSeconds,
                errorMessageWhenItFires: Self.sessionStartWaitRanOutMessage
            )
            return
        }
        requestFinalTranscriptAndScheduleFallback(fallbackDelaySeconds: nil)
    }

    /// Asks the session for its last words, with a deadline after which the
    /// take ends with what's been heard. Read after the microphone stopped,
    /// so a session that sizes its wait by the audio sees all of it.
    private func requestFinalTranscriptAndScheduleFallback(fallbackDelaySeconds: TimeInterval?) {
        let finalTranscriptFallbackDelaySeconds = fallbackDelaySeconds
            ?? activeTranscriptionSession?.finalTranscriptFallbackDelaySeconds
            ?? Self.defaultFinalTranscriptFallbackDelaySeconds
        activeTranscriptionSession?.requestFinalTranscript()
        scheduleFinalizeFallback(afterSeconds: finalTranscriptFallbackDelaySeconds)
    }

    private func scheduleFinalizeFallback(
        afterSeconds finalTranscriptFallbackDelaySeconds: TimeInterval,
        errorMessageWhenItFires: String? = nil
    ) {
        finalizeFallbackWorkItem?.cancel()
        let shouldSubmitFinalDraftWhenFallbackTriggers = shouldAutomaticallySubmitFinalDraft
        let sessionGenerationWhenScheduled = dictationSessionGeneration
        let fallbackWorkItem = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.dictationSessionGeneration == sessionGenerationWhenScheduled else { return }
                if let errorMessageWhenItFires {
                    self.lastErrorMessage = errorMessageWhenItFires
                }
                self.finishCurrentDictationSessionIfNeeded(
                    shouldSubmitFinalDraft: shouldSubmitFinalDraftWhenFallbackTriggers
                )
            }
        }
        finalizeFallbackWorkItem = fallbackWorkItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + finalTranscriptFallbackDelaySeconds,
            execute: fallbackWorkItem
        )
    }

    /// Starts the microphone, then speech recognition: the audio heard while
    /// it connects waits in `captureFirstAudioBuffer` and goes in first.
    /// False when the take ended while connecting (the new session is
    /// thrown away).
    private func startRecognitionSession() async throws -> Bool {
        activeTranscriptionSession?.cancel()
        activeTranscriptionSession = nil
        let sessionGenerationAtStart = dictationSessionGeneration

        if activeStartSource == .handsFree {
            // The pre-roll already waits in captureFirstAudioBuffer, and the
            // rest arrives through appendHandsFreeAudio.
            hasMicrophoneStartedForCurrentTake = true
        } else {
            captureFirstAudioBuffer.reset()
            try startOwnMicrophone()
        }

        print("🎙️ BuddyDictationManager: microphone on, opening transcription provider \(transcriptionProvider.displayName)")
        return try await openTranscriptionSession(sessionGenerationAtStart: sessionGenerationAtStart)
    }

    /// Push-to-talk's and Dictate's own microphone; its audio waits in
    /// `captureFirstAudioBuffer` until the session is ready.
    private func startOwnMicrophone() throws {
        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        let captureFirstAudioBuffer = self.captureFirstAudioBuffer

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            captureFirstAudioBuffer.append(buffer)
            self?.updateAudioPowerLevel(from: buffer)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            throw error
        }
        isOwnMicrophoneRunning = true
        hasMicrophoneStartedForCurrentTake = true
        if let focusedFieldMicrophoneStartedCallback {
            self.focusedFieldMicrophoneStartedCallback = nil
            focusedFieldMicrophoneStartedCallback()
        }
    }

    private func openTranscriptionSession(sessionGenerationAtStart: Int) async throws -> Bool {
        let captureFirstAudioBuffer = self.captureFirstAudioBuffer
        let startedTranscriptionSession: any BuddyStreamingTranscriptionSession
        keytermsSentForLatestTake = buildTranscriptionKeyterms()
        // Only a Dictate take typing as it's said asks for commits at pauses.
        let sessionOptions = TranscriptionSessionOptions(
            commitsTextWhileSpeaking: activeStartSource == .dictationShortcut && committedTextUpdateCallback != nil,
            isFocusedFieldDictation: activeStartSource == .dictationShortcut
        )
        do {
            startedTranscriptionSession = try await transcriptionProvider.startStreamingSession(
            keyterms: keytermsSentForLatestTake,
            options: sessionOptions,
            onTranscriptUpdate: { [weak self] transcriptText in
                Task { @MainActor in
                    guard let self else { return }
                    self.latestRecognizedText = transcriptText
                    self.heardTextUpdateCallback?(transcriptText)
                }
            },
            onCommittedTextUpdate: { [weak self] committedText in
                Task { @MainActor in
                    guard let self, self.dictationSessionGeneration == sessionGenerationAtStart else { return }
                    self.committedTextUpdateCallback?(committedText)
                }
            },
            onFinalTranscriptReady: { [weak self] transcriptText in
                Task { @MainActor in
                    guard let self else { return }
                    self.latestRecognizedText = transcriptText
                    self.heardTextUpdateCallback?(transcriptText)

                    if self.isFinalizingTranscript {
                        self.finishCurrentDictationSessionIfNeeded(
                            shouldSubmitFinalDraft: self.shouldAutomaticallySubmitFinalDraft
                        )
                    }
                }
            },
            onError: { [weak self] error in
                Task { @MainActor in
                    self?.handleRecognitionError(error)
                }
            }
            )
        } catch {
            if dictationSessionGeneration == sessionGenerationAtStart {
                stopOwnMicrophone()
                captureFirstAudioBuffer.reset()
            }
            throw error
        }

        guard dictationSessionGeneration == sessionGenerationAtStart else {
            startedTranscriptionSession.cancel()
            return false
        }
        self.activeTranscriptionSession = startedTranscriptionSession
        if let textBeforeSpeechForCurrentTake {
            startedTranscriptionSession.provideTextBeforeSpeech(textBeforeSpeechForCurrentTake)
        }
        captureFirstAudioBuffer.attach(startedTranscriptionSession)
        print("🎙️ BuddyDictationManager: provider ready (\(String(format: "%.2f", captureFirstAudioBuffer.bufferedSeconds)) s waited)")
        return true
    }

    private func handleRecognitionError(_ error: Error) {
        if hasFinishedCurrentDictationSession {
            return
        }

        if isFinalizingTranscript && !latestRecognizedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            finishCurrentDictationSessionIfNeeded(
                shouldSubmitFinalDraft: shouldAutomaticallySubmitFinalDraft
            )
        } else {
            print("❌ Buddy dictation error (\(transcriptionProvider.displayName)): \(error)")
            lastErrorMessage = userFacingErrorMessage(
                from: error,
                fallback: String(localized: "couldn't transcribe that. try again.", comment: "Status pill when transcription fails.")
            )
            cancelCurrentDictation(preserveDraftText: false)
        }
    }

    private func finishCurrentDictationSessionIfNeeded(shouldSubmitFinalDraft: Bool) {
        guard !hasFinishedCurrentDictationSession else { return }
        hasFinishedCurrentDictationSession = true

        finalizeFallbackWorkItem?.cancel()
        finalizeFallbackWorkItem = nil

        let finalDraftText = composeDraftText(withTranscribedText: latestRecognizedText)
        let finalTranscriptText = latestRecognizedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentDraftCallbacks = draftCallbacks
        let wasFocusedFieldDictation = activeStartSource == .dictationShortcut

        if !shouldSubmitFinalDraft && !finalDraftText.isEmpty {
            currentDraftCallbacks?.updateDraftText(finalDraftText)
        }

        stopOwnMicrophone()
        activeTranscriptionSession?.cancel()

        resetSessionState()

        // A Dictate take's words go to the field, never to an Elf.
        if wasFocusedFieldDictation {
            endFocusedFieldTake(withTranscriptText: shouldSubmitFinalDraft ? finalTranscriptText : "")
            return
        }

        guard shouldSubmitFinalDraft else { return }
        guard !finalTranscriptText.isEmpty else { return }

        currentDraftCallbacks?.submitDraftText(finalDraftText)
    }

    private func composeDraftText(withTranscribedText transcribedText: String) -> String {
        let trimmedTranscriptText = transcribedText.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedTranscriptText.isEmpty else {
            return draftTextBeforeCurrentDictation
        }

        let trimmedExistingDraftText = draftTextBeforeCurrentDictation
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedExistingDraftText.isEmpty else {
            return trimmedTranscriptText
        }

        if draftTextBeforeCurrentDictation.hasSuffix(" ") || draftTextBeforeCurrentDictation.hasSuffix("\n") {
            return draftTextBeforeCurrentDictation + trimmedTranscriptText
        }

        return draftTextBeforeCurrentDictation + " " + trimmedTranscriptText
    }

    private func resetSessionState() {
        pendingStartRequestIdentifier = UUID()
        // A fallback scheduled for this session must never fire into the
        // next one: it would stop that recording and submit its half
        // transcript (a quick tap, then a real press within ~2 s).
        finalizeFallbackWorkItem?.cancel()
        finalizeFallbackWorkItem = nil
        dictationSessionGeneration += 1
        activeTranscriptionSession = nil
        captureFirstAudioBuffer.reset()
        hasMicrophoneStartedForCurrentTake = false
        isFinalTranscriptRequestedBeforeSessionStarted = false
        textBeforeSpeechForCurrentTake = nil
        draftCallbacks = nil
        heardTextUpdateCallback = nil
        committedTextUpdateCallback = nil
        activeStartSource = nil
        draftTextBeforeCurrentDictation = ""
        latestRecognizedText = ""
        shouldAutomaticallySubmitFinalDraft = false
        hasFinishedCurrentDictationSession = false
        isPreparingToRecord = false
        isRecordingFromMicrophoneButton = false
        isRecordingFromKeyboardShortcut = false
        isRecordingForFocusedFieldDictation = false
        isRecordingForHandsFree = false
        isFinalizingTranscript = false
        currentAudioPowerLevel = 0
    }

    private func buildTranscriptionKeyterms() -> [String] {
        let baseKeyterms = [
            "elfhub",
            "Codex",
            "Claude",
            "Anthropic",
            "OpenAI",
            "SwiftUI",
            "Xcode",
            "Vercel",
            "Next.js",
            "localhost"
        ]

        // Most important first: services that take only so many keep the
        // front of the list (`TranscriptionKeytermBudget`). The user's own
        // words come first, then a Dictate take's snippet phrases, then the
        // Elfs' names, then elfhub's built-in words.
        let snippetTriggers = activeStartSource == .dictationShortcut ? DictationSnippetStore.shared.triggers : []
        let combinedKeyterms = TranscriptionVocabularyStore.shared.userWords + snippetTriggers + contextualKeyterms + baseKeyterms
        var uniqueNormalizedKeyterms = Set<String>()
        var orderedKeyterms: [String] = []

        for keyterm in combinedKeyterms {
            let trimmedKeyterm = keyterm.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKeyterm.isEmpty else { continue }

            let normalizedKeyterm = trimmedKeyterm.lowercased()
            if uniqueNormalizedKeyterms.contains(normalizedKeyterm) {
                continue
            }

            uniqueNormalizedKeyterms.insert(normalizedKeyterm)
            orderedKeyterms.append(trimmedKeyterm)
        }

        return orderedKeyterms
    }

    private func updateAudioPowerLevel(from audioBuffer: AVAudioPCMBuffer) {
        guard let channelData = audioBuffer.floatChannelData else { return }

        let channelSamples = channelData[0]
        let frameCount = Int(audioBuffer.frameLength)
        guard frameCount > 0 else { return }

        var summedSquares: Float = 0
        for sampleIndex in 0..<frameCount {
            let sample = channelSamples[sampleIndex]
            summedSquares += sample * sample
        }

        let rootMeanSquare = sqrt(summedSquares / Float(frameCount))
        let boostedLevel = min(max(rootMeanSquare * 10.2, 0), 1)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }

            let smoothedAudioPowerLevel = max(
                CGFloat(boostedLevel),
                self.currentAudioPowerLevel * 0.72
            )
            self.currentAudioPowerLevel = smoothedAudioPowerLevel
        }
    }

    /// What the pill says when push-to-talk can't start for a missing permission. Only the pill (and a Dictate take's result)
    /// reads `lastErrorMessage`, so these are written as sentences.
    static let microphonePermissionRequiredMessage = String(
        localized: "Microphone permission is required for push to talk.",
        comment: "Status pill when push-to-talk lacks the microphone permission."
    )
    static let speechRecognitionPermissionRequiredMessage = String(
        localized: "Speech recognition permission is required for push to talk.",
        comment: "Status pill when push-to-talk lacks the speech recognition permission."
    )

    private func requestMicrophoneAndSpeechPermissionsIfNeeded() async -> Bool {
        let hasMicrophonePermission = await requestMicrophonePermissionIfNeeded()
        guard hasMicrophonePermission else {
            lastErrorMessage = Self.microphonePermissionRequiredMessage
            return false
        }

        guard transcriptionProvider.requiresSpeechRecognitionPermission else {
            return true
        }

        let hasSpeechRecognitionPermission = await requestSpeechRecognitionPermissionIfNeeded()
        guard hasSpeechRecognitionPermission else {
            lastErrorMessage = Self.speechRecognitionPermissionRequiredMessage
            return false
        }

        return true
    }

    /// macOS can show the microphone/speech sheet again if we accidentally fan out
    /// multiple permission requests before the first one finishes. We keep exactly
    /// one in-flight request task so rapid repeat presses all await the same result.
    ///
    /// After the task completes, we skip re-requesting for a short cooldown period
    /// so macOS has time to update its authorization cache. This prevents the
    /// permission dialog from popping up again on rapid follow-up presses.
    private func requestMicrophoneAndSpeechPermissionsWithoutDuplicatePrompts() async -> Bool {
        // If a permission request is already in-flight, reuse it.
        if let activePermissionRequestTask {
            return await activePermissionRequestTask.value
        }

        // If we just finished a permission request very recently, skip re-requesting.
        // macOS can briefly report .notDetermined even after the user tapped Allow,
        // so we trust the cached result for a short window.
        if let lastPermissionRequestCompletedAt,
           Date().timeIntervalSince(lastPermissionRequestCompletedAt) < 1.0 {
            return AVCaptureDevice.authorizationStatus(for: .audio) != .denied
                && AVCaptureDevice.authorizationStatus(for: .audio) != .restricted
        }

        let permissionRequestTask = Task { @MainActor in
            await self.requestMicrophoneAndSpeechPermissionsIfNeeded()
        }

        activePermissionRequestTask = permissionRequestTask

        let hasPermissions = await permissionRequestTask.value
        activePermissionRequestTask = nil
        lastPermissionRequestCompletedAt = Date()
        return hasPermissions
    }

    private func requestMicrophonePermissionIfNeeded() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            currentPermissionProblem = nil
            return true
        case .notDetermined:
            let isGranted = await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { isGranted in
                    continuation.resume(returning: isGranted)
                }
            }
            currentPermissionProblem = isGranted ? nil : .microphoneAccessDenied
            return isGranted
        case .denied, .restricted:
            currentPermissionProblem = .microphoneAccessDenied
            return false
        @unknown default:
            currentPermissionProblem = .microphoneAccessDenied
            return false
        }
    }

    private func requestSpeechRecognitionPermissionIfNeeded() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            currentPermissionProblem = nil
            return true
        case .notDetermined:
            let isGranted = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { authorizationStatus in
                    continuation.resume(returning: authorizationStatus == .authorized)
                }
            }
            currentPermissionProblem = isGranted ? nil : .speechRecognitionDenied
            return isGranted
        case .denied, .restricted:
            currentPermissionProblem = .speechRecognitionDenied
            return false
        @unknown default:
            currentPermissionProblem = .speechRecognitionDenied
            return false
        }
    }

    func openRelevantPrivacySettings() {
        let settingsURLString: String

        switch currentPermissionProblem {
        case .microphoneAccessDenied:
            settingsURLString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .speechRecognitionDenied:
            settingsURLString = "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition"
        case nil:
            settingsURLString = "x-apple.systempreferences:com.apple.preference.security"
        }

        guard let settingsURL = URL(string: settingsURLString) else { return }
        NSWorkspace.shared.open(settingsURL)
    }

    private func userFacingErrorMessage(from error: Error, fallback: String) -> String {
        if let localizedError = error as? LocalizedError,
           let errorDescription = localizedError.errorDescription?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !errorDescription.isEmpty {
            return errorDescription
        }

        let errorDescription = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if !errorDescription.isEmpty,
           errorDescription != "The operation couldn’t be completed." {
            return errorDescription
        }

        return fallback
    }
}
