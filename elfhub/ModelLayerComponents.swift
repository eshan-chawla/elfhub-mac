//
//  ModelLayerComponents.swift
//  elfhub
//
//  The three model layers elfhub is built from, each configurable on its own:
//   1. Speech-to-text — what hears you (on-device Apple, AssemblyAI, or any
//      Whisper / OpenAI-compatible endpoint).
//   2. Language model — what thinks (any catalog provider or a model on this
//      Mac; multimodal is optional).
//   3. Text-to-speech — what talks back (on-device Apple voices, ElevenLabs,
//      an OpenAI-compatible speech endpoint, or off).
//  Plus the on-device model assistant (download models to run locally) and
//  the push-to-talk shortcut picker. Used by onboarding and the Models section.
//

import AVFoundation
import AppKit
import Combine
import SwiftUI

// MARK: - Layer Card

/// One layer on Settings › Models: a section heading with a ready /
/// needs-setup status, then the layer's settings — no box, like every
/// other settings section.
struct ModelLayerCard<Content: View>: View {
    let title: String
    let subtitle: String
    /// The subtitle's full explanation when the subtitle itself is kept short.
    var info: String? = nil
    let isReady: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(DS.Typography.headingSmall)
                        .foregroundColor(DS.Colors.textPrimary)
                    SettingsInfoLine(info: info) {
                        Text(subtitle)
                            .font(DS.Typography.interface(size: 12))
                            .foregroundColor(DS.Colors.textSecondary)
                    }
                }

                Spacer()

                DSStatusBadge(text: isReady ? "Ready" : "Needs setup", tone: isReady ? .success : .warning)
            }

            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 12)
    }
}

// MARK: - Shared field helpers

/// Small uppercase label above a field, matching the rest of settings.
struct LayerFieldLabel: View {
    let text: String

    var body: some View {
        // The brand's mono label: a section marker, uppercase and tracked.
        Text(text)
            .dsLabelStyle()
            .foregroundColor(DS.Colors.textTertiary)
    }
}

/// Row of quick-fill buttons for an endpoint's presets.
struct EndpointPresetButtons<Preset: Identifiable>: View {
    let presets: [Preset]
    let title: (Preset) -> String
    let onSelect: (Preset) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text("Quick fill:")
                .font(DS.Typography.interface(size: 10))
                .foregroundColor(DS.Colors.textTertiary)
            ForEach(presets) { preset in
                Button(title(preset)) { onSelect(preset) }
                    .controlSize(.small)
                    .pointerCursor()
            }
        }
    }
}

// MARK: - 1. Speech-to-text

/// "Language you speak": Automatic, or one language push-to-talk listens
/// for, so ElevenLabs Scribe, Whisper and Apple's recognition don't have to
/// guess it. Applies from the next recording.
struct SpeechRecognitionLanguagePicker: View {
    let activeTranscriptionProviderChoice: TranscriptionProviderChoice

    @State private var chosenLanguageCode: String? = SpeechRecognitionLanguageSettings.chosenLanguageCode

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Language you speak")
                    .font(DS.Typography.interface(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                let fullExplanation = SpeechRecognitionLanguageSettings.explanation(
                    for: activeTranscriptionProviderChoice,
                    chosenLanguageCode: chosenLanguageCode
                )
                let shortExplanation = SpeechRecognitionLanguageSettings.shortExplanation(
                    for: activeTranscriptionProviderChoice,
                    chosenLanguageCode: chosenLanguageCode
                )
                SettingsInfoLine(info: shortExplanation == fullExplanation ? nil : fullExplanation) {
                    SettingsRowDetail(text: shortExplanation)
                }
            }

            Spacer(minLength: 8)

            Picker("Language you speak", selection: Binding(
                get: { chosenLanguageCode },
                set: { newLanguageCode in
                    chosenLanguageCode = newLanguageCode
                    SpeechRecognitionLanguageSettings.chosenLanguageCode = newLanguageCode
                }
            )) {
                Text("Automatic").tag(String?.none)
                Divider()
                ForEach(SpeechRecognitionLanguageSettings.selectableLanguages) { speechRecognitionLanguage in
                    Text(speechRecognitionLanguage.displayName).tag(Optional(speechRecognitionLanguage.languageCode))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .pointerCursor()
        }
        .padding(.top, 4)
    }
}

/// "Words to recognize": the user's own names and terms, one per line, sent
/// first to the speech service (and listed for dictation cleanup). Kept on
/// this Mac only. Applies from the next recording.
struct TranscriptionVocabularyRow: View {
    @ObservedObject private var transcriptionVocabularyStore = TranscriptionVocabularyStore.shared
    @State private var isEditing = false
    @State private var editorText = ""

    private var summaryText: String {
        let userWords = transcriptionVocabularyStore.userWords
        guard !userWords.isEmpty else {
            return "Names and terms to get right."
        }
        let shownWords = userWords.prefix(4).joined(separator: ", ")
        return userWords.count > 4 ? "\(shownWords) and \(userWords.count - 4) more" : shownWords
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Words to recognize")
                        .font(DS.Typography.interface(size: 13, weight: .medium))
                        .foregroundColor(DS.Colors.textPrimary)
                    SettingsInfoLine(info: transcriptionVocabularyStore.userWords.isEmpty
                        ? "Names and terms speech recognition should get right, like your colleagues' names or product words."
                        : nil) {
                        SettingsRowDetail(text: summaryText)
                    }
                }

                Spacer(minLength: 8)

                if !isEditing {
                    Button(transcriptionVocabularyStore.userWords.isEmpty ? "Add words" : "Edit") {
                        editorText = transcriptionVocabularyStore.editorText
                        isEditing = true
                    }
                    .dsSecondaryButtonStyle(size: .small)
                    .pointerCursor()
                }
            }

            if isEditing {
                VStack(alignment: .leading, spacing: 6) {
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $editorText)
                            .font(DS.Typography.interface(size: 13))
                            .foregroundColor(DS.Colors.textPrimary)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 90, maxHeight: 160)
                        if editorText.isEmpty {
                            Text("One per line, for example:\nJuniper\nKubernetes")
                                .font(DS.Typography.interface(size: 13))
                                .foregroundColor(DS.Colors.textTertiary)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                            .strokeBorder(DS.Colors.borderStrong, lineWidth: 1)
                    )

                    HStack(spacing: 8) {
                        Text("Up to \(TranscriptionVocabularyStore.maximumWordCount), each under 50 characters. Saved on this Mac only.")
                            .font(DS.Typography.interface(size: 11))
                            .foregroundColor(DS.Colors.textTertiary)
                        Spacer(minLength: 8)
                        Button("Cancel") {
                            isEditing = false
                        }
                        .dsGhostButtonStyle(size: .small)
                        .pointerCursor()
                        Button("Save") {
                            transcriptionVocabularyStore.setUserWords(fromLines: editorText)
                            isEditing = false
                        }
                        .dsPrimaryButtonStyle(size: .small)
                        .pointerCursor()
                    }
                }
            }
        }
        .padding(.top, 4)
    }
}

