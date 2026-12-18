//
//  OpenAILiveTranscriptionTests.swift
//  elfhubTests
//
//  OpenAI live speech recognition (gpt-live-transcribe): the session it asks
//  for, the messages it reads, the order of its transcripts, and when it
//  commits.
//

import Foundation
import Testing
@testable import elfhub

struct OpenAILiveTranscriptionTests {

    private func jsonObject(_ message: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(message.utf8))) as? [String: Any] ?? [:]
    }

    @Test func theSessionAsksForTranscriptionAt24kHzWithNoTurnDetection() {
        let message = jsonObject(OpenAILiveTranscriptionProtocol.sessionUpdateMessage(
            keywords: ["elfhub", "Pip"],
            languageCode: "en"
        ))
        #expect(message["type"] as? String == "session.update")
        let session = message["session"] as? [String: Any] ?? [:]
        #expect(session["type"] as? String == "transcription")
        let input = (session["audio"] as? [String: Any])?["input"] as? [String: Any] ?? [:]
        let format = input["format"] as? [String: Any] ?? [:]
        #expect(format["type"] as? String == "audio/pcm")
        #expect(format["rate"] as? Int == 24_000)
        #expect(input["turn_detection"] is NSNull, "the model takes no turn detection: elfhub commits")
        let transcription = input["transcription"] as? [String: Any] ?? [:]
        #expect(transcription["model"] as? String == "gpt-live-transcribe")
        #expect(transcription["keywords"] as? [String] == ["elfhub", "Pip"])
        #expect(transcription["languages"] as? [String] == ["en"])
    }

    @Test func withNoWordsOrLanguageNeitherIsSent() {
        let message = jsonObject(OpenAILiveTranscriptionProtocol.sessionUpdateMessage(keywords: [], languageCode: nil))
        let input = ((message["session"] as? [String: Any])?["audio"] as? [String: Any])?["input"] as? [String: Any] ?? [:]
        let transcription = input["transcription"] as? [String: Any] ?? [:]
        #expect(transcription["keywords"] == nil)
        #expect(transcription["languages"] == nil)
    }

    @Test func keywordsLoseWhatOpenAIRefuses() {
        let message = jsonObject(OpenAILiveTranscriptionProtocol.sessionUpdateMessage(
            keywords: ["<Pip>", "two\nlines"],
            languageCode: nil
        ))
        let input = ((message["session"] as? [String: Any])?["audio"] as? [String: Any])?["input"] as? [String: Any] ?? [:]
        let keywords = (input["transcription"] as? [String: Any])?["keywords"] as? [String] ?? []
        #expect(keywords.allSatisfy { !$0.contains("<") && !$0.contains(">") && !$0.contains("\n") })
    }

    @Test func audioGoesAsBase64Appends() {
        let message = jsonObject(OpenAILiveTranscriptionProtocol.audioAppendMessage(pcm16AudioData: Data([1, 2, 3])))
        #expect(message["type"] as? String == "input_audio_buffer.append")
        #expect(message["audio"] as? String == Data([1, 2, 3]).base64EncodedString())
        #expect(jsonObject(OpenAILiveTranscriptionProtocol.commitMessage)["type"] as? String == "input_audio_buffer.commit")
    }

    @Test func serverMessagesAreRead() {
        typealias ServerMessage = OpenAILiveTranscriptionProtocol.ServerMessage
        let read = OpenAILiveTranscriptionProtocol.serverMessage(from:)
        #expect(read(#"{"type":"session.updated","session":{}}"#) == ServerMessage.sessionUpdated)
        #expect(read(#"{"type":"input_audio_buffer.committed","item_id":"item_1","previous_item_id":null}"#)
                == ServerMessage.committed(itemIdentifier: "item_1"))
        #expect(read(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"item_1","delta":"Hel"}"#)
                == ServerMessage.delta(itemIdentifier: "item_1", text: "Hel"))
        #expect(read(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"item_1","transcript":"Hello."}"#)
                == ServerMessage.completed(itemIdentifier: "item_1", transcript: "Hello."))
        #expect(read(#"{"type":"conversation.item.input_audio_transcription.failed","item_id":"item_2","error":{"message":"x"}}"#)
                == ServerMessage.itemFailed(itemIdentifier: "item_2"))
        #expect(read(#"{"type":"error","error":{"type":"invalid_request_error","code":"input_audio_buffer_commit_empty","message":"buffer too small"}}"#)
                == ServerMessage.emptyCommit)
        #expect(read(#"{"type":"error","error":{"code":"invalid_api_key","message":"Incorrect API key"}}"#)
                == ServerMessage.failure("OpenAI didn't accept the key for speech recognition. Check it in Settings › Providers and keys."))
        #expect(read(#"{"type":"error","error":{"code":"unknown_parameter","message":"Unknown parameter: 'keywords'."}}"#)
                == ServerMessage.failure("Unknown parameter: 'keywords'."))
        #expect(read(#"{"type":"session.created"}"#) == ServerMessage.other)
    }

    @Test func transcriptsKeepTheOrderTheyWereSaidIn() {
        var items = OpenAILiveTranscriptItems()
        items.recordCommitted(itemIdentifier: "a")
        items.recordCommitted(itemIdentifier: "b")
        items.recordDelta(itemIdentifier: "b", text: "world")
        items.recordCompleted(itemIdentifier: "b", transcript: "world.")
        #expect(items.committedText == "", "the first stretch isn't in yet")
        #expect(items.fullTranscript == "world.")
        #expect(!items.areAllCommittedItemsCompleted)

        items.recordDelta(itemIdentifier: "a", text: "Hello")
        #expect(items.fullTranscript == "Hello world.")
        items.recordCompleted(itemIdentifier: "a", transcript: "Hello,")
        #expect(items.committedText == "Hello, world.")
        #expect(items.fullTranscript == "Hello, world.")
        #expect(items.areAllCommittedItemsCompleted)
    }

    @Test func aFailedStretchIsSkippedNotWaitedFor() {
        var items = OpenAILiveTranscriptItems()
        items.recordCommitted(itemIdentifier: "a")
        items.recordCommitted(itemIdentifier: "b")
        items.recordFailed(itemIdentifier: "a")
        items.recordCompleted(itemIdentifier: "b", transcript: "Still here.")
        #expect(items.areAllCommittedItemsCompleted)
        #expect(items.committedText == "Still here.")
        #expect(items.hasFailedItems, "the take is then incomplete, so its recording is transcribed")
        #expect(!OpenAILiveTranscriptItems().hasFailedItems)
    }

    @Test func itCommitsAtEachPauseAfterSpeech() {
        var scheduler = OpenAILiveCommitScheduler()
        let firstSpeech = scheduler.shouldCommit(afterChunkOfSeconds: 1.0, isQuiet: false)
        #expect(!firstSpeech)
        let shortPause = scheduler.shouldCommit(afterChunkOfSeconds: 0.4, isQuiet: true)
        #expect(!shortPause)
        let longEnoughPause = scheduler.shouldCommit(afterChunkOfSeconds: 0.2, isQuiet: true)
        #expect(longEnoughPause)
    }

    @Test func silenceAloneNeverCommitsButALongStretchDoes() {
        var quietScheduler = OpenAILiveCommitScheduler()
        let committedOnSilence = (0..<50).contains { _ in quietScheduler.shouldCommit(afterChunkOfSeconds: 0.1, isQuiet: true) }
        #expect(!committedOnSilence)

        var talkingScheduler = OpenAILiveCommitScheduler()
        let committedBefore30Seconds = (0..<299).contains { _ in talkingScheduler.shouldCommit(afterChunkOfSeconds: 0.1, isQuiet: false) }
        #expect(!committedBefore30Seconds)
        let committedAt30Seconds = talkingScheduler.shouldCommit(afterChunkOfSeconds: 0.1, isQuiet: false)
        #expect(committedAt30Seconds)
    }

    @Test func itIsAChoiceWithTheOpenAIKey() {
        #expect(TranscriptionProviderChoice(rawValue: "openAILive") == .openAILive)
        #expect(SpeechToTextAddChoice.openAILive.transcriptionChoice == .openAILive)
        #expect(SpeechToTextAddChoice.openAILive.accountProvider == .openAI)
        #expect(ServiceAccountSlot.openAILiveTranscription.currentKind == ServiceAccountKind(provider: .openAI))
        #expect(OpenAILiveTranscriptionProvider(apiKey: "sk-test").canCommitTextWhileSpeaking)
        #expect(OpenAILiveTranscriptionProvider(apiKey: nil).unavailableExplanation != nil)
    }
}
