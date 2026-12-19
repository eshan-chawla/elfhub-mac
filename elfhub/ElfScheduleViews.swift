//
//  ElfScheduleViews.swift
//  elfhub
//
//  The Scheduled card on an Elf's page: each schedule with its next run, what
//  happened last time, and pause, Run now, Edit and Delete. The words and the
//  edit sheet's draft are plain values so they can be tested without a view.
//

import SwiftUI

// MARK: - Words

nonisolated enum ElfScheduleRowText {

    private static func dateFormatter(timeZone: TimeZone, locale: Locale, template: String) -> DateFormatter {
        let dateFormatter = DateFormatter()
        dateFormatter.locale = locale
        dateFormatter.timeZone = timeZone
        dateFormatter.setLocalizedDateFormatFromTemplate(template)
        return dateFormatter
    }

    private static func dateText(_ date: Date, timeZone: TimeZone, locale: Locale) -> String {
        dateFormatter(timeZone: timeZone, locale: locale, template: "EEEdMMM").string(from: date)
    }

    private static func timeText(_ date: Date, timeZone: TimeZone, locale: Locale) -> String {
        let timeFormatter = DateFormatter()
        timeFormatter.locale = locale
        timeFormatter.timeZone = timeZone
        timeFormatter.dateStyle = .none
        timeFormatter.timeStyle = .short
        return timeFormatter.string(from: date)
    }

    private static func timeOfDayText(hour: Int, minute: Int, timeZone: TimeZone, locale: Locale) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let timeOfDay = calendar.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: hour, minute: minute)) ?? Date()
        return timeText(timeOfDay, timeZone: timeZone, locale: locale)
    }

    private static func dateAndTimeText(_ date: Date, timeZone: TimeZone, locale: Locale) -> String {
        "\(dateText(date, timeZone: timeZone, locale: locale)), \(timeText(date, timeZone: timeZone, locale: locale))"
    }

    static func timingLine(for schedule: ElfSchedule, locale: Locale) -> String {
        let timeZone = schedule.timeZone
        var timingLine: String
        switch schedule.timing {
        case .once(let dueDate):
            let dueDateText = dateAndTimeText(dueDate, timeZone: timeZone, locale: locale)
            timingLine = String(
                localized: "Once, \(dueDateText)",
                comment: "Scheduled card: timing of a one-time schedule; a date and time."
            )
        case .daily(let hour, let minute):
            let timeOfDay = timeOfDayText(hour: hour, minute: minute, timeZone: timeZone, locale: locale)
            timingLine = String(
                localized: "Every day at \(timeOfDay)",
                comment: "Scheduled card: timing of a daily schedule; a time of day."
            )
        case .weekdays(let hour, let minute):
            let timeOfDay = timeOfDayText(hour: hour, minute: minute, timeZone: timeZone, locale: locale)
            timingLine = String(
                localized: "Weekdays at \(timeOfDay)",
                comment: "Scheduled card: timing of a weekday schedule; a time of day."
            )
        case .weekly(let weekday, let hour, let minute):
            var weekdayLocaleCalendar = Calendar(identifier: .gregorian)
            weekdayLocaleCalendar.locale = locale
            let weekdayName = weekdayLocaleCalendar.weekdaySymbols[(weekday - 1) % 7]
            let timeOfDay = timeOfDayText(hour: hour, minute: minute, timeZone: timeZone, locale: locale)
            timingLine = String(
                localized: "Every \(weekdayName) at \(timeOfDay)",
                comment: "Scheduled card: timing of a weekly schedule; a weekday, then a time."
            )
        }
        if timeZone.identifier != TimeZone.current.identifier {
            timingLine = String(
                localized: "\(timingLine) (\(schedule.timeZoneIdentifier) time)",
                comment: "Scheduled card: timing followed by the schedule's own time zone."
            )
        }
        if case .watch(let watch) = schedule.kind {
            let watchedName = watchedThingName(of: watch.target)
            return String(
                localized: "Checks \(watchedName) · \(timingLine)",
                comment: "Scheduled card: a watch's line; a file or site name, then its timing."
            )
        }
        return timingLine
    }

    /// The file's name or the page's host: enough to tell watches apart without showing a whole path or address.
    private static func watchedThingName(of target: ElfScheduleWatch.Target) -> String {
        switch target {
        case .file(_, let relativePath):
            return (relativePath as NSString).lastPathComponent
        case .page(let url):
            return url.host ?? url.absoluteString
        }
    }

    static func nextLine(for schedule: ElfSchedule, isRunning: Bool, locale: Locale) -> String {
        if isRunning { return String(localized: "Running now", comment: "Scheduled card: a schedule running at the moment.") }
        if schedule.isPaused { return String(localized: "Paused", comment: "Scheduled card: a paused schedule.") }
        guard let nextDueAt = schedule.nextDueAt else {
            return String(localized: "Done", comment: "Scheduled card: a schedule with no further runs.")
        }
        let nextDueText = dateAndTimeText(nextDueAt, timeZone: schedule.timeZone, locale: locale)
        return String(localized: "Next \(nextDueText)", comment: "Scheduled card: when a schedule runs next; a date and time.")
    }

    static func lastRunLine(for runRecord: ElfScheduleRunRecord, timeZone: TimeZone, locale: Locale, now: Date = Date()) -> String {
        let whenText = dateAndTimeText(runRecord.dueAt ?? runRecord.recordedAt, timeZone: timeZone, locale: locale)
        switch runRecord.outcome {
        case .ranNow:
            let ranNowText = dateAndTimeText(runRecord.recordedAt, timeZone: timeZone, locale: locale)
            return String(localized: "Run now \(ranNowText)", comment: "Scheduled card: last run started by Run now; a date and time.")
        case .checkedNoChange:
            // A check made today needs no date; an older one does, so a quiet watch's age is clear.
            let checkedAt = runRecord.dueAt ?? runRecord.recordedAt
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            if calendar.isDate(checkedAt, inSameDayAs: now) {
                let checkedTimeText = timeText(checkedAt, timeZone: timeZone, locale: locale)
                return String(
                    localized: "Checked \(checkedTimeText), no change",
                    comment: "Scheduled card: a watch's last check today; a time."
                )
            }
            return String(localized: "Checked \(whenText), no change", comment: "Scheduled card: a watch's last check; a date and time.")
        case .checkFailed(let reason):
            return String(
                localized: "Couldn't check \(whenText): \(reason)",
                comment: "Scheduled card: a watch's failed check; a date and time, then why."
            )
        case .firedOnTime:
            return String(localized: "\(whenText) · on time", comment: "Scheduled card: last run happened on time.")
        case .firedLate(let secondsLate):
            let latenessText = lateness(secondsLate: secondsLate)
            return String(localized: "\(whenText) · \(latenessText)", comment: "Scheduled card: last run's time, then how late it was.")
        case .skipped(.missed):
            return String(
                localized: "\(whenText) · skipped: the Mac was asleep or elfhub was closed",
                comment: "Scheduled card: run skipped while the Mac slept."
            )
        case .skipped(.previousRunStillGoing):
            return String(
                localized: "\(whenText) · skipped: the last run was still going",
                comment: "Scheduled card: run skipped as the previous one ran."
            )
        case .skipped(.previousRunWaitsForYourAnswer(let sentence)):
            return String(localized: "\(whenText) · skipped: \(sentence)", comment: "Scheduled card: run skipped; then why.")
        case .skipped(.scheduleChangedBeforeStart):
            return String(
                localized: "\(whenText) · not started: the schedule changed",
                comment: "Scheduled card: run not started as the schedule changed."
            )
        case .skipped(.pausedBeforeStart):
            return String(localized: "\(whenText) · not started: paused", comment: "Scheduled card: run not started as it was paused.")
        case .skipped(.couldNotStart(let reason)):
            return String(localized: "\(whenText) · couldn't start: \(reason)", comment: "Scheduled card: run couldn't start; then why.")
        }
    }

    /// Said on the card for a schedule made from a newer elfhub's template: its runs are refused.
    static func templateNote(for schedule: ElfSchedule) -> String? {
        guard let template = schedule.template, !template.isRecognized else { return nil }
        return String(localized: "Made by a newer elfhub — update to run it", comment: "Scheduled card: schedule from a newer app version.")
    }

    /// What stays on the card when the user wasn't told: the reminder's name, or that a watch couldn't check.
    static func undeliveredLine(for schedule: ElfSchedule, notice: ElfScheduleUndeliveredNotice) -> String {
        switch notice.kind {
        case .reminder: String(localized: "Missed: \(schedule.title)", comment: "Scheduled card: a reminder the user wasn't told about.")
        case .watchCheckFailed:
            String(
                localized: "Missed: couldn't check \(schedule.title)",
                comment: "Scheduled card: a watch whose failed check wasn't shown."
            )
        }
    }

    static func lateness(secondsLate: Int) -> String {
        let totalMinutes = max(1, Int((Double(secondsLate) / 60).rounded()))
        if totalMinutes < 60 {
            return String(localized: "late by \(totalMinutes) min", comment: "Scheduled card: how late a run was, in minutes.")
        }
        if totalMinutes < 24 * 60 {
            let hours = totalMinutes / 60
            let remainingMinutes = totalMinutes % 60
            return remainingMinutes == 0
                ? String(localized: "late by \(hours) h", comment: "Scheduled card: how late a run was, in hours.")
                : String(
                    localized: "late by \(hours) h \(remainingMinutes) min",
                    comment: "Scheduled card: how late a run was, in hours and minutes."
                )
        }
        let days = max(1, Int((Double(secondsLate) / 86_400).rounded()))
        return days == 1
            ? String(localized: "late by 1 day", comment: "Scheduled card: a run was a day late.")
            : String(localized: "late by \(days) days", comment: "Scheduled card: how late a run was, in days.")
    }
}

