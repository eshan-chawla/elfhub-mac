//
//  ElevenLabsScribeTranscriptionProvider.swift
//  elfhub
//
//  Streaming speech recognition with ElevenLabs Scribe (realtime), using the
//  same ElevenLabs key as the voice (Settings › Providers and keys). While the
//  push-to-talk keys are held, microphone audio goes to Scribe as 16 kHz
//  16-bit PCM in base64 chunks of at least 100 ms (ElevenLabs asks for
//  0.1–1 s; one message per tap buffer was too many); partial transcripts
//  update the live text. Letting go sends the last audio plus 0.35 s of
//  silence in a chunk that commits the segment (a bare commit with no audio
//  is refused as `commit_throttled`), and the committed text is the
//  transcript. The Elfs' names are sent as keyterms, within Scribe's
//  realtime limits (100 terms, 1,000 characters), so they're recognized,
//  and the language the user picked (`SpeechRecognitionLanguageSettings`)
//  as `language_code`, so Scribe doesn't guess it. Warnings that don't end
//  the session (`advisoryMessageTypes`) are logged, not treated as errors.
//
//  The model is Scribe v3 Live by default (v2 Realtime stays as a choice in
//  the Scribe row's editor). Long takes are committed along the way
//  (`ScribeCommitScheduler`: after 20 s at the first 0.2 s pause, at 30 s
//  regardless), so the server's own cut near 36 s never splits a word, and
//  the answer at key-up waits for every commit sent. The first chunk can
//  carry `previous_text`: up to 50 characters that come before what's said
//  (the text before the caret when dictating), for names and capitals.
//
//  The audio the socket is sent is counted under the take's model
//  (`.elevenLabsScribeStream(model:)`); the batch upload counts itself.
//  The 0.35 s of silence each committing chunk carries is sent and billed
//  too, so the session counts it at every commit (at key-up and each one
//  along the way) on the same tally the recording fallback counts the
//  take's audio on.
//

import AVFoundation
import Foundation

struct ElevenLabsScribeTranscriptionError: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

/// Scribe's realtime wire format, pure so it can be tested.
enum ElevenLabsScribeProtocol {
    static let websocketBaseURLString = "wss://api.elevenlabs.io/v1/speech-to-text/realtime"
    static let sampleRate = 16_000

    /// The realtime model.
    enum Model: String, CaseIterable, Identifiable {
        /// ElevenLabs reports far fewer errors than v2 (44 % lower semantic
        /// word error rate on FLEURS).
        case scribeV3Live = "scribe_v3_live"
        case scribeV2Realtime = "scribe_v2_realtime"

        var id: String { rawValue }

        var displayText: String {
            switch self {
            case .scribeV3Live: return "Scribe v3 Live"
            case .scribeV2Realtime: return "Scribe v2 Realtime"
            }
        }
    }

    static let defaultModel: Model = .scribeV3Live
    private static let chosenModelKey = "elevenLabsScribeModel"

