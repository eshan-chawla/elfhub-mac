//
//  ElfMorningBriefTests.swift
//  elfhubTests
//
//  The Morning brief template on the Scheduled card (W6): one click and a
//  time make an ordinary schedule for the main Elf, by hand, with elfhub's
//  own fixed instruction and no model call; the "Include Messages" tick is
//  off by default and never travels; a brief run is offered only tools that
//  read, plus its own page (no files, no changes, no sends, no screen, the
//  web only when the schedule allows it); and it is paused, edited and
//  deleted like any schedule. Throwaway folders only.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
private final class NeverCalledScheduleFiring: ElfScheduleFiring {
    private(set) var firedScheduleIdentifiers: [UUID] = []

    func fire(_ schedule: ElfSchedule, dueAt: Date?, secondsLate: TimeInterval?) async -> ElfScheduleFiringResult {
        firedScheduleIdentifiers.append(schedule.id)
        return .couldNotStart(reason: "not used")
    }
}

/// A tool that only stands in for one of the app's, by name and group.
private struct StandInBriefTool: ElfTool {
    let definition: LanguageModelToolDefinition
    let group: ElfToolGroup
    let resultFeedsBackToModel = true

    init(name: String, group: ElfToolGroup) {
        definition = LanguageModelToolDefinition(name: name, description: "", inputSchema: ["type": "object"])
        self.group = group
    }

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }
    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome { ElfToolOutcome(resultText: "none") }
}

@MainActor
struct ElfMorningBriefTests {

    private static let losAngeles = TimeZone(identifier: "America/Los_Angeles")!

