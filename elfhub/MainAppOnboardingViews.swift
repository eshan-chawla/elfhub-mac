//
//  MainAppOnboardingViews.swift
//  elfhub
//
//  First-run setup and the optional tour, shown in the main window's
//  detail pane. Both use MainAppPage, the same fixed reading column as every
//  other page, so the window never resizes and the content never shifts
//  between steps.
//
//  Onboarding, one decision per step:
//    1. Welcome — the whole window in blue (WelcomeScreenView, shown by
//       MainAppView, not here): the igloo, the Mac line, and the sentence
//       that says an Elf is an AI agent (brand chapter 08's first-use rule).
//       Each later step starts with its heading; "Step n of 7" sits in its
//       footer beside Back.
//    2. Your Elf — a suggested name (ElfNameSuggestions) with "Suggest
//       another", an optional picture (else initials on Igloo Blue), an optional description, and the
//       optional Researcher and Writer starter Elfs (unchecked).
//    3. Model — the language model layer with its "Add a model" grid: the
//       ChatGPT plan, every cloud API and models on this Mac.
//    4. Voice — how the Elf hears (Apple on-device by default) and the
//       natural voice (Kokoro), downloaded in the background when the user
//       moves on with its box ticked (OnboardingNaturalVoice).
//    5. Shortcut and permissions.
//    6. Dictate — the Dictate key (right Option by default) that types the user's
//       words into any app, hold or tap, macOS's fn-key warning, and a box
//       to try it in. Optional: "Turn off Dictate", or Continue.
//    7. Browser — elfhub's extension, installed into each Chromium browser
//       on this Mac with one Install per browser (BrowserExtensionBrowserList,
//       also in Settings); optional, Continue works either way.
//    8. Your data on this Mac (saving chats, screenshots, the action log)
//       and the "Take the tour" checkbox (checked by default).
//  If permissions are revoked later, only the checklist returns. Settings ›
//  General › "Redo onboarding…" (CompanionManager.redoOnboarding) shows all
//  eight steps again, each filled in from the current settings.
//

import AppKit
import SwiftUI

// MARK: - Onboarding Pane

