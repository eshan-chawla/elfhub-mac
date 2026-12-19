import Foundation

// The data behind Settings › Usage and limits, as plain values: what each provider cost in a chosen period, in which models,
// which of that use had no price, and the stacked chart's bars. Pure: no ledgers, stores or clocks are read here, the page
// hands in the entries and settings once per render, so a view body never adds up a month per row.
// The costing is the same as `SpendLimitGate.monthSpend()`: an unpriced entry adds nothing, and an always-free or
// marked-free provider counts $0, so a card's month dollars equal what the gate checks its limit against.

/// The spans the Usage page can show.
enum UsagePeriod: String, CaseIterable, Identifiable {
    case thisMonth
    case lastMonth
    case lastSevenDays
    case today
    case allTime

    var id: String { rawValue }

    var title: String {
        switch self {
        case .thisMonth: return String(localized: "This month", comment: "Settings › Usage and limits: period picker.")
        case .lastMonth: return String(localized: "Last month", comment: "Settings › Usage and limits: period picker.")
        case .lastSevenDays: return String(localized: "7 days", comment: "Settings › Usage and limits: period picker, the last seven days.")
        case .today: return String(localized: "Today", comment: "Settings › Usage and limits: period picker.")
        case .allTime: return String(localized: "All time", comment: "Settings › Usage and limits: period picker.")
        }
    }

    /// The local days the period covers, or nil for all time. This month ends today.
    func dayRange(today: Date, calendar: Calendar) -> UsageDayRange? {
        let todayString = LanguageModelUsageLedger.dayString(for: today, calendar: calendar)
        switch self {
        case .thisMonth:
            let monthDayRange = SpendLimitMonth.dayRange(ofMonthContaining: today, calendar: calendar)
            return UsageDayRange(firstDay: monthDayRange.firstDay, lastDay: todayString)
        case .lastMonth:
            return SpendLimitMonth.dayRange(ofMonthBefore: today, calendar: calendar)
        case .lastSevenDays:
            let sixDaysAgo = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: today)) ?? today
            return UsageDayRange(
                firstDay: LanguageModelUsageLedger.dayString(for: sixDaysAgo, calendar: calendar),
                lastDay: todayString
            )
        case .today:
            return UsageDayRange(firstDay: todayString, lastDay: todayString)
        case .allTime:
            return nil
        }
    }
}

struct UsageMonthHeader: Equatable {
    var monthName: String
    var spentDollars: Double
    var totalLimitDollars: Double?
    /// This month's usage can't all be read, so the dollars are not the whole truth.
    var isUnknown: Bool
}

struct UsageModelRow: Equatable, Identifiable {
    enum Kind: String, Equatable {
        case languageModel
        case speechToText
        case voice
    }

    var kind: Kind
    var modelKey: String
    var title: String
    /// "1.2M tokens · 340 requests", "12 min of audio" or "48k characters".
    var unitsText: String
    /// Nil when some of this model's use has no price, and none of it does. A free provider's rows read $0.
    var costInDollars: Double?
    /// Whether the row still has use without a price, which the dollars leave out.
    var hasUnpricedUse: Bool
    /// A paid provider's model the price list doesn't have: the user can give it a price, or change the one they gave.
    var canSetPrice: Bool

    var id: String { kind.rawValue + "|" + modelKey }
}

struct UsageProviderCard: Equatable, Identifiable {
    var providerIdentity: UsageProviderIdentity
    var periodDollars: Double
    /// What the gate checks the provider's limit against, whatever the period shown.
    var monthDollars: Double
    /// Nil for a free provider: the gate never limits it, so a limit stored for it is not shown.
    var monthLimitDollars: Double?
    var isAlwaysFree: Bool
    var isMarkedFree: Bool
    var canBeMarkedFree: Bool
    var canSetLimit: Bool
    var rows: [UsageModelRow]
    /// Requests whose provider sent no token counts (a stopped reply can miss them); 0 for a free provider.
    var requestsWithoutTokenCounts: Int
    var unpricedRowCount: Int
    /// This month's use with no price is left out of the dollars, and a limit applies, so the limit may be reached later
    /// than it should. Limits count the month, so this follows this month's use whichever period is shown.
    var showsNotCountedWarning: Bool
    /// The provider's colour in the chart, so its card reads as the chart's table: its slot, Other for a paid provider
    /// past the fourth, nil for a free provider or one that never cost anything (it is never charted).
    var chartSeries: UsageChartSeries?

