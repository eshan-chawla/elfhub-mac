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
    var currentPageAddress: String? = "chrome://extensions/"
    var elementsByDomIdentifier: [String: KitFoundElement] = [:]
    var shownNamedElements: Set<KitNamedElement> = []
    var connectedBundleIdentifiers: Set<String> = []
    var pressesNatively = true
    /// Runs before each lookup, to change the screen while a step waits.
    var beforeEachLookup: (() -> Void)?

    private(set) var actions: [String] = []
    private(set) var secondsPaused = 0.0

    func hasAccessibilityPermission() -> Bool { hasAccessibility }
    func frontmostApplicationBundleIdentifier() -> String? { frontmostBundleIdentifier }
    func isScreenUnavailable() -> Bool { screenUnavailable }
    func isSecureEventInputActive() -> Bool { secureEventInputActive }
    func isFocusedElementSecureTextField() async -> Bool { focusedFieldIsSecure }
    func isApplicationPrivacyBlocked(_ bundleIdentifier: String) -> Bool { blockedBundleIdentifiers.contains(bundleIdentifier) }
    func isPrivateWebsite(host: String) -> Bool { privateHosts.contains(host) }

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

    func pressWithAccessibility(_ element: KitFoundElement) -> Bool {
        guard pressesNatively, !element.isInsideWebContent else { return false }
        actions.append("press")
        return true
    }

    func postKeyCombo(_ comboString: String) async -> Bool {
        actions.append("keys \(comboString)")
        return comboString != "hyper+z"
    }

    func typeText(_ text: String) async -> Bool {
        actions.append("type \(text)")
        return true
    }

    func isBrowserExtensionConnected(fromApplication bundleIdentifier: String) -> Bool {
        connectedBundleIdentifiers.contains(bundleIdentifier)
    }

    func pause(seconds: Double) async { secondsPaused += seconds }

    static func webElement(x: CGFloat = 100, onTop: Bool = true, toggleState: KitToggleState? = nil) -> KitFoundElement {
        KitFoundElement(
            frame: CGRect(x: x, y: 200, width: 40, height: 20), role: "AXCheckBox",
            isInsideWebContent: true, isOnTopAtItsCentre: onTop, toggleState: toggleState, handle: nil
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

    @Test func aPrivateWebsiteIsNeverOpened() async throws {
        let fakeScreen = FakeKitScreen()
        fakeScreen.privateHosts = ["bank.example.com"]
        let response = try await Self.perform(["open-url", "--app", Self.chrome, "https://bank.example.com/"], on: fakeScreen)
        #expect(!response.ok)
        #expect(fakeScreen.actions.isEmpty)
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
}
