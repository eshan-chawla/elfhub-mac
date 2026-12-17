//
//  ElfScheduleMissedTests.swift
//  elfhubTests
//
//  Reminders and watches never vanish: a reminder whose notification couldn't
//  be posted stays on the Scheduled card as missed until dismissed (and
//  survives a relaunch), a denied permission shows the notifications-off
//  notice, and a watch's first failed check in a row notifies once (an offline
//  read being retried doesn't count). Also the offline state an edit or a pause
//  clears. All on throwaway folders, a fake clock and the recording poster.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
private final class ScriptedWatchFiring: ElfScheduleFiring {
    var result: ElfScheduleFiringResult = .checkedNoChange
    private(set) var fireCount = 0

    func fire(_ schedule: ElfSchedule, dueAt: Date?, secondsLate: TimeInterval?) async -> ElfScheduleFiringResult {
        fireCount += 1
        return result
    }
}

@MainActor
private final class FakeClock {
    var currentDate: Date
    init(_ currentDate: Date) { self.currentDate = currentDate }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct ElfScheduleMissedTests {

    private static let newYork = TimeZone(identifier: "America/New_York")!

    private static func newYorkDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 8, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = newYork
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private static let dueTime = newYorkDate(2027, 3, 15, 9, 0)

    @MainActor
    private struct Fixture {
        let runner: ElfScheduleRunner
        let poster: RecordingNotificationPoster
        let scriptedFiring: ScriptedWatchFiring
        let clock: FakeClock
        let elfManager: ElfManager
        let elfTaskScheduler: ElfTaskScheduler
        let spokenReminderCount: () -> Int
        let reminderCounter: ReminderCounter
        let cleanUp: () -> Void

        var store: ElfScheduleStore { ElfScheduleStore(home: elfManager.elf(withIdentifier: "juniper")!.home) }

        /// The notices a fresh runner over the same folders reads.
        func makeRunnerAfterRelaunchLoadedNotices() -> [UUID: ElfScheduleUndeliveredNotice] {
            let runnerAfterRelaunch = makeRunnerAfterRelaunch()
            runnerAfterRelaunch.reload()
            return runnerAfterRelaunch.undeliveredNoticeByScheduleIdentifier
        }

        /// A second runner over the same folders: what the next launch of the app would see.
        func makeRunnerAfterRelaunch() -> ElfScheduleRunner {
            ElfScheduleRunner(
                elfManager: elfManager, elfTaskScheduler: elfTaskScheduler, firing: scriptedFiring, notificationPoster: poster,
                now: { clock.currentDate }, sleeper: { _ in }, workspaceNotificationCenter: NotificationCenter()
            )
        }
    }

    private final class ReminderCounter {
        var count = 0
        /// "spoken" and "post started", in the order they happened.
        var events: [String] = []
    }

    /// `usesRealFiring`: reminders go through `LiveElfScheduleFiring` and the poster; watches use the scripted double.
    private func makeFixture(usesRealFiring: Bool) throws -> Fixture {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        try elfManager.createElf(identity: .init(name: "Juniper"))
        let elfTaskScheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in nil })
        let poster = RecordingNotificationPoster()
        let scriptedFiring = ScriptedWatchFiring()
        let clock = FakeClock(Self.dueTime.addingTimeInterval(5))
        let reminderCounter = ReminderCounter()
        poster.onPostStarted = { reminderCounter.events.append("post started") }
        let firing: ElfScheduleFiring = usesRealFiring
            ? LiveElfScheduleFiring(
                elfManager: elfManager, elfTaskScheduler: elfTaskScheduler, notificationPoster: poster,
                presentReminder: { _ in
                    reminderCounter.count += 1
                    reminderCounter.events.append("spoken")
                }, now: { clock.currentDate }
            )
            : scriptedFiring
        let runner = ElfScheduleRunner(
            elfManager: elfManager, elfTaskScheduler: elfTaskScheduler, firing: firing, notificationPoster: poster,
            now: { clock.currentDate }, sleeper: { _ in }, workspaceNotificationCenter: NotificationCenter()
        )
        return Fixture(
            runner: runner, poster: poster, scriptedFiring: scriptedFiring, clock: clock, elfManager: elfManager,
            elfTaskScheduler: elfTaskScheduler, spokenReminderCount: { reminderCounter.count }, reminderCounter: reminderCounter,
            cleanUp: { try? FileManager.default.removeItem(at: elfsDirectory) }
        )
    }

    private static func makeReminder() -> ElfSchedule {
        makeReminder(timing: .daily(hour: 9, minute: 0), nextDueAt: dueTime)
    }

    private static func makeReminder(timing: ElfScheduleTiming, nextDueAt: Date?) -> ElfSchedule {
        ElfSchedule(
            elfIdentifier: "juniper", title: "Call Sam", instruction: "call Sam", kind: .reminder(text: "call Sam"),
            timing: timing, timeZoneIdentifier: newYork.identifier,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000), nextDueAt: nextDueAt
        )
    }

    private static func makeWatch(title: String = "Status page") -> ElfSchedule {
        ElfSchedule(
            elfIdentifier: "juniper", title: title, instruction: ElfScheduleDraft.defaultWatchInstruction,
            kind: .watch(ElfScheduleWatch(target: .page(url: URL(string: "https://example.com/status")!), notifiesOnlyWhenChanged: true)),
            timing: .daily(hour: 9, minute: 0), timeZoneIdentifier: newYork.identifier,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000), nextDueAt: dueTime
        )
    }

    private func advanceToTheNextDay(_ fixture: Fixture) {
        fixture.clock.currentDate = fixture.clock.currentDate.addingTimeInterval(86_400)
    }

    // MARK: The notifications-off notice

    @Test func aDeniedPermissionShowsTheNotificationsOffNotice() async throws {
        let fixture = try makeFixture(usesRealFiring: true)
        defer { fixture.cleanUp() }
        fixture.poster.permissionToReport = .denied
        #expect(fixture.runner.notificationsAreOff == false)
        await fixture.runner.refreshNotificationPermission()
        #expect(fixture.runner.notificationPermission == .denied)
        #expect(fixture.runner.notificationsAreOff)
        #expect(fixture.poster.permissionReadCount == 1)
    }

    @Test func theNoticeClearsOnceTheUserTurnsNotificationsOn() async throws {
        let fixture = try makeFixture(usesRealFiring: true)
        defer { fixture.cleanUp() }
        fixture.poster.permissionToReport = .denied
        await fixture.runner.refreshNotificationPermission()
        #expect(fixture.runner.notificationsAreOff)
        fixture.poster.permissionToReport = .allowed
        await fixture.runner.refreshNotificationPermission()
        #expect(fixture.runner.notificationsAreOff == false)
    }

    @Test func aPermissionNotYetDecidedShowsNoNoticeAndTheFirstScheduleStillAsks() async throws {
        let fixture = try makeFixture(usesRealFiring: true)
        defer { fixture.cleanUp() }
        fixture.poster.permissionToReport = .notDetermined
        await fixture.runner.refreshNotificationPermission()
        #expect(fixture.runner.notificationsAreOff == false)
        try fixture.runner.add(Self.makeReminder())
        #expect(fixture.poster.permissionRequestCount == 1)
    }

    @Test func theNoticeAndItsButtonAreWorded() {
        #expect(ElfScheduleNotificationsOffNotice.message == "Notifications are off for elfhub")
        #expect(ElfScheduleNotificationsOffNotice.buttonTitle == "Open System Settings")
        #expect(
            ElfScheduleNotificationsOffNotice.settingsURL(bundleIdentifier: "com.elfhub.os").absoluteString
                == "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.elfhub.os"
        )
        #expect(
            ElfScheduleNotificationsOffNotice.settingsURL(bundleIdentifier: nil).absoluteString
                == "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        )
    }

    // MARK: A reminder that couldn't be notified

    @Test func aReminderWhoseNotificationFailsIsMissedAndStillSpoken() async throws {
        let fixture = try makeFixture(usesRealFiring: true)
        defer { fixture.cleanUp() }
        let schedule = Self.makeReminder()
        try fixture.runner.add(schedule)
        fixture.poster.postResultToReturn = .notPosted

        await fixture.runner.lookNow()

        let notice = try #require(fixture.runner.undeliveredNoticeByScheduleIdentifier[schedule.id])
        #expect(notice.kind == .reminder)
        #expect(notice.dueAt == Self.dueTime)
        #expect(fixture.spokenReminderCount() == 1)
        #expect(ElfScheduleRowText.undeliveredLine(for: schedule, notice: notice) == "Missed: Call Sam")
    }

    @Test func aMissedReminderSurvivesARelaunch() async throws {
        let fixture = try makeFixture(usesRealFiring: true)
        defer { fixture.cleanUp() }
        let schedule = Self.makeReminder()
        try fixture.runner.add(schedule)
        fixture.poster.postResultToReturn = .notPosted
        await fixture.runner.lookNow()

        let runnerAfterRelaunch = fixture.makeRunnerAfterRelaunch()
        runnerAfterRelaunch.reload()
        #expect(runnerAfterRelaunch.undeliveredNoticeByScheduleIdentifier[schedule.id]?.kind == .reminder)
    }

    @Test func dismissingAMissedReminderClearsItEverywhere() async throws {
        let fixture = try makeFixture(usesRealFiring: true)
        defer { fixture.cleanUp() }
        let schedule = Self.makeReminder()
        try fixture.runner.add(schedule)
        fixture.poster.postResultToReturn = .notPosted
        await fixture.runner.lookNow()
        #expect(fixture.runner.undeliveredNoticeByScheduleIdentifier[schedule.id] != nil)

        fixture.runner.dismissUndeliveredNotice(scheduleIdentifier: schedule.id)

        #expect(fixture.runner.undeliveredNoticeByScheduleIdentifier[schedule.id] == nil)
        #expect(fixture.store.undeliveredNotice(scheduleIdentifier: schedule.id) == nil)
        #expect(fixture.makeRunnerAfterRelaunchLoadedNotices().isEmpty)
    }

    @Test func aDeliveredReminderIsNeverMissed() async throws {
        let fixture = try makeFixture(usesRealFiring: true)
        defer { fixture.cleanUp() }
        let schedule = Self.makeReminder()
        try fixture.runner.add(schedule)

        await fixture.runner.lookNow()

        #expect(fixture.poster.postedNotifications.count == 1)
        #expect(fixture.runner.undeliveredNoticeByScheduleIdentifier.isEmpty)
        #expect(fixture.store.undeliveredNotice(scheduleIdentifier: schedule.id) == nil)
    }

    @Test func aSavedScheduleFromAnOlderBuildLoadsWithNothingMissed() throws {
        let fixture = try makeFixture(usesRealFiring: true)
        defer { fixture.cleanUp() }
        let schedule = Self.makeReminder()
        try fixture.store.save(schedule)
        fixture.runner.reload()
        #expect(fixture.runner.schedules.count == 1)
        #expect(fixture.runner.undeliveredNoticeByScheduleIdentifier.isEmpty)
    }

    @Test func aFinishedOnceReminderWithAMissedNoticeIsNotForgottenAfterAWeek() async throws {
        let fixture = try makeFixture(usesRealFiring: true)
        defer { fixture.cleanUp() }
        let longAgo = Self.dueTime.addingTimeInterval(-30 * 86_400)
        let onceReminder = Self.makeReminder(timing: .once(longAgo), nextDueAt: nil)
        try fixture.store.save(onceReminder)
        let withoutNotice = Self.makeReminder(timing: .once(longAgo), nextDueAt: nil)
        try fixture.store.save(withoutNotice)
        try fixture.store.saveUndeliveredNotice(
            ElfScheduleUndeliveredNotice(kind: .reminder, dueAt: longAgo, recordedAt: longAgo), scheduleIdentifier: onceReminder.id
        )

        await fixture.runner.lookNow()

        #expect(fixture.runner.schedule(withIdentifier: onceReminder.id) != nil)
        #expect(fixture.runner.schedule(withIdentifier: withoutNotice.id) == nil)
    }

    @Test func deletingAScheduleDeletesItsMissedNotice() async throws {
        let fixture = try makeFixture(usesRealFiring: true)
        defer { fixture.cleanUp() }
        let schedule = Self.makeReminder()
        try fixture.runner.add(schedule)
        fixture.poster.postResultToReturn = .notPosted
        await fixture.runner.lookNow()

        fixture.runner.delete(scheduleIdentifier: schedule.id)

        #expect(fixture.runner.undeliveredNoticeByScheduleIdentifier.isEmpty)
        #expect(fixture.store.undeliveredNotice(scheduleIdentifier: schedule.id) == nil)
    }

    // MARK: A watch's first failed check

    @Test func aWatchesFirstFailedCheckNotifiesOnceAndTheSecondDoesNot() async throws {
        let fixture = try makeFixture(usesRealFiring: false)
        defer { fixture.cleanUp() }
        try fixture.runner.add(Self.makeWatch())
        fixture.scriptedFiring.result = .checkFailed(reason: "the page gave 500")

        await fixture.runner.lookNow()
        #expect(fixture.poster.postedNotifications.count == 1)
        #expect(fixture.poster.postedNotifications.first?.title == "Couldn't check Status page")

        advanceToTheNextDay(fixture)
        await fixture.runner.lookNow()
        #expect(fixture.scriptedFiring.fireCount == 2)
        #expect(fixture.poster.postedNotifications.count == 1)
    }

    @Test func aGoodCheckResetsTheStreakSoTheNextFailureNotifiesAgain() async throws {
        let fixture = try makeFixture(usesRealFiring: false)
        defer { fixture.cleanUp() }
        let watch = Self.makeWatch()
        try fixture.runner.add(watch)
        fixture.scriptedFiring.result = .checkFailed(reason: "the page gave 500")
        await fixture.runner.lookNow()
        #expect(fixture.poster.postedNotifications.count == 1)

        fixture.scriptedFiring.result = .checkedNoChange
        advanceToTheNextDay(fixture)
        await fixture.runner.lookNow()
        #expect(fixture.store.watchState(scheduleIdentifier: watch.id).consecutiveFailedCheckCount == nil)

        fixture.scriptedFiring.result = .checkFailed(reason: "the page gave 500")
        advanceToTheNextDay(fixture)
        await fixture.runner.lookNow()
        #expect(fixture.poster.postedNotifications.count == 2)
    }

    @Test func anOfflineReadBeingRetriedDoesNotNotifyUntilItsRetriesAreSpent() async throws {
        let fixture = try makeFixture(usesRealFiring: false)
        defer { fixture.cleanUp() }
        try fixture.runner.add(Self.makeWatch())
        fixture.scriptedFiring.result = .checkFailedOffline(reason: "offline")

        for _ in 1..<ElfScheduleRunner.mostOfflineWatchReadsInARow {
            await fixture.runner.lookNow()
            #expect(fixture.poster.attemptedNotifications.isEmpty)
            fixture.clock.currentDate = fixture.clock.currentDate.addingTimeInterval(ElfScheduleRunner.offlineWatchRetryDelayInSeconds + 1)
        }
        // The last try is the read that advances the watch: now it counts as failed.
        await fixture.runner.lookNow()
        #expect(fixture.poster.postedNotifications.count == 1)
    }

    @Test func aWatchFailureWhoseNotificationCannotBePostedIsRecordedAsMissed() async throws {
        let fixture = try makeFixture(usesRealFiring: false)
        defer { fixture.cleanUp() }
        let watch = Self.makeWatch()
        try fixture.runner.add(watch)
        fixture.poster.postResultToReturn = .notPosted
        fixture.scriptedFiring.result = .checkFailed(reason: "the page gave 500")

        await fixture.runner.lookNow()

        let notice = try #require(fixture.runner.undeliveredNoticeByScheduleIdentifier[watch.id])
        #expect(notice.kind == .watchCheckFailed)
        #expect(ElfScheduleRowText.undeliveredLine(for: watch, notice: notice) == "Missed: couldn't check Status page")
    }

    @Test func aFailedNotificationDoesNotKeepAWatchFromCountingTheStreak() async throws {
        let fixture = try makeFixture(usesRealFiring: false)
        defer { fixture.cleanUp() }
        let watch = Self.makeWatch()
        try fixture.runner.add(watch)
        fixture.poster.postResultToReturn = .notPosted
        fixture.scriptedFiring.result = .checkFailed(reason: "the page gave 500")
        await fixture.runner.lookNow()
        advanceToTheNextDay(fixture)
        await fixture.runner.lookNow()
        // One attempt for the streak's first failure, none for the second.
        #expect(fixture.poster.attemptedNotifications.count == 1)
        #expect(fixture.store.watchState(scheduleIdentifier: watch.id).consecutiveFailedCheckCount == 2)
    }

    // MARK: An edit or a pause forgets the offline retry

    private func makeOfflineRetryingWatch(_ fixture: Fixture) async throws -> ElfSchedule {
        let watch = Self.makeWatch()
        try fixture.runner.add(watch)
        fixture.scriptedFiring.result = .checkFailedOffline(reason: "offline")
        await fixture.runner.lookNow()
        let state = fixture.store.watchState(scheduleIdentifier: watch.id)
        #expect(state.consecutiveOfflineReadCount == 1)
        #expect(state.offlineRetryNotBefore == fixture.clock.currentDate.addingTimeInterval(ElfScheduleRunner.offlineWatchRetryDelayInSeconds))
        return watch
    }

    @Test func editingAWatchClearsItsOfflineRetry() async throws {
        let fixture = try makeFixture(usesRealFiring: false)
        defer { fixture.cleanUp() }
        let watch = try await makeOfflineRetryingWatch(fixture)

        var edited = try #require(fixture.runner.schedule(withIdentifier: watch.id))
        edited.title = "Renamed"
        try fixture.runner.update(edited)

        let state = fixture.store.watchState(scheduleIdentifier: watch.id)
        #expect(state.consecutiveOfflineReadCount == nil)
        #expect(state.offlineRetryNotBefore == nil)
    }

    @Test func pausingAWatchClearsItsOfflineRetry() async throws {
        let fixture = try makeFixture(usesRealFiring: false)
        defer { fixture.cleanUp() }
        let watch = try await makeOfflineRetryingWatch(fixture)

        try fixture.runner.setPaused(true, scheduleIdentifier: watch.id)

        let state = fixture.store.watchState(scheduleIdentifier: watch.id)
        #expect(state.consecutiveOfflineReadCount == nil)
        #expect(state.offlineRetryNotBefore == nil)
    }

    // MARK: X.S9 tidy-up

    @Test func aReminderIsSpokenBeforeItsNotificationIsPosted() async throws {
        let fixture = try makeFixture(usesRealFiring: true)
        defer { fixture.cleanUp() }
        try fixture.runner.add(Self.makeReminder())

        await fixture.runner.lookNow()

        #expect(fixture.reminderCounter.events == ["spoken", "post started"])
    }

    /// A folder where the notice's file should go: writing the notice over it throws, while the schedule itself still saves.
    private func blockTheMissedNoticeFile(_ fixture: Fixture, scheduleIdentifier: UUID) throws {
        let noticeFileURL = fixture.store.schedulesDirectory.appendingPathComponent("\(scheduleIdentifier.uuidString).missed.json")
        try FileManager.default.createDirectory(at: noticeFileURL, withIntermediateDirectories: true)
    }

    @Test func aMissedNoticeThatCouldNotBeSavedStaysOnTheCardAfterEveryReloadUntilDismissed() async throws {
        let fixture = try makeFixture(usesRealFiring: true)
        let schedule = Self.makeReminder()
        try fixture.runner.add(schedule)
        defer { fixture.cleanUp() }
        fixture.poster.postResultToReturn = .notPosted
        try blockTheMissedNoticeFile(fixture, scheduleIdentifier: schedule.id)

        await fixture.runner.lookNow()

        // The look ends with a reload from disk; the unsaved notice must survive it.
        #expect(fixture.runner.undeliveredNoticeByScheduleIdentifier[schedule.id]?.kind == .reminder)
        fixture.runner.reload()
        #expect(fixture.runner.undeliveredNoticeByScheduleIdentifier[schedule.id]?.kind == .reminder)

        fixture.runner.dismissUndeliveredNotice(scheduleIdentifier: schedule.id)
        #expect(fixture.runner.undeliveredNoticeByScheduleIdentifier[schedule.id] == nil)
        fixture.runner.reload()
        #expect(fixture.runner.undeliveredNoticeByScheduleIdentifier[schedule.id] == nil)
    }

    @Test func anUnsavedMissedNoticeIsDroppedWhenItsScheduleIsDeleted() async throws {
        let fixture = try makeFixture(usesRealFiring: true)
        let schedule = Self.makeReminder()
        try fixture.runner.add(schedule)
        defer { fixture.cleanUp() }
        fixture.poster.postResultToReturn = .notPosted
        try blockTheMissedNoticeFile(fixture, scheduleIdentifier: schedule.id)
        await fixture.runner.lookNow()

        fixture.runner.delete(scheduleIdentifier: schedule.id)

        #expect(fixture.runner.undeliveredNoticeByScheduleIdentifier.isEmpty)
    }

    @Test func aWatchFailureNoticeSaysItWillTryAgainOnlyWhenThereIsANextCheck() {
        let repeatingBody = ElfScheduleRunner.watchCheckFailedBody(for: Self.makeWatch())
        #expect(repeatingBody == "elfhub couldn't read what this watch looks at. It will try again at the next check.")

        var oneTimeWatch = Self.makeWatch()
        oneTimeWatch.timing = .once(Self.dueTime)
        let oneTimeBody = ElfScheduleRunner.watchCheckFailedBody(for: oneTimeWatch)
        #expect(oneTimeBody == "elfhub couldn't read what this watch looks at. It was a one-time watch, so it won't check again.")
    }

    @Test func aFailedFirstCheckPostsTheBodyThatFitsItsTiming() async throws {
        let fixture = try makeFixture(usesRealFiring: false)
        defer { fixture.cleanUp() }
        var oneTimeWatch = Self.makeWatch()
        oneTimeWatch.timing = .once(Self.dueTime)
        try fixture.runner.add(oneTimeWatch)
        fixture.scriptedFiring.result = .checkFailed(reason: "the page gave 500")

        await fixture.runner.lookNow()

        let notification = try #require(fixture.poster.attemptedNotifications.first)
        #expect(notification.body.contains("won't check again"))
        #expect(!notification.body.contains("try again"))
    }

    @Test func editingAWatchClearsItsFailedCheckStreak() async throws {
        let fixture = try makeFixture(usesRealFiring: false)
        defer { fixture.cleanUp() }
        let watch = Self.makeWatch()
        try fixture.runner.add(watch)
        fixture.scriptedFiring.result = .checkFailed(reason: "the page gave 500")
        await fixture.runner.lookNow()
        #expect(fixture.store.watchState(scheduleIdentifier: watch.id).consecutiveFailedCheckCount == 1)

        var edited = try #require(fixture.runner.schedule(withIdentifier: watch.id))
        edited.title = "Renamed"
        try fixture.runner.update(edited)

        #expect(fixture.store.watchState(scheduleIdentifier: watch.id).consecutiveFailedCheckCount == nil)
    }

    @Test func pausingAWatchClearsItsFailedCheckStreak() async throws {
        let fixture = try makeFixture(usesRealFiring: false)
        defer { fixture.cleanUp() }
        let watch = Self.makeWatch()
        try fixture.runner.add(watch)
        fixture.scriptedFiring.result = .checkFailed(reason: "the page gave 500")
        await fixture.runner.lookNow()
        #expect(fixture.store.watchState(scheduleIdentifier: watch.id).consecutiveFailedCheckCount == 1)

        try fixture.runner.setPaused(true, scheduleIdentifier: watch.id)

        #expect(fixture.store.watchState(scheduleIdentifier: watch.id).consecutiveFailedCheckCount == nil)
    }

    @Test func aReminderRunNowWhoseNotificationFailsIsMissedWithNoDueTime() async throws {
        let fixture = try makeFixture(usesRealFiring: true)
        defer { fixture.cleanUp() }
        let schedule = Self.makeReminder()
        try fixture.runner.add(schedule)
        fixture.poster.postResultToReturn = .notPosted

        _ = await fixture.runner.runNow(scheduleIdentifier: schedule.id)

        let notice = try #require(fixture.runner.undeliveredNoticeByScheduleIdentifier[schedule.id])
        #expect(notice.kind == .reminder)
        #expect(notice.dueAt == nil)
        #expect(fixture.store.undeliveredNotice(scheduleIdentifier: schedule.id) == notice)
        #expect(fixture.spokenReminderCount() == 1)
    }

    @Test func aScheduleDeletedWhileItsNotificationIsBeingPostedLeavesNoMissedFile() async throws {
        let fixture = try makeFixture(usesRealFiring: true)
        defer { fixture.cleanUp() }
        let schedule = Self.makeReminder()
        try fixture.runner.add(schedule)
        fixture.poster.postResultToReturn = .notPosted
        let runner = fixture.runner
        fixture.poster.onPostStarted = { runner.delete(scheduleIdentifier: schedule.id) }

        _ = await fixture.runner.runNow(scheduleIdentifier: schedule.id)

        #expect(fixture.store.undeliveredNotice(scheduleIdentifier: schedule.id) == nil)
        #expect(fixture.runner.undeliveredNoticeByScheduleIdentifier.isEmpty)
    }

    // MARK: The test host never starts a real network monitor

    @Test func aPathStatusThatDoesNotMonitorAlwaysAnswersSatisfied() {
        #expect(ElfNetworkPathStatus(startsMonitoring: false).isSatisfied)
    }

    // MARK: The edit sheet's watch words

    private static func makeEditableWatch(instruction: String) -> ElfSchedule {
        var watch = makeWatch()
        watch.instruction = instruction
        return watch
    }

    @Test func aWatchWhoseInstructionIsTheDefaultOpensItsFieldEmpty() {
        let draft = ElfScheduleEditDraft(schedule: Self.makeEditableWatch(instruction: ElfScheduleDraft.defaultWatchInstruction))
        #expect(draft.text.isEmpty)
        #expect(draft.isComplete)
    }

    @Test func aWatchWithItsOwnInstructionOpensItShown() {
        let draft = ElfScheduleEditDraft(schedule: Self.makeEditableWatch(instruction: "Summarise the new post"))
        #expect(draft.text == "Summarise the new post")
    }

    @Test func savingAWatchWithAnEmptyFieldStoresTheDefaultInstruction() throws {
        let original = Self.makeEditableWatch(instruction: "Summarise the new post")
        var draft = ElfScheduleEditDraft(schedule: original)
        draft.text = "   "
        #expect(draft.isComplete)
        let edited = try draft.applied(to: original, now: Self.dueTime.addingTimeInterval(-3_600)).get()
        #expect(edited.instruction == ElfScheduleDraft.defaultWatchInstruction)
    }

    @Test func aWatchNeedsOnlyANameToBeSavedButAReminderStillNeedsItsWords() {
        var watchDraft = ElfScheduleEditDraft(schedule: Self.makeEditableWatch(instruction: "x"))
        watchDraft.text = ""
        #expect(watchDraft.isComplete)
        watchDraft.title = ""
        #expect(watchDraft.isComplete == false)

        var reminderDraft = ElfScheduleEditDraft(schedule: Self.makeReminder())
        reminderDraft.text = ""
        #expect(reminderDraft.isComplete == false)
    }
}
