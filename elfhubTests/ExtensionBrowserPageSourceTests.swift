//
//  ExtensionBrowserPageSourceTests.swift
//  elfhubTests
//
//  read_page and click_element through the browser extension, with the
//  bridge and the Mac faked (never a real browser, socket or Accessibility):
//  the page's CSS-pixel rects placed on screen through the web area's frame
//  (any zoom), the extension's page map turned into read_page's map (the
//  same role words, state words and limits as the Accessibility path; a
//  password field never with a value; only http(s) links), the same
//  refusals as the Accessibility source plus a re-check of the URL the
//  extension returns, the focused connection chosen when a browser has
//  several, element N found again for a click, and the composite source
//  falling back to Accessibility only when the extension can't answer.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

// MARK: - Geometry

struct ExtensionPageGeometryTests {

    @Test func atOneHundredPercentACSSPixelIsAPointFromTheWebAreasCorner() {
        let globalFrame = ExtensionPageGeometry.globalFrame(
            ofViewportRect: CGRect(x: 10, y: 20, width: 30, height: 40),
            viewportWidthInCSSPixels: 1200,
            webAreaFrameInCoreGraphicsGlobalCoordinates: CGRect(x: 100, y: 200, width: 1200, height: 700)
        )
        #expect(globalFrame == CGRect(x: 110, y: 220, width: 30, height: 40))
    }

    @Test func atOneHundredFiftyPercentEachCSSPixelIsOneAndAHalfPoints() {
        // 1200 points wide showing 800 CSS pixels: zoomed to 150 %.
        let globalFrame = ExtensionPageGeometry.globalFrame(
            ofViewportRect: CGRect(x: 10, y: 20, width: 30, height: 40),
            viewportWidthInCSSPixels: 800,
            webAreaFrameInCoreGraphicsGlobalCoordinates: CGRect(x: 1728, y: -300, width: 1200, height: 700)
        )
        #expect(globalFrame == CGRect(x: 1743, y: -270, width: 45, height: 60))
    }

    @Test func noViewportWidthPlacesNothing() {
        #expect(ExtensionPageGeometry.globalFrame(
            ofViewportRect: CGRect(x: 0, y: 0, width: 10, height: 10),
            viewportWidthInCSSPixels: 0,
            webAreaFrameInCoreGraphicsGlobalCoordinates: CGRect(x: 0, y: 0, width: 100, height: 100)
        ) == nil)
    }
}

struct ExtensionPageAddressMatchingTests {

    @Test func theSameAddressWithoutItsFragmentIsTheSamePage() {
        #expect(ExtensionPageAddressMatching.isSamePage(
            frontWindowAddress: "https://jobs.apple.com/en-us/search?team=ai#top",
            pageMapAddress: "https://jobs.apple.com/en-us/search?team=ai"
        ))
        #expect(ExtensionPageAddressMatching.isSamePage(
            frontWindowAddress: "https://Jobs.Apple.com/en-us/search",
            pageMapAddress: "https://jobs.apple.com/en-us/search#results"
        ))
    }

    @Test func anotherPathQueryOrSchemeIsAnotherPage() {
        #expect(!ExtensionPageAddressMatching.isSamePage(
            frontWindowAddress: "https://jobs.apple.com/en-us/details/1",
            pageMapAddress: "https://jobs.apple.com/en-us/search"
        ))
        #expect(!ExtensionPageAddressMatching.isSamePage(
            frontWindowAddress: "https://jobs.apple.com/en-us/search?team=hw",
            pageMapAddress: "https://jobs.apple.com/en-us/search?team=ai"
        ))
        #expect(!ExtensionPageAddressMatching.isSamePage(
            frontWindowAddress: "http://jobs.apple.com/en-us/search",
            pageMapAddress: "https://jobs.apple.com/en-us/search"
        ))
        #expect(!ExtensionPageAddressMatching.isSamePage(frontWindowAddress: nil, pageMapAddress: "https://jobs.apple.com/"))
        #expect(!ExtensionPageAddressMatching.isSamePage(frontWindowAddress: "https://jobs.apple.com/", pageMapAddress: nil))
    }

    @Test func aVeryLongAddressIsComparedAsFarAsTheExtensionSendsIt() {
        // page_map.js cuts the address at 2,000 characters; Accessibility gives it whole.
        let longAddress = "https://jobs.apple.com/search?q=" + String(repeating: "a", count: 3_000)
        #expect(ExtensionPageAddressMatching.isSamePage(
            frontWindowAddress: longAddress,
            pageMapAddress: String(longAddress.prefix(2_000))
        ))
    }
}

// MARK: - Page map

/// A page map payload as page_map.js sends it.
private func pageMapPayload(
    url: String = "https://jobs.apple.com/en-us/search?team=ai",
    title: String = "Jobs at Apple",
    viewportWidth: Double = 1200,
    elements: [[String: Any]],
    headings: [String] = ["Search jobs"],
    text: String = "Find your role.",
    truncated: Bool = false,
    documentToken: String? = "document-1"
) -> [String: Any] {
    var payload: [String: Any] = [
        "id": "request-1", "ok": true,
        "url": url, "title": title,
        "viewport": ["width": viewportWidth, "height": 700],
        "devicePixelRatio": 2,
        "elements": elements,
        "headings": headings,
        "text": text,
        "truncated": truncated,
    ]
    payload["documentToken"] = documentToken
    return payload
}