/// Which Scribe model streams the words (v3 Live by default), in the
/// ElevenLabs Scribe row's editor. Read at each recording's start.
struct ElevenLabsScribeModelPicker: View {
    @State private var chosenModel = ElevenLabsScribeProtocol.chosenModel
    @State private var isBatchUsedForDictation = ElevenLabsScribeBatch.isUsedForDictation

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LayerFieldLabel(text: "Model")
            Picker("", selection: Binding(
                get: { chosenModel },
                set: { newModel in
                    chosenModel = newModel
                    ElevenLabsScribeProtocol.chosenModel = newModel
                }
            )) {
                ForEach(ElevenLabsScribeProtocol.Model.allCases) { scribeModel in
                    Text(scribeModel == ElevenLabsScribeProtocol.defaultModel
                         ? "\(scribeModel.displayText) (default)"
                         : scribeModel.displayText)
                        .tag(scribeModel)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .pointerCursor()

            // Dictate takes typed when let go can use the batch model: one
            // upload at key-up, no live words (ElevenLabsScribeBatchTranscription.swift).
            Toggle(isOn: Binding(
                get: { isBatchUsedForDictation },
                set: { isEnabled in
                    isBatchUsedForDictation = isEnabled
                    ElevenLabsScribeBatch.isUsedForDictation = isEnabled
                }
            )) {
                Text("Dictate with Scribe v3")
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
            }
            .tint(DS.Colors.controlTint)
            .pointerCursor()
            Text("Takes typed when you let go of the Dictate key go to ElevenLabs once, as a recording, to its most accurate model. No live words while you speak. Talking to an Elf stays live.")
                .font(DS.Typography.interface(size: 10))
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Says once that a saved OpenAI model OpenAI is shutting down was moved to
/// gpt-transcribe, until the user dismisses it.
struct RetiredTranscriptionModelNote: View {
    @State private var migratedRetiredModelName = WhisperTranscriptionSettings.migratedRetiredModelName

    var body: some View {
        if let migratedRetiredModelName {
            HStack(alignment: .top, spacing: 8) {
                Text("OpenAI shuts down \(migratedRetiredModelName) on 26 February 2027, so speech recognition now uses \(WhisperTranscriptionSettings.retiredOpenAIModelReplacement).")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("OK") {
                    WhisperTranscriptionSettings.dismissRetiredModelMigrationNote()
                    self.migratedRetiredModelName = nil
                }
                .dsGhostButtonStyle(size: .small)
                .pointerCursor()
            }
        }
    }
}

struct SpeechToTextLayerSection: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var onDeviceModelAssistant: OnDeviceModelAssistant
    @ObservedObject private var onDeviceVoiceModelStore = OnDeviceVoiceModelLayers.shared.store
    /// Keys are saved once per service (Settings › Providers & keys).
    @ObservedObject private var serviceAccountStore: ServiceAccountStore = .shared

    @State private var whisperBaseURLInput = WhisperTranscriptionSettings.baseURL
    @State private var whisperModelInput = WhisperTranscriptionSettings.modelName
    /// The provider whose editor is open, or nil when just listing.
    @State private var editingChoice: TranscriptionProviderChoice?
    /// True when the editor came from "Add": its button then makes it the
    /// one push-to-talk uses.
    @State private var isAddingNewChoice = false
    @State private var isShowingAddPicker = false
    /// The provider waiting for "Remove" to be confirmed (its key stays in Providers & keys).
    @State private var choicePendingRemoval: TranscriptionProviderChoice?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let editingChoice {
                editorPanel(for: editingChoice)
            } else {
                VStack(spacing: 6) {
                    ForEach(SpeechToTextProviderList.shownChoices(for: setupState)) { transcriptionProviderChoice in
                        providerRow(transcriptionProviderChoice)
                    }
                }
                if isShowingAddPicker {
                    addPicker
                } else {
                    ModelProviderAddButton(title: "Add speech recognition") { isShowingAddPicker = true }
                }
                SpeechRecognitionLanguagePicker(activeTranscriptionProviderChoice: companionManager.transcriptionProviderChoice)
                TranscriptionVocabularyRow()
                RetiredTranscriptionModelNote()
            }

            if let transcriptionUnavailableExplanation = companionManager.transcriptionUnavailableExplanation {
                Text(transcriptionUnavailableExplanation)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .confirmationDialog(
            "Remove \(choicePendingRemoval.map(title(for:)) ?? "this")?",
            isPresented: Binding(
                get: { choicePendingRemoval != nil },
                set: { isPresented in if !isPresented { choicePendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let choicePendingRemoval {
                    remove(choicePendingRemoval)
                }
                choicePendingRemoval = nil
            }
        } message: {
            Text(choicePendingRemoval == companionManager.transcriptionProviderChoice
                 ? "Push-to-talk switches to Apple's speech recognition. Its key stays in Settings › Providers & keys."
                 : "Its key stays in Settings › Providers & keys.")
        }
    }

    private var setupState: SpeechToTextSetupState {
        SpeechToTextSetupState(
            activeChoice: companionManager.transcriptionProviderChoice,
            isAssemblyAISetUp: serviceAccountStore.isSetUp(.assemblyAITranscription),
            whisperBaseURL: WhisperTranscriptionSettings.baseURL,
            hasWhisperKey: serviceAccountStore.key(for: .whisperTranscription) != nil,
            hasSavedWhisperEndpoint: WhisperTranscriptionSettings.hasSavedEndpoint,
            hasDownloadedSpeechModel: !onDeviceVoiceModelStore.installedModels(ofKind: .speechToText).isEmpty,
            isElevenLabsScribeSetUp: serviceAccountStore.isSetUp(.elevenLabsTranscription),
            isOpenAILiveSetUp: serviceAccountStore.isSetUp(.openAILiveTranscription),
            providersWithSavedKeys: Set(serviceAccountStore.accounts.map(\.provider))
        )
    }

    private func title(for transcriptionProviderChoice: TranscriptionProviderChoice) -> String {
        SpeechToTextProviderList.title(for: transcriptionProviderChoice, whisperBaseURL: WhisperTranscriptionSettings.baseURL)
    }

    // MARK: Rows

    private func providerRow(_ transcriptionProviderChoice: TranscriptionProviderChoice) -> some View {
        ModelProviderRow(
            title: title(for: transcriptionProviderChoice),
            detail: detail(for: transcriptionProviderChoice),
            isActive: transcriptionProviderChoice == companionManager.transcriptionProviderChoice,
            badges: notReadyBadgeText(for: transcriptionProviderChoice).map { [ModelProviderRowBadge(text: $0, tone: .warning)] } ?? [],
            onSelect: { companionManager.setTranscriptionProviderChoice(transcriptionProviderChoice) },
            onEdit: { startEditing(transcriptionProviderChoice) },
            onRemove: SpeechToTextProviderList.canRemove(transcriptionProviderChoice)
                ? { choicePendingRemoval = transcriptionProviderChoice }
                : nil,
            selectAccessibilityName: "Use for speech recognition"
        )
    }

    private func detail(for transcriptionProviderChoice: TranscriptionProviderChoice) -> String {
        switch transcriptionProviderChoice {
        case .appleOnDevice:
            return "On this Mac · private and free"
        case .assemblyAI:
            return "Cloud · fast streaming recognition"
        case .elevenLabsScribe:
            return "Cloud · streaming, with your ElevenLabs key"
        case .openAILive:
            return "Cloud · live, with your OpenAI key"
        case .openAICompatibleWhisper:
            let whereItRuns = LocalModelServerPreset.isLocalBaseURL(WhisperTranscriptionSettings.baseURL) ? "on this Mac" : "cloud"
            return "\(WhisperTranscriptionSettings.modelName) · \(whereItRuns)"
        case .onDeviceModel:
            guard let activeModelIdentifier = onDeviceVoiceModelStore.activeSpeechToTextModelIdentifier else {
                return "No model chosen yet"
            }
            let modelName = onDeviceVoiceModelStore.installedModels(ofKind: .speechToText)
                .first { $0.id == activeModelIdentifier }?.displayName ?? activeModelIdentifier
            return "\(modelName) · on this Mac"
        }
    }

    private func notReadyBadgeText(for transcriptionProviderChoice: TranscriptionProviderChoice) -> String? {
        switch transcriptionProviderChoice {
        case .appleOnDevice:
            return nil
        case .assemblyAI:
            return serviceAccountStore.key(for: .assemblyAITranscription) != nil ? nil : "needs key"
        case .elevenLabsScribe:
            return serviceAccountStore.key(for: .elevenLabsTranscription) != nil ? nil : "needs key"
        case .openAILive:
            return serviceAccountStore.key(for: .openAILiveTranscription) != nil ? nil : "needs key"
        case .openAICompatibleWhisper:
            return LocalModelServerPreset.isLocalBaseURL(WhisperTranscriptionSettings.baseURL) || setupState.hasWhisperKey ? nil : "needs key"
        case .onDeviceModel:
            return OnDeviceVoiceModelLayers.shared.isReady(kind: .speechToText) ? nil : "pick a model"
        }
    }

    // MARK: Adding

    private var addPicker: some View {
        ModelProviderAddPicker(onCancel: { isShowingAddPicker = false }) {
            ForEach([ModelProviderAddGroup.cloud, .onThisMac]) { group in
                ModelProviderPresetGroup(group: group) {
                    let groupChoices = SpeechToTextAddChoice.allCases.filter { $0.group == group }
                    let groupHasSubtitle = groupChoices.contains { SpeechToTextProviderList.tileSubtitle(for: $0, setupState: setupState) != nil }
                    ForEach(groupChoices) { addChoice in
                        ModelProviderPresetTile(
                            title: addChoice.title,
                            subtitle: SpeechToTextProviderList.tileSubtitle(for: addChoice, setupState: setupState),
                            reservesSubtitleLine: groupHasSubtitle
                        ) {
                            startAdding(addChoice)
                        }
                    }
                }
            }
        }
    }

    private func startAdding(_ addChoice: SpeechToTextAddChoice) {
        resetWhisperInputs()
        if let endpointPreset = addChoice.endpointPreset {
            whisperBaseURLInput = endpointPreset.baseURL
            whisperModelInput = endpointPreset.modelName
        }
        isShowingAddPicker = false
        isAddingNewChoice = true
        editingChoice = addChoice.transcriptionChoice
    }

    private func startEditing(_ transcriptionProviderChoice: TranscriptionProviderChoice) {
        resetWhisperInputs()
        isAddingNewChoice = false
        editingChoice = transcriptionProviderChoice
    }

    // MARK: Editor

    private func editorPanel(for transcriptionProviderChoice: TranscriptionProviderChoice) -> some View {
        let editorTitle = transcriptionProviderChoice == .openAICompatibleWhisper
            ? SpeechToTextProviderList.whisperTitle(baseURL: whisperBaseURLInput)
            : SpeechToTextProviderList.title(for: transcriptionProviderChoice, whisperBaseURL: whisperBaseURLInput)
        // Fields that save as they change (a key, a download) have nothing
        // to cancel once set up; a new provider or an endpoint draft does.
        let hasSomethingToCancel = isAddingNewChoice || transcriptionProviderChoice == .openAICompatibleWhisper
        let cancelAction: (() -> Void)? = hasSomethingToCancel ? { cancelEditing() } : nil
        let primaryTitle: String = isAddingNewChoice ? "Use for speech recognition" : "Done"
        return ModelProviderEditorPanel(
            title: editorTitle,
            explanation: transcriptionProviderChoice.explanation,
            primaryTitle: primaryTitle,
            onPrimary: { finishEditing() },
            onCancel: cancelAction
        ) {
            switch transcriptionProviderChoice {
            case .appleOnDevice:
                AppleSpeechModelStatusRow(onDeviceModelAssistant: onDeviceModelAssistant)
            case .assemblyAI:
                AccountKeyPicker(
                    kind: ServiceAccountKind(provider: .assemblyAI),
                    chosenAccountIdentifier: serviceAccountStore.chosenAccountIdentifier(for: .assemblyAITranscription),
                    onChooseAccount: { chosenAccountIdentifier in
                        serviceAccountStore.chooseAccount(chosenAccountIdentifier, for: .assemblyAITranscription)
                        companionManager.applyTranscriptionProviderChoice()
                    }
                )
            case .elevenLabsScribe:
                AccountKeyPicker(
                    kind: ServiceAccountKind(provider: .elevenLabs),
                    chosenAccountIdentifier: serviceAccountStore.chosenAccountIdentifier(for: .elevenLabsTranscription),
                    onChooseAccount: { chosenAccountIdentifier in
                        serviceAccountStore.chooseAccount(chosenAccountIdentifier, for: .elevenLabsTranscription)
                        companionManager.applyTranscriptionProviderChoice()
                    }
                )
                ElevenLabsScribeModelPicker()
            case .openAILive:
                AccountKeyPicker(
                    kind: ServiceAccountKind(provider: .openAI),
                    chosenAccountIdentifier: serviceAccountStore.chosenAccountIdentifier(for: .openAILiveTranscription),
                    onChooseAccount: { chosenAccountIdentifier in
                        serviceAccountStore.chooseAccount(chosenAccountIdentifier, for: .openAILiveTranscription)
                        companionManager.applyTranscriptionProviderChoice()
                    }
                )
            case .openAICompatibleWhisper:
                whisperEndpointFields
            case .onDeviceModel:
                OnDeviceVoiceModelSection(kind: .speechToText, onActiveModelChanged: {
                    companionManager.applyTranscriptionProviderChoice()
                })
            }
        }
    }

    private func finishEditing() {
        if editingChoice == .openAICompatibleWhisper {
            saveWhisperEndpoint()
        }
        // The row stays in the list from now on, with the key it picked.
        if let editingSlot = editingChoice.flatMap(Self.accountSlot(for:)) {
            serviceAccountStore.markSetUp(editingSlot, accountIdentifier: serviceAccountStore.account(for: editingSlot)?.id)
        }
        if isAddingNewChoice, let editingChoice {
            companionManager.setTranscriptionProviderChoice(editingChoice)
        }
        editingChoice = nil
        isAddingNewChoice = false
    }

    /// Which saved-key use each choice is.
    static func accountSlot(for transcriptionProviderChoice: TranscriptionProviderChoice) -> ServiceAccountSlot? {
        switch transcriptionProviderChoice {
        case .assemblyAI: return .assemblyAITranscription
        case .elevenLabsScribe: return .elevenLabsTranscription
        case .openAILive: return .openAILiveTranscription
        case .openAICompatibleWhisper: return .whisperTranscription
        case .appleOnDevice, .onDeviceModel: return nil
        }
    }

    private func cancelEditing() {
        resetWhisperInputs()
        editingChoice = nil
        isAddingNewChoice = false
    }

    /// Takes the row out of this layer; its key stays in Settings › Providers & keys.
    private func remove(_ transcriptionProviderChoice: TranscriptionProviderChoice) {
        switch transcriptionProviderChoice {
        case .assemblyAI:
            serviceAccountStore.clearSetUp(.assemblyAITranscription)
        case .elevenLabsScribe:
            serviceAccountStore.clearSetUp(.elevenLabsTranscription)
        case .openAILive:
            serviceAccountStore.clearSetUp(.openAILiveTranscription)
        case .openAICompatibleWhisper:
            serviceAccountStore.clearSetUp(.whisperTranscription)
            WhisperTranscriptionSettings.resetEndpoint()
            resetWhisperInputs()
        case .appleOnDevice, .onDeviceModel:
            return
        }
        let choiceAfterRemoving = SpeechToTextProviderList.choiceAfterRemoving(
            transcriptionProviderChoice,
            activeChoice: companionManager.transcriptionProviderChoice
        )
        if choiceAfterRemoving != companionManager.transcriptionProviderChoice {
            companionManager.setTranscriptionProviderChoice(choiceAfterRemoving)
        } else {
            companionManager.applyTranscriptionProviderChoice()
        }
    }

    private var whisperEndpointFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            EndpointPresetButtons(
                presets: WhisperTranscriptionEndpointPreset.allCases,
                title: { $0.displayName },
                onSelect: { whisperTranscriptionEndpointPreset in
                    whisperBaseURLInput = whisperTranscriptionEndpointPreset.baseURL
                    whisperModelInput = whisperTranscriptionEndpointPreset.modelName
                }
            )

            LayerFieldLabel(text: "Endpoint and model")
            HStack(spacing: 6) {
                TextField(WhisperTranscriptionSettings.defaultBaseURL, text: $whisperBaseURLInput)
                    .textFieldStyle(.roundedBorder)
                TextField(WhisperTranscriptionSettings.defaultModelName, text: $whisperModelInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 170)
            }
            Text("A local server such as faster-whisper-server / Speaches at http://localhost:8000/v1 keeps your voice on this Mac and needs no key.")
                .font(DS.Typography.interface(size: 10))
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            // The key comes from the account of the address's service (an
            // OpenAI key saved for a model works here too).
            if let whisperAccountKind = ServiceAccountKind.forBaseURL(whisperBaseURLInput) {
                AccountKeyPicker(
                    kind: whisperAccountKind,
                    chosenAccountIdentifier: serviceAccountStore.chosenAccountIdentifier(for: .whisperTranscription),
                    isKeyOptional: LocalModelServerPreset.isLocalBaseURL(whisperBaseURLInput),
                    onChooseAccount: { chosenAccountIdentifier in
                        serviceAccountStore.chooseAccount(chosenAccountIdentifier, for: .whisperTranscription)
                        companionManager.applyTranscriptionProviderChoice()
                    }
                )
            }
        }
    }

    private func resetWhisperInputs() {
        whisperBaseURLInput = WhisperTranscriptionSettings.baseURL
        whisperModelInput = WhisperTranscriptionSettings.modelName
    }

    private func saveWhisperEndpoint() {
        WhisperTranscriptionSettings.baseURL = whisperBaseURLInput.trimmingCharacters(in: .whitespaces)
        WhisperTranscriptionSettings.modelName = whisperModelInput.trimmingCharacters(in: .whitespaces)
        companionManager.applyTranscriptionProviderChoice()
    }
}

/// Status of Apple's on-device speech model, with a download button on
/// macOS 26+ so the first push-to-talk doesn't wait for it.
struct AppleSpeechModelStatusRow: View {
    @ObservedObject var onDeviceModelAssistant: OnDeviceModelAssistant

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.badge.mic")
                .foregroundColor(DS.Colors.textTertiary)
            Text(statusText)
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if onDeviceModelAssistant.appleSpeechModelStatus == .notDownloaded {
                Button("Download now") { onDeviceModelAssistant.downloadAppleSpeechModel() }
                    .controlSize(.small)
                    .pointerCursor()
            }
            if let appleSpeechModelDownloadFraction = onDeviceModelAssistant.appleSpeechModelDownloadFraction {
                ProgressView(value: appleSpeechModelDownloadFraction)
                    .frame(width: 90)
            }
        }
    }

