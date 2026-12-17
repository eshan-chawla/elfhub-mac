//
//  AddLanguageModelSheet.swift
//  elfhub
//
//  "Add a model" as one sheet: Choose (one search box that also takes a
//  pasted address or key) → Connect (a custom address with its key right
//  under it, or a provider's key) → Pick a model (the listed chat models,
//  or type an ID; Advanced holds the name, capabilities, format, address
//  and coordinates). Saving a new or changed OpenAI-compatible model first
//  runs the capability check, which sets "uses tools" and "sees your
//  screen" from the model itself. Editing a saved model opens on the model
//  step.
//
//  The views only render `AddLanguageModelDraft` and call its functions.
//  `AddLanguageModelSheet` holds the state, the header and footer, and
//  every request; each step is its own view below. It reaches the network
//  only when the user presses Continue, Add model or Save — and, when
//  editing, lists the saved model's service once on opening — and only the
//  service the user chose.
//

import SwiftUI

/// Opens the sheet. A new id each time, so every opening starts fresh.
struct AddLanguageModelSheetRequest: Identifiable {
    let id = UUID()
    let initialDraft: AddLanguageModelDraft
}

struct AddLanguageModelSheet: View {
    @ObservedObject var store: ProviderConfigurationStore
    let initialDraft: AddLanguageModelDraft
    let onChooseChatGPTPlan: () -> Void
    let onChooseOllamaDownloads: () -> Void
    let onClose: () -> Void

    /// Observed so a key saved meanwhile (the key picker's own Save) updates
    /// the connection summary.
    @ObservedObject private var serviceAccountStore: ServiceAccountStore = .shared

    @State private var draft: AddLanguageModelDraft
    @State private var searchText = ""
    /// The model list request or the capability check in flight; leaving a
    /// step or closing the sheet cancels it.
    @State private var runningNetworkTask: Task<Void, Never>?
    /// "Looking for models…" or the capability check's stage, while one runs.
    @State private var progressText: String?
    @State private var connectionProblemMessage: String?
    @State private var capabilityCheckProblemMessage: String?
    /// Set when the Keychain refused the key; the sheet stays open with it.
    @State private var keychainErrorMessage: String?
    /// Shown for a moment after a checked model is saved, so the user sees
    /// what the check decided before the sheet closes.
    @State private var capabilityCheckResultLine: String?
    @State private var modelFilterText = ""
    @State private var isShowingModelIdentifierField = false
    @State private var isShowingAdvancedOptions = false
    @State private var measuredStepFieldsHeight: CGFloat = 0
    /// Set by Cancel (and Esc) so nothing saves after it; see `cancelAndClose`.
    @State private var userCancellation = AddLanguageModelSheetUserCancellation()

    private static let sheetWidth: CGFloat = 520
    /// Keeps the whole sheet under about 600 points; taller fields scroll.
    private static let maximumStepFieldsHeight: CGFloat = 420
    /// Room around the fields for their focus rings, which a scroll view would clip.
    private static let focusRingAllowance: CGFloat = 3

    init(
        store: ProviderConfigurationStore,
        initialDraft: AddLanguageModelDraft,
        onChooseChatGPTPlan: @escaping () -> Void,
        onChooseOllamaDownloads: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.store = store
        self.initialDraft = initialDraft
        self.onChooseChatGPTPlan = onChooseChatGPTPlan
        self.onChooseOllamaDownloads = onChooseOllamaDownloads
        self.onClose = onClose
        _draft = State(initialValue: initialDraft)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            switch draft.step {
            case .choose:
                AddLanguageModelChooseStep(
                    searchText: $searchText,
                    onChoose: { chosenSearchResult in choose(chosenSearchResult) }
                )
            case .connect, .pickModel:
                scrollingStepFields
                stepFooter
            }
        }
        .padding(20)
        .frame(width: Self.sheetWidth)
        .background(DS.Colors.background)
        .onAppear(perform: listModelsOfSavedModelInBackground)
        // A backstop: Cancel already stopped it, but the sheet can close other ways.
        .onDisappear { runningNetworkTask?.cancel() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            if showsBackButton {
                Button(action: goBack) {
                    Label("Back", systemImage: "chevron.left")
                }
                .dsGhostButtonStyle(size: .small)
                // The model is already saved while the check's result shows.
                .disabled(capabilityCheckResultLine != nil)
            }
            Text(title)
                .font(DS.Typography.headingSmall)
                .foregroundColor(DS.Colors.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button("Cancel", action: cancelAndClose)
                .dsGhostButtonStyle(size: .small)
                .keyboardShortcut(.cancelAction)
        }
    }

    private var title: String {
        if draft.isEditingExisting {
            return "Edit \(draft.originalConfiguration?.displayName ?? draft.configuration.displayName)"
        }
        switch draft.step {
        case .choose: return "Add a model"
        case .connect: return "Connect to \(draft.connectedCatalogPreset?.displayName ?? "a custom URL")"
        case .pickModel: return "Choose a model"
        }
    }

