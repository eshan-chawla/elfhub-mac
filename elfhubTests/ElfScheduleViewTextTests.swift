//
//  ElfScheduleViewTextTests.swift
//  elfhubTests
//
//  The words on the Scheduled card (timing, next and last-run lines, lateness)
//  and the edit sheet's draft, as pure values in en_GB with the Toronto zone.
//

import Foundation
import Testing
@testable import elfhub

@Suite struct ElfScheduleViewTextTests {

    private static let toronto = TimeZone(identifier: "America/Toronto")!
    private static let britishLocale = Locale(identifier: "en_GB")

    private static func torontoDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = toronto
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private static func schedule(
        timing: ElfScheduleTiming,
        isPaused: Bool = false,
        nextDueAt: Date? = nil
    ) -> ElfSchedule {
        ElfSchedule(
            elfIdentifier: "main",
            title: "Morning check",
            instruction: "Look at the inbox",
            kind: .task,
            timing: timing,
            timeZoneIdentifier: toronto.identifier,
            isPaused: isPaused,
            revision: 3,
            createdFromUserWords: "every weekday at 8",
            createdAt: torontoDate(2026, 12, 1),
            nextDueAt: nextDueAt
        )
    }

    private static func runRecord(_ outcome: ElfScheduleRunOutcome) -> ElfScheduleRunRecord {
        ElfScheduleRunRecord(
            id: UUID(),
            scheduleRevision: 3,
            dueAt: torontoDate(2026, 12, 14, 8, 0),
            recordedAt: torontoDate(2026, 12, 14, 8, 0),
            outcome: outcome,
            taskIdentifier: nil
        )
    }

