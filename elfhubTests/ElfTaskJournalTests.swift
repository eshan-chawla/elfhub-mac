//
//  ElfTaskJournalTests.swift
//  elfhubTests
//
//  A background task's journal: events kept in order in a file beside the
//  task, a damaged line skipped, summaries redacted and cut, and the file
//  going away with its task.
//

import Foundation
import Testing
@testable import elfhub

struct ElfTaskJournalTests {

    private func makeTemporaryStore() throws -> (store: ElfTaskStore, cleanUp: () -> Void) {
        let homeDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true)
        let home = ElfHome(directory: homeDirectory)
        try home.createIfNeeded()
        return (ElfTaskStore(home: home), { try? FileManager.default.removeItem(at: homeDirectory) })
    }

    @Test func eventsReadBackInOrder() throws {
        let (store, cleanUp) = try makeTemporaryStore()
        defer { cleanUp() }
        let journal = ElfTaskJournal(store: store, taskIdentifier: UUID())
        let eventsInOrder: [ElfTaskJournalEvent] = [
            .runStarted(runNumber: 1),
            .toolFinished(toolName: "web_search", succeeded: true, summary: "found 3 pages"),
            .outsideEffect(kind: .kitCommand, summary: "ran a kit command"),
            .questionAsked(question: "Which airport?"),
            .answerReceived,
            .screenGranted,
            .usage(inputTokens: 10, outputTokens: 5, estimatedCostInUSD: nil),
            .usage(inputTokens: 20, outputTokens: 7, estimatedCostInUSD: 0.01),
            .runEnded(reason: .failed("it broke")),
            .runEnded(reason: .interrupted),
            .followUpAdded(summary: "add two more sources"),
        ]
        for event in eventsInOrder { try journal.append(event) }
        #expect(journal.entries().map(\.event) == eventsInOrder)
    }

    @Test func aFollowUpIsStoredRedactedAndCut() throws {
        let (store, cleanUp) = try makeTemporaryStore()
        defer { cleanUp() }
        let journal = ElfTaskJournal(store: store, taskIdentifier: UUID())
        try journal.append(.followUpAdded(summary: "use sk-ant-api03-abcdefghijklmnop1234 " + String(repeating: "b", count: 500)))
        guard case .followUpAdded(let storedSummary) = journal.entries().map(\.event).first else {
            Issue.record("expected a follow-up event")
            return
        }
        #expect(storedSummary.count == ElfTaskJournal.maximumSummaryLength)
        #expect(storedSummary.contains(ErrorReportRedactor.Replacement.key))
    }

    /// What an older build does with a line a newer one wrote (such as this
    /// build's own follow-up event, read by a build from before it).
    @Test func anEventThisBuildDoesntKnowIsSkipped() throws {
        let (store, cleanUp) = try makeTemporaryStore()
        defer { cleanUp() }
        let taskIdentifier = UUID()
        let journal = ElfTaskJournal(store: store, taskIdentifier: taskIdentifier)
        try journal.append(.runStarted(runNumber: 1))
        let journalHandle = try FileHandle(forWritingTo: store.journalURL(taskIdentifier: taskIdentifier))
        try journalHandle.seekToEnd()
        try journalHandle.write(contentsOf: Data(#"{"date":"2026-12-18T10:00:00Z","event":{"somethingNewer":{"summary":"x"}}}"#.utf8) + Data([0x0A]))
        try journalHandle.close()
        try journal.append(.runEnded(reason: .finished))
        #expect(journal.entries().map(\.event) == [.runStarted(runNumber: 1), .runEnded(reason: .finished)])
    }

    @Test func aFollowUpEndsAStreakOfInterruptedRunsLikeAnAnswer() {
        let entries = [
            ElfTaskJournalEntry(date: Date(), event: .runEnded(reason: .interrupted)),
            ElfTaskJournalEntry(date: Date(), event: .runEnded(reason: .interrupted)),
            ElfTaskJournalEntry(date: Date(), event: .followUpAdded(summary: "go on")),
            ElfTaskJournalEntry(date: Date(), event: .runEnded(reason: .interrupted)),
        ]
        #expect(ElfTaskJournal.interruptedRunsInARow(entries: entries) == 1)
    }

    @Test func undecodableLineIsSkippedNotFatal() throws {
        let (store, cleanUp) = try makeTemporaryStore()
        defer { cleanUp() }
        let taskIdentifier = UUID()
        let journal = ElfTaskJournal(store: store, taskIdentifier: taskIdentifier)
        try journal.append(.runStarted(runNumber: 1))
        let journalHandle = try FileHandle(forWritingTo: store.journalURL(taskIdentifier: taskIdentifier))
        try journalHandle.seekToEnd()
        try journalHandle.write(contentsOf: Data("this is not json\n".utf8))
        try journalHandle.close()
        try journal.append(.answerReceived)
        #expect(journal.entries().map(\.event) == [.runStarted(runNumber: 1), .answerReceived])
    }

    @Test func aTwoMegabyteSummaryIsStoredRedactedCutAndQuickly() throws {
        let (store, cleanUp) = try makeTemporaryStore()
        defer { cleanUp() }
        let journal = ElfTaskJournal(store: store, taskIdentifier: UUID())
        let hostileSummary = "key sk-ant-api03-abcdefghijklmnop1234 " + String(repeating: "a-", count: 1_000_000)
        let startedAt = Date()
        try journal.append(.toolFinished(toolName: "fetch_page", succeeded: true, summary: hostileSummary))
        #expect(Date().timeIntervalSince(startedAt) < 2)
        guard case .toolFinished(_, _, let storedSummary) = journal.entries().map(\.event)[0] else {
            Issue.record("expected a tool event")
            return
        }
        #expect(storedSummary.count == ElfTaskJournal.maximumSummaryLength)
        #expect(storedSummary.contains(ErrorReportRedactor.Replacement.key))
    }

    @Test func summaryIsRedactedAndCut() throws {
        let (store, cleanUp) = try makeTemporaryStore()
        defer { cleanUp() }
        let journal = ElfTaskJournal(store: store, taskIdentifier: UUID())
        try journal.append(.toolFinished(toolName: "fetch", succeeded: false, summary: "key sk-ant-api03-abcdefghijklmnop1234 leaked"))
        try journal.append(.outsideEffect(kind: .screenWork, summary: String(repeating: "a", count: 500)))
        let storedEvents = journal.entries().map(\.event)
        guard case .toolFinished(_, _, let redactedSummary) = storedEvents[0] else {
            Issue.record("expected a tool event")
            return
        }
        #expect(redactedSummary.contains(ErrorReportRedactor.Replacement.key))
        #expect(!redactedSummary.contains("sk-ant"))
        guard case .outsideEffect(_, let cutSummary) = storedEvents[1] else {
            Issue.record("expected an effect event")
            return
        }
        #expect(cutSummary.count == 200)
    }

    @Test func aFileChangeKeepsItsWholePathAndStillLosesAKey() throws {
        let (store, cleanUp) = try makeTemporaryStore()
        defer { cleanUp() }
        let journal = ElfTaskJournal(store: store, taskIdentifier: UUID())
        let longPath = "files/2026-12-14-quarterly-competitor-pricing-analysis.md"
        try journal.append(.outsideEffect(kind: .fileChange, summary: "create \(longPath)"))
        try journal.append(.outsideEffect(kind: .fileChange, summary: "create files/sk-ant-api03-abcdefghijklmnop1234.md"))
        try journal.append(.outsideEffect(kind: .fileChange, summary: "create files/" + String(repeating: "a", count: 2_000)))
        try journal.append(.outsideEffect(kind: .screenWork, summary: "screen work: open \(longPath)"))
        let storedSummaries = journal.entries().compactMap { journalEntry -> String? in
            if case .outsideEffect(_, let summary) = journalEntry.event { return summary }
            return nil
        }
        #expect(storedSummaries[0] == "create \(longPath)")
        #expect(storedSummaries[1] == "create files/\(ErrorReportRedactor.Replacement.key).md")
        #expect(storedSummaries[2].count == 1_024)
        #expect(storedSummaries[3].contains(ErrorReportRedactor.Replacement.token))
    }

    @Test func journalIsDeletedWithItsTask() throws {
        let (store, cleanUp) = try makeTemporaryStore()
        defer { cleanUp() }
        let elfTask = ElfTask(elfIdentifier: "juniper", instruction: "x", contextFromMain: "y")
        try store.save(elfTask)
        try ElfTaskJournal(store: store, taskIdentifier: elfTask.id).append(.runStarted(runNumber: 1))
        #expect(FileManager.default.fileExists(atPath: store.journalURL(taskIdentifier: elfTask.id).path))
        store.delete(taskIdentifier: elfTask.id)
        #expect(!FileManager.default.fileExists(atPath: store.journalURL(taskIdentifier: elfTask.id).path))
        #expect(store.tasks().isEmpty)
    }

    @Test func aTaskInterruptedTwiceInARowAsksBeforeRunningAgain() throws {
        let (store, cleanUp) = try makeTemporaryStore()
        defer { cleanUp() }
        var runningTask = ElfTask(elfIdentifier: "juniper", instruction: "x")
        try runningTask.move(to: .running)
        try store.save(runningTask)
        let journal = ElfTaskJournal(store: store, taskIdentifier: runningTask.id)
        try journal.append(.runStarted(runNumber: 1))
        #expect(try store.requeueInterruptedTasks().map(\.id) == [runningTask.id])
        #expect(ElfTaskJournal.interruptedRunsInARow(entries: journal.entries()) == 1)

        var requeuedTask = try #require(store.tasks().first)
        try requeuedTask.move(to: .running)
        try store.save(requeuedTask)
        try journal.append(.runStarted(runNumber: 2))
        #expect(try store.requeueInterruptedTasks().isEmpty)
        let parkedTask = try #require(store.tasks().first)
        #expect(parkedTask.status == .needsInput)
        #expect(parkedTask.pendingQuestion == ElfTaskStore.questionAfterRepeatedInterruptions)
        #expect(ElfTaskStore.questionAfterRepeatedInterruptions
            == "elfhub closed twice while I was working on this, so I stopped. Should I carry on?")
        #expect(journal.entries().last?.event == .questionAsked(question: ElfTaskStore.questionAfterRepeatedInterruptions))

        #expect(ElfTaskJournal.interruptedRunsInARow(entries: journal.entries() + [entry(.answerReceived)]) == 0)
        #expect(ElfTaskJournal.interruptedRunsInARow(entries: [entry(.runEnded(reason: .interrupted)), entry(.runEnded(reason: .finished))]) == 0)
    }

    private func entry(_ event: ElfTaskJournalEvent) -> ElfTaskJournalEntry {
        ElfTaskJournalEntry(date: Date(), event: event)
    }

    @Test func appendAfterAPartialLineKeepsTheNewEntry() throws {
        let (store, cleanUp) = try makeTemporaryStore()
        defer { cleanUp() }
        let taskIdentifier = UUID()
        try FileManager.default.createDirectory(at: store.tasksDirectory, withIntermediateDirectories: true)
        try Data("{\"date\":\"2026-12-1".utf8).write(to: store.journalURL(taskIdentifier: taskIdentifier))
        let journal = ElfTaskJournal(store: store, taskIdentifier: taskIdentifier)
        try journal.append(.runStarted(runNumber: 1))
        #expect(journal.entries().map(\.event) == [.runStarted(runNumber: 1)])
    }

    @Test func cutOffRunReturnsItsLastEffect() {
        let effectEntry = entry(.outsideEffect(kind: .kitCommand, summary: "ran x"))
        let cutOffEntries = [entry(.runStarted(runNumber: 1)), effectEntry]
        #expect(ElfTaskJournal.lastRunWasCutOffAfterAnEffect(entries: cutOffEntries) == effectEntry)
        #expect(ElfTaskJournal.lastRunWasCutOffAfterAnEffect(entries: cutOffEntries + [entry(.runEnded(reason: .interrupted))]) == effectEntry)
        #expect(ElfTaskJournal.lastRunWasCutOffAfterAnEffect(entries: cutOffEntries + [entry(.runEnded(reason: .finished))]) == nil)
        #expect(ElfTaskJournal.lastRunWasCutOffAfterAnEffect(entries: [entry(.runStarted(runNumber: 1))]) == nil)
        // Only the latest run counts.
        #expect(ElfTaskJournal.lastRunWasCutOffAfterAnEffect(entries: cutOffEntries + [entry(.runEnded(reason: .askedAQuestion)), entry(.runStarted(runNumber: 2))]) == nil)
    }

    @Test func relaunchMarksCutOffRunAsInterrupted() throws {
        let (store, cleanUp) = try makeTemporaryStore()
        defer { cleanUp() }
        var runningTask = ElfTask(elfIdentifier: "juniper", instruction: "x")
        try runningTask.move(to: .running)
        try store.save(runningTask)
        let journal = ElfTaskJournal(store: store, taskIdentifier: runningTask.id)
        try journal.append(.runStarted(runNumber: 1))
        try journal.append(.outsideEffect(kind: .screenWork, summary: "screen work"))
        _ = try store.requeueInterruptedTasks()
        #expect(journal.entries().last?.event == .runEnded(reason: .interrupted))
        let effectEntry = try #require(ElfTaskJournal.lastRunWasCutOffAfterAnEffect(entries: journal.entries()))
        #expect(effectEntry.event == .outsideEffect(kind: .screenWork, summary: "screen work"))
    }

    @Test func relaunchClosesAnOpenRunWithoutEffects() throws {
        let (store, cleanUp) = try makeTemporaryStore()
        defer { cleanUp() }
        var runningTask = ElfTask(elfIdentifier: "juniper", instruction: "x")
        try runningTask.move(to: .running)
        try store.save(runningTask)
        let journal = ElfTaskJournal(store: store, taskIdentifier: runningTask.id)
        try journal.append(.runStarted(runNumber: 1))
        _ = try store.requeueInterruptedTasks()
        #expect(journal.entries().last?.event == .runEnded(reason: .interrupted))
        #expect(ElfTaskJournal.lastRunWasCutOffAfterAnEffect(entries: journal.entries()) == nil)
    }

    @Test func relaunchClosesAnOpenRunOfADoneTaskWithoutRequeueingIt() throws {
        let (store, cleanUp) = try makeTemporaryStore()
        defer { cleanUp() }
        var doneTask = ElfTask(elfIdentifier: "juniper", instruction: "x")
        try doneTask.move(to: .running)
        try doneTask.move(to: .done)
        try store.save(doneTask)
        let journal = ElfTaskJournal(store: store, taskIdentifier: doneTask.id)
        try journal.append(.runStarted(runNumber: 1))
        let requeuedTasks = try store.requeueInterruptedTasks()
        #expect(requeuedTasks.isEmpty)
        #expect(journal.entries().last?.event == .runEnded(reason: .interrupted))
        #expect(store.tasks().first?.status == .done)
    }
}
