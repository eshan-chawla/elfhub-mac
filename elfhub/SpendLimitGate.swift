import Foundation

// Checks this month's spend before a paid request is sent and says, in the user's words, which limit stopped it.
// The decision itself is `SpendLimitPolicy`; this file adds up the spend, raises the notices and holds the copy.

/// The refusal for a request a spend limit stopped (or couldn't check). Every line the user can see or hear for it lives
/// here, so chat, pill, voice and Dictate say the same thing.
struct SpendLimitReachedError: LocalizedError, Equatable {
    let stopReason: SpendLimitStopReason
    /// The model a stop is for, so Switch model leads to where that model is chosen. Only `SpendLimitRouting.admitTurn`
    /// and `ProviderConfigurationStore.spendLimitCheckTellingTheUserAtAStop` set it; the gate never does, since it checks
    /// a provider, not a model.
    var stoppedConfigurationIdentifier: UUID? = nil

    /// The provider's name for a provider limit; nil for the total or an unreadable month with no provider limit.
    private var providerName: String? {
        switch stopReason {
        case .limitReached(let standing): return Self.providerName(for: standing.scope)
        case .monthSpendUnknown(let scope): return Self.providerName(for: scope)
        }
    }

    private static func providerName(for scope: SpendLimitScope) -> String? {
        switch scope {
        case .total: return nil
        case .provider(let providerIdentity): return providerIdentity.displayName
        }
    }

    /// The chat text.
    var errorDescription: String? {
        switch stopReason {
        case .limitReached(let standing):
            return Self.reachedChatTextForStoppedRequest(for: standing)
        case .monthSpendUnknown:
            return Self.unknownChatText
        }
    }

    /// "OpenAI is at its monthly spend limit ($5.00 of $5.00), so we didn't send this. Raise the limit or switch model."
    /// Each sentence is whole, so it can be translated as one.
    static func reachedChatTextForStoppedRequest(for standing: SpendLimitStanding) -> String {
        let spent = LanguageModelUsageFormatting.dollars(standing.spentDollars)
        let limit = LanguageModelUsageFormatting.dollars(standing.limitDollars)
        switch providerName(for: standing.scope) {
        case let name?:
            return String(
                localized: "\(name) is at its monthly spend limit (\(spent) of \(limit)), so we didn't send this. Raise the limit or switch model.",
                comment: "Chat message when a provider's spend limit stopped a request; values are dollars spent and the limit."
            )
        case nil:
            return String(
                localized: "Your monthly spend limit is reached (\(spent) of \(limit)), so we didn't send this. Raise the limit or switch model.",
                comment: "Chat message when the total spend limit stopped a request; values are dollars spent and the limit."
            )
        }
    }

    /// "OpenAI is at its monthly spend limit ($5.00 of $5.00). Raise the limit or switch model.", the notice's words.
    static func reachedChatTextForNotice(for standing: SpendLimitStanding) -> String {
        let spent = LanguageModelUsageFormatting.dollars(standing.spentDollars)
        let limit = LanguageModelUsageFormatting.dollars(standing.limitDollars)
        switch providerName(for: standing.scope) {
        case let name?:
            return String(
                localized: "\(name) is at its monthly spend limit (\(spent) of \(limit)). Raise the limit or switch model.",
                comment: "Chat notice when a provider reached its spend limit; values are dollars spent and the limit."
            )
        case nil:
            return String(
                localized: "Your monthly spend limit is reached (\(spent) of \(limit)). Raise the limit or switch model.",
                comment: "Chat notice when the total spend limit is reached; values are dollars spent and the limit."
            )
        }
    }

    static let unknownChatText = String(
        localized: "We couldn't read all of this month's usage, so we can't check your spend limits. Open Usage and limits to choose.",
        comment: "Chat message when this month's usage file couldn't be read."
    )

    /// Finishes "elfhub didn't …" sentences such as "…because \(shortReason)".
    // Not localized: other code builds sentences on it, some of them for the model (ScreenAgentHandover).
    var shortReason: String {
        switch (stopReason, providerName) {
        case (.limitReached, let name?): return "\(name)'s monthly spend limit is reached"
        case (.limitReached, nil): return "your monthly spend limit is reached"
        case (.monthSpendUnknown, _): return "this month's usage couldn't all be read, so spend limits can't be checked"
        }
    }

