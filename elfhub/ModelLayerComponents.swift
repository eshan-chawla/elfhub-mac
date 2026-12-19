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
//  A speech or voice endpoint is added and edited in `AddSpeechEndpointSheet`
//  (address and key first, then the model); the other choices keep an inline
//  editor.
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
                    // Both wrap: a translation can be half as long again as the English.
                    Text(title)
                        .font(DS.Typography.headingSmall)
                        .foregroundColor(DS.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    SettingsInfoLine(info: info) {
                        Text(subtitle)
                            .font(DS.Typography.interface(size: 12))
                            .foregroundColor(DS.Colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer()

                DSStatusBadge(
                    text: isReady
                        ? String(localized: "Ready", comment: "Settings › Models: badge on a model layer that is set up.")
                        : String(localized: "Needs setup", comment: "Settings › Models: badge on a model layer that isn't set up."),
                    tone: isReady ? .success : .warning
                )
            }

            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 12)
    }
}

// MARK: - Shared field helpers

/// Section label above a field or a group of controls, matching the rest
/// of settings.
struct LayerFieldLabel: View {
    let text: String

    var body: some View {
        // The label style: 12 pt semibold in the interface font, sentence
        // case, no extra tracking.
        Text(text)
            .dsLabelStyle()
            .foregroundColor(DS.Colors.textTertiary)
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
            return String(
                localized: "Names and terms to get right.",
                comment: "Settings › Words to recognize: detail when no words are saved."
            )
        }
        let shownWords = userWords.prefix(4).joined(separator: ", ")
        guard userWords.count > 4 else { return shownWords }
        let moreWordCount = userWords.count - 4
        return String(
            localized: "\(shownWords) and \(moreWordCount) more",
            comment: "Settings › Words to recognize: the first saved words and how many more."
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Words to recognize")
                        .font(DS.Typography.interface(size: 13, weight: .medium))
                        .foregroundColor(DS.Colors.textPrimary)
                    SettingsInfoLine(info: transcriptionVocabularyStore.userWords.isEmpty
                        ? String(
                            localized: "Names and terms speech recognition should get right, like your colleagues' names or product words.",
                            comment: "Settings › Words to recognize: info when no words are saved."
                        )
                        : nil) {
                        SettingsRowDetail(text: summaryText)
                    }
                }

                Spacer(minLength: 8)

