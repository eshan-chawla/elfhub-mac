//
//  RecordingFallbackTranscription.swift
//  elfhub
//
//  A streaming take that can't lose what was said. From the first buffer,
//  while the stream opens and runs, the take's audio is also kept in memory
//  (16 kHz 16-bit mono, up to ten minutes; `TakeRecording`). When the
//  stream fails, never opens (refused, or not ready in 8 s), answers
//  nothing to clearly audible speech, or answers before every stretch is in
//  (its grace deadline passed, or its socket broke after key-up), the
//  recording is sent once to the same service's file endpoint at key-up,
//  with the same key: ElevenLabs Scribe's batch scribe_v3, or OpenAI's
//  gpt-transcribe for OpenAI live. A take can also be recording-only from
//  the start (ElevenLabs batch for dictation). The recording is never
//  written to disk and is let go when the take ends.
//
//  The stream's seconds are counted as its audio reaches it, and reported
//  once when the take ends, only if it opened (`SpeechToTextSessionTally`);
//  the recording's upload is counted by its uploader.
//

import AVFoundation
import Foundation

/// The callbacks a speech-to-text session reports through.
struct TranscriptionStreamCallbacks {
    let onTranscriptUpdate: (String) -> Void
    let onCommittedTextUpdate: (String) -> Void
    let onFinalTranscriptReady: (String) -> Void
    let onError: (Error) -> Void
}

/// The callbacks the stream inside a `RecordingFallbackTranscriptionSession`
/// reports through. Its final answer also says whether it holds every word:
/// one given when the grace deadline passed with a stretch still out, or
/// after the socket broke at key-up, doesn't.
struct InnerTranscriptionStreamCallbacks {
    let onTranscriptUpdate: (String) -> Void
    let onCommittedTextUpdate: (String) -> Void
    let onFinalTranscriptReady: (_ transcriptText: String, _ isComplete: Bool) -> Void
    let onError: (Error) -> Void
}

/// The live session inside a `RecordingFallbackTranscriptionSession`
/// (OpenAI live, Scribe realtime): made at once, then opened.
protocol LiveTranscriptionStream: BuddyStreamingTranscriptionSession {
    /// Connects, and returns once the service says it's ready. Throws when
    /// it refuses, the socket fails, or it doesn't answer in time.
    func open() async throws
}

/// A take that ran past the recording cap: its audio was let go, so it
/// can't be transcribed from the recording.
struct TakeTooLongToKeepError: LocalizedError {
    var errorDescription: String? {
        String(
            localized: "That take was too long to keep (over 10 minutes). Try again in shorter takes.",
            comment: "Error when a recorded take ran past the 10-minute cap."
        )
    }
}

/// The take's audio, and how much of it was audible. Pure.
nonisolated struct TakeRecording {
    static let sampleRate = 16_000
    /// Ten minutes: about 19 MB. A longer take isn't kept.
    static let defaultMaximumSeconds: Double = 600
    /// A 100 ms window this loud (root mean square, 0…1) counts as audible.
    static let audibleRootMeanSquare: Float = 0.01
    private static let windowByteCount = sampleRate * 2 / 10

    let maximumSeconds: Double
    private(set) var pcm16AudioData = Data()
    private(set) var durationSeconds: Double = 0
    private(set) var audibleSeconds: Double = 0
    private(set) var isTooLongToKeep = false
    /// Audio not yet making a whole 100 ms window.
    private var partialWindowData = Data()

    init(maximumSeconds: Double = defaultMaximumSeconds) {
        self.maximumSeconds = maximumSeconds
    }

    mutating func append(_ pcm16Data: Data) {
        guard !pcm16Data.isEmpty else { return }
        durationSeconds += Double(pcm16Data.count) / Double(Self.sampleRate * 2)
        guard !isTooLongToKeep else { return }
        guard durationSeconds <= maximumSeconds else {
            isTooLongToKeep = true
            pcm16AudioData = Data()
            partialWindowData = Data()
            return
        }
        pcm16AudioData.append(pcm16Data)
        partialWindowData.append(pcm16Data)
        while partialWindowData.count >= Self.windowByteCount {
            let windowData = partialWindowData.prefix(Self.windowByteCount)
            partialWindowData = Data(partialWindowData.dropFirst(Self.windowByteCount))
            if AudioSilenceGate.peakRootMeanSquare(ofPCM16MonoAudio: Data(windowData), sampleRate: Self.sampleRate)
                >= Self.audibleRootMeanSquare {
                audibleSeconds += 0.1
            }
        }
    }
}

