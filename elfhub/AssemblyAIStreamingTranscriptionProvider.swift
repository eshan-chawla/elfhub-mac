//
//  AssemblyAIStreamingTranscriptionProvider.swift
//  elfhub
//
//  Streaming AI transcription provider backed by AssemblyAI's websocket API,
//  authenticated with the user's own API key (from the Keychain).
//  AssemblyAI bills a stream for the time it's connected, so each session's
//  time from "Begin" to its cancel or failure is counted
//  (`SpeechToTextSessionTally`, `.assemblyAIStream`).
//

import AVFoundation
import Foundation

struct AssemblyAIStreamingTranscriptionProviderError: LocalizedError {
    let message: String

    var errorDescription: String? {
        message
    }
}

final class AssemblyAIStreamingTranscriptionProvider: BuddyTranscriptionProvider {

    /// The user's AssemblyAI key (nil when not entered yet).
    private let apiKey: String?
    private let usageReporter: SpeechServiceUsageReporter

    init(apiKey: String?, usageReporter: @escaping SpeechServiceUsageReporter = SpeechServiceUsageLedger.reportToSharedLedger) {
        self.apiKey = apiKey
        self.usageReporter = usageReporter
    }

    let displayName = "AssemblyAI"
    let requiresSpeechRecognitionPermission = false

    var isConfigured: Bool {
        apiKey?.isEmpty == false
    }

    var unavailableExplanation: String? {
        isConfigured ? nil : String(
            localized: "Add your AssemblyAI key in Settings, under Models, to use AssemblyAI transcription.",
            comment: "Shown when AssemblyAI speech-to-text is chosen but has no key."
        )
    }

    /// Single long-lived URLSession shared across all streaming sessions.
    /// Creating and invalidating a URLSession per session corrupts the OS
    /// connection pool and causes "Socket is not connected" errors after
    /// a few rapid reconnections to the same host.
    private let sharedWebSocketURLSession = URLSession(configuration: .default)

    /// Each turn ends at a pause, and its formatted copy follows.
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

    /// Turns end on their own at pauses, so the options change nothing here.
    func startStreamingSession(
        keyterms: [String],
        options: TranscriptionSessionOptions,
        onTranscriptUpdate: @escaping (String) -> Void,
        onCommittedTextUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        guard let apiKey, !apiKey.isEmpty else {
            throw AssemblyAIStreamingTranscriptionProviderError(
                message: unavailableExplanation ?? String(
                    localized: "AssemblyAI is not configured.",
                    comment: "Speech-to-text error when AssemblyAI has no key."
                )
            )
        }

        let urlSession = sharedWebSocketURLSession
        let session = AssemblyAIStreamingTranscriptionSession(
            apiKey: apiKey,
            makeWebSocket: { websocketRequest in urlSession.webSocketTask(with: websocketRequest) },
            keyterms: keyterms,
            usageTally: SpeechToTextSessionTally(target: .assemblyAIStream, billing: .connectionOpenTime, reporter: usageReporter),
            onTranscriptUpdate: onTranscriptUpdate,
            onCommittedTextUpdate: onCommittedTextUpdate,
            onFinalTranscriptReady: onFinalTranscriptReady,
            onError: onError
        )

        try await session.open()
        return session
    }
}

/// AssemblyAI's turns by their order: each ends at a pause, unformatted
/// first, then (with `format_turns`) its formatted copy, which replaces it
/// and is never replaced by a late unformatted one. Pure, so it can be
/// tested.
struct AssemblyAITurnTranscripts: Equatable {
    private struct StoredTurn: Equatable {
        var transcriptText: String
        var isFormatted: Bool
    }

    private var storedTurnsByOrder: [Int: StoredTurn] = [:]

    /// The order a turn without one gets: after the last stored.
    var nextTurnOrder: Int { (storedTurnsByOrder.keys.max() ?? -1) + 1 }

    mutating func store(_ transcriptText: String, forTurnOrder turnOrder: Int, isFormatted: Bool) {
        guard !transcriptText.isEmpty else { return }
        if let existingTurn = storedTurnsByOrder[turnOrder], existingTurn.isFormatted && !isFormatted {
            return
        }
        storedTurnsByOrder[turnOrder] = StoredTurn(transcriptText: transcriptText, isFormatted: isFormatted)
    }

