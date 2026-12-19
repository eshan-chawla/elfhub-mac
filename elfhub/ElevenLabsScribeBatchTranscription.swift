//
//  ElevenLabsScribeBatchTranscription.swift
//  elfhub
//
//  ElevenLabs Scribe's batch endpoint (`POST /v1/speech-to-text`, model
//  scribe_v3), with the same ElevenLabs key as the realtime Scribe. Used
//  for a take's recording when the stream failed (RecordingFallback-
//  Transcription.swift), and for every Dictate take typed when let go if
//  the user picks "Dictate with Scribe v3" in the Scribe row's editor: one
//  upload at key-up, ElevenLabs' most accurate model, billed once, no live
//  words while speaking.
//
//  The request leaves out audio-event tags ("(laughter)") and timestamps,
//  fixes the language when the user chose one, and sends the vocabulary as
//  keyterms within the batch limits (100 terms, each under 50 characters
//  and five words, no <>{}[]\ or control characters). Silence ("[pause]",
//  or audio too short) is no words, not an error. If ElevenLabs refuses
//  the keyterms, the request goes once more without them. Redirects are
//  refused, so the key and the audio never follow one to another host.
//  Every send ElevenLabs accepts (2xx) is counted with the recording's
//  seconds (`.elevenLabsScribeBatch`): a send refused for its keyterms
//  isn't, the one sent again without them is.
//

import Foundation

/// The batch request and answer, pure so they can be tested.
enum ElevenLabsScribeBatch {
    static let endpointURLString = "https://api.elevenlabs.io/v1/speech-to-text"
    static let modelIdentifier = "scribe_v3"
    static let maximumWordsPerKeyterm = 5
    static let keytermLimits = TranscriptionKeytermBudget.Limits(
        maximumTermCount: 100,
        maximumTotalCharacterCount: nil,
        maximumTermLength: 49,
        charactersToRemove: CharacterSet(charactersIn: "<>{}[]\\").union(.controlCharacters)
    )

    // MARK: The setting

    static let defaultIsUsedForDictation = false
    private static let isUsedForDictationKey = "elevenLabsScribeBatchForDictation"

    /// "Dictate with Scribe v3" (the Scribe row's editor).
    static var isUsedForDictation: Bool {
        get { UserDefaults.standard.object(forKey: isUsedForDictationKey) as? Bool ?? defaultIsUsedForDictation }
        set { UserDefaults.standard.set(newValue, forKey: isUsedForDictationKey) }
    }

    /// Only a Dictate take typed when let go is recorded for the batch: an
    /// Elf turn and a take typed as it's said need the live words.
    static func transcribesRecordingOnly(options: TranscriptionSessionOptions, isUsedForDictation: Bool) -> Bool {
        isUsedForDictation && options.isFocusedFieldDictation && !options.commitsTextWhileSpeaking
    }

    // MARK: The request

    static func selectedKeyterms(from priorityOrderedKeyterms: [String]) -> [String] {
        let shortEnoughKeyterms = priorityOrderedKeyterms.filter { keyterm in
            keyterm.split(whereSeparator: \.isWhitespace).count <= maximumWordsPerKeyterm
        }
        return TranscriptionKeytermBudget.selectKeyterms(from: shortEnoughKeyterms, within: keytermLimits)
    }

    static func makeMultipartBody(
        boundary: String,
        languageCode: String?,
        keyterms: [String],
        audioFile: TranscriptionAudioFile
    ) -> Data {
        var requestBodyData = Data()
        requestBodyData.appendBatchFormField(named: "model_id", value: modelIdentifier, boundary: boundary)
        requestBodyData.appendBatchFormField(named: "tag_audio_events", value: "false", boundary: boundary)
        requestBodyData.appendBatchFormField(named: "timestamps_granularity", value: "none", boundary: boundary)
        if let languageCode, !languageCode.isEmpty {
            requestBodyData.appendBatchFormField(named: "language_code", value: languageCode, boundary: boundary)
        }
        for keyterm in selectedKeyterms(from: keyterms) {
            requestBodyData.appendBatchFormField(named: "keyterms", value: keyterm, boundary: boundary)
        }
        requestBodyData.appendBatchString("--\(boundary)\r\n")
        requestBodyData.appendBatchString("Content-Disposition: form-data; name=\"file\"; filename=\"\(audioFile.filename)\"\r\n")
        requestBodyData.appendBatchString("Content-Type: \(audioFile.mimeType)\r\n\r\n")
        requestBodyData.append(audioFile.fileData)
        requestBodyData.appendBatchString("\r\n--\(boundary)--\r\n")
        return requestBodyData
    }