    /// Monday 15 March 2027, 6:00 in Los Angeles.
    private static let mondayMorning: Date = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = losAngeles
        return calendar.date(from: DateComponents(year: 2027, month: 3, day: 15, hour: 6, minute: 0))!
    }()

    private func makeElfManager() throws -> (elfManager: ElfManager, cleanUp: () -> Void) {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        return (elfManager, { try? FileManager.default.removeItem(at: elfsDirectory) })
    }

    private func makeDraft(existingScheduleCount: Int = 0) -> ElfMorningBriefDraft {
        ElfMorningBriefDraft(
            elfIdentifier: ElfManager.mainElfIdentifier,
            timeZone: Self.losAngeles,
            now: Self.mondayMorning,
            existingScheduleCount: existingScheduleCount
        )
    }

    // MARK: One click and a time

    @Test func oneClickAndATimeMakeAnOrdinaryScheduleWithTheFixedInstructionAndNoModelCall() throws {
        let (elfManager, cleanUp) = try makeElfManager()
        defer { cleanUp() }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [])
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in provider })
        let firing = NeverCalledScheduleFiring()
        let runner = ElfScheduleRunner(
            elfManager: elfManager, elfTaskScheduler: scheduler, firing: firing, notificationPoster: RecordingNotificationPoster(),
            now: { Self.mondayMorning }, sleeper: { _ in }, workspaceNotificationCenter: NotificationCenter()
        )

        // The defaults are the one click: 7:30 on weekdays, Messages off.
        let draft = makeDraft()
        #expect(draft.hour == 7 && draft.minute == 30)
        #expect(draft.repeatChoice == .weekdays)
        #expect(!draft.includesMessages)

        let brief = try draft.validated().get()
        #expect(brief.elfIdentifier == ElfManager.mainElfIdentifier)
        #expect(brief.kind == .task, "an ordinary task schedule")
        #expect(brief.template == .morningBrief)
        #expect(brief.title == ElfMorningBrief.title)
        #expect(brief.instruction == ElfMorningBrief.instruction, "elfhub's own fixed words, never a model's")
        #expect(brief.timing == .weekdays(hour: 7, minute: 30))
        #expect(brief.timeZoneIdentifier == Self.losAngeles.identifier)
        #expect(brief.allowedAddressHosts.isEmpty)
        #expect(!brief.includesMessages)
        #expect(!brief.isPaused)

        try runner.add(brief)
        #expect(runner.schedules.map(\.id) == [brief.id])
        #expect(ElfScheduleStore(home: elfManager.mainElf.home).schedules().first?.template == .morningBrief)
        // Saved by hand: nothing was asked of a model, and nothing ran.
        #expect(provider.receivedRequests.isEmpty)
        #expect(scheduler.tasks.isEmpty)
        #expect(firing.firedScheduleIdentifiers.isEmpty)

        // Another time is the only other thing the user picks.
        var laterDraft = makeDraft()
        laterDraft.hour = 6
        laterDraft.minute = 45
        laterDraft.repeatChoice = .daily
        #expect(try laterDraft.validated().get().timing == .daily(hour: 6, minute: 45))
        #expect(try laterDraft.validated().get().instruction == ElfMorningBrief.instruction)

        // Limited like any schedule.
        #expect(makeDraft(existingScheduleCount: ElfScheduleRunner.maximumSchedulesPerElf).validated() == .failure(.tooManySchedules))
    }

    /// The model reads the instruction and the schedule saves and compares it: the same bytes in every language,
    /// so neither the instruction nor the saved name is in the string catalog.
    @Test func theInstructionAndSavedNameAreTheSameInEveryLanguage() throws {
        let catalog = try StringCatalogScanner.loadCatalog()
        let catalogKeys = Set(catalog.entries.map(\.key))
        #expect(!catalogKeys.contains("morning-brief.instruction"))
        #expect(!catalogKeys.contains("morning-brief.title"))
        #expect(!catalogKeys.contains(ElfMorningBrief.instruction))
        #expect(ElfMorningBrief.instruction.hasPrefix("Write today's morning brief on this schedule's page with update_result_page."))
        let instructionIsASCII = ElfMorningBrief.instruction.unicodeScalars.allSatisfy { $0.isASCII }
        #expect(instructionIsASCII, "English, as written in the source")
        #expect(ElfMorningBrief.title == "Morning brief")
        let savedBrief = try makeDraft().validated().get()
        #expect(savedBrief.instruction.utf8.elementsEqual(ElfMorningBrief.instruction.utf8))
        #expect(savedBrief.title == "Morning brief")
    }

    @Test func aScheduleFromAnOlderBuildHasNoTemplate() throws {
        let brief = try makeDraft().validated().get()
        var olderJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(brief)) as! [String: Any]
        olderJSON["template"] = nil
        let olderSchedule = try JSONDecoder().decode(ElfSchedule.self, from: JSONSerialization.data(withJSONObject: olderJSON))
        #expect(olderSchedule.template == nil)
    }

    // MARK: A template from a newer build

    @Test func aTemplateFromANewerBuildIsKeptAsWrittenAndNeverReadAsNone() throws {
        let brief = try makeDraft().validated().get()
        var newerJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(brief)) as! [String: Any]
        newerJSON["template"] = "eveningDigest"
        let newerSchedule = try JSONDecoder().decode(ElfSchedule.self, from: JSONSerialization.data(withJSONObject: newerJSON))
        // Never none: none would give its runs every tool an ordinary run gets.
        #expect(newerSchedule.template == .unrecognized("eveningDigest"))
        #expect(newerSchedule.template?.isRecognized == false)
        // Saved again (an edit, a pause) it keeps the newer build's word exactly.
        let savedAgainJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(newerSchedule)) as! [String: Any]
        #expect(savedAgainJSON["template"] as? String == "eveningDigest")
        #expect(try JSONDecoder().decode(ElfSchedule.self, from: JSONEncoder().encode(newerSchedule)).template == .unrecognized("eveningDigest"))
        // And the one this build knows is written as before.
        let briefJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(brief)) as! [String: Any]
        #expect(briefJSON["template"] as? String == "morningBrief")
        #expect(ElfScheduleTemplate(rawValue: "morningBrief") == .morningBrief)
        // The task keeps it the same way.
        var newerTask = ElfTask(elfIdentifier: "juniper", instruction: "x", scheduleTemplate: .unrecognized("eveningDigest"))
        newerTask.status = .queued
        #expect(try JSONDecoder().decode(ElfTask.self, from: JSONEncoder().encode(newerTask)).scheduleTemplate == .unrecognized("eveningDigest"))
    }

    @Test func aScheduleFromANewerTemplateIsRefusedWhenItFiresAndTheCardSaysWhy() async throws {
        let (elfManager, cleanUp) = try makeElfManager()
        defer { cleanUp() }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [])
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in provider })
        let firing = LiveElfScheduleFiring(
            elfManager: elfManager, elfTaskScheduler: scheduler, notificationPoster: RecordingNotificationPoster(), presentReminder: { _ in }
        )
        let runner = ElfScheduleRunner(
            elfManager: elfManager, elfTaskScheduler: scheduler, firing: firing, notificationPoster: RecordingNotificationPoster(),
            now: { Self.mondayMorning }, sleeper: { _ in }, workspaceNotificationCenter: NotificationCenter()
        )
        var newerSchedule = try makeDraft().validated().get()
        newerSchedule.template = .unrecognized("eveningDigest")
        try runner.add(newerSchedule)

        #expect(await firing.fire(newerSchedule, dueAt: nil, secondsLate: nil) == .couldNotStart(reason: ElfScheduleTemplate.madeByANewerElfhubReason))
        // A watch made from one is refused before anything is read.
        var newerWatch = newerSchedule
        newerWatch.kind = .watch(ElfScheduleWatch(target: .page(url: URL(string: "https://example.com/")!), notifiesOnlyWhenChanged: true))
        #expect(await firing.fire(newerWatch, dueAt: nil, secondsLate: nil) == .couldNotStart(reason: ElfScheduleTemplate.madeByANewerElfhubReason))

        // Recorded as skipped, with the reason on the card.
        let runRecord = try #require(await runner.runNow(scheduleIdentifier: newerSchedule.id))
        #expect(runRecord.outcome == .skipped(.couldNotStart(reason: ElfScheduleTemplate.madeByANewerElfhubReason)))
        #expect(ElfScheduleRowText.lastRunLine(for: runRecord, timeZone: Self.losAngeles, locale: Locale(identifier: "en_US"))
            .hasSuffix("couldn't start: made by a newer elfhub — update to run it"))
        #expect(ElfScheduleRowText.templateNote(for: newerSchedule) == "Made by a newer elfhub — update to run it")
        #expect(ElfScheduleRowText.templateNote(for: try makeDraft().validated().get()) == nil)
        #expect(scheduler.tasks.isEmpty)
        #expect(provider.receivedRequests.isEmpty)
    }

    @Test func aTaskFromANewerTemplateNeverRunsNorIsContinued() async throws {
        let (elfManager, cleanUp) = try makeElfManager()
        defer { cleanUp() }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("finish_task", ["summary": "done.", "files": [String]()])]),
        ])
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in provider })
        // A queued run, as a newer build left it.
        let queuedTask = try scheduler.enqueue(
            elfIdentifier: ElfManager.mainElfIdentifier, instruction: "a digest", title: "Digest",
            origin: .schedule(identifier: UUID(), revision: 1), scheduleTemplate: .unrecognized("eveningDigest")
        )
        await scheduler.waitUntilIdle()
        let refusedTask = try #require(scheduler.task(withIdentifier: queuedTask.id))
        #expect(refusedTask.status == .failed)
        #expect(refusedTask.failureReason == ElfScheduleTemplate.madeByANewerElfhubReason)
        #expect(provider.receivedRequests.isEmpty)
        // Nor can it be continued.
        #expect(throws: ElfTaskError.madeByANewerElfhub) {
            try scheduler.continueTaskFromTheWorkTab(taskIdentifier: queuedTask.id, typedFollowUp: "again")
        }
        #expect(provider.receivedRequests.isEmpty)
    }

    // MARK: The Messages tick

    @Test func theMessagesTickIsOffByDefaultAndNeverTravelsInAnExport() throws {
        let (elfManager, cleanUp) = try makeElfManager()
        defer { cleanUp() }
        #expect(!makeDraft().includesMessages)
        var tickedDraft = makeDraft()
        tickedDraft.includesMessages = true
        let tickedBrief = try tickedDraft.validated().get()
        #expect(tickedBrief.includesMessages)
        let mainHome = elfManager.mainElf.home
        try ElfScheduleStore(home: mainHome).save(tickedBrief)

        let packageFiles = try ElfExporter.packageFiles(
            home: mainHome, configuration: elfManager.mainElf.configuration, options: ElfExporter.Options()
        )
        #expect(!packageFiles.contains { $0.path.contains("schedules") || $0.path.contains(".elfhub") })
        #expect(!packageFiles.contains { packageFile in
            let packageText = String(decoding: packageFile.data, as: UTF8.self)
            return packageText.contains("includesMessages") || packageText.contains("morningBrief")
        })
        #expect(!ElfImporter.capabilitiesForImportedElf.isMessagesEnabled)
    }

    // MARK: What a brief run is offered

    private static let readOnlyConnectorTool: [String: Any] = [
        "name": "list_events",
        "description": "Lists today's events.",
        "inputSchema": ["type": "object", "properties": [:]],
        "annotations": ["readOnlyHint": true],
    ]

    private static let writingConnectorTool: [String: Any] = [
        "name": "send_email",
        "description": "Sends an email.",
        "inputSchema": ["type": "object", "properties": ["to": ["type": "string"]]],
        "annotations": ["readOnlyHint": false],
    ]

    private static let unmarkedConnectorTool: [String: Any] = [
        "name": "search_notes",
        "description": "Searches notes.",
        "inputSchema": ["type": "object", "properties": [:]],
    ]

    private static let standInOutsideTools: [ElfTool] = [
        StandInBriefTool(name: MacDataTools.findEventsToolName, group: .macData),
        StandInBriefTool(name: "change_calendar_event", group: .macData),
        StandInBriefTool(name: MacDataTools.findRemindersToolName, group: .macData),
        StandInBriefTool(name: "change_reminder", group: .macData),
        StandInBriefTool(name: ContactsAndMessagesTools.lookUpContactToolName, group: .macData),
        StandInBriefTool(name: ContactsAndMessagesTools.findMessagesToolName, group: .macData),
        StandInBriefTool(name: "web_search", group: .web),
        StandInBriefTool(name: "fetch_page", group: .web),
        StandInBriefTool(name: InspectPageTool.toolName, group: .web),
        StandInBriefTool(name: "list_user_folder", group: .userFolders),
        StandInBriefTool(name: "write_user_file", group: .userFolders),
        // A tool in the connectors group that isn't a connector's call never passes as one.
        StandInBriefTool(name: "pretend_connector", group: .connectors),
    ]

    /// The tools the first request of a brief's run is offered, fired from its schedule as the runner does.
    private func toolNamesOfferedToABriefRun(includesMessages: Bool, typedAddressHost: String? = nil) async throws -> Set<String> {
        let fixture = try ConnectorFixture(server: .modernServer(tools: [
            Self.readOnlyConnectorTool, Self.writingConnectorTool, Self.unmarkedConnectorTool,
        ]))
        defer { fixture.cleanUp() }
        _ = try await fixture.services.addServer(name: "Work", address: "https://connector.example.com/mcp", token: nil)
        let elfManager = fixture.elfManager
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("finish_task", ["summary": "done.", "files": [String]()])]),
        ])
        let scheduler = ElfTaskScheduler(
            elfManager: elfManager,
            languageModelProviderForWorker: { _ in provider },
            outsideToolsForElf: { elf, _ in
                Self.standInOutsideTools + ConnectorTools.tools(services: fixture.services, gate: fixture.gate, elf: elf)
            }
        )
        var briefDraft = makeDraft()
        briefDraft.includesMessages = includesMessages
        var brief = try briefDraft.validated().get()
        if let typedAddressHost { brief.allowedAddressHosts = [typedAddressHost] }
        try ElfScheduleStore(home: elfManager.mainElf.home).save(brief)

        let firing = LiveElfScheduleFiring(
            elfManager: elfManager, elfTaskScheduler: scheduler, notificationPoster: RecordingNotificationPoster(), presentReminder: { _ in }
        )
        guard case .taskStarted(let taskIdentifier) = await firing.fire(brief, dueAt: nil, secondsLate: nil) else {
            Issue.record("the brief didn't start a run")
            return []
        }
        #expect(scheduler.task(withIdentifier: taskIdentifier)?.scheduleTemplate == .morningBrief)
        await scheduler.waitUntilIdle()
        return Set(try #require(provider.receivedRequests.first).tools.map(\.name))
    }

    @Test func aBriefRunReadsAndWritesOnlyItsPage() async throws {
        let offeredToolNames = try await toolNamesOfferedToABriefRun(includesMessages: false)
        #expect(offeredToolNames == [
            "report_progress", "ask_user", "finish_task", UpdateResultPageTool.toolName,
            MacDataTools.findEventsToolName, MacDataTools.findRemindersToolName, ContactsAndMessagesTools.lookUpContactToolName,
            ElfMorningBrief.openTasksToolName,
            "work__list_events",
        ])
        // Spelled out: no files of its own, no changes, no sends, no screen, no web, no Messages without the tick.
        for refusedToolName in ElfFileTools.allTools.map(\.definition.name) + [
            "change_calendar_event", "change_reminder", "work__send_email", "work__search_notes", "pretend_connector",
            "request_screen", "hand_to_screen_agent", "kit", "web_search", "fetch_page", InspectPageTool.toolName,
            "list_user_folder", "write_user_file", ContactsAndMessagesTools.findMessagesToolName,
        ] {
            #expect(!offeredToolNames.contains(refusedToolName), "\(refusedToolName)")
        }
    }

    @Test func aBriefRunReadsMessagesOnlyWithTheTickAndTheWebOnlyWhenItsScheduleAllowsIt() async throws {
        let tickedToolNames = try await toolNamesOfferedToABriefRun(includesMessages: true)
        #expect(tickedToolNames.contains(ContactsAndMessagesTools.findMessagesToolName))
        #expect(!tickedToolNames.contains("web_search"))

        let toolNamesWithATypedAddress = try await toolNamesOfferedToABriefRun(includesMessages: false, typedAddressHost: "example.com")
        #expect(toolNamesWithATypedAddress.isSuperset(of: ["web_search", "fetch_page"]))
        #expect(!toolNamesWithATypedAddress.contains(InspectPageTool.toolName), "a page outline goes through the browser: never in a brief")
        #expect(!toolNamesWithATypedAddress.contains("write_user_file"))
    }

    @Test func theOpenTasksToolListsOnlyUnfinishedTasks() async throws {
        let (elfManager, cleanUp) = try makeElfManager()
        defer { cleanUp() }
        try elfManager.createElf(identity: .init(name: "Juniper"))
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("finish_task", ["summary": "booked.", "files": [String]()])]),
        ])
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in provider })
        try scheduler.enqueue(elfIdentifier: "juniper", instruction: "book the hotel", title: "Hotel")
        await scheduler.waitUntilIdle()
        let openTasksTool = ElfMorningBrief.OpenTasksTool(elfManager: elfManager, scheduler: scheduler)
        let toolContext = ElfToolContext(
            elf: elfManager.mainElf, changeLog: ElfChangeLog(home: elfManager.mainElf.home), origin: .task(taskIdentifier: UUID()),
            userUtterance: ElfMorningBrief.instruction, turnEffectLedger: ElfTurnEffectLedger()
        )
        #expect(try await openTasksTool.run(argumentsJSON: "{}", context: toolContext).resultText == "no open tasks.")
        #expect(!ElfToolsThatOnlyRead.mayChangeSomething(toolName: ElfMorningBrief.openTasksToolName, argumentsJSON: "{}"))
        #expect(openTasksTool.isAvailable(for: .backgroundWorker(taskInstruction: ""), configuration: elfManager.mainElf.configuration))
        #expect(!openTasksTool.isAvailable(for: .foreground, configuration: elfManager.mainElf.configuration))
    }

    // MARK: A brief left waiting

    /// A brief whose last run waits for the user's answer (a card or a
    /// question) skips the next one: the record and a notification say why.
    @Test func aBriefSkippedBehindOneWaitingForAnAnswerSaysSo() async throws {
        for (waitingRunDaysEarlier, expectedSentence) in [
            (1, "Yesterday's brief is waiting for your answer"),
            (3, "The last brief is waiting for your answer"),
        ] {
            let (elfManager, cleanUp) = try makeElfManager()
            defer { cleanUp() }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = Self.losAngeles
            let tuesdayAtSix = calendar.date(byAdding: .day, value: 1, to: Self.mondayMorning)!
            let tuesdayBriefTime = calendar.date(bySettingHour: 7, minute: 30, second: 0, of: tuesdayAtSix)!
            var currentDate = tuesdayAtSix
            let notificationPoster = RecordingNotificationPoster()
            let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in nil })
            let firing = NeverCalledScheduleFiring()
            let runner = ElfScheduleRunner(
                elfManager: elfManager, elfTaskScheduler: scheduler, firing: firing, notificationPoster: notificationPoster,
                now: { currentDate }, sleeper: { _ in }, workspaceNotificationCenter: NotificationCenter()
            )
            var briefDraft = makeDraft()
            briefDraft.now = tuesdayAtSix
            briefDraft.repeatChoice = .daily
            let brief = try briefDraft.validated().get()
            try runner.add(brief)

            // An earlier run still waits for the user's answer.
            var waitingRun = ElfTask(
                elfIdentifier: ElfManager.mainElfIdentifier, instruction: brief.instruction, title: brief.title,
                origin: .schedule(identifier: brief.id, revision: brief.revision), scheduleTemplate: .morningBrief,
                createdAt: calendar.date(byAdding: .day, value: -waitingRunDaysEarlier, to: tuesdayBriefTime)!
            )
            waitingRun.status = .needsInput
            waitingRun.pendingQuestion = "May I call work__list_events?"
            try ElfTaskStore(home: elfManager.mainElf.home).save(waitingRun)
            scheduler.loadTasksAndResumeInterruptedOnes()

            currentDate = tuesdayBriefTime.addingTimeInterval(60)
            await runner.lookNow()

            #expect(firing.firedScheduleIdentifiers.isEmpty)
            let runRecords = ElfScheduleStore(home: elfManager.mainElf.home).runRecords(scheduleIdentifier: brief.id)
            #expect(runRecords.map(\.outcome) == [.skipped(.previousRunWaitsForYourAnswer(sentence: expectedSentence))])
            let lastRunLine = ElfScheduleRowText.lastRunLine(for: try #require(runRecords.first), timeZone: Self.losAngeles, locale: Locale(identifier: "en_US"))
            #expect(lastRunLine.hasSuffix("skipped: \(expectedSentence)"))
            #expect(notificationPoster.attemptedNotifications.count == 1)
            #expect(notificationPoster.attemptedNotifications.first?.body.hasPrefix(expectedSentence) == true)
            #expect(notificationPoster.attemptedNotifications.first?.route == .elfWork(elfIdentifier: ElfManager.mainElfIdentifier))
        }
    }

    /// The open tasks a brief lists are its own Elf's only, and carry their
    /// marks into its run; a task with Messages ticked keeps its words out of
    /// a brief without the tick.
    @Test func theOpenTasksToolCarriesTheListedTasksMarksAndHidesMessagesTasksWithoutTheTick() async throws {
        for briefIncludesMessages in [false, true] {
            let (elfManager, cleanUp) = try makeElfManager()
            defer { cleanUp() }
            try elfManager.createElf(identity: .init(name: "Juniper"))
            let juniperHome = try #require(elfManager.elf(withIdentifier: "juniper")).home
            let mainHome = elfManager.mainElf.home
            var juniperOwnTask = ElfTask(elfIdentifier: "juniper", instruction: "plan the garden", title: "Garden plan")
            juniperOwnTask.status = .needsInput
            juniperOwnTask.pendingQuestion = "Tulips or roses?"
            try ElfTaskStore(home: juniperHome).save(juniperOwnTask)
            var webTask = ElfTask(elfIdentifier: ElfManager.mainElfIdentifier, instruction: "compare hotel prices", title: "Hotel prices")
            webTask.status = .needsInput
            webTask.pendingQuestion = "Which dates?"
            webTask.influencedBy = [.web, .connector]
            var messagesTask = ElfTask(elfIdentifier: ElfManager.mainElfIdentifier, instruction: "answer Sam", title: "Reply to Sam", includesMessages: true)
            messagesTask.status = .needsInput
            messagesTask.pendingQuestion = "Sam asks about the lease: say yes?"
            messagesTask.influencedBy = [.macData]
            try ElfTaskStore(home: mainHome).save(webTask)
            try ElfTaskStore(home: mainHome).save(messagesTask)
            var briefRun = ElfTask(
                elfIdentifier: ElfManager.mainElfIdentifier, instruction: ElfMorningBrief.instruction, title: ElfMorningBrief.title,
                includesMessages: briefIncludesMessages, scheduleTemplate: .morningBrief
            )
            briefRun.status = .needsInput
            try ElfTaskStore(home: elfManager.mainElf.home).save(briefRun)
            let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in nil })
            scheduler.loadTasksAndResumeInterruptedOnes()

            let toolContext = ElfToolContext(
                elf: elfManager.mainElf, changeLog: ElfChangeLog(home: elfManager.mainElf.home), origin: .task(taskIdentifier: briefRun.id),
                userUtterance: ElfMorningBrief.instruction, turnEffectLedger: ElfTurnEffectLedger()
            )
            let listing = try await ElfMorningBrief.OpenTasksTool(elfManager: elfManager, scheduler: scheduler)
                .run(argumentsJSON: "{}", context: toolContext).resultText
            #expect(listing.contains("Hotel prices") && listing.contains("Which dates?"))
            #expect(!listing.contains(ElfMorningBrief.title), "never its own run")
            #expect(!listing.contains("Garden plan") && !listing.contains("Tulips"), "never another Elf's session")
            #expect(toolContext.influencedBy.isSuperset(of: [.file, .web, .connector, .macData]))
            if briefIncludesMessages {
                #expect(listing.contains("Reply to Sam") && listing.contains("the lease"))
            } else {
                #expect(!listing.contains("Reply to Sam"))
                #expect(!listing.contains("lease"))
                #expect(listing.contains("a task that reads Messages"))
            }
        }
    }

    // MARK: One per Elf

    @Test func anElfHasOneMorningBriefAndTheButtonFindsIt() throws {
        let brief = try makeDraft().validated().get()
        let ordinarySchedule = ElfSchedule(
            elfIdentifier: ElfManager.mainElfIdentifier, title: "Prices", instruction: "check prices", kind: .task,
            timing: .daily(hour: 8, minute: 0), timeZoneIdentifier: Self.losAngeles.identifier
        )
        #expect(ElfMorningBrief.existingBrief(among: [ordinarySchedule], elfIdentifier: ElfManager.mainElfIdentifier) == nil)
        #expect(ElfMorningBrief.existingBrief(among: [ordinarySchedule, brief], elfIdentifier: ElfManager.mainElfIdentifier)?.id == brief.id)
        #expect(ElfMorningBrief.existingBrief(among: [brief], elfIdentifier: "juniper") == nil)
        // A second one is refused even if the sheet is reached.
        var secondDraft = makeDraft()
        secondDraft.hasMorningBriefAlready = true
        #expect(secondDraft.validated() == .failure(.morningBriefAlreadyExists))
        #expect(ElfScheduleDraftError.morningBriefAlreadyExists.message == "This Elf already has a Morning brief. Edit it instead.")
    }

    // MARK: Like any schedule

    @Test func aBriefIsPausedEditedAndDeletedLikeAnySchedule() async throws {
        let (elfManager, cleanUp) = try makeElfManager()
        defer { cleanUp() }
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in nil })
        let firing = NeverCalledScheduleFiring()
        var currentDate = Self.mondayMorning
        let runner = ElfScheduleRunner(
            elfManager: elfManager, elfTaskScheduler: scheduler, firing: firing, notificationPoster: RecordingNotificationPoster(),
            now: { currentDate }, sleeper: { _ in }, workspaceNotificationCenter: NotificationCenter()
        )
        let brief = try makeDraft().validated().get()
        try runner.add(brief)

        // Paused: its 7:30 passes and nothing runs.
        try runner.setPaused(true, scheduleIdentifier: brief.id)
        #expect(runner.schedules.first?.isPaused == true)
        currentDate = Self.mondayMorning.addingTimeInterval(2 * 3600)
        await runner.lookNow()
        #expect(firing.firedScheduleIdentifiers.isEmpty)

        // Edited by hand like any schedule: still a brief, with the same fixed words.
        try runner.setPaused(false, scheduleIdentifier: brief.id)
        var editDraft = ElfScheduleEditDraft(schedule: try #require(runner.schedules.first))
        editDraft.hour = 8
        editDraft.minute = 0
        try runner.update(try editDraft.applied(to: try #require(runner.schedules.first), now: currentDate).get())
        let editedBrief = try #require(runner.schedules.first)
        #expect(editedBrief.template == .morningBrief)
        #expect(editedBrief.instruction == ElfMorningBrief.instruction)
        #expect(editedBrief.timing == .weekdays(hour: 8, minute: 0))

        // Deleted: gone with its page.
        let mainHome = elfManager.mainElf.home
        let pagePath = ElfHome.schedulePagePath(scheduleIdentifier: brief.id)
        try ElfResultPageWriter(home: mainHome).apply(.add(sectionIdentifier: "today", markdown: "Standup at 9"), pagePath: pagePath, influencedBy: [])
        #expect(mainHome.readResultPage(atPath: pagePath) != nil)
        runner.delete(scheduleIdentifier: brief.id)
        #expect(runner.schedules.isEmpty)
        #expect(ElfScheduleStore(home: mainHome).schedules().isEmpty)
        #expect(mainHome.readResultPage(atPath: pagePath) == nil)
        #expect(firing.firedScheduleIdentifiers.isEmpty)
    }
}