/// When the recording is worth transcribing. Pure.
nonisolated enum RecordingFallbackDecision {
    enum StreamOutcome {
        /// A stream was opened (or tried) and failed or couldn't start.
        case streamFailed
        /// No stream was ever meant to open: the recording is the only
        /// way the take is heard.
        case noStream
        /// The stream answered with no words.
        case answeredNothing
        /// The stream answered before every stretch was in: as good as a
        /// failure for the words it's missing.
        case answeredIncompletely
    }

    /// After a failure or an incomplete answer, any real speech is worth
    /// sending.
    static let minimumAudibleSecondsAfterFailure: Double = 0.5
    /// An empty answer to a short sound is believed; to two seconds of
    /// speech it isn't.
    static let minimumAudibleSecondsAfterEmptyAnswer: Double = 2

    static func shouldTranscribeRecording(after streamOutcome: StreamOutcome, recording: TakeRecording) -> Bool {
        guard !recording.isTooLongToKeep else { return false }
        switch streamOutcome {
        case .noStream:
            // Whether there is speech is the batch transcriber's own
            // silence gate to say (`AudioSilenceGate.isSilent`); a short or
            // quiet take is still sent once.
            return true
        case .streamFailed, .answeredIncompletely:
            return recording.audibleSeconds >= minimumAudibleSecondsAfterFailure - 0.001
        case .answeredNothing:
            return recording.audibleSeconds >= minimumAudibleSecondsAfterEmptyAnswer - 0.001
        }
    }
}

/// A stream with the take's recording behind it (see the file comment).
final class RecordingFallbackTranscriptionSession: BuddyStreamingTranscriptionSession {
    typealias RecordingTranscriber = (_ pcm16AudioData: Data) async throws -> String

    /// Returns at once, recording from the first buffer. The stream (unless
    /// `startsStream` is false) opens beside it, and the audio heard
    /// meanwhile goes to it in order once it's open. A stream that can't
    /// open leaves the take to the recording. `streamUsageTally` counts the
    /// audio that reaches the stream.
    static func start(
        serviceName: String,
        startsStream: Bool,
        makeStream: (_ callbacks: InnerTranscriptionStreamCallbacks) -> any LiveTranscriptionStream,
        transcribeRecording: @escaping RecordingTranscriber,
        recordingWaitSeconds: @escaping (_ audioDurationSeconds: TimeInterval) -> TimeInterval,
        maximumRecordingSeconds: Double = TakeRecording.defaultMaximumSeconds,
        streamUsageTally: SpeechToTextSessionTally? = nil,
        callbacks: TranscriptionStreamCallbacks
    ) -> RecordingFallbackTranscriptionSession {
        let session = RecordingFallbackTranscriptionSession(
            serviceName: serviceName,
            startsStream: startsStream,
            transcribeRecording: transcribeRecording,
            recordingWaitSeconds: recordingWaitSeconds,
            maximumRecordingSeconds: maximumRecordingSeconds,
            streamUsageTally: streamUsageTally,
            callbacks: callbacks
        )
        guard startsStream else { return session }
        let streamSession = makeStream(InnerTranscriptionStreamCallbacks(
            onTranscriptUpdate: { [weak session] transcriptText in session?.streamTranscriptUpdated(transcriptText) },
            onCommittedTextUpdate: { [weak session] committedText in session?.streamCommittedTextUpdated(committedText) },
            onFinalTranscriptReady: { [weak session] transcriptText, isComplete in
                session?.streamAnswered(transcriptText, isComplete: isComplete)
            },
            onError: { [weak session] error in session?.streamFailed(error) }
        ))
        session.open(streamSession)
        return session
    }

    private let serviceName: String
    private let startsStream: Bool
    private let transcribeRecording: RecordingTranscriber
    private let recordingWaitSeconds: (TimeInterval) -> TimeInterval
    private let callbacks: TranscriptionStreamCallbacks
    /// The stream's billed seconds: told when it opens, given each buffer
    /// that reaches it, and ended once with the take.
    private let streamUsageTally: SpeechToTextSessionTally?
    private let audioPCM16Converter = BuddyPCM16AudioConverter(targetSampleRate: Double(TakeRecording.sampleRate))
    private let stateQueue = DispatchQueue(label: "com.elfhub.recording-fallback.state")
    /// The audio heard while the stream opens waits here for it (≤ 30 s).
    private let audioWaitingForTheStream = CaptureFirstAudioBuffer()

