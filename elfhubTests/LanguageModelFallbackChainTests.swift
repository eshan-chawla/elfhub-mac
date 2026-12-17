import Foundation
import Testing
@testable import elfhub

@MainActor
struct LanguageModelFallbackChainTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    /// The stop `admitTurn` threw, or nil when it admitted the turn or threw something else.
    private func stopThrown(
        admitting selection: LanguageModelSelection,
        notifyingCheck: (ProviderConfiguration) -> SpendLimitCheck
    ) -> SpendLimitReachedError? {
        do {
            _ = try SpendLimitRouting.admitTurn(selection, notifyingCheck: notifyingCheck)
            return nil
        } catch let spendLimitReachedError as SpendLimitReachedError {
            return spendLimitReachedError
        } catch {
            return nil
        }
    }

    @Test func thePrimaryAnswersWhenItCan() {
        let selection = selectForTest(primary: fallbackTestClaude, entries: [fallbackEntry(fallbackTestGemini)])
        #expect(selection.answering == fallbackTestClaude)
        #expect(!selection.isOnFallback)
        #expect(selection.passedOver.isEmpty)
        #expect(selection.answeringSpendLimitCheck == .allowed)
        #expect(selection.reasonPrimaryWasPassedOver == nil)
    }

    @Test func theListIsTriedInOrderPastModelsAtTheirSpendLimit() {
        let selection = selectForTest(
            primary: fallbackTestClaude,
            entries: [fallbackEntry(fallbackTestGemini), fallbackEntry(fallbackTestPlan)],
            stopped: [
                fallbackTestClaude.id: sampleAnthropicSpendLimitReachedError(),
                fallbackTestGemini.id: sampleSpendLimitReachedError()
            ]
        )
        #expect(selection.answering == fallbackTestPlan)
        #expect(selection.isOnFallback)
        #expect(selection.answeringSpendLimitCheck == .allowed)
        #expect(selection.passedOverAtSpendLimit == [sampleAnthropicSpendLimitReachedError(), sampleSpendLimitReachedError()])
        #expect(selection.reasonPrimaryWasPassedOver == .spendLimitReached(sampleAnthropicSpendLimitReachedError()))
    }

    @Test func whenEveryModelIsAtItsLimitTheFirstStopStands() {
        let selection = selectForTest(
            primary: fallbackTestClaude,
            entries: [fallbackEntry(fallbackTestGemini)],
            stopped: [
                fallbackTestClaude.id: sampleAnthropicSpendLimitReachedError(),
                fallbackTestGemini.id: sampleSpendLimitReachedError()
            ]
        )
        #expect(selection.answering == fallbackTestClaude)
        #expect(!selection.isOnFallback)
        #expect(selection.answeringSpendLimitCheck == .stopped(sampleAnthropicSpendLimitReachedError()))
        // The model whose stop stands isn't listed as passed over; the others at their limits are.
        #expect(selection.passedOverAtSpendLimit == [sampleSpendLimitReachedError()])
    }

    @Test func aCoolingPrimaryGivesWayAndStillAnswersWhenNothingElseCan() {
        let rateLimitCooldown = LanguageModelCooldown(reason: .rateLimited, ends: .at(now + 300))
        let selection = selectForTest(
            primary: fallbackTestClaude,
            entries: [fallbackEntry(fallbackTestGemini)],
            cooling: [fallbackTestClaude.id: rateLimitCooldown]
        )
        #expect(selection.answering == fallbackTestGemini)
        #expect(selection.reasonPrimaryWasPassedOver == .rateLimited)
        #expect(selection.passedOver == [
            LanguageModelPassedOver(configuration: fallbackTestClaude, reason: .coolingDown(rateLimitCooldown))
        ])

        let withNothingElseReady = selectForTest(
            primary: fallbackTestClaude,
            entries: [fallbackEntry(fallbackTestGemini)],
            notReady: [fallbackTestGemini.id],
            cooling: [fallbackTestClaude.id: rateLimitCooldown]
        )
        #expect(withNothingElseReady.answering == fallbackTestClaude)
        #expect(!withNothingElseReady.isOnFallback)
        #expect(withNothingElseReady.reasonPrimaryWasPassedOver == nil)
    }

    @Test func aCoolingFallbackIsTriedAfterTheReadyOnes() {
        let outageCooldown = LanguageModelCooldown(reason: .outage(.serverError), ends: .at(now + 300))
        let selection = selectForTest(
            primary: fallbackTestClaude,
            entries: [fallbackEntry(fallbackTestGemini), fallbackEntry(fallbackTestPlan)],
            excluding: [fallbackTestClaude.id],
            cooling: [fallbackTestGemini.id: outageCooldown]
        )
        #expect(selection.answering == fallbackTestPlan)
        #expect(selection.passedOver == [
            LanguageModelPassedOver(configuration: fallbackTestClaude, reason: .alreadyTriedThisTurn),
            LanguageModelPassedOver(configuration: fallbackTestGemini, reason: .coolingDown(outageCooldown))
        ])

        // A cooling model after the one that answers was never going to be asked, so it isn't listed.
        let primaryAnswers = selectForTest(
            primary: fallbackTestClaude,
            entries: [fallbackEntry(fallbackTestGemini)],
            cooling: [fallbackTestGemini.id: outageCooldown]
        )
        #expect(primaryAnswers.answering == fallbackTestClaude)
        #expect(primaryAnswers.passedOver.isEmpty)
    }

    @Test func notReadyAndMissingEntriesArePassedOver() {
        let entryForAModelThatIsGone = LanguageModelFallbackEntry(configurationIdentifier: UUID())
        let selection = selectForTest(
            primary: fallbackTestClaude,
            entries: [entryForAModelThatIsGone, fallbackEntry(fallbackTestGemini), fallbackEntry(fallbackTestPlan)],
            excluding: [fallbackTestClaude.id],
            notReady: [fallbackTestGemini.id]
        )
        #expect(selection.answering == fallbackTestPlan)
        // The missing entry is skipped without a trace; the primary is listed because this turn already tried it.
        #expect(selection.passedOver == [
            LanguageModelPassedOver(configuration: fallbackTestClaude, reason: .alreadyTriedThisTurn),
            LanguageModelPassedOver(configuration: fallbackTestGemini, reason: .notReady)
        ])

        // Unlike a cooling model, a fallback that isn't set up is never the last resort.
        let withNothingElse = selectForTest(
            primary: fallbackTestClaude,
            entries: [entryForAModelThatIsGone, fallbackEntry(fallbackTestGemini)],
            excluding: [fallbackTestClaude.id],
            notReady: [fallbackTestGemini.id]
        )
        #expect(withNothingElse.answering == nil)
    }

    @Test func aSignedOutPlanGivesWayButAModelWithoutAKeyKeepsItsOwnError() {
        let signedOutPlan = selectForTest(
            primary: fallbackTestPlan,
            entries: [fallbackEntry(fallbackTestGemini)],
            notReady: [fallbackTestPlan.id]
        )
        #expect(signedOutPlan.answering == fallbackTestGemini)
        #expect(signedOutPlan.reasonPrimaryWasPassedOver == .notReady)

        // With nothing else ready the plan still answers, so its own error asks the user to sign in.
        let signedOutPlanAlone = selectForTest(
            primary: fallbackTestPlan,
            entries: [fallbackEntry(fallbackTestGemini)],
            notReady: [fallbackTestPlan.id, fallbackTestGemini.id]
        )
        #expect(signedOutPlanAlone.answering == fallbackTestPlan)

        let claudeWithoutAKey = selectForTest(
            primary: fallbackTestClaude,
            entries: [fallbackEntry(fallbackTestGemini)],
            notReady: [fallbackTestClaude.id]
        )
        #expect(claudeWithoutAKey.answering == fallbackTestClaude)
        #expect(claudeWithoutAKey.passedOver.isEmpty)
    }

    @Test func aModelOnThisMacOrTheNetworkFallsBackToTheCloudOnlyWhenAllowed() {
        #expect(fallbackTestLlamaOnThisMac.keepsRequestsOffTheInternet)
        #expect(fallbackTestModelOnTheNetwork.keepsRequestsOffTheInternet)
        #expect(!fallbackTestClaude.keepsRequestsOffTheInternet)

        let skipsTheUntickedCloudModel = selectForTest(
            primary: fallbackTestLlamaOnThisMac,
            entries: [fallbackEntry(fallbackTestClaude), fallbackEntry(fallbackTestModelOnTheNetwork)],
            excluding: [fallbackTestLlamaOnThisMac.id]
        )
        #expect(skipsTheUntickedCloudModel.answering == fallbackTestModelOnTheNetwork)
        #expect(skipsTheUntickedCloudModel.passedOver.contains(
            LanguageModelPassedOver(configuration: fallbackTestClaude, reason: .cloudNotAllowedForPrivateModel)))
        #expect(!skipsTheUntickedCloudModel.cloudFallbacksWereHeldBack)

        let onlyAnUntickedCloudModelLeft = selectForTest(
            primary: fallbackTestLlamaOnThisMac,
            entries: [fallbackEntry(fallbackTestClaude)],
            excluding: [fallbackTestLlamaOnThisMac.id]
        )
        #expect(onlyAnUntickedCloudModelLeft.answering == nil)
        #expect(onlyAnUntickedCloudModelLeft.cloudFallbacksWereHeldBack)

        let tickedCloudModel = selectForTest(
            primary: fallbackTestLlamaOnThisMac,
            entries: [fallbackEntry(fallbackTestClaude, allowsCloud: true)],
            excluding: [fallbackTestLlamaOnThisMac.id]
        )
        #expect(tickedCloudModel.answering == fallbackTestClaude)

        let fromTheNetwork = selectForTest(
            primary: fallbackTestModelOnTheNetwork,
            entries: [fallbackEntry(fallbackTestClaude)],
            excluding: [fallbackTestModelOnTheNetwork.id]
        )
        #expect(fromTheNetwork.answering == nil)
        #expect(fromTheNetwork.cloudFallbacksWereHeldBack)

        // Cloud to this Mac sends nothing further out, so it needs no tick.
        let cloudToThisMac = selectForTest(
            primary: fallbackTestClaude,
            entries: [fallbackEntry(fallbackTestLlamaOnThisMac)],
            excluding: [fallbackTestClaude.id]
        )
        #expect(cloudToThisMac.answering == fallbackTestLlamaOnThisMac)
    }

    @Test func anOllamaCloudModelOnThisMacCountsAsTheCloud() {
        #expect(!fallbackTestOllamaCloudModel.keepsRequestsOffTheInternet)

        // Served from localhost, but Ollama sends it on to its cloud: it needs the tick like any cloud model.
        let privatePrimary = selectForTest(
            primary: fallbackTestLlamaOnThisMac,
            entries: [fallbackEntry(fallbackTestOllamaCloudModel)],
            excluding: [fallbackTestLlamaOnThisMac.id]
        )
        #expect(privatePrimary.answering == nil)
        #expect(privatePrimary.passedOver.contains(
            LanguageModelPassedOver(configuration: fallbackTestOllamaCloudModel, reason: .cloudNotAllowedForPrivateModel)))
        #expect(privatePrimary.cloudFallbacksWereHeldBack)

        // A ":cloud" primary already sends its requests out, so a cloud fallback needs no tick.
        let ollamaCloudPrimary = ProviderConfiguration(
            kind: .openAICompatible,
            displayName: "Ollama",
            baseURL: "http://localhost:11434/v1",
            model: "glm-4.6:cloud",
            supportsVision: false,
            supportsToolCalling: true
        )
        #expect(!ollamaCloudPrimary.keepsRequestsOffTheInternet)
        let fromAnOllamaCloudPrimary = selectForTest(
            primary: ollamaCloudPrimary,
            entries: [fallbackEntry(fallbackTestClaude)],
            excluding: [ollamaCloudPrimary.id]
        )
        #expect(fromAnOllamaCloudPrimary.answering == fallbackTestClaude)
        #expect(!fromAnOllamaCloudPrimary.cloudFallbacksWereHeldBack)
    }

    @Test func backgroundAndScreenWorkUseOnlyFallbacksThatCanDoIt() {
        let backgroundWork = selectForTest(
            primary: fallbackTestClaude,
            entries: [fallbackEntry(fallbackTestLlamaOnThisMac), fallbackEntry(fallbackTestModelOnTheNetwork)],
            requirement: .callsTools,
            excluding: [fallbackTestClaude.id]
        )
        #expect(backgroundWork.answering == fallbackTestModelOnTheNetwork)
        #expect(backgroundWork.passedOver.contains(
            LanguageModelPassedOver(configuration: fallbackTestLlamaOnThisMac, reason: .cannotDoTheWork)))

        let screenWork = selectForTest(
            primary: fallbackTestClaude,
            entries: [fallbackEntry(fallbackTestModelOnTheNetwork), fallbackEntry(fallbackTestGemini)],
            requirement: .actsOnScreen,
            excluding: [fallbackTestClaude.id]
        )
        #expect(screenWork.answering == fallbackTestGemini)
        #expect(screenWork.passedOver.contains(
            LanguageModelPassedOver(configuration: fallbackTestModelOnTheNetwork, reason: .cannotDoTheWork)))

        let primaryThatCannotCallTools = selectForTest(
            primary: fallbackTestLlamaOnThisMac,
            entries: [],
            requirement: .callsTools
        )
        #expect(primaryThatCannotCallTools.answering == fallbackTestLlamaOnThisMac)
    }

    /// The screen agent's pick for an Elf whose own model is `elfPrimaryConfiguration` and whose turn is answered by
    /// `elfTurnConfiguration`, as `ProviderConfigurationStore.screenAgentSelection` makes it, with nothing chosen for
    /// screen work unless `chosenConfiguration` is given.
    private func screenAgentSelectionForTest(
        elfPrimaryConfiguration: ProviderConfiguration,
        elfTurnConfiguration: ProviderConfiguration,
        chosenConfiguration: ProviderConfiguration? = nil,
        entries: [LanguageModelFallbackEntry],
        excluding: Set<UUID> = [],
        cooling: [UUID: LanguageModelCooldown] = [:]
    ) throws -> LanguageModelSelection {
        let screenAgentPrimaryConfiguration = try #require(ScreenAgentSettings.configuration(
            chosenConfiguration: chosenConfiguration,
            isChosenConfigurationReady: chosenConfiguration != nil,
            elfTurnConfiguration: elfTurnConfiguration
        ))
        return selectForTest(
            primary: screenAgentPrimaryConfiguration,
            entries: entries,
            requirement: .actsOnScreen,
            excluding: excluding,
            cooling: cooling,
            privacyOrigin: ScreenAgentSettings.privacyOriginConfiguration(
                screenAgentPrimaryConfiguration: screenAgentPrimaryConfiguration,
                chosenConfiguration: chosenConfiguration,
                elfPrimaryConfiguration: elfPrimaryConfiguration
            )
        )
    }

    @Test func aPrivateElfsScreenWorkNeverMovesToAnUntickedCloudModelThroughItsCloudFallback() throws {
        // The Elf's own model is on this Mac; its turn is answered by Gemini, a cloud fallback the user ticked. Claude
        // is a cloud fallback without the tick: screen work started from Gemini must still be judged as the private
        // model's, so Claude never gets the screenshots.
        let entries = [fallbackEntry(fallbackTestGemini, allowsCloud: true), fallbackEntry(fallbackTestClaude)]
        let geminiCooling = LanguageModelCooldown(reason: .rateLimited, ends: .at(now.addingTimeInterval(300)))

        let whileGeminiCools = try screenAgentSelectionForTest(
            elfPrimaryConfiguration: fallbackTestLlamaOnThisMac,
            elfTurnConfiguration: fallbackTestGemini,
            entries: entries,
            cooling: [fallbackTestGemini.id: geminiCooling]
        )
        #expect(whileGeminiCools.answering == fallbackTestGemini)
        #expect(whileGeminiCools.passedOver.contains(
            LanguageModelPassedOver(configuration: fallbackTestClaude, reason: .cloudNotAllowedForPrivateModel)))

        let afterGeminiFailedInAHandOver = try screenAgentSelectionForTest(
            elfPrimaryConfiguration: fallbackTestLlamaOnThisMac,
            elfTurnConfiguration: fallbackTestGemini,
            entries: entries,
            excluding: [fallbackTestGemini.id]
        )
        #expect(afterGeminiFailedInAHandOver.answering == nil)
        #expect(afterGeminiFailedInAHandOver.passedOver.contains(
            LanguageModelPassedOver(configuration: fallbackTestClaude, reason: .cloudNotAllowedForPrivateModel)))
        #expect(afterGeminiFailedInAHandOver.cloudFallbacksWereHeldBack)
    }

    @Test func aCloudElfsScreenWorkStillMovesToAnUntickedCloudModel() throws {
        let geminiCooling = LanguageModelCooldown(reason: .rateLimited, ends: .at(now.addingTimeInterval(300)))
        let fromACloudElf = try screenAgentSelectionForTest(
            elfPrimaryConfiguration: fallbackTestGemini,
            elfTurnConfiguration: fallbackTestGemini,
            entries: [fallbackEntry(fallbackTestClaude)],
            cooling: [fallbackTestGemini.id: geminiCooling]
        )
        #expect(fromACloudElf.answering == fallbackTestClaude)
        #expect(fromACloudElf.passedOver.contains(
            LanguageModelPassedOver(configuration: fallbackTestGemini, reason: .coolingDown(geminiCooling))))

        // A model on this Mac the user chose for screen work is their own model for that work, whatever the Elf's is.
        let visionModelOnThisMac = ProviderConfiguration(
            kind: .openAICompatible,
            displayName: "Qwen VL",
            baseURL: "http://localhost:11434/v1",
            model: "qwen2.5vl",
            supportsVision: true,
            supportsToolCalling: true
        )
        let fromAChosenModelOnThisMac = try screenAgentSelectionForTest(
            elfPrimaryConfiguration: fallbackTestGemini,
            elfTurnConfiguration: fallbackTestGemini,
            chosenConfiguration: visionModelOnThisMac,
            entries: [fallbackEntry(fallbackTestClaude)],
            excluding: [visionModelOnThisMac.id]
        )
        #expect(fromAChosenModelOnThisMac.answering == nil)
        #expect(fromAChosenModelOnThisMac.passedOver.contains(
            LanguageModelPassedOver(configuration: fallbackTestClaude, reason: .cloudNotAllowedForPrivateModel)))
    }

    @Test func aModelTriedThisTurnIsNotTriedAgain() {
        let entries = [fallbackEntry(fallbackTestGemini), fallbackEntry(fallbackTestPlan)]
        #expect(selectForTest(primary: fallbackTestClaude, entries: entries, excluding: [fallbackTestClaude.id])
            .answering == fallbackTestGemini)
        #expect(selectForTest(primary: fallbackTestClaude, entries: entries, excluding: [fallbackTestClaude.id, fallbackTestGemini.id])
            .answering == fallbackTestPlan)

        let everyModelTried = selectForTest(
            primary: fallbackTestClaude,
            entries: entries,
            excluding: [fallbackTestClaude.id, fallbackTestGemini.id, fallbackTestPlan.id]
        )
        #expect(everyModelTried.answering == nil)
        #expect(!everyModelTried.isOnFallback)
        #expect(everyModelTried.answeringSpendLimitCheck == .allowed)
        #expect(!everyModelTried.cloudFallbacksWereHeldBack)
        #expect(everyModelTried.passedOver.map(\.reason) == [.alreadyTriedThisTurn, .alreadyTriedThisTurn, .alreadyTriedThisTurn])
    }

    @Test func theSameModelTwiceInTheListIsTriedOnce() {
        let entries = [fallbackEntry(fallbackTestClaude), fallbackEntry(fallbackTestGemini), fallbackEntry(fallbackTestGemini)]
        let afterThePrimary = selectForTest(primary: fallbackTestClaude, entries: entries, excluding: [fallbackTestClaude.id])
        #expect(afterThePrimary.answering == fallbackTestGemini)

        let afterBoth = selectForTest(
            primary: fallbackTestClaude,
            entries: entries,
            excluding: [fallbackTestClaude.id, fallbackTestGemini.id]
        )
        #expect(afterBoth.answering == nil)
        #expect(afterBoth.passedOver.map(\.configuration) == [fallbackTestClaude, fallbackTestGemini])
    }

    @Test func anEntryWithoutATickKeepsTheCloudOut() throws {
        let configurationIdentifier = UUID()
        let writtenWithoutATick = #"{"configurationIdentifier":"\#(configurationIdentifier.uuidString)","addedByANewerBuild":1}"#
        let decoded = try JSONDecoder().decode(LanguageModelFallbackEntry.self, from: Data(writtenWithoutATick.utf8))
        #expect(decoded == LanguageModelFallbackEntry(configurationIdentifier: configurationIdentifier))
        #expect(!decoded.answersForModelsOnThisMacOrNetwork)
        #expect(decoded.id == configurationIdentifier)

        let ticked = LanguageModelFallbackEntry(configurationIdentifier: configurationIdentifier, answersForModelsOnThisMacOrNetwork: true)
        #expect(try JSONDecoder().decode(LanguageModelFallbackEntry.self, from: JSONEncoder().encode(ticked)) == ticked)
        #expect(LanguageModelFallbackEntry.maximumCount == 3)
    }

    @Test func aTurnGoesToTheFirstFallbackUnderItsLimitAndTheLastStopStillStands() throws {
        var notifiedModels: [ProviderConfiguration] = []
        let geminiUnderItsLimit = selectForTest(
            primary: fallbackTestClaude,
            entries: [fallbackEntry(fallbackTestGemini)],
            stopped: [fallbackTestClaude.id: sampleAnthropicSpendLimitReachedError()]
        )
        #expect(try SpendLimitRouting.admitTurn(geminiUnderItsLimit, notifyingCheck: { configuration in
            notifiedModels.append(configuration)
            return .allowed
        }) == fallbackTestGemini)
        // Only the model that answers gets the check that may raise a notice (its 80% heads-up).
        #expect(notifiedModels == [fallbackTestGemini])

        // Every model at its limit: the first one's stop is phase 4's, raised by the one notifying check.
        notifiedModels = []
        let everyModelStopped = selectForTest(
            primary: fallbackTestClaude,
            entries: [fallbackEntry(fallbackTestGemini)],
            stopped: [
                fallbackTestClaude.id: sampleAnthropicSpendLimitReachedError(),
                fallbackTestGemini.id: sampleSpendLimitReachedError()
            ]
        )
        let lastStop = stopThrown(admitting: everyModelStopped, notifyingCheck: { configuration in
            notifiedModels.append(configuration)
            return .stopped(sampleAnthropicSpendLimitReachedError())
        })
        #expect(lastStop?.stopReason == sampleAnthropicSpendLimitReachedError().stopReason)
        #expect(notifiedModels == [fallbackTestClaude])
    }

    @Test func aStopNamesTheModelItStopped() throws {
        let everyModelStopped = selectForTest(
            primary: fallbackTestClaude,
            entries: [fallbackEntry(fallbackTestGemini)],
            stopped: [
                fallbackTestClaude.id: sampleAnthropicSpendLimitReachedError(),
                fallbackTestGemini.id: sampleSpendLimitReachedError()
            ]
        )
        let stop = try #require(stopThrown(admitting: everyModelStopped, notifyingCheck: { _ in
            .stopped(sampleAnthropicSpendLimitReachedError())
        }))
        #expect(stop.stopReason == sampleAnthropicSpendLimitReachedError().stopReason)
        #expect(stop.stoppedConfigurationIdentifier == fallbackTestClaude.id)

        // The chain found Gemini under its limit, but a request landed before the turn was admitted: that stop names Gemini.
        let geminiUnderItsLimit = selectForTest(
            primary: fallbackTestClaude,
            entries: [fallbackEntry(fallbackTestGemini)],
            stopped: [fallbackTestClaude.id: sampleAnthropicSpendLimitReachedError()]
        )
        let lateStop = try #require(stopThrown(admitting: geminiUnderItsLimit, notifyingCheck: { _ in
            .stopped(sampleSpendLimitReachedError())
        }))
        #expect(lateStop.stopReason == sampleSpendLimitReachedError().stopReason)
        #expect(lateStop.stoppedConfigurationIdentifier == fallbackTestGemini.id)
    }

    @Test func aTurnWithNoModelLeftAsksForOne() {
        let everyModelTried = selectForTest(primary: fallbackTestClaude, entries: [], excluding: [fallbackTestClaude.id])
        var notifiedModels: [ProviderConfiguration] = []
        do {
            _ = try SpendLimitRouting.admitTurn(everyModelTried, notifyingCheck: { configuration in
                notifiedModels.append(configuration)
                return .allowed
            })
            Issue.record("A turn with no model left was admitted")
        } catch LanguageModelProviderError.missingConfiguration(let detail) {
            #expect(detail == "add a model in Settings, under Models")
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(notifiedModels.isEmpty)
    }
}
