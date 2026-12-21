//
//  KitTool.swift
//  elfhub
//
//  The one tool an Elf uses its kits through: `kit(command, inputs)` runs a
//  command ("chrome/load-extension") outside the conversation and returns
//  a line; `kit(command: "chrome")` lists a kit's commands. The kits are
//  listed in the prompt (ElfPromptContext.kitsSection), so the Elf knows
//  what it can do without reading anything first.
//
//  Kit commands run without asking each time: an Elf choosing a command
//  from its kits is part of the request it is working on. A command that
//  acts on the screen still needs action mode and Accessibility, and every
//  step keeps the hard lines (KitScreenActionExecutor). A kit that isn't
//  elfhub's own is checked before its first use (KitAuditor), and the chat
//  says how that went; one that didn't pass never runs. A page command
//  changes web pages, so it needs action mode too (not Accessibility: it
//  runs through the browser extension).
//
//  By kind: terminal, screen and page commands run their code
//  (KitCommandRunner; page code through KitPageCodeRunner); an agent
//  command's brief goes to the screen agent; a chain runs its commands in
//  order and stops at the first that doesn't finish (never another chain).
//  When a screen or page command fails, the job goes to the screen agent
//  when the turn has screen work, with the command's description, inputs,
//  hints and "done when" as the hand-over.
//  Kits the user turned off in Settings › Kits don't exist for the Elf.
//
//  Each run shows under the reply as it happens (a KitActivityCard: the
//  command, its progress lines, its result or why it didn't work). A page
//  command's result, and the output of a command that declares outputs,
//  comes back to the Elf whole (up to 20,000 characters), so a command
//  that reads data answers like a tool; other commands report their last
//  line.
//

import Foundation

/// The kits for one turn: listed in the prompt, the tools that run and
/// save them (made with the turn's screen work, when it has any, and
/// where to report what they do for the reply's cards), and the saver
/// hand_to_screen_agent's save_as uses.
@MainActor
struct KitsForTurn {
    let kits: [Kit]
    let commandSaver: KitCommandSaver?
    /// "Learn kit commands as Elfs work", as it was when the turn began.
    var learnsCommandsAutomatically = true
    /// Action mode and the browser extension, as they were when the turn
    /// began: inspect_page needs both.
    var isActionModeEnabled = false
    var isExtensionConnected = false
    /// Every kit tool; the turn's KitToolOffer picks which go out.
    let makeTools: (_ screenWork: ScreenWorkForTurn?, _ reportKitActivity: ((SavedKitActivity) -> Void)?) -> [ElfTool]

    /// Which kit tools go out, decided once when the turn or task begins.
    func offer(for asker: KitToolAsker) -> KitToolOffer {
        KitToolOffer.decided(
            for: asker,
            kits: kits,
            learnsCommandsAutomatically: learnsCommandsAutomatically,
            isActionModeEnabled: isActionModeEnabled,
            isExtensionConnected: isExtensionConnected
        )
    }

    /// Every kit tool for a turn or a background run, before its offer picks.
    static func allKitTools(
        library: KitLibrary,
        runner: KitCommandRunner,
        auditor: KitAuditor?,
        commandSaver: KitCommandSaver?,
        learnsCommandsAutomatically: Bool,
        isActionModeEnabled: @escaping () -> Bool,
        hasAccessibilityPermission: @escaping () -> Bool,
        screenWork: ScreenWorkForTurn?,
        reportKitActivity: ((SavedKitActivity) -> Void)?,
        requestRepair: ((KitRepairRequest) -> Bool)?,
        highImpactApprovals: KitHighImpactApprovals? = nil
    ) -> [ElfTool] {
        var kitTools: [ElfTool] = [
            KitTool(
                library: library,
                runner: runner,
                auditor: auditor,
                commandSaver: commandSaver,
                learnsCommandsAutomatically: learnsCommandsAutomatically,
                isActionModeEnabled: isActionModeEnabled,
                hasAccessibilityPermission: hasAccessibilityPermission,
                screenWork: screenWork,
                reportKitActivity: reportKitActivity,
                requestRepair: requestRepair,
                highImpactApprovals: highImpactApprovals
            ),
        ]
        if let commandSaver {
            kitTools.append(SaveCommandTool(saver: commandSaver, runner: runner, reportKitActivity: reportKitActivity))
        }
        kitTools.append(FixCommandTool(library: library, requestRepair: requestRepair))
        kitTools.append(InspectPageTool(
            pageCodeRunner: runner.pageCodeRunner,
            isActionModeEnabled: isActionModeEnabled,
            // Only kits that may run count, so importing an unchecked
            // kit doesn't widen what inspect_page opens.
            kitWebsiteHosts: { [library] in
                library.readKitsInUse()
                    .filter { KitCommandRunner.reasonItCantRun(trust: library.trust(forKitSlug: $0.slug), kitSlug: $0.slug) == nil }
                    .flatMap(\.websiteHosts)
            },
            reportKitActivity: reportKitActivity
        ))
        return kitTools
    }
}

/// Who a turn's kit tools are for: it decides whether the tools that save
/// kit commands go out.
enum KitToolAsker: Equatable {
    /// A turn with the user, started by their own message (never the
    /// model's or an Elf's text).
    case user(message: String)
    /// A background task's run: only a kit repair saves commands.
    case backgroundTask(isKitRepair: Bool)
}

/// Which kit tools a turn or a background run offers. Decided once when it
/// begins and kept for all its rounds: adding or removing a tool between
/// rounds would change the cached prefix of a request that only ever grows.
struct KitToolOffer: Equatable {
    /// kit: the Elf has at least one kit in use.
    var offersKitTool: Bool
    /// inspect_page: action mode on and the extension connected.
    var offersInspectPage: Bool
    /// save_command, save_screen_steps and fix_command: in the foreground
    /// with learning on or when the user's message asks to save, make, fix
    /// or correct a command; in the background only for a kit repair.
    var offersSavingTools: Bool
    /// Why save_as doesn't save when the saving tools aren't offered.
    var reasonSavingIsNotOffered: String? = nil
    /// The saving tools go out because learning is on, in the user's turn,
    /// and their message didn't ask to save, make or fix a command: a save
    /// the Elf makes is its own, and one that isn't kept is quiet (no card,
    /// and the Elf doesn't mention it). False for a kit repair, which
    /// reports what it did as before.
    var savesWereNotAskedFor = false

