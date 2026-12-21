//
//  MainAppView.swift
//  elfhub
//
//  The native main-window experience, chat first: a sidebar and a detail pane.
//
//  - The window opens on the chat. The sidebar lists every elf (the Elfs
//    hub, see ElfHubViews.swift — main first, each with its own page), then
//    every chat (New chat on top) and, while the optional tutorial runs, a
//    pinned Tutorial row. At the bottom: Support (the Support
//    sheet, SupportViews.swift), then Settings last. There is no Quit button and no separate
//    home page.
//  - Settings (the sidebar's Settings row, or ⌘, from the app menu) swaps
//    the sidebar to its categories (General, Models, Providers and keys, Usage and limits, Tools and capabilities,
//    Kits, Controls, Privacy and permissions) with a "Back to …" row naming where the user came
//    from; Esc and ⌘[ go back too (see MainAppSettingsViews.swift).
//  - Before setup has begun the whole window is the blue welcome
//    (WelcomeScreenView.swift). After "Set up your Elf", until setup is
//    complete, the detail pane shows onboarding exclusively (see
//    MainAppOnboardingViews.swift, which also holds the tutorial).
//
//  Every page except the chat uses MainAppPage — one fixed reading column,
//  always aligned to the same edge — so the window keeps its size and
//  nothing shifts between pages. The compact menu-bar panel keeps its own layout (CompanionPanelView);
//  both share the components in CompanionPanelComponents.swift and
//  ModelLayerComponents.swift.
//

import AppKit
import SwiftUI

// MARK: - Sections and Navigation

/// Whether the main window's page shows the open chat: the chat section (or
/// an ended walkthrough's, which shows the chat), or a side Elf's page on its
/// Chat tab — never Settings, Developer, an Elf's Work tab, the running
/// walkthrough or onboarding.
enum MainWindowChatVisibility {
    static func showsTheOpenChat(
        sectionShownInDetail: MainAppSection,
        isSetupComplete: Bool,
        isTutorialActive: Bool,
        elfPageTabByElfIdentifier: [String: ElfPageTab]
    ) -> Bool {
        guard isSetupComplete else { return false }
        switch sectionShownInDetail {
        case .chat: return true
        case .tutorial: return !isTutorialActive
        case let .elf(elfIdentifier): return (elfPageTabByElfIdentifier[elfIdentifier] ?? .chat) == .chat
        case .settings, .developer: return false
        }
    }
}

enum MainAppSection: Hashable {
    case chat
    /// The optional walkthrough; reachable from the sidebar only while it runs.
    case tutorial
    /// One elf's page in the Elfs hub, by elf identifier.
    case elf(String)
    case settings(SettingsCategory)
    /// One of Developer mode's pages (DeveloperPanelViews.swift).
    case developer(DeveloperPage)

    var isSettings: Bool {
        if case .settings = self { return true }
        return false
    }

    var isDeveloper: Bool {
        if case .developer = self { return true }
        return false
    }

    /// Settings and Developer mode swap the sidebar for their own pages and
    /// are left with Back, so they're never where Back returns to.
    var isSidebarDetour: Bool {
        isSettings || isDeveloper
    }
}

/// Which page is showing, and where "Back" from Settings or Developer mode
/// returns to.
struct MainAppNavigation: Equatable {
    private(set) var selectedSection: MainAppSection
    /// The last chat, tutorial or elf page, so leaving Settings or Developer
    /// mode goes back to it.
    private(set) var lastMainSection: MainAppSection

    init(selectedSection: MainAppSection = .chat) {
        self.selectedSection = selectedSection
        self.lastMainSection = selectedSection.isSidebarDetour ? .chat : selectedSection
    }

    var isShowingSettings: Bool {
        selectedSection.isSettings
    }

    var isShowingDeveloper: Bool {
        selectedSection.isDeveloper
    }

    mutating func open(_ section: MainAppSection) {
        if !section.isSidebarDetour {
            lastMainSection = section
        }
        selectedSection = section
    }

    /// Back from Settings or Developer mode.
    mutating func leaveSettings() {
        selectedSection = lastMainSection
    }

    /// What the Back row at the top of Settings says: where it returns to,
    /// so it's clear Settings is a detour from the chat or an Elf's page.
    /// `elfName` looks up an Elf's name by identifier.
    func settingsBackTitle(elfName: (String) -> String?) -> String {
        switch lastMainSection {
        case .chat:
            return String(localized: "Back to chat", comment: "Settings: the Back row at the top, returning to the chat.")
        case .tutorial:
            return String(localized: "Back to the tour", comment: "Settings: the Back row at the top, returning to the tour.")
        case let .elf(elfIdentifier):
            guard let elfName = elfName(elfIdentifier) else {
                return String(localized: "Back", comment: "Settings: the Back row at the top.")
            }
            return String(localized: "Back to \(elfName)", comment: "Settings: the Back row at the top, returning to an Elf's page.")
        case .settings, .developer:
            return String(localized: "Back", comment: "Settings: the Back row at the top.")
        }
    }

    /// An elf deleted in the hub or removed in Finder can't keep its page:
    /// its page — and "Back" from Settings — go to the main elf instead.
    mutating func showMainElfIfElfIsGone(existingElfIdentifiers: Set<String>) {
        let mainElfSection = MainAppSection.elf(ElfManager.mainElfIdentifier)
        if case let .elf(selectedElfIdentifier) = selectedSection, !existingElfIdentifiers.contains(selectedElfIdentifier) {
            selectedSection = mainElfSection
        }
        if case let .elf(lastElfIdentifier) = lastMainSection, !existingElfIdentifiers.contains(lastElfIdentifier) {
            lastMainSection = mainElfSection
        }
    }
}

// MARK: - Root View

