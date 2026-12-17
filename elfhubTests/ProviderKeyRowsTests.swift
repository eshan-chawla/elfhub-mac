//
//  ProviderKeyRowsTests.swift
//  elfhubTests
//
//  Settings › Providers & keys: keys grouped into one row per provider, in a
//  stable order, and which rows can check a balance. Uses an isolated store so
//  no real Keychain key is touched.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ProviderKeyRowsTests {
    private func makeIsolatedStore() -> (store: ServiceAccountStore, secretStorage: InMemoryServiceAccountSecretStorage) {
        let suiteName = "elfhub.tests.provider-key-rows.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        userDefaults.removePersistentDomain(forName: suiteName)
        let secretStorage = InMemoryServiceAccountSecretStorage()
        return (ServiceAccountStore(userDefaults: userDefaults, secretStorage: secretStorage), secretStorage)
    }

    @Test func groupsKeysByProviderInProviderOrderWithCustomHostsLast() throws {
        let (serviceAccountStore, _) = makeIsolatedStore()
        let firstOpenRouterKey = try serviceAccountStore.addAccount(kind: ServiceAccountKind(provider: .openRouter), key: "sk-or-test-0001")
        let anthropicKey = try serviceAccountStore.addAccount(kind: ServiceAccountKind(provider: .anthropic), key: "sk-ant-test-0001")
        let secondOpenRouterKey = try serviceAccountStore.addAccount(kind: ServiceAccountKind(provider: .openRouter), key: "sk-or-test-0002")
        _ = try serviceAccountStore.addAccount(kind: ServiceAccountKind(provider: .customEndpoint, customHost: "zeta.example.com"), key: "zeta-test-0001")
        _ = try serviceAccountStore.addAccount(kind: ServiceAccountKind(provider: .customEndpoint, customHost: "Alpha.example.com"), key: "alpha-test-0001")
        let providerKeyRows = ProviderKeyRows.rows(for: serviceAccountStore.accounts)
        #expect(providerKeyRows.map(\.kind) == [
            ServiceAccountKind(provider: .anthropic), ServiceAccountKind(provider: .openRouter),
            ServiceAccountKind(provider: .customEndpoint, customHost: "Alpha.example.com"),
            ServiceAccountKind(provider: .customEndpoint, customHost: "zeta.example.com"),
        ])
        #expect(providerKeyRows[1].accounts.map(\.id) == [firstOpenRouterKey.id, secondOpenRouterKey.id])
        #expect(providerKeyRows[0].accounts.map(\.id) == [anthropicKey.id])
    }

    @Test func onlyProvidersThatReportABalanceOfferTheCheck() {
        #expect(ProviderKeyRow(kind: ServiceAccountKind(provider: .openRouter), accounts: []).balanceService == .openRouter)
        #expect(ProviderKeyRow(kind: ServiceAccountKind(provider: .elevenLabs), accounts: []).balanceService == .elevenLabs)
        #expect(ProviderKeyRow(kind: ServiceAccountKind(provider: .anthropic), accounts: []).balanceService == nil)
    }

    @Test func noKeysNoRows() {
        #expect(ProviderKeyRows.rows(for: []).isEmpty)
    }

    @Test func eachRowKnowsItsUsageProvider() {
        let openAIRow = ProviderKeyRow(kind: ServiceAccountKind(provider: .openAI), accounts: [])
        let customRow = ProviderKeyRow(kind: ServiceAccountKind(provider: .customEndpoint, customHost: "192.168.1.20"), accounts: [])
        #expect(openAIRow.usageProviderIdentity == .service(.openAI))
        #expect(customRow.usageProviderIdentity == .customHost("192.168.1.20"))
    }

    @Test func theMonthLineShowsSpendAndLimit() {
        #expect(ProviderMonthSpendLine.text(monthDollars: 3.2, limitDollars: 10) == "$3.20 this month · limit $10.00")
        #expect(ProviderMonthSpendLine.text(monthDollars: 3.2, limitDollars: nil) == "$3.20 this month · no limit")
    }

    @Test func aMonthWithUnreadableUsageSaysAtLeast() {
        #expect(
            ProviderMonthSpendLine.text(monthDollars: 3.2, limitDollars: 10, isMonthUnknown: true)
                == "at least $3.20 this month · limit $10.00"
        )
        #expect(
            ProviderMonthSpendLine.text(monthDollars: 3.2, limitDollars: nil, isMonthUnknown: true)
                == "at least $3.20 this month · no limit"
        )
    }

    @Test func aHostMarkedFreeShowsNoMonthLine() {
        let customIdentity = UsageProviderIdentity.customHost("192.168.1.20")
        #expect(ProviderMonthSpendLine.isShown(for: customIdentity, providerStorageKeysMarkedFree: []))
        #expect(!ProviderMonthSpendLine.isShown(for: customIdentity, providerStorageKeysMarkedFree: [customIdentity.storageKey]))
        #expect(!ProviderMonthSpendLine.isShown(for: .onThisMac, providerStorageKeysMarkedFree: []))
        #expect(!ProviderMonthSpendLine.isShown(for: .chatGPTPlan, providerStorageKeysMarkedFree: []))
    }

    @Test func aKeyForAServerOnThisMacIsOnThisMacAndShowsNoMonthLine() {
        let addressesByHostOnThisMac = [
            "localhost": "http://localhost:1234/v1",
            "127.0.0.1": "http://127.0.0.1:8080/v1",
            "::1": "http://[::1]:8080/v1",
            "studio.local": "http://studio.local:1234/v1",
        ]
        for (hostOnThisMac, address) in addressesByHostOnThisMac {
            let localRow = ProviderKeyRow(kind: ServiceAccountKind(provider: .customEndpoint, customHost: hostOnThisMac), accounts: [])
            #expect(localRow.usageProviderIdentity == .onThisMac, "\(hostOnThisMac)")
            // The identity a model or speech server at that address is counted and checked under.
            let localModelConfiguration = ProviderConfiguration(
                kind: .openAICompatible, displayName: "Local", baseURL: address, model: "local-model", supportsVision: false
            )
            #expect(localRow.usageProviderIdentity == UsageProviderIdentity.forLanguageModel(localModelConfiguration), "\(hostOnThisMac)")
            #expect(localRow.usageProviderIdentity == UsageProviderIdentity.forSpeechEndpoint(baseURL: address), "\(hostOnThisMac)")
            // No "$0.00 this month · no limit · Set limit…" for a limit that could never apply, so none is stored under
            // the host either (which would add a $0 card for it on Usage & limits).
            #expect(!ProviderMonthSpendLine.isShown(for: localRow.usageProviderIdentity, providerStorageKeysMarkedFree: []))
        }
        let networkRow = ProviderKeyRow(kind: ServiceAccountKind(provider: .customEndpoint, customHost: "192.168.1.20"), accounts: [])
        #expect(networkRow.usageProviderIdentity == .customHost("192.168.1.20"))
        #expect(ProviderMonthSpendLine.isShown(for: networkRow.usageProviderIdentity, providerStorageKeysMarkedFree: []))
    }

    @Test func setLimitEditsTheLimitOfTheRowsOwnProvider() {
        let customRow = ProviderKeyRow(kind: ServiceAccountKind(provider: .customEndpoint, customHost: "192.168.1.20"), accounts: [])
        let anthropicRow = ProviderKeyRow(kind: ServiceAccountKind(provider: .anthropic), accounts: [])
        #expect(customRow.spendLimitScope == .provider(customRow.usageProviderIdentity))
        #expect(customRow.spendLimitScope == .provider(.customHost("192.168.1.20")))
        #expect(anthropicRow.spendLimitScope == .provider(.service(.anthropic)))
    }
}
