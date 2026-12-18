//
//  HighImpactStepCheckTests.swift
//  elfhubTests
//
//  The check before a step that sends, deletes or pays: held once when the
//  user didn't approve it on a card, fired when sent again, never held
//  after a card's yes or for an ordinary step, held on the agent's own
//  flag, and after three holds the user is asked. A hold only appends.
//

import AppKit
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

    /// A hold isn't a step and isn't a failure: three holds in a row
    /// neither stop the run nor use up its steps.
    @Test func aHoldIsNeitherAStepNorAFailure() async {
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.heldForCheck(effect: .send), .heldForCheck(effect: .send), .heldForCheck(effect: .send)]
        let session = makeSession(screen)
        for _ in 0..<3 {
            _ = await session.runStep([pressCall()])
        }
        #expect(!session.hasEnded)
        #expect(session.stepsTaken == 0)
        #expect(session.requestBudget.stepsUsed == 0)
    }

    /// A hold is traced as a hold, not as the user saying no.
    @Test func aHoldIsTracedAsAHold() async throws {
        let store = ComputerUseRunTraceStore(
            rootFolderURL: FileManager.default.temporaryDirectory.appendingPathComponent("run-traces-\(UUID().uuidString)", isDirectory: true),
            maximumTotalSizeInBytes: 50_000_000
        )
        defer { store.deleteAllTraces() }
        let firstCapture = FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
        let recorder = ComputerUseRunTraceRecorder(
            identity: ComputerUseRunTraceIdentity(traceIdentifier: UUID(), runIdentifier: nil, modelName: "Claude"),
            elfName: "Juniper",
            subtaskTask: "send the draft",
            firstCapture: firstCapture,
            store: store
        )
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.heldForCheck(effect: .send)]
        let session = ComputerUseSession(screen: screen, firstCapture: firstCapture, coordinateConvention: .imagePixels, limits: .standard, traceRecorder: recorder)
        _ = await session.runStep([pressCall()])
        #expect(recorder.trace.steps.first?.outcome == .heldForCheck)
        // Traces written before holds existed still read.
        let olderOutcome = try JSONDecoder().decode(ComputerUseRunTraceStep.Outcome.self, from: Data(#""declined""#.utf8))
        #expect(olderOutcome == .declined)
    }

    /// Through the coordinator: a step the user approved on a card fires
    /// without a hold; past three holds the next one asks on the card.
    @Test func theCoordinatorHoldsOnlyStepsNobodyApprovedOnACard() async throws {
        let notes = ComputerUseRunApplication(processIdentifier: 502, bundleIdentifier: "com.apple.Notes", name: "Notes")
        let handle = FakeActionableElement(facts: FakeActionableElement.facts(role: "AXButton", title: "Delete", bundleIdentifier: "com.apple.Notes"))
        let deleteButton = AccessibilityRegisteredElement(
            element: AccessibilitySnapshotElement(
                role: "AXButton",
                title: "Delete",
                value: nil,
                frameInCoreGraphicsGlobalCoordinates: CGRect(x: 100, y: 100, width: 60, height: 20),
                isEnabled: true,
                isSecureTextField: false
            ),
            application: notes,
            isInWebContent: false,
            handle: handle
        )
        let screenActionCoordinator = ScreenActionCoordinator.withThrowawayPreferences()
        screenActionCoordinator.setActionModeEnabled(true)
        screenActionCoordinator.hasAccessibilityPermission = { true }
        let turnToken = screenActionCoordinator.beginTurn()
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        func pressDelete(holdsSoFar: Int, runApproval: ComputerUseRunApproval) -> Task<ComputerUseStepPerformance, Never> {
            Task { @MainActor in
                await screenActionCoordinator.performActionInComputerUseRun(
                    .pressElement(identifier: "c3", title: "Delete"),
                    screenCapture: FakeComputerUseScreen.capture(imageData: Data()),
                    userUtterance: "tidy up my notes",
                    turnToken: turnToken,
                    runApproval: runApproval,
                    stepDescription: "press “Delete”",
                    registeredElement: deleteButton,
                    highImpactContext: ComputerUseHighImpactContext(holdsSoFarThisSubtask: holdsSoFar)
                )
            }
        }
        func waitForTheCard() async {
            for _ in 0..<200 where screenActionCoordinator.pendingConsent == nil {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }

        // Asking on each step: the card, a yes, and it fires with no hold.
        let approvedOnACard = pressDelete(holdsSoFar: 0, runApproval: ComputerUseRunApproval())
        await waitForTheCard()
        #expect(screenActionCoordinator.pendingConsent != nil)
        screenActionCoordinator.confirmPendingActions()
        let approvedPerformance = await approvedOnACard.value
        #expect(approvedPerformance.outcome == .performed)
        #expect(approvedPerformance.askedForApproval)
        #expect(handle.pressCount == 1)

        // With "allow everything" on: held, nothing pressed.
        screenActionCoordinator.setExecutionMode(.allowEverythingWithoutAsking)
        let held = await pressDelete(holdsSoFar: 0, runApproval: ComputerUseRunApproval()).value
        #expect(held.outcome == .heldForCheck(effect: .delete))
        #expect(handle.pressCount == 1)

        // After three holds: the card, even with "allow everything" on.
        let fourth = pressDelete(holdsSoFar: 3, runApproval: ComputerUseRunApproval())
        await waitForTheCard()
        #expect(screenActionCoordinator.pendingConsent != nil)
        screenActionCoordinator.cancelPendingActions(speakDenial: false)
        let fourthPerformance = await fourth.value
        #expect(fourthPerformance.outcome == .declinedByUser)
        #expect(fourthPerformance.askedForApproval)
        #expect(handle.pressCount == 1)
    }

    private func describe(_ message: LanguageModelMessage) -> String {
        let roleName = message.effortChange.map { "effort:\($0.rawValue)" } ?? (message.role == .user ? "user" : "assistant")
        let blockDescriptions = message.content.map { block -> String in
            switch block {
            case let .text(text): return "text:\(text)"
            case .image: return "image"
            case let .toolCall(toolCall): return "call:\(toolCall.toolCallIdentifier):\(toolCall.toolName):\(toolCall.argumentsJSON)"
            case let .toolResult(toolCallIdentifier, toolName, resultText): return "toolResult:\(toolCallIdentifier):\(toolName):\(resultText)"
            case let .computerToolResult(result): return "result:\(result.toolCallIdentifier):\(result.image?.data.count ?? -1):\(result.resultText)"
            case let .anthropicRawBlock(rawBlock): return "anthropicRaw:\(rawBlock)"
            case let .openAIResponsesRawItem(rawItem): return "responsesRaw:\(rawItem)"
            }
        }
        return roleName + "|" + blockDescriptions.joined(separator: "|")
    }

    private func runHeldSubtask(task: String) async throws -> [LanguageModelRequest] {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: task,
            turnEffectLedger: ElfTurnEffectLedger()
        )
        let clickSend = LanguageModelToolCall(toolCallIdentifier: "a", toolName: "left_click", argumentsJSON: #"{"coordinate":[100,200]}"#, toolsetName: "computer")
        let clickSendAgain = LanguageModelToolCall(toolCallIdentifier: "b", toolName: "left_click", argumentsJSON: #"{"coordinate":[100,200]}"#, toolsetName: "computer")
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([clickSend]),
            ScriptedLanguageModelProvider.toolCalls([clickSendAgain]),
            ScriptedLanguageModelProvider.toolCalls([
                ScriptedLanguageModelProvider.toolCall("report_back", ["status": "done", "update": "done", "findings": ""]),
            ]),
            ScriptedLanguageModelProvider.toolCalls([
                ScriptedLanguageModelProvider.toolCall("report_back", ["status": "done", "update": "done", "findings": ""]),
            ]),
        ])
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.heldForCheck(effect: .send), .performed]
        _ = try await ScreenAgentRunner.runSubtask(
            ScreenAgentSubtask(task: task),
            languageModelProvider: provider,
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            limits: .forSubtask(maximumSteps: 15),
            requestBudget: ComputerUseRequestBudget(totalSteps: 15, deadline: nil),
            toolContext: toolContext,
            onStepPerformed: { _ in }
        )
        #expect(screen.performedActions.count == 1)
        return provider.receivedRequests
    }

    @Test func aHoldOnlyAppendsToTheConversation() async throws {
        let requests = try await runHeldSubtask(task: "tidy up the notes")
        #expect(requests.count >= 3, "\(requests.count) requests")
        // Every round's conversation starts with the one before it, unchanged.
        for (earlierRequest, laterRequest) in zip(requests, requests.dropFirst()) {
            let earlierMessages = earlierRequest.messages.map(describe)
            let laterMessages = laterRequest.messages.map(describe)
            #expect(laterMessages.count > earlierMessages.count)
            #expect(Array(laterMessages.prefix(earlierMessages.count)) == earlierMessages)
        }

        // In one round: the hold's result, then the later call not run.
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.heldForCheck(effect: .send)]
        let session = makeSession(screen)
        let typeCall = LanguageModelToolCall(toolCallIdentifier: "w", toolName: GuidanceToolDefinitions.writeClipboardToolName, argumentsJSON: #"{"text":"later"}"#)
        let stepResult = await session.runStep([pressCall(), typeCall])
        let texts = resultTexts(stepResult)
        #expect(texts.count == 2)
        #expect(texts[1].hasPrefix("Not executed"))
        #expect(screen.performedActions.isEmpty)
    }

    /// The held step's screenshot comes with its target marked (drawn after
    /// masking, on the picture the agent is sent), in the plan's words.
    @Test func theHeldScreenshotMarksTheTarget() async throws {
        let screen = FakeComputerUseScreen()
        screen.scriptedOutcomes = [.heldForCheck(effect: .send)]
        let session = makeSession(screen)
        let clickSend = LanguageModelToolCall(toolCallIdentifier: "c", toolName: "left_click", argumentsJSON: #"{"coordinate":[400,300]}"#, toolsetName: "computer")
        let laterCall = LanguageModelToolCall(toolCallIdentifier: "k", toolName: "key", argumentsJSON: #"{"text":"Return"}"#, toolsetName: "computer")
        let stepResult = await session.runStep([clickSend, laterCall])
        let heldResult = try #require(computerToolResults(stepResult).first)
        #expect(heldResult.resultText.hasPrefix("held for a check before it runs: it would send something. the screen with the target marked is attached. if it's right, send the same action again; if not, do something else."))
        let markedImage = try #require(heldResult.image)
        #expect(markedImage.data != session.latestCapture.imageData)
        // Dark on the mark's outline, left of the target; the screen there is white.
        #expect(try brightness(of: markedImage.data, atPixel: CGPoint(x: 400 - HighImpactStepCheck.targetMarkHalfSizeInPixels, y: 300)) < 0.4)
        #expect(try brightness(of: session.latestCapture.imageData, atPixel: CGPoint(x: 400 - HighImpactStepCheck.targetMarkHalfSizeInPixels, y: 300)) > 0.8)
        // The later call waited; the screenshot isn't sent twice.
        #expect(computerToolResults(stepResult).last?.image == nil)

        // A held key has no target: the screen is attached unmarked.
        let keyScreen = FakeComputerUseScreen()
        keyScreen.scriptedOutcomes = [.heldForCheck(effect: .send)]
        let keySession = makeSession(keyScreen)
        let keyResult = await keySession.runStep([laterCall])
        let heldKey = try #require(computerToolResults(keyResult).first)
        #expect(heldKey.resultText.hasPrefix("held for a check before it runs: it would send something. the screen now is attached. if it's right"))
        #expect(heldKey.image?.data == keySession.latestCapture.imageData)
    }

    private func computerToolResults(_ stepResult: ComputerUseStepResult) -> [LanguageModelComputerToolResult] {
        stepResult.resultBlocks.compactMap { resultBlock in
            if case let .computerToolResult(toolResult) = resultBlock { return toolResult }
            return nil
        }
    }

    private func brightness(of jpegData: Data, atPixel pixel: CGPoint) throws -> CGFloat {
        let bitmap = try #require(NSBitmapImageRep(data: jpegData))
        let color = try #require(bitmap.colorAt(x: Int(pixel.x), y: Int(pixel.y))?.usingColorSpace(.deviceRGB))
        return (color.redComponent + color.greenComponent + color.blueComponent) / 3
    }

    /// The check round after a hold thinks at high effort (Claude's
    /// per-message effort: a note in the hold's turn, then the change),
    /// and the round after it goes back; a sub-task already at high gets
    /// no extra effort message. Only ever appended.
    @Test func theCheckRoundThinksHarder() async throws {
        let requests = try await runHeldSubtask(task: "tidy up the notes")
        #expect(requests.count >= 3, "\(requests.count) requests")
        let checkRoundMessages = requests[1].messages
        #expect(checkRoundMessages.last?.effortChange == .high)
        let holdTurn = checkRoundMessages[checkRoundMessages.count - 2]
        #expect(holdTurn.effortChange == nil)
        #expect(holdTurn.content.contains { contentBlock in
            if case .text = contentBlock { return true }
            return false
        })
        #expect(requests[2].messages.last?.effortChange == .medium)
        #expect(requests[2].messages.compactMap(\.effortChange) == [.high, .medium])
        #expect(requests.allSatisfy { $0.reasoningEffort == .medium })

        let alreadyHighRequests = try await runHeldSubtask(task: "send the draft to Sam")
        #expect(alreadyHighRequests.allSatisfy { $0.messages.compactMap(\.effortChange) == [.high] })
    }

    @Test func ordinaryStepsAreNeverHeld() {
        #expect(HighImpactStepCheck.shouldHold(consequentialEffect: nil, agentFlaggedHighImpact: false, userApprovedThisStepOnACard: false, holdsSoFarThisSubtask: 0) == .fire)
    }
}
