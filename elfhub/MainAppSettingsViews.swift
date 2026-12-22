//
//  MainAppSettingsViews.swift
//  elfhub
//
//  Settings, opened from the sidebar's bottom menu. The sidebar swaps to the
//  categories below (with "Back") and the detail pane shows one category —
//  every configuration grouped by what it's about, instead of separate
//  Models / Modes / Settings tabs.
//

import AppKit
import Combine
import SwiftUI

// MARK: - Categories

enum SettingsCategory: String, CaseIterable, Identifiable, Hashable {
    /// Startup, sounds, updates, then the tour and setup.
    /// First, so Settings opens here.
    case general
    case models
    /// Every key elfhub holds, saved once and used by every layer of its
    /// service, and the ChatGPT sign-in.
    case providersAndKeys
    /// What each provider cost (models, speech-to-text and voice) and the
    /// monthly spend limits, kept on this Mac.
    case usageAndLimits
    /// What Elfs can do beyond the model: act on your screen (computer use),
    /// search the web, and what they reach.
    case tools
    /// Packaged commands every Elf can run (Kits): which ones are here,
    /// whether each passed its check, turning them off, sharing them.
    case kits
    /// How you talk to elfhub (input mode, push-to-talk keys, Esc) and how
    /// replies and background work report back.
    case controls
    /// macOS permissions, and everything about what elfhub keeps and sees.
    case privacy

    var id: Self { self }

    var displayTitle: String {
        switch self {
        case .general: return String(localized: "General", comment: "Settings: page title in the sidebar and heading.")
        case .models: return String(localized: "Models", comment: "Settings: page title in the sidebar and heading.")
        case .providersAndKeys: return String(localized: "Providers and keys", comment: "Settings: page title in the sidebar and heading.")
        case .usageAndLimits: return String(localized: "Usage and limits", comment: "Settings: page title in the sidebar and heading.")
        case .tools: return String(localized: "Tools and capabilities", comment: "Settings: page title in the sidebar and heading.")
        case .kits: return String(localized: "Kits", comment: "Settings: page title in the sidebar and heading.")
        case .controls: return String(localized: "Controls", comment: "Settings: page title in the sidebar and heading.")
        case .privacy: return String(localized: "Privacy and permissions", comment: "Settings: page title in the sidebar and heading.")
        }
    }

    var systemImageName: String {
        switch self {
        case .general: return "gearshape"
        case .models: return "cpu"
        case .providersAndKeys: return "key"
        case .usageAndLimits: return "chart.bar"
        case .tools: return "wrench.and.screwdriver"
        case .kits: return "shippingbox"
        case .controls: return "slider.horizontal.3"
        case .privacy: return "lock.shield"
        }
    }

    /// One line under the page title (at most 80 characters); the longer
    /// explanation, where there is one, sits behind the ⓘ (`subtitleInfo`).
    var subtitle: String {
        switch self {
        case .general:
            return String(
                localized: "Language, startup, sounds, updates, and the tour and setup.",
                comment: "Settings: subtitle under the page title."
            )
        case .models:
            return String(
                localized: "The language model, speech-to-text and the voice.",
                comment: "Settings: subtitle under the page title."
            )
        case .providersAndKeys:
            return String(
                localized: "Your keys and sign-ins, each saved once in your Keychain.",
                comment: "Settings: subtitle under the page title."
            )
        case .usageAndLimits:
            return String(
                localized: "What each provider cost, and monthly spend limits, kept on this Mac.",
                comment: "Settings: subtitle under the page title."
            )
        case .tools:
            return String(
                localized: "Act on your screen, search the web, and reach pages and folders.",
                comment: "Settings: subtitle under the page title."
            )
        case .kits:
            return String(
                localized: "Packaged commands every Elf can run, like loading the extension into Chrome.",
                comment: "Settings: subtitle under the page title."
            )
        case .controls:
            return String(
                localized: "How you talk to elfhub, how to stop it, and how it reports back.",
                comment: "Settings: subtitle under the page title."
            )
        case .privacy:
            return String(
                localized: "Permissions, chats, screenshots, and what's never captured or acted on.",
                comment: "Settings: subtitle under the page title."
            )
        }
    }

    /// The page's earlier, longer subtitle, word for word, shown in the ⓘ
    /// popover so shortening the line drops nothing. Nil where the subtitle
    /// already says it all.
    var subtitleInfo: String? {
        switch self {
        case .models:
            return String(
                localized: "Speech-to-text, the language model and the voice. Requests go straight from this app to the services you pick — or stay on this Mac with local models. Keys are saved once, under Providers and keys.",
                comment: "Settings: the page subtitle's ⓘ text."
            )
        case .providersAndKeys:
            return String(
                localized: "Your keys and sign-ins. Each key is saved once and used wherever its service can help: models, speech recognition, voices and web search.",
                comment: "Settings: the page subtitle's ⓘ text."
            )
        case .tools:
            return String(
                localized: "What your Elfs can do beyond the model: act on your screen, search the web, and use the web and your folders. Whatever you pick, the pages they open are fetched by this Mac.",
                comment: "Settings: the page subtitle's ⓘ text."
            )
        case .kits:
            return String(
                localized: "Packaged commands every Elf can run on its own, like loading the extension into Chrome. A kit that doesn't come with elfhub is checked before its first use.",
                comment: "Settings: the page subtitle's ⓘ text."
            )
        case .general, .usageAndLimits, .controls, .privacy:
            return nil
        }
    }
}

// MARK: - Category Page

/// One settings category in the fixed reading column: section headings and
/// plain rows divided by hairlines (`SettingsListComponents.swift`), no boxes.
struct SettingsCategoryPage: View {
    @ObservedObject var companionManager: CompanionManager
    let settingsCategory: SettingsCategory

    var body: some View {
        MainAppPage(
            title: settingsCategory.displayTitle,
            subtitle: settingsCategory.subtitle,
            subtitleInfo: settingsCategory.subtitleInfo
        ) {
            switch settingsCategory {
            case .general:
                GeneralSettingsContent(companionManager: companionManager)
            case .models:
                ModelsSettingsContent(companionManager: companionManager)
            case .providersAndKeys:
                ProvidersAndKeysSettingsContent(companionManager: companionManager)
            case .usageAndLimits:
                UsageAndLimitsSettingsContent(companionManager: companionManager)
            case .tools:
                ToolsAndCapabilitiesSettingsContent(companionManager: companionManager)
            case .kits:
                KitsSettingsContent(companionManager: companionManager)
            case .controls:
                ControlsSettingsContent(companionManager: companionManager)
            case .privacy:
                PrivacySettingsContent(companionManager: companionManager)
            }
        }
        // Shared rows (also used in onboarding and the menu bar panel) take
        // the list look only here.
        .environment(\.usesSettingsListStyle, true)
        // A fresh page per category, so each one starts at the top.
        .id(settingsCategory)
    }
}

// MARK: - General

private struct GeneralSettingsContent: View {
    @ObservedObject var companionManager: CompanionManager
    @State private var isConfirmingRedoOnboarding = false

