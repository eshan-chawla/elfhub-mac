//
//  ScreenMarksTests.swift
//  elfhubTests
//
//  Marks that last (Show S1): ids in the annotate tool and the annotation
//  tags, edits by id (move, erase, emphasis, add to), the board that keeps
//  the marks on screen, their lifetime in the overlay (they outlive the
//  turn until the page changes, Esc, or a next turn's marks replace them),
//  the app-switch page watch and the words that tell the Elf about them.
//

import AppKit
import Combine
import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ScreenMarksTests {

    private let displayFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)

    private func placedMark(
        _ markIdentifier: String?,
        shape: PlacedAnnotationShape = .circle(center: CGPoint(x: 100, y: 100), radius: 20),
        label: String? = nil
    ) -> PlacedAnnotation {
        var placedAnnotation = PlacedAnnotation(shape: shape, label: label, displayFrame: displayFrame)
        placedAnnotation.markIdentifier = markIdentifier
        return placedAnnotation
    }

    // MARK: - Identifiers

    @Test func aNameUsedTwiceInOneReplyIsGivenToTheFirstMarkAndTheRepeatsAreRenamed() {
        let annotations = (1...3).map { _ in
            ScreenAnnotation(shape: .circle(center: .zero, radius: 4), label: nil, screenNumber: nil, markIdentifier: "save")
        } + [ScreenAnnotation(shape: .circle(center: .zero, radius: 4), label: nil, screenNumber: nil, markIdentifier: "save-2")]
        let identified = ScreenMarkIdentifiers.assigningIdentifiers(to: annotations, identifiersOnScreen: ["save-3"])
        // "save-2" is the reply's own name for its fourth mark and "save-3" is
        // on screen, so the repeats take the next free numbers.
        #expect(identified.map(\.markIdentifier) == ["save", "save-4", "save-5", "save-2"])
    }

    @Test func requestedIdentifiersAreSanitizedIntoShortSlugs() {
        #expect(ScreenMarkIdentifiers.sanitized("Save Arrow") == "save-arrow")
        #expect(ScreenMarkIdentifiers.sanitized("  #total_1 ") == "total_1")
        #expect(ScreenMarkIdentifiers.sanitized("") == nil)
        #expect(ScreenMarkIdentifiers.sanitized("!!!") == nil)
        #expect(ScreenMarkIdentifiers.sanitized(nil) == nil)
        let longIdentifier = String(repeating: "a", count: 80)
        #expect(ScreenMarkIdentifiers.sanitized(longIdentifier)?.count == ScreenMarkIdentifiers.maximumIdentifierLength)
    }

    @Test func marksWithoutAnIdentifierGetOneNotInUseOnScreenOrInTheReply() {
        let annotations = [
            ScreenAnnotation(shape: .circle(center: .zero, radius: 4), label: nil, screenNumber: nil),
            ScreenAnnotation(shape: .circle(center: .zero, radius: 4), label: nil, screenNumber: nil, markIdentifier: "Save Arrow"),
            ScreenAnnotation(shape: .circle(center: .zero, radius: 4), label: nil, screenNumber: nil),
        ]
        let identified = ScreenMarkIdentifiers.assigningIdentifiers(to: annotations, identifiersOnScreen: ["mark-1"])
        #expect(identified.map(\.markIdentifier) == ["mark-2", "save-arrow", "mark-3"])
    }

    // MARK: - Board

    @Test func aNextTurnsNewMarksReplaceTheOnesOnScreen() {
        var board = ScreenMarkBoard()
        board.apply(newMarks: [placedMark("a"), placedMark("b")], edits: .none)
        board.apply(newMarks: [placedMark("c")], edits: .none)
        #expect(board.marks.map(\.markIdentifier) == ["c"])
    }

    @Test func drawingAMarkAgainWithItsIdentifierMovesItAndKeepsTheOthers() {
        var board = ScreenMarkBoard()
        board.apply(newMarks: [
            placedMark("save-arrow", shape: .arrow(tail: CGPoint(x: 0, y: 0), head: CGPoint(x: 10, y: 10))),
            placedMark("total"),
        ], edits: .none)
        let movedArrowShape = PlacedAnnotationShape.arrow(tail: CGPoint(x: 0, y: 0), head: CGPoint(x: 300, y: 40))
        board.apply(newMarks: [placedMark("save-arrow", shape: movedArrowShape)], edits: .none)
        #expect(board.marks.map(\.markIdentifier) == ["save-arrow", "total"])
        #expect(board.marks.first?.shape == movedArrowShape)
    }

    @Test func erasingByIdentifierRemovesOnlyThatMark() {
        var board = ScreenMarkBoard()
        board.apply(newMarks: [placedMark("a"), placedMark("b")], edits: .none)
        board.apply(newMarks: [], edits: ScreenMarkEdits(erasedMarkIdentifiers: ["b"]))
        #expect(board.marks.map(\.markIdentifier) == ["a"])
    }

    @Test func erasingAnUnknownMarkChangesNothing() {
        var board = ScreenMarkBoard()
        board.apply(newMarks: [placedMark("a")], edits: .none)
        board.apply(newMarks: [], edits: ScreenMarkEdits(erasedMarkIdentifiers: ["nope"]))
        #expect(board.marks.map(\.markIdentifier) == ["a"])
    }

    @Test func emphasisChangesTheStyleInPlaceWithoutRedrawingTheMark() {
        var board = ScreenMarkBoard()
        board.apply(newMarks: [placedMark("a")], edits: .none)
        let viewIdentityBefore = board.marks.first?.id
        board.apply(newMarks: [], edits: ScreenMarkEdits(emphasisChanges: [ScreenMarkEmphasisChange(markIdentifier: "a", emphasis: .dashed)]))
        #expect(board.marks.first?.emphasis == .dashed)
        #expect(board.marks.first?.id == viewIdentityBefore)
    }

    @Test func keepingTheOtherMarksAddsNewOnesBesideThem() {
        var board = ScreenMarkBoard()
        board.apply(newMarks: [placedMark("a"), placedMark("b")], edits: .none)
        board.apply(newMarks: [placedMark("c")], edits: ScreenMarkEdits(keepsOtherMarks: true))
        #expect(board.marks.map(\.markIdentifier) == ["a", "b", "c"])
    }

    @Test func aTurnWithNoMarksLeavesTheBoardAlone() {
        var board = ScreenMarkBoard()
        board.apply(newMarks: [placedMark("a")], edits: .none)
        #expect(board.apply(newMarks: [], edits: .none) == false)
        #expect(board.marks.map(\.markIdentifier) == ["a"])
    }

    @Test func theBoardHoldsAtMostSixMarksByTakingDownTheOldestUntouchedOnes() {
        var board = ScreenMarkBoard()
        board.apply(newMarks: (1...4).map { placedMark("old-\($0)") }, edits: .none)
        board.apply(newMarks: (1...4).map { placedMark("new-\($0)") }, edits: ScreenMarkEdits(keepsOtherMarks: true))
        #expect(board.marks.count == ScreenMarkBoard.maximumMarksOnScreen)
        // The newest marks are all kept; the oldest ones come down.
        #expect(board.marks.map(\.markIdentifier) == ["old-3", "old-4", "new-1", "new-2", "new-3", "new-4"])
        #expect(board.markIdentifiersTakenDownToMakeRoom == ["old-1", "old-2"])
    }

    @Test func aMarkThisReplyChangedIsNotTakenDownToMakeRoom() {
        var board = ScreenMarkBoard()
        board.apply(newMarks: (1...4).map { placedMark("old-\($0)") }, edits: .none)
        var edits = ScreenMarkEdits(keepsOtherMarks: true)
        edits.addEmphasisChange(ofMarkIdentifier: "old-1", emphasisName: "bold")
        board.apply(newMarks: (1...3).map { placedMark("new-\($0)") }, edits: edits)
        #expect(board.marks.map(\.markIdentifier) == ["old-1", "old-3", "old-4", "new-1", "new-2", "new-3"])
        #expect(board.markIdentifiersTakenDownToMakeRoom == ["old-2"])
        // The next change that makes room for nothing says so.
        board.apply(newMarks: [], edits: ScreenMarkEdits(erasedMarkIdentifiers: ["old-3"]))
        #expect(board.markIdentifiersTakenDownToMakeRoom.isEmpty)
    }

    @Test func theElfIsToldWhichMarksCameDownToMakeRoom() {
        let marksOnScreen = (1...4).map { placedMark("old-\($0)") }
        let newMarks = (1...4).map { placedMark("new-\($0)") }
        let takenDown = ScreenMarkBoard.markIdentifiersTakenDownToMakeRoom(
            marksOnScreen: marksOnScreen,
            newMarks: newMarks,
            edits: ScreenMarkEdits(keepsOtherMarks: true)
        )
        #expect(takenDown == ["old-1", "old-2"])
        let historyText = CompanionTurnPipeline.assistantTextForHistory(
            spokenText: "and these",
            notepad: nil,
            fileChanges: [],
            placedAnnotations: newMarks,
            marksTakenDownToMakeRoom: takenDown
        )
        #expect(historyText.contains("taken down to keep at most six on screen: old-1, old-2"))
        let keepingCall = LanguageModelToolCall(
            toolCallIdentifier: "call-1",
            toolName: GuidanceToolDefinitions.annotateToolName,
            argumentsJSON: #"{"shape":"circle","x":1,"y":2,"radius":3,"keep_other_marks":true}"#
        )
        #expect(GuidanceToolDefinitions.shownResultText(for: keepingCall).contains("the oldest ones this reply didn't change come down"))
    }

    @Test func erasingOrRestylingAMarkThatIsGoneDoesNotKeepTheOthers() {
        var board = ScreenMarkBoard()
        board.apply(newMarks: [placedMark("first")], edits: .none)
        var edits = ScreenMarkEdits(erasedMarkIdentifiers: ["long-gone"])
        edits.addEmphasisChange(ofMarkIdentifier: "also-gone", emphasisName: "bold")
        board.apply(newMarks: [placedMark("second")], edits: edits)
        // Nothing on screen was referred to: the new mark replaces the old.
        #expect(board.marks.map(\.markIdentifier) == ["second"])
    }

    @Test func marksWithoutAnIdentifierStillGetOneOnTheBoard() {
        var board = ScreenMarkBoard()
        board.apply(newMarks: [placedMark(nil), placedMark(nil)], edits: .none)
        #expect(board.marks.map(\.markIdentifier) == ["mark-1", "mark-2"])
    }

    // MARK: - Tags

    @Test func annotationTagsCarryAnIdentifierAfterTheirName() {
        let result = ScreenAnnotationParser.parseScreenAnnotations(
            from: "click save [ARROW#save:1,2,3,4:Save] then [NOTE#tip:5,6:todo: fix] done"
        )
        #expect(result.annotations.map(\.markIdentifier) == ["save", "tip"])
        #expect(result.annotations.first?.label == "Save")
        #expect(result.annotations.last?.shape == .note(anchor: CGPoint(x: 5, y: 6), text: "todo: fix"))
        #expect(result.spokenText == "click save then done")
    }

    @Test func eraseEmphasisAndKeepTagsBecomeEditsAndAreNeverSpoken() {
        let result = ScreenAnnotationParser.parseScreenAnnotations(
            from: "gone [ERASE:Save Arrow] and this one stands out [EMPHASIS:total:dashed][EMPHASIS:x:purple][KEEP_MARKS]"
        )
        #expect(result.markEdits.erasedMarkIdentifiers == ["save-arrow"])
        #expect(result.markEdits.emphasisChanges == [ScreenMarkEmphasisChange(markIdentifier: "total", emphasis: .dashed)])
        #expect(result.markEdits.keepsOtherMarks)
        #expect(result.spokenText == "gone and this one stands out")
    }

    @Test func taggedReplyCarriesItsEditsThroughTheDecoder() {
        let result = TagGuidanceDecoder.decode(responseText: "moved it [ARROW#save:1,2,3,4][KEEP_MARKS][POINT:none]")
        #expect(result.annotations.first?.markIdentifier == "save")
        #expect(result.markEdits.keepsOtherMarks)
        #expect(result.spokenText == "moved it")
    }

    @Test func markTagsWithIdentifiersAreSilent() {
        #expect(SpokenSentenceSegmenter.speakableText(fromPartialResponse: "Look here. [ARROW#save:1,2,3,4:Save]") == "Look here. ")
        #expect(SpokenSentenceSegmenter.speakableText(fromPartialResponse: "Look here. [ARROW#sa") == "Look here. ")
        #expect(SpokenSentenceSegmenter.speakableText(fromPartialResponse: "Gone. [ERASE:save] [KEEP_MARKS] ok") == "Gone.   ok")
        #expect(SpokenSentenceSegmenter.speakableText(fromPartialResponse: "Wait [KEEP_MA") == "Wait ")
    }

    // MARK: - Tools

    private func toolCall(_ argumentsJSON: String) -> LanguageModelToolCall {
        LanguageModelToolCall(toolCallIdentifier: "c", toolName: "annotate", argumentsJSON: argumentsJSON)
    }

    @Test func theAnnotateToolTakesAnIdentifierAndAnEmphasis() {
        let result = ToolCallGuidanceDecoder.decode(responseText: "", toolCalls: [
            toolCall(#"{"shape":"arrow","x":1,"y":2,"x2":3,"y2":4,"id":"Save Arrow","emphasis":"bold"}"#),
        ])
        #expect(result.annotations.first?.markIdentifier == "save-arrow")
        #expect(result.annotations.first?.emphasis == .bold)
    }

    @Test func theAnnotateToolErasesRestylesAndKeepsByIdentifier() {
        let result = ToolCallGuidanceDecoder.decode(responseText: "", toolCalls: [
            toolCall(#"{"id":"total","erase":true}"#),
            toolCall(#"{"id":"save","emphasis":"dashed"}"#),
            toolCall(#"{"shape":"circle","x":1,"y":2,"radius":5,"keep_other_marks":true}"#),
            toolCall(#"{"erase":true}"#),
        ])
        #expect(result.markEdits.erasedMarkIdentifiers == ["total"])
        #expect(result.markEdits.emphasisChanges == [ScreenMarkEmphasisChange(markIdentifier: "save", emphasis: .dashed)])
        #expect(result.markEdits.keepsOtherMarks)
        #expect(result.annotations.count == 1)
    }

    @Test func askingForAColourIsAnsweredThatMarksStayInThePensColour() {
        let colourCall = toolCall(#"{"id":"save","color":"blue"}"#)
        let resultText = GuidanceToolDefinitions.shownResultText(for: colourCall)
        #expect(resultText.contains("colours aren't available"))
        #expect(GuidanceToolDefinitions.shownResultText(for: toolCall(#"{"shape":"circle","x":1,"y":2,"radius":5}"#))
            == ElfAgentLoop.guidanceToolResultText)
        // A colour alone (no emphasis, no shape) changes nothing.
        let decoded = ToolCallGuidanceDecoder.decode(responseText: "", toolCalls: [colourCall])
        #expect(decoded.markEdits == .none)
        #expect(decoded.annotations.isEmpty)
    }

    @Test func theAnnotateToolDescribesIdentifiersAndNoColours() {
        let schemaProperties = GuidanceToolDefinitions.annotateToolDefinition.inputSchema["properties"] as? [String: Any]
        #expect(schemaProperties?["id"] != nil)
        #expect(schemaProperties?["erase"] != nil)
        #expect(schemaProperties?["emphasis"] != nil)
        #expect(schemaProperties?["keep_other_marks"] != nil)
        #expect(schemaProperties?["color"] == nil)
    }

    // MARK: - Words for the Elf

    @Test func theElfIsToldWhichMarksAreStillOnScreenAndHowToChangeThem() {
        let marks = [
            placedMark("save-arrow", shape: .arrow(tail: .zero, head: CGPoint(x: 5, y: 5)), label: "Save"),
            placedMark("mark-2", shape: .highlight(frame: CGRect(x: 0, y: 0, width: 10, height: 10))),
        ]
        let toolNote = ScreenMarkSummary.promptNote(marksOnScreen: marks, usesTools: true)
        #expect(toolNote?.contains("save-arrow (arrow, \"Save\")") == true)
        #expect(toolNote?.contains("mark-2 (highlight)") == true)
        #expect(toolNote?.contains("keep_other_marks") == true)
        let tagNote = ScreenMarkSummary.promptNote(marksOnScreen: marks, usesTools: false)
        #expect(tagNote?.contains("[ERASE:id]") == true)
        #expect(tagNote?.contains("[KEEP_MARKS]") == true)
        #expect(ScreenMarkSummary.promptNote(marksOnScreen: [], usesTools: true) == nil)
    }

    @Test func historyRemembersTheIdentifiersOfTheMarksATurnDrew() {
        let historyText = CompanionTurnPipeline.assistantTextForHistory(
            spokenText: "this one",
            notepad: nil,
            fileChanges: [],
            placedAnnotations: [placedMark("total", shape: .highlight(frame: CGRect(x: 0, y: 0, width: 4, height: 4)), label: "with tax")]
        )
        #expect(historyText.contains("total (highlight, \"with tax\")"))
    }

    @Test func historyLeavesOutMarksWithNoName() {
        var unnamedCircle = placedMark("x", shape: .circle(center: .zero, radius: 3))
        unnamedCircle.markIdentifier = nil
        #expect(ScreenMarkSummary.historyNote(placedAnnotations: [unnamedCircle]) == nil)
    }

    // MARK: - Lifetime in the overlay

    private func makeOverlayModel() -> (CompanionEventBus, ScreenGuidanceOverlayModel, ManuallyFiredScheduler) {
        let companionEventBus = CompanionEventBus()
        let manuallyFiredScheduler = ManuallyFiredScheduler()
        let overlayModel = ScreenGuidanceOverlayModel(
            eventBus: companionEventBus,
            audioPowerLevelPublisher: Just(CGFloat(0)).eraseToAnyPublisher(),
            scheduleDelayedAction: { delaySeconds, action in
                manuallyFiredScheduler.schedule(delaySeconds: delaySeconds, action: action)
            }
        )
        return (companionEventBus, overlayModel, manuallyFiredScheduler)
    }

    private func letEventsArrive() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @Test func marksOutliveTheTurnAndItsTimersUntilEsc() async {
        let (companionEventBus, overlayModel, manuallyFiredScheduler) = makeOverlayModel()
        defer { manuallyFiredScheduler.cancelEverything() }
        companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: displayFrame))
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [placedMark("a")], markEdits: .none))
        companionEventBus.emit(.speechStarted)
        companionEventBus.emit(.speechFinished)
        companionEventBus.emit(.turnFinished)
        await letEventsArrive()
        manuallyFiredScheduler.fireEverything()
        #expect(overlayModel.activeAnnotations.map(\.markIdentifier) == ["a"])

        // The next turn starting leaves them up: the user may be asking about them.
        companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: displayFrame))
        await letEventsArrive()
        #expect(overlayModel.activeAnnotations.map(\.markIdentifier) == ["a"])

        companionEventBus.emit(.allGuidanceDismissed)
        await letEventsArrive()
        #expect(overlayModel.activeAnnotations.isEmpty)
    }

    @Test func aFollowUpMovesTheMarkItNamesAndANewDrawingReplacesThem() async {
        let (companionEventBus, overlayModel, manuallyFiredScheduler) = makeOverlayModel()
        defer { manuallyFiredScheduler.cancelEverything() }
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [
            placedMark("save-arrow", shape: .arrow(tail: .zero, head: CGPoint(x: 10, y: 10))),
            placedMark("total"),
        ], markEdits: .none))
        let movedShape = PlacedAnnotationShape.arrow(tail: .zero, head: CGPoint(x: 400, y: 10))
        companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: displayFrame))
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [placedMark("save-arrow", shape: movedShape)], markEdits: .none))
        await letEventsArrive()
        #expect(overlayModel.activeAnnotations.map(\.markIdentifier) == ["save-arrow", "total"])
        #expect(overlayModel.activeAnnotations.first?.shape == movedShape)

        companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: displayFrame))
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [placedMark("fresh")], markEdits: .none))
        await letEventsArrive()
        #expect(overlayModel.activeAnnotations.map(\.markIdentifier) == ["fresh"])
    }

    @Test func marksWhosePageChangedAreTakenDown() async {
        let (companionEventBus, overlayModel, manuallyFiredScheduler) = makeOverlayModel()
        defer { manuallyFiredScheduler.cancelEverything() }
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [placedMark("a"), placedMark("b")], markEdits: .none))
        companionEventBus.emit(.screenMarksLeftTheirPage(markIdentifiers: ["a"]))
        await letEventsArrive()
        #expect(overlayModel.activeAnnotations.map(\.markIdentifier) == ["b"])
        #expect(overlayModel.hasVisibleGuidance)
    }

    // MARK: - Page watch (app switches)

    @Test func switchingToAnotherAppTakesTheMarksDownButElfhubItselfDoesNot() {
        var pageWatch = ScreenMarkPageWatch(elfhubProcessIdentifier: 1)
        pageWatch.marksPlaced(frontmostProcessIdentifier: 50)
        #expect(pageWatch.applicationActivated(processIdentifier: 1) == false)
        #expect(pageWatch.applicationActivated(processIdentifier: 50) == false)
        #expect(pageWatch.applicationActivated(processIdentifier: 77) == true)
    }

    @Test func marksPlacedWhileElfhubWasInFrontBelongToTheNextAppBroughtForward() {
        var pageWatch = ScreenMarkPageWatch(elfhubProcessIdentifier: 1)
        pageWatch.marksPlaced(frontmostProcessIdentifier: 1)
        #expect(pageWatch.applicationActivated(processIdentifier: 50) == false)
        #expect(pageWatch.applicationActivated(processIdentifier: 77) == true)
    }

    @Test func withNoMarksUpAppSwitchesMeanNothing() {
        var pageWatch = ScreenMarkPageWatch(elfhubProcessIdentifier: 1)
        pageWatch.marksPlaced(frontmostProcessIdentifier: 50)
        pageWatch.marksCleared()
        #expect(pageWatch.applicationActivated(processIdentifier: 77) == false)
    }

    @Test func anotherWindowOfTheSameAppComingForwardTakesTheMarksDown() {
        var pageWatch = ScreenMarkPageWatch(elfhubProcessIdentifier: 1)
        pageWatch.marksPlaced(frontmostProcessIdentifier: 50, frontmostWindowIdentifier: 500)
        #expect(pageWatch.frontmostWindowChanged(processIdentifier: 50, windowIdentifier: 500) == false)
        // elfhub's own windows (typing a follow-up) don't count.
        #expect(pageWatch.frontmostWindowChanged(processIdentifier: 1, windowIdentifier: 900) == false)
        #expect(pageWatch.frontmostWindowChanged(processIdentifier: 50, windowIdentifier: 501) == true)
    }

    @Test func marksPlacedOverElfhubBelongToTheNextWindowBroughtForward() {
        var pageWatch = ScreenMarkPageWatch(elfhubProcessIdentifier: 1)
        pageWatch.marksPlaced(frontmostProcessIdentifier: 1, frontmostWindowIdentifier: 900)
        #expect(pageWatch.frontmostWindowChanged(processIdentifier: 50, windowIdentifier: 500) == false)
        #expect(pageWatch.frontmostWindowChanged(processIdentifier: 50, windowIdentifier: 501) == true)
    }

    @Test func anotherSpaceTakesTheMarksDown() {
        var pageWatch = ScreenMarkPageWatch(elfhubProcessIdentifier: 1)
        #expect(pageWatch.activeSpaceChanged() == false)
        pageWatch.marksPlaced(frontmostProcessIdentifier: 50, frontmostWindowIdentifier: 500)
        #expect(pageWatch.activeSpaceChanged() == true)
    }

    @Test func thePageTrackerTakesMarksDownOnAnotherSpaceOrWindow() async {
        let companionEventBus = CompanionEventBus()
        let activeSpaceChanges = PassthroughSubject<Void, Never>()
        var marksOnScreen: [PlacedAnnotation] = []
        var frontmostWindow: (processIdentifier: pid_t, windowIdentifier: CGWindowID)? = (50, 500)
        var leftPageIdentifiers: [[String]] = []
        var requestedWaits: [TimeInterval] = []
        let subscription = companionEventBus.events.sink { event in
            if case let .screenMarksLeftTheirPage(markIdentifiers) = event { leftPageIdentifiers.append(markIdentifiers) }
        }
        defer { subscription.cancel() }
        let pageTracker = ScreenMarkPageTracker(
            companionEventBus: companionEventBus,
            marksOnScreen: { marksOnScreen },
            elfhubProcessIdentifier: 1,
            frontmostProcessIdentifier: { 50 },
            activatedApplicationProcessIdentifiers: PassthroughSubject<pid_t, Never>().eraseToAnyPublisher(),
            activeSpaceChanges: activeSpaceChanges.eraseToAnyPublisher(),
            frontmostWindow: { frontmostWindow },
            // Tests check the window by hand.
            sleep: { seconds in
                requestedWaits.append(seconds)
                try? await Task.sleep(nanoseconds: 3_600_000_000_000)
            }
        )
        pageTracker.start()
        defer { pageTracker.stop() }
        marksOnScreen = [placedMark("a")]
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: marksOnScreen, markEdits: .none))
        await letEventsArrive()
        #expect(pageTracker.isWatchingTheFrontmostWindow)
        #expect(requestedWaits == [ScreenMarkPageTracker.frontmostWindowCheckIntervalSeconds])
        pageTracker.checkFrontmostWindow()
        #expect(leftPageIdentifiers.isEmpty)
        frontmostWindow = (50, 501)
        pageTracker.checkFrontmostWindow()
        #expect(leftPageIdentifiers == [["a"]])
        #expect(!pageTracker.isWatchingTheFrontmostWindow)

        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: marksOnScreen, markEdits: .none))
        await letEventsArrive()
        activeSpaceChanges.send(())
        await letEventsArrive()
        #expect(leftPageIdentifiers == [["a"], ["a"]])
        #expect(ScreenMarkPageTracker.frontmostWindowCheckIntervalSeconds == 0.5)
    }

    @Test func thePageTrackerTakesEveryMarkDownWhenAnotherAppComesForward() async {
        let companionEventBus = CompanionEventBus()
        let activatedApplications = PassthroughSubject<pid_t, Never>()
        var marksOnScreen: [PlacedAnnotation] = []
        var leftPageIdentifiers: [[String]] = []
        let subscription = companionEventBus.events.sink { event in
            if case let .screenMarksLeftTheirPage(markIdentifiers) = event { leftPageIdentifiers.append(markIdentifiers) }
        }
        defer { subscription.cancel() }
        let pageTracker = ScreenMarkPageTracker(
            companionEventBus: companionEventBus,
            marksOnScreen: { marksOnScreen },
            elfhubProcessIdentifier: 1,
            frontmostProcessIdentifier: { 50 },
            activatedApplicationProcessIdentifiers: activatedApplications.eraseToAnyPublisher()
        )
        pageTracker.start()
        marksOnScreen = [placedMark("a"), placedMark("b")]
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: marksOnScreen, markEdits: .none))
        await letEventsArrive()
        activatedApplications.send(1)
        activatedApplications.send(77)
        await letEventsArrive()
        #expect(leftPageIdentifiers == [["a", "b"]])
    }
}

/// Holds the overlay's delayed hides; tests fire them by hand.
@MainActor
final class ManuallyFiredScheduler {
    private var scheduledActions: [(action: @MainActor () -> Void, placeholderTask: Task<Void, Never>)] = []

    func schedule(delaySeconds: TimeInterval, action: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        let placeholderTask = Task<Void, Never> {
            try? await Task.sleep(nanoseconds: 3_600_000_000_000)
        }
        scheduledActions.append((action, placeholderTask))
        return placeholderTask
    }

    func fireEverything() {
        let dueActions = scheduledActions.filter { !$0.placeholderTask.isCancelled }
        scheduledActions.removeAll()
        for dueAction in dueActions {
            dueAction.placeholderTask.cancel()
            dueAction.action()
        }
    }

    func cancelEverything() {
        for scheduledAction in scheduledActions { scheduledAction.placeholderTask.cancel() }
        scheduledActions.removeAll()
    }
}
