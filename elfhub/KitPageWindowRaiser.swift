//
//  KitPageWindowRaiser.swift
//  elfhub
//
//  The fallback when a kit's hidden tab still came back short with the
//  extension's visibility helper: the run once more in a small window of
//  its own (shown apart), and, when that window is more than half covered by
//  other apps' windows, lifting it above them with Accessibility's AXRaise
//  on that one window of the browser. Only while the browser isn't the app
//  in front: AXRaise on a window of the app in front makes it that app's
//  key window, which would take the keyboard from the window the user types
//  in. The browser is never activated (no app is brought to the front):
//  AXRaise on a window of an app in the background only changes where the
//  window sits. The window is the browser's one whose frame and title are
//  the ones the extension gave, and only when exactly one matches.
//  KitPageCodeRunner asks for it only on that shown-apart run
//  (`raisesWindowWhenCovered`), never otherwise.
//

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// A window on screen, as the window server lists it (front to back).
nonisolated struct KitPageOnScreenWindow: Equatable, Sendable {
    let processIdentifier: pid_t
    /// The window server's number for it.
    let windowNumber: Int
    /// In global screen points, top-left origin (the window server's and
    /// Accessibility's, and the browser's own window bounds).
    let frame: CGRect
    /// 0 for ordinary windows; menus, the Dock and panels sit higher.
    let layer: Int
    /// Its title; nil when the window server doesn't give it (elfhub
    /// without Screen Recording).
    let title: String?
}

/// The small window of its own the extension says it opened for a page:
/// where it went, and its page's title (which the browser gives the
/// window); nil or empty when the extension didn't say.
nonisolated struct KitPageShownApartWindow: Equatable, Sendable {
    let frame: CGRect
    let title: String?

    /// The title to match a window by, when there is one.
    var matchableTitle: String? {
        guard let title, !title.isEmpty else { return nil }
        return title
    }
}

/// What the raiser needs from macOS (faked in tests). There is nothing here
/// that activates an app.
@MainActor
protocol KitPageWindowSystem: AnyObject {
    /// The app in front, nil when it can't be told.
    func frontmostApplicationProcessIdentifier() -> pid_t?
    /// The windows on screen, front to back.
    func onScreenWindowsFrontToBack() -> [KitPageOnScreenWindow]
    /// AXRaise on the process's one window whose frame is the window's
    /// (within `KitPageWindowRaiser.frameMatchTolerance`) and, when the
    /// window's title is known, whose title is that title; false when none
    /// or more than one matched, or the action failed.
    func performRaiseAction(onWindowOf processIdentifier: pid_t, matching window: KitPageShownApartWindow) -> Bool
}

@MainActor
final class KitPageWindowRaiser {
    /// How far the window server's frame may be from the browser's own
    /// bounds and still be that window.
    nonisolated static let frameMatchTolerance: CGFloat = 8

    private let windowSystem: KitPageWindowSystem

    init(windowSystem: KitPageWindowSystem) {
        self.windowSystem = windowSystem
    }

    /// Whether other windows cover more than half of the window (their
    /// overlap counted once where they overlap one another).
    nonisolated static func isCovered(windowFrame: CGRect, windowsAbove: [CGRect]) -> Bool {
        let windowArea = windowFrame.width * windowFrame.height
        guard windowArea > 0 else { return false }
        return coveredArea(of: windowFrame, by: windowsAbove) > windowArea / 2
    }

    /// The area of the window that the other windows cover, counting a
    /// point covered by several only once: the window is cut into cells at
    /// every edge of a cover, and each cell inside a cover is counted.
    nonisolated static func coveredArea(of windowFrame: CGRect, by windowsAbove: [CGRect]) -> CGFloat {
        let coveringParts = windowsAbove
            .map { $0.intersection(windowFrame) }
            .filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
        guard !coveringParts.isEmpty else { return 0 }
        let horizontalEdges = Array(Set(coveringParts.flatMap { [$0.minX, $0.maxX] })).sorted()
        let verticalEdges = Array(Set(coveringParts.flatMap { [$0.minY, $0.maxY] })).sorted()
        var coveredArea: CGFloat = 0
        for columnIndex in 0..<(horizontalEdges.count - 1) {
            for rowIndex in 0..<(verticalEdges.count - 1) {
                let cell = CGRect(
                    x: horizontalEdges[columnIndex], y: verticalEdges[rowIndex],
                    width: horizontalEdges[columnIndex + 1] - horizontalEdges[columnIndex],
                    height: verticalEdges[rowIndex + 1] - verticalEdges[rowIndex]
                )
                let cellCenter = CGPoint(x: cell.midX, y: cell.midY)
                if coveringParts.contains(where: { $0.contains(cellCenter) }) {
                    coveredArea += cell.width * cell.height
                }
            }
        }
        return coveredArea
    }

    /// Whether `frame` is the browser's window at `windowFrame`.
    nonisolated static func frame(_ frame: CGRect, matches windowFrame: CGRect) -> Bool {
        abs(frame.minX - windowFrame.minX) <= frameMatchTolerance
            && abs(frame.minY - windowFrame.minY) <= frameMatchTolerance
            && abs(frame.width - windowFrame.width) <= frameMatchTolerance
            && abs(frame.height - windowFrame.height) <= frameMatchTolerance
    }

