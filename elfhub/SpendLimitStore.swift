import Foundation
import Combine

/// The user's monthly spend limits, the private-network hosts they marked free, the limit notices already
/// shown and the month whose unreadable usage they accepted. All of it stays in UserDefaults on this Mac.
@MainActor
final class SpendLimitStore: ObservableObject {
    /// `.standard` in the app. The test host gets an emptied throwaway suite so a test never reads or
    /// changes the user's real limits.
    static let shared: SpendLimitStore = {
        guard CompanionManager.isRunningUnitTests else {
            return SpendLimitStore(userDefaults: .standard)
        }
        let throwawaySuiteName = "elfhub-tests-spend-limits-\(ProcessInfo.processInfo.processIdentifier)"
        UserDefaults().removePersistentDomain(forName: throwawaySuiteName)
        return SpendLimitStore(userDefaults: UserDefaults(suiteName: throwawaySuiteName) ?? UserDefaults())
    }()

    /// JSON `[UsageProviderIdentity.storageKey: dollars]` (a struct-keyed dictionary would encode as an array).
    static let spendLimitsByProviderKey = "spendLimitsByProvider"
    static let spendLimitTotalDollarsKey = "spendLimitTotalDollars"
    static let usageProvidersMarkedFreeKey = "usageProvidersMarkedFree"
    static let spendLimitNoticesShownKey = "spendLimitNoticesShown"
    static let spendLimitUnreadableUsageAcknowledgedMonthKey = "spendLimitUnreadableUsageAcknowledgedMonth"

    let userDefaults: UserDefaults

    @Published private(set) var limits: SpendLimits
    @Published private(set) var providerStorageKeysMarkedFree: Set<String>
    @Published private(set) var unreadableUsageAcknowledgedMonthKey: String?

    private var noticeKeysShown: Set<String>

    init(userDefaults: UserDefaults) {
        self.userDefaults = userDefaults

        var dollarsByProviderStorageKey: [String: Double] = [:]
        if let storedLimitsData = userDefaults.data(forKey: Self.spendLimitsByProviderKey),
           let decodedLimits = try? JSONDecoder().decode([String: Double].self, from: storedLimitsData) {
            // A hand-edited or damaged value must not become a limit that can never be reached or always is.
            dollarsByProviderStorageKey = decodedLimits.filter { Self.isUsableLimit($0.value) }
        }
        var totalDollars: Double?
        if userDefaults.object(forKey: Self.spendLimitTotalDollarsKey) != nil {
            let storedTotalDollars = userDefaults.double(forKey: Self.spendLimitTotalDollarsKey)
            totalDollars = Self.isUsableLimit(storedTotalDollars) ? storedTotalDollars : nil
        }
        limits = SpendLimits(dollarsByProviderStorageKey: dollarsByProviderStorageKey, totalDollars: totalDollars)
        // Only what `setMarkedFree` could have stored: a damaged or hand-edited list must not make a paid provider unlimited.
        providerStorageKeysMarkedFree = Set(
            (userDefaults.stringArray(forKey: Self.usageProvidersMarkedFreeKey) ?? []).filter { storedStorageKey in
                UsageProviderIdentity(storageKey: storedStorageKey).canBeMarkedFree
            }
        )
        noticeKeysShown = Set(userDefaults.stringArray(forKey: Self.spendLimitNoticesShownKey) ?? [])
        unreadableUsageAcknowledgedMonthKey = userDefaults.string(forKey: Self.spendLimitUnreadableUsageAcknowledgedMonthKey)
    }

    /// The largest monthly limit kept: far beyond any real month's spend, and small enough that a limit is always shown
    /// and edited as an ordinary number. A larger value is ignored, as a non-finite one is.
    static let largestLimitDollars: Double = 1_000_000

    private static func isUsableLimit(_ limitDollars: Double) -> Bool {
        limitDollars.isFinite && limitDollars > 0 && limitDollars <= largestLimitDollars
    }

    // MARK: Limits

    /// Nil, zero or less, more than `largestLimitDollars` and a number that isn't finite all mean "no limit".
    func setLimit(_ limitDollars: Double?, for scope: SpendLimitScope) {
        let usableLimitDollars = limitDollars.flatMap { Self.isUsableLimit($0) ? $0 : nil }
        var updatedLimits = limits
        switch scope {
        case .total:
            updatedLimits.totalDollars = usableLimitDollars
        case .provider(let providerIdentity):
            updatedLimits.dollarsByProviderStorageKey[providerIdentity.storageKey] = usableLimitDollars
        }
        limits = updatedLimits
        saveLimits()
    }

    private func saveLimits() {
        if limits.dollarsByProviderStorageKey.isEmpty {
            userDefaults.removeObject(forKey: Self.spendLimitsByProviderKey)
        } else if let encodedLimits = try? JSONEncoder().encode(limits.dollarsByProviderStorageKey) {
            userDefaults.set(encodedLimits, forKey: Self.spendLimitsByProviderKey)
        }
        if let totalDollars = limits.totalDollars {
            userDefaults.set(totalDollars, forKey: Self.spendLimitTotalDollarsKey)
        } else {
            userDefaults.removeObject(forKey: Self.spendLimitTotalDollarsKey)
        }
    }

    // MARK: Hosts marked free

    /// Ignored unless the provider is a custom host on a private network: a public host bills per use.
    func setMarkedFree(_ isMarkedFree: Bool, for providerIdentity: UsageProviderIdentity) {
        guard providerIdentity.canBeMarkedFree else { return }
        if isMarkedFree {
            providerStorageKeysMarkedFree.insert(providerIdentity.storageKey)
        } else {
            providerStorageKeysMarkedFree.remove(providerIdentity.storageKey)
        }
        userDefaults.set(providerStorageKeysMarkedFree.sorted(), forKey: Self.usageProvidersMarkedFreeKey)
    }

    // MARK: Notices shown

    func hasShownNotice(withKey noticeKey: String) -> Bool {
        noticeKeysShown.contains(noticeKey)
    }

    /// Notice keys start with their month, so keeping only this month's forgets last month's and the list stays small.
    func recordNoticeShown(withKey noticeKey: String, monthKey: String) {
        noticeKeysShown.insert(noticeKey)
        noticeKeysShown = noticeKeysShown.filter { $0.hasPrefix(monthKey) }
        userDefaults.set(noticeKeysShown.sorted(), forKey: Self.spendLimitNoticesShownKey)
    }

    /// Reset usage starts this month's spend again from zero, so the notices already shown (80%, reached, unknown month)
    /// are forgotten and come again as spend climbs back.
    func forgetNoticesShown() {
        noticeKeysShown = []
        userDefaults.removeObject(forKey: Self.spendLimitNoticesShownKey)
    }

    // MARK: Unreadable usage

    func acknowledgeUnreadableUsage(forMonthKey monthKey: String) {
        unreadableUsageAcknowledgedMonthKey = monthKey
        userDefaults.set(monthKey, forKey: Self.spendLimitUnreadableUsageAcknowledgedMonthKey)
    }
}
