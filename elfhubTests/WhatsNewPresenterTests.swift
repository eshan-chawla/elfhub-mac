//
//  WhatsNewPresenterTests.swift
//  elfhubTests
//
//  Showing What's new: the releases waiting since launch open only at a
//  quiet moment (setup complete, no tour, reply or screen work, no other
//  sheet), once; Skip, Done or Esc record the newest shown release as seen,
//  and so does reopening it; a developer preview never changes the seen
//  version. Try it in chat only fills the composer: nothing is sent. Seen
//  versions live in a throwaway defaults suite, chats in a throwaway folder.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct WhatsNewPresenterTests {

    // MARK: - Helpers

    private static func release(_ version: String, pageCount: Int = 2) -> WhatsNewRelease {
        WhatsNewRelease(version: version, pages: (1...pageCount).map { pageNumber in
            WhatsNewPage(id: "\(version)-\(pageNumber)", symbolName: "sparkles", title: "Title", body: "Body", actions: [])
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

    private func makePresenter(
        pendingReleases: [WhatsNewRelease],
        lastSeenVersion: String? = nil
    ) -> (presenter: WhatsNewPresenter, seenStore: WhatsNewSeenStore, cleanUp: () -> Void) {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-presenter-\(UUID().uuidString)"
        let seenStore = WhatsNewSeenStore(userDefaults: UserDefaults(suiteName: userDefaultsSuiteName)!)
        if let lastSeenVersion {
            seenStore.markSeen(version: lastSeenVersion)
        }
        let presenter = WhatsNewPresenter(pendingReleases: pendingReleases, seenStore: seenStore)
        return (presenter, seenStore, {
            UserDefaults().removePersistentDomain(forName: userDefaultsSuiteName)
        })
    }

    // MARK: - The quiet moment

    @Test func onlyAQuietMomentAllowsShowingIt() {
        #expect(Self.quietMoment.allowsShowingWhatsNew)

        var duringOnboarding = Self.quietMoment
        duringOnboarding.isSetupComplete = false
        var duringTheTour = Self.quietMoment
        duringTheTour.isTourActive = true
        var duringAReply = Self.quietMoment
        duringAReply.isReplyRunning = true
        var duringScreenWork = Self.quietMoment
        duringScreenWork.isScreenWorkRunning = true
        var overAnotherSheet = Self.quietMoment
        overAnotherSheet.isAnotherSheetOpen = true

        for busyMoment in [duringOnboarding, duringTheTour, duringAReply, duringScreenWork, overAnotherSheet] {
            #expect(!busyMoment.allowsShowingWhatsNew, "\(busyMoment)")
        }
    }

    @Test func pendingReleasesWaitForAQuietMomentThenShowOnce() {
        let (presenter, seenStore, cleanUp) = makePresenter(pendingReleases: [Self.release("0.4.0"), Self.release("0.3.0")])
        defer { cleanUp() }
        var duringAReply = Self.quietMoment
        duringAReply.isReplyRunning = true

        #expect(!presenter.showPendingReleasesIfQuiet(duringAReply))
        #expect(presenter.presentation == nil)
        #expect(presenter.pendingReleases.count == 2)

        #expect(presenter.showPendingReleasesIfQuiet(Self.quietMoment))
        #expect(presenter.presentation?.reason == .afterUpdate)
        #expect(presenter.presentation?.releases.map(\.version) == ["0.4.0", "0.3.0"])
        #expect(presenter.presentation?.shownPages.map(\.id) == ["0.4.0-1", "0.4.0-2", "0.3.0-1", "0.3.0-2"])
        #expect(presenter.presentation?.shownPages.first?.releaseVersion == "0.4.0")
        // Showing isn't seeing: nothing is recorded until it closes.
        #expect(seenStore.lastSeenVersion == nil)

        presenter.close()
        // The next quiet moment shows nothing more.
        #expect(!presenter.showPendingReleasesIfQuiet(Self.quietMoment))
        #expect(presenter.presentation == nil)
    }

    @Test func nothingPendingShowsNothing() {
        let (presenter, _, cleanUp) = makePresenter(pendingReleases: [])
        defer { cleanUp() }
        #expect(!presenter.showPendingReleasesIfQuiet(Self.quietMoment))
        #expect(presenter.presentation == nil)
    }

    // MARK: - What closing records

    @Test func closingAfterAnUpdateMarksTheNewestShownVersionSeen() {
        let (presenter, seenStore, cleanUp) = makePresenter(pendingReleases: [Self.release("0.4.0"), Self.release("0.3.0")])
        defer { cleanUp() }
        presenter.showPendingReleasesIfQuiet(Self.quietMoment)

        // Skip, Done and Esc all close through here.
        presenter.close()

        #expect(presenter.presentation == nil)
        #expect(seenStore.lastSeenVersion == "0.4.0")
        // Closed for good: what was pending is gone.
        #expect(presenter.pendingReleases.isEmpty)
    }

    @Test func aDeveloperPreviewNeverChangesTheSeenVersion() {
        let (presenter, seenStore, cleanUp) = makePresenter(pendingReleases: [Self.release("0.3.0")], lastSeenVersion: "0.2.0")
        defer { cleanUp() }

        presenter.preview(Self.release("0.3.0"))
        #expect(presenter.presentation?.reason == .developerPreview)
        #expect(presenter.presentation?.marksSeenWhenClosed == false)
        presenter.close()

        #expect(presenter.presentation == nil)
        #expect(seenStore.lastSeenVersion == "0.2.0")
        // The real one still waits for its quiet moment.
        #expect(presenter.pendingReleases.map(\.version) == ["0.3.0"])
        #expect(presenter.showPendingReleasesIfQuiet(Self.quietMoment))
    }

    @Test func aPreviewOfANewerReleaseMarksNothingEither() {
        let (presenter, seenStore, cleanUp) = makePresenter(pendingReleases: [])
        defer { cleanUp() }

        presenter.preview(Self.release("9.0.0"))
        presenter.close()

        #expect(seenStore.lastSeenVersion == nil)
    }

    @Test func reopeningAReleaseMarksItSeenAndDropsItFromWhatWaits() {
        let (presenter, seenStore, cleanUp) = makePresenter(pendingReleases: [Self.release("0.3.0")])
        defer { cleanUp() }

        presenter.reopen(Self.release("0.3.0"))
        #expect(presenter.presentation?.reason == .reopenedByUser)
        #expect(presenter.presentation?.releases.map(\.version) == ["0.3.0"])
        presenter.close()

        #expect(seenStore.lastSeenVersion == "0.3.0")
        #expect(presenter.pendingReleases.isEmpty)
        #expect(!presenter.showPendingReleasesIfQuiet(Self.quietMoment))
    }

    @Test func pendingReleasesDontReplaceASheetThatsOpen() {
        let (presenter, _, cleanUp) = makePresenter(pendingReleases: [Self.release("0.3.0")])
        defer { cleanUp() }
        presenter.preview(Self.release("0.3.0"))

        #expect(!presenter.showPendingReleasesIfQuiet(Self.quietMoment))
        #expect(presenter.presentation?.reason == .developerPreview)
    }

    @Test func closingWithNothingOpenDoesNothing() {
        let (presenter, seenStore, cleanUp) = makePresenter(pendingReleases: [Self.release("0.3.0")])
        defer { cleanUp() }
        presenter.close()
        #expect(seenStore.lastSeenVersion == nil)
        #expect(presenter.pendingReleases.count == 1)
    }

    // MARK: - Try it in chat

    /// A chat view model on a throwaway chat folder and defaults suite, so
    /// the user's real chats are never touched.
    private func makeIsolatedTextChatViewModel() -> (
        textChatViewModel: TextChatViewModel,
        chatConversationStore: ChatConversationStore,
        cleanUp: () -> Void
    ) {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-tests-whats-new-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "elfhub-tests-whats-new-chat-\(UUID().uuidString)"
        let chatConversationStore = ChatConversationStore(
            storageDirectoryURL: storageDirectoryURL,
            userDefaults: UserDefaults(suiteName: userDefaultsSuiteName)!
        )
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        return (textChatViewModel, chatConversationStore, {
            try? FileManager.default.removeItem(at: storageDirectoryURL)
            UserDefaults().removePersistentDomain(forName: userDefaultsSuiteName)
        })
    }

    @Test func anExampleLandsInTheComposerUnsent() {
        let (textChatViewModel, chatConversationStore, cleanUp) = makeIsolatedTextChatViewModel()
        defer { cleanUp() }

        let sectionShowingTheComposer = textChatViewModel.placeExampleInComposer(exampleWords: "Make me a packing checklist.")

        #expect(sectionShowingTheComposer == .chat)
        #expect(textChatViewModel.draft == "Make me a packing checklist.")
        // Plain words, not a quote: sent, they'd be the user's own.
        #expect(!textChatViewModel.composerHoldsServicesQuote)
        // Nothing was sent: no message, no reply on its way, no chat saved.
        #expect(textChatViewModel.messages.isEmpty)
        #expect(!textChatViewModel.isResponding)
        #expect(textChatViewModel.activeConversation.messages.isEmpty)
    }

    @Test func anExampleGoesUnderWhatTheUserHadTyped() {
        let (textChatViewModel, _, cleanUp) = makeIsolatedTextChatViewModel()
        defer { cleanUp() }
        textChatViewModel.draft = "half a thought"

        textChatViewModel.placeExampleInComposer(exampleWords: "Make me a packing checklist.")

        #expect(textChatViewModel.draft == "half a thought\n\nMake me a packing checklist.")
        #expect(textChatViewModel.messages.isEmpty)
    }

    @Test func blankExampleWordsLeaveTheComposerAsItWas() {
        let (textChatViewModel, _, cleanUp) = makeIsolatedTextChatViewModel()
        defer { cleanUp() }
        textChatViewModel.draft = "half a thought"

        textChatViewModel.placeExampleInComposer(exampleWords: "  \n ")

        #expect(textChatViewModel.draft == "half a thought")
    }

    // MARK: - Onboarding again, and a sheet over a sheet

    @Test func aReleaseSeenSinceLaunchIsDroppedBeforeItShows() {
        // Redo onboarding while 0.3.0 waits: Finish records it seen.
        let (presenter, seenStore, cleanUp) = makePresenter(pendingReleases: [Self.release("0.4.0"), Self.release("0.3.0")])
        defer { cleanUp() }
        seenStore.markSeen(version: "0.3.0")

        #expect(presenter.showPendingReleasesIfQuiet(Self.quietMoment))
        #expect(presenter.presentation?.releases.map(\.version) == ["0.4.0"])

        let (presenterSeenAll, seenStoreSeenAll, cleanUpSeenAll) = makePresenter(pendingReleases: [Self.release("0.3.0")])
        defer { cleanUpSeenAll() }
        seenStoreSeenAll.markSeen(version: "0.3.0")
        #expect(!presenterSeenAll.showPendingReleasesIfQuiet(Self.quietMoment))
        #expect(presenterSeenAll.presentation == nil)
        #expect(presenterSeenAll.pendingReleases.isEmpty)
    }

    @Test func finishingOnboardingRecordsTheVersionSeenAndClearsWhatWaits() {
        let (presenter, seenStore, cleanUp) = makePresenter(pendingReleases: [Self.release("0.3.0")], lastSeenVersion: "0.2.0")
        defer { cleanUp() }

        presenter.noteOnboardingCompleted(currentVersion: "0.3.0")

        #expect(seenStore.lastSeenVersion == "0.3.0")
        #expect(presenter.pendingReleases.isEmpty)
        #expect(!presenter.showPendingReleasesIfQuiet(Self.quietMoment))
    }

    @Test func reopeningOverTheUpdateSheetRecordsTheUpdateSeenFirst() {
        let (presenter, seenStore, cleanUp) = makePresenter(pendingReleases: [Self.release("0.4.0")], lastSeenVersion: "0.2.0")
        defer { cleanUp() }
        presenter.showPendingReleasesIfQuiet(Self.quietMoment)

        presenter.reopen(Self.release("0.3.0"))

        #expect(seenStore.lastSeenVersion == "0.4.0")
        #expect(presenter.presentation?.reason == .reopenedByUser)
        #expect(presenter.presentation?.releases.map(\.version) == ["0.3.0"])
    }

    @Test func aPreviewOverTheUpdateSheetRecordsTheUpdateSeenFirst() {
        let (presenter, seenStore, cleanUp) = makePresenter(pendingReleases: [Self.release("0.3.0")], lastSeenVersion: "0.2.0")
        defer { cleanUp() }
        presenter.showPendingReleasesIfQuiet(Self.quietMoment)

        presenter.preview(Self.release("0.3.0"))

        #expect(seenStore.lastSeenVersion == "0.3.0")
        #expect(presenter.presentation?.reason == .developerPreview)
        // Closing the preview changes nothing more.
        presenter.close()
        #expect(seenStore.lastSeenVersion == "0.3.0")
    }

    @Test func aSheetGoingAwayDuringASwapDoesntCloseTheNewOne() {
        let (presenter, seenStore, cleanUp) = makePresenter(pendingReleases: [Self.release("0.3.0")], lastSeenVersion: "0.2.0")
        defer { cleanUp() }
        presenter.showPendingReleasesIfQuiet(Self.quietMoment)
        let updatePresentationIdentifier = presenter.presentation!.id
        presenter.noteSheetAppeared(presentationIdentifier: updatePresentationIdentifier)

        presenter.preview(Self.release("0.3.0"))
        let previewPresentationIdentifier = presenter.presentation!.id
        // SwiftUI may write nil while it takes the old sheet down.
        presenter.closeBecauseTheSheetWentAway()

        #expect(presenter.presentation?.id == previewPresentationIdentifier)

        // Once the new sheet is up, its own going away closes it.
        presenter.noteSheetAppeared(presentationIdentifier: previewPresentationIdentifier)
        presenter.closeBecauseTheSheetWentAway()
        #expect(presenter.presentation == nil)
        #expect(seenStore.lastSeenVersion == "0.3.0")
    }

    @Test func anotherSheetSetsWhatsNewAsideWithoutRecordingIt() {
        let (presenter, seenStore, cleanUp) = makePresenter(pendingReleases: [Self.release("0.3.0")], lastSeenVersion: "0.2.0")
        defer { cleanUp() }
        presenter.showPendingReleasesIfQuiet(Self.quietMoment)
        presenter.notePageShown(pageIndex: 1)

        presenter.setAsideForAnotherSheet()

        #expect(presenter.presentation == nil)
        #expect(seenStore.lastSeenVersion == "0.2.0")
        // It isn't lost: the sidebar's row continues it on the same page.
        #expect(presenter.savedWalk?.startPageIndex == 1)
        presenter.resumeSavedWalk()
        #expect(presenter.presentation?.releases.map(\.version) == ["0.3.0"])
        #expect(presenter.presentation?.startPageIndex == 1)
    }

    @Test func settingAsideAPreviewOrNothingChangesNothing() {
        let (presenter, seenStore, cleanUp) = makePresenter(pendingReleases: [], lastSeenVersion: "0.2.0")
        defer { cleanUp() }
        presenter.setAsideForAnotherSheet()
        presenter.preview(Self.release("0.3.0"))

        presenter.setAsideForAnotherSheet()

        #expect(presenter.presentation == nil)
        #expect(seenStore.lastSeenVersion == "0.2.0")
        #expect(presenter.pendingReleases.isEmpty)
    }

    // MARK: - The quiet moment's facts

    @Test func handsFreeOnIsNotAQuietMoment() {
        var withHandsFreeOn = Self.quietMoment
        withHandsFreeOn.isHandsFreeOn = true
        #expect(!withHandsFreeOn.allowsShowingWhatsNew)
    }

    @Test func theQuietMomentReadsTheSameFactsAsRelaunch() {
        let idle = AppRelaunchAvailability(
            isReplyRunning: false, isScreenWorkRunning: false, isHandsFreeOn: false, isBackgroundTaskRunning: false, isTourActive: false
        )
        #expect(WhatsNewQuietMomentFacts(isSetupComplete: true, isAnotherSheetOpen: false, appActivity: idle) == Self.quietMoment)

        var busyActivities: [AppRelaunchAvailability] = []
        for keyPath in [\AppRelaunchAvailability.isReplyRunning, \.isScreenWorkRunning, \.isHandsFreeOn, \.isTourActive] {
            var busy = idle
            busy[keyPath: keyPath] = true
            busyActivities.append(busy)
        }
        for busyActivity in busyActivities {
            let facts = WhatsNewQuietMomentFacts(isSetupComplete: true, isAnotherSheetOpen: false, appActivity: busyActivity)
            #expect(!facts.allowsShowingWhatsNew, "\(busyActivity)")
        }
        // A background task runs on its own: What's new doesn't wait for it.
        var withABackgroundTask = idle
        withABackgroundTask.isBackgroundTaskRunning = true
        #expect(WhatsNewQuietMomentFacts(isSetupComplete: true, isAnotherSheetOpen: false, appActivity: withABackgroundTask).allowsShowingWhatsNew)
        #expect(!WhatsNewQuietMomentFacts(isSetupComplete: false, isAnotherSheetOpen: false, appActivity: idle).allowsShowingWhatsNew)
        #expect(!WhatsNewQuietMomentFacts(isSetupComplete: true, isAnotherSheetOpen: true, appActivity: idle).allowsShowingWhatsNew)
    }

    @Test func theManagerReadsItsOwnStateIntoTheFacts() {
        let companionManager = CompanionManager.shared
        let facts = companionManager.whatsNewQuietMomentFacts(isSetupComplete: true, isAnotherSheetOpen: false)
        let appActivity = companionManager.appRelaunchAvailability
        #expect(facts.isReplyRunning == appActivity.isReplyRunning)
        #expect(facts.isScreenWorkRunning == appActivity.isScreenWorkRunning)
        #expect(facts.isHandsFreeOn == appActivity.isHandsFreeOn)
        #expect(facts.isTourActive == appActivity.isTourActive)
        #expect(facts.isSetupComplete)
        #expect(!facts.isAnotherSheetOpen)
    }

    // MARK: - Where What's new keeps its records

    @Test func theTestHostNeverKeepsWhatsNewInTheAppsOwnDefaults() {
        let seenStore = CompanionManager.shared.whatsNewPresenter.seenStore
        #expect(seenStore.userDefaults !== UserDefaults.standard)
        #expect(CompanionManager.shared.whatsNewPresenter.pendingReleases.isEmpty)
    }

    @Test func aDevelopmentBuildWithThePublishedIdNeverWritesTheRecords() {
        #expect(!WhatsNewRecordKeeping.recordsAreWritable(bundleShortVersion: "0.0.0", bundleIdentifier: "com.elfhub.os"))
        // The maintainer's and the tests' builds have their own ids and defaults.
        #expect(WhatsNewRecordKeeping.recordsAreWritable(bundleShortVersion: "0.0.0", bundleIdentifier: "com.elfhub.os.dev"))
        #expect(WhatsNewRecordKeeping.recordsAreWritable(bundleShortVersion: "0.0.0", bundleIdentifier: "com.elfhub.os.tests"))
        // A released build always does.
        #expect(WhatsNewRecordKeeping.recordsAreWritable(bundleShortVersion: "0.3.0", bundleIdentifier: "com.elfhub.os"))
        #expect(WhatsNewRecordKeeping.recordsAreWritable(bundleShortVersion: "0.3.0", bundleIdentifier: nil))
    }

    @Test func aStoreThatMayNotWriteRecordsNothing() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-readonly-\(UUID().uuidString)"
        let throwawayUserDefaults = UserDefaults(suiteName: userDefaultsSuiteName)!
        defer { UserDefaults().removePersistentDomain(forName: userDefaultsSuiteName) }
        let seenStore = WhatsNewSeenStore(userDefaults: throwawayUserDefaults, recordsAreWritable: false)
        let presenter = WhatsNewPresenter(pendingReleases: [Self.release("0.3.0")], seenStore: seenStore)

        seenStore.markSeen(version: "0.3.0")
        presenter.showPendingReleasesIfQuiet(Self.quietMoment)
        presenter.close()
        presenter.noteOnboardingCompleted(currentVersion: "0.3.0")

        #expect(seenStore.lastSeenVersion == nil)
        #expect(throwawayUserDefaults.dictionaryRepresentation()[WhatsNewSeenStore.lastSeenVersionDefaultsKey] == nil)
    }

    // MARK: - A page's button

    /// Records which of the host's doors an action went through.
    private final class RecordingActionHost {
        var placedExamples: [String] = []
        var shownSettingsPages: [SettingsCategory] = []
        var openedLinks: [URL] = []
        var toursStarted = 0
        var timesMainWindowBroughtForward = 0

        var host: WhatsNewActionHost {
            WhatsNewActionHost(
                placeExampleInComposer: { exampleWords in self.placedExamples.append(exampleWords) },
                showSettingsPage: { settingsCategory in self.shownSettingsPages.append(settingsCategory) },
                openElfhubLink: { linkURL in self.openedLinks.append(linkURL) },
                startTour: { self.toursStarted += 1 },
                bringMainWindowForward: { self.timesMainWindowBroughtForward += 1 }
            )
        }

        var everythingDone: Int {
            placedExamples.count + shownSettingsPages.count + openedLinks.count + toursStarted + timesMainWindowBroughtForward
        }
    }

    @Test func eachButtonClosesTheSheetAndGoesWhereItSays() throws {
        let (presenter, _, cleanUp) = makePresenter(pendingReleases: [])
        defer { cleanUp() }
        let recordingActionHost = RecordingActionHost()

        presenter.reopen(Self.release("0.3.0"))
        presenter.perform(.tryInChat(exampleWords: "Make me a list."), hasCompletedOnboarding: true, host: recordingActionHost.host)
        #expect(presenter.presentation == nil)
        #expect(recordingActionHost.placedExamples == ["Make me a list."])

        presenter.reopen(Self.release("0.3.0"))
        presenter.perform(.openSettings(.tools), hasCompletedOnboarding: true, host: recordingActionHost.host)
        #expect(presenter.presentation == nil)
        #expect(recordingActionHost.shownSettingsPages == [.tools])

        presenter.reopen(Self.release("0.3.0"))
        presenter.perform(.openLink(.settings(.kits)), hasCompletedOnboarding: true, host: recordingActionHost.host)
        #expect(presenter.presentation == nil)
        let openedLink = try #require(recordingActionHost.openedLinks.first)
        #expect(ElfhubLinkRouter.destination(for: openedLink) == .settings(.kits))

        presenter.reopen(Self.release("0.3.0"))
        presenter.perform(.startTour, hasCompletedOnboarding: true, host: recordingActionHost.host)
        #expect(presenter.presentation == nil)
        #expect(recordingActionHost.toursStarted == 1)
        #expect(recordingActionHost.everythingDone == 4)
    }

    @Test func aSetupStepIsInlineAndNeverClosesTheSheet() {
        let (presenter, _, cleanUp) = makePresenter(pendingReleases: [])
        defer { cleanUp() }
        let recordingActionHost = RecordingActionHost()
        presenter.reopen(Self.release("0.3.0"))

        presenter.perform(.setup(.appLanguage), hasCompletedOnboarding: true, host: recordingActionHost.host)

        #expect(presenter.presentation != nil)
        #expect(recordingActionHost.everythingDone == 0)
    }

    @Test func beforeSetupIsDoneAButtonOnlyBringsTheWindowForward() {
        let (presenter, _, cleanUp) = makePresenter(pendingReleases: [])
        defer { cleanUp() }
        let recordingActionHost = RecordingActionHost()

        for whatsNewAction in [WhatsNewAction.tryInChat(exampleWords: "Hi."), .openSettings(.tools), .startTour] {
            presenter.preview(Self.release("0.3.0"))
            presenter.perform(whatsNewAction, hasCompletedOnboarding: false, host: recordingActionHost.host)
            #expect(presenter.presentation == nil)
        }

        #expect(recordingActionHost.timesMainWindowBroughtForward == 3)
        #expect(recordingActionHost.everythingDone == 3)
    }

    @Test func aPreviewsTryItRecordsNothing() {
        let (presenter, seenStore, cleanUp) = makePresenter(pendingReleases: [Self.release("0.3.0")], lastSeenVersion: "0.2.0")
        defer { cleanUp() }
        let recordingActionHost = RecordingActionHost()
        presenter.preview(Self.release("0.3.0"))

        presenter.perform(.tryInChat(exampleWords: "Make me a list."), hasCompletedOnboarding: true, host: recordingActionHost.host)

        #expect(recordingActionHost.placedExamples == ["Make me a list."])
        #expect(seenStore.lastSeenVersion == "0.2.0")
        #expect(presenter.pendingReleases.map(\.version) == ["0.3.0"])
    }

    @Test func tryItThroughTheRealComposerSendsNothing() {
        let (presenter, _, cleanUp) = makePresenter(pendingReleases: [])
        defer { cleanUp() }
        let (textChatViewModel, chatConversationStore, cleanUpChat) = makeIsolatedTextChatViewModel()
        defer { cleanUpChat() }
        var actionHost = RecordingActionHost().host
        actionHost.placeExampleInComposer = { exampleWords in textChatViewModel.placeExampleInComposer(exampleWords: exampleWords) }
        presenter.reopen(Self.release("0.3.0"))

        presenter.perform(.tryInChat(exampleWords: "Make me a packing checklist."), hasCompletedOnboarding: true, host: actionHost)

        #expect(textChatViewModel.draft == "Make me a packing checklist.")
        #expect(textChatViewModel.messages.isEmpty)
        #expect(!textChatViewModel.isResponding)
        #expect(textChatViewModel.activeConversation.messages.isEmpty)
    }

    // MARK: - A walk that can be continued

    /// A presenter whose catalog is made up, with a progress store on the
    /// same throwaway suite as its seen store.
    private func makeWalkPresenter(
        catalog madeUpCatalog: [WhatsNewRelease]? = nil,
        pendingVersions: [String] = ["0.3.0"],
        lastSeenVersion: String? = "0.2.0",
        savedProgress: WhatsNewWalkProgress? = nil,
        userDefaultsSuiteName: String
    ) -> (presenter: WhatsNewPresenter, seenStore: WhatsNewSeenStore, progressStore: WhatsNewProgressStore) {
        let catalog = madeUpCatalog ?? [Self.release("0.3.0", pageCount: 4)]
        let throwawayUserDefaults = UserDefaults(suiteName: userDefaultsSuiteName)!
        let seenStore = WhatsNewSeenStore(userDefaults: throwawayUserDefaults)
        let progressStore = WhatsNewProgressStore(userDefaults: throwawayUserDefaults)
        if let lastSeenVersion { seenStore.markSeen(version: lastSeenVersion) }
        if let savedProgress { progressStore.save(savedProgress) }
        let pendingReleases = catalog.filter { pendingVersions.contains($0.version) }
        let presenter = WhatsNewPresenter(
            pendingReleases: pendingReleases,
            seenStore: seenStore,
            progressStore: progressStore,
            catalog: catalog
        )
        return (presenter, seenStore, progressStore)
    }

    private static func removeSuite(_ userDefaultsSuiteName: String) {
        UserDefaults().removePersistentDomain(forName: userDefaultsSuiteName)
    }

    @Test func theProgressStoreKeepsTheWalkAndForgetsIt() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-progress-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let progressStore = WhatsNewProgressStore(userDefaults: UserDefaults(suiteName: userDefaultsSuiteName)!)
        #expect(progressStore.load() == nil)

        let walkProgress = WhatsNewWalkProgress(releaseVersions: ["0.4.0", "0.3.0"], nextPageIndex: 3)
        progressStore.save(walkProgress)
        #expect(progressStore.load() == walkProgress)
        progressStore.clear()
        #expect(progressStore.load() == nil)

        let readOnlyProgressStore = WhatsNewProgressStore(userDefaults: UserDefaults(suiteName: userDefaultsSuiteName)!, recordsAreWritable: false)
        readOnlyProgressStore.save(walkProgress)
        #expect(readOnlyProgressStore.load() == nil)
    }

    @Test func aPageButtonPausesTheWalkAtTheNextPage() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let (presenter, seenStore, progressStore) = makeWalkPresenter(userDefaultsSuiteName: userDefaultsSuiteName)
        presenter.showPendingReleasesIfQuiet(Self.quietMoment)
        presenter.notePageShown(pageIndex: 1)

        presenter.perform(.openSettings(.tools), hasCompletedOnboarding: true, host: RecordingActionHost().host)

        #expect(presenter.presentation == nil)
        // Not finished: nothing recorded seen, and the row continues on page 3 of 4.
        #expect(seenStore.lastSeenVersion == "0.2.0")
        #expect(progressStore.load() == WhatsNewWalkProgress(releaseVersions: ["0.3.0"], nextPageIndex: 2))
        #expect(presenter.savedWalk?.startPageIndex == 2)
        #expect(presenter.savedWalk?.shownPages.count == 4)
        // The update sheet doesn't come back by itself.
        #expect(!presenter.showPendingReleasesIfQuiet(Self.quietMoment))

        presenter.resumeSavedWalk()
        #expect(presenter.presentation?.startPageIndex == 2)
        #expect(presenter.presentation?.marksSeenWhenClosed == true)
    }

    @Test func aButtonOnTheLastPageFinishesTheWalk() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let (presenter, seenStore, progressStore) = makeWalkPresenter(userDefaultsSuiteName: userDefaultsSuiteName)
        presenter.showPendingReleasesIfQuiet(Self.quietMoment)
        presenter.notePageShown(pageIndex: 3)

        presenter.perform(.startTour, hasCompletedOnboarding: true, host: RecordingActionHost().host)

        #expect(seenStore.lastSeenVersion == "0.3.0")
        #expect(progressStore.load() == nil)
        #expect(presenter.savedWalk == nil)
    }

    @Test func skipDoneOrEscFinishesAContinuedWalk() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let (presenter, seenStore, progressStore) = makeWalkPresenter(userDefaultsSuiteName: userDefaultsSuiteName)
        presenter.showPendingReleasesIfQuiet(Self.quietMoment)
        presenter.perform(.openSettings(.tools), hasCompletedOnboarding: true, host: RecordingActionHost().host)
        presenter.resumeSavedWalk()

        presenter.close()

        #expect(seenStore.lastSeenVersion == "0.3.0")
        #expect(progressStore.load() == nil)
        #expect(presenter.savedWalk == nil)
    }

    @Test func doneWithWhatsNewFromTheRowRecordsItSeen() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let (presenter, seenStore, progressStore) = makeWalkPresenter(userDefaultsSuiteName: userDefaultsSuiteName)
        presenter.showPendingReleasesIfQuiet(Self.quietMoment)
        presenter.perform(.openSettings(.tools), hasCompletedOnboarding: true, host: RecordingActionHost().host)

        presenter.finishSavedWalk()

        #expect(seenStore.lastSeenVersion == "0.3.0")
        #expect(progressStore.load() == nil)
        #expect(presenter.savedWalk == nil)
    }

    @Test func aSavedWalkIsTheWayBackAtTheNextLaunch() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let (presenter, _, _) = makeWalkPresenter(
            savedProgress: WhatsNewWalkProgress(releaseVersions: ["0.3.0"], nextPageIndex: 2),
            userDefaultsSuiteName: userDefaultsSuiteName
        )

        #expect(presenter.savedWalk?.startPageIndex == 2)
        // The row is the way back: no sheet by itself.
        #expect(!presenter.showPendingReleasesIfQuiet(Self.quietMoment))
        #expect(presenter.presentation == nil)
    }

    @Test func aWalkAlreadySeenOrPastANewerReleaseIsForgotten() {
        let seenSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(seenSuiteName) }
        let (seenPresenter, _, seenProgressStore) = makeWalkPresenter(
            pendingVersions: [],
            lastSeenVersion: "0.3.0",
            savedProgress: WhatsNewWalkProgress(releaseVersions: ["0.3.0"], nextPageIndex: 2),
            userDefaultsSuiteName: seenSuiteName
        )
        #expect(seenPresenter.savedWalk == nil)
        #expect(seenProgressStore.load() == nil)

        // An update came out since the walk was left: the new sheet shows as usual.
        let newerSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(newerSuiteName) }
        let (newerPresenter, _, newerProgressStore) = makeWalkPresenter(
            catalog: [Self.release("0.3.0", pageCount: 4), Self.release("0.4.0", pageCount: 2)],
            pendingVersions: ["0.4.0", "0.3.0"],
            savedProgress: WhatsNewWalkProgress(releaseVersions: ["0.3.0"], nextPageIndex: 2),
            userDefaultsSuiteName: newerSuiteName
        )
        #expect(newerPresenter.savedWalk == nil)
        #expect(newerProgressStore.load() == nil)
        #expect(newerPresenter.showPendingReleasesIfQuiet(Self.quietMoment))
    }

    @Test func aRelaunchFromTheLanguagePageOpensAgainAtTheNextPageOnce() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let (presenter, seenStore, _) = makeWalkPresenter(userDefaultsSuiteName: userDefaultsSuiteName)
        presenter.showPendingReleasesIfQuiet(Self.quietMoment)
        presenter.notePageShown(pageIndex: 2)

        presenter.saveWalkBeforeRelaunch()
        #expect(seenStore.lastSeenVersion == "0.2.0")

        // The next launch: it opens by itself at the next page, once.
        let (relaunchedPresenter, _, relaunchedProgressStore) = makeWalkPresenter(userDefaultsSuiteName: userDefaultsSuiteName)
        #expect(relaunchedPresenter.showPendingReleasesIfQuiet(Self.quietMoment))
        #expect(relaunchedPresenter.presentation?.startPageIndex == 3)
        #expect(relaunchedProgressStore.load()?.opensAgainAfterRelaunch == false)
        let (thirdLaunchPresenter, _, _) = makeWalkPresenter(userDefaultsSuiteName: userDefaultsSuiteName)
        #expect(!thirdLaunchPresenter.showPendingReleasesIfQuiet(Self.quietMoment))
        #expect(thirdLaunchPresenter.savedWalk?.startPageIndex == 3)
    }

    @Test func aPreviewNeverWritesProgress() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let (presenter, _, progressStore) = makeWalkPresenter(pendingVersions: [], userDefaultsSuiteName: userDefaultsSuiteName)

        presenter.preview(Self.release("0.3.0", pageCount: 4))
        presenter.notePageShown(pageIndex: 1)
        presenter.saveWalkBeforeRelaunch()
        presenter.perform(.openSettings(.tools), hasCompletedOnboarding: true, host: RecordingActionHost().host)
        presenter.preview(Self.release("0.3.0", pageCount: 4))
        presenter.setAsideForAnotherSheet()

        #expect(progressStore.load() == nil)
        #expect(presenter.savedWalk == nil)
    }

    @Test func finishingOnboardingForgetsASavedWalk() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let (presenter, _, progressStore) = makeWalkPresenter(
            savedProgress: WhatsNewWalkProgress(releaseVersions: ["0.3.0"], nextPageIndex: 2),
            userDefaultsSuiteName: userDefaultsSuiteName
        )

        presenter.noteOnboardingCompleted(currentVersion: "0.3.0")

        #expect(presenter.savedWalk == nil)
        #expect(progressStore.load() == nil)
    }

    @Test func theSheetGoingAwayByItselfPausesTheWalk() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let (presenter, seenStore, _) = makeWalkPresenter(userDefaultsSuiteName: userDefaultsSuiteName)
        presenter.showPendingReleasesIfQuiet(Self.quietMoment)
        presenter.noteSheetAppeared(presentationIdentifier: presenter.presentation!.id)
        presenter.notePageShown(pageIndex: 1)

        presenter.closeBecauseTheSheetWentAway()

        #expect(presenter.presentation == nil)
        #expect(seenStore.lastSeenVersion == "0.2.0")
        #expect(presenter.savedWalk?.startPageIndex == 1)
    }

    // MARK: - Review rulings (WN5)

    @Test func aWalkReopenedByTheUserIsKeptThoughItsReleaseWasSeen() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let (presenter, _, progressStore) = makeWalkPresenter(
            pendingVersions: [],
            lastSeenVersion: "0.3.0",
            userDefaultsSuiteName: userDefaultsSuiteName
        )
        presenter.reopen(Self.release("0.3.0", pageCount: 4))
        presenter.perform(.openSettings(.tools), hasCompletedOnboarding: true, host: RecordingActionHost().host)
        #expect(progressStore.load()?.reason == .reopenedByUser)

        // The next launch: the row is still the way back, though 0.3.0 was seen.
        let (relaunchedPresenter, _, relaunchedProgressStore) = makeWalkPresenter(
            pendingVersions: [],
            lastSeenVersion: "0.3.0",
            userDefaultsSuiteName: userDefaultsSuiteName
        )
        #expect(relaunchedPresenter.savedWalk?.startPageIndex == 1)
        #expect(relaunchedPresenter.savedWalk?.reason == .reopenedByUser)
        #expect(relaunchedProgressStore.load() != nil)
    }

    @Test func aReopenedWalkIsDroppedWhenANewerReleaseWaits() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let catalog = [Self.release("0.3.0", pageCount: 4), Self.release("0.4.0", pageCount: 2)]
        let (presenter, _, progressStore) = makeWalkPresenter(
            catalog: catalog,
            pendingVersions: ["0.4.0"],
            lastSeenVersion: "0.3.0",
            savedProgress: WhatsNewWalkProgress(releaseVersions: ["0.3.0"], nextPageIndex: 2, reason: .reopenedByUser),
            userDefaultsSuiteName: userDefaultsSuiteName
        )
        #expect(presenter.savedWalk == nil)
        #expect(progressStore.load() == nil)
        #expect(presenter.showPendingReleasesIfQuiet(Self.quietMoment))
    }

    @Test func aReopenedWalksLanguageRelaunchOpensItAgainOnce() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let (presenter, _, _) = makeWalkPresenter(pendingVersions: [], lastSeenVersion: "0.3.0", userDefaultsSuiteName: userDefaultsSuiteName)
        presenter.reopen(Self.release("0.3.0", pageCount: 4))
        presenter.notePageShown(pageIndex: 1)

        presenter.saveWalkBeforeRelaunch()

        let (relaunchedPresenter, _, _) = makeWalkPresenter(pendingVersions: [], lastSeenVersion: "0.3.0", userDefaultsSuiteName: userDefaultsSuiteName)
        #expect(relaunchedPresenter.showPendingReleasesIfQuiet(Self.quietMoment))
        #expect(relaunchedPresenter.presentation?.startPageIndex == 2)
        #expect(relaunchedPresenter.presentation?.reason == .reopenedByUser)
        let (thirdLaunchPresenter, _, _) = makeWalkPresenter(pendingVersions: [], lastSeenVersion: "0.3.0", userDefaultsSuiteName: userDefaultsSuiteName)
        #expect(!thirdLaunchPresenter.showPendingReleasesIfQuiet(Self.quietMoment))
        #expect(thirdLaunchPresenter.savedWalk?.startPageIndex == 2)
    }

    @Test func aRelaunchFromTheLastPageFinishesTheWalk() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let (presenter, seenStore, progressStore) = makeWalkPresenter(userDefaultsSuiteName: userDefaultsSuiteName)
        presenter.showPendingReleasesIfQuiet(Self.quietMoment)
        presenter.notePageShown(pageIndex: 3)

        presenter.saveWalkBeforeRelaunch()

        #expect(seenStore.lastSeenVersion == "0.3.0")
        #expect(progressStore.load() == nil)
        #expect(presenter.savedWalk == nil)
    }

    @Test func aFailedRelaunchKeepsTheWalkButNotItsReopening() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let (presenter, _, progressStore) = makeWalkPresenter(userDefaultsSuiteName: userDefaultsSuiteName)
        presenter.showPendingReleasesIfQuiet(Self.quietMoment)
        presenter.notePageShown(pageIndex: 1)
        presenter.saveWalkBeforeRelaunch()
        #expect(progressStore.load()?.opensAgainAfterRelaunch == true)

        presenter.noteRelaunchFailed()

        #expect(progressStore.load() == WhatsNewWalkProgress(releaseVersions: ["0.3.0"], nextPageIndex: 2))
        let (nextLaunchPresenter, _, _) = makeWalkPresenter(userDefaultsSuiteName: userDefaultsSuiteName)
        #expect(!nextLaunchPresenter.showPendingReleasesIfQuiet(Self.quietMoment))
        #expect(nextLaunchPresenter.savedWalk?.startPageIndex == 2)
    }

    @Test func aSheetGoingAwayBeforeItAppearedStillPausesTheWalk() {
        let userDefaultsSuiteName = "elfhub-tests-whats-new-walk-\(UUID().uuidString)"
        defer { Self.removeSuite(userDefaultsSuiteName) }
        let (presenter, seenStore, _) = makeWalkPresenter(userDefaultsSuiteName: userDefaultsSuiteName)
        // The first sheet: SwiftUI writes nil before its onAppear ran.
        presenter.showPendingReleasesIfQuiet(Self.quietMoment)
        presenter.closeBecauseTheSheetWentAway()
        #expect(presenter.presentation == nil)
        #expect(seenStore.lastSeenVersion == "0.2.0")
        #expect(presenter.savedWalk?.startPageIndex == 0)

        // After a sheet was up and fully went away, the next one too.
        presenter.resumeSavedWalk()
        presenter.noteSheetAppeared(presentationIdentifier: presenter.presentation!.id)
        presenter.closeBecauseTheSheetWentAway()
        presenter.noteSheetDismissed()
        presenter.resumeSavedWalk()
        #expect(presenter.presentation != nil)
        presenter.closeBecauseTheSheetWentAway()
        #expect(presenter.presentation == nil)
    }

    @Test func aWalkSavedBeforeItsReasonWasKeptReadsAsAnUpdate() throws {
        let olderSavedData = Data(#"{"releaseVersions":["0.3.0"],"nextPageIndex":2,"opensAgainAfterRelaunch":false}"#.utf8)
        let walkProgress = try JSONDecoder().decode(WhatsNewWalkProgress.self, from: olderSavedData)
        #expect(walkProgress == WhatsNewWalkProgress(releaseVersions: ["0.3.0"], nextPageIndex: 2))
        #expect(walkProgress.reason == .afterUpdate)
    }
}