/// The card's notice for when the user has turned notifications off for elfhub.
nonisolated enum ElfScheduleNotificationsOffNotice {
    static let message = String(
        localized: "Notifications are off for elfhub",
        comment: "Scheduled card: notice when notifications are off."
    )
    static let explanation = String(
        localized: "A reminder is still spoken, but no banner shows. Turn them on to be told when you're away.",
        comment: "Scheduled card: explanation under the notifications-off notice."
    )
    static let buttonTitle = String(localized: "Open System Settings", comment: "Scheduled card: button on the notifications-off notice.")

    /// The Notifications pane, on elfhub's own entry when the app's bundle id is known.
    static func settingsURL(bundleIdentifier: String?) -> URL {
        let notificationsPaneAddress = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return URL(string: notificationsPaneAddress)! }
        return URL(string: "\(notificationsPaneAddress)?id=\(bundleIdentifier)") ?? URL(string: notificationsPaneAddress)!
    }
}

// MARK: - Edit draft

nonisolated enum ElfScheduleRepeatChoice: String, CaseIterable, Identifiable, Equatable {
    case once = "Once"
    case daily = "Every day"
    case weekdays = "Weekdays"
    case weekly = "Every week"

    var id: String { rawValue }

    /// The choice's name in the Repeat pickers.
    var displayName: String {
        switch self {
        case .once: return String(localized: "Once", comment: "Schedule sheets: Repeat choice for a one-time schedule.")
        case .daily: return String(localized: "Every day", comment: "Schedule sheets: Repeat choice for a daily schedule.")
        case .weekdays: return String(localized: "Weekdays", comment: "Schedule sheets: Repeat choice for weekdays only.")
        case .weekly: return String(localized: "Every week", comment: "Schedule sheets: Repeat choice for a weekly schedule.")
        }
    }
}