    var body: some View {
        SettingsSection(title: String(localized: "General", comment: "Settings: section title.")) {
            AppLanguageSettingsRow(companionManager: companionManager)
            SettingsRowDivider()
            LaunchAtLoginToggleRow()
            SettingsRowDivider()
            SoundCuesToggleRow()
            SettingsRowDivider()
            ErrorReportSettingsRow()

            // Walking through elfhub again is occasional, so it starts closed.
            SettingsRowDivider()
            SettingsMoreDisclosure {
                SettingsRowDivider()
                SettingsLabeledRow(
                    title: String(localized: "Tour", comment: "Settings: row title."),
                    detail: String(
                        localized: "Four short live demos with your own models. Uses a few tokens.",
                        comment: "Settings: detail of “Tour”."
                    )
                ) {
                    GuidedTourSettingsButtons(
                        companionManager: companionManager,
                        guidedTutorialController: companionManager.guidedTutorialController
                    )
                }
                SettingsRowDivider()
                SettingsLabeledRow(
                    title: String(localized: "Onboarding", comment: "Settings: row title."),
                    detail: String(
                        localized: "Go through every setup screen again, filled in with your settings.",
                        comment: "Settings: detail of “Onboarding”."
                    ),
                    info: String(
                        localized: "Go through every setup screen a new user sees, from the welcome, filled in with your current settings. Nothing is reset.",
                        comment: "Settings: info of “Onboarding”."
                    )
                ) {
                    Button("Redo onboarding…") { isConfirmingRedoOnboarding = true }
                        .pointerCursor()
                }
            }
        }
        .confirmationDialog("Redo onboarding?", isPresented: $isConfirmingRedoOnboarding, titleVisibility: .visible) {
            Button("Redo onboarding") { companionManager.redoOnboarding() }
        } message: {
            Text("elfhub shows setup from the first screen until you press Finish. Your Elfs, models, voices, chats and settings stay as they are, and each screen opens with them filled in.")
        }

        SettingsSection(title: String(localized: "Updates", comment: "Settings: section title.")) {
            AppUpdatesSettingsSection(appUpdateController: companionManager.appUpdateController)
            if let whatsNewReleaseToReopen = companionManager.whatsNewReleaseToReopen {
                SettingsRowDivider()
                SettingsLabeledRow(
                    title: String(
                        localized: "What's new in \(whatsNewReleaseToReopen.version)",
                        comment: "Settings › General: row title; a version such as 0.3.0."
                    ),
                    detail: String(
                        localized: "A short walk through this release, with ways to try each part.",
                        comment: "Settings: detail of “What's new in …”."
                    )
                ) {
                    Button("Show") { companionManager.reopenWhatsNew() }
                        .pointerCursor()
                }
            }
        }
    }
}

// MARK: - Usage and limits

/// What each provider cost and the monthly spend limits (`UsageAndLimitsViews.swift`). A "Raise limit" button
/// elsewhere opens a limit's editor here through `requestedSpendLimitScopeToEdit`.
private struct UsageAndLimitsSettingsContent: View {
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        UsageAndLimitsPage(requestedSpendLimitScopeToEdit: $companionManager.requestedSpendLimitScopeToEdit)
    }
}

// MARK: - Tools and capabilities

/// What Elfs can do beyond the model: act on the screen (computer use) with
/// its consent gate and limits, search the web, and what they reach.
private struct ToolsAndCapabilitiesSettingsContent: View {
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        SettingsSection(
            title: String(localized: "Acting on your screen", comment: "Settings: section title."),
            caption: String(
                localized: "Your Elfs work in your apps step by step. Esc stops them at once.",
                comment: "Settings: caption of “Acting on your screen”."
            ),
            info: String(
                localized: "Your Elfs can work in your apps step by step, showing where they'll act first. Press Esc, or touch the mouse or keyboard, to stop at once.",
                comment: "Settings: info of “Acting on your screen”."
            )
        ) {
            ScreenActionModeControls(
                coordinator: companionManager.screenActionCoordinator,
                isAccessibilityGranted: companionManager.hasAccessibilityPermission
            )
            SettingsRowDivider()
            ScreenAgentModelSettingsRow(providerConfigurationStore: companionManager.providerConfigurationStore)
            SettingsRowDivider()
            SpokenStopSettingsRow()
            SettingsRowDivider()
            BrowserExtensionSettingsRow()

            // Only shown while a step waits for a yes.
            ScreenActionConsentCard(
                coordinator: companionManager.screenActionCoordinator,
                elfName: companionManager.elfManager.mainElf.configuration.identity.name
            )
            .padding(.top, 8)

            // Rarely changed, and none of them can show a warning or a setup step.
            SettingsRowDivider()
            SettingsMoreDisclosure {
                SettingsRowDivider()
                ComputerUseStepLimitSettingsRow()
                SettingsRowDivider()
                SpeakUpdatesWhileActingSettingsRow()
                SettingsRowDivider()
                ShowMarksWhileActingSettingsRow()
                SettingsRowDivider()
                RunTraceRecordingSettingsRow()
            }
        }

        SettingsSection(
            title: String(localized: "Web search", comment: "Settings: section title."),
            caption: String(
                localized: "How Elfs with the web on find pages. The service gets only the search words.",
                comment: "Settings: caption of “Web search”."
            )
        ) {
            WebSearchSettingsCard()
        }

        SettingsSection(
            title: String(localized: "Your Mac's data", comment: "Settings: section title."),
            caption: String(
                localized: "Off until you switch them on. Changes ask first; Messages is read only.",
                comment: "Settings: caption of “Your Mac's data”."
            )
        ) {
            MacDataSettingsSection(macDataServices: companionManager.macDataServices)
        }

        SettingsSection(
            title: String(localized: "Connectors", comment: "Settings: section title."),
            caption: String(
                localized: "Servers that give Elfs extra tools. Every call asks you first.",
                comment: "Settings: caption of “Connectors”."
            )
        ) {
            ConnectorSettingsSection(connectorServices: companionManager.connectorServices)
        }

        SettingsSection(title: String(localized: "What your Elfs reach", comment: "Settings: section title.")) {
            ElfsReachSettingsSection()
        }
    }
}

// MARK: - Controls

/// How you talk to elfhub, and how replies and background work report back.
private struct ControlsSettingsContent: View {
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        SettingsSection(title: String(localized: "Talking to elfhub", comment: "Settings: section title.")) {
            InputModePicker(companionManager: companionManager)
            SettingsRowDivider()
            PushToTalkShortcutPicker(companionManager: companionManager)
            SettingsRowDivider()
            EscapeShortcutInfoRow()
        }

        // Only with voice input: text-only mode removes the key tap.
        if companionManager.interactionInputMode.isVoiceInputEnabled {
            SettingsSection(title: String(localized: "Dictate into any app", comment: "Settings: section title.")) {
                DictationSettingsRows(
                    companionManager: companionManager,
                    focusedFieldDictationController: companionManager.focusedFieldDictationController
                )
            }
        }

