//
//  ElfEffectApprovalGate.swift
//  elfhub
//
//  Where every effect that isn't a screen step passes (see
//  ElfEffectApproval.swift for the rules). A tool builds an
//  `ElfEffectApprovalRequest` and hands it to `carryOut`; the gate asks
//  ElfEffectApprovalPolicy, then:
//   - runs it at once when the user's own "Always allow" covers it;
//   - in a foreground turn, shows the card (in the chat, and on the status
//     pill) and waits for the user's click or typed answer — Esc or a
//     stopped turn drops it, never runs it;
//   - in a background run, parks it on the tool context for ElfTaskScheduler
//     to park the task on the card (`parkForAnswer`) and notify.
//  Whatever is approved is carried out here, by the feature's registered
//  performer, from the very request the card showed — so the payload that
//  runs is exactly the one the user saw — with one action-log entry for it.
//

import Combine
import Foundation

@MainActor
final class ElfEffectApprovalGate: ObservableObject {

    /// Cards a foreground turn is waiting on, oldest first. A parked task's
    /// card lives on the task (ElfTask.pendingEffectApproval).
    @Published private(set) var waitingCards: [ElfEffectApprovalCard] = []

    /// The status pill (set by CompanionManager; the overlay reads only the bus).
    var emitCompanionEvent: ((CompanionEvent) -> Void)?

    /// What a background tool call reads back when its run parks on the card.
    static let parkedResultText = "the user will be asked on a card whether to allow this. stop now; you'll pick this up with their answer."
    /// What a second effect in the same parked run reads back.
    static let oneCardAtATimeResultText = "this task is already waiting on the user's card. stop now; ask for this after their answer."
    /// What the pill says when push-to-talk words come while a card waits:
    /// spoken words never answer a card (see `spokenWordsAnswerNoCard`).
    static let spokenAnswerRefusalHint = "Answer the card in elfhub: click Allow, or type allow."
    /// What the chat says when an answer reaches no card (answered already, or its turn stopped).
    static let cardIsGoneText = "That card is gone: it was answered already, or its turn stopped. Nothing was done."

    /// The hook for any spoken answer (push-to-talk now, a hands-free mode
    /// later): always false. A card is answered only by a click or
    /// typed text, so a sentence overheard by the microphone — or said by
    /// a reply on the speakers — can't approve anything.
    static let spokenWordsAnswerNoCard = true

    private let actionLog: ComputerUseAuditLog
    private var handlersByKind: [ElfEffectKind: ElfEffectKindHandler] = [:]
    private var answerContinuationsByRequestIdentifier: [UUID: CheckedContinuation<(ElfEffectApprovalAnswer, ElfEffectApprovalAnswerSource)?, Never>] = [:]

    init(actionLog: ComputerUseAuditLog = .shared) {
        self.actionLog = actionLog
    }

    /// A feature says how its kind of effect is shown, matched and carried out.
    func register<Performer: ElfEffectPerforming>(_ performer: Performer) {
        handlersByKind[Performer.Definition.kind] = ElfEffectKindHandler(performer: performer)
    }

    /// Whether the user's own "Always allow" covers this payload, by the
    /// kind's own matcher against each stored pattern of that kind.
    func isAlwaysAllowed(_ structuredPayload: ElfEffectStructuredPayload, home: ElfHome) -> Bool {
        guard let handler = handlersByKind[structuredPayload.kind] else { return false }
        return ElfEffectAlwaysAllowStore(home: home).isAlwaysAllowed(kind: structuredPayload.kind) { encodedPattern in
            handler.patternCovers(encodedPattern, structuredPayload)
        }
    }

    /// Why a request can't go on a card or run at all, or nil when it can:
    /// no feature carries out its kind, its shown text or plain words aren't
    /// what its stored payload renders to, or a command hides characters.
    func refusal(for request: ElfEffectApprovalRequest) -> String? {
        guard let handler = handlersByKind[request.kind], request.structuredPayload.kind == request.kind else {
            return Self.nothingCarriesThisOutText
        }
        guard let shownText = handler.shownText(request.structuredPayload),
              shownText == request.exactPayload,
              handler.plainWords(request.structuredPayload) == request.plainWords else {
            return "what the card would show isn't what would run, so it wasn't asked or done."
        }
        if handler.runsCommands, ElfEffectPayloadText.containsHiddenCharacters(inStringsOf: request.structuredPayload) {
            return ElfEffectRequestRefusal.hiddenCharactersInACommand.reason
        }
        return nil
    }

