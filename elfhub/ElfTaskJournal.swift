//
//  ElfTaskJournal.swift
//  elfhub
//
//  An append-only record of what each run of a background task did, kept
//  in .elfhub/tasks/<id>.events.jsonl beside the task (never exported).
//  Summaries are redacted and cut; typed text is never kept, only its length.
//

import Foundation

/// What a run changed outside elfhub's own folders.
nonisolated enum ElfTaskEffectKind: String, Codable, Equatable, Sendable {
    case kitCommand
    case screenWork
    case fileChange
}

nonisolated enum ElfTaskRunEndReason: Codable, Equatable, Sendable {
    case finished
    case askedAQuestion
    case outOfBudget
    case stopped
    case failed(String)
    case interrupted
}

nonisolated enum ElfTaskJournalEvent: Codable, Equatable, Sendable {
    case runStarted(runNumber: Int)
    case toolFinished(toolName: String, succeeded: Bool, summary: String)
    case outsideEffect(kind: ElfTaskEffectKind, summary: String)
    case questionAsked(question: String)
    case answerReceived
    case screenGranted
    case usage(inputTokens: Int, outputTokens: Int, estimatedCostInUSD: Double?)
    case runEnded(reason: ElfTaskRunEndReason)
}

nonisolated struct ElfTaskJournalEntry: Codable, Equatable, Sendable {
    let date: Date
    let event: ElfTaskJournalEvent
}

nonisolated struct ElfTaskJournal {
    static let maximumSummaryLength = 200

    let store: ElfTaskStore
    let taskIdentifier: UUID

    init(store: ElfTaskStore, taskIdentifier: UUID) {
        self.store = store
        self.taskIdentifier = taskIdentifier
    }

    private var journalURL: URL { store.journalURL(taskIdentifier: taskIdentifier) }

    private static let jsonEncoder: JSONEncoder = {
        let jsonEncoder = JSONEncoder()
        jsonEncoder.dateEncodingStrategy = .iso8601
        // One entry per line, so the encoder must never add newlines.
        jsonEncoder.outputFormatting = [.sortedKeys]
        return jsonEncoder
    }()

    private static let jsonDecoder: JSONDecoder = {
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .iso8601
        return jsonDecoder
    }()

    /// Adds one line at the end of the file without rewriting it.
    func append(_ event: ElfTaskJournalEvent) throws {
        let journalEntry = ElfTaskJournalEntry(date: Date(), event: Self.sanitized(event))
        var lineData = try Self.jsonEncoder.encode(journalEntry)
        lineData.append(0x0A)

        try FileManager.default.createDirectory(at: store.tasksDirectory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: journalURL.path) {
            guard FileManager.default.createFile(atPath: journalURL.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let journalHandle = try FileHandle(forWritingTo: journalURL)
        defer { try? journalHandle.close() }
        try journalHandle.seekToEnd()
        try journalHandle.write(contentsOf: lineData)
    }

    /// Every entry, oldest first. A line that doesn't decode is skipped.
    func entries() -> [ElfTaskJournalEntry] {
        guard let journalData = try? Data(contentsOf: journalURL) else { return [] }
        return journalData
            .split(separator: 0x0A, omittingEmptySubsequences: true)
            .compactMap { lineData in try? Self.jsonDecoder.decode(ElfTaskJournalEntry.self, from: Data(lineData)) }
    }

    /// Redacts first, then cuts, so a cut can't leave half a key behind.
    /// No stored secrets are passed: the redactor's shape rules catch keys,
    /// and the journal must not read the Keychain.
    private static func cleanedSummary(_ summary: String) -> String {
        let redactedSummary = ErrorReportRedactor.redacted(summary, knownSecrets: [])
        return String(redactedSummary.prefix(maximumSummaryLength))
    }

    private static func sanitized(_ event: ElfTaskJournalEvent) -> ElfTaskJournalEvent {
        switch event {
        case .toolFinished(let toolName, let succeeded, let summary):
            return .toolFinished(toolName: toolName, succeeded: succeeded, summary: cleanedSummary(summary))
        case .outsideEffect(let kind, let summary):
            return .outsideEffect(kind: kind, summary: cleanedSummary(summary))
        case .questionAsked(let question):
            return .questionAsked(question: cleanedSummary(question))
        case .runEnded(.failed(let failureMessage)):
            return .runEnded(reason: .failed(cleanedSummary(failureMessage)))
        default:
            return event
        }
    }
}