        SettingsSection(title: String(localized: "Replies and background work", comment: "Settings: section title.")) {
            LiveCaptionsSettingsRow()
            SettingsRowDivider()
            SettingsToggleRow(
                iconName: "checklist",
                title: String(localized: "Say when background work is done", comment: "Settings: row title."),
                detail: companionManager.speaksTaskReports
                    ? String(
                        localized: "Your Elf says when a task finishes or needs an answer.",
                        comment: "Settings: detail of “Say when background work is done” when on."
                    )
                    : String(
                        localized: "A sound and a note in the chat, mentioned in your next reply.",
                        comment: "Settings: detail of “Say when background work is done” when off."
                    ),
                info: String(
                    localized: "When the Elf you're talking to finishes a task (or has a question) and you're not busy, it says so. Another Elf's report waits in its own conversation, with a badge and a notification. Off: a sound and a note in the chat, and it's mentioned in the next reply.",
                    comment: "Settings: info of “Say when background work is done”."
                ),
                isOn: Binding(
                    get: { companionManager.speaksTaskReports },
                    set: { companionManager.speaksTaskReports = $0 }
                )
            )
        }
    }
}

// MARK: - Privacy and permissions

private struct PrivacySettingsContent: View {
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        SettingsSection(title: String(localized: "Permissions", comment: "Settings: section title.")) {
            PermissionGroupView(companionManager: companionManager)
        }

        SettingsSection(title: String(localized: "Chats", comment: "Settings: section title.")) {
            ChatHistorySettingsSection(
                chatConversationStore: companionManager.chatConversationStore,
                textChatViewModel: companionManager.textChatViewModel,
                onDeleteAllChats: { await companionManager.textChatViewModel.clearEveryElfsHistory() }
            )
            SettingsRowDivider()
            MainElfMemorySettingsRow(chatConversationStore: companionManager.chatConversationStore)
        }

        SettingsSection(title: String(localized: "Screenshots", comment: "Settings: section title.")) {
            PersonalNumberMaskingSettingsSection()
            SettingsRowDivider()
            PrivateWebsiteListEditor(
                privateWebsiteList: PrivateWebsiteList.shared,
                hasAccessibilityPermission: companionManager.hasAccessibilityPermission
            )
            SettingsRowDivider()
            ScreenCaptureBlocklistEditor(screenCapturePrivacyBlocklist: ScreenCapturePrivacyBlocklist.shared)
        }

        SettingsSection(title: String(localized: "Acting in apps", comment: "Settings: section title.")) {
            AppAccessLevelEditor(appAccessLevelStore: AppAccessLevelStore.shared)
        }

        SettingsSection(title: String(localized: "Action log", comment: "Settings: section title.")) {
            ComputerUseAuditLogSettingsSection(computerUseAuditLog: ComputerUseAuditLog.shared)
        }

        SettingsSection(title: String(localized: "Run traces", comment: "Settings: section title.")) {
            RunTraceStorageSettingsSection(runTraceStore: ComputerUseRunTraceStore.shared)
        }
    }
}

// MARK: - Updates

/// Sparkle's settings for the published app, plus the app's version and when
/// it last checked. Xcode and contributor builds never update themselves.
private struct AppUpdatesSettingsSection: View {
    @ObservedObject var appUpdateController: AppUpdateController

    private var versionText: String {
        let unknownVersionText = String(localized: "unknown", comment: "Settings › General: version or build number that can't be read.")
        let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? unknownVersionText
        let buildNumber = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? unknownVersionText
        return String(
            localized: "elfhub v\(shortVersion) (build \(buildNumber))",
            comment: "Settings › General: the app's version and build number."
        )
    }

    private var lastCheckedText: String? {
        guard appUpdateController.isUpdatingAvailable else { return nil }
        guard let lastUpdateCheckDate = appUpdateController.lastUpdateCheckDate else {
            return String(localized: "Not checked yet", comment: "Settings › General: no update check has run yet.")
        }
        return String(
            localized: "Last checked \(lastUpdateCheckDate.formatted(.relative(presentation: .named)))",
            comment: "Settings › General: when updates were last checked, relative."
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if appUpdateController.isUpdatingAvailable {
                SettingsToggleRow(
                    iconName: "arrow.triangle.2.circlepath",
                    title: String(localized: "Check for updates automatically", comment: "Settings: row title."),
                    detail: String(
                        localized: "Once a day, elfhub asks GitHub for a newer version.",
                        comment: "Settings: detail of “Check for updates automatically”."
                    ),
                    info: String(
                        localized: "Once a day, elfhub asks GitHub whether a newer version exists. Only the app's version is sent.",
                        comment: "Settings: info of “Check for updates automatically”."
                    ),
                    isOn: Binding(
                        get: { appUpdateController.automaticallyChecksForUpdates },
                        set: { appUpdateController.setAutomaticallyChecksForUpdates($0) }
                    )
                )
                SettingsRowDivider()
                SettingsToggleRow(
                    iconName: "arrow.down.circle",
                    title: String(localized: "Download and install updates automatically", comment: "Settings: row title."),
                    detail: appUpdateController.automaticallyDownloadsUpdates
                        ? String(
                            localized: "On: elfhub downloads and installs updates by itself.",
                            comment: "Settings: detail of “Download and install updates automatically” when on."
                        )
                        : String(
                            localized: "Off: elfhub shows what's new and installs only when you click Install.",
                            comment: "Settings: detail of “Download and install updates automatically” when off."
                        ),
                    info: String(
                        localized: "Off: elfhub shows what's new and installs only when you click Install. On: elfhub downloads and installs updates by itself.",
                        comment: "Settings: info of “Download and install updates automatically”."
                    ),
                    isOn: Binding(
                        get: { appUpdateController.automaticallyDownloadsUpdates },
                        set: { appUpdateController.setAutomaticallyDownloadsUpdates($0) }
                    )
                )
                SettingsRowDivider()
                SettingsLabeledRow(title: versionText, detail: lastCheckedText) {
                    Button("Check for updates…") { appUpdateController.checkForUpdates() }
                        .disabled(!appUpdateController.canCheckForUpdates)
                        .pointerCursor(isEnabled: appUpdateController.canCheckForUpdates)
                }
            } else {
                SettingsLabeledRow(
                    title: String(localized: "Updates are off in development builds", comment: "Settings: row title."),
                    detail: String(
                        localized: "Only the app published on GitHub Releases updates itself. This is \(versionText).",
                        comment: "Settings: detail of “Updates are off in development builds”."
                    )
                ) {
                    EmptyView()
                }
            }
        }
        .onAppear { appUpdateController.refreshUpdaterSettings() }
    }
}

// MARK: - Chat History Settings

/// Where chats are kept and how to remove them.
struct ChatHistorySettingsSection: View {
    @ObservedObject var chatConversationStore: ChatConversationStore
    /// Watched for a turn under way, which keeps Delete all disabled.
    @ObservedObject var textChatViewModel: TextChatViewModel
    /// Goes through the chat, so every Elf's history and the lessons it holds
    /// go (`TextChatViewModel.clearEveryElfsHistory`; refused while a turn is under way).
    /// True when every stream was emptied; false when it was refused or something couldn't be removed.
    let onDeleteAllChats: () async -> Bool
    @AppStorage(SummarizeEarlierConversationSettings.defaultsKey) private var summarizesEarlierConversation = true
    @State private var isConfirmingDeleteAll = false
    /// What the last Delete all chats did, shown under its button when it didn't clear everything.
    @State private var deleteAllChatsProblem: String?

