//
//  ServiceAccountViews.swift
//  elfhub
//
//  Settings › Providers & keys — every key elfhub holds, once each, with what uses
//  it — and `AccountKeyPicker`, the one key control every model, speech,
//  voice and web search editor uses: a key field when the service has no
//  key yet, "Uses your OpenAI key (…a1b2)" when it has one, and a picker
//  when it has several.
//

import AppKit
import SwiftUI

// MARK: - The key control in every editor

struct AccountKeyPicker: View {
    let kind: ServiceAccountKind
    /// The account this use picked; nil uses the service's account automatically.
    let chosenAccountIdentifier: UUID?
    /// A local server may take a key but doesn't need one.
    var isKeyOptional: Bool = false
    /// When given, a key typed but not saved yet stays with the editor, so
    /// it can be used to detect models and saved with the editor's Save.
    var unsavedKeyInput: Binding<String>? = nil
    let onChooseAccount: (UUID) -> Void

    @ObservedObject private var serviceAccountStore: ServiceAccountStore = .shared
    @State private var internalKeyInput = ""
    @State private var isAddingAnotherKey = false
    @State private var newAccountNameInput = ""
    /// Set when the Keychain refused the key just typed; the key stays in the field.
    @State private var keychainErrorMessage: String?

    private var keyInputBinding: Binding<String> {
        unsavedKeyInput ?? $internalKeyInput
    }

    var body: some View {
        let matchingAccounts = serviceAccountStore.accounts(of: kind)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                LayerFieldLabel(text: isKeyOptional ? "\(kind.displayName) key (optional)" : "\(kind.displayName) key")
                Spacer()
                if let keyPageURL = kind.provider.keyPageURL {
                    Button(action: { NSWorkspace.shared.open(keyPageURL) }) {
                        HStack(spacing: 3) {
                            Text("Get a key")
                            Image(systemName: "arrow.up.right")
                        }
                        .font(DS.Typography.interface(size: 10, weight: .medium))
                        .foregroundColor(DS.Colors.accentText)
                    }
                    .buttonStyle(.plain)
                    .help("Opens the provider's key page in your browser")
                    .pointerCursor()
                }
            }

