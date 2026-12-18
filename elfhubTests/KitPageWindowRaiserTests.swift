//
//  KitPageWindowRaiserTests.swift
//  elfhubTests
//
//  The fallback for a kit's small page window that ends up behind other
//  windows: when it counts as covered, and that lifting it is AXRaise on
//  that one window, never activating the browser. The window server and
//  Accessibility are a fake; nothing on this Mac is read or moved.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
private final class FakeKitPageWindowSystem: KitPageWindowSystem {
    var frontmostProcessIdentifier: pid_t? = 300
    var windowsFrontToBack: [KitPageOnScreenWindow] = []
    var raiseSucceeds = true
    /// Every call, in order: "front", "list", or "raise <pid> <frame> <title>".
    private(set) var calls: [String] = []

    func frontmostApplicationProcessIdentifier() -> pid_t? {
        calls.append("front")
        return frontmostProcessIdentifier
    }

    func onScreenWindowsFrontToBack() -> [KitPageOnScreenWindow] {
        calls.append("list")
        return windowsFrontToBack
    }

    func performRaiseAction(onWindowOf processIdentifier: pid_t, matching window: KitPageShownApartWindow) -> Bool {
        calls.append("raise \(processIdentifier) \(window.frame) \(window.title ?? "-")")
        return raiseSucceeds
    }
}

@MainActor
struct KitPageWindowRaiserTests {
    private static let smallWindow = CGRect(x: 1000, y: 400, width: 480, height: 640)
    private static let invitationsTitle = "Invitations | LinkedIn"
    private static let shownApartWindow = KitPageShownApartWindow(frame: smallWindow, title: invitationsTitle)
    private static let browserProcessIdentifier: pid_t = 100
    private static let usersAppProcessIdentifier: pid_t = 300

