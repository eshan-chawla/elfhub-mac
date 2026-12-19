//
//  DictationSettingsViews.swift
//  elfhub
//
//  The Dictate key's controls, shared by Settings › Controls ("Dictate into
//  any app") and onboarding's Dictate step: which key, hold or tap, the
//  warning about macOS's own fn (Globe) key setting, cleanup and the paste
//  fallback. Also the menu bar panel's "Last dictation" row with Copy.
//

import AppKit
import SwiftUI

/// Every Dictate setting, as rows for a SettingsSection.
struct DictationSettingsRows: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var focusedFieldDictationController: FocusedFieldDictationController

    var body: some View {
        DictationShortcutPicker(
            companionManager: companionManager,
            focusedFieldDictationController: focusedFieldDictationController
        )
        if focusedFieldDictationController.dictationShortcutOption != nil {
            GlobeKeyWarningRow(focusedFieldDictationController: focusedFieldDictationController)
            SettingsRowDivider()
            DictationKeyBehaviorPicker(focusedFieldDictationController: focusedFieldDictationController)
            SettingsRowDivider()
            DictationTypingTimingPicker(focusedFieldDictationController: focusedFieldDictationController)
            SettingsRowDivider()
            SettingsToggleRow(
                iconName: "wand.and.stars",
                title: String(localized: "Clean up before typing", comment: "Settings › Dictation: Clean up toggle title."),
                detail: focusedFieldDictationController.cleanupModelChoice == .modelOnThisMac
                    ? String(
                        localized: "Removes ums and fixes punctuation. Your words stay on this Mac.",
                        comment: "Settings › Dictation: Clean up detail with a model on this Mac."
                    )
                    : String(
                        localized: "Removes ums and fixes punctuation. Sends your words to your language model.",
                        comment: "Settings › Dictation: Clean up detail with the language model."
                    ),
                info: String(
                    localized: """
                        With a model on this Mac: Takes out ums and repeats and fixes punctuation before typing. Your words stay on this Mac.

                        With your language model: Takes out ums and repeats and fixes punctuation before typing. Sends your words to your language model.
                        """,
                    comment: "Settings › Dictation: ⓘ of the Clean up toggle."
                ),
                isOn: Binding(
                    get: { focusedFieldDictationController.isCleanupEnabled },
                    set: { focusedFieldDictationController.setCleanupEnabled($0) }
                )
            )
            if focusedFieldDictationController.isCleanupEnabled {
                SettingsRowDivider()
                DictationCleanupModelPicker(
                    companionManager: companionManager,
                    focusedFieldDictationController: focusedFieldDictationController,
                    onDeviceModelAssistant: companionManager.onDeviceModelAssistant
                )
            }
            SettingsRowDivider()
            SettingsToggleRow(
                iconName: "doc.on.clipboard",
                title: String(localized: "Paste when it can't type directly", comment: "Settings › Dictation: Paste toggle title."),
                detail: String(
                    localized: "For apps that don't take typed text. Uses the clipboard, then puts it back.",
                    comment: "Settings › Dictation: detail of the Paste toggle."
                ),
                info: String(
                    localized: "For apps that don't take typed text. Briefly uses the clipboard, then puts back what was there.",
                    comment: "Settings › Dictation: ⓘ of the Paste toggle."
                ),
                isOn: Binding(
                    get: { focusedFieldDictationController.isPasteFallbackEnabled },
                    set: { focusedFieldDictationController.setPasteFallbackEnabled($0) }
                )
            )
            SettingsRowDivider()
            SettingsToggleRow(
                iconName: "character.book.closed",
                title: String(
                    localized: "Learn from my corrections",
                    comment: "Settings › Dictation: Learn from corrections toggle title."
                ),
                detail: String(
                    localized: "Reads the field after typing, never passwords; its text stays on this Mac.",
                    comment: "Settings › Dictation: detail of the Learn from corrections toggle."
                ),
                info: String(
                    localized: "For 30 seconds after typing, elfhub reads that field. Names you fix go into Words to recognize. The field's text stays on this Mac and is never kept; password fields, private websites and blocked apps are never read.",
                    comment: "Settings › Dictation: ⓘ of the Learn from corrections toggle."
                ),
                isOn: Binding(
                    get: { focusedFieldDictationController.learnsFromCorrections },
                    set: { focusedFieldDictationController.setLearnsFromCorrections($0) }
                )
            )
            SettingsRowDivider()
            DictationSnippetsRow()
        }
    }
}