    var id: String { providerIdentity.storageKey }
    var isFree: Bool { isAlwaysFree || isMarkedFree }
}

/// One kind of work (chats, screen work, …) and what it used, over every language model in the period (speech-to-text and
/// voices aren't split by kind of work). A free provider's use adds requests and tokens but no dollars.
struct UsageKindOfWorkRow: Equatable, Identifiable {
    var category: LanguageModelUsageCategory
    var totals: LanguageModelUsageTotals
    var id: String { category.rawValue }
}

enum UsageChartSeries: Hashable {
    /// `colorSlot` is 1…`UsageChartColorSlots.slotCount`.
    case provider(UsageProviderIdentity, colorSlot: Int)
    case other
}

struct UsageChartBar: Equatable {
    /// A day ("yyyy-MM-dd"), or a month's first day for All time.
    var bucketStartDay: String
    var series: UsageChartSeries
    var dollars: Double
}

struct UsageChartModel: Equatable {
    enum Bucket: Equatable {
        case day
        case month
    }

    var bucket: Bucket
    var bars: [UsageChartBar]
    /// The series present, in colour order with Other last.
    var series: [UsageChartSeries]
}

/// Chart colours follow each provider's all-time spend rank, so switching the period never repaints a provider.
enum UsageChartColorSlots {
    static let slotCount = 4

    /// The four highest all-time spenders get slots 1–4 (ties by storage key); the rest are charted as Other.
    static func slots(allTimeDollarsByProvider: [UsageProviderIdentity: Double]) -> [UsageProviderIdentity: Int] {
        let rankedProviders = allTimeDollarsByProvider
            .filter { $0.value > 0 }
            .sorted { firstEntry, secondEntry in
                if firstEntry.value != secondEntry.value { return firstEntry.value > secondEntry.value }
                return firstEntry.key.storageKey < secondEntry.key.storageKey
            }
            .prefix(slotCount)
        var slotsByProvider: [UsageProviderIdentity: Int] = [:]
        for (rankIndex, rankedProvider) in rankedProviders.enumerated() {
            slotsByProvider[rankedProvider.key] = rankIndex + 1
        }
        return slotsByProvider
    }
}

struct UsagePageModel: Equatable {
    var monthHeader: UsageMonthHeader
    var providerCards: [UsageProviderCard]
    var chart: UsageChartModel?
    var kindsOfWork: [UsageKindOfWorkRow]

    /// One entry from either ledger, costed the way the spend limits cost it.
    private struct CostedUse {
        var day: String
        var providerIdentity: UsageProviderIdentity
        var kind: UsageModelRow.Kind
        var modelKey: String
        var title: String
        var tokens = 0
        var requests = 0
        var requestsWithoutTokenCounts = 0
        var audioSeconds = 0.0
        var characters = 0
        /// Nil: no price from the list or the user.
        var costInDollars: Double?
        /// The price list didn't have this model, so the user's own price (if any) was used.
        var isMissingFromPriceList: Bool
    }

    private struct RowAccumulator {
        var first: CostedUse
        var tokens = 0
        var requests = 0
        var audioSeconds = 0.0
        var characters = 0
        var pricedDollars = 0.0
        var hasPricedUse = false
        var hasUnpricedUse = false
        var isMissingFromPriceList = false
    }

