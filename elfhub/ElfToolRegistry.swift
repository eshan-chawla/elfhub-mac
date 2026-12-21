//
//  ElfToolRegistry.swift
//  elfhub
//
//  The tools an elf can call, and which of them each role gets. A tool
//  runs with an `ElfToolContext` (the elf, its change log, who asked, what
//  the elf has read so far this turn) and returns an `ElfToolOutcome`: the
//  text the model reads back, the file changes it made, and whether it
//  failed. Mistakes come back as readable results, so the model can try
//  again or tell the user; only cancellation is thrown.
//

import Foundation

nonisolated enum ElfToolGroup: String, Codable, CaseIterable, Sendable {
    /// Its own files (files/; reading user.md, soul.md and skills too).
    case files
    /// Loading skills, and saving one when the user asked.
    case skills
    /// The main elf assigning and checking background tasks.
    case tasks
    /// The main elf searching saved chats.
    case memory
    /// A background worker reporting progress, asking, finishing.
    case worker
    case web
    case userFolders
    /// Screen work: an Elf handing a sub-task to the screen agent, and the
    /// screen agent reporting back.
    case screen
    /// Running a command from a kit (KitTool).
    case kits
    /// Reminders and schedules, made only by the Elf the user is talking to.
    case schedules
    /// The user's Calendar, Reminders, Contacts and Messages (MacDataTools, ContactsAndMessagesTools), each group switched on by the user.
    case macData
    /// Tools on the connector servers the user added (ConnectorTools); every call asks on the approval card.
    case connectors
    /// Running a command line (RunCommandTool), switched on per Elf; each run asks on the approval card unless an
    /// allowed pattern covers it.
    case commands
}

@MainActor
protocol ElfTool {
    var definition: LanguageModelToolDefinition { get }
    var group: ElfToolGroup { get }
    /// True when the model needs the result to go on (reading, listing);
    /// false for actions it can mention without seeing a result (saving).
    var resultFeedsBackToModel: Bool { get }
    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool
    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome
}

/// Everything a tool needs for one turn or task. A class, because what the
/// elf has read grows as the turn goes on.
@MainActor
final class ElfToolContext {
    let elf: Elf
    let changeLog: ElfChangeLog
    let origin: ElfChangeLogEntry.Origin
    /// What the user said this turn (for a task: the instruction). Decides
    /// whether saving a skill was asked for.
    let userUtterance: String
    /// Content the elf has read this turn that could steer what it writes.
    var influencedBy: Set<ElfChangeLogEntry.Influence> {
        // Any read by a tool (even of a kind already counted) is more than the prompt carried.
        didSet { hasReadSinceTheTurnBegan = true }
    }
    /// A tool read something (a file, a page, the screen, a task's notes)
    /// after the context was made.
    private(set) var hasReadSinceTheTurnBegan = false
    /// The one task whose report in the main Elf's status block is all the
    /// read text the prompt carried (`CompanionTurnPipeline.taskWhoseReportIsTheOnlyOutsideContent`).
    let taskWhoseReportIsTheOnlyOutsideContent: UUID?
        /// An earlier turn of the current session of this Elf's stream read
    /// outside content (the session's mark, `ElfStreamStore.currentSession()`,
    /// mirrored in the loaded window's `ChatConversation.hasReadOutsideContent`):
    /// it is still in the history the model sees. Only the schedule tool's word check and `remember` read it;
    /// this turn's own `influencedBy` doesn't count it.
    let chatHasReadOutsideContent: Bool
    let turnEffectLedger: ElfTurnEffectLedger
    /// Which web pages it may open: search results, links on pages it
    /// opened, and addresses the user said.
    var fetchPageURLPolicy = FetchPageURLPolicy()
    /// The web and the user's folders it used this turn or task — one or
    /// the other, unless the elf allows both.
    var usedResources: Set<ElfOutsideResource> = []
    /// Whether inspect_page already told how to write a page command in
    /// this conversation (it comes with the first outline only; a turn
    /// restarted on the fallback model starts a new context and is told again).
    var wasToldHowToWritePageCommands = false
    /// The page `update_result_page` writes, set by the scheduler for each
    /// run: a scheduled run's is its schedule's. Nil means the task's own.
    var resultPagePath: String?
    /// An effect a background run needs the user's yes for
    /// (ElfEffectApprovalGate): the run ends, and the scheduler parks the
    /// task on its card. One at a time.
    var parkedEffectApproval: ElfEffectApprovalRequest?
    /// The local connector commands this turn or task started (on first use); stopped when it ends.
    let connectorLocalRun = ConnectorLocalRun()
    /// False in a hands-free turn: words heard without a key held may be the
    /// room, so they answer no question that grants the screen (a task's or a
    /// scheduled run's request_screen); the user answers those by key, click
    /// or typing.
    var userWordsMayAuthorizeScreenEffects = true
    /// The turn's kit saves are the Elf's own, not the user's request
    /// (`KitToolOffer.savesWereNotAskedFor`): one that isn't kept leaves no
    /// card and tells the Elf not to mention it. False in background runs.
    var kitSavesWereNotAskedFor = false
    /// A background run repairing a kit command: it never runs a command
    /// whose effects ask the user every run (publish, message, purchase,
    /// delete, account), so no repair can send, buy or delete anything.
    var isKitRepairRun = false
    /// A hands-free turn (the only kind whose words may not authorize screen
    /// effects): like a turn after outside content, only outright words make
    /// or change a schedule, and `remember` keeps only the user's own words.
    var wordsWereHeardHandsFree: Bool {
        !userWordsMayAuthorizeScreenEffects
    }

