//
//  ServiceAccountTests.swift
//  elfhubTests
//
//  Settings › Accounts: a key is saved once per service and every layer
//  that service powers uses it; keys older builds saved in several places
//  become one account; removing an account removes the key everywhere.
//  Every store here keeps keys in memory, so the user's Keychain is never
//  touched.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ServiceAccountTests {

    private func makeIsolatedStore() -> (store: ServiceAccountStore, secretStorage: InMemoryServiceAccountSecretStorage) {
        let suiteName = "elfhub.tests.service-accounts.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        userDefaults.removePersistentDomain(forName: suiteName)
        let secretStorage = InMemoryServiceAccountSecretStorage()
        return (ServiceAccountStore(userDefaults: userDefaults, secretStorage: secretStorage), secretStorage)
    }

    private let openAIKind = ServiceAccountKind(provider: .openAI)
    private let openRouterKind = ServiceAccountKind(provider: .openRouter)

    // MARK: - Importing keys saved before accounts

    @Test func oneOpenAIKeyUsedForAModelWhisperAndAVoiceBecomesOneAccount() {
        let (store, _) = makeIsolatedStore()
        let modelIdentifier = UUID()
        let accountIdentifierByUse = store.importLegacyKeys([
            ServiceAccountLegacyKeyItem(legacyKeychainAccountName: "provider-key-\(modelIdentifier)", key: "sk-openai-1234", kind: openAIKind, use: .languageModel(configurationIdentifier: modelIdentifier)),
            ServiceAccountLegacyKeyItem(legacyKeychainAccountName: "service-key-openai-transcription", key: "sk-openai-1234", kind: openAIKind, use: .slot(.whisperTranscription)),
            ServiceAccountLegacyKeyItem(legacyKeychainAccountName: "service-key-openai-speech", key: " sk-openai-1234 ", kind: openAIKind, use: .slot(.openAICompatibleVoice)),
        ])
        #expect(store.accounts.count == 1)
        let openAIAccount = store.accounts[0]
        #expect(openAIAccount.name == "OpenAI")
        #expect(Set(accountIdentifierByUse.values) == [openAIAccount.id])
        #expect(openAIAccount.legacyKeychainAccountNames.count == 3)
        #expect(store.key(for: openAIAccount) == "sk-openai-1234")
        #expect(store.isSetUp(.whisperTranscription) && store.isSetUp(.openAICompatibleVoice))
    }

    @Test func twoDifferentOpenRouterKeysBecomeTwoNumberedAccounts() {
        let (store, _) = makeIsolatedStore()
        store.importLegacyKeys([
            ServiceAccountLegacyKeyItem(legacyKeychainAccountName: "provider-key-a", key: "sk-or-work", kind: openRouterKind, use: .languageModel(configurationIdentifier: UUID())),
            ServiceAccountLegacyKeyItem(legacyKeychainAccountName: "provider-key-b", key: "sk-or-home", kind: openRouterKind, use: .languageModel(configurationIdentifier: UUID())),
        ])
        #expect(store.accounts.map(\.name) == ["OpenRouter", "OpenRouter 2"])
    }

    @Test func importingAgainSkipsWhatWasImportedAndDoesntBringBackARemovedRow() {
        let (store, _) = makeIsolatedStore()
        let elevenLabsItem = ServiceAccountLegacyKeyItem(
            legacyKeychainAccountName: "service-key-elevenlabs",
            key: "xi-key-abcdefgh",
            kind: ServiceAccountKind(provider: .elevenLabs),
            use: .slot(.elevenLabsVoice)
        )
        store.importLegacyKeys([elevenLabsItem])
        store.clearSetUp(.elevenLabsVoice)
        let secondImport = store.importLegacyKeys([elevenLabsItem])
        #expect(secondImport.isEmpty)
        #expect(store.accounts.count == 1)
        #expect(!store.isSetUp(.elevenLabsVoice), "a voice the user removed stays removed")
    }

    @Test func legacyItemsAreCollectedWithTheirServiceAndCustomEndpointsByHost() {
        let openAIModel = LanguageModelProviderCatalog.preset(withIdentifier: "openai")!.makeConfiguration()
        var customEndpointModel = LanguageModelProviderCatalog.customOpenAICompatibleConfiguration()
        customEndpointModel.baseURL = "https://llm.example.com/v1"
        let localOllamaModel = ProviderConfiguration.localServer(.ollama)
        let savedSecrets = [
            KeychainSecretStore.account(forProviderID: openAIModel.id): "sk-openai",
            KeychainSecretStore.account(forProviderID: customEndpointModel.id): "sk-custom",
            WebSearchSettings.keychainAccountName(for: .brave): "brave-key",
        ]
        let legacyKeyItems = ServiceAccountMigration.collectLegacyKeyItems(
            languageModelConfigurations: [openAIModel, customEndpointModel, localOllamaModel],
            readSecret: { savedSecrets[$0] }
        )
        #expect(legacyKeyItems.count == 3)
        #expect(legacyKeyItems.first { $0.use == .languageModel(configurationIdentifier: openAIModel.id) }?.kind == openAIKind)
        #expect(legacyKeyItems.first { $0.use == .languageModel(configurationIdentifier: customEndpointModel.id) }?.kind
                == ServiceAccountKind(provider: .customEndpoint, customHost: "llm.example.com"))
        #expect(legacyKeyItems.first { $0.use == .slot(.webSearch(.brave)) }?.kind == ServiceAccountKind(provider: .brave))
    }

    // MARK: - Keys

    @Test func replacingAKeyUpdatesOlderBuildsCopiesAndRemovingDeletesThem() {
        let (store, secretStorage) = makeIsolatedStore()
        store.importLegacyKeys([
            ServiceAccountLegacyKeyItem(legacyKeychainAccountName: "service-key-assemblyai", key: "aai-old-key", kind: ServiceAccountKind(provider: .assemblyAI), use: .slot(.assemblyAITranscription)),
        ])
        let assemblyAIAccount = store.accounts[0]
        store.replaceKey(ofAccountWithIdentifier: assemblyAIAccount.id, with: "aai-new-key")
        #expect(store.key(for: assemblyAIAccount) == "aai-new-key")
        #expect(secretStorage.secret(forKeychainAccount: "service-key-assemblyai") == "aai-new-key")

        store.removeAccount(withIdentifier: assemblyAIAccount.id)
        #expect(store.accounts.isEmpty)
        #expect(secretStorage.secretsByKeychainAccountName.isEmpty)
        #expect(store.key(for: .assemblyAITranscription) == nil)
    }

    @Test func addingTheSameKeyAgainReusesItsAccount() {
        let (store, _) = makeIsolatedStore()
        let firstAccount = store.addAccount(kind: openAIKind, key: "sk-same")
        let secondAccount = store.addAccount(kind: openAIKind, key: "sk-same ")
        #expect(firstAccount.id == secondAccount.id)
        let workAccount = store.addAccount(kind: openAIKind, key: "sk-work", name: "OpenAI · Work")
        #expect(workAccount.name == "OpenAI · Work")
        #expect(store.accounts(of: openAIKind).count == 2)
    }

    @Test func aUsePicksItsChosenAccountElseTheServicesFirstElseNone() {
        let (store, _) = makeIsolatedStore()
        #expect(store.resolvedAccount(for: openRouterKind, chosenAccountIdentifier: nil) == nil)
        let personalAccount = store.addAccount(kind: openRouterKind, key: "sk-or-personal")
        let workAccount = store.addAccount(kind: openRouterKind, key: "sk-or-work")
        #expect(store.resolvedAccount(for: openRouterKind, chosenAccountIdentifier: nil)?.id == personalAccount.id)
        #expect(store.resolvedAccount(for: openRouterKind, chosenAccountIdentifier: workAccount.id)?.id == workAccount.id)
        store.removeAccount(withIdentifier: workAccount.id)
        #expect(store.resolvedAccount(for: openRouterKind, chosenAccountIdentifier: workAccount.id)?.id == personalAccount.id,
                "a removed choice falls back to the service's other key")
        #expect(store.resolvedAccount(for: openAIKind, chosenAccountIdentifier: personalAccount.id) == nil,
                "a key is never used for another service")
    }

    @Test func aModelUsesItsServicesKeyWithoutPastingIt() {
        let (store, _) = makeIsolatedStore()
        let gptModel = LanguageModelProviderCatalog.preset(withIdentifier: "openai")!.makeConfiguration()
        #expect(store.key(forLanguageModel: gptModel) == nil)
        store.addAccount(kind: openAIKind, key: "sk-saved-once")
        #expect(store.key(forLanguageModel: gptModel) == "sk-saved-once")
        #expect(store.key(forLanguageModel: ProviderConfiguration.localServer(.ollama)) == nil, "models on this Mac need no key")
    }

    @Test func usagesListTheModelsAndTheUsesSetUp() {
        let (store, _) = makeIsolatedStore()
        let openAIAccount = store.addAccount(kind: openAIKind, key: "sk-openai-usages")
        var gptModel = LanguageModelProviderCatalog.preset(withIdentifier: "openai")!.makeConfiguration()
        gptModel.model = "gpt-5"
        let claudeModel = LanguageModelProviderCatalog.preset(withIdentifier: "anthropic")!.makeConfiguration()
        #expect(store.usages(of: openAIAccount, languageModelConfigurations: [gptModel, claudeModel]) == ["gpt-5"])
        store.markSetUp(.elevenLabsVoice, accountIdentifier: nil)
        #expect(store.usages(of: openAIAccount, languageModelConfigurations: [gptModel]) == ["gpt-5"],
                "an ElevenLabs use never lists an OpenAI key")
    }

    @Test func theKindAModelTakesItsKeyFrom() {
        #expect(ServiceAccountKind.forLanguageModel(LanguageModelProviderCatalog.preset(withIdentifier: "anthropic")!.makeConfiguration()) == ServiceAccountKind(provider: .anthropic))
        #expect(ServiceAccountKind.forLanguageModel(ProviderConfiguration.localServer(.ollama)) == nil)
        #expect(ServiceAccountKind.forLanguageModel(ProviderConfiguration.chatGPTPlan(model: "gpt-5")) == nil)
        var customGroqEndpoint = LanguageModelProviderCatalog.customOpenAICompatibleConfiguration()
        customGroqEndpoint.baseURL = "https://api.groq.com/openai/v1"
        #expect(ServiceAccountKind.forLanguageModel(customGroqEndpoint) == ServiceAccountKind(provider: .groq),
                "a custom endpoint on a known service uses that service's key")
    }

    @Test func eachServiceSaysWhatItsKeyPowers() {
        #expect(ServiceAccountProvider.openAI.capabilities == [.languageModel, .speechToText, .textToSpeech])
        #expect(ServiceAccountProvider.elevenLabs.capabilities == [.speechToText, .textToSpeech])
        #expect(ServiceAccountProvider.groq.capabilities == [.languageModel, .speechToText])
        #expect(ServiceAccountProvider.brave.capabilities == [.webSearch])
        #expect(AccountAddGroup.models.providers.contains(.openAI))
        #expect(AccountAddGroup.speechAndVoice.providers.contains(.openAI))
        #expect(AccountAddGroup.speechAndVoice.providers.contains(.elevenLabs))
        #expect(!AccountAddGroup.models.providers.contains(.elevenLabs))
        #expect(AccountAddGroup.webSearch.providers == [.firecrawl, .brave, .tavily, .exa])
    }

    @Test func aKeysEndingTellsAccountsApartWithoutShowingTheKey() {
        #expect(ServiceAccountResolver.keyEnding("sk-proj-abcdefgh1234") == "…1234")
        #expect(ServiceAccountResolver.keyEnding("short") == "…")
    }

    // MARK: - Removing a key that's in use

    @Test func speechRecognitionAndTheVoiceGoBackToApplesWhenTheirKeyIsRemoved() {
        let (store, _) = makeIsolatedStore()
        #expect(ServiceAccountRemovalFallback.transcriptionChoice(activeChoice: .assemblyAI, serviceAccountStore: store) == .appleOnDevice)
        #expect(ServiceAccountRemovalFallback.transcriptionChoice(activeChoice: .elevenLabsScribe, serviceAccountStore: store) == .appleOnDevice)
        #expect(ServiceAccountRemovalFallback.transcriptionChoice(activeChoice: .appleOnDevice, serviceAccountStore: store) == nil)
        #expect(ServiceAccountRemovalFallback.speechOutputMode(activeMode: .elevenLabs, serviceAccountStore: store) == .system)
        store.addAccount(kind: ServiceAccountKind(provider: .elevenLabs), key: "xi-still-here")
        #expect(ServiceAccountRemovalFallback.speechOutputMode(activeMode: .elevenLabs, serviceAccountStore: store) == nil,
                "another ElevenLabs key keeps the voice")
        #expect(ServiceAccountRemovalFallback.transcriptionChoice(activeChoice: .elevenLabsScribe, serviceAccountStore: store) == nil)
    }

    // MARK: - Saved models

    @Test func modelsSavedBeforeAccountsStillLoadAndRememberTheirKey() throws {
        let gptModel = LanguageModelProviderCatalog.preset(withIdentifier: "openai")!.makeConfiguration()
        var encodedModel = try JSONSerialization.jsonObject(with: JSONEncoder().encode(gptModel)) as! [String: Any]
        encodedModel.removeValue(forKey: "accountIdentifier")
        let decodedOldModel = try JSONDecoder().decode(ProviderConfiguration.self, from: JSONSerialization.data(withJSONObject: encodedModel))
        #expect(decodedOldModel.accountIdentifier == nil)

        var modelWithAccount = gptModel
        modelWithAccount.accountIdentifier = UUID()
        let roundTrippedModel = try JSONDecoder().decode(ProviderConfiguration.self, from: JSONEncoder().encode(modelWithAccount))
        #expect(roundTrippedModel.accountIdentifier == modelWithAccount.accountIdentifier)
    }

    @Test func savingAModelWithAKeySavesTheAccountAndRemovingTheModelKeepsIt() {
        let providerConfigurationStore = ProviderConfigurationStore()
        var mistralModel = LanguageModelProviderCatalog.preset(withIdentifier: "mistral")!.makeConfiguration()
        mistralModel.model = "mistral-test-\(UUID().uuidString.prefix(6))"
        let keyForThisTest = "mistral-key-\(UUID().uuidString)"
        providerConfigurationStore.upsert(mistralModel, apiKey: keyForThisTest)
        let savedModel = providerConfigurationStore.configurations.first { $0.id == mistralModel.id }
        #expect(savedModel?.accountIdentifier != nil)
        #expect(savedModel.map(providerConfigurationStore.isReady) == true)

        providerConfigurationStore.delete(id: mistralModel.id)
        let mistralAccount = ServiceAccountStore.shared.accounts.first { ServiceAccountStore.shared.key(for: $0) == keyForThisTest }
        #expect(mistralAccount != nil, "the key stays in Accounts for other models")
        if let mistralAccount {
            ServiceAccountStore.shared.removeAccount(withIdentifier: mistralAccount.id)
        }
    }
}