    /// `stateQueue` only.
    private var recording: TakeRecording
    /// Made at the start; it gets audio and the final request once it's open.
    private var streamSession: (any BuddyStreamingTranscriptionSession)?
    private var isStreamOpen = false
    private var hasStreamFailed = false
    private var streamError: Error?
    private var hasRequestedFinalTranscript = false
    private var hasFinished = false
    private var recordingTranscriptionTask: Task<Void, Never>?
    /// The words of a stream's incomplete answer, kept in case the
    /// recording gives none.
    private var incompleteStreamTranscriptText: String?

    private init(
        serviceName: String,
        startsStream: Bool,
        transcribeRecording: @escaping RecordingTranscriber,
        recordingWaitSeconds: @escaping (TimeInterval) -> TimeInterval,
        maximumRecordingSeconds: Double,
        streamUsageTally: SpeechToTextSessionTally?,
        callbacks: TranscriptionStreamCallbacks
    ) {
        self.recording = TakeRecording(maximumSeconds: maximumRecordingSeconds)
        self.serviceName = serviceName
        self.startsStream = startsStream
        self.transcribeRecording = transcribeRecording
        self.recordingWaitSeconds = recordingWaitSeconds
        self.streamUsageTally = streamUsageTally
        self.callbacks = callbacks
    }

    /// The stream connects in a task of its own (it gives up by itself in
    /// `TranscriptionDeadline.streamOpenTimeoutSeconds`); the take records
    /// meanwhile.
    private func open(_ streamSession: any LiveTranscriptionStream) {
        stateQueue.sync { self.streamSession = streamSession }
        Task { [weak self] in
            // A take cancelled in the turn it started (this task runs after
            // it) never opens a socket with the user's key.
            guard self?.isStillWaitingForTheStream == true else { return }
            do {
                try await streamSession.open()
                guard let self else {
                    streamSession.cancel()
                    return
                }
                self.streamOpened(streamSession)
            } catch {
                self?.streamFailed(error)
            }
        }
    }

    /// False once the take was cancelled or ended, or its stream given up on.
    private var isStillWaitingForTheStream: Bool {
        stateQueue.sync { !hasFinished && !hasStreamFailed }
    }

    private func streamOpened(_ openedStreamSession: any BuddyStreamingTranscriptionSession) {
        stateQueue.sync {
            guard !hasStreamFailed, !hasFinished else {
                openedStreamSession.cancel()
                return
            }
            isStreamOpen = true
            // From here the stream is billed for the audio it's sent.
            streamUsageTally?.connectionOpened()
            // What was heard while it opened goes first, in order; new audio
            // follows straight through. Each buffer is counted as it's
            // handed over, so audio that waited and was let go never is.
            if let streamUsageTally {
                audioWaitingForTheStream.attach(AudioCountingStreamSession(
                    countedStreamSession: openedStreamSession,
                    streamUsageTally: streamUsageTally
                ))
            } else {
                audioWaitingForTheStream.attach(openedStreamSession)
            }
            if hasRequestedFinalTranscript {
                openedStreamSession.requestFinalTranscript()
            }
        }
    }

    // MARK: BuddyStreamingTranscriptionSession

    /// The stream's own wait, plus time to transcribe the recording if it
    /// comes to that.
    var finalTranscriptFallbackDelaySeconds: TimeInterval {
        stateQueue.sync {
            let recordingWait = recordingWaitSeconds(recording.durationSeconds)
            guard let streamSession, !hasStreamFailed else { return recordingWait }
            var streamWait = streamSession.finalTranscriptFallbackDelaySeconds
            if !isStreamOpen {
                // Still opening: it may take its whole open time first.
                streamWait += TranscriptionDeadline.streamOpenTimeoutSeconds
            }
            return recording.isTooLongToKeep ? streamWait : streamWait + recordingWait
        }
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        let pcm16AudioData = audioPCM16Converter.convertToPCM16Data(from: audioBuffer) ?? Data()
        let feedsTheStream: Bool = stateQueue.sync {
            recording.append(pcm16AudioData)
            return streamSession != nil && !hasStreamFailed
        }
        guard feedsTheStream else { return }
        // Straight to the stream once it's open; until then a copy waits.
        // Audio that can't wait would be missing from the stream's answer,
        // so the stream is given up for the recording.
        if !audioWaitingForTheStream.append(audioBuffer) {
            streamFailed(TranscriptionStreamOpenTimeoutError(serviceName: serviceName))
        }
    }