    private var statusText: String {
        switch onDeviceModelAssistant.appleSpeechModelStatus {
        case .checking: return "Checking Apple's speech model…"
        case .builtIn: return "Uses macOS's built-in speech recognition."
        case .unsupportedLanguage: return "Your language isn't supported on-device; elfhub will use English."
        case .notDownloaded: return "Apple's speech model for your language isn't downloaded yet (it also downloads on first use)."
        case .downloading: return "Downloading Apple's speech model…"
        case .installed: return "Apple's speech model is installed on this Mac."
        }
    }
}

// MARK: - 2. Language model

struct LanguageModelLayerSection: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var providerConfigurationStore: ProviderConfigurationStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ProviderSettingsView(
                store: providerConfigurationStore,
                onDeviceModelAssistant: companionManager.onDeviceModelAssistant
            )

            if providerConfigurationStore.isActiveConfigurationReady && !companionManager.activeLanguageModelSeesScreen {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "eye.slash")
                        .foregroundColor(DS.Colors.textTertiary)
                    SettingsInfoLine(info: "This model is text-only: elfhub will talk and chat, but won't see your screen, point, or act. Pick a multimodal model for that.") {
                        SettingsRowDetail(text: "Text-only model: it can't see your screen or act.")
                    }
                }
            }
        }
        // A ChatGPT sign-in finishes even if its editor was closed meanwhile.
        .finishesChatGPTPlanSignIn(providerConfigurationStore: providerConfigurationStore)
    }
}

