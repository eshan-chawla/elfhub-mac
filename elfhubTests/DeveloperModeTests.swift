//
//  DeveloperModeTests.swift
//  elfhubTests
//
//  Developer mode: when it's there (dev builds, or the published app with
//  the hidden switch; never the unit-test host), Back from its pages, What's
//  new's previews and records (never changed by a preview, set back by
//  "Pretend I updated from…", the real check behind "Check now"), the
//  onboarding preview's Leave putting things back, and the tour's reset.
//

import Combine
import Foundation
import Testing
@testable import elfhub

@MainActor
struct DeveloperModeTests {

    // MARK: - When it's there

    @Test func availabilityFollowsTheBuildAndTheHiddenSwitch() {
        let publishedAppBundleIdentifier = AppUpdatePolicy.publishedAppBundleIdentifier
        // Xcode and contributor builds: always.
        #expect(DeveloperModeAvailability.isAvailable(bundleIdentifier: "com.elfhub.os.dev", hiddenSwitchIsOn: false, isRunningUnitTests: false))
        #expect(DeveloperModeAvailability.isAvailable(bundleIdentifier: "com.example.contributor", hiddenSwitchIsOn: false, isRunningUnitTests: false))
        #expect(DeveloperModeAvailability.isAvailable(bundleIdentifier: nil, hiddenSwitchIsOn: false, isRunningUnitTests: false))
        // The published app: only with the hidden switch.
        #expect(!DeveloperModeAvailability.isAvailable(bundleIdentifier: publishedAppBundleIdentifier, hiddenSwitchIsOn: false, isRunningUnitTests: false))
        #expect(DeveloperModeAvailability.isAvailable(bundleIdentifier: publishedAppBundleIdentifier, hiddenSwitchIsOn: true, isRunningUnitTests: false))
        // The unit-test host: never.
        #expect(!DeveloperModeAvailability.isAvailable(bundleIdentifier: "com.elfhub.os.tests", hiddenSwitchIsOn: true, isRunningUnitTests: true))
        #expect(!DeveloperModeAvailability.isAvailable(bundleIdentifier: publishedAppBundleIdentifier, hiddenSwitchIsOn: true, isRunningUnitTests: true))

        #expect(DeveloperModeAvailability.needsHiddenSwitch(bundleIdentifier: publishedAppBundleIdentifier))
        #expect(!DeveloperModeAvailability.needsHiddenSwitch(bundleIdentifier: "com.elfhub.os.dev"))
    }

    // MARK: - Back

    @Test func backFromDeveloperModeReturnsWhereYouCameFrom() {
        var mainAppNavigation = MainAppNavigation()
        mainAppNavigation.open(.elf("juniper"))
        mainAppNavigation.open(.developer(.whatsNew))
        #expect(mainAppNavigation.isShowingDeveloper)
        #expect(!mainAppNavigation.isShowingSettings)
        mainAppNavigation.open(.developer(.tour))
        #expect(mainAppNavigation.lastMainSection == .elf("juniper"))
        #expect(mainAppNavigation.settingsBackTitle(elfName: { _ in "Juniper" }) == "Back to Juniper")

        mainAppNavigation.leaveSettings()
        #expect(mainAppNavigation.selectedSection == .elf("juniper"))
    }

    // MARK: - Review rulings (WN5): where Leave goes, the detail pane, the sidebar rows

    @Test func leavingTheOnboardingPreviewOpensItsPageOnlyWhileDeveloperModeIsThere() {
        #expect(DeveloperModeAvailability.sectionAfterLeavingOnboardingPreview(isDeveloperModeAvailable: true) == .developer(.onboarding))
        #expect(DeveloperModeAvailability.sectionAfterLeavingOnboardingPreview(isDeveloperModeAvailable: false) == .chat)
    }