    private var showsBackButton: Bool {
        switch draft.step {
        case .choose: return false
        case .connect: return true
        // Editing opens on this step, so there's nothing behind it.
        case .pickModel: return !draft.isEditingExisting
        }
    }

    // MARK: - Choosing a row

    private func choose(_ searchResult: LanguageModelAddSearchResult) {
        switch searchResult {
        case let .pastedAddress(normalizedAddress):
            startConnecting(AddLanguageModelDraft.forPastedAddress(normalizedAddress))
        case let .pastedKey(provider, pastedKey):
            guard let preset = LanguageModelProviderCatalog.preset(withIdentifier: provider.languageModelPresetIdentifier) else { return }
            // The key now lives in the key field; Back shouldn't show it again in plain text.
            searchText = ""
            startConnecting(AddLanguageModelDraft.adding(preset, prefilledKey: pastedKey))
        case .keyNotForLanguageModels:
            return
        case let .choice(choice):
            choose(choice)
        }
    }

    private func choose(_ choice: LanguageModelAddChoice) {
        switch choice {
        case .chatGPTPlan:
            onChooseChatGPTPlan()
        case .preset where choice.opensOnDeviceModelDownloads:
            onChooseOllamaDownloads()
        case let .preset(preset):
            startConnecting(AddLanguageModelDraft.adding(preset))
        case .customEndpoint:
            startConnecting(AddLanguageModelDraft.addingCustomAddress())
        }
    }

    /// A new choice starts clean: nothing left open or filtered from one tried before.
    private func startConnecting(_ connectingDraft: AddLanguageModelDraft) {
        draft = connectingDraft
        modelFilterText = ""
        isShowingModelIdentifierField = false
        isShowingAdvancedOptions = false
        clearMessages()
    }

    // MARK: - Connect and Pick a model share one scrolling area

