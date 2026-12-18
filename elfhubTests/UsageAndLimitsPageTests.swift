//
//  UsageAndLimitsPageTests.swift
//  elfhubTests
//
//  Settings › Usage and limits beyond its data (`UsagePageModelTests`): the page's words, how a typed amount is read for
//  limits and prices alike, a limit asked for from elsewhere, Reset, when Check balance is offered, how the chart stacks
//  its bars, and that the page and the spend-limit gate agree when this month's usage couldn't all be read.
//  Ledgers read throwaway folders and stores throwaway suites, never the real usage files or settings.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct UsageAndLimitsPageTests {
    private let openAI = UsageProviderIdentity.service(.openAI)
    private let anthropic = UsageProviderIdentity.service(.anthropic)

    private func makeThrowawayFolder() throws -> URL {
        let folderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-tests-usage-page-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        return folderURL
    }

    // MARK: Words

    @Test func theResetDialogSaysLimitsCountFromZero() {
        #expect(UsageAndLimitsPage.resetConfirmationMessage.contains("spend limits count from zero again"))
    }

    @Test func theFootnoteSaysATurnUnderWayCanGoOverALimit() {
        #expect(UsageAndLimitsPage.footnoteText == "Estimates from the price list. A turn under way can go over a limit.")
        #expect(UsageAndLimitsPage.footnoteText.count <= 80)
        // The ⓘ says how a limit can be passed: per request in the background, once per turn in the foreground.
        let footnoteInfo = UsageAndLimitsPage.footnoteInfo
        #expect(footnoteInfo.contains("Background requests and screen steps are checked against your limits before each one"))
        #expect(footnoteInfo.contains("a chat or voice turn is checked once, when it starts"))
        #expect(footnoteInfo.contains("a turn already under way finishes and can take spend past a limit"))
        #expect(footnoteInfo.contains("a stopped reply may not count all of its tokens"))
        #expect(!footnoteInfo.contains("the request that crosses it"))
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
        #expect(UsageAndLimitsPage.savingSuspendedNoteText == "Usage isn't being saved this session. Reset usage starts saving again.")
    }

    @Test func theUnreadableBannerSaysRequestsAreStoppedOnlyWhenALimitIsSet() {
        #expect(UsageAndLimitsPage.unreadableUsageBannerText(anyLimitIsSet: true)
            == "Some of this month's usage couldn't be read. Limits stop requests until you choose.")
        let bannerWithoutLimits = UsageAndLimitsPage.unreadableUsageBannerText(anyLimitIsSet: false)
        #expect(bannerWithoutLimits == "Some of this month's usage couldn't be read, so these totals may be low.")
        #expect(!bannerWithoutLimits.contains("stop"))
    }

    @Test func theHeaderSaysAtLeastWhileTheMonthIsUnknown() {
        let spentText = LanguageModelUsageFormatting.dollars(7.03)
        let limitText = LanguageModelUsageFormatting.dollars(50)
        let knownHeader = UsageMonthHeader(monthName: "December", spentDollars: 7.03, totalLimitDollars: 50, isUnknown: false)
        #expect(UsageAndLimitsPage.monthHeaderTitle(for: knownHeader) == "December: \(spentText) of \(limitText)")
        let unknownHeader = UsageMonthHeader(monthName: "December", spentDollars: 7.03, totalLimitDollars: 50, isUnknown: true)
        #expect(UsageAndLimitsPage.monthHeaderTitle(for: unknownHeader) == "December: at least \(spentText) of \(limitText)")
        let unlimitedHeader = UsageMonthHeader(monthName: "December", spentDollars: 7.03, totalLimitDollars: nil, isUnknown: false)
        #expect(UsageAndLimitsPage.monthHeaderTitle(for: unlimitedHeader) == "December: \(spentText)")
    }

    @Test func everyPeriodButThisMonthIsNamedBesideItsFigures() {
        #expect(UsageAndLimitsPage.periodLabel(for: .thisMonth) == nil)
        #expect(UsageAndLimitsPage.periodLabel(for: .lastMonth) == "Last month")
        #expect(UsageAndLimitsPage.periodLabel(for: .lastSevenDays) == "Last 7 days")
        #expect(UsageAndLimitsPage.periodLabel(for: .today) == "Today")
        #expect(UsageAndLimitsPage.periodLabel(for: .allTime) == "All time")
    }

    @Test func aLimitMeterWarnsFromEightyPercentAndSaysWhenTheLimitIsReached() {
        #expect(UsageLimitMeterState(spentDollars: 3.9, limitDollars: 5) == .underWay)
        #expect(UsageLimitMeterState(spentDollars: 4, limitDollars: 5) == .approaching(percentUsed: 80))
        #expect(UsageLimitMeterState(spentDollars: 4.999, limitDollars: 5) == .approaching(percentUsed: 99))
        #expect(UsageLimitMeterState(spentDollars: 5, limitDollars: 5) == .reached)
        #expect(UsageLimitMeterState(spentDollars: 7, limitDollars: 5) == .reached)
        // The gate's own boundary, rounding included: $2.40 of $3 warns, a sum a rounding error under $5 of $5 is reached.
        #expect(UsageLimitMeterState(spentDollars: 2.4, limitDollars: 3) == .approaching(percentUsed: 80))
        #expect(UsageLimitMeterState(spentDollars: 4.999_999_999_999_999, limitDollars: 5) == .reached)
        for (spentDollars, limitDollars) in [(2.4, 3.0), (5.0, 5.0), (4.999_999_999_999_999, 5.0), (3.9, 5.0)] {
            let meterSaysReached = UsageLimitMeterState(spentDollars: spentDollars, limitDollars: limitDollars) == .reached
            #expect(meterSaysReached == SpendLimitPolicy.hasReached(spent: spentDollars, limit: limitDollars))
        }
        #expect(UsageLimitMeterState.underWay.statusText == nil)
        #expect(UsageLimitMeterState.approaching(percentUsed: 83).statusText == "83% used")
        #expect(UsageLimitMeterState.reached.statusText == "Limit reached")
    }

    @Test func requestsWithoutTokenCountsAreSaidInWords() {
        #expect(UsageProviderCardView.requestsWithoutTokenCountsText(1) == "1 request had no token counts, so it isn't in the estimate.")
        #expect(UsageProviderCardView.requestsWithoutTokenCountsText(3) == "3 requests had no token counts, so they aren't in the estimate.")
    }

    // MARK: Amounts typed

    @Test func anAmountIsReadTheSameWayForLimitsAndPrices() {
        let typedAmounts: [(text: String, dollars: Double?)] = [
            ("12.50", 12.5),
            (" $20 ", 20),
            ("7,5", 7.5),
            ("12,50", 12.5),
            // A single "." is always the decimal point, so three decimals are a price, not thousands.
            ("0.125", 0.125),
            ("0.001", 0.001),
            ("1.125", 1.125),
            ("1.000", 1),
            // A single "," before three digits groups thousands, except after 0.
            ("0,125", 0.125),
            ("1,000", 1_000),
            ("1,000,000", 1_000_000),
            ("1.000.000", 1_000_000),
            ("1,234.56", 1_234.56),
            ("1.234,56", 1_234.56),
            ("1'000", 1_000),
            (".5", 0.5),
            ("0", 0),
            ("", nil),
            (".", nil),
            ("-3", nil),
            ("lots", nil),
            ("1e19", nil),
            ("1.234,5,6", nil),
        ]
        for typedAmount in typedAmounts {
            #expect(UsageAmountText.dollars(from: typedAmount.text) == typedAmount.dollars, "\(typedAmount.text)")
        }
    }

    @Test func aLimitIsReadFromWhatTheUserTyped() {
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "12.50") == 12.5)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: " $20 ") == 20)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "7,5") == 7.5)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "1,000") == 1_000)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "1.234,56") == 1_234.56)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "0.125") == 0.125)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "0") == nil)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "-3") == nil)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "lots") == nil)
    }

    @Test func aLimitAboveAMillionDollarsIsRefusedWithWords() {
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "1,000,000") == 1_000_000)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "1,000,001") == nil)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "10000000000000000000") == nil)
        #expect(SpendLimitEditorSheet.limitDollars(fromText: "1e20") == nil)
        #expect(SpendLimitEditorSheet.limitErrorText(forText: "") == nil)
        #expect(SpendLimitEditorSheet.limitErrorText(forText: "20") == nil)
        #expect(SpendLimitEditorSheet.limitErrorText(forText: "0") == "Type an amount above zero, like 20 or 12.50.")
        #expect(SpendLimitEditorSheet.limitErrorText(forText: "2000000")?.hasPrefix("Type an amount up to $") == true)
    }

    @Test func aStoredAmountIsWrittenBackAsItReadsWithoutEverGoingThroughInt() {
        #expect(UsageAmountText.editableText(for: 20) == "20")
        #expect(UsageAmountText.editableText(for: 12.5) == "12.5")
        #expect(UsageAmountText.editableText(for: 0.075) == "0.075")
        #expect(UsageAmountText.editableText(for: 1_000_000) == "1000000")
        // Larger than Int can hold: Int(1e20) would trap.
        #expect(UsageAmountText.editableText(for: 1e20) == "100000000000000000000")
        for storedDollars in [20, 12.5, 0.075, 1.125, 1_234.56, 1_000_000] {
            #expect(UsageAmountText.dollars(from: UsageAmountText.editableText(for: storedDollars)) == storedDollars)
        }
    }

    // MARK: Opening a limit, Reset, balances

    @Test func aRequestedLimitOpensItsEditorOrWaitsForThePriceSheetToClose() {
        #expect(UsageAndLimitsPage.spendLimitEditorOpening(forRequestedScope: nil, isPriceSheetOpen: false) == nil)
        #expect(UsageAndLimitsPage.spendLimitEditorOpening(forRequestedScope: .total, isPriceSheetOpen: false) == .openNow(.total))
        #expect(UsageAndLimitsPage.spendLimitEditorOpening(forRequestedScope: .provider(openAI), isPriceSheetOpen: true)
            == .closePriceSheetThenOpen(.provider(openAI)))
    }

    @Test func resetClearsBothLedgersLiftsASuspensionAndForgetsTheNotices() throws {
        let languageModelFolderURL = try makeThrowawayFolder()
        let speechFolderURL = try makeThrowawayFolder()
        let suiteName = "elfhub-tests-\(UUID().uuidString)"
        defer {
            try? FileManager.default.removeItem(at: languageModelFolderURL)
            try? FileManager.default.removeItem(at: speechFolderURL)
            UserDefaults().removePersistentDomain(forName: suiteName)
        }
        // A file that isn't usage and can't be copied aside: the ledger writes nothing until it's reset.
        try Data("not json".utf8).write(to: languageModelFolderURL.appendingPathComponent(LanguageModelUsageLedger.storageFileName))
        let usageLedger = LanguageModelUsageLedger(
            storageDirectoryURL: languageModelFolderURL,
            savedConfigurationsForMigration: { [] },
            setAsideCopier: { _, _ in throw CocoaError(.fileWriteNoPermission) }
        )
        #expect(usageLedger.isSavingSuspended)
        usageLedger.record(usage: LanguageModelUsage(inputTokens: 1_000), webSearchCount: 0, configuration: gpt54Configuration, category: .chat)
        let speechUsageLedger = SpeechServiceUsageLedger(storageDirectoryURL: speechFolderURL)
        speechUsageLedger.record(SpeechServiceUsageTarget.elevenLabsVoice.report(characters: 1_000))
        let spendLimitStore = SpendLimitStore(userDefaults: try #require(UserDefaults(suiteName: suiteName)))
        let approachingNoticeKey = "2026-12|approaching|openAI|10.00"
        spendLimitStore.recordNoticeShown(withKey: approachingNoticeKey, monthKey: "2026-12")
        spendLimitStore.setLimit(10, for: .provider(openAI))

        UsageAndLimitsPage.resetAllUsage(usageLedger: usageLedger, speechUsageLedger: speechUsageLedger, spendLimitStore: spendLimitStore)

        #expect(usageLedger.entries.isEmpty)
        #expect(speechUsageLedger.entries.isEmpty)
        #expect(!usageLedger.isSavingSuspended)
        #expect(!spendLimitStore.hasShownNotice(withKey: approachingNoticeKey))
        // "Prices and limits you set stay."
        #expect(spendLimitStore.limits.limitDollars(for: .provider(openAI)) == 10)
    }

    @Test func checkBalanceIsOfferedOnlyForAProviderThatReportsOneWithASavedKey() {
        let openRouterKind = ServiceAccountKind(provider: .openRouter)
        let elevenLabsKind = ServiceAccountKind(provider: .elevenLabs)
        let lanHost = UsageProviderIdentity.customHost("192.168.1.20")
        let lanHostKind = ServiceAccountKind(provider: .customEndpoint, customHost: "192.168.1.20")
        let savedAccountKinds: Set<ServiceAccountKind> = [
            openRouterKind, elevenLabsKind, lanHostKind, ServiceAccountKind(provider: .anthropic),
        ]
        #expect(UsageAndLimitsPage.balanceService(for: .service(.openRouter), savedAccountKinds: savedAccountKinds) == .openRouter)
        #expect(UsageAndLimitsPage.balanceService(for: .service(.elevenLabs), savedAccountKinds: savedAccountKinds) == .elevenLabs)
        #expect(UsageAndLimitsPage.balanceService(for: .service(.openRouter), savedAccountKinds: []) == nil)
        #expect(UsageAndLimitsPage.balanceService(for: .service(.deepSeek), savedAccountKinds: savedAccountKinds) == nil)
        #expect(UsageAndLimitsPage.balanceService(for: anthropic, savedAccountKinds: savedAccountKinds) == nil)
        #expect(UsageAndLimitsPage.balanceService(for: lanHost, savedAccountKinds: savedAccountKinds) == nil)
        #expect(UsageAndLimitsPage.balanceService(for: .onThisMac, savedAccountKinds: savedAccountKinds) == nil)
    }

    // MARK: The chart

    @Test func eachSegmentStartsWhereTheOneBelowItEndsAndOnlyTheTopIsTheTop() throws {
        let calendar = Calendar.current
        let chartModel = UsageChartModel(
            bucket: .day,
            bars: [
                UsageChartBar(bucketStartDay: "2026-12-10", series: .provider(openAI, colorSlot: 1), dollars: 2),
                UsageChartBar(bucketStartDay: "2026-12-10", series: .provider(anthropic, colorSlot: 2), dollars: 1.5),
                UsageChartBar(bucketStartDay: "2026-12-10", series: .other, dollars: 0.5),
                UsageChartBar(bucketStartDay: "2026-12-11", series: .provider(anthropic, colorSlot: 2), dollars: 3),
            ],
            series: [.provider(openAI, colorSlot: 1), .provider(anthropic, colorSlot: 2), .other]
        )
        let buckets = UsageSpendChart.buckets(from: chartModel, calendar: calendar)
        #expect(buckets.count == 2)
        let firstBucket = try #require(buckets.first)
        #expect(firstBucket.startDate == calendar.date(from: DateComponents(year: 2026, month: 12, day: 10)))
        #expect(firstBucket.segments.map(\.series) == [.provider(openAI, colorSlot: 1), .provider(anthropic, colorSlot: 2), .other])
        #expect(firstBucket.segments.map(\.dollarsBelow) == [0, 2, 3.5])
        #expect(firstBucket.segments.map(\.isTopOfStack) == [false, false, true])
        #expect(firstBucket.segments.allSatisfy { $0.bucketEndDate == calendar.date(from: DateComponents(year: 2026, month: 12, day: 11)) })
        #expect(firstBucket.totalDollars == 4)
        let secondBucket = try #require(buckets.last)
        #expect(secondBucket.segments.map(\.dollarsBelow) == [0])
        #expect(secondBucket.segments.map(\.isTopOfStack) == [true])

        let monthlyChartModel = UsageChartModel(
            bucket: .month,
            bars: [UsageChartBar(bucketStartDay: "2026-11-01", series: .provider(openAI, colorSlot: 1), dollars: 9)],
            series: [.provider(openAI, colorSlot: 1)]
        )
        let monthlyBucket = try #require(UsageSpendChart.buckets(from: monthlyChartModel, calendar: calendar).first)
        #expect(monthlyBucket.segments.first?.bucketEndDate == calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)))
    }

    // MARK: Agreeing with the gate

    @Test func afterCountingFromWhatIsReadableAPageWithNothingReadableSaysNoUsageYet() {
        let fixture = makeSpendLimitTestGate(today: localNoon(year: 2026, month: 12, day: 17), languageModelUsageFileContents:
            "{\"version\":2,\"entries\":[\(unreadableDecemberModelEntryJSON)]}")
        defer { fixture.cleanUp() }
        // As the page's body reads it each render.
        func pageSaysNoUsageYet() -> Bool {
            UsageAndLimitsPage.showsNoUsageYet(
                hasAnyRecordedUsage: !fixture.languageModelLedger.entries.isEmpty || !fixture.speechLedger.entries.isEmpty,
                isMonthSpendUnknown: SpendLimitGate.isMonthSpendUnknown(
                    hasUnreadableUsage: SpendLimitGate.hasUnreadableUsage(
                        languageModelUsageLedger: fixture.languageModelLedger,
                        speechServiceUsageLedger: fixture.speechLedger,
                        monthKey: "2026-12"
                    ),
                    unreadableUsageAcknowledgedMonthKey: fixture.store.unreadableUsageAcknowledgedMonthKey,
                    monthKey: "2026-12"
                )
            )
        }
        // The unreadable banner speaks while the month is unknown.
        #expect(!pageSaysNoUsageYet())
        // Once the user counts from what's readable the banner goes, and with nothing readable the page says so.
        fixture.store.acknowledgeUnreadableUsage(forMonthKey: "2026-12")
        #expect(pageSaysNoUsageYet())
        #expect(!UsageAndLimitsPage.showsNoUsageYet(hasAnyRecordedUsage: true, isMonthSpendUnknown: false))
    }

    @Test func thePageAndTheGateAgreeWhenTheMonthIsUnknown() {
        let fixture = makeSpendLimitTestGate(today: localNoon(year: 2026, month: 12, day: 17), languageModelUsageFileContents:
            "{\"version\":2,\"entries\":[\(unreadableDecemberModelEntryJSON)]}")
        defer { fixture.cleanUp() }
        // What the page reads each render, for this month.
        func pageSaysTheMonthIsUnknown() -> Bool {
            SpendLimitGate.isMonthSpendUnknown(
                hasUnreadableUsage: SpendLimitGate.hasUnreadableUsage(
                    languageModelUsageLedger: fixture.languageModelLedger,
                    speechServiceUsageLedger: fixture.speechLedger,
                    monthKey: "2026-12"
                ),
                unreadableUsageAcknowledgedMonthKey: fixture.store.unreadableUsageAcknowledgedMonthKey,
                monthKey: "2026-12"
            )
        }
        #expect(pageSaysTheMonthIsUnknown())
        #expect(fixture.gate.monthSpend().isUnknown)
        // Last month's choice doesn't count for this one.
        fixture.store.acknowledgeUnreadableUsage(forMonthKey: "2026-11")
        #expect(pageSaysTheMonthIsUnknown())
        #expect(fixture.gate.monthSpend().isUnknown)
        fixture.store.acknowledgeUnreadableUsage(forMonthKey: "2026-12")
        #expect(!pageSaysTheMonthIsUnknown())
        #expect(!fixture.gate.monthSpend().isUnknown)
    }
}