    static func decided(
        for asker: KitToolAsker,
        kits: [Kit],
        learnsCommandsAutomatically: Bool,
        isActionModeEnabled: Bool,
        isExtensionConnected: Bool
    ) -> KitToolOffer {
        let offersSavingTools: Bool
        let reasonSavingIsNotOffered: String
        let savesWereNotAskedFor: Bool
        switch asker {
        case let .user(message):
            let userAskedToSaveOrFixACommand = KitCommandRequest.userAskedToSaveOrFixACommand(userMessage: message, kits: kits)
            offersSavingTools = learnsCommandsAutomatically || userAskedToSaveOrFixACommand
            reasonSavingIsNotOffered = Self.notAskedReason
            savesWereNotAskedFor = learnsCommandsAutomatically && !userAskedToSaveOrFixACommand
        case let .backgroundTask(isKitRepair):
            offersSavingTools = isKitRepair
            reasonSavingIsNotOffered = Self.backgroundTaskReason
            savesWereNotAskedFor = false
        }
        return KitToolOffer(
            offersKitTool: !kits.isEmpty,
            offersInspectPage: isActionModeEnabled && isExtensionConnected,
            offersSavingTools: offersSavingTools,
            reasonSavingIsNotOffered: offersSavingTools ? nil : reasonSavingIsNotOffered,
            savesWereNotAskedFor: savesWereNotAskedFor
        )
    }

    static let notAskedReason = "Not saved as a kit command: kit commands are saved only when the user asks (learning is off in Settings › Kits)."
    static let backgroundTaskReason = "Not saved as a kit command: a background task saves kit commands only when it is repairing one."

    static let savingToolNames: Set<String> = [SaveCommandTool.toolName, SaveScreenStepsTool.toolName, FixCommandTool.toolName]

    /// The tools of `candidateTools` this offer lets go out; others pass.
    func offeredTools(from candidateTools: [ElfTool]) -> [ElfTool] {
        candidateTools.filter { candidateTool in
            let toolName = candidateTool.definition.name
            if toolName == KitTool.toolName { return offersKitTool }
            if toolName == InspectPageTool.toolName { return offersInspectPage }
            if Self.savingToolNames.contains(toolName) { return offersSavingTools }
            return true
        }
    }
}

/// Did the user's own message ask to save, make, fix or correct a kit
/// command? A saving verb and "command" or "kit" (or one of their commands' names)
/// in the same clause, not negated. Never judged on the model's text.
enum KitCommandRequest {
    static let savingOrFixingVerbs: Set<String> = ["save", "make", "create", "write", "fix", "correct", "repair"]
    static let commandWords: Set<String> = ["command", "commands", "kit", "kits"]

    static func userAskedToSaveOrFixACommand(userMessage: String, kits: [Kit]) -> Bool {
        // A command by its name ("list pending invitations") or its slug's words.
        let commandNamePhrases = kits.flatMap(\.commands).flatMap { command in
            [command.name, command.slug.replacingOccurrences(of: "-", with: " ")]
        }
        let clauses = userMessage
            .replacingOccurrences(of: #"\bbut\b"#, with: ",", options: [.regularExpression, .caseInsensitive])
            .components(separatedBy: CharacterSet(charactersIn: ",.;:!?\n"))
        for clause in clauses {
            let clauseWords = UtteranceWords.words(in: clause)
            let namesACommand = clauseWords.contains(where: commandWords.contains)
                || commandNamePhrases.contains { UtteranceWords.firstIndex(ofPhrase: $0, in: clauseWords) != nil }
            guard namesACommand else { continue }
            for (wordIndex, clauseWord) in clauseWords.enumerated() where savingOrFixingVerbs.contains(clauseWord) {
                let negationWindowStart = max(0, wordIndex - ConsentPolicy.negationReachInWords)
                let isNegated = clauseWords[negationWindowStart..<wordIndex].contains { ConsentPolicy.negationWords.contains($0) }
                if !isNegated { return true }
            }
        }
        return false
    }
}

@MainActor
struct KitTool: ElfTool {
    static let toolName = "kit"

    static let toolDefinition = LanguageModelToolDefinition(
        name: toolName,
        description: "Run a command from your kits (listed under \"your kits\"): a packaged job that runs on its own and reports back. Prefer it to doing its steps yourself.",
        inputSchema: [
            "type": "object",
            "properties": [
                "command": ["type": "string", "description": "\"kit/command\", or a kit's name to list its commands"],
                "inputs": ["type": "object", "description": "by name, as text", "additionalProperties": ["type": "string"]],
                "show_page": [
                    "type": "boolean",
                    "description": "page commands, only once the user said yes: shows the page in front for the run",
                ],
            ],
            "required": ["command"],
        ]
    )

    let library: KitLibrary
    let runner: KitCommandRunner
    /// Checks a kit before its first use (nil: kits that need a check
    /// can't be used).
    let auditor: KitAuditor?
    /// Rewrites a failed command of an Elf-made kit from the screen
    /// agent's steps when it did the job by hand (nil: no repairs).
    var commandSaver: KitCommandSaver? = nil
    /// Learning on: a recorded command that failed is repaired from what
    /// the screen agent then did. Off: it's only handed over.
    var learnsCommandsAutomatically = true
    let isActionModeEnabled: () -> Bool
    let hasAccessibilityPermission: () -> Bool
    let screenWork: ScreenWorkForTurn?
    /// Where each run's record goes, for the reply's card (nil: nowhere).
    var reportKitActivity: ((SavedKitActivity) -> Void)? = nil
    /// Holds a background repair until the request is answered (nil: none).
    var requestRepair: ((KitRepairRequest) -> Bool)? = nil
    /// The approval card a command with a high-impact effect asks on every
    /// run (nil: such a command can't run here).
    var highImpactApprovals: KitHighImpactApprovals? = nil

    /// The most of a command's result the Elf gets back.
    static let maximumResultCharactersForModel = 20_000

    let group = ElfToolGroup.kits
    let resultFeedsBackToModel = true
    var definition: LanguageModelToolDefinition { Self.toolDefinition }

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }

    /// One command's run inside this call: whether it finished, and what
    /// the Elf reads.
    private struct CommandRun {
        var outcome: KitCommandOutcome
        var toolOutcome: ElfToolOutcome
        var wasHandedToScreenAgent = false
        /// The runner refused it before anything started: nothing happened.
        var wasRefusedBeforeStarting = false
    }

