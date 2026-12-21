//
//  KitScreenActionExecutor.swift
//  elfhub
//
//  Performs the steps a screen command's run.sh asks for (`elfhub act …`,
//  through KitActServer). Kit commands run without the per-request consent
//  gate — the user's press, or an Elf choosing a command from its kits, is
//  the request — so the hard lines are kept here, before every step:
//    - the run hasn't been stopped, hasn't ended and is within its time —
//      asked again right before the action and before every typed character;
//    - elfhub has Accessibility, and the screen isn't locked or asleep;
//    - the app is not on the private apps list; every page the element or
//      the keyboard focus is in (a frame and each page around it, a side
//      panel), and the tab's own page, is not a private website and, in a
//      browser, is a page that can be told;
//    - a click, key or text goes only to the app in front;
//    - the app's level (Settings › Privacy and permissions, AppAccessLevels):
//      a step beyond it is refused, as a screen agent's step would be;
//    - text is never typed, and keys never pressed, into a password field;
//      under Secure Event Input text is never typed and only a ⌘ or ⌃
//      shortcut is pressed, never paste (⌘V).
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
    /// Its title, for the session-leaving check (a menu item's "Shut Down…").
    var title: String? = nil
    var isInsideWebContent: Bool
    /// Every page the element is in (the web area among its own parents,
    /// then each page around it): the private-website line is checked
    /// against each, whichever page the window shows first.
    var pages = KitPageChain.none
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
    /// Whether the app is a web browser: it always shows a page, so a page
    /// whose address can't be read may be a private website.
    func isWebBrowser(_ bundleIdentifier: String) -> Bool

    func openAddress(_ address: String, inApplication bundleIdentifier: String) async -> Bool
    /// Opens the app (or brings it to the front when it's running).
    func openApplication(_ bundleIdentifier: String) async -> Bool
    /// The address of the tab's own page (the main window's first web
    /// area); nil when there's none or its address can't be read.
    func pageAddress(inApplication bundleIdentifier: String) -> String?
    /// Every page the keyboard focus is in, where keys and text land; none
    /// when it's in no page (the address bar, a sheet such as the folder
    /// picker, nowhere).
    func pagesOfTheKeyboardFocus(inApplication bundleIdentifier: String) -> KitPageChain
    /// Every page what's at a point on screen is in (a drag's drop point);
    /// none when nothing of the app's page is there.
    func pagesAtScreenPoint(_ screenPoint: CGPoint, inApplication bundleIdentifier: String) -> KitPageChain
    func findElement(_ locator: KitElementLocator, inApplication bundleIdentifier: String) -> KitFoundElement?
    func isNamedElementShown(_ namedElement: KitNamedElement, inApplication bundleIdentifier: String) -> Bool
    func scrollIntoView(_ element: KitFoundElement) async

    func pointerLocation() -> CGPoint?
    func clickWithPointer(at point: CGPoint) async
    /// A double, triple or right click, or one with keys held.
    func clickWithPointer(at point: CGPoint, style: KitClickStyle) async
    func movePointer(to point: CGPoint) async
    func dragWithPointer(from startPoint: CGPoint, to endPoint: CGPoint) async
    /// AXPress on a native control; false when it couldn't (nothing done).
    func pressWithAccessibility(_ element: KitFoundElement) -> Bool
    func postKeyCombo(_ comboString: String) async -> Bool
    func typeText(_ text: String, shouldContinue: () -> Bool) async -> Bool

    func isBrowserExtensionConnected(fromApplication bundleIdentifier: String) -> Bool
    /// Whether the extension in that browser may run page commands ("Allow
    /// User Scripts"), as it answers a ping now.
    func areBrowserExtensionUserScriptsAllowed(fromApplication bundleIdentifier: String) async -> Bool
    func pause(seconds: Double) async
    /// The level the user set for the app (full unless they lowered it).
    func accessLevel(ofApplication bundleIdentifier: String) -> AppAccessLevel
    /// The app's name, for a level refusal.
    func applicationName(ofApplication bundleIdentifier: String) -> String
    /// Waits up to half a second until the user holds no modifier key;
    /// false when one still is, and the step then posts nothing.
    func waitUntilNoModifierKeyIsHeld() async -> Bool
    /// The menu item at `path` in the app's menu bar as consent judges it
    /// (its title, its shortcut, whether it's in the Apple menu); nil when
    /// the path doesn't end at an item that can be chosen (missing, greyed
    /// out, a submenu) or the app isn't the one in front.
    func menuItemFacts(path: [String], inApplication bundleIdentifier: String) async -> AccessibilityElementFacts?
    /// Chooses the item with Accessibility (no pointer, no keys); false
    /// when it couldn't (nothing done).
    func chooseMenuItem(path: [String], inApplication bundleIdentifier: String) async -> Bool
}

extension KitScreenControlling {
    func applicationName(ofApplication bundleIdentifier: String) -> String {
        ScreenCapturePrivacyBlocklist.displayName(forBundleIdentifier: bundleIdentifier)
    }

    /// Fakes hold no modifier key unless they say so.
    func waitUntilNoModifierKeyIsHeld() async -> Bool { true }
}

// MARK: - The executor

@MainActor
final class KitScreenActionExecutor {
    let controller: KitScreenControlling
    let pollIntervalInSeconds: Double
    /// A modifier key stayed down through the step's half-second wait.
    static let modifierKeysHeldRefusal = "a modifier key (⌘, ⌃, ⌥, ⇧ or fn) was held down, so nothing was pressed: try again once it's up."
    /// Why a kit that is neither built-in nor official may not log out,
    /// lock the screen, shut down, restart or sleep the Mac.
    static let thirdPartyKitLeavesTheSessionRefusal = "only elfhub's built-in and official kits may log out, lock the screen, shut down, restart or sleep the Mac; this kit can't."

