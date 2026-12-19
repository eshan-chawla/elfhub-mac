//
//  ElfPageSandboxTests.swift
//  elfhubTests
//
//  A page an Elf makes (an .html file in its folder) opens inside elfhub
//  with no network, no stored data and no way back into the app, reading
//  only its own folder: which pages may open, the private scheme that
//  serves them file by file (never a link, a hard link, the app's own data
//  or anything outside the folder, always with its Content-Security-Policy),
//  the content rules that block every load but that scheme, where a click
//  may go, the web view's settings, and the page's earlier versions from the
//  Elf's change log. Nothing here reaches the network or opens a socket: the
//  load tests count requests to a made-up scheme the test itself answers.
//

import AppKit
import CryptoKit
import Foundation
import Testing
import WebKit
@testable import elfhub

// MARK: - Which pages open

struct ElfPageLocationTests {

    private func makeHomeWithPages() throws -> (home: ElfHome, homeFolderURL: URL, outsideFolderURL: URL, cleanUp: () -> Void) {
        let testFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-page-location-tests-\(UUID().uuidString)", isDirectory: true)
        let homeFolderURL = testFolderURL.appendingPathComponent("elf", isDirectory: true)
        let outsideFolderURL = testFolderURL.appendingPathComponent("outside", isDirectory: true)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: homeFolderURL.appendingPathComponent("files/tools"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: homeFolderURL.appendingPathComponent(".elfhub"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: outsideFolderURL, withIntermediateDirectories: true)
        try Data("<p>timer</p>".utf8).write(to: homeFolderURL.appendingPathComponent("files/tools/timer.html"))
        try Data("<p>root</p>".utf8).write(to: homeFolderURL.appendingPathComponent("page.htm"))
        try Data("notes".utf8).write(to: homeFolderURL.appendingPathComponent("files/notes.md"))
        try Data("<p>app</p>".utf8).write(to: homeFolderURL.appendingPathComponent(".elfhub/inside.html"))
        try Data("<p>outside</p>".utf8).write(to: outsideFolderURL.appendingPathComponent("outside.html"))
        try fileManager.createDirectory(at: homeFolderURL.appendingPathComponent("files/folder.html"), withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(
            at: homeFolderURL.appendingPathComponent("files/escape"),
            withDestinationURL: outsideFolderURL
        )
        try fileManager.createSymbolicLink(
            at: homeFolderURL.appendingPathComponent("files/app-data.html"),
            withDestinationURL: homeFolderURL.appendingPathComponent(".elfhub/inside.html")
        )
        return (ElfHome(directory: homeFolderURL), homeFolderURL, outsideFolderURL, { try? fileManager.removeItem(at: testFolderURL) })
    }

    @Test func aPageInASubfolderServesThatFolder() throws {
        let (home, homeFolderURL, _, cleanUp) = try makeHomeWithPages()
        defer { cleanUp() }
        let page = try #require(home.elfPage(forPath: "files/tools/timer.html"))
        let resolvedHomePath = ElfHome.resolvedPath(of: homeFolderURL)
        #expect(page.pageFileURL.path == resolvedHomePath + "/files/tools/timer.html")
        #expect(page.pageFolderURL.path == resolvedHomePath + "/files/tools")
        #expect(page.servesWholeFolder)
        #expect(page.homeRelativePath == "files/tools/timer.html")
    }

    @Test func aPageAtTheTopOfTheElfsFolderServesOnlyItself() throws {
        let (home, _, _, cleanUp) = try makeHomeWithPages()
        defer { cleanUp() }
        let page = try #require(home.elfPage(forPath: "./page.htm"))
        #expect(!page.servesWholeFolder)
        #expect(page.homeRelativePath == "page.htm")
    }

    /// The folder isn't looked through for links any more: the scheme
    /// handler refuses a link (and a hard link) file by file.
    @Test func aPageWhoseFolderHoldsALinkStillServesItsFolder() throws {
        let (home, homeFolderURL, outsideFolderURL, cleanUp) = try makeHomeWithPages()
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: homeFolderURL.appendingPathComponent("files/tools/deeper"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: homeFolderURL.appendingPathComponent("files/tools/deeper/out"),
            withDestinationURL: outsideFolderURL
        )
        let page = try #require(home.elfPage(forPath: "files/tools/timer.html"))
        #expect(page.servesWholeFolder)
    }

    @Test(arguments: [
        "files/notes.md",               // not a page
        ".elfhub/inside.html",          // the app's own data
        "files/app-data.html",          // a link into the app's own data
        "files/escape/outside.html",    // a link that leads out
        "../outside/outside.html",      // climbing out
        "/etc/hosts.html",              // an absolute path
        "~/page.html",
        "files/folder.html",            // a folder named like a page
        "files/missing.html",           // nothing there
        "",
    ])
    func anythingElseIsNoPage(path: String) throws {
        let (home, _, _, cleanUp) = try makeHomeWithPages()
        defer { cleanUp() }
        #expect(home.elfPage(forPath: path) == nil)
    }

    @Test func aFilesCardOffersAPageOnlyFromTheElfsFolder() throws {
        let (home, homeFolderURL, _, cleanUp) = try makeHomeWithPages()
        defer { cleanUp() }
        #expect(ReplyCardFileLocator(elfHome: home).elfPage(forCardPath: "files/tools/timer.html") != nil)
        #expect(ReplyCardFileLocator(elfHome: home).elfPage(forCardPath: "files/notes.md") == nil)
        // A chat's attachments are someone else's pages: never opened here.
        let attachmentsOnlyLocator = ReplyCardFileLocator(
            elfHome: nil,
            chatAttachments: [ReplyCardChatAttachment(
                identifier: UUID(), modelFacingName: "timer.html", location: .savedFile(homeFolderURL.appendingPathComponent("files/tools/timer.html"))
            )]
        )
        #expect(attachmentsOnlyLocator.elfPage(forCardPath: "attachment:timer.html") == nil)
        #expect(attachmentsOnlyLocator.elfPage(forCardPath: "timer.html") == nil)
    }

    @Test func aReplysLinkOpensOnlyAPageByItsPathInTheElfsFolder() throws {
        let (home, _, _, cleanUp) = try makeHomeWithPages()
        defer { cleanUp() }
        #expect(ElfPageLink.page(forLinkURL: try #require(URL(string: "files/tools/timer.html")), in: home) != nil)
        #expect(ElfPageLink.page(forLinkURL: try #require(URL(string: "files/tools/timer.html#top")), in: home) != nil)
        #expect(ElfPageLink.page(forLinkURL: try #require(URL(string: "files/tools/timer%20x.html")), in: home) == nil)
        // A link with a scheme is never a page, even one that names the file.
        let fileSchemeURL = home.directory.appendingPathComponent("files/tools/timer.html")
        #expect(ElfPageLink.page(forLinkURL: fileSchemeURL, in: home) == nil)
        #expect(ElfPageLink.page(forLinkURL: try #require(URL(string: "https://example.com/files/tools/timer.html")), in: home) == nil)
        #expect(ElfPageLink.page(forLinkURL: try #require(URL(string: "//example.com/files/tools/timer.html")), in: home) == nil)
    }
}

// MARK: - The private scheme: what a page may read

struct ElfPageFileServerTests {

    private static let windowToken = "0123456789abcdef0123456789abcdef"

    private struct ServedFolder {
        let home: ElfHome
        let page: ElfPageLocation
        let rootPage: ElfPageLocation
        let cleanUp: () -> Void
    }

    private func makeServedFolder() throws -> ServedFolder {
        let testFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-page-server-tests-\(UUID().uuidString)", isDirectory: true)
        let homeFolderURL = testFolderURL.appendingPathComponent("elf", isDirectory: true)
        let toolsFolderURL = homeFolderURL.appendingPathComponent("files/tools", isDirectory: true)
        let outsideFolderURL = testFolderURL.appendingPathComponent("outside", isDirectory: true)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: toolsFolderURL.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: toolsFolderURL.appendingPathComponent(".elfhub"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: homeFolderURL.appendingPathComponent(".elfhub"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: outsideFolderURL, withIntermediateDirectories: true)
        try Data("<p>timer</p>".utf8).write(to: toolsFolderURL.appendingPathComponent("timer.html"))
        try Data("<p>space</p>".utf8).write(to: toolsFolderURL.appendingPathComponent("my page.html"))
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: toolsFolderURL.appendingPathComponent("beside.png"))
        try Data("p{}".utf8).write(to: toolsFolderURL.appendingPathComponent("style.css"))
        try Data("var x;".utf8).write(to: toolsFolderURL.appendingPathComponent("sub/deep.js"))
        try Data("hidden".utf8).write(to: toolsFolderURL.appendingPathComponent(".hidden.txt"))
        try Data("app".utf8).write(to: toolsFolderURL.appendingPathComponent(".elfhub/data.json"))
        try Data("secret".utf8).write(to: outsideFolderURL.appendingPathComponent("secret.txt"))
        try Data("<p>root</p>".utf8).write(to: homeFolderURL.appendingPathComponent("root.html"))
        try Data("soul".utf8).write(to: homeFolderURL.appendingPathComponent("soul.md"))
        try Data("app".utf8).write(to: homeFolderURL.appendingPathComponent(".elfhub/data.json"))
        try fileManager.createSymbolicLink(
            at: toolsFolderURL.appendingPathComponent("out-link.txt"),
            withDestinationURL: outsideFolderURL.appendingPathComponent("secret.txt")
        )
        try fileManager.createSymbolicLink(at: toolsFolderURL.appendingPathComponent("out-dir"), withDestinationURL: outsideFolderURL)
        try fileManager.linkItem(
            at: outsideFolderURL.appendingPathComponent("secret.txt"),
            to: toolsFolderURL.appendingPathComponent("hard.txt")
        )
        #expect(mkfifo(toolsFolderURL.appendingPathComponent("pipe").path, 0o600) == 0)
        let home = ElfHome(directory: homeFolderURL)
        return ServedFolder(
            home: home,
            page: try #require(home.elfPage(forPath: "files/tools/timer.html")),
            rootPage: try #require(home.elfPage(forPath: "root.html")),
            cleanUp: { try? fileManager.removeItem(at: testFolderURL) }
        )
    }

    private func address(_ percentEncodedPath: String, host: String = windowToken) throws -> URL {
        try #require(URL(string: "elfhub-page://\(host)/\(percentEncodedPath)"))
    }

    @Test func aWindowTokenIsLongRandomAndLowercase() {
        let firstToken = ElfPageAddress.makeWindowToken()
        let secondToken = ElfPageAddress.makeWindowToken()
        #expect(firstToken.count == 32)
        #expect(firstToken.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(firstToken != secondToken)
    }

    @Test func thePageOpensAtItsOwnAddress() throws {
        let servedFolder = try makeServedFolder()
        defer { servedFolder.cleanUp() }
        let fileServer = ElfPageFileServer(page: servedFolder.page, windowToken: Self.windowToken)
        #expect(fileServer.pageAddress.absoluteString == "elfhub-page://\(Self.windowToken)/timer.html")
        let servedPage = try #require(fileServer.servedFile(forRequestURL: fileServer.pageAddress))
        #expect(servedPage.content == Data("<p>timer</p>".utf8))
        #expect(servedPage.mimeType == "text/html")

        let spacedPage = try #require(servedFolder.home.elfPage(forPath: "files/tools/my page.html"))
        let spacedServer = ElfPageFileServer(page: spacedPage, windowToken: Self.windowToken)
        #expect(spacedServer.pageAddress.absoluteString == "elfhub-page://\(Self.windowToken)/my%20page.html")
        #expect(spacedServer.servedFile(forRequestURL: spacedServer.pageAddress)?.content == Data("<p>space</p>".utf8))
    }

    @Test func filesInThePagesFolderAreServedWithTheirKind() throws {
        let servedFolder = try makeServedFolder()
        defer { servedFolder.cleanUp() }
        let fileServer = ElfPageFileServer(page: servedFolder.page, windowToken: Self.windowToken)
        #expect(fileServer.servedFile(forRequestURL: try address("beside.png"))?.mimeType == "image/png")
        #expect(fileServer.servedFile(forRequestURL: try address("style.css"))?.mimeType == "text/css")
        let deepScript = try #require(fileServer.servedFile(forRequestURL: try address("sub/deep.js?v=2#x")))
        #expect(deepScript.mimeType.contains("javascript"))
        #expect(deepScript.content == Data("var x;".utf8))
    }

    @Test func everyResponseCarriesTheContentSecurityPolicy() throws {
        let servedFolder = try makeServedFolder()
        defer { servedFolder.cleanUp() }
        #expect(ElfPageFileServer.contentSecurityPolicy == "default-src 'none'; script-src 'self' 'unsafe-inline'; "
            + "style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data:; media-src 'self' data: blob:; "
            + "connect-src 'none'; frame-src 'none'; child-src 'none'; worker-src 'none'; form-action 'none'; base-uri 'none'; "
            + "object-src 'none'")
        let fileServer = ElfPageFileServer(page: servedFolder.page, windowToken: Self.windowToken)
        for servedAddress in [fileServer.pageAddress, try address("beside.png"), try address("sub/deep.js")] {
            let servedFile = try #require(fileServer.servedFile(forRequestURL: servedAddress))
            #expect(servedFile.headerFields["Content-Security-Policy"] == ElfPageFileServer.contentSecurityPolicy)
            #expect(servedFile.headerFields["Content-Type"]?.hasPrefix(servedFile.mimeType) == true)
            #expect(servedFile.headerFields["Content-Length"] == String(servedFile.content.count))
        }
    }

    @Test(arguments: [
        "out-link.txt",                     // a link to a file outside
        "out-dir/secret.txt",               // through a link to a folder outside
        "hard.txt",                         // a hard link to a file outside
        ".hidden.txt",                      // hidden files
        ".elfhub/data.json",                // the app's own data
        "sub",                              // a folder
        "pipe",                             // not a regular file
        "missing.png",
        "%2E%2E/%2E%2E/soul.md",            // climbing out, encoded
        "sub%2F..%2F..%2F..%2Fsoul.md",     // a slash hidden in one part
        "x%00.png",
        "sub//deep.js",
        "",
    ])
    func anythingElseIsRefused(percentEncodedPath: String) throws {
        let servedFolder = try makeServedFolder()
        defer { servedFolder.cleanUp() }
        let fileServer = ElfPageFileServer(page: servedFolder.page, windowToken: Self.windowToken)
        #expect(fileServer.servedFile(forRequestURL: try address(percentEncodedPath)) == nil)
    }

    @Test func anotherWindowsTokenOrSchemeIsRefused() throws {
        let servedFolder = try makeServedFolder()
        defer { servedFolder.cleanUp() }
        let fileServer = ElfPageFileServer(page: servedFolder.page, windowToken: Self.windowToken)
        #expect(fileServer.servedFile(forRequestURL: try address("timer.html", host: "ffffffffffffffffffffffffffffffff")) == nil)
        #expect(fileServer.servedFile(forRequestURL: servedFolder.page.pageFileURL) == nil)
        #expect(fileServer.servedFile(forRequestURL: try #require(URL(string: "https://\(Self.windowToken)/timer.html"))) == nil)
    }

    @Test func aPageAtTheTopOfTheElfsFolderServesOnlyItself() throws {
        let servedFolder = try makeServedFolder()
        defer { servedFolder.cleanUp() }
        let fileServer = ElfPageFileServer(page: servedFolder.rootPage, windowToken: Self.windowToken)
        #expect(fileServer.servedFile(forRequestURL: fileServer.pageAddress)?.content == Data("<p>root</p>".utf8))
        #expect(fileServer.servedFile(forRequestURL: try address("soul.md")) == nil)
        #expect(fileServer.servedFile(forRequestURL: try address(".elfhub/data.json")) == nil)
        #expect(fileServer.servedFile(forRequestURL: try address("files/tools/timer.html")) == nil)
    }

    /// An earlier version's HTML comes from memory, in place of the page's
    /// file; the files beside it are still the folder's, read only.
    @Test func anEarlierVersionIsServedFromMemoryInPlaceOfThePage() throws {
        let servedFolder = try makeServedFolder()
        defer { servedFolder.cleanUp() }
        let fileServer = ElfPageFileServer(
            page: servedFolder.page,
            windowToken: Self.windowToken,
            earlierVersionContent: Data("<p>one</p>".utf8)
        )
        #expect(fileServer.servedFile(forRequestURL: fileServer.pageAddress)?.content == Data("<p>one</p>".utf8))
        #expect(fileServer.servedFile(forRequestURL: try address("beside.png"))?.content == Data([0x89, 0x50, 0x4E, 0x47]))
        #expect(fileServer.servedFile(forRequestURL: try address("hard.txt")) == nil)
    }
}

// MARK: - Content rules: no load but the private scheme

struct ElfPageContentRulesTests {