struct MainAppView: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject private var chatViewModel: TextChatViewModel
    @ObservedObject private var guidedTutorialController: GuidedTutorialController
    @ObservedObject private var elfManager: ElfManager
    @ObservedObject private var whatsNewPresenter: WhatsNewPresenter

    @State private var mainAppNavigation = MainAppNavigation()
    /// Which view (Chat or Work) each side Elf's page shows, so the sidebar
    /// can open either and the page remembers it.
    @State private var elfPageTabByElfIdentifier: [String: ElfPageTab] = [:]
    /// The Elf whose settings sheet is open.
    @State private var elfSettingsRequest: ElfSettingsRequest?
    /// The Support sheet, from the sidebar's Support button.
    @State private var isShowingSupport = false
    /// The Support sheet's "What's new in …" was pressed: What's new opens
    /// once Support has closed (one sheet at a time).
    @State private var opensWhatsNewAfterSupportCloses = false
    /// What's new's sheet is up, or still going away. A window shows one
    /// sheet at a time, so the other sheets wait for it (`waitsForWhatsNew`).
    @State private var isWhatsNewSheetOnScreen = false
    /// The sidebar lists only Recents (the newest few chats) until "All
    /// chats" or "Search chats" opens the full list. Not remembered: every
    /// launch starts with the calm, short sidebar.
    @State private var isShowingAllChats = false
    /// The full list was opened by "Search chats", so its field takes the keyboard.
    @State private var isSearchingChats = false
    /// The sidebar's "Chats" header folds the chat list away; remembered.
    @AppStorage("chatsSidebarSectionIsExpanded") private var isChatsSidebarSectionExpanded = true
    /// Set when the one-time "Name your elf" card is answered in this run
    /// (the answer is also saved, see ElfNamingPrompt).
    @State private var namingCardWasAnswered = false
    /// The onboarding step setup was left on (OnboardingPane keeps it). 0 —
    /// the welcome — until "Set up your Elf"; "Back" from the first step and
    /// "Redo onboarding" put it back to 0.
    @AppStorage(OnboardingPane.resumeStepDefaultsKey) private var onboardingStepToResume = 0
    /// Developer mode's hidden switch (About elfhub, Option-click the version).
    @AppStorage(DeveloperModeAvailability.hiddenSwitchDefaultsKey) private var isDeveloperModeHiddenSwitchOn = false

    /// Wide enough for chat titles in the sidebar list.
    private static let sidebarWidth: CGFloat = 240

    /// Shows the pages even before setup is complete — only the visual
    /// snapshot tests set it, since their host app has no permissions.
    private let showsPagesBeforeSetupForSnapshots: Bool

    init(
        companionManager: CompanionManager,
        initialSection: MainAppSection = .chat,
        showsPagesBeforeSetupForSnapshots: Bool = false
    ) {
        self.companionManager = companionManager
        // One view model for the app lifetime (owned by CompanionManager) so
        // the conversation persists across navigation and the chat window.
        self.chatViewModel = companionManager.textChatViewModel
        self.guidedTutorialController = companionManager.guidedTutorialController
        self.elfManager = companionManager.elfManager
        self.whatsNewPresenter = companionManager.whatsNewPresenter
        self.showsPagesBeforeSetupForSnapshots = showsPagesBeforeSetupForSnapshots
        self._mainAppNavigation = State(initialValue: MainAppNavigation(selectedSection: initialSection))
    }

    /// Whether the open chat has its own row in the sidebar right now
    /// (Recents shows only the newest few; a folded list shows none).
    private var isActiveChatListedInSidebar: Bool {
        ChatConversationSidebarList.listedConversations(
            chatViewModel.mainConversations,
            isExpanded: isChatsSidebarSectionExpanded,
            isShowingAllChats: isShowingAllChats
        ).contains { $0.id == chatViewModel.activeConversation.id }
    }

    private var selectedElfIdentifier: String? {
        if case let .elf(elfIdentifier) = mainAppNavigation.selectedSection { return elfIdentifier }
        return nil
    }

    /// Whether the user is fully ready to use the app's active modes.
    /// Setup incomplete → the detail pane must show onboarding, not the surfaces.
    private var isSetupComplete: Bool {
        if showsPagesBeforeSetupForSnapshots { return true }
        return companionManager.hasCompletedOnboarding
            && companionManager.hasPermissionsRequiredForActiveModes
    }

    /// The whole-window welcome shows only before setup has begun: not to
    /// someone who quit in the middle of setup (they go straight back to
    /// their step), and never once setup is done (revoked permissions bring
    /// back only the checklist). A saved step that names no step counts as
    /// not begun, as it does for OnboardingPane, whose welcome draws nothing.
    static func showsWelcomeScreen(hasCompletedOnboarding: Bool, onboardingStepToResume: Int) -> Bool {
        guard !hasCompletedOnboarding else { return false }
        let stepToResume = OnboardingPane.OnboardingStep(rawValue: onboardingStepToResume) ?? .welcome
        return stepToResume == .welcome
    }

    /// Developer mode's sidebar row shows (dev builds, or the published app
    /// with its hidden switch on; never in the unit-test host).
    private var isDeveloperModeAvailable: Bool {
        DeveloperModeAvailability.isAvailable(
            bundleIdentifier: Bundle.main.bundleIdentifier,
            hiddenSwitchIsOn: isDeveloperModeHiddenSwitchOn,
            isRunningUnitTests: CompanionManager.isRunningUnitTests
        )
    }

    private var isShowingWelcomeScreen: Bool {
        if showsPagesBeforeSetupForSnapshots { return false }
        return Self.showsWelcomeScreen(
            hasCompletedOnboarding: companionManager.hasCompletedOnboarding,
            onboardingStepToResume: onboardingStepToResume
        )
    }

    /// A sheet of the main window's own is open, so What's new waits.
    private var isAnotherSheetOpen: Bool {
        isShowingSupport
            || elfSettingsRequest != nil
            || companionManager.pendingElfImport != nil
            || companionManager.pendingKitImport != nil
    }

    /// Another sheet asked to open while What's new is up or still going
    /// away: it waits until What's new's sheet has gone (What's new steps
    /// aside for it, `setAsideForAnotherSheet`).
    private var waitsForWhatsNew: Bool {
        whatsNewPresenter.presentation != nil || isWhatsNewSheetOnScreen
    }

    /// A sheet's binding that reads as closed while What's new is up, so
    /// it opens once What's new's sheet has gone.
    private func bindingWaitingForWhatsNew<Item>(_ binding: Binding<Item?>) -> Binding<Item?> {
        Binding(
            get: { waitsForWhatsNew ? nil : binding.wrappedValue },
            set: { newValue in binding.wrappedValue = newValue }
        )
    }

    private func offerPendingWhatsNew() {
        companionManager.offerPendingWhatsNewAtQuietMoment(
            isSetupComplete: isSetupComplete && !showsPagesBeforeSetupForSnapshots,
            isAnotherSheetOpen: isAnotherSheetOpen
        )
    }

    var body: some View {
        Group {
            if companionManager.isShowingWelcomeDeveloperPreview {
                // Developer mode's "Show welcome screen": to look at only.
                WelcomeScreenView(onContinue: { companionManager.isShowingWelcomeDeveloperPreview = false })
            } else if isShowingWelcomeScreen {
                WelcomeScreenView(onContinue: {
                    onboardingStepToResume = OnboardingPane.OnboardingStep.yourElf.rawValue
                })
            } else {
                sidebarAndDetailPane
            }
        }
        .frame(minWidth: 860, maxWidth: .infinity, minHeight: 600, maxHeight: .infinity)
        // Developer mode's previews of the welcome and onboarding: a bar to
        // leave them, over whatever they show.
        .overlay(alignment: .top) {
            if companionManager.isShowingWelcomeDeveloperPreview || companionManager.isOnboardingDeveloperPreviewRunning {
                DeveloperPreviewBar(onLeave: {
                    if companionManager.isShowingWelcomeDeveloperPreview {
                        companionManager.isShowingWelcomeDeveloperPreview = false
                    } else {
                        companionManager.leaveOnboardingDeveloperPreview()
                    }
                })
                .padding(.top, DS.Spacing.md)
            }
        }
        // The hidden switch turned off while Developer mode shows: back.
        .onChange(of: isDeveloperModeAvailable) { _, isNowAvailable in
            if !isNowAvailable && mainAppNavigation.isShowingDeveloper { mainAppNavigation.leaveSettings() }
        }
        // The requests, sheets and alerts below sit on the Group, not on the
        // sidebar and pages, so an .elf or .kit opened over the welcome still
        // shows its sheet.
        .onReceive(companionManager.$requestedMainAppSection) { requestedMainAppSection in
            guard let requestedMainAppSection else { return }
            mainAppNavigation.open(requestedMainAppSection)
            companionManager.requestedMainAppSection = nil
        }
        .onReceive(companionManager.$requestedElfWorkPage) { requestedElfWorkPage in
            guard let requestedElfWorkPage else { return }
            openElfPage(requestedElfWorkPage, on: .work)
            companionManager.requestedElfWorkPage = nil
        }
        .onReceive(companionManager.$requestedElfChatPage) { requestedElfChatPage in
            guard let requestedElfChatPage else { return }
            openElfPage(requestedElfChatPage, on: .chat)
            companionManager.requestedElfChatPage = nil
        }
        // A lesson replay the user asked for starts only where its chat shows.
        .onChange(of: isShowingTheOpenChat, initial: true) { _, isNowShowingTheOpenChat in
            companionManager.isMainWindowShowingTheOpenChat = isNowShowingTheOpenChat
        }
        // "Switch model" after a side Elf's own model hit a spend limit: its
        // chat, with its settings open, where that model is chosen.
        .onReceive(companionManager.$requestedElfSettings) { requestedElfSettings in
            guard let requestedElfSettings else { return }
            openElfPage(requestedElfSettings, on: .chat)
            elfSettingsRequest = ElfSettingsRequest(elfIdentifier: requestedElfSettings)
            companionManager.requestedElfSettings = nil
        }
        // A message typed in the main elf's chat to a side elf: its page
        // (on its chat) is where the question and the reply are.
        .onReceive(chatViewModel.$elfThreadToShowForTypedMessage) { elfThreadToShow in
            guard let elfThreadToShow else { return }
            // The reply shows in that Elf's chat.
            openElfPage(elfThreadToShow, on: .chat)
            chatViewModel.elfThreadToShowForTypedMessage = nil
        }
        // One Elf's settings, from its page's gear or the sidebar.
        .sheet(item: bindingWaitingForWhatsNew($elfSettingsRequest)) { elfSettingsRequest in
            ElfSettingsSheet(
                companionManager: companionManager,
                elfIdentifier: elfSettingsRequest.elfIdentifier,
                onOpenModelSettings: { mainAppNavigation.open(.settings(.models)) },
                onElfDeleted: { mainAppNavigation.open(.elf(ElfManager.mainElfIdentifier)) }
            )
        }
        .sheet(isPresented: Binding(
            get: { isShowingSupport && !waitsForWhatsNew },
            set: { isPresented in isShowingSupport = isPresented }
        ), onDismiss: {
            guard opensWhatsNewAfterSupportCloses else { return }
            opensWhatsNewAfterSupportCloses = false
            companionManager.reopenWhatsNew()
        }) {
            SupportSheet(
                whatsNewVersion: companionManager.whatsNewReleaseToReopen?.version,
                onShowWhatsNew: {
                    opensWhatsNewAfterSupportCloses = true
                    isShowingSupport = false
                }
            )
        }
        // What's new: after an update at a quiet moment, again from
        // Settings › General or Support, or a developer's preview. Skip,
        // Done, Esc and a page's buttons all close it through the presenter,
        // which records what was seen. SwiftUI setting the binding to nil
        // closes it only when the sheet that went away is the open one (not
        // while one presentation replaces another).
        .sheet(item: Binding(
            get: { whatsNewPresenter.presentation },
            set: { newPresentation in
                if newPresentation == nil { whatsNewPresenter.closeBecauseTheSheetWentAway() }
            }
        ), onDismiss: {
            // A replacement presentation is still up; otherwise the sheets
            // waiting for What's new may open now.
            isWhatsNewSheetOnScreen = whatsNewPresenter.presentation != nil
            whatsNewPresenter.noteSheetDismissed()
        }) { whatsNewPresentation in
            WhatsNewSheet(
                presentation: whatsNewPresentation,
                companionManager: companionManager,
                onAction: { whatsNewAction in companionManager.performWhatsNewAction(whatsNewAction) },
                onClose: { whatsNewPresenter.close() },
                onPageShown: { shownPageIndex in whatsNewPresenter.notePageShown(pageIndex: shownPageIndex) }
            )
            .onAppear {
                isWhatsNewSheetOnScreen = true
                whatsNewPresenter.noteSheetAppeared(presentationIdentifier: whatsNewPresentation.id)
            }
        }
        // Support, an Elf's settings or an import asked to open over What's
        // new: What's new steps aside (not recorded as seen) and that sheet
        // opens once it has gone.
        .onChange(of: isAnotherSheetOpen) { _, isAnotherSheetNowOpen in
            if isAnotherSheetNowOpen { whatsNewPresenter.setAsideForAnotherSheet() }
        }
        // A What's new waiting since launch opens the first quiet time the
        // main window shows: now, when it comes forward again, or once
        // setup is complete.
        .onAppear { offerPendingWhatsNew() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            guard MainWindowPresenter.isMainWindow(notification.object as? NSWindow) else { return }
            offerPendingWhatsNew()
        }
        .onChange(of: isSetupComplete) { _, isNowSetupComplete in
            if isNowSetupComplete { offerPendingWhatsNew() }
        }
        // A .elf being imported (from Finder, the hub or onboarding).
        .sheet(item: bindingWaitingForWhatsNew($companionManager.pendingElfImport)) { pendingElfImport in
            ElfImportPreviewSheet(
                importPreview: pendingElfImport.preview,
                onImport: { companionManager.installPendingElfImport() },
                onCancel: { companionManager.cancelPendingElfImport() }
            )
        }
        .alert(
            "Couldn't import that Elf",
            isPresented: Binding(
                get: { companionManager.elfImportErrorMessage != nil },
                set: { isPresented in if !isPresented { companionManager.dismissElfImportError() } }
            )
        ) {
            Button("OK") { companionManager.dismissElfImportError() }
        } message: {
            Text(companionManager.elfImportErrorMessage ?? "")
        }
        // A .kit being added (from Finder or Settings › Kits).
        .sheet(item: bindingWaitingForWhatsNew($companionManager.pendingKitImport)) { pendingKitImport in
            KitImportPreviewSheet(
                importPreview: pendingKitImport.preview,
                onImport: { companionManager.installPendingKitImport() },
                onCancel: { companionManager.cancelPendingKitImport() }
            )
        }
        .alert(
            "Couldn't add that kit",
            isPresented: Binding(
                get: { companionManager.kitImportErrorMessage != nil },
                set: { isPresented in if !isPresented { companionManager.dismissKitImportError() } }
            )
        ) {
            Button("OK") { companionManager.dismissKitImportError() }
        } message: {
            Text(companionManager.kitImportErrorMessage ?? "")
        }
        // An elf deleted in the hub or removed in Finder can't keep its page.
        .onReceive(elfManager.$elfs) { rosterElfs in
            mainAppNavigation.showMainElfIfElfIsGone(existingElfIdentifiers: Set(rosterElfs.map(\.id)))
            // …and its chat becomes one of the main elf's.
            chatViewModel.detachChatsOfElfsThatAreGone(existingElfIdentifiers: Set(rosterElfs.map(\.id)))
        }
        // Folders added or removed in Finder show up when elfhub comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            elfManager.reloadRoster()
        }
        // When the tutorial ends while its page is showing, go back to chat.
        .onReceive(guidedTutorialController.$isActive) { isTutorialActive in
            if !isTutorialActive && mainAppNavigation.selectedSection == .tutorial {
                mainAppNavigation.open(.chat)
            }
        }
    }

    /// The window once setup has begun: the sidebar and the detail pane.
    private var sidebarAndDetailPane: some View {
        HStack(spacing: 0) {
            // The sidebar follows the appearance: the quiet panel, a step off
            // the page in cool slate, with a soft blue pill for the selected row.
            sidebar
                .frame(width: Self.sidebarWidth)
                .frame(maxHeight: .infinity)
                .background(DS.Colors.sidebar)
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(DS.Colors.borderSubtle)
                        .frame(width: 1)
                }

            // Always fills the window, whatever page is showing — the page's
            // content never decides the window's size. The chat puts its
            // title in the title bar band; every other page leaves it empty.
            VStack(spacing: 0) {
                if !isChatInDetailPane {
                    WindowDragArea()
                        .frame(height: MainWindowChrome.titleBarHeight)
                }
                detailPane
            }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Buttons that don't pick a style get the brand's secondary
                // button; native toggles and progress take Igloo Blue.
                .buttonStyle(DSButtonStyle(kind: .secondary, size: .small))
                .tint(DS.Colors.controlTint)
        }
        .background(DS.Colors.background)
        // Up into the title bar: each column draws its own top band.
        .ignoresSafeArea(.container, edges: .top)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            // The window buttons and the brand, in every state.
            sidebarTitleBarBand
            if isSetupComplete && mainAppNavigation.isShowingSettings {
                settingsSidebarContent
                Spacer(minLength: 12)
            } else if isSetupComplete && mainAppNavigation.isShowingDeveloper && isDeveloperModeAvailable {
                developerSidebarContent
                Spacer(minLength: 12)
            } else {
                // During onboarding the detail pane owns the flow, so there is
                // nothing to navigate to yet.
                if isSetupComplete {
                    mainSidebarContent
                } else {
                    Spacer(minLength: 12)
                }
            }

            SidebarFooterButtons(
                showsSettingsButton: isSetupComplete,
                isShowingSettings: mainAppNavigation.isShowingSettings,
                savedWhatsNewWalk: SidebarFooterRowVisibility.whatsNewWalkToContinue(
                    savedWalk: whatsNewPresenter.savedWalk,
                    isSetupComplete: isSetupComplete,
                    isWhatsNewSheetOpen: whatsNewPresenter.presentation != nil
                ),
                showsDeveloperButton: SidebarFooterRowVisibility.showsDeveloperRow(
                    isSetupComplete: isSetupComplete,
                    isDeveloperModeAvailable: isDeveloperModeAvailable
                ),
                isShowingDeveloper: mainAppNavigation.isShowingDeveloper,
                onOpenDeveloper: { mainAppNavigation.open(.developer(.whatsNew)) },
                onOpenSettings: { mainAppNavigation.open(.settings(.general)) },
                onOpenSupport: { isShowingSupport = true },
                onContinueWhatsNew: { whatsNewPresenter.resumeSavedWalk() },
                onFinishWhatsNew: { whatsNewPresenter.finishSavedWalk() }
            )
        }
    }

    /// Top: New chat and your Elfs (the main Elf first). Below: the main
    /// Elf's chat history, folded up until you open it. Then the tutorial
    /// (while it runs) and the menu.
    @ViewBuilder
    private var mainSidebarContent: some View {
        SidebarRowButton(isSelected: false, action: {
            chatViewModel.startNewConversation()
            // A new chat is the newest, so Recents is enough to show it.
            isSearchingChats = false
            isShowingAllChats = false
            mainAppNavigation.open(.chat)
        }) { rowState in
            HStack(spacing: 8) {
                Image(systemName: "square.and.pencil")
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .frame(width: 16)
                    .foregroundColor(rowState.iconColor)
                Text("New chat")
                    .font(DS.Typography.interface(size: 13, weight: .medium))
                Spacer()
            }
        }
        .help("Start a new chat with your main Elf")
        .disabled(chatViewModel.isResponding)
        .padding(.horizontal, 10)

        SidebarRowButton(isSelected: false, action: {
            isSearchingChats = true
            isShowingAllChats = true
            isChatsSidebarSectionExpanded = true
        }) { rowState in
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .frame(width: 16)
                    .foregroundColor(rowState.iconColor)
                Text("Search chats")
                    .font(DS.Typography.interface(size: 13, weight: .medium))
                Spacer()
            }
        }
        .help("Search every chat with your main Elf")
        .padding(.horizontal, 10)
        .padding(.bottom, 10)

        ElfsSidebarSection(
            elfManager: elfManager,
            companionManager: companionManager,
            elfTaskScheduler: companionManager.elfTaskScheduler,
            selectedElfIdentifier: selectedElfIdentifier.flatMap { $0 == ElfManager.mainElfIdentifier ? nil : $0 },
            // The main Elf's row stands for its chat and its overview; when
            // the open chat is listed below, its own row is the selection.
            isMainElfSelected: selectedElfIdentifier == ElfManager.mainElfIdentifier
                || (mainAppNavigation.selectedSection == .chat && !isActiveChatListedInSidebar),
            onOpenElf: { elfIdentifier, elfPageTab in openElfPage(elfIdentifier, on: elfPageTab) },
            onOpenMainElfChat: {
                chatViewModel.showMostRecentMainChat()
                mainAppNavigation.open(.chat)
            },
            onOpenSettings: { elfIdentifier in elfSettingsRequest = ElfSettingsRequest(elfIdentifier: elfIdentifier) }
        )
        .padding(.bottom, 12)

        // Recents (the newest few chats), or every chat while "All chats" or
        // "Search chats" is open. It scrolls and takes the space down to the
        // menu; folded, it's just its header and the menu stays at the bottom.
        ChatConversationSidebarList(
            viewModel: chatViewModel,
            isExpanded: $isChatsSidebarSectionExpanded,
            isChatShowing: mainAppNavigation.selectedSection == .chat,
            isShowingAllChats: isShowingAllChats,
            focusesSearchField: isSearchingChats,
            onShowAllChats: {
                isSearchingChats = false
                isShowingAllChats = true
            },
            onShowFewerChats: {
                isSearchingChats = false
                isShowingAllChats = false
            },
            onShowChat: { mainAppNavigation.open(.chat) }
        )
        .frame(maxHeight: isChatsSidebarSectionExpanded ? .infinity : nil, alignment: .top)

        if !isChatsSidebarSectionExpanded {
            Spacer(minLength: 12)
        }

        if guidedTutorialController.isActive {
            sidebarRow(
                iconName: "graduationcap",
                title: String(localized: "Tour", comment: "Sidebar row: the guided tour."),
                isSelected: mainAppNavigation.selectedSection == .tutorial,
                badgeColor: DS.Colors.warning,
                action: { mainAppNavigation.open(.tutorial) }
            )
            .padding(.top, 4)
        }
    }

    /// The sidebar's part of the title bar: the window buttons on the left,
    /// then the flat glyph (the 3D igloo is never drawn under 28 pt) and the
    /// wordmark — never typed — in the sidebar's text colour. Dragging it
    /// moves the window.
    private var sidebarTitleBarBand: some View {
        HStack(spacing: 7) {
            Spacer()
                .frame(width: MainWindowChrome.windowButtonsWidth)
            Image("MenuBarIcon")
                .renderingMode(.template)
                .resizable()
                .frame(width: 15, height: 15)
                .foregroundColor(DS.Colors.sidebarText)
                .accessibilityHidden(true)
            BrandWordmark(height: 13, color: DS.Colors.sidebarText)
            Spacer()
        }
        .frame(height: MainWindowChrome.titleBarHeight)
        .background(WindowDragArea())
    }

    /// Whether the chat is what the detail pane shows (its header is the
    /// title bar band there).
    private var isChatInDetailPane: Bool {
        guard isSetupComplete, !shouldShowNamingCard else { return false }
        switch mainAppNavigation.selectedSection {
        case .chat:
            return true
        case .tutorial:
            return !guidedTutorialController.isActive
        case .elf, .settings, .developer:
            return false
        }
    }

    private var settingsSidebarContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            SidebarBackButton(
                title: mainAppNavigation.settingsBackTitle(elfName: { elfIdentifier in
                    elfManager.elf(withIdentifier: elfIdentifier)?.configuration.identity.name
                }),
                action: { mainAppNavigation.leaveSettings() }
            )
            .padding(.horizontal, 10)
            .padding(.top, 12)

            Text("Settings")
                .font(DS.Typography.headingSmall)
                .foregroundColor(DS.Colors.sidebarText)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 8)

            ForEach(SettingsCategory.allCases) { settingsCategory in
                sidebarRow(
                    iconName: settingsCategory.systemImageName,
                    title: settingsCategory.displayTitle,
                    isSelected: mainAppNavigation.selectedSection == .settings(settingsCategory),
                    badgeColor: nil,
                    action: { mainAppNavigation.open(.settings(settingsCategory)) }
                )
            }
        }
    }

    /// Developer mode's sidebar: Back, its heading and its pages.
    private var developerSidebarContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            SidebarBackButton(
                title: mainAppNavigation.settingsBackTitle(elfName: { elfIdentifier in
                    elfManager.elf(withIdentifier: elfIdentifier)?.configuration.identity.name
                }),
                action: { mainAppNavigation.leaveSettings() }
            )
            .padding(.horizontal, 10)
            .padding(.top, 12)

            Text(String(localized: "Developer", comment: "Developer mode: the sidebar's heading and its row."))
                .font(DS.Typography.headingSmall)
                .foregroundColor(DS.Colors.sidebarText)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 8)

            ForEach(DeveloperPage.allCases) { developerPage in
                sidebarRow(
                    iconName: developerPage.systemImageName,
                    title: developerPage.displayTitle,
                    isSelected: mainAppNavigation.selectedSection == .developer(developerPage),
                    badgeColor: nil,
                    action: { mainAppNavigation.open(.developer(developerPage)) }
                )
            }
        }
    }

    private func sidebarRow(
        iconName: String,
        title: String,
        isSelected: Bool,
        badgeColor: Color?,
        action: @escaping () -> Void
    ) -> some View {
        SidebarRowButton(isSelected: isSelected, action: action) { rowState in
            HStack(spacing: 8) {
                Image(systemName: iconName)
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .frame(width: 16)
                    .foregroundColor(rowState.iconColor)
                Text(title)
                    .font(DS.Typography.interface(size: 13, weight: .medium))
                Spacer()
                if let badgeColor {
                    Circle()
                        .fill(isSelected ? DS.Colors.sidebarText : badgeColor)
                        .frame(width: 6, height: 6)
                }
            }
        }
        .padding(.horizontal, 10)
    }

    private var isShowingTheOpenChat: Bool {
        MainWindowChatVisibility.showsTheOpenChat(
            sectionShownInDetail: DeveloperModeAvailability.sectionShownInDetail(
                selectedSection: mainAppNavigation.selectedSection,
                isDeveloperModeAvailable: isDeveloperModeAvailable
            ),
            isSetupComplete: isSetupComplete,
            isTutorialActive: guidedTutorialController.isActive,
            elfPageTabByElfIdentifier: elfPageTabByElfIdentifier
        )
    }

    // MARK: - Elf pages

    private func elfPageTabBinding(forElfIdentifier elfIdentifier: String) -> Binding<ElfPageTab> {
        Binding(
            get: { elfPageTabByElfIdentifier[elfIdentifier] ?? .chat },
            set: { newElfPageTab in elfPageTabByElfIdentifier[elfIdentifier] = newElfPageTab }
        )
    }

    /// Opens a side Elf's page on Chat or Work.
    private func openElfPage(_ elfIdentifier: String, on elfPageTab: ElfPageTab) {
        elfPageTabByElfIdentifier[elfIdentifier] = elfPageTab
        mainAppNavigation.open(.elf(elfIdentifier))
    }

    // MARK: - Detail Pane

    @ViewBuilder
    private var detailPane: some View {
        if isSetupComplete {
            switch DeveloperModeAvailability.sectionShownInDetail(
                selectedSection: mainAppNavigation.selectedSection,
                isDeveloperModeAvailable: isDeveloperModeAvailable
            ) {
            case .tutorial where guidedTutorialController.isActive:
                GuidedTutorialPane(
                    companionManager: companionManager,
                    guidedTutorialController: guidedTutorialController,
                    chatViewModel: chatViewModel,
                    onSelectSection: { mainAppNavigation.open($0) }
                )
            case .chat, .tutorial:
                VStack(spacing: 0) {
                    if shouldShowNamingCard {
                        NameYourElfCard(elfManager: elfManager, onAnswered: { namingCardWasAnswered = true })
                    }
                    chatView
                }
                // Back from an elf's page: the main elf's chat again.
                .onAppear { chatViewModel.showMainChat() }
            case let .elf(elfIdentifier):
                ElfHubPage(
                    companionManager: companionManager,
                    elfIdentifier: elfIdentifier,
                    selectedTab: elfPageTabBinding(forElfIdentifier: elfIdentifier),
                    onOpenElf: { openedElfIdentifier in mainAppNavigation.open(.elf(openedElfIdentifier)) },
                    onOpenSettings: { elfSettingsRequest = ElfSettingsRequest(elfIdentifier: elfIdentifier) },
                    onStartNewChat: {
                        chatViewModel.startNewConversation()
                        mainAppNavigation.open(.chat)
                    }
                )
                .id(elfIdentifier)
            case let .settings(settingsCategory):
                SettingsCategoryPage(companionManager: companionManager, settingsCategory: settingsCategory)
            case let .developer(developerPage):
                DeveloperPanelPage(companionManager: companionManager, developerPage: developerPage)
            }
        } else {
            OnboardingPane(companionManager: companionManager)
        }
    }

    private var chatView: some View {
        TextChatView(
            viewModel: chatViewModel,
            showsRecentChatsMenu: false,
            onOpenModelSettings: companionManager.isLanguageModelReady
                ? nil
                : { mainAppNavigation.open(.settings(.models)) },
            // The chat's title is the detail pane's part of the title bar —
            // unless the naming card sits above it.
            headerIsInTitleBar: !shouldShowNamingCard
        )
    }

    private var shouldShowNamingCard: Bool {
        ElfNamingPrompt.shouldOffer(
            hasCompletedOnboarding: companionManager.hasCompletedOnboarding,
            mainElfName: elfManager.mainElf.configuration.identity.name,
            wasOffered: namingCardWasAnswered || ElfNamingPrompt.wasOffered()
        )
    }
}

