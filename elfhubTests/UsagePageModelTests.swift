import Foundation
import Testing
@testable import elfhub

@MainActor
struct UsagePageModelTests {
    private let today = localNoon(year: 2026, month: 12, day: 17)
    private let openAI = UsageProviderIdentity.service(.openAI)
    private let anthropic = UsageProviderIdentity.service(.anthropic)

    // MARK: Builders

    private func languageModelEntry(
        day: String = "2026-12-10",
        provider: UsageProviderIdentity,
        model: String = "gpt-5.4",
        pricingSource: LanguageModelPricingSource = .priceList,
        category: LanguageModelUsageCategory = .chat,
        dollars: Double,
        inputTokens: Int = 1_000_000,
        requests: Int = 1,
        requestsWithoutTokenCounts: Int = 0
    ) -> LanguageModelUsageEntry {
        LanguageModelUsageEntry(
            day: day,
            providerIdentity: provider,
            modelIdentifier: model,
            modelName: model,
            category: category,
            pricingSource: pricingSource,
            totals: LanguageModelUsageTotals(
                requests: requests,
                requestsWithoutTokenCounts: requestsWithoutTokenCounts,
                inputTokens: inputTokens,
                costInDollars: dollars
            )
        )
    }

    private func speechEntry(
        day: String = "2026-12-10",
        layer: SpeechUsageLayer,
        provider: UsageProviderIdentity,
        model: String,
        pricingSource: LanguageModelPricingSource = .priceList,
        dollars: Double = 0,
        audioSeconds: Double = 0,
        characters: Int = 0
    ) -> SpeechServiceUsageEntry {
        SpeechServiceUsageEntry(
            day: day,
            layer: layer,
            providerIdentity: provider,
            modelIdentifier: model,
            pricingSource: pricingSource,
            totals: SpeechServiceUsageTotals(sends: 1, audioSeconds: audioSeconds, characters: characters, costInDollars: dollars)
        )
    }

    private func buildModel(
        languageModelEntries: [LanguageModelUsageEntry] = [],
        speechEntries: [SpeechServiceUsageEntry] = [],
        period: UsagePeriod = .thisMonth,
        limits: SpendLimits = SpendLimits(dollarsByProviderStorageKey: [:], totalDollars: nil),
        markedFree: Set<String> = [],
        languageModelUserPrices: [String: LanguageModelTokenPrices] = [:],
        speechServiceUserPrices: [String: Double] = [:],
        isMonthSpendUnknown: Bool = false
    ) -> UsagePageModel {
        UsagePageModel.build(
            languageModelEntries: languageModelEntries,
            speechEntries: speechEntries,
            period: period,
            today: today,
            calendar: .current,
            limits: limits,
            providerStorageKeysMarkedFree: markedFree,
            languageModelUserPrices: languageModelUserPrices,
            speechServiceUserPrices: speechServiceUserPrices,
            isMonthSpendUnknown: isMonthSpendUnknown,
            locale: Locale(identifier: "en_US")
        )
    }

    private func limits(_ dollarsByKey: [String: Double] = [:], total: Double? = nil) -> SpendLimits {
        SpendLimits(dollarsByProviderStorageKey: dollarsByKey, totalDollars: total)
    }

    // MARK: Periods

    @Test func periodsCoverTheirDays() {
        let today = localNoon(year: 2026, month: 12, day: 17)
        #expect(UsagePeriod.thisMonth.dayRange(today: today, calendar: .current) == UsageDayRange(firstDay: "2026-12-01", lastDay: "2026-12-17"))
        #expect(UsagePeriod.lastMonth.dayRange(today: today, calendar: .current) == UsageDayRange(firstDay: "2026-11-01", lastDay: "2026-11-30"))
        #expect(UsagePeriod.lastSevenDays.dayRange(today: today, calendar: .current) == UsageDayRange(firstDay: "2026-12-11", lastDay: "2026-12-17"))
        #expect(UsagePeriod.today.dayRange(today: today, calendar: .current) == UsageDayRange(firstDay: "2026-12-17", lastDay: "2026-12-17"))
        #expect(UsagePeriod.allTime.dayRange(today: today, calendar: .current) == nil)
        #expect(UsagePeriod.allCases.map(\.title) == ["This month", "Last month", "7 days", "Today", "All time"])
    }

    // MARK: Cards

