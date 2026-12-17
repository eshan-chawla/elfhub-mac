//
//  SpeakableMarkdownSpeechPathTests.swift
//  elfhubTests
//
//  Every way text reaches the voice drops markdown marks: a streamed reply
//  (fence state carrying across sentences, an emptied sentence still
//  running its notepad reveal) and a complete text such as a task report.
//

import Combine
import Foundation
import Testing
@testable import elfhub

@MainActor
private final class SpeechRecordingProvider: SpeechSynthesisProvider {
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
struct SpeakableMarkdownSpeechPathTests {

    /// Yields until the player has said everything it was given.
    private func waitUntilSpeechEnds(of player: StreamingSpeechPlayer) async {
        for _ in 0..<2000 where player.isSpeaking {
            await Task.yield()
        }
    }

    @Test func aTaskReportGivenAsCompleteTextIsSpokenWithoutMarkdownMarks() async {
        let provider = SpeechRecordingProvider()
        let player = StreamingSpeechPlayer(onDeviceFallbackProvider: provider)
        player.speakAfterCurrentUtterance("**Done.** See [notes](https://x.y)", using: provider)
        await waitUntilSpeechEnds(of: player)
        #expect(provider.playedSentences.joined(separator: " ") == "Done. See notes")
    }

    @Test func aStreamedReplyKeepsItsFenceStateAcrossSentencesAndSaysTheCodeLineOnce() async {
        let provider = SpeechRecordingProvider()
        let player = StreamingSpeechPlayer(onDeviceFallbackProvider: provider)
        let presenter = StreamingReplyPresenter(
            companionEventBus: CompanionEventBus(),
            streamingSpeechPlayer: player,
            speechProvider: provider
        )
        presenter.receive(replyTextDelta: "Here is the script you asked me for today.\n```bash\necho one.\necho two.\n")
        presenter.receive(replyTextDelta: "echo three.\n```\nThat is all of it for now.")
        presenter.finish(finalSpokenText: "")
        await waitUntilSpeechEnds(of: player)
        let spokenText = provider.playedSentences.joined(separator: " ")
        #expect(spokenText.contains("(the code is in the chat)"))
        #expect(!spokenText.contains("echo"))
        #expect(spokenText.contains("That is all of it for now."))
        #expect(spokenText.components(separatedBy: "(the code is in the chat)").count == 2)
    }

    @Test func aSentenceThatFiltersToNothingSaysNothingButStillRunsItsNotepadReveal() async {
        let provider = SpeechRecordingProvider()
        let player = StreamingSpeechPlayer(onDeviceFallbackProvider: provider)
        let companionEventBus = CompanionEventBus()
        var writtenNotepadLines: [String] = []
        let eventSubscription = companionEventBus.events.sink { companionEvent in
            if case let .notepadLineWritten(lineText) = companionEvent {
                writtenNotepadLines.append(lineText)
            }
        }
        defer { eventSubscription.cancel() }
        let presenter = StreamingReplyPresenter(
            companionEventBus: companionEventBus,
            streamingSpeechPlayer: player,
            speechProvider: provider
        )
        presenter.receive(replyTextDelta: "```\n[NOTEPAD_LINE:kept line]\ninside the fence only here.\n```\n")
        presenter.finish(finalSpokenText: "")
        await waitUntilSpeechEnds(of: player)
        #expect(provider.playedSentences == ["(the code is in the chat)"])
        #expect(writtenNotepadLines == ["kept line"])
    }
}