/// What the edit sheet changes. The id and the revision stay as they were; the
/// hosts the user gave stay, with the hosts of addresses newly typed in the edit added.
/// `ElfScheduleRunner.update` raises the revision.
nonisolated struct ElfScheduleEditDraft: Equatable {
    var title: String
    var text: String
    let isReminder: Bool
    var repeatChoice: ElfScheduleRepeatChoice
    /// Calendar numbering, 1 Sunday … 7 Saturday; used by a weekly schedule.
    var weekday: Int
    /// Any moment on the day a one-time schedule is due; the time comes from `hour` and `minute`.
    var onceDay: Date
    var hour: Int
    var minute: Int
    /// Only a watch has this; editing it never changes what is watched.
    let isWatch: Bool
    var notifiesOnlyWhenChanged: Bool
    /// The user's "Include Messages" tick, as the schedule has it.
    var includesMessages: Bool
    /// The words the sheet opened with. Addresses already in them are not the user's typing, so they unlock nothing.
    private let textTheSheetOpenedWith: String

    init(schedule: ElfSchedule) {
        title = schedule.title
        includesMessages = schedule.includesMessages
        if case .watch(let watch) = schedule.kind {
            isWatch = true
            notifiesOnlyWhenChanged = watch.notifiesOnlyWhenChanged
        } else {
            isWatch = false
            notifiesOnlyWhenChanged = true
        }
        isReminder = { if case .reminder = schedule.kind { return true } else { return false } }()
        if case .reminder(let reminderText) = schedule.kind {
            text = reminderText
        } else if isWatch, schedule.instruction == ElfScheduleDraft.defaultWatchInstruction {
            // The default is the model's wording, never shown: an empty field means "use the default".
            text = ""
        } else {
            text = schedule.instruction
        }
        textTheSheetOpenedWith = text

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = schedule.timeZone
        switch schedule.timing {
        case .once(let dueDate):
            repeatChoice = .once
            weekday = calendar.component(.weekday, from: dueDate)
            onceDay = dueDate
            hour = calendar.component(.hour, from: dueDate)
            minute = calendar.component(.minute, from: dueDate)
        case .daily(let dailyHour, let dailyMinute):
            repeatChoice = .daily
            weekday = calendar.component(.weekday, from: schedule.createdAt)
            onceDay = schedule.createdAt
            hour = dailyHour
            minute = dailyMinute
        case .weekdays(let weekdaysHour, let weekdaysMinute):
            repeatChoice = .weekdays
            weekday = calendar.component(.weekday, from: schedule.createdAt)
            onceDay = schedule.createdAt
            hour = weekdaysHour
            minute = weekdaysMinute
        case .weekly(let weeklyWeekday, let weeklyHour, let weeklyMinute):
            repeatChoice = .weekly
            weekday = weeklyWeekday
            onceDay = schedule.createdAt
            hour = weeklyHour
            minute = weeklyMinute
        }
    }

    /// The same refusal the Elf path has for keys, passwords and card, health or insurance numbers.
    var holdsASecretOrPersonalNumber: Bool {
        [title, text].contains(where: ElfScheduleTextCheck.holdsASecretOrPersonalNumber)
    }

    /// A watch's words are optional (empty saves the default instruction), as in the Add form.
    var isComplete: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (isWatch || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func applied(to schedule: ElfSchedule, now: Date) -> Result<ElfSchedule, ElfScheduleTimingProblem> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = schedule.timeZone

        let editedTiming: ElfScheduleTiming
        switch repeatChoice {
        case .once:
            let dayStart = calendar.startOfDay(for: onceDay)
            guard let dueDate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: dayStart),
                  dueDate > now
            else { return .failure(.inThePast(nowText: "")) }
            editedTiming = .once(dueDate)
        case .daily:
            editedTiming = .daily(hour: hour, minute: minute)
        case .weekdays:
            editedTiming = .weekdays(hour: hour, minute: minute)
        case .weekly:
            editedTiming = .weekly(weekday: weekday, hour: hour, minute: minute)
        }

        var editedSchedule = schedule
        editedSchedule.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        editedSchedule.instruction = isWatch && trimmedText.isEmpty ? ElfScheduleDraft.defaultWatchInstruction : trimmedText
        // Only addresses the user added in this edit are their own words; those already in the stored
        // instruction (an Elf wrote it, maybe after reading a page) stay as locked as before.
        let hostsInTheOpeningText = Set(ElfScheduleTypedAddresses.hosts(in: [textTheSheetOpenedWith]))
        let hostsTypedInTheEdit = ElfScheduleTypedAddresses.hosts(in: [trimmedText]).filter { !hostsInTheOpeningText.contains($0) }
        editedSchedule.allowedAddressHosts = Set(schedule.allowedAddressHosts + hostsTypedInTheEdit).sorted()
        if isReminder {
            editedSchedule.kind = .reminder(text: trimmedText)
        }
        if case .watch(var editedWatch) = schedule.kind {
            editedWatch.notifiesOnlyWhenChanged = notifiesOnlyWhenChanged
            editedSchedule.kind = .watch(editedWatch)
        }
        editedSchedule.timing = editedTiming
        editedSchedule.includesMessages = !isReminder && includesMessages
        return .success(editedSchedule)
    }
}

