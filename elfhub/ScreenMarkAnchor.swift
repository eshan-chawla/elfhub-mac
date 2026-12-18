//
//  ScreenMarkAnchor.swift
//  elfhub
//
//  Marks that follow scrolling (Show S3). When a mark is placed, elfhub
//  notes the element under what it points at (through Accessibility) and
//  that element's frame. While marks are up it reads the element's frame
//  again every 0.1 s and moves the mark by as much as the element moved,
//  clipped at the window's edge (no fade: the brand rule; the mark moves
//  only because the page did). The element gone, or its window retitled,
//  means the page changed: the mark comes down.
//
//  Cost: one poll at a time, every 0.1 s while marks move and for a second
//  after, every 0.5 s while they're still, none while the screen is asleep
//  or locked (`ScreenMarkAnchorPollSchedule`), only while anchored marks
//  are up; each poll reads each distinct element once
//  (its frame, its window's frame and title: about five Accessibility
//  messages, each with the locator's 50 ms timeout), at most six elements,
//  off the main thread. It stops when no anchored mark remains.
//
//  Without Accessibility nothing is read: marks stay where they were drawn
//  and come down when another app comes forward (ScreenMarkPageTracker).
//
//  Privacy: nothing is looked for under Secure Event Input or with a
//  privacy-blocked app in front; an element owned by a privacy-blocked app
//  is never read past its owner; a password field is refused on its
//  subrole with nothing more of it read; in a browser only what is clearly
//  outside the page or on a checked, non-private page is anchored, and an
//  app the screenshot rule leaves out never is. Secure
//  Event Input coming on stops all following.
//

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Combine
import CoreGraphics
import Foundation

// MARK: - Anchor and math

/// What a mark is attached to: its element's frame when it was placed, and
/// which page it was on then (compared in memory only, never kept or sent).
struct ScreenMarkAnchor: Equatable {
    /// AppKit global coordinates.
    let elementFrameWhenPlaced: CGRect
    /// Nil when it couldn't be read: the first one read after is taken.
    var pageIdentityWhenPlaced: ScreenMarkPageIdentity?
}

/// How a mark's page is told from the next one. A browser page by its
/// address (when readable); any other app's window by its title, less
/// counts and an "Edited" note, which change without the page changing.
enum ScreenMarkPageIdentity: Equatable {
    case pageAddress(String)
    case windowTitle(String)

    /// The address without its "#…" part: jumping within a page is the same page.
    static func forBrowserPage(address pageAddress: URL?) -> ScreenMarkPageIdentity? {
        guard let pageAddress, var addressComponents = URLComponents(url: pageAddress, resolvingAgainstBaseURL: false) else { return nil }
        addressComponents.fragment = nil
        guard let addressWithoutFragment = addressComponents.string, !addressWithoutFragment.isEmpty else { return nil }
        return .pageAddress(addressWithoutFragment)
    }

    static func forWindowTitle(_ windowTitle: String?) -> ScreenMarkPageIdentity? {
        guard let windowTitle, !normalizedWindowTitle(windowTitle).isEmpty else { return nil }
        return .windowTitle(windowTitle)
    }

    /// Different kinds can't be compared: taken as the same page.
    func isSamePage(as otherPageIdentity: ScreenMarkPageIdentity) -> Bool {
        switch (self, otherPageIdentity) {
        case let (.pageAddress(firstAddress), .pageAddress(secondAddress)):
            return firstAddress == secondAddress
        case let (.windowTitle(firstTitle), .windowTitle(secondTitle)):
            return Self.normalizedWindowTitle(firstTitle) == Self.normalizedWindowTitle(secondTitle)
        default:
            return true
        }
    }

