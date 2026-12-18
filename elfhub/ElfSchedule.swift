//
//  ElfSchedule.swift
//  elfhub
//
//  Schedules an elf keeps: when each one is due (planned in the schedule's own
//  time zone, so 8:00 stays 8:00 across daylight-saving changes), a short log
//  of what happened at each due time, and their store in .elfhub/schedules/ —
//  which elf tools can't reach and exports never include.
//

import Foundation

/// When a schedule is due. Weekday uses `Calendar` numbering (1 Sunday … 7 Saturday).
nonisolated enum ElfScheduleTiming: Codable, Equatable, Sendable {
    case once(Date)
    case daily(hour: Int, minute: Int)
    case weekdays(hour: Int, minute: Int)
    case weekly(weekday: Int, hour: Int, minute: Int)
}

nonisolated enum ElfScheduleKind: Codable, Equatable, Sendable {
    case reminder(text: String)
    case task
    case watch(ElfScheduleWatch)

    var isReminder: Bool {
        if case .reminder = self { return true }
        return false
    }
}

nonisolated struct ElfSchedule: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let elfIdentifier: String
    var title: String
    var instruction: String
    var kind: ElfScheduleKind
    var timing: ElfScheduleTiming
    var timeZoneIdentifier: String
    var isPaused: Bool
    /// Bumped whenever the schedule is edited, so a run queued under an older
    /// version can be told apart from one that matches what the user last set.
    var revision: Int
    /// The hosts of the web addresses the schedule names, each one the user
    /// wrote when it was made (as `FetchPageURLPolicy.comparableHost` gives
    /// them). Its runs open addresses from the instruction only on these.
    /// Empty for a schedule saved before they were kept, so it opens none.
    /// An edit adds the hosts of the addresses the user typed in the edit sheet.
    var allowedAddressHosts: [String]
    let createdAt: Date
    var nextDueAt: Date?
    var originConversationIdentifier: UUID?
    /// The user's "Include Messages" tick: a task or watch run has find_messages
    /// only with it. Set only on the Scheduled card's form (never by an Elf);
    /// schedules are never exported, so it never travels.
    var includesMessages: Bool
    /// The template the user made it from on the Scheduled card (the Morning
    /// brief), else nil. It decides which tools the schedule's runs are offered
    /// (`ElfMorningBrief.toolsForRun`), so an edit keeps it.
    var template: ElfScheduleTemplate?

    var timeZone: TimeZone { TimeZone(identifier: timeZoneIdentifier) ?? .current }

    init(
        id: UUID = UUID(),
        elfIdentifier: String,
        title: String,
        instruction: String,
        kind: ElfScheduleKind,
        timing: ElfScheduleTiming,
        timeZoneIdentifier: String,
        isPaused: Bool = false,
        revision: Int = 1,
        allowedAddressHosts: [String] = [],
        createdAt: Date = Date(),
        nextDueAt: Date? = nil,
        originConversationIdentifier: UUID? = nil,
        includesMessages: Bool = false,
        template: ElfScheduleTemplate? = nil
    ) {
        self.id = id
        self.elfIdentifier = elfIdentifier
        self.title = title
        self.instruction = instruction
        self.kind = kind
        self.timing = timing
        self.timeZoneIdentifier = timeZoneIdentifier
        self.isPaused = isPaused
        self.revision = revision
        self.allowedAddressHosts = allowedAddressHosts
        self.createdAt = createdAt
        self.nextDueAt = nextDueAt
        self.originConversationIdentifier = originConversationIdentifier
        self.includesMessages = includesMessages
        self.template = template
    }

    // Files from older builds lack the newer fields; they get their defaults.
    // Their `createdFromUserWords` (the user's whole sentence) is no longer
    // read, and is gone from the file the next time it is saved.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        elfIdentifier = try container.decode(String.self, forKey: .elfIdentifier)
        title = try container.decode(String.self, forKey: .title)
        instruction = try container.decode(String.self, forKey: .instruction)
        kind = try container.decode(ElfScheduleKind.self, forKey: .kind)
        timing = try container.decode(ElfScheduleTiming.self, forKey: .timing)
        timeZoneIdentifier = try container.decode(String.self, forKey: .timeZoneIdentifier)
        isPaused = try container.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        revision = try container.decodeIfPresent(Int.self, forKey: .revision) ?? 1
        allowedAddressHosts = try container.decodeIfPresent([String].self, forKey: .allowedAddressHosts) ?? []
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        nextDueAt = try container.decodeIfPresent(Date.self, forKey: .nextDueAt)
        originConversationIdentifier = try container.decodeIfPresent(UUID.self, forKey: .originConversationIdentifier)
        includesMessages = (try? container.decodeIfPresent(Bool.self, forKey: .includesMessages)) ?? false
        // A template this build doesn't know (a newer build's) is kept as `unrecognized`, whose runs are refused;
        // one that isn't even a string reads as none rather than losing the schedule.
        template = (try? container.decodeIfPresent(ElfScheduleTemplate.self, forKey: .template)) ?? nil
    }
}

