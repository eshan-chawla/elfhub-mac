//
//  AccessibilityElementLocator.swift
//  elfhub
//
//  Reads the real UI element under a screen point through the Accessibility
//  API. Two uses:
//
//  - Precision: a model's pixel estimate is often a few points off. When the
//    point lands inside a real button or a highlight roughly covers a real
//    control, elfhub snaps to the element's true frame, so pointing,
//    annotating and clicking land exactly — even with weaker local models.
//  - Safety: consent decisions use the element's real role and title (e.g. a
//    "Send" default button, a password field) instead of the label the model
//    wrote, which a prompt injection on screen could influence.
//
//  Accessibility uses top-left-origin global coordinates, the same space as
//  Core Graphics events. Every call has a short messaging timeout so a hung
//  app can't stall elfhub, and lookups run off the main thread.
//

import AppKit
import ApplicationServices
import Foundation

// MARK: - Element Facts

/// What elfhub learned about the element under a point. Sendable so it can be
/// produced on a background task.
struct AccessibilityElementFacts: Equatable, Sendable {
    /// Element frame in Core Graphics global coordinates (top-left origin).
    let frameInCoreGraphicsGlobalCoordinates: CGRect?
    let role: String?
    let subrole: String?
    /// Best human-readable name: title, then description, then placeholder.
    let title: String?
    let isSecureTextField: Bool
    /// True when the element is its window's default button (the one Return
    /// presses) — typically the "commit" action of a dialog or form.
    let isDefaultButton: Bool
    let owningApplicationBundleIdentifier: String?
    /// Host of the web page the element sits in ("mail.google.com"), when it
    /// is inside a browser's web area. Lets consent treat a web mail or chat
    /// page like the native Mail or Slack app.
    var webPageHost: String? = nil
    /// True when the element is web content (a browser page, or an Electron
    /// app's UI). Accessibility actions there can report success without
    /// running the page's own event handlers, so elfhub uses real events.
    var isInsideWebContent: Bool = false
    /// The web element's id (AXDOMIdentifier), which no language changes:
    /// how a kit command recorded from this step finds it again.
    var domIdentifier: String? = nil
    /// The name a kit command finds it by (its title, else its
    /// description — not the placeholder, as `title` may be), so a
    /// recorded step matches what KitScreenActionExecutor looks for.
    var nameForKitMatching: String? = nil
    /// The frame of the window it's in: a control with no id or name is
    /// found again by its spot in that window.
    var windowFrameInCoreGraphicsGlobalCoordinates: CGRect? = nil
    /// A menu item's keyboard shortcut in canonical form ("cmd+q"), from
    /// its AXMenuItemCmd attributes: a quit, lock or log out is known by it
    /// whatever the menu's language.
    var menuItemShortcut: String? = nil
    /// True for an item in the menu bar's first menu, the Apple menu,
    /// whatever its title.
    var isInTheAppleMenu: Bool = false
    /// The title of the menu bar menu a menu item is in ("View"); nil for a
    /// context menu or the Dock's.
    var menuBarMenuTitle: String? = nil
    /// For an item in a Dock icon's menu: that icon's title, the app the
    /// menu belongs to (its Quit quits that app).
    var dockItemTitle: String? = nil
    /// What the latest browser outline said about this control (a secret
    /// field, a submit button and its part of the form, the button Return
    /// presses), when it is one of the outline's (WebPageControlFacts).
    var webControlFromTheOutline: WebPageControlFacts.Control? = nil
    /// Whether the outline's page shows money (a card field, a payment
    /// form); nil when no outline of this page is known.
    var webPageHasPaymentContext: Bool? = nil
}

// MARK: - Locator

nonisolated enum BrowserPageHostsScan: Equatable, Sendable {
    case hosts([String])
    case couldNotTell
}

enum AccessibilityElementLocator {

    /// Per-call messaging timeout. Keeps a frozen app from blocking elfhub.
    nonisolated static let messagingTimeoutInSeconds: Float = 0.05

    /// The element at a Core Graphics global point, or nil when Accessibility
    /// isn't granted, nothing is there, or the hit is elfhub's own overlay.
    static func elementFacts(atCoreGraphicsGlobalPoint coreGraphicsGlobalPoint: CGPoint) async -> AccessibilityElementFacts? {
        await Task.detached(priority: .userInitiated) {
            lookUpElementFactsSynchronously(atCoreGraphicsGlobalPoint: coreGraphicsGlobalPoint)
        }.value
    }

    /// The element that currently has keyboard focus (where typed text goes).
    static func focusedElementFacts() async -> AccessibilityElementFacts? {
        await Task.detached(priority: .userInitiated) {
            lookUpFocusedElementFactsSynchronously()
        }.value
    }

    /// One element's facts read now, synchronously (call off the main
    /// thread): how press_control and set_text check the element they
    /// registered before acting on it. Nil for elfhub's own UI.
    nonisolated static func elementFactsSynchronously(of element: AXUIElement) -> AccessibilityElementFacts? {
        guard AXIsProcessTrusted() else { return nil }
        return makeElementFacts(for: element)
    }

    // MARK: - Synchronous lookups (background)

