//
//  ComputerUseRunTraceTests.swift
//  elfhubTests
//
//  Run traces, against a pretend screen whose every capture is told apart
//  by its bytes (the masked frame, and the unmasked comparison frame that
//  must never be stored): nothing at all while recording is off; a before
//  and an after for every action, the round's later actions getting their
//  own after; typed text only as its length; declined steps and waits kept;
//  the size cap and delete-all; old traces decoding with defaults; and the
//  test host writing only to a throwaway folder.
//

import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import elfhub

/// Every capture has its own bytes: "masked frame N" as the image the
/// model may be sent, "UNMASKED frame N" as the comparison frame.
@MainActor
final class TraceRecordingFakeScreen: ComputerUseScreen {
    var captureCount = 0
    var scriptedOutcomes: [ComputerUseActionOutcome] = []
    /// Where the coordinator would say the click really landed.
    var resolvedTargetScreenshotPixelToReturn: CGPoint?
    /// The screenshot each action was performed on, in order.
    var capturesPassedToPerform: [CompanionScreenCapture] = []
    /// Once this many actions were performed, the screen reads as locked.
    var locksAfterPerformCount: Int?

    static func maskedImageData(frameNumber: Int) -> Data { Data("masked frame \(frameNumber)".utf8) }
    static func unmaskedImageData(frameNumber: Int) -> Data { Data("UNMASKED frame \(frameNumber)".utf8) }

    static func capture(frameNumber: Int) -> CompanionScreenCapture {
        var capture = CompanionScreenCapture(
            imageData: maskedImageData(frameNumber: frameNumber),
            label: "user's screen",
            isCursorScreen: true,
            displayWidthInPoints: 1440,
            displayHeightInPoints: 900,
            displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            screenshotWidthInPixels: 1280,
            screenshotHeightInPixels: 800,
            displayID: 0
        )
        capture.comparisonImageData = unmaskedImageData(frameNumber: frameNumber)
        return capture
    }

    /// This many captures fail (from the next one) before they work again.
    var failingCaptureCount = 0

    func captureScreen() async throws -> CompanionScreenCapture {
        // As the live screen does: a locked screen is never captured.
        if let screenUnavailability = currentScreenUnavailability() {
            throw ComputerUseScreenUnavailableError(unavailability: screenUnavailability)
        }
        if failingCaptureCount > 0 {
            failingCaptureCount -= 1
            throw CocoaError(.featureUnsupported)
        }
        captureCount += 1
        return Self.capture(frameNumber: captureCount)
    }

    func captureScreenAfterSettling(previousCapture: CompanionScreenCapture) async throws -> CompanionScreenCapture {
        try await captureScreen()
    }

    func captureZoomedRegion(_ regionInScreenshotPixels: CGRect, of capture: CompanionScreenCapture) async throws -> Data { Data() }

    func perform(_ action: CompanionScreenAction, on capture: CompanionScreenCapture, stepDescription: String) async -> ComputerUseStepPerformance {
        capturesPassedToPerform.append(capture)
        let outcome = scriptedOutcomes.isEmpty ? .performed : scriptedOutcomes.removeFirst()
        return ComputerUseStepPerformance(
            outcome: outcome,
            receipt: nil,
            approvalWaitSeconds: 0,
            askedForApproval: false,
            resolvedTargetScreenshotPixel: resolvedTargetScreenshotPixelToReturn
        )
    }

    func currentScreenUnavailability() -> ComputerUseScreenUnavailability? {
        guard let locksAfterPerformCount, capturesPassedToPerform.count >= locksAfterPerformCount else { return nil }
        return .screenLocked
    }

    func pointerLocationInScreenshotPixels(on capture: CompanionScreenCapture) -> CGPoint? { nil }
    func wait(seconds: Double) async throws {}
    func describeInterface(on capture: CompanionScreenCapture) async -> String? { nil }
    func targetRegionChanged(since capture: CompanionScreenCapture, aroundScreenshotPixel screenshotPixel: CGPoint) async -> Bool { false }

    var browserPageReadingToReturn = BrowserPageReading.notRead(reason: BrowserPageReadingRules.notABrowserReason)
    func readBrowserPage() async -> BrowserPageReading { browserPageReadingToReturn }

    var browserPageElementFrameLookupToReturn = BrowserPageElementFrameLookup.pageChanged
    func browserPageElementFrameAfterBringingIntoView(elementNumber: Int, in pageMap: BrowserPageMap) async -> BrowserPageElementFrameLookup {
        browserPageElementFrameLookupToReturn
    }

    func coreGraphicsDisplayBounds(of capture: CompanionScreenCapture) -> CGRect { CGRect(x: 0, y: 0, width: 1440, height: 900) }
}

@MainActor
struct ComputerUseRunTraceTests {

