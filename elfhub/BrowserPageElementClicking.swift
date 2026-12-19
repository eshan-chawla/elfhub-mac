//
//  BrowserPageElementClicking.swift
//  elfhub
//
//  click_element: click element N of the latest read_page list. It isn't a
//  way of acting of its own: the element is found again on the page (and
//  scrolled into view when it's outside the page's visible area), its
//  centre becomes a point in the screenshot, and from there it is an
//  ordinary click through ComputerUseSession's step path, so consent,
//  snapping to the control, the audit record and the trace are a click's.
//
//  BrowserPageElementClickRules (pure, tested with the page faked) decides
//  what finding the element again means: a different page in front, an
//  element that can no longer be read, or one whose role or name is no
//  longer what was read (a page reusing its nodes), is "the page has
//  changed" — another element is never guessed. An element is in view only
//  when it is itself on top at its centre: a sticky header, a banner or a
//  clipping container over it would take the click instead.
//  AccessibilityBrowserPageSource supplies the page as it is now through
//  Accessibility (AXScrollToVisible to scroll, a hit test at the centre).
//

import AppKit
import ApplicationServices
import Foundation

/// Element N of a page map, found again on the page in front.
nonisolated enum BrowserPageElementFrameLookup: Equatable, Sendable {
    /// Its frame now, with its centre inside the page's visible area;
    /// `wasScrolledIntoView` when the page had to scroll to show it (the
    /// screenshot the model saw no longer matches the screen).
    case inView(frameInCoreGraphicsGlobalCoordinates: CGRect, wasScrolledIntoView: Bool)
    /// Another page is in front, or the element can't be found or read.
    case pageChanged
    /// It stayed outside the page's visible area after scrolling.
    case couldNotBeScrolledIntoView
}

/// The page in front and one of its elements, as read now.
nonisolated struct BrowserPageElementPlacement: Equatable, Sendable {
    let pageHost: String?
    /// The page's area on screen now (its web area's frame).
    let visiblePageFrameInCoreGraphicsGlobalCoordinates: CGRect
    let elementFrameInCoreGraphicsGlobalCoordinates: CGRect
    /// Its role and name now, in the map's words (to tell it is still the
    /// control that was listed).
    let roleName: String?
    let name: String?
    /// Whether a click at its centre would reach it (it, something inside
    /// it, or the control just around it), rather than something covering it.
    let isOnTopAtItsCentre: Bool
}

enum BrowserPageElementClickRules {
    static let missingNumberReason = "click_element needs the number of an element from read_page."
    static let noPageReadYetReason = "call read_page first."
    static let pageChangedReason = "the page has changed since read_page; read the page again."

    static func noSuchElementReason(elementNumber: Int) -> String {
        "there's no element \(elementNumber) in the last read_page list; read the page again."
    }

    static func couldNotScrollIntoViewReason(elementNumber: Int) -> String {
        "element \(elementNumber) couldn't be scrolled into view; use the screenshot."
    }

    static func onAnotherScreenReason(elementNumber: Int) -> String {
        "element \(elementNumber) is on another screen; use the screenshot."
    }

    /// How long a page is given to finish scrolling to the element before
    /// it is read again.
    static let scrollSettleSeconds: Double = 0.25

    /// Whether the element's centre is inside the page's visible area and
    /// the element is on top there (an element with no size is never in
    /// view: there's nothing to click).
    static func isInView(_ placement: BrowserPageElementPlacement) -> Bool {
        let elementFrame = placement.elementFrameInCoreGraphicsGlobalCoordinates
        guard elementFrame.width > 0, elementFrame.height > 0, placement.isOnTopAtItsCentre else { return false }
        let elementCentre = CGPoint(x: elementFrame.midX, y: elementFrame.midY)
        return placement.visiblePageFrameInCoreGraphicsGlobalCoordinates.contains(elementCentre)
    }

    /// Whether the placement is still `pageElement` on the page it was read
    /// on: the same host, role and name.
    static func isSameElement(_ placement: BrowserPageElementPlacement, as pageElement: BrowserPageElement, onPageWithHost expectedPageHost: String?) -> Bool {
        placement.pageHost == expectedPageHost
            && placement.roleName == pageElement.roleName
            && placement.name == pageElement.name
    }

