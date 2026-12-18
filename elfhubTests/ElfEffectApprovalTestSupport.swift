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

/// Posts the model's message to the test log, through the approval gate.
@MainActor
struct ApprovalTestEffectTool: ElfTool {
    static let toolName = "post_to_test_log"
    static let effectKind = ElfEffectKind(rawValue: "test-log-post")
    static let alwaysAllowFeatureKey = "test-log"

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
        let approvalRequest = ElfEffectApprovalRequest.make(
            kind: Self.effectKind,
            plainWords: "Post a message to the test log",
            exactPayload: message,
            alwaysAllowOffer: offersAlwaysAllow
                ? ElfEffectAlwaysAllowOffer(featureKey: Self.alwaysAllowFeatureKey, label: "Post messages to the test log")
                : nil,
            context: context
        )
        return try await gate.carryOut(approvalRequest, in: context)
    }
}

/// Carries out test-log posts by remembering their payloads.
@MainActor
final class RecordingEffectPerformer: ElfEffectPerforming {
    private(set) var performedPayloads: [String] = []
    var resultToReturn = ElfEffectPerformanceResult(happened: true, resultText: "posted to the test log.")

    func perform(_ approvedRequest: ElfEffectApprovalRequest, elf: Elf) async -> ElfEffectPerformanceResult {
        performedPayloads.append(approvedRequest.exactPayload)
        return resultToReturn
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
    let notificationPoster = RecordingNotificationPoster()

    init() throws {
        elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("effect-approval-\(UUID().uuidString)", isDirectory: true)
        elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        try elfManager.createElf(identity: .init(name: "Juniper"))
        actionLog = ComputerUseAuditLog(logFileURL: elfsDirectory.appendingPathComponent("ActionLog.jsonl"))
        gate = ElfEffectApprovalGate(actionLog: actionLog)
        gate.register(performer, for: ApprovalTestEffectTool.effectKind)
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
            kind: ApprovalTestEffectTool.effectKind,
            offer: ElfEffectAlwaysAllowOffer(featureKey: ApprovalTestEffectTool.alwaysAllowFeatureKey, label: "Post messages to the test log")
        )
    }

    func isTheTestLogAlwaysAllowed() -> Bool {
        ElfEffectAlwaysAllowStore(home: juniper.home).isAlwaysAllowed(
            kind: ApprovalTestEffectTool.effectKind,
            featureKey: ApprovalTestEffectTool.alwaysAllowFeatureKey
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
