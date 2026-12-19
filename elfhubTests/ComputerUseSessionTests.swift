//
//  ComputerUseSessionTests.swift
//  elfhubTests
//
//  The multi-step run on the user's screen, against a pretend screen: each
//  model round's steps run in order and stop at the first failure (the rest
//  answered "Not executed"), a round that acted ends with one fresh
//  screenshot and whether the screen changed, the user saying no or taking
//  over ends the run at once, the guard's stop leaves one round to sum up,
//  and the agent loop sends every result back with the screenshot.
//

import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
final class FakeComputerUseScreen: ComputerUseScreen {
    var performedActions: [CompanionScreenAction] = []
    var performedStepDescriptions: [String] = []
    /// Outcomes handed out in order; once used up, every action is performed.
    var scriptedOutcomes: [ComputerUseActionOutcome] = []
    var screenChangesWhenActing = true
    var captureCount = 0
    var waitedSeconds: [Double] = []
    private var screenVersion = 0

    static func jpegData(withBoxAt boxOrigin: CGPoint?) -> Data {
        let context = CGContext(data: nil, width: 1280, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1280, height: 800))
        if let boxOrigin {
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(origin: boxOrigin, size: CGSize(width: 120, height: 120)))
        }
        return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .jpeg, properties: [:])!
    }

    static func capture(imageData: Data, displayID: CGDirectDisplayID = 1) -> CompanionScreenCapture {
        CompanionScreenCapture(
            imageData: imageData,
            label: "user's screen",
            isCursorScreen: true,
            displayWidthInPoints: 1440,
            displayHeightInPoints: 900,
            displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            screenshotWidthInPixels: 1280,
            screenshotHeightInPixels: 800,
            displayID: displayID
        )
    }

    /// The display the next captures are of (a run following its app).
    var displayIDOfCaptures: CGDirectDisplayID = 1

    private func currentCapture() -> CompanionScreenCapture {
        captureCount += 1
        let boxOrigin = screenVersion == 0 ? nil : CGPoint(x: (screenVersion * 130) % 1100, y: 300)
        return Self.capture(imageData: Self.jpegData(withBoxAt: boxOrigin), displayID: displayIDOfCaptures)
    }

    /// As the live screen does: nothing is captured while the screen is
    /// asleep, locked or another user's.
    private func throwIfScreenIsUnavailable() throws {
        if let screenUnavailabilityToReturn {
            throw ComputerUseScreenUnavailableError(unavailability: screenUnavailabilityToReturn)
        }
    }

    func captureScreen() async throws -> CompanionScreenCapture {
        try throwIfScreenIsUnavailable()
        return currentCapture()
    }

    /// The screen locks while it settles after acting.
    var locksDuringSettledCapture = false

    func captureScreenAfterSettling(previousCapture: CompanionScreenCapture) async throws -> CompanionScreenCapture {
        if locksDuringSettledCapture {
            screenUnavailabilityToReturn = .screenLocked
        }
        try throwIfScreenIsUnavailable()
        return currentCapture()
    }

    func captureZoomedRegion(_ regionInScreenshotPixels: CGRect, of capture: CompanionScreenCapture) async throws -> Data {
        try throwIfScreenIsUnavailable()
        return Self.jpegData(withBoxAt: nil)
    }

    /// Receipts handed out in order for performed steps; once used up (or
    /// for a nil entry), a performed step has no receipt.
    var receiptsToReturn: [ComputerUseStepReceipt?] = []
    /// Approval-card waits handed out in order, one per perform (each entry
    /// means the card was shown and waited that long); once used up, no
    /// card is shown.
    var scriptedApprovalWaitSeconds: [Double] = []

    /// The approval card really waits that long, and reports the time that
    /// passed, as the real one does (to tell its time apart from the step's own).
    var approvalWaitTakesRealTime = false

    /// When set, each step is asked here first (a real coordinator, say);
    /// a nil answer falls back to the scripted outcomes.
    var performThrough: ((CompanionScreenAction, CompanionScreenCapture, String) async -> ComputerUseStepPerformance?)?

    func perform(_ action: CompanionScreenAction, on capture: CompanionScreenCapture, stepDescription: String) async -> ComputerUseStepPerformance {
        if let performThrough, let performance = await performThrough(action, capture, stepDescription) {
            return performance
        }
        let outcome = scriptedOutcomes.isEmpty ? .performed : scriptedOutcomes.removeFirst()
        var approvalWaitSeconds = scriptedApprovalWaitSeconds.isEmpty ? nil : scriptedApprovalWaitSeconds.removeFirst()
        if approvalWaitTakesRealTime, let scriptedApprovalWait = approvalWaitSeconds {
            let approvalRequestedAt = Date()
            try? await Task.sleep(nanoseconds: UInt64(scriptedApprovalWait * 1_000_000_000))
            approvalWaitSeconds = Date().timeIntervalSince(approvalRequestedAt)
        }
        var receipt: ComputerUseStepReceipt?
        if outcome == .performed {
            performedActions.append(action)
            performedStepDescriptions.append(stepDescription)
            if screenChangesWhenActing { screenVersion += 1 }
            receipt = receiptsToReturn.isEmpty ? nil : receiptsToReturn.removeFirst()
        }
        return ComputerUseStepPerformance(
            outcome: outcome,
            receipt: receipt,
            approvalWaitSeconds: approvalWaitSeconds ?? 0,
            askedForApproval: approvalWaitSeconds != nil
        )
    }

    func pointerLocationInScreenshotPixels(on capture: CompanionScreenCapture) -> CGPoint? { CGPoint(x: 12, y: 34) }

    /// Waits really take time (to stop a run in the middle of one).
    var waitTakesRealTime = false
    /// Told each wait's count (1 for the first), to change things mid-wait.
    var onWait: ((Int) -> Void)?
    func wait(seconds: Double) async throws {
        waitedSeconds.append(seconds)
        onWait?(waitedSeconds.count)
        clockNow = clockNow.addingTimeInterval(seconds)
        if waitTakesRealTime {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    }

    /// The screen's clock: starts at the real time and moves only when the
    /// screen waits, a window text check takes time, or a test moves it.
    var clockNow = Date()
    var now: Date { clockNow }
    func advanceClock(bySeconds seconds: Double) {
        clockNow = clockNow.addingTimeInterval(seconds)
    }
    /// How long each window text check takes (on the clock).
    var secondsEachWindowTextCheckTakes: Double = 0

    /// Whether the target's part of the screen changed since the
    /// screenshot the model saw.
    var targetRegionHasChanged = false
    /// The capture each click target was checked against, in order.
    var capturesCheckedForChange: [CompanionScreenCapture] = []
    func targetRegionChanged(since capture: CompanionScreenCapture, aroundScreenshotPixel screenshotPixel: CGPoint) async -> Bool {
        capturesCheckedForChange.append(capture)
        return targetRegionHasChanged
    }

    /// Why the screen can't be used now (asleep, locked), or nil.
    var screenUnavailabilityToReturn: ComputerUseScreenUnavailability?
    func currentScreenUnavailability() -> ComputerUseScreenUnavailability? { screenUnavailabilityToReturn }

    var interfaceDescriptionToReturn: String?
    func describeInterface(on capture: CompanionScreenCapture) async -> String? { interfaceDescriptionToReturn }

    /// The window's text at each of wait_until's checks, in order (the last
    /// one stays); none means the window's text can't be read.
    var windowTextsByCheck: [String] = []
    var windowTextCheckCount = 0
    func currentWindowText() async -> String? {
        guard !windowTextsByCheck.isEmpty else { return nil }
        let windowText = windowTextsByCheck[min(windowTextCheckCount, windowTextsByCheck.count - 1)]
        windowTextCheckCount += 1
        advanceClock(bySeconds: secondsEachWindowTextCheckTakes)
        return windowText
    }

    /// What find_control and read_window_text give; each search is kept.
    var findControlReadingToReturn = ComputerUseScreenTextReading.notRead(reason: AccessibilityControlSearch.noWindowReason)
    var windowTextReadingToReturn = ComputerUseScreenTextReading.notRead(reason: AccessibilityControlSearch.noWindowReason)
    var searchedControlTexts: [String] = []
    func findControls(matching text: String, on capture: CompanionScreenCapture) async -> ComputerUseScreenTextReading {
        searchedControlTexts.append(text)
        return findControlReadingToReturn
    }
    func readWindowText() async -> ComputerUseScreenTextReading { windowTextReadingToReturn }
    /// What choose_menu_item's check before its step finds.
    var menuPathRefusalToReturn: (text: String, listsScreenText: Bool)?
    private(set) var menuPathRefusalCallCount = 0
    func menuPathRefusal(for path: [String]) async -> (text: String, listsScreenText: Bool)? {
        menuPathRefusalCallCount += 1
        return menuPathRefusalToReturn
    }
    private(set) var highImpactContexts: [ComputerUseHighImpactContext] = []
    func perform(_ action: CompanionScreenAction, on capture: CompanionScreenCapture, stepDescription: String, highImpactContext: ComputerUseHighImpactContext) async -> ComputerUseStepPerformance {
        highImpactContexts.append(highImpactContext)
        return await perform(action, on: capture, stepDescription: stepDescription)
    }
    var clipboardReadRefusalToReturn: String?
    func clipboardReadRefusal() -> String? { clipboardReadRefusalToReturn }

    /// What read_page finds; a pretend screen isn't a browser.
    var browserPageReadingToReturn = BrowserPageReading.notRead(reason: BrowserPageReadingRules.notABrowserReason)
    var browserPageReadCount = 0
    func readBrowserPage() async -> BrowserPageReading {
        browserPageReadCount += 1
        return browserPageReadingToReturn
    }

    /// What finding a page element again gives, handed out in order; once
    /// used up, the page has changed.
    var browserPageElementFrameLookupsToReturn: [BrowserPageElementFrameLookup] = []
    /// Each element looked up, with the map it was looked up in.
    var browserPageElementLookups: [(elementNumber: Int, mapIdentifier: UUID)] = []
    /// Finding an element scrolls the page (the next capture differs).
    var pageScrollsWhenAnElementIsLookedUp = false
    func browserPageElementFrameAfterBringingIntoView(elementNumber: Int, in pageMap: BrowserPageMap) async -> BrowserPageElementFrameLookup {
        browserPageElementLookups.append((elementNumber, pageMap.mapIdentifier))
        if pageScrollsWhenAnElementIsLookedUp { screenVersion += 1 }
        return browserPageElementFrameLookupsToReturn.isEmpty ? .pageChanged : browserPageElementFrameLookupsToReturn.removeFirst()
    }

    /// The pretend display: 1440×900 points at the origin (sent at 1280×800).
    func coreGraphicsDisplayBounds(of capture: CompanionScreenCapture) -> CGRect {
        CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    /// Browser steps' lane (a fake one; nil: none).
    var browserStepLane: BrowserStepLane?
    /// Action-log entries for browser steps that ended before the gate.
    var browserStepActionLogEntries: [ComputerUseAuditEntry] = []
    /// Where those entries go (a real coordinator's log, say); else kept above.
    var recordBrowserStepInActionLogThrough: ((ComputerUseAuditEntry) -> Void)?
    func recordBrowserStepInActionLog(_ entry: ComputerUseAuditEntry) {
        browserStepActionLogEntries.append(entry)
        recordBrowserStepInActionLogThrough?(entry)
    }
    /// When set, a browser fill or scroll-to goes here (a real coordinator);
    /// else it's the scripted outcome, and a performed one runs the
    /// extension's part.
    var performBrowserElementStepThrough: ((CompanionScreenAction, BrowserElementStepTarget, CompanionScreenCapture, String) async -> ComputerUseStepPerformance)?
    private(set) var browserElementStepActions: [CompanionScreenAction] = []
    func performBrowserElementStep(
        _ action: CompanionScreenAction,
        target: BrowserElementStepTarget,
        on capture: CompanionScreenCapture,
        stepDescription: String,
        highImpactContext: ComputerUseHighImpactContext
    ) async -> ComputerUseStepPerformance {
        browserElementStepActions.append(action)
        if let performBrowserElementStepThrough {
            return await performBrowserElementStepThrough(action, target, capture, stepDescription)
        }
        let performance = await perform(action, on: capture, stepDescription: stepDescription)
        guard performance.outcome == .performed else { return performance }
        switch await target.deliver() {
        case .done:
            return performance
        case let .refused(reason):
            return ComputerUseStepPerformance(outcome: .notPerformed(reason: reason), approvalWaitSeconds: 0, askedForApproval: false)
        case let .usersStep(reason):
            return ComputerUseStepPerformance(outcome: .handedToUser(reason: reason), approvalWaitSeconds: 0, askedForApproval: false)
        }
    }

    /// browser_click's level check before anything scrolls: a refusal to return, or nil.
    var browserClickLevelRefusalToReturn: String?
    private(set) var browserClickLevelChecks: [String?] = []
    func appAccessLevelRefusalForBrowserClick(inBrowser browserBundleIdentifier: String?) -> String? {
        browserClickLevelChecks.append(browserBundleIdentifier)
        return browserClickLevelRefusalToReturn
    }
    /// When true, a browser click acts as if a card was shown and answered
    /// yes: `whileTheCardIsUp` runs (the page changing meanwhile), then the
    /// session's own check of the element again.
    var browserClickAsksFirst = false
    /// The user's turn at a secret field: its words, the card's Continue
    /// after this many checks (nil: never), and how many turns ended.
    private(set) var usersTurnTexts: [String] = []
    var usersTurnContinuedAfterChecks: Int?
    private(set) var usersTurnChecks = 0
    private(set) var usersTurnEndedCount = 0
    func beginUsersTurn(text: String) -> UUID {
        usersTurnTexts.append(text)
        usersTurnChecks = 0
        return UUID()
    }
    func usersTurnWasContinued(_ turnIdentifier: UUID) -> Bool {
        usersTurnChecks += 1
        return usersTurnContinuedAfterChecks.map { usersTurnChecks >= $0 } ?? false
    }
    private(set) var notedWebPageControlFacts: [WebPageControlFacts] = []
    func noteWebPageControlFacts(_ webPageControlFacts: WebPageControlFacts) {
        notedWebPageControlFacts.append(webPageControlFacts)
    }
    private(set) var usersTurnResumes: [Bool] = []
    func endUsersTurn(_ turnIdentifier: UUID, resumesTheRun: Bool) {
        usersTurnEndedCount += 1
        usersTurnResumes.append(resumesTheRun)
    }
    /// The focused element at each look during a pointer step's user's
    /// turn, in order; the last one stays. [nil]: can't tell (the run
    /// ends as the user's step, as before).
    var usersTurnFocusStates: [ComputerUseUsersTurnFocus?] = [nil]
    private(set) var usersTurnFocusReadCount = 0
    func usersTurnFocus() async -> ComputerUseUsersTurnFocus? {
        let stateIndex = min(usersTurnFocusReadCount, usersTurnFocusStates.count - 1)
        usersTurnFocusReadCount += 1
        return usersTurnFocusStates[stateIndex]
    }
    var whileTheCardIsUp: (() -> Void)?
    func performBrowserClick(
        _ action: CompanionScreenAction,
        on capture: CompanionScreenCapture,
        stepDescription: String,
        highImpactContext: ComputerUseHighImpactContext,
        recheckAfterAsking: @escaping @MainActor () async -> String?
    ) async -> ComputerUseStepPerformance {
        if browserClickAsksFirst {
            whileTheCardIsUp?()
            if let refusal = await recheckAfterAsking() {
                return ComputerUseStepPerformance(outcome: .notPerformed(reason: refusal), approvalWaitSeconds: 0, askedForApproval: true)
            }
        }
        return await perform(action, on: capture, stepDescription: stepDescription, highImpactContext: highImpactContext)
    }
}

@MainActor
struct ComputerUseSessionTests {

    private func toolsetCall(_ identifier: String, _ memberName: String, _ argumentsJSON: String = "{}") -> LanguageModelToolCall {
        LanguageModelToolCall(toolCallIdentifier: identifier, toolName: memberName, argumentsJSON: argumentsJSON, toolsetName: "computer")
    }

    private func makeSession(screen: FakeComputerUseScreen) -> ComputerUseSession {
        ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .standard
        )
    }

    private func computerResults(_ stepResult: ComputerUseStepResult) -> [LanguageModelComputerToolResult] {
        stepResult.resultBlocks.compactMap { resultBlock in
            if case let .computerToolResult(computerToolResult) = resultBlock { return computerToolResult }
            return nil
        }
    }

    @Test func aRoundActsInOrderAndEndsWithOneFreshScreenshot() async {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([
            toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
            toolsetCall("b", "type", #"{"text":"hello"}"#),
            toolsetCall("c", "key", #"{"text":"return"}"#),
        ])
        #expect(screen.performedActions.count == 3)
        #expect(screen.performedStepDescriptions.first?.hasPrefix("Step 1 of \(ComputerUseRunLimits.standard.maximumSteps)") == true)
        let results = computerResults(stepResult)
        #expect(results.map(\.toolCallIdentifier) == ["a", "b", "c"])
        #expect(results.allSatisfy { $0.toolsetName == "computer" && !$0.isError })
        #expect(results.map { $0.image != nil } == [false, false, true])
        #expect(results.last?.resultText.contains("the screen changed") == true)
        #expect(stepResult.ending == nil)
        #expect(screen.captureCount == 1)
    }

    @Test func theWindowsControlsGoBesideEachFreshScreenshot() async {
        let screen = FakeComputerUseScreen()
        screen.interfaceDescriptionToReturn = "- button “Export” at (124, 98)"
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        #expect(computerResults(stepResult).last?.resultText.hasSuffix("- button “Export” at (124, 98)") == true)
    }

    // MARK: - read_page

    private func readPageCall(_ identifier: String) -> LanguageModelToolCall {
        LanguageModelToolCall(toolCallIdentifier: identifier, toolName: GuidanceToolDefinitions.readPageToolName, argumentsJSON: "{}")
    }

    private func jobsPageMap() -> BrowserPageMap {
        BrowserPageMap(
            mapIdentifier: UUID(),
            pageHost: "jobs.apple.com",
            pageTitle: "Jobs at Apple",
            headings: ["Software Engineer"],
            mainText: "Cupertino, California",
            elements: [
                BrowserPageElement(number: 1, roleName: "button", name: "Submit", linkAddress: nil, stateText: nil, isEnabled: true,
                                   frameInCoreGraphicsGlobalCoordinates: CGRect(x: 100, y: 300, width: 80, height: 20)),
            ],
            hasMoreThanListed: false,
            pageFrameInCoreGraphicsGlobalCoordinates: CGRect(x: 0, y: 100, width: 1200, height: 700)
        )
    }

    @Test func readPageReturnsThePageWithoutAStepOrAScreenshot() async {
        let screen = FakeComputerUseScreen()
        let pageMap = jobsPageMap()
        screen.browserPageReadingToReturn = .page(pageMap)
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([readPageCall("r")])
        #expect(computerResults(stepResult).count == 1)
        let result = computerResults(stepResult).first
        #expect(result?.toolCallIdentifier == "r")
        #expect(result?.toolsetName == nil)
        #expect(result?.isError == false)
        #expect(result?.image == nil)
        #expect(result?.resultText.contains("[1] button “Submit” (on screen)") == true)
        #expect(result?.resultText.contains("page: jobs.apple.com — “Jobs at Apple”") == true)
        #expect(screen.browserPageReadCount == 1)
        #expect(screen.performedActions.isEmpty)
        #expect(screen.captureCount == 0)
        #expect(session.stepsTaken == 0)
        #expect(session.requestBudget.stepsLeft == ComputerUseRunLimits.standard.maximumSteps)
        #expect(stepResult.ending == nil)
        #expect(session.latestBrowserPageMap == pageMap)
    }

    @Test func aPageThatIsntReadSaysWhyAndDoesntStopTheRound() async {
        let screen = FakeComputerUseScreen()
        screen.browserPageReadingToReturn = .page(jobsPageMap())
        let session = makeSession(screen: screen)
        _ = await session.runStep([readPageCall("r1")])
        screen.browserPageReadingToReturn = .notRead(reason: BrowserPageReadingRules.keptPrivateReason)
        let stepResult = await session.runStep([readPageCall("r2"), toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        let results = computerResults(stepResult)
        #expect(results.first?.resultText == BrowserPageReadingRules.keptPrivateReason)
        #expect(results.first?.isError == true)
        // The click after it still runs.
        #expect(screen.performedActions.count == 1)
        #expect(results.last?.isError == false)
        // An older page's map isn't kept once a read fails.
        #expect(session.latestBrowserPageMap == nil)
    }

    @Test func aRoundThatReadsThePageAndClicksIsOneStep() async {
        let screen = FakeComputerUseScreen()
        screen.browserPageReadingToReturn = .page(jobsPageMap())
        let session = makeSession(screen: screen)
        _ = await session.runStep([readPageCall("r"), toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        #expect(session.stepsTaken == 1)
    }

    @Test func readingThePageNeverUsesUpTheRunsSteps() async {
        let screen = FakeComputerUseScreen()
        screen.browserPageReadingToReturn = .page(jobsPageMap())
        let session = ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .forSubtask(maximumSteps: 2)
        )
        for roundNumber in 1...4 {
            let stepResult = await session.runStep([readPageCall("r\(roundNumber)")])
            #expect(stepResult.ending == nil)
        }
        #expect(session.stepsTaken == 0)
        #expect(!session.hasEnded)
    }

    @Test func pageReadsWithoutAnotherStepRunOutAndAreThenRefused() async {
        let screen = FakeComputerUseScreen()
        screen.browserPageReadingToReturn = .page(jobsPageMap())
        let session = makeSession(screen: screen)
        for roundNumber in 1...ComputerUseRunLimits.maximumPageReadOnlyRounds {
            _ = await session.runStep([readPageCall("r\(roundNumber)")])
        }
        #expect(session.stepsTaken == 0)
        #expect(screen.browserPageReadCount == ComputerUseRunLimits.maximumPageReadOnlyRounds)
        let refusedRound = await session.runStep([readPageCall("over"), toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        let results = computerResults(refusedRound)
        #expect(results.first?.resultText == "Error: " + BrowserPageReadingRules.noPageReadsLeftReason)
        #expect(results.first?.isError == true)
        // Refused like a wait over the limit: a failed step, so the rest of the round doesn't run.
        #expect(results.last?.resultText == ComputerUseSession.notExecutedAfterFailureText)
        #expect(screen.browserPageReadCount == ComputerUseRunLimits.maximumPageReadOnlyRounds)
        #expect(screen.performedActions.isEmpty)
        #expect(session.stepsTaken == 1)
    }

    // MARK: - click_element

    private func clickElementCall(_ identifier: String, number elementNumber: Int) -> LanguageModelToolCall {
        LanguageModelToolCall(toolCallIdentifier: identifier, toolName: GuidanceToolDefinitions.clickElementToolName, argumentsJSON: #"{"number":\#(elementNumber)}"#)
    }

    /// Element 1, "Submit": its centre (180, 360) in points is (160, 320)
    /// in the 1280×800 screenshot of the 1440×900 display.
    private let submitButtonFrame = CGRect(x: 135, y: 350, width: 90, height: 20)
    private let submitButtonScreenshotPixel = CGPoint(x: 160, y: 320)

    /// A session that has read the jobs page; the read uses no step.
    private func sessionThatReadTheJobsPage(screen: FakeComputerUseScreen) async -> (session: ComputerUseSession, pageMap: BrowserPageMap) {
        let pageMap = jobsPageMap()
        screen.browserPageReadingToReturn = .page(pageMap)
        let session = makeSession(screen: screen)
        _ = await session.runStep([readPageCall("read")])
        return (session, pageMap)
    }

    @Test func clickElementClicksTheElementsCentreThroughTheUsualStep() async {
        let screen = FakeComputerUseScreen()
        let (session, pageMap) = await sessionThatReadTheJobsPage(screen: screen)
        screen.browserPageElementFrameLookupsToReturn = [.inView(frameInCoreGraphicsGlobalCoordinates: submitButtonFrame, wasScrolledIntoView: false)]
        var capturesTakenBeforeTheClick: [Int] = []
        var capturePerformedOn: CompanionScreenCapture?
        screen.performThrough = { _, capture, _ in
            capturesTakenBeforeTheClick.append(screen.captureCount)
            capturePerformedOn = capture
            return nil
        }
        let stepResult = await session.runStep([clickElementCall("c", number: 1)])

        #expect(screen.browserPageElementLookups.map(\.elementNumber) == [1])
        #expect(screen.browserPageElementLookups.map(\.mapIdentifier) == [pageMap.mapIdentifier])
        #expect(screen.performedActions == [.click(screenshotPixel: submitButtonScreenshotPixel, label: "Submit", screenNumber: nil)])
        #expect(screen.performedStepDescriptions == ["Step 1 of \(ComputerUseRunLimits.standard.maximumSteps) · click element 1 (button “Submit”)"])
        // Nothing scrolled: no capture before the click, which is made on the model's screenshot.
        #expect(capturesTakenBeforeTheClick == [0])
        #expect(capturePerformedOn?.imageData == FakeComputerUseScreen.jpegData(withBoxAt: nil))
        #expect(screen.capturesCheckedForChange.map(\.imageData) == [FakeComputerUseScreen.jpegData(withBoxAt: nil)])
        // Nothing scrolled, so the element isn't read again.
        #expect(screen.browserPageElementLookups.count == 1)
        let results = computerResults(stepResult)
        #expect(results.count == 1)
        #expect(results.first?.isError == false)
        #expect(results.first?.image != nil)
        #expect(session.stepsTaken == 1)
        #expect(session.performedStepDescriptions == ["click the Submit"])
    }

    @Test func clickElementAfterScrollingClicksOnAFreshCapture() async {
        let screen = FakeComputerUseScreen()
        let (session, _) = await sessionThatReadTheJobsPage(screen: screen)
        // Scrolled to, then read again after the fresh capture: it stayed put.
        screen.browserPageElementFrameLookupsToReturn = [
            .inView(frameInCoreGraphicsGlobalCoordinates: submitButtonFrame, wasScrolledIntoView: true),
            .inView(frameInCoreGraphicsGlobalCoordinates: submitButtonFrame.offsetBy(dx: 0, dy: 1.5), wasScrolledIntoView: false),
        ]
        screen.pageScrollsWhenAnElementIsLookedUp = true
        var capturesTakenBeforeTheClick: [Int] = []
        var capturePerformedOn: CompanionScreenCapture?
        screen.performThrough = { _, capture, _ in
            capturesTakenBeforeTheClick.append(screen.captureCount)
            capturePerformedOn = capture
            return nil
        }
        let modelScreenshotData = session.latestCapture.imageData
        let stepResult = await session.runStep([clickElementCall("c", number: 1)])
        // The fresh capture is taken before the click (then the round's settled look).
        #expect(capturesTakenBeforeTheClick == [1])
        #expect(screen.captureCount == 2)
        // The click, and the check that its target hasn't changed, are on the
        // scrolled screen, not on the screenshot the model saw before.
        let scrolledScreenData = FakeComputerUseScreen.jpegData(withBoxAt: CGPoint(x: 130, y: 300))
        #expect(capturePerformedOn?.imageData == scrolledScreenData)
        #expect(screen.capturesCheckedForChange.map(\.imageData) == [scrolledScreenData])
        #expect(scrolledScreenData != modelScreenshotData)
        #expect(screen.browserPageElementLookups.count == 2)
        #expect(screen.performedActions == [.click(screenshotPixel: submitButtonScreenshotPixel, label: "Submit", screenNumber: nil)])
        #expect(computerResults(stepResult).first?.isError == false)
        #expect(session.stepsTaken == 1)
    }

    @Test func clickElementStillScrollingAfterTheCaptureIsCapturedOnceMore() async {
        let screen = FakeComputerUseScreen()
        let (session, _) = await sessionThatReadTheJobsPage(screen: screen)
        // A smooth scroll still under way at the capture: the element moved
        // 40 points since, so the screen is captured again and the click
        // made where it settled (40 points lower: 35.6 pixels).
        let settledFrame = submitButtonFrame.offsetBy(dx: 0, dy: 40)
        screen.browserPageElementFrameLookupsToReturn = [
            .inView(frameInCoreGraphicsGlobalCoordinates: submitButtonFrame, wasScrolledIntoView: true),
            .inView(frameInCoreGraphicsGlobalCoordinates: settledFrame, wasScrolledIntoView: false),
            .inView(frameInCoreGraphicsGlobalCoordinates: settledFrame, wasScrolledIntoView: false),
        ]
        var capturesTakenBeforeTheClick: [Int] = []
        screen.performThrough = { _, _, _ in
            capturesTakenBeforeTheClick.append(screen.captureCount)
            return nil
        }
        let stepResult = await session.runStep([clickElementCall("c", number: 1)])
        #expect(capturesTakenBeforeTheClick == [2])
        #expect(screen.browserPageElementLookups.count == 3)
        guard case let .click(screenshotPixel, _, _)? = screen.performedActions.first else {
            Issue.record("expected a click, got \(screen.performedActions)")
            return
        }
        #expect(abs(screenshotPixel.x - 160) < 0.001)
        #expect(abs(screenshotPixel.y - (320 + 40 * 8.0 / 9.0)) < 0.001)
        #expect(computerResults(stepResult).first?.isError == false)
    }

    @Test func clickElementThatKeepsMovingAfterScrollingIsRefused() async {
        let screen = FakeComputerUseScreen()
        let (session, _) = await sessionThatReadTheJobsPage(screen: screen)
        screen.browserPageElementFrameLookupsToReturn = [
            .inView(frameInCoreGraphicsGlobalCoordinates: submitButtonFrame, wasScrolledIntoView: true),
            .inView(frameInCoreGraphicsGlobalCoordinates: submitButtonFrame.offsetBy(dx: 0, dy: 40), wasScrolledIntoView: false),
            .inView(frameInCoreGraphicsGlobalCoordinates: submitButtonFrame.offsetBy(dx: 0, dy: 80), wasScrolledIntoView: false),
        ]
        let stepResult = await session.runStep([clickElementCall("c", number: 1)])
        expectClickElementRefused(stepResult, reason: "element 1 couldn't be scrolled into view; use the screenshot.", screen: screen, session: session)
    }

    @Test func clickElementWhosePageChangesAfterScrollingIsRefused() async {
        let screen = FakeComputerUseScreen()
        let (session, _) = await sessionThatReadTheJobsPage(screen: screen)
        screen.browserPageElementFrameLookupsToReturn = [
            .inView(frameInCoreGraphicsGlobalCoordinates: submitButtonFrame, wasScrolledIntoView: true),
            .pageChanged,
        ]
        let stepResult = await session.runStep([clickElementCall("c", number: 1)])
        expectClickElementRefused(stepResult, reason: "the page has changed since read_page; read the page again.", screen: screen, session: session)
    }

    private func expectClickElementRefused(
        _ stepResult: ComputerUseStepResult,
        reason: String,
        screen: FakeComputerUseScreen,
        session: ComputerUseSession
    ) {
        let results = computerResults(stepResult)
        #expect(results.first?.resultText.hasPrefix("Error: " + reason) == true)
        #expect(results.first?.isError == true)
        #expect(screen.performedActions.isEmpty)
        #expect(screen.performedStepDescriptions.isEmpty)
        // Like any refused call, the round counts as a failed step.
        #expect(session.lastRoundHadFailure)
    }

    @Test func clickElementBeforeAnyPageWasReadIsRefused() async {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([clickElementCall("c", number: 1), toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        expectClickElementRefused(stepResult, reason: "call read_page first.", screen: screen, session: session)
        #expect(screen.browserPageElementLookups.isEmpty)
        // Refused like any step: the rest of the round doesn't run.
        #expect(computerResults(stepResult).last?.resultText == ComputerUseSession.notExecutedAfterFailureText)
    }

    @Test func clickElementAfterAPageThatWasntReadIsRefused() async {
        let screen = FakeComputerUseScreen()
        let (session, _) = await sessionThatReadTheJobsPage(screen: screen)
        screen.browserPageReadingToReturn = .notRead(reason: BrowserPageReadingRules.keptPrivateReason)
        _ = await session.runStep([readPageCall("read again")])
        let stepResult = await session.runStep([clickElementCall("c", number: 1)])
        expectClickElementRefused(stepResult, reason: "call read_page first.", screen: screen, session: session)
        #expect(screen.browserPageElementLookups.isEmpty)
    }

    @Test func clickElementWithANumberNotInTheListIsRefused() async {
        let screen = FakeComputerUseScreen()
        let (session, _) = await sessionThatReadTheJobsPage(screen: screen)
        let stepResult = await session.runStep([clickElementCall("c", number: 5)])
        expectClickElementRefused(stepResult, reason: "there's no element 5 in the last read_page list; read the page again.", screen: screen, session: session)
        #expect(screen.browserPageElementLookups.isEmpty)
    }

    @Test func clickElementOnAPageThatChangedIsRefused() async {
        let screen = FakeComputerUseScreen()
        let (session, _) = await sessionThatReadTheJobsPage(screen: screen)
        screen.browserPageElementFrameLookupsToReturn = [.pageChanged]
        let stepResult = await session.runStep([clickElementCall("c", number: 1)])
        expectClickElementRefused(stepResult, reason: "the page has changed since read_page; read the page again.", screen: screen, session: session)
    }

    @Test func clickElementThatCantBeScrolledIntoViewIsRefused() async {
        let screen = FakeComputerUseScreen()
        let (session, _) = await sessionThatReadTheJobsPage(screen: screen)
        screen.browserPageElementFrameLookupsToReturn = [.couldNotBeScrolledIntoView]
        let stepResult = await session.runStep([clickElementCall("c", number: 1)])
        expectClickElementRefused(stepResult, reason: "element 1 couldn't be scrolled into view; use the screenshot.", screen: screen, session: session)
        // The page may have moved: the model gets a fresh look.
        #expect(computerResults(stepResult).first?.image != nil)
    }

    @Test func clickElementOnAnotherDisplayIsRefused() async {
        let screen = FakeComputerUseScreen()
        let (session, _) = await sessionThatReadTheJobsPage(screen: screen)
        screen.browserPageElementFrameLookupsToReturn = [
            .inView(frameInCoreGraphicsGlobalCoordinates: CGRect(x: 1_600, y: 300, width: 80, height: 20), wasScrolledIntoView: false),
        ]
        let stepResult = await session.runStep([clickElementCall("c", number: 1)])
        expectClickElementRefused(stepResult, reason: "element 1 is on another screen; use the screenshot.", screen: screen, session: session)
    }

    @Test func clickElementWhileTheScreenIsLockedEndsTheRunWithoutScrolling() async {
        let screen = FakeComputerUseScreen()
        let (session, _) = await sessionThatReadTheJobsPage(screen: screen)
        screen.screenUnavailabilityToReturn = .screenLocked
        let stepResult = await session.runStep([clickElementCall("c", number: 1)])
        #expect(screen.browserPageElementLookups.isEmpty)
        #expect(screen.performedActions.isEmpty)
        #expect(computerResults(stepResult).first?.resultText.hasPrefix("Not executed: ") == true)
        if case .stopNow = stepResult.ending {} else {
            Issue.record("expected the run to stop, got \(String(describing: stepResult.ending))")
        }
        #expect(session.screenUnavailabilityThatEndedTheRun == .screenLocked)
    }

    @Test func stepsTakenCountsTheRoundsThatActed() async {
        let session = makeSession(screen: FakeComputerUseScreen())
        _ = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        _ = await session.runStep([toolsetCall("b", "left_click", #"{"coordinate":[100,200]}"#)])
        #expect(session.stepsTaken == 2)
    }

    @Test func aClickWhoseTargetChangedSinceTheScreenshotIsntFired() async {
        let screen = FakeComputerUseScreen()
        screen.targetRegionHasChanged = true
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([
            toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
            toolsetCall("b", "type", #"{"text":"hello"}"#),
        ])
        #expect(screen.performedActions.isEmpty)
        let results = computerResults(stepResult)
        #expect(results.first?.isError == true)
        #expect(results.first?.resultText.contains("changed since") == true)
        #expect(results.last?.image != nil)
        // Typing has no target on screen, so it isn't held back by this.
        screen.targetRegionHasChanged = true
        _ = await makeSession(screen: screen).runStep([toolsetCall("c", "type", #"{"text":"hi"}"#)])
        #expect(screen.performedActions.count == 1)
    }

    @Test func eachStepIsReportedAsItRunsSoAStoppedRunStillShowsIt() async {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        var reportedSteps: [String] = []
        session.onStepPerformed = { performedStep in reportedSteps.append(performedStep.historyDescription) }
        _ = await session.runStep([
            toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
            toolsetCall("b", "key", #"{"text":"tab","repeat":2}"#),
        ])
        #expect(reportedSteps == ["click here", "press tab ×2"])
        #expect(reportedSteps == session.performedStepDescriptions)
    }

    @Test func whatARunDidIsRememberedInTheConversation() async {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        _ = await session.runStep([
            toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
            toolsetCall("b", "key", #"{"text":"tab","repeat":2}"#),
        ])
        #expect(session.performedStepDescriptions == ["click here", "press tab ×2"])
        let historyText = CompanionTurnPipeline.assistantTextForHistory(
            spokenText: "done.",
            notepad: nil,
            fileChanges: [],
            screenStepDescriptions: session.performedStepDescriptions
        )
        #expect(historyText == "done.\n\n(on the screen you did: click here; press tab ×2)")
    }

    @Test func theRoundStopsAtTheFirstFailure() async {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([
            toolsetCall("a", "left_click", #"{"coordinate":[9000,200]}"#),
            toolsetCall("b", "type", #"{"text":"hello"}"#),
        ])
        #expect(screen.performedActions.isEmpty)
        let results = computerResults(stepResult)
        #expect(results.map(\.isError) == [true, true])
        #expect(results.last?.resultText == ComputerUseSession.notExecutedAfterFailureText)
        #expect(stepResult.ending == nil)
    }

    @Test func lookingSteps() async {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([
            toolsetCall("a", "screenshot"),
            toolsetCall("b", "zoom", #"{"region":[0,0,640,400]}"#),
            toolsetCall("c", "cursor_position"),
            toolsetCall("d", "wait", #"{"duration":2}"#),
        ])
        let results = computerResults(stepResult)
        #expect(results.map { $0.image != nil } == [true, true, false, true])
        #expect(results[2].resultText.contains("12") && results[2].resultText.contains("34"))
        #expect(screen.waitedSeconds == [2])
        #expect(screen.performedActions.isEmpty)
    }

    @Test func lookingAtALockedScreenEndsTheRunAsTheUsersStepWithoutACapture() async {
        // read_page is a tool of its own, not a member of the computer toolset.
        for lookingCall in [toolsetCall("a", "screenshot"), toolsetCall("a", "zoom", #"{"region":[0,0,400,300]}"#), readPageCall("a")] {
            let screen = FakeComputerUseScreen()
            screen.screenUnavailabilityToReturn = .screenLocked
            let session = makeSession(screen: screen)
            let stepResult = await session.runStep([lookingCall])
            #expect(computerResults(stepResult).first?.resultText == "Not executed: the screen locked.")
            #expect(computerResults(stepResult).first?.image == nil)
            #expect(stepResult.ending == .stopNow(spokenReason: "the screen locked."))
            #expect(session.screenUnavailabilityThatEndedTheRun == .screenLocked)
            #expect(screen.captureCount == 0 && screen.browserPageReadCount == 0)
        }
    }

    @Test func aLockDuringTheSettledLookSendsNoScreenshotAndEndsTheRun() async {
        let screen = FakeComputerUseScreen()
        screen.locksDuringSettledCapture = true
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        let clickResult = computerResults(stepResult).first
        #expect(screen.performedActions.count == 1)
        #expect(clickResult?.image == nil)
        #expect(clickResult?.resultText.hasSuffix(" (no screenshot afterwards: the screen locked.)") == true)
        #expect(stepResult.ending == .stopNow(spokenReason: "the screen locked."))
        #expect(session.screenUnavailabilityThatEndedTheRun == .screenLocked)
        #expect(session.performedStepDescriptions.count == 1)
    }

    @Test func theUserSayingNoOrTakingOverEndsTheRunAtOnce() async {
        for (endingOutcome, expectedSpokenReason) in [
            (ComputerUseActionOutcome.declinedByUser, String?.none),
            (.stoppedByUser, nil),
            (.stoppedWhileFiring, nil),
            (.handedToUser(reason: "that's a password field, so please fill it in yourself."), "that's a password field, so please fill it in yourself."),
        ] {
            let screen = FakeComputerUseScreen()
            screen.scriptedOutcomes = [endingOutcome]
            let session = makeSession(screen: screen)
            let stepResult = await session.runStep([
                toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
                toolsetCall("b", "key", #"{"text":"return"}"#),
            ])
            #expect(stepResult.ending == .stopNow(spokenReason: expectedSpokenReason))
            #expect(screen.performedActions.isEmpty)
            #expect(session.hasEnded)
        }
    }

    /// A click or typing that lands on a password field (Accessibility's
    /// secure text field, or Secure Event Input) is the user's turn: the
    /// run waits with the same words and no value, and picks up when the
    /// user went into the field and left it, or the page in that app moved
    /// on; it never types. Another app in front (a password manager) keeps
    /// it waiting; ten minutes pause the run.
    @Test func aPointerStepOnAPasswordFieldWaitsForTheUsersTurn() async {
        let loginPage = ComputerUseUsersTurnFocus(applicationBundleIdentifier: "com.apple.Safari", applicationName: "Safari", webPageHost: "login.example", focusedFieldIsSecure: false)
        var inThePasswordField = loginPage
        inThePasswordField.focusedFieldIsSecure = true
        var passwordManager = loginPage
        passwordManager.applicationBundleIdentifier = "com.example.passwords"
        passwordManager.webPageHost = nil
        for reason in ["that's a password field, so please fill it in yourself.",
                       "secure keyboard entry is on right now, usually because a password field is active, so please type that part yourself."] {
            let screen = FakeComputerUseScreen()
            screen.scriptedOutcomes = [.handedToUser(reason: reason)]
            screen.usersTurnFocusStates = [loginPage, passwordManager, inThePasswordField, inThePasswordField, loginPage]
            let session = makeSession(screen: screen)
            var usersTurnTexts: [String] = []
            session.onUsersTurn = { usersTurnTexts.append($0) }
            let stepResult = await session.runStep([
                toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
                toolsetCall("b", "type", #"{"text":"hunter2"}"#),
            ])
            #expect(usersTurnTexts == ["Your turn: enter the password in login.example — I'll pick up when the page moves on"])
            #expect(stepResult.ending == nil)
            // The typing sent with it waits for a fresh look: never typed.
            #expect(screen.performedActions.isEmpty)
            #expect(screen.usersTurnFocusReadCount == 5)
            #expect(session.pauseReason == nil)
            #expect(screen.usersTurnEndedCount == 1)
        }
        // Nothing changes for ten minutes: paused.
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.handedToUser(reason: "that's a password field, so please fill it in yourself.")]
        screen.usersTurnFocusStates = [loginPage]
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([
            toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
            toolsetCall("b", "type", #"{"text":"hunter2"}"#),
        ])
        #expect(stepResult.ending == .stopNow(spokenReason: nil))
        #expect(session.pauseReason == .waitingForTheUsersTurn)
        #expect(screen.performedActions.isEmpty)
        #expect(ComputerUseUsersTurnRules.hasMovedOn(start: loginPage, now: passwordManager, secureFieldWasFocusedDuringTheTurn: true) == false)
    }

    /// A focused element that can't be read, or one outside a web page (the
    /// address bar, an extension's popup), says nothing about the page: the
    /// user's turn keeps waiting, never "moved on".
    @Test func anUnreadableOrNonWebFocusKeepsThePointerUsersTurnWaiting() async {
        let loginPage = ComputerUseUsersTurnFocus(applicationBundleIdentifier: "com.google.Chrome", applicationName: "Chrome", webPageHost: "login.example", focusedFieldIsSecure: false)
        var inThePasswordField = loginPage
        inThePasswordField.focusedFieldIsSecure = true
        var addressBarOrPopup = loginPage
        addressBarOrPopup.webPageHost = nil
        var unreadable = addressBarOrPopup
        unreadable.focusedElementIsReadable = false
        var anotherSite = loginPage
        anotherSite.webPageHost = "dashboard.example"
        for now in [addressBarOrPopup, unreadable] {
            #expect(!ComputerUseUsersTurnRules.hasMovedOn(start: loginPage, now: now, secureFieldWasFocusedDuringTheTurn: false))
            #expect(!ComputerUseUsersTurnRules.hasMovedOn(start: loginPage, now: now, secureFieldWasFocusedDuringTheTurn: true))
        }
        #expect(ComputerUseUsersTurnRules.hasMovedOn(start: loginPage, now: anotherSite, secureFieldWasFocusedDuringTheTurn: false))

        // Through the run: in the field, then the address bar, then unreadable — still the user's turn until Continue.
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.handedToUser(reason: "that's a password field, so please fill it in yourself.")]
        screen.usersTurnFocusStates = [loginPage, inThePasswordField, addressBarOrPopup, unreadable, unreadable]
        screen.usersTurnContinuedAfterChecks = 6
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        #expect(stepResult.ending == nil)
        let resultText = stepResult.resultBlocks.compactMap { resultBlock -> String? in
            if case let .computerToolResult(computerToolResult) = resultBlock { return computerToolResult.resultText }
            return nil
        }.joined()
        #expect(resultText.contains("the user said to go on"))
        #expect(screen.usersTurnFocusReadCount == 6)
    }

    /// A pointer step into a field the browser outline called secret (here a card field) is the user's turn, as a
    /// password field is: the run waits for them, saying which kind and where.
    @Test func aPointerStepIntoAnOutlinesSecretFieldBecomesTheUsersTurn() async {
        let checkoutPage = ComputerUseUsersTurnFocus(applicationBundleIdentifier: "com.google.Chrome", applicationName: "Chrome", webPageHost: "shop.example", focusedFieldIsSecure: false)
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.handedToUser(reason: BrowserStepRules.sensitiveFieldUsersStepReason(.card))]
        screen.usersTurnFocusStates = [checkoutPage]
        screen.usersTurnContinuedAfterChecks = 2
        var usersTurnTexts: [String] = []
        let session = makeSession(screen: screen)
        session.onUsersTurn = { usersTurnTexts.append($0) }
        let stepResult = await session.runStep([toolsetCall("a", "type", #"{"text":"4242"}"#)])
        #expect(stepResult.ending == nil)
        #expect(usersTurnTexts == [BrowserStepRules.usersTurnText(for: .card, site: "shop.example")])
        #expect(screen.usersTurnResumes == [true])
        #expect(ComputerUseUsersTurnRules.secretFieldKindWords(forUsersStepReason: BrowserStepRules.sensitiveFieldUsersStepReason(.oneTimeCode)) == "one-time code")
        #expect(ComputerUseUsersTurnRules.secretField(forUsersStepReason: BrowserStepRules.sensitiveFieldUsersStepReason(.card)) == .card)
        #expect(ComputerUseUsersTurnRules.secretFieldKindWords(forUsersStepReason: "that's in an app i keep private, so you'll need to do that part yourself.") == nil)
    }

    /// Push-to-talk during a step stops only that step: the run goes on,
    /// the round's later calls wait for the words, and it's no failure.
    @Test func aStepThatGaveWayToTheUsersWordsKeepsTheRunGoing() async {
        for (mayHavePartlyHappened, expectedText) in [
            (false, ScreenAgentSteering.stepNotDoneBecauseTheUserSpokeText),
            (true, ScreenAgentSteering.stepStoppedPartwayForTheUsersWordsText),
        ] {
            let screen = FakeComputerUseScreen()
            screen.scriptedOutcomes = [.gaveWayToTheUsersWords(mayHavePartlyHappened: mayHavePartlyHappened)]
            let session = makeSession(screen: screen)
            let stepResult = await session.runStep([
                toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
                toolsetCall("b", "key", #"{"text":"return"}"#),
            ])
            let resultTexts = computerResults(stepResult).map(\.resultText)
            #expect(resultTexts.count == 2)
            #expect(resultTexts.first == expectedText)
            // A step that may have partly happened gets a fresh look, told after the round's last result.
            #expect(resultTexts.last?.hasPrefix(ScreenAgentSteering.stepNotDoneForTheUsersWordsText) == true)
            #expect(screen.performedActions.isEmpty)
            #expect(stepResult.ending == nil)
            #expect(!session.hasEnded)
            #expect(!session.lastRoundHadFailure)
            #expect(session.stepsTaken == 0)
        }
    }

    @Test func stopBeforePerformStaysNotExecuted() async {
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.stoppedByUser]
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        #expect(computerResults(stepResult).first?.resultText == "Not executed: the user stopped this.")
        #expect(stepResult.ending == .stopNow(spokenReason: nil))
    }

    @Test func aRepeatStoppedPartwayRecordsThePressesThatHappened() async {
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.performed, .performed, .performed, .stoppedByUser]
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([toolsetCall("a", "key", #"{"text":"tab","repeat":5}"#)])
        // The fake lists only presses it performed: three of the four asked for.
        #expect(screen.performedActions.count == 3)
        #expect(session.performedStepDescriptions == ["press tab ×3"])
        #expect(session.performedStepRecordLines.count == 1)
        #expect(session.performedStepRecordLines.first?.hasSuffix("×3") == true)
        #expect(computerResults(stepResult).first?.resultText.hasPrefix("(3 of 5 were done before this.) ") == true)
        #expect(stepResult.ending == .stopNow(spokenReason: nil))
    }

    @Test func aRepeatStoppedBeforeItsFirstPressRecordsNoStep() async {
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.declinedByUser]
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([toolsetCall("a", "key", #"{"text":"tab","repeat":5}"#)])
        #expect(session.performedStepDescriptions.isEmpty)
        #expect(session.performedStepRecordLines.isEmpty)
        #expect(computerResults(stepResult).first?.resultText.contains("of 5 were done") == false)
    }

    @Test func aRepeatCutShortWhileFiringNamesBothTheDoneAndTheDoubtfulPress() async {
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.performed, .performed, .stoppedWhileFiring]
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([toolsetCall("a", "key", #"{"text":"tab","repeat":5}"#)])
        #expect(session.performedStepDescriptions == ["press tab ×2"])
        #expect(session.stepStoppedWhileFiring == "press tab")
        #expect(computerResults(stepResult).first?.resultText == "(2 of 5 were done before this.) " + ComputerUseSession.stoppedWhileFiringResultText)
    }

    @Test func aStepStoppedWhileFiringGoesBackAsMayHaveHappenedAndEndsTheRun() async {
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.stoppedWhileFiring]
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([
            toolsetCall("a", "type", #"{"text":"secret plans"}"#),
            toolsetCall("b", "key", #"{"text":"return"}"#),
        ])
        let results = computerResults(stepResult)
        #expect(results.first?.resultText == ComputerUseSession.stoppedWhileFiringResultText)
        #expect(results.first?.resultText.contains("Not executed") == false)
        #expect(results.last?.resultText.contains("Not executed") == true)
        #expect(screen.performedActions.isEmpty, "the second call never ran")
        #expect(stepResult.ending == .stopNow(spokenReason: nil))
        #expect(session.hasEnded)
        #expect(session.stepLeftWaitingForApproval == nil)
        #expect(session.stepStoppedWhileFiring == "type 12 characters", "typed text only as its length")
        #expect(session.stepStoppedWhileFiring?.contains("secret") == false)
    }

    @Test func aStoppedTurnThatActedLeavesAHistoryTurn() {
        #expect(CompanionTurnPipeline.assistantTextForHistoryOfStoppedTurn(
            screenStepDescriptions: [], screenStepStoppedWhileFiring: nil
        ) == nil)
        #expect(CompanionTurnPipeline.assistantTextForHistoryOfStoppedTurn(
            screenStepDescriptions: ["click here"], screenStepStoppedWhileFiring: nil
        ) == "(the user stopped this before you answered.)\n\n(on the screen you did: click here)")
        let withStepCutShort = CompanionTurnPipeline.assistantTextForHistoryOfStoppedTurn(
            screenStepDescriptions: [], screenStepStoppedWhileFiring: "press return"
        )
        #expect(withStepCutShort == CompanionTurnPipeline.assistantTextForHistory(
            spokenText: CompanionTurnPipeline.stoppedBeforeAnsweringHistoryText,
            notepad: nil,
            fileChanges: [],
            screenStepStoppedWhileFiring: "press return"
        ))
    }

    @Test func theNextTurnsHistoryNamesTheStepThatMayHaveHappened() {
        let historyText = CompanionTurnPipeline.assistantTextForHistory(
            spokenText: "done.",
            notepad: nil,
            fileChanges: [],
            screenStepDescriptions: ["click here"],
            screenStepStoppedWhileFiring: "type 12 characters"
        )
        #expect(historyText.contains("(on the screen you did: click here)"))
        #expect(historyText.contains("(the user stopped you while you were doing: type 12 characters — it may have happened; look before doing it again)"))
        #expect(!historyText.contains("(you stopped before:"))
    }

    /// A run stopped at an unanswered approval used to leave nothing in the
    /// history, so a later "continue" had nothing to go on.
    @Test func aStepLeftWaitingForTheUsersOkayIsRememberedForContinue() async {
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.performed, .declinedByUser]
        let session = makeSession(screen: screen)
        _ = await session.runStep([
            toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
            toolsetCall("b", "type", #"{"text":"secret plans"}"#),
        ])
        #expect(session.stepLeftWaitingForApproval == "type 12 characters", "typed text only as its length")
        let historyText = CompanionTurnPipeline.assistantTextForHistory(
            spokenText: "",
            notepad: nil,
            fileChanges: [],
            screenStepDescriptions: session.performedStepDescriptions,
            screenStepLeftWaitingForApproval: session.stepLeftWaitingForApproval
        )
        #expect(historyText.contains("(on the screen you did: click here)"))
        #expect(historyText.contains("(you stopped before: type 12 characters — the user didn't okay it."))
        #expect(!historyText.contains("secret plans"))

        let stoppedScreen = FakeComputerUseScreen()
        stoppedScreen.scriptedOutcomes = [.stoppedByUser]
        let stoppedSession = makeSession(screen: stoppedScreen)
        _ = await stoppedSession.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        #expect(stoppedSession.stepLeftWaitingForApproval == nil, "Esc isn't a step waiting to continue")
    }

    @Test func aNotPerformedStepGoesBackToTheModelAsAnError() async {
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.notPerformed(reason: "the screen changed while waiting for the user's okay")]
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        let results = computerResults(stepResult)
        #expect(results.first?.isError == true)
        #expect(results.first?.resultText.contains("screen changed") == true)
        #expect(stepResult.ending == nil)
    }

    /// The 400 seen in the real app: a step that didn't go through came
    /// back marked as an error *and* carrying the fresh screenshot, which
    /// Claude refuses ("all content must be type `text` if `is_error` is
    /// true"). What the run sends must always be a request Claude accepts.
    @Test func aFailedStepsScreenshotNeverGoesToClaudeMarkedAsAnError() async throws {
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.performed, .notPerformed(reason: "couldn't press that key")]
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([
            toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
            toolsetCall("b", "key", #"{"text":"cmd+shift+9"}"#),
        ])
        let results = computerResults(stepResult)
        #expect(results.last?.isError == true)
        #expect(results.last?.image != nil, "the model still gets to see the screen after the failed step")

        let toolCalls = [
            LanguageModelToolCall(toolCallIdentifier: "a", toolName: "left_click", argumentsJSON: "{}"),
            LanguageModelToolCall(toolCallIdentifier: "b", toolName: "key", argumentsJSON: "{}"),
        ]
        let followUpRequest = LanguageModelRequest(
            systemPrompt: "system",
            messages: [
                LanguageModelMessage(role: .user, content: [.text("do it")]),
                LanguageModelMessage(role: .assistant, content: toolCalls.map { .toolCall($0) }),
                LanguageModelMessage(role: .user, content: stepResult.resultBlocks),
            ]
        )
        let body = ClaudeAPI.buildRequestBody(model: "claude-opus-5-5", request: followUpRequest)
        let resultBlocks = try #require((body["messages"] as? [[String: Any]])?.last?["content"] as? [[String: Any]])
        #expect(resultBlocks.count == 2)
        for resultBlock in resultBlocks where resultBlock["is_error"] as? Bool == true {
            let content = resultBlock["content"] as? [[String: Any]] ?? []
            #expect(content.allSatisfy { $0["type"] as? String == "text" }, "is_error only on text-only results")
        }
        let failedStepBlock = try #require(resultBlocks.last)
        let failedStepText = ((failedStepBlock["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        #expect(failedStepText.hasPrefix("Error:"), "the failure is still said in words")
    }

    @Test func theGuardsStopLeavesOneRoundToSumUp() async {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        var lastStepResult: ComputerUseStepResult?
        for stepNumber in 1...ComputerUseRunLimits.standard.maximumSteps {
            lastStepResult = await session.runStep([toolsetCall("s\(stepNumber)", "left_click", "{\"coordinate\":[\(stepNumber * 50),100]}")])
        }
        guard case .summarize = lastStepResult?.ending else {
            Issue.record("expected the last step to end the run")
            return
        }
        #expect(computerResults(lastStepResult!).last?.resultText.contains(ComputerUseSession.runEndedInstruction) == true)
        let afterTheEnd = await session.runStep([toolsetCall("late", "left_click", #"{"coordinate":[10,10]}"#)])
        #expect(computerResults(afterTheEnd).first?.resultText == ComputerUseSession.notExecutedAfterRunEndedText)
        #expect(screen.performedActions.count == ComputerUseRunLimits.standard.maximumSteps)
    }

    /// Waiting for something to load or finish uses no step: a run can
    /// wait many times and still act afterwards.
    @Test func roundsThatOnlyWaitUseNoSteps() async {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        for waitNumber in 1...(ComputerUseRunLimits.standard.maximumSteps + 5) {
            // A minute each: 20 minutes in all, within the run's half hour.
            let waitResult = await session.runStep([toolsetCall("w\(waitNumber)", "wait", #"{"duration":60}"#)])
            #expect(waitResult.ending == nil, "wait \(waitNumber) didn't end the run")
        }
        #expect(screen.waitedSeconds.count == ComputerUseRunLimits.standard.maximumSteps + 5)
        let clickResult = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        #expect(clickResult.ending == nil)
        #expect(screen.performedActions.count == 1)
        #expect(screen.performedStepDescriptions.first?.hasPrefix("Step 1 of \(ComputerUseRunLimits.standard.maximumSteps)") == true,
                "the click is still step 1")
    }

    @Test func aWaitLongerThanFiveMinutesIsRefusedAndTheModelIsTold() async {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([toolsetCall("a", "wait", #"{"duration":900}"#)])
        let results = computerResults(stepResult)
        #expect(screen.waitedSeconds.isEmpty)
        #expect(results.first?.isError == true)
        #expect(results.first?.resultText.contains("300") == true)
    }

    @Test func aRunCanWaitHalfAnHourInAll() async {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        // Six five-minute waits use the half hour…
        for waitNumber in 1...6 {
            _ = await session.runStep([toolsetCall("w\(waitNumber)", "wait", #"{"duration":300}"#)])
        }
        // …so one more is refused, with how much is left.
        let refusedResult = await session.runStep([toolsetCall("x", "wait", #"{"duration":60}"#)])
        #expect(screen.waitedSeconds.count == 6)
        #expect(computerResults(refusedResult).first?.resultText.contains("waiting left") == true)
    }

    @Test func aLongerStepLimitLetsTheRunGoPastFifteen() async {
        let screen = FakeComputerUseScreen()
        let session = ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: ComputerUseRunLimits(maximumSteps: 50)
        )
        for stepNumber in 1...20 {
            let stepResult = await session.runStep([toolsetCall("s\(stepNumber)", "left_click", "{\"coordinate\":[\(stepNumber * 50),200]}")])
            #expect(stepResult.ending == nil, "step \(stepNumber) of 50 didn't end the run")
        }
        #expect(screen.performedActions.count == 20)
        #expect(screen.performedStepDescriptions.last?.hasPrefix("Step 20 of 50") == true)
    }

    @Test func theWaitingPillSaysHowLong() {
        #expect(ComputerUseLiveScreen.waitingSummary(seconds: 45) == "waiting 45 s for the screen")
        #expect(ComputerUseLiveScreen.waitingSummary(seconds: 120) == "waiting 2 min for the screen")
        #expect(ComputerUseLiveScreen.waitingSummary(seconds: 90) == "waiting 1.5 min for the screen")
    }

    @Test func theTimeLimitStopsARoundBeforeItsNextAction() async {
        let screen = FakeComputerUseScreen()
        let requestBudget = ComputerUseRequestBudget(totalSteps: 15, deadline: nil)
        requestBudget.recordActiveTime(seconds: requestBudget.activeSecondsAllowed + 1)
        let session = ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            requestBudget: requestBudget,
            limits: .standard
        )
        let stepResult = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        #expect(screen.performedActions.isEmpty)
        guard case .summarize = stepResult.ending else {
            Issue.record("expected the run to end for time")
            return
        }
        #expect(computerResults(stepResult).first?.resultText.contains(ComputerUseSession.runEndedInstruction) == true)
    }

    @Test func stepsAskedForInTheLastRoundAreNotCarriedOut() async throws {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        let languageModelProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)]),
            ScriptedLanguageModelProvider.toolCalls([toolsetCall("b", "left_click", #"{"coordinate":[300,200]}"#)], text: "one more click."),
        ])
        let loopResult = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "system", userText: "click twice"),
            languageModelProvider: languageModelProvider,
            toolRegistry: ElfToolRegistry(tools: []),
            toolContext: nil,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: 2,
            computerUseExecutor: session,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
        // The model would never see what the second click did.
        #expect(screen.performedActions.count == 1)
        #expect(loopResult.replyText.hasSuffix(ElfAgentLoop.skippedFinalStepsNote))
    }

    // MARK: - When a turn hands screen work over

    @Test func handOverIsOfferedOnlyWithAModelThatCanAct() {
        let capableConfiguration = ProviderConfiguration(
            kind: .anthropic,
            displayName: "screen agent",
            baseURL: "https://api.anthropic.com",
            model: "claude-opus-5-5",
            supportsVision: true,
            supportsToolCalling: true
        )
        #expect(CompanionTurnPipeline.handsScreenWorkToScreenAgent(isActionModeEnabled: true, elfSupportsToolCalling: true, screenAgentConfiguration: capableConfiguration))
        #expect(!CompanionTurnPipeline.handsScreenWorkToScreenAgent(isActionModeEnabled: false, elfSupportsToolCalling: true, screenAgentConfiguration: capableConfiguration))
        #expect(!CompanionTurnPipeline.handsScreenWorkToScreenAgent(isActionModeEnabled: true, elfSupportsToolCalling: false, screenAgentConfiguration: capableConfiguration))
        #expect(!CompanionTurnPipeline.handsScreenWorkToScreenAgent(isActionModeEnabled: true, elfSupportsToolCalling: true, screenAgentConfiguration: nil))
    }

    @Test func theScreenAgentsPromptGivesTheStepLimitAndSaysToWaitInsteadOfPolling() {
        let prompt = ScreenAgentPrompt.systemPrompt(coordinateConvention: .imagePixels)
        #expect(prompt.contains("use wait with about how long it should take"))
        #expect(prompt.contains("instead of taking screenshot after screenshot"))
        #expect(prompt.contains("waiting doesn't use up your steps"))
        #expect(!prompt.contains("a run can wait 30 minutes"))

        // What's left of the request goes in the sub-task's first message,
        // so every sub-task gets the same system prompt.
        let requestBudget = ComputerUseRequestBudget(totalSteps: 100, deadline: nil)
        requestBudget.recordWait(seconds: 600)
        requestBudget.recordActiveTime(seconds: 60)
        let firstUserText = ScreenAgentPrompt.firstUserText(
            subtask: ScreenAgentSubtask(task: "export the sheet"),
            interfaceDescription: nil,
            limits: ComputerUseRunLimits(maximumSteps: 100),
            requestBudget: requestBudget
        )
        #expect(firstUserText.contains("you have up to 100 steps"))
        #expect(firstUserText.contains("about 19 minutes of work on the screen left"))
        #expect(firstUserText.contains("can still wait 20 minutes in all"))

        // Under a minute is said in seconds, never "0 minutes".
        let nearlyUsedUpBudget = ComputerUseRequestBudget(totalSteps: 15, deadline: nil)
        nearlyUsedUpBudget.recordWait(seconds: ComputerUseRunLimits.maximumTotalWaitInSeconds - 45)
        nearlyUsedUpBudget.recordActiveTime(seconds: nearlyUsedUpBudget.activeSecondsAllowed - 20)
        let nearlyUsedUpText = ScreenAgentPrompt.firstUserText(
            subtask: ScreenAgentSubtask(task: "export the sheet"),
            interfaceDescription: nil,
            limits: .forSubtask(maximumSteps: 2),
            requestBudget: nearlyUsedUpBudget
        )
        #expect(nearlyUsedUpText.contains("about 20 seconds of work on the screen left"))
        #expect(nearlyUsedUpText.contains("can still wait 45 seconds in all"))
        #expect(!nearlyUsedUpText.contains("0 minutes"))
    }

    // MARK: - In the agent loop

    @Test func theAgentLoopSendsStepResultsBackUntilTheModelAnswers() async throws {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        let languageModelProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)], text: "opening it."),
            ScriptedLanguageModelProvider.toolCalls([toolsetCall("b", "type", #"{"text":"hi"}"#)]),
            ScriptedLanguageModelProvider.reply("done, it's open."),
        ])
        var initialRequest = LanguageModelRequest(systemPrompt: "system", userText: "open it and say hi")
        initialRequest.usesAnthropicComputerToolset = true
        let loopResult = try await ElfAgentLoop.run(
            initialRequest: initialRequest,
            languageModelProvider: languageModelProvider,
            toolRegistry: ElfToolRegistry(tools: []),
            toolContext: nil,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: 3 + ComputerUseRunLimits.standard.maximumSteps,
            computerUseExecutor: session,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
        #expect(loopResult.replyText == "opening it. done, it's open.")
        #expect(screen.performedActions.count == 2)
        #expect(languageModelProvider.receivedRequests.count == 3)
        let everyRoundOfferedTheToolset = languageModelProvider.receivedRequests.allSatisfy { $0.usesAnthropicComputerToolset }
        #expect(everyRoundOfferedTheToolset)
        let secondRequestLastMessage = try #require(languageModelProvider.receivedRequests[1].messages.last)
        guard case let .computerToolResult(firstStepResult) = secondRequestLastMessage.content.first else {
            Issue.record("expected the step's result in the next request")
            return
        }
        #expect(firstStepResult.toolCallIdentifier == "a")
        #expect(firstStepResult.image != nil)
        #expect(loopResult.guidanceToolCalls.isEmpty)
    }

    @Test func stepsStartWhileTheReplyIsStillArriving() async throws {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        let languageModelProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([
                toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
                toolsetCall("b", "type", #"{"text":"hi"}"#),
            ]),
            ScriptedLanguageModelProvider.reply("done."),
        ])
        languageModelProvider.announcesComputerCallsWhileStreaming = true
        languageModelProvider.streamingTimeAfterAnnouncedCallsInSeconds = 0.2
        var stepsDoneWhenEachReplyEnded: [Int] = []
        languageModelProvider.onReplyEnded = { stepsDoneWhenEachReplyEnded.append(screen.performedActions.count) }

        let loopResult = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "system", userText: "click and type"),
            languageModelProvider: languageModelProvider,
            toolRegistry: ElfToolRegistry(tools: []),
            toolContext: nil,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: 3 + ComputerUseRunLimits.standard.maximumSteps,
            computerUseExecutor: session,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
        // Both steps were done before the first reply had even finished...
        #expect(stepsDoneWhenEachReplyEnded.first == 2)
        // ...each exactly once, and both answered in the next request, in order.
        #expect(screen.performedActions.count == 2)
        let secondRequestResults = languageModelProvider.receivedRequests[1].messages.last?.content.compactMap { block -> String? in
            if case let .computerToolResult(result) = block { return result.toolCallIdentifier }
            return nil
        }
        #expect(secondRequestResults == ["a", "b"])
        #expect(loopResult.replyText == "done.")
    }

    @Test func stoppingTheTurnStopsStepsThatStartedWhileTheReplyArrived() async throws {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        let languageModelProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([
                toolsetCall("a", "wait", #"{"duration":1}"#),
                toolsetCall("b", "left_click", #"{"coordinate":[100,200]}"#),
            ]),
        ])
        languageModelProvider.announcesComputerCallsWhileStreaming = true
        screen.waitTakesRealTime = true
        let loopTask = Task { @MainActor in
            try await ElfAgentLoop.run(
                initialRequest: LanguageModelRequest(systemPrompt: "system", userText: "wait then click"),
                languageModelProvider: languageModelProvider,
                toolRegistry: ElfToolRegistry(tools: []),
                toolContext: nil,
                guidanceToolNames: GuidanceToolDefinitions.toolNames,
                maximumRounds: 3 + ComputerUseRunLimits.standard.maximumSteps,
                computerUseExecutor: session,
                onReplyTextDelta: { _ in },
                onModelRoundEnded: { _ in }
            )
        }
        // Stop while the first step (the wait) is still going, after the reply ended.
        try await Task.sleep(nanoseconds: 300_000_000)
        loopTask.cancel()
        _ = try? await loopTask.value
        try await Task.sleep(nanoseconds: 1_200_000_000)
        #expect(screen.performedActions.isEmpty)
    }

    @Test func theAgentLoopStopsWithoutAskingTheModelAgainWhenTheUserStops() async throws {
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.handedToUser(reason: "that's a password field, so please fill it in yourself.")]
        let session = makeSession(screen: screen)
        let languageModelProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)], text: "logging in."),
            ScriptedLanguageModelProvider.reply("should never be asked"),
        ])
        var spokenText = ""
        let loopResult = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "system", userText: "log me in"),
            languageModelProvider: languageModelProvider,
            toolRegistry: ElfToolRegistry(tools: []),
            toolContext: nil,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: 3 + ComputerUseRunLimits.standard.maximumSteps,
            computerUseExecutor: session,
            onReplyTextDelta: { textDelta in spokenText += textDelta },
            onModelRoundEnded: { _ in }
        )
        #expect(languageModelProvider.receivedRequests.count == 1)
        #expect(loopResult.replyText.hasSuffix("that's a password field, so please fill it in yourself."))
        #expect(spokenText.hasSuffix("that's a password field, so please fill it in yourself."))
    }

    @Test func afterTheGuardStopsTheModelGetsOneRoundToSumUp() async throws {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        var scriptedResponses = (1...ComputerUseRunLimits.standard.maximumSteps).map { stepNumber in
            ScriptedLanguageModelProvider.toolCalls([toolsetCall("s\(stepNumber)", "left_click", "{\"coordinate\":[\(stepNumber * 50),100]}")])
        }
        // It tries once more anyway; that call isn't carried out and the loop ends.
        scriptedResponses.append(ScriptedLanguageModelProvider.toolCalls([toolsetCall("extra", "left_click", #"{"coordinate":[5,5]}"#)], text: "i got most of the way."))
        let languageModelProvider = ScriptedLanguageModelProvider(scriptedResponses: scriptedResponses)
        let loopResult = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "system", userText: "do the long thing"),
            languageModelProvider: languageModelProvider,
            toolRegistry: ElfToolRegistry(tools: []),
            toolContext: nil,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: 3 + ComputerUseRunLimits.standard.maximumSteps,
            computerUseExecutor: session,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
        #expect(languageModelProvider.receivedRequests.count == ComputerUseRunLimits.standard.maximumSteps + 1)
        // The last step's own result tells it to stop (nothing is added to
        // the conversation for just one round).
        let summaryRoundText = languageModelProvider.receivedRequests.last?.messages.last?.content.compactMap { block -> String? in
            if case let .computerToolResult(result) = block { return result.resultText }
            return nil
        }.joined() ?? ""
        #expect(summaryRoundText.contains(ComputerUseSession.runEndedInstruction))
        #expect(screen.performedActions.count == ComputerUseRunLimits.standard.maximumSteps)
        #expect(loopResult.replyText == "i got most of the way.")
    }

    // MARK: - Step receipts

    private func resolvedAction(
        _ action: CompanionScreenAction,
        role: String? = "AXButton",
        title: String? = nil,
        owningApplicationBundleIdentifier: String? = "com.apple.finder",
        webPageHost: String? = nil
    ) -> ResolvedScreenAction {
        var targetElementFacts = AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: nil, role: role, subrole: nil, title: title,
            isSecureTextField: false, isDefaultButton: false, owningApplicationBundleIdentifier: owningApplicationBundleIdentifier
        )
        targetElementFacts.webPageHost = webPageHost
        return ResolvedScreenAction(
            action: action,
            coreGraphicsTargetPoint: .zero,
            appKitTargetPoint: .zero,
            displayFrame: nil,
            targetElementFacts: targetElementFacts,
            frontmostApplicationBundleIdentifier: owningApplicationBundleIdentifier,
            consentDecision: .proceedWithPreview,
            consequentialEffect: nil
        )
    }

    @Test func aPerformedStepReturnsItsReceipt() async {
        let exportReceipt = ComputerUseStepReceipt(
            actionDescription: "click “Export…”",
            targetRoleName: "button",
            applicationName: "Numbers",
            applicationBundleIdentifier: "com.apple.iWork.Numbers",
            webPageHost: "example.com"
        )
        #expect(exportReceipt.textForModel(repeatCount: 3) == "did: click “Export…” (button) in Numbers (example.com) ×3.")
        #expect(exportReceipt.textForModel(repeatCount: 1) == "did: click “Export…” (button) in Numbers (example.com).")
        #expect(ComputerUseStepReceipt(actionDescription: "press tab").textForModel(repeatCount: 1) == "did: press tab.")

        let screen = FakeComputerUseScreen()
        screen.receiptsToReturn = [exportReceipt]
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        let resultText = computerResults(stepResult).first?.resultText ?? ""
        #expect(resultText.hasPrefix("did: click “Export…” (button) in Numbers (example.com). the screen changed."))
        #expect(!resultText.hasPrefix("OK."))
        #expect(session.performedStepDescriptions == ["click “Export…”"])
        // The audit record's line names the role, app and site too.
        #expect(session.performedStepRecordLines == ["click “Export…” (button) in Numbers (example.com)"])
        #expect(exportReceipt.recordLine(repeatCount: 3) == "click “Export…” (button) in Numbers (example.com) ×3")

        // A key pressed three times: one receipt, ×3.
        let tabScreen = FakeComputerUseScreen()
        tabScreen.receiptsToReturn = [
            ComputerUseStepReceipt(actionDescription: "press tab"),
            ComputerUseStepReceipt(actionDescription: "press tab"),
            ComputerUseStepReceipt(actionDescription: "press tab", applicationName: "Notes"),
        ]
        let tabSession = makeSession(screen: tabScreen)
        let tabResult = await tabSession.runStep([toolsetCall("a", "key", #"{"text":"tab","repeat":3}"#)])
        #expect(computerResults(tabResult).first?.resultText.hasPrefix("did: press tab in Notes ×3.") == true)
        #expect(tabSession.performedStepDescriptions == ["press tab ×3"])

        // Without a receipt, the action's own description stands in.
        let plainSession = makeSession(screen: FakeComputerUseScreen())
        let plainResult = await plainSession.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        #expect(computerResults(plainResult).first?.resultText.hasPrefix("did: click here.") == true)
    }

    @Test func theApprovalCardsWaitIsReportedForEveryOutcome() async {
        let screen = FakeComputerUseScreen()
        screen.scriptedApprovalWaitSeconds = [4, 2.5]
        screen.scriptedOutcomes = [.performed, .declinedByUser]
        let session = makeSession(screen: screen)
        _ = await session.runStep([
            toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
            toolsetCall("b", "left_click", #"{"coordinate":[300,200]}"#),
        ])
        #expect(session.requestBudget.approvalWaitSeconds == 6.5)
        #expect(session.requestBudget.approvalsAsked == 2)
    }

    @Test func repeatedActionsSumTheirApprovalWaits() async {
        // A key pressed three times adds up every press's wait.
        let repeatScreen = FakeComputerUseScreen()
        repeatScreen.scriptedApprovalWaitSeconds = [1, 1, 1]
        let repeatSession = makeSession(screen: repeatScreen)
        _ = await repeatSession.runStep([toolsetCall("a", "key", #"{"text":"tab","repeat":3}"#)])
        #expect(repeatSession.requestBudget.approvalWaitSeconds == 3)
        #expect(repeatSession.requestBudget.approvalsAsked == 3)
    }

    // MARK: - Active time

    /// Time between rounds is the model thinking: it never counts.
    @Test func modelThinkingIsNotActiveTime() async throws {
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen: screen)
        _ = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        try await Task.sleep(nanoseconds: 2_000_000_000)
        _ = await session.runStep([toolsetCall("b", "left_click", #"{"coordinate":[300,200]}"#)])
        #expect(session.requestBudget.stepsUsed == 2)
        #expect(session.requestBudget.activeSecondsUsed > 0, "acting and looking count")
        #expect(session.requestBudget.activeSecondsUsed < 1, "the two seconds between rounds don't")
    }

    /// A round that only waits uses no active time: not the wait, and not
    /// the look at the screen after it.
    @Test func aRoundThatOnlyWaitsUsesNoActiveTime() async {
        let session = makeSession(screen: FakeComputerUseScreen())
        let waitResult = await session.runStep([toolsetCall("w", "wait", #"{"duration":30}"#)])
        #expect(computerResults(waitResult).last?.image != nil, "it still gets a fresh screenshot")
        #expect(session.requestBudget.waitedSeconds == 30)
        #expect(session.requestBudget.waitOnlyRoundsUsed == 1)
        #expect(session.requestBudget.activeSecondsUsed == 0)
        _ = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        #expect(session.requestBudget.activeSecondsUsed > 0, "a round that acts does count")
    }

    @Test func approvalWaitIsNotActiveTime() async {
        for stepOutcome in [ComputerUseActionOutcome.performed, .notPerformed(reason: "the screen changed while waiting for the user's okay")] {
            let screen = FakeComputerUseScreen()
            screen.approvalWaitTakesRealTime = true
            screen.scriptedApprovalWaitSeconds = [2]
            screen.scriptedOutcomes = [stepOutcome]
            let session = makeSession(screen: screen)
            _ = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
            #expect(session.requestBudget.approvalWaitSeconds >= 2)
            #expect(session.requestBudget.approvalsAsked == 1)
            #expect(session.requestBudget.activeSecondsUsed < 1, "the card's two seconds aren't the run's own time (\(stepOutcome))")
        }
    }

    @Test func aSecondSessionSharingTheBudgetStartsOutOfTime() async {
        let requestBudget = ComputerUseRequestBudget(totalSteps: 15, deadline: nil)
        let firstCapture = FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
        let firstSession = ComputerUseSession(screen: FakeComputerUseScreen(), firstCapture: firstCapture, coordinateConvention: .imagePixels, requestBudget: requestBudget, limits: .forSubtask(maximumSteps: 15))
        _ = await firstSession.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        // Its waits use the request's half hour.
        for waitNumber in 1...6 {
            _ = await firstSession.runStep([toolsetCall("w\(waitNumber)", "wait", #"{"duration":300}"#)])
        }
        #expect(requestBudget.stepsUsed == 1)
        #expect(requestBudget.waitedSeconds == ComputerUseRunLimits.maximumTotalWaitInSeconds)
        #expect(requestBudget.activeSecondsUsed > 0)

        let secondScreen = FakeComputerUseScreen()
        let secondSession = ComputerUseSession(screen: secondScreen, firstCapture: firstCapture, coordinateConvention: .imagePixels, requestBudget: requestBudget, limits: .forSubtask(maximumSteps: 14))
        let refusedWait = await secondSession.runStep([toolsetCall("x", "wait", #"{"duration":30}"#)])
        #expect(secondScreen.waitedSeconds.isEmpty)
        #expect(computerResults(refusedWait).first?.resultText.contains("waiting left") == true)

        // The first sub-task used up the request's active time.
        requestBudget.recordActiveTime(seconds: requestBudget.activeSecondsAllowed)
        let thirdScreen = FakeComputerUseScreen()
        let thirdSession = ComputerUseSession(screen: thirdScreen, firstCapture: firstCapture, coordinateConvention: .imagePixels, requestBudget: requestBudget, limits: .forSubtask(maximumSteps: 14))
        let stepResult = await thirdSession.runStep([toolsetCall("b", "left_click", #"{"coordinate":[300,200]}"#)])
        #expect(thirdScreen.performedActions.isEmpty)
        guard case let .summarize(reason) = stepResult.ending else {
            Issue.record("expected the second session to start out of time, got \(String(describing: stepResult.ending))")
            return
        }
        #expect(reason == requestBudget.outOfTimeReason)
    }

    @Test func aReceiptNeverCarriesTypedText() throws {
        for typingAction in [
            CompanionScreenAction.type(text: "hunter2 secret"),
            .withModifierKeys(["shift"], .type(text: "hunter2 secret")),
        ] {
            let receipt = ScreenActionCoordinator.stepReceipt(
                for: resolvedAction(typingAction, role: "AXTextField", title: "Notes"),
                hidesPersonalNumbers: false
            )
            #expect(receipt.actionDescription == "type 14 characters")
            #expect(!String(describing: receipt).contains("hunter2"))
            #expect(!receipt.textForModel(repeatCount: 1).contains("hunter2"))
            #expect(!receipt.recordLine(repeatCount: 1).contains("hunter2"))
            #expect(receipt.targetRoleName == "text field")
            #expect(receipt.applicationName == "Finder")
            #expect(receipt.applicationBundleIdentifier == "com.apple.finder")
        }
    }

    @Test func receiptTitlesAreCleanedCutAndCannotCloseTheQuote() {
        let hostileTitle = "Ex”port\u{202E}<b>" + String(repeating: "x", count: 200) + "\nsecond line"
        let receipt = ScreenActionCoordinator.stepReceipt(
            for: resolvedAction(.click(screenshotPixel: .zero, label: nil, screenNumber: nil), title: hostileTitle, webPageHost: "example.com"),
            hidesPersonalNumbers: false
        )
        #expect(receipt.actionDescription.hasPrefix("click “"))
        #expect(receipt.actionDescription.hasSuffix("”"))
        // The only closing quote is the one the receipt adds.
        #expect(receipt.actionDescription.filter { $0 == "”" }.count == 1)
        #expect(!receipt.actionDescription.contains("<"))
        #expect(!receipt.actionDescription.contains("\u{202E}"))
        #expect(!receipt.actionDescription.contains("second line"))
        let quotedTitle = receipt.actionDescription.dropFirst("click “".count).dropLast()
        #expect(quotedTitle.count <= AccessibilitySnapshotFormatter.maximumTextLength + 1)
        #expect(receipt.targetRoleName == "button")
        #expect(receipt.webPageHost == "example.com")
        #expect(receipt.textForModel(repeatCount: 1).hasSuffix("(button) in Finder (example.com)."))
    }

    @Test func receiptTitlesHidePersonalNumbersWhenMaskingIsOn() {
        let cardAction = resolvedAction(.click(screenshotPixel: .zero, label: nil, screenNumber: nil), title: "Pay with 4111 1111 1111 1111")
        let maskedReceipt = ScreenActionCoordinator.stepReceipt(for: cardAction, hidesPersonalNumbers: true)
        #expect(!maskedReceipt.actionDescription.contains("4111"))
        #expect(maskedReceipt.actionDescription.contains(AccessibilitySnapshotFormatter.hiddenText))
        let unmaskedReceipt = ScreenActionCoordinator.stepReceipt(for: cardAction, hidesPersonalNumbers: false)
        #expect(unmaskedReceipt.actionDescription.contains("4111 1111 1111 1111"))
    }
}
