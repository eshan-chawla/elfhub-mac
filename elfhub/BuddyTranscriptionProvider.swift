//
//  BuddyTranscriptionProvider.swift
//  elfhub
//
//  Shared protocol surface for voice transcription backends, and the runtime
//  choice between them:
//   - On-device (Apple): SpeechAnalyzer on macOS 26+, SFSpeechRecognizer
//     before that. Private, offline, no key. The default.
//   - AssemblyAI or ElevenLabs Scribe with the user's own key (streaming).
//   - Any OpenAI-compatible transcription endpoint (OpenAI, Groq, or a local
//     faster-whisper server) with an optional key.
//

import AVFoundation
import Foundation

protocol BuddyStreamingTranscriptionSession: AnyObject {
    var finalTranscriptFallbackDelaySeconds: TimeInterval { get }
    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer)
    func requestFinalTranscript()
    func cancel()
    /// Text that comes just before what's about to be said (the text before
    /// the caret when dictating), for services that take it as context.
    /// Given before the first audio; most services don't use it.
    func provideTextBeforeSpeech(_ textBeforeSpeech: String)
}

extension BuddyStreamingTranscriptionSession {
    func provideTextBeforeSpeech(_ textBeforeSpeech: String) {}
}

/// The socket a live session talks to its speech service through: a
/// `URLSessionWebSocketTask`, or a test's stand-in that answers by hand.
protocol TranscriptionWebSocket: AnyObject {
    func resume()
    func send(_ message: URLSessionWebSocketTask.Message, completionHandler: @escaping @Sendable (Error?) -> Void)
    func receive(completionHandler: @escaping @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void)
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
}

extension URLSessionWebSocketTask: TranscriptionWebSocket {}

/// Runs `deadlineWorkItem` once `delaySeconds` have passed: how a live
/// session stops waiting for its service to be ready, and for the last
/// words after key-up. Tests pass their own, to make a deadline pass when
/// they choose.
typealias TranscriptionDeadlineScheduler = (_ delaySeconds: TimeInterval, _ deadlineWorkItem: DispatchWorkItem) -> Void

nonisolated enum TranscriptionDeadline {
    /// A live session whose service hasn't said it's ready by then gives
    /// up: it fails and closes its socket, so a slow or stuck service
    /// can't stall the take.
    static let streamOpenTimeoutSeconds: TimeInterval = 8

    static let onTheMainQueue: TranscriptionDeadlineScheduler = { delaySeconds, deadlineWorkItem in
        DispatchQueue.main.asyncAfter(deadline: .now() + delaySeconds, execute: deadlineWorkItem)
    }
}

/// A live session's service didn't say it was ready within
/// `TranscriptionDeadline.streamOpenTimeoutSeconds`.
struct TranscriptionStreamOpenTimeoutError: LocalizedError {
    let serviceName: String

    var errorDescription: String? {
        String(
            localized: "\(serviceName) didn't connect in time. Check your connection and try again.",
            comment: "Error when the speech-to-text service doesn't connect in time."
        )
    }
}

/// What a take asks of its speech-to-text session, decided before it
/// connects (some services take it in the connection's address).
struct TranscriptionSessionOptions: Equatable {
    /// Type as I speak: commit words at pauses while the user is still
    /// talking, and hand them over through `onCommittedTextUpdate`.
    var commitsTextWhileSpeaking = false
    /// A Dictate take (typed into the user's field), not an Elf turn.
    var isFocusedFieldDictation = false
}

protocol BuddyTranscriptionProvider {
    var displayName: String { get }
    var requiresSpeechRecognitionPermission: Bool { get }
    var isConfigured: Bool { get }
    var unavailableExplanation: String? { get }
    /// Whether the service hands over words it won't change any more while
    /// the user is still talking (needed for Type as I speak). Services that
    /// only answer at the end say no, and their takes type when let go.
    var canCommitTextWhileSpeaking: Bool { get }

    func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession

    /// The same, with the take's options. `onCommittedTextUpdate` gets the
    /// whole committed text so far, each time more of it is committed.
    func startStreamingSession(
        keyterms: [String],
        options: TranscriptionSessionOptions,
        onTranscriptUpdate: @escaping (String) -> Void,
        onCommittedTextUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession
}

extension BuddyTranscriptionProvider {
    var canCommitTextWhileSpeaking: Bool { false }

