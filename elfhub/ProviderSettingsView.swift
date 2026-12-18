//
//  ProviderSettingsView.swift
//  elfhub
//
//  The language-model layer: the user's configured models (one in use),
//  with "Add a model" and "Custom URL…" under them. Both open
//  `AddLanguageModelSheet` (search, or paste an address or key → the
//  address and its key together → pick a model; a capability check on
//  save), "Custom URL…" straight at the address. A row's pencil opens the
//  same sheet on the model step. The ChatGPT plan keeps its own sign-in
//  panel, and Ollama its download helper, both inline here. Keys come from
//  Settings › Providers and keys (`AccountKeyPicker`): saved once per service, used
//  by every model of it, and never shown back. Embedded in onboarding and
//  in Settings › Models.
//

import AppKit
import SwiftUI

struct ProviderSettingsView: View {
    @ObservedObject var store: ProviderConfigurationStore
    /// Runs the Ollama download helper behind the sheet's "Ollama" row.
    @ObservedObject var onDeviceModelAssistant: OnDeviceModelAssistant
    /// Where another page's request to open the ChatGPT plan or Ollama panel is left.
    let companionManager: CompanionManager
    /// Observed so a row's "needs key" badge clears as soon as a key is saved.
    @ObservedObject private var serviceAccountStore: ServiceAccountStore = .shared

