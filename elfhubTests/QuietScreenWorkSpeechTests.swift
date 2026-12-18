//
//  QuietScreenWorkSpeechTests.swift
//  elfhubTests
//
//  "Speak updates while acting" switched off: approval cards chime instead
//  of asking out loud (again for a bare "yes" to a send), the run's own
//  lines (takeover, stopped) go unsaid while a timeout is still said, the
//  Elf's words around a hand-over aren't spoken and only its closing
//  summary is, its prompt stops asking it to announce hand-overs, and the
//  chat still gets every word. Switched on, speech is as before.
//

import Combine
import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
private final class RecordingSpeechSynthesisProvider: SpeechSynthesisProvider {
    private(set) var playedSentences: [String] = []
    var isPlaying: Bool { false }

    func prepareSpeech(for sentence: String) async throws -> PreparedSpeech {
        .onDeviceVoiceText(sentence)
    }

    func playPreparedSpeech(
        _ preparedSpeech: PreparedSpeech,
        onPlaybackProgress: @escaping @MainActor (SpeechPlaybackProgress) -> Void
    ) async {
        if case let .onDeviceVoiceText(sentence) = preparedSpeech {
            playedSentences.append(sentence)
        }
    }

    func stopPlayback() {}
}

@MainActor
struct QuietScreenWorkSpeechTests {

