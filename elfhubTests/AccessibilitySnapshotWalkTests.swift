//
//  AccessibilitySnapshotWalkTests.swift
//  elfhubTests
//
//  How the controls list is gathered from a window's Accessibility tree,
//  tested on a fake tree (never a real app): in a browser the page is
//  walked first and deeper than the window, once, and the browser's own
//  controls after it; other apps keep the plain window walk; links keep
//  only web addresses; the element and time limits stop the walk; a page
//  control outside the page's area on screen (under the toolbar) isn't
//  listed.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

struct AccessibilitySnapshotWalkTests {

    /// A fake Accessibility node: a role, a title, a frame and children.
    final class FakeNode {
        let role: String
        let title: String
        let frame: CGRect
        var children: [FakeNode]

        init(role: String, title: String = "", frame: CGRect = CGRect(x: 0, y: 0, width: 10, height: 10), children: [FakeNode] = []) {
            self.role = role
            self.title = title
            self.frame = frame
            self.children = children
        }
    }

    /// A clock that moves only when a node is read, so time limits are exact.
    final class FakeClock {
        var now: TimeInterval = 0
        let secondsPerRead: TimeInterval
        init(secondsPerRead: TimeInterval = 0) { self.secondsPerRead = secondsPerRead }
    }

    private func makeWalker(fakeClock: FakeClock = FakeClock()) -> AccessibilityTreeWalker<FakeNode> {
        AccessibilityTreeWalker<FakeNode>(
            readNode: { node in
                fakeClock.now += fakeClock.secondsPerRead
                return AccessibilityWalkedNode(
                    role: node.role,
                    element: AccessibilitySnapshotElement(
                        role: node.role,
                        title: node.title,
                        value: nil,
                        frameInCoreGraphicsGlobalCoordinates: node.frame,
                        isEnabled: true,
                        isSecureTextField: false
                    ),
                    children: node.children
                )
            },
            isSameNode: { firstNode, secondNode in firstNode === secondNode },
            currentTime: { fakeClock.now }
        )
    }

    private func button(_ title: String) -> FakeNode { FakeNode(role: "AXButton", title: title) }

    private func titles(_ result: AccessibilityTreeWalkResult) -> [String] {
        result.elements.compactMap { $0.title }.filter { !$0.isEmpty }
    }

    /// window → [toolbar → buttons, group → group → web area → page controls]
    private func makeBrowserWindow(pageControls: [FakeNode]) -> (window: FakeNode, webArea: FakeNode) {
        let webArea = FakeNode(role: "AXWebArea", frame: CGRect(x: 0, y: 100, width: 1000, height: 700), children: pageControls)
        let toolbar = FakeNode(role: "AXToolbar", children: [button("Back"), button("Reload")])
        let window = FakeNode(role: "AXWindow", children: [
            toolbar,
            FakeNode(role: "AXGroup", children: [FakeNode(role: "AXGroup", children: [webArea])]),
        ])
        return (window, webArea)
    }

    @Test func aBrowsersPageIsWalkedBeforeItsToolbar() {
        let (window, _) = makeBrowserWindow(pageControls: [button("Buy now"), button("Add to cart")])
        let result = makeWalker().walk(windowNode: window, isBrowser: true)
        #expect(titles(result) == ["Buy now", "Add to cart", "Back", "Reload"])
        #expect(!result.wasTruncated)
    }

    @Test func thePageIsReadDeeperThanTheWindowLimit() {
        var deepestNode = button("Deep control")
        for _ in 0..<19 { deepestNode = FakeNode(role: "AXGroup", children: [deepestNode]) }
        let (window, _) = makeBrowserWindow(pageControls: [deepestNode])
        let result = makeWalker().walk(windowNode: window, isBrowser: true)
        #expect(titles(result).contains("Deep control"))
    }

