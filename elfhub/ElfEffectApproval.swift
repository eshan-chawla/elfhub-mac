//
//  ElfEffectApproval.swift
//  elfhub
//
//  The one approval card for effects that aren't screen steps: a calendar
//  change, a connector tool call, a shell command and its folder, a line
//  typed into a terminal, a save into a place that runs code later. Screen
//  steps keep their own gate (ScreenActionCoordinator → ConsentPolicy); this
//  is its own judge beside it, because the two decide different things —
//  ConsentPolicy reads a real on-screen target and lets the user's words
//  authorize a send, while an effect here always asks unless the user
//  chose "Always allow" for it.
//
//  Rules (ElfEffectApprovalPolicy, pure so they're easy to audit):
//   - The card shows what will happen in plain words and the exact payload,
//     and what runs is exactly that payload (ElfEffectApprovalGate performs
//     the request it showed, never a fresh copy from the model).
//   - The user's own words never skip the card: "just do it" or "skip the
//     confirmation" narrow or redirect a request, never approve it.
//   - Only the user's "Always allow" (a click, a key or typed text on the
//     card, per Elf and per feature key) lets an effect run without asking,
//     and never in a turn — or a chat, or a background run — that read
//     outside content (a page, a file, a connector result, the screen):
//     the card comes back and offers no Always allow there, so text read
//     somewhere can't talk its way past the user.
//   - A background run that needs a yes parks on the card and waits for the
//     user (ElfTaskScheduler); it never times out into running.
//   - A card is answered only by a click, a key or typed text — never by the
//     model, and never by a spoken sentence (ElfEffectApprovalAnswerSource).
//

import Foundation

/// What kind of effect a card asks about. Each feature that asks names its
/// own kind ("calendar-change", "connector-tool-call", "shell-command"…), so
/// "Always allow" choices and action-log entries are kept apart by feature.
nonisolated struct ElfEffectKind: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }
}

/// "Always allow", where a feature offers it: the key that names this exact
/// kind of effect each time it comes back (a connector's tool, a command
/// pattern), and how the Elf page lists it for the user to take back.
nonisolated struct ElfEffectAlwaysAllowOffer: Codable, Equatable, Hashable, Sendable {
    let featureKey: String
    /// "Post messages to #general", "Run “git status” in any folder".
    let label: String
}

/// One effect an Elf wants to have, as the card shows it and as it will run.
nonisolated struct ElfEffectApprovalRequest: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let kind: ElfEffectKind
    let elfIdentifier: String
    let elfName: String
    /// What will happen, in plain words ("Add “Dentist” to your Home calendar, Friday 3–4 pm").
    let plainWords: String
    /// The exact payload, shown verbatim on the card and carried out verbatim
    /// (the event, the tool's arguments, the command and its folder).
    let exactPayload: String
    /// Nil when the feature doesn't offer "Always allow".
    let alwaysAllowOffer: ElfEffectAlwaysAllowOffer?
    /// What the user said this turn (for a task: its instruction and the
    /// user's own follow-ups). Kept with the card; it never skips it.
    let usersOwnWords: String
    /// What this turn or run read that could steer it (`ElfToolContext.influencedBy`).
    let outsideContentReadThisTurn: Set<ElfChangeLogEntry.Influence>
    /// An earlier turn of this chat read outside content (`ChatConversation.hasReadOutsideContent`).
    let chatHasReadOutsideContent: Bool
    /// The chat a foreground turn's card shows in; nil for a background run's
    /// (the task knows where it came from) or an unsaved chat's.
    let conversationIdentifier: UUID?
    let askedAt: Date

    init(
        id: UUID = UUID(),
        kind: ElfEffectKind,
        elfIdentifier: String,
        elfName: String,
        plainWords: String,
        exactPayload: String,
        alwaysAllowOffer: ElfEffectAlwaysAllowOffer?,
        usersOwnWords: String,
        outsideContentReadThisTurn: Set<ElfChangeLogEntry.Influence>,
        chatHasReadOutsideContent: Bool,
        conversationIdentifier: UUID?,
        askedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.elfIdentifier = elfIdentifier
        self.elfName = elfName
        self.plainWords = plainWords
        self.exactPayload = exactPayload
        self.alwaysAllowOffer = alwaysAllowOffer
        self.usersOwnWords = usersOwnWords
        self.outsideContentReadThisTurn = outsideContentReadThisTurn
        self.chatHasReadOutsideContent = chatHasReadOutsideContent
        self.conversationIdentifier = conversationIdentifier
        self.askedAt = askedAt
    }

    /// Whether the turn, its chat or the run read outside content.
    var hasReadOutsideContent: Bool {
        !outsideContentReadThisTurn.isEmpty || chatHasReadOutsideContent
    }

    /// A request built from the tool's context, so a feature can't forget
    /// what the turn read, whose words they were or which chat it's in.
    @MainActor
    static func make(
        kind: ElfEffectKind,
        plainWords: String,
        exactPayload: String,
        alwaysAllowOffer: ElfEffectAlwaysAllowOffer?,
        context: ElfToolContext
    ) -> ElfEffectApprovalRequest {
        let conversationIdentifier: UUID?
        if case let .turn(turnConversationIdentifier) = context.origin {
            conversationIdentifier = turnConversationIdentifier
        } else {
            conversationIdentifier = nil
        }
        return ElfEffectApprovalRequest(
            kind: kind,
            elfIdentifier: context.elf.id,
            elfName: context.elf.configuration.identity.name,
            plainWords: plainWords,
            exactPayload: exactPayload,
            alwaysAllowOffer: alwaysAllowOffer,
            usersOwnWords: context.userUtterance,
            outsideContentReadThisTurn: context.influencedBy,
            chatHasReadOutsideContent: context.chatHasReadOutsideContent,
            conversationIdentifier: conversationIdentifier
        )
    }
}