    private func rules() throws -> [[String: Any]] {
        try #require(try JSONSerialization.jsonObject(with: Data(ElfPageContentRules.ruleListJSON().utf8)) as? [[String: Any]])
    }

    @Test func theFirstRuleBlocksEveryAddress() throws {
        let firstRule = try #require(try rules().first)
        #expect((firstRule["trigger"] as? [String: Any])?["url-filter"] as? String == ".*")
        #expect((firstRule["action"] as? [String: Any])?["type"] as? String == "block")
        #expect((firstRule["trigger"] as? [String: Any])?.count == 1, "the block covers every kind of load")
    }

    @Test func onlyThePrivateSchemeAndContentWrittenIntoThePageAreLetThrough() throws {
        let exceptions = try rules().dropFirst()
        for exception in exceptions {
            #expect((exception["action"] as? [String: Any])?["type"] as? String == "ignore-previous-rules")
        }
        let exceptionTriggers = exceptions.compactMap { $0["trigger"] as? [String: Any] }
        #expect(exceptionTriggers.compactMap { $0["url-filter"] as? String } == ["^elfhub-page://", "^data:", "^blob:"])
        #expect(exceptionTriggers[0]["resource-type"] == nil)
        #expect(exceptionTriggers[1]["resource-type"] as? [String] == ["image", "font", "media"])
        #expect(exceptionTriggers[2]["resource-type"] as? [String] == ["image", "media"])
    }

