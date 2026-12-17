//
//  AddLanguageModelSearch.swift
//  elfhub
//
//  The one search box at the top of "Add a model". Pure logic so it can be
//  tested: a pasted key or address is recognised, a name finds its provider
//  (Grok and Groq are told apart), a subscription gets a one-line note about
//  where it works, and a provider's model list is narrowed to chat models.
//

import Foundation

// MARK: - Pasted keys

/// What a pasted key is, from its prefix alone. Nothing is sent anywhere to find out.
enum RecognizedServiceKey: Equatable {
    case service(ServiceAccountProvider)
    /// Cursor's / Grok Build's own agent key: it works only inside Grok Build, not here.
    case grokBuildAgentKey
}

enum ServiceKeyRecognizer {
    private static let minimumKeyLength = 20

    /// Longest prefix first, so "sk-ant-" and "sk-or-" win over "sk-" and "sk_".
    /// A plain "sk-" key is deliberately absent: it could be OpenAI, DeepSeek or many others.
    private static let knownPrefixes: [(prefix: String, recognizedKey: RecognizedServiceKey)] = [
        ("sk-proj-", .service(.openAI)),
        ("sk-ant-", .service(.anthropic)),
        ("crsr_", .grokBuildAgentKey),
        ("sk-or-", .service(.openRouter)),
        ("xai-", .service(.xAI)),
        ("gsk_", .service(.groq)),
        ("AIza", .service(.gemini)),
        ("sk_", .service(.elevenLabs)),
    ]

    static func recognize(_ pastedText: String) -> RecognizedServiceKey? {
        let trimmedText = pastedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedText.count >= minimumKeyLength,
              !trimmedText.contains(where: { $0.isWhitespace }) else { return nil }
        let orderedPrefixes = knownPrefixes.sorted { $0.prefix.count > $1.prefix.count }
        return orderedPrefixes.first { trimmedText.hasPrefix($0.prefix) }?.recognizedKey
    }
}

// MARK: - Subscriptions

/// People search for the plan they pay for. Say in one line where it works,
/// instead of leaving them to hunt for a tile that doesn't exist.
enum ModelSubscriptionNote {
    private static let notesByFragments: [(fragments: [String], note: String)] = [
        (["cursor", "grok build", "x subscription"],
         "Cursor and Grok Build credits work only inside Grok Build. For Grok models here, use an xAI API key or OpenRouter."),
        (["claude pro", "claude max", "claude.ai"],
         "A Claude Pro or Max plan works only in Claude's apps. Use an Anthropic API key here."),
        (["gemini advanced", "google ai pro", "google ai ultra", "google one"],
         "A Google AI plan works only in Google's apps. Use a Gemini API key here."),
        (["chatgpt plus", "chatgpt pro", "chatgpt plan", "chatgpt subscription"],
         "Your ChatGPT plan works here: choose ChatGPT plan."),
        (["copilot"],
         "GitHub Copilot works only in its own apps. Use an API key from a provider below."),
    ]

    static func note(forSearchText searchText: String) -> String? {
        let lowercasedSearchText = searchText.lowercased()
        return notesByFragments.first { entry in
            entry.fragments.contains { lowercasedSearchText.contains($0) }
        }?.note
    }
}

// MARK: - Chat models only

/// A provider's model list also holds speech, image, embedding and safety
/// models that can't chat; the picker lists only the ones that can.
enum ChatModelListFilter {
    private static let nonChatFragments = [
        "whisper", "tts", "transcribe", "embed", "guard", "moderation", "dall-e", "gpt-image", "imagen",
        "realtime", "rerank", "playai", "orpheus", "sora", "speech", "veo", "lyria",
    ]

    /// Keeps the list's order. Never returns an empty list for a non-empty one:
    /// a server whose models all look "non-chat" is better shown whole than blank.
    static func chatModels(from modelIdentifiers: [String]) -> [String] {
        let chatModelIdentifiers = modelIdentifiers.filter { modelIdentifier in
            let lowercasedIdentifier = modelIdentifier.lowercased()
            return !nonChatFragments.contains { lowercasedIdentifier.contains($0) }
        }
        return chatModelIdentifiers.isEmpty ? modelIdentifiers : chatModelIdentifiers
    }
}