    static let nothingCarriesThisOutText = "nothing in elfhub can carry this out yet."

    var hasWaitingCard: Bool { !waitingCards.isEmpty }

    // MARK: Asking

    /// Decides, asks or parks, and carries the effect out once allowed.
    /// Throws only CancellationError (the turn was stopped while the card waited).
    func carryOut(_ request: ElfEffectApprovalRequest, in context: ElfToolContext) async throws -> ElfToolOutcome {
        let isBackgroundRun: Bool
        if case .task = context.origin {
            isBackgroundRun = true
        } else {
            isBackgroundRun = false
        }
        if let refusalReason = refusal(for: request) {
            return .failure(refusalReason)
        }
        let isAlwaysAllowedByTheUser = isAlwaysAllowed(request.structuredPayload, home: context.elf.home)

        switch ElfEffectApprovalPolicy.decide(request, isBackgroundRun: isBackgroundRun, isAlwaysAllowedByTheUser: isAlwaysAllowedByTheUser) {
        case .allowWithoutAsking:
            let performanceResult = await perform(request, elf: context.elf, approvalProvenance: .alwaysAllowedByUser, consentDecision: "always allowed by the user")
            context.influencedBy.formUnion(performanceResult.influencedBy)
            return Self.outcome(after: performanceResult)

        case .parkOnTheCard:
            guard context.parkedEffectApproval == nil else {
                return .failure(Self.oneCardAtATimeResultText)
            }
            context.parkedEffectApproval = request
            return ElfToolOutcome(resultText: Self.parkedResultText, endsTheRun: true)

        case .askOnTheCard:
            let card = ElfEffectApprovalCard(request: request, waitingTaskIdentifier: nil)
            guard let answerAndSource = await waitForTheUsersAnswer(on: card) else {
                throw CancellationError()
            }
            let (answer, answerSource) = answerAndSource
            guard answer.allows else {
                return ElfToolOutcome(resultText: Self.notAllowedResultText(for: request))
            }
            let performanceResult = await carryOutApprovedEffect(request, elf: context.elf, answer: answer, source: answerSource)
            context.influencedBy.formUnion(performanceResult.influencedBy)
            return Self.outcome(after: performanceResult)
        }
    }

    /// The user answered a foreground card. False when no turn waits on it
    /// (already answered, or its turn was stopped).
    @discardableResult
    func answer(requestIdentifier: UUID, with answer: ElfEffectApprovalAnswer, source: ElfEffectApprovalAnswerSource) -> Bool {
        guard answerContinuationsByRequestIdentifier[requestIdentifier] != nil else { return false }
        resolveCard(requestIdentifier: requestIdentifier, with: (answer, source))
        return true
    }

    /// Remembers "Always allow" where the policy lets it, then carries the
    /// effect out from the approved request itself. Used by a foreground
    /// card and by a parked task's answer (ElfTaskScheduler).
    func carryOutApprovedEffect(
        _ approvedRequest: ElfEffectApprovalRequest,
        elf: Elf,
        answer: ElfEffectApprovalAnswer,
        source: ElfEffectApprovalAnswerSource
    ) async -> ElfEffectPerformanceResult {
        if ElfEffectApprovalPolicy.remembersAlwaysAllow(after: answer, for: approvedRequest), let alwaysAllowOffer = approvedRequest.alwaysAllowOffer {
            try? ElfEffectAlwaysAllowStore(home: elf.home).allow(kind: approvedRequest.kind, offer: alwaysAllowOffer)
        }
        return await perform(
            approvedRequest,
            elf: elf,
            approvalProvenance: source.approvalProvenance,
            consentDecision: answer == .allowAlways ? "allowed on its card (always)" : "allowed on its card"
        )
    }

    // MARK: Waiting

