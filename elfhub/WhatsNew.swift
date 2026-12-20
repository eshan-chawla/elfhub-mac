//
//  WhatsNew.swift
//  elfhub
//
//  What's new: a short, curated walk through a release, shown once to
//  someone who updated from an older version (never to a new install:
//  finishing onboarding marks the version seen). Each page says what changed
//  in plain words and can offer a way to try it — an example put into the
//  composer, unsent; a Settings page; an `elfhub://` destination; the tour —
//  or a setup step shown inline (the app's language, reloading the browser
//  extension).
//
//  This file holds the model and the rules, all pure: `AppVersion`, the
//  pages (`WhatsNewRelease`, `WhatsNewPage`, `WhatsNewAction`,
//  `WhatsNewSetupStep`), which releases to show (`WhatsNewPresentationPolicy`)
//  and the version last seen (`WhatsNewSeenStore`); then showing it: one
//  showing of the sheet (`WhatsNewPresentation`), the quiet moment it waits
//  for (`WhatsNewQuietMomentFacts`) and `WhatsNewPresenter`, which
//  CompanionManager owns. The pages themselves are in WhatsNewCatalog.swift,
//  one entry per release; the sheet is WhatsNewSheet.swift.
//

import Combine
import Foundation

// MARK: - Versions

/// A version as the app's CFBundleShortVersionString writes it: numbers
/// separated by dots ("0.3.0"). Trailing zeros don't count, so "0.3" and
/// "0.3.0" are the same version. Anything else ("0.3.0-beta", "unknown")
/// reads as no version at all, which What's new treats as never newer.
struct AppVersion: Comparable, Hashable, CustomStringConvertible {
    /// The numbers, without trailing zeros (at least one number is kept).
    let numberParts: [Int]

    /// What Xcode and contributor builds carry: the project's own
    /// MARKETING_VERSION. scripts/release.sh passes the real version.
    static let developmentBuildVersionText = "0.0.0"

    private static let asciiDigits = CharacterSet(charactersIn: "0123456789")

    init?(_ versionText: String) {
        let trimmedVersionText = versionText.trimmingCharacters(in: .whitespaces)
        guard !trimmedVersionText.isEmpty else { return nil }
        var parsedNumberParts: [Int] = []
        for numberText in trimmedVersionText.split(separator: ".", omittingEmptySubsequences: false) {
            // ASCII digits only: no sign, no letters, no other scripts' digits.
            guard !numberText.isEmpty,
                  numberText.unicodeScalars.allSatisfy({ Self.asciiDigits.contains($0) }),
                  let number = Int(numberText) else { return nil }
            parsedNumberParts.append(number)
        }
        while parsedNumberParts.count > 1, parsedNumberParts.last == 0 {
            parsedNumberParts.removeLast()
        }
        self.numberParts = parsedNumberParts
    }

    /// A build that wasn't made by the release script (0.0.0).
    var isDevelopmentBuild: Bool {
        numberParts == [0]
    }

    var description: String {
        numberParts.map(String.init).joined(separator: ".")
    }

    static func < (leftVersion: AppVersion, rightVersion: AppVersion) -> Bool {
        let partCount = max(leftVersion.numberParts.count, rightVersion.numberParts.count)
        for partIndex in 0..<partCount {
            let leftNumber = partIndex < leftVersion.numberParts.count ? leftVersion.numberParts[partIndex] : 0
            let rightNumber = partIndex < rightVersion.numberParts.count ? rightVersion.numberParts[partIndex] : 0
            if leftNumber != rightNumber { return leftNumber < rightNumber }
        }
        return false
    }

    /// This app's own version text, from its Info.plist.
    static var currentBundleVersionText: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }
}

// MARK: - Pages

/// A setup a page offers inline, under its words. Add a case for a new kind
/// of setup a later release needs; WhatsNewSheet.swift shows each one.
enum WhatsNewSetupStep: Hashable {
    /// Choose the language elfhub's own text is in.
    case appLanguage
    /// Reload elfhub's browser extension so the version this release ships
    /// takes effect (the same list and Reload button as Settings).
    case reloadBrowserExtension
}