    /// "Inbox (12) — Mail" and "Inbox (3) — Mail" alike, "Report — Edited"
    /// and "Report" alike: no digits, no "Edited" note, no brackets.
    static func normalizedWindowTitle(_ windowTitle: String) -> String {
        var normalizedTitle = windowTitle.lowercased()
        normalizedTitle = normalizedTitle.replacingOccurrences(
            of: #"[\s—–\-•·|:(\[]*edited[)\]]?\s*$"#,
            with: "",
            options: .regularExpression
        )
        normalizedTitle = normalizedTitle.filter { !$0.isNumber && !"()[]{}".contains($0) }
        return normalizedTitle
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

/// Where a mark is drawn now: moved with its element, clipped to its window.
struct ScreenMarkAnchorPlacement: Equatable {
    let offset: CGVector
    /// AppKit global coordinates.
    let clipFrame: CGRect
    /// The display the element is on now, when its window moved to another
    /// one; nil keeps the display it was drawn on.
    var displayFrame: CGRect? = nil
}

/// One read of an anchored element.
enum ScreenMarkAnchorReading: Equatable {
    /// AppKit global coordinates. `visibleFrame` is the part of its page
    /// that shows (`visibleFrame(pageContainerFrame:windowFrame:)`).
    case found(elementFrame: CGRect, visibleFrame: CGRect, pageIdentity: ScreenMarkPageIdentity?)
    /// The element no longer exists: its page changed.
    case gone
    /// No answer this time (a busy app): keep the mark as it is.
    case unreadable
}

enum ScreenMarkAnchorOutcome: Equatable {
    case follow(ScreenMarkAnchorPlacement)
    case leftItsPage
    case unchanged
}

enum ScreenMarkAnchorMath {

    /// Where to look for a mark's element: what it points at.
    static func anchorPoint(of shape: PlacedAnnotationShape) -> CGPoint {
        switch shape {
        case let .highlight(frame):
            return CGPoint(x: frame.midX, y: frame.midY)
        case let .circle(center, _):
            return center
        case let .arrow(_, head):
            return head
        case let .underline(start, end):
            // An underline sits under its words; they're just above it
            // (AppKit's y grows upward).
            return CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 + 4)
        case let .note(anchor, _):
            return anchor
        }
    }

    static func outcome(of anchor: ScreenMarkAnchor, reading: ScreenMarkAnchorReading) -> ScreenMarkAnchorOutcome {
        switch reading {
        case .unreadable:
            return .unchanged
        case .gone:
            return .leftItsPage
        case let .found(elementFrame, visibleFrame, pageIdentity):
            if let pageIdentityWhenPlaced = anchor.pageIdentityWhenPlaced, let pageIdentity,
               !pageIdentityWhenPlaced.isSamePage(as: pageIdentity) {
                return .leftItsPage
            }
            let offset = CGVector(
                dx: elementFrame.minX - anchor.elementFrameWhenPlaced.minX,
                dy: elementFrame.minY - anchor.elementFrameWhenPlaced.minY
            )
            return .follow(ScreenMarkAnchorPlacement(offset: offset, clipFrame: visibleFrame))
        }
    }

    /// A mark placed while its page couldn't be told takes the first page
    /// read after; one that knows its page keeps it.
    static func anchor(_ anchor: ScreenMarkAnchor, adoptingPageIdentityFrom reading: ScreenMarkAnchorReading) -> ScreenMarkAnchor {
        guard anchor.pageIdentityWhenPlaced == nil, case let .found(_, _, pageIdentity) = reading else { return anchor }
        var adoptingAnchor = anchor
        adoptingAnchor.pageIdentityWhenPlaced = pageIdentity
        return adoptingAnchor
    }

    /// What a page is, to Accessibility: the area its content scrolls in.
    nonisolated static let pageContainerRoles: Set<String> = ["AXScrollArea", "AXWebArea"]

    /// Where a following mark may show: its page (the nearest scroll or web
    /// area) as far as it's inside the window, else the window. A mark
    /// scrolled under a toolbar is cut off at the page's edge.
    static func visibleFrame(pageContainerFrame: CGRect?, windowFrame: CGRect) -> CGRect {
        guard let pageContainerFrame else { return windowFrame }
        let visiblePageFrame = pageContainerFrame.intersection(windowFrame)
        return visiblePageFrame.isNull || visiblePageFrame.isEmpty ? windowFrame : visiblePageFrame
    }

    static func translated(_ shape: PlacedAnnotationShape, by offset: CGVector) -> PlacedAnnotationShape {
        func moved(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x + offset.dx, y: point.y + offset.dy)
        }
        switch shape {
        case let .highlight(frame):
            return .highlight(frame: frame.offsetBy(dx: offset.dx, dy: offset.dy))
        case let .circle(center, radius):
            return .circle(center: moved(center), radius: radius)
        case let .arrow(tail, head):
            return .arrow(tail: moved(tail), head: moved(head))
        case let .underline(start, end):
            return .underline(start: moved(start), end: moved(end))
        case let .note(anchor, text):
            return .note(anchor: moved(anchor), text: text)
        }
    }