/// Pre-ready detail pane.
/// - Fresh install: the eight steps above, then Finish.
/// - Permissions revoked after onboarding: the permission checklist only.
struct OnboardingPane: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject private var providerConfigurationStore: ProviderConfigurationStore
    @ObservedObject private var onDeviceVoiceModelStore: OnDeviceVoiceModelStore

    enum OnboardingStep: Int, CaseIterable {
        case welcome
        case yourElf
        case model
        case voice
        case shortcutAndPermissions
        case dictation
        case browser
        case yourData

        /// The step's name, read with its place in the footer ("Step 1 of
        /// 7: Your Elf") and used in the snapshots' file names.
        var title: String {
            switch self {
            case .welcome: return String(localized: "Welcome", comment: "Onboarding: a step's name in the footer.")
            case .yourElf: return String(localized: "Your Elf", comment: "Onboarding: a step's name in the footer.")
            case .model: return String(localized: "Model", comment: "Onboarding: a step's name in the footer.")
            case .voice: return String(localized: "Voice", comment: "Onboarding: a step's name in the footer.")
            case .shortcutAndPermissions: return String(
                localized: "Shortcut and permissions",
                comment: "Onboarding: a step's name in the footer."
            )
            case .dictation: return String(localized: "Dictate", comment: "Onboarding: a step's name in the footer.")
            case .browser: return String(localized: "Browser", comment: "Onboarding: a step's name in the footer.")
            case .yourData: return String(localized: "Your data", comment: "Onboarding: a step's name in the footer.")
            }
        }

        var previous: OnboardingStep? { OnboardingStep(rawValue: rawValue - 1) }
        var next: OnboardingStep? { OnboardingStep(rawValue: rawValue + 1) }
    }

    @State private var currentStep: OnboardingStep = .welcome

    // Step 2's fields, filled from the main Elf (or a suggestion) when it appears.
    @State private var mainElfNameDraft = ""
    @State private var mainElfDescriptionDraft = ""
    @State private var hasFilledMainElfDrafts = false
    @State private var mainElfStepErrorMessage: String?
    /// Starter Elfs to add at Finish, so going Back never leaves stray Elfs behind.
    @State private var chosenStarterTemplates: Set<ElfStarterTemplate> = ElfStarterTemplate.chosenByDefaultInOnboarding
    @State private var isShowingStarterElfs = false

    // Step 3.

    // Step 4.
    @State private var shouldDownloadNaturalVoice = true
    @State private var chosenNaturalVoiceIdentifier = OnboardingNaturalVoice.defaultVoiceIdentifier
    @State private var isShowingHearingChoices = false
    @State private var isShowingOtherVoices = false

    // Step 6: the box to try the Dictate key in.
    @State private var dictationTryItText = ""

    // Step 7.
    @State private var browserExtensionRowState = BrowserExtensionSettingsRowState()
    private let browserExtensionSetup = BrowserExtensionSetup()

    /// "Take the tour" — checked by default, never forced.
    @State private var shouldStartTutorial = true

    /// The step setup was on, kept so a relaunch picks up there: granting
    /// Screen Recording means quitting and reopening elfhub mid-setup.
    static let resumeStepDefaultsKey = "onboardingStepToResume"

    /// The steps counted in the footer: every step after the welcome, which
    /// is a screen of its own. All of them always show; none is skipped.
    static let numberedStepCount = OnboardingStep.allCases.count - 1

    /// What VoiceOver reads for the footer's "Step n of 7".
    static func stepPositionAccessibilityLabel(for step: OnboardingStep) -> String {
        String(
            localized: "Step \(step.rawValue) of \(numberedStepCount): \(step.title)",
            comment: "Onboarding: VoiceOver label of the footer's step count; the step's name."
        )
    }

    /// `initialStep` is for the visual snapshot tests; the app starts where
    /// setup was left (the welcome the first time).
    init(companionManager: CompanionManager, initialStep: OnboardingStep? = nil) {
        self.companionManager = companionManager
        self.providerConfigurationStore = companionManager.providerConfigurationStore
        self.onDeviceVoiceModelStore = OnDeviceVoiceModelLayers.shared.store
        let savedStep = OnboardingStep(rawValue: UserDefaults.standard.integer(forKey: Self.resumeStepDefaultsKey))
        self._currentStep = State(initialValue: initialStep ?? savedStep ?? .welcome)
    }

    var body: some View {
        MainAppPage {
            if companionManager.hasCompletedOnboarding {
                revokedPermissionsContent
            } else {
                VStack(alignment: .leading, spacing: 20) {
                    switch currentStep {
                    case .welcome:
                        // MainAppView shows the whole-window welcome
                        // (WelcomeScreenView) instead of this pane.
                        EmptyView()
                    case .yourElf:
                        yourElfStep
                    case .model:
                        modelStep
                    case .voice:
                        voiceStep
                    case .shortcutAndPermissions:
                        shortcutAndPermissionsStep
                    case .dictation:
                        dictationStep
                    case .browser:
                        browserStep
                    case .yourData:
                        yourDataStep
                    }
                }
            }
        }
        // A fresh page per step, so the next step starts at the top.
        .id(currentStep)
    }

    private func goBack() {
        if let previousStep = currentStep.previous { show(previousStep) }
    }

    private func goForward() {
        if let nextStep = currentStep.next { show(nextStep) }
    }

    private func show(_ step: OnboardingStep) {
        currentStep = step
        UserDefaults.standard.set(step.rawValue, forKey: Self.resumeStepDefaultsKey)
    }

    /// Back on the left, an optional hint, the step's one primary action on the right.
    private func stepFooter(
        primaryTitle: String,
        isPrimaryEnabled: Bool,
        hintWhenDisabled: String?,
        secondaryActionTitle: String? = nil,
        secondaryAction: @escaping () -> Void = {},
        primaryAction: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            if currentStep.previous != nil {
                Button("Back", action: goBack)
                    .dsSecondaryButtonStyle()
            }
            // Where this step sits, beside Back rather than above the
            // heading: nothing sits above a heading.
            Text("Step \(currentStep.rawValue) of \(Self.numberedStepCount)")
                .font(DS.Typography.small)
                .foregroundColor(DS.Colors.textTertiary)
                .monospacedDigit()
                .accessibilityLabel(Self.stepPositionAccessibilityLabel(for: currentStep))
            if let secondaryActionTitle {
                Button(secondaryActionTitle, action: secondaryAction)
                    .dsGhostButtonStyle()
            }
            Spacer()
            if !isPrimaryEnabled, let hintWhenDisabled {
                Text(hintWhenDisabled)
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textTertiary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(primaryTitle, action: primaryAction)
                .dsPrimaryButtonStyle()
                .disabled(!isPrimaryEnabled)
        }
        .padding(.top, 4)
    }

    // MARK: Step 2 — your Elf

    private var otherElfNames: [String] {
        ElfNameRules.namesInUse(byElfs: companionManager.elfManager.elfs, excludingElfWithIdentifier: ElfManager.mainElfIdentifier)
    }

    private var mainElfNameProblems: [ElfNameProblem] {
        ElfNameRules.problems(forName: mainElfNameDraft, otherElfNames: otherElfNames)
    }

    private var canContinueFromYourElfStep: Bool {
        mainElfNameProblems.allSatisfy(\.isWarning)
    }

    private var yourElfStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            OnboardingStepHeading(
                title: String(localized: "Name your Elf", comment: "Onboarding: step heading."),
                explanation: String(
                    localized: "Your Elf is the AI agent you talk to. You'll call it by name, and it introduces itself with it. Keep this one or pick your own.",
                    comment: "Onboarding: explanation under a step heading."
                )
            )

            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 14) {
                    ElfAvatar(elf: companionManager.elfManager.mainElf, displayedName: mainElfNameDraft, size: 56)
                        .padding(.top, 22)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .bottom, spacing: 8) {
                            DSTextField(
                                label: String(localized: "Name", comment: "Onboarding › Your Elf: field label."),
                                example: String(localized: "Juniper", comment: "Onboarding: example in an empty field."),
                                text: $mainElfNameDraft,
                                onSubmit: continueFromYourElfStep
                            )
                            Button("Suggest another") {
                                mainElfNameDraft = ElfNameSuggestions.suggestion(after: mainElfNameDraft, otherElfNames: otherElfNames)
                            }
                            .dsGhostButtonStyle()
                        }
                        if let nameProblem = mainElfNameProblems.first {
                            Text(nameProblem.message)
                                .font(DS.Typography.small)
                                .foregroundColor(nameProblem.isWarning ? DS.Colors.warning : DS.Colors.destructiveText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                DSLabelledField(label: String(localized: "Picture (optional)", comment: "Onboarding › Your Elf: field label.")) {
                    ElfAvatarPictureButtons(elfIdentifier: ElfManager.mainElfIdentifier, elfManager: companionManager.elfManager)
                }

                DSTextField(
                    label: String(localized: "What it's for (optional)", comment: "Onboarding › Your Elf: field label."),
                    example: String(localized: "Helps me with my day at work", comment: "Onboarding: example in an empty field."),
                    text: $mainElfDescriptionDraft
                )

                if let mainElfStepErrorMessage {
                    Text(mainElfStepErrorMessage)
                        .font(DS.Typography.small)
                        .foregroundColor(DS.Colors.destructiveText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .mainAppCard()

            let availableStarterTemplates = companionManager.elfManager.availableStarterTemplates
            if !availableStarterTemplates.isEmpty {
                DisclosureGroup(isExpanded: $isShowingStarterElfs) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Your main Elf can hand longer work to these, or you can talk to them by name. You can add them later from the Elfs list too.")
                            .font(DS.Typography.small)
                            .foregroundColor(DS.Colors.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(availableStarterTemplates) { starterTemplate in
                            starterElfRow(starterTemplate)
                        }
                    }
                    .padding(.top, 10)
                } label: {
                    Text("Add more Elfs (optional)")
                        .font(DS.Typography.bodyMedium)
                        .foregroundColor(DS.Colors.textPrimary)
                }
                .pointerCursor()
                .mainAppCard()
            }

            stepFooter(
                primaryTitle: String(localized: "Continue", comment: "Onboarding: the step's primary button."),
                isPrimaryEnabled: canContinueFromYourElfStep,
                hintWhenDisabled: nil,
                secondaryActionTitle: String(localized: "Import an .elf file…", comment: "Onboarding › Your Elf: button to import an Elf."),
                // Bring an Elf someone shared (it's added beside yours).
                secondaryAction: { ElfImportPicker.chooseAndPreview(companionManager: companionManager) },
                primaryAction: continueFromYourElfStep
            )
        }
        .onAppear(perform: fillMainElfDraftsOnce)
    }

    private func starterElfRow(_ starterTemplate: ElfStarterTemplate) -> some View {
        Toggle(isOn: Binding(
            get: { chosenStarterTemplates.contains(starterTemplate) },
            set: { isChosen in
                if isChosen {
                    chosenStarterTemplates.insert(starterTemplate)
                } else {
                    chosenStarterTemplates.remove(starterTemplate)
                }
            }
        )) {
            HStack(spacing: 10) {
                ElfAvatar(
                    name: starterTemplate.identity.name,
                    fillIndex: ElfAvatarAppearance.fillIndex(forElfIdentifier: starterTemplate.rawValue, avatarColorIndex: nil),
                    size: 28
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(starterTemplate.identity.name)
                        .font(DS.Typography.bodyMedium)
                        .foregroundColor(DS.Colors.textPrimary)
                    Text(starterTemplate.identity.description)
                        .font(DS.Typography.small)
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .toggleStyle(.checkbox)
        .pointerCursor()
    }

    /// Fills step 2 from the main Elf once: its name, unless it still has
    /// the placeholder name a new Elf starts with — then a suggestion.
    private func fillMainElfDraftsOnce() {
        guard !hasFilledMainElfDrafts else { return }
        hasFilledMainElfDrafts = true
        let mainElf = companionManager.elfManager.mainElf
        let mainElfIdentity = mainElf.configuration.identity
        let hasPlaceholderName = ElfNameRules.foldedForComparison(mainElfIdentity.name)
            == ElfNameRules.foldedForComparison(ElfConfiguration.Identity().name)
        mainElfNameDraft = hasPlaceholderName
            ? ElfNameSuggestions.firstSuggestion(otherElfNames: otherElfNames, randomIndex: Int.random(in: 0..<1000))
            : mainElfIdentity.name
        mainElfDescriptionDraft = mainElfIdentity.description
    }

    /// Saves the main Elf's name (through the name rules) and description
    /// (its picture is saved as soon as it's chosen), then moves on. Stays on the step if anything fails.
    private func continueFromYourElfStep() {
        guard canContinueFromYourElfStep else { return }
        let mainElfEditor = ElfEditor(editingMainElfOf: companionManager.elfManager)
        do {
            let trimmedName = mainElfNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedName != mainElfEditor.elf.configuration.identity.name {
                try mainElfEditor.rename(to: trimmedName)
            }
            try mainElfEditor.updateDescription(mainElfDescriptionDraft)
            mainElfStepErrorMessage = nil
            goForward()
        } catch {
            mainElfStepErrorMessage = error.localizedDescription
        }
    }

    /// Adds the starter Elfs chosen in step 2 that aren't there yet.
    private func addChosenStarterElfs() {
        let elfManager = companionManager.elfManager
        for starterTemplate in ElfStarterTemplate.allCases
        where chosenStarterTemplates.contains(starterTemplate) && elfManager.availableStarterTemplates.contains(starterTemplate) {
            try? elfManager.createElf(fromStarterTemplate: starterTemplate)
        }
    }

    // MARK: Step 3 — model

    private var modelStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            OnboardingStepHeading(
                title: String(localized: "Choose a model", comment: "Onboarding: step heading."),
                explanation: String(
                    localized: "The model is what thinks. There's no elfhub account or server: your questions go from this Mac straight to the service you pick, or stay on this Mac.",
                    comment: "Onboarding: explanation under a step heading."
                )
            )

            // Every option in one place: the ChatGPT plan, cloud APIs with a
            // key, and models on this Mac (Ollama downloads), under Add a model.
            LanguageModelLayerSection(
                companionManager: companionManager,
                providerConfigurationStore: providerConfigurationStore,
                showsFallbackList: false
            )
            .mainAppCard()

            stepFooter(
                primaryTitle: String(localized: "Continue", comment: "Onboarding: the step's primary button."),
                isPrimaryEnabled: providerConfigurationStore.isActiveConfigurationReady,
                hintWhenDisabled: String(
                    localized: "Choose a model to continue.",
                    comment: "Onboarding: hint beside a disabled Continue button."
                ),
                primaryAction: goForward
            )
        }
    }

    // MARK: Step 4 — voice

    private var isSpeechToTextReady: Bool {
        !companionManager.interactionInputMode.isVoiceInputEnabled
            || companionManager.transcriptionUnavailableExplanation == nil
    }

    private var shouldOfferNaturalVoice: Bool {
        OnboardingNaturalVoice.shouldOfferDownload(
            currentSpeechOutputMode: companionManager.speechOutputMode,
            activeTextToSpeechModelIdentifier: onDeviceVoiceModelStore.activeTextToSpeechModelIdentifier,
            installedModelIdentifiers: Set(onDeviceVoiceModelStore.installedModels.map(\.id))
        )
    }

    private var voiceStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            OnboardingStepHeading(
                title: String(localized: "How your Elf hears and sounds", comment: "Onboarding: step heading."),
                explanation: String(
                    localized: "You hold a shortcut and talk; your Elf answers out loud as it writes. Both can run entirely on this Mac.",
                    comment: "Onboarding: explanation under a step heading."
                )
            )

            VStack(alignment: .leading, spacing: 10) {
                LayerFieldLabel(text: String(localized: "Hearing", comment: "Onboarding: label above a group of controls."))
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "waveform")
                        .foregroundColor(DS.Colors.textSecondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(companionManager.transcriptionProviderChoice.displayLabel)
                            .font(DS.Typography.bodyMedium)
                            .foregroundColor(DS.Colors.textPrimary)
                        Text(companionManager.transcriptionProviderChoice.explanation)
                            .font(DS.Typography.small)
                            .foregroundColor(DS.Colors.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let transcriptionUnavailableExplanation = companionManager.transcriptionUnavailableExplanation,
                   companionManager.interactionInputMode.isVoiceInputEnabled {
                    Text(transcriptionUnavailableExplanation)
                        .font(DS.Typography.small)
                        .foregroundColor(DS.Colors.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                DisclosureGroup(isExpanded: $isShowingHearingChoices) {
                    SpeechToTextLayerSection(
                        companionManager: companionManager,
                        onDeviceModelAssistant: companionManager.onDeviceModelAssistant
                    )
                    .padding(.top, 8)
                } label: {
                    Text("Change how it hears")
                        .font(DS.Typography.smallMedium)
                        .foregroundColor(DS.Colors.textSecondary)
                }
                .pointerCursor()
            }
            .mainAppCard()

            VStack(alignment: .leading, spacing: 12) {
                LayerFieldLabel(text: String(localized: "Voice", comment: "Onboarding: label above a group of controls."))
                if shouldOfferNaturalVoice {
                    naturalVoiceOffer
                } else {
                    currentVoiceSummary
                }
                DisclosureGroup(isExpanded: $isShowingOtherVoices) {
                    TextToSpeechLayerSection(companionManager: companionManager)
                        .padding(.top, 8)
                } label: {
                    Text("Other voices")
                        .font(DS.Typography.smallMedium)
                        .foregroundColor(DS.Colors.textSecondary)
                }
                .pointerCursor()
            }
            .mainAppCard()

            NaturalVoiceDownloadStatusRow(
                onDeviceVoiceModelStore: onDeviceVoiceModelStore,
                onTryAgain: { companionManager.startNaturalVoiceDownload(voiceIdentifier: chosenNaturalVoiceIdentifier) }
            )

            stepFooter(
                primaryTitle: String(localized: "Continue", comment: "Onboarding: the step's primary button."),
                isPrimaryEnabled: isSpeechToTextReady,
                hintWhenDisabled: String(
                    localized: "Finish setting up how your Elf hears to continue.",
                    comment: "Onboarding: hint beside a disabled Continue button."
                ),
                primaryAction: continueFromVoiceStep
            )
        }
    }

    /// Kokoro with its box ticked, a short list of its voices, and what the
    /// download is and where it comes from.
    private var naturalVoiceOffer: some View {
        let naturalVoiceSize = OnboardingNaturalVoice.recommendedModel.map { Int(($0.approximateDownloadSizeInGigabytes * 1000).rounded()) } ?? 400
        return VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $shouldDownloadNaturalVoice) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Download a natural voice")
                        .font(DS.Typography.bodyMedium)
                        .foregroundColor(DS.Colors.textPrimary)
                    Text("Kokoro, about \(naturalVoiceSize) MB from Hugging Face, downloaded without an account. It runs on this Mac, so what your Elf says never leaves it to be spoken. Until it's ready, Apple's voice speaks.")
                        .font(DS.Typography.small)
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.checkbox)
            .pointerCursor()

            if shouldDownloadNaturalVoice {
                HStack(spacing: 8) {
                    Text("Voice")
                        .font(DS.Typography.smallMedium)
                        .foregroundColor(DS.Colors.textSecondary)
                    Picker("", selection: $chosenNaturalVoiceIdentifier) {
                        ForEach(OnboardingNaturalVoice.featuredVoices) { featuredVoice in
                            Text(featuredVoice.displayName).tag(featuredVoice.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .pointerCursor()
                }
                .padding(.leading, 20)
            }
        }
    }

    /// The voice already in use, with a preview.
    private var currentVoiceSummary: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "speaker.wave.2")
                .foregroundColor(DS.Colors.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(companionManager.speechOutputMode.displayLabel)
                    .font(DS.Typography.bodyMedium)
                    .foregroundColor(DS.Colors.textPrimary)
                Text(companionManager.speechOutputMode.explanation)
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if companionManager.speechOutputMode != .off {
                Button("Preview voice") { companionManager.previewCurrentVoice() }
                    .dsSecondaryButtonStyle(size: .small)
            }
        }
    }

    private func continueFromVoiceStep() {
        if shouldOfferNaturalVoice && shouldDownloadNaturalVoice {
            companionManager.startNaturalVoiceDownload(voiceIdentifier: chosenNaturalVoiceIdentifier)
        }
        goForward()
    }

    // MARK: Step 5 — shortcut and permissions

    private var shortcutAndPermissionsStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            OnboardingStepHeading(
                title: String(localized: "Your shortcut", comment: "Onboarding: step heading."),
                explanation: String(
                    localized: "Hold the shortcut, say what you need, and let go. Your Elf only looks at your screen when you press it or send a chat message.",
                    comment: "Onboarding: explanation under a step heading."
                )
            )

            NaturalVoiceDownloadStatusRow(
                onDeviceVoiceModelStore: onDeviceVoiceModelStore,
                onTryAgain: { companionManager.startNaturalVoiceDownload(voiceIdentifier: chosenNaturalVoiceIdentifier) }
            )

            VStack(alignment: .leading, spacing: 10) {
                LayerFieldLabel(text: String(
                    localized: "How you talk to your Elf",
                    comment: "Onboarding: label above a group of controls."
                ))
                InputModePicker(companionManager: companionManager)
                if companionManager.interactionInputMode.isVoiceInputEnabled {
                    PushToTalkShortcutPicker(companionManager: companionManager)
                }
                EscapeShortcutInfoRow()
            }
            .mainAppCard()

            PermissionGroupView(companionManager: companionManager)
                .mainAppCard()

            stepFooter(
                primaryTitle: String(localized: "Continue", comment: "Onboarding: the step's primary button."),
                isPrimaryEnabled: companionManager.hasPermissionsRequiredForActiveModes,
                hintWhenDisabled: String(
                    localized: "Grant the permissions above to continue.",
                    comment: "Onboarding: hint beside a disabled Continue button."
                ),
                primaryAction: goForward
            )
        }
    }

    // MARK: Step 6 — dictate

    private var dictationStep: some View {
        let focusedFieldDictationController = companionManager.focusedFieldDictationController
        let dictationKeyText = (focusedFieldDictationController.dictationShortcutOption ?? DictationSettings.defaultShortcutOption).displayText
        return VStack(alignment: .leading, spacing: 20) {
            OnboardingStepHeading(
                title: String(localized: "Dictate into any app", comment: "Onboarding: step heading."),
                explanation: String(
                    localized: "Hold \(dictationKeyText), talk, and let go: your words appear wherever you're typing, in any app. No Elf is involved and nothing on your screen is seen — only your words go to your speech-to-text.",
                    comment: "Onboarding › Dictate: explanation under the heading; the Dictate key."
                )
            )

            if companionManager.interactionInputMode.isVoiceInputEnabled {
                VStack(alignment: .leading, spacing: 10) {
                    LayerFieldLabel(text: String(localized: "Your Dictate key", comment: "Onboarding: label above a group of controls."))
                    OnboardingDictationControls(
                        companionManager: companionManager,
                        focusedFieldDictationController: focusedFieldDictationController
                    )
                }
                .mainAppCard()

                if focusedFieldDictationController.dictationShortcutOption != nil {
                    VStack(alignment: .leading, spacing: 10) {
                        LayerFieldLabel(text: String(localized: "Try it", comment: "Onboarding: label above a group of controls."))
                        ZStack(alignment: .topLeading) {
                            TextEditor(text: $dictationTryItText)
                                .font(DS.Typography.interface(size: 14))
                                .foregroundColor(DS.Colors.textPrimary)
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: 90, maxHeight: 140)
                            if dictationTryItText.isEmpty {
                                Text("Click here, hold \(dictationKeyText) and say something.")
                                    .font(DS.Typography.interface(size: 14))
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
                    }
                    .mainAppCard()
                }
            } else {
                Text("Dictation uses your voice, and you chose to type only. Turn on voice in the step before to use it, or later in Settings › Controls.")
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .mainAppCard()
            }

            stepFooter(
                primaryTitle: String(localized: "Continue", comment: "Onboarding: the step's primary button."),
                isPrimaryEnabled: true,
                hintWhenDisabled: nil,
                secondaryActionTitle: companionManager.interactionInputMode.isVoiceInputEnabled
                    && focusedFieldDictationController.dictationShortcutOption != nil
                    ? String(localized: "Turn off Dictate", comment: "Onboarding › Dictate: button that turns the Dictate key off.")
                    : nil,
                secondaryAction: {
                    focusedFieldDictationController.setDictationShortcutOption(nil)
                    goForward()
                },
                primaryAction: goForward
            )
        }
        .onAppear {
            // So the first try in the box doesn't wait for Apple's model.
            if companionManager.interactionInputMode.isVoiceInputEnabled {
                companionManager.prepareAppleSpeechRecognitionModelIfChosen()
            }
        }
    }

    // MARK: Step 7 — browser

    private var browserStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            OnboardingStepHeading(
                title: String(localized: "Work in your browser", comment: "Onboarding: step heading."),
                explanation: BrowserExtensionDescriptions.onboardingStep
            )

            VStack(alignment: .leading, spacing: 10) {
                LayerFieldLabel(text: String(localized: "Browsers on this Mac", comment: "Onboarding: label above a group of controls."))
                BrowserExtensionBrowserList(rowState: $browserExtensionRowState, browserExtensionSetup: browserExtensionSetup)
                Text(BrowserExtensionDescriptions.automaticSetupNote)
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .mainAppCard()

            stepFooter(
                primaryTitle: String(localized: "Continue", comment: "Onboarding: the step's primary button."),
                isPrimaryEnabled: true,
                hintWhenDisabled: nil,
                primaryAction: goForward
            )
        }
    }

    // MARK: Step 8 — your data

    private var yourDataStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            OnboardingStepHeading(
                title: String(localized: "Your data stays on this Mac", comment: "Onboarding: step heading."),
                explanation: String(
                    localized: "elfhub keeps what you choose here, in your Library folder. Your words go only to the models and services you picked.",
                    comment: "Onboarding: explanation under a step heading."
                )
            )

            NaturalVoiceDownloadStatusRow(
                onDeviceVoiceModelStore: onDeviceVoiceModelStore,
                onTryAgain: { companionManager.startNaturalVoiceDownload(voiceIdentifier: chosenNaturalVoiceIdentifier) }
            )

            OnboardingDataOnThisMacCard(
                chatConversationStore: companionManager.chatConversationStore,
                computerUseAuditLog: ComputerUseAuditLog.shared
            )
            .mainAppCard()

            Toggle(isOn: $shouldStartTutorial) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Take the tour")
                        .font(DS.Typography.bodyMedium)
                        .foregroundColor(DS.Colors.textPrimary)
                    Text("Four short live demos with your own models: ask about the screen, one step, a dictation, a background task. They use a few tokens; skip any, or leave whenever you like.")
                        .font(DS.Typography.small)
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.checkbox)
            .pointerCursor()
            .mainAppCard()

            stepFooter(
                primaryTitle: shouldStartTutorial
                    ? String(localized: "Finish and take the tour", comment: "Onboarding: last step's button when the tour is ticked.")
                    : String(localized: "Finish setup", comment: "Onboarding: last step's button."),
                isPrimaryEnabled: companionManager.hasPermissionsRequiredForActiveModes,
                hintWhenDisabled: String(
                    localized: "Grant the permissions in the shortcut and permissions step to finish.",
                    comment: "Onboarding: hint beside a disabled Continue button."
                ),
                primaryAction: {
                    addChosenStarterElfs()
                    // Done first, then the saved step cleared: a cleared step
                    // with setup not yet done would bring back the welcome.
                    companionManager.completeOnboarding(startTutorial: shouldStartTutorial)
                    UserDefaults.standard.removeObject(forKey: Self.resumeStepDefaultsKey)
                }
            )
        }
    }

    // MARK: Revoked permissions

    private var revokedPermissionsContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            OnboardingStepHeading(
                title: String(localized: "Permissions needed", comment: "Onboarding: step heading."),
                explanation: String(
                    localized: "Some permissions were turned off. Turn them back on below to keep using elfhub.",
                    comment: "Onboarding: explanation under a step heading."
                )
            )
            PermissionGroupView(companionManager: companionManager)
                .mainAppCard()
        }
    }
}

