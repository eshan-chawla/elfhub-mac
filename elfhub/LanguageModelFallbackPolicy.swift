//
//  LanguageModelFallbackPolicy.swift
//  elfhub
//
//  Which model a turn starts from (an Elf's own, or the main model) and what
//  the user is told when a turn moves to one of their fallback models: why,
//  the fix when they can make one, when the first model is tried again, and
//  "Back on …" once it answers. Which model answers is the fallback chain's
//  pick (`LanguageModelFallbackChain`, through `ProviderConfigurationStore`);
//  the active model never changes.
//

import Foundation

enum LanguageModelTurnRouting {

    /// The model an elf's turn starts from: its own choice (from this Mac's
    /// models) when it has one and it's ready, otherwise the main model.
    /// The fallback list then applies to whichever it is.
    static func activeConfiguration(
        mainActiveConfiguration: ProviderConfiguration?,
        elfPreferredConfiguration: ProviderConfiguration?,
        isElfPreferredConfigurationReady: Bool,
        hasReadyFallbackEntry: Bool = false
    ) -> ProviderConfiguration? {
        guard let elfPreferredConfiguration else { return mainActiveConfiguration }
        // An elf on the ChatGPT plan stays on it even when it can't be used
        // right now, when the fallback list has a ready model: the user's
        // fallbacks answer then, not the main elf's model.
        if elfPreferredConfiguration.kind == .chatGPTPlan, hasReadyFallbackEntry { return elfPreferredConfiguration }
        guard isElfPreferredConfigurationReady else { return mainActiveConfiguration }
        return elfPreferredConfiguration
    }
}