    /// Sized to its fields up to a limit, then scrolls (Advanced opened on a long model list).
    private var scrollingStepFields: some View {
        ScrollView(.vertical, showsIndicators: measuredStepFieldsHeight > Self.maximumStepFieldsHeight) {
            Group {
                if draft.step == .connect {
                    AddLanguageModelConnectStepFields(draft: $draft, onFieldEdited: clearMessages)
                } else {
                    AddLanguageModelPickModelStepFields(
                        draft: $draft,
                        modelFilterText: $modelFilterText,
                        isShowingModelIdentifierField: $isShowingModelIdentifierField,
                        isShowingAdvancedOptions: $isShowingAdvancedOptions,
                        connectionSummaryText: connectionSummaryText,
                        onChangeConnection: goToConnect,
                        onFieldEdited: clearMessages
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Self.focusRingAllowance)
            .background(
                GeometryReader { fieldsGeometry in
                    Color.clear.preference(key: AddLanguageModelStepFieldsHeightKey.self, value: fieldsGeometry.size.height)
                }
            )
            // Nothing changes under a running request; Cancel and Back stay available.
            .disabled(isBusy)
        }
        .frame(height: min(measuredStepFieldsHeight, Self.maximumStepFieldsHeight))
        .padding(-Self.focusRingAllowance)
        .onPreferenceChange(AddLanguageModelStepFieldsHeightKey.self) { fieldsHeight in
            measuredStepFieldsHeight = fieldsHeight
        }
    }

    /// "xAI (Grok) · key …a1b2", "api.example.com · no key". Only a key's
    /// last four characters, as everywhere else.
    private var connectionSummaryText: String {
        let serviceName = draft.connectedCatalogPreset?.displayName
            ?? ModelEndpointAddress.host(of: draft.configuration.baseURL)
            ?? draft.configuration.baseURL
        let keyText = keyForRequests.map { "key \(ServiceAccountResolver.keyEnding($0))" } ?? "no key"
        return "\(serviceName) · \(keyText)"
    }

    // MARK: - Listing models

    private func continueFromConnect() {
        draft.applyAddressInput()
        let candidateBaseURLs = draft.listingBaseURLCandidates
        let configurationToList = draft.configuration
        let apiKeyForRequests = keyForRequests
        clearMessages()
        runningNetworkTask?.cancel()
        progressText = "Looking for models…"
        runningNetworkTask = Task { @MainActor in
            var firstBaseURLThatListedNoModels: String?
            var failedAttempts: [(baseURL: String, error: Error)] = []
            for candidateBaseURL in candidateBaseURLs {
                var candidateConfiguration = configurationToList
                candidateConfiguration.baseURL = candidateBaseURL
                do {
                    let modelIdentifiers = try await LocalModelServerDiscovery.listModelIdentifiers(
                        for: candidateConfiguration,
                        apiKey: apiKeyForRequests
                    )
                    if Task.isCancelled { return }
                    if !modelIdentifiers.isEmpty {
                        showListedModels(modelIdentifiers, workingBaseURL: candidateBaseURL)
                        return
                    }
                    // A web page at the bare host can answer with nothing; the
                    // next address (".../v1") may be the real API.
                    if firstBaseURLThatListedNoModels == nil {
                        firstBaseURLThatListedNoModels = candidateBaseURL
                    }
                } catch {
                    if Task.isCancelled { return }
                    failedAttempts.append((baseURL: candidateBaseURL, error: error))
                }
            }

            if let firstBaseURLThatListedNoModels {
                showListedModels([], workingBaseURL: firstBaseURLThatListedNoModels)
                return
            }
            progressText = nil
            connectionProblemMessage = Self.mostUsefulConnectionProblemMessage(
                for: failedAttempts,
                fallbackBaseURL: configurationToList.baseURL,
                runsLocally: configurationToList.runsLocally
            )
        }
    }

    /// When "address" and "address/v1" both fail, a 404 only says that guess
    /// was wrong; the other answer (a rejected key, no connection) says what to fix.
    private static func mostUsefulConnectionProblemMessage(
        for failedAttempts: [(baseURL: String, error: Error)],
        fallbackBaseURL: String,
        runsLocally: Bool
    ) -> String {
        let mostUsefulFailedAttempt = failedAttempts.first { failedAttempt in
            if let providerError = failedAttempt.error as? LanguageModelProviderError,
               case let .httpError(statusCode, _) = providerError,
               statusCode == 404 {
                return false
            }
            return true
        } ?? failedAttempts.first
        guard let mostUsefulFailedAttempt else {
            return ModelConnectionProblem.message(
                for: LanguageModelProviderError.missingConfiguration("invalid base URL"),
                baseURL: fallbackBaseURL,
                runsLocally: runsLocally
            )
        }
        return ModelConnectionProblem.message(
            for: mostUsefulFailedAttempt.error,
            baseURL: mostUsefulFailedAttempt.baseURL,
            runsLocally: runsLocally
        )
    }

    private func showListedModels(_ modelIdentifiers: [String], workingBaseURL: String) {
        draft.applyDetectedModels(modelIdentifiers, workingBaseURL: workingBaseURL)
        progressText = nil
        modelFilterText = ""
        // A typed or saved model the list doesn't have stays in view in the
        // field, rather than seeming lost.
        let currentModelIdentifier = draft.configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        isShowingModelIdentifierField = !currentModelIdentifier.isEmpty
            && !draft.detectedModelIdentifiers.contains(currentModelIdentifier)
    }

    /// Editing opens on the model step; its list is fetched once in the
    /// background. A failure says nothing: the saved model is in the field.
    private func listModelsOfSavedModelInBackground() {
        guard draft.isEditingExisting, draft.step == .pickModel else { return }
        let configurationToList = draft.configuration
        let apiKeyForRequests = keyForRequests
        runningNetworkTask = Task { @MainActor in
            guard let modelIdentifiers = try? await LocalModelServerDiscovery.listModelIdentifiers(
                for: configurationToList,
                apiKey: apiKeyForRequests
            ) else { return }
            // A late answer must not pull the user back from Connect or
            // replace the list of an address they changed meanwhile.
            guard !Task.isCancelled,
                  draft.step == .pickModel,
                  draft.configuration.baseURL == configurationToList.baseURL else { return }
            showListedModels(modelIdentifiers, workingBaseURL: configurationToList.baseURL)
        }
    }

    // MARK: - Footer

    private var stepFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            if draft.step == .connect, let connectionProblemMessage {
                problemText(connectionProblemMessage)
                Button("Type the model ID instead") {
                    draft.skipToTypingModelIdentifier()
                    clearMessages()
                }
                .dsGhostButtonStyle(size: .small)
            }
            if draft.step == .pickModel, let capabilityCheckProblemMessage {
                problemText(capabilityCheckProblemMessage)
            }
            if let keychainErrorMessage {
                problemText(keychainErrorMessage)
            }

            HStack(spacing: 8) {
                statusLine
                Spacer(minLength: 8)
                if draft.step == .connect {
                    Button("Continue", action: continueFromConnect)
                        .dsPrimaryButtonStyle()
                        .keyboardShortcut(.defaultAction)
                        .disabled(!draft.canContinueFromConnect || isBusy)
                } else {
                    if capabilityCheckProblemMessage != nil {
                        Button("Save anyway", action: saveDraftAndClose)
                            .dsSecondaryButtonStyle()
                            .disabled(isBusy)
                    }
                    Button(draft.isEditingExisting ? "Save" : "Add model", action: saveCheckingCapabilitiesFirst)
                        .dsPrimaryButtonStyle()
                        .keyboardShortcut(.defaultAction)
                        .disabled(!draft.canSave || isBusy)
                }
            }
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        if let progressText {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(progressText)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
            }
        } else if let capabilityCheckResultLine {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(DS.Colors.success)
                Text(capabilityCheckResultLine)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
            }
        }
    }

    /// Full and selectable, so the service's own words can be read or copied.
    private func problemText(_ message: String) -> some View {
        Text(message)
            .font(DS.Typography.interface(size: 12))
            .foregroundColor(DS.Colors.destructiveText)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Saving

    private func saveCheckingCapabilitiesFirst() {
        // A pasted model id often carries a space or newline the service would reject.
        draft.configuration.model = draft.configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        clearMessages()
        guard draft.needsCapabilityCheckOnSave else {
            saveDraftAndClose()
            return
        }

        let configurationToCheck = draft.configuration
        let capabilityChecker = ModelCapabilityChecker.live(apiKey: keyForRequests)
        // Captured now, while the sheet is on screen: once it's gone its state
        // can't be read, and this request may still answer.
        let userCancellation = self.userCancellation
        runningNetworkTask?.cancel()
        progressText = Self.checkStageProgressText(for: .answering)
        runningNetworkTask = Task { @MainActor in
            do {
                let capabilityCheckResult = try await capabilityChecker.check(configurationToCheck) { checkStage in
                    progressText = Self.checkStageProgressText(for: checkStage)
                }
                // A save must never follow Cancel, even if the last answer
                // arrived before the cancellation reached this request.
                if Task.isCancelled || userCancellation.hasUserCancelled { return }
                draft.applyCapabilityCheckResult(capabilityCheckResult)
                progressText = nil
                guard saveDraft() else { return }
                capabilityCheckResultLine = Self.capabilityCheckResultText(for: draft.configuration)
                try? await Task.sleep(for: .seconds(1))
                // Cancelled only by the sheet closing, which already happened.
                if Task.isCancelled || userCancellation.hasUserCancelled { return }
                onClose()
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                progressText = nil
                capabilityCheckProblemMessage = ModelConnectionProblem.message(
                    for: error,
                    baseURL: configurationToCheck.baseURL,
                    runsLocally: configurationToCheck.runsLocally
                )
            }
        }
    }

    private func saveDraftAndClose() {
        if saveDraft() {
            onClose()
        }
    }

    /// A key typed here becomes the service's account now (none for a model
    /// that takes no key); new models become the one in use. False, with the
    /// Keychain's reason shown, when the key couldn't be saved, and after Cancel.
    private func saveDraft() -> Bool {
        guard !userCancellation.hasUserCancelled else { return false }
        do {
            try store.upsert(draft.configuration, apiKey: draft.modelNeedsNoKey ? "" : draft.keyInput)
        } catch {
            keychainErrorMessage = error.localizedDescription
            return false
        }
        if !draft.isEditingExisting {
            store.setActiveConfiguration(id: draft.configuration.id)
        }
        return true
    }

    private static func checkStageProgressText(for checkStage: ModelCapabilityCheckStage) -> String {
        switch checkStage {
        case .answering: return "Checking it answers…"
        case .usingTools: return "Checking tools…"
        case .seeingImages: return "Checking images…"
        }
    }

    /// What was saved, which is the check's answer unless the user set it.
    private static func capabilityCheckResultText(for configuration: ProviderConfiguration) -> String {
        [
            "Works",
            configuration.supportsToolCalling ? "uses tools" : "no tools",
            configuration.supportsVision ? "sees your screen" : "text only",
        ].joined(separator: " · ")
    }

    // MARK: - Navigation and shared state

    private func goBack() {
        switch draft.step {
        case .choose:
            return
        case .connect:
            stopRunningNetworkTask()
            clearMessages()
            if draft.isEditingExisting {
                draft.step = .pickModel
            } else {
                draft = AddLanguageModelDraft.choosing()
            }
        case .pickModel:
            goToConnect()
        }
    }

    /// Stops any request before closing. Closing alone only cancels it once
    /// the sheet is gone, and a check answering in between would save the
    /// model (and make it the one in use) after the user said Cancel.
    private func cancelAndClose() {
        userCancellation.hasUserCancelled = true
        stopRunningNetworkTask()
        onClose()
    }

    private func goToConnect() {
        stopRunningNetworkTask()
        clearMessages()
        draft.step = .connect
    }

    private func stopRunningNetworkTask() {
        runningNetworkTask?.cancel()
        runningNetworkTask = nil
        progressText = nil
    }

    private func clearMessages() {
        connectionProblemMessage = nil
        capabilityCheckProblemMessage = nil
        keychainErrorMessage = nil
    }

    private var isBusy: Bool {
        progressText != nil || capabilityCheckResultLine != nil
    }

    /// What the sheet's own requests send: the key typed here, else the saved
    /// one this model would use; none for a model that takes no key, as in
    /// chats. Never logged or shown beyond its ending.
    private var keyForRequests: String? {
        guard !draft.modelNeedsNoKey else { return nil }
        let trimmedKeyInput = draft.keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKeyInput.isEmpty {
            return trimmedKeyInput
        }
        return serviceAccountStore.key(forLanguageModel: draft.configuration)
    }
}

