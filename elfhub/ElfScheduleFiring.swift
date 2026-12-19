//
//  ElfScheduleFiring.swift
//  elfhub
//
//  What a due schedule does. A reminder is delivered with no model call: a
//  macOS notification and a spoken line. A scheduled task is queued with the
//  task scheduler, as a background task of its Elf, and starts only while the
//  schedule still matches (ElfScheduleRunner.scheduledTaskMayStart). At a
//  spend limit a task, or a watch that would call the model, is skipped with
//  the reason on its run record; a reminder never calls a model and fires.
//

import Foundation

/// What the user is told when a reminder comes due.
nonisolated struct ElfReminderAnnouncement: Equatable, Sendable {
    let spokenLine: String
    let notification: ElfNotification
}

nonisolated enum ElfReminderText {
    /// "15:00" for a reminder that is at least as late as the runner's
    /// on-time tolerance (said as "(it was due at 15:00)"), else nil.
    private static func lateDueTimeText(dueAt: Date?, secondsLate: TimeInterval?, timeZone: TimeZone, locale: Locale) -> String? {
        guard let dueAt, let secondsLate, secondsLate >= ElfScheduleRunner.onTimeToleranceInSeconds else { return nil }
        return dueAt.formatted(Date.FormatStyle(locale: locale, timeZone: timeZone).hour().minute())
    }

    static func spokenLine(
        reminderText: String,
        elfName: String,
        isMainElf: Bool,
        dueAt: Date?,
        secondsLate: TimeInterval?,
        timeZone: TimeZone,
        locale: Locale
    ) -> String {
        let dueTimeText = lateDueTimeText(dueAt: dueAt, secondsLate: secondsLate, timeZone: timeZone, locale: locale)
        switch (isMainElf, dueTimeText) {
        case (true, nil):
            return String(localized: "Reminder: \(reminderText)", comment: "Spoken when the main Elf's reminder comes due.")
        case (true, let dueTimeText?):
            return String(
                localized: "Reminder: \(reminderText) (it was due at \(dueTimeText))",
                comment: "Spoken when the main Elf's reminder comes due late; ends with its due time."
            )
        case (false, nil):
            return String(
                localized: "Reminder from \(elfName): \(reminderText)",
                comment: "Spoken when a side Elf's reminder comes due; names the Elf."
            )
        case (false, let dueTimeText?):
            return String(
                localized: "Reminder from \(elfName): \(reminderText) (it was due at \(dueTimeText))",
                comment: "Spoken when a side Elf's reminder comes due late; names the Elf and the due time."
            )
        }
    }

    static func notification(
        for schedule: ElfSchedule,
        elfName: String,
        isMainElf: Bool,
        dueAt: Date?,
        secondsLate: TimeInterval?,
        conversationStillExists: Bool,
        locale: Locale
    ) -> ElfNotification {
        let reminderText: String
        if case .reminder(let text) = schedule.kind { reminderText = text } else { reminderText = schedule.title }
        let identifierTime = Int((dueAt ?? Date()).timeIntervalSince1970)
        let dueTimeText = lateDueTimeText(dueAt: dueAt, secondsLate: secondsLate, timeZone: schedule.timeZone, locale: locale)
        let notificationBody = dueTimeText.map { dueTimeText in
            String(
                localized: "\(reminderText) (it was due at \(dueTimeText))",
                comment: "Notification body of a reminder that came due late; ends with its due time."
            )
        } ?? reminderText
        let route: ElfNotificationRoute
        if conversationStillExists, let originConversationIdentifier = schedule.originConversationIdentifier {
            route = .chat(conversationIdentifier: originConversationIdentifier)
        } else {
            route = .elfWork(elfIdentifier: schedule.elfIdentifier)
        }
        return ElfNotification(
            identifier: "reminder-\(schedule.id.uuidString)-\(identifierTime)",
            title: isMainElf
                ? String(localized: "Reminder", comment: "Notification title of the main Elf's reminder.")
                : String(localized: "Reminder from \(elfName)", comment: "Notification title of a side Elf's reminder; names the Elf."),
            body: notificationBody,
            route: route
        )
    }
}