// MARK: - Sidebar Footer

/// When the sidebar footer's rows show, kept pure so they're tested.
enum SidebarFooterRowVisibility {
    /// "Continue What's new": a walk left part way, once setup is done and
    /// while no What's new sheet is open.
    static func whatsNewWalkToContinue(
        savedWalk: WhatsNewPresentation?,
        isSetupComplete: Bool,
        isWhatsNewSheetOpen: Bool
    ) -> WhatsNewPresentation? {
        guard isSetupComplete, !isWhatsNewSheetOpen else { return nil }
        return savedWalk
    }

    /// "Developer": once setup is done, while Developer mode is there.
    static func showsDeveloperRow(isSetupComplete: Bool, isDeveloperModeAvailable: Bool) -> Bool {
        isSetupComplete && isDeveloperModeAvailable
    }
}

/// Support, then Settings at the very bottom of the sidebar. There is no Quit:
/// closing the window or the Dock menu does that. Settings is left out
/// during onboarding, which is the setup itself. Above Support, while a
/// What's new walk was left part way, "Continue What's new · 4 of 9".
private struct SidebarFooterButtons: View {
    let showsSettingsButton: Bool
    let isShowingSettings: Bool
    /// A What's new walk left part way, to continue on its page.
    let savedWhatsNewWalk: WhatsNewPresentation?
    let showsDeveloperButton: Bool
    let isShowingDeveloper: Bool
    let onOpenDeveloper: () -> Void
    let onOpenSettings: () -> Void
    let onOpenSupport: () -> Void
    let onContinueWhatsNew: () -> Void
    let onFinishWhatsNew: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let savedWhatsNewWalk {
                SidebarMenuRow(
                    iconName: "sparkles",
                    title: String(
                        localized: "Continue What's new · \(savedWhatsNewWalk.startPageIndex + 1) of \(savedWhatsNewWalk.shownPages.count)",
                        comment: "Sidebar row: opens What's new again on the page it was left; the page and how many there are."
                    ),
                    isCurrent: false,
                    action: onContinueWhatsNew
                )
                .help(String(
                    localized: "Pick up What's new where you left it. Right-click to finish it.",
                    comment: "Sidebar: tooltip of Continue What's new."
                ))
                .contextMenu {
                    Button(String(
                        localized: "Done with What's new",
                        comment: "Sidebar: context menu of Continue What's new; ends the walk and hides the row."
                    ), action: onFinishWhatsNew)
                }
            }
            if showsDeveloperButton {
                SidebarMenuRow(
                    iconName: "hammer",
                    title: String(localized: "Developer", comment: "Developer mode: the sidebar's heading and its row."),
                    isCurrent: isShowingDeveloper,
                    action: onOpenDeveloper
                )
            }
            SidebarMenuRow(
                iconName: "questionmark.circle",
                title: String(localized: "Support", comment: "Sidebar row: the Support page."),
                isCurrent: false,
                action: onOpenSupport
            )
            if showsSettingsButton {
                SidebarMenuRow(
                    iconName: "gearshape",
                    title: String(localized: "Settings", comment: "Sidebar row: Settings."),
                    isCurrent: isShowingSettings,
                    action: onOpenSettings
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
    }
}

/// One row in the bottom menu, in the same looks as the other sidebar rows
/// (`SidebarRowState`). `isCurrent` means its area is open: it is shown as
/// `currentArea`, never selected, because the selected row is the page inside it.
private struct SidebarMenuRow: View {
    let iconName: String
    let title: String
    let isCurrent: Bool
    let action: () -> Void

