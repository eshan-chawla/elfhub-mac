//
//  UsageAndLimitsViews.swift
//  elfhub
//
//  Settings › Usage & limits: what each provider cost, by day and by model,
//  against the monthly spend limits. From the top: this month against the
//  total limit (or Set total limit…, the page's one primary action); a banner
//  when some of this month's usage couldn't be read; the period; a stacked
//  bar chart of each provider's spend (Swift Charts, the four chart colours
//  plus Other); one card per provider with its limit, balance check, model
//  rows and the use a limit can't count; what kinds of work used the models;
//  how the estimate is made; Reset usage….
//
//  Everything shown is built once per render by `UsagePageModel.build` from
//  both ledgers' entries and the stored limits and prices, so no view body
//  adds up a month per card. Balances are asked for only when the user
//  presses Check balance.
//

import Charts
import SwiftUI

extension SpendLimitScope: Identifiable {
    var id: String { storageKey }
}

// MARK: - Limit meter

/// How far a monthly limit is used, as the meter and its words show it. The thresholds are the gate's own
/// (`SpendLimitPolicy`), so the page warns exactly when the chat's notices do.
enum UsageLimitMeterState: Equatable {
    case underWay
    /// From 80%: the nearest whole percent, never 100 before the limit is reached (as the notices count it).
    case approaching(percentUsed: Int)
    /// At or past the limit: paid requests under it are stopped.
    case reached

    init(spentDollars: Double, limitDollars: Double) {
        let standing = SpendLimitStanding(scope: .total, spentDollars: spentDollars, limitDollars: limitDollars)
        if spentDollars >= limitDollars {
            self = .reached
        } else if standing.fractionUsed >= SpendLimitPolicy.approachingFraction {
            self = .approaching(percentUsed: SpendLimitNotice.percentUsed(of: standing))
        } else {
            self = .underWay
        }
    }

    /// The words beside the warning icon; nil while the limit is comfortably far.
    var statusText: String? {
        switch self {
        case .underWay: return nil
        case .approaching(let percentUsed): return "\(percentUsed)% used"
        case .reached: return "Limit reached"
        }
    }
}

/// A thin meter: ink while the limit is far, the warning colour (with an icon and words under it) from 80%.
private struct UsageLimitMeter: View {
    let spentDollars: Double
    let limitDollars: Double

    private var meterState: UsageLimitMeterState {
        UsageLimitMeterState(spentDollars: spentDollars, limitDollars: limitDollars)
    }

    private var fractionUsed: Double {
        limitDollars > 0 ? min(1, max(0, spentDollars / limitDollars)) : 1
    }

    var body: some View {
        let isWarning = meterState != .underWay
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(isWarning ? DS.Colors.warningSoft : DS.Colors.surface3)
                    Capsule()
                        .fill(isWarning ? DS.Colors.warning : DS.Colors.accent)
                        .frame(width: max(fractionUsed > 0 ? 6 : 0, geometry.size.width * fractionUsed))
                }
            }
            .frame(height: 6)
            .accessibilityElement()
            .accessibilityLabel("Limit used")
            .accessibilityValue("\(Int((fractionUsed * 100).rounded())) percent")

            if let statusText = meterState.statusText {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(DS.Typography.interface(size: 10))
                    Text(statusText)
                        .font(DS.Typography.interface(size: 11, weight: .medium))
                }
                .foregroundColor(DS.Colors.warning)
            }
        }
    }
}

// MARK: - Small controls

/// A text-only button for secondary actions inside a line ("Change…", "Set price…"): muted, ink on hover.
private struct UsageTextButton: View {
    let title: String
    var helpText: String? = nil
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(DS.Typography.interface(size: 12, weight: .medium))
                .foregroundColor(isHovering ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                .underline(isHovering)
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .onHover { isHovering = $0 }
        .help(helpText ?? title)
    }
}

extension UsageChartSeries {
    /// The name in the legend, the hover readout and Swift Charts' style scale.
    var chartSeriesName: String {
        switch self {
        case .provider(let providerIdentity, _): return providerIdentity.displayName
        case .other: return "Other"
        }
    }

    var chartSeriesColor: Color {
        switch self {
        case .provider(_, let colorSlot):
            switch colorSlot {
            case 1: return DS.Colors.chartSeries1
            case 2: return DS.Colors.chartSeries2
            case 3: return DS.Colors.chartSeries3
            case 4: return DS.Colors.chartSeries4
            default: return DS.Colors.chartSeriesOther
            }
        case .other:
            return DS.Colors.chartSeriesOther
        }
    }
}

/// The key beside a series' name: a small square, as the bars are filled shapes.
private struct UsageChartSeriesSwatch: View {
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(color)
            .frame(width: 8, height: 8)
    }
}

// MARK: - The page

struct UsageAndLimitsPage: View {
    static let resetConfirmationMessage = "This clears every token count, speech-to-text second, voice character and cost elfhub has recorded on this Mac, so this month's spend limits count from zero again. Prices and limits you set stay."
    static let footnoteText = "Estimates from the price list. One request can go slightly over a limit."
    static let footnoteInfo = "Spend is estimated on this Mac from each provider's published prices. A limit is checked before each request, so the request that crosses it still finishes, and a stopped reply may not count all of its tokens."
    static let unreadableUsageBannerText = "Some of this month's usage couldn't be read. Limits stop requests until you choose."
    static let selectedPeriodStorageKey = "usageAndLimitsSelectedPeriod"

    /// The banner's ⓘ: where the usage that couldn't be read was kept, what counting from the rest means and, when a
    /// ledger couldn't make its copy, that nothing is being saved until Reset usage.
    static func unreadableUsageInfo(usageFolderPath: String, isSavingSuspended: Bool) -> String {
        var sentences = [
            "A newer version of elfhub may have recorded usage this one can't read. Nothing was thrown away: it's kept in "
                + "\(usageFolderPath), inside the usage files as it was, or as a copy named “<name>.unreadable-<date>.json” "
                + "when a whole file couldn't be read.",
            "Count from what's readable leaves that usage out of this month's spend, so limits can be checked again.",
        ]
        if isSavingSuspended {
            sentences.append(
                "A file couldn't be copied aside, so usage isn't being saved this session and the file stays as it was. "
                    + "Reset usage starts saving again (it clears all recorded usage, that file included)."
            )
        }
        return sentences.joined(separator: " ")
    }

