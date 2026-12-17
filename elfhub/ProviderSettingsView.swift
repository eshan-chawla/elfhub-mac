//
//  ProviderSettingsView.swift
//  elfhub
//
//  The language-model layer: the user's configured models, which one is
//  active, and adding/editing them. Adding starts from a catalog preset
//  (LanguageModelProviderCatalog) so most providers need only a key and a
//  model pick; "Detect models" lists what the account or local server has,
//  and "Test connection" sends a tiny real request. Base URL, wire format,
//  tool calling and coordinates stay under "Advanced". Keys come from
//  Settings › Accounts (`AccountKeyPicker`): saved once per service, used
//  by every model of it, and never shown back.
//
//  Adding starts from one grid with every option: the ChatGPT plan (its own
//  sign-in editor), cloud APIs, and servers on this Mac — Ollama opens the
//  download helper. Embedded in onboarding and in Settings › Models.
//

import AppKit
import SwiftUI

struct ProviderSettingsView: View {
    @ObservedObject var store: ProviderConfigurationStore
    /// Runs the Ollama download helper behind the "Ollama" tile.
    @ObservedObject var onDeviceModelAssistant: OnDeviceModelAssistant
    /// Keys are saved once per service (Settings › Accounts).
    @ObservedObject private var serviceAccountStore: ServiceAccountStore = .shared

