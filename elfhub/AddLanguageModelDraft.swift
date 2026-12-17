//
//  AddLanguageModelDraft.swift
//  elfhub
//
//  The state of the "Add a model" sheet (Choose → Connect → Pick a model) as
//  a plain value, so every step of the flow can be tested without a view.
//  The sheet only renders this and calls its mutating functions.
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
    var addressInput: String
    var keyInput: String
    var detectedModelIdentifiers: [String]
    /// Once the user flips "uses tools" or "sees your screen" themselves, the
    /// address and the capability check stop overriding them.
    var hasUserSetCapabilities: Bool
    /// Once the user names the model, the name stops following the address's host.
    var hasUserNamedModel: Bool
    let isEditingExisting: Bool
    let originalConfiguration: ProviderConfiguration?

    // MARK: Starting points

    static func choosing() -> AddLanguageModelDraft {
        AddLanguageModelDraft(
            step: .choose,
            configuration: LanguageModelProviderCatalog.customOpenAICompatibleConfiguration(),
            isCustomAddress: true,
            addressInput: "",
            keyInput: "",
            detectedModelIdentifiers: [],
            hasUserSetCapabilities: false,
            hasUserNamedModel: false,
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
        // A server on this Mac may be reached at another address, so that one is editable.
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
        AddLanguageModelDraft(
            step: .pickModel,
            configuration: configuration,
            isCustomAddress: configuration.presetIdentifier == nil,
            addressInput: configuration.baseURL,
            keyInput: "",
            detectedModelIdentifiers: [],
            // False on purpose: the saved toggles described the old model, so once the user changes
            // the model or address the capability check on save re-decides tools and sees-screen
            // (unless they flip a toggle themselves first). The saved name is the user's, so the
            // address never renames it.
            hasUserSetCapabilities: false,
            hasUserNamedModel: true,
            isEditingExisting: true,
            originalConfiguration: configuration
        )
    }

    // MARK: Connect step

    private var connectedPreset: LanguageModelProviderPreset? {
        guard !isCustomAddress else { return nil }
        return LanguageModelProviderCatalog.preset(withIdentifier: configuration.presetIdentifier)
    }

    /// Cloud providers have a fixed address; everything else uses what was typed.
    private var usesTypedAddress: Bool {
        connectedPreset?.category != .cloudAPI
    }

    private var cleanedAddress: String {
        if isCustomAddress {
            let guessedKind = ModelEndpointAddress.likelyKind(
                forNormalizedAddress: ModelEndpointAddress.normalized(addressInput, kind: .openAICompatible))
            return ModelEndpointAddress.normalized(addressInput, kind: guessedKind)
        }
        return ModelEndpointAddress.normalized(addressInput, kind: configuration.kind)
    }

    /// Turns what is typed into the configuration's address, format and name.
    mutating func applyAddressInput() {
        guard usesTypedAddress else { return }
        let cleanedAddress = self.cleanedAddress

        if isCustomAddress {
            let likelyKind = ModelEndpointAddress.likelyKind(forNormalizedAddress: cleanedAddress)
            if likelyKind != configuration.kind {
                configuration.kind = likelyKind
                if !hasUserSetCapabilities {
                    // Claude and Gemini are known to call tools and see images, and the capability check
                    // never runs for them; an unknown endpoint starts text-only with tools on.
                    let isKnownImageSeeingKind = likelyKind != .openAICompatible
                    configuration.supportsToolCalling = isKnownImageSeeingKind ? likelyKind.defaultSupportsToolCalling : true
                    configuration.supportsVision = isKnownImageSeeingKind
                    configuration.coordinateConvention = likelyKind.defaultCoordinateConvention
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
        if connectedPreset?.category == .cloudAPI {
            return configuration.baseURL.isEmpty ? [] : [configuration.baseURL]
        }
        return ModelEndpointAddress.candidateBaseURLs(forNormalizedAddress: cleanedAddress, kind: configuration.kind)
    }

    var canContinueFromConnect: Bool {
        if connectedPreset?.category == .cloudAPI { return true }
        return ModelEndpointAddress.host(of: cleanedAddress) != nil
    }

    // MARK: Pick a model step

    /// Keeps the address that answered, lists only chat models, and never
    /// picks one for the user (a typed or saved model id is respected).
    mutating func applyDetectedModels(_ modelIdentifiers: [String], workingBaseURL: String) {
        configuration.baseURL = workingBaseURL
        if usesTypedAddress { addressInput = workingBaseURL }
        detectedModelIdentifiers = ChatModelListFilter.chatModels(from: modelIdentifiers)
        step = .pickModel
    }

    mutating func skipToTypingModelIdentifier() {
        detectedModelIdentifiers = []
        step = .pickModel
    }

    mutating func applyCapabilityCheckResult(_ result: ModelCapabilityCheckResult) {
        guard !hasUserSetCapabilities else { return }
        configuration.supportsToolCalling = result.usesTools
        configuration.supportsVision = result.seesImages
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
