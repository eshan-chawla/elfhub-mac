//
//  StreamingSpeechPlayer.swift
//  elfhub
//
//  Plays a reply sentence by sentence as it streams in. While one sentence is
//  playing, the next is already being synthesized, so speech starts after the
//  first sentence and flows without gaps. If the chosen voice fails (e.g.
//  ElevenLabs unreachable), the rest of the reply continues on the on-device
//  voice instead of going silent.
//
//  One utterance at a time: starting a new one, or stop(), cuts off the old.
//
//  A sentence can carry an action to run as it starts (showing the notepad
//  line it talks about). Stopping runs the actions of sentences that never
//  played, so nothing that was written goes missing when speech is cut off.
//  An action that belongs to the sentence being heard (opening the card it
//  mentions) runs only when the sentence really plays, never when it is cut.
//

import Foundation

/// How an utterance ended: every sentence was said, or it was cut off
/// (push-to-talk, Esc, hands-free speech, the voice switched off, the next
/// reply's utterance starting).
enum SpeechUtteranceEnding: Equatable {
    case saidThrough
    case stopped
}

@MainActor
final class StreamingSpeechPlayer {

    /// Fires when the first sentence starts playing.
    var onSpeechStarted: (() -> Void)?
    /// Fires when the last sentence of an utterance finishes (not when stopped).
    var onSpeechFinished: (() -> Void)?
    /// Fires whenever speech is cut off with `stop()` (Esc, a new turn, a
    /// failed or abandoned reply), so whoever tracks "speaking" can let go.
    var onSpeechStopped: (() -> Void)?
    /// Fires when an utterance ends on its own, whether or not anything was
    /// said (a reply whose words were all held back says nothing), so the
    /// Elf's pen knows the reply's speech is over. Not when stopped.
    var onUtteranceFinished: (() -> Void)?
    /// Fires as each sentence plays: the sentence and how many of its
    /// characters have been said (always ending on a word), for live captions.
    var onSentenceSpeechProgress: ((_ sentence: String, _ revealedCharacterCount: Int) -> Void)?

    /// A sentence waiting to be spoken. Empty text is never synthesized —
    /// it only runs its start and played actions, after the sentences queued
    /// before it.
    private struct QueuedSentence {
        let identifier = UUID()
        let text: String
        /// Asked right before the sentence plays; false skips it (a consent
        /// prompt for a card the user already answered).
        var isStillWanted: (@MainActor () -> Bool)? = nil
        /// Told the speech it plays with as it starts (nil: skipped), after
        /// its start actions and only if it plays, so a reply can keep the
        /// audio its voice made (lessons) and open what the sentence
        /// announces only once it is heard (cards on screen).
        var onPlayed: ((PreparedSpeech?) -> Void)? = nil
    }

    /// A line said in the middle of a reply (a consent prompt during a
    /// step-by-step run), with whether it still needs saying.
    private struct Interjection {
        let text: String
        let isStillWanted: (@MainActor () -> Bool)?
    }

    private let onDeviceFallbackProvider: SpeechSynthesisProvider
    private var sentenceContinuation: AsyncStream<QueuedSentence>.Continuation?
    /// Start actions of the current utterance's sentences that haven't
    /// started yet, in order. (What waits for a sentence to be heard is its
    /// `onPlayed`, which stopping drops with the sentence.)
    private var pendingSentenceStartActions: [(sentenceIdentifier: UUID, action: () -> Void)] = []
    private var playbackTask: Task<Void, Never>?
    private var activeSpeechProvider: SpeechSynthesisProvider?
    /// Identifies the current utterance so a stopped one finishing late can't
    /// clear the state of the utterance that replaced it.
    private var currentUtteranceIdentifier: UUID?
    /// Run once when the current utterance ends, told whether it was said
    /// through or stopped.
    private var currentUtteranceEndedAction: ((SpeechUtteranceEnding) -> Void)?
    /// Lines to say after the current utterance ends (e.g. a consent prompt
    /// that arrives while the reply is still being spoken).
    private var followUpUtterances: [(text: String, speechProvider: SpeechSynthesisProvider, isStillWanted: (@MainActor () -> Bool)?)] = []
    /// True while a model round's text is streaming into the open utterance.
    /// Its last sentence is held back until the round ends, so a line said
    /// now waits for it rather than cutting in ahead of it.
    private var isReplyRoundStreaming = false
    /// Lines waiting for the streaming round to end (see isReplyRoundStreaming).
    private var interjectionsWaitingForRoundEnd: [Interjection] = []