    /// The user's choice (the Scribe row's editor), read at each recording's start.
    static var chosenModel: Model {
        get { UserDefaults.standard.string(forKey: chosenModelKey).flatMap(Model.init(rawValue:)) ?? defaultModel }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: chosenModelKey) }
    }

    /// `previous_text` is best kept short.
    static let maximumPreviousTextCharacterCount = 50

    /// The end of the text before what's about to be said, on one line, at
    /// most 50 characters, starting at a whole word when that loses little;
    /// nil when there's none.
    static func previousText(fromTextBeforeSpeech textBeforeSpeech: String?) -> String? {
        guard let textBeforeSpeech else { return nil }
        let oneLineText = textBeforeSpeech
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !oneLineText.isEmpty else { return nil }
        guard oneLineText.count > maximumPreviousTextCharacterCount else { return oneLineText }
        let lastCharacters = String(oneLineText.suffix(maximumPreviousTextCharacterCount))
        // Drop a word cut in half at the start, unless that would drop a lot.
        if let firstSpaceIndex = lastCharacters.firstIndex(of: " "),
           lastCharacters.distance(from: lastCharacters.startIndex, to: firstSpaceIndex) < 20 {
            return String(lastCharacters[lastCharacters.index(after: firstSpaceIndex)...])
        }
        return lastCharacters
    }
    /// Keyterms bias recognition. Over the realtime limits the server closes
    /// the connection, so the list is cut to fit, most important first.
    static let keytermLimits = TranscriptionKeytermBudget.Limits.elevenLabsRealtime
    /// Audio is sent in chunks of at least 100 ms (16-bit mono: 2 bytes a
    /// sample); ElevenLabs asks for 0.1–1 s per message.
    static let minimumAudioChunkByteCount = sampleRate * 2 / 10
    /// Silence sent with the committing chunk: 0.35 s of zeros.
    static let commitSilenceByteCount = sampleRate * 2 * 35 / 100
    /// The same silence in seconds, for the usage count: it's billed like speech.
    static let commitSilenceSeconds = Double(commitSilenceByteCount) / Double(sampleRate * 2)

    /// The audio of the chunk that commits when the key is let go: what is
    /// left of the recording, then a little silence, so the commit always
    /// carries audio (a bare commit is refused) and the last word ends.
    static func finalCommitAudio(pendingPCM16AudioData: Data) -> Data {
        pendingPCM16AudioData + Data(count: commitSilenceByteCount)
    }

    /// `languageCode` (ISO 639-1) fixes the language; nil lets Scribe detect it.
    static func websocketURL(keyterms: [String], languageCode: String? = nil, model: Model = defaultModel) throws -> URL {
        guard var websocketURLComponents = URLComponents(string: websocketBaseURLString) else {
            throw ElevenLabsScribeTranscriptionError(
                message: String(localized: "The ElevenLabs Scribe address is invalid.", comment: "Speech-to-text error shown to the user.")
            )
        }
        var queryItems = [
            URLQueryItem(name: "model_id", value: model.rawValue),
            URLQueryItem(name: "audio_format", value: "pcm_\(sampleRate)"),
            URLQueryItem(name: "commit_strategy", value: "manual"),
        ]
        if let languageCode, !languageCode.isEmpty {
            queryItems.append(URLQueryItem(name: "language_code", value: languageCode))
        }
        for keyterm in TranscriptionKeytermBudget.selectKeyterms(from: keyterms, within: keytermLimits) {
            queryItems.append(URLQueryItem(name: "keyterms", value: keyterm))
        }
        websocketURLComponents.queryItems = queryItems
        guard let websocketURL = websocketURLComponents.url else {
            throw ElevenLabsScribeTranscriptionError(
                message: String(localized: "The ElevenLabs Scribe address couldn't be made.", comment: "Speech-to-text error shown to the user.")
            )
        }
        return websocketURL
    }

    /// One `input_audio_chunk` message; `commit` ends the segment.
    /// `previousText` goes only on the first chunk of a session.
    static func audioChunkMessage(pcm16AudioData: Data, commit: Bool, previousText: String? = nil) -> String {
        var payload: [String: Any] = [
            "message_type": "input_audio_chunk",
            "audio_base_64": pcm16AudioData.base64EncodedString(),
            "commit": commit,
            "sample_rate": sampleRate,
        ]
        if let previousText, !previousText.isEmpty {
            payload["previous_text"] = previousText
        }
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let jsonString = String(data: jsonData, encoding: .utf8) else { return "{}" }
        return jsonString
    }

    enum ServerMessage: Equatable {
        case sessionStarted
        case partialTranscript(String)
        case committedTranscript(String)
        /// A warning that doesn't end the session, by its message type.
        case advisory(String)
        case failure(String)
        case other
    }

    private struct ServerMessageFields: Decodable {
        let message_type: String
        let text: String?
        let error: String?
    }

    /// Message types that end the session with an error (all carry `error`).
    static let errorMessageTypes: Set<String> = [
        "error", "auth_error", "quota_exceeded", "unaccepted_terms", "rate_limited",
        "queue_overflow", "resource_exhausted", "session_time_limit_exceeded", "input_error",
        "invalid_request", "transcriber_error",
    ]

    /// Warnings the session carries on after: a commit refused (too soon,
    /// or with no audio), a chunk too large, or too little speech to
    /// transcribe. Ending the recording on them lost what was said.
    static let advisoryMessageTypes: Set<String> = [
        "commit_throttled", "chunk_size_exceeded", "insufficient_audio_activity",
    ]

    /// Warnings meaning the committed text asked for at key-up isn't coming,
    /// so what was heard is used at once instead of waiting.
    static let advisoryMessageTypesThatEndTheWaitForTheFinalTranscript: Set<String> = [
        "commit_throttled", "insufficient_audio_activity",
    ]

    static func serverMessage(from text: String) -> ServerMessage {
        guard let messageData = text.data(using: .utf8),
              let fields = try? JSONDecoder().decode(ServerMessageFields.self, from: messageData) else {
            return .other
        }
        switch fields.message_type {
        case "session_started":
            return .sessionStarted
        case "partial_transcript":
            return .partialTranscript(fields.text ?? "")
        case "committed_transcript", "committed_transcript_with_timestamps":
            return .committedTranscript(fields.text ?? "")
        case let messageType where advisoryMessageTypes.contains(messageType):
            return .advisory(messageType)
        case let messageType where errorMessageTypes.contains(messageType):
            if messageType == "auth_error" {
                return .failure(String(
                    localized: "ElevenLabs didn't accept the key for speech recognition. Check it in Settings › Providers and keys.",
                    comment: "Speech-to-text error when ElevenLabs refuses the key."
                ))
            }
            if messageType == "quota_exceeded" {
                return .failure(String(
                    localized: "Your ElevenLabs quota is used up. Add credit on ElevenLabs, or choose another speech-to-text in Settings › Models.",
                    comment: "Speech-to-text error when the ElevenLabs quota is used up."
                ))
            }
            return .failure(fields.error ?? String(
                localized: "ElevenLabs Scribe returned an error (\(messageType)).",
                comment: "Speech-to-text error; the parenthesis holds ElevenLabs' error code."
            ))
        default:
            return .other
        }
    }
}