/// What a page's button does. None of them sends anything: trying a feature
/// only puts an example into the composer, for the user to send or not.
enum WhatsNewAction: Equatable {
    /// Puts these words into a new chat's composer, unsent. English, as the
    /// app's matchers read requests in English (a request for background
    /// work is one); the model reads any language.
    case tryInChat(exampleWords: String)
    /// Opens a Settings page.
    case openSettings(SettingsCategory)
    /// Opens a page the way an `elfhub://` link would (ElfhubLinkRouter.swift).
    case openLink(ElfhubLinkDestination)
    /// Starts the tour from its introduction.
    case startTour
    /// A setup shown inline on the page, not a button.
    case setup(WhatsNewSetupStep)

    var isSetupStep: Bool {
        if case .setup = self { return true }
        return false
    }
}

/// One page of a release's What's new: a symbol, a title, a few sentences,
/// and what the user can do from it.
struct WhatsNewPage: Identifiable, Equatable {
    /// Stable and unique across releases: "<version>.<name>".
    let id: String
    /// An SF Symbol's name.
    let symbolName: String
    let title: String
    let body: String
    let actions: [WhatsNewAction]
}

/// One release's pages.
struct WhatsNewRelease: Identifiable, Equatable {
    /// The version as released ("0.3.0").
    let version: String
    let pages: [WhatsNewPage]

    var id: String { version }
}

// MARK: - Which releases to show

enum WhatsNewPresentationPolicy {
    /// More than this at once is a manual, not a "what's new": the newest
    /// releases' pages come first and the rest are left out.
    static let maximumPagesShownAtOnce = 10

    /// Versions before What's new never recorded one as seen. Someone who
    /// finished onboarding without a recorded version came from 0.2.0 or
    /// earlier (a new install records it when onboarding ends).
    static let lastSeenVersionAssumedForUpgradersFromBeforeWhatsNew = "0.2.0"

    /// The releases to walk through, newest first: none before onboarding
    /// is done; otherwise every release in the catalog that is newer than
    /// the last one seen and not newer than this app, with pages, at most
    /// `maximumPagesShownAtOnce` pages in all. A version that can't be read
    /// shows nothing; a seen version that can't be read counts as missing.
    static func releasesToShow(
        currentVersion: String,
        lastSeenVersion: String?,
        hasCompletedOnboarding: Bool,
        catalog: [WhatsNewRelease]
    ) -> [WhatsNewRelease] {
        guard hasCompletedOnboarding, let currentAppVersion = AppVersion(currentVersion) else { return [] }
        let assumedLastSeenAppVersion = AppVersion(lastSeenVersionAssumedForUpgradersFromBeforeWhatsNew)!
        let lastSeenAppVersion = lastSeenVersion.flatMap(AppVersion.init) ?? assumedLastSeenAppVersion

        let releasesNewerThanLastSeen = catalog
            .compactMap { release -> (appVersion: AppVersion, release: WhatsNewRelease)? in
                guard let releaseAppVersion = AppVersion(release.version), !release.pages.isEmpty else { return nil }
                return (releaseAppVersion, release)
            }
            .filter { $0.appVersion > lastSeenAppVersion && $0.appVersion <= currentAppVersion }
            .sorted { $0.appVersion > $1.appVersion }
            .map(\.release)

        var releasesWithinThePageLimit: [WhatsNewRelease] = []
        var pagesLeft = maximumPagesShownAtOnce
        for release in releasesNewerThanLastSeen where pagesLeft > 0 {
            let pagesKept = Array(release.pages.prefix(pagesLeft))
            releasesWithinThePageLimit.append(WhatsNewRelease(version: release.version, pages: pagesKept))
            pagesLeft -= pagesKept.count
        }
        return releasesWithinThePageLimit
    }

    /// The version to record as seen once these releases were shown.
    static func newestVersion(of releases: [WhatsNewRelease]) -> String? {
        releases
            .compactMap { release in AppVersion(release.version).map { (appVersion: $0, version: release.version) } }
            .max { $0.appVersion < $1.appVersion }?
            .version
    }

    /// The version What's new works from. A development build (0.0.0)
    /// counts as the newest release in the catalog, so an Xcode build shows
    /// what an upgrader to that release would see; a released build is its
    /// own version.
    static func effectiveCurrentVersion(bundleShortVersion: String, catalog: [WhatsNewRelease]) -> String {
        guard let bundleAppVersion = AppVersion(bundleShortVersion), bundleAppVersion.isDevelopmentBuild else {
            return bundleShortVersion
        }
        return newestVersion(of: catalog) ?? bundleShortVersion
    }

