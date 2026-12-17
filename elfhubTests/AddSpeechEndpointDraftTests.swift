//
//  AddSpeechEndpointDraftTests.swift
//  elfhubTests
//
//  The pure logic behind adding a custom speech-to-text or voice endpoint: the pasted address, the
//  model list filter, the draft's steps and key rule, and what the model lookup decides.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct AddSpeechEndpointDraftTests {
    private func makeIsolatedStore() -> (store: ServiceAccountStore, secretStorage: InMemoryServiceAccountSecretStorage) {
        let suiteName = "elfhub.tests.speech-endpoint-draft.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        userDefaults.removePersistentDomain(forName: suiteName)
        let secretStorage = InMemoryServiceAccountSecretStorage()
        return (ServiceAccountStore(userDefaults: userDefaults, secretStorage: secretStorage), secretStorage)
    }

    @Test func cleansPastedSpeechAddresses() {
        #expect(SpeechEndpointAddress.normalized(" localhost:8000/v1/audio/transcriptions ") == "http://localhost:8000/v1")
        #expect(SpeechEndpointAddress.normalized("\"http://localhost:8880/v1/Audio/Speech/\"") == "http://localhost:8880/v1")
        #expect(SpeechEndpointAddress.normalized("https://api.groq.com/openai/v1/audio/translations") == "https://api.groq.com/openai/v1")
        #expect(SpeechEndpointAddress.normalized("https://api.openai.com/v1/models") == "https://api.openai.com/v1")
        #expect(SpeechEndpointAddress.normalized(SpeechEndpointAddress.normalized("speech.example.com/v1/audio/speech")) == "https://speech.example.com/v1")
        #expect(SpeechEndpointAddress.normalized("   ") == "")
    }

    @Test func keepsSpeechModelsAndNeverRetiredOnes() {
        #expect(SpeechModelListFilter.models(from: ["llama-3.3-70b", "whisper-large-v3-turbo", "distil-whisper-large-v3-en"],
            for: .speechToText, baseURL: "https://api.groq.com/openai/v1") == ["whisper-large-v3-turbo", "distil-whisper-large-v3-en"])
        #expect(SpeechModelListFilter.models(from: ["gpt-4o-mini", "whisper-1", "gpt-transcribe", "tts-1", "gpt-4o-mini-tts"],
            for: .speechToText, baseURL: "https://api.openai.com/v1") == ["gpt-transcribe"])
        #expect(SpeechModelListFilter.models(from: ["gpt-4o-mini", "tts-1", "gpt-4o-mini-tts", "whisper-1"],
            for: .voice, baseURL: "https://api.openai.com/v1") == ["tts-1", "gpt-4o-mini-tts"])
        #expect(SpeechModelListFilter.models(from: ["my-house-model"], for: .voice, baseURL: "http://localhost:9000/v1") == ["my-house-model"])
    }

    @Test func presetsPrefillAddressModelAndVoice() {
        let groqDraft = AddSpeechEndpointDraft.adding(WhisperTranscriptionEndpointPreset.groq)
        #expect(groqDraft.layer == .speechToText && groqDraft.step == .connect)
        #expect(groqDraft.addressInput == WhisperTranscriptionEndpointPreset.groq.baseURL)
        #expect(groqDraft.modelIdentifier == WhisperTranscriptionEndpointPreset.groq.modelName)
        #expect(groqDraft.accountKind?.provider == .groq && !groqDraft.isKeyOptional)
        let kokoroDraft = AddSpeechEndpointDraft.adding(SpeechSynthesisEndpointPreset.localKokoro)
        #expect(kokoroDraft.layer == .voice && kokoroDraft.voiceName == "af_heart" && kokoroDraft.isKeyOptional)
    }

    @Test func aCustomAddressIsCleanedAndABareHostAlsoTriesV1() {
        var draft = AddSpeechEndpointDraft.addingCustomAddress(for: .speechToText)
        #expect(!draft.canContinueFromConnect)
        draft.addressInput = "speech.example.com"
        #expect(draft.canContinueFromConnect)
        #expect(draft.listingBaseURLCandidates == ["https://speech.example.com", "https://speech.example.com/v1"])
        #expect(draft.accountKind == ServiceAccountKind(provider: .customEndpoint, customHost: "speech.example.com"))
        draft.addressInput = "localhost:8000/v1/audio/transcriptions"
        #expect(draft.cleanedAddress == "http://localhost:8000/v1" && draft.isKeyOptional)
    }

    @Test func aKeyIsOptionalOnThisMacAndOnTheUsersNetworkButNotOnThePublicInternet() {
        var draft = AddSpeechEndpointDraft.addingCustomAddress(for: .voice)
        for optionalAddress in ["localhost:8880", "192.168.1.20:8000/v1", "http://10.0.0.5:9000/v1"] {
            draft.addressInput = optionalAddress
            #expect(draft.isKeyOptional, "\(optionalAddress)")
        }
        for requiredAddress in ["https://api.openai.com/v1", "speech.example.com", "https://203.0.113.9/v1"] {
            draft.addressInput = requiredAddress
            #expect(!draft.isKeyOptional, "\(requiredAddress)")
        }
    }

    @Test func detectedModelsMoveToPickingWithoutChoosingOne() {
        var draft = AddSpeechEndpointDraft.addingCustomAddress(for: .voice)
        draft.addressInput = "https://speech.example.com"
        draft.applyDetectedModels(["llama-3", "kokoro"], workingBaseURL: "https://speech.example.com/v1")
        #expect(draft.step == .pickModel && draft.addressInput == "https://speech.example.com/v1")
        #expect(draft.detectedModelIdentifiers == ["kokoro"] && draft.modelIdentifier.isEmpty && !draft.canSave)
        draft.modelIdentifier = "kokoro"
        #expect(!draft.canSave) // a voice needs a voice name
        draft.voiceName = "af_heart"
        #expect(draft.canSave)
    }

    @Test func typingTheModelIsAlwaysPossibleAndEditingKeepsTheKey() {
        var draft = AddSpeechEndpointDraft.addingCustomAddress(for: .speechToText)
        draft.addressInput = "https://speech.example.com/v1"
        draft.skipToTypingModelIdentifier()
        #expect(draft.step == .pickModel && draft.isTypingModelIdentifier)
        let accountIdentifier = UUID()
        let editingDraft = AddSpeechEndpointDraft.editing(layer: .speechToText, savedBaseURL: "https://api.groq.com/openai/v1",
            savedModelName: "whisper-large-v3-turbo", savedVoiceName: "", chosenAccountIdentifier: accountIdentifier)
        #expect(editingDraft.step == .pickModel && editingDraft.isEditingExisting && editingDraft.canSave)
        #expect(editingDraft.keyInput.isEmpty && editingDraft.chosenAccountIdentifier == accountIdentifier)
    }

    @Test func aTypedKeyIsSavedOnceAndALocalServerSavesNone() throws {
        let (serviceAccountStore, _) = makeIsolatedStore()
        var groqDraft = AddSpeechEndpointDraft.adding(WhisperTranscriptionEndpointPreset.groq)
        groqDraft.keyInput = "gsk_speech_test_key_0001"
        let savedAccountIdentifier = try groqDraft.accountIdentifierAfterSavingTypedKey(in: serviceAccountStore)
        _ = try groqDraft.accountIdentifierAfterSavingTypedKey(in: serviceAccountStore)
        #expect(serviceAccountStore.accounts.count == 1)
        #expect(serviceAccountStore.accounts.first?.id == savedAccountIdentifier && serviceAccountStore.accounts.first?.provider == .groq)
        let kokoroDraft = AddSpeechEndpointDraft.adding(SpeechSynthesisEndpointPreset.localKokoro)
        #expect(try kokoroDraft.accountIdentifierAfterSavingTypedKey(in: serviceAccountStore) == nil)
        #expect(serviceAccountStore.accounts.count == 1)
        let otherGroqDraft = AddSpeechEndpointDraft.adding(WhisperTranscriptionEndpointPreset.groq)
        #expect(otherGroqDraft.accountIdentifierForListing(in: serviceAccountStore) == savedAccountIdentifier)
    }

    @Test func aRejectedKeyBeatsAWrongGuessAtTheAddress() async {
        let outcome = await SpeechEndpointModelLookup.lookUp(
            candidateBaseURLs: ["https://gw.example.com", "https://gw.example.com/v1"], runsLocally: false
        ) { baseURL in
            if baseURL.hasSuffix("/v1") {
                throw LanguageModelProviderError.httpError(statusCode: 401, body: "{\"error\":{\"message\":\"Invalid API Key\"}}")
            }
            throw LanguageModelProviderError.httpError(statusCode: 404, body: "")
        }
        #expect(outcome == .failed(message: "The key was rejected (HTTP 401): Invalid API Key"))
    }

    @Test func anEmptyListMovesOnToTheNextAddress() async {
        let listedOutcome = await SpeechEndpointModelLookup.lookUp(candidateBaseURLs: ["http://localhost:8000", "http://localhost:8000/v1"],
            runsLocally: true) { baseURL in baseURL.hasSuffix("/v1") ? ["Systran/faster-whisper-small"] : [] }
        #expect(listedOutcome == .listed(modelIdentifiers: ["Systran/faster-whisper-small"], workingBaseURL: "http://localhost:8000/v1"))
        // R1: with only the bare host answering (empty) and /v1 unreachable, the decision still shows the empty answer.
        let emptyOutcome = await SpeechEndpointModelLookup.lookUp(candidateBaseURLs: ["http://localhost:8000", "http://localhost:8000/v1"],
            runsLocally: true) { baseURL in
            if baseURL.hasSuffix("/v1") { throw URLError(.cannotConnectToHost) }
            return []
        }
        #expect(emptyOutcome == .listed(modelIdentifiers: [], workingBaseURL: "http://localhost:8000"))
    }

    @Test func aLookupWithNoCandidatesSaysTheAddressIsInvalid() async {
        let outcome = await SpeechEndpointModelLookup.lookUp(candidateBaseURLs: [], runsLocally: false) { _ in ["x"] }
        #expect(outcome == .failed(message: "That address isn't valid. It should look like https://api.example.com/v1."))
    }

    @Test func aSpeechServerOnThePrivateNetworkIsLabelledAsSuch() {
        #expect(ModelEndpointAddress.whereAnEndpointRuns("http://localhost:8000/v1") == "on this Mac")
        #expect(ModelEndpointAddress.whereAnEndpointRuns("http://192.168.1.20:8000/v1") == "on your network")
        #expect(ModelEndpointAddress.whereAnEndpointRuns("https://api.groq.com/openai/v1") == "cloud")
    }

    @Test func aWhisperServerOnThePrivateNetworkIsConfiguredWithoutAKeyButSendsOneWhenSaved() {
        let privateServerWithoutKey = OpenAIAudioTranscriptionProvider(baseURL: "http://192.168.1.20:8000/v1", apiKey: nil, modelName: "m")
        #expect(privateServerWithoutKey.isConfigured)
        let publicServerWithoutKey = OpenAIAudioTranscriptionProvider(baseURL: "https://stt.example.com/v1", apiKey: nil, modelName: "m")
        #expect(!publicServerWithoutKey.isConfigured)
        let privateServerWithKey = OpenAIAudioTranscriptionProvider(baseURL: "http://192.168.1.20:8000/v1", apiKey: "k", modelName: "m")
        #expect(privateServerWithKey.isConfigured)
    }

    @Test func aKeyChosenForOneHostIsNeverUsedForAnotherAddress() throws {
        let (serviceAccountStore, _) = makeIsolatedStore()
        let groqAccount = try serviceAccountStore.addAccount(kind: ServiceAccountKind(provider: .groq), key: "gsk_chosen_key_0001")
        var draft = AddSpeechEndpointDraft.editing(layer: .speechToText, savedBaseURL: WhisperTranscriptionEndpointPreset.groq.baseURL,
            savedModelName: "whisper-large-v3-turbo", savedVoiceName: "", chosenAccountIdentifier: groqAccount.id)
        #expect(draft.accountIdentifierForListing(in: serviceAccountStore) == groqAccount.id, "a chosen account of the right kind wins")
        draft.addressInput = "https://speech.example.com/v1"
        draft.returnToConnect()
        #expect(draft.accountIdentifierForListing(in: serviceAccountStore) == nil, "the Groq key stays with Groq")
        #expect(try draft.accountIdentifierAfterSavingTypedKey(in: serviceAccountStore) == nil)
        draft.addressInput = ""
        #expect(draft.accountIdentifierForListing(in: serviceAccountStore) == nil, "no host, no key")
    }

    @Test func aChosenAccountWinsOverTheFirstOfItsKind() throws {
        let (serviceAccountStore, _) = makeIsolatedStore()
        let firstGroqAccount = try serviceAccountStore.addAccount(kind: ServiceAccountKind(provider: .groq), key: "gsk_first_0001")
        let secondGroqAccount = try serviceAccountStore.addAccount(kind: ServiceAccountKind(provider: .groq), key: "gsk_second_0002")
        var draft = AddSpeechEndpointDraft.adding(WhisperTranscriptionEndpointPreset.groq)
        #expect(draft.accountIdentifierForListing(in: serviceAccountStore) == firstGroqAccount.id)
        draft.chosenAccountIdentifier = secondGroqAccount.id
        #expect(draft.accountIdentifierForListing(in: serviceAccountStore) == secondGroqAccount.id)
    }
}