    /// `addressHostsTheUserGave` is a scheduled run's: its `userUtterance` is
    /// an instruction the model wrote, so only its addresses on these hosts,
    /// which the user gave when the schedule was made, may be opened. Nil for
    /// every other turn and task.
    init(
        elf: Elf,
        changeLog: ElfChangeLog,
        origin: ElfChangeLogEntry.Origin,
        userUtterance: String,
        addressHostsTheUserGave: Set<String>? = nil,
        influencedBy: Set<ElfChangeLogEntry.Influence> = [],
        taskWhoseReportIsTheOnlyOutsideContent: UUID? = nil,
        chatHasReadOutsideContent: Bool = false,
        turnEffectLedger: ElfTurnEffectLedger
    ) {
        self.elf = elf
        self.changeLog = changeLog
        self.origin = origin
        self.userUtterance = userUtterance
        self.influencedBy = influencedBy
        self.taskWhoseReportIsTheOnlyOutsideContent = taskWhoseReportIsTheOnlyOutsideContent
        self.chatHasReadOutsideContent = chatHasReadOutsideContent
        self.turnEffectLedger = turnEffectLedger
        fetchPageURLPolicy.recordUserUtterance(userUtterance, onlyOnHosts: addressHostsTheUserGave)
    }

    /// All the outside content this turn read is the report of `taskIdentifier`
    /// in the status block: nothing else was in the prompt, and no tool has read anything since.
    func outsideContentIsOnlyTheReport(ofTask taskIdentifier: UUID) -> Bool {
        taskWhoseReportIsTheOnlyOutsideContent == taskIdentifier && !hasReadSinceTheTurnBegan
    }

    /// Starts using the web or the user's folders, or says why it can't:
    /// a task uses one or the other unless the elf allows both.
    func beginUsing(_ outsideResource: ElfOutsideResource) -> String? {
        let otherResource: ElfOutsideResource = outsideResource == .web ? .userFolders : .web
        if usedResources.contains(otherResource), !elf.configuration.capabilities.allowsWebAndUserFoldersTogether {
            return outsideResource == .web
                ? "you've worked with the user's files this time, so the web is off for now (a task uses one or the other). say so to the user."
                : "you've used the web this time, so the user's folders are off for now (a task uses one or the other). say so to the user."
        }
        usedResources.insert(outsideResource)
        return nil
    }
}

/// Places beyond the elf's own folder.
nonisolated enum ElfOutsideResource: String, Codable, Hashable, Sendable {
    case web
    case userFolders
}