/// When to commit during a take. Pure, so it can be tested: fed each
/// chunk's length and whether it was quiet.
///  - Usually only long takes commit on the way: after 20 s at the first
///    0.2 s pause, or at 30 s regardless (the server cuts by itself near
///    36 s and could split a word).
///  - Typing as you speak (`commitsAtEveryPause`), every pause of 0.8 s
///    after some speech commits, so the words are typed while the user
///    talks. Silence alone never commits: there'd be nothing to type.
struct ScribeCommitScheduler: Equatable {
    /// After this much uncommitted audio, commit at the first pause.
    static let commitAtPauseAfterSeconds: Double = 20
    /// After this much, commit whatever is happening (the server cuts by
    /// itself near 36 s).
    static let commitRegardlessAfterSeconds: Double = 30
    static let pauseSeconds: Double = 0.2
    /// Typing as you speak: a pause this long after speech commits…
    static let everyPausePauseSeconds: Double = 0.8
    /// …once at least this much audio is uncommitted.
    static let everyPauseMinimumUncommittedSeconds: Double = 1.0
    /// A chunk quieter than this (root mean square, 0…1) counts as pause.
    static let pauseRootMeanSquare: Float = 0.01

    let commitsAtEveryPause: Bool
    private(set) var uncommittedSeconds: Double = 0
    private(set) var trailingPauseSeconds: Double = 0
    private(set) var hasHeardSpeechSinceLastCommit = false

    init(commitsAtEveryPause: Bool = false) {
        self.commitsAtEveryPause = commitsAtEveryPause
    }

    /// Adds one chunk; true when this chunk should carry a commit.
    mutating func shouldCommit(afterChunkOfSeconds chunkSeconds: Double, isQuiet: Bool) -> Bool {
        uncommittedSeconds += chunkSeconds
        trailingPauseSeconds = isQuiet ? trailingPauseSeconds + chunkSeconds : 0
        if !isQuiet { hasHeardSpeechSinceLastCommit = true }

        let isLongEnoughAtPause = uncommittedSeconds >= Self.commitAtPauseAfterSeconds
            && trailingPauseSeconds >= Self.pauseSeconds - 0.001
        let isPauseAfterSpeech = commitsAtEveryPause
            && hasHeardSpeechSinceLastCommit
            && uncommittedSeconds >= Self.everyPauseMinimumUncommittedSeconds - 0.001
            && trailingPauseSeconds >= Self.everyPausePauseSeconds - 0.001
        guard isLongEnoughAtPause || isPauseAfterSpeech || uncommittedSeconds >= Self.commitRegardlessAfterSeconds else {
            return false
        }
        uncommittedSeconds = 0
        trailingPauseSeconds = 0
        hasHeardSpeechSinceLastCommit = false
        return true
    }
}