    @Test func cardsAddUpModelsAndSpeechPerProvider() throws {
        let model = buildModel(
            languageModelEntries: [languageModelEntry(provider: openAI, dollars: 2.5)],
            speechEntries: [speechEntry(layer: .voice, provider: openAI, model: "tts-1", dollars: 1.5, characters: 100_000)]
        )
        let openAICard = try #require(model.providerCards.first { $0.providerIdentity == openAI })
        #expect(abs(openAICard.periodDollars - 4.0) <= 1e-9)
        #expect(abs(openAICard.monthDollars - 4.0) <= 1e-9)
        #expect(openAICard.rows.map(\.kind) == [.languageModel, .voice])
        #expect(openAICard.rows[0].unitsText == "1.0M tokens · 1 request")
        #expect(openAICard.rows[1].unitsText == "100k characters")
        #expect(openAICard.canSetLimit)
        #expect(!openAICard.showsNotCountedWarning)
    }

    @Test func speechToTextRowsShowMinutesOfAudio() throws {
        let model = buildModel(
            speechEntries: [speechEntry(layer: .speechToText, provider: openAI, model: "gpt-transcribe", dollars: 0.1, audioSeconds: 720)]
        )
        let row = try #require(model.providerCards.first?.rows.first)
        #expect(row.kind == .speechToText)
        #expect(row.unitsText == "12 min of audio")
    }

    @Test func unpricedSpeechAndVoiceAreWarnedOnALimitedProvider() throws {
        let unpricedVoice = speechEntry(layer: .voice, provider: openAI, model: "gpt-4o-mini-tts", pricingSource: .unknown, characters: 50_000)

        let limitedModel = buildModel(speechEntries: [unpricedVoice], limits: limits([openAI.storageKey: 10]))
        let limitedCard = try #require(limitedModel.providerCards.first { $0.providerIdentity == openAI })
        #expect(limitedCard.showsNotCountedWarning)
        #expect(limitedCard.unpricedRowCount == 1)
        #expect(limitedCard.rows.first { $0.kind == .voice }?.costInDollars == nil)
        #expect(limitedCard.rows.first { $0.kind == .voice }?.canSetPrice == true)

        // A total limit alone also makes the unpriced use matter.
        let totalLimitedModel = buildModel(speechEntries: [unpricedVoice], limits: limits(total: 10))
        #expect(totalLimitedModel.providerCards.first?.showsNotCountedWarning == true)

        // With no limit at all the row still says it has no price, but nothing is warned about.
        let unlimitedModel = buildModel(speechEntries: [unpricedVoice])
        let unlimitedCard = try #require(unlimitedModel.providerCards.first)
        #expect(!unlimitedCard.showsNotCountedWarning)
        #expect(unlimitedCard.rows.first?.costInDollars == nil)
        #expect(unlimitedCard.unpricedRowCount == 1)
    }

    @Test func aPriceTheUserSetCountsAndCanBeChanged() throws {
        let unpricedVoice = speechEntry(layer: .voice, provider: openAI, model: "gpt-4o-mini-tts", pricingSource: .unknown, characters: 500_000)
        let voiceModelKey = unpricedVoice.modelKey
        let model = buildModel(speechEntries: [unpricedVoice], limits: limits([openAI.storageKey: 10]), speechServiceUserPrices: [voiceModelKey: 12])
        let card = try #require(model.providerCards.first)
        #expect(abs(card.periodDollars - 6.0) <= 1e-9)
        #expect(card.unpricedRowCount == 0)
        #expect(!card.showsNotCountedWarning)
        #expect(card.rows.first?.canSetPrice == true)
    }

    @Test func aPricedListRowCannotBeGivenAPrice() throws {
        let model = buildModel(languageModelEntries: [languageModelEntry(provider: openAI, dollars: 2.5)])
        #expect(model.providerCards.first?.rows.first?.canSetPrice == false)
    }

