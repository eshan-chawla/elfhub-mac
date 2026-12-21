//
//  ElfMorningBrief.swift
//  elfhub
//
//  The Morning brief template on the main Elf's Scheduled card: one click and
//  a time make an ordinary task schedule, by hand and with no model call,
//  whose instruction is elfhub's own fixed text. Its runs write a brief on the
//  schedule's page (W3) from today's calendar, due reminders, open tasks and
//  the connector tools that only read — and are offered nothing else: no
//  files, no changes, no sends, no screen, the web only when the schedule
//  allows it, Messages only with the user's tick. It is paused, edited,
//  deleted and limited like any schedule.
//

import Foundation

/// A template the user made a schedule from on the Scheduled card.
nonisolated enum ElfScheduleTemplate: Codable, Equatable, Sendable {
    case morningBrief
    /// A template a newer elfhub made, kept word for word so saving the
    /// schedule again never changes it. Its limits are unknown here, so its
    /// runs are refused rather than given every tool an ordinary run gets.
    case unrecognized(String)

    /// Why a schedule or task made from an unrecognized template doesn't run.
    static let madeByANewerElfhubReason = "made by a newer elfhub — update to run it"

    init(rawValue: String) {
        switch rawValue {
        case "morningBrief": self = .morningBrief
        default: self = .unrecognized(rawValue)
        }
    }

    var rawValue: String {
        switch self {
        case .morningBrief: return "morningBrief"
        case .unrecognized(let rawValue): return rawValue
        }
    }

    var isRecognized: Bool {
        if case .unrecognized = self { return false }
        return true
    }

    /// Written as the plain string, as builds before `unrecognized` wrote it.
    init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// What the Morning brief sheet collects: only when it runs and the user's
/// "Include Messages" tick. Everything else is fixed.
nonisolated struct ElfMorningBriefDraft {
    /// The Elf whose card it is made from (the main Elf).
    let elfIdentifier: String
    let timeZone: TimeZone
    var now: Date
    /// How many schedules this Elf already has, for the per-Elf cap.
    var existingScheduleCount: Int
    var hour = 7
    var minute = 30
    var repeatChoice: ElfScheduleRepeatChoice = .weekdays
    /// Off by default (R5): only the user's own tick lets its runs search Messages.
    var includesMessages = false
    /// The Elf has one already (`ElfMorningBrief.existingBrief`): one per Elf.
    var hasMorningBriefAlready = false

    /// The repeats the sheet offers; a brief is for every morning or every working morning.
    static let repeatChoices: [ElfScheduleRepeatChoice] = [.weekdays, .daily]

    func validated() -> Result<ElfSchedule, ElfScheduleDraftError> {
        guard !hasMorningBriefAlready else { return .failure(.morningBriefAlreadyExists) }
        guard existingScheduleCount < ElfScheduleRunner.maximumSchedulesPerElf else { return .failure(.tooManySchedules) }
        let timing: ElfScheduleTiming = repeatChoice == .daily
            ? .daily(hour: hour, minute: minute)
            : .weekdays(hour: hour, minute: minute)
        return .success(ElfSchedule(
            elfIdentifier: elfIdentifier,
            title: ElfMorningBrief.title,
            instruction: ElfMorningBrief.instruction,
            kind: .task,
            timing: timing,
            timeZoneIdentifier: timeZone.identifier,
            // No address is typed, so its runs may open none (and have no web tools).
            allowedAddressHosts: [],
            createdAt: now,
            includesMessages: includesMessages,
            template: .morningBrief
        ))
    }
}

@MainActor
enum ElfMorningBrief {
    nonisolated static let openTasksToolName = "list_open_tasks"

    /// The Elf's Morning brief, when it has one: the button opens its Edit sheet rather than make a second.
    nonisolated static func existingBrief(among schedules: [ElfSchedule], elfIdentifier: String) -> ElfSchedule? {
        schedules.first { $0.elfIdentifier == elfIdentifier && $0.template == .morningBrief }
    }

    /// The name a new brief's schedule is saved with. Not localized: it is saved
    /// (and the user may rename it), so it stays the same whatever language
    /// elfhub was in when the brief was made. The add sheet's heading is
    /// `sheetHeading`.
    nonisolated static let title = "Morning brief"

    /// The add sheet's heading, in the app's language.
    nonisolated static var sheetHeading: String {
        String(localized: "Morning brief", comment: "Heading of the sheet that adds the Morning brief schedule.")
    }

    /// elfhub's own fixed words, never a model's. They count as the user's own
    /// words in its runs, and name no web address. Not localized: the model
    /// reads it, and it is saved with the schedule and compared as is.
    nonisolated static let instruction = """
            Write today's morning brief on this schedule's page with update_result_page. Read today's events with \
            find_calendar_events, the reminders due today or overdue with find_reminders, the open tasks with \
            list_open_tasks and, when you're offered them, the connector tools that only read and find_messages (messages \
            from the last day that may need an answer). Keep one short section per source with a short id (today, \
            reminders, tasks, messages, and one per connector), replace last time's sections rather than adding new ones, \
            and remove a section with nothing left in it. If a source can't be read, say so in one line. Read and write \
            only this page: no files, no changes to the calendar, reminders or anything else, nothing sent, no screen. \
            Then call finish_task with one sentence.
            """

    /// The only worker tools a brief keeps: its notes, a question, finishing, and its page.
    private static let workerToolNamesKept: Set<String> = ["report_progress", "ask_user", "finish_task", UpdateResultPageTool.toolName]

    /// The web tools a brief may have when its schedule allows the web (a page
    /// outline goes through the browser, so never).
    private static let webToolNamesKept: Set<String> = ["web_search", "fetch_page"]

    /// The tools a brief's run is offered, out of the ones an ordinary run
    /// would get: an allow list, so a tool not named here (a new one, a file
    /// tool, a change, a send, the screen, a kit) is left out.
    static func toolsForRun(_ tools: [ElfTool], allowsWeb: Bool) -> [ElfTool] {
        tools.filter { mayOffer($0, allowsWeb: allowsWeb) }
    }

    private static func mayOffer(_ tool: ElfTool, allowsWeb: Bool) -> Bool {
        let toolName = tool.definition.name
        switch tool.group {
        case .worker:
            return workerToolNamesKept.contains(toolName)
        case .macData:
            // find_messages is here only when the user ticked Include Messages (`outsideToolsForRun`).
            return ElfToolsThatOnlyRead.toolNames.contains(toolName)
        case .connectors:
            // The server's own word that the tool only reads; each call still asks on its approval card.
            guard let connectorTool = tool as? ConnectorToolCallTool else { return false }
            return connectorTool.namedTool.tool.isMarkedReadOnlyByItsServer == true
        case .web:
            return allowsWeb && webToolNamesKept.contains(toolName)
        case .tasks:
            return toolName == openTasksToolName
        case .files, .skills, .memory, .userFolders, .screen, .kits, .schedules, .commands:
            return false
        }
    }

    /// The brief's view of the Elfs' work: the tasks that haven't finished.
    struct OpenTasksTool: ElfTool {
        let elfManager: ElfManager
        let scheduler: ElfTaskScheduler
        let group = ElfToolGroup.tasks
        let resultFeedsBackToModel = true
        let definition = LanguageModelToolDefinition(
            name: ElfMorningBrief.openTasksToolName,
            description: "List your own background tasks that haven't finished: queued, working, or waiting on the user.",
            inputSchema: ["type": "object", "properties": [:]]
        )

        func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool {
            if case .backgroundWorker = role { return true }
            return false
        }

        func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
            let ownTaskIdentifier: UUID? = {
                if case .task(let taskIdentifier) = context.origin { return taskIdentifier }
                return nil
            }()
            // Only this Elf's own sessions: no Elf sees another's (and each listed line calls the session the Elf's own).
            let openTasks = scheduler.tasks.filter { openTask in
                openTask.elfIdentifier == context.elf.id && !openTask.status.isFinished && openTask.id != ownTaskIdentifier
            }
            guard !openTasks.isEmpty else { return ElfToolOutcome(resultText: "no open tasks.") }
            // A task's question and title are an Elf's words, which may carry what it read:
            // the brief's run carries what each listed task read (the web, a connector, Mac data).
            context.influencedBy.insert(.file)
            for openTask in openTasks {
                context.influencedBy.formUnion(openTask.influencedBy)
            }
            // A task with Messages ticked may have its words from Messages: a brief without its own tick doesn't read them.
            let briefIncludesMessages = ownTaskIdentifier.flatMap { scheduler.task(withIdentifier: $0) }?.includesMessages ?? false
            let summaryLines = openTasks.map { openTask in
                openTask.includesMessages && !briefIncludesMessages
                    ? ElfTaskTools.summaryLineWithoutItsWords(for: openTask, elfManager: elfManager, standInWords: "a task that reads Messages")
                    : ElfTaskTools.summaryLine(for: openTask, elfManager: elfManager)
            }
            return ElfToolOutcome(resultText: summaryLines.joined(separator: "\n"))
        }
    }
}
