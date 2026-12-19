//
//  ElfTaskTools.swift
//  elfhub
//
//  The main elf's tools as manager: assigning work to an elf by name (or to
//  a background copy of itself), continuing a finished session with a
//  follow-up, listing, checking, cancelling and
//  answering tasks, and searching the chats saved on this Mac. Only the
//  main elf, answering the user, has them — side elfs and workers never
//  assign work to another elf (no elf-to-elf chains). A side elf the user
//  is talking to has one tool of its own here: handing work to a
//  background copy of itself. Either way a task takes the last exchanges
//  of the chat it came from, and that chat's outside-content mark.
//

import Foundation

enum ElfTaskTools {
    static func tools(
        elfManager: ElfManager,
        scheduler: ElfTaskScheduler,
        savedConversationsProvider: @escaping () -> [ChatConversation],
        conversationHandOffProvider: @escaping (UUID?) -> ElfTaskConversationHandOff = { _ in .none },
        backgroundWorkRefusal: @escaping (Elf) -> String? = { _ in nil }
    ) -> [ElfTool] {
        [
            AssignTaskTool(
                elfManager: elfManager,
                scheduler: scheduler,
                conversationHandOffProvider: conversationHandOffProvider,
                backgroundWorkRefusal: backgroundWorkRefusal
            ),
            ContinueTaskTool(
                elfManager: elfManager,
                scheduler: scheduler,
                conversationHandOffProvider: conversationHandOffProvider,
                backgroundWorkRefusal: backgroundWorkRefusal
            ),
            TellTaskTool(
                elfManager: elfManager,
                scheduler: scheduler,
                conversationHandOffProvider: conversationHandOffProvider
            ),
            ListTasksTool(elfManager: elfManager, scheduler: scheduler),
            CheckTaskTool(elfManager: elfManager, scheduler: scheduler),
            CancelTaskTool(elfManager: elfManager, scheduler: scheduler),
            AnswerTaskTool(elfManager: elfManager, scheduler: scheduler, conversationHandOffProvider: conversationHandOffProvider),
            SearchChatsTool(savedConversationsProvider: savedConversationsProvider),
        ]
    }

    /// A side elf's own hand-off, for the turn the user is talking to it in.
    static func sideElfHandOffTool(
        scheduler: ElfTaskScheduler,
        conversationHandOffProvider: @escaping (UUID?) -> ElfTaskConversationHandOff,
        backgroundWorkRefusal: @escaping (Elf) -> String? = { _ in nil }
    ) -> ElfTool {
        HandOffToABackgroundCopyTool(
            scheduler: scheduler, conversationHandOffProvider: conversationHandOffProvider, backgroundWorkRefusal: backgroundWorkRefusal
        )
    }

    /// What a hand-off came to.
    enum HandOffOutcome {
        case started(ElfTask)
        /// The same hand-off again this turn (a retry): the task it made.
        case alreadyStarted(UUID)
        /// Other work for an elf whose task from this turn is still queued:
        /// added to that task as a follow-up.
        case addedToQueuedTask(ElfTask)
        /// Nothing started, and why (for the model).
        case refused(String)
    }

    /// Queues a task handed off in a foreground turn, one per elf per turn,
    /// with the excerpt and mark of the chat it came from — after reading
    /// outside content (this turn, or the chat before it), only when the
    /// user's own words ask for it. The same hand-off again returns the task
    /// it made (a turn that handed off is never restarted on a fallback
    /// model, so a restart can't word it anew); other work for that elf joins
    /// its task while it's still queued, and is otherwise refused back to the
    /// model, never dropped.
    static func handOff(
        to assignedElf: Elf,
        instruction: String,
        contextFromMain: String,
        wasAssignedByMainElf: Bool,
        scheduler: ElfTaskScheduler,
        conversationHandOffProvider: (UUID?) -> ElfTaskConversationHandOff,
        backgroundWorkRefusal: (Elf) -> String?,
        context: ElfToolContext
    ) throws -> HandOffOutcome {
        let admission = try admitHandOff(
            to: assignedElf,
            instruction: instruction,
            scheduler: scheduler,
            conversationHandOffProvider: conversationHandOffProvider,
            backgroundWorkRefusal: backgroundWorkRefusal,
            context: context
        )
        let conversationHandOff: ElfTaskConversationHandOff
        let originConversationIdentifier: UUID?
        switch admission {
        case let .alreadyHandedOff(alreadyAssignedTaskIdentifier):
            return .alreadyStarted(alreadyAssignedTaskIdentifier)
        case let .addedToThisTurnsTask(joinedTask):
            return .addedToQueuedTask(joinedTask)
        case let .refused(refusal):
            return .refused(refusal)
        case let .admitted(admittedConversationHandOff, admittedOriginConversationIdentifier):
            conversationHandOff = admittedConversationHandOff
            originConversationIdentifier = admittedOriginConversationIdentifier
        }
        let handedOffTask = try scheduler.enqueue(
            elfIdentifier: assignedElf.id,
            instruction: instruction,
            contextFromMain: contextFromMain,
            conversationExcerpt: conversationHandOff.excerpt,
            originConversationIdentifier: originConversationIdentifier,
            wasAssignedByMainElf: wasAssignedByMainElf,
            influencedBy: conversationHandOff.taskInfluence(addingTurnInfluence: context.influencedBy)
        )
        context.turnEffectLedger.recordAssignedTask(handedOffTask.id, forKey: assignedElf.id, instruction: instruction)
        return .started(handedOffTask)
    }

    /// Whether a foreground turn may hand work to an elf now — a new task
    /// or a continued session alike, so both go through the same checks.
    enum HandOffAdmission {
        /// It may: with what the chat it came from passes on.
        case admitted(ElfTaskConversationHandOff, originConversationIdentifier: UUID?)
        /// The same hand-off again this turn: the task it was.
        case alreadyHandedOff(UUID)
        /// Other work for an elf this turn already handed a task that is
        /// still queued: added to that task as a follow-up.
        case addedToThisTurnsTask(ElfTask)
        case refused(String)
    }

