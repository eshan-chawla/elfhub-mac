//
//  ElfScheduleDraft.swift
//  elfhub
//
//  What the Scheduled card's Add form collects, as a plain value that checks
//  itself without a view: the kind, the words, what a watch looks at and when
//  it is due. A valid draft becomes an `ElfSchedule` saved through the same
//  runner as one an Elf made, with no model call. The addresses the user
//  typed (here and in the edit sheet) are the hosts the schedule's runs may open.
//

import Foundation

/// The web hosts named by addresses the user typed into a schedule's form.
nonisolated enum ElfScheduleTypedAddresses {
    /// The hosts of the http(s) addresses written in `typedTexts`, as
    /// `FetchPageURLPolicy.comparableHost` gives them, without repeats, in order.
    static func hosts(in typedTexts: [String]) -> [String] {
        var hostsInOrder: [String] = []
        for typedText in typedTexts {
            for address in FetchPageURLPolicy.addresses(writtenIn: typedText) {
                guard let scheme = address.scheme?.lowercased(), scheme == "http" || scheme == "https",
                      let host = address.host, !host.isEmpty else { continue }
                let comparableHost = FetchPageURLPolicy.comparableHost(host)
                if !hostsInOrder.contains(comparableHost) { hostsInOrder.append(comparableHost) }
            }
        }
        return hostsInOrder
    }
}

nonisolated enum ElfScheduleDraftError: Error, Equatable {
    case emptyTitle
    case emptyText
    case onceIsInThePast
    case watchPageNeedsAHost
    case watchFileNeeded
    case watchTargetRefused(ElfScheduleWatchProblem)
    case tooManySchedules

    var message: String {
        switch self {
        case .emptyTitle: "Give it a name."
        case .emptyText: "Say what it should do."
        case .onceIsInThePast: "That time has passed. Pick a later one."
        case .watchPageNeedsAHost: "Type a web address with a site name, like example.com/news."
        case .watchFileNeeded: "Type the path of the file to watch."
        case .watchTargetRefused(let problem): problem.modelText
        case .tooManySchedules: "This Elf already has \(ElfScheduleRunner.maximumSchedulesPerElf) schedules. Delete some first."
        }
    }
}

nonisolated enum ElfScheduleDraftKind: String, CaseIterable, Identifiable, Equatable {
    case reminder = "Reminder"
    case task = "Task"
    case watch = "Watch"

    var id: String { rawValue }
}

nonisolated enum ElfScheduleDraftWatchTargetChoice: String, CaseIterable, Identifiable, Equatable {
    case page = "Web page"
    case file = "File"

    var id: String { rawValue }
}

