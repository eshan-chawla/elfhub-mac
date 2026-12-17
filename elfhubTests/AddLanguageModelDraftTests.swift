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
        draft.applyAddressInput()
        #expect(draft.configuration.baseURL == "https://api.example.com/v1")
        #expect(draft.configuration.displayName == "api.example.com")
        #expect(draft.configuration.kind == .openAICompatible)
        #expect(!draft.configuration.supportsVision && draft.configuration.supportsToolCalling)

        var anthropicProxy = AddLanguageModelDraft.addingCustomAddress(typedAddress: "https://api.anthropic.com/v1/messages")
        anthropicProxy.applyAddressInput()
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
}