private func pageElementPayload(
    id: String,
    role: String,
    name: String,
    tagName: String = "div",
    extraFields: [String: Any] = [:],
    rect: CGRect = CGRect(x: 10, y: 20, width: 100, height: 30)
) -> [String: Any] {
    var element: [String: Any] = [
        "id": id, "role": role, "name": name, "tagName": tagName,
        "rect": ["x": rect.origin.x, "y": rect.origin.y, "width": rect.width, "height": rect.height],
    ]
    for (fieldName, fieldValue) in extraFields { element[fieldName] = fieldValue }
    return element
}

private let webAreaFrame = CGRect(x: 0, y: 100, width: 1200, height: 700)

/// The front window's web area as Accessibility reads it: its address (AXURL) and frame.
private func frontWebArea(address: String) -> ExtensionPageWebArea {
    ExtensionPageWebArea(pageAddress: address, frameInCoreGraphicsGlobalCoordinates: webAreaFrame)
}

struct ExtensionPageMapBuilderTests {

    private func build(_ payload: [String: Any]) throws -> ExtensionPageMapBuild {
        try #require(ExtensionPageMapBuilder.build(fromPageMapPayload: payload, webAreaFrame: webAreaFrame, mapIdentifier: UUID()))
    }

    @Test func rolesBecomeTheControlsListsWords() {
        func words(_ role: String, tagName: String = "div", isPassword: Bool = false) -> String {
            ExtensionPageMapBuilder.roleName(forExtensionRole: role, tagName: tagName, isPassword: isPassword)
        }
        #expect(words("link", tagName: "a") == "link")
        #expect(words("button", tagName: "button") == "button")
        #expect(words("textbox", tagName: "input") == "text field")
        #expect(words("textbox", tagName: "textarea") == "text area")
        #expect(words("textbox", tagName: "input", isPassword: true) == "password field")
        #expect(words("searchbox", tagName: "input") == "search field")
        #expect(words("checkbox", tagName: "input") == "checkbox")
        #expect(words("switch") == "checkbox")
        #expect(words("radio", tagName: "input") == "radio button")
        #expect(words("combobox", tagName: "select") == "pop-up menu")
        #expect(words("combobox", tagName: "input") == "combo box")
        #expect(words("listbox", tagName: "select") == "pop-up menu")
        #expect(words("tab") == "tab")
        #expect(words("menuitem") == "menu item")
        #expect(words("option") == "menu item")
        #expect(words("slider", tagName: "input") == "slider")
    }

    @Test func elementsAreNumberedInOrderWithNamesStatesAndScreenFrames() throws {
        let built = try build(pageMapPayload(elements: [
            pageElementPayload(id: "e1", role: "link", name: "Open roles", tagName: "a",
                               extraFields: ["href": "https://jobs.apple.com/roles"]),
            pageElementPayload(id: "e2", role: "textbox", name: "Search", tagName: "input", extraFields: ["value": "swift"]),
            pageElementPayload(id: "e3", role: "textbox", name: "Note", tagName: "textarea", extraFields: ["value": ""]),
            pageElementPayload(id: "e7", role: "checkbox", name: "Remote", tagName: "input", extraFields: ["checked": true]),
            pageElementPayload(id: "e8", role: "radio", name: "Full time", tagName: "input", extraFields: ["checked": false]),
            pageElementPayload(id: "e9", role: "button", name: "Apply", tagName: "button", extraFields: ["disabled": true],
                               rect: CGRect(x: 600, y: 650, width: 80, height: 20)),
        ]))
        let pageMap = built.pageMap
        #expect(pageMap.elements.map(\.number) == [1, 2, 3, 4, 5, 6])
        #expect(pageMap.elements.map(\.roleName) == ["link", "text field", "text area", "checkbox", "radio button", "button"])
        #expect(pageMap.elements.map(\.name) == ["Open roles", "Search", "Note", "Remote", "Full time", "Apply"])
        #expect(pageMap.elements.map(\.stateText) == [nil, "= “swift”", "(empty)", "(checked)", "(not checked)", nil])
        #expect(pageMap.elements[0].linkAddress == "https://jobs.apple.com/roles")
        #expect(pageMap.elements.map(\.isEnabled) == [true, true, true, true, true, false])
        #expect(pageMap.elements[0].frameInCoreGraphicsGlobalCoordinates == CGRect(x: 10, y: 120, width: 100, height: 30))
        #expect(pageMap.elements[5].frameInCoreGraphicsGlobalCoordinates == CGRect(x: 600, y: 750, width: 80, height: 20))
        #expect(built.elementEntries.map(\.extensionElementIdentifier) == ["e1", "e2", "e3", "e7", "e8", "e9"])

        #expect(pageMap.pageHost == "jobs.apple.com")
        #expect(pageMap.pageTitle == "Jobs at Apple")
        #expect(pageMap.headings == ["Search jobs"])
        #expect(pageMap.mainText == "Find your role.")
        #expect(pageMap.pageFrameInCoreGraphicsGlobalCoordinates == webAreaFrame)
        #expect(!pageMap.hasMoreThanListed)
    }

