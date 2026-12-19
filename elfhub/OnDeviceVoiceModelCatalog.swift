//
//  OnDeviceVoiceModelCatalog.swift
//  elfhub
//
//  Speech-to-text and voice (text-to-speech) models elfhub recommends
//  downloading from Hugging Face and running on this Mac with MLX
//  (mlx-audio-swift). Each pick was checked for its license, that the engine
//  loads it by repo id, and its download size; `bestFitTiers` says which Macs
//  it's the first suggestion for (see OnDeviceComputeProfile).
//
//  People can also download any other Hugging Face repo the engine supports
//  (`normalizedRepositoryIdentifier(from:)` reads what they paste).
//

import Foundation

nonisolated enum OnDeviceVoiceModelKind: String, Codable, CaseIterable, Sendable {
    case speechToText
    case textToSpeech

    var displayName: String {
        switch self {
        case .speechToText: return String(localized: "Speech-to-text", comment: "Kind of on-device model.")
        case .textToSpeech: return String(localized: "Voice", comment: "Kind of on-device model.")
        }
    }
}

/// One voice a text-to-speech model can speak with.
nonisolated struct OnDeviceModelVoice: Identifiable, Equatable, Sendable {
    /// The name the engine takes (`voice:`), e.g. "af_heart".
    let id: String
    let displayName: String
}

nonisolated struct RecommendedOnDeviceVoiceModel: Identifiable, Equatable, Sendable {
    /// Hugging Face repo id, e.g. "mlx-community/Kokoro-82M-bf16".
    let id: String
    let displayName: String
    let kind: OnDeviceVoiceModelKind
    let approximateDownloadSizeInGigabytes: Double
    /// Memory the Mac should have to run it comfortably next to other apps.
    let recommendedMemoryInGigabytes: Int
    /// Macs this model is the first suggestion for.
    let bestFitTiers: Set<OnDeviceComputeProfile.ComputeTier>
    let summary: String
    let languagesSummary: String
    let licenseName: String
    /// Attribution some licenses ask for (CC-BY), shown next to the model.
    let creditLine: String?
    /// Voices for models that don't ship a `voices/` folder; models that do
    /// list theirs from the download (`OnDeviceVoiceModelCatalog.voices(inModelDirectory:)`).
    let builtInVoices: [OnDeviceModelVoice]
    let defaultVoiceIdentifier: String?
}

