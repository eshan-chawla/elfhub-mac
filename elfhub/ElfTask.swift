//
//  ElfTask.swift
//  elfhub
//
//  A piece of work the main elf handed to an elf (or a background copy of
//  itself) to do in the background: what to do, what the main elf passed
//  along, the elf's progress notes, a question waiting for the user, what
//  the screen agent did for it, and the result. Tasks are kept in the elf's app-owned folder
//  (.elfhub/tasks/<id>.json, never exported); one running when elfhub quit
//  is queued again on the next launch, with its notes.
//
//    queued → running → done | failed | cancelled
//               ⇅                       │
//           needsInput → queued         └→ queued, only by a continue
//    (waiting for the user's answer)       (ElfTaskScheduler.continueTask)
//

import Foundation

nonisolated enum ElfTaskStatus: String, Codable, Sendable {
    case queued
    case running
    case needsInput
    case done
    case failed
    case cancelled

    var isFinished: Bool { self == .done || self == .failed || self == .cancelled }
}

nonisolated enum ElfTaskStatusMachine {
    private static let allowedMoves: [ElfTaskStatus: Set<ElfTaskStatus>] = [
        .queued: [.running, .cancelled],
        .running: [.needsInput, .done, .failed, .cancelled],
        .needsInput: [.queued, .cancelled],
    ]

    static func canMove(from currentStatus: ElfTaskStatus, to newStatus: ElfTaskStatus) -> Bool {
        allowedMoves[currentStatus]?.contains(newStatus) ?? false
    }

    /// A finished session (done, failed or cancelled) may go back in the
    /// queue, but only when the user continues it — never through an
    /// ordinary move, so an answer passed to a finished task still fails.
    static func canContinue(from currentStatus: ElfTaskStatus) -> Bool {
        currentStatus.isFinished
    }
}

nonisolated enum ElfTaskError: LocalizedError, Equatable {
    case statusMoveNotAllowed(from: ElfTaskStatus, to: ElfTaskStatus)
    case unknownTask
    /// Kit repairs are app-made: the app starts a new one when it needs one.
    case kitRepairCannotBeContinued
    case notFinishedSoCannotBeContinued(ElfTaskStatus)
    case notFinishedSoCannotBeDeleted(ElfTaskStatus)
    case stillEndingSoCannotBeDeleted
    case emptyFollowUp
    /// Steering is only for a session that is working now.
    case askingSoAnswerInstead
    case finishedSoContinueInstead
    case notStartedSoCannotBeTold
    case kitRepairCannotBeTold
    /// It waits on an approval card, which only the user answers, on the card
    /// (never an answer passed on by an Elf).
    case waitsForAnApprovalOnItsCard
    /// The card it was waiting on was answered already, or it never had that card.
    case notWaitingOnThatApprovalCard
    /// Its schedule's template is a newer elfhub's, whose limits this build doesn't know.
    case madeByANewerElfhub

    // Not localized: shown on the Work tab and also returned to the main Elf's task tools.
    var errorDescription: String? {
        switch self {
        case let .statusMoveNotAllowed(currentStatus, newStatus):
            return "A task that's \(currentStatus.rawValue) can't become \(newStatus.rawValue)."
        case .unknownTask:
            return "That task isn't there any more."
        case .kitRepairCannotBeContinued:
            return "A kit repair can't be continued; elfhub starts a new one when a command needs it."
        case let .notFinishedSoCannotBeContinued(currentStatus):
            return "That task is \(Self.statusInWords(currentStatus)), so it can't be continued. "
                + (currentStatus == .needsInput ? "Answer its question instead." : "Wait for it to finish, or cancel it.")
        case let .notFinishedSoCannotBeDeleted(currentStatus):
            return "That task is \(Self.statusInWords(currentStatus)), so it can't be deleted. Cancel it first."
        case .stillEndingSoCannotBeDeleted:
            return "That task is still wrapping up. Try again in a moment."
        case .emptyFollowUp:
            return "Say what to do next."
        case .askingSoAnswerInstead:
            return "That task is waiting for an answer to its question: answer it instead."
        case .finishedSoContinueInstead:
            return "That task has ended: continue it instead."
        case .notStartedSoCannotBeTold:
            return "That task hasn't started yet. Tell it once it's working."
        case .kitRepairCannotBeTold:
            return "A kit repair can't be told anything; elfhub runs it on its own."
        case .waitsForAnApprovalOnItsCard:
            return "It's waiting for you to allow or refuse something on its card. Answer it there."
        case .notWaitingOnThatApprovalCard:
            return "That card was already answered."
        case .madeByANewerElfhub:
            return "It was made by a newer elfhub. Update to run it."
        }
    }

    private static func statusInWords(_ status: ElfTaskStatus) -> String {
        switch status {
        case .queued: return "waiting to start"
        case .running: return "still running"
        case .needsInput: return "waiting for an answer"
        case .done: return "done"
        case .failed: return "stopped without finishing"
        case .cancelled: return "cancelled"
        }
    }
}

