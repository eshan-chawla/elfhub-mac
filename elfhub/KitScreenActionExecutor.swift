//
//  KitScreenActionExecutor.swift
//  elfhub
//
//  Performs the steps a screen command's run.sh asks for (`elfhub act …`,
//  through KitActServer). Kit commands run without the per-request consent
//  gate — the user's press, or an Elf choosing a command from its kits, is
//  the request — so the hard lines are kept here, before every step:
//    - the run hasn't been stopped and is within its time;
//    - elfhub has Accessibility, and the screen isn't locked or asleep;
//    - the app is not on the private apps list, and a browser's page is not
//      a private website;
//    - a click, key or text goes only to the app in front;
//    - text is never typed into a password field or while Secure Event
//      Input is on.
//  Clicks on web content are real pointer clicks at the element's centre,
//  after scrolling it into view and checking that nothing covers it there
//  (AXPress on web content can report success without running the page's
//  handlers); native controls are pressed through Accessibility when they
//  can be. The pointer goes back where it was when the run ends
//  (KitActServer). Everything the executor touches goes through
//  KitScreenControlling, so tests drive it with a fake.
//

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

// MARK: - The seam

/// One element a step found, with what the step decides on.
struct KitFoundElement {
    var frame: CGRect
    var role: String?
    var isInsideWebContent: Bool
    /// Accessibility's hit test at its centre finds it (or something inside
    /// it, or one of its two nearest parents): a click there reaches it.
    var isOnTopAtItsCentre: Bool
    var toggleState: KitToggleState?
    /// The Accessibility element, for the real controller; nil in tests.
    var handle: AnyObject?

    var isVisible: Bool { frame.width > 1 && frame.height > 1 }
}

@MainActor
protocol KitScreenControlling: AnyObject {
    func hasAccessibilityPermission() -> Bool
    func frontmostApplicationBundleIdentifier() -> String?
    func isScreenUnavailable() -> Bool
    func isSecureEventInputActive() -> Bool
    func isFocusedElementSecureTextField() async -> Bool
    func isApplicationPrivacyBlocked(_ bundleIdentifier: String) -> Bool
    func isPrivateWebsite(host: String) -> Bool

    func openAddress(_ address: String, inApplication bundleIdentifier: String) async -> Bool
    /// Opens the app (or brings it to the front when it's running).
    func openApplication(_ bundleIdentifier: String) async -> Bool
    /// The address of the page in the app's main window, for browsers.
    func pageAddress(inApplication bundleIdentifier: String) -> String?
    func findElement(_ locator: KitElementLocator, inApplication bundleIdentifier: String) -> KitFoundElement?
    func isNamedElementShown(_ namedElement: KitNamedElement, inApplication bundleIdentifier: String) -> Bool
    func scrollIntoView(_ element: KitFoundElement) async

    func pointerLocation() -> CGPoint?
    func clickWithPointer(at point: CGPoint) async
    /// AXPress on a native control; false when it couldn't (nothing done).
    func pressWithAccessibility(_ element: KitFoundElement) -> Bool
    func postKeyCombo(_ comboString: String) async -> Bool
    func typeText(_ text: String) async -> Bool

    func isBrowserExtensionConnected(fromApplication bundleIdentifier: String) -> Bool
    func pause(seconds: Double) async
}

// MARK: - The executor

@MainActor
final class KitScreenActionExecutor {
    let controller: KitScreenControlling
    let pollIntervalInSeconds: Double
    /// How long a page gets to settle after scrolling an element into view.
    static let scrollSettleSeconds = 0.25
    /// A browser extension's connection gets longer than an element by default.
    static let defaultExtensionConnectionWaitInSeconds = 15.0

    init(controller: KitScreenControlling, pollIntervalInSeconds: Double = 0.1) {
        self.controller = controller
        self.pollIntervalInSeconds = pollIntervalInSeconds
    }

    func perform(_ request: KitActRequest, in session: KitActSession) async -> KitActResponse {
        let response = await performStep(request, in: session)
        session.performedStepCount += 1
        if !response.ok {
            session.lastStepFailure = response.error
        }
        return response
    }

