//
//  AddSpeechEndpointDraft.swift
//  elfhub
//
//  The pure logic behind adding a custom speech-to-text or voice endpoint, shaped like Add a model:
//  the address and key come first (cleaned, with /v1 tried too, problems told in full sentences),
//  then the model. A speech endpoint saves a base URL, a model and maybe a voice into settings plus a
//  key account, so it is its own small draft rather than a language model's `ProviderConfiguration`.
//  It reuses `ModelEndpointAddress`, `ModelEndpointListing` and `ModelConnectionProblem` as they are.
//

import Foundation

enum SpeechEndpointLayer: Equatable {
    case speechToText
    case voice

    /// The one saved endpoint each layer has, and the key account it picked.
    var accountSlot: ServiceAccountSlot {
        switch self {
        case .speechToText: return .whisperTranscription
        case .voice: return .openAICompatibleVoice
        }
    }

    /// The sheet's title when adding, the same words as the layer's add button.
    var addingTitle: String {
        switch self {
        case .speechToText:
            return String(localized: "Add speech recognition", comment: "Title of the sheet that adds a speech-to-text endpoint.")
        case .voice:
            return String(localized: "Add a voice", comment: "Title of the sheet that adds a voice endpoint.")
        }
    }

    /// The endpoint's name as its row in the layer shows it.
    func endpointTitle(baseURL: String) -> String {
        switch self {
        case .speechToText: return SpeechToTextProviderList.whisperTitle(baseURL: baseURL)
        case .voice: return TextToSpeechProviderList.openAICompatibleTitle(baseURL: baseURL)
        }
    }
}

/// What saving an endpoint writes into its layer's settings.
struct SpeechEndpointSettingsToSave: Equatable {
    let baseURL: String
    let modelName: String
    /// Empty for speech-to-text, which has no voice.
    let voiceName: String
}

enum AddSpeechEndpointStep: Equatable {
    case connect
    case pickModel
}

// MARK: - The pasted address

enum SpeechEndpointAddress {
    /// Path endings a pasted speech address may carry that the provider appends itself.
    private static let speechEndpointSuffixes = ["/audio/transcriptions", "/audio/translations", "/audio/speech"]

    /// The same cleanup as a language model's address, then without the speech path a person copied
    /// along ("…/v1/audio/transcriptions"), in any case. Cleaning an already clean address changes nothing.
    static func normalized(_ typedAddress: String) -> String {
        var address = ModelEndpointAddress.normalized(typedAddress, kind: .openAICompatible)
        while let suffix = speechEndpointSuffixes.first(where: { address.lowercased().hasSuffix($0) }) {
            address = String(address.dropLast(suffix.count))
            while address.hasSuffix("/") { address.removeLast() }
        }
        return address
    }
}

// MARK: - The model list

enum SpeechModelListFilter {
    private static let speechToTextNameFragments = ["whisper", "transcribe", "stt", "parakeet", "canary", "scribe"]
    private static let voiceNameFragments = ["tts", "speech", "kokoro", "orpheus", "piper", "playai", "voice"]

    /// Keeps the models that look like this layer's (everything when none do, since a server may name
    /// its models anything), in the server's order. Speech-to-text never offers OpenAI's retired models.
    static func models(from modelIdentifiers: [String], for layer: SpeechEndpointLayer, baseURL: String) -> [String] {
        let usableModelIdentifiers: [String]
        switch layer {
        case .speechToText:
            usableModelIdentifiers = modelIdentifiers.filter {
                WhisperTranscriptionSettings.replacementForRetiredOpenAIModel(baseURL: baseURL, modelName: $0) == nil
            }
        case .voice:
            usableModelIdentifiers = modelIdentifiers
        }
        let nameFragments = layer == .speechToText ? speechToTextNameFragments : voiceNameFragments
        let matchingModelIdentifiers = usableModelIdentifiers.filter { modelIdentifier in
            let lowercasedModelIdentifier = modelIdentifier.lowercased()
            return nameFragments.contains { lowercasedModelIdentifier.contains($0) }
        }
        return matchingModelIdentifiers.isEmpty ? usableModelIdentifiers : matchingModelIdentifiers
    }
}

// MARK: - The draft

struct AddSpeechEndpointDraft: Equatable {
    let layer: SpeechEndpointLayer
    var step: AddSpeechEndpointStep
    var addressInput: String
    var keyInput: String
    var chosenAccountIdentifier: UUID?
    var modelIdentifier: String
    var voiceName: String
    var detectedModelIdentifiers: [String]
    var isTypingModelIdentifier: Bool
    let isEditingExisting: Bool