// MARK: - What the steps read from the draft

fileprivate extension AddLanguageModelDraft {
    /// The catalog provider being connected, or nil for a custom address.
    var connectedCatalogPreset: LanguageModelProviderPreset? {
        isCustomAddress ? nil : LanguageModelProviderCatalog.preset(withIdentifier: configuration.presetIdentifier)
    }

    /// A cloud provider's address is fixed; custom addresses and servers on
    /// this Mac (which may run on another port) can be typed.
    var showsAddressField: Bool {
        connectedCatalogPreset?.category != .cloudAPI
    }

    /// Chats send no key when `requiresAPIKey` is false — an OpenAI-compatible
    /// server on this Mac (Claude and Gemini formats always take one, even
    /// there) — so the sheet then neither asks for one nor sends or saves one.
    /// The same condition as `ServiceAccountKind.forLanguageModel` being nil.
    var modelNeedsNoKey: Bool {
        !configuration.requiresAPIKey
    }
}

// MARK: - Choose step

/// One search box over every option; it also recognises a pasted address or key.
private struct AddLanguageModelChooseStep: View {
    @Binding var searchText: String
    let onChoose: (LanguageModelAddSearchResult) -> Void

    /// Observed so the "key saved" badges follow keys saved elsewhere.
    @ObservedObject private var serviceAccountStore: ServiceAccountStore = .shared
    @FocusState private var isSearchFieldFocused: Bool

