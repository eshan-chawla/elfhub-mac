//
//  KitRepair.swift
//  elfhub
//
//  Repairing a kit command in the background, after the user's request is
//  answered. A repair is asked for when a page command's list may be
//  incomplete or it failed (with "Learn kit commands as Elfs work" on), or
//  when the Elf calls fix_command because the user said an answer was
//  wrong. KitRepairQueue holds the requests until the turn ends (the reply
//  comes first), then starts each as a background task (ElfTask with
//  `kitRepairCommand`) for the Elf that ran it: the task gets the kit tools
//  without asking for the screen — they reach pages through the extension,
//  not the screen agent — and an instruction with the command's current
//  code (KitRepairInstruction). It inspects the page, rewrites the code and
//  saves it with save_command, which checks it (for a page command, as the
//  page loads and, for code that only reads, once more with the whole page
//  loaded) and keeps the
//  earlier version. Its report lands in the chat the request came from, so the user
//  hears the kit was updated. One repair per command at a time; never a
//  built-in kit's, and only a command whose code is exactly what an Elf's
//  save wrote (KitCommandAuthorship): a hand-written, imported or edited
//  one is never queued, and its save_command in the task would be refused.
//

import Foundation

/// One command to repair once the current request is answered.
nonisolated struct KitRepairRequest: Equatable, Sendable {
    var commandReference: KitCommandReference
    /// What was wrong, for the repair's instruction.
    var problem: String
    /// The Elf that ran it, which repairs it.
    var elfIdentifier: String
    /// Where the user hears it was repaired.
    var conversationIdentifier: UUID?
    /// The user said the answer was wrong (fix_command), as against a run that looked incomplete or failed.
    var wasAskedByUser = false
}

@MainActor
final class KitRepairQueue {
    private(set) var waitingRepairs: [KitRepairRequest] = []
    private let library: KitLibrary
    /// Queues the repair as a background task; false when it wasn't queued (an automatic repair held back at a spend limit).
    private let startRepair: (KitRepairRequest) -> Bool
    private let isRepairUnderway: (KitCommandReference) -> Bool

    init(library: KitLibrary, startRepair: @escaping (KitRepairRequest) -> Bool, isRepairUnderway: @escaping (KitCommandReference) -> Bool) {
        self.library = library
        self.startRepair = startRepair
        self.isRepairUnderway = isRepairUnderway
    }

    /// Holds a repair until the request is answered; false when that
    /// command is already waiting or being repaired, or its code isn't
    /// what an Elf's save wrote (a repair never rewrites someone's own),
    /// or an automatic repair was already started for this very code (the
    /// user saying an answer was wrong always counts).
    @discardableResult
    func request(_ repairRequest: KitRepairRequest) -> Bool {
        guard !waitingRepairs.contains(where: { $0.commandReference == repairRequest.commandReference }),
              !isRepairUnderway(repairRequest.commandReference),
              KitCommandAuthorship.isElfWritten(repairRequest.commandReference, library: library) else { return false }
        if !repairRequest.wasAskedByUser {
            let automaticRepairAlreadyStartedForThisCode = currentCodeSHA256(of: repairRequest.commandReference).map {
                $0 == library.runStats(forKitSlug: repairRequest.commandReference.kitSlug)[repairRequest.commandReference.commandSlug]?.automaticRepairStartedForCodeSHA256
            } ?? false
            guard !automaticRepairAlreadyStartedForThisCode else { return false }
        }
        waitingRepairs.append(repairRequest)
        return true
    }

    private func currentCodeSHA256(of commandReference: KitCommandReference) -> String? {
        library.readScript(of: commandReference).map(KitCommandAuthorship.codeSHA256)
    }

    /// The request was answered (a turn or a background task ended): the
    /// waiting repairs start. Only an automatic repair that was really
    /// queued counts as this code's one automatic repair, so one held back
    /// (a spend limit) may be asked for again once the limit allows.
    func startWaitingRepairs() {
        let repairsToStart = waitingRepairs
        waitingRepairs = []
        for repairRequest in repairsToStart {
            let codeSHA256AtStart = currentCodeSHA256(of: repairRequest.commandReference)
            let wasQueued = startRepair(repairRequest)
            if wasQueued, !repairRequest.wasAskedByUser, let codeSHA256AtStart {
                library.updateRunStats(of: repairRequest.commandReference) { $0.automaticRepairStartedForCodeSHA256 = codeSHA256AtStart }
            }
        }
    }