    private init(
        layer: SpeechEndpointLayer,
        step: AddSpeechEndpointStep = .connect,
        addressInput: String = "",
        modelIdentifier: String = "",
        voiceName: String = "",
        chosenAccountIdentifier: UUID? = nil,
        isTypingModelIdentifier: Bool = false,
        isEditingExisting: Bool = false
    ) {
        self.layer = layer
        self.step = step
        self.addressInput = addressInput
        self.keyInput = ""
        self.chosenAccountIdentifier = chosenAccountIdentifier
        self.modelIdentifier = modelIdentifier
        self.voiceName = voiceName
        self.detectedModelIdentifiers = []
        self.isTypingModelIdentifier = isTypingModelIdentifier
        self.isEditingExisting = isEditingExisting
    }

    static func addingCustomAddress(for layer: SpeechEndpointLayer) -> AddSpeechEndpointDraft {
        AddSpeechEndpointDraft(layer: layer)
    }

    static func adding(_ preset: WhisperTranscriptionEndpointPreset) -> AddSpeechEndpointDraft {
        AddSpeechEndpointDraft(layer: .speechToText, addressInput: preset.baseURL, modelIdentifier: preset.modelName)
    }

    static func adding(_ preset: SpeechSynthesisEndpointPreset) -> AddSpeechEndpointDraft {
        AddSpeechEndpointDraft(layer: .voice, addressInput: preset.baseURL, modelIdentifier: preset.modelName, voiceName: preset.voiceName)
    }

    /// Opens on Pick a model with what is saved; the model is typed until a list arrives.
    static func editing(
        layer: SpeechEndpointLayer,
        savedBaseURL: String,
        savedModelName: String,
        savedVoiceName: String,
        chosenAccountIdentifier: UUID?
    ) -> AddSpeechEndpointDraft {
        AddSpeechEndpointDraft(
            layer: layer,
            step: .pickModel,
            addressInput: savedBaseURL,
            modelIdentifier: savedModelName,
            voiceName: savedVoiceName,
            chosenAccountIdentifier: chosenAccountIdentifier,
            isTypingModelIdentifier: true,
            isEditingExisting: true
        )
    }

    // MARK: Connect

    var cleanedAddress: String {
        SpeechEndpointAddress.normalized(addressInput)
    }

    /// The key's service (or the custom host); nil until the address has a host.
    var accountKind: ServiceAccountKind? {
        ServiceAccountKind.forBaseURL(cleanedAddress)
    }

    /// A server on this Mac or on the user's own network needs no key; a key typed for it is still saved and sent.
    var isKeyOptional: Bool {
        ModelEndpointAddress.isKeyOptionalForSpeech(cleanedAddress)
    }

    var canContinueFromConnect: Bool {
        ModelEndpointAddress.host(of: cleanedAddress) != nil
    }

    /// A server on this Mac, so a failed connection asks whether it is running (as for a model on this Mac).
    var runsLocally: Bool {
        LocalModelServerPreset.isLocalBaseURL(cleanedAddress)
    }

    /// "Replaces Groq Whisper." when adding takes the place of the endpoint already set up in the
    /// layer's one slot; nil when nothing is set up there, or when editing that endpoint itself.
    func replacedEndpointNotice(isEndpointSlotSetUp: Bool, savedBaseURL: String) -> String? {
        guard !isEditingExisting, isEndpointSlotSetUp else { return nil }
        let replacedEndpointTitle = layer.endpointTitle(baseURL: savedBaseURL)
        return String(
            localized: "Replaces \(replacedEndpointTitle).",
            comment: "Add speech endpoint sheet: the endpoint already set up that this one replaces."
        )
    }

    /// The address, and for a bare host `/v1` too, in the order Continue asks them.
    var listingBaseURLCandidates: [String] {
        ModelEndpointAddress.candidateBaseURLs(forNormalizedAddress: cleanedAddress, kind: .openAICompatible)
    }

    // MARK: Pick a model

    var canSave: Bool {
        let hasModel = !modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasVoice = !voiceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return canContinueFromConnect && hasModel && (layer == .speechToText || hasVoice)
    }