                if !isEditing {
                    Button(
                        transcriptionVocabularyStore.userWords.isEmpty
                            ? String(localized: "Add words", comment: "Settings › Words to recognize: button when no words are saved.")
                            : String(localized: "Edit", comment: "Settings › Words to recognize: button to edit saved words.")
                    ) {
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
            DSFieldLabel(String(localized: "Model", comment: "ElevenLabs Scribe editor: label of the model picker."))
            Picker("", selection: Binding(
                get: { chosenModel },
                set: { newModel in
                    chosenModel = newModel
                    ElevenLabsScribeProtocol.chosenModel = newModel
                }
            )) {
                ForEach(ElevenLabsScribeProtocol.Model.allCases) { scribeModel in
                    let scribeModelName = scribeModel.displayText
                    Text(scribeModel == ElevenLabsScribeProtocol.defaultModel
                         ? String(
                             localized: "\(scribeModelName) (default)",
                             comment: "ElevenLabs Scribe editor: the default model in the picker."
                         )
                         : scribeModelName)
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

/// The speech-to-text layer: its rows (one in use), "Add speech recognition"
/// and "Custom URL…". A Whisper / OpenAI-compatible endpoint — the add grid's
/// OpenAI, Groq and Whisper server tiles, Custom URL… and its row's pencil —
/// opens `AddSpeechEndpointSheet`; AssemblyAI, Scribe, OpenAI live, Apple's
/// recognition and a downloaded model keep their inline editor.
struct SpeechToTextLayerSection: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var onDeviceModelAssistant: OnDeviceModelAssistant
    @ObservedObject private var onDeviceVoiceModelStore = OnDeviceVoiceModelLayers.shared.store
    /// Keys are saved once per service (Settings › Providers and keys).
    @ObservedObject private var serviceAccountStore: ServiceAccountStore = .shared

    /// The provider whose inline editor is open, or nil when just listing.
    @State private var editingChoice: TranscriptionProviderChoice?
    /// The endpoint sheet, when open: adding an endpoint, or editing the saved one.
    @State private var speechEndpointSheetRequest: AddSpeechEndpointSheetRequest?
    /// True when the editor came from "Add": its button then makes it the
    /// one push-to-talk uses.
    @State private var isAddingNewChoice = false
    @State private var isShowingAddPicker = false
    /// The provider waiting for "Remove" to be confirmed (its key stays in Providers and keys).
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
                    // "Custom URL…" sits beside the add button so a custom address and its key are one click away.
                    HStack(spacing: 16) {
                        ModelProviderAddButton(
                            title: String(
                                localized: "Add speech recognition",
                                comment: "Settings › Models: button to add a speech-to-text service."
                            )
                        ) { isShowingAddPicker = true }
                        ModelProviderAddButton(
                            title: String(localized: "Custom URL…", comment: "Settings › Models: button to add a custom endpoint address.")
                        ) {
                            openSpeechEndpointSheet(with: AddSpeechEndpointDraft.addingCustomAddress(for: .speechToText))
                        }
                    }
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
            "Remove \(choicePendingRemoval.map(title(for:)) ?? String(localized: "this", comment: "Remove dialog: an unnamed service."))?",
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
                 ? String(
                    localized: "Push-to-talk switches to Apple's speech recognition. Its key stays in Settings › Providers and keys.",
                    comment: "Remove speech service dialog: message when removing the one in use."
                 )
                 : String(
                    localized: "Its key stays in Settings › Providers and keys.",
                    comment: "Remove dialog: message when removing a service not in use."
                 ))
        }
        .sheet(item: $speechEndpointSheetRequest) { openedSheetRequest in
            AddSpeechEndpointSheet(
                companionManager: companionManager,
                initialDraft: openedSheetRequest.initialDraft,
                onClose: { speechEndpointSheetRequest = nil }
            )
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
            selectAccessibilityName: String(
                localized: "Use for speech recognition",
                comment: "Settings › Models: accessibility name of the button that picks a speech service."
            )
        )
    }

    private func detail(for transcriptionProviderChoice: TranscriptionProviderChoice) -> String {
        switch transcriptionProviderChoice {
        case .appleOnDevice:
            return String(
                localized: "On this Mac · private and free",
                comment: "Settings › Models: detail of Apple's speech recognition row."
            )
        case .assemblyAI:
            return String(localized: "Cloud · fast streaming recognition", comment: "Settings › Models: detail of the AssemblyAI row.")
        case .elevenLabsScribe:
            return String(
                localized: "Cloud · streaming, with your ElevenLabs key",
                comment: "Settings › Models: detail of the ElevenLabs Scribe row."
            )
        case .openAILive:
            return String(localized: "Cloud · live, with your OpenAI key", comment: "Settings › Models: detail of the OpenAI live row.")
        case .openAICompatibleWhisper:
            let whereItRuns = ModelEndpointAddress.whereAnEndpointRuns(WhisperTranscriptionSettings.baseURL)
            return "\(WhisperTranscriptionSettings.modelName) · \(whereItRuns)"
        case .onDeviceModel:
            guard let activeModelIdentifier = onDeviceVoiceModelStore.activeSpeechToTextModelIdentifier else {
                return String(
                    localized: "No model chosen yet",
                    comment: "Settings › Models: detail of the on-device speech model row with none chosen."
                )
            }
            let modelName = onDeviceVoiceModelStore.installedModels(ofKind: .speechToText)
                .first { $0.id == activeModelIdentifier }?.displayName ?? activeModelIdentifier
            return String(
                localized: "\(modelName) · on this Mac",
                comment: "Settings › Models: detail of an on-device model row, with its name."
            )
        }
    }

    private func notReadyBadgeText(for transcriptionProviderChoice: TranscriptionProviderChoice) -> String? {
        switch transcriptionProviderChoice {
        case .appleOnDevice:
            return nil
        case .assemblyAI:
            return serviceAccountStore.key(for: .assemblyAITranscription) != nil ? nil : String(
                localized: "needs key",
                comment: "Settings › Models: badge on a row whose service needs a key."
            )
        case .elevenLabsScribe:
            return serviceAccountStore.key(for: .elevenLabsTranscription) != nil ? nil : String(
                localized: "needs key",
                comment: "Settings › Models: badge on a row whose service needs a key."
            )
        case .openAILive:
            return serviceAccountStore.key(for: .openAILiveTranscription) != nil ? nil : String(
                localized: "needs key",
                comment: "Settings › Models: badge on a row whose service needs a key."
            )
        case .openAICompatibleWhisper:
            return ModelEndpointAddress.isKeyOptionalForSpeech(WhisperTranscriptionSettings.baseURL) || setupState.hasWhisperKey
                ? nil
                : String(localized: "needs key", comment: "Settings › Models: badge on a row whose service needs a key.")
        case .onDeviceModel:
            return OnDeviceVoiceModelLayers.shared.isReady(kind: .speechToText) ? nil : String(
                localized: "pick a model",
                comment: "Settings › Models: badge on an on-device row with no model chosen."
            )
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
        isShowingAddPicker = false
        if let endpointPreset = addChoice.endpointPreset {
            openSpeechEndpointSheet(with: AddSpeechEndpointDraft.adding(endpointPreset))
            return
        }
        isAddingNewChoice = true
        editingChoice = addChoice.transcriptionChoice
    }

    private func startEditing(_ transcriptionProviderChoice: TranscriptionProviderChoice) {
        if transcriptionProviderChoice == .openAICompatibleWhisper {
            // Opens on Pick a model with what is saved and the key the slot uses now.
            openSpeechEndpointSheet(with: AddSpeechEndpointDraft.editing(
                layer: .speechToText,
                savedBaseURL: WhisperTranscriptionSettings.baseURL,
                savedModelName: WhisperTranscriptionSettings.modelName,
                savedVoiceName: "",
                chosenAccountIdentifier: serviceAccountStore.account(for: .whisperTranscription)?.id
            ))
            return
        }
        isAddingNewChoice = false
        editingChoice = transcriptionProviderChoice
    }

    private func openSpeechEndpointSheet(with initialDraft: AddSpeechEndpointDraft) {
        speechEndpointSheetRequest = AddSpeechEndpointSheetRequest(initialDraft: initialDraft)
    }

    // MARK: Editor

    private func editorPanel(for transcriptionProviderChoice: TranscriptionProviderChoice) -> some View {
        // Fields that save as they change (a key, a download) have nothing
        // to cancel once set up; a new provider does.
        let cancelAction: (() -> Void)? = isAddingNewChoice ? { cancelEditing() } : nil
        let primaryTitle: String = isAddingNewChoice
            ? String(localized: "Use for speech recognition", comment: "Speech service editor: button that adds and uses it.")
            : String(localized: "Done", comment: "Model layer editor: button that closes it.")
        return ModelProviderEditorPanel(
            title: title(for: transcriptionProviderChoice),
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
                // Never opened inline: the endpoint is added and edited in `AddSpeechEndpointSheet`.
                EmptyView()
            case .onDeviceModel:
                OnDeviceVoiceModelSection(kind: .speechToText, onActiveModelChanged: {
                    companionManager.applyTranscriptionProviderChoice()
                })
            }
        }
    }

    private func finishEditing() {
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
        editingChoice = nil
        isAddingNewChoice = false
    }

    /// Takes the row out of this layer; its key stays in Settings › Providers and keys.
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
        case .checking:
            return String(localized: "Checking Apple's speech model…", comment: "Apple speech model status: checking.")
        case .builtIn:
            return String(localized: "Uses macOS's built-in speech recognition.", comment: "Apple speech model status: built in.")
        case .unsupportedLanguage:
            return String(
                localized: "Your language isn't supported on-device; elfhub will use English.",
                comment: "Apple speech model status: the language isn't supported."
            )
        case .notDownloaded:
            return String(
                localized: "Apple's speech model for your language isn't downloaded yet (it also downloads on first use).",
                comment: "Apple speech model status: not downloaded."
            )
        case .downloading:
            return String(localized: "Downloading Apple's speech model…", comment: "Apple speech model status: downloading.")
        case .installed:
            return String(localized: "Apple's speech model is installed on this Mac.", comment: "Apple speech model status: installed.")
        }
    }
}

