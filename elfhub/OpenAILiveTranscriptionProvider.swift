//
//  OpenAILiveTranscriptionProvider.swift
//  elfhub
//
//  Live speech recognition with OpenAI's gpt-live-transcribe, using the
//  user's OpenAI key (Settings › Providers and keys). The socket is OpenAI's Realtime
//  API in transcription mode (`wss://api.openai.com/v1/realtime?intent=
//  transcription`, the key as a Bearer header). The first message asks for
//  a transcription session: 24 kHz 16-bit PCM, the Elfs' names and the
//  user's words as `keywords`, the chosen language as `languages`, and no
//  turn detection — the model takes none, so elfhub commits the audio
//  itself: at each pause of 0.6 s after speech, and every 30 s regardless
//  (`OpenAILiveCommitScheduler`). If OpenAI refuses the vocabulary or the
//  language, the session is asked for once more without them.
//
//  Each commit becomes an item: its text arrives as deltas, then once
//  completed. Items of different stretches can finish out of order, so the
//  transcript follows the order they were committed in
//  (`OpenAILiveTranscriptItems`). Completed items in order are committed
//  text (Type as I speak). Letting go commits the rest, and the answer
//  waits for every commit to be acknowledged and every item completed; an
//  empty commit (`input_audio_buffer_commit_empty`) counts as answered. An
//  answer given before that (the grace deadline passed, or the socket
//  broke) says it isn't complete, and the take's recording is transcribed.
//
//  The audio the socket is sent is counted (`.openAILiveStream`), and the
//  recording's upload, if it comes to that, under gpt-transcribe.
//

import AVFoundation
import Foundation

struct OpenAILiveTranscriptionError: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

/// The Realtime transcription wire format, pure so it can be tested.
enum OpenAILiveTranscriptionProtocol {
    static let websocketURLString = "wss://api.openai.com/v1/realtime?intent=transcription"
    static let modelName = "gpt-live-transcribe"
    /// OpenAI refuses PCM rates under 24 kHz for the Realtime API.
    static let sampleRate = 24_000
    /// Audio goes in chunks of at least 100 ms (16-bit mono: 2 bytes a sample).
    static let minimumAudioChunkByteCount = sampleRate * 2 / 10
    static let keywordLimits = TranscriptionKeytermBudget.Limits.openAIKeywords

    /// The first message: a transcription session. `keywords` and
    /// `languageCode` are left out when empty (and on the retry after
    /// OpenAI refused them).
    static func sessionUpdateMessage(keywords: [String], languageCode: String?) -> String {
        var transcription: [String: Any] = ["model": modelName]
        let selectedKeywords = TranscriptionKeytermBudget.selectKeyterms(from: keywords, within: keywordLimits)
        if !selectedKeywords.isEmpty {
            transcription["keywords"] = selectedKeywords
        }
        if let languageCode, !languageCode.isEmpty {
            transcription["languages"] = [languageCode]
        }
        let payload: [String: Any] = [
            "type": "session.update",
            "session": [
                "type": "transcription",
                "audio": [
                    "input": [
                        "format": ["type": "audio/pcm", "rate": sampleRate],
                        "transcription": transcription,
                        "turn_detection": NSNull(),
                    ] as [String: Any],
                ],
            ] as [String: Any],
        ]
        return jsonString(payload)
    }

    static func audioAppendMessage(pcm16AudioData: Data) -> String {
        jsonString(["type": "input_audio_buffer.append", "audio": pcm16AudioData.base64EncodedString()])
    }

    static let commitMessage = #"{"type":"input_audio_buffer.commit"}"#

    enum ServerMessage: Equatable {
        /// The session took the settings: audio can go.
        case sessionUpdated
        /// A commit was taken; its words will come as this item.
        case committed(itemIdentifier: String)
        case delta(itemIdentifier: String, text: String)
        case completed(itemIdentifier: String, transcript: String)
        /// The item's transcription failed: nothing will come for it.
        case itemFailed(itemIdentifier: String)
        /// A commit with too little audio: nothing to transcribe, not an error.
        case emptyCommit
        case failure(String)
        case other
    }

