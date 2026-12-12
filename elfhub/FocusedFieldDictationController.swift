//
//  FocusedFieldDictationController.swift
//  elfhub
//
//  Runs a Dictate take from the key press to the words in the field:
//   1. The Dictate key's presses (GlobalPushToTalkShortcutMonitor) go
//      through DictationKeyGesture: start, finish or throw away.
//   2. Start: refused while an Elf acts on the screen; otherwise the Elf
//      stops talking (so the microphone doesn't hear it), the app in front
//      and its focused field are noted, and recording starts with the same
//      speech recognition as push-to-talk. The pill appears after 150 ms, so
//      fn + arrow doesn't flash it.
//   3. Finish: the words are (optionally) cleaned up, typed into that field
//      by FocusedFieldTextInserter, and logged — length only — in the
//      action log. The text is kept in memory for Copy in the menu bar panel,
//      never in a chat.
//  No Elf takes part: no screenshot, no chat, no turn. Owned by
//  CompanionManager, which hands it the key events and Esc.
//

import AppKit
import Combine
import Foundation

@MainActor
final class FocusedFieldDictationController: ObservableObject {

    // MARK: Settings (mirrors of DictationSettings, for the views)

    @Published private(set) var dictationShortcutOption: BuddyPushToTalkShortcut.ShortcutOption? = DictationSettings.currentShortcutOption
    @Published private(set) var keyBehavior: DictationKeyBehavior = DictationSettings.keyBehavior
    @Published private(set) var isCleanupEnabled: Bool = DictationSettings.isCleanupEnabled
    @Published private(set) var isPasteFallbackEnabled: Bool = DictationSettings.isPasteFallbackEnabled

    // MARK: State

    /// A take is recording, or its words are on their way into the field.
    /// Esc is watched while it's true.
    @Published private(set) var isTakeActive = false
    /// The last take's words, kept only in memory for Copy in the menu bar
    /// panel (a take that couldn't be typed waits there).
    @Published private(set) var lastDictationText: String?
    /// True when the last take's words weren't typed.
    @Published private(set) var lastDictationWasNotTyped = false

    // MARK: Collaborators

    private let buddyDictationManager: BuddyDictationManager
    private let companionEventBus: CompanionEventBus

    /// Why a take can't start now (shown in the pill), or nil when it can.
    var reasonDictationCannotStart: () -> String? = { nil }
    /// Called as a take starts: stop the Elf talking.
    var prepareForTake: () -> Void = {}
    /// Cleans up the words when cleanup is on; returns the text to type and
    /// a note for the pill when it fell back to the raw words. Set by
    /// CompanionManager.
    var cleanUpTranscript: ((_ rawTranscript: String, _ target: DictationTarget?) async -> DictationCleanupResult)?
    /// The push-to-talk key, which the Dictate key must not clash with.
    var currentPushToTalkShortcutOption: () -> BuddyPushToTalkShortcut.ShortcutOption = { BuddyPushToTalkShortcut.currentShortcutOption }

    // MARK: Take state

    private var keyGesture = DictationKeyGesture()
    /// Identifies the take now running, so a late callback from an earlier
    /// take never ends this one.
    private var currentTakeIdentifier = UUID()
    private var pendingStartTask: Task<Void, Never>?
    private var deliveryTask: Task<Void, Never>?
    private var targetCaptureTask: Task<DictationTarget?, Never>?
    private var pillDelayTask: Task<Void, Never>?
    private var takeCapTimer: Timer?
    private var hasShownPillForCurrentTake = false
    /// Esc, a chord, a slip or a mode change: type nothing, say nothing.
    private var wasCurrentTakeDiscarded = false
    /// The take was finished before the microphone was recording.
    private var wasFinishedBeforeRecordingStarted = false
    /// What elfhub last typed, and where: for spacing the next take.
    private var lastInsertion: (processIdentifier: pid_t, role: String?, insertedText: String)?

    /// Where a take's time goes, in the unified log; separate from the
    /// Elf turns' timeline so their numbers keep their meaning.
    private let dictationLatencyTimeline = CompanionTurnLatencyTimeline()

