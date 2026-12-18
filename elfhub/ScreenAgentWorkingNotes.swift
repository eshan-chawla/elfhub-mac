//
//  ScreenAgentWorkingNotes.swift
//  elfhub
//
//  The screen agent's own notes for one long sub-task: facts it read and
//  wants to keep (`remember`), and its plan (`update_plan`). Kept in memory
//  with the sub-task only; the facts go to the Elf in the report's
//  findings. Neither tool is a step, touches the screen, or reaches the
//  Elf's memory (user.md): the agent's `remember` is its own tool, in its
//  own registry.
//

import Foundation

/// One step of the screen agent's plan and how far it has got.
struct ScreenAgentPlanStep: Equatable {
    enum Status: String, Equatable {
        case todo
        case doing
        case done
    }

    var text: String
    var status: Status
}

struct ScreenAgentWorkingNotes: Equatable {
    static let maximumFacts = 30
    static let maximumFactCharacters = 300
    static let maximumPlanSteps = 20
    static let maximumPlanStepCharacters = 200

    /// Oldest first.
    private(set) var facts: [String] = []
    private(set) var plan: [ScreenAgentPlanStep] = []

    /// Keeps a fact, personal numbers hidden and cut at 300 characters.
    /// Returns why it wasn't kept, or nil when it was.
    mutating func remember(_ factText: String) -> String? {
        let trimmedFact = factText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFact.isEmpty else { return "nothing to remember: give the fact as text." }
        guard facts.count < Self.maximumFacts else {
            return "you already keep \(Self.maximumFacts) facts, the most there can be: put what matters in report_back's findings instead."
        }
        // Read off the screen, so a card or account number in it is hidden
        // before it can reach the Elf, a chat or a trace.
        let factWithoutPersonalNumbers = SensitiveIdentifierDetector.textHidingPersonalNumbers(trimmedFact)
        facts.append(String(factWithoutPersonalNumbers.prefix(Self.maximumFactCharacters)))
        return nil
    }

    /// Replaces the plan (never adds to it), at most 20 steps.
    mutating func replacePlan(with newPlan: [ScreenAgentPlanStep]) {
        plan = newPlan.prefix(Self.maximumPlanSteps).map { planStep in
            ScreenAgentPlanStep(
                text: String(planStep.text.prefix(Self.maximumPlanStepCharacters)),
                status: planStep.status
            )
        }
    }

    /// The plan as the agent sees it echoed back, one step a line.
    var planText: String {
        guard !plan.isEmpty else { return "your plan is empty." }
        return "your plan now:\n" + plan.map { "- [\($0.status.rawValue)] \($0.text)" }.joined(separator: "\n")
    }

    /// The agent's own findings with its kept facts after them, within the
    /// report's findings cap. When they don't all fit, the newest facts are
    /// kept (they're the latest state of a long run) and the oldest dropped.
    func findingsAddingFacts(to reportedFindings: String) -> String {
        guard !facts.isEmpty else { return reportedFindings }
        let heading = reportedFindings.isEmpty ? "facts kept along the way:" : "\n\nfacts kept along the way:"
        var roomForFacts = ScreenAgentReport.maximumFindingsCharacters - reportedFindings.count - heading.count
        var factLinesNewestFirst: [String] = []
        for fact in facts.reversed() {
            let factLine = "\n- " + fact
            guard factLine.count <= roomForFacts else { break }
            factLinesNewestFirst.append(factLine)
            roomForFacts -= factLine.count
        }
        guard !factLinesNewestFirst.isEmpty else { return reportedFindings }
        return reportedFindings + heading + factLinesNewestFirst.reversed().joined()
    }
}

/// The notes of the sub-task running now, shared by its two tools.
@MainActor
final class ScreenAgentWorkingNotesRecord {
    var notes = ScreenAgentWorkingNotes()
}

/// `remember`: keeps a fact read on the screen for the rest of the
/// sub-task and for the report. Not a step.
struct ScreenAgentRememberTool: ElfTool {
    static let toolName = "remember"
    static let toolDefinition = LanguageModelToolDefinition(
        name: toolName,
        description: "Keep a fact you read on the screen that you'll need later in this sub-task or that the Elf needs (a name, a number, a row's value). Kept facts go to the Elf with your report. Not a step; up to 30 facts.",
        inputSchema: [
            "type": "object",
            "properties": [
                "fact": ["type": "string", "description": "the fact, in one short sentence"],
            ],
            "required": ["fact"],
        ]
    )

    let record: ScreenAgentWorkingNotesRecord
    let group = ElfToolGroup.screen
    let resultFeedsBackToModel = true
    var definition: LanguageModelToolDefinition { Self.toolDefinition }

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let factText = ElfToolArguments(argumentsJSON: argumentsJSON).string("fact") ?? ""
        if let refusal = record.notes.remember(factText) {
            return ElfToolOutcome(resultText: refusal, isFailure: true)
        }
        return ElfToolOutcome(resultText: "kept (\(record.notes.facts.count) of \(ScreenAgentWorkingNotes.maximumFacts)).")
    }
}

/// `update_plan`: replaces the agent's plan and echoes it back, so a long
/// sub-task keeps track of where it is. Not a step.
struct ScreenAgentUpdatePlanTool: ElfTool {
    static let toolName = "update_plan"
    static let toolDefinition = LanguageModelToolDefinition(
        name: toolName,
        description: "Write down or update your plan for a sub-task with many parts: the whole list each time, each step todo, doing or done. Not a step; up to 20 steps.",
        inputSchema: [
            "type": "object",
            "properties": [
                "steps": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "text": ["type": "string"],
                            "status": ["type": "string", "enum": ["todo", "doing", "done"]],
                        ],
                        "required": ["text", "status"],
                    ],
                ],
            ],
            "required": ["steps"],
        ]
    )

    let record: ScreenAgentWorkingNotesRecord
    let group = ElfToolGroup.screen
    let resultFeedsBackToModel = true
    var definition: LanguageModelToolDefinition { Self.toolDefinition }

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let argumentsData = Data(argumentsJSON.utf8)
        let decodedArguments = (try? JSONSerialization.jsonObject(with: argumentsData)) as? [String: Any]
        let stepObjects = decodedArguments?["steps"] as? [[String: Any]] ?? []
        let newPlan = stepObjects.compactMap { stepObject -> ScreenAgentPlanStep? in
            let stepText = (stepObject["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !stepText.isEmpty else { return nil }
            // A status it made up reads as not started.
            let stepStatus = ScreenAgentPlanStep.Status(rawValue: (stepObject["status"] as? String ?? "").lowercased()) ?? .todo
            return ScreenAgentPlanStep(text: stepText, status: stepStatus)
        }
        record.notes.replacePlan(with: newPlan)
        // Its steps may quote text read from the screen: echoed fenced.
        return ElfToolOutcome(resultText: UntrustedContentFence.fenced(
            record.notes.planText,
            describedAs: "your plan, as you wrote it from what you read on the screen"
        ))
    }
}
