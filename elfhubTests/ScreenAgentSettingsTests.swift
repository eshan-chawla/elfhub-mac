//
//  ScreenAgentSettingsTests.swift
//  elfhubTests
//
//  Which model the screen agent uses: the one the user chose when it's ready
//  and can see images and call tools, else the Elf's own model when that can,
//  else none. Plus the remembered choice.
//

import Foundation
import Testing
@testable import elfhub

struct ScreenAgentSettingsTests {

    private func makeConfiguration(name: String, supportsVision: Bool = true, supportsToolCalling: Bool = true) -> ProviderConfiguration {
        ProviderConfiguration(
            kind: .anthropic,
            displayName: name,
            baseURL: "https://api.anthropic.com",
            model: name,
            supportsVision: supportsVision,
            supportsToolCalling: supportsToolCalling
        )
    }

    @Test func withNothingChosenTheElfsModelActs() {
        let elfTurnConfiguration = makeConfiguration(name: "elf-model")
        let screenAgentConfiguration = ScreenAgentSettings.configuration(
            chosenConfiguration: nil,
            isChosenConfigurationReady: false,
            elfTurnConfiguration: elfTurnConfiguration
        )
        #expect(screenAgentConfiguration == elfTurnConfiguration)
    }

    @Test func aChosenModelThatIsReadyIsUsed() {
        let chosenConfiguration = makeConfiguration(name: "cheap-model")
        let screenAgentConfiguration = ScreenAgentSettings.configuration(
            chosenConfiguration: chosenConfiguration,
            isChosenConfigurationReady: true,
            elfTurnConfiguration: makeConfiguration(name: "elf-model")
        )
        #expect(screenAgentConfiguration == chosenConfiguration)
    }

    @Test func aChosenModelThatIsNotReadyFallsBackToTheElfs() {
        let elfTurnConfiguration = makeConfiguration(name: "elf-model")
        let screenAgentConfiguration = ScreenAgentSettings.configuration(
            chosenConfiguration: makeConfiguration(name: "cheap-model"),
            isChosenConfigurationReady: false,
            elfTurnConfiguration: elfTurnConfiguration
        )
        #expect(screenAgentConfiguration == elfTurnConfiguration)
    }

    @Test func aChosenModelThatCannotActIsIgnored() {
        let elfTurnConfiguration = makeConfiguration(name: "elf-model")
        let screenAgentConfiguration = ScreenAgentSettings.configuration(
            chosenConfiguration: makeConfiguration(name: "no-tools", supportsToolCalling: false),
            isChosenConfigurationReady: true,
            elfTurnConfiguration: elfTurnConfiguration
        )
        #expect(screenAgentConfiguration == elfTurnConfiguration)
    }

    @Test func noModelThatCanActMeansNoScreenAgent() {
        let screenAgentConfiguration = ScreenAgentSettings.configuration(
            chosenConfiguration: nil,
            isChosenConfigurationReady: false,
            elfTurnConfiguration: makeConfiguration(name: "text-only", supportsVision: false)
        )
        #expect(screenAgentConfiguration == nil)
    }

    @Test func settingsSayWhenActingIsUnavailable() {
        let ableModel = makeConfiguration(name: "able-model")
        let noTools = makeConfiguration(name: "no-tools", supportsToolCalling: false)
        let textOnly = makeConfiguration(name: "text-only", supportsVision: false)

        // The hand-over is a tool: without tool calling nothing chosen here helps.
        #expect(ScreenAgentSettings.settingsDetail(mainConfiguration: noTools, chosenConfiguration: ableModel, modelsThatCanAct: [ableModel])
                == "Your main model can't call tools, so Elfs can point but not hand work to the screen agent. Pick a model that can call tools in Settings › Models.")
        #expect(ScreenAgentSettings.settingsDetail(mainConfiguration: textOnly, chosenConfiguration: nil, modelsThatCanAct: [])
                == ScreenAgentSettings.noModelCanActDetail)
        #expect(ScreenAgentSettings.settingsDetail(mainConfiguration: textOnly, chosenConfiguration: nil, modelsThatCanAct: [ableModel])
                == "Your main model can't act on the screen. Pick a model here for screen work.")
        #expect(ScreenAgentSettings.settingsDetail(mainConfiguration: textOnly, chosenConfiguration: ableModel, modelsThatCanAct: [ableModel])
                == ScreenAgentSettings.screenAgentExplanationDetail)
        #expect(ScreenAgentSettings.settingsDetail(mainConfiguration: ableModel, chosenConfiguration: nil, modelsThatCanAct: [ableModel])
                == ScreenAgentSettings.screenAgentExplanationDetail)
    }

    @Test func theChoiceIsRemembered() throws {
        let suiteName = "ScreenAgentSettingsTests-\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        #expect(ScreenAgentSettings.chosenConfigurationIdentifier(userDefaults: userDefaults) == nil)
        let chosenConfigurationIdentifier = UUID()
        ScreenAgentSettings.setChosenConfigurationIdentifier(chosenConfigurationIdentifier, userDefaults: userDefaults)
        #expect(ScreenAgentSettings.chosenConfigurationIdentifier(userDefaults: userDefaults) == chosenConfigurationIdentifier)
        ScreenAgentSettings.setChosenConfigurationIdentifier(nil, userDefaults: userDefaults)
        #expect(ScreenAgentSettings.chosenConfigurationIdentifier(userDefaults: userDefaults) == nil)
    }
}
