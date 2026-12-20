//
//  WhatsNewPresentationPolicyTests.swift
//  elfhubTests
//
//  Who sees What's new, and which releases: nobody before onboarding is
//  done; someone who updated sees every release since the one they last saw
//  (an upgrader from before What's new existed counts as coming from 0.2.0),
//  newest first, at most `maximumPagesShownAtOnce` pages; a new install
//  sees nothing, because finishing onboarding marks the version seen. The
//  seen version lives in a throwaway defaults suite here, never the app's.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct WhatsNewPresentationPolicyTests {

    // MARK: - A made-up catalog

    private static func page(_ pageIdentifier: String) -> WhatsNewPage {
        WhatsNewPage(id: pageIdentifier, symbolName: "sparkles", title: pageIdentifier, body: pageIdentifier, actions: [])
    }

    private static func release(_ version: String, pageCount: Int) -> WhatsNewRelease {
        WhatsNewRelease(version: version, pages: (1...max(pageCount, 1)).prefix(pageCount).map { page("\(version)-\($0)") })
    }

    private static let madeUpCatalog: [WhatsNewRelease] = [
        release("0.3.0", pageCount: 3),
        release("0.4.0", pageCount: 2),
        release("0.5.0", pageCount: 2),
    ]

    private func versionsToShow(
        currentVersion: String,
        lastSeenVersion: String?,
        hasCompletedOnboarding: Bool = true,
        catalog: [WhatsNewRelease] = madeUpCatalog
    ) -> [String] {
        WhatsNewPresentationPolicy.releasesToShow(
            currentVersion: currentVersion,
            lastSeenVersion: lastSeenVersion,
            hasCompletedOnboarding: hasCompletedOnboarding,
            catalog: catalog
        ).map(\.version)
    }

    // MARK: - Who sees it

    @Test func nobodySeesItBeforeOnboardingIsDone() {
        #expect(versionsToShow(currentVersion: "0.3.0", lastSeenVersion: nil, hasCompletedOnboarding: false).isEmpty)
        #expect(versionsToShow(currentVersion: "0.5.0", lastSeenVersion: "0.2.0", hasCompletedOnboarding: false).isEmpty)
    }

    @Test func anUpgraderFromBeforeWhatsNewSeesTheReleasesSinceTwoPointZero() {
        #expect(WhatsNewPresentationPolicy.lastSeenVersionAssumedForUpgradersFromBeforeWhatsNew == "0.2.0")
        #expect(versionsToShow(currentVersion: "0.3.0", lastSeenVersion: nil) == ["0.3.0"])
        // Skipping a release shows both, newest first.
        #expect(versionsToShow(currentVersion: "0.4.0", lastSeenVersion: nil) == ["0.4.0", "0.3.0"])
    }

    @Test func someoneWhoSawTheCurrentVersionSeesNothing() {
        #expect(versionsToShow(currentVersion: "0.3.0", lastSeenVersion: "0.3.0").isEmpty)
        #expect(versionsToShow(currentVersion: "0.4.0", lastSeenVersion: "0.4.0").isEmpty)
    }

    @Test func onlyReleasesNewerThanTheLastSeenAndNotNewerThanThisAppShow() {
        #expect(versionsToShow(currentVersion: "0.5.0", lastSeenVersion: "0.3.0") == ["0.5.0", "0.4.0"])
        // A release in the catalog that this app isn't yet (a newer one) never shows.
        #expect(versionsToShow(currentVersion: "0.4.0", lastSeenVersion: "0.3.0") == ["0.4.0"])
        // A patch release without pages shows the release it belongs to once.
        #expect(versionsToShow(currentVersion: "0.3.1", lastSeenVersion: nil) == ["0.3.0"])
        #expect(versionsToShow(currentVersion: "0.3.1", lastSeenVersion: "0.3.0").isEmpty)
    }

    @Test func aDowngradeOrAnUnreadableVersionShowsNothing() {
        #expect(versionsToShow(currentVersion: "0.3.0", lastSeenVersion: "0.5.0").isEmpty)
        #expect(versionsToShow(currentVersion: "unknown", lastSeenVersion: nil).isEmpty)
        #expect(versionsToShow(currentVersion: "", lastSeenVersion: "0.2.0").isEmpty)
    }

    @Test func anUnreadableSeenVersionCountsAsComingFromBeforeWhatsNew() {
        #expect(versionsToShow(currentVersion: "0.3.0", lastSeenVersion: "garbage") == ["0.3.0"])
    }

    @Test func aReleaseWithoutPagesOrAnUnreadableVersionInTheCatalogIsLeftOut() {
        let catalogWithGaps = [
            Self.release("0.3.0", pageCount: 2),
            WhatsNewRelease(version: "0.4.0", pages: []),
            Self.release("not a version", pageCount: 1),
        ]
        #expect(versionsToShow(currentVersion: "0.4.0", lastSeenVersion: nil, catalog: catalogWithGaps) == ["0.3.0"])
    }

    @Test func atMostTenPagesShowAtOnceKeepingTheNewestReleasesFirst() {
        #expect(WhatsNewPresentationPolicy.maximumPagesShownAtOnce == 10)
        let bigCatalog = [
            Self.release("0.3.0", pageCount: 6),
            Self.release("0.4.0", pageCount: 6),
            Self.release("0.5.0", pageCount: 6),
        ]
        let releasesShown = WhatsNewPresentationPolicy.releasesToShow(
            currentVersion: "0.5.0",
            lastSeenVersion: nil,
            hasCompletedOnboarding: true,
            catalog: bigCatalog
        )
        #expect(releasesShown.map(\.version) == ["0.5.0", "0.4.0"])
        #expect(releasesShown.map(\.pages.count) == [6, 4])
        #expect(releasesShown.flatMap(\.pages).count == WhatsNewPresentationPolicy.maximumPagesShownAtOnce)
        // The cut release keeps its first pages, in order.
        #expect(releasesShown[1].pages.map(\.id) == ["0.4.0-1", "0.4.0-2", "0.4.0-3", "0.4.0-4"])
    }

    @Test func theNewestShownVersionIsTheOneMarkedSeen() {
        let releasesShown = WhatsNewPresentationPolicy.releasesToShow(
            currentVersion: "0.5.0", lastSeenVersion: "0.3.0", hasCompletedOnboarding: true, catalog: Self.madeUpCatalog
        )
        #expect(WhatsNewPresentationPolicy.newestVersion(of: releasesShown) == "0.5.0")
        #expect(WhatsNewPresentationPolicy.newestVersion(of: []) == nil)
    }

    // MARK: - The version What's new works from

    @Test func aDevelopmentBuildCountsAsTheNewestCatalogRelease() {
        // Xcode builds are 0.0.0; they behave as the newest release in the
        // catalog, so a developer sees what an upgrader would.
        #expect(WhatsNewPresentationPolicy.effectiveCurrentVersion(bundleShortVersion: "0.0.0", catalog: Self.madeUpCatalog) == "0.5.0")
        #expect(WhatsNewPresentationPolicy.effectiveCurrentVersion(bundleShortVersion: "0.4.0", catalog: Self.madeUpCatalog) == "0.4.0")
        #expect(WhatsNewPresentationPolicy.effectiveCurrentVersion(bundleShortVersion: "0.4.2", catalog: Self.madeUpCatalog) == "0.4.2")
        #expect(WhatsNewPresentationPolicy.effectiveCurrentVersion(bundleShortVersion: "0.0.0", catalog: []) == "0.0.0")
    }

    @Test func theReleaseToReopenIsTheNewestOneThisAppHas() {
        #expect(WhatsNewPresentationPolicy.releaseToReopen(currentVersion: "0.4.0", catalog: Self.madeUpCatalog)?.version == "0.4.0")
        #expect(WhatsNewPresentationPolicy.releaseToReopen(currentVersion: "0.4.3", catalog: Self.madeUpCatalog)?.version == "0.4.0")
        #expect(WhatsNewPresentationPolicy.releaseToReopen(currentVersion: "0.2.0", catalog: Self.madeUpCatalog) == nil)
        #expect(WhatsNewPresentationPolicy.releaseToReopen(currentVersion: "garbage", catalog: Self.madeUpCatalog) == nil)
    }

    // MARK: - The seen version

    private func makeThrowawaySeenStore() -> (seenStore: WhatsNewSeenStore, cleanUp: () -> Void) {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-\(UUID().uuidString)"
        let throwawayUserDefaults = UserDefaults(suiteName: userDefaultsSuiteName)!
        return (WhatsNewSeenStore(userDefaults: throwawayUserDefaults), {
            UserDefaults().removePersistentDomain(forName: userDefaultsSuiteName)
        })
    }

    @Test func theSeenVersionIsKeptUnderItsKey() {
        let (seenStore, cleanUp) = makeThrowawaySeenStore()
        defer { cleanUp() }
        #expect(WhatsNewSeenStore.lastSeenVersionDefaultsKey == "whatsNewLastSeenVersion")
        #expect(seenStore.lastSeenVersion == nil)

        seenStore.markSeen(version: "0.3.0")

        #expect(seenStore.lastSeenVersion == "0.3.0")
        #expect(seenStore.userDefaults.string(forKey: WhatsNewSeenStore.lastSeenVersionDefaultsKey) == "0.3.0")
    }

    @Test func theSeenVersionNeverGoesBackOrTakesGarbage() {
        let (seenStore, cleanUp) = makeThrowawaySeenStore()
        defer { cleanUp() }
        seenStore.markSeen(version: "0.4.0")

        seenStore.markSeen(version: "0.3.0")
        seenStore.markSeen(version: "not a version")

        #expect(seenStore.lastSeenVersion == "0.4.0")
        seenStore.markSeen(version: "0.4.1")
        #expect(seenStore.lastSeenVersion == "0.4.1")
    }

    @Test func finishingOnboardingMeansANewInstallNeverSeesThisRelease() {
        let (seenStore, cleanUp) = makeThrowawaySeenStore()
        defer { cleanUp() }

        seenStore.markCurrentVersionSeenAtTheEndOfOnboarding(currentVersion: "0.5.0")

        #expect(versionsToShow(currentVersion: "0.5.0", lastSeenVersion: seenStore.lastSeenVersion).isEmpty)
        // …but the next release still shows.
        #expect(versionsToShow(
            currentVersion: "0.6.0",
            lastSeenVersion: seenStore.lastSeenVersion,
            catalog: Self.madeUpCatalog + [Self.release("0.6.0", pageCount: 1)]
        ) == ["0.6.0"])
    }
}
