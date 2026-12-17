//
//  ElfScheduleTests.swift
//  elfhubTests
//
//  Schedules: the planner keeps a wall-clock time across daylight-saving
//  changes, schedules and their run logs live in the elf's app-owned folder
//  (never exported), and files from older builds still load.
//

import Foundation
import Testing
@testable import elfhub

struct ElfScheduleTests {

    private let torontoTimeZone = TimeZone(identifier: "America/Toronto")!

    private func makeTemporaryHome() throws -> (home: ElfHome, cleanUp: () -> Void) {
        let homeDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true)
        let home = ElfHome(directory: homeDirectory)
        try home.createIfNeeded()
        return (home, { try? FileManager.default.removeItem(at: homeDirectory) })
    }

    private func makeSchedule(timing: ElfScheduleTiming = .daily(hour: 8, minute: 0)) -> ElfSchedule {
        ElfSchedule(
            elfIdentifier: "juniper",
            title: "Stretch",
            instruction: "Remind me to stretch",
            kind: .reminder(text: "Stretch"),
            timing: timing,
            timeZoneIdentifier: "America/Toronto"
        )
    }

    /// Parses an ISO 8601 UTC moment such as "2027-03-13T13:00:00Z".
    private func utcDate(_ isoText: String) -> Date {
        ISO8601DateFormatter().date(from: isoText)!
    }

    private func nextDueDate(after isoText: String, timing: ElfScheduleTiming) -> Date? {
        ElfSchedulePlanner.nextDueDate(after: utcDate(isoText), timing: timing, timeZone: torontoTimeZone)
    }

    @Test func dailyAtEightStaysAtEightAcrossSpringForward() {
        let afterDate = utcDate("2027-03-13T13:00:00Z")
        let nextDate = ElfSchedulePlanner.nextDueDate(after: afterDate, timing: .daily(hour: 8, minute: 0), timeZone: torontoTimeZone)
        #expect(nextDate == utcDate("2027-03-14T12:00:00Z"))
        #expect(nextDate!.timeIntervalSince(afterDate) == 23 * 3600)
        var torontoCalendar = Calendar(identifier: .gregorian)
        torontoCalendar.timeZone = torontoTimeZone
        #expect(torontoCalendar.component(.hour, from: nextDate!) == 8)
    }

    @Test func dailyAtEightStaysAtEightAcrossFallBack() {
        let afterDate = utcDate("2027-11-06T12:00:00Z")
        let nextDate = ElfSchedulePlanner.nextDueDate(after: afterDate, timing: .daily(hour: 8, minute: 0), timeZone: torontoTimeZone)
        #expect(nextDate == utcDate("2027-11-07T13:00:00Z"))
        #expect(nextDate!.timeIntervalSince(afterDate) == 25 * 3600)
    }

    @Test func aTimeSkippedBySpringForwardRunsAfterTheGap() {
        #expect(nextDueDate(after: "2027-03-14T05:00:00Z", timing: .daily(hour: 2, minute: 30)) == utcDate("2027-03-14T07:30:00Z"))
    }

    @Test func aTimeRepeatedByFallBackRunsOnce() {
        let firstRun = nextDueDate(after: "2027-11-07T04:00:00Z", timing: .daily(hour: 1, minute: 30))
        #expect(firstRun == utcDate("2027-11-07T05:30:00Z"))
        let secondRun = ElfSchedulePlanner.nextDueDate(after: firstRun!, timing: .daily(hour: 1, minute: 30), timeZone: torontoTimeZone)
        #expect(secondRun == utcDate("2027-11-08T06:30:00Z"))
    }

    @Test func weekdaysSkipTheWeekend() {
        #expect(nextDueDate(after: "2027-03-12T14:00:00Z", timing: .weekdays(hour: 8, minute: 0)) == utcDate("2027-03-15T12:00:00Z"))
    }

    @Test func aOnceDateIsDueOnceAndThenNever() {
        let dueDate = utcDate("2027-05-01T15:00:00Z")
        let timing = ElfScheduleTiming.once(dueDate)
        #expect(ElfSchedulePlanner.nextDueDate(after: dueDate.addingTimeInterval(-1), timing: timing, timeZone: torontoTimeZone) == dueDate)
        #expect(ElfSchedulePlanner.nextDueDate(after: dueDate, timing: timing, timeZone: torontoTimeZone) == nil)
    }

    @Test func weeklyLandsOnALeapDay() {
        let timing = ElfScheduleTiming.weekly(weekday: 3, hour: 9, minute: 0)
        let leapDayRun = nextDueDate(after: "2028-02-28T15:00:00Z", timing: timing)
        #expect(leapDayRun == utcDate("2028-02-29T14:00:00Z"))
        let followingRun = ElfSchedulePlanner.nextDueDate(after: leapDayRun!, timing: timing, timeZone: torontoTimeZone)
        #expect(followingRun == utcDate("2028-03-07T14:00:00Z"))
    }

    @Test func schedulesAreSavedInTheElfsAppFolderAndRoundTrip() throws {
        let (home, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        let elfScheduleStore = ElfScheduleStore(home: home)
        let schedule = makeSchedule()
        try elfScheduleStore.save(schedule)
        try elfScheduleStore.appendRunRecord(
            ElfScheduleRunRecord(id: UUID(), scheduleRevision: 1, dueAt: nil, recordedAt: Date(), outcome: .firedOnTime, taskIdentifier: nil),
            scheduleIdentifier: schedule.id
        )
        try Data("{}".utf8).write(to: elfScheduleStore.schedulesDirectory.appendingPathComponent("notes.json"))
        #expect(FileManager.default.fileExists(atPath: home.appDataDirectory.appendingPathComponent("schedules/\(schedule.id.uuidString).json").path))
        #expect(FileManager.default.fileExists(atPath: home.appDataDirectory.appendingPathComponent("schedules/\(schedule.id.uuidString).runs.jsonl").path))
        #expect(elfScheduleStore.schedules() == [schedule])
    }

    @Test func theRunLogKeepsTheNewest100AndSkipsADamagedLine() throws {
        let (home, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        let elfScheduleStore = ElfScheduleStore(home: home)
        let scheduleIdentifier = UUID()
        for revisionNumber in 1...105 {
            try elfScheduleStore.appendRunRecord(
                ElfScheduleRunRecord(id: UUID(), scheduleRevision: revisionNumber, dueAt: nil, recordedAt: Date(), outcome: .ranNow, taskIdentifier: nil),
                scheduleIdentifier: scheduleIdentifier
            )
        }
        let keptRunRecords = elfScheduleStore.runRecords(scheduleIdentifier: scheduleIdentifier)
        #expect(keptRunRecords.count == ElfScheduleStore.keptRunRecordCount)
        #expect(keptRunRecords.first?.scheduleRevision == 6)
        #expect(keptRunRecords.last?.scheduleRevision == 105)

        let runLogURL = elfScheduleStore.schedulesDirectory.appendingPathComponent("\(scheduleIdentifier.uuidString).runs.jsonl")
        let runLogHandle = try FileHandle(forWritingTo: runLogURL)
        try runLogHandle.seekToEnd()
        try runLogHandle.write(contentsOf: Data("not json at all\n".utf8))
        try runLogHandle.close()
        #expect(elfScheduleStore.runRecords(scheduleIdentifier: scheduleIdentifier).count == 100)
    }

    @Test func deletingAScheduleRemovesItsFiles() throws {
        let (home, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        let elfScheduleStore = ElfScheduleStore(home: home)
        let schedule = makeSchedule()
        try elfScheduleStore.save(schedule)
        try elfScheduleStore.appendRunRecord(
            ElfScheduleRunRecord(id: UUID(), scheduleRevision: 1, dueAt: nil, recordedAt: Date(), outcome: .ranNow, taskIdentifier: nil),
            scheduleIdentifier: schedule.id
        )
        elfScheduleStore.delete(scheduleIdentifier: schedule.id)
        #expect(elfScheduleStore.schedules().isEmpty)
        #expect(elfScheduleStore.runRecords(scheduleIdentifier: schedule.id).isEmpty)
        let remainingFileNames = (try? FileManager.default.contentsOfDirectory(atPath: elfScheduleStore.schedulesDirectory.path)) ?? []
        #expect(remainingFileNames.isEmpty)
    }

    @MainActor
    @Test func schedulesAreNeverExported() throws {
        let (home, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        try ElfScheduleStore(home: home).save(makeSchedule())
        let exportURL = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString).elf")
        defer { try? FileManager.default.removeItem(at: exportURL) }
        try ElfExporter.export(home: home, configuration: home.readConfiguration(), options: ElfExporter.Options(), chats: [], to: exportURL)
        let exportedText = String(decoding: try Data(contentsOf: exportURL), as: UTF8.self)
        #expect(!exportedText.contains("schedules/"))
        #expect(!exportedText.contains(".elfhub"))
    }

    @Test func aScheduleFileWithoutTheNewerFieldsLoads() throws {
        let olderScheduleJSON = """
        {"id":"6B1C5A3E-0000-4000-8000-000000000009","elfIdentifier":"juniper","title":"Stretch","instruction":"x",
         "kind":{"task":{}},"timing":{"daily":{"hour":8,"minute":0}},"timeZoneIdentifier":"America/Toronto",
         "createdFromUserWords":"every day","createdAt":0}
        """
        let decodedSchedule = try JSONDecoder().decode(ElfSchedule.self, from: Data(olderScheduleJSON.utf8))
        #expect(decodedSchedule.isPaused == false)
        #expect(decodedSchedule.revision == 1)
        #expect(decodedSchedule.originConversationIdentifier == nil)
        #expect(decodedSchedule.nextDueAt == nil)
    }

    @Test func aScheduleSavedBeforeThisChangeStillDecodes() throws {
        let (home, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        let elfScheduleStore = ElfScheduleStore(home: home)
        // Saved with the user's whole sentence and no hosts, as earlier builds did.
        let scheduleIdentifier = UUID()
        let olderScheduleJSON = """
        {"id":"\(scheduleIdentifier.uuidString)","elfIdentifier":"juniper","title":"Digest",
         "instruction":"summarise https://news.example.com/today","kind":{"task":{}},"timing":{"daily":{"hour":8,"minute":0}},
         "timeZoneIdentifier":"America/Toronto","isPaused":false,"revision":3,
         "createdFromUserWords":"every morning summarise news.example.com, call me on 416-555-0199","createdAt":0}
        """
        try FileManager.default.createDirectory(at: elfScheduleStore.schedulesDirectory, withIntermediateDirectories: true)
        let scheduleFileURL = elfScheduleStore.schedulesDirectory.appendingPathComponent("\(scheduleIdentifier.uuidString).json")
        try Data(olderScheduleJSON.utf8).write(to: scheduleFileURL)

        let decodedSchedule = try #require(elfScheduleStore.schedules().first)
        #expect(decodedSchedule.id == scheduleIdentifier)
        #expect(decodedSchedule.title == "Digest")
        #expect(decodedSchedule.revision == 3)
        // It names an address, but no host the user gave was kept, so its runs open none.
        #expect(decodedSchedule.allowedAddressHosts.isEmpty)
        #expect(elfScheduleStore.allowedAddressHosts(ofScheduleIdentifier: scheduleIdentifier).isEmpty)

        // Saved again, the user's sentence is gone.
        try elfScheduleStore.save(decodedSchedule)
        let savedAgainJSON = try String(contentsOf: scheduleFileURL, encoding: .utf8)
        #expect(!savedAgainJSON.contains("createdFromUserWords"))
        #expect(!savedAgainJSON.contains("416-555-0199"))
        #expect(elfScheduleStore.schedules() == [decodedSchedule])
    }
}
