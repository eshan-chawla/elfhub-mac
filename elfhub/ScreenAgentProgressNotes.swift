//
//  ScreenAgentProgressNotes.swift
//  elfhub
//
//  The screen agent's progress notes: short lines Claude writes between
//  tool calls about what it's doing (thinking `display: "updates"`). They
//  show in the status pill and under the live run in chat, and are spoken
//  at most every 45 seconds, only with "Speak updates while acting" on.
//  They live in memory only: never in the saved chat, the run trace or the
//  action log, and never sent back to a model other than as the thinking
//  blocks they came in, unchanged.
//

import Foundation

enum ScreenAgentProgressNoteSpeaker {
    static let minimumSecondsBetweenSpokenNotes: TimeInterval = 45

    static func shouldSpeak(lastSpokenAt: Date?, now: Date, speaksUpdatesWhileActing: Bool) -> Bool {
        guard speaksUpdatesWhileActing else { return false }
        guard let lastSpokenAt else { return true }
        return now.timeIntervalSince(lastSpokenAt) >= minimumSecondsBetweenSpokenNotes
    }
}

enum ScreenAgentProgressNoteText {
    static let maximumPillCharacters = 90

    /// One line, cut for the pill and the chat: no line breaks, no
    /// invisible formatting characters.
    static func shortLine(_ noteText: String) -> String {
        let oneLine = noteText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let visibleLine = String(String.UnicodeScalarView(oneLine.unicodeScalars.filter { $0.properties.generalCategory != .format }))
        guard visibleLine.count > maximumPillCharacters else { return visibleLine }
        return String(visibleLine.prefix(maximumPillCharacters - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