    @Test func aPrivateNetworkHostCanBeMarkedFree() throws {
        let lanHost = UsageProviderIdentity.customHost("192.168.1.20")
        let lanWhisper = speechEntry(layer: .speechToText, provider: lanHost, model: "whisper-1", pricingSource: .unknown, audioSeconds: 600)

        let unmarkedModel = buildModel(speechEntries: [lanWhisper], limits: limits(total: 10))
        let lanCard = try #require(unmarkedModel.providerCards.first { $0.providerIdentity == lanHost })
        #expect(lanCard.canBeMarkedFree && !lanCard.isMarkedFree)
        #expect(lanCard.showsNotCountedWarning)

        let markedModel = buildModel(speechEntries: [lanWhisper], limits: limits(total: 10), markedFree: ["custom:192.168.1.20"])
        let markedCard = try #require(markedModel.providerCards.first { $0.providerIdentity == lanHost })
        #expect(markedCard.isMarkedFree && !markedCard.showsNotCountedWarning && markedCard.periodDollars == 0 && !markedCard.canSetLimit)
        #expect(markedCard.unpricedRowCount == 0)
        #expect(markedCard.rows.first?.canSetPrice == false)
        #expect(markedCard.rows.first?.unitsText == "10 min of audio")
        #expect(markedModel.monthHeader.spentDollars == 0)
    }

    @Test func aPublicCustomHostCannotBeMarkedFree() throws {
        let publicHost = UsageProviderIdentity.customHost("api.example.com")
        let model = buildModel(languageModelEntries: [languageModelEntry(provider: publicHost, dollars: 1)])
        #expect(model.providerCards.first?.canBeMarkedFree == false)
    }

    @Test func alwaysFreeProvidersAreFreeAndNeverWarned() throws {
        let model = buildModel(
            languageModelEntries: [languageModelEntry(
                provider: .onThisMac, model: "llama", pricingSource: .onThisMac, dollars: 0, requests: 4, requestsWithoutTokenCounts: 5
            )],
            limits: limits(total: 5)
        )
        let card = try #require(model.providerCards.first)
        #expect(card.isAlwaysFree && !card.canSetLimit && !card.showsNotCountedWarning)
        #expect(card.requestsWithoutTokenCounts == 0)
        #expect(card.periodDollars == 0)
    }

    @Test func requestsWithoutTokenCountsAreDisclosedForPaidProviders() throws {
        let model = buildModel(languageModelEntries: [
            languageModelEntry(provider: openAI, dollars: 1, requests: 3, requestsWithoutTokenCounts: 2),
            languageModelEntry(provider: .onThisMac, model: "llama", pricingSource: .onThisMac, dollars: 0, requests: 5, requestsWithoutTokenCounts: 5)
        ])
        let openAICard = try #require(model.providerCards.first { $0.providerIdentity == openAI })
        let thisMacCard = try #require(model.providerCards.first { $0.providerIdentity == .onThisMac })
        #expect(openAICard.requestsWithoutTokenCounts == 2)
        #expect(thisMacCard.requestsWithoutTokenCounts == 0)
    }

    @Test func otherCustomEndpointsHaveTheirOwnCard() throws {
        let model = buildModel(languageModelEntries: [languageModelEntry(provider: .unidentifiedCustomEndpoint, model: "mystery", dollars: 1)])
        let otherCard = try #require(model.providerCards.first { $0.providerIdentity == .unidentifiedCustomEndpoint })
        #expect(otherCard.providerIdentity.displayName == "Other custom endpoints")
        #expect(otherCard.canSetLimit && !otherCard.canBeMarkedFree)
        #expect(model.monthHeader.spentDollars == 1.0)
    }

    @Test func aProviderWithALimitAndNoUseStillHasACard() throws {
        let model = buildModel(limits: limits([anthropic.storageKey: 20]))
        let card = try #require(model.providerCards.first { $0.providerIdentity == anthropic })
        #expect(card.periodDollars == 0)
        #expect(card.monthLimitDollars == 20)
        #expect(card.rows.isEmpty)
        #expect(model.providerCards.count == 1)
    }

    @Test func cardsAreSortedBySpendWithFreeOnesLast() {
        let model = buildModel(languageModelEntries: [
            languageModelEntry(provider: .onThisMac, model: "llama", pricingSource: .onThisMac, dollars: 0),
            languageModelEntry(provider: anthropic, model: "claude", dollars: 1),
            languageModelEntry(provider: openAI, dollars: 5)
        ])
        #expect(model.providerCards.map(\.providerIdentity) == [openAI, anthropic, .onThisMac])
    }