    /// Delete all waits for a turn under way to end, so none of the turn's writes lands after it.
    static func mayDeleteAllChats(isAnyTurnUnderWay: Bool) -> Bool {
        !isAnyTurnUnderWay
    }
    @State private var isConfirmingDeleteScreenshots = false
    /// Measured on appear and a moment after the chats change, not in
    /// `body`: it walks every saved screenshot, and the store changes with
    /// every streamed word of a reply.
    @State private var screenshotStorageSizeInBytes: Int64 = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsToggleRow(
                iconName: "internaldrive",
                title: String(localized: "Save chats on this Mac", comment: "Settings: row title."),
                detail: String(
                    localized: "Saved only on this Mac, in your Library folder — never on a server.",
                    comment: "Settings: detail of “Save chats on this Mac”."
                ),
                info: String(
                    localized: "Typed and spoken questions and their replies are stored only in your Library folder — never on a server. Each Elf's conversation is one file there, with its attachments and lessons. Off: nothing is written to disk, and conversations stay in memory only until you quit. Delete all chats clears every Elf's conversation.",
                    comment: "Settings: info of “Save chats on this Mac”."
                ),
                isOn: Binding(
                    get: { chatConversationStore.isSavingChatsEnabled },
                    set: { chatConversationStore.setSavingChatsEnabled($0) }
                )
            )
            SettingsRowDivider()
            SettingsToggleRow(
                iconName: "photo.on.rectangle",
                title: String(localized: "Save screenshots with chats", comment: "Settings: row title."),
                detail: String(
                    localized: "Keeps each question's screenshot in the chat. Privacy-blocklist apps are never captured.",
                    comment: "Settings: detail of “Save screenshots with chats”."
                ),
                info: String(
                    localized: "Keeps the screenshot each question sent to the model and shows it in the chat. Screenshots can contain anything on your screen; apps on the privacy blocklist are never captured.",
                    comment: "Settings: info of “Save screenshots with chats”."
                ),
                isOn: Binding(
                    get: { chatConversationStore.isSavingScreenshotsEnabled },
                    set: { chatConversationStore.setSavingScreenshotsEnabled($0) }
                )
            )
            .disabled(!chatConversationStore.isSavingChatsEnabled)
            .opacity(chatConversationStore.isSavingChatsEnabled ? 1 : 0.5)
            SettingsRowDivider()
            SettingsToggleRow(
                iconName: "graduationcap",
                title: String(localized: "Keep drawn answers as lessons", comment: "Settings: row title."),
                detail: String(
                    localized: "Keeps each reply that drew on screen, to replay or build on later.",
                    comment: "Settings: detail of “Keep drawn answers as lessons”."
                ),
                info: String(
                    localized: "When a reply that drew on your screen finishes speaking, its screenshot, marks and voice are kept as a lesson, only on this Mac — with your chats, or until elfhub quits when chats aren't saved. Ask to see one again and it replays as it was; for a similar question your Elf can build on it. Your Elf sees only the lessons' titles until it uses one. Past 200 MB or 100 lessons the oldest unpinned lessons are removed; pinned ones never are. Off: only “Keep as lesson” under a reply keeps one.",
                    comment: "Settings: info of “Keep drawn answers as lessons”."
                ),
                isOn: Binding(
                    get: { chatConversationStore.isKeepingDrawnAnswersAsLessonsEnabled },
                    set: { chatConversationStore.setKeepingDrawnAnswersAsLessonsEnabled($0) }
                )
            )
            SettingsRowDivider()
            SettingsToggleRow(
                iconName: "text.append",
                title: String(localized: "Summarize earlier conversation", comment: "Settings: row title."),
                detail: summarizesEarlierConversation
                    ? String(
                        localized: "Sends older turns to your language model to keep a short summary.",
                        comment: "Settings: detail of “Summarize earlier conversation” when on."
                    )
                    : String(
                        localized: "Older turns aren't summarized. Your Elf can still look them up.",
                        comment: "Settings: detail of “Summarize earlier conversation” when off."
                    ),
                info: String(
                    localized: "When turns fall out of what your Elf sees each time, they're sent with the current summary to your language model, which rewrites the summary (at most 4,000 characters, kept only on this Mac). Your Elf reads it at the start of every turn. A turn that read a page, a file or the screen goes as your question only. Off: nothing is sent, and your Elf can still look up exact old turns.",
                    comment: "Settings: info of “Summarize earlier conversation”."
                ),
                isOn: $summarizesEarlierConversation
            )

            // Neutral actions and facts on the left; the destructive button
            // on its own at the right edge, red, so it's never clicked by
            // mistake for the button beside it.
            if screenshotStorageSizeInBytes > 0 {
                SettingsRowDivider()
                HStack(spacing: 10) {
                    Text("Screenshots use \(ByteCountFormatter.string(fromByteCount: screenshotStorageSizeInBytes, countStyle: .file))")
                        .font(DS.Typography.interface(size: 12))
                        .foregroundColor(DS.Colors.textSecondary)
                    Spacer()
                    Button("Delete saved screenshots…") { isConfirmingDeleteScreenshots = true }
                        .dsDestructiveSecondaryButtonStyle()
                }
                .padding(.vertical, 10)
            }

            SettingsRowDivider()
            HStack(spacing: 10) {
                Button("Show in Finder") { chatConversationStore.revealStorageFolderInFinder() }
                    .pointerCursor()
                Spacer()
                Button("Delete all chats…") {
                    deleteAllChatsProblem = nil
                    isConfirmingDeleteAll = true
                }
                    .dsDestructiveSecondaryButtonStyle()
                    .disabled(!Self.mayDeleteAllChats(isAnyTurnUnderWay: textChatViewModel.isAnyTurnUnderWay))
                    .help(Self.mayDeleteAllChats(isAnyTurnUnderWay: textChatViewModel.isAnyTurnUnderWay)
                        ? ""
                        : String(
                            localized: "Available once the reply under way has finished.",
                            comment: "Settings › Chats: tooltip of the disabled Delete all chats button while an Elf is answering."
                        ))
            }
            .padding(.vertical, 10)
            if let deleteAllChatsProblem {
                Text(deleteAllChatsProblem)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.destructiveText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.bottom, 10)
            }
        }
        .onAppear { screenshotStorageSizeInBytes = chatConversationStore.screenshotStorageSizeInBytes() }
        .onReceive(chatConversationStore.objectWillChange.debounce(for: .seconds(1), scheduler: RunLoop.main)) { _ in
            screenshotStorageSizeInBytes = chatConversationStore.screenshotStorageSizeInBytes()
        }
        .confirmationDialog(
            "Delete all saved chats?",
            isPresented: $isConfirmingDeleteAll,
            titleVisibility: .visible
        ) {
            Button("Delete all chats", role: .destructive) {
                Task {
                    let everythingWasDeleted = await onDeleteAllChats()
                    deleteAllChatsProblem = everythingWasDeleted ? nil : String(
                        localized: "Not everything was deleted. Try again once any reply has finished.",
                        comment: "Settings › Chats: shown when Delete all chats was refused or couldn't remove everything."
                    )
                }
            }
            // A reply that started while this dialog was open: the button waits for it to end.
            .disabled(!Self.mayDeleteAllChats(isAnyTurnUnderWay: textChatViewModel.isAnyTurnUnderWay))
        } message: {
            Text("This removes every chat, saved screenshot and lesson from this Mac. It can't be undone.")
        }
        .confirmationDialog(
            "Delete saved screenshots?",
            isPresented: $isConfirmingDeleteScreenshots,
            titleVisibility: .visible
        ) {
            Button("Delete screenshots", role: .destructive) {
                chatConversationStore.deleteAllScreenshots()
            }
        } message: {
            Text("Your chats and their lessons stay; only the screenshots are removed from this Mac. It can't be undone.")
        }
    }
}

