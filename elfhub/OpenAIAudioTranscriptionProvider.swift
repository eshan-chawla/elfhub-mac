//
//  OpenAIAudioTranscriptionProvider.swift
//  elfhub
//
//  Upload-based transcription for any OpenAI-compatible /audio/transcriptions
//  endpoint: OpenAI itself, or a local whisper.cpp / faster-whisper server.
//  The key is optional (local servers usually need none).
//
//  OpenAI's gpt-transcribe takes the vocabulary as `keywords` and the
//  language as `languages`; Whisper-family models (Groq, local servers,
//  OpenAI's older models) take both inside `prompt` and `language`
//  (`OpenAITranscriptionRequestBody`). The audio is only sent when the key
//  is let go, so how long to wait for the answer grows with the recording
//  (`OpenAITranscriptionTiming`): a fixed wait used to cut long uploads off.
//  On OpenAI's own address, its transcribe models stream the answer
//  (`stream=true`, server-sent events), so the words show in the pill as
//  they come instead of all at once (`OpenAITranscriptionStreaming`).
//  Each upload the endpoint accepts (2xx) is counted with the take's
//  seconds, under the address's provider and the model
//  (`SpeechServiceUsageTarget.speechToTextEndpoint`); a silent take isn't
//  sent, so isn't counted.
//

import AVFoundation
import Foundation

struct OpenAIAudioTranscriptionProviderError: LocalizedError {
    let message: String

    var errorDescription: String? {
        message
    }
}

final class OpenAIAudioTranscriptionProvider: BuddyTranscriptionProvider {
    private let transcriptionsEndpointURL: URL?
    private let apiKey: String?
    private let modelName: String
    private let isLocalServer: Bool
    /// Where accepted uploads are counted; nil when the address can't be read.
    private let usageTarget: SpeechServiceUsageTarget?
    private let usageReporter: SpeechServiceUsageReporter
    /// Sends each upload in place of the session's own URL session. Nil in
    /// the app; tests give one that never reaches the network.
    private let replacementRequestSender: ((URLRequest) async throws -> (Data, URLResponse))?

    init(
        baseURL: String,
        apiKey: String?,
        modelName: String,
        usageReporter: @escaping SpeechServiceUsageReporter = SpeechServiceUsageLedger.reportToSharedLedger,
        replacementRequestSender: ((URLRequest) async throws -> (Data, URLResponse))? = nil
    ) {
        self.transcriptionsEndpointURL = LanguageModelWireFormatSupport.url(byAppending: "/audio/transcriptions", to: baseURL)
        self.apiKey = apiKey
        self.modelName = modelName
        self.isLocalServer = ModelEndpointAddress.isKeyOptionalForSpeech(baseURL)
        self.usageTarget = SpeechServiceUsageTarget.speechToTextEndpoint(baseURL: baseURL, modelName: modelName)
        self.usageReporter = usageReporter
        self.replacementRequestSender = replacementRequestSender
    }

    let displayName = "Whisper / OpenAI-compatible"
    let requiresSpeechRecognitionPermission = false

    var isConfigured: Bool {
        transcriptionsEndpointURL != nil && (isLocalServer || apiKey?.isEmpty == false)
    }

    var unavailableExplanation: String? {
        guard !isConfigured else { return nil }
        return String(
            localized: "Add your transcription key (or a local server URL) in Settings to use Whisper transcription.",
            comment: "Speech-to-text error: Whisper transcription isn't set up."
        )
    }

    func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        guard isConfigured, let transcriptionsEndpointURL else {
            throw OpenAIAudioTranscriptionProviderError(
                message: unavailableExplanation ?? String(
                    localized: "Transcription is not configured.",
                    comment: "Speech-to-text error: transcription isn't set up."
                )
            )
        }

        return OpenAIAudioTranscriptionSession(
            transcriptionsEndpointURL: transcriptionsEndpointURL,
            apiKey: apiKey,
            modelName: modelName,
            keyterms: keyterms,
            languageCode: SpeechRecognitionLanguageSettings.chosenLanguageCode,
            usageTarget: usageTarget,
            usageReporter: usageReporter,
            replacementRequestSender: replacementRequestSender,
            onTranscriptUpdate: onTranscriptUpdate,
            onFinalTranscriptReady: onFinalTranscriptReady,
            onError: onError
        )
    }
}

