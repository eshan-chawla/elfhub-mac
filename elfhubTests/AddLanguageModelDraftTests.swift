//
//  AddLanguageModelDraftTests.swift
//  elfhubTests
//
//  The "Add a model" sheet's state: what each step starts with, how a typed
//  address becomes a configuration, when the user may continue or save,
//  which key field shows and which key is sent, and what Continue's model
//  lists add up to.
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

    // MARK: - A chosen API format sticks

    private func savedClaudeFormatProxy() -> ProviderConfiguration {
        ProviderConfiguration(
            kind: .anthropic, displayName: "Work proxy", baseURL: "https://claude-proxy.corp.com",
            model: "claude-opus-5-5", supportsVision: true, coordinateConvention: .imagePixels, supportsToolCalling: true)
    }

    @Test func aSavedClaudeFormatProxyKeepsItsFormatWhenItsAddressIsReadAgain() {
        var draft = AddLanguageModelDraft.editing(savedClaudeFormatProxy())
        #expect(draft.hasUserChosenAPIFormat)
        // Pencil → Change → Continue, to rotate the key.
        draft.step = .connect
        draft.applyAddressInput()
        #expect(draft.configuration.kind == .anthropic)
        #expect(draft.configuration.supportsVision && draft.configuration.supportsToolCalling)
        #expect(draft.configuration.baseURL == "https://claude-proxy.corp.com")

        draft.addressInput = "https://claude-proxy.corp.com/v1/messages"
        draft.applyAddressInput()
        #expect(draft.configuration.kind == .anthropic)
        #expect(draft.configuration.baseURL == "https://claude-proxy.corp.com", "read in the chosen format: no /v1/messages")
    }

    @Test func aHandPickedFormatSurvivesAnAddressEdit() {
        var draft = AddLanguageModelDraft.addingCustomAddress(typedAddress: "http://localhost:4000")
        #expect(draft.configuration.kind == .openAICompatible && !draft.hasUserChosenAPIFormat)
        draft.applyDetectedModels([], workingBaseURL: "http://localhost:4000/v1")
        draft.chooseAPIFormat(.anthropic)
        #expect(draft.hasUserChosenAPIFormat)
        #expect(draft.configuration.kind == .anthropic)
        #expect(draft.configuration.baseURL == "http://localhost:4000", "Claude's base has no /v1")
        #expect(draft.configuration.supportsVision && draft.configuration.supportsToolCalling)

        draft.addressInput = "http://localhost:4001"
        draft.applyAddressInput()
        #expect(draft.configuration.kind == .anthropic)
        #expect(draft.configuration.baseURL == "http://localhost:4001")
        #expect(draft.configuration.supportsVision, "a chosen format's capabilities aren't reset by the address")
    }

    @Test func aGuessedFormatStillFollowsTheAddressUntilOneIsPicked() {
        var draft = AddLanguageModelDraft.addingCustomAddress(typedAddress: "https://gw.example.com/v1")
        draft.addressInput = "https://api.anthropic.com"
        draft.applyAddressInput()
        #expect(draft.configuration.kind == .anthropic)
        draft.chooseAPIFormat(.openAICompatible)
        draft.addressInput = "https://api.anthropic.com/v1"
        draft.applyAddressInput()
        #expect(draft.configuration.kind == .openAICompatible, "picked, so no longer guessed from the host")
    }

    // MARK: - Which key field shows, and which key is sent

    @Test func aClaudeFormatProxyOnThisMacCanBeGivenItsKeyOnTheModelStep() {
        var draft = AddLanguageModelDraft.addingCustomAddress(typedAddress: "http://localhost:4000")
        #expect(!draft.showsKeyField, "an OpenAI-compatible server on this Mac takes no key")
        #expect(!draft.showsKeyFieldOnPickModelStep(hasSavedKey: false))
        draft.skipToTypingModelIdentifier()
        draft.chooseAPIFormat(.anthropic)

        #expect(draft.showsKeyField)
        #expect(draft.showsKeyFieldOnPickModelStep(hasSavedKey: false))
        #expect(!draft.showsKeyFieldOnPickModelStep(hasSavedKey: true), "a saved key resolves, so no field")
        draft.enterKeyOnPickModelStep("sk-ant-proxy-key-0123456789")
        #expect(draft.showsKeyFieldOnPickModelStep(hasSavedKey: false), "the field stays while the user types")
        #expect(draft.keyToSave == "sk-ant-proxy-key-0123456789")
        #expect(draft.keyForRequests(savedKey: nil) == "sk-ant-proxy-key-0123456789")
        #expect(draft.keyAccountKind == ServiceAccountKind(provider: .customEndpoint, customHost: "localhost"))

        // Back on Connect and Continue again: the format and the key field stay.
        draft.step = .connect
        draft.applyAddressInput()
        #expect(draft.configuration.kind == .anthropic && draft.showsKeyField)
    }

    @Test func aKeyTypedOnConnectDoesNotRepeatOnTheModelStep() {
        var draft = AddLanguageModelDraft.adding(preset("openrouter"), prefilledKey: "sk-or-v1-abcdefghijklmnopqrstuvwx")
        draft.applyDetectedModels(["x-ai/grok-4.7"], workingBaseURL: draft.configuration.baseURL)
        #expect(!draft.showsKeyFieldOnPickModelStep(hasSavedKey: false))

        var keylessDraft = AddLanguageModelDraft.adding(preset("openrouter"))
        keylessDraft.skipToTypingModelIdentifier()
        #expect(keylessDraft.showsKeyFieldOnPickModelStep(hasSavedKey: false), "a model that needs a key can get one")
    }

    @Test func aServerOnThisMacIsSentNoKeyAndOneOnTheNetworkMayTakeOne() {
        let onThisMac = AddLanguageModelDraft.addingCustomAddress(typedAddress: "localhost:1234/v1", prefilledKey: "typed")
        #expect(!onThisMac.showsKeyField)
        #expect(onThisMac.keyForRequests(savedKey: "saved") == nil)
        #expect(onThisMac.keyToSave == "")

        var onTheNetwork = AddLanguageModelDraft.addingCustomAddress(typedAddress: "192.168.1.20:1234/v1")
        #expect(onTheNetwork.showsKeyField && onTheNetwork.isKeyOptional && onTheNetwork.showsOptionalKeyCaption)
        #expect(onTheNetwork.keyForRequests(savedKey: "saved-lan-key") == "saved-lan-key")
        onTheNetwork.keyInput = " typed-lan-key "
        #expect(onTheNetwork.keyForRequests(savedKey: "saved-lan-key") == "typed-lan-key")
        #expect(!onTheNetwork.showsKeyFieldOnPickModelStep(hasSavedKey: false), "optional, so never needed there")

        let inTheCloud = AddLanguageModelDraft.addingCustomAddress(typedAddress: "https://gw.example.com/v1")
        #expect(inTheCloud.showsKeyField && !inTheCloud.isKeyOptional)
        #expect(!inTheCloud.showsOptionalKeyCaption, "a key it needs is never called optional")
    }

    @Test func theKeyFieldSaysWhatATypedKeyIs() {
        var draft = AddLanguageModelDraft.addingCustomAddress(typedAddress: "https://api.x.ai/v1")
        draft.keyInput = "crsr_abcdefghijklmnopqrstuvwxyz0123"
        #expect(draft.typedKeyNotice?.contains("Grok Build") == true)
        #expect(draft.typedKeyNotice?.contains("crsr_") == false, "the key is never shown")
        draft.keyInput = "sk-or-v1-abcdefghijklmnopqrstuvwx"
        #expect(draft.typedKeyNotice == "This looks like an OpenRouter key.")
        draft.keyInput = "xai-abcdefghijklmnopqrstuvwxyz0123"
        #expect(draft.typedKeyNotice == nil)
    }

    // MARK: - A cloud provider moved to another address

    @Test func aCloudProviderThroughAProxyShowsAndEditsItsAddress() {
        var proxiedOpenRouter = preset("openrouter").makeConfiguration()
        proxiedOpenRouter.baseURL = "https://llm-proxy.corp.com/openrouter/v1"
        proxiedOpenRouter.model = "x-ai/grok-4.7"
        var draft = AddLanguageModelDraft.editing(proxiedOpenRouter)
        #expect(draft.showsAddressField)
        draft.addressInput = "https://llm-proxy2.corp.com/openrouter/v1"
        draft.applyAddressInput()
        #expect(draft.configuration.baseURL == "https://llm-proxy2.corp.com/openrouter/v1")
        #expect(draft.configuration.presetIdentifier == "openrouter")
        #expect(draft.listingBaseURLCandidates == ["https://llm-proxy2.corp.com/openrouter/v1"])

        #expect(!AddLanguageModelDraft.editing(preset("openrouter").makeConfiguration()).showsAddressField)
        #expect(!AddLanguageModelDraft.adding(preset("openrouter")).showsAddressField)
        #expect(AddLanguageModelDraft.adding(preset("ollama")).showsAddressField)
    }

    // MARK: - An inconclusive check

    @Test func anInconclusiveCapabilityKeepsItsValue() {
        var draft = AddLanguageModelDraft.editing(existingGatewayConfiguration())
        draft.configuration.model = "grok-4.7"
        draft.applyCapabilityCheckResult(ModelCapabilityCheckResult(usesTools: nil, seesImages: false))
        #expect(draft.configuration.supportsToolCalling, "cut off before it answered: kept")
        #expect(!draft.configuration.supportsVision)
    }

    // MARK: - What Continue's model lists add up to

    private func httpFailure(_ statusCode: Int, body: String = "") -> Error {
        LanguageModelProviderError.httpError(statusCode: statusCode, body: body)
    }

    @Test func theFirstListWithModelsWins() {
        let decision = AddLanguageModelListing.decision(
            for: [.failed(baseURL: "https://api.x.ai", error: httpFailure(404)),
                  .listed(baseURL: "https://api.x.ai/v1", modelIdentifiers: ["grok-4.7"])],
            fallbackBaseURL: "https://api.x.ai", runsLocally: false)
        #expect(decision == .showModels(modelIdentifiers: ["grok-4.7"], workingBaseURL: "https://api.x.ai/v1"))
    }

    @Test func aRejectedKeyBeatsAPageThatListedNothing() {
        let decision = AddLanguageModelListing.decision(
            for: [.listed(baseURL: "https://gw.example.com", modelIdentifiers: []),
                  .failed(baseURL: "https://gw.example.com/v1", error: httpFailure(401, body: "{\"error\":{\"message\":\"Invalid key\"}}"))],
            fallbackBaseURL: "https://gw.example.com", runsLocally: false)
        #expect(decision == .showProblem(message: "The key was rejected (HTTP 401): Invalid key"))
    }

    @Test func amongEmptyAnswersV1IsPreferred() {
        let decision = AddLanguageModelListing.decision(
            for: [.listed(baseURL: "https://gw.example.com", modelIdentifiers: []),
                  .listed(baseURL: "https://gw.example.com/v1", modelIdentifiers: [])],
            fallbackBaseURL: "https://gw.example.com", runsLocally: false)
        #expect(decision == .showModels(modelIdentifiers: [], workingBaseURL: "https://gw.example.com/v1"))

        let onlyBareHostAnswered = AddLanguageModelListing.decision(
            for: [.listed(baseURL: "https://gw.example.com", modelIdentifiers: []),
                  .failed(baseURL: "https://gw.example.com/v1", error: URLError(.timedOut))],
            fallbackBaseURL: "https://gw.example.com", runsLocally: false)
        #expect(onlyBareHostAnswered == .showModels(modelIdentifiers: [], workingBaseURL: "https://gw.example.com"))
    }

    @Test func withOnlyFailuresA404IsToldLast() {
        let decision = AddLanguageModelListing.decision(
            for: [.failed(baseURL: "http://localhost:1234", error: httpFailure(404)),
                  .failed(baseURL: "http://localhost:1234/v1", error: URLError(.cannotConnectToHost))],
            fallbackBaseURL: "http://localhost:1234", runsLocally: true)
        #expect(decision == .showProblem(message: "Couldn't reach the server at localhost:1234. Is it running?"))

        let onlyNotFound = AddLanguageModelListing.decision(
            for: [.failed(baseURL: "https://gw.example.com", error: httpFailure(404, body: "<html></html>"))],
            fallbackBaseURL: "https://gw.example.com", runsLocally: false)
        #expect(onlyNotFound == .showProblem(message: "Nothing answered at this address (HTTP 404). Check it — most end in /v1."))

        let nothingTried = AddLanguageModelListing.decision(for: [], fallbackBaseURL: "", runsLocally: false)
        #expect(nothingTried == .showProblem(message: "That address isn't valid. It should look like https://api.example.com/v1."))
    }
}
