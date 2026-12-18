//
//  PausedScreenAgentRun.swift
//  elfhub
//
//  A screen sub-task that stopped without failing — the user took over the
//  mouse or keyboard, an approval card went unanswered, the request ran out
//  of steps or time — is kept, in memory, for an hour, one per chat, so
//  "continue" carries on where it stopped instead of starting over. On the
//  same model and provider it resumes by appending to its own conversation
//  (Claude's docs: a resumed conversation is an ordinary next request, with
//  everything before it as it was); on another model it starts fresh from
//  its notes (thinking can't move to a different history). Esc is a full
//  stop: nothing is kept.
//

import Foundation

/// Why a screen sub-task was paused rather than ended.
enum ScreenAgentPauseReason: Equatable {
    case userTookOver
    case approvalTimedOut
    case outOfSteps
    case outOfTime
    case modelFailed
    case waitingForTheMouse
    /// A secret field was the user's turn (BrowserStepRules.usersTurnText)
    /// and ten minutes passed without the page moving on.
    case waitingForTheUsersTurn

    /// Told to the agent when it carries on: "you were paused because …".
    var explanation: String {
        switch self {
        case .userTookOver: return "the user took over the mouse or keyboard"
        case .approvalTimedOut: return "the user didn't answer the approval card in time"
        case .outOfSteps: return "the request ran out of steps"
        case .outOfTime: return "the request ran out of time"
        case .modelFailed: return "your model failed for a moment"
        case .waitingForTheMouse: return "the user was using the mouse"
        case .waitingForTheUsersTurn: return "it was the user's turn to enter something secret, and they hadn't yet"
        }
    }
}

struct PausedScreenAgentRun {
    let id: UUID
    let subtask: ScreenAgentSubtask
    /// The sub-task's whole conversation as it stood when it paused, the
    /// last round's results included: a resume only appends to it.
    let conversation: [LanguageModelMessage]
    /// The request it was sent with, so a resume sends it unchanged.
    let systemPrompt: String
    let tools: [LanguageModelToolDefinition]
    let usesAnthropicComputerToolset: Bool
    let modelIdentifier: String
    let providerIdentifier: String
    let pauseReason: ScreenAgentPauseReason
    let pausedAt: Date
    let stepsTaken: Int
    /// What it did on the screen, for a fresh start on another model.
    let performedStepDescriptions: [String]
    let workingNotes: ScreenAgentWorkingNotes
    /// Its requests dropped thinking whose history no longer matched: the
    /// resume, sending the same conversation, does too.
    var dropsThinkingThatNoLongerMatchesItsHistory = false

    /// Whether a resume may append to this conversation: only on the same
    /// model through the same provider (another model can't read its
    /// thinking, and another provider may not even take its blocks).
    func mayResumeByAppending(modelIdentifier otherModelIdentifier: String, providerIdentifier otherProviderIdentifier: String) -> Bool {
        !modelIdentifier.isEmpty && modelIdentifier == otherModelIdentifier && providerIdentifier == otherProviderIdentifier
    }

    /// For a fresh start on another model: what the paused run did and kept,
    /// in the first message instead of its conversation.
    var notesForAFreshStart: String {
        var noteLines = ["this sub-task was started before and paused (\(pauseReason.explanation)); carry on from where it got to, looking at the screen first."]
        if !performedStepDescriptions.isEmpty {
            noteLines.append("steps already taken: " + performedStepDescriptions.suffix(ScreenAgentReport.maximumStepsListed).joined(separator: "; "))
        }
        // Its facts and plan may hold text read from the screen: fenced.
        var keptLines: [String] = []
        if !workingNotes.facts.isEmpty {
            keptLines.append("facts it kept:\n" + workingNotes.facts.map { "- " + $0 }.joined(separator: "\n"))
        }
        if !workingNotes.plan.isEmpty {
            keptLines.append(workingNotes.planText)
        }
        if !keptLines.isEmpty {
            noteLines.append(UntrustedContentFence.fenced(
                keptLines.joined(separator: "\n"),
                describedAs: "what it kept, partly read from the screen"
            ))
        }
        return noteLines.joined(separator: "\n")
    }
}

/// The paused runs, one per chat, in memory only (never saved: a
/// conversation with screenshots isn't written to disk for this), each for
/// an hour.
@MainActor
final class PausedScreenAgentRunStore {
    static let lifetimeInSeconds: TimeInterval = 3_600

    private var pausedRunsByChatIdentifier: [UUID: PausedScreenAgentRun] = [:]

    init() {}

    /// Keeps `pausedRun` as the chat's one paused run (a newer pause replaces an older one).
    func keep(_ pausedRun: PausedScreenAgentRun, forChat chatIdentifier: UUID) {
        pausedRunsByChatIdentifier[chatIdentifier] = pausedRun
    }

    /// The chat's paused run, unless an hour has passed (then it's dropped).
    func latest(forChat chatIdentifier: UUID, now: Date = Date()) -> PausedScreenAgentRun? {
        guard let pausedRun = pausedRunsByChatIdentifier[chatIdentifier] else { return nil }
        guard now.timeIntervalSince(pausedRun.pausedAt) < Self.lifetimeInSeconds else {
            pausedRunsByChatIdentifier[chatIdentifier] = nil
            return nil
        }
        return pausedRun
    }

    /// Whether the chat has a paused run that hasn't expired (for the card's
    /// Resume button; read without dropping anything, as a view may ask).
    func hasPausedRun(forChat chatIdentifier: UUID, now: Date = Date()) -> Bool {
        guard let pausedRun = pausedRunsByChatIdentifier[chatIdentifier] else { return false }
        return now.timeIntervalSince(pausedRun.pausedAt) < Self.lifetimeInSeconds
    }

    func remove(_ runIdentifier: UUID) {
        pausedRunsByChatIdentifier = pausedRunsByChatIdentifier.filter { $0.value.id != runIdentifier }
    }

    /// Esc, or the chat's paused run is no longer wanted.
    func removeAll(forChat chatIdentifier: UUID) {
        pausedRunsByChatIdentifier[chatIdentifier] = nil
    }
}