// MARK: - 2. Language model

struct LanguageModelLayerSection: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var providerConfigurationStore: ProviderConfigurationStore
    /// Onboarding leaves the fallback list out: its model step asks one thing, which model thinks.
    var showsFallbackList: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ProviderSettingsView(
                store: providerConfigurationStore,
                onDeviceModelAssistant: companionManager.onDeviceModelAssistant,
                companionManager: companionManager
            )

            if providerConfigurationStore.isActiveConfigurationReady && !companionManager.activeLanguageModelSeesScreen {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "eye.slash")
                        .foregroundColor(DS.Colors.textTertiary)
                    SettingsInfoLine(info: String(
                        localized: "This model is text-only: elfhub will talk and chat, but won't see your screen, point, or act. Pick a multimodal model for that.",
                        comment: "Settings › Models: info when the language model can't see images."
                    )) {
                        SettingsRowDetail(text: String(
                            localized: "Text-only model: it can't see your screen or act.",
                            comment: "Settings › Models: detail when the language model can't see images."
                        ))
                    }
                }
            }

            if showsFallbackList {
                LanguageModelFallbackListSection(providerConfigurationStore: providerConfigurationStore)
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
            "Delete \(modelNamePendingDeletion ?? String(localized: "this model", comment: "Delete dialog: a model.")) from this Mac?",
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
                .accessibilityLabel("Refresh")
                .pointerCursor()
            }
        }
    }

    private var ollamaStatusTitle: String {
        switch onDeviceModelAssistant.ollamaServerStatus {
        case .checking: return String(localized: "Looking for Ollama…", comment: "Ollama status title: checking.")
        case .notInstalled: return String(localized: "Ollama isn't installed", comment: "Ollama status title: not installed.")
        case .installedButNotRunning:
            return String(
                localized: "Ollama is installed but not running",
                comment: "Ollama status title: not running."
            )
        case let .running(version):
            return String(
                localized: "Ollama \(version) is running",
                comment: "Ollama status title: running, with its version."
            )
        }
    }

    private var ollamaStatusDetail: String {
        switch onDeviceModelAssistant.ollamaServerStatus {
        case .checking:
            return String(localized: "Ollama is a free app that runs open models on your Mac.", comment: "Ollama status detail: checking.")
        case .notInstalled:
            return String(
                localized: "Ollama is a free app that downloads and runs open models on your Mac. Install it, open it, then check again.",
                comment: "Ollama status detail: not installed."
            )
        case .installedButNotRunning:
            return String(localized: "Start it to download and run models.", comment: "Ollama status detail: not running.")
        case .running:
            return String(
                localized: "This Mac has \(OnDeviceModelCatalog.installedMemoryInGigabytes) GB of memory. Models run fully offline once downloaded.",
                comment: "Ollama status detail: running, with this Mac's memory."
            )
        }
    }

    // MARK: Recommended models

    private var recommendedModelList: some View {
        VStack(alignment: .leading, spacing: 6) {
            LayerFieldLabel(text: String(localized: "Recommended", comment: "Ollama assistant: heading of the recommended models."))
            ForEach(OnDeviceModelCatalog.recommendedLanguageModels) { recommendedModel in
                let downloadSizeText = String(format: "%.1f", recommendedModel.approximateDownloadSizeInGigabytes)
                onDeviceModelRow(
                    modelName: recommendedModel.id,
                    title: recommendedModel.displayName,
                    detail: String(
                        localized: "\(recommendedModel.summary) ≈\(downloadSizeText) GB",
                        comment: "Ollama assistant: a recommended model's summary and download size."
                    ),
                    seesScreen: recommendedModel.seesScreen,
                    memoryWarning: recommendedModel.recommendedMemoryInGigabytes > OnDeviceModelCatalog.installedMemoryInGigabytes
                        ? String(
                            localized: "Works best with \(recommendedModel.recommendedMemoryInGigabytes) GB of memory",
                            comment: "Ollama assistant: warning on a model that needs more memory."
                        )
                        : nil
                )
            }
        }
    }

    private var customModelRow: some View {
        DSLabelledField(label: String(localized: "Any other Ollama model", comment: "Ollama assistant: label of the custom model field.")) {
            HStack(spacing: 6) {
                TextField("Any other Ollama model", text: $customModelNameInput, prompt: DS.noFieldPrompt)
                    .dsFieldExample("llava:7b", isShown: customModelNameInput.isEmpty)
                    .dsFieldChrome()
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
                LayerFieldLabel(text: String(
                    localized: "Also on this Mac",
                    comment: "Ollama assistant: heading of other installed models."
                ))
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
                            Text(seesScreen
                                 ? String(localized: "sees screen", comment: "Ollama assistant: tag on a model that accepts images.")
                                 : String(localized: "text only", comment: "Ollama assistant: tag on a text-only model."))
                                .font(DS.Typography.interface(size: 10, weight: .medium))
                                .foregroundColor(seesScreen ? DS.Colors.success : DS.Colors.textTertiary)
                        }
                    }
                    if !detail.isEmpty {
                        Text(detail)
                            .font(DS.Typography.interface(size: 10))
                            .foregroundColor(DS.Colors.textTertiary)
                            .lineLimit(1)
                            .help(Text(detail))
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
                    .accessibilityLabel("Delete from this Mac")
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
            RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                .fill(DS.Colors.contrastTint.opacity(isActiveModel ? 0.08 : 0.03))
        )
    }

    private func downloadProgressText(_ downloadProgress: OllamaDownloadProgress) -> String {
        guard downloadProgress.totalBytes > 0 else { return downloadProgress.statusText }
        let completedText = ByteCountFormatter.string(fromByteCount: downloadProgress.completedBytes, countStyle: .file)
        let totalText = ByteCountFormatter.string(fromByteCount: downloadProgress.totalBytes, countStyle: .file)
        let downloadStatusText = downloadProgress.statusText
        return String(
            localized: "\(downloadStatusText) \(completedText) of \(totalText)",
            comment: "Ollama assistant: download status, with bytes done and total."
        )
    }
}