    @Test func anEmptyListOfRunsSaysHowRunsGetThere() {
        #expect(ComputerUseRunTraceSettings.noRunsRecordedText(isRecordingRuns: false)
            == "No runs recorded. Turn on Record screen agent runs under Tools and capabilities › More.")
        // Already recording: there is nothing to turn on.
        #expect(ComputerUseRunTraceSettings.noRunsRecordedText(isRecordingRuns: true)
            == "No runs recorded yet. The screen agent's next runs are kept here.")
    }

    private func makeThrowawayStore(maximumTotalSizeInBytes: Int64 = ComputerUseRunTraceStore.defaultMaximumTotalSizeInBytes) -> ComputerUseRunTraceStore {
        ComputerUseRunTraceStore(
            rootFolderURL: FileManager.default.temporaryDirectory.appendingPathComponent("run-traces-\(UUID().uuidString)", isDirectory: true),
            maximumTotalSizeInBytes: maximumTotalSizeInBytes
        )
    }

    private func toolsetCall(_ identifier: String, _ memberName: String, _ argumentsJSON: String = "{}") -> LanguageModelToolCall {
        LanguageModelToolCall(toolCallIdentifier: identifier, toolName: memberName, argumentsJSON: argumentsJSON, toolsetName: "computer")
    }

    private func makeRecordedSession(
        screen: TraceRecordingFakeScreen,
        store: ComputerUseRunTraceStore,
        subtaskTask: String = "turn on dark mode"
    ) -> (session: ComputerUseSession, recorder: ComputerUseRunTraceRecorder) {
        let firstCapture = TraceRecordingFakeScreen.capture(frameNumber: 0)
        let recorder = ComputerUseRunTraceRecorder(
            identity: ComputerUseRunTraceIdentity(traceIdentifier: UUID(), runIdentifier: UUID(), modelName: "Claude · claude-opus-5-5"),
            elfName: "Juniper",
            subtaskTask: subtaskTask,
            firstCapture: firstCapture,
            store: store
        )
        let session = ComputerUseSession(
            screen: screen,
            firstCapture: firstCapture,
            coordinateConvention: .imagePixels,
            limits: .standard,
            traceRecorder: recorder
        )
        return (session, recorder)
    }

    private func imageData(of imageFileName: String?, in trace: ComputerUseRunTrace, store: ComputerUseRunTraceStore) -> Data? {
        store.imageURL(forFileName: imageFileName, inTraceWithIdentifier: trace.id).flatMap { try? Data(contentsOf: $0) }
    }

    private func makeToolContext() throws -> (toolContext: ElfToolContext, home: ElfHome) {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        var configuration = home.readConfiguration()
        configuration.identity.name = "Juniper"
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: configuration),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "turn on dark mode",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        return (toolContext, home)
    }

    private func reportBack(_ status: String, _ update: String) -> LanguageModelResponse {
        ScriptedLanguageModelProvider.toolCalls([
            ScriptedLanguageModelProvider.toolCall("report_back", ["status": status, "update": update]),
        ])
    }

    private func runSubtask(
        provider: ScriptedLanguageModelProvider,
        screen: TraceRecordingFakeScreen,
        store: ComputerUseRunTraceStore,
        traceIdentifier: UUID,
        recordsRunTraces: Bool,
        toolContext: ElfToolContext
    ) async throws -> ScreenAgentRunResult {
        try await ScreenAgentRunner.runSubtask(
            ScreenAgentSubtask(task: "turn on dark mode"),
            languageModelProvider: provider,
            screen: screen,
            firstCapture: TraceRecordingFakeScreen.capture(frameNumber: 0),
            limits: .forSubtask(maximumSteps: 15),
            requestBudget: ComputerUseRequestBudget(totalSteps: 15, deadline: nil),
            toolContext: toolContext,
            traceIdentity: ComputerUseRunTraceIdentity(traceIdentifier: traceIdentifier, runIdentifier: UUID(), modelName: "Claude"),
            runTraceStore: store,
            recordsRunTraces: recordsRunTraces,
            onStepPerformed: { _ in }
        )
    }

    // MARK: - Recording

    @Test func nothingIsRecordedWhenOff() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let store = makeThrowawayStore()
        let screen = TraceRecordingFakeScreen()
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([
                toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
                toolsetCall("b", "key", #"{"text":"return"}"#),
            ]),
            reportBack("done", "dark mode is on"),
        ])
        let traceIdentifier = UUID()
        let runResult = try await runSubtask(provider: provider, screen: screen, store: store, traceIdentifier: traceIdentifier,
                                             recordsRunTraces: false, toolContext: toolContext)
        #expect(runResult.report.ending == .reported)
        // Only the round's own settled look and the check before "done": no
        // capture between the steps.
        #expect(screen.captureCount == 2)
        #expect(!FileManager.default.fileExists(atPath: store.rootFolderURL.path))
        #expect(!store.containsTrace(withIdentifier: traceIdentifier))
        #expect(store.totalSizeInBytes() == 0)
    }

    @Test func aRecordedRunKeepsItsWordsEndingAndIdentity() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)], text: "opening Appearance"),
            reportBack("done", "dark mode is on"),
        ])
        let traceIdentifier = UUID()
        _ = try await runSubtask(provider: provider, screen: TraceRecordingFakeScreen(), store: store, traceIdentifier: traceIdentifier,
                                 recordsRunTraces: true, toolContext: toolContext)
        let trace = try #require(store.loadTrace(withIdentifier: traceIdentifier))
        #expect(trace.elfName == "Juniper")
        #expect(trace.modelName == "Claude")
        #expect(trace.subtaskTask == "turn on dark mode")
        #expect(trace.ending == .reported)
        #expect(trace.finishedAt != nil)
        #expect(trace.screenshotWidthInPixels == 1280)
        #expect(trace.displayWidthInPoints == 1440)
        #expect(trace.steps.count == 1)
        #expect(trace.steps.first?.modelText == "opening Appearance")
        #expect(trace.steps.first?.round == 1)
        #expect(store.listTraces().map(\.id) == [traceIdentifier])
    }

    @Test func aHandoverMarksTheSubtaskAsHavingATrace() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "turn on dark mode",
            prepareScreenAgent: { _ in
                .success(ScreenWorkForTurn.ScreenAgentSetup(
                    languageModelProvider: ScriptedLanguageModelProvider(scriptedResponses: [
                        ScriptedLanguageModelProvider.toolCalls([LanguageModelToolCall(toolCallIdentifier: "a", toolName: "left_click", argumentsJSON: #"{"coordinate":[100,200]}"#, toolsetName: "computer")]),
                        ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("report_back", ["status": "done", "update": "ok"])]),
                    ]),
                    screen: TraceRecordingFakeScreen(),
                    firstCapture: TraceRecordingFakeScreen.capture(frameNumber: 0),
                    modelName: "Claude"
                ))
            },
            runTraceStore: store,
            recordsRunTraces: { true }
        )
        _ = try await HandToScreenAgentTool(screenWork: screenWork).run(argumentsJSON: #"{"task":"turn on dark mode"}"#, context: toolContext)
        let subtaskRecord = try #require(screenWork.savedRun?.subtasks.first)
        #expect(subtaskRecord.hasTrace)
        let trace = try #require(store.loadTrace(withIdentifier: subtaskRecord.id))
        #expect(trace.runIdentifier == screenWork.savedRun?.id)
    }

    @Test func eachActionGetsABeforeAndAfter() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screen = TraceRecordingFakeScreen()
        screen.resolvedTargetScreenshotPixelToReturn = CGPoint(x: 104, y: 198)
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        _ = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        _ = await session.runStep([toolsetCall("b", "left_click", #"{"coordinate":[300,400]}"#)])
        #expect(await recorder.finish(ending: .reported, endingReason: nil))
        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        #expect(trace.steps.map(\.index) == [1, 2])
        #expect(trace.steps.map(\.round) == [1, 2])
        #expect(trace.steps.map(\.kind) == [.click, .click])
        #expect(trace.steps.allSatisfy { $0.outcome == .performed })
        // The marker sits where the click really landed.
        #expect(trace.steps.first?.targetScreenshotPixel == CGPoint(x: 104, y: 198))
        #expect(imageData(of: trace.steps[0].beforeImageFileName, in: trace, store: store) == TraceRecordingFakeScreen.maskedImageData(frameNumber: 0))
        #expect(imageData(of: trace.steps[0].afterImageFileName, in: trace, store: store) == TraceRecordingFakeScreen.maskedImageData(frameNumber: 1))
        #expect(imageData(of: trace.steps[1].afterImageFileName, in: trace, store: store) == TraceRecordingFakeScreen.maskedImageData(frameNumber: 2))
        // The first step's after is the second's before: one file, used twice.
        #expect(trace.steps[1].beforeImageFileName == trace.steps[0].afterImageFileName)
        #expect(trace.steps[0].beforeImageFileName == "001-before.jpg")
        #expect(trace.steps[0].afterImageFileName == "001-after.jpg")
        let storedImageFileNames = try FileManager.default.contentsOfDirectory(atPath: store.folderURL(forTraceWithIdentifier: trace.id).path)
            .filter { $0.hasSuffix(".jpg") }
        #expect(Set(storedImageFileNames) == ["001-before.jpg", "001-after.jpg", "002-after.jpg"])
        // Recording took no extra capture: each round's own look was enough.
        #expect(screen.captureCount == 2)
    }

    @Test func aRoundsLaterActionsGetTheirOwnAfter() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screen = TraceRecordingFakeScreen()
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        _ = await session.runStep([
            toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
            toolsetCall("b", "key", #"{"text":"cmd+a"}"#),
            toolsetCall("c", "key", #"{"text":"return"}"#),
        ])
        // The model's screenshot is still the one it saw, not the frames
        // taken for the trace in between.
        #expect(session.latestCapture.imageData == TraceRecordingFakeScreen.maskedImageData(frameNumber: 3))
        await recorder.finish(ending: .reported, endingReason: nil)
        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        #expect(trace.steps.count == 3)
        #expect(trace.steps.allSatisfy { $0.round == 1 })
        let afterFrames = trace.steps.map { imageData(of: $0.afterImageFileName, in: trace, store: store) }
        #expect(afterFrames == [1, 2, 3].map { TraceRecordingFakeScreen.maskedImageData(frameNumber: $0) })
        #expect(trace.steps[1].beforeImageFileName == trace.steps[0].afterImageFileName)
        #expect(trace.steps[2].beforeImageFileName == trace.steps[1].afterImageFileName)
        #expect(screen.captureCount == 3)
        // Every action was aimed at the screenshot the model saw, never at a
        // frame taken only for the trace.
        #expect(screen.capturesPassedToPerform.count == 3)
        #expect(screen.capturesPassedToPerform.allSatisfy { $0.imageData == TraceRecordingFakeScreen.maskedImageData(frameNumber: 0) })
    }

    @Test func noTraceFrameIsTakenOfALockedScreen() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screen = TraceRecordingFakeScreen()
        screen.locksAfterPerformCount = 1
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        let stepResult = await session.runStep([
            toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
            toolsetCall("b", "key", #"{"text":"return"}"#),
        ])
        await recorder.finish(ending: .usersStep, endingReason: ComputerUseScreenUnavailability.screenLocked.reason)
        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        #expect(trace.steps.count == 2)
        // The steps go without their afters rather than keep the lock screen.
        #expect(trace.steps.allSatisfy { $0.afterImageFileName == nil })
        // Not even the round's settled look: nothing is captured once the screen is locked.
        #expect(screen.captureCount == 0)
        #expect(stepResult.ending == .stopNow(spokenReason: "the screen locked."))
    }

    @Test func theRoundsWordsNeverKeepWhatItTyped() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let typedSecret = "4111 1111 1111 1111"
        let screen = TraceRecordingFakeScreen()
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        recorder.modelReplyTextArrived("i'll click the card field and type \(typedSecret), then press ok.")
        recorder.modelRoundEnded()
        _ = await session.runStep([
            toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
            toolsetCall("b", "type", "{\"text\":\"\(typedSecret)\"}"),
            // Too short to take out: "ok" stays readable.
            toolsetCall("c", "type", #"{"text":"ok"}"#),
        ])
        await recorder.finish(ending: .reported, endingReason: nil)
        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        #expect(trace.steps.count == 3)
        #expect(trace.steps.allSatisfy { $0.modelText == "i'll click the card field and type [typed text], then press ok." })
        let traceFileText = try String(contentsOf: store.folderURL(forTraceWithIdentifier: trace.id).appendingPathComponent(ComputerUseRunTraceStore.traceFileName), encoding: .utf8)
        #expect(!traceFileText.contains(typedSecret))
    }

    /// A round asked again after its reply broke off keeps only the words
    /// of the reply that arrived, not the broken one's as well.
    @Test func aRetriedRoundsWordsAreKeptOnce() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screen = TraceRecordingFakeScreen()
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        recorder.modelReplyTextArrived("i'll click Sa")
        recorder.modelRoundWasAskedAgain()
        recorder.modelReplyTextArrived("i'll click Save.")
        recorder.modelRoundEnded()
        _ = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        await recorder.finish(ending: .reported, endingReason: nil)
        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        #expect(trace.steps.first?.modelText == "i'll click Save.")
    }

    @Test func typedTextMentionedInAnotherRoundOrTheSubtaskIsNeverStored() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let typedEmailAddress = "john@example.com"
        let screen = TraceRecordingFakeScreen()
        let (session, recorder) = makeRecordedSession(
            screen: screen,
            store: store,
            subtaskTask: "put \(typedEmailAddress) in the email field"
        )
        // The round before the type step says what it will type…
        recorder.modelReplyTextArrived("next I'll type John@Example.com into the email field.")
        recorder.modelRoundEnded()
        _ = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        // …the type step's round says nothing…
        _ = await session.runStep([toolsetCall("b", "type", "{\"text\":\"\(typedEmailAddress)\"}")])
        // …and the round after names it again, with a card number on screen.
        recorder.modelReplyTextArrived("typed JOHN@EXAMPLE.COM; the card 4111 1111 1111 1111 is on file.")
        recorder.modelRoundEnded()
        _ = await session.runStep([toolsetCall("c", "key", #"{"text":"return"}"#)])
        await recorder.finish(ending: .reported, endingReason: nil)

        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        #expect(trace.steps.count == 3)
        #expect(trace.steps[0].modelText == "next I'll type [typed text] into the email field.")
        #expect(trace.steps[2].modelText == "typed [typed text]; the card [hidden number] is on file.")
        #expect(trace.subtaskTask == "put [typed text] in the email field")
        let traceFileText = try String(contentsOf: store.folderURL(forTraceWithIdentifier: trace.id).appendingPathComponent(ComputerUseRunTraceStore.traceFileName), encoding: .utf8)
        #expect(!traceFileText.lowercased().contains(typedEmailAddress))
        // Not just "4111": the file's random identifiers can hold those four characters.
        #expect(!traceFileText.contains("4111 1111"))
        #expect(!traceFileText.contains("41111111"))
    }

    @Test func aReportRoundsLastActionGetsAPlainCapture() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screen = TraceRecordingFakeScreen()
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        session.beginRound()
        await session.runCallInCurrentRound(toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#))
        _ = await session.finishRound(looksAtTheScreen: false)
        await recorder.finish(ending: .reported, endingReason: nil)
        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        #expect(imageData(of: trace.steps.first?.afterImageFileName, in: trace, store: store) == TraceRecordingFakeScreen.maskedImageData(frameNumber: 1))
    }

    @Test func aStepStoppedWhileFiringIsRecordedAsSuch() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screen = TraceRecordingFakeScreen()
        screen.scriptedOutcomes = [.stoppedWhileFiring]
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        _ = await session.runStep([toolsetCall("a", "type", #"{"text":"hunter2"}"#)])
        await recorder.finish(ending: .stoppedByUser, endingReason: nil)
        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        #expect(trace.steps.map(\.outcome) == [.stoppedWhileFiring])
        #expect(trace.steps.first?.recordLine == "type 7 characters")
    }

    @Test func typedTextIsOnlyALength() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let secretText = "hunter2 is my password"
        let screen = TraceRecordingFakeScreen()
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        _ = await session.runStep([toolsetCall("a", "type", "{\"text\":\"\(secretText)\"}")])
        // A declined type step is kept without its text too.
        screen.scriptedOutcomes = [.declinedByUser]
        _ = await session.runStep([toolsetCall("b", "type", "{\"text\":\"\(secretText)\"}")])
        // A failed type step whose reason quotes the text keeps only its length.
        let failedSession = makeRecordedSession(screen: screen, store: store)
        screen.scriptedOutcomes = [.notPerformed(reason: "type \"\(secretText)\" didn't go through.")]
        _ = await failedSession.session.runStep([toolsetCall("c", "type", "{\"text\":\"\(secretText)\"}")])
        await recorder.finish(ending: .stoppedByUser, endingReason: nil)
        await failedSession.recorder.finish(ending: .reported, endingReason: nil)
        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        #expect(trace.steps.map(\.kind) == [.type, .type])
        #expect(trace.steps.map(\.typedCharacterCount) == [secretText.count, secretText.count])
        #expect(trace.steps.allSatisfy { $0.recordLine == "type \(secretText.count) characters" })
        let failedTrace = try #require(store.loadTrace(withIdentifier: failedSession.recorder.trace.id))
        #expect(failedTrace.steps.first?.outcome == .failed)
        #expect(failedTrace.steps.first?.outcomeReason == "type \(secretText.count) characters didn't go through.")
        let failedTraceFileText = try String(contentsOf: store.folderURL(forTraceWithIdentifier: failedTrace.id).appendingPathComponent(ComputerUseRunTraceStore.traceFileName), encoding: .utf8)
        #expect(!failedTraceFileText.contains("hunter2"))
        let traceFileText = try String(contentsOf: store.folderURL(forTraceWithIdentifier: trace.id).appendingPathComponent(ComputerUseRunTraceStore.traceFileName), encoding: .utf8)
        #expect(!traceFileText.contains("hunter2"))
    }

    @Test func typedTextInsideALongerQuotedNameIsReplaced() {
        #expect(ComputerUseRunTraceRecorder.storedStepWords(
            "click “John Smith Toronto – Search” (AXButton, Safari)", typedTexts: ["john smith toronto"]
        ) == "click “[typed text] – Search” (AXButton, Safari)")
        #expect(ComputerUseRunTraceRecorder.storedStepWords(
            "click “Book” then “ok”", typedTexts: ["ok"]
        ) == "click “Book” then “[typed text]”")
    }

    @Test func aShortTypedNumberIsReplacedAsAWholeToken() {
        #expect(ComputerUseRunTraceRecorder.storedStepWords(
            "the field shows 123, not 1234 or 5123.", typedTexts: ["123"]
        ) == "the field shows [typed text], not 1234 or 5123.")
        #expect(ComputerUseRunTraceRecorder.storedStepWords(
            "wait 3 seconds", typedTexts: ["3"]
        ) == "wait 3 seconds")
        #expect(ComputerUseRunTraceRecorder.storedStepWords(
            "type 16 characters", typedTexts: []
        ) == "type 16 characters")
    }

    @Test func aCardNumberInAStepsReasonIsMasked() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screen = TraceRecordingFakeScreen()
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        let reasonWithCard = "the field “Card number” shows 4242 4242 4242 4242."
        screen.scriptedOutcomes = [.notPerformed(reason: reasonWithCard)]
        _ = await session.runStep([toolsetCall("click", "left_click", #"{"coordinate":[100,200]}"#)])
        await recorder.finish(ending: .modelFailed, endingReason: reasonWithCard)

        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        #expect(trace.steps.first?.outcomeReason?.contains("4242") == false)
        #expect(trace.steps.first?.outcomeReason?.contains("[hidden number]") == true)
        #expect(trace.endingReason?.contains("4242") == false)
        let traceFileURL = store.folderURL(forTraceWithIdentifier: trace.id)
            .appendingPathComponent(ComputerUseRunTraceStore.traceFileName)
        #expect(!(try String(contentsOf: traceFileURL, encoding: .utf8)).contains("4242 4242"))
    }

    @Test func aTypedFragmentDoesNotKeepTheRestOfAPersonalNumber() {
        #expect(ComputerUseRunTraceRecorder.storedStepWords(
            "SIN 046 454 286", typedTexts: ["046"]
        ) == "SIN [hidden number]")
    }

    @Test func roundAndSubtaskTextMaskPersonalNumbersThatOverlapTypedText() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screen = TraceRecordingFakeScreen()
        let (session, recorder) = makeRecordedSession(
            screen: screen, store: store, subtaskTask: "the screen shows SIN 046454286"
        )
        recorder.modelReplyTextArrived("the screen shows SIN 046454286")
        recorder.modelRoundEnded()
        _ = await session.runStep([toolsetCall("type", "type", #"{"text":"0464"}"#)])
        await recorder.finish(ending: .reported, endingReason: nil)

        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        #expect(trace.subtaskTask == "the screen shows SIN [hidden number]")
        #expect(trace.steps.first?.modelText == "the screen shows SIN [hidden number]")
    }

    @Test func aShortTypedTextNeverOverwritesTheReasonTheRunEnded() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screen = TraceRecordingFakeScreen()
        // "a" is inside "the Mac went to sleep.", but not quoted there.
        let sleepReason = ComputerUseScreenUnavailability.wentToSleep.reason
        screen.scriptedOutcomes = [.handedToUser(reason: sleepReason)]
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        _ = await session.runStep([toolsetCall("a", "type", #"{"text":"a"}"#)])
        await recorder.finish(ending: .usersStep, endingReason: sleepReason)
        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        let typeStep = try #require(trace.steps.first)
        #expect(typeStep.outcomeReason == sleepReason)
        #expect(trace.endingReason == sleepReason)
        // The replay still shows it as the run's end.
        #expect(ComputerUseRunReplayWording.screenUnavailability(endingStep: typeStep) == .wentToSleep)
    }

    @Test func onlyMaskedImagesAreStored() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screen = TraceRecordingFakeScreen()
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        _ = await session.runStep([
            toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#),
            toolsetCall("b", "wait", #"{"duration":1}"#),
        ])
        _ = await session.runStep([toolsetCall("c", "screenshot")])
        await recorder.finish(ending: .reported, endingReason: nil)
        let traceFolderURL = store.folderURL(forTraceWithIdentifier: recorder.trace.id)
        let storedImages = try FileManager.default.contentsOfDirectory(at: traceFolderURL, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "jpg" }
            .map { try Data(contentsOf: $0) }
        #expect(!storedImages.isEmpty)
        let maskedFrames = Set((0...screen.captureCount).map { TraceRecordingFakeScreen.maskedImageData(frameNumber: $0) })
        #expect(storedImages.allSatisfy { maskedFrames.contains($0) })
        #expect(storedImages.allSatisfy { String(decoding: $0, as: UTF8.self).contains("UNMASKED") == false })
    }

    @Test func aDeclinedStepIsRecordedWithItsReason() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screen = TraceRecordingFakeScreen()
        screen.scriptedOutcomes = [.declinedByUser]
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        _ = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        screen.scriptedOutcomes = [.handedToUser(reason: "that's a password field.")]
        let secondSession = makeRecordedSession(screen: screen, store: store)
        _ = await secondSession.session.runStep([toolsetCall("b", "left_click", #"{"coordinate":[100,200]}"#)])
        await recorder.finish(ending: .stoppedByUser, endingReason: nil)
        await secondSession.recorder.finish(ending: .usersStep, endingReason: "that's a password field.")

        let declinedTrace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        let declinedStep = try #require(declinedTrace.steps.first)
        #expect(declinedStep.outcome == .declined)
        #expect(declinedStep.outcomeReason == ComputerUseRunTraceStep.declinedReason)
        #expect(declinedStep.recordLine == "click here")
        #expect(declinedStep.targetScreenshotPixel == CGPoint(x: 100, y: 200))
        #expect(declinedStep.beforeImageFileName != nil)
        #expect(declinedStep.afterImageFileName == nil)
        #expect(declinedTrace.ending == .stoppedByUser)

        let usersStepTrace = try #require(store.loadTrace(withIdentifier: secondSession.recorder.trace.id))
        #expect(usersStepTrace.steps.first?.outcome == .usersStep)
        #expect(usersStepTrace.steps.first?.outcomeReason == "that's a password field.")
        #expect(usersStepTrace.ending == .usersStep)
        #expect(usersStepTrace.endingReason == "that's a password field.")
    }

    @Test func waitsAreRecorded() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screen = TraceRecordingFakeScreen()
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        _ = await session.runStep([toolsetCall("a", "wait", #"{"duration":2}"#)])
        // Over the single-wait limit: refused, and kept with why.
        _ = await session.runStep([toolsetCall("b", "wait", #"{"duration":100000}"#)])
        await recorder.finish(ending: .reported, endingReason: nil)
        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        #expect(trace.steps.map(\.kind) == [.wait, .wait])
        let finishedWait = trace.steps[0]
        #expect(finishedWait.outcome == .performed)
        #expect(finishedWait.secondsWaited == 2)
        #expect(imageData(of: finishedWait.beforeImageFileName, in: trace, store: store) == TraceRecordingFakeScreen.maskedImageData(frameNumber: 0))
        #expect(imageData(of: finishedWait.afterImageFileName, in: trace, store: store) == TraceRecordingFakeScreen.maskedImageData(frameNumber: 1))
        #expect(trace.steps[1].outcome == .refused)
        #expect(trace.steps[1].outcomeReason?.isEmpty == false)
    }

    @Test func aPageReadIsRecordedWithItsCountButNeverItsText() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screen = TraceRecordingFakeScreen()
        screen.browserPageReadingToReturn = .page(BrowserPageMap(
            mapIdentifier: UUID(),
            pageHost: "secret-host.example",
            pageTitle: "Secret page title",
            headings: ["Secret heading"],
            mainText: "Secret page text",
            elements: [
                BrowserPageElement(number: 1, roleName: "button", name: "Secret button", linkAddress: nil, stateText: nil, isEnabled: true,
                                   frameInCoreGraphicsGlobalCoordinates: CGRect(x: 10, y: 10, width: 10, height: 10)),
                BrowserPageElement(number: 2, roleName: "text field", name: "Secret field", linkAddress: nil, stateText: "= “Secret value”", isEnabled: true,
                                   frameInCoreGraphicsGlobalCoordinates: CGRect(x: 10, y: 30, width: 10, height: 10)),
            ],
            hasMoreThanListed: false,
            pageFrameInCoreGraphicsGlobalCoordinates: nil
        ))
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        let readPageCall = { (identifier: String) in
            LanguageModelToolCall(toolCallIdentifier: identifier, toolName: GuidanceToolDefinitions.readPageToolName, argumentsJSON: "{}")
        }
        _ = await session.runStep([readPageCall("r1")])
        screen.browserPageReadingToReturn = .notRead(reason: BrowserPageReadingRules.keptPrivateReason)
        _ = await session.runStep([readPageCall("r2")])
        await recorder.finish(ending: .reported, endingReason: nil)
        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        #expect(trace.steps.map(\.kind) == [.readPage, .readPage])
        #expect(trace.steps.map(\.recordLine) == ["read the page (2 elements)", "page not read"])
        #expect(trace.steps.map(\.outcome) == [.performed, .refused])
        #expect(trace.steps.allSatisfy { $0.beforeImageFileName == nil && $0.afterImageFileName == nil })
        // No capture was taken for reading the page.
        #expect(screen.captureCount == 0)
        let traceFolder = store.folderURL(forTraceWithIdentifier: trace.id)
        for storedFileName in try FileManager.default.contentsOfDirectory(atPath: traceFolder.path) {
            let storedText = String(decoding: try Data(contentsOf: traceFolder.appendingPathComponent(storedFileName)), as: UTF8.self)
            #expect(!storedText.contains("Secret"))
            #expect(!storedText.contains("secret-host"))
        }
        #expect(ComputerUseRunTraceStep.kind(ofCallNamed: "read_page") == .readPage)
    }

    @Test func aClickOnAPageElementIsRecordedAsAClickOnTheScrolledScreen() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screen = TraceRecordingFakeScreen()
        // Element 1's centre (180, 360) in points is (160, 320) in the 1280×800 screenshot.
        let applyButtonFrame = CGRect(x: 135, y: 350, width: 90, height: 20)
        screen.browserPageReadingToReturn = .page(BrowserPageMap(
            mapIdentifier: UUID(),
            pageHost: "jobs.example.com",
            pageTitle: "Jobs",
            headings: [],
            mainText: "",
            elements: [
                BrowserPageElement(number: 1, roleName: "button", name: "Apply", linkAddress: nil, stateText: nil, isEnabled: true,
                                   frameInCoreGraphicsGlobalCoordinates: applyButtonFrame),
            ],
            hasMoreThanListed: false,
            pageFrameInCoreGraphicsGlobalCoordinates: CGRect(x: 0, y: 100, width: 1440, height: 800)
        ))
        screen.browserPageElementFrameLookupToReturn = .inView(frameInCoreGraphicsGlobalCoordinates: applyButtonFrame, wasScrolledIntoView: true)
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        _ = await session.runStep([LanguageModelToolCall(toolCallIdentifier: "r", toolName: GuidanceToolDefinitions.readPageToolName, argumentsJSON: "{}")])
        _ = await session.runStep([
            toolsetCall("k", "key", #"{"text":"escape"}"#),
            LanguageModelToolCall(toolCallIdentifier: "c", toolName: GuidanceToolDefinitions.clickElementToolName, argumentsJSON: #"{"number":1}"#),
        ])
        await recorder.finish(ending: .reported, endingReason: nil)
        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        #expect(trace.steps.map(\.kind) == [.readPage, .key, .click])
        let keyStep = trace.steps[1]
        let clickStep = trace.steps[2]
        #expect(clickStep.outcome == .performed)
        #expect(clickStep.targetScreenshotPixel == CGPoint(x: 160, y: 320))
        // Frame 1 is the key's after, taken before anything scrolled; frame 2
        // the fresh capture after scrolling, which the click is made on and
        // which is its before; frame 3 the round's settled look.
        #expect(imageData(of: keyStep.afterImageFileName, in: trace, store: store) == TraceRecordingFakeScreen.maskedImageData(frameNumber: 1))
        #expect(imageData(of: clickStep.beforeImageFileName, in: trace, store: store) == TraceRecordingFakeScreen.maskedImageData(frameNumber: 2))
        #expect(imageData(of: clickStep.afterImageFileName, in: trace, store: store) == TraceRecordingFakeScreen.maskedImageData(frameNumber: 3))
        #expect(screen.capturesPassedToPerform.map(\.imageData) == [
            TraceRecordingFakeScreen.maskedImageData(frameNumber: 0),
            TraceRecordingFakeScreen.maskedImageData(frameNumber: 2),
        ])
        #expect(ComputerUseRunTraceStep.kind(ofCallNamed: "click_element") == .click)
    }

    @Test func aClickOnAPageElementWhoseFreshCaptureFailedIsRecordedAsRefused() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screen = TraceRecordingFakeScreen()
        let applyButtonFrame = CGRect(x: 135, y: 350, width: 90, height: 20)
        screen.browserPageReadingToReturn = .page(BrowserPageMap(
            mapIdentifier: UUID(),
            pageHost: "jobs.example.com",
            pageTitle: "Jobs",
            headings: [],
            mainText: "",
            elements: [
                BrowserPageElement(number: 1, roleName: "button", name: "Apply", linkAddress: nil, stateText: nil, isEnabled: true,
                                   frameInCoreGraphicsGlobalCoordinates: applyButtonFrame),
            ],
            hasMoreThanListed: false,
            pageFrameInCoreGraphicsGlobalCoordinates: CGRect(x: 0, y: 100, width: 1440, height: 800)
        ))
        screen.browserPageElementFrameLookupToReturn = .inView(frameInCoreGraphicsGlobalCoordinates: applyButtonFrame, wasScrolledIntoView: true)
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        _ = await session.runStep([LanguageModelToolCall(toolCallIdentifier: "r", toolName: GuidanceToolDefinitions.readPageToolName, argumentsJSON: "{}")])
        screen.failingCaptureCount = 1
        let stepResult = await session.runStep([
            LanguageModelToolCall(toolCallIdentifier: "c", toolName: GuidanceToolDefinitions.clickElementToolName, argumentsJSON: #"{"number":1}"#),
        ])
        await recorder.finish(ending: .reported, endingReason: nil)
        let clickResult = stepResult.resultBlocks.compactMap { resultBlock -> LanguageModelComputerToolResult? in
            if case let .computerToolResult(computerToolResult) = resultBlock { return computerToolResult }
            return nil
        }.first
        #expect(clickResult?.isError == true)
        #expect(clickResult?.resultText.hasPrefix("Error: couldn't take a screenshot (") == true)
        #expect(screen.capturesPassedToPerform.isEmpty)
        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        #expect(trace.steps.map(\.kind) == [.readPage, .click])
        #expect(trace.steps.last?.recordLine == "click element 1")
        #expect(trace.steps.last?.outcome == .refused)
        #expect(trace.steps.last?.outcomeReason?.hasPrefix("couldn't take a screenshot (") == true)
    }

    @Test func aRefusedCallsWordsAreCut() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let (session, recorder) = makeRecordedSession(screen: TraceRecordingFakeScreen(), store: store)
        let longActionName = String(repeating: "x", count: 500)
        _ = await session.runStep([
            LanguageModelToolCall(toolCallIdentifier: "a", toolName: "perform_screen_action", argumentsJSON: "{\"action\":\"\(longActionName)\"}"),
        ])
        await recorder.finish(ending: .reported, endingReason: nil)
        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        let refusedStep = try #require(trace.steps.first)
        #expect(refusedStep.outcome == .refused)
        #expect(refusedStep.recordLine.count == ComputerUseSession.maximumRefusedCallTraceCharacters)
        #expect((refusedStep.outcomeReason?.count ?? 0) <= ComputerUseSession.maximumRefusedCallTraceCharacters)
    }

    @Test func aWaitTheMacSleptThroughEndsTheTraceAsTheUsersStep() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        let screen = SleepingDuringWaitFakeScreen()
        let firstCapture = TraceRecordingFakeScreen.capture(frameNumber: 0)
        let recorder = ComputerUseRunTraceRecorder(
            identity: ComputerUseRunTraceIdentity(traceIdentifier: UUID(), runIdentifier: nil, modelName: "Claude"),
            elfName: "Juniper",
            subtaskTask: "wait for the export",
            firstCapture: firstCapture,
            store: store
        )
        let session = ComputerUseSession(screen: screen, firstCapture: firstCapture, coordinateConvention: .imagePixels, limits: .standard, traceRecorder: recorder)
        _ = await session.runStep([toolsetCall("a", "wait", #"{"duration":30}"#)])
        let unavailabilityReason = ComputerUseScreenUnavailability.wentToSleep.reason
        await recorder.finish(ending: .usersStep, endingReason: unavailabilityReason)
        let trace = try #require(store.loadTrace(withIdentifier: recorder.trace.id))
        #expect(trace.steps.first?.kind == .wait)
        #expect(trace.steps.first?.outcome == .usersStep)
        #expect(trace.steps.first?.outcomeReason == unavailabilityReason)
        #expect(trace.steps.first?.afterImageFileName == nil)
        #expect(trace.ending == .usersStep)
        #expect(trace.endingReason == unavailabilityReason)
        // No capture was taken of a sleeping or locked screen.
        #expect(screen.captureCount == 0)
    }

    // MARK: - The store

    @Test func theCapDeletesTheOldestTraces() throws {
        let store = makeThrowawayStore(maximumTotalSizeInBytes: 250)
        defer { store.deleteAllTraces() }
        let traceIdentifiersOldestFirst = [UUID(), UUID(), UUID()]
        for (traceNumber, traceIdentifier) in traceIdentifiersOldestFirst.enumerated() {
            try store.writeFrame(Data(repeating: 7, count: 100), named: "001-before.jpg", inTraceWithIdentifier: traceIdentifier)
            // An empty trace.json, so the folder counts as a finished trace
            // (not a leftover) and adds nothing to the sizes.
            try store.writeFrame(Data(), named: ComputerUseRunTraceStore.traceFileName, inTraceWithIdentifier: traceIdentifier)
            try FileManager.default.setAttributes(
                [.creationDate: Date(timeIntervalSince1970: 1_000_000 + Double(traceNumber) * 60)],
                ofItemAtPath: store.folderURL(forTraceWithIdentifier: traceIdentifier).path
            )
        }
        #expect(store.totalSizeInBytes() == 300)
        store.deleteOldestTracesWhileOverSizeCap(keepingTraceWithIdentifier: traceIdentifiersOldestFirst[2])
        #expect(store.totalSizeInBytes() == 200)
        let remainingFolderNames = try FileManager.default.contentsOfDirectory(atPath: store.rootFolderURL.path)
        #expect(Set(remainingFolderNames) == Set(traceIdentifiersOldestFirst.suffix(2).map(\.uuidString)))
    }

    @Test func framesLeftWithoutATraceAreRemovedButNotTheOneBeingRecorded() async throws {
        let store = makeThrowawayStore()
        defer { store.deleteAllTraces() }
        // elfhub quit mid-run: frames on disk, never a trace.json.
        let leftoverTraceIdentifier = UUID()
        try store.writeFrame(Data(repeating: 7, count: 100), named: "001-before.jpg", inTraceWithIdentifier: leftoverTraceIdentifier)
        // A run being recorded right now has frames and no trace.json yet either.
        let screen = TraceRecordingFakeScreen()
        let (session, recorder) = makeRecordedSession(screen: screen, store: store)
        _ = await session.runStep([toolsetCall("a", "left_click", #"{"coordinate":[100,200]}"#)])
        // The listing (and sizing, and pruning) clears the leftover.
        #expect(store.listTraces().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.folderURL(forTraceWithIdentifier: leftoverTraceIdentifier).path))
        _ = store.totalSizeInBytes()
        store.deleteOldestTracesWhileOverSizeCap()
        // The frames of the run in progress stay, and it finishes as a trace.
        await recorder.finish(ending: .reported, endingReason: nil)
        let finishedTrace = try #require(store.listTraces().first)
        #expect(finishedTrace.id == recorder.trace.id)
        #expect(store.beforeImageURL(of: try #require(finishedTrace.steps.first), inTraceWithIdentifier: finishedTrace.id) != nil)
    }

    @Test func deleteAllEmptiesTheFolder() throws {
        let store = makeThrowawayStore()
        defer { try? FileManager.default.removeItem(at: store.rootFolderURL) }
        let traceIdentifier = UUID()
        try store.writeFrame(Data("masked frame 0".utf8), named: "001-before.jpg", inTraceWithIdentifier: traceIdentifier)
        try store.writeTrace(ComputerUseRunTrace(
            id: traceIdentifier, elfName: "Juniper", modelName: "Claude", subtaskTask: "open Settings", startedAt: Date(),
            displayWidthInPoints: 1440, displayHeightInPoints: 900, screenshotWidthInPixels: 1280, screenshotHeightInPixels: 800
        ))
        #expect(store.listTraces().count == 1)
        #expect(store.totalSizeInBytes() > 0)
        store.deleteAllTraces()
        #expect(store.listTraces().isEmpty)
        #expect(store.totalSizeInBytes() == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.rootFolderURL.path).isEmpty)
    }

    @Test func aTraceDecodesWithDefaults() throws {
        let traceIdentifier = UUID()
        let olderTraceJSON = """
            {"id": "\(traceIdentifier.uuidString)", "ending": "somethingNewer", "steps": [{"kind": "teleport", "index": 1}, {}]}
            """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let trace = try decoder.decode(ComputerUseRunTrace.self, from: Data(olderTraceJSON.utf8))
        #expect(trace.id == traceIdentifier)
        #expect(trace.elfName.isEmpty)
        #expect(trace.ending == .interrupted)
        #expect(trace.displayScaleFactor == nil)
        #expect(trace.steps.count == 2)
        #expect(trace.steps[0].kind == .other)
        #expect(trace.steps[0].index == 1)
        #expect(trace.steps[1].outcome == .failed)
        #expect(trace.steps[1].beforeImageFileName == nil)
        #expect(trace.steps[1].modifierKeys.isEmpty)

        // A sub-task record from before traces says it has none.
        let olderSubtaskJSON = #"{"task": "open Settings", "modelName": "Claude"}"#
        let subtaskRecord = try JSONDecoder().decode(SavedScreenAgentSubtask.self, from: Data(olderSubtaskJSON.utf8))
        #expect(subtaskRecord.hasTrace == false)
    }

    @Test func theTestHostUsesAThrowawayFolder() {
        let defaultRootFolderPath = ComputerUseRunTraceStore.defaultRootFolderURL.standardizedFileURL.path
        #expect(defaultRootFolderPath.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path))
        #expect(defaultRootFolderPath.contains("\(ProcessInfo.processInfo.processIdentifier)"))
        #expect(!defaultRootFolderPath.contains("Application Support"))
        #expect(ComputerUseRunTraceStore.shared.rootFolderURL.standardizedFileURL.path == defaultRootFolderPath)
    }
}

/// A screen whose waits end because the Mac went to sleep.
@MainActor
private final class SleepingDuringWaitFakeScreen: ComputerUseScreen {
    var captureCount = 0
    func captureScreen() async throws -> CompanionScreenCapture {
        captureCount += 1
        return TraceRecordingFakeScreen.capture(frameNumber: captureCount)
    }
    func captureScreenAfterSettling(previousCapture: CompanionScreenCapture) async throws -> CompanionScreenCapture { try await captureScreen() }
    func captureZoomedRegion(_ regionInScreenshotPixels: CGRect, of capture: CompanionScreenCapture) async throws -> Data { Data() }
    func perform(_ action: CompanionScreenAction, on capture: CompanionScreenCapture, stepDescription: String) async -> ComputerUseStepPerformance {
        ComputerUseStepPerformance(outcome: .performed, receipt: nil, approvalWaitSeconds: 0, askedForApproval: false)
    }
    func pointerLocationInScreenshotPixels(on capture: CompanionScreenCapture) -> CGPoint? { nil }
    func wait(seconds: Double) async throws {
        throw ComputerUseScreenUnavailableError(unavailability: .wentToSleep)
    }
    func describeInterface(on capture: CompanionScreenCapture) async -> String? { nil }
    func targetRegionChanged(since capture: CompanionScreenCapture, aroundScreenshotPixel screenshotPixel: CGPoint) async -> Bool { false }
    func readBrowserPage() async -> BrowserPageReading { .notRead(reason: BrowserPageReadingRules.notABrowserReason) }
    func browserPageElementFrameAfterBringingIntoView(elementNumber: Int, in pageMap: BrowserPageMap) async -> BrowserPageElementFrameLookup { .pageChanged }
    func coreGraphicsDisplayBounds(of capture: CompanionScreenCapture) -> CGRect { CGRect(x: 0, y: 0, width: 1440, height: 900) }
}