final class ElevenLabsScribeTranscriptionProvider: BuddyTranscriptionProvider {
    /// The ElevenLabs key (nil when no ElevenLabs account is saved).
    private let apiKey: String?
    private let usageReporter: SpeechServiceUsageReporter

    init(apiKey: String?, usageReporter: @escaping SpeechServiceUsageReporter = SpeechServiceUsageLedger.reportToSharedLedger) {
        self.apiKey = apiKey
        self.usageReporter = usageReporter
    }

    let displayName = "ElevenLabs Scribe"
    let requiresSpeechRecognitionPermission = false

    var isConfigured: Bool {
        apiKey?.isEmpty == false
    }

    var unavailableExplanation: String? {
        isConfigured ? nil : String(
            localized: "Add your ElevenLabs key in Settings › Providers and keys to use ElevenLabs Scribe.",
            comment: "Why ElevenLabs Scribe speech-to-text can't be used yet."
        )
    }

    /// One long-lived URLSession shared by every session (a session per
    /// recording corrupts the connection pool; see AssemblyAI's provider).
    private let sharedWebSocketURLSession = URLSession(configuration: .default)

    /// Commits at each pause when asked (`ScribeCommitScheduler`).
    let canCommitTextWhileSpeaking = true

    func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        try await startStreamingSession(
            keyterms: keyterms,
            options: TranscriptionSessionOptions(),
            onTranscriptUpdate: onTranscriptUpdate,
            onCommittedTextUpdate: { _ in },
            onFinalTranscriptReady: onFinalTranscriptReady,
            onError: onError
        )
    }

    func startStreamingSession(
        keyterms: [String],
        options: TranscriptionSessionOptions,
        onTranscriptUpdate: @escaping (String) -> Void,
        onCommittedTextUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        guard let apiKey, !apiKey.isEmpty else {
            throw ElevenLabsScribeTranscriptionError(
                message: unavailableExplanation ?? String(localized: "ElevenLabs Scribe isn't set up.", comment: "Speech-to-text error shown to the user.")
            )
        }
        let languageCode = SpeechRecognitionLanguageSettings.chosenLanguageCode
        // Read once, so the stream and its usage name the same model.
        let chosenScribeModel = ElevenLabsScribeProtocol.chosenModel
        let urlSession = sharedWebSocketURLSession
        let batchTranscriber = ElevenLabsScribeBatchTranscriber(apiKey: apiKey, usageReporter: usageReporter)
        // One tally for the take: the fallback counts the audio that reaches
        // the stream and ends it, the session adds each commit's silence.
        let streamUsageTally = SpeechToTextSessionTally(
            target: .elevenLabsScribeStream(model: chosenScribeModel),
            billing: .audioSent,
            reporter: usageReporter
        )
        // The take is recorded too: batch scribe_v3 transcribes it if the
        // stream fails, or instead of the stream when the user chose it for
        // dictation (RecordingFallbackTranscription.swift).
        return RecordingFallbackTranscriptionSession.start(
            serviceName: "ElevenLabs Scribe",
            startsStream: !ElevenLabsScribeBatch.transcribesRecordingOnly(
                options: options,
                isUsedForDictation: ElevenLabsScribeBatch.isUsedForDictation
            ),
            makeStream: { streamCallbacks in
                ElevenLabsScribeTranscriptionSession(
                    apiKey: apiKey,
                    makeWebSocket: { websocketRequest in urlSession.webSocketTask(with: websocketRequest) },
                    keyterms: keyterms,
                    languageCode: languageCode,
                    model: chosenScribeModel,
                    commitsAtEveryPause: options.commitsTextWhileSpeaking,
                    usageTally: streamUsageTally,
                    onTranscriptUpdate: streamCallbacks.onTranscriptUpdate,
                    onCommittedTextUpdate: streamCallbacks.onCommittedTextUpdate,
                    onFinalTranscriptReady: streamCallbacks.onFinalTranscriptReady,
                    onError: streamCallbacks.onError
                )
            },
            transcribeRecording: { pcm16AudioData in
                try await batchTranscriber.transcribe(pcm16AudioData: pcm16AudioData, keyterms: keyterms, languageCode: languageCode)
            },
            recordingWaitSeconds: OpenAITranscriptionTiming.finalTranscriptWaitSeconds(forAudioDurationSeconds:),
            streamUsageTally: streamUsageTally,
            callbacks: TranscriptionStreamCallbacks(
                onTranscriptUpdate: onTranscriptUpdate,
                onCommittedTextUpdate: onCommittedTextUpdate,
                onFinalTranscriptReady: onFinalTranscriptReady,
                onError: onError
            )
        )
    }
}