nonisolated struct ElfTaskResult: Codable, Equatable, Sendable {
    var summary: String
    /// Files the elf wrote for the user, as paths in its folder.
    var filePaths: [String]
}

nonisolated struct ElfTaskBudgetUsage: Codable, Equatable, Sendable {
    /// Every model round billed, across every run of the task (not per run).
    var rounds = 0
    var inputTokens = 0
    var outputTokens = 0
    /// Dollars from published prices, added up round by round. Nil while no
    /// round had a known price (see `ranOnChatGPTPlan` for plan use).
    var estimatedCostInUSD: Double?
    /// True once a round ran on the user's ChatGPT plan, which has no
    /// per-request price.
    var ranOnChatGPTPlan = false
    /// True once a round ran on a model on this Mac, which costs nothing.
    var ranOnThisMac = false
    var startedAt: Date?

    init() {}

    // Files saved before input tokens, cost and plan use were kept lack them.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rounds = try container.decodeIfPresent(Int.self, forKey: .rounds) ?? 0
        inputTokens = try container.decodeIfPresent(Int.self, forKey: .inputTokens) ?? 0
        outputTokens = try container.decodeIfPresent(Int.self, forKey: .outputTokens) ?? 0
        estimatedCostInUSD = try container.decodeIfPresent(Double.self, forKey: .estimatedCostInUSD)
        ranOnChatGPTPlan = try container.decodeIfPresent(Bool.self, forKey: .ranOnChatGPTPlan) ?? false
        ranOnThisMac = try container.decodeIfPresent(Bool.self, forKey: .ranOnThisMac) ?? false
        startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt)
    }
}

/// One message of a task session's own conversation with the user, text
/// only (a session never keeps screenshots or images): what it was asked,
/// what it asked and was told, and how each run ended. A continued session
/// starts from these (ElfTaskSessionMemory).
nonisolated struct ElfTaskSessionMessage: Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable {
        case user
        case elf
    }

    enum Kind: String, Codable, Sendable {
        /// The task as it was handed over.
        case instruction
        /// More work asked of a session that had ended (continue_task).
        case followUp
        /// A question the Elf asked; the session waited for the answer.
        case question
        /// The user's answer to that question.
        case answer
        /// Words the user told the session while it ran ("Tell it…",
        /// tell_task), read before its next round: they narrow or redirect,
        /// never answer or approve.
        case told
        /// The Elf's finish_task summary.
        case result
        /// Why a run ended without finishing (failed, out of budget, stopped).
        case couldNotFinish

        var role: Role {
            switch self {
            case .instruction, .followUp, .answer, .told: return .user
            case .question, .result, .couldNotFinish: return .elf
            }
        }
    }

    let kind: Kind
    let text: String
    let date: Date
    /// Outside content (a page, a file, the screen) read before this text
    /// was written: by the turn that handed the task over or passed the
    /// words on, or by the session before the Elf wrote it. Marked text is
    /// never shown to a model as the user's own words.
    let influencedBy: Set<ElfChangeLogEntry.Influence>
    /// For a follow-up: what the user actually said when someone else (the
    /// main Elf) passed it on in its own words. Never shown to a model; like
    /// the instruction, it is what counts as the user's own words in the
    /// session's runs (addresses in it may be opened), never the passed-on text.
    let usersOwnWords: String?

    var role: Role { kind.role }

    init(
        kind: Kind,
        text: String,
        date: Date,
        influencedBy: Set<ElfChangeLogEntry.Influence> = [],
        usersOwnWords: String? = nil
    ) {
        self.kind = kind
        self.text = text
        self.date = date
        self.influencedBy = influencedBy
        self.usersOwnWords = usersOwnWords
    }

    private enum CodingKeys: String, CodingKey {
        case kind, text, date, influencedBy, usersOwnWords
    }

    /// A mark this build can't read still counts: an unknown kind of
    /// outside content (or a damaged list) is read as a file, as the
    /// pipeline counts read text of unknown kind — never as no mark.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(Kind.self, forKey: .kind)
        text = try container.decode(String.self, forKey: .text)
        date = try container.decode(Date.self, forKey: .date)
        if !container.contains(.influencedBy) || (try? container.decodeNil(forKey: .influencedBy)) == true {
            influencedBy = []
        } else if let influenceNames = try? container.decode([String].self, forKey: .influencedBy) {
            influencedBy = Set(influenceNames.map { ElfChangeLogEntry.Influence(rawValue: $0) ?? .file })
        } else {
            influencedBy = [.file]
        }
        usersOwnWords = try? container.decodeIfPresent(String.self, forKey: .usersOwnWords)
    }
}