    /// The "Add a model" sheet, when open: adding, or editing a saved model.
    @State private var addModelSheetRequest: AddLanguageModelSheetRequest?
    /// The ChatGPT plan's editor (sign-in, model) is open.
    @State private var isShowingChatGPTPlanEditor = false
    /// The Ollama download helper is open.
    @State private var isShowingOnDeviceModelDownloads = false
    /// The model waiting for "Remove" to be confirmed (its key stays in Providers and keys).
    @State private var configurationPendingRemoval: ProviderConfiguration?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isShowingChatGPTPlanEditor {
                chatGPTPlanEditorPanel
            } else if isShowingOnDeviceModelDownloads {
                onDeviceModelDownloadsPanel
            } else {
                configuredModelList
                addModelButtons
            }
        }
        .onAppear {
            guard let requestedLanguageModelPanel = companionManager.requestedLanguageModelPanel else { return }
            switch requestedLanguageModelPanel {
            case .chatGPTPlan: isShowingChatGPTPlanEditor = true
            case .ollamaDownloads: isShowingOnDeviceModelDownloads = true
            }
            // Cleared on the next turn of the run loop, so the Models page's own
            // onAppear (which picks the tab from the same request) still sees it.
            Task { @MainActor in companionManager.requestedLanguageModelPanel = nil }
        }
        .sheet(item: $addModelSheetRequest) { openedSheetRequest in
            AddLanguageModelSheet(
                store: store,
                initialDraft: openedSheetRequest.initialDraft,
                onChooseChatGPTPlan: {
                    addModelSheetRequest = nil
                    isShowingChatGPTPlanEditor = true
                },
                onChooseOllamaDownloads: {
                    addModelSheetRequest = nil
                    isShowingOnDeviceModelDownloads = true
                },
                onClose: { addModelSheetRequest = nil }
            )
        }
        .confirmationDialog(
            "Remove \(configurationPendingRemoval?.displayName ?? "this model")?",
            isPresented: Binding(
                get: { configurationPendingRemoval != nil },
                set: { isPresented in if !isPresented { configurationPendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove model", role: .destructive) {
                if let configurationPendingRemoval {
                    store.delete(id: configurationPendingRemoval.id)
                }
                configurationPendingRemoval = nil
            }
        } message: {
            Text(configurationPendingRemoval?.id == store.activeConfigurationID
                 ? "Your Elf switches to another model. Its key stays in Settings › Providers and keys."
                 : "Its key stays in Settings › Providers and keys.")
        }
    }

    // MARK: - Configured models

    @ViewBuilder
    private var configuredModelList: some View {
        if !store.configurations.isEmpty {
            VStack(spacing: 6) {
                ForEach(store.configurations) { configuration in
                    configuredModelRow(configuration)
                }
            }
        }
    }

    private func configuredModelRow(_ configuration: ProviderConfiguration) -> some View {
        ModelProviderRow(
            title: configuration.displayName,
            detail: configuredModelDetail(for: configuration),
            isActive: configuration.id == store.activeConfigurationID,
            badges: configuredModelBadges(for: configuration),
            onSelect: { store.setActiveConfiguration(id: configuration.id) },
            onEdit: {
                if configuration.kind == .chatGPTPlan {
                    isShowingChatGPTPlanEditor = true
                } else {
                    openAddModelSheet(with: AddLanguageModelDraft.editing(configuration))
                }
            },
            onRemove: { configurationPendingRemoval = configuration },
            selectAccessibilityName: "Use this model"
        )
    }

    private func configuredModelDetail(for configuration: ProviderConfiguration) -> String {
        let modelText = configuration.model.isEmpty ? "no model picked" : configuration.model
        if configuration.kind == .chatGPTPlan {
            if case let .signedIn(email, _) = ChatGPTPlanAccount.shared.signInStatus, let email {
                return "\(modelText) · \(email)"
            }
            return "\(modelText) · ChatGPT plan"
        }
        return "\(modelText) · \(Self.whereItRuns(configuration))"
    }

    private static func whereItRuns(_ configuration: ProviderConfiguration) -> String {
        if configuration.runsLocally { return "on this Mac" }
        if configuration.isOnPrivateNetwork { return "on your network" }
        return "cloud"
    }

    private func configuredModelBadges(for configuration: ProviderConfiguration) -> [ModelProviderRowBadge] {
        var badges = [ModelProviderRowBadge(
            text: configuration.supportsVision ? "sees screen" : "text only",
            tone: configuration.supportsVision ? .positive : .neutral
        )]
        if !store.isReady(configuration) {
            badges.append(ModelProviderRowBadge(text: Self.notReadyBadgeText(for: configuration), tone: .warning))
        }
        // While a model cools down after failing, turns go to the fallback
        // list: said on its row, with the model answering in its place.
        if let cooldown = store.activeCooldown(for: configuration) {
            let selection = store.selection(primary: configuration, requirement: .answersTurn)
            badges.append(ModelProviderRowBadge(
                text: LanguageModelAddChoices.cooldownBadgeText(
                    for: cooldown,
                    answeringInsteadName: selection.isOnFallback ? selection.answering?.displayName : nil
                ),
                tone: .warning
            ))
        }
        return badges
    }

    /// What a model still needs. The fallback list's rows say the same (`LanguageModelFallbackListRows`).
    static func notReadyBadgeText(for configuration: ProviderConfiguration) -> String {
        if configuration.model.isEmpty { return "pick a model" }
        return configuration.kind == .chatGPTPlan ? "needs sign-in" : "needs key"
    }

    // MARK: - Adding

    /// "Custom URL…" sits beside "Add a model" so the custom address and its
    /// key are one click away, not behind a search.
    private var addModelButtons: some View {
        HStack(spacing: 16) {
            ModelProviderAddButton(title: "Add a model") {
                openAddModelSheet(with: AddLanguageModelDraft.choosing())
            }
            ModelProviderAddButton(title: "Custom URL…") {
                openAddModelSheet(with: AddLanguageModelDraft.addingCustomAddress())
            }
        }
    }

    private func openAddModelSheet(with initialDraft: AddLanguageModelDraft) {
        addModelSheetRequest = AddLanguageModelSheetRequest(initialDraft: initialDraft)
    }

    // MARK: - ChatGPT plan and Ollama

    private var chatGPTPlanEditorPanel: some View {
        ModelProviderEditorPanel(
            title: "ChatGPT plan",
            explanation: "Answer with OpenAI models included in your ChatGPT plan, instead of an API key. How your Elf hears and its voice are set separately.",
            onPrimary: { isShowingChatGPTPlanEditor = false }
        ) {
            ChatGPTPlanEditor(
                chatGPTPlanAccount: ChatGPTPlanAccount.shared,
                providerConfigurationStore: store
            )
        }
    }

    private var onDeviceModelDownloadsPanel: some View {
        ModelProviderEditorPanel(
            title: "Ollama",
            explanation: "Download an open model that runs entirely on this Mac. Nothing you say or show it leaves your computer. Use makes it the model in use.",
            onPrimary: { isShowingOnDeviceModelDownloads = false }
        ) {
            OnDeviceLanguageModelAssistantView(
                onDeviceModelAssistant: onDeviceModelAssistant,
                providerConfigurationStore: store
            )
            Button("Add a model you already have manually…") {
                isShowingOnDeviceModelDownloads = false
                if let ollamaPreset = LanguageModelProviderCatalog.preset(withIdentifier: LocalModelServerPreset.ollama.rawValue) {
                    openAddModelSheet(with: AddLanguageModelDraft.adding(ollamaPreset))
                }
            }
            .dsGhostButtonStyle(size: .small)
        }
    }
}