    @Test(arguments: [
        "http://example.com/x.js", "https://example.com/", "ws://example.com/socket", "wss://example.com/socket",
        "http://127.0.0.1:9/", "file:///private/var/elf/files/tools/x.png", "file:///etc/hosts", "ftp://example.com/",
        "elfhub://open", "elfhubprobe://image/x.png", "xelfhub-page://token/x",
    ])
    func noOtherAddressMatchesAnException(address: String) throws {
        let exceptionFilters = try rules().dropFirst().compactMap { ($0["trigger"] as? [String: Any])?["url-filter"] as? String }
        for exceptionFilter in exceptionFilters {
            let filterExpression = try NSRegularExpression(pattern: exceptionFilter, options: [.caseInsensitive])
            let addressRange = NSRange(address.startIndex..., in: address)
            #expect(filterExpression.firstMatch(in: address, range: addressRange) == nil, "\(address) slips past \(exceptionFilter)")
        }
    }

    @MainActor
    @Test func theRuleListCompilesInWebKit() async throws {
        let ruleStoreFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-page-rule-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: ruleStoreFolderURL) }
        let ruleStore = try #require(ElfPageSandbox.makeRuleListStore(inFolder: ruleStoreFolderURL))
        let compiledRuleList = try await ElfPageSandbox.compileContentRuleList(ruleStore: ruleStore)
        #expect(compiledRuleList.identifier.hasPrefix("elfhub-page-"))
    }
}

// MARK: - Where a click or a script may take the page

struct ElfPageNavigationPolicyTests {

    private static let windowToken = "0123456789abcdef0123456789abcdef"

    private func decision(_ address: String, isMainFrame: Bool = true, isUserClick: Bool = true) throws -> ElfPageNavigationDecision {
        ElfPageNavigationPolicy.decision(
            forNavigationTo: try #require(URL(string: address)),
            isMainFrame: isMainFrame,
            isUserClick: isUserClick,
            windowToken: Self.windowToken
        )
    }