    nonisolated private static func lookUpElementFactsSynchronously(
        atCoreGraphicsGlobalPoint coreGraphicsGlobalPoint: CGPoint
    ) -> AccessibilityElementFacts? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, messagingTimeoutInSeconds)

        var hitElement: AXUIElement?
        let hitTestResult = AXUIElementCopyElementAtPosition(
            systemWideElement,
            Float(coreGraphicsGlobalPoint.x),
            Float(coreGraphicsGlobalPoint.y),
            &hitElement
        )
        guard hitTestResult == .success, let hitElement else { return nil }
        return makeElementFacts(for: hitElement)
    }

    nonisolated private static func lookUpFocusedElementFactsSynchronously() -> AccessibilityElementFacts? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, messagingTimeoutInSeconds)

        var focusedElementValue: CFTypeRef?
        let focusResult = AXUIElementCopyAttributeValue(
            systemWideElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedElementValue
        )
        guard focusResult == .success,
              let focusedElementValue,
              CFGetTypeID(focusedElementValue) == AXUIElementGetTypeID() else { return nil }
        return makeElementFacts(for: focusedElementValue as! AXUIElement)
    }

    nonisolated private static func makeElementFacts(for element: AXUIElement) -> AccessibilityElementFacts? {
        AXUIElementSetMessagingTimeout(element, messagingTimeoutInSeconds)

        var owningProcessIdentifier: pid_t = 0
        AXUIElementGetPid(element, &owningProcessIdentifier)
        // The overlay is click-through but still part of elfhub's own
        // Accessibility tree; never treat our own UI as the target.
        if owningProcessIdentifier == ProcessInfo.processInfo.processIdentifier {
            return nil
        }

        let role = stringAttribute(kAXRoleAttribute, of: element)
        let subrole = stringAttribute(kAXSubroleAttribute, of: element)
        let titleAttribute = stringAttribute(kAXTitleAttribute, of: element)
        let descriptionAttribute = stringAttribute(kAXDescriptionAttribute, of: element)
        let title = [
            titleAttribute,
            descriptionAttribute,
            stringAttribute(kAXPlaceholderValueAttribute, of: element)
        ]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }

        let owningApplicationBundleIdentifier = NSRunningApplication(processIdentifier: owningProcessIdentifier)?.bundleIdentifier
        let enclosingWebArea = enclosingWebAreaElement(of: element)
        // Named apart from webPageHost(ofWebArea:): a local of the same name, called in its own initializer,
        // crashes the Swift compiler in Xcode 26, which CI uses.
        let hostOfEnclosingWebPage = enclosingWebArea.flatMap { webArea in
            isBrowser(bundleIdentifier: owningApplicationBundleIdentifier) ? webPageHost(ofWebArea: webArea) : nil
        }

        var facts = AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: frameAttribute(of: element),
            role: role,
            subrole: subrole,
            title: title,
            isSecureTextField: subrole == (kAXSecureTextFieldSubrole as String),
            isDefaultButton: isDefaultButtonOfItsWindow(element),
            owningApplicationBundleIdentifier: owningApplicationBundleIdentifier,
            webPageHost: hostOfEnclosingWebPage,
            isInsideWebContent: enclosingWebArea != nil,
            domIdentifier: enclosingWebArea == nil ? nil : stringAttribute("AXDOMIdentifier", of: element).flatMap { $0.isEmpty ? nil : $0 },
            nameForKitMatching: titleAttribute.flatMap { $0.isEmpty ? nil : $0 } ?? descriptionAttribute.flatMap { $0.isEmpty ? nil : $0 },
            windowFrameInCoreGraphicsGlobalCoordinates: windowFrame(of: element)
        )
        if role == ConsentPolicy.menuItemRole {
            facts.menuItemShortcut = MenuItemShortcut.canonicalCombo(
                commandCharacter: stringAttribute(kAXMenuItemCmdCharAttribute, of: element),
                modifiers: numberAttribute(kAXMenuItemCmdModifiersAttribute, of: element),
                glyph: numberAttribute(kAXMenuItemCmdGlyphAttribute, of: element)
            )
            if let menuBarPlace = menuBarPlace(ofMenuItem: element) {
                facts.isInTheAppleMenu = menuBarPlace.isFirstMenu
                facts.menuBarMenuTitle = menuBarPlace.menuTitle
            }
            if owningApplicationBundleIdentifier?.caseInsensitiveCompare(ConsentPolicy.dockBundleIdentifier) == .orderedSame {
                facts.dockItemTitle = dockItemTitle(ofMenuItem: element)
            }
        }
        return facts
    }

    /// For an item in a Dock icon's menu: that icon's title (the app's
    /// name), from the Dock item the menu hangs off.
    nonisolated private static func dockItemTitle(ofMenuItem element: AXUIElement) -> String? {
        var currentElement = element
        for _ in 0..<8 {
            var parentReference: CFTypeRef?
            guard AXUIElementCopyAttributeValue(currentElement, kAXParentAttribute as CFString, &parentReference) == .success,
                  let parentReference, CFGetTypeID(parentReference) == AXUIElementGetTypeID() else { return nil }
            let parentElement = parentReference as! AXUIElement
            if stringAttribute(kAXRoleAttribute, of: parentElement) == "AXDockItem" {
                return stringAttribute(kAXTitleAttribute, of: parentElement).flatMap { $0.isEmpty ? nil : $0 }
            }
            currentElement = parentElement
        }
        return nil
    }

    nonisolated private static func numberAttribute(_ attributeName: String, of element: AXUIElement) -> Int? {
        var valueReference: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &valueReference) == .success else { return nil }
        return (valueReference as? NSNumber)?.intValue
    }

    /// For a menu item in the menu bar: the title of its top menu and
    /// whether that menu is the bar's first (the Apple menu, in any
    /// language). Nil for a context menu or the Dock's.
    nonisolated private static func menuBarPlace(ofMenuItem element: AXUIElement) -> (menuTitle: String?, isFirstMenu: Bool)? {
        var currentElement = element
        for _ in 0..<12 {
            var parentReference: CFTypeRef?
            guard AXUIElementCopyAttributeValue(currentElement, kAXParentAttribute as CFString, &parentReference) == .success,
                  let parentReference, CFGetTypeID(parentReference) == AXUIElementGetTypeID() else { return nil }
            let parentElement = parentReference as! AXUIElement
            if stringAttribute(kAXRoleAttribute, of: parentElement) == (kAXMenuBarRole as String) {
                var childrenReference: CFTypeRef?
                guard AXUIElementCopyAttributeValue(parentElement, kAXChildrenAttribute as CFString, &childrenReference) == .success,
                      let menuBarItems = childrenReference as? [AnyObject], let firstMenuBarItem = menuBarItems.first,
                      CFGetTypeID(firstMenuBarItem) == AXUIElementGetTypeID() else { return nil }
                return (stringAttribute(kAXTitleAttribute, of: currentElement), CFEqual(firstMenuBarItem, currentElement))
            }
            currentElement = parentElement
        }
        return nil
    }

    /// The frame of the window an element is in (its AXWindow), or nil.
    nonisolated private static func windowFrame(of element: AXUIElement) -> CGRect? {
        var windowValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &windowValue) == .success,
              let windowValue, CFGetTypeID(windowValue) == AXUIElementGetTypeID() else { return nil }
        return frameAttribute(of: windowValue as! AXUIElement)
    }

    // MARK: - Web content

    /// How far up the tree to look for a web area. Web pages nest deeply;
    /// past this the element is treated as not web content.
    nonisolated static let maximumAncestorDepthForWebArea = 48

    /// Browsers whose web areas report the page's URL.
    nonisolated static let browserBundleIdentifierPrefixes = [
        "com.apple.safari", "com.google.chrome", "org.chromium", "org.mozilla.firefox",
        "com.microsoft.edgemac", "com.brave.browser", "company.thebrowser", "com.operasoftware",
        "com.vivaldi", "app.zen-browser", "com.kagi.kagimacos", "com.duckduckgo.macos.browser", "org.mozilla.nightly",
        "org.torproject.torbrowser", "io.gitlab.librewolf-community", "net.librewolf", "net.waterfox", "org.waterfoxproject",
        "ai.perplexity.comet", "com.openai.atlas"
    ]

    nonisolated static func isBrowser(bundleIdentifier: String?) -> Bool {
        guard let loweredBundleIdentifier = bundleIdentifier?.lowercased() else { return false }
        return browserBundleIdentifierPrefixes.contains { loweredBundleIdentifier.hasPrefix($0) }
    }

    static func pageHostsScanInWindows(
        processIdentifier: pid_t,
        hasOnScreenWindow: Bool = false
    ) async -> BrowserPageHostsScan {
        await readPageHostsInWindows(processIdentifier: processIdentifier, hasOnScreenWindow: hasOnScreenWindow).scan
    }

    /// The page-reading guard can still act on hosts found in a partial scan.
    /// The extension verifies its own tab if Accessibility is unavailable.
    static func knownPageHostsInWindows(processIdentifier: pid_t) async -> [String] {
        await readPageHostsInWindows(processIdentifier: processIdentifier, hasOnScreenWindow: false).knownHosts
    }

    private static func readPageHostsInWindows(
        processIdentifier: pid_t,
        hasOnScreenWindow: Bool
    ) async -> (scan: BrowserPageHostsScan, knownHosts: [String]) {
        await Task.detached(priority: .userInitiated) {
            pageHostsScanInWindowsSynchronously(processIdentifier: processIdentifier, hasOnScreenWindow: hasOnScreenWindow)
        }.value
    }

    nonisolated static func pageHostsScan(
        windowScans: [(pageHosts: [String], stoppedBeforeItsEnd: Bool)],
        allWindowsWereScanned: Bool,
        allVisitedBrowserMetadataWasReadable: Bool = true
    ) -> BrowserPageHostsScan {
        guard allWindowsWereScanned, allVisitedBrowserMetadataWasReadable,
              !windowScans.contains(where: \.stoppedBeforeItsEnd) else { return .couldNotTell }
        return .hosts(windowScans.flatMap(\.pageHosts))
    }

    /// Walks at most eight windows, about 0.1 s each and 0.3 s in all.
    nonisolated private static func pageHostsScanInWindowsSynchronously(
        processIdentifier: pid_t,
        hasOnScreenWindow: Bool
    ) -> (scan: BrowserPageHostsScan, knownHosts: [String]) {
        guard AXIsProcessTrusted() else { return (.couldNotTell, []) }
        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        AXUIElementSetMessagingTimeout(applicationElement, messagingTimeoutInSeconds)
        // Chromium browsers only show their pages to Accessibility once asked.
        AccessibilitySnapshotter.enableManualAccessibilityOnce(applicationElement: applicationElement, processIdentifier: processIdentifier)
        var windowsValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(applicationElement, kAXWindowsAttribute as CFString, &windowsValue) == .success,
              let windowElements = windowsValue as? [AXUIElement],
              !hasOnScreenWindow || !windowElements.isEmpty else { return (.couldNotTell, []) }

        let overallDeadline = Date().addingTimeInterval(0.3)
        var windowScans: [(pageHosts: [String], stoppedBeforeItsEnd: Bool)] = []
        var allVisitedBrowserMetadataWasReadable = true
        for windowElement in windowElements.prefix(8) {
            guard Date() < overallDeadline else { break }
            let windowDeadline = min(overallDeadline, Date().addingTimeInterval(0.1))
            var elementsToVisit: [(element: AXUIElement, depth: Int)] = [(windowElement, 0)]
            var visitedElementCount = 0
            var pageHosts: [String] = []
            var foundChildrenAtDepthLimit = false
            while !elementsToVisit.isEmpty, visitedElementCount < 400, Date() < windowDeadline {
                let (element, depth) = elementsToVisit.removeFirst()
                visitedElementCount += 1
                AXUIElementSetMessagingTimeout(element, messagingTimeoutInSeconds)
                let role = stringAttribute(kAXRoleAttribute, of: element)
                if role == nil { allVisitedBrowserMetadataWasReadable = false }
                if role == "AXWebArea" {
                    if let pageURL = webPageURL(ofWebArea: element), let scheme = pageURL.scheme?.lowercased() {
                        if let pageHost = pageHost(of: pageURL) {
                            pageHosts.append(pageHost)
                        } else if scheme == "http" || scheme == "https" {
                            allVisitedBrowserMetadataWasReadable = false
                        }
                    } else {
                        // A browser can expose a sidebar URL even while the
                        // address of its main web area is unavailable.
                        allVisitedBrowserMetadataWasReadable = false
                    }
                    // A page's own frames are inside it.
                    continue
                }
                var childrenValue: CFTypeRef?
                let childrenResult = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenValue)
                if childrenResult == .success, let children = childrenValue as? [AXUIElement] {
                    if depth < 14 {
                        elementsToVisit += children.map { ($0, depth + 1) }
                    } else if !children.isEmpty {
                        foundChildrenAtDepthLimit = true
                    }
                } else if childrenResult != .noValue && childrenResult != .attributeUnsupported {
                    allVisitedBrowserMetadataWasReadable = false
                }
            }
            windowScans.append((pageHosts, foundChildrenAtDepthLimit || !elementsToVisit.isEmpty))
        }
        let scan = pageHostsScan(
            windowScans: windowScans,
            allWindowsWereScanned: windowScans.count == windowElements.count,
            allVisitedBrowserMetadataWasReadable: allVisitedBrowserMetadataWasReadable
        )
        return (scan, windowScans.flatMap(\.pageHosts))
    }

    /// The AXWebArea the element is inside (itself included), if any.
    nonisolated private static func enclosingWebAreaElement(of element: AXUIElement) -> AXUIElement? {
        var currentElement = element
        for _ in 0..<maximumAncestorDepthForWebArea {
            AXUIElementSetMessagingTimeout(currentElement, messagingTimeoutInSeconds)
            if stringAttribute(kAXRoleAttribute, of: currentElement) == "AXWebArea" {
                return currentElement
            }
            var parentValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(currentElement, kAXParentAttribute as CFString, &parentValue) == .success,
                  let parentValue,
                  CFGetTypeID(parentValue) == AXUIElementGetTypeID() else {
                return nil
            }
            currentElement = parentValue as! AXUIElement
        }
        return nil
    }

    nonisolated private static func webPageHost(ofWebArea webArea: AXUIElement) -> String? {
        pageHost(of: webPageURL(ofWebArea: webArea))
    }

    nonisolated static func pageHost(of pageURL: URL?) -> String? {
        guard let pageURL, let scheme = pageURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return pageURL.host
    }

    nonisolated private static func webPageURL(ofWebArea webArea: AXUIElement) -> URL? {
        var urlValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(webArea, kAXURLAttribute as CFString, &urlValue) == .success,
              let urlValue else { return nil }
        if let pageURL = urlValue as? URL { return pageURL }
        if let pageURLString = urlValue as? String { return URL(string: pageURLString) }
        return nil
    }

    nonisolated private static func stringAttribute(_ attributeName: String, of element: AXUIElement) -> String? {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success else {
            return nil
        }
        return attributeValue as? String
    }

    nonisolated private static func frameAttribute(of element: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return nil
        }

        var elementOrigin = CGPoint.zero
        var elementSize = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &elementOrigin),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &elementSize) else {
            return nil
        }
        return CGRect(origin: elementOrigin, size: elementSize)
    }

    nonisolated private static func isDefaultButtonOfItsWindow(_ element: AXUIElement) -> Bool {
        var windowValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &windowValue) == .success,
              let windowValue,
              CFGetTypeID(windowValue) == AXUIElementGetTypeID() else {
            return false
        }

        var defaultButtonValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(windowValue as! AXUIElement, kAXDefaultButtonAttribute as CFString, &defaultButtonValue) == .success,
              let defaultButtonValue else {
            return false
        }
        return CFEqual(defaultButtonValue, element)
    }
}