    private struct ServerMessageFields: Decodable {
        struct ErrorFields: Decodable {
            let code: String?
            let message: String?
        }

        let type: String
        let item_id: String?
        let delta: String?
        let transcript: String?
        let error: ErrorFields?
    }

    static func serverMessage(from text: String) -> ServerMessage {
        guard let fields = try? JSONDecoder().decode(ServerMessageFields.self, from: Data(text.utf8)) else {
            return .other
        }
        switch fields.type {
        case "session.updated", "transcription_session.updated":
            return .sessionUpdated
        case "input_audio_buffer.committed":
            guard let itemIdentifier = fields.item_id else { return .other }
            return .committed(itemIdentifier: itemIdentifier)
        case "conversation.item.input_audio_transcription.delta":
            guard let itemIdentifier = fields.item_id else { return .other }
            return .delta(itemIdentifier: itemIdentifier, text: fields.delta ?? "")
        case "conversation.item.input_audio_transcription.completed":
            guard let itemIdentifier = fields.item_id else { return .other }
            return .completed(itemIdentifier: itemIdentifier, transcript: fields.transcript ?? "")
        case "conversation.item.input_audio_transcription.failed":
            guard let itemIdentifier = fields.item_id else { return .other }
            return .itemFailed(itemIdentifier: itemIdentifier)
        case "error":
            switch fields.error?.code {
            case "input_audio_buffer_commit_empty":
                return .emptyCommit
            case "invalid_api_key":
                return .failure(
                    String(
                        localized: "OpenAI didn't accept the key for speech recognition. Check it in Settings › Providers and keys.",
                        comment: "Speech-to-text error: OpenAI live refused the key."
                    )
                )
            case "insufficient_quota":
                return .failure(String(
                    localized: "Your OpenAI account is out of credit. Add credit on OpenAI, or choose another speech-to-text in Settings › Models.",
                    comment: "Speech-to-text error: the OpenAI account has no credit."
                ))
            default:
                return .failure(
                    fields.error?.message
                        ?? String(
                            localized: "OpenAI live speech recognition returned an error.",
                            comment: "Speech-to-text error: OpenAI live failed without a reason."
                        )
                )
            }
        default:
            return .other
        }
    }

    private static func jsonString(_ payload: [String: Any]) -> String {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let jsonString = String(data: jsonData, encoding: .utf8) else { return "{}" }
        return jsonString
    }
}

/// The items of one take, in the order they were committed, so stretches
/// that finish out of order still read in the order they were said. Pure.
struct OpenAILiveTranscriptItems: Equatable {
    private var itemIdentifiersInCommitOrder: [String] = []
    private var deltaTextByItemIdentifier: [String: String] = [:]
    private var completedTextByItemIdentifier: [String: String] = [:]
    /// Stretches OpenAI couldn't transcribe: their words are missing, so the
    /// take's answer is incomplete and its recording is transcribed instead.
    private var failedItemIdentifiers: Set<String> = []

    mutating func recordCommitted(itemIdentifier: String) {
        guard !itemIdentifiersInCommitOrder.contains(itemIdentifier) else { return }
        itemIdentifiersInCommitOrder.append(itemIdentifier)
    }

    mutating func recordDelta(itemIdentifier: String, text: String) {
        recordCommitted(itemIdentifier: itemIdentifier)
        deltaTextByItemIdentifier[itemIdentifier, default: ""] += text
    }