    /// The finished turns and the one still being said.
    func fullTranscript(activeTurnText: String) -> String {
        var transcriptSegments = storedTurnsByOrder
            .sorted(by: { $0.key < $1.key })
            .map(\.value.transcriptText)
            .filter { !$0.isEmpty }
        if !activeTurnText.isEmpty {
            transcriptSegments.append(activeTurnText)
        }
        return transcriptSegments.joined(separator: " ")
    }

    /// The words AssemblyAI won't change any more (Type as I speak): the
    /// formatted turns from the first, up to the first that isn't in yet
    /// (a later turn waits, so the typed order never skips one).
    var committedTextForTyping: String {
        var committedSegments: [String] = []
        var expectedTurnOrder = storedTurnsByOrder.keys.min() ?? 0
        for (turnOrder, storedTurn) in storedTurnsByOrder.sorted(by: { $0.key < $1.key }) {
            guard turnOrder == expectedTurnOrder, storedTurn.isFormatted else { break }
            committedSegments.append(storedTurn.transcriptText)
            expectedTurnOrder += 1
        }
        return committedSegments.joined(separator: " ")
    }
}

final class AssemblyAIStreamingTranscriptionSession: NSObject, BuddyStreamingTranscriptionSession {
    private struct MessageEnvelope: Decodable {
        let type: String
    }

    private struct TurnMessage: Decodable {
        let type: String
        let transcript: String?
        let turn_order: Int?
        let end_of_turn: Bool?
        let turn_is_formatted: Bool?
    }

    private struct ErrorMessage: Decodable {
        let type: String
        let error: String?
        let message: String?
    }

    private static let websocketBaseURLString = "wss://streaming.assemblyai.com/v3/ws"
    /// The streaming model asked for in the socket's address, and the one its usage is counted under.
    static let speechModelIdentifier = "u3-rt-pro"
    private static let targetSampleRate = 16_000.0
    private static let explicitFinalTranscriptGracePeriodSeconds = 1.4

    let finalTranscriptFallbackDelaySeconds: TimeInterval = 2.8

    private let apiKey: String
    private let keyterms: [String]
    private let onTranscriptUpdate: (String) -> Void
    /// Finished, formatted turns, in order (Type as I speak).
    private let onCommittedTextUpdate: (String) -> Void
    private let onFinalTranscriptReady: (String) -> Void
    private let onError: (Error) -> Void

    private let stateQueue = DispatchQueue(label: "com.learningbuddy.assemblyai.state")
    private let sendQueue = DispatchQueue(label: "com.learningbuddy.assemblyai.send")
    private let audioPCM16Converter = BuddyPCM16AudioConverter(targetSampleRate: targetSampleRate)
    private let makeWebSocket: (URLRequest) -> any TranscriptionWebSocket
    private let scheduleStreamOpenDeadline: TranscriptionDeadlineScheduler
    /// The time connected: opened at "Begin", ended by `cancel()` or a failure.
    private let usageTally: SpeechToTextSessionTally?

    private var webSocketTask: (any TranscriptionWebSocket)?
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var hasResolvedReadyContinuation = false
    private var hasDeliveredFinalTranscript = false
    private var hasFailed = false
    private var isAwaitingExplicitFinalTranscript = false
    private var latestTranscriptText = ""
    private var activeTurnOrder: Int?
    private var activeTurnTranscriptText = ""
    private var turnTranscripts = AssemblyAITurnTranscripts()
    private var lastReportedCommittedText = ""
    private var explicitFinalTranscriptDeadlineWorkItem: DispatchWorkItem?

    init(
        apiKey: String,
        makeWebSocket: @escaping (URLRequest) -> any TranscriptionWebSocket,
        keyterms: [String],
        scheduleStreamOpenDeadline: @escaping TranscriptionDeadlineScheduler = TranscriptionDeadline.onTheMainQueue,
        usageTally: SpeechToTextSessionTally? = nil,
        onTranscriptUpdate: @escaping (String) -> Void,
        onCommittedTextUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) {
        self.apiKey = apiKey
        self.makeWebSocket = makeWebSocket
        self.scheduleStreamOpenDeadline = scheduleStreamOpenDeadline
        self.usageTally = usageTally
        self.keyterms = keyterms
        self.onTranscriptUpdate = onTranscriptUpdate
        self.onCommittedTextUpdate = onCommittedTextUpdate
        self.onFinalTranscriptReady = onFinalTranscriptReady
        self.onError = onError
    }

