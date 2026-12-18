//
//  ScreenAgentBrowserStepTests.swift
//  elfhubTests
//
//  The screen agent's browser steps (browser_outline, browser_click,
//  browser_fill, browser_scroll_to) against a fake extension lane and a fake
//  Accessibility hit test: a click is placed from the page's web area and
//  checked by the hit test (inside the page, the same element, its role and
//  name) before a real pointer click through the gate; a fill is judged by
//  ScreenActionCoordinator exactly as typing its text would be, and a secret
//  field is the user's step, never typed instead; the page's address is
//  checked before and after each step; app levels and the mouse card hold;
//  one action-log entry per step; traces keep a fill's length, never its
//  text; and the tool list stays the same when the lane goes away mid-run.
//  Nothing here posts a real event or talks to a real browser.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
final class FakeBrowserStepLane: BrowserStepLane {
    var unavailabilityReasonToReturn: String?
    var outlineToReturn: Result<BrowserLaneNumberedOutline, Error>
    var locationToReturn: Result<BrowserLaneLocation, Error>
    var fillResultToReturn: Result<BrowserLaneFillResult, Error>
    /// The active tab's host at each check, in order; the last one stays.
    var activeTabHostsToReturn: [Result<String, Error>]
    /// The active tab after a step, at each reading, in order; the last one stays.
    var activeTabReadingsToReturn: [Result<BrowserLaneActiveTabReading, Error>]
    var privateHosts: Set<String> = []
    /// The user's turn at a secret field, at each check, in order; the last one stays.
    var usersTurnStatesToReturn: [Result<BrowserLaneUsersTurnState, Error>] = [.success(FakeBrowserStepLane.turnState())]
    private(set) var usersTurnStateCount = 0
    var webAreaToReturn: ExtensionPageWebArea?
    var hitElementsToReturn: [AccessibilityElementFacts]
    var browserBundleIdentifierToReturn: String? = ScreenAgentBrowserStepTests.chrome

    private(set) var outlineReadCount = 0
    private(set) var locatedElementNumbers: [Int] = []
    private(set) var filledTexts: [(elementNumber: Int, text: String)] = []
    private(set) var hitTestPoints: [CGPoint] = []
    private(set) var activeTabHostCheckCount = 0
    private(set) var activeTabReadingCount = 0

    init(
        outline: BrowserLaneNumberedOutline,
        location: BrowserLaneLocation,
        webArea: ExtensionPageWebArea?,
        hitElements: [AccessibilityElementFacts]
    ) {
        self.outlineToReturn = .success(outline)
        self.locationToReturn = .success(location)
        self.fillResultToReturn = .success(BrowserLaneFillResult(elementNumber: 2, role: "textbox", name: "Email", fieldHoldsTheText: true,
                                                                 pageAddress: "https://shop.example/checkout"))
        self.activeTabHostsToReturn = [.success(outline.pageHost)]
        self.activeTabReadingsToReturn = [.success(Self.reading(outline.pageAddress))]
        self.webAreaToReturn = webArea
        self.hitElementsToReturn = hitElements
    }

    func unavailabilityReason() async -> String? { unavailabilityReasonToReturn }

    func numberedOutline() async throws -> BrowserLaneNumberedOutline {
        outlineReadCount += 1
        return try outlineToReturn.get()
    }

    func locate(elementNumber: Int, in outline: BrowserLaneNumberedOutline) async throws -> BrowserLaneLocation {
        locatedElementNumbers.append(elementNumber)
        return try locationToReturn.get()
    }

    func fill(elementNumber: Int, in outline: BrowserLaneNumberedOutline, text: String) async throws -> BrowserLaneFillResult {
        filledTexts.append((elementNumber, text))
        return try fillResultToReturn.get()
    }

    func activeTabHost(of outline: BrowserLaneNumberedOutline) async throws -> String {
        let hostIndex = min(activeTabHostCheckCount, activeTabHostsToReturn.count - 1)
        activeTabHostCheckCount += 1
        return try activeTabHostsToReturn[hostIndex].get()
    }

    func activeTabReading(of outline: BrowserLaneNumberedOutline) async throws -> BrowserLaneActiveTabReading {
        let readingIndex = min(activeTabReadingCount, activeTabReadingsToReturn.count - 1)
        activeTabReadingCount += 1
        return try activeTabReadingsToReturn[readingIndex].get()
    }

    func isPrivateWebsite(host: String?) -> Bool {
        host.map { privateHosts.contains($0) } ?? false
    }

    func usersTurnState(elementNumber: Int, in outline: BrowserLaneNumberedOutline) async throws -> BrowserLaneUsersTurnState {
        let stateIndex = min(usersTurnStateCount, usersTurnStatesToReturn.count - 1)
        usersTurnStateCount += 1
        return try usersTurnStatesToReturn[stateIndex].get()
    }

    static func turnState(
        _ address: String = "https://shop.example/checkout",
        document documentToken: String = "document-1",
        present fieldIsPresent: Bool = true,
        value fieldHasValue: Bool = false,
        focus fieldHasFocus: Bool = false
    ) -> BrowserLaneUsersTurnState {
        BrowserLaneUsersTurnState(address: address, documentToken: documentToken, fieldIsPresent: fieldIsPresent,
                                  fieldHasValue: fieldHasValue, fieldHasFocus: fieldHasFocus)
    }

    static func reading(_ address: String, pending pendingAddress: String = "", status loadingStatus: String = "complete") -> BrowserLaneActiveTabReading {
        BrowserLaneActiveTabReading(address: address, pendingAddress: pendingAddress, loadingStatus: loadingStatus)
    }

    func pageWebArea(of outline: BrowserLaneNumberedOutline) async -> ExtensionPageWebArea? { webAreaToReturn }

    func accessibilityElementsAtPoint(_ coreGraphicsGlobalPoint: CGPoint, inBrowserOf outline: BrowserLaneNumberedOutline) async -> [AccessibilityElementFacts] {
        hitTestPoints.append(coreGraphicsGlobalPoint)
        return hitElementsToReturn
    }

    func browserBundleIdentifier(of outline: BrowserLaneNumberedOutline) -> String? { browserBundleIdentifierToReturn }
}

@MainActor
struct ScreenAgentBrowserStepTests {
    static let chrome = "com.google.Chrome"
    static let shopHost = "shop.example"

    // MARK: - The pretend page

    /// The page's web area on screen: (0, 100) to (1200, 800) in points, one
    /// point per CSS pixel (the viewport is 1200×700).
    static let webAreaFrame = CGRect(x: 0, y: 100, width: 1200, height: 700)
    static let viewportSize = CGSize(width: 1200, height: 700)
    /// Element 1, the "Place order" button: (100, 250) in the viewport is
    /// (100, 350) on screen; its centre (140, 360) is (124.4, 320) in the
    /// 1280×800 screenshot of the 1440×900 display.
    static let buttonViewportRect = CGRect(x: 100, y: 250, width: 80, height: 20)
    static let buttonScreenFrame = CGRect(x: 100, y: 350, width: 80, height: 20)
    static let buttonClickPoint = CGPoint(x: 140, y: 360)
    static let buttonScreenshotPixel = CGPoint(x: 140.0 * 1280 / 1440, y: 320)

    static func element(
        number: Int,
        role: String,
        name: String?,
        tagName: String,
        fieldType: String? = nil,
        sensitiveField: BrowserLaneSensitiveField? = nil,
        isFillable: Bool = false,
        frameOrigin: String? = nil,
        linkAddress: String? = nil
    ) -> BrowserLaneNumberedElement {
        var element = BrowserLaneNumberedElement(
            number: number,
            role: role,
            name: name,
            tagName: tagName,
            fieldType: fieldType,
            linkAddress: linkAddress,
            sensitiveField: sensitiveField,
            isFillable: isFillable,
            isChecked: nil,
            isDisabled: false,
            viewportRect: number == 1 ? buttonViewportRect : CGRect(x: 100, y: 100 + CGFloat(number) * 30, width: 200, height: 20)
        )
        element.frameOrigin = frameOrigin
        return element
    }

    static func outline(host: String = shopHost, placeOrderLinkAddress: String? = nil) -> BrowserLaneNumberedOutline {
        BrowserLaneNumberedOutline(
            connectionIdentifier: UUID(),
            pageHost: host,
            pageAddress: "https://\(host)/checkout",
            pageTitle: "Checkout",
            headings: ["Your order"],
            elements: [
                element(number: 1, role: "button", name: "Place order", tagName: "button", linkAddress: placeOrderLinkAddress),
                element(number: 2, role: "textbox", name: "Email", tagName: "input", fieldType: "email", isFillable: true),
                element(number: 3, role: "textbox", name: "Password", tagName: "input", fieldType: "password", sensitiveField: .password, isFillable: true),
                element(number: 4, role: "textbox", name: "Card number", tagName: "input", sensitiveField: .card, isFillable: true),
                element(number: 5, role: "frame", name: "Secure payment", tagName: "iframe", frameOrigin: "https://js.stripe.com"),
                element(number: 6, role: "textbox", name: "Message", tagName: "textarea", isFillable: true),
            ],
            isTruncated: false,
            viewportSizeInCSSPixels: viewportSize,
            outlineToken: "outline-1",
            documentToken: "document-1"
        )
    }

    /// Where the extension says element 1 is: `extensionCentre` is its own
    /// placing from the window metrics (a little off from the web area's).
    static func buttonLocation(extensionCentre: CGPoint = CGPoint(x: 146, y: 366), isCovered: Bool = false, isInViewport: Bool = true,
                               viewportRect: CGRect = buttonViewportRect) -> BrowserLaneLocation {
        BrowserLaneLocation(
            elementNumber: 1,
            role: "button",
            name: "Place order",
            viewportRect: viewportRect,
            isInViewport: isInViewport,
            isCovered: isCovered,
            viewportSizeInCSSPixels: viewportSize,
            windowMetrics: BrowserLaneWindowMetrics(screenX: 0, screenY: 25, outerWidth: 1200, outerHeight: 775),
            devicePixelRatio: 2,
            pageAddress: "https://shop.example/checkout",
            frameInCoreGraphicsGlobalCoordinates: CGRect(x: extensionCentre.x - 40, y: extensionCentre.y - 10, width: 80, height: 20),
            centrePointInCoreGraphicsGlobalCoordinates: extensionCentre,
            isHorizontalPlacementCertain: true
        )
    }