    @Test func aPasswordFieldNeverCarriesAValue() throws {
        // The extension never sends one; even if a page's could, it is dropped.
        let built = try build(pageMapPayload(elements: [
            pageElementPayload(id: "e1", role: "textbox", name: "Password", tagName: "input",
                               extraFields: ["isPassword": true, "value": "hunter2"]),
        ]))
        let passwordElement = try #require(built.pageMap.elements.first)
        #expect(passwordElement.roleName == "password field")
        #expect(passwordElement.stateText == nil)
        #expect(!String(describing: built.pageMap).contains("hunter2"))
    }

    @Test func onlyWebLinksKeepTheirAddress() throws {
        let built = try build(pageMapPayload(elements: [
            pageElementPayload(id: "e1", role: "link", name: "Mail", tagName: "a", extraFields: ["href": "mailto:jobs@apple.com"]),
            pageElementPayload(id: "e2", role: "link", name: "Run", tagName: "a", extraFields: ["href": "javascript:alert(1)"]),
            pageElementPayload(id: "e3", role: "link", name: "Plain", tagName: "a", extraFields: ["href": "http://example.com/a"]),
            pageElementPayload(id: "e4", role: "button", name: "As button", tagName: "a", extraFields: ["href": "https://example.com/b"]),
        ]))
        #expect(built.pageMap.elements.map(\.linkAddress) == [nil, nil, "http://example.com/a", nil])
    }

    @Test func atMostFourHundredAreListedThenMoreIsSaid() throws {
        let fourHundredAndOne = (1...401).map { elementNumber in
            pageElementPayload(id: "e\(elementNumber)", role: "button", name: "Button \(elementNumber)", tagName: "button")
        }
        let built = try build(pageMapPayload(elements: fourHundredAndOne))
        #expect(built.pageMap.elements.count == 400)
        #expect(built.pageMap.elements.last?.number == 400)
        #expect(built.elementEntries.count == 400)
        #expect(built.pageMap.hasMoreThanListed)
    }

    @Test func truncatedTextAloneIsNotMoreElements() throws {
        // The extension says "truncated" when only its text was cut.
        let fewElements = try build(pageMapPayload(elements: [
            pageElementPayload(id: "e1", role: "button", name: "Go", tagName: "button"),
        ], truncated: true))
        #expect(!fewElements.pageMap.hasMoreThanListed)

        // Its element cap (1,000) reached means there were more.
        let atTheExtensionsCap = (1...1000).map { elementNumber in
            pageElementPayload(id: "e\(elementNumber)", role: "button", name: "B\(elementNumber)", tagName: "button")
        }
        #expect(try build(pageMapPayload(elements: atTheExtensionsCap, truncated: true)).pageMap.hasMoreThanListed)
    }

    @Test func textAndNamesAreCutAsTheAccessibilityPathCutsThem() throws {
        let longText = String(repeating: "a", count: 30_000)
        let longName = String(repeating: "n", count: 3_000)
        let built = try build(pageMapPayload(
            elements: [pageElementPayload(id: "e1", role: "textbox", name: longName, tagName: "input", extraFields: ["value": longName])],
            headings: [longName],
            text: longText
        ))
        #expect(built.pageMap.mainText.count == BrowserPageReadingRules.maximumMainTextPieceCharacters)
        #expect(built.pageMap.headings.first?.count == BrowserPageReadingRules.maximumShortTextCharacters)
        #expect(built.pageMap.elements.first?.name?.count == BrowserPageReadingRules.maximumShortTextCharacters)
        #expect((built.pageMap.elements.first?.stateText?.count ?? 0) <= BrowserPageReadingRules.maximumShortTextCharacters + 4)
    }

    @Test func elementsWithoutAnIdOrARectAreLeftOutAndAMalformedMapIsNone() throws {
        let built = try build(pageMapPayload(elements: [
            ["role": "button", "name": "No id", "rect": ["x": 0, "y": 0, "width": 10, "height": 10]],
            ["id": "e2", "role": "button", "name": "No rect"],
            pageElementPayload(id: "e3", role: "button", name: "Kept", tagName: "button"),
        ]))
        #expect(built.pageMap.elements.map(\.name) == ["Kept"])
        #expect(built.pageMap.elements.first?.number == 1)

        var withoutViewport = pageMapPayload(elements: [])
        withoutViewport["viewport"] = nil
        #expect(ExtensionPageMapBuilder.build(fromPageMapPayload: withoutViewport, webAreaFrame: webAreaFrame, mapIdentifier: UUID()) == nil)
    }
}

// MARK: - Fakes

@MainActor
final class FakeExtensionPageEnvironment: ExtensionPageSourceEnvironment {
    var frontmostApplication: ExtensionPageFrontApplication? = ExtensionPageFrontApplication(
        processIdentifier: 4242, bundleIdentifier: "com.google.Chrome"
    )
    var ourProcessIdentifier: pid_t = 1
    var blocklistedBundleIdentifiers: Set<String> = []
    var privateHosts: Set<String> = ["mychart.example.org"]
    var isShowingPrivateWebsiteInFrontWindow = false
    var frontPageWebArea: ExtensionPageWebArea? = frontWebArea(address: "https://jobs.apple.com/en-us/search?team=ai")
    private(set) var webAreaReadCount = 0