    /// The config currently being added/edited, or nil when just listing.
    @State private var editingDraft: ProviderConfiguration?
    /// A key typed in the editor but not saved as an account yet.
    @State private var editingKeyInput: String = ""
    /// Set when the Keychain refused the key typed in the editor; the editor stays open.
    @State private var keychainErrorMessage: String?
    @State private var isEditingExisting = false
    @State private var isShowingPresetPicker = false
    @State private var isShowingAdvancedOptions = false
    @State private var detectedModelIdentifiers: [String] = []
    @State private var connectionStatusMessage: String?
    @State private var isCheckingConnection = false
    /// The ChatGPT plan's editor (sign-in, model, fallback) is open.
    @State private var isShowingChatGPTPlanEditor = false
    /// The Ollama download helper is open.
    @State private var isShowingOnDeviceModelDownloads = false
    /// The model waiting for "Remove" to be confirmed (its key stays in Accounts).
    @State private var configurationPendingRemoval: ProviderConfiguration?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let editingDraft {
                editorForm(draft: editingDraft)
            } else if isShowingChatGPTPlanEditor {
                chatGPTPlanEditorPanel
            } else if isShowingOnDeviceModelDownloads {
                onDeviceModelDownloadsPanel
            } else {
                configuredModelList
                if isShowingPresetPicker || store.configurations.isEmpty {
                    presetPicker
                } else {
                    ModelProviderAddButton(title: "Add a model") { isShowingPresetPicker = true }
                }
            }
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
                 ? "Your Elf switches to another model. Its key stays in Settings › Accounts."
                 : "Its key stays in Settings › Accounts.")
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
                    startEditing(configuration)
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
        return "\(modelText) · \(configuration.runsLocally ? "on this Mac" : "cloud")"
    }

    private func configuredModelBadges(for configuration: ProviderConfiguration) -> [ModelProviderRowBadge] {
        var badges = [ModelProviderRowBadge(
            text: configuration.supportsVision ? "sees screen" : "text only",
            tone: configuration.supportsVision ? .positive : .neutral
        )]
        if !store.isReady(configuration) {
            badges.append(ModelProviderRowBadge(text: notReadyBadgeText(for: configuration), tone: .warning))
        }
        // While the plan's limit is reached, turns go to the fallback: said
        // on the row, not only inside the plan's editor.
        if configuration.kind == .chatGPTPlan,
           LanguageModelAddChoices.isChatGPTPlanPaused(unavailableSince: store.chatGPTPlanUnavailableSince) {
            let fallbackText = store.fallbackConfiguration.map { " · using \($0.displayName)" } ?? ""
            badges.append(ModelProviderRowBadge(text: "usage limit\(fallbackText)", tone: .warning))
        }
        return badges
    }

    private func notReadyBadgeText(for configuration: ProviderConfiguration) -> String {
        if configuration.model.isEmpty { return "pick a model" }
        return configuration.kind == .chatGPTPlan ? "needs sign-in" : "needs key"
    }

    // MARK: - Preset picker

    /// Every option, always: the ChatGPT plan, cloud APIs, and this Mac.
    private var presetPicker: some View {
        ModelProviderAddPicker(onCancel: store.configurations.isEmpty ? nil : { isShowingPresetPicker = false }) {
            ForEach(LanguageModelAddChoices.groups, id: \.group) { group, choices in
                ModelProviderPresetGroup(group: group) {
                    ForEach(choices) { choice in
                        ModelProviderPresetTile(
                            title: choice.title,
                            subtitle: tileSubtitle(for: choice),
                            reservesSubtitleLine: choices.contains { tileSubtitle(for: $0) != nil }
                        ) {
                            start(choice)
                        }
                    }
                }
            }
        }
    }

    /// A tile's second line, or "key saved" when its service's key is
    /// already in Accounts (adding it then needs only a model).
    private func tileSubtitle(for choice: LanguageModelAddChoice) -> String? {
        if let subtitle = choice.subtitle { return subtitle }
        if case let .preset(preset) = choice,
           let accountProvider = ServiceAccountProvider.provider(forLanguageModelPresetIdentifier: preset.id),
           !serviceAccountStore.accounts(of: ServiceAccountKind(provider: accountProvider)).isEmpty {
            return "key saved"
        }
        return nil
    }

    private func start(_ choice: LanguageModelAddChoice) {
        isShowingPresetPicker = false
        switch choice {
        case .chatGPTPlan:
            // One plan: the tile opens its editor whether or not it's set up.
            isShowingChatGPTPlanEditor = true
        case .preset where choice.opensOnDeviceModelDownloads:
            isShowingOnDeviceModelDownloads = true
        case let .preset(preset):
            startAdding(preset.makeConfiguration())
        case .customEndpoint:
            startAdding(LanguageModelProviderCatalog.customOpenAICompatibleConfiguration())
            isShowingAdvancedOptions = true
        }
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
                    startAdding(ollamaPreset.makeConfiguration())
                }
            }
            .dsGhostButtonStyle(size: .small)
        }
    }

    // MARK: - Editor

    private func editorForm(draft: ProviderConfiguration) -> some View {
        let preset = LanguageModelProviderCatalog.preset(withIdentifier: draft.presetIdentifier)
        return VStack(alignment: .leading, spacing: 14) {
            Text(isEditingExisting ? "Edit \(draft.displayName)" : "Add \(preset?.displayName ?? "a model")")
                .font(DS.Typography.interface(size: 13, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)

            if let setupHint = preset?.setupHint {
                Text(setupHint)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // The key comes from the service's account: a key saved once (for
            // another model, speech or a voice) is used without pasting again.
            if let accountKind = ServiceAccountKind.forLanguageModel(draft) {
                AccountKeyPicker(
                    kind: accountKind,
                    chosenAccountIdentifier: ServiceAccountStore.shared.accountIdentifierShown(forLanguageModel: draft),
                    unsavedKeyInput: $editingKeyInput,
                    onChooseAccount: { chosenAccountIdentifier in editingDraft?.accountIdentifier = chosenAccountIdentifier }
                )
            }

            labeledField("Model") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        TextField("model id", text: bindingForModel())
                            .textFieldStyle(.roundedBorder)
                        Button(isCheckingConnection ? "Looking…" : "Detect models", action: detectModels)
                            .disabled(isCheckingConnection || draft.baseURL.isEmpty)
                            .pointerCursor(isEnabled: !isCheckingConnection && !draft.baseURL.isEmpty)
                            .help("List the models your key or server has")
                    }
                    if !detectedModelIdentifiers.isEmpty {
                        Picker("", selection: bindingForModel()) {
                            ForEach(detectedModelIdentifiers, id: \.self) { modelIdentifier in
                                Text(modelIdentifier).tag(modelIdentifier)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .pointerCursor()
                    }
                }
            }

            Toggle(isOn: bindingForVision()) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Model can see images (multimodal)")
                        .font(DS.Typography.interface(size: 12, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                    Text("On: elfhub shares your screen when you ask, and can point and act. Off: voice and chat only.")
                        .font(DS.Typography.interface(size: 10))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(DS.Colors.controlTint)
            .pointerCursor()

            DisclosureGroup(isExpanded: $isShowingAdvancedOptions) {
                advancedOptions(draft: draft)
                    .padding(.top, 8)
            } label: {
                Text("Advanced")
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
            }
            .pointerCursor()

            HStack(spacing: 8) {
                Button(isCheckingConnection ? "Testing…" : "Test connection", action: testConnection)
                    .disabled(isCheckingConnection || draft.model.isEmpty)
                    .pointerCursor(isEnabled: !isCheckingConnection && !draft.model.isEmpty)
                if let connectionStatusMessage {
                    Text(connectionStatusMessage)
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                        .lineLimit(2)
                }
            }

            if let keychainErrorMessage {
                Text(keychainErrorMessage)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.destructiveText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button(action: saveDraft) {
                    Text("Save")
                        .font(DS.Typography.interface(size: 13, weight: .semibold))
                        .foregroundColor(DS.Colors.textOnAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(DS.Colors.accent))
                }
                .buttonStyle(.plain)
                .pointerCursor()

                Button(action: cancelEditing) {
                    Text("Cancel")
                        .font(DS.Typography.interface(size: 13, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(DS.Colors.contrastTint.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
            .padding(.top, 4)
        }
    }

    private func advancedOptions(draft: ProviderConfiguration) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            labeledField("Name") {
                TextField("My model", text: bindingForName())
                    .textFieldStyle(.roundedBorder)
            }

            labeledField("API format") {
                Picker("", selection: bindingForKind()) {
                    // The ChatGPT plan isn't an API format you can point at
                    // another endpoint; it's set up with its own sign-in.
                    ForEach(LanguageModelProviderKind.allCases.filter { $0 != .chatGPTPlan }) { kind in
                        Text(kind.displayLabel).tag(kind)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .pointerCursor()
            }

            labeledField("Base URL") {
                VStack(alignment: .leading, spacing: 2) {
                    TextField(draft.kind.exampleBaseURL, text: bindingForBaseURL())
                        .textFieldStyle(.roundedBorder)
                    Text(draft.kind.exampleBaseURL)
                        .font(DS.Typography.interface(size: 10))
                        .foregroundColor(DS.Colors.textTertiary)
                }
            }

            Toggle(isOn: bindingForToolCalling()) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Use tool calling for pointing and actions")
                        .font(DS.Typography.interface(size: 12, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                    Text("off = the model writes short text tags instead (works with every model)")
                        .font(DS.Typography.interface(size: 10))
                        .foregroundColor(DS.Colors.textTertiary)
                }
            }
            .tint(DS.Colors.controlTint)
            .pointerCursor()

            if draft.kind != .anthropic {
                labeledField("Screen coordinates") {
                    VStack(alignment: .leading, spacing: 2) {
                        Picker("", selection: bindingForCoordinateConvention()) {
                            ForEach(ModelCoordinateConvention.allCases) { coordinateConvention in
                                Text(coordinateConvention.displayLabel).tag(coordinateConvention)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .pointerCursor()
                        Text("How this model names screen positions. Gemini uses 0–999; Qwen3-VL uses 0–1000; most others use pixels.")
                            .font(DS.Typography.interface(size: 10))
                            .foregroundColor(DS.Colors.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func labeledField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(DS.Typography.interface(size: 10, weight: .semibold))
                .foregroundColor(DS.Colors.textTertiary)
            content()
        }
    }

    // MARK: - Editing actions

    private func startAdding(_ newConfiguration: ProviderConfiguration) {
        editingDraft = newConfiguration
        editingKeyInput = ""
        isEditingExisting = false
        isShowingPresetPicker = false
        isShowingAdvancedOptions = newConfiguration.presetIdentifier == nil
        resetConnectionState()
    }

    private func startEditing(_ configuration: ProviderConfiguration) {
        editingDraft = configuration
        editingKeyInput = ""
        isEditingExisting = true
        isShowingAdvancedOptions = false
        resetConnectionState()
    }

    private func cancelEditing() {
        editingDraft = nil
        editingKeyInput = ""
        resetConnectionState()
    }

    private func resetConnectionState() {
        detectedModelIdentifiers = []
        connectionStatusMessage = nil
        keychainErrorMessage = nil
        isCheckingConnection = false
    }

    /// The key to use for detect/test: what's typed now, else the account's.
    private func effectiveAPIKey(for draft: ProviderConfiguration) -> String? {
        let trimmedKeyInput = editingKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedKeyInput.isEmpty ? serviceAccountStore.key(forLanguageModel: draft) : trimmedKeyInput
    }

    private func detectModels() {
        guard let draft = editingDraft else { return }
        isCheckingConnection = true
        connectionStatusMessage = "Looking for models…"
        Task { @MainActor in
            do {
                let modelIdentifiers = try await LocalModelServerDiscovery.listModelIdentifiers(
                    for: draft,
                    apiKey: effectiveAPIKey(for: draft)
                )
                detectedModelIdentifiers = modelIdentifiers
                if editingDraft?.model.isEmpty == true, let firstModelIdentifier = modelIdentifiers.first {
                    editingDraft?.model = firstModelIdentifier
                }
                connectionStatusMessage = modelIdentifiers.isEmpty
                    ? "Connected, but no models were listed."
                    : (modelIdentifiers.count == 1 ? "Found 1 model." : "Found \(modelIdentifiers.count) models.")
            } catch let LanguageModelProviderError.httpError(statusCode, body) where statusCode == 401 || statusCode == 403
                        || (draft.kind == .gemini && ServiceAccountKeyCheck.isGeminiInvalidKeyAnswer(statusCode: statusCode, responseData: Data(body.utf8))) {
                connectionStatusMessage = "The key was rejected. Check it and try again."
            } catch {
                connectionStatusMessage = draft.runsLocally
                    ? "Couldn't reach the server. Is it running?"
                    : "Couldn't list models: \(error.localizedDescription.prefix(100))"
            }
            isCheckingConnection = false
        }
    }

    private func testConnection() {
        guard let draft = editingDraft else { return }
        isCheckingConnection = true
        connectionStatusMessage = nil
        Task { @MainActor in
            do {
                let reply = try await LocalModelServerDiscovery.testConnection(
                    configuration: draft,
                    apiKey: effectiveAPIKey(for: draft)
                )
                connectionStatusMessage = "Works. The model replied: \"\(reply.prefix(40))\""
            } catch {
                connectionStatusMessage = "Failed: \(error.localizedDescription.prefix(120))"
            }
            isCheckingConnection = false
        }
    }

    private func saveDraft() {
        guard let editingDraft else { return }
        // A key typed but not saved yet becomes the service's account now.
        do {
            try store.upsert(editingDraft, apiKey: editingKeyInput)
        } catch {
            keychainErrorMessage = error.localizedDescription
            return
        }
        keychainErrorMessage = nil
        // Newly added providers become active for convenience.
        if !isEditingExisting {
            store.setActiveConfiguration(id: editingDraft.id)
        }
        self.editingDraft = nil
        editingKeyInput = ""
    }

    // MARK: - Bindings into the draft

    private func bindingForKind() -> Binding<LanguageModelProviderKind> {
        Binding(get: { editingDraft?.kind ?? .openAICompatible },
                set: { newKind in
                    editingDraft?.kind = newKind
                    editingDraft?.coordinateConvention = newKind.defaultCoordinateConvention
                    editingDraft?.supportsToolCalling = newKind.defaultSupportsToolCalling
                })
    }
    private func bindingForName() -> Binding<String> {
        Binding(get: { editingDraft?.displayName ?? "" }, set: { editingDraft?.displayName = $0 })
    }
    private func bindingForBaseURL() -> Binding<String> {
        Binding(get: { editingDraft?.baseURL ?? "" }, set: { editingDraft?.baseURL = $0 })
    }
    private func bindingForModel() -> Binding<String> {
        Binding(get: { editingDraft?.model ?? "" }, set: { editingDraft?.model = $0 })
    }
    private func bindingForVision() -> Binding<Bool> {
        Binding(get: { editingDraft?.supportsVision ?? true }, set: { editingDraft?.supportsVision = $0 })
    }
    private func bindingForToolCalling() -> Binding<Bool> {
        Binding(get: { editingDraft?.supportsToolCalling ?? false }, set: { editingDraft?.supportsToolCalling = $0 })
    }
    private func bindingForCoordinateConvention() -> Binding<ModelCoordinateConvention> {
        Binding(get: { editingDraft?.coordinateConvention ?? .imagePixels }, set: { editingDraft?.coordinateConvention = $0 })
    }
}
