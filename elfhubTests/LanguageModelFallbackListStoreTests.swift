//
//  LanguageModelFallbackListStoreTests.swift
//  elfhubTests
//
//  The fallback list behind Settings › Models › "If it can't answer, use…": today's ChatGPT-plan fallback becomes its
//  first entry once, entry 1 is mirrored for an older build, at most three models each listed once, moving entries,
//  dropping a deleted model, the old plan pause forgotten at launch, lenient reading, a list this build can't read never
//  written over, the model store's view of the list, and the rows' wording.
//

import Combine
import Foundation
import Testing
@testable import elfhub

@MainActor
struct LanguageModelFallbackListStoreTests {

    private let firstModelIdentifier = UUID()
    private let secondModelIdentifier = UUID()
    private let thirdModelIdentifier = UUID()
    private let fourthModelIdentifier = UUID()

    /// A suite of its own for each test, never `UserDefaults.standard`; the test removes it when it ends.
    private func makeThrowawayUserDefaults() throws -> (userDefaults: UserDefaults, suiteName: String) {
        let suiteName = "elfhub-tests-\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        return (userDefaults, suiteName)
    }

    private func legacyFallbackIdentifier(in userDefaults: UserDefaults) -> String? {
        userDefaults.string(forKey: LanguageModelFallbackListStore.legacyChatGPTPlanFallbackKey)
    }

    // MARK: - Migration and the older build's key

    @Test func theChatGPTPlansFallbackBecomesTheFirstEntry() throws {
        let (userDefaults, suiteName) = try makeThrowawayUserDefaults()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        userDefaults.set(firstModelIdentifier.uuidString, forKey: LanguageModelFallbackListStore.legacyChatGPTPlanFallbackKey)

        let fallbackListStore = LanguageModelFallbackListStore(userDefaults: userDefaults)

        #expect(fallbackListStore.entries == [LanguageModelFallbackEntry(configurationIdentifier: firstModelIdentifier)])
        #expect(fallbackListStore.entries.first?.answersForModelsOnThisMacOrNetwork == false)
        #expect(userDefaults.data(forKey: LanguageModelFallbackListStore.listKey) != nil)
    }

    @Test func migrationRunsOnceAndAnEmptiedListStaysEmpty() throws {
        let (userDefaults, suiteName) = try makeThrowawayUserDefaults()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        userDefaults.set(firstModelIdentifier.uuidString, forKey: LanguageModelFallbackListStore.legacyChatGPTPlanFallbackKey)

        let migratedFallbackListStore = LanguageModelFallbackListStore(userDefaults: userDefaults)
        migratedFallbackListStore.remove(configurationIdentifier: firstModelIdentifier)
        #expect(migratedFallbackListStore.entries == [])

        // Even when an older build sets its plan fallback again, the list the user emptied is what counts.
        userDefaults.set(secondModelIdentifier.uuidString, forKey: LanguageModelFallbackListStore.legacyChatGPTPlanFallbackKey)
        let relaunchedFallbackListStore = LanguageModelFallbackListStore(userDefaults: userDefaults)
        #expect(relaunchedFallbackListStore.entries == [])
    }

    @Test func theFirstEntryIsMirroredForAnOlderBuild() throws {
        let (userDefaults, suiteName) = try makeThrowawayUserDefaults()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let fallbackListStore = LanguageModelFallbackListStore(userDefaults: userDefaults)

        fallbackListStore.add(configurationIdentifier: firstModelIdentifier)
        fallbackListStore.add(configurationIdentifier: secondModelIdentifier)
        #expect(legacyFallbackIdentifier(in: userDefaults) == firstModelIdentifier.uuidString)

        fallbackListStore.remove(configurationIdentifier: firstModelIdentifier)
        #expect(legacyFallbackIdentifier(in: userDefaults) == secondModelIdentifier.uuidString)

        fallbackListStore.remove(configurationIdentifier: secondModelIdentifier)
        #expect(legacyFallbackIdentifier(in: userDefaults) == nil)
    }

    // MARK: - Editing the list