    @Test func timingLinesReadNaturally() {
        // The zone suffix appears when the schedule's zone isn't the Mac's, so only the start is fixed here.
        #expect(ElfScheduleRowText.timingLine(for: Self.schedule(timing: .daily(hour: 8, minute: 0)), locale: Self.britishLocale)
            .hasPrefix("Every day at 08:00"))
        #expect(ElfScheduleRowText.timingLine(for: Self.schedule(timing: .weekdays(hour: 8, minute: 0)), locale: Self.britishLocale)
            .hasPrefix("Weekdays at 08:00"))
        #expect(ElfScheduleRowText.timingLine(for: Self.schedule(timing: .weekly(weekday: 3, hour: 9, minute: 0)), locale: Self.britishLocale)
            .hasPrefix("Every Tuesday at 09:00"))
        let onceLine = ElfScheduleRowText.timingLine(
            for: Self.schedule(timing: .once(Self.torontoDate(2026, 12, 15, 9, 30))),
            locale: Self.britishLocale
        )
        #expect(onceLine.hasPrefix("Once, "))
        #expect(onceLine.contains("09:30"))
    }

    @Test func timingLineNamesAZoneThatIsNotTheMacs() {
        let otherZoneIdentifier = TimeZone.current.identifier == "Pacific/Auckland" ? "Europe/London" : "Pacific/Auckland"
        var schedule = Self.schedule(timing: .daily(hour: 8, minute: 0))
        schedule.timeZoneIdentifier = otherZoneIdentifier
        #expect(ElfScheduleRowText.timingLine(for: schedule, locale: Self.britishLocale) == "Every day at 08:00 (\(otherZoneIdentifier) time)")
    }

    @Test func latenessIsShortAndRounded() {
        #expect(ElfScheduleRowText.lateness(secondsLate: 2_700) == "late by 45 min")
        #expect(ElfScheduleRowText.lateness(secondsLate: 7_500) == "late by 2 h 5 min")
        #expect(ElfScheduleRowText.lateness(secondsLate: 7_200) == "late by 2 h")
        #expect(ElfScheduleRowText.lateness(secondsLate: 86_400) == "late by 1 day")
        #expect(ElfScheduleRowText.lateness(secondsLate: 266_400) == "late by 3 days")
    }

    @Test func lastRunLinesSayWhatHappened() {
        func line(_ outcome: ElfScheduleRunOutcome) -> String {
            ElfScheduleRowText.lastRunLine(for: Self.runRecord(outcome), timeZone: Self.toronto, locale: Self.britishLocale)
        }
        #expect(line(.firedOnTime).hasSuffix(" · on time"))
        #expect(line(.firedLate(secondsLate: 2_700)).hasSuffix(" · late by 45 min"))
        #expect(line(.skipped(.missed)).hasSuffix(" · skipped: the Mac was asleep or elfhub was closed"))
        #expect(line(.skipped(.previousRunStillGoing)).hasSuffix(" · skipped: the last run was still going"))
        #expect(line(.skipped(.scheduleChangedBeforeStart)).hasSuffix(" · not started: the schedule changed"))
        #expect(line(.skipped(.pausedBeforeStart)).hasSuffix(" · not started: paused"))
        #expect(line(.skipped(.couldNotStart(reason: "no model"))).hasSuffix(" · couldn't start: no model"))
        #expect(line(.ranNow).hasPrefix("Run now "))
        #expect(line(.firedOnTime).contains("08:00"))
    }

    @Test func nextLineShowsPausedRunningAndDone() {
        let nextDueAt = Self.torontoDate(2026, 12, 15, 8, 0)
        let plannedSchedule = Self.schedule(timing: .daily(hour: 8, minute: 0), nextDueAt: nextDueAt)
        let nextLine = ElfScheduleRowText.nextLine(for: plannedSchedule, isRunning: false, locale: Self.britishLocale)
        #expect(nextLine.hasPrefix("Next "))
        #expect(nextLine.contains("08:00"))
        #expect(ElfScheduleRowText.nextLine(for: plannedSchedule, isRunning: true, locale: Self.britishLocale) == "Running now")

        let pausedSchedule = Self.schedule(timing: .daily(hour: 8, minute: 0), isPaused: true)
        #expect(ElfScheduleRowText.nextLine(for: pausedSchedule, isRunning: false, locale: Self.britishLocale) == "Paused")

        let finishedOnceSchedule = Self.schedule(timing: .once(Self.torontoDate(2026, 12, 14, 8, 0)), nextDueAt: nil)
        #expect(ElfScheduleRowText.nextLine(for: finishedOnceSchedule, isRunning: false, locale: Self.britishLocale) == "Done")
    }

    @Test func editingAWeekdayScheduleKeepsItsIdentityAndReplans() throws {
        let original = Self.schedule(timing: .weekdays(hour: 8, minute: 0), nextDueAt: Self.torontoDate(2026, 12, 15, 8, 0))
        var draft = ElfScheduleEditDraft(schedule: original)
        draft.hour = 9
        draft.minute = 0
        let edited = try draft.applied(to: original, now: Self.torontoDate(2026, 12, 14, 12, 0)).get()
        #expect(edited.timing == .weekdays(hour: 9, minute: 0))
        #expect(edited.id == original.id)
        #expect(edited.createdFromUserWords == original.createdFromUserWords)
        #expect(edited.revision == original.revision)
    }

    @Test func editingAOnceIntoThePastIsRefused() {
        let original = Self.schedule(timing: .once(Self.torontoDate(2026, 12, 20, 9, 0)))
        var draft = ElfScheduleEditDraft(schedule: original)
        draft.onceDay = Self.torontoDate(2026, 12, 14)
        draft.hour = 8
        draft.minute = 0
        let result = draft.applied(to: original, now: Self.torontoDate(2026, 12, 14, 12, 0))
        guard case .failure(.inThePast) = result else {
            Issue.record("Expected an in-the-past refusal, got \(result)")
            return
        }
    }

    // MARK: Watches

    private static func watchSchedule(target: ElfScheduleWatch.Target, notifiesOnlyWhenChanged: Bool = true) -> ElfSchedule {
        var watchSchedule = schedule(timing: .daily(hour: 8, minute: 0))
        watchSchedule.kind = .watch(ElfScheduleWatch(target: target, notifiesOnlyWhenChanged: notifiesOnlyWhenChanged))
        return watchSchedule
    }

    @Test func aWatchsLastRunSaysCheckedNoChange() {
        let sameDay = Self.torontoDate(2026, 12, 14, 18, 0)
        let nextDay = Self.torontoDate(2026, 12, 15, 9, 0)
        func line(_ outcome: ElfScheduleRunOutcome, now: Date) -> String {
            ElfScheduleRowText.lastRunLine(for: Self.runRecord(outcome), timeZone: Self.toronto, locale: Self.britishLocale, now: now)
        }
        #expect(line(.checkedNoChange, now: sameDay) == "Checked 08:00, no change")
        let earlierDayLine = line(.checkedNoChange, now: nextDay)
        #expect(earlierDayLine.hasPrefix("Checked ") && earlierDayLine.hasSuffix(", 08:00, no change") && earlierDayLine.contains("14"))
        let failedLine = line(.checkFailed(reason: "no text file there"), now: sameDay)
        #expect(failedLine.hasPrefix("Couldn't check ") && failedLine.hasSuffix(", 08:00: no text file there"))
    }

    @Test func aWatchsTimingLineNamesTheFileOrTheHost() {
        let fileWatch = Self.watchSchedule(target: .file(grantedFolderPath: "/Users/x/Documents", relativePath: "reports/report.csv"))
        #expect(ElfScheduleRowText.timingLine(for: fileWatch, locale: Self.britishLocale).hasPrefix("Checks report.csv · Every day at 08:00"))
        let pageWatch = Self.watchSchedule(target: .page(url: URL(string: "https://example.com/status")!))
        #expect(ElfScheduleRowText.timingLine(for: pageWatch, locale: Self.britishLocale).hasPrefix("Checks example.com · Every day at 08:00"))
    }

    @Test func editingTheNotifySettingKeepsTheWatch() throws {
        let target = ElfScheduleWatch.Target.page(url: URL(string: "https://example.com/status")!)
        let original = Self.watchSchedule(target: target, notifiesOnlyWhenChanged: true)
        var draft = ElfScheduleEditDraft(schedule: original)
        #expect(draft.isWatch)
        #expect(draft.notifiesOnlyWhenChanged)
        draft.notifiesOnlyWhenChanged = false
        draft.text = "tell me the price"
        let edited = try draft.applied(to: original, now: Self.torontoDate(2026, 12, 14, 12, 0)).get()
        #expect(edited.kind == .watch(ElfScheduleWatch(target: target, notifiesOnlyWhenChanged: false)))
        #expect(edited.instruction == "tell me the price")
        #expect(!ElfScheduleEditDraft(schedule: Self.schedule(timing: .daily(hour: 8, minute: 0))).isWatch)
    }
}
