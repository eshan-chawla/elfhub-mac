//
//  UsageAndLimitsViews.swift
//  elfhub
//
//  Settings › Usage and limits: what each provider cost, by day and by model,
//  against the monthly spend limits. From the top: this month against the
//  total limit (or Set total limit…, the page's one primary action); a note
//  when usage isn't being saved and a banner when some of this month's usage
//  couldn't be read; the period, which scopes everything below it; a stacked
//  bar chart of each provider's spend (Swift Charts, the four chart colours
//  plus Other); one card per provider with its limit, balance check, model
//  rows and the use a limit can't count; what kinds of work used the models;
//  how the estimate is made; Reset usage….
//
//  This month's total is said once, in the header: the chart stands alone on
//  This month, and a card says "This month" only when another period is shown.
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
        if SpendLimitPolicy.hasReached(spent: spentDollars, limit: limitDollars) {
            self = .reached
        } else if SpendLimitPolicy.isApproaching(spent: spentDollars, limit: limitDollars) {
            self = .approaching(percentUsed: SpendLimitNotice.percentUsed(of: standing))
        } else {
            self = .underWay
        }
    }

    /// The words beside the warning icon; nil while the limit is comfortably far.
    var statusText: String? {
        switch self {
        case .underWay: return nil
        case .approaching(let percentUsed): return String(localized: "\(percentUsed)% used", comment: "Usage and limits: share of a limit used.")
        case .reached: return String(localized: "Limit reached", comment: "Usage and limits: a limit is reached.")
        }
    }
}

/// A thin bar: ink while the limit is far, the warning colour from 80% (with `UsageLimitStatusLine` saying so).
private struct UsageLimitMeterBar: View {
    let spentDollars: Double
    let limitDollars: Double

    private var fractionUsed: Double {
        limitDollars > 0 ? min(1, max(0, spentDollars / limitDollars)) : 1
    }

    var body: some View {
        let isWarning = UsageLimitMeterState(spentDollars: spentDollars, limitDollars: limitDollars) != .underWay
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(isWarning ? DS.Colors.warningSoft : DS.Colors.borderSubtle)
                Capsule()
                    .fill(isWarning ? DS.Colors.warning : DS.Colors.accent)
                    .frame(width: max(fractionUsed > 0 ? 6 : 0, geometry.size.width * fractionUsed))
            }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel("Limit used")
        .accessibilityValue("\(Int((fractionUsed * 100).rounded())) percent")
    }
}

/// "⚠ 83% used" / "⚠ Limit reached" under a meter; nothing while the limit is far.
private struct UsageLimitStatusLine: View {
    let spentDollars: Double
    let limitDollars: Double