/// A turn that moved from a model that couldn't answer to one of the user's fallbacks: which models, why, and whether
/// the fallback can still see the screen. The original is the model the turn started from, or, partway through a turn,
/// a fallback that failed in turn. The names are the models' display names, as the user sees them in Settings.
struct LanguageModelFallbackSwitch: Equatable {
    /// The model the turn started from (a side Elf's own, or the main model), which the switch is told under: only it
    /// is ever "back", so a model that was only ever a fallback is never announced as one the user returned to.
    let turnPrimaryConfigurationIdentifier: UUID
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
        turnPrimary: ProviderConfiguration,
        original: ProviderConfiguration,
        fallback: ProviderConfiguration,
        reason: LanguageModelFallbackReason,
        happenedMidTurn: Bool
    ) {
        self.init(
            turnPrimaryConfigurationIdentifier: turnPrimary.id,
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
        originalIsChatGPTPlan
            ? String(localized: "ChatGPT plan", comment: "Model switch notices: the ChatGPT plan named as the model that couldn't answer.")
            : originalModelName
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
    /// Settings › Providers and keys.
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
            let screenSentence = fallbackSwitch.fallbackCantSeeTheScreen
                ? String(
                    localized: " It can't see your screen.",
                    comment: "Model switch banner: added when the fallback model can't see the screen. Keep the leading space."
                )
                : ""
            let fallbackModelName = fallbackSwitch.fallbackModelName
            return String(
                localized: "\(wording.messageCause) — answering with \(fallbackModelName).",
                comment: "Model switch banner: why the chosen model couldn't answer, then the fallback model's name."
            )
                + screenSentence
                + wording.messageTail
        case .returnedToOriginal(let modelName, let isChatGPTPlan):
            return isChatGPTPlan
                ? String(localized: "Back on your ChatGPT plan.", comment: "Model switch banner and pill: the ChatGPT plan answers again.")
                : String(localized: "Back on \(modelName).", comment: "Model switch banner and pill: the chosen model answers again.")
        case .cloudFallbacksNotAllowed(let originalModelName):
            return String(
                localized: "\(originalModelName) can't answer, and your fallbacks are cloud models it may not use. You can allow them in Settings › Models.",
                comment: "Model switch banner: a local model failed and no cloud fallback may stand in."
            )
        }
    }

    /// The status pill's line: a sentence with a capital and a full stop.
    var pillText: String {
        switch self {
        case .switchedToFallback(let fallbackSwitch):
            let wording = Self.wording(for: fallbackSwitch)
            let pillCause = wording.pillCause
            let fallbackModelName = fallbackSwitch.fallbackModelName
            if fallbackSwitch.fallbackCantSeeTheScreen {
                return String(
                    localized: "\(pillCause), answering with \(fallbackModelName) (it can't see your screen).",
                    comment: "Status pill: why the chosen model couldn't answer, then the fallback, which can't see the screen."
                )
            }
            return String(
                localized: "\(pillCause), answering with \(fallbackModelName).",
                comment: "Status pill: why the chosen model couldn't answer, then the fallback model's name."
            )
        case .returnedToOriginal(let modelName, let isChatGPTPlan):
            return isChatGPTPlan
                ? String(localized: "Back on your ChatGPT plan.", comment: "Model switch banner and pill: the ChatGPT plan answers again.")
                : String(localized: "Back on \(modelName).", comment: "Model switch banner and pill: the chosen model answers again.")
        case .cloudFallbacksNotAllowed(let originalModelName):
            return String(
                localized: "\(originalModelName) can't answer, and cloud fallbacks aren't allowed for it.",
                comment: "Status pill: a local model failed and no cloud fallback may stand in."
            )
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
                // Raise limit, or Open Usage and limits when this month couldn't be read: the stop banner's first button.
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
        case .manageChatGPTUsage: return String(localized: "Manage usage", comment: "Model switch banner button: ChatGPT's usage settings.")
        case .fixKey: return String(localized: "Fix key", comment: "Model switch banner button: Settings › Providers and keys.")
        case .signInToChatGPT: return String(localized: "Sign in", comment: "Model switch banner button: sign in to the ChatGPT plan.")
        case .spendLimit(.raiseLimit): return String(localized: "Raise limit", comment: "Model switch banner button: raise a spend limit.")
        case .spendLimit(.openUsageAndLimits):
            return String(localized: "Open Usage and limits", comment: "Model switch banner button: opens Settings › Usage and limits.")
        case .spendLimit(.switchModel), .spendLimit(.switchElfModel):
            return String(localized: "Switch model", comment: "Model switch banner button: choose another model.")
        case .openModelSettings: return String(localized: "Open Models", comment: "Model switch banner button: opens Settings › Models.")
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
                    String(
                        localized: "Your ChatGPT plan's usage limit is reached",
                        comment: "Model switch banner and pill: why the chosen model couldn't answer."
                    ),
                    String(
                        localized: " elfhub will try ChatGPT again in about an hour.",
                        comment: "Model switch banner: when the chosen model is tried again. Keep the leading space."
                    ),
                    String(
                        localized: "Your ChatGPT plan's limit is reached",
                        comment: "Model switch banner and pill: why the chosen model couldn't answer."
                    )
                )
            case .notEligible:
                return (
                    String(
                        localized: "Your ChatGPT plan can't be used here",
                        comment: "Model switch banner and pill: why the chosen model couldn't answer."
                    ),
                    String(
                        localized: " elfhub will try ChatGPT again in about an hour.",
                        comment: "Model switch banner: when the chosen model is tried again. Keep the leading space."
                    ),
                    String(
                        localized: "Your ChatGPT plan can't be used here",
                        comment: "Model switch banner and pill: why the chosen model couldn't answer."
                    )
                )
            case .usageTemporarilyUnavailable:
                return (
                    String(
                        localized: "Your ChatGPT plan isn't available right now",
                        comment: "Model switch banner and pill: why the chosen model couldn't answer."
                    ),
                    String(
                        localized: " elfhub will try ChatGPT again in a few minutes.",
                        comment: "Model switch banner: when the chosen model is tried again. Keep the leading space."
                    ),
                    String(
                        localized: "Your ChatGPT plan isn't available",
                        comment: "Model switch banner and pill: why the chosen model couldn't answer."
                    )
                )
            case .credentialRejected, .planUsageNotEnabled:
                return (
                    String(
                        localized: "Your ChatGPT sign-in needs attention in Settings",
                        comment: "Model switch banner and pill: why the chosen model couldn't answer."
                    ),
                    String(
                        localized: " elfhub will use ChatGPT again after you sign in.",
                        comment: "Model switch banner: when the chosen model is tried again. Keep the leading space."
                    ),
                    String(
                        localized: "Your ChatGPT sign-in needs attention",
                        comment: "Model switch banner and pill: why the chosen model couldn't answer."
                    )
                )
            case .unsupportedCapability, .requestNotAuthorized:
                // Never a reason to switch (`switchesToFallbackModel` is false); worded only so every case has words.
                return (
                    String(
                        localized: "Your ChatGPT plan couldn't answer",
                        comment: "Model switch banner and pill: why the chosen model couldn't answer."
                    ),
                    String(
                        localized: " elfhub will try ChatGPT again on your next message.",
                        comment: "Model switch banner: when the chosen model is tried again. Keep the leading space."
                    ),
                    String(
                        localized: "Your ChatGPT plan couldn't answer",
                        comment: "Model switch banner and pill: why the chosen model couldn't answer."
                    )
                )
            }
        case .rateLimited:
            return (
                String(
                    localized: "\(originalName) has had too many requests for now",
                    comment: "Model switch banner and pill: why the chosen model couldn't answer."
                ),
                String(
                    localized: " elfhub will try \(originalName) again in a few minutes.",
                    comment: "Model switch banner: when the chosen model is tried again. Keep the leading space."
                ),
                String(
                    localized: "\(originalName) has had too many requests",
                    comment: "Model switch banner and pill: why the chosen model couldn't answer."
                )
            )
        case .outage(.offline):
            // This Mac, not the model's service: the next message tries the original again.
            return (
                String(
                    localized: "This Mac seems to be offline",
                    comment: "Model switch banner and pill: why the chosen model couldn't answer."
                ),
                String(
                    localized: " elfhub will try \(originalName) again on your next message.",
                    comment: "Model switch banner: when the chosen model is tried again. Keep the leading space."
                ),
                String(
                    localized: "This Mac seems to be offline",
                    comment: "Model switch banner and pill: why the chosen model couldn't answer."
                )
            )
        case .outage:
            return (
                String(
                    localized: "\(originalName) isn't answering right now",
                    comment: "Model switch banner and pill: why the chosen model couldn't answer."
                ),
                String(
                    localized: " elfhub will try \(originalName) again in a few minutes.",
                    comment: "Model switch banner: when the chosen model is tried again. Keep the leading space."
                ),
                String(
                    localized: "\(originalName) isn't answering",
                    comment: "Model switch banner and pill: why the chosen model couldn't answer."
                )
            )
        case .keyRejected:
            return (
                String(
                    localized: "\(originalName) didn't accept its key",
                    comment: "Model switch banner and pill: why the chosen model couldn't answer."
                ),
                String(
                    localized: " Fix the key in Settings › Providers and keys.",
                    comment: "Model switch banner: what to do next. Keep the leading space."
                ),
                String(
                    localized: "\(originalName) didn't accept its key",
                    comment: "Model switch banner and pill: why the chosen model couldn't answer."
                )
            )
        case .spendLimitReached(let spendLimitReachedError):
            let causeStartingWithACapital = spendLimitReachedError.shortReasonStartingWithACapital
            let messageTail: String
            switch spendLimitReachedError.stopReason {
            case .limitReached:
                messageTail = String(
                    localized: " elfhub will use \(originalName) again when you raise the limit or the month ends.",
                    comment: "Model switch banner: when the chosen model is used again. Keep the leading space."
                )
            case .monthSpendUnknown:
                messageTail = String(
                    localized: " Open Usage and limits to choose.",
                    comment: "Model switch banner: what to do next. Keep the leading space."
                )
            }
            return (causeStartingWithACapital, messageTail, causeStartingWithACapital)
        case .notReady:
            let notSetUpCause = String(
                localized: "\(originalName) isn't set up",
                comment: "Model switch banner and pill: the chosen model isn't set up."
            )
            return (notSetUpCause, "", notSetUpCause)
        }
    }
}

