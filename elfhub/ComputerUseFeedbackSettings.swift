//
//  ComputerUseFeedbackSettings.swift
//  elfhub
//
//  The two switches in Settings › Tools and capabilities › Acting on your
//  screen that make screen work quieter: whether the Elf speaks updates
//  while it works, and whether the pointer and marks are drawn while it
//  works. Both are on by default, which is how screen work behaved before
//  the switches existed.
//

import Foundation

nonisolated enum ComputerUseFeedbackSettings {
    static let speaksUpdatesWhileActingKey = "speaksUpdatesWhileActing"
    static let showsMarksWhileActingKey = "showsMarksWhileActing"

    static func speaksUpdatesWhileActing(userDefaults: UserDefaults = .standard) -> Bool {
        userDefaults.object(forKey: speaksUpdatesWhileActingKey) as? Bool ?? true
    }

    static func showsMarksWhileActing(userDefaults: UserDefaults = .standard) -> Bool {
        userDefaults.object(forKey: showsMarksWhileActingKey) as? Bool ?? true
    }
}