    /// Whether a window with `candidateTitle` can be the small window: the
    /// same title when both are known; when either isn't, the frame alone
    /// decides (and must then pick out one window).
    nonisolated static func title(_ candidateTitle: String?, matches window: KitPageShownApartWindow) -> Bool {
        guard let wantedTitle = window.matchableTitle, let candidateTitle else { return true }
        return candidateTitle == wantedTitle
    }

    /// The browser's small window in a front-to-back list: its one ordinary
    /// window with that frame and title. Nil when none matches, or more
    /// than one does — a window is never guessed.
    nonisolated static func targetWindow(
        browserProcessIdentifier: pid_t, window: KitPageShownApartWindow, in windowsFrontToBack: [KitPageOnScreenWindow]
    ) -> KitPageOnScreenWindow? {
        let matchingWindows = windowsFrontToBack.filter {
            $0.processIdentifier == browserProcessIdentifier && $0.layer == 0
                && frame($0.frame, matches: window.frame) && title($0.title, matches: window)
        }
        return matchingWindows.count == 1 ? matchingWindows[0] : nil
    }

    /// Other apps' ordinary windows in front of the browser's small window,
    /// from a front-to-back list; nil when that window isn't on screen
    /// (minimized, closed, its frame unknown) or can't be told apart. The
    /// browser's own windows never count: lifting the small one above them
    /// would put it over the browser window the user is in.
    nonisolated static func windowsAbove(
        browserProcessIdentifier: pid_t, window: KitPageShownApartWindow, in windowsFrontToBack: [KitPageOnScreenWindow]
    ) -> [CGRect]? {
        guard let targetWindow = targetWindow(browserProcessIdentifier: browserProcessIdentifier, window: window, in: windowsFrontToBack),
              let windowIndex = windowsFrontToBack.firstIndex(of: targetWindow) else { return nil }
        // Menus, the Dock and panels float above every app's windows: raising
        // the browser's window would never put it above them.
        return windowsFrontToBack[..<windowIndex]
            .filter { $0.layer == 0 && $0.processIdentifier != browserProcessIdentifier }
            .map(\.frame)
    }

    /// Whether the browser's small window is more than half covered by other
    /// apps' windows now (false when it isn't on screen or can't be told
    /// apart).
    func isCovered(browserProcessIdentifier: pid_t, window: KitPageShownApartWindow) -> Bool {
        guard let windowsAbove = Self.windowsAbove(
            browserProcessIdentifier: browserProcessIdentifier, window: window,
            in: windowSystem.onScreenWindowsFrontToBack()
        ) else { return false }
        return Self.isCovered(windowFrame: window.frame, windowsAbove: windowsAbove)
    }

    /// Raises the browser's small window only while the browser isn't the
    /// app in front (raising a window of the app in front would make it the
    /// window with the keyboard) and when other apps' windows cover more
    /// than half of it: AXRaise on that one window, never activating the
    /// browser. True when it was raised.
    func raiseIfCovered(browserProcessIdentifier: pid_t, window: KitPageShownApartWindow) -> Bool {
        guard let frontmostProcessIdentifier = windowSystem.frontmostApplicationProcessIdentifier(),
              frontmostProcessIdentifier != browserProcessIdentifier else { return false }
        guard isCovered(browserProcessIdentifier: browserProcessIdentifier, window: window) else { return false }
        return windowSystem.performRaiseAction(onWindowOf: browserProcessIdentifier, matching: window)
    }
}

/// The real window server and Accessibility. Needs elfhub's Accessibility
/// permission for the raise; without it the raise does nothing.
@MainActor
final class LiveKitPageWindowSystem: KitPageWindowSystem {
    func frontmostApplicationProcessIdentifier() -> pid_t? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    func onScreenWindowsFrontToBack() -> [KitPageOnScreenWindow] {
        guard let windowInfoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return windowInfoList.compactMap { windowInfo in
            guard let processIdentifier = (windowInfo[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let windowNumber = (windowInfo[kCGWindowNumber as String] as? NSNumber)?.intValue,
                  let boundsDictionary = windowInfo[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary) else { return nil }
            let layer = (windowInfo[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (windowInfo[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            // A window drawn fully transparent covers nothing.
            guard alpha > 0 else { return nil }
            return KitPageOnScreenWindow(
                processIdentifier: processIdentifier, windowNumber: windowNumber, frame: frame, layer: layer,
                title: windowInfo[kCGWindowName as String] as? String
            )
        }
    }

    func performRaiseAction(onWindowOf processIdentifier: pid_t, matching window: KitPageShownApartWindow) -> Bool {
        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        var windowsValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(applicationElement, kAXWindowsAttribute as CFString, &windowsValue) == .success,
              let windowElements = windowsValue as? [AXUIElement] else { return false }
        let matchingWindowElements = windowElements.filter { windowElement in
            guard let elementFrame = Self.frame(of: windowElement),
                  KitPageWindowRaiser.frame(elementFrame, matches: window.frame) else { return false }
            return KitPageWindowRaiser.title(Self.title(of: windowElement), matches: window)
        }
        // Exactly one: a window that can't be told apart is never raised.
        guard matchingWindowElements.count == 1, let windowElement = matchingWindowElements.first else { return false }
        return AXUIElementPerformAction(windowElement, kAXRaiseAction as CFString) == .success
    }

    private static func title(of windowElement: AXUIElement) -> String? {
        var titleValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(windowElement, kAXTitleAttribute as CFString, &titleValue) == .success else { return nil }
        return titleValue as? String
    }

    private static func frame(of windowElement: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(windowElement, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(windowElement, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: position, size: size)
    }
}