// MARK: - Snapping Rules (pure)

/// Decides when a real element's frame should replace the model's estimate.
/// All rects and points are in Core Graphics global coordinates.
enum AccessibilitySnapping {

    /// Layout containers whose frames are far bigger than the thing the model
    /// meant; snapping to them would make the mark less precise, not more.
    static let containerRoles: Set<String> = [
        "AXApplication", "AXWindow", "AXSheet", "AXDrawer", "AXGroup",
        "AXScrollArea", "AXSplitGroup", "AXSplitter", "AXWebArea", "AXLayoutArea",
        "AXLayoutItem", "AXBrowser", "AXOutline", "AXTable", "AXList",
        "AXTabGroup", "AXToolbar", "AXUnknown"
    ]

    /// Discrete controls where clicking the center is always what's meant.
    /// Text areas are excluded on purpose: where in the text you click matters.
    static let centerClickableRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuBarItem",
        "AXPopUpButton", "AXMenuButton", "AXLink", "AXDisclosureTriangle", "AXImage"
    ]

    /// True when the element is a real, reasonably sized control on the
    /// display rather than a giant container or a sliver.
    static func isElementUsableForSnapping(
        elementFrame: CGRect,
        role: String?,
        displayBounds: CGRect
    ) -> Bool {
        if let role, containerRoles.contains(role) { return false }
        guard elementFrame.width >= 6, elementFrame.height >= 6 else { return false }
        return elementFrame.width <= displayBounds.width * 0.6
            && elementFrame.height <= displayBounds.height * 0.4
    }

    /// The point to click or point at: the element's center for discrete
    /// controls the model's point falls inside, otherwise nil (keep the model's point).
    static func snappedTargetPoint(
        modelPoint: CGPoint,
        elementFrame: CGRect,
        role: String?
    ) -> CGPoint? {
        guard let role, centerClickableRoles.contains(role), elementFrame.contains(modelPoint) else {
            return nil
        }
        return CGPoint(x: elementFrame.midX, y: elementFrame.midY)
    }

    /// A highlight snapped to the real element (with a little breathing room)
    /// when the model's box and the element substantially agree, otherwise nil.
    static func snappedHighlightFrame(modelFrame: CGRect, elementFrame: CGRect) -> CGRect? {
        let modelArea = modelFrame.width * modelFrame.height
        let elementArea = elementFrame.width * elementFrame.height
        guard modelArea > 0, elementArea > 0 else { return nil }

        let intersection = modelFrame.intersection(elementFrame)
        guard !intersection.isNull else { return nil }
        let intersectionArea = intersection.width * intersection.height
        let unionArea = modelArea + elementArea - intersectionArea
        let intersectionOverUnion = intersectionArea / unionArea

        guard intersectionOverUnion >= 0.3 else { return nil }
        return elementFrame.insetBy(dx: -4, dy: -4)
    }
}

