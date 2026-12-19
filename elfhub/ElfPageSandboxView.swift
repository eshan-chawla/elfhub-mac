//
//  ElfPageSandboxView.swift
//  elfhub
//
//  The locked-down web view an Elf's page opens in. A page is the Elf's
//  content (it may have been steered by a web page or a file the Elf read),
//  so it runs with:
//    - no network: every file is served by elfhub on a private scheme with
//      a Content-Security-Policy that allows nothing but the page's own
//      folder and content written into the page (ElfPageFileServer); a
//      content rule list blocks every other load as a second layer
//      (ElfPageContentRules); peer connections (WebRTC), which no content
//      rule sees, are switched off in WebKit's preferences and taken away
//      again before the page's own script runs, in every frame;
//    - no stored data: a non-persistent website data store, so nothing it
//      keeps (cookies, local storage, caches) outlives its window; its
//      connections go to a dead proxy on this Mac, so nothing that slips
//      past even looks a name up;
//    - no way back into elfhub: no script message handler, no script the
//      app runs in it, no new windows, no file pickers, no camera or
//      microphone; the one scheme handler only answers with files;
//    - its own folder only: WebKit gets no read access to the disk at all;
//      the scheme handler reads each file itself, inside the page's folder,
//      never through a link, and a navigation anywhere else is refused
//      (ElfPageNavigationPolicy).
//  Web content already runs in WebKit's own sandboxed process. Safe
//  Browsing is off, since it would look addresses up with a web service.
//

import AppKit
import CryptoKit
import Network
import SwiftUI
import WebKit

// MARK: - The sandbox

@MainActor
enum ElfPageSandbox {

    /// Taken away in every frame before the page's own script runs:
    /// a peer connection can reach a server the page names (its STUN or
    /// TURN address) without any load a content rule sees, and the share
    /// sheet would hand the page's words to another app. A further layer
    /// behind WebKit's own peer-connection switch (`turnOffPeerConnections`).
    static let peerConnectionRemovalScriptSource = """
    (function () {
      var removedNames = ["RTCPeerConnection", "webkitRTCPeerConnection", "RTCDataChannel", "RTCIceTransport"];
      for (var nameIndex = 0; nameIndex < removedNames.length; nameIndex++) {
        try { Object.defineProperty(window, removedNames[nameIndex], { value: undefined, writable: false, configurable: false }); } catch (error) {}
      }
      var removedNavigatorNames = ["share", "canShare"];
      for (var navigatorNameIndex = 0; navigatorNameIndex < removedNavigatorNames.length; navigatorNameIndex++) {
        var navigatorName = removedNavigatorNames[navigatorNameIndex];
        try { delete Navigator.prototype[navigatorName]; } catch (error) {}
        try { Object.defineProperty(navigator, navigatorName, { value: undefined, writable: false, configurable: false }); } catch (error) {}
      }
    })();
    """

    /// The setter behind WebKit's `_peerConnectionEnabled` preference.
    private static let peerConnectionPreferenceSetterName = "_setPeerConnectionEnabled:"

    /// Turns WebRTC peer connections off for the whole web view, every frame
    /// included. This is a private WebKit preference (WKPreferencesPrivate's
    /// `_peerConnectionEnabled`), not public API: no public switch turns
    /// WebRTC off, and the document-start script can't reach a frame WebKit
    /// runs no user script in. It is set by key-value coding (the key
    /// "peerConnectionEnabled" finds the underscored setter) and only when
    /// this WebKit answers to that setter, so a WebKit without it is left as
    /// it is (no exception) and the script and the page's
    /// Content-Security-Policy (no frames) still stand. Returns whether the
    /// switch was there.
    @discardableResult
    static func turnOffPeerConnections(in preferences: WKPreferences) -> Bool {
        guard preferences.responds(to: NSSelectorFromString(peerConnectionPreferenceSetterName)) else { return false }
        preferences.setValue(false, forKey: "peerConnectionEnabled")
        return true
    }

    /// The page's every connection is sent to a proxy on this Mac at a port
    /// nothing listens on (9, "discard", not served by macOS), so anything
    /// that slipped past the other layers (a preconnect, a DNS prefetch)
    /// fails on the spot, with no name looked up outside. It is no new
    /// endpoint: nothing ever reaches it, and nothing ever leaves the Mac.
    nonisolated static let deadLoopbackProxyHost = "127.0.0.1"
    nonisolated static let deadLoopbackProxyPort: UInt16 = 9

