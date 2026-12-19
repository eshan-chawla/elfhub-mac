//
//  ElevenLabsTTSClient.swift
//  elfhub
//
//  Network text-to-speech clients, one sentence per request:
//   - ElevenLabs, directly with the user's own key and chosen voice;
//   - any OpenAI-compatible /audio/speech endpoint (OpenAI, or a speech
//     server running on this Mac such as Kokoro-FastAPI).
//  Playback is handled by NetworkAudioSpeechSynthesisProvider.
//

import Foundation

final class ElevenLabsTTSClient {

    // Which voice speaks when none is picked lives in ElevenLabsVoices.swift
    // (ElevenLabsVoicePresets.json).
    static let speechModelIdentifier = "eleven_flash_v2_5"

    private let apiKey: String
    private let voiceIdentifier: String
    private let session: URLSession
    private let usageReporter: SpeechServiceUsageReporter
    /// Tests send through this instead of the network; nil in the app.
    private let replacementRequestSender: ((URLRequest) async throws -> (Data, URLResponse))?

    init(
        apiKey: String,
        voiceIdentifier: String,
        usageReporter: @escaping SpeechServiceUsageReporter = SpeechServiceUsageLedger.reportToSharedLedger,
        replacementRequestSender: ((URLRequest) async throws -> (Data, URLResponse))? = nil
    ) {
        self.apiKey = apiKey
        self.voiceIdentifier = voiceIdentifier
        self.usageReporter = usageReporter
        self.replacementRequestSender = replacementRequestSender

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: configuration)
    }

    /// Returns MP3 audio for `text`. Throws on network or API errors so the
    /// caller can fall back to the on-device voice.
    func synthesizeSpeechAudio(for text: String) async throws -> Data {
        var request = try Self.makeRequest(apiKey: apiKey, voiceIdentifier: voiceIdentifier)
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "text": text,
            "model_id": Self.speechModelIdentifier,
            "voice_settings": [
                "stability": 0.5,
                "similarity_boost": 0.75,
            ],
        ] as [String: Any])

        let usageReporter = self.usageReporter
        return try await NetworkSpeechAudioRequest.perform(
            request,
            using: session,
            serviceName: "ElevenLabs",
            replacementRequestSender: replacementRequestSender,
            onAccepted: { usageReporter(SpeechServiceUsageTarget.elevenLabsVoice.report(characters: text.unicodeScalars.count)) }
        )
    }

    /// Builds the request (pure; unit-tested).
    static func makeRequest(apiKey: String, voiceIdentifier: String) throws -> URLRequest {
        guard let directURL = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voiceIdentifier)?output_format=mp3_44100_128") else {
            throw NSError(domain: "ElevenLabsTTS", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid voice id",
                              comment: "Voice error when the ElevenLabs voice ID can't form an address.")])
        }
        var request = URLRequest(url: directURL)
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
        return request
    }
}

// MARK: - OpenAI-compatible speech

/// Text-to-speech through any OpenAI-compatible `/audio/speech` endpoint.
final class OpenAICompatibleSpeechClient {
    private let baseURL: String
    private let apiKey: String?
    private let modelName: String
    private let voiceName: String
    private let session: URLSession
    private let usageReporter: SpeechServiceUsageReporter
    /// Tests send through this instead of the network; nil in the app.
    private let replacementRequestSender: ((URLRequest) async throws -> (Data, URLResponse))?

    init(
        baseURL: String,
        apiKey: String?,
        modelName: String,
        voiceName: String,
        usageReporter: @escaping SpeechServiceUsageReporter = SpeechServiceUsageLedger.reportToSharedLedger,
        replacementRequestSender: ((URLRequest) async throws -> (Data, URLResponse))? = nil
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.modelName = modelName
        self.voiceName = voiceName
        self.usageReporter = usageReporter
        self.replacementRequestSender = replacementRequestSender

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: configuration)
    }

    func synthesizeSpeechAudio(for text: String) async throws -> Data {
        let request = try Self.makeRequest(
            baseURL: baseURL,
            apiKey: apiKey,
            modelName: modelName,
            voiceName: voiceName,
            text: text
        )
        // nil when the address isn't one: the request can't be built then either, so nothing is counted.
        let usageTarget = SpeechServiceUsageTarget.voiceEndpoint(baseURL: baseURL, modelName: modelName)
        let usageReporter = self.usageReporter
        return try await NetworkSpeechAudioRequest.perform(
            request,
            using: session,
            serviceName: String(localized: "Speech server", comment: "Name of a user's own text-to-speech server in voice errors."),
            replacementRequestSender: replacementRequestSender,
            onAccepted: {
                if let usageTarget { usageReporter(usageTarget.report(characters: text.unicodeScalars.count)) }
            }
        )
    }

    /// Builds the request (pure; unit-tested).
    static func makeRequest(baseURL: String, apiKey: String?, modelName: String, voiceName: String, text: String) throws -> URLRequest {
        guard let speechEndpointURL = LanguageModelWireFormatSupport.url(byAppending: "/audio/speech", to: baseURL) else {
            throw NSError(domain: "OpenAICompatibleSpeech", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid speech base URL",
                              comment: "Voice error when the speech server's base URL is invalid.")])
        }
        var request = URLRequest(url: speechEndpointURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": modelName,
            "voice": voiceName,
            "input": text,
            "response_format": "mp3",
        ])
        return request
    }
}

/// Shared send-and-check for the network voices.
enum NetworkSpeechAudioRequest {
    /// `onAccepted` runs once the service answered 2xx and before cancellation is checked: a sentence the
    /// service made is billed even if playback was stopped meanwhile.
    static func perform(
        _ request: URLRequest,
        using session: URLSession,
        serviceName: String,
        replacementRequestSender: ((URLRequest) async throws -> (Data, URLResponse))? = nil,
        onAccepted: () -> Void
    ) async throws -> Data {
        let (data, response): (Data, URLResponse)
        if let replacementRequestSender {
            (data, response) = try await replacementRequestSender(request)
        } else {
            (data, response) = try await session.data(for: request)
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(domain: "NetworkSpeech", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "\(serviceName): invalid response",
                              comment: "Voice error when the voice service's answer isn't HTTP.")])
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw NSError(domain: "NetworkSpeech", code: httpResponse.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "\(serviceName) error (\(httpResponse.statusCode))",
                                                                       comment: "Voice error with the voice service's HTTP status code.")])
        }
        onAccepted()
        try Task.checkCancellation()
        return data
    }
}

extension SpeechServiceUsageTarget {
    /// ElevenLabs' voice, which is billed per character.
    static let elevenLabsVoice = SpeechServiceUsageTarget(
        layer: .voice,
        providerIdentity: .service(.elevenLabs),
        modelIdentifier: ElevenLabsTTSClient.speechModelIdentifier
    )
}
