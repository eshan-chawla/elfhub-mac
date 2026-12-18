//
//  ServiceAccountTests.swift
//  elfhubTests
//
//  Settings › Providers and keys: a key is saved once per service and every layer
//  that service powers uses it; keys older builds saved in several places
//  become one account; removing an account removes the key everywhere.
//  Every store here keeps keys in memory, so the user's Keychain is never
//  touched.
//

import Combine
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ServiceAccountTests {

    private func makeIsolatedStore() -> (store: ServiceAccountStore, secretStorage: InMemoryServiceAccountSecretStorage) {
        let (store, secretStorage, _) = makeIsolatedStoreExposingDefaults()
        return (store, secretStorage)
    }

    /// The same isolated store, with its defaults so a test can pick the selected web search without touching the real selection.
    private func makeIsolatedStoreExposingDefaults() -> (store: ServiceAccountStore, secretStorage: InMemoryServiceAccountSecretStorage, userDefaults: UserDefaults) {
        let suiteName = "elfhub.tests.service-accounts.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        userDefaults.removePersistentDomain(forName: suiteName)
        let secretStorage = InMemoryServiceAccountSecretStorage()
        return (ServiceAccountStore(userDefaults: userDefaults, secretStorage: secretStorage), secretStorage, userDefaults)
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

    @Test func replacingAKeyUpdatesOlderBuildsCopiesAndRemovingDeletesThem() throws {
        let (store, secretStorage) = makeIsolatedStore()
        store.importLegacyKeys([
            ServiceAccountLegacyKeyItem(legacyKeychainAccountName: "service-key-assemblyai", key: "aai-old-key", kind: ServiceAccountKind(provider: .assemblyAI), use: .slot(.assemblyAITranscription)),
        ])
        let assemblyAIAccount = store.accounts[0]
        try store.replaceKey(ofAccountWithIdentifier: assemblyAIAccount.id, with: "aai-new-key")
        #expect(store.key(for: assemblyAIAccount) == "aai-new-key")
        #expect(secretStorage.secret(forKeychainAccount: "service-key-assemblyai") == "aai-new-key")

        try store.removeAccount(withIdentifier: assemblyAIAccount.id)
        #expect(store.accounts.isEmpty)
        #expect(secretStorage.secretsByKeychainAccountName.isEmpty)
        #expect(store.key(for: .assemblyAITranscription) == nil)
    }

    @Test func addingTheSameKeyAgainReusesItsAccount() throws {
        let (store, _) = makeIsolatedStore()
        let firstAccount = try store.addAccount(kind: openAIKind, key: "sk-same")
        let secondAccount = try store.addAccount(kind: openAIKind, key: "sk-same ")
        #expect(firstAccount.id == secondAccount.id)
        let workAccount = try store.addAccount(kind: openAIKind, key: "sk-work", name: "OpenAI · Work")
        #expect(workAccount.name == "OpenAI · Work")
        #expect(store.accounts(of: openAIKind).count == 2)
    }

    @Test func aUsePicksItsChosenAccountElseTheServicesFirstElseNone() throws {
        let (store, _) = makeIsolatedStore()
        #expect(store.resolvedAccount(for: openRouterKind, chosenAccountIdentifier: nil) == nil)
        let personalAccount = try store.addAccount(kind: openRouterKind, key: "sk-or-personal")
        let workAccount = try store.addAccount(kind: openRouterKind, key: "sk-or-work")
        #expect(store.resolvedAccount(for: openRouterKind, chosenAccountIdentifier: nil)?.id == personalAccount.id)
        #expect(store.resolvedAccount(for: openRouterKind, chosenAccountIdentifier: workAccount.id)?.id == workAccount.id)
        try store.removeAccount(withIdentifier: workAccount.id)
        #expect(store.resolvedAccount(for: openRouterKind, chosenAccountIdentifier: workAccount.id)?.id == personalAccount.id,
                "a removed choice falls back to the service's other key")
        #expect(store.resolvedAccount(for: openAIKind, chosenAccountIdentifier: personalAccount.id) == nil,
                "a key is never used for another service")
    }

    @Test func aModelUsesItsServicesKeyWithoutPastingIt() throws {
        let (store, _) = makeIsolatedStore()
        let gptModel = LanguageModelProviderCatalog.preset(withIdentifier: "openai")!.makeConfiguration()
        #expect(store.key(forLanguageModel: gptModel) == nil)
        try store.addAccount(kind: openAIKind, key: "sk-saved-once")
        #expect(store.key(forLanguageModel: gptModel) == "sk-saved-once")
        #expect(store.key(forLanguageModel: ProviderConfiguration.localServer(.ollama)) == nil, "models on this Mac need no key")
    }

    @Test func usagesListTheModelsAndTheUsesSetUp() throws {
        let (store, _) = makeIsolatedStore()
        let openAIAccount = try store.addAccount(kind: openAIKind, key: "sk-openai-usages")
        var gptModel = LanguageModelProviderCatalog.preset(withIdentifier: "openai")!.makeConfiguration()
        gptModel.model = "gpt-5"
        let claudeModel = LanguageModelProviderCatalog.preset(withIdentifier: "anthropic")!.makeConfiguration()
        #expect(store.usages(of: openAIAccount, languageModelConfigurations: [gptModel, claudeModel]) == ["gpt-5"])
        store.markSetUp(.elevenLabsVoice, accountIdentifier: nil)
        #expect(store.usages(of: openAIAccount, languageModelConfigurations: [gptModel]) == ["gpt-5"],
                "an ElevenLabs use never lists an OpenAI key")
    }

    @Test func aWebSearchKeyCountsAsUsedExactlyWhenItsSearchIsTheSelectedOne() throws {
        let (store, _, userDefaults) = makeIsolatedStoreExposingDefaults()
        let braveAccount = try store.addAccount(kind: ServiceAccountKind(provider: .brave), key: "brave-key")
        WebSearchSettings.setSelectedPreset(.brave, in: userDefaults)
        #expect(store.usages(of: braveAccount, languageModelConfigurations: []) == [ServiceAccountSlot.webSearch(.brave).usageName],
                "the key web search is using shows as used although the use was never marked set up")
        WebSearchSettings.setSelectedPreset(.duckDuckGo, in: userDefaults)
        #expect(store.usages(of: braveAccount, languageModelConfigurations: []).isEmpty,
                "switching to another search frees the key")
        store.markSetUp(.webSearch(.brave), accountIdentifier: nil)
        #expect(store.usages(of: braveAccount, languageModelConfigurations: []).isEmpty,
                "a use marked set up long ago does not keep the key in use")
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

    @Test func aServerOnTheUsersNetworkNeedsNoKeyButUsesOneSavedForItsHost() throws {
        func openAICompatibleModel(at baseURL: String) -> ProviderConfiguration {
            ProviderConfiguration(kind: .openAICompatible, displayName: "Server", baseURL: baseURL, model: "m", supportsVision: false)
        }
        for privateNetworkAddress in ["http://10.0.0.5:8000/v1", "http://172.16.4.2/v1", "http://172.31.0.9/v1", "http://192.168.1.20:1234/v1"] {
            let configuration = openAICompatibleModel(at: privateNetworkAddress)
            #expect(!configuration.requiresAPIKey && configuration.acceptsAPIKey, "\(privateNetworkAddress)")
        }
        for publicAddress in ["https://172.32.0.1/v1", "https://gw.example.com/v1"] {
            let configuration = openAICompatibleModel(at: publicAddress)
            #expect(configuration.requiresAPIKey && configuration.acceptsAPIKey, "\(publicAddress)")
        }
        for onThisMacAddress in ["http://localhost:1234/v1", "http://127.0.0.1:8080", "http://[::1]:8080/v1", "http://studio.local:1234/v1"] {
            let configuration = openAICompatibleModel(at: onThisMacAddress)
            #expect(!configuration.requiresAPIKey && !configuration.acceptsAPIKey, "\(onThisMacAddress)")
            #expect(ServiceAccountKind.forLanguageModel(configuration) == nil)
        }
        var claudeFormatOnTheNetwork = openAICompatibleModel(at: "http://192.168.1.20:4000")
        claudeFormatOnTheNetwork.kind = .anthropic
        #expect(claudeFormatOnTheNetwork.requiresAPIKey, "Claude's format always needs a key")

        let lanModel = openAICompatibleModel(at: "http://192.168.1.20:1234/v1")
        #expect(ServiceAccountKind.forLanguageModel(lanModel) == ServiceAccountKind(provider: .customEndpoint, customHost: "192.168.1.20"))
        let (store, _) = makeIsolatedStore()
        #expect(store.key(forLanguageModel: lanModel) == nil)
        try store.addAccount(kind: ServiceAccountKind(provider: .customEndpoint, customHost: "192.168.1.20"), key: "lan-server-key")
        #expect(store.key(forLanguageModel: lanModel) == "lan-server-key", "a key saved for its host is sent")
        #expect(ProviderConfigurationStore().isReady(lanModel), "ready without a key: onboarding isn't blocked")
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

    /// The key editor's "Replace the key" field is empty (a secret's field shows nothing), so the caption under it
    /// says a key is saved, by the same ending the list shows and never more of the key.
    @Test func theKeyEditorSaysWhichKeyIsSavedByItsEndingOnly() throws {
        let (store, _) = makeIsolatedStore()
        let account = try store.addAccount(kind: openAIKind, key: "sk-proj-abcdefgh1234")
        let savedKeyCaption = ProvidersAndKeysSettingsContent.savedKeyCaption(savedKeyEnding: store.keyEnding(for: account))
        #expect(savedKeyCaption == "…1234 saved · paste a new one to replace it")
        #expect(!savedKeyCaption.contains("abcdefgh"))
    }

    // MARK: - Removing a key that's in use

    @Test func speechRecognitionAndTheVoiceGoBackToApplesWhenTheirKeyIsRemoved() throws {
        let (store, _) = makeIsolatedStore()
        #expect(ServiceAccountRemovalFallback.transcriptionChoice(activeChoice: .assemblyAI, serviceAccountStore: store) == .appleOnDevice)
        #expect(ServiceAccountRemovalFallback.transcriptionChoice(activeChoice: .elevenLabsScribe, serviceAccountStore: store) == .appleOnDevice)
        #expect(ServiceAccountRemovalFallback.transcriptionChoice(activeChoice: .appleOnDevice, serviceAccountStore: store) == nil)
        #expect(ServiceAccountRemovalFallback.speechOutputMode(activeMode: .elevenLabs, serviceAccountStore: store) == .system)
        try store.addAccount(kind: ServiceAccountKind(provider: .elevenLabs), key: "xi-still-here")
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

    @Test func savingAModelWithAKeySavesTheAccountAndRemovingTheModelKeepsIt() throws {
        let providerConfigurationStore = ProviderConfigurationStore()
        var mistralModel = LanguageModelProviderCatalog.preset(withIdentifier: "mistral")!.makeConfiguration()
        mistralModel.model = "mistral-test-\(UUID().uuidString.prefix(6))"
        let keyForThisTest = "mistral-key-\(UUID().uuidString)"
        try providerConfigurationStore.upsert(mistralModel, apiKey: keyForThisTest)
        let savedModel = providerConfigurationStore.configurations.first { $0.id == mistralModel.id }
        #expect(savedModel?.accountIdentifier != nil)
        #expect(savedModel.map(providerConfigurationStore.isReady) == true)

        providerConfigurationStore.delete(id: mistralModel.id)
        let mistralAccount = ServiceAccountStore.shared.accounts.first { ServiceAccountStore.shared.key(for: $0) == keyForThisTest }
        #expect(mistralAccount != nil, "the key stays in Providers and keys for other models")
        if let mistralAccount {
            try ServiceAccountStore.shared.removeAccount(withIdentifier: mistralAccount.id)
        }
    }

    // MARK: - A migrated model keeps its own key

    private func makeOpenRouterModel(named modelName: String) -> ProviderConfiguration {
        var configuration = LanguageModelProviderCatalog.preset(withIdentifier: "openrouter")!.makeConfiguration()
        configuration.model = modelName
        configuration.accountIdentifier = nil
        return configuration
    }

    @Test func twoModelsOnOneServiceWithDifferentOldKeysEachResolveTheirOwnKeyWithoutASavedMapping() {
        let (store, _) = makeIsolatedStore()
        let workModel = makeOpenRouterModel(named: "work-model")
        let homeModel = makeOpenRouterModel(named: "home-model")
        // The import ran on an earlier launch, but the model-to-account mapping was never saved on the models.
        store.importLegacyKeys([
            ServiceAccountLegacyKeyItem(legacyKeychainAccountName: KeychainSecretStore.account(forProviderID: workModel.id), key: "sk-or-work", kind: openRouterKind, use: .languageModel(configurationIdentifier: workModel.id)),
            ServiceAccountLegacyKeyItem(legacyKeychainAccountName: KeychainSecretStore.account(forProviderID: homeModel.id), key: "sk-or-home", kind: openRouterKind, use: .languageModel(configurationIdentifier: homeModel.id)),
        ])
        #expect(store.accounts.count == 2)
        #expect(store.key(forLanguageModel: workModel) == "sk-or-work")
        #expect(store.key(forLanguageModel: homeModel) == "sk-or-home")
    }

    @Test func theModelEditorIsGivenTheAccountOfTheModelsOwnOldKeyAndAnExplicitChoiceStaysAsPicked() throws {
        let (store, _) = makeIsolatedStore()
        let workModel = makeOpenRouterModel(named: "work-model")
        let homeModel = makeOpenRouterModel(named: "home-model")
        store.importLegacyKeys([
            ServiceAccountLegacyKeyItem(legacyKeychainAccountName: KeychainSecretStore.account(forProviderID: workModel.id), key: "sk-or-work", kind: openRouterKind, use: .languageModel(configurationIdentifier: workModel.id)),
            ServiceAccountLegacyKeyItem(legacyKeychainAccountName: KeychainSecretStore.account(forProviderID: homeModel.id), key: "sk-or-home", kind: openRouterKind, use: .languageModel(configurationIdentifier: homeModel.id)),
        ])
        let homeAccount = try #require(store.account(forLanguageModel: homeModel))
        #expect(store.accountIdentifierShown(forLanguageModel: homeModel) == homeAccount.id)
        var pickedModel = workModel
        pickedModel.accountIdentifier = homeAccount.id
        #expect(store.accountIdentifierShown(forLanguageModel: pickedModel) == homeAccount.id)
    }

    @Test func aModelWithAChosenAccountKeepsItEvenWhenAnotherAccountHoldsItsOldKeyName() {
        let (store, _) = makeIsolatedStore()
        var model = makeOpenRouterModel(named: "chosen-model")
        store.importLegacyKeys([
            ServiceAccountLegacyKeyItem(legacyKeychainAccountName: KeychainSecretStore.account(forProviderID: model.id), key: "sk-or-old", kind: openRouterKind, use: .languageModel(configurationIdentifier: model.id)),
        ])
        let chosenAccount = try! store.addAccount(kind: openRouterKind, key: "sk-or-chosen")
        model.accountIdentifier = chosenAccount.id
        #expect(store.key(forLanguageModel: model) == "sk-or-chosen")
    }

    @Test func aModelWithNoOldKeyNameInAnyAccountFallsBackToTheFirstAccountOfItsService() {
        let (store, _) = makeIsolatedStore()
        let firstAccount = try! store.addAccount(kind: openRouterKind, key: "sk-or-first")
        _ = try! store.addAccount(kind: openRouterKind, key: "sk-or-second")
        #expect(store.account(forLanguageModel: makeOpenRouterModel(named: "unknown-model"))?.id == firstAccount.id)
    }

    @Test func anOldKeyNameRecordedOnAnotherServicesAccountIsNeverUsed() {
        let (store, _) = makeIsolatedStore()
        let openRouterModel = makeOpenRouterModel(named: "router-model")
        // An account of a different service that (wrongly) holds this model's old key name.
        store.importLegacyKeys([
            ServiceAccountLegacyKeyItem(legacyKeychainAccountName: KeychainSecretStore.account(forProviderID: openRouterModel.id), key: "sk-openai-other", kind: openAIKind, use: .languageModel(configurationIdentifier: openRouterModel.id)),
        ])
        #expect(store.account(forLanguageModel: openRouterModel) == nil)
    }
}

// MARK: - A Keychain that refuses a key

@MainActor
struct ServiceAccountKeychainFailureTests {

    private let openAIKind = ServiceAccountKind(provider: .openAI)

    private func makeIsolatedStore() -> (
        store: ServiceAccountStore,
        secretStorage: InMemoryServiceAccountSecretStorage,
        userDefaults: UserDefaults
    ) {
        let suiteName = "elfhub.tests.service-account-keychain-failures.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        userDefaults.removePersistentDomain(forName: suiteName)
        let secretStorage = InMemoryServiceAccountSecretStorage()
        return (ServiceAccountStore(userDefaults: userDefaults, secretStorage: secretStorage), secretStorage, userDefaults)
    }

    @Test func addingAKeyTheKeychainRefusesThrowsAndSavesNoAccount() {
        let (store, secretStorage, userDefaults) = makeIsolatedStore()
        secretStorage.refusesAllWrites = true

        #expect(throws: ServiceAccountStoreError.keychainWriteFailed) {
            try store.addAccount(kind: openAIKind, key: "sk-refused-add")
        }
        #expect(store.accounts.isEmpty)
        #expect(userDefaults.data(forKey: ServiceAccountStore.accountsDefaultsKey) == nil, "no account was recorded")
        #expect(secretStorage.secretsByKeychainAccountName.isEmpty)
    }

    @Test func replacingAKeyTheKeychainRefusesThrowsAndKeepsTheOldKey() throws {
        let (store, secretStorage, _) = makeIsolatedStore()
        let account = try store.addAccount(kind: openAIKind, key: "sk-old-key")
        secretStorage.refusesAllWrites = true

        #expect(throws: ServiceAccountStoreError.keychainWriteFailed) {
            try store.replaceKey(ofAccountWithIdentifier: account.id, with: "sk-new-key")
        }
        #expect(store.key(for: account) == "sk-old-key")
    }

    @Test func replacingAKeyWhoseOlderCopyIsRefusedPutsTheOldKeyBackEverywhere() throws {
        let (store, secretStorage, _) = makeIsolatedStore()
        store.importLegacyKeys([
            ServiceAccountLegacyKeyItem(
                legacyKeychainAccountName: "service-key-assemblyai",
                key: "aai-old-key",
                kind: ServiceAccountKind(provider: .assemblyAI),
                use: .slot(.assemblyAITranscription)
            ),
        ])
        let account = store.accounts[0]
        secretStorage.setSecret("aai-old-key", forKeychainAccount: "service-key-assemblyai")
        secretStorage.refusedKeychainAccountNames = ["service-key-assemblyai"]

        #expect(throws: ServiceAccountStoreError.keychainWriteFailed) {
            try store.replaceKey(ofAccountWithIdentifier: account.id, with: "aai-new-key")
        }
        #expect(store.key(for: account) == "aai-old-key")
        secretStorage.refusedKeychainAccountNames = []
        #expect(secretStorage.secret(forKeychainAccount: "service-key-assemblyai") == "aai-old-key")
    }

    @Test func aRefusedReplacementTellsWhoeverIsWatchingTheStoreSoTheShownKeyEndingMatchesWhatIsStored() throws {
        let (store, secretStorage, _) = makeIsolatedStore()
        let account = try store.addAccount(kind: openAIKind, key: "sk-old-key")
        secretStorage.refusesAllWrites = true
        var changeNotificationCount = 0
        let changeSubscription = store.objectWillChange.sink { changeNotificationCount += 1 }

        #expect(throws: ServiceAccountStoreError.keychainWriteFailed) {
            try store.replaceKey(ofAccountWithIdentifier: account.id, with: "sk-new-key")
        }
        #expect(changeNotificationCount >= 1, "a refused replacement still asks the views to read the key again")
        changeSubscription.cancel()
    }

    @Test func aRemovalRefusedPartWayKeepsTheAccountAndItsOwnKeyAndDropsTheOlderCopy() throws {
        let (store, secretStorage, _) = makeIsolatedStore()
        store.importLegacyKeys([
            ServiceAccountLegacyKeyItem(
                legacyKeychainAccountName: "service-key-assemblyai",
                key: "aai-key",
                kind: ServiceAccountKind(provider: .assemblyAI),
                use: .slot(.assemblyAITranscription)
            ),
        ])
        let account = store.accounts[0]
        secretStorage.setSecret("aai-key", forKeychainAccount: "service-key-assemblyai")
        secretStorage.refusedKeychainAccountNames = [account.keychainAccountName]

        #expect(throws: ServiceAccountStoreError.keychainDeleteFailed) {
            try store.removeAccount(withIdentifier: account.id)
        }
        #expect(store.accounts.map(\.id) == [account.id])
        #expect(store.key(for: account) == "aai-key", "the account keeps the key it still uses")
        #expect(secretStorage.secret(forKeychainAccount: "service-key-assemblyai") == nil, "the older copy went first")
    }

    @Test func removingAnAccountTheKeychainRefusesThrowsAndKeepsTheAccountAndItsKey() throws {
        let (store, secretStorage, userDefaults) = makeIsolatedStore()
        let account = try store.addAccount(kind: openAIKind, key: "sk-stays")
        let accountsDataBeforeRemoval = userDefaults.data(forKey: ServiceAccountStore.accountsDefaultsKey)
        secretStorage.refusesAllWrites = true

        #expect(throws: ServiceAccountStoreError.keychainDeleteFailed) {
            try store.removeAccount(withIdentifier: account.id)
        }
        #expect(store.accounts.map(\.id) == [account.id])
        #expect(store.key(for: account) == "sk-stays")
        #expect(userDefaults.data(forKey: ServiceAccountStore.accountsDefaultsKey) == accountsDataBeforeRemoval)
    }

    @Test func anImportTheKeychainRefusesSkipsTheKeyAndRetriesItOnTheNextLaunch() {
        let (store, secretStorage, userDefaults) = makeIsolatedStore()
        let legacyKeyItem = ServiceAccountLegacyKeyItem(
            legacyKeychainAccountName: "service-key-elevenlabs",
            key: "xi-legacy-key",
            kind: ServiceAccountKind(provider: .elevenLabs),
            use: .slot(.elevenLabsVoice)
        )
        secretStorage.refusesAllWrites = true

        let refusedImport = store.importLegacyKeys([legacyKeyItem])
        #expect(refusedImport.isEmpty)
        #expect(store.accounts.isEmpty, "no account without a key, and the old name is not recorded")
        #expect(userDefaults.data(forKey: ServiceAccountStore.accountsDefaultsKey) == nil)
        #expect(!store.isSetUp(.elevenLabsVoice))

        secretStorage.refusesAllWrites = false
        let retriedImport = store.importLegacyKeys([legacyKeyItem])
        #expect(retriedImport[.slot(.elevenLabsVoice)] != nil)
        #expect(store.accounts.count == 1)
        #expect(store.accounts[0].legacyKeychainAccountNames == ["service-key-elevenlabs"])
        #expect(store.key(for: store.accounts[0]) == "xi-legacy-key")
    }

    @Test func savingAModelWithAKeyTheKeychainRefusesThrowsAndSavesNoModel() {
        let providerConfigurationStore = ProviderConfigurationStore()
        let refusingSecretStorage = InMemoryServiceAccountSecretStorage()
        refusingSecretStorage.refusesAllWrites = true
        let isolatedServiceAccountStore = ServiceAccountStore(
            userDefaults: UserDefaults(suiteName: "elfhub.tests.service-account-keychain-failures.\(UUID().uuidString)")!,
            secretStorage: refusingSecretStorage
        )
        var mistralModel = LanguageModelProviderCatalog.preset(withIdentifier: "mistral")!.makeConfiguration()
        mistralModel.model = "mistral-refused-\(UUID().uuidString.prefix(6))"
        let configurationCountBeforeSaving = providerConfigurationStore.configurations.count

        #expect(throws: ServiceAccountStoreError.keychainWriteFailed) {
            try providerConfigurationStore.upsert(
                mistralModel,
                apiKey: "mistral-refused-key",
                serviceAccountStore: isolatedServiceAccountStore
            )
        }
        #expect(providerConfigurationStore.configurations.count == configurationCountBeforeSaving)
        #expect(isolatedServiceAccountStore.accounts.isEmpty)
    }

    @Test func theErrorMessagesTellTheUserWhatToDoAndNameNoKey() {
        let writeMessage = ServiceAccountStoreError.keychainWriteFailed.localizedDescription
        let deleteMessage = ServiceAccountStoreError.keychainDeleteFailed.localizedDescription
        #expect(writeMessage == "Couldn't save the key to your Keychain. Unlock it or check Keychain Access, then try again.")
        #expect(deleteMessage == "Couldn't remove the key from your Keychain, so the account is still here. Try again.")
    }
}