/// Settings › Privacy and permissions: the local log of actions elfhub took on screen.
struct ComputerUseAuditLogSettingsSection: View {
    @ObservedObject var computerUseAuditLog: ComputerUseAuditLog
    @State private var isConfirmingDeleteLog = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsToggleRow(
                iconName: "list.bullet.rectangle",
                title: String(localized: "Keep a log of actions", comment: "Settings: row title."),
                detail: String(
                    localized: "Records actions and blocked attempts, only on this Mac. Typed text is never written.",
                    comment: "Settings: detail of “Keep a log of actions”."
                ),
                info: String(
                    localized: "Records each click, keypress, scroll and dictation elfhub takes or is stopped from taking — the control it landed on, why it asked or didn't, and who approved it. Kept only on this Mac; typed and dictated text is never written to it.",
                    comment: "Settings: info of “Keep a log of actions”."
                ),
                isOn: Binding(
                    get: { computerUseAuditLog.isLoggingEnabled },
                    set: { computerUseAuditLog.setLoggingEnabled($0) }
                )
            )

            // The log publishes a new revision on every write or delete, so
            // this size is re-read whenever it changes.
            let logFileSizeInBytes = computerUseAuditLog.logFileSizeInBytes()
            SettingsRowDivider()
            HStack(spacing: 10) {
                Button("Show in Finder") { computerUseAuditLog.revealLogInFinder() }
                    .pointerCursor()
                Text(logFileSizeInBytes > 0
                     ? String(
                         localized: "Log uses \(ByteCountFormatter.string(fromByteCount: logFileSizeInBytes, countStyle: .file))",
                         comment: "Settings › Privacy: the action log's size on disk."
                     )
                     : ComputerUseAuditLog.noActionsLoggedText(isLoggingEnabled: computerUseAuditLog.isLoggingEnabled))
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                Spacer()
                Button("Delete log…") { isConfirmingDeleteLog = true }
                    .dsDestructiveSecondaryButtonStyle()
                    .disabled(logFileSizeInBytes == 0)
            }
            .padding(.vertical, 10)
        }
        .confirmationDialog(
            "Delete the action log?",
            isPresented: $isConfirmingDeleteLog,
            titleVisibility: .visible
        ) {
            Button("Delete log", role: .destructive) {
                computerUseAuditLog.deleteLog()
            }
        } message: {
            Text("This removes the record of actions elfhub took from this Mac. It can't be undone.")
        }
    }
}

/// Settings › Privacy and permissions: the screen agent runs kept for replay
/// (recorded only while "Record screen agent runs" is on).
struct RunTraceStorageSettingsSection: View {
    let runTraceStore: ComputerUseRunTraceStore
    @AppStorage(ComputerUseRunTraceSettings.recordsRunTracesKey) private var recordsRunTraces = false
    @State private var traceStorageSizeInBytes: Int64 = 0
    @State private var isConfirmingDeleteAllTraces = false
    @State private var isShowingReplays = false

    /// Adding up every screenshot's size reads the disk: off the main actor.
    private func refreshTraceStorageSize() {
        let runTraceStore = runTraceStore
        Task { @MainActor in
            traceStorageSizeInBytes = await Task.detached(priority: .utility) { runTraceStore.totalSizeInBytes() }.value
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Button("Replays…") { isShowingReplays = true }
                .dsSecondaryButtonStyle(size: .small)
                .disabled(traceStorageSizeInBytes == 0)
                .pointerCursor(isEnabled: traceStorageSizeInBytes > 0)
            Button("Show in Finder") { runTraceStore.revealInFinder() }
                .pointerCursor()
            Text(traceStorageSizeInBytes > 0
                 ? String(
                     localized: "Traces use \(ByteCountFormatter.string(fromByteCount: traceStorageSizeInBytes, countStyle: .file))",
                     comment: "Settings › Privacy: the run traces' size on disk."
                 )
                 : ComputerUseRunTraceSettings.noRunsRecordedText(isRecordingRuns: recordsRunTraces))
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
            Spacer()
            Button("Delete all traces…") { isConfirmingDeleteAllTraces = true }
                .dsDestructiveSecondaryButtonStyle()
                .pointerCursor()
                .disabled(traceStorageSizeInBytes == 0)
        }
        .padding(.vertical, 10)
        .onAppear { refreshTraceStorageSize() }
        // A trace finishing while Settings is open (or traces deleted)
        // updates the size, so "Delete all traces…" enables at once.
        .onReceive(NotificationCenter.default.publisher(for: ComputerUseRunTraceStore.tracesDidChangeNotification).receive(on: RunLoop.main)) { _ in
            refreshTraceStorageSize()
        }
        .sheet(isPresented: $isShowingReplays) {
            ComputerUseRunTraceListSheet(runTraceStore: runTraceStore)
        }
        .confirmationDialog(
            "Delete all run traces?",
            isPresented: $isConfirmingDeleteAllTraces,
            titleVisibility: .visible
        ) {
            Button("Delete all traces", role: .destructive) {
                let runTraceStore = runTraceStore
                // Deleting many screenshots can take a moment: off the main actor.
                Task { @MainActor in
                    await Task.detached(priority: .userInitiated) { runTraceStore.deleteAllTraces() }.value
                    refreshTraceStorageSize()
                }
            }
        } message: {
            Text("This removes every recorded run and its screenshots from this Mac. Your chats and action log stay. It can't be undone.")
        }
    }
}

// MARK: - Web search

/// How elfs search the web (Settings › Tools and capabilities): DuckDuckGo with no key by
/// default, the model's own search, Firecrawl, Brave, Tavily or Exa with
/// the user's key, their own SearXNG or Firecrawl server — or off.
private struct WebSearchSettingsCard: View {
    @State private var selectedPreset = WebSearchSettings.selectedPreset
    /// The key is a saved account (Settings › Providers and keys).
    @ObservedObject private var serviceAccountStore: ServiceAccountStore = .shared
    @State private var savedKeyRevision = 0
    @State private var searxngBaseURLDraft = WebSearchSettings.searxngBaseURL
    @State private var firecrawlBaseURLDraft = WebSearchSettings.firecrawlBaseURL

    private var isReady: Bool {
        _ = savedKeyRevision
        return WebSearchSettings.currentSetup().provider != nil
    }

