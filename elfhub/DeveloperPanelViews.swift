//
//  DeveloperPanelViews.swift
//  elfhub
//
//  Developer mode's pages (DeveloperMode.swift has the rules): What's new
//  (preview any release from any page, see and set what it remembers, run
//  the real after-update check), Onboarding (the welcome to look at, the
//  real steps in place), Tour, Language and About this build. They share
//  Settings' page and row look. Every button changes only what it names.
//

import Combine
import SwiftUI

struct DeveloperPanelPage: View {
    @ObservedObject var companionManager: CompanionManager
    let developerPage: DeveloperPage

    var body: some View {
        MainAppPage(title: developerPage.displayTitle, subtitle: subtitle, subtitleInfo: nil) {
            switch developerPage {
            case .whatsNew:
                DeveloperWhatsNewContent(companionManager: companionManager, whatsNewPresenter: companionManager.whatsNewPresenter)
            case .onboarding:
                DeveloperOnboardingContent(companionManager: companionManager)
            case .tour:
                DeveloperTourContent(companionManager: companionManager, guidedTutorialController: companionManager.guidedTutorialController)
            case .language:
                DeveloperLanguageContent()
            case .aboutThisBuild:
                DeveloperAboutThisBuildContent(appUpdateController: companionManager.appUpdateController)
            }
        }
        .environment(\.usesSettingsListStyle, true)
        .id(developerPage)
    }

    private var subtitle: String {
        switch developerPage {
        case .whatsNew:
            return String(localized: "Replay each release's walk and set what elfhub remembers.", comment: "Developer mode › What's new: page subtitle.")
        case .onboarding:
            return String(localized: "Show the welcome or any setup step again.", comment: "Developer mode › Onboarding: page subtitle.")
        case .tour:
            return String(localized: "Start, resume or forget the guided tour.", comment: "Developer mode › Tour: page subtitle.")
        case .language:
            return String(localized: "The language elfhub shows and the ones it has.", comment: "Developer mode › Language: page subtitle.")
        case .aboutThisBuild:
            return String(localized: "What this build is and whether it updates itself.", comment: "Developer mode › About this build: page subtitle.")
        }
    }
}

// MARK: - What's new

private struct DeveloperWhatsNewContent: View {
    let companionManager: CompanionManager
    @ObservedObject var whatsNewPresenter: WhatsNewPresenter

    /// Re-read after each button, since the seen store isn't observable.
    @State private var lastSeenVersion: String?
    @State private var checkNowResult: String?

    private var currentVersion: String { CompanionManager.whatsNewCurrentVersion }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(
                title: String(localized: "Releases", comment: "Developer mode › What's new: section title."),
                caption: String(localized: "Previews never record anything as seen.", comment: "Developer mode › What's new: caption of Releases.")
            ) {
                ForEach(Array(WhatsNewCatalog.releases.enumerated()), id: \.element.version) { releaseIndex, release in
                    if releaseIndex > 0 { SettingsRowDivider() }
                    releaseRow(release)
                }
            }

