//
//  AddLanguageModelSearch.swift
//  elfhub
//
//  The one search box at the top of "Add a model". Pure logic so it can be
//  tested: a pasted key or address is recognised, a name finds its provider
//  (Grok and Groq are told apart), a subscription gets a one-line note about
//  where it works with the providers that do work here, and a provider's
//  model list is narrowed to chat models. The notes about a key typed on
//  Connect are here too, beside the recognizer they use.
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

    /// A key of no service in particular: the generic "sk-" many services
    /// share. Only its shape is read, so it can be told from a name search.
    static func looksLikeUnrecognizedKey(_ pastedText: String) -> Bool {
        let trimmedText = pastedText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedText.count >= minimumKeyLength
            && !trimmedText.contains(where: { $0.isWhitespace })
            && trimmedText.hasPrefix("sk-")
            && recognize(trimmedText) == nil
    }
}

// MARK: - What a key is, in one line

/// The one-line notes about a pasted or typed key. None ever contains the key.
enum ServiceKeyNotice {
    static let unrecognizedKeyNote = String(
        localized: "This looks like an API key — choose its provider.",
        comment: "Note under a key field when a pasted key's provider can't be told."
    )

    /// For a recognised key that can't power a language model.
    static func text(forKeyNotForLanguageModels recognizedKey: RecognizedServiceKey) -> String {
        switch recognizedKey {
        case .grokBuildAgentKey:
            return String(
                localized: "This is a Cursor / Grok Build key. It runs Grok Build's agents, not models — use an xAI API key for Grok.",
                comment: "Note under a key field when a Cursor / Grok Build key was pasted."
            )
        case .service(.elevenLabs):
            return String(
                localized: "This is an ElevenLabs key — it's for speech and voices (Settings › Models › Speech-to-text or Voice).",
                comment: "Note under a language model key field when an ElevenLabs key was pasted."
            )
        case let .service(provider):
            let providerName = provider.displayName
            if indefiniteArticle(for: providerName) == "an" {
                return String(
                    localized: "This is an \(providerName) key — it isn't for language models.",
                    comment: "Note under a key field: the pasted key (service name starting with a vowel) isn't for models."
                )
            }
            return String(
                localized: "This is a \(providerName) key — it isn't for language models.",
                comment: "Note under a key field: the pasted key (service name starting with a consonant) isn't for models."
            )
        }
    }

    /// Under Connect's key field: a key that isn't for models says where it
    /// belongs, and a model key of another known service than the address's
    /// says whose it looks like. Nothing for a custom host, whose service
    /// can't be told, or a key that fits.
    static func text(forTypedKey typedKey: String, addressService: ServiceAccountProvider?) -> String? {
        guard let recognizedKey = ServiceKeyRecognizer.recognize(typedKey) else { return nil }
        guard case let .service(keyService) = recognizedKey, keyService.languageModelPresetIdentifier != nil else {
            return text(forKeyNotForLanguageModels: recognizedKey)
        }
        guard let addressService, addressService != .customEndpoint, addressService != keyService else { return nil }
        let keyServiceName = keyService.displayName
        if indefiniteArticle(for: keyServiceName) == "an" {
            return String(
                localized: "This looks like an \(keyServiceName) key.",
                comment: "Note under Connect's key field: the key looks like another service's (name starts with a vowel)."
            )
        }
        return String(
            localized: "This looks like a \(keyServiceName) key.",
            comment: "Note under Connect's key field: the key looks like another service's (name starts with a consonant)."
        )
    }

    /// "an" before a vowel sound: Anthropic, OpenAI, OpenRouter, xAI (said
    /// "ex-AI"), ElevenLabs; "a" before Groq, Mistral, DeepSeek.
    private static func indefiniteArticle(for serviceName: String) -> String {
        guard let firstLetter = serviceName.lowercased().first else { return "a" }
        return "aeioux".contains(firstLetter) ? "an" : "a"
    }
}

