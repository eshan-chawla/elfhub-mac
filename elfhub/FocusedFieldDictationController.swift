//
//  FocusedFieldDictationController.swift
//  elfhub
//
//  Runs a Dictate take from the key press to the words in the field:
//   1. The Dictate key's presses (GlobalPushToTalkShortcutMonitor) go
//      through DictationKeyGesture: start, finish or throw away.
//   2. Start: key-down only waits. Once the key has been held alone for
//      150 ms (so fn + arrow and Option + arrow start nothing and never flash
//      the pill) the take is refused while an Elf acts on the screen;
//      otherwise the Elf stops talking (so the microphone doesn't hear it),
//      the app in front and its focused field are noted, recording starts with
//      the same speech recognition as push-to-talk, and the pill appears.
//   3. Finish: the words are (optionally) cleaned up, typed into that field
//      by FocusedFieldTextInserter, and logged — length only — in the
//      action log. The text is kept in memory for Copy in the menu bar panel,
//      never in a chat.
//  No Elf takes part: no screenshot, no chat, no turn. Owned by
//  CompanionManager, which hands it the key events and Esc.
//

import AppKit
import Carbon
import Combine
import Foundation

@MainActor
final class FocusedFieldDictationController: ObservableObject {

    // MARK: Settings (mirrors of DictationSettings, for the views)

    @Published private(set) var dictationShortcutOption: BuddyPushToTalkShortcut.ShortcutOption? = DictationSettings.currentShortcutOption
    @Published private(set) var keyBehavior: DictationKeyBehavior = DictationSettings.keyBehavior
    @Published private(set) var isCleanupEnabled: Bool = DictationSettings.isCleanupEnabled
    @Published private(set) var cleanupModelChoice: DictationCleanupModelChoice = DictationSettings.cleanupModelChoice
    @Published private(set) var cleanupOllamaModelName: String? = DictationSettings.cleanupOllamaModelName
    @Published private(set) var isPasteFallbackEnabled: Bool = DictationSettings.isPasteFallbackEnabled
    @Published private(set) var typingTiming: DictationTypingTiming = DictationSettings.typingTiming
    @Published private(set) var learnsFromCorrections: Bool = DictationSettings.learnsFromCorrections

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
    /// Called as a take starts with cleanup on: a model on this Mac starts
    /// loading while the user speaks. Set by CompanionManager.
    var warmUpCleanupModel: () -> Void = {}
    /// True while an Elf is listening, thinking, talking or acting: the pill
    /// is theirs, so a learned-words note waits for none of it.
    var isElfUsingThePill: () -> Bool = { false }
    /// The push-to-talk key, which the Dictate key must not clash with.
    var currentPushToTalkShortcutOption: () -> BuddyPushToTalkShortcut.ShortcutOption = { BuddyPushToTalkShortcut.currentShortcutOption }

    // MARK: Take state

    private(set) var keyGesture = DictationKeyGesture()
    /// Identifies the take now running, so a late callback from an earlier
    /// take never ends this one.
    private(set) var currentTakeIdentifier = UUID()
    private var pendingStartTask: Task<Void, Never>?
    private var deliveryTask: Task<Void, Never>?
    /// Internal so tests can stand in the app and field the take began in.
    var targetCaptureTask: Task<DictationTarget?, Never>?
    /// Type as I speak, for the take now running; nil when it types when
    /// let go.
    /// Internal so tests can stand in a typer that already typed.
    var liveTyper: FocusedFieldLiveTyper?
    /// Learn from my corrections: reads the last take's field for 30 s.
    private let correctionWatcher: DictationCorrectionWatcher
    private var computerUseRunStartCancellable: AnyCancellable?
    private var elfTurnStartCancellable: AnyCancellable?
    /// Waits for the Dictate key to have been held alone, then begins the
    /// take. Tests await its value.
    private(set) var takeStartGateTask: Task<Void, Never>?
    private var takeCapTimer: Timer?
    private var hasShownPillForCurrentTake = false
    /// Esc, a chord, a slip or a mode change: type nothing, say nothing.
    private var wasCurrentTakeDiscarded = false
    /// The take's one action-log entry was already recorded (so a discarded
    /// take that typed words is never logged twice).
    private var hasRecordedActionLogEntryForCurrentTake = false
    /// Where the take's action-log entry goes. Tests replace it so the real
    /// action log is never touched.
    var recordActionLogEntry: (ComputerUseAuditEntry) -> Void = { ComputerUseAuditLog.shared.record($0) }
    /// The take was finished before the microphone was recording.
    private var wasFinishedBeforeRecordingStarted = false
    /// What elfhub last typed, and where: for spacing the next take.
    private var lastInsertion: (processIdentifier: pid_t, role: String?, insertedText: String)?