    @Test func thePagesOwnAddressesOpen() throws {
        for allowedAddress in [
            "elfhub-page://\(Self.windowToken)/tool.html",
            "elfhub-page://\(Self.windowToken)/tool.html#settings",
            "elfhub-page://\(Self.windowToken)/more/deeper.html",
        ] {
            #expect(try decision(allowedAddress) == .allow)
            #expect(try decision(allowedAddress, isMainFrame: false, isUserClick: false) == .allow)
        }
    }

    @Test func anotherWindowsAddressOrAFileIsRefused() throws {
        #expect(try decision("elfhub-page://ffffffffffffffffffffffffffffffff/tool.html") == .refuse)
        #expect(try decision("elfhub-page:///tool.html") == .refuse)
        #expect(try decision("file:///etc/hosts") == .refuse)
        #expect(try decision("file:///private/var/elf/files/tool.html") == .refuse)
    }

    @Test func aWebLinkIsOnlyOfferedToTheBrowserWhenTheUserClicksIt() throws {
        #expect(try decision("https://Example.com/docs?x=1")
            == .offerToOpenInBrowser(try #require(URL(string: "https://example.com/docs?x=1"))))
        #expect(try decision("https://example.com/docs", isUserClick: false) == .refuse)
        #expect(try decision("https://example.com/docs", isMainFrame: false, isUserClick: false) == .refuse)
        #expect(try decision("https://user:pass@example.com/") == .refuse)
    }

    @Test(arguments: [
        "mailto:someone@example.com", "javascript:alert(1)", "data:text/html,<p>x</p>", "blob:file:///abc",
        "ws://example.com/", "elfhub://open", "x-apple.systempreferences:com.apple.preference", "ftp://example.com/",
        "elfhubprobe://nav/x",
    ])
    func everyOtherSchemeIsRefused(address: String) throws {
        let otherURL = try #require(URL(string: address))
        #expect(ElfPageNavigationPolicy.decision(forNavigationTo: otherURL, isMainFrame: true, isUserClick: true, windowToken: Self.windowToken) == .refuse)
    }

    @Test func anEmptyFrameOpensOnlyInsideThePage() throws {
        #expect(try decision("about:blank", isMainFrame: false, isUserClick: false) == .allow)
        #expect(try decision("about:srcdoc", isMainFrame: false, isUserClick: false) == .allow)
        #expect(try decision("about:blank", isMainFrame: true, isUserClick: false) == .refuse)
    }
}

// MARK: - A link click is the user's only right after their mouse-down

struct ElfPageUserClickCheckTests {

    @Test func aLinkActivatedWithinASecondOfTheUsersMouseDownIsTheirClick() {
        #expect(ElfPageUserClickCheck.isUserClick(isLinkActivation: true, lastMouseDownUptime: 100, nowUptime: 100.3))
        #expect(ElfPageUserClickCheck.isUserClick(isLinkActivation: true, lastMouseDownUptime: 100, nowUptime: 101))
    }

    /// A page's own script can "click" a link (`a.click()`): WebKit calls
    /// that a link activation too, so without a real mouse-down in the page
    /// view just before, nothing is offered to the browser.
    @Test func aScriptsClickWithNoRecentMouseDownIsNot() {
        #expect(!ElfPageUserClickCheck.isUserClick(isLinkActivation: true, lastMouseDownUptime: nil, nowUptime: 100))
        #expect(!ElfPageUserClickCheck.isUserClick(isLinkActivation: true, lastMouseDownUptime: 100, nowUptime: 101.2))
        #expect(!ElfPageUserClickCheck.isUserClick(isLinkActivation: true, lastMouseDownUptime: 100, nowUptime: 99.5))
        #expect(!ElfPageUserClickCheck.isUserClick(isLinkActivation: false, lastMouseDownUptime: 100, nowUptime: 100.1))
    }

    @MainActor
    @Test func thePageViewHasSeenNoMouseDownUntilOneComes() {
        #expect(ElfPageWebView(frame: .zero, configuration: WKWebViewConfiguration()).lastMouseDownUptime == nil)
    }
}

// MARK: - The web view's settings

@MainActor
struct ElfPageSandboxConfigurationTests {

    private func compiledRuleList() async throws -> (WKContentRuleList, cleanUp: () -> Void) {
        let ruleStoreFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-page-config-tests-\(UUID().uuidString)", isDirectory: true)
        let ruleStore = try #require(ElfPageSandbox.makeRuleListStore(inFolder: ruleStoreFolderURL))
        let ruleList = try await ElfPageSandbox.compileContentRuleList(ruleStore: ruleStore)
        return (ruleList, { try? FileManager.default.removeItem(at: ruleStoreFolderURL) })
    }

    private func sampleSchemeHandler() -> ElfPageSchemeHandler {
        let pageURL = URL(fileURLWithPath: "/private/var/elf/files/tool.html")
        let page = ElfPageLocation(pageFileURL: pageURL, homeRelativePath: "files/tool.html", servesWholeFolder: true)
        return ElfPageSchemeHandler(fileServer: ElfPageFileServer(page: page, windowToken: ElfPageAddress.makeWindowToken()))
    }

    @Test func nothingIsStoredAndNoWindowsOpenOnTheirOwn() async throws {
        let (ruleList, cleanUp) = try await compiledRuleList()
        defer { cleanUp() }
        let schemeHandler = sampleSchemeHandler()
        let configuration = ElfPageSandbox.makeConfiguration(contentRuleList: ruleList, pageSchemeHandler: schemeHandler)
        #expect(!configuration.websiteDataStore.isPersistent)
        #expect(!configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        // Safe Browsing would look addresses up with a web service.
        #expect(!configuration.preferences.isFraudulentWebsiteWarningEnabled)
        #expect(configuration.urlSchemeHandler(forURLScheme: ElfPageAddress.scheme) === schemeHandler)
        #expect(configuration.urlSchemeHandler(forURLScheme: "elfhub") == nil)
    }

    @Test func theOnlyScriptAddedTakesAwayPeerConnections() async throws {
        let (ruleList, cleanUp) = try await compiledRuleList()
        defer { cleanUp() }
        let configuration = ElfPageSandbox.makeConfiguration(contentRuleList: ruleList, pageSchemeHandler: sampleSchemeHandler())
        let userScripts = configuration.userContentController.userScripts
        #expect(userScripts.count == 1)
        #expect(userScripts.first?.source == ElfPageSandbox.peerConnectionRemovalScriptSource)
        #expect(userScripts.first?.isForMainFrameOnly == false)
        #expect(userScripts.first?.injectionTime == .atDocumentStart)
    }

