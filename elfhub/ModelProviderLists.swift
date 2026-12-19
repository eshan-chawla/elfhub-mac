//
//  ModelProviderLists.swift
//  elfhub
//
//  What each layer on Settings › Models lists and offers to add, pure so it
//  can be tested. Every layer reads the same way: the providers set up on
//  this Mac (one of them in use), and an "Add" grid grouped by where the
//  provider runs. Speech-to-text and voice keep no list of their own — the
//  rows come from what's already saved (keys in the Keychain, endpoints,
//  downloaded models), so nothing new is stored.
//

import Foundation

/// Where an option in an "Add" grid runs, which groups the grid.
enum ModelProviderAddGroup: String, CaseIterable, Identifiable {
    case chatGPTPlan
    case cloud
    case onThisMac

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .chatGPTPlan: return String(localized: "Your ChatGPT plan", comment: "Settings › Models: Add grid group for the ChatGPT plan.")
        case .cloud: return String(localized: "Cloud (your key)", comment: "Settings › Models: Add grid group for cloud services.")
        case .onThisMac: return String(
            localized: "On this Mac (nothing leaves it)",
            comment: "Settings › Models: Add grid group for models on this Mac."
        )
        }
    }
}

// MARK: - Language model

/// One option in the language model's "Add a model" search.
enum LanguageModelAddChoice: Identifiable, Equatable {
    /// Sign in with ChatGPT and use the plan instead of a key.
    case chatGPTPlan
    case preset(LanguageModelProviderPreset)
    /// Any other OpenAI-compatible endpoint.
    case customEndpoint

    var id: String {
        switch self {
        case .chatGPTPlan: return "chatGPTPlan"
        case let .preset(preset): return preset.id
        case .customEndpoint: return "customEndpoint"
        }
    }

    var title: String {
        switch self {
        case .chatGPTPlan: return String(localized: "ChatGPT plan", comment: "Settings › Models: Add a model option for the ChatGPT plan.")
        case let .preset(preset): return preset.displayName
        case .customEndpoint: return String(
            localized: "Custom URL",
            comment: "Settings › Models: Add a model option for any compatible address."
        )
        }
    }

    /// One line under the title in the "Add a model" search results.
    var summary: String {
        switch self {
        case .chatGPTPlan: return String(
            localized: "Sign in · no API key",
            comment: "Settings › Models: line under the ChatGPT plan option."
        )
        case let .preset(preset): return preset.summary
        case .customEndpoint: return String(
            localized: "Any OpenAI-compatible address, with its key",
            comment: "Settings › Models: line under the Custom URL option."
        )
        }
    }

    /// Extra words that find this choice in the search (lowercase).
    var searchAliases: [String] {
        switch self {
        case .chatGPTPlan: return ["chatgpt", "plus", "pro", "subscription"]
        case let .preset(preset): return preset.searchAliases
        case .customEndpoint:
            return ["custom", "url", "endpoint", "other", "vllm", "gateway", "proxy", "openai-compatible", "self-hosted"]
        }
    }

    /// Ollama opens the download helper rather than the plain form.
    var opensOnDeviceModelDownloads: Bool {
        if case let .preset(preset) = self {
            return preset.id == LocalModelServerPreset.ollama.rawValue
        }
        return false
    }
}

enum LanguageModelAddChoices {
    /// The "Custom URL" option, listed first by the search rather than in a group.
    static let customEndpointChoice: LanguageModelAddChoice = .customEndpoint

    /// Every option except Custom URL: the ChatGPT plan, then cloud APIs,
    /// then servers on this Mac.
    static var groups: [(group: ModelProviderAddGroup, choices: [LanguageModelAddChoice])] {
        [
            (.chatGPTPlan, [.chatGPTPlan]),
            (.cloud, LanguageModelProviderCatalog.presets(in: .cloudAPI).map { .preset($0) }),
            (.onThisMac, LanguageModelProviderCatalog.presets(in: .onThisMac).map { .preset($0) }),
        ]
    }