final class ElevenLabsScribeTranscriptionSession: NSObject, LiveTranscriptionStream {
    /// How long to wait for the committed text after letting go, before
    /// using what was heard so far.
    private static let explicitFinalTranscriptGracePeriodSeconds = 2.0

    let finalTranscriptFallbackDelaySeconds: TimeInterval = 3.2

    private let apiKey: String
    private let keyterms: [String]
    /// The language the user picked, or nil to let Scribe detect it.
    private let languageCode: String?
    private let model: ElevenLabsScribeProtocol.Model
    private let onTranscriptUpdate: (String) -> Void
    /// Every committed segment so far, each time one comes (Type as I speak).
    private let onCommittedTextUpdate: (String) -> Void
    private let onFinalTranscriptReady: (_ transcriptText: String, _ isComplete: Bool) -> Void
    private let onError: (Error) -> Void

    private let stateQueue = DispatchQueue(label: "com.elfhub.elevenlabs-scribe.state")
    private let sendQueue = DispatchQueue(label: "com.elfhub.elevenlabs-scribe.send")
    private let audioPCM16Converter = BuddyPCM16AudioConverter(targetSampleRate: Double(ElevenLabsScribeProtocol.sampleRate))
    private let makeWebSocket: (URLRequest) -> any TranscriptionWebSocket
    private let scheduleStreamOpenDeadline: TranscriptionDeadlineScheduler
    private let scheduleFinalTranscriptDeadline: TranscriptionDeadlineScheduler
    /// The take's usage tally, shared with the recording fallback (which
    /// counts the take's audio and ends it). The session adds only the
    /// commit silence, which never passes through the fallback.
    private let usageTally: SpeechToTextSessionTally?

    /// Set on `stateQueue`, where `cancel()` reads it.
    private var webSocketTask: (any TranscriptionWebSocket)?
    /// `stateQueue` only: a session cancelled before it opened never makes
    /// its socket.
    private var isCancelled = false
    /// Audio not sent yet, until it makes a whole chunk. Only touched on
    /// `sendQueue`, which also keeps the chunks in order.
    private var pendingPCM16AudioData = Data()
    /// `sendQueue` only: whether a chunk went yet (previous_text rides on
    /// the first), the context for it, and when to commit a long take.
    private var hasSentFirstChunk = false
    private var previousTextForFirstChunk: String?
    private var commitScheduler: ScribeCommitScheduler
    /// `stateQueue` only: commits sent whose answer hasn't come; the answer
    /// at key-up waits for all of them.
    private var unansweredCommitCount = 0
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var hasResolvedReadyContinuation = false
    private var hasDeliveredFinalTranscript = false
    private var hasFailed = false
    private var isAwaitingExplicitFinalTranscript = false
    private var committedTranscriptSegments: [String] = []
    private var partialTranscriptText = ""
    private var explicitFinalTranscriptDeadlineWorkItem: DispatchWorkItem?