// MARK: - Subscriptions

/// A plan's one-line note and the choices it points to (`LanguageModelAddChoice.id`s).
struct ModelSubscriptionAdvice: Equatable {
    let note: String
    let recommendedChoiceIdentifiers: [String]
}

/// People search for the plan they pay for. Say in one line where it works,
/// and list right under it the providers that do work here, instead of
/// leaving them to hunt for a row that doesn't exist.
enum ModelSubscriptionNote {
    private static let adviceByFragments: [(fragments: [String], advice: ModelSubscriptionAdvice)] = [
        (["cursor", "grok build", "x subscription"], ModelSubscriptionAdvice(
            note: String(
                localized: "Cursor and Grok Build credits work only inside Grok Build. For Grok models here, use an xAI API key or OpenRouter.",
                comment: "Add a language model: note when the search names a Cursor or Grok Build plan."
            ),
            recommendedChoiceIdentifiers: ["xai", "openrouter"])),
        (["claude pro", "claude max", "claude.ai"], ModelSubscriptionAdvice(
            note: String(
                localized: "A Claude Pro or Max plan works only in Claude's apps. Use an Anthropic API key here.",
                comment: "Add a language model: note when the search names a Claude plan."
            ),
            recommendedChoiceIdentifiers: ["anthropic"])),
        (["gemini advanced", "google ai pro", "google ai ultra", "google one"], ModelSubscriptionAdvice(
            note: String(
                localized: "A Google AI plan works only in Google's apps. Use a Gemini API key here.",
                comment: "Add a language model: note when the search names a Google AI plan."
            ),
            recommendedChoiceIdentifiers: ["gemini"])),
        (["chatgpt plus", "chatgpt pro", "chatgpt plan", "chatgpt subscription"], ModelSubscriptionAdvice(
            note: String(
                localized: "Your ChatGPT plan works here: choose ChatGPT plan.",
                comment: "Add a language model: note when the search names a ChatGPT plan."
            ),
            recommendedChoiceIdentifiers: [LanguageModelAddChoice.chatGPTPlan.id])),
        // Copilot runs OpenAI's, Anthropic's and Google's models.
        (["copilot"], ModelSubscriptionAdvice(
            note: String(
                localized: "GitHub Copilot works only in its own apps. Use an API key from a provider below.",
                comment: "Add a language model: note when the search names GitHub Copilot."
            ),
            recommendedChoiceIdentifiers: ["openai", "anthropic", "gemini"])),
    ]

    static func advice(forSearchText searchText: String) -> ModelSubscriptionAdvice? {
        let searchWords = words(of: searchText)
        return adviceByFragments.first { entry in
            entry.fragments.contains { fragment in containsWholeWords(words(of: fragment), in: searchWords) }
        }?.advice
    }

    static func note(forSearchText searchText: String) -> String? {
        advice(forSearchText: searchText)?.note
    }

    /// Lowercased words, split at spaces with punctuation trimmed from their
    /// ends (a dot inside, as in "claude.ai", stays).
    private static func words(of text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
    }

    /// Whole words in a row, so "x subscription" isn't found in "codex subscription".
    private static func containsWholeWords(_ fragmentWords: [String], in searchWords: [String]) -> Bool {
        guard !fragmentWords.isEmpty, fragmentWords.count <= searchWords.count else { return false }
        return (0...(searchWords.count - fragmentWords.count)).contains { startIndex in
            Array(searchWords[startIndex..<(startIndex + fragmentWords.count)]) == fragmentWords
        }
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
    /// One line above the results: a plan's note, or that a pasted key needs its provider.
    var note: String?
    var results: [LanguageModelAddSearchResult]
}

enum LanguageModelAddSearch {