    // MARK: The answer

    enum Answer: Equatable {
        case transcript(String)
        case retryWithoutKeyterms
        case failure(String)
    }

    /// Scribe's word for a stretch with no speech.
    static let silenceMarker = "[pause]"

    private struct SuccessFields: Decodable {
        let text: String?
    }

    static func answer(statusCode: Int, responseData: Data, sentKeyterms: Bool) -> Answer {
        if (200...299).contains(statusCode) {
            let transcriptText = (try? JSONDecoder().decode(SuccessFields.self, from: responseData))?.text?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .transcript(transcriptText == silenceMarker ? "" : transcriptText)
        }
        let (status, message) = errorDetail(from: responseData)
        let errorText = [status, message].compactMap { $0 }.joined(separator: " ").lowercased()
        if statusCode == 400, errorText.contains("audio_too_short") {
            return .transcript("")
        }
        if sentKeyterms, statusCode == 400 || statusCode == 422, errorText.contains("keyterm") {
            return .retryWithoutKeyterms
        }
        if statusCode == 401 {
            return .failure(String(
                localized: "ElevenLabs didn't accept the key for speech recognition. Check it in Settings › Providers and keys.",
                comment: "Error shown when ElevenLabs refuses the key for speech-to-text."
            ))
        }
        if status == "quota_exceeded" {
            return .failure(String(
                localized: "Your ElevenLabs quota is used up. Add credit on ElevenLabs, or choose another speech-to-text in Settings › Models.",
                comment: "Error shown when the ElevenLabs quota is used up during speech-to-text."
            ))
        }
        let readableMessage = message ?? status ?? String(data: responseData, encoding: .utf8) ?? "HTTP \(statusCode)"
        return .failure(String(
            localized: "ElevenLabs Scribe couldn't transcribe the recording: \(readableMessage)",
            comment: "Error shown when ElevenLabs Scribe fails. The argument is the service's message."
        ))
    }

    /// `detail` is an object with `status` and `message`, or a string.
    private static func errorDetail(from responseData: Data) -> (status: String?, message: String?) {
        guard let responseObject = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any] else {
            return (nil, nil)
        }
        if let detailObject = responseObject["detail"] as? [String: Any] {
            return (detailObject["status"] as? String, detailObject["message"] as? String)
        }
        if let detailText = responseObject["detail"] as? String {
            return (nil, detailText)
        }
        if let detailList = responseObject["detail"] as? [[String: Any]],
           let firstMessage = detailList.first?["msg"] as? String {
            return (nil, firstMessage)
        }
        return (nil, nil)
    }
}

struct ElevenLabsScribeBatchError: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

/// Sends one recording to Scribe's batch endpoint.
final class ElevenLabsScribeBatchTranscriber: NSObject, URLSessionTaskDelegate {
    private let apiKey: String
    /// Where each accepted send is counted, read once here: the sends run off the main actor.
    private let usageTarget: SpeechServiceUsageTarget
    private let usageReporter: SpeechServiceUsageReporter
    /// Sends the request in place of this object's own URL session. Nil in
    /// the app; tests give one that never reaches the network.
    private let replacementRequestSender: ((URLRequest) async throws -> (Data, URLResponse))?

    @MainActor
    init(
        apiKey: String,
        usageReporter: @escaping SpeechServiceUsageReporter = SpeechServiceUsageLedger.reportToSharedLedger,
        replacementRequestSender: ((URLRequest) async throws -> (Data, URLResponse))? = nil
    ) {
        self.apiKey = apiKey
        self.usageTarget = .elevenLabsScribeBatch
        self.usageReporter = usageReporter
        self.replacementRequestSender = replacementRequestSender
    }