extension OpenAIAudioTranscriptionProvider {
    /// Transcribes a whole recording (16 kHz 16-bit mono) as one upload:
    /// the fallback for a live take whose stream failed.
    func transcribeRecording(pcm16AudioData: Data, keyterms: [String]) async throws -> String {
        guard isConfigured, let transcriptionsEndpointURL else {
            throw OpenAIAudioTranscriptionProviderError(message: unavailableExplanation ?? String(
                localized: "Transcription is not configured.",
                comment: "Speech-to-text error: transcription isn't set up."
            ))
        }
        let pendingResult = RecordingTranscriptionResult()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let session = OpenAIAudioTranscriptionSession(
                    transcriptionsEndpointURL: transcriptionsEndpointURL,
                    apiKey: apiKey,
                    modelName: modelName,
                    keyterms: keyterms,
                    languageCode: SpeechRecognitionLanguageSettings.chosenLanguageCode,
                    usageTarget: usageTarget,
                    usageReporter: usageReporter,
                    replacementRequestSender: replacementRequestSender,
                    onTranscriptUpdate: { _ in },
                    onFinalTranscriptReady: { transcriptText in pendingResult.finish(with: .success(transcriptText)) },
                    onError: { error in pendingResult.finish(with: .failure(error)) }
                )
                pendingResult.begin(session: session, continuation: continuation)
                session.startTranscribing(recordedPCM16AudioData: pcm16AudioData)
            }
        } onCancel: {
            pendingResult.finish(with: .failure(CancellationError()))
        }
    }
}

/// One recording's answer: resumes its waiter once, and keeps the session
/// alive until then.
private final class RecordingTranscriptionResult: @unchecked Sendable {
    private let lock = NSLock()
    private var session: OpenAIAudioTranscriptionSession?
    private var continuation: CheckedContinuation<String, Error>?
    private var earlyResult: Result<String, Error>?

    func begin(session: OpenAIAudioTranscriptionSession, continuation: CheckedContinuation<String, Error>) {
        let resultAlreadyIn: Result<String, Error>? = lock.withLock {
            if let earlyResult { return earlyResult }
            self.session = session
            self.continuation = continuation
            return nil
        }
        if let resultAlreadyIn {
            session.cancel()
            continuation.resume(with: resultAlreadyIn)
        }
    }

    func finish(with result: Result<String, Error>) {
        let (sessionToEnd, continuationToResume): (OpenAIAudioTranscriptionSession?, CheckedContinuation<String, Error>?) = lock.withLock {
            guard continuation != nil || session != nil else {
                if earlyResult == nil { earlyResult = result }
                return (nil, nil)
            }
            let ending = (session, continuation)
            session = nil
            continuation = nil
            return ending
        }
        if case .failure = result {
            sessionToEnd?.cancel()
        }
        continuationToResume?.resume(with: result)
    }
}

/// Which request shape a model takes. Pure, so it can be tested.
enum OpenAITranscriptionModelFamily: Equatable {
    /// OpenAI's gpt-transcribe: `keywords`, `languages`, a short context
    /// prompt.
    case gptTranscribe
    /// Whisper and models that copy its interface (Groq, faster-whisper,
    /// OpenAI's retired models): `language`, and the vocabulary inside
    /// `prompt`.
    case whisperCompatible

    init(modelName: String) {
        let normalizedModelName = modelName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self = normalizedModelName.hasPrefix("gpt-transcribe") ? .gptTranscribe : .whisperCompatible
    }
}

/// Whether the answer is streamed. Pure, so it can be tested.
enum OpenAITranscriptionStreaming {
    /// Only OpenAI's own transcribe models stream; whisper-1 refuses
    /// `stream`, and other servers may not know it.
    static func streamsAnswer(modelName: String, transcriptionsEndpointURL: URL) -> Bool {
        guard transcriptionsEndpointURL.host?.lowercased() == "api.openai.com" else { return false }
        let normalizedModelName = modelName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalizedModelName.hasPrefix("gpt-transcribe")
            || normalizedModelName.hasPrefix("gpt-4o-transcribe")
            || normalizedModelName.hasPrefix("gpt-4o-mini-transcribe")
    }
}