    /// The badge on the row of a model that is cooling down after failing: why, in a few words, then the model
    /// answering in its place when there is one ("usage limit · using Claude").
    static func cooldownBadgeText(for cooldown: LanguageModelCooldown, answeringInsteadName: String?) -> String {
        let reasonText: String
        switch cooldown.reason {
        case .chatGPTPlanUnavailable(.usageLimitReached):
            reasonText = String(localized: "usage limit", comment: "Settings › Models: badge on a model cooling down after failing.")
        case .chatGPTPlanUnavailable(.notEligible):
            reasonText = String(localized: "can't be used here", comment: "Settings › Models: badge on a model cooling down after failing.")
        case .chatGPTPlanUnavailable(.usageTemporarilyUnavailable):
            reasonText = String(localized: "not answering", comment: "Settings › Models: badge on a model cooling down after failing.")
        case .chatGPTPlanUnavailable:
            reasonText = String(
                localized: "sign-in needs attention",
                comment: "Settings › Models: badge on a model cooling down after failing."
            )
        case .rateLimited:
            reasonText = String(localized: "too many requests", comment: "Settings › Models: badge on a model cooling down after failing.")
        case .outage:
            reasonText = String(localized: "not answering", comment: "Settings › Models: badge on a model cooling down after failing.")
        case .keyRejected:
            reasonText = String(localized: "key refused", comment: "Settings › Models: badge on a model cooling down after failing.")
        case .spendLimitReached:
            // Never a cooldown (the live spend-limit check decides); worded so every reason has words.
            reasonText = String(
                localized: "spend limit reached",
                comment: "Settings › Models: badge on a model cooling down after failing."
            )
        case .notReady:
            reasonText = String(localized: "not set up", comment: "Settings › Models: badge on a model cooling down after failing.")
        }
        guard let answeringInsteadName else { return reasonText }
        return String(
            localized: "\(reasonText) · using \(answeringInsteadName)",
            comment: "Settings › Models: cooldown badge. Why the model rests, then which model answers instead."
        )
    }
}

// MARK: - Text-to-speech

/// What the voice layer knows about this Mac when building its rows.
struct TextToSpeechSetupState: Equatable {
    var activeMode: SpeechOutputMode
    /// The ElevenLabs voice was set up here (a saved ElevenLabs key alone,
    /// say for Scribe, doesn't add the row).
    var isElevenLabsSetUp: Bool
    var openAICompatibleBaseURL: String
    /// A key is saved for the endpoint's service (Settings › Providers and keys).
    var hasOpenAICompatibleKey: Bool
    /// True once an endpoint was saved: an OpenAI key saved for a model
    /// doesn't make an OpenAI voice by itself.
    var hasSavedOpenAICompatibleEndpoint: Bool
    var hasDownloadedVoiceModel: Bool
    /// Services with a saved key, so their tiles say "key saved".
    var providersWithSavedKeys: Set<ServiceAccountProvider> = []
}

/// One tile in the voice layer's "Add a voice" grid.
enum TextToSpeechAddChoice: String, CaseIterable, Identifiable {
    case elevenLabs
    case openAI
    case localKokoro
    case onDeviceModel

    var id: String { rawValue }

    var group: ModelProviderAddGroup {
        switch self {
        case .elevenLabs, .openAI: return .cloud
        case .localKokoro, .onDeviceModel: return .onThisMac
        }
    }

    var title: String {
        switch self {
        case .elevenLabs: return "ElevenLabs"
        case .openAI: return "OpenAI"
        case .localKokoro: return String(
            localized: "Kokoro server",
            comment: "Settings › Models: Add a voice tile for a Kokoro server on this Mac."
        )
        case .onDeviceModel: return String(
            localized: "Download a voice",
            comment: "Settings › Models: Add a voice tile for a downloadable voice."
        )
        }
    }

    var outputMode: SpeechOutputMode {
        switch self {
        case .elevenLabs: return .elevenLabs
        case .openAI, .localKokoro: return .openAICompatibleSpeech
        case .onDeviceModel: return .onDeviceModel
        }
    }

    /// The endpoint this tile fills in, for the OpenAI-compatible ones.
    var endpointPreset: SpeechSynthesisEndpointPreset? {
        switch self {
        case .openAI: return .openAI
        case .localKokoro: return .localKokoro
        case .elevenLabs, .onDeviceModel: return nil
        }
    }

