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
    var currentPageAddress: String? = "chrome://extensions/"
    var elementsByDomIdentifier: [String: KitFoundElement] = [:]
    var shownNamedElements: Set<KitNamedElement> = []
    var connectedBundleIdentifiers: Set<String> = []
    var userScriptsAllowedBundleIdentifiers: Set<String> = []
    var pressesNatively = true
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

    func findElement(_ locator: KitElementLocator, inApplication bundleIdentifier: String) -> KitFoundElement? {
        beforeEachLookup?()
        if let windowPoint = locator.windowPoint {
            return elementsByWindowPoint["\(Int(windowPoint.x)),\(Int(windowPoint.y))"]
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

    static func webElement(
        x: CGFloat = 100, onTop: Bool = true, toggleState: KitToggleState? = nil, pageAddress: String? = "chrome://extensions/"
    ) -> KitFoundElement {
        KitFoundElement(
            frame: CGRect(x: x, y: 200, width: 40, height: 20), role: "AXCheckBox",
            isInsideWebContent: true, pageAddress: pageAddress, isOnTopAtItsCentre: onTop, toggleState: toggleState, handle: nil
        )
    }
}

/// A node of a made-up Accessibility tree, for the real controller's rule
/// of which page an element or the keyboard focus is in.
private final class FakeAccessibilityNode {
    let role: String
    let parent: FakeAccessibilityNode?

    init(_ role: String, in parent: FakeAccessibilityNode? = nil) {
        self.role = role
        self.parent = parent
    }

    static func enclosingWebArea(of node: FakeAccessibilityNode) -> FakeAccessibilityNode? {
        AccessibilityElementMatching.enclosingWebArea(of: node, parent: { $0.parent }, isWebArea: { $0.role == "AXWebArea" })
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

    // MARK: Clicks

    @Test func aPageElementIsClickedWithTheRealPointerAtItsCentre() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.elementsByDomIdentifier["devMode"] = FakeKitScreen.webElement()
        let response = try await Self.perform(["click", "--app", Self.chrome, "--dom-id", "devMode"], on: fakeScreen)
        #expect(response.ok)
        // Never AXPress on web content: it can report success without
        // running the page's handlers.
        #expect(fakeScreen.actions == ["pointer click at 120,210"])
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
        let response = try await Self.perform(["open-app", "--app", "com.apple.iWork.Numbers"], on: fakeScreen)
        #expect(response.ok)
        #expect(fakeScreen.actions == ["open app com.apple.iWork.Numbers"])
        #expect(fakeScreen.frontmostBundleIdentifier == "com.apple.iWork.Numbers")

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

    // MARK: The page a step is on (the real controller's rule, on a made-up tree)

    @Test func aStepsPageIsTheOneTheKeyboardFocusIsInElseTheMainWindowsFirstPage() {
        let window = FakeAccessibilityNode("AXWindow")
        let mainPage = FakeAccessibilityNode("AXWebArea", in: FakeAccessibilityNode("AXGroup", in: window))
        let sidePanelPage = FakeAccessibilityNode("AXWebArea", in: FakeAccessibilityNode("AXGroup", in: window))
        let sidePanelField = FakeAccessibilityNode("AXTextField", in: FakeAccessibilityNode("AXGroup", in: sidePanelPage))
        let addressBar = FakeAccessibilityNode("AXTextField", in: FakeAccessibilityNode("AXToolbar", in: window))
        // The Chrome kit's folder picker: a sheet on the window, in no page.
        let goToFolderField = FakeAccessibilityNode("AXTextField", in: FakeAccessibilityNode("AXSheet", in: window))
        func focusedPage(_ focusedNode: FakeAccessibilityNode?) -> FakeAccessibilityNode? {
            AccessibilityElementMatching.focusedPageWebArea(
                focusedNode: focusedNode, parent: { $0.parent }, isWebArea: { $0.role == "AXWebArea" },
                mainWindowFirstWebArea: { mainPage }
            )
        }
        #expect(focusedPage(sidePanelField) === sidePanelPage)
        // Focus in no page: the window's page is the one showing, so chrome://extensions/ is still told with the picker open.
        #expect(focusedPage(goToFolderField) === mainPage)
        #expect(focusedPage(addressBar) === mainPage)
        #expect(focusedPage(nil) === mainPage)
    }

    @Test func anElementsPageIsTheNearestWebAreaAmongItsOwnParents() throws {
        let window = FakeAccessibilityNode("AXWindow")
        let page = FakeAccessibilityNode("AXWebArea", in: FakeAccessibilityNode("AXGroup", in: window))
        let framedPage = FakeAccessibilityNode("AXWebArea", in: FakeAccessibilityNode("AXGroup", in: page))
        let framedButton = FakeAccessibilityNode("AXButton", in: FakeAccessibilityNode("AXGroup", in: framedPage))
        let toolbarButton = FakeAccessibilityNode("AXButton", in: FakeAccessibilityNode("AXToolbar", in: window))
        #expect(FakeAccessibilityNode.enclosingWebArea(of: framedButton) === framedPage)
        #expect(FakeAccessibilityNode.enclosingWebArea(of: page) === page)
        #expect(FakeAccessibilityNode.enclosingWebArea(of: toolbarButton) == nil)
        // No further up than the walk looks.
        var deepNode = page
        for _ in 0..<AccessibilityElementLocator.maximumAncestorDepthForWebArea {
            deepNode = FakeAccessibilityNode("AXGroup", in: deepNode)
        }
        #expect(FakeAccessibilityNode.enclosingWebArea(of: deepNode) == nil)
        #expect(FakeAccessibilityNode.enclosingWebArea(of: try #require(deepNode.parent)) === page)
    }
}
