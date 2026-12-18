//
//  ElfPageSandboxTests.swift
//  elfhubTests
//
//  A page an Elf makes (an .html file in its folder) opens inside elfhub
//  with no network, no stored data and no way back into the app, reading
//  only its own folder: which pages may open and what they may read, the
//  content rules that block every load but the page's own files, where a
//  click may go, the web view's settings, and the page's earlier versions
//  from the Elf's change log, each reopened from a copy in a folder of its
//  own. Nothing here reaches the network: the load tests count requests to
//  a made-up scheme the test itself answers.
//

import AppKit
import CryptoKit
import Foundation
import Testing
import WebKit
@testable import elfhub

// MARK: - Which pages open, and what they may read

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

    @Test func aPageInASubfolderMayReadOnlyThatFolder() throws {
        let (home, homeFolderURL, _, cleanUp) = try makeHomeWithPages()
        defer { cleanUp() }
        let page = try #require(home.elfPage(forPath: "files/tools/timer.html"))
        let resolvedHomePath = ElfHome.resolvedPath(of: homeFolderURL)
        #expect(page.pageFileURL.path == resolvedHomePath + "/files/tools/timer.html")
        #expect(page.readAccessURL.path == resolvedHomePath + "/files/tools")
        #expect(page.readsWholeFolder)
        #expect(page.homeRelativePath == "files/tools/timer.html")
    }

    @Test func aPageAtTheTopOfTheElfsFolderMayReadOnlyItself() throws {
        let (home, _, _, cleanUp) = try makeHomeWithPages()
        defer { cleanUp() }
        let page = try #require(home.elfPage(forPath: "./page.htm"))
        #expect(page.readAccessURL == page.pageFileURL)
        #expect(!page.readsWholeFolder)
        #expect(page.homeRelativePath == "page.htm")
    }

    @Test func aPageWhoseFolderHoldsALinkReadsOnlyItself() throws {
        let (home, homeFolderURL, outsideFolderURL, cleanUp) = try makeHomeWithPages()
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: homeFolderURL.appendingPathComponent("files/tools/deeper"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: homeFolderURL.appendingPathComponent("files/tools/deeper/out"),
            withDestinationURL: outsideFolderURL
        )
        let page = try #require(home.elfPage(forPath: "files/tools/timer.html"))
        #expect(!page.readsWholeFolder)
        #expect(page.readAccessURL == page.pageFileURL)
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
        #expect(ReplyCardFileLocator(elfHome: home, attachmentsFolderURL: nil).elfPage(forCardPath: "files/tools/timer.html") != nil)
        #expect(ReplyCardFileLocator(elfHome: home, attachmentsFolderURL: nil).elfPage(forCardPath: "files/notes.md") == nil)
        // A chat's attachments are someone else's pages: never opened here.
        let attachmentsOnlyLocator = ReplyCardFileLocator(elfHome: nil, attachmentsFolderURL: homeFolderURL.appendingPathComponent("files/tools"))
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

// MARK: - Content rules: no load but the page's own files

struct ElfPageContentRulesTests {

    private func samplePage(folderPath: String = "/private/var/elf/files/tools") -> ElfPageLocation {
        ElfPageLocation(
            pageFileURL: URL(fileURLWithPath: folderPath + "/timer.html"),
            homeRelativePath: "files/tools/timer.html",
            readAccessURL: URL(fileURLWithPath: folderPath, isDirectory: true)
        )
    }

    private func rules(of ruleListJSON: String) throws -> [[String: Any]] {
        try #require(try JSONSerialization.jsonObject(with: Data(ruleListJSON.utf8)) as? [[String: Any]])
    }

    @Test func theFirstRuleBlocksEveryAddress() throws {
        let ruleList = try rules(of: ElfPageContentRules.ruleListJSON(for: samplePage()))
        let firstRule = try #require(ruleList.first)
        #expect((firstRule["trigger"] as? [String: Any])?["url-filter"] as? String == ".*")
        #expect((firstRule["action"] as? [String: Any])?["type"] as? String == "block")
        #expect((firstRule["trigger"] as? [String: Any])?.count == 1, "the block covers every kind of load")
    }

    @Test func onlyThePagesFolderAndInlineImagesAreLetThrough() throws {
        let ruleList = try rules(of: ElfPageContentRules.ruleListJSON(for: samplePage()))
        let exceptions = ruleList.dropFirst()
        for exception in exceptions {
            #expect((exception["action"] as? [String: Any])?["type"] as? String == "ignore-previous-rules")
        }
        let exceptionFilters = exceptions.compactMap { ($0["trigger"] as? [String: Any])?["url-filter"] as? String }
        #expect(exceptionFilters == ["^file:///private/var/elf/files/tools/", "^data:", "^blob:"])
        for inlineImageException in exceptions.dropFirst() {
            #expect((inlineImageException["trigger"] as? [String: Any])?["resource-type"] as? [String] == ["image"])
        }
    }

    @Test(arguments: [
        "http://example.com/x.js", "https://example.com/", "ws://example.com/socket", "wss://example.com/socket",
        "http://127.0.0.1:9/", "file:///private/var/elf/files/other/x.png", "file:///private/var/elf/files/tools-copy/x.png",
        "file:///etc/hosts", "ftp://example.com/",
    ])
    func noOtherAddressMatchesAnException(address: String) throws {
        let ruleList = try rules(of: ElfPageContentRules.ruleListJSON(for: samplePage()))
        let exceptionFilters = ruleList.dropFirst().compactMap { ($0["trigger"] as? [String: Any])?["url-filter"] as? String }
        for exceptionFilter in exceptionFilters {
            let filterExpression = try NSRegularExpression(pattern: exceptionFilter, options: [.caseInsensitive])
            let addressRange = NSRange(address.startIndex..., in: address)
            #expect(filterExpression.firstMatch(in: address, range: addressRange) == nil, "\(address) slips past \(exceptionFilter)")
        }
    }

    @Test func aPageAtTheTopOfItsFolderLetsThroughOnlyItself() throws {
        let rootPageURL = URL(fileURLWithPath: "/private/var/elf/page.html")
        let rootPage = ElfPageLocation(pageFileURL: rootPageURL, homeRelativePath: "page.html", readAccessURL: rootPageURL)
        let ruleList = try rules(of: ElfPageContentRules.ruleListJSON(for: rootPage))
        let fileFilters = ruleList.dropFirst().compactMap { ($0["trigger"] as? [String: Any])?["url-filter"] as? String }
            .filter { $0.hasPrefix("^file") }
        #expect(fileFilters == ["^file:///private/var/elf/page\\.html$", "^file:///private/var/elf/page\\.html[?#]"])
    }

    @Test func aFolderWithRegexCharactersIsMatchedLiterally() throws {
        let page = samplePage(folderPath: "/private/var/elf (copy)/files/a+b.[x]")
        let ruleList = try rules(of: ElfPageContentRules.ruleListJSON(for: page))
        let folderFilter = try #require((ruleList[1]["trigger"] as? [String: Any])?["url-filter"] as? String)
        #expect(folderFilter == "^file:///private/var/elf%20\\(copy\\)/files/a\\+b\\.%5Bx%5D/")
    }

    @MainActor
    @Test func theRuleListCompilesInWebKit() async throws {
        let ruleStoreFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-page-rule-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: ruleStoreFolderURL) }
        let ruleStore = try #require(ElfPageSandbox.makeRuleListStore(inFolder: ruleStoreFolderURL))
        let compiledRuleList = try await ElfPageSandbox.compileContentRuleList(for: samplePage(folderPath: "/private/var/elf (copy)/files/a+b.[x]"), ruleStore: ruleStore)
        #expect(compiledRuleList.identifier.hasPrefix("elfhub-page-"))
    }
}