    static func build(
        languageModelEntries: [LanguageModelUsageEntry],
        speechEntries: [SpeechServiceUsageEntry],
        period: UsagePeriod,
        today: Date,
        calendar: Calendar,
        limits: SpendLimits,
        providerStorageKeysMarkedFree: Set<String>,
        languageModelUserPrices: [String: LanguageModelTokenPrices],
        speechServiceUserPrices: [String: Double],
        isMonthSpendUnknown: Bool,
        locale: Locale
    ) -> UsagePageModel {
        let periodDayRange = period.dayRange(today: today, calendar: calendar)
        let monthDayRange = SpendLimitMonth.dayRange(ofMonthContaining: today, calendar: calendar)
        func isFree(_ providerIdentity: UsageProviderIdentity) -> Bool {
            providerIdentity.isAlwaysFree || providerStorageKeysMarkedFree.contains(providerIdentity.storageKey)
        }

        var allUse: [CostedUse] = []
        allUse.reserveCapacity(languageModelEntries.count + speechEntries.count)
        for entry in languageModelEntries {
            let (pricedTotals, isUnpriced) = entry.totalsApplyingUserPrices(languageModelUserPrices)
            allUse.append(CostedUse(
                day: entry.day,
                providerIdentity: entry.providerIdentity,
                kind: .languageModel,
                modelKey: entry.modelKey,
                title: entry.modelName,
                tokens: pricedTotals.totalTokens,
                requests: pricedTotals.requests,
                requestsWithoutTokenCounts: pricedTotals.requestsWithoutTokenCounts,
                costInDollars: isUnpriced ? nil : pricedTotals.costInDollars,
                isMissingFromPriceList: entry.pricingSource == .unknown
            ))
        }
        for entry in speechEntries {
            allUse.append(CostedUse(
                day: entry.day,
                providerIdentity: entry.providerIdentity,
                kind: entry.layer == .speechToText ? .speechToText : .voice,
                modelKey: entry.modelKey,
                title: entry.modelIdentifier,
                requests: entry.totals.sends,
                audioSeconds: entry.totals.audioSeconds,
                characters: entry.totals.characters,
                costInDollars: entry.costApplyingUserPrice(speechServiceUserPrices),
                isMissingFromPriceList: entry.pricingSource == .unknown
            ))
        }

        // One pass over everything: this month and all-time dollars of paid providers (free ones count $0, like the gate),
        // and which paid providers have use without a price this month (what a limit can't see).
        var monthDollarsByProvider: [UsageProviderIdentity: Double] = [:]
        var allTimeDollarsByProvider: [UsageProviderIdentity: Double] = [:]
        var providersWithUnpricedUseThisMonth: Set<UsageProviderIdentity> = []
        for use in allUse {
            guard !isFree(use.providerIdentity) else { continue }
            guard let costInDollars = use.costInDollars else {
                if monthDayRange.contains(use.day) {
                    providersWithUnpricedUseThisMonth.insert(use.providerIdentity)
                }
                continue
            }
            allTimeDollarsByProvider[use.providerIdentity, default: 0] += costInDollars
            if monthDayRange.contains(use.day) {
                monthDollarsByProvider[use.providerIdentity, default: 0] += costInDollars
            }
        }
        let slotsByProvider = UsageChartColorSlots.slots(allTimeDollarsByProvider: allTimeDollarsByProvider)
        func chartSeries(of providerIdentity: UsageProviderIdentity) -> UsageChartSeries? {
            if let colorSlot = slotsByProvider[providerIdentity] {
                return .provider(providerIdentity, colorSlot: colorSlot)
            }
            return (allTimeDollarsByProvider[providerIdentity] ?? 0) > 0 ? .other : nil
        }

        let useInPeriod = allUse.filter { periodDayRange?.contains($0.day) ?? true }
        let useInPeriodByProvider = Dictionary(grouping: useInPeriod, by: \.providerIdentity)

        var providersWithCards = Set(useInPeriodByProvider.keys)
        for providerStorageKey in limits.dollarsByProviderStorageKey.keys {
            providersWithCards.insert(UsageProviderIdentity(storageKey: providerStorageKey))
        }

        let providerCards = providersWithCards.map { providerIdentity in
            makeCard(
                providerIdentity: providerIdentity,
                use: useInPeriodByProvider[providerIdentity] ?? [],
                monthDollars: monthDollarsByProvider[providerIdentity] ?? 0,
                limits: limits,
                isMarkedFree: providerStorageKeysMarkedFree.contains(providerIdentity.storageKey),
                hasUnpricedUseThisMonth: providersWithUnpricedUseThisMonth.contains(providerIdentity),
                chartSeries: chartSeries(of: providerIdentity)
            )
        }.sorted { firstCard, secondCard in
            if firstCard.isFree != secondCard.isFree { return !firstCard.isFree }
            if firstCard.periodDollars != secondCard.periodDollars { return firstCard.periodDollars > secondCard.periodDollars }
            return firstCard.providerIdentity.storageKey < secondCard.providerIdentity.storageKey
        }

        // A free provider's use is counted here as its card counts it: requests and tokens, no dollars (a host marked free
        // keeps its price for when it's counted again).
        let languageModelEntriesInPeriod = languageModelEntries.filter { periodDayRange?.contains($0.day) ?? true }
        var kindOfWorkTotalsByCategory: [LanguageModelUsageCategory: LanguageModelUsageTotals] = [:]
        for entry in languageModelEntriesInPeriod {
            var (entryTotals, _) = entry.totalsApplyingUserPrices(languageModelUserPrices)
            if isFree(entry.providerIdentity) {
                entryTotals.costInDollars = 0
            }
            kindOfWorkTotalsByCategory[entry.category, default: LanguageModelUsageTotals()].add(entryTotals)
        }
        let kindsOfWork = LanguageModelUsageCategory.allCases.compactMap { category in
            kindOfWorkTotalsByCategory[category].map { UsageKindOfWorkRow(category: category, totals: $0) }
        }

        return UsagePageModel(
            monthHeader: UsageMonthHeader(
                monthName: SpendLimitMonth.monthName(for: today, calendar: calendar, locale: locale),
                spentDollars: UsageSpendTotals.totalDollars(of: monthDollarsByProvider),
                totalLimitDollars: limits.totalDollars,
                isUnknown: isMonthSpendUnknown
            ),
            providerCards: providerCards,
            chart: makeChart(
                period: period,
                useInPeriod: useInPeriod,
                slotsByProvider: slotsByProvider,
                isFree: isFree
            ),
            kindsOfWork: kindsOfWork
        )
    }