    /// Reads the element; when it's out of view (or covered), scrolls to it
    /// once, waits for the scroll to settle and reads it again.
    /// `readPlacement` gives nil when the element (or the page) can't be
    /// read any more.
    static func frameAfterBringingIntoView(
        of pageElement: BrowserPageElement,
        onPageWithHost expectedPageHost: String?,
        readPlacement: () async -> BrowserPageElementPlacement?,
        scrollIntoView: () async -> Void,
        waitForScrollToSettle: () async -> Void
    ) async -> BrowserPageElementFrameLookup {
        guard let placementBeforeScrolling = await readPlacement(),
              isSameElement(placementBeforeScrolling, as: pageElement, onPageWithHost: expectedPageHost) else { return .pageChanged }
        if isInView(placementBeforeScrolling) {
            return .inView(frameInCoreGraphicsGlobalCoordinates: placementBeforeScrolling.elementFrameInCoreGraphicsGlobalCoordinates, wasScrolledIntoView: false)
        }
        await scrollIntoView()
        await waitForScrollToSettle()
        guard let placementAfterScrolling = await readPlacement(),
              isSameElement(placementAfterScrolling, as: pageElement, onPageWithHost: expectedPageHost) else { return .pageChanged }
        guard isInView(placementAfterScrolling) else { return .couldNotBeScrolledIntoView }
        return .inView(frameInCoreGraphicsGlobalCoordinates: placementAfterScrolling.elementFrameInCoreGraphicsGlobalCoordinates, wasScrolledIntoView: true)
    }

    /// After a scroll, the element's frame read again once the fresh
    /// capture is taken may differ by this much (points) and the capture
    /// still be trusted; more means the page was still scrolling.
    static let maximumFrameMovementSinceCaptureInPoints: CGFloat = 2

    /// Whether the element moved more than that between two readings.
    static func elementMoved(from earlierFrame: CGRect, to laterFrame: CGRect) -> Bool {
        let largestEdgeMovement = max(
            abs(laterFrame.minX - earlierFrame.minX), abs(laterFrame.minY - earlierFrame.minY),
            abs(laterFrame.maxX - earlierFrame.maxX), abs(laterFrame.maxY - earlierFrame.maxY)
        )
        return largestEdgeMovement > maximumFrameMovementSinceCaptureInPoints
    }

    /// "click element 12 (link “open”)": the step as the pill and the
    /// approval card show it. The role and name are page text, cleaned as
    /// the controls list's are.
    // Not localized: also the step's line in the screen agent's history and run trace, as the other steps' are.
    static func actionDescription(for pageElement: BrowserPageElement, hidesPersonalNumbers: Bool) -> String {
        var elementWords = AccessibilitySnapshotFormatter.cleanedScreenText(pageElement.roleName, hidesPersonalNumbers: hidesPersonalNumbers)
        if let cleanedName = cleanedName(of: pageElement, hidesPersonalNumbers: hidesPersonalNumbers) {
            elementWords += (elementWords.isEmpty ? "" : " ") + "“\(cleanedName)”"
        }
        return elementWords.isEmpty
            ? "click element \(pageElement.number)"
            : "click element \(pageElement.number) (\(elementWords))"
    }

    /// The element's name, cleaned, for the click's label; nil when it has none.
    static func cleanedName(of pageElement: BrowserPageElement, hidesPersonalNumbers: Bool) -> String? {
        guard let name = pageElement.name else { return nil }
        let cleanedName = AccessibilitySnapshotFormatter.cleanedScreenText(name, hidesPersonalNumbers: hidesPersonalNumbers)
        return cleanedName.isEmpty ? nil : cleanedName
    }
}

// MARK: - Through Accessibility

extension AccessibilityBrowserPageSource {

    /// The element's Accessibility handle, carried to the thread that reads
    /// it; it is only read there, one call at a time.
    nonisolated private struct ElementHandle: @unchecked Sendable {
        let element: AXUIElement
    }

    func frameAfterBringingIntoView(elementNumber: Int, in pageMap: BrowserPageMap) async -> BrowserPageElementFrameLookup {
        // Only the latest map's elements are kept: any other map's numbers
        // mean the page has been read again (or not at all) since.
        guard let pageElement = pageMap.elements.first(where: { $0.number == elementNumber }),
              let elementNode = elementNode(number: elementNumber, inMapWithIdentifier: pageMap.mapIdentifier),
              let frontmostApplication = NSWorkspace.shared.frontmostApplication else { return .pageChanged }
        var elementProcessIdentifier: pid_t = 0
        // The browser the page was read in must still be the app in front.
        guard AXUIElementGetPid(elementNode, &elementProcessIdentifier) == .success,
              elementProcessIdentifier == frontmostApplication.processIdentifier else { return .pageChanged }
        let elementHandle = ElementHandle(element: elementNode)
        return await BrowserPageElementClickRules.frameAfterBringingIntoView(
            of: pageElement,
            onPageWithHost: pageMap.pageHost,
            readPlacement: {
                await Task.detached(priority: .userInitiated) {
                    Self.placementSynchronously(of: elementHandle, processIdentifier: elementProcessIdentifier)
                }.value
            },
            scrollIntoView: {
                await Task.detached(priority: .userInitiated) {
                    AXUIElementSetMessagingTimeout(elementHandle.element, AccessibilityElementLocator.messagingTimeoutInSeconds)
                    // A page scrolls itself to show the element; nothing is
                    // pressed or typed.
                    _ = AXUIElementPerformAction(elementHandle.element, "AXScrollToVisible" as CFString)
                }.value
            },
            waitForScrollToSettle: {
                try? await Task.sleep(nanoseconds: UInt64(BrowserPageElementClickRules.scrollSettleSeconds * 1_000_000_000))
            }
        )
    }