            if matchingAccounts.isEmpty || isAddingAnotherKey {
                newKeyFields(hasOtherAccounts: !matchingAccounts.isEmpty)
            } else {
                savedAccountRow(matchingAccounts: matchingAccounts)
            }
        }
    }

    private func newKeyFields(hasOtherAccounts: Bool) -> some View {
        let trimmedKeyInput = keyInputBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 6) {
            if hasOtherAccounts {
                TextField("Name, e.g. \(kind.displayName) · Work", text: $newAccountNameInput)
                    .textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 6) {
                SecureField("paste your \(kind.displayName) key", text: keyInputBinding)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveNewKey)
                Button("Save", action: saveNewKey)
                    .disabled(trimmedKeyInput.isEmpty)
                    .pointerCursor(isEnabled: !trimmedKeyInput.isEmpty)
                if isAddingAnotherKey {
                    Button("Cancel") {
                        isAddingAnotherKey = false
                        keyInputBinding.wrappedValue = ""
                        newAccountNameInput = ""
                        keychainErrorMessage = nil
                    }
                    .pointerCursor()
                }
            }
            if let keychainErrorMessage {
                Text(keychainErrorMessage)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.destructiveText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(kind.provider.capabilities.count > 1
                 ? "Saved once in your Keychain (Settings › Providers & keys) and used for \(kind.provider.capabilitiesSummary)."
                 : "Saved once in your Keychain (Settings › Providers & keys).")
                .font(DS.Typography.interface(size: 10))
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func savedAccountRow(matchingAccounts: [ServiceAccount]) -> some View {
        let resolvedAccount = serviceAccountStore.resolvedAccount(for: kind, chosenAccountIdentifier: chosenAccountIdentifier)
        return HStack(spacing: 8) {
            Image(systemName: "key.fill")
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.success)
            if matchingAccounts.count == 1, let onlyAccount = matchingAccounts.first {
                Text("Uses your \(onlyAccount.name) key (\(serviceAccountStore.keyEnding(for: onlyAccount)))")
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                    .lineLimit(1)
            } else {
                Picker("", selection: Binding(
                    get: { resolvedAccount?.id ?? matchingAccounts[0].id },
                    set: { onChooseAccount($0) }
                )) {
                    ForEach(matchingAccounts) { account in
                        Text("\(account.name) (\(serviceAccountStore.keyEnding(for: account)))").tag(account.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .pointerCursor()
            }
            Spacer(minLength: 4)
            Menu("Change") {
                Button("Add another \(kind.displayName) key…") { isAddingAnotherKey = true }
                Button("Manage keys in Providers & keys…") {
                    CompanionManager.shared.showMainWindow(section: .settings(.providersAndKeys))
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .pointerCursor()
        }
    }

    private func saveNewKey() {
        let trimmedKeyInput = keyInputBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKeyInput.isEmpty else { return }
        let savedAccount: ServiceAccount
        do {
            savedAccount = try serviceAccountStore.addAccount(kind: kind, key: trimmedKeyInput, name: newAccountNameInput)
        } catch {
            keychainErrorMessage = error.localizedDescription
            return
        }
        keychainErrorMessage = nil
        keyInputBinding.wrappedValue = ""
        newAccountNameInput = ""
        isAddingAnotherKey = false
        onChooseAccount(savedAccount.id)
    }
}

// MARK: - Settings › Providers & keys

struct AccountsSettingsContent: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject private var serviceAccountStore: ServiceAccountStore = .shared
    @ObservedObject private var providerConfigurationStore: ProviderConfigurationStore
    @ObservedObject private var chatGPTPlanAccount: ChatGPTPlanAccount = .shared
    @ObservedObject private var balanceChecker: ProviderAccountBalanceChecker = .shared

    /// The account whose editor is open.
    @State private var editingAccountIdentifier: UUID?
    /// The service a new key is being added for.
    @State private var kindBeingAdded: ServiceAccountKind?
    @State private var isShowingAddPicker = false
    @State private var accountPendingRemoval: ServiceAccount?
    /// After a key that powers several layers is added: where else it works.
    @State private var justAddedAccountIdentifier: UUID?

    // The editor's fields.
    @State private var nameInput = ""
    @State private var keyInput = ""
    @State private var keyCheckMessage: String?
    @State private var isCheckingKey = false
    /// Why the Keychain refused the last save or removal; the editor stays
    /// open and the account stays as it was.
    @State private var keychainErrorMessage: String?
    /// The account the refused save or removal was for, so the message shows
    /// at its row; nil for a key being added (the message shows in the editor).
    @State private var keychainErrorAccountIdentifier: UUID?

    init(companionManager: CompanionManager) {
        self.companionManager = companionManager
        self.providerConfigurationStore = companionManager.providerConfigurationStore
    }

    var body: some View {
        if case let .signedIn(email, _) = chatGPTPlanAccount.signInStatus {
            SettingsSection(title: "ChatGPT", caption: "Your ChatGPT plan answers with OpenAI's models, signed in instead of with a key.") {
                SettingsLabeledRow(title: "ChatGPT", detail: email ?? "Signed in") {
                    HStack(spacing: 8) {
                        Button("Use a different account") { chatGPTPlanAccount.startSignIn(asDifferentAccount: true) }
                            .pointerCursor()
                        Button("Sign out") { Task { await chatGPTPlanAccount.signOut() } }
                            .pointerCursor()
                    }
                }
            }
        }

        SettingsSection(
            title: "Keys",
            caption: "Kept in your Keychain. Requests go from this Mac straight to each service."
        ) {
            VStack(alignment: .leading, spacing: 10) {
                if let kindBeingAdded {
                    accountEditor(account: nil, kind: kindBeingAdded)
                    keychainErrorText(forAccountWithIdentifier: nil)
                } else if isShowingAddPicker {
                    addPicker
                } else {
                    if serviceAccountStore.accounts.isEmpty {
                        Text("No keys yet. Add one here, or while adding a model, speech recognition or a voice.")
                            .font(DS.Typography.interface(size: 12))
                            .foregroundColor(DS.Colors.textTertiary)
                    }
                    VStack(spacing: 6) {
                        ForEach(serviceAccountStore.accounts) { account in
                            if editingAccountIdentifier == account.id {
                                accountEditor(account: account, kind: account.kind)
                            } else {
                                accountRow(account)
                            }
                            keychainErrorText(forAccountWithIdentifier: account.id)
                            if justAddedAccountIdentifier == account.id {
                                alsoWorksForHint(account)
                            }
                        }
                    }
                    HStack(spacing: 12) {
                        ModelProviderAddButton(title: "Add a key") {
                            keychainErrorMessage = nil
                            isShowingAddPicker = true
                        }
                        Spacer()
                        if !balanceAccounts.isEmpty {
                            if balanceChecker.isChecking {
                                ProgressView().controlSize(.small)
                            }
                            Button(balanceChecker.lastCheckedDate == nil ? "Check balances" : "Check balances again") {
                                balanceChecker.check(balanceAccounts)
                            }
                            .disabled(balanceChecker.isChecking)
                            .help("Asks OpenRouter, DeepSeek and ElevenLabs what's left on your account, with your key")
                            .pointerCursor(isEnabled: !balanceChecker.isChecking)
                        }
                    }
                }
            }
            .padding(.vertical, 6)
        }
        .onAppear { keychainErrorMessage = nil }
        .confirmationDialog(
            "Remove your \(accountPendingRemoval?.name ?? "") key?",
            isPresented: Binding(
                get: { accountPendingRemoval != nil },
                set: { isPresented in if !isPresented { accountPendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove key", role: .destructive) {
                if let accountPendingRemoval { remove(accountPendingRemoval) }
                accountPendingRemoval = nil
            }
        } message: {
            Text(accountPendingRemoval.map(removalMessage(for:)) ?? "")
        }
    }

    /// The Keychain's refusal, shown where the user acted: under the account's
    /// row or editor, or under the editor of a key being added.
    @ViewBuilder
    private func keychainErrorText(forAccountWithIdentifier accountIdentifier: UUID?) -> some View {
        if let keychainErrorMessage, keychainErrorAccountIdentifier == accountIdentifier {
            Text(keychainErrorMessage)
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.destructiveText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
        }
    }

    // MARK: Rows

    private func usages(of account: ServiceAccount) -> [String] {
        serviceAccountStore.usages(of: account, languageModelConfigurations: providerConfigurationStore.configurations)
    }

    private func accountRow(_ account: ServiceAccount) -> some View {
        let accountUsages = usages(of: account)
        let sameServiceAccountCount = serviceAccountStore.accounts(of: account.kind).count
        let title = sameServiceAccountCount > 1 || account.name != account.kind.displayName
            ? "\(account.kind.displayName) · \(account.name)"
            : account.kind.displayName
        let usedByText = accountUsages.isEmpty ? "" : " · used by \(accountUsages.joined(separator: ", "))"
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: "key")
                .font(DS.Typography.interface(size: 13))
                .foregroundColor(DS.Colors.textTertiary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(DS.Typography.interface(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                Text(serviceAccountStore.keyEnding(for: account) + usedByText)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .lineLimit(2)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            if accountUsages.isEmpty {
                ModelProviderBadgeView(badge: ModelProviderRowBadge(text: "not used yet", tone: .neutral))
            }
            balanceText(for: account)
            Button(action: { startEditing(account) }) {
                Image(systemName: "pencil").foregroundColor(DS.Colors.textTertiary)
            }
            .buttonStyle(.plain)
            .help("Rename, replace or check the key")
            .pointerCursor()
            Button(action: { accountPendingRemoval = account }) {
                Image(systemName: "trash").foregroundColor(DS.Colors.textTertiary)
            }
            .buttonStyle(.plain)
            .help("Remove the key from your Keychain")
            .pointerCursor()
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(DS.Colors.contrastTint.opacity(0.03))
        )
    }

    // MARK: Balances

    private var balanceAccounts: [ProviderAccountBalanceAccount] {
        ProviderAccountBalanceAccounts.accounts(
            serviceAccountStore: serviceAccountStore,
            languageModelConfigurations: providerConfigurationStore.configurations
        )
    }

    @ViewBuilder
    private func balanceText(for account: ServiceAccount) -> some View {
        if let balanceAccount = ProviderAccountBalanceAccounts.balanceAccount(
            for: account,
            serviceAccountStore: serviceAccountStore,
            languageModelConfigurations: providerConfigurationStore.configurations
        ) {
            switch balanceChecker.checkStatesByAccountIdentifier[balanceAccount.id] {
            case .checked(let balance):
                VStack(alignment: .trailing, spacing: 1) {
                    Text(balance.headline)
                        .font(DS.Typography.interface(size: 12, weight: .semibold))
                        .foregroundColor(balance.isRunningLow ? DS.Colors.warning : DS.Colors.textPrimary)
                        .monospacedDigit()
                    if let detail = balance.detail {
                        Text(detail)
                            .font(DS.Typography.interface(size: 10))
                            .foregroundColor(DS.Colors.textTertiary)
                            .lineLimit(1)
                    }
                }
                .help(balance.detail ?? balance.headline)
            case .failed(let message):
                Image(systemName: "exclamationmark.circle")
                    .foregroundColor(DS.Colors.warning)
                    .help(message)
            case .checking:
                ProgressView().controlSize(.small)
            case nil:
                EmptyView()
            }
        }
    }

    // MARK: Adding

    private var addPicker: some View {
        ModelProviderAddPicker(onCancel: { isShowingAddPicker = false }) {
            ForEach(AccountAddGroup.allCases) { addGroup in
                VStack(alignment: .leading, spacing: 6) {
                    Text(addGroup.title)
                        .dsLabelStyle()
                        .foregroundColor(DS.Colors.textTertiary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 6)], alignment: .leading, spacing: 6) {
                        ForEach(addGroup.providers) { provider in
                            ModelProviderPresetTile(
                                title: provider.displayName,
                                subtitle: provider.capabilitiesSummary,
                                reservesSubtitleLine: true
                            ) {
                                startAdding(ServiceAccountKind(provider: provider))
                            }
                        }
                    }
                }
            }
        }
    }

    /// After adding a key that powers more than one layer, where else it works.
    private func alsoWorksForHint(_ account: ServiceAccount) -> some View {
        let otherLayerNames = account.provider.capabilities.compactMap { capability -> String? in
            switch capability {
            case .languageModel: return "a model"
            case .speechToText: return "speech recognition"
            case .textToSpeech: return "a voice"
            case .webSearch: return nil
            }
        }
        return HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .foregroundColor(DS.Colors.textTertiary)
            Text("Your \(account.kind.displayName) key is ready for \(otherLayerNames.joined(separator: ", ")). Its tiles under Models say \"key saved\".")
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Set up in Models") { companionManager.showMainWindow(section: .settings(.models)) }
                .controlSize(.small)
                .pointerCursor()
            Button(action: { justAddedAccountIdentifier = nil }) {
                Image(systemName: "xmark").foregroundColor(DS.Colors.textTertiary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .pointerCursor()
        }
        .padding(.horizontal, 10)
    }

    // MARK: Editor

    private func accountEditor(account: ServiceAccount?, kind: ServiceAccountKind) -> some View {
        let isAdding = account == nil
        let trimmedKeyInput = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        return ModelProviderEditorPanel(
            title: isAdding ? "Add a \(kind.displayName) key" : "\(kind.displayName) key",
            explanation: kind.provider.capabilities.isEmpty
                ? nil
                : "Used for \(kind.provider.capabilitiesSummary). Every \(kind.displayName) setup takes its key from here.",
            apiKeyPageURL: kind.provider.keyPageURL,
            primaryTitle: isAdding ? "Save key" : "Done",
            onPrimary: { finishEditing(account: account, kind: kind) },
            onCancel: { cancelEditing() }
        ) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    LayerFieldLabel(text: "Name")
                    TextField(kind.displayName, text: $nameInput)
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 4) {
                    LayerFieldLabel(text: isAdding ? "Key" : "Replace the key")
                    SecureField(isAdding ? "paste your key" : "\(account.map(serviceAccountStore.keyEnding(for:)) ?? "") saved · paste a new one to replace it", text: $keyInput)
                        .textFieldStyle(.roundedBorder)
                }
                if ServiceAccountKeyCheck.canCheck(kind) {
                    HStack(spacing: 8) {
                        let keyToCheck = trimmedKeyInput.isEmpty ? account.flatMap(serviceAccountStore.key(for:)) : trimmedKeyInput
                        Button(isCheckingKey ? "Checking…" : "Check key") {
                            guard let keyToCheck else { return }
                            isCheckingKey = true
                            keyCheckMessage = nil
                            Task { @MainActor in
                                keyCheckMessage = await ServiceAccountKeyCheck.check(kind: kind, key: keyToCheck)
                                isCheckingKey = false
                            }
                        }
                        .disabled(isCheckingKey || keyToCheck == nil)
                        .pointerCursor(isEnabled: !isCheckingKey && keyToCheck != nil)
                        if let keyCheckMessage {
                            Text(keyCheckMessage)
                                .font(DS.Typography.interface(size: 11))
                                .foregroundColor(DS.Colors.textTertiary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if let account {
                    let accountUsages = usages(of: account)
                    Text(accountUsages.isEmpty ? "Nothing uses this key yet." : "Used by \(accountUsages.joined(separator: ", ")).")
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func startAdding(_ kind: ServiceAccountKind) {
        isShowingAddPicker = false
        editingAccountIdentifier = nil
        kindBeingAdded = kind
        nameInput = ServiceAccountResolver.newAccountName(for: kind, existingAccounts: serviceAccountStore.accounts)
        keyInput = ""
        keyCheckMessage = nil
        keychainErrorMessage = nil
    }

    private func startEditing(_ account: ServiceAccount) {
        kindBeingAdded = nil
        editingAccountIdentifier = account.id
        nameInput = account.name
        keyInput = ""
        keyCheckMessage = nil
        keychainErrorMessage = nil
    }

    private func cancelEditing() {
        kindBeingAdded = nil
        editingAccountIdentifier = nil
        keyInput = ""
        keyCheckMessage = nil
        keychainErrorMessage = nil
    }

    private func finishEditing(account: ServiceAccount?, kind: ServiceAccountKind) {
        let trimmedKeyInput = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let account {
            // The key goes first: if the Keychain refuses it, nothing changes
            // and the editor stays open with what the user typed.
            if !trimmedKeyInput.isEmpty {
                do {
                    try serviceAccountStore.replaceKey(ofAccountWithIdentifier: account.id, with: trimmedKeyInput)
                } catch {
                    keychainErrorMessage = error.localizedDescription
                    keychainErrorAccountIdentifier = account.id
                    return
                }
            }
            serviceAccountStore.rename(accountWithIdentifier: account.id, to: nameInput)
        } else {
            guard !trimmedKeyInput.isEmpty else { return }
            let savedAccount: ServiceAccount
            do {
                savedAccount = try serviceAccountStore.addAccount(kind: kind, key: trimmedKeyInput, name: nameInput)
            } catch {
                keychainErrorMessage = error.localizedDescription
                keychainErrorAccountIdentifier = nil
                return
            }
            justAddedAccountIdentifier = savedAccount.provider.capabilities.count > 1 ? savedAccount.id : nil
        }
        if kind.provider == .elevenLabs {
            // A new key may see other voices.
            ElevenLabsVoiceDirectory.shared.forgetAccountVoices()
        }
        cancelEditing()
    }

    // MARK: Removing

    private func removalMessage(for account: ServiceAccount) -> String {
        let accountUsages = usages(of: account)
        let otherAccountOfService = serviceAccountStore.accounts(of: account.kind).contains { $0.id != account.id }
        guard !accountUsages.isEmpty else {
            return "It's deleted from your Keychain."
        }
        if otherAccountOfService {
            return "It's deleted from your Keychain. \(accountUsages.joined(separator: ", ")) will use your other \(account.kind.displayName) key."
        }
        return "It's deleted from your Keychain. \(accountUsages.joined(separator: ", ")) will need a key; speech recognition and the voice go back to Apple's if they used it."
    }

    private func remove(_ account: ServiceAccount) {
        do {
            try serviceAccountStore.removeAccount(withIdentifier: account.id)
        } catch {
            keychainErrorMessage = error.localizedDescription
            keychainErrorAccountIdentifier = account.id
            return
        }
        keychainErrorMessage = nil
        if editingAccountIdentifier == account.id { cancelEditing() }
        if account.provider == .elevenLabs {
            ElevenLabsVoiceDirectory.shared.forgetAccountVoices()
        }
        // Speech recognition or a voice that just lost its key goes back to Apple's.
        if let fallbackTranscriptionChoice = ServiceAccountRemovalFallback.transcriptionChoice(
            activeChoice: companionManager.transcriptionProviderChoice,
            serviceAccountStore: serviceAccountStore
        ) {
            companionManager.setTranscriptionProviderChoice(fallbackTranscriptionChoice)
        }
        if let fallbackSpeechOutputMode = ServiceAccountRemovalFallback.speechOutputMode(
            activeMode: companionManager.speechOutputMode,
            serviceAccountStore: serviceAccountStore
        ) {
            companionManager.setSpeechOutputMode(fallbackSpeechOutputMode)
        }
    }
}

/// The groups of the "Add a key" grid, by what a key powers.
enum AccountAddGroup: String, CaseIterable, Identifiable {
    case models
    case speechAndVoice
    case webSearch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .models: return "Models"
        case .speechAndVoice: return "Speech and voice"
        case .webSearch: return "Web search"
        }
    }

    /// A service shows in every group it powers.
    var providers: [ServiceAccountProvider] {
        ServiceAccountProvider.allCases.filter { provider in
            switch self {
            case .models: return provider.capabilities.contains(.languageModel)
            case .speechAndVoice: return provider.capabilities.contains(.speechToText) || provider.capabilities.contains(.textToSpeech)
            case .webSearch: return provider.capabilities.contains(.webSearch)
            }
        }
    }
}

/// What speech recognition and the voice fall back to after a key is removed.
@MainActor
enum ServiceAccountRemovalFallback {
    /// Apple's recognition when the one in use has no key left; nil keeps it.
    static func transcriptionChoice(
        activeChoice: TranscriptionProviderChoice,
        serviceAccountStore: ServiceAccountStore
    ) -> TranscriptionProviderChoice? {
        let slotInUse: ServiceAccountSlot
        switch activeChoice {
        case .assemblyAI: slotInUse = .assemblyAITranscription
        case .elevenLabsScribe: slotInUse = .elevenLabsTranscription
        case .openAILive: slotInUse = .openAILiveTranscription
        case .openAICompatibleWhisper:
            guard !ModelEndpointAddress.isKeyOptionalForSpeech(WhisperTranscriptionSettings.baseURL) else { return nil }
            slotInUse = .whisperTranscription
        case .appleOnDevice, .onDeviceModel:
            return nil
        }
        return serviceAccountStore.key(for: slotInUse) == nil ? .appleOnDevice : nil
    }

    /// Apple's voices when the voice in use has no key left; nil keeps it.
    static func speechOutputMode(
        activeMode: SpeechOutputMode,
        serviceAccountStore: ServiceAccountStore
    ) -> SpeechOutputMode? {
        let slotInUse: ServiceAccountSlot
        switch activeMode {
        case .elevenLabs: slotInUse = .elevenLabsVoice
        case .openAICompatibleSpeech:
            guard !ModelEndpointAddress.isKeyOptionalForSpeech(OpenAICompatibleSpeechSettings.baseURL) else { return nil }
            slotInUse = .openAICompatibleVoice
        case .system, .onDeviceModel, .off:
            return nil
        }
        return serviceAccountStore.key(for: slotInUse) == nil ? .system : nil
    }
}