// MARK: - Where a click or a script may take the page

struct ElfPageNavigationPolicyTests {

    private func makePageFolder() throws -> (page: ElfPageLocation, rootPage: ElfPageLocation, folderURL: URL, cleanUp: () -> Void) {
        let testFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-page-navigation-tests-\(UUID().uuidString)", isDirectory: true)
        let homeFolderURL = testFolderURL.appendingPathComponent("elf", isDirectory: true)
        let folderURL = homeFolderURL.appendingPathComponent("files", isDirectory: true)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: folderURL.appendingPathComponent("more"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: testFolderURL.appendingPathComponent("outside"), withIntermediateDirectories: true)
        try Data("<p>a</p>".utf8).write(to: folderURL.appendingPathComponent("tool.html"))
        try Data("<p>b</p>".utf8).write(to: folderURL.appendingPathComponent("help.html"))
        try Data("<p>c</p>".utf8).write(to: folderURL.appendingPathComponent("more/deeper.html"))
        try Data("<p>r</p>".utf8).write(to: homeFolderURL.appendingPathComponent("root.html"))
        try Data("<p>s</p>".utf8).write(to: testFolderURL.appendingPathComponent("outside/secret.html"))
        try fileManager.createSymbolicLink(
            at: folderURL.appendingPathComponent("escape"),
            withDestinationURL: testFolderURL.appendingPathComponent("outside")
        )
        let home = ElfHome(directory: homeFolderURL)
        // Made by hand: `ElfHome` would read a folder holding a link as if
        // the page sat alone, and this tests the decision on its own.
        let resolvedFolderPath = ElfHome.resolvedPath(of: folderURL)
        let page = ElfPageLocation(
            pageFileURL: URL(fileURLWithPath: resolvedFolderPath + "/tool.html"),
            homeRelativePath: "files/tool.html",
            readAccessURL: URL(fileURLWithPath: resolvedFolderPath, isDirectory: true)
        )
        let rootPage = try #require(home.elfPage(forPath: "root.html"))
        return (page, rootPage, folderURL, { try? fileManager.removeItem(at: testFolderURL) })
    }