    func isBlocklistedApp(bundleIdentifier: String?) -> Bool {
        bundleIdentifier.map { blocklistedBundleIdentifiers.contains($0) } ?? false
    }

    func isPrivate(host: String?) -> Bool {
        host.map { privateHosts.contains($0) } ?? false
    }

    func isFrontmostBrowserShowingPrivateWebsite() async -> Bool {
        isShowingPrivateWebsiteInFrontWindow
    }

    func frontWindowPageWebArea(processIdentifier: pid_t) async -> ExtensionPageWebArea? {
        webAreaReadCount += 1
        return frontPageWebArea
    }
}

@MainActor
final class FakeBrowserExtensionConnections: BrowserExtensionConnecting {
    var connections: [BrowserExtensionConnectionInfo] = []
    var closedConnectionIdentifiers: Set<UUID> = []
    /// Answers by connection and request type: a payload, or an error to throw.
    var responses: [UUID: [String: Result<[String: Any], BrowserExtensionBridgeError>]] = [:]
    private(set) var requestsMade: [(type: String, elementIdentifier: String?, connectionIdentifier: UUID)] = []

    func addConnection(browserProcessIdentifier: pid_t = 4242) -> UUID {
        let connectionIdentifier = UUID()
        connections.append(BrowserExtensionConnectionInfo(
            connectionIdentifier: connectionIdentifier,
            browserProcessIdentifier: browserProcessIdentifier,
            browserBundleIdentifier: "com.google.Chrome",
            browserName: "Google Chrome",
            extensionVersion: "1.0.0",
            browserWindowFocusedAtHello: true
        ))
        return connectionIdentifier
    }

    func connections(forBrowserProcessIdentifier browserProcessIdentifier: pid_t) -> [BrowserExtensionConnectionInfo] {
        connections.filter { $0.browserProcessIdentifier == browserProcessIdentifier && !closedConnectionIdentifiers.contains($0.connectionIdentifier) }
    }

    func isConnectionOpen(_ connectionIdentifier: UUID) -> Bool {
        connections.contains { $0.connectionIdentifier == connectionIdentifier } && !closedConnectionIdentifiers.contains(connectionIdentifier)
    }

    func request(
        _ type: String,
        elementIdentifier: String?,
        on connectionIdentifier: UUID,
        timeoutSeconds: Double
    ) async throws -> [String: Any] {
        requestsMade.append((type, elementIdentifier, connectionIdentifier))
        guard let scriptedResponse = responses[connectionIdentifier]?[type] else { throw BrowserExtensionBridgeError.timedOut }
        return try scriptedResponse.get()
    }

    func requestTypes() -> [String] { requestsMade.map(\.type) }
}

private func pingResponse(focused: Bool, url: String = "https://jobs.apple.com/en-us/search") -> Result<[String: Any], BrowserExtensionBridgeError> {
    .success(["ok": true, "browserWindowFocused": focused, "url": url])
}

private func threeElementPage() -> [String: Any] {
    pageMapPayload(elements: [
        pageElementPayload(id: "e1", role: "link", name: "Open roles", tagName: "a", extraFields: ["href": "https://jobs.apple.com/roles"]),
        pageElementPayload(id: "e2", role: "textbox", name: "Search", tagName: "input", extraFields: ["value": ""]),
        pageElementPayload(id: "e5", role: "button", name: "Apply", tagName: "button", rect: CGRect(x: 600, y: 1650, width: 80, height: 20)),
    ])
}

// MARK: - Reading through the extension

@MainActor
struct ExtensionBrowserPageSourceTests {

    private let environment = FakeExtensionPageEnvironment()
    private let bridge = FakeBrowserExtensionConnections()

    private func makeSource() -> ExtensionBrowserPageSource {
        ExtensionBrowserPageSource(bridge: bridge, environment: environment)
    }

    /// One Chrome connection that answers a ping and the three-element page.
    private func connectChrome(page: [String: Any] = threeElementPage()) -> UUID {
        let connectionIdentifier = bridge.addConnection()
        bridge.responses[connectionIdentifier] = ["ping": pingResponse(focused: true), "pageMap": .success(page)]
        return connectionIdentifier
    }

    private func readMap(from source: ExtensionBrowserPageSource) async throws -> BrowserPageMap {
        guard case let .reading(.page(pageMap)) = await source.readPageThroughExtension() else {
            Issue.record("expected a page")
            throw POSIXError(.EINVAL)
        }
        return pageMap
    }

    @Test func thePageInFrontIsReadThroughItsBrowsersConnection() async throws {
        let connectionIdentifier = connectChrome()
        let source = makeSource()
        #expect(source.hasConnectionForFrontBrowser())
        let pageMap = try await readMap(from: source)
        #expect(pageMap.elements.map(\.name) == ["Open roles", "Search", "Apply"])
        #expect(pageMap.pageHost == "jobs.apple.com")
        #expect(bridge.requestTypes() == ["ping", "pageMap"])
        #expect(bridge.requestsMade.allSatisfy { $0.connectionIdentifier == connectionIdentifier })
        // The plain BrowserPageSource entry point gives the same page.
        guard case .page = await source.readPage() else {
            Issue.record("readPage should give the page")
            return
        }
    }