// MARK: - On-device model assistant (language models via Ollama)

struct OnDeviceLanguageModelAssistantView: View {
    @ObservedObject var onDeviceModelAssistant: OnDeviceModelAssistant
    @ObservedObject var providerConfigurationStore: ProviderConfigurationStore

    @State private var customModelNameInput = ""
    /// The downloaded model waiting for "Delete" to be confirmed (gigabytes
    /// to download again).
    @State private var modelNamePendingDeletion: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ollamaStatusRow

            if case .running = onDeviceModelAssistant.ollamaServerStatus {
                recommendedModelList
                customModelRow
                otherInstalledModelList
            }

            if let lastProblemDescription = onDeviceModelAssistant.lastProblemDescription {
                Text(lastProblemDescription)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            await onDeviceModelAssistant.refreshOllamaStatus()
        }
        .confirmationDialog(
            "Delete \(modelNamePendingDeletion ?? "this model") from this Mac?",
            isPresented: Binding(
                get: { modelNamePendingDeletion != nil },
                set: { isPresented in if !isPresented { modelNamePendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete model", role: .destructive) {
                if let modelNamePendingDeletion {
                    onDeviceModelAssistant.deleteLanguageModel(named: modelNamePendingDeletion)
                }
                modelNamePendingDeletion = nil
            }
        } message: {
            Text("You'd need to download it again to use it.")
        }
    }

    // MARK: Ollama status

    @ViewBuilder
    private var ollamaStatusRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "shippingbox")
                .foregroundColor(DS.Colors.textTertiary)
            VStack(alignment: .leading, spacing: 2) {
                Text(ollamaStatusTitle)
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
                Text(ollamaStatusDetail)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            switch onDeviceModelAssistant.ollamaServerStatus {
            case .checking:
                ProgressView().controlSize(.small)
            case .notInstalled:
                Button("Get Ollama") { onDeviceModelAssistant.openOllamaDownloadPage() }
                    .help("Opens ollama.com in your browser")
                    .pointerCursor()
                Button("Check again") {
                    Task { await onDeviceModelAssistant.refreshOllamaStatus() }
                }
                .pointerCursor()
            case .installedButNotRunning:
                Button("Start Ollama") { onDeviceModelAssistant.startOllama() }
                    .pointerCursor()
            case .running:
                Button(action: {
                    Task { await onDeviceModelAssistant.refreshOllamaStatus() }
                }) {
                    Image(systemName: "arrow.clockwise")
                        .foregroundColor(DS.Colors.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Refresh")
                .pointerCursor()
            }
        }
    }

    private var ollamaStatusTitle: String {
        switch onDeviceModelAssistant.ollamaServerStatus {
        case .checking: return "Looking for Ollama…"
        case .notInstalled: return "Ollama isn't installed"
        case .installedButNotRunning: return "Ollama is installed but not running"
        case let .running(version): return "Ollama \(version) is running"
        }
    }

    private var ollamaStatusDetail: String {
        switch onDeviceModelAssistant.ollamaServerStatus {
        case .checking: return "Ollama is a free app that runs open models on your Mac."
        case .notInstalled: return "Ollama is a free app that downloads and runs open models on your Mac. Install it, open it, then check again."
        case .installedButNotRunning: return "Start it to download and run models."
        case .running: return "This Mac has \(OnDeviceModelCatalog.installedMemoryInGigabytes) GB of memory. Models run fully offline once downloaded."
        }
    }

    // MARK: Recommended models

    private var recommendedModelList: some View {
        VStack(alignment: .leading, spacing: 6) {
            LayerFieldLabel(text: "Recommended")
            ForEach(OnDeviceModelCatalog.recommendedLanguageModels) { recommendedModel in
                onDeviceModelRow(
                    modelName: recommendedModel.id,
                    title: recommendedModel.displayName,
                    detail: "\(recommendedModel.summary) ≈\(String(format: "%.1f", recommendedModel.approximateDownloadSizeInGigabytes)) GB",
                    seesScreen: recommendedModel.seesScreen,
                    memoryWarning: recommendedModel.recommendedMemoryInGigabytes > OnDeviceModelCatalog.installedMemoryInGigabytes
                        ? "Works best with \(recommendedModel.recommendedMemoryInGigabytes) GB of memory"
                        : nil
                )
            }
        }
    }

    private var customModelRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            LayerFieldLabel(text: "Any other Ollama model")
            HStack(spacing: 6) {
                TextField("model name, e.g. llava:7b", text: $customModelNameInput)
                    .textFieldStyle(.roundedBorder)
                Button("Download") {
                    onDeviceModelAssistant.downloadLanguageModel(named: customModelNameInput)
                    customModelNameInput = ""
                }
                .disabled(customModelNameInput.trimmingCharacters(in: .whitespaces).isEmpty)
                .pointerCursor()
            }
        }
    }

    @ViewBuilder
    private var otherInstalledModelList: some View {
        let otherInstalledModels = onDeviceModelAssistant.installedLanguageModels.filter { installedModel in
            !OnDeviceModelCatalog.recommendedLanguageModels.contains { OllamaWireFormat.modelNamesMatch($0.id, installedModel.name) }
        }
        let downloadingModelNames = onDeviceModelAssistant.activeDownloadProgressByModelName.keys.filter { downloadingModelName in
            !OnDeviceModelCatalog.recommendedLanguageModels.contains { $0.id == downloadingModelName }
                && !otherInstalledModels.contains { OllamaWireFormat.modelNamesMatch($0.name, downloadingModelName) }
        }
        if !otherInstalledModels.isEmpty || !downloadingModelNames.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                LayerFieldLabel(text: "Also on this Mac")
                ForEach(otherInstalledModels) { installedModel in
                    onDeviceModelRow(
                        modelName: installedModel.name,
                        title: installedModel.name,
                        detail: [installedModel.parameterSize, installedModel.formattedSize].compactMap { $0 }.joined(separator: " · "),
                        seesScreen: nil,
                        memoryWarning: nil
                    )
                }
                ForEach(downloadingModelNames.sorted(), id: \.self) { downloadingModelName in
                    onDeviceModelRow(modelName: downloadingModelName, title: downloadingModelName, detail: "", seesScreen: nil, memoryWarning: nil)
                }
            }
        }
    }

    // MARK: Row

    private func onDeviceModelRow(
        modelName: String,
        title: String,
        detail: String,
        seesScreen: Bool?,
        memoryWarning: String?
    ) -> some View {
        let downloadProgress = onDeviceModelAssistant.activeDownloadProgressByModelName[modelName]
        let isInstalled = onDeviceModelAssistant.isInstalled(modelName: modelName)
        let isActiveModel = providerConfigurationStore.activeConfiguration.map { activeConfiguration in
            activeConfiguration.presetIdentifier == LocalModelServerPreset.ollama.rawValue
                && OllamaWireFormat.modelNamesMatch(activeConfiguration.model, modelName)
        } ?? false

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(DS.Typography.interface(size: 12, weight: .medium))
                            .foregroundColor(DS.Colors.textPrimary)
                        if let seesScreen {
                            Text(seesScreen ? "sees screen" : "text only")
                                .font(DS.Typography.interface(size: 9, weight: .medium))
                                .foregroundColor(seesScreen ? DS.Colors.success : DS.Colors.textTertiary)
                        }
                    }
                    if !detail.isEmpty {
                        Text(detail)
                            .font(DS.Typography.interface(size: 10))
                            .foregroundColor(DS.Colors.textTertiary)
                            .lineLimit(1)
                    }
                    if let memoryWarning, !isInstalled {
                        Text(memoryWarning)
                            .font(DS.Typography.interface(size: 10))
                            .foregroundColor(DS.Colors.warning)
                    }
                }

                Spacer()

                if downloadProgress != nil {
                    Button("Cancel") { onDeviceModelAssistant.cancelDownload(ofModelNamed: modelName) }
                        .controlSize(.small)
                        .pointerCursor()
                } else if isInstalled {
                    if isActiveModel {
                        InUseBadge()
                    } else {
                        Button("Use") {
                            Task {
                                await onDeviceModelAssistant.useLanguageModel(named: modelName, in: providerConfigurationStore)
                            }
                        }
                        .controlSize(.small)
                        .pointerCursor()
                    }
                    Button(action: { modelNamePendingDeletion = modelName }) {
                        Image(systemName: "trash")
                            .foregroundColor(DS.Colors.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Delete from this Mac")
                    .pointerCursor()
                } else {
                    Button("Download") { onDeviceModelAssistant.downloadLanguageModel(named: modelName) }
                        .controlSize(.small)
                        .pointerCursor()
                }
            }

            if let downloadProgress {
                HStack(spacing: 8) {
                    if let fractionCompleted = downloadProgress.fractionCompleted {
                        ProgressView(value: fractionCompleted)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Text(downloadProgressText(downloadProgress))
                        .font(DS.Typography.interface(size: 10))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize()
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(DS.Colors.contrastTint.opacity(isActiveModel ? 0.08 : 0.03))
        )
    }

    private func downloadProgressText(_ downloadProgress: OllamaDownloadProgress) -> String {
        guard downloadProgress.totalBytes > 0 else { return downloadProgress.statusText }
        let completedText = ByteCountFormatter.string(fromByteCount: downloadProgress.completedBytes, countStyle: .file)
        let totalText = ByteCountFormatter.string(fromByteCount: downloadProgress.totalBytes, countStyle: .file)
        return "\(downloadProgress.statusText) \(completedText) of \(totalText)"
    }
}

// MARK: - 3. Text-to-speech

struct TextToSpeechLayerSection: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject private var onDeviceVoiceModelStore = OnDeviceVoiceModelLayers.shared.store
    /// Keys are saved once per service (Settings › Providers & keys).
    @ObservedObject private var serviceAccountStore: ServiceAccountStore = .shared

    @State private var speechBaseURLInput = OpenAICompatibleSpeechSettings.baseURL
    @State private var speechModelInput = OpenAICompatibleSpeechSettings.modelName
    @State private var speechVoiceInput = OpenAICompatibleSpeechSettings.voiceName
    @State private var selectedSystemVoiceIdentifier = SystemVoiceSettings.selectedVoiceIdentifier ?? ""
    @State private var isShowingSystemVoiceChooser = false
    /// The voice whose editor is open, or nil when just listing.
    @State private var editingMode: SpeechOutputMode?
    /// True when the editor came from "Add": its button then makes it the
    /// voice in use.
    @State private var isAddingNewMode = false
    @State private var isShowingAddPicker = false
    /// The voice waiting for "Remove" to be confirmed (its key stays in Providers & keys).
    @State private var modePendingRemoval: SpeechOutputMode?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let editingMode {
                editorPanel(for: editingMode)
            } else {
                VStack(spacing: 6) {
                    ForEach(TextToSpeechProviderList.shownModes(for: setupState)) { speechOutputMode in
                        providerRow(speechOutputMode)
                    }
                }
                if isShowingAddPicker {
                    addPicker
                } else {
                    ModelProviderAddButton(title: "Add a voice") { isShowingAddPicker = true }
                }
            }

            if let speechOutputUnavailableExplanation = companionManager.speechOutputUnavailableExplanation {
                Text(speechOutputUnavailableExplanation)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if companionManager.speechOutputMode != .off && editingMode == nil {
                Button(action: { companionManager.previewCurrentVoice() }) {
                    HStack(spacing: 4) {
                        Image(systemName: "play.circle")
                        Text("Preview voice")
                    }
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                }
                .pointerCursor()
            }
        }
        .confirmationDialog(
            "Remove \(modePendingRemoval.map(title(for:)) ?? "this voice")?",
            isPresented: Binding(
                get: { modePendingRemoval != nil },
                set: { isPresented in if !isPresented { modePendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let modePendingRemoval {
                    remove(modePendingRemoval)
                }
                modePendingRemoval = nil
            }
        } message: {
            Text(modePendingRemoval == companionManager.speechOutputMode
                 ? "Your Elf switches to Apple's voices. Its key stays in Settings › Providers & keys."
                 : "Its key stays in Settings › Providers & keys.")
        }
    }

    private var setupState: TextToSpeechSetupState {
        TextToSpeechSetupState(
            activeMode: companionManager.speechOutputMode,
            isElevenLabsSetUp: serviceAccountStore.isSetUp(.elevenLabsVoice),
            openAICompatibleBaseURL: OpenAICompatibleSpeechSettings.baseURL,
            hasOpenAICompatibleKey: serviceAccountStore.key(for: .openAICompatibleVoice) != nil,
            hasSavedOpenAICompatibleEndpoint: OpenAICompatibleSpeechSettings.hasSavedEndpoint,
            hasDownloadedVoiceModel: !onDeviceVoiceModelStore.installedModels(ofKind: .textToSpeech).isEmpty,
            providersWithSavedKeys: Set(serviceAccountStore.accounts.map(\.provider))
        )
    }

    private func title(for speechOutputMode: SpeechOutputMode) -> String {
        TextToSpeechProviderList.title(for: speechOutputMode, openAICompatibleBaseURL: OpenAICompatibleSpeechSettings.baseURL)
    }

    // MARK: Rows

    private func providerRow(_ speechOutputMode: SpeechOutputMode) -> some View {
        ModelProviderRow(
            title: title(for: speechOutputMode),
            detail: detail(for: speechOutputMode),
            isActive: speechOutputMode == companionManager.speechOutputMode,
            badges: notReadyBadgeText(for: speechOutputMode).map { [ModelProviderRowBadge(text: $0, tone: .warning)] } ?? [],
            isQuiet: speechOutputMode == .off,
            onSelect: { companionManager.setSpeechOutputMode(speechOutputMode) },
            onEdit: speechOutputMode == .off ? nil : { startEditing(speechOutputMode) },
            onRemove: TextToSpeechProviderList.canRemove(speechOutputMode)
                ? { modePendingRemoval = speechOutputMode }
                : nil,
            selectAccessibilityName: "Use this voice"
        )
    }

    private func detail(for speechOutputMode: SpeechOutputMode) -> String {
        switch speechOutputMode {
        case .system:
            return "\(selectedSystemVoiceTitle) · on this Mac"
        case .elevenLabs:
            let voiceName = ElevenLabsVoiceDirectory.shared.displayName(forVoiceIdentifier: companionManager.elevenLabsVoiceIdentifier) ?? "Chosen voice"
            return companionManager.chosenElevenLabsVoiceIdentifier == nil ? "Automatic (\(voiceName)) · cloud" : "\(voiceName) · cloud"
        case .openAICompatibleSpeech:
            let whereItRuns = LocalModelServerPreset.isLocalBaseURL(OpenAICompatibleSpeechSettings.baseURL) ? "on this Mac" : "cloud"
            return "\(OpenAICompatibleSpeechSettings.modelName) · \(OpenAICompatibleSpeechSettings.voiceName) · \(whereItRuns)"
        case .onDeviceModel:
            guard let activeModelIdentifier = onDeviceVoiceModelStore.activeTextToSpeechModelIdentifier else {
                return "No voice model chosen yet"
            }
            let modelName = onDeviceVoiceModelStore.installedModels(ofKind: .textToSpeech)
                .first { $0.id == activeModelIdentifier }?.displayName ?? activeModelIdentifier
            if let voiceIdentifier = onDeviceVoiceModelStore.voiceIdentifier(forModelIdentifier: activeModelIdentifier) {
                return "\(modelName) · \(OnDeviceVoiceModelCatalog.displayName(forVoiceIdentifier: voiceIdentifier)) · on this Mac"
            }
            return "\(modelName) · on this Mac"
        case .off:
            return "Replies show as captions only"
        }
    }

    private func notReadyBadgeText(for speechOutputMode: SpeechOutputMode) -> String? {
        switch speechOutputMode {
        case .system, .off:
            return nil
        case .elevenLabs:
            return serviceAccountStore.key(for: .elevenLabsVoice) != nil ? nil : "needs key"
        case .openAICompatibleSpeech:
            return OpenAICompatibleSpeechSettings.isReady ? nil : "needs key"
        case .onDeviceModel:
            return OnDeviceVoiceModelLayers.shared.isReady(kind: .textToSpeech) ? nil : "pick a model"
        }
    }

    // MARK: Adding

    private var addPicker: some View {
        ModelProviderAddPicker(onCancel: { isShowingAddPicker = false }) {
            ForEach([ModelProviderAddGroup.cloud, .onThisMac]) { group in
                ModelProviderPresetGroup(group: group) {
                    let groupChoices = TextToSpeechAddChoice.allCases.filter { $0.group == group }
                    let groupHasSubtitle = groupChoices.contains { TextToSpeechProviderList.tileSubtitle(for: $0, setupState: setupState) != nil }
                    ForEach(groupChoices) { addChoice in
                        ModelProviderPresetTile(
                            title: addChoice.title,
                            subtitle: TextToSpeechProviderList.tileSubtitle(for: addChoice, setupState: setupState),
                            reservesSubtitleLine: groupHasSubtitle
                        ) {
                            startAdding(addChoice)
                        }
                    }
                }
            }
        }
    }

    private func startAdding(_ addChoice: TextToSpeechAddChoice) {
        resetOpenAICompatibleSpeechInputs()
        if let endpointPreset = addChoice.endpointPreset {
            speechBaseURLInput = endpointPreset.baseURL
            speechModelInput = endpointPreset.modelName
            speechVoiceInput = endpointPreset.voiceName
        }
        isShowingAddPicker = false
        isAddingNewMode = true
        editingMode = addChoice.outputMode
    }

    private func startEditing(_ speechOutputMode: SpeechOutputMode) {
        resetOpenAICompatibleSpeechInputs()
        isAddingNewMode = false
        editingMode = speechOutputMode
    }

    // MARK: Editor

    private func editorPanel(for speechOutputMode: SpeechOutputMode) -> some View {
        let editorTitle = speechOutputMode == .openAICompatibleSpeech
            ? TextToSpeechProviderList.openAICompatibleTitle(baseURL: speechBaseURLInput)
            : title(for: speechOutputMode)
        // Fields that save as they change (a key, a voice, a download) have
        // nothing to cancel once set up; a new voice or an endpoint draft does.
        let hasSomethingToCancel = isAddingNewMode || speechOutputMode == .openAICompatibleSpeech
        let cancelAction: (() -> Void)? = hasSomethingToCancel ? { cancelEditing() } : nil
        let primaryTitle: String = isAddingNewMode ? "Use this voice" : "Done"
        return ModelProviderEditorPanel(
            title: editorTitle,
            explanation: speechOutputMode.explanation,
            primaryTitle: primaryTitle,
            onPrimary: { finishEditing() },
            onCancel: cancelAction
        ) {
            switch speechOutputMode {
            case .system:
                systemVoiceFields
            case .elevenLabs:
                elevenLabsFields
            case .openAICompatibleSpeech:
                openAICompatibleSpeechFields
            case .onDeviceModel:
                OnDeviceVoiceModelSection(kind: .textToSpeech, onActiveModelChanged: {
                    companionManager.objectWillChange.send()
                })
            case .off:
                EmptyView()
            }
        }
    }

    private func finishEditing() {
        if editingMode == .openAICompatibleSpeech {
            saveOpenAICompatibleSpeechSettings()
        }
        // The row stays in the list from now on, with the key it picked.
        if let editingSlot = editingMode.flatMap(Self.accountSlot(for:)) {
            serviceAccountStore.markSetUp(editingSlot, accountIdentifier: serviceAccountStore.account(for: editingSlot)?.id)
        }
        if isAddingNewMode, let editingMode {
            companionManager.setSpeechOutputMode(editingMode)
        }
        editingMode = nil
        isAddingNewMode = false
    }

    private func cancelEditing() {
        resetOpenAICompatibleSpeechInputs()
        editingMode = nil
        isAddingNewMode = false
    }

    /// Which saved-key use each voice is.
    static func accountSlot(for speechOutputMode: SpeechOutputMode) -> ServiceAccountSlot? {
        switch speechOutputMode {
        case .elevenLabs: return .elevenLabsVoice
        case .openAICompatibleSpeech: return .openAICompatibleVoice
        case .system, .onDeviceModel, .off: return nil
        }
    }

    /// Takes the voice out of this layer; its key stays in Settings › Providers & keys.
    private func remove(_ speechOutputMode: SpeechOutputMode) {
        switch speechOutputMode {
        case .elevenLabs:
            serviceAccountStore.clearSetUp(.elevenLabsVoice)
        case .openAICompatibleSpeech:
            serviceAccountStore.clearSetUp(.openAICompatibleVoice)
            OpenAICompatibleSpeechSettings.resetEndpoint()
            resetOpenAICompatibleSpeechInputs()
        case .system, .onDeviceModel, .off:
            return
        }
        let modeAfterRemoving = TextToSpeechProviderList.modeAfterRemoving(speechOutputMode, activeMode: companionManager.speechOutputMode)
        if modeAfterRemoving != companionManager.speechOutputMode {
            companionManager.setSpeechOutputMode(modeAfterRemoving)
        } else {
            companionManager.objectWillChange.send()
        }
    }

    private func resetOpenAICompatibleSpeechInputs() {
        speechBaseURLInput = OpenAICompatibleSpeechSettings.baseURL
        speechModelInput = OpenAICompatibleSpeechSettings.modelName
        speechVoiceInput = OpenAICompatibleSpeechSettings.voiceName
    }

    /// The chosen voice (or the system default) with a button that opens the
    /// voice chooser — a flat menu can't hold the dozens of installed voices.
    private var systemVoiceFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            LayerFieldLabel(text: "Voice")
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(selectedSystemVoiceTitle)
                        .font(DS.Typography.interface(size: 13, weight: .medium))
                        .foregroundColor(DS.Colors.textPrimary)
                    Text(selectedSystemVoiceDetail)
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                }
                Spacer()
                Button("Choose…") { isShowingSystemVoiceChooser = true }
                    .pointerCursor()
                Button("Get better voices") { SystemVoiceSettings.openVoiceDownloadSettings() }
                    .help("Premium and Enhanced voices download free in System Settings › Accessibility › Spoken Content")
                    .pointerCursor()
            }
        }
        .sheet(isPresented: $isShowingSystemVoiceChooser) {
            SystemVoiceChooserSheet(selectedVoiceIdentifier: Binding(
                get: { selectedSystemVoiceIdentifier },
                set: { newVoiceIdentifier in
                    selectedSystemVoiceIdentifier = newVoiceIdentifier
                    SystemVoiceSettings.selectedVoiceIdentifier = newVoiceIdentifier.isEmpty ? nil : newVoiceIdentifier
                }
            ), elfName: companionManager.elfManager.mainElf.configuration.identity.name)
        }
    }

    /// The chosen voice, if it's still installed.
    private var selectedSystemVoiceOption: SystemVoiceOption? {
        guard !selectedSystemVoiceIdentifier.isEmpty else { return nil }
        return SystemVoiceCatalog.voiceOption(withIdentifier: selectedSystemVoiceIdentifier)
    }

    private var selectedSystemVoiceTitle: String {
        if let selectedSystemVoiceOption {
            return selectedSystemVoiceOption.displayName
        }
        if let mostNaturalInstalledVoice = SystemVoiceCatalog.mostNaturalInstalledVoice() {
            return "Automatic (\(mostNaturalInstalledVoice.displayName))"
        }
        if let systemDefaultVoiceName = SystemVoiceCatalog.systemDefaultVoiceName() {
            return "System default (\(systemDefaultVoiceName))"
        }
        return "System default"
    }

    private var selectedSystemVoiceDetail: String {
        guard let selectedSystemVoiceOption else {
            if SystemVoiceCatalog.mostNaturalInstalledVoice() != nil {
                return "The most natural voice installed for your language"
            }
            return "The voice set for your language in System Settings. Get better voices for a more natural one."
        }
        if let qualityBadgeLabel = selectedSystemVoiceOption.qualityTier.badgeLabel {
            return "\(selectedSystemVoiceOption.regionDisplayName) · \(qualityBadgeLabel)"
        }
        return selectedSystemVoiceOption.regionDisplayName
    }

    private var elevenLabsFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            AccountKeyPicker(
                kind: ServiceAccountKind(provider: .elevenLabs),
                chosenAccountIdentifier: serviceAccountStore.chosenAccountIdentifier(for: .elevenLabsVoice),
                onChooseAccount: { chosenAccountIdentifier in
                    serviceAccountStore.chooseAccount(chosenAccountIdentifier, for: .elevenLabsVoice)
                    companionManager.objectWillChange.send()
                    // Another key may see other voices.
                    ElevenLabsVoiceDirectory.shared.forgetAccountVoices()
                    ElevenLabsVoiceDirectory.shared.loadAccountVoicesIfNeeded()
                }
            )
            LayerFieldLabel(text: "Voice")
            ElevenLabsVoicePicker(
                voiceDirectory: ElevenLabsVoiceDirectory.shared,
                selectedVoiceIdentifier: companionManager.chosenElevenLabsVoiceIdentifier,
                automaticVoiceIdentifier: ElevenLabsVoicePresetCatalog.bundled.mainElfVoice,
                automaticExplanation: "a natural, helpful voice for \(companionManager.elfManager.mainElf.configuration.identity.name). Your other Elfs each get a different one",
                onSelect: { companionManager.setElevenLabsVoiceIdentifier($0) }
            )
        }
    }

    private var openAICompatibleSpeechFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            EndpointPresetButtons(
                presets: SpeechSynthesisEndpointPreset.allCases,
                title: { $0.displayName },
                onSelect: { speechSynthesisEndpointPreset in
                    speechBaseURLInput = speechSynthesisEndpointPreset.baseURL
                    speechModelInput = speechSynthesisEndpointPreset.modelName
                    speechVoiceInput = speechSynthesisEndpointPreset.voiceName
                }
            )

            LayerFieldLabel(text: "Endpoint, model and voice")
            TextField(SpeechSynthesisEndpointPreset.openAI.baseURL, text: $speechBaseURLInput)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 6) {
                TextField("model", text: $speechModelInput)
                    .textFieldStyle(.roundedBorder)
                TextField("voice", text: $speechVoiceInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
            }
            Text("Kokoro-FastAPI runs a natural voice on this Mac at http://localhost:8880/v1 with no key.")
                .font(DS.Typography.interface(size: 10))
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            // The key comes from the account of the address's service (an
            // OpenAI key saved for a model works here too).
            if let voiceAccountKind = ServiceAccountKind.forBaseURL(speechBaseURLInput) {
                AccountKeyPicker(
                    kind: voiceAccountKind,
                    chosenAccountIdentifier: serviceAccountStore.chosenAccountIdentifier(for: .openAICompatibleVoice),
                    isKeyOptional: LocalModelServerPreset.isLocalBaseURL(speechBaseURLInput),
                    onChooseAccount: { chosenAccountIdentifier in
                        serviceAccountStore.chooseAccount(chosenAccountIdentifier, for: .openAICompatibleVoice)
                        companionManager.objectWillChange.send()
                    }
                )
            }
        }
    }

    private func saveOpenAICompatibleSpeechSettings() {
        OpenAICompatibleSpeechSettings.baseURL = speechBaseURLInput.trimmingCharacters(in: .whitespaces)
        OpenAICompatibleSpeechSettings.modelName = speechModelInput.trimmingCharacters(in: .whitespaces)
        OpenAICompatibleSpeechSettings.voiceName = speechVoiceInput.trimmingCharacters(in: .whitespaces)
        companionManager.objectWillChange.send()
    }
}

