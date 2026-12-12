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

    init(baseURL: String, apiKey: String?, modelName: String) {
        self.transcriptionsEndpointURL = LanguageModelWireFormatSupport.url(byAppending: "/audio/transcriptions", to: baseURL)
        self.apiKey = apiKey
        self.modelName = modelName
        self.isLocalServer = LocalModelServerPreset.isLocalBaseURL(baseURL)
    }

    let displayName = "Whisper / OpenAI-compatible"
    let requiresSpeechRecognitionPermission = false

    var isConfigured: Bool {
        transcriptionsEndpointURL != nil && (isLocalServer || apiKey?.isEmpty == false)
    }

    var unavailableExplanation: String? {
        guard !isConfigured else { return nil }
        return "Add your transcription key (or a local server URL) in Settings to use Whisper transcription."
    }

    func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        guard isConfigured, let transcriptionsEndpointURL else {
            throw OpenAIAudioTranscriptionProviderError(
                message: unavailableExplanation ?? "Transcription is not configured."
            )
        }

        return OpenAIAudioTranscriptionSession(
            transcriptionsEndpointURL: transcriptionsEndpointURL,
            apiKey: apiKey,
            modelName: modelName,
            keyterms: keyterms,
            languageCode: SpeechRecognitionLanguageSettings.chosenLanguageCode,
            onTranscriptUpdate: onTranscriptUpdate,
            onFinalTranscriptReady: onFinalTranscriptReady,
            onError: onError
        )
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
        audioFile: TranscriptionAudioFile
    ) -> Data {
        var requestBodyData = Data()
        requestBodyData.appendMultipartFormField(named: "model", value: modelName, usingBoundary: boundary)
        requestBodyData.appendMultipartFormField(named: "response_format", value: "json", usingBoundary: boundary)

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

private final class OpenAIAudioTranscriptionSession: BuddyStreamingTranscriptionSession {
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
    private let onTranscriptUpdate: (String) -> Void
    private let onFinalTranscriptReady: (String) -> Void
    private let onError: (Error) -> Void

    private let stateQueue = DispatchQueue(label: "so.elfhub.openai-compatible.transcription")
    private let audioPCM16Converter = BuddyPCM16AudioConverter(
        targetSampleRate: Double(targetSampleRate)
    )
    private let urlSession: URLSession

    private var bufferedPCM16AudioData = Data()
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
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) {
        self.transcriptionsEndpointURL = transcriptionsEndpointURL
        self.apiKey = apiKey
        self.modelName = modelName
        self.keyterms = keyterms
        self.languageCode = languageCode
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
            self.bufferedPCM16AudioData.append(audioPCM16Data)
        }
    }

    func requestFinalTranscript() {
        let resamplerTailAudioData = audioPCM16Converter.flushRemainingAudio() ?? Data()
        stateQueue.async {
            guard !self.hasRequestedFinalTranscript, !self.isCancelled else { return }
            self.hasRequestedFinalTranscript = true
            self.bufferedPCM16AudioData.append(resamplerTailAudioData)

            let bufferedPCM16AudioData = self.bufferedPCM16AudioData
            self.transcriptionUploadTask = Task { [weak self] in
                await self?.transcribeBufferedAudio(bufferedPCM16AudioData)
            }
        }
    }

    func cancel() {
        stateQueue.async {
            self.isCancelled = true
            self.bufferedPCM16AudioData.removeAll(keepingCapacity: false)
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

        request.httpBody = OpenAITranscriptionRequestBody.makeMultipartBody(
            boundary: multipartBoundary,
            modelName: modelName,
            languageCode: languageCode,
            priorityOrderedKeyterms: keyterms,
            audioFile: uploadAudioFile
        )

        let (responseData, response) = try await urlSession.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw OpenAIAudioTranscriptionProviderError(
                message: "OpenAI transcription returned an invalid response."
            )
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let responseText = String(data: responseData, encoding: .utf8) ?? "Unknown error"
            throw OpenAIAudioTranscriptionProviderError(
                message: "OpenAI transcription failed: \(responseText)"
            )
        }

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
            message: "OpenAI transcription returned an empty transcript."
        )
    }

    private func deliverFinalTranscript(_ transcriptText: String) {
        guard !hasDeliveredFinalTranscript else { return }
        hasDeliveredFinalTranscript = true
        onFinalTranscriptReady(transcriptText)
    }

    deinit {
        cancel()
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