    /// Whether a repair waits rather than being queued because the model it would run on is at a spend limit. Only an
    /// automatic repair (learning on) waits, quietly: one the user asked for (fix_command) is queued whatever the limit
    /// and pauses with the spend-limit question, like any background task, so the repair the Elf promised is never
    /// dropped. `backgroundWorkSpendLimitCheck` is asked only for an automatic repair; nil means no model to check.
    static func isHeldBackAtSpendLimit(wasAskedByUser: Bool, backgroundWorkSpendLimitCheck: () -> SpendLimitCheck?) -> Bool {
        guard !wasAskedByUser else { return false }
        guard case .stopped = backgroundWorkSpendLimitCheck() else { return false }
        return true
    }
}

// MARK: - The repair's instruction

nonisolated enum KitRepairInstruction {
    /// The most of a command's code put in the instruction.
    static let maximumCodeCharacters = 12_000

    /// What the user reads for the repair task: never its instruction,
    /// which holds the code.
    static func title(command: KitCommand, kit: Kit) -> String {
        String(
            localized: "fix the \(kit.name) kit's “\(command.name)”",
            comment: "Title of the background task that repairs a kit command."
        )
    }

    static func text(for repairRequest: KitRepairRequest, command: KitCommand, kit: Kit, currentCode: String?) -> String {
        let codeFileName = command.kind.codeFileName ?? KitCommand.scriptFileName
        var instructionLines = [
            "Repair the kit command \(repairRequest.commandReference) (“\(command.name)”, a \(command.kind.displayName.lowercased()) command in the \(kit.name) kit). What was wrong: \(UntrustedContentFence.fenced(repairRequest.problem, describedAs: "what was wrong"))",
        ]
        if let currentCode, !currentCode.isEmpty {
            let shownCode = currentCode.count > maximumCodeCharacters
                ? String(currentCode.prefix(maximumCodeCharacters)) + "\n… (cut)"
                : currentCode
            instructionLines.append("Its \(codeFileName) now (for you, not for the user):\n<<<\n\(shownCode)\n>>>")
        }
        let inputNames = command.inputs.map(\.name)
        let inputsText = inputNames.isEmpty ? "no inputs" : "inputs \(inputNames.joined(separator: ", "))"
        if command.kind == .page {
            let whereItRuns = command.pageAddress.isEmpty
                ? "site \(kit.websiteHosts.first ?? "")"
                : "page \"\(command.pageAddress)\""
            let inspectTarget = command.pageAddress.isEmpty ? "the kit's site" : command.pageAddress
            instructionLines += [
                "Do this:",
                "1. inspect_page with address \(inspectTarget) (no load_all at first) to find the element that holds what the command reads: its lists (with the label and count the page shows above each), what scrolls, what loads more. Use within with that element's selector to see one item whole.",
                "2. Rewrite the code to read only that element, and to load it only as far as it goes: await elfhub.waitFor(\"<one item's selector>\"), then const { items, complete, shownCount } = await elfhub.loadAll(\"<one item's selector>\", { total }) — it brings the list's last item into view and presses the list's own Show more until nothing more comes; pass total when the page shows the list's count. Never scroll the page to its end or loop scrolling yourself: pages like this keep loading other things below the list for ever. Pick an item selector that matches that list's items and nothing else. Return the data (with the count) and say when it isn't complete.",
                "3. Save it with save_command: kit \"\(kit.slug)\", command \"\(command.slug)\", kind page, \(whereItRuns), \(inputsText), the same description, and outputs. elfhub keeps it only if it passes the check and its runs (as the page loads and, for code that only reads, once more with the page loaded first) work, agree and finish their lists; if not, fix what the result says and save again.",
            ]
        } else {
            instructionLines += [
                "Do this:",
                "1. Work out from the code and the problem what goes wrong (run it with kit if that helps).",
                "2. Save the fixed script with save_command: kit \"\(kit.slug)\", command \"\(command.slug)\", kind terminal, \(inputsText), the same description, and outputs. elfhub keeps it only if it passes the check and its first run works.",
            ]
        }
        instructionLines.append("4. Finish with one or two plain sentences for the user: that the \(kit.name) kit's “\(command.name)” was updated, what was wrong, and what it returns now (with the count, for a list). Never include the code or selectors: the user can see the code in Settings › Kits. If you couldn't fix it, say why. Only say it was updated if save_command said it was saved.")
        return instructionLines.joined(separator: "\n")
    }
}