    /// `shortReason` as the start of a sentence: "Your monthly spend limit is reached", "OpenAI's monthly spend limit is reached".
    var shortReasonStartingWithACapital: String {
        shortReason.prefix(1).uppercased() + shortReason.dropFirst()
    }

    var pillText: String {
        switch (stopReason, providerName) {
        case (.limitReached, let name?):
            return String(
                localized: "\(name) is at its spend limit. Raise it in Settings.",
                comment: "Status pill when a provider's spend limit stopped a request."
            )
        case (.limitReached, nil):
            return String(
                localized: "Your monthly spend limit is reached. Raise it in Settings.",
                comment: "Status pill when the total spend limit stopped a request."
            )
        case (.monthSpendUnknown, _):
            return String(
                localized: "This month's usage couldn't be read. Open Usage and limits in Settings.",
                comment: "Status pill when this month's usage couldn't be read."
            )
        }
    }

    var spokenText: String {
        switch (stopReason, providerName) {
        case (.limitReached, let name?):
            return String(
                localized: "\(name) is at its monthly spend limit, so I didn't send that.",
                comment: "Spoken when a provider's spend limit stopped a voice request."
            )
        case (.limitReached, nil):
            return String(
                localized: "Your monthly spend limit is reached, so I didn't send that.",
                comment: "Spoken when the total spend limit stopped a voice request."
            )
        case (.monthSpendUnknown, _):
            return String(
                localized: "I couldn't check your spend limits, so I didn't send that.",
                comment: "Spoken when unreadable usage stopped a voice request."
            )
        }
    }

    /// A provider's limit names it. The total and an unreadable month have no provider to name, so they say what stopped it.
    var speechToTextRefusal: String {
        switch (stopReason, providerName) {
        case (.limitReached, let name?):
            return String(
                localized: "\(name) is at its spend limit, so speech-to-text is off. Raise it in Settings.",
                comment: "Shown when a provider's spend limit stops speech-to-text."
            )
        case (.limitReached, nil):
            return String(
                localized: "Your monthly spend limit is reached, so speech-to-text is off. Raise it in Settings.",
                comment: "Shown when the total spend limit stops speech-to-text."
            )
        case (.monthSpendUnknown, _):
            return String(
                localized: "This month's usage couldn't be read, so speech-to-text is off. Open Usage and limits in Settings.",
                comment: "Shown when unreadable usage stops speech-to-text."
            )
        }
    }

    var dictationCleanupNote: String {
        switch (stopReason, providerName) {
        case (.limitReached, let name?):
            return String(
                localized: "\(name)'s spend limit is reached. Typed as heard.",
                comment: "Dictation note: cleanup skipped at a provider's spend limit."
            )
        case (.limitReached, nil):
            return String(
                localized: "Your monthly spend limit is reached. Typed as heard.",
                comment: "Dictation note: cleanup skipped at the total spend limit."
            )
        case (.monthSpendUnknown, _):
            return String(
                localized: "This month's usage couldn't be read. Typed as heard.",
                comment: "Dictation note: cleanup skipped because usage couldn't be read."
            )
        }
    }

    var voiceSkippedPillText: String {
        switch (stopReason, providerName) {
        case (.limitReached, let name?):
            return String(
                localized: "Not spoken: \(name) is at its spend limit.",
                comment: "Status pill when the voice provider's spend limit skipped speaking."
            )
        case (.limitReached, nil):
            return String(
                localized: "Not spoken: your monthly spend limit is reached.",
                comment: "Status pill when the total spend limit skipped speaking."
            )
        case (.monthSpendUnknown, _):
            return String(
                localized: "Not spoken: this month's usage couldn't be read.",
                comment: "Status pill when unreadable usage skipped speaking."
            )
        }
    }
}

enum SpendLimitCheck: Equatable {
    case allowed
    case stopped(SpendLimitReachedError)
}

