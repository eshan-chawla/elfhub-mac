//
//  ElevenLabsScribeTests.swift
//  elfhubTests
//
//  ElevenLabs Scribe speech recognition: the realtime address with the
//  Elfs' names as keyterms, the audio chunks sent while push-to-talk is
//  held (the last one commits), reading Scribe's answers, and the language
//  the user picked for speech recognition.
//

import Foundation
import Testing
@testable import elfhub

struct ElevenLabsScribeTests {

    @Test func theRealtimeAddressAsksForManualCommitsAndTheElfsNames() throws {
        let websocketURL = try ElevenLabsScribeProtocol.websocketURL(keyterms: ["Juniper", " juniper ", "", "Clementine"])
        let queryItems = URLComponents(url: websocketURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(websocketURL.host == "api.elevenlabs.io")
        #expect(websocketURL.path == "/v1/speech-to-text/realtime")
        #expect(queryItems.first { $0.name == "model_id" }?.value == "scribe_v2_realtime")
        #expect(queryItems.first { $0.name == "audio_format" }?.value == "pcm_16000")
        #expect(queryItems.first { $0.name == "commit_strategy" }?.value == "manual")
        #expect(queryItems.filter { $0.name == "keyterms" }.map(\.value) == ["Juniper", "Clementine"],
                "names are sent once each, blanks left out")
    }

