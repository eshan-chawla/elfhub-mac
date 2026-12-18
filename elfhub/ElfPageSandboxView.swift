//
//  ElfPageSandboxView.swift
//  elfhub
//
//  The locked-down web view an Elf's page opens in. A page is the Elf's
//  content (it may have been steered by a web page or a file the Elf read),
//  so it runs with:
//    - no network: a content rule list blocks every load but the page's own
//      folder and images written into the page (ElfPageContentRules), and
//      peer connections (WebRTC), which no content rule can stop, are taken
//      away before the page's own script runs;
//    - no stored data: a non-persistent website data store, so nothing it
//      keeps (cookies, local storage, caches) outlives its window;
//    - no way back into elfhub: no script message handler, no scheme
//      handler, no script the app runs in it, no new windows, no file
//      pickers, no camera or microphone;
//    - its own folder only: WebKit may read the page's folder (or the page
//      alone, ElfHome.elfPage(forPath:)), and a navigation anywhere else is
//      refused (ElfPageNavigationPolicy).
//  Web content already runs in WebKit's own sandboxed process. Safe
//  Browsing is off, since it would look addresses up with a web service.
//

import AppKit
import CryptoKit
import SwiftUI
import WebKit

// MARK: - The sandbox

@MainActor
enum ElfPageSandbox {

    /// Taken away in every frame before the page's own script runs:
    /// a peer connection can reach a server the page names (its STUN or
    /// TURN address) without any load a content rule sees.
    static let peerConnectionRemovalScriptSource = """
    (function () {
      var removedNames = ["RTCPeerConnection", "webkitRTCPeerConnection", "RTCDataChannel", "RTCIceTransport"];
      for (var nameIndex = 0; nameIndex < removedNames.length; nameIndex++) {
        try { Object.defineProperty(window, removedNames[nameIndex], { value: undefined, writable: false, configurable: false }); } catch (error) {}
      }
    })();
    """

    /// Where compiled rule lists are kept: the temporary folder, never the
    /// app's own data, since a list is rebuilt from the page's folder.
    nonisolated static var defaultRuleListStoreFolderURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("elfhub-page-rules", isDirectory: true)
    }

    nonisolated static func makeRuleListStore(inFolder ruleStoreFolderURL: URL = defaultRuleListStoreFolderURL) -> WKContentRuleListStore? {
        try? FileManager.default.createDirectory(at: ruleStoreFolderURL, withIntermediateDirectories: true)
        return WKContentRuleListStore(url: ruleStoreFolderURL)
    }

    enum SandboxError: LocalizedError {
        case contentRulesUnavailable

        var errorDescription: String? {
            "This page couldn't be opened safely, so it wasn't opened."
        }
    }

    /// The page's content rule list, compiled by WebKit. A page never opens
    /// without it: a failure here means the page isn't shown.
    static func compileContentRuleList(for page: ElfPageLocation, ruleStore: WKContentRuleListStore? = makeRuleListStore()) async throws -> WKContentRuleList {
        guard let ruleStore else { throw SandboxError.contentRulesUnavailable }
        let ruleListJSON = ElfPageContentRules.ruleListJSON(for: page)
        let ruleListHash = SHA256.hash(data: Data(ruleListJSON.utf8)).map { String(format: "%02x", $0) }.joined()
        let ruleListIdentifier = "elfhub-page-" + ruleListHash.prefix(32)
        guard let compiledRuleList = try await ruleStore.compileContentRuleList(
            forIdentifier: ruleListIdentifier,
            encodedContentRuleList: ruleListJSON
        ) else { throw SandboxError.contentRulesUnavailable }
        return compiledRuleList
    }

    /// The web view's settings. Nothing is added to the user content
    /// controller but the content rules and the peer-connection removal.
    static func makeConfiguration(contentRuleList: WKContentRuleList) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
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
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
        return configuration
    }

    /// Opens the page with read access to its folder (or itself) only.
    static func load(_ page: ElfPageLocation, into webView: WKWebView) {
        webView.loadFileURL(page.pageFileURL, allowingReadAccessTo: page.readAccessURL)
    }
}

// MARK: - Navigation and the page's requests

/// Decides every navigation by `ElfPageNavigationPolicy` and refuses every
/// request a page can make of the app: a new window, a file picker, the
/// camera or microphone, a download.
@MainActor
final class ElfPageWebViewDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    private let page: ElfPageLocation
    private let offerToOpenInBrowser: (URL) -> Void
    private let pageStopped: () -> Void

    init(page: ElfPageLocation, offerToOpenInBrowser: @escaping (URL) -> Void, pageStopped: @escaping () -> Void) {
        self.page = page
        self.offerToOpenInBrowser = offerToOpenInBrowser
        self.pageStopped = pageStopped
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard !navigationAction.shouldPerformDownload, let destinationURL = navigationAction.request.url else { return .cancel }
        let navigationDecision = ElfPageNavigationPolicy.decision(
            forNavigationTo: destinationURL,
            isMainFrame: navigationAction.targetFrame?.isMainFrame ?? true,
            isUserClick: navigationAction.navigationType == .linkActivated,
            page: page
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

    /// window.open and target="_blank" never open a window. A web link the
    /// user clicked is offered to their browser, as in the page itself.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.navigationType == .linkActivated,
           let destinationURL = navigationAction.request.url,
           case let .offerToOpenInBrowser(openableURL) = ElfPageNavigationPolicy.decision(
               forNavigationTo: destinationURL, isMainFrame: true, isUserClick: true, page: page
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

/// Hosts the page's web view (made by `ElfPageWindowModel`) in SwiftUI.
struct ElfPageSandboxView: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView {
        webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}
}