/// A heads-up shown once a month per limit and limit value: close to the limit, at it, or this month unreadable.
struct SpendLimitNotice: Equatable, Identifiable {
    enum Kind: Equatable {
        case approaching(SpendLimitStanding)
        case reached(SpendLimitStanding)
        case monthSpendUnknown(scope: SpendLimitScope)
    }

    enum Action: Equatable {
        case raiseLimit(SpendLimitScope)
        /// The main model, chosen in Settings › Models.
        case switchModel
        /// A side Elf's own model, chosen in its settings on its page: Settings › Models can't change it.
        case switchElfModel(elfIdentifier: String)
        case openUsageAndLimits
    }

    let kind: Kind
    /// "<yyyy-MM>|approaching|<scope key>|<limit, 2 decimals>", `…|reached|…`, or `<yyyy-MM>|unknown`: raising a limit
    /// changes the key, so the notice can come again at the new value.
    let id: String
    /// The side Elf whose own model a stopped turn ran on, so "Switch model" leads to that Elf; nil for the main model.
    var elfIdentifierAnsweringOnItsOwnModel: String? = nil

    /// Whole percent, nearest: $2.50 of $3 reads 83 and $2.50 of $3.10 reads 81. Never 100 before the limit is reached.
    static func percentUsed(of standing: SpendLimitStanding) -> Int {
        min(99, Int((standing.fractionUsed * 100).rounded()))
    }

    private static func providerName(for scope: SpendLimitScope) -> String? {
        switch scope {
        case .total: return nil
        case .provider(let providerIdentity): return providerIdentity.displayName
        }
    }

    var chatMessage: String {
        switch kind {
        case .approaching(let standing):
            let percent = Self.percentUsed(of: standing)
            let limit = LanguageModelUsageFormatting.dollars(standing.limitDollars)
            switch Self.providerName(for: standing.scope) {
            case let name?:
                return String(
                    localized: "\(name) has used \(percent)% of its \(limit) monthly limit.",
                    comment: "Chat notice near a provider's spend limit; values are percent and the limit."
                )
            case nil:
                return String(
                    localized: "You've used \(percent)% of your \(limit) monthly limit.",
                    comment: "Chat notice near the total spend limit; values are percent and the limit."
                )
            }
        case .reached(let standing):
            return SpendLimitReachedError.reachedChatTextForNotice(for: standing)
        case .monthSpendUnknown:
            return SpendLimitReachedError.unknownChatText
        }
    }

    var pillText: String {
        switch kind {
        case .approaching(let standing):
            let percent = Self.percentUsed(of: standing)
            switch Self.providerName(for: standing.scope) {
            case let name?:
                return String(
                    localized: "\(name) has used \(percent)% of its monthly spend limit.",
                    comment: "Status pill near a provider's spend limit."
                )
            case nil:
                return String(
                    localized: "You've used \(percent)% of your monthly spend limit.",
                    comment: "Status pill near the total spend limit."
                )
            }
        case .reached(let standing):
            return SpendLimitReachedError(stopReason: .limitReached(standing)).pillText
        case .monthSpendUnknown(let scope):
            return SpendLimitReachedError(stopReason: .monthSpendUnknown(scope: scope)).pillText
        }
    }

    var actions: [Action] {
        switch kind {
        case .approaching(let standing):
            return [.raiseLimit(standing.scope)]
        case .reached(let standing):
            let switchModelAction = elfIdentifierAnsweringOnItsOwnModel.map { Action.switchElfModel(elfIdentifier: $0) } ?? .switchModel
            return [.raiseLimit(standing.scope), switchModelAction]
        case .monthSpendUnknown:
            return [.openUsageAndLimits]
        }
    }
}

extension SpendLimitNotice {
    /// The banner for a foreground turn a limit stopped. Unlike the gate's notices it shows on every stopped turn, not
    /// once a month, so the way to raise the limit is always beside the reply that says nothing was sent. A side Elf
    /// that answered on its own model gets its own "Switch model".
    init(stoppedBy spendLimitReachedError: SpendLimitReachedError, elfIdentifierAnsweringOnItsOwnModel: String? = nil) {
        switch spendLimitReachedError.stopReason {
        case .limitReached(let standing):
            self.init(
                kind: .reached(standing),
                id: "stopped|" + standing.scope.storageKey + "|" + String(format: "%.2f", standing.limitDollars),
                elfIdentifierAnsweringOnItsOwnModel: elfIdentifierAnsweringOnItsOwnModel
            )
        case .monthSpendUnknown(let scope):
            self.init(
                kind: .monthSpendUnknown(scope: scope),
                id: "stopped|unknown|" + scope.storageKey,
                elfIdentifierAnsweringOnItsOwnModel: elfIdentifierAnsweringOnItsOwnModel
            )
        }
    }

