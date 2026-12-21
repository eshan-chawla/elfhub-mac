//
//  KitRegistryUpdater.swift
//  elfhub
//
//  "Keep official kits up to date" (Settings › Kits › Official kits, on by
//  default): once a day elfhub reads its kit registry on GitHub
//  (KitRegistry), adds the official kits this Mac doesn't have yet and
//  updates the ones it has, keeping every command or file the user changed
//  or added (KitOfficialMerge). It leaves out:
//    - a kit the user deleted (Add in Settings brings it back),
//    - a kit whose name one of the user's own kits already has (two kits
//      for the same site would leave Elfs guessing which to use; Add in
//      Settings still adds it, as "linkedin-2"),
//    - an update to Kit Spec's format of a kit whose KIT.md the user
//      changed: those changes wouldn't carry over, so the kit stays as it is
//      (still official) and the report says so; Update in Settings is the
//      user's own choice.
//  "Update now" in Settings runs the same check at once, switch on or off.
//  A check that fails (offline, GitHub down) waits for the next day like
//  one that worked, so the registry is asked at most once a day. Nothing
//  here runs in the unit-test host, which has no registry client.
//

import Combine
import Foundation

nonisolated enum KitRegistryUpdateSettings {
    static let keepsOfficialKitsUpToDateKey = "keepsOfficialKitsUpToDate"
    static let lastCheckDateKey = "officialKitsLastCheckDate"
    /// The version the daily check last held back for each official kit (registry slug → version): its note is said
    /// once per version, and that version isn't downloaded again while the user's changes still hold it back.
    static let heldBackUpdateVersionsKey = "officialKitsHeldBackUpdateVersions"

    static func heldBackUpdateVersions(userDefaults: UserDefaults = .standard) -> [String: String] {
        userDefaults.dictionary(forKey: heldBackUpdateVersionsKey) as? [String: String] ?? [:]
    }

    /// On unless the user turned it off.
    static func keepsOfficialKitsUpToDate(userDefaults: UserDefaults = .standard) -> Bool {
        userDefaults.object(forKey: keepsOfficialKitsUpToDateKey) as? Bool ?? true
    }
}

/// What one daily check did, for Settings.
nonisolated struct KitRegistryUpdateReport: Equatable, Sendable {
    var addedKitNames: [String] = []
    var updatedKitNames: [String] = []
    /// What an update kept or left out: "LinkedIn: kept your changes to
    /// count-invitations."
    var notes: [String] = []
    /// Why the registry or a kit couldn't be read, in words for the user.
    var problems: [String] = []
}

/// One registry kit a check adds or updates.
nonisolated struct KitRegistryPlannedChange: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case add
        case update(localSlug: String)
    }

    let registryEntry: KitRegistryEntry
    let kind: Kind
}