    init(onDeviceFallbackProvider: SpeechSynthesisProvider) {
        self.onDeviceFallbackProvider = onDeviceFallbackProvider
    }

    /// True from when an utterance starts until it finishes or is stopped.
    var isSpeaking: Bool {
        playbackTask != nil
    }

    /// Starts a new utterance spoken by `speechProvider`. Sentences are added
    /// with enqueue(sentence:) and the utterance is closed with finishUtterance().
    /// `onUtteranceEnded` runs once when it ends, told whether it was said
    /// through or stopped (`stop()`, or the next utterance starting).
    func startUtterance(using speechProvider: SpeechSynthesisProvider, onUtteranceEnded: ((SpeechUtteranceEnding) -> Void)? = nil) {
        stopCurrentUtterance()
        currentUtteranceEndedAction = onUtteranceEnded

        let (sentenceStream, sentenceContinuation) = AsyncStream<QueuedSentence>.makeStream()
        self.sentenceContinuation = sentenceContinuation
        activeSpeechProvider = speechProvider
        let utteranceIdentifier = UUID()
        currentUtteranceIdentifier = utteranceIdentifier

        playbackTask = Task { @MainActor [weak self] in
            await self?.playSentences(
                from: sentenceStream,
                startingWith: speechProvider,
                utteranceIdentifier: utteranceIdentifier
            )
        }
    }

    /// Queues a sentence. `onSentenceStarted` runs right before it plays —
    /// or when speech is stopped first. `onSentencePlayed` gets the speech it
    /// plays with right before it plays (after `onSentenceStarted`) and never
    /// otherwise: when speech is stopped first, or there is no utterance to
    /// join, it is dropped, so what the sentence announces never shows up
    /// unsaid.
    func enqueue(
        sentence: String,
        onSentenceStarted: (() -> Void)? = nil,
        onSentencePlayed: ((PreparedSpeech?) -> Void)? = nil
    ) {
        let trimmedSentence = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSentence.isEmpty || onSentenceStarted != nil || onSentencePlayed != nil else { return }
        guard let sentenceContinuation else {
            // No utterance to join (speech was stopped): show what this
            // sentence carries now; what waits for it to be heard never runs.
            onSentenceStarted?()
            return
        }
        let queuedSentence = QueuedSentence(text: trimmedSentence, onPlayed: onSentencePlayed)
        if let onSentenceStarted {
            pendingSentenceStartActions.append((queuedSentence.identifier, onSentenceStarted))
        }
        sentenceContinuation.yield(queuedSentence)
    }

    /// No more sentences are coming; playback ends after the queued ones.
    func finishUtterance() {
        enqueueInterjectionsWaitingForRoundEnd()
        sentenceContinuation?.finish()
        sentenceContinuation = nil
    }

    /// The reply presenter's text for a model round has started arriving.
    func replyRoundStartedStreaming() {
        isReplyRoundStreaming = true
    }

    /// The reply presenter has queued all of a model round's text (the
    /// model went off to use a tool): lines that waited for it go next.
    func replyRoundEnded() {
        enqueueInterjectionsWaitingForRoundEnd()
    }

    /// Convenience: speak a complete text as one utterance.
    func speakCompleteText(
        _ text: String,
        using speechProvider: SpeechSynthesisProvider,
        isStillWanted: (@MainActor () -> Bool)? = nil
    ) {
        startUtterance(using: speechProvider)
        enqueueSentences(of: text, isStillWanted: isStillWanted)
        finishUtterance()
    }

    /// Speaks `text` as soon as it doesn't cut anything off. While a reply's
    /// utterance is still open — a step-by-step run keeps it open for the
    /// whole turn — the line joins it right after what has been said so far
    /// (after the streaming round's held-back last sentence), in that
    /// utterance's voice, instead of waiting for the turn to end. After the
    /// utterance closed, it follows it; with nothing playing, it's said now.
    /// `isStillWanted` is asked right before it plays: a consent prompt for
    /// a card already answered is skipped.
    func speakAfterCurrentUtterance(
        _ text: String,
        using speechProvider: SpeechSynthesisProvider,
        isStillWanted: (@MainActor () -> Bool)? = nil
    ) {
        if sentenceContinuation != nil {
            let interjection = Interjection(text: text, isStillWanted: isStillWanted)
            if isReplyRoundStreaming {
                interjectionsWaitingForRoundEnd.append(interjection)
            } else {
                enqueueSentences(of: interjection.text, isStillWanted: interjection.isStillWanted)
            }
        } else if isSpeaking {
            followUpUtterances.append((text, speechProvider, isStillWanted))
        } else {
            speakCompleteText(text, using: speechProvider, isStillWanted: isStillWanted)
        }
    }