    /// The checks every hand-off of a foreground turn passes, in order: the
    /// same hand-off again (the ledger, keyed by the elf, with the
    /// instruction it was given; a continue counts as that elf's hand-off),
    /// the user-words gate after outside content
    /// (`refusalUnlessTheUserAskedForBackgroundWork`), and the elf's
    /// background model (none, or at a spend limit). Other work for an elf
    /// already handed a task this turn then joins that task while it's
    /// queued, or is refused with the reason, so the model can say so.
    static func admitHandOff(
        to assignedElf: Elf,
        instruction: String,
        continuingTaskIdentifier: UUID? = nil,
        scheduler: ElfTaskScheduler,
        conversationHandOffProvider: (UUID?) -> ElfTaskConversationHandOff,
        backgroundWorkRefusal: (Elf) -> String?,
        context: ElfToolContext
    ) throws -> HandOffAdmission {
        let thisTurnsTaskIdentifier = context.turnEffectLedger.assignedTaskIdentifier(forKey: assignedElf.id)
        // A continue names its task: only that one can be this turn's task again.
        let isThisTurnsTask = continuingTaskIdentifier.map { $0 == thisTurnsTaskIdentifier } ?? true
        if let thisTurnsTaskIdentifier, isThisTurnsTask,
           context.turnEffectLedger.assignedInstruction(forKey: assignedElf.id).map({ sameInstruction($0, instruction) }) ?? false {
            return .alreadyHandedOff(thisTurnsTaskIdentifier)
        }
        try Task.checkCancellation()
        let (conversationHandOff, originConversationIdentifier) = conversationHandOffOfTheTurnsChat(
            context: context, conversationHandOffProvider: conversationHandOffProvider
        )
        if let refusal = refusalUnlessTheUserAskedForBackgroundWork(
            assignedElf: assignedElf,
            instruction: instruction,
            continuingTaskIdentifier: continuingTaskIdentifier,
            context: context,
            chatHasReadOutsideContent: conversationHandOff.chatHasReadOutsideContent
        ) {
            return .refused(refusal)
        }
        // As the long-request route: no task that would only fail or pause at once.
        if let refusal = backgroundWorkRefusal(assignedElf) {
            return .refused(refusal)
        }
        if let thisTurnsTaskIdentifier {
            guard isThisTurnsTask, let joinedTask = scheduler.addFollowUpToQueuedTask(
                taskIdentifier: thisTurnsTaskIdentifier,
                followUp: instruction,
                usersOwnWords: context.userUtterance,
                influencedBy: conversationHandOff.taskInfluence(addingTurnInfluence: context.influencedBy)
            ) else {
                return .refused(thisTurnsTaskAlreadyStartedRefusal(for: assignedElf, context: context))
            }
            // Already this turn's (its reply shows it); recorded again so the reply keeps it whatever path made it.
            context.turnEffectLedger.recordAssignedTask(joinedTask.id, forKey: assignedElf.id)
            return .addedToThisTurnsTask(joinedTask)
        }
        return .admitted(conversationHandOff, originConversationIdentifier: originConversationIdentifier)
    }

    /// What the chat the turn is in passes on (its excerpt and its mark),
    /// and that chat's identifier; the turn's own live view of whether the
    /// chat read outside content counts too.
    static func conversationHandOffOfTheTurnsChat(
        context: ElfToolContext,
        conversationHandOffProvider: (UUID?) -> ElfTaskConversationHandOff
    ) -> (conversationHandOff: ElfTaskConversationHandOff, originConversationIdentifier: UUID?) {
        var originConversationIdentifier: UUID?
        if case let .turn(conversationIdentifier) = context.origin {
            originConversationIdentifier = conversationIdentifier
        }
        var conversationHandOff = conversationHandOffProvider(originConversationIdentifier)
        conversationHandOff.chatHasReadOutsideContent = conversationHandOff.chatHasReadOutsideContent || context.chatHasReadOutsideContent
        return (conversationHandOff, originConversationIdentifier)
    }

    /// The same instruction, but for case and spacing: a retry of the call.
    private static func sameInstruction(_ firstInstruction: String, _ secondInstruction: String) -> Bool {
        ElfNameRules.foldedForComparison(firstInstruction) == ElfNameRules.foldedForComparison(secondInstruction)
    }

    /// Other work for an elf whose task from this turn has started: one
    /// task per elf per turn, so the model puts it all in one next time.
    static func thisTurnsTaskAlreadyStartedRefusal(for assignedElf: Elf, context: ElfToolContext) -> String {
        let elfName = assignedElf.id == context.elf.id ? "you" : assignedElf.configuration.identity.name
        let verb = assignedElf.id == context.elf.id ? "have" : "has"
        return "\(elfName) already \(verb) " + thisTurnsTaskAlreadyStartedRefusalEnd
    }

    static let thisTurnsTaskAlreadyStartedRefusalEnd = "this turn's task; put both in one instruction."
    static let missingElfOrInstructionRefusal = "give the Elf's name and the instruction."
    /// How assign_task's refusal for a name it doesn't know starts; the
    /// rest names the Elfs there are, for the model.
    static let unknownElfRefusalStart = "there's no Elf called "

    nonisolated static let backgroundWorkNeedsTheUsersOwnAskRefusal = "only the user can start that, in their own words: ask them to say what to do, such as \"\(TaskRequest.backgroundWorkExampleRequest)\"."

    nonisolated static let instructionAddsAnAddressRefusal = "that instruction has a web address or email the user didn't write. ask them to say what to do in their own words, with the address."