    /// The pill waits this long, so fn + arrow and slips never flash it.
    static let pillDelaySeconds: TimeInterval = 0.15

    init(buddyDictationManager: BuddyDictationManager, companionEventBus: CompanionEventBus) {
        self.buddyDictationManager = buddyDictationManager
        self.companionEventBus = companionEventBus
    }

    // MARK: Settings

    func setDictationShortcutOption(_ requestedShortcutOption: BuddyPushToTalkShortcut.ShortcutOption?) {
        cancelTake()
        dictationShortcutOption = DictationSettings.setShortcutOption(
            requestedShortcutOption,
            pushToTalkShortcutOption: currentPushToTalkShortcutOption()
        )
    }

    /// Push-to-talk moved: keep the Dictate key off its keys.
    func pushToTalkShortcutChanged(to pushToTalkShortcutOption: BuddyPushToTalkShortcut.ShortcutOption) {
        guard let dictationShortcutOption, dictationShortcutOption.conflicts(with: pushToTalkShortcutOption) else { return }
        cancelTake()
        self.dictationShortcutOption = DictationSettings.setShortcutOption(
            dictationShortcutOption,
            pushToTalkShortcutOption: pushToTalkShortcutOption
        )
    }

    func setKeyBehavior(_ newKeyBehavior: DictationKeyBehavior) {
        DictationSettings.keyBehavior = newKeyBehavior
        keyBehavior = newKeyBehavior
    }

    func setCleanupEnabled(_ isEnabled: Bool) {
        DictationSettings.isCleanupEnabled = isEnabled
        isCleanupEnabled = isEnabled
    }

    func setPasteFallbackEnabled(_ isEnabled: Bool) {
        DictationSettings.isPasteFallbackEnabled = isEnabled
        isPasteFallbackEnabled = isEnabled
    }