    @Test func aChosenLanguageIsSentSoScribeDoesntGuess() throws {
        let fixedLanguageURL = try ElevenLabsScribeProtocol.websocketURL(keyterms: [], languageCode: "hi")
        let fixedLanguageQueryItems = URLComponents(url: fixedLanguageURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(fixedLanguageQueryItems.first { $0.name == "language_code" }?.value == "hi")

        let automaticURL = try ElevenLabsScribeProtocol.websocketURL(keyterms: [], languageCode: nil)
        let automaticQueryItems = URLComponents(url: automaticURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(!automaticQueryItems.contains { $0.name == "language_code" }, "Automatic lets Scribe detect the language")
    }

    @Test func theLanguageSettingIsAutomaticUntilChosenAndOnlyKeepsKnownLanguages() {
        let previousLanguageCode = SpeechRecognitionLanguageSettings.chosenLanguageCode
        defer { SpeechRecognitionLanguageSettings.chosenLanguageCode = previousLanguageCode }

        SpeechRecognitionLanguageSettings.chosenLanguageCode = nil
        #expect(SpeechRecognitionLanguageSettings.chosenLanguageCode == nil)
        SpeechRecognitionLanguageSettings.chosenLanguageCode = "de"
        #expect(SpeechRecognitionLanguageSettings.chosenLanguageCode == "de")
        SpeechRecognitionLanguageSettings.chosenLanguageCode = "klingon"
        #expect(SpeechRecognitionLanguageSettings.chosenLanguageCode == nil)

        let selectableLanguages = SpeechRecognitionLanguageSettings.selectableLanguages
        #expect(selectableLanguages.count == Set(SpeechRecognitionLanguageSettings.selectableLanguageCodes).count)
        #expect(selectableLanguages.allSatisfy { !$0.displayName.isEmpty })
    }

    @Test func applesLocaleFollowsTheChosenLanguage() {
        let supportedLocales = ["en-US", "en-CA", "en-GB", "es-ES", "es-MX", "fr-CA", "fr-FR", "zh-CN", "zh-TW"]
            .map(Locale.init(identifier:))
        #expect(SpeechRecognitionLanguageSettings.appleRecognitionLocale(
            forLanguageCode: "en", amongSupportedLocales: supportedLocales, userRegionCode: "CA")?.region?.identifier == "CA",
            "the user's own region first")
        #expect(SpeechRecognitionLanguageSettings.appleRecognitionLocale(
            forLanguageCode: "es", amongSupportedLocales: supportedLocales, userRegionCode: "CA")?.region?.identifier == "ES",
            "else the language's main region")
        #expect(SpeechRecognitionLanguageSettings.appleRecognitionLocale(
            forLanguageCode: "zh", amongSupportedLocales: supportedLocales, userRegionCode: "CA")?.region?.identifier == "CN")
        #expect(SpeechRecognitionLanguageSettings.appleRecognitionLocale(
            forLanguageCode: "sw", amongSupportedLocales: supportedLocales, userRegionCode: "CA") == nil,
            "a language Apple doesn't have falls back to the Mac's")
    }

    @Test func theSettingSaysWhatItDoesForTheRecognitionInUse() {
        #expect(SpeechRecognitionLanguageSettings.explanation(for: .elevenLabsScribe, chosenLanguageCode: nil).contains("works out the language"))
        #expect(SpeechRecognitionLanguageSettings.explanation(for: .elevenLabsScribe, chosenLanguageCode: "en").contains("only"))
        #expect(SpeechRecognitionLanguageSettings.explanation(for: .assemblyAI, chosenLanguageCode: "en").contains("picks the language itself"))
    }

    @Test func keytermsStayWithinScribesRealtimeLimits() throws {
        let manyNames = (0..<300).map { "Name\($0)" }
        let websocketURL = try ElevenLabsScribeProtocol.websocketURL(keyterms: manyNames)
        let sentKeyterms = (URLComponents(url: websocketURL, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .filter { $0.name == "keyterms" }
            .compactMap(\.value)
        #expect(sentKeyterms.count <= 100)
        #expect(sentKeyterms.reduce(0) { $0 + $1.count } <= 1_000,
                "over 1,000 characters the server closes the connection")
        #expect(sentKeyterms.first == "Name0", "the most important terms are kept")
    }

    @Test func audioIsSentAsBase64ChunksAndTheLastOneCommits() throws {
        let audioData = Data([0x01, 0x02, 0x03, 0x04])
        let audioMessage = try #require(
            JSONSerialization.jsonObject(with: Data(ElevenLabsScribeProtocol.audioChunkMessage(pcm16AudioData: audioData, commit: false).utf8)) as? [String: Any]
        )
        #expect(audioMessage["message_type"] as? String == "input_audio_chunk")
        #expect(audioMessage["audio_base_64"] as? String == audioData.base64EncodedString())
        #expect(audioMessage["commit"] as? Bool == false)
        #expect(audioMessage["sample_rate"] as? Int == 16_000)

        let committingMessage = try #require(
            JSONSerialization.jsonObject(with: Data(ElevenLabsScribeProtocol.audioChunkMessage(pcm16AudioData: Data(), commit: true).utf8)) as? [String: Any]
        )
        #expect(committingMessage["commit"] as? Bool == true)
        #expect(committingMessage["audio_base_64"] as? String == "")
    }

    @Test func audioGoesInChunksOfAtLeastATenthOfASecond() {
        #expect(ElevenLabsScribeProtocol.minimumAudioChunkByteCount == 3_200, "100 ms of 16 kHz 16-bit audio")
    }

    @Test func theCommittingChunkAlwaysCarriesAudioEndingInSilence() {
        let silenceByteCount = ElevenLabsScribeProtocol.commitSilenceByteCount
        #expect(silenceByteCount == 11_200, "0.35 s of 16 kHz 16-bit audio")

        let withNothingLeft = ElevenLabsScribeProtocol.finalCommitAudio(pendingPCM16AudioData: Data())
        #expect(withNothingLeft.count == silenceByteCount, "a bare commit is refused as commit_throttled")
        #expect(withNothingLeft.allSatisfy { $0 == 0 })

        let leftoverAudio = Data([0x01, 0x02, 0x03, 0x04])
        let withAudioLeft = ElevenLabsScribeProtocol.finalCommitAudio(pendingPCM16AudioData: leftoverAudio)
        #expect(withAudioLeft.prefix(4) == leftoverAudio, "what's left of the recording goes first")
        #expect(withAudioLeft.count == leftoverAudio.count + silenceByteCount)
    }

    @Test func warningsThatDontEndTheSessionAreAdvisory() {
        #expect(ElevenLabsScribeProtocol.serverMessage(from: #"{"message_type":"commit_throttled","error":"too soon"}"#) == .advisory("commit_throttled"))
        #expect(ElevenLabsScribeProtocol.serverMessage(from: #"{"message_type":"chunk_size_exceeded","error":"big"}"#) == .advisory("chunk_size_exceeded"))
        #expect(ElevenLabsScribeProtocol.serverMessage(from: #"{"message_type":"insufficient_audio_activity"}"#) == .advisory("insufficient_audio_activity"))
        #expect(ElevenLabsScribeProtocol.errorMessageTypes.isDisjoint(with: ElevenLabsScribeProtocol.advisoryMessageTypes))
        #expect(ElevenLabsScribeProtocol.advisoryMessageTypesThatEndTheWaitForTheFinalTranscript
            .isSubset(of: ElevenLabsScribeProtocol.advisoryMessageTypes))
    }

    @Test func scribesAnswersAreRead() {
        #expect(ElevenLabsScribeProtocol.serverMessage(from: #"{"message_type":"session_started","session_id":"abc","config":{}}"#) == .sessionStarted)
        #expect(ElevenLabsScribeProtocol.serverMessage(from: #"{"message_type":"partial_transcript","text":"open the"}"#) == .partialTranscript("open the"))
        #expect(ElevenLabsScribeProtocol.serverMessage(from: #"{"message_type":"committed_transcript","text":"Open the settings."}"#) == .committedTranscript("Open the settings."))
        #expect(ElevenLabsScribeProtocol.serverMessage(from: #"{"message_type":"auth_error","error":"bad key"}"#)
                == .failure("ElevenLabs didn't accept the key for speech recognition."))
        #expect(ElevenLabsScribeProtocol.serverMessage(from: #"{"message_type":"rate_limited","error":"Slow down"}"#) == .failure("Slow down"))
        #expect(ElevenLabsScribeProtocol.serverMessage(from: #"{"message_type":"warning","warning":"x"}"#) == .other)
        #expect(ElevenLabsScribeProtocol.serverMessage(from: "not json") == .other)
    }

    @Test @MainActor func withoutAnElevenLabsKeyScribeSaysWhereToAddOne() {
        let scribeProvider = ElevenLabsScribeTranscriptionProvider(apiKey: nil)
        #expect(!scribeProvider.isConfigured)
        #expect(scribeProvider.unavailableExplanation?.contains("Settings › Accounts") == true)
        #expect(ElevenLabsScribeTranscriptionProvider(apiKey: "xi-key").isConfigured)
    }
}