    /// Cuts off speech immediately, including queued follow-ups.
    func stop() {
        followUpUtterances.removeAll()
        stopCurrentUtterance()
        onSpeechStopped?()
    }

    private func enqueueSentences(of text: String, isStillWanted: (@MainActor () -> Bool)?) {
        guard let sentenceContinuation else { return }
        var sentenceSegmenter = SpokenSentenceSegmenter()
        // Complete texts (task reports, reminders, prompts) are written by a
        // model or elf too, so they lose markdown marks like a streamed reply.
        // The streamed reply never comes through here: its presenter filters it.
        var speakableMarkdownFilter = SpeakableMarkdownFilter()
        for spokenSentenceSegment in sentenceSegmenter.append(text) + sentenceSegmenter.finish() {
            let speakableSentence = speakableMarkdownFilter.speakableText(
                fromMarkdown: spokenSentenceSegment.text,
                startsAtLineStart: spokenSentenceSegment.startsAtLineStart
            )
            let trimmedSentence = speakableSentence.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedSentence.isEmpty else { continue }
            sentenceContinuation.yield(QueuedSentence(text: trimmedSentence, isStillWanted: isStillWanted))
        }
    }

    private func enqueueInterjectionsWaitingForRoundEnd() {
        isReplyRoundStreaming = false
        let waitingInterjections = interjectionsWaitingForRoundEnd
        interjectionsWaitingForRoundEnd.removeAll()
        for waitingInterjection in waitingInterjections {
            enqueueSentences(of: waitingInterjection.text, isStillWanted: waitingInterjection.isStillWanted)
        }
    }

    private func stopCurrentUtterance() {
        isReplyRoundStreaming = false
        interjectionsWaitingForRoundEnd.removeAll()
        sentenceContinuation?.finish()
        sentenceContinuation = nil
        playbackTask?.cancel()
        playbackTask = nil
        activeSpeechProvider?.stopPlayback()
        onDeviceFallbackProvider.stopPlayback()
        activeSpeechProvider = nil
        currentUtteranceIdentifier = nil
        runPendingSentenceStartActions()
        runUtteranceEndedAction(.stopped)
    }

    private func runUtteranceEndedAction(_ utteranceEnding: SpeechUtteranceEnding) {
        let utteranceEndedAction = currentUtteranceEndedAction
        currentUtteranceEndedAction = nil
        utteranceEndedAction?(utteranceEnding)
    }

    /// The sentence is about to play: all its start actions run, in order.
    private func runSentenceStartActions(ofSentenceWithIdentifier sentenceIdentifier: UUID) {
        let actionsOfThisSentence = pendingSentenceStartActions.filter { $0.sentenceIdentifier == sentenceIdentifier }
        pendingSentenceStartActions.removeAll { $0.sentenceIdentifier == sentenceIdentifier }
        for sentenceStartAction in actionsOfThisSentence {
            sentenceStartAction.action()
        }
    }

    /// Speech was cut off: the start actions of sentences that never played
    /// run now (their notepad lines still show); what waits for them to be
    /// heard (`onPlayed`) goes with them.
    private func runPendingSentenceStartActions() {
        let pendingActions = pendingSentenceStartActions
        pendingSentenceStartActions.removeAll()
        for pendingSentenceStartAction in pendingActions {
            pendingSentenceStartAction.action()
        }
    }

    // MARK: - Playback loop