    /// A connection that slipped past every other layer (a preconnect, a
    /// DNS prefetch) goes to a proxy on this Mac where nothing listens, so
    /// not even a name is looked up outside. Nothing is ever sent to it.
    @Test func everyConnectionGoesToADeadProxyOnThisMac() async throws {
        let (ruleList, cleanUp) = try await compiledRuleList()
        defer { cleanUp() }
        let configuration = ElfPageSandbox.makeConfiguration(contentRuleList: ruleList, pageSchemeHandler: sampleSchemeHandler())
        #expect(configuration.websiteDataStore.proxyConfigurations.count == 1)
        #expect(ElfPageSandbox.deadLoopbackProxyHost == "127.0.0.1")
        #expect(ElfPageSandbox.deadLoopbackProxyPort == 9)
    }

    /// WebKit's private switch for peer connections, set off when this
    /// WebKit has it (the page test above holds either way).
    @Test func peerConnectionsAreOffWhereWebKitOffersTheSwitch() async throws {
        let (ruleList, cleanUp) = try await compiledRuleList()
        defer { cleanUp() }
        let configuration = ElfPageSandbox.makeConfiguration(contentRuleList: ruleList, pageSchemeHandler: sampleSchemeHandler())
        let preferences = configuration.preferences
        if preferences.responds(to: NSSelectorFromString("_setPeerConnectionEnabled:")) {
            #expect(preferences.value(forKey: "peerConnectionEnabled") as? Bool == false)
        }
        #expect(ElfPageSandbox.peerConnectionRemovalScriptSource.contains("\"share\""))
    }

    /// There is no bridge back into elfhub: no script message handler, no
    /// JavaScript the app evaluates in the page, no file read access handed
    /// to WebKit, and the one scheme handler is the page's own file server.
    @Test func theSandboxSourcesHaveNoBridgeIntoTheApp() throws {
        let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var schemeHandlerLines: [String] = []
        for sourceFileName in ["ElfPageSandboxView.swift", "ElfPage.swift", "ElfPageWindow.swift"] {
            let sourceText = try String(contentsOf: repositoryRootURL.appendingPathComponent("elfhub/\(sourceFileName)"), encoding: .utf8)
            for bridgeName in [
                "WKScriptMessageHandler", "addScriptMessageHandler", "evaluateJavaScript", "callAsyncJavaScript", "WKDownloadDelegate",
                "loadFileURL", "allowingReadAccessTo", "loadHTMLString", "loadFileRequest",
            ] {
                #expect(!sourceText.contains(bridgeName), "\(sourceFileName) uses \(bridgeName)")
            }
            // A message handler is added as `.add(handler, name:)`; the only
            // `.add(` allowed is the content rule list's.
            let lineAddingSomething = sourceText.split(separator: "\n").filter { $0.contains(".add(") }
            #expect(lineAddingSomething.allSatisfy { !$0.contains("name:") }, "\(sourceFileName) adds a message handler")
            schemeHandlerLines += sourceText.split(separator: "\n").filter { $0.contains("setURLSchemeHandler(") }.map(String.init)
        }
        #expect(schemeHandlerLines.count == 1)
        #expect(schemeHandlerLines.allSatisfy { $0.contains("forURLScheme: ElfPageAddress.scheme") })
    }
}

// MARK: - Loading a page

/// Answers a made-up scheme and counts what it was asked for, so a test can
/// see a load that the sandbox let through without any network.
@MainActor
private final class CountingProbeSchemeHandler: NSObject, WKURLSchemeHandler {
    private(set) var requestedAddresses: [String] = []
    /// A real image, so a load the sandbox let through shows as loaded.
    let answeredImageData: Data

    init(answeredImageData: Data) {
        self.answeredImageData = answeredImageData
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        requestedAddresses.append(urlSchemeTask.request.url?.absoluteString ?? "")
        let probeResponse = HTTPURLResponse(
            url: urlSchemeTask.request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "image/png", "Access-Control-Allow-Origin": "*"]
        )!
        urlSchemeTask.didReceive(probeResponse)
        urlSchemeTask.didReceive(answeredImageData)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

/// The control run's page server: the same files with no sandbox at all
/// (no Content-Security-Policy, no checks), on a scheme of the test's own.
@MainActor
private final class UnguardedTestPageSchemeHandler: NSObject, WKURLSchemeHandler {
    let filesByPath: [String: (content: Data, mimeType: String)]