    @ObservedObject private var usageLedger: LanguageModelUsageLedger
    @ObservedObject private var speechUsageLedger: SpeechServiceUsageLedger
    @ObservedObject private var spendLimitStore: SpendLimitStore
    @ObservedObject private var serviceAccountStore: ServiceAccountStore = .shared
    @ObservedObject private var balanceChecker: ProviderAccountBalanceChecker = .shared
    /// A "Raise limit" button elsewhere asks for a limit's editor through this; the page opens it and clears it.
    @Binding private var requestedSpendLimitScopeToEdit: SpendLimitScope?

    /// Kept in the same defaults as the limits: the app's own, a throwaway suite in tests.
    @AppStorage private var selectedPeriod: UsagePeriod
    @State private var languageModelUserPrices: [String: LanguageModelTokenPrices]
    @State private var speechServiceUserPrices: [String: Double]
    @State private var spendLimitScopeBeingEdited: SpendLimitScope?
    @State private var modelRowBeingPriced: UsageModelRowBeingPriced?
    @State private var isConfirmingReset = false
    /// The keys whose balances were asked for on this page, per provider, so a result shows without reading the
    /// Keychain on every render.
    @State private var balanceCheckTargetsByProviderStorageKey: [String: [UsageBalanceCheckTarget]] = [:]

    /// Each of the ledgers and the store is the app's shared one when nil (resolved here, on the main actor, rather
    /// than in a default argument).
    init(
        usageLedger: LanguageModelUsageLedger? = nil,
        speechUsageLedger: SpeechServiceUsageLedger? = nil,
        spendLimitStore: SpendLimitStore? = nil,
        requestedSpendLimitScopeToEdit: Binding<SpendLimitScope?> = .constant(nil)
    ) {
        let resolvedSpendLimitStore = spendLimitStore ?? .shared
        _usageLedger = ObservedObject(wrappedValue: usageLedger ?? .shared)
        _speechUsageLedger = ObservedObject(wrappedValue: speechUsageLedger ?? .shared)
        _spendLimitStore = ObservedObject(wrappedValue: resolvedSpendLimitStore)
        _requestedSpendLimitScopeToEdit = requestedSpendLimitScopeToEdit
        _selectedPeriod = AppStorage(wrappedValue: .thisMonth, Self.selectedPeriodStorageKey, store: resolvedSpendLimitStore.userDefaults)
        // The gate prices with what's in the store's defaults, so the page reads (and writes) the same ones.
        _languageModelUserPrices = State(initialValue: LanguageModelUserPrices.all(in: resolvedSpendLimitStore.userDefaults))
        _speechServiceUserPrices = State(initialValue: SpeechServiceUserPrices.all(in: resolvedSpendLimitStore.userDefaults))
    }

    var body: some View {
        let currentDate = Date()
        let calendar = Calendar.current
        let monthKey = SpendLimitMonth.monthKey(for: currentDate, calendar: calendar)
        // Read once per render: each ledger lists the usage folder for set-aside copies, so never per card.
        let hasUnreadableUsageThisMonth = usageLedger.hasUnreadableUsage(inMonthKey: monthKey)
            || speechUsageLedger.hasUnreadableUsage(inMonthKey: monthKey)
        let isMonthSpendUnknown = hasUnreadableUsageThisMonth && spendLimitStore.unreadableUsageAcknowledgedMonthKey != monthKey
        let pageModel = UsagePageModel.build(
            languageModelEntries: usageLedger.entries,
            speechEntries: speechUsageLedger.entries,
            period: selectedPeriod,
            today: currentDate,
            calendar: calendar,
            limits: spendLimitStore.limits,
            providerStorageKeysMarkedFree: spendLimitStore.providerStorageKeysMarkedFree,
            languageModelUserPrices: languageModelUserPrices,
            speechServiceUserPrices: speechServiceUserPrices,
            isMonthSpendUnknown: isMonthSpendUnknown,
            locale: .current
        )
        let modelKeysWithUserPrices = Set(languageModelUserPrices.keys).union(speechServiceUserPrices.keys)
        let isSavingSuspended = usageLedger.isSavingSuspended || speechUsageLedger.isSavingSuspended
        let hasNothingToReset = usageLedger.entries.isEmpty && speechUsageLedger.entries.isEmpty
            && !hasUnreadableUsageThisMonth && !isSavingSuspended

        VStack(alignment: .leading, spacing: 16) {
            UsageMonthHeaderView(
                monthHeader: pageModel.monthHeader,
                onEditTotalLimit: { spendLimitScopeBeingEdited = .total }
            )

            if pageModel.monthHeader.isUnknown {
                UsageUnreadableBanner(
                    info: Self.unreadableUsageInfo(usageFolderPath: usageFolderPath, isSavingSuspended: isSavingSuspended),
                    onCountFromWhatIsReadable: { spendLimitStore.acknowledgeUnreadableUsage(forMonthKey: monthKey) }
                )
            }

            spendSection(pageModel: pageModel, currentDate: currentDate, calendar: calendar)

            providersSection(pageModel: pageModel, modelKeysWithUserPrices: modelKeysWithUserPrices)

            VStack(alignment: .leading, spacing: 12) {
                SettingsInfoLine(info: Self.footnoteInfo) {
                    Text(Self.footnoteText)
                        .font(DS.Typography.interface(size: 12))
                        .foregroundColor(DS.Colors.textTertiary)
                }
                Button("Reset usage…") { isConfirmingReset = true }
                    .dsDestructiveSecondaryButtonStyle()
                    .disabled(hasNothingToReset)
            }
            .padding(.top, 4)
        }
        .sheet(item: $spendLimitScopeBeingEdited) { spendLimitScope in
            SpendLimitEditorSheet(scope: spendLimitScope, spendLimitStore: spendLimitStore)
        }
        .sheet(item: $modelRowBeingPriced) { modelRowBeingPriced in
            priceEditorSheet(for: modelRowBeingPriced)
        }
        .confirmationDialog("Reset usage?", isPresented: $isConfirmingReset, titleVisibility: .visible) {
            // Both ledgers, as before: the month's spend (and so every limit) starts again from zero.
            Button("Reset usage", role: .destructive) {
                usageLedger.resetUsage()
                speechUsageLedger.resetUsage()
            }
        } message: {
            Text(Self.resetConfirmationMessage)
        }
        .onAppear { openRequestedSpendLimitEditor() }
        .onChange(of: requestedSpendLimitScopeToEdit) { _, _ in openRequestedSpendLimitEditor() }
    }