// MARK: - Push-to-talk shortcut

/// Choose the push-to-talk shortcut; shows the keys as capsules.
struct PushToTalkShortcutPicker: View {
    @ObservedObject var companionManager: CompanionManager

    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    var body: some View {
        HStack {
            HStack(spacing: 8) {
                SettingsRowIcon(systemName: "keyboard")
                VStack(alignment: .leading, spacing: 4) {
                    Text("Push to talk")
                        .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: usesSettingsListStyle))
                        .foregroundColor(SettingsRowMetrics.titleColor(usesSettingsListStyle: usesSettingsListStyle))
                    HStack(spacing: 4) {
                        ForEach(companionManager.pushToTalkShortcutOption.keyCapsuleLabels, id: \.self) { keyLabel in
                            KeyCapsule(keyLabel: keyLabel)
                        }
                        Text("hold, talk, release")
                            .font(usesSettingsListStyle
                                  ? SettingsRowMetrics.detailFont(usesSettingsListStyle: true)
                                  : DS.Typography.interface(size: 10))
                            .foregroundColor(SettingsRowMetrics.detailColor(usesSettingsListStyle: usesSettingsListStyle))
                    }
                }
            }

            Spacer()

            Picker("", selection: Binding(
                get: { companionManager.pushToTalkShortcutOption },
                set: { companionManager.setPushToTalkShortcutOption($0) }
            )) {
                ForEach(BuddyPushToTalkShortcut.ShortcutOption.allCases) { shortcutOption in
                    // The Dictate key's keys (or keys that contain them, or
                    // that they contain) can't also be push-to-talk.
                    let isUsedByDictation = companionManager.focusedFieldDictationController.dictationShortcutOption
                        .map { shortcutOption.conflicts(with: $0) } ?? false
                    Text(isUsedByDictation
                         ? "\(shortcutOption.displayText) (dictate)"
                         : shortcutOption == BuddyPushToTalkShortcut.defaultShortcutOption
                         ? "\(shortcutOption.displayText) (default)"
                         : shortcutOption.displayText)
                        .tag(shortcutOption)
                        .disabled(isUsedByDictation)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .pointerCursor()
        }
        .padding(.vertical, SettingsRowMetrics.verticalPadding(usesSettingsListStyle: usesSettingsListStyle))
    }
}