    /// A real element, not a whole page, pane or window and not a sliver:
    /// one that moves when its content scrolls.
    static func isUsableAnchor(elementFrame: CGRect, role: String?, windowFrame: CGRect) -> Bool {
        if let role, AccessibilitySnapping.containerRoles.contains(role) || role == "AXWebArea" || role == "AXWindow" {
            return false
        }
        guard elementFrame.width >= 6, elementFrame.height >= 6 else { return false }
        return elementFrame.width <= windowFrame.width * 0.8
            && elementFrame.height <= windowFrame.height * 0.6
    }
}

// MARK: - Privacy

/// What the privacy lines are judged against, read when needed.
struct ScreenMarkAnchorPrivacyEnvironment {
    let isSecureEventInputEnabled: () -> Bool
    let frontmostBundleIdentifier: () -> String?
    let isPrivacyBlocked: (String?) -> Bool
    let isPrivateWebsiteGuardEnabled: () -> Bool
    let privateWebsiteDomains: () -> [String]

    /// The Mac's own settings and state (read on the main actor).
    static func live() -> ScreenMarkAnchorPrivacyEnvironment {
        ScreenMarkAnchorPrivacyEnvironment(
            isSecureEventInputEnabled: { IsSecureEventInputEnabled() },
            frontmostBundleIdentifier: { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
            isPrivacyBlocked: { bundleIdentifier in ScreenCapturePrivacyBlocklist.shared.isBlocked(bundleIdentifier: bundleIdentifier) },
            isPrivateWebsiteGuardEnabled: { PrivateWebsiteList.shared.isGuardEnabled },
            privateWebsiteDomains: { PrivateWebsiteList.shared.privateWebsiteDomains }
        )
    }
}

/// What a mark's element read through Accessibility says, AppKit global.
struct ScreenMarkElementFacts: Equatable {
    let role: String?
    let isSecureTextField: Bool
    let isOwnedByKnownBrowser: Bool
    let webContentPlacement: ScreenMarkWebContentPlacement
    /// The screenshot rule leaves its app out ("browsers whose pages can't
    /// be checked are left out": a private site open, or a window it
    /// couldn't check), so its marks don't follow either.
    let isOwnerLeftOutOfScreenshots: Bool
    let elementFrame: CGRect
    let windowFrame: CGRect
    let pageIdentity: ScreenMarkPageIdentity?
}

enum ScreenMarkAnchorPrivacy {

    /// Before anything is read: not under Secure Event Input, not with a
    /// privacy-blocked app in front.
    static func mayLookForAnElement(in environment: ScreenMarkAnchorPrivacyEnvironment) -> Bool {
        !environment.isSecureEventInputEnabled()
            && !environment.isPrivacyBlocked(environment.frontmostBundleIdentifier())
    }

    /// Once the element's owner is known, before any of its attributes are read.
    static func mayReadElement(ownerBundleIdentifier: String?, in environment: ScreenMarkAnchorPrivacyEnvironment) -> Bool {
        !environment.isPrivacyBlocked(ownerBundleIdentifier)
    }