// MARK: - fix_command

/// The Elf asks for a command to be repaired in the background: the user
/// said its answer was wrong or incomplete, or the Elf saw it was.
@MainActor
struct FixCommandTool: ElfTool {
    static let toolName = "fix_command"

    static let toolDefinition = LanguageModelToolDefinition(
        name: toolName,
        description: "Have a kit command fixed, only when the user said its answer was wrong or incomplete: elfhub repairs it in the background once you've answered, and tells the user. Page and terminal commands, not in elfhub's built-in or official kits. Never for a list cut short because its page was out of sight (the kit tool says so). Then answer with what you have.",
        inputSchema: [
            "type": "object",
            "properties": [
                "command": ["type": "string", "description": "\"kit/command\""],
                "problem": ["type": "string", "description": "what was wrong (\"lists 9, the page has 32\")"],
            ],
            "required": ["command", "problem"],
        ]
    )

    let library: KitLibrary
    /// Holds the repair until the request is answered (nil: no repairs).
    let requestRepair: ((KitRepairRequest) -> Bool)?

    let group = ElfToolGroup.kits
    let resultFeedsBackToModel = true
    var definition: LanguageModelToolDefinition { Self.toolDefinition }

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let parsedObject = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any] ?? [:]
        let commandText = (parsedObject["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let problem = (parsedObject["problem"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let commandReference = KitCommandReference(commandText), let (kit, command) = library.command(commandReference) else {
            return .failure("there's no command \(commandText). " + KitTool.availableCommandsSentence(kits: library.readKitsInUse()))
        }
        guard !problem.isEmpty else {
            return .failure("say what was wrong in problem.")
        }
        if let reasonElfsDontChangeIt = kit.reasonElfsDontChangeIt {
            return .failure(reasonElfsDontChangeIt)
        }
        // Its list came back short this turn only because its page was out
        // of sight while it loaded: a repair would test its code with the
        // page shown, pass, and change nothing about the next run.
        guard !context.turnEffectLedger.pageWasOutOfSight(forCommand: commandReference) else {
            return .failure(Self.outOfSightRefusal(commandReference))
        }
        guard command.kind == .page || command.kind == .terminal else {
            return .failure("\(commandReference) is a \(command.kind.displayName.lowercased()) command: it's repaired when it fails and the screen agent then does the job, so run it again with kit.")
        }
        guard let requestRepair else {
            return .failure("commands can't be repaired here.")
        }
        // A wrong answer doesn't count as a run that worked.
        library.recordRun(of: commandReference, succeeded: false)
        // A repair would rewrite its code: only code an Elf's save wrote is rewritten in the background. Asked after
        // the run is counted, so a hand-written command the user said was wrong still counts the wrong answer.
        guard KitCommandAuthorship.isElfWritten(commandReference, library: library) else {
            return .failure(KitCommandAuthorship.handWrittenRefusal(commandReference))
        }
        var conversationIdentifier: UUID?
        if case let .turn(turnConversationIdentifier) = context.origin {
            conversationIdentifier = turnConversationIdentifier
        }
        let isNewRepair = requestRepair(KitRepairRequest(
            commandReference: commandReference,
            problem: problem,
            elfIdentifier: context.elf.id,
            conversationIdentifier: conversationIdentifier,
            wasAskedByUser: true
        ))
        guard isNewRepair else {
            return ElfToolOutcome(resultText: "\(commandReference) is already being repaired; the user will hear when it's done.")
        }
        return ElfToolOutcome(
            resultText: KitRepairWording.repairQueuedSentence(commandReference),
            chatNotes: ["\(commandReference) will be repaired after this reply"]
        )
    }

    static func outOfSightRefusal(_ commandReference: KitCommandReference) -> String {
        "\(commandReference) isn't repaired: its list came back short because its page was out of sight while it loaded, which no change to its code fixes. Say how many loaded and that the rest show on the page; if the whole list matters, offer to run it again with the page shown (show_page: true), and do it only once the user says yes."
    }
}

nonisolated enum KitRepairWording {
    static func repairQueuedSentence(_ commandReference: KitCommandReference) -> String {
        "elfhub will repair \(commandReference) in the background once you've answered, and tell the user when the kit is updated. Answer their request now with what you have; say the command is being fixed."
    }
}
