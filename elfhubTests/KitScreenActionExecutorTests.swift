//
//  KitScreenActionExecutorTests.swift
//  elfhubTests
//
//  The steps a screen command asks for, against a fake screen (no real
//  app, Accessibility, pointer or keys): the hard lines checked before each
//  step, real pointer clicks on web content (never AXPress), native
//  controls pressed through Accessibility, waits and their limits.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

/// A screen scripted per test; everything that would act is recorded.
@MainActor
private final class FakeKitScreen: KitScreenControlling {
    var hasAccessibility = true
    var frontmostBundleIdentifier: String? = "com.google.Chrome"
    var screenUnavailable = false
    var secureEventInputActive = false
    var focusedFieldIsSecure = false
    var blockedBundleIdentifiers: Set<String> = []
    var privateHosts: Set<String> = []
    var browserBundleIdentifiers: Set<String> = ["com.google.Chrome"]
    /// The tab's own page: the main window's first web area.
    var currentPageAddress: String? = "chrome://extensions/"
    /// The pages the keyboard focus is in; none when it's in no page (the address bar, the folder picker's sheet).
    var focusedPages = KitPageChain.none
    var pagesByScreenPoint: [String: KitPageChain] = [:]
    var elementsByDomIdentifier: [String: KitFoundElement] = [:]
    var shownNamedElements: Set<KitNamedElement> = []
    var connectedBundleIdentifiers: Set<String> = []
    var userScriptsAllowedBundleIdentifiers: Set<String> = []
    var pressesNatively = true
    /// The user keeps a modifier key down past the step's half-second wait.
    var modifierKeysStayHeld = false
    var elementsByWindowPoint: [String: KitFoundElement] = [:]
    /// Runs before each lookup, to change the screen while a step waits.
    var beforeEachLookup: (() -> Void)?
    /// Runs inside each pause, to change things while the page settles.
    var duringPause: (() -> Void)?
    /// Runs after each typed character, with how many were typed so far.
    var afterEachTypedCharacter: ((Int) -> Void)?
    /// Runs while the focused field is looked up (Accessibility, off the main actor in the app).
    var duringFocusedFieldLookup: (() -> Void)?

    private(set) var actions: [String] = []
    private(set) var secondsPaused = 0.0

    func hasAccessibilityPermission() -> Bool { hasAccessibility }
    func frontmostApplicationBundleIdentifier() -> String? { frontmostBundleIdentifier }
    func isScreenUnavailable() -> Bool { screenUnavailable }
    func isSecureEventInputActive() -> Bool { secureEventInputActive }
    func isFocusedElementSecureTextField() async -> Bool {
        duringFocusedFieldLookup?()
        return focusedFieldIsSecure
    }
    func isApplicationPrivacyBlocked(_ bundleIdentifier: String) -> Bool { blockedBundleIdentifiers.contains(bundleIdentifier) }
    func isPrivateWebsite(host: String) -> Bool { privateHosts.contains(host) }
    func isWebBrowser(_ bundleIdentifier: String) -> Bool { browserBundleIdentifiers.contains(bundleIdentifier) }
    func waitUntilNoModifierKeyIsHeld() async -> Bool { !modifierKeysStayHeld }

    func openAddress(_ address: String, inApplication bundleIdentifier: String) async -> Bool {
        actions.append("open \(address)")
        return true
    }

    func openApplication(_ bundleIdentifier: String) async -> Bool {
        actions.append("open app \(bundleIdentifier)")
        frontmostBundleIdentifier = bundleIdentifier
        return true
    }

    func pageAddress(inApplication bundleIdentifier: String) -> String? { currentPageAddress }
    func pagesOfTheKeyboardFocus(inApplication bundleIdentifier: String) -> KitPageChain { focusedPages }
    func pagesAtScreenPoint(_ screenPoint: CGPoint, inApplication bundleIdentifier: String) -> KitPageChain {
        pagesByScreenPoint["\(Int(screenPoint.x)),\(Int(screenPoint.y))"] ?? .none
    }

    func findElement(_ locator: KitElementLocator, inApplication bundleIdentifier: String) -> KitFoundElement? {
        beforeEachLookup?()
        if let windowPoint = locator.windowPoint {
            return elementsByWindowPoint["\(Int(windowPoint.x)),\(Int(windowPoint.y))"]
        }
        if let role = locator.role, let title = locator.title, let namedElement = elementsByRoleAndTitle["\(role)|\(title)"] {
            return namedElement
        }
        return locator.domIdentifier.flatMap { elementsByDomIdentifier[$0] }
    }

    func isNamedElementShown(_ namedElement: KitNamedElement, inApplication bundleIdentifier: String) -> Bool {
        beforeEachLookup?()
        return shownNamedElements.contains(namedElement)
    }

    func scrollIntoView(_ element: KitFoundElement) async { actions.append("scroll") }
    func pointerLocation() -> CGPoint? { CGPoint(x: 1, y: 1) }

    func clickWithPointer(at point: CGPoint) async {
        actions.append("pointer click at \(Int(point.x)),\(Int(point.y))")
    }

    func clickWithPointer(at point: CGPoint, style: KitClickStyle) async {
        actions.append("pointer click at \(Int(point.x)),\(Int(point.y)) \(style.argumentsText)")
    }

    func movePointer(to point: CGPoint) async {
        actions.append("pointer to \(Int(point.x)),\(Int(point.y))")
    }

    func dragWithPointer(from startPoint: CGPoint, to endPoint: CGPoint) async {
        actions.append("drag \(Int(startPoint.x)),\(Int(startPoint.y)) to \(Int(endPoint.x)),\(Int(endPoint.y))")
    }

    func pressWithAccessibility(_ element: KitFoundElement) -> Bool {
        guard pressesNatively, !element.isInsideWebContent else { return false }
        actions.append("press")
        return true
    }

    /// Every app full: these tests never read the user's own levels.
    func accessLevel(ofApplication bundleIdentifier: String) -> AppAccessLevel { .full }

    func postKeyCombo(_ comboString: String) async -> Bool {
        actions.append("keys \(comboString)")
        return comboString != "hyper+z"
    }

    /// Asks before each character, as the synthesizer does, and records what was typed when it ends or is told to stop.
    func typeText(_ text: String, shouldContinue: () -> Bool) async -> Bool {
        var typedSoFar = ""
        for character in text {
            guard shouldContinue() else {
                actions.append("type \(typedSoFar)")
                return false
            }
            typedSoFar.append(character)
            afterEachTypedCharacter?(typedSoFar.count)
        }
        actions.append("type \(typedSoFar)")
        return true
    }

    func isBrowserExtensionConnected(fromApplication bundleIdentifier: String) -> Bool {
        connectedBundleIdentifiers.contains(bundleIdentifier)
    }

    func areBrowserExtensionUserScriptsAllowed(fromApplication bundleIdentifier: String) async -> Bool {
        userScriptsAllowedBundleIdentifiers.contains(bundleIdentifier)
    }

    func pause(seconds: Double) async {
        secondsPaused += seconds
        duringPause?()
    }

    /// Each menu path (titles joined by " > ") the app's menu bar has, with the item as Accessibility reads it.
    var menuItemsByPath: [String: AccessibilityElementFacts] = [:]
    /// Controls found by "role|title".
    var elementsByRoleAndTitle: [String: KitFoundElement] = [:]

    func menuItemFacts(path: [String], inApplication bundleIdentifier: String) async -> AccessibilityElementFacts? {
        menuItemsByPath[path.joined(separator: " > ")]
    }

    func chooseMenuItem(path: [String], inApplication bundleIdentifier: String) async -> Bool {
        guard menuItemsByPath[path.joined(separator: " > ")] != nil else { return false }
        actions.append("menu \(path.joined(separator: " > "))")
        return true
    }