/// Where a task came from: the user's chat, or one of an Elf's schedules
/// (with the version of the schedule it was queued under).
nonisolated enum ElfTaskOrigin: Codable, Equatable, Hashable, Sendable {
    case chat
    case schedule(identifier: UUID, revision: Int)
}

/// An approved effect of a parked task while it's being carried out: what it
/// was, in plain words, and which card it came from.
nonisolated struct ElfEffectBeingCarriedOut: Codable, Equatable, Sendable {
    let requestIdentifier: UUID
    let plainWords: String
    let startedAt: Date
}

nonisolated struct ElfTask: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    /// The elf doing the work ("main" for a background copy of the main elf).
    let elfIdentifier: String
    let instruction: String
    /// What the main elf passed along with the instruction.
    var contextFromMain: String
    /// The chat the task came from, as plain exchanges.
    var conversationExcerpt: [ElfTaskConversationTurn]
    var originConversationIdentifier: UUID?
    var status: ElfTaskStatus
    var progressNotes: [String]
    /// A question the elf asked; the task waits for the answer.
    var pendingQuestion: String?
    /// The effect it parked on an approval card (ElfEffectApprovalGate),
    /// carried out exactly as shown once the user allows it on the card.
    var pendingEffectApproval: ElfEffectApprovalRequest?
    /// Effects the user didn't allow (or that couldn't be done) since the
    /// last report: said in the next report whatever the Elf writes, so a
    /// task never reports done over an effect that didn't happen.
    var effectsNotCarriedOut: [String]
    /// Set (and saved) the moment the user allowed its parked effect, before
    /// the effect is carried out, and cleared once it's done: a relaunch that
    /// finds it set says the effect may have happened, never offers the card again.
    var effectBeingCarriedOut: ElfEffectBeingCarriedOut?
    /// What the last run's `effectsNotCarriedOut` said when it ended, kept on its
    /// own so a report that isn't the summary (a scheduled run's page changes)
    /// still says it. Cleared when the session is continued.
    var notCarriedOutNote: String?
    /// True when the question is the elf asking for the screen.
    var isWaitingForTheScreen: Bool
    /// When the user said yes to the elf using their screen: its next run
    /// works on the screen (once, and only within a few minutes —
    /// ElfTaskScheduler.screenGrantLifetimeInSeconds).
    var screenGrantedAt: Date?
    var screenGrantedForNextRun: Bool { screenGrantedAt != nil }
    /// The user's answers to its questions, in order.
    var answers: [String]
    var result: ElfTaskResult?
    /// Why it failed, when it did.
    var failureReason: String?
    var budgetUsage: ElfTaskBudgetUsage
    /// True once the user has been told the result.
    var reportedToUser: Bool
    let createdAt: Date
    /// The web or the user's folders, once a run used them — kept, so a run
    /// resumed after a question still uses only that one.
    var usedResources: Set<ElfOutsideResource>
    /// What the task has read that could steer it, kept across runs.
    var influencedBy: Set<ElfChangeLogEntry.Influence>
    /// True when the main Elf handed this out (start_background_task); false when the
    /// user asked a side Elf directly. The main Elf's page lists these.
    var wasAssignedByMainElf: Bool
    /// What each run with the user's screen had the screen agent do, one
    /// record per run, saved as the work ran.
    var screenAgentRuns: [SavedScreenAgentRun]
    /// "kit/command" when this task repairs a kit command (KitRepair): it
    /// gets the kit tools without asking for the screen.
    var kitRepairCommand: String?
    /// A short name for reports and lists when the instruction is long or
    /// holds things the user doesn't need to read (a repair's code).
    var title: String?
    /// Where the task came from; a task saved before schedules existed is from a chat.
    var origin: ElfTaskOrigin
    /// What a schedule adds to its run, such as a watch's old and new text (already fenced as content). Kept apart
    /// from `instruction`, which counts as the user's own words: links in it unlock fetch_page and it can match skills.
    var scheduledRunNote: String?
    /// Runs queued again after the service was busy or the connection
    /// dropped (at most one); 0 in files from before it was kept.
    var transientFailureRetryCount: Int
    /// A queued task doesn't start before this (the requeue's two minutes).
    var notBefore: Date?
    /// The session's own conversation with the user, oldest first: empty in
    /// a file from before sessions (ElfTaskSessionMemory then rebuilds it
    /// from `instruction`, `answers` and `result`).
    var sessionMessages: [ElfTaskSessionMessage]
    /// When the session last changed hands: made, asked, answered, ended or
    /// continued. A file from before sessions counts from `createdAt`.
    var lastActivityAt: Date
    /// `budgetUsage.outputTokens` when the session was last continued: each
    /// continue gets a fresh `maximumOutputTokensPerTask` from here, while
    /// `budgetUsage` keeps the lifetime totals for Details. 0 until continued.
    var outputTokensAtLastContinuation: Int
    /// The user's "Include Messages" tick for this one task: only then does a
    /// run have find_messages. Set only by the user's own hand (the Scheduled
    /// card's form, or the Work tab's Continue); an Elf's start_background_task or
    /// continue_task can't set it, and a continue that isn't the user's clears it.
    var includesMessages: Bool
    /// The template of the schedule that queued it (the Morning brief), kept
    /// with the task so a continued run, even after its schedule is gone, is
    /// offered the same narrow tools (`ElfMorningBrief.toolsForRun`).
    var scheduleTemplate: ElfScheduleTemplate?

    /// Output tokens used since the session was made or last continued.
    var outputTokensSinceLastContinuation: Int {
        max(0, budgetUsage.outputTokens - outputTokensAtLastContinuation)
    }

    /// A scheduled run's page (its schedule's) as this run began: what its
    /// report is told against. Nil until the run starts; cleared when the
    /// session is continued, so the next run starts from the page as it is then.
    var resultPageAtRunStart: [ElfResultPageSectionFingerprint]?
    /// What the run changed on its schedule's page, worked out by code when
    /// it finished done. Nil when the page was empty as the run began (its
    /// report is then its summary) and for every other task.
    var resultPageChanges: ElfResultPageChanges?
    /// The instruction arrived through a Shortcut (Ask an Elf, Start a task):
    /// text from anywhere, never the user's own words. Its runs judge no words
    /// as the user's (no skill saved, no address unlocked by it) and start as
    /// having read outside content (`influencedBy`).
    var instructionCameFromAShortcut: Bool

    /// The schedule that queued this task, when one did.
    var scheduleIdentifier: UUID? {
        if case .schedule(let identifier, _) = origin { return identifier }
        return nil
    }

    /// What the user reads for this task: its title, else the instruction's
    /// first line, at most 140 characters.
    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        let firstLine = instruction.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces) ?? instruction
        return firstLine.count > Self.maximumDisplayTitleCharacters
            ? String(firstLine.prefix(Self.maximumDisplayTitleCharacters - 1)) + "…"
            : firstLine
    }

    static let maximumDisplayTitleCharacters = 140

    init(
        id: UUID = UUID(),
        elfIdentifier: String,
        instruction: String,
        contextFromMain: String = "",
        conversationExcerpt: [ElfTaskConversationTurn] = [],
        originConversationIdentifier: UUID? = nil,
        wasAssignedByMainElf: Bool = false,
        kitRepairCommand: String? = nil,
        title: String? = nil,
        origin: ElfTaskOrigin = .chat,
        scheduledRunNote: String? = nil,
        includesMessages: Bool = false,
        scheduleTemplate: ElfScheduleTemplate? = nil,
        instructionCameFromAShortcut: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.elfIdentifier = elfIdentifier
        self.instruction = instruction
        self.contextFromMain = contextFromMain
        self.conversationExcerpt = conversationExcerpt
        self.originConversationIdentifier = originConversationIdentifier
        self.status = .queued
        self.progressNotes = []
        self.pendingQuestion = nil
        self.pendingEffectApproval = nil
        self.effectsNotCarriedOut = []
        self.notCarriedOutNote = nil
        self.effectBeingCarriedOut = nil
        self.isWaitingForTheScreen = false
        self.screenGrantedAt = nil
        self.answers = []
        self.result = nil
        self.failureReason = nil
        self.budgetUsage = ElfTaskBudgetUsage()
        self.reportedToUser = false
        self.createdAt = createdAt
        self.usedResources = []
        self.influencedBy = []
        self.wasAssignedByMainElf = wasAssignedByMainElf
        self.screenAgentRuns = []
        self.kitRepairCommand = kitRepairCommand
        self.title = title
        self.origin = origin
        self.scheduledRunNote = scheduledRunNote
        self.transientFailureRetryCount = 0
        self.notBefore = nil
        self.sessionMessages = []
        self.lastActivityAt = createdAt
        self.outputTokensAtLastContinuation = 0
        self.includesMessages = includesMessages
        self.scheduleTemplate = scheduleTemplate
        self.instructionCameFromAShortcut = instructionCameFromAShortcut
    }

    /// Adds a message to the session's conversation (a blank one says
    /// nothing and is left out) and counts it as the session's latest activity.
    mutating func appendSessionMessage(
        _ kind: ElfTaskSessionMessage.Kind,
        text: String,
        influencedBy: Set<ElfChangeLogEntry.Influence>,
        usersOwnWords: String? = nil,
        at date: Date = Date()
    ) {
        lastActivityAt = date
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else { return }
        // A file from before sessions keeps the conversation rebuilt from what it has; a new task starts with its
        // instruction, which this append is.
        if sessionMessages.isEmpty && kind != .instruction {
            sessionMessages = sessionMessagesOrTheirRebuild
        }
        sessionMessages.append(ElfTaskSessionMessage(
            kind: kind, text: trimmedText, date: date, influencedBy: influencedBy, usersOwnWords: usersOwnWords
        ))
    }

    /// Keeps a task file from before sessions' rebuilt conversation as its
    /// own messages. The rebuild reads the task's status, answers, result
    /// and question, so it must be kept before anything changes them (a run
    /// starting, an answer, a stop, a follow-up): rebuilt after, a message
    /// would be doubled (the answer just added) or lost (the question just
    /// cleared). Does nothing once the task has messages.
    mutating func materializeRebuiltSession() {
        guard sessionMessages.isEmpty else { return }
        sessionMessages = sessionMessagesOrTheirRebuild
    }

    /// What a stopped task's session says about how it ended.
    static let stoppedBeforeFinishingText = "it was stopped before it finished."

    /// The session's conversation: its own messages, or for a task saved
    /// before sessions, what its file still has — the instruction, the
    /// answers (each "question → answer": the question is the Elf's), and how
    /// it ended or the question it waits on. Each keeps the task's mark, the
    /// instruction too: the file can't tell what it was handed over with
    /// from what it read, so its title counts as outside content if it read any.
    var sessionMessagesOrTheirRebuild: [ElfTaskSessionMessage] {
        guard sessionMessages.isEmpty else { return sessionMessages }
        var rebuiltMessages = [ElfTaskSessionMessage(kind: .instruction, text: instruction, date: createdAt, influencedBy: influencedBy)]
        for answer in answers {
            rebuiltMessages.append(ElfTaskSessionMessage(kind: .answer, text: answer, date: createdAt, influencedBy: influencedBy))
        }
        if let result {
            rebuiltMessages.append(ElfTaskSessionMessage(kind: .result, text: result.summary, date: createdAt, influencedBy: influencedBy))
        } else if status == .failed || status == .cancelled {
            rebuiltMessages.append(ElfTaskSessionMessage(
                kind: .couldNotFinish,
                text: failureReason ?? Self.stoppedBeforeFinishingText,
                date: createdAt,
                influencedBy: influencedBy
            ))
        } else if status == .needsInput, let pendingQuestion {
            rebuiltMessages.append(ElfTaskSessionMessage(kind: .question, text: pendingQuestion, date: createdAt, influencedBy: influencedBy))
        }
        return rebuiltMessages.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Moves the task to a new status, or throws when that move isn't allowed.
    mutating func move(to newStatus: ElfTaskStatus) throws {
        guard ElfTaskStatusMachine.canMove(from: status, to: newStatus) else {
            throw ElfTaskError.statusMoveNotAllowed(from: status, to: newStatus)
        }
        status = newStatus
    }

    /// Puts a finished session back in the queue for a continue, or throws
    /// when it isn't finished. Only `ElfTaskScheduler.continueTask` calls it.
    mutating func moveToQueuedToContinue() throws {
        guard ElfTaskStatusMachine.canContinue(from: status) else {
            throw ElfTaskError.notFinishedSoCannotBeContinued(status)
        }
        status = .queued
    }

    /// Saves a run's record: replaces the earlier copy of the same run,
    /// else adds it after the others.
    mutating func recordScreenAgentRun(_ screenAgentRun: SavedScreenAgentRun) {
        if let existingRunIndex = screenAgentRuns.firstIndex(where: { $0.id == screenAgentRun.id }) {
            screenAgentRuns[existingRunIndex] = screenAgentRun
        } else {
            screenAgentRuns.append(screenAgentRun)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, elfIdentifier, instruction, contextFromMain, conversationExcerpt, originConversationIdentifier, status
        case progressNotes, pendingQuestion, isWaitingForTheScreen, screenGrantedAt, answers, result, failureReason, budgetUsage
        case reportedToUser, createdAt, usedResources, influencedBy, wasAssignedByMainElf, screenAgentRuns, kitRepairCommand, title, origin, scheduledRunNote
        case transientFailureRetryCount, notBefore
        case sessionMessages, lastActivityAt, outputTokensAtLastContinuation, includesMessages, scheduleTemplate
        case resultPageAtRunStart, resultPageChanges
        case pendingEffectApproval, effectsNotCarriedOut, effectBeingCarriedOut, notCarriedOutNote
        case instructionCameFromAShortcut
    }

    /// Fields missing from older files get their defaults.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        elfIdentifier = try container.decode(String.self, forKey: .elfIdentifier)
        instruction = try container.decode(String.self, forKey: .instruction)
        contextFromMain = try container.decodeIfPresent(String.self, forKey: .contextFromMain) ?? ""
        conversationExcerpt = try container.decodeIfPresent([ElfTaskConversationTurn].self, forKey: .conversationExcerpt) ?? []
        originConversationIdentifier = try container.decodeIfPresent(UUID.self, forKey: .originConversationIdentifier)
        status = (try? container.decodeIfPresent(ElfTaskStatus.self, forKey: .status)) ?? .failed
        progressNotes = try container.decodeIfPresent([String].self, forKey: .progressNotes) ?? []
        pendingQuestion = try container.decodeIfPresent(String.self, forKey: .pendingQuestion)
        // A parked request that can't be read is dropped with its question kept, so the task still waits for the user.
        pendingEffectApproval = try? container.decodeIfPresent(ElfEffectApprovalRequest.self, forKey: .pendingEffectApproval)
        effectsNotCarriedOut = (try? container.decodeIfPresent([String].self, forKey: .effectsNotCarriedOut)) ?? []
        effectBeingCarriedOut = try? container.decodeIfPresent(ElfEffectBeingCarriedOut.self, forKey: .effectBeingCarriedOut)
        notCarriedOutNote = (try? container.decodeIfPresent(String.self, forKey: .notCarriedOutNote)) ?? nil
        isWaitingForTheScreen = try container.decodeIfPresent(Bool.self, forKey: .isWaitingForTheScreen) ?? false
        screenGrantedAt = try container.decodeIfPresent(Date.self, forKey: .screenGrantedAt)
        answers = try container.decodeIfPresent([String].self, forKey: .answers) ?? []
        result = try container.decodeIfPresent(ElfTaskResult.self, forKey: .result)
        failureReason = try container.decodeIfPresent(String.self, forKey: .failureReason)
        budgetUsage = try container.decodeIfPresent(ElfTaskBudgetUsage.self, forKey: .budgetUsage) ?? ElfTaskBudgetUsage()
        reportedToUser = try container.decodeIfPresent(Bool.self, forKey: .reportedToUser) ?? false
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        usedResources = (try? container.decodeIfPresent(Set<ElfOutsideResource>.self, forKey: .usedResources)) ?? []
        influencedBy = (try? container.decodeIfPresent(Set<ElfChangeLogEntry.Influence>.self, forKey: .influencedBy)) ?? []
        wasAssignedByMainElf = try container.decodeIfPresent(Bool.self, forKey: .wasAssignedByMainElf) ?? false
        // A damaged or unreadable record is dropped, never the task.
        screenAgentRuns = (try? container.decodeIfPresent([SavedScreenAgentRun].self, forKey: .screenAgentRuns)) ?? []
        kitRepairCommand = try? container.decodeIfPresent(String.self, forKey: .kitRepairCommand)
        title = try? container.decodeIfPresent(String.self, forKey: .title)
        // A missing or unreadable origin is a chat's, never a reason to drop the task.
        origin = (try? container.decodeIfPresent(ElfTaskOrigin.self, forKey: .origin)) ?? .chat
        scheduledRunNote = try container.decodeIfPresent(String.self, forKey: .scheduledRunNote)
        transientFailureRetryCount = (try? container.decodeIfPresent(Int.self, forKey: .transientFailureRetryCount)) ?? 0
        notBefore = try? container.decodeIfPresent(Date.self, forKey: .notBefore)
        // A message of a kind a later build added is dropped, never the task.
        var decodedSessionMessages: [ElfTaskSessionMessage] = []
        if var messagesContainer = try? container.nestedUnkeyedContainer(forKey: .sessionMessages) {
            while !messagesContainer.isAtEnd {
                if let sessionMessage = try? messagesContainer.decode(ElfTaskSessionMessage.self) {
                    decodedSessionMessages.append(sessionMessage)
                } else if (try? messagesContainer.decode(SkippedElement.self)) == nil {
                    break
                }
            }
        }
        sessionMessages = decodedSessionMessages
        lastActivityAt = (try? container.decodeIfPresent(Date.self, forKey: .lastActivityAt)) ?? createdAt
        outputTokensAtLastContinuation = (try? container.decodeIfPresent(Int.self, forKey: .outputTokensAtLastContinuation)) ?? 0
        // Kept so a run resumed after a relaunch reports against the page as it began; unreadable, it's as if unset.
        resultPageAtRunStart = (try? container.decodeIfPresent([ElfResultPageSectionFingerprint].self, forKey: .resultPageAtRunStart)) ?? nil
        resultPageChanges = (try? container.decodeIfPresent(ElfResultPageChanges.self, forKey: .resultPageChanges)) ?? nil
        includesMessages = (try? container.decodeIfPresent(Bool.self, forKey: .includesMessages)) ?? false
        scheduleTemplate = (try? container.decodeIfPresent(ElfScheduleTemplate.self, forKey: .scheduleTemplate)) ?? nil
        // Missing (an older task): not from a Shortcut. Unreadable: treated as
        // from one, so a damaged file can't make outside text the user's.
        do {
            instructionCameFromAShortcut = try container.decodeIfPresent(Bool.self, forKey: .instructionCameFromAShortcut) ?? false
        } catch {
            instructionCameFromAShortcut = true
        }
    }

    /// Reads past one element of a list without keeping it.
    private struct SkippedElement: Decodable {
        init(from decoder: Decoder) throws {}
    }
}