/// Spoken snippets: a phrase said while dictating, typed as the text saved
/// for it (DictationSnippets.swift). Edited here as a list; saved on this
/// Mac only.
struct DictationSnippetsRow: View {
    @ObservedObject private var dictationSnippetStore = DictationSnippetStore.shared
    @State private var isEditing = false
    @State private var editedSnippets: [DictationSnippet] = []

    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    /// The line shown while no snippet is saved yet; its full wording sits behind the ⓘ.
    static let emptySummaryShortText = String(
        localized: "Say a phrase while dictating to type the text you saved for it.",
        comment: "Settings › Dictation: Spoken snippets row while none is saved."
    )
    static let emptySummaryFullText = String(
        localized: "Say a phrase like “my address” while dictating, and the text you saved for it is typed instead. Saved on this Mac only.",
        comment: "Settings › Dictation: ⓘ of the Spoken snippets row."
    )

    private var summaryText: String {
        let triggers = dictationSnippetStore.triggers
        guard !triggers.isEmpty else { return Self.emptySummaryShortText }
        let shownTriggers = triggers.prefix(4).map { trigger in
            String(localized: "“\(trigger)”", comment: "Settings › Dictation: one saved snippet phrase, quoted.")
        }.joined(separator: ", ")
        let moreTriggerCount = triggers.count - 4
        return triggers.count > 4
            ? String(
                localized: "\(shownTriggers) and \(moreTriggerCount) more",
                comment: "Settings › Dictation: the first snippet phrases, then how many more."
            )
            : shownTriggers
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                HStack(alignment: .top, spacing: 8) {
                    SettingsRowIcon(systemName: "text.bubble")
                    VStack(alignment: .leading, spacing: usesSettingsListStyle ? 3 : 2) {
                        Text("Spoken snippets")
                            .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: usesSettingsListStyle))
                            .foregroundColor(SettingsRowMetrics.titleColor(usesSettingsListStyle: usesSettingsListStyle))
                        // The ⓘ always carries the full wording, which says the snippets are saved on this Mac only.
                        SettingsInfoLine(info: Self.emptySummaryFullText) {
                            SettingsRowDetail(text: summaryText)
                        }
                    }
                }

                Spacer(minLength: 16)

                if !isEditing {
                    Button(dictationSnippetStore.snippets.isEmpty
                           ? String(localized: "Add", comment: "Settings › Dictation: button to add the first spoken snippet.")
                           : String(localized: "Edit", comment: "Settings › Dictation: button to edit spoken snippets.")) {
                        editedSnippets = dictationSnippetStore.snippets.isEmpty
                            ? [DictationSnippet(trigger: "", expansion: "")]
                            : dictationSnippetStore.snippets
                        isEditing = true
                    }
                    .dsSecondaryButtonStyle(size: .small)
                    .pointerCursor()
                }
            }

            if isEditing {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach($editedSnippets) { $editedSnippet in
                        HStack(alignment: .top, spacing: 8) {
                            DSTextField(
                                unlabelled: String(
                                    localized: "When I say",
                                    comment: "Settings › Dictation: snippet phrase field's VoiceOver name."
                                ),
                                example: String(localized: "my email", comment: "Settings › Dictation: example snippet phrase."),
                                text: $editedSnippet.trigger
                            )
                                .frame(width: 160)
                            DSTextField(
                                unlabelled: String(
                                    localized: "Type this",
                                    comment: "Settings › Dictation: snippet text field's VoiceOver name."
                                ),
                                example: "name@example.com",
                                text: $editedSnippet.expansion
                            )
                            Button {
                                editedSnippets.removeAll { $0.id == editedSnippet.id }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .dsGhostButtonStyle(size: .small)
                            .help("Remove this snippet")
                            .accessibilityLabel("Remove this snippet")
                            .pointerCursor()
                        }
                    }

                    HStack(spacing: 8) {
                        Button("Add snippet") {
                            editedSnippets.append(DictationSnippet(trigger: "", expansion: ""))
                        }
                        .dsGhostButtonStyle(size: .small)
                        .disabled(editedSnippets.count >= DictationSnippetStore.maximumSnippetCount)
                        .pointerCursor()
                        Spacer(minLength: 8)
                        Button("Cancel") {
                            isEditing = false
                        }
                        .dsGhostButtonStyle(size: .small)
                        .pointerCursor()
                        Button("Save") {
                            dictationSnippetStore.setSnippets(editedSnippets)
                            isEditing = false
                        }
                        .dsPrimaryButtonStyle(size: .small)
                        .pointerCursor()
                    }
                    Text("Phrases under 50 characters. Only typed when you dictate, never when you talk to an Elf.")
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 28)
            }
        }
        .padding(.vertical, SettingsRowMetrics.verticalPadding(usesSettingsListStyle: usesSettingsListStyle))
    }
}