    private static func makeDeadLoopbackProxyConfiguration() -> ProxyConfiguration {
        ProxyConfiguration(httpCONNECTProxy: NWEndpoint.hostPort(
            host: NWEndpoint.Host(deadLoopbackProxyHost),
            port: NWEndpoint.Port(rawValue: deadLoopbackProxyPort) ?? 9
        ))
    }

    /// Where compiled rule lists are kept: the temporary folder, never the
    /// app's own data, since the list is rebuilt whenever it's missing.
    nonisolated static var defaultRuleListStoreFolderURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("elfhub-page-rules", isDirectory: true)
    }

    /// What earlier runs may have left in the temporary folder: compiled
    /// rule lists, and the copies of earlier versions older builds wrote.
    /// Removed at launch; the rule list is compiled again when a page opens.
    nonisolated static let temporaryLeftoverFolderNames = ["elfhub-page-rules", "elfhub-page-versions"]

    nonisolated static func sweepLeftoversFromEarlierRuns(inTemporaryFolder temporaryFolderURL: URL = FileManager.default.temporaryDirectory) {
        for leftoverFolderName in temporaryLeftoverFolderNames {
            try? FileManager.default.removeItem(at: temporaryFolderURL.appendingPathComponent(leftoverFolderName, isDirectory: true))
        }
    }

    nonisolated static func makeRuleListStore(inFolder ruleStoreFolderURL: URL = defaultRuleListStoreFolderURL) -> WKContentRuleListStore? {
        try? FileManager.default.createDirectory(at: ruleStoreFolderURL, withIntermediateDirectories: true)
        return WKContentRuleListStore(url: ruleStoreFolderURL)
    }

    enum SandboxError: LocalizedError {
        case contentRulesUnavailable

        var errorDescription: String? {
            String(
                localized: "This page couldn't be opened safely, so it wasn't opened.",
                comment: "Error shown when an Elf page could not be opened in its sandbox."
            )
        }
    }

    /// The content rule list, compiled by WebKit. A page never opens
    /// without it: a failure here means the page isn't shown.
    static func compileContentRuleList(ruleStore: WKContentRuleListStore? = makeRuleListStore()) async throws -> WKContentRuleList {
        guard let ruleStore else { throw SandboxError.contentRulesUnavailable }
        let ruleListJSON = ElfPageContentRules.ruleListJSON()
        let ruleListHash = SHA256.hash(data: Data(ruleListJSON.utf8)).map { String(format: "%02x", $0) }.joined()
        let ruleListIdentifier = "elfhub-page-" + ruleListHash.prefix(32)
        guard let compiledRuleList = try await ruleStore.compileContentRuleList(
            forIdentifier: ruleListIdentifier,
            encodedContentRuleList: ruleListJSON
        ) else { throw SandboxError.contentRulesUnavailable }
        return compiledRuleList
    }

    /// The web view's settings. Nothing is added to the user content
    /// controller but the content rules and the peer-connection removal, and
    /// the only scheme handler is the page's own file server.
    static func makeConfiguration(contentRuleList: WKContentRuleList, pageSchemeHandler: ElfPageSchemeHandler) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        let pageDataStore = WKWebsiteDataStore.nonPersistent()
        pageDataStore.proxyConfigurations = [makeDeadLoopbackProxyConfiguration()]
        configuration.websiteDataStore = pageDataStore
        configuration.setURLSchemeHandler(pageSchemeHandler, forURLScheme: ElfPageAddress.scheme)
        let userContentController = WKUserContentController()
        userContentController.add(contentRuleList)
        userContentController.addUserScript(WKUserScript(
            source: peerConnectionRemovalScriptSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        configuration.userContentController = userContentController
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isFraudulentWebsiteWarningEnabled = false
        configuration.preferences.isElementFullscreenEnabled = false
        turnOffPeerConnections(in: configuration.preferences)
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
        return configuration
    }

    /// Opens the page at its address on the private scheme.
    static func load(_ fileServer: ElfPageFileServer, into webView: WKWebView) {
        webView.load(URLRequest(url: fileServer.pageAddress))
    }
}

