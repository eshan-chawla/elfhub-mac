//
//  ElfScheduleToolTests.swift
//  elfhubTests
//
//  The schedule tool: a reminder or schedule made only inside a turn with the
//  user and only from their own words, times resolved in code, refused when
//  the text holds a secret or a card, health or insurance number, and never
//  given to a background worker. On throwaway folders with a fixed clock.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
private final class DoubleScheduleFiring: ElfScheduleFiring {
    func fire(_ schedule: ElfSchedule, dueAt: Date?, secondsLate: TimeInterval?) async -> ElfScheduleFiringResult {
        .taskStarted(taskIdentifier: UUID())
    }
}

@MainActor
@Suite struct ElfScheduleToolTests {

    private static let toronto = TimeZone(identifier: "America/Toronto")!

    private static func torontoDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = toronto
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    /// 2027-03-13 10:00 EST, a Saturday; the clocks go forward the next day.
    private static let now = torontoDate(2027, 3, 13, 10, 0)

    @MainActor
    private struct Fixture {
        let elfManager: ElfManager
        let runner: ElfScheduleRunner
        let elfsDirectory: URL
        let conversationIdentifier = UUID()

        func tool(isForMainElf: Bool = true) -> ScheduleTool {
            ScheduleTool(
                scheduleRunner: runner,
                elfManager: elfManager,
                isForMainElf: isForMainElf,
                now: { ElfScheduleToolTests.now },
                timeZone: { ElfScheduleToolTests.toronto }
            )
        }

        func context(
            elf: Elf? = nil,
            origin: ElfChangeLogEntry.Origin? = nil,
            userUtterance: String,
            ledger: ElfTurnEffectLedger? = nil
        ) -> ElfToolContext {
            let contextElf = elf ?? elfManager.mainElf
            return ElfToolContext(
                elf: contextElf,
                changeLog: ElfChangeLog(home: contextElf.home),
                origin: origin ?? .turn(conversationIdentifier: conversationIdentifier),
                userUtterance: userUtterance,
                turnEffectLedger: ledger ?? ElfTurnEffectLedger()
            )
        }

        func run(_ tool: ScheduleTool, _ arguments: [String: Any], _ context: ElfToolContext) async throws -> ElfToolOutcome {
            let argumentsJSON = String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
            return try await tool.run(argumentsJSON: argumentsJSON, context: context)
        }
    }