/// Onboarding's Dictate step: the key, hold or tap, and the fn warning (no
/// cleanup or paste: those wait in Settings). Observes the controller so the
/// step follows the key as it's changed.
struct OnboardingDictationControls: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var focusedFieldDictationController: FocusedFieldDictationController

    var body: some View {
        DictationShortcutPicker(
            companionManager: companionManager,
            focusedFieldDictationController: focusedFieldDictationController
        )
        if focusedFieldDictationController.dictationShortcutOption != nil {
            GlobeKeyWarningRow(focusedFieldDictationController: focusedFieldDictationController)
            DictationKeyBehaviorPicker(focusedFieldDictationController: focusedFieldDictationController)
        }
    }
}

/// Which key dictates, or Off. Keys push-to-talk uses (or that contain its
/// keys, or are contained in them) can't be picked.
struct DictationShortcutPicker: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var focusedFieldDictationController: FocusedFieldDictationController

    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    var body: some View {
        HStack {
            HStack(spacing: 8) {
                SettingsRowIcon(systemName: "text.cursor")
                VStack(alignment: .leading, spacing: 4) {
                    Text("Dictate")
                        .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: usesSettingsListStyle))
                        .foregroundColor(SettingsRowMetrics.titleColor(usesSettingsListStyle: usesSettingsListStyle))
                    HStack(spacing: 4) {
                        if let dictationShortcutOption = focusedFieldDictationController.dictationShortcutOption {
                            ForEach(dictationShortcutOption.keyCapsuleLabels, id: \.self) { keyLabel in
                                DSKeycap(keyLabel)
                            }
                        }
                        Text(focusedFieldDictationController.dictationShortcutOption == nil
                             ? String(localized: "off", comment: "Settings › Dictation: Dictate key row when no key is set.")
                             : String(
                                localized: "types what you say where you're typing, in any app",
                                comment: "Settings › Dictation: Dictate key row detail."
                             ))
                            .font(usesSettingsListStyle
                                  ? SettingsRowMetrics.detailFont(usesSettingsListStyle: true)
                                  : DS.Typography.interface(size: 10))
                            .foregroundColor(SettingsRowMetrics.detailColor(usesSettingsListStyle: usesSettingsListStyle))
                    }
                }
            }

            Spacer()

            Picker("", selection: Binding(
                get: { focusedFieldDictationController.dictationShortcutOption },
                set: { focusedFieldDictationController.setDictationShortcutOption($0) }
            )) {
                ForEach(DictationSettings.selectableShortcutOptions) { shortcutOption in
                    let isUsedByPushToTalk = shortcutOption.conflicts(with: companionManager.pushToTalkShortcutOption)
                    Text(Self.menuLabel(for: shortcutOption, isUsedByPushToTalk: isUsedByPushToTalk))
                        .tag(Optional(shortcutOption))
                        .disabled(isUsedByPushToTalk)
                }
                Divider()
                Text("Off").tag(BuddyPushToTalkShortcut.ShortcutOption?.none)
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .pointerCursor()
        }
        .padding(.vertical, SettingsRowMetrics.verticalPadding(usesSettingsListStyle: usesSettingsListStyle))
    }

    private static func menuLabel(for shortcutOption: BuddyPushToTalkShortcut.ShortcutOption, isUsedByPushToTalk: Bool) -> String {
        let shortcutText = shortcutOption.displayText
        if isUsedByPushToTalk {
            return String(localized: "\(shortcutText) (push to talk)", comment: "Dictate key menu: a key push-to-talk already uses.")
        }
        if shortcutOption == DictationSettings.defaultShortcutOption {
            return String(localized: "\(shortcutText) (default)", comment: "Dictate key menu: the default key.")
        }
        return shortcutOption.displayText
    }
}

