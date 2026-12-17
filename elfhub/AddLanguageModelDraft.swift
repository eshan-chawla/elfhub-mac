//
//  AddLanguageModelDraft.swift
//  elfhub
//
//  The state of the "Add a model" sheet (Choose → Connect → Pick a model) as
//  a plain value, so every step of the flow can be tested without a view.
//  The sheet only renders this and calls its mutating functions. The
//  decisions the sheet makes from it (which key field shows, which key is
//  sent and saved, what Continue's model lists add up to) live here too.
//

import Foundation

enum AddLanguageModelStep: Equatable {
    case choose
    case connect
    case pickModel
}

struct AddLanguageModelDraft: Equatable {
    var step: AddLanguageModelStep
    var configuration: ProviderConfiguration
    /// True for an address the user typed (not a catalog provider's own).
    var isCustomAddress: Bool
    /// Whether the address can be typed: a custom URL, a server on this Mac,
    /// or a saved cloud provider pointed somewhere else (a proxy). Decided
    /// when the draft starts, so the field never vanishes mid-edit.
    private(set) var showsAddressField: Bool
    var addressInput: String
    var keyInput: String
    var detectedModelIdentifiers: [String]
    /// Once the user flips "uses tools" or "sees your screen" themselves, the
    /// address and the capability check stop overriding them.
    var hasUserSetCapabilities: Bool
    /// Once the user names the model, the name stops following the address's host.
    var hasUserNamedModel: Bool
    /// Once the user picks an API format (or opens a saved model, whose
    /// format was chosen when it was added), a typed address no longer
    /// re-guesses it from the host.
    var hasUserChosenAPIFormat: Bool
    /// Set while the user types into the model step's key field, so the
    /// field stays under them once the typed key would let it hide.
    var isEnteringKeyOnPickModelStep: Bool
    let isEditingExisting: Bool
    let originalConfiguration: ProviderConfiguration?

    // MARK: Starting points

    static func choosing() -> AddLanguageModelDraft {
        AddLanguageModelDraft(
            step: .choose,
            configuration: LanguageModelProviderCatalog.customOpenAICompatibleConfiguration(),
            isCustomAddress: true,
            showsAddressField: true,
            addressInput: "",
            keyInput: "",
            detectedModelIdentifiers: [],
            hasUserSetCapabilities: false,
            hasUserNamedModel: false,
            hasUserChosenAPIFormat: false,
            isEnteringKeyOnPickModelStep: false,
            isEditingExisting: false,
            originalConfiguration: nil
        )
    }

    static func adding(_ preset: LanguageModelProviderPreset, prefilledKey: String = "") -> AddLanguageModelDraft {
        var draft = choosing()
        draft.step = .connect
        draft.configuration = preset.makeConfiguration()
        draft.isCustomAddress = false
        draft.keyInput = prefilledKey
        // A cloud provider's address is fixed; a server on this Mac may be
        // reached at another address, so that one is editable.
        draft.showsAddressField = preset.category != .cloudAPI
        draft.addressInput = preset.category == .onThisMac ? preset.baseURL : ""
        return draft
    }

    static func addingCustomAddress(typedAddress: String = "", prefilledKey: String = "") -> AddLanguageModelDraft {
        var draft = choosing()
        draft.step = .connect
        draft.addressInput = typedAddress
        draft.keyInput = prefilledKey
        draft.applyAddressInput()
        return draft
    }

    /// A pasted address of a provider in the catalog opens that provider (so its
    /// key link, hints and capabilities come with it); anything else is custom.
    static func forPastedAddress(_ normalizedAddress: String) -> AddLanguageModelDraft {
        if let pastedHost = ModelEndpointAddress.host(of: normalizedAddress)?.lowercased(),
           let presetIdentifier = ServiceAccountProvider.provider(forHost: pastedHost)?.languageModelPresetIdentifier,
           let preset = LanguageModelProviderCatalog.preset(withIdentifier: presetIdentifier),
           preset.category == .cloudAPI,
           ModelEndpointAddress.host(of: preset.baseURL)?.lowercased() == pastedHost {
            return adding(preset)
        }
        return addingCustomAddress(typedAddress: normalizedAddress)
    }

