//
//  ElfEffectApprovalTestSupport.swift
//  elfhubTests
//
//  A tool that asks for approval before it does anything, for the tests
//  only — no real model is ever offered it. It posts a line to a "test log"
//  that exists only in a recording performer, so the tests can see exactly
//  which payload ran, and when.
//

import Foundation
@testable import elfhub

/// The test log's kind of effect: a message, posted as is.
enum TestLogEffect: ElfEffectKindDefinition {
    struct Payload: Codable, Equatable, Sendable {
        let message: String
    }
    /// Always allow covers every post to the one test log.
    struct AlwaysAllowPattern: Codable, Equatable, Sendable {
        let logName: String
    }

    static let kind = ElfEffectKind(rawValue: "test-log-post")
    static let runsCommands = false

    static func plainWords(for payload: Payload) -> String {
        "Post a message to the test log"
    }

    static func displayText(for payload: Payload) -> String {
        ElfEffectPayloadText.visible(payload.message)
    }

    static func alwaysAllowOffer(for payload: Payload) -> ElfEffectAlwaysAllowProposal<AlwaysAllowPattern>? {
        ElfEffectAlwaysAllowProposal(pattern: AlwaysAllowPattern(logName: "test-log"), label: "Post messages to the test log")
    }

    static func pattern(_ pattern: AlwaysAllowPattern, covers payload: Payload) -> Bool {
        pattern.logName == "test-log"
    }
}

/// A kind that runs a command, for the matcher and hidden-character rules:
/// "Always allow" for a command covers exactly that command, nothing added to it.
enum TestCommandEffect: ElfEffectKindDefinition {
    struct Payload: Codable, Equatable, Sendable {
        let command: String
    }
    struct AlwaysAllowPattern: Codable, Equatable, Sendable {
        let exactCommand: String
    }

    static let kind = ElfEffectKind(rawValue: "test-command")
    static let runsCommands = true

    static func plainWords(for payload: Payload) -> String {
        "Run a command"
    }

    static func displayText(for payload: Payload) -> String {
        ElfEffectPayloadText.visible(payload.command)
    }

    static func alwaysAllowOffer(for payload: Payload) -> ElfEffectAlwaysAllowProposal<AlwaysAllowPattern>? {
        ElfEffectAlwaysAllowProposal(pattern: AlwaysAllowPattern(exactCommand: payload.command), label: .written("Run “\(payload.command)”"))
    }

    static func pattern(_ pattern: AlwaysAllowPattern, covers payload: Payload) -> Bool {
        pattern.exactCommand == payload.command
    }
}

/// Posts the model's message to the test log, through the approval gate.
@MainActor
struct ApprovalTestEffectTool: ElfTool {
    static let toolName = "post_to_test_log"
    static let effectKind = TestLogEffect.kind

    let gate: ElfEffectApprovalGate
    /// Whether this feature offers "Always allow" on its card.
    var offersAlwaysAllow = true
    let group = ElfToolGroup.files
    let resultFeedsBackToModel = true
    let definition = LanguageModelToolDefinition(
        name: ApprovalTestEffectTool.toolName,
        description: "Post a message to the test log. The user approves it first.",
        inputSchema: ["type": "object", "properties": ["message": ["type": "string"]], "required": ["message"]]
    )

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        guard let message = ElfToolArguments(argumentsJSON: argumentsJSON).string("message"), !message.isEmpty else {
            return .failure("give the message.")
        }
        let approvalRequest: ElfEffectApprovalRequest
        do {
            approvalRequest = try ElfEffectApprovalRequest.make(
                TestLogEffect.self,
                payload: TestLogEffect.Payload(message: message),
                offersAlwaysAllow: offersAlwaysAllow,
                context: context
            )
        } catch {
            return .failure(error.localizedDescription)
        }
        return try await gate.carryOut(approvalRequest, in: context)
    }
}

/// Carries out test-log posts by remembering their payloads.
@MainActor
final class RecordingEffectPerformer: ElfEffectPerforming {
    typealias Definition = TestLogEffect

    private(set) var performedPayloads: [String] = []
    /// The decoded payload each perform got, to compare with what the card showed.
    private(set) var performedStructuredPayloads: [TestLogEffect.Payload] = []
    var resultToReturn = ElfEffectPerformanceResult(happened: true, resultText: "posted to the test log.")
    /// Why it can't run when it's finally approved (a folder gone); nil: it can.
    var preconditionFailureToReturn: String?

    func preconditionFailure(for payload: TestLogEffect.Payload, elf: Elf) async -> String? {
        preconditionFailureToReturn
    }

    /// When true, each perform waits (after it's counted) until `releaseHeldPerforms()`,
    /// so a test can stop the task or relaunch while an effect is being carried out.
    var holdsEachPerformUntilReleased = false
    private var heldPerformContinuations: [CheckedContinuation<Void, Never>] = []
    var hasHeldPerform: Bool { !heldPerformContinuations.isEmpty }