    @Test func noConnectionForTheBrowserInFrontIsUnavailable() async {
        _ = bridge.addConnection(browserProcessIdentifier: 999)
        let source = makeSource()
        #expect(!source.hasConnectionForFrontBrowser())
        #expect(await source.readPageThroughExtension() == .unavailable)
        #expect(bridge.requestsMade.isEmpty)
        // On its own, an unavailable page is "couldn't read".
        #expect(await source.readPage() == .notRead(reason: BrowserPageReadingRules.couldNotReadReason))
    }

    @Test func theAccessibilitySourcesRefusalsComeFirstAndAskTheExtensionNothing() async {
        _ = connectChrome()
        let source = makeSource()

        environment.isShowingPrivateWebsiteInFrontWindow = true
        #expect(await source.readPageThroughExtension() == .reading(.notRead(reason: BrowserPageReadingRules.keptPrivateReason)))
        environment.isShowingPrivateWebsiteInFrontWindow = false

        environment.blocklistedBundleIdentifiers = ["com.google.Chrome"]
        #expect(await source.readPageThroughExtension() == .reading(.notRead(reason: BrowserPageReadingRules.keptPrivateReason)))
        environment.blocklistedBundleIdentifiers = []

        environment.ourProcessIdentifier = 4242
        #expect(await source.readPageThroughExtension() == .reading(.notRead(reason: BrowserPageReadingRules.keptPrivateReason)))
        environment.ourProcessIdentifier = 1

        environment.frontmostApplication = ExtensionPageFrontApplication(processIdentifier: 4242, bundleIdentifier: "com.apple.Notes")
        #expect(await source.readPageThroughExtension() == .reading(.notRead(reason: BrowserPageReadingRules.notABrowserReason)))

        #expect(bridge.requestsMade.isEmpty)
    }

    @Test func aPrivateAddressReturnedByTheExtensionIsNeverRead() async {
        let connectionIdentifier = connectChrome(page: pageMapPayload(url: "https://mychart.example.org/results", elements: []))
        environment.frontPageWebArea = frontWebArea(address: "https://mychart.example.org/results")
        let source = makeSource()
        #expect(await source.readPageThroughExtension() == .reading(.notRead(reason: BrowserPageReadingRules.keptPrivateReason)))
        // Its elements are not kept for a click either.
        bridge.responses[connectionIdentifier]?["scrollIntoView"] = .success(["ok": true])
        let anyMap = BrowserPageMap(
            mapIdentifier: UUID(), pageHost: "mychart.example.org", pageTitle: nil, headings: [], mainText: "", elements: [],
            hasMoreThanListed: false, pageFrameInCoreGraphicsGlobalCoordinates: nil
        )
        #expect(await source.frameAfterBringingIntoView(elementNumber: 1, in: anyMap) == .pageChanged)
    }

    @Test func aPrivateActiveTabSeenInThePingStopsBeforeThePageIsAskedFor() async {
        let connectionIdentifier = connectChrome()
        bridge.responses[connectionIdentifier]?["ping"] = pingResponse(focused: true, url: "https://mychart.example.org/")
        let source = makeSource()
        #expect(await source.readPageThroughExtension() == .reading(.notRead(reason: BrowserPageReadingRules.keptPrivateReason)))
        #expect(bridge.requestTypes() == ["ping"])
    }

    @Test func aPageWhoseHostIsNotTheFrontWindowsIsUnavailable() async {
        _ = connectChrome()
        environment.frontPageWebArea = frontWebArea(address: "https://news.example.com/")
        #expect(await makeSource().readPageThroughExtension() == .unavailable)

        environment.frontPageWebArea = nil
        #expect(await makeSource().readPageThroughExtension() == .unavailable)
    }

    @Test func anotherPageOfTheSameHostIsUnavailableButAnotherFragmentIsTheSamePage() async throws {
        // The extension's window shows /search; the window in front shows /details (another window, an
        // incognito one, or another profile without the extension): its elements would be another page's.
        _ = connectChrome()
        environment.frontPageWebArea = frontWebArea(address: "https://jobs.apple.com/en-us/details/200554359")
        #expect(await makeSource().readPageThroughExtension() == .unavailable)

        // The same query, another order of parameters: still another address, so not this page.
        environment.frontPageWebArea = frontWebArea(address: "https://jobs.apple.com/en-us/search?team=hw")
        #expect(await makeSource().readPageThroughExtension() == .unavailable)

        // Only the fragment differs (a jump within the same document): the same page.
        environment.frontPageWebArea = frontWebArea(address: "https://jobs.apple.com/en-us/search?team=ai#results")
        let pageMap = try await readMap(from: makeSource())
        #expect(pageMap.elements.count == 3)
    }

    @Test func aSingleConnectionWhoseWindowIsNotFocusedIsUnavailable() async {
        // The window in front is one the extension can't see (incognito, another profile): Chrome then
        // answers for its last focused window, which isn't focused and isn't what the user is looking at.
        let connectionIdentifier = connectChrome()
        bridge.responses[connectionIdentifier]?["ping"] = pingResponse(focused: false)
        #expect(await makeSource().readPageThroughExtension() == .unavailable)
        #expect(!bridge.requestTypes().contains("pageMap"))
    }

