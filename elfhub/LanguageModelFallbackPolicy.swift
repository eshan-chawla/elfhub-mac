//
//  LanguageModelFallbackPolicy.swift
//  elfhub
//
//  When the ChatGPT plan is the active model, which model answers the next
//  turn. The user picks a fallback model in Settings › Models; elfhub uses it
//  while the plan can't be used (signed out, plan use not allowed) and for an
//  hour after the plan hits its usage limit, then quietly tries the plan
//  again. OpenAI asks apps not to guess when a limit resets, so the hour is
//  only how often elfhub checks — it never tells the user a reset time.
//  The active model never changes: the fallback is a per-turn override.
//

import Foundation

enum LanguageModelTurnRouting {

    /// How long elfhub stays on the fallback after the plan was unavailable
    /// before trying the plan again on a new turn.
    static let chatGPTPlanRetryIntervalInSeconds: TimeInterval = 3600

    /// The model an elf answers with: its own choice (from this Mac's
    /// models) when it has one and it's ready, otherwise the main model.
    /// The ChatGPT-plan fallback then applies to whichever it is.
    static func activeConfiguration(
        mainActiveConfiguration: ProviderConfiguration?,
        elfPreferredConfiguration: ProviderConfiguration?,
        isElfPreferredConfigurationReady: Bool,
        hasReadyFallbackForChatGPTPlan: Bool = false
    ) -> ProviderConfiguration? {
        guard let elfPreferredConfiguration else { return mainActiveConfiguration }
        // An elf on the ChatGPT plan stays on it even when it can't be used
        // right now, when there's a fallback for it: the user's chosen
        // fallback answers then, not the main elf's model.
        if elfPreferredConfiguration.kind == .chatGPTPlan, hasReadyFallbackForChatGPTPlan { return elfPreferredConfiguration }
        guard isElfPreferredConfigurationReady else { return mainActiveConfiguration }
        return elfPreferredConfiguration
    }

    static func configurationForNextTurn(
        activeConfiguration: ProviderConfiguration?,
        fallbackConfiguration: ProviderConfiguration?,
        isFallbackReady: Bool,
        canUseChatGPTPlan: Bool,
        chatGPTPlanUnavailableSince: Date?,
        now: Date
    ) -> ProviderConfiguration? {
        guard let activeConfiguration else { return nil }
        guard activeConfiguration.kind == .chatGPTPlan else { return activeConfiguration }
        guard let fallbackConfiguration, isFallbackReady, fallbackConfiguration.kind != .chatGPTPlan else {
            // No usable fallback: the plan answers (or fails with a clear message).
            return activeConfiguration
        }
        guard canUseChatGPTPlan else { return fallbackConfiguration }
        if let chatGPTPlanUnavailableSince,
           now.timeIntervalSince(chatGPTPlanUnavailableSince) < chatGPTPlanRetryIntervalInSeconds {
            return fallbackConfiguration
        }
        return activeConfiguration
    }
}

/// Why the ChatGPT plan is paused for an hour. Only problems that won't
/// clear in a moment pause it; a brief outage or a sign-in problem moves
/// just that one turn to the fallback.
enum ChatGPTPlanUnavailableReason: String, Codable {
    case usageLimitReached
    case notEligible
}

/// A turn that moved from the model the user chose to one of their fallbacks: which models, why, and whether the
/// fallback can still see the screen. The names are the models' display names, as the user sees them in Settings.
struct LanguageModelFallbackSwitch: Equatable {
    let originalConfigurationIdentifier: UUID
    let fallbackConfigurationIdentifier: UUID
    let originalModelName: String
    let originalIsChatGPTPlan: Bool
    let fallbackModelName: String
    let originalSeesScreen: Bool
    let fallbackSeesScreen: Bool
    let reason: LanguageModelFallbackReason
    /// The original failed partway through the turn, so the fallback starts the reply again.
    let happenedMidTurn: Bool
}