    @Test func thePageAndFilesInItsFolderOpen() throws {
        let (page, _, folderURL, cleanUp) = try makePageFolder()
        defer { cleanUp() }
        for allowedURL in [
            page.pageFileURL,
            URL(string: page.pageFileURL.absoluteString + "#settings")!,
            folderURL.appendingPathComponent("help.html"),
            folderURL.appendingPathComponent("more/deeper.html"),
        ] {
            #expect(ElfPageNavigationPolicy.decision(forNavigationTo: allowedURL, isMainFrame: true, isUserClick: true, page: page) == .allow)
        }
    }

    @Test func otherFilesAndLinksLeadingOutAreRefused() throws {
        let (page, rootPage, folderURL, cleanUp) = try makePageFolder()
        defer { cleanUp() }
        for refusedURL in [
            URL(fileURLWithPath: "/etc/hosts"),
            folderURL.deletingLastPathComponent().appendingPathComponent("root.html"),
            folderURL.appendingPathComponent("escape/secret.html"),
            folderURL.appendingPathComponent("../../outside/secret.html"),
            folderURL,
        ] {
            #expect(ElfPageNavigationPolicy.decision(forNavigationTo: refusedURL, isMainFrame: true, isUserClick: true, page: page) == .refuse)
        }
        // A page at the top of the Elf's folder opens only itself.
        #expect(ElfPageNavigationPolicy.decision(forNavigationTo: rootPage.pageFileURL, isMainFrame: true, isUserClick: false, page: rootPage) == .allow)
        #expect(ElfPageNavigationPolicy.decision(forNavigationTo: page.pageFileURL, isMainFrame: true, isUserClick: true, page: rootPage) == .refuse)
    }

