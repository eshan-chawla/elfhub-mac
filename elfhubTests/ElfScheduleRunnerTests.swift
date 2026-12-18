//
//  ElfScheduleRunnerTests.swift
//  elfhubTests
//
//  The schedule runner: what is due at a moment (one late run after downtime,
//  the rest recorded as skipped, none while the last run still goes), the
//  look that applies it (next time saved before firing, never twice at once),
//  Run now, edits, pausing, and the loop that sleeps at most a minute and
//  looks again on wake. All on throwaway folders, a fake clock and a double.
//

import Foundation
import AppKit
import Testing
@testable import elfhub

@MainActor
private final class RecordingScheduleFiring: ElfScheduleFiring {
    struct FiredCall: Equatable {
        let scheduleIdentifier: UUID
        let dueAt: Date?
        let secondsLate: TimeInterval?
    }

    var firedCalls: [FiredCall] = []
    var result: ElfScheduleFiringResult = .taskStarted(taskIdentifier: UUID())
    /// Read at the moment of firing, to prove the next time was saved first.
    var onFire: ((ElfSchedule) -> Void)?
    /// Yields once per firing, so a test can wait for a firing instead of the clock.
    let firedCallSignal: AsyncStream<Void>
    private let firedCallSignalContinuation: AsyncStream<Void>.Continuation

    init() {
        (firedCallSignal, firedCallSignalContinuation) = AsyncStream.makeStream(of: Void.self)
    }

    func fire(_ schedule: ElfSchedule, dueAt: Date?, secondsLate: TimeInterval?) async -> ElfScheduleFiringResult {
        onFire?(schedule)
        firedCalls.append(FiredCall(scheduleIdentifier: schedule.id, dueAt: dueAt, secondsLate: secondsLate))
        firedCallSignalContinuation.yield()
        // A real firing waits on the model or the notification center.
        await Task.yield()
        return result
    }
}

@MainActor
private final class FakeClock {
    var currentDate: Date
    init(_ currentDate: Date) { self.currentDate = currentDate }
}