    private func playSentences(
        from sentenceStream: AsyncStream<QueuedSentence>,
        startingWith initialSpeechProvider: SpeechSynthesisProvider,
        utteranceIdentifier: UUID
    ) async {
        var sentenceIterator = sentenceStream.makeAsyncIterator()
        guard var currentSentence = await sentenceIterator.next(), !Task.isCancelled else {
            let wasStopped = Task.isCancelled
            finishPlayback(ofUtterance: utteranceIdentifier)
            if !wasStopped {
                onUtteranceFinished?()
            }
            return
        }

        var speechProvider = initialSpeechProvider
        var currentPreparation = makePreparation(of: currentSentence.text, using: speechProvider)
        var hasAnnouncedSpeechStart = false

        while !Task.isCancelled {
            // Nil for a sentence with no words (it only shows its notepad lines).
            var preparedSpeech: PreparedSpeech?
            if let currentPreparation {
                do {
                    preparedSpeech = try await currentPreparation.value
                } catch {
                    // The chosen voice failed: continue this reply on-device.
                    print("⚠️ Speech: \(error.localizedDescription) — continuing with the on-device voice")
                    speechProvider = onDeviceFallbackProvider
                    if currentUtteranceIdentifier == utteranceIdentifier {
                        activeSpeechProvider = speechProvider
                    }
                    preparedSpeech = .onDeviceVoiceText(currentSentence.text)
                }
            }
            if Task.isCancelled { break }
            if let isStillWanted = currentSentence.isStillWanted, !isStillWanted() {
                preparedSpeech = nil
            }
            runSentenceStartActions(ofSentenceWithIdentifier: currentSentence.identifier)
            currentSentence.onPlayed?(preparedSpeech)
            if preparedSpeech != nil, !hasAnnouncedSpeechStart {
                hasAnnouncedSpeechStart = true
                onSpeechStarted?()
            }

            // Play this sentence while waiting for (and preparing) the next.
            let providerPlayingThisSentence = speechProvider
            let preparedSpeechForThisSentence = preparedSpeech
            let sentenceText = currentSentence.text
            let sentencePlayback = Task { @MainActor [weak self] in
                if let preparedSpeechForThisSentence {
                    await providerPlayingThisSentence.playPreparedSpeech(preparedSpeechForThisSentence) { playbackProgress in
                        // A stopped utterance's late progress must not caption the next one.
                        guard let self, self.currentUtteranceIdentifier == utteranceIdentifier else { return }
                        let revealedCharacterCount = SpokenWordTiming.revealedCharacterCount(
                            inSentence: sentenceText,
                            progress: playbackProgress
                        )
                        self.onSentenceSpeechProgress?(sentenceText, revealedCharacterCount)
                    }
                }
            }
            let nextSentence = await sentenceIterator.next()
            let nextPreparation = nextSentence.flatMap { makePreparation(of: $0.text, using: speechProvider) }
            await sentencePlayback.value

            guard let nextSentence, !Task.isCancelled else { break }
            currentSentence = nextSentence
            currentPreparation = nextPreparation
        }

        let wasStopped = Task.isCancelled
        finishPlayback(ofUtterance: utteranceIdentifier)
        if !wasStopped && hasAnnouncedSpeechStart {
            onSpeechFinished?()
        }
        if !wasStopped {
            onUtteranceFinished?()
        }
        if !wasStopped {
            // Follow-ups no longer wanted (a card answered meanwhile) are dropped.
            while !followUpUtterances.isEmpty {
                let nextFollowUpUtterance = followUpUtterances.removeFirst()
                if let isStillWanted = nextFollowUpUtterance.isStillWanted, !isStillWanted() { continue }
                speakCompleteText(
                    nextFollowUpUtterance.text,
                    using: nextFollowUpUtterance.speechProvider,
                    isStillWanted: nextFollowUpUtterance.isStillWanted
                )
                break
            }
        }
    }

    /// Nil for empty text: there is nothing to say.
    private func makePreparation(of sentence: String, using speechProvider: SpeechSynthesisProvider) -> Task<PreparedSpeech, Error>? {
        guard !sentence.isEmpty else { return nil }
        return Task { @MainActor in
            try await speechProvider.prepareSpeech(for: sentence)
        }
    }

    private func finishPlayback(ofUtterance utteranceIdentifier: UUID) {
        guard currentUtteranceIdentifier == utteranceIdentifier else { return }
        playbackTask = nil
        activeSpeechProvider = nil
        currentUtteranceIdentifier = nil
        runUtteranceEndedAction(.saidThrough)
    }
}

// MARK: - Streaming reply presentation