    /// The release that Settings › General and the Support sheet open again:
    /// the newest one with pages that this app is (a patch release without
    /// pages reopens the release it belongs to).
    static func releaseToReopen(currentVersion: String, catalog: [WhatsNewRelease]) -> WhatsNewRelease? {
        guard let currentAppVersion = AppVersion(currentVersion) else { return nil }
        return catalog
            .compactMap { release -> (appVersion: AppVersion, release: WhatsNewRelease)? in
                guard let releaseAppVersion = AppVersion(release.version),
                      !release.pages.isEmpty,
                      releaseAppVersion <= currentAppVersion else { return nil }
                return (releaseAppVersion, release)
            }
            .max { $0.appVersion < $1.appVersion }?
            .release
    }
}

// MARK: - The version last seen

/// Where What's new keeps its records, and whether this build may write
/// them at all.
enum WhatsNewRecordKeeping {
    /// The unit-test host's own suite, emptied each time it's made: the test
    /// host never reads or writes the app's defaults.
    static let unitTestHostSuiteName = "elfhub-unit-test-host-whats-new"

    /// The app's own defaults, or in the unit-test host a throwaway suite.
    static func userDefaultsForThisApp(isRunningUnitTests: Bool) -> UserDefaults {
        guard isRunningUnitTests, let unitTestHostUserDefaults = UserDefaults(suiteName: unitTestHostSuiteName) else {
            return .standard
        }
        unitTestHostUserDefaults.removePersistentDomain(forName: unitTestHostSuiteName)
        return unitTestHostUserDefaults
    }

    /// A contributor's build without Config/Local.xcconfig carries the
    /// published app's bundle id, and so its defaults, at version 0.0.0 (which
    /// counts as the newest catalog release). Recording that build's What's
    /// new as seen would hide a release the published app hasn't shown yet,
    /// so such a build never writes What's new's records.
    static func recordsAreWritable(bundleShortVersion: String, bundleIdentifier: String?) -> Bool {
        let isDevelopmentBuild = AppVersion(bundleShortVersion)?.isDevelopmentBuild ?? false
        return !(isDevelopmentBuild && bundleIdentifier == AppUpdatePolicy.publishedAppBundleIdentifier)
    }

    /// Whether this running app may write What's new's records.
    static var thisAppsRecordsAreWritable: Bool {
        recordsAreWritable(bundleShortVersion: AppVersion.currentBundleVersionText, bundleIdentifier: Bundle.main.bundleIdentifier)
    }
}

/// The newest version whose What's new was shown (or skipped), kept in
/// UserDefaults. It only moves forward. The unit tests give it a throwaway
/// defaults suite.
struct WhatsNewSeenStore {
    static let lastSeenVersionDefaultsKey = "whatsNewLastSeenVersion"

    let userDefaults: UserDefaults
    /// False for a build that must not write What's new's records
    /// (`WhatsNewRecordKeeping.recordsAreWritable`): every write is skipped.
    let recordsAreWritable: Bool

    init(userDefaults: UserDefaults, recordsAreWritable: Bool = true) {
        self.userDefaults = userDefaults
        self.recordsAreWritable = recordsAreWritable
    }

    var lastSeenVersion: String? {
        userDefaults.string(forKey: Self.lastSeenVersionDefaultsKey)
    }

    /// Records a version as seen, unless it reads as no version or an
    /// equal or newer one is already recorded.
    func markSeen(version: String) {
        guard recordsAreWritable, let newAppVersion = AppVersion(version) else { return }
        if let recordedAppVersion = lastSeenVersion.flatMap(AppVersion.init), recordedAppVersion >= newAppVersion {
            return
        }
        userDefaults.set(version, forKey: Self.lastSeenVersionDefaultsKey)
    }

    /// A new install's onboarding already showed this version as it is, so
    /// its What's new would only repeat it: the version counts as seen.
    func markCurrentVersionSeenAtTheEndOfOnboarding(currentVersion: String) {
        markSeen(version: currentVersion)
    }
}

// MARK: - Showing it

/// One showing of the What's new sheet.
struct WhatsNewPresentation: Identifiable, Equatable {
    /// How the sheet came to open.
    enum Reason: Equatable {
        /// At a quiet moment after an update: the releases the user hasn't seen.
        case afterUpdate
        /// The user opened it again (Settings › General, Support).
        case reopenedByUser
        /// Developer mode's preview: never recorded as seen.
        case developerPreview
    }