    @Test func theMonthDollarsIgnoreThePeriodShown() throws {
        let entries = [
            languageModelEntry(day: "2026-12-02", provider: openAI, dollars: 3),
            languageModelEntry(day: "2026-11-20", provider: openAI, dollars: 7)
        ]
        let todayModel = buildModel(languageModelEntries: entries, period: .today)
        let allTimeModel = buildModel(languageModelEntries: entries, period: .allTime)
        let lastMonthModel = buildModel(languageModelEntries: entries, period: .lastMonth)
        #expect(todayModel.providerCards.isEmpty)
        #expect(abs((allTimeModel.providerCards.first?.periodDollars ?? 0) - 10) <= 1e-9)
        #expect(abs((allTimeModel.providerCards.first?.monthDollars ?? 0) - 3) <= 1e-9)
        #expect(abs((lastMonthModel.providerCards.first?.periodDollars ?? 0) - 7) <= 1e-9)
        #expect(abs((lastMonthModel.providerCards.first?.monthDollars ?? 0) - 3) <= 1e-9)
    }

    @Test func theCardsMonthDollarsAgreeWithWhatTheSpendLimitGateAdds() throws {
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        fixture.languageModelLedger.record(
            usage: LanguageModelUsage(inputTokens: 1_000_000),
            webSearchCount: 0,
            configuration: gpt54Configuration,
            category: .chat,
            date: today
        )
        fixture.speechLedger.record(SpeechServiceUsageTarget.elevenLabsVoice.report(characters: 10_000), date: today)
        fixture.speechLedger.record(
            SpeechServiceUsageTarget.onThisMac(.voice, modelIdentifier: "kokoro").report(characters: 5_000),
            date: today
        )

        let gateMonthSpend = fixture.gate.monthSpend()
        let model = buildModel(
            languageModelEntries: fixture.languageModelLedger.entries,
            speechEntries: fixture.speechLedger.entries
        )
        for card in model.providerCards where !card.isAlwaysFree {
            #expect(abs(card.monthDollars - gateMonthSpend.spentDollars(for: .provider(card.providerIdentity))) <= 1e-9)
        }
        #expect(abs(model.monthHeader.spentDollars - gateMonthSpend.totalDollars) <= 1e-9)
        #expect(model.providerCards.first { $0.providerIdentity == .onThisMac }?.monthDollars == 0)
    }

    // MARK: Chart

    @Test func chartColorsFollowTheProviderNotThePeriod() throws {
        let xAI = UsageProviderIdentity.service(.xAI)
        let deepSeek = UsageProviderIdentity.service(.deepSeek)
        let groq = UsageProviderIdentity.service(.groq)
        let entries = [
            languageModelEntry(day: "2026-12-05", provider: openAI, dollars: 6),
            languageModelEntry(day: "2026-11-05", provider: openAI, dollars: 4),
            languageModelEntry(day: "2026-12-05", provider: anthropic, model: "claude", dollars: 3),
            languageModelEntry(day: "2026-11-05", provider: anthropic, model: "claude", dollars: 2),
            languageModelEntry(day: "2026-12-06", provider: xAI, model: "grok", dollars: 0.5),
            languageModelEntry(day: "2026-11-06", provider: xAI, model: "grok", dollars: 0.5),
            languageModelEntry(day: "2026-12-06", provider: deepSeek, model: "deepseek", dollars: 0.25),
            languageModelEntry(day: "2026-11-06", provider: deepSeek, model: "deepseek", dollars: 0.25),
            languageModelEntry(day: "2026-12-07", provider: groq, model: "llama", dollars: 0.1),
            languageModelEntry(day: "2026-11-07", provider: groq, model: "llama", dollars: 0.1)
        ]
        // All time: OpenAI $10, Anthropic $5, xAI $1, DeepSeek $0.5, Groq $0.2.
        let slotsByProvider = UsageChartColorSlots.slots(allTimeDollarsByProvider: [
            openAI: 10, anthropic: 5, xAI: 1, deepSeek: 0.5, groq: 0.2
        ])
        #expect(slotsByProvider == [openAI: 1, anthropic: 2, xAI: 3, deepSeek: 4])

        func seriesOfXAI(in chart: UsageChartModel?) -> UsageChartSeries? {
            chart?.bars.first { bar in
                if case .provider(let identity, _) = bar.series { return identity == xAI }
                return false
            }?.series
        }
        let thisMonthChart = buildModel(languageModelEntries: entries, period: .thisMonth).chart
        let lastMonthChart = buildModel(languageModelEntries: entries, period: .lastMonth).chart
        #expect(seriesOfXAI(in: thisMonthChart) == .provider(xAI, colorSlot: 3))
        #expect(seriesOfXAI(in: lastMonthChart) == .provider(xAI, colorSlot: 3))
        #expect(thisMonthChart?.bars.contains { $0.series == .other && abs($0.dollars - 0.1) <= 1e-9 } == true)
        #expect(lastMonthChart?.bars.contains { $0.series == .other && abs($0.dollars - 0.1) <= 1e-9 } == true)
        #expect(thisMonthChart?.bucket == .day)
    }