    /// Services that commit only at the end ignore the options and never
    /// report committed text.
    func startStreamingSession(
        keyterms: [String],
        options: TranscriptionSessionOptions,
        onTranscriptUpdate: @escaping (String) -> Void,
        onCommittedTextUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        try await startStreamingSession(
            keyterms: keyterms,
            onTranscriptUpdate: onTranscriptUpdate,
            onFinalTranscriptReady: onFinalTranscriptReady,
            onError: onError
        )
    }
}

// MARK: - Runtime choice

enum TranscriptionProviderChoice: String, CaseIterable, Identifiable {
    case appleOnDevice
    /// Raw value kept from earlier builds so a saved choice still loads.
    case assemblyAI = "assemblyAIOwnKey"
    case openAICompatibleWhisper
    /// A speech model downloaded from Hugging Face, run on this Mac with MLX.
    case onDeviceModel
    /// ElevenLabs Scribe (realtime), with the same key as the ElevenLabs voice.
    case elevenLabsScribe
    /// OpenAI's gpt-live-transcribe over the Realtime API, with the OpenAI key.
    case openAILive

    var id: String { rawValue }

    var displayLabel: String {
        switch self {
        case .appleOnDevice: return String(localized: "On-device (Apple)", comment: "Speech-to-text choice: Apple's on-device recognition.")
        case .assemblyAI: return "AssemblyAI"
        case .openAICompatibleWhisper:
            return String(
                localized: "Whisper / OpenAI-compatible",
                comment: "Speech-to-text choice: a Whisper or OpenAI-compatible service."
            )
        case .onDeviceModel:
            return String(
                localized: "On-device model",
                comment: "Speech-to-text choice: a downloaded speech model on this Mac."
            )
        case .elevenLabsScribe: return "ElevenLabs Scribe"
        case .openAILive: return String(localized: "OpenAI live", comment: "Speech-to-text choice: OpenAI's live recognition.")
        }
    }

    /// One line explaining the trade-off, shown under the picker.
    var explanation: String {
        switch self {
        case .appleOnDevice:
            return String(
                localized: "Private and free: your voice never leaves this Mac.",
                comment: "Speech-to-text picker: explanation of Apple's on-device recognition."
            )
        case .assemblyAI:
            return String(
                localized: "Fast streaming recognition with your AssemblyAI key.",
                comment: "Speech-to-text picker: explanation of AssemblyAI."
            )
        case .openAICompatibleWhisper:
            return String(
                localized: "OpenAI, Groq, or a Whisper server running on this Mac.",
                comment: "Speech-to-text picker: explanation of Whisper / OpenAI-compatible."
            )
        case .onDeviceModel:
            return String(
                localized: "A speech model you download (Whisper, Parakeet and others) runs on this Mac. Private, and works offline.",
                comment: "Speech-to-text picker: explanation of an on-device speech model."
            )
        case .elevenLabsScribe:
            return String(
                localized: "Fast streaming recognition with your ElevenLabs key, the same one the ElevenLabs voice uses.",
                comment: "Speech-to-text picker: explanation of ElevenLabs Scribe."
            )
        case .openAILive:
            return String(
                localized: "OpenAI's live recognition (gpt-live-transcribe) with your OpenAI key: words appear while you speak.",
                comment: "Speech-to-text picker: explanation of OpenAI live."
            )
        }
    }

    static let defaultChoice: TranscriptionProviderChoice = .appleOnDevice
}

/// Ready-made endpoints for the OpenAI-compatible transcription choice.
enum WhisperTranscriptionEndpointPreset: String, CaseIterable, Identifiable {
    case openAI
    case groq
    case localFasterWhisper

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAI: return "OpenAI"
        case .groq: return "Groq"
        case .localFasterWhisper:
            return String(localized: "Local Whisper server", comment: "Whisper endpoint preset: a Whisper server on this Mac.")
        }
    }

    var baseURL: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
        case .groq: return "https://api.groq.com/openai/v1"
        case .localFasterWhisper: return "http://localhost:8000/v1"
        }
    }

    var modelName: String {
        switch self {
        // OpenAI shuts down gpt-4o-transcribe, gpt-4o-mini-transcribe and
        // whisper-1 on 26 Feb 2027; gpt-transcribe replaces them for files.
        case .openAI: return "gpt-transcribe"
        case .groq: return "whisper-large-v3-turbo"
        case .localFasterWhisper: return "Systran/faster-whisper-small"
        }
    }

    /// Where to get a key; nil for the local server.
    var apiKeyPageURL: URL? {
        switch self {
        case .openAI: return URL(string: "https://platform.openai.com/api-keys")
        case .groq: return URL(string: "https://console.groq.com/keys")
        case .localFasterWhisper: return nil
        }
    }
}