    var body: some View {
        // The section above names it and says what the service gets.
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Search with")
                    .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: true))
                    .foregroundColor(SettingsRowMetrics.titleColor(usesSettingsListStyle: true))
                Spacer()
                Picker("", selection: Binding(
                    get: { selectedPreset },
                    set: { newPreset in
                        selectedPreset = newPreset
                        WebSearchSettings.selectedPreset = newPreset
                    }
                )) {
                    ForEach(WebSearchServicePreset.allCases) { preset in
                        Text(preset.displayName).tag(WebSearchServicePreset?.some(preset))
                    }
                    Divider()
                    Text("Off").tag(WebSearchServicePreset?.none)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .pointerCursor()
            }
            // One line for the chosen service; the full text sits behind the ⓘ.
            SettingsInfoLine(info: selectedPreset.flatMap { $0.explanation == $0.shortExplanation ? nil : $0.explanation }) {
                SettingsRowDetail(text: selectedPreset?.shortExplanation ?? String(
                    localized: "Elfs can't search. They can still open addresses you give them.",
                    comment: "Settings › Tools › Web search: detail when no search is chosen."
                ))
            }

            if selectedPreset == .firecrawl {
                DSLabelledField(label: String(localized: "Firecrawl address", comment: "Settings › Tools › Web search: field label.")) {
                    TextField("Firecrawl address", text: $firecrawlBaseURLDraft, prompt: DS.noFieldPrompt)
                        .dsFieldExample("https://firecrawl.example.com", isShown: firecrawlBaseURLDraft.isEmpty)
                        .dsFieldChrome()
                        .onChange(of: firecrawlBaseURLDraft) { _, newAddress in
                            WebSearchSettings.firecrawlBaseURL = newAddress
                            savedKeyRevision += 1
                        }
                }
            }
            if let selectedPreset, selectedPreset == .firecrawl || selectedPreset.needsKey(firecrawlBaseURL: URL(string: firecrawlBaseURLDraft)) {
                keyRow(for: selectedPreset)
            }
            if selectedPreset == .searxng {
                DSLabelledField(label: String(localized: "SearXNG address", comment: "Settings › Tools › Web search: field label.")) {
                    TextField("SearXNG address", text: $searxngBaseURLDraft, prompt: DS.noFieldPrompt)
                        .dsFieldExample("https://search.example.com", isShown: searxngBaseURLDraft.isEmpty)
                        .dsFieldChrome()
                        .onChange(of: searxngBaseURLDraft) { _, newAddress in WebSearchSettings.searxngBaseURL = newAddress }
                }
                Text("Its JSON output must be switched on (search.formats: json in its settings).")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
            }
            if selectedPreset != nil, selectedPreset != .modelsOwnSearch, !isReady {
                // SearXNG needs no key, only a working address.
                Label(
                    selectedPreset == .searxng
                        ? String(
                            localized: "Add your SearXNG server's address to use it.",
                            comment: "Settings › Tools › Web search: SearXNG chosen without an address."
                        )
                        : String(
                            localized: "Add a key to use this service.",
                            comment: "Settings › Tools › Web search: service chosen without a key."
                        ),
                    systemImage: "exclamationmark.circle"
                )
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.warning)
            }
        }
        .padding(.vertical, 10)
    }

    /// The key from the service's account (or, for a self-hosted
    /// Firecrawl, the account for its address).
    @ViewBuilder
    private func keyRow(for preset: WebSearchServicePreset) -> some View {
        if let accountKind = ServiceAccountSlot.webSearch(preset).currentKind {
            AccountKeyPicker(
                kind: accountKind,
                chosenAccountIdentifier: serviceAccountStore.chosenAccountIdentifier(for: .webSearch(preset)),
                isKeyOptional: !preset.needsKey(firecrawlBaseURL: URL(string: firecrawlBaseURLDraft)),
                onChooseAccount: { chosenAccountIdentifier in
                    serviceAccountStore.chooseAccount(chosenAccountIdentifier, for: .webSearch(preset))
                    savedKeyRevision += 1
                }
            )
        }
    }
}

// MARK: - What elfs reach

/// Settings › Tools and capabilities: what leaves this Mac when elfs work — plain words, so nobody is
/// surprised that an elf on a web task contacts the web.
private struct ElfsReachSettingsSection: View {
    var body: some View {
        SettingsInfoLine(info: Self.webReachExplanation + "\n\n" + Self.folderReachExplanation) {
            VStack(alignment: .leading, spacing: 3) {
                SettingsRowDetail(text: String(
                    localized: "Search words go to the search above; this Mac fetches the pages.",
                    comment: "Settings › Tools: row detail."
                ))
                SettingsRowDetail(text: String(
                    localized: "Only folders you grant; what Elfs read goes to your language model.",
                    comment: "Settings › Tools: row detail."
                ))
            }
        }
        .padding(.vertical, 6)
    }

    /// The two paragraphs that used to be shown in full, word for word.
    private static let webReachExplanation = String(
        localized: "Elfs with the web switched on (every Elf you make, your main Elf included; imported Elfs start with it off) use it only in background tasks: they send their search words to the web search you picked above (DuckDuckGo unless you change it; with “the model's own search”, to your model's company inside the model call), and open web pages they were led to — search results and their links, or addresses you give them. Pages are fetched by this app straight from those sites over https, never through an elfhub server, and addresses on your own Mac or home network are refused.",
        comment: "Settings › Tools: ⓘ text about what Elfs reach on the web."
    )

    private static let folderReachExplanation = String(
        localized: "Elfs read and change only folders you grant them in their profile (read only unless you allow changes), and every change they make is kept so you can undo it. What they read goes to your language model like the rest of the conversation.",
        comment: "Settings › Tools: ⓘ text about which folders Elfs reach."
    )
}

/// Settings › Privacy and permissions: black out personal numbers in screenshots and attached files (on by default).
struct PersonalNumberMaskingSettingsSection: View {
    @AppStorage(ScreenshotSensitiveContentMasker.isEnabledKey) private var hidesPersonalNumbersInScreenshots = true

    var body: some View {
        SettingsToggleRow(
            iconName: "rectangle.fill.badge.minus",
            title: String(localized: "Hide personal numbers in screenshots and files", comment: "Settings: row title."),
            detail: String(
                localized: "Blacked out on this Mac before screenshots and attached files reach your model.",
                comment: "Settings: detail of “Hide personal numbers in screenshots and files”."
            ),
            info: String(
                localized: "Before a screenshot or an attached file leaves your Mac, card numbers, social security and social insurance numbers, health card numbers and anything labelled as a patient ID, medical record number or date of birth are blacked out (in a document, hidden in its text). The text is read on this Mac.",
                comment: "Settings: info of “Hide personal numbers in screenshots and files”."
            ),
            isOn: $hidesPersonalNumbersInScreenshots
        )
    }
}