/// Works out the next due moment. It walks day by day and asks
/// `Calendar.nextDate(after:matching:)` once per day, only for the first match
/// of the time of day within that day, never across a day boundary. Asked once
/// across days, it can land on the second 01:30 of a fall-back day and so run a
/// daily schedule twice.
nonisolated enum ElfSchedulePlanner {
    /// How many days ahead to look. The walk starts at the beginning of today,
    /// so a weekly schedule whose time has passed today is found by day 8 at the
    /// latest (today plus 7); the rest is margin so a skipped or repeated day
    /// around a clock change can never push the answer out of range.
    private static let daysToLookAhead = 15

    static func nextDueDate(after date: Date, timing: ElfScheduleTiming, timeZone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let hour: Int
        let minute: Int
        let allowedWeekdays: Set<Int>
        switch timing {
        case .once(let dueDate):
            return dueDate > date ? dueDate : nil
        case .daily(let dailyHour, let dailyMinute):
            hour = dailyHour
            minute = dailyMinute
            allowedWeekdays = Set(1...7)
        case .weekdays(let weekdaysHour, let weekdaysMinute):
            hour = weekdaysHour
            minute = weekdaysMinute
            allowedWeekdays = Set(2...6)
        case .weekly(let weekday, let weeklyHour, let weeklyMinute):
            hour = weeklyHour
            minute = weeklyMinute
            allowedWeekdays = [weekday]
        }

        var candidateDay = calendar.startOfDay(for: date)
        for _ in 0..<daysToLookAhead {
            // A time the clocks skip runs just after the gap; a time they
            // repeat runs at its first occurrence only.
            if allowedWeekdays.contains(calendar.component(.weekday, from: candidateDay)),
               // `date(bySettingHour:…)` puts a skipped 02:30 at 03:00, so ask
               // for the first match of the time of day just after the day began.
               let candidateDate = calendar.nextDate(
                    after: candidateDay.addingTimeInterval(-1),
                    matching: DateComponents(hour: hour, minute: minute, second: 0),
                    matchingPolicy: .nextTimePreservingSmallerComponents,
                    repeatedTimePolicy: .first,
                    direction: .forward
               ),
               candidateDate > date {
                return candidateDate
            }
            guard let followingDay = calendar.date(byAdding: .day, value: 1, to: candidateDay) else { return nil }
            candidateDay = followingDay
        }
        return nil
    }
}

nonisolated enum ElfScheduleSkipReason: Codable, Equatable, Sendable {
    case missed
    case previousRunStillGoing
    /// A Morning brief's last run still waits for the user's answer (on its
    /// card or to its question): the sentence the record and notification say.
    case previousRunWaitsForYourAnswer(sentence: String)
    case scheduleChangedBeforeStart
    case pausedBeforeStart
    case couldNotStart(reason: String)
}

nonisolated enum ElfScheduleRunOutcome: Codable, Equatable, Sendable {
    case firedOnTime
    case firedLate(secondsLate: Int)
    case ranNow
    /// A watch looked and found nothing new, so no model was called.
    case checkedNoChange
    /// A watch couldn't read its file or page, so no model was called.
    case checkFailed(reason: String)
    case skipped(ElfScheduleSkipReason)
}