    private static func window(
        _ processIdentifier: pid_t, _ frame: CGRect, layer: Int = 0, number: Int = 0, title: String? = nil
    ) -> KitPageOnScreenWindow {
        KitPageOnScreenWindow(processIdentifier: processIdentifier, windowNumber: number, frame: frame, layer: layer, title: title)
    }
    @Test func aHalfCoveredWindowCountsAsCovered() {
        let window = Self.smallWindow
        #expect(!KitPageWindowRaiser.isCovered(windowFrame: window, windowsAbove: []))
        // Exactly half isn't more than half; a little more is.
        #expect(!KitPageWindowRaiser.isCovered(windowFrame: window, windowsAbove: [CGRect(x: 1000, y: 400, width: 240, height: 640)]))
        #expect(KitPageWindowRaiser.isCovered(windowFrame: window, windowsAbove: [CGRect(x: 1000, y: 400, width: 250, height: 640)]))
        // A big window over all of it.
        #expect(KitPageWindowRaiser.isCovered(windowFrame: window, windowsAbove: [CGRect(x: 0, y: 0, width: 2560, height: 1440)]))
        // Windows elsewhere on screen cover nothing of it.
        #expect(!KitPageWindowRaiser.isCovered(windowFrame: window, windowsAbove: [
            CGRect(x: 0, y: 0, width: 900, height: 1440), CGRect(x: 1500, y: 0, width: 500, height: 300),
        ]))
        // Two windows that overlap each other are counted once where they overlap: 40% inside 40% is 40%…
        let leftTwoFifths = CGRect(x: 1000, y: 400, width: 192, height: 640)
        #expect(!KitPageWindowRaiser.isCovered(windowFrame: window, windowsAbove: [leftTwoFifths, leftTwoFifths.insetBy(dx: 20, dy: 20)]))
        // …while two that overlap a little add up to more than half (1000–1288 of 1000–1480: 60%).
        #expect(KitPageWindowRaiser.isCovered(windowFrame: window, windowsAbove: [leftTwoFifths, leftTwoFifths.offsetBy(dx: 96, dy: 0)]))
        #expect(abs(KitPageWindowRaiser.coveredArea(of: window, by: [leftTwoFifths, leftTwoFifths.offsetBy(dx: 96, dy: 0)]) - 288 * 640) < 0.001)
        // A window of no size covers nothing, and a window of no size is never covered.
        #expect(!KitPageWindowRaiser.isCovered(windowFrame: window, windowsAbove: [CGRect(x: 1000, y: 400, width: 0, height: 640)]))
        #expect(!KitPageWindowRaiser.isCovered(windowFrame: .zero, windowsAbove: [window]))
    }

    @Test func onlyOtherAppsOrdinaryWindowsInFrontOfTheSmallWindowCountAsAboveIt() {
        let windows = [
            // The menu bar and a floating panel: no raise puts the browser's window above them.
            Self.window(1, CGRect(x: 0, y: 0, width: 2560, height: 1440), layer: 25, number: 1),
            Self.window(Self.usersAppProcessIdentifier, CGRect(x: 900, y: 300, width: 800, height: 900), number: 2),
            // The browser's own big window in front of its small one: the user's own browser window, never counted as
            // covering (lifting the small one above it would put a window of the browser over the one they use).
            Self.window(Self.browserProcessIdentifier, CGRect(x: 0, y: 0, width: 2560, height: 1440), number: 3, title: "Feed | LinkedIn"),
            // The browser's frame as the window server has it, a point off the bounds the extension gave.
            Self.window(Self.browserProcessIdentifier, Self.smallWindow.offsetBy(dx: 1, dy: -1), number: 4, title: Self.invitationsTitle),
            // Behind it.
            Self.window(400, CGRect(x: 0, y: 0, width: 2560, height: 1440), number: 5),
        ]
        #expect(KitPageWindowRaiser.windowsAbove(
            browserProcessIdentifier: Self.browserProcessIdentifier, window: Self.shownApartWindow, in: windows
        ) == [CGRect(x: 900, y: 300, width: 800, height: 900)])
        // Another app's window of the same size isn't the browser's; a browser window elsewhere isn't this one.
        #expect(KitPageWindowRaiser.windowsAbove(browserProcessIdentifier: 999, window: Self.shownApartWindow, in: windows) == nil)
        #expect(KitPageWindowRaiser.windowsAbove(
            browserProcessIdentifier: Self.browserProcessIdentifier,
            window: KitPageShownApartWindow(frame: Self.smallWindow.offsetBy(dx: 200, dy: 0), title: Self.invitationsTitle), in: windows
        ) == nil)
    }

    @Test func theSmallWindowIsFoundByItsTitleAsWellAsItsFrameAndNeverGuessed() {
        // Two browser windows of that size and place: the one with the page's title is the small window.
        let lookalike = Self.window(Self.browserProcessIdentifier, Self.smallWindow, number: 7, title: "Messaging | LinkedIn")
        let smallOne = Self.window(Self.browserProcessIdentifier, Self.smallWindow, number: 8, title: Self.invitationsTitle)
        let cover = Self.window(Self.usersAppProcessIdentifier, CGRect(x: 0, y: 0, width: 2560, height: 1440), number: 2)
        #expect(KitPageWindowRaiser.targetWindow(
            browserProcessIdentifier: Self.browserProcessIdentifier, window: Self.shownApartWindow, in: [lookalike, cover, smallOne]
        )?.windowNumber == 8)
        // A window of the right frame with another title isn't it, however close.
        #expect(KitPageWindowRaiser.targetWindow(
            browserProcessIdentifier: Self.browserProcessIdentifier, window: Self.shownApartWindow, in: [lookalike, cover]
        ) == nil)
        // When titles can't be read (no Screen Recording), only one window of that frame may be it; two are a guess.
        let untitledFirst = Self.window(Self.browserProcessIdentifier, Self.smallWindow, number: 7)
        let untitledSecond = Self.window(Self.browserProcessIdentifier, Self.smallWindow, number: 8)
        #expect(KitPageWindowRaiser.targetWindow(
            browserProcessIdentifier: Self.browserProcessIdentifier, window: Self.shownApartWindow, in: [untitledFirst, cover]
        )?.windowNumber == 7)
        #expect(KitPageWindowRaiser.targetWindow(
            browserProcessIdentifier: Self.browserProcessIdentifier, window: Self.shownApartWindow, in: [untitledFirst, cover, untitledSecond]
        ) == nil)
        // Two with the same title and frame: no guess either.
        #expect(KitPageWindowRaiser.targetWindow(
            browserProcessIdentifier: Self.browserProcessIdentifier, window: Self.shownApartWindow,
            in: [smallOne, Self.window(Self.browserProcessIdentifier, Self.smallWindow, number: 9, title: Self.invitationsTitle)]
        ) == nil)
    }

    @Test func raisingNeverActivatesTheBrowser() {
        let windowSystem = FakeKitPageWindowSystem()
        windowSystem.windowsFrontToBack = [
            Self.window(Self.usersAppProcessIdentifier, CGRect(x: 800, y: 200, width: 1200, height: 1000), number: 2),
            Self.window(Self.browserProcessIdentifier, Self.smallWindow, number: 4, title: Self.invitationsTitle),
        ]
        let raiser = KitPageWindowRaiser(windowSystem: windowSystem)
        // Covered while another app is in front: the one thing done to the browser is AXRaise on that window.
        #expect(raiser.raiseIfCovered(browserProcessIdentifier: Self.browserProcessIdentifier, window: Self.shownApartWindow))
        #expect(windowSystem.calls == ["front", "list", "raise 100 \(Self.smallWindow) \(Self.invitationsTitle)"])

        // The browser is the app in front (the user is typing in another of its windows): raising one of its windows
        // would make it the window that has the keyboard, so nothing is raised, and the windows aren't even read.
        windowSystem.frontmostProcessIdentifier = Self.browserProcessIdentifier
        #expect(!raiser.raiseIfCovered(browserProcessIdentifier: Self.browserProcessIdentifier, window: Self.shownApartWindow))
        #expect(windowSystem.calls.suffix(1) == ["front"])
        // Nor when the app in front can't be told.
        windowSystem.frontmostProcessIdentifier = nil
        #expect(!raiser.raiseIfCovered(browserProcessIdentifier: Self.browserProcessIdentifier, window: Self.shownApartWindow))
        #expect(windowSystem.calls.filter { $0.hasPrefix("raise") }.count == 1)
        windowSystem.frontmostProcessIdentifier = Self.usersAppProcessIdentifier

        // Covered only by the browser's own windows: not covered.
        windowSystem.windowsFrontToBack[0] = Self.window(
            Self.browserProcessIdentifier, CGRect(x: 800, y: 200, width: 1200, height: 1000), number: 3, title: "Feed | LinkedIn")
        #expect(!raiser.raiseIfCovered(browserProcessIdentifier: Self.browserProcessIdentifier, window: Self.shownApartWindow))
        // In sight: nothing is raised.
        windowSystem.windowsFrontToBack.removeFirst()
        #expect(!raiser.raiseIfCovered(browserProcessIdentifier: Self.browserProcessIdentifier, window: Self.shownApartWindow))
        // Not on screen (minimized, closed): nothing is raised either.
        windowSystem.windowsFrontToBack = []
        #expect(!raiser.raiseIfCovered(browserProcessIdentifier: Self.browserProcessIdentifier, window: Self.shownApartWindow))
        #expect(windowSystem.calls.filter { $0.hasPrefix("raise") }.count == 1)
        // Whatever happened, nothing but reading the app in front, the window list and AXRaise was asked of the Mac.
        #expect(windowSystem.calls.allSatisfy { $0 == "front" || $0 == "list" || $0.hasPrefix("raise ") })
    }
}
