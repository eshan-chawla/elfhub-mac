//
//  AddLanguageModelDraftTests.swift
//  elfhubTests
//
//  The "Add a model" sheet's state: what each step starts with, how a typed
//  address becomes a configuration, and when the user may continue or save.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct AddLanguageModelDraftTests {
    private func preset(_ presetIdentifier: String) -> LanguageModelProviderPreset {
        LanguageModelProviderCatalog.preset(withIdentifier: presetIdentifier)!
    }

    @Test func aCustomAddressIsCleanedNamedAndGivenItsFormat() {
        var draft = AddLanguageModelDraft.addingCustomAddress(typedAddress: " api.example.com/v1/chat/completions ")
        #expect(draft.step == .connect && draft.isCustomAddress)
        #expect(draft.canContinueFromConnect, "the cleaned address has a host")
        #expect(draft.configuration.baseURL == "https://api.example.com/v1")
        #expect(draft.configuration.displayName == "api.example.com")
        #expect(draft.configuration.kind == .openAICompatible)
        #expect(!draft.configuration.supportsVision && draft.configuration.supportsToolCalling)

        let anthropicProxy = AddLanguageModelDraft.addingCustomAddress(typedAddress: "https://api.anthropic.com/v1/messages")
        #expect(anthropicProxy.configuration.kind == .anthropic)
        #expect(anthropicProxy.configuration.baseURL == "https://api.anthropic.com")
    }

    @Test func continueNeedsAnAddressWithAHost() {
        #expect(!AddLanguageModelDraft.addingCustomAddress(typedAddress: "").canContinueFromConnect)
        #expect(AddLanguageModelDraft.addingCustomAddress(typedAddress: "localhost:1234").canContinueFromConnect)
        #expect(AddLanguageModelDraft.adding(preset("groq")).canContinueFromConnect)
    }

    @Test func aBareHostListsAtV1AndKeepsTheAddressThatWorked() {
        var draft = AddLanguageModelDraft.addingCustomAddress(typedAddress: "https://api.x.ai")
        draft.applyAddressInput()
        #expect(draft.listingBaseURLCandidates == ["https://api.x.ai", "https://api.x.ai/v1"])
        draft.applyDetectedModels(["grok-4.7", "whisper-1"], workingBaseURL: "https://api.x.ai/v1")
        #expect(draft.configuration.baseURL == "https://api.x.ai/v1")
        #expect(draft.step == .pickModel)
        #expect(draft.detectedModelIdentifiers == ["grok-4.7"])
        #expect(draft.configuration.model == "", "a model is never picked for the user")
    }

    @Test func aListedModelAlreadyChosenIsKept() {
        let existingConfiguration = ProviderConfiguration(
            kind: .openAICompatible, displayName: "Groq", baseURL: "https://api.groq.com/openai/v1",
            model: "llama-3.3-70b-versatile", supportsVision: false, presetIdentifier: "groq")
        var draft = AddLanguageModelDraft.editing(existingConfiguration)
        draft.applyDetectedModels(["llama-3.3-70b-versatile", "other"], workingBaseURL: existingConfiguration.baseURL)
        #expect(draft.configuration.model == "llama-3.3-70b-versatile")
        draft.applyDetectedModels(["other"], workingBaseURL: existingConfiguration.baseURL)
        #expect(draft.configuration.model == "llama-3.3-70b-versatile", "a typed id is respected")
    }

    @Test func aPastedKnownAddressOpensItsProvider() {
        let groqDraft = AddLanguageModelDraft.forPastedAddress("https://api.groq.com/openai/v1")
        #expect(groqDraft.configuration.presetIdentifier == "groq")
        #expect(!groqDraft.isCustomAddress)
        let customDraft = AddLanguageModelDraft.forPastedAddress("https://llm.mycompany.dev/v1")
        #expect(customDraft.isCustomAddress)
        #expect(customDraft.addressInput == "https://llm.mycompany.dev/v1")
    }

    @Test func theCheckSetsCapabilitiesUnlessTheUserDid() {
        var draft = AddLanguageModelDraft.addingCustomAddress(typedAddress: "https://gw.example.com/v1")
        draft.applyCapabilityCheckResult(ModelCapabilityCheckResult(usesTools: false, seesImages: true))
        #expect(!draft.configuration.supportsToolCalling && draft.configuration.supportsVision)

        var userSetDraft = AddLanguageModelDraft.addingCustomAddress(typedAddress: "https://gw.example.com/v1")
        userSetDraft.hasUserSetCapabilities = true
        userSetDraft.applyCapabilityCheckResult(ModelCapabilityCheckResult(usesTools: false, seesImages: true))
        #expect(userSetDraft.configuration.supportsToolCalling && !userSetDraft.configuration.supportsVision)
    }

    @Test func canSaveNeedsAModelAndAnAddress() {
        var draft = AddLanguageModelDraft.addingCustomAddress(typedAddress: "https://gw.example.com/v1")
        draft.applyAddressInput()
        #expect(!draft.canSave)
        draft.configuration.model = "x"
        #expect(draft.canSave)
    }

    @Test func editingWithoutChangingModelOrAddressSkipsTheCheck() {
        let existingConfiguration = ProviderConfiguration(
            kind: .openAICompatible, displayName: "Gateway", baseURL: "https://gw.example.com/v1",
            model: "m1", supportsVision: false)
        var editingDraft = AddLanguageModelDraft.editing(existingConfiguration)
        #expect(!editingDraft.needsCapabilityCheckOnSave)
        editingDraft.configuration.model = "m2"
        #expect(editingDraft.needsCapabilityCheckOnSave)

        var addingDraft = AddLanguageModelDraft.addingCustomAddress(typedAddress: "https://gw.example.com/v1")
        addingDraft.applyAddressInput()
        addingDraft.configuration.model = "m1"
        #expect(addingDraft.needsCapabilityCheckOnSave)

        var anthropicDraft = AddLanguageModelDraft.adding(preset("anthropic"))
        anthropicDraft.configuration.model = "claude-x"
        #expect(!anthropicDraft.needsCapabilityCheckOnSave)
    }

    @Test func namingTheModelStopsTheAutomaticName() {
        var draft = AddLanguageModelDraft.addingCustomAddress(typedAddress: "https://one.example.com/v1")
        draft.hasUserNamedModel = true
        draft.configuration.displayName = "Work gateway"
        draft.addressInput = "https://two.example.com/v1"
        draft.applyAddressInput()
        #expect(draft.configuration.displayName == "Work gateway")
        #expect(draft.configuration.baseURL == "https://two.example.com/v1")
    }

    @Test func localPresetsTakeTheirAddressFromTheInput() {
        var draft = AddLanguageModelDraft.adding(preset("ollama"))
        #expect(draft.addressInput == preset("ollama").baseURL && !draft.isCustomAddress)
        draft.addressInput = "192.168.1.20:11434"
        draft.applyAddressInput()
        #expect(draft.configuration.baseURL == "http://192.168.1.20:11434")
        #expect(draft.configuration.presetIdentifier == "ollama")
    }

    @Test func skippingTheListMovesToTypingTheModel() {
        var draft = AddLanguageModelDraft.adding(preset("groq"))
        draft.skipToTypingModelIdentifier()
        #expect(draft.step == .pickModel && draft.detectedModelIdentifiers.isEmpty)
    }

    private func existingGatewayConfiguration() -> ProviderConfiguration {
        ProviderConfiguration(
            kind: .openAICompatible, displayName: "Gateway", baseURL: "https://gw.example.com/v1",
            model: "m1", supportsVision: true, supportsToolCalling: true)
    }

    @Test func aChangedModelIsCheckedAgainAndTheCheckDecidesCapabilities() {
        var draft = AddLanguageModelDraft.editing(existingGatewayConfiguration())
        draft.configuration.model = "m2"
        draft.applyCapabilityCheckResult(ModelCapabilityCheckResult(usesTools: false, seesImages: false))
        #expect(!draft.configuration.supportsToolCalling && !draft.configuration.supportsVision)
    }

    @Test func capabilitiesTheUserToggledSurviveTheCheck() {
        var draft = AddLanguageModelDraft.editing(existingGatewayConfiguration())
        draft.configuration.model = "m2"
        draft.hasUserSetCapabilities = true
        draft.applyCapabilityCheckResult(ModelCapabilityCheckResult(usesTools: false, seesImages: false))
        #expect(draft.configuration.supportsToolCalling && draft.configuration.supportsVision)
    }

    @Test func anUnchangedSavedModelIsNotChecked() {
        #expect(!AddLanguageModelDraft.editing(existingGatewayConfiguration()).needsCapabilityCheckOnSave)
    }

    @Test func claudeAndGeminiAddressesSeeImagesAndTheCustomDefaultsReturn() {
        var draft = AddLanguageModelDraft.addingCustomAddress(typedAddress: "https://api.anthropic.com")
        #expect(draft.configuration.kind == .anthropic)
        #expect(draft.configuration.supportsVision && draft.configuration.supportsToolCalling)
        draft.addressInput = "https://gw.example.com/v1"
        draft.applyAddressInput()
        #expect(draft.configuration.kind == .openAICompatible)
        #expect(!draft.configuration.supportsVision && draft.configuration.supportsToolCalling)
        #expect(draft.configuration.coordinateConvention == LanguageModelProviderKind.openAICompatible.defaultCoordinateConvention)

        var userSetDraft = AddLanguageModelDraft.addingCustomAddress(typedAddress: "https://gw.example.com/v1")
        userSetDraft.hasUserSetCapabilities = true
        userSetDraft.addressInput = "https://api.anthropic.com"
        userSetDraft.applyAddressInput()
        #expect(userSetDraft.configuration.kind == .anthropic)
        #expect(!userSetDraft.configuration.supportsVision)
    }

    @Test func aGeminiAddressIsRecognised() {
        let draft = AddLanguageModelDraft.addingCustomAddress(typedAddress: "https://generativelanguage.googleapis.com/v1beta")
        #expect(draft.configuration.kind == .gemini && draft.configuration.supportsVision)
    }

    @Test func editingStartsAtPickingTheModel() {
        let customDraft = AddLanguageModelDraft.editing(existingGatewayConfiguration())
        #expect(customDraft.step == .pickModel)
        #expect(customDraft.addressInput == "https://gw.example.com/v1")
        #expect(customDraft.isCustomAddress && customDraft.hasUserNamedModel && customDraft.isEditingExisting)
        let presetDraft = AddLanguageModelDraft.editing(preset("groq").makeConfiguration())
        #expect(!presetDraft.isCustomAddress)
    }

    @Test func aLocalPresetStartsAtItsOwnAddress() {
        let draft = AddLanguageModelDraft.adding(preset(LocalModelServerPreset.lmStudio.rawValue))
        #expect(!draft.isCustomAddress)
        #expect(draft.addressInput == preset(LocalModelServerPreset.lmStudio.rawValue).baseURL)
    }

    @Test func theNameFollowsTheHostUntilTheUserNamesIt() {
        var draft = AddLanguageModelDraft.addingCustomAddress(typedAddress: "https://a.example.com/v1")
        #expect(draft.configuration.displayName == "a.example.com")
        draft.addressInput = "https://b.example.com/v1"
        draft.applyAddressInput()
        #expect(draft.configuration.displayName == "b.example.com")
    }
}