    private func waitForTheUsersAnswer(on card: ElfEffectApprovalCard) async -> (ElfEffectApprovalAnswer, ElfEffectApprovalAnswerSource)? {
        guard !Task.isCancelled else { return nil }
        let requestIdentifier = card.id
        waitingCards.append(card)
        emitCompanionEvent?(.effectApprovalWaiting(summary: Self.pillSummary(for: card)))
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Stored before the turn can suspend, so a stop that lands
                // now still finds it (its handler hops to the main actor after this).
                answerContinuationsByRequestIdentifier[requestIdentifier] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resolveCard(requestIdentifier: requestIdentifier, with: nil)
            }
        }
    }

    private func resolveCard(requestIdentifier: UUID, with answerAndSource: (ElfEffectApprovalAnswer, ElfEffectApprovalAnswerSource)?) {
        waitingCards.removeAll { $0.id == requestIdentifier }
        if waitingCards.isEmpty {
            emitCompanionEvent?(.effectApprovalAnswered)
        } else if let nextCard = waitingCards.last {
            emitCompanionEvent?(.effectApprovalWaiting(summary: Self.pillSummary(for: nextCard)))
        }
        answerContinuationsByRequestIdentifier.removeValue(forKey: requestIdentifier)?.resume(returning: answerAndSource)
    }

    /// The pill's line: who asks and what, never the payload, cut short.
    static func pillSummary(for card: ElfEffectApprovalCard) -> String {
        let maximumPlainWordsCharacters = 90
        let plainWords = card.request.plainWords.count > maximumPlainWordsCharacters
            ? String(card.request.plainWords.prefix(maximumPlainWordsCharacters - 1)) + "…"
            : card.request.plainWords
        return "\(card.title): \(plainWords). Answer in elfhub."
    }

    // MARK: Carrying out

    /// Carries out an approved request through its kind's performer, from its
    /// stored payload, after checking again that it can (its text still
    /// matches its payload, and the performer's precondition holds now).
    private func perform(
        _ approvedRequest: ElfEffectApprovalRequest,
        elf: Elf,
        approvalProvenance: ScreenActionApprovalProvenance,
        consentDecision: String
    ) async -> ElfEffectPerformanceResult {
        let performanceResult: ElfEffectPerformanceResult
        if let refusalReason = refusal(for: approvedRequest) {
            performanceResult = ElfEffectPerformanceResult(happened: false, resultText: refusalReason)
        } else if let handler = handlersByKind[approvedRequest.kind] {
            if let preconditionFailure = await handler.preconditionFailure(approvedRequest.structuredPayload, elf) {
                performanceResult = ElfEffectPerformanceResult(happened: false, resultText: "it wasn't done: \(preconditionFailure)")
            } else {
                performanceResult = await handler.perform(approvedRequest.structuredPayload, approvedRequest, elf)
            }
        } else {
            performanceResult = ElfEffectPerformanceResult(happened: false, resultText: Self.nothingCarriesThisOutText)
        }
        actionLog.record(Self.actionLogEntry(
            for: approvedRequest,
            approvalProvenance: approvalProvenance,
            consentDecision: consentDecision,
            happened: performanceResult.happened,
            mayHaveHappened: performanceResult.mayHaveHappened
        ))
        return performanceResult
    }

    /// One entry per approved effect. The payload can hold anything (a
    /// message, a token in a command), so only its kind and length are kept.
    static func actionLogEntry(
        for approvedRequest: ElfEffectApprovalRequest,
        approvalProvenance: ScreenActionApprovalProvenance,
        consentDecision: String,
        happened: Bool,
        mayHaveHappened: Bool = false,
        date: Date = Date()
    ) -> ComputerUseAuditEntry {
        let outcome: ComputerUseAuditOutcome
        if happened {
            outcome = .performed
        } else {
            outcome = mayHaveHappened ? .mayHaveHappened : .notPerformed
        }
        return
        ComputerUseAuditEntry(
            date: date,
            actionKind: "effect",
            actionSummary: "\(approvedRequest.kind.rawValue) for \(approvedRequest.elfIdentifier), \(approvedRequest.exactPayload.count) characters",
            targetRole: nil,
            targetTitle: nil,
            targetApplicationBundleIdentifier: nil,
            webPageHost: nil,
            frontmostApplicationBundleIdentifier: nil,
            consentDecision: consentDecision,
            approvalProvenance: approvalProvenance,
            outcome: outcome
        )
    }

    // MARK: What the model reads back

    static func notAllowedResultText(for request: ElfEffectApprovalRequest) -> String {
        "the user didn't allow it on the card (\(request.plainWords)), so it wasn't done. don't try it another way; tell the user it wasn't done."
    }

    static func outcome(after performanceResult: ElfEffectPerformanceResult) -> ElfToolOutcome {
        if !performanceResult.happened && performanceResult.mayHaveHappened {
            return ElfToolOutcome(resultText: "the user allowed it, and it may have happened — check before trying again: \(performanceResult.resultText)", isFailure: true)
        }
        guard performanceResult.happened else {
            return ElfToolOutcome(resultText: "the user allowed it, but it couldn't be done: \(performanceResult.resultText)", isFailure: true)
        }
        return ElfToolOutcome(resultText: "allowed, and done: \(performanceResult.resultText)")
    }
}