/// One line of a schedule's run log.
nonisolated struct ElfScheduleRunRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let scheduleRevision: Int
    let dueAt: Date?
    let recordedAt: Date
    let outcome: ElfScheduleRunOutcome
    var taskIdentifier: UUID?
}

/// Something the user was meant to be told that never reached them: a reminder's notification, or the
/// notification of a watch's first failed check, couldn't be posted. It stays on the Scheduled card until dismissed.
nonisolated struct ElfScheduleUndeliveredNotice: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case reminder
        case watchCheckFailed
    }

    let kind: Kind
    /// When the reminder was due or the check was made; the newest one if several went undelivered.
    let dueAt: Date?
    let recordedAt: Date
}

/// An elf's schedules on disk, in .elfhub/schedules/ — which elf tools can't
/// reach and exports never include. Each schedule is `<id>.json`; its run log
/// is `<id>.runs.jsonl` beside it, a watch's baseline `<id>.watch.json` and a notice
/// that never reached the user `<id>.missed.json`;
/// neither matches the exact `<uuid>.json` name check.
nonisolated struct ElfScheduleStore {
    let home: ElfHome

    init(home: ElfHome) {
        self.home = home
    }

    var schedulesDirectory: URL { home.appDataDirectory.appendingPathComponent("schedules", isDirectory: true) }

    /// The run log keeps only the newest records so it never grows without end.
    static let keptRunRecordCount = 100

    private static let jsonEncoder: JSONEncoder = {
        let jsonEncoder = JSONEncoder()
        jsonEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return jsonEncoder
    }()

    private static let runRecordLineEncoder: JSONEncoder = {
        let jsonEncoder = JSONEncoder()
        jsonEncoder.outputFormatting = [.sortedKeys]
        return jsonEncoder
    }()

    private static let jsonDecoder = JSONDecoder()

    private func scheduleFileURL(scheduleIdentifier: UUID) -> URL {
        schedulesDirectory.appendingPathComponent("\(scheduleIdentifier.uuidString).json")
    }

    private func runLogURL(scheduleIdentifier: UUID) -> URL {
        schedulesDirectory.appendingPathComponent("\(scheduleIdentifier.uuidString).runs.jsonl")
    }

    func save(_ schedule: ElfSchedule) throws {
        try FileManager.default.createDirectory(at: schedulesDirectory, withIntermediateDirectories: true)
        try Self.jsonEncoder.encode(schedule).write(to: scheduleFileURL(scheduleIdentifier: schedule.id), options: .atomic)
    }

    /// Every schedule, oldest first. Only files named exactly `<uuid>.json`
    /// are read; anything else in the folder is ignored.
    func schedules() -> [ElfSchedule] {
        let fileNames = (try? FileManager.default.contentsOfDirectory(atPath: schedulesDirectory.path)) ?? []
        return fileNames
            .compactMap { fileName -> ElfSchedule? in
                guard fileName.hasSuffix(".json"),
                      let fileNameIdentifier = UUID(uuidString: String(fileName.dropLast(".json".count))),
                      fileName == "\(fileNameIdentifier.uuidString).json",
                      let scheduleData = try? Data(contentsOf: schedulesDirectory.appendingPathComponent(fileName))
                else { return nil }
                return try? Self.jsonDecoder.decode(ElfSchedule.self, from: scheduleData)
            }
            .sorted { $0.createdAt < $1.createdAt }
    }

    private func watchStateURL(scheduleIdentifier: UUID) -> URL {
        schedulesDirectory.appendingPathComponent("\(scheduleIdentifier.uuidString).watch.json")
    }

    /// A watch's baseline and pending change; empty until a first check is kept.
    func watchState(scheduleIdentifier: UUID) -> ElfScheduleWatchState {
        guard let watchStateData = try? Data(contentsOf: watchStateURL(scheduleIdentifier: scheduleIdentifier)),
              let watchState = try? Self.jsonDecoder.decode(ElfScheduleWatchState.self, from: watchStateData)
        else { return ElfScheduleWatchState() }
        return watchState
    }

    private func undeliveredNoticeURL(scheduleIdentifier: UUID) -> URL {
        schedulesDirectory.appendingPathComponent("\(scheduleIdentifier.uuidString).missed.json")
    }

    /// Nil when nothing is waiting to be dismissed, which is also how a file from an older build reads.
    func undeliveredNotice(scheduleIdentifier: UUID) -> ElfScheduleUndeliveredNotice? {
        guard let noticeData = try? Data(contentsOf: undeliveredNoticeURL(scheduleIdentifier: scheduleIdentifier)) else { return nil }
        return try? Self.jsonDecoder.decode(ElfScheduleUndeliveredNotice.self, from: noticeData)
    }

    func saveUndeliveredNotice(_ undeliveredNotice: ElfScheduleUndeliveredNotice, scheduleIdentifier: UUID) throws {
        try FileManager.default.createDirectory(at: schedulesDirectory, withIntermediateDirectories: true)
        try Self.jsonEncoder.encode(undeliveredNotice).write(to: undeliveredNoticeURL(scheduleIdentifier: scheduleIdentifier), options: .atomic)
    }

    func clearUndeliveredNotice(scheduleIdentifier: UUID) {
        try? FileManager.default.removeItem(at: undeliveredNoticeURL(scheduleIdentifier: scheduleIdentifier))
    }

    func saveWatchState(_ watchState: ElfScheduleWatchState, scheduleIdentifier: UUID) throws {
        try FileManager.default.createDirectory(at: schedulesDirectory, withIntermediateDirectories: true)
        try Self.jsonEncoder.encode(watchState).write(to: watchStateURL(scheduleIdentifier: scheduleIdentifier), options: .atomic)
    }

    /// The hosts a run of the schedule may open addresses on from its
    /// instruction. Read from disk when a run starts: none once the schedule
    /// is gone.
    func allowedAddressHosts(ofScheduleIdentifier scheduleIdentifier: UUID) -> Set<String> {
        Set(schedules().first { $0.id == scheduleIdentifier }?.allowedAddressHosts ?? [])
    }

    func delete(scheduleIdentifier: UUID) {
        try? FileManager.default.removeItem(at: scheduleFileURL(scheduleIdentifier: scheduleIdentifier))
        try? FileManager.default.removeItem(at: runLogURL(scheduleIdentifier: scheduleIdentifier))
        try? FileManager.default.removeItem(at: watchStateURL(scheduleIdentifier: scheduleIdentifier))
        clearUndeliveredNotice(scheduleIdentifier: scheduleIdentifier)
        // The page its runs shared, with its whole history: nothing left to undo.
        home.deleteResultPage(atPath: ElfHome.schedulePagePath(scheduleIdentifier: scheduleIdentifier))
    }

    func appendRunRecord(_ runRecord: ElfScheduleRunRecord, scheduleIdentifier: UUID) throws {
        try FileManager.default.createDirectory(at: schedulesDirectory, withIntermediateDirectories: true)
        let runLogURL = runLogURL(scheduleIdentifier: scheduleIdentifier)
        var runLogLines = Self.nonEmptyLines(inRunLogAt: runLogURL)
        runLogLines.append(String(decoding: try Self.runRecordLineEncoder.encode(runRecord), as: UTF8.self))
        if runLogLines.count > Self.keptRunRecordCount {
            runLogLines = Array(runLogLines.suffix(Self.keptRunRecordCount))
        }
        // Rewritten whole and atomically, so a crash never leaves a half line.
        try Data((runLogLines.joined(separator: "\n") + "\n").utf8).write(to: runLogURL, options: .atomic)
    }

    /// The run log, oldest first. A line that doesn't decode is skipped.
    func runRecords(scheduleIdentifier: UUID) -> [ElfScheduleRunRecord] {
        Self.nonEmptyLines(inRunLogAt: runLogURL(scheduleIdentifier: scheduleIdentifier)).compactMap { runLogLine in
            try? Self.jsonDecoder.decode(ElfScheduleRunRecord.self, from: Data(runLogLine.utf8))
        }
    }

    private static func nonEmptyLines(inRunLogAt runLogURL: URL) -> [String] {
        guard let runLogData = try? Data(contentsOf: runLogURL) else { return [] }
        return String(decoding: runLogData, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
    }
}