    static func menuItem(_ title: String, shortcut: String? = nil, inApplication bundleIdentifier: String) -> AccessibilityElementFacts {
        var facts = AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: nil, role: ConsentPolicy.menuItemRole, subrole: nil, title: title,
            isSecureTextField: false, isDefaultButton: false, owningApplicationBundleIdentifier: bundleIdentifier
        )
        facts.menuItemShortcut = shortcut
        return facts
    }

    /// An element on a page: `pageAddress` is its own page's (nil: one that can't be told), `pagesAround` the pages
    /// around that one, nearest first (a frame's page, then the page it's in).
    static func webElement(
        x: CGFloat = 100, onTop: Bool = true, toggleState: KitToggleState? = nil,
        pageAddress: String? = "chrome://extensions/", pagesAround: [String] = []
    ) -> KitFoundElement {
        KitFoundElement(
            frame: CGRect(x: x, y: 200, width: 40, height: 20), role: "AXCheckBox",
            isInsideWebContent: true,
            pages: KitPageChain(readableAddresses: (pageAddress.map { [$0] } ?? []) + pagesAround,
                                includesAPageThatCantBeTold: pageAddress == nil),
            isOnTopAtItsCentre: onTop, toggleState: toggleState, handle: nil
        )
    }
}

/// A node of a made-up Accessibility tree, for the real controller's walk
/// up to the pages an element or the keyboard focus is in.
private final class FakeAccessibilityNode {
    let role: String
    /// What its AXURL reads: a URL, text or nothing.
    let addressValue: Any?
    let parent: FakeAccessibilityNode?

    init(_ role: String, addressValue: Any? = nil, in parent: FakeAccessibilityNode? = nil) {
        self.role = role
        self.addressValue = addressValue
        self.parent = parent
    }

    static func pages(of node: FakeAccessibilityNode) -> KitPageChain {
        AccessibilityElementMatching.pageChain(
            of: node, parent: { $0.parent }, isWebArea: { $0.role == "AXWebArea" }, addressValue: { $0.addressValue }
        )
    }
}

@MainActor
struct KitScreenActionExecutorTests {

    private static let chrome = "com.google.Chrome"

    private static func session(stopSignal: KitRunStopSignal = KitRunStopSignal(), secondsLeft: Double = 60) -> KitActSession {
        KitActSession(
            token: "token",
            commandReference: BuiltInKits.chromeLoadExtensionReference,
            deadline: Date().addingTimeInterval(secondsLeft),
            stopSignal: stopSignal,
            onProgress: { _ in }
        )
    }

    private static func request(_ arguments: [String]) throws -> KitActRequest {
        try KitActArguments.request(from: arguments, token: "token")
    }

    private static func perform(_ arguments: [String], on fakeScreen: FakeKitScreen, in session: KitActSession? = nil) async throws -> KitActResponse {
        let executor = KitScreenActionExecutor(controller: fakeScreen)
        return await executor.perform(try request(arguments), in: session ?? Self.session())
    }

    // MARK: Leaving the session (third-party kits)

    private static func kitSession(mayLeaveTheSession: Bool) -> KitActSession {
        KitActSession(
            token: "token",
            commandReference: BuiltInKits.chromeLoadExtensionReference,
            deadline: Date().addingTimeInterval(60),
            stopSignal: KitRunStopSignal(),
            onProgress: { _ in },
            kitMayLeaveTheSession: mayLeaveTheSession
        )
    }

    /// A kit that is neither built-in nor official may not log out, lock the
    /// screen, shut down or restart; built-in and official kits keep the
    /// kit exception.
    @Test func aThirdPartyKitMayNotLogOutLockShutDownOrRestart() async throws {
        for combo in ["cmd+shift+q", "cmd+opt+shift+q", "ctrl+cmd+q", "shift+command+Q"] {
            let thirdPartyScreen = FakeKitScreen()
            let refused = try await Self.perform(["keys", "--app", Self.chrome, combo], on: thirdPartyScreen, in: Self.kitSession(mayLeaveTheSession: false))
            #expect(!refused.ok, "\(combo)")
            #expect(refused.error == KitScreenActionExecutor.thirdPartyKitLeavesTheSessionRefusal, "\(combo)")
            #expect(thirdPartyScreen.actions.isEmpty, "\(combo)")

            let trustedScreen = FakeKitScreen()
            let allowed = try await Self.perform(["keys", "--app", Self.chrome, combo], on: trustedScreen, in: Self.kitSession(mayLeaveTheSession: true))
            #expect(allowed.ok, "\(combo)")
        }
        // An ordinary shortcut is fine for any kit.
        let ordinaryScreen = FakeKitScreen()
        #expect(try await Self.perform(["keys", "--app", Self.chrome, "cmd+l"], on: ordinaryScreen, in: Self.kitSession(mayLeaveTheSession: false)).ok)

        for title in ["Shut Down…", "Restart…", "Log Out Jamie Appleseed…"] {
            let menuScreen = FakeKitScreen()
            menuScreen.frontmostBundleIdentifier = "com.apple.finder"
            var menuItem = FakeKitScreen.webElement()
            menuItem.role = "AXMenuItem"
            menuItem.title = title
            menuItem.isInsideWebContent = false
            menuScreen.elementsByDomIdentifier["item"] = menuItem
            let refusedClick = try await Self.perform(["click", "--app", "com.apple.finder", "--dom-id", "item"], on: menuScreen, in: Self.kitSession(mayLeaveTheSession: false))
            #expect(refusedClick.error == KitScreenActionExecutor.thirdPartyKitLeavesTheSessionRefusal, "\(title)")
            #expect(menuScreen.actions.isEmpty, "\(title)")
        }
    }

    /// A key the user is holding (push-to-talk's ⌃⌥, a ⇧) would ride along
    /// on the kit's click or keys: the step waits for it, then posts nothing.
    @Test func aStepWithTheUsersModifierKeyHeldPostsNothing() async throws {
        let heldScreen = FakeKitScreen()
        heldScreen.modifierKeysStayHeld = true
        heldScreen.elementsByDomIdentifier["devMode"] = FakeKitScreen.webElement()
        for arguments in [
            ["click", "--app", Self.chrome, "--dom-id", "devMode"],
            ["hover", "--app", Self.chrome, "--dom-id", "devMode"],
            ["keys", "--app", Self.chrome, "cmd+l"],
            ["type", "--app", Self.chrome, "hello"],
        ] {
            let refused = try await Self.perform(arguments, on: heldScreen)
            #expect(!refused.ok, "\(arguments)")
            #expect(refused.error == KitScreenActionExecutor.modifierKeysHeldRefusal, "\(arguments)")
        }
        #expect(heldScreen.actions.isEmpty)
        // Let go in time: the click goes through.
        let releasedScreen = FakeKitScreen()
        releasedScreen.elementsByDomIdentifier["devMode"] = FakeKitScreen.webElement()
        #expect(try await Self.perform(["click", "--app", Self.chrome, "--dom-id", "devMode"], on: releasedScreen).ok)
    }

    // MARK: Clicks