    @Test func theWebAreaIsNotWalkedTwice() {
        let (window, _) = makeBrowserWindow(pageControls: [button("Buy now"), button("Add to cart")])
        let result = makeWalker().walk(windowNode: window, isBrowser: true)
        #expect(titles(result).filter { $0 == "Buy now" }.count == 1)
        #expect(titles(result).filter { $0 == "Add to cart" }.count == 1)
        // The web area itself is listed once, by the page part only.
        #expect(result.elements.filter { $0.role == "AXWebArea" }.count == 1)
    }

    @Test func theLargestWebAreaIsThePage() {
        let sidePanel = FakeNode(role: "AXWebArea", frame: CGRect(x: 1000, y: 100, width: 200, height: 300), children: [button("Panel button")])
        let page = FakeNode(role: "AXWebArea", frame: CGRect(x: 0, y: 100, width: 1000, height: 700), children: [button("Page button")])
        let window = FakeNode(role: "AXWindow", children: [button("Back"), sidePanel, page])
        let result = makeWalker().walk(windowNode: window, isBrowser: true)
        #expect(titles(result).first == "Page button")
        #expect(titles(result).contains("Panel button"))
    }

    @Test func nonBrowsersKeepTheWindowWalk() {
        var deepestNode = button("Deep control")
        for _ in 0..<19 { deepestNode = FakeNode(role: "AXGroup", children: [deepestNode]) }
        let (window, _) = makeBrowserWindow(pageControls: [button("Buy now"), deepestNode])
        let result = makeWalker().walk(windowNode: window, isBrowser: false)
        // Window order (toolbar first), the web area itself listed, the deep control cut off by depth 12.
        #expect(titles(result) == ["Back", "Reload", "Buy now"])
        #expect(result.elements.contains { $0.role == "AXWebArea" })
    }

    @Test func linkAddressesAreKeptOnlyForWebAddresses() {
        #expect(AccessibilitySnapshotter.webAddressText(from: URL(string: "https://example.com/a?b=1")!) == "https://example.com/a?b=1")
        #expect(AccessibilitySnapshotter.webAddressText(from: "http://example.com") == "http://example.com")
        #expect(AccessibilitySnapshotter.webAddressText(from: URL(string: "file:///etc/passwd")!) == nil)
        #expect(AccessibilitySnapshotter.webAddressText(from: "javascript:alert(1)") == nil)
        #expect(AccessibilitySnapshotter.webAddressText(from: 42) == nil)
        #expect(AccessibilitySnapshotter.webAddressText(from: nil) == nil)
    }

    @Test func theElementLimitsStopTheWalk() {
        let manyControls = (0..<2_000).map { button("Control \($0)") }
        let (window, _) = makeBrowserWindow(pageControls: manyControls)
        let result = makeWalker().walk(windowNode: window, isBrowser: true)
        // 1,200 visited in the page part: the web area itself plus 1,199 controls.
        #expect(titles(result).filter { $0.hasPrefix("Control ") }.count == 1_199)
        #expect(result.wasTruncated)
    }

    @Test func thePageDeadlineStopsThePageWalk() {
        let page = FakeNode(role: "AXWebArea", frame: CGRect(x: 0, y: 100, width: 1000, height: 700),
                            children: (0..<50).map { button("Control \($0)") })
        let window = FakeNode(role: "AXWindow", children: [page, FakeNode(role: "AXToolbar", children: [button("Back")])])
        // 1/16 s per read (exact in binary): the search reads 2 nodes and passes its 0.1 s,
        // the page part reads the web area and 2 controls before 0.3 s passes.
        let result = makeWalker(fakeClock: FakeClock(secondsPerRead: 0.0625)).walk(windowNode: window, isBrowser: true)
        #expect(titles(result).filter { $0.hasPrefix("Control ") }.count == 2)
        #expect(result.wasTruncated)
    }

