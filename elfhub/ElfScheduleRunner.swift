//
//  ElfScheduleRunner.swift
//  elfhub
//
//  Runs the Elfs' schedules on time. It looks at them at launch, whenever the
//  Mac wakes, and every time the soonest one is due (never more than a minute
//  apart). After downtime one late run fires, for the first missed time; each
//  later missed time is only written to the run log. A schedule has one run
//  going at a time, and Run now never moves its next due time. What a firing
//  does (a reminder, a task) is `ElfScheduleFiring`'s business.
//

import AppKit
import Combine
import Foundation
import Network
import os

/// What firing a schedule did, as the runner records it.
nonisolated enum ElfScheduleFiringResult: Equatable, Sendable {
    case reminderDelivered
    /// The reminder was spoken and shown in the pill, but its notification couldn't be posted.
    case reminderShownWithoutNotification
    case taskStarted(taskIdentifier: UUID)
    /// A watch's file or page is as it was, so nothing ran.
    case checkedNoChange
    /// A watch couldn't read its file or page, so nothing ran.
    case checkFailed(reason: String)
    /// A watch couldn't read its page because the Mac was offline, so nothing
    /// ran. The runner keeps the watch due for a few tries rather than spend its time.
    case checkFailedOffline(reason: String)
    case couldNotStart(reason: String)
}

/// Carries out a due schedule: delivers its reminder or queues its task.
@MainActor
protocol ElfScheduleFiring: AnyObject {
    func fire(_ schedule: ElfSchedule, dueAt: Date?, secondsLate: TimeInterval?) async -> ElfScheduleFiringResult
}

/// What the runner does about one schedule at a given moment.
nonisolated enum ElfScheduleDecision: Equatable, Sendable {
    case wait
    case fire(dueAt: Date, secondsLate: TimeInterval?, skippedDueDates: [Date], nextDueAt: Date?)
    case skip(dueDates: [Date], reason: ElfScheduleSkipReason, nextDueAt: Date?)
}

nonisolated enum ElfScheduleRunnerError: Error, Equatable {
    case unknownSchedule(UUID)
}

/// Hands the one answer of a network wait to its continuation exactly once,
/// whether the path became satisfied or the wait was cancelled, and in either
/// order relative to the continuation being installed.
private nonisolated final class NetworkWaitResult: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var finishedResult: Bool?
    private var hasResumed = false

    /// True if the wait had already finished (cancelled before it began), which resumed it at once.
    func install(_ continuationToResume: CheckedContinuation<Bool, Never>) -> Bool {
        lock.lock()
        if let finishedResult, !hasResumed {
            hasResumed = true
            lock.unlock()
            continuationToResume.resume(returning: finishedResult)
            return true
        }
        continuation = continuationToResume
        lock.unlock()
        return false
    }

    func finish(with result: Bool) {
        lock.lock()
        guard finishedResult == nil else { lock.unlock(); return }
        finishedResult = result
        guard let continuationToResume = continuation, !hasResumed else { lock.unlock(); return }
        hasResumed = true
        continuation = nil
        lock.unlock()
        continuationToResume.resume(returning: result)
    }
}

@MainActor
final class ElfScheduleRunner: ObservableObject {
    /// The longest the runner sleeps between looks, so a clock change or a
    /// missed wake notification is noticed within a minute.
    nonisolated static let longestSleepInSeconds: TimeInterval = 60
    /// A run this close to its due time counts as on time.
    nonisolated static let onTimeToleranceInSeconds: TimeInterval = 90
    /// The wait after launch, so the app's other startup work settles first.
    nonisolated static let secondsAfterLaunch: TimeInterval = 10
    nonisolated static let finishedOnceScheduleLifetimeInSeconds: TimeInterval = 7 * 86_400
    /// The most schedules one Elf may have: each can start a paid run every day.
    nonisolated static let maximumSchedulesPerElf = 50
    /// Due times listed per schedule in one look; a schedule due every day
    /// can't be more than this far behind.
    private nonisolated static let mostDueDatesListedPerLook = 1_000
    /// After a wake, how long a task or watch run waits for the network before it goes anyway.
    nonisolated static let networkWaitLimitInSeconds: TimeInterval = 60
    /// A watch that reads offline this many times in a row moves on to its next
    /// time as it always did, so it is never stuck.
    nonisolated static let mostOfflineWatchReadsInARow = 3
    nonisolated static let offlineWatchRetryDelayInSeconds: TimeInterval = 300

    @Published private(set) var schedules: [ElfSchedule] = []
    @Published private(set) var lastRunRecordByScheduleIdentifier: [UUID: ElfScheduleRunRecord] = [:]
    /// The schedule an Elf made or changed last (the `schedule` tool), kept
    /// in memory only: its row on the Scheduled card is marked until that
    /// card is closed.
    @Published private(set) var scheduleIdentifierLastChangedByAnElf: UUID?

    /// What the user was meant to be told but wasn't (a notification that couldn't be posted), until they dismiss it.
    @Published private(set) var undeliveredNoticeByScheduleIdentifier: [UUID: ElfScheduleUndeliveredNotice] = [:]
    /// Notices whose file couldn't be written. `reload()` reads the disk, so these are merged back in and the notice
    /// stays on the card for this session; a dismiss, or the schedule's deletion, clears it.
    private var undeliveredNoticeNotSavedByScheduleIdentifier: [UUID: ElfScheduleUndeliveredNotice] = [:]
    /// What the user allows, as last read; nil until `refreshNotificationPermission` has run once.
    @Published private(set) var notificationPermission: ElfNotificationPermission?