/// Presents one reply while it streams in: sentences queued for speech as
/// soon as each one is complete (when a voice is on; the player captions
/// them as they're said), the reply's text as an unspoken caption when the
/// voice is off, and notepad lines shown as the sentence after them starts —
/// or as soon as they arrive when the voice is off. Tags never reach speech
/// or captions. In a spoken turn (`replyCardPlace` `.screen`), each
/// checklist, table, chart or picture card that parses opens on screen as
/// the sentence mentioning it ("(the table is on screen)", said where its
/// fence closes) starts; one that won't open is said to be in the chat.
@MainActor
final class StreamingReplyPresenter {
    private let companionEventBus: CompanionEventBus
    private let streamingSpeechPlayer: StreamingSpeechPlayer
    private let speaksReply: Bool
    private let notepadItemRevealer: NotepadItemRevealer
    /// Where this reply's cards are shown: on screen for a spoken turn, in
    /// the chat for a typed one. Decides what the voice says for a card.
    private let replyCardPlace: ReplyCardPlace
    /// Hands this reply's on-screen cards out; nil when its cards stay in
    /// the chat.
    private let replyCardScreenRevealer: ReplyCardScreenRevealer?
    /// False while a card shown now wouldn't open (no screen to put it on).
    private let screenCardsCanOpen: () -> Bool
    /// Where each card of the reply is shown, by its place among the
    /// reply's cards, decided once as its fence closes, so the voice, the
    /// captions and the screen agree.
    private var decidedReplyCardPlaces: [Int: ReplyCardPlace] = [:]
    /// Cards decided to go on screen, waiting for their mention.
    private var screenReplyCardsAwaitingTheirMention: [Int: ScreenReplyCard] = [:]
    private var sentenceSegmenter = SpokenSentenceSegmenter()
    /// One per presenter, so each reply starts outside any code fence. Speech
    /// and the player's live captions both read the sentences it returns.
    private var speakableMarkdownFilter: SpeakableMarkdownFilter
    private var rawReplyText = ""

    /// On when spoken updates are off and the Elf may hand screen work over
    /// this turn (CompanionTurnPipeline.holdsSpeechForScreenWork): each
    /// round's sentences wait for the round to end, so the words around a
    /// hand-over ("i'll open settings now") can be left unsaid and only the
    /// closing summary is heard. The chat still gets every word. Only
    /// matters while the voice is on; set before the first sentence arrives.
    var holdsSpeechForScreenWork = false
    /// The streaming round's sentences while speech is held, in order.
    private var heldSpokenSentenceSegments: [SpokenSentenceSegment] = []
    /// After a hand-over, the newest ended round's sentences: the closing
    /// summary if no round follows, words said mid-work if one does.
    private var sentencesHeldFromLastEndedRound: [SpokenSentenceSegment] = []
    /// Whether a round of this reply already handed screen work over.
    private var hasHandedOverScreenWork = false
    /// A spoken reply's sentences and the audio its voice made for each, so
    /// the user can keep the reply as a lesson; nil when it isn't spoken.
    let speechRecording: ReplySpeechRecording?

    /// Pass nil as the speech provider for caption-only (voice off).
    /// `replyCardFileLocator` is where a picture card on screen may find its
    /// file (the speaking Elf's folder); `screenCardsCanOpen` whether a card
    /// would open on screen now; `replyIdentifier` the turn's reply, the same
    /// for a fallback model's answer, so a card already shown isn't again.
    init(
        companionEventBus: CompanionEventBus,
        streamingSpeechPlayer: StreamingSpeechPlayer,
        speechProvider: SpeechSynthesisProvider?,
        replyCardPlace: ReplyCardPlace = .chat,
        replyCardFileLocator: ReplyCardFileLocator = .none,
        screenCardsCanOpen: @escaping () -> Bool = { true },
        replyIdentifier: UUID = UUID()
    ) {
        self.companionEventBus = companionEventBus
        self.streamingSpeechPlayer = streamingSpeechPlayer
        self.speaksReply = speechProvider != nil
        self.notepadItemRevealer = NotepadItemRevealer(companionEventBus: companionEventBus)
        let speechRecording = speechProvider == nil ? nil : ReplySpeechRecording()
        self.speechRecording = speechRecording
        self.replyCardPlace = replyCardPlace
        self.speakableMarkdownFilter = SpeakableMarkdownFilter(replyCardPlace: replyCardPlace)
        self.replyCardScreenRevealer = replyCardPlace == .screen
            ? ReplyCardScreenRevealer(
                companionEventBus: companionEventBus,
                replyCardFileLocator: replyCardFileLocator,
                replyIdentifier: replyIdentifier
            )
            : nil
        self.screenCardsCanOpen = screenCardsCanOpen
        if let speechProvider {
            streamingSpeechPlayer.startUtterance(using: speechProvider, onUtteranceEnded: { utteranceEnding in speechRecording?.finish(utteranceEnding) })
            // The reply's marks will wait for their sentences.
            companionEventBus.emit(.replySpeechOpened)
        }
    }