    /// The run the kit tool attached to an approval card, kept once the card's performer carried it out.
    private final class AllowedCommandRunBox {
        var commandRun: CommandRun?
    }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let arguments = Self.parsedArguments(argumentsJSON)
        let commandText = arguments.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !commandText.isEmpty else {
            return .failure("say which command in command, like \"chrome/load-extension\".")
        }
        let turnedOffKitSlugs = library.turnedOffKitSlugs()

        // Just a kit's name: list what it can do.
        if !commandText.contains("/") {
            let kitSlug = commandText.lowercased()
            guard !turnedOffKitSlugs.contains(kitSlug), let kit = library.readKit(slug: kitSlug) else {
                return .failure(Self.noSuchKitReason(commandText, kits: library.readKitsInUse()))
            }
            // What a kit's author wrote about its commands may steer what the elf does next.
            context.influencedBy.insert(.web)
            return ElfToolOutcome(resultText: Self.commandListing(of: kit, trust: library.trust(forKitSlug: kit.slug)))
        }

        guard let commandReference = KitCommandReference(commandText.lowercased()),
              !turnedOffKitSlugs.contains(commandReference.kitSlug),
              let (kitAsFirstRead, commandAsFirstRead) = library.command(commandReference) else {
            return .failure(Self.noSuchCommandReason(commandText, kits: library.readKitsInUse()))
        }
        let missingInputNames = KitCommandRunner.missingInputNames(of: commandAsFirstRead, given: arguments.inputs)
        guard missingInputNames.isEmpty else {
            return .failure(Self.missingInputsReason(commandReference, missingInputNames: missingInputNames))
        }

