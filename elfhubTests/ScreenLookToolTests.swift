//
//  ScreenLookToolTests.swift
//  elfhubTests
//
//  The screen on request: a turn holds the screenshot taken when the
//  request ended and sends it only when the Elf calls look_at_screen — or
//  with the first message when the user drew on it, or when the model can't
//  ask. The first look gets the held screenshot, later ones a fresh capture;
//  pointing lands on the newest screenshot the Elf saw (a hand-over's too),
//  and chat saves nothing when it never looked.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ScreenLookToolTests {

    /// Fresh captures handed out in order, counting how often one was taken.
    @MainActor
    private final class FreshCaptureSource {
        var capturesToHandOut: [CompanionScreenCapture]
        var errorToThrow: Error?
        private(set) var captureCount = 0

        init(capturesToHandOut: [CompanionScreenCapture] = [], errorToThrow: Error? = nil) {
            self.capturesToHandOut = capturesToHandOut
            self.errorToThrow = errorToThrow
        }

        func capture() throws -> CompanionScreenCapture {
            captureCount += 1
            if let errorToThrow { throw errorToThrow }
            return capturesToHandOut.isEmpty
                ? FakeComputerUseScreen.capture(imageData: Data([0x00]))
                : capturesToHandOut.removeFirst()
        }
    }

    private let heldImageData = Data([0xFF, 0xD8, 0x01])
    private let firstFreshImageData = Data([0xFF, 0xD8, 0x02])
    private let secondFreshImageData = Data([0xFF, 0xD8, 0x03])

    private func makeToolContext() throws -> (toolContext: ElfToolContext, home: ElfHome) {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "what's this button?",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        return (toolContext, home)
    }

    private func makeScreenLook(heldImageData: Data?, freshCaptureSource: FreshCaptureSource) -> ScreenLookForTurn {
        ScreenLookForTurn(
            heldCaptures: heldImageData.map { [FakeComputerUseScreen.capture(imageData: $0)] } ?? [],
            coordinateConvention: .imagePixels,
            captureFreshScreen: { try freshCaptureSource.capture() }
        )
    }

    private func look(with screenLook: ScreenLookForTurn, toolContext: ElfToolContext) async throws -> ElfToolOutcome {
        try await LookAtScreenTool(screenLook: screenLook).run(argumentsJSON: "{}", context: toolContext)
    }

    // MARK: - What goes with the first message

    @Test func noImageIsSentWithoutInk() {
        let heldCaptures = [FakeComputerUseScreen.capture(imageData: heldImageData)]
        let offersLookAtScreen = CompanionTurnPipeline.offersLookAtScreen(
            modelSupportsVision: true,
            modelSupportsToolCalling: true,
            answeringElfHasTools: true
        )
        #expect(offersLookAtScreen)
        #expect(CompanionTurnPipeline.screenCapturesAttachedToFirstMessage(
            heldScreenCaptures: heldCaptures,
            modelSupportsVision: true,
            offersLookAtScreen: offersLookAtScreen,
            userDrewOnScreenshot: false
        ).isEmpty)
        // A text-only model never gets one, drawing or not.
        #expect(CompanionTurnPipeline.screenCapturesAttachedToFirstMessage(
            heldScreenCaptures: heldCaptures,
            modelSupportsVision: false,
            offersLookAtScreen: false,
            userDrewOnScreenshot: true
        ).isEmpty)
        // The Elf has seen nothing yet, so pointing has nowhere to land.
        let screenLook = makeScreenLook(heldImageData: heldImageData, freshCaptureSource: FreshCaptureSource())
        #expect(!screenLook.hasShownTheElfTheScreen)
        #expect(CompanionTurnPipeline.guidanceCaptures(latestCaptureShownToElf: screenLook.latestCaptureShownToElf).isEmpty)
    }

    @Test func inkAlwaysAttachesTheScreenshot() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let inkedCapture = FakeComputerUseScreen.capture(imageData: Data([0xFF, 0xD8, 0x0A]))
        let attachedCaptures = CompanionTurnPipeline.screenCapturesAttachedToFirstMessage(
            heldScreenCaptures: [inkedCapture],
            modelSupportsVision: true,
            offersLookAtScreen: true,
            userDrewOnScreenshot: true
        )
        #expect(attachedCaptures.map(\.imageData) == [inkedCapture.imageData])

        // It counts as shown: it's the first and the latest screen the Elf saw.
        let freshCaptureSource = FreshCaptureSource(capturesToHandOut: [FakeComputerUseScreen.capture(imageData: firstFreshImageData)])
        let screenLook = makeScreenLook(heldImageData: heldImageData, freshCaptureSource: freshCaptureSource)
        screenLook.recordCaptureAttachedToFirstMessage(inkedCapture)
        #expect(screenLook.hasShownTheElfTheScreen)
        #expect(screenLook.firstCaptureShownToElf?.imageData == inkedCapture.imageData)
        #expect(screenLook.latestCaptureShownToElf?.imageData == inkedCapture.imageData)

        // Something was shown already, so a look takes a fresh capture.
        let lookOutcome = try await look(with: screenLook, toolContext: toolContext)
        #expect(freshCaptureSource.captureCount == 1)
        #expect(lookOutcome.image?.data == firstFreshImageData)
        #expect(screenLook.firstCaptureShownToElf?.imageData == inkedCapture.imageData)

        // The note still says the image is attached.
        let inkNote = UserInkDescriber.promptNote(
            forStrokesInScreenshotPixels: [[CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100)]],
            convention: .imagePixels,
            sentImageSize: CGSize(width: 1280, height: 800)
        )
        #expect(inkNote?.contains("which you can see in the screenshot attached to this message") == true)
    }

    @Test func tagModelsStillGetTheScreenshot() {
        let heldCaptures = [FakeComputerUseScreen.capture(imageData: heldImageData)]
        // A model without tool calling can't ask, so it keeps getting it.
        let tagModelOffersLook = CompanionTurnPipeline.offersLookAtScreen(
            modelSupportsVision: true,
            modelSupportsToolCalling: false,
            answeringElfHasTools: true
        )
        #expect(!tagModelOffersLook)
        #expect(CompanionTurnPipeline.screenCapturesAttachedToFirstMessage(
            heldScreenCaptures: heldCaptures,
            modelSupportsVision: true,
            offersLookAtScreen: tagModelOffersLook,
            userDrewOnScreenshot: false
        ).map(\.imageData) == [heldImageData])
        // Nor can a turn without an Elf's tools.
        #expect(!CompanionTurnPipeline.offersLookAtScreen(
            modelSupportsVision: true,
            modelSupportsToolCalling: true,
            answeringElfHasTools: false
        ))

        // The tag model's prompt is unchanged.
        let tagPrompt = CompanionPromptBuilder.systemPrompt(
            coordinateConvention: .imagePixels,
            guidanceEncoding: .textTags,
            handsScreenWorkToScreenAgent: false
        )
        #expect(tagPrompt == CompanionPromptBuilder.systemPrompt(
            coordinateConvention: .imagePixels,
            guidanceEncoding: .textTags,
            handsScreenWorkToScreenAgent: false,
            looksAtScreenOnRequest: true
        ))
        #expect(tagPrompt.contains("you can see the screen they're working on."))
        #expect(!tagPrompt.contains("look_at_screen"))
    }

    @Test func anElfThatLooksIsToldHowInItsPrompt() {
        var elfPromptContext = ElfPromptContext.starter
        elfPromptContext.looksAtScreenOnRequest = true
        let prompt = CompanionPromptBuilder.systemPrompt(
            coordinateConvention: .imagePixels,
            guidanceEncoding: .nativeTools,
            handsScreenWorkToScreenAgent: true,
            elfPromptContext: elfPromptContext,
            looksAtScreenOnRequest: true
        )
        #expect(prompt.contains(ElfPromptContext.lookAtScreenOnRequestSentence))
        #expect(!prompt.contains("you can see the screen they're working on."))
        #expect(prompt.contains(CompanionPromptBuilder.lookFirstInstruction))
        // Looking comes before the answer when the question needs the screen.
        #expect(prompt.contains(CompanionPromptBuilder.toolGuidanceHowLineForScreenOnRequest))
        #expect(prompt.contains("when the question needs the screen, call look_at_screen first (a short \"let me look\" is fine) and answer once you've seen it."))
        #expect(prompt.contains("apart from look_at_screen, never call a tool without also replying in words"))
        #expect(!prompt.contains("how: always write your full spoken reply as normal text first"))
        #expect(prompt.contains(ModelCoordinateConvention.imagePixels.systemPromptCoordinateDescriptionForScreenshotsOnRequest))
        #expect(prompt.contains("acting on the screen: you can look at the user's screen (look_at_screen), but you don't click or type yourself."))
        #expect(prompt.contains("if no screenshot came with it, call look_at_screen before pointing, or describe what the report says."))
    }

    @Test func backgroundWorkersNeverLook() {
        let workerToolNames = ElfTaskScheduler.workerToolRegistry(session: ElfWorkerSession())
            .toolDefinitions(for: .backgroundWorker(taskInstruction: "x"), configuration: ElfConfiguration())
            .map(\.name)
        #expect(!workerToolNames.contains(LookAtScreenTool.toolName))
        let lookTool = LookAtScreenTool(screenLook: makeScreenLook(heldImageData: heldImageData, freshCaptureSource: FreshCaptureSource()))
        #expect(!lookTool.isAvailable(for: .backgroundWorker(taskInstruction: "x"), configuration: ElfConfiguration()))
        #expect(lookTool.isAvailable(for: .mainForeground, configuration: ElfConfiguration()))
        #expect(lookTool.isAvailable(for: .sideElfForeground, configuration: ElfConfiguration()))
    }

    // MARK: - Looking

    @Test func theFirstLookReturnsTheHeldCapture() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let freshCaptureSource = FreshCaptureSource()
        let screenLook = makeScreenLook(heldImageData: heldImageData, freshCaptureSource: freshCaptureSource)
        #expect(!toolContext.influencedBy.contains(.screen))

        let lookOutcome = try await look(with: screenLook, toolContext: toolContext)
        #expect(freshCaptureSource.captureCount == 0)
        #expect(lookOutcome.image?.data == heldImageData)
        #expect(!lookOutcome.isFailure)
        // Pointing always targets the newest screenshot the Elf saw.
        #expect(lookOutcome.invalidatesEarlierGuidance)
        // Claude drops an image's label inside a tool result, so the text says what it is and its size.
        #expect(lookOutcome.resultText == "here's the user's screen as it was when they finished asking; point_at and annotate now refer to this screenshot (image dimensions: 1280x800 pixels).")
        #expect(lookOutcome.image?.label.contains("image dimensions: 1280x800 pixels") == true)
        #expect(toolContext.influencedBy.contains(.screen))
        #expect(screenLook.firstCaptureShownToElf?.imageData == heldImageData)
        #expect(screenLook.latestCaptureShownToElf?.imageData == heldImageData)
        #expect(LookAtScreenTool.toolDefinition.name == "look_at_screen")
    }

    @Test func aSecondLookTakesAFreshCapture() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let freshCaptureSource = FreshCaptureSource(capturesToHandOut: [
            FakeComputerUseScreen.capture(imageData: firstFreshImageData),
            FakeComputerUseScreen.capture(imageData: secondFreshImageData),
        ])
        let screenLook = makeScreenLook(heldImageData: heldImageData, freshCaptureSource: freshCaptureSource)
        _ = try await look(with: screenLook, toolContext: toolContext)
        let secondLookOutcome = try await look(with: screenLook, toolContext: toolContext)
        #expect(freshCaptureSource.captureCount == 1)
        #expect(secondLookOutcome.image?.data == firstFreshImageData)
        #expect(secondLookOutcome.resultText.hasPrefix("here's the user's screen as it is now;"))
        #expect(secondLookOutcome.invalidatesEarlierGuidance)
        let thirdLookOutcome = try await look(with: screenLook, toolContext: toolContext)
        #expect(freshCaptureSource.captureCount == 2)
        #expect(thirdLookOutcome.image?.data == secondFreshImageData)
        // The question keeps the first; pointing lands on the newest.
        #expect(screenLook.firstCaptureShownToElf?.imageData == heldImageData)
        #expect(screenLook.latestCaptureShownToElf?.imageData == secondFreshImageData)
    }

    @Test func aFailedCaptureSaysSo() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let captureError = NSError(domain: "CompanionScreenCapture", code: -1, userInfo: [NSLocalizedDescriptionKey: "Screen Recording is off"])
        // No held capture (it failed at the end of the request), and the fresh one fails too.
        let screenLook = makeScreenLook(heldImageData: nil, freshCaptureSource: FreshCaptureSource(errorToThrow: captureError))
        let lookOutcome = try await look(with: screenLook, toolContext: toolContext)
        #expect(lookOutcome.isFailure)
        #expect(lookOutcome.resultText == "couldn't capture the screen: Screen Recording is off")
        #expect(lookOutcome.image == nil)
        #expect(!lookOutcome.invalidatesEarlierGuidance)
        #expect(!screenLook.hasShownTheElfTheScreen)
        #expect(!toolContext.influencedBy.contains(.screen))
    }

    // MARK: - Where pointing lands

    @Test func pointingLandsOnTheLatestScreenSeen() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let freshCaptureSource = FreshCaptureSource(capturesToHandOut: [FakeComputerUseScreen.capture(imageData: firstFreshImageData)])
        let screenLook = makeScreenLook(heldImageData: heldImageData, freshCaptureSource: freshCaptureSource)
        _ = try await look(with: screenLook, toolContext: toolContext)
        #expect(CompanionTurnPipeline.guidanceCaptures(latestCaptureShownToElf: screenLook.latestCaptureShownToElf).map(\.imageData) == [heldImageData])
        _ = try await look(with: screenLook, toolContext: toolContext)
        #expect(CompanionTurnPipeline.guidanceCaptures(latestCaptureShownToElf: screenLook.latestCaptureShownToElf).map(\.imageData) == [firstFreshImageData])
    }

    @Test func aHandOversFreshScreenshotBecomesTheLatest() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let freshCaptureSource = FreshCaptureSource(capturesToHandOut: [FakeComputerUseScreen.capture(imageData: secondFreshImageData)])
        let screenLook = makeScreenLook(heldImageData: heldImageData, freshCaptureSource: freshCaptureSource)
        let screenAgentProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([LanguageModelToolCall(
                toolCallIdentifier: "click-1",
                toolName: "left_click",
                argumentsJSON: #"{"coordinate":[100,200]}"#,
                toolsetName: "computer"
            )]),
            ScriptedLanguageModelProvider.toolCalls([
                ScriptedLanguageModelProvider.toolCall("report_back", ["status": "done", "update": "dark mode is on"]),
            ]),
        ])
        var capturesAfterWork = [FakeComputerUseScreen.capture(imageData: firstFreshImageData), nil]
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "turn on dark mode",
            prepareScreenAgent: { _ in
                .success(ScreenWorkForTurn.ScreenAgentSetup(
                    languageModelProvider: screenAgentProvider,
                    screen: FakeComputerUseScreen(),
                    firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
                ))
            },
            captureScreenForElf: { _ in capturesAfterWork.removeFirst() },
            screenLook: screenLook
        )
        let handOverOutcome = try await HandToScreenAgentTool(screenWork: screenWork)
            .run(argumentsJSON: #"{"task":"turn on dark mode"}"#, context: toolContext)
        #expect(handOverOutcome.image?.data == firstFreshImageData)
        #expect(screenLook.latestCaptureShownToElf?.imageData == firstFreshImageData)
        #expect(CompanionTurnPipeline.guidanceCaptures(latestCaptureShownToElf: screenLook.latestCaptureShownToElf).map(\.imageData) == [firstFreshImageData])
        // Not the question's screenshot: the Elf never looked.
        #expect(screenLook.firstCaptureShownToElf == nil)

        // The screen changed, so a look now takes a fresh capture, not the held one.
        let lookOutcome = try await look(with: screenLook, toolContext: toolContext)
        #expect(freshCaptureSource.captureCount == 1)
        #expect(lookOutcome.image?.data == secondFreshImageData)
        #expect(screenLook.latestCaptureShownToElf?.imageData == secondFreshImageData)
        #expect(screenLook.firstCaptureShownToElf == nil)
    }

    @Test func aHandOverWithoutAFreshScreenshotLeavesNothingToPointOn() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let screenLook = makeScreenLook(heldImageData: heldImageData, freshCaptureSource: FreshCaptureSource())
        _ = try await look(with: screenLook, toolContext: toolContext)
        #expect(screenLook.hasShownTheElfTheScreen)
        // The screen agent acted and no screenshot could be taken.
        screenLook.recordScreenAfterScreenAgentWork(nil)
        #expect(!screenLook.hasShownTheElfTheScreen)
        #expect(CompanionTurnPipeline.guidanceCaptures(latestCaptureShownToElf: screenLook.latestCaptureShownToElf).isEmpty)
        #expect(screenLook.firstCaptureShownToElf?.imageData == heldImageData)
    }

    // MARK: - What's saved

    @Test func nothingIsSavedWhenTheElfNeverLooked() {
        let neverLooked = CompanionTurnPipeline.savedTurnScreenshots(
            firstCaptureShownToElf: nil,
            latestCaptureShownToElf: nil,
            heldScreenshotJPEGDataBeforeInk: nil,
            marksWerePlaced: false
        )
        #expect(neverLooked.questionScreenshotJPEGData == nil)
        #expect(neverLooked.replyScreenshotJPEGData == nil)

        // Looked once and pointed: the question keeps it, and the marks are drawn over it.
        let heldCapture = FakeComputerUseScreen.capture(imageData: heldImageData)
        let lookedOnce = CompanionTurnPipeline.savedTurnScreenshots(
            firstCaptureShownToElf: heldCapture,
            latestCaptureShownToElf: heldCapture,
            heldScreenshotJPEGDataBeforeInk: nil,
            marksWerePlaced: true
        )
        #expect(lookedOnce.questionScreenshotJPEGData == heldImageData)
        #expect(lookedOnce.replyScreenshotJPEGData == nil)

        // Marks on a later screenshot are kept with that one, as the reply's own.
        let freshCapture = FakeComputerUseScreen.capture(imageData: firstFreshImageData)
        let lookedAgain = CompanionTurnPipeline.savedTurnScreenshots(
            firstCaptureShownToElf: heldCapture,
            latestCaptureShownToElf: freshCapture,
            heldScreenshotJPEGDataBeforeInk: nil,
            marksWerePlaced: true
        )
        #expect(lookedAgain.questionScreenshotJPEGData == heldImageData)
        #expect(lookedAgain.replyScreenshotJPEGData == firstFreshImageData)
        // No marks, no reply screenshot.
        #expect(CompanionTurnPipeline.savedTurnScreenshots(
            firstCaptureShownToElf: heldCapture,
            latestCaptureShownToElf: freshCapture,
            heldScreenshotJPEGDataBeforeInk: nil,
            marksWerePlaced: false
        ).replyScreenshotJPEGData == nil)

        // Only a hand-over's screenshot: nothing with the question.
        let onlyHandedOver = CompanionTurnPipeline.savedTurnScreenshots(
            firstCaptureShownToElf: nil,
            latestCaptureShownToElf: freshCapture,
            heldScreenshotJPEGDataBeforeInk: nil,
            marksWerePlaced: true
        )
        #expect(onlyHandedOver.questionScreenshotJPEGData == nil)
        #expect(onlyHandedOver.replyScreenshotJPEGData == firstFreshImageData)

        // The user drew: the question keeps the screenshot without the ink (chat redraws it).
        let inkedCapture = FakeComputerUseScreen.capture(imageData: Data([0xFF, 0xD8, 0x0A]))
        let drewOnIt = CompanionTurnPipeline.savedTurnScreenshots(
            firstCaptureShownToElf: inkedCapture,
            latestCaptureShownToElf: inkedCapture,
            heldScreenshotJPEGDataBeforeInk: heldImageData,
            marksWerePlaced: true
        )
        #expect(drewOnIt.questionScreenshotJPEGData == heldImageData)
        #expect(drewOnIt.replyScreenshotJPEGData == nil)
    }

    @Test func aLookAfterAHandOverIsNotSavedAsTheQuestions() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let freshCaptureSource = FreshCaptureSource(capturesToHandOut: [FakeComputerUseScreen.capture(imageData: firstFreshImageData)])
        let screenLook = makeScreenLook(heldImageData: heldImageData, freshCaptureSource: freshCaptureSource)
        // The screen agent changed the screen before the Elf ever looked.
        screenLook.recordScreenAfterScreenAgentWork(FakeComputerUseScreen.capture(imageData: secondFreshImageData))
        let lookOutcome = try await look(with: screenLook, toolContext: toolContext)
        #expect(lookOutcome.image?.data == firstFreshImageData)
        // Not the screen as the user asked, so not the question's screenshot…
        #expect(screenLook.firstCaptureShownToElf == nil)
        let savedScreenshots = CompanionTurnPipeline.savedTurnScreenshots(
            firstCaptureShownToElf: screenLook.firstCaptureShownToElf,
            latestCaptureShownToElf: screenLook.latestCaptureShownToElf,
            heldScreenshotJPEGDataBeforeInk: nil,
            marksWerePlaced: true
        )
        #expect(savedScreenshots.questionScreenshotJPEGData == nil)
        // …but the reply's own, when its marks landed on it.
        #expect(savedScreenshots.replyScreenshotJPEGData == firstFreshImageData)

        // Nor is a fresh capture taken because the held one failed.
        let (otherToolContext, otherHome) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: otherHome.directory) }
        let screenLookWithoutHeldCapture = makeScreenLook(
            heldImageData: nil,
            freshCaptureSource: FreshCaptureSource(capturesToHandOut: [FakeComputerUseScreen.capture(imageData: firstFreshImageData)])
        )
        _ = try await look(with: screenLookWithoutHeldCapture, toolContext: otherToolContext)
        #expect(screenLookWithoutHeldCapture.latestCaptureShownToElf?.imageData == firstFreshImageData)
        #expect(screenLookWithoutHeldCapture.firstCaptureShownToElf == nil)
    }

    // MARK: - A held capture that failed

    @Test func aFailedHeldCaptureDoesNotFailTheTurn() async throws {
        let captureError = NSError(domain: "CompanionScreenCapture", code: -1, userInfo: [NSLocalizedDescriptionKey: "Screen Recording is off"])
        // An Elf that looks on request may never need the screen: the turn runs with none held.
        let turnMayGoWithoutOne = CompanionTurnPipeline.turnMayGoWithoutAHeldCapture(
            modelSupportsVision: true,
            modelSupportsToolCalling: true,
            answeringElfHasTools: true,
            userDrewOnScreen: false
        )
        #expect(turnMayGoWithoutOne)
        let heldCaptures = try await CompanionTurnPipeline.heldScreenCaptures(turnMayGoWithoutOne: turnMayGoWithoutOne) {
            throw captureError
        }
        #expect(heldCaptures.isEmpty)

        // A later look tries a fresh capture and reports that failure.
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let freshCaptureSource = FreshCaptureSource(errorToThrow: captureError)
        let screenLook = ScreenLookForTurn(
            heldCaptures: heldCaptures,
            coordinateConvention: .imagePixels,
            captureFreshScreen: { try freshCaptureSource.capture() }
        )
        let lookOutcome = try await look(with: screenLook, toolContext: toolContext)
        #expect(freshCaptureSource.captureCount == 1)
        #expect(lookOutcome.isFailure)
        #expect(lookOutcome.resultText == "couldn't capture the screen: Screen Recording is off")

        // When an image must go with the first message, the failure stands as before.
        #expect(!CompanionTurnPipeline.turnMayGoWithoutAHeldCapture(
            modelSupportsVision: true,
            modelSupportsToolCalling: true,
            answeringElfHasTools: true,
            userDrewOnScreen: true
        ))
        #expect(!CompanionTurnPipeline.turnMayGoWithoutAHeldCapture(
            modelSupportsVision: true,
            modelSupportsToolCalling: false,
            answeringElfHasTools: true,
            userDrewOnScreen: false
        ))
        await #expect(throws: NSError.self) {
            try await CompanionTurnPipeline.heldScreenCaptures(turnMayGoWithoutOne: false) { throw captureError }
        }
        // Stopping the turn still stops it.
        await #expect(throws: CancellationError.self) {
            try await CompanionTurnPipeline.heldScreenCaptures(turnMayGoWithoutOne: true) { throw CancellationError() }
        }
    }

    // MARK: - A key-up screenshot still being taken

    @Test func theFirstLookAwaitsAPendingHeldCapture() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        // The key-up capture finishes only once the look is waiting for it.
        let (captureGate, openCaptureGate) = AsyncStream<Void>.makeStream()
        let pendingHeldCapture = PendingHeldScreenCapture(
            displayID: 1,
            captureTask: Task { [heldImageData] in
                for await _ in captureGate { break }
                return [FakeComputerUseScreen.capture(imageData: heldImageData)]
            }
        )
        let freshCaptureSource = FreshCaptureSource()
        let screenLook = ScreenLookForTurn(
            heldCaptures: [],
            pendingHeldCapture: pendingHeldCapture,
            coordinateConvention: .imagePixels,
            captureFreshScreen: { try freshCaptureSource.capture() }
        )
        let lookTask = Task { try await look(with: screenLook, toolContext: toolContext) }
        openCaptureGate.yield(())
        openCaptureGate.finish()
        let lookOutcome = try await lookTask.value
        #expect(lookOutcome.image?.data == heldImageData)
        #expect(lookOutcome.resultText.hasPrefix("here's the user's screen as it was when they finished asking"))
        #expect(freshCaptureSource.captureCount == 0)
        #expect(screenLook.firstCaptureShownToElf?.imageData == heldImageData)
    }

    @Test func aPendingHeldCaptureThatFailedOrDoesNotFitFallsBackToAFreshOne() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let failedHeldCapture = PendingHeldScreenCapture(displayID: 1, captureTask: Task { nil })
        let freshCaptureSource = FreshCaptureSource(capturesToHandOut: [FakeComputerUseScreen.capture(imageData: firstFreshImageData)])
        let screenLookAfterFailure = ScreenLookForTurn(
            heldCaptures: [],
            pendingHeldCapture: failedHeldCapture,
            coordinateConvention: .imagePixels,
            captureFreshScreen: { try freshCaptureSource.capture() }
        )
        let outcomeAfterFailure = try await look(with: screenLookAfterFailure, toolContext: toolContext)
        #expect(outcomeAfterFailure.image?.data == firstFreshImageData)
        #expect(freshCaptureSource.captureCount == 1)
        #expect(screenLookAfterFailure.firstCaptureShownToElf == nil)

        // Sized for another model: a fresh one at this model's size instead.
        let oversizedHeldCapture = PendingHeldScreenCapture(displayID: 1, captureTask: Task { [heldImageData] in
            [FakeComputerUseScreen.capture(imageData: heldImageData)]
        })
        let secondFreshCaptureSource = FreshCaptureSource(capturesToHandOut: [FakeComputerUseScreen.capture(imageData: secondFreshImageData)])
        let screenLookWithOversizedCapture = ScreenLookForTurn(
            heldCaptures: [],
            pendingHeldCapture: oversizedHeldCapture,
            heldCapturesFitTheModel: { _ in false },
            coordinateConvention: .imagePixels,
            captureFreshScreen: { try secondFreshCaptureSource.capture() }
        )
        let outcomeWithOversizedCapture = try await look(with: screenLookWithOversizedCapture, toolContext: toolContext)
        #expect(outcomeWithOversizedCapture.image?.data == secondFreshImageData)
        #expect(secondFreshCaptureSource.captureCount == 1)
    }

    @Test func aTurnWhoseElfMayNeverLookDoesNotWaitForTheKeyUpCapture() async throws {
        // Takes five seconds: waiting for it would show in the time taken.
        let slowHeldCapture = PendingHeldScreenCapture(displayID: 1, captureTask: Task { [heldImageData] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            return [FakeComputerUseScreen.capture(imageData: heldImageData)]
        })
        defer { slowHeldCapture.captureTask.cancel() }
        let startedAt = Date()
        let useWhenTheElfLooksOnRequest = await CompanionTurnPipeline.pendingHeldCaptureUse(
            for: slowHeldCapture,
            turnMayGoWithoutOne: true,
            fitsTheModel: { _ in true }
        )
        #expect(Date().timeIntervalSince(startedAt) < 2, "the turn shouldn't wait for a screenshot the Elf may never ask for")
        guard case let .leftForTheFirstLook(pendingHeldCaptureForFirstLook) = useWhenTheElfLooksOnRequest else {
            Issue.record("expected the capture to be left for the first look, got \(useWhenTheElfLooksOnRequest)")
            return
        }
        #expect(pendingHeldCaptureForFirstLook.displayID == 1)

        // Needed now (the user drew, or the model can't ask): awaited.
        let finishedHeldCapture = PendingHeldScreenCapture(displayID: 1, captureTask: Task { [heldImageData] in
            [FakeComputerUseScreen.capture(imageData: heldImageData)]
        })
        let useWhenNeededNow = await CompanionTurnPipeline.pendingHeldCaptureUse(
            for: finishedHeldCapture,
            turnMayGoWithoutOne: false,
            fitsTheModel: { _ in true }
        )
        guard case let .ready(readyCaptures) = useWhenNeededNow else {
            Issue.record("expected the capture to be ready, got \(useWhenNeededNow)")
            return
        }
        #expect(readyCaptures.first?.imageData == heldImageData)
        // A failed or oversized one is taken again.
        let failedUse = await CompanionTurnPipeline.pendingHeldCaptureUse(
            for: PendingHeldScreenCapture(displayID: 1, captureTask: Task { nil }),
            turnMayGoWithoutOne: false,
            fitsTheModel: { _ in true }
        )
        let oversizedUse = await CompanionTurnPipeline.pendingHeldCaptureUse(
            for: finishedHeldCapture,
            turnMayGoWithoutOne: false,
            fitsTheModel: { _ in false }
        )
        guard case .captureAgain = failedUse, case .captureAgain = oversizedUse else {
            Issue.record("expected both to be taken again, got \(failedUse) and \(oversizedUse)")
            return
        }
    }

    // MARK: - A locked screen

    @Test func noLookWhileTheScreenIsLocked() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        var sessionUnavailability: ComputerUseScreenUnavailability? = .screenLocked
        let freshCaptureSource = FreshCaptureSource()
        let screenLook = ScreenLookForTurn(
            heldCaptures: [FakeComputerUseScreen.capture(imageData: heldImageData)],
            coordinateConvention: .imagePixels,
            currentScreenUnavailability: { sessionUnavailability },
            captureFreshScreen: { try freshCaptureSource.capture() }
        )
        let lockedOutcome = try await look(with: screenLook, toolContext: toolContext)
        #expect(lockedOutcome.isFailure)
        #expect(lockedOutcome.resultText == "couldn't look: the screen locked.")
        #expect(lockedOutcome.image == nil)
        #expect(!screenLook.hasShownTheElfTheScreen)
        #expect(freshCaptureSource.captureCount == 0)
        #expect(!toolContext.influencedBy.contains(.screen))

        // Unlocked again: the look works, and still gets the held screenshot.
        sessionUnavailability = nil
        let unlockedOutcome = try await look(with: screenLook, toolContext: toolContext)
        #expect(unlockedOutcome.image?.data == heldImageData)
    }

    @Test func aLookTakenWhileTheScreenLockedIsNotShown() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        var sessionUnavailability: ComputerUseScreenUnavailability?
        let freshCaptureSource = FreshCaptureSource()
        let screenLook = ScreenLookForTurn(
            heldCaptures: [],
            coordinateConvention: .imagePixels,
            currentScreenUnavailability: { sessionUnavailability },
            captureFreshScreen: {
                // The screen locks while the picture is being taken.
                sessionUnavailability = .screenLocked
                return try freshCaptureSource.capture()
            }
        )
        let outcome = try await look(with: screenLook, toolContext: toolContext)
        #expect(outcome.isFailure)
        #expect(outcome.resultText == "couldn't look: the screen locked.")
        #expect(outcome.image == nil)
        #expect(!screenLook.hasShownTheElfTheScreen)
        #expect(!toolContext.influencedBy.contains(.screen))
    }

    // MARK: - When the voice screenshot is taken

    @Test func theVoicePrefetchHappensAtKeyUp() {
        #expect(CompanionManager.takesHeldScreenshot(onShortcutTransition: .released, pushToTalkWasRecording: true))
        #expect(!CompanionManager.takesHeldScreenshot(onShortcutTransition: .pressed, pushToTalkWasRecording: true))
        #expect(!CompanionManager.takesHeldScreenshot(onShortcutTransition: .pressed, pushToTalkWasRecording: false))
        // After Esc there's no recording, and nothing to take it for.
        #expect(!CompanionManager.takesHeldScreenshot(onShortcutTransition: .released, pushToTalkWasRecording: false))
        #expect(!CompanionManager.takesHeldScreenshot(onShortcutTransition: .none, pushToTalkWasRecording: true))
    }

    @Test func aKeyUpScreenshotNoTurnTookIsDropped() async {
        let heldVoiceScreenCapture = HeldVoiceScreenCapture()
        heldVoiceScreenCapture.startCapture { [FakeComputerUseScreen.capture(imageData: Data([0x01]))] }
        #expect(heldVoiceScreenCapture.isHoldingACapture)
        // Still transcribing: kept for the turn.
        heldVoiceScreenCapture.dropIfNoTurnTookIt(dictationIsInProgress: true)
        #expect(heldVoiceScreenCapture.isHoldingACapture)
        // Dictation ended with no turn (nothing said, a quick tap): dropped.
        heldVoiceScreenCapture.dropIfNoTurnTookIt(dictationIsInProgress: false)
        #expect(!heldVoiceScreenCapture.isHoldingACapture)
        #expect(heldVoiceScreenCapture.takeForTurn() == nil)

        // A turn takes it: nothing is left held, and the turn still gets it.
        heldVoiceScreenCapture.startCapture(displayID: 4) { [FakeComputerUseScreen.capture(imageData: Data([0x02]))] }
        let takenCapture = heldVoiceScreenCapture.takeForTurn()
        #expect(!heldVoiceScreenCapture.isHoldingACapture)
        // Its display is known before the screenshot is done.
        #expect(takenCapture?.displayID == 4)
        heldVoiceScreenCapture.dropIfNoTurnTookIt(dictationIsInProgress: false)
        #expect(await takenCapture?.captureTask.value?.first?.imageData == Data([0x02]))

        // Esc, or an answer to a consent card: dropped.
        heldVoiceScreenCapture.startCapture { [FakeComputerUseScreen.capture(imageData: Data([0x03]))] }
        heldVoiceScreenCapture.drop()
        #expect(!heldVoiceScreenCapture.isHoldingACapture)
    }
}