    func receive(replyTextDelta: String) {
        rawReplyText += replyTextDelta
        if speaksReply {
            streamingSpeechPlayer.replyRoundStartedStreaming()
        }
        // Spoken replies are captioned by the player as they're said, so the
        // text never runs ahead of the voice; unspoken ones show as written.
        if !speaksReply {
            let unspokenCaption = captionWithoutMarkdownMarks(
                SpokenSentenceSegmenter.speakableText(fromPartialResponse: rawReplyText)
            )
            if !unspokenCaption.isEmpty {
                companionEventBus.emit(.unspokenCaptionAvailable(unspokenCaption))
            }
        }
        present(sentenceSegmenter.append(replyTextDelta))
    }

    /// A model round ended and another may follow: speak what was held
    /// back waiting for its sentence to end. `calledToolNames` are the tools
    /// the round called, which decide what held speech does (see below).
    func markEndOfModelRound(calledToolNames: [String] = []) {
        rawReplyText += "\n"
        present(sentenceSegmenter.endOfModelRound())
        if speaksReply && holdsSpeechForScreenWork {
            settleHeldSpeechAtEndOfModelRound(calledToolNames: calledToolNames)
        }
        if speaksReply {
            // A consent prompt that arrived mid-round is said now, not after the turn.
            streamingSpeechPlayer.replyRoundEnded()
        }
    }

    /// The reply is complete. `finalSpokenText` is the decoder's tag-free text,
    /// used for the final caption.
    func finish(finalSpokenText: String) {
        present(sentenceSegmenter.finish())
        // The last round is the Elf's answer (its closing summary after
        // screen work): what's still held is said.
        speak(sentencesHeldFromLastEndedRound + heldSpokenSentenceSegments)
        sentencesHeldFromLastEndedRound.removeAll()
        heldSpokenSentenceSegments.removeAll()
        if speaksReply {
            streamingSpeechPlayer.finishUtterance()
        }
        let finalCaption = captionWithoutMarkdownMarks(finalSpokenText)
        if !speaksReply && !finalCaption.isEmpty {
            companionEventBus.emit(.unspokenCaptionAvailable(finalCaption))
        }
    }

    /// The turn failed or was interrupted: stop any partial speech, but keep
    /// every notepad line already written — the chat saves them too.
    func abandon() {
        // Cards not yet on screen stay only in the chat: after Esc nothing
        // new appears (even from sentences whose start actions run as speech
        // is cut off below).
        replyCardScreenRevealer?.stopRevealing()
        // Held sentences are never said after Esc; their notepad lines are
        // shown with the rest below.
        heldSpokenSentenceSegments.removeAll()
        sentencesHeldFromLastEndedRound.removeAll()
        if speaksReply {
            streamingSpeechPlayer.stop()
        }
        notepadItemRevealer.revealAllRemaining(of: NotepadTagParser.notepadItems(inResponseText: rawReplyText))
    }

    /// With speech held, a round that handed screen work over is left
    /// unsaid (its notepad lines still show at once). After a hand-over, any
    /// other round stays held at its own end — the loop may stop after it
    /// whatever tools it called (pointing, saving a file, the last allowed
    /// round), so it may be the closing summary — and is left unsaid only
    /// when a later round ends. `finish` says the one still held. Before any
    /// hand-over, the round is said now.
    private func settleHeldSpeechAtEndOfModelRound(calledToolNames: [String]) {
        let roundHandedOverScreenWork = calledToolNames.contains(HandToScreenAgentTool.toolName)
        let sentencesOfThisRound = heldSpokenSentenceSegments
        heldSpokenSentenceSegments.removeAll()
        if roundHandedOverScreenWork {
            leaveUnsaid(sentencesHeldFromLastEndedRound + sentencesOfThisRound)
            sentencesHeldFromLastEndedRound.removeAll()
            hasHandedOverScreenWork = true
        } else if hasHandedOverScreenWork {
            // A round followed the one held before, so those were words
            // said mid-work, not the closing summary.
            leaveUnsaid(sentencesHeldFromLastEndedRound)
            sentencesHeldFromLastEndedRound = sentencesOfThisRound
        } else {
            speak(sentencesOfThisRound)
        }
    }

    private func speak(_ sentencesToSpeak: [SpokenSentenceSegment]) {
        for spokenSentenceSegment in sentencesToSpeak {
            enqueueForSpeech(spokenSentenceSegment)
        }
    }