// MARK: - Global Coordinate Conversion

/// Converts between Core Graphics global coordinates (top-left origin of the
/// primary display, used by events and Accessibility) and AppKit global
/// coordinates (bottom-left origin, used by windows and the overlay).
enum GlobalCoordinateSpaceConversion {

    /// Height of the primary display — the one whose AppKit frame origin is
    /// (0,0) and which defines the flip between the two systems.
    private static var primaryDisplayHeight: CGFloat {
        let primaryScreen = NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.screens.first
        return primaryScreen?.frame.height ?? 0
    }

    static func appKitPoint(fromCoreGraphicsGlobalPoint coreGraphicsGlobalPoint: CGPoint) -> CGPoint {
        CGPoint(x: coreGraphicsGlobalPoint.x, y: primaryDisplayHeight - coreGraphicsGlobalPoint.y)
    }

    /// The same flip the other way (it is its own inverse).
    static func coreGraphicsPoint(fromAppKitGlobalPoint appKitGlobalPoint: CGPoint) -> CGPoint {
        CGPoint(x: appKitGlobalPoint.x, y: primaryDisplayHeight - appKitGlobalPoint.y)
    }

    static func appKitRect(fromCoreGraphicsGlobalRect coreGraphicsGlobalRect: CGRect) -> CGRect {
        CGRect(
            x: coreGraphicsGlobalRect.origin.x,
            y: primaryDisplayHeight - coreGraphicsGlobalRect.maxY,
            width: coreGraphicsGlobalRect.width,
            height: coreGraphicsGlobalRect.height
        )
    }
}

// MARK: - Focused text field (dictation)

/// What dictation needs to know about the field the user is typing in.
struct FocusedTextFieldContext: Equatable, Sendable {
    let elementFacts: AccessibilityElementFacts
    /// True when the caret position can be read and set: a sign the element
    /// takes text even when its role isn't one of the usual text roles
    /// (web pages' editable areas).
    let isSelectedTextRangeSettable: Bool
    /// Up to the requested number of characters before the caret; nil for a
    /// password field, or when the app doesn't say.
    let textBeforeCaret: String?
    /// The focused element itself, so a later step (the correction watch) can
    /// come back to this very field instead of whatever is focused then.
    let elementReference: AccessibilityElementReference?
}

extension AccessibilityElementLocator {
    /// Slower apps (Electron, browsers) answer within this; it runs off the
    /// main thread, at the start and end of a dictation only.
    nonisolated private static let focusedTextFieldMessagingTimeoutInSeconds: Float = 0.25

    /// The focused element and the text just before its caret, read off the
    /// main thread. Nil when nothing is focused, or the focus is in elfhub
    /// itself (never read through Accessibility: it would wait on the main
    /// thread).
    static func focusedTextFieldContext(maximumCharactersBeforeCaret: Int) async -> FocusedTextFieldContext? {
        await Task.detached(priority: .userInitiated) {
            lookUpFocusedTextFieldContextSynchronously(maximumCharactersBeforeCaret: maximumCharactersBeforeCaret)
        }.value
    }

    nonisolated private static func lookUpFocusedTextFieldContextSynchronously(maximumCharactersBeforeCaret: Int) -> FocusedTextFieldContext? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, focusedTextFieldMessagingTimeoutInSeconds)

        var focusedElementValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWideElement, kAXFocusedUIElementAttribute as CFString, &focusedElementValue) == .success,
              let focusedElementValue,
              CFGetTypeID(focusedElementValue) == AXUIElementGetTypeID() else { return nil }
        let focusedElement = focusedElementValue as! AXUIElement
        guard let elementFacts = makeElementFacts(for: focusedElement) else { return nil }
        AXUIElementSetMessagingTimeout(focusedElement, focusedTextFieldMessagingTimeoutInSeconds)

        var isSelectedTextRangeSettable: DarwinBoolean = false
        let settableCheckResult = AXUIElementIsAttributeSettable(
            focusedElement,
            kAXSelectedTextRangeAttribute as CFString,
            &isSelectedTextRangeSettable
        )

        // Never read anything out of a password field.
        let textBeforeCaret = elementFacts.isSecureTextField
            ? nil
            : readTextBeforeCaret(of: focusedElement, maximumCharacterCount: maximumCharactersBeforeCaret)

        return FocusedTextFieldContext(
            elementFacts: elementFacts,
            isSelectedTextRangeSettable: settableCheckResult == .success && isSelectedTextRangeSettable.boolValue,
            textBeforeCaret: textBeforeCaret,
            elementReference: AccessibilityElementReference(element: focusedElement)
        )
    }

    /// The text between (caret − maximumCharacterCount) and the caret. Asks
    /// for just that range when the app supports it, else cuts it from the
    /// whole value. Accessibility ranges count UTF-16 units.
    nonisolated private static func readTextBeforeCaret(of element: AXUIElement, maximumCharacterCount: Int) -> String? {
        var selectedRangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selectedRangeValue) == .success,
              let selectedRangeValue,
              CFGetTypeID(selectedRangeValue) == AXValueGetTypeID() else { return nil }
        var selectedRange = CFRange()
        guard AXValueGetValue(selectedRangeValue as! AXValue, .cfRange, &selectedRange) else { return nil }

        let caretLocation = selectedRange.location
        guard caretLocation > 0 else { return "" }
        let startLocation = max(0, caretLocation - maximumCharacterCount)
        var requestedRange = CFRange(location: startLocation, length: caretLocation - startLocation)

        if let requestedRangeValue = AXValueCreate(.cfRange, &requestedRange) {
            var rangeTextValue: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                element,
                kAXStringForRangeParameterizedAttribute as CFString,
                requestedRangeValue,
                &rangeTextValue
            ) == .success, let rangeText = rangeTextValue as? String {
                return rangeText
            }
        }

        guard let wholeValue = stringAttribute(kAXValueAttribute, of: element) else { return nil }
        let wholeValueAsNSString = wholeValue as NSString
        guard caretLocation <= wholeValueAsNSString.length else { return nil }
        return wholeValueAsNSString.substring(with: NSRange(location: startLocation, length: caretLocation - startLocation))
    }
}