    private static let choiceListHeight: CGFloat = 380

    var body: some View {
        let searchOutcome = LanguageModelAddSearch.outcome(forSearchText: searchText)
        VStack(alignment: .leading, spacing: 10) {
            TextField("Search, or paste a URL or key", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .focused($isSearchFieldFocused)
                .onSubmit { chooseFirstSearchResult(in: searchOutcome) }
                .onAppear { isSearchFieldFocused = true }

            if let subscriptionNote = searchOutcome.note {
                Text(subscriptionNote)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // A fixed height, so the sheet doesn't jump while the user types.
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if isSearchTextEmpty {
                        groupedChoiceRows
                    } else {
                        ForEach(searchOutcome.results) { searchResult in
                            searchResultRow(searchResult)
                        }
                    }
                }
            }
            .frame(height: Self.choiceListHeight)
        }
    }

    private var isSearchTextEmpty: Bool {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Custom URL first (the option people couldn't find), then each group under its label.
    @ViewBuilder
    private var groupedChoiceRows: some View {
        choiceRow(LanguageModelAddChoices.customEndpointChoice)
        ForEach(LanguageModelAddChoices.groups, id: \.group) { group, choices in
            Text(group.displayTitle)
                .dsLabelStyle()
                .foregroundColor(DS.Colors.textTertiary)
                .padding(.top, 8)
            ForEach(choices) { choice in
                choiceRow(choice)
            }
        }
    }

    @ViewBuilder
    private func searchResultRow(_ searchResult: LanguageModelAddSearchResult) -> some View {
        switch searchResult {
        case let .pastedAddress(normalizedAddress):
            AddLanguageModelChoiceRow(title: "Use this address", detail: normalizedAddress) {
                onChoose(searchResult)
            }
        case let .pastedKey(provider, _):
            // Only the service is shown, never the key.
            AddLanguageModelChoiceRow(
                title: "Use this \(provider.displayName) key",
                detail: "Saved to your Keychain when you add the model"
            ) {
                onChoose(searchResult)
            }
        case let .keyNotForLanguageModels(recognizedKey):
            AddLanguageModelKeyNotice(text: Self.noticeText(forKeyNotForLanguageModels: recognizedKey))
        case let .choice(choice):
            choiceRow(choice)
        }
    }

    private func choiceRow(_ choice: LanguageModelAddChoice) -> some View {
        AddLanguageModelChoiceRow(
            title: choice.title,
            detail: choice.summary,
            badgeText: hasSavedKey(for: choice) ? "key saved" : nil
        ) {
            onChoose(.choice(choice))
        }
    }

    private func hasSavedKey(for choice: LanguageModelAddChoice) -> Bool {
        guard case let .preset(preset) = choice,
              let accountProvider = ServiceAccountProvider.provider(forLanguageModelPresetIdentifier: preset.id) else { return false }
        return !serviceAccountStore.accounts(of: ServiceAccountKind(provider: accountProvider)).isEmpty
    }

    private static func noticeText(forKeyNotForLanguageModels recognizedKey: RecognizedServiceKey) -> String {
        switch recognizedKey {
        case .grokBuildAgentKey:
            return "This is a Cursor / Grok Build key. It runs Grok Build's agents, not models — use an xAI API key for Grok."
        case .service(.elevenLabs):
            return "This is an ElevenLabs key — it's for speech and voices (Settings › Models › Speech-to-text or Voice)."
        case let .service(provider):
            return "This is a \(provider.displayName) key — it isn't for language models."
        }
    }

    /// Return in the search field takes the first row that leads somewhere,
    /// so a pasted address or key needs no extra click.
    private func chooseFirstSearchResult(in searchOutcome: LanguageModelAddSearchOutcome) {
        guard !isSearchTextEmpty else { return }
        let firstChoosableResult = searchOutcome.results.first { searchResult in
            if case .keyNotForLanguageModels = searchResult { return false }
            return true
        }
        if let firstChoosableResult {
            onChoose(firstChoosableResult)
        }
    }
}

// MARK: - Connect step

/// A typed address with its key right under it, or a cloud provider's key.
private struct AddLanguageModelConnectStepFields: View {
    @Binding var draft: AddLanguageModelDraft
    let onFieldEdited: () -> Void

    /// Observed so the note about a typed key follows keys saved meanwhile.
    @ObservedObject private var serviceAccountStore: ServiceAccountStore = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let setupHint = draft.connectedCatalogPreset?.setupHint {
                Text(setupHint)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if draft.showsAddressField {
                AddLanguageModelLabeledField(label: "Address") {
                    AddLanguageModelAddressField(draft: $draft, onFieldEdited: onFieldEdited)
                }
                // The key sits right under the address, never behind another
                // step; a model that takes no key isn't asked for one.
                if !draft.modelNeedsNoKey {
                    keyFieldForTypedAddress
                    if draft.isCustomAddress {
                        Text("Leave empty if the server needs none.")
                            .font(DS.Typography.interface(size: 11))
                            .foregroundColor(DS.Colors.textTertiary)
                    }
                }
            } else if let accountKind = keyPickerAccountKind {
                accountKeyPicker(for: accountKind)
            }

            typedKeyBehindSavedKeyNote
        }
    }

    @ViewBuilder
    private var keyFieldForTypedAddress: some View {
        if let accountKind = keyPickerAccountKind {
            accountKeyPicker(for: accountKind)
        } else {
            // Before the address has a host there's no service to file a key
            // under; what's typed here moves into the key picker once it does.
            AddLanguageModelLabeledField(label: "API key") {
                SecureField("API key", text: $draft.keyInput)
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    /// The accounts the key picker offers: the provider's, or the typed
    /// address's service or host; none for a model that takes no key.
    private var keyPickerAccountKind: ServiceAccountKind? {
        if !draft.showsAddressField {
            return ServiceAccountKind.forLanguageModel(draft.configuration)
        }
        if draft.modelNeedsNoKey {
            return nil
        }
        return ServiceAccountKind.forBaseURL(draft.configuration.baseURL)
    }

    private func accountKeyPicker(for accountKind: ServiceAccountKind) -> some View {
        AccountKeyPicker(
            kind: accountKind,
            // The account requests would use, so a model saved before accounts shows its own key.
            chosenAccountIdentifier: serviceAccountStore.accountIdentifierShown(forLanguageModel: draft.configuration),
            unsavedKeyInput: $draft.keyInput,
            onChooseAccount: { chosenAccountIdentifier in draft.configuration.accountIdentifier = chosenAccountIdentifier }
        )
    }

    /// When the service already has a saved key, the picker shows that one
    /// and hides the typed or pasted key — which is the one that gets used.
    @ViewBuilder
    private var typedKeyBehindSavedKeyNote: some View {
        let trimmedKeyInput = draft.keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKeyInput.isEmpty,
           let accountKind = keyPickerAccountKind,
           !serviceAccountStore.accounts(of: accountKind).isEmpty {
            Text("Uses the key you entered (\(ServiceAccountResolver.keyEnding(trimmedKeyInput))).")
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textTertiary)
        }
    }
}

// MARK: - Pick a model step

/// The listed chat models (or a typed ID) and, under Advanced, everything else.
private struct AddLanguageModelPickModelStepFields: View {
    @Binding var draft: AddLanguageModelDraft
    @Binding var modelFilterText: String
    @Binding var isShowingModelIdentifierField: Bool
    @Binding var isShowingAdvancedOptions: Bool
    let connectionSummaryText: String
    let onChangeConnection: () -> Void
    let onFieldEdited: () -> Void

    private static let maximumModelListHeight: CGFloat = 260
    private static let modelCountThatShowsFilter = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            connectionSummaryRow

            if draft.detectedModelIdentifiers.count > Self.modelCountThatShowsFilter {
                TextField("Filter models", text: $modelFilterText)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
            }

            if !draft.detectedModelIdentifiers.isEmpty {
                detectedModelList
            }

            modelIdentifierEntry
            advancedOptions
        }
    }

    private var connectionSummaryRow: some View {
        HStack(spacing: 8) {
            Text(connectionSummaryText)
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button("Change", action: onChangeConnection)
                .dsGhostButtonStyle(size: .small)
        }
    }

    private var trimmedModelFilterText: String {
        modelFilterText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredModelIdentifiers: [String] {
        guard !trimmedModelFilterText.isEmpty else { return draft.detectedModelIdentifiers }
        return draft.detectedModelIdentifiers.filter { $0.localizedCaseInsensitiveContains(trimmedModelFilterText) }
    }

    @ViewBuilder
    private var detectedModelList: some View {
        let shownModelIdentifiers = filteredModelIdentifiers
        if shownModelIdentifiers.isEmpty {
            Text("No model matches “\(trimmedModelFilterText)”.")
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textTertiary)
        } else {
            // An explicit height: a scroll view inside the sheet doesn't size itself to its rows.
            let listContentHeight = CGFloat(shownModelIdentifiers.count)
                * (AddLanguageModelIdentifierRow.rowHeight + AddLanguageModelIdentifierRow.rowSpacing)
                + AddLanguageModelIdentifierRow.listPadding * 2
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AddLanguageModelIdentifierRow.rowSpacing) {
                    ForEach(shownModelIdentifiers, id: \.self) { modelIdentifier in
                        AddLanguageModelIdentifierRow(
                            modelIdentifier: modelIdentifier,
                            isSelected: draft.configuration.model == modelIdentifier,
                            onSelect: { modelIdentifierBinding.wrappedValue = modelIdentifier }
                        )
                    }
                }
                .padding(AddLanguageModelIdentifierRow.listPadding)
            }
            .frame(height: min(listContentHeight, Self.maximumModelListHeight))
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .fill(DS.Colors.surface1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .strokeBorder(DS.Colors.borderSubtle, lineWidth: 1)
            )
        }
    }

    @ViewBuilder
    private var modelIdentifierEntry: some View {
        if draft.detectedModelIdentifiers.isEmpty || isShowingModelIdentifierField {
            AddLanguageModelLabeledField(label: "Model ID") {
                TextField("model id", text: modelIdentifierBinding)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
            }
        } else {
            Button(action: { isShowingModelIdentifierField = true }) {
                Text("Not listed? Type its ID")
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.accentText)
            }
            .buttonStyle(.plain)
            .pointerCursor()
        }
    }

    /// A different model is a different question for the capability check,
    /// so its last problem no longer applies.
    private var modelIdentifierBinding: Binding<String> {
        Binding(
            get: { draft.configuration.model },
            set: { chosenModelIdentifier in
                draft.configuration.model = chosenModelIdentifier
                onFieldEdited()
            }
        )
    }

    // MARK: Advanced

    /// A plain button rather than a DisclosureGroup, so only the header shows
    /// the pointing hand and the fields keep their text cursor.
    private var advancedOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: { isShowingAdvancedOptions.toggle() }) {
                HStack(spacing: 4) {
                    Image(systemName: isShowingAdvancedOptions ? "chevron.down" : "chevron.right")
                        .font(DS.Typography.interface(size: 10, weight: .semibold))
                        .frame(width: 12)
                    Text("Advanced")
                        .font(DS.Typography.interface(size: 12, weight: .medium))
                }
                .foregroundColor(DS.Colors.textSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .accessibilityValue(isShowingAdvancedOptions ? "Expanded" : "Collapsed")

            if isShowingAdvancedOptions {
                advancedOptionFields
            }
        }
    }

    private var advancedOptionFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            AddLanguageModelLabeledField(label: "Name") {
                TextField("Name", text: displayNameBinding)
                    .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 20) {
                Toggle("Sees your screen", isOn: seesScreenBinding)
                    .pointerCursor()
                Toggle("Uses tools", isOn: usesToolsBinding)
                    .pointerCursor()
            }
            .toggleStyle(.checkbox)
            .tint(DS.Colors.controlTint)
            .font(DS.Typography.interface(size: 12))
            .foregroundColor(DS.Colors.textSecondary)

            AddLanguageModelLabeledField(label: "API format") {
                Picker("API format", selection: apiFormatBinding) {
                    // The ChatGPT plan has its own sign-in, not an address to point at.
                    ForEach(LanguageModelProviderKind.allCases.filter { $0 != .chatGPTPlan }) { kind in
                        Text(kind.displayLabel).tag(kind)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .pointerCursor()
            }

            if draft.showsAddressField {
                AddLanguageModelLabeledField(label: "Address") {
                    AddLanguageModelAddressField(draft: $draft, onFieldEdited: onFieldEdited)
                }
            }

            if draft.configuration.kind != .anthropic {
                AddLanguageModelLabeledField(label: "Screen coordinates") {
                    Picker("Screen coordinates", selection: $draft.configuration.coordinateConvention) {
                        ForEach(ModelCoordinateConvention.allCases) { coordinateConvention in
                            Text(coordinateConvention.displayLabel).tag(coordinateConvention)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .pointerCursor()
                }
            }
        }
        .padding(.leading, 16)
    }

    /// Once the user names it, the name stops following the address.
    private var displayNameBinding: Binding<String> {
        Binding(
            get: { draft.configuration.displayName },
            set: { typedName in
                draft.configuration.displayName = typedName
                draft.hasUserNamedModel = true
            }
        )
    }

    /// Once the user sets a capability, the address and the check leave both alone.
    private var seesScreenBinding: Binding<Bool> {
        Binding(
            get: { draft.configuration.supportsVision },
            set: { seesScreen in
                draft.configuration.supportsVision = seesScreen
                draft.hasUserSetCapabilities = true
            }
        )
    }

    private var usesToolsBinding: Binding<Bool> {
        Binding(
            get: { draft.configuration.supportsToolCalling },
            set: { usesTools in
                draft.configuration.supportsToolCalling = usesTools
                draft.hasUserSetCapabilities = true
            }
        )
    }

    private var apiFormatBinding: Binding<LanguageModelProviderKind> {
        Binding(
            get: { draft.configuration.kind },
            set: { chosenKind in
                guard chosenKind != draft.configuration.kind else { return }
                draft.configuration.kind = chosenKind
                draft.configuration.coordinateConvention = chosenKind.defaultCoordinateConvention
                // Claude and Gemini call tools and see images, and the check
                // never runs for them, so a text-only guess would stick.
                if !draft.hasUserSetCapabilities && chosenKind != .openAICompatible {
                    draft.configuration.supportsToolCalling = chosenKind.defaultSupportsToolCalling
                    draft.configuration.supportsVision = true
                }
                onFieldEdited()
            }
        )
    }
}

// MARK: - Shared pieces

/// The address field of the Connect step and of Advanced.
private struct AddLanguageModelAddressField: View {
    @Binding var draft: AddLanguageModelDraft
    let onFieldEdited: () -> Void

    var body: some View {
        TextField("https://api.example.com/v1", text: addressInputBinding)
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
    }

    /// Only a change the user makes re-reads the address — never opening a
    /// saved model, which would rename or reset it.
    private var addressInputBinding: Binding<String> {
        Binding(
            get: { draft.addressInput },
            set: { typedAddress in
                draft.addressInput = typedAddress
                draft.applyAddressInput()
                onFieldEdited()
            }
        )
    }
}

private struct AddLanguageModelLabeledField<FieldContent: View>: View {
    let label: String
    @ViewBuilder let field: () -> FieldContent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LayerFieldLabel(text: label)
            field()
        }
    }
}

