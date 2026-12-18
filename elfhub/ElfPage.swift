//
//  ElfPage.swift
//  elfhub
//
//  Pages an Elf makes: an .html file it saved in its folder with its file
//  tools, served by elfhub to its own window only (ElfPageSandboxView) with
//  no network, no stored data and no way back into the app, reading only
//  its own folder. This file holds the decisions, no UI and no WebKit:
//  which page a reply names (`ElfHome.elfPage(forPath:)` judges the disk),
//  the private scheme's addresses and which file each may read
//  (`ElfPageFileServer`, with the Content-Security-Policy every answer
//  carries), the content rules that block every load but that scheme, and
//  where a click or a script may take the page.
//

import Darwin
import Foundation
import UniformTypeIdentifiers

// MARK: - A page

/// A page that may open, as `ElfHome` found it. Every URL is the real path,
/// links followed.
nonisolated struct ElfPageLocation: Equatable, Hashable, Sendable {
    /// The .html file that opens.
    let pageFileURL: URL
    /// Its path in the Elf's folder ("files/tools/timer.html"), as shown.
    let homeRelativePath: String
    /// True when the page may load the other files in its own folder (and
    /// below it); false for a page at the top of the Elf's folder, which
    /// loads only itself (so it never reads soul.md or user.md).
    let servesWholeFolder: Bool

    /// The folder the page's addresses are read from.
    var pageFolderURL: URL { pageFileURL.deletingLastPathComponent() }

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

// MARK: - The private scheme a page is served on

/// A page never opens from a file URL (WebKit gets no read access to the
/// disk at all): it is served by elfhub on a scheme of its own,
/// `elfhub-page://<token>/<path in the page's folder>`, where the token is
/// random for each window (each web view), so one window's page can't name
/// another's files.
nonisolated enum ElfPageAddress {

    static let scheme = "elfhub-page"

    /// 32 lowercase hex characters (a host is lowercased by URL parsing).
    static func makeWindowToken() -> String {
        var randomBytes = [UInt8](repeating: 0, count: 16)
        for byteIndex in randomBytes.indices {
            randomBytes[byteIndex] = UInt8.random(in: UInt8.min...UInt8.max)
        }
        return randomBytes.map { String(format: "%02x", $0) }.joined()
    }

    static func address(ofFileNamed fileName: String, windowToken: String) -> URL {
        var addressComponents = URLComponents()
        addressComponents.scheme = scheme
        addressComponents.host = windowToken
        addressComponents.path = "/" + fileName
        return addressComponents.url ?? URL(string: scheme + "://" + windowToken + "/")!
    }
}

/// One file the scheme handler answers with: its bytes, its kind and the
/// headers every answer carries (the Content-Security-Policy above all).
nonisolated struct ElfPageServedFile: Equatable, Sendable {
    let content: Data
    let mimeType: String
    let headerFields: [String: String]
}

/// What a page may read, request by request: only regular files inside its
/// own folder (only itself for a page at the top of the Elf's folder), each
/// opened without following a link anywhere in its path (`O_NOFOLLOW_ANY`),
/// never one with a second hard link (it could be a file outside), never a
/// hidden name (so never `.elfhub/`), never anything a path climbs out to.
/// No WebKit here: `ElfPageSchemeHandler` hands each request to this.
nonisolated struct ElfPageFileServer: Sendable {

    /// Sent with every file. The page's own script and styles may run
    /// inline (that is how an Elf writes a page: one file), files from its
    /// own folder load, images, fonts and media may also be written into
    /// the page (data:, blob:), and nothing else: no fetch or socket, no
    /// frame, no worker, no form sent anywhere, no plugin, no <base>.
    /// No 'unsafe-eval': a page doesn't need to build code from text.
    static let contentSecurityPolicy = "default-src 'none'; script-src 'self' 'unsafe-inline'; "
        + "style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data:; media-src 'self' data: blob:; "
        + "connect-src 'none'; frame-src 'none'; child-src 'none'; worker-src 'none'; form-action 'none'; base-uri 'none'; "
        + "object-src 'none'"

    let page: ElfPageLocation
    let windowToken: String
    /// An earlier version's HTML, kept in memory and served in place of the
    /// page's file; the files beside it are still read from the folder.
    let earlierVersionContent: Data?

    /// The page's folder by its real path, taken once, as `ElfHome` has
    /// just judged it (realpath(3): "/private/var/…", where Foundation's
    /// resolving would say "/var/…", itself a link). Every read below is
    /// opened from it refusing any link, so a folder swapped for a link
    /// afterwards is never followed.
    private let servedFolderRealPath: String?

    init(page: ElfPageLocation, windowToken: String, earlierVersionContent: Data? = nil) {
        self.page = page
        self.windowToken = windowToken
        self.earlierVersionContent = earlierVersionContent
        self.servedFolderRealPath = Self.realPath(of: page.pageFolderURL.standardizedFileURL.path)
    }

    /// Where the page opens.
    var pageAddress: URL {
        ElfPageAddress.address(ofFileNamed: page.pageFileName, windowToken: windowToken)
    }

    /// The file a request names, or nil when the page may not read it.
    func servedFile(forRequestURL requestURL: URL) -> ElfPageServedFile? {
        guard requestURL.scheme?.lowercased() == ElfPageAddress.scheme,
              requestURL.host?.lowercased() == windowToken,
              requestURL.port == nil, requestURL.user == nil, requestURL.password == nil,
              let pathComponents = Self.checkedPathComponents(ofRequestURL: requestURL) else { return nil }
        let namesThePage = pathComponents == [page.pageFileName]
        guard namesThePage || page.servesWholeFolder else { return nil }

        let servedContent: Data
        if namesThePage, let earlierVersionContent {
            servedContent = earlierVersionContent
        } else {
            guard let servedFolderRealPath,
                  let fileContent = Self.readRegularFileWithoutFollowingLinks(
                      atPath: servedFolderRealPath + "/" + pathComponents.joined(separator: "/")
                  ) else { return nil }
            servedContent = fileContent
        }
        let mimeType = Self.mimeType(forFileName: pathComponents.last ?? "")
        let contentType = mimeType.hasPrefix("text/") ? mimeType + "; charset=utf-8" : mimeType
        return ElfPageServedFile(
            content: servedContent,
            mimeType: mimeType,
            headerFields: [
                "Content-Type": contentType,
                "Content-Length": String(servedContent.count),
                "Content-Security-Policy": Self.contentSecurityPolicy,
                "Cache-Control": "no-store",
                "X-Content-Type-Options": "nosniff",
            ]
        )
    }

    /// The request's path, part by part, percent-decoded one part at a time
    /// (so an encoded slash can't join two parts); nil when any part is
    /// empty, "." or "..", hidden (starts with "."), or holds a slash or NUL.
    static func checkedPathComponents(ofRequestURL requestURL: URL) -> [String]? {
        guard let percentEncodedPath = URLComponents(url: requestURL, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              percentEncodedPath.hasPrefix("/") else { return nil }
        let encodedComponents = percentEncodedPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard !encodedComponents.isEmpty else { return nil }
        var decodedComponents: [String] = []
        for encodedComponent in encodedComponents {
            guard let decodedComponent = String(encodedComponent).removingPercentEncoding,
                  !decodedComponent.isEmpty,
                  !decodedComponent.hasPrefix("."),
                  !decodedComponent.contains("/"),
                  !decodedComponent.contains("\0") else { return nil }
            decodedComponents.append(decodedComponent)
        }
        return decodedComponents
    }

    /// Opens the file refusing a symbolic link in any part of its path
    /// (`O_NOFOLLOW_ANY`, which covers the last part too and which the
    /// system refuses alongside O_NOFOLLOW), and reads it only when it is a
    /// regular file with one link. O_NONBLOCK so a named pipe can't hold the open; it is
    /// refused as not a regular file.
    static func readRegularFileWithoutFollowingLinks(atPath filePath: String) -> Data? {
        let fileDescriptor = open(filePath, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fileDescriptor >= 0 else { return nil }
        let fileHandle = FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: true)
        var fileStatus = stat()
        guard fstat(fileDescriptor, &fileStatus) == 0,
              (fileStatus.st_mode & S_IFMT) == S_IFREG,
              fileStatus.st_nlink == 1 else { return nil }
        return try? fileHandle.readToEnd() ?? Data()
    }

    private static func realPath(of path: String) -> String? {
        guard let resolvedCString = realpath(path, nil) else { return nil }
        defer { free(resolvedCString) }
        return String(cString: resolvedCString)
    }

    /// The kind WebKit is told, from the file's extension.
    static func mimeType(forFileName fileName: String) -> String {
        let fileExtension = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        if ElfHome.pageFileExtensions.contains(fileExtension) { return "text/html" }
        return UTType(filenameExtension: fileExtension)?.preferredMIMEType ?? "application/octet-stream"
    }
}

// MARK: - Content rules

/// The WebKit content rule list every page opens under, a second layer
/// behind the Content-Security-Policy: the first rule blocks every load
/// (http, https, ws, wss, file and anything else), and the only exceptions
/// are the private scheme (whose handler serves only the page's folder) and
/// images, fonts and media written into the page itself (data:, blob:).
nonisolated enum ElfPageContentRules {

    static func ruleListJSON() -> String {
        let rules: [[String: Any]] = [
            ["trigger": ["url-filter": ".*"], "action": ["type": "block"]],
            ["trigger": ["url-filter": "^" + ElfPageAddress.scheme + "://"], "action": ["type": "ignore-previous-rules"]],
            [
                "trigger": ["url-filter": "^data:", "resource-type": ["image", "font", "media"]],
                "action": ["type": "ignore-previous-rules"],
            ],
            [
                "trigger": ["url-filter": "^blob:", "resource-type": ["image", "media"]],
                "action": ["type": "ignore-previous-rules"],
            ],
        ]
        let ruleListData = (try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("[]".utf8)
        return String(decoding: ruleListData, as: UTF8.self)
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

/// Where a page may go, frame by frame: to its own window's addresses on
/// the private scheme (whose handler serves only the page's folder), and an
/// empty frame inside it. A web address the user clicked is only offered to
/// their browser (http(s) only, by `ReplyCardSourceLink`'s rules);
/// everything else — a file, another scheme, another window's token, a
/// script sending the page somewhere — is refused.
nonisolated enum ElfPageNavigationPolicy {

    static func decision(forNavigationTo destinationURL: URL, isMainFrame: Bool, isUserClick: Bool, windowToken: String) -> ElfPageNavigationDecision {
        switch destinationURL.scheme?.lowercased() {
        case ElfPageAddress.scheme:
            return destinationURL.host?.lowercased() == windowToken ? .allow : .refuse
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
}

// MARK: - The user's own click

/// WebKit calls a link a page's script "clicks" (`a.click()`) a link
/// activation, just like the user's. So a web link is offered to the
/// browser only when the page view saw a real mouse-down (`ElfPageWebView`)
/// within the last second.
nonisolated enum ElfPageUserClickCheck {

    static let secondsAfterMouseDown: TimeInterval = 1

    /// Times are seconds of system uptime, as `NSEvent.timestamp` gives them.
    static func isUserClick(isLinkActivation: Bool, lastMouseDownUptime: TimeInterval?, nowUptime: TimeInterval) -> Bool {
        guard isLinkActivation, let lastMouseDownUptime else { return false }
        let secondsSinceMouseDown = nowUptime - lastMouseDownUptime
        return secondsSinceMouseDown >= 0 && secondsSinceMouseDown <= secondsAfterMouseDown
    }
}