// MARK: - Name your elf card

/// Shown once above the chat to people who finished onboarding before it
/// asked for the elf's name, while their main elf is still called "elf".
struct NameYourElfCard: View {
    @ObservedObject var elfManager: ElfManager
    /// Called after Save, "Keep" or the close button, once the answer is recorded.
    let onAnswered: () -> Void

    @State private var nameDraft = ""
    @State private var hasFilledDrafts = false
    @State private var errorMessage: String?

    private var defaultElfName: String { ElfConfiguration.Identity().name }

    private var otherElfNames: [String] {
        ElfNameRules.namesInUse(byElfs: elfManager.elfs, excludingElfWithIdentifier: ElfManager.mainElfIdentifier)
    }

    private var isNameDraftEmpty: Bool {
        nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                Text("Give your Elf a name. You'll call it by name, and it introduces itself with it.")
                    .font(DS.Typography.bodyMedium)
                    .foregroundColor(DS.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                // Closing is the same answer as "Keep": the card never comes back.
                Button(action: dismissWithoutRenaming) {
                    Image(systemName: "xmark")
                        .font(DS.Typography.interface(size: 11, weight: .semibold))
                }
                .dsIconButtonStyle(size: 24, tooltip: String(
                    localized: "Don't ask again",
                    comment: "Naming card: tooltip of the close button."
                ), tooltipAlignment: .trailing)
            }
            HStack(alignment: .center, spacing: 10) {
                ElfAvatar(elf: elfManager.mainElf, displayedName: nameDraft, size: 32)
                DSTextField(unlabelled: String(localized: "Name", comment: "Naming card: VoiceOver name of the name field."), example: String(localized: "Juniper", comment: "Onboarding: example in an empty field."), text: $nameDraft, onSubmit: saveName)
                    .frame(maxWidth: 240)
                Button("Suggest another") {
                    nameDraft = ElfNameSuggestions.suggestion(after: nameDraft, otherElfNames: otherElfNames)
                }
                .dsGhostButtonStyle()
                Spacer()
            }
            HStack(spacing: 8) {
                Button("Save name", action: saveName)
                    .dsPrimaryButtonStyle()
                    .disabled(isNameDraftEmpty)
                Button("Keep \u{201C}\(defaultElfName)\u{201D}", action: dismissWithoutRenaming)
                .dsSecondaryButtonStyle()
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.destructiveText)
            }
        }
        .mainAppCard()
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .onAppear {
            guard !hasFilledDrafts else { return }
            hasFilledDrafts = true
            nameDraft = ElfNameSuggestions.firstSuggestion(otherElfNames: otherElfNames, randomIndex: Int.random(in: 0..<1000))
        }
    }

    private func dismissWithoutRenaming() {
        ElfNamingPrompt.markOffered()
        onAnswered()
    }

    private func saveName() {
        guard !isNameDraftEmpty else { return }
        do {
            try elfManager.renameElf(withIdentifier: ElfManager.mainElfIdentifier, to: nameDraft)
            ElfNamingPrompt.markOffered()
            errorMessage = nil
            onAnswered()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Onboarding's last step: what elfhub keeps on this Mac, shown before setup ends
/// so nobody is saving chats without having seen the choice. The toggles show
/// the stores' own defaults (chats on, screenshots off, action log on) and
/// change the same settings as Settings › Privacy and permissions.
struct OnboardingDataOnThisMacCard: View {
    @ObservedObject var chatConversationStore: ChatConversationStore
    @ObservedObject var computerUseAuditLog: ComputerUseAuditLog

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LayerFieldLabel(text: String(localized: "Your data on this Mac", comment: "Onboarding: label above a group of controls."))

            SettingsToggleRow(
                iconName: "internaldrive",
                title: String(localized: "Save chats on this Mac", comment: "Onboarding › Your data: toggle title."),
                detail: String(
                    localized: "Typed and spoken questions and their replies are stored only in your Library folder — never on a server.",
                    comment: "Onboarding › Your data: toggle detail."
                ),
                isOn: Binding(
                    get: { chatConversationStore.isSavingChatsEnabled },
                    set: { chatConversationStore.setSavingChatsEnabled($0) }
                )
            )

            MainElfMemorySettingsRow(chatConversationStore: chatConversationStore)

            SettingsToggleRow(
                iconName: "photo.on.rectangle",
                title: String(localized: "Save screenshots with chats", comment: "Onboarding › Your data: toggle title."),
                detail: String(
                    localized: "Keeps the screenshot each question sent to the model and shows it in the chat. Screenshots can contain anything on your screen; apps on the privacy blocklist are never captured.",
                    comment: "Onboarding › Your data: toggle detail."
                ),
                isOn: Binding(
                    get: { chatConversationStore.isSavingScreenshotsEnabled },
                    set: { chatConversationStore.setSavingScreenshotsEnabled($0) }
                )
            )
            .disabled(!chatConversationStore.isSavingChatsEnabled)
            .opacity(chatConversationStore.isSavingChatsEnabled ? 1 : 0.5)

            SettingsToggleRow(
                iconName: "list.bullet.rectangle",
                title: String(localized: "Keep a log of actions", comment: "Onboarding › Your data: toggle title."),
                detail: String(
                    localized: "Records each click, keypress, scroll and dictation elfhub takes or is stopped from taking — the control it landed on, why it asked or didn't, and who approved it. Kept only on this Mac; typed and dictated text is never written to it.",
                    comment: "Onboarding › Your data: toggle detail."
                ),
                isOn: Binding(
                    get: { computerUseAuditLog.isLoggingEnabled },
                    set: { computerUseAuditLog.setLoggingEnabled($0) }
                )
            )

            Text("Change these anytime in Settings › Privacy and permissions.")
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textTertiary)
        }
    }
}
