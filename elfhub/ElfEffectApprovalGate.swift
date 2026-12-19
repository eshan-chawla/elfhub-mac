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
    static var spokenAnswerRefusalHint: String {
        let typedAllowWord = ElfEffectApprovalTypedAnswer.typedAllowWord
        return String(
            localized: "Answer the card in elfhub: click Allow, or type \(typedAllowWord).",
            comment: "Status pill when words are spoken while a card waits. “Allow” is the card's button. The argument is the English word typed to allow it (“allow”): it is matched in English, so the app fills it in and it is never translated."
        )
    }
    /// What the chat says when an answer reaches no card (answered already, or its turn stopped).
    static let cardIsGoneText = String(
        localized: "That card is gone: it was answered already, or its turn stopped. Nothing was done.",
        comment: "Chat line when an answer reaches no waiting approval card."
    )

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

    /// A kind a screen step carries out itself once allowed (a terminal
    /// line's Return): only shown, matched and answered here.
    func registerScreenStepKind<Definition: ElfEffectKindDefinition>(_ definition: Definition.Type) {
        handlersByKind[Definition.kind] = ElfEffectKindHandler(definitionCarriedOutByAScreenStep: definition)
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
            // A card asked in another language renders differently now: nothing is wrong with it.
            if let askedInLanguage = request.askedInLanguage, askedInLanguage != currentAppLanguage() {
                return Self.languageChangedSinceAskedText
            }
            return Self.shownTextDoesNotMatchText
        }
        if handler.runsCommands, ElfEffectPayloadText.containsHiddenCharacters(inStringsOf: request.structuredPayload) {
            return ElfEffectRequestRefusal.hiddenCharactersInACommand.reason
        }
        return nil
    }

    static let nothingCarriesThisOutText = "nothing in elfhub can carry this out yet."
    // Not localized: the model reads both, and a parked task's note quotes them.
    static let shownTextDoesNotMatchText = "what the card would show isn't what would run, so it wasn't asked or done."
    static let languageChangedSinceAskedText = "The app's language changed since this was asked — ask again. Nothing was done."

    /// The app's language now; tests set another.
    var currentAppLanguage: () -> String? = { ElfEffectApprovalRequest.currentAppLanguage }

    var hasWaitingCard: Bool { !waitingCards.isEmpty }

    /// The newest waiting card whose kind a spoken yes may answer, with the
    /// verb that yes must say ("run"); nil when no such card waits. A newer
    /// card of a kind no spoken words answer doesn't hide it.
    func newestCardAnsweredBySpokenVerb() -> (card: ElfEffectApprovalCard, verbKeywords: [String])? {
        cardsAnsweredBySpokenVerbNewestFirst().first
    }

    private func cardsAnsweredBySpokenVerbNewestFirst() -> [(card: ElfEffectApprovalCard, verbKeywords: [String])] {
        waitingCards.reversed().compactMap { waitingCard in
            guard let verbKeywords = handlersByKind[waitingCard.request.kind]?.spokenYesVerbKeywords, !verbKeywords.isEmpty else { return nil }
            return (waitingCard, verbKeywords)
        }
    }

    /// What the pill says to someone who spoke while a card waits: the words
    /// that answer it by voice when one waiting card's kind has its verb,
    /// else how to answer it in elfhub.
    var spokenAnswerHint: String {
        guard let verb = newestCardAnsweredBySpokenVerb()?.verbKeywords.first else { return Self.spokenAnswerRefusalHint }
        return Self.spokenYesNeedsItsVerbHint(verb: verb)
    }

    /// What the pill says when a spoken answer to such a card didn't say its verb.
    static func spokenYesNeedsItsVerbHint(verb: String) -> String {
        let spokenYesWithItsVerb = "\(SpokenConfirmationParser.plainSpokenYes), \(verb)"
        let typedAllowWord = ElfEffectApprovalTypedAnswer.typedAllowWord
        return String(
            localized: "Say “\(spokenYesWithItsVerb)”, or answer the card in elfhub: click Allow, or type \(typedAllowWord).",
            comment: "Status pill when a spoken yes lacked the card's verb. “Allow” is the card's button. The first argument is the English words to say (“yes, run”), the second the English word to type (“allow”): both are matched in English, so the app fills them in and they are never translated."
        )
    }

    /// Push-to-talk words to the waiting cards whose kind names its own verb,
    /// newest first: the newest one a yes naming its verb ("yes, run it")
    /// answers is allowed once — even with a newer card of another kind up —
    /// and a no declines; a yes without the verb ("yes") answers nothing and
    /// asks for it. Anything else isn't an answer (the cards keep waiting).
    func answerBySpokenWords(_ spokenWords: String) -> ElfEffectSpokenAnswerOutcome {
        let answerableCards = cardsAnsweredBySpokenVerbNewestFirst()
        guard let newestAnswerableCard = answerableCards.first else { return .notAnAnswer }
        var aYesLacksItsVerb = false
        for (answerableCard, verbKeywords) in answerableCards {
            switch SpokenConfirmationParser.interpret(spokenWords, requiredVerbKeywords: verbKeywords) {
            case .confirmed:
                answer(requestIdentifier: answerableCard.id, with: .allowOnce, source: .spokenYesNamingItsVerb)
                return .answered
            case .declined:
                answer(requestIdentifier: answerableCard.id, with: .dontAllow, source: .spokenYesNamingItsVerb)
                return .answered
            case .needsVerbRestatement:
                aYesLacksItsVerb = true
            case .unrelated:
                break
            }
        }
        return aYesLacksItsVerb ? .needsItsVerb(newestAnswerableCard.verbKeywords.first ?? "yes") : .notAnAnswer
    }

    // MARK: Asking before a screen step

    /// Asks on the card before a screen step that has one of its own (a
    /// terminal line before Return, a save into a protected place through a
    /// Save dialog), in every mode. Never parks: the screen work is the
    /// user's own request, and the card times out like the screen's own
    /// card (`timeoutSeconds`), which pauses the run. "Always allow", where
    /// the kind offers it and nothing outside steered the turn, lets it go
    /// without a card. What's allowed is carried out by the step itself.
    func askBeforeAScreenStep(
        _ request: ElfEffectApprovalRequest,
        home: ElfHome,
        timeoutSeconds: TimeInterval
    ) async -> ElfEffectScreenStepAnswer {
        if let refusalReason = refusal(for: request) {
            return .refused(reason: refusalReason)
        }
        let isAlwaysAllowedByTheUser = isAlwaysAllowed(request.structuredPayload, home: home)
        let decision = ElfEffectApprovalPolicy.decide(request, isBackgroundRun: false, isAlwaysAllowedByTheUser: isAlwaysAllowedByTheUser)
        if decision == .allowWithoutAsking {
            return .allowed(approvalProvenance: .alwaysAllowedByUser)
        }
        let card = ElfEffectApprovalCard(request: request, waitingTaskIdentifier: nil)
        let timeoutRecord = ScreenStepCardTimeoutRecord()
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, timeoutSeconds) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            timeoutRecord.timedOut = true
            self?.resolveCard(requestIdentifier: card.id, with: nil)
        }
        defer { timeoutTask.cancel() }
        guard let (answer, answerSource) = await waitForTheUsersAnswer(on: card) else {
            return timeoutRecord.timedOut ? .timedOut : .stopped
        }
        guard answer.allows else { return .notAllowed }
        // A spoken yes is never Always allow.
        if answerSource != .spokenYesNamingItsVerb,
           ElfEffectApprovalPolicy.remembersAlwaysAllow(after: answer, for: request),
           let alwaysAllowOffer = request.alwaysAllowOffer {
            try? ElfEffectAlwaysAllowStore(home: home).allow(kind: request.kind, offer: alwaysAllowOffer)
        }
        return .allowed(approvalProvenance: answerSource.approvalProvenance)
    }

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
        let shownPlainWords = card.shownPlainWords
        let plainWords = shownPlainWords.count > maximumPlainWordsCharacters
            ? String(shownPlainWords.prefix(maximumPlainWordsCharacters - 1)) + "…"
            : shownPlainWords
        return String(
            localized: "\(card.title): \(plainWords). Answer in elfhub.",
            comment: "Status pill while an Elf's approval card waits: card title, then what it asks."
        )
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
        return ElfToolOutcome(
            resultText: "allowed, and done: \(performanceResult.resultText)",
            fileChanges: performanceResult.fileChanges,
            chatNotes: performanceResult.fileChanges.map(ElfFileTools.chatNote(for:))
        )
    }
}

/// What push-to-talk words did to a card answered by its verb.
nonisolated enum ElfEffectSpokenAnswerOutcome: Equatable, Sendable {
    case answered
    /// A yes without the verb: nothing answered; say it with the verb.
    case needsItsVerb(String)
    case notAnAnswer
}

/// How a screen step's card was answered (`ElfEffectApprovalGate.askBeforeAScreenStep`).
nonisolated enum ElfEffectScreenStepAnswer: Equatable, Sendable {
    /// Allowed on the card (or by the user's own "Always allow"): the step goes on.
    case allowed(approvalProvenance: ScreenActionApprovalProvenance)
    case notAllowed
    /// Nobody answered in time: the run pauses, as for the screen's own card.
    case timedOut
    /// The turn was stopped while the card waited.
    case stopped
    /// It couldn't be put on a card at all: the user's step.
    case refused(reason: String)
}

/// Whether a screen step's card was dropped by its time running out.
@MainActor
private final class ScreenStepCardTimeoutRecord {
    var timedOut = false
}