    static func editing(_ configuration: ProviderConfiguration) -> AddLanguageModelDraft {
        let savedPreset = LanguageModelProviderCatalog.preset(withIdentifier: configuration.presetIdentifier)
        // A cloud provider saved at its own host keeps its fixed address; one
        // whose address was changed (OpenRouter through a proxy) must still
        // show it, or it could be neither seen nor edited.
        let isCloudProviderAtItsOwnHost = savedPreset?.category == .cloudAPI
            && ModelEndpointAddress.host(of: configuration.baseURL)?.lowercased()
                == savedPreset.flatMap { ModelEndpointAddress.host(of: $0.baseURL)?.lowercased() }
        return AddLanguageModelDraft(
            step: .pickModel,
            configuration: configuration,
            isCustomAddress: configuration.presetIdentifier == nil,
            showsAddressField: !isCloudProviderAtItsOwnHost,
            addressInput: configuration.baseURL,
            keyInput: "",
            detectedModelIdentifiers: [],
            // False on purpose: the saved toggles described the old model, so once the user changes
            // the model or address the capability check on save re-decides tools and sees-screen
            // (unless they flip a toggle themselves first). The saved name is the user's, so the
            // address never renames it.
            hasUserSetCapabilities: false,
            hasUserNamedModel: true,
            // The saved format was chosen when the model was added (or picked in Advanced since);
            // changing the address to rotate a key must never turn a Claude-format proxy into an
            // OpenAI-compatible one.
            hasUserChosenAPIFormat: true,
            isEnteringKeyOnPickModelStep: false,
            isEditingExisting: true,
            originalConfiguration: configuration
        )
    }

    // MARK: Connect step

    /// The catalog provider being connected, or nil for a custom address.
    var connectedCatalogPreset: LanguageModelProviderPreset? {
        isCustomAddress ? nil : LanguageModelProviderCatalog.preset(withIdentifier: configuration.presetIdentifier)
    }

    /// The format the typed address is read in: guessed from a custom
    /// address's host until the user picks one, else the configuration's own.
    private var formatForTypedAddress: LanguageModelProviderKind {
        guard isCustomAddress, !hasUserChosenAPIFormat else { return configuration.kind }
        return ModelEndpointAddress.likelyKind(
            forNormalizedAddress: ModelEndpointAddress.normalized(addressInput, kind: .openAICompatible))
    }

    private var cleanedAddress: String {
        ModelEndpointAddress.normalized(addressInput, kind: formatForTypedAddress)
    }

    /// Turns what is typed into the configuration's address, and for a custom
    /// address its name and — until the user picks one — its format.
    mutating func applyAddressInput() {
        guard showsAddressField else { return }
        let cleanedAddress = self.cleanedAddress

        if isCustomAddress {
            let guessedKind = formatForTypedAddress
            // A chosen format is never re-guessed (it is what `formatForTypedAddress`
            // returns), so only a guessed one changes here, with its defaults.
            if guessedKind != configuration.kind {
                configuration.kind = guessedKind
                if !hasUserSetCapabilities {
                    // Claude and Gemini are known to call tools and see images, and the capability check
                    // never runs for them; an unknown endpoint starts text-only with tools on.
                    let isKnownImageSeeingKind = guessedKind != .openAICompatible
                    configuration.supportsToolCalling = isKnownImageSeeingKind ? guessedKind.defaultSupportsToolCalling : true
                    configuration.supportsVision = isKnownImageSeeingKind
                    configuration.coordinateConvention = guessedKind.defaultCoordinateConvention
                }
            }
            if !hasUserNamedModel, let host = ModelEndpointAddress.host(of: cleanedAddress) {
                configuration.displayName = host
            }
        }
        configuration.baseURL = cleanedAddress
    }

    /// The addresses to ask for a model list, in order.
    var listingBaseURLCandidates: [String] {
        if !showsAddressField {
            return configuration.baseURL.isEmpty ? [] : [configuration.baseURL]
        }
        return ModelEndpointAddress.candidateBaseURLs(forNormalizedAddress: cleanedAddress, kind: configuration.kind)
    }

    var canContinueFromConnect: Bool {
        if !showsAddressField { return true }
        return ModelEndpointAddress.host(of: cleanedAddress) != nil
    }

