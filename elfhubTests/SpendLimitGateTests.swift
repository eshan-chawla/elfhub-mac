import Foundation
import Testing
@testable import elfhub

@MainActor
struct SpendLimitGateTests {
    private let today = localNoon(year: 2026, month: 12, day: 17)
    private let openAIScope = SpendLimitScope.provider(.service(.openAI))

    /// One million input tokens on `gpt54Configuration`: $2.50.
    private func recordOneGPT54Request(into ledger: LanguageModelUsageLedger, on date: Date) {
        ledger.record(
            usage: LanguageModelUsage(inputTokens: 1_000_000),
            webSearchCount: 0,
            configuration: gpt54Configuration,
            category: .chat,
            date: date
        )
    }

    private func collectNotices(from gate: SpendLimitGate) -> NoticeCollector {
        let collector = NoticeCollector()
        gate.onNotice = { collector.notices.append($0) }
        return collector
    }

    @MainActor final class NoticeCollector {
        var notices: [SpendLimitNotice] = []
    }

    @Test func spendFromModelsAndSpeechAddsUpForTheMonth() {
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        recordOneGPT54Request(into: fixture.languageModelLedger, on: today)
        recordOneGPT54Request(into: fixture.languageModelLedger, on: localNoon(year: 2026, month: 11, day: 30))
        fixture.speechLedger.record(SpeechServiceUsageTarget.elevenLabsVoice.report(characters: 10_000), date: today)

        let monthSpend = fixture.gate.monthSpend()
        #expect(monthSpend.dollarsByProvider.keys.count == 2)
        #expect(abs(monthSpend.spentDollars(for: openAIScope) - 2.5) <= 1e-9)
        #expect(abs(monthSpend.spentDollars(for: .provider(.service(.elevenLabs))) - 1.0) <= 1e-9)
        #expect(abs(monthSpend.totalDollars - 3.5) <= 1e-9)
        #expect(!monthSpend.isUnknown)
    }