/// One exchange from the chat a task came from.
nonisolated struct ElfTaskConversationTurn: Codable, Equatable, Sendable {
    var userText: String
    var assistantText: String
}

/// What a task takes from the chat it was handed off from: the last few
/// exchanges, so it knows what "that" and "the second one" mean, and
/// whether that chat read outside content (a page, a file, the screen),
/// which the task then carries as its own mark.
nonisolated struct ElfTaskConversationHandOff: Equatable, Sendable {
    /// The last exchanges, oldest first.
    var excerpt: [ElfTaskConversationTurn]
    var chatHasReadOutsideContent: Bool
    /// The kinds the chat read, when it kept them (`ChatConversation.outsideContentKindsRead`).
    var chatOutsideContentKinds: Set<ElfChangeLogEntry.Influence>

    /// How much of the chat a task takes: its last 3 exchanges, each side
    /// cut to 4,000 characters (a pasted document stays in the chat; the
    /// task keeps the gist and its own instruction).
    static let maximumExchangeCount = 3
    static let maximumCharactersPerText = 4_000

    static let none = ElfTaskConversationHandOff(excerpt: [], chatHasReadOutsideContent: false)

    init(
        excerpt: [ElfTaskConversationTurn],
        chatHasReadOutsideContent: Bool,
        chatOutsideContentKinds: Set<ElfChangeLogEntry.Influence> = []
    ) {
        self.excerpt = Array(excerpt.suffix(Self.maximumExchangeCount)).map { exchange in
            ElfTaskConversationTurn(
                userText: Self.textCutToTheLimit(exchange.userText),
                assistantText: Self.textCutToTheLimit(exchange.assistantText)
            )
        }
        self.chatHasReadOutsideContent = chatHasReadOutsideContent
        self.chatOutsideContentKinds = chatOutsideContentKinds
    }

    /// The mark a task handed off from this chat starts with: what the turn
    /// that handed it off read, and what the chat read before — its kinds
    /// (a page's, so the task's writes carry the web warning), or a read of
    /// an unknown kind (counted as a file, like an Elf's report in the
    /// prompt) for a chat that didn't keep them.
    func taskInfluence(addingTurnInfluence turnInfluence: Set<ElfChangeLogEntry.Influence>) -> Set<ElfChangeLogEntry.Influence> {
        guard chatHasReadOutsideContent else { return turnInfluence }
        return turnInfluence.union(chatOutsideContentKinds.isEmpty ? [.file] : chatOutsideContentKinds)
    }

    private static func textCutToTheLimit(_ text: String) -> String {
        guard text.count > maximumCharactersPerText else { return text }
        return String(text.prefix(maximumCharactersPerText)) + "…"
    }
}

