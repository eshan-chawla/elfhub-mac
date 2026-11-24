//
//  ElevenLabsScribeTranscriptionProvider.swift
//  elfhub
//
//  Streaming speech recognition with ElevenLabs Scribe (realtime), using the
//  same ElevenLabs key as the voice (Settings › Accounts). While the
//  push-to-talk keys are held, microphone audio goes to Scribe as 16 kHz
//  16-bit PCM in base64 chunks; partial transcripts update the live text.
//  Letting go sends a last chunk that commits the segment, and the
//  committed text is the transcript. The Elfs' names are sent as keyterms
//  so they're recognized, and the language the user picked
//  (`SpeechRecognitionLanguageSettings`) as `language_code`, so Scribe
//  doesn't guess it.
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
    static let modelIdentifier = "scribe_v2_realtime"
    static let sampleRate = 16_000
    /// Keyterms bias recognition; a few dozen short ones is plenty.
    static let maximumKeytermCount = 50
    static let maximumKeytermLength = 50

    /// `languageCode` (ISO 639-1) fixes the language; nil lets Scribe detect it.
    static func websocketURL(keyterms: [String], languageCode: String? = nil) throws -> URL {
        guard var websocketURLComponents = URLComponents(string: websocketBaseURLString) else {
            throw ElevenLabsScribeTranscriptionError(message: "The ElevenLabs Scribe address is invalid.")
        }
        var queryItems = [
            URLQueryItem(name: "model_id", value: modelIdentifier),
            URLQueryItem(name: "audio_format", value: "pcm_\(sampleRate)"),
            URLQueryItem(name: "commit_strategy", value: "manual"),
        ]
        if let languageCode, !languageCode.isEmpty {
            queryItems.append(URLQueryItem(name: "language_code", value: languageCode))
        }
        let usableKeyterms = keyterms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.count <= maximumKeytermLength }
        var seenKeyterms = Set<String>()
        for keyterm in usableKeyterms where seenKeyterms.insert(keyterm.lowercased()).inserted {
            guard seenKeyterms.count <= maximumKeytermCount else { break }
            queryItems.append(URLQueryItem(name: "keyterms", value: keyterm))
        }
        websocketURLComponents.queryItems = queryItems
        guard let websocketURL = websocketURLComponents.url else {
            throw ElevenLabsScribeTranscriptionError(message: "The ElevenLabs Scribe address couldn't be made.")
        }
        return websocketURL
    }

    /// One `input_audio_chunk` message; `commit` ends the segment.
    static func audioChunkMessage(pcm16AudioData: Data, commit: Bool) -> String {
        let payload: [String: Any] = [
            "message_type": "input_audio_chunk",
            "audio_base_64": pcm16AudioData.base64EncodedString(),
            "commit": commit,
            "sample_rate": sampleRate,
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let jsonString = String(data: jsonData, encoding: .utf8) else { return "{}" }
        return jsonString
    }

    enum ServerMessage: Equatable {
        case sessionStarted
        case partialTranscript(String)
        case committedTranscript(String)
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
        "error", "auth_error", "quota_exceeded", "commit_throttled", "unaccepted_terms", "rate_limited",
        "queue_overflow", "resource_exhausted", "session_time_limit_exceeded", "input_error",
        "invalid_request", "chunk_size_exceeded", "transcriber_error",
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
        case let messageType where errorMessageTypes.contains(messageType):
            if messageType == "auth_error" {
                return .failure("ElevenLabs didn't accept the key for speech recognition.")
            }
            if messageType == "quota_exceeded" {
                return .failure("Your ElevenLabs quota is used up.")
            }
            return .failure(fields.error ?? "ElevenLabs Scribe returned an error (\(messageType)).")
        default:
            return .other
        }
    }
}

final class ElevenLabsScribeTranscriptionProvider: BuddyTranscriptionProvider {
    /// The ElevenLabs key (nil when no ElevenLabs account is saved).
    private let apiKey: String?

    init(apiKey: String?) {
        self.apiKey = apiKey
    }

    let displayName = "ElevenLabs Scribe"
    let requiresSpeechRecognitionPermission = false

    var isConfigured: Bool {
        apiKey?.isEmpty == false
    }

    var unavailableExplanation: String? {
        isConfigured ? nil : "Add your ElevenLabs key in Settings › Accounts to use ElevenLabs Scribe."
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
        guard let apiKey, !apiKey.isEmpty else {
            throw ElevenLabsScribeTranscriptionError(message: unavailableExplanation ?? "ElevenLabs Scribe isn't set up.")
        }
        let session = ElevenLabsScribeTranscriptionSession(
            apiKey: apiKey,
            urlSession: sharedWebSocketURLSession,
            keyterms: keyterms,
            languageCode: SpeechRecognitionLanguageSettings.chosenLanguageCode,
            onTranscriptUpdate: onTranscriptUpdate,
            onFinalTranscriptReady: onFinalTranscriptReady,
            onError: onError
        )
        try await session.open()
        return session
    }
}

private final class ElevenLabsScribeTranscriptionSession: NSObject, BuddyStreamingTranscriptionSession {
    /// How long to wait for the committed text after letting go, before
    /// using what was heard so far.
    private static let explicitFinalTranscriptGracePeriodSeconds = 2.0

    let finalTranscriptFallbackDelaySeconds: TimeInterval = 3.2