    @State private var isHovered = false

    private var rowState: SidebarRowState {
        SidebarRowState(isSelected: false, isCurrentArea: isCurrent, isHovered: isHovered)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: iconName)
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .frame(width: 16)
                    .foregroundColor(rowState.iconColor)
                Text(title)
                    .font(DS.Typography.interface(size: 13, weight: .medium))
                    .foregroundColor(rowState.labelColor)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .fill(rowState.fillColor)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerCursor()
    }
}

/// "‹ Back to chat" at the top of the Settings sidebar: a full-width row
/// like the others, naming where it returns to, with its keys on the right.
/// Esc and ⌘[ do the same (hidden buttons, so the shortcuts only exist while
/// Settings is showing). It is never the selected row, so it has the resting
/// and hovered looks of `SidebarRowState`; at rest it keeps a half-strength
/// wash so it reads as a button.
private struct SidebarBackButton: View {
    let title: String
    let action: () -> Void

    @State private var isHovered = false

    private var rowState: SidebarRowState {
        SidebarRowState(isSelected: false, isHovered: isHovered)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.left")
                    .font(DS.Typography.interface(size: 12, weight: .semibold))
                    .frame(width: 16)
                    .foregroundColor(rowState.iconColor)
                Text(title)
                    .font(DS.Typography.interface(size: 13, weight: .medium))
                    .foregroundColor(rowState.labelColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(Text(title))
                Spacer(minLength: 4)
                DSKeycap("Esc")
                    .opacity(isHovered ? 1 : 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .fill(rowState == .resting ? DS.Colors.sidebarHover.opacity(0.5) : rowState.fillColor)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(title) (Esc or ⌘[)")
        .onHover { isHovered = $0 }
        .pointerCursor()
        .background {
            // Keyboard shortcuts for the same action; never seen or focused.
            Group {
                Button("", action: action).keyboardShortcut(.cancelAction)
                Button("", action: action).keyboardShortcut("[", modifiers: .command)
            }
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }
}

// MARK: - Page Layout

/// The one page layout every main-window page uses (except Chat): a fixed
/// reading column, centered in the pane, scrolling vertically.
/// Pages used to pick their own widths and the scroll view centered the
/// narrower ones, so content jumped between onboarding, the tutorial and the
/// rest; one column of the same width keeps every page in the same place.
struct MainAppPage<Content: View>: View {
    let title: String?
    let subtitle: String?
    /// The subtitle's full explanation, behind an ⓘ at the end of the line.
    let subtitleInfo: String?
    let content: Content

    private let readingColumnMaximumWidth: CGFloat = 720

    init(
        title: String? = nil,
        subtitle: String? = nil,
        subtitleInfo: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.subtitleInfo = subtitleInfo
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if title != nil || subtitle != nil {
                    VStack(alignment: .leading, spacing: 6) {
                        if let title {
                            Text(title)
                                .dsDisplayHeading(size: DS.Typography.DisplaySize.mainViewTitle)
                                .foregroundColor(DS.Colors.textPrimary)
                        }
                        if let subtitle {
                            SettingsInfoLine(info: subtitleInfo) {
                                Text(subtitle)
                                    .font(DS.Typography.body)
                                    .foregroundColor(DS.Colors.textSecondary)
                            }
                        }
                    }
                }
                content
            }
            .padding(28)
            .frame(maxWidth: readingColumnMaximumWidth, alignment: .leading)
            // Center the column in wide windows instead of leaving all the
            // empty space on the right.
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(DS.Colors.background)
    }
}

// MARK: - Shared Card Background

private struct MainAppCardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                    .fill(DS.Colors.surface1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                    .strokeBorder(DS.Colors.borderSubtle, lineWidth: 1)
            )
    }
}

extension View {
    func mainAppCard() -> some View {
        modifier(MainAppCardBackground())
    }
}

// MARK: - Sidebar row

/// The looks of a sidebar row. A selected row wins over a hovered one, so the
/// pointer passing over the open row doesn't change it. `currentArea` is for
/// the footer row of the area that is open (Settings while Settings shows):
/// it is marked in the strong text color without a fill or any blue, because
/// the one selected row is the page inside that area.
enum SidebarRowState {
    case resting
    case hovered
    case selected
    case currentArea