/// The text of a streamed answer, read one server-sent-event line at a
/// time. Pure, so it can be tested.
struct OpenAITranscriptionStreamedText: Equatable {
    private(set) var textSoFar = ""
    /// The whole text, once `transcript.text.done` came.
    private(set) var finalText: String?
    private(set) var errorMessage: String?

    private struct EventFields: Decodable {
        struct ErrorFields: Decodable {
            let message: String?
        }

        let type: String
        let delta: String?
        let text: String?
        let error: ErrorFields?
    }

    mutating func read(line: String) {
        guard line.hasPrefix("data:") else { return }
        let eventText = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        guard eventText != "[DONE]",
              let fields = try? JSONDecoder().decode(EventFields.self, from: Data(eventText.utf8)) else { return }
        switch fields.type {
        case "transcript.text.delta":
            textSoFar += fields.delta ?? ""
        case "transcript.text.done":
            let doneText = (fields.text ?? textSoFar).trimmingCharacters(in: .whitespacesAndNewlines)
            finalText = doneText
            textSoFar = doneText
        case "error":
            errorMessage = fields.error?.message ?? String(
                localized: "OpenAI transcription failed.",
                comment: "Speech-to-text error: OpenAI's stream reported an error without words."
            )
        default:
            break
        }
    }
}

/// The recording as it is uploaded.
nonisolated struct TranscriptionAudioFile: Equatable {
    let fileData: Data
    let filename: String
    let mimeType: String
}

/// The multipart body of one /audio/transcriptions request. Pure, so it can
/// be tested.
enum OpenAITranscriptionRequestBody {
    /// One sentence of context for gpt-transcribe; the vocabulary goes in
    /// `keywords`, not here.
    static let gptTranscribeContextPrompt =
        "Someone talking to their Mac, often naming apps, people and technical terms."

    static func makeMultipartBody(
        boundary: String,
        modelName: String,
        languageCode: String?,
        priorityOrderedKeyterms: [String],
        audioFile: TranscriptionAudioFile,
        streamsAnswer: Bool = false
    ) -> Data {
        var requestBodyData = Data()
        requestBodyData.appendMultipartFormField(named: "model", value: modelName, usingBoundary: boundary)
        requestBodyData.appendMultipartFormField(named: "response_format", value: "json", usingBoundary: boundary)
        if streamsAnswer {
            requestBodyData.appendMultipartFormField(named: "stream", value: "true", usingBoundary: boundary)
        }

        switch OpenAITranscriptionModelFamily(modelName: modelName) {
        case .gptTranscribe:
            // `languages` replaces `language` for gpt-transcribe; the docs
            // say not to send both. Without one the model detects it.
            if let languageCode {
                requestBodyData.appendMultipartFormField(named: "languages[]", value: languageCode, usingBoundary: boundary)
            }
            for keyword in TranscriptionKeytermBudget.selectKeyterms(
                from: priorityOrderedKeyterms,
                within: .openAIKeywords
            ) {
                requestBodyData.appendMultipartFormField(named: "keywords[]", value: keyword, usingBoundary: boundary)
            }
            requestBodyData.appendMultipartFormField(
                named: "prompt",
                value: gptTranscribeContextPrompt,
                usingBoundary: boundary
            )
        case .whisperCompatible:
            // Without a chosen language the endpoint detects it.
            if let languageCode {
                requestBodyData.appendMultipartFormField(named: "language", value: languageCode, usingBoundary: boundary)
            }
            if let vocabularyPrompt = TranscriptionKeytermBudget.whisperPromptText(
                priorityOrderedKeyterms: priorityOrderedKeyterms
            ) {
                requestBodyData.appendMultipartFormField(named: "prompt", value: vocabularyPrompt, usingBoundary: boundary)
            }
        }

        requestBodyData.appendMultipartFileField(
            named: "file",
            filename: audioFile.filename,
            mimeType: audioFile.mimeType,
            fileData: audioFile.fileData,
            usingBoundary: boundary
        )
        requestBodyData.appendString("--\(boundary)--\r\n")
        return requestBodyData
    }
}

