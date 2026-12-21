//
//  WhatsNewCatalog.swift
//  elfhub
//
//  The What's new pages of every release (WhatsNew.swift has the model and
//  the rules). Every release adds an entry here, newest last, or lists its
//  version in `releasesWithoutPages` (a patch release with nothing to walk
//  through); WhatsNewCatalogTests fails a release with notes in
//  release-notes/ that does neither.
//
//  Writing a release's pages: about seven, at most
//  `WhatsNewPresentationPolicy.maximumPagesShownAtOnce`; plain words drawn
//  from its release notes, no internal names; a title in a few words and a
//  body of two or three short sentences; at most one setup step per page;
//  the last page usually offers the tour. Titles and bodies are
//  `String(localized:comment:)`, translated like every string. A Try it
//  example stays English (see `WhatsNewAction.tryInChat`).
//

import Foundation

enum WhatsNewCatalog {
    /// What's new started with this release; releases before it have none.
    static let firstVersionWithWhatsNew = "0.3.0"

    /// Releases that have nothing to walk through (patch releases).
    static let releasesWithoutPages: Set<String> = []

    static let releases: [WhatsNewRelease] = [
        releaseZeroPointThree,
    ]

    // MARK: - 0.3.0

        private static let releaseZeroPointThree = WhatsNewRelease(version: "0.3.0", pages: [
        WhatsNewPage(
            id: "0.3.0.one-conversation-per-elf",
            symbolName: "bubble.left.and.text.bubble.right",
            title: String(localized: "One conversation per Elf", comment: "What's new 0.3.0: page title."),
            body: String(
                localized: "Each Elf now has one continuous conversation: switch Elfs in the sidebar, and search them all with ⌘F. Your earlier chats were moved to the Trash. With Save chats off, a conversation is kept only until you quit.",
                comment: "What's new 0.3.0: page text about one conversation per Elf; the button under it opens Settings › Privacy and permissions, where Save chats is."
            ),
            actions: [.openSettings(.privacy)]
        ),

        WhatsNewPage(
            id: "0.3.0.background-tasks",
            symbolName: "square.stack.3d.up",
            title: String(localized: "Background tasks you can follow", comment: "What's new 0.3.0: page title."),
            body: String(
                localized: "Elfs hand longer work to a background task while you keep talking. Each task has a live page with its plan and findings. Tell it more while it works, or continue it when it's done.",
                comment: "What's new 0.3.0: page text about background tasks."
            ),
            actions: [
                // Not localized: the background-work matcher reads English.
                .tryInChat(exampleWords: "Research three quiet hotels near the river in Porto and compare their prices."),
            ]
        ),
        WhatsNewPage(
            id: "0.3.0.your-mac-data",
            symbolName: "calendar",
            title: String(localized: "Your files, calendar and messages", comment: "What's new 0.3.0: page title."),
            body: String(
                localized: "Attach files to a message. With your say-so, Elfs read your calendar, reminders, contacts and messages. Your Mac's data is off until you switch it on in Settings › Tools and capabilities.",
                comment: "What's new 0.3.0: page text about files and the Mac's data."
            ),
            actions: [.openSettings(.tools)]
        ),
        WhatsNewPage(
            id: "0.3.0.connectors",
            symbolName: "point.3.connected.trianglepath.dotted",
            title: String(localized: "Connectors", comment: "What's new 0.3.0: page title."),
            body: String(
                localized: "Connect MCP servers by address or as a command on your Mac. You see their tools before you add one, and every call asks you first until you always allow it.",
                comment: "What's new 0.3.0: page text about connectors (MCP servers)."
            ),
            actions: [.openSettings(.tools)]
        ),
        WhatsNewPage(
            id: "0.3.0.approval-card",
            symbolName: "checkmark.shield",
            title: String(localized: "One card for every change", comment: "What's new 0.3.0: page title."),
            body: String(
                localized: "A calendar change, a connector call, a command or a risky screen step shows on a card first, exactly as it will happen. Background tasks wait for your answer. Choose how far Elfs may act in each app in Settings › Privacy and permissions.",
                comment: "What's new 0.3.0: page text about the approval card and acting in apps."
            ),
            actions: [.openSettings(.privacy)]
        ),
        WhatsNewPage(
            id: "0.3.0.browser-steps",
            symbolName: "globe",
            title: String(localized: "Your browser, step by step", comment: "What's new 0.3.0: page title."),
            body: String(
                localized: "The screen agent now works through web pages in Chrome and other Chromium browsers with elfhub's extension. Passwords, codes and card numbers stay your turn. Reload the extension so its new version takes effect.",
                comment: "What's new 0.3.0: page text about browser steps; the extension list with Reload shows under it."
            ),
            actions: [.setup(.reloadBrowserExtension)]
        ),
        WhatsNewPage(
            id: "0.3.0.cards-and-marks",
            symbolName: "checklist",
            title: String(localized: "Cards and drawn explanations", comment: "What's new 0.3.0: page title."),
            body: String(
                localized: "Replies show plans, checklists, tables and charts as cards. Marks an Elf draws on your screen now stay until the page changes or you press Esc, and follow scrolling when elfhub has Accessibility.",
                comment: "What's new 0.3.0: page text about cards in replies and marks on screen."
            ),
            actions: [
                // Not localized: an example for the model, which reads any language.
                .tryInChat(exampleWords: "Make me a packing checklist for a weekend away, and a table comparing the train and the car."),
            ]
        ),
        WhatsNewPage(
            id: "0.3.0.everywhere",
            symbolName: "waveform",
            title: String(localized: "Hands-free, Shortcuts and Services", comment: "What's new 0.3.0: page title."),
            body: String(
                localized: "Switch on hands-free in the menu bar panel to talk without holding a key; it needs headphones. Ask an Elf from Shortcuts, or select text in any app and send it to elfhub from the Services menu.",
                comment: "What's new 0.3.0: page text about hands-free mode, Shortcuts and Services."
            ),
            actions: []
        ),
        WhatsNewPage(
            id: "0.3.0.app-language",
            symbolName: "character.bubble",
            title: String(localized: "elfhub in your language", comment: "What's new 0.3.0: page title."),
            body: String(
                localized: "elfhub now comes in Spanish and Hindi as well as English. Choose the language for elfhub alone. Words it listens for are still English.",
                comment: "What's new 0.3.0: page text about the app's languages; the language choice shows under it."
            ),
            actions: [.setup(.appLanguage)]
        ),
        WhatsNewPage(
            id: "0.3.0.tour",
            symbolName: "play.circle",
            title: String(localized: "Take the new tour", comment: "What's new 0.3.0: page title."),
            body: String(
                localized: "Short live demos: ask about your screen, approve one step, dictate, and hand off a background task. It uses your own model and a few tokens, and you can leave at any step.",
                comment: "What's new 0.3.0: page text about the tour."
            ),
            actions: [.startTour]
        ),
    ])
}