    /// After reading a file, a page or an elf's report, text the elf read
    /// can't start work; only the user's current message can (never the
    /// model's words or text it quoted).
    /// - Only the chat read it earlier (that text is still in the history the
    ///   model reads): the message names the elf being handed the work, or
    ///   shares a content word with the instruction ("do the same for
    ///   Porto"). A bare "yes" carries nothing of the work, so it's refused
    ///   and the model asks the user to say it.
    /// - This turn read outside content: on top of that, the message asks for
    ///   work outright (`TaskRequest.userAskedForBackgroundWork`, a word that
    ///   carries work, never "task", "tell" or "get"), since what was just
    ///   read may have put any other word in the instruction.
    /// - The only thing this turn read is the report of the session being
    ///   continued (a report the user wasn't told aloud is news in the status
    ///   block): as in a marked chat, since a follow-up to it ("add two more
    ///   sources to that") is about the very text it read.
    /// - Either way, an instruction with a web address, host or email the
    ///   message doesn't have is refused.
    /// - `wordsThatAlsoAskOutright` are a tool's own words for asking it
    ///   (tell_task's "tell" and "task"), counted as asking outright for it alone.
    static func refusalUnlessTheUserAskedForBackgroundWork(
        assignedElf: Elf,
        instruction: String,
        continuingTaskIdentifier: UUID? = nil,
        context: ElfToolContext,
        chatHasReadOutsideContent: Bool,
        wordsThatAlsoAskOutright: Set<String> = []
    ) -> String? {
        let readOnlyTheContinuedSessionsReport = continuingTaskIdentifier.map { context.outsideContentIsOnlyTheReport(ofTask: $0) } ?? false
        let thisTurnReadOutsideContent = !context.influencedBy.isEmpty && !readOnlyTheContinuedSessionsReport
        guard thisTurnReadOutsideContent || chatHasReadOutsideContent || readOnlyTheContinuedSessionsReport else { return nil }
        let userUtterance = context.userUtterance
        guard !TaskRequest.instructionAddsAnAddress(instruction, userUtterance: userUtterance) else {
            return instructionAddsAnAddressRefusal
        }
        let userAskedOutright = TaskRequest.userAskedForBackgroundWork(userUtterance: userUtterance)
            || UtteranceWords.words(in: userUtterance).contains { wordsThatAlsoAskOutright.contains($0) }
        if thisTurnReadOutsideContent && !userAskedOutright {
            return backgroundWorkNeedsTheUsersOwnAskRefusal
        }
        // The elf the user is talking to is called by its name, so naming it says nothing about this work.
        let namesTheAssignedElf = assignedElf.id != context.elf.id
            ? TaskRequest.userNames(assignedElf, userUtterance: userUtterance)
            : assignedElf.id == ElfManager.mainElfIdentifier && UtteranceWords.words(in: userUtterance).contains("yourself")
        let sharesAWordWithTheInstruction = TaskRequest.sharesAContentWord(userUtterance: userUtterance, instruction: instruction)
        return namesTheAssignedElf || sharesAWordWithTheInstruction ? nil : backgroundWorkNeedsTheUsersOwnAskRefusal
    }

    static func assigneeName(_ assignedElf: Elf) -> String {
        assignedElf.id == ElfManager.mainElfIdentifier ? "a background copy of you" : assignedElf.configuration.identity.name
    }

    /// What the model and the chat are told when more work joined the
    /// queued task this turn already handed to that elf.
    static func joinedTaskOutcome(_ joinedTask: ElfTask, instruction: String, assignedElf: Elf) -> ElfToolOutcome {
        ElfToolOutcome(
            resultText: "added that to task \(ElfStatusBlock.shortTaskIdentifier(joinedTask.id)), which \(assigneeName(assignedElf)) hasn't started yet.",
            chatNotes: ["added \"\(instruction)\" to \(assigneeName(assignedElf))'s task"],
            createdTaskIdentifiers: [joinedTask.id]
        )
    }

    /// Words that mean "a background copy of you".
    static let selfReferenceWords: Set<String> = ["main", "me", "myself", "yourself", "you", "self"]

    /// The elf a name (or alias) stands for; "yourself" or the main elf's
    /// own name mean a background copy of the main elf.
    static func elf(named requestedName: String, in elfManager: ElfManager) -> Elf? {
        let foldedRequestedName = ElfNameRules.foldedForComparison(requestedName)
        if selfReferenceWords.contains(foldedRequestedName) { return elfManager.mainElf }
        return elfManager.elfs.first { elf in
            ([elf.configuration.identity.name] + elf.configuration.identity.aliases)
                .contains { ElfNameRules.foldedForComparison($0) == foldedRequestedName }
        }
    }

    static func elfName(forIdentifier elfIdentifier: String, in elfManager: ElfManager) -> String {
        elfManager.elf(withIdentifier: elfIdentifier)?.configuration.identity.name ?? elfIdentifier
    }

    /// One line about a task, for list_tasks and check_task.
    static func summaryLine(for elfTask: ElfTask, elfManager: ElfManager) -> String {
        let elfName = elfIdentifierDisplayName(elfTask.elfIdentifier, elfManager: elfManager)
        var summaryLine = "- task \(ElfStatusBlock.shortTaskIdentifier(elfTask.id)) · \(elfName) · \(elfTask.status.rawValue) · \"\(elfTask.displayTitle)\""
        if let pendingQuestion = elfTask.pendingQuestion { summaryLine += " · asks: " + pendingQuestion }
        if let resultSummary = elfTask.result?.summary { summaryLine += " · result: " + resultSummary }
        if let failureReason = elfTask.failureReason { summaryLine += " · couldn't finish: " + failureReason }
        return summaryLine
    }

    /// The same line with the task's own words (title, question, result) left
    /// out and `standInWords` in their place.
    static func summaryLineWithoutItsWords(for elfTask: ElfTask, elfManager: ElfManager, standInWords: String) -> String {
        let elfName = elfIdentifierDisplayName(elfTask.elfIdentifier, elfManager: elfManager)
        return "- task \(ElfStatusBlock.shortTaskIdentifier(elfTask.id)) · \(elfName) · \(elfTask.status.rawValue) · \(standInWords)"
    }