/// How long to wait for an uploaded recording's transcript. Pure, so it can
/// be tested.
enum OpenAITranscriptionTiming {
    /// The audio is uploaded only when the key is let go, so a long
    /// recording needs longer: 10 s, plus 1 s per 10 s of audio. (A fixed
    /// 8 s used to cancel uploads that were still running, and the
    /// recording was lost without a word.)
    static func finalTranscriptWaitSeconds(forAudioDurationSeconds audioDurationSeconds: TimeInterval) -> TimeInterval {
        10 + max(0, audioDurationSeconds) / 10
    }

    /// How long the upload request itself may go without an answer: 45 s,
    /// or as long as the wait for a long take, so the request is never
    /// cancelled while the take is still being waited for.
    static func requestTimeoutSeconds(forAudioDurationSeconds audioDurationSeconds: TimeInterval) -> TimeInterval {
        max(45, finalTranscriptWaitSeconds(forAudioDurationSeconds: audioDurationSeconds))
    }
}

final class OpenAIAudioTranscriptionSession: BuddyStreamingTranscriptionSession {
    /// Read when the key is let go, after the last audio arrived.
    var finalTranscriptFallbackDelaySeconds: TimeInterval {
        let bufferedAudioByteCount = stateQueue.sync { bufferedPCM16AudioData.count }
        let bytesPerSecond = Double(Self.targetSampleRate * 2)
        return OpenAITranscriptionTiming.finalTranscriptWaitSeconds(
            forAudioDurationSeconds: Double(bufferedAudioByteCount) / bytesPerSecond
        )
    }

    private struct TranscriptionResponse: Decodable {
        let text: String
    }

    private static let targetSampleRate = 16_000

    private let transcriptionsEndpointURL: URL
    private let apiKey: String?
    private let modelName: String
    private let keyterms: [String]
    /// The language the user picked (ISO 639-1), or nil to let the endpoint detect it.
    private let languageCode: String?
    /// Where an accepted upload is counted; nil counts nothing.
    private let usageTarget: SpeechServiceUsageTarget?
    private let usageReporter: SpeechServiceUsageReporter
    /// Sends the upload in place of this session's URL session. Nil in the
    /// app; tests give one that never reaches the network.
    private let replacementRequestSender: ((URLRequest) async throws -> (Data, URLResponse))?
    private let onTranscriptUpdate: (String) -> Void
    private let onFinalTranscriptReady: (String) -> Void
    private let onError: (Error) -> Void

    private let stateQueue = DispatchQueue(label: "so.elfhub.openai-compatible.transcription")
    private let audioPCM16Converter = BuddyPCM16AudioConverter(
        targetSampleRate: Double(targetSampleRate)
    )
    private let urlSession: URLSession

    /// The take's audio, capped like every take's recording so a stuck or
    /// hands-free key can't grow memory without end.
    private var bufferedRecording: TakeRecording
    private var bufferedPCM16AudioData: Data { bufferedRecording.pcm16AudioData }
    private var hasRequestedFinalTranscript = false
    private var hasDeliveredFinalTranscript = false
    private var isCancelled = false
    private var transcriptionUploadTask: Task<Void, Never>?