    init(
        apiKey: String,
        makeWebSocket: @escaping (URLRequest) -> any TranscriptionWebSocket,
        keyterms: [String],
        languageCode: String?,
        model: ElevenLabsScribeProtocol.Model,
        commitsAtEveryPause: Bool,
        scheduleStreamOpenDeadline: @escaping TranscriptionDeadlineScheduler = TranscriptionDeadline.onTheMainQueue,
        scheduleFinalTranscriptDeadline: @escaping TranscriptionDeadlineScheduler = TranscriptionDeadline.onTheMainQueue,
        usageTally: SpeechToTextSessionTally? = nil,
        onTranscriptUpdate: @escaping (String) -> Void,
        onCommittedTextUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (_ transcriptText: String, _ isComplete: Bool) -> Void,
        onError: @escaping (Error) -> Void
    ) {
        self.apiKey = apiKey
        self.makeWebSocket = makeWebSocket
        self.scheduleStreamOpenDeadline = scheduleStreamOpenDeadline
        self.scheduleFinalTranscriptDeadline = scheduleFinalTranscriptDeadline
        self.usageTally = usageTally
        self.keyterms = keyterms
        self.languageCode = languageCode
        self.model = model
        self.commitScheduler = ScribeCommitScheduler(commitsAtEveryPause: commitsAtEveryPause)
        self.onTranscriptUpdate = onTranscriptUpdate
        self.onCommittedTextUpdate = onCommittedTextUpdate
        self.onFinalTranscriptReady = onFinalTranscriptReady
        self.onError = onError
    }

    func open() async throws {
        var websocketRequest = URLRequest(url: try ElevenLabsScribeProtocol.websocketURL(keyterms: keyterms, languageCode: languageCode, model: model))
        websocketRequest.setValue(apiKey, forHTTPHeaderField: "xi-api-key")

        // Made and kept on `stateQueue`, so a `cancel()` either comes first
        // (no socket) or finds the socket and closes it.
        let openedWebSocketTask: (any TranscriptionWebSocket)? = stateQueue.sync {
            guard !isCancelled else { return nil }
            let webSocketTask = makeWebSocket(websocketRequest)
            self.webSocketTask = webSocketTask
            return webSocketTask
        }
        guard let openedWebSocketTask else { throw CancellationError() }
        openedWebSocketTask.resume()

        try await withCheckedThrowingContinuation { continuation in
            stateQueue.async {
                self.readyContinuation = continuation
                self.scheduleGivingUpIfNotReadyInTime()
                // Listening only once the wait is set up, so a quick
                // session_started can't come before anyone waits for it.
                self.receiveNextMessage()
            }
        }
    }

    /// Call only on `stateQueue`. A service that hasn't said it's ready in
    /// time is given up on, so a stuck connection can't stall the take.
    private func scheduleGivingUpIfNotReadyInTime() {
        let deadlineWorkItem = DispatchWorkItem { [weak self] in
            self?.stateQueue.async {
                guard let self, !self.hasResolvedReadyContinuation else { return }
                print("[ElevenLabs Scribe] ❌ Not ready after \(Int(TranscriptionDeadline.streamOpenTimeoutSeconds)) s; giving up on the stream")
                self.failSessionOnStateQueue(with: TranscriptionStreamOpenTimeoutError(serviceName: "ElevenLabs Scribe"))
            }
        }
        scheduleStreamOpenDeadline(TranscriptionDeadline.streamOpenTimeoutSeconds, deadlineWorkItem)
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        guard let audioPCM16Data = audioPCM16Converter.convertToPCM16Data(from: audioBuffer),
              !audioPCM16Data.isEmpty else {
            return
        }
        sendQueue.async { [weak self] in
            guard let self else { return }
            self.pendingPCM16AudioData.append(audioPCM16Data)
            guard self.pendingPCM16AudioData.count >= ElevenLabsScribeProtocol.minimumAudioChunkByteCount else { return }
            var chunkAudioData = self.pendingPCM16AudioData
            self.pendingPCM16AudioData = Data()

            // A long take commits at a pause (with a little silence, like
            // the last commit), so no segment runs into the server's cut.
            let chunkSeconds = Double(chunkAudioData.count) / Double(ElevenLabsScribeProtocol.sampleRate * 2)
            let isQuietChunk = AudioSilenceGate.peakRootMeanSquare(
                ofPCM16MonoAudio: chunkAudioData,
                sampleRate: ElevenLabsScribeProtocol.sampleRate
            ) < ScribeCommitScheduler.pauseRootMeanSquare
            let shouldCommit = self.commitScheduler.shouldCommit(afterChunkOfSeconds: chunkSeconds, isQuiet: isQuietChunk)
            if shouldCommit {
                chunkAudioData = ElevenLabsScribeProtocol.finalCommitAudio(pendingPCM16AudioData: chunkAudioData)
                self.usageTally?.countAudioSent(seconds: ElevenLabsScribeProtocol.commitSilenceSeconds)
                self.stateQueue.async { self.unansweredCommitCount += 1 }
            }
            self.sendTextOnSendQueue(ElevenLabsScribeProtocol.audioChunkMessage(
                pcm16AudioData: chunkAudioData,
                commit: shouldCommit,
                previousText: self.takePreviousTextForFirstChunk()
            ))
        }
    }

