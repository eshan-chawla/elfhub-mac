//
//  LanguageModelFallbackListStore.swift
//  elfhub
//
//  The user's fallback models, in the order they're tried (Settings › Models › "If it can't answer, use…"): up to 3
//  `LanguageModelFallbackEntry`s, kept as JSON in UserDefaults on this Mac. Today's single ChatGPT-plan fallback becomes
//  the first entry once, and the first entry is mirrored back to that old key so an older build keeps its plan fallback.
//

import Combine
import Foundation

@MainActor
final class LanguageModelFallbackListStore: ObservableObject {
    /// `.standard` in the app. The test host gets an emptied throwaway suite so a test never reads or changes the user's
    /// real list.
    static let shared: LanguageModelFallbackListStore = {
        guard CompanionManager.isRunningUnitTests else {
            return LanguageModelFallbackListStore(userDefaults: .standard)
        }
        let throwawaySuiteName = "elfhub-tests-fallback-list-\(ProcessInfo.processInfo.processIdentifier)"
        UserDefaults().removePersistentDomain(forName: throwawaySuiteName)
        return LanguageModelFallbackListStore(userDefaults: UserDefaults(suiteName: throwawaySuiteName) ?? UserDefaults())
    }()

    /// JSON array of `LanguageModelFallbackEntry`.
    static let listKey = "languageModelFallbackList"
    /// The one fallback older builds keep, used only for the ChatGPT plan: read once to start the list, then written with
    /// the list's first entry (removed when the list is empty).
    static let legacyChatGPTPlanFallbackKey = "languageModelFallbackProviderID"
    /// Older builds kept the plan's hour-long pause across launches. Cooldowns now live only in memory, so a pause left
    /// by an older build is forgotten at launch.
    static let legacyChatGPTPlanPauseKeys = ["chatGPTPlanUnavailableSince", "chatGPTPlanUnavailableReason"]

    let userDefaults: UserDefaults

    @Published private(set) var entries: [LanguageModelFallbackEntry]

    init(userDefaults: UserDefaults) {
        self.userDefaults = userDefaults
        for legacyPauseKey in Self.legacyChatGPTPlanPauseKeys {
            userDefaults.removeObject(forKey: legacyPauseKey)
        }

        if let storedListData = userDefaults.data(forKey: Self.listKey) {
            // A value that isn't a list at all reads as empty and stays exactly as stored until the user adds a model:
            // no other edit of an empty list changes anything, so none writes.
            entries = Self.decodeStoredEntries(from: storedListData)
        } else {
            entries = []
            // The first launch with this build: the ChatGPT plan's fallback becomes entry 1, with the tick off. Once the
            // list is saved this never runs again, so a list the user emptied stays empty.
            let legacyFallbackIdentifier = userDefaults.string(forKey: Self.legacyChatGPTPlanFallbackKey)
                .flatMap(UUID.init(uuidString:))
            if let legacyFallbackIdentifier {
                entries = [LanguageModelFallbackEntry(configurationIdentifier: legacyFallbackIdentifier)]
                saveEntries()
            }
        }
    }

    // MARK: - Editing

    /// Appended at the end. Ignored when the list is full or the model is already listed.
    func add(configurationIdentifier: UUID) {
        guard entries.count < LanguageModelFallbackEntry.maximumCount,
              !entries.contains(where: { $0.configurationIdentifier == configurationIdentifier }) else {
            return
        }
        entries.append(LanguageModelFallbackEntry(configurationIdentifier: configurationIdentifier))
        saveEntries()
    }

    func remove(configurationIdentifier: UUID) {
        let entriesLeft = entries.filter { $0.configurationIdentifier != configurationIdentifier }
        guard entriesLeft != entries else { return }
        entries = entriesLeft
        saveEntries()
    }

    /// Moves an entry earlier (negative offset) or later (positive), stopping at either end of the list.
    func move(configurationIdentifier: UUID, by offset: Int) {
        guard let currentIndex = entries.firstIndex(where: { $0.configurationIdentifier == configurationIdentifier }) else {
            return
        }
        let newIndex = min(max(currentIndex + offset, 0), entries.count - 1)
        guard newIndex != currentIndex else { return }
        let movedEntry = entries.remove(at: currentIndex)
        entries.insert(movedEntry, at: newIndex)
        saveEntries()
    }

    /// The tick that lets this (cloud) entry answer for a model on this Mac or the user's network.
    func setAnswersForModelsOnThisMacOrNetwork(_ isAllowed: Bool, configurationIdentifier: UUID) {
        guard let entryIndex = entries.firstIndex(where: { $0.configurationIdentifier == configurationIdentifier }),
              entries[entryIndex].answersForModelsOnThisMacOrNetwork != isAllowed else {
            return
        }
        entries[entryIndex].answersForModelsOnThisMacOrNetwork = isAllowed
        saveEntries()
    }

    /// Forgets entries whose model was removed, so a model set up again later doesn't come back as a fallback unasked.
    func dropEntries(notIn existingConfigurationIdentifiers: Set<UUID>) {
        let entriesLeft = entries.filter { existingConfigurationIdentifiers.contains($0.configurationIdentifier) }
        guard entriesLeft != entries else { return }
        entries = entriesLeft
        saveEntries()
    }

    // MARK: - Storage

    /// Each element is read on its own, so one this build can't read (no model identifier) is skipped and gone at the
    /// next edit, without taking the others with it. A model listed twice keeps its first place, and the list stops
    /// at the most this build allows.
    static func decodeStoredEntries(from storedListData: Data) -> [LanguageModelFallbackEntry] {
        guard let storedElements = try? JSONSerialization.jsonObject(with: storedListData) as? [Any] else { return [] }
        var decodedEntries: [LanguageModelFallbackEntry] = []
        for storedElement in storedElements {
            guard let elementData = try? JSONSerialization.data(withJSONObject: storedElement),
                  let decodedEntry = try? JSONDecoder().decode(LanguageModelFallbackEntry.self, from: elementData),
                  !decodedEntries.contains(where: { $0.configurationIdentifier == decodedEntry.configurationIdentifier }) else {
                continue
            }
            decodedEntries.append(decodedEntry)
            if decodedEntries.count == LanguageModelFallbackEntry.maximumCount { break }
        }
        return decodedEntries
    }

    private func saveEntries() {
        guard let encodedEntries = try? JSONEncoder().encode(entries) else { return }
        userDefaults.set(encodedEntries, forKey: Self.listKey)
        // An older build reads only this key, and uses it only when the ChatGPT plan can't answer.
        if let firstEntry = entries.first {
            userDefaults.set(firstEntry.configurationIdentifier.uuidString, forKey: Self.legacyChatGPTPlanFallbackKey)
        } else {
            userDefaults.removeObject(forKey: Self.legacyChatGPTPlanFallbackKey)
        }
    }
}
