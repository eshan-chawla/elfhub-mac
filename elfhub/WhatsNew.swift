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
        /// Puts these words into the composer of the stream on screen, unsent. English, as the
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

    /// A saved walk's releases again, from their versions: newest first,
    /// within the same page limit as when they were first shown.
    static func releases(withVersions releaseVersions: [String], catalog: [WhatsNewRelease]) -> [WhatsNewRelease] {
        let releasesWithThoseVersions = catalog
            .compactMap { release -> (appVersion: AppVersion, release: WhatsNewRelease)? in
                guard releaseVersions.contains(release.version), !release.pages.isEmpty,
                      let releaseAppVersion = AppVersion(release.version) else { return nil }
                return (releaseAppVersion, release)
            }
            .sorted { $0.appVersion > $1.appVersion }
            .map(\.release)
        var releasesWithinThePageLimit: [WhatsNewRelease] = []
        var pagesLeft = maximumPagesShownAtOnce
        for release in releasesWithThoseVersions where pagesLeft > 0 {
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

    /// Developer mode's "Pretend I updated from…": sets the version back
    /// (which `markSeen` never does), or removes it (nil: never seen, as an
    /// upgrader from before What's new); a version that can't be read
    /// changes nothing. Only Developer mode calls this.
    func setLastSeenVersionForDeveloperMode(_ version: String?) {
        guard recordsAreWritable else { return }
        guard let version else {
            userDefaults.removeObject(forKey: Self.lastSeenVersionDefaultsKey)
            return
        }
        guard AppVersion(version) != nil else { return }
        userDefaults.set(version, forKey: Self.lastSeenVersionDefaultsKey)
    }
}

// MARK: - A walk left part way

/// Where a What's new walk was left when a page's button took the user to
/// the feature (or another sheet, or a relaunch, interrupted it): the
/// sidebar's "Continue What's new" opens it there again.
struct WhatsNewWalkProgress: Codable, Equatable {
    /// The walk's releases, newest first.
    var releaseVersions: [String]
    /// The page to open at, counted from 0.
    var nextPageIndex: Int
    /// Saved just before elfhub relaunched itself (a new language): the walk
    /// opens again by itself at the next launch's quiet moment, once.
    var opensAgainAfterRelaunch = false
    /// How the walk began: one the user reopened (Settings, Support) is kept
    /// at the next launch even though its release was seen already.
    var reason: WhatsNewPresentation.Reason = .afterUpdate

    init(
        releaseVersions: [String],
        nextPageIndex: Int,
        opensAgainAfterRelaunch: Bool = false,
        reason: WhatsNewPresentation.Reason = .afterUpdate
    ) {
        self.releaseVersions = releaseVersions
        self.nextPageIndex = nextPageIndex
        self.opensAgainAfterRelaunch = opensAgainAfterRelaunch
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey {
        case releaseVersions, nextPageIndex, opensAgainAfterRelaunch, reason
    }

    /// A walk saved before the reason was kept reads as an update's.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        releaseVersions = try container.decode([String].self, forKey: .releaseVersions)
        nextPageIndex = try container.decode(Int.self, forKey: .nextPageIndex)
        opensAgainAfterRelaunch = try container.decodeIfPresent(Bool.self, forKey: .opensAgainAfterRelaunch) ?? false
        reason = try container.decodeIfPresent(WhatsNewPresentation.Reason.self, forKey: .reason) ?? .afterUpdate
    }
}

/// Keeps `WhatsNewWalkProgress` in UserDefaults, beside the seen version
/// (the same throwaway suite in the unit-test host; nothing written by a
/// build that may not write What's new's records).
struct WhatsNewProgressStore {
    static let walkProgressDefaultsKey = "whatsNewWalkProgress"

    let userDefaults: UserDefaults
    let recordsAreWritable: Bool

    init(userDefaults: UserDefaults, recordsAreWritable: Bool = true) {
        self.userDefaults = userDefaults
        self.recordsAreWritable = recordsAreWritable
    }

    func load() -> WhatsNewWalkProgress? {
        guard let storedData = userDefaults.data(forKey: Self.walkProgressDefaultsKey) else { return nil }
        return try? JSONDecoder().decode(WhatsNewWalkProgress.self, from: storedData)
    }

    func save(_ walkProgress: WhatsNewWalkProgress) {
        guard recordsAreWritable, let encodedData = try? JSONEncoder().encode(walkProgress) else { return }
        userDefaults.set(encodedData, forKey: Self.walkProgressDefaultsKey)
    }

    func clear() {
        guard recordsAreWritable else { return }
        userDefaults.removeObject(forKey: Self.walkProgressDefaultsKey)
    }
}

// MARK: - Showing it

/// One showing of the What's new sheet.
struct WhatsNewPresentation: Identifiable, Equatable {
    /// How the sheet came to open.
    enum Reason: String, Codable, Equatable {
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
    /// The page it opens on (a walk continued from the sidebar).
    var startPageIndex = 0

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

/// Holds the releases waiting to be shown, the sheet that's open and a walk
/// left part way, and records what was seen. CompanionManager owns one;
/// MainAppView shows its `presentation` as a sheet and, while `savedWalk`
/// is set, the sidebar's "Continue What's new".
///
/// A walk ends — its newest release recorded seen — only on the sheet's
/// own Skip, Done or Esc, a page's button on the last page, or the row's
/// "Done with What's new". A page's button elsewhere, another sheet or the
/// sheet going away only pause it. A developer preview records nothing.
@MainActor
final class WhatsNewPresenter: ObservableObject {
    /// The sheet to show; nil when none is open.
    @Published private(set) var presentation: WhatsNewPresentation?
    /// A walk left part way, ready to open again on its page.
    @Published private(set) var savedWalk: WhatsNewPresentation?
    /// The releases this launch found unseen, until they are shown.
    private(set) var pendingReleases: [WhatsNewRelease]
    let seenStore: WhatsNewSeenStore
    let progressStore: WhatsNewProgressStore
    /// The presentation the sheet last appeared with, until that sheet is
    /// fully dismissed with nothing replacing it. While SwiftUI swaps one
    /// presentation for another it may report the old sheet gone; that must
    /// not close the new one.
    private(set) var presentationIdentifierOnScreen: UUID?
    /// The page the open sheet shows, counted from 0.
    private(set) var shownPageIndex = 0
    /// The saved walk was left for a relaunch elfhub did itself, so it
    /// opens again at this launch's first quiet moment.
    private var opensSavedWalkAtTheNextQuietMoment = false

    /// `progressStore` defaults to one on the seen store's defaults.
    init(
        pendingReleases: [WhatsNewRelease],
        seenStore: WhatsNewSeenStore,
        progressStore: WhatsNewProgressStore? = nil,
        catalog: [WhatsNewRelease] = WhatsNewCatalog.releases
    ) {
        self.pendingReleases = pendingReleases
        self.seenStore = seenStore
        self.progressStore = progressStore
            ?? WhatsNewProgressStore(userDefaults: seenStore.userDefaults, recordsAreWritable: seenStore.recordsAreWritable)
        restoreSavedWalk(catalog: catalog)
    }

    /// A walk saved at an earlier launch becomes the sidebar's row, unless
    /// it was seen since (a walk the user reopened was seen before it began,
    /// so that doesn't count for it), its pages are gone, or a newer release
    /// came out (whose own sheet then shows as usual).
    private func restoreSavedWalk(catalog: [WhatsNewRelease]) {
        guard var walkProgress = progressStore.load() else { return }
        let walkReleases = WhatsNewPresentationPolicy.releases(withVersions: walkProgress.releaseVersions, catalog: catalog)
        let walkPageCount = walkReleases.reduce(0) { pageCount, release in pageCount + release.pages.count }
        let lastSeenAppVersion = seenStore.lastSeenVersion.flatMap(AppVersion.init)
        let newestWalkAppVersion = WhatsNewPresentationPolicy.newestVersion(of: walkReleases).flatMap(AppVersion.init)
        let newestPendingAppVersion = WhatsNewPresentationPolicy.newestVersion(of: pendingReleases).flatMap(AppVersion.init)
        guard let newestWalkAppVersion,
              walkProgress.nextPageIndex >= 0, walkProgress.nextPageIndex < walkPageCount,
              walkProgress.reason == .reopenedByUser || (lastSeenAppVersion.map({ newestWalkAppVersion > $0 }) ?? true),
              newestPendingAppVersion.map({ $0 <= newestWalkAppVersion }) ?? true else {
            progressStore.clear()
            return
        }
        savedWalk = WhatsNewPresentation(releases: walkReleases, reason: walkProgress.reason, startPageIndex: walkProgress.nextPageIndex)
        // The walk covers what waits: the row is the way back, not a new sheet.
        pendingReleases = []
        if walkProgress.opensAgainAfterRelaunch {
            opensSavedWalkAtTheNextQuietMoment = true
            // Once: a launch that doesn't get to show it leaves the row.
            walkProgress.opensAgainAfterRelaunch = false
            progressStore.save(walkProgress)
        }
    }

    /// At a quiet moment, shows the releases waiting since launch, once
    /// (or a walk left for a relaunch, on its page). Releases recorded as
    /// seen since launch (onboarding redone and finished) are dropped
    /// first. Returns whether the sheet opened.
    @discardableResult
    func showPendingReleasesIfQuiet(_ quietMomentFacts: WhatsNewQuietMomentFacts) -> Bool {
        dropPendingReleasesNoNewerThan(seenStore.lastSeenVersion)
        guard presentation == nil, quietMomentFacts.allowsShowingWhatsNew else { return false }
        if opensSavedWalkAtTheNextQuietMoment, savedWalk != nil {
            opensSavedWalkAtTheNextQuietMoment = false
            resumeSavedWalk()
            return true
        }
        guard !pendingReleases.isEmpty else { return false }
        open(WhatsNewPresentation(releases: pendingReleases, reason: .afterUpdate))
        pendingReleases = []
        return true
    }

    /// Opens one release again, from page 1 (Settings › General, Support).
    /// A sheet already open is closed first, as Skip would.
    func reopen(_ release: WhatsNewRelease) {
        close()
        open(WhatsNewPresentation(releases: [release], reason: .reopenedByUser))
    }

    /// Opens one release from a page (the first by default) without
    /// recording anything as seen (Developer mode). A sheet already open is
    /// closed first, as Skip would.
    func preview(_ release: WhatsNewRelease, startPageIndex: Int = 0) {
        close()
        let clampedStartPageIndex = min(max(startPageIndex, 0), max(release.pages.count - 1, 0))
        open(WhatsNewPresentation(releases: [release], reason: .developerPreview, startPageIndex: clampedStartPageIndex))
    }

    /// The sidebar's "Continue What's new": the walk again, on its page.
    func resumeSavedWalk() {
        guard presentation == nil, let savedWalk else { return }
        open(WhatsNewPresentation(releases: savedWalk.releases, reason: savedWalk.reason, startPageIndex: savedWalk.startPageIndex))
    }

    /// The row's "Done with What's new": the walk ends, recorded as seen.
    func finishSavedWalk() {
        guard let finishedWalk = savedWalk else { return }
        recordSeenAndForgetTheWalk(newestShownVersion: WhatsNewPresentationPolicy.newestVersion(of: finishedWalk.releases))
    }

    /// The sheet shows this page now.
    func notePageShown(pageIndex: Int) {
        shownPageIndex = pageIndex
    }

    /// Skip, Done or Esc: closes the sheet and, unless it was a preview,
    /// ends the walk — its newest release recorded as seen, releases still
    /// waiting that are no newer forgotten, and no row to continue it.
    func close() {
        guard let closedPresentation = presentation else { return }
        presentation = nil
        guard closedPresentation.marksSeenWhenClosed else { return }
        recordSeenAndForgetTheWalk(newestShownVersion: WhatsNewPresentationPolicy.newestVersion(of: closedPresentation.releases))
    }

    /// Another sheet (Support, an Elf's settings, an import) is about to
    /// open, and a window shows one sheet at a time: What's new steps aside
    /// without being recorded as seen, and the row continues it on the
    /// same page. A preview just closes.
    func setAsideForAnotherSheet() {
        pauseTheWalk(resumingAtPageIndex: shownPageIndex)
    }

    /// The sheet appeared showing this presentation.
    func noteSheetAppeared(presentationIdentifier: UUID) {
        presentationIdentifierOnScreen = presentationIdentifier
    }

    /// The sheet was dismissed (onDismiss). With nothing replacing it, no
    /// sheet is on screen any more, so the next one's going away counts even
    /// before its onAppear ran.
    func noteSheetDismissed() {
        guard presentation == nil else { return }
        presentationIdentifierOnScreen = nil
    }

    /// SwiftUI reported the sheet gone (its binding was set to nil) without
    /// Skip, Done or Esc: the walk pauses on its page, but only when the
    /// sheet that went away is the one open now — the one that appeared, or,
    /// when no other sheet is on screen, one whose onAppear hasn't run yet —
    /// never the one replacing it.
    func closeBecauseTheSheetWentAway() {
        guard let presentation else { return }
        guard presentationIdentifierOnScreen == nil || presentation.id == presentationIdentifierOnScreen else { return }
        pauseTheWalk(resumingAtPageIndex: shownPageIndex)
    }

    /// "Relaunch now" from the language page: the walk is saved to open
    /// again by itself after the relaunch, at the page after this one; from
    /// the last page the walk is over, recorded seen. The sheet stays as it
    /// is until elfhub quits.
    func saveWalkBeforeRelaunch() {
        guard let presentation, presentation.marksSeenWhenClosed else { return }
        let nextPageIndex = shownPageIndex + 1
        guard nextPageIndex < presentation.shownPages.count else {
            recordSeenAndForgetTheWalk(newestShownVersion: WhatsNewPresentationPolicy.newestVersion(of: presentation.releases))
            return
        }
        progressStore.save(WhatsNewWalkProgress(
            releaseVersions: presentation.releases.map(\.version),
            nextPageIndex: nextPageIndex,
            opensAgainAfterRelaunch: true,
            reason: presentation.reason
        ))
    }

    /// "Relaunch now" didn't relaunch (its helper couldn't start): the saved
    /// walk stays, to continue from the row, but no longer opens by itself
    /// at the next launch.
    func noteRelaunchFailed() {
        guard var walkProgress = progressStore.load(), walkProgress.opensAgainAfterRelaunch else { return }
        walkProgress.opensAgainAfterRelaunch = false
        progressStore.save(walkProgress)
    }

    /// Onboarding finished (a new install, or onboarding redone): this
    /// version counts as seen and nothing waits any more.
    func noteOnboardingCompleted(currentVersion: String) {
        seenStore.markCurrentVersionSeenAtTheEndOfOnboarding(currentVersion: currentVersion)
        pendingReleases = []
        forgetTheWalk()
    }

    /// A page's button: closes the sheet — pausing the walk at the next page
    /// (the row continues it), or ending it on the last page; a preview just
    /// closes — then goes where the button says. Before setup is done there
    /// is no chat, Settings or tour to go to, so the window only comes
    /// forward. A setup step is inline on its page and changes nothing here.
    func perform(_ whatsNewAction: WhatsNewAction, hasCompletedOnboarding: Bool, host: WhatsNewActionHost) {
        if whatsNewAction.isSetupStep { return }
        pauseTheWalk(resumingAtPageIndex: shownPageIndex + 1)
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

    // MARK: Developer mode

    /// "Pretend I updated from…": the seen version set back (nil: never
    /// seen) and any saved walk forgotten, so the next launch or "Check now"
    /// shows what an upgrader sees.
    func pretendUpdated(fromLastSeenVersion lastSeenVersion: String?) {
        seenStore.setLastSeenVersionForDeveloperMode(lastSeenVersion)
        forgetTheWalk()
        pendingReleases = []
    }

    /// "Mark current as seen": as if this version's walk had been finished.
    func markCurrentVersionSeenForDeveloperMode(currentVersion: String) {
        recordSeenAndForgetTheWalk(newestShownVersion: currentVersion)
        pendingReleases = []
    }

    /// "Check now": works out what waits again, as a launch does (a saved
    /// walk included), so the real quiet-moment check can show it.
    func recomputePendingReleases(currentVersion: String, hasCompletedOnboarding: Bool, catalog: [WhatsNewRelease] = WhatsNewCatalog.releases) {
        pendingReleases = WhatsNewPresentationPolicy.releasesToShow(
            currentVersion: currentVersion,
            lastSeenVersion: seenStore.lastSeenVersion,
            hasCompletedOnboarding: hasCompletedOnboarding,
            catalog: catalog
        )
        savedWalk = nil
        opensSavedWalkAtTheNextQuietMoment = false
        restoreSavedWalk(catalog: catalog)
    }

    // MARK: Private

    private func open(_ newPresentation: WhatsNewPresentation) {
        shownPageIndex = newPresentation.startPageIndex
        presentation = newPresentation
    }

    /// Closes the sheet without ending the walk: saved to continue at this
    /// page (past the last page, the walk is over). A preview just closes.
    private func pauseTheWalk(resumingAtPageIndex nextPageIndex: Int) {
        guard let pausedPresentation = presentation else { return }
        guard pausedPresentation.marksSeenWhenClosed else {
            presentation = nil
            return
        }
        guard nextPageIndex < pausedPresentation.shownPages.count else {
            close()
            return
        }
        presentation = nil
        progressStore.save(WhatsNewWalkProgress(
            releaseVersions: pausedPresentation.releases.map(\.version),
            nextPageIndex: nextPageIndex,
            reason: pausedPresentation.reason
        ))
        savedWalk = WhatsNewPresentation(releases: pausedPresentation.releases, reason: pausedPresentation.reason, startPageIndex: nextPageIndex)
    }

    private func recordSeenAndForgetTheWalk(newestShownVersion: String?) {
        forgetTheWalk()
        guard let newestShownVersion else { return }
        seenStore.markSeen(version: newestShownVersion)
        dropPendingReleasesNoNewerThan(newestShownVersion)
    }

    private func forgetTheWalk() {
        progressStore.clear()
        savedWalk = nil
        opensSavedWalkAtTheNextQuietMoment = false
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