    /// Text that comes before what's about to be said (the text before the
    /// caret when dictating). Used only if no audio has gone yet.
    func provideTextBeforeSpeech(_ textBeforeSpeech: String) {
        sendQueue.async { [weak self] in
            guard let self, !self.hasSentFirstChunk else { return }
            self.previousTextForFirstChunk = ElevenLabsScribeProtocol.previousText(fromTextBeforeSpeech: textBeforeSpeech)
        }
    }

    /// The first chunk's previous_text, once; call only on `sendQueue`.
    private func takePreviousTextForFirstChunk() -> String? {
        guard !hasSentFirstChunk else { return nil }
        hasSentFirstChunk = true
        return previousTextForFirstChunk
    }

    func requestFinalTranscript() {
        // The last audio (with the resampler's tail) and a little silence,
        // in a chunk that commits: Scribe finalizes what it has heard. The
        // answer waits for this commit and any earlier one still unanswered.
        let resamplerTailAudioData = audioPCM16Converter.flushRemainingAudio() ?? Data()
        sendQueue.async { [weak self] in
            guard let self else { return }
            let finalCommitAudioData = ElevenLabsScribeProtocol.finalCommitAudio(
                pendingPCM16AudioData: self.pendingPCM16AudioData + resamplerTailAudioData
            )
            self.pendingPCM16AudioData = Data()
            self.usageTally?.countAudioSent(seconds: ElevenLabsScribeProtocol.commitSilenceSeconds)
            self.stateQueue.async {
                guard !self.hasDeliveredFinalTranscript else { return }
                self.unansweredCommitCount += 1
                self.isAwaitingExplicitFinalTranscript = true
                self.scheduleExplicitFinalTranscriptDeadline()
            }
            self.sendTextOnSendQueue(ElevenLabsScribeProtocol.audioChunkMessage(
                pcm16AudioData: finalCommitAudioData,
                commit: true,
                previousText: self.takePreviousTextForFirstChunk()
            ))
        }
    }

    func cancel() {
        let webSocketTaskToClose: (any TranscriptionWebSocket)? = stateQueue.sync {
            isCancelled = true
            explicitFinalTranscriptDeadlineWorkItem?.cancel()
            explicitFinalTranscriptDeadlineWorkItem = nil
            return webSocketTask
        }
        webSocketTaskToClose?.cancel(with: .goingAway, reason: nil)
    }