    func perform(_ payload: TestLogEffect.Payload, approvedRequest: ElfEffectApprovalRequest, elf: Elf) async -> ElfEffectPerformanceResult {
        performedPayloads.append(payload.message)
        performedStructuredPayloads.append(payload)
        if holdsEachPerformUntilReleased {
            await withCheckedContinuation { continuation in heldPerformContinuations.append(continuation) }
        }
        return resultToReturn
    }

    func releaseHeldPerforms() {
        let continuations = heldPerformContinuations
        heldPerformContinuations = []
        for continuation in continuations { continuation.resume() }
    }

    /// Waits up to two seconds for a perform to be held.
    func waitForHeldPerform() async throws {
        for _ in 0..<200 where heldPerformContinuations.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        if heldPerformContinuations.isEmpty { throw EffectApprovalFixtureError.noCardAppeared }
    }
}

/// Carries out test commands by remembering them.
@MainActor
final class RecordingCommandPerformer: ElfEffectPerforming {
    typealias Definition = TestCommandEffect

    private(set) var performedCommands: [String] = []

    func preconditionFailure(for payload: TestCommandEffect.Payload, elf: Elf) async -> String? { nil }

    func perform(_ payload: TestCommandEffect.Payload, approvedRequest: ElfEffectApprovalRequest, elf: Elf) async -> ElfEffectPerformanceResult {
        performedCommands.append(payload.command)
        return ElfEffectPerformanceResult(happened: true, resultText: "ran it.")
    }
}

/// An Elf in a throwaway folder, a gate with its own action log, and the
/// recording performer registered for the test tool's kind.
@MainActor
final class EffectApprovalFixture {
    let elfsDirectory: URL
    let elfManager: ElfManager
    let actionLog: ComputerUseAuditLog
    let gate: ElfEffectApprovalGate
    let performer = RecordingEffectPerformer()
    let commandPerformer = RecordingCommandPerformer()
    let notificationPoster = RecordingNotificationPoster()

    init() throws {
        elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("effect-approval-\(UUID().uuidString)", isDirectory: true)
        elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        try elfManager.createElf(identity: .init(name: "Juniper"))
        actionLog = ComputerUseAuditLog(logFileURL: elfsDirectory.appendingPathComponent("ActionLog.jsonl"))
        gate = ElfEffectApprovalGate(actionLog: actionLog)
        gate.register(performer)
        gate.register(commandPerformer)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: elfsDirectory)
    }

    var juniper: Elf {
        elfManager.elf(withIdentifier: "juniper")!
    }

    func tool(offersAlwaysAllow: Bool = true) -> ApprovalTestEffectTool {
        ApprovalTestEffectTool(gate: gate, offersAlwaysAllow: offersAlwaysAllow)
    }

    func foregroundContext(
        userUtterance: String = "post hello to the test log",
        conversationIdentifier: UUID? = UUID(),
        influencedBy: Set<ElfChangeLogEntry.Influence> = [],
        chatHasReadOutsideContent: Bool = false
    ) -> ElfToolContext {
        ElfToolContext(
            elf: juniper,
            changeLog: ElfChangeLog(home: juniper.home),
            origin: .turn(conversationIdentifier: conversationIdentifier),
            userUtterance: userUtterance,
            influencedBy: influencedBy,
            chatHasReadOutsideContent: chatHasReadOutsideContent,
            turnEffectLedger: ElfTurnEffectLedger()
        )
    }

    func backgroundContext(influencedBy: Set<ElfChangeLogEntry.Influence> = []) -> ElfToolContext {
        ElfToolContext(
            elf: juniper,
            changeLog: ElfChangeLog(home: juniper.home),
            origin: .task(taskIdentifier: UUID()),
            userUtterance: "post the weekly report to the test log",
            influencedBy: influencedBy,
            turnEffectLedger: ElfTurnEffectLedger()
        )
    }

    func alwaysAllowTheTestLog() throws {
        try ElfEffectAlwaysAllowStore(home: juniper.home).allow(
            kind: TestLogEffect.kind,
            offer: try ElfEffectAlwaysAllowOffer(
                proposal: TestLogEffect.alwaysAllowOffer(for: TestLogEffect.Payload(message: "any"))!
            )
        )
    }

    func isTheTestLogAlwaysAllowed() -> Bool {
        gate.isAlwaysAllowed(
            try! ElfEffectStructuredPayload(encoding: TestLogEffect.Payload(message: "any"), kind: TestLogEffect.kind),
            home: juniper.home
        )
    }

    /// The first card the gate shows, waiting up to two seconds for it.
    func waitForWaitingCard() async throws -> ElfEffectApprovalCard {
        for _ in 0..<200 {
            if let waitingCard = gate.waitingCards.first { return waitingCard }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw EffectApprovalFixtureError.noCardAppeared
    }

    static func argumentsJSON(message: String) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: ["message": message]), as: UTF8.self)
    }
}

enum EffectApprovalFixtureError: Error {
    case noCardAppeared
}