@MainActor
final class LiveElfScheduleFiring: ElfScheduleFiring {
    private let elfManager: ElfManager
    private let elfTaskScheduler: ElfTaskScheduler
    private let notificationPoster: ElfNotificationPosting
    private let presentReminder: (ElfReminderAnnouncement) -> Void
    private let conversationStillExists: (UUID) -> Bool
    private let locale: Locale
    private let watchReader: ElfScheduleWatchReader?
    private let now: () -> Date
    private let spendLimitStopReason: (String) -> String?

    /// `conversationStillExists` lets a reminder's notification open the chat
    /// it was made in; without it a click opens the Elf's page.
    /// `spendLimitStopReason` gets the schedule's Elf identifier and says why
    /// that Elf's background work is stopped by a spend limit now (the
    /// error's short reason), or nil when it may run.
    init(
        elfManager: ElfManager,
        elfTaskScheduler: ElfTaskScheduler,
        notificationPoster: ElfNotificationPosting,
        presentReminder: @escaping (ElfReminderAnnouncement) -> Void,
        conversationStillExists: @escaping (UUID) -> Bool = { _ in false },
        locale: Locale = .autoupdatingCurrent,
        watchReader: ElfScheduleWatchReader? = nil,
        now: @escaping () -> Date = Date.init,
        spendLimitStopReason: @escaping (String) -> String? = { _ in nil }
    ) {
        self.elfManager = elfManager
        self.elfTaskScheduler = elfTaskScheduler
        self.notificationPoster = notificationPoster
        self.presentReminder = presentReminder
        self.conversationStillExists = conversationStillExists
        self.locale = locale
        self.watchReader = watchReader
        self.now = now
        self.spendLimitStopReason = spendLimitStopReason
    }

    func fire(_ schedule: ElfSchedule, dueAt: Date?, secondsLate: TimeInterval?) async -> ElfScheduleFiringResult {
        // A newer elfhub's template has limits this build doesn't know: its runs
        // would otherwise get every tool an ordinary run gets.
        if !schedule.kind.isReminder, let template = schedule.template, !template.isRecognized {
            return .couldNotStart(reason: ElfScheduleTemplate.madeByANewerElfhubReason)
        }
        switch schedule.kind {
        case .reminder(let reminderText):
            guard let reminderElf = elfManager.elf(withIdentifier: schedule.elfIdentifier) else {
                return .couldNotStart(reason: "the Elf for this schedule is gone")
            }
            let isMainElf = reminderElf.id == ElfManager.mainElfIdentifier
            let elfName = reminderElf.configuration.identity.name
            let originConversationStillExists = schedule.originConversationIdentifier.map(conversationStillExists) ?? false
            let announcement = ElfReminderAnnouncement(
                spokenLine: ElfReminderText.spokenLine(
                    reminderText: reminderText, elfName: elfName, isMainElf: isMainElf, dueAt: dueAt,
                    secondsLate: secondsLate, timeZone: schedule.timeZone, locale: locale
                ),
                notification: ElfReminderText.notification(
                    for: schedule, elfName: elfName, isMainElf: isMainElf, dueAt: dueAt, secondsLate: secondsLate,
                    conversationStillExists: originConversationStillExists, locale: locale
                )
            )
            // Spoken first: the spoken line and pill never wait on the notification daemon.
            presentReminder(announcement)
            let postResult = await notificationPoster.post(announcement.notification)
            return postResult == .posted ? .reminderDelivered : .reminderShownWithoutNotification
        case .watch(let watch):
            return await fireWatch(schedule, watch: watch)
        case .task:
            // Skipped, not queued to pause at once: the reason goes on the run's record.
            if let spendLimitStopReason = spendLimitStopReason(schedule.elfIdentifier) {
                return .couldNotStart(reason: spendLimitStopReason)
            }
            do {
                let queuedTask = try elfTaskScheduler.enqueue(
                    elfIdentifier: schedule.elfIdentifier,
                    instruction: schedule.instruction,
                    originConversationIdentifier: schedule.originConversationIdentifier,
                    title: schedule.title,
                    origin: .schedule(identifier: schedule.id, revision: schedule.revision),
                    includesMessages: schedule.includesMessages,
                    scheduleTemplate: schedule.template
                )
                return .taskStarted(taskIdentifier: queuedTask.id)
            } catch {
                return .couldNotStart(reason: error.localizedDescription)
            }
        }
    }

