//
//  ElfhubLinkRouter.swift
//  elfhub
//
//  `elfhub://` links. Any web page or app can open one, so a link only ever
//  shows a page: a chat, an Elf's page or a Settings page. It never sends a
//  message, runs a tool, changes a setting, makes or edits anything or starts
//  a task. The grammar is small and fixed:
//
//    elfhub://chat                    the chat, as it is
//    elfhub://chat/new                a new chat with the main Elf
//    elfhub://chat/<chat UUID>        that saved chat
//    elfhub://elf/<elf identifier>    that Elf's page
//    elfhub://settings                Settings › General
//    elfhub://settings/<page>         a Settings page, by its slug
//
//  The scheme and the names before the last part ignore case, and one
//  trailing slash is allowed. Anything else — a query, a fragment, a user,
//  a port, a percent escape, extra path parts, another scheme, an unknown
//  page or a link longer than 512 characters — only brings the main window
//  forward. Never an error dialog.
//

import Foundation

/// Where a link may lead. Every case carries only an identifier, never
/// text, so no link can carry a message or a value to set.
enum ElfhubLinkDestination: Equatable {
    /// The chat as it is (whichever main-Elf chat is open).
    case currentChat
    /// A new, empty chat with the main Elf. Nothing is saved until the user
    /// sends a message, as with the sidebar's New chat.
    case newChat
    case chat(conversationIdentifier: UUID)
    case elf(elfIdentifier: String)
    case settings(SettingsCategory)
}

/// What opening a link does in the main window: show something, nothing else.
enum ElfhubLinkOpening: Equatable {
    case bringMainWindowForward
    case showSection(MainAppSection)
    case startNewChat
    case openChat(conversationIdentifier: UUID)
}

enum ElfhubLinkRouter {
    static let urlScheme = "elfhub"
    /// Longer links are refused whole: no valid one comes close.
    static let maximumLinkLength = 512
    /// Elf identifiers are their folder names (`ElfNameRules.uniqueIdentifier`).
    static let maximumElfIdentifierLength = 128

    private static let chatPageName = "chat"
    private static let newChatPathPart = "new"
    private static let elfPageName = "elf"
    private static let settingsPageName = "settings"

    /// The Settings page's part of `elfhub://settings/<page>`. A switch, so
    /// a new Settings page can't be added without its slug.
    static func settingsPageSlug(for settingsCategory: SettingsCategory) -> String {
        switch settingsCategory {
        case .general: return "general"
        case .models: return "models"
        case .providersAndKeys: return "providers-and-keys"
        case .usageAndLimits: return "usage-and-limits"
        case .tools: return "tools-and-capabilities"
        case .kits: return "kits"
        case .controls: return "controls"
        case .privacy: return "privacy-and-permissions"
        }
    }

    /// The page a link names, or nil when it names none (the main window is
    /// then only brought forward).
    static func destination(for linkURL: URL) -> ElfhubLinkDestination? {
        let linkText = linkURL.absoluteString
        guard linkText.count <= maximumLinkLength,
              // Strict: nothing is decoded, so an escaped slash or dot can't
              // become a path part.
              !linkText.contains("%"),
              let linkComponents = URLComponents(string: linkText),
              linkComponents.scheme?.lowercased() == urlScheme,
              linkComponents.user == nil,
              linkComponents.password == nil,
              linkComponents.port == nil,
              // Even an empty "?" or "#" is refused: no parameter of any
              // kind is read from a link.
              linkComponents.query == nil,
              linkComponents.fragment == nil,
              let pageName = linkComponents.host?.lowercased(),
              let pathParts = pathParts(ofPath: linkComponents.path) else { return nil }

        switch (pageName, pathParts.count) {
        case (chatPageName, 0):
            return .currentChat
        case (chatPageName, 1):
            if pathParts[0].lowercased() == newChatPathPart { return .newChat }
            guard let conversationIdentifier = UUID(uuidString: pathParts[0]) else { return nil }
            return .chat(conversationIdentifier: conversationIdentifier)
        case (elfPageName, 1):
            guard isAcceptableElfIdentifier(pathParts[0]) else { return nil }
            return .elf(elfIdentifier: pathParts[0])
        case (settingsPageName, 0):
            return .settings(.general)
        case (settingsPageName, 1):
            let requestedSlug = pathParts[0].lowercased()
            guard let settingsCategory = SettingsCategory.allCases.first(where: { settingsPageSlug(for: $0) == requestedSlug }) else {
                return nil
            }
            return .settings(settingsCategory)
        default:
            return nil
        }
    }

