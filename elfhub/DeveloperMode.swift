//
//  DeveloperMode.swift
//  elfhub
//
//  Developer mode: a sidebar mode, like Settings, whose pages replay the
//  onboarding, the tour and every release's What's new, and show what this
//  build is (DeveloperPanelViews.swift draws them). It is always there in
//  Xcode and contributor builds (any bundle id but the published app's) and
//  hidden in the published app until its hidden switch — Option-click the
//  version line in About elfhub — turns it on. The unit-test host never
//  shows it.
//
//  It adds no network request and touches no key, chat or Elf: it changes
//  only the presentation state its buttons name (What's new's records, the
//  tour's saved progress, onboarding shown again in place).
//
//  This file holds the rules, all testable: when it's available
//  (`DeveloperModeAvailability`), its pages (`DeveloperPage`) and the
//  onboarding preview's save and restore (`OnboardingDeveloperPreview`).
//

import Foundation

// MARK: - When it's there

enum DeveloperModeAvailability {
    /// The hidden switch's UserDefaults key (About elfhub's version line,
    /// Option-click).
    static let hiddenSwitchDefaultsKey = "developerModeEnabled"

    /// Available in every build but the published app's, or there once the
    /// hidden switch is on; never in the unit-test host, whose windows the
    /// snapshot tests draw.
    static func isAvailable(bundleIdentifier: String?, hiddenSwitchIsOn: Bool, isRunningUnitTests: Bool) -> Bool {
        guard !isRunningUnitTests else { return false }
        return bundleIdentifier != AppUpdatePolicy.publishedAppBundleIdentifier || hiddenSwitchIsOn
    }

    /// This app's, now: its bundle id and the hidden switch in its defaults.
    static var isAvailableInThisApp: Bool {
        isAvailable(
            bundleIdentifier: Bundle.main.bundleIdentifier,
            hiddenSwitchIsOn: UserDefaults.standard.bool(forKey: hiddenSwitchDefaultsKey),
            isRunningUnitTests: CompanionManager.isRunningUnitTests
        )
    }

    /// Leave from the onboarding preview: back to Developer mode's Onboarding
    /// page while Developer mode is there, else the chat.
    static func sectionAfterLeavingOnboardingPreview(isDeveloperModeAvailable: Bool) -> MainAppSection {
        isDeveloperModeAvailable ? .developer(.onboarding) : .chat
    }

    /// What the detail pane shows for the selected section: a Developer page
    /// only while Developer mode is there (its hidden switch can go off
    /// while one shows), else the chat.
    static func sectionShownInDetail(selectedSection: MainAppSection, isDeveloperModeAvailable: Bool) -> MainAppSection {
        if selectedSection.isDeveloper && !isDeveloperModeAvailable { return .chat }
        return selectedSection
    }

    /// Whether this build shows Developer mode only after the hidden switch
    /// (the published app's bundle id).
    static func needsHiddenSwitch(bundleIdentifier: String?) -> Bool {
        bundleIdentifier == AppUpdatePolicy.publishedAppBundleIdentifier
    }
}

// MARK: - Its pages

/// The pages of Developer mode's sidebar, in its order.
enum DeveloperPage: String, CaseIterable, Identifiable, Hashable {
    case whatsNew
    case onboarding
    case tour
    case language
    case aboutThisBuild

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .whatsNew:
            return String(localized: "What's new", comment: "Developer mode: page title; the What's new walks of each release.")
        case .onboarding:
            return String(localized: "Onboarding", comment: "Settings: row title.")
        case .tour:
            return String(localized: "Tour", comment: "Sidebar row: the guided tour.")
        case .language:
            return String(localized: "Language", comment: "Settings › General: row title; the language elfhub's own text is shown in.")
        case .aboutThisBuild:
            return String(localized: "About this build", comment: "Developer mode: page title; version, bundle id and updates of this build.")
        }
    }

    var systemImageName: String {
        switch self {
        case .whatsNew: return "sparkles"
        case .onboarding: return "list.number"
        case .tour: return "graduationcap"
        case .language: return "character.bubble"
        case .aboutThisBuild: return "info.circle"
        }
    }
}

// MARK: - Onboarding shown again in place