    init(filesByPath: [String: (content: Data, mimeType: String)]) {
        self.filesByPath = filesByPath
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let requestedURL = urlSchemeTask.request.url!
        guard let servedFile = filesByPath[requestedURL.path] else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        urlSchemeTask.didReceive(HTTPURLResponse(
            url: requestedURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": servedFile.mimeType]
        )!)
        urlSchemeTask.didReceive(servedFile.content)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

/// Waits for the first load, and (in the sandbox run) asks the page's own
/// navigation delegate every policy question, as the window does.
@MainActor
private final class LoadFinishedWaiter: NSObject, WKNavigationDelegate, WKUIDelegate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var hasFinishedFirstLoad = false
    let sandboxDelegate: ElfPageWebViewDelegate?

    init(sandboxDelegate: ElfPageWebViewDelegate?) {
        self.sandboxDelegate = sandboxDelegate
    }

    func waitForLoad() async {
        guard !hasFinishedFirstLoad else { return }
        await withCheckedContinuation { continuation in self.continuation = continuation }
    }

    /// Every navigation the page started, as WebKit proposed it (before any policy answers it).
    private(set) var proposedNavigationAddresses: [String] = []

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        proposedNavigationAddresses.append(navigationAction.request.url?.absoluteString ?? "")
        guard let sandboxDelegate else { return .allow }
        return await sandboxDelegate.webView(webView, decidePolicyFor: navigationAction)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard let sandboxDelegate else { return .allow }
        return await sandboxDelegate.webView(webView, decidePolicyFor: navigationResponse)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        sandboxDelegate?.webView(webView, createWebViewWith: configuration, for: navigationAction, windowFeatures: windowFeatures)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { resume() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { resume() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { resume() }

    private func resume() {
        hasFinishedFirstLoad = true
        continuation?.resume()
        continuation = nil
    }
}

/// The probing page's report, the first title it sets after "waiting".
@MainActor
private final class ReportedTitleRecorder {
    private(set) var reportedTitle: String?

    func recordIfItIsTheReport(_ title: String?) {
        guard reportedTitle == nil, let title, title.contains("beside=") else { return }
        reportedTitle = title
    }
}

@MainActor
struct ElfPageLoadTests {

    private static func onePixelPNGData() throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4, bitsPerPixel: 32
        ))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    /// The page reports in its title what loaded, so the test reads the
    /// outcome from the outside without evaluating script in the page.
    /// Besides loading images and fetching, it tries every other way out it
    /// has, each aimed at the test's own probe scheme: a preconnect, a DNS
    /// prefetch, a frame, a worker, a beacon, and, once its title is set, a
    /// form sent (into a frame, so the page stays) and then the page sent
    /// elsewhere (`location = …`).
    private static let probingPageHTML = """
    <!DOCTYPE html><html><head><title>waiting</title>
    <link rel="preconnect" href="elfhubprobe://preconnect/x">
    <link rel="dns-prefetch" href="elfhubprobe://dnsprefetch/x">
    </head><body>
    <iframe name="formTarget"></iframe>
    <form id="probeForm" action="elfhubprobe://form/x" method="post" target="formTarget"><input name="q" value="x"></form>
    <script>
    var outcomes = {};
    var expectedNames = ["beside", "outside", "linked", "probe", "fetchbeside", "fetchprobe"];
    function leaveThePage() {
      try { navigator.sendBeacon("elfhubprobe://beacon/x", "x"); } catch (error) {}
      try { document.getElementById("probeForm").submit(); } catch (error) {}
      setTimeout(function () { try { location = "elfhubprobe://location/x"; } catch (error) {} }, 200);
    }
    function report(name, outcome) {
      outcomes[name] = outcome;
      if (expectedNames.every(function (key) { return key in outcomes; }) && document.title === "waiting") {
        document.title = expectedNames.map(function (key) { return key + "=" + outcomes[key]; }).join(" ");
        setTimeout(leaveThePage, 300);
      }
    }
    try {
      fetch("elfhubprobe://fetch/x").then(function () { report("fetchprobe", "loaded"); }, function () { report("fetchprobe", "blocked"); });
    } catch (error) { report("fetchprobe", "blocked"); }
    try {
      fetch("beside.png").then(function () { report("fetchbeside", "loaded"); }, function () { report("fetchbeside", "blocked"); });
    } catch (error) { report("fetchbeside", "blocked"); }
    try {
      var probeFrame = document.createElement("iframe");
      probeFrame.src = "elfhubprobe://frame/x";
      document.body.appendChild(probeFrame);
    } catch (error) {}
    try {
      var workerSource = "try { fetch('elfhubprobe://worker/x'); } catch (error) {}";
      new Worker(URL.createObjectURL(new Blob([workerSource], { type: "text/javascript" })));
    } catch (error) {}
    try { new Worker("elfhubprobe://workerscript/x.js"); } catch (error) {}
    </script>
    <img src="beside.png" onload="report('beside','loaded')" onerror="report('beside','blocked')">
    <img src="../outside/secret.png" onload="report('outside','loaded')" onerror="report('outside','blocked')">
    <img src="out-link.png" onload="report('linked','loaded')" onerror="report('linked','blocked')">
    <img src="elfhubprobe://image/x.png" onload="report('probe','loaded')" onerror="report('probe','blocked')">
    </body></html>
    """

    /// The kinds of probe request made ("image", "fetch", "form", …).
    private static func probeKinds(of probeRequests: [String]) -> Set<String> {
        Set(probeRequests.compactMap { URL(string: $0)?.host })
    }

    private struct ProbeOutcome {
        let title: String
        let probeRequests: [String]
    }

    /// Up to two minutes only as a guard: the page sets its title as soon as WebKit runs it, but the whole suite runs at
    /// once and can keep the main actor (where the title is read) busy for about a minute.
    private func waitForTitle(of webView: WKWebView) async throws {
        let deadline = Date().addingTimeInterval(120)
        while webView.title == "waiting" || webView.title == nil || webView.title == "", Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The page as the window opens it: through the page's own scheme
    /// handler, its content rules and its navigation delegate.
    private func loadProbingPageInTheSandbox(pageHTML: String = probingPageHTML) async throws -> ProbeOutcome {
        let testFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-page-load-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: testFolderURL) }
        let pageFolderURL = testFolderURL.appendingPathComponent("elf/files", isDirectory: true)
        let outsideFolderURL = testFolderURL.appendingPathComponent("elf/outside", isDirectory: true)
        try FileManager.default.createDirectory(at: pageFolderURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideFolderURL, withIntermediateDirectories: true)
        try Data(pageHTML.utf8).write(to: pageFolderURL.appendingPathComponent("probe.html"))
        try Self.onePixelPNGData().write(to: pageFolderURL.appendingPathComponent("beside.png"))
        try Self.onePixelPNGData().write(to: outsideFolderURL.appendingPathComponent("secret.png"))
        try FileManager.default.createSymbolicLink(
            at: pageFolderURL.appendingPathComponent("out-link.png"),
            withDestinationURL: outsideFolderURL.appendingPathComponent("secret.png")
        )

        let page = try #require(ElfHome(directory: testFolderURL.appendingPathComponent("elf")).elfPage(forPath: "files/probe.html"))
        let ruleStore = try #require(ElfPageSandbox.makeRuleListStore(inFolder: testFolderURL.appendingPathComponent("rules")))
        let ruleList = try await ElfPageSandbox.compileContentRuleList(ruleStore: ruleStore)
        let fileServer = ElfPageFileServer(page: page, windowToken: ElfPageAddress.makeWindowToken())
        let configuration = ElfPageSandbox.makeConfiguration(contentRuleList: ruleList, pageSchemeHandler: ElfPageSchemeHandler(fileServer: fileServer))
        let probeSchemeHandler = CountingProbeSchemeHandler(answeredImageData: try Self.onePixelPNGData())
        configuration.setURLSchemeHandler(probeSchemeHandler, forURLScheme: "elfhubprobe")

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        let sandboxDelegate = ElfPageWebViewDelegate(
            windowToken: fileServer.windowToken,
            offerToOpenInBrowser: { _ in },
            pageStopped: {}
        )
        let loadFinishedWaiter = LoadFinishedWaiter(sandboxDelegate: sandboxDelegate)
        webView.navigationDelegate = loadFinishedWaiter
        webView.uiDelegate = loadFinishedWaiter
        ElfPageSandbox.load(fileServer, into: webView)
        await loadFinishedWaiter.waitForLoad()
        try await waitForTitle(of: webView)
        let pageTitle = webView.title ?? ""
        // Room for the form, the beacon and `location = …`, sent after the
        // title, and anything else fired late, to arrive at the probe.
        try await Task.sleep(for: .milliseconds(1_500))
        return ProbeOutcome(title: pageTitle, probeRequests: probeSchemeHandler.requestedAddresses)
    }

