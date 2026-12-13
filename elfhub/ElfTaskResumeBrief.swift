//
//  ElfTaskResumeBrief.swift
//  elfhub
//
//  What a background task is told, when it resumes, about what its earlier
//  runs did (read from its journal): one line per tool or outside effect, and
//  a warning when the last run was cut off right after an effect.
//

import Foundation

nonisolated enum ElfTaskResumeBrief {
    /// The newest this many lines are listed in full; older ones are counted.
    static let maximumLinesListed = 60

    /// Nil when the journal shows no earlier run. The lines quote tool output,
    /// so they're fenced; the cut-off sentence is elfhub's own and stays outside.
    static func make(from entries: [ElfTaskJournalEntry]) -> String? {
        var currentRunNumber: Int?
        var stepLines: [String] = []
        for journalEntry in entries {
            switch journalEntry.event {
            case .runStarted(let runNumber):
                currentRunNumber = runNumber
            case .toolFinished(let toolName, let succeeded, let summary):
                guard let currentRunNumber else { continue }
                stepLines.append("run \(currentRunNumber): \(toolName) — \(succeeded ? "ok" : "failed"): \(summary)")
            case .outsideEffect(let kind, let summary):
                guard let currentRunNumber else { continue }
                stepLines.append("run \(currentRunNumber): \(kindDescription(kind)) — \(summary)")
            default:
                continue
            }
        }
        guard currentRunNumber != nil else { return nil }

        var briefLines = ["Earlier runs:"]
        let olderLineCount = max(0, stepLines.count - maximumLinesListed)
        if olderLineCount > 0 {
            briefLines.append("… \(olderLineCount) earlier steps")
        }
        briefLines.append(contentsOf: stepLines.suffix(maximumLinesListed))
        var brief = UntrustedContentFence.fenced(
            briefLines.joined(separator: "\n"),
            describedAs: "what your earlier runs of this task did"
        )
        if let cutOffEffectEntry = ElfTaskJournal.lastRunWasCutOffAfterAnEffect(entries: entries),
           case .outsideEffect(_, let effectSummary) = cutOffEffectEntry.event {
            brief += "\n\nYour last run stopped unexpectedly after: \(effectSummary). Check whether that happened before doing it again."
        }
        return brief
    }

    private static func kindDescription(_ kind: ElfTaskEffectKind) -> String {
        switch kind {
        case .kitCommand: return "kit command"
        case .screenWork: return "screen work"
        case .fileChange: return "file change"
        }
    }
}