    // MARK: Cards

    private static func makeCard(
        providerIdentity: UsageProviderIdentity,
        use: [CostedUse],
        monthDollars: Double,
        limits: SpendLimits,
        isMarkedFree: Bool,
        hasUnpricedUseThisMonth: Bool,
        chartSeries: UsageChartSeries?
    ) -> UsageProviderCard {
        let isAlwaysFree = providerIdentity.isAlwaysFree
        let isFree = isAlwaysFree || isMarkedFree

        var accumulatorsByRowID: [String: RowAccumulator] = [:]
        var requestsWithoutTokenCounts = 0
        for singleUse in use {
            let rowID = singleUse.kind.rawValue + "|" + singleUse.modelKey
            var accumulator = accumulatorsByRowID[rowID] ?? RowAccumulator(first: singleUse)
            accumulator.tokens += singleUse.tokens
            accumulator.requests += singleUse.requests
            accumulator.audioSeconds += singleUse.audioSeconds
            accumulator.characters += singleUse.characters
            if let costInDollars = singleUse.costInDollars {
                accumulator.pricedDollars += costInDollars
                accumulator.hasPricedUse = true
            } else {
                accumulator.hasUnpricedUse = true
            }
            accumulator.isMissingFromPriceList = accumulator.isMissingFromPriceList || singleUse.isMissingFromPriceList
            accumulatorsByRowID[rowID] = accumulator
            requestsWithoutTokenCounts += singleUse.requestsWithoutTokenCounts
        }

        let rows = accumulatorsByRowID.values.map { accumulator -> UsageModelRow in
            let hasUnpricedUse = !isFree && accumulator.hasUnpricedUse
            let costInDollars: Double?
            if isFree {
                costInDollars = 0
            } else {
                costInDollars = accumulator.hasPricedUse ? accumulator.pricedDollars : nil
            }
            return UsageModelRow(
                kind: accumulator.first.kind,
                modelKey: accumulator.first.modelKey,
                title: accumulator.first.title,
                unitsText: unitsText(for: accumulator),
                costInDollars: costInDollars,
                hasUnpricedUse: hasUnpricedUse,
                canSetPrice: !isFree && accumulator.isMissingFromPriceList
            )
        }.sorted { firstRow, secondRow in
            switch (firstRow.costInDollars, secondRow.costInDollars) {
            case let (firstCost?, secondCost?) where firstCost != secondCost: return firstCost > secondCost
            case (nil, _?): return false
            case (_?, nil): return true
            default: return firstRow.id < secondRow.id
            }
        }

        let unpricedRowCount = rows.filter(\.hasUnpricedUse).count
        // The gate never limits a free provider, so a limit stored for one (set before it was marked free) isn't shown.
        let providerLimitDollars = isFree ? nil : limits.dollarsByProviderStorageKey[providerIdentity.storageKey]
        let periodDollars = isFree ? 0 : rows.compactMap(\.costInDollars).reduce(0, +)
        return UsageProviderCard(
            providerIdentity: providerIdentity,
            periodDollars: periodDollars,
            monthDollars: isFree ? 0 : monthDollars,
            monthLimitDollars: providerLimitDollars,
            isAlwaysFree: isAlwaysFree,
            isMarkedFree: isMarkedFree,
            canBeMarkedFree: providerIdentity.canBeMarkedFree,
            canSetLimit: !isFree,
            rows: rows,
            requestsWithoutTokenCounts: isFree ? 0 : requestsWithoutTokenCounts,
            unpricedRowCount: unpricedRowCount,
            showsNotCountedWarning: !isFree && hasUnpricedUseThisMonth && (providerLimitDollars != nil || limits.totalDollars != nil),
            chartSeries: isFree ? nil : chartSeries
        )
    }