    // MARK: The key

    /// The key field shows whenever the model takes a key; a server on this
    /// Mac (OpenAI-compatible) takes none, as in chats.
    var showsKeyField: Bool {
        configuration.acceptsAPIKey
    }

    /// A key the model takes but doesn't need (a server on the user's
    /// network): the key picker marks it optional.
    var isKeyOptional: Bool {
        !configuration.requiresAPIKey
    }

    /// "Leave empty if the server needs none." — only where an empty key
    /// still leaves the model ready, never where saving would say "needs key".
    var showsOptionalKeyCaption: Bool {
        showsKeyField && isKeyOptional
    }

    /// The accounts the key picker offers: the provider's, or the address's
    /// service or host. Nil before the address has a host (a plain field
    /// holds the key until then) and for a model that takes no key.
    var keyAccountKind: ServiceAccountKind? {
        ServiceAccountKind.forLanguageModel(configuration)
    }

    private var trimmedKeyInput: String {
        keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the sheet's own requests send: the key typed here, else the saved
    /// one this model would use; none for a model that takes no key, as in
    /// chats. Never logged or shown beyond its ending.
    func keyForRequests(savedKey: String?) -> String? {
        guard configuration.acceptsAPIKey else { return nil }
        if !trimmedKeyInput.isEmpty { return trimmedKeyInput }
        return savedKey
    }

    /// The key Save hands the store: the typed one, or "" (the model keeps
    /// its account) for a model that takes no key.
    var keyToSave: String {
        configuration.acceptsAPIKey ? keyInput : ""
    }

    /// The model step's key field: wherever the API format can be picked, a
    /// format that needs a key must be able to get one there (a Claude-format
    /// proxy on this Mac had no key field on Connect). Shown while no key
    /// resolves; once the user types in it, it stays.
    func showsKeyFieldOnPickModelStep(hasSavedKey: Bool) -> Bool {
        guard configuration.acceptsAPIKey, configuration.requiresAPIKey, !hasSavedKey else { return false }
        return trimmedKeyInput.isEmpty || isEnteringKeyOnPickModelStep
    }

    mutating func enterKeyOnPickModelStep(_ typedKey: String) {
        keyInput = typedKey
        isEnteringKeyOnPickModelStep = true
    }

    /// One line under the key field about what the typed key is (never the
    /// key itself): a key for something other than models says where it
    /// belongs; another known service's key than the address's says whose
    /// it looks like.
    var typedKeyNotice: String? {
        ServiceKeyNotice.text(forTypedKey: keyInput, addressService: keyAccountKind?.provider)
    }

    // MARK: Pick a model step

    /// Keeps the address that answered, lists only chat models, and never
    /// picks one for the user (a typed or saved model id is respected).
    mutating func applyDetectedModels(_ modelIdentifiers: [String], workingBaseURL: String) {
        configuration.baseURL = workingBaseURL
        if showsAddressField { addressInput = workingBaseURL }
        detectedModelIdentifiers = ChatModelListFilter.chatModels(from: modelIdentifiers)
        isEnteringKeyOnPickModelStep = false
        step = .pickModel
    }

    mutating func skipToTypingModelIdentifier() {
        detectedModelIdentifiers = []
        isEnteringKeyOnPickModelStep = false
        step = .pickModel
    }

    /// The user picked a format in Advanced. It sticks (a typed address no
    /// longer re-guesses it), the address is read again in it (Claude's base
    /// has no /v1), and Claude and Gemini start seeing images and using
    /// tools — the check never runs for them, so a text-only start would stick.
    mutating func chooseAPIFormat(_ chosenKind: LanguageModelProviderKind) {
        hasUserChosenAPIFormat = true
        guard chosenKind != configuration.kind else { return }
        configuration.kind = chosenKind
        configuration.coordinateConvention = chosenKind.defaultCoordinateConvention
        if !hasUserSetCapabilities && chosenKind != .openAICompatible {
            configuration.supportsToolCalling = chosenKind.defaultSupportsToolCalling
            configuration.supportsVision = true
        }
        applyAddressInput()
    }

    /// What the check found; a capability it couldn't decide (its probe was
    /// cut off at the token limit) keeps its current value.
    mutating func applyCapabilityCheckResult(_ result: ModelCapabilityCheckResult) {
        guard !hasUserSetCapabilities else { return }
        if let usesTools = result.usesTools {
            configuration.supportsToolCalling = usesTools
        }
        if let seesImages = result.seesImages {
            configuration.supportsVision = seesImages
        }
    }

    var canSave: Bool {
        !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// An unchanged saved model keeps what it already is; a new or changed one is checked.
    var needsCapabilityCheckOnSave: Bool {
        guard ModelCapabilityChecker.needsCheck(configuration) else { return false }
        guard isEditingExisting, let originalConfiguration else { return true }
        return configuration.model != originalConfiguration.model || configuration.baseURL != originalConfiguration.baseURL
    }
}

// MARK: - What Continue's model lists add up to

/// One model-list request Continue made: what a base URL listed (maybe
/// nothing), or why it failed.
enum AddLanguageModelListingAttempt {
    case listed(baseURL: String, modelIdentifiers: [String])
    case failed(baseURL: String, error: Error)
}

enum AddLanguageModelListingDecision: Equatable {
    /// Go to Pick a model with this list (maybe empty: then a typed ID).
    case showModels(modelIdentifiers: [String], workingBaseURL: String)
    /// Stay on Connect and say this.
    case showProblem(message: String)
}

enum AddLanguageModelListing {
    /// Continue tries the address and, for a bare host, `/v1` too. The first
    /// list with models wins. Otherwise a rejected key (401/403) says what to
    /// fix, so it beats a page that listed nothing; among empty answers the
    /// `/v1` one is likelier the API. With only failures, a 404 just says
    /// that guess was wrong, so another failure (no connection) is told first.
    static func decision(
        for attempts: [AddLanguageModelListingAttempt],
        fallbackBaseURL: String,
        runsLocally: Bool
    ) -> AddLanguageModelListingDecision {
        var emptyListBaseURLs: [String] = []
        var failedAttempts: [(baseURL: String, error: Error)] = []
        for attempt in attempts {
            switch attempt {
            case let .listed(baseURL, modelIdentifiers):
                if !modelIdentifiers.isEmpty {
                    return .showModels(modelIdentifiers: modelIdentifiers, workingBaseURL: baseURL)
                }
                emptyListBaseURLs.append(baseURL)
            case let .failed(baseURL, error):
                failedAttempts.append((baseURL: baseURL, error: error))
            }
        }

        if let rejectedKeyAttempt = failedAttempts.first(where: { isRejectedKey($0.error) }) {
            return .showProblem(message: ModelConnectionProblem.message(
                for: rejectedKeyAttempt.error, baseURL: rejectedKeyAttempt.baseURL, runsLocally: runsLocally))
        }

        if let emptyListBaseURL = emptyListBaseURLs.first(where: { $0.lowercased().hasSuffix("/v1") }) ?? emptyListBaseURLs.first {
            return .showModels(modelIdentifiers: [], workingBaseURL: emptyListBaseURL)
        }

        let mostUsefulFailedAttempt = failedAttempts.first { !isNotFound($0.error) } ?? failedAttempts.first
        guard let mostUsefulFailedAttempt else {
            return .showProblem(message: ModelConnectionProblem.message(
                for: LanguageModelProviderError.missingConfiguration("invalid base URL"),
                baseURL: fallbackBaseURL,
                runsLocally: runsLocally
            ))
        }
        return .showProblem(message: ModelConnectionProblem.message(
            for: mostUsefulFailedAttempt.error, baseURL: mostUsefulFailedAttempt.baseURL, runsLocally: runsLocally))
    }

    private static func httpStatusCode(of error: Error) -> Int? {
        guard let providerError = error as? LanguageModelProviderError,
              case let .httpError(statusCode, _) = providerError else { return nil }
        return statusCode
    }

    private static func isRejectedKey(_ error: Error) -> Bool {
        httpStatusCode(of: error) == 401 || httpStatusCode(of: error) == 403
    }

    private static func isNotFound(_ error: Error) -> Bool {
        httpStatusCode(of: error) == 404
    }
}
