//
//  DictationCleanupOnThisMacTests.swift
//  elfhubTests
//
//  Cleanup with a model on this Mac (Ollama): the request goes to Ollama on
//  localhost, the model is loaded while the user is still speaking, and a
//  model that's still loading gets longer to answer.
//

import Foundation
import Testing
@testable import elfhub

struct DictationCleanupOnThisMacTests {

    @Test func cleanupUsesTheUsersLanguageModelUnlessTheyPickOne() {
        #expect(DictationSettings.defaultCleanupModelChoice == .yourLanguageModel)
        #expect(DictationCleanupModelChoice(rawValue: "modelOnThisMac") == .modelOnThisMac)
    }

    @Test func aModelOnThisMacIsReachedThroughOllamaOnLocalhost() {
        let configuration = DictationCleanupOnThisMac.providerConfiguration(ollamaModelName: "llama3.2:3b")
        #expect(configuration.kind == .openAICompatible)
        #expect(configuration.baseURL == "http://localhost:11434/v1")
        #expect(configuration.model == "llama3.2:3b")
        #expect(configuration.presetIdentifier == LocalModelServerPreset.ollama.rawValue)
        #expect(LocalModelServerPreset.isLocalBaseURL(configuration.baseURL))
        #expect(!configuration.supportsVision)
        #expect(!configuration.supportsToolCalling)
        #expect(configuration.displayName == "llama3.2:3b on this Mac")
    }

    @Test func theModelIsLoadedWithAnEmptyRequestThatKeepsItInMemory() throws {
        let warmUpRequest = DictationCleanupOnThisMac.warmUpRequest(ollamaModelName: "llama3.2:3b")
        #expect(warmUpRequest.url?.absoluteString == "http://localhost:11434/api/generate")
        #expect(warmUpRequest.httpMethod == "POST")
        let bodyData = try #require(warmUpRequest.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(body["model"] as? String == "llama3.2:3b")
        #expect(body["prompt"] as? String == "")
        #expect(body["keep_alive"] as? String == DictationCleanupOnThisMac.keepAliveDuration)
        #expect(body["stream"] as? Bool == false)
    }

    @Test func eachKeyPressWarmsTheModelAtMostOnceEveryHalfMinute() {
        let startDate = Date(timeIntervalSinceReferenceDate: 1_000)
        typealias Schedule = DictationCleanupOnThisMac.WarmUpSchedule
        var schedule = Schedule()
        let firstPress = schedule.shouldWarmUp(ollamaModelName: "a", now: startDate)
        let pressTenSecondsLater = schedule.shouldWarmUp(ollamaModelName: "a", now: startDate.addingTimeInterval(10))
        let pressAfterSwitchingModel = schedule.shouldWarmUp(ollamaModelName: "b", now: startDate.addingTimeInterval(11))
        let pressHalfAMinuteLater = schedule.shouldWarmUp(ollamaModelName: "b", now: startDate.addingTimeInterval(42))
        #expect(firstPress)
        #expect(!pressTenSecondsLater)
        #expect(pressAfterSwitchingModel, "another model is loaded at once")
        #expect(pressHalfAMinuteLater)
    }

    @Test func aModelOnThisMacGetsLongerToAnswer() {
        let hundredWords = Array(repeating: "word", count: 100).joined(separator: " ")
        #expect(DictationTranscriptCleaner.timeoutSeconds(forRawTranscript: hundredWords, runsOnThisMac: false) == 6)
        #expect(DictationTranscriptCleaner.timeoutSeconds(forRawTranscript: hundredWords, runsOnThisMac: true) == 20)
    }
}