    init(
        transcriptionsEndpointURL: URL,
        apiKey: String?,
        modelName: String,
        keyterms: [String],
        languageCode: String?,
        maximumRecordingSeconds: Double = TakeRecording.defaultMaximumSeconds,
        usageTarget: SpeechServiceUsageTarget? = nil,
        usageReporter: @escaping SpeechServiceUsageReporter = SpeechServiceUsageLedger.reportToSharedLedger,
        replacementRequestSender: ((URLRequest) async throws -> (Data, URLResponse))? = nil,
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) {
        self.bufferedRecording = TakeRecording(maximumSeconds: maximumRecordingSeconds)
        self.transcriptionsEndpointURL = transcriptionsEndpointURL
        self.apiKey = apiKey
        self.modelName = modelName
        self.keyterms = keyterms
        self.languageCode = languageCode
        self.usageTarget = usageTarget
        self.usageReporter = usageReporter
        self.replacementRequestSender = replacementRequestSender
        self.onTranscriptUpdate = onTranscriptUpdate
        self.onFinalTranscriptReady = onFinalTranscriptReady
        self.onError = onError

        let urlSessionConfiguration = URLSessionConfiguration.default
        // Each upload sets its own timeout from the take's length
        // (`OpenAITranscriptionTiming.requestTimeoutSeconds`); the session's
        // is only a ceiling, so it never cuts a long take's request short.
        urlSessionConfiguration.timeoutIntervalForRequest = 600
        // Long recordings take a while to upload; the wait for the answer
        // (`finalTranscriptFallbackDelaySeconds`) is what limits it.
        urlSessionConfiguration.timeoutIntervalForResource = 600
        urlSessionConfiguration.waitsForConnectivity = true
        self.urlSession = URLSession(configuration: urlSessionConfiguration)
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        guard let audioPCM16Data = audioPCM16Converter.convertToPCM16Data(from: audioBuffer),
              !audioPCM16Data.isEmpty else {
            return
        }

        stateQueue.async {
            guard !self.hasRequestedFinalTranscript, !self.isCancelled else { return }
            self.bufferedRecording.append(audioPCM16Data)
        }
    }

    func requestFinalTranscript() {
        let resamplerTailAudioData = audioPCM16Converter.flushRemainingAudio() ?? Data()
        stateQueue.async {
            guard !self.hasRequestedFinalTranscript, !self.isCancelled else { return }
            self.hasRequestedFinalTranscript = true
            self.bufferedRecording.append(resamplerTailAudioData)
            guard !self.bufferedRecording.isTooLongToKeep else {
                self.hasDeliveredFinalTranscript = true
                self.onError(TakeTooLongToKeepError())
                return
            }

            let bufferedPCM16AudioData = self.bufferedPCM16AudioData
            self.transcriptionUploadTask = Task { [weak self] in
                await self?.transcribeBufferedAudio(bufferedPCM16AudioData)
            }
        }
    }

    /// Transcribes a recording made elsewhere, as if it had just ended here.
    func startTranscribing(recordedPCM16AudioData: Data) {
        stateQueue.async {
            guard !self.hasRequestedFinalTranscript, !self.isCancelled else { return }
            self.hasRequestedFinalTranscript = true
            self.transcriptionUploadTask = Task { [weak self] in
                await self?.transcribeBufferedAudio(recordedPCM16AudioData)
            }
        }
    }

    func cancel() {
        stateQueue.async {
            self.isCancelled = true
            self.bufferedRecording = TakeRecording(maximumSeconds: self.bufferedRecording.maximumSeconds)
        }

        transcriptionUploadTask?.cancel()
        urlSession.invalidateAndCancel()
    }

    private func transcribeBufferedAudio(_ bufferedPCM16AudioData: Data) async {
        guard !Task.isCancelled else { return }

        let trimmedAudioDataIsEmpty = stateQueue.sync {
            isCancelled || bufferedPCM16AudioData.isEmpty
        }

        if trimmedAudioDataIsEmpty {
            deliverFinalTranscript("")
            return
        }

        // A silent take is never sent: the model could only make words up.
        let sampleRate = Self.targetSampleRate
        let transcriptionsEndpointURL = self.transcriptionsEndpointURL
        let isSilent = await Task.detached(priority: .userInitiated) {
            AudioSilenceGate.isSilent(pcm16MonoAudio: bufferedPCM16AudioData, sampleRate: sampleRate)
        }.value
        if isSilent {
            print("[OpenAI Transcription] Nothing above near-silence was heard; not uploading.")
            deliverFinalTranscript("")
            return
        }

        // M4A for OpenAI, WAV for other servers; encoded off the main thread.
        let uploadAudioFile = await Task.detached(priority: .userInitiated) {
            TranscriptionAudioUpload.audioFile(
                fromPCM16MonoAudio: bufferedPCM16AudioData,
                sampleRate: sampleRate,
                transcriptionsEndpointURL: transcriptionsEndpointURL
            )
        }.value

        do {
            let audioDurationSeconds = Double(bufferedPCM16AudioData.count) / Double(sampleRate * 2)
            let transcriptText = try await requestTranscription(
                for: uploadAudioFile,
                audioDurationSeconds: audioDurationSeconds
            )
            guard !stateQueue.sync(execute: { isCancelled }) else { return }

            if !transcriptText.isEmpty {
                onTranscriptUpdate(transcriptText)
            }

            deliverFinalTranscript(transcriptText)
        } catch {
            guard !stateQueue.sync(execute: { isCancelled }) else { return }
            print("[OpenAI Transcription] ❌ Upload failed (\(uploadAudioFile.filename), \(uploadAudioFile.fileData.count) bytes): \(error.localizedDescription)")
            onError(error)
        }
    }

