//
//  ComputerUseRunReplayTests.swift
//  elfhubTests
//
//  The replay of a run trace: the order frames play in (each step's
//  before, then its after), where the marker sits, the words each step
//  reads with, and when a card offers "Replay" at all.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ComputerUseRunReplayTests {

    private static func step(
        index: Int,
        kind: ComputerUseRunTraceStep.Kind,
        recordLine: String,
        outcome: ComputerUseRunTraceStep.Outcome = .performed,
        outcomeReason: String? = nil,
        targetScreenshotPixel: CGPoint? = nil,
        dragEndScreenshotPixel: CGPoint? = nil,
        typedCharacterCount: Int? = nil,
        beforeImageFileName: String? = nil,
        afterImageFileName: String? = nil
    ) -> ComputerUseRunTraceStep {
        ComputerUseRunTraceStep(
            index: index,
            round: 1,
            time: Date(timeIntervalSince1970: 1_000 + Double(index)),
            kind: kind,
            recordLine: recordLine,
            outcome: outcome,
            outcomeReason: outcomeReason,
            targetScreenshotPixel: targetScreenshotPixel,
            dragEndScreenshotPixel: dragEndScreenshotPixel,
            typedCharacterCount: typedCharacterCount,
            beforeImageFileName: beforeImageFileName,
            afterImageFileName: afterImageFileName
        )
    }

    private static func makeThrowawayStore() -> ComputerUseRunTraceStore {
        ComputerUseRunTraceStore(
            rootFolderURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("elfhub-replay-tests-\(UUID().uuidString)", isDirectory: true)
        )
    }

    // MARK: Playback

    @Test func replayShowsBeforeThenAfterForEachStep() {
        let steps = [
            Self.step(index: 1, kind: .click, recordLine: "click “Appearance”", beforeImageFileName: "001-before.jpg", afterImageFileName: "001-after.jpg"),
            // A screenshot call has only an after.
            Self.step(index: 2, kind: .screenshot, recordLine: "take a screenshot", afterImageFileName: "002-after.jpg"),
            // A later step's before is often the step before's after.
            Self.step(index: 3, kind: .type, recordLine: "type 12 characters", typedCharacterCount: 12, beforeImageFileName: "002-after.jpg", afterImageFileName: "003-after.jpg"),
        ]
        var playback = ComputerUseRunReplayPlayback(steps: steps)
        #expect(playback.currentFrame == .init(stepIndex: 0, side: .before))
        #expect(!playback.isPlaying)

        playback.togglePlaying()
        var framesShown = [playback.currentFrame]
        // The last advance finds nothing after the last frame and stops there.
        // Capped, so playback that never stops fails here instead of hanging.
        let maximumAdvances = 20
        var advanceCount = 0
        while playback.isPlaying, advanceCount < maximumAdvances {
            playback.advancePlaybackFrame()
            framesShown.append(playback.currentFrame)
            advanceCount += 1
        }
        #expect(!playback.isPlaying, "playback should stop on the last frame")
        #expect(framesShown.removingAdjacentDuplicates() == [
            .init(stepIndex: 0, side: .before),
            .init(stepIndex: 0, side: .after),
            .init(stepIndex: 1, side: .after),
            .init(stepIndex: 2, side: .before),
            .init(stepIndex: 2, side: .after),
        ])
        // It stops on the last frame, and playing again starts over.
        #expect(playback.currentFrame == .init(stepIndex: 2, side: .after))
        playback.togglePlaying()
        #expect(playback.isPlaying)
        #expect(playback.currentFrame == .init(stepIndex: 0, side: .before))
        #expect(ComputerUseRunReplayPlayback.secondsPerFrame == 1.5)
    }

    @Test func steppingMovesBetweenStepsAndPauses() {
        let steps = [
            Self.step(index: 1, kind: .click, recordLine: "click here", beforeImageFileName: "001-before.jpg", afterImageFileName: "001-after.jpg"),
            Self.step(index: 2, kind: .screenshot, recordLine: "take a screenshot", afterImageFileName: "002-after.jpg"),
        ]
        var playback = ComputerUseRunReplayPlayback(steps: steps)
        #expect(!playback.canGoToPreviousStep)
        playback.togglePlaying()
        playback.goToNextStep()
        #expect(!playback.isPlaying)
        // A step without a before opens on its after.
        #expect(playback.currentFrame == .init(stepIndex: 1, side: .after))
        #expect(!playback.canGoToNextStep)
        playback.goToNextStep()
        #expect(playback.currentFrame.stepIndex == 1)
        playback.goToPreviousStep()
        #expect(playback.currentFrame == .init(stepIndex: 0, side: .before))
        // Picking After by hand, then playing on, goes to the next step.
        playback.side = .after
        playback.togglePlaying()
        playback.advancePlaybackFrame()
        #expect(playback.currentFrame == .init(stepIndex: 1, side: .after))

        var emptyPlayback = ComputerUseRunReplayPlayback(steps: [])
        emptyPlayback.togglePlaying()
        #expect(!emptyPlayback.isPlaying)
        emptyPlayback.goToNextStep()
        emptyPlayback.goToPreviousStep()
        #expect(emptyPlayback.stepCount == 0)
    }

    // MARK: The marker

    @Test func theMarkerSitsOnTheResolvedPoint() throws {
        let screenshotSize = CGSize(width: 1200, height: 800)
        // A click's point is where it really landed (snapped to the control).
        let clickStep = Self.step(index: 1, kind: .click, recordLine: "click “Dark”", targetScreenshotPixel: CGPoint(x: 300, y: 200))
        let clickMarker = try #require(ComputerUseRunReplayMarker.marker(for: clickStep, screenshotSizeInPixels: screenshotSize))
        #expect(clickMarker == .ring(center: CGPoint(x: 300, y: 200)))
        // Shown at half size, it sits at half the point.
        #expect(clickMarker.placed(fromScreenshotOfSize: screenshotSize, intoViewOfSize: CGSize(width: 600, height: 400))
            == .ring(center: CGPoint(x: 150, y: 100)))

        let dragStep = Self.step(
            index: 2,
            kind: .drag,
            recordLine: "drag from here",
            targetScreenshotPixel: CGPoint(x: 100, y: 100),
            dragEndScreenshotPixel: CGPoint(x: 500, y: 300)
        )
        let dragMarker = try #require(ComputerUseRunReplayMarker.marker(for: dragStep, screenshotSizeInPixels: screenshotSize))
        #expect(dragMarker == .line(start: CGPoint(x: 100, y: 100), end: CGPoint(x: 500, y: 300)))
        #expect(dragMarker.placed(fromScreenshotOfSize: screenshotSize, intoViewOfSize: CGSize(width: 300, height: 200))
            == .line(start: CGPoint(x: 25, y: 25), end: CGPoint(x: 125, y: 75)))

        // A scroll's line runs from its point the way it scrolled.
        let scrollStep = Self.step(index: 3, kind: .scroll, recordLine: "cmd+scroll down in Safari", targetScreenshotPixel: CGPoint(x: 600, y: 400))
        let scrollMarker = try #require(ComputerUseRunReplayMarker.marker(for: scrollStep, screenshotSizeInPixels: screenshotSize))
        guard case let .line(scrollStart, scrollEnd) = scrollMarker else {
            Issue.record("a scroll should be a line")
            return
        }
        #expect(scrollStart == CGPoint(x: 600, y: 400))
        #expect(scrollEnd.x == 600)
        #expect(scrollEnd.y > 400)

        // Steps without a point have no marker.
        let typeStep = Self.step(index: 4, kind: .type, recordLine: "type 3 characters", typedCharacterCount: 3)
        #expect(ComputerUseRunReplayMarker.marker(for: typeStep, screenshotSizeInPixels: screenshotSize) == nil)
        let waitStep = Self.step(index: 5, kind: .wait, recordLine: "wait 2 seconds", targetScreenshotPixel: CGPoint(x: 1, y: 1))
        #expect(ComputerUseRunReplayMarker.marker(for: waitStep, screenshotSizeInPixels: screenshotSize) == nil)
    }

    // MARK: Words

    @Test func typedStepsReadAsALength() {
        let typeStep = Self.step(index: 1, kind: .type, recordLine: "type 12 characters (text field) in Notes", typedCharacterCount: 12)
        #expect(ComputerUseRunReplayWording.stepLine(for: typeStep) == "typed 12 characters (text field) in Notes")
        let singleCharacterStep = Self.step(index: 2, kind: .type, recordLine: "something else", typedCharacterCount: 1)
        #expect(ComputerUseRunReplayWording.stepLine(for: singleCharacterStep) == "typed 1 character")
        let clickStep = Self.step(index: 3, kind: .click, recordLine: "click “Export…” (button) in Numbers")
        #expect(ComputerUseRunReplayWording.stepLine(for: clickStep) == "click “Export…” (button) in Numbers")
    }

    @Test func aLockOrSleepIsShownAsTheRunsEnd() {
        let lockedStep = Self.step(
            index: 1,
            kind: .wait,
            recordLine: "wait 30 seconds",
            outcome: .usersStep,
            outcomeReason: ComputerUseScreenUnavailability.screenLocked.reason
        )
        #expect(ComputerUseRunReplayWording.screenUnavailability(endingStep: lockedStep) == .screenLocked)
        #expect(ComputerUseRunReplayWording.outcomeWords(for: lockedStep) == "Run ended")
        let sleptStep = Self.step(index: 2, kind: .click, recordLine: "click here", outcome: .usersStep, outcomeReason: ComputerUseScreenUnavailability.wentToSleep.reason)
        #expect(ComputerUseRunReplayWording.screenUnavailability(endingStep: sleptStep) == .wentToSleep)
        let passwordStep = Self.step(index: 3, kind: .click, recordLine: "click here", outcome: .usersStep, outcomeReason: "this is a password field.")
        #expect(ComputerUseRunReplayWording.screenUnavailability(endingStep: passwordStep) == nil)
        #expect(ComputerUseRunReplayWording.outcomeWords(for: passwordStep) == "Your step")
    }

    // MARK: Opening it

    @Test func aMissingTraceHidesTheReplayButton() throws {
        let runTraceStore = Self.makeThrowawayStore()
        defer { try? FileManager.default.removeItem(at: runTraceStore.rootFolderURL) }
        var subtask = SavedScreenAgentSubtask(task: "turn on dark mode", modelName: "Claude", startedAt: Date())
        subtask.hasTrace = true
        // The record says a trace was kept, but it's gone (Delete all, or the cap).
        #expect(!ComputerUseRunReplayAvailability.showsReplayButton(for: subtask, runTraceStore: runTraceStore))

        let trace = ComputerUseRunTrace(
            id: subtask.id,
            elfName: "elf",
            modelName: "Claude",
            subtaskTask: subtask.task,
            startedAt: Date(),
            displayWidthInPoints: 1440,
            displayHeightInPoints: 900,
            screenshotWidthInPixels: 1280,
            screenshotHeightInPixels: 800
        )
        try runTraceStore.writeTrace(trace)
        #expect(ComputerUseRunReplayAvailability.showsReplayButton(for: subtask, runTraceStore: runTraceStore))

        // A record without a trace never offers it, whatever is on disk.
        var subtaskWithoutTrace = subtask
        subtaskWithoutTrace.hasTrace = false
        #expect(!ComputerUseRunReplayAvailability.showsReplayButton(for: subtaskWithoutTrace, runTraceStore: runTraceStore))

        let otherSubtask = SavedScreenAgentSubtask(task: "something else", modelName: "Claude", startedAt: Date())
        let run = SavedScreenAgentRun(
            stepsAllowed: 15,
            activeSecondsAllowed: 180,
            waitSecondsAllowed: 1_800,
            startedAt: Date(),
            subtasks: [subtask, otherSubtask]
        )
        #expect(ComputerUseRunReplayAvailability.subtaskIdentifiersWithReplay(in: run, runTraceStore: runTraceStore) == [subtask.id])

        runTraceStore.deleteTrace(withIdentifier: subtask.id)
        #expect(!ComputerUseRunReplayAvailability.showsReplayButton(for: subtask, runTraceStore: runTraceStore))
        #expect(ComputerUseRunReplayAvailability.subtaskIdentifiersWithReplay(in: run, runTraceStore: runTraceStore).isEmpty)
    }

    @Test func aTracesSizeIsItsFolders() throws {
        let runTraceStore = Self.makeThrowawayStore()
        defer { try? FileManager.default.removeItem(at: runTraceStore.rootFolderURL) }
        let traceIdentifier = UUID()
        #expect(runTraceStore.sizeInBytes(ofTraceWithIdentifier: traceIdentifier) == 0)
        try runTraceStore.writeFrame(Data(repeating: 7, count: 1_000), named: "001-before.jpg", inTraceWithIdentifier: traceIdentifier)
        #expect(runTraceStore.sizeInBytes(ofTraceWithIdentifier: traceIdentifier) == 1_000)
    }
}

private extension Array where Element: Equatable {
    func removingAdjacentDuplicates() -> [Element] {
        var result: [Element] = []
        for element in self where result.last != element {
            result.append(element)
        }
        return result
    }
}