/// Settings › Tools and capabilities: saying "stop" while elfhub acts, without push-to-talk.
struct SpokenStopSettingsRow: View {
    @AppStorage(SpokenStopListener.isEnabledKey) private var listensForSpokenStopWhileActing = false
    /// Why it can't listen on this Mac, shown under the switch while it's on.
    @State private var unavailableReason: String?

    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    /// The words named here are the ones the listener matches, in English, passed into the translated text.
    private let primaryStopWord = SpokenStopCommand.primaryStopWord
    private let stopWordsAsShown = SpokenStopCommand.stopWordsAndPhrasesAsShownInQuotes

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsToggleRow(
                iconName: "hand.raised",
                title: String(
                    localized: "Listen for “\(primaryStopWord)” while acting",
                    comment: "Settings: row title. The argument is the English word the app listens for (“stop”): it is matched in English, so it is filled in by the app and never translated."
                ),
                detail: String(
                    localized: "Say “\(primaryStopWord)” instead of pressing Esc. Heard and recognized on this Mac only.",
                    comment: "Settings: detail of the spoken-stop row. The argument is the English word the app listens for (“stop”): it is matched in English, so it is filled in by the app and never translated."
                ),
                info: String(
                    localized: "While elfhub works on your screen step by step, you can say any of these English words instead of pressing Esc: \(stopWordsAsShown). The microphone is on only during those runs, and what it hears is recognized on this Mac and never sent anywhere. Bluetooth headsets may switch to their call microphone meanwhile.",
                    comment: "Settings: info of the spoken-stop row. The argument is the list of English words the app listens for (“stop”, “cancel”, …): they are matched in English, so the app fills them in and they are never translated."
                ),
                isOn: Binding(
                    get: { listensForSpokenStopWhileActing },
                    set: { isOn in
                        listensForSpokenStopWhileActing = isOn
                        guard isOn else { return }
                        Task { @MainActor in
                            _ = await SpokenStopListener.requestSpeechRecognitionPermission()
                            unavailableReason = SpokenStopListener.unavailableReason
                        }
                    }
                )
            )
            if listensForSpokenStopWhileActing, let unavailableReason {
                Text(unavailableReason)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, usesSettingsListStyle ? 0 : 24)
                    .padding(.bottom, usesSettingsListStyle ? 10 : 0)
            }
        }
        .onAppear { unavailableReason = SpokenStopListener.unavailableReason }
    }
}

/// Settings › Tools and capabilities: whether the Elf speaks updates while it works on the screen (on by default).
struct SpeakUpdatesWhileActingSettingsRow: View {
    @AppStorage(ComputerUseFeedbackSettings.speaksUpdatesWhileActingKey) private var speaksUpdatesWhileActing = true

    var body: some View {
        SettingsToggleRow(
            iconName: "speaker.wave.2",
            title: String(localized: "Speak updates while acting", comment: "Settings: row title."),
            detail: speaksUpdatesWhileActing
                ? String(
                    localized: "The Elf says what it's doing as it works.",
                    comment: "Settings: detail of “Speak updates while acting” when on."
                )
                : String(
                    localized: "The Elf works quietly and says only how it went at the end.",
                    comment: "Settings: detail of “Speak updates while acting” when off."
                ),
            info: String(
                localized: "Off: the Elf works quietly and only says how it went at the end. Approval requests still appear on screen, with a chime when sound cues are on.",
                comment: "Settings: info of “Speak updates while acting”."
            ),
            isOn: $speaksUpdatesWhileActing
        )
    }
}

/// Settings › Tools and capabilities: whether the pointer and marks are drawn while the Elf works on the screen (on by default).
struct ShowMarksWhileActingSettingsRow: View {
    @AppStorage(ComputerUseFeedbackSettings.showsMarksWhileActingKey) private var showsMarksWhileActing = true

    var body: some View {
        SettingsToggleRow(
            iconName: "cursorarrow.rays",
            title: String(localized: "Show pointer and marks while acting", comment: "Settings: row title."),
            detail: showsMarksWhileActing
                ? String(
                    localized: "The Elf points before each step and draws on the result.",
                    comment: "Settings: detail of “Show pointer and marks while acting” when on."
                )
                : String(
                    localized: "No pointer or drawing. The status pill and approval cards still show.",
                    comment: "Settings: detail of “Show pointer and marks while acting” when off."
                ),
            info: String(
                localized: "Off: no pointer before each step and no drawing on the result. The status pill and approval cards still show.",
                comment: "Settings: info of “Show pointer and marks while acting”."
            ),
            isOn: $showsMarksWhileActing
        )
    }
}

/// Settings › Tools and capabilities: keeping screen agent runs for replay (off by default).
struct RunTraceRecordingSettingsRow: View {
    @AppStorage(ComputerUseRunTraceSettings.recordsRunTracesKey) private var recordsRunTraces = false

    var body: some View {
        SettingsToggleRow(
            iconName: "film.stack",
            title: String(localized: "Record screen agent runs", comment: "Settings: row title."),
            detail: String(
                localized: "Saves every step with before and after screenshots, on this Mac only.",
                comment: "Settings: detail of “Record screen agent runs”."
            ),
            info: String(
                localized: "Saves every step with a screenshot before and after it, on this Mac only, so you can replay the run.",
                comment: "Settings: info of “Record screen agent runs”."
            ),
            isOn: $recordsRunTraces
        )
    }
}

// MARK: - Steps per task

/// "Steps per task": how long one run on the screen may go.
/// 15 by default; more for long work. Time scales with it, and waiting for
/// something to load or finish doesn't use steps.
struct ComputerUseStepLimitSettingsRow: View {
    @AppStorage(ComputerUseRunLimits.maximumStepsKey) private var maximumSteps = ComputerUseRunLimits.defaultMaximumSteps

    private var limits: ComputerUseRunLimits { ComputerUseRunLimits(maximumSteps: maximumSteps) }

    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    var body: some View {
        VStack(alignment: .leading, spacing: usesSettingsListStyle ? 3 : 4) {
            HStack {
                HStack(spacing: 8) {
                    SettingsRowIcon(systemName: "list.number")
                    Text("Steps per task")
                        .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: usesSettingsListStyle))
                        .foregroundColor(SettingsRowMetrics.titleColor(usesSettingsListStyle: usesSettingsListStyle))
                }
                Spacer()
                Picker("", selection: Binding(
                    get: { limits.maximumSteps },
                    set: { maximumSteps = $0 }
                )) {
                    ForEach(ComputerUseRunLimits.stepChoices, id: \.self) { stepChoice in
                        Text(stepChoice == ComputerUseRunLimits.defaultMaximumSteps
                             ? String(localized: "\(stepChoice) (default)", comment: "Settings › Tools: the default steps-per-task choice.")
                             : "\(stepChoice)")
                            .tag(stepChoice)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .pointerCursor()
            }
            SettingsInfoLine(info: String(
                localized: "Up to \(limits.maximumSteps) steps and \(limits.activeDurationDescription) of work on the screen per request, shared by every part an Elf hands over, plus up to \(Int(ComputerUseRunLimits.maximumTotalWaitInSeconds / 60)) minutes of waiting for things to load or finish (waiting uses no steps, and the model's thinking isn't counted). Press Esc to stop at any time. More steps can mean more model usage.",
                comment: "Settings › Tools: ⓘ text about steps per task."
            )) {
                SettingsRowDetail(text: String(
                    localized: "Up to \(limits.maximumSteps) steps and \(limits.activeDurationDescription) of work per request.",
                    comment: "Settings › Tools: row detail."
                ))
            }
            .padding(.leading, usesSettingsListStyle ? 0 : 24)
        }
        .padding(.vertical, SettingsRowMetrics.verticalPadding(usesSettingsListStyle: usesSettingsListStyle))
    }
}