    /// The service whose saved key this tile uses.
    var accountProvider: ServiceAccountProvider? {
        switch self {
        case .elevenLabs: return .elevenLabs
        case .openAI: return .openAI
        case .localKokoro, .onDeviceModel: return nil
        }
    }
}

enum TextToSpeechProviderList {

    /// The rows, in order: Apple's voices always, then what's set up (or in
    /// use), and "Don't speak" last.
    static func shownModes(for setupState: TextToSpeechSetupState) -> [SpeechOutputMode] {
        var shownModes: [SpeechOutputMode] = [.system]
        if setupState.isElevenLabsSetUp || setupState.activeMode == .elevenLabs {
            shownModes.append(.elevenLabs)
        }
        if isOpenAICompatibleSpeechSetUp(setupState) || setupState.activeMode == .openAICompatibleSpeech {
            shownModes.append(.openAICompatibleSpeech)
        }
        if setupState.hasDownloadedVoiceModel || setupState.activeMode == .onDeviceModel {
            shownModes.append(.onDeviceModel)
        }
        shownModes.append(.off)
        return shownModes
    }

    static func isOpenAICompatibleSpeechSetUp(_ setupState: TextToSpeechSetupState) -> Bool {
        setupState.hasSavedOpenAICompatibleEndpoint
            && (setupState.hasOpenAICompatibleKey || ModelEndpointAddress.isKeyOptionalForSpeech(setupState.openAICompatibleBaseURL))
    }

    /// A tile's second line: the voice it would replace, else "key saved"
    /// when its service's key is already in Providers and keys.
    static func tileSubtitle(for addChoice: TextToSpeechAddChoice, setupState: TextToSpeechSetupState) -> String? {
        if let replacedEndpointTitle = endpointReplacedByAdding(addChoice, setupState: setupState) {
            return String(
                localized: "replaces \(replacedEndpointTitle)",
                comment: "Settings › Models: Add tile line naming the endpoint it would replace."
            )
        }
        if let accountProvider = addChoice.accountProvider, setupState.providersWithSavedKeys.contains(accountProvider) {
            return String(localized: "key saved", comment: "Settings › Models: Add tile line when its key is already saved.")
        }
        return nil
    }

    /// The OpenAI-compatible row's name, from the endpoint it points at.
    static func openAICompatibleTitle(baseURL: String) -> String {
        if let matchingPreset = SpeechSynthesisEndpointPreset.allCases.first(where: { $0.baseURL == baseURL }) {
            return matchingPreset.displayName
        }
        let endpointHost = URL(string: baseURL)?.host ?? baseURL
        return String(
            localized: "Voice endpoint (\(endpointHost))",
            comment: "Settings › Models: voice row for an endpoint. The argument is its host."
        )
    }

    static func title(for mode: SpeechOutputMode, openAICompatibleBaseURL: String) -> String {
        switch mode {
        case .system: return String(localized: "Apple voices", comment: "Settings › Models: voice row for Apple's voices.")
        case .elevenLabs: return "ElevenLabs"
        case .openAICompatibleSpeech: return openAICompatibleTitle(baseURL: openAICompatibleBaseURL)
        case .onDeviceModel: return String(localized: "Downloaded voice", comment: "Settings › Models: voice row for a downloaded voice.")
        case .off: return String(localized: "Don't speak", comment: "Settings › Models: voice row that turns speaking off.")
        }
    }

    /// Only the services with a key or endpoint to forget can be removed.
    static func canRemove(_ mode: SpeechOutputMode) -> Bool {
        mode == .elevenLabs || mode == .openAICompatibleSpeech
    }

    /// Removing the voice in use switches to Apple's voice.
    static func modeAfterRemoving(_ removedMode: SpeechOutputMode, activeMode: SpeechOutputMode) -> SpeechOutputMode {
        removedMode == activeMode ? .system : activeMode
    }

    /// The saved endpoint a tile would replace — there's one OpenAI-compatible
    /// voice slot — or nil when nothing different is saved there.
    static func endpointReplacedByAdding(_ addChoice: TextToSpeechAddChoice, setupState: TextToSpeechSetupState) -> String? {
        guard let endpointPreset = addChoice.endpointPreset,
              isOpenAICompatibleSpeechSetUp(setupState),
              setupState.openAICompatibleBaseURL != endpointPreset.baseURL else { return nil }
        return openAICompatibleTitle(baseURL: setupState.openAICompatibleBaseURL)
    }
}