    /// The cleaned address and the names without the space or newline a paste often brings, which
    /// the service would reject.
    var endpointSettingsToSave: SpeechEndpointSettingsToSave {
        SpeechEndpointSettingsToSave(
            baseURL: cleanedAddress,
            modelName: modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines),
            voiceName: layer == .voice ? voiceName.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        )
    }

    /// Moves to Pick a model with what the server listed. The model already set (a preset's or the
    /// saved one) stays; a model is never chosen for the user. One the list doesn't have stays in view
    /// in the typed field rather than seeming lost.
    mutating func applyDetectedModels(_ modelIdentifiers: [String], workingBaseURL: String) {
        detectedModelIdentifiers = SpeechModelListFilter.models(from: modelIdentifiers, for: layer, baseURL: workingBaseURL)
        addressInput = workingBaseURL
        step = .pickModel
        let currentModelIdentifier = modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let isCurrentModelMissingFromList = !currentModelIdentifier.isEmpty && !detectedModelIdentifiers.contains(currentModelIdentifier)
        isTypingModelIdentifier = detectedModelIdentifiers.isEmpty || isCurrentModelMissingFromList
    }

    /// After a failed Continue: the model is typed. A list from an earlier address (editing's list on
    /// opening, a Continue before Change) is dropped, so it is never offered for this one.
    mutating func skipToTypingModelIdentifier() {
        detectedModelIdentifiers = []
        step = .pickModel
        isTypingModelIdentifier = true
    }

    mutating func returnToConnect() {
        step = .connect
    }

    // MARK: Keys

    /// The key the listing request uses: the one chosen when it belongs to this address's service or
    /// host (a choice made for another address never travels with the edit), else the first saved for it.
    func accountIdentifierForListing(in serviceAccountStore: ServiceAccountStore) -> UUID? {
        guard let accountKind else { return nil }
        return serviceAccountStore.resolvedAccount(for: accountKind, chosenAccountIdentifier: chosenAccountIdentifier)?.id
    }

    /// What the sheet's model list request sends: the key typed here, else the listing account's key.
    func keyForRequests(in serviceAccountStore: ServiceAccountStore) -> String? {
        let trimmedTypedKey = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTypedKey.isEmpty { return trimmedTypedKey }
        return accountIdentifierForListing(in: serviceAccountStore)
            .flatMap { serviceAccountStore.account(withIdentifier: $0) }
            .flatMap { serviceAccountStore.key(for: $0) }
    }

    /// The key picker shows a saved key of this service and hides a typed one, which is still the one
    /// requests use and Save keeps; this line says so, with only its last four characters.
    func noteForTypedKeyHiddenBySavedKey(in serviceAccountStore: ServiceAccountStore) -> String? {
        let trimmedTypedKey = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTypedKey.isEmpty, let accountKind, !serviceAccountStore.accounts(of: accountKind).isEmpty else { return nil }
        let typedKeyEnding = ServiceAccountResolver.keyEnding(trimmedTypedKey)
        return String(
            localized: "Uses the key you entered (\(typedKeyEnding)).",
            comment: "Add speech endpoint sheet: a typed key is used though a saved key shows; ends with its last characters."
        )
    }

    /// Saves a typed key (the same key twice is one account) and returns its account; with no typed key,
    /// the one the listing used.
    func accountIdentifierAfterSavingTypedKey(in serviceAccountStore: ServiceAccountStore) throws -> UUID? {
        let trimmedTypedKey = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTypedKey.isEmpty, let accountKind {
            return try serviceAccountStore.addAccount(kind: accountKind, key: trimmedTypedKey).id
        }
        return accountIdentifierForListing(in: serviceAccountStore)
    }
}

// MARK: - Looking models up

enum SpeechEndpointModelLookup {
    enum Outcome: Equatable {
        case listed(modelIdentifiers: [String], workingBaseURL: String)
        case failed(message: String)
    }

    /// Asks each candidate address in turn, stopping at the first list with models, then lets
    /// `ModelEndpointListing.decision` choose what to show (the same choice as Add a model).
    /// A cancelled lookup (Cancel, Change, a newer Continue) asks no further address; its caller
    /// checks for cancellation before using the outcome.
    static func lookUp(
        candidateBaseURLs: [String],
        runsLocally: Bool,
        listModels: (String) async throws -> [String]
    ) async -> Outcome {
        var listingAttempts: [ModelEndpointListingAttempt] = []
        for candidateBaseURL in candidateBaseURLs {
            if Task.isCancelled { break }
            do {
                let modelIdentifiers = try await listModels(candidateBaseURL)
                listingAttempts.append(.listed(baseURL: candidateBaseURL, modelIdentifiers: modelIdentifiers))
                if !modelIdentifiers.isEmpty { break }
            } catch {
                listingAttempts.append(.failed(baseURL: candidateBaseURL, error: error))
            }
        }
        switch ModelEndpointListing.decision(
            for: listingAttempts,
            fallbackBaseURL: candidateBaseURLs.first ?? "",
            runsLocally: runsLocally
        ) {
        case let .showModels(modelIdentifiers, workingBaseURL):
            return .listed(modelIdentifiers: modelIdentifiers, workingBaseURL: workingBaseURL)
        case let .showProblem(message):
            return .failed(message: message)
        }
    }
}