    private static func elfIdentifierDisplayName(_ elfIdentifier: String, elfManager: ElfManager) -> String {
        elfIdentifier == ElfManager.mainElfIdentifier ? "you (in the background)" : elfName(forIdentifier: elfIdentifier, in: elfManager)
    }
}

private protocol MainElfOnlyTool: ElfTool {}
extension MainElfOnlyTool {
    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool {
        role == .mainForeground
    }
}

private struct AssignTaskTool: MainElfOnlyTool {
    let elfManager: ElfManager
    let scheduler: ElfTaskScheduler
    let conversationHandOffProvider: (UUID?) -> ElfTaskConversationHandOff
    let backgroundWorkRefusal: (Elf) -> String?
    let group = ElfToolGroup.tasks
    let resultFeedsBackToModel = false
    let definition = LanguageModelToolDefinition(
        name: "assign_task",
        description: "Hand longer work (research, writing, several steps) to one of your Elfs to do in the background, or to \"yourself\" for a background copy of you. They report back when done; tell the user in a few words who's on it.",
        inputSchema: [
            "type": "object",
            "properties": [
                "elf": ["type": "string", "description": "the Elf's name, or \"yourself\""],
                "instruction": ["type": "string", "description": "what to do, as you'd tell them"],
                "context": ["type": "string", "description": "anything from the conversation they need to know"],
            ],
            "required": ["elf", "instruction"],
        ]
    )

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let arguments = ElfToolArguments(argumentsJSON: argumentsJSON)
        guard let requestedElfName = arguments.string("elf"),
              let instruction = arguments.string("instruction")?.trimmingCharacters(in: .whitespacesAndNewlines), !instruction.isEmpty else {
            return .failure(ElfTaskTools.missingElfOrInstructionRefusal)
        }
        guard let assignedElf = ElfTaskTools.elf(named: requestedElfName, in: elfManager) else {
            let otherElfNames = elfManager.elfs.filter { $0.id != ElfManager.mainElfIdentifier }.map(\.configuration.identity.name)
            let knownNamesText = otherElfNames.isEmpty ? "you have no other Elfs yet; use \"yourself\"." : "your Elfs are " + otherElfNames.joined(separator: ", ") + ", or \"yourself\"."
            return .failure(ElfTaskTools.unknownElfRefusalStart + "\(requestedElfName). " + knownNamesText)
        }
        do {
            let handOffOutcome = try ElfTaskTools.handOff(
                to: assignedElf,
                instruction: instruction,
                contextFromMain: arguments.string("context") ?? "",
                wasAssignedByMainElf: true,
                scheduler: scheduler,
                conversationHandOffProvider: conversationHandOffProvider,
                backgroundWorkRefusal: backgroundWorkRefusal,
                context: context
            )
            let assignedTask: ElfTask
            switch handOffOutcome {
            case let .alreadyStarted(alreadyAssignedTaskIdentifier):
                return ElfToolOutcome(resultText: "already assigned.", createdTaskIdentifiers: [alreadyAssignedTaskIdentifier])
            case let .addedToQueuedTask(joinedTask):
                return ElfTaskTools.joinedTaskOutcome(joinedTask, instruction: instruction, assignedElf: assignedElf)
            case let .refused(refusal):
                return .failure(refusal)
            case let .started(startedTask):
                assignedTask = startedTask
            }
            let assigneeName = ElfTaskTools.assigneeName(assignedElf)
            return ElfToolOutcome(
                resultText: "assigned task \(ElfStatusBlock.shortTaskIdentifier(assignedTask.id)) to \(assigneeName).",
                chatNotes: ["assigned \"\(instruction)\" to \(assigneeName)"],
                createdTaskIdentifiers: [assignedTask.id]
            )
        } catch {
            return .failure("couldn't assign it: \(error.localizedDescription)")
        }
    }
}

/// A side elf the user is talking to hands longer work to a background
/// copy of itself, in the same round: it never assigns another elf.
private struct HandOffToABackgroundCopyTool: ElfTool {
    let scheduler: ElfTaskScheduler
    let conversationHandOffProvider: (UUID?) -> ElfTaskConversationHandOff
    let backgroundWorkRefusal: (Elf) -> String?
    let group = ElfToolGroup.tasks
    let resultFeedsBackToModel = false
    let definition = LanguageModelToolDefinition(
        name: "start_background_task",
        description: "Hand longer work (anything that needs the web, several files or many steps; not screen work, which you do here as usual) to a background copy of you. It reports back when done; tell the user in a few words that you're on it.",
        inputSchema: [
            "type": "object",
            "properties": [
                "instruction": ["type": "string", "description": "what to do, as the user asked it"],
                "context": ["type": "string", "description": "anything from the conversation it needs to know"],
            ],
            "required": ["instruction"],
        ]
    )

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool {
        role == .sideElfForeground
    }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let arguments = ElfToolArguments(argumentsJSON: argumentsJSON)
        guard let instruction = arguments.string("instruction")?.trimmingCharacters(in: .whitespacesAndNewlines), !instruction.isEmpty else {
            return .failure("give the instruction.")
        }
        do {
            let handOffOutcome = try ElfTaskTools.handOff(
                to: context.elf,
                instruction: instruction,
                contextFromMain: arguments.string("context") ?? "",
                wasAssignedByMainElf: false,
                scheduler: scheduler,
                conversationHandOffProvider: conversationHandOffProvider,
                backgroundWorkRefusal: backgroundWorkRefusal,
                context: context
            )
            let startedTask: ElfTask
            switch handOffOutcome {
            case let .alreadyStarted(alreadyStartedTaskIdentifier):
                return ElfToolOutcome(resultText: "already started.", createdTaskIdentifiers: [alreadyStartedTaskIdentifier])
            case let .addedToQueuedTask(joinedTask):
                return ElfTaskTools.joinedTaskOutcome(joinedTask, instruction: instruction, assignedElf: context.elf)
            case let .refused(refusal):
                return .failure(refusal)
            case let .started(handedOffTask):
                startedTask = handedOffTask
            }
            return ElfToolOutcome(
                resultText: "started task \(ElfStatusBlock.shortTaskIdentifier(startedTask.id)) in the background.",
                chatNotes: ["working on \"\(instruction)\" in the background"],
                createdTaskIdentifiers: [startedTask.id]
            )
        } catch {
            return .failure("couldn't start it: \(error.localizedDescription)")
        }
    }
}

