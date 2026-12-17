//
//  OpenAITranscriptionRequestTests.swift
//  elfhubTests
//
//  Uploads to OpenAI-compatible /audio/transcriptions endpoints: the two
//  request shapes (gpt-transcribe's keywords and languages, Whisper's
//  prompt and language), moving saved retired OpenAI models to
//  gpt-transcribe, and how long to wait for an uploaded recording.
//

import Foundation
import Testing
@testable import elfhub

struct OpenAITranscriptionRequestTests {

    private let testAudioFile = TranscriptionAudioFile(
        fileData: Data("AUDIO".utf8),
        filename: "voice-input.wav",
        mimeType: "audio/wav"
    )

    private func multipartBodyText(modelName: String, languageCode: String?, keyterms: [String]) -> String {
        let bodyData = OpenAITranscriptionRequestBody.makeMultipartBody(
            boundary: "TestBoundary",
            modelName: modelName,
            languageCode: languageCode,
            priorityOrderedKeyterms: keyterms,
            audioFile: testAudioFile
        )
        return String(decoding: bodyData, as: UTF8.self)
    }

    private func formField(_ fieldName: String, _ value: String) -> String {
        "Content-Disposition: form-data; name=\"\(fieldName)\"\r\n\r\n\(value)\r\n"
    }

    @Test func gptTranscribeIsTheOpenAIPresetsModel() {
        #expect(WhisperTranscriptionEndpointPreset.openAI.modelName == "gpt-transcribe")
        #expect(OpenAITranscriptionModelFamily(modelName: "gpt-transcribe") == .gptTranscribe)
        #expect(OpenAITranscriptionModelFamily(modelName: " GPT-Transcribe-2026-11-01 ") == .gptTranscribe)
        #expect(OpenAITranscriptionModelFamily(modelName: "gpt-4o-transcribe") == .whisperCompatible)
        #expect(OpenAITranscriptionModelFamily(modelName: "whisper-large-v3-turbo") == .whisperCompatible)
    }

    @Test func gptTranscribeGetsKeywordsAndLanguagesNotALanguageOrAVocabularyPrompt() {
        let bodyText = multipartBodyText(modelName: "gpt-transcribe", languageCode: "de", keyterms: ["Juniper", "<Pip>"])
        #expect(bodyText.contains(formField("model", "gpt-transcribe")))
        #expect(bodyText.contains(formField("languages[]", "de")))
        #expect(!bodyText.contains("name=\"language\""), "the docs say not to send both")
        #expect(bodyText.contains(formField("keywords[]", "Juniper")))
        #expect(bodyText.contains(formField("keywords[]", "Pip")), "< and > would fail the whole request")
        #expect(bodyText.contains(formField("prompt", OpenAITranscriptionRequestBody.gptTranscribeContextPrompt)))
        #expect(!bodyText.contains("Vocabulary:"))
        #expect(bodyText.contains("filename=\"voice-input.wav\""))
        #expect(bodyText.hasSuffix("--TestBoundary--\r\n"))
    }

    @Test func whisperFamilyModelsGetALanguageAndTheVocabularyInThePrompt() {
        let bodyText = multipartBodyText(modelName: "whisper-large-v3-turbo", languageCode: "hi", keyterms: ["Juniper", "Clementine"])
        #expect(bodyText.contains(formField("language", "hi")))
        #expect(!bodyText.contains("languages[]"))
        #expect(!bodyText.contains("keywords[]"))
        #expect(bodyText.contains(formField("prompt", "Vocabulary: Clementine, Juniper.")))
    }

    @Test func withoutALanguageOrKeytermsNeitherIsSent() {
        let gptTranscribeBodyText = multipartBodyText(modelName: "gpt-transcribe", languageCode: nil, keyterms: [])
        #expect(!gptTranscribeBodyText.contains("languages[]"))
        #expect(!gptTranscribeBodyText.contains("keywords[]"))

        let whisperBodyText = multipartBodyText(modelName: "whisper-1", languageCode: nil, keyterms: [])
        #expect(!whisperBodyText.contains("name=\"language\""))
        #expect(!whisperBodyText.contains("name=\"prompt\""))
    }