/// Settings for the OpenAI-compatible transcription endpoint.
enum WhisperTranscriptionSettings {
    private static let baseURLKey = "whisperTranscriptionBaseURL"
    private static let modelKey = "whisperTranscriptionModel"

    static let defaultBaseURL = WhisperTranscriptionEndpointPreset.openAI.baseURL
    static let defaultModelName = WhisperTranscriptionEndpointPreset.openAI.modelName

    static var baseURL: String {
        get { UserDefaults.standard.string(forKey: baseURLKey) ?? defaultBaseURL }
        set { UserDefaults.standard.set(newValue, forKey: baseURLKey) }
    }

    static var modelName: String {
        get { UserDefaults.standard.string(forKey: modelKey) ?? defaultModelName }
        set { UserDefaults.standard.set(newValue, forKey: modelKey) }
    }

    /// True once an endpoint was saved; until then the OpenAI address is
    /// only the default.
    static var hasSavedEndpoint: Bool {
        UserDefaults.standard.string(forKey: baseURLKey) != nil
    }

    /// Forgets the saved endpoint (back to the OpenAI defaults).
    static func resetEndpoint() {
        UserDefaults.standard.removeObject(forKey: baseURLKey)
        UserDefaults.standard.removeObject(forKey: modelKey)
    }

    // MARK: Retired OpenAI models

    /// OpenAI's transcription models that shut down on 26 Feb 2027
    /// (gpt-4o-mini-transcribe-2025-03-20 already on 20 Jan 2027), matched
    /// by prefix so dated snapshots ("…-2025-12-15") count too.
    static let retiredOpenAIModelNamePrefixes = [
        "whisper-1",
        "gpt-4o-transcribe",
        "gpt-4o-mini-transcribe",
    ]

    static let retiredOpenAIModelReplacement = "gpt-transcribe"

    private static let migratedRetiredModelNameKey = "whisperTranscriptionMigratedRetiredModelName"

    /// The model to move a saved choice to, or nil to keep it: only OpenAI's
    /// own retired models on OpenAI's own address (Groq and local servers
    /// keep their names, whatever they are). Pure, so it can be tested.
    static func replacementForRetiredOpenAIModel(baseURL: String, modelName: String) -> String? {
        guard let baseURLHost = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased(),
              baseURLHost == "api.openai.com" else { return nil }
        let normalizedModelName = modelName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // gpt-4o-transcribe-diarize shares the retired prefix but is a different, still-supported model,
        // so a "diarize" name component (also in its dated snapshots) is never migrated.
        let nameComponents = normalizedModelName.split(separator: "-")
        if nameComponents.contains("diarize") {
            return nil
        }
        let isRetired = retiredOpenAIModelNamePrefixes.contains { retiredPrefix in
            normalizedModelName == retiredPrefix || normalizedModelName.hasPrefix(retiredPrefix + "-")
        }
        return isRetired ? retiredOpenAIModelReplacement : nil
    }

    /// Moves a saved retired OpenAI model to gpt-transcribe, once, and
    /// remembers the old name so Settings can say why it changed. Run at
    /// launch, before the speech-to-text provider is made.
    static func migrateRetiredOpenAIModelIfNeeded() {
        guard let savedModelName = UserDefaults.standard.string(forKey: modelKey),
              let replacementModelName = replacementForRetiredOpenAIModel(baseURL: baseURL, modelName: savedModelName) else {
            return
        }
        UserDefaults.standard.set(replacementModelName, forKey: modelKey)
        UserDefaults.standard.set(savedModelName, forKey: migratedRetiredModelNameKey)
    }

    /// The retired model a saved choice was moved away from, until the user
    /// dismisses the note in Settings › Models.
    static var migratedRetiredModelName: String? {
        UserDefaults.standard.string(forKey: migratedRetiredModelNameKey)
    }

    static func dismissRetiredModelMigrationNote() {
        UserDefaults.standard.removeObject(forKey: migratedRetiredModelNameKey)
    }
}

enum BuddyTranscriptionProviderFactory {

    static func makeProvider(for transcriptionProviderChoice: TranscriptionProviderChoice) -> any BuddyTranscriptionProvider {
        let provider = resolveProvider(for: transcriptionProviderChoice)
        print("🎙️ Transcription: using \(provider.displayName)")
        return provider
    }