    func provideTextBeforeSpeech(_ textBeforeSpeech: String) {
        let streamSessionForText = stateQueue.sync { streamSession }
        streamSessionForText?.provideTextBeforeSpeech(textBeforeSpeech)
    }

    func requestFinalTranscript() {
        let resamplerTailAudioData = audioPCM16Converter.flushRemainingAudio() ?? Data()
        stateQueue.async {
            guard !self.hasRequestedFinalTranscript, !self.hasFinished else { return }
            self.hasRequestedFinalTranscript = true
            self.recording.append(resamplerTailAudioData)
            guard let streamSession = self.streamSession, !self.hasStreamFailed else {
                self.finishWithoutTheStream()
                return
            }
            // A stream still opening is asked once it's open; if it never
            // opens, the recording is transcribed then.
            if self.isStreamOpen {
                streamSession.requestFinalTranscript()
            }
        }
    }

    func cancel() {
        stateQueue.async {
            self.markTheTakeFinished()
            self.streamSession?.cancel()
            self.streamSession = nil
            self.audioWaitingForTheStream.reset()
            self.recordingTranscriptionTask?.cancel()
            self.recording = TakeRecording()
        }
    }

    // MARK: The stream's reports

    private func streamTranscriptUpdated(_ transcriptText: String) {
        stateQueue.async {
            guard !self.hasFinished, !self.hasStreamFailed else { return }
            self.callbacks.onTranscriptUpdate(transcriptText)
        }
    }

    private func streamCommittedTextUpdated(_ committedText: String) {
        stateQueue.async {
            guard !self.hasFinished, !self.hasStreamFailed else { return }
            self.callbacks.onCommittedTextUpdate(committedText)
        }
    }

    private func streamAnswered(_ transcriptText: String, isComplete: Bool) {
        stateQueue.async {
            guard !self.hasFinished, !self.hasStreamFailed else { return }
            let hasWords = !transcriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            // A complete answer with words is the take's transcript.
            if isComplete && hasWords {
                self.markTheTakeFinished()
                self.callbacks.onFinalTranscriptReady(transcriptText)
                return
            }
            // The recording is what would save the take now. Over the cap
            // it's gone: an incomplete answer's words are the best the take
            // has; with no words, say the take was too long, whatever was
            // audible (the audible count stops at the cap).
            if self.recording.isTooLongToKeep {
                self.markTheTakeFinished()
                if hasWords {
                    self.callbacks.onFinalTranscriptReady(transcriptText)
                } else {
                    self.callbacks.onError(TakeTooLongToKeepError())
                }
                return
            }
            let streamOutcome: RecordingFallbackDecision.StreamOutcome = isComplete ? .answeredNothing : .answeredIncompletely
            if RecordingFallbackDecision.shouldTranscribeRecording(after: streamOutcome, recording: self.recording) {
                if isComplete {
                    print("[\(self.serviceName)] ⚠️ No words for \(String(format: "%.1f", self.recording.audibleSeconds)) s of speech; transcribing the recording")
                } else {
                    print("[\(self.serviceName)] ⚠️ The stream answered before every stretch was in; transcribing the recording")
                    self.incompleteStreamTranscriptText = hasWords ? transcriptText : nil
                }
                self.hasStreamFailed = true
                self.startTranscribingRecording()
                return
            }
            self.markTheTakeFinished()
            self.callbacks.onFinalTranscriptReady(transcriptText)
        }
    }

    private func streamFailed(_ error: Error) {
        stateQueue.async {
            guard !self.hasFinished, !self.hasStreamFailed else { return }
            guard !self.recording.isTooLongToKeep else {
                self.markTheTakeFinished()
                self.callbacks.onError(TakeTooLongToKeepError())
                return
            }
            // Keep recording: the take is transcribed from the recording
            // once the user lets go.
            print("[\(self.serviceName)] ⚠️ The stream failed or couldn't open (\(error.localizedDescription)); the recording will be transcribed at the end")
            self.hasStreamFailed = true
            self.streamError = error
            self.streamSession?.cancel()
            self.streamSession = nil
            self.audioWaitingForTheStream.reset()
            if self.hasRequestedFinalTranscript {
                self.finishWithoutTheStream()
            }
        }
    }