    /// The words under the period's total.
    static func periodTotalCaption(for period: UsagePeriod) -> String {
        switch period {
        case .thisMonth: return "Estimated spend this month"
        case .lastMonth: return "Estimated spend last month"
        case .lastSevenDays: return "Estimated spend in the last 7 days"
        case .today: return "Estimated spend today"
        case .allTime: return "Estimated spend over all time"
        }
    }

    /// Where both usage files live, shortened with "~" for the banner's ⓘ.
    private var usageFolderPath: String {
        (speechUsageLedger.storageFileURL.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    private func openRequestedSpendLimitEditor() {
        guard let requestedSpendLimitScope = requestedSpendLimitScopeToEdit else { return }
        spendLimitScopeBeingEdited = requestedSpendLimitScope
        requestedSpendLimitScopeToEdit = nil
    }

    // MARK: Spend over the period

    private func spendSection(pageModel: UsagePageModel, currentDate: Date, calendar: Calendar) -> some View {
        let periodDollars = pageModel.providerCards.reduce(0) { $0 + $1.periodDollars }
        return SettingsSection(
            title: "Spend",
            trailingAccessory: AnyView(
                Picker("Period", selection: $selectedPeriod) {
                    ForEach(UsagePeriod.allCases) { period in
                        Text(period.title).tag(period)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .pointerCursor()
            )
        ) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(LanguageModelUsageFormatting.dollars(periodDollars))
                        .font(DS.Typography.interface(size: 22, weight: .semibold))
                        .foregroundColor(DS.Colors.textPrimary)
                    Text(Self.periodTotalCaption(for: selectedPeriod))
                        .font(DS.Typography.interface(size: 12))
                        .foregroundColor(DS.Colors.textTertiary)
                }
                if let chartModel = pageModel.chart {
                    UsageSpendChart(
                        chartModel: chartModel,
                        periodDayRange: selectedPeriod.dayRange(today: currentDate, calendar: calendar),
                        today: currentDate,
                        calendar: calendar
                    )
                } else if selectedPeriod != .today {
                    Text("No paid spend in this period.")
                        .font(DS.Typography.interface(size: 12))
                        .foregroundColor(DS.Colors.textTertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dsCard()
        }
    }

    // MARK: Providers

    private func providersSection(pageModel: UsagePageModel, modelKeysWithUserPrices: Set<String>) -> some View {
        SettingsSection(title: "By provider") {
            VStack(alignment: .leading, spacing: 10) {
                if pageModel.providerCards.isEmpty {
                    Text("No usage in this period yet.")
                        .font(DS.Typography.interface(size: 12))
                        .foregroundColor(DS.Colors.textTertiary)
                }
                ForEach(pageModel.providerCards) { providerCard in
                    UsageProviderCardView(
                        card: providerCard,
                        modelKeysWithUserPrices: modelKeysWithUserPrices,
                        balanceCheck: balanceCheck(for: providerCard),
                        onEditLimit: { spendLimitScopeBeingEdited = .provider(providerCard.providerIdentity) },
                        onSetPrice: { modelRow in
                            modelRowBeingPriced = UsageModelRowBeingPriced(
                                modelRow: modelRow,
                                providerName: providerCard.providerIdentity.displayName
                            )
                        },
                        onSetMarkedFree: { isMarkedFree in
                            spendLimitStore.setMarkedFree(isMarkedFree, for: providerCard.providerIdentity)
                        }
                    )
                }

                if !pageModel.kindsOfWork.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        SettingsRowDivider()
                        SettingsMoreDisclosure(title: "What used it") {
                            ForEach(pageModel.kindsOfWork) { kindOfWorkRow in
                                SettingsRowDivider()
                                UsageKindOfWorkRowView(kindOfWorkRow: kindOfWorkRow)
                            }
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
    }

    // MARK: Balances

    /// What the provider's card offers for its balance: nothing when the provider can't report one or no key is saved
    /// for it, else the button and whatever was asked for on this page.
    private func balanceCheck(for providerCard: UsageProviderCard) -> UsageBalanceCheck? {
        guard let serviceAccountKind = providerCard.providerIdentity.serviceAccountKind,
              let balanceService = ProviderAccountBalanceService.service(for: serviceAccountKind.provider),
              serviceAccountStore.accounts.contains(where: { $0.kind == serviceAccountKind }) else {
            return nil
        }
        let checkTargets = balanceCheckTargetsByProviderStorageKey[providerCard.id] ?? []
        return UsageBalanceCheck(
            serviceName: balanceService.displayName,
            results: checkTargets.map { checkTarget in
                UsageBalanceCheck.Result(
                    accountName: checkTarget.accountName,
                    checkState: balanceChecker.checkStatesByAccountIdentifier[checkTarget.balanceAccountIdentifier]
                )
            },
            showsAccountNames: checkTargets.count > 1,
            onCheck: { checkBalances(for: providerCard, serviceAccountKind: serviceAccountKind) }
        )
    }

    /// Only on press: reads this provider's keys and asks its service what's left (`ProviderAccountBalanceChecker`).
    private func checkBalances(for providerCard: UsageProviderCard, serviceAccountKind: ServiceAccountKind) {
        var checkTargets: [UsageBalanceCheckTarget] = []
        var balanceAccounts: [ProviderAccountBalanceAccount] = []
        for serviceAccount in serviceAccountStore.accounts where serviceAccount.kind == serviceAccountKind {
            guard let balanceAccount = ProviderAccountBalanceAccounts.balanceAccount(
                for: serviceAccount,
                serviceAccountStore: serviceAccountStore,
                languageModelConfigurations: []
            ) else { continue }
            checkTargets.append(UsageBalanceCheckTarget(accountName: serviceAccount.name, balanceAccountIdentifier: balanceAccount.id))
            balanceAccounts.append(balanceAccount)
        }
        balanceCheckTargetsByProviderStorageKey[providerCard.id] = checkTargets
        balanceChecker.check(balanceAccounts)
    }

    // MARK: Prices

    @ViewBuilder
    private func priceEditorSheet(for modelRowBeingPriced: UsageModelRowBeingPriced) -> some View {
        let modelRow = modelRowBeingPriced.modelRow
        switch modelRow.kind {
        case .languageModel:
            LanguageModelPriceEditorSheet(
                modelName: modelRow.title,
                providerName: modelRowBeingPriced.providerName,
                existingPrices: languageModelUserPrices[modelRow.modelKey],
                onSave: { newPrices in
                    LanguageModelUserPrices.setPrices(newPrices, forModelKey: modelRow.modelKey, in: spendLimitStore.userDefaults)
                    languageModelUserPrices = LanguageModelUserPrices.all(in: spendLimitStore.userDefaults)
                    self.modelRowBeingPriced = nil
                },
                onCancel: { self.modelRowBeingPriced = nil }
            )
        case .speechToText, .voice:
            SpeechServicePriceEditorSheet(
                modelName: modelRow.title,
                providerName: modelRowBeingPriced.providerName,
                layer: modelRow.kind == .speechToText ? .speechToText : .voice,
                existingPrice: speechServiceUserPrices[modelRow.modelKey],
                onSave: { newPrice in
                    SpeechServiceUserPrices.setPrice(newPrice, forModelKey: modelRow.modelKey, in: spendLimitStore.userDefaults)
                    speechServiceUserPrices = SpeechServiceUserPrices.all(in: spendLimitStore.userDefaults)
                    self.modelRowBeingPriced = nil
                },
                onCancel: { self.modelRowBeingPriced = nil }
            )
        }
    }
}

/// The row whose price sheet is open, with its provider's name for the sheet's explanation.
private struct UsageModelRowBeingPriced: Identifiable {
    let modelRow: UsageModelRow
    let providerName: String
    var id: String { modelRow.id }
}

/// One key whose balance was asked for on this page.
private struct UsageBalanceCheckTarget {
    let accountName: String
    /// `ProviderAccountBalanceAccount.id`, under which the checker keeps its answer.
    let balanceAccountIdentifier: String
}

/// What a provider card shows for its balance.
private struct UsageBalanceCheck {
    struct Result {
        let accountName: String
        let checkState: ProviderAccountBalanceChecker.CheckState?
    }

    let serviceName: String
    let results: [Result]
    /// With several keys, each answer says which key it's for.
    let showsAccountNames: Bool
    let onCheck: () -> Void

    var isChecking: Bool {
        results.contains { $0.checkState == .checking }
    }
}

// MARK: - This month

private struct UsageMonthHeaderView: View {
    let monthHeader: UsageMonthHeader
    let onEditTotalLimit: () -> Void

    var body: some View {
        let spentText = LanguageModelUsageFormatting.dollars(monthHeader.spentDollars)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    if let totalLimitDollars = monthHeader.totalLimitDollars {
                        Text("\(monthHeader.monthName): \(spentText) of \(LanguageModelUsageFormatting.dollars(totalLimitDollars))")
                            .font(DS.Typography.headingMedium)
                            .foregroundColor(DS.Colors.textPrimary)
                    } else {
                        Text("\(monthHeader.monthName): \(spentText)")
                            .font(DS.Typography.headingMedium)
                            .foregroundColor(DS.Colors.textPrimary)
                    }
                    SettingsRowDetail(text: "Estimated spend this month, across every paid provider.")
                }
                Spacer(minLength: 8)
                if monthHeader.totalLimitDollars != nil {
                    UsageTextButton(title: "Change limit…", helpText: "Change the monthly limit for all paid providers together", action: onEditTotalLimit)
                } else {
                    Button("Set total limit…", action: onEditTotalLimit)
                        .dsPrimaryButtonStyle(size: .small)
                        .help("Stop paid requests once this month's spend, all together, reaches an amount")
                }
            }
            if let totalLimitDollars = monthHeader.totalLimitDollars {
                UsageLimitMeter(spentDollars: monthHeader.spentDollars, limitDollars: totalLimitDollars)
            }
        }
    }
}

// MARK: - Unreadable usage

private struct UsageUnreadableBanner: View {
    let info: String
    let onCountFromWhatIsReadable: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(DS.Typography.interface(size: 13))
                .foregroundColor(DS.Colors.warning)
            VStack(alignment: .leading, spacing: 10) {
                SettingsInfoLine(info: info) {
                    Text(UsageAndLimitsPage.unreadableUsageBannerText)
                        .font(DS.Typography.interface(size: 13))
                        .foregroundColor(DS.Colors.textPrimary)
                }
                Button("Count from what's readable", action: onCountFromWhatIsReadable)
                    .dsSecondaryButtonStyle(size: .small)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous)
                .fill(DS.Colors.warningSoft)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous)
                .strokeBorder(DS.Colors.borderSubtle, lineWidth: 1)
        )
    }
}

// MARK: - The chart

/// Each provider's spend per day (per month for All time), stacked in fixed colour order: slot 1 at the bottom, Other on
/// top. Free providers are never in it. Hovering a day shows its providers and dollars; the provider cards below are its
/// table.
struct UsageSpendChart: View {
    let chartModel: UsageChartModel
    /// The days the period covers, so a day without spend keeps its place; nil for all time.
    let periodDayRange: UsageDayRange?
    let today: Date
    let calendar: Calendar