    private func receiveNextMessage() {
        webSocketTask?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    self.handleIncomingTextMessage(text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        self.handleIncomingTextMessage(text)
                    }
                @unknown default:
                    break
                }
                self.receiveNextMessage()
            case .failure(let error):
                self.failSession(with: error)
            }
        }
    }

    private func handleIncomingTextMessage(_ text: String) {
        switch ElevenLabsScribeProtocol.serverMessage(from: text) {
        case .sessionStarted:
            resolveReadyContinuationIfNeeded(with: .success(()))
        case .partialTranscript(let partialText):
            stateQueue.async {
                self.partialTranscriptText = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
                let fullTranscriptText = self.composeFullTranscript()
                if !fullTranscriptText.isEmpty {
                    self.onTranscriptUpdate(fullTranscriptText)
                }
            }
        case .committedTranscript(let committedText):
            stateQueue.async {
                let trimmedCommittedText = committedText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedCommittedText.isEmpty {
                    self.committedTranscriptSegments.append(trimmedCommittedText)
                    self.onCommittedTextUpdate(self.committedTranscriptSegments.joined(separator: " "))
                }
                self.partialTranscriptText = ""
                self.unansweredCommitCount = max(0, self.unansweredCommitCount - 1)
                let fullTranscriptText = self.composeFullTranscript()
                if !fullTranscriptText.isEmpty {
                    self.onTranscriptUpdate(fullTranscriptText)
                }
                if self.isAwaitingExplicitFinalTranscript && self.unansweredCommitCount == 0 {
                    self.deliverFinalTranscriptIfNeeded(fullTranscriptText)
                }
            }
        case .advisory(let messageType):
            print("[ElevenLabs Scribe] ⚠️ \(messageType); carrying on")
            guard ElevenLabsScribeProtocol.advisoryMessageTypesThatEndTheWaitForTheFinalTranscript.contains(messageType) else { return }
            // A commit answered with a warning instead of text.
            stateQueue.async {
                self.unansweredCommitCount = max(0, self.unansweredCommitCount - 1)
                guard self.isAwaitingExplicitFinalTranscript, self.unansweredCommitCount == 0 else { return }
                self.deliverFinalTranscriptIfNeeded(self.composeFullTranscript())
            }
        case .failure(let message):
            failSession(with: ElevenLabsScribeTranscriptionError(message: message))
        case .other:
            break
        }
    }

    private func composeFullTranscript() -> String {
        var transcriptSegments = committedTranscriptSegments
        if !partialTranscriptText.isEmpty {
            transcriptSegments.append(partialTranscriptText)
        }
        return transcriptSegments.joined(separator: " ")
    }

    private func scheduleExplicitFinalTranscriptDeadline() {
        explicitFinalTranscriptDeadlineWorkItem?.cancel()
        let deadlineWorkItem = DispatchWorkItem { [weak self] in
            self?.stateQueue.async {
                guard let self else { return }
                self.deliverFinalTranscriptIfNeeded(self.composeFullTranscript())
            }
        }
        explicitFinalTranscriptDeadlineWorkItem = deadlineWorkItem
        scheduleFinalTranscriptDeadline(Self.explicitFinalTranscriptGracePeriodSeconds, deadlineWorkItem)
    }

    private func deliverFinalTranscriptIfNeeded(_ transcriptText: String) {
        guard !hasDeliveredFinalTranscript else { return }
        hasDeliveredFinalTranscript = true
        explicitFinalTranscriptDeadlineWorkItem?.cancel()
        explicitFinalTranscriptDeadlineWorkItem = nil
        // At the grace deadline or after the socket broke, a commit is
        // still unanswered: the answer says it's incomplete.
        onFinalTranscriptReady(transcriptText, unansweredCommitCount == 0)
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
    }

    /// Sends one message; call only on `sendQueue`.
    private func sendTextOnSendQueue(_ text: String) {
        guard let webSocketTask else { return }
        webSocketTask.send(.string(text)) { [weak self] error in
            if let error {
                self?.failSession(with: error)
            }
        }
    }

    private func failSession(with error: Error) {
        stateQueue.async {
            self.failSessionOnStateQueue(with: error)
        }
    }

    /// Call only on `stateQueue`. A session fails once, and closes its
    /// socket: one refused or given up on before it was ready doesn't stay
    /// open.
    private func failSessionOnStateQueue(with error: Error) {
        resolveReadyContinuationOnStateQueue(with: .failure(error))
        // Closing the socket after the transcript was delivered, or after
        // the session failed, isn't another failure.
        guard !hasDeliveredFinalTranscript, !hasFailed else { return }
        let latestTranscriptText = composeFullTranscript()
        if isAwaitingExplicitFinalTranscript && !latestTranscriptText.isEmpty {
            print("[ElevenLabs Scribe] ⚠️ Error during an active session, using the partial transcript: \(error.localizedDescription)")
            deliverFinalTranscriptIfNeeded(latestTranscriptText)
            return
        }
        hasFailed = true
        print("[ElevenLabs Scribe] ❌ Session failed: \(error.localizedDescription)")
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        onError(error)
    }

    private func resolveReadyContinuationIfNeeded(with result: Result<Void, Error>) {
        stateQueue.async {
            self.resolveReadyContinuationOnStateQueue(with: result)
        }
    }

    /// Call only on `stateQueue`.
    private func resolveReadyContinuationOnStateQueue(with result: Result<Void, Error>) {
        guard !hasResolvedReadyContinuation else { return }
        hasResolvedReadyContinuation = true
        switch result {
        case .success:
            readyContinuation?.resume()
        case .failure(let error):
            readyContinuation?.resume(throwing: error)
        }
        readyContinuation = nil
    }
}
