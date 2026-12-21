//
//  KitOfficialMerge.swift
//  elfhub
//
//  How a new version of an official kit goes in on top of the copy on this
//  Mac without undoing what the user changed. The kit is taken part by
//  part: a part is one command (everything in its folder under commands/)
//  or one other file (KIT.md, README.md…). Comparing each part with the
//  registry's files as they were added last time (KitOfficialRecord's
//  addedFileSHA256s):
//
//    - a part the user left as added takes the registry's new version, or
//      goes when the new version no longer has it;
//    - a part the user changed (edited, added a file to, or deleted) is
//      kept exactly as they have it, whatever the new version says;
//    - a part the user added is kept, and the registry's part of the same
//      name is left out;
//    - a part new in the registry is added, except a command like one of
//      the user's own (the same name or slug, in other words): that one is
//      left out, so the kit never holds two commands for the same job.
//
//  Either kit format, and an update from one to the other: a part is a
//  whole command folder or file whatever its files are called, so an
//  update to Kit Spec removes the KIT.md and COMMAND.md folders the user
//  never changed (a command left as added takes the new version's
//  command.json folder whole) and keeps, and lists, the command folders
//  they did, which then load beside the new files as the user's COMMAND.md
//  commands. A KIT.md the user changed isn't kept: kit.json describes the
//  kit then and KIT.md would never be read again, so it is listed as not
//  carried over (the daily update leaves such a kit for the user to update;
//  KitRegistryUpdatePlanning).
//
//  Pure: it reads and writes nothing (KitOfficialInstaller does).
//

import Foundation

nonisolated struct KitOfficialMergePlan: Equatable, Sendable {
    /// Every file the kit will have, by path inside the kit's folder.
    var files: [String: Data]
    /// SHA-256 of each of the registry's files counted as added (the next
    /// KitOfficialRecord's): what the next update compares with.
    var addedFileSHA256s: [String: String]
    /// The parts the user had changed, kept as they had them, by name
    /// ("count-invitations", "README.md").
    var keptUserChanges: [String]
    /// The registry's new commands left out because the user has one like
    /// it, by slug.
    var leftOutAsSimilar: [String]
    /// What the user changed that the new version's format no longer reads,
    /// left out ("KIT.md", when the kit moves to Kit Spec).
    var changesNotCarriedOver: [String] = []
}

