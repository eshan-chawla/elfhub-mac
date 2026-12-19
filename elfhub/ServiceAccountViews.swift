//
//  ServiceAccountViews.swift
//  elfhub
//
//  `AccountKeyPicker`, the one key control every model, speech, voice and web
//  search editor uses (Settings › Providers and keys is in
//  ProvidersAndKeysSettingsView.swift): a key field when the service has no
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
                DSFieldLabel(isKeyOptional
                             ? String(
                                 localized: "\(kind.displayName) key (optional)",
                                 comment: "Key field label for a service whose key is optional."
                             )
                             : String(localized: "\(kind.displayName) key", comment: "Key field label; the service's name."))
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
        let keyFieldRow = HStack(spacing: 6) {
            SecureField("\(kind.displayName) key", text: keyInputBinding, prompt: DS.noFieldPrompt)
                .dsFieldChrome()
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
        let newAccountNameExample = String(
            localized: "\(kind.displayName) · Work",
            comment: "Add another key: example name for a key; the service's name."
        )
        return VStack(alignment: .leading, spacing: 6) {
            // With a name field above it, the key field needs its own label: the
            // "… key" heading is no longer directly above it.
            if hasOtherAccounts {
                DSLabelledField(label: String(localized: "Name", comment: "Add another key: field label.")) {
                    TextField("Name", text: $newAccountNameInput, prompt: DS.noFieldPrompt)
                        .dsFieldExample(newAccountNameExample, isShown: newAccountNameInput.isEmpty)
                        .dsFieldChrome()
                }
                DSLabelledField(label: String(localized: "Key", comment: "Add another key: field label.")) {
                    keyFieldRow
                }
            } else {
                keyFieldRow
            }
            if let keychainErrorMessage {
                Text(keychainErrorMessage)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.destructiveText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(kind.provider.capabilities.count > 1
                 ? String(
                     localized: "Saved once in your Keychain (Settings › Providers and keys) and used for \(kind.provider.capabilitiesSummary).",
                     comment: "Key field note; what else the key is used for."
                 )
                 : String(localized: "Saved once in your Keychain (Settings › Providers and keys).", comment: "Key field note."))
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
                    .help(Text("Uses your \(onlyAccount.name) key (\(serviceAccountStore.keyEnding(for: onlyAccount)))"))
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
                Button("Manage keys in Providers and keys…") {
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

/// The groups of the "Add a key" grid, by what a key powers.
enum AccountAddGroup: String, CaseIterable, Identifiable {
    case models
    case speechAndVoice
    case webSearch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .models: return String(localized: "Models", comment: "Settings › Providers and keys: group title.")
        case .speechAndVoice: return String(localized: "Speech and voice", comment: "Settings › Providers and keys: group title.")
        case .webSearch: return String(localized: "Web search", comment: "Settings › Providers and keys: group title.")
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