// MARK: - Card

struct ElfSchedulesSection: View {
    let elfIdentifier: String
    let elfName: String
    let elfHome: ElfHome
    @ObservedObject var elfScheduleRunner: ElfScheduleRunner
    @ObservedObject var elfTaskScheduler: ElfTaskScheduler
    let onOpenGeneralSettings: () -> Void

    @State private var isShowingAddSheet = false
    @State private var isShowingMorningBriefSheet = false
    /// The Elf's existing Morning brief, opened in its Edit sheet by the button (one per Elf).
    @State private var existingMorningBriefBeingEdited: ElfSchedule?

    init(
        elfIdentifier: String,
        elfName: String,
        elfHome: ElfHome,
        elfScheduleRunner: ElfScheduleRunner,
        elfTaskScheduler: ElfTaskScheduler,
        onOpenGeneralSettings: @escaping () -> Void
    ) {
        self.elfIdentifier = elfIdentifier
        self.elfName = elfName
        self.elfHome = elfHome
        self.elfScheduleRunner = elfScheduleRunner
        self.elfTaskScheduler = elfTaskScheduler
        self.onOpenGeneralSettings = onOpenGeneralSettings
    }

    /// Only this Elf's own; a task the main Elf scheduled for another Elf shows on that Elf's page.
    private var ownSchedules: [ElfSchedule] {
        elfScheduleRunner.schedules.filter { $0.elfIdentifier == elfIdentifier }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                LayerFieldLabel(text: String(localized: "Scheduled", comment: "Elf page: heading of the Scheduled card."))
                Spacer()
                // The template is the main Elf's: its brief reads the calendar, reminders and every Elf's open tasks.
                if elfIdentifier == ElfManager.mainElfIdentifier {
                    Button("Morning brief…") {
                        if let existingBrief = ElfMorningBrief.existingBrief(among: ownSchedules, elfIdentifier: elfIdentifier) {
                            existingMorningBriefBeingEdited = existingBrief
                        } else {
                            isShowingMorningBriefSheet = true
                        }
                    }
                    .dsGhostButtonStyle(size: .small)
                }
                Button("Add…") { isShowingAddSheet = true }
                    .dsSecondaryButtonStyle(size: .small)
            }
            // The example is the matcher's own English words: translations say it's in English.
            Text("Reminders and repeating work for \(elfName). Press Add, or ask in your own words — “\(ElfScheduleRequest.outrightRequestExample)”.")
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            if ownSchedules.isEmpty {
                Text("Nothing scheduled.")
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textTertiary)
                    .padding(.vertical, 4)
            }
            if elfScheduleRunner.notificationsAreOff {
                notificationsOffNotice
            }
            ForEach(ownSchedules) { schedule in
                ElfScheduleRow(
                    schedule: schedule,
                    elfScheduleRunner: elfScheduleRunner,
                    elfTaskScheduler: elfTaskScheduler
                )
            }
            HStack(spacing: 8) {
                Text("Runs while elfhub is open and your Mac is awake.")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                Spacer()
                Button("Open at login…", action: onOpenGeneralSettings)
                    .dsGhostButtonStyle(size: .small)
            }
            .padding(.top, 4)
        }
        .task { await elfScheduleRunner.refreshNotificationPermission() }
        // The user may have turned notifications on in System Settings and come back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await elfScheduleRunner.refreshNotificationPermission() }
        }
        .onDisappear { elfScheduleRunner.clearChangeMark(ofElfIdentifier: elfIdentifier) }
        .sheet(isPresented: $isShowingAddSheet) {
            ElfScheduleAddSheet(
                elfIdentifier: elfIdentifier,
                elfName: elfName,
                elfHome: elfHome,
                elfScheduleRunner: elfScheduleRunner
            )
        }
        .sheet(isPresented: $isShowingMorningBriefSheet) {
            ElfMorningBriefSheet(elfIdentifier: elfIdentifier, elfScheduleRunner: elfScheduleRunner)
        }
        .sheet(item: $existingMorningBriefBeingEdited) { existingBrief in
            ElfScheduleEditSheet(schedule: existingBrief, elfScheduleRunner: elfScheduleRunner)
        }
    }
}