    @Test func twoRequestsAtTheLimitStopTheThird() {
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        fixture.store.setLimit(5, for: openAIScope)
        recordOneGPT54Request(into: fixture.languageModelLedger, on: today)
        #expect(fixture.gate.check(languageModel: gpt54Configuration) == .allowed)
        recordOneGPT54Request(into: fixture.languageModelLedger, on: today)
        #expect(fixture.gate.check(languageModel: gpt54Configuration)
            == .stopped(SpendLimitReachedError(stopReason: .limitReached(
                SpendLimitStanding(scope: openAIScope, spentDollars: 5, limitDollars: 5)))))
    }

    @Test func theApproachingNoticeIsRaisedOnceAMonthPerLimitValue() {
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        let collector = collectNotices(from: fixture.gate)
        fixture.store.setLimit(3, for: openAIScope)
        recordOneGPT54Request(into: fixture.languageModelLedger, on: today)

        #expect(fixture.gate.check(languageModel: gpt54Configuration) == .allowed)
        #expect(fixture.gate.check(languageModel: gpt54Configuration) == .allowed)
        #expect(collector.notices.count == 1)
        #expect(collector.notices.first?.id == "2026-12|approaching|provider:openAI|3.00")
        #expect(collector.notices.first?.chatMessage == "OpenAI has used 83% of its $3.00 monthly limit.")
        #expect(collector.notices.first?.pillText == "OpenAI has used 83% of its monthly spend limit.")
        #expect(collector.notices.first?.actions == [.raiseLimit(openAIScope)])

        // Raising the limit changes the key, so the notice comes again at the new value.
        fixture.store.setLimit(3.1, for: openAIScope)
        #expect(fixture.gate.check(languageModel: gpt54Configuration) == .allowed)
        #expect(collector.notices.count == 2)
        #expect(collector.notices.last?.chatMessage == "OpenAI has used 81% of its $3.10 monthly limit.")
        #expect(fixture.gate.check(languageModel: gpt54Configuration) == .allowed)
        #expect(collector.notices.count == 2)
    }

    @Test func aQuietCheckRaisesNoNoticeAndLeavesItUnshown() {
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        let collector = collectNotices(from: fixture.gate)
        fixture.store.setLimit(2.5, for: openAIScope)
        recordOneGPT54Request(into: fixture.languageModelLedger, on: today)
        let reachedStanding = SpendLimitStanding(scope: openAIScope, spentDollars: 2.5, limitDollars: 2.5)

        #expect(fixture.gate.check(languageModel: gpt54Configuration, raisingNotices: false)
            == .stopped(SpendLimitReachedError(stopReason: .limitReached(reachedStanding))))
        #expect(fixture.gate.check(.service(.openAI), raisingNotices: false)
            == .stopped(SpendLimitReachedError(stopReason: .limitReached(reachedStanding))))
        #expect(collector.notices.isEmpty)
        #expect(!fixture.store.hasShownNotice(withKey: "2026-12|reached|provider:openAI|2.50"))

        // The quiet checks didn't mark it shown, so the check that admits or stops the turn still raises it.
        _ = fixture.gate.check(languageModel: gpt54Configuration)
        #expect(collector.notices.map(\.kind) == [.reached(reachedStanding)])
    }

    @Test func aQuietCheckNearTheLimitLeavesTheHeadsUpForTheModelThatAnswers() {
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        let collector = collectNotices(from: fixture.gate)
        fixture.store.setLimit(3, for: openAIScope)
        recordOneGPT54Request(into: fixture.languageModelLedger, on: today)

        #expect(fixture.gate.check(languageModel: gpt54Configuration, raisingNotices: false) == .allowed)
        #expect(collector.notices.isEmpty)
        #expect(fixture.gate.check(languageModel: gpt54Configuration) == .allowed)
        #expect(collector.notices.map(\.id) == ["2026-12|approaching|provider:openAI|3.00"])
    }

    @Test func aQuietCheckOfAnUnreadableMonthRaisesNothing() {
        let fixture = makeSpendLimitTestGate(today: today, languageModelUsageFileContents:
            "{\"version\":2,\"entries\":[\(unreadableDecemberModelEntryJSON)]}")
        defer { fixture.cleanUp() }
        let collector = collectNotices(from: fixture.gate)
        fixture.store.setLimit(5, for: openAIScope)

        #expect(fixture.gate.check(.service(.openAI), raisingNotices: false)
            == .stopped(SpendLimitReachedError(stopReason: .monthSpendUnknown(scope: openAIScope))))
        #expect(collector.notices.isEmpty)
        _ = fixture.gate.check(.service(.openAI))
        #expect(collector.notices.map(\.id) == ["2026-12|unknown"])
    }

    @Test func theTotalLimitsNoticeSpeaksForTheUser() {
        let notice = SpendLimitNotice(
            kind: .approaching(SpendLimitStanding(scope: .total, spentDollars: 8.5, limitDollars: 10)),
            id: "2026-12|approaching|total|10.00"
        )
        #expect(notice.chatMessage == "You've used 85% of your $10.00 monthly limit.")
        #expect(notice.pillText == "You've used 85% of your monthly spend limit.")
        #expect(notice.actions == [.raiseLimit(.total)])
    }

    @Test func theReachedNoticeIsRaisedOnceAndOffersRaiseAndSwitch() {
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        let collector = collectNotices(from: fixture.gate)
        fixture.store.setLimit(2.5, for: openAIScope)
        recordOneGPT54Request(into: fixture.languageModelLedger, on: today)

        _ = fixture.gate.check(languageModel: gpt54Configuration)
        _ = fixture.gate.check(languageModel: gpt54Configuration)
        #expect(collector.notices.count == 1)
        let notice = collector.notices[0]
        #expect(notice.id == "2026-12|reached|provider:openAI|2.50")
        #expect(notice.actions == [.raiseLimit(openAIScope), .switchModel])
        #expect(notice.chatMessage == "OpenAI is at its monthly spend limit ($2.50 of $2.50). Raise the limit or switch model.")
        let totalNotice = SpendLimitNotice(
            kind: .reached(SpendLimitStanding(scope: .total, spentDollars: 10, limitDollars: 10)),
            id: "2026-12|reached|total|10.00"
        )
        #expect(totalNotice.chatMessage == "Your monthly spend limit is reached ($10.00 of $10.00). Raise the limit or switch model.")
    }

    @Test func aNoticeNobodyReceivedIsNotUsedUp() {
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        fixture.store.setLimit(3, for: openAIScope)
        recordOneGPT54Request(into: fixture.languageModelLedger, on: today)
        #expect(fixture.gate.check(languageModel: gpt54Configuration) == .allowed)
        #expect(!fixture.store.hasShownNotice(withKey: "2026-12|approaching|provider:openAI|3.00"))

        let collector = collectNotices(from: fixture.gate)
        _ = fixture.gate.check(languageModel: gpt54Configuration)
        _ = fixture.gate.check(languageModel: gpt54Configuration)
        #expect(collector.notices.count == 1)
    }

    @Test func alwaysFreeAndMarkedFreeProvidersAreLeftOutOfTheTotal() {
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        fixture.store.setLimit(1, for: .total)
        let chatGPTPlanConfiguration = ProviderConfiguration(
            kind: .chatGPTPlan, displayName: "ChatGPT plan", baseURL: "", model: "gpt-5.4", supportsVision: false
        )
        fixture.languageModelLedger.record(
            usage: LanguageModelUsage(inputTokens: 5_000_000), webSearchCount: 0,
            configuration: chatGPTPlanConfiguration, category: .chat, date: today
        )
        #expect(fixture.gate.check(languageModel: chatGPTPlanConfiguration) == .allowed)
        #expect(fixture.gate.monthSpend().totalDollars == 0)

        let lanConfiguration = ProviderConfiguration(
            kind: .openAICompatible, displayName: "Home server", baseURL: "http://192.168.1.20:8000/v1",
            model: "home-model", supportsVision: false
        )
        let lanIdentity = UsageProviderIdentity.forLanguageModel(lanConfiguration)
        LanguageModelUserPrices.setPrices(
            LanguageModelTokenPrices(input: 2, output: 2),
            forModelKey: LanguageModelUsageLedger.modelKey(for: lanConfiguration),
            in: fixture.store.userDefaults
        )
        fixture.languageModelLedger.record(
            usage: LanguageModelUsage(inputTokens: 1_000_000), webSearchCount: 0,
            configuration: lanConfiguration, category: .chat, date: today
        )
        // Counted until the user says the host is free.
        #expect(abs(fixture.gate.monthSpend().totalDollars - 2) <= 1e-9)
        fixture.store.setMarkedFree(true, for: lanIdentity)
        #expect(fixture.gate.monthSpend().totalDollars == 0)
        #expect(fixture.gate.monthSpend().dollarsByProvider.isEmpty)
        #expect(fixture.gate.check(languageModel: lanConfiguration) == .allowed)
    }

    @Test func anUnreadableMonthStopsLimitedProvidersUntilTheUserCountsWhatIsReadable() {
        let fixture = makeSpendLimitTestGate(today: today, languageModelUsageFileContents:
            "{\"version\":2,\"entries\":[\(unreadableDecemberModelEntryJSON)]}")
        defer { fixture.cleanUp() }
        fixture.store.setLimit(5, for: openAIScope)
        #expect(fixture.gate.monthSpend().isUnknown)
        #expect(fixture.gate.check(.service(.openAI))
            == .stopped(SpendLimitReachedError(stopReason: .monthSpendUnknown(scope: openAIScope))))
        #expect(fixture.gate.check(.service(.anthropic)) == .allowed)
        fixture.store.acknowledgeUnreadableUsage(forMonthKey: "2026-12")
        #expect(fixture.gate.check(.service(.openAI)) == .allowed)
    }

    @Test func theUnknownNoticeIsRaisedOnceAMonth() {
        let fixture = makeSpendLimitTestGate(today: today, languageModelUsageFileContents:
            "{\"version\":2,\"entries\":[\(unreadableDecemberModelEntryJSON)]}")
        defer { fixture.cleanUp() }
        let collector = collectNotices(from: fixture.gate)
        fixture.store.setLimit(5, for: openAIScope)
        _ = fixture.gate.check(.service(.openAI))
        _ = fixture.gate.check(.service(.openAI))
        #expect(collector.notices.count == 1)
        #expect(collector.notices[0].id == "2026-12|unknown")
        #expect(collector.notices[0].actions == [.openUsageAndLimits])
        #expect(collector.notices[0].chatMessage
            == "elfhub couldn't read all of this month's usage, so it can't check your spend limits. Open Usage and limits to choose.")
    }

    @Test func messagesNameTheLimitAndHowToRaiseIt() {
        let providerError = sampleSpendLimitReachedError()
        #expect(providerError.errorDescription
            == "OpenAI is at its monthly spend limit ($5.00 of $5.00), so elfhub didn't send this. Raise the limit or switch model.")
        #expect(providerError.shortReason == "OpenAI's monthly spend limit is reached")
        #expect(providerError.pillText == "OpenAI is at its spend limit. Raise it in Settings.")
        #expect(providerError.spokenText == "OpenAI is at its monthly spend limit, so I didn't send that.")
        #expect(providerError.speechToTextRefusal == "OpenAI is at its spend limit, so speech-to-text is off. Raise it in Settings.")
        #expect(providerError.dictationCleanupNote == "OpenAI's spend limit is reached. Typed as heard.")
        #expect(providerError.voiceSkippedPillText == "Not spoken: OpenAI is at its spend limit.")

        let totalError = SpendLimitReachedError(stopReason: .limitReached(
            SpendLimitStanding(scope: .total, spentDollars: 12, limitDollars: 10)))
        #expect(totalError.errorDescription
            == "Your monthly spend limit is reached ($12.00 of $10.00), so elfhub didn't send this. Raise the limit or switch model.")
        #expect(totalError.shortReason == "your monthly spend limit is reached")
        #expect(totalError.pillText == "Your monthly spend limit is reached. Raise it in Settings.")
        #expect(totalError.spokenText == "Your monthly spend limit is reached, so I didn't send that.")
        #expect(totalError.speechToTextRefusal == "Your monthly spend limit is reached, so speech-to-text is off. Raise it in Settings.")
        #expect(totalError.dictationCleanupNote == "Your monthly spend limit is reached. Typed as heard.")
        #expect(totalError.voiceSkippedPillText == "Not spoken: your monthly spend limit is reached.")
        #expect(totalError.shortReasonStartingWithACapital == "Your monthly spend limit is reached")

        let unknownError = SpendLimitReachedError(stopReason: .monthSpendUnknown(scope: .total))
        #expect(unknownError.errorDescription
            == "elfhub couldn't read all of this month's usage, so it can't check your spend limits. Open Usage and limits to choose.")
        #expect(unknownError.shortReason == "this month's usage couldn't all be read, so spend limits can't be checked")
        #expect(unknownError.pillText == "This month's usage couldn't be read. Open Usage and limits in Settings.")
        #expect(unknownError.spokenText == "I couldn't check your spend limits, so I didn't send that.")
        #expect(unknownError.speechToTextRefusal
            == "This month's usage couldn't be read, so speech-to-text is off. Open Usage and limits in Settings.")
        #expect(unknownError.dictationCleanupNote == "This month's usage couldn't be read. Typed as heard.")
        #expect(unknownError.voiceSkippedPillText == "Not spoken: this month's usage couldn't be read.")
    }

    @MainActor final class GateClock {
        var now: Date
        var calendar: Calendar

        init(now: Date, timeZone: TimeZone) {
            self.now = now
            var calendarInTimeZone = Calendar(identifier: .gregorian)
            calendarInTimeZone.timeZone = timeZone
            self.calendar = calendarInTimeZone
        }

        func moveTo(timeZone: TimeZone) {
            calendar.timeZone = timeZone
        }
    }

    /// A gate over the fixture's store and ledgers whose clock and calendar the test moves.
    private func makeGate(
        spendLimitStore: SpendLimitStore,
        languageModelLedger: LanguageModelUsageLedger,
        speechLedger: SpeechServiceUsageLedger,
        clock: GateClock
    ) -> SpendLimitGate {
        SpendLimitGate(
            spendLimitStore: spendLimitStore,
            languageModelUsageLedger: languageModelLedger,
            speechServiceUsageLedger: speechLedger,
            now: { clock.now },
            currentCalendar: { clock.calendar }
        )
    }

    @Test func theMonthFollowsATimeZoneChangeWhileTheAppRuns() throws {
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        fixture.store.setLimit(2.5, for: openAIScope)
        // Filed mid-December in this Mac's own zone, so it's December wherever the gate's calendar is.
        recordOneGPT54Request(into: fixture.languageModelLedger, on: localNoon(year: 2026, month: 12, day: 15))

        // 20:00 UTC on 31 December is noon on the 31st at UTC−8 and 05:00 on 1 January at UTC+9.
        let newYearsEveInUTC = try #require(ISO8601DateFormatter().date(from: "2026-12-31T20:00:00Z"))
        let clock = GateClock(now: newYearsEveInUTC, timeZone: try #require(TimeZone(secondsFromGMT: -8 * 3600)))
        let gate = makeGate(
            spendLimitStore: fixture.store,
            languageModelLedger: fixture.languageModelLedger,
            speechLedger: fixture.speechLedger,
            clock: clock
        )
        #expect(gate.check(languageModel: gpt54Configuration) == .stopped(SpendLimitReachedError(stopReason: .limitReached(
            SpendLimitStanding(scope: openAIScope, spentDollars: 2.5, limitDollars: 2.5)))))

        // Flown to UTC+9 with the app open: the very next check counts January, as new entries are filed.
        clock.moveTo(timeZone: try #require(TimeZone(secondsFromGMT: 9 * 3600)))
        #expect(gate.check(languageModel: gpt54Configuration) == .allowed)
        #expect(gate.monthSpend().totalDollars == 0)
    }

    @Test func theMonthRollsOverAtLocalMidnight() throws {
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        fixture.store.setLimit(2.5, for: openAIScope)
        let utcPlusOne = try #require(TimeZone(secondsFromGMT: 3600))
        let clock = GateClock(now: try #require(ISO8601DateFormatter().date(from: "2026-12-31T22:30:00Z")), timeZone: utcPlusOne)  // 23:30
        let gate = makeGate(
            spendLimitStore: fixture.store,
            languageModelLedger: fixture.languageModelLedger,
            speechLedger: fixture.speechLedger,
            clock: clock
        )
        recordOneGPT54Request(into: fixture.languageModelLedger, on: localNoon(year: 2026, month: 12, day: 20))
        #expect(gate.check(languageModel: gpt54Configuration) != .allowed)
        clock.now = try #require(ISO8601DateFormatter().date(from: "2026-12-31T23:10:00Z"))  // 00:10 on 1 January
        #expect(gate.check(languageModel: gpt54Configuration) == .allowed)
    }

    @Test func noLimitsMeansNothingIsAddedUp() {
        let fixture = makeSpendLimitTestGate(today: today, languageModelUsageFileContents:
            "{\"version\":2,\"entries\":[\(unreadableDecemberModelEntryJSON)]}")
        defer { fixture.cleanUp() }
        let collector = collectNotices(from: fixture.gate)
        #expect(fixture.gate.check(.service(.openAI)) == .allowed)
        #expect(collector.notices.isEmpty)
    }
}
