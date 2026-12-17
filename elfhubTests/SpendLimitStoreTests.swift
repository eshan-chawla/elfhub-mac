import Foundation
import Testing
@testable import elfhub

@MainActor
struct SpendLimitStoreTests {
    private func makeThrowawaySuiteName() -> String {
        "elfhub-tests-\(UUID().uuidString)"
    }

    @Test func limitsSurviveARelaunch() {
        let suiteName = makeThrowawaySuiteName()
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let firstStore = SpendLimitStore(userDefaults: UserDefaults(suiteName: suiteName)!)
        firstStore.setLimit(20, for: .provider(.service(.openAI)))
        firstStore.setLimit(50, for: .total)
        let relaunchedStore = SpendLimitStore(userDefaults: UserDefaults(suiteName: suiteName)!)
        #expect(relaunchedStore.limits == SpendLimits(dollarsByProviderStorageKey: ["openAI": 20], totalDollars: 50))
        #expect(firstStore.limits == relaunchedStore.limits)
    }

    @Test func aLimitOfZeroOrLessRemovesIt() {
        let suiteName = makeThrowawaySuiteName()
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let store = SpendLimitStore(userDefaults: UserDefaults(suiteName: suiteName)!)
        let scopes: [SpendLimitScope] = [.provider(.service(.openAI)), .total]
        let removingValues: [Double?] = [0, -3, nil, .infinity, .nan]
        for scope in scopes {
            for removingValue in removingValues {
                store.setLimit(10, for: scope)
                #expect(store.limits.limitDollars(for: scope) == 10)
                store.setLimit(removingValue, for: scope)
                #expect(store.limits.limitDollars(for: scope) == nil)
            }
        }
        #expect(store.limits.isEmpty)
        let relaunchedStore = SpendLimitStore(userDefaults: UserDefaults(suiteName: suiteName)!)
        #expect(relaunchedStore.limits.isEmpty)
    }

    @Test func onlyAPrivateNetworkHostCanBeMarkedFree() {
        let suiteName = makeThrowawaySuiteName()
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let store = SpendLimitStore(userDefaults: UserDefaults(suiteName: suiteName)!)
        store.setMarkedFree(true, for: .customHost("192.168.1.20"))
        #expect(store.providerStorageKeysMarkedFree == ["custom:192.168.1.20"])
        store.setMarkedFree(true, for: .customHost("api.example.com"))
        store.setMarkedFree(true, for: .service(.openAI))
        store.setMarkedFree(true, for: .unidentifiedCustomEndpoint)
        #expect(store.providerStorageKeysMarkedFree == ["custom:192.168.1.20"])

        let relaunchedStore = SpendLimitStore(userDefaults: UserDefaults(suiteName: suiteName)!)
        #expect(relaunchedStore.providerStorageKeysMarkedFree == ["custom:192.168.1.20"])

        store.setMarkedFree(false, for: .customHost("192.168.1.20"))
        #expect(store.providerStorageKeysMarkedFree.isEmpty)

        #expect(UsageProviderIdentity.customHost("10.0.0.5").canBeMarkedFree)
        #expect(!UsageProviderIdentity.customHost("api.example.com").canBeMarkedFree)
        #expect(!UsageProviderIdentity.service(.openAI).canBeMarkedFree)
        #expect(!UsageProviderIdentity.unidentifiedCustomEndpoint.canBeMarkedFree)
        #expect(UsageProviderIdentity.customHost("192.168.1.20").customHostName == "192.168.1.20")
        #expect(UsageProviderIdentity.service(.openAI).customHostName == nil)
    }

    @Test func noticesShownAreKeptOnlyForTheCurrentMonth() {
        let suiteName = makeThrowawaySuiteName()
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let store = SpendLimitStore(userDefaults: UserDefaults(suiteName: suiteName)!)
        let novemberNoticeKey = "2026-11|approaching|total|10.00"
        let decemberNoticeKey = "2026-12|reached|total|10.00"
        store.recordNoticeShown(withKey: novemberNoticeKey, monthKey: "2026-11")
        #expect(store.hasShownNotice(withKey: novemberNoticeKey))
        store.recordNoticeShown(withKey: decemberNoticeKey, monthKey: "2026-12")
        #expect(!store.hasShownNotice(withKey: novemberNoticeKey))
        #expect(store.hasShownNotice(withKey: decemberNoticeKey))

        let relaunchedStore = SpendLimitStore(userDefaults: UserDefaults(suiteName: suiteName)!)
        #expect(relaunchedStore.hasShownNotice(withKey: decemberNoticeKey))
        #expect(!relaunchedStore.hasShownNotice(withKey: novemberNoticeKey))
    }

    @Test func theAcknowledgedUnreadableMonthIsRemembered() {
        let suiteName = makeThrowawaySuiteName()
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let store = SpendLimitStore(userDefaults: UserDefaults(suiteName: suiteName)!)
        #expect(store.unreadableUsageAcknowledgedMonthKey == nil)
        store.acknowledgeUnreadableUsage(forMonthKey: "2026-12")
        #expect(store.unreadableUsageAcknowledgedMonthKey == "2026-12")
        let relaunchedStore = SpendLimitStore(userDefaults: UserDefaults(suiteName: suiteName)!)
        #expect(relaunchedStore.unreadableUsageAcknowledgedMonthKey == "2026-12")
    }

    @Test func theSharedStoreNeverUsesStandardDefaultsInTests() {
        #expect(SpendLimitStore.shared.userDefaults !== UserDefaults.standard)
    }
}