    /// The limit the notice is about.
    var scope: SpendLimitScope {
        switch kind {
        case .approaching(let standing), .reached(let standing): return standing.scope
        case .monthSpendUnknown(let scope): return scope
        }
    }

    /// A limit reached, a stopped turn or a month that couldn't be read: requests are being stopped. Anything else is a
    /// heads-up, which never takes the place of one of these in the chat.
    var saysRequestsAreStopped: Bool {
        if case .approaching = kind { return false }
        return true
    }

    /// Whether a foreground turn let through on this provider shows the stop no longer holds: a check that let it
    /// through found its own limit, and the total when it counts toward the total, neither reached nor unreadable. A
    /// heads-up isn't outdated by it (the turn's own check may just have raised it).
    func isOutdated(byTurnAdmittedOn admittedProviderIdentity: UsageProviderIdentity, countsTowardTotal: Bool) -> Bool {
        guard saysRequestsAreStopped else { return false }
        switch scope {
        case .provider(let noticeProviderIdentity): return noticeProviderIdentity == admittedProviderIdentity
        case .total: return countsTowardTotal
        }
    }

    /// Whether the notice still describes the limits as they are: the limit it was raised for is still set, at the same
    /// value. An unreadable month isn't about a limit's value, so it holds.
    func stillHolds(underLimits limits: SpendLimits) -> Bool {
        switch kind {
        case .approaching(let standing), .reached(let standing):
            guard let currentLimitDollars = limits.limitDollars(for: standing.scope) else { return false }
            return abs(currentLimitDollars - standing.limitDollars) <= 1e-9
        case .monthSpendUnknown:
            return true
        }
    }
}

/// Adds up this calendar month's spend from both usage ledgers and decides, before a paid request, whether it may go.
///
/// Spend is what the ledgers have recorded in memory (a model request is recorded when its response or error returns; the
/// disk save is later and irrelevant), with no reservation: what was already admitted (a turn under way, a request in flight)
/// can take spend past a limit.
/// Speech and voice reports reach the speech ledger on an asynchronous main-actor hop, so a check can miss the last send
/// by one run-loop turn. That is accepted because checks happen at key-down or the start of a reply, never mid-reply.
@MainActor
final class SpendLimitGate {
    static let shared = SpendLimitGate(
        spendLimitStore: .shared,
        languageModelUsageLedger: .shared,
        speechServiceUsageLedger: .shared
    )

    /// Called when a notice is raised for the first time this month at this limit value.
    var onNotice: ((SpendLimitNotice) -> Void)?

    private let spendLimitStore: SpendLimitStore
    private let languageModelUsageLedger: LanguageModelUsageLedger
    private let speechServiceUsageLedger: SpeechServiceUsageLedger
    private let now: () -> Date
    /// Read at every check, never kept: the ledgers file each entry under `Calendar.current` as it is when recorded, and
    /// the Usage page reads it on each render, so after a time-zone change while elfhub runs all three count the same month.
    private let currentCalendar: () -> Calendar

    init(
        spendLimitStore: SpendLimitStore,
        languageModelUsageLedger: LanguageModelUsageLedger,
        speechServiceUsageLedger: SpeechServiceUsageLedger,
        now: @escaping () -> Date = Date.init,
        currentCalendar: @escaping () -> Calendar = { Calendar.current }
    ) {
        self.spendLimitStore = spendLimitStore
        self.languageModelUsageLedger = languageModelUsageLedger
        self.speechServiceUsageLedger = speechServiceUsageLedger
        self.now = now
        self.currentCalendar = currentCalendar
    }