    @Test func tiesInAllTimeSpendGoToTheLowerStorageKey() {
        let slotsByProvider = UsageChartColorSlots.slots(allTimeDollarsByProvider: [
            .service(.openAI): 1, .service(.anthropic): 1, .service(.groq): 1, .service(.xAI): 1, .service(.deepSeek): 1
        ])
        let keysBySlot = Dictionary(uniqueKeysWithValues: slotsByProvider.map { ($0.value, $0.key.storageKey) })
        let sortedStorageKeys = [UsageProviderIdentity.service(.openAI), .service(.anthropic), .service(.groq), .service(.xAI), .service(.deepSeek)]
            .map(\.storageKey).sorted()
        #expect([keysBySlot[1], keysBySlot[2], keysBySlot[3], keysBySlot[4]] == Array(sortedStorageKeys.prefix(4)))
    }

    @Test func freeProvidersAreLeftOutOfTheChart() {
        let model = buildModel(languageModelEntries: [
            languageModelEntry(provider: openAI, dollars: 2),
            languageModelEntry(provider: .onThisMac, model: "llama", pricingSource: .onThisMac, dollars: 0)
        ])
        #expect(model.chart?.bars.count == 1)
        #expect(model.chart?.series == [.provider(openAI, colorSlot: 1)])
    }

    @Test func allTimeIsChartedByMonthAndTodayHasNoChart() {
        let entries = [
            languageModelEntry(day: "2026-11-05", provider: openAI, dollars: 4),
            languageModelEntry(day: "2026-12-05", provider: openAI, dollars: 6),
            languageModelEntry(day: "2026-12-17", provider: openAI, dollars: 1)
        ]
        let allTimeModel = buildModel(languageModelEntries: entries, period: .allTime)
        let todayModel = buildModel(languageModelEntries: entries, period: .today)
        #expect(allTimeModel.chart?.bucket == .month)
        #expect(allTimeModel.chart?.bars.map(\.bucketStartDay) == ["2026-11-01", "2026-12-01"])
        #expect(abs((allTimeModel.chart?.bars.last?.dollars ?? 0) - 7) <= 1e-9)
        #expect(todayModel.chart == nil)
    }

    @Test func barsStackSlotOneAtTheBottomAndOtherOnTop() throws {
        let xAI = UsageProviderIdentity.service(.xAI)
        let deepSeek = UsageProviderIdentity.service(.deepSeek)
        let groq = UsageProviderIdentity.service(.groq)
        let model = buildModel(languageModelEntries: [
            languageModelEntry(provider: groq, model: "llama", dollars: 0.2),
            languageModelEntry(provider: deepSeek, model: "deepseek", dollars: 0.5),
            languageModelEntry(provider: xAI, model: "grok", dollars: 1),
            languageModelEntry(provider: anthropic, model: "claude", dollars: 5),
            languageModelEntry(provider: openAI, dollars: 10)
        ])
        let chart = try #require(model.chart)
        let expectedOrder: [UsageChartSeries] = [
            .provider(openAI, colorSlot: 1), .provider(anthropic, colorSlot: 2), .provider(xAI, colorSlot: 3),
            .provider(deepSeek, colorSlot: 4), .other
        ]
        #expect(chart.bars.map(\.series) == expectedOrder)
        #expect(chart.series == expectedOrder)
    }

    // MARK: Fixes carried from Task 8's review