    @Test func theListHoldsAtMostThreeAndEachModelOnce() throws {
        let (userDefaults, suiteName) = try makeThrowawayUserDefaults()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let fallbackListStore = LanguageModelFallbackListStore(userDefaults: userDefaults)

        for modelIdentifier in [firstModelIdentifier, secondModelIdentifier, thirdModelIdentifier, fourthModelIdentifier] {
            fallbackListStore.add(configurationIdentifier: modelIdentifier)
        }
        let threeListedIdentifiers = [firstModelIdentifier, secondModelIdentifier, thirdModelIdentifier]
        #expect(fallbackListStore.entries.map(\.configurationIdentifier) == threeListedIdentifiers)

        fallbackListStore.remove(configurationIdentifier: thirdModelIdentifier)
        fallbackListStore.add(configurationIdentifier: firstModelIdentifier)
        #expect(fallbackListStore.entries.map(\.configurationIdentifier) == [firstModelIdentifier, secondModelIdentifier])
    }

    @Test func entriesMoveUpAndDownWithinTheList() throws {
        let (userDefaults, suiteName) = try makeThrowawayUserDefaults()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let fallbackListStore = LanguageModelFallbackListStore(userDefaults: userDefaults)
        for modelIdentifier in [firstModelIdentifier, secondModelIdentifier, thirdModelIdentifier] {
            fallbackListStore.add(configurationIdentifier: modelIdentifier)
        }

        fallbackListStore.move(configurationIdentifier: secondModelIdentifier, by: -1)
        #expect(fallbackListStore.entries.map(\.configurationIdentifier) == [secondModelIdentifier, firstModelIdentifier, thirdModelIdentifier])

        fallbackListStore.move(configurationIdentifier: secondModelIdentifier, by: -1)
        #expect(fallbackListStore.entries.map(\.configurationIdentifier) == [secondModelIdentifier, firstModelIdentifier, thirdModelIdentifier])

        fallbackListStore.move(configurationIdentifier: thirdModelIdentifier, by: 1)
        #expect(fallbackListStore.entries.map(\.configurationIdentifier) == [secondModelIdentifier, firstModelIdentifier, thirdModelIdentifier])

        // The new first entry is what an older build sees.
        #expect(legacyFallbackIdentifier(in: userDefaults) == secondModelIdentifier.uuidString)
    }