    @State private var selectedDate: Date?

    /// `initiallySelectedDate` shows that day's readout from the start (the snapshot tests use it; hover sets it in use).
    init(chartModel: UsageChartModel, periodDayRange: UsageDayRange?, today: Date, calendar: Calendar, initiallySelectedDate: Date? = nil) {
        self.chartModel = chartModel
        self.periodDayRange = periodDayRange
        self.today = today
        self.calendar = calendar
        _selectedDate = State(initialValue: initiallySelectedDate)
    }

    private static let plotHeight: CGFloat = 168
    private static let maximumBarWidth: CGFloat = 24
    /// Room the dollar labels take at the left of the plot, so bar widths can be worked out from the chart's width.
    private static let dollarAxisAllowance: CGFloat = 48

    /// One provider's (or Other's) part of one bar, with where it starts in its stack.
    fileprivate struct StackedSegment: Identifiable {
        let bucketStartDate: Date
        let bucketEndDate: Date
        let series: UsageChartSeries
        let dollarsBelow: Double
        let dollars: Double
        let isTopOfStack: Bool

        var id: String { "\(bucketStartDate.timeIntervalSinceReferenceDate)|\(series.chartSeriesName)" }
    }

    /// One bar: a day's (or month's) providers, bottom first.
    fileprivate struct Bucket: Identifiable {
        let startDate: Date
        let segments: [StackedSegment]

        var id: Date { startDate }
        var totalDollars: Double { segments.reduce(0) { $0 + $1.dollars } }
    }

    private var bucketUnit: Calendar.Component {
        chartModel.bucket == .month ? .month : .day
    }