    private func performStep(_ request: KitActRequest, in session: KitActSession) async -> KitActResponse {
        if let stoppedReason = session.reasonItCantGoOn() {
            return .failure(stoppedReason)
        }
        switch request.step {
        case .progress:
            session.onProgress(request.text ?? "")
            return .success
        case .openURL:
            return await openAddress(request, in: session)
        case .openApp:
            return await openApplication(request, in: session)
        case .wait:
            return await waitForElement(request, in: session)
        case .state:
            return readToggleState(request)
        case .click:
            return await click(request, in: session)
        case .keys:
            return await pressKeys(request, in: session)
        case .type:
            return await type(request, in: session)
        case .check:
            return await check(request, in: session)
        }
    }

    // MARK: Steps

    private func openAddress(_ request: KitActRequest, in session: KitActSession) async -> KitActResponse {
        guard let applicationBundleIdentifier = request.applicationBundleIdentifier, let address = request.text else {
            return .failure("open-url needs --app and an address.")
        }
        if let refusal = refusalBeforeReading(in: applicationBundleIdentifier) { return .failure(refusal) }
        if let addressHost = URL(string: address)?.host, controller.isPrivateWebsite(host: addressHost) {
            return .failure(Self.privateWebsiteRefusal)
        }
        guard await controller.openAddress(address, inApplication: applicationBundleIdentifier) else {
            return .failure("couldn't open \(address) in \(applicationBundleIdentifier).")
        }
        session.recordActed(inApplication: applicationBundleIdentifier)
        return .success
    }

    /// Opens the app and waits (up to the step's timeout) until it's in
    /// front, so the steps after it pass the "app in front" line.
    private func openApplication(_ request: KitActRequest, in session: KitActSession) async -> KitActResponse {
        guard let applicationBundleIdentifier = request.applicationBundleIdentifier else {
            return .failure("open-app needs --app.")
        }
        if let refusal = refusalBeforeReading(in: applicationBundleIdentifier) { return .failure(refusal) }
        guard await controller.openApplication(applicationBundleIdentifier) else {
            return .failure("couldn't open \(applicationBundleIdentifier).")
        }
        let waitLimitInSeconds = waitLimit(request, defaultInSeconds: KitActRequest.defaultWaitInSeconds, in: session)
        let cameToTheFront = await waitUntil(limitInSeconds: waitLimitInSeconds, in: session) {
            self.controller.frontmostApplicationBundleIdentifier() == applicationBundleIdentifier
        }
        switch cameToTheFront {
        case .conditionMet:
            session.recordActed(inApplication: applicationBundleIdentifier)
            return .success
        case let .interrupted(reason):
            return .failure(reason)
        case .timedOut:
            return .failure("\(applicationBundleIdentifier) didn't come to the front within \(Self.secondsText(waitLimitInSeconds)).")
        }
    }

    private func waitForElement(_ request: KitActRequest, in session: KitActSession) async -> KitActResponse {
        guard let applicationBundleIdentifier = request.applicationBundleIdentifier, let locator = request.locator else {
            return .failure("wait needs --app and an element.")
        }
        if let refusal = refusalBeforeReading(in: applicationBundleIdentifier) { return .failure(refusal) }
        let waitLimitInSeconds = waitLimit(request, defaultInSeconds: KitActRequest.defaultWaitInSeconds, in: session)
        let foundWhileWaiting = await waitUntil(limitInSeconds: waitLimitInSeconds, in: session) {
            self.isShown(locator, inApplication: applicationBundleIdentifier) != request.waitsUntilGone
        }
        switch foundWhileWaiting {
        case .conditionMet:
            return .success
        case let .interrupted(reason):
            return .failure(reason)
        case .timedOut:
            let elementDescription = Self.description(of: locator)
            return .failure(request.waitsUntilGone
                ? "\(elementDescription) was still there after \(Self.secondsText(waitLimitInSeconds))."
                : "\(elementDescription) didn't appear within \(Self.secondsText(waitLimitInSeconds)).")
        }
    }