    init(isSelected: Bool, isCurrentArea: Bool = false, isHovered: Bool) {
        if isSelected {
            self = .selected
        } else if isHovered {
            self = .hovered
        } else if isCurrentArea {
            self = .currentArea
        } else {
            self = .resting
        }
    }

    /// The row's words. Never the tertiary text color: it falls under 4.5 to 1
    /// on the hover wash, so any quiet line on a row that takes a fill is
    /// drawn at least this strong while the row is hovered or selected.
    var labelColor: Color {
        switch self {
        case .resting: return DS.Colors.sidebarTextMuted
        case .hovered, .currentArea: return DS.Colors.sidebarText
        case .selected: return DS.Colors.accentSubtleText
        }
    }

    /// The row's leading SF Symbol, and only that: a trailing action glyph
    /// (overview, delete) keeps its own text colors in every state, since a
    /// blue one would read as a link. An Elf's avatar is not an icon and keeps
    /// its own fill.
    var iconColor: Color {
        switch self {
        case .resting: return DS.Colors.sidebarTextMuted
        case .hovered, .currentArea: return DS.Colors.sidebarText
        case .selected: return DS.Colors.accentText
        }
    }

    var fillColor: Color {
        switch self {
        case .resting, .currentArea: return Color.clear
        case .hovered: return DS.Colors.sidebarHover
        case .selected: return DS.Colors.sidebarSelected
        }
    }
}

/// A row on the sidebar, which is the quiet panel, in one of three looks
/// (`SidebarRowState`): resting is a muted label on nothing, hovered the
/// primary label on a faint wash, and selected soft blue with soft-blue text
/// and a blue icon, all at the control radius. The label closure gets the
/// state so the row's own icon can take `iconColor` and any quiet detail can
/// stay readable on the fill.
struct SidebarRowButton<Label: View>: View {
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let label: (_ rowState: SidebarRowState) -> Label

    @State private var isHovered = false

    init(isSelected: Bool, action: @escaping () -> Void, @ViewBuilder label: @escaping (_ rowState: SidebarRowState) -> Label) {
        self.isSelected = isSelected
        self.action = action
        self.label = label
    }

    private var rowState: SidebarRowState {
        SidebarRowState(isSelected: isSelected, isHovered: isHovered)
    }

    var body: some View {
        Button(action: action) {
            label(rowState)
                .foregroundColor(rowState.labelColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                        .fill(rowState.fillColor)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerCursor()
    }
}