/// Which switches the user has been told about, so each is told once per (model the turn started from, fallback, kind
/// of cause) until that model answers a turn of its own again, and then "Back on …" is said once. A fallback answering,
/// even one a turn once moved off, is never "back". Passing over a model that isn't set up is quiet. Kept in memory
/// only: a relaunch tells again.
struct LanguageModelSwitchAnnouncements: Equatable {
    private struct ToldSwitch: Hashable {
        let turnPrimaryConfigurationIdentifier: UUID
        let fallbackConfigurationIdentifier: UUID
        let reasonKind: LanguageModelFallbackReasonKind
    }

    private var toldSwitches: Set<ToldSwitch> = []
    private var turnPrimaryConfigurationIdentifiersToldCloudFallbacksAreNotAllowed: Set<UUID> = []

    /// The notice for a switch, or nil when the user has already been told this one or the original isn't set up.
    mutating func notice(for fallbackSwitch: LanguageModelFallbackSwitch) -> LanguageModelSwitchNotice? {
        let toldSwitch = ToldSwitch(
            turnPrimaryConfigurationIdentifier: fallbackSwitch.turnPrimaryConfigurationIdentifier,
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

    /// A turn was answered. Only the model the turn started from is ever "back": a fallback answering in its place says
    /// nothing and forgets nothing, since the switch it answers for is still true (and its notice may carry the fix).
    /// When the turn's own model answers, what was told about it is forgotten, so a new failure is told again, and
    /// "Back on …" is returned when the user was told a turn moved off it — but not when this same turn restarted onto
    /// it: the notice that restart showed already says it's answering, and keeps its button. A cloud notice moved
    /// nothing, so it has nothing to be back on.
    mutating func noticeWhenTurnAnswered(
        by answeringConfiguration: ProviderConfiguration,
        turnPrimary turnPrimaryConfiguration: ProviderConfiguration,
        turnRestartedAfterAFailure: Bool
    ) -> LanguageModelSwitchNotice? {
        guard answeringConfiguration.id == turnPrimaryConfiguration.id else { return nil }
        turnPrimaryConfigurationIdentifiersToldCloudFallbacksAreNotAllowed.remove(turnPrimaryConfiguration.id)
        let switchesAwayFromTurnPrimary = toldSwitches.filter { toldSwitch in
            toldSwitch.turnPrimaryConfigurationIdentifier == turnPrimaryConfiguration.id
        }
        guard !switchesAwayFromTurnPrimary.isEmpty else { return nil }
        toldSwitches.subtract(switchesAwayFromTurnPrimary)
        guard !turnRestartedAfterAFailure else { return nil }
        return .returnedToOriginal(
            modelName: turnPrimaryConfiguration.displayName,
            isChatGPTPlan: turnPrimaryConfiguration.kind == .chatGPTPlan
        )
    }

    /// Nothing could answer for a private model but cloud fallbacks without the tick: told once per model the turn
    /// started from (the one the tick is judged against) until it answers a turn again.
    mutating func noticeWhenOnlyCloudFallbacksWereLeft(
        turnPrimary turnPrimaryConfiguration: ProviderConfiguration
    ) -> LanguageModelSwitchNotice? {
        guard turnPrimaryConfigurationIdentifiersToldCloudFallbacksAreNotAllowed.insert(turnPrimaryConfiguration.id).inserted else {
            return nil
        }
        return .cloudFallbacksNotAllowed(originalModelName: turnPrimaryConfiguration.displayName)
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