// MARK: - Speech-to-text

/// What the speech-to-text layer knows about this Mac when building its rows.
struct SpeechToTextSetupState: Equatable {
    var activeChoice: TranscriptionProviderChoice
    var isAssemblyAISetUp: Bool
    var whisperBaseURL: String
    /// A key is saved for the endpoint's service (Settings › Providers and keys).
    var hasWhisperKey: Bool
    /// True once an endpoint was saved: an OpenAI key saved for a model
    /// doesn't make OpenAI speech recognition by itself.
    var hasSavedWhisperEndpoint: Bool
    var hasDownloadedSpeechModel: Bool
    var isElevenLabsScribeSetUp: Bool = false
    var isOpenAILiveSetUp: Bool = false
    /// Services with a saved key, so their tiles say "key saved".
    var providersWithSavedKeys: Set<ServiceAccountProvider> = []
}

/// One tile in the speech-to-text layer's "Add speech recognition" grid.
enum SpeechToTextAddChoice: String, CaseIterable, Identifiable {
    case assemblyAI
    case elevenLabsScribe
    case openAIWhisper
    case openAILive
    case groqWhisper
    case localWhisperServer
    case onDeviceModel

    var id: String { rawValue }

    var group: ModelProviderAddGroup {
        switch self {
        case .assemblyAI, .elevenLabsScribe, .openAIWhisper, .openAILive, .groqWhisper: return .cloud
        case .localWhisperServer, .onDeviceModel: return .onThisMac
        }
    }

    var title: String {
        switch self {
        case .assemblyAI: return "AssemblyAI"
        case .elevenLabsScribe: return "ElevenLabs Scribe"
        case .openAIWhisper: return "OpenAI"
        case .openAILive: return String(localized: "OpenAI live", comment: "Settings › Models: OpenAI live speech-to-text.")
        case .groqWhisper: return "Groq"
        case .localWhisperServer: return String(
            localized: "Whisper server",
            comment: "Settings › Models: Add speech recognition tile for a Whisper server."
        )
        case .onDeviceModel: return String(
            localized: "Download a speech model",
            comment: "Settings › Models: Add speech recognition tile for a downloadable model."
        )
        }
    }

    var transcriptionChoice: TranscriptionProviderChoice {
        switch self {
        case .assemblyAI: return .assemblyAI
        case .elevenLabsScribe: return .elevenLabsScribe
        case .openAILive: return .openAILive
        case .openAIWhisper, .groqWhisper, .localWhisperServer: return .openAICompatibleWhisper
        case .onDeviceModel: return .onDeviceModel
        }
    }

    var endpointPreset: WhisperTranscriptionEndpointPreset? {
        switch self {
        case .openAIWhisper: return .openAI
        case .groqWhisper: return .groq
        case .localWhisperServer: return .localFasterWhisper
        case .assemblyAI, .elevenLabsScribe, .openAILive, .onDeviceModel: return nil
        }
    }

    /// The service whose saved key this tile uses.
    var accountProvider: ServiceAccountProvider? {
        switch self {
        case .assemblyAI: return .assemblyAI
        case .elevenLabsScribe: return .elevenLabs
        case .openAIWhisper, .openAILive: return .openAI
        case .groqWhisper: return .groq
        case .localWhisperServer, .onDeviceModel: return nil
        }
    }
}

enum SpeechToTextProviderList {

    /// The rows, in order: Apple's recognition always, then what's set up
    /// (or in use).
    static func shownChoices(for setupState: SpeechToTextSetupState) -> [TranscriptionProviderChoice] {
        var shownChoices: [TranscriptionProviderChoice] = [.appleOnDevice]
        if setupState.isAssemblyAISetUp || setupState.activeChoice == .assemblyAI {
            shownChoices.append(.assemblyAI)
        }
        if setupState.isElevenLabsScribeSetUp || setupState.activeChoice == .elevenLabsScribe {
            shownChoices.append(.elevenLabsScribe)
        }
        if isWhisperEndpointSetUp(setupState) || setupState.activeChoice == .openAICompatibleWhisper {
            shownChoices.append(.openAICompatibleWhisper)
        }
        if setupState.isOpenAILiveSetUp || setupState.activeChoice == .openAILive {
            shownChoices.append(.openAILive)
        }
        if setupState.hasDownloadedSpeechModel || setupState.activeChoice == .onDeviceModel {
            shownChoices.append(.onDeviceModel)
        }
        return shownChoices
    }

