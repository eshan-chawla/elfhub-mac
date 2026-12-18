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
    var windowsFrontToBack: [KitPageOnScreenWindow] = []
    var raiseSucceeds = true
    /// Every call, in order: "list", or "raise <pid> <frame>".
    private(set) var calls: [String] = []

    func onScreenWindowsFrontToBack() -> [KitPageOnScreenWindow] {
        calls.append("list")
        return windowsFrontToBack
    }

    func performRaiseAction(onWindowOf processIdentifier: pid_t, matching windowFrame: CGRect) -> Bool {
        calls.append("raise \(processIdentifier) \(windowFrame)")
        return raiseSucceeds
    }
}

@MainActor
struct KitPageWindowRaiserTests {
    private static let smallWindow = CGRect(x: 1000, y: 400, width: 480, height: 640)
    private static let browserProcessIdentifier: pid_t = 100
    private static let usersAppProcessIdentifier: pid_t = 300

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

    @Test func onlyOrdinaryWindowsInFrontOfTheSmallWindowCountAsAboveIt() {
        let windows = [
            // The menu bar and a floating panel: no raise puts the browser's window above them.
            KitPageOnScreenWindow(processIdentifier: 1, frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), layer: 25),
            KitPageOnScreenWindow(processIdentifier: Self.usersAppProcessIdentifier, frame: CGRect(x: 900, y: 300, width: 800, height: 900), layer: 0),
            // The browser's frame as the window server has it, a point off the bounds the extension gave.
            KitPageOnScreenWindow(processIdentifier: Self.browserProcessIdentifier, frame: Self.smallWindow.offsetBy(dx: 1, dy: -1), layer: 0),
            // Behind it.
            KitPageOnScreenWindow(processIdentifier: 400, frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), layer: 0),
        ]
        #expect(KitPageWindowRaiser.windowsAbove(
            browserProcessIdentifier: Self.browserProcessIdentifier, windowFrame: Self.smallWindow, in: windows
        ) == [CGRect(x: 900, y: 300, width: 800, height: 900)])
        // Another app's window of the same size isn't the browser's; a browser window elsewhere isn't this one.
        #expect(KitPageWindowRaiser.windowsAbove(browserProcessIdentifier: 999, windowFrame: Self.smallWindow, in: windows) == nil)
        #expect(KitPageWindowRaiser.windowsAbove(
            browserProcessIdentifier: Self.browserProcessIdentifier, windowFrame: Self.smallWindow.offsetBy(dx: 200, dy: 0), in: windows
        ) == nil)
    }

    @Test func raisingNeverActivatesTheBrowser() throws {
        let windowSystem = FakeKitPageWindowSystem()
        windowSystem.windowsFrontToBack = [
            KitPageOnScreenWindow(processIdentifier: Self.usersAppProcessIdentifier, frame: CGRect(x: 800, y: 200, width: 1200, height: 1000), layer: 0),
            KitPageOnScreenWindow(processIdentifier: Self.browserProcessIdentifier, frame: Self.smallWindow, layer: 0),
        ]
        let raiser = KitPageWindowRaiser(windowSystem: windowSystem)
        // Covered: the one thing done to the browser is AXRaise on that window.
        #expect(raiser.raiseIfCovered(browserProcessIdentifier: Self.browserProcessIdentifier, windowFrame: Self.smallWindow))
        #expect(windowSystem.calls == ["list", "raise 100 \(Self.smallWindow)"])

        // In sight: nothing is raised.
        windowSystem.windowsFrontToBack.removeFirst()
        #expect(!raiser.raiseIfCovered(browserProcessIdentifier: Self.browserProcessIdentifier, windowFrame: Self.smallWindow))
        #expect(windowSystem.calls == ["list", "raise 100 \(Self.smallWindow)", "list"])
        // Not on screen (minimized, closed): nothing is raised either.
        windowSystem.windowsFrontToBack = []
        #expect(!raiser.raiseIfCovered(browserProcessIdentifier: Self.browserProcessIdentifier, windowFrame: Self.smallWindow))
        #expect(windowSystem.calls.filter { $0.hasPrefix("raise") }.count == 1)

        // The real one raises that window and nothing else: no app is activated or brought forward, no window is
        // made main or focused, and nothing is set through Accessibility.
        let raiserSource = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("elfhub/KitPageWindowRaiser.swift"),
            encoding: .utf8
        )
        for activatingCall in ["activate(", ".activate", "openApplication", "kAXFrontmostAttribute", "kAXMainAttribute",
                               "kAXFocusedAttribute", "AXUIElementSetAttributeValue", "makeKeyAndOrderFront", "orderFront", "NSRunningApplication"] {
            #expect(!raiserSource.contains(activatingCall), "KitPageWindowRaiser.swift uses \(activatingCall)")
        }
        #expect(raiserSource.components(separatedBy: "AXUIElementPerformAction(").count == 2)
        #expect(raiserSource.contains("AXUIElementPerformAction(windowElement, kAXRaiseAction as CFString)"))
    }
}