    /// Never a password field. While "Keep private websites private" is on:
    /// never in an app the screenshot rule leaves out; in a browser, only
    /// what is clearly outside its page (the toolbar) or on a page whose
    /// address was read and isn't private; in any other app, a web page is
    /// checked the same way, its own screens are fine.
    static func mayAnchor(to elementFacts: ScreenMarkElementFacts, in environment: ScreenMarkAnchorPrivacyEnvironment) -> Bool {
        guard !elementFacts.isSecureTextField else { return false }
        guard environment.isPrivateWebsiteGuardEnabled() else { return true }
        guard !elementFacts.isOwnerLeftOutOfScreenshots else { return false }
        switch elementFacts.webContentPlacement {
        case let .insideWebPage(host):
            guard let host, !host.isEmpty else { return false }
            return !PrivateWebsiteList.isPrivate(host: host, domains: environment.privateWebsiteDomains())
        case .outsideWebContent:
            return true
        case .insideAppWebContent, .couldNotTell:
            return !elementFacts.isOwnedByKnownBrowser
        }
    }
}

// MARK: - Reading elements

/// An element kept between reads (an Accessibility element in the app; any
/// object in tests).
final class ScreenMarkElementHandle: @unchecked Sendable {
    let element: AnyObject

    init(element: AnyObject) {
        self.element = element
    }
}

struct ScreenMarkElementCandidate {
    let handle: ScreenMarkElementHandle
    let ownerBundleIdentifier: String?
}

/// The Accessibility reads the tracker makes; tests give a stand-in.
@MainActor
protocol ScreenMarkElementReading: AnyObject {
    /// The element at a point and its owner, nothing else read. Nil without
    /// Accessibility, over nothing, or over elfhub itself.
    func elementCandidate(atAppKitPoint appKitPoint: CGPoint) async -> ScreenMarkElementCandidate?
    func elementFacts(of elementHandle: ScreenMarkElementHandle) async -> ScreenMarkElementFacts?
    func anchorReading(of elementHandle: ScreenMarkElementHandle) async -> ScreenMarkAnchorReading
}

/// The real reads, off the main thread, through AccessibilityElementLocator.
@MainActor
final class AccessibilityScreenMarkElementReader: ScreenMarkElementReading {

    func elementCandidate(atAppKitPoint appKitPoint: CGPoint) async -> ScreenMarkElementCandidate? {
        let coreGraphicsPoint = GlobalCoordinateSpaceConversion.coreGraphicsPoint(fromAppKitGlobalPoint: appKitPoint)
        let foundElement = await Task.detached(priority: .userInitiated) {
            AccessibilityElementLocator.screenMarkElementCandidate(atCoreGraphicsGlobalPoint: coreGraphicsPoint)
        }.value
        guard let foundElement else { return nil }
        return ScreenMarkElementCandidate(
            handle: ScreenMarkElementHandle(element: ScreenMarkAccessibilityElements(element: foundElement.elementReference)),
            ownerBundleIdentifier: foundElement.ownerBundleIdentifier
        )
    }