    private func readToggleState(_ request: KitActRequest) -> KitActResponse {
        guard let applicationBundleIdentifier = request.applicationBundleIdentifier, let locator = request.locator else {
            return .failure("state needs --app and an element.")
        }
        if let refusal = refusalBeforeReading(in: applicationBundleIdentifier) { return .failure(refusal) }
        guard let foundElement = controller.findElement(locator, inApplication: applicationBundleIdentifier) else {
            return .failure("couldn't find \(Self.description(of: locator)).")
        }
        guard let toggleState = foundElement.toggleState else {
            return .failure("couldn't tell whether \(Self.description(of: locator)) is on.")
        }
        return KitActResponse(ok: true, value: toggleState.rawValue, error: nil)
    }

    private func click(_ request: KitActRequest, in session: KitActSession) async -> KitActResponse {
        guard let applicationBundleIdentifier = request.applicationBundleIdentifier, let locator = request.locator else {
            return .failure("click needs --app and an element.")
        }
        if let refusal = await refusalBeforeActing(in: applicationBundleIdentifier) { return .failure(refusal) }
        guard var foundElement = controller.findElement(locator, inApplication: applicationBundleIdentifier),
              foundElement.isVisible || foundElement.isInsideWebContent else {
            return .failure("couldn't find \(Self.description(of: locator)).")
        }

        if foundElement.isInsideWebContent {
            // A page element scrolled out of view, or under a sticky header,
            // is brought into view once and checked again.
            if !foundElement.isOnTopAtItsCentre || !foundElement.isVisible {
                await controller.scrollIntoView(foundElement)
                await controller.pause(seconds: Self.scrollSettleSeconds)
                guard let elementAfterScrolling = controller.findElement(locator, inApplication: applicationBundleIdentifier),
                      elementAfterScrolling.isVisible, elementAfterScrolling.isOnTopAtItsCentre else {
                    return .failure("\(Self.description(of: locator)) is covered or off screen.")
                }
                foundElement = elementAfterScrolling
            }
            if let refusal = await refusalBeforeActing(in: applicationBundleIdentifier) { return .failure(refusal) }
            session.rememberPointerBeforeFirstClick(controller.pointerLocation())
            await controller.clickWithPointer(at: CGPoint(x: foundElement.frame.midX, y: foundElement.frame.midY))
        } else if !controller.pressWithAccessibility(foundElement) {
            guard foundElement.isOnTopAtItsCentre else {
                return .failure("\(Self.description(of: locator)) is covered.")
            }
            session.rememberPointerBeforeFirstClick(controller.pointerLocation())
            await controller.clickWithPointer(at: CGPoint(x: foundElement.frame.midX, y: foundElement.frame.midY))
        }
        session.recordActed(inApplication: applicationBundleIdentifier)
        return .success
    }

    private func pressKeys(_ request: KitActRequest, in session: KitActSession) async -> KitActResponse {
        guard let applicationBundleIdentifier = request.applicationBundleIdentifier, let comboString = request.text else {
            return .failure("keys needs --app and a combo.")
        }
        if let refusal = await refusalBeforeActing(in: applicationBundleIdentifier) { return .failure(refusal) }
        guard await controller.postKeyCombo(comboString) else {
            return .failure("\"\(comboString)\" isn't a key combination elfhub knows.")
        }
        session.recordActed(inApplication: applicationBundleIdentifier)
        return .success
    }

    private func type(_ request: KitActRequest, in session: KitActSession) async -> KitActResponse {
        guard let applicationBundleIdentifier = request.applicationBundleIdentifier, let text = request.text else {
            return .failure("type needs --app and the text.")
        }
        if let refusal = await refusalBeforeActing(in: applicationBundleIdentifier) { return .failure(refusal) }
        let isFocusedFieldSecure = await controller.isFocusedElementSecureTextField()
        if controller.isSecureEventInputActive() || isFocusedFieldSecure {
            return .failure("that's a password field: typing there is the user's step.")
        }
        guard await controller.typeText(text) else {
            return .failure("couldn't type the text.")
        }
        session.recordActed(inApplication: applicationBundleIdentifier)
        return .success
    }

