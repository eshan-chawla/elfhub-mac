import Foundation

// The one place that decides what "at the limit" means, so every check before a request and the Usage page agree.
// Pure: no stores, no clocks, no UI. Callers hand in the limits, this month's spend and the hosts the user marked free.

/// What a monthly limit applies to: one provider, or everything paid together.
enum SpendLimitScope: Hashable {
    case provider(UsageProviderIdentity)
    case total

    var storageKey: String {
        switch self {
        case .total: return "total"
        case .provider(let providerIdentity): return "provider:" + providerIdentity.storageKey
        }
    }
}

/// The monthly limits the user set, in dollars.
struct SpendLimits: Equatable {
    /// Keyed by `UsageProviderIdentity.storageKey` (a struct key would encode as an array in JSON).
    var dollarsByProviderStorageKey: [String: Double]
    var totalDollars: Double?

    func limitDollars(for scope: SpendLimitScope) -> Double? {
        switch scope {
        case .total: return totalDollars
        case .provider(let providerIdentity): return dollarsByProviderStorageKey[providerIdentity.storageKey]
        }
    }

    var isEmpty: Bool {
        dollarsByProviderStorageKey.isEmpty && totalDollars == nil
    }
}

/// What this calendar month has cost so far, from both usage ledgers.
struct MonthSpend: Equatable {
    var dollarsByProvider: [UsageProviderIdentity: Double]
    var totalDollars: Double
    /// True when a usage file holds entries this build can't read, so the real spend can't be stated.
    var isUnknown: Bool

    func spentDollars(for scope: SpendLimitScope) -> Double {
        switch scope {
        case .total: return totalDollars
        case .provider(let providerIdentity): return dollarsByProvider[providerIdentity] ?? 0
        }
    }
}

/// How far one limit has been used.
struct SpendLimitStanding: Equatable {
    var scope: SpendLimitScope
    var spentDollars: Double
    var limitDollars: Double

    /// A limit of zero or less counts as fully used rather than dividing by zero.
    var fractionUsed: Double {
        limitDollars > 0 ? spentDollars / limitDollars : 1
    }
}

enum SpendLimitStopReason: Equatable {
    case limitReached(SpendLimitStanding)
    /// A limit applies but this month's spend can't be read, so elfhub can't tell whether it was reached.
    case monthSpendUnknown(scope: SpendLimitScope)
}

enum SpendLimitDecision: Equatable {
    case allow
    case approaching(SpendLimitStanding)
    case stop(SpendLimitStopReason)
}

enum SpendLimitPolicy {
    /// The share of a limit at which the user is told they're getting close.
    static let approachingFraction = 0.8

    static func decision(
        for providerIdentity: UsageProviderIdentity,
        limits: SpendLimits,
        monthSpend: MonthSpend,
        providerStorageKeysMarkedFree: Set<String>
    ) -> SpendLimitDecision {
        if providerIdentity.isAlwaysFree || providerStorageKeysMarkedFree.contains(providerIdentity.storageKey) {
            return .allow
        }

        let providerScope = SpendLimitScope.provider(providerIdentity)
        let providerLimitDollars = limits.limitDollars(for: providerScope)
        let totalLimitDollars = limits.limitDollars(for: .total)
        if providerLimitDollars == nil && totalLimitDollars == nil {
            return .allow
        }

        if monthSpend.isUnknown {
            return .stop(.monthSpendUnknown(scope: providerLimitDollars != nil ? providerScope : .total))
        }

        // Provider first, so a request reaching both limits is told about the narrower one.
        var standings: [SpendLimitStanding] = []
        if let providerLimitDollars {
            standings.append(SpendLimitStanding(
                scope: providerScope,
                spentDollars: monthSpend.spentDollars(for: providerScope),
                limitDollars: providerLimitDollars
            ))
        }
        if let totalLimitDollars {
            standings.append(SpendLimitStanding(
                scope: .total,
                spentDollars: monthSpend.spentDollars(for: .total),
                limitDollars: totalLimitDollars
            ))
        }

        if let reachedStanding = standings.first(where: { $0.spentDollars >= $0.limitDollars }) {
            return .stop(.limitReached(reachedStanding))
        }

        // Only a strictly higher fraction replaces the leader, so a tie keeps the provider.
        var mostUsedStanding: SpendLimitStanding?
        for standing in standings where standing.fractionUsed > (mostUsedStanding?.fractionUsed ?? -1) {
            mostUsedStanding = standing
        }
        if let mostUsedStanding, mostUsedStanding.fractionUsed >= approachingFraction {
            return .approaching(mostUsedStanding)
        }
        return .allow
    }
}

/// An inclusive span of local days, as `yyyy-MM-dd` strings (which sort the same as the dates they name).
struct UsageDayRange: Equatable {
    var firstDay: String
    var lastDay: String

    func contains(_ day: String) -> Bool {
        day >= firstDay && day <= lastDay
    }
}

/// Spend limits count local calendar months, the same days the usage ledgers file entries under.
enum SpendLimitMonth {
    /// "yyyy-MM"
    static func monthKey(for date: Date, calendar: Calendar) -> String {
        String(LanguageModelUsageLedger.dayString(for: date, calendar: calendar).prefix(7))
    }

    static func dayRange(ofMonthContaining date: Date, calendar: Calendar) -> UsageDayRange {
        guard let monthInterval = calendar.dateInterval(of: .month, for: date) else {
            let dayString = LanguageModelUsageLedger.dayString(for: date, calendar: calendar)
            return UsageDayRange(firstDay: dayString, lastDay: dayString)
        }
        // The interval ends at the start of the next month; a moment earlier is the month's last day.
        let lastMomentOfMonth = monthInterval.end.addingTimeInterval(-1)
        return UsageDayRange(
            firstDay: LanguageModelUsageLedger.dayString(for: monthInterval.start, calendar: calendar),
            lastDay: LanguageModelUsageLedger.dayString(for: lastMomentOfMonth, calendar: calendar)
        )
    }

    static func dayRange(ofMonthBefore date: Date, calendar: Calendar) -> UsageDayRange {
        guard let currentMonthInterval = calendar.dateInterval(of: .month, for: date) else {
            return dayRange(ofMonthContaining: date, calendar: calendar)
        }
        return dayRange(ofMonthContaining: currentMonthInterval.start.addingTimeInterval(-1), calendar: calendar)
    }

    /// "December", in the user's language.
    static func monthName(for date: Date, calendar: Calendar, locale: Locale) -> String {
        let monthNameFormatter = DateFormatter()
        monthNameFormatter.calendar = calendar
        monthNameFormatter.timeZone = calendar.timeZone
        monthNameFormatter.locale = locale
        monthNameFormatter.dateFormat = "LLLL"
        return monthNameFormatter.string(from: date)
    }
}
