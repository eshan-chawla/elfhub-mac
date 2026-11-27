//
//  ExtensionBrowserPageSource.swift
//  elfhub
//
//  read_page and click_element through the browser extension: the page
//  read by the page itself (every control, its accessible name, the page's
//  own text), faster and more complete than Accessibility's tree. It is a
//  second BrowserPageSource beside AccessibilityBrowserPageSource and gives
//  the same map, in the same words, under the same rules:
//
//  - The same refusals first (elfhub, a blocklisted app or a private website
//    in front, not a browser: BrowserPageReadingRules), so the extension is
//    never even asked about such a page; then the extension's window must be
//    the focused one (its ping says so), the active tab's address (from the
//    ping) and the address the page map comes back with are checked against
//    the private websites again, and the latter must be the front window's
//    address as Accessibility sees it (ExtensionPageAddressMatching).
//  - The page's rects are CSS pixels in its viewport; the web area's frame
//    from Accessibility places them on screen at any zoom
//    (ExtensionPageGeometry).
//  - ExtensionPageMapBuilder (pure, tested) writes the extension's elements
//    in the Accessibility path's role and state words, never a password
//    field's value, only http(s) links, with the same limits.
//  - click_element asks the extension to scroll element N into view (it
//    never clicks: the click is still an ordinary one through
//    ScreenActionCoordinator) and refuses when what it finds isn't the
//    control that was listed.
//
//  CompositeBrowserPageSource picks: the extension when the browser in front
//  is connected, Accessibility when it isn't or the extension can't answer,
//  but never Accessibility after a privacy refusal; a click goes back to
//  the source that made the map.
//

import AppKit
import ApplicationServices
import Foundation

// MARK: - Seams

/// The app in front.
nonisolated struct ExtensionPageFrontApplication: Equatable, Sendable {
    let processIdentifier: pid_t
    let bundleIdentifier: String?
}

/// The front window's page as Accessibility sees it.
nonisolated struct ExtensionPageWebArea: Equatable, Sendable {
    /// The web area's AXURL (http or https only).
    let pageAddress: String?
    let frameInCoreGraphicsGlobalCoordinates: CGRect

    var pageHost: String? { BrowserPageMapBuilder.pageHost(fromWebAreaAddress: pageAddress) }
}

/// What the extension source needs from the Mac (faked in tests).
@MainActor
protocol ExtensionPageSourceEnvironment: AnyObject {
    var frontmostApplication: ExtensionPageFrontApplication? { get }
    var ourProcessIdentifier: pid_t { get }
    func isBlocklistedApp(bundleIdentifier: String?) -> Bool
    func isPrivate(host: String?) -> Bool
    func isFrontmostBrowserShowingPrivateWebsite() async -> Bool
    func frontWindowPageWebArea(processIdentifier: pid_t) async -> ExtensionPageWebArea?
}

/// What the extension source needs from the bridge (faked in tests).
@MainActor
protocol BrowserExtensionConnecting: AnyObject {
    func connections(forBrowserProcessIdentifier browserProcessIdentifier: pid_t) -> [BrowserExtensionConnectionInfo]
    func isConnectionOpen(_ connectionIdentifier: UUID) -> Bool
    func request(
        _ type: String,
        elementIdentifier: String?,
        on connectionIdentifier: UUID,
        timeoutSeconds: Double
    ) async throws -> [String: Any]
}

extension BrowserExtensionBridge: BrowserExtensionConnecting {}

/// What reading through the extension came to.
nonisolated enum ExtensionPageReadOutcome: Equatable, Sendable {
    /// The page, or a refusal that stands (no other source may try).
    case reading(BrowserPageReading)
    /// The extension couldn't answer for this page (not connected, no
    /// answer, another tab or profile): Accessibility may read it instead.
    case unavailable
}

@MainActor
protocol ExtensionBrowserPageReading: BrowserPageSource {
    func hasConnectionForFrontBrowser() -> Bool
    func readPageThroughExtension() async -> ExtensionPageReadOutcome
}

// MARK: - Geometry