// MARK: - Screen marks that follow their element (Show S3)

/// What a mark's element says, read once when the mark is placed. Core
/// Graphics global coordinates. Never carries a value or any text but the
/// window's title and a browser page's address (compared in memory to tell
/// a new page).
nonisolated struct ScreenMarkRawElementFacts: Sendable {
    let role: String?
    let isSecureTextField: Bool
    let ownerProcessIdentifier: pid_t
    let isOwnedByKnownBrowser: Bool
    let webContentPlacement: ScreenMarkWebContentPlacement
    let webPageAddress: URL?
    let coreGraphicsElementFrame: CGRect
    let coreGraphicsWindowFrame: CGRect
    let windowTitle: String?

    /// A password field: only its subrole was read; nothing more of it is
    /// asked for, and it's never anchored.
    static func passwordField(ownerProcessIdentifier: pid_t) -> ScreenMarkRawElementFacts {
        ScreenMarkRawElementFacts(
            role: nil,
            isSecureTextField: true,
            ownerProcessIdentifier: ownerProcessIdentifier,
            isOwnedByKnownBrowser: false,
            webContentPlacement: .couldNotTell,
            webPageAddress: nil,
            coreGraphicsElementFrame: .zero,
            coreGraphicsWindowFrame: .zero,
            windowTitle: nil
        )
    }
}

/// Where a mark's element sits with respect to web content, for the
/// private-website line.
nonisolated enum ScreenMarkWebContentPlacement: Equatable, Sendable {
    /// The search up from the element reached its window without a web
    /// area: a browser's toolbar, or a native app.
    case outsideWebContent
    /// In a web area showing an http(s) page; nil when its host can't be read.
    case insideWebPage(host: String?)
    /// In a web area with no web address (an app's own web-built screens,
    /// a browser's internal pages).
    case insideAppWebContent
    /// The search timed out, failed or ran past its depth.
    case couldNotTell
}

nonisolated enum ScreenMarkRawAnchorReading: Sendable {
    case found(
        coreGraphicsElementFrame: CGRect,
        coreGraphicsWindowFrame: CGRect,
        coreGraphicsPageContainerFrame: CGRect?,
        webPageAddress: URL?,
        windowTitle: String?
    )
    case gone
    case unreadable
}

/// A mark's element and the page it sits in (its nearest scroll area or web
/// area, found once when the mark is placed), kept between reads.
nonisolated final class ScreenMarkAccessibilityElements: @unchecked Sendable {
    let element: AccessibilityElementReference
    /// Set by `screenMarkElementFacts`; the mark is cut off at its frame.
    var pageContainer: AccessibilityElementReference?
    /// The browser page it's in, if any (set with the facts): its address
    /// tells a new page.
    var webArea: AccessibilityElementReference?

    init(element: AccessibilityElementReference) {
        self.element = element
    }
}

extension AccessibilityElementLocator {