    /// The page in the front window now and the element in it — its frame,
    /// role and name read as read_page read them, and whether it is on top
    /// at its centre — or nil when either can't be read or the element isn't
    /// in that page any more (a tab was switched, the page was replaced).
    nonisolated private static func placementSynchronously(of elementHandle: ElementHandle, processIdentifier: pid_t) -> BrowserPageElementPlacement? {
        guard AXIsProcessTrusted() else { return nil }
        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        AXUIElementSetMessagingTimeout(applicationElement, AccessibilityElementLocator.messagingTimeoutInSeconds)
        let accessibilityTreeWalker = AccessibilitySnapshotter.accessibilityTreeWalker()
        guard let windowElement = AccessibilitySnapshotter.focusedWindowElement(of: applicationElement),
              let pageWebArea = accessibilityTreeWalker.pageWebArea(in: windowElement),
              let pageWebAreaElement = accessibilityTreeWalker.readNode(pageWebArea)?.element,
              isElement(elementHandle.element, inside: pageWebArea),
              let readElement = accessibilityTreeWalker.readNode(elementHandle.element)?.element else { return nil }
        let elementName = BrowserPageMapBuilder.elementName(of: readElement, firstStaticTextBelow: {
            BrowserPageMapBuilder.firstStaticTextBelow(
                elementHandle.element,
                levelsLeft: BrowserPageReadingRules.maximumNameSearchDepth,
                readNode: accessibilityTreeWalker.readNode
            )
        })
        return BrowserPageElementPlacement(
            pageHost: BrowserPageMapBuilder.pageHost(fromWebAreaAddress: pageWebAreaElement.linkAddress),
            visiblePageFrameInCoreGraphicsGlobalCoordinates: pageWebAreaElement.frameInCoreGraphicsGlobalCoordinates,
            elementFrameInCoreGraphicsGlobalCoordinates: readElement.frameInCoreGraphicsGlobalCoordinates,
            roleName: BrowserPageMapBuilder.interactiveRoleName(of: readElement),
            name: elementName,
            isOnTopAtItsCentre: isOnTop(
                elementHandle.element,
                atCentreOf: readElement.frameInCoreGraphicsGlobalCoordinates,
                applicationElement: applicationElement
            )
        )
    }

    /// How far up from the element the thing hit at its centre may be and
    /// still count as it: a link whose own frame is its text's, say.
    nonisolated private static let maximumAncestorLevelsForHit = 2

    /// Whether Accessibility's hit test at the element's centre finds the
    /// element, something inside it, or one of its two nearest parents —
    /// what the click (snapped to the control there) would reach. Anything
    /// else there (a sticky header, a banner, a container clipping it) is
    /// covering it. Kit commands' clicks use it too (KitScreenActionExecutor).
    nonisolated static func isOnTop(_ element: AXUIElement, atCentreOf elementFrame: CGRect, applicationElement: AXUIElement) -> Bool {
        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(applicationElement, Float(elementFrame.midX), Float(elementFrame.midY), &hitElement) == .success,
              let hitElement else { return false }
        if CFEqual(hitElement, element) || isElement(hitElement, inside: element) {
            return true
        }
        var currentElement = element
        for _ in 0..<maximumAncestorLevelsForHit {
            guard let parentElement = parentElement(of: currentElement) else { return false }
            if CFEqual(parentElement, hitElement) { return true }
            currentElement = parentElement
        }
        return false
    }

    /// Whether `ancestor` is among the element's parents (read_page's walk
    /// goes 40 levels deep, so its elements are found well within the limit).
    nonisolated private static func isElement(_ element: AXUIElement, inside ancestor: AXUIElement) -> Bool {
        var currentElement = element
        for _ in 0..<AccessibilityElementLocator.maximumAncestorDepthForWebArea {
            guard let parentElement = parentElement(of: currentElement) else { return false }
            if CFEqual(parentElement, ancestor) { return true }
            currentElement = parentElement
        }
        return false
    }

    nonisolated private static func parentElement(of element: AXUIElement) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(element, AccessibilityElementLocator.messagingTimeoutInSeconds)
        var parentValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parentValue) == .success,
              let parentValue,
              CFGetTypeID(parentValue) == AXUIElementGetTypeID() else { return nil }
        return (parentValue as! AXUIElement)
    }
}