    @Test func theDetailPaneFallsBackToTheChatWhenDeveloperModeIsGone() {
        #expect(DeveloperModeAvailability.sectionShownInDetail(selectedSection: .developer(.tour), isDeveloperModeAvailable: true) == .developer(.tour))
        #expect(DeveloperModeAvailability.sectionShownInDetail(selectedSection: .developer(.tour), isDeveloperModeAvailable: false) == .chat)
        #expect(DeveloperModeAvailability.sectionShownInDetail(selectedSection: .settings(.general), isDeveloperModeAvailable: false) == .settings(.general))
        #expect(DeveloperModeAvailability.sectionShownInDetail(selectedSection: .elf("juniper"), isDeveloperModeAvailable: false) == .elf("juniper"))
    }

    @Test func theSidebarsFooterRowsShowOnlyWhenTheyCanBeUsed() {
        let savedWalk = WhatsNewPresentation(releases: [Self.release("0.3.0", pageCount: 4)], reason: .afterUpdate, startPageIndex: 2)
        // Continue What's new: a walk left part way, setup done, no What's new sheet open.
        #expect(SidebarFooterRowVisibility.whatsNewWalkToContinue(savedWalk: savedWalk, isSetupComplete: true, isWhatsNewSheetOpen: false) == savedWalk)
        #expect(SidebarFooterRowVisibility.whatsNewWalkToContinue(savedWalk: savedWalk, isSetupComplete: false, isWhatsNewSheetOpen: false) == nil)
        #expect(SidebarFooterRowVisibility.whatsNewWalkToContinue(savedWalk: savedWalk, isSetupComplete: true, isWhatsNewSheetOpen: true) == nil)
        #expect(SidebarFooterRowVisibility.whatsNewWalkToContinue(savedWalk: nil, isSetupComplete: true, isWhatsNewSheetOpen: false) == nil)
        // Developer: setup done and Developer mode there.
        #expect(SidebarFooterRowVisibility.showsDeveloperRow(isSetupComplete: true, isDeveloperModeAvailable: true))
        #expect(!SidebarFooterRowVisibility.showsDeveloperRow(isSetupComplete: false, isDeveloperModeAvailable: true))
        #expect(!SidebarFooterRowVisibility.showsDeveloperRow(isSetupComplete: true, isDeveloperModeAvailable: false))
    }

    @Test func startingTheManagerUndoesAnOnboardingPreviewLeftByAQuit() {
        let userDefaultsSuiteName = "elfhub-tests-developer-mode-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let throwawayUserDefaults = UserDefaults(suiteName: userDefaultsSuiteName)!
        throwawayUserDefaults.set(true, forKey: OnboardingDeveloperPreview.hasCompletedOnboardingDefaultsKey)
        let onboardingDeveloperPreview = OnboardingDeveloperPreview(userDefaults: throwawayUserDefaults)
        #expect(onboardingDeveloperPreview.start(atStep: .browser))

        let companionManager = CompanionManager.shared
        #expect(companionManager.undoOnboardingDeveloperPreviewLeftRunning(onboardingDeveloperPreview))

        #expect(!companionManager.isOnboardingDeveloperPreviewRunning)
        #expect(!onboardingDeveloperPreview.isRunning)
        #expect(throwawayUserDefaults.bool(forKey: OnboardingDeveloperPreview.hasCompletedOnboardingDefaultsKey))
        // Nothing left to undo the next time.
        #expect(!companionManager.undoOnboardingDeveloperPreviewLeftRunning(onboardingDeveloperPreview))
    }

    // MARK: - What's new

    private static func release(_ version: String, pageCount: Int) -> WhatsNewRelease {
        WhatsNewRelease(version: version, pages: (0..<pageCount).map { pageIndex in
            WhatsNewPage(
                id: "\(version)-\(pageIndex + 1)",
                symbolName: "sparkles",
                title: "Page \(pageIndex + 1)",
                body: "Body",
                actions: []
            )
        })
    }

