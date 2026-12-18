//
//  HighImpactStepCheckTests.swift
//  elfhubTests
//
//  The check before a step that sends, deletes or pays: held once when the
//  user didn't approve it on a card, fired when sent again, never held
//  after a card's yes or for an ordinary step, held on the agent's own
//  flag, and after three holds the user is asked. A hold only appends.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct HighImpactStepCheckTests {

    private func makeSession(_ screen: FakeComputerUseScreen) -> ComputerUseSession {
        ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .standard
        )
    }

    private func pressCall(_ identifier: String = "send") -> LanguageModelToolCall {
        LanguageModelToolCall(toolCallIdentifier: UUID().uuidString, toolName: GuidanceToolDefinitions.chooseMenuItemToolName, argumentsJSON: #"{"path":"Message > Send"}"#)
    }

    private func resultTexts(_ stepResult: ComputerUseStepResult) -> [String] {
        stepResult.resultBlocks.compactMap { resultBlock -> String? in
            if case let .computerToolResult(toolResult) = resultBlock { return toolResult.resultText }
            return nil
        }
    }

    @Test func aSendStepTheUserDidntApproveIsHeldOnce() async {
        #expect(HighImpactStepCheck.shouldHold(consequentialEffect: .send, agentFlaggedHighImpact: false, userApprovedThisStepOnACard: false, holdsSoFarThisSubtask: 0) == .hold)
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.heldForCheck(effect: .send)]
        let session = makeSession(screen)
        let stepResult = await session.runStep([pressCall()])
        #expect(screen.performedActions.isEmpty)
        #expect(resultTexts(stepResult).first?.hasPrefix("held for a check before it runs: it would send something.") == true)
        #expect(session.highImpactCheck.holdsSoFar == 1)
        #expect(!session.hasEnded)
    }

    @Test func theReissuedSameStepFiresWithoutAnotherHold() async {
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.heldForCheck(effect: .send), .performed]
        let session = makeSession(screen)
        _ = await session.runStep([pressCall()])
        _ = await session.runStep([pressCall()])
        #expect(screen.highImpactContexts.map(\.isReissueOfHeldStep) == [false, true])
        #expect(screen.performedActions == [.chooseMenuItem(path: ["Message", "Send"])])
        // Same step by id, by nearby point, by text; not another one.
        #expect(HighImpactStepCheck.isSameStep(.pressElement(identifier: "c3", title: nil), .pressElement(identifier: "c3", title: "Send")))
        #expect(HighImpactStepCheck.isSameStep(
            .click(screenshotPixel: CGPoint(x: 100, y: 100), label: nil, screenNumber: nil),
            .click(screenshotPixel: CGPoint(x: 108, y: 106), label: "Send", screenNumber: nil)
        ))
        #expect(!HighImpactStepCheck.isSameStep(
            .click(screenshotPixel: CGPoint(x: 100, y: 100), label: nil, screenNumber: nil),
            .click(screenshotPixel: CGPoint(x: 140, y: 100), label: nil, screenNumber: nil)
        ))
        #expect(!HighImpactStepCheck.isSameStep(.setElementText(identifier: "c3", text: "a"), .setElementText(identifier: "c3", text: "b")))
        #expect(!HighImpactStepCheck.isSameStep(.pressElement(identifier: "c3", title: nil), .pressElement(identifier: "c4", title: nil)))
    }

    @Test func aStepApprovedOnACardIsNotHeld() {
        #expect(HighImpactStepCheck.shouldHold(consequentialEffect: .send, agentFlaggedHighImpact: true, userApprovedThisStepOnACard: true, holdsSoFarThisSubtask: 0) == .fire)
    }

    @Test func theAgentsFlagHoldsAStepTheRulesMiss() async {
        #expect(HighImpactStepCheck.shouldHold(consequentialEffect: nil, agentFlaggedHighImpact: true, userApprovedThisStepOnACard: false, holdsSoFarThisSubtask: 0) == .hold)
        let screen = FakeComputerUseScreen()
        let session = makeSession(screen)
        let markCall = LanguageModelToolCall(toolCallIdentifier: "m", toolName: GuidanceToolDefinitions.markHighImpactToolName, argumentsJSON: #"{"reason":"publishes the post"}"#)
        let stepResult = await session.runStep([markCall, pressCall()])
        #expect(resultTexts(stepResult).first == HighImpactStepCheck.markedResultText)
        #expect(screen.highImpactContexts.first?.agentFlaggedHighImpact == true)
        // It isn't a step.
        #expect(session.stepsTaken == 1)
    }

    @Test func holdsStopAfterThreeAndTheUserIsAsked() {
        #expect(HighImpactStepCheck.shouldHold(consequentialEffect: .delete, agentFlaggedHighImpact: false, userApprovedThisStepOnACard: false, holdsSoFarThisSubtask: 2) == .hold)
        #expect(HighImpactStepCheck.shouldHold(consequentialEffect: .delete, agentFlaggedHighImpact: false, userApprovedThisStepOnACard: false, holdsSoFarThisSubtask: 3) == .askTheUser)
    }

    @Test func aHoldOnlyAppendsToTheConversation() async {
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.heldForCheck(effect: .send)]
        let session = makeSession(screen)
        let typeCall = LanguageModelToolCall(toolCallIdentifier: "w", toolName: GuidanceToolDefinitions.writeClipboardToolName, argumentsJSON: #"{"text":"later"}"#)
        let stepResult = await session.runStep([pressCall(), typeCall])
        let texts = resultTexts(stepResult)
        // One result per call, in order: the hold, then the later call not run.
        #expect(texts.count == 2)
        #expect(texts[1].hasPrefix(ComputerUseSession.notExecutedAfterFailureText))
        #expect(screen.performedActions.isEmpty)
    }

    @Test func ordinaryStepsAreNeverHeld() {
        #expect(HighImpactStepCheck.shouldHold(consequentialEffect: nil, agentFlaggedHighImpact: false, userApprovedThisStepOnACard: false, holdsSoFarThisSubtask: 0) == .fire)
    }
}
