//
//  QuietScreenWorkMarksTests.swift
//  elfhubTests
//
//  "Show pointer and marks while acting" switched off: no pointer lands on
//  a target before a step fires, the approval card still shows its target,
//  an Elf that handed screen work over places and points at nothing after
//  it, and its prompt says so. Switched on, everything is as before.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct QuietScreenWorkMarksTests {

    private func resolvedClickWithTarget() -> ResolvedScreenAction {
        ResolvedScreenAction(
            action: .click(screenshotPixel: CGPoint(x: 10, y: 10), label: "Export", screenNumber: nil),
            coreGraphicsTargetPoint: CGPoint(x: 10, y: 10),
            appKitTargetPoint: CGPoint(x: 10, y: 10),
            displayFrame: CGRect(x: 0, y: 0, width: 100, height: 100),
            targetElementFacts: nil,
            frontmostApplicationBundleIdentifier: "com.example.app",
            consentDecision: .proceedWithPreview,
            consequentialEffect: nil
        )
    }

    private func isActionPreview(_ companionEvent: CompanionEvent) -> Bool {
        if case .actionPreviewed = companionEvent { return true }
        return false
    }

    // MARK: - Before a step

    @Test func withMarksOnNothingChanges() async {
        let screenActionCoordinator = ScreenActionCoordinator()
        var emittedEvents: [CompanionEvent] = []
        screenActionCoordinator.emitCompanionEvent = { emittedEvents.append($0) }
        // The default is on.
        await screenActionCoordinator.previewTargetBeforeFiring(of: resolvedClickWithTarget())
        #expect(emittedEvents.filter(isActionPreview).count == 1)
    }

    @Test func withMarksOffNoPreviewIsShownBeforeAStep() async {
        let screenActionCoordinator = ScreenActionCoordinator()
        screenActionCoordinator.showsMarksWhileActing = { false }
        var emittedEvents: [CompanionEvent] = []
        screenActionCoordinator.emitCompanionEvent = { emittedEvents.append($0) }
        let startedAt = Date()
        await screenActionCoordinator.previewTargetBeforeFiring(of: resolvedClickWithTarget())
        #expect(emittedEvents.filter(isActionPreview).isEmpty)
        // The 350 ms pause is skipped too.
        #expect(Date().timeIntervalSince(startedAt) < 0.25)
    }

    @Test func withMarksOffTheApprovalCardStillShowsItsTarget() {
        let screenActionCoordinator = ScreenActionCoordinator()
        screenActionCoordinator.showsMarksWhileActing = { false }
        var emittedEvents: [CompanionEvent] = []
        screenActionCoordinator.emitCompanionEvent = { emittedEvents.append($0) }
        screenActionCoordinator.armPendingConsent(
            resolvedActions: [resolvedClickWithTarget()],
            screenCaptures: [],
            userUtterance: "export my budget",
            spokenIntroduction: nil
        )
        #expect(screenActionCoordinator.pendingConsent != nil)
        #expect(emittedEvents.filter(isActionPreview).count == 1)
        screenActionCoordinator.cancelPendingActions(speakDenial: false)
    }

    private func isActionPreviewDismissal(_ companionEvent: CompanionEvent) -> Bool {
        if case .actionPreviewDismissed = companionEvent { return true }
        return false
    }

    /// Opens a run's approval card for one step and answers it by cancelling.
    private func askAndCancelAnApprovalCard(
        marksAreShown: Bool
    ) async -> [CompanionEvent] {
        let screenActionCoordinator = ScreenActionCoordinator()
        screenActionCoordinator.showsMarksWhileActing = { marksAreShown }
        var emittedEvents: [CompanionEvent] = []
        screenActionCoordinator.emitCompanionEvent = { emittedEvents.append($0) }
        let resolvedAction = resolvedClickWithTarget()
        let approvalTask = Task { @MainActor in
            await screenActionCoordinator.requestApprovalInComputerUseRun(
                for: resolvedAction,
                screenCaptures: [],
                userUtterance: "export my budget",
                spokenIntroduction: nil,
                isBackgroundTaskFirstStep: false
            )
        }
        while screenActionCoordinator.pendingConsent == nil {
            await Task.yield()
        }
        screenActionCoordinator.cancelPendingActions(speakDenial: false)
        _ = await approvalTask.value
        return emittedEvents
    }

    @Test func withMarksOffTheApprovalCardsPointerIsHiddenOnceTheCardIsAnswered() async {
        let emittedEvents = await askAndCancelAnApprovalCard(marksAreShown: false)
        let previewIndex = emittedEvents.firstIndex(where: isActionPreview)
        let dismissalIndex = emittedEvents.firstIndex(where: isActionPreviewDismissal)
        #expect(previewIndex != nil)
        #expect(dismissalIndex != nil)
        if let previewIndex, let dismissalIndex {
            #expect(previewIndex < dismissalIndex)
        }
    }

    @Test func withMarksOnTheApprovalCardsPointerIsLeftAsToday() async {
        let emittedEvents = await askAndCancelAnApprovalCard(marksAreShown: true)
        #expect(emittedEvents.contains(where: isActionPreview))
        #expect(!emittedEvents.contains(where: isActionPreviewDismissal))
    }

    // MARK: - After the report

    private let pointCommand = ScreenGuidanceCommand.point(at: CGPoint(x: 5, y: 5), label: "Export", screenNumber: nil)

    @Test func withMarksOffTheElfPlacesNothingAfterAHandOver() {
        #expect(CompanionTurnPipeline.guidanceCommandsToPlace(decodedCommands: [pointCommand], handoverCount: 1, showsMarksWhileActing: false).isEmpty)
        // Without a hand-over, pointing is as it always was.
        #expect(CompanionTurnPipeline.guidanceCommandsToPlace(decodedCommands: [pointCommand], handoverCount: 0, showsMarksWhileActing: false) == [pointCommand])
        // With marks on, a hand-over changes nothing.
        #expect(CompanionTurnPipeline.guidanceCommandsToPlace(decodedCommands: [pointCommand], handoverCount: 2, showsMarksWhileActing: true) == [pointCommand])
    }

    @Test func withMarksOffPointingAfterAHandOverIsAnsweredNotShown() throws {
        let notShownReason = CompanionTurnPipeline.reasonGuidanceIsNotShown(
            offersLookAtScreen: true,
            hasShownTheElfTheScreen: true,
            handoverCount: 1,
            showsMarksWhileActing: false
        )
        #expect(notShownReason == "not shown: on-screen marks are off during screen work; describe it instead")
        // Before any hand-over, the look-first rule alone applies, worded as before.
        #expect(CompanionTurnPipeline.reasonGuidanceIsNotShown(
            offersLookAtScreen: true, hasShownTheElfTheScreen: false, handoverCount: 0, showsMarksWhileActing: false
        ) == "not shown: look at the screen first (look_at_screen)")
        #expect(CompanionTurnPipeline.reasonGuidanceIsNotShown(
            offersLookAtScreen: true, hasShownTheElfTheScreen: true, handoverCount: 0, showsMarksWhileActing: false
        ) == nil)
        // Marks on: nothing new, even after a hand-over.
        #expect(CompanionTurnPipeline.reasonGuidanceIsNotShown(
            offersLookAtScreen: false, hasShownTheElfTheScreen: false, handoverCount: 3, showsMarksWhileActing: true
        ) == nil)
    }

    @Test func theMarksOffPromptTellsTheElfNotToPointAfterAHandOver() {
        let marksOffPrompt = CompanionPromptBuilder.systemPrompt(
            coordinateConvention: .imagePixels,
            guidanceEncoding: .nativeTools,
            handsScreenWorkToScreenAgent: true,
            showsMarksWhileActing: false
        )
        #expect(marksOffPrompt.contains("- after a hand-over, don't point or annotate: the user has marks switched off while acting. describe what the report says instead."))
        #expect(!marksOffPrompt.contains("point or annotate only on that one"))
        let marksOnPrompt = CompanionPromptBuilder.systemPrompt(
            coordinateConvention: .imagePixels,
            guidanceEncoding: .nativeTools,
            handsScreenWorkToScreenAgent: true
        )
        #expect(marksOnPrompt.contains("point or annotate only on that one"))
    }

    @Test func theLoopAnswersGuidanceWithTheReasonItIsGiven() async throws {
        let reason = ElfAgentLoop.guidanceNotShownBecauseMarksAreOffText
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            // No words with the pointing, so the Elf gets another round to read the answer.
            ScriptedLanguageModelProvider.toolCalls(
                [ScriptedLanguageModelProvider.toolCall("point_at", ["x": 1, "y": 1, "label": "Export"])]
            ),
            ScriptedLanguageModelProvider.reply("it's the export button."),
        ])
        let result = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "you're an elf", userText: "where?", tools: GuidanceToolDefinitions.toolDefinitions()),
            languageModelProvider: provider,
            toolRegistry: ElfToolRegistry(tools: []),
            toolContext: nil,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: 3,
            reasonGuidanceIsNotShown: { reason },
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
        #expect(result.guidanceToolCalls.isEmpty)
        let lastMessageBlocks = try #require(provider.receivedRequests.last?.messages.last?.content)
        let resultTexts: [String] = lastMessageBlocks.compactMap { block in
            if case let .toolResult(_, _, resultText) = block { return resultText }
            return nil
        }
        #expect(resultTexts == [reason])
    }
}