    @Test func aWebLinkIsOnlyOfferedToTheBrowserWhenTheUserClicksIt() throws {
        let (page, _, _, cleanUp) = try makePageFolder()
        defer { cleanUp() }
        let webURL = try #require(URL(string: "https://Example.com/docs?x=1"))
        #expect(ElfPageNavigationPolicy.decision(forNavigationTo: webURL, isMainFrame: true, isUserClick: true, page: page)
            == .offerToOpenInBrowser(try #require(URL(string: "https://example.com/docs?x=1"))))
        #expect(ElfPageNavigationPolicy.decision(forNavigationTo: webURL, isMainFrame: true, isUserClick: false, page: page) == .refuse)
        #expect(ElfPageNavigationPolicy.decision(forNavigationTo: webURL, isMainFrame: false, isUserClick: false, page: page) == .refuse)
        let addressWithPassword = try #require(URL(string: "https://user:pass@example.com/"))
        #expect(ElfPageNavigationPolicy.decision(forNavigationTo: addressWithPassword, isMainFrame: true, isUserClick: true, page: page) == .refuse)
    }

    @Test(arguments: [
        "mailto:someone@example.com", "javascript:alert(1)", "data:text/html,<p>x</p>", "blob:file:///abc",
        "ws://example.com/", "elfhub://open", "x-apple.systempreferences:com.apple.preference", "ftp://example.com/",
    ])
    func everyOtherSchemeIsRefused(address: String) throws {
        let (page, _, _, cleanUp) = try makePageFolder()
        defer { cleanUp() }
        let otherURL = try #require(URL(string: address))
        #expect(ElfPageNavigationPolicy.decision(forNavigationTo: otherURL, isMainFrame: true, isUserClick: true, page: page) == .refuse)
    }

    @Test func anEmptyFrameOpensOnlyInsideThePage() throws {
        let (page, _, _, cleanUp) = try makePageFolder()
        defer { cleanUp() }
        let blankURL = try #require(URL(string: "about:blank"))
        let sourceDocumentURL = try #require(URL(string: "about:srcdoc"))
        #expect(ElfPageNavigationPolicy.decision(forNavigationTo: blankURL, isMainFrame: false, isUserClick: false, page: page) == .allow)
        #expect(ElfPageNavigationPolicy.decision(forNavigationTo: sourceDocumentURL, isMainFrame: false, isUserClick: false, page: page) == .allow)
        #expect(ElfPageNavigationPolicy.decision(forNavigationTo: blankURL, isMainFrame: true, isUserClick: false, page: page) == .refuse)
    }
}

// MARK: - The web view's settings

@MainActor
struct ElfPageSandboxConfigurationTests {

    private func compiledRuleList() async throws -> (WKContentRuleList, cleanUp: () -> Void) {
        let ruleStoreFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-page-config-tests-\(UUID().uuidString)", isDirectory: true)
        let ruleStore = try #require(ElfPageSandbox.makeRuleListStore(inFolder: ruleStoreFolderURL))
        let pageURL = URL(fileURLWithPath: "/private/var/elf/files/tool.html")
        let page = ElfPageLocation(pageFileURL: pageURL, homeRelativePath: "files/tool.html", readAccessURL: pageURL.deletingLastPathComponent())
        let ruleList = try await ElfPageSandbox.compileContentRuleList(for: page, ruleStore: ruleStore)
        return (ruleList, { try? FileManager.default.removeItem(at: ruleStoreFolderURL) })
    }

    @Test func nothingIsStoredAndNoWindowsOpenOnTheirOwn() async throws {
        let (ruleList, cleanUp) = try await compiledRuleList()
        defer { cleanUp() }
        let configuration = ElfPageSandbox.makeConfiguration(contentRuleList: ruleList)
        #expect(!configuration.websiteDataStore.isPersistent)
        #expect(!configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        // Safe Browsing would look addresses up with a web service.
        #expect(!configuration.preferences.isFraudulentWebsiteWarningEnabled)
        #expect(configuration.urlSchemeHandler(forURLScheme: "elfhub") == nil)
    }

    @Test func theOnlyScriptAddedTakesAwayPeerConnections() async throws {
        let (ruleList, cleanUp) = try await compiledRuleList()
        defer { cleanUp() }
        let configuration = ElfPageSandbox.makeConfiguration(contentRuleList: ruleList)
        let userScripts = configuration.userContentController.userScripts
        #expect(userScripts.count == 1)
        #expect(userScripts.first?.source == ElfPageSandbox.peerConnectionRemovalScriptSource)
        #expect(userScripts.first?.isForMainFrameOnly == false)
        #expect(userScripts.first?.injectionTime == .atDocumentStart)
    }

