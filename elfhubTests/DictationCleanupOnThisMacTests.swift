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

    private static let tagsResponseWithCloudEntries = """
    {"models":[
      {"name":"llama3.2:3b","size":2000000000,"details":{"parameter_size":"3.2B"}},
      {"name":"gemma3:4b","size":3338801804},
      {"name":"gpt-oss:120b","remote_host":"https://ollama.com:443","remote_model":"gpt-oss:120b"},
      {"name":"hosted-a","remote_host":"https://ollama.com:443"},
      {"name":"hosted-b","remote_model":"hosted-b"},
      {"name":"qwen3-coder:480b-cloud"},
      {"name":"Kimi-K2:Cloud"},
      {"name":"deepseek-v3.1:CLOUD"},
      {"name":"mixed-Name-CLOUD"},
      {"name":"local-with-empty-remote","remote_host":"","remote_model":""}
    ]}
    """

    @Test func cloudEntriesAreLeftOutOfTheOnThisMacList() {
        let installedModels = OllamaWireFormat.parseInstalledModels(fromTagsResponse: Data(Self.tagsResponseWithCloudEntries.utf8))
        #expect(installedModels.map(\.name) == ["gemma3:4b", "llama3.2:3b", "local-with-empty-remote"])
    }

    @Test func cloudModelNamesAreRecognisedInAnyCase() {
        #expect(OllamaWireFormat.isCloudModelName("anything:cloud"))
        #expect(OllamaWireFormat.isCloudModelName("anything-Cloud"))
        #expect(!OllamaWireFormat.isCloudModelName("cloudy:7b"))
        #expect(!OllamaWireFormat.isCloudModelName("llama3.2:3b"))
    }

    private static func localNamesRead(fromTags tagsJSON: String) -> [String]? {
        OllamaWireFormat.localModelNamesIfRead(fromTagsResponse: Data(tagsJSON.utf8))
    }

    @Test func aSavedPickWithNoSuccessfulReadThisSessionIsNotUsed() {
        // A host-marked cloud model with a plain name, before any list was read.
        #expect(DictationCleanupOnThisMac.providerConfigurationForSavedPick(
            ollamaModelName: "hosted-a", localModelNamesReadThisSession: nil) == nil)
        #expect(DictationCleanupOnThisMac.providerConfigurationForSavedPick(
            ollamaModelName: "llama3.2:3b", localModelNamesReadThisSession: nil) == nil)
    }

    @Test func aFailedReadNeverCountsAsRead() {
        #expect(OllamaWireFormat.localModelNamesIfRead(fromTagsResponse: nil) == nil)
        #expect(Self.localNamesRead(fromTags: "not json") == nil)
        #expect(Self.localNamesRead(fromTags: #"{"error":"boom"}"#) == nil)
        #expect(Self.localNamesRead(fromTags: #"{"models":[]}"#) == [])
    }

    @Test func aSavedPickListedAsCloudAfterASuccessfulReadIsNotUsed() {
        let localNames = Self.localNamesRead(fromTags: Self.tagsResponseWithCloudEntries)
        #expect(DictationCleanupOnThisMac.providerConfigurationForSavedPick(
            ollamaModelName: "hosted-a", localModelNamesReadThisSession: localNames) == nil)
        #expect(DictationCleanupOnThisMac.providerConfigurationForSavedPick(
            ollamaModelName: "gpt-oss:120b", localModelNamesReadThisSession: localNames) == nil)
        #expect(DictationCleanupOnThisMac.providerConfigurationForSavedPick(
            ollamaModelName: "Kimi-K2:CLOUD", localModelNamesReadThisSession: localNames) == nil)
        #expect(DictationCleanupOnThisMac.providerConfigurationForSavedPick(
            ollamaModelName: "not-installed:7b", localModelNamesReadThisSession: localNames) == nil)
    }

    @Test func aSavedPickListedAsLocalAfterASuccessfulReadIsUsed() {
        let localNames = Self.localNamesRead(fromTags: Self.tagsResponseWithCloudEntries)
        #expect(DictationCleanupOnThisMac.providerConfigurationForSavedPick(
            ollamaModelName: "llama3.2:3b", localModelNamesReadThisSession: localNames)?.model == "llama3.2:3b")
        #expect(DictationCleanupOnThisMac.providerConfigurationForSavedPick(
            ollamaModelName: "gemma3:4b", localModelNamesReadThisSession: localNames) != nil)
    }

    @Test func anEntryWhoseModelKeyEndsInCloudIsCloudEvenIfItsNameIsPlain() {
        let tagsJSON = #"{"models":[{"name":"plain","model":"plain:cloud"},{"name":"fine","model":"fine:latest"}]}"#
        #expect(Self.localNamesRead(fromTags: tagsJSON) == ["fine"])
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

    // MARK: The picker's detail text

    @MainActor @Test func aSavedPickNotInThisSessionsListSaysCleanupIsTypedAsHeard() {
        let asHeardText = "Your words are typed as heard until the list shows this model on this Mac."
        #expect(DictationCleanupModelPicker.detailTextForModelOnThisMac(
            ollamaModelName: "llama3.2:3b", localModelNamesReadThisSession: nil) == asHeardText)
        #expect(DictationCleanupModelPicker.detailTextForModelOnThisMac(
            ollamaModelName: "llama3.2:3b", localModelNamesReadThisSession: ["gemma3:4b"]) == asHeardText)
        #expect(DictationCleanupModelPicker.detailTextForModelOnThisMac(
            ollamaModelName: "llama3.2:3b", localModelNamesReadThisSession: []) == asHeardText)
    }

    @MainActor @Test func aSavedPickInThisSessionsListKeepsTheOllamaDetailText() {
        #expect(DictationCleanupModelPicker.detailTextForModelOnThisMac(
            ollamaModelName: "llama3.2:3b", localModelNamesReadThisSession: ["llama3.2:3b"])
            == "Through Ollama. It starts loading when you press the Dictate key, so it's ready when you let go.")
    }
}