    /// Limits count the month, so use without a price this month is warned about whichever period the page shows.
    @Test func theNotCountedWarningFollowsThisMonthsUnpricedUseWhicheverPeriodIsShown() throws {
        let unpricedVoiceThisMonth = speechEntry(
            day: "2026-12-10", layer: .voice, provider: openAI, model: "gpt-4o-mini-tts", pricingSource: .unknown, characters: 50_000
        )
        let pricedUseLastMonth = languageModelEntry(day: "2026-11-10", provider: openAI, dollars: 2)
        for period in UsagePeriod.allCases {
            let model = buildModel(
                languageModelEntries: [pricedUseLastMonth],
                speechEntries: [unpricedVoiceThisMonth],
                period: period,
                limits: limits([openAI.storageKey: 10])
            )
            let card = try #require(model.providerCards.first { $0.providerIdentity == openAI }, "\(period)")
            #expect(card.showsNotCountedWarning, "\(period)")
        }

        // Unpriced use only last month: this month's limit sees all of this month's use, so nothing is warned about,
        // though last month's row still says it has no price.
        let unpricedVoiceLastMonth = speechEntry(
            day: "2026-11-10", layer: .voice, provider: openAI, model: "gpt-4o-mini-tts", pricingSource: .unknown, characters: 50_000
        )
        let lastMonthModel = buildModel(speechEntries: [unpricedVoiceLastMonth], period: .lastMonth, limits: limits([openAI.storageKey: 10]))
        let lastMonthCard = try #require(lastMonthModel.providerCards.first)
        #expect(lastMonthCard.unpricedRowCount == 1)
        #expect(!lastMonthCard.showsNotCountedWarning)
    }

    /// The gate never limits a host marked free, so its card shows no limit that could never trip.
    @Test func aMarkedFreeCardCarriesNoLimit() throws {
        let lanHost = UsageProviderIdentity.customHost("192.168.1.20")
        let lanUse = languageModelEntry(provider: lanHost, model: "llama", pricingSource: .unknown, dollars: 0)
        let limitsWithALANLimit = limits([lanHost.storageKey: 5])
        let markedModel = buildModel(languageModelEntries: [lanUse], limits: limitsWithALANLimit, markedFree: [lanHost.storageKey])
        #expect(try #require(markedModel.providerCards.first).monthLimitDollars == nil)
        let unmarkedModel = buildModel(languageModelEntries: [lanUse], limits: limitsWithALANLimit)
        #expect(try #require(unmarkedModel.providerCards.first).monthLimitDollars == 5)
    }

    @Test func aPaidProviderWhoseOnlySpendIsZeroAddsNoEmptyOther() {
        let groq = UsageProviderIdentity.service(.groq)
        let zeroDollarGroq = languageModelEntry(provider: groq, model: "llama", dollars: 0)
        let model = buildModel(languageModelEntries: [languageModelEntry(provider: openAI, dollars: 2), zeroDollarGroq])
        #expect(model.chart?.series == [.provider(openAI, colorSlot: 1)])
        #expect(model.chart?.bars.contains { $0.series == .other } == false)
        #expect(model.chart?.bars.count == 1)
        #expect(buildModel(languageModelEntries: [zeroDollarGroq]).chart == nil)
        #expect(model.providerCards.contains { $0.providerIdentity == groq })
    }

    /// A card wears its provider's chart colour, so the cards read as the chart's table.
    @Test func eachCardCarriesItsChartSeries() {
        let xAI = UsageProviderIdentity.service(.xAI)
        let deepSeek = UsageProviderIdentity.service(.deepSeek)
        let groq = UsageProviderIdentity.service(.groq)
        let mistral = UsageProviderIdentity.service(.mistral)
        let model = buildModel(
            languageModelEntries: [
                languageModelEntry(day: "2026-11-05", provider: openAI, dollars: 10),
                languageModelEntry(provider: anthropic, model: "claude", dollars: 5),
                languageModelEntry(provider: xAI, model: "grok", dollars: 1),
                languageModelEntry(provider: deepSeek, model: "deepseek", dollars: 0.5),
                languageModelEntry(provider: groq, model: "llama", dollars: 0.2),
                languageModelEntry(provider: mistral, model: "mistral", dollars: 0),
                languageModelEntry(provider: .onThisMac, model: "qwen", pricingSource: .onThisMac, dollars: 0)
            ],
            limits: limits([openAI.storageKey: 20])
        )
        func chartSeries(of providerIdentity: UsageProviderIdentity) -> UsageChartSeries? {
            model.providerCards.first { $0.providerIdentity == providerIdentity }?.chartSeries
        }
        // OpenAI spent nothing this month and still keeps its colour.
        #expect(chartSeries(of: openAI) == .provider(openAI, colorSlot: 1))
        #expect(chartSeries(of: deepSeek) == .provider(deepSeek, colorSlot: 4))
        #expect(chartSeries(of: groq) == .other)
        #expect(chartSeries(of: mistral) == nil)
        #expect(chartSeries(of: .onThisMac) == nil)
    }

