//
//  ModelsSettingsView.swift
//  elfhub
//
//  Settings › Models: the three model layers as tabs, one at a time.
//

import SwiftUI

/// A language-model panel another page (the Add custom endpoint sheet's Back step) asked the Models
/// page to open; ProviderSettingsView opens it once and clears the request.
enum LanguageModelPanelRequest: Equatable {
    case chatGPTPlan
    case ollamaDownloads
}

/// The Models page's tabs, in the order the layers run: what thinks, what
/// hears, what speaks.
enum ModelsSettingsTab: String, CaseIterable, Identifiable {
    case languageModel
    case speechToText
    case voice

    var id: String { rawValue }

    var title: String {
        switch self {
        case .languageModel: return String(localized: "Language model", comment: "Settings › Models: tab of the language model layer.")
        case .speechToText: return String(localized: "Speech-to-text", comment: "Settings › Models: tab of the speech-to-text layer.")
        case .voice: return String(localized: "Voice", comment: "Settings › Models: tab of the voice layer.")
        }
    }

    /// The first layer, in tab order, that still needs setup; the language
    /// model when everything is ready, or when another page asked for one of
    /// its panels (the ChatGPT plan or Ollama downloads).
    static func initialTab(
        isLanguageModelReady: Bool,
        isSpeechToTextReady: Bool,
        isVoiceReady: Bool,
        requestedLanguageModelPanel: LanguageModelPanelRequest? = nil
    ) -> ModelsSettingsTab {
        if requestedLanguageModelPanel != nil { return .languageModel }
        if !isLanguageModelReady { return .languageModel }
        if !isSpeechToTextReady { return .speechToText }
        if !isVoiceReady { return .voice }
        return .languageModel
    }
}

/// The three model layers, one per tab, plus the on-device model assistant.
struct ModelsSettingsContent: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject private var providerConfigurationStore: ProviderConfigurationStore

    /// Set once when the page appears, never again, so a layer turning ready
    /// while the user sets it up doesn't make the page jump to another tab.
    @State private var selectedTab: ModelsSettingsTab = .languageModel

    init(companionManager: CompanionManager) {
        self.companionManager = companionManager
        self.providerConfigurationStore = companionManager.providerConfigurationStore
    }

    /// Voice input off means no speech-to-text is needed, so it can't be
    /// what's missing.
    private var isSpeechToTextReady: Bool {
        !companionManager.interactionInputMode.isVoiceInputEnabled || companionManager.transcriptionUnavailableExplanation == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $selectedTab) {
                ForEach(ModelsSettingsTab.allCases) { modelsSettingsTab in
                    Text(modelsSettingsTab.title).tag(modelsSettingsTab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .pointerCursor()

            switch selectedTab {
            case .languageModel:
                ModelLayerCard(
                    title: String(localized: "Language model", comment: "Settings › Models: title of the language model card."),
                    subtitle: String(
                        localized: "What thinks. Click a model to use it.",
                        comment: "Settings › Models: subtitle of the language model card."
                    ),
                    info: String(
                        localized: "What thinks. Click a model to use it. Your ChatGPT plan, cloud APIs and models on this Mac are all under Add a model.",
                        comment: "Settings › Models: explanation (ⓘ) of the language model card."
                    ),
                    isReady: providerConfigurationStore.isActiveConfigurationReady
                ) {
                    LanguageModelLayerSection(
                        companionManager: companionManager,
                        providerConfigurationStore: providerConfigurationStore
                    )
                }
            case .speechToText:
                ModelLayerCard(
                    title: String(localized: "Speech-to-text", comment: "Settings › Models: title of the speech-to-text card."),
                    subtitle: String(
                        localized: "What hears you when you hold the push-to-talk keys. Click one to use it.",
                        comment: "Settings › Models: subtitle of the speech-to-text card."
                    ),
                    isReady: isSpeechToTextReady
                ) {
                    SpeechToTextLayerSection(
                        companionManager: companionManager,
                        onDeviceModelAssistant: companionManager.onDeviceModelAssistant
                    )
                }
            case .voice:
                ModelLayerCard(
                    title: String(localized: "Voice", comment: "Settings › Models: title of the voice card."),
                    subtitle: String(
                        localized: "How your Elf talks back. Click a voice to use it.",
                        comment: "Settings › Models: subtitle of the voice card."
                    ),
                    isReady: companionManager.speechOutputUnavailableExplanation == nil
                ) {
                    TextToSpeechLayerSection(companionManager: companionManager)
                }
            }
        }
        .onAppear {
            // Every visit opens on what needs setup, which also serves the
            // "Set up in Models" links elsewhere in Settings.
            selectedTab = ModelsSettingsTab.initialTab(
                isLanguageModelReady: providerConfigurationStore.isActiveConfigurationReady,
                isSpeechToTextReady: isSpeechToTextReady,
                isVoiceReady: companionManager.speechOutputUnavailableExplanation == nil,
                requestedLanguageModelPanel: companionManager.requestedLanguageModelPanel
            )
        }
    }
}