    private let apiKey: String
    private let keyterms: [String]
    /// The language the user picked, or nil to let Scribe detect it.
    private let languageCode: String?
    private let onTranscriptUpdate: (String) -> Void
    private let onFinalTranscriptReady: (String) -> Void
    private let onError: (Error) -> Void

    private let stateQueue = DispatchQueue(label: "com.elfhub.elevenlabs-scribe.state")
    private let sendQueue = DispatchQueue(label: "com.elfhub.elevenlabs-scribe.send")
    private let audioPCM16Converter = BuddyPCM16AudioConverter(targetSampleRate: Double(ElevenLabsScribeProtocol.sampleRate))
    private let urlSession: URLSession

    private var webSocketTask: URLSessionWebSocketTask?
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var hasResolvedReadyContinuation = false
    private var hasDeliveredFinalTranscript = false
    private var isAwaitingExplicitFinalTranscript = false
    private var committedTranscriptSegments: [String] = []
    private var partialTranscriptText = ""
    private var explicitFinalTranscriptDeadlineWorkItem: DispatchWorkItem?

    init(
        apiKey: String,
        urlSession: URLSession,
        keyterms: [String],
        languageCode: String?,
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) {
        self.apiKey = apiKey
        self.urlSession = urlSession
        self.keyterms = keyterms
        self.languageCode = languageCode
        self.onTranscriptUpdate = onTranscriptUpdate
        self.onFinalTranscriptReady = onFinalTranscriptReady
        self.onError = onError
    }

    func open() async throws {
        var websocketRequest = URLRequest(url: try ElevenLabsScribeProtocol.websocketURL(keyterms: keyterms, languageCode: languageCode))
        websocketRequest.setValue(apiKey, forHTTPHeaderField: "xi-api-key")

        let webSocketTask = urlSession.webSocketTask(with: websocketRequest)
        self.webSocketTask = webSocketTask
        webSocketTask.resume()

        receiveNextMessage()

        try await withCheckedThrowingContinuation { continuation in
            stateQueue.async {
                self.readyContinuation = continuation
            }
        }
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        guard let audioPCM16Data = audioPCM16Converter.convertToPCM16Data(from: audioBuffer),
              !audioPCM16Data.isEmpty else {
            return
        }
        sendText(ElevenLabsScribeProtocol.audioChunkMessage(pcm16AudioData: audioPCM16Data, commit: false))
    }

    func requestFinalTranscript() {
        stateQueue.async {
            guard !self.hasDeliveredFinalTranscript else { return }
            self.isAwaitingExplicitFinalTranscript = true
            self.scheduleExplicitFinalTranscriptDeadline()
        }
        // An empty chunk that commits: Scribe finalizes what it has heard.
        sendText(ElevenLabsScribeProtocol.audioChunkMessage(pcm16AudioData: Data(), commit: true))
    }

    func cancel() {
        stateQueue.async {
            self.explicitFinalTranscriptDeadlineWorkItem?.cancel()
            self.explicitFinalTranscriptDeadlineWorkItem = nil
        }
        webSocketTask?.cancel(with: .goingAway, reason: nil)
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
                }
                self.partialTranscriptText = ""
                let fullTranscriptText = self.composeFullTranscript()
                if !fullTranscriptText.isEmpty {
                    self.onTranscriptUpdate(fullTranscriptText)
                }
                if self.isAwaitingExplicitFinalTranscript {
                    self.deliverFinalTranscriptIfNeeded(fullTranscriptText)
                }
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
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.explicitFinalTranscriptGracePeriodSeconds,
            execute: deadlineWorkItem
        )
    }

    private func deliverFinalTranscriptIfNeeded(_ transcriptText: String) {
        guard !hasDeliveredFinalTranscript else { return }
        hasDeliveredFinalTranscript = true
        explicitFinalTranscriptDeadlineWorkItem?.cancel()
        explicitFinalTranscriptDeadlineWorkItem = nil
        onFinalTranscriptReady(transcriptText)
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
    }

    private func sendText(_ text: String) {
        sendQueue.async { [weak self] in
            guard let self, let webSocketTask = self.webSocketTask else { return }
            webSocketTask.send(.string(text)) { [weak self] error in
                if let error {
                    self?.failSession(with: error)
                }
            }
        }
    }

    private func failSession(with error: Error) {
        resolveReadyContinuationIfNeeded(with: .failure(error))
        stateQueue.async {
            // Closing the socket after the transcript was delivered isn't a failure.
            guard !self.hasDeliveredFinalTranscript else { return }
            let latestTranscriptText = self.composeFullTranscript()
            if self.isAwaitingExplicitFinalTranscript && !latestTranscriptText.isEmpty {
                print("[ElevenLabs Scribe] ⚠️ Error during an active session, using the partial transcript: \(error.localizedDescription)")
                self.deliverFinalTranscriptIfNeeded(latestTranscriptText)
                return
            }
            print("[ElevenLabs Scribe] ❌ Session failed: \(error.localizedDescription)")
            self.onError(error)
        }
    }

    private func resolveReadyContinuationIfNeeded(with result: Result<Void, Error>) {
        stateQueue.async {
            guard !self.hasResolvedReadyContinuation else { return }
            self.hasResolvedReadyContinuation = true
            switch result {
            case .success:
                self.readyContinuation?.resume()
            case .failure(let error):
                self.readyContinuation?.resume(throwing: error)
            }
            self.readyContinuation = nil
        }
    }
}