    /// The link that names a page, so elfhub's own buttons (What's new's)
    /// open it through the same path as any link. Nil for an Elf identifier
    /// no link could carry.
    static func linkURL(for destination: ElfhubLinkDestination) -> URL? {
        let linkText: String
        switch destination {
        case .currentChat:
            linkText = "\(urlScheme)://\(chatPageName)"
        case .newChat:
            linkText = "\(urlScheme)://\(chatPageName)/\(newChatPathPart)"
        case .chat(let conversationIdentifier):
            linkText = "\(urlScheme)://\(chatPageName)/\(conversationIdentifier.uuidString)"
        case .elf(let elfIdentifier):
            guard isAcceptableElfIdentifier(elfIdentifier) else { return nil }
            linkText = "\(urlScheme)://\(elfPageName)/\(elfIdentifier)"
        case .settings(let settingsCategory):
            linkText = "\(urlScheme)://\(settingsPageName)/\(settingsPageSlug(for: settingsCategory))"
        }
        return URL(string: linkText)
    }

    /// "" or "/" → no parts; "/new" or "/new/" → ["new"]; an empty part
    /// ("//", "/new//") or a second part → nil.
    private static func pathParts(ofPath path: String) -> [String]? {
        guard !path.isEmpty, path != "/" else { return [] }
        guard path.hasPrefix("/") else { return nil }
        var pathWithoutLeadingSlash = String(path.dropFirst())
        if pathWithoutLeadingSlash.hasSuffix("/") {
            pathWithoutLeadingSlash.removeLast()
        }
        let pathParts = pathWithoutLeadingSlash.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard pathParts.count == 1, let onlyPathPart = pathParts.first, !onlyPathPart.isEmpty else { return nil }
        return pathParts
    }

    /// Letters, digits, "-", "_" and "." (not first), at most 128: what
    /// elfhub names Elf folders. The Elf must still exist to be shown.
    private static func isAcceptableElfIdentifier(_ elfIdentifier: String) -> Bool {
        guard !elfIdentifier.isEmpty,
              elfIdentifier.count <= maximumElfIdentifierLength,
              !elfIdentifier.hasPrefix(".") else { return false }
        return elfIdentifier.unicodeScalars.allSatisfy { unicodeScalar in
            unicodeScalar.isASCII
                && (CharacterSet.alphanumerics.contains(unicodeScalar) || unicodeScalar == "-" || unicodeScalar == "_" || unicodeScalar == ".")
        }
    }

    /// A saved chat a link names: gone, one of the main Elf's, or a side
    /// Elf's own chat (which lives on that Elf's page).
    enum LinkedChat: Equatable {
        case missing
        case mainElfChat
        case sideElfChat(elfIdentifier: String)
    }

    /// What the main window does for a link. Before setup is complete the
    /// window shows only onboarding, so every link just brings it forward;
    /// so does a chat or an Elf that no longer exists.
    static func opening(
        for destination: ElfhubLinkDestination?,
        hasCompletedOnboarding: Bool,
        linkedChat: (UUID) -> LinkedChat,
        elfExists: (String) -> Bool
    ) -> ElfhubLinkOpening {
        guard hasCompletedOnboarding, let destination else { return .bringMainWindowForward }
        switch destination {
        case .currentChat:
            return .showSection(.chat)
        case .newChat:
            return .startNewChat
        case .chat(let conversationIdentifier):
            switch linkedChat(conversationIdentifier) {
            case .missing: return .bringMainWindowForward
            case .mainElfChat: return .openChat(conversationIdentifier: conversationIdentifier)
            case .sideElfChat(let elfIdentifier): return .showSection(.elf(elfIdentifier))
            }
        case .elf(let elfIdentifier):
            return elfExists(elfIdentifier) ? .showSection(.elf(elfIdentifier)) : .bringMainWindowForward
        case .settings(let settingsCategory):
            return .showSection(.settings(settingsCategory))
        }
    }
}