/// An elf's tasks on disk, in .elfhub/tasks/ — which elf tools can't reach
/// and exports never include.
nonisolated struct ElfTaskStore {
    let home: ElfHome

    init(home: ElfHome) {
        self.home = home
    }

    var tasksDirectory: URL { home.appDataDirectory.appendingPathComponent("tasks", isDirectory: true) }

    private static let jsonEncoder: JSONEncoder = {
        let jsonEncoder = JSONEncoder()
        jsonEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return jsonEncoder
    }()

    private static let jsonDecoder = JSONDecoder()

    func save(_ elfTask: ElfTask) throws {
        try FileManager.default.createDirectory(at: tasksDirectory, withIntermediateDirectories: true)
        try Self.jsonEncoder.encode(elfTask).write(
            to: tasksDirectory.appendingPathComponent("\(elfTask.id.uuidString).json"),
            options: .atomic
        )
    }

    /// Every task, oldest first. Files that can't be read are skipped.
    func tasks() -> [ElfTask] {
        let taskFileNames = (try? FileManager.default.contentsOfDirectory(atPath: tasksDirectory.path)) ?? []
        return taskFileNames
            .filter { $0.hasSuffix(".json") }
            .compactMap { taskFileName in
                guard let taskData = try? Data(contentsOf: tasksDirectory.appendingPathComponent(taskFileName)) else { return nil }
                return try? Self.jsonDecoder.decode(ElfTask.self, from: taskData)
            }
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// The task's journal sits beside it; ".events.jsonl" never matches the
    /// ".json" filter in `tasks()`.
    func journalURL(taskIdentifier: UUID) -> URL {
        tasksDirectory.appendingPathComponent("\(taskIdentifier.uuidString).events.jsonl")
    }

    /// The task, its journal and its result page go together.
    func delete(taskIdentifier: UUID) {
        try? FileManager.default.removeItem(at: tasksDirectory.appendingPathComponent("\(taskIdentifier.uuidString).json"))
        try? FileManager.default.removeItem(at: journalURL(taskIdentifier: taskIdentifier))
        home.deleteResultPage(taskIdentifier: taskIdentifier)
    }

    static let maximumInterruptedRunsInARow = 2
    static let questionAfterRepeatedInterruptions = "elfhub closed twice while I was working on this, so I stopped. Should I carry on?"

    /// Tasks that were running when elfhub quit go back in the queue, notes
    /// kept, so they pick up where they were.
    func requeueInterruptedTasks() throws -> [ElfTask] {
        var requeuedTasks: [ElfTask] = []
        for var interruptedTask in tasks() {
            // Whatever its status, a run that never ended (a crash between
            // finishing and the journal's last line) is closed on relaunch.
            let interruptedTaskJournal = ElfTaskJournal(store: self, taskIdentifier: interruptedTask.id)
            if ElfTaskJournal.latestRunIsOpen(entries: interruptedTaskJournal.entries()) {
                try? interruptedTaskJournal.append(.runEnded(reason: .interrupted))
            }
            guard interruptedTask.status == .running else { continue }
            // A task that keeps taking elfhub down with it must not restart itself on every launch.
            let interruptedRunCount = ElfTaskJournal.interruptedRunsInARow(entries: interruptedTaskJournal.entries())
            if interruptedRunCount >= Self.maximumInterruptedRunsInARow {
                interruptedTask.materializeRebuiltSession()
                interruptedTask.status = .needsInput
                interruptedTask.pendingQuestion = Self.questionAfterRepeatedInterruptions
                interruptedTask.isWaitingForTheScreen = false
                interruptedTask.appendSessionMessage(
                    .question, text: Self.questionAfterRepeatedInterruptions, influencedBy: interruptedTask.influencedBy
                )
                for runIndex in interruptedTask.screenAgentRuns.indices {
                    interruptedTask.screenAgentRuns[runIndex].closeOpenSubtasks(as: .interrupted, at: Date())
                }
                try save(interruptedTask)
                try? interruptedTaskJournal.append(.questionAsked(question: Self.questionAfterRepeatedInterruptions))
                continue
            }
            // Not a normal move (running → queued): the run it was in is gone.
            interruptedTask.status = .queued
            // Screen work that was going when elfhub quit never said how it
            // ended; it mustn't read as running when the task runs again.
            for runIndex in interruptedTask.screenAgentRuns.indices {
                interruptedTask.screenAgentRuns[runIndex].closeOpenSubtasks(as: .interrupted, at: Date())
            }
            try save(interruptedTask)
            requeuedTasks.append(interruptedTask)
        }
        return requeuedTasks
    }
}