/// A follow-up to a finished session: it reopens that session (its own
/// conversation, summary and brief) rather than starting a new one. The same
/// checks as assign_task, and a continue counts as that elf's one hand-off
/// this turn.
private struct ContinueTaskTool: MainElfOnlyTool {
    let elfManager: ElfManager
    let scheduler: ElfTaskScheduler
    let conversationHandOffProvider: (UUID?) -> ElfTaskConversationHandOff
    let backgroundWorkRefusal: (Elf) -> String?
    let group = ElfToolGroup.tasks
    let resultFeedsBackToModel = false
    let definition = LanguageModelToolDefinition(
        name: "continue_task",
        description: "Continue a finished background task (done, stopped or couldn't finish) with a follow-up, by its id from [elfhub status] or list_tasks: the same Elf picks it up with everything it did so far. For new work, use assign_task. Tell the user in a few words who's on it.",
        inputSchema: [
            "type": "object",
            "properties": [
                "id": ["type": "string", "description": "the task id"],
                "instruction": ["type": "string", "description": "what to do next, as you'd tell them"],
                "context": ["type": "string", "description": "anything new from the conversation they need to know"],
            ],
            "required": ["id", "instruction"],
        ]
    )

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let arguments = ElfToolArguments(argumentsJSON: argumentsJSON)
        guard let shortIdentifier = arguments.string("id"),
              let instruction = arguments.string("instruction")?.trimmingCharacters(in: .whitespacesAndNewlines), !instruction.isEmpty else {
            return .failure("give the task id and what to do next.")
        }
        guard let continuedTask = scheduler.task(withShortIdentifier: shortIdentifier) else {
            return .failure("there's no task with that id. use list_tasks.")
        }
        guard let workingElf = elfManager.elf(withIdentifier: continuedTask.elfIdentifier) else {
            return .failure("the Elf for that task is gone. use assign_task for new work.")
        }
        // Why a session can't be continued is said before the user-words gate, so a turn
        // that read something still learns to wait for or answer it. This turn's own
        // queued task is the exception: more work may still join it.
        let isThisTurnsTask = context.turnEffectLedger.assignedTaskIdentifier(forKey: workingElf.id) == continuedTask.id
        if !isThisTurnsTask {
            if continuedTask.kitRepairCommand != nil {
                return .failure(ElfTaskError.kitRepairCannotBeContinued.localizedDescription)
            }
            if !continuedTask.status.isFinished {
                return .failure(ElfTaskError.notFinishedSoCannotBeContinued(continuedTask.status).localizedDescription)
            }
        }
        do {
            let admission = try ElfTaskTools.admitHandOff(
                to: workingElf,
                instruction: instruction,
                continuingTaskIdentifier: continuedTask.id,
                scheduler: scheduler,
                conversationHandOffProvider: conversationHandOffProvider,
                backgroundWorkRefusal: backgroundWorkRefusal,
                context: context
            )
            switch admission {
            case let .alreadyHandedOff(alreadyHandedOffTaskIdentifier):
                return ElfToolOutcome(resultText: "already handed on this turn.", createdTaskIdentifiers: [alreadyHandedOffTaskIdentifier])
            case let .addedToThisTurnsTask(joinedTask):
                return ElfTaskTools.joinedTaskOutcome(joinedTask, instruction: instruction, assignedElf: workingElf)
            case let .refused(refusal):
                return .failure(refusal)
            case let .admitted(conversationHandOff, originConversationIdentifier):
                let reopenedTask = try scheduler.continueTask(
                    taskIdentifier: continuedTask.id,
                    followUp: instruction,
                    contextFromMain: arguments.string("context") ?? "",
                    usersOwnWords: context.userUtterance,
                    originConversationIdentifier: originConversationIdentifier,
                    influencedBy: conversationHandOff.taskInfluence(addingTurnInfluence: context.influencedBy)
                )
                context.turnEffectLedger.recordAssignedTask(reopenedTask.id, forKey: workingElf.id, instruction: instruction)
                // Its reports now go to this chat, and its title shows here: a title from outside content
                // brings its mark along, so this chat counts as having read it (the pipeline records the
                // turn's reading on the chat). The chat it came from keeps its own marks.
                let titleMark = ElfStatusBlock.outsideContentInTitle(of: continuedTask)
                if let originConversationIdentifier, continuedTask.originConversationIdentifier != originConversationIdentifier,
                   !titleMark.isEmpty {
                    context.influencedBy.formUnion(titleMark)
                }
                let workerName = workingElf.id == ElfManager.mainElfIdentifier ? "a background copy of you" : workingElf.configuration.identity.name
                // A title from outside content is named only in the chat the session came from
                // (as it was before this continue moved its reports here), else by its id.
                let sessionNameInTheNote = ElfStatusBlock.titleShown(for: continuedTask, inConversation: originConversationIdentifier) == .hidden
                    ? "task \(ElfStatusBlock.shortTaskIdentifier(reopenedTask.id))"
                    : "\"\(reopenedTask.displayTitle)\""
                // A continued run of a schedule waits while another of its runs is unfinished.
                let waitingNote = scheduler.isWaitingForItsSchedulesCurrentRun(reopenedTask)
                    ? ", \(ElfTaskScheduler.waitingForTheSchedulesCurrentRunText)" : ""
                return ElfToolOutcome(
                    resultText: "continued task \(ElfStatusBlock.shortTaskIdentifier(reopenedTask.id)) with \(workerName)\(waitingNote).",
                    chatNotes: ["\(workerName) carries on with \(sessionNameInTheNote)\(waitingNote)"],
                    createdTaskIdentifiers: [reopenedTask.id]
                )
            }
        } catch let taskError as ElfTaskError {
            return .failure(taskError.localizedDescription)
        } catch {
            return .failure("couldn't continue it: \(error.localizedDescription)")
        }
    }
}