    private func check(_ request: KitActRequest, in session: KitActSession) async -> KitActResponse {
        guard let applicationBundleIdentifier = request.applicationBundleIdentifier, let check = request.check else {
            return .failure("check needs --app and what to check.")
        }
        if let refusal = refusalBeforeReading(in: applicationBundleIdentifier) { return .failure(refusal) }
        switch check {
        case .frontmost:
            return controller.frontmostApplicationBundleIdentifier() == applicationBundleIdentifier
                ? .success
                : .failure("\(applicationBundleIdentifier) isn't in front.")
        case .pageAddress:
            let wantedPrefix = (request.addressPrefix ?? "").lowercased()
            let waitLimitInSeconds = waitLimit(request, defaultInSeconds: KitActRequest.defaultWaitInSeconds, in: session)
            let pageOutcome = await waitUntil(limitInSeconds: waitLimitInSeconds, in: session) {
                (self.controller.pageAddress(inApplication: applicationBundleIdentifier)?.lowercased().hasPrefix(wantedPrefix)) == true
            }
            switch pageOutcome {
            case .conditionMet: return .success
            case let .interrupted(reason): return .failure(reason)
            case .timedOut: return .failure("the page isn't \(request.addressPrefix ?? "") after \(Self.secondsText(waitLimitInSeconds)).")
            }
        case .browserExtensionConnected:
            let waitLimitInSeconds = waitLimit(request, defaultInSeconds: Self.defaultExtensionConnectionWaitInSeconds, in: session)
            let connectionOutcome = await waitUntil(limitInSeconds: waitLimitInSeconds, in: session) {
                self.controller.isBrowserExtensionConnected(fromApplication: applicationBundleIdentifier)
            }
            switch connectionOutcome {
            case .conditionMet: return .success
            case let .interrupted(reason): return .failure(reason)
            case .timedOut: return .failure("elfhub's extension didn't connect from \(applicationBundleIdentifier) within \(Self.secondsText(waitLimitInSeconds)).")
            }
        }
    }

    // MARK: Checks

    static let privateWebsiteRefusal = "this website is on the private list: that's the user's step."

    /// Before a step that only reads: Accessibility, an unlocked screen and
    /// an app that isn't private.
    private func refusalBeforeReading(in applicationBundleIdentifier: String) -> String? {
        guard controller.hasAccessibilityPermission() else {
            return "elfhub needs Accessibility (System Settings › Privacy & Security › Accessibility)."
        }
        if controller.isScreenUnavailable() {
            return "the screen is locked or asleep."
        }
        if controller.isApplicationPrivacyBlocked(applicationBundleIdentifier) {
            return "\(applicationBundleIdentifier) is on the private apps list: that's the user's step."
        }
        return nil
    }

    /// Before a click, key or text: what reading needs, the app in front,
    /// and a page that isn't a private website.
    private func refusalBeforeActing(in applicationBundleIdentifier: String) async -> String? {
        if let readingRefusal = refusalBeforeReading(in: applicationBundleIdentifier) {
            return readingRefusal
        }
        guard controller.frontmostApplicationBundleIdentifier() == applicationBundleIdentifier else {
            return "\(applicationBundleIdentifier) isn't in front any more."
        }
        if let pageHost = BrowserPageMapBuilder.pageHost(fromWebAreaAddress: controller.pageAddress(inApplication: applicationBundleIdentifier)),
           controller.isPrivateWebsite(host: pageHost) {
            return Self.privateWebsiteRefusal
        }
        return nil
    }

    private func isShown(_ locator: KitElementLocator, inApplication applicationBundleIdentifier: String) -> Bool {
        if let namedElement = locator.namedElement {
            return controller.isNamedElementShown(namedElement, inApplication: applicationBundleIdentifier)
        }
        return controller.findElement(locator, inApplication: applicationBundleIdentifier)?.isVisible == true
    }

    private enum WaitOutcome {
        case conditionMet
        case timedOut
        case interrupted(String)
    }

    /// Checks `condition` every poll interval until it holds; Stop, the
    /// run's time or a locked screen ends it early.
    private func waitUntil(limitInSeconds: Double, in session: KitActSession, condition: () -> Bool) async -> WaitOutcome {
        var secondsWaited = 0.0
        while true {
            if let stoppedReason = session.reasonItCantGoOn() { return .interrupted(stoppedReason) }
            if controller.isScreenUnavailable() { return .interrupted("the screen is locked or asleep.") }
            if condition() { return .conditionMet }
            guard secondsWaited < limitInSeconds else { return .timedOut }
            await controller.pause(seconds: pollIntervalInSeconds)
            secondsWaited += pollIntervalInSeconds
        }
    }

