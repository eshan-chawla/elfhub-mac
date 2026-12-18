//
//  ModelProviderListTests.swift
//  elfhubTests
//
//  Settings › Models reads the same in every layer: what's set up (one in
//  use), and an "Add" grid grouped by where providers run. The ChatGPT plan
//  is an option in the language model's grid rather than a card, Ollama's
//  downloads open from its tile, and speech-to-text and voice build their
//  rows from what's already saved.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ModelProviderListTests {

    // MARK: - Language model

    @Test func theAddGridOffersTheChatGPTPlanFirstThenEveryCloudAPIThenThisMac() {
        let groups = LanguageModelAddChoices.groups
        #expect(groups.map(\.group) == [.chatGPTPlan, .cloud, .onThisMac])
        #expect(groups[0].choices == [.chatGPTPlan])

        let cloudChoiceIdentifiers = groups[1].choices.map(\.id)
        let everyCloudPresetIdentifier = LanguageModelProviderCatalog.presets(in: .cloudAPI).map(\.id)
        #expect(Array(cloudChoiceIdentifiers.prefix(everyCloudPresetIdentifier.count)) == everyCloudPresetIdentifier,
                "nothing is held back behind a 'More providers' step")
        #expect(!groups.flatMap(\.choices).contains(.customEndpoint))
        #expect(LanguageModelAddChoices.customEndpointChoice == .customEndpoint)

        let ollamaChoice = groups[2].choices.first { $0.id == LocalModelServerPreset.ollama.rawValue }
        #expect(ollamaChoice?.opensOnDeviceModelDownloads == true, "Ollama's tile opens the download helper")
        #expect(groups[2].choices.filter(\.opensOnDeviceModelDownloads).count == 1)
        #expect(LanguageModelAddChoice.chatGPTPlan.summary.contains("no API key"))
    }

    @Test func aCoolingModelsRowSaysWhyAndWhatAnswersInstead() {
        func badgeText(_ reason: LanguageModelFallbackReason, answeringInsteadName: String? = nil) -> String {
            LanguageModelAddChoices.cooldownBadgeText(
                for: LanguageModelCooldown(reason: reason, ends: .at(.distantFuture)),
                answeringInsteadName: answeringInsteadName
            )
        }
        #expect(badgeText(.chatGPTPlanUnavailable(.usageLimitReached), answeringInsteadName: "Claude") == "usage limit · using Claude")
        #expect(LanguageModelAddChoices.cooldownBadgeText(
            for: LanguageModelCooldown(reason: .keyRejected, ends: .whenSetupChanges),
            answeringInsteadName: nil
        ) == "key refused")
        #expect(badgeText(.outage(.timedOut), answeringInsteadName: "Llama") == "not answering · using Llama")

        #expect(badgeText(.chatGPTPlanUnavailable(.notEligible)) == "can't be used here")
        #expect(badgeText(.chatGPTPlanUnavailable(.usageTemporarilyUnavailable)) == "not answering")
        #expect(badgeText(.chatGPTPlanUnavailable(.credentialRejected)) == "sign-in needs attention")
        #expect(badgeText(.chatGPTPlanUnavailable(.planUsageNotEnabled)) == "sign-in needs attention")
        #expect(badgeText(.rateLimited, answeringInsteadName: "Gemini") == "too many requests · using Gemini")
        #expect(badgeText(.outage(.serverError)) == "not answering")
        #expect(badgeText(.outage(.unreachable)) == "not answering")
    }

    // MARK: - Text-to-speech

    private func voiceSetup(
        activeMode: SpeechOutputMode = .system,
        isElevenLabsSetUp: Bool = false,
        openAICompatibleBaseURL: String = SpeechSynthesisEndpointPreset.openAI.baseURL,
        hasOpenAICompatibleKey: Bool = false,
        hasSavedOpenAICompatibleEndpoint: Bool = false,
        hasDownloadedVoiceModel: Bool = false,
        providersWithSavedKeys: Set<ServiceAccountProvider> = []
    ) -> TextToSpeechSetupState {
        TextToSpeechSetupState(
            activeMode: activeMode,
            isElevenLabsSetUp: isElevenLabsSetUp,
            openAICompatibleBaseURL: openAICompatibleBaseURL,
            hasOpenAICompatibleKey: hasOpenAICompatibleKey,
            hasSavedOpenAICompatibleEndpoint: hasSavedOpenAICompatibleEndpoint,
            hasDownloadedVoiceModel: hasDownloadedVoiceModel,
            providersWithSavedKeys: providersWithSavedKeys
        )
    }

    @Test func aSavedVoiceNeedsNoKeyOnThisMacOrTheUsersNetworkButDoesOnThePublicInternet() {
        for keylessBaseURL in ["http://localhost:8880/v1", "http://192.168.1.20:8880/v1", "http://10.0.0.5:8880/v1"] {
            let keylessVoice = voiceSetup(openAICompatibleBaseURL: keylessBaseURL, hasSavedOpenAICompatibleEndpoint: true)
            #expect(TextToSpeechProviderList.isOpenAICompatibleSpeechSetUp(keylessVoice), "\(keylessBaseURL)")
        }
        let publicVoiceWithoutKey = voiceSetup(openAICompatibleBaseURL: "https://speech.example.com/v1", hasSavedOpenAICompatibleEndpoint: true)
        #expect(!TextToSpeechProviderList.isOpenAICompatibleSpeechSetUp(publicVoiceWithoutKey))
        let privateVoiceWithKey = voiceSetup(openAICompatibleBaseURL: "http://192.168.1.20:8880/v1", hasOpenAICompatibleKey: true,
                                             hasSavedOpenAICompatibleEndpoint: true)
        #expect(TextToSpeechProviderList.isOpenAICompatibleSpeechSetUp(privateVoiceWithKey))
    }

    @Test func appleVoicesAndDontSpeakAreAlwaysListedAndNothingElseUntilSetUp() {
        #expect(TextToSpeechProviderList.shownModes(for: voiceSetup()) == [.system, .off])
    }

    @Test func elevenLabsIsListedOnceSetUpOrWhileInUse() {
        #expect(TextToSpeechProviderList.shownModes(for: voiceSetup(isElevenLabsSetUp: true)) == [.system, .elevenLabs, .off])
        #expect(TextToSpeechProviderList.shownModes(for: voiceSetup(activeMode: .elevenLabs)) == [.system, .elevenLabs, .off],
                "a voice in use without its key still shows, with its badge")
    }

    @Test func anOpenAICompatibleVoiceIsListedOnceItsEndpointIsSaved() {
        let savedOpenAIVoice = voiceSetup(hasOpenAICompatibleKey: true, hasSavedOpenAICompatibleEndpoint: true)
        #expect(TextToSpeechProviderList.shownModes(for: savedOpenAIVoice).contains(.openAICompatibleSpeech))
        #expect(!TextToSpeechProviderList.shownModes(for: voiceSetup(hasOpenAICompatibleKey: true)).contains(.openAICompatibleSpeech),
                "an OpenAI key saved for a model doesn't make an OpenAI voice by itself")
        let savedKokoro = voiceSetup(
            openAICompatibleBaseURL: SpeechSynthesisEndpointPreset.localKokoro.baseURL,
            hasSavedOpenAICompatibleEndpoint: true
        )
        #expect(TextToSpeechProviderList.shownModes(for: savedKokoro).contains(.openAICompatibleSpeech))
        let unsavedLocalDefault = voiceSetup(openAICompatibleBaseURL: SpeechSynthesisEndpointPreset.localKokoro.baseURL)
        #expect(!TextToSpeechProviderList.shownModes(for: unsavedLocalDefault).contains(.openAICompatibleSpeech))
    }

    @Test func aDownloadedVoiceModelIsListedBeforeDontSpeak() {
        #expect(TextToSpeechProviderList.shownModes(for: voiceSetup(hasDownloadedVoiceModel: true)) == [.system, .onDeviceModel, .off])
    }

    @Test func theOpenAICompatibleVoiceIsNamedAfterItsEndpoint() {
        #expect(TextToSpeechProviderList.openAICompatibleTitle(baseURL: SpeechSynthesisEndpointPreset.openAI.baseURL) == "OpenAI")
        #expect(TextToSpeechProviderList.openAICompatibleTitle(baseURL: SpeechSynthesisEndpointPreset.localKokoro.baseURL) == "Kokoro (on this Mac)")
        #expect(TextToSpeechProviderList.openAICompatibleTitle(baseURL: "https://speech.example.com/v1") == "Voice endpoint (speech.example.com)")
    }

    @Test func removingTheVoiceInUseFallsBackToApplesVoices() {
        #expect(TextToSpeechProviderList.modeAfterRemoving(.elevenLabs, activeMode: .elevenLabs) == .system)
        #expect(TextToSpeechProviderList.modeAfterRemoving(.elevenLabs, activeMode: .onDeviceModel) == .onDeviceModel)
        #expect(TextToSpeechProviderList.canRemove(.elevenLabs))
        #expect(TextToSpeechProviderList.canRemove(.openAICompatibleSpeech))
        #expect(!TextToSpeechProviderList.canRemove(.system))
        #expect(!TextToSpeechProviderList.canRemove(.off))
    }

    @Test func addingAnotherEndpointSaysWhichVoiceItReplaces() {
        let savedKokoro = voiceSetup(
            openAICompatibleBaseURL: SpeechSynthesisEndpointPreset.localKokoro.baseURL,
            hasSavedOpenAICompatibleEndpoint: true
        )
        #expect(TextToSpeechProviderList.endpointReplacedByAdding(.openAI, setupState: savedKokoro) == "Kokoro (on this Mac)")
        #expect(TextToSpeechProviderList.endpointReplacedByAdding(.localKokoro, setupState: savedKokoro) == nil)
        #expect(TextToSpeechProviderList.endpointReplacedByAdding(.elevenLabs, setupState: savedKokoro) == nil)
        #expect(TextToSpeechProviderList.endpointReplacedByAdding(.openAI, setupState: voiceSetup()) == nil)
    }

    @Test func voiceTilesSayWhenTheirKeyIsAlreadySaved() {
        let withSavedKeys = voiceSetup(providersWithSavedKeys: [.openAI, .elevenLabs])
        #expect(TextToSpeechProviderList.tileSubtitle(for: .openAI, setupState: withSavedKeys) == "key saved")
        #expect(TextToSpeechProviderList.tileSubtitle(for: .elevenLabs, setupState: withSavedKeys) == "key saved")
        #expect(TextToSpeechProviderList.tileSubtitle(for: .localKokoro, setupState: withSavedKeys) == nil)
        #expect(TextToSpeechProviderList.tileSubtitle(for: .openAI, setupState: voiceSetup()) == nil)
    }

    @Test func theVoiceGridGroupsCloudAndThisMac() {
        #expect(TextToSpeechAddChoice.allCases.filter { $0.group == .cloud } == [.elevenLabs, .openAI])
        #expect(TextToSpeechAddChoice.allCases.filter { $0.group == .onThisMac } == [.localKokoro, .onDeviceModel])
        #expect(TextToSpeechAddChoice.localKokoro.outputMode == .openAICompatibleSpeech)
        #expect(TextToSpeechAddChoice.onDeviceModel.outputMode == .onDeviceModel)
    }

    // MARK: - Speech-to-text

    private func hearingSetup(
        activeChoice: TranscriptionProviderChoice = .appleOnDevice,
        isAssemblyAISetUp: Bool = false,
        whisperBaseURL: String = WhisperTranscriptionEndpointPreset.openAI.baseURL,
        hasWhisperKey: Bool = false,
        hasSavedWhisperEndpoint: Bool = false,
        hasDownloadedSpeechModel: Bool = false,
        isElevenLabsScribeSetUp: Bool = false,
        providersWithSavedKeys: Set<ServiceAccountProvider> = []
    ) -> SpeechToTextSetupState {
        SpeechToTextSetupState(
            activeChoice: activeChoice,
            isAssemblyAISetUp: isAssemblyAISetUp,
            whisperBaseURL: whisperBaseURL,
            hasWhisperKey: hasWhisperKey,
            hasSavedWhisperEndpoint: hasSavedWhisperEndpoint,
            hasDownloadedSpeechModel: hasDownloadedSpeechModel,
            isElevenLabsScribeSetUp: isElevenLabsScribeSetUp,
            providersWithSavedKeys: providersWithSavedKeys
        )
    }

    @Test func aSavedWhisperEndpointNeedsNoKeyOnThisMacOrTheUsersNetworkButDoesOnThePublicInternet() {
        for keylessBaseURL in ["http://localhost:8000/v1", "http://192.168.1.20:8000/v1", "http://172.16.0.9:8000/v1"] {
            let keylessEndpoint = hearingSetup(whisperBaseURL: keylessBaseURL, hasSavedWhisperEndpoint: true)
            #expect(SpeechToTextProviderList.isWhisperEndpointSetUp(keylessEndpoint), "\(keylessBaseURL)")
        }
        let publicEndpointWithoutKey = hearingSetup(whisperBaseURL: "https://stt.example.com/v1", hasSavedWhisperEndpoint: true)
        #expect(!SpeechToTextProviderList.isWhisperEndpointSetUp(publicEndpointWithoutKey))
    }

    @Test func appleRecognitionIsAlwaysListedAndNothingElseUntilSetUp() {
        #expect(SpeechToTextProviderList.shownChoices(for: hearingSetup()) == [.appleOnDevice])
    }

    @Test func eachSpeechServiceIsListedOnceSetUpOrInUse() {
        #expect(SpeechToTextProviderList.shownChoices(for: hearingSetup(isAssemblyAISetUp: true)) == [.appleOnDevice, .assemblyAI])
        #expect(SpeechToTextProviderList.shownChoices(for: hearingSetup(activeChoice: .assemblyAI)) == [.appleOnDevice, .assemblyAI])
        #expect(SpeechToTextProviderList.shownChoices(for: hearingSetup(hasWhisperKey: true, hasSavedWhisperEndpoint: true)) == [.appleOnDevice, .openAICompatibleWhisper])
        #expect(SpeechToTextProviderList.shownChoices(for: hearingSetup(hasWhisperKey: true)) == [.appleOnDevice],
                "an OpenAI key saved for a model doesn't make OpenAI speech recognition by itself")
        #expect(SpeechToTextProviderList.shownChoices(for: hearingSetup(isElevenLabsScribeSetUp: true)) == [.appleOnDevice, .elevenLabsScribe])
        #expect(SpeechToTextProviderList.shownChoices(for: hearingSetup(activeChoice: .elevenLabsScribe)) == [.appleOnDevice, .elevenLabsScribe])
        let savedLocalServer = hearingSetup(
            whisperBaseURL: WhisperTranscriptionEndpointPreset.localFasterWhisper.baseURL,
            hasSavedWhisperEndpoint: true
        )
        #expect(SpeechToTextProviderList.shownChoices(for: savedLocalServer) == [.appleOnDevice, .openAICompatibleWhisper])
        #expect(SpeechToTextProviderList.shownChoices(for: hearingSetup(hasDownloadedSpeechModel: true)) == [.appleOnDevice, .onDeviceModel])
    }

    @Test func theWhisperRowIsNamedAfterItsEndpoint() {
        #expect(SpeechToTextProviderList.whisperTitle(baseURL: WhisperTranscriptionEndpointPreset.groq.baseURL) == "Groq Whisper")
        #expect(SpeechToTextProviderList.whisperTitle(baseURL: WhisperTranscriptionEndpointPreset.localFasterWhisper.baseURL) == "Whisper server (this Mac)")
        #expect(SpeechToTextProviderList.whisperTitle(baseURL: "https://stt.example.com/v1") == "Whisper endpoint (stt.example.com)")
    }

    @Test func removingTheRecognitionInUseFallsBackToApples() {
        #expect(SpeechToTextProviderList.choiceAfterRemoving(.assemblyAI, activeChoice: .assemblyAI) == .appleOnDevice)
        #expect(SpeechToTextProviderList.choiceAfterRemoving(.assemblyAI, activeChoice: .onDeviceModel) == .onDeviceModel)
        #expect(!SpeechToTextProviderList.canRemove(.appleOnDevice))
        #expect(!SpeechToTextProviderList.canRemove(.onDeviceModel), "downloads are managed in its editor")
        #expect(SpeechToTextProviderList.canRemove(.elevenLabsScribe))
    }

    @Test func elevenLabsScribeIsACloudTileThatUsesTheElevenLabsKey() {
        #expect(SpeechToTextAddChoice.allCases.filter { $0.group == .cloud } == [.assemblyAI, .elevenLabsScribe, .openAIWhisper, .openAILive, .groqWhisper])
        #expect(SpeechToTextAddChoice.elevenLabsScribe.transcriptionChoice == .elevenLabsScribe)
        #expect(SpeechToTextAddChoice.elevenLabsScribe.accountProvider == .elevenLabs)
        let elevenLabsKeySavedForTheVoice = hearingSetup(providersWithSavedKeys: [.elevenLabs])
        #expect(SpeechToTextProviderList.tileSubtitle(for: .elevenLabsScribe, setupState: elevenLabsKeySavedForTheVoice) == "key saved")
        #expect(SpeechToTextProviderList.tileSubtitle(for: .assemblyAI, setupState: elevenLabsKeySavedForTheVoice) == nil)
        #expect(SpeechToTextProviderList.title(for: .elevenLabsScribe, whisperBaseURL: "") == "ElevenLabs Scribe")
    }

    @Test func addingAnotherWhisperEndpointSaysWhichItReplaces() {
        let savedGroq = hearingSetup(whisperBaseURL: WhisperTranscriptionEndpointPreset.groq.baseURL, hasWhisperKey: true, hasSavedWhisperEndpoint: true)
        #expect(SpeechToTextProviderList.endpointReplacedByAdding(.openAIWhisper, setupState: savedGroq) == "Groq Whisper")
        #expect(SpeechToTextProviderList.endpointReplacedByAdding(.groqWhisper, setupState: savedGroq) == nil)
        #expect(SpeechToTextProviderList.endpointReplacedByAdding(.assemblyAI, setupState: savedGroq) == nil)
    }
}