extension ElfSchedulesSection {
    private var notificationsOffNotice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(ElfScheduleNotificationsOffNotice.message)
                .font(DS.Typography.interface(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.warning)
            Text(ElfScheduleNotificationsOffNotice.explanation)
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(ElfScheduleNotificationsOffNotice.buttonTitle) {
                NSWorkspace.shared.open(ElfScheduleNotificationsOffNotice.settingsURL(bundleIdentifier: Bundle.main.bundleIdentifier))
            }
            .dsSecondaryButtonStyle(size: .small)
        }
        .padding(DS.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous).fill(DS.Colors.warningSoft)
        )
    }
}

struct ElfScheduleRow: View {
    let schedule: ElfSchedule
    @ObservedObject var elfScheduleRunner: ElfScheduleRunner
    @ObservedObject var elfTaskScheduler: ElfTaskScheduler

    @State private var isShowingEditSheet = false
    @State private var isConfirmingDelete = false
    @State private var isShowingLastTask = false
    @State private var isShowingSchedulePage = false
    @State private var errorMessage: String?

    private var isRunning: Bool {
        elfScheduleRunner.activeScheduleIdentifiers().contains(schedule.id)
    }

    private var lastRunRecord: ElfScheduleRunRecord? {
        elfScheduleRunner.lastRunRecordByScheduleIdentifier[schedule.id]
    }