    /// The element at a point and its owner's bundle id, nothing else read
    /// (the owner is checked against the privacy blocklist first). Nil
    /// without Accessibility, over nothing, or over elfhub itself.
    nonisolated static func screenMarkElementCandidate(
        atCoreGraphicsGlobalPoint coreGraphicsGlobalPoint: CGPoint
    ) -> (elementReference: AccessibilityElementReference, ownerBundleIdentifier: String?)? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, messagingTimeoutInSeconds)
        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(
            systemWideElement,
            Float(coreGraphicsGlobalPoint.x),
            Float(coreGraphicsGlobalPoint.y),
            &hitElement
        ) == .success, let hitElement else { return nil }
        var owningProcessIdentifier: pid_t = 0
        AXUIElementGetPid(hitElement, &owningProcessIdentifier)
        guard owningProcessIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let ownerBundleIdentifier = NSRunningApplication(processIdentifier: owningProcessIdentifier)?.bundleIdentifier
        return (AccessibilityElementReference(element: hitElement), ownerBundleIdentifier)
    }

    /// Role, password-field subrole, where it sits in web content, frames
    /// and window title: nothing a field holds. Also finds the page the
    /// element scrolls in.
    nonisolated static func screenMarkElementFacts(of markElements: ScreenMarkAccessibilityElements) -> ScreenMarkRawElementFacts? {
        guard AXIsProcessTrusted() else { return nil }
        let element = markElements.element.element
        AXUIElementSetMessagingTimeout(element, messagingTimeoutInSeconds)
        var owningProcessIdentifier: pid_t = 0
        AXUIElementGetPid(element, &owningProcessIdentifier)
        // The subrole is read first: a password field is refused on it, and
        // nothing more of it (not even its frame) is asked for.
        if stringAttribute(kAXSubroleAttribute, of: element) == (kAXSecureTextFieldSubrole as String) {
            return .passwordField(ownerProcessIdentifier: owningProcessIdentifier)
        }
        guard let elementFrame = frameAttribute(of: element),
              let window = windowElement(of: element),
              let windowFrame = frameAttribute(of: window) else { return nil }
        let isOwnedByKnownBrowser = isBrowser(
            bundleIdentifier: NSRunningApplication(processIdentifier: owningProcessIdentifier)?.bundleIdentifier
        )
        var webContentPlacement = ScreenMarkWebContentPlacement.couldNotTell
        var webPageAddress: URL?
        switch screenMarkWebAreaSearch(from: element) {
        case .reachedTheWindow:
            webContentPlacement = .outsideWebContent
        case .couldNotTell:
            webContentPlacement = .couldNotTell
        case let .found(webArea):
            let pageAddress = webPageURL(ofWebArea: webArea)
            let isWebAddress = ["http", "https"].contains(pageAddress?.scheme?.lowercased() ?? "")
            if isWebAddress || (isOwnedByKnownBrowser && pageAddress == nil) {
                // A web page (or, in a browser, one whose address can't be read).
                webContentPlacement = .insideWebPage(host: pageHost(of: pageAddress))
                webPageAddress = pageAddress
                markElements.webArea = AccessibilityElementReference(element: webArea)
            } else {
                webContentPlacement = .insideAppWebContent
            }
        }
        markElements.pageContainer = nearestAncestor(
            of: element,
            withRoleIn: ScreenMarkAnchorMath.pageContainerRoles
        ).map { AccessibilityElementReference(element: $0) }
        return ScreenMarkRawElementFacts(
            role: stringAttribute(kAXRoleAttribute, of: element),
            isSecureTextField: false,
            ownerProcessIdentifier: owningProcessIdentifier,
            isOwnedByKnownBrowser: isOwnedByKnownBrowser,
            webContentPlacement: webContentPlacement,
            webPageAddress: webPageAddress,
            coreGraphicsElementFrame: elementFrame,
            coreGraphicsWindowFrame: windowFrame,
            windowTitle: stringAttribute(kAXTitleAttribute, of: window)
        )
    }

    nonisolated private enum ScreenMarkWebAreaSearchResult {
        case found(AXUIElement)
        case reachedTheWindow
        case couldNotTell
    }

    /// Up from the element (itself included) to its web area or its window.
    /// Any failed read, a timeout or running past the depth is "couldn't
    /// tell", never "outside".
    nonisolated private static func screenMarkWebAreaSearch(from element: AXUIElement) -> ScreenMarkWebAreaSearchResult {
        var currentElement = element
        for _ in 0..<maximumAncestorDepthForWebArea {
            AXUIElementSetMessagingTimeout(currentElement, messagingTimeoutInSeconds)
            var roleValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(currentElement, kAXRoleAttribute as CFString, &roleValue) == .success,
                  let role = roleValue as? String else { return .couldNotTell }
            if role == "AXWebArea" { return .found(currentElement) }
            if role == (kAXWindowRole as String) || role == (kAXApplicationRole as String) { return .reachedTheWindow }
            var parentValue: CFTypeRef?
            switch AXUIElementCopyAttributeValue(currentElement, kAXParentAttribute as CFString, &parentValue) {
            case .success:
                guard let parentValue, CFGetTypeID(parentValue) == AXUIElementGetTypeID() else { return .couldNotTell }
                currentElement = parentValue as! AXUIElement
            case .noValue, .attributeUnsupported:
                return .reachedTheWindow
            default:
                return .couldNotTell
            }
        }
        return .couldNotTell
    }

    /// The element's frame now, its window's frame and title; `.gone` once
    /// the element no longer exists (its page changed).
    nonisolated static func screenMarkAnchorReading(of markElements: ScreenMarkAccessibilityElements) -> ScreenMarkRawAnchorReading {
        guard AXIsProcessTrusted() else { return .unreadable }
        let element = markElements.element.element
        AXUIElementSetMessagingTimeout(element, messagingTimeoutInSeconds)
        var positionValue: CFTypeRef?
        let positionResult = AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue)
        if positionResult == .invalidUIElement { return .gone }
        guard positionResult == .success,
              let elementFrame = frameAttribute(of: element),
              let window = windowElement(of: element),
              let windowFrame = frameAttribute(of: window) else { return .unreadable }
        // An element whose page went away can linger without a size.
        if elementFrame.width <= 0 || elementFrame.height <= 0 { return .gone }
        return .found(
            coreGraphicsElementFrame: elementFrame,
            coreGraphicsWindowFrame: windowFrame,
            coreGraphicsPageContainerFrame: markElements.pageContainer.flatMap { pageContainer in
                AXUIElementSetMessagingTimeout(pageContainer.element, messagingTimeoutInSeconds)
                return frameAttribute(of: pageContainer.element)
            },
            webPageAddress: markElements.webArea.flatMap { webArea in
                AXUIElementSetMessagingTimeout(webArea.element, messagingTimeoutInSeconds)
                return webPageURL(ofWebArea: webArea.element)
            },
            windowTitle: markElements.webArea == nil ? stringAttribute(kAXTitleAttribute, of: window) : nil
        )
    }

    /// The element's nearest ancestor with one of these roles (itself not
    /// included), within the web-area depth.
    nonisolated private static func nearestAncestor(of element: AXUIElement, withRoleIn roles: Set<String>) -> AXUIElement? {
        var currentElement = element
        for _ in 0..<maximumAncestorDepthForWebArea {
            var parentValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(currentElement, kAXParentAttribute as CFString, &parentValue) == .success,
                  let parentValue,
                  CFGetTypeID(parentValue) == AXUIElementGetTypeID() else { return nil }
            currentElement = parentValue as! AXUIElement
            AXUIElementSetMessagingTimeout(currentElement, messagingTimeoutInSeconds)
            if let role = stringAttribute(kAXRoleAttribute, of: currentElement), roles.contains(role) {
                return currentElement
            }
        }
        return nil
    }

    nonisolated private static func windowElement(of element: AXUIElement) -> AXUIElement? {
        var windowValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &windowValue) == .success,
              let windowValue, CFGetTypeID(windowValue) == AXUIElementGetTypeID() else { return nil }
        let window = windowValue as! AXUIElement
        AXUIElementSetMessagingTimeout(window, messagingTimeoutInSeconds)
        return window
    }
}

// MARK: - Live typing (Type as I speak)

/// A focused element kept between reads, so the next read can tell whether
/// focus is still on the same one. Accessibility elements are thread-safe
/// handles; this only carries one across tasks.
final class AccessibilityElementReference: @unchecked Sendable, Equatable {
    let element: AXUIElement

    init(element: AXUIElement) {
        self.element = element
    }

    static func == (first: AccessibilityElementReference, second: AccessibilityElementReference) -> Bool {
        CFEqual(first.element, second.element)
    }
}

/// The focused field as Type as I speak reads it before each addition.
struct LiveTypingFieldReading: Sendable {
    let elementReference: AccessibilityElementReference
    let elementFacts: AccessibilityElementFacts
    /// The focus is on the element given to compare with.
    let isSameElement: Bool
    let caretLocation: Int?
    let selectionLength: Int
    let isSelectedTextRangeSettable: Bool
    /// Up to the requested characters before the caret; nil for a
    /// password field, or when the app doesn't say.
    let textBeforeCaret: String?
}

/// How a one-step swap of a take's typed words ended.
nonisolated enum TextSpanReplacementResult: Equatable, Sendable {
    /// The new text is in the field: it was read back.
    case replaced
    /// It didn't go in, or went in unseen. The selection after it was read,
    /// and words left selected were collapsed to their end: reading the
    /// field again tells what may go in next.
    case notReplaced
    /// It failed and the selection after it couldn't be read, so the caret
    /// was put at the span's end blind — inside the new text, if that went
    /// in unseen. Nothing more may go in.
    case unknown
}

extension AccessibilityElementLocator {
    /// Reads the focused element off the main thread: its facts, caret and
    /// selection, and whether it's `comparedElement`.
    static func liveTypingFieldReading(
        comparedWith comparedElement: AccessibilityElementReference?,
        maximumCharactersBeforeCaret: Int
    ) async -> LiveTypingFieldReading? {
        await Task.detached(priority: .userInitiated) {
            readLiveTypingFieldSynchronously(
                comparedWith: comparedElement,
                maximumCharactersBeforeCaret: maximumCharactersBeforeCaret
            )
        }.value
    }