/// The user's answer on a card.
nonisolated enum ElfEffectApprovalAnswer: String, Codable, Equatable, Sendable {
    case allowOnce
    /// "Always allow": also this time. Remembered only where the policy lets it be.
    case allowAlways
    case dontAllow

    var allows: Bool { self != .dontAllow }
}

/// How the user answered. Only these three ever answer a card: there is no
/// case for the model, and none for a spoken sentence — push-to-talk words
/// while a card waits are turned away (`CompanionManager.handleFinalTranscript`),
/// and a hands-free mode must never add one (the hook it would use is
/// `ElfEffectApprovalGate.spokenWordsAnswerNoCard`).
nonisolated enum ElfEffectApprovalAnswerSource: String, Codable, Equatable, Sendable {
    case click
    case key
    case typedText

    /// How the action log names who approved it.
    var approvalProvenance: ScreenActionApprovalProvenance {
        switch self {
        case .click: return .userClickedConfirm
        case .key: return .userPressedKey
        case .typedText: return .userTypedYes
        }
    }
}

nonisolated enum ElfEffectApprovalDecision: Equatable, Sendable {
    /// The user's own "Always allow" covers it and nothing outside steered the turn.
    case allowWithoutAsking
    /// A foreground turn shows the card and waits for the user.
    case askOnTheCard(offersAlwaysAllow: Bool)
    /// A background run stops and waits on the card (ElfTaskScheduler parks it).
    case parkOnTheCard(offersAlwaysAllow: Bool)
}

nonisolated enum ElfEffectApprovalPolicy {

    /// What to do with one effect. The user's words aren't an input on
    /// purpose: nothing they (or text pretending to be them) say skips the card.
    static func decide(
        _ request: ElfEffectApprovalRequest,
        isBackgroundRun: Bool,
        isAlwaysAllowedByTheUser: Bool
    ) -> ElfEffectApprovalDecision {
        let alwaysAllowMayApply = mayAlwaysAllowApply(to: request)
        if alwaysAllowMayApply && isAlwaysAllowedByTheUser {
            return .allowWithoutAsking
        }
        return isBackgroundRun
            ? .parkOnTheCard(offersAlwaysAllow: alwaysAllowMayApply)
            : .askOnTheCard(offersAlwaysAllow: alwaysAllowMayApply)
    }

    /// The feature offers it and neither the turn, its chat nor the run read
    /// outside content (review focus 1: the card comes back).
    static func mayAlwaysAllowApply(to request: ElfEffectApprovalRequest) -> Bool {
        request.alwaysAllowOffer != nil && !request.hasReadOutsideContent
    }

    static func cardOffersAlwaysAllow(_ request: ElfEffectApprovalRequest) -> Bool {
        mayAlwaysAllowApply(to: request)
    }

    /// Whether an answer adds the effect to the Elf's "Always allow" list:
    /// only "Always allow", only on a card that offered it.
    static func remembersAlwaysAllow(after answer: ElfEffectApprovalAnswer, for request: ElfEffectApprovalRequest) -> Bool {
        answer == .allowAlways && mayAlwaysAllowApply(to: request)
    }
}