    // MARK: - Helpers

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<400 where !condition() {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    /// Long enough for the player to have said anything it was given.
    private func letSpeechSettle() async {
        for _ in 0..<10 {
            await Task.yield()
        }
        try? await Task.sleep(nanoseconds: 40_000_000)
    }

    private func resolvedSendClick() -> ResolvedScreenAction {
        ResolvedScreenAction(
            action: .click(screenshotPixel: CGPoint(x: 10, y: 10), label: "Send", screenNumber: nil),
            coreGraphicsTargetPoint: CGPoint(x: 10, y: 10),
            appKitTargetPoint: CGPoint(x: 10, y: 10),
            displayFrame: CGRect(x: 0, y: 0, width: 100, height: 100),
            targetElementFacts: nil,
            frontmostApplicationBundleIdentifier: "com.example.mail",
            consentDecision: .requiresExplicitConfirmation(reason: "it sends something"),
            consequentialEffect: .send
        )
    }

    /// A coordinator whose spoken lines and chimes are recorded, not played.
    @MainActor
    private final class RecordedCoordinator {
        let screenActionCoordinator = ScreenActionCoordinator()
        var spokenLines: [String] = []
        var chimeCount = 0
    }

    private func makeRecordedCoordinator(speaksUpdatesWhileActing: Bool) -> RecordedCoordinator {
        let recordedCoordinator = RecordedCoordinator()
        let screenActionCoordinator = recordedCoordinator.screenActionCoordinator
        screenActionCoordinator.speaksUpdatesWhileActing = { speaksUpdatesWhileActing }
        screenActionCoordinator.speak = { spokenLine in recordedCoordinator.spokenLines.append(spokenLine) }
        screenActionCoordinator.speakWhileStillWanted = { spokenLine, _ in recordedCoordinator.spokenLines.append(spokenLine) }
        screenActionCoordinator.playNeedsConfirmationChime = { recordedCoordinator.chimeCount += 1 }
        return recordedCoordinator
    }

    // MARK: - The coordinator's lines

    @Test func withUpdatesOffApprovalPromptsAreNotSpokenAndAChimePlays() {
        let recordedCoordinator = makeRecordedCoordinator(speaksUpdatesWhileActing: false)
        let screenActionCoordinator = recordedCoordinator.screenActionCoordinator
        screenActionCoordinator.armPendingConsent(
            resolvedActions: [resolvedSendClick()],
            screenCaptures: [],
            userUtterance: "send the email",
            spokenIntroduction: nil
        )
        #expect(screenActionCoordinator.pendingConsent != nil)
        #expect(recordedCoordinator.spokenLines.isEmpty)
        #expect(recordedCoordinator.chimeCount == 1)

        // The turn that armed the card ends: its chime already played.
        screenActionCoordinator.playNeedsConfirmationChimeOncePerCard()
        #expect(recordedCoordinator.chimeCount == 1)

        // Cancelling the card says nothing either.
        screenActionCoordinator.cancelPendingActions()
        #expect(recordedCoordinator.spokenLines.isEmpty)
    }

    @Test func withUpdatesOffABareYesChimesAgainInsteadOfAskingForTheVerb() {
        let recordedCoordinator = makeRecordedCoordinator(speaksUpdatesWhileActing: false)
        let screenActionCoordinator = recordedCoordinator.screenActionCoordinator
        screenActionCoordinator.armPendingConsent(
            resolvedActions: [resolvedSendClick()],
            screenCaptures: [],
            userUtterance: "send the email",
            spokenIntroduction: nil
        )
        #expect(recordedCoordinator.chimeCount == 1)
        // A bare "yes" to a send: not said, but the card chimes again so the
        // yes doesn't seem ignored — each time.
        screenActionCoordinator.askToRestateConsequentialVerb()
        #expect(recordedCoordinator.spokenLines.isEmpty)
        #expect(recordedCoordinator.chimeCount == 2)
        screenActionCoordinator.askToRestateConsequentialVerb()
        #expect(recordedCoordinator.chimeCount == 3)
        #expect(screenActionCoordinator.pendingConsent != nil)
        screenActionCoordinator.cancelPendingActions(speakDenial: false)
    }

    @Test func withUpdatesOnABareYesIsAskedToNameTheVerb() {
        let recordedCoordinator = makeRecordedCoordinator(speaksUpdatesWhileActing: true)
        let screenActionCoordinator = recordedCoordinator.screenActionCoordinator
        screenActionCoordinator.armPendingConsent(
            resolvedActions: [resolvedSendClick()],
            screenCaptures: [],
            userUtterance: "send the email",
            spokenIntroduction: nil
        )
        screenActionCoordinator.askToRestateConsequentialVerb()
        #expect(recordedCoordinator.spokenLines.last == "just to be sure, say \"send it\" and i'll do it, or say no.")
        #expect(recordedCoordinator.chimeCount == 0)
        screenActionCoordinator.cancelPendingActions(speakDenial: false)
    }

    @Test func withUpdatesOnTheApprovalPromptIsSpokenAndTheTurnEndChimes() {
        let recordedCoordinator = makeRecordedCoordinator(speaksUpdatesWhileActing: true)
        let screenActionCoordinator = recordedCoordinator.screenActionCoordinator
        screenActionCoordinator.armPendingConsent(
            resolvedActions: [resolvedSendClick()],
            screenCaptures: [],
            userUtterance: "send the email",
            spokenIntroduction: nil
        )
        #expect(recordedCoordinator.spokenLines.count == 1)
        #expect(recordedCoordinator.spokenLines.first?.contains("say \"yes, send it\"") == true)
        #expect(recordedCoordinator.chimeCount == 0)
        // As today: the chime plays once, when the turn that armed it ends.
        screenActionCoordinator.playNeedsConfirmationChimeOncePerCard()
        #expect(recordedCoordinator.chimeCount == 1)
        screenActionCoordinator.cancelPendingActions(speakDenial: false)
    }

    /// Opens a run's approval card and lets it time out; returns what was said.
    private func letARunsApprovalCardTimeOut(speaksUpdatesWhileActing: Bool, keepsRunPaused: Bool = true) async -> RecordedCoordinator {
        let recordedCoordinator = makeRecordedCoordinator(speaksUpdatesWhileActing: speaksUpdatesWhileActing)
        let screenActionCoordinator = recordedCoordinator.screenActionCoordinator
        screenActionCoordinator.pendingConsentTimeoutSeconds = 0.05
        let runIdentifier = screenActionCoordinator.beginComputerUseRun(keepsRunPausedWhenApprovalTimesOut: keepsRunPaused)
        let resolvedAction = resolvedSendClick()
        let approvalProvenance = await screenActionCoordinator.requestApprovalInComputerUseRun(
            for: resolvedAction,
            screenCaptures: [],
            userUtterance: "send the email",
            spokenIntroduction: nil,
            isBackgroundTaskFirstStep: false
        )
        #expect(approvalProvenance == nil)
        // The user grabbing the mouse mid-run.
        screenActionCoordinator.speakUnlessScreenWorkIsQuiet("okay, you've got it.")
        screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false)
        return recordedCoordinator
    }