    /// Where a take's time goes, in the unified log; separate from the
    /// Elf turns' timeline so their numbers keep their meaning.
    private let dictationLatencyTimeline = CompanionTurnLatencyTimeline()

    /// The key must be held alone this long before anything starts (the Elf
    /// stops talking, the microphone and speech service start, the pill
    /// shows), so fn + arrow and Option + arrow never flash or start a take.
    static let pillDelaySeconds: TimeInterval = 0.15

    /// Returns after the key has been held for `pillDelaySeconds`; throws when
    /// cancelled. Tests replace it with a delay they release by hand.
    var waitUntilKeyHasBeenHeldAlone: () async throws -> Void = {
        try await Task.sleep(nanoseconds: UInt64(FocusedFieldDictationController.pillDelaySeconds * 1_000_000_000))
    }

    /// The time the key gesture is given for each event. Tests set a fixed
    /// clock, so a slow test machine never turns a tap into a hold.
    var currentUptimeSeconds: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    /// Replaces the rest of a take's start once it has begun: noting the
    /// target, the live typer, the 10-minute cap timer and the speech session.
    /// Tests set it so no microphone or other app is touched.
    var beginRecordingAndTargetCapture: ((_ takeIdentifier: UUID) -> Void)?

    /// Whether Secure Event Input is on (a password field has focus
    /// somewhere). Tests replace it, so no test depends on the Mac's state.
    var isSecureEventInputEnabled: () -> Bool = { IsSecureEventInputEnabled() }

    /// Checked between typed characters while words are typed as they are
    /// said: the take must still be this one, not thrown away, and Secure
    /// Event Input still off (a password field may have taken focus).
    func shouldKeepTypingAsYouSpeak(takeIdentifier: UUID) -> Bool {
        !wasCurrentTakeDiscarded && currentTakeIdentifier == takeIdentifier && !isSecureEventInputEnabled()
    }

    /// The same, for the words put in once the take is finished.
    func shouldKeepInsertingFinishedTake() -> Bool {
        !wasCurrentTakeDiscarded && !isSecureEventInputEnabled()
    }

