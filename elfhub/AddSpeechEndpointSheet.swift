//
//  AddSpeechEndpointSheet.swift
//  elfhub
//
//  Adding or editing a speech-to-text or voice endpoint as one sheet, the
//  same pattern as Add a model: Connect (the address, with its key right
//  under it) → Pick a model (the server's speech or voice models, or a typed
//  ID; for a voice, its name too). The add grid's endpoint tiles and each
//  speech layer's "Custom URL…" open it on Connect; the endpoint row's
//  pencil opens it on Pick a model.
//
//  The views only render `AddSpeechEndpointDraft` and call its functions.
//  The sheet reaches the network only when the user presses Continue — and,
//  when editing, lists the saved endpoint's models once on opening — and
//  only at the address the user typed. No endpoint is saved before Add or Save.
//

import Combine
import SwiftUI

/// Opens the sheet. A new id each time, so every opening starts fresh.
struct AddSpeechEndpointSheetRequest: Identifiable {
    let id = UUID()
    let initialDraft: AddSpeechEndpointDraft
}

struct AddSpeechEndpointSheet: View {
    let companionManager: CompanionManager
    let initialDraft: AddSpeechEndpointDraft
    let onClose: () -> Void

    /// Observed so a key saved meanwhile (the key picker's own Save) updates
    /// the connection summary and the note about a typed key.
    @ObservedObject private var serviceAccountStore: ServiceAccountStore = .shared

    @State private var draft: AddSpeechEndpointDraft
    /// The model list request in flight; Cancel, Change, a newer Continue and
    /// closing the sheet stop it.
    @State private var runningNetworkTask: Task<Void, Never>?
    /// "Looking for models…" while Continue's request runs.
    @State private var progressText: String?
    @State private var connectionProblemMessage: String?
    /// Set when the Keychain refused the key; the sheet stays open with it.
    @State private var keychainErrorMessage: String?
    @State private var modelFilterText = ""
    @State private var measuredStepFieldsHeight: CGFloat = 0
    /// Set by Cancel (and Esc) so nothing is applied after it; see `cancelAndClose`.
    @State private var userCancellation = AddSpeechEndpointSheetUserCancellation()

    private static let sheetWidth: CGFloat = 520
    /// Keeps the whole sheet under about 600 points; taller fields scroll.
    private static let maximumStepFieldsHeight: CGFloat = 420
    /// Room around the fields for their focus rings, which a scroll view would clip.
    private static let focusRingAllowance: CGFloat = 3

    init(companionManager: CompanionManager, initialDraft: AddSpeechEndpointDraft, onClose: @escaping () -> Void) {
        self.companionManager = companionManager
        self.initialDraft = initialDraft
        self.onClose = onClose
        _draft = State(initialValue: initialDraft)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            scrollingStepFields
            stepFooter
        }
        .padding(20)
        .frame(width: Self.sheetWidth)
        .background(DS.Colors.background)
        .onAppear(perform: listModelsOfSavedEndpointInBackground)
        // A backstop: Cancel already stopped it, but the sheet can close other ways.
        .onDisappear { runningNetworkTask?.cancel() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(DS.Typography.headingSmall)
                .foregroundColor(DS.Colors.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(Text(title))
            Spacer(minLength: 8)
            Button("Cancel", action: cancelAndClose)
                .dsGhostButtonStyle(size: .small)
                .keyboardShortcut(.cancelAction)
        }
    }

    /// "Edit Groq Whisper" names the endpoint as its row did when the sheet opened.
    private var title: String {
        if draft.isEditingExisting {
            let editedEndpointTitle = draft.layer.endpointTitle(baseURL: initialDraft.addressInput)
            return String(
                localized: "Edit \(editedEndpointTitle)",
                comment: "Title of the speech endpoint sheet when editing; names the endpoint."
            )
        }
        return draft.layer.addingTitle
    }

    // MARK: - Connect and Pick a model share one scrolling area