    /// Reads the file or page first. A model is called only when it differs
    /// from what the last finished run saw (or there was no earlier run, or the
    /// last run didn't finish); otherwise nothing is queued and nothing posted.
    private func fireWatch(_ schedule: ElfSchedule, watch: ElfScheduleWatch) async -> ElfScheduleFiringResult {
        guard let watchElf = elfManager.elf(withIdentifier: schedule.elfIdentifier) else {
            return .couldNotStart(reason: "the Elf for this schedule is gone")
        }
        guard let watchReader else { return .couldNotStart(reason: "watches aren't set up") }
        let reading: ElfScheduleWatchReading
        switch await watchReader.read(watch.target, elf: watchElf) {
        case .success(let readReading): reading = readReading
        case .failure(.offline(let reason)): return .checkFailedOffline(reason: reason)
        case .failure(let problem): return .checkFailed(reason: problem.modelText)
        }

        // The read took time: a schedule deleted meanwhile must leave no state file behind.
        let elfScheduleStore = ElfScheduleStore(home: watchElf.home)
        guard elfScheduleStore.schedules().contains(where: { $0.id == schedule.id }) else {
            return .couldNotStart(reason: "the schedule was deleted")
        }
        var watchState = elfScheduleStore.watchState(scheduleIdentifier: schedule.id)
        // The task a pending reading waits on, else the last run that queued a task.
        let previousRunTaskIdentifier = watchState.pendingTaskIdentifier
            ?? elfScheduleStore.runRecords(scheduleIdentifier: schedule.id).last(where: { $0.taskIdentifier != nil })?.taskIdentifier
        let previousRunTaskStatus = previousRunTaskIdentifier.flatMap { elfTaskScheduler.task(withIdentifier: $0)?.status }
        let decision = ElfScheduleWatchPlanner.decision(
            currentToken: reading.token, state: watchState, previousRunTaskStatus: previousRunTaskStatus
        )
        guard case .callModel(let reason) = decision else {
            if !watch.notifiesOnlyWhenChanged {
                // One per check: a repeated identifier would replace the earlier notice instead of adding one.
                _ = await notificationPoster.post(ElfNotification(
                    identifier: "watch-\(schedule.id.uuidString)-\(Int(now().timeIntervalSince1970))",
                    title: schedule.title,
                    body: String(localized: "Checked: no change.", comment: "Notification body when a watch found no change."),
                    route: .elfWork(elfIdentifier: schedule.elfIdentifier)
                ))
            }
            return .checkedNoChange
        }
        // The model would be called now. At a spend limit the run is skipped and
        // nothing is kept as seen, so the next check after the limit is raised
        // still runs on this change.
        if let spendLimitStopReason = spendLimitStopReason(schedule.elfIdentifier) {
            return .couldNotStart(reason: spendLimitStopReason)
        }

        let runNote = ElfScheduleWatchNote.text(
            target: watch.target, reason: reason, previousText: watchState.baselineText, currentText: reading.text,
            checkedAt: now(), timeZone: schedule.timeZone
        )
        let sourceResource: Set<ElfOutsideResource>
        let sourceInfluence: Set<ElfChangeLogEntry.Influence>
        switch watch.target {
        case .file: (sourceResource, sourceInfluence) = ([.userFolders], [.file])
        case .page: (sourceResource, sourceInfluence) = ([.web], [.web])
        }
        do {
            let queuedTask = try elfTaskScheduler.enqueue(
                elfIdentifier: schedule.elfIdentifier,
                // Never the watched text: an instruction counts as the user's own words.
                instruction: schedule.instruction,
                originConversationIdentifier: schedule.originConversationIdentifier,
                title: schedule.title,
                origin: .schedule(identifier: schedule.id, revision: schedule.revision),
                scheduledRunNote: runNote,
                // The worker starts as if it had read the source: it can't mix web and folders, and what it changes is flagged.
                usedResources: sourceResource,
                influencedBy: sourceInfluence,
                includesMessages: schedule.includesMessages,
                scheduleTemplate: schedule.template
            )
            // No suspension since the enqueue, so the run can't have finished yet.
            watchState.pendingToken = reading.token
            watchState.pendingText = reading.text
            watchState.pendingTaskIdentifier = queuedTask.id
            try? elfScheduleStore.saveWatchState(watchState, scheduleIdentifier: schedule.id)
            return .taskStarted(taskIdentifier: queuedTask.id)
        } catch {
            return .couldNotStart(reason: error.localizedDescription)
        }
    }
}