    static func outcome(forSearchText searchText: String) -> LanguageModelAddSearchOutcome {
        let trimmedSearchText = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let customChoiceResult = LanguageModelAddSearchResult.choice(LanguageModelAddChoices.customEndpointChoice)
        let everyChoice = LanguageModelAddChoices.groups.flatMap(\.choices)
        let everyChoiceResult = [customChoiceResult] + everyChoice.map { LanguageModelAddSearchResult.choice($0) }

        if trimmedSearchText.isEmpty {
            return LanguageModelAddSearchOutcome(note: nil, results: everyChoiceResult)
        }

        if let recognizedKey = ServiceKeyRecognizer.recognize(trimmedSearchText) {
            if case let .service(provider) = recognizedKey, provider.languageModelPresetIdentifier != nil {
                return LanguageModelAddSearchOutcome(note: nil, results: [.pastedKey(provider: provider, key: trimmedSearchText)])
            }
            return LanguageModelAddSearchOutcome(note: nil, results: [.keyNotForLanguageModels(recognizedKey)])
        }

        // A generic "sk-" key could be OpenAI's, DeepSeek's or many others':
        // say so (never repeating it) and offer every provider to choose from.
        if ServiceKeyRecognizer.looksLikeUnrecognizedKey(trimmedSearchText) {
            return LanguageModelAddSearchOutcome(note: ServiceKeyNotice.unrecognizedKeyNote, results: everyChoiceResult)
        }

        let subscriptionAdvice = ModelSubscriptionNote.advice(forSearchText: trimmedSearchText)
        let recommendedChoices = subscriptionAdvice?.recommendedChoiceIdentifiers.compactMap { recommendedIdentifier in
            everyChoice.first { $0.id == recommendedIdentifier }
        } ?? []
        let matchingChoices = choices(matching: trimmedSearchText, in: [LanguageModelAddChoices.customEndpointChoice] + everyChoice)
        let otherMatchingChoices = matchingChoices.filter { matchingChoice in
            matchingChoice != LanguageModelAddChoices.customEndpointChoice && !recommendedChoices.contains(matchingChoice)
        }

        // "x.ai" and "claude.ai" look like addresses but name a provider or a
        // plan, so the providers they match follow the address row.
        if ModelEndpointAddress.looksLikeAddress(trimmedSearchText) {
            let guessedKind = ModelEndpointAddress.likelyKind(
                forNormalizedAddress: ModelEndpointAddress.normalized(trimmedSearchText, kind: .openAICompatible)
            )
            let normalizedAddress = ModelEndpointAddress.normalized(trimmedSearchText, kind: guessedKind)
            let providerResults = (recommendedChoices + otherMatchingChoices).map { LanguageModelAddSearchResult.choice($0) }
            return LanguageModelAddSearchOutcome(
                note: subscriptionAdvice?.note,
                results: [.pastedAddress(normalizedAddress)] + providerResults + [customChoiceResult]
            )
        }

        // A plan's note comes with the providers that work here, before Custom URL.
        if !recommendedChoices.isEmpty {
            return LanguageModelAddSearchOutcome(
                note: subscriptionAdvice?.note,
                results: (recommendedChoices + otherMatchingChoices + [LanguageModelAddChoices.customEndpointChoice]).map { .choice($0) }
            )
        }

        // Custom URL leads when it matches (the user is describing an address),
        // and is always the last resort when nothing matches.
        var orderedChoices = otherMatchingChoices
        if matchingChoices.contains(LanguageModelAddChoices.customEndpointChoice) {
            orderedChoices.insert(LanguageModelAddChoices.customEndpointChoice, at: 0)
        } else {
            orderedChoices.append(LanguageModelAddChoices.customEndpointChoice)
        }
        return LanguageModelAddSearchOutcome(note: subscriptionAdvice?.note, results: orderedChoices.map { .choice($0) })
    }

    /// Title matches first, then alias matches, then summary matches.
    private static func choices(matching searchText: String, in allChoices: [LanguageModelAddChoice]) -> [LanguageModelAddChoice] {
        let lowercasedSearchText = searchText.lowercased()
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
        return titleMatches + aliasMatches + summaryMatches
    }
}