    func elementFacts(of elementHandle: ScreenMarkElementHandle) async -> ScreenMarkElementFacts? {
        guard let markElements = elementHandle.element as? ScreenMarkAccessibilityElements else { return nil }
        let rawFacts = await Task.detached(priority: .userInitiated) {
            AccessibilityElementLocator.screenMarkElementFacts(of: markElements)
        }.value
        guard let rawFacts else { return nil }
        // The screenshot rule, the same check: a browser (or an app showing
        // a web page) with a private site open, or a window that couldn't be
        // checked, is left out.
        var isOwnerLeftOutOfScreenshots = false
        if !rawFacts.isSecureTextField, PrivateWebsiteList.shared.isGuardEnabled {
            let looksLikeABrowserPage: Bool
            if case .insideWebPage = rawFacts.webContentPlacement { looksLikeABrowserPage = true } else { looksLikeABrowserPage = false }
            if rawFacts.isOwnedByKnownBrowser || looksLikeABrowserPage {
                let screenshotExclusions = await PrivateWebsiteList.browserScreenshotExclusions([rawFacts.ownerProcessIdentifier])
                isOwnerLeftOutOfScreenshots = screenshotExclusions.excludedProcessIdentifiers.contains(rawFacts.ownerProcessIdentifier)
            }
        }
        return ScreenMarkElementFacts(
            role: rawFacts.role,
            isSecureTextField: rawFacts.isSecureTextField,
            isOwnedByKnownBrowser: rawFacts.isOwnedByKnownBrowser,
            webContentPlacement: rawFacts.webContentPlacement,
            isOwnerLeftOutOfScreenshots: isOwnerLeftOutOfScreenshots,
            elementFrame: GlobalCoordinateSpaceConversion.appKitRect(fromCoreGraphicsGlobalRect: rawFacts.coreGraphicsElementFrame),
            windowFrame: GlobalCoordinateSpaceConversion.appKitRect(fromCoreGraphicsGlobalRect: rawFacts.coreGraphicsWindowFrame),
            pageIdentity: rawFacts.webPageAddress.flatMap { ScreenMarkPageIdentity.forBrowserPage(address: $0) }
                ?? ScreenMarkPageIdentity.forWindowTitle(rawFacts.windowTitle)
        )
    }

    func anchorReading(of elementHandle: ScreenMarkElementHandle) async -> ScreenMarkAnchorReading {
        guard let markElements = elementHandle.element as? ScreenMarkAccessibilityElements else { return .gone }
        let rawReading = await Task.detached(priority: .userInitiated) {
            AccessibilityElementLocator.screenMarkAnchorReading(of: markElements)
        }.value
        switch rawReading {
        case .gone:
            return .gone
        case .unreadable:
            return .unreadable
        case let .found(coreGraphicsElementFrame, coreGraphicsWindowFrame, coreGraphicsPageContainerFrame, webPageAddress, windowTitle):
            return .found(
                elementFrame: GlobalCoordinateSpaceConversion.appKitRect(fromCoreGraphicsGlobalRect: coreGraphicsElementFrame),
                visibleFrame: ScreenMarkAnchorMath.visibleFrame(
                    pageContainerFrame: coreGraphicsPageContainerFrame.map {
                        GlobalCoordinateSpaceConversion.appKitRect(fromCoreGraphicsGlobalRect: $0)
                    },
                    windowFrame: GlobalCoordinateSpaceConversion.appKitRect(fromCoreGraphicsGlobalRect: coreGraphicsWindowFrame)
                ),
                // A browser page by its address; until it's readable again,
                // nothing is compared.
                pageIdentity: markElements.webArea == nil
                    ? ScreenMarkPageIdentity.forWindowTitle(windowTitle)
                    : ScreenMarkPageIdentity.forBrowserPage(address: webPageAddress)
            )
        }
    }
}

// MARK: - Poll schedule

/// How often anchored elements are read: every 0.1 s while marks move and
/// for a second after, every 0.5 s while they're still, every second (and
/// nothing read) while the screen is asleep, locked or another user's.
enum ScreenMarkAnchorPollSchedule {
    static let movingIntervalSeconds: TimeInterval = 0.1
    static let stillIntervalSeconds: TimeInterval = 0.5
    /// How long without movement before the poll slows down.
    static let stillAfterSeconds: TimeInterval = 1
    static let screenUnavailableIntervalSeconds: TimeInterval = 1

    static func interval(secondsSinceLastMovement: TimeInterval, isScreenUnavailable: Bool) -> TimeInterval {
        if isScreenUnavailable { return screenUnavailableIntervalSeconds }
        return secondsSinceLastMovement < stillAfterSeconds ? movingIntervalSeconds : stillIntervalSeconds
    }