    /// This month's paid spend. Providers that are always free or that the user marked free are left out of the map and
    /// the total; an item with no known price adds nothing. Unknown while a ledger holds usage this build couldn't read,
    /// until the user chose to count from what's readable.
    func monthSpend() -> MonthSpend {
        monthSpend(at: now(), calendar: currentCalendar())
    }

    private func monthSpend(at currentDate: Date, calendar: Calendar) -> MonthSpend {
        let monthKey = SpendLimitMonth.monthKey(for: currentDate, calendar: calendar)
        let monthDayRange = SpendLimitMonth.dayRange(ofMonthContaining: currentDate, calendar: calendar)

        let spendItems = languageModelUsageLedger.spendItems(
            userPricesByModelKey: LanguageModelUserPrices.all(in: spendLimitStore.userDefaults)
        ) + speechServiceUsageLedger.spendItems(
            userPricesByModelKey: SpeechServiceUserPrices.all(in: spendLimitStore.userDefaults)
        )
        let allDollarsByProvider = UsageSpendTotals.dollarsByProvider(
            spendItems,
            fromDay: monthDayRange.firstDay,
            throughDay: monthDayRange.lastDay
        )
        let paidDollarsByProvider = allDollarsByProvider.filter { providerIdentity, _ in
            countsTowardSpendLimits(providerIdentity)
        }

        let hasUnreadableUsage = Self.hasUnreadableUsage(
            languageModelUsageLedger: languageModelUsageLedger,
            speechServiceUsageLedger: speechServiceUsageLedger,
            monthKey: monthKey
        )
        return MonthSpend(
            dollarsByProvider: paidDollarsByProvider,
            totalDollars: UsageSpendTotals.totalDollars(of: paidDollarsByProvider),
            isUnknown: Self.isMonthSpendUnknown(
                hasUnreadableUsage: hasUnreadableUsage,
                unreadableUsageAcknowledgedMonthKey: spendLimitStore.unreadableUsageAcknowledgedMonthKey,
                monthKey: monthKey
            )
        )
    }

    /// Either ledger holds usage this build couldn't read that may belong to the month. Each ledger lists the usage folder
    /// for set-aside copies, so a caller reads this once, never per provider.
    static func hasUnreadableUsage(
        languageModelUsageLedger: LanguageModelUsageLedger,
        speechServiceUsageLedger: SpeechServiceUsageLedger,
        monthKey: String
    ) -> Bool {
        languageModelUsageLedger.hasUnreadableUsage(inMonthKey: monthKey)
            || speechServiceUsageLedger.hasUnreadableUsage(inMonthKey: monthKey)
    }

    /// The month's spend is unknown while some of its usage couldn't be read and the user hasn't chosen to count from
    /// what's readable. The gate stops limited requests on it and Usage and limits shows its banner on it, so both ask here.
    static func isMonthSpendUnknown(hasUnreadableUsage: Bool, unreadableUsageAcknowledgedMonthKey: String?, monthKey: String) -> Bool {
        hasUnreadableUsage && unreadableUsageAcknowledgedMonthKey != monthKey
    }

    /// Paid spend: not always free (the ChatGPT plan, On this Mac) and not a host the user marked free. Only this counts
    /// toward a limit or the total.
    func countsTowardSpendLimits(_ providerIdentity: UsageProviderIdentity) -> Bool {
        !providerIdentity.isAlwaysFree && !spendLimitStore.providerStorageKeysMarkedFree.contains(providerIdentity.storageKey)
    }

    /// The check before a request is sent, which raises the month's notice when it's the first to find it. A separate
    /// overload, not a defaulted parameter, so `gate.check(languageModel:)` still names it where a check is passed along.
    func check(languageModel configuration: ProviderConfiguration) -> SpendLimitCheck {
        check(languageModel: configuration, raisingNotices: true)
    }

    func check(languageModel configuration: ProviderConfiguration, raisingNotices: Bool) -> SpendLimitCheck {
        check(UsageProviderIdentity.forLanguageModel(configuration), raisingNotices: raisingNotices)
    }