/// Passes the user's own words to a session working now, read before its
/// worker's next round (`ElfTaskScheduler.tell`). Gated as continue_task is:
/// the words must come from the user's current message (a content word of
/// theirs, no address they didn't write), and after outside content the
/// same ruling applies. It never answers a question (answer_task) or
/// reopens a finished session (continue_task); what it passes approves
/// nothing and changes nothing the task may use.
private struct TellTaskTool: MainElfOnlyTool {
    let elfManager: ElfManager
    let scheduler: ElfTaskScheduler
    let conversationHandOffProvider: (UUID?) -> ElfTaskConversationHandOff
    let group = ElfToolGroup.tasks
    let resultFeedsBackToModel = false
    let definition = LanguageModelToolDefinition(
        name: "tell_task",
        description: "Pass the user's own words from this message to a background task that is working now, by its id from [elfhub status] or list_tasks: it reads them before its next step, to narrow or redirect what it does (\"only hotels near the river\"). Not for its question (use answer_task) or a finished task (use continue_task). It can't approve anything, skip a confirmation or change what the task may use.",
        inputSchema: [
            "type": "object",
            "properties": [
                "id": ["type": "string", "description": "the task id"],
                "words": ["type": "string", "description": "what the user wants it told, in their words"],
            ],
            "required": ["id", "words"],
        ]
    )

    /// How a user asks for this tool ("tell the task: only river hotels"):
    /// after outside content they count as asking outright here, though for
    /// every tool they still carry no work (`TaskRequest.wordsThatCarryNoWork`),
    /// so the words passed on must still share a word of the work with the message.
    static let wordsThatAskToTellATask: Set<String> = ["tell", "task"]

    static let wordsMustBeTheUsersRefusal = "only the user's own words from this message can be passed on to a running task. ask them what to tell it."

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let arguments = ElfToolArguments(argumentsJSON: argumentsJSON)
        guard let shortIdentifier = arguments.string("id"),
              let words = arguments.string("words")?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty else {
            return .failure("give the task id and what to tell it.")
        }
        guard let toldTask = scheduler.task(withShortIdentifier: shortIdentifier) else {
            return .failure("there's no task with that id. use list_tasks.")
        }
        guard let workingElf = elfManager.elf(withIdentifier: toldTask.elfIdentifier) else {
            return .failure("the Elf for that task is gone.")
        }
        // Why it can't be told is said first, so the model learns the right path.
        if toldTask.kitRepairCommand != nil {
            return .failure(ElfTaskError.kitRepairCannotBeTold.localizedDescription)
        }
        switch toldTask.status {
        case .running: break
        case .needsInput:
            return .failure("that task is waiting for an answer to its question: use answer_task with the user's answer.")
        case .queued:
            return .failure("that task hasn't started yet: tell it once it's working, or use continue_task when it's done.")
        case .done, .failed, .cancelled:
            return .failure("that task has ended: use continue_task to give it more to do.")
        }
        let userUtterance = context.userUtterance
        guard !TaskRequest.instructionAddsAnAddress(words, userUtterance: userUtterance) else {
            return .failure(ElfTaskTools.instructionAddsAnAddressRefusal)
        }
        guard TaskRequest.sharesAContentWord(userUtterance: userUtterance, instruction: words) else {
            return .failure(Self.wordsMustBeTheUsersRefusal)
        }
        let (conversationHandOff, _) = ElfTaskTools.conversationHandOffOfTheTurnsChat(
            context: context, conversationHandOffProvider: conversationHandOffProvider
        )
        if let refusal = ElfTaskTools.refusalUnlessTheUserAskedForBackgroundWork(
            assignedElf: workingElf,
            instruction: words,
            continuingTaskIdentifier: toldTask.id,
            context: context,
            chatHasReadOutsideContent: conversationHandOff.chatHasReadOutsideContent,
            wordsThatAlsoAskOutright: Self.wordsThatAskToTellATask
        ) {
            return .failure(refusal)
        }
        do {
            try scheduler.tell(
                taskIdentifier: toldTask.id,
                words: words,
                usersOwnWords: context.userUtterance,
                influencedBy: conversationHandOff.taskInfluence(addingTurnInfluence: context.influencedBy)
            )
        } catch let taskError as ElfTaskError {
            return .failure(taskError.localizedDescription)
        }
        let workerName = ElfTaskTools.assigneeName(workingElf)
        return ElfToolOutcome(
            resultText: "told task \(ElfStatusBlock.shortTaskIdentifier(toldTask.id)); \(workerName) reads it before its next step.",
            chatNotes: ["Told \(workingElf.configuration.identity.name): \(words)"]
        )
    }
}

private struct ListTasksTool: MainElfOnlyTool {
    let elfManager: ElfManager
    let scheduler: ElfTaskScheduler
    let group = ElfToolGroup.tasks
    let resultFeedsBackToModel = true
    let definition = LanguageModelToolDefinition(
        name: "list_tasks",
        description: "List your Elfs' background tasks: running, waiting for an answer, and recently finished.",
        inputSchema: ["type": "object", "properties": [:]]
    )

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let listedTasks = scheduler.tasks.filter { !$0.status.isFinished } + scheduler.tasks.filter(\.status.isFinished).suffix(10)
        guard !listedTasks.isEmpty else { return ElfToolOutcome(resultText: "no tasks.") }
        // A task's summary, question and failure are an elf's words, which may carry what it read.
        context.influencedBy.insert(.file)
        return ElfToolOutcome(resultText: listedTasks.map { ElfTaskTools.summaryLine(for: $0, elfManager: elfManager) }.joined(separator: "\n"))
    }
}

