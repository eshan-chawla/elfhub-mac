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
//  step keeps the hard lines (KitScreenActionExecutor). When a command
//  fails, or is of a kind this version doesn't run itself (agent, chain,
//  page), the job goes to the screen agent when the turn has screen work,
//  with the command's description, inputs, hints and "done when" as the
//  hand-over.
//

import Foundation

/// The kits for one turn: listed in the prompt, and the tool that runs
/// them (made with the turn's screen work, when it has any).
@MainActor
struct KitsForTurn {
    let kits: [Kit]
    let makeTool: (_ screenWork: ScreenWorkForTurn?) -> ElfTool
}

@MainActor
struct KitTool: ElfTool {
    static let toolName = "kit"

    static let toolDefinition = LanguageModelToolDefinition(
        name: toolName,
        description: "Run a command from your kits: a packaged job (listed under \"your kits\") that runs on its own and reports back in a line. Prefer it to doing those steps yourself or handing them to the screen agent. Pass command as \"kit/command\" with its inputs; pass just a kit's name to list its commands.",
        inputSchema: [
            "type": "object",
            "properties": [
                "command": ["type": "string", "description": "\"kit/command\", like \"chrome/load-extension\"; or a kit's name to list its commands"],
                "inputs": [
                    "type": "object",
                    "description": "the command's inputs by name, as text",
                    "additionalProperties": ["type": "string"],
                ],
            ],
            "required": ["command"],
        ]
    )

    let library: KitLibrary
    let runner: KitCommandRunner
    let isActionModeEnabled: () -> Bool
    let hasAccessibilityPermission: () -> Bool
    let screenWork: ScreenWorkForTurn?

    let group = ElfToolGroup.kits
    let resultFeedsBackToModel = true
    var definition: LanguageModelToolDefinition { Self.toolDefinition }

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let arguments = Self.parsedArguments(argumentsJSON)
        let commandText = arguments.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !commandText.isEmpty else {
            return .failure("say which command in command, like \"chrome/load-extension\".")
        }

        // Just a kit's name: list what it can do.
        if !commandText.contains("/") {
            guard let kit = library.readKit(slug: commandText.lowercased()) else {
                return .failure(Self.noSuchKitReason(commandText, kits: library.readKits()))
            }
            return ElfToolOutcome(resultText: Self.commandListing(of: kit))
        }

        guard let commandReference = KitCommandReference(commandText.lowercased()),
              let (kit, command) = library.command(commandReference) else {
            return .failure("there's no command \(commandText). " + Self.availableCommandsSentence(kits: library.readKits()))
        }
        let missingInputNames = KitCommandRunner.missingInputNames(of: command, given: arguments.inputs)
        guard missingInputNames.isEmpty else {
            return .failure("\(commandReference) needs \(missingInputNames.joined(separator: ", ")) in inputs.")
        }
        if command.kind.actsOnScreen {
            guard isActionModeEnabled() else {
                return .failure("\(commandReference) acts on the screen and action mode is off: tell the user, who can turn it on.")
            }
            guard hasAccessibilityPermission() else {
                return .failure("\(commandReference) acts on the screen and elfhub doesn't have Accessibility: tell the user.")
            }
        }

        try Task.checkCancellation()
        guard command.kind.runsScriptInThisVersion else {
            return try await handOverToScreenAgent(command, of: kit, reference: commandReference, inputs: arguments.inputs, whyHandedOver: nil, context: context)
        }

        let result = await runner.run(
            commandReference,
            inputs: arguments.inputs,
            startedBy: .elf(name: context.elf.configuration.identity.name)
        )
        try Task.checkCancellation()
        if command.kind.actsOnScreen {
            context.turnEffectLedger.didActOnScreen = true
        }
        switch result.outcome {
        case .done:
            return ElfToolOutcome(
                resultText: "\(commandReference) done: \(result.summary)",
                chatNotes: ["ran \(commandReference)"],
                invalidatesEarlierGuidance: command.kind.actsOnScreen
            )
        case .stopped:
            return .failure("\(commandReference) was stopped.")
        case .failed:
            if screenWork != nil, command.kind.actsOnScreen {
                return try await handOverToScreenAgent(command, of: kit, reference: commandReference, inputs: arguments.inputs, whyHandedOver: result.summary, context: context)
            }
            return .failure("\(commandReference) didn't work: \(result.summary)")
        }
    }

    /// The command's job, as a hand-over the screen agent can do by hand.
    private func handOverToScreenAgent(
        _ command: KitCommand,
        of kit: Kit,
        reference commandReference: KitCommandReference,
        inputs: [String: String],
        whyHandedOver: String?,
        context: ElfToolContext
    ) async throws -> ElfToolOutcome {
        guard let screenWork else {
            return .failure("\(commandReference) needs the screen agent, which isn't available now (action mode is off or no model can act).")
        }
        var handoverOutcome = try await screenWork.handOver(
            Self.screenAgentSubtask(for: command, of: kit, inputs: inputs, whyHandedOver: whyHandedOver),
            toolContext: context
        )
        let lead = whyHandedOver.map { "\(commandReference) didn't work (\($0)), so the screen agent did it by hand: " }
            ?? "\(commandReference) was done by the screen agent: "
        handoverOutcome.resultText = lead + handoverOutcome.resultText
        return handoverOutcome
    }

    // MARK: Pure helpers

    static func parsedArguments(_ argumentsJSON: String) -> (command: String, inputs: [String: String]) {
        let parsedObject = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any] ?? [:]
        let command = parsedObject["command"] as? String ?? ""
        var inputs: [String: String] = [:]
        for (inputName, inputValue) in parsedObject["inputs"] as? [String: Any] ?? [:] {
            if let stringValue = inputValue as? String {
                inputs[inputName] = stringValue
            } else if let numberValue = inputValue as? NSNumber {
                inputs[inputName] = numberValue.stringValue
            }
        }
        return (command, inputs)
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

    static func commandListing(of kit: Kit) -> String {
        var listingLines = ["\(kit.slug) — \(kit.description)"]
        for command in kit.commands {
            var commandLine = "- \(kit.slug)/\(command.signatureForIndex)"
            if !command.description.isEmpty { commandLine += ": " + command.description }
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
    nonisolated var kitsSection: String? {
        let kitsWithCommands = kits.filter { !$0.commands.isEmpty }
        guard !kitsWithCommands.isEmpty else { return nil }
        var sectionLines = [
            "your kits — packaged commands shared by every Elf. each runs on its own and reports back in a line: call kit with \"kit/command\" and its inputs (an input marked ? may be left out). prefer a kit's command to doing those steps yourself:",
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
        return sectionLines.joined(separator: "\n")
    }
}