    @Test func withUpdatesOffTheTakeoverIsSilentButATimeoutIsSaid() async {
        let recordedCoordinator = await letARunsApprovalCardTimeOut(speaksUpdatesWhileActing: false)
        // The card's prompt and the takeover go unsaid; the user didn't
        // cause the timeout, so it's still said.
        #expect(recordedCoordinator.spokenLines == ["i didn't hear a yes, so i paused there. say continue to carry on."])
        #expect(recordedCoordinator.chimeCount == 1)

        // Outside screen work, lines are said as always.
        recordedCoordinator.screenActionCoordinator.speakUnlessScreenWorkIsQuiet("i'd need accessibility permission.")
        #expect(recordedCoordinator.spokenLines.last == "i'd need accessibility permission.")
    }

    /// A background task's run or an unsaved reply keeps nothing paused:
    /// "say continue" would promise what isn't there.
    @Test func aTimeoutWithNothingKeptPausedSaysItStopped() async {
        let recordedCoordinator = await letARunsApprovalCardTimeOut(speaksUpdatesWhileActing: false, keepsRunPaused: false)
        #expect(recordedCoordinator.spokenLines == ["i didn't hear a yes, so i stopped there."])
    }

    @Test func withUpdatesOnTheTakeoverAndTimeoutLinesAreSpoken() async {
        let recordedCoordinator = await letARunsApprovalCardTimeOut(speaksUpdatesWhileActing: true)
        #expect(recordedCoordinator.spokenLines.contains("i didn't hear a yes, so i paused there. say continue to carry on."))
        #expect(recordedCoordinator.spokenLines.contains("okay, you've got it."))
        #expect(recordedCoordinator.chimeCount == 0)
    }

    // MARK: - The Elf's own words

    private let lineBeforeFirstHandOver = "I'll open System Settings for you now."
    private let lineBetweenHandOvers = "Settings is open, so next I'll switch on dark mode."
    private let closingSummary = "Dark mode is on now, and everything worked as planned."

    /// A spoken reply driven like CompanionManager drives it: round 1 says
    /// a line (with a notepad line) and hands over, round 2 says another and
    /// hands over again, the last round sums up.
    private struct PresentedHandOverTurn {
        let recordingProvider: RecordingSpeechSynthesisProvider
        let spokenAfterFirstRound: [String]
        let spokenAfterSecondRound: [String]
        let spokenAtTheEnd: [String]
        let writtenNotepadLines: [String]
    }

    private func presentHandOverTurn(holdsSpeechForScreenWork: Bool) async -> PresentedHandOverTurn {
        let recordingProvider = RecordingSpeechSynthesisProvider()
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: recordingProvider)
        let companionEventBus = CompanionEventBus()
        var writtenNotepadLines: [String] = []
        let eventSubscription = companionEventBus.events.sink { companionEvent in
            if case let .notepadLineWritten(lineText) = companionEvent {
                writtenNotepadLines.append(lineText)
            }
        }
        defer { eventSubscription.cancel() }
        let streamingReplyPresenter = StreamingReplyPresenter(
            companionEventBus: companionEventBus,
            streamingSpeechPlayer: streamingSpeechPlayer,
            speechProvider: recordingProvider
        )
        streamingReplyPresenter.holdsSpeechForScreenWork = holdsSpeechForScreenWork

        streamingReplyPresenter.receive(replyTextDelta: lineBeforeFirstHandOver + " [NOTEPAD_LINE:open settings]")
        streamingReplyPresenter.markEndOfModelRound(calledToolNames: [HandToScreenAgentTool.toolName])
        await letSpeechSettle()
        let spokenAfterFirstRound = recordingProvider.playedSentences

