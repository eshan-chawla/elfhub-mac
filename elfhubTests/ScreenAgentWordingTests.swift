//
//  ScreenAgentWordingTests.swift
//  elfhubTests
//
//  Small words the screen agent shows or sends: the status pill counts steps
//  across the whole request, a screen pinned without the mouse on it isn't
//  called the mouse's screen, and the report's hand-overs left read right
//  (one is singular, a stopped report offers none).
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ScreenAgentWordingTests {

    private func toolsetCall(_ identifier: String, _ memberName: String, _ argumentsJSON: String = "{}") -> LanguageModelToolCall {
        LanguageModelToolCall(toolCallIdentifier: identifier, toolName: memberName, argumentsJSON: argumentsJSON, toolsetName: "computer")
    }

    // MARK: - The pill

    @Test func thePillCountsStepsAcrossTheRequestsSubtasks() async {
        // A request of 40 steps whose earlier sub-tasks used 7.
        let requestBudget = ComputerUseRequestBudget(totalSteps: 40, deadline: nil)
        for _ in 1...7 {
            requestBudget.recordStep()
        }
        let screen = FakeComputerUseScreen()
        let secondSubtaskSession = ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            requestBudget: requestBudget,
            limits: .forSubtask(maximumSteps: 33)
        )
        _ = await secondSubtaskSession.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        _ = await secondSubtaskSession.runStep([toolsetCall("b", "left_click", #"{"coordinate":[120,220]}"#)])
        #expect(screen.performedStepDescriptions.count == 2)
        #expect(screen.performedStepDescriptions[0].hasPrefix("Step 8 of 40 · "))
        #expect(screen.performedStepDescriptions[1].hasPrefix("Step 9 of 40 · "))
    }

    // MARK: - The screenshot's label

    @Test func aPinnedDisplayWithoutTheMouseIsNotCalledTheMouseScreen() {
        let pinnedScreen = CompanionScreenCaptureUtility.screenDescription(
            capturedDisplayIndex: 1,
            cursorDisplayIndex: 0,
            leavesOutABrowserWithAPrivateWebsite: false
        )
        #expect(pinnedScreen.label == "the screen this request started on")
        #expect(!pinnedScreen.isCursorScreen)

        let pinnedScreenWithPrivateBrowser = CompanionScreenCaptureUtility.screenDescription(
            capturedDisplayIndex: 1,
            cursorDisplayIndex: 0,
            leavesOutABrowserWithAPrivateWebsite: true
        )
        #expect(pinnedScreenWithPrivateBrowser.label.hasPrefix("the screen this request started on ("))
        #expect(!pinnedScreenWithPrivateBrowser.label.contains("mouse"))

        // The mouse's own screen keeps the words the model has always read.
        let mouseScreen = CompanionScreenCaptureUtility.screenDescription(
            capturedDisplayIndex: 0,
            cursorDisplayIndex: 0,
            leavesOutABrowserWithAPrivateWebsite: false
        )
        #expect(mouseScreen.label == "user's screen (the one their mouse is on)")
        #expect(mouseScreen.isCursorScreen)
        let mouseScreenWithPrivateBrowser = CompanionScreenCaptureUtility.screenDescription(
            capturedDisplayIndex: 0,
            cursorDisplayIndex: 0,
            leavesOutABrowserWithAPrivateWebsite: true
        )
        #expect(mouseScreenWithPrivateBrowser.label == "user's screen (the one their mouse is on; a browser is left out because it has a private website open, like a bank or a patient portal)")
    }

    // MARK: - The report's hand-overs left

    private func report(ending: ScreenAgentReport.Ending, handoversLeft: Int) -> ScreenAgentReport {
        var report = ScreenAgentReport(status: .done, update: "ok", findings: "",
                                       performedStepDescriptions: [], ending: ending, stepsLeftForRequest: 9)
        report.handoversLeftForRequest = handoversLeft
        return report
    }

    @Test func oneHandOverLeftIsSingular() {
        #expect(report(ending: .reported, handoversLeft: 1).textForElf.hasSuffix("9 steps left for this request, 1 hand-over left."))
        #expect(report(ending: .reported, handoversLeft: 2).textForElf.hasSuffix("9 steps left for this request, 2 hand-overs left."))
        #expect(report(ending: .reported, handoversLeft: 0).textForElf.hasSuffix("9 steps left for this request, 0 hand-overs left."))
    }

    @Test func aStoppedReportListsNoHandOversLeft() {
        // The user stopped it, or the next step is theirs: the Elf may not
        // hand over again this turn, so it isn't told it has some left.
        let stoppedReport = report(ending: .stoppedByUser, handoversLeft: 3)
        #expect(stoppedReport.textForElf.hasSuffix("9 steps left for this request, no hand-overs left this turn."))
        let usersStepReport = report(ending: .usersStep(reason: "it's a password."), handoversLeft: 3)
        #expect(usersStepReport.textForElf.hasSuffix("9 steps left for this request, no hand-overs left this turn."))
        #expect(!usersStepReport.textForElf.contains("3 hand-overs"))
    }
}