            SettingsSection(
                title: String(localized: "What it remembers", comment: "Developer mode › What's new: section title."),
                caption: recordsAreWritable
                    ? String(
                        localized: "This build shows What's new as version \(currentVersion).",
                        comment: "Developer mode › What's new: caption; the version What's new works from."
                    )
                    : String(
                        localized: "With the published id at version 0.0.0, this build keeps no records.",
                        comment: "Developer mode › What's new: caption when this build may not save What's new's records; its buttons are off."
                    )
            ) {
                SettingsLabeledRow(
                    title: String(localized: "Last seen", comment: "Developer mode › What's new: row title; the last version recorded as seen."),
                    detail: lastSeenVersion ?? String(localized: "Never seen", comment: "Developer mode › What's new: no version recorded as seen.")
                ) {
                    Button(String(localized: "Mark current as seen", comment: "Developer mode › What's new: button.")) {
                        whatsNewPresenter.markCurrentVersionSeenForDeveloperMode(currentVersion: currentVersion)
                        readRecords()
                    }
                    .disabled(!recordsAreWritable)
                    .pointerCursor(isEnabled: recordsAreWritable)
                }
                SettingsRowDivider()
                SettingsLabeledRow(
                    title: String(localized: "Walk in progress", comment: "Developer mode › What's new: row title; a walk left part way."),
                    detail: walkInProgressDetail
                ) {
                    EmptyView()
                }
                SettingsRowDivider()
                SettingsLabeledRow(
                    title: String(localized: "Pretend I updated from…", comment: "Developer mode › What's new: row title; sets the last seen version back."),
                    detail: String(localized: "Then press Check now, or relaunch.", comment: "Developer mode › What's new: detail of Pretend I updated from….")
                ) {
                    Menu(String(localized: "Choose", comment: "Developer mode: a menu's button.")) {
                        ForEach(
                            DeveloperWhatsNewTools.versionsToPretendUpdatedFrom(currentVersion: currentVersion, catalog: WhatsNewCatalog.releases),
                            id: \.self
                        ) { earlierVersion in
                            Button(earlierVersion) {
                                whatsNewPresenter.pretendUpdated(fromLastSeenVersion: earlierVersion)
                                readRecords()
                            }
                        }
                        Divider()
                        Button(String(localized: "Never seen", comment: "Developer mode › What's new: no version recorded as seen.")) {
                            whatsNewPresenter.pretendUpdated(fromLastSeenVersion: nil)
                            readRecords()
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(!recordsAreWritable)
                    .pointerCursor(isEnabled: recordsAreWritable)
                }
                SettingsRowDivider()
                SettingsLabeledRow(
                    title: String(localized: "Check now", comment: "Developer mode › What's new: row title and button; runs the after-update check."),
                    detail: checkNowResult ?? String(
                        localized: "Runs the same check as after an update.",
                        comment: "Developer mode › What's new: detail of Check now."
                    )
                ) {
                    Button(String(localized: "Check now", comment: "Developer mode › What's new: row title and button; runs the after-update check.")) {
                        let didShowSheet = companionManager.checkWhatsNewNowForDeveloperMode()
                        checkNowResult = didShowSheet
                            ? nil
                            : String(
                                localized: "Nothing to show now, or it isn't a quiet moment.",
                                comment: "Developer mode › What's new: Check now found no sheet to show."
                            )
                        readRecords()
                    }
                    .pointerCursor()
                }
            }
        }
        .onAppear(perform: readRecords)
        // The sheet's Skip, Done, Esc or a page's button change the records;
        // read on the next turn of the run loop, since @Published announces
        // the change before the records are written.
        .onReceive(whatsNewPresenter.$presentation.receive(on: RunLoop.main)) { _ in readRecords() }
    }

    /// A 0.0.0 build with the published id writes no records
    /// (`WhatsNewRecordKeeping.recordsAreWritable`), so the buttons that set
    /// them are off.
    private var recordsAreWritable: Bool {
        whatsNewPresenter.seenStore.recordsAreWritable
    }

