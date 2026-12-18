//
//  KitPageWindowRaiser.swift
//  elfhub
//
//  The fallback when a kit's hidden tab still came back short with the
//  extension's visibility helper: the run once more in a small window of
//  its own (shown apart), and, when that window is more than half covered by
//  other windows, lifting it above them with Accessibility's AXRaise on that
//  one window of the browser. The browser is never activated (no app is
//  brought to the front, nothing takes focus or the keyboard): AXRaise only
//  changes where the window sits. KitPageCodeRunner asks for it only on that
//  shown-apart run (`raisesWindowWhenCovered`), never otherwise.
//

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// A window on screen, as the window server lists it (front to back).
nonisolated struct KitPageOnScreenWindow: Equatable, Sendable {
    let processIdentifier: pid_t
    /// In global screen points, top-left origin (the window server's and
    /// Accessibility's, and the browser's own window bounds).
    let frame: CGRect
    /// 0 for ordinary windows; menus, the Dock and panels sit higher.
    let layer: Int
}

/// What the raiser needs from macOS (faked in tests). There is nothing here
/// that activates an app.
@MainActor
protocol KitPageWindowSystem: AnyObject {
    /// The windows on screen, front to back.
    func onScreenWindowsFrontToBack() -> [KitPageOnScreenWindow]
    /// AXRaise on the process's window whose frame is `windowFrame`
    /// (within `KitPageWindowRaiser.frameMatchTolerance`); false when no
    /// window matched or the action failed.
    func performRaiseAction(onWindowOf processIdentifier: pid_t, matching windowFrame: CGRect) -> Bool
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

    /// The ordinary windows in front of the browser's window at
    /// `windowFrame`, from a front-to-back list; nil when that window isn't
    /// on screen (minimized, closed, or its frame unknown).
    nonisolated static func windowsAbove(
        browserProcessIdentifier: pid_t, windowFrame: CGRect, in windowsFrontToBack: [KitPageOnScreenWindow]
    ) -> [CGRect]? {
        guard let windowIndex = windowsFrontToBack.firstIndex(where: {
            $0.processIdentifier == browserProcessIdentifier && $0.layer == 0 && frame($0.frame, matches: windowFrame)
        }) else { return nil }
        // Menus, the Dock and panels float above every app's windows: raising
        // the browser's window would never put it above them.
        return windowsFrontToBack[..<windowIndex].filter { $0.layer == 0 }.map(\.frame)
    }

    /// Whether the browser's window at `windowFrame` is more than half
    /// covered now (false when it isn't on screen).
    func isCovered(browserProcessIdentifier: pid_t, windowFrame: CGRect) -> Bool {
        guard let windowsAbove = Self.windowsAbove(
            browserProcessIdentifier: browserProcessIdentifier, windowFrame: windowFrame,
            in: windowSystem.onScreenWindowsFrontToBack()
        ) else { return false }
        return Self.isCovered(windowFrame: windowFrame, windowsAbove: windowsAbove)
    }

    /// AXRaise on that one window of the browser; never activates it.
    @discardableResult
    func raise(browserProcessIdentifier: pid_t, windowFrame: CGRect) -> Bool {
        windowSystem.performRaiseAction(onWindowOf: browserProcessIdentifier, matching: windowFrame)
    }

    /// Raises the window only when it is more than half covered; true when
    /// it was raised.
    func raiseIfCovered(browserProcessIdentifier: pid_t, windowFrame: CGRect) -> Bool {
        guard isCovered(browserProcessIdentifier: browserProcessIdentifier, windowFrame: windowFrame) else { return false }
        return raise(browserProcessIdentifier: browserProcessIdentifier, windowFrame: windowFrame)
    }
}

/// The real window server and Accessibility. Needs elfhub's Accessibility
/// permission for the raise; without it the raise does nothing.
@MainActor
final class LiveKitPageWindowSystem: KitPageWindowSystem {
    func onScreenWindowsFrontToBack() -> [KitPageOnScreenWindow] {
        guard let windowInfoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return windowInfoList.compactMap { windowInfo in
            guard let processIdentifier = (windowInfo[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let boundsDictionary = windowInfo[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary) else { return nil }
            let layer = (windowInfo[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (windowInfo[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            // A window drawn fully transparent covers nothing.
            guard alpha > 0 else { return nil }
            return KitPageOnScreenWindow(processIdentifier: processIdentifier, frame: frame, layer: layer)
        }
    }

    func performRaiseAction(onWindowOf processIdentifier: pid_t, matching windowFrame: CGRect) -> Bool {
        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        var windowsValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(applicationElement, kAXWindowsAttribute as CFString, &windowsValue) == .success,
              let windowElements = windowsValue as? [AXUIElement] else { return false }
        for windowElement in windowElements {
            guard let elementFrame = Self.frame(of: windowElement),
                  KitPageWindowRaiser.frame(elementFrame, matches: windowFrame) else { continue }
            return AXUIElementPerformAction(windowElement, kAXRaiseAction as CFString) == .success
        }
        return false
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