/// Hold to talk, or tap to start and tap to stop.
struct DictationKeyBehaviorPicker: View {
    @ObservedObject var focusedFieldDictationController: FocusedFieldDictationController

    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    /// The short line for a behavior, and its full wording behind an ⓘ when the line drops something.
    static func detailText(for keyBehavior: DictationKeyBehavior) -> (shortText: String, fullText: String?) {
        switch keyBehavior {
        case .holdToTalk:
            return (String(
                localized: "Hold the key while you talk; let go to type it.",
                comment: "Settings › Dictation: Key row, hold mode."
            ), nil)
        case .tapToStartAndStop:
            return (
                String(
                    localized: "Tap to start, talk, tap again to type. Holding it still works.",
                    comment: "Settings › Dictation: Key row, tap mode."
                ),
                String(
                    localized: "Tap the key, talk as long as you like, tap again to type it. Holding it still works too.",
                    comment: "Settings › Dictation: ⓘ of the Key row, tap mode."
                )
            )
        }
    }

    var body: some View {
        HStack(alignment: .center) {
            HStack(alignment: .top, spacing: 8) {
                SettingsRowIcon(systemName: "hand.tap")
                VStack(alignment: .leading, spacing: usesSettingsListStyle ? 3 : 2) {
                    Text("Key")
                        .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: usesSettingsListStyle))
                        .foregroundColor(SettingsRowMetrics.titleColor(usesSettingsListStyle: usesSettingsListStyle))
                    let keyBehaviorDetail = Self.detailText(for: focusedFieldDictationController.keyBehavior)
                    SettingsInfoLine(info: keyBehaviorDetail.fullText) {
                        SettingsRowDetail(text: keyBehaviorDetail.shortText)
                    }
                }
            }

            Spacer(minLength: 16)