    /// Queues one sentence to be said, its notepad lines shown as it starts,
    /// the cards it mentions opened on screen as it starts (only if it is
    /// really said) and its audio kept in the reply's recording as it plays.
    /// Captures the revealers and recording, not this presenter: the player
    /// may run these after the turn (and this presenter) is done.
    private func enqueueForSpeech(
        _ spokenSentenceSegment: SpokenSentenceSegment,
        screenCardsMentioned: [ScreenReplyCard] = []
    ) {
        let notepadItemRevealer = self.notepadItemRevealer
        let replyCardScreenRevealer = self.replyCardScreenRevealer
        let notepadItems = spokenSentenceSegment.notepadItemsToShowFirst
        let trimmedSentence = spokenSentenceSegment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var recordedSentenceIndex: Int?
        if let speechRecording, !trimmedSentence.isEmpty {
            recordedSentenceIndex = speechRecording.sentenceQueued(trimmedSentence)
        }
        let replySpeechRecording = self.speechRecording
        let sentenceWaitsToBePlayed = recordedSentenceIndex != nil || !screenCardsMentioned.isEmpty
        streamingSpeechPlayer.enqueue(
            sentence: spokenSentenceSegment.text,
            onSentenceStarted: notepadItems.isEmpty ? nil : { notepadItemRevealer.reveal(notepadItems) },
            onSentencePlayed: sentenceWaitsToBePlayed
                ? { preparedSpeech in
                    if let recordedSentenceIndex {
                        replySpeechRecording?.sentencePlayed(atIndex: recordedSentenceIndex, preparedSpeech: preparedSpeech)
                    }
                    // As its mention starts, and only if it is really said: a
                    // reply cut off before then (Esc, push-to-talk, a typed
                    // message, the Dictate key, the voice switched off) leaves
                    // the card in the chat, never on screen.
                    if !screenCardsMentioned.isEmpty {
                        replyCardScreenRevealer?.reveal(screenCardsMentioned)
                    }
                }
                : nil
        )
    }

    private func leaveUnsaid(_ unsaidSentences: [SpokenSentenceSegment]) {
        for unsaidSentence in unsaidSentences {
            notepadItemRevealer.reveal(unsaidSentence.notepadItemsToShowFirst)
        }
    }

    /// A caption shown as written: its markdown marks removed with a filter
    /// of its own, since the whole text so far is filtered again each time.
    private func captionWithoutMarkdownMarks(_ caption: String) -> String {
        SpeakableMarkdownFilter.captionText(
            fromMarkdown: caption,
            replyCardPlace: replyCardPlace,
            replyCardPlaceDecision: { [unowned self] cardKind, cardIndexInReply in
                placeOfClosedReplyCard(ofKind: cardKind, atIndexInReply: cardIndexInReply)
            }
        )
    }

    /// Where a card whose fence has just closed is shown, decided once: on
    /// screen only in a spoken turn, for a kind shown there, when its JSON
    /// parses within the limits (by the chat's own parser, on the text the
    /// voice reads), the reply hasn't been stopped and there is a screen to
    /// open it on; otherwise in the chat, where it shows as a card or text.
    private func placeOfClosedReplyCard(ofKind cardKind: ReplyCardKind, atIndexInReply cardIndexInReply: Int) -> ReplyCardPlace {
        if let decidedPlace = decidedReplyCardPlaces[cardIndexInReply] { return decidedPlace }
        let placeForItsKind = replyCardPlace.place(forCardOfKind: cardKind)
        guard placeForItsKind == .screen, let replyCardScreenRevealer else { return placeForItsKind }
        let closedCardBlocks = ReplyCardParser.closedCardBlocks(
            fromReplyMarkdown: SpokenSentenceSegmenter.speakableText(fromPartialResponse: rawReplyText)
        )
        let closedCard = closedCardBlocks.indices.contains(cardIndexInReply) && closedCardBlocks[cardIndexInReply].kind == cardKind
            ? closedCardBlocks[cardIndexInReply].replyCard
            : nil
        var decidedPlace = ReplyCardPlace.chat
        if let closedCard, !replyCardScreenRevealer.hasStopped, screenCardsCanOpen() {
            decidedPlace = .screen
            screenReplyCardsAwaitingTheirMention[cardIndexInReply] = replyCardScreenRevealer.screenReplyCard(
                for: closedCard,
                cardIndexInReply: cardIndexInReply
            )
        }
        decidedReplyCardPlaces[cardIndexInReply] = decidedPlace
        return decidedPlace
    }