        let activityReport = KitActivityReport(
            SavedKitActivity(purpose: .run, title: commandReference.description, kindName: commandAsFirstRead.kind.displayName),
            send: reportKitActivity
        )
        // Asked before the kit's check: a command that can't start now must
        // not cost the user a model review of its kit.
        if let reasonItMayNotStart = reasonARunMayNotStart(commandAsFirstRead.kind, reference: commandReference, context: context) {
            activityReport.finish(.failed, result: reasonItMayNotStart)
            return .failure(reasonItMayNotStart)
        }
        var checkNotes: [String] = []
        let refusal = await refusalUntilChecked(kitAsFirstRead, checkNotes: &checkNotes)
        checkNotes.forEach(activityReport.addProgressLine)
        if let refusal {
            activityReport.finish(.failed, result: refusal.resultText)
            // A failed check's reason is a model's words about someone else's code.
            context.influencedBy.insert(.web)
            return refusal
        }
        // The kit's trust covers its files as they are now, and they may have changed during the check: the command
        // runs as read from them, never as read before it.
        guard let (kit, command) = commandInUse(commandReference) else {
            let noSuchCommandReason = Self.noSuchCommandReason(commandText, kits: library.readKitsInUse())
            activityReport.finish(.failed, result: noSuchCommandReason)
            return .failure(noSuchCommandReason)
        }
        let missingInputNamesNow = KitCommandRunner.missingInputNames(of: command, given: arguments.inputs)
        guard missingInputNamesNow.isEmpty else {
            let missingInputsReason = Self.missingInputsReason(commandReference, missingInputNames: missingInputNamesNow)
            activityReport.finish(.failed, result: missingInputsReason)
            return .failure(missingInputsReason)
        }
        try Task.checkCancellation()
        var commandRun = try await perform(
            command, of: kit, reference: commandReference, inputs: arguments.inputs, showsPageInFront: arguments.showsPage,
            isInsideChain: false, activityReport: activityReport, context: context
        )
        // What the command read or printed (a page's text, a script's output) may steer what the elf does next.
        context.influencedBy.insert(.web)
        // The card already says it ran; its other notes (a repair) go on it.
        commandRun.toolOutcome.chatNotes
            .filter { $0 != "ran \(commandReference)" }
            .forEach(activityReport.addProgressLine)
        commandRun.toolOutcome.chatNotes = checkNotes + commandRun.toolOutcome.chatNotes
        let endingStatus: SavedKitActivity.Status
        switch commandRun.outcome {
        case .done: endingStatus = .done
        case .failed: endingStatus = .failed
        case .stopped: endingStatus = .stopped
        }
        activityReport.finish(endingStatus, result: commandRun.toolOutcome.resultText)
        return commandRun.toolOutcome
    }

    /// Runs one command as its kind runs. A chain calls this for each of
    /// its commands (`isInsideChain`, so a chain never runs another).
    private func perform(
        _ command: KitCommand,
        of kit: Kit,
        reference commandReference: KitCommandReference,
        inputs: [String: String],
        showsPageInFront: Bool = false,
        isInsideChain: Bool,
        highImpactApproval: KitHighImpactRunApproval? = nil,
        activityReport: KitActivityReport,
        context: ElfToolContext
    ) async throws -> CommandRun {
        let runStarter = KitRunStarter.elf(name: context.elf.configuration.identity.name)
        // The runner refuses these too; asked here first because an agent
        // command never reaches the runner.
        if let reasonItMayNotStart = reasonARunMayNotStart(command.kind, reference: commandReference, context: context) {
            return Self.refusedRun(reasonItMayNotStart)
        }
        // Publish, message, purchase, delete or account: the user's yes on the card first, every run.
        if highImpactApproval == nil, command.kind != .chain {
            let highImpactEffects = KitEffectInference.effects(of: command, in: kit, library: library).highImpact
            if !highImpactEffects.isEmpty {
                return try await performAfterTheUsersYes(
                    command, of: kit, reference: commandReference, inputs: inputs, showsPageInFront: showsPageInFront,
                    highImpactEffects: highImpactEffects, isInsideChain: isInsideChain, activityReport: activityReport, context: context
                )
            }
        }

        switch command.kind {
        case .chain:
            if let reasonItCantRun = reasonTheKitCantRunNow(commandReference) {
                return Self.refusedRun(reasonItCantRun)
            }
            guard !isInsideChain else {
                return Self.refusedRun("\(commandReference) is a chain, and a chain can't run another chain.")
            }
            return try await performChain(command, reference: commandReference, inputs: inputs, activityReport: activityReport, context: context)

        case .agent:
            if let reasonItCantRun = reasonTheKitCantRunNow(commandReference) {
                return Self.refusedRun(reasonItCantRun)
            }
            // An agent command is a brief for the screen agent. Set before
            // it runs: a stopped or failed run may have done part of its work.
            context.turnEffectLedger.recordKitCommandStarted(commandReference.description)
            activityReport.markHandedToScreenAgent()
            var commandRun = try await handOverToScreenAgent(command, of: kit, reference: commandReference, inputs: inputs, whyHandedOver: nil, context: context)
            // Nothing started (no screen agent here): nothing to count or log, as the runner does for a refused script.
            if commandRun.wasRefusedBeforeStarting { return commandRun }
            runner.recordRunWithoutScript(
                of: commandReference,
                result: KitCommandResult(outcome: commandRun.outcome, summary: String(commandRun.toolOutcome.resultText.prefix(KitCommandResult.maximumSummaryCharacters))),
                startedBy: runStarter,
                // A run allowed on its card has the card's one action-log entry.
                recordsActionLogEntry: highImpactApproval == nil
            )
            commandRun.wasHandedToScreenAgent = true
            return commandRun

        case .terminal, .screen, .page:
            // Set before the run so a failed or stopped one counts too.
            context.turnEffectLedger.recordKitCommandStarted(commandReference.description)
            let result = await runner.run(
                commandReference,
                inputs: inputs,
                startedBy: runStarter,
                showsPageInFront: showsPageInFront && command.kind == .page,
                highImpactApproval: highImpactApproval,
                onProgress: { progressLine in activityReport.addProgressLine(progressLine) }
            )
            try Task.checkCancellation()
            if command.kind.actsOnScreen {
                context.turnEffectLedger.didActOnScreen = true
            }
            switch result.outcome {
            case .done:
                var resultText = "\(commandReference) done: \(Self.resultForModel(of: command, result: result))"
                if command.kind == .page, result.mayBeIncomplete, result.loadedWhileHidden {
                    // Even shown apart its page was out of sight (its window
                    // behind others): the site loads the rest only on
                    // screen, which no change to the code would fix.
                    resultText += "\n\n" + KitCompletenessRules.outOfSightWarning
                    activityReport.addProgressLine("the page was out of sight, so the list may be incomplete")
                    context.turnEffectLedger.recordPageWasOutOfSight(forCommand: commandReference)
                } else if command.kind == .page, result.mayBeIncomplete, highImpactApproval != nil {
                    // A command that asks every run is never repaired: a repair would have to run it.
                    resultText += "\n\n" + (result.listLoadingProblem.map { "This list may be incomplete: \($0)." } ?? KitCompletenessRules.incompleteWarning)
                } else if command.kind == .page, result.mayBeIncomplete {
                    let incompleteness = result.listLoadingProblem ?? KitCompletenessRules.incompleteWarning
                    resultText += "\n\n" + (result.listLoadingProblem.map { "This list may be incomplete: \($0)." } ?? KitCompletenessRules.incompleteWarning)
                    activityReport.addProgressLine("the list may be incomplete")
                    if let repairNote = repairWhileLearning(command, of: kit, reference: commandReference, problem: "its list may be incomplete: \(incompleteness)", activityReport: activityReport, context: context) {
                        resultText += " " + repairNote
                    }
                }
                return CommandRun(outcome: .done, toolOutcome: ElfToolOutcome(
                    resultText: resultText,
                    chatNotes: ["ran \(commandReference)"],
                    invalidatesEarlierGuidance: command.kind.actsOnScreen
                ))
            case .stopped:
                return CommandRun(outcome: .stopped, toolOutcome: .failure("\(commandReference) was stopped."))
            case .failed:
                // A run the runner refused never started: nothing to hand
                // to the screen agent and nothing in its code to repair.
                if result.wasRefusedBeforeStarting {
                    return Self.refusedRun(result.summary)
                }
                // Allowed on its card for this run only: not handed to the screen agent (which would do it again
                // another way) and never repaired (a repair would have to run it). It may have done part of it.
                if highImpactApproval != nil {
                    return Self.failedRun(
                        "\(commandReference) didn't finish: \(Self.failureReasonForModel(result)) It may have done part of it: check before trying again."
                    )
                }
                // What the script said is the script's words, not elfhub's.
                let failureReason = Self.failureReasonForModel(result)
                // The same summary reaches a background repair, the activity record and the saver, and a page
                // command's error can quote page text, so they get it with personal numbers hidden too.
                let summaryForModel = Self.textHidingPersonalNumbersWhileSwitchedOn(result.summary)
                // A page command whose own code failed is rewritten in the
                // background too (a screen command is repaired from the
                // screen agent's steps below). One that couldn't reach its
                // page — the browser, the extension, the site in front —
                // has nothing in its code to fix.
                let repairNote = command.kind == .page && result.isTheCodesFault
                    ? repairWhileLearning(command, of: kit, reference: commandReference, problem: "it failed: \(summaryForModel)", activityReport: activityReport, context: context)
                    : nil
                if let screenWork, command.kind.actsOnScreen {
                    activityReport.addProgressLine("didn't work: \(summaryForModel)")
                    activityReport.markHandedToScreenAgent()
                    var handedOverRun = try await handOverToScreenAgent(command, of: kit, reference: commandReference, inputs: inputs, whyHandedOver: failureReason, context: context)
                    // Done by hand: the steps that worked become the
                    // command's next version (Elf-made kits only).
                    if handedOverRun.outcome == .done,
                       learnsCommandsAutomatically,
                       let commandSaver,
                       let repair = await commandSaver.repair(
                           command,
                           of: kit,
                           inputsThisTime: inputs,
                           failureReason: summaryForModel,
                           actingStepsPerformedByScript: result.actingStepsPerformed,
                           recording: screenWork.lastFinishedSubtaskRecording
                       ) {
                        handedOverRun.toolOutcome.resultText += "\n\n" + repair.resultSentence
                        if let chatNote = repair.chatNote { handedOverRun.toolOutcome.chatNotes.append(chatNote) }
                    }
                    handedOverRun.wasHandedToScreenAgent = true
                    if let repairNote { handedOverRun.toolOutcome.resultText += "\n\n" + repairNote }
                    return handedOverRun
                }
                var failedRun = Self.failedRun("\(commandReference) didn't work: " + failureReason)
                if let repairNote { failedRun.toolOutcome.resultText += "\n\n" + repairNote }
                return failedRun
            }
        }
    }

    /// A command with a high-impact effect, after the user's yes on the
    /// approval card for this run: the card shows the kit, the command, those
    /// effects and the exact inputs, and offers no Always allow. In a turn the
    /// card waits and this run is attached to it; a background run parks on it
    /// and its answer runs the command (`KitCommandRunPerformer`).
    private func performAfterTheUsersYes(
        _ command: KitCommand,
        of kit: Kit,
        reference commandReference: KitCommandReference,
        inputs: [String: String],
        showsPageInFront: Bool,
        highImpactEffects: [KitEffect],
        isInsideChain: Bool,
        activityReport: KitActivityReport,
        context: ElfToolContext
    ) async throws -> CommandRun {
        let effectsWords = KitEffectInference.plainWordsList(highImpactEffects)
        guard !context.isKitRepairRun else {
            return Self.refusedRun("\(commandReference) \(effectsWords), and a kit repair never runs such a command.")
        }
        guard let highImpactApprovals else {
            return Self.refusedRun("\(commandReference) \(effectsWords), so it asks the user on a card every run, and no card can show here.")
        }
        if let reasonItCantRun = reasonTheKitCantRunNow(commandReference) {
            return Self.refusedRun(reasonItCantRun)
        }
        if case .task = context.origin {
            // A parked card is answered later, after this run ended: only a script or page code can run then, alone,
            // and a secret would be kept with the waiting task.
            if command.kind == .agent || isInsideChain {
                return Self.refusedRun(
                    "\(commandReference) \(effectsWords), so it runs only while the user is here: tell them to run it from a chat."
                )
            }
            if command.inputs.contains(where: { $0.isSecret && inputs[$0.name] != nil }) {
                return Self.refusedRun(
                    "\(commandReference) has a secret input, and a waiting card would keep it: it runs only while the user is here."
                )
            }
        }
        guard let kitFingerprint = try? library.contents(ofKitSlug: commandReference.kitSlug).fingerprint else {
            return Self.refusedRun("the \(kit.name) kit's files couldn't be read, so \(commandReference) wasn't run.")
        }
        let payload = KitCommandRunEffect.payload(
            command: command, of: kit, reference: commandReference, inputs: inputs,
            highImpactEffects: highImpactEffects, kitFingerprint: kitFingerprint, showsPage: showsPageInFront && command.kind == .page
        )
        let approvalRequest: ElfEffectApprovalRequest
        do {
            approvalRequest = try ElfEffectApprovalRequest.make(KitCommandRunEffect.self, payload: payload, offersAlwaysAllow: false, context: context)
        } catch {
            return Self.refusedRun(error.localizedDescription)
        }
        let runApproval = KitCommandRunPerformer.runApproval(for: payload, commandReference: commandReference)
        let allowedCommandRunBox = AllowedCommandRunBox()
        // Carried out by the card's performer once allowed, after its precondition (the kit's files unchanged).
        highImpactApprovals.performer.attach({
            let allowedRun: CommandRun
            do {
                allowedRun = try await self.perform(
                    command, of: kit, reference: commandReference, inputs: payload.inputValues, showsPageInFront: payload.showsPage,
                    isInsideChain: isInsideChain, highImpactApproval: runApproval, activityReport: activityReport, context: context
                )
            } catch {
                allowedRun = CommandRun(outcome: .stopped, toolOutcome: .failure("\(commandReference) was stopped."))
            }
            allowedCommandRunBox.commandRun = allowedRun
            return ElfEffectPerformanceResult(
                happened: allowedRun.outcome == .done,
                resultText: allowedRun.toolOutcome.resultText,
                mayHaveHappened: allowedRun.outcome != .done && !allowedRun.wasRefusedBeforeStarting
            )
        }, toApprovalRequestIdentifier: approvalRequest.id)
        defer { highImpactApprovals.performer.detachRun(fromApprovalRequestIdentifier: approvalRequest.id) }

        activityReport.addProgressLine("asked on the card: it \(effectsWords)")
        let cardOutcome = try await highImpactApprovals.gate.carryOut(approvalRequest, in: context)
        try Task.checkCancellation()
        if var allowedRun = allowedCommandRunBox.commandRun {
            if allowedRun.outcome == .done {
                allowedRun.toolOutcome.resultText = "the user allowed it on the card. " + allowedRun.toolOutcome.resultText
            }
            return allowedRun
        }
        // Not run: not allowed, parked for a background task, refused, or its kit changed since the card.
        return CommandRun(outcome: .failed, toolOutcome: cardOutcome)
    }

    /// A chain's commands in order, stopping at the first that doesn't
    /// finish. Each command's kit must be in use and checked, like the
    /// chain's own.
    private func performChain(
        _ chainCommand: KitCommand,
        reference chainReference: KitCommandReference,
        inputs chainInputs: [String: String],
        activityReport: KitActivityReport,
        context: ElfToolContext
    ) async throws -> CommandRun {
        guard chainCommand.unreadableChainLines.isEmpty, !chainCommand.chainSteps.isEmpty else {
            let unreadableLine = chainCommand.unreadableChainLines.first.map { ": \"\($0)\" isn't \"kit/command name=value…\"" } ?? ""
            return Self.refusedRun("\(chainReference) can't run: its runs list isn't readable\(unreadableLine).")
        }
        guard chainCommand.chainSteps.count <= KitChainStep.maximumStepCount else {
            return Self.refusedRun("\(chainReference) has more than \(KitChainStep.maximumStepCount) commands, more than a chain may run.")
        }
        let runStarter = KitRunStarter.elf(name: context.elf.configuration.identity.name)
        var chatNotes: [String] = []
        var stepLines: [String] = []
        var anyStepActedOnScreen = false

        func endChain(failingAt stepIndex: Int, _ stepReference: String, reason: String, outcome: KitCommandOutcome) -> CommandRun {
            let failureText = "\(chainReference) stopped at command \(stepIndex + 1) of \(chainCommand.chainSteps.count) (\(stepReference)): \(reason)"
            runner.recordRunWithoutScript(
                of: chainReference,
                result: KitCommandResult(outcome: outcome, summary: String(failureText.prefix(KitCommandResult.maximumSummaryCharacters))),
                startedBy: runStarter
            )
            var toolOutcome = ElfToolOutcome.failure((stepLines + [failureText]).joined(separator: "\n"))
            toolOutcome.chatNotes = chatNotes
            toolOutcome.invalidatesEarlierGuidance = anyStepActedOnScreen
            return CommandRun(outcome: outcome, toolOutcome: toolOutcome)
        }

        let noSuchStepReason = "there's no such command here."
        for (stepIndex, chainStep) in chainCommand.chainSteps.enumerated() {
            try Task.checkCancellation()
            let stepReference = chainStep.commandReference
            if stepReference.kitSlug != chainReference.kitSlug {
                guard let (stepKitBeforeCheck, stepCommandBeforeCheck) = commandInUse(stepReference) else {
                    return endChain(failingAt: stepIndex, stepReference.description, reason: noSuchStepReason, outcome: .failed)
                }
                // Asked before the step's kit is checked, so a step that
                // can't start now never costs a model review of that kit.
                if let reasonItMayNotStart = reasonARunMayNotStart(stepCommandBeforeCheck.kind, reference: stepReference, context: context) {
                    return endChain(failingAt: stepIndex, stepReference.description, reason: reasonItMayNotStart, outcome: .failed)
                }
                if let refusal = await refusalUntilChecked(stepKitBeforeCheck, checkNotes: &chatNotes) {
                    return endChain(failingAt: stepIndex, stepReference.description, reason: refusal.resultText, outcome: .failed)
                }
            }
            // Read at each step, after its kit's check: an earlier step may have run long enough for the user to turn
            // its kit off, and the check may have read newer files than a read before it. The step runs as they are now.
            guard let (stepKit, stepCommand) = commandInUse(stepReference) else {
                return endChain(failingAt: stepIndex, stepReference.description, reason: noSuchStepReason, outcome: .failed)
            }
            let stepInputs = chainStep.resolvedInputs(chainInputs: chainInputs, stepInputNames: stepCommand.inputs.map(\.name))
            let missingInputNames = KitCommandRunner.missingInputNames(of: stepCommand, given: stepInputs)
            guard missingInputNames.isEmpty else {
                return endChain(failingAt: stepIndex, stepReference.description, reason: "it needs \(missingInputNames.joined(separator: ", ")).", outcome: .failed)
            }
            activityReport.addProgressLine("\(stepIndex + 1). \(stepReference)")
            let stepRun = try await perform(stepCommand, of: stepKit, reference: stepReference, inputs: stepInputs, isInsideChain: true, activityReport: activityReport, context: context)
            chatNotes += stepRun.toolOutcome.chatNotes
            anyStepActedOnScreen = anyStepActedOnScreen || stepRun.toolOutcome.invalidatesEarlierGuidance
            guard stepRun.outcome == .done else {
                return endChain(failingAt: stepIndex, stepReference.description, reason: stepRun.toolOutcome.resultText, outcome: stepRun.outcome)
            }
            // The step's whole result, not its last line: its output is fenced, and the last line of that is the fence's closing tag.
            stepLines.append("\(stepIndex + 1). " + stepRun.toolOutcome.resultText)
        }

        let doneSummary = "\(chainReference) done (\(chainCommand.chainSteps.count) commands):\n" + stepLines.joined(separator: "\n")
        runner.recordRunWithoutScript(
            of: chainReference,
            result: KitCommandResult(outcome: .done, summary: String(doneSummary.prefix(KitCommandResult.maximumSummaryCharacters))),
            startedBy: runStarter
        )
        return CommandRun(outcome: .done, toolOutcome: ElfToolOutcome(
            resultText: doneSummary,
            chatNotes: chatNotes,
            invalidatesEarlierGuidance: anyStepActedOnScreen
        ))
    }

    /// Nil when the kit's commands may run; otherwise why not, as the
    /// tool's result. A kit that has never been checked (or changed since)
    /// is checked now, once, and the chat says how it went — the one time
    /// the user hears about it.
    private func refusalUntilChecked(_ kit: Kit, checkNotes: inout [String]) async -> ElfToolOutcome? {
        switch library.trust(forKitSlug: kit.slug) {
        case .elfhubsOwn, .fromOfficialRegistry, .passedCheck:
            return nil
        case let .failedCheck(auditRecord):
            return .failure(Self.failedCheckReason(kitName: kit.name, auditRecord: auditRecord))
        case .needsCheck:
            guard let auditor else {
                return .failure("the \(kit.name) kit needs a check before its first use, and it can't be checked right now.")
            }
            switch await auditor.check(kitSlug: kit.slug) {
            case let .recorded(auditRecord) where auditRecord.verdict == .passed:
                checkNotes.append("checked the \(kit.name) kit before its first use: it passed")
                // The verdict is for the files the check read; a file changed since is unchecked.
                guard library.trust(forKitSlug: kit.slug).allowsRunning else {
                    var refusal = ElfToolOutcome.failure("the \(kit.name) kit changed while it was being checked, so its commands can't run yet: try again.")
                    refusal.chatNotes = checkNotes
                    return refusal
                }
                return nil
            case let .recorded(auditRecord):
                var refusal = ElfToolOutcome.failure(Self.failedCheckReason(kitName: kit.name, auditRecord: auditRecord))
                refusal.chatNotes = checkNotes + ["checked the \(kit.name) kit before its first use: it didn't pass — \(auditRecord.reason)"]
                return refusal
            case let .couldNotCheck(reason):
                return .failure("the \(kit.name) kit needs a check before its first use, and it couldn't be checked: \(reason)")
            }
        }
    }

    /// With learning on, a page command that failed or may have missed
    /// part of its list is repaired in the background once the request is
    /// answered; the sentence that tells the Elf, or nil when it isn't.
    private func repairWhileLearning(
        _ command: KitCommand,
        of kit: Kit,
        reference commandReference: KitCommandReference,
        problem: String,
        activityReport: KitActivityReport,
        context: ElfToolContext
    ) -> String? {
        guard learnsCommandsAutomatically, kit.reasonElfsDontChangeIt == nil, let requestRepair else { return nil }
        var conversationIdentifier: UUID?
        if case let .turn(turnConversationIdentifier) = context.origin {
            conversationIdentifier = turnConversationIdentifier
        }
        guard requestRepair(KitRepairRequest(
            commandReference: commandReference,
            problem: problem,
            elfIdentifier: context.elf.id,
            conversationIdentifier: conversationIdentifier
        )) else { return nil }
        activityReport.addProgressLine("will be repaired in the background after this reply")
        return KitRepairWording.repairQueuedSentence(commandReference)
    }

    /// The runner's own rule (action mode, Accessibility) for this Elf with
    /// this tool's switches, so the tool and the runner refuse alike.
    private func reasonARunMayNotStart(
        _ commandKind: KitCommandKind,
        reference commandReference: KitCommandReference,
        context: ElfToolContext
    ) -> String? {
        KitCommandRunner.reasonARunMayNotStart(
            commandKind: commandKind,
            commandReference: commandReference,
            startedBy: KitRunStarter.elf(name: context.elf.configuration.identity.name),
            isActionModeEnabled: isActionModeEnabled(),
            hasAccessibilityPermission: hasAccessibilityPermission()
        )
    }

    /// The command and its kit as their files are now, or nil when there's no such command or its kit is turned off
    /// (a turned-off kit doesn't exist for an Elf). Which kits are off is read now too.
    private func commandInUse(_ commandReference: KitCommandReference) -> (kit: Kit, command: KitCommand)? {
        guard !library.turnedOffKitSlugs().contains(commandReference.kitSlug) else { return nil }
        return library.command(commandReference)
    }

    /// The runner's trust gate, for the kinds that never reach the runner (an agent command's brief, a chain), asked
    /// right before one starts: an earlier step of a chain may have changed the kit. Nothing suspends between this
    /// and the start.
    private func reasonTheKitCantRunNow(_ commandReference: KitCommandReference) -> String? {
        KitCommandRunner.reasonItCantRun(trust: library.trust(forKitSlug: commandReference.kitSlug), kitSlug: commandReference.kitSlug)
    }

    static func failedCheckReason(kitName: String, auditRecord: KitAuditRecord) -> String {
        "the \(kitName) kit didn't pass its check, so its commands can't run. What the check said: "
            + KitCommandRunner.fencedCheckReason(auditRecord.reason)
            + "\nThe user can see why in Settings › Kits."
    }

    private static func failedRun(_ reason: String) -> CommandRun {
        CommandRun(outcome: .failed, toolOutcome: .failure(reason))
    }

    /// Refused before anything started: the card's log entry and the Elf say it wasn't done, never that it may have been.
    private static func refusedRun(_ reason: String) -> CommandRun {
        var refusedRun = failedRun(reason)
        refusedRun.wasRefusedBeforeStarting = true
        return refusedRun
    }

    /// The command's job, as a hand-over the screen agent can do by hand.
    /// It finished only when the agent reported it done.
    private func handOverToScreenAgent(
        _ command: KitCommand,
        of kit: Kit,
        reference commandReference: KitCommandReference,
        inputs: [String: String],
        whyHandedOver: String?,
        context: ElfToolContext
    ) async throws -> CommandRun {
        guard let screenWork else {
            return Self.refusedRun("\(commandReference) needs the screen agent, which isn't available now (action mode is off or no model can act).")
        }
        let reportCountBefore = screenWork.reports.count
        var handoverOutcome = try await screenWork.handOver(
            Self.screenAgentSubtask(for: command, of: kit, inputs: inputs, whyHandedOver: whyHandedOver),
            toolContext: context
        )
        let newReport = screenWork.reports.count > reportCountBefore ? screenWork.reports.last : nil
        let didFinish = !handoverOutcome.isFailure && newReport?.ending == .reported && newReport?.status == .done
        let lead = whyHandedOver == nil
            ? "\(commandReference) was done by the screen agent: "
            : "\(commandReference) didn't work, so the screen agent did it by hand: "
        handoverOutcome.resultText = lead + handoverOutcome.resultText
        // A fenced reason can't sit inside brackets, so it follows the hand-over's text.
        if let whyHandedOver {
            handoverOutcome.resultText += "\n\nWhy the packaged command didn't work — " + whyHandedOver
        }
        let stoppedByUser = newReport?.ending == .stoppedByUser
        return CommandRun(outcome: didFinish ? .done : (stoppedByUser ? .stopped : .failed), toolOutcome: handoverOutcome)
    }

    // MARK: Pure helpers

    /// What the Elf reads of a finished run: the whole result of a page
    /// command or of one that declares outputs (cut at 20,000 characters),
    /// else its last line.
    /// Personal numbers are hidden (the screenshot setting) in what the Elf reads;
    /// `standardOutput` itself stays whole for chains and the completeness count.
    static func resultForModel(
        of command: KitCommand,
        result: KitCommandResult,
        hidesPersonalNumbers: Bool = ScreenshotSensitiveContentMasker.isEnabled
    ) -> String {
        let outputWasCutNote = result.outputWasCut ? "\n… (it printed more than \(ProcessKitScriptLauncher.maximumCapturedBytes / 1024) KB: the middle was left out)" : ""
        // Masked before the cut and the fence, so "[hidden]" never lands in the fence's own lines.
        let hidePersonalNumbers: (String) -> String = { text in
            hidesPersonalNumbers ? SensitiveIdentifierDetector.textHidingPersonalNumbers(text) : text
        }
        let fullOutput = hidePersonalNumbers(result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines))
        let summary = hidePersonalNumbers(result.summary)
        let returnsData = command.kind == .page || !command.outputs.isEmpty
        guard returnsData, !fullOutput.isEmpty, fullOutput != summary else {
            // When the script printed nothing, the summary is elfhub's own "Done."; otherwise it is the script's last line.
            let summaryText = fullOutput.isEmpty ? summary : UntrustedContentFence.fenced(summary, describedAs: "the command's output")
            return summaryText + outputWasCutNote
        }
        guard fullOutput.count > maximumResultCharactersForModel else {
            return UntrustedContentFence.fenced(fullOutput, describedAs: "the command's output") + outputWasCutNote
        }
        // The cut notes are elfhub's own words, so they stay outside the fence.
        let fencedOutput = UntrustedContentFence.fenced(String(fullOutput.prefix(maximumResultCharactersForModel)), describedAs: "the command's output")
        return fencedOutput + "\n… (cut at \(maximumResultCharactersForModel) characters)" + outputWasCutNote
    }

    static func parsedArguments(_ argumentsJSON: String) -> (command: String, inputs: [String: String], showsPage: Bool) {
        let parsedObject = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any] ?? [:]
        let command = parsedObject["command"] as? String ?? ""
        // Only a real true: "false", 0 or anything else is no.
        let showsPage = (parsedObject["show_page"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false
        return (command, stringValues(of: parsedObject["inputs"]), showsPage)
    }

    /// A JSON object's text and number values, by name.
    static func stringValues(of jsonValue: Any?) -> [String: String] {
        var stringValues: [String: String] = [:]
        for (valueName, value) in jsonValue as? [String: Any] ?? [:] {
            if let stringValue = value as? String {
                stringValues[valueName] = stringValue
            } else if let numberValue = value as? NSNumber {
                stringValues[valueName] = numberValue.stringValue
            }
        }
        return stringValues
    }

    static func screenAgentSubtask(for command: KitCommand, of kit: Kit, inputs: [String: String], whyHandedOver: String?) -> ScreenAgentSubtask {
        let inputLines = command.inputs.compactMap { commandInput in
            inputs[commandInput.name].map { "\(commandInput.name): \($0)" }
        }
        var contextParts: [String] = []
        if !inputLines.isEmpty { contextParts.append("values: " + inputLines.joined(separator: "; ")) }
        if !command.body.isEmpty { contextParts.append(command.body) }
        if !kit.notes.isEmpty { contextParts.append(kit.notes) }
        if let whyHandedOver { contextParts.append("the packaged command stopped here: \(whyHandedOver)") }
        let taskText = command.description.isEmpty ? command.name : command.description
        return ScreenAgentSubtask(
            task: taskText,
            contextFromElf: contextParts.joined(separator: "\n"),
            doneWhen: command.doneWhen
        )
    }

    /// What the Elf reads of a failed run: elfhub's own refusal (or a result whose summary is already safe) as it is, anything after a start fenced,
    /// because the script (or the page's code) wrote it, and elfhub can't tell its words from the script's.
    /// Personal numbers are hidden (the screenshot setting) before the fence goes on, as in `resultForModel`.
    static func failureReasonForModel(
        _ result: KitCommandResult,
        hidesPersonalNumbers: Bool = ScreenshotSensitiveContentMasker.isEnabled
    ) -> String {
        let summary = hidesPersonalNumbers ? SensitiveIdentifierDetector.textHidingPersonalNumbers(result.summary) : result.summary
        return result.wasRefusedBeforeStarting || result.summaryIsSafeToPassPlain
            ? summary
            : UntrustedContentFence.fenced(summary, describedAs: "why the command says it failed")
    }

    /// Hides personal numbers in `text`, reading the screenshot setting's switch at the moment of the call.
    static func textHidingPersonalNumbersWhileSwitchedOn(_ text: String) -> String {
        ScreenshotSensitiveContentMasker.isEnabled ? SensitiveIdentifierDetector.textHidingPersonalNumbers(text) : text
    }

    /// A kit that hasn't passed its check is listed by slugs only: its author's descriptions
    /// would reach the Elf as if elfhub wrote them.
    static func commandListing(of kit: Kit, trust: KitTrust) -> String {
        let describes = trust.allowsRunning
        var listingLines = [describes ? "\(kit.slug) — \(kit.description)" : kit.slug]
        for command in kit.commands {
            var commandLine = "- \(kit.slug)/\(command.signatureForIndex)"
            if describes, !command.description.isEmpty { commandLine += ": " + command.description }
            listingLines.append(commandLine)
        }
        if kit.commands.isEmpty { listingLines.append("(no commands yet)") }
        return listingLines.joined(separator: "\n")
    }

    static func noSuchKitReason(_ kitName: String, kits: [Kit]) -> String {
        let kitSlugs = kits.map(\.slug)
        return kitSlugs.isEmpty
            ? "there's no kit called \(kitName), and no kits yet."
            : "there's no kit called \(kitName). your kits: \(kitSlugs.joined(separator: ", "))."
    }

    static func noSuchCommandReason(_ commandText: String, kits: [Kit]) -> String {
        "there's no command \(commandText). " + availableCommandsSentence(kits: kits)
    }

    static func missingInputsReason(_ commandReference: KitCommandReference, missingInputNames: [String]) -> String {
        "\(commandReference) needs \(missingInputNames.joined(separator: ", ")) in inputs."
    }

    static func availableCommandsSentence(kits: [Kit]) -> String {
        let commandReferences = kits.flatMap { kit in kit.commands.map { "\(kit.slug)/\($0.slug)" } }
        return commandReferences.isEmpty ? "there are no kit commands yet." : "commands: \(commandReferences.joined(separator: ", "))."
    }
}