nonisolated enum ExtensionPageGeometry {
    /// A rect in the page's viewport (CSS pixels) on screen: the web area
    /// is the viewport, so its width in points over the viewport's in CSS
    /// pixels is the zoom (1.5 at 150 %), whatever the display's scale.
    static func globalFrame(
        ofViewportRect viewportRect: CGRect,
        viewportWidthInCSSPixels: Double,
        webAreaFrameInCoreGraphicsGlobalCoordinates webAreaFrame: CGRect
    ) -> CGRect? {
        guard viewportWidthInCSSPixels > 0, webAreaFrame.width > 0 else { return nil }
        let pointsPerCSSPixel = webAreaFrame.width / CGFloat(viewportWidthInCSSPixels)
        return CGRect(
            x: webAreaFrame.minX + viewportRect.minX * pointsPerCSSPixel,
            y: webAreaFrame.minY + viewportRect.minY * pointsPerCSSPixel,
            width: viewportRect.width * pointsPerCSSPixel,
            height: viewportRect.height * pointsPerCSSPixel
        )
    }
}

// MARK: - Same page

/// Whether the extension's page is the one in the front window. The host
/// alone isn't enough: when the window in front is one the extension can't
/// see (incognito, another profile), Chrome answers for another window, and
/// that window can show another page of the same site.
nonisolated enum ExtensionPageAddressMatching {
    /// page_map.js cuts its address here, so a longer one is compared this far.
    static let extensionAddressLengthLimit = 2_000

    /// The same address without its fragment (a jump within the document);
    /// scheme and host compared without case.
    static func isSamePage(frontWindowAddress: String?, pageMapAddress: String?) -> Bool {
        guard let frontWindowAddress, let pageMapAddress,
              let frontWindowPage = comparableAddress(frontWindowAddress),
              let pageMapPage = comparableAddress(pageMapAddress) else { return false }
        return frontWindowPage == pageMapPage
    }

    private static func comparableAddress(_ address: String) -> String? {
        let addressAsTheExtensionSendsIt = String(address.prefix(extensionAddressLengthLimit))
        let addressWithoutFragment = addressAsTheExtensionSendsIt
            .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? ""
        guard !addressWithoutFragment.isEmpty else { return nil }
        // A cut can split a %-escape so the address no longer parses; then it
        // is compared exactly as it is.
        guard var addressComponents = URLComponents(string: addressWithoutFragment),
              let scheme = addressComponents.scheme, let host = addressComponents.host, !host.isEmpty else {
            return addressWithoutFragment
        }
        addressComponents.scheme = scheme.lowercased()
        addressComponents.host = host.lowercased()
        return addressComponents.string
    }
}

// MARK: - Page map

/// One listed element as the extension knows it, to find it again.
nonisolated struct ExtensionPageElementEntry: Equatable, Sendable {
    /// Its data-elfhub-id.
    let extensionElementIdentifier: String
    /// Its role and name as the extension gave them (compared again before a click).
    let extensionRole: String
    let name: String?
}

nonisolated struct ExtensionPageMapBuild {
    let pageMap: BrowserPageMap
    /// Element N is `elementEntries[N - 1]`.
    let elementEntries: [ExtensionPageElementEntry]
    let viewportWidthInCSSPixels: Double
    /// page_map.js's random token for the document it read (nil when it sent none).
    let documentToken: String?
}