    /// The script's limit (or the default), never past the longest wait or
    /// the run's own time.
    private func waitLimit(_ request: KitActRequest, defaultInSeconds: Double, in session: KitActSession) -> Double {
        let requestedLimit = min(request.timeoutInSeconds ?? defaultInSeconds, KitActRequest.maximumWaitInSeconds)
        return max(0, min(requestedLimit, session.secondsLeft()))
    }

    static func description(of locator: KitElementLocator) -> String {
        if let namedElement = locator.namedElement {
            return namedElement == .openPanel ? "the folder picker" : "Go to Folder's field"
        }
        if let domIdentifier = locator.domIdentifier {
            return "the element with id \(domIdentifier)"
        }
        let roleText = locator.role.map { $0.hasPrefix("AX") ? String($0.dropFirst(2)).lowercased() : $0 } ?? "element"
        return locator.title.map { "the \(roleText) \"\($0)\"" } ?? "the \(roleText)"
    }

    private static func secondsText(_ seconds: Double) -> String {
        seconds == seconds.rounded() ? "\(Int(seconds)) s" : String(format: "%.1f s", seconds)
    }
}

// MARK: - The real controller

/// Drives apps through Accessibility and posted events. Only made in the
/// app (never in the unit-test host).
@MainActor
final class AccessibilityKitScreenController: KitScreenControlling {
    private let browserExtensionBridge: BrowserExtensionBridge
    private let wakeGuard: ComputerUseWakeGuarding
    /// A little longer than the locator's: a page's tree is built on demand
    /// the first time it's asked for.
    private static let messagingTimeoutInSeconds: Float = 0.5

    init(
        browserExtensionBridge: BrowserExtensionBridge = .shared,
        wakeGuard: ComputerUseWakeGuarding = ComputerUseWakeGuards.forThisProcess()
    ) {
        self.browserExtensionBridge = browserExtensionBridge
        self.wakeGuard = wakeGuard
    }

    func hasAccessibilityPermission() -> Bool { AXIsProcessTrusted() }

    func frontmostApplicationBundleIdentifier() -> String? {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    func isScreenUnavailable() -> Bool { wakeGuard.currentSessionUnavailability() != nil }

    func isSecureEventInputActive() -> Bool { IsSecureEventInputEnabled() }

    func isFocusedElementSecureTextField() async -> Bool {
        await AccessibilityElementLocator.focusedElementFacts()?.isSecureTextField == true
    }

    func isApplicationPrivacyBlocked(_ bundleIdentifier: String) -> Bool {
        ScreenCapturePrivacyBlocklist.shared.isBlocked(bundleIdentifier: bundleIdentifier)
    }

    func isPrivateWebsite(host: String) -> Bool { PrivateWebsiteList.shared.isPrivate(host: host) }

    func openAddress(_ address: String, inApplication bundleIdentifier: String) async -> Bool {
        guard let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier),
              let addressURL = URL(string: address) else { return false }
        let openConfiguration = NSWorkspace.OpenConfiguration()
        openConfiguration.activates = true
        do {
            _ = try await NSWorkspace.shared.open([addressURL], withApplicationAt: applicationURL, configuration: openConfiguration)
            return true
        } catch {
            return false
        }
    }