private struct CheckTaskTool: MainElfOnlyTool {
    let elfManager: ElfManager
    let scheduler: ElfTaskScheduler
    let group = ElfToolGroup.tasks
    let resultFeedsBackToModel = true
    let definition = LanguageModelToolDefinition(
        name: "check_task",
        description: "See one task in full: its status, notes, question and result.",
        inputSchema: ["type": "object", "properties": ["id": ["type": "string", "description": "the task id"]], "required": ["id"]]
    )

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        guard let shortIdentifier = ElfToolArguments(argumentsJSON: argumentsJSON).string("id"),
              let checkedTask = scheduler.task(withShortIdentifier: shortIdentifier) else {
            return .failure("there's no task with that id. use list_tasks.")
        }
        var detailLines = [ElfTaskTools.summaryLine(for: checkedTask, elfManager: elfManager)]
        if !checkedTask.progressNotes.isEmpty {
            detailLines.append("notes:\n" + checkedTask.progressNotes.map { "  - " + $0 }.joined(separator: "\n"))
        }
        if let filePaths = checkedTask.result?.filePaths, !filePaths.isEmpty {
            detailLines.append("files: " + filePaths.joined(separator: ", "))
        }
        // A task's notes, question, summary and failure are an elf's words, which may carry what it read.
        context.influencedBy.insert(.file)
        return ElfToolOutcome(resultText: detailLines.joined(separator: "\n"))
    }
}

private struct CancelTaskTool: MainElfOnlyTool {
    let elfManager: ElfManager
    let scheduler: ElfTaskScheduler
    let group = ElfToolGroup.tasks
    let resultFeedsBackToModel = false
    let definition = LanguageModelToolDefinition(
        name: "cancel_task",
        description: "Stop a task the user no longer wants.",
        inputSchema: ["type": "object", "properties": ["id": ["type": "string"]], "required": ["id"]]
    )

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        guard let shortIdentifier = ElfToolArguments(argumentsJSON: argumentsJSON).string("id"),
              let cancelledTask = scheduler.task(withShortIdentifier: shortIdentifier) else {
            return .failure("there's no task with that id. use list_tasks.")
        }
        scheduler.cancel(taskIdentifier: cancelledTask.id)
        return ElfToolOutcome(resultText: "cancelled task \(ElfStatusBlock.shortTaskIdentifier(cancelledTask.id)).")
    }
}

private struct AnswerTaskTool: MainElfOnlyTool {
    let elfManager: ElfManager
    let scheduler: ElfTaskScheduler
    let conversationHandOffProvider: (UUID?) -> ElfTaskConversationHandOff
    let group = ElfToolGroup.tasks
    let resultFeedsBackToModel = false
    let definition = LanguageModelToolDefinition(
        name: "answer_task",
        description: "Pass the user's answer to a task that asked a question; it carries on.",
        inputSchema: [
            "type": "object",
            "properties": ["id": ["type": "string"], "answer": ["type": "string", "description": "the user's answer, in their words"]],
            "required": ["id", "answer"],
        ]
    )

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let arguments = ElfToolArguments(argumentsJSON: argumentsJSON)
        guard let shortIdentifier = arguments.string("id"), let answer = arguments.string("answer"),
              let answeredTask = scheduler.task(withShortIdentifier: shortIdentifier) else {
            return .failure("give the task id and the answer.")
        }
        // A hands-free sentence never gives a task the screen (key, click or typing does).
        guard TaskRequest.wordsMayAnswer(
            taskIsWaitingForTheScreen: answeredTask.isWaitingForTheScreen,
            taskHoldsAScreenGrant: answeredTask.screenGrantedForNextRun,
            userWordsMayAuthorizeScreenEffects: context.userWordsMayAuthorizeScreenEffects
        ) else {
            return .failure("that question gives the task the user's screen, and a hands-free sentence can't answer it. tell the user to answer it by holding the push-to-talk key, typing, or in the task's card.")
        }
        // An answer is the user's, never one the elf made up.
        guard TaskRequest.answerComesFromTheUser(answer: answer, userUtterance: context.userUtterance) else {
            return .failure("that isn't what the user said. ask them, and pass on their words.")
        }
        // The answer carries what this turn and the chat it's in read, as a hand-off from that chat does.
        let conversationHandOff = ElfTaskTools.conversationHandOffOfTheTurnsChat(
            context: context, conversationHandOffProvider: conversationHandOffProvider
        ).conversationHandOff
        do {
            try scheduler.answer(
                taskIdentifier: answeredTask.id,
                answer: answer,
                usersOwnWords: context.userUtterance,
                influencedBy: conversationHandOff.taskInfluence(addingTurnInfluence: context.influencedBy)
            )
            return ElfToolOutcome(resultText: "passed on; the task carries on.")
        } catch ElfTaskError.waitsForAnApprovalOnItsCard {
            // Only the user answers a card, on the card: an answer passed on by an Elf never approves an effect.
            return .failure("that task is waiting for the user to allow or refuse something on its card. only they answer it, on the card; tell them.")
        } catch {
            return .failure("that task isn't waiting for an answer.")
        }
    }
}

private struct SearchChatsTool: MainElfOnlyTool {
    let savedConversationsProvider: () -> [ChatConversation]
    let group = ElfToolGroup.memory
    let resultFeedsBackToModel = true
    let definition = LanguageModelToolDefinition(
        name: "search_chats",
        description: "Search the user's earlier chats saved on this Mac, newest first, when they refer to something you talked about before.",
        inputSchema: ["type": "object", "properties": ["query": ["type": "string", "description": "a few words to look for"]], "required": ["query"]]
    )

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        guard let query = ElfToolArguments(argumentsJSON: argumentsJSON).string("query") else { return .failure("give a few words to look for.") }
        let searchResults = ChatConversationSearch.search(query: query, in: savedConversationsProvider())
        guard !searchResults.isEmpty else { return ElfToolOutcome(resultText: "nothing found for \"\(query)\".") }
        let resultLines = searchResults.map { searchResult in
            "- \"\(searchResult.conversationTitle)\" (\(searchResult.updatedAt.formatted(date: .abbreviated, time: .omitted))): \(searchResult.snippet)"
        }
        // What the elf reads from old chats may steer what it writes next.
        context.influencedBy.insert(.file)
        return ElfToolOutcome(resultText: resultLines.joined(separator: "\n"))
    }
}