    /// A page with the release it belongs to.
    struct ShownPage: Identifiable, Equatable {
        let releaseVersion: String
        let page: WhatsNewPage

        var id: String { page.id }
    }

    let id = UUID()
    /// Newest first.
    let releases: [WhatsNewRelease]
    let reason: Reason

    /// Closing an update's or a reopened sheet records its newest release
    /// as seen; a preview changes nothing.
    var marksSeenWhenClosed: Bool {
        reason != .developerPreview
    }

    /// Every page, newest release first, in each release's order.
    var shownPages: [ShownPage] {
        releases.flatMap { release in
            release.pages.map { page in ShownPage(releaseVersion: release.version, page: page) }
        }
    }
}

/// What's going on when the main window shows, as What's new's quiet-moment
/// check reads it.
struct WhatsNewQuietMomentFacts: Equatable {
    /// Onboarding is done and the permissions the active modes need are
    /// granted, so the window shows the app, not setup.
    var isSetupComplete: Bool
    var isTourActive: Bool
    /// A typed or spoken reply is on its way, or push-to-talk is listening.
    var isReplyRunning: Bool
    /// The screen agent or an approved screen step is working.
    var isScreenWorkRunning: Bool
    /// Hands-free is listening for the user, who isn't looking at the window.
    var isHandsFreeOn: Bool
    /// Another sheet (Support, an Elf's settings, an import) is open.
    var isAnotherSheetOpen: Bool

    /// The sheet would interrupt none of these.
    var allowsShowingWhatsNew: Bool {
        isSetupComplete && !isTourActive && !isReplyRunning && !isScreenWorkRunning && !isHandsFreeOn && !isAnotherSheetOpen
    }
}

extension WhatsNewQuietMomentFacts {
    /// From the facts "Relaunch now" reads (CompanionManager's
    /// `appRelaunchAvailability`), so the two never disagree about what's
    /// running. A background task runs on its own and doesn't hold What's
    /// new back.
    init(isSetupComplete: Bool, isAnotherSheetOpen: Bool, appActivity: AppRelaunchAvailability) {
        self.init(
            isSetupComplete: isSetupComplete,
            isTourActive: appActivity.isTourActive,
            isReplyRunning: appActivity.isReplyRunning,
            isScreenWorkRunning: appActivity.isScreenWorkRunning,
            isHandsFreeOn: appActivity.isHandsFreeOn,
            isAnotherSheetOpen: isAnotherSheetOpen
        )
    }
}

/// What a page's button reaches in the app, as closures so the tests can
/// stand in for it. None of them sends anything.
struct WhatsNewActionHost {
    /// Puts the words into a new chat's composer, unsent, and shows it.
    var placeExampleInComposer: (_ exampleWords: String) -> Void
    var showSettingsPage: (SettingsCategory) -> Void
    /// The normal `elfhub://` path, which waits until elfhub has started.
    var openElfhubLink: (URL) -> Void
    var startTour: () -> Void
    var bringMainWindowForward: () -> Void
}

/// Holds the releases waiting to be shown and the sheet that's open, and
/// records what was seen. CompanionManager owns one; MainAppView shows its
/// `presentation` as a sheet.
@MainActor
final class WhatsNewPresenter: ObservableObject {
    /// The sheet to show; nil when none is open.
    @Published private(set) var presentation: WhatsNewPresentation?
    /// The releases this launch found unseen, until they are shown.
    private(set) var pendingReleases: [WhatsNewRelease]
    let seenStore: WhatsNewSeenStore
    /// The presentation the sheet last appeared with. While SwiftUI swaps
    /// one presentation for another it may report the old sheet gone; that
    /// must not close the new one.
    private(set) var presentationIdentifierOnScreen: UUID?

    init(pendingReleases: [WhatsNewRelease], seenStore: WhatsNewSeenStore) {
        self.pendingReleases = pendingReleases
        self.seenStore = seenStore
    }

    /// At a quiet moment, shows the releases waiting since launch, once.
    /// Releases recorded as seen since launch (onboarding redone and
    /// finished) are dropped first. Returns whether the sheet opened.
    @discardableResult
    func showPendingReleasesIfQuiet(_ quietMomentFacts: WhatsNewQuietMomentFacts) -> Bool {
        dropPendingReleasesNoNewerThan(seenStore.lastSeenVersion)
        guard !pendingReleases.isEmpty, presentation == nil, quietMomentFacts.allowsShowingWhatsNew else { return false }
        presentation = WhatsNewPresentation(releases: pendingReleases, reason: .afterUpdate)
        pendingReleases = []
        return true
    }

