//
//  ElfSchedulePageTests.swift
//  elfhubTests
//
//  A schedule's or watch's runs share one result page that belongs to the
//  schedule (.elfhub/schedules/<id>.page.md, its history beside it), edited
//  in place by each run; the run's report says only what changed on it since
//  the run began (added, changed and removed sections, worked out by code,
//  never by the model). Deleting the schedule deletes its page and history,
//  and a run still working after that can't write it back. Never exported.
//  Throwaway folders only.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfSchedulePageTests {

    // MARK: Helpers

    private func makeElfManager() throws -> (elfManager: ElfManager, cleanUp: () -> Void) {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        try elfManager.createElf(identity: .init(name: "Juniper"))
        return (elfManager, { try? FileManager.default.removeItem(at: elfsDirectory) })
    }

    private func makeHome() throws -> (home: ElfHome, cleanUp: () -> Void) {
        let homeDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elf-schedule-page-\(UUID().uuidString)", isDirectory: true)
        let home = ElfHome(directory: homeDirectory)
        try home.createIfNeeded()
        return (home, { try? FileManager.default.removeItem(at: homeDirectory) })
    }

    private func makeSchedule(elfIdentifier: String = "juniper") -> ElfSchedule {
        ElfSchedule(
            elfIdentifier: elfIdentifier,
            title: "Morning prices",
            instruction: "check hotel prices in Porto",
            kind: .task,
            timing: .daily(hour: 8, minute: 0),
            timeZoneIdentifier: "America/Toronto"
        )
    }

    private func pageCall(_ arguments: [String: Any]) -> LanguageModelToolCall {
        ScriptedLanguageModelProvider.toolCall(UpdateResultPageTool.toolName, arguments)
    }

    private func finishCall(_ summary: String) -> LanguageModelResponse {
        ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("finish_task", ["summary": summary])])
    }

    private func textOfTheLastMessage(_ request: LanguageModelRequest) -> String {
        request.messages.last?.content.compactMap { block -> String? in
            if case let .text(text) = block { return text }
            return nil
        }.joined(separator: "\n") ?? ""
    }

    // MARK: One page per schedule, edited in place

    @Test func aSchedulesRunsShareOnePageAndTheSecondRunReportsOnlyWhatChanged() async throws {
        let (elfManager, cleanUp) = try makeElfManager()
        defer { cleanUp() }
        let juniperHome = try #require(elfManager.elf(withIdentifier: "juniper")).home
        let schedule = makeSchedule()
        try ElfScheduleStore(home: juniperHome).save(schedule)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            // First run: starts the page.
            ScriptedLanguageModelProvider.toolCalls([
                pageCall(["action": "add", "section": "plan", "markdown": "the plan"]),
                pageCall(["action": "add", "section": "hotel-prices", "markdown": "Ribeira: 120"]),
            ]),
            finishCall("three hotels, Ribeira cheapest at 120."),
            // Second run: edits the same page in place.
            ScriptedLanguageModelProvider.toolCalls([
                pageCall(["action": "replace", "section": "hotel-prices", "markdown": "Ribeira: 110"]),
                pageCall(["action": "remove", "section": "plan"]),
                pageCall(["action": "add", "section": "news", "markdown": "a new hotel opened"]),
            ]),
            finishCall("Ribeira is now 110 and a new hotel opened; the whole picture again: three hotels…"),
            // Third run: changes nothing on the page.
            finishCall("all the same as before."),
        ])
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in provider })
        let scheduledOrigin = ElfTaskOrigin.schedule(identifier: schedule.id, revision: schedule.revision)

        let firstRun = try scheduler.enqueue(elfIdentifier: "juniper", instruction: schedule.instruction, title: schedule.title, origin: scheduledOrigin)
        await scheduler.waitUntilIdle()
        let secondRun = try scheduler.enqueue(elfIdentifier: "juniper", instruction: schedule.instruction, title: schedule.title, origin: scheduledOrigin)
        await scheduler.waitUntilIdle()

        // One page, the schedule's: no run has a page of its own.
        let schedulePagePath = ElfHome.schedulePagePath(scheduleIdentifier: schedule.id)
        let schedulePage = try #require(juniperHome.readResultPage(atPath: schedulePagePath))
        #expect(schedulePage.sections.map(\.identifier) == ["hotel-prices", "news"])
        #expect(schedulePage.section(withIdentifier: "hotel-prices")?.markdown == "Ribeira: 110")
        #expect(juniperHome.readResultPage(taskIdentifier: firstRun.id) == nil)
        #expect(juniperHome.readResultPage(taskIdentifier: secondRun.id) == nil)
        // Its history holds every version both runs replaced, never the Elf's change log.
        #expect(ElfResultPageHistory(home: juniperHome, pagePath: schedulePagePath).versionCount() == 5)
        #expect(ElfChangeLog(home: juniperHome).entries().isEmpty)

        // The first run had no page before it: its report is its summary.
        let finishedFirstRun = try #require(scheduler.task(withIdentifier: firstRun.id))
        #expect(ElfTaskReportText.report(for: finishedFirstRun, elfName: "Juniper")
            == "Juniper finished “Morning prices”: three hotels, Ribeira cheapest at 120.")

        // The second run's report is the difference, worked out by code; the model's summary isn't in it.
        let finishedSecondRun = try #require(scheduler.task(withIdentifier: secondRun.id))
        #expect(finishedSecondRun.status == .done)
        #expect(finishedSecondRun.resultPageChanges == ElfResultPageChanges(added: ["news"], changed: ["hotel-prices"], removed: ["plan"]))
        let secondReport = ElfTaskReportText.report(for: finishedSecondRun, elfName: "Juniper")
        #expect(secondReport == "Juniper finished “Morning prices”. On its page: added news; changed hotel prices; removed plan.")
        #expect(!secondReport.contains("whole picture"))
        // The second run was told its page is the schedule's, with what earlier runs left on it.
        let secondRunFirstRequest = try #require(provider.receivedRequests.dropFirst(2).first)
        let secondRunNote = textOfTheLastMessage(secondRunFirstRequest)
        #expect(secondRunNote.contains("your schedule's page"))
        #expect(secondRunNote.contains("plan, hotel-prices"))

        let thirdRun = try scheduler.enqueue(elfIdentifier: "juniper", instruction: schedule.instruction, title: schedule.title, origin: scheduledOrigin)
        await scheduler.waitUntilIdle()
        let finishedThirdRun = try #require(scheduler.task(withIdentifier: thirdRun.id))
        #expect(ElfTaskReportText.report(for: finishedThirdRun, elfName: "Juniper") == "Juniper finished “Morning prices”: nothing on its page changed.")
    }

    @Test func theDifferenceIsWorkedOutSectionBySection() {
        let earlierPage = ElfResultPage(sections: [
            ElfResultPageSection(identifier: "plan", markdown: "a", influencedBy: []),
            ElfResultPageSection(identifier: "prices", markdown: "b", influencedBy: []),
            ElfResultPageSection(identifier: "notes", markdown: "c", influencedBy: []),
        ])
        let laterPage = ElfResultPage(sections: [
            ElfResultPageSection(identifier: "prices", markdown: "b changed", influencedBy: []),
            // Only its read mark changed: the words are the same, so it isn't news.
            ElfResultPageSection(identifier: "notes", markdown: "c", influencedBy: [.web]),
            ElfResultPageSection(identifier: "news", markdown: "d", influencedBy: []),
        ])
        let changes = ElfResultPageChanges.between(earlier: earlierPage.sectionFingerprints, later: laterPage)
        #expect(changes == ElfResultPageChanges(added: ["news"], changed: ["prices"], removed: ["plan"]))
        #expect(ElfResultPageChanges.between(earlier: laterPage.sectionFingerprints, later: laterPage).isEmpty)
    }

    @Test func aContinuedScheduledRunReportsAgainstThePageAsItWasWhenContinued() async throws {
        let (elfManager, cleanUp) = try makeElfManager()
        defer { cleanUp() }
        let juniperHome = try #require(elfManager.elf(withIdentifier: "juniper")).home
        let schedule = makeSchedule()
        try ElfScheduleStore(home: juniperHome).save(schedule)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([pageCall(["action": "add", "section": "prices", "markdown": "120"])]),
            finishCall("120."),
            ScriptedLanguageModelProvider.toolCalls([pageCall(["action": "add", "section": "sources", "markdown": "two sources"])]),
            finishCall("added two sources."),
        ])
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in provider })
        let scheduledRun = try scheduler.enqueue(
            elfIdentifier: "juniper", instruction: schedule.instruction, title: schedule.title,
            origin: .schedule(identifier: schedule.id, revision: schedule.revision)
        )
        await scheduler.waitUntilIdle()
        try scheduler.continueTaskFromTheWorkTab(taskIdentifier: scheduledRun.id, typedFollowUp: "add two sources")
        await scheduler.waitUntilIdle()
        let continuedRun = try #require(scheduler.task(withIdentifier: scheduledRun.id))
        #expect(continuedRun.resultPageChanges == ElfResultPageChanges(added: ["sources"], changed: [], removed: []))
        #expect(ElfTaskReportText.report(for: continuedRun, elfName: "Juniper") == "Juniper finished “Morning prices”. On its page: added sources.")
    }

    @Test func aRunResumedAfterARelaunchReportsChangesMadeBeforeTheRestart() async throws {
        let (elfManager, cleanUp) = try makeElfManager()
        defer { cleanUp() }
        let juniperHome = try #require(elfManager.elf(withIdentifier: "juniper")).home
        let schedule = makeSchedule()
        try ElfScheduleStore(home: juniperHome).save(schedule)
        let schedulePagePath = ElfHome.schedulePagePath(scheduleIdentifier: schedule.id)
        let pageWriter = ElfResultPageWriter(home: juniperHome)
        // An earlier run left the page with one section.
        try pageWriter.apply(.add(sectionIdentifier: "prices", markdown: "120"), pagePath: schedulePagePath, influencedBy: [])
        // A run began from that page, changed it, and elfhub quit before it finished.
        var interruptedRun = ElfTask(
            elfIdentifier: "juniper", instruction: schedule.instruction, title: schedule.title,
            origin: .schedule(identifier: schedule.id, revision: schedule.revision)
        )
        interruptedRun.status = .running
        interruptedRun.budgetUsage.startedAt = Date()
        interruptedRun.resultPageAtRunStart = try #require(juniperHome.readResultPage(atPath: schedulePagePath)).sectionFingerprints
        try ElfTaskStore(home: juniperHome).save(interruptedRun)
        try pageWriter.apply(.replace(sectionIdentifier: "prices", markdown: "110"), pagePath: schedulePagePath, influencedBy: [])
        try pageWriter.apply(.add(sectionIdentifier: "news", markdown: "a new hotel opened"), pagePath: schedulePagePath, influencedBy: [])

        // The relaunch reads the run back and resumes it; it changes nothing more.
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [finishCall("done.")])
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in provider })
        scheduler.loadTasksAndResumeInterruptedOnes()
        await scheduler.waitUntilIdle()

        let resumedRun = try #require(scheduler.task(withIdentifier: interruptedRun.id))
        #expect(resumedRun.status == .done)
        #expect(resumedRun.resultPageChanges == ElfResultPageChanges(added: ["news"], changed: ["prices"], removed: []))
        // And the changes it found are kept in its file.
        let reloadedRun = try #require(ElfTaskStore(home: juniperHome).tasks().first { $0.id == interruptedRun.id })
        #expect(reloadedRun.resultPageChanges == resumedRun.resultPageChanges)
        #expect(reloadedRun.resultPageAtRunStart == resumedRun.resultPageAtRunStart)
    }

    // MARK: One run of a schedule at a time

    private static let askAQuestion = ScriptedLanguageModelProvider.toolCalls([
        ScriptedLanguageModelProvider.toolCall("ask_user", ["question": "which month?"]),
    ])

    /// A saved schedule of Juniper's and a scheduler whose workers answer from `provider`.
    private func makeScheduleAndScheduler(
        _ elfManager: ElfManager, provider: ScriptedLanguageModelProvider
    ) throws -> (scheduler: ElfTaskScheduler, schedule: ElfSchedule) {
        let juniperHome = try #require(elfManager.elf(withIdentifier: "juniper")).home
        let schedule = makeSchedule()
        try ElfScheduleStore(home: juniperHome).save(schedule)
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in provider })
        return (scheduler, schedule)
    }

    @Test func aContinuedRunWaitsQueuedWhileAnotherRunOfItsScheduleIsUnfinished() async throws {
        let (elfManager, cleanUp) = try makeElfManager()
        defer { cleanUp() }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            finishCall("first run."), Self.askAQuestion, finishCall("second run."), finishCall("first run continued."),
        ])
        let (scheduler, schedule) = try makeScheduleAndScheduler(elfManager, provider: provider)
        let scheduledOrigin = ElfTaskOrigin.schedule(identifier: schedule.id, revision: schedule.revision)
        let firstRun = try scheduler.enqueue(elfIdentifier: "juniper", instruction: schedule.instruction, origin: scheduledOrigin)
        await scheduler.waitUntilIdle()
        let secondRun = try scheduler.enqueue(elfIdentifier: "juniper", instruction: schedule.instruction, origin: scheduledOrigin)
        await scheduler.waitUntilIdle()
        #expect(scheduler.task(withIdentifier: secondRun.id)?.status == .needsInput)

        // Continued while the second run waits on its question: it's kept queued, and says why.
        try scheduler.continueTaskFromTheWorkTab(taskIdentifier: firstRun.id, typedFollowUp: "add two sources")
        await scheduler.waitUntilIdle()
        let waitingRun = try #require(scheduler.task(withIdentifier: firstRun.id))
        #expect(waitingRun.status == .queued)
        #expect(scheduler.isWaitingForItsSchedulesCurrentRun(waitingRun))
        #expect(provider.receivedRequests.count == 2)

        // The second run, answered, goes first; the continued one runs once it has finished.
        try scheduler.answer(taskIdentifier: secondRun.id, answer: "May")
        await scheduler.waitUntilIdle()
        #expect(scheduler.task(withIdentifier: secondRun.id)?.status == .done)
        let continuedRun = try #require(scheduler.task(withIdentifier: firstRun.id))
        #expect(continuedRun.status == .done)
        #expect(continuedRun.result?.summary == "first run continued.")
        #expect(!scheduler.isWaitingForItsSchedulesCurrentRun(continuedRun))
    }

    @Test func continueTaskSaysAContinuedRunWaitsForItsSchedulesCurrentRun() async throws {
        let (elfManager, cleanUp) = try makeElfManager()
        defer { cleanUp() }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [finishCall("first run."), Self.askAQuestion])
        let (scheduler, schedule) = try makeScheduleAndScheduler(elfManager, provider: provider)
        let scheduledOrigin = ElfTaskOrigin.schedule(identifier: schedule.id, revision: schedule.revision)
        let firstRun = try scheduler.enqueue(elfIdentifier: "juniper", instruction: schedule.instruction, origin: scheduledOrigin)
        await scheduler.waitUntilIdle()
        _ = try scheduler.enqueue(elfIdentifier: "juniper", instruction: schedule.instruction, origin: scheduledOrigin)
        await scheduler.waitUntilIdle()

        let toolRegistry = ElfToolRegistry(tools: ElfTaskTools.tools(elfManager: elfManager, scheduler: scheduler))
        let continueTool = try #require(toolRegistry.tool(named: "continue_task"))
        let arguments: [String: Any] = ["id": ElfStatusBlock.shortTaskIdentifier(firstRun.id), "instruction": "add two sources"]
        // The schedule is Juniper's, so its runs are continued from Juniper's own turn.
        let juniper = try #require(elfManager.elf(withIdentifier: "juniper"))
        let turnContext = ElfToolContext(
            elf: juniper,
            changeLog: ElfChangeLog(home: juniper.home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "add two sources to the morning prices",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        let continueOutcome = try await continueTool.run(
            argumentsJSON: String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self),
            context: turnContext
        )
        #expect(!continueOutcome.isFailure)
        #expect(continueOutcome.resultText.contains("waiting for this schedule's current run to finish"))
        #expect(continueOutcome.chatNotes.contains { $0.contains("waiting for this schedule's current run to finish") })
        #expect(scheduler.task(withIdentifier: firstRun.id)?.status == .queued)
        for elfTask in scheduler.tasks where !elfTask.status.isFinished {
            scheduler.cancel(taskIdentifier: elfTask.id)
        }
        await scheduler.waitUntilIdle()
    }

    // MARK: Deleting and exporting

    @Test func deletingAScheduleDeletesItsPageAndItsWholeHistory() throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let schedule = makeSchedule(elfIdentifier: "main")
        let scheduleStore = ElfScheduleStore(home: home)
        try scheduleStore.save(schedule)
        let schedulePagePath = ElfHome.schedulePagePath(scheduleIdentifier: schedule.id)
        let pageWriter = ElfResultPageWriter(home: home)
        try pageWriter.apply(.add(sectionIdentifier: "prices", markdown: "a page only this schedule has"), pagePath: schedulePagePath, influencedBy: [])
        try pageWriter.apply(.replace(sectionIdentifier: "prices", markdown: "its second version"), pagePath: schedulePagePath, influencedBy: [])
        let historyURL = home.directory.appendingPathComponent(ElfHome.resultPageHistoryPath(forPagePath: schedulePagePath))
        #expect(FileManager.default.fileExists(atPath: historyURL.path))
        // The schedule store still lists only the schedule: the page and its history aren't read as schedules.
        #expect(scheduleStore.schedules().map(\.id) == [schedule.id])

        scheduleStore.delete(scheduleIdentifier: schedule.id)

        #expect(home.readResultPage(atPath: schedulePagePath) == nil)
        #expect(!FileManager.default.fileExists(atPath: historyURL.path))
        #expect(try !pageWriter.undoLastChange(pagePath: schedulePagePath))
    }

    @Test func aRunOfADeletedScheduleCantBringItsPageBack() async throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let schedule = makeSchedule(elfIdentifier: "main")
        let schedulePagePath = ElfHome.schedulePagePath(scheduleIdentifier: schedule.id)
        // No schedule file: it was deleted while its run was still working.
        #expect(throws: ElfResultPageEditError.pageOwnerGone) {
            try ElfResultPageWriter(home: home).apply(.add(sectionIdentifier: "prices", markdown: "120"), pagePath: schedulePagePath, influencedBy: [])
        }
        // Through the tool, as the run would call it.
        let runIdentifier = UUID()
        try ElfTaskStore(home: home).save(ElfTask(
            id: runIdentifier, elfIdentifier: "main", instruction: schedule.instruction,
            origin: .schedule(identifier: schedule.id, revision: 1)
        ))
        let runContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .task(taskIdentifier: runIdentifier),
            userUtterance: schedule.instruction,
            turnEffectLedger: ElfTurnEffectLedger()
        )
        runContext.resultPagePath = schedulePagePath
        let argumentsJSON = #"{"action":"add","section":"prices","markdown":"120"}"#
        let lateEdit = try await UpdateResultPageTool().run(argumentsJSON: argumentsJSON, context: runContext)
        #expect(lateEdit.isFailure)
        #expect(home.readResultPage(atPath: schedulePagePath) == nil)
        #expect(home.readResultPage(taskIdentifier: runIdentifier) == nil)
    }

    @Test func aRunWhoseScheduleIsDeletedMidRunReportsItsSummaryNotARemovedPage() async throws {
        let (elfManager, cleanUp) = try makeElfManager()
        defer { cleanUp() }
        let juniperHome = try #require(elfManager.elf(withIdentifier: "juniper")).home
        let schedule = makeSchedule()
        let scheduleStore = ElfScheduleStore(home: juniperHome)
        try scheduleStore.save(schedule)
        try ElfResultPageWriter(home: juniperHome).apply(
            .add(sectionIdentifier: "prices", markdown: "120"), pagePath: ElfHome.schedulePagePath(scheduleIdentifier: schedule.id), influencedBy: []
        )
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [finishCall("Ribeira is still cheapest.")])
        // The user deletes the schedule (and its page) while the run works.
        provider.beforeEachResponse = { scheduleStore.delete(scheduleIdentifier: schedule.id) }
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in provider })
        let scheduledRun = try scheduler.enqueue(
            elfIdentifier: "juniper", instruction: schedule.instruction, title: schedule.title,
            origin: .schedule(identifier: schedule.id, revision: schedule.revision)
        )
        await scheduler.waitUntilIdle()

        let finishedRun = try #require(scheduler.task(withIdentifier: scheduledRun.id))
        #expect(finishedRun.status == .done)
        #expect(finishedRun.resultPageChanges == nil)
        #expect(ElfTaskReportText.report(for: finishedRun, elfName: "Juniper") == "Juniper finished “Morning prices”: Ribeira is still cheapest.")
    }

    @Test func aSchedulesPageIsNeverExported() throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let schedule = makeSchedule(elfIdentifier: "main")
        try ElfScheduleStore(home: home).save(schedule)
        try ElfResultPageWriter(home: home).apply(
            .add(sectionIdentifier: "prices", markdown: "the schedule's own findings"),
            pagePath: ElfHome.schedulePagePath(scheduleIdentifier: schedule.id),
            influencedBy: []
        )
        let packageFiles = try ElfExporter.packageFiles(home: home, configuration: home.readConfiguration(), options: .init())
        #expect(!packageFiles.contains { $0.path.contains("page") || $0.path.contains("schedules") })
        #expect(!packageFiles.contains { String(decoding: $0.data, as: UTF8.self).contains("the schedule's own findings") })
    }

    // MARK: Where a task's page is

    @Test func aScheduledRunsPageIsItsSchedulesAndAChatTasksIsItsOwn() {
        let scheduleIdentifier = UUID()
        let scheduledRun = ElfTask(elfIdentifier: "juniper", instruction: "check prices", origin: .schedule(identifier: scheduleIdentifier, revision: 2))
        let chatTask = ElfTask(elfIdentifier: "juniper", instruction: "research hotels")
        #expect(ElfHome.resultPagePath(for: scheduledRun) == ".elfhub/schedules/\(scheduleIdentifier.uuidString).page.md")
        #expect(ElfHome.resultPagePath(for: chatTask) == ElfHome.resultPagePath(taskIdentifier: chatTask.id))
        #expect(ElfHome.scheduleIdentifierOfPage(atPath: ElfHome.resultPagePath(for: scheduledRun)) == scheduleIdentifier)
        #expect(ElfHome.scheduleIdentifierOfPage(atPath: ElfHome.resultPagePath(for: chatTask)) == nil)
    }

    @Test func theWorkerIsToldItsPageIsTheSchedulesKeptFromEarlierRuns() {
        let keptPage = ElfResultPage(sections: [ElfResultPageSection(identifier: "prices", markdown: "120", influencedBy: [])])
        let scheduleNote = ElfTaskScheduler.resultPageNote(for: keptPage, belongsToSchedule: true)
        #expect(scheduleNote.contains("your schedule's page"))
        #expect(scheduleNote.contains("prices"))
        #expect(scheduleNote.contains("in place"))
        let emptyScheduleNote = ElfTaskScheduler.resultPageNote(for: nil, belongsToSchedule: true)
        #expect(emptyScheduleNote.contains("your schedule's page is empty"))
        // A chat task's note is as before.
        #expect(ElfTaskScheduler.resultPageNote(for: keptPage, belongsToSchedule: false) == ElfTaskScheduler.resultPageNote(for: keptPage))
    }
}