    /// The Mac's own state: the session locked or not on the console, or
    /// the main display asleep.
    static func isScreenUnavailableNow() -> Bool {
        SystemComputerUseWakeGuard().currentSessionUnavailability() != nil || CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }
}

// MARK: - Tracker

/// Keeps anchored marks on their elements. Learns of marks from the bus,
/// reads their elements, and tells the overlay through the bus
/// (`.screenMarksFollowedTheirElements`, `.screenMarksLeftTheirPage`).
@MainActor
final class ScreenMarkAnchorTracker {
    private struct AnchoredMark {
        let elementHandle: ScreenMarkElementHandle
        var anchor: ScreenMarkAnchor
    }

    private let companionEventBus: CompanionEventBus
    private let elementReader: ScreenMarkElementReading
    private let privacyEnvironment: ScreenMarkAnchorPrivacyEnvironment
    private let now: () -> Date
    private let isScreenUnavailable: () -> Bool
    private let sleep: (TimeInterval) async -> Void
    private let displayFrameContaining: (CGPoint) -> CGRect?
    /// When a mark last moved (or was anchored): the poll is fast near it.
    private var lastMovementDate = Date.distantPast
    /// The names of the marks still on screen (the overlay's board), so a
    /// mark erased or replaced stops being read. Nil: every anchor counts.
    private let markIdentifiersOnScreen: (() -> [String])?
    private var anchoredMarks: [String: AnchoredMark] = [:]
    private(set) var anchoredMarkIdentifiers: [String] = []
    private var lastSentPlacements: [String: ScreenMarkAnchorPlacement] = [:]
    /// Bumped when every mark is dismissed, so a late read can't bring an
    /// anchor back.
    private var generation = 0
    private var eventSubscription: AnyCancellable?
    private var resolutionTask: Task<Void, Never>?
    private var pollingTask: Task<Void, Never>?

    var isPolling: Bool { pollingTask != nil }

    init(
        companionEventBus: CompanionEventBus,
        elementReader: ScreenMarkElementReading,
        privacyEnvironment: ScreenMarkAnchorPrivacyEnvironment,
        markIdentifiersOnScreen: (() -> [String])? = nil,
        now: @escaping () -> Date = { Date() },
        /// Nil for the Mac's own sleep, lock and user-switch state.
        isScreenUnavailable: (() -> Bool)? = nil,
        /// Nil for the Mac's displays (AppKit global frames).
        displayFrameContaining: ((CGPoint) -> CGRect?)? = nil,
        sleep: @escaping (TimeInterval) async -> Void = { seconds in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) {
        self.companionEventBus = companionEventBus
        self.elementReader = elementReader
        self.privacyEnvironment = privacyEnvironment
        self.now = now
        self.isScreenUnavailable = isScreenUnavailable ?? { ScreenMarkAnchorPollSchedule.isScreenUnavailableNow() }
        self.sleep = sleep
        self.displayFrameContaining = displayFrameContaining ?? { appKitPoint in
            NSScreen.screens.first { $0.frame.contains(appKitPoint) }?.frame
        }
        self.markIdentifiersOnScreen = markIdentifiersOnScreen
    }

    /// How long until the next read (`ScreenMarkAnchorPollSchedule`).
    var currentPollInterval: TimeInterval {
        ScreenMarkAnchorPollSchedule.interval(
            secondsSinceLastMovement: now().timeIntervalSince(lastMovementDate),
            isScreenUnavailable: isScreenUnavailable()
        )
    }

    func start() {
        guard eventSubscription == nil else { return }
        eventSubscription = companionEventBus.events
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in self?.handle(event) }
    }

    func stop() {
        eventSubscription = nil
        resolutionTask?.cancel()
        dropEveryAnchor()
    }

    func elementHandle(ofMarkIdentifier markIdentifier: String) -> ScreenMarkElementHandle? {
        anchoredMarks[markIdentifier]?.elementHandle
    }

    /// Waits for the anchors of the newest placed marks to be read.
    func waitForAnchorResolution() async {
        await resolutionTask?.value
    }