    /// There is no bridge back into elfhub: no script message handler, no
    /// scheme handler and no JavaScript the app evaluates in the page.
    @Test func theSandboxSourcesHaveNoBridgeIntoTheApp() throws {
        let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for sourceFileName in ["ElfPageSandboxView.swift", "ElfPage.swift", "ElfPageWindow.swift"] {
            let sourceText = try String(contentsOf: repositoryRootURL.appendingPathComponent("elfhub/\(sourceFileName)"), encoding: .utf8)
            for bridgeName in ["WKScriptMessageHandler", "addScriptMessageHandler", "setURLSchemeHandler", "evaluateJavaScript", "callAsyncJavaScript", "WKDownloadDelegate"] {
                #expect(!sourceText.contains(bridgeName), "\(sourceFileName) uses \(bridgeName)")
            }
            // A message handler is added as `.add(handler, name:)`; the only
            // `.add(` allowed is the content rule list's.
            let lineAddingSomething = sourceText.split(separator: "\n").filter { $0.contains(".add(") }
            #expect(lineAddingSomething.allSatisfy { !$0.contains("name:") }, "\(sourceFileName) adds a message handler")
        }
    }
}

// MARK: - Loading a page

/// Answers a made-up scheme and counts what it was asked for, so a test can
/// see a load that the content rules let through without any network.
@MainActor
private final class CountingProbeSchemeHandler: NSObject, WKURLSchemeHandler {
    private(set) var requestedAddresses: [String] = []
    /// A real image, so a load the rules let through shows as loaded.
    let answeredImageData: Data