// In an extension, so the memberwise initializer stays for tests.
extension LanguageModelFallbackSwitch {
    init(
        original: ProviderConfiguration,
        fallback: ProviderConfiguration,
        reason: LanguageModelFallbackReason,
        happenedMidTurn: Bool
    ) {
        self.init(
            originalConfigurationIdentifier: original.id,
            fallbackConfigurationIdentifier: fallback.id,
            originalModelName: original.displayName,
            originalIsChatGPTPlan: original.kind == .chatGPTPlan,
            fallbackModelName: fallback.displayName,
            originalSeesScreen: original.supportsVision,
            fallbackSeesScreen: fallback.supportsVision,
            reason: reason,
            happenedMidTurn: happenedMidTurn
        )
    }

    /// The original as the notices name it: always "ChatGPT plan" for the plan, whatever its row is called.
    var originalNameInNotices: String {
        originalIsChatGPTPlan ? "ChatGPT plan" : originalModelName
    }

    /// Said only when the user loses something: the original could see the screen and the fallback can't.
    var fallbackCantSeeTheScreen: Bool {
        originalSeesScreen && !fallbackSeesScreen
    }
}

/// Where a switch notice's button leads: the place that fixes the cause.
enum LanguageModelSwitchNoticeAction: Equatable {
    /// ChatGPT's own usage settings, in the browser.
    case manageChatGPTUsage
    /// Settings › Providers & keys.
    case fixKey
    /// The ChatGPT plan's panel in Settings › Models.
    case signInToChatGPT
    /// The spend-limit banner's own action for that limit.
    case spendLimit(SpendLimitNotice.Action)
    /// Settings › Models, where a fallback's cloud tick is.
    case openModelSettings
}

/// What elfhub tells the user when a turn moves between the model they chose and a fallback (a banner above the chat
/// and a pill line): why, with which model, the fix when the user can make one, and when the original is tried again.
enum LanguageModelSwitchNotice: Equatable {
    case switchedToFallback(LanguageModelFallbackSwitch)
    case returnedToOriginal(modelName: String, isChatGPTPlan: Bool)
    /// The model is on this Mac or the user's network, it couldn't answer, and every fallback left is a cloud model
    /// without the tick that lets it answer for such a model. The failure's own message stands; this says where to
    /// allow them.
    case cloudFallbacksNotAllowed(originalModelName: String)

    /// The banner's sentence.
    var message: String {
        switch self {
        case .switchedToFallback(let fallbackSwitch):
            let wording = Self.wording(for: fallbackSwitch)
            let screenSentence = fallbackSwitch.fallbackCantSeeTheScreen ? " It can't see your screen." : ""
            return "\(wording.messageCause) — answering with \(fallbackSwitch.fallbackModelName)."
                + screenSentence
                + wording.messageTail
        case .returnedToOriginal(let modelName, let isChatGPTPlan):
            return isChatGPTPlan ? "Back on your ChatGPT plan." : "Back on \(modelName)."
        case .cloudFallbacksNotAllowed(let originalModelName):
            return "\(originalModelName) can't answer, and your fallbacks are cloud models it may not use."
                + " You can allow them in Settings › Models."
        }
    }

    /// The status pill's line: a lowercase sentence (names keep their capitals) with no full stop.
    var pillText: String {
        switch self {
        case .switchedToFallback(let fallbackSwitch):
            let wording = Self.wording(for: fallbackSwitch)
            let screenNote = fallbackSwitch.fallbackCantSeeTheScreen ? " (it can't see your screen)" : ""
            return "\(wording.pillCause), answering with \(fallbackSwitch.fallbackModelName)" + screenNote
        case .returnedToOriginal(let modelName, let isChatGPTPlan):
            return isChatGPTPlan ? "back on your ChatGPT plan" : "back on \(modelName)"
        case .cloudFallbacksNotAllowed(let originalModelName):
            return "\(originalModelName) can't answer, and cloud fallbacks aren't allowed for it"
        }
    }