    func openApplication(_ bundleIdentifier: String) async -> Bool {
        guard let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else { return false }
        let openConfiguration = NSWorkspace.OpenConfiguration()
        openConfiguration.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: applicationURL, configuration: openConfiguration)
            return true
        } catch {
            return false
        }
    }

    func pageAddress(inApplication bundleIdentifier: String) -> String? {
        guard let applicationElement = applicationElement(for: bundleIdentifier),
              let webArea = pageWebArea(of: applicationElement) else { return nil }
        if let pageURL = attribute("AXURL", of: webArea) as? URL {
            return pageURL.absoluteString
        }
        return attribute("AXURL", of: webArea) as? String
    }

    /// Looks in the page first (a browser's web area), then the whole
    /// front window, so a native app's controls are found too.
    func findElement(_ locator: KitElementLocator, inApplication bundleIdentifier: String) -> KitFoundElement? {
        guard locator.namedElement == nil,
              let applicationElement = applicationElement(for: bundleIdentifier) else { return nil }
        if let webArea = pageWebArea(of: applicationElement),
           let pageElement = AccessibilityElementMatching.find(locator, under: webArea, children: children(of:), facts: nodeFacts(of:)) {
            return foundElement(pageElement, isInsideWebContent: true, applicationElement: applicationElement)
        }
        guard let windowElement = pageWindow(of: applicationElement),
              let windowControl = AccessibilityElementMatching.find(locator, under: windowElement, children: children(of:), facts: nodeFacts(of:)) else {
            return nil
        }
        return foundElement(windowControl, isInsideWebContent: false, applicationElement: applicationElement)
    }

    private func foundElement(_ element: AXUIElement, isInsideWebContent: Bool, applicationElement: AXUIElement) -> KitFoundElement {
        let elementFrame = frame(of: element) ?? .zero
        return KitFoundElement(
            frame: elementFrame,
            role: attribute(kAXRoleAttribute, of: element) as? String,
            isInsideWebContent: isInsideWebContent,
            isOnTopAtItsCentre: elementFrame.width > 1 && elementFrame.height > 1
                && AccessibilityBrowserPageSource.isOnTop(element, atCentreOf: elementFrame, applicationElement: applicationElement),
            toggleState: AccessibilityElementMatching.toggleState(fromAccessibilityValue: attribute(kAXValueAttribute, of: element)),
            handle: element
        )
    }

    func isNamedElementShown(_ namedElement: KitNamedElement, inApplication bundleIdentifier: String) -> Bool {
        switch namedElement {
        case .openPanel:
            return folderPicker(inApplication: bundleIdentifier) != nil
        case .goToFolderField:
            return goToFolderField(inApplication: bundleIdentifier) != nil
        }
    }

    func scrollIntoView(_ element: KitFoundElement) async {
        guard let handle = element.handle, CFGetTypeID(handle) == AXUIElementGetTypeID() else { return }
        // The page scrolls itself to show the element; nothing is pressed.
        _ = AXUIElementPerformAction(handle as! AXUIElement, "AXScrollToVisible" as CFString)
    }

    func pointerLocation() -> CGPoint? { ScreenActionSynthesizer.currentPointerLocation() }

    func clickWithPointer(at point: CGPoint) async {
        await ScreenActionSynthesizer.performSingleClick(at: point)
    }

    func pressWithAccessibility(_ element: KitFoundElement) -> Bool {
        guard !element.isInsideWebContent,
              let role = element.role, AccessibilityElementActions.pressableRoles.contains(role),
              let handle = element.handle, CFGetTypeID(handle) == AXUIElementGetTypeID() else { return false }
        return AXUIElementPerformAction(handle as! AXUIElement, kAXPressAction as CFString) == .success
    }

    func postKeyCombo(_ comboString: String) async -> Bool {
        await ScreenActionSynthesizer.performKeyCombo(comboString: comboString)
    }

    func typeText(_ text: String) async -> Bool {
        await ScreenActionSynthesizer.typeText(text)
    }

    func isBrowserExtensionConnected(fromApplication bundleIdentifier: String) -> Bool {
        browserExtensionBridge.connections.contains { $0.browserBundleIdentifier == bundleIdentifier }
    }

    func pause(seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
    }

    // MARK: Accessibility helpers

    private func applicationElement(for bundleIdentifier: String) -> AXUIElement? {
        guard AXIsProcessTrusted(),
              let runningApplication = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first else { return nil }
        let applicationElement = AXUIElementCreateApplication(runningApplication.processIdentifier)
        AXUIElementSetMessagingTimeout(applicationElement, Self.messagingTimeoutInSeconds)
        // Chromium builds its web content's tree only when asked.
        AccessibilitySnapshotter.enableManualAccessibilityOnce(
            applicationElement: applicationElement,
            processIdentifier: runningApplication.processIdentifier
        )
        return applicationElement
    }

    private func attribute(_ attributeName: String, of element: AXUIElement) -> CFTypeRef? {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success else { return nil }
        return attributeValue
    }

    private func elementAttribute(_ attributeName: String, of element: AXUIElement) -> AXUIElement? {
        guard let attributeValue = attribute(attributeName, of: element),
              CFGetTypeID(attributeValue) == AXUIElementGetTypeID() else { return nil }
        return (attributeValue as! AXUIElement)
    }

    private func children(of element: AXUIElement) -> [AXUIElement] {
        (attribute(kAXChildrenAttribute, of: element) as? [AXUIElement]) ?? []
    }

    private func frame(of element: AXUIElement) -> CGRect? {
        guard let positionValue = attribute(kAXPositionAttribute, of: element),
              let sizeValue = attribute(kAXSizeAttribute, of: element),
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        // Accessibility's frames are already top-left global coordinates,
        // the same space the click is posted in.
        return CGRect(origin: position, size: size)
    }

    private static let nodeFactAttributeNames = [
        kAXRoleAttribute, "AXDOMIdentifier", kAXTitleAttribute, kAXDescriptionAttribute,
    ] as CFArray

    /// Role, DOM id and name in one call per element (four separate calls
    /// made the search of a long page too slow for its wait).
    private func nodeFacts(of element: AXUIElement) -> AccessibilityElementMatching.NodeFacts {
        var attributeValuesReference: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, Self.nodeFactAttributeNames, [], &attributeValuesReference) == .success,
              let attributeValues = attributeValuesReference as? [Any], attributeValues.count == 4 else {
            return AccessibilityElementMatching.NodeFacts()
        }
        // A missing attribute comes back as an AXValue error, which isn't a String.
        let titleText = (attributeValues[2] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (attributeValues[3] as? String)
        return AccessibilityElementMatching.NodeFacts(
            role: attributeValues[0] as? String,
            domIdentifier: attributeValues[1] as? String,
            title: titleText
        )
    }

    /// The window showing the page: the app's main window (an open panel
    /// never becomes main), else its focused window.
    private func pageWindow(of applicationElement: AXUIElement) -> AXUIElement? {
        elementAttribute(kAXMainWindowAttribute, of: applicationElement)
            ?? elementAttribute(kAXFocusedWindowAttribute, of: applicationElement)
    }

    private func pageWebArea(of applicationElement: AXUIElement) -> AXUIElement? {
        guard let pageWindow = pageWindow(of: applicationElement) else { return nil }
        return AccessibilityElementMatching.firstNode(under: pageWindow, children: children(of:)) { element in
            attribute(kAXRoleAttribute, of: element) as? String == "AXWebArea"
        }
    }

    /// The open panel a page's button opened: a sheet, dialog or modal
    /// window of the app's other than the page's own.
    private func folderPicker(inApplication bundleIdentifier: String) -> AXUIElement? {
        guard let applicationElement = applicationElement(for: bundleIdentifier) else { return nil }
        let pageWindow = pageWindow(of: applicationElement)
        return folderPickerCandidates(of: applicationElement).first { candidateWindow in
            AccessibilityElementMatching.isFolderPickerWindow(windowFacts(of: candidateWindow, pageWindow: pageWindow))
        }
    }

    /// Where the picker can show up: the focused window, each window, and
    /// the sheets attached to them.
    private func folderPickerCandidates(of applicationElement: AXUIElement) -> [AXUIElement] {
        var candidateWindows: [AXUIElement] = []
        if let focusedWindow = elementAttribute(kAXFocusedWindowAttribute, of: applicationElement) {
            candidateWindows.append(focusedWindow)
        }
        for applicationWindow in (attribute(kAXWindowsAttribute, of: applicationElement) as? [AXUIElement]) ?? [] {
            candidateWindows.append(applicationWindow)
            candidateWindows += children(of: applicationWindow).filter { windowChild in
                attribute(kAXRoleAttribute, of: windowChild) as? String == "AXSheet"
            }
        }
        return candidateWindows
    }

    private func windowFacts(of windowElement: AXUIElement, pageWindow: AXUIElement?) -> AccessibilityElementMatching.WindowFacts {
        AccessibilityElementMatching.WindowFacts(
            role: attribute(kAXRoleAttribute, of: windowElement) as? String,
            subrole: attribute(kAXSubroleAttribute, of: windowElement) as? String,
            isModal: (attribute(kAXModalAttribute, of: windowElement) as? Bool) ?? false,
            hasDefaultButton: elementAttribute(kAXDefaultButtonAttribute, of: windowElement) != nil,
            isPageWindow: pageWindow.map { CFEqual($0, windowElement) } ?? false
        )
    }

    /// The focused text field, when it is the picker's Go to Folder field —
    /// never the address bar or a page field. The system-wide focus is asked
    /// first: it reaches into the open-panel service where macOS draws the
    /// panel, which the app's own focus may stop short of.
    private func goToFolderField(inApplication bundleIdentifier: String) -> AXUIElement? {
        guard let applicationElement = applicationElement(for: bundleIdentifier),
              let folderPicker = folderPicker(inApplication: bundleIdentifier) else { return nil }
        let focusedElementCandidates = [
            elementAttribute(kAXFocusedUIElementAttribute, of: systemWideElement()),
            elementAttribute(kAXFocusedUIElementAttribute, of: applicationElement),
        ].compactMap { $0 }
        return focusedElementCandidates.first { focusedElement in
            isGoToFolderField(focusedElement, folderPicker: folderPicker, applicationProcessIdentifier: processIdentifier(of: applicationElement))
        }
    }

    private func isGoToFolderField(_ focusedElement: AXUIElement, folderPicker: AXUIElement, applicationProcessIdentifier: pid_t) -> Bool {
        guard let focusedRole = attribute(kAXRoleAttribute, of: focusedElement) as? String,
              ["AXTextField", "AXComboBox"].contains(focusedRole),
              // The open panel's own search field isn't Go to Folder.
              attribute(kAXSubroleAttribute, of: focusedElement) as? String != "AXSearchField" else { return false }
        // Only the app's own field or one in the open-panel service.
        let focusedProcessIdentifier = processIdentifier(of: focusedElement)
        let isInOpenPanelService = focusedProcessIdentifier != applicationProcessIdentifier
            && Self.isOpenPanelServiceProcess(focusedProcessIdentifier)
        guard focusedProcessIdentifier == applicationProcessIdentifier || isInOpenPanelService else { return false }

        var ancestorElement = elementAttribute(kAXParentAttribute, of: focusedElement)
        var levelsClimbed = 0
        while let currentAncestor = ancestorElement, levelsClimbed < 20 {
            if CFEqual(currentAncestor, folderPicker) { return true }
            let ancestorRole = attribute(kAXRoleAttribute, of: currentAncestor) as? String
            if ancestorRole == "AXWebArea" { return false }
            if ancestorRole == "AXSheet" || ancestorRole == "AXPopover"
                || attribute(kAXSubroleAttribute, of: currentAncestor) as? String == "AXDialog" {
                return true
            }
            ancestorElement = elementAttribute(kAXParentAttribute, of: currentAncestor)
            levelsClimbed += 1
        }
        // Everything the open-panel service shows is the panel, and the
        // picker is open (checked above).
        return isInOpenPanelService
    }

    private func systemWideElement() -> AXUIElement {
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, Self.messagingTimeoutInSeconds)
        return systemWideElement
    }

    private func processIdentifier(of element: AXUIElement) -> pid_t {
        var elementProcessIdentifier: pid_t = 0
        AXUIElementGetPid(element, &elementProcessIdentifier)
        return elementProcessIdentifier
    }

    /// macOS's open and save panel service (AppKit's
    /// com.apple.appkit.xpc.openAndSavePanelService), which draws the
    /// panel's contents for the app.
    private static func isOpenPanelServiceProcess(_ processIdentifier: pid_t) -> Bool {
        guard processIdentifier > 0 else { return false }
        var executablePathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(processIdentifier, &executablePathBuffer, UInt32(executablePathBuffer.count)) > 0 else { return false }
        return String(cString: executablePathBuffer).contains("com.apple.appkit.xpc.openAndSavePanelService")
    }
}