// MARK: - The private scheme

/// Answers the page's requests on `elfhub-page://` with what
/// `ElfPageFileServer` allows, and fails every other one. It only ever
/// answers with a file's bytes: nothing the page sends reaches the app.
@MainActor
final class ElfPageSchemeHandler: NSObject, WKURLSchemeHandler {
    let fileServer: ElfPageFileServer

    init(fileServer: ElfPageFileServer) {
        self.fileServer = fileServer
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let requestURL = urlSchemeTask.request.url,
              let servedFile = fileServer.servedFile(forRequestURL: requestURL),
              let servedResponse = HTTPURLResponse(
                  url: requestURL,
                  statusCode: 200,
                  httpVersion: "HTTP/1.1",
                  headerFields: servedFile.headerFields
              ) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        urlSchemeTask.didReceive(servedResponse)
        urlSchemeTask.didReceive(servedFile.content)
        urlSchemeTask.didFinish()
    }

    /// Every answer is given at once, so there is nothing to stop.
    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

// MARK: - Navigation and the page's requests

/// Decides every navigation by `ElfPageNavigationPolicy` and refuses every
/// request a page can make of the app: a new window, a file picker, the
/// camera or microphone, a download.
@MainActor
final class ElfPageWebViewDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    private let windowToken: String
    private let offerToOpenInBrowser: (URL) -> Void
    private let pageStopped: () -> Void

    init(windowToken: String, offerToOpenInBrowser: @escaping (URL) -> Void, pageStopped: @escaping () -> Void) {
        self.windowToken = windowToken
        self.offerToOpenInBrowser = offerToOpenInBrowser
        self.pageStopped = pageStopped
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard !navigationAction.shouldPerformDownload, let destinationURL = navigationAction.request.url else { return .cancel }
        let navigationDecision = ElfPageNavigationPolicy.decision(
            forNavigationTo: destinationURL,
            isMainFrame: navigationAction.targetFrame?.isMainFrame ?? true,
            isUserClick: isUserClick(navigationAction, in: webView),
            windowToken: windowToken
        )
        switch navigationDecision {
        case .allow:
            return .allow
        case .refuse:
            return .cancel
        case let .offerToOpenInBrowser(openableURL):
            offerToOpenInBrowser(openableURL)
            return .cancel
        }
    }

    /// Only what WebKit can show; anything else would be a download.
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        navigationResponse.canShowMIMEType ? .allow : .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        pageStopped()
    }

    /// A link activation right after a real mouse-down in the page view
    /// (`ElfPageUserClickCheck`), never one the page's script made.
    private func isUserClick(_ navigationAction: WKNavigationAction, in webView: WKWebView) -> Bool {
        ElfPageUserClickCheck.isUserClick(
            isLinkActivation: navigationAction.navigationType == .linkActivated,
            lastMouseDownUptime: (webView as? ElfPageWebView)?.lastMouseDownUptime,
            nowUptime: ProcessInfo.processInfo.systemUptime
        )
    }

    /// window.open and target="_blank" never open a window. A web link the
    /// user clicked is offered to their browser, as in the page itself.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if isUserClick(navigationAction, in: webView),
           let destinationURL = navigationAction.request.url,
           case let .offerToOpenInBrowser(openableURL) = ElfPageNavigationPolicy.decision(
               forNavigationTo: destinationURL, isMainFrame: true, isUserClick: true, windowToken: windowToken
           ) {
            offerToOpenInBrowser(openableURL)
        }
        return nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        nil
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
        .deny
    }
}

// MARK: - The view

/// The page's web view, noting when the user last pressed the mouse in it,
/// so a link a script "clicks" isn't taken for the user's click.
final class ElfPageWebView: WKWebView {
    /// Seconds of system uptime (`NSEvent.timestamp`) of the last mouse-down.
    private(set) var lastMouseDownUptime: TimeInterval?

    override func mouseDown(with event: NSEvent) {
        lastMouseDownUptime = event.timestamp
        super.mouseDown(with: event)
    }
}

/// Hosts the page's web view (made by `ElfPageWindowModel`) in SwiftUI.
struct ElfPageSandboxView: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView {
        webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}
}