/// Developer mode's "Open onboarding at step …": the real onboarding, in
/// place, from a chosen step, with a "Developer preview · Leave" bar.
/// Starting it remembers the step setup would resume at and turns
/// `hasCompletedOnboarding` off; leaving turns it back on and puts the step
/// back. The record lives in UserDefaults, so a quit in the middle is undone
/// at the next launch instead of leaving elfhub in setup. The steps still
/// save real settings, as Redo onboarding's do.
struct OnboardingDeveloperPreview {
    /// The record that a preview is running, and the resume step to put back.
    static let runningPreviewDefaultsKey = "developerOnboardingPreview"
    /// CompanionManager's own key for whether onboarding was finished.
    static let hasCompletedOnboardingDefaultsKey = "hasCompletedOnboarding"

    /// What was there before the preview began.
    struct SavedState: Codable, Equatable {
        /// The step onboarding would have resumed at; nil when none was saved.
        var resumeStep: Int?
    }

    let userDefaults: UserDefaults

    var isRunning: Bool {
        userDefaults.data(forKey: Self.runningPreviewDefaultsKey) != nil
    }

    /// Shows onboarding again at `step` (a numbered step, 1 and up). Only
    /// after onboarding is done, and never over a preview already running.
    @discardableResult
    func start(atStep step: OnboardingPane.OnboardingStep) -> Bool {
        guard !isRunning,
              userDefaults.bool(forKey: Self.hasCompletedOnboardingDefaultsKey),
              step != .welcome else { return false }
        let savedResumeStep = userDefaults.object(forKey: OnboardingPane.resumeStepDefaultsKey) as? Int
        guard let encodedState = try? JSONEncoder().encode(SavedState(resumeStep: savedResumeStep)) else { return false }
        userDefaults.set(encodedState, forKey: Self.runningPreviewDefaultsKey)
        userDefaults.set(step.rawValue, forKey: OnboardingPane.resumeStepDefaultsKey)
        userDefaults.set(false, forKey: Self.hasCompletedOnboardingDefaultsKey)
        return true
    }

    /// Leave (or the next launch after a quit mid-preview): onboarding is
    /// done again and the resume step is what it was.
    @discardableResult
    func leave() -> Bool {
        guard let storedData = userDefaults.data(forKey: Self.runningPreviewDefaultsKey) else { return false }
        let savedState = (try? JSONDecoder().decode(SavedState.self, from: storedData)) ?? SavedState(resumeStep: nil)
        if let resumeStep = savedState.resumeStep {
            userDefaults.set(resumeStep, forKey: OnboardingPane.resumeStepDefaultsKey)
        } else {
            userDefaults.removeObject(forKey: OnboardingPane.resumeStepDefaultsKey)
        }
        userDefaults.set(true, forKey: Self.hasCompletedOnboardingDefaultsKey)
        userDefaults.removeObject(forKey: Self.runningPreviewDefaultsKey)
        return true
    }

    /// Finish pressed during the preview: onboarding really finished, so
    /// only the record goes.
    func forgetAfterFinish() {
        userDefaults.removeObject(forKey: Self.runningPreviewDefaultsKey)
    }
}

// MARK: - What's new's tools

enum DeveloperWhatsNewTools {
    /// "Pretend I updated from…"'s versions: the one assumed for upgraders
    /// from before What's new and every release in the catalog older than
    /// this one, newest first (the menu adds "Never seen").
    static func versionsToPretendUpdatedFrom(currentVersion: String, catalog: [WhatsNewRelease]) -> [String] {
        guard let currentAppVersion = AppVersion(currentVersion) else { return [] }
        let candidateVersions = catalog.map(\.version) + [WhatsNewPresentationPolicy.lastSeenVersionAssumedForUpgradersFromBeforeWhatsNew]
        var earlierVersions: [(appVersion: AppVersion, versionText: String)] = []
        for candidateVersion in candidateVersions {
            guard let candidateAppVersion = AppVersion(candidateVersion), candidateAppVersion < currentAppVersion,
                  !earlierVersions.contains(where: { $0.appVersion == candidateAppVersion }) else { continue }
            earlierVersions.append((candidateAppVersion, candidateVersion))
        }
        return earlierVersions.sorted { $0.appVersion > $1.appVersion }.map(\.versionText)
    }
}
