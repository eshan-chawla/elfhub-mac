//
//  ScreenAgentMarkedAreaTests.swift
//  elfhubTests
//
//  The area the user drew around reaches the screen agent: converted from
//  the Elf's screenshot (its model's coordinates) to display points and on
//  to the agent's first screenshot, named in the first message only when
//  given, and dropped when it's off the screen or on another display.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ScreenAgentMarkedAreaTests {

    /// A 1440 × 900-point display sent at `width` × `height` pixels.
    private func capture(width: Int, height: Int, displayID: CGDirectDisplayID = 1) -> CompanionScreenCapture {
        CompanionScreenCapture(
            imageData: Data(),
            label: "user's screen",
            isCursorScreen: true,
            displayWidthInPoints: 1440,
            displayHeightInPoints: 900,
            displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            screenshotWidthInPixels: width,
            screenshotHeightInPixels: height,
            displayID: displayID
        )
    }

    @Test func aMarkedAreaIsConvertedBetweenScreenshotScales() throws {
        // The Elf's model uses 0–1000 coordinates on a 1280 × 800 picture.
        let elfCapture = capture(width: 1280, height: 800)
        let markedArea = try #require(ScreenAgentMarkedAreaConversion.markedArea(
            fromModelRect: CGRect(x: 250, y: 500, width: 250, height: 100),
            elfCapture: elfCapture,
            elfConvention: .normalizedTo1000
        ))
        // A quarter of the way across, half way down: in points.
        #expect(markedArea.rectInDisplayPoints == CGRect(x: 360, y: 450, width: 360, height: 90))
        // The agent's picture is 1024 × 640 pixels.
        let agentRect = try #require(ScreenAgentMarkedAreaConversion.modelRect(
            of: markedArea, on: capture(width: 1024, height: 640), agentConvention: .imagePixels))
        #expect(agentRect == CGRect(x: 256, y: 320, width: 256, height: 64))
    }

    @Test func thePromptMentionsTheMarkedAreaOnlyWhenGiven() {
        let agentCapture = capture(width: 1280, height: 800)
        var subtask = ScreenAgentSubtask(task: "rename this file")
        let withoutArea = ScreenAgentPrompt.firstUserText(
            subtask: subtask, interfaceDescription: nil, limits: .forSubtask(maximumSteps: 15),
            requestBudget: ComputerUseRequestBudget(totalSteps: 15, deadline: nil),
            firstCapture: agentCapture, coordinateConvention: .imagePixels)
        #expect(!withoutArea.contains("marked"))
        subtask.markedArea = ScreenAgentMarkedArea(displayIdentifier: 1, rectInDisplayPoints: CGRect(x: 144, y: 90, width: 144, height: 90))
        let withArea = ScreenAgentPrompt.firstUserText(
            subtask: subtask, interfaceDescription: nil, limits: .forSubtask(maximumSteps: 15),
            requestBudget: ComputerUseRequestBudget(totalSteps: 15, deadline: nil),
            firstCapture: agentCapture, coordinateConvention: .imagePixels)
        #expect(withArea.contains("the user marked this area: from (128, 80) to (256, 160) in this screenshot's coordinates."))
    }

    @Test func anAreaOffTheScreenIsDropped() {
        let elfCapture = capture(width: 1280, height: 800)
        #expect(ScreenAgentMarkedAreaConversion.markedArea(
            fromModelRect: CGRect(x: 2000, y: 2000, width: 50, height: 50), elfCapture: elfCapture, elfConvention: .imagePixels) == nil)
        #expect(ScreenAgentMarkedAreaConversion.markedArea(
            fromModelRect: CGRect(x: 10, y: 10, width: 0, height: 50), elfCapture: elfCapture, elfConvention: .imagePixels) == nil)
        // Partly off: kept, cut to the screen.
        let partlyOff = ScreenAgentMarkedAreaConversion.markedArea(
            fromModelRect: CGRect(x: 1200, y: 700, width: 200, height: 200), elfCapture: elfCapture, elfConvention: .imagePixels)
        #expect(partlyOff?.rectInDisplayPoints == CGRect(x: 1350, y: 787.5, width: 90, height: 112.5))
        // On a display the agent's screenshot isn't of.
        let onDisplayTwo = ScreenAgentMarkedArea(displayIdentifier: 2, rectInDisplayPoints: CGRect(x: 10, y: 10, width: 50, height: 50))
        #expect(ScreenAgentMarkedAreaConversion.promptLine(for: onDisplayTwo, on: capture(width: 1280, height: 800), agentConvention: .imagePixels) == nil)
    }
}