    /// The cards to open on screen with the sentence just filtered: those
    /// whose fences closed in it and that were decided to go on screen.
    private func takeScreenCardsMentionedInTheSentenceJustFiltered() -> [ScreenReplyCard] {
        speakableMarkdownFilter.takeClosedReplyCardIndices().compactMap { cardIndexInReply in
            screenReplyCardsAwaitingTheirMention.removeValue(forKey: cardIndexInReply)
        }
    }

    private func present(_ spokenSentenceSegments: [SpokenSentenceSegment]) {
        for segmentWithMarkdown in spokenSentenceSegments {
            // Filtered here, in reply order, before a sentence can be held, so
            // the fence state follows the reply and held sentences are already
            // clean. Filtered with the voice off too: it finds the cards.
            let speakableText = speakableMarkdownFilter.speakableText(
                fromMarkdown: segmentWithMarkdown.text,
                startsAtLineStart: segmentWithMarkdown.startsAtLineStart,
                replyCardPlaceDecision: { [unowned self] cardKind, cardIndexInReply in
                    placeOfClosedReplyCard(ofKind: cardKind, atIndexInReply: cardIndexInReply)
                }
            )
            let screenCardsMentioned = takeScreenCardsMentionedInTheSentenceJustFiltered()
            let spokenSentenceSegment = speaksReply
                ? SpokenSentenceSegment(
                    text: speakableText,
                    notepadItemsToShowFirst: segmentWithMarkdown.notepadItemsToShowFirst,
                    startsAtLineStart: segmentWithMarkdown.startsAtLineStart
                )
                : segmentWithMarkdown
            let notepadItems = spokenSentenceSegment.notepadItemsToShowFirst
            if speaksReply && holdsSpeechForScreenWork {
                heldSpokenSentenceSegments.append(spokenSentenceSegment)
                // The held words may never be said: the cards open now.
                replyCardScreenRevealer?.reveal(screenCardsMentioned)
            } else if speaksReply {
                enqueueForSpeech(spokenSentenceSegment, screenCardsMentioned: screenCardsMentioned)
            } else {
                notepadItemRevealer.reveal(notepadItems)
                replyCardScreenRevealer?.reveal(screenCardsMentioned)
            }
        }
    }
}

/// Turns one reply's notepad items into notepad events, in order, applying
/// the same rules as `NotepadTagParser.notepad(fromResponseText:)` so the
/// window always matches what the chat saves: the title only before the
/// first line (otherwise "Notes"), at most `maximumNotepadLines` lines.
@MainActor
final class NotepadItemRevealer {
    private let companionEventBus: CompanionEventBus
    /// Items handed to reveal(_:) so far, kept or not — the position in the reply.
    private var revealedNotepadItemCount = 0
    private var hasOpenedNotepad = false
    private var pendingNotepadTitle: String?
    private var writtenMarkdownLines: [String] = []

    init(companionEventBus: CompanionEventBus) {
        self.companionEventBus = companionEventBus
    }

    func reveal(_ notepadItems: [NotepadItem]) {
        for notepadItem in notepadItems {
            revealedNotepadItemCount += 1
            switch notepadItem {
            case let .title(titleText):
                let trimmedTitle = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !hasOpenedNotepad, pendingNotepadTitle == nil, !trimmedTitle.isEmpty {
                    pendingNotepadTitle = trimmedTitle
                }
            case let .line(lineText):
                guard writtenMarkdownLines.count < NotepadTagParser.maximumNotepadLines else { continue }
                if !hasOpenedNotepad {
                    hasOpenedNotepad = true
                    companionEventBus.emit(.notepadOpened(title: pendingNotepadTitle ?? NotepadTagParser.defaultNotepadTitle))
                }
                let cleanedLine = NotepadTagParser.cleanedLine(lineText, previousLines: writtenMarkdownLines)
                writtenMarkdownLines.append(cleanedLine)
                companionEventBus.emit(.notepadLineWritten(cleanedLine))
            }
        }
    }

    /// Shows whatever of `allNotepadItemsInReply` hasn't been shown yet.
    func revealAllRemaining(of allNotepadItemsInReply: [NotepadItem]) {
        guard allNotepadItemsInReply.count > revealedNotepadItemCount else { return }
        reveal(Array(allNotepadItemsInReply.dropFirst(revealedNotepadItemCount)))
    }
}
