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

/// The newest version whose What's new was shown (or skipped), kept in
/// UserDefaults. It only moves forward. The unit tests give it a throwaway
/// defaults suite.
struct WhatsNewSeenStore {
    static let lastSeenVersionDefaultsKey = "whatsNewLastSeenVersion"

    let userDefaults: UserDefaults

    var lastSeenVersion: String? {
        userDefaults.string(forKey: Self.lastSeenVersionDefaultsKey)
    }

    /// Records a version as seen, unless it reads as no version or an
    /// equal or newer one is already recorded.
    func markSeen(version: String) {
        guard let newAppVersion = AppVersion(version) else { return }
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
    /// Another sheet (Support, an Elf's settings, an import) is open.
    var isAnotherSheetOpen: Bool

    /// The sheet would interrupt none of these.
    var allowsShowingWhatsNew: Bool {
        isSetupComplete && !isTourActive && !isReplyRunning && !isScreenWorkRunning && !isAnotherSheetOpen
    }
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

    init(pendingReleases: [WhatsNewRelease], seenStore: WhatsNewSeenStore) {
        self.pendingReleases = pendingReleases
        self.seenStore = seenStore
    }

    /// At a quiet moment, shows the releases waiting since launch, once.
    /// Returns whether the sheet opened.
    @discardableResult
    func showPendingReleasesIfQuiet(_ quietMomentFacts: WhatsNewQuietMomentFacts) -> Bool {
        guard !pendingReleases.isEmpty, presentation == nil, quietMomentFacts.allowsShowingWhatsNew else { return false }
        presentation = WhatsNewPresentation(releases: pendingReleases, reason: .afterUpdate)
        pendingReleases = []
        return true
    }

    /// Opens one release again, from page 1 (Settings › General, Support).
    func reopen(_ release: WhatsNewRelease) {
        presentation = WhatsNewPresentation(releases: [release], reason: .reopenedByUser)
    }

    /// Opens one release from page 1 without recording anything as seen
    /// (Developer mode).
    func preview(_ release: WhatsNewRelease) {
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
        if let newestShownAppVersion = AppVersion(newestShownVersion) {
            pendingReleases.removeAll { pendingRelease in
                AppVersion(pendingRelease.version).map { $0 <= newestShownAppVersion } ?? true
            }
        }
    }
}