    private func requestTranscription(
        for uploadAudioFile: TranscriptionAudioFile,
        audioDurationSeconds: TimeInterval
    ) async throws -> String {
        let multipartBoundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: transcriptionsEndpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = OpenAITranscriptionTiming.requestTimeoutSeconds(forAudioDurationSeconds: audioDurationSeconds)
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("multipart/form-data; boundary=\(multipartBoundary)", forHTTPHeaderField: "Content-Type")

        let streamsAnswer = OpenAITranscriptionStreaming.streamsAnswer(
            modelName: modelName,
            transcriptionsEndpointURL: transcriptionsEndpointURL
        )
        request.httpBody = OpenAITranscriptionRequestBody.makeMultipartBody(
            boundary: multipartBoundary,
            modelName: modelName,
            languageCode: languageCode,
            priorityOrderedKeyterms: keyterms,
            audioFile: uploadAudioFile,
            streamsAnswer: streamsAnswer
        )
        if streamsAnswer {
            return try await requestStreamedTranscription(request, audioDurationSeconds: audioDurationSeconds)
        }

        let responseData: Data
        let response: URLResponse
        if let replacementRequestSender {
            (responseData, response) = try await replacementRequestSender(request)
        } else {
            (responseData, response) = try await urlSession.data(for: request)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw OpenAIAudioTranscriptionProviderError(
                message: String(
                    localized: "OpenAI transcription returned an invalid response.",
                    comment: "Speech-to-text error: OpenAI's answer wasn't an HTTP response."
                )
            )
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let responseText = String(data: responseData, encoding: .utf8) ?? String(
                localized: "Unknown error",
                comment: "Speech-to-text error: OpenAI's error had no readable text."
            )
            throw OpenAIAudioTranscriptionProviderError(
                message: String(
                    localized: "OpenAI transcription failed: \(responseText)",
                    comment: "Speech-to-text error: OpenAI refused; its answer follows."
                )
            )
        }
        countAcceptedUpload(audioDurationSeconds: audioDurationSeconds)

        if let transcriptionResponse = try? JSONDecoder().decode(
            TranscriptionResponse.self,
            from: responseData
        ) {
            return transcriptionResponse.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let responseText = String(data: responseData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !responseText.isEmpty {
            return responseText
        }

        throw OpenAIAudioTranscriptionProviderError(
            message: String(
                localized: "OpenAI transcription returned an empty transcript.",
                comment: "Speech-to-text error: OpenAI returned no words."
            )
        )
    }

    /// Reads the answer as it streams in, showing the words so far.
    private func requestStreamedTranscription(_ request: URLRequest, audioDurationSeconds: TimeInterval) async throws -> String {
        if let replacementRequestSender {
            let (answerData, answerResponse) = try await replacementRequestSender(request)
            guard let httpResponse = answerResponse as? HTTPURLResponse else {
                throw OpenAIAudioTranscriptionProviderError(message: String(
                    localized: "OpenAI transcription returned an invalid response.",
                    comment: "Speech-to-text error: OpenAI's answer wasn't an HTTP response."
                ))
            }
            guard (200...299).contains(httpResponse.statusCode) else {
                let responseText = String(data: answerData, encoding: .utf8) ?? String(
                    localized: "Unknown error",
                    comment: "Speech-to-text error: OpenAI's error had no readable text."
                )
                throw OpenAIAudioTranscriptionProviderError(message: String(
                    localized: "OpenAI transcription failed: \(responseText)",
                    comment: "Speech-to-text error: OpenAI refused; its answer follows."
                ))
            }
            countAcceptedUpload(audioDurationSeconds: audioDurationSeconds)
            let answerLines = String(decoding: answerData, as: UTF8.self).components(separatedBy: .newlines)
            return try await readStreamedAnswer(lines: AsyncStream { continuation in
                answerLines.forEach { continuation.yield($0) }
                continuation.finish()
            })
        }
        let (responseBytes, response) = try await urlSession.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw OpenAIAudioTranscriptionProviderError(message: String(
                localized: "OpenAI transcription returned an invalid response.",
                comment: "Speech-to-text error: OpenAI's answer wasn't an HTTP response."
            ))
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            var errorBodyData = Data()
            for try await errorByte in responseBytes {
                errorBodyData.append(errorByte)
                if errorBodyData.count >= 16_384 { break }
            }
            let responseText = String(data: errorBodyData, encoding: .utf8) ?? String(
                localized: "Unknown error",
                comment: "Speech-to-text error: OpenAI's error had no readable text."
            )
            throw OpenAIAudioTranscriptionProviderError(message: String(
                localized: "OpenAI transcription failed: \(responseText)",
                comment: "Speech-to-text error: OpenAI refused; its answer follows."
            ))
        }
        countAcceptedUpload(audioDurationSeconds: audioDurationSeconds)
        return try await readStreamedAnswer(lines: responseBytes.lines)
    }

    /// Reads a streamed answer's lines (the same for the real stream and a test's stand-in).
    private func readStreamedAnswer<Lines: AsyncSequence>(lines: Lines) async throws -> String where Lines.Element == String {
        var streamedText = OpenAITranscriptionStreamedText()
        for try await line in lines {
            let textBeforeLine = streamedText.textSoFar
            streamedText.read(line: line)
            if let errorMessage = streamedText.errorMessage {
                throw OpenAIAudioTranscriptionProviderError(message: String(
                    localized: "OpenAI transcription failed: \(errorMessage)",
                    comment: "Speech-to-text error: OpenAI's stream failed; its reason follows."
                ))
            }
            if let finalText = streamedText.finalText {
                return finalText
            }
            let textSoFar = streamedText.textSoFar.trimmingCharacters(in: .whitespacesAndNewlines)
            if streamedText.textSoFar != textBeforeLine, !textSoFar.isEmpty,
               !stateQueue.sync(execute: { isCancelled }) {
                onTranscriptUpdate(textSoFar)
            }
        }
        // Ended without its done event: what came is the answer.
        return streamedText.textSoFar.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The endpoint took the upload (2xx), so it bills it: counted at once,
    /// before a cancelled take or an answer that can't be read could skip it.
    private func countAcceptedUpload(audioDurationSeconds: TimeInterval) {
        guard let usageTarget else { return }
        usageReporter(usageTarget.report(audioSeconds: audioDurationSeconds))
    }

    private func deliverFinalTranscript(_ transcriptText: String) {
        guard !hasDeliveredFinalTranscript else { return }
        hasDeliveredFinalTranscript = true
        onFinalTranscriptReady(transcriptText)
    }

    deinit {
        // Only the outside work is stopped, not through `cancel()`: its
        // queued block would hold the session past its deinit, which aborts
        // the app.
        transcriptionUploadTask?.cancel()
        urlSession.invalidateAndCancel()
    }
}

fileprivate extension Data {
    mutating func appendString(_ string: String) {
        append(string.data(using: .utf8)!)
    }

    mutating func appendMultipartFormField(
        named fieldName: String,
        value: String,
        usingBoundary boundary: String
    ) {
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"\(fieldName)\"\r\n\r\n")
        appendString("\(value)\r\n")
    }

    mutating func appendMultipartFileField(
        named fieldName: String,
        filename: String,
        mimeType: String,
        fileData: Data,
        usingBoundary boundary: String
    ) {
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"\(fieldName)\"; filename=\"\(filename)\"\r\n")
        appendString("Content-Type: \(mimeType)\r\n\r\n")
        append(fileData)
        appendString("\r\n")
    }
}
