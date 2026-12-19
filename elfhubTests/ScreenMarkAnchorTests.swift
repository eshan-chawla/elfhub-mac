//
//  ScreenMarkAnchorTests.swift
//  elfhubTests
//
//  Marks that follow scrolling (Show S3): the anchor math (where a mark goes
//  when its element moves, clipped at its window's edge), when a page counts
//  as changed, which elements a mark may be anchored to, the privacy lines
//  (never read or anchor into password fields, Secure Event Input,
//  privacy-blocked apps or private websites), the tracker's polling with a
//  stand-in Accessibility reader, and the overlay drawing a mark where its
//  element is now.
//

import Combine
import CoreGraphics
import Foundation
import Testing
@testable import elfhub

/// Answers like Accessibility would, from a table the test changes; records
/// what it was asked, so a privacy line can be shown to read nothing.
@MainActor
private final class FakeScreenMarkElementReader: ScreenMarkElementReading {
    /// Keyed by "x,y".
    var candidatesByPoint: [String: ScreenMarkElementCandidate] = [:]
    var defaultCandidate: ScreenMarkElementCandidate?
    var factsByHandle: [ObjectIdentifier: ScreenMarkElementFacts] = [:]
    var readingsByHandle: [ObjectIdentifier: ScreenMarkAnchorReading] = [:]
    private(set) var candidateLookupCount = 0
    private(set) var factsReadCount = 0
    private(set) var anchorReadCount = 0

    func elementCandidate(atAppKitPoint appKitPoint: CGPoint) async -> ScreenMarkElementCandidate? {
        candidateLookupCount += 1
        return candidatesByPoint["\(appKitPoint.x),\(appKitPoint.y)"] ?? defaultCandidate
    }

    func elementFacts(of elementHandle: ScreenMarkElementHandle) async -> ScreenMarkElementFacts? {
        factsReadCount += 1
        return factsByHandle[ObjectIdentifier(elementHandle)]
    }

    func anchorReading(of elementHandle: ScreenMarkElementHandle) async -> ScreenMarkAnchorReading {
        anchorReadCount += 1
        return readingsByHandle[ObjectIdentifier(elementHandle)] ?? .unreadable
    }
}

@MainActor
struct ScreenMarkAnchorTests {

    private let displayFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let windowFrame = CGRect(x: 100, y: 100, width: 1000, height: 700)

    // MARK: - Math

    @Test func aScrolledElementMovesItsMarkByTheSameAmountAndClipsItToTheWindow() {
        let anchor = ScreenMarkAnchor(elementFrameWhenPlaced: CGRect(x: 200, y: 400, width: 120, height: 30), pageIdentityWhenPlaced: .windowTitle("Docs"))
        let outcome = ScreenMarkAnchorMath.outcome(
            of: anchor,
            reading: .found(elementFrame: CGRect(x: 200, y: 520, width: 120, height: 30), visibleFrame: windowFrame, pageIdentity: .windowTitle("Docs"))
        )
        #expect(outcome == .follow(ScreenMarkAnchorPlacement(offset: CGVector(dx: 0, dy: 120), clipFrame: windowFrame)))
    }

