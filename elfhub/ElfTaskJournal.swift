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
    /// The user asked more of a session that had ended (continue_task). A
    /// build from before this event skips its line (`entries()`).
    case followUpAdded(summary: String)
    /// The user told the running session something and its worker read it
    /// before its next round.
    case told(summary: String)
    /// The user told the session something, but its run ended before
    /// another round read it.
    case toldButNotRead(summary: String)
}

nonisolated struct ElfTaskJournalEntry: Codable, Equatable, Sendable {
    let date: Date
    let event: ElfTaskJournalEvent
}

// One writer per task is assumed: the scheduler runs one run per task at a time.
nonisolated struct ElfTaskJournal {
    static let maximumSummaryLength = 200
    /// File paths and command names are text elfhub composed, so they get a longer cut than model or page text.
    static let maximumFileOrCommandSummaryLength = 1_024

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
        let journalHandle = try FileHandle(forUpdating: journalURL)
        defer { try? journalHandle.close() }
        let endOffset = try journalHandle.seekToEnd()
        if endOffset > 0 {
            // A crash mid-write leaves a fragment with no newline: start a
            // fresh line so the new entry isn't glued onto it.
            try journalHandle.seek(toOffset: endOffset - 1)
            let lastByte = try journalHandle.read(upToCount: 1)
            if lastByte != Data([0x0A]) {
                lineData.insert(0x0A, at: 0)
            }
            try journalHandle.seekToEnd()
        }
        try journalHandle.write(contentsOf: lineData)
    }

    /// Every entry, oldest first. A line that doesn't decode is skipped.
    func entries() -> [ElfTaskJournalEntry] {
        guard let journalData = try? Data(contentsOf: journalURL) else { return [] }
        return journalData
            .split(separator: 0x0A, omittingEmptySubsequences: true)
            .compactMap { lineData in try? Self.jsonDecoder.decode(ElfTaskJournalEntry.self, from: Data(lineData)) }
    }

    /// The last outside effect of the latest run (the entries after the last
    /// `runStarted`) when that run has no `runEnded` or ended `.interrupted`:
    /// what a run cut off by a quit did before it stopped. Otherwise nil.
    static func lastRunWasCutOffAfterAnEffect(entries: [ElfTaskJournalEntry]) -> ElfTaskJournalEntry? {
        guard let latestRunStartIndex = entries.lastIndex(where: { journalEntry in
            if case .runStarted = journalEntry.event { return true }
            return false
        }) else { return nil }
        let latestRunEntries = entries[latestRunStartIndex...]
        let latestRunEnding = latestRunEntries.compactMap { journalEntry -> ElfTaskRunEndReason? in
            if case .runEnded(let endReason) = journalEntry.event { return endReason }
            return nil
        }.last
        guard latestRunEnding == nil || latestRunEnding == .interrupted else { return nil }
        return latestRunEntries.last { journalEntry in
            if case .outsideEffect = journalEntry.event { return true }
            return false
        }
    }

    /// Whether the latest run started and never ended.
    static func latestRunIsOpen(entries: [ElfTaskJournalEntry]) -> Bool {
        for journalEntry in entries.reversed() {
            switch journalEntry.event {
            case .runEnded: return false
            case .runStarted: return true
            default: continue
            }
        }
        return false
    }

    /// How many runs at the end of the journal were cut off by a quit or crash, with no other kind of
    /// run end or answer from the user between them.
    static func interruptedRunsInARow(entries: [ElfTaskJournalEntry]) -> Int {
        var interruptedRunCount = 0
        for journalEntry in entries.reversed() {
            switch journalEntry.event {
            case .runEnded(reason: .interrupted): interruptedRunCount += 1
            case .runEnded, .answerReceived, .followUpAdded: return interruptedRunCount
            default: continue
            }
        }
        return interruptedRunCount
    }

    private static let maximumSummaryCharactersRedacted = 2_000

    /// Redacts first, then cuts, so a cut can't leave half a key behind.
    /// No stored secrets are passed: the redactor's shape rules catch keys,
    /// and the journal must not read the Keychain.
    private static func cleanedSummary(_ summary: String) -> String {
        // Only the start is redacted: a fetched page can be megabytes of hostile text.
        ErrorReportRedactor.redactedPrefix(
            summary, keepingCharacters: maximumSummaryLength, redactingCharacters: maximumSummaryCharactersRedacted
        )
    }

    /// A changed file's path or a kit command's name is composed by elfhub, not read from a page, so only
    /// provider-key shapes are replaced: the general "long opaque string" rule would turn a dated file name
    /// into [REDACTED TOKEN] and a resumed run could not tell which file it already wrote.
    private static func cleanedFileOrCommandSummary(_ summary: String) -> String {
        let summaryStart = String(summary.prefix(maximumSummaryCharactersRedacted))
        let keyPatternExpression = try? NSRegularExpression(pattern: ErrorReportRedactor.providerKeyPattern)
        let withoutKeys = keyPatternExpression?.stringByReplacingMatches(
            in: summaryStart,
            range: NSRange(summaryStart.startIndex..., in: summaryStart),
            withTemplate: NSRegularExpression.escapedTemplate(for: ErrorReportRedactor.Replacement.key)
        ) ?? ErrorReportRedactor.redacted(summaryStart)
        return String(withoutKeys.prefix(maximumFileOrCommandSummaryLength))
    }

    private static func sanitized(_ event: ElfTaskJournalEvent) -> ElfTaskJournalEvent {
        switch event {
        case .toolFinished(let toolName, let succeeded, let summary):
            return .toolFinished(toolName: toolName, succeeded: succeeded, summary: cleanedSummary(summary))
        case .outsideEffect(let kind, let summary):
            switch kind {
            case .fileChange, .kitCommand:
                return .outsideEffect(kind: kind, summary: cleanedFileOrCommandSummary(summary))
            case .screenWork:
                return .outsideEffect(kind: kind, summary: cleanedSummary(summary))
            }
        case .questionAsked(let question):
            return .questionAsked(question: cleanedSummary(question))
        case .followUpAdded(let summary):
            return .followUpAdded(summary: cleanedSummary(summary))
        case .told(let summary):
            return .told(summary: cleanedSummary(summary))
        case .toldButNotRead(let summary):
            return .toldButNotRead(summary: cleanedSummary(summary))
        case .runEnded(.failed(let failureMessage)):
            return .runEnded(reason: .failed(cleanedSummary(failureMessage)))
        default:
            return event
        }
    }
}
