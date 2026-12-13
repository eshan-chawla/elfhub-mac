//
//  ElfScheduleFiring.swift
//  elfhub
//
//  What a due schedule does. A reminder is delivered with no model call: a
//  macOS notification and a spoken line. A scheduled task is queued with the
//  task scheduler, as a background task of its Elf, and starts only while the
//  schedule still matches (ElfScheduleRunner.scheduledTaskMayStart).
//

import Foundation

/// What the user is told when a reminder comes due.
nonisolated struct ElfReminderAnnouncement: Equatable, Sendable {
    let spokenLine: String
    let notification: ElfNotification
}

nonisolated enum ElfReminderText {
    /// " (it was due at 15:00)" for a reminder that is at least as late as
    /// the runner's on-time tolerance, else nothing.
    private static func lateSuffix(dueAt: Date?, secondsLate: TimeInterval?, timeZone: TimeZone, locale: Locale) -> String {
        guard let dueAt, let secondsLate, secondsLate >= ElfScheduleRunner.onTimeToleranceInSeconds else { return "" }
        let dueTimeText = dueAt.formatted(Date.FormatStyle(locale: locale, timeZone: timeZone).hour().minute())
        return " (it was due at \(dueTimeText))"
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
        let prefix = isMainElf ? "Reminder: " : "Reminder from \(elfName): "
        return prefix + reminderText + lateSuffix(dueAt: dueAt, secondsLate: secondsLate, timeZone: timeZone, locale: locale)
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
        let route: ElfNotificationRoute
        if conversationStillExists, let originConversationIdentifier = schedule.originConversationIdentifier {
            route = .chat(conversationIdentifier: originConversationIdentifier)
        } else {
            route = .elfWork(elfIdentifier: schedule.elfIdentifier)
        }
        return ElfNotification(
            identifier: "reminder-\(schedule.id.uuidString)-\(identifierTime)",
            title: isMainElf ? "Reminder" : "Reminder from \(elfName)",
            body: reminderText + lateSuffix(dueAt: dueAt, secondsLate: secondsLate, timeZone: schedule.timeZone, locale: locale),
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

    /// `conversationStillExists` lets a reminder's notification open the chat
    /// it was made in; without it a click opens the Elf's page.
    init(
        elfManager: ElfManager,
        elfTaskScheduler: ElfTaskScheduler,
        notificationPoster: ElfNotificationPosting,
        presentReminder: @escaping (ElfReminderAnnouncement) -> Void,
        conversationStillExists: @escaping (UUID) -> Bool = { _ in false },
        locale: Locale = .autoupdatingCurrent
    ) {
        self.elfManager = elfManager
        self.elfTaskScheduler = elfTaskScheduler
        self.notificationPoster = notificationPoster
        self.presentReminder = presentReminder
        self.conversationStillExists = conversationStillExists
        self.locale = locale
    }

    func fire(_ schedule: ElfSchedule, dueAt: Date?, secondsLate: TimeInterval?) async -> ElfScheduleFiringResult {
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
            notificationPoster.post(announcement.notification)
            presentReminder(announcement)
            return .reminderDelivered
        case .watch:
            // Compile-only placeholder: Task 3.2 replaces it with the real check and run.
            return .couldNotStart(reason: "watches aren't supported yet")
        case .task:
            do {
                let queuedTask = try elfTaskScheduler.enqueue(
                    elfIdentifier: schedule.elfIdentifier,
                    instruction: schedule.instruction,
                    originConversationIdentifier: schedule.originConversationIdentifier,
                    title: schedule.title,
                    origin: .schedule(identifier: schedule.id, revision: schedule.revision)
                )
                return .taskStarted(taskIdentifier: queuedTask.id)
            } catch {
                return .couldNotStart(reason: error.localizedDescription)
            }
        }
    }
}