nonisolated enum OnDeviceVoiceModelCatalog {
    static let recommendedModels: [RecommendedOnDeviceVoiceModel] = [
        // MARK: Voices (text-to-speech)
        RecommendedOnDeviceVoiceModel(
            id: "mlx-community/Kokoro-82M-bf16",
            displayName: "Kokoro 82M",
            kind: .textToSpeech,
            approximateDownloadSizeInGigabytes: 0.4,
            recommendedMemoryInGigabytes: 8,
            bestFitTiers: [.compact, .standard],
            summary: String(
                localized: "Fast and natural, with dozens of voices. Starts talking almost instantly.",
                comment: "On-device model card: what the model is like."
            ),
            languagesSummary: String(
                localized: "English, Spanish, French, Hindi, Italian, Japanese, Portuguese, Mandarin",
                comment: "On-device model card: the languages it handles."
            ),
            licenseName: "Apache-2.0",
            creditLine: nil,
            builtInVoices: [],
            defaultVoiceIdentifier: "af_heart"
        ),
        RecommendedOnDeviceVoiceModel(
            id: "Marvis-AI/marvis-tts-250m-v0.2-MLX-8bit",
            displayName: "Marvis 250M",
            kind: .textToSpeech,
            approximateDownloadSizeInGigabytes: 0.7,
            recommendedMemoryInGigabytes: 16,
            bestFitTiers: [],
            summary: String(
                localized: "Conversational and expressive, made for speaking in real time.",
                comment: "On-device model card: what the model is like."
            ),
            languagesSummary: String(localized: "English", comment: "On-device model card: the languages it handles."),
            licenseName: "Apache-2.0",
            creditLine: nil,
            builtInVoices: [
                OnDeviceModelVoice(id: "conversational_a", displayName: String(localized: "Conversational A", comment: "Name of a Marvis on-device voice.")),
                OnDeviceModelVoice(id: "conversational_b", displayName: String(localized: "Conversational B", comment: "Name of a Marvis on-device voice.")),
            ],
            defaultVoiceIdentifier: "conversational_a"
        ),
        RecommendedOnDeviceVoiceModel(
            id: "mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit",
            displayName: "Qwen3-TTS 0.6B",
            kind: .textToSpeech,
            approximateDownloadSizeInGigabytes: 2.0,
            recommendedMemoryInGigabytes: 16,
            bestFitTiers: [.roomy],
            summary: String(
                localized: "Very natural speech. Takes a little longer to start each sentence.",
                comment: "On-device model card: what the model is like."
            ),
            languagesSummary: String(
                localized: "English, Mandarin, Japanese, Korean, German, French and more",
                comment: "On-device model card: the languages it handles."
            ),
            licenseName: "Apache-2.0",
            creditLine: nil,
            builtInVoices: qwen3TextToSpeechVoices,
            defaultVoiceIdentifier: "ryan"
        ),
        RecommendedOnDeviceVoiceModel(
            id: "mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-8bit",
            displayName: "Qwen3-TTS 1.7B",
            kind: .textToSpeech,
            approximateDownloadSizeInGigabytes: 3.1,
            recommendedMemoryInGigabytes: 32,
            bestFitTiers: [.workstation],
            summary: String(
                localized: "The most natural voice here, for Macs with plenty of memory.",
                comment: "On-device model card: what the model is like."
            ),
            languagesSummary: String(
                localized: "English, Mandarin, Japanese, Korean, German, French and more",
                comment: "On-device model card: the languages it handles."
            ),
            licenseName: "Apache-2.0",
            creditLine: nil,
            builtInVoices: qwen3TextToSpeechVoices,
            defaultVoiceIdentifier: "ryan"
        ),

        // MARK: Speech-to-text
        RecommendedOnDeviceVoiceModel(
            id: "mlx-community/whisper-large-v3-turbo-4bit",
            displayName: "Whisper large-v3 turbo (4-bit)",
            kind: .speechToText,
            approximateDownloadSizeInGigabytes: 0.5,
            recommendedMemoryInGigabytes: 8,
            bestFitTiers: [.compact],
            summary: String(
                localized: "Accurate in many languages at a small size.",
                comment: "On-device model card: what the model is like."
            ),
            languagesSummary: String(localized: "Around 100 languages", comment: "On-device model card: the languages it handles."),
            licenseName: "MIT",
            creditLine: nil,
            builtInVoices: [],
            defaultVoiceIdentifier: nil
        ),
        RecommendedOnDeviceVoiceModel(
            id: "mlx-community/parakeet-tdt-0.6b-v3",
            displayName: "Parakeet TDT 0.6B v3",
            kind: .speechToText,
            approximateDownloadSizeInGigabytes: 2.5,
            recommendedMemoryInGigabytes: 16,
            bestFitTiers: [.standard, .roomy, .workstation],
            summary: String(
                localized: "Very fast and very accurate, with punctuation.",
                comment: "On-device model card: what the model is like."
            ),
            languagesSummary: String(
                localized: "25 European languages, including English",
                comment: "On-device model card: the languages it handles."
            ),
            licenseName: "CC-BY-4.0",
            creditLine: "Parakeet TDT 0.6B v3 by NVIDIA, CC-BY-4.0",
            builtInVoices: [],
            defaultVoiceIdentifier: nil
        ),
        RecommendedOnDeviceVoiceModel(
            id: "mlx-community/Qwen3-ASR-0.6B-8bit",
            displayName: "Qwen3-ASR 0.6B",
            kind: .speechToText,
            approximateDownloadSizeInGigabytes: 1.0,
            recommendedMemoryInGigabytes: 16,
            bestFitTiers: [],
            summary: String(
                localized: "Strong across many languages and accents.",
                comment: "On-device model card: what the model is like."
            ),
            languagesSummary: String(localized: "52 languages and dialects", comment: "On-device model card: the languages it handles."),
            licenseName: "Apache-2.0",
            creditLine: nil,
            builtInVoices: [],
            defaultVoiceIdentifier: nil
        ),
        RecommendedOnDeviceVoiceModel(
            id: "mlx-community/whisper-large-v3-turbo",
            displayName: "Whisper large-v3 turbo",
            kind: .speechToText,
            approximateDownloadSizeInGigabytes: 1.6,
            recommendedMemoryInGigabytes: 32,
            bestFitTiers: [],
            summary: String(
                localized: "Whisper at full precision, the most accurate Whisper here.",
                comment: "On-device model card: what the model is like."
            ),
            languagesSummary: String(localized: "Around 100 languages", comment: "On-device model card: the languages it handles."),
            licenseName: "MIT",
            creditLine: nil,
            builtInVoices: [],
            defaultVoiceIdentifier: nil
        ),
    ]

    /// Qwen3-TTS CustomVoice speakers (`talker_config.spk_id` in its config).
    private static let qwen3TextToSpeechVoices: [OnDeviceModelVoice] = [
        OnDeviceModelVoice(id: "ryan", displayName: "Ryan"),
        OnDeviceModelVoice(id: "aiden", displayName: "Aiden"),
        OnDeviceModelVoice(id: "eric", displayName: "Eric"),
        OnDeviceModelVoice(id: "dylan", displayName: "Dylan"),
        OnDeviceModelVoice(id: "serena", displayName: "Serena"),
        OnDeviceModelVoice(id: "vivian", displayName: "Vivian"),
        OnDeviceModelVoice(id: "uncle_fu", displayName: "Uncle Fu"),
        OnDeviceModelVoice(id: "ono_anna", displayName: "Ono Anna"),
        OnDeviceModelVoice(id: "sohee", displayName: "Sohee"),
    ]

    /// Files every download fetches besides the engine's own defaults
    /// (`*.safetensors`, `*.json`, `*.txt`, `*.wav`): tokenizers and voice
    /// files some models load. Original PyTorch/GGUF weights are skipped.
    static let additionalDownloadPatterns = [
        "*.model", "*.vocab", "*.tiktoken", "voices/*.safetensors", "embeddings/*.safetensors",
    ]

    static func recommendedModels(ofKind kind: OnDeviceVoiceModelKind) -> [RecommendedOnDeviceVoiceModel] {
        recommendedModels.filter { $0.kind == kind }
    }

    static func recommendedModel(withIdentifier repositoryIdentifier: String) -> RecommendedOnDeviceVoiceModel? {
        recommendedModels.first { $0.id.caseInsensitiveCompare(repositoryIdentifier) == .orderedSame }
    }

    /// The first model to suggest on this Mac for one layer.
    static func bestPick(
        for computeTier: OnDeviceComputeProfile.ComputeTier,
        kind: OnDeviceVoiceModelKind
    ) -> RecommendedOnDeviceVoiceModel? {
        let modelsOfKind = recommendedModels(ofKind: kind)
        if let bestFitModel = modelsOfKind.first(where: { $0.bestFitTiers.contains(computeTier) }) {
            return bestFitModel
        }
        // Fall back to the largest model that still fits this tier.
        return modelsOfKind
            .filter { $0.recommendedMemoryInGigabytes <= computeTier.rawValue }
            .max { $0.recommendedMemoryInGigabytes < $1.recommendedMemoryInGigabytes }
    }

    /// Reads a Hugging Face repo from what people paste: "owner/name", or a
    /// link like "https://huggingface.co/owner/name/tree/main". Nil when it
    /// isn't one.
    static func normalizedRepositoryIdentifier(from pastedText: String) -> String? {
        var remainingText = pastedText.trimmingCharacters(in: .whitespacesAndNewlines)
        for linkPrefix in ["https://huggingface.co/", "http://huggingface.co/", "huggingface.co/", "hf.co/", "https://hf.co/"]
        where remainingText.lowercased().hasPrefix(linkPrefix) {
            remainingText = String(remainingText.dropFirst(linkPrefix.count))
            break
        }
        let pathComponents = remainingText.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard pathComponents.count >= 2 else { return nil }
        // A link may go on into the repo (/tree/main, /blob/main/config.json).
        if pathComponents.count > 2, !["tree", "blob", "resolve"].contains(pathComponents[2]) {
            return nil
        }
        let ownerName = pathComponents[0]
        let repositoryName = pathComponents[1]
        guard isValidRepositoryNameComponent(ownerName), isValidRepositoryNameComponent(repositoryName) else {
            return nil
        }
        return "\(ownerName)/\(repositoryName)"
    }

    private static func isValidRepositoryNameComponent(_ nameComponent: String) -> Bool {
        let allowedCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return !nameComponent.isEmpty
            && nameComponent.count <= 96
            && !nameComponent.hasPrefix(".")
            && nameComponent.unicodeScalars.allSatisfy { allowedCharacters.contains($0) }
    }

    // MARK: Voices

    /// The clearest voices of models that ship dozens, listed first in the
    /// voice picker (and offered in onboarding for Kokoro), best first.
    static let featuredVoiceIdentifiersByModelIdentifier: [String: [String]] = [
        "mlx-community/Kokoro-82M-bf16": ["af_heart", "af_bella", "am_michael", "am_fenrir", "bf_emma", "bm_george"],
    ]

    static func featuredVoiceIdentifiers(forModelIdentifier repositoryIdentifier: String) -> [String] {
        featuredVoiceIdentifiersByModelIdentifier.first { modelIdentifier, _ in
            modelIdentifier.caseInsensitiveCompare(repositoryIdentifier) == .orderedSame
        }?.value ?? []
    }

    /// Voices of a downloaded model: its `voices/*.safetensors` files (Kokoro
    /// and similar), else the catalog's built-in list for it. Featured
    /// voices come first, in their order; the rest follow alphabetically.
    static func voices(inModelDirectory modelDirectory: URL, repositoryIdentifier: String) -> [OnDeviceModelVoice] {
        let voicesDirectory = modelDirectory.appendingPathComponent("voices")
        let voiceFileNames = (try? FileManager.default.contentsOfDirectory(atPath: voicesDirectory.path)) ?? []
        let voiceIdentifiers = voiceFileNames
            .filter { $0.hasSuffix(".safetensors") }
            .map { String($0.dropLast(".safetensors".count)) }
        if !voiceIdentifiers.isEmpty {
            return orderedWithFeaturedVoicesFirst(voiceIdentifiers, repositoryIdentifier: repositoryIdentifier)
                .map { OnDeviceModelVoice(id: $0, displayName: displayName(forVoiceIdentifier: $0)) }
        }
        return recommendedModel(withIdentifier: repositoryIdentifier)?.builtInVoices ?? []
    }

    static func orderedWithFeaturedVoicesFirst(_ voiceIdentifiers: [String], repositoryIdentifier: String) -> [String] {
        let featuredVoiceIdentifiers = featuredVoiceIdentifiers(forModelIdentifier: repositoryIdentifier)
        let presentFeaturedVoiceIdentifiers = featuredVoiceIdentifiers.filter(voiceIdentifiers.contains)
        let otherVoiceIdentifiers = voiceIdentifiers.filter { !featuredVoiceIdentifiers.contains($0) }.sorted()
        return presentFeaturedVoiceIdentifiers + otherVoiceIdentifiers
    }

    /// "af_heart" → "Heart · American English, female". Kokoro names start
    /// with a language letter and f/m; other names are just capitalized.
    static func displayName(forVoiceIdentifier voiceIdentifier: String) -> String {
        let nameParts = voiceIdentifier.split(separator: "_", maxSplits: 1).map(String.init)
        guard nameParts.count == 2, nameParts[0].count == 2 else {
            return voiceIdentifier.replacingOccurrences(of: "_", with: " ").capitalized
        }
        let languageLetter = nameParts[0].first!
        let genderLetter = nameParts[0].last!
        let languageNamesByLetter: [Character: String] = [
            "a": String(localized: "American English", comment: "Language of a Kokoro on-device voice."),
            "b": String(localized: "British English", comment: "Language of a Kokoro on-device voice."),
            "e": String(localized: "Spanish", comment: "Language of a Kokoro on-device voice."),
            "f": String(localized: "French", comment: "Language of a Kokoro on-device voice."),
            "h": String(localized: "Hindi", comment: "Language of a Kokoro on-device voice."),
            "i": String(localized: "Italian", comment: "Language of a Kokoro on-device voice."),
            "j": String(localized: "Japanese", comment: "Language of a Kokoro on-device voice."),
            "p": String(localized: "Brazilian Portuguese", comment: "Language of a Kokoro on-device voice."),
            "z": String(localized: "Mandarin", comment: "Language of a Kokoro on-device voice."),
        ]
        let genderNamesByLetter: [Character: String] = [
            "f": String(localized: "female", comment: "Kokoro on-device voice: a female voice."),
            "m": String(localized: "male", comment: "Kokoro on-device voice: a male voice."),
        ]
        guard let languageName = languageNamesByLetter[languageLetter],
              let genderName = genderNamesByLetter[genderLetter] else {
            return voiceIdentifier.replacingOccurrences(of: "_", with: " ").capitalized
        }
        return String(
            localized: "\(nameParts[1].capitalized) · \(languageName), \(genderName)",
            comment: "Kokoro on-device voice name; arguments: name, language, gender."
        )
    }
}