    /// With `raisingNotices` false the check is quiet: it only answers, and a notice it finds is neither raised nor
    /// recorded as shown, so the next notifying check still raises it. The fallback chain checks quietly while it
    /// chooses, so a model it passes over gets no stale "reached" notice, and the model it picks still gets its heads-up.
    func check(_ providerIdentity: UsageProviderIdentity, raisingNotices: Bool = true) -> SpendLimitCheck {
        let limits = spendLimitStore.limits
        // Nothing is added up (and no usage folder listed) when no limit could apply to this provider.
        let isLimitedByProviderOrTotal = limits.limitDollars(for: .provider(providerIdentity)) != nil || limits.totalDollars != nil
        guard isLimitedByProviderOrTotal else { return .allowed }

        // The date and calendar are read once, so the notice's month and the month that was added up can't differ at
        // midnight or across a time-zone change.
        let currentDate = now()
        let calendar = currentCalendar()
        let monthKey = SpendLimitMonth.monthKey(for: currentDate, calendar: calendar)
        let decision = SpendLimitPolicy.decision(
            for: providerIdentity,
            limits: limits,
            monthSpend: monthSpend(at: currentDate, calendar: calendar),
            providerStorageKeysMarkedFree: spendLimitStore.providerStorageKeysMarkedFree
        )
        let noticeThisCheckFound: SpendLimitNotice
        let spendLimitCheck: SpendLimitCheck
        switch decision {
        case .allow:
            return .allowed
        case .approaching(let standing):
            noticeThisCheckFound = SpendLimitNotice(
                kind: .approaching(standing),
                id: Self.noticeKey(monthKey: monthKey, kindName: "approaching", standing: standing)
            )
            spendLimitCheck = .allowed
        case .stop(let stopReason):
            switch stopReason {
            case .limitReached(let standing):
                noticeThisCheckFound = SpendLimitNotice(
                    kind: .reached(standing),
                    id: Self.noticeKey(monthKey: monthKey, kindName: "reached", standing: standing)
                )
            case .monthSpendUnknown(let scope):
                noticeThisCheckFound = SpendLimitNotice(
                    kind: .monthSpendUnknown(scope: scope),
                    id: "\(monthKey)|unknown"
                )
            }
            spendLimitCheck = .stopped(SpendLimitReachedError(stopReason: stopReason))
        }
        // A quiet check leaves the notice alone entirely: not raised, not recorded as shown.
        if raisingNotices {
            raiseNoticeOnce(noticeThisCheckFound, monthKey: monthKey)
        }
        return spendLimitCheck
    }

    private static func noticeKey(monthKey: String, kindName: String, standing: SpendLimitStanding) -> String {
        monthKey + "|" + kindName + "|" + standing.scope.storageKey + "|" + String(format: "%.2f", standing.limitDollars)
    }

    private func raiseNoticeOnce(_ notice: SpendLimitNotice, monthKey: String) {
        guard !spendLimitStore.hasShownNotice(withKey: notice.id) else { return }
        // Without a handler nobody would see it, so it stays unrecorded and a later check raises it again.
        guard let onNotice else { return }
        spendLimitStore.recordNoticeShown(withKey: notice.id, monthKey: monthKey)
        onNotice(notice)
    }
}

/// Where a turn picks the model it will be sent to.
enum SpendLimitRouting {
    /// Admits a turn on the model the fallback chain chose, with the one spend-limit check that may raise a notice: on
    /// the model that answers (so its heads-up near the limit still shows), or, when every model left is at a limit, on
    /// the first of them, whose stop is phase 4's and the last resort. Every stop it throws names the model it stopped.
    static func admitTurn(
        _ selection: LanguageModelSelection,
        notifyingCheck: (ProviderConfiguration) -> SpendLimitCheck
    ) throws -> ProviderConfiguration {
        guard let answeringConfiguration = selection.answering else {
            throw LanguageModelProviderError.missingConfiguration("add a model in Settings, under Models")
        }
        // The notifying check has the last word over the chain's quiet one: a request that landed in between can stop a
        // model the chain found under its limit.
        switch notifyingCheck(answeringConfiguration) {
        case .allowed:
            return answeringConfiguration
        case .stopped(var spendLimitReachedError):
            spendLimitReachedError.stoppedConfigurationIdentifier = answeringConfiguration.id
            throw spendLimitReachedError
        }
    }
}