    /// `initialKeyBehavior` and `initialIsCleanupEnabled` default to the saved
    /// settings; tests pass their own so they never write shared stored state.
    init(
        buddyDictationManager: BuddyDictationManager,
        companionEventBus: CompanionEventBus,
        initialKeyBehavior: DictationKeyBehavior = DictationSettings.keyBehavior,
        initialIsCleanupEnabled: Bool = DictationSettings.isCleanupEnabled,
        initialLearnsFromCorrections: Bool = DictationSettings.learnsFromCorrections,
        // Nil: the live watcher (tests pass one with a fake field).
        correctionWatcher: DictationCorrectionWatcher? = nil
    ) {
        self.correctionWatcher = correctionWatcher ?? DictationCorrectionWatcher()
        self.buddyDictationManager = buddyDictationManager
        self.companionEventBus = companionEventBus
        self.keyBehavior = initialKeyBehavior
        self.isCleanupEnabled = initialIsCleanupEnabled
        self.learnsFromCorrections = initialLearnsFromCorrections
        self.correctionWatcher.onWordsLearned = { [weak self] addedWords in
            // Said in the pill only while nothing else is using it.
            guard let self, !self.isTakeActive, !self.buddyDictationManager.isDictationInProgress,
                  !self.isElfUsingThePill() else { return }
            let addedWordsList = addedWords.joined(separator: ", ")
            self.companionEventBus.emit(.hintRequested(
                String(
                    localized: "Added to words to recognize: \(addedWordsList).",
                    comment: "Status pill: words learned from the user's corrections."
                )
            ))
        }
        // Any Elf turn, spoken or typed, main or side, may edit the field.
        elfTurnStartCancellable = companionEventBus.events.sink { [weak self] event in
            if case .turnStarted = event { self?.correctionWatcher.stopWatching() }
        }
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

    /// The user's language model, or a model on this Mac by its Ollama name.
    func setCleanupModel(choice: DictationCleanupModelChoice, ollamaModelName: String?) {
        DictationSettings.cleanupModelChoice = choice
        cleanupModelChoice = choice
        if let ollamaModelName {
            DictationSettings.cleanupOllamaModelName = ollamaModelName
            cleanupOllamaModelName = ollamaModelName
        }
    }

    func setPasteFallbackEnabled(_ isEnabled: Bool) {
        DictationSettings.isPasteFallbackEnabled = isEnabled
        isPasteFallbackEnabled = isEnabled
    }

    func setLearnsFromCorrections(_ isEnabled: Bool) {
        DictationSettings.learnsFromCorrections = isEnabled
        learnsFromCorrections = isEnabled
        if !isEnabled {
            correctionWatcher.stopWatching()
        }
    }

    /// A push-to-talk press ends the watch: the user has moved on.
    func stopWatchingCorrections() {
        correctionWatcher.stopWatching()
    }

    /// A screen run ends the watch: the screen agent's edits to the field
    /// are not the user's corrections.
    func endCorrectionWatchWhenAComputerUseRunStarts(isRunActive: AnyPublisher<Bool, Never>) {
        computerUseRunStartCancellable = isRunActive
            .removeDuplicates()
            .filter { $0 }
            .sink { [weak self] _ in self?.correctionWatcher.stopWatching() }
    }

    func setTypingTiming(_ newTypingTiming: DictationTypingTiming) {
        DictationSettings.typingTiming = newTypingTiming
        typingTiming = newTypingTiming
    }

    /// Whether the chosen speech service can type as it's said.
    var canTypeAsYouSpeakWithCurrentSpeechService: Bool {
        buddyDictationManager.canTranscriptionProviderCommitTextWhileSpeaking
    }

    func copyLastDictationToClipboard() {
        guard let lastDictationText else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lastDictationText, forType: .string)
    }

    // MARK: Key events

    func handle(_ keyEvent: DictationKeyGesture.KeyEvent) {
        let takeAction = keyGesture.handle(keyEvent, atTime: currentUptimeSeconds(), keyBehavior: keyBehavior)
        perform(takeAction)
        // A quick tap in tap mode: the take goes on hands-free, and the pill
        // says how to stop it. This runs both before the delay (the wait is
        // still pending: the key was held alone, so the take begins now) and
        // after it (the wait already began this press's take).
        if keyEvent == .released, takeAction == .none, keyGesture.isHandsFree {
            let waitWasStillPending = takeStartGateTask != nil
            takeStartGateTask?.cancel()
            if waitWasStillPending {
                // A press refused (the last take is still finishing) shows nothing.
                if beginTakeIfKeyWasHeldAlone() {
                    showListeningPill()
                }
            } else if isTakeActive {
                showListeningPill()
            }
        }
        if keyEvent == .released {
            takeStartGateTask?.cancel()
            takeStartGateTask = nil
        }
    }

    /// Esc: the take is thrown away (typing in progress stops too).
    func cancelTakeOnEscape() {
        _ = keyGesture.handle(.escapePressed, atTime: currentUptimeSeconds(), keyBehavior: keyBehavior)
        cancelTake()
    }