    private func makeFixture() throws -> Fixture {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        try elfManager.createElf(identity: .init(name: "Juniper"))
        let elfTaskScheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in nil })
        let runner = ElfScheduleRunner(
            elfManager: elfManager,
            elfTaskScheduler: elfTaskScheduler,
            firing: DoubleScheduleFiring(),
            notificationPoster: RecordingNotificationPoster(),
            now: { Self.now },
            sleeper: { _ in }
        )
        return Fixture(elfManager: elfManager, runner: runner, elfsDirectory: elfsDirectory)
    }

    private static let callSamReminder: [String: Any] = [
        "action": "create", "kind": "reminder", "title": "Call Sam", "text": "call Sam",
        "repeat": "once", "day": "tomorrow", "time": "15:00",
    ]

    private static func shortIdentifier(in resultText: String) -> String {
        resultText.components(separatedBy: " id ").last?.components(separatedBy: ".").first ?? ""
    }

    // MARK: Creating

    @Test func aReminderIsMadeFromTheUsersWords() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.elfsDirectory) }
        let utterance = "tomorrow at 3, remind me to call Sam"
        let outcome = try await fixture.run(fixture.tool(), Self.callSamReminder, fixture.context(userUtterance: utterance))
        #expect(!outcome.isFailure)
        let storedSchedule = try #require(ElfScheduleStore(home: fixture.elfManager.mainElf.home).schedules().first)
        #expect(storedSchedule.timing == .once(Self.torontoDate(2027, 3, 14, 15, 0)))
        #expect(storedSchedule.createdFromUserWords == utterance)
        #expect(storedSchedule.originConversationIdentifier == fixture.conversationIdentifier)
        #expect(storedSchedule.elfIdentifier == "main")
        #expect(storedSchedule.kind == .reminder(text: "call Sam"))
        #expect(outcome.resultText.contains("next Sunday 14 March 2027 at 15:00 (America/Toronto)"))
        #expect(outcome.resultText.hasPrefix("scheduled “Call Sam” (once), next "))
    }

    private func makeSharedFolder(for fixture: Fixture, fileText: String) throws -> URL {
        let sharedFolder = fixture.elfsDirectory.deletingLastPathComponent().appendingPathComponent("shared-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedFolder, withIntermediateDirectories: true)
        try Data(fileText.utf8).write(to: sharedFolder.appendingPathComponent("notes.txt"))
        try fixture.elfManager.mainElf.home.writeFolderGrants([ElfFolderGrant(path: sharedFolder.path, allowsWriting: false)])
        return sharedFolder
    }

    @Test func aWatchIsMadeFromASharedFileOrAGivenPage() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.elfsDirectory) }
        let sharedFolder = try makeSharedFolder(for: fixture, fileText: "todo")
        defer { try? FileManager.default.removeItem(at: sharedFolder) }
        let fileOutcome = try await fixture.run(fixture.tool(), [
            "action": "create", "kind": "watch", "title": "Notes", "instruction": "tell me what's new",
            "file": sharedFolder.appendingPathComponent("notes.txt").path, "repeat": "daily", "time": "09:00",
        ], fixture.context(userUtterance: "every day at 9 watch my notes file"))
        #expect(!fileOutcome.isFailure)
        var mainElfConfiguration = fixture.elfManager.mainElf.home.readConfiguration()
        mainElfConfiguration.capabilities.webEnabled = true
        try fixture.elfManager.mainElf.home.writeConfiguration(mainElfConfiguration)
        let pageOutcome = try await fixture.run(fixture.tool(), [
            "action": "create", "kind": "watch", "title": "Price", "instruction": "tell me the price", "notify": "every_check",
            "url": "https://example.com/price", "repeat": "daily", "time": "09:00",
        ], fixture.context(userUtterance: "every day at 9 check https://example.com/price"))
        #expect(!pageOutcome.isFailure)
        let storedKinds = ElfScheduleStore(home: fixture.elfManager.mainElf.home).schedules().map(\.kind)
        #expect(storedKinds.contains(.watch(ElfScheduleWatch(
            target: .file(grantedFolderPath: sharedFolder.path, relativePath: "notes.txt"), notifiesOnlyWhenChanged: true
        ))))
        #expect(storedKinds.contains(.watch(ElfScheduleWatch(
            target: .page(url: URL(string: "https://example.com/price")!), notifiesOnlyWhenChanged: false
        ))))
    }

    @Test func aWatchOnAFileOutsideTheSharedFoldersIsRefused() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.elfsDirectory) }
        let outcome = try await fixture.run(fixture.tool(), [
            "action": "create", "kind": "watch", "title": "Notes", "instruction": "tell me what's new",
            "file": "/etc/hosts", "repeat": "daily", "time": "09:00",
        ], fixture.context(userUtterance: "every day at 9 watch /etc/hosts"))
        #expect(outcome.isFailure)
        #expect(outcome.resultText == ElfFolderTools.notGrantedMessage)
        #expect(ElfScheduleStore(home: fixture.elfManager.mainElf.home).schedules().isEmpty)
    }

    @Test func watchWordsWithAFileOrAddressCreateADailyNineAmWatch() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.elfsDirectory) }
        let sharedFolder = try makeSharedFolder(for: fixture, fileText: "todo")
        defer { try? FileManager.default.removeItem(at: sharedFolder) }
        let fileOutcome = try await fixture.run(fixture.tool(), [
            "action": "create", "kind": "watch", "title": "Notes", "instruction": "tell me what's new",
            "file": sharedFolder.appendingPathComponent("notes.txt").path, "repeat": "daily", "time": "09:00",
        ], fixture.context(userUtterance: "keep an eye on notes.txt"))
        #expect(!fileOutcome.isFailure)
        #expect(fileOutcome.resultText.contains("every day at 09:00"))
        var mainElfConfiguration = fixture.elfManager.mainElf.home.readConfiguration()
        mainElfConfiguration.capabilities.webEnabled = true
        try fixture.elfManager.mainElf.home.writeConfiguration(mainElfConfiguration)
        let pageOutcome = try await fixture.run(fixture.tool(), [
            "action": "create", "kind": "watch", "title": "Status", "instruction": "tell me what changed",
            "url": "https://example.com/status", "repeat": "daily", "time": "09:00",
        ], fixture.context(userUtterance: "watch https://example.com/status and tell me when it changes"))
        #expect(!pageOutcome.isFailure)
        #expect(pageOutcome.resultText.contains("every day at 09:00"))
    }

    @Test func watchWordsAloneDoNotCountAndOnlyAWatchGetsThem() async throws {
        #expect(!ElfScheduleRequest.asksForAWatch("watch a movie tonight"))
        #expect(!ElfScheduleRequest.asksForAWatch("what is notes.txt"))
        #expect(ElfScheduleRequest.asksForAWatch("let me know if https://example.com/a changes"))
        #expect(ElfTaskClassifier.shortcutKind(for: "watch https://example.com/status") == .quick)
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.elfsDirectory) }
        let utterance = "keep an eye on notes.txt"
        let reminderOutcome = try await fixture.run(fixture.tool(), Self.callSamReminder, fixture.context(userUtterance: utterance))
        #expect(reminderOutcome.isFailure)
        let taskOutcome = try await fixture.run(fixture.tool(), [
            "action": "create", "kind": "task", "title": "T", "instruction": "do it", "repeat": "daily", "time": "09:00",
        ], fixture.context(userUtterance: utterance))
        #expect(taskOutcome.isFailure)
        #expect(ElfScheduleStore(home: fixture.elfManager.mainElf.home).schedules().isEmpty)
    }

    @Test func tomorrowAt3IsNineteenHundredUTCAcrossTheClockChange() {
        let result = ElfScheduleTimingArguments.timing(
            repeatText: "once", dayText: "tomorrow", timeText: "15:00", inMinutes: nil, now: Self.now, timeZone: Self.toronto
        )
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(identifier: "UTC")!
        let expectedDate = utcCalendar.date(from: DateComponents(year: 2027, month: 3, day: 14, hour: 19, minute: 0))!
        #expect(result == .success(.once(expectedDate)))
    }

    @Test func noScheduleFromWordsThatDidntAskForOne() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.elfsDirectory) }
        let outcome = try await fixture.run(fixture.tool(), Self.callSamReminder, fixture.context(userUtterance: "summarise this page"))
        #expect(outcome.isFailure)
        #expect(outcome.resultText == "only the user can ask for a reminder or schedule, in their own words. if one would help, offer it.")
        #expect(ElfScheduleStore(home: fixture.elfManager.mainElf.home).schedules().isEmpty)
    }

    @Test func noScheduleOutsideTheUsersTurn() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.elfsDirectory) }
        let context = fixture.context(origin: .task(taskIdentifier: UUID()), userUtterance: "remind me tomorrow to call Sam")
        let outcome = try await fixture.run(fixture.tool(), Self.callSamReminder, context)
        #expect(outcome.isFailure)
        #expect(outcome.resultText == "schedules are made and changed only while the user is talking to you.")
        #expect(ElfScheduleStore(home: fixture.elfManager.mainElf.home).schedules().isEmpty)
    }

    @Test func theScheduleToolIsNeverABackgroundWorkersTool() {
        let fixture = try? makeFixture()
        defer { fixture.map { try? FileManager.default.removeItem(at: $0.elfsDirectory) } }
        let configuration = ElfConfiguration(identity: .init(name: "Pip"))
        let scheduleTool = fixture!.tool()
        #expect(!scheduleTool.isAvailable(for: .backgroundWorker(taskInstruction: "x"), configuration: configuration))
        #expect(scheduleTool.isAvailable(for: .mainForeground, configuration: configuration))
        #expect(scheduleTool.isAvailable(for: .sideElfForeground, configuration: configuration))
        let workerToolNames = ElfTaskScheduler.workerToolRegistry(session: ElfWorkerSession())
            .availableTools(for: .backgroundWorker(taskInstruction: "x"), configuration: configuration)
            .map(\.definition.name)
        #expect(!workerToolNames.contains("schedule"))
        #expect(ElfTaskScheduler.workerToolRegistry(session: ElfWorkerSession()).tool(named: "schedule") == nil)
    }

    // MARK: Timing

    @Test func aPastTimeIsRefused() {
        let result = ElfScheduleTimingArguments.timing(
            repeatText: "once", dayText: "today", timeText: "09:00", inMinutes: nil, now: Self.now, timeZone: Self.toronto
        )
        #expect(result == .failure(.inThePast(nowText: "10:00")))
        #expect(ElfScheduleTimingProblem.inThePast(nowText: "10:00").modelText == "that time has already passed (it's 10:00 now). ask the user when they meant.")
    }

    @Test func inMinutesMakesAOnceReminder() {
        let result = ElfScheduleTimingArguments.timing(
            repeatText: "once", dayText: nil, timeText: nil, inMinutes: 2, now: Self.now, timeZone: Self.toronto
        )
        #expect(result == .success(.once(Self.now.addingTimeInterval(120))))
    }

    @Test func weeklyNeedsAWeekday() {
        let result = ElfScheduleTimingArguments.timing(
            repeatText: "weekly", dayText: "tomorrow", timeText: "09:00", inMinutes: nil, now: Self.now, timeZone: Self.toronto
        )
        #expect(result == .failure(.weeklyNeedsAWeekday))
    }

    @Test func weeklyOnTuesday() {
        let result = ElfScheduleTimingArguments.timing(
            repeatText: "weekly", dayText: "Tuesday", timeText: "09:00", inMinutes: nil, now: Self.now, timeZone: Self.toronto
        )
        #expect(result == .success(.weekly(weekday: 3, hour: 9, minute: 0)))
    }

    @Test func aOnceScheduleGivenAWeekdayIsTheNextSuchWeekday() {
        // The 13th is a Saturday: 11:00 is still ahead today, 09:00 is next week.
        let laterToday = ElfScheduleTimingArguments.timing(
            repeatText: "once", dayText: "saturday", timeText: "11:00", inMinutes: nil, now: Self.now, timeZone: Self.toronto
        )
        #expect(laterToday == .success(.once(Self.torontoDate(2027, 3, 13, 11, 0))))
        let nextWeek = ElfScheduleTimingArguments.timing(
            repeatText: "once", dayText: "saturday", timeText: "09:00", inMinutes: nil, now: Self.now, timeZone: Self.toronto
        )
        #expect(nextWeek == .success(.once(Self.torontoDate(2027, 3, 20, 9, 0))))
    }

    @Test func badTimingArgumentsGiveTheirOwnProblems() {
        func timing(_ repeatText: String?, _ dayText: String?, _ timeText: String?) -> Result<ElfScheduleTiming, ElfScheduleTimingProblem> {
            ElfScheduleTimingArguments.timing(repeatText: repeatText, dayText: dayText, timeText: timeText, inMinutes: nil, now: Self.now, timeZone: Self.toronto)
        }
        #expect(timing("sometimes", nil, "09:00") == .failure(.unknownRepeat))
        #expect(timing("daily", nil, nil) == .failure(.missingTime))
        #expect(timing("daily", nil, "9am") == .failure(.unreadableTime))
        #expect(timing("daily", nil, "25:00") == .failure(.unreadableTime))
        #expect(timing("once", "someday", "09:00") == .failure(.unreadableDay))
        #expect(timing("once", "2027-02-30", "09:00") == .failure(.unreadableDay))
        #expect(timing("once", "2027-03-20", "09:00") == .success(.once(Self.torontoDate(2027, 3, 20, 9, 0))))
        #expect(timing("daily", nil, "08:30") == .success(.daily(hour: 8, minute: 30)))
        #expect(timing("weekdays", nil, "08:30") == .success(.weekdays(hour: 8, minute: 30)))
    }

    @Test func descriptionsAreFixedEnglish() {
        #expect(ElfScheduleDescription.timingWords(.once(Self.now)) == "once")
        #expect(ElfScheduleDescription.timingWords(.daily(hour: 8, minute: 0)) == "every day at 08:00")
        #expect(ElfScheduleDescription.timingWords(.weekdays(hour: 8, minute: 0)) == "weekdays at 08:00")
        #expect(ElfScheduleDescription.timingWords(.weekly(weekday: 3, hour: 9, minute: 0)) == "every Tuesday at 09:00")
        #expect(ElfScheduleDescription.nextRunText(Self.torontoDate(2027, 3, 14, 15, 0), timeZone: Self.toronto) == "Sunday 14 March 2027 at 15:00 (America/Toronto)")
    }

    // MARK: Who and what

    @Test func theMainElfCanScheduleWorkForAnotherElf() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.elfsDirectory) }
        let arguments: [String: Any] = [
            "action": "create", "kind": "task", "title": "Morning summary", "instruction": "summarise my notes",
            "repeat": "weekdays", "time": "08:00", "elf": "Juniper",
        ]
        let outcome = try await fixture.run(fixture.tool(), arguments, fixture.context(userUtterance: "every weekday at 8 have Juniper summarise my notes"))
        #expect(!outcome.isFailure)
        let juniper = try #require(fixture.elfManager.elf(withIdentifier: "juniper"))
        #expect(ElfScheduleStore(home: juniper.home).schedules().map(\.title) == ["Morning summary"])
        #expect(ElfScheduleStore(home: fixture.elfManager.mainElf.home).schedules().isEmpty)

        let mainProperties = fixture.tool(isForMainElf: true).definition.inputSchema["properties"] as? [String: Any]
        let sideProperties = fixture.tool(isForMainElf: false).definition.inputSchema["properties"] as? [String: Any]
        #expect(mainProperties?["elf"] != nil)
        #expect(sideProperties?["elf"] == nil)
    }

    @Test func aSideElfSchedulesOnlyForItselfAndSeesOnlyItsOwn() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.elfsDirectory) }
        let juniper = try #require(fixture.elfManager.elf(withIdentifier: "juniper"))
        _ = try await fixture.run(fixture.tool(), Self.callSamReminder, fixture.context(userUtterance: "remind me tomorrow to call Sam"))
        var juniperReminder = Self.callSamReminder
        juniperReminder["title"] = "Water plants"
        juniperReminder["text"] = "water the plants"
        juniperReminder["elf"] = "main"
        let created = try await fixture.run(
            fixture.tool(isForMainElf: false), juniperReminder,
            fixture.context(elf: juniper, userUtterance: "remind me tomorrow to water the plants")
        )
        #expect(!created.isFailure)
        #expect(ElfScheduleStore(home: juniper.home).schedules().map(\.title) == ["Water plants"])
        let sideList = try await fixture.run(fixture.tool(isForMainElf: false), ["action": "list"], fixture.context(elf: juniper, userUtterance: "what's scheduled"))
        #expect(sideList.resultText.contains("Water plants"))
        #expect(!sideList.resultText.contains("Call Sam"))
        let mainList = try await fixture.run(fixture.tool(), ["action": "list"], fixture.context(userUtterance: "what's scheduled"))
        #expect(mainList.resultText.contains("Water plants") && mainList.resultText.contains("Call Sam"))
    }

    @Test func pauseResumeDeleteAndRunNowNeedTheUsersWords() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.elfsDirectory) }
        let created = try await fixture.run(
            fixture.tool(),
            ["action": "create", "kind": "task", "title": "Morning summary", "instruction": "summarise my notes", "repeat": "daily", "time": "08:00"],
            fixture.context(userUtterance: "every morning at 8 summarise my notes")
        )
        let scheduleIdentifier = Self.shortIdentifier(in: created.resultText)
        let schedule = try #require(fixture.runner.schedule(withShortIdentifier: scheduleIdentifier))

        let listed = try await fixture.run(fixture.tool(), ["action": "list"], fixture.context(userUtterance: "ok"))
        #expect(listed.resultText.hasPrefix("- \(scheduleIdentifier) · task · “Morning summary” · every day at 08:00 · next "))

        let paused = try await fixture.run(fixture.tool(), ["action": "pause", "schedule": scheduleIdentifier], fixture.context(userUtterance: "pause my morning summary"))
        #expect(paused.resultText == "paused “Morning summary”.")
        #expect(fixture.runner.schedule(withIdentifier: schedule.id)?.isPaused == true)
        let pausedList = try await fixture.run(fixture.tool(), ["action": "list"], fixture.context(userUtterance: "ok"))
        #expect(pausedList.resultText.hasSuffix("· paused"))

        let ranWhilePaused = try await fixture.run(fixture.tool(), ["action": "run_now", "schedule": scheduleIdentifier], fixture.context(userUtterance: "run it now"))
        #expect(ranWhilePaused.resultText == "running “Morning summary” now.")
        #expect(fixture.runner.schedule(withIdentifier: schedule.id)?.isPaused == true)

        let resumed = try await fixture.run(fixture.tool(), ["action": "resume", "schedule": scheduleIdentifier], fixture.context(userUtterance: "resume it"))
        #expect(resumed.resultText.hasPrefix("resumed “Morning summary”, next "))

        let refusedDelete = try await fixture.run(fixture.tool(), ["action": "delete", "schedule": scheduleIdentifier], fixture.context(userUtterance: "ok"))
        #expect(refusedDelete.isFailure)
        #expect(fixture.runner.schedule(withIdentifier: schedule.id) != nil)

        let deleted = try await fixture.run(fixture.tool(), ["action": "delete", "schedule": scheduleIdentifier], fixture.context(userUtterance: "delete the morning summary"))
        #expect(deleted.resultText == "deleted “Morning summary”.")
        #expect(fixture.runner.schedule(withIdentifier: schedule.id) == nil)

        let unknown = try await fixture.run(fixture.tool(), ["action": "pause", "schedule": scheduleIdentifier], fixture.context(userUtterance: "pause it"))
        #expect(unknown.resultText == "there's no schedule with that id. call list to see them.")
    }

    @Test func aFallbackRestartDoesNotMakeTheScheduleTwice() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.elfsDirectory) }
        let ledger = ElfTurnEffectLedger()
        let utterance = "tomorrow at 3, remind me to call Sam"
        let firstOutcome = try await fixture.run(fixture.tool(), Self.callSamReminder, fixture.context(userUtterance: utterance, ledger: ledger))
        let secondOutcome = try await fixture.run(fixture.tool(), Self.callSamReminder, fixture.context(userUtterance: utterance, ledger: ledger))
        #expect(ElfScheduleStore(home: fixture.elfManager.mainElf.home).schedules().count == 1)
        #expect(firstOutcome.resultText == secondOutcome.resultText)
    }

    // MARK: What it won't keep

    @Test func aScheduleHoldingAKeyIsRefused() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.elfsDirectory) }
        var arguments = Self.callSamReminder
        arguments["text"] = "use sk-ant-api03-abcdefghijklmnopqrstuvwx to log in"
        let outcome = try await fixture.run(fixture.tool(), arguments, fixture.context(userUtterance: "remind me tomorrow to log in"))
        #expect(outcome.isFailure)
        #expect(outcome.resultText == "a schedule can't keep keys, passwords or card, health or insurance numbers. leave them out.")
        #expect(ElfScheduleStore(home: fixture.elfManager.mainElf.home).schedules().isEmpty)
    }

    @Test func aCardNumberInTheUsersSentenceIsRefused() {
        #expect(ElfScheduleTextCheck.holdsASecretOrPersonalNumber("remind me to pay with 4111 1111 1111 1111 tomorrow"))
    }

    @Test func phoneNumbersAndEmailsAreAllowed() async throws {
        #expect(!ElfScheduleTextCheck.holdsASecretOrPersonalNumber("remind me to call 416-555-0199 at 15:00"))
        #expect(!ElfScheduleTextCheck.holdsASecretOrPersonalNumber("remind me to email sam@example.com tomorrow"))
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.elfsDirectory) }
        var arguments = Self.callSamReminder
        arguments["title"] = "Call the clinic"
        arguments["text"] = "call 416-555-0199"
        arguments["time"] = "15:00"
        let phoneOutcome = try await fixture.run(fixture.tool(), arguments, fixture.context(userUtterance: "remind me to call 416-555-0199 tomorrow at 15:00"))
        #expect(!phoneOutcome.isFailure)
        arguments["title"] = "Email Sam"
        arguments["text"] = "email sam@example.com"
        let emailOutcome = try await fixture.run(fixture.tool(), arguments, fixture.context(userUtterance: "remind me to email sam@example.com tomorrow at 15:00"))
        #expect(!emailOutcome.isFailure)
    }

    @Test func ordinaryRemindersWithBasicOrWebAddressesAreAllowed() {
        for text in [
            "every morning remind me to do basic stretching",
            "finish the basic training module tomorrow",
            "every morning summarise https://www.nytimes.com/2026/12/13/world/europe/some-article.html",
            "every morning summarise https://docs.google.com/document/d/1A2b3C4d5E6f7G8h9I0jKlMnOpQrStUvWxYz/edit",
        ] {
            #expect(!ElfScheduleTextCheck.holdsASecretOrPersonalNumber(text), "\(text)")
        }
    }

    @Test func secretsAndPersonalNumbersAreStillRefused() {
        for text in [
            "use sk-ant-api03-abcdefghijklmnopqrstuvwx to log in",
            "remind me the password: hunter22",
            "remind me to pay with 4111 1111 1111 1111",
            "use Authorization: Bearer abcDEF1234567890ghiJKL",
        ] {
            #expect(ElfScheduleTextCheck.holdsASecretOrPersonalNumber(text), "\(text)")
        }
    }

    @Test func twoOneTimeRemindersInOneTurnStayTwo() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.elfsDirectory) }
        let ledger = ElfTurnEffectLedger()
        let utterance = "remind me to call Sam in 10 minutes and again in an hour"
        for minutes in [10, 60] {
            let arguments: [String: Any] = [
                "action": "create", "kind": "reminder", "title": "Call Sam", "text": "call Sam", "repeat": "once", "in_minutes": minutes,
            ]
            let outcome = try await fixture.run(fixture.tool(), arguments, fixture.context(userUtterance: utterance, ledger: ledger))
            #expect(!outcome.isFailure)
        }
        #expect(ElfScheduleStore(home: fixture.elfManager.mainElf.home).schedules().count == 2)
    }

    // MARK: The user's words

    @Test func theUsersWordsThatAskForASchedule() {
        for utterance in [
            "remind me to stretch", "set a reminder", "every weekday at 8 summarise my notes", "each morning, check the news",
            "every tuesday", "run it daily", "tomorrow, tell me the score", "in 10 minutes tell me", "at 3pm ping me", "at 15:30 ping me",
        ] {
            #expect(ElfScheduleRequest.userAskedForSchedule(userUtterance: utterance), "\(utterance)")
        }
        for utterance in ["summarise this page", "every airline is slow", "ok", "what's the weather"] {
            #expect(!ElfScheduleRequest.userAskedForSchedule(userUtterance: utterance), "\(utterance)")
        }
        #expect(ElfScheduleRequest.asksForAScheduleOutright("remind me tomorrow to call Sam"))
        #expect(!ElfScheduleRequest.asksForAScheduleOutright("tomorrow at 3 call Sam"))
        #expect(!ElfScheduleRequest.asksForAScheduleOutright("every airline"))
    }

    @Test func eachActionHasItsOwnVerbs() {
        #expect(ElfScheduleRequest.userWordsAllow(.pause, userUtterance: "hold the morning summary"))
        #expect(!ElfScheduleRequest.userWordsAllow(.pause, userUtterance: "ok"))
        #expect(ElfScheduleRequest.userWordsAllow(.resume, userUtterance: "turn it back on"))
        #expect(ElfScheduleRequest.userWordsAllow(.delete, userUtterance: "cancel that reminder"))
        for utterance in ["No, cancel it", "Never mind, cancel that reminder", "can't you just delete it?"] {
            #expect(ElfScheduleRequest.userWordsAllow(.delete, userUtterance: utterance), "\(utterance)")
        }
        #expect(ElfScheduleRequest.userWordsAllow(.pause, userUtterance: "no no, turn it off"))
        #expect(!ElfScheduleRequest.userWordsAllow(.delete, userUtterance: "ok"))
        #expect(ElfScheduleRequest.userWordsAllow(.runNow, userUtterance: "test it now"))
        #expect(ElfScheduleRequest.userWordsAllow(.list, userUtterance: "ok"))
    }
}
