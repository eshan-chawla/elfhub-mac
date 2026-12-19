//
//  ScreenMarkTimelineTests.swift
//  elfhubTests
//
//  Marks in time with speech (Show S2): each mark's cue (the words of the
//  reply it goes with), the timeline drawing a mark stroke by stroke as its
//  sentence is spoken, several marks sharing a sentence in turn, pausing
//  when the user interrupts, Reduce Motion showing a mark whole when its
//  sentence starts, and marks without speech appearing whole as before.
//

import Combine
import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
private final class SilentSpeechSynthesisProvider: SpeechSynthesisProvider {
    var isPlaying: Bool { false }
    func prepareSpeech(for sentence: String) async throws -> PreparedSpeech { .onDeviceVoiceText(sentence) }
    func playPreparedSpeech(
        _ preparedSpeech: PreparedSpeech,
        onPlaybackProgress: @escaping @MainActor (SpeechPlaybackProgress) -> Void
    ) async {
        onPlaybackProgress(.playedFraction(0.5))
    }
    func stopPlayback() {}
}

@MainActor
struct ScreenMarkTimelineTests {

    private let displayFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)

    // MARK: - Cues

    @Test func aTagsCueIsTheLastWordsOfTheSentenceBeforeIt() {
        let replyText = "First open the menu. This one includes tax and that one doesn't, which is the whole gap. [HIGHLIGHT:1,2,3,4]"
        let tagStart = replyText.range(of: "[HIGHLIGHT")!.lowerBound
        #expect(ScreenMarkSpokenCue.cue(forTagStartingAt: tagStart, in: replyText) == "t which is the whole gap")
    }

    @Test func aTagInsideASentenceGoesWithTheWordsBeforeIt() {
        let replyText = "Click Save [ARROW:1,2,3,4] and you're done."
        let tagStart = replyText.range(of: "[ARROW")!.lowerBound
        #expect(ScreenMarkSpokenCue.cue(forTagStartingAt: tagStart, in: replyText) == "click save")
    }

    @Test func aTagBeforeAnyWordsGoesWithTheFirstSentence() {
        let replyText = "[CIRCLE:1,2,3] **This** is the field you want. Then press Return."
        let tagStart = replyText.range(of: "[CIRCLE")!.lowerBound
        #expect(ScreenMarkSpokenCue.cue(forTagStartingAt: tagStart, in: replyText) == "this is the field you want")
    }

    @Test func otherTagsAndMarkdownArentPartOfACue() {
        let replyText = "Look at **the total** here [NOTEPAD_LINE:1. a] now [UNDERLINE:1,2,3,4]"
        let tagStart = replyText.range(of: "[UNDERLINE")!.lowerBound
        #expect(ScreenMarkSpokenCue.cue(forTagStartingAt: tagStart, in: replyText) == "look at the total here now")
    }

    @Test func parsedTagsCarryTheirCue() {
        let result = TagGuidanceDecoder.decode(responseText: "Click Save. [ARROW#save:1,2,3,4] Then close it. [CIRCLE:5,6,7]")
        #expect(result.annotations.map(\.spokenCue) == ["click save", "then close it"])
    }

    @Test func aToolCallsQuotedWordsAreItsCue() {
        let result = ToolCallGuidanceDecoder.decode(responseText: "", toolCalls: [
            LanguageModelToolCall(
                toolCallIdentifier: "c",
                toolName: "annotate",
                argumentsJSON: #"{"shape":"circle","x":1,"y":2,"radius":3,"with_words":"the Save button, right here"}"#
            ),
        ])
        #expect(result.annotations.first?.spokenCue == "the save button right here")
        let properties = GuidanceToolDefinitions.annotateToolDefinition.inputSchema["properties"] as? [String: Any]
        #expect(properties?["with_words"] != nil)
    }

    @Test func aCueMatchesWholeWordsOnly() {
        #expect(ScreenMarkSpokenCue.sentence(ScreenMarkSpokenCue.normalizedWords("Click Save, then close."), contains: "click save"))
        #expect(!ScreenMarkSpokenCue.sentence(ScreenMarkSpokenCue.normalizedWords("Click Saved files."), contains: "click save"))
    }

    // MARK: - Timeline

    @Test func withoutSpeechMarksAppearWhole() {
        var timeline = ScreenMarkTimeline()
        timeline.marksPlaced([("a", "click save")], reduceMotion: false)
        #expect(timeline.drawProgress(ofMarkIdentifier: "a") == 1)
    }

    @Test func aMarkWaitsForItsSentenceThenDrawsAsItIsSpoken() {
        var timeline = ScreenMarkTimeline()
        timeline.replySpeechOpened()
        timeline.marksPlaced([("a", "click save")], reduceMotion: false)
        #expect(timeline.drawProgress(ofMarkIdentifier: "a") == 0)

        timeline.sentenceSpoken("First, open the menu.", spokenFraction: 0.5, reduceMotion: false)
        #expect(timeline.drawProgress(ofMarkIdentifier: "a") == 0)

        timeline.sentenceSpoken("Then click Save.", spokenFraction: 0.25, reduceMotion: false)
        #expect(timeline.drawProgress(ofMarkIdentifier: "a") == 0.25)
        timeline.sentenceSpoken("Then click Save.", spokenFraction: 0.75, reduceMotion: false)
        #expect(timeline.drawProgress(ofMarkIdentifier: "a") == 0.75)

        // The next sentence starting finishes it.
        timeline.sentenceSpoken("That's it.", spokenFraction: 0, reduceMotion: false)
        #expect(timeline.drawProgress(ofMarkIdentifier: "a") == 1)
    }

    @Test func marksSharingASentenceAreDrawnOneAfterTheOther() {
        var timeline = ScreenMarkTimeline()
        timeline.replySpeechOpened()
        timeline.marksPlaced([("with-tax", "the whole gap"), ("no-tax", "the whole gap")], reduceMotion: false)
        timeline.sentenceSpoken("That one doesn't, which is the whole gap.", spokenFraction: 0.25, reduceMotion: false)
        #expect(timeline.drawProgress(ofMarkIdentifier: "with-tax") == 0.5)
        #expect(timeline.drawProgress(ofMarkIdentifier: "no-tax") == 0)
        timeline.sentenceSpoken("That one doesn't, which is the whole gap.", spokenFraction: 0.75, reduceMotion: false)
        #expect(timeline.drawProgress(ofMarkIdentifier: "with-tax") == 1)
        #expect(timeline.drawProgress(ofMarkIdentifier: "no-tax") == 0.5)
    }

    @Test func aMarkWhoseSentenceWasAlreadySaidAppearsWholeAndOneBeingSaidPicksUpThere() {
        var timeline = ScreenMarkTimeline()
        timeline.replySpeechOpened()
        timeline.sentenceSpoken("Open the menu.", spokenFraction: 1, reduceMotion: false)
        timeline.sentenceSpoken("Then click Save.", spokenFraction: 0.5, reduceMotion: false)
        // Marks are placed once the reply is complete, while it's still being said.
        timeline.marksPlaced([("menu", "open the menu"), ("save", "click save")], reduceMotion: false)
        #expect(timeline.drawProgress(ofMarkIdentifier: "menu") == 1)
        #expect(timeline.drawProgress(ofMarkIdentifier: "save") == 0.5)
    }

    @Test func theUsersInterruptionPausesThePenWhereItIs() {
        var timeline = ScreenMarkTimeline()
        timeline.replySpeechOpened()
        timeline.marksPlaced([("a", "click save"), ("b", "close it")], reduceMotion: false)
        timeline.sentenceSpoken("Then click Save.", spokenFraction: 0.5, reduceMotion: false)
        timeline.replySpeechInterrupted()
        timeline.sentenceSpoken("Then click Save.", spokenFraction: 0.9, reduceMotion: false)
        #expect(timeline.drawProgress(ofMarkIdentifier: "a") == 0.5)
        #expect(timeline.drawProgress(ofMarkIdentifier: "b") == 0)
        #expect(timeline.isPaused)

        // The Elf answering again finishes what was left.
        timeline.finishPausedMarks()
        #expect(timeline.drawProgress(ofMarkIdentifier: "a") == 1)
        #expect(timeline.drawProgress(ofMarkIdentifier: "b") == 1)
        #expect(!timeline.isPaused)
    }

    @Test func withReduceMotionAMarkAppearsWholeWhenItsSentenceStarts() {
        var timeline = ScreenMarkTimeline()
        timeline.replySpeechOpened()
        timeline.marksPlaced([("a", "click save")], reduceMotion: true)
        #expect(timeline.drawProgress(ofMarkIdentifier: "a") == 0)
        timeline.sentenceSpoken("Then click Save.", spokenFraction: 0.1, reduceMotion: true)
        #expect(timeline.drawProgress(ofMarkIdentifier: "a") == 1)
    }

    @Test func marksWhoseWordsWereNeverSaidAppearWholeWhenTheReplyEnds() {
        var timeline = ScreenMarkTimeline()
        timeline.replySpeechOpened()
        timeline.marksPlaced([("a", "words left unsaid"), ("b", nil)], reduceMotion: false)
        #expect(timeline.drawProgress(ofMarkIdentifier: "b") == 1)
        timeline.replySpeechEnded()
        #expect(timeline.drawProgress(ofMarkIdentifier: "a") == 1)
        // Speech is over: later marks appear whole.
        timeline.marksPlaced([("c", "click save")], reduceMotion: false)
        #expect(timeline.drawProgress(ofMarkIdentifier: "c") == 1)
    }

    @Test func aNewReplyFinishesThePreviousRepliesMarks() {
        var timeline = ScreenMarkTimeline()
        timeline.replySpeechOpened()
        timeline.marksPlaced([("a", "click save")], reduceMotion: false)
        timeline.replySpeechOpened()
        #expect(timeline.drawProgress(ofMarkIdentifier: "a") == 1)
    }

    @Test func drawingNeverGoesBackwards() {
        var timeline = ScreenMarkTimeline()
        timeline.replySpeechOpened()
        timeline.marksPlaced([("a", "click save")], reduceMotion: false)
        timeline.sentenceSpoken("Then click Save.", spokenFraction: 0.6, reduceMotion: false)
        timeline.sentenceSpoken("Then click Save.", spokenFraction: 0.4, reduceMotion: false)
        #expect(timeline.drawProgress(ofMarkIdentifier: "a") == 0.6)
    }

    // MARK: - Overlay

    private func letEventsArrive() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func makeOverlayModel(reduceMotion: Bool = false) -> (CompanionEventBus, ScreenGuidanceOverlayModel) {
        let companionEventBus = CompanionEventBus()
        let overlayModel = ScreenGuidanceOverlayModel(
            eventBus: companionEventBus,
            audioPowerLevelPublisher: Just(CGFloat(0)).eraseToAnyPublisher(),
            scheduleDelayedAction: { _, _ in Task {} },
            isReduceMotionEnabled: { reduceMotion }
        )
        return (companionEventBus, overlayModel)
    }

    private func mark(_ markIdentifier: String, cue: String?) -> PlacedAnnotation {
        var placedAnnotation = PlacedAnnotation(
            shape: .circle(center: CGPoint(x: 10, y: 10), radius: 5),
            label: nil,
            displayFrame: displayFrame
        )
        placedAnnotation.markIdentifier = markIdentifier
        placedAnnotation.spokenCue = cue
        return placedAnnotation
    }

    @Test func theOverlayDrawsMarksWithTheirSentences() async {
        let (companionEventBus, overlayModel) = makeOverlayModel()
        companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: displayFrame))
        companionEventBus.emit(.replySpeechOpened)
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [mark("a", cue: "click save")], markEdits: .none))
        await letEventsArrive()
        #expect(overlayModel.activeAnnotations.first?.drawProgress == 0)

        companionEventBus.emit(.replySentenceSpoken(sentence: "Then click Save.", spokenFraction: 0.5))
        await letEventsArrive()
        #expect(overlayModel.activeAnnotations.first?.drawProgress == 0.5)

        companionEventBus.emit(.replySpeechEnded)
        await letEventsArrive()
        #expect(overlayModel.activeAnnotations.first?.drawProgress == 1)
    }

    @Test func theOverlayPausesOnAnInterruptionAndFinishesWhenTheNextTurnEnds() async {
        let (companionEventBus, overlayModel) = makeOverlayModel()
        companionEventBus.emit(.replySpeechOpened)
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [mark("a", cue: "click save")], markEdits: .none))
        companionEventBus.emit(.replySentenceSpoken(sentence: "Then click Save.", spokenFraction: 0.5))
        companionEventBus.emit(.replySpeechInterrupted)
        companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: displayFrame))
        await letEventsArrive()
        #expect(overlayModel.activeAnnotations.first?.drawProgress == 0.5)
        companionEventBus.emit(.turnFinished)
        await letEventsArrive()
        #expect(overlayModel.activeAnnotations.first?.drawProgress == 1)
    }

    @Test func aPenPausedWithNoReplyToFollowFinishesAfterAShortWait() async {
        // The Dictate key stops the voice after the turn has ended: no next
        // reply or turn end would ever finish the pen.
        var scheduledDelays: [TimeInterval] = []
        let manuallyFiredScheduler = ManuallyFiredScheduler()
        let companionEventBus = CompanionEventBus()
        let overlayModel = ScreenGuidanceOverlayModel(
            eventBus: companionEventBus,
            audioPowerLevelPublisher: Just(CGFloat(0)).eraseToAnyPublisher(),
            scheduleDelayedAction: { delaySeconds, action in
                scheduledDelays.append(delaySeconds)
                return manuallyFiredScheduler.schedule(delaySeconds: delaySeconds, action: action)
            },
            isReduceMotionEnabled: { false }
        )
        companionEventBus.emit(.replySpeechOpened)
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [mark("a", cue: "click save")], markEdits: .none))
        companionEventBus.emit(.replySentenceSpoken(sentence: "Then click Save.", spokenFraction: 0.5))
        companionEventBus.emit(.turnFinished)
        companionEventBus.emit(.replySpeechInterrupted)
        await letEventsArrive()
        #expect(overlayModel.activeAnnotations.first?.drawProgress == 0.5)
        #expect(scheduledDelays.contains(ScreenGuidanceOverlayModel.pausedPenFinishSeconds))
        #expect(ScreenGuidanceOverlayModel.pausedPenFinishSeconds == 5)
        manuallyFiredScheduler.fireEverything()
        #expect(overlayModel.activeAnnotations.first?.drawProgress == 1)
    }

    @Test func labelsAndNotesAppearWholeAtOnceNeverFadingIn() throws {
        // Only the pen's strokes draw ("Pen draws"); words appear at once.
        #expect(ScreenAnnotationShapeView.labelOpacity(drawProgress: 0.99) == 0)
        #expect(ScreenAnnotationShapeView.labelOpacity(drawProgress: 1) == 1)
        #expect(ScreenAnnotationShapeView.noteOpacity(drawProgress: 0) == 0)
        #expect(ScreenAnnotationShapeView.noteOpacity(drawProgress: 0.01) == 1)
        let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let viewSource = try String(
            contentsOf: repositoryRootURL.appendingPathComponent("elfhub/ScreenAnnotationLayerView.swift"),
            encoding: .utf8
        )
        // Their opacity never rides an animation.
        #expect(viewSource.components(separatedBy: ".transaction { transaction in transaction.animation = nil }").count - 1 == 2)
    }

    @Test func theOverlayHonoursReduceMotion() async {
        let (companionEventBus, overlayModel) = makeOverlayModel(reduceMotion: true)
        companionEventBus.emit(.replySpeechOpened)
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [mark("a", cue: "click save")], markEdits: .none))
        companionEventBus.emit(.replySentenceSpoken(sentence: "Then click Save.", spokenFraction: 0.1))
        await letEventsArrive()
        #expect(overlayModel.activeAnnotations.first?.drawProgress == 1)
    }

    @Test func aTypedReplyWithTheVoiceOffShowsMarksWhole() async {
        let (companionEventBus, overlayModel) = makeOverlayModel()
        companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: displayFrame))
        companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: [mark("a", cue: "click save")], markEdits: .none))
        await letEventsArrive()
        #expect(overlayModel.activeAnnotations.first?.drawProgress == 1)
    }

    // MARK: - Speech events

    @Test func aSpokenReplyAnnouncesItsSpeechAndTheUtteranceEndingIsReported() async {
        let companionEventBus = CompanionEventBus()
        var receivedEvents: [String] = []
        let subscription = companionEventBus.events.sink { event in
            if case .replySpeechOpened = event { receivedEvents.append("opened") }
        }
        defer { subscription.cancel() }
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: SilentSpeechSynthesisProvider())
        var utteranceFinishedCount = 0
        streamingSpeechPlayer.onUtteranceFinished = { utteranceFinishedCount += 1 }
        let replyPresenter = StreamingReplyPresenter(
            companionEventBus: companionEventBus,
            streamingSpeechPlayer: streamingSpeechPlayer,
            speechProvider: SilentSpeechSynthesisProvider()
        )
        replyPresenter.receive(replyTextDelta: "Then click the Save button. ")
        replyPresenter.finish(finalSpokenText: "Then click the Save button.")
        for _ in 0..<200 where utteranceFinishedCount == 0 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(receivedEvents == ["opened"])
        #expect(utteranceFinishedCount == 1)

        // A voice-off reply opens no speech.
        _ = StreamingReplyPresenter(companionEventBus: companionEventBus, streamingSpeechPlayer: streamingSpeechPlayer, speechProvider: nil)
        #expect(receivedEvents == ["opened"])
    }

    @Test func aStoppedUtteranceIsNotReportedAsFinished() async {
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: SilentSpeechSynthesisProvider())
        var utteranceFinishedCount = 0
        streamingSpeechPlayer.onUtteranceFinished = { utteranceFinishedCount += 1 }
        streamingSpeechPlayer.startUtterance(using: SilentSpeechSynthesisProvider())
        streamingSpeechPlayer.stop()
        try? await Task.sleep(nanoseconds: 40_000_000)
        #expect(utteranceFinishedCount == 0)
    }
}