    private let elfManager: ElfManager
    private let elfTaskScheduler: ElfTaskScheduler
    private let firing: ElfScheduleFiring
    private let notificationPoster: ElfNotificationPosting
    private let now: () -> Date
    private let sleeper: (TimeInterval) async -> Void
    private let workspaceNotificationCenter: NotificationCenter
    private let waitForNetwork: @Sendable () async -> Bool
    private let networkWaitTimeout: @Sendable (TimeInterval) async -> Void

    private var loopTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var isLooking = false
    /// Read with the schedules: when a watch that read offline may be tried again.
    private var offlineRetryNotBeforeByScheduleIdentifier: [UUID: Date] = [:]
    /// Schedules being fired right now: the task isn't queued until `fire`
    /// returns, so they count as active, which keeps Run now and a look from
    /// firing the same schedule twice.
    private var scheduleIdentifiersBeingFired: Set<UUID> = []
    /// Schedules whose Run now is firing, and the tasks it queued that haven't
    /// passed the start gate yet: pause stops due times, not the user's one-off.
    private var scheduleIdentifiersBeingRunNow: Set<UUID> = []
    private var runNowTaskIdentifiersNotYetStarted: Set<UUID> = []

    nonisolated static func sleepWithTaskSleep(_ seconds: TimeInterval) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// Returns true once the Mac has a satisfied network path (at once if it
    /// already has one) and false if cancelled first. Used only by the app;
    /// tests inject their own.
    nonisolated static func waitForSatisfiedNetworkPath() async -> Bool {
        let pathMonitor = NWPathMonitor()
        let waitResult = NetworkWaitResult()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                // Cancelled before it began: the monitor is never started.
                guard !waitResult.install(continuation) else { return }
                // Weak, and cleared on every end: a handler holding its own monitor would keep it alive after the wait.
                pathMonitor.pathUpdateHandler = { [weak pathMonitor] networkPath in
                    guard networkPath.status == .satisfied else { return }
                    pathMonitor?.pathUpdateHandler = nil
                    pathMonitor?.cancel()
                    waitResult.finish(with: true)
                }
                pathMonitor.start(queue: DispatchQueue(label: "elfhub.schedule-network-wait"))
            }
        } onCancel: {
            pathMonitor.pathUpdateHandler = nil
            pathMonitor.cancel()
            waitResult.finish(with: false)
        }
    }

    /// Registers no observer and starts no task; `start()` does.
    init(
        elfManager: ElfManager,
        elfTaskScheduler: ElfTaskScheduler,
        firing: ElfScheduleFiring,
        notificationPoster: ElfNotificationPosting,
        now: @escaping () -> Date = Date.init,
        sleeper: @escaping (TimeInterval) async -> Void = ElfScheduleRunner.sleepWithTaskSleep,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        // Tests never touch the real network state; the app passes `waitForSatisfiedNetworkPath`.
        waitForNetwork: @escaping @Sendable () async -> Bool = { true },
        networkWaitTimeout: @escaping @Sendable (TimeInterval) async -> Void = ElfScheduleRunner.sleepWithTaskSleep
    ) {
        self.elfManager = elfManager
        self.elfTaskScheduler = elfTaskScheduler
        self.firing = firing
        self.notificationPoster = notificationPoster
        self.now = now
        self.sleeper = sleeper
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.waitForNetwork = waitForNetwork
        self.networkWaitTimeout = networkWaitTimeout
    }

    // MARK: Planning

    nonisolated static func plan(
        now: Date,
        schedules: [ElfSchedule],
        activeScheduleIdentifiers: Set<UUID>,
        offlineRetryNotBeforeByScheduleIdentifier: [UUID: Date] = [:]
    ) -> [UUID: ElfScheduleDecision] {
        var decisionByScheduleIdentifier: [UUID: ElfScheduleDecision] = [:]
        for schedule in schedules {
            // A watch that read offline waits for its retry time even though its due time has come.
            let retryNotBefore = offlineRetryNotBeforeByScheduleIdentifier[schedule.id] ?? .distantPast
            guard !schedule.isPaused, let firstDueAt = schedule.nextDueAt, firstDueAt <= now, retryNotBefore <= now else {
                decisionByScheduleIdentifier[schedule.id] = .wait
                continue
            }
            var dueDates = [firstDueAt]
            while dueDates.count < mostDueDatesListedPerLook,
                  let followingDueAt = ElfSchedulePlanner.nextDueDate(
                    after: dueDates[dueDates.count - 1], timing: schedule.timing, timeZone: schedule.timeZone
                  ),
                  followingDueAt <= now {
                dueDates.append(followingDueAt)
            }
            let nextDueAt = ElfSchedulePlanner.nextDueDate(after: now, timing: schedule.timing, timeZone: schedule.timeZone)
            if activeScheduleIdentifiers.contains(schedule.id) {
                decisionByScheduleIdentifier[schedule.id] = .skip(dueDates: dueDates, reason: .previousRunStillGoing, nextDueAt: nextDueAt)
                continue
            }
            let secondsLate = now.timeIntervalSince(firstDueAt)
            decisionByScheduleIdentifier[schedule.id] = .fire(
                dueAt: firstDueAt,
                secondsLate: secondsLate > onTimeToleranceInSeconds ? secondsLate : nil,
                skippedDueDates: Array(dueDates.dropFirst()),
                nextDueAt: nextDueAt
            )
        }
        return decisionByScheduleIdentifier
    }

    /// Until the soonest due time, within 1…60 seconds; 60 when nothing is due.
    nonisolated static func secondsUntilNextLook(
        now: Date, schedules: [ElfSchedule], offlineRetryNotBeforeByScheduleIdentifier: [UUID: Date] = [:]
    ) -> TimeInterval {
        let soonestDueAt = schedules.filter { !$0.isPaused }.compactMap { schedule in
            schedule.nextDueAt.map { max($0, offlineRetryNotBeforeByScheduleIdentifier[schedule.id] ?? $0) }
        }.min()
        guard let soonestDueAt else { return longestSleepInSeconds }
        return min(max(soonestDueAt.timeIntervalSince(now), 1), longestSleepInSeconds)
    }

    /// One-time schedules that have run and whose time was over a week ago.
    nonisolated static func finishedOnceSchedulesToForget(among schedules: [ElfSchedule], now: Date) -> [ElfSchedule] {
        schedules.filter { schedule in
            guard case .once(let dueDate) = schedule.timing, schedule.nextDueAt == nil else { return false }
            return now.timeIntervalSince(dueDate) >= finishedOnceScheduleLifetimeInSeconds
        }
    }

    /// Schedules with a queued, running or waiting task.
    func activeScheduleIdentifiers() -> Set<UUID> {
        Set(elfTaskScheduler.tasks.filter { !$0.status.isFinished }.compactMap(\.scheduleIdentifier))
    }

    // MARK: Loading

    /// Reads every Elf's schedules again. Only an Elf's own schedules count,
    /// each once: a folder duplicated in Finder carries copies of the original's.
    func reload() {
        var loadedSchedules: [ElfSchedule] = []
        var loadedScheduleIdentifiers: Set<UUID> = []
        var lastRunRecords: [UUID: ElfScheduleRunRecord] = [:]
        var offlineRetryDates: [UUID: Date] = [:]
        var undeliveredNotices: [UUID: ElfScheduleUndeliveredNotice] = [:]
        for elf in elfManager.elfs {
            let elfScheduleStore = ElfScheduleStore(home: elf.home)
            for storedSchedule in elfScheduleStore.schedules()
            where storedSchedule.elfIdentifier == elf.id && !loadedScheduleIdentifiers.contains(storedSchedule.id) {
                loadedSchedules.append(storedSchedule)
                loadedScheduleIdentifiers.insert(storedSchedule.id)
                if case .watch = storedSchedule.kind,
                   let offlineRetryNotBefore = elfScheduleStore.watchState(scheduleIdentifier: storedSchedule.id).offlineRetryNotBefore {
                    offlineRetryDates[storedSchedule.id] = offlineRetryNotBefore
                }
                if let undeliveredNotice = elfScheduleStore.undeliveredNotice(scheduleIdentifier: storedSchedule.id) {
                    undeliveredNotices[storedSchedule.id] = undeliveredNotice
                }
                if let lastRunRecord = elfScheduleStore.runRecords(scheduleIdentifier: storedSchedule.id).last {
                    lastRunRecords[storedSchedule.id] = lastRunRecord
                }
            }
        }
        schedules = loadedSchedules.sorted { $0.createdAt < $1.createdAt }
        lastRunRecordByScheduleIdentifier = lastRunRecords
        offlineRetryNotBeforeByScheduleIdentifier = offlineRetryDates
        undeliveredNoticeNotSavedByScheduleIdentifier = undeliveredNoticeNotSavedByScheduleIdentifier
            .filter { loadedScheduleIdentifiers.contains($0.key) }
        undeliveredNotices.merge(undeliveredNoticeNotSavedByScheduleIdentifier) { _, notSavedNotice in notSavedNotice }
        undeliveredNoticeByScheduleIdentifier = undeliveredNotices
    }

    /// True once the user has denied notifications for elfhub, so the card can say so.
    var notificationsAreOff: Bool { notificationPermission == .denied }

    /// Read when the Scheduled card appears and when elfhub becomes active, so the notice clears after the user turns notifications on.
    func refreshNotificationPermission() async {
        notificationPermission = await notificationPoster.currentPermission()
    }

    /// The user has seen what was missed; it leaves the card and the disk.
    func dismissUndeliveredNotice(scheduleIdentifier: UUID) {
        if let noticeSchedule = schedule(withIdentifier: scheduleIdentifier),
           let noticeElf = elfManager.elf(withIdentifier: noticeSchedule.elfIdentifier) {
            ElfScheduleStore(home: noticeElf.home).clearUndeliveredNotice(scheduleIdentifier: scheduleIdentifier)
        }
        undeliveredNoticeNotSavedByScheduleIdentifier[scheduleIdentifier] = nil
        undeliveredNoticeByScheduleIdentifier[scheduleIdentifier] = nil
    }

    /// Keeps something the user was meant to be told on the card until they dismiss it. Stored with the schedule,
    /// so it survives a relaunch; the newest one replaces an older one.
    private func recordUndeliveredNotice(kind: ElfScheduleUndeliveredNotice.Kind, schedule: ElfSchedule, dueAt: Date?) {
        guard let scheduleElf = elfManager.elf(withIdentifier: schedule.elfIdentifier) else { return }
        let elfScheduleStore = ElfScheduleStore(home: scheduleElf.home)
        // A schedule deleted while its notification was being posted must leave no file behind.
        guard elfScheduleStore.schedules().contains(where: { $0.id == schedule.id }) else { return }
        let undeliveredNotice = ElfScheduleUndeliveredNotice(kind: kind, dueAt: dueAt, recordedAt: now())
        do {
            try elfScheduleStore.saveUndeliveredNotice(undeliveredNotice, scheduleIdentifier: schedule.id)
            undeliveredNoticeNotSavedByScheduleIdentifier[schedule.id] = nil
        } catch {
            // By schedule id only, never the text. The notice is kept in memory so it isn't lost silently.
            companionLogger.error("A missed notice couldn't be saved for schedule \(schedule.id.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
            undeliveredNoticeNotSavedByScheduleIdentifier[schedule.id] = undeliveredNotice
        }
        undeliveredNoticeByScheduleIdentifier[schedule.id] = undeliveredNotice
    }

    func schedule(withIdentifier scheduleIdentifier: UUID) -> ElfSchedule? {
        schedules.first { $0.id == scheduleIdentifier }
    }

    /// A schedule by the short id shown to the user, or its full id; at least
    /// as many characters as a task's, so a stray one can't match.
    func schedule(withShortIdentifier shortIdentifier: String) -> ElfSchedule? {
        let loweredIdentifier = shortIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard loweredIdentifier.count >= ElfTaskScheduler.minimumShortTaskIdentifierLength else { return nil }
        return schedules.last { $0.id.uuidString.lowercased().hasPrefix(loweredIdentifier) }
    }

    // MARK: Changes

    func markChangedByAnElf(scheduleIdentifier: UUID) {
        scheduleIdentifierLastChangedByAnElf = scheduleIdentifier
    }

    /// The Elf's Scheduled card was closed, so its marked row has been seen.
    /// Another Elf's mark stays; one for a schedule since deleted goes too.
    func clearChangeMark(ofElfIdentifier elfIdentifier: String) {
        guard let markedScheduleIdentifier = scheduleIdentifierLastChangedByAnElf else { return }
        if let markedSchedule = schedule(withIdentifier: markedScheduleIdentifier), markedSchedule.elfIdentifier != elfIdentifier { return }
        scheduleIdentifierLastChangedByAnElf = nil
    }

    func add(_ schedule: ElfSchedule) throws {
        var addedSchedule = schedule
        if addedSchedule.nextDueAt == nil && !addedSchedule.isPaused {
            addedSchedule.nextDueAt = ElfSchedulePlanner.nextDueDate(after: now(), timing: addedSchedule.timing, timeZone: addedSchedule.timeZone)
        }
        try save(addedSchedule)
        // The first saved schedule is when results start arriving unasked;
        // asking at launch would be a prompt before the user wanted anything.
        notificationPoster.requestPermissionIfNotYetAsked()
        reload()
    }

    /// An edit starts a new revision; a run queued under the old one is dropped.
    func update(_ editedSchedule: ElfSchedule) throws {
        var updatedSchedule = editedSchedule
        updatedSchedule.revision = (schedule(withIdentifier: editedSchedule.id)?.revision ?? editedSchedule.revision) + 1
        updatedSchedule.nextDueAt = updatedSchedule.isPaused
            ? nil
            : ElfSchedulePlanner.nextDueDate(after: now(), timing: updatedSchedule.timing, timeZone: updatedSchedule.timeZone)
        try save(updatedSchedule)
        clearWatchRetryAndFailureState(ofSchedule: updatedSchedule)
        cancelQueuedRuns(ofScheduleIdentifier: updatedSchedule.id, recordingReason: .scheduleChangedBeforeStart)
        reload()
    }

    /// Messages was switched off: no schedule keeps an "Include Messages" tick (the tick
    /// isn't a change to what the schedule does, so its revision and timing stay).
    func clearIncludeMessagesTicks() {
        for tickedSchedule in schedules where tickedSchedule.includesMessages {
            var clearedSchedule = tickedSchedule
            clearedSchedule.includesMessages = false
            try? save(clearedSchedule)
        }
        reload()
    }

    /// Resuming plans from now: what came due while paused is neither run nor recorded.
    func setPaused(_ isPaused: Bool, scheduleIdentifier: UUID) throws {
        guard var changedSchedule = schedule(withIdentifier: scheduleIdentifier) else {
            throw ElfScheduleRunnerError.unknownSchedule(scheduleIdentifier)
        }
        changedSchedule.isPaused = isPaused
        changedSchedule.nextDueAt = isPaused
            ? nil
            : ElfSchedulePlanner.nextDueDate(after: now(), timing: changedSchedule.timing, timeZone: changedSchedule.timeZone)
        try save(changedSchedule)
        clearWatchRetryAndFailureState(ofSchedule: changedSchedule)
        if isPaused {
            cancelQueuedRuns(ofScheduleIdentifier: scheduleIdentifier, recordingReason: .pausedBeforeStart)
        }
        reload()
    }

    /// An edited or paused watch starts over: it keeps no old retry time, offline count or failure streak.
    private func clearWatchRetryAndFailureState(ofSchedule schedule: ElfSchedule) {
        guard case .watch = schedule.kind, let scheduleElf = elfManager.elf(withIdentifier: schedule.elfIdentifier) else { return }
        let elfScheduleStore = ElfScheduleStore(home: scheduleElf.home)
        var watchState = elfScheduleStore.watchState(scheduleIdentifier: schedule.id)
        guard watchState.consecutiveOfflineReadCount != nil || watchState.offlineRetryNotBefore != nil
                || watchState.consecutiveFailedCheckCount != nil
        else { return }
        watchState.consecutiveOfflineReadCount = nil
        watchState.offlineRetryNotBefore = nil
        watchState.consecutiveFailedCheckCount = nil
        try? elfScheduleStore.saveWatchState(watchState, scheduleIdentifier: schedule.id)
    }

    func delete(scheduleIdentifier: UUID) {
        guard let deletedSchedule = schedule(withIdentifier: scheduleIdentifier) else { return }
        cancelQueuedRuns(ofScheduleIdentifier: scheduleIdentifier, recordingReason: nil)
        if let scheduleElf = elfManager.elf(withIdentifier: deletedSchedule.elfIdentifier) {
            ElfScheduleStore(home: scheduleElf.home).delete(scheduleIdentifier: scheduleIdentifier)
        }
        reload()
    }

    /// A run already working goes on (Stop on its row ends it); one still
    /// waiting its turn would start under a schedule that is gone or changed.
    /// `recordingReason` is nil for a delete, which removes the run log too.
    private func cancelQueuedRuns(ofScheduleIdentifier scheduleIdentifier: UUID, recordingReason: ElfScheduleSkipReason?) {
        let queuedRuns = elfTaskScheduler.tasks.filter { $0.scheduleIdentifier == scheduleIdentifier && $0.status == .queued }
        for queuedRun in queuedRuns {
            elfTaskScheduler.cancel(taskIdentifier: queuedRun.id)
            if let recordingReason, let cancelledSchedule = schedule(withIdentifier: scheduleIdentifier) {
                appendRunRecord(
                    makeRunRecord(for: cancelledSchedule, dueAt: nil, outcome: .skipped(recordingReason), recordedAt: now(), taskIdentifier: queuedRun.id),
                    to: cancelledSchedule
                )
            }
        }
    }

    /// The start gate the task scheduler asks for each run a schedule queued.
    /// It reads the schedule from disk, so an edit or pause made a moment ago
    /// is seen even before the runner reloads. A refusal is written to the run log.
    func scheduledTaskMayStart(_ elfTask: ElfTask) -> Bool {
        guard case .schedule(let scheduleIdentifier, let queuedRevision) = elfTask.origin else { return true }
        let storedSchedule = elfManager.elf(withIdentifier: elfTask.elfIdentifier).flatMap { taskElf in
            ElfScheduleStore(home: taskElf.home).schedules().first { $0.id == scheduleIdentifier }
        }
        guard let storedSchedule, storedSchedule.revision == queuedRevision else {
            if let storedSchedule {
                appendRunRecord(makeRunRecord(for: storedSchedule, dueAt: nil, outcome: .skipped(.scheduleChangedBeforeStart), recordedAt: now(), taskIdentifier: elfTask.id), to: storedSchedule)
            }
            return false
        }
        // An id stays until its task leaves the queue (started, finished or
        // cancelled), not until the gate says yes: a task can pass the gate and
        // still wait for its Elf's slot, and must pass it again.
        runNowTaskIdentifiersNotYetStarted = runNowTaskIdentifiersNotYetStarted.filter {
            elfTaskScheduler.task(withIdentifier: $0)?.status == .queued
        }
        let isUsersRunNow = scheduleIdentifiersBeingRunNow.contains(scheduleIdentifier)
            || runNowTaskIdentifiersNotYetStarted.contains(elfTask.id)
        if isUsersRunNow { return true }
        if storedSchedule.isPaused {
            appendRunRecord(makeRunRecord(for: storedSchedule, dueAt: nil, outcome: .skipped(.pausedBeforeStart), recordedAt: now(), taskIdentifier: elfTask.id), to: storedSchedule)
            return false
        }
        return true
    }

    /// Moves a watch's pending reading to its baseline when the run it started
    /// finished done; a run that failed or was stopped leaves the baseline, so
    /// the next check runs the change again. Nothing is written for a schedule
    /// that is gone, so a deleted watch never leaves its state file behind.
    func noteTaskFinished(_ elfTask: ElfTask) {
        guard case .schedule(let scheduleIdentifier, _) = elfTask.origin,
              let taskElf = elfManager.elf(withIdentifier: elfTask.elfIdentifier)
        else { return }
        let elfScheduleStore = ElfScheduleStore(home: taskElf.home)
        guard let storedSchedule = elfScheduleStore.schedules().first(where: { $0.id == scheduleIdentifier }),
              case .watch = storedSchedule.kind
        else { return }
        var watchState = elfScheduleStore.watchState(scheduleIdentifier: scheduleIdentifier)
        guard watchState.pendingTaskIdentifier == elfTask.id else { return }
        if elfTask.status == .done {
            watchState.baselineToken = watchState.pendingToken
            watchState.baselineText = watchState.pendingText
            watchState.baselineCheckedAt = now()
        }
        watchState.pendingToken = nil
        watchState.pendingText = nil
        watchState.pendingTaskIdentifier = nil
        try? elfScheduleStore.saveWatchState(watchState, scheduleIdentifier: scheduleIdentifier)
    }

    private func save(_ schedule: ElfSchedule) throws {
        guard let scheduleElf = elfManager.elf(withIdentifier: schedule.elfIdentifier) else {
            throw ElfManagerError.unknownElf(schedule.elfIdentifier)
        }
        try ElfScheduleStore(home: scheduleElf.home).save(schedule)
    }

    private func appendRunRecord(_ runRecord: ElfScheduleRunRecord, to schedule: ElfSchedule) {
        guard let scheduleElf = elfManager.elf(withIdentifier: schedule.elfIdentifier) else { return }
        try? ElfScheduleStore(home: scheduleElf.home).appendRunRecord(runRecord, scheduleIdentifier: schedule.id)
        lastRunRecordByScheduleIdentifier[schedule.id] = runRecord
    }

    // MARK: Looking

    /// Fires what is due. Never runs twice at once: a second call while one
    /// is going returns at once (the going one reads the clock when it starts,
    /// and a due time that came after is caught by the next look).
    /// `afterWake` is a look the Mac's waking started: task and watch runs wait
    /// (once, up to `networkWaitLimitInSeconds`) for the network first, since
    /// Wi-Fi often rejoins after the first look. Reminders never wait.
    func lookNow(afterWake: Bool = false) async {
        guard !isLooking else { return }
        isLooking = true
        defer { isLooking = false }

        reload()
        let lookDate = now()
        // A reminder that never reached the user stays until they dismiss it.
        let schedulesWithoutMissedNotices = schedules.filter { undeliveredNoticeByScheduleIdentifier[$0.id] == nil }
        for finishedSchedule in Self.finishedOnceSchedulesToForget(among: schedulesWithoutMissedNotices, now: lookDate) {
            delete(scheduleIdentifier: finishedSchedule.id)
        }

        let firstDecisionByScheduleIdentifier = Self.plan(
            now: lookDate,
            schedules: schedules,
            activeScheduleIdentifiers: activeScheduleIdentifiers().union(scheduleIdentifiersBeingFired),
            offlineRetryNotBeforeByScheduleIdentifier: offlineRetryNotBeforeByScheduleIdentifier
        )
        // Reminders first, so one never waits behind an earlier task or watch run's wait for the network.
        let scheduleIdentifiersToAct = schedules
            .filter { firstDecisionByScheduleIdentifier[$0.id] != .wait }
            .sorted { firstSchedule, secondSchedule in
                if firstSchedule.kind.isReminder != secondSchedule.kind.isReminder { return firstSchedule.kind.isReminder }
                return (firstSchedule.nextDueAt ?? .distantPast) < (secondSchedule.nextDueAt ?? .distantPast)
            }
            .map(\.id)
        var hasWaitedForNetwork = false
        for scheduleIdentifier in scheduleIdentifiersToAct {
            // An earlier schedule's firing suspended this look, and the user may
            // have deleted, paused or edited this one, or pressed Run now on it,
            // meanwhile. So it is read and planned again just before it acts,
            // never saved from the copy taken before the wait.
            guard var (freshSchedule, freshDecision) = freshScheduleAndDecision(scheduleIdentifier, lookDate: lookDate) else { continue }
            // Only a run that is about to fire waits: a skip never does.
            if afterWake, !hasWaitedForNetwork, !freshSchedule.kind.isReminder, case .fire = freshDecision {
                hasWaitedForNetwork = true
                // Whether or not it came back: past the limit the run goes as it always did.
                _ = await waitForNetworkWithinLimit()
                // The wait suspended the look, so the schedule is read and planned once more.
                guard let scheduleAfterWait = freshScheduleAndDecision(scheduleIdentifier, lookDate: lookDate) else { continue }
                (freshSchedule, freshDecision) = scheduleAfterWait
            }
            await apply(freshDecision, to: freshSchedule, lookDate: lookDate)
        }
    }

    private func freshScheduleAndDecision(_ scheduleIdentifier: UUID, lookDate: Date) -> (ElfSchedule, ElfScheduleDecision)? {
        reload()
        guard let freshSchedule = schedule(withIdentifier: scheduleIdentifier),
              let freshDecision = Self.plan(
                now: lookDate,
                schedules: [freshSchedule],
                activeScheduleIdentifiers: activeScheduleIdentifiers().union(scheduleIdentifiersBeingFired),
                offlineRetryNotBeforeByScheduleIdentifier: offlineRetryNotBeforeByScheduleIdentifier
              )[scheduleIdentifier]
        else { return nil }
        return (freshSchedule, freshDecision)
    }

    /// True if the network came back before the limit ran out. The two waits
    /// race and the loser is cancelled; both must end when cancelled.
    private func waitForNetworkWithinLimit() async -> Bool {
        let waitForNetwork = self.waitForNetwork
        let networkWaitTimeout = self.networkWaitTimeout
        let networkWaitLimitInSeconds = Self.networkWaitLimitInSeconds
        return await withTaskGroup(of: Bool.self) { raceGroup in
            raceGroup.addTask { await waitForNetwork() }
            raceGroup.addTask {
                await networkWaitTimeout(networkWaitLimitInSeconds)
                return false
            }
            let firstResult = await raceGroup.next() ?? false
            raceGroup.cancelAll()
            return firstResult
        }
    }

    private func apply(_ decision: ElfScheduleDecision, to schedule: ElfSchedule, lookDate: Date) async {
        switch decision {
        case .wait:
            return
        case .skip(let dueDates, let plannedReason, let nextDueAt):
            var plannedSchedule = schedule
            plannedSchedule.nextDueAt = nextDueAt
            guard (try? save(plannedSchedule)) != nil else { return }
            // A brief held up by one left waiting on its card says so, or it would go quiet every morning.
            var reason = plannedReason
            if plannedReason == .previousRunStillGoing, let firstDueDate = dueDates.first,
               let waitingSentence = waitingBriefSentence(for: schedule, skippedDueAt: firstDueDate) {
                reason = .previousRunWaitsForYourAnswer(sentence: waitingSentence)
            }
            for dueDate in dueDates {
                appendRunRecord(makeRunRecord(for: schedule, dueAt: dueDate, outcome: .skipped(reason), recordedAt: lookDate), to: schedule)
            }
            if case .previousRunWaitsForYourAnswer(let waitingSentence) = reason {
                _ = await notificationPoster.post(ElfNotification(
                    identifier: "brief-waiting-\(schedule.id.uuidString)-\(Int(lookDate.timeIntervalSince1970))",
                    title: schedule.title,
                    body: String(
                        localized: "\(waitingSentence), so this one didn't run.",
                        comment: "Notification body: a morning brief was skipped; why it waits."
                    ),
                    route: .elfWork(elfIdentifier: schedule.elfIdentifier)
                ))
            }
        case .fire(let dueAt, let secondsLate, let skippedDueDates, let nextDueAt):
            // The next time is saved before firing, so a crash during or
            // after the firing can never fire the same due time again.
            var plannedSchedule = schedule
            plannedSchedule.nextDueAt = nextDueAt
            guard (try? save(plannedSchedule)) != nil else { return }
            for skippedDueDate in skippedDueDates {
                appendRunRecord(
                    makeRunRecord(for: schedule, dueAt: skippedDueDate, outcome: .skipped(.missed), recordedAt: lookDate), to: schedule
                )
            }
            scheduleIdentifiersBeingFired.insert(schedule.id)
            let firingResult = await firing.fire(schedule, dueAt: dueAt, secondsLate: secondsLate)
            scheduleIdentifiersBeingFired.remove(schedule.id)
            let isFirstFailedCheckInARow = keepWatchDueOrAdvanceAndUpdateFailedCheckStreak(
                schedule,
                firingResult: firingResult,
                plannedNextDueAt: nextDueAt,
                retryDueAt: skippedDueDates.last ?? dueAt
            )
            if firingResult == .reminderShownWithoutNotification {
                recordUndeliveredNotice(kind: .reminder, schedule: schedule, dueAt: dueAt)
            }
            if isFirstFailedCheckInARow {
                await notifyOfFirstFailedCheck(of: schedule, dueAt: dueAt)
            }
            let firedOutcome: ElfScheduleRunOutcome = secondsLate.map { .firedLate(secondsLate: Int($0)) } ?? .firedOnTime
            appendRunRecord(
                makeFiredRunRecord(for: schedule, dueAt: dueAt, firedOutcome: firedOutcome, firingResult: firingResult), to: schedule
            )
        }
        reload()
    }

    /// For a Morning brief whose earlier run waits for the user's answer (on
    /// its approval card or to its question): "Yesterday's brief is waiting for
    /// your answer" when that run began the day before the skipped one (in the
    /// schedule's time zone), else "The last brief…". Nil for anything else.
    private func waitingBriefSentence(for schedule: ElfSchedule, skippedDueAt: Date) -> String? {
        guard schedule.template == .morningBrief,
              let waitingRun = elfTaskScheduler.tasks.first(where: { $0.scheduleIdentifier == schedule.id && $0.status == .needsInput })
        else { return nil }
        return Self.waitingBriefSentence(waitingRunCreatedAt: waitingRun.createdAt, skippedDueAt: skippedDueAt, timeZone: schedule.timeZone)
    }

    nonisolated static func waitingBriefSentence(waitingRunCreatedAt: Date, skippedDueAt: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let dayBeforeTheSkippedRun = calendar.date(byAdding: .day, value: -1, to: skippedDueAt) ?? skippedDueAt
        if calendar.isDate(waitingRunCreatedAt, inSameDayAs: dayBeforeTheSkippedRun) {
            return String(
                localized: "Yesterday's brief is waiting for your answer",
                comment: "Why a morning brief was skipped: yesterday's still waits on its card."
            )
        }
        return String(
            localized: "The last brief is waiting for your answer",
            comment: "Why a morning brief was skipped: an older one still waits on its card."
        )
    }

    /// A watch that read offline hasn't looked at anything, so its due time isn't
    /// spent: it goes back to the time it fired for and the next look tries again,
    /// up to `mostOfflineWatchReadsInARow` in a row, then it moves on as usual. The
    /// count lives in the watch's state file. Any other result resets it. Nothing is
    /// written for a schedule that was deleted, paused or edited meanwhile. The
    /// tries are `offlineWatchRetryDelayInSeconds` apart (`offlineRetryNotBefore`).
    ///
    /// The same state keeps the streak of failed checks: a check that failed and
    /// advances the watch (not an offline read being retried) adds one, a good
    /// check clears it. Returns true for the first failure of a streak, which the
    /// caller tells the user about, so a watch that can't read never goes silent.
    private func keepWatchDueOrAdvanceAndUpdateFailedCheckStreak(
        _ firedSchedule: ElfSchedule,
        firingResult: ElfScheduleFiringResult,
        plannedNextDueAt: Date?,
        retryDueAt: Date
    ) -> Bool {
        guard case .watch = firedSchedule.kind, let scheduleElf = elfManager.elf(withIdentifier: firedSchedule.elfIdentifier) else { return false }
        let elfScheduleStore = ElfScheduleStore(home: scheduleElf.home)
        guard let storedSchedule = elfScheduleStore.schedules().first(where: { $0.id == firedSchedule.id }) else { return false }
        var watchState = elfScheduleStore.watchState(scheduleIdentifier: firedSchedule.id)
        let previousOfflineReadCount = watchState.consecutiveOfflineReadCount
        let previousRetryNotBefore = watchState.offlineRetryNotBefore
        let previousFailedCheckCount = watchState.consecutiveFailedCheckCount
        let isStillTheSameSchedule = storedSchedule.revision == firedSchedule.revision && !storedSchedule.isPaused

        var newOfflineReadCount: Int?
        var newRetryNotBefore: Date?
        var isRetryingAnOfflineRead = false
        if case .checkFailedOffline = firingResult, isStillTheSameSchedule, storedSchedule.nextDueAt == plannedNextDueAt {
            let offlineReadCount = (previousOfflineReadCount ?? 0) + 1
            if offlineReadCount < Self.mostOfflineWatchReadsInARow {
                newOfflineReadCount = offlineReadCount
                // Due stays at the fired time, so lateness stays true; the look waits for the retry time instead.
                newRetryNotBefore = now().addingTimeInterval(Self.offlineWatchRetryDelayInSeconds)
                var dueAgainSchedule = storedSchedule
                dueAgainSchedule.nextDueAt = retryDueAt
                guard (try? elfScheduleStore.save(dueAgainSchedule)) != nil else { return false }
                isRetryingAnOfflineRead = true
            }
        }

        var newFailedCheckCount = previousFailedCheckCount
        var isFirstFailedCheckInARow = false
        switch firingResult {
        case .checkFailed, .checkFailedOffline:
            if !isRetryingAnOfflineRead, isStillTheSameSchedule {
                isFirstFailedCheckInARow = (previousFailedCheckCount ?? 0) == 0
                newFailedCheckCount = (previousFailedCheckCount ?? 0) + 1
            }
        case .checkedNoChange, .taskStarted:
            newFailedCheckCount = nil
        case .reminderDelivered, .reminderShownWithoutNotification, .couldNotStart:
            break
        }

        guard newOfflineReadCount != previousOfflineReadCount || newRetryNotBefore != previousRetryNotBefore
                || newFailedCheckCount != previousFailedCheckCount
        else { return isFirstFailedCheckInARow }
        watchState.consecutiveOfflineReadCount = newOfflineReadCount
        watchState.offlineRetryNotBefore = newRetryNotBefore
        watchState.consecutiveFailedCheckCount = newFailedCheckCount
        try? elfScheduleStore.saveWatchState(watchState, scheduleIdentifier: firedSchedule.id)
        return isFirstFailedCheckInARow
    }

    /// The watch couldn't read what it looks at. Silence would read as "no change", so this says so once per
    /// streak. It names the watch, never the page's or file's words. If it can't be posted it stays on the card.
    private func notifyOfFirstFailedCheck(of schedule: ElfSchedule, dueAt: Date) async {
        let postResult = await notificationPoster.post(ElfNotification(
            identifier: "watch-failed-\(schedule.id.uuidString)-\(Int(now().timeIntervalSince1970))",
            title: String(
                localized: "Couldn't check \(schedule.title)",
                comment: "Notification title when a watch couldn't read; the watch's name."
            ),
            body: Self.watchCheckFailedBody(for: schedule),
            route: .elfWork(elfIdentifier: schedule.elfIdentifier)
        ))
        if postResult == .notPosted {
            recordUndeliveredNotice(kind: .watchCheckFailed, schedule: schedule, dueAt: dueAt)
        }
    }

    /// What the first failed check says. A one-time watch has no next check, so it must not promise one.
    nonisolated static func watchCheckFailedBody(for schedule: ElfSchedule) -> String {
        if case .once = schedule.timing {
            return String(
                localized: "We couldn't read what this watch looks at. It was a one-time watch, so it won't check again.",
                comment: "Notification body when a one-time watch couldn't read."
            )
        }
        return String(
            localized: "We couldn't read what this watch looks at. It will try again at the next check.",
            comment: "Notification body when a repeating watch couldn't read."
        )
    }

    private func makeRunRecord(
        for schedule: ElfSchedule,
        dueAt: Date?,
        outcome: ElfScheduleRunOutcome,
        recordedAt: Date,
        taskIdentifier: UUID? = nil
    ) -> ElfScheduleRunRecord {
        ElfScheduleRunRecord(
            id: UUID(),
            scheduleRevision: schedule.revision,
            dueAt: dueAt,
            recordedAt: recordedAt,
            outcome: outcome,
            taskIdentifier: taskIdentifier
        )
    }

    private func makeFiredRunRecord(
        for schedule: ElfSchedule,
        dueAt: Date?,
        firedOutcome: ElfScheduleRunOutcome,
        firingResult: ElfScheduleFiringResult
    ) -> ElfScheduleRunRecord {
        switch firingResult {
        case .reminderDelivered, .reminderShownWithoutNotification:
            return makeRunRecord(for: schedule, dueAt: dueAt, outcome: firedOutcome, recordedAt: now())
        case .taskStarted(let taskIdentifier):
            return makeRunRecord(for: schedule, dueAt: dueAt, outcome: firedOutcome, recordedAt: now(), taskIdentifier: taskIdentifier)
        case .checkedNoChange:
            return makeRunRecord(for: schedule, dueAt: dueAt, outcome: .checkedNoChange, recordedAt: now())
        case .checkFailed(let reason), .checkFailedOffline(let reason):
            return makeRunRecord(for: schedule, dueAt: dueAt, outcome: .checkFailed(reason: reason), recordedAt: now())
        case .couldNotStart(let reason):
            return makeRunRecord(for: schedule, dueAt: dueAt, outcome: .skipped(.couldNotStart(reason: reason)), recordedAt: now())
        }
    }

    /// Runs the schedule now, once, without touching its next due time.
    /// Returns nil while one of its runs is still going.
    func runNow(scheduleIdentifier: UUID) async -> ElfScheduleRunRecord? {
        guard let schedule = schedule(withIdentifier: scheduleIdentifier),
              !activeScheduleIdentifiers().union(scheduleIdentifiersBeingFired).contains(scheduleIdentifier)
        else { return nil }
        scheduleIdentifiersBeingFired.insert(scheduleIdentifier)
        scheduleIdentifiersBeingRunNow.insert(scheduleIdentifier)
        let firingResult = await firing.fire(schedule, dueAt: nil, secondsLate: nil)
        scheduleIdentifiersBeingRunNow.remove(scheduleIdentifier)
        scheduleIdentifiersBeingFired.remove(scheduleIdentifier)
        if case .taskStarted(let taskIdentifier) = firingResult,
           elfTaskScheduler.task(withIdentifier: taskIdentifier)?.status == .queued {
            runNowTaskIdentifiersNotYetStarted.insert(taskIdentifier)
        }
        if firingResult == .reminderShownWithoutNotification {
            recordUndeliveredNotice(kind: .reminder, schedule: schedule, dueAt: nil)
        }
        let runRecord = makeFiredRunRecord(for: schedule, dueAt: nil, firedOutcome: .ranNow, firingResult: firingResult)
        appendRunRecord(runRecord, to: schedule)
        return runRecord
    }

    // MARK: The loop

    func start() {
        guard loopTask == nil else { return }
        wakeObserver = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.lookNow(afterWake: true) }
        }
        let sleeper = self.sleeper
        loopTask = Task { [weak self] in
            await sleeper(Self.secondsAfterLaunch)
            while !Task.isCancelled {
                // `self` is held only inside this call, never across the sleep.
                guard let secondsToSleep = await self?.lookAndComputeSecondsToSleep() else { return }
                await sleeper(secondsToSleep)
            }
        }
    }

    func stop() {
        loopTask?.cancel()
        loopTask = nil
        if let wakeObserver {
            workspaceNotificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = nil
    }

    private func lookAndComputeSecondsToSleep() async -> TimeInterval {
        await lookNow()
        return Self.secondsUntilNextLook(
            now: now(), schedules: schedules, offlineRetryNotBeforeByScheduleIdentifier: offlineRetryNotBeforeByScheduleIdentifier
        )
    }
}
