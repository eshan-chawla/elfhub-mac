//
//  ElfPage.swift
//  elfhub
//
//  Pages an Elf makes: an .html file it saved in its folder with its file
//  tools, opened inside elfhub (ElfPageSandboxView) with no network, no
//  stored data and no way back into the app, reading only its own folder.
//  This file holds the decisions, no UI and no WebKit: which page a reply
//  names (`ElfHome.elfPage(forPath:)` judges the disk), the content rules
//  that block every load but the page's own files, where a click or a
//  script may take the page, and the copy an earlier version reopens from.
//

import Foundation

// MARK: - A page and what it may read

/// A page that may open, as `ElfHome` found it (or a copy of an earlier
/// version of one). Every URL is the real path, links followed.
nonisolated struct ElfPageLocation: Equatable, Hashable, Sendable {
    /// The .html file that opens.
    let pageFileURL: URL
    /// Its path in the Elf's folder ("files/tools/timer.html"), as shown.
    let homeRelativePath: String
    /// What WebKit may read: the page's own folder (and what's inside it),
    /// or only the page itself when it sits at the top of the Elf's folder.
    let readAccessURL: URL

    /// False for a page at the top of the Elf's folder, which reads only itself.
    var readsWholeFolder: Bool { readAccessURL.standardizedFileURL.path != pageFileURL.standardizedFileURL.path }

    /// "timer.html"
    var pageFileName: String { pageFileURL.lastPathComponent }
}

// MARK: - A link in a reply

/// A link in an Elf's reply that names one of its pages by its path in the
/// Elf's folder (`[the timer](files/tools/timer.html)`). Only a bare path
/// counts: a link with a scheme or a host (file://, https://, //host) is
/// never a page, so a reply can't point the sandbox anywhere else.
nonisolated enum ElfPageLink {

    static func page(forLinkURL linkURL: URL, in elfHome: ElfHome) -> ElfPageLocation? {
        guard linkURL.scheme == nil, linkURL.host == nil else { return nil }
        let linkedPath = linkURL.relativePath
        guard !linkedPath.isEmpty,
              ElfHome.pageFileExtensions.contains(URL(fileURLWithPath: linkedPath).pathExtension.lowercased()) else { return nil }
        return elfHome.elfPage(forPath: linkedPath)
    }
}

// MARK: - Content rules