    /// Throws the take away without a word: Esc, a mode change, a setting change.
    func cancelTake() {
        takeStartGateTask?.cancel()
        takeStartGateTask = nil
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
            // Finished before the take began (the clock was held back):
            // nothing was started, so nothing is typed.
            takeStartGateTask?.cancel()
            takeStartGateTask = nil
            finishRecording()
        case .discardTake:
            takeStartGateTask?.cancel()
            takeStartGateTask = nil
            guard isTakeActive else { return }
            wasCurrentTakeDiscarded = true
            stopRecording(discarding: true)
        }
    }

    // MARK: Starting

    /// Key down only waits: nothing starts until the key has been held alone
    /// for `pillDelaySeconds`. Another key, a release or Esc before then ends
    /// the wait with nothing started.
    private func startTake() {
        takeStartGateTask?.cancel()
        takeStartGateTask = Task { @MainActor [weak self] in
            do {
                try await self?.waitUntilKeyHasBeenHeldAlone()
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            if self.beginTakeIfKeyWasHeldAlone() {
                self.showListeningPill()
            }
        }
    }

    /// True only when a take really began. The caller cancels the wait first
    /// when it isn't the wait itself (a task must not cancel itself).
    private func beginTakeIfKeyWasHeldAlone() -> Bool {
        takeStartGateTask = nil
        guard keyGesture.isTakeActive else { return false }
        return beginTake()
    }

    /// False when the press was refused and nothing started.
    private func beginTake() -> Bool {
        // The last take is still being typed: this press does nothing.
        guard !isTakeActive else {
            keyGesture.takeEndedElsewhere()
            return false
        }
        if let refusalReason = buddyDictationManager.isDictationInProgress
            ? String(
                localized: "Still finishing what you said. Try again in a moment.",
                comment: "Status pill: Dictate pressed while the last take is still finishing."
            )
            : reasonDictationCannotStart() {
            keyGesture.takeEndedElsewhere()
            companionEventBus.emit(.hintRequested(refusalReason))
            return false
        }
        // The last take's field is no longer watched once a new one starts.
        correctionWatcher.stopWatching()

        let takeIdentifier = UUID()
        currentTakeIdentifier = takeIdentifier
        isTakeActive = true
        hasShownPillForCurrentTake = false
        wasCurrentTakeDiscarded = false
        hasRecordedActionLogEntryForCurrentTake = false
        wasFinishedBeforeRecordingStarted = false
        dictationLatencyTimeline.startTurn(trigger: .dictateKeyPressed)
        prepareForTake()
        if isCleanupEnabled {
            warmUpCleanupModel()
        }

        if let beginRecordingAndTargetCapture {
            beginRecordingAndTargetCapture(takeIdentifier)
            return true
        }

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
            // and capitals (ElevenLabs' previous_text), if it's still in time;
            // never from a privacy-blocked app or a private website.
            let textBeforeCaret = DictationPrivacyGate.textBeforeSpeech(for: capturedTarget)
            if let textBeforeCaret, !textBeforeCaret.isEmpty, self.isTakeActive, self.currentTakeIdentifier == takeIdentifier {
                self.buddyDictationManager.provideTextBeforeSpeechForCurrentTake(textBeforeCaret)
            }
            return capturedTarget
        }

        let typesAsItsSaid = DictationTypingTiming.effectiveTiming(
            chosenTiming: typingTiming,
            canCommitTextWhileSpeaking: canTypeAsYouSpeakWithCurrentSpeechService
        ) == .asYouSpeak
        liveTyper = typesAsItsSaid
            ? FocusedFieldLiveTyper(
                targetCaptureTask: targetCaptureTask,
                lastTextInsertedIntoSameField: { [weak self] target in
                    self?.lastTextInsertedIntoSameField(as: target)
                },
                shouldContinue: { [weak self] in
                    self?.shouldKeepTypingAsYouSpeak(takeIdentifier: takeIdentifier) ?? false
                }
            )
            : nil

        takeCapTimer?.invalidate()
        takeCapTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.perform(self.keyGesture.handleTimePassing(currentTime: self.currentUptimeSeconds()))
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
                onCommittedTextUpdate: typesAsItsSaid ? { [weak self] committedText in
                    // Only while the take is still being said: once it's
                    // let go, the rest goes in with the final words.
                    guard let self, self.currentTakeIdentifier == takeIdentifier, self.isTakeActive,
                          self.deliveryTask == nil, !self.wasCurrentTakeDiscarded else { return }
                    self.liveTyper?.committedTextChanged(committedText)
                } : nil,
                onTakeEnded: { [weak self] transcriptText in
                    guard let self, self.currentTakeIdentifier == takeIdentifier, self.isTakeActive else { return }
                    self.recordingEnded(withTranscript: transcriptText)
                }
            )
        }
        return true
    }

    private func showListeningPill() {
        hasShownPillForCurrentTake = true
        let handsFreeStopHint: String?
        if !keyGesture.isHandsFree {
            handsFreeStopHint = nil
        } else if let dictationShortcutName = dictationShortcutOption?.displayText {
            handsFreeStopHint = String(
                localized: "Tap \(dictationShortcutName) to stop.",
                comment: "Status pill: hands-free dictation; the key's name."
            )
        } else {
            handsFreeStopHint = String(
                localized: "Tap the key to stop.",
                comment: "Status pill: hands-free dictation when the key has no name."
            )
        }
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
            companionEventBus.emit(.dictationWorking(label: String(
                localized: "Transcribing…",
                comment: "Status pill: dictation turning speech into text."
            )))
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
                resultMessage = String(
                    localized: "The microphone wasn't ready yet. Hold the key a little longer.",
                    comment: "Status pill: Dictate key released before recording began."
                )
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

    /// Internal so tests can deliver a finished take without a microphone.
    func deliver(_ transcript: String) async {
        var target: DictationTarget?
        if let targetCaptureTask {
            target = await targetCaptureTask.value
        }
        targetCaptureTask = nil

        // Words still going in as they were said finish first, so nothing
        // is typed twice.
        await liveTyper?.waitForTypingInProgress()
        let typedWhileSpeaking = liveTyper?.hasTypedAnything == true

        var cleanedText: String?
        var cleanupNote: String?
        if isCleanupEnabled, let cleanUpTranscript {
            companionEventBus.emit(.dictationWorking(label: String(
                localized: "Cleaning up…",
                comment: "Status pill: dictation cleaning up the words."
            )))
            let cleanupResult = await cleanUpTranscript(transcript, target)
            cleanedText = cleanupResult.textToInsert
            cleanupNote = cleanupResult.noteForThePill
            dictationLatencyTimeline.mark(.cleanupFinished)
        }
        guard !Task.isCancelled, !wasCurrentTakeDiscarded else {
            endTake(resultMessage: nil)
            return
        }

        // Spoken snippets go in after cleanup, so the saved text is typed
        // exactly as saved (DictationSnippets.swift).
        let textToInsert = DictationSnippetExpander.textToType(
            rawTranscript: transcript,
            cleanedText: cleanedText,
            snippets: DictationSnippetStore.shared.snippets
        )
        lastDictationText = textToInsert
        guard let target else {
            lastDictationWasNotTyped = true
            recordInActionLog(insertionOutcome: .refused(.noTextField), textToInsert: textToInsert, target: nil)
            endTake(resultMessage: DictationInsertionRefusal.noTextField.userFacingExplanation(isPasteFallbackEnabled: isPasteFallbackEnabled))
            return
        }

        companionEventBus.emit(.dictationWorking(label: String(localized: "Typing…", comment: "Status pill: dictation typing the words.")))
        let insertionOutcome: DictationInsertionOutcome
        // The element the words actually went into, kept from the insert
        // itself: the correction watch never looks up the focused field.
        var elementTypedInto: AccessibilityElementReference?
        if typedWhileSpeaking, let liveTyper {
            insertionOutcome = await finishTypingAsYouSpoke(
                liveTyper: liveTyper,
                transcript: transcript,
                cleanedText: textToInsert == transcript ? nil : textToInsert,
                target: target,
                onElementTypedInto: { elementTypedInto = $0 }
            )
        } else {
            insertionOutcome = await FocusedFieldTextInserter.insert(
                textToInsert,
                into: target,
                lastTextInsertedIntoSameField: lastTextInsertedIntoSameField(as: target),
                isPasteFallbackEnabled: isPasteFallbackEnabled,
                shouldContinue: { [weak self] in
                    self?.shouldKeepInsertingFinishedTake() ?? false
                },
                onElementTypedInto: { elementTypedInto = $0 }
            )
        }

        recordInActionLog(insertionOutcome: insertionOutcome, textToInsert: textToInsert, target: target)

        let focusedRole = target.focusedTextFieldContext?.elementFacts.role
        let typedIntoMessage: String?
        if target.isElfhubItself {
            typedIntoMessage = nil
        } else if let targetApplicationName = target.applicationName {
            typedIntoMessage = String(
                localized: "Typed into \(targetApplicationName).",
                comment: "Status pill: dictation typed into an app; its name."
            )
        } else {
            typedIntoMessage = String(localized: "Typed into the app.", comment: "Status pill: dictation typed into an app with no name.")
        }
        switch insertionOutcome {
        case let .inserted(_, insertedText), let .typedAsYouSpoke(insertedText):
            dictationLatencyTimeline.mark(.textInserted)
            lastInsertion = (target.processIdentifier, focusedRole, insertedText)
            lastDictationWasNotTyped = false
            // Not while an Elf is talking or using the screen: it may be editing the field.
            if learnsFromCorrections, !isElfUsingThePill() {
                correctionWatcher.startWatching(
                    insertedText: insertedText,
                    target: target,
                    typedElementReference: elementTypedInto
                )
            }
            endTake(resultMessage: cleanupNote ?? typedIntoMessage)
        case let .refused(refusal):
            lastDictationWasNotTyped = true
            endTake(resultMessage: Self.pillMessage(
                forRefusal: refusal,
                isPasteFallbackEnabled: isPasteFallbackEnabled,
                wasTakeDiscarded: wasCurrentTakeDiscarded
            ))
        case let .partlyTypedAsYouSpoke(_, stopReason):
            lastDictationWasNotTyped = true
            endTake(resultMessage: wasCurrentTakeDiscarded ? nil : stopReason.userFacingExplanation)
        case .failed:
            lastDictationWasNotTyped = true
            endTake(
                resultMessage: wasCurrentTakeDiscarded
                    ? nil
                    : String(
                        localized: "Couldn't type here. Copy it from the menu bar.",
                        comment: "Status pill: dictation couldn't type into the field."
                    )
            )
        case .pastePressedButUnread:
            lastDictationWasNotTyped = true
            endTake(resultMessage: wasCurrentTakeDiscarded ? nil : DictationInsertionOutcome.unreadPastePillMessage)
        }
    }

    /// The take was typed while it was said: the rest goes in now (or the
    /// typed words become the cleaned and snippet-expanded text, while
    /// untouched).
    private func finishTypingAsYouSpoke(
        liveTyper: FocusedFieldLiveTyper,
        transcript: String,
        cleanedText: String?,
        target: DictationTarget,
        onElementTypedInto: (AccessibilityElementReference) -> Void
    ) async -> DictationInsertionOutcome {
        switch await liveTyper.finish(finalText: transcript, cleanedText: cleanedText) {
        case let .finished(textInField):
            if let elementTypedInto = liveTyper.elementTypedInto {
                onElementTypedInto(elementTypedInto)
            }
            return .typedAsYouSpoke(textInField: textInField)
        case let .stoppedPartway(typedText, reason):
            return .partlyTypedAsYouSpoke(typedText: typedText, stopReason: reason)
        case .nothingTypedWhileSpeaking:
            return await FocusedFieldTextInserter.insert(
                cleanedText ?? transcript,
                into: target,
                lastTextInsertedIntoSameField: lastTextInsertedIntoSameField(as: target),
                isPasteFallbackEnabled: isPasteFallbackEnabled,
                shouldContinue: { [weak self] in
                    self?.shouldKeepInsertingFinishedTake() ?? false
                },
                onElementTypedInto: onElementTypedInto
            )
        }
    }

    /// What elfhub last typed into this app's field of this role, for the
    /// next take's spacing.
    private func lastTextInsertedIntoSameField(as target: DictationTarget) -> String? {
        let focusedRole = target.focusedTextFieldContext?.elementFacts.role
        return lastInsertion.flatMap { lastInsertion in
            lastInsertion.processIdentifier == target.processIdentifier && lastInsertion.role == focusedRole
                ? lastInsertion.insertedText
                : nil
        }
    }

    private func endTake(resultMessage: String?) {
        recordDiscardedTakeThatTypedWordsInActionLog()
        takeCapTimer?.invalidate()
        takeCapTimer = nil
        pendingStartTask = nil
        deliveryTask = nil
        targetCaptureTask = nil
        liveTyper = nil
        isTakeActive = false
        companionEventBus.emit(.dictationFinished(resultMessage: resultMessage))
    }

    /// One action-log entry per take: where, how, and how long — never the
    /// words.
    private func recordInActionLog(insertionOutcome: DictationInsertionOutcome, textToInsert: String, target: DictationTarget?) {
        hasRecordedActionLogEntryForCurrentTake = true
        recordActionLogEntry(DictationActionLogEntry.make(
            insertionOutcome: insertionOutcome,
            textToInsert: textToInsert,
            target: target,
            wasTakeDiscarded: wasCurrentTakeDiscarded,
            isPasteFallbackEnabled: isPasteFallbackEnabled,
            date: Date()
        ))
    }
}