    @Test func theCloudTickIsKeptPerEntry() throws {
        let (userDefaults, suiteName) = try makeThrowawayUserDefaults()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let fallbackListStore = LanguageModelFallbackListStore(userDefaults: userDefaults)
        fallbackListStore.add(configurationIdentifier: firstModelIdentifier)
        fallbackListStore.add(configurationIdentifier: secondModelIdentifier)

        fallbackListStore.setAnswersForModelsOnThisMacOrNetwork(true, configurationIdentifier: secondModelIdentifier)

        let relaunchedFallbackListStore = LanguageModelFallbackListStore(userDefaults: userDefaults)
        #expect(relaunchedFallbackListStore.entries == [
            LanguageModelFallbackEntry(configurationIdentifier: firstModelIdentifier, answersForModelsOnThisMacOrNetwork: false),
            LanguageModelFallbackEntry(configurationIdentifier: secondModelIdentifier, answersForModelsOnThisMacOrNetwork: true),
        ])
    }

    @Test func anEntryWhoseModelWasDeletedIsDropped() throws {
        let (userDefaults, suiteName) = try makeThrowawayUserDefaults()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let fallbackListStore = LanguageModelFallbackListStore(userDefaults: userDefaults)
        for modelIdentifier in [firstModelIdentifier, secondModelIdentifier, thirdModelIdentifier] {
            fallbackListStore.add(configurationIdentifier: modelIdentifier)
        }

        fallbackListStore.dropEntries(notIn: [firstModelIdentifier, thirdModelIdentifier])

        #expect(fallbackListStore.entries.map(\.configurationIdentifier) == [firstModelIdentifier, thirdModelIdentifier])
        #expect(LanguageModelFallbackListStore(userDefaults: userDefaults).entries.map(\.configurationIdentifier)
            == [firstModelIdentifier, thirdModelIdentifier])
    }

    // MARK: - Reading what is stored

    @Test func theOldPlanPauseIsForgottenAtLaunch() throws {
        let (userDefaults, suiteName) = try makeThrowawayUserDefaults()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        userDefaults.set(Date(), forKey: "chatGPTPlanUnavailableSince")
        userDefaults.set("usageLimitReached", forKey: "chatGPTPlanUnavailableReason")
        #expect(LanguageModelFallbackListStore.legacyChatGPTPlanPauseKeys == ["chatGPTPlanUnavailableSince", "chatGPTPlanUnavailableReason"])

        _ = LanguageModelFallbackListStore(userDefaults: userDefaults)

        for legacyPauseKey in LanguageModelFallbackListStore.legacyChatGPTPlanPauseKeys {
            #expect(userDefaults.object(forKey: legacyPauseKey) == nil)
        }
    }

    @Test func anEntryWithoutTheTickReadsAsNotAllowed() throws {
        let (userDefaults, suiteName) = try makeThrowawayUserDefaults()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        // A newer build's extra key is ignored; an element with no model identifier is skipped.
        let storedList = #"[{"configurationIdentifier":"\#(firstModelIdentifier.uuidString)","futureField":1},{"futureField":2}]"#
        userDefaults.set(Data(storedList.utf8), forKey: LanguageModelFallbackListStore.listKey)

        let fallbackListStore = LanguageModelFallbackListStore(userDefaults: userDefaults)

        #expect(fallbackListStore.entries == [
            LanguageModelFallbackEntry(configurationIdentifier: firstModelIdentifier, answersForModelsOnThisMacOrNetwork: false),
        ])
    }

    @Test func aListThisBuildCantReadIsNeverWrittenOver() throws {
        let (userDefaults, suiteName) = try makeThrowawayUserDefaults()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let unreadableList = Data("{}".utf8)
        userDefaults.set(unreadableList, forKey: LanguageModelFallbackListStore.listKey)

        let fallbackListStore = LanguageModelFallbackListStore(userDefaults: userDefaults)
        fallbackListStore.dropEntries(notIn: [])
        fallbackListStore.move(configurationIdentifier: firstModelIdentifier, by: 1)

        #expect(fallbackListStore.entries == [])
        #expect(userDefaults.data(forKey: LanguageModelFallbackListStore.listKey) == unreadableList)
    }

    // MARK: - The model store's view of the list

    @Test func theModelStoreOffersOnlyUnlistedModelsAndForgetsADeletedOne() throws {
        let (userDefaults, suiteName) = try makeThrowawayUserDefaults()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let fallbackListStore = LanguageModelFallbackListStore(userDefaults: userDefaults)
        // A model that no longer exists is dropped when the model store loads.
        fallbackListStore.add(configurationIdentifier: UUID())
        let spendLimitFixture = makeSpendLimitTestGate(today: Date())
        defer { spendLimitFixture.cleanUp() }
        let providerConfigurationStore = ProviderConfigurationStore(
            fallbackListStore: fallbackListStore,
            spendLimitGate: spendLimitFixture.gate
        )
        #expect(providerConfigurationStore.fallbackEntries == [])

        let planModel = ProviderConfiguration.chatGPTPlan(model: "gpt-list-test-\(UUID().uuidString.prefix(6))")
        let geminiModel = ProviderConfiguration(
            kind: .gemini,
            displayName: "Gemini",
            baseURL: "https://generativelanguage.googleapis.com",
            model: "gemini-list-test-\(UUID().uuidString.prefix(6))",
            supportsVision: true
        )
        providerConfigurationStore.upsert(planModel)
        providerConfigurationStore.upsert(geminiModel)
        defer {
            providerConfigurationStore.delete(id: planModel.id)
            providerConfigurationStore.delete(id: geminiModel.id)
        }

        var changeCount = 0
        let changeSubscription = providerConfigurationStore.objectWillChange.sink { _ in changeCount += 1 }
        defer { changeSubscription.cancel() }
        fallbackListStore.add(configurationIdentifier: planModel.id)
        fallbackListStore.add(configurationIdentifier: geminiModel.id)
        #expect(changeCount >= 2, "views watching the model store see the list change")

        #expect(providerConfigurationStore.fallbackEntries.map(\.configurationIdentifier) == [planModel.id, geminiModel.id])
        #expect(!providerConfigurationStore.fallbackEntryChoices.contains { $0.id == planModel.id || $0.id == geminiModel.id })
        // Every pick goes through the list: Gemini answers for the plan, or is passed over when it has no key.
        func chainConsidersGemini() -> Bool {
            let selection = providerConfigurationStore.selection(primary: planModel, requirement: .answersTurn)
            return selection.answering?.id == geminiModel.id || selection.passedOver.contains { $0.configuration.id == geminiModel.id }
        }
        #expect(chainConsidersGemini())

        // A model saved again, or removed, is tried afresh: its cooldown ends.
        providerConfigurationStore.recordModelFailure(LanguageModelProviderError.httpError(statusCode: 401, body: ""), of: geminiModel)
        #expect(providerConfigurationStore.activeCooldown(for: geminiModel)?.reason == .keyRejected)
        providerConfigurationStore.upsert(geminiModel)
        #expect(providerConfigurationStore.activeCooldown(for: geminiModel) == nil)
        providerConfigurationStore.recordModelFailure(LanguageModelProviderError.httpError(statusCode: 401, body: ""), of: geminiModel)

        providerConfigurationStore.delete(id: geminiModel.id)
        #expect(providerConfigurationStore.activeCooldown(for: geminiModel) == nil)
        #expect(providerConfigurationStore.fallbackEntries.map(\.configurationIdentifier) == [planModel.id])
        #expect(!chainConsidersGemini())
        #expect(!providerConfigurationStore.fallbackEntryChoices.contains { $0.id == geminiModel.id })
    }

    // MARK: - Rows

    @Test func rowsSayWhatEachFallbackCanDo() {
        #expect(LanguageModelFallbackListRows.detail(for: fallbackTestLlamaOnThisMac, isReady: true) == "llama3.2 · text only")
        #expect(LanguageModelFallbackListRows.detail(for: fallbackTestGemini, isReady: false) == "gemini-test · sees screen · needs key")
        #expect(LanguageModelFallbackListRows.detail(for: fallbackTestPlan, isReady: false) == "gpt-test · sees screen · needs sign-in")
        #expect(SettingsTextScanner.wordCount(of: LanguageModelFallbackListRows.detail(for: fallbackTestGemini, isReady: false)) <= 14)
        #expect(LanguageModelFallbackListRows.showsCloudToggle(
            for: fallbackTestClaude,
            configurations: [fallbackTestClaude, fallbackTestLlamaOnThisMac]
        ))
        #expect(!LanguageModelFallbackListRows.showsCloudToggle(
            for: fallbackTestClaude,
            configurations: [fallbackTestClaude, fallbackTestGemini]
        ))
        #expect(!LanguageModelFallbackListRows.showsCloudToggle(
            for: fallbackTestModelOnTheNetwork,
            configurations: [fallbackTestLlamaOnThisMac]
        ))
        // Ollama sends a "-cloud" model's requests to its cloud, so it is a cloud fallback that needs the tick.
        #expect(LanguageModelFallbackListRows.showsCloudToggle(
            for: fallbackTestOllamaCloudModel,
            configurations: [fallbackTestLlamaOnThisMac]
        ))
    }

    @Test func theAddMenuSaysWhyItCantAddAnother() {
        #expect(LanguageModelFallbackListRows.canAddAnother(listedFallbackCount: 2, addableModelCount: 1))
        #expect(LanguageModelFallbackListRows.addMenuHelp(listedFallbackCount: 2, addableModelCount: 1)
            == "Adds a model to try when the one answering can't")

        #expect(!LanguageModelFallbackListRows.canAddAnother(listedFallbackCount: 3, addableModelCount: 2))
        #expect(LanguageModelFallbackListRows.addMenuHelp(listedFallbackCount: 3, addableModelCount: 2) == "Up to 3 fallbacks")
        #expect(LanguageModelFallbackListRows.addMenuHelp(listedFallbackCount: 3, addableModelCount: 0) == "Up to 3 fallbacks")

        #expect(!LanguageModelFallbackListRows.canAddAnother(listedFallbackCount: 1, addableModelCount: 0))
        #expect(LanguageModelFallbackListRows.addMenuHelp(listedFallbackCount: 1, addableModelCount: 0) == "Set up another model first")
    }
}
