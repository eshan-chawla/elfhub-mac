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
}