struct ElfToolOutcome {
    /// What the model reads back.
    var resultText: String
    var fileChanges: [ElfChangeLogEntry] = []
    /// Short lines for the chat ("saved files/trip.md").
    var chatNotes: [String] = []
    /// Tasks this call created (phase 5).
    var createdTaskIdentifiers: [UUID] = []
    /// The call didn't do what was asked; the model gets the reason back.
    var isFailure = false
    /// The run stops after this round (a worker finished, or asked the user).
    var endsTheRun = false
    /// A screenshot sent back with the result (the screen after the screen
    /// agent's work); `resultText` says what it is, since Claude drops an
    /// image's label inside a tool result.
    var image: LanguageModelImage? = nil
    /// The screen changed under the turn's earlier screenshots (the screen
    /// agent acted), so pointing made against them would land on the wrong
    /// thing.
    var invalidatesEarlierGuidance = false

    static func failure(_ reason: String) -> ElfToolOutcome {
        ElfToolOutcome(resultText: reason, isFailure: true)
    }
}

/// The tools that only read or show, which a turn may call and still start
/// over on the next model when its own fails: calling them again changes
/// nothing. Looking at the screen, pointing and marks, reading the Elf's own
/// files and skills and the user's folders, searching the web and reading
/// its pages, reading its tasks and saved chats, a page's outline, and the
/// kit tool when it only lists a kit's commands.
///
/// An allow list on purpose: a tool not named here (a new one, a renamed
/// one, a name the model made up) counts as changing something until
/// someone adds it, so a restart never repeats a write, a task, a schedule
/// or reminder, a memory line, a hand-over to the screen agent or a kit
/// command, however differently the next model words the call.
enum ElfToolsThatOnlyRead {
    static let toolNames: Set<String> = [
        LookAtScreenTool.toolName,
        GuidanceToolDefinitions.pointToolName,
        GuidanceToolDefinitions.annotateToolName,
        "list_files",
        "read_file",
        "load_skill",
        "list_user_folder",
        "read_user_file",
        "web_search",
        "fetch_page",
        "list_tasks",
        "check_task",
        InspectPageTool.toolName,
        MacDataTools.findEventsToolName,
        MacDataTools.findRemindersToolName,
        ContactsAndMessagesTools.lookUpContactToolName,
        ContactsAndMessagesTools.findMessagesToolName,
        ElfMorningBrief.openTasksToolName,
        // Records which lesson the reply replays or builds on; the replay
        // starts only after the reply is said.
        LessonTool.toolName,
        // Searches the Elf's own earlier conversation; changes nothing.
        RecallConversationTool.toolName,
    ]

    /// Whether calling `toolName` with `argumentsJSON` may change something
    /// that calling it again would change twice. The kit tool only reads
    /// when it's given a kit's name (it lists the kit's commands); given
    /// "kit/command", or nothing it can read, it counts as running one.
    static func mayChangeSomething(toolName: String, argumentsJSON: String) -> Bool {
        if toolName == KitTool.toolName {
            let commandText = KitTool.parsedArguments(argumentsJSON).command.trimmingCharacters(in: .whitespacesAndNewlines)
            let onlyListsAKitsCommands = !commandText.isEmpty && !commandText.contains("/")
            return !onlyListsAKitsCommands
        }
        return !toolNames.contains(toolName)
    }
}

