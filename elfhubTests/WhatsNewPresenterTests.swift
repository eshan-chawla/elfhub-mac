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
        #expect(chatConversationStore.conversations.isEmpty)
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
}