/// One option in the Choose step: a provider, Custom URL, or a pasted address or key.
private struct AddLanguageModelChoiceRow: View {
    let title: String
    let detail: String?
    var badgeText: String? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(DS.Typography.interface(size: 13, weight: .medium))
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineLimit(1)
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(DS.Typography.interface(size: 11))
                            .foregroundColor(DS.Colors.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 4)
                if let badgeText {
                    ModelProviderBadgeView(badge: ModelProviderRowBadge(text: badgeText, tone: .positive))
                }
                Image(systemName: "chevron.right")
                    .font(DS.Typography.interface(size: 11, weight: .semibold))
                    .foregroundColor(DS.Colors.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .fill(DS.Colors.contrastTint.opacity(isHovered ? 0.07 : 0.03))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering in isHovered = isHovering }
        .pointerCursor()
    }
}

/// A recognised key that isn't for language models: says where it belongs
/// instead of offering a row that would fail.
private struct AddLanguageModelKeyNotice: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundColor(DS.Colors.textTertiary)
            Text(text)
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .fill(DS.Colors.contrastTint.opacity(0.03))
        )
    }
}

/// One model in the Pick a model list, with the radio look of the model rows.
private struct AddLanguageModelIdentifierRow: View {
    static let rowHeight: CGFloat = 28
    static let rowSpacing: CGFloat = 2
    static let listPadding: CGFloat = 4

    let modelIdentifier: String
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(DS.Typography.interface(size: 13))
                    .foregroundColor(isSelected ? DS.Colors.accent : DS.Colors.textTertiary)
                Text(modelIdentifier)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: Self.rowHeight)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .fill(DS.Colors.contrastTint.opacity(isSelected ? 0.08 : (isHovered ? 0.05 : 0)))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering in isHovered = isHovering }
        .pointerCursor()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A reference, so a request that answers after the sheet closed still sees
/// that the user pressed Cancel.
private final class AddLanguageModelSheetUserCancellation {
    var hasUserCancelled = false
}

private struct AddLanguageModelStepFieldsHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