    @Test func aFailedOrSilentExtensionIsUnavailable() async {
        let connectionIdentifier = connectChrome()
        bridge.responses[connectionIdentifier]?["pageMap"] = .failure(.extensionReported("this page cannot be read (only http and https pages)"))
        #expect(await makeSource().readPageThroughExtension() == .unavailable)

        bridge.responses[connectionIdentifier]?["ping"] = .failure(.timedOut)
        #expect(await makeSource().readPageThroughExtension() == .unavailable)
    }

    @Test func withSeveralConnectionsTheFocusedOneIsUsed() async throws {
        let backgroundProfile = bridge.addConnection()
        let focusedProfile = bridge.addConnection()
        bridge.responses[backgroundProfile] = ["ping": pingResponse(focused: false), "pageMap": .success(pageMapPayload(title: "Other", elements: []))]
        bridge.responses[focusedProfile] = ["ping": pingResponse(focused: true), "pageMap": .success(threeElementPage())]
        let pageMap = try await readMap(from: makeSource())
        #expect(pageMap.pageTitle == "Jobs at Apple")
        #expect(bridge.requestsMade.filter { $0.type == "pageMap" }.map(\.connectionIdentifier) == [focusedProfile])
    }

    @Test func withSeveralConnectionsAndNoneFocusedTheExtensionIsUnavailable() async {
        let firstProfile = bridge.addConnection()
        let secondProfile = bridge.addConnection()
        bridge.responses[firstProfile] = ["ping": pingResponse(focused: false), "pageMap": .success(threeElementPage())]
        bridge.responses[secondProfile] = ["ping": pingResponse(focused: false), "pageMap": .success(threeElementPage())]
        #expect(await makeSource().readPageThroughExtension() == .unavailable)
        #expect(!bridge.requestTypes().contains("pageMap"))
    }

    // MARK: Finding element N again

    private func scrollResponse(
        rect: CGRect = CGRect(x: 600, y: 340, width: 80, height: 20),
        isOnTop: Bool = true,
        wasScrolled: Bool = true,
        role: String = "button",
        name: String = "Apply",
        documentToken: String? = "document-1"
    ) -> Result<[String: Any], BrowserExtensionBridgeError> {
        var response: [String: Any] = [
            "ok": true, "isOnTop": isOnTop, "wasScrolled": wasScrolled, "role": role, "name": name,
            "rect": ["x": rect.origin.x, "y": rect.origin.y, "width": rect.width, "height": rect.height],
            "viewport": ["width": 1200, "height": 700],
        ]
        response["documentToken"] = documentToken
        return .success(response)
    }

    @Test func anElementBroughtIntoViewGivesItsFrameOnScreen() async throws {
        let connectionIdentifier = connectChrome()
        let source = makeSource()
        let pageMap = try await readMap(from: source)
        bridge.responses[connectionIdentifier]?["scrollIntoView"] = scrollResponse()
        let lookup = await source.frameAfterBringingIntoView(elementNumber: 3, in: pageMap)
        #expect(lookup == .inView(frameInCoreGraphicsGlobalCoordinates: CGRect(x: 600, y: 440, width: 80, height: 20), wasScrolledIntoView: true))
        #expect(bridge.requestsMade.last?.type == "scrollIntoView")
        #expect(bridge.requestsMade.last?.elementIdentifier == "e5")
    }

    @Test func anElementAlreadyInViewIsNotReportedAsScrolled() async throws {
        let connectionIdentifier = connectChrome()
        let source = makeSource()
        let pageMap = try await readMap(from: source)
        bridge.responses[connectionIdentifier]?["scrollIntoView"] = scrollResponse(wasScrolled: false)
        let lookup = await source.frameAfterBringingIntoView(elementNumber: 3, in: pageMap)
        #expect(lookup == .inView(frameInCoreGraphicsGlobalCoordinates: CGRect(x: 600, y: 440, width: 80, height: 20), wasScrolledIntoView: false))
    }

    @Test func anElementStillCoveredAfterScrollingCouldNotBeScrolledIntoView() async throws {
        let connectionIdentifier = connectChrome()
        let source = makeSource()
        let pageMap = try await readMap(from: source)
        bridge.responses[connectionIdentifier]?["scrollIntoView"] = scrollResponse(isOnTop: false)
        #expect(await source.frameAfterBringingIntoView(elementNumber: 3, in: pageMap) == .couldNotBeScrolledIntoView)
    }

    @Test func anElementTheExtensionCannotFindMeansThePageChanged() async throws {
        let connectionIdentifier = connectChrome()
        let source = makeSource()
        let pageMap = try await readMap(from: source)
        bridge.responses[connectionIdentifier]?["scrollIntoView"] = .failure(.extensionReported("element not found"))
        #expect(await source.frameAfterBringingIntoView(elementNumber: 3, in: pageMap) == .pageChanged)
    }

