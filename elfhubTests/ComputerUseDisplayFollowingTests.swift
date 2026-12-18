//
//  ComputerUseDisplayFollowingTests.swift
//  elfhubTests
//
//  A run follows its app's window to another display: the display holding
//  most of the window is captured (the pinned one when there's no window
//  to follow), the agent is told when it moved, and a click maps through
//  the screenshot's own display. Never the real screen or Accessibility.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ComputerUseDisplayFollowingTests {

    private let builtInDisplay = ComputerUseDisplay(identifier: 1, frameInCoreGraphicsGlobalCoordinates: CGRect(x: 0, y: 0, width: 1440, height: 900))
    private let externalDisplay = ComputerUseDisplay(identifier: 2, frameInCoreGraphicsGlobalCoordinates: CGRect(x: 1440, y: -200, width: 2560, height: 1440))

    @Test func theDisplayHoldingMostOfTheWindowIsChosen() {
        let displays = [builtInDisplay, externalDisplay]
        // Mostly on the external display.
        #expect(ComputerUseDisplayChoice.displayIdentifier(
            forWindowFrame: CGRect(x: 1300, y: 100, width: 1000, height: 600), displays: displays, pinnedDisplayIdentifier: 1) == 2)
        // Mostly on the built-in one.
        #expect(ComputerUseDisplayChoice.displayIdentifier(
            forWindowFrame: CGRect(x: 200, y: 100, width: 1300, height: 600), displays: displays, pinnedDisplayIdentifier: 2) == 1)
        // Split evenly: it stays where it is.
        #expect(ComputerUseDisplayChoice.displayIdentifier(
            forWindowFrame: CGRect(x: 1240, y: 100, width: 400, height: 600), displays: displays, pinnedDisplayIdentifier: 2) == 2)
    }

    @Test func noWindowKeepsThePinnedDisplay() async throws {
        let displays = [builtInDisplay, externalDisplay]
        #expect(ComputerUseDisplayChoice.displayIdentifier(forWindowFrame: nil, displays: displays, pinnedDisplayIdentifier: 2) == 2)
        // A window on no display (off screen).
        #expect(ComputerUseDisplayChoice.displayIdentifier(
            forWindowFrame: CGRect(x: -5000, y: -5000, width: 100, height: 100), displays: displays, pinnedDisplayIdentifier: 1) == 1)

        // The live screen captures whichever display the window is on.
        var windowFrame: CGRect?
        var capturedDisplayIDs: [CGDirectDisplayID] = []
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: FakeComputerUseWakeGuard())
        let liveScreen = ComputerUseLiveScreen(
            screenActionCoordinator: screenActionCoordinator,
            visionProfile: .claudeStandardResolution,
            displayID: 1,
            userUtterance: "export my budget",
            turnToken: screenActionCoordinator.beginTurn(),
            runApproval: ComputerUseRunApproval(),
            capturer: ComputerUseScreenCapturer(
                captureDisplay: { displayID, _, _ in
                    capturedDisplayIDs.append(displayID)
                    return FakeComputerUseScreen.capture(imageData: Data([1]), displayID: displayID)
                },
                captureComparisonFrame: { _ in Data([1]) },
                captureZoomedRegion: { _, _ in Data([1]) },
                snapshotOfFrontmostWindow: { nil },
                sleepWhileSettling: { _ in },
                frontmostWindowFrameToFollow: { windowFrame },
                connectedDisplays: { displays }
            )
        )
        _ = try await liveScreen.captureScreen()
        windowFrame = CGRect(x: 1600, y: 0, width: 800, height: 600)
        _ = try await liveScreen.captureScreen()
        #expect(liveScreen.currentDisplayIdentifier == 2)
        // The window is gone (elfhub's own or a private app in front): it stays.
        windowFrame = nil
        _ = try await liveScreen.captureScreen()
        #expect(capturedDisplayIDs == [1, 2, 2])
    }

    @Test func aMoveToAnotherDisplayIsToldToTheAgent() async throws {
        let screen = FakeComputerUseScreen()
        let session = ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .standard
        )
        let clickCall = LanguageModelToolCall(toolCallIdentifier: "c", toolName: "left_click", argumentsJSON: #"{"coordinate":[100,200]}"#, toolsetName: "computer")
        let stillHere = await session.runStep([clickCall])
        #expect(!lastResultText(stillHere).contains(ComputerUseDisplayChoice.movedToAnotherDisplayNote))
        screen.displayIDOfCaptures = 2
        let moved = await session.runStep([LanguageModelToolCall(toolCallIdentifier: "d", toolName: "left_click", argumentsJSON: #"{"coordinate":[300,200]}"#, toolsetName: "computer")])
        #expect(lastResultText(moved).contains(ComputerUseDisplayChoice.movedToAnotherDisplayNote))
        #expect(session.latestCapture.displayID == 2)
    }

    @Test func clicksMapThroughTheScreenshotsOwnDisplay() {
        // A screenshot of the external display (2560 × 1440 points at x 1440,
        // sent at 1280 × 720 pixels): its pixel (640, 360) is the display's
        // middle, in global coordinates — not the built-in display's.
        let externalCapture = CompanionScreenCapture(
            imageData: Data(),
            label: "user's screen",
            isCursorScreen: false,
            displayWidthInPoints: 2560,
            displayHeightInPoints: 1440,
            displayFrame: CGRect(x: 1440, y: -540, width: 2560, height: 1440),
            screenshotWidthInPixels: 1280,
            screenshotHeightInPixels: 720,
            displayID: 2
        )
        let globalPoint = externalCapture.coreGraphicsGlobalPoint(
            fromScreenshotPixel: CGPoint(x: 640, y: 360),
            coreGraphicsDisplayBounds: externalDisplay.frameInCoreGraphicsGlobalCoordinates
        )
        #expect(globalPoint == CGPoint(x: 1440 + 1280, y: -200 + 720))
    }

    private func lastResultText(_ stepResult: ComputerUseStepResult) -> String {
        stepResult.resultBlocks.compactMap { resultBlock -> String? in
            if case let .computerToolResult(toolResult) = resultBlock { return toolResult.resultText }
            return nil
        }.last ?? ""
    }
}