nonisolated struct ElfScheduleDraft {
    /// The Elf whose card the form is on; the schedule belongs to it.
    let elfIdentifier: String
    let timeZone: TimeZone
    var now: Date
    /// How many schedules this Elf already has, for the per-Elf cap.
    var existingScheduleCount: Int
    /// Whether this Elf may use the web; a watched page needs it.
    let isWebOn: Bool
    /// Accepts a typed file path by the rules every watch follows (inside a
    /// folder shared with the Elf, a readable text file). Nil: no folder is shared.
    let fileTargetResolver: ((String) -> Result<ElfScheduleWatch.Target, ElfScheduleWatchProblem>)?

    var kind: ElfScheduleDraftKind = .reminder
    var title = ""
    /// The reminder's words or the task's instruction.
    var text = ""
    var watchTargetChoice: ElfScheduleDraftWatchTargetChoice = .page
    var watchPageAddress = ""
    var watchFilePath = ""
    var notifiesOnlyWhenChanged = true
    var repeatChoice: ElfScheduleRepeatChoice = .once
    /// Calendar numbering, 1 Sunday … 7 Saturday; used by a weekly schedule.
    var weekday = 2
    /// Any moment on the day a one-time schedule is due; the time comes from `hour` and `minute`.
    var onceDay: Date
    var hour = 9
    var minute = 0

    /// Used when a watch is made by hand: the watch's own words carry no task.
    static let defaultWatchInstruction = "Tell the user what changed since the last check."

    init(
        elfIdentifier: String,
        timeZone: TimeZone = .current,
        now: Date = Date(),
        existingScheduleCount: Int,
        isWebOn: Bool,
        fileTargetResolver: ((String) -> Result<ElfScheduleWatch.Target, ElfScheduleWatchProblem>)?
    ) {
        self.elfIdentifier = elfIdentifier
        self.timeZone = timeZone
        self.now = now
        self.existingScheduleCount = existingScheduleCount
        self.isWebOn = isWebOn
        self.fileTargetResolver = fileTargetResolver
        onceDay = now
    }

    /// The Add button is enabled once the words a person must type are there.
    var hasTheWordsItNeeds: Bool {
        guard !title.trimmed.isEmpty else { return false }
        switch kind {
        case .reminder, .task: return !text.trimmed.isEmpty
        case .watch:
            return watchTargetChoice == .page ? !watchPageAddress.trimmed.isEmpty : !watchFilePath.trimmed.isEmpty
        }
    }

    func validated() -> Result<ElfSchedule, ElfScheduleDraftError> {
        let trimmedTitle = title.trimmed
        guard !trimmedTitle.isEmpty else { return .failure(.emptyTitle) }
        guard existingScheduleCount < ElfScheduleRunner.maximumSchedulesPerElf else { return .failure(.tooManySchedules) }

        let timing: ElfScheduleTiming
        switch resolvedTiming() {
        case .success(let resolvedTiming): timing = resolvedTiming
        case .failure(let problem): return .failure(problem)
        }

        let trimmedText = text.trimmed
        let scheduleKind: ElfScheduleKind
        let instruction: String
        var typedTexts = [trimmedText]
        switch kind {
        case .reminder:
            guard !trimmedText.isEmpty else { return .failure(.emptyText) }
            scheduleKind = .reminder(text: trimmedText)
            instruction = trimmedText
        case .task:
            guard !trimmedText.isEmpty else { return .failure(.emptyText) }
            scheduleKind = .task
            instruction = trimmedText
        case .watch:
            let watchTarget: ElfScheduleWatch.Target
            switch resolvedWatchTarget() {
            case .success(let resolvedTarget): watchTarget = resolvedTarget
            case .failure(let problem): return .failure(problem)
            }
            if watchTargetChoice == .page { typedTexts.append(watchPageAddress.trimmed) }
            scheduleKind = .watch(ElfScheduleWatch(target: watchTarget, notifiesOnlyWhenChanged: notifiesOnlyWhenChanged))
            instruction = trimmedText.isEmpty ? Self.defaultWatchInstruction : trimmedText
        }

        return .success(ElfSchedule(
            elfIdentifier: elfIdentifier,
            title: trimmedTitle,
            instruction: instruction,
            kind: scheduleKind,
            timing: timing,
            timeZoneIdentifier: timeZone.identifier,
            allowedAddressHosts: ElfScheduleTypedAddresses.hosts(in: typedTexts).sorted(),
            createdAt: now
        ))
    }

    private func resolvedTiming() -> Result<ElfScheduleTiming, ElfScheduleDraftError> {
        switch repeatChoice {
        case .once:
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let dayStart = calendar.startOfDay(for: onceDay)
            guard let dueDate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: dayStart), dueDate > now
            else { return .failure(.onceIsInThePast) }
            return .success(.once(dueDate))
        case .daily: return .success(.daily(hour: hour, minute: minute))
        case .weekdays: return .success(.weekdays(hour: hour, minute: minute))
        case .weekly: return .success(.weekly(weekday: weekday, hour: hour, minute: minute))
        }
    }

    private func resolvedWatchTarget() -> Result<ElfScheduleWatch.Target, ElfScheduleDraftError> {
        switch watchTargetChoice {
        case .page:
            // A page address needs an http(s) site name; "hello" or a bare path has none.
            let typedAddress = watchPageAddress.trimmed
            guard let detectedAddress = FetchPageURLPolicy.addresses(writtenIn: typedAddress).first(where: { address in
                guard let scheme = address.scheme?.lowercased() else { return false }
                return (scheme == "http" || scheme == "https") && !(address.host ?? "").isEmpty
            }) else { return .failure(.watchPageNeedsAHost) }
            // The user typed this address in the form, so it counts as written in their own words.
            return ElfScheduleWatchTargets.pageTarget(
                forAddress: detectedAddress.absoluteString, userUtterance: typedAddress, isWebOn: isWebOn
            ).mapError { .watchTargetRefused($0) }
        case .file:
            let typedPath = watchFilePath.trimmed
            guard !typedPath.isEmpty else { return .failure(.watchFileNeeded) }
            guard let fileTargetResolver else { return .failure(.watchTargetRefused(.notInAGrantedFolder)) }
            return fileTargetResolver(typedPath).mapError { .watchTargetRefused($0) }
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