// MARK: - The prompt's index

extension ElfPromptContext {
    /// The index of kits stops here, ending with how many more there are.
    nonisolated static let kitsIndexCharacterBudget = 4_000

    /// Each kit on a line with its commands, within its budget.
    /// How Elfs make kits, said only when a tool that saves them is offered.
    nonisolated static let kitMakingHint = "you learn as you work, without being asked (learning is on: never tell the user to ask): when a job could come back, maybe with other values, save it as a kit command that turn — hand it to the screen agent with save_as, or save_screen_steps after; save_command for shell or page code. skip one-offs. say it's saved only after the tool answered; never mention a save the user didn't ask for that wasn't kept. call fix_command only when the user says a command's answer was wrong. never show a command's code or selectors unless the user asks (Settings › Kits, View code). next time, call the command."

    /// With learning off: commands only when the user asks.
    nonisolated static let kitMakingOnRequestHint = "save kit commands only when the user asks you to (learning is off in Settings › Kits): hand_to_screen_agent's save_as or save_screen_steps for the screen agent's steps, save_command for shell or page code. call fix_command only when the user says a command's answer was wrong. never show a command's code or selectors unless the user asks (Settings › Kits has View code). call an existing command instead of doing its steps again."

    nonisolated var kitsSection: String? {
        let kitsWithCommands = kits.filter { !$0.commands.isEmpty }
        guard !kitsWithCommands.isEmpty || offersKitSavingTools else { return nil }
        var sectionLines = [
            kitsWithCommands.isEmpty
                ? "your kits — packaged commands shared by every Elf. there are none yet."
                : "your kits — packaged commands shared by every Elf. each runs on its own and reports back in a line: call kit with \"kit/command\" and its inputs (an input marked ? may be left out). prefer a kit's command to doing those steps yourself:",
        ]
        var remainingIndexCharacterBudget = Self.kitsIndexCharacterBudget
        for (kitIndex, kit) in kitsWithCommands.enumerated() {
            let commandSignatures = kit.commands.map(\.signatureForIndex).joined(separator: ", ")
            let trimmedDescription = kit.description.trimmingCharacters(in: .whitespacesAndNewlines)
            let indexLine = trimmedDescription.isEmpty
                ? "- \(kit.slug): \(commandSignatures)"
                : "- \(kit.slug) (\(trimmedDescription)): \(commandSignatures)"
            guard indexLine.count <= remainingIndexCharacterBudget else {
                sectionLines.append("(\(kitsWithCommands.count - kitIndex) more kits — call kit with a kit's name to see its commands)")
                break
            }
            sectionLines.append(indexLine)
            remainingIndexCharacterBudget -= indexLine.count
        }
        if offersKitSavingTools { sectionLines.append(learnsKitCommandsAutomatically ? Self.kitMakingHint : Self.kitMakingOnRequestHint) }
        return sectionLines.joined(separator: "\n")
    }
}