    /// ⇧⌘Q and ⌥⇧⌘Q (log out), ⌃⌘Q (lock), the Apple menu's Shut Down,
    /// Restart and Sleep, and their menu items and dialog buttons.
    static let systemCommandsOnlyTrustedKitsMayUse: Set<SystemCommand> = [.logOut, .lockScreen, .shutDown, .restart, .sleep]

    /// Whether clicking a control with this role and title logs out,
    /// locks, shuts down or restarts. A kit's click doesn't say which menu
    /// an item is in, so any menu item named Shut Down or Restart counts.
    static func leavesTheSession(role: String?, title: String?, inApplication bundleIdentifier: String) -> Bool {
        guard let title else { return false }
        var facts = AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: nil,
            role: role,
            subrole: nil,
            title: title,
            isSecureTextField: false,
            isDefaultButton: false,
            owningApplicationBundleIdentifier: bundleIdentifier
        )
        facts.isInTheAppleMenu = true
        guard let systemCommand = ConsentPolicy.systemCommand(of: .pressElement(identifier: "", title: title), targetElementFacts: facts) else {
            return false
        }
        return systemCommandsOnlyTrustedKitsMayUse.contains(systemCommand)
    }

    /// Whether choosing the menu item at `path` logs out, locks, shuts down
    /// or restarts: by its shortcut (⇧⌘Q, ⌃⌘Q…) when it has one, and by its
    /// title in English, German, Spanish or Hindi in any menu, as written in
    /// the script and as the menu bar reads it (a kit names a menu by its
    /// title, so Shut Down outside the Apple menu counts too).
    static func menuItemLeavesTheSession(path: [String], chosenItemFacts: AccessibilityElementFacts?, inApplication bundleIdentifier: String) -> Bool {
        if let systemCommand = ConsentPolicy.systemCommand(of: .chooseMenuItem(path: path), chosenMenuItemFacts: chosenItemFacts),
           systemCommandsOnlyTrustedKitsMayUse.contains(systemCommand) {
            return true
        }
        return [path.last, chosenItemFacts?.title].contains { itemTitle in
            leavesTheSession(role: ConsentPolicy.menuItemRole, title: itemTitle, inApplication: bundleIdentifier)
        }
    }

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
        if response.ok, Self.isActingStep(request.step) {
            session.performedActingStepCount += 1
        }
        if !response.ok {
            session.lastStepFailure = response.error
        }
        return response
    }

    /// Whether a step changes something on screen, as opposed to waiting,
    /// reading, checking or reporting progress. A repair counts these: steps
    /// done by hand after some of a script's own are only the rest of its job.
    /// Not open-app: it brings an app forward as it was, and the
    /// writer puts it back for the apps the hand steps act in.
    private static func isActingStep(_ step: KitActStep) -> Bool {
        switch step {
        case .openURL, .click, .hover, .drag, .keys, .type, .menu:
            return true
        case .openApp, .wait, .state, .check, .progress:
            return false
        }
    }

    private func performStep(_ request: KitActRequest, in session: KitActSession) async -> KitActResponse {
        if let stoppedReason = session.reasonItCantGoOn() {
            return .failure(stoppedReason)
        }
        if let levelRefusal = appAccessLevelRefusal(for: request) {
            return .failure(levelRefusal)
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
        case .hover:
            return await hover(request, in: session)
        case .drag:
            return await drag(request, in: session)
        case .keys:
            return await pressKeys(request, in: session)
        case .type:
            return await type(request, in: session)
        case .menu:
            return await chooseMenuItem(request, in: session)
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
        if let refusal = Self.openAddressRefusal(address) { return .failure(refusal) }
        if let addressHost = URL(string: address)?.host, controller.isPrivateWebsite(host: addressHost) {
            return .failure(Self.privateWebsiteRefusal)
        }
        guard await controller.openAddress(address, inApplication: applicationBundleIdentifier) else {
            return .failure("couldn't open \(address) in \(applicationBundleIdentifier).")
        }
        session.recordActed(inApplication: applicationBundleIdentifier)
        return .success
    }

    /// The browser's own pages the built-in Chrome kit opens (its extensions
    /// page and elfhub's extension's details), matched whole: no other
    /// browser-internal page is ever opened by a kit.
    static let builtInKitBrowserPageAddresses: Set<String> = ["chrome://extensions", KitPageCodeRules.extensionDetailsAddress]

    /// Why open-url won't open `address`, or nil when it may: only a web
    /// address (http or https) that isn't on this Mac or its network, the
    /// same line page commands keep, or one of the built-in kit's pages.
    /// file: and every other scheme are refused, so no kit or input the
    /// model chose can open the user's files or router.
    static func openAddressRefusal(_ address: String) -> String? {
        if builtInKitBrowserPageAddresses.contains(address) { return nil }
        guard let addressURL = URL(string: address),
              let addressScheme = addressURL.scheme?.lowercased(), addressScheme == "http" || addressScheme == "https" else {
            return "open-url opens only web addresses (http or https), not \(address)."
        }
        guard let addressHost = addressURL.host, !addressHost.isEmpty else {
            return "open-url needs a web address with a site in it, not \(address)."
        }
        if KitPageCodeRules.isOnThisMacOrItsNetwork(host: addressHost) {
            return KitPageCodeRules.privateNetworkRefusal(host: addressHost)
        }
        return nil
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
        if let refusal = await refusalBeforeActing(in: applicationBundleIdentifier, session: session) { return .failure(refusal) }
        let clickStyle = request.clickStyle ?? .single
        guard let firstFoundElement = controller.findElement(locator, inApplication: applicationBundleIdentifier),
              firstFoundElement.isVisible || firstFoundElement.isInsideWebContent else {
            return .failure("couldn't find \(Self.description(of: locator)).")
        }
        if let refusal = refusal(forPages: firstFoundElement.pages, in: applicationBundleIdentifier) { return .failure(refusal) }
        if !session.kitMayLeaveTheSession,
           Self.leavesTheSession(role: firstFoundElement.role ?? locator.role ?? ConsentPolicy.menuItemRole, title: firstFoundElement.title ?? locator.title, inApplication: applicationBundleIdentifier) {
            return .failure(Self.thirdPartyKitLeavesTheSessionRefusal)
        }
        // Only a plain click on a native control may be AXPress; anything
        // else (and anything on a page) is the real pointer.
        if clickStyle.isSingle, !firstFoundElement.isInsideWebContent, controller.pressWithAccessibility(firstFoundElement) {
            session.recordActed(inApplication: applicationBundleIdentifier)
            return .success
        }
        let foundElement: KitFoundElement
        switch await elementReadyForThePointer(locator, inApplication: applicationBundleIdentifier, alreadyFound: firstFoundElement) {
        case let .success(readyElement): foundElement = readyElement
        case let .failure(notReady): return .failure(notReady.reason)
        }
        if let refusal = await refusalBeforeActing(in: applicationBundleIdentifier, session: session) { return .failure(refusal) }
        session.rememberPointerBeforeFirstClick(controller.pointerLocation())
        let clickPoint = CGPoint(x: foundElement.frame.midX, y: foundElement.frame.midY)
        if clickStyle.isSingle {
            await controller.clickWithPointer(at: clickPoint)
        } else {
            await controller.clickWithPointer(at: clickPoint, style: clickStyle)
        }
        session.recordActed(inApplication: applicationBundleIdentifier)
        return .success
    }

    private func hover(_ request: KitActRequest, in session: KitActSession) async -> KitActResponse {
        guard let applicationBundleIdentifier = request.applicationBundleIdentifier, let locator = request.locator else {
            return .failure("hover needs --app and an element.")
        }
        if let refusal = await refusalBeforeActing(in: applicationBundleIdentifier, session: session) { return .failure(refusal) }
        let foundElement: KitFoundElement
        switch await elementReadyForThePointer(locator, inApplication: applicationBundleIdentifier) {
        case let .success(readyElement): foundElement = readyElement
        case let .failure(notReady): return .failure(notReady.reason)
        }
        if let refusal = await refusalBeforeActing(in: applicationBundleIdentifier, session: session) { return .failure(refusal) }
        session.rememberPointerBeforeFirstClick(controller.pointerLocation())
        await controller.movePointer(to: CGPoint(x: foundElement.frame.midX, y: foundElement.frame.midY))
        session.recordActed(inApplication: applicationBundleIdentifier)
        return .success
    }

    /// Drags from an element to another (`dropLocator`), or by an offset
    /// from where it started (a slider, a window edge).
    private func drag(_ request: KitActRequest, in session: KitActSession) async -> KitActResponse {
        guard let applicationBundleIdentifier = request.applicationBundleIdentifier, let locator = request.locator else {
            return .failure("drag needs --app and an element.")
        }
        if let refusal = await refusalBeforeActing(in: applicationBundleIdentifier, session: session) { return .failure(refusal) }
        let startElement: KitFoundElement
        switch await elementReadyForThePointer(locator, inApplication: applicationBundleIdentifier) {
        case let .success(readyElement): startElement = readyElement
        case let .failure(notReady): return .failure(notReady.reason)
        }
        let startPoint = CGPoint(x: startElement.frame.midX, y: startElement.frame.midY)
        let endPoint: CGPoint
        if let dropLocator = request.dropLocator {
            guard let dropElement = controller.findElement(dropLocator, inApplication: applicationBundleIdentifier),
                  dropElement.isVisible else {
                return .failure("couldn't find \(Self.description(of: dropLocator)) to drop onto.")
            }
            if let refusal = refusal(forPages: dropElement.pages, in: applicationBundleIdentifier) { return .failure(refusal) }
            endPoint = CGPoint(x: dropElement.frame.midX, y: dropElement.frame.midY)
        } else if let dragOffsetX = request.dragOffsetX, let dragOffsetY = request.dragOffsetY {
            endPoint = CGPoint(x: startPoint.x + dragOffsetX, y: startPoint.y + dragOffsetY)
            // The drop lands on whatever is there, so its pages are judged as an element's are.
            let dropPointPages = controller.pagesAtScreenPoint(endPoint, inApplication: applicationBundleIdentifier)
            if let refusal = refusal(forPages: dropPointPages, in: applicationBundleIdentifier) { return .failure(refusal) }
        } else {
            return .failure("drag needs where to let go.")
        }
        if let refusal = await refusalBeforeActing(in: applicationBundleIdentifier, session: session) { return .failure(refusal) }
        session.rememberPointerBeforeFirstClick(controller.pointerLocation())
        await controller.dragWithPointer(from: startPoint, to: endPoint)
        session.recordActed(inApplication: applicationBundleIdentifier)
        return .success
    }

    private struct ElementNotReady: Error {
        let reason: String
    }

    /// The element, found, in view and on top at its centre, and its pages
    /// past the private-website line, for a pointer action. A page element
    /// scrolled out of view, or under a sticky header, is brought into view
    /// once and checked again.
    private func elementReadyForThePointer(
        _ locator: KitElementLocator,
        inApplication applicationBundleIdentifier: String,
        alreadyFound alreadyFoundElement: KitFoundElement? = nil
    ) async -> Result<KitFoundElement, ElementNotReady> {
        guard let foundElement = alreadyFoundElement ?? controller.findElement(locator, inApplication: applicationBundleIdentifier),
              foundElement.isVisible || foundElement.isInsideWebContent else {
            return .failure(ElementNotReady(reason: "couldn't find \(Self.description(of: locator))."))
        }
        if let refusal = refusal(forPages: foundElement.pages, in: applicationBundleIdentifier) {
            return .failure(ElementNotReady(reason: refusal))
        }
        if foundElement.isVisible && foundElement.isOnTopAtItsCentre {
            return .success(foundElement)
        }
        guard foundElement.isInsideWebContent else {
            return .failure(ElementNotReady(reason: "\(Self.description(of: locator)) is covered."))
        }
        await controller.scrollIntoView(foundElement)
        await controller.pause(seconds: Self.scrollSettleSeconds)
        guard let elementAfterScrolling = controller.findElement(locator, inApplication: applicationBundleIdentifier),
              elementAfterScrolling.isVisible, elementAfterScrolling.isOnTopAtItsCentre else {
            return .failure(ElementNotReady(reason: "\(Self.description(of: locator)) is covered or off screen."))
        }
        // Its pages are read again with it: the tab may have gone on to another site while the page settled.
        if let refusal = refusal(forPages: elementAfterScrolling.pages, in: applicationBundleIdentifier) {
            return .failure(ElementNotReady(reason: refusal))
        }
        return .success(elementAfterScrolling)
    }

    private func pressKeys(_ request: KitActRequest, in session: KitActSession) async -> KitActResponse {
        guard let applicationBundleIdentifier = request.applicationBundleIdentifier, let comboString = request.text else {
            return .failure("keys needs --app and a combo.")
        }
        if let refusal = await refusalBeforeActing(in: applicationBundleIdentifier, session: session) { return .failure(refusal) }
        if !session.kitMayLeaveTheSession,
           let systemCommand = ConsentPolicy.systemCommand(of: .key(comboString: comboString)),
           Self.systemCommandsOnlyTrustedKitsMayUse.contains(systemCommand) {
            return .failure(Self.thirdPartyKitLeavesTheSessionRefusal)
        }
        // Keys are text as much as `type` is: in a password field every combo is refused; under Secure Event Input
        // only a ⌘ or ⌃ shortcut goes through, since a letter, digit or Return would be text into the secure input,
        // and ⌘V is refused too because it pastes the clipboard there (Accessibility may not report the field).
        let isFocusedFieldSecure = await controller.isFocusedElementSecureTextField()
        let isSecureEventInputActive = controller.isSecureEventInputActive()
        if isFocusedFieldSecure
            || (isSecureEventInputActive
                && (!Self.keyComboHoldsCommandOrControl(comboString) || Self.keyComboPastes(comboString))) {
            return .failure(Self.passwordFieldKeysRefusal)
        }
        // The focused-field lookup waits on Accessibility, so Stop, the run's end, a locked screen, another app in
        // front or a private website may have come meanwhile: every hard line is asked again right before the key.
        if let refusal = await refusalBeforeActing(in: applicationBundleIdentifier, session: session) { return .failure(refusal) }
        guard await controller.postKeyCombo(comboString) else {
            return .failure("\"\(comboString)\" isn't a key combination elfhub knows.")
        }
        session.recordActed(inApplication: applicationBundleIdentifier)
        return .success
    }

    /// Whether a combo holds ⌘ or ⌃, so it is a shortcut and not text. A combo elfhub can't resolve counts as no.
    static func keyComboHoldsCommandOrControl(_ comboString: String) -> Bool {
        guard let resolvedKeyCombo = ScreenActionSynthesizer.resolveKeyCombo(from: comboString) else { return false }
        return !resolvedKeyCombo.modifiers.isDisjoint(with: [.maskCommand, .maskControl])
    }

    /// Whether a combo is paste (V with ⌘, whatever else is held). Decided with the same resolver as every combo,
    /// so modifier aliases ("command", "opt") and the keyboard layout are handled the same way.
    static func keyComboPastes(_ comboString: String) -> Bool {
        guard let resolvedKeyCombo = ScreenActionSynthesizer.resolveKeyCombo(from: comboString),
              let resolvedVKey = ScreenActionSynthesizer.resolveKeyCombo(from: "v") else { return false }
        return resolvedKeyCombo.keyCode == resolvedVKey.keyCode && resolvedKeyCombo.modifiers.contains(.maskCommand)
    }

    private func type(_ request: KitActRequest, in session: KitActSession) async -> KitActResponse {
        guard let applicationBundleIdentifier = request.applicationBundleIdentifier, let text = request.text else {
            return .failure("type needs --app and the text.")
        }
        if let refusal = await refusalBeforeActing(in: applicationBundleIdentifier, session: session) { return .failure(refusal) }
        let isFocusedFieldSecure = await controller.isFocusedElementSecureTextField()
        if controller.isSecureEventInputActive() || isFocusedFieldSecure {
            return .failure(Self.passwordFieldTypingRefusal)
        }
        let typedAllOfIt = await controller.typeText(text, shouldContinue: {
            self.reasonTypingMustStop(in: applicationBundleIdentifier, session: session) == nil
        })
        guard typedAllOfIt else {
            // Cut short: the reason it was cut, not a vague failure.
            return .failure(reasonTypingMustStop(in: applicationBundleIdentifier, session: session) ?? "couldn't type the text.")
        }
        session.recordActed(inApplication: applicationBundleIdentifier)
        return .success
    }

    /// An app's menu command by its path, with the hard lines of a key step:
    /// the app in front, not a private app or website, never a paste into a
    /// password field or under Secure Event Input, and for a kit that is
    /// neither built-in nor official never logging out, locking, shutting
    /// down or restarting. In a browser, menus that open sites (History,
    /// Bookmarks, reopening a closed tab) aren't used.
    private func chooseMenuItem(_ request: KitActRequest, in session: KitActSession) async -> KitActResponse {
        guard let applicationBundleIdentifier = request.applicationBundleIdentifier, let menuPath = request.menuPath else {
            return .failure("menu needs --app and the menu's path.")
        }
        if let refusal = await refusalBeforeActing(in: applicationBundleIdentifier, session: session) { return .failure(refusal) }
        let pathText = menuPath.joined(separator: " › ")
        if MenuBarPathResolver.browserMenuRefusal(for: menuPath, isBrowser: controller.isWebBrowser(applicationBundleIdentifier)) != nil {
            return .failure("in a browser, menus that open websites (History, Bookmarks, reopening a closed tab) aren't used: open-url opens an address.")
        }
        guard let chosenItemFacts = await controller.menuItemFacts(path: menuPath, inApplication: applicationBundleIdentifier) else {
            return .failure("there's no \(pathText) to choose in \(applicationBundleIdentifier)'s menus (it may be greyed out).")
        }
        if !session.kitMayLeaveTheSession,
           Self.menuItemLeavesTheSession(path: menuPath, chosenItemFacts: chosenItemFacts, inApplication: applicationBundleIdentifier) {
            return .failure(Self.thirdPartyKitLeavesTheSessionRefusal)
        }
        // A paste is text as much as ⌘V is: never into a password field or under Secure Event Input.
        if ComputerUseClipboardRules.isPaste(.chooseMenuItem(path: menuPath)) {
            let isFocusedFieldSecure = await controller.isFocusedElementSecureTextField()
            if isFocusedFieldSecure || controller.isSecureEventInputActive() {
                return .failure(Self.passwordFieldKeysRefusal)
            }
        }
        // The menu was read off the main thread: every hard line is asked again right before the item is chosen.
        if let refusal = await refusalBeforeActing(in: applicationBundleIdentifier, session: session) { return .failure(refusal) }
        guard await controller.chooseMenuItem(path: menuPath, inApplication: applicationBundleIdentifier) else {
            return .failure("couldn't choose \(pathText) in \(applicationBundleIdentifier).")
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
        case .browserExtensionUserScripts:
            let waitLimitInSeconds = waitLimit(request, defaultInSeconds: KitActRequest.defaultWaitInSeconds, in: session)
            let allowedOutcome = await waitUntil(limitInSeconds: waitLimitInSeconds, in: session) {
                await self.controller.areBrowserExtensionUserScriptsAllowed(fromApplication: applicationBundleIdentifier)
            }
            switch allowedOutcome {
            case .conditionMet: return .success
            case let .interrupted(reason): return .failure(reason)
            case .timedOut: return .failure("elfhub's extension in \(applicationBundleIdentifier) may not run page commands (Allow User Scripts is off, or it isn't connected).")
            }
        }
    }

    // MARK: Checks

    /// A step beyond its app's level (look only: reading and opening the app;
    /// click: plain clicks, hovers and opening an address too).
    private func appAccessLevelRefusal(for request: KitActRequest) -> String? {
        guard let applicationBundleIdentifier = request.applicationBundleIdentifier else { return nil }
        let applicationLevel = controller.accessLevel(ofApplication: applicationBundleIdentifier)
        guard !applicationLevel.allows(atLeast: AppAccessLevelPolicy.minimumLevel(forKitRequest: request)) else { return nil }
        return AppAccessLevelPolicy.refusalText(
            applicationName: controller.applicationName(ofApplication: applicationBundleIdentifier),
            level: applicationLevel
        )
    }

    // The refusals a repair reads as the Mac's state rather than the
    // script's fault (`KitCommandSaver.isFailureOfTheMacsState`), named
    // once so the two can't drift apart.

    /// How a refusal of a step elfhub leaves to the user ends: a private app
    /// or website, a page that can't be told.
    static let usersStepEnding = ": that's the user's step."
    static let privateWebsiteRefusal = "this website is on the private list" + usersStepEnding
    static let passwordFieldTypingRefusal = "that's a password field: typing there is the user's step."
    static let passwordFieldKeysRefusal = "that's a password field: pressing keys there is the user's step."
    static let screenUnavailableRefusal = "the screen is locked or asleep."
    static let notInFrontEnding = " isn't in front any more."

    static func unknownPageRefusal(in applicationBundleIdentifier: String) -> String {
        "couldn't tell which page is showing in \(applicationBundleIdentifier)" + usersStepEnding
    }

    static func notInFrontRefusal(_ applicationBundleIdentifier: String) -> String {
        applicationBundleIdentifier + notInFrontEnding
    }

    /// Before a step that only reads: Accessibility, an unlocked screen and
    /// an app that isn't private.
    private func refusalBeforeReading(in applicationBundleIdentifier: String) -> String? {
        guard controller.hasAccessibilityPermission() else {
            return "elfhub needs Accessibility (System Settings › Privacy & Security › Accessibility)."
        }
        if controller.isScreenUnavailable() {
            return Self.screenUnavailableRefusal
        }
        if controller.isApplicationPrivacyBlocked(applicationBundleIdentifier) {
            return "\(applicationBundleIdentifier) is on the private apps list" + Self.usersStepEnding
        }
        return nil
    }

    /// Before a click, key or text: the run still going (asked again here,
    /// right before the action, since Stop or the run's end can land while
    /// a page settles), what reading needs, the app in front, and pages past
    /// the private-website line: the tab's own page and every page the
    /// keyboard focus is in.
    private func refusalBeforeActing(in applicationBundleIdentifier: String, session: KitActSession) async -> String? {
        if let stoppedReason = session.reasonItCantGoOn() {
            return stoppedReason
        }
        // A modifier key the user holds would ride along on the click or the
        // keys: the step waits for it (half a second at most), then posts
        // nothing. The other lines are read after the wait.
        guard await controller.waitUntilNoModifierKeyIsHeld() else {
            return Self.modifierKeysHeldRefusal
        }
        if let stoppedReason = session.reasonItCantGoOn() {
            return stoppedReason
        }
        if let readingRefusal = refusalBeforeReading(in: applicationBundleIdentifier) {
            return readingRefusal
        }
        guard controller.frontmostApplicationBundleIdentifier() == applicationBundleIdentifier else {
            return Self.notInFrontRefusal(applicationBundleIdentifier)
        }
        // The tab's own page as before, with every page the focus is in (a frame of it, a side panel, and each page
        // around that): the focus's pages are added to the tab's, never put in its place.
        let tabPageAddress = controller.pageAddress(inApplication: applicationBundleIdentifier)
        let focusPages = controller.pagesOfTheKeyboardFocus(inApplication: applicationBundleIdentifier)
        let pagesActedIn = KitPageChain(
            readableAddresses: focusPages.readableAddresses + (tabPageAddress.map { [$0] } ?? []),
            includesAPageThatCantBeTold: focusPages.includesAPageThatCantBeTold || tabPageAddress == nil
        )
        return refusal(forPages: pagesActedIn, in: applicationBundleIdentifier)
    }

    /// The private-website line on a step's pages: none may be a private
    /// website, and in a browser each must be a page that can be told. A
    /// browser always shows a page, so one whose address can't be read
    /// (its tree not built yet, a frame with no address) could be a private
    /// website: fail closed. An app that isn't a browser has no page to tell.
    private func refusal(forPages pages: KitPageChain, in applicationBundleIdentifier: String) -> String? {
        let isAnyPagePrivate = pages.readableAddresses.contains { pageAddress in
            BrowserPageMapBuilder.pageHost(fromWebAreaAddress: pageAddress).map { controller.isPrivateWebsite(host: $0) } ?? false
        }
        if isAnyPagePrivate {
            return Self.privateWebsiteRefusal
        }
        if pages.includesAPageThatCantBeTold, controller.isWebBrowser(applicationBundleIdentifier) {
            return Self.unknownPageRefusal(in: applicationBundleIdentifier)
        }
        return nil
    }

    /// Asked before every typed character, so typing ends within one when
    /// the run is stopped, ends or runs out of time, the screen locks, the
    /// app leaves the front or Secure Event Input comes on mid-string.
    /// Synchronous, as the synthesizer asks between characters.
    private func reasonTypingMustStop(in applicationBundleIdentifier: String, session: KitActSession) -> String? {
        if let stoppedReason = session.reasonItCantGoOn() {
            return stoppedReason
        }
        if controller.isScreenUnavailable() {
            return Self.screenUnavailableRefusal
        }
        guard controller.frontmostApplicationBundleIdentifier() == applicationBundleIdentifier else {
            return Self.notInFrontRefusal(applicationBundleIdentifier)
        }
        if controller.isSecureEventInputActive() {
            return Self.passwordFieldTypingRefusal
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
    private func waitUntil(limitInSeconds: Double, in session: KitActSession, condition: () async -> Bool) async -> WaitOutcome {
        var secondsWaited = 0.0
        while true {
            if let stoppedReason = session.reasonItCantGoOn() { return .interrupted(stoppedReason) }
            if controller.isScreenUnavailable() { return .interrupted(Self.screenUnavailableRefusal) }
            if await condition() { return .conditionMet }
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
        if let windowPoint = locator.windowPoint {
            let roleText = locator.role.map { $0.hasPrefix("AX") ? String($0.dropFirst(2)).lowercased() : $0 } ?? "element"
            return "the \(roleText) at \(Int(windowPoint.x)),\(Int(windowPoint.y)) in its window"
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
    /// The user's app levels.
    private let appAccessLevelStore: AppAccessLevelStore

    func accessLevel(ofApplication bundleIdentifier: String) -> AppAccessLevel {
        appAccessLevelStore.level(forBundleIdentifier: bundleIdentifier)
    }

    private let browserExtensionBridge: BrowserExtensionBridge
    private let wakeGuard: ComputerUseWakeGuarding
    /// A little longer than the locator's: a page's tree is built on demand
    /// the first time it's asked for.
    private static let messagingTimeoutInSeconds: Float = 0.5

    init(
        browserExtensionBridge: BrowserExtensionBridge = .shared,
        wakeGuard: ComputerUseWakeGuarding = ComputerUseWakeGuards.forThisProcess(),
        appAccessLevelStore: AppAccessLevelStore = .shared
    ) {
        self.appAccessLevelStore = appAccessLevelStore
        self.browserExtensionBridge = browserExtensionBridge
        self.wakeGuard = wakeGuard
    }

    func hasAccessibilityPermission() -> Bool { AXIsProcessTrusted() }

    /// Only the app in front's menu bar is read: the step's own app, which the executor checked is in front.
    private func frontmostMenuBarIsTheApplication(_ bundleIdentifier: String) -> Bool {
        guard let frontmostProcess = MenuBarCommandPerformer.frontmostMenuBarProcess() else { return false }
        return NSRunningApplication(processIdentifier: frontmostProcess.processIdentifier)?.bundleIdentifier == bundleIdentifier
    }

    func menuItemFacts(path: [String], inApplication bundleIdentifier: String) async -> AccessibilityElementFacts? {
        guard frontmostMenuBarIsTheApplication(bundleIdentifier) else { return nil }
        return await MenuBarCommandPerformer.chosenMenuItemFactsInFrontmostApplication(path: path)
    }

    func chooseMenuItem(path: [String], inApplication bundleIdentifier: String) async -> Bool {
        guard frontmostMenuBarIsTheApplication(bundleIdentifier) else { return false }
        return await MenuBarCommandPerformer.chooseInFrontmostApplication(path: path)
    }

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

    func isWebBrowser(_ bundleIdentifier: String) -> Bool { AccessibilityElementLocator.isBrowser(bundleIdentifier: bundleIdentifier) }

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
        return AccessibilityElementMatching.readablePageAddress(fromAccessibilityValue: attribute("AXURL", of: webArea))
    }

    func pagesOfTheKeyboardFocus(inApplication bundleIdentifier: String) -> KitPageChain {
        guard let applicationElement = applicationElement(for: bundleIdentifier),
              let focusedElement = elementAttribute(kAXFocusedUIElementAttribute, of: applicationElement) else { return .none }
        return pages(of: focusedElement)
    }

    /// Hit-tested as `elementAtWindowPoint` does: the app's own element at
    /// the point.
    func pagesAtScreenPoint(_ screenPoint: CGPoint, inApplication bundleIdentifier: String) -> KitPageChain {
        guard let applicationElement = applicationElement(for: bundleIdentifier) else { return .none }
        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(applicationElement, Float(screenPoint.x), Float(screenPoint.y), &hitElement) == .success,
              let hitElement else { return .none }
        return pages(of: hitElement)
    }

    /// Looks in the page first (a browser's web area), then the whole
    /// front window, so a native app's controls are found too.
    func findElement(_ locator: KitElementLocator, inApplication bundleIdentifier: String) -> KitFoundElement? {
        guard locator.namedElement == nil,
              let applicationElement = applicationElement(for: bundleIdentifier) else { return nil }
        if let windowPoint = locator.windowPoint {
            return elementAtWindowPoint(windowPoint, expectedRole: locator.role, applicationElement: applicationElement)
        }
        if locator.domIdentifier == nil, let nearWindowPoint = locator.nearWindowPoint {
            return elementNearestWindowPoint(nearWindowPoint, locator: locator, applicationElement: applicationElement)
        }
        if let webArea = pageWebArea(of: applicationElement),
           let pageElement = AccessibilityElementMatching.find(locator, under: webArea, children: children(of:), facts: nodeFacts(of:)) {
            return foundElement(pageElement, foundUnderAWebArea: true, applicationElement: applicationElement)
        }
        guard let windowElement = pageWindow(of: applicationElement),
              let windowControl = AccessibilityElementMatching.find(locator, under: windowElement, children: children(of:), facts: nodeFacts(of:)) else {
            return nil
        }
        return foundElement(windowControl, foundUnderAWebArea: false, applicationElement: applicationElement)
    }

    /// Of the controls with the locator's role and name, the one nearest the
    /// recorded spot (points from the window's top-left), else none: the
    /// page first, then the window, as `findElement` does.
    private func elementNearestWindowPoint(_ nearWindowPoint: CGPoint, locator: KitElementLocator, applicationElement: AXUIElement) -> KitFoundElement? {
        guard let windowElement = pageWindow(of: applicationElement), let windowFrame = frame(of: windowElement) else { return nil }
        let screenPoint = CGPoint(x: windowFrame.minX + nearWindowPoint.x, y: windowFrame.minY + nearWindowPoint.y)
        let webArea = pageWebArea(of: applicationElement)
        // Like the plain search: the page first, then the whole window (the browser's own controls).
        let searchRoots: [(root: AXUIElement, isAWebArea: Bool)] = (webArea.map { [($0, true)] } ?? []) + [(windowElement, false)]
        for searchRoot in searchRoots {
            // Up to 256: a list of many rows with one button is what --near is for, and breadth first isn't screen order.
            let matchingControls = AccessibilityElementMatching.allNodes(under: searchRoot.root, children: children(of:), matches: {
                AccessibilityElementMatching.matchesRoleAndTitle(nodeFacts(of: $0), locator: locator)
            }, limit: 256)
            var visibleControls: [(control: AXUIElement, controlFrame: CGRect)] = []
            for control in matchingControls {
                if let controlFrame = frame(of: control), controlFrame.width > 1, controlFrame.height > 1 {
                    visibleControls.append((control, controlFrame))
                }
            }
            if let nearestIndex = AccessibilityElementMatching.indexOfFrame(nearest: screenPoint, among: visibleControls.map(\.controlFrame)) {
                return foundElement(
                    visibleControls[nearestIndex].control, foundUnderAWebArea: searchRoot.isAWebArea, applicationElement: applicationElement
                )
            }
        }
        return nil
    }

    /// What's at a spot in the app's window (points from its top-left):
    /// only inside the window, only the app's own element, and only of
    /// `expectedRole` when one is given. Always clicked with the pointer
    /// (it's reported as web content, so it's never pressed), and never
    /// scrolled (it's where it is); its pages are the web areas above it.
    private func elementAtWindowPoint(_ windowPoint: CGPoint, expectedRole: String?, applicationElement: AXUIElement) -> KitFoundElement? {
        guard let windowElement = pageWindow(of: applicationElement), let windowFrame = frame(of: windowElement) else { return nil }
        let screenPoint = CGPoint(x: windowFrame.minX + windowPoint.x, y: windowFrame.minY + windowPoint.y)
        guard windowFrame.contains(screenPoint) else { return nil }
        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(applicationElement, Float(screenPoint.x), Float(screenPoint.y), &hitElement) == .success,
              let hitElement else { return nil }
        let hitRole = attribute(kAXRoleAttribute, of: hitElement) as? String
        if let expectedRole, hitRole != expectedRole { return nil }
        return KitFoundElement(
            frame: CGRect(x: screenPoint.x - 1, y: screenPoint.y - 1, width: 2.5, height: 2.5),
            role: hitRole,
            isInsideWebContent: true,
            pages: pages(of: hitElement),
            isOnTopAtItsCentre: true,
            toggleState: nil,
            handle: hitElement
        )
    }

    /// Whether the element is web content, and its pages, come from the web
    /// areas among its own parents, not from which search found it: a
    /// control in a side panel or a second page, found by the window-wide
    /// search, is still web content (the pointer, never AXPress) and is
    /// checked against its own pages. One found under a web area stays web
    /// content even when its walk up is cut short.
    private func foundElement(_ element: AXUIElement, foundUnderAWebArea: Bool, applicationElement: AXUIElement) -> KitFoundElement {
        let elementFrame = frame(of: element) ?? .zero
        let walkedPages = pages(of: element)
        let elementPages = foundUnderAWebArea ? walkedPages.forAnElementFoundUnderAWebArea() : walkedPages
        return KitFoundElement(
            frame: elementFrame,
            role: attribute(kAXRoleAttribute, of: element) as? String,
            title: attribute(kAXTitleAttribute, of: element) as? String,
            isInsideWebContent: elementPages.isInsideWebContent,
            pages: elementPages,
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

    func clickWithPointer(at point: CGPoint, style: KitClickStyle) async {
        let pointerAction: () async -> Bool = {
            if style.usesRightButton {
                await ScreenActionSynthesizer.performRightClick(at: point)
            } else if style.clickCount == 3 {
                await ScreenActionSynthesizer.performTripleClick(at: point)
            } else if style.clickCount == 2 {
                await ScreenActionSynthesizer.performDoubleClick(at: point)
            } else {
                await ScreenActionSynthesizer.performSingleClick(at: point)
            }
            return true
        }
        if style.heldModifierKeys.isEmpty {
            _ = await pointerAction()
        } else {
            _ = await ScreenActionSynthesizer.performWithModifierKeysHeld(style.heldModifierKeys, pointerAction: pointerAction)
        }
    }

    func movePointer(to point: CGPoint) async {
        ScreenActionSynthesizer.movePointer(to: point)
    }

    func dragWithPointer(from startPoint: CGPoint, to endPoint: CGPoint) async {
        await ScreenActionSynthesizer.performDrag(from: startPoint, to: endPoint)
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

    func waitUntilNoModifierKeyIsHeld() async -> Bool {
        await ScreenActionSynthesizer.waitUntilNoModifierKeyIsHeld()
    }

    func typeText(_ text: String, shouldContinue: () -> Bool) async -> Bool {
        await ScreenActionSynthesizer.typeText(text, shouldContinue: shouldContinue)
    }

    func isBrowserExtensionConnected(fromApplication bundleIdentifier: String) -> Bool {
        browserExtensionBridge.connections.contains { $0.browserBundleIdentifier == bundleIdentifier }
    }

    func areBrowserExtensionUserScriptsAllowed(fromApplication bundleIdentifier: String) async -> Bool {
        for connection in browserExtensionBridge.connections where connection.browserBundleIdentifier == bundleIdentifier {
            if let pingResponse = try? await browserExtensionBridge.request(
                "ping",
                elementIdentifier: nil,
                on: connection.connectionIdentifier,
                timeoutSeconds: 2
            ), pingResponse["userScriptsAllowed"] as? Bool == true {
                return true
            }
        }
        return false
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
        return AccessibilityElementMatching.firstNode(under: pageWindow, children: children(of:), matches: isWebArea(_:))
    }

    private func isWebArea(_ element: AXUIElement) -> Bool {
        attribute(kAXRoleAttribute, of: element) as? String == "AXWebArea"
    }

    private func pages(of element: AXUIElement) -> KitPageChain {
        AccessibilityElementMatching.pageChain(
            of: element,
            parent: { elementAttribute(kAXParentAttribute, of: $0) },
            isWebArea: isWebArea(_:),
            addressValue: { attribute("AXURL", of: $0) }
        )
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