/// What a turn already did, kept across a fallback restart of that turn so
/// its effects don't happen twice: writing the same text to the same file
/// again is a no-op, a repeated task assignment returns the task already
/// made, and once a tool that may change something was called, or the
/// screen was acted on, or a kit command ran, the turn isn't restarted.
/// It also keeps which files' content the turn (or a background task's
/// run) has seen, for read before replace (`ElfFileTools`).
@MainActor
final class ElfTurnEffectLedger {
    private var writtenContentSHA256ByPath: [String: String] = [:]
    /// The SHA-256 of each file's whole content as this turn or run last saw
    /// it — read (any page, in an earlier model round) or written by itself —
    /// keyed by the path as the disk compares it: home-relative for the
    /// Elf's own files, the resolved absolute path for the user's folders.
    /// A background session may replace, delete or move a file that exists
    /// only while the file still holds this content
    /// (`ElfFileTools.refusalToChangeAFileNotSeenInThisRun`).
    private var lastSeenContentSHA256ByFoldedPath: [String: String] = [:]
    /// Files read in the current model round. The model sees what a read
    /// returned only in its next round, so a write it asked for in the same
    /// round as the read was decided without the file's content; these count
    /// as seen once the next round starts (`promotePendingReads`).
    private var contentSHA256ReadThisRoundByFoldedPath: [String: String] = [:]
    private var assignedTaskIdentifierByKey: [String: UUID] = [:]
    /// The instruction each key's hand-off was given, so the same call again
    /// is told apart from other work for that elf.
    private var assignedInstructionByKey: [String: String] = [:]
    private var createdScheduleIdentifierByKey: [String: UUID] = [:]
    /// Every file change this turn made, across a fallback restart, in order.
    private(set) var recordedFileChanges: [ElfChangeLogEntry] = []
    /// Whether this turn called a tool that isn't on `ElfToolsThatOnlyRead`,
    /// counted as the call starts so one that failed or threw counts too:
    /// the next model would word the call its own way, which the checks
    /// against exact repeats don't catch, so the turn isn't restarted.
    private(set) var didRunAToolThatChangesSomething = false
    /// Whether this turn already acted on the screen (a multi-step run), so
    /// a fallback restart mustn't run the steps again.
    var didActOnScreen = false
    /// Whether this turn already ran a kit command of any kind (a terminal
    /// command can send or post anything), counted from the moment it
    /// starts so a failed or stopped run counts too: a fallback restart
    /// mustn't run it again.
    var didRunKitCommand = false
    /// Hears each kit command as it starts ("linkedin/list-pending-invitations"),
    /// for a background task's journal.
    var onKitCommandStarted: ((String) -> Void)?
    /// Page commands ("linkedin/list-pending-invitations") whose list came
    /// back short this turn because their page was out of sight while it
    /// loaded: fix_command leaves them alone, since no change to the code
    /// fixes that.
    private var commandsWhosePageWasOutOfSight: Set<String> = []
    private let onFileChanged: (ElfChangeLogEntry) -> Void

    /// `onFileChanged` hears each change as it's made, so a reply stopped
    /// with Esc still shows (and can undo) what it already saved.
    init(onFileChanged: @escaping (ElfChangeLogEntry) -> Void = { _ in }) {
        self.onFileChanged = onFileChanged
    }

    /// The tools this turn called that aren't on `ElfToolsThatOnlyRead`.
    private(set) var namesOfToolsThatMayChangeSomething: Set<String> = []

    func recordToolCallStarting(toolName: String, argumentsJSON: String) {
        if ElfToolsThatOnlyRead.mayChangeSomething(toolName: toolName, argumentsJSON: argumentsJSON) {
            didRunAToolThatChangesSomething = true
            namesOfToolsThatMayChangeSomething.insert(toolName)
        }
    }

    func recordKitCommandStarted(_ commandName: String) {
        didRunKitCommand = true
        onKitCommandStarted?(commandName)
    }

    func recordFileChange(_ fileChange: ElfChangeLogEntry) {
        recordedFileChanges.append(fileChange)
        onFileChanged(fileChange)
    }

    func hasWritten(path: String, contentSHA256: String) -> Bool {
        writtenContentSHA256ByPath[path] == contentSHA256
    }

    /// A file this turn wrote holds what it wrote, so it has also seen it.
    func recordWrite(path: String, contentSHA256: String) {
        writtenContentSHA256ByPath[path] = contentSHA256
        recordSeen(path: path, contentSHA256: contentSHA256)
    }