    @Test func anElementWhoseRoleOrNameChangedMeansThePageChanged() async throws {
        // A page can give another element the same data-elfhub-id.
        let connectionIdentifier = connectChrome()
        let source = makeSource()
        let pageMap = try await readMap(from: source)
        bridge.responses[connectionIdentifier]?["scrollIntoView"] = scrollResponse(name: "Delete account")
        #expect(await source.frameAfterBringingIntoView(elementNumber: 3, in: pageMap) == .pageChanged)
        bridge.responses[connectionIdentifier]?["scrollIntoView"] = scrollResponse(role: "link")
        #expect(await source.frameAfterBringingIntoView(elementNumber: 3, in: pageMap) == .pageChanged)
    }

    @Test func theSameControlOnAnotherDocumentOfTheSameHostMeansThePageChanged() async throws {
        // A page from the same template: same host, same id, role and name,
        // but another document (another page, or the page loaded again).
        let connectionIdentifier = connectChrome()
        let source = makeSource()
        let pageMap = try await readMap(from: source)
        bridge.responses[connectionIdentifier]?["scrollIntoView"] = scrollResponse(documentToken: "document-2")
        #expect(await source.frameAfterBringingIntoView(elementNumber: 3, in: pageMap) == .pageChanged)

        bridge.responses[connectionIdentifier]?["scrollIntoView"] = scrollResponse(documentToken: nil)
        #expect(await source.frameAfterBringingIntoView(elementNumber: 3, in: pageMap) == .pageChanged)

        bridge.responses[connectionIdentifier]?["scrollIntoView"] = scrollResponse(documentToken: "document-1")
        guard case .inView = await source.frameAfterBringingIntoView(elementNumber: 3, in: pageMap) else {
            Issue.record("the document that was read should be found")
            return
        }
    }

    @Test func aMapReadWithoutADocumentTokenIsNeverClickedThrough() async throws {
        var pageWithoutToken = threeElementPage()
        pageWithoutToken["documentToken"] = nil
        let connectionIdentifier = connectChrome(page: pageWithoutToken)
        let source = makeSource()
        let pageMap = try await readMap(from: source)
        bridge.responses[connectionIdentifier]?["scrollIntoView"] = scrollResponse()
        #expect(await source.frameAfterBringingIntoView(elementNumber: 3, in: pageMap) == .pageChanged)
    }

    @Test func anotherMapAClosedConnectionAnotherAppOrAnotherHostMeansThePageChanged() async throws {
        let connectionIdentifier = connectChrome()
        let source = makeSource()
        let pageMap = try await readMap(from: source)
        bridge.responses[connectionIdentifier]?["scrollIntoView"] = scrollResponse()

        let olderMap = BrowserPageMap(
            mapIdentifier: UUID(), pageHost: pageMap.pageHost, pageTitle: pageMap.pageTitle, headings: [], mainText: "",
            elements: pageMap.elements, hasMoreThanListed: false, pageFrameInCoreGraphicsGlobalCoordinates: nil
        )
        #expect(await source.frameAfterBringingIntoView(elementNumber: 3, in: olderMap) == .pageChanged)
        #expect(await source.frameAfterBringingIntoView(elementNumber: 9, in: pageMap) == .pageChanged)

        environment.frontPageWebArea = frontWebArea(address: "https://news.example.com/")
        #expect(await source.frameAfterBringingIntoView(elementNumber: 3, in: pageMap) == .pageChanged)
        environment.frontPageWebArea = frontWebArea(address: "https://jobs.apple.com/en-us/details/200554359")
        #expect(await source.frameAfterBringingIntoView(elementNumber: 3, in: pageMap) == .pageChanged)
        environment.frontPageWebArea = frontWebArea(address: "https://jobs.apple.com/en-us/search?team=ai")

        environment.frontmostApplication = ExtensionPageFrontApplication(processIdentifier: 5555, bundleIdentifier: "com.apple.Notes")
        #expect(await source.frameAfterBringingIntoView(elementNumber: 3, in: pageMap) == .pageChanged)
        environment.frontmostApplication = ExtensionPageFrontApplication(processIdentifier: 4242, bundleIdentifier: "com.google.Chrome")

        bridge.closedConnectionIdentifiers = [connectionIdentifier]
        #expect(await source.frameAfterBringingIntoView(elementNumber: 3, in: pageMap) == .pageChanged)
        #expect(!bridge.requestTypes().contains("scrollIntoView"))
    }
}

// MARK: - The composite source

@MainActor
final class FakeExtensionPageReader: ExtensionBrowserPageReading {
    var hasConnection = true
    var outcome: ExtensionPageReadOutcome = .unavailable
    var lookupToReturn: BrowserPageElementFrameLookup = .pageChanged
    private(set) var readCount = 0
    private(set) var lookupCount = 0

    func hasConnectionForFrontBrowser() -> Bool { hasConnection }

    func readPageThroughExtension() async -> ExtensionPageReadOutcome {
        readCount += 1
        return outcome
    }

    func readPage() async -> BrowserPageReading {
        guard case let .reading(reading) = await readPageThroughExtension() else {
            return .notRead(reason: BrowserPageReadingRules.couldNotReadReason)
        }
        return reading
    }

    func frameAfterBringingIntoView(elementNumber: Int, in pageMap: BrowserPageMap) async -> BrowserPageElementFrameLookup {
        lookupCount += 1
        return lookupToReturn
    }
}