// MARK: - 3. Text-to-speech

/// The voice layer: its rows (one in use), "Add a voice" and "Custom URL…".
/// An OpenAI-compatible voice endpoint — the add grid's OpenAI and Kokoro
/// server tiles, Custom URL… and its row's pencil — opens
/// `AddSpeechEndpointSheet`; Apple voices, ElevenLabs and a downloaded voice
/// keep their inline editor.
struct TextToSpeechLayerSection: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject private var onDeviceVoiceModelStore = OnDeviceVoiceModelLayers.shared.store
    /// Keys are saved once per service (Settings › Providers and keys).
    @ObservedObject private var serviceAccountStore: ServiceAccountStore = .shared

    @State private var selectedSystemVoiceIdentifier = SystemVoiceSettings.selectedVoiceIdentifier ?? ""
    @State private var isShowingSystemVoiceChooser = false
    /// The voice whose inline editor is open, or nil when just listing.
    @State private var editingMode: SpeechOutputMode?
    /// The endpoint sheet, when open: adding a voice endpoint, or editing the saved one.
    @State private var speechEndpointSheetRequest: AddSpeechEndpointSheetRequest?
    /// True when the editor came from "Add": its button then makes it the
    /// voice in use.
    @State private var isAddingNewMode = false
    @State private var isShowingAddPicker = false
    /// The voice waiting for "Remove" to be confirmed (its key stays in Providers and keys).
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
                    // "Custom URL…" sits beside the add button so a custom address and its key are one click away.
                    HStack(spacing: 16) {
                        ModelProviderAddButton(
                            title: String(localized: "Add a voice", comment: "Settings › Models: button to add a voice service.")
                        ) { isShowingAddPicker = true }
                        ModelProviderAddButton(
                            title: String(localized: "Custom URL…", comment: "Settings › Models: button to add a custom endpoint address.")
                        ) {
                            openSpeechEndpointSheet(with: AddSpeechEndpointDraft.addingCustomAddress(for: .voice))
                        }
                    }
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
            "Remove \(modePendingRemoval.map(title(for:)) ?? String(localized: "this voice", comment: "Remove dialog: a voice."))?",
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
                 ? String(
                    localized: "Your Elf switches to Apple's voices. Its key stays in Settings › Providers and keys.",
                    comment: "Remove voice dialog: message when removing the one in use."
                 )
                 : String(
                    localized: "Its key stays in Settings › Providers and keys.",
                    comment: "Remove dialog: message when removing a service not in use."
                 ))
        }
        .sheet(item: $speechEndpointSheetRequest) { openedSheetRequest in
            AddSpeechEndpointSheet(
                companionManager: companionManager,
                initialDraft: openedSheetRequest.initialDraft,
                onClose: { speechEndpointSheetRequest = nil }
            )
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
            selectAccessibilityName: String(
                localized: "Use this voice",
                comment: "Settings › Models: accessibility name of the button that picks a voice."
            )
        )
    }

    private func detail(for speechOutputMode: SpeechOutputMode) -> String {
        switch speechOutputMode {
        case .system:
            let systemVoiceTitle = selectedSystemVoiceTitle
            return String(
                localized: "\(systemVoiceTitle) · on this Mac",
                comment: "Settings › Models: detail of an on-device model row, with its name."
            )
        case .elevenLabs:
            let voiceName = ElevenLabsVoiceDirectory.shared.displayName(forVoiceIdentifier: companionManager.elevenLabsVoiceIdentifier)
                ?? String(localized: "Chosen voice", comment: "Settings › Models: stands in for an ElevenLabs voice's unknown name.")
            if companionManager.chosenElevenLabsVoiceIdentifier == nil {
                return String(
                    localized: "Automatic (\(voiceName)) · cloud",
                    comment: "Settings › Models: ElevenLabs row detail on Automatic."
                )
            }
            return String(localized: "\(voiceName) · cloud", comment: "Settings › Models: ElevenLabs row detail with the chosen voice.")
        case .openAICompatibleSpeech:
            let whereItRuns = ModelEndpointAddress.whereAnEndpointRuns(OpenAICompatibleSpeechSettings.baseURL)
            return "\(OpenAICompatibleSpeechSettings.modelName) · \(OpenAICompatibleSpeechSettings.voiceName) · \(whereItRuns)"
        case .onDeviceModel:
            guard let activeModelIdentifier = onDeviceVoiceModelStore.activeTextToSpeechModelIdentifier else {
                return String(
                    localized: "No voice model chosen yet",
                    comment: "Settings › Models: detail of the on-device voice row with none chosen."
                )
            }
            let modelName = onDeviceVoiceModelStore.installedModels(ofKind: .textToSpeech)
                .first { $0.id == activeModelIdentifier }?.displayName ?? activeModelIdentifier
            if let voiceIdentifier = onDeviceVoiceModelStore.voiceIdentifier(forModelIdentifier: activeModelIdentifier) {
                let onDeviceVoiceName = OnDeviceVoiceModelCatalog.displayName(forVoiceIdentifier: voiceIdentifier)
                return String(
                    localized: "\(modelName) · \(onDeviceVoiceName) · on this Mac",
                    comment: "Settings › Models: detail of the on-device voice row, with model and voice."
                )
            }
            return String(
                localized: "\(modelName) · on this Mac",
                comment: "Settings › Models: detail of an on-device model row, with its name."
            )
        case .off:
            return String(localized: "Replies show as captions only", comment: "Settings › Models: detail of the voice-off row.")
        }
    }

    private func notReadyBadgeText(for speechOutputMode: SpeechOutputMode) -> String? {
        switch speechOutputMode {
        case .system, .off:
            return nil
        case .elevenLabs:
            return serviceAccountStore.key(for: .elevenLabsVoice) != nil ? nil : String(
                localized: "needs key",
                comment: "Settings › Models: badge on a row whose service needs a key."
            )
        case .openAICompatibleSpeech:
            return OpenAICompatibleSpeechSettings.isReady ? nil : String(
                localized: "needs key",
                comment: "Settings › Models: badge on a row whose service needs a key."
            )
        case .onDeviceModel:
            return OnDeviceVoiceModelLayers.shared.isReady(kind: .textToSpeech) ? nil : String(
                localized: "pick a model",
                comment: "Settings › Models: badge on an on-device row with no model chosen."
            )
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
        isShowingAddPicker = false
        if let endpointPreset = addChoice.endpointPreset {
            openSpeechEndpointSheet(with: AddSpeechEndpointDraft.adding(endpointPreset))
            return
        }
        isAddingNewMode = true
        editingMode = addChoice.outputMode
    }

    private func startEditing(_ speechOutputMode: SpeechOutputMode) {
        if speechOutputMode == .openAICompatibleSpeech {
            // Opens on Pick a model with what is saved and the key the slot uses now.
            openSpeechEndpointSheet(with: AddSpeechEndpointDraft.editing(
                layer: .voice,
                savedBaseURL: OpenAICompatibleSpeechSettings.baseURL,
                savedModelName: OpenAICompatibleSpeechSettings.modelName,
                savedVoiceName: OpenAICompatibleSpeechSettings.voiceName,
                chosenAccountIdentifier: serviceAccountStore.account(for: .openAICompatibleVoice)?.id
            ))
            return
        }
        isAddingNewMode = false
        editingMode = speechOutputMode
    }

    private func openSpeechEndpointSheet(with initialDraft: AddSpeechEndpointDraft) {
        speechEndpointSheetRequest = AddSpeechEndpointSheetRequest(initialDraft: initialDraft)
    }

    // MARK: Editor

    private func editorPanel(for speechOutputMode: SpeechOutputMode) -> some View {
        // Fields that save as they change (a key, a voice, a download) have
        // nothing to cancel once set up; a new voice does.
        let cancelAction: (() -> Void)? = isAddingNewMode ? { cancelEditing() } : nil
        let primaryTitle: String = isAddingNewMode
            ? String(localized: "Use this voice", comment: "Voice editor: button that adds and uses it.")
            : String(localized: "Done", comment: "Model layer editor: button that closes it.")
        return ModelProviderEditorPanel(
            title: title(for: speechOutputMode),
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
                // Never opened inline: the endpoint is added and edited in `AddSpeechEndpointSheet`.
                EmptyView()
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

    /// Takes the voice out of this layer; its key stays in Settings › Providers and keys.
    private func remove(_ speechOutputMode: SpeechOutputMode) {
        switch speechOutputMode {
        case .elevenLabs:
            serviceAccountStore.clearSetUp(.elevenLabsVoice)
        case .openAICompatibleSpeech:
            serviceAccountStore.clearSetUp(.openAICompatibleVoice)
            OpenAICompatibleSpeechSettings.resetEndpoint()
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

    /// The chosen voice (or the system default) with a button that opens the
    /// voice chooser — a flat menu can't hold the dozens of installed voices.
    private var systemVoiceFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            DSFieldLabel(String(localized: "Voice", comment: "Voice editor: label of the voice field."))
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
            let naturalVoiceName = mostNaturalInstalledVoice.displayName
            return String(localized: "Automatic (\(naturalVoiceName))", comment: "Apple voice editor: the automatic voice, with its name.")
        }
        if let systemDefaultVoiceName = SystemVoiceCatalog.systemDefaultVoiceName() {
            return String(
                localized: "System default (\(systemDefaultVoiceName))",
                comment: "Apple voice editor: the system default voice, with its name."
            )
        }
        return String(localized: "System default", comment: "Apple voice editor: the system default voice.")
    }

    private var selectedSystemVoiceDetail: String {
        guard let selectedSystemVoiceOption else {
            if SystemVoiceCatalog.mostNaturalInstalledVoice() != nil {
                return String(
                    localized: "The most natural voice installed for your language",
                    comment: "Apple voice editor: detail of the automatic voice."
                )
            }
            return String(
                localized: "The voice set for your language in System Settings. Get better voices for a more natural one.",
                comment: "Apple voice editor: detail of the system default voice."
            )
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
            DSLabelledField(label: String(localized: "Voice", comment: "Voice editor: label of the voice field.")) {
                let mainElfName = companionManager.elfManager.mainElf.configuration.identity.name
                ElevenLabsVoicePicker(
                    voiceDirectory: ElevenLabsVoiceDirectory.shared,
                    selectedVoiceIdentifier: companionManager.chosenElevenLabsVoiceIdentifier,
                    automaticVoiceIdentifier: ElevenLabsVoicePresetCatalog.bundled.mainElfVoice,
                    automaticExplanation: String(
                        localized: "a natural, helpful voice for \(mainElfName). Your other Elfs each get a different one",
                        comment: "Voice picker: why the ElevenLabs voice is automatic."
                    ),
                    onSelect: { companionManager.setElevenLabsVoiceIdentifier($0) }
                )
            }
        }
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
                            DSKeycap(keyLabel)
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
                    let shortcutText = shortcutOption.displayText
                    Text(isUsedByDictation
                         ? String(localized: "\(shortcutText) (dictate)", comment: "Push-to-talk picker: a shortcut the Dictate key uses.")
                         : shortcutOption == BuddyPushToTalkShortcut.defaultShortcutOption
                         ? String(localized: "\(shortcutText) (default)", comment: "Push-to-talk picker: the default shortcut.")
                         : shortcutText)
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
                    DSKeycap("Esc")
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
    var text: String = String(localized: "In use", comment: "Settings › Models: badge on the model or voice in use.")

    var body: some View {
        DSStatusBadge(text: text, tone: .info)
            .fixedSize()
    }
}