    private func handle(_ event: CompanionEvent) {
        switch event {
        case let .guidancePlaced(_, annotations, _):
            guard !annotations.isEmpty else { return }
            // Marks drawn now (new or redrawn by name) get fresh anchors.
            dropAnchors(ofMarkIdentifiers: annotations.compactMap(\.markIdentifier))
            let previousResolutionTask = resolutionTask
            let generationAtPlacement = generation
            resolutionTask = Task { [weak self] in
                await previousResolutionTask?.value
                await self?.resolveAnchors(for: annotations, generationAtPlacement: generationAtPlacement)
            }
        case .allGuidanceDismissed:
            generation += 1
            dropEveryAnchor()
        case let .screenMarksLeftTheirPage(markIdentifiers):
            dropAnchors(ofMarkIdentifiers: markIdentifiers)
        default:
            break
        }
    }

    private func resolveAnchors(for annotations: [PlacedAnnotation], generationAtPlacement: Int) async {
        guard ScreenMarkAnchorPrivacy.mayLookForAnElement(in: privacyEnvironment) else { return }
        var resolvedMarks: [(markIdentifier: String, anchoredMark: AnchoredMark, displayFrame: CGRect)] = []
        // Marks with no element of their own (a note in empty space) follow
        // another mark of the same reply; never one refused for privacy.
        var marksWithoutAnElement: [PlacedAnnotation] = []
        for annotation in annotations {
            guard let markIdentifier = annotation.markIdentifier else { continue }
            guard let candidate = await elementReader.elementCandidate(atAppKitPoint: ScreenMarkAnchorMath.anchorPoint(of: annotation.shape)),
                  ScreenMarkAnchorPrivacy.mayReadElement(ownerBundleIdentifier: candidate.ownerBundleIdentifier, in: privacyEnvironment),
                  let elementFacts = await elementReader.elementFacts(of: candidate.handle),
                  ScreenMarkAnchorPrivacy.mayAnchor(to: elementFacts, in: privacyEnvironment) else {
                continue
            }
            guard ScreenMarkAnchorMath.isUsableAnchor(
                elementFrame: elementFacts.elementFrame,
                role: elementFacts.role,
                windowFrame: elementFacts.windowFrame
            ) else {
                marksWithoutAnElement.append(annotation)
                continue
            }
            let anchoredMark = AnchoredMark(
                elementHandle: candidate.handle,
                anchor: ScreenMarkAnchor(elementFrameWhenPlaced: elementFacts.elementFrame, pageIdentityWhenPlaced: elementFacts.pageIdentity)
            )
            resolvedMarks.append((markIdentifier, anchoredMark, annotation.displayFrame))
        }
        for markWithoutAnElement in marksWithoutAnElement {
            guard let markIdentifier = markWithoutAnElement.markIdentifier,
                  let sameScreenMark = resolvedMarks.first(where: { $0.displayFrame == markWithoutAnElement.displayFrame }) else { continue }
            resolvedMarks.append((markIdentifier, sameScreenMark.anchoredMark, markWithoutAnElement.displayFrame))
        }
        // Everything was dismissed meanwhile, or the user went into a
        // password field: no anchor is kept.
        guard generation == generationAtPlacement, !Task.isCancelled,
              ScreenMarkAnchorPrivacy.mayLookForAnElement(in: privacyEnvironment) else { return }
        for resolvedMark in resolvedMarks {
            anchoredMarks[resolvedMark.markIdentifier] = resolvedMark.anchoredMark
            anchoredMarkIdentifiers.removeAll { $0 == resolvedMark.markIdentifier }
            anchoredMarkIdentifiers.append(resolvedMark.markIdentifier)
        }
        if !resolvedMarks.isEmpty {
            lastMovementDate = now()
        }
        startPollingIfNeeded()
    }