            Picker("", selection: Binding(
                get: { focusedFieldDictationController.keyBehavior },
                set: { focusedFieldDictationController.setKeyBehavior($0) }
            )) {
                ForEach(DictationKeyBehavior.allCases) { keyBehavior in
                    Text(keyBehavior.displayText).tag(keyBehavior)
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

/// When the words go in: when the key is let go (the default), or as
/// they're said (Type as I speak). Says when the chosen speech service only
/// finishes words at the end, so it types then whatever is picked.
/// Which model cleans up: the user's language model, or one of the Ollama
/// models on this Mac (DictationCleanupOnThisMac.swift).
struct DictationCleanupModelPicker: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var focusedFieldDictationController: FocusedFieldDictationController
    @ObservedObject var onDeviceModelAssistant: OnDeviceModelAssistant

    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    /// One menu item: the language model, or an Ollama model by name.
    private enum CleanupModelSelection: Hashable {
        case yourLanguageModel
        case modelOnThisMac(ollamaModelName: String)
    }

    private var languageModelDisplayName: String {
        companionManager.providerConfigurationStore.activeConfiguration?.displayName
            ?? String(localized: "Your language model", comment: "Settings › Dictation: cleanup menu item when no model is set.")
    }

    /// Installed models, plus the saved one while Ollama isn't answering.
    private var ollamaModelNames: [String] {
        var modelNames = onDeviceModelAssistant.installedLanguageModels.map(\.name)
        if let savedModelName = focusedFieldDictationController.cleanupOllamaModelName,
           !modelNames.contains(where: { OllamaWireFormat.modelNamesMatch($0, savedModelName) }),
           !OllamaWireFormat.isCloudModelName(savedModelName) {
            modelNames.append(savedModelName)
        }
        return modelNames
    }

    private var currentSelection: CleanupModelSelection {
        if focusedFieldDictationController.cleanupModelChoice == .modelOnThisMac,
           let ollamaModelName = focusedFieldDictationController.cleanupOllamaModelName {
            return .modelOnThisMac(ollamaModelName: ollamaModelName)
        }
        return .yourLanguageModel
    }

    /// The detail under a model picked on this Mac. Cleanup uses the pick only
    /// once this session's list shows it (`DictationCleanupOnThisMac`), so
    /// until then the words are typed as heard and the text says so.
    static func detailTextForModelOnThisMac(ollamaModelName: String, localModelNamesReadThisSession: [String]?) -> String {
        let isPickListedOnThisMac = DictationCleanupOnThisMac.providerConfigurationForSavedPick(
            ollamaModelName: ollamaModelName,
            localModelNamesReadThisSession: localModelNamesReadThisSession
        ) != nil
        return isPickListedOnThisMac
            ? String(
                localized: "Through Ollama. It starts loading when you press the Dictate key, so it's ready when you let go.",
                comment: "Settings › Dictation: Clean up with row, Ollama model ready."
            )
            : String(
                localized: "Your words are typed as heard until the list shows this model on this Mac.",
                comment: "Settings › Dictation: Clean up with row, Ollama model not listed yet."
            )
    }

    /// The same as `detailTextForModelOnThisMac`, shortened for the row; the full text goes behind an ⓘ while the
    /// pick is listed. The other case says the words are typed as heard: a problem message, kept in full.
    static func shortDetailTextForModelOnThisMac(ollamaModelName: String, localModelNamesReadThisSession: [String]?) -> String {
        let isPickListedOnThisMac = DictationCleanupOnThisMac.providerConfigurationForSavedPick(
            ollamaModelName: ollamaModelName,
            localModelNamesReadThisSession: localModelNamesReadThisSession
        ) != nil
        return isPickListedOnThisMac
            ? String(
                localized: "Through Ollama, loaded when you press the Dictate key.",
                comment: "Settings › Dictation: Clean up with row, short."
            )
            : detailTextForModelOnThisMac(ollamaModelName: ollamaModelName, localModelNamesReadThisSession: localModelNamesReadThisSession)
    }

    /// Shown while the language model cleans up: what to do to keep the words on this Mac. The line says it all, so no ⓘ.
    static func detailTextForYourLanguageModel(hasModelsOnThisMac: Bool) -> (shortText: String, fullText: String?) {
        hasModelsOnThisMac
            ? (String(
                localized: "Or pick a model on this Mac: your words never leave it.",
                comment: "Settings › Dictation: Clean up with row."
            ), nil)
            : (
                String(
                    localized: "To keep words on this Mac, add an Ollama model in Settings › Models.",
                    comment: "Settings › Dictation: Clean up with row, no Ollama model."
                ),
                nil
            )
    }

    private var detailTextAndInfo: (shortText: String, fullText: String?) {
        switch currentSelection {
        case .yourLanguageModel:
            return Self.detailTextForYourLanguageModel(hasModelsOnThisMac: !ollamaModelNames.isEmpty)
        case let .modelOnThisMac(ollamaModelName):
            let localModelNamesReadThisSession = onDeviceModelAssistant.localModelNamesReadThisSession
            let shortText = Self.shortDetailTextForModelOnThisMac(
                ollamaModelName: ollamaModelName,
                localModelNamesReadThisSession: localModelNamesReadThisSession
            )
            let fullText = Self.detailTextForModelOnThisMac(
                ollamaModelName: ollamaModelName,
                localModelNamesReadThisSession: localModelNamesReadThisSession
            )
            return (shortText, shortText == fullText ? nil : fullText)
        }
    }

    var body: some View {
        HStack(alignment: .center) {
            HStack(alignment: .top, spacing: 8) {
                SettingsRowIcon(systemName: "cpu")
                VStack(alignment: .leading, spacing: usesSettingsListStyle ? 3 : 2) {
                    Text("Clean up with")
                        .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: usesSettingsListStyle))
                        .foregroundColor(SettingsRowMetrics.titleColor(usesSettingsListStyle: usesSettingsListStyle))
                    SettingsInfoLine(info: detailTextAndInfo.fullText) {
                        SettingsRowDetail(text: detailTextAndInfo.shortText)
                    }
                }
            }

            Spacer(minLength: 16)

            Picker("", selection: Binding(
                get: { currentSelection },
                set: { newSelection in
                    switch newSelection {
                    case .yourLanguageModel:
                        focusedFieldDictationController.setCleanupModel(choice: .yourLanguageModel, ollamaModelName: nil)
                    case .modelOnThisMac(let ollamaModelName):
                        focusedFieldDictationController.setCleanupModel(choice: .modelOnThisMac, ollamaModelName: ollamaModelName)
                    }
                }
            )) {
                Text(languageModelDisplayName).tag(CleanupModelSelection.yourLanguageModel)
                if !ollamaModelNames.isEmpty {
                    Divider()
                    ForEach(ollamaModelNames, id: \.self) { ollamaModelName in
                        Text("\(ollamaModelName) (on this Mac)").tag(CleanupModelSelection.modelOnThisMac(ollamaModelName: ollamaModelName))
                    }
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .pointerCursor()
        }
        .padding(.vertical, SettingsRowMetrics.verticalPadding(usesSettingsListStyle: usesSettingsListStyle))
        // Asks only Ollama on this Mac which models it has.
        .task { await onDeviceModelAssistant.refreshOllamaStatus() }
    }
}

struct DictationTypingTimingPicker: View {
    @ObservedObject var focusedFieldDictationController: FocusedFieldDictationController

    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    /// The short line for a timing, and its full wording behind an ⓘ when the line drops something.
    static func detailText(
        for typingTiming: DictationTypingTiming,
        canTypeAsYouSpeakWithCurrentSpeechService: Bool
    ) -> (shortText: String, fullText: String?) {
        switch typingTiming {
        case .whenYouLetGo:
            return (
                String(
                    localized: "All at once when the take ends. Works with every speech-to-text.",
                    comment: "Settings › Dictation: When to type, on let go."
                ),
                nil
            )
        case .asYouSpeak:
            guard canTypeAsYouSpeakWithCurrentSpeechService else {
                return (
                    String(
                        localized: "Your speech-to-text finishes words only when you let go, so it types then.",
                        comment: "Settings › Dictation: When to type, as you speak, unsupported service."
                    ),
                    String(
                        localized: "Your speech-to-text only finishes words when you let go, so it types then. Apple's on-device recognition (macOS 26), AssemblyAI, ElevenLabs Scribe and OpenAI live can type as you speak.",
                        comment: "Settings › Dictation: ⓘ of When to type, unsupported service."
                    )
                )
            }
            return (
                String(
                    localized: "Finished words go in at each pause, and stop if you click elsewhere.",
                    comment: "Settings › Dictation: When to type, as you speak."
                ),
                String(
                    localized: "Finished words go in at each pause, and stop the moment you click elsewhere. In apps that only take typed keys, they wait while you hold the key.",
                    comment: "Settings › Dictation: ⓘ of When to type, as you speak."
                )
            )
        }
    }

    var body: some View {
        HStack(alignment: .center) {
            HStack(alignment: .top, spacing: 8) {
                SettingsRowIcon(systemName: "text.cursor")
                VStack(alignment: .leading, spacing: usesSettingsListStyle ? 3 : 2) {
                    Text("When to type")
                        .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: usesSettingsListStyle))
                        .foregroundColor(SettingsRowMetrics.titleColor(usesSettingsListStyle: usesSettingsListStyle))
                    let typingTimingDetail = Self.detailText(
                        for: focusedFieldDictationController.typingTiming,
                        canTypeAsYouSpeakWithCurrentSpeechService: focusedFieldDictationController.canTypeAsYouSpeakWithCurrentSpeechService
                    )
                    SettingsInfoLine(info: typingTimingDetail.fullText) {
                        SettingsRowDetail(text: typingTimingDetail.shortText)
                    }
                }
            }

            Spacer(minLength: 16)

            Picker("", selection: Binding(
                get: { focusedFieldDictationController.typingTiming },
                set: { focusedFieldDictationController.setTypingTiming($0) }
            )) {
                ForEach(DictationTypingTiming.allCases) { typingTiming in
                    Text(typingTiming.displayText).tag(typingTiming)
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

/// Shown only when the Dictate key is fn alone and macOS also does
/// something when fn is pressed: then the emoji picker (or Apple's
/// dictation) would open after every take. Read again whenever elfhub comes
/// back to the front, so it goes away once the user changes the setting.
struct GlobeKeyWarningRow: View {
    @ObservedObject var focusedFieldDictationController: FocusedFieldDictationController

    @State private var globeKeyAction: GlobeKeySystemSetting.Action? = GlobeKeySystemSetting.currentAction()

    var body: some View {
        Group {
            if let warningText = GlobeKeySystemSetting.warning(
                forDictationShortcutOption: focusedFieldDictationController.dictationShortcutOption,
                globeKeyAction: globeKeyAction
            ) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(DS.Typography.interface(size: 12, weight: .semibold))
                        .foregroundColor(DS.Colors.warning)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(warningText)
                            .font(DS.Typography.interface(size: 12))
                            .foregroundColor(DS.Colors.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Keyboard settings") {
                            NSWorkspace.shared.open(GlobeKeySystemSetting.keyboardSettingsURL)
                        }
                        .dsSecondaryButtonStyle(size: .small)
                        .pointerCursor()
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(DS.Colors.warningSoft)
                )
                .padding(.bottom, 8)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            globeKeyAction = GlobeKeySystemSetting.currentAction()
        }
    }
}

/// The menu bar panel's "Last dictation": the words of the last take,
/// kept only in memory, with Copy — where a take that couldn't be typed
/// waits.
struct LastDictationRow: View {
    @ObservedObject var focusedFieldDictationController: FocusedFieldDictationController

    @State private var wasJustCopied = false

    var body: some View {
        if let lastDictationText = focusedFieldDictationController.lastDictationText {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(focusedFieldDictationController.lastDictationWasNotTyped
                         ? String(
                             localized: "Last dictation (not typed)",
                             comment: "Menu bar panel: last dictation that couldn't be typed."
                         )
                         : String(localized: "Last dictation", comment: "Menu bar panel: heading of the last dictation."))
                        .font(DS.Typography.interface(size: 11, weight: .semibold))
                        .foregroundColor(DS.Colors.textSecondary)
                    Text(lastDictationText)
                        .font(DS.Typography.interface(size: 12))
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 8)
                Button(wasJustCopied
                       ? String(localized: "Copied", comment: "Menu bar panel: Copy button just after copying.")
                       : String(localized: "Copy", comment: "Menu bar panel: copies the last dictation.")) {
                    focusedFieldDictationController.copyLastDictationToClipboard()
                    wasJustCopied = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        wasJustCopied = false
                    }
                }
                .dsGhostButtonStyle(size: .small)
                .pointerCursor()
                .help("Copy the words of your last dictation")
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .fill(DS.Colors.contrastTint.opacity(0.05))
            )
        }
    }
}