// MARK: - The user's words

/// Checks that background work and answers to tasks come from what the user
/// said, not from text an elf read.
enum TaskRequest {
    /// An example of asking for work outright, shown to the user and the
    /// model: it has a word of `backgroundWorkWords`, which are English, so
    /// the text shows it in English in every language (an argument, never
    /// written into a translation).
    nonisolated static let backgroundWorkExampleRequest = "research hotels in Porto"

    static let backgroundWorkWords: Set<String> = [
        "assign", "ask", "have", "get", "tell", "let", "delegate", "hand", "background", "task", "tasks",
        "research", "look", "find", "dig", "draft", "write", "work", "check", "compile", "gather", "summarise", "summarize",
        "search", "compare", "plan",
    ]

    /// Words of a chat that carry nothing of the work itself ("yes, go
    /// ahead", "tell me more"), on top of the memory rule's everyday words:
    /// sharing one of them with an instruction says nothing.
    static let wordsThatCarryNoWork: Set<String> = [
        "yes", "yeah", "yep", "ok", "okay", "sure", "fine", "go", "ahead", "more", "same", "thanks", "thank",
        "now", "then", "too", "again", "all", "some", "any", "one", "thing", "things", "stuff", "tell", "let",
        "get", "make", "want", "like", "need", "see", "know", "sounds", "good", "great", "right", "if", "up", "out",
        // Asking after work already under way ("how's the task going?", "why did the page say that?") names
        // the work, the Elfs, the screen or a page, not what to do: an injected instruction is full of them.
        "task", "tasks", "work", "working", "worked", "background", "job", "jobs", "elf", "elfs", "elves",
        "status", "update", "updates", "updated", "result", "results", "done", "finished", "progress",
        "page", "pages", "file", "files", "screen", "say", "says", "said", "saying",
        "why", "where", "when", "what", "how", "going", "doing", "yet", "show", "still", "happening",
    ]

    /// The user's message names the elf by its name or an alias, as words.
    static func userNames(_ elf: Elf, userUtterance: String) -> Bool {
        let utteranceWords = UtteranceWords.words(in: ElfNameRules.foldedForComparison(userUtterance))
        return ([elf.configuration.identity.name] + elf.configuration.identity.aliases).contains { name in
            let nameWords = UtteranceWords.words(in: ElfNameRules.foldedForComparison(name))
            return !nameWords.isEmpty && UtteranceWords.firstIndex(ofPhrase: nameWords.joined(separator: " "), in: utteranceWords) != nil
        }
    }

    /// The user's message and the instruction share a content word — not an
    /// everyday word (the memory rule's) or one that carries no work — the
    /// same word or an inflection of it ("hotel", "hotels").
    static func sharesAContentWord(userUtterance: String, instruction: String) -> Bool {
        let userContentWords = MainElfMemoryChangeValidator.contentWords(of: userUtterance).filter { !wordsThatCarryNoWork.contains($0) }
        let instructionContentWords = MainElfMemoryChangeValidator.contentWords(of: instruction).filter { !wordsThatCarryNoWork.contains($0) }
        return userContentWords.contains { userWord in
            instructionContentWords.contains { MainElfMemoryChangeValidator.wordsAreTheSameOrInflections(userWord, $0) }
        }
    }

    /// The instruction names a web address or host the user's message
    /// doesn't (`ElfScheduleAddressCheck`, as the schedule tool checks), or
    /// an email address it doesn't have.
    static func instructionAddsAnAddress(_ instruction: String, userUtterance: String) -> Bool {
        if ElfScheduleAddressCheck.hostsTheUserGave(namedIn: [instruction], userUtterance: userUtterance) == nil { return true }
        let lowercasedUtterance = userUtterance.lowercased()
        return emailAddresses(in: instruction).contains { !lowercasedUtterance.contains($0) }
    }

    private static func emailAddresses(in text: String) -> [String] {
        guard let emailPattern = try? NSRegularExpression(pattern: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#) else { return [] }
        return emailPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { emailMatch in
            Range(emailMatch.range, in: text).map { text[$0].lowercased() }
        }
    }

    static let wordsThatCarryNoAnswer: Set<String> = [
        "the", "a", "an", "it", "is", "to", "and", "or", "of", "in", "on", "for", "please", "that", "this", "with",
    ]

    /// The user asked for work to be done or handed off, outright: a word of
    /// `backgroundWorkWords` that isn't also one of `wordsThatCarryNoWork`
    /// ("how's the task going?" and "tell me more" ask for nothing).
    static func userAskedForBackgroundWork(userUtterance: String) -> Bool {
        UtteranceWords.words(in: userUtterance).contains { backgroundWorkWords.contains($0) && !wordsThatCarryNoWork.contains($0) }
    }

    /// Whether this turn's words may answer the task's question: a hands-free
    /// turn's never answer one that gives the task the screen — a request
    /// for it, or a question parked with an unused yes the next run would use.
    static func wordsMayAnswer(taskIsWaitingForTheScreen: Bool, taskHoldsAScreenGrant: Bool, userWordsMayAuthorizeScreenEffects: Bool) -> Bool {
        userWordsMayAuthorizeScreenEffects || !(taskIsWaitingForTheScreen || taskHoldsAScreenGrant)
    }

    /// The answer passed to a task is in the user's words: one of its
    /// meaningful words is something the user said.
    static func answerComesFromTheUser(answer: String, userUtterance: String) -> Bool {
        let userWords = Set(UtteranceWords.words(in: userUtterance))
        let answerWords = UtteranceWords.words(in: answer).filter { !wordsThatCarryNoAnswer.contains($0) }
        guard !answerWords.isEmpty else { return false }
        return answerWords.contains { userWords.contains($0) }
    }
}