    init(answeredImageData: Data) {
        self.answeredImageData = answeredImageData
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        requestedAddresses.append(urlSchemeTask.request.url?.absoluteString ?? "")
        let probeResponse = URLResponse(
            url: urlSchemeTask.request.url!,
            mimeType: "image/png",
            expectedContentLength: answeredImageData.count,
            textEncodingName: nil
        )
        urlSchemeTask.didReceive(probeResponse)
        urlSchemeTask.didReceive(answeredImageData)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

@MainActor
private final class LoadFinishedWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Never>?

    func waitForLoad() async {
        await withCheckedContinuation { continuation in self.continuation = continuation }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { resume() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { resume() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { resume() }

    private func resume() {
        continuation?.resume()
        continuation = nil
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

    /// The page reports in its title which images loaded, so the test reads
    /// the outcome from the outside without evaluating script in the page.
    private static let probingPageHTML = """
    <!DOCTYPE html><html><head><title>waiting</title></head><body>
    <script>
    var outcomes = {};
    function report(name, outcome) {
      outcomes[name] = outcome;
      if (Object.keys(outcomes).length === 3) {
        document.title = ["beside", "outside", "probe"].map(function (key) { return key + "=" + outcomes[key]; }).join(" ");
      }
    }
    try { fetch("elfhubprobe://fetch/x").catch(function () {}); } catch (error) {}
    try { new WebSocket("ws://127.0.0.1:9/"); } catch (error) {}
    </script>
    <img src="beside.png" onload="report('beside','loaded')" onerror="report('beside','blocked')">
    <img src="../outside/secret.png" onload="report('outside','loaded')" onerror="report('outside','blocked')">
    <img src="elfhubprobe://image/x.png" onload="report('probe','loaded')" onerror="report('probe','blocked')">
    </body></html>
    """

    private func loadProbingPage(withContentRules: Bool) async throws -> (title: String, probeRequests: [String]) {
        let testFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-page-load-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: testFolderURL) }
        let pageFolderURL = testFolderURL.appendingPathComponent("elf/files", isDirectory: true)
        let outsideFolderURL = testFolderURL.appendingPathComponent("elf/outside", isDirectory: true)
        try FileManager.default.createDirectory(at: pageFolderURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideFolderURL, withIntermediateDirectories: true)
        try Data(Self.probingPageHTML.utf8).write(to: pageFolderURL.appendingPathComponent("probe.html"))
        try Self.onePixelPNGData().write(to: pageFolderURL.appendingPathComponent("beside.png"))
        try Self.onePixelPNGData().write(to: outsideFolderURL.appendingPathComponent("secret.png"))

        let page = try #require(ElfHome(directory: testFolderURL.appendingPathComponent("elf")).elfPage(forPath: "files/probe.html"))
        let ruleStore = try #require(ElfPageSandbox.makeRuleListStore(inFolder: testFolderURL.appendingPathComponent("rules")))
        let ruleList = try await ElfPageSandbox.compileContentRuleList(for: page, ruleStore: ruleStore)
        let configuration = ElfPageSandbox.makeConfiguration(contentRuleList: ruleList)
        if !withContentRules {
            configuration.userContentController.removeAllContentRuleLists()
        }
        let probeSchemeHandler = CountingProbeSchemeHandler(answeredImageData: try Self.onePixelPNGData())
        configuration.setURLSchemeHandler(probeSchemeHandler, forURLScheme: "elfhubprobe")

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        let loadFinishedWaiter = LoadFinishedWaiter()
        webView.navigationDelegate = loadFinishedWaiter
        ElfPageSandbox.load(page, into: webView)
        await loadFinishedWaiter.waitForLoad()
        let deadline = Date().addingTimeInterval(10)
        while webView.title == "waiting" || webView.title == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        return (webView.title ?? "", probeSchemeHandler.requestedAddresses)
    }

    @Test func aPageLoadsImagesBesideItButNothingElse() async throws {
        let (pageTitle, probeRequests) = try await loadProbingPage(withContentRules: true)
        #expect(pageTitle == "beside=loaded outside=blocked probe=blocked")
        #expect(probeRequests.isEmpty, "the content rules let through \(probeRequests)")
    }

    /// The same page with the content rules taken away reaches the probe, so
    /// the test above sees the rules at work, not a probe that never answers.
    @Test func withoutTheContentRulesTheProbeIsReached() async throws {
        let (pageTitle, probeRequests) = try await loadProbingPage(withContentRules: false)
        #expect(pageTitle.contains("beside=loaded"))
        #expect(pageTitle.contains("probe=loaded"))
        #expect(!probeRequests.isEmpty)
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

    @Test func anEarlierVersionReopensFromACopyInAFolderOfItsOwn() throws {
        let copiesFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-page-version-copies-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: copiesFolderURL) }
        let versionCopy = try ElfPageVersionCopy.makeCopy(
            ofContent: Data("<p>one</p>".utf8),
            pagePath: "files/tools/timer.html",
            insideFolder: copiesFolderURL
        )
        #expect(try Data(contentsOf: versionCopy.pageFileURL) == Data("<p>one</p>".utf8))
        #expect(versionCopy.pageFileURL.lastPathComponent == "timer.html")
        #expect(versionCopy.homeRelativePath == "files/tools/timer.html")
        #expect(versionCopy.readsWholeFolder)
        #expect(versionCopy.pageFileURL.deletingLastPathComponent().path == versionCopy.readAccessURL.path)
        let folderContents = try FileManager.default.contentsOfDirectory(atPath: versionCopy.readAccessURL.path)
        #expect(folderContents == ["timer.html"], "the copy's folder holds nothing else the page could read")
        #expect(versionCopy.readAccessURL.path.hasPrefix(ElfHome.resolvedPath(of: copiesFolderURL) + "/"))

        // Two copies never share a folder.
        let secondCopy = try ElfPageVersionCopy.makeCopy(ofContent: Data("<p>two</p>".utf8), pagePath: "files/tools/timer.html", insideFolder: copiesFolderURL)
        #expect(secondCopy.readAccessURL != versionCopy.readAccessURL)

        ElfPageVersionCopy.removeCopy(versionCopy)
        #expect(!FileManager.default.fileExists(atPath: versionCopy.readAccessURL.path))
    }
}