    private static func resolveProvider(for transcriptionProviderChoice: TranscriptionProviderChoice) -> any BuddyTranscriptionProvider {
        switch transcriptionProviderChoice {
        case .appleOnDevice:
            return makeAppleOnDeviceProviderCountedOnThisMac()

        case .assemblyAI:
            return AssemblyAIStreamingTranscriptionProvider(apiKey: ServiceAccountStore.shared.key(for: .assemblyAITranscription))

        case .openAICompatibleWhisper:
            return OpenAIAudioTranscriptionProvider(
                baseURL: WhisperTranscriptionSettings.baseURL,
                apiKey: ServiceAccountStore.shared.key(for: .whisperTranscription),
                modelName: WhisperTranscriptionSettings.modelName
            )
        case .elevenLabsScribe:
            return ElevenLabsScribeTranscriptionProvider(apiKey: ServiceAccountStore.shared.key(for: .elevenLabsTranscription))
        case .openAILive:
            return OpenAILiveTranscriptionProvider(apiKey: ServiceAccountStore.shared.key(for: .openAILiveTranscription))
        case .onDeviceModel:
            // Until a speech model is downloaded and chosen, Apple's
            // on-device recognition listens (choosing one reloads this).
            guard OnDeviceVoiceModelLayers.shared.isReady(kind: .speechToText) else {
                return makeAppleOnDeviceProviderCountedOnThisMac()
            }
            return OnThisMacTranscriptionUsageCountingProvider(
                wrapping: OnDeviceModelTranscriptionProvider(),
                modelIdentifier: OnDeviceVoiceModelLayers.shared.store.activeSpeechToTextModelIdentifier ?? "on-device-model"
            )
        }
    }

    /// Apple's recognition with its seconds counted, as free on this Mac.
    private static func makeAppleOnDeviceProviderCountedOnThisMac() -> any BuddyTranscriptionProvider {
        OnThisMacTranscriptionUsageCountingProvider(
            wrapping: makeAppleOnDeviceProvider(),
            modelIdentifier: SpeechServiceUsageTarget.appleOnDeviceModelIdentifier
        )
    }

    /// SpeechAnalyzer where available (better accuracy, fully on-device),
    /// otherwise the older SFSpeechRecognizer.
    static func makeAppleOnDeviceProvider() -> any BuddyTranscriptionProvider {
        if #available(macOS 26, *) {
            return SpeechAnalyzerTranscriptionProvider()
        }
        return AppleSpeechTranscriptionProvider()
    }
}

// MARK: - The language the user speaks

/// One language push-to-talk can listen for, by its ISO 639-1 code (the
/// form ElevenLabs Scribe and Whisper endpoints both take).
struct SpeechRecognitionLanguage: Identifiable, Equatable {
    let languageCode: String

    var id: String { languageCode }

    /// The language's name in the user's own language ("German", "Allemand").
    var displayName: String {
        Locale.current.localizedString(forLanguageCode: languageCode)?.localizedCapitalized ?? languageCode
    }
}

/// Which language push-to-talk listens for. Automatic (nil) lets services
/// that can detect the language do so, and Apple's recognition use the Mac's
/// language. Choosing one fixes it for ElevenLabs Scribe, Whisper endpoints
/// and Apple's recognition, for when detection picks the wrong language.
/// Read when each recording starts, so a change applies to the next one.
enum SpeechRecognitionLanguageSettings {
    private static let languageCodeKey = "speechRecognitionLanguageCode"

    /// Languages both ElevenLabs Scribe and Whisper recognize.
    static let selectableLanguageCodes: [String] = [
        "ar", "bn", "cs", "da", "de", "el", "en", "es", "fa", "fi", "fr", "gu", "he", "hi",
        "hu", "id", "it", "ja", "ko", "mr", "ms", "nl", "no", "pa", "pl", "pt", "ro", "ru",
        "sv", "sw", "ta", "te", "th", "tr", "uk", "ur", "vi", "zh",
    ]