    /// The fix the user can make for the cause, or nil when the original is simply tried again later. The pill can't
    /// hold a button (it's click-through), so the banner carries it.
    var action: LanguageModelSwitchNoticeAction? {
        switch self {
        case .switchedToFallback(let fallbackSwitch):
            switch fallbackSwitch.reason {
            case .chatGPTPlanUnavailable(.usageLimitReached):
                // The only plan problem the user can change in ChatGPT's usage settings, as OpenAI's guidelines ask.
                return .manageChatGPTUsage
            case .chatGPTPlanUnavailable(.credentialRejected), .chatGPTPlanUnavailable(.planUsageNotEnabled):
                return .signInToChatGPT
            case .keyRejected:
                return .fixKey
            case .spendLimitReached(let spendLimitReachedError):
                // Raise limit, or Open Usage & limits when this month couldn't be read: the stop banner's first button.
                let stopBannerFirstAction = SpendLimitNotice(stoppedBy: spendLimitReachedError).actions.first
                return stopBannerFirstAction.map(LanguageModelSwitchNoticeAction.spendLimit)
            case .chatGPTPlanUnavailable, .rateLimited, .outage, .notReady:
                return nil
            }
        case .returnedToOriginal:
            return nil
        case .cloudFallbacksNotAllowed:
            return .openModelSettings
        }
    }

    var actionTitle: String? {
        guard let action else { return nil }
        switch action {
        case .manageChatGPTUsage: return "Manage usage"
        case .fixKey: return "Fix key"
        case .signInToChatGPT: return "Sign in"
        case .spendLimit(.raiseLimit): return "Raise limit"
        case .spendLimit(.openUsageAndLimits): return "Open Usage & limits"
        case .spendLimit(.switchModel), .spendLimit(.switchElfModel): return "Switch model"
        case .openModelSettings: return "Open Models"
        }
    }

    /// Only a switch partway through a turn starts the reply again on the fallback; one at the start of a turn, a
    /// return and a cloud notice leave the reply as it is.
    var restartsTheReply: Bool {
        guard case .switchedToFallback(let fallbackSwitch) = self else { return false }
        return fallbackSwitch.happenedMidTurn
    }

    /// The three pieces a switch's sentences are made of, by its cause. `messageTail` starts with a space, or is empty.
    private static func wording(
        for fallbackSwitch: LanguageModelFallbackSwitch
    ) -> (messageCause: String, messageTail: String, pillCause: String) {
        let originalName = fallbackSwitch.originalNameInNotices
        switch fallbackSwitch.reason {
        case .chatGPTPlanUnavailable(let planUsageError):
            switch planUsageError {
            case .usageLimitReached:
                return (
                    "Your ChatGPT plan's usage limit is reached",
                    " elfhub will try ChatGPT again in about an hour.",
                    "your ChatGPT plan's limit is reached"
                )
            case .notEligible:
                return (
                    "Your ChatGPT plan can't be used here",
                    " elfhub will try ChatGPT again in about an hour.",
                    "your ChatGPT plan can't be used here"
                )
            case .usageTemporarilyUnavailable:
                return (
                    "Your ChatGPT plan isn't available right now",
                    " elfhub will try ChatGPT again in a few minutes.",
                    "your ChatGPT plan isn't available"
                )
            case .credentialRejected, .planUsageNotEnabled:
                return (
                    "Your ChatGPT sign-in needs attention in Settings",
                    " elfhub will use ChatGPT again after you sign in.",
                    "your ChatGPT sign-in needs attention"
                )
            case .unsupportedCapability, .requestNotAuthorized:
                // Never a reason to switch (`switchesToFallbackModel` is false); worded only so every case has words.
                return (
                    "Your ChatGPT plan couldn't answer",
                    " elfhub will try ChatGPT again on your next message.",
                    "your ChatGPT plan couldn't answer"
                )
            }
        case .rateLimited:
            return (
                "\(originalName) has had too many requests for now",
                " elfhub will try \(originalName) again in a few minutes.",
                "\(originalName) has had too many requests"
            )
        case .outage(.offline):
            // This Mac, not the model's service: the next message tries the original again.
            return (
                "This Mac seems to be offline",
                " elfhub will try \(originalName) again on your next message.",
                "this Mac seems to be offline"
            )
        case .outage:
            return (
                "\(originalName) isn't answering right now",
                " elfhub will try \(originalName) again in a few minutes.",
                "\(originalName) isn't answering"
            )
        case .keyRejected:
            return (
                "\(originalName) didn't accept its key",
                " Fix the key in Settings › Providers & keys.",
                "\(originalName) didn't accept its key"
            )
        case .spendLimitReached(let spendLimitReachedError):
            let shortReason = spendLimitReachedError.shortReason
            let messageTail: String
            switch spendLimitReachedError.stopReason {
            case .limitReached:
                messageTail = " elfhub will use \(originalName) again when you raise the limit or the month ends."
            case .monthSpendUnknown:
                messageTail = " Open Usage & limits to choose."
            }
            return (shortReason.prefix(1).uppercased() + shortReason.dropFirst(), messageTail, shortReason)
        case .notReady:
            return ("\(originalName) isn't set up", "", "\(originalName) isn't set up")
        }
    }
}