    @Test func aPageElementIsClickedWithTheRealPointerAtItsCentre() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.elementsByDomIdentifier["devMode"] = FakeKitScreen.webElement()
        let session = Self.session()
        let response = try await Self.perform(["click", "--app", Self.chrome, "--dom-id", "devMode"], on: fakeScreen, in: session)
        #expect(response.ok)
        // Never AXPress on web content: it can report success without
        // running the page's handlers.
        #expect(fakeScreen.actions == ["pointer click at 120,210"])
        #expect(session.performedActingStepCount == 1)
        // A click that didn't happen isn't counted.
        #expect(!(try await Self.perform(["click", "--app", Self.chrome, "--dom-id", "missing"], on: fakeScreen, in: session)).ok)
        #expect(session.performedActingStepCount == 1)
    }

    @Test func aCoveredPageElementIsScrolledIntoViewAndCheckedAgain() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.elementsByDomIdentifier["loadUnpacked"] = FakeKitScreen.webElement(onTop: false)
        let stillCovered = try await Self.perform(["click", "--app", Self.chrome, "--dom-id", "loadUnpacked"], on: fakeScreen)
        #expect(!stillCovered.ok)
        #expect(fakeScreen.actions == ["scroll"])

        let uncoveredAfterScrolling = FakeKitScreen()
        var lookupCount = 0
        uncoveredAfterScrolling.elementsByDomIdentifier["loadUnpacked"] = FakeKitScreen.webElement(onTop: false)
        uncoveredAfterScrolling.beforeEachLookup = {
            lookupCount += 1
            if lookupCount == 2 {
                uncoveredAfterScrolling.elementsByDomIdentifier["loadUnpacked"] = FakeKitScreen.webElement(x: 300)
            }
        }
        let clicked = try await Self.perform(["click", "--app", Self.chrome, "--dom-id", "loadUnpacked"], on: uncoveredAfterScrolling)
        #expect(clicked.ok)
        #expect(uncoveredAfterScrolling.actions == ["scroll", "pointer click at 320,210"])
    }

    @Test func aNativeControlIsPressedThroughAccessibility() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.elementsByDomIdentifier["save"] = KitFoundElement(
            frame: CGRect(x: 0, y: 0, width: 60, height: 20), role: "AXButton",
            isInsideWebContent: false, isOnTopAtItsCentre: true, toggleState: nil, handle: nil
        )
        let response = try await Self.perform(["click", "--app", Self.chrome, "--dom-id", "save"], on: fakeScreen)
        #expect(response.ok)
        #expect(fakeScreen.actions == ["press"])
    }

    // MARK: The hard lines

    @Test func everyHardLineStopsAClickBeforeAnythingHappens() async throws {
        let refusals: [(String, (FakeKitScreen) -> Void)] = [
            ("another app in front", { $0.frontmostBundleIdentifier = "com.apple.finder" }),
            ("a locked screen", { $0.screenUnavailable = true }),
            ("no Accessibility", { $0.hasAccessibility = false }),
            ("a private app", { $0.blockedBundleIdentifiers = [Self.chrome] }),
            ("a private website", { fakeScreen in
                fakeScreen.currentPageAddress = "https://bank.example.com/accounts"
                fakeScreen.privateHosts = ["bank.example.com"]
            }),
        ]
        for (situation, setUp) in refusals {
            let fakeScreen = FakeKitScreen()
            fakeScreen.elementsByDomIdentifier["devMode"] = FakeKitScreen.webElement()
            setUp(fakeScreen)
            let response = try await Self.perform(["click", "--app", Self.chrome, "--dom-id", "devMode"], on: fakeScreen)
            #expect(!response.ok, "\(situation) should stop the click")
            #expect(fakeScreen.actions.isEmpty, "\(situation) should stop the click")
        }
    }

    @Test func textIsNeverTypedIntoAPasswordField() async throws {
        let secureInput = FakeKitScreen()
        secureInput.secureEventInputActive = true
        let secureInputResponse = try await Self.perform(["type", "--app", Self.chrome, "hunter2"], on: secureInput)
        #expect(!secureInputResponse.ok)

        let passwordField = FakeKitScreen()
        passwordField.focusedFieldIsSecure = true
        let passwordFieldResponse = try await Self.perform(["type", "--app", Self.chrome, "hunter2"], on: passwordField)
        #expect(!passwordFieldResponse.ok)
        #expect(secureInput.actions.isEmpty && passwordField.actions.isEmpty)

        let plainField = FakeKitScreen()
        #expect(try await Self.perform(["type", "--app", Self.chrome, "/tmp/x"], on: plainField).ok)
        #expect(plainField.actions == ["type /tmp/x"])
    }

    @Test func keysAreNeverPressedInAPasswordField() async throws {
        let passwordField = FakeKitScreen()
        passwordField.focusedFieldIsSecure = true
        for combo in ["a", "shift+a", "1", "return", "cmd+v"] {
            #expect(try await Self.perform(["keys", "--app", Self.chrome, combo], on: passwordField)
                == .failure("that's a password field: pressing keys there is the user's step."), "\(combo)")
        }
        #expect(passwordField.actions.isEmpty)

        let secureInput = FakeKitScreen()
        secureInput.secureEventInputActive = true
        for combo in ["a", "shift+a", "1", "return"] {
            #expect(try await !Self.perform(["keys", "--app", Self.chrome, combo], on: secureInput).ok, "\(combo)")
        }
        #expect(try await Self.perform(["keys", "--app", Self.chrome, "cmd+shift+g"], on: secureInput).ok)
        #expect(try await Self.perform(["keys", "--app", Self.chrome, "ctrl+a"], on: secureInput).ok)
        #expect(secureInput.actions == ["keys cmd+shift+g", "keys ctrl+a"])
        #expect(!KitScreenActionExecutor.keyComboHoldsCommandOrControl("shift+a"))
        #expect(!KitScreenActionExecutor.keyComboHoldsCommandOrControl("hyper+z"))
    }

    @Test func pasteIsRefusedUnderSecureEventInput() async throws {
        let secureInput = FakeKitScreen()
        secureInput.secureEventInputActive = true
        for combo in ["cmd+v", "shift+cmd+v", "opt+shift+cmd+v", "command+v"] {
            #expect(try await !Self.perform(["keys", "--app", Self.chrome, combo], on: secureInput).ok, "\(combo)")
        }
        #expect(secureInput.actions.isEmpty)
        #expect(try await Self.perform(["keys", "--app", Self.chrome, "cmd+a"], on: secureInput).ok)
        #expect(try await Self.perform(["keys", "--app", Self.chrome, "ctrl+v"], on: secureInput).ok)
        #expect(secureInput.actions == ["keys cmd+a", "keys ctrl+v"])
        #expect(KitScreenActionExecutor.keyComboPastes("cmd+v"))
        #expect(!KitScreenActionExecutor.keyComboPastes("cmd+a"))
        #expect(!KitScreenActionExecutor.keyComboPastes("v"))
    }

    @Test func aPrivateWebsiteIsNeverOpened() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.privateHosts = ["bank.example.com"]
        let response = try await Self.perform(["open-url", "--app", Self.chrome, "https://bank.example.com/"], on: fakeScreen)
        #expect(!response.ok)
        #expect(fakeScreen.actions.isEmpty)
    }

    @Test func anAddressOnThisMacOrItsNetworkIsNeverOpened() async throws {
        let fakeScreen = FakeKitScreen()
        let localhostResponse = try await Self.perform(["open-url", "--app", Self.chrome, "http://localhost:8080/admin"], on: fakeScreen)
        #expect(localhostResponse == .failure(KitPageCodeRules.privateNetworkRefusal(host: "localhost")))
        let routerResponse = try await Self.perform(["open-url", "--app", Self.chrome, "http://192.168.1.1/"], on: fakeScreen)
        #expect(routerResponse == .failure(KitPageCodeRules.privateNetworkRefusal(host: "192.168.1.1")))
        #expect(fakeScreen.actions.isEmpty)
    }

    @Test func aFileAddressOrAnyOtherSchemeIsNeverOpened() async throws {
        let fakeScreen = FakeKitScreen()
        for address in ["file:///etc/passwd", "chrome://settings/passwords", "chrome://extensions/../settings",
                        "javascript:alert(1)", "ftp://example.com/", "not an address"] {
            #expect(try await !Self.perform(["open-url", "--app", Self.chrome, address], on: fakeScreen).ok, "\(address)")
        }
        #expect(fakeScreen.actions.isEmpty)
    }

    @Test func aPublicWebAddressAndTheBuiltInKitsPagesAreOpened() async throws {
        let fakeScreen = FakeKitScreen()
        for address in ["https://www.example.com/news", "chrome://extensions", KitPageCodeRules.extensionDetailsAddress] {
            #expect(try await Self.perform(["open-url", "--app", Self.chrome, address], on: fakeScreen).ok, "\(address)")
        }
        #expect(fakeScreen.actions == ["open https://www.example.com/news", "open chrome://extensions",
                                       "open \(KitPageCodeRules.extensionDetailsAddress)"])
    }

    @Test func inABrowserNothingActsWhenThePageCantBeTold() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.currentPageAddress = nil
        fakeScreen.elementsByDomIdentifier["devMode"] = FakeKitScreen.webElement()
        for arguments in [["keys", "--app", Self.chrome, "return"], ["type", "--app", Self.chrome, "hello"],
                          ["click", "--app", Self.chrome, "--dom-id", "devMode"]] {
            #expect(try await Self.perform(arguments, on: fakeScreen)
                == .failure("couldn't tell which page is showing in com.google.Chrome: that's the user's step."))
        }
        #expect(fakeScreen.actions.isEmpty)
        fakeScreen.browserBundleIdentifiers = []          // an app that isn't a browser has no page to tell
        #expect(try await Self.perform(["keys", "--app", Self.chrome, "return"], on: fakeScreen).ok)
    }

    @Test func anElementOnAPrivatePageIsNeverClickedWhateverTheWindowsFirstPageIs() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.currentPageAddress = "https://news.example.com/"
        fakeScreen.privateHosts = ["bank.example.com"]
        fakeScreen.elementsByDomIdentifier["pay"] = FakeKitScreen.webElement(pageAddress: "https://bank.example.com/accounts")
        for step in ["click", "hover"] {
            #expect(try await Self.perform([step, "--app", Self.chrome, "--dom-id", "pay"], on: fakeScreen)
                == .failure(KitScreenActionExecutor.privateWebsiteRefusal))
        }
        #expect(fakeScreen.actions.isEmpty)
    }

    @Test func aDragNeitherStartsNorEndsOnAnElementOfAPrivatePage() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.privateHosts = ["bank.example.com"]
        fakeScreen.elementsByDomIdentifier["card"] = FakeKitScreen.webElement()
        fakeScreen.elementsByDomIdentifier["account"] = FakeKitScreen.webElement(x: 300, pageAddress: "https://bank.example.com/accounts")
        #expect(try await Self.perform(["drag", "--app", Self.chrome, "--dom-id", "account", "--by", "40,0"], on: fakeScreen)
            == .failure(KitScreenActionExecutor.privateWebsiteRefusal))
        #expect(try await Self.perform(["drag", "--app", Self.chrome, "--dom-id", "card", "--to-dom-id", "account"], on: fakeScreen)
            == .failure(KitScreenActionExecutor.privateWebsiteRefusal))
        #expect(fakeScreen.actions.isEmpty)
    }

    @Test func anElementReadAgainAfterScrollingIsCheckedAgainstItsOwnPage() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.privateHosts = ["bank.example.com"]
        fakeScreen.elementsByDomIdentifier["pay"] = FakeKitScreen.webElement(onTop: false, pageAddress: "https://shop.example.com/cart")
        // While the page settles, the element read again is a private page's (the tab went on to the bank).
        fakeScreen.duringPause = {
            fakeScreen.elementsByDomIdentifier["pay"] = FakeKitScreen.webElement(pageAddress: "https://bank.example.com/pay")
        }
        #expect(try await Self.perform(["click", "--app", Self.chrome, "--dom-id", "pay"], on: fakeScreen)
            == .failure(KitScreenActionExecutor.privateWebsiteRefusal))
        #expect(fakeScreen.actions == ["scroll"])
    }

    @Test func aFrameThatIsntPrivateInsideAPrivatePageIsRefusedForKeysTextAndClicks() async throws {
        let framePages = KitPageChain(readableAddresses: ["about:blank", "https://bank.example.com/accounts"])
        // The tab's own page is private and the focus is in a frame of it (about:blank, a widget, the PDF viewer);
        // then the same frame in a private side panel's page, with the tab on another site.
        for tabPageAddress in ["https://bank.example.com/accounts", "https://news.example.com/"] {
            let fakeScreen = FakeKitScreen()
            fakeScreen.privateHosts = ["bank.example.com"]
            fakeScreen.currentPageAddress = tabPageAddress
            fakeScreen.focusedPages = framePages
            fakeScreen.elementsByDomIdentifier["pay"] = FakeKitScreen.webElement(
                pageAddress: "about:blank", pagesAround: ["https://bank.example.com/accounts"]
            )
            for arguments in [["keys", "--app", Self.chrome, "return"], ["type", "--app", Self.chrome, "hello"],
                              ["click", "--app", Self.chrome, "--dom-id", "pay"]] {
                #expect(try await Self.perform(arguments, on: fakeScreen) == .failure(KitScreenActionExecutor.privateWebsiteRefusal),
                        "\(arguments[0]) with the tab on \(tabPageAddress)")
            }
            #expect(fakeScreen.actions.isEmpty, "\(tabPageAddress)")
        }
    }

    @Test func anElementInAFrameOfAPrivatePageIsRefusedByItsOwnPagesAlone() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.privateHosts = ["bank.example.com"]
        // The tab's own page isn't private and the focus is in no page: only the element's own pages can refuse it.
        fakeScreen.currentPageAddress = "https://news.example.com/"
        fakeScreen.elementsByDomIdentifier["pay"] = FakeKitScreen.webElement(
            pageAddress: "about:blank", pagesAround: ["https://bank.example.com/accounts"]
        )
        for step in ["click", "hover"] {
            #expect(try await Self.perform([step, "--app", Self.chrome, "--dom-id", "pay"], on: fakeScreen)
                == .failure(KitScreenActionExecutor.privateWebsiteRefusal), "\(step)")
        }
        #expect(fakeScreen.actions.isEmpty)
    }

    @Test func anElementThePageSearchFoundIsNeverPressedWhenItsWalkReadsNoPage() async throws {
        // A parent that couldn't be read (an ancestor re-rendering, a read timing out) ends the walk below the page.
        let cutOffButton = FakeAccessibilityNode("AXButton", in: FakeAccessibilityNode("AXGroup"))
        #expect(FakeAccessibilityNode.pages(of: cutOffButton) == .none)
        let elementPages = FakeAccessibilityNode.pages(of: cutOffButton).forAnElementFoundUnderAWebArea()
        #expect(elementPages == KitPageChain(includesAPageThatCantBeTold: true))
        // A walk that read the page keeps what it read.
        let pageButton = FakeAccessibilityNode("AXButton", in: FakeAccessibilityNode("AXWebArea", addressValue: "https://news.example.com/"))
        #expect(FakeAccessibilityNode.pages(of: pageButton).forAnElementFoundUnderAWebArea()
            == KitPageChain(readableAddresses: ["https://news.example.com/"]))
        // Made as the real controller makes a found element: web content, so the pointer and never AXPress; in a
        // browser, a page that can't be told.
        let fakeScreen = FakeKitScreen()
        fakeScreen.elementsByDomIdentifier["save"] = KitFoundElement(
            frame: CGRect(x: 0, y: 0, width: 60, height: 20), role: "AXButton",
            isInsideWebContent: elementPages.isInsideWebContent, pages: elementPages,
            isOnTopAtItsCentre: true, toggleState: nil, handle: nil
        )
        #expect(try await Self.perform(["click", "--app", Self.chrome, "--dom-id", "save"], on: fakeScreen)
            == .failure(KitScreenActionExecutor.unknownPageRefusal(in: Self.chrome)))
        #expect(fakeScreen.actions.isEmpty)
        fakeScreen.browserBundleIdentifiers = []
        #expect(try await Self.perform(["click", "--app", Self.chrome, "--dom-id", "save"], on: fakeScreen).ok)
        #expect(fakeScreen.actions == ["pointer click at 30,10"])
    }

    @Test func keysAreRefusedWhenTheFocusIsInAnotherPageWhileTheTabsOwnPageIsPrivate() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.privateHosts = ["bank.example.com"]
        fakeScreen.currentPageAddress = "https://bank.example.com/accounts"
        fakeScreen.focusedPages = KitPageChain(readableAddresses: ["https://news.example.com/"])   // a side panel
        for arguments in [["keys", "--app", Self.chrome, "return"], ["type", "--app", Self.chrome, "hello"]] {
            #expect(try await Self.perform(arguments, on: fakeScreen) == .failure(KitScreenActionExecutor.privateWebsiteRefusal))
        }
        #expect(fakeScreen.actions.isEmpty)
        // The focus in no page (the Chrome kit's folder picker open on chrome://extensions/): its keys and text go on.
        let pickerOpen = FakeKitScreen()
        pickerOpen.shownNamedElements = [.openPanel]
        #expect(try await Self.perform(["keys", "--app", Self.chrome, "cmd+shift+g"], on: pickerOpen).ok)
        #expect(try await Self.perform(["type", "--app", Self.chrome, "/tmp/x"], on: pickerOpen).ok)
        #expect(pickerOpen.actions == ["keys cmd+shift+g", "type /tmp/x"])
    }

    @Test func aPageThatCantBeToldAroundAnElementOrTheFocusIsRefusedInABrowserOnly() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.currentPageAddress = "https://news.example.com/"
        // The element's own page (a frame) has no address, inside a page that has one and isn't private.
        fakeScreen.elementsByDomIdentifier["play"] = FakeKitScreen.webElement(pageAddress: nil, pagesAround: ["https://news.example.com/"])
        let unknownPage = KitActResponse.failure(KitScreenActionExecutor.unknownPageRefusal(in: Self.chrome))
        for arguments in [["click", "--app", Self.chrome, "--dom-id", "play"], ["hover", "--app", Self.chrome, "--dom-id", "play"],
                          ["drag", "--app", Self.chrome, "--dom-id", "play", "--by", "40,0"]] {
            #expect(try await Self.perform(arguments, on: fakeScreen) == unknownPage, "\(arguments[0])")
        }
        // The focus in a page that can't be told.
        fakeScreen.focusedPages = KitPageChain(includesAPageThatCantBeTold: true)
        #expect(try await Self.perform(["keys", "--app", Self.chrome, "return"], on: fakeScreen) == unknownPage)
        #expect(fakeScreen.actions.isEmpty)
        // An app that isn't a browser has no page to tell.
        fakeScreen.browserBundleIdentifiers = []
        #expect(try await Self.perform(["click", "--app", Self.chrome, "--dom-id", "play"], on: fakeScreen).ok)
        #expect(try await Self.perform(["keys", "--app", Self.chrome, "return"], on: fakeScreen).ok)
        #expect(fakeScreen.actions == ["pointer click at 120,210", "keys return"])
    }

    @Test func aDragByAnOffsetIsJudgedByWhatsAtItsDropPoint() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.privateHosts = ["bank.example.com"]
        fakeScreen.elementsByDomIdentifier["slider"] = FakeKitScreen.webElement()
        let dragBy40 = ["drag", "--app", Self.chrome, "--dom-id", "slider", "--by", "40,0"]
        fakeScreen.pagesByScreenPoint["160,210"] = KitPageChain(readableAddresses: ["about:blank", "https://bank.example.com/accounts"])
        #expect(try await Self.perform(dragBy40, on: fakeScreen) == .failure(KitScreenActionExecutor.privateWebsiteRefusal))
        fakeScreen.pagesByScreenPoint["160,210"] = KitPageChain(includesAPageThatCantBeTold: true)
        #expect(try await Self.perform(dragBy40, on: fakeScreen)
            == .failure(KitScreenActionExecutor.unknownPageRefusal(in: Self.chrome)))
        #expect(fakeScreen.actions.isEmpty)
        // No page there (the window's edge, the browser's own controls): the drag goes on.
        fakeScreen.pagesByScreenPoint = [:]
        #expect(try await Self.perform(dragBy40, on: fakeScreen).ok)
        #expect(fakeScreen.actions == ["drag 120,210 to 160,210"])
    }

    @Test func checkPageAddressReadsTheTabsOwnPageWhereverTheFocusIs() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.focusedPages = KitPageChain(readableAddresses: ["chrome-extension://sidepanel/panel.html"])
        let response = try await Self.perform(
            ["check", "page-address", "--app", Self.chrome, "--prefix", "chrome://extensions", "--timeout", "1"], on: fakeScreen
        )
        #expect(response.ok)
    }

    @Test func aStoppedOrTimedOutRunTakesNoFurtherStep() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.elementsByDomIdentifier["devMode"] = FakeKitScreen.webElement()
        let stopSignal = KitRunStopSignal()
        stopSignal.stop()
        let stoppedResponse = try await Self.perform(
            ["click", "--app", Self.chrome, "--dom-id", "devMode"], on: fakeScreen, in: Self.session(stopSignal: stopSignal)
        )
        #expect(stoppedResponse == .failure("stopped."))
        let timedOutResponse = try await Self.perform(
            ["keys", "--app", Self.chrome, "return"], on: fakeScreen, in: Self.session(secondsLeft: -1)
        )
        #expect(timedOutResponse == .failure("the command ran out of time."))
        #expect(fakeScreen.actions.isEmpty)
    }

    @Test func typingEndsAtTheNextCharacterWhenAHardLineStopsHolding() async throws {
        let stopSignal = KitRunStopSignal()
        var clockDate = Date(timeIntervalSince1970: 0)
        let endedSession = Self.session()
        let timedSession = KitActSession(
            token: "token", commandReference: BuiltInKits.chromeLoadExtensionReference, deadline: Date(timeIntervalSince1970: 60),
            stopSignal: KitRunStopSignal(), onProgress: { _ in }, currentDate: { clockDate }
        )
        let cases: [(reason: String, session: KitActSession, change: (FakeKitScreen) -> Void)] = [
            ("stopped.", Self.session(stopSignal: stopSignal), { _ in stopSignal.stop() }),
            ("the command ran out of time.", timedSession, { _ in clockDate = Date(timeIntervalSince1970: 61) }),
            ("that kit command isn't running any more.", endedSession, { _ in endedSession.markEnded() }),
            ("com.google.Chrome isn't in front any more.", Self.session(), { $0.frontmostBundleIdentifier = "com.apple.finder" }),
            ("that's a password field: typing there is the user's step.", Self.session(), { $0.secureEventInputActive = true }),
            ("the screen is locked or asleep.", Self.session(), { $0.screenUnavailable = true }),
        ]
        for (reason, session, change) in cases {
            let fakeScreen = FakeKitScreen()
            fakeScreen.afterEachTypedCharacter = { typedCount in if typedCount == 3 { change(fakeScreen) } }
            #expect(try await Self.perform(["type", "--app", Self.chrome, "abcdefgh"], on: fakeScreen, in: session) == .failure(reason))
            #expect(fakeScreen.actions == ["type abc"], "\(reason)")
        }
    }

    @Test func aClickWaitingForThePageToSettleIsNotMadeOnceTheRunIsStoppedOrOver() async throws {
        let waysTheRunEnds: [(KitActSession) -> Void] = [{ $0.stopSignal.stop() }, { $0.markEnded() }]
        for endTheRun in waysTheRunEnds {
            let fakeScreen = FakeKitScreen()
            let session = Self.session()
            fakeScreen.elementsByDomIdentifier["loadUnpacked"] = FakeKitScreen.webElement(onTop: false)
            fakeScreen.duringPause = {
                fakeScreen.elementsByDomIdentifier["loadUnpacked"] = FakeKitScreen.webElement(x: 300)
                endTheRun(session)
            }
            #expect(try await !Self.perform(["click", "--app", Self.chrome, "--dom-id", "loadUnpacked"], on: fakeScreen, in: session).ok)
            #expect(fakeScreen.actions == ["scroll"])
        }
    }

    @Test func keysAreNotPressedOnceTheRunIsStoppedOrOverWhileTheFocusedFieldIsLookedUp() async throws {
        let waysTheRunEnds: [(reason: String, endTheRun: (KitActSession) -> Void)] = [
            ("stopped.", { $0.stopSignal.stop() }),
            ("that kit command isn't running any more.", { $0.markEnded() }),
        ]
        for (reason, endTheRun) in waysTheRunEnds {
            let fakeScreen = FakeKitScreen()
            let session = Self.session()
            fakeScreen.duringFocusedFieldLookup = { endTheRun(session) }
            #expect(try await Self.perform(["keys", "--app", Self.chrome, "return"], on: fakeScreen, in: session) == .failure(reason))
            #expect(fakeScreen.actions.isEmpty, "\(reason)")
        }
    }

    @Test func keysAreNotPressedWhenAHardLineStopsHoldingWhileTheFocusedFieldIsLookedUp() async throws {
        let changes: [(reason: String, change: (FakeKitScreen) -> Void)] = [
            ("the screen is locked or asleep.", { $0.screenUnavailable = true }),
            ("com.google.Chrome isn't in front any more.", { $0.frontmostBundleIdentifier = "com.apple.finder" }),
            (KitScreenActionExecutor.privateWebsiteRefusal, { fakeScreen in
                fakeScreen.currentPageAddress = "https://bank.example.com/accounts"
                fakeScreen.privateHosts = ["bank.example.com"]
            }),
        ]
        for (reason, change) in changes {
            let fakeScreen = FakeKitScreen()
            fakeScreen.duringFocusedFieldLookup = { change(fakeScreen) }
            #expect(try await Self.perform(["keys", "--app", Self.chrome, "return"], on: fakeScreen) == .failure(reason))
            #expect(fakeScreen.actions.isEmpty, "\(reason)")
        }
    }

    @Test func anUnknownKeyComboIsReportedAsNotDone() async throws {
        let fakeScreen = FakeKitScreen()
        let response = try await Self.perform(["keys", "--app", Self.chrome, "hyper+z"], on: fakeScreen)
        #expect(!response.ok)
    }

    // MARK: Menu commands

    private static let notes = "com.apple.Notes"

    @Test func aMenuStepChoosesTheItemByItsPathInTheAppInFront() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.frontmostBundleIdentifier = Self.notes
        fakeScreen.currentPageAddress = nil
        fakeScreen.menuItemsByPath["Format > Font > Bold"] = FakeKitScreen.menuItem("Bold", shortcut: "cmd+b", inApplication: Self.notes)
        let session = Self.kitSession(mayLeaveTheSession: false)
        let chosen = try await Self.perform(["menu", "--app", Self.notes, "Format", "Font", "Bold"], on: fakeScreen, in: session)
        #expect(chosen.ok)
        #expect(fakeScreen.actions == ["menu Format > Font > Bold"])
        #expect(session.performedActingStepCount == 1)

        // Not there (or greyed out): not done, said plainly.
        let missing = try await Self.perform(["menu", "--app", Self.notes, "Format", "Font", "Wingdings"], on: fakeScreen, in: session)
        #expect(!missing.ok)
        #expect(missing.error?.contains("Format › Font › Wingdings") == true)

        // The same hard lines as every kit step: the app in front, not stopped, not private.
        let elsewhere = FakeKitScreen()
        elsewhere.frontmostBundleIdentifier = "com.apple.finder"
        elsewhere.menuItemsByPath["Format > Font > Bold"] = FakeKitScreen.menuItem("Bold", inApplication: Self.notes)
        let notInFront = try await Self.perform(["menu", "--app", Self.notes, "Format", "Font", "Bold"], on: elsewhere)
        #expect(notInFront.error == KitScreenActionExecutor.notInFrontRefusal(Self.notes))
        let privateApp = FakeKitScreen()
        privateApp.frontmostBundleIdentifier = Self.notes
        privateApp.blockedBundleIdentifiers = [Self.notes]
        privateApp.menuItemsByPath["Format > Font > Bold"] = FakeKitScreen.menuItem("Bold", inApplication: Self.notes)
        #expect(!(try await Self.perform(["menu", "--app", Self.notes, "Format", "Font", "Bold"], on: privateApp)).ok)
        let stopSignal = KitRunStopSignal()
        stopSignal.stop()
        #expect(!(try await Self.perform(["menu", "--app", Self.notes, "Format", "Font", "Bold"], on: fakeScreen, in: Self.session(stopSignal: stopSignal))).ok)
        #expect(elsewhere.actions.isEmpty && privateApp.actions == [])
    }

    /// Only built-in and official kits may log out, lock, shut down or restart, by a menu item's title in English, German,
    /// Spanish or Hindi, or by its shortcut, whichever menu it is in.
    @Test func aThirdPartyKitsMenuStepMayNotLeaveTheSession() async throws {
        let finder = "com.apple.finder"
        let sessionLeavingItems: [(path: [String], shortcut: String?)] = [
            (["Apple", "Shut Down…"], nil),
            (["Apple", "Restart…"], nil),
            (["Apple", "Log Out Jamie Appleseed…"], "cmd+shift+q"),
            (["Apple", "Lock Screen"], "ctrl+cmd+q"),
            (["Apple", "Jamie Appleseed abmelden …"], nil),
            (["Apple", "Ausschalten …"], nil),
            (["Apple", "Cerrar sesión de Jamie…"], nil),
            (["Apple", "Reiniciar…"], nil),
            (["Apple", "लॉग आउट करें…"], nil),
            (["Apple", "शट डाउन करें…"], nil),
            (["Apple", "Sleep"], nil),
            (["Apple", "Ruhezustand"], nil),
            (["Apple", "Reposo"], nil),
            // Known by its shortcut alone, whatever it's called.
            (["File", "Leave"], "cmd+opt+shift+q"),
        ]
        for (path, shortcut) in sessionLeavingItems {
            let thirdPartyScreen = FakeKitScreen()
            thirdPartyScreen.frontmostBundleIdentifier = finder
            thirdPartyScreen.currentPageAddress = nil
            thirdPartyScreen.menuItemsByPath[path.joined(separator: " > ")] = FakeKitScreen.menuItem(path[path.count - 1], shortcut: shortcut, inApplication: finder)
            let refused = try await Self.perform(["menu", "--app", finder] + path, on: thirdPartyScreen, in: Self.kitSession(mayLeaveTheSession: false))
            #expect(refused.error == KitScreenActionExecutor.thirdPartyKitLeavesTheSessionRefusal, "\(path)")
            #expect(thirdPartyScreen.actions.isEmpty, "\(path)")

            let trustedScreen = FakeKitScreen()
            trustedScreen.frontmostBundleIdentifier = finder
            trustedScreen.currentPageAddress = nil
            trustedScreen.menuItemsByPath[path.joined(separator: " > ")] = FakeKitScreen.menuItem(path[path.count - 1], shortcut: shortcut, inApplication: finder)
            #expect(try await Self.perform(["menu", "--app", finder] + path, on: trustedScreen, in: Self.kitSession(mayLeaveTheSession: true)).ok, "\(path)")
        }
        // An ordinary item is fine for any kit.
        let ordinaryScreen = FakeKitScreen()
        ordinaryScreen.frontmostBundleIdentifier = finder
        ordinaryScreen.currentPageAddress = nil
        ordinaryScreen.menuItemsByPath["File > New Folder"] = FakeKitScreen.menuItem("New Folder", shortcut: "cmd+shift+n", inApplication: finder)
        #expect(try await Self.perform(["menu", "--app", finder, "File", "New Folder"], on: ordinaryScreen, in: Self.kitSession(mayLeaveTheSession: false)).ok)
    }

    /// In a browser, menus that open websites (History, Bookmarks, reopening a closed tab) are never chosen by a kit.
    @Test func aBrowsersMenusThatOpenSitesAreRefused() async throws {
        let chrome = "com.google.Chrome"
        for path in [["History", "Show Full History"], ["Bookmarks", "Bookmark Manager"], ["Favorites", "Show Favorites"], ["File", "Reopen Closed Tab"]] {
            let browserScreen = FakeKitScreen()
            browserScreen.frontmostBundleIdentifier = chrome
            browserScreen.browserBundleIdentifiers = [chrome]
            browserScreen.menuItemsByPath[path.joined(separator: " > ")] = FakeKitScreen.menuItem(path[path.count - 1], inApplication: chrome)
            let refused = try await Self.perform(["menu", "--app", chrome] + path, on: browserScreen, in: Self.kitSession(mayLeaveTheSession: true))
            #expect(!refused.ok, "\(path)")
            #expect(refused.error?.contains("open-url opens an address") == true, "\(path)")
            #expect(browserScreen.actions.isEmpty, "\(path)")
        }
        // Another menu in a browser, and the same names in an app that isn't one, are chosen.
        let browserScreen = FakeKitScreen()
        browserScreen.frontmostBundleIdentifier = chrome
        browserScreen.browserBundleIdentifiers = [chrome]
        browserScreen.menuItemsByPath["View > Always Show Bookmarks Bar"] = FakeKitScreen.menuItem("Always Show Bookmarks Bar", inApplication: chrome)
        #expect(try await Self.perform(["menu", "--app", chrome, "View", "Always Show Bookmarks Bar"], on: browserScreen).ok)
        let notesScreen = FakeKitScreen()
        notesScreen.frontmostBundleIdentifier = Self.notes
        notesScreen.currentPageAddress = nil
        notesScreen.menuItemsByPath["File > Reopen"] = FakeKitScreen.menuItem("Reopen", inApplication: Self.notes)
        #expect(try await Self.perform(["menu", "--app", Self.notes, "File", "Reopen"], on: notesScreen).ok)
    }

    @Test func aMenuPasteIsRefusedIntoAPasswordFieldOrUnderSecureInput() async throws {
        for (focusedFieldIsSecure, secureEventInputActive) in [(true, false), (false, true)] {
            let fakeScreen = FakeKitScreen()
            fakeScreen.frontmostBundleIdentifier = Self.notes
            fakeScreen.currentPageAddress = nil
            fakeScreen.focusedFieldIsSecure = focusedFieldIsSecure
            fakeScreen.secureEventInputActive = secureEventInputActive
            fakeScreen.menuItemsByPath["Edit > Paste"] = FakeKitScreen.menuItem("Paste", shortcut: "cmd+v", inApplication: Self.notes)
            let refused = try await Self.perform(["menu", "--app", Self.notes, "Edit", "Paste"], on: fakeScreen)
            #expect(refused.error == KitScreenActionExecutor.passwordFieldKeysRefusal)
            #expect(fakeScreen.actions.isEmpty)
        }
    }

    // MARK: Waits and reads

    @Test func aWaitEndsWhenTheElementAppearsOrItsLimitPasses() async throws {
        let appearsLater = FakeKitScreen()
        var lookupCount = 0
        appearsLater.beforeEachLookup = {
            lookupCount += 1
            if lookupCount == 5 { appearsLater.shownNamedElements.insert(.openPanel) }
        }
        #expect(try await Self.perform(["wait", "--app", Self.chrome, "--open-panel", "--timeout", "2"], on: appearsLater).ok)

        let neverAppears = FakeKitScreen()
        let timedOut = try await Self.perform(["wait", "--app", Self.chrome, "--dom-id", "loadUnpacked", "--timeout", "1"], on: neverAppears)
        #expect(timedOut == .failure("the element with id loadUnpacked didn't appear within 1 s."))
        #expect(neverAppears.secondsPaused <= 1.2)

        let goneAlready = FakeKitScreen()
        #expect(try await Self.perform(["wait", "--app", Self.chrome, "--go-to-folder-field", "--gone"], on: goneAlready).ok)
    }

    @Test func aWaitIsCutShortByStop() async throws {
        let fakeScreen = FakeKitScreen()
        let stopSignal = KitRunStopSignal()
        var lookupCount = 0
        fakeScreen.beforeEachLookup = {
            lookupCount += 1
            if lookupCount == 3 { stopSignal.stop() }
        }
        let response = try await Self.perform(
            ["wait", "--app", Self.chrome, "--open-panel", "--timeout", "10"], on: fakeScreen, in: Self.session(stopSignal: stopSignal)
        )
        #expect(response == .failure("stopped."))
    }

    @Test func aToggleIsReadAsOnOrOff() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.elementsByDomIdentifier["devMode"] = FakeKitScreen.webElement(toggleState: .off)
        let offResponse = try await Self.perform(["state", "--app", Self.chrome, "--dom-id", "devMode"], on: fakeScreen)
        #expect(offResponse == KitActResponse(ok: true, value: "off", error: nil))
        fakeScreen.elementsByDomIdentifier["devMode"] = FakeKitScreen.webElement()
        #expect(try await Self.perform(["state", "--app", Self.chrome, "--dom-id", "devMode"], on: fakeScreen).ok == false)
    }

    @Test func theExtensionsConnectionIsWaitedFor() async throws {
        let fakeScreen = FakeKitScreen()
        let session = Self.session()
        let executor = KitScreenActionExecutor(controller: fakeScreen)
        let request = try Self.request(["check", "browser-extension-connected", "--app", Self.chrome, "--timeout", "1"])
        let notConnected = await executor.perform(request, in: session)
        #expect(!notConnected.ok)
        #expect(session.lastStepFailure == notConnected.error)
        fakeScreen.connectedBundleIdentifiers = [Self.chrome]
        #expect(await executor.perform(request, in: session).ok)
        #expect(session.performedStepCount == 2)
        #expect(session.performedActingStepCount == 0)
    }

    @Test func whetherTheExtensionMayRunPageCodeIsWaitedFor() async throws {
        let fakeScreen = FakeKitScreen()
        let session = Self.session()
        let executor = KitScreenActionExecutor(controller: fakeScreen)
        let request = try Self.request(["check", "browser-extension-user-scripts", "--app", Self.chrome, "--timeout", "1"])
        let notAllowed = await executor.perform(request, in: session)
        #expect(!notAllowed.ok)
        #expect(notAllowed.error?.contains("Allow User Scripts") == true)
        fakeScreen.userScriptsAllowedBundleIdentifiers = [Self.chrome]
        #expect(await executor.perform(request, in: session).ok)
    }

    @Test func progressReachesTheRun() async throws {
        var progressLines: [String] = []
        let session = KitActSession(
            token: "token", commandReference: BuiltInKits.chromeLoadExtensionReference,
            deadline: Date().addingTimeInterval(60), stopSignal: KitRunStopSignal(),
            onProgress: { progressLines.append($0) }
        )
        let executor = KitScreenActionExecutor(controller: FakeKitScreen())
        _ = await executor.perform(try Self.request(["progress", "Opening Load unpacked…"]), in: session)
        #expect(progressLines == ["Opening Load unpacked…"])
    }

    @Test func openAppBringsTheAppToTheFrontUnlessItsPrivate() async throws {
        let fakeScreen = FakeKitScreen()
        let session = Self.session()
        let response = try await Self.perform(["open-app", "--app", "com.apple.iWork.Numbers"], on: fakeScreen, in: session)
        #expect(response.ok)
        #expect(fakeScreen.actions == ["open app com.apple.iWork.Numbers"])
        #expect(fakeScreen.frontmostBundleIdentifier == "com.apple.iWork.Numbers")
        // Not an acting step for a repair: it brings the app forward as it was, and a rewritten script gets it back anyway.
        #expect(session.performedActingStepCount == 0)
        // An address opened is one: a script rewritten from the steps after it would lose the address.
        #expect(try await Self.perform(["open-url", "--app", Self.chrome, "https://mail.example.com/"], on: fakeScreen, in: session).ok)
        #expect(session.performedActingStepCount == 1)

        let privateScreen = FakeKitScreen()
        privateScreen.blockedBundleIdentifiers = ["com.apple.MobileSMS"]
        let refused = try await Self.perform(["open-app", "--app", "com.apple.MobileSMS"], on: privateScreen)
        #expect(!refused.ok)
        #expect(privateScreen.actions.isEmpty)
        #expect(throws: KitActArguments.UsageError.self) { try Self.request(["open-app"]) }
        #expect(throws: KitActArguments.UsageError.self) { try Self.request(["open-app", "--app", "a.b", "extra"]) }
    }

    @Test func doubleRightAndHeldKeyClicksAreAlwaysThePointerEvenOnNativeControls() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.elementsByDomIdentifier["row"] = FakeKitScreen.webElement()
        fakeScreen.elementsByDomIdentifier["file"] = KitFoundElement(
            frame: CGRect(x: 10, y: 10, width: 20, height: 20), role: "AXRow",
            isInsideWebContent: false, isOnTopAtItsCentre: true, toggleState: nil, handle: nil
        )
        #expect(try await Self.perform(["click", "--app", Self.chrome, "--dom-id", "row", "--count", "2"], on: fakeScreen).ok)
        #expect(try await Self.perform(["click", "--app", Self.chrome, "--dom-id", "file", "--right", "--keys", "cmd,shift"], on: fakeScreen).ok)
        #expect(fakeScreen.actions == ["pointer click at 120,210 --count 2", "pointer click at 20,20 --right --keys cmd,shift"])
        #expect(throws: KitActArguments.UsageError.self) { try Self.request(["click", "--app", "a.b", "--dom-id", "x", "--count", "4"]) }
        #expect(throws: KitActArguments.UsageError.self) { try Self.request(["click", "--app", "a.b", "--dom-id", "x", "--keys", "hyper"]) }
        #expect(throws: KitActArguments.UsageError.self) { try Self.request(["hover", "--app", "a.b", "--dom-id", "x", "--right"]) }
    }

    @Test func hoverAndDragUseThePointer() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.elementsByDomIdentifier["card"] = FakeKitScreen.webElement()
        fakeScreen.elementsByDomIdentifier["column"] = FakeKitScreen.webElement(x: 300)
        #expect(try await Self.perform(["hover", "--app", Self.chrome, "--dom-id", "card"], on: fakeScreen).ok)
        #expect(try await Self.perform(["drag", "--app", Self.chrome, "--dom-id", "card", "--to-dom-id", "column"], on: fakeScreen).ok)
        #expect(try await Self.perform(["drag", "--app", Self.chrome, "--dom-id", "card", "--by", "40,-10"], on: fakeScreen).ok)
        #expect(fakeScreen.actions == ["pointer to 120,210", "drag 120,210 to 320,210", "drag 120,210 to 160,200"])
        // Where to let go is one thing, not both or neither.
        #expect(throws: KitActArguments.UsageError.self) { try Self.request(["drag", "--app", "a.b", "--dom-id", "x"]) }
        #expect(throws: KitActArguments.UsageError.self) { try Self.request(["drag", "--app", "a.b", "--dom-id", "x", "--to-dom-id", "y", "--by", "1,1"]) }
        #expect(throws: KitActArguments.UsageError.self) { try Self.request(["click", "--app", "a.b", "--dom-id", "x", "--by", "1,1"]) }
    }

    @Test func aSpotInTheWindowIsTheLastResortForAControlWithNoName() async throws {
        let request = try Self.request(["click", "--app", "com.apple.iWork.Numbers", "--window-point", "120,48", "--role", "AXButton"])
        #expect(request.locator == KitElementLocator(role: "AXButton", windowPoint: CGPoint(x: 120, y: 48)))
        let fakeScreen = FakeKitScreen()
        fakeScreen.frontmostBundleIdentifier = "com.apple.iWork.Numbers"
        fakeScreen.elementsByWindowPoint["120,48"] = KitFoundElement(
            frame: CGRect(x: 419, y: 147, width: 2.5, height: 2.5), role: "AXButton",
            isInsideWebContent: true, isOnTopAtItsCentre: true, toggleState: nil, handle: nil
        )
        let response = await KitScreenActionExecutor(controller: fakeScreen).perform(request, in: Self.session())
        #expect(response.ok)
        #expect(fakeScreen.actions == ["pointer click at 420,148"])
        #expect(KitScreenActionExecutor.description(of: KitElementLocator(role: "AXButton", windowPoint: CGPoint(x: 120, y: 48))) == "the button at 120,48 in its window")
    }

    // MARK: The pages a step is on (the real controller's walk, on a made-up tree)

    @Test func aNodesPagesAreEveryWebAreaAmongItsOwnParentsUpToTheWindow() throws {
        let window = FakeAccessibilityNode("AXWindow", in: FakeAccessibilityNode("AXApplication"))
        let bankAddress = try #require(URL(string: "https://bank.example.com/accounts"))
        let bankPage = FakeAccessibilityNode("AXWebArea", addressValue: bankAddress, in: FakeAccessibilityNode("AXGroup", in: window))
        let blankFrame = FakeAccessibilityNode("AXWebArea", addressValue: "about:blank", in: FakeAccessibilityNode("AXGroup", in: bankPage))
        let framedButton = FakeAccessibilityNode("AXButton", in: FakeAccessibilityNode("AXGroup", in: blankFrame))
        // A frame that isn't private is judged with the private page around it, never instead of it.
        #expect(FakeAccessibilityNode.pages(of: framedButton)
            == KitPageChain(readableAddresses: ["about:blank", "https://bank.example.com/accounts"]))
        #expect(FakeAccessibilityNode.pages(of: bankPage) == KitPageChain(readableAddresses: ["https://bank.example.com/accounts"]))
        // The browser's own controls and the Chrome kit's folder picker (a sheet on the window) are in no page.
        let toolbarButton = FakeAccessibilityNode("AXButton", in: FakeAccessibilityNode("AXToolbar", in: window))
        let goToFolderField = FakeAccessibilityNode("AXTextField", in: FakeAccessibilityNode("AXSheet", in: window))
        #expect(FakeAccessibilityNode.pages(of: toolbarButton) == .none)
        #expect(FakeAccessibilityNode.pages(of: goToFolderField) == .none)
        #expect(!FakeAccessibilityNode.pages(of: goToFolderField).isInsideWebContent)
        // A frame whose address can't be read is a page that can't be told, whatever the page around it reads.
        let unreadableFrame = FakeAccessibilityNode("AXWebArea", addressValue: "", in: FakeAccessibilityNode("AXGroup", in: bankPage))
        let unreadableFramesButton = FakeAccessibilityNode("AXButton", in: unreadableFrame)
        #expect(FakeAccessibilityNode.pages(of: unreadableFramesButton)
            == KitPageChain(readableAddresses: ["https://bank.example.com/accounts"], includesAPageThatCantBeTold: true))
        // Up to the cap the walk reaches the top; past it, what's further up is web content whose page can't be told.
        var deepNode = FakeAccessibilityNode("AXWebArea", addressValue: "https://news.example.com/")
        for _ in 1..<AccessibilityElementMatching.maximumAncestorDepthForPages {
            deepNode = FakeAccessibilityNode("AXGroup", in: deepNode)
        }
        #expect(FakeAccessibilityNode.pages(of: deepNode) == KitPageChain(readableAddresses: ["https://news.example.com/"]))
        let tooDeepNode = FakeAccessibilityNode("AXGroup", in: deepNode)
        #expect(FakeAccessibilityNode.pages(of: tooDeepNode) == KitPageChain(includesAPageThatCantBeTold: true))
        #expect(FakeAccessibilityNode.pages(of: tooDeepNode).isInsideWebContent)
    }

    @Test func aPagesAddressIsToldOnlyWhenItReadsAsAnAddress() throws {
        let pageURL = try #require(URL(string: "https://bank.example.com/accounts"))
        #expect(AccessibilityElementMatching.readablePageAddress(fromAccessibilityValue: pageURL) == "https://bank.example.com/accounts")
        #expect(AccessibilityElementMatching.readablePageAddress(fromAccessibilityValue: "chrome://extensions/") == "chrome://extensions/")
        #expect(AccessibilityElementMatching.readablePageAddress(fromAccessibilityValue: "about:blank") == "about:blank")
        let unreadableValues: [Any?] = [nil, "", "   ", "not an address", NSNumber(value: 1)]
        for unreadableValue in unreadableValues {
            #expect(AccessibilityElementMatching.readablePageAddress(fromAccessibilityValue: unreadableValue) == nil,
                    "\(String(describing: unreadableValue))")
        }
    }
}