extension FocusedFieldDictationController {
    /// The pill after a refusal: none for a discarded take (as the other
    /// outcomes), and Paste is only suggested while it is off.
    static func pillMessage(forRefusal refusal: DictationInsertionRefusal, isPasteFallbackEnabled: Bool, wasTakeDiscarded: Bool) -> String? {
        wasTakeDiscarded ? nil : refusal.userFacingExplanation(isPasteFallbackEnabled: isPasteFallbackEnabled)
    }

    /// A take thrown away (Esc, another key, a mouse press, a mode change, a
    /// cancel during cleanup) after "As you speak" already typed words still
    /// changed a field, so it gets its one entry. A discarded take that typed
    /// nothing logs nothing, and a take already logged is never logged again.
    fileprivate func recordDiscardedTakeThatTypedWordsInActionLog() {
        guard wasCurrentTakeDiscarded, !hasRecordedActionLogEntryForCurrentTake,
              let liveTyper, liveTyper.hasTypedAnything else { return }
        hasRecordedActionLogEntryForCurrentTake = true
        recordActionLogEntry(DictationActionLogEntry.makeForDiscardedTake(
            typedCharacterCount: liveTyper.typedText.count,
            target: liveTyper.targetTypedInto,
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
        isPasteFallbackEnabled: Bool = false,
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
            // Typing that began and was stopped says so; the length only, never the words.
            let wasStoppedPartway = refusal == .secureEventInputStoppedTyping || refusal == .modifierKeyHeldWhileTyping
            actionSummary = "dictated \(textToInsert.count) characters, \(wasStoppedPartway ? "typing stopped partway" : "not typed")"
            auditOutcome = wasTakeDiscarded ? .stoppedByUser : .handedToUser
            decision = "user's step: \(refusal.userFacingExplanation(isPasteFallbackEnabled: isPasteFallbackEnabled))"
        case .failed:
            actionSummary = "dictated \(textToInsert.count) characters, not typed"
            auditOutcome = wasTakeDiscarded ? .stoppedByUser : .notPerformed
            decision = "proceed: the user's own words, on their Dictate key"
        case .pastePressedButUnread:
            // The ⌘V was posted and may still paste within its 3 s.
            actionSummary = "dictated \(textToInsert.count) characters, ⌘V pressed but not read yet (it may still paste)"
            auditOutcome = wasTakeDiscarded ? .stoppedWhileFiring : .performed
            decision = "proceed: the user's own words, on their Dictate key"
        case let .typedAsYouSpoke(textInField):
            actionSummary = "dictated \(textInField.count) characters (as you spoke)"
            auditOutcome = .performed
            decision = "proceed: the user's own words, on their Dictate key"
        case let .partlyTypedAsYouSpoke(typedText, stopReason):
            actionSummary = "dictated \(textToInsert.count) characters, \(typedText.count) typed as you spoke, typing stopped partway"
            auditOutcome = .handedToUser
            decision = "user's step: \(stopReason.userFacingExplanation)"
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

    /// A take discarded after words were already typed as they were said:
    /// the field changed, so it is logged — the length only, never the words.
    static func makeForDiscardedTake(
        typedCharacterCount: Int,
        target: DictationTarget?,
        date: Date
    ) -> ComputerUseAuditEntry {
        let focusedElementFacts = target?.focusedTextFieldContext?.elementFacts
        return ComputerUseAuditEntry(
            date: date,
            actionKind: "dictate",
            actionSummary: "dictated \(typedCharacterCount) characters (as you spoke), then the take was discarded",
            targetRole: focusedElementFacts?.role,
            targetTitle: nil,
            targetApplicationBundleIdentifier: target?.bundleIdentifier,
            webPageHost: focusedElementFacts?.webPageHost,
            frontmostApplicationBundleIdentifier: target?.bundleIdentifier,
            consentDecision: "proceed: the user's own words, on their Dictate key",
            approvalProvenance: nil,
            outcome: .stoppedByUser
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
