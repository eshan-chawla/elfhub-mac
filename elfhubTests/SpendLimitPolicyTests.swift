import Foundation
import Testing
@testable import elfhub

private let openAI = UsageProviderIdentity.service(.openAI)
private let anthropic = UsageProviderIdentity.service(.anthropic)
private let xAI = UsageProviderIdentity.service(.xAI)

private func spend(_ dollarsByProvider: [UsageProviderIdentity: Double], isUnknown: Bool = false) -> MonthSpend {
    MonthSpend(dollarsByProvider: dollarsByProvider, totalDollars: dollarsByProvider.values.reduce(0, +), isUnknown: isUnknown)
}

struct SpendLimitPolicyTests {

    @Test func aProviderAtItsLimitStops() {
        let limits = SpendLimits(dollarsByProviderStorageKey: [openAI.storageKey: 5], totalDollars: nil)
        #expect(SpendLimitPolicy.decision(for: openAI, limits: limits, monthSpend: spend([openAI: 5.0]), providerStorageKeysMarkedFree: [])
            == .stop(.limitReached(SpendLimitStanding(scope: .provider(openAI), spentDollars: 5, limitDollars: 5))))
    }

    @Test func eightyPercentIsTheFirstApproachingAmount() {
        let limits = SpendLimits(dollarsByProviderStorageKey: [openAI.storageKey: 5], totalDollars: nil)
        #expect(SpendLimitPolicy.decision(for: openAI, limits: limits, monthSpend: spend([openAI: 3.99]), providerStorageKeysMarkedFree: []) == .allow)
        #expect(SpendLimitPolicy.decision(for: openAI, limits: limits, monthSpend: spend([openAI: 4.0]), providerStorageKeysMarkedFree: [])
            == .approaching(SpendLimitStanding(scope: .provider(openAI), spentDollars: 4, limitDollars: 5)))
        // 4.99 is still allowed: the request that crosses the limit is the one already admitted.
        if case .stop = SpendLimitPolicy.decision(for: openAI, limits: limits, monthSpend: spend([openAI: 4.99]), providerStorageKeysMarkedFree: []) {
            Issue.record("4.99 of 5 must not stop")
        }
    }

    @Test func theLimitBoundaryToleratesRoundingOnBothSides() {
        // 3 × 0.8 is 2.4000000000000004 in binary, so $2.40 of $3 once read as 79.999…% and wasn't approaching.
        #expect(SpendLimitPolicy.isApproaching(spent: 2.4, limit: 3))
        #expect(!SpendLimitPolicy.hasReached(spent: 2.4, limit: 3))
        #expect(!SpendLimitPolicy.isApproaching(spent: 2.39, limit: 3))
        #expect(SpendLimitPolicy.hasReached(spent: 5, limit: 5))
        #expect(!SpendLimitPolicy.isApproaching(spent: 5, limit: 5))
        // A sum that lands a rounding error under the limit is at it.
        #expect(SpendLimitPolicy.hasReached(spent: 4.999_999_999_999_999, limit: 5))
        #expect(!SpendLimitPolicy.hasReached(spent: 4.99, limit: 5))

        let limits = SpendLimits(dollarsByProviderStorageKey: [openAI.storageKey: 3], totalDollars: nil)
        #expect(SpendLimitPolicy.decision(for: openAI, limits: limits, monthSpend: spend([openAI: 2.4]), providerStorageKeysMarkedFree: [])
            == .approaching(SpendLimitStanding(scope: .provider(openAI), spentDollars: 2.4, limitDollars: 3)))
        let fiveDollarLimits = SpendLimits(dollarsByProviderStorageKey: [openAI.storageKey: 5], totalDollars: nil)
        #expect(SpendLimitPolicy.decision(for: openAI, limits: fiveDollarLimits, monthSpend: spend([openAI: 4.999_999_999_999_999]),
                                          providerStorageKeysMarkedFree: [])
            == .stop(.limitReached(SpendLimitStanding(scope: .provider(openAI), spentDollars: 4.999_999_999_999_999, limitDollars: 5))))
    }

    @Test func aMonthsTotalIsTheSameWhateverOrderItsProvidersWereAddedIn() {
        // At 1e16 one dollar is below a Double's step, so adding the big figure first or last gives different sums.
        let bigSpender = UsageProviderIdentity.customHost("big.example.com")
        let firstOrder: [UsageProviderIdentity: Double] = [bigSpender: 1e16, openAI: 1, anthropic: 1]
        var secondOrder: [UsageProviderIdentity: Double] = [:]
        secondOrder[anthropic] = 1
        secondOrder[openAI] = 1
        secondOrder[bigSpender] = 1e16
        let sumInStorageKeyOrder = [anthropic, bigSpender, openAI]
            .sorted { $0.storageKey < $1.storageKey }
            .reduce(0.0) { runningTotal, providerIdentity in runningTotal + (firstOrder[providerIdentity] ?? 0) }
        #expect(UsageSpendTotals.totalDollars(of: firstOrder) == sumInStorageKeyOrder)
        #expect(UsageSpendTotals.totalDollars(of: secondOrder) == sumInStorageKeyOrder)
    }

    @Test func theTotalLimitStopsEveryPaidProvider() {
        let limits = SpendLimits(dollarsByProviderStorageKey: [:], totalDollars: 10)
        #expect(SpendLimitPolicy.decision(for: xAI, limits: limits, monthSpend: spend([openAI: 2, anthropic: 8]), providerStorageKeysMarkedFree: [])
            == .stop(.limitReached(SpendLimitStanding(scope: .total, spentDollars: 10, limitDollars: 10))))
    }

    @Test func theProviderLimitIsReportedBeforeTheTotal() {
        let limits = SpendLimits(dollarsByProviderStorageKey: [openAI.storageKey: 5], totalDollars: 6)
        let decision = SpendLimitPolicy.decision(for: openAI, limits: limits, monthSpend: spend([openAI: 6]), providerStorageKeysMarkedFree: [])
        #expect(decision == .stop(.limitReached(SpendLimitStanding(scope: .provider(openAI), spentDollars: 6, limitDollars: 5))))
    }

    @Test func alwaysFreeAndMarkedFreeProvidersAreNeverLimited() {
        let lanWhisper = UsageProviderIdentity.customHost("192.168.1.20")
        let limits = SpendLimits(dollarsByProviderStorageKey: [lanWhisper.storageKey: 1], totalDollars: 1)
        let overEverything = spend([openAI: 50, lanWhisper: 5], isUnknown: true)
        for freeIdentity in [UsageProviderIdentity.chatGPTPlan, .onThisMac] {
            #expect(SpendLimitPolicy.decision(for: freeIdentity, limits: limits, monthSpend: overEverything, providerStorageKeysMarkedFree: []) == .allow)
        }
        #expect(SpendLimitPolicy.decision(for: lanWhisper, limits: limits, monthSpend: overEverything,
                                          providerStorageKeysMarkedFree: [lanWhisper.storageKey]) == .allow)
    }

    @Test func anUnknownMonthStopsOnlyWhereALimitApplies() {
        let limits = SpendLimits(dollarsByProviderStorageKey: [openAI.storageKey: 5], totalDollars: nil)
        let unknown = spend([:], isUnknown: true)
        #expect(SpendLimitPolicy.decision(for: openAI, limits: limits, monthSpend: unknown, providerStorageKeysMarkedFree: [])
            == .stop(.monthSpendUnknown(scope: .provider(openAI))))
        #expect(SpendLimitPolicy.decision(for: anthropic, limits: limits, monthSpend: unknown, providerStorageKeysMarkedFree: []) == .allow)
        #expect(SpendLimitPolicy.decision(for: anthropic, limits: SpendLimits(dollarsByProviderStorageKey: [:], totalDollars: nil),
                                          monthSpend: unknown, providerStorageKeysMarkedFree: []) == .allow)
    }

    @Test func anUnknownMonthUnderOnlyATotalLimitNamesTheTotal() {
        let limits = SpendLimits(dollarsByProviderStorageKey: [:], totalDollars: 10)
        #expect(SpendLimitPolicy.decision(for: anthropic, limits: limits, monthSpend: spend([:], isUnknown: true), providerStorageKeysMarkedFree: [])
            == .stop(.monthSpendUnknown(scope: .total)))
    }

    @Test func theHighestFractionIsTheNoticeAndATieGoesToTheProvider() {
        let limits = SpendLimits(dollarsByProviderStorageKey: [openAI.storageKey: 5], totalDollars: 10)
        // Provider at 4 of 5 (0.8) and total at 8 of 10 (0.8): the provider is named.
        let tie = SpendLimitPolicy.decision(for: openAI, limits: limits, monthSpend: spend([openAI: 4, anthropic: 4]), providerStorageKeysMarkedFree: [])
        #expect(tie == .approaching(SpendLimitStanding(scope: .provider(openAI), spentDollars: 4, limitDollars: 5)))
        // Total at 9 of 10 beats the provider at 4 of 5.
        let totalHigher = SpendLimitPolicy.decision(for: openAI, limits: limits, monthSpend: spend([openAI: 4, anthropic: 5]), providerStorageKeysMarkedFree: [])
        #expect(totalHigher == .approaching(SpendLimitStanding(scope: .total, spentDollars: 9, limitDollars: 10)))
    }

    @Test func otherCustomEndpointsAreLimitedLikeAnyPaidProvider() {
        let otherEndpoints = UsageProviderIdentity.unidentifiedCustomEndpoint
        #expect(SpendLimitPolicy.decision(for: otherEndpoints, limits: SpendLimits(dollarsByProviderStorageKey: [:], totalDollars: 3),
                                          monthSpend: spend([otherEndpoints: 3]), providerStorageKeysMarkedFree: [])
            == .stop(.limitReached(SpendLimitStanding(scope: .total, spentDollars: 3, limitDollars: 3))))
        #expect(SpendLimitPolicy.decision(for: otherEndpoints, limits: SpendLimits(dollarsByProviderStorageKey: [otherEndpoints.storageKey: 2], totalDollars: nil),
                                          monthSpend: spend([otherEndpoints: 2]), providerStorageKeysMarkedFree: [])
            == .stop(.limitReached(SpendLimitStanding(scope: .provider(otherEndpoints), spentDollars: 2, limitDollars: 2))))
    }

    @Test func monthsFollowTheLocalCalendar() throws {
        var aucklandCalendar = Calendar(identifier: .gregorian)
        aucklandCalendar.timeZone = try #require(TimeZone(identifier: "Pacific/Auckland"))  // UTC+13 in December
        let newYearsEveLate = try #require(ISO8601DateFormatter().date(from: "2026-12-31T10:30:00Z"))   // 23:30 local
        let newYearsDayEarly = try #require(ISO8601DateFormatter().date(from: "2026-12-31T11:10:00Z"))  // 00:10 local, 1 Jan
        #expect(SpendLimitMonth.monthKey(for: newYearsEveLate, calendar: aucklandCalendar) == "2026-12")
        #expect(SpendLimitMonth.monthKey(for: newYearsDayEarly, calendar: aucklandCalendar) == "2027-01")
        #expect(SpendLimitMonth.dayRange(ofMonthContaining: newYearsDayEarly, calendar: aucklandCalendar)
            == UsageDayRange(firstDay: "2027-01-01", lastDay: "2027-01-31"))
    }

    @Test func februaryEndsOnItsLastDay() {
        #expect(SpendLimitMonth.dayRange(ofMonthContaining: localNoon(year: 2027, month: 2, day: 10), calendar: .current).lastDay == "2027-02-28")
        #expect(SpendLimitMonth.dayRange(ofMonthContaining: localNoon(year: 2028, month: 2, day: 10), calendar: .current).lastDay == "2028-02-29")
    }

    @Test func lastMonthOfJanuaryIsTheDecemberBefore() {
        #expect(SpendLimitMonth.dayRange(ofMonthBefore: localNoon(year: 2027, month: 1, day: 15), calendar: .current)
            == UsageDayRange(firstDay: "2026-12-01", lastDay: "2026-12-31"))
    }

    @Test func aDayRangeContainsItsFirstAndLastDayOnly() {
        let december = UsageDayRange(firstDay: "2026-12-01", lastDay: "2026-12-31")
        #expect(december.contains("2026-12-01"))
        #expect(december.contains("2026-12-31"))
        #expect(!december.contains("2026-11-30"))
        #expect(!december.contains("2027-01-01"))
    }

    @Test func theMonthNameFollowsTheLocale() {
        let december = localNoon(year: 2026, month: 12, day: 5)
        #expect(SpendLimitMonth.monthName(for: december, calendar: .current, locale: Locale(identifier: "en_US")) == "December")
    }

    @Test func limitsKnowTheirScopesAndWhetherAnyAreSet() {
        let limits = SpendLimits(dollarsByProviderStorageKey: [openAI.storageKey: 5], totalDollars: 20)
        #expect(limits.limitDollars(for: .provider(openAI)) == 5)
        #expect(limits.limitDollars(for: .provider(anthropic)) == nil)
        #expect(limits.limitDollars(for: .total) == 20)
        #expect(!limits.isEmpty)
        #expect(SpendLimits(dollarsByProviderStorageKey: [:], totalDollars: nil).isEmpty)
        #expect(SpendLimitScope.total.storageKey == "total")
        #expect(SpendLimitScope.provider(openAI).storageKey == "provider:" + openAI.storageKey)
    }
}
