//
//  ScreenAgentEffortPolicy.swift
//  elfhub
//
//  How hard the screen agent thinks for one sub-task, chosen once when the
//  hand-over starts (it opens with a new user turn) and never changed
//  mid-run: high for a sub-task that sends, deletes, pays, submits or the
//  like, or one long enough to need planning; medium otherwise. The
//  request's top-level effort stays medium for every sub-task, so the
//  cached system prompt and tools still match; the change goes in an
//  effort message right after the first user turn (Claude's "Per-message
//  effort"), which other providers and models never see.
//

import Foundation

enum ScreenAgentEffortPolicy {
    /// The effort every screen-agent request names at the top level.
    static let topLevelEffort = LanguageModelReasoningEffort.medium
    /// A task this long (or with several parts) needs planning.
    static let longTaskCharacterCount = 200
    static let manyPartsCount = 3

    static func effort(for subtask: ScreenAgentSubtask) -> LanguageModelReasoningEffort {
        let wording = subtask.task + "\n" + subtask.doneWhen
        let namesAConsequentialEffect = ConsentPolicy.targetTitleKeywordsByEffect
            .filter { $0.key != .closeOrQuit }
            .values
            .joined()
            .contains { keyword in
                // Any form of the word ("submitted", "deleting"), even said
                // with a "don't": thinking harder there costs only time.
                let keywordPattern = #"\b"# + NSRegularExpression.escapedPattern(for: keyword)
                return wording.range(of: keywordPattern, options: [.regularExpression, .caseInsensitive]) != nil
            }
        if namesAConsequentialEffect { return .high }
        if subtask.task.count > longTaskCharacterCount { return .high }
        if partCount(of: subtask.task) >= manyPartsCount { return .high }
        return .medium
    }

    /// The sub-task's first messages: the first user message, then an
    /// effort message when its effort isn't the top-level one.
    static func openingMessages(firstUserMessage: LanguageModelMessage, subtaskEffort: LanguageModelReasoningEffort) -> [LanguageModelMessage] {
        guard subtaskEffort != topLevelEffort else { return [firstUserMessage] }
        return [firstUserMessage, .effortChange(subtaskEffort)]
    }

    /// Steps written out: "then", "and then", numbered lines, semicolons.
    private static func partCount(of taskText: String) -> Int {
        let lowercasedTask = taskText.lowercased()
        let thenCount = lowercasedTask.components(separatedBy: " then ").count - 1
        let semicolonCount = lowercasedTask.components(separatedBy: ";").count - 1
        let numberedLineCount = lowercasedTask.components(separatedBy: "\n").filter { line in
            line.trimmingCharacters(in: .whitespaces).range(of: #"^\d+[.)]"#, options: .regularExpression) != nil
        }.count
        return 1 + thenCount + semicolonCount + max(0, numberedLineCount - 1)
    }
}