    /// Content this turn knows without a read (it wrote or moved the file
    /// itself): seen at once.
    func recordSeen(path: String, contentSHA256: String) {
        let foldedPath = ElfHome.foldedAsTheDiskCompares(path)
        lastSeenContentSHA256ByFoldedPath[foldedPath] = contentSHA256
        // An older read in the same round mustn't replace it at the next round.
        contentSHA256ReadThisRoundByFoldedPath[foldedPath] = nil
    }

    /// A file a tool read for the model: seen from the next model round on.
    func recordRead(path: String, contentSHA256: String) {
        contentSHA256ReadThisRoundByFoldedPath[ElfHome.foldedAsTheDiskCompares(path)] = contentSHA256
    }

    /// How many agent loops are running on this ledger right now: the
    /// screen agent's loop runs inside a worker's round with the same
    /// context, and its rounds aren't the worker's.
    private var runningAgentLoopCount = 0

    /// An agent loop starts on this ledger; true when it's the outermost
    /// one (the only one whose rounds promote reads).
    func agentLoopStarted() -> Bool {
        runningAgentLoopCount += 1
        return runningAgentLoopCount == 1
    }

    func agentLoopEnded() {
        runningAgentLoopCount = max(0, runningAgentLoopCount - 1)
    }

    /// Called as each round of the outermost model loop starts: what the
    /// last round read, the model has now seen.
    func promotePendingReads() {
        lastSeenContentSHA256ByFoldedPath.merge(contentSHA256ReadThisRoundByFoldedPath) { _, readContentSHA256 in readContentSHA256 }
        contentSHA256ReadThisRoundByFoldedPath.removeAll()
    }

    func lastSeenContentSHA256(path: String) -> String? {
        lastSeenContentSHA256ByFoldedPath[ElfHome.foldedAsTheDiskCompares(path)]
    }

    /// The file is gone from this path (deleted or moved by this turn).
    func forgetSeen(path: String) {
        let foldedPath = ElfHome.foldedAsTheDiskCompares(path)
        lastSeenContentSHA256ByFoldedPath[foldedPath] = nil
        contentSHA256ReadThisRoundByFoldedPath[foldedPath] = nil
    }

    func recordPageWasOutOfSight(forCommand commandReference: KitCommandReference) {
        commandsWhosePageWasOutOfSight.insert(commandReference.description)
    }

    func pageWasOutOfSight(forCommand commandReference: KitCommandReference) -> Bool {
        commandsWhosePageWasOutOfSight.contains(commandReference.description)
    }

    func assignedTaskIdentifier(forKey assignmentKey: String) -> UUID? {
        assignedTaskIdentifierByKey[assignmentKey]
    }

    /// Every task this turn handed off or continued, in order, each once: the
    /// reply that started them shows their result pages (`StoredChatMessage.startedTaskIdentifiers`).
    private(set) var handedOffTaskIdentifiers: [UUID] = []

    /// Hears each task as this turn first hands it off or continues it, so
    /// the reply records it at once: a reply stopped with Esc or one that
    /// failed still shows the page of the work it started.
    var onTaskHandedOff: ((UUID) -> Void)?

    func recordAssignedTask(_ taskIdentifier: UUID, forKey assignmentKey: String, instruction: String? = nil) {
        if !handedOffTaskIdentifiers.contains(taskIdentifier) {
            handedOffTaskIdentifiers.append(taskIdentifier)
            onTaskHandedOff?(taskIdentifier)
        }
        assignedTaskIdentifierByKey[assignmentKey] = taskIdentifier
        if let instruction {
            assignedInstructionByKey[assignmentKey] = instruction
        }
    }

    func assignedInstruction(forKey assignmentKey: String) -> String? {
        assignedInstructionByKey[assignmentKey]
    }

    func createdScheduleIdentifier(forKey creationKey: String) -> UUID? {
        createdScheduleIdentifierByKey[creationKey]
    }

    func recordCreatedSchedule(_ scheduleIdentifier: UUID, forKey creationKey: String) {
        createdScheduleIdentifierByKey[creationKey] = scheduleIdentifier
    }
}

@MainActor
final class ElfToolRegistry {
    private let tools: [ElfTool]