nonisolated enum KitRegistryUpdatePlanning {
    static let checkIntervalSeconds: TimeInterval = 24 * 60 * 60

    /// A day since the last check (or never checked). A last check "in the
    /// future" means the clock was set back: due, rather than waiting for
    /// the clock to catch up.
    static func isCheckDue(lastCheckDate: Date?, now: Date) -> Bool {
        guard let lastCheckDate else { return true }
        return lastCheckDate > now || now.timeIntervalSince(lastCheckDate) >= checkIntervalSeconds
    }

    /// "LinkedIn: kept your changes to count-invitations.", "LinkedIn: left
    /// out list-invitations, like a command you have." and what didn't
    /// carry over into a new format.
    static func notes(about installResult: KitOfficialInstallResult, kitName: String) -> [String] {
        var notes: [String] = []
        if !installResult.keptUserChanges.isEmpty {
            let keptCommandNames = installResult.keptUserChanges.joined(separator: ", ")
            notes.append(String(
                localized: "\(kitName): kept your changes to \(keptCommandNames).",
                comment: "Settings › Kits: an official kit update kept the user's changes."
            ))
        }
        if !installResult.leftOutAsSimilar.isEmpty {
            let leftOutCommandNames = installResult.leftOutAsSimilar.joined(separator: ", ")
            if installResult.leftOutAsSimilar.count == 1 {
                notes.append(String(
                    localized: "\(kitName): left out \(leftOutCommandNames), like a command you have.",
                    comment: "Settings › Kits: an official kit update skipped a command like the user's."
                ))
            } else {
                notes.append(String(
                    localized: "\(kitName): left out \(leftOutCommandNames), like commands you have.",
                    comment: "Settings › Kits: an official kit update skipped commands like the user's."
                ))
            }
        }
        if !installResult.changesNotCarriedOver.isEmpty {
            let fileNames = installResult.changesNotCarriedOver.joined(separator: ", ")
            notes.append(String(
                localized: "\(kitName): your changes to \(fileNames) don't carry into its new format; the earlier copy, with them, is in the Trash.",
                comment: "Settings › Kits: an official kit moved to a new format left out a file the user changed (KIT.md). Kit name, file names."
            ))
        }
        return notes
    }

    /// An update a check leaves for the user because the user's changes
    /// wouldn't carry into the new format: "LinkedIn: version 1.1.0 is in a
    /// new format your changes to KIT.md won't carry into, so it waits for
    /// you to update it."
    static func heldBackNote(for registryEntry: KitRegistryEntry, changesThatWontCarryOver: [String]) -> String {
        let fileNames = changesThatWontCarryOver.joined(separator: ", ")
        return String(
            localized: "\(registryEntry.name): version \(registryEntry.version) is in a new format your changes to \(fileNames) won't carry into, so it waits for you to update it.",
            comment: "Settings › Kits: the daily check left an official kit's update for the user. Kit name, version, file names (KIT.md)."
        )
    }

    /// The registry kits a check adds or updates, in the registry's order. An
    /// update held back at this version (`heldBackUpdateVersions`) is left
    /// while the user's changes still hold it back.
    static func plannedChanges(
        for registryEntries: [KitRegistryEntry],
        library: KitLibrary,
        heldBackUpdateVersions: [String: String] = [:]
    ) -> [KitRegistryPlannedChange] {
        let officialKitsRemovedByUser = library.officialKitsRemovedByUser()
        return registryEntries.compactMap { registryEntry in
            switch KitOfficialInstaller.status(of: registryEntry, library: library) {
            case .notAdded:
                guard !officialKitsRemovedByUser.contains(registryEntry.slug),
                      library.uniqueSlug(startingFrom: registryEntry.slug) == registryEntry.slug else { return nil }
                return KitRegistryPlannedChange(registryEntry: registryEntry, kind: .add)
            case let .updateAvailable(localSlug, _):
                // The user's own choice when their changes wouldn't carry over (decided once its package is read).
                if heldBackUpdateVersions[registryEntry.slug] == registryEntry.version,
                   !KitOfficialInstaller.changedKitMarkdownOfFormatOneKit(registrySlug: registryEntry.slug, library: library).isEmpty {
                    return nil
                }
                return KitRegistryPlannedChange(registryEntry: registryEntry, kind: .update(localSlug: localSlug))
            case .added:
                return nil
            }
        }
    }
}

@MainActor
final class KitRegistryUpdater: ObservableObject {
    @Published private(set) var isChecking = false
    /// What the last check this session did (nil: none yet).
    @Published private(set) var lastReport: KitRegistryUpdateReport?

    /// The first check waits a little after launch, out of the way of
    /// everything elfhub starts then.
    static let secondsAfterLaunch: UInt64 = 30
    /// How often it looks whether a day has passed (elfhub left running
    /// for days, or the Mac asleep through the day).
    static let secondsBetweenLooks: UInt64 = 60 * 60

    private let registryClient: KitRegistryClient
    private let library: KitLibrary
    private let userDefaults: UserDefaults
    private let currentDate: () -> Date
    /// Adds or updates a kit whose .kit matched its entry
    /// (CompanionManager.installOfficialKit, which also refreshes Settings).
    private let installVerifiedPackage: (KitVerifiedRegistryPackage) throws -> KitOfficialInstallResult
    private var scheduleTask: Task<Void, Never>?

    init(
        registryClient: KitRegistryClient,
        library: KitLibrary,
        userDefaults: UserDefaults = .standard,
        currentDate: @escaping () -> Date = Date.init,
        installVerifiedPackage: @escaping (KitVerifiedRegistryPackage) throws -> KitOfficialInstallResult
    ) {
        self.registryClient = registryClient
        self.library = library
        self.userDefaults = userDefaults
        self.currentDate = currentDate
        self.installVerifiedPackage = installVerifiedPackage
    }

