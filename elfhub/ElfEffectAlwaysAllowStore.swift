//
//  ElfEffectAlwaysAllowStore.swift
//  elfhub
//
//  The effects the user chose "Always allow" for on an approval card, per
//  Elf and per feature key, kept on this Mac in the Elf's own app data
//  (.elfhub/always-allow.json): Elf tools can't reach it, `.elf` exports
//  leave it out, and an imported Elf arrives with none. The user takes one
//  back on the Elf's page (ElfAlwaysAllowedSection). A file that can't be
//  read allows nothing, so the cards come back.
//

import Foundation

nonisolated struct ElfEffectAlwaysAllowEntry: Codable, Equatable, Identifiable, Sendable {
    let kind: ElfEffectKind
    let featureKey: String
    /// What the Elf page lists ("Post messages to #general").
    let label: String
    let allowedAt: Date

    var id: String { kind.rawValue + "\n" + featureKey }
}

nonisolated struct ElfEffectAlwaysAllowStore {
    let home: ElfHome

    init(home: ElfHome) {
        self.home = home
    }

    var fileURL: URL { home.appDataDirectory.appendingPathComponent("always-allow.json") }

    /// Every "Always allow" of this Elf, oldest first.
    func entries() -> [ElfEffectAlwaysAllowEntry] {
        guard let storedData = try? Data(contentsOf: fileURL) else { return [] }
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .iso8601
        return (try? jsonDecoder.decode([ElfEffectAlwaysAllowEntry].self, from: storedData)) ?? []
    }

    func isAlwaysAllowed(kind: ElfEffectKind, featureKey: String) -> Bool {
        entries().contains { $0.kind == kind && $0.featureKey == featureKey }
    }

    /// Adds it (once) to the list. Only the gate calls this, after the
    /// user's own "Always allow" on a card that offered it.
    func allow(kind: ElfEffectKind, offer: ElfEffectAlwaysAllowOffer, now: Date = Date()) throws {
        var storedEntries = entries()
        guard !storedEntries.contains(where: { $0.kind == kind && $0.featureKey == offer.featureKey }) else { return }
        storedEntries.append(ElfEffectAlwaysAllowEntry(kind: kind, featureKey: offer.featureKey, label: offer.label, allowedAt: now))
        try save(storedEntries)
    }

    /// The user took it back: the card asks again from now on.
    func revoke(kind: ElfEffectKind, featureKey: String) throws {
        let remainingEntries = entries().filter { !($0.kind == kind && $0.featureKey == featureKey) }
        try save(remainingEntries)
    }

    private func save(_ storedEntries: [ElfEffectAlwaysAllowEntry]) throws {
        try FileManager.default.createDirectory(at: home.appDataDirectory, withIntermediateDirectories: true)
        let jsonEncoder = JSONEncoder()
        jsonEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        jsonEncoder.dateEncodingStrategy = .iso8601
        try jsonEncoder.encode(storedEntries).write(to: fileURL, options: .atomic)
    }
}
