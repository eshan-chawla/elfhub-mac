//
//  ComputerUseFeedbackSettingsTests.swift
//  elfhubTests
//
//  The two "quiet screen work" switches default to on and each reads its own key.
//

import Foundation
import Testing
@testable import elfhub

struct ComputerUseFeedbackSettingsTests {

    private func makeThrowawayUserDefaults() throws -> UserDefaults {
        let suiteName = "ComputerUseFeedbackSettingsTests-\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        userDefaults.removePersistentDomain(forName: suiteName)
        return userDefaults
    }

    @Test func bothAreOnByDefault() throws {
        let userDefaults = try makeThrowawayUserDefaults()
        #expect(ComputerUseFeedbackSettings.speaksUpdatesWhileActing(userDefaults: userDefaults))
        #expect(ComputerUseFeedbackSettings.showsMarksWhileActing(userDefaults: userDefaults))
    }

    @Test func eachReadsItsOwnKey() throws {
        let userDefaults = try makeThrowawayUserDefaults()
        userDefaults.set(false, forKey: ComputerUseFeedbackSettings.speaksUpdatesWhileActingKey)
        #expect(!ComputerUseFeedbackSettings.speaksUpdatesWhileActing(userDefaults: userDefaults))
        #expect(ComputerUseFeedbackSettings.showsMarksWhileActing(userDefaults: userDefaults))

        userDefaults.set(true, forKey: ComputerUseFeedbackSettings.speaksUpdatesWhileActingKey)
        userDefaults.set(false, forKey: ComputerUseFeedbackSettings.showsMarksWhileActingKey)
        #expect(ComputerUseFeedbackSettings.speaksUpdatesWhileActing(userDefaults: userDefaults))
        #expect(!ComputerUseFeedbackSettings.showsMarksWhileActing(userDefaults: userDefaults))
    }
}