    @Test func aMarkIsCutOffAtItsPageNotTheWholeWindow() {
        // A page (web area or scroll area) inside the window, under a toolbar.
        let pageFrame = CGRect(x: 100, y: 100, width: 1000, height: 600)
        #expect(ScreenMarkAnchorMath.visibleFrame(pageContainerFrame: pageFrame, windowFrame: windowFrame) == pageFrame)
        // A page bigger than its window is cut at the window.
        #expect(ScreenMarkAnchorMath.visibleFrame(
            pageContainerFrame: CGRect(x: 0, y: 0, width: 3000, height: 3000),
            windowFrame: windowFrame
        ) == windowFrame)
        // No page found: the window.
        #expect(ScreenMarkAnchorMath.visibleFrame(pageContainerFrame: nil, windowFrame: windowFrame) == windowFrame)
        #expect(ScreenMarkAnchorMath.visibleFrame(
            pageContainerFrame: CGRect(x: 5000, y: 5000, width: 10, height: 10),
            windowFrame: windowFrame
        ) == windowFrame)
        #expect(ScreenMarkAnchorMath.pageContainerRoles == ["AXScrollArea", "AXWebArea"])
    }

    @Test func theElementGoneOrItsWindowRetitledMeansThePageChanged() {
        let anchor = ScreenMarkAnchor(elementFrameWhenPlaced: CGRect(x: 0, y: 0, width: 10, height: 10), pageIdentityWhenPlaced: .windowTitle("Inbox"))
        #expect(ScreenMarkAnchorMath.outcome(of: anchor, reading: .gone) == .leftItsPage)
        #expect(ScreenMarkAnchorMath.outcome(
            of: anchor,
            reading: .found(elementFrame: CGRect(x: 0, y: 0, width: 10, height: 10), visibleFrame: windowFrame, pageIdentity: .windowTitle("Settings"))
        ) == .leftItsPage)
        #expect(ScreenMarkAnchorMath.outcome(of: anchor, reading: .unreadable) == .unchanged)
    }

    @Test func aBrowserPageIsKnownByItsAddressAndAnAppsWindowByItsTitleLessCountsAndEdits() {
        let mailPage = ScreenMarkPageIdentity.forBrowserPage(address: URL(string: "https://mail.example.com/inbox#top"))
        #expect(mailPage == .pageAddress("https://mail.example.com/inbox"))
        // Jumping within the page is the same page; another address isn't.
        #expect(mailPage?.isSamePage(as: .pageAddress("https://mail.example.com/inbox")) == true)
        #expect(mailPage?.isSamePage(as: .pageAddress("https://mail.example.com/sent")) == false)
        #expect(ScreenMarkPageIdentity.forBrowserPage(address: nil) == nil)

        // A count or an "Edited" note in the title is the same window.
        #expect(ScreenMarkPageIdentity.windowTitle("Inbox (3) — Mail").isSamePage(as: .windowTitle("Inbox (12) — Mail")))
        #expect(ScreenMarkPageIdentity.windowTitle("Report.docx — Edited").isSamePage(as: .windowTitle("Report.docx")))
        #expect(ScreenMarkPageIdentity.windowTitle("Notes - Edited").isSamePage(as: .windowTitle("Notes")))
        #expect(!ScreenMarkPageIdentity.windowTitle("Report.docx").isSamePage(as: .windowTitle("Budget.xlsx")))
        #expect(ScreenMarkPageIdentity.forWindowTitle("  ") == nil)
    }

    @Test func aMarkPlacedWithoutAReadablePageTakesTheFirstOneReadAfter() {
        let anchor = ScreenMarkAnchor(elementFrameWhenPlaced: CGRect(x: 0, y: 0, width: 10, height: 10), pageIdentityWhenPlaced: nil)
        let firstReading = ScreenMarkAnchorReading.found(
            elementFrame: CGRect(x: 0, y: 0, width: 10, height: 10), visibleFrame: windowFrame, pageIdentity: .windowTitle("Docs")
        )
        let adoptedAnchor = ScreenMarkAnchorMath.anchor(anchor, adoptingPageIdentityFrom: firstReading)
        #expect(adoptedAnchor.pageIdentityWhenPlaced == .windowTitle("Docs"))
        // Once known, it isn't replaced.
        let laterReading = ScreenMarkAnchorReading.found(
            elementFrame: CGRect(x: 0, y: 0, width: 10, height: 10), visibleFrame: windowFrame, pageIdentity: .windowTitle("Other")
        )
        #expect(ScreenMarkAnchorMath.anchor(adoptedAnchor, adoptingPageIdentityFrom: laterReading) == adoptedAnchor)
        #expect(ScreenMarkAnchorMath.outcome(of: adoptedAnchor, reading: laterReading) == .leftItsPage)
    }

    @Test func everyShapeIsMovedByTheOffset() {
        let offset = CGVector(dx: 5, dy: -10)
        #expect(ScreenMarkAnchorMath.translated(.highlight(frame: CGRect(x: 0, y: 0, width: 4, height: 4)), by: offset)
            == .highlight(frame: CGRect(x: 5, y: -10, width: 4, height: 4)))
        #expect(ScreenMarkAnchorMath.translated(.circle(center: CGPoint(x: 1, y: 1), radius: 3), by: offset)
            == .circle(center: CGPoint(x: 6, y: -9), radius: 3))
        #expect(ScreenMarkAnchorMath.translated(.arrow(tail: .zero, head: CGPoint(x: 1, y: 1)), by: offset)
            == .arrow(tail: CGPoint(x: 5, y: -10), head: CGPoint(x: 6, y: -9)))
        #expect(ScreenMarkAnchorMath.translated(.underline(start: .zero, end: CGPoint(x: 9, y: 0)), by: offset)
            == .underline(start: CGPoint(x: 5, y: -10), end: CGPoint(x: 14, y: -10)))
        #expect(ScreenMarkAnchorMath.translated(.note(anchor: .zero, text: "hi"), by: offset)
            == .note(anchor: CGPoint(x: 5, y: -10), text: "hi"))
    }

    @Test func aMarkIsAnchoredToWhatItPointsAt() {
        #expect(ScreenMarkAnchorMath.anchorPoint(of: .arrow(tail: .zero, head: CGPoint(x: 40, y: 50))) == CGPoint(x: 40, y: 50))
        #expect(ScreenMarkAnchorMath.anchorPoint(of: .highlight(frame: CGRect(x: 0, y: 0, width: 10, height: 20))) == CGPoint(x: 5, y: 10))
        // An underline sits under its words: the words just above it.
        #expect(ScreenMarkAnchorMath.anchorPoint(of: .underline(start: CGPoint(x: 0, y: 100), end: CGPoint(x: 20, y: 100)))
            == CGPoint(x: 10, y: 104))
    }

    @Test func containersAndHugeElementsAreNoAnchor() {
        #expect(ScreenMarkAnchorMath.isUsableAnchor(elementFrame: CGRect(x: 0, y: 0, width: 80, height: 20), role: "AXButton", windowFrame: windowFrame))
        #expect(!ScreenMarkAnchorMath.isUsableAnchor(elementFrame: CGRect(x: 0, y: 0, width: 80, height: 20), role: "AXWebArea", windowFrame: windowFrame))
        #expect(!ScreenMarkAnchorMath.isUsableAnchor(elementFrame: CGRect(x: 0, y: 0, width: 900, height: 650), role: "AXGroup", windowFrame: windowFrame))
        #expect(!ScreenMarkAnchorMath.isUsableAnchor(elementFrame: CGRect(x: 0, y: 0, width: 3, height: 3), role: "AXImage", windowFrame: windowFrame))
    }

    // MARK: - Privacy

    private func privacyEnvironment(
        isSecureEventInputEnabled: Bool = false,
        frontmostBundleIdentifier: String? = "com.apple.Safari",
        blockedBundleIdentifiers: Set<String> = ["com.1password.1password"],
        isPrivateWebsiteGuardEnabled: Bool = true,
        privateWebsiteDomains: [String] = ["bank.example"]
    ) -> ScreenMarkAnchorPrivacyEnvironment {
        ScreenMarkAnchorPrivacyEnvironment(
            isSecureEventInputEnabled: { isSecureEventInputEnabled },
            frontmostBundleIdentifier: { frontmostBundleIdentifier },
            isPrivacyBlocked: { bundleIdentifier in bundleIdentifier.map { blockedBundleIdentifiers.contains($0) } ?? false },
            isPrivateWebsiteGuardEnabled: { isPrivateWebsiteGuardEnabled },
            privateWebsiteDomains: { privateWebsiteDomains }
        )
    }

    private func facts(
        role: String = "AXStaticText",
        isSecureTextField: Bool = false,
        isOwnedByKnownBrowser: Bool = true,
        webContentPlacement: ScreenMarkWebContentPlacement = .insideWebPage(host: "docs.example"),
        isOwnerLeftOutOfScreenshots: Bool = false,
        elementFrame: CGRect = CGRect(x: 200, y: 400, width: 120, height: 30),
        pageIdentity: ScreenMarkPageIdentity? = .windowTitle("Docs")
    ) -> ScreenMarkElementFacts {
        ScreenMarkElementFacts(
            role: role,
            isSecureTextField: isSecureTextField,
            isOwnedByKnownBrowser: isOwnedByKnownBrowser,
            webContentPlacement: webContentPlacement,
            isOwnerLeftOutOfScreenshots: isOwnerLeftOutOfScreenshots,
            elementFrame: elementFrame,
            windowFrame: windowFrame,
            pageIdentity: pageIdentity
        )
    }

    @Test func nothingIsLookedForUnderSecureEventInputOrWithAPrivacyBlockedAppInFront() {
        #expect(!ScreenMarkAnchorPrivacy.mayLookForAnElement(in: privacyEnvironment(isSecureEventInputEnabled: true)))
        #expect(!ScreenMarkAnchorPrivacy.mayLookForAnElement(in: privacyEnvironment(frontmostBundleIdentifier: "com.1password.1password")))
        #expect(ScreenMarkAnchorPrivacy.mayLookForAnElement(in: privacyEnvironment()))
    }

    @Test func passwordFieldsPrivateWebsitesAndUnreadablePagesAreNeverAnchored() {
        let environment = privacyEnvironment()
        #expect(ScreenMarkAnchorPrivacy.mayAnchor(to: facts(), in: environment))
        #expect(!ScreenMarkAnchorPrivacy.mayAnchor(to: facts(isSecureTextField: true), in: environment))
        #expect(!ScreenMarkAnchorPrivacy.mayAnchor(to: facts(webContentPlacement: .insideWebPage(host: "www.bank.example")), in: environment))
        #expect(!ScreenMarkAnchorPrivacy.mayAnchor(to: facts(webContentPlacement: .insideWebPage(host: nil)), in: environment))
        // With "Keep private websites private" off, websites are like any page; a password field never is.
        let guardOff = privacyEnvironment(isPrivateWebsiteGuardEnabled: false)
        #expect(ScreenMarkAnchorPrivacy.mayAnchor(to: facts(webContentPlacement: .insideWebPage(host: "www.bank.example")), in: guardOff))
        #expect(ScreenMarkAnchorPrivacy.mayAnchor(to: facts(webContentPlacement: .couldNotTell), in: guardOff))
        #expect(!ScreenMarkAnchorPrivacy.mayAnchor(to: facts(isSecureTextField: true), in: guardOff))
    }

    @Test func inABrowserOnlyWhatIsClearlyOutsideThePageOrOnACheckedPageIsAnchored() {
        let environment = privacyEnvironment()
        // The toolbar: the search for a page reached the window without one.
        #expect(ScreenMarkAnchorPrivacy.mayAnchor(to: facts(webContentPlacement: .outsideWebContent), in: environment))
        // The search timed out or ran past its depth: maybe a page.
        #expect(!ScreenMarkAnchorPrivacy.mayAnchor(to: facts(webContentPlacement: .couldNotTell), in: environment))
        // A browser's own internal page has no address to check.
        #expect(!ScreenMarkAnchorPrivacy.mayAnchor(to: facts(webContentPlacement: .insideAppWebContent), in: environment))
        // The screenshot rule leaves this browser out (a private site or a
        // window it couldn't check): so are its marks, toolbar too.
        #expect(!ScreenMarkAnchorPrivacy.mayAnchor(
            to: facts(webContentPlacement: .outsideWebContent, isOwnerLeftOutOfScreenshots: true),
            in: environment
        ))
    }

    @Test func anAppThatShowsWebPagesLikeABrowserIsCheckedLikeOne() {
        let environment = privacyEnvironment(frontmostBundleIdentifier: "com.example.newbrowser")
        func appFacts(_ webContentPlacement: ScreenMarkWebContentPlacement, leftOut: Bool = false) -> ScreenMarkElementFacts {
            facts(isOwnedByKnownBrowser: false, webContentPlacement: webContentPlacement, isOwnerLeftOutOfScreenshots: leftOut)
        }
        #expect(ScreenMarkAnchorPrivacy.mayAnchor(to: appFacts(.insideWebPage(host: "docs.example")), in: environment))
        #expect(!ScreenMarkAnchorPrivacy.mayAnchor(to: appFacts(.insideWebPage(host: nil)), in: environment))
        #expect(!ScreenMarkAnchorPrivacy.mayAnchor(to: appFacts(.insideWebPage(host: "bank.example")), in: environment))
        #expect(!ScreenMarkAnchorPrivacy.mayAnchor(to: appFacts(.insideWebPage(host: "docs.example"), leftOut: true), in: environment))
        // An app's own web-built screens (no web address) and native ones are fine.
        #expect(ScreenMarkAnchorPrivacy.mayAnchor(to: appFacts(.insideAppWebContent), in: environment))
        #expect(ScreenMarkAnchorPrivacy.mayAnchor(to: appFacts(.outsideWebContent), in: environment))
        #expect(ScreenMarkAnchorPrivacy.mayAnchor(to: appFacts(.couldNotTell), in: environment))
    }

    // MARK: - Tracker

    private func mark(_ markIdentifier: String, shape: PlacedAnnotationShape) -> PlacedAnnotation {
        var placedAnnotation = PlacedAnnotation(shape: shape, label: nil, displayFrame: displayFrame)
        placedAnnotation.markIdentifier = markIdentifier
        return placedAnnotation
    }

    private func letEventsArrive() async {
        for _ in 0..<3 {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
            await Task.yield()
        }
    }

    private final class EventRecorder {
        var followedPlacements: [[String: ScreenMarkAnchorPlacement]] = []
        var leftPageIdentifiers: [[String]] = []
    }

    private func makeTracker(
        reader: FakeScreenMarkElementReader,
        environment: ScreenMarkAnchorPrivacyEnvironment,
        now: @escaping () -> Date = { Date(timeIntervalSince1970: 0) },
        isScreenUnavailable: @escaping () -> Bool = { false },
        displayFrameContaining: @escaping (CGPoint) -> CGRect? = { _ in nil }
    ) -> (CompanionEventBus, ScreenMarkAnchorTracker, EventRecorder, AnyCancellable) {
        let companionEventBus = CompanionEventBus()
        let eventRecorder = EventRecorder()
        let subscription = companionEventBus.events.sink { event in
            switch event {
            case let .screenMarksFollowedTheirElements(placements): eventRecorder.followedPlacements.append(placements)
            case let .screenMarksLeftTheirPage(markIdentifiers): eventRecorder.leftPageIdentifiers.append(markIdentifiers)
            default: break
            }
        }
        let tracker = ScreenMarkAnchorTracker(
            companionEventBus: companionEventBus,
            elementReader: reader,
            privacyEnvironment: environment,
            now: now,
            isScreenUnavailable: isScreenUnavailable,
            displayFrameContaining: displayFrameContaining,
            // Tests poll by hand.
            sleep: { _ in try? await Task.sleep(nanoseconds: 3_600_000_000_000) }
        )
        tracker.start()
        return (companionEventBus, tracker, eventRecorder, subscription)
    }

    @Test func aMarkFollowsItsElementWhileThePageScrollsAndGoesWhenTheElementDoes() async {
        let reader = FakeScreenMarkElementReader()
        let elementHandle = ScreenMarkElementHandle(element: NSObject())
        reader.defaultCandidate = ScreenMarkElementCandidate(handle: elementHandle, ownerBundleIdentifier: "com.apple.Safari")
        reader.factsByHandle[ObjectIdentifier(elementHandle)] = facts()
        let (companionEventBus, tracker, eventRecorder, subscription) = makeTracker(reader: reader, environment: privacyEnvironment())
        defer { subscription.cancel(); tracker.stop() }

        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [
            mark("para", shape: .highlight(frame: CGRect(x: 190, y: 395, width: 140, height: 40))),
        ], markEdits: .none))
        await letEventsArrive()
        await tracker.waitForAnchorResolution()
        #expect(tracker.anchoredMarkIdentifiers == ["para"])
        #expect(tracker.isPolling)

        reader.readingsByHandle[ObjectIdentifier(elementHandle)] = .found(
            elementFrame: CGRect(x: 200, y: 600, width: 120, height: 30), visibleFrame: windowFrame, pageIdentity: .windowTitle("Docs")
        )
        await tracker.pollOnce()
        #expect(eventRecorder.followedPlacements.last == ["para": ScreenMarkAnchorPlacement(offset: CGVector(dx: 0, dy: 200), clipFrame: windowFrame)])

        // Nothing moved: nothing new is sent.
        await tracker.pollOnce()
        #expect(eventRecorder.followedPlacements.count == 1)

        reader.readingsByHandle[ObjectIdentifier(elementHandle)] = .gone
        await tracker.pollOnce()
        #expect(eventRecorder.leftPageIdentifiers == [["para"]])
        #expect(tracker.anchoredMarkIdentifiers.isEmpty)
        #expect(!tracker.isPolling)
    }

    @Test func thePollSlowsDownWhileNothingMovesAndPausesWhileTheScreenIsAway() {
        #expect(ScreenMarkAnchorPollSchedule.interval(secondsSinceLastMovement: 0, isScreenUnavailable: false) == 0.1)
        #expect(ScreenMarkAnchorPollSchedule.interval(secondsSinceLastMovement: 0.9, isScreenUnavailable: false) == 0.1)
        #expect(ScreenMarkAnchorPollSchedule.interval(secondsSinceLastMovement: 1, isScreenUnavailable: false) == 0.5)
        #expect(ScreenMarkAnchorPollSchedule.interval(secondsSinceLastMovement: 60, isScreenUnavailable: false) == 0.5)
        #expect(ScreenMarkAnchorPollSchedule.interval(secondsSinceLastMovement: 0, isScreenUnavailable: true) == 1)
    }

    @Test func theTrackerBacksOffWhenStillSpeedsUpOnMovementAndReadsNothingWhileTheScreenIsAway() async {
        let reader = FakeScreenMarkElementReader()
        let elementHandle = ScreenMarkElementHandle(element: NSObject())
        reader.defaultCandidate = ScreenMarkElementCandidate(handle: elementHandle, ownerBundleIdentifier: "com.apple.Safari")
        reader.factsByHandle[ObjectIdentifier(elementHandle)] = facts()
        reader.readingsByHandle[ObjectIdentifier(elementHandle)] = .found(
            elementFrame: CGRect(x: 200, y: 400, width: 120, height: 30), visibleFrame: windowFrame, pageIdentity: .windowTitle("Docs")
        )
        var currentDate = Date(timeIntervalSince1970: 1000)
        var isScreenUnavailable = false
        let (companionEventBus, tracker, _, subscription) = makeTracker(
            reader: reader,
            environment: privacyEnvironment(),
            now: { currentDate },
            isScreenUnavailable: { isScreenUnavailable }
        )
        defer { subscription.cancel(); tracker.stop() }
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [
            mark("para", shape: .highlight(frame: CGRect(x: 190, y: 395, width: 140, height: 40))),
        ], markEdits: .none))
        await letEventsArrive()
        await tracker.waitForAnchorResolution()
        #expect(tracker.currentPollInterval == 0.1)

        currentDate += 1.5
        await tracker.pollOnce()
        #expect(tracker.currentPollInterval == 0.5)

        reader.readingsByHandle[ObjectIdentifier(elementHandle)] = .found(
            elementFrame: CGRect(x: 200, y: 450, width: 120, height: 30), visibleFrame: windowFrame, pageIdentity: .windowTitle("Docs")
        )
        await tracker.pollOnce()
        #expect(tracker.currentPollInterval == 0.1)

        isScreenUnavailable = true
        let readsBefore = reader.anchorReadCount
        await tracker.pollOnce()
        #expect(reader.anchorReadCount == readsBefore)
        #expect(tracker.currentPollInterval == 1)
        // Still anchored: following picks up again when the screen is back.
        #expect(tracker.anchoredMarkIdentifiers == ["para"])
    }

    @Test func aMarkWhoseWindowMovesToAnotherDisplayIsShownThere() async {
        let secondDisplayFrame = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let reader = FakeScreenMarkElementReader()
        let elementHandle = ScreenMarkElementHandle(element: NSObject())
        reader.defaultCandidate = ScreenMarkElementCandidate(handle: elementHandle, ownerBundleIdentifier: "com.apple.Safari")
        reader.factsByHandle[ObjectIdentifier(elementHandle)] = facts()
        let (companionEventBus, tracker, eventRecorder, subscription) = makeTracker(
            reader: reader,
            environment: privacyEnvironment(),
            displayFrameContaining: { point in point.x >= 1440 ? secondDisplayFrame : self.displayFrame }
        )
        defer { subscription.cancel(); tracker.stop() }
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [
            mark("para", shape: .highlight(frame: CGRect(x: 190, y: 395, width: 140, height: 40))),
        ], markEdits: .none))
        await letEventsArrive()
        await tracker.waitForAnchorResolution()
        let movedWindowFrame = CGRect(x: 1600, y: 100, width: 1000, height: 700)
        reader.readingsByHandle[ObjectIdentifier(elementHandle)] = .found(
            elementFrame: CGRect(x: 1700, y: 400, width: 120, height: 30), visibleFrame: movedWindowFrame, pageIdentity: .windowTitle("Docs")
        )
        await tracker.pollOnce()
        #expect(eventRecorder.followedPlacements.last?["para"]?.displayFrame == secondDisplayFrame)

        // The overlay draws it on that display.
        let overlayBus = CompanionEventBus()
        let overlayModel = ScreenGuidanceOverlayModel(
            eventBus: overlayBus,
            audioPowerLevelPublisher: Just(CGFloat(0)).eraseToAnyPublisher(),
            scheduleDelayedAction: { _, _ in Task {} },
            isReduceMotionEnabled: { false }
        )
        overlayBus.emit(.guidancePlaced(pointer: nil, annotations: [mark("para", shape: .circle(center: CGPoint(x: 260, y: 415), radius: 3))], markEdits: .none))
        overlayBus.emit(.screenMarksFollowedTheirElements(placements: eventRecorder.followedPlacements.last ?? [:]))
        await letEventsArrive()
        #expect(overlayModel.activeAnnotations.first?.displayFrame == secondDisplayFrame)
    }

    @Test func underSecureEventInputNothingIsReadAndMarksStayWhereDrawn() async {
        let reader = FakeScreenMarkElementReader()
        reader.defaultCandidate = ScreenMarkElementCandidate(handle: ScreenMarkElementHandle(element: NSObject()), ownerBundleIdentifier: "com.apple.Safari")
        let (companionEventBus, tracker, _, subscription) = makeTracker(reader: reader, environment: privacyEnvironment(isSecureEventInputEnabled: true))
        defer { subscription.cancel(); tracker.stop() }
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [mark("a", shape: .circle(center: CGPoint(x: 5, y: 5), radius: 3))], markEdits: .none))
        await letEventsArrive()
        await tracker.waitForAnchorResolution()
        #expect(reader.candidateLookupCount == 0)
        #expect(tracker.anchoredMarkIdentifiers.isEmpty)
        #expect(!tracker.isPolling)
    }

    @Test func aPrivacyBlockedAppsElementIsNeverRead() async {
        let reader = FakeScreenMarkElementReader()
        let elementHandle = ScreenMarkElementHandle(element: NSObject())
        reader.defaultCandidate = ScreenMarkElementCandidate(handle: elementHandle, ownerBundleIdentifier: "com.1password.1password")
        reader.factsByHandle[ObjectIdentifier(elementHandle)] = facts()
        let (companionEventBus, tracker, _, subscription) = makeTracker(reader: reader, environment: privacyEnvironment())
        defer { subscription.cancel(); tracker.stop() }
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [mark("a", shape: .circle(center: CGPoint(x: 5, y: 5), radius: 3))], markEdits: .none))
        await letEventsArrive()
        await tracker.waitForAnchorResolution()
        #expect(reader.candidateLookupCount == 1)
        #expect(reader.factsReadCount == 0)
        #expect(tracker.anchoredMarkIdentifiers.isEmpty)
    }

    @Test func withoutAccessibilityMarksStayWhereDrawnAndNothingPolls() async {
        let reader = FakeScreenMarkElementReader()
        let (companionEventBus, tracker, _, subscription) = makeTracker(reader: reader, environment: privacyEnvironment())
        defer { subscription.cancel(); tracker.stop() }
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [mark("a", shape: .circle(center: CGPoint(x: 5, y: 5), radius: 3))], markEdits: .none))
        await letEventsArrive()
        await tracker.waitForAnchorResolution()
        #expect(tracker.anchoredMarkIdentifiers.isEmpty)
        #expect(!tracker.isPolling)
    }

    @Test func aNoteInEmptySpaceFollowsTheElementOfAnotherMarkInItsReply() async {
        let reader = FakeScreenMarkElementReader()
        let paragraphHandle = ScreenMarkElementHandle(element: NSObject())
        let pageHandle = ScreenMarkElementHandle(element: NSObject())
        reader.candidatesByPoint["260.0,415.0"] = ScreenMarkElementCandidate(handle: paragraphHandle, ownerBundleIdentifier: "com.apple.Safari")
        reader.defaultCandidate = ScreenMarkElementCandidate(handle: pageHandle, ownerBundleIdentifier: "com.apple.Safari")
        reader.factsByHandle[ObjectIdentifier(paragraphHandle)] = facts()
        reader.factsByHandle[ObjectIdentifier(pageHandle)] = facts(role: "AXWebArea", elementFrame: CGRect(x: 100, y: 100, width: 1000, height: 650))
        let (companionEventBus, tracker, _, subscription) = makeTracker(reader: reader, environment: privacyEnvironment())
        defer { subscription.cancel(); tracker.stop() }
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [
            mark("para", shape: .highlight(frame: CGRect(x: 200, y: 400, width: 120, height: 30))),
            mark("tip", shape: .note(anchor: CGPoint(x: 600, y: 500), text: "this one")),
        ], markEdits: .none))
        await letEventsArrive()
        await tracker.waitForAnchorResolution()
        #expect(tracker.anchoredMarkIdentifiers == ["para", "tip"])
        #expect(tracker.elementHandle(ofMarkIdentifier: "tip") === paragraphHandle)
    }

    @Test func dismissingTheMarksStopsThePolling() async {
        let reader = FakeScreenMarkElementReader()
        let elementHandle = ScreenMarkElementHandle(element: NSObject())
        reader.defaultCandidate = ScreenMarkElementCandidate(handle: elementHandle, ownerBundleIdentifier: "com.apple.Safari")
        reader.factsByHandle[ObjectIdentifier(elementHandle)] = facts()
        let (companionEventBus, tracker, _, subscription) = makeTracker(reader: reader, environment: privacyEnvironment())
        defer { subscription.cancel(); tracker.stop() }
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [mark("a", shape: .circle(center: CGPoint(x: 260, y: 415), radius: 3))], markEdits: .none))
        await letEventsArrive()
        await tracker.waitForAnchorResolution()
        #expect(tracker.isPolling)
        companionEventBus.emit(.allGuidanceDismissed)
        await letEventsArrive()
        #expect(!tracker.isPolling)
        #expect(tracker.anchoredMarkIdentifiers.isEmpty)
    }

    @Test func secureEventInputComingOnStopsTheFollowingWithoutReading() async {
        let reader = FakeScreenMarkElementReader()
        let elementHandle = ScreenMarkElementHandle(element: NSObject())
        reader.defaultCandidate = ScreenMarkElementCandidate(handle: elementHandle, ownerBundleIdentifier: "com.apple.Safari")
        reader.factsByHandle[ObjectIdentifier(elementHandle)] = facts()
        var isSecureEventInputEnabled = false
        let environment = ScreenMarkAnchorPrivacyEnvironment(
            isSecureEventInputEnabled: { isSecureEventInputEnabled },
            frontmostBundleIdentifier: { "com.apple.Safari" },
            isPrivacyBlocked: { _ in false },
            isPrivateWebsiteGuardEnabled: { true },
            privateWebsiteDomains: { [] }
        )
        let (companionEventBus, tracker, _, subscription) = makeTracker(reader: reader, environment: environment)
        defer { subscription.cancel(); tracker.stop() }
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [mark("a", shape: .circle(center: CGPoint(x: 260, y: 415), radius: 3))], markEdits: .none))
        await letEventsArrive()
        await tracker.waitForAnchorResolution()
        isSecureEventInputEnabled = true
        await tracker.pollOnce()
        #expect(reader.anchorReadCount == 0)
        #expect(tracker.anchoredMarkIdentifiers.isEmpty)
        #expect(!tracker.isPolling)
    }

    // MARK: - Overlay

    @Test func theOverlayDrawsAMarkWhereItsElementIsNowClippedToItsWindow() async {
        let companionEventBus = CompanionEventBus()
        let overlayModel = ScreenGuidanceOverlayModel(
            eventBus: companionEventBus,
            audioPowerLevelPublisher: Just(CGFloat(0)).eraseToAnyPublisher(),
            scheduleDelayedAction: { _, _ in Task {} },
            isReduceMotionEnabled: { false }
        )
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [mark("a", shape: .circle(center: CGPoint(x: 10, y: 10), radius: 3))], markEdits: .none))
        companionEventBus.emit(.screenMarksFollowedTheirElements(placements: [
            "a": ScreenMarkAnchorPlacement(offset: CGVector(dx: 0, dy: 50), clipFrame: windowFrame),
        ]))
        await letEventsArrive()
        #expect(overlayModel.activeAnnotations.first?.shape == .circle(center: CGPoint(x: 10, y: 60), radius: 3))
        #expect(overlayModel.activeAnnotations.first?.clipFrame == windowFrame)
        // The base mark is unchanged: it's where it was drawn.
        #expect(overlayModel.marksOnBoard.first?.shape == .circle(center: CGPoint(x: 10, y: 10), radius: 3))

        // Drawn again by name: placed afresh, no old offset.
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [mark("a", shape: .circle(center: CGPoint(x: 300, y: 300), radius: 3))], markEdits: .none))
        await letEventsArrive()
        #expect(overlayModel.activeAnnotations.first?.shape == .circle(center: CGPoint(x: 300, y: 300), radius: 3))
        #expect(overlayModel.activeAnnotations.first?.clipFrame == nil)
    }
}
