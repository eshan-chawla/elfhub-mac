//
//  ComputerUseDisplayFollowing.swift
//  elfhub
//
//  A run follows its app to whichever display the app's window is on: each
//  screenshot is taken of the display holding most of the front window
//  (the one the run started on when there's no window to follow, or it's
//  elfhub's own or an app kept private). Every display's screenshot goes
//  through the same capture, so blocklisted apps and private websites are
//  left out on each. The round after a move tells the agent so.
//

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// A display, in Core Graphics global coordinates (top-left origin).
struct ComputerUseDisplay: Equatable {
    let identifier: CGDirectDisplayID
    let frameInCoreGraphicsGlobalCoordinates: CGRect
}

enum ComputerUseDisplayChoice {
    /// Said with the screenshot of the round after the run moved displays.
    static let movedToAnotherDisplayNote = "the app's window is now on another screen; this screenshot is of that one."

    /// The display holding most of the window; `pinnedDisplayIdentifier`
    /// when there's no window, or it's on no display.
    static func displayIdentifier(
        forWindowFrame windowFrame: CGRect?,
        displays: [ComputerUseDisplay],
        pinnedDisplayIdentifier: CGDirectDisplayID
    ) -> CGDirectDisplayID {
        guard let windowFrame, !windowFrame.isEmpty else { return pinnedDisplayIdentifier }
        var bestDisplayIdentifier = pinnedDisplayIdentifier
        var bestOverlapArea: CGFloat = 0
        for display in displays {
            let overlap = display.frameInCoreGraphicsGlobalCoordinates.intersection(windowFrame)
            guard !overlap.isNull else { continue }
            let overlapArea = overlap.width * overlap.height
            // Strictly more, so a tie keeps the display already in use.
            if overlapArea > bestOverlapArea
                || (overlapArea == bestOverlapArea && overlapArea > 0 && display.identifier == pinnedDisplayIdentifier) {
                bestOverlapArea = overlapArea
                bestDisplayIdentifier = display.identifier
            }
        }
        return bestDisplayIdentifier
    }

    /// The displays connected now.
    @MainActor
    static func connectedDisplays() -> [ComputerUseDisplay] {
        var displayCount: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else { return [] }
        var displayIdentifiers = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        guard CGGetActiveDisplayList(displayCount, &displayIdentifiers, &displayCount) == .success else { return [] }
        return displayIdentifiers.prefix(Int(displayCount)).map { displayIdentifier in
            ComputerUseDisplay(identifier: displayIdentifier, frameInCoreGraphicsGlobalCoordinates: CGDisplayBounds(displayIdentifier))
        }
    }

    /// The front app's focused window frame, when it may be followed: not
    /// elfhub's own, not an app kept private. Read off the main thread.
    @MainActor
    static func frontmostWindowFrameToFollow() async -> CGRect? {
        guard AXIsProcessTrusted(), let frontmostApplication = NSWorkspace.shared.frontmostApplication,
              frontmostApplication.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !ScreenCapturePrivacyBlocklist.shared.isBlocked(bundleIdentifier: frontmostApplication.bundleIdentifier) else { return nil }
        let processIdentifier = frontmostApplication.processIdentifier
        return await Task.detached(priority: .userInitiated) { () -> CGRect? in
            let applicationElement = AXUIElementCreateApplication(processIdentifier)
            AXUIElementSetMessagingTimeout(applicationElement, AccessibilityElementLocator.messagingTimeoutInSeconds)
            guard let windowElement = AccessibilitySnapshotter.focusedWindowElement(of: applicationElement) else { return nil }
            var positionReference: CFTypeRef?
            var sizeReference: CFTypeRef?
            guard AXUIElementCopyAttributeValue(windowElement, kAXPositionAttribute as CFString, &positionReference) == .success,
                  AXUIElementCopyAttributeValue(windowElement, kAXSizeAttribute as CFString, &sizeReference) == .success,
                  let positionReference, let sizeReference,
                  CFGetTypeID(positionReference) == AXValueGetTypeID(), CFGetTypeID(sizeReference) == AXValueGetTypeID() else { return nil }
            var windowOrigin = CGPoint.zero
            var windowSize = CGSize.zero
            guard AXValueGetValue(positionReference as! AXValue, .cgPoint, &windowOrigin),
                  AXValueGetValue(sizeReference as! AXValue, .cgSize, &windowSize) else { return nil }
            return CGRect(origin: windowOrigin, size: windowSize)
        }.value
    }
}