    // MARK: Header and kinds of work

    @Test func theMonthHeaderComparesSpendToTheTotalLimit() {
        let entries = [
            languageModelEntry(day: "2026-12-03", provider: openAI, dollars: 3.5),
            languageModelEntry(day: "2026-11-03", provider: openAI, dollars: 2)
        ]
        let model = buildModel(languageModelEntries: entries, limits: limits(total: 10))
        #expect(model.monthHeader == UsageMonthHeader(monthName: "December", spentDollars: 3.5, totalLimitDollars: 10, isUnknown: false))

        let unknownModel = buildModel(languageModelEntries: entries, limits: limits(total: 10), isMonthSpendUnknown: true)
        #expect(unknownModel.monthHeader.isUnknown)
    }

    @Test func kindsOfWorkAddUpTheLanguageModelEntriesOfThePeriod() {
        let model = buildModel(languageModelEntries: [
            languageModelEntry(provider: openAI, category: .chat, dollars: 1, requests: 2),
            languageModelEntry(provider: openAI, category: .memory, dollars: 0.5, requests: 1),
            languageModelEntry(day: "2026-11-05", provider: openAI, category: .chat, dollars: 9, requests: 9)
        ])
        #expect(model.kindsOfWork.map(\.category) == [.chat, .memory])
        #expect(model.kindsOfWork.first?.totals.requests == 2)
    }

    // MARK: The page's words and states

    @Test func theResetDialogSaysLimitsCountFromZero() {
        #expect(UsageAndLimitsPage.resetConfirmationMessage.contains("spend limits count from zero again"))
    }

    @Test func theUnreadableBannerSaysWhereTheCopyIsAndWhenNothingIsSaved() {
        let usageFolderPath = "~/Library/Application Support/elfhub/Usage"
        let infoWhileSaving = UsageAndLimitsPage.unreadableUsageInfo(usageFolderPath: usageFolderPath, isSavingSuspended: false)
        #expect(infoWhileSaving.contains(usageFolderPath))
        #expect(!infoWhileSaving.contains("isn't being saved"))
        let infoWhileSuspended = UsageAndLimitsPage.unreadableUsageInfo(usageFolderPath: usageFolderPath, isSavingSuspended: true)
        #expect(infoWhileSuspended.contains(usageFolderPath))
        #expect(infoWhileSuspended.contains("isn't being saved this session"))
        #expect(infoWhileSuspended.contains("Reset usage starts saving again"))
    }

    @Test func aLimitMeterWarnsFromEightyPercentAndSaysWhenTheLimitIsReached() {
        #expect(UsageLimitMeterState(spentDollars: 3.9, limitDollars: 5) == .underWay)
        #expect(UsageLimitMeterState(spentDollars: 4, limitDollars: 5) == .approaching(percentUsed: 80))
        #expect(UsageLimitMeterState(spentDollars: 4.999, limitDollars: 5) == .approaching(percentUsed: 99))
        #expect(UsageLimitMeterState(spentDollars: 5, limitDollars: 5) == .reached)
        #expect(UsageLimitMeterState(spentDollars: 7, limitDollars: 5) == .reached)
        #expect(UsageLimitMeterState.underWay.statusText == nil)
        #expect(UsageLimitMeterState.approaching(percentUsed: 83).statusText == "83% used")
        #expect(UsageLimitMeterState.reached.statusText == "Limit reached")
    }

    @Test func requestsWithoutTokenCountsAreSaidInWords() {
        #expect(UsageProviderCardView.requestsWithoutTokenCountsText(1) == "1 request had no token counts, so it isn't in the estimate.")
        #expect(UsageProviderCardView.requestsWithoutTokenCountsText(3) == "3 requests had no token counts, so they aren't in the estimate.")
    }

    @Test func aLimitIsReadFromWhatTheUserTyped() {
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "12.50") == 12.5)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: " $20 ") == 20)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "7,5") == 7.5)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "1,000") == 1_000)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "1.234,56") == 1_234.56)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "0") == nil)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "-3") == nil)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "lots") == nil)
    }
}