    func copyLastDictationToClipboard() {
        guard let lastDictationText else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lastDictationText, forType: .string)
    }

    // MARK: Key events

    func handle(_ keyEvent: DictationKeyGesture.KeyEvent) {
        let takeAction = keyGesture.handle(keyEvent, atTime: ProcessInfo.processInfo.systemUptime, keyBehavior: keyBehavior)
        perform(takeAction)
        // A quick tap in tap mode: the take goes on hands-free, and the pill
        // says how to stop it.
        if keyEvent == .released, takeAction == .none, keyGesture.isHandsFree, isTakeActive {
            pillDelayTask?.cancel()
            showListeningPill()
        }
    }

    /// Esc: the take is thrown away (typing in progress stops too).
    func cancelTakeOnEscape() {
        _ = keyGesture.handle(.escapePressed, atTime: ProcessInfo.processInfo.systemUptime, keyBehavior: keyBehavior)
        cancelTake()
    }

    /// Throws the take away without a word: Esc, a mode change, a setting change.
    func cancelTake() {
        keyGesture.takeEndedElsewhere()
        guard isTakeActive else { return }
        wasCurrentTakeDiscarded = true
        stopRecording(discarding: true)
        deliveryTask?.cancel()
        // A take being typed ends when its typing stops; any other ends now.
        if deliveryTask == nil && isTakeActive {
            endTake(resultMessage: nil)
        }
    }

    private func perform(_ takeAction: DictationKeyGesture.TakeAction) {
        switch takeAction {
        case .none:
            break
        case .startTake:
            startTake()
        case .finishTake:
            finishRecording()
        case .discardTake:
            guard isTakeActive else { return }
            wasCurrentTakeDiscarded = true
            stopRecording(discarding: true)
        }
    }

    // MARK: Starting

    private func startTake() {
        // The last take is still being typed: this press does nothing.
        guard !isTakeActive else {
            keyGesture.takeEndedElsewhere()
            return
        }
        if let refusalReason = buddyDictationManager.isDictationInProgress
            ? "still finishing what you said. try again in a moment"
            : reasonDictationCannotStart() {
            keyGesture.takeEndedElsewhere()
            companionEventBus.emit(.hintRequested(refusalReason))
            return
        }

        let takeIdentifier = UUID()
        currentTakeIdentifier = takeIdentifier
        isTakeActive = true
        hasShownPillForCurrentTake = false
        wasCurrentTakeDiscarded = false
        wasFinishedBeforeRecordingStarted = false
        dictationLatencyTimeline.startTurn(trigger: .dictateKeyPressed)
        prepareForTake()

        // Note the app and field now: that's where the words go.
        targetCaptureTask = Task { @MainActor [unowned self] in
            if let frontmostApplication = NSWorkspace.shared.frontmostApplication,
               frontmostApplication.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                let processIdentifier = frontmostApplication.processIdentifier
                // Chromium and Electron build their Accessibility tree only
                // when asked; asking now gives them the whole take to do it.
                await Task.detached(priority: .userInitiated) {
                    AccessibilitySnapshotter.enableManualAccessibilityOnce(
                        applicationElement: AXUIElementCreateApplication(processIdentifier),
                        processIdentifier: processIdentifier
                    )
                }.value
            }
            let capturedTarget = await DictationTarget.captureFrontmost(
                maximumCharactersBeforeCaret: FocusedFieldTextInserter.maximumCharactersBeforeCaret
            )
            // The text before the caret helps speech recognition with names
            // and capitals (ElevenLabs' previous_text), if it's still in time.
            let textBeforeCaret = capturedTarget?.isElfhubItself == true
                ? DictationTarget.textBeforeCaretInElfhubTextView(maximumCharacterCount: FocusedFieldTextInserter.maximumCharactersBeforeCaret)
                : capturedTarget?.focusedTextFieldContext?.textBeforeCaret
            if let textBeforeCaret, !textBeforeCaret.isEmpty, self.isTakeActive, self.currentTakeIdentifier == takeIdentifier {
                self.buddyDictationManager.provideTextBeforeSpeechForCurrentTake(textBeforeCaret)
            }
            return capturedTarget
        }

        pillDelayTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.pillDelaySeconds * 1_000_000_000))
            guard let self, !Task.isCancelled, self.keyGesture.isTakeActive, self.isTakeActive else { return }
            self.showListeningPill()
        }

        takeCapTimer?.invalidate()
        takeCapTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.perform(self.keyGesture.handleTimePassing(currentTime: ProcessInfo.processInfo.systemUptime))
            }
        }

        pendingStartTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.buddyDictationManager.startFocusedFieldDictation(
                onMicrophoneStarted: { [weak self] in
                    self?.dictationLatencyTimeline.mark(.microphoneReady)
                },
                onHeardTextUpdate: { [weak self] heardText in
                    self?.dictationLatencyTimeline.mark(.firstHeardText)
                    self?.companionEventBus.emit(.heardTextUpdated(heardText))
                },
                onTakeEnded: { [weak self] transcriptText in
                    guard let self, self.currentTakeIdentifier == takeIdentifier, self.isTakeActive else { return }
                    self.recordingEnded(withTranscript: transcriptText)
                }
            )
        }
    }

    private func showListeningPill() {
        hasShownPillForCurrentTake = true
        let handsFreeStopHint = keyGesture.isHandsFree
            ? "tap \(dictationShortcutOption?.displayText ?? "the key") to stop"
            : nil
        companionEventBus.emit(.dictationListening(handsFreeStopHint: handsFreeStopHint))
    }

    // MARK: Stopping

    private func finishRecording() {
        guard isTakeActive, deliveryTask == nil else { return }
        if !buddyDictationManager.hasMicrophoneStartedForCurrentTake {
            // Still asking for the microphone: nothing was recorded. (Once
            // it's on, a take let go while speech recognition connects is
            // still transcribed.)
            wasFinishedBeforeRecordingStarted = true
            stopRecording(discarding: true)
            return
        }
        if hasShownPillForCurrentTake {
            companionEventBus.emit(.dictationWorking(label: "transcribing"))
        }
        buddyDictationManager.stopFocusedFieldDictation()
    }

    private func stopRecording(discarding: Bool) {
        if discarding || !buddyDictationManager.hasMicrophoneStartedForCurrentTake {
            pendingStartTask?.cancel()
        }
        if discarding {
            if buddyDictationManager.currentTakePurpose == .typeIntoFocusedField {
                buddyDictationManager.cancelCurrentDictation(preserveDraftText: false)
            }
        } else {
            buddyDictationManager.stopFocusedFieldDictation()
        }
    }

    /// The dictation manager's take is over: `transcriptText` is "" when
    /// nothing was heard, it was cancelled, or it failed.
    private func recordingEnded(withTranscript transcriptText: String) {
        takeCapTimer?.invalidate()
        takeCapTimer = nil
        pillDelayTask?.cancel()
        pendingStartTask = nil
        keyGesture.takeEndedElsewhere()

        if wasCurrentTakeDiscarded {
            endTake(resultMessage: nil)
            return
        }
        // A list of expected words recited over silence isn't speech.
        let transcriptWithoutRecitedWords = TranscriptionEchoFilter.filteredTranscript(
            transcriptText,
            sentKeyterms: buddyDictationManager.keytermsSentForLatestTake,
            userWords: TranscriptionVocabularyStore.shared.userWords
        )
        let trimmedTranscript = transcriptWithoutRecitedWords.trimmingCharacters(in: .whitespacesAndNewlines)
        dictationLatencyTimeline.mark(.transcriptReady)
        guard !trimmedTranscript.isEmpty else {
            let resultMessage: String?
            if let dictationErrorMessage = buddyDictationManager.lastErrorMessage {
                resultMessage = dictationErrorMessage
            } else if wasFinishedBeforeRecordingStarted {
                resultMessage = "the microphone wasn't ready yet. hold the key a little longer"
            } else {
                resultMessage = hasShownPillForCurrentTake ? DictationInsertionRefusal.nothingToInsert.userFacingExplanation : nil
            }
            endTake(resultMessage: resultMessage)
            return
        }

        deliveryTask = Task { @MainActor [weak self] in
            await self?.deliver(trimmedTranscript)
        }
    }

    // MARK: Delivering

    private func deliver(_ transcript: String) async {
        var target: DictationTarget?
        if let targetCaptureTask {
            target = await targetCaptureTask.value
        }
        targetCaptureTask = nil

        var textToInsert = transcript
        var cleanupNote: String?
        if isCleanupEnabled, let cleanUpTranscript {
            companionEventBus.emit(.dictationWorking(label: "cleaning up"))
            let cleanupResult = await cleanUpTranscript(transcript, target)
            textToInsert = cleanupResult.textToInsert
            cleanupNote = cleanupResult.noteForThePill
            dictationLatencyTimeline.mark(.cleanupFinished)
        }
        guard !Task.isCancelled, !wasCurrentTakeDiscarded else {
            endTake(resultMessage: nil)
            return
        }

        lastDictationText = textToInsert
        guard let target else {
            lastDictationWasNotTyped = true
            recordInActionLog(insertionOutcome: .refused(.noTextField), textToInsert: textToInsert, target: nil)
            endTake(resultMessage: DictationInsertionRefusal.noTextField.userFacingExplanation)
            return
        }

        companionEventBus.emit(.dictationWorking(label: "typing"))
        let focusedRole = target.focusedTextFieldContext?.elementFacts.role
        let lastTextInsertedIntoSameField = lastInsertion.flatMap { lastInsertion in
            lastInsertion.processIdentifier == target.processIdentifier && lastInsertion.role == focusedRole
                ? lastInsertion.insertedText
                : nil
        }
        let insertionOutcome = await FocusedFieldTextInserter.insert(
            textToInsert,
            into: target,
            lastTextInsertedIntoSameField: lastTextInsertedIntoSameField,
            isPasteFallbackEnabled: isPasteFallbackEnabled,
            shouldContinue: { [weak self] in
                guard let self else { return false }
                return !self.wasCurrentTakeDiscarded
            }
        )

        recordInActionLog(insertionOutcome: insertionOutcome, textToInsert: textToInsert, target: target)

        switch insertionOutcome {
        case let .inserted(_, insertedText):
            dictationLatencyTimeline.mark(.textInserted)
            lastInsertion = (target.processIdentifier, focusedRole, insertedText)
            lastDictationWasNotTyped = false
            endTake(resultMessage: cleanupNote ?? (target.isElfhubItself ? nil : "typed into \(target.applicationName ?? "the app")"))
        case let .refused(refusal):
            lastDictationWasNotTyped = true
            endTake(resultMessage: refusal.userFacingExplanation)
        case .failed:
            lastDictationWasNotTyped = true
            endTake(resultMessage: wasCurrentTakeDiscarded ? nil : "couldn't type here. copy it from the menu bar")
        }
    }

    private func endTake(resultMessage: String?) {
        takeCapTimer?.invalidate()
        takeCapTimer = nil
        pillDelayTask?.cancel()
        pendingStartTask = nil
        deliveryTask = nil
        targetCaptureTask = nil
        isTakeActive = false
        companionEventBus.emit(.dictationFinished(resultMessage: resultMessage))
    }

    /// One action-log entry per take: where, how, and how long — never the
    /// words.
    private func recordInActionLog(insertionOutcome: DictationInsertionOutcome, textToInsert: String, target: DictationTarget?) {
        ComputerUseAuditLog.shared.record(DictationActionLogEntry.make(
            insertionOutcome: insertionOutcome,
            textToInsert: textToInsert,
            target: target,
            wasTakeDiscarded: wasCurrentTakeDiscarded,
            date: Date()
        ))
    }
}

