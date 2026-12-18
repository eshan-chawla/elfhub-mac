//
//  ModelCapabilityCheckTests.swift
//  elfhubTests
//
//  The check that sets "uses tools" and "sees your screen" from what a new
//  model does: three tiny requests, run against a scripted model.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ModelCapabilityCheckTests {
    /// A checker whose provider is the scripted one; records every
    /// configuration it was asked to build a provider for.
    private final class ConfigurationRecorder {
        var receivedConfigurations: [ProviderConfiguration] = []
    }

    /// The square is red unless a test asks for another colour, so the
    /// scripted "Red." answers are right.
    private func makeChecker(
        provider: ScriptedLanguageModelProvider,
        recorder: ConfigurationRecorder = ConfigurationRecorder(),
        probeColour: ModelCapabilityProbeColour = .red
    ) -> ModelCapabilityChecker {
        ModelCapabilityChecker(
            makeProvider: { configuration in
                recorder.receivedConfigurations.append(configuration)
                return provider
            },
            chooseProbeColour: { probeColour }
        )
    }

    /// A reply cut off at the output-token limit, as a reasoning model's is
    /// when its thinking used the whole budget.
    private func cutOffReply(_ replyText: String = "") -> LanguageModelResponse {
        LanguageModelResponse(
            text: replyText, toolCalls: [], assistantContent: replyText.isEmpty ? [] : [.text(replyText)],
            duration: 0, stopReason: .outputTokenLimit
        )
    }

    private var readyToolCall: LanguageModelToolCall {
        LanguageModelToolCall(toolCallIdentifier: "1", toolName: "report_ready", argumentsJSON: "{\"status\":\"ok\"}")
    }

    @Test func aModelThatAnswersCallsToolsAndSeesRedPassesEverything() async throws {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.reply("ok"),
            ScriptedLanguageModelProvider.toolCalls([readyToolCall]),
            ScriptedLanguageModelProvider.reply("Red."),
        ])
        let recorder = ConfigurationRecorder()
        let checker = makeChecker(provider: provider, recorder: recorder)
        var configuration = LanguageModelProviderCatalog.customOpenAICompatibleConfiguration()
        configuration.supportsToolCalling = false
        configuration.supportsVision = false

        let result = try await checker.check(configuration, onStage: { _ in })

        #expect(result == ModelCapabilityCheckResult(usesTools: true, seesImages: true))
        #expect(provider.receivedRequests.count == 3)
        #expect(provider.receivedRequests[1].tools.map(\.name) == ["report_ready"])
        let imageBlockCount = provider.receivedRequests[2].messages.last?.content.filter {
            if case .image = $0 { return true } else { return false }
        }.count
        #expect(imageBlockCount == 1)
        #expect(recorder.receivedConfigurations.count == 3)
        #expect(recorder.receivedConfigurations[1].supportsToolCalling)
        #expect(recorder.receivedConfigurations[2].supportsVision)
    }

    @Test func aToolOrImageErrorMeansNoNotFailure() async throws {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.reply("ok"),
            ScriptedLanguageModelProvider.reply("unused"),
            ScriptedLanguageModelProvider.reply("I can't see images"),
        ])
        provider.errorToThrowOnRequestNumber = (2, LanguageModelProviderError.httpError(statusCode: 400, body: "no tools"))
        let checker = makeChecker(provider: provider)

        let result = try await checker.check(LanguageModelProviderCatalog.customOpenAICompatibleConfiguration(), onStage: { _ in })

        #expect(result == ModelCapabilityCheckResult(usesTools: false, seesImages: false))
    }

    @Test func aTextFailureIsThrownSoTheUserSeesIt() async {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [])
        provider.errorToThrowOnRequestNumber = (1, LanguageModelProviderError.httpError(statusCode: 401, body: "bad key"))
        let checker = makeChecker(provider: provider)

        await #expect(throws: LanguageModelProviderError.self) {
            try await checker.check(LanguageModelProviderCatalog.customOpenAICompatibleConfiguration(), onStage: { _ in })
        }
        #expect(provider.receivedRequests.count == 1)
    }

    @Test func onlyOpenAICompatibleModelsAreChecked() {
        #expect(ModelCapabilityChecker.needsCheck(LanguageModelProviderCatalog.customOpenAICompatibleConfiguration()))
        #expect(!ModelCapabilityChecker.needsCheck(.directAnthropic()))
    }

    @Test func readsTheImageAnswer() {
        #expect(ModelCapabilityChecker.seesImage(inReply: "Red", probeColour: .red))
        #expect(ModelCapabilityChecker.seesImage(inReply: "It is red.", probeColour: .red))
        #expect(!ModelCapabilityChecker.seesImage(inReply: "I cannot view images", probeColour: .red))
        #expect(!ModelCapabilityChecker.seesImage(inReply: "blue", probeColour: .red))
        #expect(!ModelCapabilityChecker.seesImage(inReply: "bored", probeColour: .red))
    }

    @Test func theSquaresColourIsPickedPerCheckAndOnlyItsNameCounts() async throws {
        #expect(Set(ModelCapabilityProbeColour.allCases.map(\.name)).count >= 6, "hard to guess")
        #expect(ModelCapabilityChecker.seesImage(inReply: "Purple.", probeColour: .purple))
        #expect(!ModelCapabilityChecker.seesImage(inReply: "Red.", probeColour: .purple), "the usual guess isn't enough")

        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.reply("ok"),
            ScriptedLanguageModelProvider.toolCalls([readyToolCall]),
            ScriptedLanguageModelProvider.reply("Red."),
        ])
        let result = try await makeChecker(provider: provider, probeColour: .green)
            .check(LanguageModelProviderCatalog.customOpenAICompatibleConfiguration(), onStage: { _ in })
        #expect(result.seesImages == false, "a guessed red isn't seeing a green square")
        #expect(ModelCapabilityProbeColour.green.squarePNGData != ModelCapabilityProbeColour.red.squarePNGData)
    }

    @Test func probesHaveRoomForAReasoningModelsThinking() async throws {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.reply("ok"),
            ScriptedLanguageModelProvider.toolCalls([readyToolCall]),
            ScriptedLanguageModelProvider.reply("red"),
        ])
        _ = try await makeChecker(provider: provider).check(
            LanguageModelProviderCatalog.customOpenAICompatibleConfiguration(), onStage: { _ in })
        #expect(provider.receivedRequests.allSatisfy { $0.maxOutputTokens == 4096 })
    }

    @Test func aProbeCutOffAtTheTokenLimitIsInconclusive() async throws {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.reply("ok"),
            cutOffReply(),
            cutOffReply("Let me think about the colour of"),
        ])
        let result = try await makeChecker(provider: provider)
            .check(LanguageModelProviderCatalog.customOpenAICompatibleConfiguration(), onStage: { _ in })
        #expect(result == ModelCapabilityCheckResult(usesTools: nil, seesImages: nil))

        let answeredProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.reply("ok"),
            ScriptedLanguageModelProvider.toolCalls([readyToolCall]),
            cutOffReply("Red"),
        ])
        let answeredResult = try await makeChecker(provider: answeredProvider)
            .check(LanguageModelProviderCatalog.customOpenAICompatibleConfiguration(), onStage: { _ in })
        #expect(answeredResult == ModelCapabilityCheckResult(usesTools: true, seesImages: true),
                "an answer that arrived before the limit still counts")
    }

    @Test func stagesAreReportedInOrder() async throws {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.reply("ok"),
            ScriptedLanguageModelProvider.toolCalls([readyToolCall]),
            ScriptedLanguageModelProvider.reply("red"),
        ])
        let checker = makeChecker(provider: provider)
        var stages: [ModelCapabilityCheckStage] = []

        _ = try await checker.check(LanguageModelProviderCatalog.customOpenAICompatibleConfiguration(), onStage: { stage in
            stages.append(stage)
        })

        #expect(stages == [.answering, .usingTools, .seeingImages])
    }

    @Test func aCancelledRequestEndsTheCheckInsteadOfCountingAsNo() async {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply("ok")])
        provider.errorToThrowOnRequestNumber = (2, URLError(.cancelled))
        let checker = makeChecker(provider: provider)

        await #expect(throws: CancellationError.self) {
            try await checker.check(LanguageModelProviderCatalog.customOpenAICompatibleConfiguration(), onStage: { _ in })
        }
        #expect(provider.receivedRequests.count == 2)
    }
}