    var body: some View {
        if let statusText = UsageLimitMeterState(spentDollars: spentDollars, limitDollars: limitDollars).statusText {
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

// MARK: - Small controls

/// A text-only button for an action inside a line ("Change…", "Set price…"): ink with a light underline at rest, so it
/// reads as something to press before it's hovered; the underline darkens and a wash shows on hover.
private struct UsageTextButton: View {
    let title: String
    var helpText: String? = nil
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(DS.Typography.interface(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textPrimary)
                .underline(true, color: isHovering ? DS.Colors.textPrimary : DS.Colors.borderStrong)
                .padding(.horizontal, 3)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(isHovering ? DS.Colors.contrastTint.opacity(0.06) : Color.clear)
                )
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
        case .other: return String(localized: "Other", comment: "Usage chart: legend name of the smaller providers together.")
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
        RoundedRectangle(cornerRadius: DS.CornerRadius.chartSwatch, style: .continuous)
            .fill(color)
            .frame(width: 8, height: 8)
    }
}

// MARK: - The page

struct UsageAndLimitsPage: View {
    static let resetConfirmationMessage = String(
        localized: "This clears every token count, speech-to-text second, voice character and cost elfhub has recorded on this Mac, so this month's spend limits count from zero again. Prices and limits you set stay.",
        comment: "Usage and limits: Reset usage confirmation message."
    )
    static let footnoteText = String(
        localized: "Estimates from the price list. A turn under way can go over a limit.",
        comment: "Usage and limits: footnote under the providers."
    )
    /// How hard a limit is: background requests and screen steps are checked one by one, a chat or voice turn only as
    /// it starts (never mid-reply), so the turn's later rounds can take spend past the limit.
    static let footnoteInfo = String(
        localized: "Spend is estimated on this Mac from each provider's published prices. Background requests and screen steps are checked against your limits before each one; a chat or voice turn is checked once, when it starts. So a turn already under way finishes and can take spend past a limit, and a stopped reply may not count all of its tokens.",
        comment: "Usage and limits: info beside the footnote."
    )
    static let monthHeaderInfo = String(
        localized: "This month's estimated spend on every paid provider together. Free models and services, and servers you marked free, aren't counted.",
        comment: "Usage and limits: info beside this month's total."
    )
    static let savingSuspendedNoteText = String(
        localized: "Usage isn't being saved this session. Reset usage starts saving again.",
        comment: "Usage and limits: note while usage can't be saved."
    )
    static let savingSuspendedNoteInfo = String(
        localized: "A usage file couldn't be read or copied aside, so elfhub leaves it exactly as it was and writes no usage until it's cleared. What's used now counts until elfhub quits. Reset usage clears all recorded usage, that file included, and starts saving again.",
        comment: "Usage and limits: info beside the note while usage can't be saved."
    )
    static let noUsageYetText = String(
        localized: "No usage yet. What each provider costs shows here once you use it.",
        comment: "Usage and limits: empty state."
    )
    static let noUsageInPeriodText = String(
        localized: "No usage in this period.",
        comment: "Usage and limits: empty state for the chosen period."
    )
    static let selectedPeriodStorageKey = "usageAndLimitsSelectedPeriod"

    /// The banner while this month's spend is unknown. With a limit set, the gate is stopping limited requests; with none,
    /// nothing is stopped and only the totals here are short.
    static func unreadableUsageBannerText(anyLimitIsSet: Bool) -> String {
        anyLimitIsSet
            ? String(
                localized: "Some of this month's usage couldn't be read. Limits stop requests until you choose.",
                comment: "Usage and limits: banner when usage can't be read and a limit is set."
            )
            : String(
                localized: "Some of this month's usage couldn't be read, so these totals may be low.",
                comment: "Usage and limits: banner when usage can't be read and no limit is set."
            )
    }

    /// The banner's ⓘ: where the usage that couldn't be read was kept, what counting from the rest means and, when a
    /// ledger couldn't make its copy, that nothing is being saved until Reset usage.
    static func unreadableUsageInfo(usageFolderPath: String, isSavingSuspended: Bool) -> String {
        var sentences = [
            String(
                localized: "A newer version of elfhub may have recorded usage this one can't read. Nothing was thrown away: it's kept in \(usageFolderPath), inside the usage files as it was, or as a copy named “<name>.unreadable-<date>.json” when a whole file couldn't be read.",
                comment: "Usage and limits: info on the unreadable-usage banner; the argument is a folder."
            ),
            String(
                localized: "Count from what's readable leaves that usage out of this month's spend, so limits can be checked again.",
                comment: "Usage and limits: info on the unreadable-usage banner."
            ),
        ]
        if isSavingSuspended {
            sentences.append(
                String(
                    localized: "A file couldn't be copied aside, so usage isn't being saved this session and the file stays as it was. Reset usage starts saving again (it clears all recorded usage, that file included).",
                    comment: "Usage and limits: info on the unreadable-usage banner while usage isn't saved."
                )
            )
        }
        return sentences.joined(separator: " ")
    }

    /// Whether the page says "No usage yet…": said once, when nothing readable is recorded, unless the unreadable banner
    /// is up (the month is unknown) and speaks instead. Once the user counted from what's readable the banner is gone, so
    /// this shows even though unreadable usage is still kept.
    static func showsNoUsageYet(hasAnyRecordedUsage: Bool, isMonthSpendUnknown: Bool) -> Bool {
        !hasAnyRecordedUsage && !isMonthSpendUnknown
    }

    /// The short name of a period other than This month, beside a figure that isn't this month's ("Last month · $4.20");
    /// nil for This month, whose total is the header's.
    static func periodLabel(for period: UsagePeriod) -> String? {
        switch period {
        case .thisMonth: return nil
        case .lastMonth: return String(localized: "Last month", comment: "Usage and limits: period name beside a figure.")
        case .lastSevenDays: return String(localized: "Last 7 days", comment: "Usage and limits: period name beside a figure.")
        case .today: return String(localized: "Today", comment: "Usage and limits: period name beside a figure.")
        case .allTime: return String(localized: "All time", comment: "Usage and limits: period name beside a figure.")
        }
    }

    /// What to do with a limit editor asked for from elsewhere (a "Raise limit" button). SwiftUI shows one sheet at a
    /// time, so while a price sheet is open it closes first and the editor opens once it's gone.
    enum SpendLimitEditorOpening: Equatable {
        case openNow(SpendLimitScope)
        case closePriceSheetThenOpen(SpendLimitScope)
    }

    static func spendLimitEditorOpening(forRequestedScope requestedScope: SpendLimitScope?, isPriceSheetOpen: Bool) -> SpendLimitEditorOpening? {
        guard let requestedScope else { return nil }
        return isPriceSheetOpen ? .closePriceSheetThenOpen(requestedScope) : .openNow(requestedScope)
    }

    /// Reset usage: both ledgers start empty (which also lifts a suspension and removes set-aside copies), and the notices
    /// already shown this month are forgotten, so the 80% heads-up comes again as spend climbs back.
    static func resetAllUsage(
        usageLedger: LanguageModelUsageLedger,
        speechUsageLedger: SpeechServiceUsageLedger,
        spendLimitStore: SpendLimitStore
    ) {
        usageLedger.resetUsage()
        speechUsageLedger.resetUsage()
        spendLimitStore.forgetNoticesShown()
    }

    /// The service a provider's card asks for its balance: only a provider that reports one (OpenRouter, DeepSeek,
    /// ElevenLabs), and only with a key saved for it. A custom host never.
    static func balanceService(
        for providerIdentity: UsageProviderIdentity,
        savedAccountKinds: Set<ServiceAccountKind>
    ) -> ProviderAccountBalanceService? {
        guard let serviceAccountKind = providerIdentity.serviceAccountKind,
              let balanceService = ProviderAccountBalanceService.service(for: serviceAccountKind.provider),
              savedAccountKinds.contains(serviceAccountKind) else {
            return nil
        }
        return balanceService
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
    /// A limit asked for while a price sheet was open, opened once that sheet is gone.
    @State private var spendLimitScopeToOpenAfterPriceSheet: SpendLimitScope?
    @State private var isConfirmingReset = false
    /// The keys whose balances were asked for on this page, per provider, so a result shows without reading the
    /// Keychain on every render. An empty list after a press means no key could be read.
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
        // Read once per render (each ledger lists the usage folder), and judged by the gate's own rule.
        let hasUnreadableUsageThisMonth = SpendLimitGate.hasUnreadableUsage(
            languageModelUsageLedger: usageLedger,
            speechServiceUsageLedger: speechUsageLedger,
            monthKey: monthKey
        )
        let isMonthSpendUnknown = SpendLimitGate.isMonthSpendUnknown(
            hasUnreadableUsage: hasUnreadableUsageThisMonth,
            unreadableUsageAcknowledgedMonthKey: spendLimitStore.unreadableUsageAcknowledgedMonthKey,
            monthKey: monthKey
        )
        let limits = spendLimitStore.limits
        let pageModel = UsagePageModel.build(
            languageModelEntries: usageLedger.entries,
            speechEntries: speechUsageLedger.entries,
            period: selectedPeriod,
            today: currentDate,
            calendar: calendar,
            limits: limits,
            providerStorageKeysMarkedFree: spendLimitStore.providerStorageKeysMarkedFree,
            languageModelUserPrices: languageModelUserPrices,
            speechServiceUserPrices: speechServiceUserPrices,
            isMonthSpendUnknown: isMonthSpendUnknown,
            locale: .current
        )
        let modelKeysWithUserPrices = Set(languageModelUserPrices.keys).union(speechServiceUserPrices.keys)
        let isSavingSuspended = usageLedger.isSavingSuspended || speechUsageLedger.isSavingSuspended
        let hasAnyRecordedUsage = !usageLedger.entries.isEmpty || !speechUsageLedger.entries.isEmpty
        let hasNothingToReset = !hasAnyRecordedUsage && !hasUnreadableUsageThisMonth && !isSavingSuspended
        let anyLimitIsSet = limits.totalDollars != nil || !limits.dollarsByProviderStorageKey.isEmpty
        let savedAccountKinds = Set(serviceAccountStore.accounts.map(\.kind))

        VStack(alignment: .leading, spacing: 16) {
            UsageMonthHeaderView(
                monthHeader: pageModel.monthHeader,
                onEditTotalLimit: { spendLimitScopeBeingEdited = .total }
            )

            if pageModel.monthHeader.isUnknown {
                UsageUnreadableBanner(
                    text: Self.unreadableUsageBannerText(anyLimitIsSet: anyLimitIsSet),
                    info: Self.unreadableUsageInfo(usageFolderPath: usageFolderPath, isSavingSuspended: isSavingSuspended),
                    onCountFromWhatIsReadable: { spendLimitStore.acknowledgeUnreadableUsage(forMonthKey: monthKey) }
                )
            }

            // Shown whatever was chosen about the unreadable usage: the banner goes once that's chosen, this stays.
            if isSavingSuspended {
                UsageSavingSuspendedNote()
            }

            if hasAnyRecordedUsage {
                periodRow(pageModel: pageModel)
                if pageModel.providerCards.isEmpty {
                    Text(Self.noUsageInPeriodText)
                        .font(DS.Typography.interface(size: 12))
                        .foregroundColor(DS.Colors.textTertiary)
                } else {
                    if let chartModel = pageModel.chart {
                        UsageSpendChart(
                            chartModel: chartModel,
                            periodDayRange: selectedPeriod.dayRange(today: currentDate, calendar: calendar),
                            today: currentDate,
                            calendar: calendar
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .dsCard()
                    }
                    providersSection(
                        pageModel: pageModel,
                        modelKeysWithUserPrices: modelKeysWithUserPrices,
                        savedAccountKinds: savedAccountKinds
                    )
                }
            } else if Self.showsNoUsageYet(hasAnyRecordedUsage: hasAnyRecordedUsage, isMonthSpendUnknown: isMonthSpendUnknown) {
                Text(Self.noUsageYetText)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textTertiary)
            }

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
        .sheet(item: $modelRowBeingPriced, onDismiss: openSpendLimitEditorWaitingForPriceSheet) { modelRowBeingPriced in
            priceEditorSheet(for: modelRowBeingPriced)
        }
        .confirmationDialog("Reset usage?", isPresented: $isConfirmingReset, titleVisibility: .visible) {
            Button("Reset usage", role: .destructive) {
                Self.resetAllUsage(usageLedger: usageLedger, speechUsageLedger: speechUsageLedger, spendLimitStore: spendLimitStore)
            }
        } message: {
            Text(Self.resetConfirmationMessage)
        }
        .onAppear { openRequestedSpendLimitEditor() }
        .onChange(of: requestedSpendLimitScopeToEdit) { _, _ in openRequestedSpendLimitEditor() }
    }

    /// Where both usage files live, shortened with "~" for the banner's ⓘ.
    private var usageFolderPath: String {
        (speechUsageLedger.storageFileURL.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    private func openRequestedSpendLimitEditor() {
        guard let spendLimitEditorOpening = Self.spendLimitEditorOpening(
            forRequestedScope: requestedSpendLimitScopeToEdit,
            isPriceSheetOpen: modelRowBeingPriced != nil
        ) else { return }
        requestedSpendLimitScopeToEdit = nil
        switch spendLimitEditorOpening {
        case .openNow(let spendLimitScope):
            spendLimitScopeBeingEdited = spendLimitScope
        case .closePriceSheetThenOpen(let spendLimitScope):
            spendLimitScopeToOpenAfterPriceSheet = spendLimitScope
            modelRowBeingPriced = nil
        }
    }

    private func openSpendLimitEditorWaitingForPriceSheet() {
        guard let spendLimitScope = spendLimitScopeToOpenAfterPriceSheet else { return }
        spendLimitScopeToOpenAfterPriceSheet = nil
        spendLimitScopeBeingEdited = spendLimitScope
    }

    // MARK: Period

    /// The period scopes the chart, the cards and the kinds of work, so it sits above all of them. Beside it, a period
    /// other than This month says its own total; This month's is the header's.
    private func periodRow(pageModel: UsagePageModel) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Picker("Period", selection: $selectedPeriod) {
                ForEach(UsagePeriod.allCases) { period in
                    Text(period.title).tag(period)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .pointerCursor()

            Spacer(minLength: 8)

            if let periodLabel = Self.periodLabel(for: selectedPeriod), !pageModel.providerCards.isEmpty {
                let periodDollars = pageModel.providerCards.reduce(0) { $0 + $1.periodDollars }
                HStack(spacing: 0) {
                    Text(verbatim: "\(periodLabel) · ")
                        .font(DS.Typography.interface(size: 13))
                        .foregroundColor(DS.Colors.textSecondary)
                    Text(LanguageModelUsageFormatting.dollars(periodDollars))
                        .font(DS.Typography.interface(size: 13, weight: .semibold))
                        .foregroundColor(DS.Colors.textPrimary)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: Providers

    private func providersSection(
        pageModel: UsagePageModel,
        modelKeysWithUserPrices: Set<String>,
        savedAccountKinds: Set<ServiceAccountKind>
    ) -> some View {
        SettingsSection(title: String(localized: "By provider", comment: "Usage and limits: section of provider cards.")) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(pageModel.providerCards) { providerCard in
                    UsageProviderCardView(
                        card: providerCard,
                        periodLabel: Self.periodLabel(for: selectedPeriod),
                        isMonthSpendUnknown: pageModel.monthHeader.isUnknown,
                        modelKeysWithUserPrices: modelKeysWithUserPrices,
                        balanceCheck: balanceCheck(for: providerCard, savedAccountKinds: savedAccountKinds),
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
                        // Language models only: speech-to-text and voices aren't split by kind of work.
                        SettingsMoreDisclosure(title: String(localized: "What used the models", comment: "Usage and limits: disclosure.")) {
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
    private func balanceCheck(for providerCard: UsageProviderCard, savedAccountKinds: Set<ServiceAccountKind>) -> UsageBalanceCheck? {
        guard let balanceService = Self.balanceService(for: providerCard.providerIdentity, savedAccountKinds: savedAccountKinds),
              let serviceAccountKind = providerCard.providerIdentity.serviceAccountKind else {
            return nil
        }
        let checkTargets = balanceCheckTargetsByProviderStorageKey[providerCard.id]
        return UsageBalanceCheck(
            serviceName: balanceService.displayName,
            results: (checkTargets ?? []).map { checkTarget in
                UsageBalanceCheck.Result(
                    accountName: checkTarget.accountName,
                    checkState: balanceChecker.checkStatesByAccountIdentifier[checkTarget.balanceAccountIdentifier]
                )
            },
            showsAccountNames: (checkTargets?.count ?? 0) > 1,
            couldNotReadAnyKey: checkTargets?.isEmpty == true,
            savedKeyCount: serviceAccountStore.accounts.filter { $0.kind == serviceAccountKind }.count,
            onCheck: { checkBalances(for: providerCard, serviceAccountKind: serviceAccountKind) }
        )
    }

    /// Only on press: reads this provider's keys and asks its service what's left (`ProviderAccountBalanceChecker`).
    private func checkBalances(for providerCard: UsageProviderCard, serviceAccountKind: ServiceAccountKind) {
        var checkTargets: [UsageBalanceCheckTarget] = []
        var balanceAccounts: [ProviderAccountBalanceAccount] = []
        for serviceAccount in serviceAccountStore.accounts where serviceAccount.kind == serviceAccountKind {
            // Nil when the Keychain doesn't give the key back (locked, refused, or removed outside elfhub).
            guard let balanceAccount = ProviderAccountBalanceAccounts.balanceAccount(
                for: serviceAccount,
                serviceAccountStore: serviceAccountStore,
                languageModelConfigurations: []
            ) else { continue }
            checkTargets.append(UsageBalanceCheckTarget(accountName: serviceAccount.name, balanceAccountIdentifier: balanceAccount.id))
            balanceAccounts.append(balanceAccount)
        }
        balanceCheckTargetsByProviderStorageKey[providerCard.id] = checkTargets
        if !balanceAccounts.isEmpty {
            balanceChecker.check(balanceAccounts)
        }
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
    /// The button was pressed but no key of this provider's could be read, so nothing was asked.
    let couldNotReadAnyKey: Bool
    let savedKeyCount: Int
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                HStack(alignment: .center, spacing: 6) {
                    Text(UsageMonthHeaderView.title(for: monthHeader))
                        .font(DS.Typography.headingMedium)
                        .foregroundColor(DS.Colors.textPrimary)
                        .monospacedDigit()
                    SettingsInfoButton(explanation: UsageAndLimitsPage.monthHeaderInfo)
                }
                Spacer(minLength: 8)
                if monthHeader.totalLimitDollars != nil {
                    UsageTextButton(
                        title: String(localized: "Change limit…", comment: "Usage and limits: button that changes the total limit."),
                        helpText: String(
                            localized: "Change the monthly limit for all paid providers together",
                            comment: "Usage and limits: help of Change limit…."
                        ),
                        action: onEditTotalLimit
                    )
                } else {
                    Button("Set total limit…", action: onEditTotalLimit)
                        .dsPrimaryButtonStyle(size: .small)
                        .help("Stop paid requests once this month's spend, all together, reaches an amount")
                }
            }
            // While some of the month couldn't be read the total is only a floor, so no meter pretends to know how far
            // the limit is.
            if let totalLimitDollars = monthHeader.totalLimitDollars, !monthHeader.isUnknown {
                UsageLimitMeterBar(spentDollars: monthHeader.spentDollars, limitDollars: totalLimitDollars)
                UsageLimitStatusLine(spentDollars: monthHeader.spentDollars, limitDollars: totalLimitDollars)
            }
        }
    }

    /// "December: $12.40 of $50.00", "December: $12.40", or "December: at least $12.40 …" while some of the month's usage
    /// couldn't be read.
    static func title(for monthHeader: UsageMonthHeader) -> String {
        let spentText = LanguageModelUsageFormatting.dollars(monthHeader.spentDollars)
        let monthName = monthHeader.monthName
        guard let totalLimitDollars = monthHeader.totalLimitDollars else {
            return monthHeader.isUnknown
                ? String(localized: "\(monthName): at least \(spentText)", comment: "Usage and limits: month total, some usage unreadable.")
                : String(localized: "\(monthName): \(spentText)", comment: "Usage and limits: month total; arguments: month, amount.")
        }
        let limitText = LanguageModelUsageFormatting.dollars(totalLimitDollars)
        return monthHeader.isUnknown
            ? String(
                localized: "\(monthName): at least \(spentText) of \(limitText)",
                comment: "Usage and limits: month total and limit, some usage unreadable."
            )
            : String(localized: "\(monthName): \(spentText) of \(limitText)", comment: "Usage and limits: month total and limit.")
    }
}

extension UsageAndLimitsPage {
    /// The header's words, for tests: see `UsageMonthHeaderView.title(for:)`.
    static func monthHeaderTitle(for monthHeader: UsageMonthHeader) -> String {
        UsageMonthHeaderView.title(for: monthHeader)
    }
}

// MARK: - Unreadable usage and saving

private struct UsageUnreadableBanner: View {
    let text: String
    let info: String
    let onCountFromWhatIsReadable: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(DS.Typography.interface(size: 13))
                .foregroundColor(DS.Colors.warning)
            VStack(alignment: .leading, spacing: 10) {
                SettingsInfoLine(info: info) {
                    Text(text)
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
                .strokeBorder(DS.Colors.warningBorder, lineWidth: 1)
        )
    }
}

/// One line while a ledger writes nothing (a file it couldn't copy aside is left exactly as it was).
private struct UsageSavingSuspendedNote: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.warning)
            SettingsInfoLine(info: UsageAndLimitsPage.savingSuspendedNoteInfo) {
                Text(UsageAndLimitsPage.savingSuspendedNoteText)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textPrimary)
            }
        }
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
    struct StackedSegment: Identifiable, Equatable {
        let bucketStartDate: Date
        let bucketEndDate: Date
        let series: UsageChartSeries
        let dollarsBelow: Double
        let dollars: Double
        let isTopOfStack: Bool

        var id: String { "\(bucketStartDate.timeIntervalSinceReferenceDate)|\(series.chartSeriesName)" }
    }

    /// One bar: a day's (or month's) providers, bottom first.
    struct Bucket: Identifiable, Equatable {
        let startDate: Date
        let segments: [StackedSegment]

        var id: Date { startDate }
        var totalDollars: Double { segments.reduce(0) { $0 + $1.dollars } }
    }

    private var bucketUnit: Calendar.Component {
        Self.bucketUnit(for: chartModel)
    }

    private static func bucketUnit(for chartModel: UsageChartModel) -> Calendar.Component {
        chartModel.bucket == .month ? .month : .day
    }

    var body: some View {
        let buckets = Self.buckets(from: chartModel, calendar: calendar)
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

    /// The model's bars as stacks: each run of one bucket is one stack, bottom first (the bars come sorted by bucket,
    /// then by colour order), each segment starting where the one below it ends.
    static func buckets(from chartModel: UsageChartModel, calendar: Calendar) -> [Bucket] {
        let bucketUnit = bucketUnit(for: chartModel)
        var buckets: [Bucket] = []
        var barsOfCurrentBucket: [UsageChartBar] = []
        func closeCurrentBucket() {
            guard let firstBar = barsOfCurrentBucket.first,
                  let bucketStartDate = date(ofDay: firstBar.bucketStartDay, calendar: calendar),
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
    static func date(ofDay day: String, calendar: Calendar) -> Date? {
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
        .accessibilityLabel(chartModel.bucket == .month
            ? String(localized: "Spend by month", comment: "Usage chart: VoiceOver label with a bar per month.")
            : String(localized: "Spend by day", comment: "Usage chart: VoiceOver label with a bar per day."))
    }

    /// A segment: square everywhere except the top of its stack, whose upper corners alone are rounded (clipped to that
    /// shape, so there's no second mark and no seam), with a 2 pt gap in the card's surface colour between it and the
    /// segment below (the gap separates neighbouring colours without drawing a border).
    @ChartContentBuilder
    private func segmentMarks(_ segment: StackedSegment, barWidth: CGFloat) -> some ChartContent {
        if segment.isTopOfStack {
            segmentBar(segment, barWidth: barWidth)
                .clipShape(UnevenRoundedRectangle(
                    topLeadingRadius: DS.CornerRadius.chartBarCap,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: DS.CornerRadius.chartBarCap,
                    style: .continuous
                ))
        } else {
            segmentBar(segment, barWidth: barWidth)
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

    private func segmentBar(_ segment: StackedSegment, barWidth: CGFloat) -> some ChartContent {
        BarMark(
            x: .value("Day", segment.bucketStartDate, unit: bucketUnit),
            yStart: .value("Spend", segment.dollarsBelow),
            yEnd: .value("Spend", segment.dollarsBelow + segment.dollars),
            width: .fixed(barWidth)
        )
        // Square unless clipped: Swift Charts may round a bar's corners on its own, which would round each segment.
        .cornerRadius(0)
        .foregroundStyle(by: .value("Provider", segment.series.chartSeriesName))
        .accessibilityLabel(segment.series.chartSeriesName)
        .accessibilityValue(LanguageModelUsageFormatting.dollars(segment.dollars))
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
                        .help(Text(series.chartSeriesName))
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// The hover readout: the day, then each provider's dollars from the top of the bar down, as the stack reads (value
/// first, strong; the name secondary, keyed by its colour), and the day's total when there's more than one.
private struct UsageSpendChartReadout: View {
    let title: String
    let bucket: UsageSpendChart.Bucket

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(DS.Typography.interface(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)
            ForEach(bucket.segments.reversed()) { segment in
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
                        .help(Text(segment.series.chartSeriesName))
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
    /// The shown period's name when it isn't This month, so a limited card says which figure is which; nil on This month.
    let periodLabel: String?
    /// While some of the month couldn't be read, the month's dollars are only a floor: no meter.
    let isMonthSpendUnknown: Bool
    let modelKeysWithUserPrices: Set<String>
    fileprivate let balanceCheck: UsageBalanceCheck?
    let onEditLimit: () -> Void
    let onSetPrice: (UsageModelRow) -> Void
    let onSetMarkedFree: (Bool) -> Void

    static func requestsWithoutTokenCountsText(_ requestCount: Int) -> String {
        requestCount == 1
            ? String(
                localized: "1 request had no token counts, so it isn't in the estimate.",
                comment: "Usage and limits: one request without token counts."
            )
            : String(
                localized: "\(requestCount.formatted()) requests had no token counts, so they aren't in the estimate.",
                comment: "Usage and limits: requests without token counts; the argument is how many."
            )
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
                DSStatusBadge(
                    text: card.isMarkedFree
                        ? String(localized: "Marked free", comment: "Usage and limits: badge on a provider the user marked free.")
                        : String(localized: "Free", comment: "Usage and limits: badge on a free provider."),
                    tone: .neutral
                )
            } else if hasOnlyUnpricedUse {
                // "$0.00" would read as free; nothing it used has a price yet.
                Text("No price")
                    .font(DS.Typography.interface(size: 13))
                    .foregroundColor(DS.Colors.textTertiary)
            } else {
                // A limited card shows this month's dollars too, so its heading figure says which period it is.
                if let periodLabel, card.monthLimitDollars != nil {
                    Text(periodLabel)
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                }
                Text(LanguageModelUsageFormatting.dollars(card.periodDollars))
                    .font(DS.Typography.interface(size: 13, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                    .monospacedDigit()
            }
        }
    }

    @ViewBuilder
    private var limitLine: some View {
        if let monthLimitDollars = card.monthLimitDollars {
            VStack(alignment: .leading, spacing: 6) {
                // On This month the heading figure is this month's, so it isn't said again.
                if periodLabel != nil {
                    Text("This month: \(LanguageModelUsageFormatting.dollars(card.monthDollars))")
                        .font(DS.Typography.interface(size: 12))
                        .foregroundColor(DS.Colors.textSecondary)
                        .monospacedDigit()
                }
                HStack(alignment: .center, spacing: 10) {
                    if isMonthSpendUnknown {
                        Spacer(minLength: 0)
                    } else {
                        UsageLimitMeterBar(spentDollars: card.monthDollars, limitDollars: monthLimitDollars)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("Limit \(LanguageModelUsageFormatting.dollars(monthLimitDollars)) ·")
                            .font(DS.Typography.interface(size: 12))
                            .foregroundColor(DS.Colors.textSecondary)
                            .monospacedDigit()
                        UsageTextButton(
                            title: String(localized: "Change…", comment: "Usage and limits: button that changes a provider's limit."),
                            helpText: String(
                                localized: "Change \(card.providerIdentity.displayName)'s monthly limit",
                                comment: "Usage and limits: help of Change…; the argument is the provider."
                            ),
                            action: onEditLimit
                        )
                    }
                    .fixedSize()
                }
                if !isMonthSpendUnknown {
                    UsageLimitStatusLine(spentDollars: card.monthDollars, limitDollars: monthLimitDollars)
                }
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
                    .help(Text(unitsLine(for: modelRow)))
            }
            Spacer(minLength: 8)
            if modelRow.canSetPrice {
                UsageTextButton(
                    title: modelKeysWithUserPrices.contains(modelRow.modelKey)
                        ? String(localized: "Change price…", comment: "Usage and limits: button on a model row with a user price.")
                        : String(localized: "Set price…", comment: "Usage and limits: button on a model row without a price."),
                    helpText: String(
                        localized: "This model isn't in elfhub's price list. Give it a price to count its cost.",
                        comment: "Usage and limits: help of Set price…."
                    ),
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
        let unitsText = modelRow.unitsText
        let saysSomeHasNoPrice = modelRow.hasUnpricedUse && modelRow.costInDollars != nil
        switch modelRow.kind {
        case .languageModel:
            return saysSomeHasNoPrice
                ? String(localized: "\(unitsText) · some has no price", comment: "Usage and limits: model row units, partly unpriced.")
                : unitsText
        case .speechToText:
            return saysSomeHasNoPrice
                ? String(
                    localized: "Speech-to-text · \(unitsText) · some has no price",
                    comment: "Usage and limits: speech-to-text row units, partly unpriced."
                )
                : String(localized: "Speech-to-text · \(unitsText)", comment: "Usage and limits: speech-to-text row units.")
        case .voice:
            return saysSomeHasNoPrice
                ? String(localized: "Voice · \(unitsText) · some has no price", comment: "Usage and limits: voice row units, partly unpriced.")
                : String(localized: "Voice · \(unitsText)", comment: "Usage and limits: voice row units.")
        }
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

    /// Check balance and Mark free, when the provider offers them. A marked card's badge already says "Marked free", so
    /// its way back is only "Count its cost".
    @ViewBuilder
    private var actions: some View {
        let offersMarkFree = card.canBeMarkedFree
        if balanceCheck != nil || offersMarkFree {
            VStack(alignment: .leading, spacing: 8) {
                SettingsRowDivider()
                HStack(alignment: .center, spacing: 10) {
                    if let balanceCheck {
                        Button(
                            balanceCheck.results.isEmpty
                                ? String(localized: "Check balance", comment: "Usage and limits: button that asks a provider for the balance.")
                                : String(localized: "Check balance again", comment: "Usage and limits: Check balance after a check."),
                            action: balanceCheck.onCheck
                        )
                            .dsSecondaryButtonStyle(size: .small)
                            .disabled(balanceCheck.isChecking)
                            .help("Asks \(balanceCheck.serviceName) what's left on your account, with this provider's keys")
                    }
                    if offersMarkFree {
                        if card.isMarkedFree {
                            UsageTextButton(
                                title: String(localized: "Count its cost", comment: "Usage and limits: button that undoes Mark free."),
                                helpText: String(
                                    localized: "Price this server's models and count them toward your limits again",
                                    comment: "Usage and limits: help of Count its cost."
                                ),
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
                    if balanceCheck.couldNotReadAnyKey {
                        balanceFailureLine(balanceCheck.savedKeyCount > 1
                            ? String(
                                localized: "Couldn't read these keys from your Keychain. Unlock it, or add the keys again in Providers and keys.",
                                comment: "Usage and limits: balance check couldn't read several keys."
                            )
                            : String(
                                localized: "Couldn't read this key from your Keychain. Unlock it, or add the key again in Providers and keys.",
                                comment: "Usage and limits: balance check couldn't read the key."
                            ))
                    }
                    ForEach(Array(balanceCheck.results.enumerated()), id: \.offset) { _, result in
                        balanceResultLine(result, showsAccountName: balanceCheck.showsAccountNames)
                    }
                }
            }
        }
    }

    private func balanceFailureLine(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.circle")
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.warning)
            Text(message)
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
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
                        .help(Text(detail))
                }
            }
        case .failed(let message):
            balanceFailureLine(accountPrefix + message)
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(accountPrefix + String(localized: "Checking…", comment: "Usage and limits: a balance check under way."))
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textTertiary)
            }
        case nil:
            EmptyView()
        }
    }
}

// MARK: - What used the models

private struct UsageKindOfWorkRowView: View {
    let kindOfWorkRow: UsageKindOfWorkRow

    var body: some View {
        let totals = kindOfWorkRow.totals
        HStack(spacing: 10) {
            Text(kindOfWorkRow.category.displayName)
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textPrimary)
            Spacer(minLength: 8)
            Text(totals.requests == 1
                ? String(localized: "1 request", comment: "Usage and limits: one request of a kind of work.")
                : String(localized: "\(totals.requests.formatted()) requests", comment: "Usage and limits: requests of a kind of work."))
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

    /// The dollars typed (read as `UsageAmountText` reads any amount), or nil when it isn't a limit: above zero and at
    /// most `SpendLimitStore.largestLimitDollars`.
    static func limitDollars(fromText limitText: String) -> Double? {
        guard let amountDollars = UsageAmountText.dollars(from: limitText),
              amountDollars > 0,
              amountDollars <= SpendLimitStore.largestLimitDollars else { return nil }
        return amountDollars
    }

    /// Under the field: nothing while it's empty or a limit, else how to type one.
    static func limitErrorText(forText limitText: String) -> String? {
        guard !limitText.trimmingCharacters(in: .whitespaces).isEmpty, limitDollars(fromText: limitText) == nil else { return nil }
        if let amountDollars = UsageAmountText.dollars(from: limitText), amountDollars > SpendLimitStore.largestLimitDollars {
            return String(
                localized: "Type an amount up to \(LanguageModelUsageFormatting.dollars(SpendLimitStore.largestLimitDollars)).",
                comment: "Spend limit sheet: the amount is over the largest limit."
            )
        }
        return String(localized: "Type an amount above zero, like 20 or 12.50.", comment: "Spend limit sheet: the text isn't an amount.")
    }

    private var existingLimitDollars: Double? {
        spendLimitStore.limits.limitDollars(for: scope)
    }

    private var enteredLimitDollars: Double? {
        Self.limitDollars(fromText: limitText)
    }

    private var title: String {
        switch scope {
        case .total: return String(localized: "Total monthly limit", comment: "Spend limit sheet title for the total limit.")
        case .provider(let providerIdentity):
            return String(localized: "Monthly limit for \(providerIdentity.displayName)", comment: "Spend limit sheet title for a provider.")
        }
    }

    private var explanation: String {
        switch scope {
        case .total:
            return String(
                localized: "Once this month's estimated spend on every paid provider together reaches it, elfhub stops sending paid requests until next month. You're told at 80%. Free models and services keep working.",
                comment: "Spend limit sheet explanation for the total limit."
            )
        case .provider(let providerIdentity):
            return String(
                localized: "Once this month's estimated spend on \(providerIdentity.displayName) reaches it, elfhub stops sending it requests until next month. You're told at 80%.",
                comment: "Spend limit sheet explanation for a provider's limit."
            )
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
            VStack(alignment: .leading, spacing: 4) {
                DSTextField(
                    label: String(localized: "US dollars a month", comment: "Spend limit sheet: amount field label."),
                    example: "20",
                    text: $limitText,
                    errorMessage: Self.limitErrorText(forText: limitText),
                    onSubmit: save
                )
                // What will be saved, so "1.000" or "1,000" is seen as the amount it is before Save.
                if let enteredLimitDollars {
                    Text("\(UsageAmountText.previewText(for: enteredLimitDollars)) a month")
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                        .monospacedDigit()
                }
            }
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
            // Never through Int: a stored limit is any amount up to the largest kept, written back as it reads.
            guard let existingLimitDollars else { return }
            limitText = UsageAmountText.editableText(for: existingLimitDollars)
        }
    }

    private func save() {
        guard let enteredLimitDollars else { return }
        spendLimitStore.setLimit(enteredLimitDollars, for: scope)
        dismiss()
    }
}