@MainActor
// The signal waits below have no clock; the limit makes a signal that never comes fail the test instead of hanging the run.
@Suite(.timeLimit(.minutes(1))) struct ElfScheduleRunnerTests {

    private static let newYork = TimeZone(identifier: "America/New_York")!

    private static func newYorkDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 8, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = newYork
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private static func makeSchedule(
        elfIdentifier: String = "juniper",
        timing: ElfScheduleTiming = .daily(hour: 8, minute: 0),
        nextDueAt: Date?,
        isPaused: Bool = false,
        kind: ElfScheduleKind = .task
    ) -> ElfSchedule {
        ElfSchedule(
            elfIdentifier: elfIdentifier,
            title: "Morning check",
            instruction: "check the weather",
            kind: kind,
            timing: timing,
            timeZoneIdentifier: newYork.identifier,
            isPaused: isPaused,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            nextDueAt: nextDueAt
        )
    }

    @MainActor
    private struct Fixture {
        let runner: ElfScheduleRunner
        let firing: RecordingScheduleFiring
        let clock: FakeClock
        let elfManager: ElfManager
        let elfTaskScheduler: ElfTaskScheduler
        let notificationCenter: NotificationCenter
        let cleanUp: () -> Void

        func store(forElf elfIdentifier: String = "juniper") -> ElfScheduleStore {
            ElfScheduleStore(home: elfManager.elf(withIdentifier: elfIdentifier)!.home)
        }
    }

    private func makeFixture(
        now: Date,
        sleeper: @escaping (TimeInterval) async -> Void = { _ in },
        networkWait: FakeNetworkWait? = nil
    ) throws -> Fixture {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        try elfManager.createElf(identity: .init(name: "Juniper"))
        try elfManager.createElf(identity: .init(name: "Atlas"))
        let elfTaskScheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in nil })
        let firing = RecordingScheduleFiring()
        let clock = FakeClock(now)
        let networkWaitToUse = networkWait ?? FakeNetworkWait(networkIsAlreadyBack: true)
        let notificationCenter = NotificationCenter()
        let runner = ElfScheduleRunner(
            elfManager: elfManager,
            elfTaskScheduler: elfTaskScheduler,
            firing: firing,
            notificationPoster: RecordingNotificationPoster(),
            now: { clock.currentDate },
            sleeper: sleeper,
            workspaceNotificationCenter: notificationCenter,
            // Without a fake the network is simply there, so a wake look never waits.
            waitForNetwork: networkWaitToUse.waitForNetwork,
            networkWaitTimeout: networkWaitToUse.networkWaitTimeout
        )
        return Fixture(
            runner: runner,
            firing: firing,
            clock: clock,
            elfManager: elfManager,
            elfTaskScheduler: elfTaskScheduler,
            notificationCenter: notificationCenter,
            cleanUp: { try? FileManager.default.removeItem(at: elfsDirectory) }
        )
    }

    // MARK: plan

    @Test func afterDowntimeOneLateRunFiresAndTheRestAreSkipped() {
        let schedule = Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15))
        let now = Self.newYorkDate(2027, 3, 18, 10)
        let decisions = ElfScheduleRunner.plan(now: now, schedules: [schedule], activeScheduleIdentifiers: [])
        #expect(decisions[schedule.id] == .fire(
            dueAt: Self.newYorkDate(2027, 3, 15),
            secondsLate: 266_400,
            skippedDueDates: [Self.newYorkDate(2027, 3, 16), Self.newYorkDate(2027, 3, 17), Self.newYorkDate(2027, 3, 18)],
            nextDueAt: Self.newYorkDate(2027, 3, 19)
        ))
    }

    @Test func aRunWithin90SecondsIsOnTime() {
        let dueDate = Self.newYorkDate(2027, 3, 15)
        let schedule = Self.makeSchedule(nextDueAt: dueDate)
        let onTimeDecision = ElfScheduleRunner.plan(now: dueDate.addingTimeInterval(60), schedules: [schedule], activeScheduleIdentifiers: [])
        #expect(onTimeDecision[schedule.id] == .fire(
            dueAt: dueDate, secondsLate: nil, skippedDueDates: [], nextDueAt: Self.newYorkDate(2027, 3, 16)
        ))
        let lateDecision = ElfScheduleRunner.plan(now: dueDate.addingTimeInterval(120), schedules: [schedule], activeScheduleIdentifiers: [])
        #expect(lateDecision[schedule.id] == .fire(
            dueAt: dueDate, secondsLate: 120, skippedDueDates: [], nextDueAt: Self.newYorkDate(2027, 3, 16)
        ))
    }

    @Test func aRepeatDueWhileItsLastRunGoesIsSkipped() {
        let dueDate = Self.newYorkDate(2027, 3, 15)
        let schedule = Self.makeSchedule(nextDueAt: dueDate)
        let decisions = ElfScheduleRunner.plan(now: dueDate.addingTimeInterval(5), schedules: [schedule], activeScheduleIdentifiers: [schedule.id])
        #expect(decisions[schedule.id] == .skip(
            dueDates: [dueDate], reason: .previousRunStillGoing, nextDueAt: Self.newYorkDate(2027, 3, 16)
        ))
    }

    @Test func pausedAndFutureSchedulesWait() {
        let now = Self.newYorkDate(2027, 3, 15, 9)
        let pausedSchedule = Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15), isPaused: true)
        let futureSchedule = Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 16))
        let neverPlannedSchedule = Self.makeSchedule(nextDueAt: nil)
        let decisions = ElfScheduleRunner.plan(
            now: now, schedules: [pausedSchedule, futureSchedule, neverPlannedSchedule], activeScheduleIdentifiers: []
        )
        #expect(decisions[pausedSchedule.id] == .wait)
        #expect(decisions[futureSchedule.id] == .wait)
        #expect(decisions[neverPlannedSchedule.id] == .wait)
    }

    @Test func theNextLookIsAtTheSoonestDueTimeButWithinAMinute() {
        let now = Self.newYorkDate(2027, 3, 15, 9)
        #expect(ElfScheduleRunner.secondsUntilNextLook(now: now, schedules: [Self.makeSchedule(nextDueAt: now.addingTimeInterval(20))]) == 20)
        #expect(ElfScheduleRunner.secondsUntilNextLook(now: now, schedules: [Self.makeSchedule(nextDueAt: now.addingTimeInterval(600))]) == 60)
        #expect(ElfScheduleRunner.secondsUntilNextLook(now: now, schedules: []) == 60)
        #expect(ElfScheduleRunner.secondsUntilNextLook(now: now, schedules: [Self.makeSchedule(nextDueAt: now.addingTimeInterval(-500))]) == 1)
        let pausedSoonSchedule = Self.makeSchedule(nextDueAt: now.addingTimeInterval(5), isPaused: true)
        #expect(ElfScheduleRunner.secondsUntilNextLook(now: now, schedules: [pausedSoonSchedule]) == 60)
    }

    @Test func aOnceScheduleThatRanIsForgottenAfterAWeek() {
        let dueDate = Self.newYorkDate(2027, 3, 1)
        let ranOnceSchedule = Self.makeSchedule(timing: .once(dueDate), nextDueAt: nil)
        let notYetRanOnceSchedule = Self.makeSchedule(timing: .once(dueDate), nextDueAt: dueDate)
        let dailySchedule = Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 20))
        let schedules = [ranOnceSchedule, notYetRanOnceSchedule, dailySchedule]
        let justBeforeAWeek = dueDate.addingTimeInterval(ElfScheduleRunner.finishedOnceScheduleLifetimeInSeconds - 60)
        #expect(ElfScheduleRunner.finishedOnceSchedulesToForget(among: schedules, now: justBeforeAWeek).isEmpty)
        let afterAWeek = dueDate.addingTimeInterval(ElfScheduleRunner.finishedOnceScheduleLifetimeInSeconds + 60)
        #expect(ElfScheduleRunner.finishedOnceSchedulesToForget(among: schedules, now: afterAWeek).map(\.id) == [ranOnceSchedule.id])
    }

    // MARK: looking

    @Test func lookingAfterDowntimeFiresOnceAndRecordsTheMissedRuns() async throws {
        let fixture = try makeFixture(now: Self.newYorkDate(2027, 3, 18, 10))
        defer { fixture.cleanUp() }
        let schedule = Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15))
        try fixture.runner.add(schedule)
        var nextDueAtSeenWhileFiring: Date?
        fixture.firing.onFire = { firedSchedule in
            nextDueAtSeenWhileFiring = fixture.store().schedules().first { $0.id == firedSchedule.id }?.nextDueAt
        }

        await fixture.runner.lookNow()

        #expect(fixture.firing.firedCalls.count == 1)
        #expect(fixture.firing.firedCalls.first?.dueAt == Self.newYorkDate(2027, 3, 15))
        #expect(fixture.firing.firedCalls.first?.secondsLate == 266_400)
        #expect(nextDueAtSeenWhileFiring == Self.newYorkDate(2027, 3, 19))
        let outcomes = fixture.store().runRecords(scheduleIdentifier: schedule.id).map(\.outcome)
        #expect(outcomes == [.skipped(.missed), .skipped(.missed), .skipped(.missed), .firedLate(secondsLate: 266_400)])
        #expect(fixture.store().schedules().first?.nextDueAt == Self.newYorkDate(2027, 3, 19))
        #expect(fixture.runner.lastRunRecordByScheduleIdentifier[schedule.id]?.outcome == .firedLate(secondsLate: 266_400))

        await fixture.runner.lookNow()
        #expect(fixture.firing.firedCalls.count == 1)
    }

    @Test func aFiringThatCouldNotStartIsRecordedAsSkipped() async throws {
        let fixture = try makeFixture(now: Self.newYorkDate(2027, 3, 15, 8, 0))
        defer { fixture.cleanUp() }
        let schedule = Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15))
        try fixture.runner.add(schedule)
        fixture.firing.result = .couldNotStart(reason: "no model")

        await fixture.runner.lookNow()

        let records = fixture.store().runRecords(scheduleIdentifier: schedule.id)
        #expect(records.map(\.outcome) == [.skipped(.couldNotStart(reason: "no model"))])
    }

    @Test func aRepeatWhileAScheduledRunGoesIsRecordedAndNotFired() async throws {
        let fixture = try makeFixture(now: Self.newYorkDate(2027, 3, 15, 8, 0))
        defer { fixture.cleanUp() }
        let schedule = Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15))
        try fixture.runner.add(schedule)
        try fixture.elfTaskScheduler.enqueue(
            elfIdentifier: "juniper", instruction: "check the weather", origin: .schedule(identifier: schedule.id, revision: 1)
        )
        #expect(fixture.runner.activeScheduleIdentifiers() == [schedule.id])

        await fixture.runner.lookNow()

        #expect(fixture.firing.firedCalls.isEmpty)
        #expect(fixture.store().runRecords(scheduleIdentifier: schedule.id).map(\.outcome) == [.skipped(.previousRunStillGoing)])
        #expect(fixture.store().schedules().first?.nextDueAt == Self.newYorkDate(2027, 3, 16))
        await fixture.elfTaskScheduler.waitUntilIdle()
    }

    @Test func twoLooksAtOnceFireOnce() async throws {
        let fixture = try makeFixture(now: Self.newYorkDate(2027, 3, 15, 8, 0))
        defer { fixture.cleanUp() }
        try fixture.runner.add(Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15)))

        async let firstLook: Void = fixture.runner.lookNow()
        async let secondLook: Void = fixture.runner.lookNow()
        _ = await (firstLook, secondLook)

        #expect(fixture.firing.firedCalls.count == 1)
    }

    @Test func aCopiedElfFolderDoesNotRunTheOriginalsSchedules() throws {
        let fixture = try makeFixture(now: Self.newYorkDate(2027, 3, 15, 7, 0))
        defer { fixture.cleanUp() }
        let juniperSchedule = Self.makeSchedule(elfIdentifier: "juniper", nextDueAt: Self.newYorkDate(2027, 3, 16))
        try fixture.store(forElf: "juniper").save(juniperSchedule)
        try fixture.store(forElf: "atlas").save(juniperSchedule)

        fixture.runner.reload()

        #expect(fixture.runner.schedules.map(\.id) == [juniperSchedule.id])
        #expect(fixture.runner.schedules.first?.elfIdentifier == "juniper")
    }

    @Test func aOnceScheduleThatRanIsForgottenWhenLooking() async throws {
        let dueDate = Self.newYorkDate(2027, 3, 1)
        let fixture = try makeFixture(now: dueDate.addingTimeInterval(8 * 86_400))
        defer { fixture.cleanUp() }
        let ranOnceSchedule = Self.makeSchedule(timing: .once(dueDate), nextDueAt: nil)
        try fixture.store().save(ranOnceSchedule)

        await fixture.runner.lookNow()

        #expect(fixture.store().schedules().isEmpty)
        #expect(fixture.runner.schedules.isEmpty)
    }

    // MARK: Run now, edits, pausing

    @Test func runNowDoesNotMoveTheNextDueTime() async throws {
        let fixture = try makeFixture(now: Self.newYorkDate(2027, 3, 15, 7, 0))
        defer { fixture.cleanUp() }
        let schedule = Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15))
        try fixture.runner.add(schedule)

        let runRecord = await fixture.runner.runNow(scheduleIdentifier: schedule.id)

        #expect(runRecord?.outcome == .ranNow)
        #expect(runRecord?.dueAt == nil)
        #expect(fixture.firing.firedCalls == [.init(scheduleIdentifier: schedule.id, dueAt: nil, secondsLate: nil)])
        #expect(fixture.store().schedules().first?.nextDueAt == Self.newYorkDate(2027, 3, 15))

        // While a scheduled run is still going, Run now does nothing.
        try fixture.elfTaskScheduler.enqueue(
            elfIdentifier: "juniper", instruction: "check the weather", origin: .schedule(identifier: schedule.id, revision: 1)
        )
        let secondRunRecord = await fixture.runner.runNow(scheduleIdentifier: schedule.id)
        #expect(secondRunRecord == nil)
        #expect(fixture.firing.firedCalls.count == 1)
        await fixture.elfTaskScheduler.waitUntilIdle()
    }

    @Test func anEditRaisesTheRevisionAndReplansFromNow() throws {
        let fixture = try makeFixture(now: Self.newYorkDate(2027, 3, 15, 9, 0))
        defer { fixture.cleanUp() }
        let schedule = Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 16))
        try fixture.runner.add(schedule)
        var editedSchedule = schedule
        editedSchedule.timing = .daily(hour: 18, minute: 30)

        try fixture.runner.update(editedSchedule)

        let savedSchedule = try #require(fixture.store().schedules().first)
        #expect(savedSchedule.revision == 2)
        #expect(savedSchedule.timing == .daily(hour: 18, minute: 30))
        #expect(savedSchedule.nextDueAt == Self.newYorkDate(2027, 3, 15, 18, 30))
        #expect(fixture.runner.schedule(withIdentifier: schedule.id)?.revision == 2)
    }

    @Test func resumingDoesNotRunWhatWasMissedWhilePaused() async throws {
        let fixture = try makeFixture(now: Self.newYorkDate(2027, 3, 15, 7, 0))
        defer { fixture.cleanUp() }
        let schedule = Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15))
        try fixture.runner.add(schedule)
        try fixture.runner.setPaused(true, scheduleIdentifier: schedule.id)
        fixture.clock.currentDate = Self.newYorkDate(2027, 3, 18, 10)
        await fixture.runner.lookNow()
        #expect(fixture.firing.firedCalls.isEmpty)

        try fixture.runner.setPaused(false, scheduleIdentifier: schedule.id)
        await fixture.runner.lookNow()

        #expect(fixture.firing.firedCalls.isEmpty)
        #expect(fixture.store().runRecords(scheduleIdentifier: schedule.id).isEmpty)
        #expect(fixture.store().schedules().first?.nextDueAt == Self.newYorkDate(2027, 3, 19))
    }

    @Test func pausingEditingAndDeletingCancelQueuedRunsButNotWorkingOnes() async throws {
        let fixture = try makeFixture(now: Self.newYorkDate(2027, 3, 15, 7, 0))
        defer { fixture.cleanUp() }
        let juniperSchedule = Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 16))
        try fixture.runner.add(juniperSchedule)
        let atlasSchedule = Self.makeSchedule(elfIdentifier: "atlas", nextDueAt: Self.newYorkDate(2027, 3, 16))
        try fixture.runner.add(atlasSchedule)
        func enqueueScheduledRun(of schedule: ElfSchedule) throws -> ElfTask {
            try fixture.elfTaskScheduler.enqueue(
                elfIdentifier: schedule.elfIdentifier, instruction: "check the weather", origin: .schedule(identifier: schedule.id, revision: 1)
            )
        }
        func status(of task: ElfTask) -> ElfTaskStatus? { fixture.elfTaskScheduler.task(withIdentifier: task.id)?.status }

        // Atlas's scheduled run starts working, and two of Juniper's own tasks
        // take the other two places, so Juniper's scheduled runs wait queued.
        let workingRun = try enqueueScheduledRun(of: atlasSchedule)
        #expect(workingRun.status == .running)
        _ = try fixture.elfTaskScheduler.enqueue(elfIdentifier: "juniper", instruction: "other work")
        _ = try fixture.elfTaskScheduler.enqueue(elfIdentifier: "juniper", instruction: "more work")

        let queuedRunBeforePause = try enqueueScheduledRun(of: juniperSchedule)
        #expect(queuedRunBeforePause.status == .queued)
        try fixture.runner.setPaused(true, scheduleIdentifier: juniperSchedule.id)
        #expect(status(of: queuedRunBeforePause) == .cancelled)

        let queuedRunBeforeEdit = try enqueueScheduledRun(of: juniperSchedule)
        try fixture.runner.update(try #require(fixture.runner.schedule(withIdentifier: juniperSchedule.id)))
        #expect(status(of: queuedRunBeforeEdit) == .cancelled)

        let queuedRunBeforeDelete = try enqueueScheduledRun(of: juniperSchedule)
        fixture.runner.delete(scheduleIdentifier: juniperSchedule.id)
        #expect(status(of: queuedRunBeforeDelete) == .cancelled)
        #expect(fixture.store().schedules().isEmpty)

        // A run that is already working goes on through pause, edit and delete.
        try fixture.runner.setPaused(true, scheduleIdentifier: atlasSchedule.id)
        #expect(status(of: workingRun) == .running)
        try fixture.runner.update(try #require(fixture.runner.schedule(withIdentifier: atlasSchedule.id)))
        #expect(status(of: workingRun) == .running)
        fixture.runner.delete(scheduleIdentifier: atlasSchedule.id)
        #expect(status(of: workingRun) == .running)

        await fixture.elfTaskScheduler.waitUntilIdle()
    }

    // MARK: A schedule changed while an earlier one fires

    private enum ChangeDuringEarlierFiring { case delete, pause, edit, runNow }

    /// Two schedules are due in one look. While the first fires, the user changes the second.
    private func lookWhileChangingTheSecondScheduleDuring(
        _ change: ChangeDuringEarlierFiring
    ) async throws -> (fixture: Fixture, first: ElfSchedule, second: ElfSchedule) {
        let fixture = try makeFixture(now: Self.newYorkDate(2027, 3, 18, 10))
        let firstSchedule = Self.makeSchedule(timing: .daily(hour: 8, minute: 0), nextDueAt: Self.newYorkDate(2027, 3, 18, 8, 0))
        let secondSchedule = Self.makeSchedule(timing: .daily(hour: 8, minute: 30), nextDueAt: Self.newYorkDate(2027, 3, 18, 8, 30))
        try fixture.runner.add(firstSchedule)
        try fixture.runner.add(secondSchedule)
        var hasChangedTheSecondSchedule = false
        fixture.firing.onFire = { firedSchedule in
            guard firedSchedule.id == firstSchedule.id, !hasChangedTheSecondSchedule else { return }
            hasChangedTheSecondSchedule = true
            switch change {
            case .delete:
                fixture.runner.delete(scheduleIdentifier: secondSchedule.id)
            case .pause:
                try? fixture.runner.setPaused(true, scheduleIdentifier: secondSchedule.id)
            case .edit:
                var editedSchedule = secondSchedule
                editedSchedule.timing = .daily(hour: 18, minute: 30)
                try? fixture.runner.update(editedSchedule)
            case .runNow:
                Task { _ = await fixture.runner.runNow(scheduleIdentifier: secondSchedule.id) }
            }
        }
        await fixture.runner.lookNow()
        if case .runNow = change {
            // Lets a Run now that was started during the first firing finish: wait for its own firing, not for yields.
            for await _ in fixture.firing.firedCallSignal {
                if fixture.firing.firedCalls.contains(where: { $0.scheduleIdentifier == secondSchedule.id }) { break }
            }
        }
        return (fixture, firstSchedule, secondSchedule)
    }

    @Test func aScheduleDeletedWhileAnEarlierOneFiresIsNotBroughtBack() async throws {
        let (fixture, firstSchedule, secondSchedule) = try await lookWhileChangingTheSecondScheduleDuring(.delete)
        defer { fixture.cleanUp() }
        #expect(fixture.firing.firedCalls.map(\.scheduleIdentifier) == [firstSchedule.id])
        #expect(fixture.store().schedules().map(\.id) == [firstSchedule.id])
        #expect(fixture.store().runRecords(scheduleIdentifier: secondSchedule.id).isEmpty)
    }

    @Test func aSchedulePausedWhileAnEarlierOneFiresStaysPausedAndDoesNotFire() async throws {
        let (fixture, firstSchedule, secondSchedule) = try await lookWhileChangingTheSecondScheduleDuring(.pause)
        defer { fixture.cleanUp() }
        #expect(fixture.firing.firedCalls.map(\.scheduleIdentifier) == [firstSchedule.id])
        let savedSecondSchedule = try #require(fixture.store().schedules().first { $0.id == secondSchedule.id })
        #expect(savedSecondSchedule.isPaused)
        #expect(savedSecondSchedule.nextDueAt == nil)
    }

    @Test func aScheduleEditedWhileAnEarlierOneFiresKeepsItsEdit() async throws {
        let (fixture, firstSchedule, secondSchedule) = try await lookWhileChangingTheSecondScheduleDuring(.edit)
        defer { fixture.cleanUp() }
        #expect(fixture.firing.firedCalls.map(\.scheduleIdentifier) == [firstSchedule.id])
        let savedSecondSchedule = try #require(fixture.store().schedules().first { $0.id == secondSchedule.id })
        #expect(savedSecondSchedule.revision == 2)
        #expect(savedSecondSchedule.timing == .daily(hour: 18, minute: 30))
        #expect(savedSecondSchedule.nextDueAt == Self.newYorkDate(2027, 3, 18, 18, 30))
    }

    @Test func aScheduleRunNowWhileAnEarlierOneFiresFiresOnlyOnce() async throws {
        let (fixture, firstSchedule, secondSchedule) = try await lookWhileChangingTheSecondScheduleDuring(.runNow)
        defer { fixture.cleanUp() }
        let firedIdentifiers = fixture.firing.firedCalls.map(\.scheduleIdentifier)
        #expect(firedIdentifiers.filter { $0 == firstSchedule.id }.count == 1)
        #expect(firedIdentifiers.filter { $0 == secondSchedule.id }.count == 1)
    }

    @Test func shortIdentifiersFindASchedule() throws {
        let fixture = try makeFixture(now: Self.newYorkDate(2027, 3, 15, 7, 0))
        defer { fixture.cleanUp() }
        let schedule = Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 16))
        try fixture.runner.add(schedule)
        let shortIdentifier = String(schedule.id.uuidString.prefix(8)).lowercased()
        #expect(fixture.runner.schedule(withShortIdentifier: shortIdentifier)?.id == schedule.id)
        #expect(fixture.runner.schedule(withShortIdentifier: String(shortIdentifier.prefix(2))) == nil)
    }

    // MARK: The loop

    @Test func startLooksThenSleepsTheComputedTime() async throws {
        var sleeperCallCount = 0
        var recordedIntervals: [TimeInterval] = []
        var runnerToStop: ElfScheduleRunner?
        // The fake sleeper signals when it records the second interval; the test waits on that, never on the clock.
        let (secondSleepSignal, secondSleepSignalContinuation) = AsyncStream.makeStream(of: Void.self)
        let fixture = try makeFixture(now: Self.newYorkDate(2027, 3, 15, 9, 0)) { interval in
            sleeperCallCount += 1
            if sleeperCallCount >= 2 {
                recordedIntervals.append(interval)
                runnerToStop?.stop()
                secondSleepSignalContinuation.yield()
            }
        }
        defer { fixture.cleanUp() }
        runnerToStop = fixture.runner
        try fixture.runner.add(Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15, 8, 0)))

        fixture.runner.start()
        for await _ in secondSleepSignal { break }

        #expect(fixture.firing.firedCalls.count == 1)
        #expect(recordedIntervals.count == 1)
        let firstRecordedInterval = try #require(recordedIntervals.first)
        #expect(firstRecordedInterval <= ElfScheduleRunner.longestSleepInSeconds)
        fixture.runner.stop()
    }

    @Test func aWakeLooksAgain() async throws {
        // The fake sleeper signals when the loop reaches a long sleep, which is after its launch look ran.
        let (longSleepReachedSignal, longSleepReachedSignalContinuation) = AsyncStream.makeStream(of: Void.self)
        let fixture = try makeFixture(now: Self.newYorkDate(2027, 3, 15, 7, 0)) { interval in
            // A launch wait of ten seconds passes at once; the long sleeps wait to be cancelled.
            if interval > ElfScheduleRunner.secondsAfterLaunch {
                longSleepReachedSignalContinuation.yield()
                try? await Task.sleep(for: .seconds(3_600))
            }
        }
        defer { fixture.cleanUp() }
        try fixture.runner.add(Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15, 8, 0)))
        fixture.runner.start()
        // Let the launch look run (nothing is due yet) and the loop reach its sleep.
        for await _ in longSleepReachedSignal { break }
        #expect(fixture.firing.firedCalls.isEmpty)

        fixture.clock.currentDate = Self.newYorkDate(2027, 3, 15, 8, 5)
        fixture.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        for await _ in fixture.firing.firedCallSignal { break }

        #expect(fixture.firing.firedCalls.count == 1)
        fixture.runner.stop()
    }

    // MARK: waiting for the network after wake

    private static let networkWakeNow = ElfScheduleRunnerTests.newYorkDate(2027, 3, 15, 9, 20)

    /// A network that comes back only when the test says so, and a wait bound that ends only when the test says so.
    /// Both end early (false / return) when cancelled, as the live ones do.
    fileprivate struct FakeNetworkWait {
        let waitForNetwork: @Sendable () async -> Bool
        let networkWaitTimeout: @Sendable (TimeInterval) async -> Void
        let waitStartedSignal: AsyncStream<Void>
        let networkBack: AsyncStream<Void>.Continuation
        let boundReached: AsyncStream<Void>.Continuation
        let requestedBound: BoundBox

        final class BoundBox: @unchecked Sendable {
            private let lock = NSLock()
            private var storedSeconds: TimeInterval?
            private var storedAskedCount = 0
            var seconds: TimeInterval? { lock.withLock { storedSeconds } }
            var networkAskedCount: Int { lock.withLock { storedAskedCount } }
            func recordBound(_ seconds: TimeInterval) { lock.withLock { storedSeconds = seconds } }
            func recordNetworkAsked() { lock.withLock { storedAskedCount += 1 } }
        }

        /// With `networkIsAlreadyBack` the wait ends at once, as when Wi-Fi is up.
        init(networkIsAlreadyBack: Bool = false) {
            let (waitStartedSignal, waitStartedContinuation) = AsyncStream.makeStream(of: Void.self)
            let (networkBackStream, networkBack) = AsyncStream.makeStream(of: Void.self)
            let (boundReachedStream, boundReached) = AsyncStream.makeStream(of: Void.self)
            let requestedBound = BoundBox()
            self.waitStartedSignal = waitStartedSignal
            self.networkBack = networkBack
            self.boundReached = boundReached
            self.requestedBound = requestedBound
            self.waitForNetwork = {
                requestedBound.recordNetworkAsked()
                if networkIsAlreadyBack { return true }
                waitStartedContinuation.yield()
                for await _ in networkBackStream { return true }
                return false
            }
            self.networkWaitTimeout = { seconds in
                requestedBound.recordBound(seconds)
                for await _ in boundReachedStream { return }
            }
        }
    }

    @Test func aLateTaskWaitsForTheNetworkAfterWakeThenRunsWhenItIsBack() async throws {
        let fakeNetwork = FakeNetworkWait()
        let fixture = try makeFixture(
            now: Self.networkWakeNow, networkWait: fakeNetwork
        )
        defer { fixture.cleanUp() }
        try fixture.runner.add(Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15, 9, 0)))

        let wakeLook = Task { await fixture.runner.lookNow(afterWake: true) }
        for await _ in fakeNetwork.waitStartedSignal { break }
        #expect(fixture.firing.firedCalls.isEmpty)

        fakeNetwork.networkBack.yield()
        await wakeLook.value
        #expect(fakeNetwork.requestedBound.seconds == 60)
        #expect(fixture.firing.firedCalls.count == 1)
        #expect(fixture.firing.firedCalls.first?.secondsLate == 1_200)
    }

    @Test func aTaskStillOfflineAfterTheBoundIsFiredAnywayAndRecordedLate() async throws {
        let fakeNetwork = FakeNetworkWait()
        let fixture = try makeFixture(
            now: Self.networkWakeNow, networkWait: fakeNetwork
        )
        defer { fixture.cleanUp() }
        let schedule = Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15, 9, 0))
        try fixture.runner.add(schedule)

        let wakeLook = Task { await fixture.runner.lookNow(afterWake: true) }
        for await _ in fakeNetwork.waitStartedSignal { break }
        fakeNetwork.boundReached.yield()
        await wakeLook.value

        #expect(fixture.firing.firedCalls.count == 1)
        let runRecords = fixture.store().runRecords(scheduleIdentifier: schedule.id)
        #expect(runRecords.map(\.outcome) == [.firedLate(secondsLate: 1_200)])
    }

    @Test func aReminderNeverWaitsForTheNetwork() async throws {
        let fakeNetwork = FakeNetworkWait()
        let fixture = try makeFixture(now: Self.networkWakeNow, networkWait: fakeNetwork)
        defer { fixture.cleanUp() }
        try fixture.runner.add(Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15, 9, 0), kind: .reminder(text: "stand up")))

        await fixture.runner.lookNow(afterWake: true)

        #expect(fixture.firing.firedCalls.count == 1)
        #expect(fakeNetwork.requestedBound.networkAskedCount == 0)
    }

    @Test func aLookThatIsNotAfterWakeNeverWaitsForTheNetwork() async throws {
        let fakeNetwork = FakeNetworkWait()
        let fixture = try makeFixture(now: Self.networkWakeNow, networkWait: fakeNetwork)
        defer { fixture.cleanUp() }
        try fixture.runner.add(Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15, 9, 0)))

        await fixture.runner.lookNow()

        #expect(fixture.firing.firedCalls.count == 1)
        #expect(fakeNetwork.requestedBound.networkAskedCount == 0)
    }

    // MARK: an offline watch read keeps the watch due

    private static func makePageWatchSchedule(nextDueAt: Date) -> ElfSchedule {
        makeSchedule(
            nextDueAt: nextDueAt,
            kind: .watch(ElfScheduleWatch(target: .page(url: URL(string: "https://example.com/status")!), notifiesOnlyWhenChanged: true))
        )
    }

    @Test func anOfflineWatchReadKeepsTheWatchDueForTheFirstTwoTriesAndAdvancesOnTheThird() async throws {
        let fixture = try makeFixture(now: Self.networkWakeNow)
        defer { fixture.cleanUp() }
        let originalDueAt = Self.newYorkDate(2027, 3, 15, 9, 0)
        let schedule = Self.makePageWatchSchedule(nextDueAt: originalDueAt)
        try fixture.runner.add(schedule)
        fixture.firing.result = .checkFailedOffline(reason: "couldn't open the page: offline")

        await fixture.runner.lookNow()
        #expect(fixture.runner.schedule(withIdentifier: schedule.id)?.nextDueAt == originalDueAt)
        #expect(fixture.store().watchState(scheduleIdentifier: schedule.id).consecutiveOfflineReadCount == 1)

        fixture.clock.currentDate = fixture.clock.currentDate.addingTimeInterval(ElfScheduleRunner.offlineWatchRetryDelayInSeconds + 1)
        await fixture.runner.lookNow()
        #expect(fixture.runner.schedule(withIdentifier: schedule.id)?.nextDueAt == originalDueAt)
        #expect(fixture.store().watchState(scheduleIdentifier: schedule.id).consecutiveOfflineReadCount == 2)

        fixture.clock.currentDate = fixture.clock.currentDate.addingTimeInterval(ElfScheduleRunner.offlineWatchRetryDelayInSeconds + 1)
        await fixture.runner.lookNow()
        #expect(fixture.firing.firedCalls.count == 3)
        #expect(fixture.store().watchState(scheduleIdentifier: schedule.id).offlineRetryNotBefore == nil)
        #expect(fixture.runner.schedule(withIdentifier: schedule.id)?.nextDueAt == Self.newYorkDate(2027, 3, 16, 8, 0))
        #expect(fixture.store().watchState(scheduleIdentifier: schedule.id).consecutiveOfflineReadCount == nil)
    }

    @Test func anOnlineReadResetsTheOfflineCount() async throws {
        let fixture = try makeFixture(now: Self.networkWakeNow)
        defer { fixture.cleanUp() }
        let originalDueAt = Self.newYorkDate(2027, 3, 15, 9, 0)
        let schedule = Self.makePageWatchSchedule(nextDueAt: originalDueAt)
        try fixture.runner.add(schedule)
        fixture.firing.result = .checkFailedOffline(reason: "offline")
        await fixture.runner.lookNow()
        #expect(fixture.store().watchState(scheduleIdentifier: schedule.id).consecutiveOfflineReadCount == 1)

        fixture.firing.result = .checkedNoChange
        fixture.clock.currentDate = fixture.clock.currentDate.addingTimeInterval(ElfScheduleRunner.offlineWatchRetryDelayInSeconds + 1)
        await fixture.runner.lookNow()
        #expect(fixture.store().watchState(scheduleIdentifier: schedule.id).consecutiveOfflineReadCount == nil)
        #expect(fixture.store().watchState(scheduleIdentifier: schedule.id).offlineRetryNotBefore == nil)
        #expect(fixture.runner.schedule(withIdentifier: schedule.id)?.nextDueAt == Self.newYorkDate(2027, 3, 16, 8, 0))
    }

    @Test func anOfflineWatchIsNotRetriedBeforeFiveMinutesHavePassed() async throws {
        let fixture = try makeFixture(now: Self.networkWakeNow)
        defer { fixture.cleanUp() }
        let originalDueAt = Self.newYorkDate(2027, 3, 15, 9, 0)
        let schedule = Self.makePageWatchSchedule(nextDueAt: originalDueAt)
        try fixture.runner.add(schedule)
        fixture.firing.result = .checkFailedOffline(reason: "offline")
        let failureTime = fixture.clock.currentDate

        await fixture.runner.lookNow()
        #expect(fixture.firing.firedCalls.count == 1)
        #expect(fixture.store().watchState(scheduleIdentifier: schedule.id).offlineRetryNotBefore == failureTime.addingTimeInterval(300))
        #expect(fixture.runner.schedule(withIdentifier: schedule.id)?.nextDueAt == originalDueAt)

        fixture.clock.currentDate = failureTime.addingTimeInterval(1)
        await fixture.runner.lookNow()
        #expect(fixture.firing.firedCalls.count == 1)

        fixture.clock.currentDate = failureTime.addingTimeInterval(301)
        await fixture.runner.lookNow()
        #expect(fixture.firing.firedCalls.count == 2)
    }

    @Test func theNextLookWaitsForTheOfflineRetryTime() {
        let now = Self.newYorkDate(2027, 3, 15, 9, 20)
        let schedule = Self.makePageWatchSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15, 9, 0))
        #expect(ElfScheduleRunner.secondsUntilNextLook(
            now: now, schedules: [schedule], offlineRetryNotBeforeByScheduleIdentifier: [schedule.id: now.addingTimeInterval(20)]
        ) == 20)
        #expect(ElfScheduleRunner.secondsUntilNextLook(
            now: now, schedules: [schedule], offlineRetryNotBeforeByScheduleIdentifier: [schedule.id: now.addingTimeInterval(300)]
        ) == 60)
    }

    @Test func aWakeLookFiresAReminderBeforeWaitingForTheNetworkForAnEarlierTask() async throws {
        let fakeNetwork = FakeNetworkWait()
        let fixture = try makeFixture(now: Self.networkWakeNow, networkWait: fakeNetwork)
        defer { fixture.cleanUp() }
        let task = Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15, 9, 0))
        let reminder = Self.makeSchedule(nextDueAt: Self.newYorkDate(2027, 3, 15, 9, 10), kind: .reminder(text: "stand up"))
        try fixture.runner.add(task)
        try fixture.runner.add(reminder)

        let wakeLook = Task { await fixture.runner.lookNow(afterWake: true) }
        for await _ in fakeNetwork.waitStartedSignal { break }
        #expect(fixture.firing.firedCalls.map(\.scheduleIdentifier) == [reminder.id])

        fakeNetwork.boundReached.yield()
        await wakeLook.value
        #expect(fixture.firing.firedCalls.map(\.scheduleIdentifier) == [reminder.id, task.id])
    }
}
