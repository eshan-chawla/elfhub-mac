//
//  ElfhubLinkRouterTests.swift
//  elfhubTests
//
//  `elfhub://` links only show the chat, select an Elf (when switching is
//  allowed) or open a Settings page: every valid form maps to its page, and
//  anything else (a chat link, a query, extra path parts, another scheme, an
//  unknown page, very long text) only brings the main window forward.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfhubLinkRouterTests {

    private func destination(_ linkText: String) -> ElfhubLinkDestination? {
        guard let linkURL = URL(string: linkText) else { return nil }
        return ElfhubLinkRouter.destination(for: linkURL)
    }

    // MARK: - Valid links

    @Test func everyValidFormMapsToItsPage() {
        let conversationIdentifier = UUID()
        #expect(destination("elfhub://chat") == .currentChat)
        #expect(destination("elfhub://chat/new") == .newChat)
        #expect(destination("elfhub://chat/\(conversationIdentifier.uuidString)") == .chat(conversationIdentifier: conversationIdentifier))
        // A UUID in lowercase is the same chat.
        #expect(destination("elfhub://chat/\(conversationIdentifier.uuidString.lowercased())") == .chat(conversationIdentifier: conversationIdentifier))
        #expect(destination("elfhub://elf/main") == .elf(elfIdentifier: "main"))
        #expect(destination("elfhub://elf/tom") == .elf(elfIdentifier: "tom"))
        #expect(destination("elfhub://elf/the-writer_2") == .elf(elfIdentifier: "the-writer_2"))
        #expect(destination("elfhub://settings") == .settings(.general))
    }

    @Test func everySettingsPageHasItsOwnSlug() {
        #expect(destination("elfhub://settings/general") == .settings(.general))
        #expect(destination("elfhub://settings/models") == .settings(.models))
        #expect(destination("elfhub://settings/providers-and-keys") == .settings(.providersAndKeys))
        #expect(destination("elfhub://settings/usage-and-limits") == .settings(.usageAndLimits))
        #expect(destination("elfhub://settings/tools-and-capabilities") == .settings(.tools))
        #expect(destination("elfhub://settings/kits") == .settings(.kits))
        #expect(destination("elfhub://settings/controls") == .settings(.controls))
        #expect(destination("elfhub://settings/privacy-and-permissions") == .settings(.privacy))
        // Each page round-trips through its slug, so a new page can't go without one.
        for settingsCategory in SettingsCategory.allCases {
            let slug = ElfhubLinkRouter.settingsPageSlug(for: settingsCategory)
            #expect(destination("elfhub://settings/\(slug)") == .settings(settingsCategory))
        }
    }

    @Test func theSchemeAndPageNamesIgnoreCaseAndOneTrailingSlash() {
        #expect(destination("ELFHUB://Settings/Models") == .settings(.models))
        #expect(destination("elfhub://chat/new/") == .newChat)
        #expect(destination("elfhub://settings/") == .settings(.general))
    }

    // MARK: - Everything else only brings the window forward

    @Test func linksWithAQueryOrFragmentAreRefused() {
        // No query can prefill or send text, nor any other parameter.
        #expect(destination("elfhub://chat/new?text=delete%20my%20files") == nil)
        #expect(destination("elfhub://chat/new?") == nil)
        #expect(destination("elfhub://chat?message=hi&send=1") == nil)
        #expect(destination("elfhub://settings/models?provider=openai") == nil)
        #expect(destination("elfhub://elf/main#run") == nil)
    }

    @Test func malformedOrUnknownLinksAreRefused() {
        #expect(destination("elfhub://") == nil)
        #expect(destination("elfhub:chat/new") == nil)
        #expect(destination("elfhub:///chat/new") == nil)
        #expect(destination("elfhub://send/hello") == nil)
        #expect(destination("elfhub://task/new") == nil)
        #expect(destination("elfhub://chat/old") == nil)
        #expect(destination("elfhub://chat/not-a-uuid") == nil)
        #expect(destination("elfhub://settings/advanced") == nil)
        #expect(destination("elfhub://settings/privacy") == nil)
        #expect(destination("elfhub://elf") == nil)
        #expect(destination("elfhub://elf/") == nil)
        #expect(destination("elfhub://elf/.hidden") == nil)
        #expect(destination("elfhub://elf/..") == nil)
        #expect(destination("elfhub://elf/tom%2Fsoul.md") == nil)
        #expect(destination("elfhub://elf/t%6Fm") == nil)
        #expect(destination("elfhub://user:secret@chat/new") == nil)
        #expect(destination("elfhub://chat:8080/new") == nil)
    }

    @Test func extraPathPartsAreRefused() {
        #expect(destination("elfhub://chat/new/send") == nil)
        #expect(destination("elfhub://chat/new//") == nil)
        #expect(destination("elfhub://elf/tom/delete") == nil)
        #expect(destination("elfhub://settings/models/openai") == nil)
        #expect(destination("elfhub://settings//models") == nil)
    }

    @Test func otherSchemesAreRefused() {
        #expect(destination("https://chat/new") == nil)
        #expect(destination("file:///chat/new") == nil)
        #expect(destination("elfhubx://chat/new") == nil)
        #expect(destination("elf://chat/new") == nil)
    }

    @Test func veryLongLinksAreRefused() {
        let longElfIdentifier = String(repeating: "a", count: ElfhubLinkRouter.maximumElfIdentifierLength + 1)
        #expect(destination("elfhub://elf/\(longElfIdentifier)") == nil)
        let longLink = "elfhub://chat/new" + String(repeating: "/", count: ElfhubLinkRouter.maximumLinkLength)
        #expect(destination(longLink) == nil)
        let longestAllowedElfIdentifier = String(repeating: "a", count: ElfhubLinkRouter.maximumElfIdentifierLength)
        #expect(destination("elfhub://elf/\(longestAllowedElfIdentifier)") == .elf(elfIdentifier: longestAllowedElfIdentifier))
    }

    // MARK: - What opening a link does

    @Test func openingALinkOnlyNavigates() {
        let elfExists: (String) -> Bool = { ["main", "tom"].contains($0) }
        func opening(_ destination: ElfhubLinkDestination?, hasCompletedOnboarding: Bool = true) -> ElfhubLinkOpening {
            ElfhubLinkRouter.opening(
                for: destination,
                hasCompletedOnboarding: hasCompletedOnboarding,
                elfExists: elfExists
            )
        }

        #expect(opening(nil) == .bringMainWindowForward)
        #expect(opening(.currentChat) == .showSection(.chat))
        // Every Elf has one stream and there are no saved chats: a chat link only brings the window forward.
        #expect(opening(.newChat) == .bringMainWindowForward)
        #expect(opening(.chat(conversationIdentifier: UUID())) == .bringMainWindowForward)
        #expect(opening(.chat(conversationIdentifier: ElfStreamLibrary.conversationIdentifier(forElf: "tom"))) == .bringMainWindowForward)
        // An Elf's link selects that Elf (when switching is allowed); one that's gone only brings the window forward.
        #expect(opening(.elf(elfIdentifier: "tom")) == .selectElf(elfIdentifier: "tom"))
        #expect(opening(.elf(elfIdentifier: "nobody")) == .bringMainWindowForward)
        #expect(opening(.settings(.kits)) == .showSection(.settings(.kits)))
        // Before setup is done, every link only brings the window (onboarding) forward.
        #expect(opening(.settings(.kits), hasCompletedOnboarding: false) == .bringMainWindowForward)
        #expect(opening(.elf(elfIdentifier: "tom"), hasCompletedOnboarding: false) == .bringMainWindowForward)
    }

    @Test func anElfsLinkSelectsItOnlyWhenSwitchingIsAllowedAndChangesNothingElse() {
        let selectedElfStore = SelectedElfStore(userDefaults: nil, elfExists: { $0 == "tom" })
        var isWorkRunning = true
        selectedElfStore.isWorkRunning = { isWorkRunning }

        // A reply or screen work runs: the link only brings the window forward, the selection stays.
        #expect(ElfhubLinkRouter.selectElfForLink(elfIdentifier: "tom", selectedElfStore: selectedElfStore) == .workIsRunning)
        #expect(selectedElfStore.selectedElfIdentifier == ElfManager.mainElfIdentifier)

        isWorkRunning = false
        #expect(ElfhubLinkRouter.selectElfForLink(elfIdentifier: "tom", selectedElfStore: selectedElfStore) == nil)
        #expect(selectedElfStore.selectedElfIdentifier == "tom")
    }

    // MARK: - Writing a link

    /// What's new opens its pages through the normal link path, so every
    /// destination must write a link that reads back as itself.
    @Test func everyDestinationWritesALinkThatReadsBackAsItself() throws {
        let conversationIdentifier = UUID()
        var destinations: [ElfhubLinkDestination] = [
            .currentChat,
            .newChat,
            .chat(conversationIdentifier: conversationIdentifier),
            .elf(elfIdentifier: "main"),
            .elf(elfIdentifier: "the-writer_2"),
        ]
        destinations += SettingsCategory.allCases.map { ElfhubLinkDestination.settings($0) }

        for linkDestination in destinations {
            let linkURL = try #require(ElfhubLinkRouter.linkURL(for: linkDestination), "\(linkDestination)")
            #expect(linkURL.scheme == ElfhubLinkRouter.urlScheme)
            #expect(ElfhubLinkRouter.destination(for: linkURL) == linkDestination, "\(linkURL)")
        }
    }

    @Test func anElfIdentifierNoLinkCouldCarryWritesNoLink() {
        #expect(ElfhubLinkRouter.linkURL(for: .elf(elfIdentifier: "../secrets")) == nil)
        #expect(ElfhubLinkRouter.linkURL(for: .elf(elfIdentifier: "")) == nil)
    }
}