    nonisolated private static func readLiveTypingFieldSynchronously(
        comparedWith comparedElement: AccessibilityElementReference?,
        maximumCharactersBeforeCaret: Int
    ) -> LiveTypingFieldReading? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, focusedTextFieldMessagingTimeoutInSeconds)
        var focusedElementValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWideElement, kAXFocusedUIElementAttribute as CFString, &focusedElementValue) == .success,
              let focusedElementValue,
              CFGetTypeID(focusedElementValue) == AXUIElementGetTypeID() else { return nil }
        let focusedElement = focusedElementValue as! AXUIElement
        AXUIElementSetMessagingTimeout(focusedElement, focusedTextFieldMessagingTimeoutInSeconds)
        guard let elementFacts = makeElementFacts(for: focusedElement) else { return nil }

        var isSelectedTextRangeSettable: DarwinBoolean = false
        let settableCheckResult = AXUIElementIsAttributeSettable(
            focusedElement,
            kAXSelectedTextRangeAttribute as CFString,
            &isSelectedTextRangeSettable
        )
        let selectedRange = selectedTextRange(of: focusedElement)
        let textBeforeCaret = elementFacts.isSecureTextField
            ? nil
            : readTextBeforeCaret(of: focusedElement, maximumCharacterCount: maximumCharactersBeforeCaret)

        return LiveTypingFieldReading(
            elementReference: AccessibilityElementReference(element: focusedElement),
            elementFacts: elementFacts,
            isSameElement: comparedElement.map { CFEqual($0.element, focusedElement) } ?? false,
            caretLocation: selectedRange.map { $0.location },
            selectionLength: selectedRange.map { $0.length } ?? 0,
            isSelectedTextRangeSettable: settableCheckResult == .success && isSelectedTextRangeSettable.boolValue,
            textBeforeCaret: textBeforeCaret
        )
    }

    nonisolated private static func selectedTextRange(of element: AXUIElement) -> CFRange? {
        var selectedRangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selectedRangeValue) == .success,
              let selectedRangeValue,
              CFGetTypeID(selectedRangeValue) == AXValueGetTypeID() else { return nil }
        var selectedRange = CFRange()
        guard AXValueGetValue(selectedRangeValue as! AXValue, .cfRange, &selectedRange) else { return nil }
        return selectedRange
    }

    /// What is known of one element (not the focused one), for judging it
    /// again before it is read. Nil when it can't be read.
    static func elementFacts(of elementReference: AccessibilityElementReference) async -> AccessibilityElementFacts? {
        await Task.detached(priority: .utility) {
            AXIsProcessTrusted() ? makeElementFacts(for: elementReference.element) : nil
        }.value
    }

    /// The element's text in `range` (UTF-16), for checking that typed words
    /// are still exactly as typed. Nil for a password field.
    static func text(inRange range: NSRange, of elementReference: AccessibilityElementReference) async -> String? {
        await Task.detached(priority: .userInitiated) {
            readTextSynchronously(inRange: range, of: elementReference.element)
        }.value
    }

    nonisolated private static func readTextSynchronously(inRange range: NSRange, of element: AXUIElement) -> String? {
        guard AXIsProcessTrusted(),
              copyStringAttributeValue(kAXSubroleAttribute, of: element) != (kAXSecureTextFieldSubrole as String) else { return nil }
        var requestedRange = CFRange(location: range.location, length: range.length)
        if let requestedRangeValue = AXValueCreate(.cfRange, &requestedRange) {
            var rangeTextValue: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                element,
                kAXStringForRangeParameterizedAttribute as CFString,
                requestedRangeValue,
                &rangeTextValue
            ) == .success, let rangeText = rangeTextValue as? String {
                return rangeText
            }
        }
        guard let wholeValue = copyStringAttributeValue(kAXValueAttribute, of: element) else { return nil }
        let wholeValueAsNSString = wholeValue as NSString
        guard range.location + range.length <= wholeValueAsNSString.length else { return nil }
        return wholeValueAsNSString.substring(with: range)
    }

    /// Selects `range` in the element and puts `text` in its place in one
    /// step (no keys pressed), then checks the field now holds `text` there
    /// (`TextSpanReplacementResult`). When it can't tell, `text` may have
    /// gone in unseen, so the caller reads the field again before adding
    /// anything. Only for native text fields: web content can accept this
    /// without its page noticing.
    static func replaceText(
        inRange range: NSRange,
        of elementReference: AccessibilityElementReference,
        with text: String
    ) async -> TextSpanReplacementResult {
        await Task.detached(priority: .userInitiated) {
            replaceTextSynchronously(inRange: range, of: elementReference.element, with: text)
        }.value
    }

    nonisolated private static func replaceTextSynchronously(
        inRange range: NSRange, of element: AXUIElement, with text: String
    ) -> TextSpanReplacementResult {
        guard AXIsProcessTrusted(),
              copyStringAttributeValue(kAXSubroleAttribute, of: element) != (kAXSecureTextFieldSubrole as String) else {
            return .notReplaced
        }
        AXUIElementSetMessagingTimeout(element, focusedTextFieldMessagingTimeoutInSeconds)
        return replaceText(
            inRange: range,
            with: text,
            selectRange: { rangeToSelect in setSelectedTextRange(rangeToSelect, of: element) },
            replaceSelection: { replacementText in
                AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, replacementText as CFString) == .success
            },
            readSelectedRange: {
                selectedTextRange(of: element).map { selectedRange in
                    NSRange(location: selectedRange.location, length: selectedRange.length)
                }
            },
            readText: { rangeToRead in readTextSynchronously(inRange: rangeToRead, of: element) }
        )
    }

    /// The replacement's steps, made through the calls given: the live
    /// Accessibility ones, or a fake field's in tests.
    nonisolated static func replaceText(
        inRange range: NSRange,
        with text: String,
        selectRange: (NSRange) -> Bool,
        replaceSelection: (String) -> Bool,
        readSelectedRange: () -> NSRange?,
        readText: (NSRange) -> String?
    ) -> TextSpanReplacementResult {
        let replacedRange = NSRange(location: range.location, length: (text as NSString).length)
        if selectRange(range), replaceSelection(text), readText(replacedRange) == text {
            return .replaced
        }
        // Words left selected would be replaced by whatever goes in next
        // (the rest of the take, or the user's next key), so a selection
        // collapses to its own end: the span's end while the typed words are
        // still selected, after the new text when the app left that
        // selected. A caret alone stays where it is.
        guard let selectionAfterFailure = readSelectedRange() else {
            // Collapsed blind, the caret may land inside new text that went
            // in unseen, right where the typed words used to end: the field
            // would look untouched, so nothing more may go in.
            _ = selectRange(NSRange(location: NSMaxRange(range), length: 0))
            return .unknown
        }
        if selectionAfterFailure.length > 0 {
            _ = selectRange(NSRange(location: NSMaxRange(selectionAfterFailure), length: 0))
        }
        return .notReplaced
    }

    nonisolated private static func setSelectedTextRange(_ range: NSRange, of element: AXUIElement) -> Bool {
        var requestedRange = CFRange(location: range.location, length: range.length)
        guard let requestedRangeValue = AXValueCreate(.cfRange, &requestedRange) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, requestedRangeValue) == .success
    }

    /// The element's whole text, for Learn from my corrections; nil for a
    /// password field, a field longer than `maximumCharacterCount` (not
    /// copied at all), or one that's gone.
    static func fieldText(of elementReference: AccessibilityElementReference, maximumCharacterCount: Int) async -> String? {
        await Task.detached(priority: .utility) {
            readFieldTextSynchronously(of: elementReference.element, maximumCharacterCount: maximumCharacterCount)
        }.value
    }

    nonisolated private static func readFieldTextSynchronously(of element: AXUIElement, maximumCharacterCount: Int) -> String? {
        guard AXIsProcessTrusted(),
              copyStringAttributeValue(kAXSubroleAttribute, of: element) != (kAXSecureTextFieldSubrole as String) else { return nil }
        AXUIElementSetMessagingTimeout(element, focusedTextFieldMessagingTimeoutInSeconds)
        var characterCountValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &characterCountValue) == .success,
           let characterCount = characterCountValue as? Int,
           characterCount > maximumCharacterCount {
            return nil
        }
        guard let fieldText = copyStringAttributeValue(kAXValueAttribute, of: element),
              fieldText.count <= maximumCharacterCount else { return nil }
        return fieldText
    }

    nonisolated private static func copyStringAttributeValue(_ attributeName: String, of element: AXUIElement) -> String? {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success else { return nil }
        return attributeValue as? String
    }
}