        streamingReplyPresenter.receive(replyTextDelta: lineBetweenHandOvers)
        streamingReplyPresenter.markEndOfModelRound(calledToolNames: [HandToScreenAgentTool.toolName])
        await letSpeechSettle()
        let spokenAfterSecondRound = recordingProvider.playedSentences

        streamingReplyPresenter.receive(replyTextDelta: closingSummary)
        streamingReplyPresenter.markEndOfModelRound(calledToolNames: [])
        streamingReplyPresenter.finish(finalSpokenText: closingSummary)
        await waitUntil { !streamingSpeechPlayer.isSpeaking }

        return PresentedHandOverTurn(
            recordingProvider: recordingProvider,
            spokenAfterFirstRound: spokenAfterFirstRound,
            spokenAfterSecondRound: spokenAfterSecondRound,
            spokenAtTheEnd: recordingProvider.playedSentences,
            writtenNotepadLines: writtenNotepadLines
        )
    }

    @Test func withUpdatesOffTheLineBeforeAHandOverIsNotSpoken() async {
        let presentedTurn = await presentHandOverTurn(holdsSpeechForScreenWork: true)
        #expect(presentedTurn.spokenAfterFirstRound.isEmpty)
        #expect(!presentedTurn.spokenAtTheEnd.contains(lineBeforeFirstHandOver))
        // The notepad line the unsaid sentence carried is still shown.
        #expect(presentedTurn.writtenNotepadLines == ["open settings"])
    }

    @Test func withUpdatesOffTextBetweenHandOversIsNotSpoken() async {
        let presentedTurn = await presentHandOverTurn(holdsSpeechForScreenWork: true)
        #expect(presentedTurn.spokenAfterSecondRound.isEmpty)
        #expect(!presentedTurn.spokenAtTheEnd.contains(lineBetweenHandOvers))
    }

    @Test func withUpdatesOffTheFinalSummaryIsSpoken() async {
        let presentedTurn = await presentHandOverTurn(holdsSpeechForScreenWork: true)
        #expect(presentedTurn.spokenAtTheEnd == [closingSummary])
    }

    @Test func withUpdatesOnEveryRoundIsSpokenAsBefore() async {
        let presentedTurn = await presentHandOverTurn(holdsSpeechForScreenWork: false)
        #expect(presentedTurn.spokenAfterFirstRound == [lineBeforeFirstHandOver])
        #expect(presentedTurn.spokenAtTheEnd == [lineBeforeFirstHandOver, lineBetweenHandOvers, closingSummary])
        #expect(presentedTurn.writtenNotepadLines == ["open settings"])
    }

    @Test func withUpdatesOffATurnWithoutAHandOverIsSpokenAtRoundEnd() async {
        let recordingProvider = RecordingSpeechSynthesisProvider()
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: recordingProvider)
        let streamingReplyPresenter = StreamingReplyPresenter(
            companionEventBus: CompanionEventBus(),
            streamingSpeechPlayer: streamingSpeechPlayer,
            speechProvider: recordingProvider
        )
        streamingReplyPresenter.holdsSpeechForScreenWork = true
        let firstSentence = "Let me check your notes on that one first."
        streamingReplyPresenter.receive(replyTextDelta: firstSentence + " And then")
        await letSpeechSettle()
        // Held until the round ends: the cost of the switch.
        #expect(recordingProvider.playedSentences.isEmpty)

        streamingReplyPresenter.markEndOfModelRound(calledToolNames: ["read_file"])
        await waitUntil { recordingProvider.playedSentences.count == 2 }
        #expect(recordingProvider.playedSentences == [firstSentence, "And then"])

        streamingReplyPresenter.receive(replyTextDelta: "Your notes say the meeting is on Friday.")
        streamingReplyPresenter.finish(finalSpokenText: "")
        await waitUntil { !streamingSpeechPlayer.isSpeaking }
        #expect(recordingProvider.playedSentences.last == "Your notes say the meeting is on Friday.")
    }

    @Test func withUpdatesOnSpeechIsUnchanged() async {
        let recordingProvider = RecordingSpeechSynthesisProvider()
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: recordingProvider)
        let streamingReplyPresenter = StreamingReplyPresenter(
            companionEventBus: CompanionEventBus(),
            streamingSpeechPlayer: streamingSpeechPlayer,
            speechProvider: recordingProvider
        )
        let firstSentence = "I'll open System Settings for you now."
        streamingReplyPresenter.receive(replyTextDelta: firstSentence + " Then I")
        // Sentence by sentence: the first is said before the round ends.
        await waitUntil { recordingProvider.playedSentences == [firstSentence] }
        #expect(recordingProvider.playedSentences == [firstSentence])

        streamingReplyPresenter.markEndOfModelRound(calledToolNames: [HandToScreenAgentTool.toolName])
        streamingReplyPresenter.finish(finalSpokenText: "")
        await waitUntil { !streamingSpeechPlayer.isSpeaking }
        #expect(recordingProvider.playedSentences == [firstSentence, "Then I"])
    }

    @Test func escLeavesHeldSentencesUnsaid() async {
        let recordingProvider = RecordingSpeechSynthesisProvider()
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: recordingProvider)
        let streamingReplyPresenter = StreamingReplyPresenter(
            companionEventBus: CompanionEventBus(),
            streamingSpeechPlayer: streamingSpeechPlayer,
            speechProvider: recordingProvider
        )
        streamingReplyPresenter.holdsSpeechForScreenWork = true
        streamingReplyPresenter.receive(replyTextDelta: "I'll open System Settings for you now.")
        streamingReplyPresenter.abandon()
        // A finish arriving late (a turn that returned as Esc landed) has
        // nothing left to say.
        streamingReplyPresenter.finish(finalSpokenText: "")
        await letSpeechSettle()
        #expect(recordingProvider.playedSentences.isEmpty)
    }

    @Test func speechIsHeldOnlyWithUpdatesOffAndAHandOverOffered() {
        #expect(CompanionTurnPipeline.holdsSpeechForScreenWork(speaksUpdatesWhileActing: false, offersHandOverToScreenAgent: true))
        #expect(!CompanionTurnPipeline.holdsSpeechForScreenWork(speaksUpdatesWhileActing: false, offersHandOverToScreenAgent: false))
        #expect(!CompanionTurnPipeline.holdsSpeechForScreenWork(speaksUpdatesWhileActing: true, offersHandOverToScreenAgent: true))
        #expect(!CompanionTurnPipeline.holdsSpeechForScreenWork(speaksUpdatesWhileActing: true, offersHandOverToScreenAgent: false))
    }

    // MARK: - The prompt

    @Test func thePromptDropsTheAnnouncementWhenUpdatesAreOff() {
        let updatesOffPrompt = CompanionPromptBuilder.systemPrompt(
            coordinateConvention: .imagePixels,
            guidanceEncoding: .nativeTools,
            handsScreenWorkToScreenAgent: true,
            speaksUpdatesWhileActing: false
        )
        let updatesOnPrompt = CompanionPromptBuilder.systemPrompt(
            coordinateConvention: .imagePixels,
            guidanceEncoding: .nativeTools,
            handsScreenWorkToScreenAgent: true
        )
        let announcement = "before handing over, say in one short sentence what's about to happen. the user watches the screen while it works."
        let noAnnouncement = "hand over without announcing it; the user has spoken updates switched off."
        #expect(!updatesOffPrompt.contains(announcement))
        #expect(updatesOffPrompt.contains("- " + noAnnouncement))
        #expect(updatesOnPrompt.contains("- " + announcement))
        #expect(!updatesOnPrompt.contains(noAnnouncement))
        // Only that line differs; the closing summary is still asked for.
        #expect(updatesOffPrompt.replacingOccurrences(of: noAnnouncement, with: announcement) == updatesOnPrompt)
        #expect(updatesOffPrompt.contains("at the end, tell the user honestly in a sentence what was done"))

        // With marks off and the screen on request too.
        let bothOffPrompt = CompanionPromptBuilder.systemPrompt(
            coordinateConvention: .imagePixels,
            guidanceEncoding: .nativeTools,
            handsScreenWorkToScreenAgent: true,
            looksAtScreenOnRequest: true,
            showsMarksWhileActing: false,
            speaksUpdatesWhileActing: false
        )
        #expect(bothOffPrompt.contains("- " + noAnnouncement))
        #expect(!bothOffPrompt.contains(announcement))
    }

    // MARK: - Chat

    /// Runs a scripted hand-over turn through the Elf's loop with a spoken
    /// presenter fed like CompanionManager feeds it; returns the chat text
    /// and what was said.
    private func runHandOverTurnThroughTheLoop(
        holdsSpeechForScreenWork: Bool,
        finalResponse: LanguageModelResponse? = nil,
        toolRegistry: ElfToolRegistry? = nil,
        toolContext: ElfToolContext? = nil
    ) async throws -> (chatText: String, spokenSentences: [String]) {
        let recordingProvider = RecordingSpeechSynthesisProvider()
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: recordingProvider)
        let streamingReplyPresenter = StreamingReplyPresenter(
            companionEventBus: CompanionEventBus(),
            streamingSpeechPlayer: streamingSpeechPlayer,
            speechProvider: recordingProvider
        )
        streamingReplyPresenter.holdsSpeechForScreenWork = holdsSpeechForScreenWork
        let handOverCall = { ScriptedLanguageModelProvider.toolCall(HandToScreenAgentTool.toolName, ["task": "turn on dark mode"]) }
        let languageModelProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([handOverCall()], text: lineBeforeFirstHandOver),
            ScriptedLanguageModelProvider.toolCalls([handOverCall()], text: lineBetweenHandOvers),
            finalResponse ?? ScriptedLanguageModelProvider.reply(closingSummary),
        ])
        var chatText = ""
        let loopResult = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "you're an elf", userText: "turn on dark mode", tools: []),
            languageModelProvider: languageModelProvider,
            toolRegistry: toolRegistry ?? ElfToolRegistry(tools: []),
            toolContext: toolContext,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: 4,
            onReplyTextDelta: { replyTextDelta in
                streamingReplyPresenter.receive(replyTextDelta: replyTextDelta)
                chatText += replyTextDelta
            },
            onModelRoundEnded: { calledToolNames in
                streamingReplyPresenter.markEndOfModelRound(calledToolNames: calledToolNames)
                chatText += "\n"
            }
        )
        streamingReplyPresenter.finish(finalSpokenText: loopResult.replyText)
        await waitUntil { !streamingSpeechPlayer.isSpeaking }
        return (chatText, recordingProvider.playedSentences)
    }

    @Test func chatTextIsTheSameEitherWay() async throws {
        let updatesOn = try await runHandOverTurnThroughTheLoop(holdsSpeechForScreenWork: false)
        let updatesOff = try await runHandOverTurnThroughTheLoop(holdsSpeechForScreenWork: true)
        #expect(updatesOff.chatText == updatesOn.chatText)
        #expect(updatesOff.chatText.contains(lineBeforeFirstHandOver))
        #expect(updatesOff.chatText.contains(lineBetweenHandOvers))
        #expect(updatesOff.chatText.contains(closingSummary))
        // Only what's said differs.
        #expect(updatesOn.spokenSentences == [lineBeforeFirstHandOver, lineBetweenHandOvers, closingSummary])
        #expect(updatesOff.spokenSentences == [closingSummary])
    }

    // MARK: - A closing summary that also points or saves

    /// The presenter's side: the last round calls a tool that needs no
    /// further round, so its end is the turn's end.
    private func spokenAfterAFinalRoundCalling(_ finalRoundToolNames: [String]) async -> [String] {
        let recordingProvider = RecordingSpeechSynthesisProvider()
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: recordingProvider)
        let streamingReplyPresenter = StreamingReplyPresenter(
            companionEventBus: CompanionEventBus(),
            streamingSpeechPlayer: streamingSpeechPlayer,
            speechProvider: recordingProvider
        )
        streamingReplyPresenter.holdsSpeechForScreenWork = true
        streamingReplyPresenter.receive(replyTextDelta: lineBeforeFirstHandOver)
        streamingReplyPresenter.markEndOfModelRound(calledToolNames: [HandToScreenAgentTool.toolName])
        streamingReplyPresenter.receive(replyTextDelta: closingSummary)
        streamingReplyPresenter.markEndOfModelRound(calledToolNames: finalRoundToolNames)
        streamingReplyPresenter.finish(finalSpokenText: closingSummary)
        await waitUntil { !streamingSpeechPlayer.isSpeaking }
        return recordingProvider.playedSentences
    }

    @Test func withUpdatesOffAClosingSummaryThatPointsIsSpoken() async {
        #expect(await spokenAfterAFinalRoundCalling(["point_at"]) == [closingSummary])
    }

    @Test func withUpdatesOffAClosingSummaryThatSavesAFileIsSpoken() async {
        #expect(await spokenAfterAFinalRoundCalling(["write_file"]) == [closingSummary])
    }

    @Test func withUpdatesOffWordsBeforeALaterRoundAreNotSpoken() async {
        let recordingProvider = RecordingSpeechSynthesisProvider()
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: recordingProvider)
        let streamingReplyPresenter = StreamingReplyPresenter(
            companionEventBus: CompanionEventBus(),
            streamingSpeechPlayer: streamingSpeechPlayer,
            speechProvider: recordingProvider
        )
        streamingReplyPresenter.holdsSpeechForScreenWork = true
        streamingReplyPresenter.receive(replyTextDelta: lineBeforeFirstHandOver)
        streamingReplyPresenter.markEndOfModelRound(calledToolNames: [HandToScreenAgentTool.toolName])
        // After the hand-over, a round reads a file and another round follows.
        streamingReplyPresenter.receive(replyTextDelta: "Let me check my notes on the display settings.")
        streamingReplyPresenter.markEndOfModelRound(calledToolNames: ["read_file"])
        streamingReplyPresenter.receive(replyTextDelta: closingSummary)
        streamingReplyPresenter.markEndOfModelRound(calledToolNames: [])
        streamingReplyPresenter.finish(finalSpokenText: closingSummary)
        await waitUntil { !streamingSpeechPlayer.isSpeaking }
        #expect(recordingProvider.playedSentences == [closingSummary])
    }

    @Test func throughTheLoopAClosingSummaryThatPointsIsSpoken() async throws {
        // Pointing with words asks for no further round: the loop ends here.
        let finalResponse = ScriptedLanguageModelProvider.toolCalls(
            [ScriptedLanguageModelProvider.toolCall("point_at", ["x": 10, "y": 10, "label": "dark mode"])],
            text: closingSummary
        )
        let updatesOff = try await runHandOverTurnThroughTheLoop(holdsSpeechForScreenWork: true, finalResponse: finalResponse)
        #expect(updatesOff.spokenSentences == [closingSummary])
        #expect(updatesOff.chatText.contains(lineBeforeFirstHandOver))
    }

    @Test func throughTheLoopAClosingSummaryThatSavesAFileIsSpoken() async throws {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "turn on dark mode",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        // Saving a file needs no result back: the loop ends after it.
        let finalResponse = ScriptedLanguageModelProvider.toolCalls(
            [ScriptedLanguageModelProvider.toolCall("write_file", ["path": "files/dark-mode.md", "content": "it's on"])],
            text: closingSummary
        )
        let updatesOff = try await runHandOverTurnThroughTheLoop(
            holdsSpeechForScreenWork: true,
            finalResponse: finalResponse,
            toolRegistry: ElfToolRegistry.standard(),
            toolContext: toolContext
        )
        #expect(updatesOff.spokenSentences == [closingSummary])
        #expect(FileManager.default.fileExists(atPath: home.filesDirectory.appendingPathComponent("dark-mode.md").path))
    }
}