    static func isWhisperEndpointSetUp(_ setupState: SpeechToTextSetupState) -> Bool {
        setupState.hasSavedWhisperEndpoint
            && (setupState.hasWhisperKey || ModelEndpointAddress.isKeyOptionalForSpeech(setupState.whisperBaseURL))
    }

    /// A tile's second line: the endpoint it would replace, else "key
    /// saved" when its service's key is already in Providers and keys.
    static func tileSubtitle(for addChoice: SpeechToTextAddChoice, setupState: SpeechToTextSetupState) -> String? {
        if let replacedEndpointTitle = endpointReplacedByAdding(addChoice, setupState: setupState) {
            return String(
                localized: "replaces \(replacedEndpointTitle)",
                comment: "Settings › Models: Add tile line naming the endpoint it would replace."
            )
        }
        if let accountProvider = addChoice.accountProvider, setupState.providersWithSavedKeys.contains(accountProvider) {
            return String(localized: "key saved", comment: "Settings › Models: Add tile line when its key is already saved.")
        }
        return nil
    }

    /// The Whisper row's name, from the endpoint it points at.
    static func whisperTitle(baseURL: String) -> String {
        if let matchingPreset = WhisperTranscriptionEndpointPreset.allCases.first(where: { $0.baseURL == baseURL }) {
            return matchingPreset == .localFasterWhisper
                ? String(
                    localized: "Whisper server (this Mac)",
                    comment: "Settings › Models: speech-to-text row for a Whisper server on this Mac."
                )
                : "\(matchingPreset.displayName) Whisper"
        }
        let endpointHost = URL(string: baseURL)?.host ?? baseURL
        return String(
            localized: "Whisper endpoint (\(endpointHost))",
            comment: "Settings › Models: speech-to-text row for an endpoint. The argument is its host."
        )
    }

    static func title(for choice: TranscriptionProviderChoice, whisperBaseURL: String) -> String {
        switch choice {
        case .appleOnDevice: return String(
            localized: "Apple speech recognition",
            comment: "Settings › Models: speech-to-text row for Apple's recognition."
        )
        case .assemblyAI: return "AssemblyAI"
        case .elevenLabsScribe: return "ElevenLabs Scribe"
        case .openAILive: return String(localized: "OpenAI live", comment: "Settings › Models: OpenAI live speech-to-text.")
        case .openAICompatibleWhisper: return whisperTitle(baseURL: whisperBaseURL)
        case .onDeviceModel: return String(
            localized: "Downloaded speech model",
            comment: "Settings › Models: speech-to-text row for a downloaded model."
        )
        }
    }

    static func canRemove(_ choice: TranscriptionProviderChoice) -> Bool {
        choice == .assemblyAI || choice == .elevenLabsScribe || choice == .openAICompatibleWhisper || choice == .openAILive
    }

    /// Removing the recognition in use switches to Apple's.
    static func choiceAfterRemoving(_ removedChoice: TranscriptionProviderChoice, activeChoice: TranscriptionProviderChoice) -> TranscriptionProviderChoice {
        removedChoice == activeChoice ? .appleOnDevice : activeChoice
    }

    /// The saved endpoint a tile would replace — there's one Whisper slot —
    /// or nil when nothing different is saved there.
    static func endpointReplacedByAdding(_ addChoice: SpeechToTextAddChoice, setupState: SpeechToTextSetupState) -> String? {
        guard let endpointPreset = addChoice.endpointPreset,
              isWhisperEndpointSetUp(setupState),
              setupState.whisperBaseURL != endpointPreset.baseURL else { return nil }
        return whisperTitle(baseURL: setupState.whisperBaseURL)
    }
}
