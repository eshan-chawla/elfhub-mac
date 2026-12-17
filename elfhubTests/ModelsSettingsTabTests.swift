//
//  ModelsSettingsTabTests.swift
//  elfhubTests
//
//  The Models page shows one model layer at a time and opens on the first one that needs setup.
//

import Foundation
import Testing
@testable import elfhub

struct ModelsSettingsTabTests {
    @Test func tabsFollowTheLayerOrder() {
        #expect(ModelsSettingsTab.allCases == [.languageModel, .speechToText, .voice])
        #expect(ModelsSettingsTab.allCases.map(\.title) == ["Language model", "Speech-to-text", "Voice"])
    }

    @Test func opensOnTheFirstLayerThatNeedsSetup() {
        #expect(ModelsSettingsTab.initialTab(isLanguageModelReady: true, isSpeechToTextReady: true, isVoiceReady: true) == .languageModel)
        #expect(ModelsSettingsTab.initialTab(isLanguageModelReady: false, isSpeechToTextReady: false, isVoiceReady: false) == .languageModel)
        #expect(ModelsSettingsTab.initialTab(isLanguageModelReady: true, isSpeechToTextReady: false, isVoiceReady: false) == .speechToText)
        #expect(ModelsSettingsTab.initialTab(isLanguageModelReady: true, isSpeechToTextReady: true, isVoiceReady: false) == .voice)
    }
}

extension ModelsSettingsTabTests {
    @Test func aRequestedLanguageModelPanelOpensTheLanguageModelTabEvenWhenAnotherLayerNeedsSetup() {
        for requestedLanguageModelPanel in [LanguageModelPanelRequest.chatGPTPlan, .ollamaDownloads] {
            #expect(ModelsSettingsTab.initialTab(isLanguageModelReady: true, isSpeechToTextReady: false, isVoiceReady: false, requestedLanguageModelPanel: requestedLanguageModelPanel) == .languageModel)
        }
        #expect(ModelsSettingsTab.initialTab(isLanguageModelReady: true, isSpeechToTextReady: false, isVoiceReady: false, requestedLanguageModelPanel: nil) == .speechToText)
    }
}