    var lastCheckDate: Date? {
        userDefaults.object(forKey: KitRegistryUpdateSettings.lastCheckDateKey) as? Date
    }

    func start() {
        guard scheduleTask == nil else { return }
        scheduleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.secondsAfterLaunch * 1_000_000_000)
            while !Task.isCancelled {
                await self?.checkIfDue()
                try? await Task.sleep(nanoseconds: Self.secondsBetweenLooks * 1_000_000_000)
            }
        }
    }

    /// Checks when the switch is on and a day has passed since the last
    /// check; otherwise asks nothing.
    func checkIfDue() async {
        guard KitRegistryUpdateSettings.keepsOfficialKitsUpToDate(userDefaults: userDefaults),
              KitRegistryUpdatePlanning.isCheckDue(lastCheckDate: lastCheckDate, now: currentDate()) else { return }
        await check()
    }

    @discardableResult
    func check() async -> KitRegistryUpdateReport {
        guard !isChecking else { return lastReport ?? KitRegistryUpdateReport() }
        isChecking = true
        defer { isChecking = false }
        // Counted as a check whether or not GitHub answers: at most one a day.
        userDefaults.set(currentDate(), forKey: KitRegistryUpdateSettings.lastCheckDateKey)
        var report = KitRegistryUpdateReport()
        do {
            let registryEntries = try await registryClient.fetchIndex()
            // Only versions still waiting for the user are remembered: an update the user made, or a newer version,
            // ends the record (a newer one held back is said once more).
            var heldBackUpdateVersions = KitRegistryUpdateSettings.heldBackUpdateVersions(userDefaults: userDefaults).filter { registrySlug, heldBackVersion in
                registryEntries.contains { registryEntry in
                    guard registryEntry.slug == registrySlug, registryEntry.version == heldBackVersion,
                          case .updateAvailable = KitOfficialInstaller.status(of: registryEntry, library: library) else { return false }
                    return true
                }
            }
            defer { userDefaults.set(heldBackUpdateVersions, forKey: KitRegistryUpdateSettings.heldBackUpdateVersionsKey) }
            let plannedChanges = KitRegistryUpdatePlanning.plannedChanges(
                for: registryEntries, library: library, heldBackUpdateVersions: heldBackUpdateVersions
            )
            for plannedChange in plannedChanges {
                let registryEntry = plannedChange.registryEntry
                do {
                    let verifiedPackage = try await registryClient.downloadVerifiedPackage(for: registryEntry)
                    // The user may have added, deleted or changed it while it
                    // downloaded: only what's still planned goes in.
                    guard KitRegistryUpdatePlanning.plannedChanges(
                        for: [registryEntry], library: library, heldBackUpdateVersions: heldBackUpdateVersions
                    ).first == plannedChange else { continue }
                    // The package, as downloaded, decides: one with a kit.json would leave out a KIT.md the user changed.
                    if case .update = plannedChange.kind {
                        let changesThatWontCarryOver = KitOfficialInstaller.changesThatWontCarryOver(to: verifiedPackage, library: library)
                        if !changesThatWontCarryOver.isEmpty {
                            heldBackUpdateVersions[registryEntry.slug] = registryEntry.version
                            report.notes.append(KitRegistryUpdatePlanning.heldBackNote(
                                for: registryEntry, changesThatWontCarryOver: changesThatWontCarryOver
                            ))
                            continue
                        }
                    }
                    let installResult = try installVerifiedPackage(verifiedPackage)
                    switch plannedChange.kind {
                    case .add: report.addedKitNames.append(registryEntry.name)
                    case .update: report.updatedKitNames.append(registryEntry.name)
                    }
                    report.notes += KitRegistryUpdatePlanning.notes(about: installResult, kitName: registryEntry.name)
                } catch {
                    report.problems.append(String(
                        localized: "\(registryEntry.name): \(error.localizedDescription)",
                        comment: "Settings › Kits: an official kit's name and why it couldn't be added."
                    ))
                }
            }
        } catch {
            report.problems.append(error.localizedDescription)
        }
        lastReport = report
        return report
    }
}
