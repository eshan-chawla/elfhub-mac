//
//  ScreenAgentMarkedArea.swift
//  elfhub
//
//  The area the user drew around reaches the screen agent: the Elf passes
//  it as hand_to_screen_agent's marked_area, in its own screenshot's
//  coordinates; it's kept in display points (so screenshots of different
//  sizes agree) and given to the agent in its first screenshot's
//  coordinates. Dropped when it's off the screen, or on a display the
//  agent's screenshot isn't of. The agent still sees only the Elf's
//  hand-over, never the user's words.
//

import CoreGraphics
import Foundation

/// A rectangle on one display, in that display's own points (top-left origin).
nonisolated struct ScreenAgentMarkedArea: Equatable, Sendable {
    let displayIdentifier: CGDirectDisplayID
    let rectInDisplayPoints: CGRect
}

enum ScreenAgentMarkedAreaConversion {
    /// marked_area as the Elf gave it (its model's coordinates on
    /// `elfCapture`), in display points; nil when no part of it is on the
    /// screenshot.
    static func markedArea(
        fromModelRect modelRect: CGRect,
        elfCapture: CompanionScreenCapture,
        elfConvention: ModelCoordinateConvention
    ) -> ScreenAgentMarkedArea? {
        guard modelRect.width > 0, modelRect.height > 0 else { return nil }
        let elfImageSize = CGSize(width: elfCapture.screenshotWidthInPixels, height: elfCapture.screenshotHeightInPixels)
        let topLeftPixel = ScreenshotGeometry.screenshotPixel(fromModelCoordinate: modelRect.origin, convention: elfConvention, sentImageSize: elfImageSize)
        let bottomRightPixel = ScreenshotGeometry.screenshotPixel(
            fromModelCoordinate: CGPoint(x: modelRect.maxX, y: modelRect.maxY), convention: elfConvention, sentImageSize: elfImageSize)
        let pixelRect = CGRect(x: topLeftPixel.x, y: topLeftPixel.y, width: bottomRightPixel.x - topLeftPixel.x, height: bottomRightPixel.y - topLeftPixel.y)
        let visiblePixelRect = pixelRect.intersection(CGRect(origin: .zero, size: elfImageSize))
        guard !visiblePixelRect.isNull, visiblePixelRect.width > 0, visiblePixelRect.height > 0 else { return nil }
        let pointsPerPixelX = CGFloat(elfCapture.displayWidthInPoints) / CGFloat(max(elfCapture.screenshotWidthInPixels, 1))
        let pointsPerPixelY = CGFloat(elfCapture.displayHeightInPoints) / CGFloat(max(elfCapture.screenshotHeightInPixels, 1))
        return ScreenAgentMarkedArea(
            displayIdentifier: elfCapture.displayID,
            rectInDisplayPoints: CGRect(
                x: visiblePixelRect.minX * pointsPerPixelX,
                y: visiblePixelRect.minY * pointsPerPixelY,
                width: visiblePixelRect.width * pointsPerPixelX,
                height: visiblePixelRect.height * pointsPerPixelY
            )
        )
    }

    /// The area in the agent's model coordinates on `agentCapture`, or nil
    /// when that screenshot is of another display or doesn't show it.
    static func modelRect(
        of markedArea: ScreenAgentMarkedArea,
        on agentCapture: CompanionScreenCapture,
        agentConvention: ModelCoordinateConvention
    ) -> CGRect? {
        guard markedArea.displayIdentifier == agentCapture.displayID else { return nil }
        let displayRect = CGRect(x: 0, y: 0, width: agentCapture.displayWidthInPoints, height: agentCapture.displayHeightInPoints)
        let visibleRect = markedArea.rectInDisplayPoints.intersection(displayRect)
        guard !visibleRect.isNull, visibleRect.width > 0, visibleRect.height > 0 else { return nil }
        let pixelsPerPointX = CGFloat(agentCapture.screenshotWidthInPixels) / CGFloat(max(agentCapture.displayWidthInPoints, 1))
        let pixelsPerPointY = CGFloat(agentCapture.screenshotHeightInPixels) / CGFloat(max(agentCapture.displayHeightInPoints, 1))
        let agentImageSize = CGSize(width: agentCapture.screenshotWidthInPixels, height: agentCapture.screenshotHeightInPixels)
        let topLeft = ScreenshotGeometry.modelCoordinate(
            fromScreenshotPixel: CGPoint(x: visibleRect.minX * pixelsPerPointX, y: visibleRect.minY * pixelsPerPointY),
            convention: agentConvention, sentImageSize: agentImageSize)
        let bottomRight = ScreenshotGeometry.modelCoordinate(
            fromScreenshotPixel: CGPoint(x: visibleRect.maxX * pixelsPerPointX, y: visibleRect.maxY * pixelsPerPointY),
            convention: agentConvention, sentImageSize: agentImageSize)
        return CGRect(x: topLeft.x, y: topLeft.y, width: bottomRight.x - topLeft.x, height: bottomRight.y - topLeft.y)
    }

    /// The first message's line about it, or nil.
    static func promptLine(
        for markedArea: ScreenAgentMarkedArea?,
        on agentCapture: CompanionScreenCapture,
        agentConvention: ModelCoordinateConvention
    ) -> String? {
        guard let markedArea, let modelRect = modelRect(of: markedArea, on: agentCapture, agentConvention: agentConvention) else { return nil }
        return "the user marked this area: from (\(Int(modelRect.minX.rounded())), \(Int(modelRect.minY.rounded()))) to (\(Int(modelRect.maxX.rounded())), \(Int(modelRect.maxY.rounded()))) in this screenshot's coordinates."
    }
}