    private static func unitsText(for accumulator: RowAccumulator) -> String {
        switch accumulator.first.kind {
        case .languageModel:
            let formattedRequestCount = accumulator.requests.formatted()
            let requestsText = accumulator.requests == 1
                ? String(localized: "1 request", comment: "Settings › Usage and limits: a model row's request count, one.")
                : String(localized: "\(formattedRequestCount) requests", comment: "Settings › Usage and limits: a model row's request count.")
            let compactTokenCount = LanguageModelUsageFormatting.compactTokenCount(accumulator.tokens)
            let tokensText = String(localized: "\(compactTokenCount) tokens", comment: "Settings › Usage and limits: a model row's token count.")
            return tokensText + " · " + requestsText
        case .speechToText:
            if accumulator.audioSeconds < 60 {
                let audioSecondCount = Int(accumulator.audioSeconds.rounded())
                return String(localized: "\(audioSecondCount) sec of audio", comment: "Settings › Usage and limits: a speech-to-text row's seconds of audio.")
            }
            let audioMinuteCount = Int((accumulator.audioSeconds / 60).rounded())
            return String(localized: "\(audioMinuteCount) min of audio", comment: "Settings › Usage and limits: a speech-to-text row's minutes of audio.")
        case .voice:
            let compactCharacters = compactCharacterCount(accumulator.characters)
            return String(localized: "\(compactCharacters) characters", comment: "Settings › Usage and limits: a voice row's character count.")
        }
    }

    /// 950, 48k, 48.5k, 1,200k.
    private static func compactCharacterCount(_ characterCount: Int) -> String {
        guard characterCount >= 1_000 else { return "\(characterCount)" }
        let thousands = (Double(characterCount) / 100).rounded() / 10
        if thousands == thousands.rounded() {
            return "\(Int(thousands).formatted())k"
        }
        return "\(thousands.formatted(.number.precision(.fractionLength(1))))k"
    }

    // MARK: Chart

    private static func makeChart(
        period: UsagePeriod,
        useInPeriod: [CostedUse],
        slotsByProvider: [UsageProviderIdentity: Int],
        isFree: (UsageProviderIdentity) -> Bool
    ) -> UsageChartModel? {
        guard period != .today else { return nil }
        let bucket: UsageChartModel.Bucket = period == .allTime ? .month : .day

        struct BarKey: Hashable {
            var bucketStartDay: String
            var series: UsageChartSeries
        }
        var dollarsByBar: [BarKey: Double] = [:]
        for use in useInPeriod {
            // A use that cost nothing draws nothing, so a paid provider whose only spend is $0 adds no empty series.
            guard !isFree(use.providerIdentity), let costInDollars = use.costInDollars, costInDollars > 0 else { continue }
            let bucketStartDay = bucket == .month ? String(use.day.prefix(7)) + "-01" : use.day
            let series: UsageChartSeries
            if let colorSlot = slotsByProvider[use.providerIdentity] {
                series = .provider(use.providerIdentity, colorSlot: colorSlot)
            } else {
                series = .other
            }
            dollarsByBar[BarKey(bucketStartDay: bucketStartDay, series: series), default: 0] += costInDollars
        }
        guard !dollarsByBar.isEmpty else { return nil }

        func orderValue(of series: UsageChartSeries) -> Int {
            switch series {
            case .provider(_, let colorSlot): return colorSlot
            case .other: return UsageChartColorSlots.slotCount + 1
            }
        }
        let bars = dollarsByBar
            .map { UsageChartBar(bucketStartDay: $0.key.bucketStartDay, series: $0.key.series, dollars: $0.value) }
            .sorted { firstBar, secondBar in
                if firstBar.bucketStartDay != secondBar.bucketStartDay { return firstBar.bucketStartDay < secondBar.bucketStartDay }
                return orderValue(of: firstBar.series) < orderValue(of: secondBar.series)
            }
        let seriesPresent = Set(bars.map(\.series)).sorted { orderValue(of: $0) < orderValue(of: $1) }
        return UsageChartModel(bucket: bucket, bars: bars, series: seriesPresent)
    }
}