    private static let quietMoment = WhatsNewQuietMomentFacts(
        isSetupComplete: true,
        isTourActive: false,
        isReplyRunning: false,
        isScreenWorkRunning: false,
        isHandsFreeOn: false,
        isAnotherSheetOpen: false
    )

    private struct WhatsNewUnderTest {
        let presenter: WhatsNewPresenter
        let seenStore: WhatsNewSeenStore
        let progressStore: WhatsNewProgressStore
        let catalog: [WhatsNewRelease]
    }

    private func makeWhatsNew(lastSeenVersion: String?, userDefaultsSuiteName: String, recordsAreWritable: Bool = true) -> WhatsNewUnderTest {
        let catalog = [Self.release("0.3.0", pageCount: 4)]
        let throwawayUserDefaults = UserDefaults(suiteName: userDefaultsSuiteName)!
        if let lastSeenVersion { throwawayUserDefaults.set(lastSeenVersion, forKey: WhatsNewSeenStore.lastSeenVersionDefaultsKey) }
        let seenStore = WhatsNewSeenStore(userDefaults: throwawayUserDefaults, recordsAreWritable: recordsAreWritable)
        let progressStore = WhatsNewProgressStore(userDefaults: throwawayUserDefaults, recordsAreWritable: recordsAreWritable)
        let presenter = WhatsNewPresenter(pendingReleases: [], seenStore: seenStore, progressStore: progressStore, catalog: catalog)
        return WhatsNewUnderTest(presenter: presenter, seenStore: seenStore, progressStore: progressStore, catalog: catalog)
    }

    private static func removeSuite(_ userDefaultsSuiteName: String) {
        UserDefaults().removePersistentDomain(forName: userDefaultsSuiteName)
    }

    @Test func aPreviewFromAnyPageNeverChangesWhatIsRemembered() {
        let userDefaultsSuiteName = "elfhub-tests-developer-mode-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let whatsNew = makeWhatsNew(lastSeenVersion: "0.2.0", userDefaultsSuiteName: userDefaultsSuiteName)

        whatsNew.presenter.preview(Self.release("0.3.0", pageCount: 4), startPageIndex: 2)
        #expect(whatsNew.presenter.presentation?.startPageIndex == 2)
        #expect(whatsNew.presenter.presentation?.marksSeenWhenClosed == false)
        whatsNew.presenter.notePageShown(pageIndex: 3)
        whatsNew.presenter.close()

        // A page past the end opens on the last.
        whatsNew.presenter.preview(Self.release("0.3.0", pageCount: 4), startPageIndex: 40)
        #expect(whatsNew.presenter.presentation?.startPageIndex == 3)
        whatsNew.presenter.closeBecauseTheSheetWentAway()
        whatsNew.presenter.close()

        #expect(whatsNew.seenStore.lastSeenVersion == "0.2.0")
        #expect(whatsNew.progressStore.load() == nil)
        #expect(whatsNew.presenter.savedWalk == nil)
    }

    @Test func pretendingAnUpdateSetsTheSeenVersionBack() {
        let userDefaultsSuiteName = "elfhub-tests-developer-mode-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let whatsNew = makeWhatsNew(lastSeenVersion: "0.3.0", userDefaultsSuiteName: userDefaultsSuiteName)

        // markSeen never goes back; the developer's setter does.
        whatsNew.seenStore.markSeen(version: "0.2.0")
        #expect(whatsNew.seenStore.lastSeenVersion == "0.3.0")
        whatsNew.presenter.pretendUpdated(fromLastSeenVersion: "0.2.0")
        #expect(whatsNew.seenStore.lastSeenVersion == "0.2.0")
        whatsNew.presenter.pretendUpdated(fromLastSeenVersion: nil)
        #expect(whatsNew.seenStore.lastSeenVersion == nil)
        whatsNew.seenStore.setLastSeenVersionForDeveloperMode("not a version")
        #expect(whatsNew.seenStore.lastSeenVersion == nil)
    }