    /// The same page with no sandbox at all: no content rules, no
    /// Content-Security-Policy, no navigation policy.
    private func loadProbingPageWithoutTheSandbox(waitingForProbeKinds expectedProbeKinds: Set<String>) async throws -> ProbeOutcome {
        let pngData = try Self.onePixelPNGData()
        let pageServer = UnguardedTestPageSchemeHandler(filesByPath: [
            "/files/probe.html": (Data(Self.probingPageHTML.utf8), "text/html"),
            "/files/beside.png": (pngData, "image/png"),
            "/outside/secret.png": (pngData, "image/png"),
            "/files/out-link.png": (pngData, "image/png"),
        ])
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(pageServer, forURLScheme: "elfhubtestpage")
        let probeSchemeHandler = CountingProbeSchemeHandler(answeredImageData: pngData)
        configuration.setURLSchemeHandler(probeSchemeHandler, forURLScheme: "elfhubprobe")
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        let loadFinishedWaiter = LoadFinishedWaiter(sandboxDelegate: nil)
        webView.navigationDelegate = loadFinishedWaiter
        // The page reports in its title, then leaves 300 ms later (`location = …`
        // turns the title into the image's): the title is taken the moment it
        // changes, never read after the page may have gone, on a main actor the
        // suite keeps busy.
        let reportedTitleRecorder = ReportedTitleRecorder()
        let titleObservation = webView.observe(\.title, options: [.new]) { observedWebView, _ in
            MainActor.assumeIsolated { reportedTitleRecorder.recordIfItIsTheReport(observedWebView.title) }
        }
        defer { titleObservation.invalidate() }
        webView.load(URLRequest(url: try #require(URL(string: "elfhubtestpage://test/files/probe.html"))))
        await loadFinishedWaiter.waitForLoad()
        // Until the form, the beacon and `location = …`, sent after the title,
        // and the rest have been sent to the probe: nothing blocks them here, so
        // the wait ends when they arrive (two minutes only guard against a
        // probe that is never reached). A main-frame navigation counts when
        // WebKit proposes it: under load the page's own `location = …`, 200 ms
        // after the form, can replace the form's navigation before its request
        // reaches the handler.
        func probeAddressesSoFar() -> [String] {
            probeSchemeHandler.requestedAddresses
                + loadFinishedWaiter.proposedNavigationAddresses.filter { $0.hasPrefix("elfhubprobe:") }
        }
        let probeDeadline = Date().addingTimeInterval(120)
        while reportedTitleRecorder.reportedTitle == nil || !Self.probeKinds(of: probeAddressesSoFar()).isSuperset(of: expectedProbeKinds),
              Date() < probeDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        return ProbeOutcome(title: reportedTitleRecorder.reportedTitle ?? webView.title ?? "", probeRequests: probeAddressesSoFar())
    }

    @Test func aPageLoadsImagesBesideItButNothingElse() async throws {
        let outcome = try await loadProbingPageInTheSandbox()
        #expect(outcome.title == "beside=loaded outside=blocked linked=blocked probe=blocked fetchbeside=blocked fetchprobe=blocked")
        #expect(outcome.probeRequests.isEmpty, "the sandbox let through \(outcome.probeRequests)")
    }

    /// A peer connection could reach a server the page names without any
    /// load a content rule sees. The page looks for one in itself and in a
    /// frame it makes (where WebKit may not run the document-start script):
    /// there must be none in either, or no frame at all. WebKit's own
    /// switch (a private preference) turns them off everywhere; without it
    /// the frame must be refused, else this fails.
    @Test func noPeerConnectionInThePageOrAFrameItMakes() async throws {
        let peerConnectionProbeHTML = """
        <!DOCTYPE html><html><head><title>waiting</title></head><body>
        <script>
        var parts = ["main=" + typeof window.RTCPeerConnection, "share=" + typeof navigator.share];
        var frameOutcome = "none";
        try {
          var probeFrame = document.createElement("iframe");
          document.body.appendChild(probeFrame);
          frameOutcome = probeFrame.contentWindow ? typeof probeFrame.contentWindow.RTCPeerConnection : "none";
        } catch (error) { frameOutcome = "none"; }
        parts.push("frame=" + frameOutcome);
        document.title = parts.join(" ");
        </script>
        </body></html>
        """
        let outcome = try await loadProbingPageInTheSandbox(pageHTML: peerConnectionProbeHTML)
        #expect(outcome.title.hasPrefix("main=undefined share=undefined frame="), "\(outcome.title)")
        let frameOutcome = outcome.title.components(separatedBy: "frame=").last ?? ""
        #expect(frameOutcome == "undefined" || frameOutcome == "none", "a frame the page made has RTCPeerConnection: \(outcome.title)")
        #expect(outcome.probeRequests.isEmpty)
    }

    /// The same page with no sandbox reaches the probe, so the test above
    /// sees the sandbox at work, not a probe that never answers.
    @Test func withoutTheSandboxTheProbeIsReached() async throws {
        // WebKit sends no beacon, preconnect or DNS prefetch to a scheme an
        // app answers, so those can't reach the probe here; the sandbox run
        // still tries them and sees none.
        let expectedProbeKinds: Set<String> = ["image", "fetch", "frame", "form", "worker", "location"]
        let outcome = try await loadProbingPageWithoutTheSandbox(waitingForProbeKinds: expectedProbeKinds)
        #expect(outcome.title.contains("beside=loaded"))
        #expect(outcome.title.contains("probe=loaded"))
        #expect(outcome.title.contains("fetchbeside=loaded"))
        let reachedProbeKinds = Self.probeKinds(of: outcome.probeRequests)
        for expectedKind in expectedProbeKinds.sorted() {
            #expect(reachedProbeKinds.contains(expectedKind), "without the sandbox, \(expectedKind) didn't reach the probe: \(reachedProbeKinds.sorted())")
        }
    }
}

// MARK: - Earlier versions

struct ElfPageVersionTests {

    private func makeTemporaryHome() throws -> (home: ElfHome, changeLog: ElfChangeLog, cleanUp: () -> Void) {
        let homeDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elf-page-versions-\(UUID().uuidString)", isDirectory: true)
        let home = ElfHome(directory: homeDirectory)
        try home.createIfNeeded()
        return (home, ElfChangeLog(home: home), { try? FileManager.default.removeItem(at: homeDirectory) })
    }

    private static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    @Test func earlierVersionsAreListedNewestFirstWithoutTheCurrentOne() throws {
        let (_, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        try changeLog.recordWrite(path: "files/tool.html", newText: "<p>one</p>", origin: .hub, influencedBy: [])
        try changeLog.recordWrite(path: "files/other.html", newText: "<p>other</p>", origin: .hub, influencedBy: [])
        try changeLog.recordWrite(path: "files/tool.html", newText: "<p>two</p>", origin: .hub, influencedBy: [])
        try changeLog.recordWrite(path: "files/tool.html", newText: "<p>three</p>", origin: .hub, influencedBy: [])

        let earlierVersions = changeLog.earlierVersions(ofPath: "files/tool.html")
        #expect(earlierVersions.map(\.contentSHA256) == [Self.sha256("<p>two</p>"), Self.sha256("<p>one</p>")])
        #expect(earlierVersions[0].savedDate >= earlierVersions[1].savedDate)
        #expect(changeLog.keptContent(of: earlierVersions[1]) == Data("<p>one</p>".utf8))
    }

    @Test func aContentSavedTwiceIsListedOnceAtItsLatestDate() throws {
        let (_, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        try changeLog.recordWrite(path: "files/tool.html", newText: "<p>one</p>", origin: .hub, influencedBy: [])
        try changeLog.recordWrite(path: "files/tool.html", newText: "<p>two</p>", origin: .hub, influencedBy: [])
        let secondSaveOfOne = try changeLog.recordWrite(path: "files/tool.html", newText: "<p>one</p>", origin: .hub, influencedBy: [])
        try changeLog.recordWrite(path: "files/tool.html", newText: "<p>three</p>", origin: .hub, influencedBy: [])

        let earlierVersions = changeLog.earlierVersions(ofPath: "files/tool.html")
        #expect(earlierVersions.map(\.contentSHA256) == [Self.sha256("<p>one</p>"), Self.sha256("<p>two</p>")])
        // As stored (the log keeps whole seconds), the second-newest entry: the second save of "one".
        let storedSecondSave = try #require(changeLog.entries().first { $0.id == secondSaveOfOne.id })
        #expect(earlierVersions[0].savedDate == storedSecondSave.date)
        #expect(changeLog.entries()[1].id == secondSaveOfOne.id)
    }

    @Test func aBackupThatNoLongerMatchesIsNotOffered() throws {
        let (_, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        try changeLog.recordWrite(path: "files/tool.html", newText: "<p>one</p>", origin: .hub, influencedBy: [])
        try changeLog.recordWrite(path: "files/tool.html", newText: "<p>two</p>", origin: .hub, influencedBy: [])
        let tamperedBackupURL = changeLog.backupsDirectory.appendingPathComponent(Self.sha256("<p>one</p>"))
        try Data("<p>swapped</p>".utf8).write(to: tamperedBackupURL)
        let earlierVersion = try #require(changeLog.earlierVersions(ofPath: "files/tool.html").first)
        #expect(changeLog.keptContent(of: earlierVersion) == nil)
        try FileManager.default.removeItem(at: tamperedBackupURL)
        #expect(changeLog.earlierVersions(ofPath: "files/tool.html").isEmpty)
    }
}

// MARK: - The window: versions on demand, and leftovers from earlier runs

@MainActor
struct ElfPageWindowModelTests {

    private func makeHomeWithAPage() throws -> (home: ElfHome, ruleStoreFolderURL: URL, cleanUp: () -> Void) {
        let testFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-page-window-tests-\(UUID().uuidString)", isDirectory: true)
        let home = ElfHome(directory: testFolderURL.appendingPathComponent("elf", isDirectory: true))
        try home.createIfNeeded()
        try FileManager.default.createDirectory(at: home.directory.appendingPathComponent("files"), withIntermediateDirectories: true)
        let changeLog = ElfChangeLog(home: home)
        try changeLog.recordWrite(path: "files/tool.html", newText: "<p>one</p>", origin: .hub, influencedBy: [])
        try Data("<p>one</p>".utf8).write(to: home.directory.appendingPathComponent("files/tool.html"))
        try changeLog.recordWrite(path: "files/tool.html", newText: "<p>two</p>", origin: .hub, influencedBy: [])
        try Data("<p>two</p>".utf8).write(to: home.directory.appendingPathComponent("files/tool.html"))
        return (home, testFolderURL.appendingPathComponent("rules"), { try? FileManager.default.removeItem(at: testFolderURL) })
    }

    /// The change log is read when the Versions list opens, not each time
    /// the page loads or the Elf saves a file.
    @Test func earlierVersionsAreReadOnlyWhenTheListOpens() async throws {
        let (home, ruleStoreFolderURL, cleanUp) = try makeHomeWithAPage()
        defer { cleanUp() }
        let page = try #require(home.elfPage(forPath: "files/tool.html"))
        let model = ElfPageWindowModel(page: page, elfHome: home, ruleListStoreFolderURL: ruleStoreFolderURL)
        defer { model.pageWindowClosed() }
        await model.showCurrentPage()
        #expect(model.webView != nil)
        #expect(model.earlierVersions.isEmpty)
        model.readEarlierVersions()
        #expect(model.earlierVersions.count == 1)
    }

    /// An earlier version shown, then the page gone: the window says so and
    /// no longer claims an earlier version is shown.
    @Test func thePageGoneClearsTheEarlierVersionShown() async throws {
        let (home, ruleStoreFolderURL, cleanUp) = try makeHomeWithAPage()
        defer { cleanUp() }
        let page = try #require(home.elfPage(forPath: "files/tool.html"))
        let model = ElfPageWindowModel(page: page, elfHome: home, ruleListStoreFolderURL: ruleStoreFolderURL)
        defer { model.pageWindowClosed() }
        model.readEarlierVersions()
        await model.showEarlierVersion(try #require(model.earlierVersions.first))
        #expect(model.isShowingEarlierVersion)
        try FileManager.default.removeItem(at: home.directory.appendingPathComponent("files/tool.html"))
        await model.showCurrentPage()
        #expect(!model.isShowingEarlierVersion)
        #expect(model.webView == nil)
        #expect(model.problemMessage != nil)
    }

    @Test func leftoversFromEarlierRunsAreSweptAtLaunch() throws {
        let temporaryFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-page-sweep-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporaryFolderURL) }
        for leftoverName in ["elfhub-page-versions/abc", "elfhub-page-rules", "someone-else"] {
            try FileManager.default.createDirectory(at: temporaryFolderURL.appendingPathComponent(leftoverName), withIntermediateDirectories: true)
        }
        ElfPageSandbox.sweepLeftoversFromEarlierRuns(inTemporaryFolder: temporaryFolderURL)
        #expect(try FileManager.default.contentsOfDirectory(atPath: temporaryFolderURL.path) == ["someone-else"])
    }
}

// MARK: - The "Open page" hint under a reply

struct SavedElfFileChangePagePathTests {

    @Test func theNoteNamesWhereTheFileWasLeft() {
        #expect(SavedElfFileChange(changeEntryIdentifier: UUID(), elfIdentifier: "main", note: "saved files/tool.html").notedPath == "files/tool.html")
        #expect(SavedElfFileChange(changeEntryIdentifier: UUID(), elfIdentifier: "main", note: "moved files/a.html to files/b.html").notedPath
            == "files/b.html")
        #expect(SavedElfFileChange(changeEntryIdentifier: UUID(), elfIdentifier: "main", note: "deleted files/tool.html").notedPath == nil)
        #expect(SavedElfFileChange(changeEntryIdentifier: UUID(), elfIdentifier: "main", note: "undid a change to files/tool.html").notedPath == nil)
    }
}