    @Test func aSlowWebAreaSearchFallsBackToThePlainWalk() {
        let page = FakeNode(role: "AXWebArea", frame: CGRect(x: 0, y: 100, width: 1000, height: 700), children: [button("Page button")])
        let toolbarButtons = (0..<10).map { button("Button \($0)") }
        let window = FakeNode(role: "AXWindow", children: toolbarButtons + [FakeNode(role: "AXGroup", children: [page])])
        // The search reads 2 nodes (0.125 s) and gives up before reaching the page; the plain walk then
        // gets a fresh 0.3 s: it reads the window and 4 buttons before time runs out.
        let result = makeWalker(fakeClock: FakeClock(secondsPerRead: 0.0625)).walk(windowNode: window, isBrowser: true)
        #expect(titles(result) == ["Button 0", "Button 1", "Button 2", "Button 3"])
        #expect(result.wasTruncated)
    }

    // MARK: - Page controls outside the page's area on screen

    private let capture = CompanionScreenCapture(
        imageData: Data(),
        label: "user's screen",
        isCursorScreen: true,
        displayWidthInPoints: 1440,
        displayHeightInPoints: 900,
        displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        screenshotWidthInPixels: 1440,
        screenshotHeightInPixels: 900,
        displayID: CGMainDisplayID()
    )

    @Test func theWalkGivesThePagesFrame() {
        let (window, webArea) = makeBrowserWindow(pageControls: [button("Buy now")])
        #expect(makeWalker().walk(windowNode: window, isBrowser: true).pageFrameInCoreGraphicsGlobalCoordinates == webArea.frame)
        #expect(makeWalker().walk(windowNode: window, isBrowser: false).pageFrameInCoreGraphicsGlobalCoordinates == nil)
    }

    @Test func aPageControlScrolledUnderTheBrowsersToolbarIsNotListed() {
        // The page starts at y 100; the band above it (inside the window) is the tab strip and toolbar,
        // so a click on a page control centred there would land on the browser's own controls.
        let underTheToolbar = FakeNode(role: "AXButton", title: "Under the toolbar", frame: CGRect(x: 300, y: 60, width: 80, height: 20))
        let onThePage = FakeNode(role: "AXButton", title: "On the page", frame: CGRect(x: 300, y: 300, width: 80, height: 20))
        let webArea = FakeNode(role: "AXWebArea", frame: CGRect(x: 0, y: 100, width: 1000, height: 700), children: [underTheToolbar, onThePage])
        let toolbar = FakeNode(role: "AXToolbar", children: [
            FakeNode(role: "AXButton", title: "Back", frame: CGRect(x: 10, y: 60, width: 30, height: 20)),
        ])
        let window = FakeNode(role: "AXWindow", children: [toolbar, FakeNode(role: "AXGroup", children: [webArea])])
        let walkResult = makeWalker().walk(windowNode: window, isBrowser: true)
        let snapshot = AccessibilitySnapshot(
            applicationName: "Chrome",
            windowTitle: "Shop",
            walkResult: walkResult,
            windowFrame: CGRect(x: 0, y: 0, width: 1000, height: 800)
        )
        let text = AccessibilitySnapshotFormatter.promptText(for: snapshot, screenCapture: capture, convention: .imagePixels, fenceMarker: "f00d")
        #expect(text.contains("“On the page”"))
        #expect(!text.contains("Under the toolbar"))
        // The browser's own controls there keep the window's rule.
        #expect(text.contains("“Back”"))
    }

    @Test func theWindowPartIsCutAtTheRemainingElementBudget() {
        let page = FakeNode(role: "AXWebArea", frame: CGRect(x: 0, y: 100, width: 1000, height: 700),
                            children: (0..<1_199).map { button("Control \($0)") })
        let toolbar = FakeNode(role: "AXToolbar", children: (0..<500).map { button("Toolbar \($0)") })
        let window = FakeNode(role: "AXWindow", children: [page, toolbar])
        let result = makeWalker().walk(windowNode: window, isBrowser: true)
        // Page part: 1,200 visited. Window part: the 300 left of 1,500 (the window, the toolbar, 298 buttons).
        #expect(result.elements.count == 1_500)
        #expect(titles(result).filter { $0.hasPrefix("Toolbar ") }.count == 298)
        #expect(result.wasTruncated)
    }
}