nonisolated enum ExtensionPageMapBuilder {
    /// page_map.js lists at most this many; a list that long had more.
    static let extensionElementLimit = 1_000

    /// The map, or nil when the payload isn't a page map (no viewport or
    /// element list). Elements without an id or a rect are left out.
    static func build(fromPageMapPayload payload: [String: Any], webAreaFrame: CGRect, mapIdentifier: UUID = UUID()) -> ExtensionPageMapBuild? {
        guard let viewport = payload["viewport"] as? [String: Any],
              let viewportWidthInCSSPixels = numberValue(viewport["width"]), viewportWidthInCSSPixels > 0,
              let rawElements = payload["elements"] as? [Any] else { return nil }

        var listedElements: [BrowserPageElement] = []
        var elementEntries: [ExtensionPageElementEntry] = []
        var hasMoreThanListed = rawElements.count >= extensionElementLimit
        for rawElement in rawElements {
            guard let elementFields = rawElement as? [String: Any],
                  let extensionElementIdentifier = nonEmptyText(elementFields["id"] as? String),
                  let viewportRect = rect(from: elementFields["rect"]),
                  let globalFrame = ExtensionPageGeometry.globalFrame(
                      ofViewportRect: viewportRect,
                      viewportWidthInCSSPixels: viewportWidthInCSSPixels,
                      webAreaFrameInCoreGraphicsGlobalCoordinates: webAreaFrame
                  ) else { continue }
            guard listedElements.count < BrowserPageReadingRules.maximumListedElements else {
                hasMoreThanListed = true
                break
            }
            let extensionRole = (elementFields["role"] as? String ?? "").lowercased()
            let isPassword = elementFields["isPassword"] as? Bool == true
            let roleName = roleName(
                forExtensionRole: extensionRole,
                tagName: (elementFields["tagName"] as? String ?? "").lowercased(),
                isPassword: isPassword
            )
            let name = shortText(elementFields["name"] as? String)
            listedElements.append(BrowserPageElement(
                number: listedElements.count + 1,
                roleName: roleName,
                name: name,
                // As on the Accessibility path, only a link has an address.
                linkAddress: roleName == "link" ? AccessibilitySnapshotter.webAddressText(from: elementFields["href"] as? String) : nil,
                stateText: stateText(
                    roleName: roleName,
                    isPassword: isPassword,
                    checked: elementFields["checked"] as? Bool,
                    value: elementFields["value"] as? String
                ),
                isEnabled: elementFields["disabled"] as? Bool != true,
                frameInCoreGraphicsGlobalCoordinates: globalFrame
            ))
            elementEntries.append(ExtensionPageElementEntry(
                extensionElementIdentifier: extensionElementIdentifier,
                extensionRole: extensionRole,
                name: name
            ))
        }

        let headings = ((payload["headings"] as? [Any]) ?? [])
            .compactMap { shortText($0 as? String) }
            .prefix(BrowserPageReadingRules.maximumHeadings)
        let mainText = (payload["text"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(BrowserPageReadingRules.maximumMainTextPieceCharacters)
        let pageMap = BrowserPageMap(
            mapIdentifier: mapIdentifier,
            pageHost: BrowserPageMapBuilder.pageHost(fromWebAreaAddress: payload["url"] as? String),
            pageTitle: shortText(payload["title"] as? String),
            headings: Array(headings),
            mainText: String(mainText),
            elements: listedElements,
            hasMoreThanListed: hasMoreThanListed,
            pageFrameInCoreGraphicsGlobalCoordinates: webAreaFrame
        )
        return ExtensionPageMapBuild(
            pageMap: pageMap,
            elementEntries: elementEntries,
            viewportWidthInCSSPixels: viewportWidthInCSSPixels,
            documentToken: nonEmptyText(payload["documentToken"] as? String)
        )
    }

    /// The controls list's word for an element the extension found (the
    /// words Accessibility's roles get in AccessibilitySnapshotFormatter).
    static func roleName(forExtensionRole extensionRole: String, tagName: String, isPassword: Bool) -> String {
        switch extensionRole {
        case "link": return "link"
        case "button": return "button"
        case "textbox":
            if isPassword { return "password field" }
            return tagName == "textarea" ? "text area" : "text field"
        case "searchbox": return isPassword ? "password field" : "search field"
        case "checkbox", "switch": return "checkbox"
        case "radio": return "radio button"
        // A <select> is a pop-up menu; a typed-in combobox is a combo box.
        case "combobox": return tagName == "select" ? "pop-up menu" : "combo box"
        case "listbox": return "pop-up menu"
        case "tab": return "tab"
        case "menuitem", "option": return "menu item"
        case "slider": return "slider"
        default:
            // A page's own role on a native control ("treeitem"): its word,
            // when it is one (the formatter cleans it as page text anyway).
            let isPlainWord = !extensionRole.isEmpty && extensionRole.count <= 30
                && extensionRole.allSatisfy { $0 >= "a" && $0 <= "z" }
            return isPlainWord ? extensionRole : "button"
        }
    }

    /// The Accessibility path's state words; never a password field's value.
    static func stateText(roleName: String, isPassword: Bool, checked: Bool?, value: String?) -> String? {
        guard !isPassword else { return nil }
        switch roleName {
        case "checkbox", "radio button":
            return checked.map { isChecked in isChecked ? "(checked)" : "(not checked)" }
        case "text field", "text area", "search field", "combo box", "pop-up menu", "slider":
            guard let value else { return nil }
            let shortenedValue = String(value.prefix(BrowserPageReadingRules.maximumShortTextCharacters))
            return nonEmptyText(value) == nil ? "(empty)" : "= “\(shortenedValue)”"
        default:
            return nil
        }
    }

    /// A name, heading or title: trimmed, nil when empty, cut to 2,000.
    static func shortText(_ text: String?) -> String? {
        nonEmptyText(text).map { String($0.prefix(BrowserPageReadingRules.maximumShortTextCharacters)) }
    }

    static func rect(from rectValue: Any?) -> CGRect? {
        guard let rectFields = rectValue as? [String: Any],
              let originX = numberValue(rectFields["x"]), let originY = numberValue(rectFields["y"]),
              let width = numberValue(rectFields["width"]), let height = numberValue(rectFields["height"]),
              [originX, originY, width, height].allSatisfy(\.isFinite) else { return nil }
        return CGRect(x: originX, y: originY, width: width, height: height)
    }

    /// A JSON number (JSONSerialization gives NSNumber; tests may give Swift numbers).
    static func numberValue(_ value: Any?) -> Double? {
        switch value {
        case let doubleValue as Double: return doubleValue
        case let floatValue as CGFloat: return Double(floatValue)
        case let integerValue as Int: return Double(integerValue)
        case let numberValue as NSNumber: return numberValue.doubleValue
        default: return nil
        }
    }

    private static func nonEmptyText(_ text: String?) -> String? {
        guard let trimmedText = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedText.isEmpty else { return nil }
        return trimmedText
    }
}

// MARK: - The source

@MainActor
final class ExtensionBrowserPageSource: ExtensionBrowserPageReading {
    /// A ping is quick; a slow one means the extension isn't really there.
    static let pingTimeoutSeconds = 2.0
    /// The extension gives up on a request after 5 s and says so; this
    /// leaves room for that answer to arrive.
    static let pageRequestTimeoutSeconds = 6.0
    static let elementNotFoundError = "element not found"

    private let bridge: BrowserExtensionConnecting
    private let environment: ExtensionPageSourceEnvironment

    /// The latest map's elements as the extension knows them, so element N
    /// of that map (and only that map) can be found again.
    private struct LatestMapLookup {
        let mapIdentifier: UUID
        let connectionIdentifier: UUID
        let browserProcessIdentifier: pid_t
        /// The page's address, which the front window must still show.
        let pageAddress: String?
        let elementEntries: [ExtensionPageElementEntry]
        let viewportWidthInCSSPixels: Double
        /// The document the map was read from (see frameAfterBringingIntoView).
        let documentToken: String?
    }
    private var latestMapLookup: LatestMapLookup?

    init(bridge: BrowserExtensionConnecting, environment: ExtensionPageSourceEnvironment) {
        self.bridge = bridge
        self.environment = environment
    }

    func hasConnectionForFrontBrowser() -> Bool {
        guard let frontmostApplication = environment.frontmostApplication else { return false }
        return !bridge.connections(forBrowserProcessIdentifier: frontmostApplication.processIdentifier).isEmpty
    }

    func readPage() async -> BrowserPageReading {
        switch await readPageThroughExtension() {
        case let .reading(reading): return reading
        case .unavailable: return .notRead(reason: BrowserPageReadingRules.couldNotReadReason)
        }
    }

    func readPageThroughExtension() async -> ExtensionPageReadOutcome {
        latestMapLookup = nil
        guard let frontmostApplication = environment.frontmostApplication else { return .unavailable }
        let bundleIdentifier = frontmostApplication.bundleIdentifier
        if let refusalReason = await BrowserPageReadingRules.refusalReason(
            isElfhubInFront: frontmostApplication.processIdentifier == environment.ourProcessIdentifier,
            isBlocklistedApp: environment.isBlocklistedApp(bundleIdentifier: bundleIdentifier),
            isBrowser: AccessibilityElementLocator.isBrowser(bundleIdentifier: bundleIdentifier),
            isShowingPrivateWebsite: { await self.environment.isFrontmostBrowserShowingPrivateWebsite() }
        ) {
            return .reading(.notRead(reason: refusalReason))
        }

        let browserProcessIdentifier = frontmostApplication.processIdentifier
        guard let chosenConnection = await chosenConnection(forBrowserProcessIdentifier: browserProcessIdentifier) else {
            return .unavailable
        }
        // The active tab's address is used for this check only (never kept
        // or logged): a private website's page isn't even asked for.
        if environment.isPrivate(host: chosenConnection.activeTabHost) {
            return .reading(.notRead(reason: BrowserPageReadingRules.keptPrivateReason))
        }

        guard let pageMapPayload = try? await bridge.request(
            "pageMap",
            elementIdentifier: nil,
            on: chosenConnection.connectionIdentifier,
            timeoutSeconds: Self.pageRequestTimeoutSeconds
        ) else { return .unavailable }

        // The tab may have moved on since the checks above.
        let returnedPageHost = BrowserPageMapBuilder.pageHost(fromWebAreaAddress: pageMapPayload["url"] as? String)
        if environment.isPrivate(host: returnedPageHost) {
            return .reading(.notRead(reason: BrowserPageReadingRules.keptPrivateReason))
        }
        // The page must be the front window's (not another window's, tab's
        // or profile's, even of the same site), and its frame places the
        // elements on screen.
        let returnedPageAddress = pageMapPayload["url"] as? String
        guard returnedPageHost != nil,
              let frontPageWebArea = await environment.frontWindowPageWebArea(processIdentifier: browserProcessIdentifier),
              ExtensionPageAddressMatching.isSamePage(
                  frontWindowAddress: frontPageWebArea.pageAddress,
                  pageMapAddress: returnedPageAddress
              ),
              !frontPageWebArea.frameInCoreGraphicsGlobalCoordinates.isEmpty,
              let pageMapBuild = ExtensionPageMapBuilder.build(
                  fromPageMapPayload: pageMapPayload,
                  webAreaFrame: frontPageWebArea.frameInCoreGraphicsGlobalCoordinates
              ) else { return .unavailable }

        latestMapLookup = LatestMapLookup(
            mapIdentifier: pageMapBuild.pageMap.mapIdentifier,
            connectionIdentifier: chosenConnection.connectionIdentifier,
            browserProcessIdentifier: browserProcessIdentifier,
            pageAddress: returnedPageAddress,
            elementEntries: pageMapBuild.elementEntries,
            viewportWidthInCSSPixels: pageMapBuild.viewportWidthInCSSPixels,
            documentToken: pageMapBuild.documentToken
        )
        return .reading(.page(pageMapBuild.pageMap))
    }

    private struct ChosenConnection {
        let connectionIdentifier: UUID
        let activeTabHost: String?
    }

    /// The one connection whose browser window is focused (a browser has one
    /// per profile). Each is pinged; one that doesn't answer isn't used.
    /// Focus is needed even with a single connection: when the window in
    /// front is one the extension can't see (incognito, another profile),
    /// Chrome answers for the last window it can see, which isn't focused.
    private func chosenConnection(forBrowserProcessIdentifier browserProcessIdentifier: pid_t) async -> ChosenConnection? {
        let candidateConnections = bridge.connections(forBrowserProcessIdentifier: browserProcessIdentifier)
        guard !candidateConnections.isEmpty else { return nil }
        var answeredConnections: [(connection: ChosenConnection, isBrowserWindowFocused: Bool)] = []
        for candidateConnection in candidateConnections {
            guard let pingResponse = try? await bridge.request(
                "ping",
                elementIdentifier: nil,
                on: candidateConnection.connectionIdentifier,
                timeoutSeconds: Self.pingTimeoutSeconds
            ) else { continue }
            answeredConnections.append((
                ChosenConnection(
                    connectionIdentifier: candidateConnection.connectionIdentifier,
                    activeTabHost: BrowserPageMapBuilder.pageHost(fromWebAreaAddress: pingResponse["url"] as? String)
                ),
                pingResponse["browserWindowFocused"] as? Bool == true
            ))
        }
        let focusedConnections = answeredConnections.filter(\.isBrowserWindowFocused)
        return focusedConnections.count == 1 ? focusedConnections[0].connection : nil
    }

    func frameAfterBringingIntoView(elementNumber: Int, in pageMap: BrowserPageMap) async -> BrowserPageElementFrameLookup {
        // Only the latest map's numbers mean anything; the same browser must
        // still be in front, connected, showing the same page (host and address).
        guard let latestMapLookup, latestMapLookup.mapIdentifier == pageMap.mapIdentifier,
              let pageElement = pageMap.elements.first(where: { $0.number == elementNumber }),
              latestMapLookup.elementEntries.indices.contains(elementNumber - 1),
              bridge.isConnectionOpen(latestMapLookup.connectionIdentifier),
              environment.frontmostApplication?.processIdentifier == latestMapLookup.browserProcessIdentifier,
              let frontPageWebArea = await environment.frontWindowPageWebArea(processIdentifier: latestMapLookup.browserProcessIdentifier),
              frontPageWebArea.pageHost == pageMap.pageHost,
              ExtensionPageAddressMatching.isSamePage(
                  frontWindowAddress: frontPageWebArea.pageAddress,
                  pageMapAddress: latestMapLookup.pageAddress
              ),
              !frontPageWebArea.frameInCoreGraphicsGlobalCoordinates.isEmpty else { return .pageChanged }
        let elementEntry = latestMapLookup.elementEntries[elementNumber - 1]

        let scrollResponse: [String: Any]
        do {
            scrollResponse = try await bridge.request(
                "scrollIntoView",
                elementIdentifier: elementEntry.extensionElementIdentifier,
                on: latestMapLookup.connectionIdentifier,
                timeoutSeconds: Self.pageRequestTimeoutSeconds
            )
        } catch {
            // "element not found", a closed connection or no answer: the
            // page isn't the one that was read any more.
            return .pageChanged
        }

        // Ids restart with every document, so another page on the same host
        // (or the same page loaded again) can have the same id on the same
        // kind of control: only the very document that was read will do.
        guard let mapDocumentToken = latestMapLookup.documentToken,
              let foundDocumentToken = scrollResponse["documentToken"] as? String,
              foundDocumentToken == mapDocumentToken else { return .pageChanged }

        // A page can set or copy data-elfhub-id, so the element found must
        // still be the control that was listed.
        let foundRole = (scrollResponse["role"] as? String ?? "").lowercased()
        let foundName = ExtensionPageMapBuilder.shortText(scrollResponse["name"] as? String)
        guard foundRole == elementEntry.extensionRole, foundName == elementEntry.name,
              let viewportRect = ExtensionPageMapBuilder.rect(from: scrollResponse["rect"]) else { return .pageChanged }

        let viewportWidthInCSSPixels = (scrollResponse["viewport"] as? [String: Any])
            .flatMap { ExtensionPageMapBuilder.numberValue($0["width"]) }
            ?? latestMapLookup.viewportWidthInCSSPixels
        guard let elementFrame = ExtensionPageGeometry.globalFrame(
            ofViewportRect: viewportRect,
            viewportWidthInCSSPixels: viewportWidthInCSSPixels,
            webAreaFrameInCoreGraphicsGlobalCoordinates: frontPageWebArea.frameInCoreGraphicsGlobalCoordinates
        ) else { return .pageChanged }

        // The same rule as Accessibility's: centre inside the page's visible
        // area, and the element itself on top there.
        let placement = BrowserPageElementPlacement(
            pageHost: frontPageWebArea.pageHost,
            visiblePageFrameInCoreGraphicsGlobalCoordinates: frontPageWebArea.frameInCoreGraphicsGlobalCoordinates,
            elementFrameInCoreGraphicsGlobalCoordinates: elementFrame,
            roleName: pageElement.roleName,
            name: pageElement.name,
            isOnTopAtItsCentre: scrollResponse["isOnTop"] as? Bool == true
        )
        guard BrowserPageElementClickRules.isInView(placement) else { return .couldNotBeScrolledIntoView }
        // The extension scrolls only an element that wasn't in view.
        return .inView(
            frameInCoreGraphicsGlobalCoordinates: elementFrame,
            wasScrolledIntoView: scrollResponse["wasScrolled"] as? Bool ?? true
        )
    }
}

// MARK: - The real Mac

@MainActor
final class LiveExtensionPageSourceEnvironment: ExtensionPageSourceEnvironment {
    var frontmostApplication: ExtensionPageFrontApplication? {
        NSWorkspace.shared.frontmostApplication.map { runningApplication in
            ExtensionPageFrontApplication(
                processIdentifier: runningApplication.processIdentifier,
                bundleIdentifier: runningApplication.bundleIdentifier
            )
        }
    }

    var ourProcessIdentifier: pid_t { ProcessInfo.processInfo.processIdentifier }

    func isBlocklistedApp(bundleIdentifier: String?) -> Bool {
        ScreenCapturePrivacyBlocklist.shared.isBlocked(bundleIdentifier: bundleIdentifier)
    }

    func isPrivate(host: String?) -> Bool {
        PrivateWebsiteList.shared.isPrivate(host: host)
    }

    func isFrontmostBrowserShowingPrivateWebsite() async -> Bool {
        await PrivateWebsiteList.isFrontmostBrowserShowingPrivateWebsite()
    }

    func frontWindowPageWebArea(processIdentifier: pid_t) async -> ExtensionPageWebArea? {
        await Task.detached(priority: .userInitiated) {
            Self.frontWindowPageWebAreaSynchronously(processIdentifier: processIdentifier)
        }.value
    }

    /// The front window's page found as read_page's walk finds it (the
    /// largest web area), with its address and frame.
    nonisolated private static func frontWindowPageWebAreaSynchronously(processIdentifier: pid_t) -> ExtensionPageWebArea? {
        guard AXIsProcessTrusted() else { return nil }
        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        AXUIElementSetMessagingTimeout(applicationElement, AccessibilityElementLocator.messagingTimeoutInSeconds)
        // Chromium browsers only show their page to Accessibility once asked.
        AccessibilitySnapshotter.enableManualAccessibilityOnce(applicationElement: applicationElement, processIdentifier: processIdentifier)
        let accessibilityTreeWalker = AccessibilitySnapshotter.accessibilityTreeWalker()
        guard let windowElement = AccessibilitySnapshotter.focusedWindowElement(of: applicationElement),
              let pageWebArea = accessibilityTreeWalker.pageWebArea(in: windowElement),
              let pageWebAreaElement = accessibilityTreeWalker.readNode(pageWebArea)?.element else { return nil }
        return ExtensionPageWebArea(
            pageAddress: pageWebAreaElement.linkAddress,
            frameInCoreGraphicsGlobalCoordinates: pageWebAreaElement.frameInCoreGraphicsGlobalCoordinates
        )
    }
}

// MARK: - Extension first, Accessibility as the fallback

@MainActor
final class CompositeBrowserPageSource: BrowserPageSource {
    private let extensionSource: ExtensionBrowserPageReading
    private let accessibilitySource: BrowserPageSource
    /// The latest map and the source that made it (clicks go back to it).
    private var latestMapSource: (mapIdentifier: UUID, source: BrowserPageSource)?

    init(extensionSource: ExtensionBrowserPageReading? = nil, accessibilitySource: BrowserPageSource? = nil) {
        self.extensionSource = extensionSource ?? ExtensionBrowserPageSource(
            bridge: BrowserExtensionBridge.shared,
            environment: LiveExtensionPageSourceEnvironment()
        )
        self.accessibilitySource = accessibilitySource ?? AccessibilityBrowserPageSource()
    }

    func readPage() async -> BrowserPageReading {
        latestMapSource = nil
        if extensionSource.hasConnectionForFrontBrowser() {
            switch await extensionSource.readPageThroughExtension() {
            case let .reading(reading):
                // A refusal stands: a private page is read by neither source.
                if case let .page(pageMap) = reading {
                    latestMapSource = (pageMap.mapIdentifier, extensionSource)
                }
                return reading
            case .unavailable:
                break
            }
        }
        let reading = await accessibilitySource.readPage()
        if case let .page(pageMap) = reading {
            latestMapSource = (pageMap.mapIdentifier, accessibilitySource)
        }
        return reading
    }

    func frameAfterBringingIntoView(elementNumber: Int, in pageMap: BrowserPageMap) async -> BrowserPageElementFrameLookup {
        guard let latestMapSource, latestMapSource.mapIdentifier == pageMap.mapIdentifier else { return .pageChanged }
        return await latestMapSource.source.frameAfterBringingIntoView(elementNumber: elementNumber, in: pageMap)
    }
}