@MainActor
final class FakeAccessibilityPageSource: BrowserPageSource {
    var readingToReturn: BrowserPageReading = .notRead(reason: BrowserPageReadingRules.couldNotReadReason)
    var lookupToReturn: BrowserPageElementFrameLookup = .pageChanged
    private(set) var readCount = 0
    private(set) var lookupCount = 0

    func readPage() async -> BrowserPageReading {
        readCount += 1
        return readingToReturn
    }

    func frameAfterBringingIntoView(elementNumber: Int, in pageMap: BrowserPageMap) async -> BrowserPageElementFrameLookup {
        lookupCount += 1
        return lookupToReturn
    }
}

@MainActor
struct CompositeBrowserPageSourceTests {

    private let extensionReader = FakeExtensionPageReader()
    private let accessibilitySource = FakeAccessibilityPageSource()

    private func makeComposite() -> CompositeBrowserPageSource {
        CompositeBrowserPageSource(extensionSource: extensionReader, accessibilitySource: accessibilitySource)
    }

    private func pageMap(title: String) -> BrowserPageMap {
        BrowserPageMap(
            mapIdentifier: UUID(), pageHost: "jobs.apple.com", pageTitle: title, headings: [], mainText: "", elements: [],
            hasMoreThanListed: false, pageFrameInCoreGraphicsGlobalCoordinates: nil
        )
    }

    @Test func theExtensionIsUsedWhenItsBrowserIsConnected() async {
        let extensionMap = pageMap(title: "From the extension")
        extensionReader.outcome = .reading(.page(extensionMap))
        accessibilitySource.readingToReturn = .page(pageMap(title: "From Accessibility"))
        let composite = makeComposite()
        #expect(await composite.readPage() == .page(extensionMap))
        #expect(accessibilitySource.readCount == 0)
    }

    @Test func accessibilityIsUsedWhenNoExtensionIsConnected() async {
        extensionReader.hasConnection = false
        let accessibilityMap = pageMap(title: "From Accessibility")
        accessibilitySource.readingToReturn = .page(accessibilityMap)
        let composite = makeComposite()
        #expect(await composite.readPage() == .page(accessibilityMap))
        #expect(extensionReader.readCount == 0)
    }

    @Test func anExtensionThatCannotAnswerFallsBackToAccessibility() async {
        extensionReader.outcome = .unavailable
        let accessibilityMap = pageMap(title: "From Accessibility")
        accessibilitySource.readingToReturn = .page(accessibilityMap)
        let composite = makeComposite()
        #expect(await composite.readPage() == .page(accessibilityMap))
        #expect(extensionReader.readCount == 1)
        #expect(accessibilitySource.readCount == 1)
    }

    @Test func aPrivacyRefusalIsNeverFollowedByAnotherTry() async {
        extensionReader.outcome = .reading(.notRead(reason: BrowserPageReadingRules.keptPrivateReason))
        accessibilitySource.readingToReturn = .page(pageMap(title: "Should never be read"))
        let composite = makeComposite()
        #expect(await composite.readPage() == .notRead(reason: BrowserPageReadingRules.keptPrivateReason))
        #expect(accessibilitySource.readCount == 0)
    }

    @Test func aClickGoesToTheSourceThatMadeTheMap() async {
        let extensionMap = pageMap(title: "From the extension")
        extensionReader.outcome = .reading(.page(extensionMap))
        extensionReader.lookupToReturn = .couldNotBeScrolledIntoView
        let composite = makeComposite()
        _ = await composite.readPage()
        #expect(await composite.frameAfterBringingIntoView(elementNumber: 1, in: extensionMap) == .couldNotBeScrolledIntoView)
        #expect(extensionReader.lookupCount == 1)
        #expect(accessibilitySource.lookupCount == 0)

        // The next read falls back: clicks now go to Accessibility, and the
        // extension's older map finds nothing.
        extensionReader.outcome = .unavailable
        let accessibilityMap = pageMap(title: "From Accessibility")
        accessibilitySource.readingToReturn = .page(accessibilityMap)
        accessibilitySource.lookupToReturn = .inView(frameInCoreGraphicsGlobalCoordinates: CGRect(x: 1, y: 2, width: 3, height: 4), wasScrolledIntoView: false)
        _ = await composite.readPage()
        #expect(await composite.frameAfterBringingIntoView(elementNumber: 1, in: accessibilityMap)
            == .inView(frameInCoreGraphicsGlobalCoordinates: CGRect(x: 1, y: 2, width: 3, height: 4), wasScrolledIntoView: false))
        #expect(await composite.frameAfterBringingIntoView(elementNumber: 1, in: extensionMap) == .pageChanged)
        #expect(extensionReader.lookupCount == 1)
    }

    @Test func aFailedReadLeavesNoSourceToClickThrough() async {
        let extensionMap = pageMap(title: "From the extension")
        extensionReader.outcome = .reading(.page(extensionMap))
        let composite = makeComposite()
        _ = await composite.readPage()
        extensionReader.outcome = .reading(.notRead(reason: BrowserPageReadingRules.keptPrivateReason))
        _ = await composite.readPage()
        #expect(await composite.frameAfterBringingIntoView(elementNumber: 1, in: extensionMap) == .pageChanged)
        #expect(extensionReader.lookupCount == 0)
    }
}