    /// The selectable languages, by name.
    static var selectableLanguages: [SpeechRecognitionLanguage] {
        selectableLanguageCodes
            .map(SpeechRecognitionLanguage.init(languageCode:))
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// The chosen language's code, or nil for Automatic.
    static var chosenLanguageCode: String? {
        get {
            guard let storedLanguageCode = UserDefaults.standard.string(forKey: languageCodeKey),
                  selectableLanguageCodes.contains(storedLanguageCode) else { return nil }
            return storedLanguageCode
        }
        set {
            if let newValue, selectableLanguageCodes.contains(newValue) {
                UserDefaults.standard.set(newValue, forKey: languageCodeKey)
            } else {
                UserDefaults.standard.removeObject(forKey: languageCodeKey)
            }
        }
    }

    /// Which locale Apple's recognition should use for a chosen language:
    /// among the locales it supports for that language, the one in the
    /// user's region, else the language's main region ("es" → Spain), else
    /// any. Nil when Apple doesn't support the language (then the Mac's
    /// language is used).
    static func appleRecognitionLocale(
        forLanguageCode languageCode: String,
        amongSupportedLocales supportedLocales: [Locale],
        userRegionCode: String?
    ) -> Locale? {
        let localesForLanguage = supportedLocales
            .filter { $0.language.languageCode?.identifier == languageCode }
            .sorted { $0.identifier < $1.identifier }
        guard !localesForLanguage.isEmpty else { return nil }
        if let userRegionCode,
           let localeInUserRegion = localesForLanguage.first(where: { $0.region?.identifier == userRegionCode }) {
            return localeInUserRegion
        }
        let languageMainRegionCode = Locale.Language(
            identifier: Locale.Language(identifier: languageCode).maximalIdentifier
        ).region?.identifier
        if let languageMainRegionCode,
           let localeInMainRegion = localesForLanguage.first(where: { $0.region?.identifier == languageMainRegionCode }) {
            return localeInMainRegion
        }
        return localesForLanguage.first
    }

    /// The line shown under the picker: the full explanation, except where
    /// that is long, then a short one (the full text goes behind the ⓘ).
    static func shortExplanation(
        for transcriptionProviderChoice: TranscriptionProviderChoice,
        chosenLanguageCode: String?
    ) -> String {
        switch transcriptionProviderChoice {
        case .assemblyAI, .onDeviceModel:
            let serviceDisplayLabel = transcriptionProviderChoice.displayLabel
            return String(
                localized: "\(serviceDisplayLabel) picks the language itself.",
                comment: "Settings › Speech language: short line when the service detects the language."
            )
        default:
            return explanation(for: transcriptionProviderChoice, chosenLanguageCode: chosenLanguageCode)
        }
    }

    /// What the setting does with the speech recognition in use, shown under
    /// the picker.
    static func explanation(
        for transcriptionProviderChoice: TranscriptionProviderChoice,
        chosenLanguageCode: String?
    ) -> String {
        let chosenLanguageName = chosenLanguageCode.map { SpeechRecognitionLanguage(languageCode: $0).displayName }
        switch transcriptionProviderChoice {
        case .elevenLabsScribe, .openAICompatibleWhisper, .openAILive:
            let serviceName: String
            switch transcriptionProviderChoice {
            case .elevenLabsScribe: serviceName = "ElevenLabs Scribe"
            case .openAILive: serviceName = String(localized: "OpenAI live", comment: "Speech-to-text choice: OpenAI's live recognition.")
            default: serviceName = "Whisper"
            }
            if let chosenLanguageName {
                return String(
                    localized: "\(serviceName) listens for \(chosenLanguageName) only.",
                    comment: "Settings › Speech language: the service listens only for the chosen language."
                )
            }
            return String(
                localized: "\(serviceName) works out the language each time. Pick yours if it guesses wrong.",
                comment: "Settings › Speech language: the service detects the language (Automatic)."
            )
        case .appleOnDevice:
            // The Mac's language (which Apple falls back to), named in
            // elfhub's own language.
            let macLanguageName = Locale.current.localizedString(
                forLanguageCode: MacLanguage.currentLanguageCode
            )?.localizedCapitalized ?? String(
                localized: "your Mac's language",
                comment: "Settings › Speech language: stands in for the Mac's language name when unknown."
            )
            if let chosenLanguageName {
                return String(
                    localized: "Apple's recognition listens for \(chosenLanguageName) (or \(macLanguageName) if it can't).",
                    comment: "Settings › Speech language: Apple's recognition with a chosen language."
                )
            }
            return String(
                localized: "Apple's recognition listens for your Mac's language, \(macLanguageName).",
                comment: "Settings › Speech language: Apple's recognition on Automatic."
            )
        case .assemblyAI, .onDeviceModel:
            let serviceDisplayLabel = transcriptionProviderChoice.displayLabel
            return String(
                localized: "\(serviceDisplayLabel) picks the language itself; this setting applies to ElevenLabs Scribe, OpenAI, Whisper and Apple's recognition.",
                comment: "Settings › Speech language: info when the service detects the language itself."
            )
        }
    }
}