    /// One read of every anchored element; moves marks whose element moved
    /// and takes down marks whose page changed.
    func pollOnce() async {
        if let markIdentifiersOnScreen {
            let markIdentifiersStillOnScreen = Set(markIdentifiersOnScreen())
            dropAnchors(ofMarkIdentifiers: anchoredMarkIdentifiers.filter { !markIdentifiersStillOnScreen.contains($0) })
        }
        guard !anchoredMarkIdentifiers.isEmpty else {
            stopPolling()
            return
        }
        // Asleep, locked or another user's session: nothing is read until
        // the screen is back; the anchors stay.
        guard !isScreenUnavailable() else { return }
        // Secure Event Input came on (a password field) or a private app is
        // in front: stop following; the marks stay where they are.
        guard ScreenMarkAnchorPrivacy.mayLookForAnElement(in: privacyEnvironment) else {
            dropEveryAnchor()
            return
        }
        let generationAtStart = generation
        var readingsByElement: [ObjectIdentifier: ScreenMarkAnchorReading] = [:]
        for markIdentifier in anchoredMarkIdentifiers {
            guard let elementHandle = anchoredMarks[markIdentifier]?.elementHandle else { continue }
            let elementKey = ObjectIdentifier(elementHandle)
            if readingsByElement[elementKey] == nil {
                readingsByElement[elementKey] = await elementReader.anchorReading(of: elementHandle)
            }
        }
        guard generation == generationAtStart else { return }

        var followedPlacements: [String: ScreenMarkAnchorPlacement] = [:]
        var marksThatLeftTheirPage: [String] = []
        var aMarkMoved = false
        for markIdentifier in anchoredMarkIdentifiers {
            guard var anchoredMark = anchoredMarks[markIdentifier],
                  let reading = readingsByElement[ObjectIdentifier(anchoredMark.elementHandle)] else { continue }
            anchoredMark.anchor = ScreenMarkAnchorMath.anchor(anchoredMark.anchor, adoptingPageIdentityFrom: reading)
            anchoredMarks[markIdentifier] = anchoredMark
            switch ScreenMarkAnchorMath.outcome(of: anchoredMark.anchor, reading: reading) {
            case .follow(var placement):
                // A window moved to another display takes its marks there.
                if case let .found(elementFrame, _, _) = reading {
                    placement.displayFrame = displayFrameContaining(CGPoint(x: elementFrame.midX, y: elementFrame.midY))
                }
                // Moved: a different offset than last time (none before the first read).
                if placement.offset != (lastSentPlacements[markIdentifier]?.offset ?? .zero) {
                    aMarkMoved = true
                }
                if lastSentPlacements[markIdentifier] != placement {
                    followedPlacements[markIdentifier] = placement
                    lastSentPlacements[markIdentifier] = placement
                }
            case .leftItsPage:
                marksThatLeftTheirPage.append(markIdentifier)
            case .unchanged:
                break
            }
        }
        if aMarkMoved {
            lastMovementDate = now()
        }
        if !followedPlacements.isEmpty {
            companionEventBus.emit(.screenMarksFollowedTheirElements(placements: followedPlacements))
        }
        if !marksThatLeftTheirPage.isEmpty {
            dropAnchors(ofMarkIdentifiers: marksThatLeftTheirPage)
            companionEventBus.emit(.screenMarksLeftTheirPage(markIdentifiers: marksThatLeftTheirPage))
        }
    }

    private func startPollingIfNeeded() {
        guard pollingTask == nil, !anchoredMarkIdentifiers.isEmpty else { return }
        pollingTask = Task { [weak self, sleep] in
            while !Task.isCancelled {
                guard let pollInterval = self?.currentPollInterval else { return }
                await sleep(pollInterval)
                guard !Task.isCancelled, let self else { return }
                await self.pollOnce()
            }
        }
    }

    private func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    private func dropAnchors(ofMarkIdentifiers markIdentifiers: [String]) {
        for markIdentifier in markIdentifiers {
            anchoredMarks[markIdentifier] = nil
            lastSentPlacements[markIdentifier] = nil
        }
        anchoredMarkIdentifiers.removeAll { markIdentifiers.contains($0) }
        if anchoredMarkIdentifiers.isEmpty {
            stopPolling()
        }
    }

    private func dropEveryAnchor() {
        anchoredMarks = [:]
        anchoredMarkIdentifiers = []
        lastSentPlacements = [:]
        stopPolling()
    }
}
