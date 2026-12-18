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

    /// The same id sent again after the list re-sorted, now on "Delete"
    /// instead of the "Archive" that was held: a new target, held again.
    @Test func aReissueThatNowLandsOnAnotherTargetIsHeldAgain() async throws {
        let notes = ComputerUseRunApplication(processIdentifier: 502, bundleIdentifier: "com.apple.Notes", name: "Notes")
        let handle = FakeActionableElement(facts: FakeActionableElement.facts(role: "AXButton", title: "Archive", bundleIdentifier: "com.apple.Notes"))
        func listed(_ title: String) -> AccessibilityRegisteredElement {
            AccessibilityRegisteredElement(
                element: AccessibilitySnapshotElement(
                    role: "AXButton",
                    title: title,
                    value: nil,
                    frameInCoreGraphicsGlobalCoordinates: CGRect(x: 100, y: 100, width: 60, height: 20),
                    isEnabled: true,
                    isSecureTextField: false
                ),
                application: notes,
                isInWebContent: false,
                handle: handle
            )
        }
        let screenActionCoordinator = ScreenActionCoordinator.withThrowawayPreferences()
        screenActionCoordinator.setActionModeEnabled(true)
        screenActionCoordinator.hasAccessibilityPermission = { true }
        screenActionCoordinator.setExecutionMode(.allowEverythingWithoutAsking)
        let turnToken = screenActionCoordinator.beginTurn()
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        func press(_ title: String, context: ComputerUseHighImpactContext) async -> ComputerUseStepPerformance {
            await screenActionCoordinator.performActionInComputerUseRun(
                .pressElement(identifier: "c3", title: title),
                screenCapture: FakeComputerUseScreen.capture(imageData: Data()),
                userUtterance: "archive the old note",
                turnToken: turnToken,
                runApproval: ComputerUseRunApproval(),
                stepDescription: "press “\(title)”",
                registeredElement: listed(title),
                highImpactContext: context
            )
        }

        // The agent flagged "Archive": held, with its target kept.
        let firstHold = await press("Archive", context: ComputerUseHighImpactContext(agentFlaggedHighImpact: true))
        #expect(firstHold.outcome == .heldForCheck(effect: nil))
        let heldArchive = try #require(firstHold.heldStep)
        #expect(heldArchive.targetTitle == "Archive")

        // Re-sorted: c3 is now "Delete". Same id, another target: held again.
        handle.facts = FakeActionableElement.facts(role: "AXButton", title: "Delete", bundleIdentifier: "com.apple.Notes")
        let secondHold = await press("Delete", context: ComputerUseHighImpactContext(holdsSoFarThisSubtask: 1, heldStepBeingReissued: heldArchive))
        #expect(secondHold.outcome == .heldForCheck(effect: .delete))
        #expect(handle.pressCount == 0)

        // "Delete" checked and sent again: it fires.
        let heldDelete = try #require(secondHold.heldStep)
        let fired = await press("Delete", context: ComputerUseHighImpactContext(holdsSoFarThisSubtask: 2, heldStepBeingReissued: heldDelete))
        #expect(fired.outcome == .performed)
        #expect(handle.pressCount == 1)

        // By rule: same effect and title (case and spaces aside) and role.
        #expect(HighImpactStepCheck.reissueStillMatches(heldArchive, consequentialEffect: nil, targetTitle: " archive", targetRole: "AXButton"))
        #expect(!HighImpactStepCheck.reissueStillMatches(heldArchive, consequentialEffect: .delete, targetTitle: "Delete", targetRole: "AXButton"))
        #expect(!HighImpactStepCheck.reissueStillMatches(heldArchive, consequentialEffect: nil, targetTitle: "Archive", targetRole: "AXCheckBox"))
        // The session passes the held target only for the same step's shape.
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.heldForCheck(effect: .send)]
        let session = makeSession(screen)
        _ = await session.runStep([pressCall()])
        _ = await session.runStep([LanguageModelToolCall(toolCallIdentifier: "x", toolName: GuidanceToolDefinitions.chooseMenuItemToolName, argumentsJSON: #"{"path":"Message > Delete"}"#)])
        #expect(screen.highImpactContexts.map(\.isReissueOfHeldStep) == [false, false])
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