    private var lastRunTask: ElfTask? {
        lastRunRecord?.taskIdentifier.flatMap { elfTaskScheduler.task(withIdentifier: $0) }
    }

    /// An Elf made or changed this one last, so it stands out until the card closes.
    private var isMarkedAsChangedByAnElf: Bool {
        elfScheduleRunner.scheduleIdentifierLastChangedByAnElf == schedule.id
    }

    /// A once-schedule with no next time that isn't paused is finished only if its run log shows it ran.
    private var nextLineText: String? {
        if schedule.nextDueAt == nil, !schedule.isPaused, !isRunning {
            switch lastRunRecord?.outcome {
            case .firedOnTime, .firedLate, .ranNow, .checkedNoChange, .checkFailed: break
            default: return nil
            }
        }
        return ElfScheduleRowText.nextLine(for: schedule, isRunning: isRunning, locale: .current)
    }

    private var undeliveredNotice: ElfScheduleUndeliveredNotice? {
        elfScheduleRunner.undeliveredNoticeByScheduleIdentifier[schedule.id]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let undeliveredNotice {
                HStack(spacing: 8) {
                    Text(ElfScheduleRowText.undeliveredLine(for: schedule, notice: undeliveredNotice))
                        .font(DS.Typography.interface(size: 12, weight: .medium))
                        .foregroundColor(DS.Colors.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Dismiss") {
                        elfScheduleRunner.dismissUndeliveredNotice(scheduleIdentifier: schedule.id)
                    }
                    .dsGhostButtonStyle(size: .small)
                }
            }
            HStack(spacing: 8) {
                Text(schedule.title)
                    .font(DS.Typography.interface(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                DSStatusBadge(text: kindBadgeText, tone: .neutral)
                if schedule.isPaused {
                    DSStatusBadge(text: String(localized: "Paused", comment: "Scheduled card: badge on a paused schedule."), tone: .neutral)
                }
                if isRunning {
                    DSStatusBadge(text: String(localized: "Running", comment: "Scheduled card: badge on a running schedule."), tone: .info)
                }
                Spacer()
                Toggle("On", isOn: Binding(
                    get: { !schedule.isPaused },
                    set: { isOn in changePaused(!isOn) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .pointerCursor()
            }
            Text(ElfScheduleRowText.timingLine(for: schedule, locale: .current))
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
            if let templateNote = ElfScheduleRowText.templateNote(for: schedule) {
                Text(templateNote)
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let nextLineText {
                Text(nextLineText)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
            }
            if let lastRunRecord {
                Text("Last run: \(ElfScheduleRowText.lastRunLine(for: lastRunRecord, timeZone: schedule.timeZone, locale: .current, now: Date()))")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // The page every run of this schedule edits in place (read only when opened). A reminder has none.
            if !isReminder, lastRunRecord != nil, let home = elfTaskScheduler.home(forElfIdentifier: schedule.elfIdentifier) {
                DisclosureGroup(isExpanded: $isShowingSchedulePage) {
                    ElfResultPageView(home: home, pagePath: ElfHome.schedulePagePath(scheduleIdentifier: schedule.id))
                        .padding(.top, 4)
                } label: {
                    Text("Page")
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                }
                .pointerCursor()
            }
            if let lastRunTask {
                DisclosureGroup("Last run's task", isExpanded: $isShowingLastTask) {
                    ElfTaskRow(elfTask: lastRunTask, elfTaskScheduler: elfTaskScheduler)
                }
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textTertiary)
                .pointerCursor()
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.destructiveText)
            }
            HStack(spacing: 8) {
                // A paused schedule can still run once by hand; only a run going right now blocks it.
                Button("Run now") {
                    Task { @MainActor in _ = await elfScheduleRunner.runNow(scheduleIdentifier: schedule.id) }
                }
                .dsSecondaryButtonStyle(size: .small)
                .disabled(isRunning)
                Button("Edit") { isShowingEditSheet = true }
                    .dsGhostButtonStyle(size: .small)
                Button("Delete") { isConfirmingDelete = true }
                    .dsGhostButtonStyle(size: .small)
            }
        }
        .padding(.vertical, 6)
        // Drawn past the row's edges so the row's own content doesn't move.
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .fill(isMarkedAsChangedByAnElf ? DS.Colors.surface2 : Color.clear)
                .padding(.horizontal, -DS.Spacing.sm)
        )
        .sheet(isPresented: $isShowingEditSheet) {
            ElfScheduleEditSheet(schedule: schedule, elfScheduleRunner: elfScheduleRunner)
        }
        .confirmationDialog("Delete “\(schedule.title)”?", isPresented: $isConfirmingDelete) {
            Button("Delete", role: .destructive) {
                elfScheduleRunner.delete(scheduleIdentifier: schedule.id)
            }
        }
    }

    private var isReminder: Bool {
        if case .reminder = schedule.kind { return true }
        return false
    }

    private var kindBadgeText: String {
        switch schedule.kind {
        case .reminder: String(localized: "Reminder", comment: "Scheduled card: badge for a reminder.")
        case .task: String(localized: "Task", comment: "Scheduled card: badge for a scheduled task.")
        case .watch: String(localized: "Watch", comment: "Scheduled card: badge for a watch on a file or page.")
        }
    }

    private func changePaused(_ isPaused: Bool) {
        do {
            try elfScheduleRunner.setPaused(isPaused, scheduleIdentifier: schedule.id)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct ElfScheduleEditSheet: View {
    let schedule: ElfSchedule
    @ObservedObject var elfScheduleRunner: ElfScheduleRunner

    @Environment(\.dismiss) private var dismiss
    @State private var draft: ElfScheduleEditDraft
    @State private var errorMessage: String?

    init(schedule: ElfSchedule, elfScheduleRunner: ElfScheduleRunner) {
        self.schedule = schedule
        self.elfScheduleRunner = elfScheduleRunner
        _draft = State(initialValue: ElfScheduleEditDraft(schedule: schedule))
    }

    private var weekdayNames: [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .current
        return calendar.weekdaySymbols
    }

    /// The time picker works in a Date; this reads and writes only the hour and minute, in the schedule's zone.
    private var timeOfDayBinding: Binding<Date> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = schedule.timeZone
        return Binding(
            get: {
                calendar.date(bySettingHour: draft.hour, minute: draft.minute, second: 0, of: Date()) ?? Date()
            },
            set: { pickedTime in
                draft.hour = calendar.component(.hour, from: pickedTime)
                draft.minute = calendar.component(.minute, from: pickedTime)
            }
        )
    }

    /// The same words the Add form uses for each kind.
    private var wordsFieldLabel: String {
        if draft.isReminder { return String(localized: "Reminder", comment: "Edit schedule sheet: label of a reminder's words.") }
        return draft.isWatch
            ? String(localized: "What to do when it changes (optional)", comment: "Edit schedule sheet: label of a watch's instruction.")
            : String(localized: "What to do", comment: "Edit schedule sheet: label of a task's instruction.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit schedule")
                .font(DS.Typography.interface(size: 18, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)

            DSLabelledField(label: String(localized: "Name", comment: "Edit schedule sheet: label of the name field.")) {
                TextField("Name", text: $draft.title, prompt: DS.fieldPrompt(nil))
                    .dsFieldChrome()
            }
            DSLabelledField(label: wordsFieldLabel) {
                TextField(wordsFieldLabel, text: $draft.text, prompt: DS.fieldPrompt(nil), axis: .vertical)
                    .lineLimit(2...5)
                    .dsFieldChrome(isMultiline: true)
            }
            if draft.isWatch {
                VStack(alignment: .leading, spacing: 6) {
                    DSFieldLabel(String(localized: "Notify me", comment: "Edit schedule sheet: label of a watch's notify picker."))
                    Picker("Notify me", selection: $draft.notifiesOnlyWhenChanged) {
                        Text("Only when it changes").tag(true)
                        Text("After every check").tag(false)
                    }
                    .labelsHidden()
                    .pointerCursor()
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                DSFieldLabel(String(localized: "Repeat", comment: "Edit schedule sheet: label of the repeat picker."))
                Picker("Repeat", selection: $draft.repeatChoice) {
                    ForEach(ElfScheduleRepeatChoice.allCases) { repeatChoice in
                        Text(repeatChoice.displayName).tag(repeatChoice)
                    }
                }
                .labelsHidden()
                .pointerCursor()
            }
            if draft.repeatChoice == .weekly {
                VStack(alignment: .leading, spacing: 6) {
                    DSFieldLabel(String(localized: "Day", comment: "Edit schedule sheet: label of the day picker."))
                    Picker("Day", selection: $draft.weekday) {
                        ForEach(1...7, id: \.self) { weekdayNumber in
                            Text(weekdayNames[weekdayNumber - 1]).tag(weekdayNumber)
                        }
                    }
                    .labelsHidden()
                    .pointerCursor()
                }
            }
            if draft.repeatChoice == .once {
                VStack(alignment: .leading, spacing: 6) {
                    DSFieldLabel(String(localized: "Day", comment: "Edit schedule sheet: label of the day picker."))
                    DatePicker("Day", selection: $draft.onceDay, displayedComponents: .date)
                        .labelsHidden()
                        .environment(\.timeZone, schedule.timeZone)
                        .pointerCursor()
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                DSFieldLabel(String(localized: "Time", comment: "Edit schedule sheet: label of the time picker."))
                DatePicker("Time", selection: timeOfDayBinding, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .environment(\.timeZone, schedule.timeZone)
                    .pointerCursor()
            }
            if !draft.isReminder {
                IncludeMessagesCheckbox(isOn: $draft.includesMessages)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.destructiveText)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .dsSecondaryButtonStyle()
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .dsPrimaryButtonStyle()
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.isComplete)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(DS.Colors.background)
    }

    private func save() {
        if draft.holdsASecretOrPersonalNumber {
            errorMessage = ElfScheduleDraftError.holdsASecret.message
            return
        }
        switch draft.applied(to: schedule, now: Date()) {
        case .failure:
            errorMessage = String(
                localized: "That time has passed. Pick a later one.",
                comment: "Edit schedule sheet: error when the chosen time is past."
            )
        case .success(let editedSchedule):
            do {
                try elfScheduleRunner.update(editedSchedule)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