// MARK: - Search

enum LanguageModelAddSearchResult: Equatable, Identifiable {
    /// A pasted address, already tidied (scheme added, "/chat/completions" cut off).
    case pastedAddress(String)
    case pastedKey(provider: ServiceAccountProvider, key: String)
    /// A recognised key for something that isn't a language model.
    case keyNotForLanguageModels(RecognizedServiceKey)
    case choice(LanguageModelAddChoice)

    /// Stable for lists. Never contains the key text itself.
    var id: String {
        switch self {
        case let .pastedAddress(address): return "address:\(address)"
        case let .pastedKey(provider, _): return "key:\(provider.rawValue)"
        case let .keyNotForLanguageModels(recognizedKey):
            switch recognizedKey {
            case let .service(provider): return "keyNotForModels:\(provider.rawValue)"
            case .grokBuildAgentKey: return "keyNotForModels:grokBuildAgentKey"
            }
        case let .choice(choice): return choice.id
        }
    }
}

struct LanguageModelAddSearchOutcome: Equatable {
    var note: String?
    var results: [LanguageModelAddSearchResult]
}

enum LanguageModelAddSearch {

    static func outcome(forSearchText searchText: String) -> LanguageModelAddSearchOutcome {
        let trimmedSearchText = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let customChoiceResult = LanguageModelAddSearchResult.choice(LanguageModelAddChoices.customEndpointChoice)
        let everyChoice = LanguageModelAddChoices.groups.flatMap(\.choices)

        if trimmedSearchText.isEmpty {
            return LanguageModelAddSearchOutcome(note: nil, results: [customChoiceResult] + everyChoice.map { .choice($0) })
        }

        if let recognizedKey = ServiceKeyRecognizer.recognize(trimmedSearchText) {
            if case let .service(provider) = recognizedKey, provider.languageModelPresetIdentifier != nil {
                return LanguageModelAddSearchOutcome(note: nil, results: [.pastedKey(provider: provider, key: trimmedSearchText)])
            }
            return LanguageModelAddSearchOutcome(note: nil, results: [.keyNotForLanguageModels(recognizedKey)])
        }

        if ModelEndpointAddress.looksLikeAddress(trimmedSearchText) {
            let guessedKind = ModelEndpointAddress.likelyKind(
                forNormalizedAddress: ModelEndpointAddress.normalized(trimmedSearchText, kind: .openAICompatible)
            )
            let normalizedAddress = ModelEndpointAddress.normalized(trimmedSearchText, kind: guessedKind)
            return LanguageModelAddSearchOutcome(note: nil, results: [.pastedAddress(normalizedAddress), customChoiceResult])
        }

        let lowercasedSearchText = trimmedSearchText.lowercased()
        let allChoices = [LanguageModelAddChoices.customEndpointChoice] + everyChoice
        var titleMatches: [LanguageModelAddChoice] = []
        var aliasMatches: [LanguageModelAddChoice] = []
        var summaryMatches: [LanguageModelAddChoice] = []
        for choice in allChoices {
            if choice.title.lowercased().contains(lowercasedSearchText) {
                titleMatches.append(choice)
            } else if choice.searchAliases.contains(where: { $0.contains(lowercasedSearchText) }) {
                aliasMatches.append(choice)
            } else if choice.summary.lowercased().contains(lowercasedSearchText) {
                summaryMatches.append(choice)
            }
        }
        let matchingChoices = titleMatches + aliasMatches + summaryMatches

        // Custom URL leads when it matches (the user is describing an address),
        // and is always the last resort when nothing matches.
        var orderedChoices = matchingChoices.filter { $0 != LanguageModelAddChoices.customEndpointChoice }
        if matchingChoices.contains(LanguageModelAddChoices.customEndpointChoice) {
            orderedChoices.insert(LanguageModelAddChoices.customEndpointChoice, at: 0)
        } else {
            orderedChoices.append(LanguageModelAddChoices.customEndpointChoice)
        }
        return LanguageModelAddSearchOutcome(
            note: ModelSubscriptionNote.note(forSearchText: trimmedSearchText),
            results: orderedChoices.map { .choice($0) }
        )
    }
}