    /// Sized to its fields up to a limit, then scrolls (a long model list).
    private var scrollingStepFields: some View {
        ScrollView(.vertical, showsIndicators: measuredStepFieldsHeight > Self.maximumStepFieldsHeight) {
            Group {
                if draft.step == .connect {
                    AddSpeechEndpointConnectStepFields(
                        draft: $draft,
                        replacedEndpointNotice: replacedEndpointNotice,
                        onFieldEdited: clearMessages
                    )
                } else {
                    AddSpeechEndpointPickModelStepFields(
                        draft: $draft,
                        modelFilterText: $modelFilterText,
                        connectionSummaryText: connectionSummaryText,
                        onChangeConnection: goToConnect
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Self.focusRingAllowance)
            .background(
                GeometryReader { fieldsGeometry in
                    Color.clear.preference(key: AddSpeechEndpointStepFieldsHeightKey.self, value: fieldsGeometry.size.height)
                }
            )
            // Nothing changes under a running request; Cancel stays available.
            .disabled(isBusy)
        }
        .frame(height: min(measuredStepFieldsHeight, Self.maximumStepFieldsHeight))
        .padding(-Self.focusRingAllowance)
        .onPreferenceChange(AddSpeechEndpointStepFieldsHeightKey.self) { fieldsHeight in
            measuredStepFieldsHeight = fieldsHeight
        }
    }

    /// The endpoint saved in this layer's one slot, which adding replaces.
    private var savedEndpointBaseURL: String {
        switch draft.layer {
        case .speechToText: return WhisperTranscriptionSettings.baseURL
        case .voice: return OpenAICompatibleSpeechSettings.baseURL
        }
    }

    private var replacedEndpointNotice: String? {
        draft.replacedEndpointNotice(
            isEndpointSlotSetUp: serviceAccountStore.isSetUp(draft.layer.accountSlot),
            savedBaseURL: savedEndpointBaseURL
        )
    }

    /// "Groq Whisper · key …a1b2", "Whisper endpoint (speech.example.com) ·
    /// no key". Only a key's last four characters, as everywhere else.
    private var connectionSummaryText: String {
        let keyText = draft.keyForRequests(in: serviceAccountStore).map { keyForRequests in
            let keyEnding = ServiceAccountResolver.keyEnding(keyForRequests)
            return String(localized: "key \(keyEnding)", comment: "Speech endpoint sheet summary: the key used, by its last characters.")
        } ?? String(localized: "no key", comment: "Speech endpoint sheet summary: no key is used.")
        return "\(draft.layer.endpointTitle(baseURL: draft.cleanedAddress)) · \(keyText)"
    }

    // MARK: - Listing models

    private func continueFromConnect() {
        let candidateBaseURLs = draft.listingBaseURLCandidates
        let runsLocally = draft.runsLocally
        let apiKeyForRequests = draft.keyForRequests(in: serviceAccountStore)
        // Captured now, while the sheet is on screen: once it's gone its state
        // can't be read, and this request may still answer.
        let userCancellation = self.userCancellation
        clearMessages()
        // A newer request replaces the one before it (an earlier Continue, or
        // editing's list on opening).
        runningNetworkTask?.cancel()
        progressText = String(
            localized: "Looking for models…",
            comment: "Speech endpoint sheet: progress while listing the server's models."
        )
        runningNetworkTask = Task { @MainActor in
            let lookupOutcome = await SpeechEndpointModelLookup.lookUp(
                candidateBaseURLs: candidateBaseURLs,
                runsLocally: runsLocally
            ) { candidateBaseURL in
                try await LocalModelServerDiscovery.listModelIdentifiers(baseURL: candidateBaseURL, apiKey: apiKeyForRequests)
            }
            // Stopped by Cancel, Change or a newer Continue: its outcome (perhaps
            // the cancellation itself, worded as a problem) must not show.
            if Task.isCancelled || userCancellation.hasUserCancelled { return }
            progressText = nil
            switch lookupOutcome {
            case let .listed(modelIdentifiers, workingBaseURL):
                showListedModels(modelIdentifiers, workingBaseURL: workingBaseURL)
            case let .failed(message):
                connectionProblemMessage = message
            }
        }
    }

    private func showListedModels(_ modelIdentifiers: [String], workingBaseURL: String) {
        draft.applyDetectedModels(modelIdentifiers, workingBaseURL: workingBaseURL)
        modelFilterText = ""
    }

    /// Editing opens on the model step; its list is fetched once in the
    /// background. A failure says nothing: the saved model is in the field.
    private func listModelsOfSavedEndpointInBackground() {
        guard draft.isEditingExisting, draft.step == .pickModel else { return }
        let addressToList = draft.cleanedAddress
        let apiKeyForRequests = draft.keyForRequests(in: serviceAccountStore)
        let userCancellation = self.userCancellation
        // A newer request replaces the one before it, as Continue's does.
        runningNetworkTask?.cancel()
        runningNetworkTask = Task { @MainActor in
            guard let modelIdentifiers = try? await LocalModelServerDiscovery.listModelIdentifiers(
                baseURL: addressToList,
                apiKey: apiKeyForRequests
            ) else { return }
            // A late answer must not touch a sheet the user cancelled, pull
            // them back from Connect, or replace the list of an address they
            // changed meanwhile.
            guard !Task.isCancelled,
                  !userCancellation.hasUserCancelled,
                  draft.step == .pickModel,
                  draft.cleanedAddress == addressToList else { return }
            showListedModels(modelIdentifiers, workingBaseURL: addressToList)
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
                    Button(
                        draft.isEditingExisting
                            ? String(localized: "Save", comment: "Speech endpoint sheet: button that saves an edited endpoint.")
                            : String(localized: "Add", comment: "Speech endpoint sheet: button that adds the endpoint."),
                        action: saveEndpointAndClose
                    )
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

    /// A key typed here becomes the service's account first; if the Keychain
    /// refuses it, nothing else is saved and the sheet stays open with the
    /// reason. Then the address, model and voice, the slot's account, and —
    /// when adding — the endpoint becomes the one the layer uses.
    private func saveEndpointAndClose() {
        guard !userCancellation.hasUserCancelled, draft.canSave else { return }
        clearMessages()
        let savedAccountIdentifier: UUID?
        do {
            savedAccountIdentifier = try draft.accountIdentifierAfterSavingTypedKey(in: serviceAccountStore)
        } catch {
            keychainErrorMessage = error.localizedDescription
            return
        }

        let endpointSettingsToSave = draft.endpointSettingsToSave
        switch draft.layer {
        case .speechToText:
            WhisperTranscriptionSettings.baseURL = endpointSettingsToSave.baseURL
            WhisperTranscriptionSettings.modelName = endpointSettingsToSave.modelName
        case .voice:
            OpenAICompatibleSpeechSettings.baseURL = endpointSettingsToSave.baseURL
            OpenAICompatibleSpeechSettings.modelName = endpointSettingsToSave.modelName
            OpenAICompatibleSpeechSettings.voiceName = endpointSettingsToSave.voiceName
        }

        // The row stays in its layer from now on, with this key. Without one (a
        // server needing none) the slot takes its address's key automatically,
        // so a choice made for an earlier address doesn't linger.
        let endpointSlot = draft.layer.accountSlot
        if let savedAccountIdentifier {
            serviceAccountStore.chooseAccount(savedAccountIdentifier, for: endpointSlot)
        } else {
            serviceAccountStore.markSetUp(endpointSlot, accountIdentifier: nil)
        }

        applySavedEndpoint()
        onClose()
    }

    private func applySavedEndpoint() {
        switch draft.layer {
        case .speechToText:
            if draft.isEditingExisting {
                // The Whisper provider holds its address, model and key, so it is
                // rebuilt (which also refreshes the rows).
                companionManager.applyTranscriptionProviderChoice()
            } else {
                companionManager.setTranscriptionProviderChoice(.openAICompatibleWhisper)
            }
        case .voice:
            if draft.isEditingExisting {
                // The voice reads its settings when it speaks; the rows only need redrawing.
                companionManager.objectWillChange.send()
            } else {
                companionManager.setSpeechOutputMode(.openAICompatibleSpeech)
            }
        }
    }

    // MARK: - Navigation and shared state

    /// Stops any request before closing. Closing alone only cancels it once
    /// the sheet is gone, and a list answering in between would change a
    /// sheet the user already left.
    private func cancelAndClose() {
        userCancellation.hasUserCancelled = true
        stopRunningNetworkTask()
        onClose()
    }

    private func goToConnect() {
        stopRunningNetworkTask()
        clearMessages()
        draft.returnToConnect()
    }

    private func stopRunningNetworkTask() {
        runningNetworkTask?.cancel()
        runningNetworkTask = nil
        progressText = nil
    }

    private func clearMessages() {
        connectionProblemMessage = nil
        keychainErrorMessage = nil
    }

    private var isBusy: Bool {
        progressText != nil
    }
}

// MARK: - Connect step

/// The address first, its key right under it.
private struct AddSpeechEndpointConnectStepFields: View {
    @Binding var draft: AddSpeechEndpointDraft
    /// "Replaces Groq Whisper." when adding over the endpoint set up in this layer.
    let replacedEndpointNotice: String?
    let onFieldEdited: () -> Void

    /// Observed so the note about a typed key follows keys saved meanwhile.
    @ObservedObject private var serviceAccountStore: ServiceAccountStore = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let replacedEndpointNotice {
                Text(replacedEndpointNotice)
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(localServerHint)
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            DSLabelledField(label: String(localized: "Address", comment: "Speech endpoint sheet: label of the server address field.")) {
                TextField("Address", text: addressInputBinding, prompt: DS.noFieldPrompt)
                    .dsFieldExample(addressExample, isShown: addressInputBinding.wrappedValue.isEmpty)
                    .dsFieldChrome()
                    .autocorrectionDisabled()
            }

            keyField

            if let typedKeyNote = draft.noteForTypedKeyHiddenBySavedKey(in: serviceAccountStore) {
                Text(typedKeyNote)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
            }
        }
    }

    private var localServerHint: String {
        switch draft.layer {
        case .speechToText:
            return String(
                localized: "A local server such as faster-whisper-server / Speaches at http://localhost:8000/v1 keeps your voice on this Mac and needs no key.",
                comment: "Add speech recognition sheet: hint about a local speech-to-text server."
            )
        case .voice:
            return String(
                localized: "Kokoro-FastAPI runs a natural voice on this Mac at http://localhost:8880/v1 with no key.",
                comment: "Add a voice sheet: hint about a local voice server."
            )
        }
    }

    private var addressExample: String {
        switch draft.layer {
        case .speechToText: return "http://localhost:8000/v1"
        case .voice: return "http://localhost:8880/v1"
        }
    }

    private var addressInputBinding: Binding<String> {
        Binding(
            get: { draft.addressInput },
            set: { typedAddress in
                draft.addressInput = typedAddress
                onFieldEdited()
            }
        )
    }

    /// A plain field until the address has a host, then the account picker for
    /// its service or host (optional on this Mac and the user's network). What's
    /// typed in the plain field moves into the picker once there is a host.
    @ViewBuilder
    private var keyField: some View {
        if let accountKind = draft.accountKind {
            AccountKeyPicker(
                kind: accountKind,
                // Resolved within this kind, so a key chosen for another address never shows here.
                chosenAccountIdentifier: draft.chosenAccountIdentifier,
                isKeyOptional: draft.isKeyOptional,
                unsavedKeyInput: $draft.keyInput,
                onChooseAccount: { chosenAccountIdentifier in draft.chosenAccountIdentifier = chosenAccountIdentifier }
            )
        } else {
            DSLabelledField(label: String(localized: "API key", comment: "Speech endpoint sheet: label of the key field.")) {
                SecureField("API key", text: $draft.keyInput, prompt: DS.noFieldPrompt)
                    .dsFieldChrome()
            }
        }
    }
}

// MARK: - Pick a model step

/// The server's speech or voice models (or a typed ID) and, for a voice, its name.
private struct AddSpeechEndpointPickModelStepFields: View {
    @Binding var draft: AddSpeechEndpointDraft
    @Binding var modelFilterText: String
    let connectionSummaryText: String
    let onChangeConnection: () -> Void

    private static let maximumModelListHeight: CGFloat = 260
    private static let modelCountThatShowsFilter = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            connectionSummaryRow

            if draft.detectedModelIdentifiers.count > Self.modelCountThatShowsFilter {
                DSLabelledField(label: String(localized: "Filter", comment: "Speech endpoint sheet: label of the model list filter.")) {
                    TextField("Filter", text: $modelFilterText, prompt: DS.noFieldPrompt)
                        .dsFieldChrome()
                        .autocorrectionDisabled()
                }
            }

            if !draft.detectedModelIdentifiers.isEmpty {
                detectedModelList
            }

            modelIdentifierEntry

            if draft.layer == .voice {
                DSLabelledField(label: String(localized: "Voice", comment: "Add a voice sheet: label of the voice name field.")) {
                    TextField("Voice", text: $draft.voiceName, prompt: DS.noFieldPrompt)
                        .dsFieldExample("alloy", isShown: draft.voiceName.isEmpty)
                        .dsFieldChrome()
                        .autocorrectionDisabled()
                }
            }
        }
    }

    private var connectionSummaryRow: some View {
        HStack(spacing: 8) {
            Text(connectionSummaryText)
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(Text(connectionSummaryText))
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
                            isSelected: draft.modelIdentifier == modelIdentifier,
                            onSelect: { draft.modelIdentifier = modelIdentifier }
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
        if draft.detectedModelIdentifiers.isEmpty || draft.isTypingModelIdentifier {
            DSLabelledField(label: String(localized: "Model ID", comment: "Speech endpoint sheet: label of the model ID field.")) {
                TextField("Model ID", text: $draft.modelIdentifier, prompt: DS.noFieldPrompt)
                    .dsFieldChrome()
                    .autocorrectionDisabled()
            }
        } else {
            Button(action: { draft.isTypingModelIdentifier = true }) {
                Text("Not listed? Type its ID")
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.accentText)
            }
            .buttonStyle(.plain)
            .pointerCursor()
        }
    }
}

// MARK: - Shared pieces

/// A reference, so a request that answers after the sheet closed still sees
/// that the user pressed Cancel.
private final class AddSpeechEndpointSheetUserCancellation {
    var hasUserCancelled = false
}

private struct AddSpeechEndpointStepFieldsHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