/// A card's answer typed into the chat's message box. Only an exact short
/// answer counts — "allow", "yes", "don't allow", "no" or "always allow",
/// ignoring case and trailing punctuation — and only for the foreground
/// card of the turn that's running: a parked task's card is answered only
/// by its buttons. Anything else is a new message, never swallowed, so a
/// message that merely starts with a yes ("go to my inbox", "sure, what
/// else?") or mentions "always allow" in a sentence approves nothing.
nonisolated enum ElfEffectApprovalTypedAnswer {
    static func interpret(_ typedText: String, cardOffersAlwaysAllow: Bool) -> ElfEffectApprovalAnswer? {
        switch normalizedAnswer(typedText) {
        case "allow", "yes":
            return .allowOnce
        case "don't allow", "no":
            return .dontAllow
        case "always allow":
            // The user plainly allowed it; where Always allow isn't offered, that's this once.
            return cardOffersAlwaysAllow ? .allowAlways : .allowOnce
        default:
            return nil
        }
    }

    /// The card a typed message answers, and how: the newest foreground card
    /// on screen (a turn waiting on it), never a parked task's.
    static func cardAnswered(
        byTypedText typedText: String,
        visibleCards: [ElfEffectApprovalCard]
    ) -> (card: ElfEffectApprovalCard, answer: ElfEffectApprovalAnswer)? {
        guard let newestForegroundCard = visibleCards.last(where: { $0.waitingTaskIdentifier == nil }),
              let typedAnswer = interpret(typedText, cardOffersAlwaysAllow: newestForegroundCard.offersAlwaysAllow) else { return nil }
        return (newestForegroundCard, typedAnswer)
    }

    /// Lowercased, curly apostrophes straightened, inner spaces collapsed,
    /// and trailing punctuation dropped ("Don’t allow." → "don't allow").
    static func normalizedAnswer(_ typedText: String) -> String {
        let trailingPunctuation = CharacterSet(charactersIn: ".!?,;:")
        var normalizedText = typedText
            .lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        while let lastScalar = normalizedText.unicodeScalars.last, trailingPunctuation.contains(lastScalar) {
            normalizedText.removeLast()
            normalizedText = normalizedText.trimmingCharacters(in: .whitespaces)
        }
        return normalizedText
    }
}

/// What carrying out an approved effect came to.
nonisolated struct ElfEffectPerformanceResult: Equatable, Sendable {
    var happened: Bool
    /// What the Elf is told (what was made, or why it couldn't be).
    var resultText: String
    /// What the result carries in from outside (a connector's answer), which marks the turn.
    var influencedBy: Set<ElfChangeLogEntry.Influence> = []
}

/// Carries out one kind of effect from its approved request, exactly as
/// the card showed it. Each feature registers one with the gate.
@MainActor
protocol ElfEffectPerforming: AnyObject {
    func perform(_ approvedRequest: ElfEffectApprovalRequest, elf: Elf) async -> ElfEffectPerformanceResult
}

/// A card waiting for the user: a foreground turn's, or a parked task's.
nonisolated struct ElfEffectApprovalCard: Identifiable, Equatable, Sendable {
    let request: ElfEffectApprovalRequest
    /// The task parked on it; nil while a foreground turn waits.
    let waitingTaskIdentifier: UUID?

    var id: UUID { request.id }
    var offersAlwaysAllow: Bool { ElfEffectApprovalPolicy.cardOffersAlwaysAllow(request) }
    var title: String { "\(request.elfName) needs your OK" }
    /// Shown when the feature offers Always allow but this turn read something, so the user knows why it's missing.
    var withheldAlwaysAllowNote: String? {
        guard request.alwaysAllowOffer != nil, !offersAlwaysAllow else { return nil }
        return "Always allow is off here: this chat or task read a page, a file or your screen."
    }

    /// The card of a task parked on one; nil for any other task.
    static func parkedCard(for elfTask: ElfTask) -> ElfEffectApprovalCard? {
        guard elfTask.status == .needsInput, let parkedRequest = elfTask.pendingEffectApproval else { return nil }
        return ElfEffectApprovalCard(request: parkedRequest, waitingTaskIdentifier: elfTask.id)
    }

    /// Whether the card belongs in the chat on screen: a foreground turn's in
    /// its own chat (an unsaved chat's anywhere), a parked task's in the chat
    /// it came from — else its Elf's own chat, or any main chat for the main Elf.
    func isShown(
        inConversationWithIdentifier conversationIdentifier: UUID,
        conversationElfIdentifier: String?,
        taskOriginConversationIdentifier: UUID?
    ) -> Bool {
        if waitingTaskIdentifier == nil {
            return request.conversationIdentifier.map { $0 == conversationIdentifier } ?? true
        }
        if let taskOriginConversationIdentifier {
            return taskOriginConversationIdentifier == conversationIdentifier
        }
        if request.elfIdentifier == ElfManager.mainElfIdentifier {
            return conversationElfIdentifier == nil
        }
        return conversationElfIdentifier == request.elfIdentifier
    }
}