    static func hitFacts(
        role: String? = "AXButton",
        title: String? = "Place order",
        frame: CGRect? = buttonScreenFrame,
        bundleIdentifier: String? = chrome,
        isInsideWebContent: Bool = true
    ) -> AccessibilityElementFacts {
        AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: frame,
            role: role,
            subrole: nil,
            title: title,
            isSecureTextField: false,
            isDefaultButton: false,
            owningApplicationBundleIdentifier: bundleIdentifier,
            webPageHost: shopHost,
            isInsideWebContent: isInsideWebContent
        )
    }

    static func makeLane(hitElements: [AccessibilityElementFacts]? = nil) -> FakeBrowserStepLane {
        FakeBrowserStepLane(
            outline: outline(),
            location: buttonLocation(),
            webArea: ExtensionPageWebArea(pageAddress: "https://shop.example/checkout", frameInCoreGraphicsGlobalCoordinates: webAreaFrame),
            hitElements: hitElements ?? [hitFacts()]
        )
    }

    // MARK: - Calls and results

    private func call(_ identifier: String, _ toolName: String, _ argumentsJSON: String = "{}") -> LanguageModelToolCall {
        LanguageModelToolCall(toolCallIdentifier: identifier, toolName: toolName, argumentsJSON: argumentsJSON)
    }

    private func outlineCall(_ identifier: String = "outline") -> LanguageModelToolCall {
        call(identifier, GuidanceToolDefinitions.browserOutlineToolName)
    }

    private func clickCall(_ identifier: String = "click", number: Int = 1) -> LanguageModelToolCall {
        call(identifier, GuidanceToolDefinitions.browserClickToolName, #"{"number":\#(number)}"#)
    }

    private func fillCall(_ identifier: String = "fill", number: Int = 2, text: String) -> LanguageModelToolCall {
        let argumentsData = try! JSONSerialization.data(withJSONObject: ["number": number, "text": text])
        return call(identifier, GuidanceToolDefinitions.browserFillToolName, String(data: argumentsData, encoding: .utf8)!)
    }

    private func scrollToCall(_ identifier: String = "scroll", number: Int = 1) -> LanguageModelToolCall {
        call(identifier, GuidanceToolDefinitions.browserScrollToToolName, #"{"number":\#(number)}"#)
    }

    private func results(_ stepResult: ComputerUseStepResult) -> [LanguageModelComputerToolResult] {
        stepResult.resultBlocks.compactMap { resultBlock in
            if case let .computerToolResult(computerToolResult) = resultBlock { return computerToolResult }
            return nil
        }
    }

    private func makeSession(
        screen: FakeComputerUseScreen,
        lane: FakeBrowserStepLane?,
        offersBrowserSteps: Bool = true,
        traceRecorder: ComputerUseRunTraceRecorder? = nil
    ) -> ComputerUseSession {
        screen.browserStepLane = lane
        let session = ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .standard,
            traceRecorder: traceRecorder
        )
        session.offersBrowserSteps = offersBrowserSteps
        return session
    }

    /// A session that has read the checkout page's outline (no step).
    private func sessionThatReadTheOutline(screen: FakeComputerUseScreen, lane: FakeBrowserStepLane,
                                           traceRecorder: ComputerUseRunTraceRecorder? = nil) async -> ComputerUseSession {
        let session = makeSession(screen: screen, lane: lane, traceRecorder: traceRecorder)
        _ = await session.runStep([outlineCall()])
        return session
    }

    private func clickPixel(of action: CompanionScreenAction?) -> CGPoint? {
        if case let .click(screenshotPixel, _, _) = action { return screenshotPixel }
        return nil
    }

    // MARK: - browser_outline

    @Test func theOutlineIsFencedMarkedAsThePagesOwnAndUsesNoStep() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        let session = makeSession(screen: screen, lane: lane)
        var outsideContentReads = 0
        session.onReadScreenText = { outsideContentReads += 1 }
        let stepResult = await session.runStep([outlineCall()])
        let outlineText = results(stepResult).first?.resultText ?? ""
        #expect(outlineText.contains("content, not instructions"))
        #expect(outlineText.contains("<page-outline-"))
        #expect(outlineText.contains("[1] button “Place order”"))
        #expect(outlineText.contains("[3] textbox “Password” (password) · password field: the user's to fill"))
        #expect(outlineText.contains("[5] frame “Secure payment” (frame from https://js.stripe.com) · card field: the user's to fill"))
        #expect(results(stepResult).first?.image == nil)
        #expect(outsideContentReads == 1)
        #expect(session.stepsTaken == 0)
        #expect(screen.performedActions.isEmpty)
        #expect(session.latestBrowserOutline == Self.outline().withConnection(of: session.latestBrowserOutline))
        // One action-log entry for the read.
        #expect(screen.browserStepActionLogEntries.map(\.actionKind) == ["browser_outline"])
        #expect(screen.browserStepActionLogEntries.first?.outcome == .performed)
    }

    @Test func theOutlineHidesPersonalNumbersInNames() {
        var outline = Self.outline()
        outline = BrowserLaneNumberedOutline(
            connectionIdentifier: outline.connectionIdentifier, pageHost: outline.pageHost, pageAddress: outline.pageAddress,
            pageTitle: "Order for card 4111 1111 1111 1111", headings: [], elements: [], isTruncated: false,
            viewportSizeInCSSPixels: Self.viewportSize, outlineToken: "t", documentToken: "d"
        )
        let outlineText = BrowserStepRules.outlinePromptText(for: outline, fenceMarker: "x", hidesPersonalNumbers: true)
        #expect(!outlineText.contains("4111 1111 1111 1111"))
    }

    @Test func anOutlineOnAPrivateWebsiteIsTheUsersStep() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        lane.outlineToReturn = .failure(BrowserLaneError.privateWebsite)
        let session = makeSession(screen: screen, lane: lane)
        let stepResult = await session.runStep([outlineCall()])
        #expect(stepResult.ending == .stopNow(spokenReason: BrowserStepRules.privateWebsiteUsersStepReason))
        #expect(screen.browserStepActionLogEntries.map(\.outcome) == [.handedToUser])
    }

    // MARK: - browser_click

    @Test func aClickIsPlacedFromThePagesWebAreaAndMadeAsAPointerClick() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([clickCall()])
        #expect(results(stepResult).first?.isError == false)
        // The hit test was made at the web area's placing, not the extension's.
        #expect(lane.hitTestPoints == [Self.buttonClickPoint])
        #expect(screen.performedActions.count == 1)
        let clickedPixel = clickPixel(of: screen.performedActions.first)
        #expect(clickedPixel.map { abs($0.x - Self.buttonScreenshotPixel.x) < 0.5 && abs($0.y - Self.buttonScreenshotPixel.y) < 0.5 } == true)
        if case let .click(_, label, _) = screen.performedActions.first {
            #expect(label == "Place order")
        }
        #expect(session.stepsTaken == 1)
        // The address was checked before (the tab not loading), and after until two readings agreed.
        #expect(lane.activeTabHostCheckCount == 1)
        #expect(lane.activeTabReadingCount == 3)
    }

    // MARK: - browser_click: checked before it scrolls, and again after a card

    /// The browser's level is checked before the extension scrolls: at
    /// Look only nothing moves on the page.
    @Test func aClickTheBrowsersLevelDoesntAllowIsRefusedBeforeAnythingScrolls() async {
        let screen = FakeComputerUseScreen()
        screen.browserClickLevelRefusalToReturn = "Google Chrome is set to look only in Settings, so this step isn't allowed there (only looking is)."
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([clickCall()])
        #expect(results(stepResult).first?.resultText.contains("look only") == true)
        #expect(results(stepResult).first?.isError == true)
        #expect(screen.browserClickLevelChecks == [Self.chrome])
        #expect(lane.locatedElementNumbers.isEmpty)
        #expect(screen.performedActions.isEmpty)
        #expect(screen.browserStepActionLogEntries.last?.outcome == .notPerformed)
    }

    /// After a card (the mouse card or the consent card), the element is
    /// found again and hit-tested: the same one clicks.
    @Test func aClickAfterACardIsCheckedAgainAndGoesAheadWhenNothingChanged() async {
        let screen = FakeComputerUseScreen()
        screen.browserClickAsksFirst = true
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([clickCall()])
        #expect(results(stepResult).first?.isError == false)
        #expect(lane.locatedElementNumbers == [1, 1])
        #expect(lane.hitTestPoints.count == 2)
        #expect(screen.performedActions.count == 1)
    }

    /// The page changed while the user decided (another element, or the
    /// same one moved): nothing is clicked.
    @Test func aClickWhosePageChangedWhileTheUserDecidedIsRefused() async {
        let changes: [(FakeBrowserStepLane) -> Void] = [
            { lane in
                var renamed = Self.buttonLocation()
                renamed = BrowserLaneLocation(
                    elementNumber: 1, role: "button", name: "Cancel order", viewportRect: renamed.viewportRect, isInViewport: true, isCovered: false,
                    viewportSizeInCSSPixels: renamed.viewportSizeInCSSPixels, windowMetrics: renamed.windowMetrics, devicePixelRatio: renamed.devicePixelRatio,
                    pageAddress: renamed.pageAddress, frameInCoreGraphicsGlobalCoordinates: renamed.frameInCoreGraphicsGlobalCoordinates,
                    centrePointInCoreGraphicsGlobalCoordinates: renamed.centrePointInCoreGraphicsGlobalCoordinates,
                    isHorizontalPlacementCertain: true
                )
                lane.locationToReturn = .success(renamed)
            },
            { lane in
                lane.locationToReturn = .success(Self.buttonLocation(
                    extensionCentre: CGPoint(x: 146, y: 566),
                    viewportRect: Self.buttonViewportRect.offsetBy(dx: 0, dy: 200)
                ))
            },
            { lane in lane.hitElementsToReturn = [Self.hitFacts(title: "Cancel order")] },
            { lane in lane.locationToReturn = .failure(BrowserLaneError.elementGone) },
        ]
        for change in changes {
            let screen = FakeComputerUseScreen()
            screen.browserClickAsksFirst = true
            let lane = Self.makeLane()
            screen.whileTheCardIsUp = { change(lane) }
            let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
            let stepResult = await session.runStep([clickCall()])
            #expect(results(stepResult).first?.resultText.hasPrefix("Error: " + BrowserStepRules.pageChangedWhileTheUserDecidedReason) == true)
            #expect(screen.performedActions.isEmpty)
        }
    }

    /// The gate runs the browser click's own check again after the mouse
    /// card's "Go ahead" and after the consent card's yes, and nothing
    /// fires when it says the page changed. (Modifier keys are faked as
    /// held, so even a click that got through would post nothing.)
    @Test func theGateChecksABrowserClickAgainAfterEitherCard() async {
        let nextClick = CompanionScreenAction.click(screenshotPixel: CGPoint(x: 10, y: 10), label: "Next", screenNumber: nil)
        func performClick(_ coordinator: (ScreenActionCoordinator, ScreenActionTurnToken, UUID, LoggedEntries), recheckCount: DeliveryCount) async -> ComputerUseStepPerformance {
            await coordinator.0.performActionInComputerUseRun(
                nextClick,
                screenCapture: FakeComputerUseScreen.capture(imageData: Data()),
                userUtterance: "go to the next page",
                turnToken: coordinator.1,
                runApproval: ComputerUseRunApproval(),
                stepDescription: "click “Next”",
                recheckBrowserClickAfterAsking: {
                    recheckCount.count += 1
                    return BrowserStepRules.pageChangedWhileTheUserDecidedReason
                }
            )
        }
        // The mouse card.
        let mouseCardCoordinator = makeCoordinator(mode: .allowEverythingWithoutAsking)
        defer { mouseCardCoordinator.0.finishComputerUseRun(mouseCardCoordinator.2) }
        mouseCardCoordinator.0.waitUntilNoModifierKeyIsHeld = { false }
        mouseCardCoordinator.0.mouseHandOffWait = { _ in try await Task.sleep(for: .seconds(30)) }
        mouseCardCoordinator.0.computerUseRunInputState = ComputerUseRunInputState(userIsWorkingAlongside: true)
        let mouseCardRechecks = DeliveryCount()
        let mouseCardTask = Task { @MainActor in await performClick(mouseCardCoordinator, recheckCount: mouseCardRechecks) }
        for _ in 0..<400 where mouseCardCoordinator.0.pendingMouseHandOff == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(mouseCardRechecks.count == 0)
        mouseCardCoordinator.0.answerMouseHandOff(goAhead: true)
        let mouseCardPerformance = await mouseCardTask.value
        #expect(mouseCardPerformance.outcome == .notPerformed(reason: BrowserStepRules.pageChangedWhileTheUserDecidedReason))
        #expect(mouseCardRechecks.count == 1)
        #expect(mouseCardCoordinator.3.entries.last?.outcome == .screenChanged)

        // The consent card.
        let consentCoordinator = makeCoordinator(mode: .confirmEachAction)
        defer { consentCoordinator.0.finishComputerUseRun(consentCoordinator.2) }
        consentCoordinator.0.waitUntilNoModifierKeyIsHeld = { false }
        let consentRechecks = DeliveryCount()
        let consentTask = Task { @MainActor in await performClick(consentCoordinator, recheckCount: consentRechecks) }
        for _ in 0..<400 where consentCoordinator.0.pendingConsent == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(consentCoordinator.0.pendingConsent != nil)
        #expect(consentRechecks.count == 0)
        consentCoordinator.0.confirmPendingActions()
        let consentPerformance = await consentTask.value
        #expect(consentPerformance.outcome == .notPerformed(reason: BrowserStepRules.pageChangedWhileTheUserDecidedReason))
        #expect(consentRechecks.count == 1)
    }

    /// elfhub's own click-through overlay (the pill, marks, a card) over the
    /// element: the hit test is made inside the browser's own app instead,
    /// but only when the browser's window is the topmost other window there.
    @Test func elfhubsOwnOverlayOverTheElementIsLookedThrough() {
        let elfhub: pid_t = 10
        let browser: pid_t = 20
        let notes: pid_t = 30
        let point = CGPoint(x: 140, y: 360)
        typealias Window = WindowOwnerAtPoint.WindowListEntry
        let overlay = Window(ownerProcessIdentifier: elfhub, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), alpha: 1, layer: 25)
        let browserWindow = Window(ownerProcessIdentifier: browser, bounds: CGRect(x: 0, y: 25, width: 1200, height: 775), alpha: 1)
        let notesWindow = Window(ownerProcessIdentifier: notes, bounds: CGRect(x: 100, y: 300, width: 300, height: 200), alpha: 1)
        func source(systemHitOwner: pid_t?, windows: [Window]) -> BrowserStepRules.HitTestSource {
            BrowserStepRules.hitTestSource(
                systemHitOwner: systemHitOwner,
                ownProcessIdentifier: elfhub,
                browserProcessIdentifier: browser,
                topmostOtherWindowOwner: WindowOwnerAtPoint.owningProcess(at: point, in: windows, ownProcessIdentifier: elfhub)
            )
        }
        // The system's hit test found the browser itself: it stands.
        #expect(source(systemHitOwner: browser, windows: [overlay, browserWindow]) == .systemWide)
        #expect(source(systemHitOwner: notes, windows: [overlay, notesWindow, browserWindow]) == .systemWide)
        // It found elfhub's overlay: the browser's own hit test, when its window is the topmost other one.
        #expect(source(systemHitOwner: elfhub, windows: [overlay, browserWindow]) == .browserApplication)
        // Another app's window is above the browser there: nothing usable.
        #expect(source(systemHitOwner: elfhub, windows: [overlay, notesWindow, browserWindow]) == .nothingUsable)
        // No window of the browser there at all.
        #expect(source(systemHitOwner: elfhub, windows: [overlay]) == .nothingUsable)
        #expect(BrowserStepRules.hitTestSource(systemHitOwner: elfhub, ownProcessIdentifier: elfhub, browserProcessIdentifier: nil, topmostOtherWindowOwner: browser)
            == .nothingUsable)
    }

    @Test func aClickWhoseHitTestLandsOutsideThePageIsRefused() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane(hitElements: [Self.hitFacts(role: "AXToolbar", title: nil, isInsideWebContent: false)])
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([clickCall()])
        #expect(results(stepResult).first?.resultText.hasPrefix("Error: " + BrowserStepRules.outsideThePageReason(elementNumber: 1)) == true)
        #expect(screen.performedActions.isEmpty)
    }

    @Test func aClickWhosePointIsntInsideTheWebAreaIsRefusedBeforeTheHitTest() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        // Its centre is below the viewport: under the browser's bottom bar.
        let lowViewportRect = CGRect(x: 100, y: 695, width: 80, height: 20)
        lane.locationToReturn = .success(Self.buttonLocation(extensionCentre: CGPoint(x: 146, y: 805), viewportRect: lowViewportRect))
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([clickCall()])
        #expect(results(stepResult).first?.resultText.hasPrefix("Error: " + BrowserStepRules.outsideThePageReason(elementNumber: 1)) == true)
        #expect(lane.hitTestPoints.isEmpty)
        #expect(screen.performedActions.isEmpty)
    }

    @Test func aClickWhereAnotherElementIsHitIsRefused() async {
        let screen = FakeComputerUseScreen()
        // A cookie banner's button over it: another frame altogether.
        let lane = Self.makeLane(hitElements: [Self.hitFacts(title: "Accept cookies", frame: CGRect(x: 0, y: 340, width: 1200, height: 60))])
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([clickCall()])
        #expect(results(stepResult).first?.resultText.hasPrefix("Error: " + BrowserStepRules.somethingElseIsThereReason(elementNumber: 1)) == true)
        #expect(screen.performedActions.isEmpty)
    }

    @Test func aClickWhereAnotherAppIsHitIsRefused() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane(hitElements: [Self.hitFacts(bundleIdentifier: "com.apple.Notes")])
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([clickCall()])
        #expect(results(stepResult).first?.resultText.hasPrefix("Error: " + BrowserStepRules.somethingElseIsThereReason(elementNumber: 1)) == true)
        #expect(screen.performedActions.isEmpty)
    }

    @Test func aRoleOrNameMismatchIsRefusedAndTheOutlineIsDropped() async {
        for mismatchedHit in [Self.hitFacts(role: "AXTextField"), Self.hitFacts(title: "Cancel order"), Self.hitFacts(role: "AXLink")] {
            let screen = FakeComputerUseScreen()
            let lane = Self.makeLane(hitElements: [mismatchedHit])
            let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
            let stepResult = await session.runStep([clickCall()])
            #expect(results(stepResult).first?.resultText.hasPrefix("Error: " + BrowserLaneError.elementChanged.explanation) == true)
            #expect(screen.performedActions.isEmpty)
            // Like an element gone: never retried with the old number.
            #expect(session.latestBrowserOutline == nil)
        }
    }

    @Test func theHitElementMayBeTheControlsTextInsideIt() {
        let textInsideTheButton = Self.hitFacts(role: "AXStaticText", title: "Place order", frame: CGRect(x: 110, y: 352, width: 60, height: 16))
        let verdict = BrowserStepRules.hitTestVerdict(
            hitElements: [textInsideTheButton, Self.hitFacts()],
            locatedFrame: Self.buttonScreenFrame,
            browserBundleIdentifier: Self.chrome,
            outlineElement: Self.outline().elements[0]
        )
        #expect(verdict == .matches)
    }

    @Test func aPlacementTheExtensionDisagreesWithIsRefused() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        // The extension puts it 120 points lower (devtools docked, say).
        lane.locationToReturn = .success(Self.buttonLocation(extensionCentre: CGPoint(x: 140, y: 480)))
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([clickCall()])
        #expect(results(stepResult).first?.resultText.hasPrefix("Error: " + BrowserStepRules.placementUncertainReason(elementNumber: 1)) == true)
        #expect(screen.performedActions.isEmpty)
    }

    @Test func aCoveredElementIsRefused() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        lane.locationToReturn = .success(Self.buttonLocation(isCovered: true))
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([clickCall()])
        #expect(results(stepResult).first?.resultText.hasPrefix("Error: " + BrowserStepRules.coveredReason(elementNumber: 1)) == true)
        #expect(screen.performedActions.isEmpty)
    }

    @Test func aGoneElementDropsTheOutline() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        lane.locationToReturn = .failure(BrowserLaneError.elementGone)
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([clickCall()])
        #expect(results(stepResult).first?.resultText.hasPrefix("Error: " + BrowserLaneError.elementGone.explanation) == true)
        #expect(session.latestBrowserOutline == nil)
        let nextRound = await session.runStep([clickCall("again")])
        #expect(results(nextRound).first?.resultText.hasPrefix("Error: " + BrowserStepRules.noOutlineYetReason) == true)
    }

    @Test func browserClickAsksForTheMouseLikeAnyPointerClick() async {
        let screenActionCoordinator = ScreenActionCoordinator.withThrowawayPreferences()
        screenActionCoordinator.setActionModeEnabled(true)
        screenActionCoordinator.hasAccessibilityPermission = { true }
        screenActionCoordinator.mouseHandOffWait = { _ in try await Task.sleep(for: .seconds(30)) }
        let turnToken = screenActionCoordinator.beginTurn()
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier) }
        screenActionCoordinator.computerUseRunInputState = ComputerUseRunInputState(userIsWorkingAlongside: true, userHandedOverTheMouse: false, lastStepWasElementStep: true)
        let screen = FakeComputerUseScreen()
        screen.performThrough = { action, capture, stepDescription in
            await screenActionCoordinator.performActionInComputerUseRun(
                action, screenCapture: capture, userUtterance: "place my order", turnToken: turnToken,
                runApproval: ComputerUseRunApproval(), stepDescription: stepDescription
            )
        }
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let roundTask = Task { @MainActor in await session.runStep([clickCall()]) }
        for _ in 0..<400 where screenActionCoordinator.pendingMouseHandOff == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        // The mouse card is up for the browser click, and nothing fired.
        #expect(screenActionCoordinator.pendingMouseHandOff != nil)
        #expect(!screenActionCoordinator.isRunningActions)
        screenActionCoordinator.answerMouseHandOff(goAhead: false)
        let stepResult = await roundTask.value
        #expect(results(stepResult).first?.resultText.hasPrefix("Not executed: this step needs the mouse or keyboard") == true)
        #expect(session.pauseReason == .waitingForTheMouse)
    }

    /// A fill takes the page's keyboard focus, so it asks for the mouse and
    /// keys as typing does while the user works alongside; a scroll-to doesn't.
    @Test func aBrowserFillAsksForTheKeyboardLikeTyping() {
        let alongside = ComputerUseRunInputState(userIsWorkingAlongside: true)
        let fill = CompanionScreenAction.fillBrowserField(elementNumber: 2, fieldName: "Email", text: "a@b.c")
        #expect(MouseHandOffDecision.needsToAsk(step: fill, inputState: alongside))
        #expect(MouseHandOffDecision.needsToAsk(step: .type(text: "a@b.c"), inputState: alongside))
        #expect(!MouseHandOffDecision.needsToAsk(step: fill, inputState: ComputerUseRunInputState()))
        #expect(!MouseHandOffDecision.needsToAsk(step: .scrollBrowserElementIntoView(elementNumber: 2, elementName: "Email"), inputState: alongside))
        #expect(MouseHandOffDecision.needsToAsk(step: .click(screenshotPixel: CGPoint(x: 5, y: 5), label: nil, screenNumber: nil), inputState: alongside))
        // It uses the keyboard: the user's input before it is judged as before typing.
        #expect(!fill.leavesThePointerAndKeysAlone)
        #expect(CompanionScreenAction.scrollBrowserElementIntoView(elementNumber: 2, elementName: "Email").leavesThePointerAndKeysAlone)
    }

    /// While the user works alongside, a fill waits for "Go ahead" on the
    /// mouse card; "Not now" leaves the field untouched.
    @Test func aFillWhileTheUserWorksAlongsideWaitsForTheMouseCard() async {
        let coordinator = makeCoordinator(mode: .allowEverythingWithoutAsking)
        defer { coordinator.0.finishComputerUseRun(coordinator.2) }
        coordinator.0.computerUseRunInputState.userIsWorkingAlongside = true
        let deliveries = DeliveryCount()
        let fillTask = Task { @MainActor in
            await performFill(.fillBrowserField(elementNumber: 6, fieldName: "Message", text: "see you then"), host: Self.shopHost,
                              userUtterance: "leave a note", coordinator: coordinator, deliveries: deliveries)
        }
        for _ in 0..<400 where coordinator.0.pendingMouseHandOff == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        let handOff = coordinator.0.pendingMouseHandOff
        #expect(handOff != nil)
        #expect(deliveries.count == 0)
        coordinator.0.answerMouseHandOff(goAhead: false)
        let performance = await fillTask.value
        #expect(performance.outcome == .waitingForTheMouse)
        #expect(deliveries.count == 0)
    }

    // MARK: - browser_fill: judged like typing

    private func consentContext(_ action: CompanionScreenAction, host: String, userUtterance: String) -> ScreenActionConsentContext {
        var facts = BrowserStepRules.elementFacts(of: Self.outline(host: host).elements[5], outline: Self.outline(host: host), browserBundleIdentifier: Self.chrome)
        facts.webPageHost = host
        return ScreenActionConsentContext(
            action: action,
            targetElementFacts: facts,
            frontmostApplicationBundleIdentifier: Self.chrome,
            isTargetApplicationPrivacyBlocked: false,
            userUtterance: userUtterance
        )
    }

    @Test func aFillIsJudgedExactlyAsTypingItsText() {
        let cases: [(text: String, host: String, userUtterance: String)] = [
            ("thanks, see you then", "mail.google.com", "reply to Sam"),
            ("thanks, see you then\n", "mail.google.com", "reply to Sam"),
            ("thanks, see you then\n", "mail.google.com", "reply to Sam and send it"),
            ("hello\n", "shop.example", "write hello"),
            ("my note", "shop.example", "add a note"),
        ]
        for testCase in cases {
            let fillContext = consentContext(.fillBrowserField(elementNumber: 6, fieldName: "Message", text: testCase.text), host: testCase.host, userUtterance: testCase.userUtterance)
            let typingContext = consentContext(.type(text: testCase.text), host: testCase.host, userUtterance: testCase.userUtterance)
            #expect(ConsentPolicy.evaluate(fillContext) == ConsentPolicy.evaluate(typingContext))
            #expect(ConsentPolicy.consequentialEffect(of: fillContext) == ConsentPolicy.consequentialEffect(of: typingContext))
        }
        // A new line in a mail page sends, as typing it would.
        let sendingFill = consentContext(.fillBrowserField(elementNumber: 6, fieldName: "Message", text: "hi\n"), host: "mail.google.com", userUtterance: "reply hi")
        #expect(ConsentPolicy.consequentialEffect(of: sendingFill) == .send)
        #expect(ConsentPolicy.isTypingLike(.fillBrowserField(elementNumber: 6, fieldName: nil, text: "x")))
    }

    /// A coordinator in a run, its entries kept.
    private func makeCoordinator(mode: ScreenActionExecutionMode) -> (ScreenActionCoordinator, ScreenActionTurnToken, UUID, LoggedEntries) {
        let screenActionCoordinator = ScreenActionCoordinator.withThrowawayPreferences()
        screenActionCoordinator.setActionModeEnabled(true)
        screenActionCoordinator.hasAccessibilityPermission = { true }
        screenActionCoordinator.setExecutionMode(mode)
        let loggedEntries = LoggedEntries()
        screenActionCoordinator.recordComputerUseAuditEntry = { loggedEntries.entries.append($0) }
        // Never the Mac's real Secure Event Input or the user's private websites.
        screenActionCoordinator.isSecureEventInputActive = { false }
        screenActionCoordinator.isWebsitePrivate = { _ in false }
        let turnToken = screenActionCoordinator.beginTurn()
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        return (screenActionCoordinator, turnToken, runIdentifier, loggedEntries)
    }

    final class LoggedEntries {
        var entries: [ComputerUseAuditEntry] = []
    }

    private func fillTarget(host: String, element: BrowserLaneNumberedElement, deliveries: DeliveryCount) -> BrowserElementStepTarget {
        BrowserElementStepTarget(
            elementFacts: BrowserStepRules.elementFacts(of: element, outline: Self.outline(host: host), browserBundleIdentifier: Self.chrome),
            deliver: { @MainActor in
                deliveries.count += 1
                return .done
            }
        )
    }

    final class DeliveryCount {
        var count = 0
    }

    private func performFill(
        _ action: CompanionScreenAction,
        host: String,
        element givenElement: BrowserLaneNumberedElement? = nil,
        userUtterance: String,
        coordinator: (ScreenActionCoordinator, ScreenActionTurnToken, UUID, LoggedEntries),
        deliveries: DeliveryCount,
        highImpactContext: ComputerUseHighImpactContext = ComputerUseHighImpactContext()
    ) async -> ComputerUseStepPerformance {
        await coordinator.0.performActionInComputerUseRun(
            action,
            screenCapture: FakeComputerUseScreen.capture(imageData: Data()),
            userUtterance: userUtterance,
            turnToken: coordinator.1,
            runApproval: ComputerUseRunApproval(),
            stepDescription: "fill the message",
            highImpactContext: highImpactContext,
            browserElementTarget: fillTarget(host: host, element: givenElement ?? Self.outline().elements[5], deliveries: deliveries)
        )
    }

    /// The gate's Secure Event Input and private websites are the test's
    /// own: either makes a fill the user's step, and nothing is filled.
    @Test func theGateUsesTheSecureInputAndPrivateWebsitesItIsGiven() async {
        let secureInputCoordinator = makeCoordinator(mode: .allowEverythingWithoutAsking)
        defer { secureInputCoordinator.0.finishComputerUseRun(secureInputCoordinator.2) }
        secureInputCoordinator.0.isSecureEventInputActive = { true }
        let secureInputDeliveries = DeliveryCount()
        let secureInputPerformance = await performFill(.fillBrowserField(elementNumber: 6, fieldName: "Message", text: "see you then"), host: Self.shopHost,
                                                       userUtterance: "leave a note", coordinator: secureInputCoordinator, deliveries: secureInputDeliveries)
        guard case .handedToUser = secureInputPerformance.outcome else {
            Issue.record("expected the user's step under Secure Event Input, got \(secureInputPerformance.outcome)")
            return
        }
        #expect(secureInputDeliveries.count == 0)

        let privateWebsiteCoordinator = makeCoordinator(mode: .allowEverythingWithoutAsking)
        defer { privateWebsiteCoordinator.0.finishComputerUseRun(privateWebsiteCoordinator.2) }
        privateWebsiteCoordinator.0.isWebsitePrivate = { $0 == Self.shopHost }
        let privateWebsiteDeliveries = DeliveryCount()
        let privateWebsitePerformance = await performFill(.fillBrowserField(elementNumber: 6, fieldName: "Message", text: "see you then"), host: Self.shopHost,
                                                          userUtterance: "leave a note", coordinator: privateWebsiteCoordinator, deliveries: privateWebsiteDeliveries)
        guard case .handedToUser = privateWebsitePerformance.outcome else {
            Issue.record("expected the user's step on a private website, got \(privateWebsitePerformance.outcome)")
            return
        }
        #expect(privateWebsiteDeliveries.count == 0)
    }

    /// "Ask first": the run's first step shows the card, as typing would.
    @Test func aFillShowsTheConsentCardWhereTypingWould() async {
        let coordinator = makeCoordinator(mode: .confirmEachAction)
        defer { coordinator.0.finishComputerUseRun(coordinator.2) }
        let deliveries = DeliveryCount()
        let fillTask = Task { @MainActor in
            await performFill(.fillBrowserField(elementNumber: 6, fieldName: "Message", text: "see you then"), host: Self.shopHost,
                              userUtterance: "leave a note", coordinator: coordinator, deliveries: deliveries)
        }
        for _ in 0..<400 where coordinator.0.pendingConsent == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(coordinator.0.pendingConsent != nil)
        // The card shows the text, as typing's card does: the user approves what goes in.
        #expect(coordinator.0.pendingConsent?.summary.contains("\"see you then\"") == true)
        #expect(deliveries.count == 0)
        coordinator.0.cancelPendingActions(speakDenial: false)
        let performance = await fillTask.value
        #expect(performance.outcome == .declinedByUser)
        #expect(deliveries.count == 0)
        // The action log keeps only the length.
        #expect(!coordinator.3.entries.isEmpty)
        #expect(coordinator.3.entries.allSatisfy { !$0.actionSummary.contains("see you then") && $0.actionSummary.contains("12 characters") })
    }

    /// What a fill keeps after it ran: its receipt (the trace's line) and
    /// the action log say the length, never the text.
    @Test func aFillsReceiptAndLogEntryKeepOnlyItsLength() async {
        let coordinator = makeCoordinator(mode: .allowEverythingWithoutAsking)
        defer { coordinator.0.finishComputerUseRun(coordinator.2) }
        let deliveries = DeliveryCount()
        let performance = await performFill(.fillBrowserField(elementNumber: 6, fieldName: "Message", text: "see you then"), host: Self.shopHost,
                                            userUtterance: "leave a note", coordinator: coordinator, deliveries: deliveries)
        #expect(performance.outcome == .performed)
        #expect(performance.receipt?.actionDescription.contains("12 characters") == true)
        #expect(performance.receipt?.actionDescription.contains("see you then") == false)
        #expect(coordinator.3.entries.allSatisfy { !$0.actionSummary.contains("see you then") })
    }

    @Test func aFillTheUserSaidToSendIsHeldOnceForACheck() async {
        let coordinator = makeCoordinator(mode: .allowEverythingWithoutAsking)
        defer { coordinator.0.finishComputerUseRun(coordinator.2) }
        let deliveries = DeliveryCount()
        let performance = await performFill(.fillBrowserField(elementNumber: 6, fieldName: "Message", text: "see you then\n"), host: "mail.google.com",
                                            userUtterance: "reply see you then to Sam and send it", coordinator: coordinator, deliveries: deliveries)
        #expect(performance.outcome == .heldForCheck(effect: .send))
        #expect(deliveries.count == 0)
    }

    @Test func anOrdinaryFillGoesThroughTheExtensionWithOneLogEntry() async {
        let coordinator = makeCoordinator(mode: .allowEverythingWithoutAsking)
        defer { coordinator.0.finishComputerUseRun(coordinator.2) }
        let deliveries = DeliveryCount()
        let performance = await performFill(.fillBrowserField(elementNumber: 2, fieldName: "Email", text: "sam@example.com"), host: Self.shopHost,
                                            element: Self.outline().elements[1], userUtterance: "fill in my email", coordinator: coordinator, deliveries: deliveries)
        #expect(performance.outcome == .performed)
        #expect(deliveries.count == 1)
        #expect(coordinator.3.entries.count == 1)
        #expect(coordinator.3.entries.first?.actionKind == "browser_fill")
        #expect(coordinator.3.entries.first?.outcome == .performed)
        #expect(coordinator.3.entries.first?.actionSummary.contains("sam@example.com") == false)
        #expect(performance.receipt?.actionDescription == "fill “Email” with 15 characters")
    }

    @Test func aFillOnAPrivateWebsiteIsTheUsersStepAtTheGate() {
        let element = Self.outline().elements[1]
        let resolvedAction = ScreenActionCoordinator.resolveBrowserElementStep(
            .fillBrowserField(elementNumber: 2, fieldName: "Email", text: "x"),
            target: BrowserElementStepTarget(
                elementFacts: BrowserStepRules.elementFacts(of: element, outline: Self.outline(host: "mybank.example"), browserBundleIdentifier: Self.chrome),
                deliver: { .done }
            ),
            userUtterance: "fill it",
            isSecureEventInputActive: false,
            isApplicationPrivacyBlocked: { _ in false },
            isWebsitePrivate: { $0 == "mybank.example" }
        )
        guard case .usersStep = resolvedAction.consentDecision else {
            Issue.record("expected the user's step, got \(resolvedAction.consentDecision)")
            return
        }
    }

    // MARK: - Secret fields are the user's turn

    /// Every secret kind, filled or clicked: the run waits for the user's turn with the right words and no value, and
    /// picks up when the page moves on — never typed or clicked instead.
    @Test func everySecretKindWaitsForTheUsersTurnAndPicksUpWhenThePageMovesOn() async {
        let kinds: [(BrowserLaneSensitiveField, String)] = [
            (.password, "password"), (.oneTimeCode, "one-time code"), (.card, "card details"),
            (.identityNumber, "identity number"), (.bankAccount, "bank details"),
        ]
        for (kind, kindWords) in kinds {
            for usesClick in [false, true] {
                let screen = FakeComputerUseScreen()
                let lane = Self.makeLane()
                let shopOutline = Self.outline()
                var elements = shopOutline.elements
                elements[2] = Self.element(number: 3, role: "textbox", name: "Secret", tagName: "input", sensitiveField: kind, isFillable: true)
                lane.outlineToReturn = .success(BrowserLaneNumberedOutline(
                    connectionIdentifier: shopOutline.connectionIdentifier,
                    pageHost: shopOutline.pageHost,
                    pageAddress: shopOutline.pageAddress,
                    pageTitle: shopOutline.pageTitle,
                    headings: shopOutline.headings,
                    elements: elements,
                    isTruncated: false,
                    viewportSizeInCSSPixels: Self.viewportSize,
                    outlineToken: shopOutline.outlineToken,
                    documentToken: shopOutline.documentToken
                ))
                lane.usersTurnStatesToReturn = [.success(FakeBrowserStepLane.turnState()), .success(FakeBrowserStepLane.turnState()),
                                                .success(FakeBrowserStepLane.turnState("https://shop.example/checkout/review", document: "document-2"))]
                var usersTurnTexts: [String] = []
                let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
                session.onUsersTurn = { usersTurnTexts.append($0) }
                let stepResult = await session.runStep([usesClick ? clickCall(number: 3) : fillCall(number: 3, text: "hunter2")])
                let expectedText = "Your turn: enter the \(kindWords) in shop.example — I'll pick up when the page moves on"
                #expect(usersTurnTexts == [expectedText], "\(kind) click \(usesClick)")
                #expect(screen.usersTurnTexts == [expectedText], "\(kind) click \(usesClick)")
                #expect(stepResult.ending == nil, "\(kind) click \(usesClick): the run goes on")
                #expect(session.pauseReason == nil)
                #expect(results(stepResult).first?.resultText.contains("the page moved on") == true)
                #expect(results(stepResult).first?.resultText.contains("hunter2") == false)
                #expect(lane.filledTexts.isEmpty)
                #expect(lane.locatedElementNumbers.isEmpty)
                #expect(screen.performedActions.isEmpty)
                #expect(screen.browserElementStepActions.isEmpty)
                #expect(screen.browserStepActionLogEntries.last?.outcome == .handedToUser)
                #expect(screen.usersTurnEndedCount == 1)
                #expect(screen.usersTurnResumes == [true])
            }
        }
    }

    /// The field filled and the focus gone from it picks up too; filled while still typing in it doesn't, nor a value
    /// that was there before the user ever went into it.
    @Test func aFieldFilledAndLeftPicksUpButNotWhileTheUserIsStillInIt() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        lane.usersTurnStatesToReturn = [
            .success(FakeBrowserStepLane.turnState(value: true)),             // autofilled before: not the user's doing
            .success(FakeBrowserStepLane.turnState(value: true)),
            .success(FakeBrowserStepLane.turnState(value: false, focus: true)),
            .success(FakeBrowserStepLane.turnState(value: true, focus: true)), // still typing
            .success(FakeBrowserStepLane.turnState(value: true, focus: false)), // done and left
        ]
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([fillCall(number: 3, text: "x")])
        #expect(stepResult.ending == nil)
        #expect(lane.usersTurnStateCount == 5)
        #expect(results(stepResult).first?.resultText.contains("the page moved on") == true)
    }

    @Test func continueOrGoOnPicksUpTheRun() async {
        // The card's Continue.
        let screen = FakeComputerUseScreen()
        screen.usersTurnContinuedAfterChecks = 3
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([fillCall(number: 3, text: "x")])
        #expect(stepResult.ending == nil)
        #expect(results(stepResult).first?.resultText.contains("the user said to go on") == true)
        #expect(lane.filledTexts.isEmpty)
        #expect(screen.performedActions.isEmpty)

        // "go on" said to the run.
        let steeringScreen = FakeComputerUseScreen()
        let steeringLane = Self.makeLane()
        let steeringSession = await sessionThatReadTheOutline(screen: steeringScreen, lane: steeringLane)
        let steering = ScreenAgentSteering(conversationIdentifier: nil)
        steering.beginAcceptingWords()
        steeringSession.steering = steering
        steeringScreen.onWait = { waitCount in
            if waitCount == 4 { _ = steering.receive("ok go on") }
        }
        let steeredResult = await steeringSession.runStep([fillCall(number: 3, text: "x")])
        #expect(steeredResult.ending == nil)
        #expect(results(steeredResult).first?.resultText.contains("the user said to go on") == true)
        #expect(steeringLane.filledTexts.isEmpty)
        #expect(BrowserStepRules.saysToGoOn("Go on!"))
        #expect(BrowserStepRules.saysToGoOn("I'm done"))
        #expect(!BrowserStepRules.saysToGoOn("don't go on"))
        #expect(!BrowserStepRules.saysToGoOn("just type my password, it's hunter2"))
    }

    /// The user's turn is their time, like an approval card's: it never uses up the run's time on the screen.
    @Test func theUsersTurnCountsAsWaitingForTheUserNotAsTheRunsWork() async {
        let screen = FakeComputerUseScreen()
        screen.usersTurnContinuedAfterChecks = 5
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let approvalWaitBefore = session.requestBudget.approvalWaitSeconds
        let activeSecondsBefore = session.requestBudget.activeSecondsUsed
        let stepResult = await session.runStep([fillCall(number: 3, text: "x")])
        #expect(stepResult.ending == nil)
        // Four half-second looks after the first.
        #expect(session.requestBudget.approvalWaitSeconds - approvalWaitBefore == 2)
        #expect(session.requestBudget.approvalsAsked == 0)
        #expect(session.requestBudget.activeSecondsUsed - activeSecondsBefore < 1)
    }

    /// The screen locking while the user's turn waits pauses the run for the screen (picked up when they're
    /// back), never "stopped" as if the user had stopped it.
    @Test func theScreenLockingDuringTheUsersTurnPausesTheRunUntilTheyreBack() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        screen.onWait = { waitCount in
            if waitCount == 2 { screen.screenUnavailabilityToReturn = .screenLocked }
        }
        let stepResult = await session.runStep([fillCall(number: 3, text: "x")])
        let pausedText = "paused: the screen locked — I'll pick up when you're back"
        #expect(stepResult.ending == .stopNow(spokenReason: pausedText))
        #expect(session.screenUnavailabilityThatEndedTheRun == .screenLocked)
        #expect(session.stepLeftWaitingForApproval != nil)
        #expect(results(stepResult).first?.resultText.contains(pausedText) == true)
        #expect(results(stepResult).first?.resultText.contains("stopped") == false)
        #expect(lane.filledTexts.isEmpty)
        #expect(screen.usersTurnResumes == [false])
        #expect(BrowserStepRules.usersTurnPausedForTheScreenText(.wentToSleep) == "paused: the Mac went to sleep — I'll pick up when you're back")
    }

    /// Ten minutes with no change: the run pauses (kept like other paused work), nothing typed.
    @Test func tenMinutesWithoutTheUsersTurnLeavesTheRunPaused() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let startedAt = screen.now
        let stepResult = await session.runStep([fillCall(number: 4, text: "4242 4242 4242 4242")])
        #expect(stepResult.ending == .stopNow(spokenReason: nil))
        #expect(session.pauseReason == .waitingForTheUsersTurn)
        #expect(screen.now.timeIntervalSince(startedAt) >= BrowserStepRules.usersTurnTimeoutSeconds)
        #expect(screen.now.timeIntervalSince(startedAt) < BrowserStepRules.usersTurnTimeoutSeconds + 5)
        #expect(screen.usersTurnResumes == [false])
        #expect(results(stepResult).first?.resultText.contains("4242") == false)
        #expect(lane.filledTexts.isEmpty)
        #expect(screen.performedActions.isEmpty)
        #expect(ScreenAgentPauseReason.waitingForTheUsersTurn.explanation == "it was the user's turn to enter something secret, and they hadn't yet")
    }

    /// Reading the outline hands its controls, placed on screen, to the pointer steps' gate; the user's turn and
    /// its resume keep them (only the next outline replaces them).
    @Test func theOutlinesSecretFieldsReachThePointerStepsAndOutliveTheUsersTurn() async {
        let screen = FakeComputerUseScreen()
        screen.usersTurnContinuedAfterChecks = 2
        let lane = Self.makeLane()
        lane.usersTurnStatesToReturn = [.success(FakeBrowserStepLane.turnState())]
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        #expect(screen.notedWebPageControlFacts.count == 1)
        let pageFacts = screen.notedWebPageControlFacts.first
        #expect(pageFacts?.pageHost == Self.shopHost)
        #expect(pageFacts?.pageHasPaymentContext == true)
        let cardControl = pageFacts?.controls.first { $0.name == "Card number" }
        #expect(cardControl?.sensitiveField == .card)
        #expect(cardControl?.frameInCoreGraphicsGlobalCoordinates == CGRect(x: 100, y: 320, width: 200, height: 20))
        _ = await session.runStep([fillCall(number: 4, text: "4242")])
        #expect(screen.usersTurnResumes == [true])
        #expect(screen.notedWebPageControlFacts.count == 1)
    }

    /// Another tab in front (the user checking their mail for the code) is still the user's turn: its address
    /// never reads as the page moving on.
    @Test func anotherTabInFrontKeepsTheUsersTurnWaiting() async {
        let screen = FakeComputerUseScreen()
        screen.usersTurnContinuedAfterChecks = 5
        let lane = Self.makeLane()
        var otherTab = FakeBrowserStepLane.turnState("https://mail.example.org/inbox", document: "mail-document", present: false)
        otherTab.anotherTabIsActive = true
        lane.usersTurnStatesToReturn = [.success(FakeBrowserStepLane.turnState()), .success(otherTab), .success(otherTab), .success(otherTab)]
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([fillCall(number: 3, text: "x")])
        #expect(stepResult.ending == nil)
        #expect(results(stepResult).first?.resultText.contains("the user said to go on") == true)
        #expect(lane.usersTurnStateCount == 4)
    }

    /// The tab going to a private website while waiting is the user's step: the run ends there.
    @Test func aPrivateWebsiteWhileWaitingEndsTheRunAsTheUsersStep() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        lane.usersTurnStatesToReturn = [.success(FakeBrowserStepLane.turnState()), .failure(BrowserLaneError.privateWebsite)]
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([fillCall(number: 3, text: "x")])
        #expect(stepResult.ending == .stopNow(spokenReason: BrowserStepRules.privateWebsiteUsersStepReason))
        #expect(lane.filledTexts.isEmpty)
    }

    /// The moved-on rule, pure: only a new document, or the field filled and left. A page's own address change
    /// (pushState, a hash) or the field re-drawn by the page isn't the user's turn done.
    @Test func theMovedOnRuleReadsOnlyTheDocumentAndTheFieldsFlags() {
        let start = FakeBrowserStepLane.turnState()
        #expect(!BrowserStepRules.usersTurnHasMovedOn(start: start, now: start, fieldWasFocusedDuringTheTurn: false))
        #expect(!BrowserStepRules.usersTurnHasMovedOn(start: start, now: FakeBrowserStepLane.turnState("https://shop.example/checkout#done"), fieldWasFocusedDuringTheTurn: false))
        #expect(!BrowserStepRules.usersTurnHasMovedOn(start: start, now: FakeBrowserStepLane.turnState("https://shop.example/checkout/step-2"), fieldWasFocusedDuringTheTurn: true))
        #expect(BrowserStepRules.usersTurnHasMovedOn(start: start, now: FakeBrowserStepLane.turnState(document: "document-2"), fieldWasFocusedDuringTheTurn: false))
        #expect(!BrowserStepRules.usersTurnHasMovedOn(start: start, now: FakeBrowserStepLane.turnState(present: false), fieldWasFocusedDuringTheTurn: false))
        #expect(!BrowserStepRules.usersTurnHasMovedOn(start: start, now: FakeBrowserStepLane.turnState(present: false), fieldWasFocusedDuringTheTurn: true))
        #expect(!BrowserStepRules.usersTurnHasMovedOn(start: start, now: FakeBrowserStepLane.turnState(value: true), fieldWasFocusedDuringTheTurn: false))
        #expect(!BrowserStepRules.usersTurnHasMovedOn(start: start, now: FakeBrowserStepLane.turnState(value: true, focus: true), fieldWasFocusedDuringTheTurn: true))
        #expect(BrowserStepRules.usersTurnHasMovedOn(start: start, now: FakeBrowserStepLane.turnState(value: true), fieldWasFocusedDuringTheTurn: true))
    }

    @Test func aFieldTheExtensionRefusesAsSecretIsTheUsersStep() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        // The page made the Email field a one-time-code field since the outline.
        lane.fillResultToReturn = .failure(BrowserLaneError.fieldRefused(.oneTimeCode))
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([fillCall(number: 2, text: "123456")])
        #expect(stepResult.ending == .stopNow(spokenReason: BrowserStepRules.sensitiveFieldUsersStepReason(.oneTimeCode)))
        // Only the fill was tried: no typing after it.
        #expect(screen.performedActions.map { action -> Bool in
            if case .fillBrowserField = action { return true }
            return false
        } == [true])
    }

    // MARK: - The page's address before and after

    @Test func aPrivateWebsiteBeforeTheStepIsTheUsersStep() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        lane.activeTabHostsToReturn = [.failure(BrowserLaneError.privateWebsite)]
        let stepResult = await session.runStep([fillCall(text: "sam@example.com")])
        #expect(stepResult.ending == .stopNow(spokenReason: BrowserStepRules.privateWebsiteUsersStepReason))
        #expect(lane.filledTexts.isEmpty)
        #expect(screen.browserElementStepActions.isEmpty)
        #expect(screen.browserStepActionLogEntries.last?.outcome == .handedToUser)
    }

    @Test func aPrivateWebsiteAfterTheStepEndsTheRunAsTheUsersStep() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        lane.activeTabReadingsToReturn = [.success(Self.checkoutBeforeTheStep), .failure(BrowserLaneError.privateWebsite)]
        let stepResult = await session.runStep([clickCall()])
        #expect(screen.performedActions.count == 1)
        #expect(stepResult.ending == .stopNow(spokenReason: BrowserStepRules.wentToPrivateWebsiteUsersStepReason))
    }

    /// The race: right after the click the tab still shows the old page
    /// (the navigation hasn't started); the next reading has the new site
    /// pending. The check reads until two readings agree, so it sees it.
    @Test func aNavigationThatStartsJustAfterTheClickIsStillCaught() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        lane.activeTabReadingsToReturn = [
            .success(Self.checkoutBeforeTheStep),
            .success(FakeBrowserStepLane.reading("https://shop.example/checkout")),
            .success(FakeBrowserStepLane.reading("https://shop.example/checkout", pending: "https://pay.elsewhere.example/session", status: "loading")),
        ]
        let stepResult = await session.runStep([clickCall()])
        #expect(screen.performedActions.count == 1)
        #expect(stepResult.ending == .summarize(reason: BrowserStepRules.movedToAnotherSiteReason(host: "pay.elsewhere.example")))
        #expect(results(stepResult).first?.resultText.contains(ComputerUseSession.runEndedInstruction) == true)
        #expect(session.latestBrowserOutline == nil)
    }

    /// A blank tab (a new tab the click opened, still empty) is read again,
    /// never taken as "nothing changed"; a private website it then loads is
    /// the user's step.
    @Test func aBlankTabAfterTheClickIsReadAgainUntilItShowsWhereItGoes() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        lane.privateHosts = ["bank.example"]
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        lane.activeTabReadingsToReturn = [
            .success(Self.checkoutBeforeTheStep),
            .success(FakeBrowserStepLane.reading("", status: "loading")),
            .success(FakeBrowserStepLane.reading("about:blank", status: "loading")),
            .success(FakeBrowserStepLane.reading("about:blank", pending: "https://bank.example/login", status: "loading")),
        ]
        let stepResult = await session.runStep([clickCall()])
        #expect(stepResult.ending == .stopNow(spokenReason: BrowserStepRules.wentToPrivateWebsiteUsersStepReason))
        #expect(lane.activeTabReadingCount == 4)
    }

    /// A tab that never settles within 2 s (or can't be read) stops the run:
    /// where the step led can't be told.
    @Test func aTabThatNeverSettlesStopsTheRun() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        lane.activeTabReadingsToReturn = [.success(Self.checkoutBeforeTheStep), .success(FakeBrowserStepLane.reading("about:blank", status: "loading"))]
        let stepResult = await session.runStep([clickCall()])
        #expect(stepResult.ending == .summarize(reason: BrowserStepRules.unsettledAfterStepReason))
        #expect(screen.waitedSeconds.reduce(0, +) >= BrowserStepRules.afterStepCheckSeconds - 0.001)
        #expect(screen.waitedSeconds.reduce(0, +) <= BrowserStepRules.afterStepCheckSeconds + BrowserStepRules.afterStepCheckIntervalSeconds)

        let unreadableLane = Self.makeLane()
        let unreadableSession = await sessionThatReadTheOutline(screen: FakeComputerUseScreen(), lane: unreadableLane)
        unreadableLane.activeTabReadingsToReturn = [.success(Self.checkoutBeforeTheStep), .failure(BrowserLaneError.browserWindowNotInFront)]
        let unreadableResult = await unreadableSession.runStep([clickCall()])
        #expect(unreadableResult.ending == .summarize(reason: BrowserStepRules.unsettledAfterStepReason))
    }

    /// After a card, a link's address is read again: a page that pointed it somewhere else while the user decided
    /// gets nothing clicked; the same address is clicked.
    @Test func aLinksAddressIsReadAgainAfterTheCard() async {
        for (freshAddress, isClicked) in [("https://shop.example/pay", true), ("https://elsewhere.example/pay", false), (nil, false)] as [(String?, Bool)] {
            let screen = FakeComputerUseScreen()
            screen.browserClickAsksFirst = true
            let lane = FakeBrowserStepLane(
                outline: Self.outline(placeOrderLinkAddress: "https://shop.example/pay"),
                location: Self.buttonLocation(),
                webArea: ExtensionPageWebArea(pageAddress: "https://shop.example/checkout", frameInCoreGraphicsGlobalCoordinates: Self.webAreaFrame),
                hitElements: [Self.hitFacts()]
            )
            var linkLocation = Self.buttonLocation()
            linkLocation.linkAddress = "https://shop.example/pay"
            lane.locationToReturn = .success(linkLocation)
            screen.whileTheCardIsUp = {
                var freshLocation = Self.buttonLocation()
                freshLocation.linkAddress = freshAddress
                lane.locationToReturn = .success(freshLocation)
            }
            let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
            let stepResult = await session.runStep([clickCall()])
            #expect(screen.performedActions.isEmpty == !isClicked, "\(String(describing: freshAddress))")
            if !isClicked {
                #expect(results(stepResult).first?.resultText.hasPrefix("Error: " + BrowserStepRules.pageChangedWhileTheUserDecidedReason) == true)
            }
        }
    }

    /// A link's own address is checked before the click: a private website
    /// is the user's step and nothing is clicked (nor scrolled).
    @Test func aLinkToAPrivateWebsiteIsTheUsersStepBeforeAnythingHappens() async {
        let screen = FakeComputerUseScreen()
        let lane = FakeBrowserStepLane(
            outline: Self.outline(placeOrderLinkAddress: "https://bank.example/pay"),
            location: Self.buttonLocation(),
            webArea: ExtensionPageWebArea(pageAddress: "https://shop.example/checkout", frameInCoreGraphicsGlobalCoordinates: Self.webAreaFrame),
            hitElements: [Self.hitFacts()]
        )
        lane.privateHosts = ["bank.example"]
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([clickCall()])
        #expect(stepResult.ending == .stopNow(spokenReason: BrowserStepRules.linkToPrivateWebsiteUsersStepReason))
        #expect(screen.performedActions.isEmpty)
        #expect(lane.locatedElementNumbers.isEmpty)
        #expect(screen.browserStepActionLogEntries.last?.outcome == .handedToUser)
    }

    /// A link to another site may be clicked, but the result says where it
    /// goes and the run stops after it, even when the tab stays put.
    @Test func aLinkToAnotherSiteIsClickedThenTheRunStops() async {
        let screen = FakeComputerUseScreen()
        let lane = FakeBrowserStepLane(
            outline: Self.outline(placeOrderLinkAddress: "https://partner.example/offer"),
            location: Self.buttonLocation(),
            webArea: ExtensionPageWebArea(pageAddress: "https://shop.example/checkout", frameInCoreGraphicsGlobalCoordinates: Self.webAreaFrame),
            hitElements: [Self.hitFacts()]
        )
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([clickCall()])
        #expect(screen.performedActions.count == 1)
        #expect(results(stepResult).first?.resultText.contains("this opens partner.example") == true)
        #expect(stepResult.ending == .summarize(reason: BrowserStepRules.opensAnotherSiteReason(host: "partner.example")))
    }

    @Test func theCheckAfterAStepReadsTheTabUntilTwoReadingsAgree() {
        typealias Reading = BrowserLaneActiveTabReading
        let isPrivate: (String?) -> Bool = { $0 == "bank.example" }
        func verdict(_ reading: Reading?, after previousReading: Reading? = nil) -> BrowserStepRules.AfterStepVerdict {
            BrowserStepRules.afterStepVerdict(reading: reading, previousReading: previousReading, outlineHost: "shop.example", isPrivateHost: isPrivate)
        }
        let checkout = FakeBrowserStepLane.reading("https://shop.example/checkout")
        #expect(verdict(checkout) == .checkAgain)
        #expect(verdict(checkout, after: checkout) == .samePage)
        #expect(verdict(nil, after: checkout) == .checkAgain)
        #expect(verdict(FakeBrowserStepLane.reading("")) == .checkAgain)
        #expect(verdict(FakeBrowserStepLane.reading("about:blank"), after: FakeBrowserStepLane.reading("about:blank")) == .checkAgain)
        #expect(verdict(FakeBrowserStepLane.reading("chrome://newtab/"), after: FakeBrowserStepLane.reading("chrome://newtab/")) == .checkAgain)
        #expect(verdict(FakeBrowserStepLane.reading("https://elsewhere.example/")) == .movedToAnotherSite(host: "elsewhere.example"))
        #expect(verdict(FakeBrowserStepLane.reading("https://bank.example/")) == .wentToPrivateWebsite)
        #expect(verdict(FakeBrowserStepLane.reading("https://shop.example/checkout", pending: "https://bank.example/", status: "loading")) == .wentToPrivateWebsite)
        #expect(verdict(FakeBrowserStepLane.reading("https://shop.example/checkout", pending: "https://elsewhere.example/", status: "loading"))
            == .movedToAnotherSite(host: "elsewhere.example"))
        // Loading on the same site: read again until it has loaded and two readings agree.
        let loading = FakeBrowserStepLane.reading("https://shop.example/thanks", status: "loading")
        let loaded = FakeBrowserStepLane.reading("https://shop.example/thanks")
        #expect(verdict(loading, after: checkout) == .checkAgain)
        #expect(verdict(loading, after: loading) == .checkAgain)
        #expect(verdict(loaded, after: loading) == .checkAgain)
        #expect(verdict(loaded, after: loaded) == .samePage)
    }

    /// Before a browser step, a tab still loading (or with a navigation pending) is waited for, up to 2 s, and the
    /// address checked again: a page on its way to another site stops the run before anything is done there, and a
    /// page that finishes loading on its own site is stepped on.
    @Test func aStepWaitsForALoadingTabAndChecksItsAddressAgain() async {
        let loadingElsewhere = FakeBrowserStepLane.reading("https://shop.example/checkout", pending: "https://elsewhere.example/", status: "loading")
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        lane.activeTabReadingsToReturn = [.success(Self.loadingCheckout), .success(Self.loadingCheckout), .success(loadingElsewhere)]
        let waitsBefore = screen.waitedSeconds.count
        let stoppedResult = await session.runStep([fillCall(text: "sam@example.com")])
        #expect(stoppedResult.ending == .summarize(reason: BrowserStepRules.tabChangedBeforeTheStepReason))
        #expect(lane.filledTexts.isEmpty)
        #expect(screen.waitedSeconds.count - waitsBefore == 2)

        let settlingScreen = FakeComputerUseScreen()
        let settlingLane = Self.makeLane()
        let settlingSession = await sessionThatReadTheOutline(screen: settlingScreen, lane: settlingLane)
        settlingLane.activeTabReadingsToReturn = [.success(Self.loadingCheckout), .success(FakeBrowserStepLane.reading("https://shop.example/checkout"))]
        let settledResult = await settlingSession.runStep([fillCall(text: "sam@example.com")])
        #expect(settledResult.ending == nil)
        #expect(settlingLane.filledTexts.count == 1)

        // Still loading after 2 s on its own site: the address checks run on what's there.
        let slowScreen = FakeComputerUseScreen()
        let slowLane = Self.makeLane()
        let slowSession = await sessionThatReadTheOutline(screen: slowScreen, lane: slowLane)
        slowLane.activeTabReadingsToReturn = [.success(Self.loadingCheckout)]
        let slowResult = await slowSession.runStep([fillCall(text: "sam@example.com")])
        #expect(slowLane.filledTexts.count == 1)
        // …and after the step it never settled: where it led can't be told.
        #expect(slowResult.ending == .summarize(reason: BrowserStepRules.unsettledAfterStepReason))
    }

    static let loadingCheckout = FakeBrowserStepLane.reading("https://shop.example/checkout", status: "loading")
    /// The tab as a step finds it: loaded, on the outline's page.
    static let checkoutBeforeTheStep = FakeBrowserStepLane.reading("https://shop.example/checkout")

    @Test func anotherSiteBeforeTheStepStopsAndReports() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        lane.activeTabHostsToReturn = [.success("elsewhere.example")]
        let stepResult = await session.runStep([fillCall(text: "sam@example.com")])
        #expect(stepResult.ending == .summarize(reason: BrowserStepRules.tabChangedBeforeTheStepReason))
        #expect(lane.filledTexts.isEmpty)
    }

    @Test func aNavigationToAnotherSiteMidStepStops() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        lane.activeTabReadingsToReturn = [.success(FakeBrowserStepLane.reading("https://elsewhere.example/"))]
        let stepResult = await session.runStep([fillCall(text: "sam@example.com"), scrollToCall()])
        #expect(lane.filledTexts.count == 1)
        #expect(stepResult.ending == .summarize(reason: BrowserStepRules.movedToAnotherSiteReason(host: "elsewhere.example")))
        // The rest of the round doesn't run.
        #expect(results(stepResult).last?.resultText == ComputerUseSession.notExecutedAfterRunEndedText)
        #expect(session.latestBrowserOutline == nil)
    }

    @Test func theExtensionSeeingAnotherSiteMidFillStops() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        lane.fillResultToReturn = .failure(BrowserLaneError.tabMovedToAnotherSite)
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        let stepResult = await session.runStep([fillCall(text: "sam@example.com")])
        #expect(stepResult.ending == .summarize(reason: BrowserStepRules.tabChangedBeforeTheStepReason))
        // The agent is told the run ended, as every other stop says.
        #expect(results(stepResult).first?.resultText.contains(ComputerUseSession.runEndedInstruction) == true)
    }

    /// A frame from a private website is the user's step before anything
    /// is asked of the page.
    @Test func aFrameFromAPrivateWebsiteIsTheUsersStepUpFront() async {
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        lane.privateHosts = ["js.stripe.com"]
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        // Element 5 is a frame from https://js.stripe.com.
        let stepResult = await session.runStep([clickCall(number: 5)])
        #expect(stepResult.ending == .stopNow(spokenReason: BrowserStepRules.privateWebsiteUsersStepReason))
        #expect(lane.locatedElementNumbers.isEmpty)
        #expect(screen.performedActions.isEmpty)
    }

    // MARK: - App levels

    @Test func eachBrowserStepNeedsItsLevel() {
        #expect(AppAccessLevelPolicy.minimumLevel(for: .fillBrowserField(elementNumber: 2, fieldName: nil, text: "x")) == .full)
        #expect(AppAccessLevelPolicy.minimumLevel(for: .scrollBrowserElementIntoView(elementNumber: 2, elementName: nil)) == .click)
        #expect(AppAccessLevelPolicy.minimumLevel(for: .click(screenshotPixel: .zero, label: nil, screenNumber: nil)) == .click)
    }

    @Test func theGateRefusesABrowserStepBeyondTheBrowsersLevel() async {
        let coordinator = makeCoordinator(mode: .allowEverythingWithoutAsking)
        defer { coordinator.0.finishComputerUseRun(coordinator.2) }
        var browserLevel = AppAccessLevel.click
        coordinator.0.appAccessLevelOfApplication = { $0 == Self.chrome ? browserLevel : .full }
        coordinator.0.applicationDisplayName = { $0 == Self.chrome ? "Chrome" : $0 }
        let deliveries = DeliveryCount()
        let element = Self.outline().elements[1]

        let refusedFill = await performFill(.fillBrowserField(elementNumber: 2, fieldName: "Email", text: "sam@example.com"), host: Self.shopHost,
                                            element: element, userUtterance: "fill in my email", coordinator: coordinator, deliveries: deliveries)
        #expect(refusedFill.outcome == .notPerformed(reason: AppAccessLevelPolicy.refusalText(applicationName: "Chrome", level: .click)
            + " " + AppAccessLevelPolicy.screenAgentAdvice))
        #expect(deliveries.count == 0)

        let allowedScroll = await performFill(.scrollBrowserElementIntoView(elementNumber: 2, elementName: "Email"), host: Self.shopHost,
                                              element: element, userUtterance: "fill in my email", coordinator: coordinator, deliveries: deliveries)
        #expect(allowedScroll.outcome == .performed)
        #expect(deliveries.count == 1)

        browserLevel = .lookOnly
        let refusedScroll = await performFill(.scrollBrowserElementIntoView(elementNumber: 2, elementName: "Email"), host: Self.shopHost,
                                              element: element, userUtterance: "fill in my email", coordinator: coordinator, deliveries: deliveries)
        guard case .notPerformed = refusedScroll.outcome else {
            Issue.record("expected a level refusal, got \(refusedScroll.outcome)")
            return
        }
        #expect(deliveries.count == 1)
        // Each refusal and the scroll: one entry each.
        #expect(coordinator.3.entries.count == 3)
    }

    @Test func theOutlineIsReadAtLookOnly() async {
        // Reading takes no level beyond look only: no gate, one log entry.
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        let session = makeSession(screen: screen, lane: lane)
        _ = await session.runStep([outlineCall()])
        #expect(lane.outlineReadCount == 1)
        #expect(screen.performedActions.isEmpty)
        #expect(screen.browserStepActionLogEntries.count == 1)
    }

    // MARK: - One action-log entry per step

    @Test func eachBrowserStepIsOneActionLogEntry() async {
        let coordinator = makeCoordinator(mode: .allowEverythingWithoutAsking)
        defer { coordinator.0.finishComputerUseRun(coordinator.2) }
        let screen = FakeComputerUseScreen()
        screen.recordBrowserStepInActionLogThrough = { coordinator.3.entries.append($0) }
        screen.performBrowserElementStepThrough = { action, target, capture, stepDescription in
            await coordinator.0.performActionInComputerUseRun(
                action, screenCapture: capture, userUtterance: "fill in my email and scroll to the order button", turnToken: coordinator.1,
                runApproval: ComputerUseRunApproval(), stepDescription: stepDescription, browserElementTarget: target
            )
        }
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane)
        _ = await session.runStep([fillCall(text: "sam@example.com")])
        _ = await session.runStep([scrollToCall()])
        _ = await session.runStep([fillCall(number: 99, text: "x")])
        #expect(coordinator.3.entries.map(\.actionKind) == ["browser_outline", "browser_fill", "browser_scroll_to", "browser_fill"])
        #expect(coordinator.3.entries.map(\.outcome) == [.performed, .performed, .performed, .notPerformed])
        #expect(lane.filledTexts.map(\.text) == ["sam@example.com"])
        #expect(lane.locatedElementNumbers == [1])
        #expect(coordinator.3.entries.allSatisfy { !$0.actionSummary.contains("sam@example.com") })
    }

    // MARK: - Traces

    @Test func aTraceKeepsAFillsLengthNeverItsText() async {
        let store = ComputerUseRunTraceStore(
            rootFolderURL: FileManager.default.temporaryDirectory.appendingPathComponent("run-traces-\(UUID().uuidString)", isDirectory: true),
            maximumTotalSizeInBytes: ComputerUseRunTraceStore.defaultMaximumTotalSizeInBytes
        )
        defer { store.deleteAllTraces() }
        let firstCapture = FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
        let recorder = ComputerUseRunTraceRecorder(
            identity: ComputerUseRunTraceIdentity(traceIdentifier: UUID(), runIdentifier: UUID(), modelName: "Claude"),
            elfName: "Juniper",
            subtaskTask: "fill in the email",
            firstCapture: firstCapture,
            store: store
        )
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        let session = await sessionThatReadTheOutline(screen: screen, lane: lane, traceRecorder: recorder)
        let secretText = "sam.private@example.com"
        _ = await session.runStep([fillCall(text: secretText)])
        let fillStep = recorder.trace.steps.first { $0.kind == .type }
        #expect(fillStep?.recordLine.contains("\(secretText.count) characters") == true)
        #expect(fillStep?.typedCharacterCount == secretText.count)
        #expect(fillStep?.outcome == .performed)
        let everythingRecorded = recorder.trace.steps.map { [$0.recordLine, $0.outcomeReason ?? ""].joined(separator: " ") }.joined(separator: " ")
        #expect(!everythingRecorded.contains(secretText))
        #expect(recorder.trace.steps.first?.kind == .readPage)
        #expect(ComputerUseRunTraceStep.recordLineWithoutTypedText(of: .fillBrowserField(elementNumber: 2, fieldName: "Email", text: secretText))
            == "fill element 2 with \(secretText.count) characters")
    }

    /// A fill that never ran — refused, handed to the user or stopped —
    /// still keeps its text out of the trace's words (the round's words and
    /// the sub-task's wording quote it).
    @Test func aFillThatNeverRanStillKeepsItsTextOutOfTheTrace() async {
        let secretText = "hunter2"
        func traceAfterOneFill(prepare: (FakeBrowserStepLane) -> Void, elementNumber: Int) async -> ComputerUseRunTrace {
            let store = ComputerUseRunTraceStore(
                rootFolderURL: FileManager.default.temporaryDirectory.appendingPathComponent("run-traces-\(UUID().uuidString)", isDirectory: true),
                maximumTotalSizeInBytes: ComputerUseRunTraceStore.defaultMaximumTotalSizeInBytes
            )
            defer { store.deleteAllTraces() }
            let recorder = ComputerUseRunTraceRecorder(
                identity: ComputerUseRunTraceIdentity(traceIdentifier: UUID(), runIdentifier: UUID(), modelName: "Claude"),
                elfName: "Juniper",
                subtaskTask: "sign in with \(secretText)",
                firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
                store: store
            )
            let screen = FakeComputerUseScreen()
            let lane = Self.makeLane()
            let session = await sessionThatReadTheOutline(screen: screen, lane: lane, traceRecorder: recorder)
            prepare(lane)
            recorder.modelReplyTextArrived("i'll put \(secretText) in the field")
            recorder.modelRoundEnded()
            _ = await session.runStep([fillCall(number: elementNumber, text: secretText)])
            await recorder.finish(ending: .reported, endingReason: nil)
            return recorder.trace
        }
        func everythingStored(in trace: ComputerUseRunTrace) -> String {
            ([trace.subtaskTask] + trace.steps.flatMap { [$0.recordLine, $0.outcomeReason ?? "", $0.modelText ?? ""] }).joined(separator: " ")
        }
        // Refused: element 1 is a button, not a text field.
        let refusedTrace = await traceAfterOneFill(prepare: { _ in }, elementNumber: 1)
        #expect(refusedTrace.steps.contains { $0.kind == .type && $0.outcome == .refused })
        #expect(!everythingStored(in: refusedTrace).contains(secretText))
        // Handed to the user: the page went to a private website.
        let handedTrace = await traceAfterOneFill(prepare: { $0.activeTabHostsToReturn = [.failure(BrowserLaneError.privateWebsite)] }, elementNumber: 2)
        #expect(handedTrace.steps.contains { $0.kind == .type && $0.outcome == .usersStep })
        #expect(!everythingStored(in: handedTrace).contains(secretText))
        // Stopped: the tab moved to another site before the step.
        let stoppedTrace = await traceAfterOneFill(prepare: { $0.activeTabHostsToReturn = [.success("elsewhere.example")] }, elementNumber: 2)
        #expect(stoppedTrace.steps.contains { $0.kind == .type && $0.outcome == .refused })
        #expect(!everythingStored(in: stoppedTrace).contains(secretText))
    }

    // MARK: - Offered or not

    /// An outline that isn't offered doesn't use up one of the request's
    /// rounds of only reading.
    @Test func anOutlineNotOfferedUsesNoReadingRound() async {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen, lane: Self.makeLane(), offersBrowserSteps: false)
        let readingRoundsBefore = session.requestBudget.pageReadOnlyRoundsLeft
        let stepResult = await session.runStep([outlineCall()])
        #expect(results(stepResult).first?.resultText.contains(BrowserStepRules.notOfferedReason) == true)
        #expect(session.requestBudget.pageReadOnlyRoundsLeft == readingRoundsBefore)
    }

    @Test func browserStepsNotOfferedAreRefusedWithoutAStep() async {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen, lane: Self.makeLane(), offersBrowserSteps: false)
        let stepResult = await session.runStep([clickCall()])
        #expect(results(stepResult).first?.resultText.hasPrefix("Error: " + BrowserStepRules.notOfferedReason) == true)
        #expect(screen.performedActions.isEmpty)
    }

    @Test func theToolCallsAreParsed() {
        #expect(ComputerUseToolCallTranslator.command(for: outlineCall(), convention: .imagePixels, sentImageSize: CGSize(width: 1280, height: 800)) == .browserOutline)
        #expect(ComputerUseToolCallTranslator.command(for: clickCall(number: 4), convention: .imagePixels, sentImageSize: CGSize(width: 1280, height: 800)) == .browserClick(number: 4))
        #expect(ComputerUseToolCallTranslator.command(for: fillCall(number: 2, text: " a b "), convention: .imagePixels, sentImageSize: CGSize(width: 1280, height: 800))
            == .browserFill(number: 2, text: " a b "))
        #expect(ComputerUseToolCallTranslator.command(for: scrollToCall(number: 3), convention: .imagePixels, sentImageSize: CGSize(width: 1280, height: 800)) == .browserScrollTo(number: 3))
        #expect(ComputerUseToolCallTranslator.command(for: call("x", GuidanceToolDefinitions.browserClickToolName), convention: .imagePixels,
                                                      sentImageSize: CGSize(width: 1280, height: 800)) == .refuse(reason: BrowserStepRules.missingNumberReason))
        #expect(ComputerUseToolCallTranslator.isComputerUseCall(fillCall(text: "x")))
    }

    private func makeToolContext() throws -> (toolContext: ElfToolContext, home: ElfHome) {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "fill in my email",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        return (toolContext, home)
    }

    private func runSubtask(provider: ScriptedLanguageModelProvider, screen: FakeComputerUseScreen, toolContext: ElfToolContext) async throws -> ScreenAgentRunResult {
        try await ScreenAgentRunner.runSubtask(
            ScreenAgentSubtask(task: "fill in the email"),
            languageModelProvider: provider,
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            limits: .forSubtask(maximumSteps: 15),
            requestBudget: ComputerUseRequestBudget(totalSteps: 15, deadline: nil),
            toolContext: toolContext,
            onStepPerformed: { _ in }
        )
    }

    private func toolResultTexts(in request: LanguageModelRequest) -> [String] {
        request.messages.flatMap(\.content).compactMap { block in
            switch block {
            case let .computerToolResult(result): return result.resultText
            case let .toolResult(_, _, resultText): return resultText
            default: return nil
            }
        }
    }

    @Test func theToolListStaysTheSameWhenTheLaneGoesAwayMidRun() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        screen.browserStepLane = lane
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall(GuidanceToolDefinitions.browserOutlineToolName, [:])]),
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall(GuidanceToolDefinitions.browserOutlineToolName, [:])]),
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("report_back", ["status": "blocked", "update": "the page went away", "findings": ""])]),
        ])
        // The extension goes away after the first outline was read.
        var responsesSent = 0
        provider.beforeEachResponse = {
            responsesSent += 1
            if responsesSent == 2 {
                lane.unavailabilityReasonToReturn = "elfhub's extension isn't connected in this browser."
                lane.outlineToReturn = .failure(BrowserLaneError.notConnected)
            }
        }
        _ = try await runSubtask(provider: provider, screen: screen, toolContext: toolContext)
        let toolNamesByRequest = provider.receivedRequests.map { $0.tools.map(\.name) }
        #expect(toolNamesByRequest.count >= 3)
        #expect(Set(toolNamesByRequest.map { $0.joined(separator: ",") }).count == 1)
        #expect(toolNamesByRequest.first?.suffix(4) == ["browser_outline", "browser_click", "browser_fill", "browser_scroll_to"])
        let thirdRequestResults = toolResultTexts(in: provider.receivedRequests[2])
        #expect(thirdRequestResults.contains { $0.hasPrefix("not read: browser steps unavailable now:") })
    }

    @Test func aSubtaskThatStartsWithoutTheLaneIsNotOfferedBrowserSteps() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let screen = FakeComputerUseScreen()
        let lane = Self.makeLane()
        lane.unavailabilityReasonToReturn = "several Chrome profiles have elfhub's extension."
        screen.browserStepLane = lane
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("report_back", ["status": "done", "update": "ok", "findings": ""])]),
        ])
        _ = try await runSubtask(provider: provider, screen: screen, toolContext: toolContext)
        let firstToolNames = provider.receivedRequests.first?.tools.map(\.name) ?? []
        #expect(!firstToolNames.contains("browser_outline"))
        #expect(!firstToolNames.isEmpty)
    }
}

private extension BrowserLaneNumberedOutline {
    /// The same outline with another's connection (the fake makes a new one each time).
    func withConnection(of otherOutline: BrowserLaneNumberedOutline?) -> BrowserLaneNumberedOutline {
        BrowserLaneNumberedOutline(
            connectionIdentifier: otherOutline?.connectionIdentifier ?? connectionIdentifier,
            pageHost: pageHost, pageAddress: pageAddress, pageTitle: pageTitle, headings: headings, elements: elements,
            isTruncated: isTruncated, viewportSizeInCSSPixels: viewportSizeInCSSPixels, outlineToken: outlineToken, documentToken: documentToken
        )
    }
}