    func open() async throws {
        let websocketURL = try Self.makeWebsocketURL(keyterms: keyterms)

        var websocketRequest = URLRequest(url: websocketURL)
        websocketRequest.setValue(apiKey, forHTTPHeaderField: "Authorization")

        let webSocketTask = makeWebSocket(websocketRequest)
        self.webSocketTask = webSocketTask
        webSocketTask.resume()

        try await withCheckedThrowingContinuation { continuation in
            stateQueue.async {
                self.readyContinuation = continuation
                self.scheduleGivingUpIfNotReadyInTime()
                // Listening only once the wait is set up, so a quick Begin
                // can't come before anyone waits for it.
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
                print("[AssemblyAI] ❌ Not ready after \(Int(TranscriptionDeadline.streamOpenTimeoutSeconds)) s; giving up")
                self.failSessionOnStateQueue(with: TranscriptionStreamOpenTimeoutError(serviceName: "AssemblyAI"))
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
            guard let self, let webSocketTask = self.webSocketTask else { return }
            webSocketTask.send(.data(audioPCM16Data)) { [weak self] error in
                if let error {
                    self?.failSession(with: error)
                }
            }
        }
    }

    func requestFinalTranscript() {
        stateQueue.async {
            guard !self.hasDeliveredFinalTranscript else { return }
            self.isAwaitingExplicitFinalTranscript = true
            self.scheduleExplicitFinalTranscriptDeadline()
        }

        // The resampler's last few milliseconds go before the endpoint (the
        // same send queue keeps them in order).
        if let resamplerTailAudioData = audioPCM16Converter.flushRemainingAudio(), !resamplerTailAudioData.isEmpty {
            sendQueue.async { [weak self] in
                guard let self, let webSocketTask = self.webSocketTask else { return }
                webSocketTask.send(.data(resamplerTailAudioData)) { [weak self] error in
                    if let error {
                        self?.failSession(with: error)
                    }
                }
            }
        }
        sendJSONMessage(["type": "ForceEndpoint"])
    }

    func cancel() {
        // The connection's billed time ends here.
        usageTally?.sessionEnded()
        stateQueue.async {
            self.explicitFinalTranscriptDeadlineWorkItem?.cancel()
            self.explicitFinalTranscriptDeadlineWorkItem = nil
        }

        sendJSONMessage(["type": "Terminate"])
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
        guard let messageData = text.data(using: .utf8) else { return }

        do {
            let envelope = try JSONDecoder().decode(MessageEnvelope.self, from: messageData)

            switch envelope.type.lowercased() {
            case "begin":
                // Billed from the moment the service says it's ready. Marked
                // before `open()` returns, so the take's cancel always comes after.
                usageTally?.connectionOpened()
                resolveReadyContinuationIfNeeded(with: .success(()))
            case "turn":
                let turnMessage = try JSONDecoder().decode(TurnMessage.self, from: messageData)
                handleTurnMessage(turnMessage)
            case "termination":
                resolveReadyContinuationIfNeeded(with: .success(()))
                stateQueue.async {
                    if self.isAwaitingExplicitFinalTranscript && !self.hasDeliveredFinalTranscript {
                        self.deliverFinalTranscriptIfNeeded(self.bestAvailableTranscriptText())
                    }
                }
            case "error":
                let errorMessage = try JSONDecoder().decode(ErrorMessage.self, from: messageData)
                let messageText = errorMessage.error ?? errorMessage.message
                    ?? String(localized: "AssemblyAI returned an error.", comment: "Speech-to-text error when AssemblyAI gave no details.")
                failSession(with: AssemblyAIStreamingTranscriptionProviderError(message: messageText))
            default:
                break
            }
        } catch {
            failSession(with: error)
        }
    }

    private func handleTurnMessage(_ turnMessage: TurnMessage) {
        let transcriptText = turnMessage.transcript?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        stateQueue.async {
            let turnOrder = turnMessage.turn_order
                ?? self.activeTurnOrder
                ?? self.turnTranscripts.nextTurnOrder

            if turnMessage.end_of_turn == true || turnMessage.turn_is_formatted == true {
                self.activeTurnOrder = nil
                self.activeTurnTranscriptText = ""
                self.turnTranscripts.store(
                    transcriptText,
                    forTurnOrder: turnOrder,
                    isFormatted: turnMessage.turn_is_formatted == true
                )
                let committedText = self.turnTranscripts.committedTextForTyping
                if committedText != self.lastReportedCommittedText {
                    self.lastReportedCommittedText = committedText
                    self.onCommittedTextUpdate(committedText)
                }
            } else {
                self.activeTurnOrder = turnOrder
                self.activeTurnTranscriptText = transcriptText
            }

            let fullTranscriptText = self.composeFullTranscript()
            self.latestTranscriptText = fullTranscriptText

            if !fullTranscriptText.isEmpty {
                self.onTranscriptUpdate(fullTranscriptText)
            }

            guard self.isAwaitingExplicitFinalTranscript else { return }

            if turnMessage.end_of_turn == true || turnMessage.turn_is_formatted == true {
                self.explicitFinalTranscriptDeadlineWorkItem?.cancel()
                self.explicitFinalTranscriptDeadlineWorkItem = nil
                self.deliverFinalTranscriptIfNeeded(self.bestAvailableTranscriptText())
            }
        }
    }

    private func composeFullTranscript() -> String {
        turnTranscripts.fullTranscript(
            activeTurnText: activeTurnTranscriptText.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func scheduleExplicitFinalTranscriptDeadline() {
        explicitFinalTranscriptDeadlineWorkItem?.cancel()

        let deadlineWorkItem = DispatchWorkItem { [weak self] in
            self?.stateQueue.async {
                guard let self else { return }
                self.deliverFinalTranscriptIfNeeded(self.bestAvailableTranscriptText())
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
        sendJSONMessage(["type": "Terminate"])
    }

    private func sendJSONMessage(_ payload: [String: Any]) {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload),
              let jsonString = String(data: jsonData, encoding: .utf8) else {
            return
        }

        sendQueue.async { [weak self] in
            guard let self, let webSocketTask = self.webSocketTask else { return }
            webSocketTask.send(.string(jsonString)) { [weak self] error in
                if let error {
                    self?.failSession(with: error)
                }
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
        // Refused, broken, given up on, or closed after the answer: the
        // connection is over, and so is its billed time.
        usageTally?.sessionEnded()
        resolveReadyContinuationOnStateQueue(with: .failure(error))
        // Closing the socket after the transcript was delivered, or after
        // the session failed, isn't another failure.
        guard !hasDeliveredFinalTranscript, !hasFailed else { return }
        let latestTranscriptText = bestAvailableTranscriptText()

        if isAwaitingExplicitFinalTranscript && !latestTranscriptText.isEmpty {
            print("[AssemblyAI] ⚠️ WebSocket error during active session, delivering partial transcript as fallback: \(error.localizedDescription)")
            deliverFinalTranscriptIfNeeded(latestTranscriptText)
            return
        }
        hasFailed = true
        print("[AssemblyAI] ❌ Session failed with error: \(error.localizedDescription)")
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        onError(error)
    }

    private func bestAvailableTranscriptText() -> String {
        let composedTranscriptText = composeFullTranscript()
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if !composedTranscriptText.isEmpty {
            return composedTranscriptText
        }

        return latestTranscriptText.trimmingCharacters(in: .whitespacesAndNewlines)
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

    private static func makeWebsocketURL(keyterms: [String]) throws -> URL {
        guard var websocketURLComponents = URLComponents(string: websocketBaseURLString) else {
            throw AssemblyAIStreamingTranscriptionProviderError(
                message: String(
                    localized: "AssemblyAI websocket URL is invalid.",
                    comment: "Speech-to-text error: AssemblyAI address is broken."
                )
            )
        }

        var queryItems = [
            URLQueryItem(name: "sample_rate", value: "16000"),
            URLQueryItem(name: "encoding", value: "pcm_s16le"),
            URLQueryItem(name: "format_turns", value: "true"),
            URLQueryItem(name: "speech_model", value: speechModelIdentifier)
        ]

        // At most 100, most important first.
        let normalizedKeyterms = TranscriptionKeytermBudget.selectKeyterms(from: keyterms, within: .assemblyAI)

        if !normalizedKeyterms.isEmpty,
           let keytermsData = try? JSONSerialization.data(withJSONObject: normalizedKeyterms),
           let keytermsJSONString = String(data: keytermsData, encoding: .utf8) {
            queryItems.append(URLQueryItem(name: "keyterms_prompt", value: keytermsJSONString))
        }

        websocketURLComponents.queryItems = queryItems

        guard let websocketURL = websocketURLComponents.url else {
            throw AssemblyAIStreamingTranscriptionProviderError(
                message: String(
                    localized: "AssemblyAI websocket URL could not be created.",
                    comment: "Speech-to-text error: AssemblyAI address is broken."
                )
            )
        }

        return websocketURL
    }
}