    @Test func pretendingAnUpdateForgetsAWalkInProgress() {
        let userDefaultsSuiteName = "elfhub-tests-developer-mode-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        UserDefaults(suiteName: userDefaultsSuiteName)!.set(
            try! JSONEncoder().encode(WhatsNewWalkProgress(releaseVersions: ["0.3.0"], nextPageIndex: 2)),
            forKey: WhatsNewProgressStore.walkProgressDefaultsKey
        )
        let whatsNew = makeWhatsNew(lastSeenVersion: "0.2.0", userDefaultsSuiteName: userDefaultsSuiteName)
        #expect(whatsNew.presenter.savedWalk != nil)

        whatsNew.presenter.pretendUpdated(fromLastSeenVersion: "0.2.0")

        #expect(whatsNew.presenter.savedWalk == nil)
        #expect(whatsNew.progressStore.load() == nil)
    }

    @Test func aBuildThatMayNotWriteRecordsIgnoresThePretendSetter() {
        let userDefaultsSuiteName = "elfhub-tests-developer-mode-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let whatsNew = makeWhatsNew(lastSeenVersion: "0.3.0", userDefaultsSuiteName: userDefaultsSuiteName, recordsAreWritable: false)

        whatsNew.presenter.pretendUpdated(fromLastSeenVersion: nil)

        #expect(whatsNew.seenStore.lastSeenVersion == "0.3.0")
    }

    @Test func theVersionsToPretendFromAreTheEarlierOnes() {
        #expect(DeveloperWhatsNewTools.versionsToPretendUpdatedFrom(
            currentVersion: "0.3.0",
            catalog: [Self.release("0.3.0", pageCount: 1)]
        ) == ["0.2.0"])
        #expect(DeveloperWhatsNewTools.versionsToPretendUpdatedFrom(
            currentVersion: "0.4.0",
            catalog: [Self.release("0.2.5", pageCount: 1), Self.release("0.4.0", pageCount: 1), Self.release("0.3.0", pageCount: 1), Self.release("0.5.0", pageCount: 1)]
        ) == ["0.3.0", "0.2.5", "0.2.0"])
        #expect(DeveloperWhatsNewTools.versionsToPretendUpdatedFrom(currentVersion: "not a version", catalog: []) == [])
    }

    @Test func checkNowRunsTheRealCheckAfterPretending() {
        let userDefaultsSuiteName = "elfhub-tests-developer-mode-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let whatsNew = makeWhatsNew(lastSeenVersion: "0.3.0", userDefaultsSuiteName: userDefaultsSuiteName)

        // Seen: nothing to show.
        whatsNew.presenter.recomputePendingReleases(currentVersion: "0.3.0", hasCompletedOnboarding: true, catalog: whatsNew.catalog)
        #expect(!whatsNew.presenter.showPendingReleasesIfQuiet(Self.quietMoment))

        whatsNew.presenter.pretendUpdated(fromLastSeenVersion: "0.2.0")
        whatsNew.presenter.recomputePendingReleases(currentVersion: "0.3.0", hasCompletedOnboarding: true, catalog: whatsNew.catalog)
        // Not at a busy moment: the real gate holds it.
        var busyMoment = Self.quietMoment
        busyMoment.isReplyRunning = true
        #expect(!whatsNew.presenter.showPendingReleasesIfQuiet(busyMoment))
        #expect(whatsNew.presenter.showPendingReleasesIfQuiet(Self.quietMoment))
        #expect(whatsNew.presenter.presentation?.reason == .afterUpdate)
        #expect(whatsNew.presenter.presentation?.releases.map(\.version) == ["0.3.0"])

        // Not before onboarding is done.
        whatsNew.presenter.close()
        whatsNew.presenter.pretendUpdated(fromLastSeenVersion: "0.2.0")
        whatsNew.presenter.recomputePendingReleases(currentVersion: "0.3.0", hasCompletedOnboarding: false, catalog: whatsNew.catalog)
        #expect(!whatsNew.presenter.showPendingReleasesIfQuiet(Self.quietMoment))
    }

    @Test func checkNowBringsBackASavedWalkAsTheRow() {
        let userDefaultsSuiteName = "elfhub-tests-developer-mode-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let whatsNew = makeWhatsNew(lastSeenVersion: "0.2.0", userDefaultsSuiteName: userDefaultsSuiteName)
        whatsNew.presenter.recomputePendingReleases(currentVersion: "0.3.0", hasCompletedOnboarding: true, catalog: whatsNew.catalog)
        whatsNew.presenter.showPendingReleasesIfQuiet(Self.quietMoment)
        whatsNew.presenter.perform(.openSettings(.tools), hasCompletedOnboarding: true, host: WhatsNewActionHost(
            placeExampleInComposer: { _ in },
            showSettingsPage: { _ in },
            openElfhubLink: { _ in },
            startTour: {},
            bringMainWindowForward: {}
        ))
        #expect(whatsNew.presenter.savedWalk?.startPageIndex == 1)

        whatsNew.presenter.recomputePendingReleases(currentVersion: "0.3.0", hasCompletedOnboarding: true, catalog: whatsNew.catalog)

        #expect(whatsNew.presenter.savedWalk?.startPageIndex == 1)
        #expect(!whatsNew.presenter.showPendingReleasesIfQuiet(Self.quietMoment))
    }

    @Test func markCurrentAsSeenRecordsItAndForgetsTheWalk() {
        let userDefaultsSuiteName = "elfhub-tests-developer-mode-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        UserDefaults(suiteName: userDefaultsSuiteName)!.set(
            try! JSONEncoder().encode(WhatsNewWalkProgress(releaseVersions: ["0.3.0"], nextPageIndex: 2)),
            forKey: WhatsNewProgressStore.walkProgressDefaultsKey
        )
        let whatsNew = makeWhatsNew(lastSeenVersion: "0.2.0", userDefaultsSuiteName: userDefaultsSuiteName)

        whatsNew.presenter.markCurrentVersionSeenForDeveloperMode(currentVersion: "0.3.0")

        #expect(whatsNew.seenStore.lastSeenVersion == "0.3.0")
        #expect(whatsNew.presenter.savedWalk == nil)
        #expect(whatsNew.progressStore.load() == nil)
    }

    // MARK: - Onboarding shown again

    @Test func leavingTheOnboardingPreviewPutsEverythingBack() {
        let userDefaultsSuiteName = "elfhub-tests-developer-mode-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let throwawayUserDefaults = UserDefaults(suiteName: userDefaultsSuiteName)!
        throwawayUserDefaults.set(true, forKey: OnboardingDeveloperPreview.hasCompletedOnboardingDefaultsKey)
        throwawayUserDefaults.set(OnboardingPane.OnboardingStep.voice.rawValue, forKey: OnboardingPane.resumeStepDefaultsKey)
        let onboardingDeveloperPreview = OnboardingDeveloperPreview(userDefaults: throwawayUserDefaults)

        #expect(onboardingDeveloperPreview.start(atStep: .browser))
        #expect(onboardingDeveloperPreview.isRunning)
        #expect(!throwawayUserDefaults.bool(forKey: OnboardingDeveloperPreview.hasCompletedOnboardingDefaultsKey))
        #expect(throwawayUserDefaults.integer(forKey: OnboardingPane.resumeStepDefaultsKey) == OnboardingPane.OnboardingStep.browser.rawValue)
        // Not twice.
        #expect(!onboardingDeveloperPreview.start(atStep: .model))

        #expect(onboardingDeveloperPreview.leave())
        #expect(!onboardingDeveloperPreview.isRunning)
        #expect(throwawayUserDefaults.bool(forKey: OnboardingDeveloperPreview.hasCompletedOnboardingDefaultsKey))
        #expect(throwawayUserDefaults.integer(forKey: OnboardingPane.resumeStepDefaultsKey) == OnboardingPane.OnboardingStep.voice.rawValue)
        #expect(!onboardingDeveloperPreview.leave())
    }

    @Test func leavingRemovesAResumeStepThatWasntThere() {
        let userDefaultsSuiteName = "elfhub-tests-developer-mode-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let throwawayUserDefaults = UserDefaults(suiteName: userDefaultsSuiteName)!
        throwawayUserDefaults.set(true, forKey: OnboardingDeveloperPreview.hasCompletedOnboardingDefaultsKey)
        let onboardingDeveloperPreview = OnboardingDeveloperPreview(userDefaults: throwawayUserDefaults)

        onboardingDeveloperPreview.start(atStep: .yourElf)
        onboardingDeveloperPreview.leave()

        #expect(throwawayUserDefaults.object(forKey: OnboardingPane.resumeStepDefaultsKey) == nil)
        #expect(throwawayUserDefaults.bool(forKey: OnboardingDeveloperPreview.hasCompletedOnboardingDefaultsKey))
    }

    @Test func theOnboardingPreviewNeedsSetupDoneAndANumberedStep() {
        let userDefaultsSuiteName = "elfhub-tests-developer-mode-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let throwawayUserDefaults = UserDefaults(suiteName: userDefaultsSuiteName)!
        let onboardingDeveloperPreview = OnboardingDeveloperPreview(userDefaults: throwawayUserDefaults)

        #expect(!onboardingDeveloperPreview.start(atStep: .model))
        throwawayUserDefaults.set(true, forKey: OnboardingDeveloperPreview.hasCompletedOnboardingDefaultsKey)
        #expect(!onboardingDeveloperPreview.start(atStep: .welcome))
        #expect(!onboardingDeveloperPreview.isRunning)
    }

    @Test func finishingDuringThePreviewKeepsOnboardingDone() {
        let userDefaultsSuiteName = "elfhub-tests-developer-mode-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let throwawayUserDefaults = UserDefaults(suiteName: userDefaultsSuiteName)!
        throwawayUserDefaults.set(true, forKey: OnboardingDeveloperPreview.hasCompletedOnboardingDefaultsKey)
        let onboardingDeveloperPreview = OnboardingDeveloperPreview(userDefaults: throwawayUserDefaults)
        onboardingDeveloperPreview.start(atStep: .yourData)

        // Finish sets onboarding done itself; only the record goes.
        throwawayUserDefaults.set(true, forKey: OnboardingDeveloperPreview.hasCompletedOnboardingDefaultsKey)
        onboardingDeveloperPreview.forgetAfterFinish()

        #expect(!onboardingDeveloperPreview.isRunning)
        #expect(!onboardingDeveloperPreview.leave())
        #expect(throwawayUserDefaults.bool(forKey: OnboardingDeveloperPreview.hasCompletedOnboardingDefaultsKey))
    }

    @Test func theAppsKeyIsTheOneCompanionManagerReads() {
        #expect(OnboardingDeveloperPreview.hasCompletedOnboardingDefaultsKey == "hasCompletedOnboarding")
    }

    // MARK: - Tour

    @Test func resetProgressForgetsALeftTourButNotARunningOne() {
        let progressStore = GuidedTourTests.makeProgressStore()
        let tour = GuidedTourTests.makeTour(progressStore: progressStore)
        tour.controller.start()
        tour.controller.beginDemos()
        tour.controller.skipCurrentDemo()

        tour.controller.resetSavedProgress()
        #expect(tour.controller.isActive)

        tour.controller.leaveTour()
        #expect(tour.controller.hasProgressToResume)
        tour.controller.resetSavedProgress()
        #expect(!tour.controller.hasProgressToResume)
        #expect(progressStore.load() == nil)
    }
}