/// The fixed "stop" shortcut, shown alongside push-to-talk for reference.
/// The key sits inline under the title, like push-to-talk's keys, and the
/// right edge says it can't be changed — a capsule alone at the right edge
/// looked like a button.
struct EscapeShortcutInfoRow: View {
    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    var body: some View {
        HStack(spacing: 8) {
            SettingsRowIcon(systemName: "escape")
            VStack(alignment: .leading, spacing: 4) {
                Text("Stop and clear")
                    .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: usesSettingsListStyle))
                    .foregroundColor(SettingsRowMetrics.titleColor(usesSettingsListStyle: usesSettingsListStyle))
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    KeyCapsule(keyLabel: "esc")
                    Text("stops elfhub — listening, thinking, talking or acting — and clears the pointer and marks.")
                        .font(usesSettingsListStyle
                              ? SettingsRowMetrics.detailFont(usesSettingsListStyle: true)
                              : DS.Typography.interface(size: 10))
                        .foregroundColor(SettingsRowMetrics.detailColor(usesSettingsListStyle: usesSettingsListStyle))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 16)
            Text("Always Esc")
                .font(DS.Typography.interface(size: usesSettingsListStyle ? 13 : 11))
                .foregroundColor(usesSettingsListStyle ? DS.Colors.textSecondary : DS.Colors.textTertiary)
        }
        .padding(.vertical, SettingsRowMetrics.verticalPadding(usesSettingsListStyle: usesSettingsListStyle))
    }
}

/// The one marker on the Models page for "this is the one in use": the
/// active language model, the ChatGPT plan when it's the active one, and the
/// on-device model a layer uses. Blue, because the selected thing is blue.
struct InUseBadge: View {
    var text: String = "In use"

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill")
                .font(DS.Typography.interface(size: 10, weight: .semibold))
            Text(text)
                .font(DS.Typography.interface(size: 11, weight: .medium))
        }
        .foregroundColor(DSStatusTone.info.textColor)
        .lineLimit(1)
        .padding(.horizontal, 8)
        .frame(height: 20)
        .background(Capsule().fill(DSStatusTone.info.backgroundColor))
        .fixedSize()
    }
}

struct KeyCapsule: View {
    let keyLabel: String

    var body: some View {
        // Keys are set in JetBrains Mono (the brand's face for keys and code).
        Text(keyLabel)
            .font(DS.Typography.mono(size: 10, weight: .semibold))
            .foregroundColor(DS.Colors.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(DS.Colors.contrastTint.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
            )
    }
}