/// The WebKit content rule list a page opens under: the first rule blocks
/// every load (http, https, ws, wss, file and anything else), and the only
/// exceptions are the page's own folder (or the page alone) and images
/// written into the page itself (data: and blob:). So a page can't fetch,
/// open a socket, load a script, font or frame from anywhere, or read a
/// file beside its folder, whatever its script tries.
nonisolated enum ElfPageContentRules {

    static func ruleListJSON(for page: ElfPageLocation) -> String {
        var rules: [[String: Any]] = [
            ["trigger": ["url-filter": ".*"], "action": ["type": "block"]],
        ]
        for pageFilter in pageFileFilters(for: page) {
            rules.append(["trigger": ["url-filter": pageFilter], "action": ["type": "ignore-previous-rules"]])
        }
        for inlineScheme in ["data", "blob"] {
            rules.append([
                "trigger": ["url-filter": "^" + inlineScheme + ":", "resource-type": ["image"]],
                "action": ["type": "ignore-previous-rules"],
            ])
        }
        let ruleListData = (try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("[]".utf8)
        return String(decoding: ruleListData, as: UTF8.self)
    }

    /// The addresses the page may load from: everything under its folder,
    /// or, for a page at the top of the Elf's folder, the page itself (with
    /// a query or a fragment).
    private static func pageFileFilters(for page: ElfPageLocation) -> [String] {
        if page.readsWholeFolder {
            let folderAddress = URL(fileURLWithPath: page.readAccessURL.standardizedFileURL.path, isDirectory: true).absoluteString
            return ["^" + escapedForURLFilter(folderAddress)]
        }
        let pageAddress = URL(fileURLWithPath: page.pageFileURL.standardizedFileURL.path, isDirectory: false).absoluteString
        let escapedPageAddress = escapedForURLFilter(pageAddress)
        return ["^" + escapedPageAddress + "$", "^" + escapedPageAddress + "[?#]"]
    }

    /// WebKit's url-filter is a small regular expression language: every
    /// character it gives a meaning is escaped, so a folder named
    /// "a+b (copy)" matches only itself.
    static func escapedForURLFilter(_ literalText: String) -> String {
        let charactersWithMeaning: Set<Character> = ["\\", ".", "*", "+", "?", "^", "$", "[", "]", "(", ")", "{", "}", "|"]
        var escapedText = ""
        for character in literalText {
            if charactersWithMeaning.contains(character) { escapedText.append("\\") }
            escapedText.append(character)
        }
        return escapedText
    }
}

// MARK: - Where the page may go

nonisolated enum ElfPageNavigationDecision: Equatable, Sendable {
    case allow
    case refuse
    /// A web link the user clicked: nothing loads, the window shows the
    /// address and opens it in the user's browser only if they click again.
    case offerToOpenInBrowser(URL)
}

/// Where a page may go, frame by frame: to itself and to files in its own
/// folder (links followed, so a link leading out is refused), and an empty
/// frame inside it. A web address the user clicked is only offered to their
/// browser (http(s) only, by `ReplyCardSourceLink`'s rules); everything else
/// — another file, another scheme, a script sending the page somewhere — is
/// refused.
nonisolated enum ElfPageNavigationPolicy {

    static func decision(forNavigationTo destinationURL: URL, isMainFrame: Bool, isUserClick: Bool, page: ElfPageLocation) -> ElfPageNavigationDecision {
        switch destinationURL.scheme?.lowercased() {
        case "file":
            return isInsideThePagesReach(destinationURL, page: page) ? .allow : .refuse
        case "about":
            // An iframe with no address, or one written into the page
            // (srcdoc), stays inside the page; the page itself never
            // becomes an empty one.
            let emptyFrameAddresses = ["about:blank", "about:srcdoc"]
            return !isMainFrame && emptyFrameAddresses.contains(destinationURL.absoluteString.lowercased()) ? .allow : .refuse
        case "http", "https":
            guard isUserClick, isMainFrame,
                  let openableURL = ReplyCardSourceLink.openableURL(fromAddress: destinationURL.absoluteString) else { return .refuse }
            return .offerToOpenInBrowser(openableURL)
        default:
            return .refuse
        }
    }

    private static func isInsideThePagesReach(_ fileURL: URL, page: ElfPageLocation) -> Bool {
        let destinationPath = ElfHome.resolvedPath(of: URL(fileURLWithPath: fileURL.path))
        let pagePath = page.pageFileURL.standardizedFileURL.path
        guard page.readsWholeFolder else { return destinationPath == pagePath }
        let folderPath = page.readAccessURL.standardizedFileURL.path
        return destinationPath.hasPrefix(folderPath + "/")
    }
}

// MARK: - An earlier version's copy

/// An earlier version of a page reopens from a copy of its kept content,
/// alone in a new folder of its own in the temporary folder, opened with the
/// same sandbox and read access to that folder only. So it reads as it was
/// and nothing done to the copy reaches the Elf's folder. Images beside the
/// page aren't copied: an earlier version shows its own words and layout.
nonisolated enum ElfPageVersionCopy {

    static var defaultCopiesFolderURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("elfhub-page-versions", isDirectory: true)
    }

    static func makeCopy(ofContent versionContent: Data, pagePath: String, insideFolder copiesFolderURL: URL = defaultCopiesFolderURL) throws -> ElfPageLocation {
        let copyFolderURL = copiesFolderURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: copyFolderURL, withIntermediateDirectories: true)
        let pageFileName = URL(fileURLWithPath: pagePath).lastPathComponent
        let copiedPageURL = copyFolderURL.appendingPathComponent(pageFileName.isEmpty ? "page.html" : pageFileName)
        try versionContent.write(to: copiedPageURL, options: .atomic)
        let resolvedCopyFolderPath = ElfHome.resolvedPath(of: copyFolderURL)
        return ElfPageLocation(
            pageFileURL: URL(fileURLWithPath: ElfHome.resolvedPath(of: copiedPageURL)),
            homeRelativePath: pagePath,
            readAccessURL: URL(fileURLWithPath: resolvedCopyFolderPath, isDirectory: true)
        )
    }

    /// Removes a copy's folder when its window closes or another version opens.
    static func removeCopy(_ versionCopy: ElfPageLocation) {
        try? FileManager.default.removeItem(at: versionCopy.readAccessURL)
    }
}