    /// The words in 16 kHz 16-bit mono audio; "" for silence.
    func transcribe(pcm16AudioData: Data, keyterms: [String], languageCode: String?) async throws -> String {
        let sampleRate = TakeRecording.sampleRate
        let isSilent = await Task.detached(priority: .userInitiated) {
            AudioSilenceGate.isSilent(pcm16MonoAudio: pcm16AudioData, sampleRate: sampleRate)
        }.value
        guard !isSilent else { return "" }

        let audioFile = await Task.detached(priority: .userInitiated) {
            // M4A (built in memory) keeps the upload small for the wait at
            // key-up; WAV if encoding fails.
            if let m4aAudioData = TranscriptionAudioUpload.makeM4AData(fromPCM16MonoAudio: pcm16AudioData, sampleRate: sampleRate) {
                return TranscriptionAudioFile(fileData: m4aAudioData, filename: "voice-input.m4a", mimeType: "audio/mp4")
            }
            let wavAudioData = TranscriptionAudioUpload.makeWAVData(fromPCM16MonoAudio: pcm16AudioData, sampleRate: sampleRate)
            return TranscriptionAudioFile(fileData: wavAudioData, filename: "voice-input.wav", mimeType: "audio/wav")
        }.value
        let audioDurationSeconds = Double(pcm16AudioData.count) / Double(sampleRate * 2)

        let firstAnswer = try await send(audioFile: audioFile, keyterms: keyterms, languageCode: languageCode, audioDurationSeconds: audioDurationSeconds)
        var answer = firstAnswer
        if firstAnswer == .retryWithoutKeyterms {
            print("[ElevenLabs Scribe batch] ⚠️ The keyterms were refused; sending again without them")
            answer = try await send(audioFile: audioFile, keyterms: [], languageCode: languageCode, audioDurationSeconds: audioDurationSeconds)
        }
        switch answer {
        case let .transcript(transcriptText):
            return transcriptText
        case .retryWithoutKeyterms:
            throw ElevenLabsScribeBatchError(
                message: String(localized: "ElevenLabs Scribe refused the request.", comment: "Error shown when ElevenLabs Scribe speech-to-text fails.")
            )
        case let .failure(message):
            throw ElevenLabsScribeBatchError(message: message)
        }
    }

    private func send(
        audioFile: TranscriptionAudioFile,
        keyterms: [String],
        languageCode: String?,
        audioDurationSeconds: TimeInterval
    ) async throws -> ElevenLabsScribeBatch.Answer {
        guard let endpointURL = URL(string: ElevenLabsScribeBatch.endpointURLString) else {
            throw ElevenLabsScribeBatchError(
                message: String(localized: "The ElevenLabs Scribe address is invalid.", comment: "Error shown when ElevenLabs Scribe speech-to-text fails.")
            )
        }
        let multipartBoundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = OpenAITranscriptionTiming.requestTimeoutSeconds(forAudioDurationSeconds: audioDurationSeconds)
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.setValue("multipart/form-data; boundary=\(multipartBoundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = ElevenLabsScribeBatch.makeMultipartBody(
            boundary: multipartBoundary,
            languageCode: languageCode,
            keyterms: keyterms,
            audioFile: audioFile
        )

        let (responseData, response) = try await sendRequest(request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ElevenLabsScribeBatchError(
                message: String(localized: "ElevenLabs Scribe returned an invalid response. Try again.", comment: "Error shown when ElevenLabs Scribe speech-to-text fails.")
            )
        }
        // A send ElevenLabs accepted is billed, whatever its answer says.
        if (200...299).contains(httpResponse.statusCode) {
            usageReporter(SpeechServiceUsageReport(target: usageTarget, audioSeconds: audioDurationSeconds, characters: 0))
        }
        return ElevenLabsScribeBatch.answer(
            statusCode: httpResponse.statusCode,
            responseData: responseData,
            sentKeyterms: !ElevenLabsScribeBatch.selectedKeyterms(from: keyterms).isEmpty
        )
    }

    private func sendRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        if let replacementRequestSender {
            return try await replacementRequestSender(request)
        }
        // A session of its own, so this object can refuse redirects; it's
        // let go once the answer is in.
        let urlSession = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { urlSession.finishTasksAndInvalidate() }
        return try await urlSession.data(for: request)
    }

    /// Never follows a redirect: the key and the audio stay with ElevenLabs.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

fileprivate extension Data {
    mutating func appendBatchString(_ string: String) {
        append(Data(string.utf8))
    }

    mutating func appendBatchFormField(named fieldName: String, value: String, boundary: String) {
        appendBatchString("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(fieldName)\"\r\n\r\n\(value)\r\n")
    }
}