    @Test func savedRetiredOpenAIModelsMoveToGPTTranscribeOnOpenAIsOwnAddressOnly() {
        let openAIAddress = "https://api.openai.com/v1"
        #expect(WhisperTranscriptionSettings.replacementForRetiredOpenAIModel(baseURL: openAIAddress, modelName: "gpt-4o-transcribe") == "gpt-transcribe")
        #expect(WhisperTranscriptionSettings.replacementForRetiredOpenAIModel(baseURL: openAIAddress, modelName: "whisper-1") == "gpt-transcribe")
        #expect(WhisperTranscriptionSettings.replacementForRetiredOpenAIModel(baseURL: openAIAddress, modelName: "gpt-4o-mini-transcribe-2025-12-15") == "gpt-transcribe")
        #expect(WhisperTranscriptionSettings.replacementForRetiredOpenAIModel(baseURL: openAIAddress, modelName: "gpt-transcribe") == nil,
                "already the replacement")
        #expect(WhisperTranscriptionSettings.replacementForRetiredOpenAIModel(baseURL: openAIAddress, modelName: "whisper-10") == nil,
                "only the retired names, not anything starting alike")
        #expect(WhisperTranscriptionSettings.replacementForRetiredOpenAIModel(baseURL: "http://localhost:8000/v1", modelName: "whisper-1") == nil,
                "a local server keeps whatever name it uses")
        #expect(WhisperTranscriptionSettings.replacementForRetiredOpenAIModel(baseURL: "https://api.groq.com/openai/v1", modelName: "gpt-4o-transcribe") == nil)
    }

    @Test func theDiarizeModelIsNotMigrated() {
        let openAIAddress = "https://api.openai.com/v1"
        #expect(WhisperTranscriptionSettings.replacementForRetiredOpenAIModel(baseURL: openAIAddress, modelName: "gpt-4o-transcribe-diarize") == nil,
                "a different model that only shares the retired name's prefix")
        #expect(WhisperTranscriptionSettings.replacementForRetiredOpenAIModel(baseURL: openAIAddress, modelName: "GPT-4o-Transcribe-Diarize-2025-12-15") == nil,
                "dated snapshots and other casing are still the diarize model")
        #expect(WhisperTranscriptionSettings.replacementForRetiredOpenAIModel(baseURL: openAIAddress, modelName: "gpt-4o-transcribe") == "gpt-transcribe")
        #expect(WhisperTranscriptionSettings.replacementForRetiredOpenAIModel(baseURL: openAIAddress, modelName: "gpt-4o-transcribe-2025-03-20") == "gpt-transcribe")
    }

    @Test func theWaitForAnUploadedRecordingGrowsWithItsLength() {
        #expect(OpenAITranscriptionTiming.finalTranscriptWaitSeconds(forAudioDurationSeconds: 0) == 10)
        #expect(OpenAITranscriptionTiming.finalTranscriptWaitSeconds(forAudioDurationSeconds: 60) == 16)
        #expect(OpenAITranscriptionTiming.finalTranscriptWaitSeconds(forAudioDurationSeconds: 600) == 70)
        #expect(OpenAITranscriptionTiming.finalTranscriptWaitSeconds(forAudioDurationSeconds: 60) > 8,
                "a minute's upload is no longer cut off by the old fixed 8 s")
    }

    @Test func theUploadsOwnTimeoutNeverEndsItBeforeTheWait() {
        #expect(OpenAITranscriptionTiming.requestTimeoutSeconds(forAudioDurationSeconds: 0) == 45)
        #expect(OpenAITranscriptionTiming.requestTimeoutSeconds(forAudioDurationSeconds: 600) == 70,
                "a ten-minute take waits 70 s for its answer, so the request may take that long too")
        for audioDurationSeconds in stride(from: 0.0, through: 3_600.0, by: 30.0) {
            #expect(OpenAITranscriptionTiming.requestTimeoutSeconds(forAudioDurationSeconds: audioDurationSeconds)
                    >= OpenAITranscriptionTiming.finalTranscriptWaitSeconds(forAudioDurationSeconds: audioDurationSeconds))
        }
    }

    // MARK: Streaming the answer

    @Test func onlyOpenAIsOwnTranscribeModelsStreamTheirAnswer() {
        let openAIURL = URL(string: "https://api.openai.com/v1/audio/transcriptions")!
        #expect(OpenAITranscriptionStreaming.streamsAnswer(modelName: "gpt-transcribe", transcriptionsEndpointURL: openAIURL))
        #expect(OpenAITranscriptionStreaming.streamsAnswer(modelName: "gpt-4o-mini-transcribe", transcriptionsEndpointURL: openAIURL))
        #expect(!OpenAITranscriptionStreaming.streamsAnswer(modelName: "whisper-1", transcriptionsEndpointURL: openAIURL),
                "whisper-1 refuses stream")
        #expect(!OpenAITranscriptionStreaming.streamsAnswer(
            modelName: "gpt-transcribe",
            transcriptionsEndpointURL: URL(string: "https://api.groq.com/openai/v1/audio/transcriptions")!
        ))
        #expect(!OpenAITranscriptionStreaming.streamsAnswer(
            modelName: "gpt-4o-transcribe",
            transcriptionsEndpointURL: URL(string: "http://localhost:8000/v1/audio/transcriptions")!
        ))
    }

    @Test func aStreamedRequestSaysSoAndAPlainOneDoesNot() {
        let streamedBodyText = String(decoding: OpenAITranscriptionRequestBody.makeMultipartBody(
            boundary: "TestBoundary",
            modelName: "gpt-transcribe",
            languageCode: nil,
            priorityOrderedKeyterms: [],
            audioFile: testAudioFile,
            streamsAnswer: true
        ), as: UTF8.self)
        #expect(streamedBodyText.contains(formField("stream", "true")))
        #expect(!multipartBodyText(modelName: "gpt-transcribe", languageCode: nil, keyterms: []).contains("name=\"stream\""))
    }

    @Test func streamedEventsBuildTheTextAndDoneHasTheLastWord() {
        var streamedText = OpenAITranscriptionStreamedText()
        let lines = [
            "event: transcript.text.delta",
            #"data: {"type":"transcript.text.delta","delta":"Hello"}"#,
            "",
            #"data: {"type":"transcript.text.delta","delta":" there"}"#,
            ": keep-alive",
        ]
        for line in lines {
            streamedText.read(line: line)
        }
        #expect(streamedText.textSoFar == "Hello there")
        #expect(streamedText.finalText == nil)

        streamedText.read(line: #"data: {"type":"transcript.text.done","text":"Hello there."}"#)
        streamedText.read(line: "data: [DONE]")
        #expect(streamedText.finalText == "Hello there.")
        #expect(streamedText.textSoFar == "Hello there.")
    }

    @Test func anErrorInTheStreamIsKept() {
        var streamedText = OpenAITranscriptionStreamedText()
        streamedText.read(line: #"data: {"type":"error","error":{"message":"Audio file might be corrupted"}}"#)
        #expect(streamedText.errorMessage == "Audio file might be corrupted")
    }
}