/// "Model for screen work": which model the screen agent uses. Nothing
/// chosen means the Elf's own model; only models that see images and call
/// tools are offered.
struct ScreenAgentModelSettingsRow: View {
    @ObservedObject var providerConfigurationStore: ProviderConfigurationStore

    @State private var chosenConfigurationIdentifier = ScreenAgentSettings.chosenConfigurationIdentifier()
    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    private var modelsThatCanAct: [ProviderConfiguration] {
        providerConfigurationStore.configurations.filter(ScreenAgentSettings.canActOnScreen)
    }

    // A remembered model that was removed, or can no longer act, isn't
    // used (the Elf's own model is), so it shows as the default.
    private var chosenModelThatCanAct: ProviderConfiguration? {
        guard let chosenConfigurationIdentifier else { return nil }
        return modelsThatCanAct.first { $0.id == chosenConfigurationIdentifier }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: usesSettingsListStyle ? 3 : 4) {
            HStack {
                HStack(spacing: 8) {
                    SettingsRowIcon(systemName: "cursorarrow.click.2")
                    Text("Model for screen work")
                        .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: usesSettingsListStyle))
                        .foregroundColor(SettingsRowMetrics.titleColor(usesSettingsListStyle: usesSettingsListStyle))
                }
                Spacer()
                Picker("", selection: Binding(
                    get: { chosenModelThatCanAct?.id },
                    set: { newChosenConfigurationIdentifier in
                        chosenConfigurationIdentifier = newChosenConfigurationIdentifier
                        ScreenAgentSettings.setChosenConfigurationIdentifier(newChosenConfigurationIdentifier)
                    }
                )) {
                    Text("Same as the Elf (default)").tag(UUID?.none)
                    ForEach(modelsThatCanAct) { modelConfiguration in
                        Text(modelConfiguration.displayName).tag(UUID?.some(modelConfiguration.id))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .pointerCursor()
            }
            let settingsDetail = ScreenAgentSettings.settingsDetail(
                mainConfiguration: providerConfigurationStore.activeConfiguration,
                chosenConfiguration: chosenModelThatCanAct,
                modelsThatCanAct: modelsThatCanAct
            )
            if settingsDetail == ScreenAgentSettings.screenAgentExplanationDetail {
                SettingsInfoLine(info: ScreenAgentSettings.screenAgentExplanationDetail) {
                    SettingsRowDetail(text: ScreenAgentSettings.screenAgentShortExplanationDetail)
                }
                .padding(.leading, usesSettingsListStyle ? 0 : 24)
            } else {
                // A warning: shown in full, with nothing behind an ⓘ.
                Text(settingsDetail)
                    .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: usesSettingsListStyle))
                    .foregroundColor(SettingsRowMetrics.detailColor(usesSettingsListStyle: usesSettingsListStyle))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, usesSettingsListStyle ? 0 : 24)
            }
        }
        .padding(.vertical, SettingsRowMetrics.verticalPadding(usesSettingsListStyle: usesSettingsListStyle))
    }
}

/// "Offer to report problems": on by default. When an unexpected error
/// happens, a window offers a redacted GitHub issue to read, edit and open.
struct ErrorReportSettingsRow: View {
    @AppStorage(ErrorReportSettings.offersReportsKey) private var offersErrorReports = true

    var body: some View {
        SettingsToggleRow(
            iconName: "ladybug",
            title: String(localized: "Offer to report problems", comment: "Settings: row title."),
            detail: String(
                localized: "Offers a GitHub issue you edit first; nothing is sent unless you submit it.",
                comment: "Settings: detail of “Offer to report problems”."
            ),
            info: String(
                localized: "When something unexpected goes wrong, elfhub offers to open a GitHub issue about it. You read and edit it first, with keys and personal details taken out, and nothing is sent unless you submit it on GitHub.",
                comment: "Settings: info of “Offer to report problems”."
            ),
            isOn: $offersErrorReports
        )
    }
}

// MARK: - Live captions

/// "Show live captions": off by default. Replies that aren't spoken (voice
/// off) always show their text; this is about spoken ones.
struct LiveCaptionsSettingsRow: View {
    @AppStorage(LiveCaptionSettings.isEnabledKey) private var showsLiveCaptions = false

    var body: some View {
        SettingsToggleRow(
            iconName: "captions.bubble",
            title: String(localized: "Show live captions", comment: "Settings: row title."),
            detail: String(
                localized: "Shows what your Elf says at the top of the screen, word by word.",
                comment: "Settings: detail of “Show live captions”."
            ),
            info: String(
                localized: "Shows what your Elf says in a panel at the top of the screen, word by word as it's spoken. When the voice is off, replies always show there.",
                comment: "Settings: info of “Show live captions”."
            ),
            isOn: $showsLiveCaptions
        )
    }
}

// MARK: - Memory

/// "Build a memory from your chats": on by default. Shown in onboarding's
/// last step and Settings › Privacy and permissions, since it sends past chat
/// text to the model again.
struct MainElfMemorySettingsRow: View {
    @ObservedObject var chatConversationStore: ChatConversationStore
    @AppStorage(MainElfMemorySettings.isEnabledKey) private var buildsMemoryFromChats = true

    var body: some View {
        SettingsToggleRow(
            iconName: "book.closed",
            title: String(localized: "Build a memory from your chats", comment: "Settings: row title."),
            detail: String(
                localized: "Quiet conversations go to each Elf's own model once, to update its notes.",
                comment: "Settings: detail of “Build a memory from your chats”."
            ),
            info: String(
                localized: "Half an hour after a conversation goes quiet, each Elf sends that part to its own model once to update its notes about you (\(ElfHome.userNotesFileName)), so later turns know what you've talked about. With a model on this Mac, it never leaves it. Every change is listed in the Elf's profile, with Undo.",
                comment: "Settings: info of “Build a memory from your chats”. File names in the arguments (user.md) are filled in by the app: never translated."
            ),
            isOn: $buildsMemoryFromChats
        )
        .disabled(!chatConversationStore.isSavingChatsEnabled)
        .opacity(chatConversationStore.isSavingChatsEnabled ? 1 : DS.Colors.disabledOpacity)
    }
}

/// Settings › General › More › Tour's buttons. Watches the tour itself, so
/// "Resume the tour" shows as soon as a tour is left.
private struct GuidedTourSettingsButtons: View {
    let companionManager: CompanionManager
    @ObservedObject var guidedTutorialController: GuidedTutorialController

    var body: some View {
        // The pane's default secondary buttons, so they read as buttons.
        // A tour that was left picks up where it was; Start over forgets it.
        if guidedTutorialController.hasProgressToResume {
            HStack(spacing: 8) {
                Button("Start over") { companionManager.startGuidedTutorial() }
                    .pointerCursor()
                Button("Resume the tour") { companionManager.resumeGuidedTutorial() }
                    .pointerCursor()
            }
        } else {
            Button("Take the tour") { companionManager.startGuidedTutorial() }
                .pointerCursor()
        }
    }
}