// MARK: - Accessibility Actions

/// Acts on native controls through Accessibility instead of synthetic mouse
/// and keyboard events — the "most precise channel first" rule. Pressing a
/// button with AXPress doesn't move the user's pointer or need the window in
/// front, and inserting text sets it in one step instead of character by
/// character. Web content is skipped on purpose: there these calls can
/// report success without running the page's own handlers.
enum AccessibilityElementActions {

    /// Controls where AXPress means exactly what a click means.
    nonisolated static let pressableRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuBarItem",
        "AXPopUpButton", "AXMenuButton", "AXDisclosureTriangle"
    ]

    /// Editable text roles that accept inserted text.
    nonisolated static let textInsertionRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]

    /// Below this length, typing character by character is quick enough and
    /// behaves exactly like the user typing.
    nonisolated static let minimumTextLengthForInsertion = 40

    /// True when a click on this element should be an AXPress.
    nonisolated static func shouldPressWithAccessibility(_ targetElementFacts: AccessibilityElementFacts?) -> Bool {
        guard let targetElementFacts, let role = targetElementFacts.role else { return false }
        return pressableRoles.contains(role) && !targetElementFacts.isInsideWebContent
    }

    /// True when this text should be inserted into the focused element in one
    /// step. Text with newlines or tabs is always typed, because those are
    /// real Return / Tab presses (which consent judges as such).
    nonisolated static func shouldInsertTextWithAccessibility(_ text: String, into focusedElementFacts: AccessibilityElementFacts?) -> Bool {
        guard let focusedElementFacts, let role = focusedElementFacts.role else { return false }
        let containsKeyPresses = text.contains("\n") || text.contains("\r") || text.contains("\t")
        return text.count >= minimumTextLengthForInsertion
            && !containsKeyPresses
            && textInsertionRoles.contains(role)
            && !focusedElementFacts.isSecureTextField
            && !focusedElementFacts.isInsideWebContent
    }

    /// Presses the control under the point, but only if it is still the
    /// element that was approved (same role and title) and it supports
    /// AXPress. Returns false — having done nothing — otherwise, so the
    /// caller can fall back to a real click.
    static func pressElement(
        atCoreGraphicsGlobalPoint coreGraphicsGlobalPoint: CGPoint,
        expectedRole: String?,
        expectedTitle: String?
    ) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            pressElementSynchronously(
                atCoreGraphicsGlobalPoint: coreGraphicsGlobalPoint,
                expectedRole: expectedRole,
                expectedTitle: expectedTitle
            )
        }.value
    }

    /// Inserts text at the focused element's caret (replacing any selection)
    /// and checks that the value actually changed. Returns false when the
    /// element refused or ignored it — nothing was changed then, so the
    /// caller can safely type the text instead.
    static func insertTextIntoFocusedElement(_ text: String, excludingProcessIdentifier: pid_t? = nil) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            insertTextIntoFocusedElementSynchronously(text, excludingProcessIdentifier: excludingProcessIdentifier)
        }.value
    }

    nonisolated private static func pressElementSynchronously(
        atCoreGraphicsGlobalPoint coreGraphicsGlobalPoint: CGPoint,
        expectedRole: String?,
        expectedTitle: String?
    ) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, AccessibilityElementLocator.messagingTimeoutInSeconds)

        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(
            systemWideElement,
            Float(coreGraphicsGlobalPoint.x),
            Float(coreGraphicsGlobalPoint.y),
            &hitElement
        ) == .success, let hitElement else { return false }
        AXUIElementSetMessagingTimeout(hitElement, AccessibilityElementLocator.messagingTimeoutInSeconds)

        var owningProcessIdentifier: pid_t = 0
        AXUIElementGetPid(hitElement, &owningProcessIdentifier)
        guard owningProcessIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }

        let hitRole = copyStringAttribute(kAXRoleAttribute, of: hitElement)
        guard let hitRole, hitRole == expectedRole, pressableRoles.contains(hitRole) else { return false }
        let hitTitle = [
            copyStringAttribute(kAXTitleAttribute, of: hitElement),
            copyStringAttribute(kAXDescriptionAttribute, of: hitElement),
            copyStringAttribute(kAXPlaceholderValueAttribute, of: hitElement)
        ]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard hitTitle == expectedTitle else { return false }

        var actionNames: CFArray?
        guard AXUIElementCopyActionNames(hitElement, &actionNames) == .success,
              let actionNames = actionNames as? [String],
              actionNames.contains(kAXPressAction as String) else { return false }

        return AXUIElementPerformAction(hitElement, kAXPressAction as CFString) == .success
    }

    nonisolated private static func insertTextIntoFocusedElementSynchronously(
        _ text: String, excludingProcessIdentifier: pid_t?
    ) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, AccessibilityElementLocator.messagingTimeoutInSeconds)

        var focusedElementValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWideElement, kAXFocusedUIElementAttribute as CFString, &focusedElementValue) == .success,
              let focusedElementValue,
              CFGetTypeID(focusedElementValue) == AXUIElementGetTypeID() else { return false }
        let focusedElement = focusedElementValue as! AXUIElement
        AXUIElementSetMessagingTimeout(focusedElement, AccessibilityElementLocator.messagingTimeoutInSeconds)

        // Focus can change between the coordinator's check and this AX call.
        if let excludingProcessIdentifier {
            var owningProcessIdentifier: pid_t = 0
            guard AXUIElementGetPid(focusedElement, &owningProcessIdentifier) == .success,
                  owningProcessIdentifier != excludingProcessIdentifier else { return false }
        }

        guard let role = copyStringAttribute(kAXRoleAttribute, of: focusedElement), textInsertionRoles.contains(role),
              copyStringAttribute(kAXSubroleAttribute, of: focusedElement) != (kAXSecureTextFieldSubrole as String) else {
            return false
        }

        var isSelectedTextSettable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(focusedElement, kAXSelectedTextAttribute as CFString, &isSelectedTextSettable) == .success,
              isSelectedTextSettable.boolValue else { return false }

        // Replacing a selection with identical text wouldn't change the value,
        // which would look like a failure and get the text typed twice.
        guard copyStringAttribute(kAXSelectedTextAttribute, of: focusedElement) != text else { return false }

        let valueBeforeInsertion = copyStringAttribute(kAXValueAttribute, of: focusedElement)
        guard AXUIElementSetAttributeValue(focusedElement, kAXSelectedTextAttribute as CFString, text as CFString) == .success else {
            return false
        }
        // Some apps accept the call and ignore it. Only report success when
        // the field's value really changed, so the caller never types the
        // text a second time after a real insertion.
        let valueAfterInsertion = copyStringAttribute(kAXValueAttribute, of: focusedElement)
        return valueAfterInsertion != valueBeforeInsertion
    }

    nonisolated private static func copyStringAttribute(_ attributeName: String, of element: AXUIElement) -> String? {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success else {
            return nil
        }
        return attributeValue as? String
    }
}