    /// Opens one release again, from page 1 (Settings › General, Support).
    /// A sheet already open is closed first, as Skip would.
    func reopen(_ release: WhatsNewRelease) {
        close()
        presentation = WhatsNewPresentation(releases: [release], reason: .reopenedByUser)
    }

    /// Opens one release from page 1 without recording anything as seen
    /// (Developer mode). A sheet already open is closed first, as Skip would.
    func preview(_ release: WhatsNewRelease) {
        close()
        presentation = WhatsNewPresentation(releases: [release], reason: .developerPreview)
    }

    /// Skip, Done, Esc or a page's button: closes the sheet and, unless it
    /// was a preview, records its newest release as seen (and forgets
    /// releases still waiting that are no newer).
    func close() {
        guard let closedPresentation = presentation else { return }
        presentation = nil
        guard closedPresentation.marksSeenWhenClosed,
              let newestShownVersion = WhatsNewPresentationPolicy.newestVersion(of: closedPresentation.releases) else { return }
        seenStore.markSeen(version: newestShownVersion)
        dropPendingReleasesNoNewerThan(newestShownVersion)
    }

    /// Another sheet (Support, an Elf's settings, an import) is about to
    /// open, and a window shows one sheet at a time: What's new steps aside
    /// without being recorded as seen. An update's releases wait for the
    /// next quiet moment again; a reopened sheet or a preview just closes.
    func setAsideForAnotherSheet() {
        guard let setAsidePresentation = presentation else { return }
        presentation = nil
        if setAsidePresentation.reason == .afterUpdate {
            pendingReleases = setAsidePresentation.releases + pendingReleases
        }
    }

    /// The sheet appeared showing this presentation.
    func noteSheetAppeared(presentationIdentifier: UUID) {
        presentationIdentifierOnScreen = presentationIdentifier
    }

    /// SwiftUI reported the sheet gone (its binding was set to nil): closes
    /// it as Skip would, but only when the sheet that went away is the one
    /// open now, never the one replacing it.
    func closeBecauseTheSheetWentAway() {
        guard let presentation, presentation.id == presentationIdentifierOnScreen else { return }
        close()
    }

    /// Onboarding finished (a new install, or onboarding redone): this
    /// version counts as seen and nothing waits any more.
    func noteOnboardingCompleted(currentVersion: String) {
        seenStore.markCurrentVersionSeenAtTheEndOfOnboarding(currentVersion: currentVersion)
        pendingReleases = []
    }

    /// A page's button: closes the sheet (recording it seen unless it's a
    /// preview), then goes where the button says. Before setup is done there
    /// is no chat, Settings or tour to go to, so the window only comes
    /// forward. A setup step is inline on its page and changes nothing here.
    func perform(_ whatsNewAction: WhatsNewAction, hasCompletedOnboarding: Bool, host: WhatsNewActionHost) {
        if whatsNewAction.isSetupStep { return }
        close()
        switch whatsNewAction {
        case .openLink(let elfhubLinkDestination):
            // The link path checks onboarding and waits for elfhub to start.
            if let linkURL = ElfhubLinkRouter.linkURL(for: elfhubLinkDestination) {
                host.openElfhubLink(linkURL)
            } else {
                host.bringMainWindowForward()
            }
            return
        case .tryInChat, .openSettings, .startTour, .setup:
            break
        }
        guard hasCompletedOnboarding else {
            host.bringMainWindowForward()
            return
        }
        switch whatsNewAction {
        case .tryInChat(let exampleWords):
            host.placeExampleInComposer(exampleWords)
        case .openSettings(let settingsCategory):
            host.showSettingsPage(settingsCategory)
        case .startTour:
            host.startTour()
        case .openLink, .setup:
            break
        }
    }

    /// Forgets waiting releases at or below a version (one that can't be
    /// read is forgotten too); nothing when no version is given.
    private func dropPendingReleasesNoNewerThan(_ versionText: String?) {
        guard let versionText, let appVersion = AppVersion(versionText) else { return }
        pendingReleases.removeAll { pendingRelease in
            AppVersion(pendingRelease.version).map { $0 <= appVersion } ?? true
        }
    }
}