    var body: some View {
        let buckets = makeBuckets()
        let domain = xDomain(buckets: buckets)
        let bucketCount = max(1, bucketCount(in: domain))
        let hoveredBucket = selectedDate.flatMap { bucket(containing: $0, in: buckets) }

        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geometry in
                let plotWidth = max(1, geometry.size.width - Self.dollarAxisAllowance)
                let bandWidth = plotWidth / CGFloat(bucketCount)
                // At most 24 pt, and always at least 2 pt of surface between neighbouring bars.
                let barWidth = max(2, min(Self.maximumBarWidth, bandWidth * 0.7, bandWidth - 2))
                chart(buckets: buckets, domain: domain, barWidth: barWidth, hoveredBucket: hoveredBucket)
            }
            .frame(height: Self.plotHeight + 24)

            legend
        }
    }

    // MARK: Data

    private func makeBuckets() -> [Bucket] {
        var buckets: [Bucket] = []
        var barsOfCurrentBucket: [UsageChartBar] = []
        // The bars come sorted by bucket, then by colour order, so each run of one bucket is one stack, bottom first.
        func closeCurrentBucket() {
            guard let firstBar = barsOfCurrentBucket.first,
                  let bucketStartDate = Self.date(ofDay: firstBar.bucketStartDay, calendar: calendar),
                  let bucketEndDate = calendar.date(byAdding: bucketUnit, value: 1, to: bucketStartDate) else {
                barsOfCurrentBucket = []
                return
            }
            var dollarsBelow = 0.0
            var segments: [StackedSegment] = []
            for (barIndex, bar) in barsOfCurrentBucket.enumerated() {
                segments.append(StackedSegment(
                    bucketStartDate: bucketStartDate,
                    bucketEndDate: bucketEndDate,
                    series: bar.series,
                    dollarsBelow: dollarsBelow,
                    dollars: bar.dollars,
                    isTopOfStack: barIndex == barsOfCurrentBucket.count - 1
                ))
                dollarsBelow += bar.dollars
            }
            buckets.append(Bucket(startDate: bucketStartDate, segments: segments))
            barsOfCurrentBucket = []
        }
        for bar in chartModel.bars {
            if let currentBucketDay = barsOfCurrentBucket.first?.bucketStartDay, currentBucketDay != bar.bucketStartDay {
                closeCurrentBucket()
            }
            barsOfCurrentBucket.append(bar)
        }
        closeCurrentBucket()
        return buckets
    }

    /// The period's days (or, for all time, the months from the first spend to this one), so the bars keep their places.
    private func xDomain(buckets: [Bucket]) -> ClosedRange<Date> {
        let firstBucketStart: Date
        let lastBucketStart: Date
        if chartModel.bucket == .day, let periodDayRange,
           let periodFirstDate = Self.date(ofDay: periodDayRange.firstDay, calendar: calendar),
           let periodLastDate = Self.date(ofDay: periodDayRange.lastDay, calendar: calendar) {
            firstBucketStart = periodFirstDate
            lastBucketStart = periodLastDate
        } else {
            let thisBucketStart = calendar.dateInterval(of: bucketUnit, for: today)?.start ?? today
            firstBucketStart = min(buckets.first?.startDate ?? thisBucketStart, thisBucketStart)
            lastBucketStart = max(buckets.last?.startDate ?? thisBucketStart, thisBucketStart)
        }
        let domainEnd = calendar.date(byAdding: bucketUnit, value: 1, to: lastBucketStart) ?? lastBucketStart
        return firstBucketStart...domainEnd
    }

    private func bucketCount(in domain: ClosedRange<Date>) -> Int {
        calendar.dateComponents([bucketUnit], from: domain.lowerBound, to: domain.upperBound).value(for: bucketUnit) ?? 1
    }

    private func bucket(containing date: Date, in buckets: [Bucket]) -> Bucket? {
        guard let bucketStart = calendar.dateInterval(of: bucketUnit, for: date)?.start else { return nil }
        return buckets.first { $0.startDate == bucketStart }
    }

    private func isInRightHalf(_ bucket: Bucket, of domain: ClosedRange<Date>) -> Bool {
        let domainMiddle = domain.lowerBound.addingTimeInterval(domain.upperBound.timeIntervalSince(domain.lowerBound) / 2)
        return bucket.startDate >= domainMiddle
    }

    /// The start of a "yyyy-MM-dd" day in the calendar's time zone.
    fileprivate static func date(ofDay day: String, calendar: Calendar) -> Date? {
        let dayParts = day.split(separator: "-").compactMap { Int($0) }
        guard dayParts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: dayParts[0], month: dayParts[1], day: dayParts[2]))
    }

    /// The x-axis ticks: one at the start of every day (or month), so a centred label sits in the middle of its own
    /// bucket, under its bar. Only about six of them carry words (`labeledAxisDates`).
    private func xAxisDates(in domain: ClosedRange<Date>, bucketCount: Int) -> [Date] {
        (0..<bucketCount).compactMap { bucketIndex in
            calendar.date(byAdding: bucketUnit, value: bucketIndex, to: domain.lowerBound)
        }
    }

    /// Every few ticks from the first, so there are about six labels.
    private func labeledAxisDates(from axisDates: [Date]) -> Set<Date> {
        let maximumLabelCount = 6
        let ticksPerLabel = max(1, Int((Double(axisDates.count) / Double(maximumLabelCount)).rounded(.up)))
        return Set(axisDates.enumerated().filter { $0.offset % ticksPerLabel == 0 }.map(\.element))
    }

    private func axisLabelText(for date: Date, domain: ClosedRange<Date>) -> String {
        switch chartModel.bucket {
        case .day:
            return date.formatted(.dateTime.month(.abbreviated).day())
        case .month:
            let spansYears = calendar.component(.year, from: domain.lowerBound)
                != calendar.component(.year, from: domain.upperBound.addingTimeInterval(-1))
            return spansYears
                ? date.formatted(.dateTime.month(.abbreviated).year(.twoDigits))
                : date.formatted(.dateTime.month(.abbreviated))
        }
    }

    private func readoutTitle(for bucket: Bucket) -> String {
        switch chartModel.bucket {
        case .day: return bucket.startDate.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        case .month: return bucket.startDate.formatted(.dateTime.month(.wide).year())
        }
    }

    /// $0, $5, $0.50, $1,200: whole dollars when the tick is whole.
    private static func axisDollarsText(_ dollars: Double) -> String {
        if dollars == dollars.rounded() {
            return "$" + dollars.formatted(.number.precision(.fractionLength(0)))
        }
        return "$" + dollars.formatted(.number.precision(.fractionLength(2)))
    }

    // MARK: Drawing

    private func chart(buckets: [Bucket], domain: ClosedRange<Date>, barWidth: CGFloat, hoveredBucket: Bucket?) -> some View {
        let segments = buckets.flatMap(\.segments)
        let axisDates = xAxisDates(in: domain, bucketCount: max(1, bucketCount(in: domain)))
        let labeledAxisDates = labeledAxisDates(from: axisDates)
        return Chart {
            // First, so the bars draw over it: the rule shows above the hovered bar without cutting through it.
            if let hoveredBucket {
                RuleMark(x: .value("Day", hoveredBucket.startDate, unit: bucketUnit))
                    .foregroundStyle(DS.Colors.borderStrong)
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
            ForEach(segments) { segment in
                segmentMarks(segment, barWidth: barWidth)
            }
            // Last, so the readout draws over the bars: an unseen rule at the same place carries it.
            if let hoveredBucket {
                RuleMark(x: .value("Day", hoveredBucket.startDate, unit: bucketUnit))
                    .foregroundStyle(Color.clear)
                    .accessibilityHidden(true)
                    .annotation(
                        // Beside the rule, toward the middle of the chart, so the readout never hides the bar it's about.
                        position: isInRightHalf(hoveredBucket, of: domain) ? .leading : .trailing,
                        alignment: .top,
                        spacing: 8,
                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                    ) {
                        UsageSpendChartReadout(title: readoutTitle(for: hoveredBucket), bucket: hoveredBucket)
                    }
            }
        }
        .chartForegroundStyleScale(
            domain: chartModel.series.map(\.chartSeriesName),
            range: chartModel.series.map(\.chartSeriesColor)
        )
        .chartLegend(.hidden)
        .chartXScale(domain: domain)
        .chartXAxis {
            AxisMarks(values: axisDates) { axisValue in
                // Centred between this tick and the next, which is one day (or month) on: the middle of the bar.
                AxisValueLabel(centered: true) {
                    if let axisDate = axisValue.as(Date.self), labeledAxisDates.contains(axisDate) {
                        Text(axisLabelText(for: axisDate, domain: domain))
                            .font(DS.Typography.interface(size: 10))
                            .foregroundColor(DS.Colors.textTertiary)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { axisValue in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1))
                    .foregroundStyle(DS.Colors.borderSubtle)
                AxisValueLabel {
                    if let dollars = axisValue.as(Double.self) {
                        Text(Self.axisDollarsText(dollars))
                            .font(DS.Typography.interface(size: 10))
                            .foregroundColor(DS.Colors.textTertiary)
                    }
                }
            }
        }
        .chartXSelection(value: $selectedDate)
        .chartOverlay { chartProxy in
            // Swift Charts selects on click and drag on the Mac; this follows the pointer, so hovering a day is enough.
            GeometryReader { geometry in
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { hoverPhase in
                        switch hoverPhase {
                        case .active(let pointerLocation):
                            guard let plotFrameAnchor = chartProxy.plotFrame else { return }
                            let plotFrame = geometry[plotFrameAnchor]
                            let pointerXInPlot = pointerLocation.x - plotFrame.origin.x
                            guard pointerXInPlot >= 0, pointerXInPlot <= plotFrame.width else {
                                selectedDate = nil
                                return
                            }
                            selectedDate = chartProxy.value(atX: pointerXInPlot, as: Date.self)
                        case .ended:
                            selectedDate = nil
                        }
                    }
            }
        }
        .accessibilityLabel(chartModel.bucket == .month ? "Spend by month" : "Spend by day")
    }

    /// A segment, square at its bottom and rounded only on top of the stack, with a 2 pt gap in the card's surface colour
    /// between it and the segment below (the gap separates neighbouring colours without drawing a border).
    @ChartContentBuilder
    private func segmentMarks(_ segment: StackedSegment, barWidth: CGFloat) -> some ChartContent {
        BarMark(
            x: .value("Day", segment.bucketStartDate, unit: bucketUnit),
            yStart: .value("Spend", segment.dollarsBelow),
            yEnd: .value("Spend", segment.dollarsBelow + segment.dollars),
            width: .fixed(barWidth)
        )
        .foregroundStyle(by: .value("Provider", segment.series.chartSeriesName))
        .cornerRadius(segment.isTopOfStack ? 4 : 0)
        .accessibilityLabel(segment.series.chartSeriesName)
        .accessibilityValue(LanguageModelUsageFormatting.dollars(segment.dollars))

        if segment.isTopOfStack {
            // The rounded mark rounds all four corners; this squares off its lower half so only the top is rounded.
            BarMark(
                x: .value("Day", segment.bucketStartDate, unit: bucketUnit),
                yStart: .value("Spend", segment.dollarsBelow),
                yEnd: .value("Spend", segment.dollarsBelow + segment.dollars / 2),
                width: .fixed(barWidth)
            )
            .foregroundStyle(by: .value("Provider", segment.series.chartSeriesName))
            .accessibilityHidden(true)
        }

        if segment.dollarsBelow > 0 {
            RuleMark(
                xStart: .value("Day", segment.bucketStartDate),
                xEnd: .value("Day", segment.bucketEndDate),
                y: .value("Spend", segment.dollarsBelow)
            )
            .foregroundStyle(DS.Colors.surface1)
            .lineStyle(StrokeStyle(lineWidth: 2))
            .accessibilityHidden(true)
        }
    }

    /// Below the chart, in colour order; names in text colours, the swatch carries the colour.
    private var legend: some View {
        HStack(spacing: 14) {
            ForEach(chartModel.series, id: \.chartSeriesName) { series in
                HStack(spacing: 6) {
                    UsageChartSeriesSwatch(color: series.chartSeriesColor)
                    Text(series.chartSeriesName)
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// The hover readout: the day, then each provider's dollars (value first, strong; the name secondary, keyed by its
/// colour), and the day's total when there's more than one.
private struct UsageSpendChartReadout: View {
    let title: String
    fileprivate let bucket: UsageSpendChart.Bucket

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(DS.Typography.interface(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)
            ForEach(bucket.segments) { segment in
                HStack(spacing: 6) {
                    UsageChartSeriesSwatch(color: segment.series.chartSeriesColor)
                    Text(LanguageModelUsageFormatting.dollars(segment.dollars))
                        .font(DS.Typography.interface(size: 12, weight: .semibold))
                        .foregroundColor(DS.Colors.textPrimary)
                        .monospacedDigit()
                    Text(segment.series.chartSeriesName)
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textSecondary)
                        .lineLimit(1)
                }
            }
            if bucket.segments.count > 1 {
                Text("\(LanguageModelUsageFormatting.dollars(bucket.totalDollars)) in all")
                    .font(DS.Typography.interface(size: 11, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                .fill(DS.Colors.surface1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                .strokeBorder(DS.Colors.borderSubtle, lineWidth: 1)
        )
        .dsShadow(.medium)
    }
}

// MARK: - Provider cards

/// One provider: what it cost in the period (or Free), its monthly limit, its balance on press, what a limit can't
/// count, Mark free for a server on the user's network, and each model with its units and cost.
struct UsageProviderCardView: View {
    let card: UsageProviderCard
    let modelKeysWithUserPrices: Set<String>
    fileprivate let balanceCheck: UsageBalanceCheck?
    let onEditLimit: () -> Void
    let onSetPrice: (UsageModelRow) -> Void
    let onSetMarkedFree: (Bool) -> Void

    static func requestsWithoutTokenCountsText(_ requestCount: Int) -> String {
        requestCount == 1
            ? "1 request had no token counts, so it isn't in the estimate."
            : "\(requestCount.formatted()) requests had no token counts, so they aren't in the estimate."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading
            if card.canSetLimit {
                limitLine
            }
            disclosures
            if !card.rows.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(card.rows) { modelRow in
                        SettingsRowDivider()
                        modelRowView(modelRow)
                    }
                }
            }
            actions
        }
        .dsCard(padding: DS.Spacing.md)
    }

    /// Use in the period, none of it priced.
    private var hasOnlyUnpricedUse: Bool {
        !card.rows.isEmpty && card.rows.allSatisfy { $0.costInDollars == nil }
    }

    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let chartSeries = card.chartSeries {
                UsageChartSeriesSwatch(color: chartSeries.chartSeriesColor)
                    .alignmentGuide(.firstTextBaseline) { dimensions in dimensions[.bottom] - 1 }
            }
            Text(card.providerIdentity.displayName)
                .font(DS.Typography.interface(size: 13, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            if card.isFree {
                DSStatusBadge(text: card.isMarkedFree ? "Marked free" : "Free", tone: .neutral)
            } else if hasOnlyUnpricedUse {
                // "$0.00" would read as free; nothing it used has a price yet.
                Text("No price")
                    .font(DS.Typography.interface(size: 13))
                    .foregroundColor(DS.Colors.textTertiary)
            } else {
                Text(LanguageModelUsageFormatting.dollars(card.periodDollars))
                    .font(DS.Typography.interface(size: 13, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                    .monospacedDigit()
            }
        }
    }

    @ViewBuilder
    private var limitLine: some View {
        let monthText = "This month: \(LanguageModelUsageFormatting.dollars(card.monthDollars))"
        if let monthLimitDollars = card.monthLimitDollars {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(monthText)
                        .font(DS.Typography.interface(size: 12))
                        .foregroundColor(DS.Colors.textSecondary)
                        .monospacedDigit()
                    Spacer(minLength: 8)
                    Text("Limit \(LanguageModelUsageFormatting.dollars(monthLimitDollars)) ·")
                        .font(DS.Typography.interface(size: 12))
                        .foregroundColor(DS.Colors.textSecondary)
                        .monospacedDigit()
                    UsageTextButton(title: "Change…", helpText: "Change \(card.providerIdentity.displayName)'s monthly limit", action: onEditLimit)
                }
                UsageLimitMeter(spentDollars: card.monthDollars, limitDollars: monthLimitDollars)
            }
        } else {
            HStack(alignment: .center, spacing: 8) {
                Text("No monthly limit")
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textTertiary)
                Spacer(minLength: 8)
                Button("Set limit…", action: onEditLimit)
                    .dsSecondaryButtonStyle(size: .small)
                    .help("Stop requests to \(card.providerIdentity.displayName) once this month's spend reaches an amount")
            }
        }
    }

    /// What the dollars leave out: use with no price that a limit can't see, and requests that sent no token counts.
    @ViewBuilder
    private var disclosures: some View {
        if card.showsNotCountedWarning {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.warning)
                Text("Some use here has no price, so limits don't count it.")
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if card.requestsWithoutTokenCounts > 0 {
            Text(Self.requestsWithoutTokenCountsText(card.requestsWithoutTokenCounts))
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func modelRowView(_ modelRow: UsageModelRow) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(modelRow.title)
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(unitsLine(for: modelRow))
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if modelRow.canSetPrice {
                UsageTextButton(
                    title: modelKeysWithUserPrices.contains(modelRow.modelKey) ? "Change price…" : "Set price…",
                    helpText: "This model isn't in elfhub's price list. Give it a price to count its cost.",
                    action: { onSetPrice(modelRow) }
                )
            }
            if !card.isFree {
                costText(for: modelRow)
                    .frame(minWidth: 64, alignment: .trailing)
            }
        }
        .padding(.vertical, 7)
    }

    private func unitsLine(for modelRow: UsageModelRow) -> String {
        let kindName: String
        switch modelRow.kind {
        case .languageModel: kindName = ""
        case .speechToText: kindName = "Speech-to-text · "
        case .voice: kindName = "Voice · "
        }
        let unpricedNote = modelRow.hasUnpricedUse && modelRow.costInDollars != nil ? " · some has no price" : ""
        return kindName + modelRow.unitsText + unpricedNote
    }

    private func costText(for modelRow: UsageModelRow) -> some View {
        Group {
            if let costInDollars = modelRow.costInDollars {
                Text(LanguageModelUsageFormatting.dollars(costInDollars))
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                    .monospacedDigit()
            } else {
                Text("No price")
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textTertiary)
            }
        }
    }

    /// Check balance and Mark free, when the provider offers them.
    @ViewBuilder
    private var actions: some View {
        let offersMarkFree = card.canBeMarkedFree
        if balanceCheck != nil || offersMarkFree {
            VStack(alignment: .leading, spacing: 8) {
                SettingsRowDivider()
                HStack(alignment: .center, spacing: 10) {
                    if let balanceCheck {
                        Button(balanceCheck.results.isEmpty ? "Check balance" : "Check balance again", action: balanceCheck.onCheck)
                            .dsSecondaryButtonStyle(size: .small)
                            .disabled(balanceCheck.isChecking)
                            .help("Asks \(balanceCheck.serviceName) what's left on your account, with this provider's keys")
                    }
                    if offersMarkFree {
                        if card.isMarkedFree {
                            Text("Marked free ·")
                                .font(DS.Typography.interface(size: 12))
                                .foregroundColor(DS.Colors.textSecondary)
                            UsageTextButton(
                                title: "Count its cost",
                                helpText: "Price this server's models and count them toward your limits again",
                                action: { onSetMarkedFree(false) }
                            )
                        } else {
                            Button("Mark free") { onSetMarkedFree(true) }
                                .dsSecondaryButtonStyle(size: .small)
                                .help("This server is on your own network, so no one bills for it: its use counts $0 and is never limited")
                        }
                    }
                    Spacer(minLength: 0)
                }
                if let balanceCheck {
                    ForEach(Array(balanceCheck.results.enumerated()), id: \.offset) { _, result in
                        balanceResultLine(result, showsAccountName: balanceCheck.showsAccountNames)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func balanceResultLine(_ result: UsageBalanceCheck.Result, showsAccountName: Bool) -> some View {
        let accountPrefix = showsAccountName ? "\(result.accountName): " : ""
        switch result.checkState {
        case .checked(let balance):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if balance.isRunningLow {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.warning)
                }
                Text(accountPrefix + balance.headline)
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                    .monospacedDigit()
                if let detail = balance.detail {
                    Text(detail)
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                        .lineLimit(1)
                }
            }
        case .failed(let message):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.circle")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.warning)
                Text(accountPrefix + message)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(accountPrefix + "Checking…")
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textTertiary)
            }
        case nil:
            EmptyView()
        }
    }
}

// MARK: - What used it

private struct UsageKindOfWorkRowView: View {
    let kindOfWorkRow: UsageKindOfWorkRow

    var body: some View {
        let totals = kindOfWorkRow.totals
        HStack(spacing: 10) {
            Text(kindOfWorkRow.category.displayName)
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textPrimary)
            Spacer(minLength: 8)
            Text(totals.requests == 1 ? "1 request" : "\(totals.requests.formatted()) requests")
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textTertiary)
                .monospacedDigit()
            Text("\(LanguageModelUsageFormatting.compactTokenCount(totals.totalTokens)) tokens")
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .monospacedDigit()
            Text(LanguageModelUsageFormatting.dollars(totals.costInDollars))
                .font(DS.Typography.interface(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textPrimary)
                .monospacedDigit()
                .frame(minWidth: 64, alignment: .trailing)
        }
        .padding(.vertical, 8)
    }
}

// MARK: - Limit editor

/// Setting, changing or removing one monthly limit: a provider's, or the total for every paid provider together.
struct SpendLimitEditorSheet: View {
    let scope: SpendLimitScope
    @ObservedObject private var spendLimitStore: SpendLimitStore

    @Environment(\.dismiss) private var dismiss
    @State private var limitText = ""

    init(scope: SpendLimitScope, spendLimitStore: SpendLimitStore) {
        self.scope = scope
        _spendLimitStore = ObservedObject(wrappedValue: spendLimitStore)
    }

    /// The dollars typed, or nil when it isn't a limit above zero. "1,000" and "1.000" with three digits after the
    /// separator are thousands; with one or two ("7,5", "12.50") it's the decimal point, as either is typed.
    static func limitDollars(fromText limitText: String) -> Double? {
        let digitsAndSeparators = limitText
            .replacingOccurrences(of: "$", with: "")
            .filter { !$0.isWhitespace }
        guard !digitsAndSeparators.isEmpty else { return nil }
        var normalizedText = digitsAndSeparators
        if let lastSeparatorIndex = digitsAndSeparators.lastIndex(where: { $0 == "," || $0 == "." }) {
            let digitsAfterLastSeparator = digitsAndSeparators[digitsAndSeparators.index(after: lastSeparatorIndex)...]
            let isDecimalSeparator = (1...2).contains(digitsAfterLastSeparator.count)
            let wholePart = digitsAndSeparators[..<lastSeparatorIndex].filter { $0 != "," && $0 != "." }
            normalizedText = isDecimalSeparator
                ? wholePart + "." + digitsAfterLastSeparator
                : wholePart + digitsAfterLastSeparator
        }
        guard let limitDollars = Double(normalizedText), limitDollars.isFinite, limitDollars > 0 else { return nil }
        return limitDollars
    }

    private var existingLimitDollars: Double? {
        spendLimitStore.limits.limitDollars(for: scope)
    }

    private var enteredLimitDollars: Double? {
        Self.limitDollars(fromText: limitText)
    }

    private var title: String {
        switch scope {
        case .total: return "Total monthly limit"
        case .provider(let providerIdentity): return "Monthly limit for \(providerIdentity.displayName)"
        }
    }

    private var explanation: String {
        switch scope {
        case .total:
            return "Once this month's estimated spend on every paid provider together reaches it, elfhub stops sending "
                + "paid requests until next month. You're told at 80%. Free models and services keep working."
        case .provider(let providerIdentity):
            return "Once this month's estimated spend on \(providerIdentity.displayName) reaches it, elfhub stops sending "
                + "it requests until next month. You're told at 80%."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(DS.Typography.headingSmall)
                    .foregroundColor(DS.Colors.textPrimary)
                Text(explanation)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DSTextField(
                label: "US dollars a month",
                placeholder: "20",
                text: $limitText,
                errorMessage: limitText.isEmpty || enteredLimitDollars != nil ? nil : "Type an amount above zero, like 20 or 12.50.",
                onSubmit: save
            )
            HStack(spacing: 8) {
                if existingLimitDollars != nil {
                    Button("Remove limit") {
                        spendLimitStore.setLimit(nil, for: scope)
                        dismiss()
                    }
                    .dsGhostButtonStyle(size: .small)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .dsSecondaryButtonStyle(size: .small)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(enteredLimitDollars == nil)
                    .dsPrimaryButtonStyle(size: .small)
            }
        }
        .padding(20)
        .frame(width: 400)
        .background(DS.Colors.background)
        .onAppear {
            guard let existingLimitDollars else { return }
            limitText = existingLimitDollars == existingLimitDollars.rounded()
                ? String(Int(existingLimitDollars))
                : String(format: "%.2f", existingLimitDollars)
        }
    }

    private func save() {
        guard let enteredLimitDollars else { return }
        spendLimitStore.setLimit(enteredLimitDollars, for: scope)
        dismiss()
    }
}
