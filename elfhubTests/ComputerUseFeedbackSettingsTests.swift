//
//  ComputerUseFeedbackSettingsTests.swift
//  elfhubTests
//
//  The two "quiet screen work" switches default to on and each reads its own key.
//

import Foundation
import Testing
@testable import elfhub

/// Keeps its values in memory, so nothing reaches the preferences daemon:
/// a suite that was ever written leaves an empty file in
/// ~/Library/Preferences even after `removePersistentDomain`.
private final class InMemoryUserDefaults: UserDefaults, @unchecked Sendable {
    private var storedValues: [String: Any] = [:]

    override func object(forKey defaultName: String) -> Any? {
        storedValues[defaultName]
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        storedValues[defaultName] = value
    }

    override func set(_ value: Bool, forKey defaultName: String) {
        storedValues[defaultName] = value
    }
}

struct ComputerUseFeedbackSettingsTests {

    /// Each test also removes its suite when done (`removePersistentDomain`).
    private func makeThrowawayUserDefaults() throws -> (userDefaults: UserDefaults, suiteName: String) {
        let suiteName = "ComputerUseFeedbackSettingsTests-\(UUID().uuidString)"
        let userDefaults: UserDefaults = try #require(InMemoryUserDefaults(suiteName: suiteName))
        return (userDefaults, suiteName)
    }

    @Test func bothAreOnByDefault() throws {
        let (userDefaults, suiteName) = try makeThrowawayUserDefaults()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        #expect(ComputerUseFeedbackSettings.speaksUpdatesWhileActing(userDefaults: userDefaults))
        #expect(ComputerUseFeedbackSettings.showsMarksWhileActing(userDefaults: userDefaults))
    }

    @Test func eachReadsItsOwnKey() throws {
        let (userDefaults, suiteName) = try makeThrowawayUserDefaults()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        userDefaults.set(false, forKey: ComputerUseFeedbackSettings.speaksUpdatesWhileActingKey)
        #expect(!ComputerUseFeedbackSettings.speaksUpdatesWhileActing(userDefaults: userDefaults))
        #expect(ComputerUseFeedbackSettings.showsMarksWhileActing(userDefaults: userDefaults))

        userDefaults.set(true, forKey: ComputerUseFeedbackSettings.speaksUpdatesWhileActingKey)
        userDefaults.set(false, forKey: ComputerUseFeedbackSettings.showsMarksWhileActingKey)
        #expect(ComputerUseFeedbackSettings.speaksUpdatesWhileActing(userDefaults: userDefaults))
        #expect(!ComputerUseFeedbackSettings.showsMarksWhileActing(userDefaults: userDefaults))
    }
}