/// A Dictate take's one action-log entry: where it went, how, and how many
/// characters — never the words. Pure, so it can be tested.
enum DictationActionLogEntry {
    static func make(
        insertionOutcome: DictationInsertionOutcome,
        textToInsert: String,
        target: DictationTarget?,
        wasTakeDiscarded: Bool,
        date: Date
    ) -> ComputerUseAuditEntry {
        let focusedElementFacts = target?.focusedTextFieldContext?.elementFacts
        let actionSummary: String
        let auditOutcome: ComputerUseAuditOutcome
        let decision: String
        switch insertionOutcome {
        case let .inserted(method, insertedText):
            actionSummary = "dictated \(insertedText.count) characters (\(logName(of: method)))"
            auditOutcome = .performed
            decision = "proceed: the user's own words, on their Dictate key"
        case let .refused(refusal):
            actionSummary = "dictated \(textToInsert.count) characters, not typed"
            auditOutcome = .handedToUser
            decision = "user's step: \(refusal.userFacingExplanation)"
        case .failed:
            actionSummary = "dictated \(textToInsert.count) characters, not typed"
            auditOutcome = wasTakeDiscarded ? .stoppedByUser : .notPerformed
            decision = "proceed: the user's own words, on their Dictate key"
        }
        return ComputerUseAuditEntry(
            date: date,
            actionKind: "dictate",
            actionSummary: actionSummary,
            targetRole: focusedElementFacts?.role,
            targetTitle: nil,
            targetApplicationBundleIdentifier: target?.bundleIdentifier,
            webPageHost: focusedElementFacts?.webPageHost,
            frontmostApplicationBundleIdentifier: target?.bundleIdentifier,
            consentDecision: decision,
            approvalProvenance: nil,
            outcome: auditOutcome
        )
    }

    static func logName(of method: DictationInsertionMethod) -> String {
        switch method {
        case .insertIntoElfhubTextView: return "into elfhub"
        case .accessibilityInsert: return "accessibility insert"
        case .paste: return "pasted"
        case .typeCharacters: return "typed"
        }
    }
}

/// What cleanup gives back: the text to type (the raw words when cleanup
/// failed or was refused), and a short note for the pill when it fell back.
struct DictationCleanupResult: Equatable {
    let textToInsert: String
    let noteForThePill: String?
}