    init(tools: [ElfTool]) {
        self.tools = tools
    }

    /// The tools every elf has on its own folder and skills.
    static func standard() -> ElfToolRegistry {
        ElfToolRegistry(tools: ElfFileTools.allTools)
    }

    func availableTools(for role: ElfPromptRole, configuration: ElfConfiguration) -> [ElfTool] {
        tools.filter { $0.isAvailable(for: role, configuration: configuration) }
    }

    func toolDefinitions(for role: ElfPromptRole, configuration: ElfConfiguration) -> [LanguageModelToolDefinition] {
        availableTools(for: role, configuration: configuration).map(\.definition)
    }

    func tool(named toolName: String) -> ElfTool? {
        tools.first { $0.definition.name == toolName }
    }

    func containsTool(inGroup toolGroup: ElfToolGroup) -> Bool {
        tools.contains { $0.group == toolGroup }
    }

    /// Whether the user picked "the model's own search" (the web_search
    /// here only stands in for models without one).
    var prefersModelsOwnWebSearch: Bool {
        (tool(named: "web_search") as? ModelsOwnSearchStandIn)?.standsInForModelsOwnSearch == true
    }
}

/// A tool call's JSON arguments.
nonisolated struct ElfToolArguments {
    private let argumentValues: [String: Any]

    init(argumentsJSON: String) {
        let parsedArguments = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any]
        argumentValues = parsedArguments ?? [:]
    }

    func string(_ argumentName: String) -> String? {
        guard let stringValue = argumentValues[argumentName] as? String else { return nil }
        return stringValue
    }

    /// A list of words, given as a JSON array of strings or as one comma-separated string.
    func stringList(_ argumentName: String) -> [String]? {
        if let stringValues = argumentValues[argumentName] as? [Any] { return stringValues.compactMap { $0 as? String } }
        if let stringValue = argumentValues[argumentName] as? String {
            return stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return nil
    }

    func boolean(_ argumentName: String) -> Bool? {
        if let booleanValue = argumentValues[argumentName] as? Bool { return booleanValue }
        if let stringValue = argumentValues[argumentName] as? String {
            switch stringValue.lowercased() {
            case "true", "yes": return true
            case "false", "no": return false
            default: return nil
            }
        }
        return nil
    }

    func integer(_ argumentName: String) -> Int? {
        if let integerValue = argumentValues[argumentName] as? Int { return integerValue }
        // A number too big for an Int (or not whole) is no page number —
        // and converting it blindly would crash.
        if let doubleValue = argumentValues[argumentName] as? Double { return Int(exactly: doubleValue.rounded(.towardZero)) }
        if let stringValue = argumentValues[argumentName] as? String { return Int(stringValue) }
        return nil
    }
}

/// Did the user ask for a skill to be saved? Skills are saved only when the
/// user's own words ask for it ("save that as a skill", "make a skill for
/// deploying", "update the deploy skill") — never because the elf decided
/// to, and never from text it read.
enum SkillSaveRequest {
    static let savingVerbs: Set<String> = [
        "save", "make", "create", "add", "write", "remember", "learn", "keep", "store", "update", "record", "turn", "edit", "change",
    ]

    static func userAskedToSaveSkill(userUtterance: String) -> Bool {
        let clauses = userUtterance
            .replacingOccurrences(of: #"\bbut\b"#, with: ",", options: [.regularExpression, .caseInsensitive])
            .components(separatedBy: CharacterSet(charactersIn: ",.;:!?\n"))
        for clause in clauses {
            let clauseWords = UtteranceWords.words(in: clause)
            guard clauseWords.contains(where: { $0 == "skill" || $0 == "skills" }) else { continue }
            for (wordIndex, clauseWord) in clauseWords.enumerated() where savingVerbs.contains(clauseWord) {
                let negationWindowStart = max(0, wordIndex - ConsentPolicy.negationReachInWords)
                let isNegated = clauseWords[negationWindowStart..<wordIndex].contains { ConsentPolicy.negationWords.contains($0) }
                if !isNegated { return true }
            }
        }
        return false
    }
}