    private func releaseRow(_ release: WhatsNewRelease) -> some View {
        SettingsLabeledRow(
            title: String(localized: "What's new in \(release.version)", comment: "Settings › General: row title; a version such as 0.3.0."),
            detail: Self.pageCountText(of: release)
        ) {
            HStack(spacing: DS.Spacing.sm) {
                Menu(String(localized: "Preview from page…", comment: "Developer mode › What's new: menu of a release's pages.")) {
                    ForEach(Array(release.pages.enumerated()), id: \.offset) { pageIndex, page in
                        Button(String(
                            localized: "\(pageIndex + 1). \(page.title)",
                            comment: "Developer mode › What's new: a page in the menu; its number and title."
                        )) {
                            companionManager.previewWhatsNew(release: release, startPageIndex: pageIndex)
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .pointerCursor()
                Button(String(localized: "Preview from page 1", comment: "Developer mode › What's new: button.")) {
                    companionManager.previewWhatsNew(release: release)
                }
                .pointerCursor()
            }
        }
    }

    private static func pageCountText(of release: WhatsNewRelease) -> String {
        String(localized: "Pages: \(release.pages.count)", comment: "Developer mode › What's new: how many pages a release has.")
    }

    private var walkInProgressDetail: String {
        guard let savedWalk = whatsNewPresenter.savedWalk,
              let newestVersion = WhatsNewPresentationPolicy.newestVersion(of: savedWalk.releases) else {
            return String(localized: "None", comment: "Developer mode: nothing of this kind.")
        }
        return String(
            localized: "\(newestVersion), page \(savedWalk.startPageIndex + 1) of \(savedWalk.shownPages.count)",
            comment: "Developer mode › What's new: a walk left part way; its version, the page it opens at and how many there are."
        )
    }

    private func readRecords() {
        lastSeenVersion = whatsNewPresenter.seenStore.lastSeenVersion
    }
}

// MARK: - Onboarding

private struct DeveloperOnboardingContent: View {
    @ObservedObject var companionManager: CompanionManager

    @State private var chosenStep: OnboardingPane.OnboardingStep = .yourElf

    private var numberedSteps: [OnboardingPane.OnboardingStep] {
        OnboardingPane.OnboardingStep.allCases.filter { $0 != .welcome }
    }

    var body: some View {
        SettingsSection(
            title: String(localized: "Onboarding", comment: "Settings: row title."),
            caption: String(localized: "Steps save real settings, as Redo onboarding does.", comment: "Developer mode › Onboarding: caption.")
        ) {
            SettingsLabeledRow(
                title: String(localized: "Welcome screen", comment: "Developer mode › Onboarding: row title."),
                detail: String(localized: "To look at; nothing changes.", comment: "Developer mode › Onboarding: detail of Welcome screen.")
            ) {
                Button(String(localized: "Show", comment: "Developer mode: button that shows something.")) {
                    companionManager.isShowingWelcomeDeveloperPreview = true
                }
                .pointerCursor()
            }
            SettingsRowDivider()
            SettingsLabeledRow(
                title: String(localized: "Open onboarding at a step", comment: "Developer mode › Onboarding: row title."),
                detail: String(localized: "Leave on the bar at the top puts things back.", comment: "Developer mode › Onboarding: detail.")
            ) {
                HStack(spacing: DS.Spacing.sm) {
                    Picker(String(localized: "Step", comment: "Developer mode › Onboarding: picker of setup steps."), selection: $chosenStep) {
                        ForEach(numberedSteps, id: \.self) { onboardingStep in
                            Text(String(
                                localized: "\(onboardingStep.rawValue). \(onboardingStep.title)",
                                comment: "Developer mode › Onboarding: a setup step; its number and name."
                            ))
                            .tag(onboardingStep)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .pointerCursor()
                    Button(String(localized: "Open", comment: "Developer mode: button that opens something.")) {
                        companionManager.startOnboardingDeveloperPreview(atStep: chosenStep)
                    }
                    .pointerCursor()
                }
            }
        }
    }
}

// MARK: - Tour

private struct DeveloperTourContent: View {
    let companionManager: CompanionManager
    @ObservedObject var guidedTutorialController: GuidedTutorialController

    var body: some View {
        SettingsSection(title: String(localized: "Tour", comment: "Sidebar row: the guided tour.")) {
            SettingsLabeledRow(
                title: String(localized: "Saved progress", comment: "Developer mode › Tour: row title."),
                detail: guidedTutorialController.hasProgressToResume
                    ? String(localized: "A tour was left part way.", comment: "Developer mode › Tour: the tour has progress to resume.")
                    : String(localized: "None", comment: "Developer mode: nothing of this kind.")
            ) {
                HStack(spacing: DS.Spacing.sm) {
                    Button(String(localized: "Reset progress", comment: "Developer mode › Tour: button.")) {
                        guidedTutorialController.resetSavedProgress()
                    }
                    .disabled(guidedTutorialController.isActive || !guidedTutorialController.hasProgressToResume)
                    .pointerCursor(isEnabled: !guidedTutorialController.isActive && guidedTutorialController.hasProgressToResume)
                    Button(String(localized: "Resume", comment: "Developer mode › Tour: button.")) {
                        companionManager.resumeGuidedTutorial()
                    }
                    .disabled(!guidedTutorialController.hasProgressToResume)
                    .pointerCursor(isEnabled: guidedTutorialController.hasProgressToResume)
                    Button(String(localized: "Start", comment: "Developer mode › Tour: button; starts the tour from its introduction.")) {
                        companionManager.startGuidedTutorial()
                    }
                    .pointerCursor()
                }
            }
        }
    }
}

// MARK: - Language

private struct DeveloperLanguageContent: View {
    @State private var chosenLanguageName = ""
    @State private var shownLocalizationCode = ""

    /// "en, es, hi".
    private var availableLocalizationCodesList: String {
        AppLanguageCatalog.availableLocalizationCodes(bundleLocalizations: Bundle.main.localizations).joined(separator: ", ")
    }

    var body: some View {
        SettingsSection(
            title: String(localized: "Language", comment: "Settings › General: row title; the language elfhub's own text is shown in."),
            caption: String(localized: "Pick a language in Settings › General.", comment: "Developer mode › Language: caption.")
        ) {
            SettingsLabeledRow(
                title: String(localized: "Chosen", comment: "Developer mode › Language: row title; the language picked for elfhub."),
                detail: chosenLanguageName
            ) { EmptyView() }
            SettingsRowDivider()
            SettingsLabeledRow(
                title: String(localized: "Shown now", comment: "Developer mode › Language: row title; the localization in use."),
                detail: shownLocalizationCode
            ) { EmptyView() }
            SettingsRowDivider()
            SettingsLabeledRow(
                title: String(localized: "Available", comment: "Developer mode › Language: row title; the app's localizations."),
                detail: availableLocalizationCodesList
            ) { EmptyView() }
            SettingsRowDivider()
            SettingsLabeledRow(
                title: String(localized: "Test long or untranslated text", comment: "Developer mode › Language: row title."),
                detail: String(
                    localized: "In the scheme's Options, set App Language to a pseudo-language.",
                    comment: "Developer mode › Language: detail; Xcode's scheme options."
                ),
                info: String(
                    localized: "Xcode › Product › Scheme › Edit Scheme › Run › Options › App Language offers Double-Length, Right-to-Left and Accented pseudo-languages. Show non-localized strings marks text that isn't in the catalog.",
                    comment: "Developer mode › Language: full explanation of the scheme's language options."
                )
            ) { EmptyView() }
        }
        .onAppear {
            let languageStore = AppLanguagePreferenceStore.forThisApp()
            switch languageStore.currentChoice {
            case .system:
                chosenLanguageName = String(localized: "System", comment: "Developer mode › Language: elfhub follows the Mac's languages.")
            case .localization(let localizationCode):
                chosenLanguageName = AppLanguageCatalog.ownLanguageName(forLocalizationCode: localizationCode)
            }
            shownLocalizationCode = Bundle.main.preferredLocalizations.first ?? ""
        }
    }
}

// MARK: - About this build

private struct DeveloperAboutThisBuildContent: View {
    @ObservedObject var appUpdateController: AppUpdateController

    private var shortVersionText: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private var bundleIdentifierText: String {
        Bundle.main.bundleIdentifier ?? ""
    }

    private var buildNumberText: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
    }

    var body: some View {
        SettingsSection(title: String(localized: "This build", comment: "Developer mode › About this build: section title.")) {
            SettingsLabeledRow(
                title: String(localized: "Version", comment: "Developer mode › About this build: row title."),
                detail: shortVersionText
            ) { EmptyView() }
            SettingsRowDivider()
            SettingsLabeledRow(
                title: String(localized: "Build", comment: "Developer mode › About this build: row title; the build number."),
                detail: buildNumberText
            ) { EmptyView() }
            SettingsRowDivider()
            SettingsLabeledRow(
                title: String(localized: "Bundle ID", comment: "Developer mode › About this build: row title."),
                detail: bundleIdentifierText
            ) { EmptyView() }
            SettingsRowDivider()
            SettingsLabeledRow(
                title: String(localized: "Updates (Sparkle)", comment: "Developer mode › About this build: row title."),
                detail: sparkleDetail
            ) { EmptyView() }
        }
    }

    private var sparkleDetail: String {
        guard appUpdateController.isUpdatingAvailable else {
            return String(localized: "Off: only the published app updates.", comment: "Developer mode › About this build: Sparkle is off in this build.")
        }
        return appUpdateController.automaticallyChecksForUpdates
            ? String(localized: "On, checking daily.", comment: "Developer mode › About this build: Sparkle checks for updates every day.")
            : String(localized: "On, daily check switched off.", comment: "Developer mode › About this build: Sparkle is on but its daily check is off.")
    }
}

// MARK: - The preview bar

/// "Developer preview · Leave", over the welcome or onboarding shown again
/// from Developer mode.
struct DeveloperPreviewBar: View {
    let onLeave: () -> Void

    var body: some View {
        HStack(spacing: DS.Spacing.md) {
            Image(systemName: "hammer")
                .foregroundColor(DS.Colors.textSecondary)
                .accessibilityHidden(true)
            Text(String(localized: "Developer preview", comment: "Developer mode: the bar over a previewed welcome or onboarding."))
                .font(DS.Typography.interface(size: 13, weight: .medium))
                .foregroundColor(DS.Colors.textPrimary)
            Button(String(localized: "Leave", comment: "Developer mode: leaves a preview of the welcome or onboarding.")) {
                onLeave()
            }
            .buttonStyle(DSButtonStyle(kind: .secondary, size: .small))
            .pointerCursor()
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                .fill(DS.Colors.surface1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                .stroke(DS.Colors.borderSubtle, lineWidth: 1)
        )
        .dsShadow(.medium)
        .accessibilityElement(children: .contain)
    }
}