    mutating func recordCompleted(itemIdentifier: String, transcript: String) {
        recordCommitted(itemIdentifier: itemIdentifier)
        completedTextByItemIdentifier[itemIdentifier] = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Nothing will come for it: it counts as completed, with no words, and
    /// is remembered as failed.
    mutating func recordFailed(itemIdentifier: String) {
        recordCompleted(itemIdentifier: itemIdentifier, transcript: "")
        failedItemIdentifiers.insert(itemIdentifier)
    }

    /// Whether any stretch of the take couldn't be transcribed.
    var hasFailedItems: Bool {
        !failedItemIdentifiers.isEmpty
    }

    var areAllCommittedItemsCompleted: Bool {
        itemIdentifiersInCommitOrder.allSatisfy { completedTextByItemIdentifier[$0] != nil }
    }

    /// Completed items from the first on, up to the first still coming: the
    /// words that won't change any more.
    var committedText: String {
        var committedSegments: [String] = []
        for itemIdentifier in itemIdentifiersInCommitOrder {
            guard let completedText = completedTextByItemIdentifier[itemIdentifier] else { break }
            committedSegments.append(completedText)
        }
        return Self.joined(committedSegments)
    }

    /// Everything so far: completed text, else the deltas heard so far.
    var fullTranscript: String {
        Self.joined(itemIdentifiersInCommitOrder.map { itemIdentifier in
            completedTextByItemIdentifier[itemIdentifier]
                ?? deltaTextByItemIdentifier[itemIdentifier]?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? ""
        })
    }

    private static func joined(_ segments: [String]) -> String {
        segments.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// When to commit the audio: gpt-live-transcribe has no turn detection, so
/// elfhub ends each stretch itself. Pure; fed each chunk's length and
/// whether it was quiet.
struct OpenAILiveCommitScheduler: Equatable {
    /// A pause this long after speech commits…
    static let pauseSeconds: Double = 0.6
    /// …once at least this much audio is uncommitted.
    static let minimumUncommittedSeconds: Double = 1.0
    /// Long talk without a pause commits anyway, so the answer at key-up
    /// never waits on a long stretch.
    static let commitRegardlessAfterSeconds: Double = 30
    /// A chunk quieter than this (root mean square, 0…1) counts as pause.
    static let pauseRootMeanSquare: Float = 0.01

    private(set) var uncommittedSeconds: Double = 0
    private(set) var trailingPauseSeconds: Double = 0
    private(set) var hasHeardSpeechSinceLastCommit = false

    /// Adds one chunk; true when a commit should follow it.
    mutating func shouldCommit(afterChunkOfSeconds chunkSeconds: Double, isQuiet: Bool) -> Bool {
        uncommittedSeconds += chunkSeconds
        trailingPauseSeconds = isQuiet ? trailingPauseSeconds + chunkSeconds : 0
        if !isQuiet { hasHeardSpeechSinceLastCommit = true }

        let isPauseAfterSpeech = hasHeardSpeechSinceLastCommit
            && uncommittedSeconds >= Self.minimumUncommittedSeconds - 0.001
            && trailingPauseSeconds >= Self.pauseSeconds - 0.001
        let isLongStretchOfSpeech = hasHeardSpeechSinceLastCommit
            && uncommittedSeconds >= Self.commitRegardlessAfterSeconds - 0.001
        guard isPauseAfterSpeech || isLongStretchOfSpeech else {
            // Silence alone is never committed; it just stops counting up.
            if !hasHeardSpeechSinceLastCommit { uncommittedSeconds = 0 }
            return false
        }
        uncommittedSeconds = 0
        trailingPauseSeconds = 0
        hasHeardSpeechSinceLastCommit = false
        return true
    }
}

final class OpenAILiveTranscriptionProvider: BuddyTranscriptionProvider {
    /// The OpenAI key (nil when no OpenAI account is saved).
    private let apiKey: String?
    private let usageReporter: SpeechServiceUsageReporter

    init(apiKey: String?, usageReporter: @escaping SpeechServiceUsageReporter = SpeechServiceUsageLedger.reportToSharedLedger) {
        self.apiKey = apiKey
        self.usageReporter = usageReporter
    }

    let displayName = "OpenAI live"
    let requiresSpeechRecognitionPermission = false
    /// Every stretch is committed at a pause, and completes while speaking.
    let canCommitTextWhileSpeaking = true

    var isConfigured: Bool {
        apiKey?.isEmpty == false
    }

    var unavailableExplanation: String? {
        isConfigured
            ? nil
            : String(
                localized: "Add your OpenAI key in Settings › Providers and keys to use OpenAI live speech recognition.",
                comment: "Speech-to-text error: OpenAI live has no key."
            )
    }

    /// One long-lived URLSession shared by every session (a session per
    /// recording corrupts the connection pool; see AssemblyAI's provider).
    private let sharedWebSocketURLSession = URLSession(configuration: .default)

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

    /// Commits at pauses either way (the model has no turn detection), so
    /// the options change nothing.
    func startStreamingSession(
        keyterms: [String],
        options: TranscriptionSessionOptions,
        onTranscriptUpdate: @escaping (String) -> Void,
        onCommittedTextUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        guard let apiKey, !apiKey.isEmpty else {
            throw OpenAILiveTranscriptionError(
                message: unavailableExplanation
                    ?? String(
                        localized: "OpenAI live speech recognition isn't set up.",
                        comment: "Speech-to-text error: OpenAI live isn't set up."
                    )
            )
        }
        let languageCode = SpeechRecognitionLanguageSettings.chosenLanguageCode
        let urlSession = sharedWebSocketURLSession
        // If the live stream fails, the take's recording goes to OpenAI's
        // gpt-transcribe file endpoint with the same key.
        let fileTranscriptionProvider = OpenAIAudioTranscriptionProvider(
            baseURL: WhisperTranscriptionEndpointPreset.openAI.baseURL,
            apiKey: apiKey,
            modelName: WhisperTranscriptionEndpointPreset.openAI.modelName,
            usageReporter: usageReporter
        )
        return RecordingFallbackTranscriptionSession.start(
            serviceName: "OpenAI live",
            startsStream: true,
            makeStream: { streamCallbacks in
                OpenAILiveTranscriptionSession(
                    apiKey: apiKey,
                    makeWebSocket: { websocketRequest in urlSession.webSocketTask(with: websocketRequest) },
                    keywords: keyterms,
                    languageCode: languageCode,
                    onTranscriptUpdate: streamCallbacks.onTranscriptUpdate,
                    onCommittedTextUpdate: streamCallbacks.onCommittedTextUpdate,
                    onFinalTranscriptReady: streamCallbacks.onFinalTranscriptReady,
                    onError: streamCallbacks.onError
                )
            },
            transcribeRecording: { pcm16AudioData in
                try await fileTranscriptionProvider.transcribeRecording(pcm16AudioData: pcm16AudioData, keyterms: keyterms)
            },
            recordingWaitSeconds: OpenAITranscriptionTiming.finalTranscriptWaitSeconds(forAudioDurationSeconds:),
            streamUsageTally: SpeechToTextSessionTally(target: .openAILiveStream, billing: .audioSent, reporter: usageReporter),
            callbacks: TranscriptionStreamCallbacks(
                onTranscriptUpdate: onTranscriptUpdate,
                onCommittedTextUpdate: onCommittedTextUpdate,
                onFinalTranscriptReady: onFinalTranscriptReady,
                onError: onError
            )
        )
    }
}

final class OpenAILiveTranscriptionSession: NSObject, LiveTranscriptionStream {
    /// How long to wait for the last stretch's words after letting go,
    /// before using what was heard so far.
    private static let explicitFinalTranscriptGracePeriodSeconds = 5.0

    let finalTranscriptFallbackDelaySeconds: TimeInterval = 6.0

    private let apiKey: String
    private let keywords: [String]
    private let languageCode: String?
    private let onTranscriptUpdate: (String) -> Void
    private let onCommittedTextUpdate: (String) -> Void
    private let onFinalTranscriptReady: (_ transcriptText: String, _ isComplete: Bool) -> Void
    private let onError: (Error) -> Void

    private let stateQueue = DispatchQueue(label: "com.elfhub.openai-live.state")
    private let sendQueue = DispatchQueue(label: "com.elfhub.openai-live.send")
    private let audioPCM16Converter = BuddyPCM16AudioConverter(targetSampleRate: Double(OpenAILiveTranscriptionProtocol.sampleRate))
    private let makeWebSocket: (URLRequest) -> any TranscriptionWebSocket
    private let scheduleStreamOpenDeadline: TranscriptionDeadlineScheduler
    private let scheduleFinalTranscriptDeadline: TranscriptionDeadlineScheduler

    /// Set on `stateQueue`, where `cancel()` reads it.
    private var webSocketTask: (any TranscriptionWebSocket)?
    /// `stateQueue` only: a session cancelled before it opened never makes
    /// its socket.
    private var isCancelled = false
    /// `sendQueue` only: audio not sent yet, until it makes a whole chunk;
    /// whether audio went since the last commit; when to commit.
    private var pendingPCM16AudioData = Data()
    private var hasUncommittedAudio = false
    private var commitScheduler = OpenAILiveCommitScheduler()
    /// `stateQueue` only.
    private var transcriptItems = OpenAILiveTranscriptItems()
    private var lastReportedCommittedText = ""
    /// Commits sent that OpenAI hasn't acknowledged yet.
    private var unacknowledgedCommitCount = 0
    private var hasRetriedWithoutVocabulary = false
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var hasResolvedReadyContinuation = false
    private var hasDeliveredFinalTranscript = false
    private var hasFailed = false
    private var isAwaitingExplicitFinalTranscript = false
    private var explicitFinalTranscriptDeadlineWorkItem: DispatchWorkItem?

    init(
        apiKey: String,
        makeWebSocket: @escaping (URLRequest) -> any TranscriptionWebSocket,
        keywords: [String],
        languageCode: String?,
        scheduleStreamOpenDeadline: @escaping TranscriptionDeadlineScheduler = TranscriptionDeadline.onTheMainQueue,
        scheduleFinalTranscriptDeadline: @escaping TranscriptionDeadlineScheduler = TranscriptionDeadline.onTheMainQueue,
        onTranscriptUpdate: @escaping (String) -> Void,
        onCommittedTextUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (_ transcriptText: String, _ isComplete: Bool) -> Void,
        onError: @escaping (Error) -> Void
    ) {
        self.apiKey = apiKey
        self.makeWebSocket = makeWebSocket
        self.scheduleStreamOpenDeadline = scheduleStreamOpenDeadline
        self.scheduleFinalTranscriptDeadline = scheduleFinalTranscriptDeadline
        self.keywords = keywords
        self.languageCode = languageCode
        self.onTranscriptUpdate = onTranscriptUpdate
        self.onCommittedTextUpdate = onCommittedTextUpdate
        self.onFinalTranscriptReady = onFinalTranscriptReady
        self.onError = onError
    }

    private var sentVocabularyOrLanguage: Bool {
        !TranscriptionKeytermBudget.selectKeyterms(from: keywords, within: OpenAILiveTranscriptionProtocol.keywordLimits).isEmpty
            || languageCode?.isEmpty == false
    }

    func open() async throws {
        guard let websocketURL = URL(string: OpenAILiveTranscriptionProtocol.websocketURLString) else {
            throw OpenAILiveTranscriptionError(message: String(
                localized: "The OpenAI live address is invalid.",
                comment: "Speech-to-text error: OpenAI live's address couldn't be read."
            ))
        }
        var websocketRequest = URLRequest(url: websocketURL)
        websocketRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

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
                // Listening and asking only once the wait is set up, so a
                // quick answer can't come before anyone waits for it.
                self.receiveNextMessage()
                self.sendQueue.async {
                    self.sendTextOnSendQueue(OpenAILiveTranscriptionProtocol.sessionUpdateMessage(
                        keywords: self.keywords,
                        languageCode: self.languageCode
                    ))
                }
            }
        }
    }

    /// Call only on `stateQueue`. A service that hasn't said it's ready in
    /// time is given up on, so a stuck connection can't stall the take.
    private func scheduleGivingUpIfNotReadyInTime() {
        let deadlineWorkItem = DispatchWorkItem { [weak self] in
            self?.stateQueue.async {
                guard let self, !self.hasResolvedReadyContinuation else { return }
                print("[OpenAI live] ❌ Not ready after \(Int(TranscriptionDeadline.streamOpenTimeoutSeconds)) s; giving up on the stream")
                self.failSessionOnStateQueue(with: TranscriptionStreamOpenTimeoutError(serviceName: "OpenAI live"))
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
            guard self.pendingPCM16AudioData.count >= OpenAILiveTranscriptionProtocol.minimumAudioChunkByteCount else { return }
            let chunkAudioData = self.pendingPCM16AudioData
            self.pendingPCM16AudioData = Data()

            self.sendTextOnSendQueue(OpenAILiveTranscriptionProtocol.audioAppendMessage(pcm16AudioData: chunkAudioData))
            self.hasUncommittedAudio = true

            let chunkSeconds = Double(chunkAudioData.count) / Double(OpenAILiveTranscriptionProtocol.sampleRate * 2)
            let isQuietChunk = AudioSilenceGate.peakRootMeanSquare(
                ofPCM16MonoAudio: chunkAudioData,
                sampleRate: OpenAILiveTranscriptionProtocol.sampleRate
            ) < OpenAILiveCommitScheduler.pauseRootMeanSquare
            if self.commitScheduler.shouldCommit(afterChunkOfSeconds: chunkSeconds, isQuiet: isQuietChunk) {
                self.sendCommitOnSendQueue()
            }
        }
    }

    func requestFinalTranscript() {
        // The last audio (with the resampler's tail), then a commit for
        // whatever hasn't been committed. The answer waits for every commit
        // and every item.
        let resamplerTailAudioData = audioPCM16Converter.flushRemainingAudio() ?? Data()
        sendQueue.async { [weak self] in
            guard let self else { return }
            let lastAudioData = self.pendingPCM16AudioData + resamplerTailAudioData
            self.pendingPCM16AudioData = Data()
            if !lastAudioData.isEmpty {
                self.sendTextOnSendQueue(OpenAILiveTranscriptionProtocol.audioAppendMessage(pcm16AudioData: lastAudioData))
                self.hasUncommittedAudio = true
            }
            if self.hasUncommittedAudio {
                self.sendCommitOnSendQueue()
            }
            self.stateQueue.async {
                guard !self.hasDeliveredFinalTranscript else { return }
                self.isAwaitingExplicitFinalTranscript = true
                self.scheduleExplicitFinalTranscriptDeadline()
                self.deliverFinalTranscriptIfEverythingIsIn()
            }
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

    /// Call only on `sendQueue`. The count goes up before the commit is
    /// sent, so its acknowledgement can't arrive first.
    private func sendCommitOnSendQueue() {
        hasUncommittedAudio = false
        stateQueue.sync { self.unacknowledgedCommitCount += 1 }
        sendTextOnSendQueue(OpenAILiveTranscriptionProtocol.commitMessage)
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
        switch OpenAILiveTranscriptionProtocol.serverMessage(from: text) {
        case .sessionUpdated:
            resolveReadyContinuationIfNeeded(with: .success(()))
        case .committed(let itemIdentifier):
            stateQueue.async {
                self.unacknowledgedCommitCount = max(0, self.unacknowledgedCommitCount - 1)
                self.transcriptItems.recordCommitted(itemIdentifier: itemIdentifier)
                self.deliverFinalTranscriptIfEverythingIsIn()
            }
        case .delta(let itemIdentifier, let deltaText):
            stateQueue.async {
                self.transcriptItems.recordDelta(itemIdentifier: itemIdentifier, text: deltaText)
                self.reportTranscript()
            }
        case .completed(let itemIdentifier, let transcript):
            stateQueue.async {
                self.transcriptItems.recordCompleted(itemIdentifier: itemIdentifier, transcript: transcript)
                self.reportTranscript()
                self.deliverFinalTranscriptIfEverythingIsIn()
            }
        case .itemFailed(let itemIdentifier):
            print("[OpenAI live] ⚠️ a stretch couldn't be transcribed; carrying on")
            stateQueue.async {
                self.transcriptItems.recordFailed(itemIdentifier: itemIdentifier)
                self.reportTranscript()
                self.deliverFinalTranscriptIfEverythingIsIn()
            }
        case .emptyCommit:
            stateQueue.async {
                self.unacknowledgedCommitCount = max(0, self.unacknowledgedCommitCount - 1)
                self.deliverFinalTranscriptIfEverythingIsIn()
            }
        case .failure(let message):
            stateQueue.async {
                // Refused before the session started, with words or a
                // language asked for: try once without them.
                if !self.hasResolvedReadyContinuation, !self.hasRetriedWithoutVocabulary, self.sentVocabularyOrLanguage {
                    self.hasRetriedWithoutVocabulary = true
                    print("[OpenAI live] ⚠️ session refused (\(message)); asking again without words or language")
                    self.sendQueue.async {
                        self.sendTextOnSendQueue(OpenAILiveTranscriptionProtocol.sessionUpdateMessage(keywords: [], languageCode: nil))
                    }
                    return
                }
                self.failSession(with: OpenAILiveTranscriptionError(message: message))
            }
        case .other:
            break
        }
    }

    /// Call only on `stateQueue`.
    private func reportTranscript() {
        let fullTranscriptText = transcriptItems.fullTranscript
        if !fullTranscriptText.isEmpty {
            onTranscriptUpdate(fullTranscriptText)
        }
        let committedText = transcriptItems.committedText
        if committedText != lastReportedCommittedText {
            lastReportedCommittedText = committedText
            onCommittedTextUpdate(committedText)
        }
    }

    /// Call only on `stateQueue`. Every commit acknowledged and every item
    /// completed: the transcript holds every stretch of the take.
    private var hasEveryStretchBeenTranscribed: Bool {
        unacknowledgedCommitCount == 0 && transcriptItems.areAllCommittedItemsCompleted
    }

    /// Call only on `stateQueue`.
    private func deliverFinalTranscriptIfEverythingIsIn() {
        guard isAwaitingExplicitFinalTranscript, hasEveryStretchBeenTranscribed else { return }
        deliverFinalTranscriptIfNeeded(transcriptItems.fullTranscript)
    }

    private func scheduleExplicitFinalTranscriptDeadline() {
        explicitFinalTranscriptDeadlineWorkItem?.cancel()
        let deadlineWorkItem = DispatchWorkItem { [weak self] in
            self?.stateQueue.async {
                guard let self else { return }
                self.deliverFinalTranscriptIfNeeded(self.transcriptItems.fullTranscript)
            }
        }
        explicitFinalTranscriptDeadlineWorkItem = deadlineWorkItem
        scheduleFinalTranscriptDeadline(Self.explicitFinalTranscriptGracePeriodSeconds, deadlineWorkItem)
    }

    /// Call only on `stateQueue`.
    private func deliverFinalTranscriptIfNeeded(_ transcriptText: String) {
        guard !hasDeliveredFinalTranscript else { return }
        hasDeliveredFinalTranscript = true
        explicitFinalTranscriptDeadlineWorkItem?.cancel()
        explicitFinalTranscriptDeadlineWorkItem = nil
        // At the grace deadline or after the socket broke, a stretch is
        // still out, or a stretch failed and its words are missing: the
        // answer says it's incomplete, so the recording is transcribed once.
        let isComplete = hasEveryStretchBeenTranscribed && !transcriptItems.hasFailedItems
        onFinalTranscriptReady(transcriptText, isComplete)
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
        let latestTranscriptText = transcriptItems.fullTranscript
        if isAwaitingExplicitFinalTranscript && !latestTranscriptText.isEmpty {
            print("[OpenAI live] ⚠️ Error during an active session, using what was heard: \(error.localizedDescription)")
            deliverFinalTranscriptIfNeeded(latestTranscriptText)
            return
        }
        hasFailed = true
        print("[OpenAI live] ❌ Session failed: \(error.localizedDescription)")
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