/// Which switches the user has been told about, so each is told once per (model they chose, fallback, kind of cause)
/// until the model they chose answers again, and then "Back on …" is said once. Passing over a model that isn't set
/// up is quiet. Kept in memory only: a relaunch tells again.
struct LanguageModelSwitchAnnouncements: Equatable {
    private struct ToldSwitch: Hashable {
        let originalConfigurationIdentifier: UUID
        let fallbackConfigurationIdentifier: UUID
        let reasonKind: LanguageModelFallbackReasonKind
    }

    private var toldSwitches: Set<ToldSwitch> = []
    private var originalConfigurationIdentifiersToldCloudFallbacksAreNotAllowed: Set<UUID> = []

    /// The notice for a switch, or nil when the user has already been told this one or the original isn't set up.
    mutating func notice(for fallbackSwitch: LanguageModelFallbackSwitch) -> LanguageModelSwitchNotice? {
        let toldSwitch = ToldSwitch(
            originalConfigurationIdentifier: fallbackSwitch.originalConfigurationIdentifier,
            fallbackConfigurationIdentifier: fallbackSwitch.fallbackConfigurationIdentifier,
            reasonKind: fallbackSwitch.reason.kind
        )
        if fallbackSwitch.happenedMidTurn {
            // The reply starts again on another model, so the user is always told why. Recorded, so the next turn,
            // which starts on the same fallback, doesn't say it again.
            toldSwitches.insert(toldSwitch)
            return .switchedToFallback(fallbackSwitch)
        }
        // A model with no key, or a plan that's signed out, is passed over quietly, as a signed-out plan always was:
        // Settings › Models already says it needs setting up.
        if fallbackSwitch.reason.kind == .notReady { return nil }
        guard toldSwitches.insert(toldSwitch).inserted else { return nil }
        return .switchedToFallback(fallbackSwitch)
    }

    /// The original answered a turn: what was told about it is forgotten, so a new failure is told again. "Back on …"
    /// only when the user was told a turn moved off it; a cloud notice moved nothing, so it has nothing to be back on.
    mutating func noticeWhenOriginalAnswered(_ original: ProviderConfiguration) -> LanguageModelSwitchNotice? {
        originalConfigurationIdentifiersToldCloudFallbacksAreNotAllowed.remove(original.id)
        let switchesAwayFromOriginal = toldSwitches.filter { toldSwitch in
            toldSwitch.originalConfigurationIdentifier == original.id
        }
        guard !switchesAwayFromOriginal.isEmpty else { return nil }
        toldSwitches.subtract(switchesAwayFromOriginal)
        return .returnedToOriginal(modelName: original.displayName, isChatGPTPlan: original.kind == .chatGPTPlan)
    }

    /// Nothing could answer for a private model but cloud fallbacks without the tick: told once per model until it
    /// answers again.
    mutating func noticeWhenOnlyCloudFallbacksWereLeft(original: ProviderConfiguration) -> LanguageModelSwitchNotice? {
        guard originalConfigurationIdentifiersToldCloudFallbacksAreNotAllowed.insert(original.id).inserted else { return nil }
        return .cloudFallbacksNotAllowed(originalModelName: original.displayName)
    }
}

/// A switch notice tied to the chat whose turn switched, so it shows only
/// there and not in whichever chat happens to be open.
struct LanguageModelSwitchChatNotice: Equatable {
    let switchNotice: LanguageModelSwitchNotice
    let conversationIdentifier: UUID

    func isShown(inConversationWithIdentifier activeConversationIdentifier: UUID) -> Bool {
        activeConversationIdentifier == conversationIdentifier
    }
}