nonisolated enum KitOfficialMerge {
    /// "commands/<slug>" for a file in a command's folder; otherwise the
    /// file's own path.
    static func kitPart(containingPath filePath: String) -> String {
        let pathComponents = filePath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if pathComponents.count >= 3, pathComponents[0] == Kit.commandsFolderName {
            return "\(Kit.commandsFolderName)/\(pathComponents[1])"
        }
        return filePath
    }

    /// The part's name for people: a command's slug, or a file's path.
    static func displayName(ofPart partIdentifier: String) -> String {
        let commandPrefix = Kit.commandsFolderName + "/"
        return partIdentifier.hasPrefix(commandPrefix) ? String(partIdentifier.dropFirst(commandPrefix.count)) : partIdentifier
    }

    /// Words two commands are compared by: their slug and their name (from
    /// COMMAND.md or Kit Spec's command.json), lowercased with everything but
    /// letters and digits as spaces, so "List pending invitations" is like
    /// "list-pending-invitations".
    static func comparableNames(ofCommandPart partIdentifier: String, files: [String: Data]) -> Set<String> {
        let commandSlug = displayName(ofPart: partIdentifier)
        var comparableNames: Set<String> = [normalizedName(commandSlug)]
        if let commandMarkdownData = files["\(partIdentifier)/\(KitCommand.fileName)"],
           let commandMarkdown = String(data: commandMarkdownData, encoding: .utf8),
           let command = KitCommand.parse(slug: commandSlug, commandMarkdown: commandMarkdown) {
            comparableNames.insert(normalizedName(command.name))
        }
        if let commandJSONData = files["\(partIdentifier)/\(KitSpecFormat.commandFileName)"],
           let commandObject = (try? JSONSerialization.jsonObject(with: commandJSONData)) as? [String: Any],
           let commandName = commandObject["name"] as? String {
            comparableNames.insert(normalizedName(commandName))
        }
        comparableNames.remove("")
        return comparableNames
    }

    static func normalizedName(_ name: String) -> String {
        String(name.lowercased().map { character in character.isLetter || character.isNumber ? character : " " })
            .split(separator: " ")
            .joined(separator: " ")
    }

    /// - Parameters:
    ///   - registryFiles: the new version's files as they'd be installed
    ///     (its KIT.md already marked official).
    ///   - localFiles: the kit's files on this Mac now ([:] when adding).
    ///   - addedFileSHA256s: the registry's files as added last time ([:]
    ///     when adding).
    static func plan(
        registryFiles: [String: Data],
        localFiles: [String: Data],
        addedFileSHA256s: [String: String]
    ) -> KitOfficialMergePlan {
        func paths(_ filePaths: some Sequence<String>, inPart partIdentifier: String) -> [String] {
            filePaths.filter { Self.kitPart(containingPath: $0) == partIdentifier }.sorted()
        }
        func isUnchanged(_ partFiles: [String], comparedWith expectedSHA256s: [String: String], in files: [String: Data]) -> Bool {
            Set(partFiles) == Set(expectedSHA256s.keys) && partFiles.allSatisfy { filePath in
                files[filePath].map(ElfImportValidator.sha256Hex) == expectedSHA256s[filePath]
            }
        }

        let registrySHA256s = registryFiles.mapValues(ElfImportValidator.sha256Hex)
        let everyPart = Set(Array(registryFiles.keys) + Array(localFiles.keys) + Array(addedFileSHA256s.keys)).map { Self.kitPart(containingPath: $0) }
        var mergePlan = KitOfficialMergePlan(files: [:], addedFileSHA256s: [:], keptUserChanges: [], leftOutAsSimilar: [])
        var newRegistryParts: [String] = []
        var userCommandParts: [String] = []

        func takeRegistryVersion(of partIdentifier: String) {
            for filePath in paths(registryFiles.keys, inPart: partIdentifier) {
                mergePlan.files[filePath] = registryFiles[filePath]
                mergePlan.addedFileSHA256s[filePath] = registrySHA256s[filePath]
            }
        }
        func keepLocalVersion(of partIdentifier: String) {
            for filePath in paths(localFiles.keys, inPart: partIdentifier) {
                mergePlan.files[filePath] = localFiles[filePath]
            }
        }

        for partIdentifier in Set(everyPart).sorted() {
            let addedPartSHA256s = addedFileSHA256s.filter { Self.kitPart(containingPath: $0.key) == partIdentifier }
            let localPartFiles = paths(localFiles.keys, inPart: partIdentifier)
            let registryPartFiles = paths(registryFiles.keys, inPart: partIdentifier)
            let isCommand = partIdentifier.hasPrefix(Kit.commandsFolderName + "/")

            if !addedPartSHA256s.isEmpty {
                if localPartFiles.isEmpty && registryPartFiles.isEmpty {
                    // Gone from both: nothing to keep or add.
                    continue
                }
                if isUnchanged(localPartFiles, comparedWith: addedPartSHA256s, in: localFiles) {
                    // As added: the registry's new version (or none).
                    takeRegistryVersion(of: partIdentifier)
                } else if !registryPartFiles.isEmpty,
                          isUnchanged(localPartFiles, comparedWith: registrySHA256s.filter { Self.kitPart(containingPath: $0.key) == partIdentifier }, in: localFiles) {
                    // Changed into exactly the new version: nothing to keep.
                    takeRegistryVersion(of: partIdentifier)
                } else {
                    // The user's: kept, and counted against the new version
                    // so it stays theirs next time too.
                    keepLocalVersion(of: partIdentifier)
                    for filePath in registryPartFiles { mergePlan.addedFileSHA256s[filePath] = registrySHA256s[filePath] }
                    mergePlan.keptUserChanges.append(displayName(ofPart: partIdentifier))
                    if isCommand && !localPartFiles.isEmpty { userCommandParts.append(partIdentifier) }
                }
            } else if !localPartFiles.isEmpty {
                // Added by the user: theirs, and the registry's of the same
                // name stays out.
                keepLocalVersion(of: partIdentifier)
                if isCommand { userCommandParts.append(partIdentifier) }
                if isCommand && !registryPartFiles.isEmpty { mergePlan.leftOutAsSimilar.append(displayName(ofPart: partIdentifier)) }
            } else {
                newRegistryParts.append(partIdentifier)
            }
        }

        // New in the registry: added unless it's a command like one of the
        // user's own.
        let userCommandNames = userCommandParts.reduce(into: Set<String>()) { names, partIdentifier in
            names.formUnion(comparableNames(ofCommandPart: partIdentifier, files: localFiles))
        }
        for partIdentifier in newRegistryParts {
            let isCommand = partIdentifier.hasPrefix(Kit.commandsFolderName + "/")
            if isCommand, !comparableNames(ofCommandPart: partIdentifier, files: registryFiles).isDisjoint(with: userCommandNames) {
                mergePlan.leftOutAsSimilar.append(displayName(ofPart: partIdentifier))
                continue
            }
            takeRegistryVersion(of: partIdentifier)
        }

        // A kit can't be without the file that describes it in the new
        // version's format (kit.json for Kit Spec, else KIT.md): the
        // registry's, if the user deleted theirs.
        let describingFileName = registryFiles[KitSpecFormat.kitFileName] != nil ? KitSpecFormat.kitFileName : Kit.fileName
        if mergePlan.files[describingFileName] == nil, let registryDescribingFile = registryFiles[describingFileName] {
            mergePlan.files[describingFileName] = registryDescribingFile
            mergePlan.addedFileSHA256s[describingFileName] = registrySHA256s[describingFileName]
            mergePlan.keptUserChanges.removeAll { $0 == describingFileName }
        }
        // Moving to Kit Spec: kit.json describes the kit, so a KIT.md the
        // user changed would sit there unread (and cost the kit its official
        // trust). Left out and said so, never "kept".
        if registryFiles[KitSpecFormat.kitFileName] != nil, mergePlan.keptUserChanges.contains(Kit.fileName) {
            mergePlan.files[Kit.fileName] = nil
            mergePlan.keptUserChanges.removeAll { $0 == Kit.fileName }
            mergePlan.changesNotCarriedOver.append(Kit.fileName)
        }
        mergePlan.leftOutAsSimilar.sort()
        return mergePlan
    }
}