    /// Call only on `stateQueue`. The take is over: the stream's seconds are
    /// reported now (once, and only if it opened).
    private func markTheTakeFinished() {
        hasFinished = true
        streamUsageTally?.sessionEnded()
    }

    // MARK: Transcribing the recording

    /// Call only on `stateQueue`, once the take has ended.
    private func finishWithoutTheStream() {
        let streamOutcome: RecordingFallbackDecision.StreamOutcome = startsStream ? .streamFailed : .noStream
        if RecordingFallbackDecision.shouldTranscribeRecording(after: streamOutcome, recording: recording) {
            startTranscribingRecording()
            return
        }
        markTheTakeFinished()
        if recording.isTooLongToKeep {
            // Said whether or not the stream failed too: in recording-only
            // mode there is no stream error, and "nothing was said" would
            // be false.
            callbacks.onError(TakeTooLongToKeepError())
        } else {
            // Nothing audible was said: there's nothing to lose.
            callbacks.onFinalTranscriptReady("")
        }
    }

    /// Call only on `stateQueue`.
    private func startTranscribingRecording() {
        guard recordingTranscriptionTask == nil else { return }
        let recordedPCM16AudioData = recording.pcm16AudioData
        let transcribeRecording = self.transcribeRecording
        recordingTranscriptionTask = Task { [weak self] in
            do {
                let transcriptText = try await transcribeRecording(recordedPCM16AudioData)
                self?.recordingTranscribed(.success(transcriptText))
            } catch {
                guard !Task.isCancelled else { return }
                self?.recordingTranscribed(.failure(error))
            }
        }
    }

    private func recordingTranscribed(_ result: Result<String, Error>) {
        stateQueue.async {
            guard !self.hasFinished else { return }
            self.markTheTakeFinished()
            self.recording = TakeRecording()
            // When the recording gives no words after an incomplete answer,
            // the words the stream did hear are better than losing the take.
            switch result {
            case let .success(transcriptText):
                if transcriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let incompleteStreamTranscriptText = self.incompleteStreamTranscriptText {
                    self.callbacks.onFinalTranscriptReady(incompleteStreamTranscriptText)
                    return
                }
                if !transcriptText.isEmpty {
                    self.callbacks.onTranscriptUpdate(transcriptText)
                }
                self.callbacks.onFinalTranscriptReady(transcriptText)
            case let .failure(error):
                print("[\(self.serviceName)] ❌ Transcribing the recording failed: \(error.localizedDescription)")
                if let incompleteStreamTranscriptText = self.incompleteStreamTranscriptText {
                    self.callbacks.onFinalTranscriptReady(incompleteStreamTranscriptText)
                } else {
                    self.callbacks.onError(error)
                }
            }
        }
    }
}

/// The opened stream as the waiting audio is handed to it: each buffer is
/// counted on its way in, so what's counted is exactly what reached the
/// stream. Only `CaptureFirstAudioBuffer` holds it, and only hands it audio.
private final class AudioCountingStreamSession: BuddyStreamingTranscriptionSession {
    private let countedStreamSession: any BuddyStreamingTranscriptionSession
    private let streamUsageTally: SpeechToTextSessionTally

    init(countedStreamSession: any BuddyStreamingTranscriptionSession, streamUsageTally: SpeechToTextSessionTally) {
        self.countedStreamSession = countedStreamSession
        self.streamUsageTally = streamUsageTally
    }

    var finalTranscriptFallbackDelaySeconds: TimeInterval {
        countedStreamSession.finalTranscriptFallbackDelaySeconds
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        streamUsageTally.countAudioSent(audioBuffer)
        countedStreamSession.appendAudioBuffer(audioBuffer)
    }

    func requestFinalTranscript() {
        countedStreamSession.requestFinalTranscript()
    }

    func cancel() {
        countedStreamSession.cancel()
    }

    func provideTextBeforeSpeech(_ textBeforeSpeech: String) {
        countedStreamSession.provideTextBeforeSpeech(textBeforeSpeech)
    }
}
