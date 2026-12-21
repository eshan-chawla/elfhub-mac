//
//  KitRegistryIndexReading.swift
//  elfhub
//
//  Reading an official kit registry's index.json, in either of its two
//  formats, and checking a downloaded kit against what its entry says:
//
//    com.elfhub.kit-registry   elfhub's own (0.2.0): each kit at
//                              kits/<slug>.kit, a format-1 .kit
//    kit-registry              Kit Spec 0.1's (spec/registry.md): each kit
//                              at a path relative to index.json (the
//                              elfhub-kits repo uses
//                              packages/<slug>-<version>.kit), with the
//                              fields its kit.json gives copied beside it
//
//  Both are read leniently, one entry at a time: an entry that isn't
//  complete or points anywhere but at its own kit inside the registry is
//  left out, never the whole index. An entry's `url` (an address on another
//  host) is always left out: elfhub reads the registry only from its own
//  repo (AGENTS.md, Network).
//
//  Foundation only, like KitStaticChecks: scripts/kits/kit-registry.sh
//  compiles this file into the maintainer's registry tool, so the tool
//  checks an index exactly as elfhub reads it.
//

import Foundation

/// Which of the two index formats an entry was listed in: where its .kit is
/// read from, and what it is checked against.
nonisolated enum KitRegistryIndexFormat: Equatable, Sendable {
    /// elfhub's own `com.elfhub.kit-registry` (0.2.0's).
    case elfhubFormat1
    /// Kit Spec's `kit-registry`.
    case kitSpec
}

/// What a Kit Spec index entry copies from its kit's kit.json (and, for
/// `commands`, its command folders), as listed: nil where the entry doesn't
/// give the field. A host must check each one given against the package
/// (spec/registry.md §1). `name` and `version` are required, so they're the
/// entry's own.
nonisolated struct KitRegistryCopiedFields: Equatable, Sendable {
    var kitSpec: String?
    var description: String?
    /// The publisher's text fields as listed (name, domain, url…).
    var publisher: [String: String]?
    var sites: [String]?
    /// Each app as compact JSON with sorted keys, so two lists compare.
    var apps: [String]?
    var effects: [String]?
    var commands: [String]?
    var categories: [String]?
}

/// One kit in the registry's index.json.
nonisolated struct KitRegistryEntry: Codable, Equatable, Sendable {
    var slug: String
    var name: String
    /// "" when the entry gives none.
    var description: String
    var version: String
    /// Its commands' slugs, to show before it's added ([] when the entry
    /// gives none).
    var commands: [String]
    /// Where its .kit is, relative to index.json: "kits/<slug>.kit" in
    /// elfhub's own format; in Kit Spec's, a path inside the registry whose
    /// file is named after the kit (KitRegistryIndexReading.isPackageFile).
    var file: String
    var size: Int
    var sha256: String
    /// Never written to an index: known from the index it was read from.
    var indexFormat: KitRegistryIndexFormat = .elfhubFormat1
    /// A Kit Spec entry's copied fields; nil for elfhub's own format.
    var copiedFields: KitRegistryCopiedFields? = nil

    private enum CodingKeys: String, CodingKey {
        case slug, name, description, version, commands, file, size, sha256
    }
}

extension KitRegistryEntry {
    /// elfhub's own format, read leniently: an entry without a description
    /// or a command list still reads (0.2.0 needed both, and one entry
    /// without them made it drop the whole index).
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        slug = try container.decode(String.self, forKey: .slug)
        name = try container.decode(String.self, forKey: .name)
        description = (try? container.decodeIfPresent(String.self, forKey: .description)) ?? ""
        version = try container.decode(String.self, forKey: .version)
        commands = (try? container.decodeIfPresent([String].self, forKey: .commands)) ?? []
        file = try container.decode(String.self, forKey: .file)
        size = try container.decode(Int.self, forKey: .size)
        sha256 = try container.decode(String.self, forKey: .sha256)
    }
}

/// elfhub's own index format (`com.elfhub.kit-registry`).
nonisolated struct KitRegistryIndex: Codable, Equatable, Sendable {
    static let formatIdentifier = "com.elfhub.kit-registry"
    static let currentFormatVersion = 1

    var format: String
    var formatVersion: Int
    var kits: [KitRegistryEntry]

    init(format: String, formatVersion: Int, kits: [KitRegistryEntry]) {
        self.format = format
        self.formatVersion = formatVersion
        self.kits = kits
    }

    private enum CodingKeys: String, CodingKey {
        case format, formatVersion, kits
    }

    /// One entry that doesn't decode is left out; the rest still read.
    nonisolated private struct LenientEntry: Decodable {
        let entry: KitRegistryEntry?
        init(from decoder: any Decoder) throws {
            entry = try? KitRegistryEntry(from: decoder)
        }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        format = try container.decode(String.self, forKey: .format)
        formatVersion = try container.decode(Int.self, forKey: .formatVersion)
        kits = try container.decode([LenientEntry].self, forKey: .kits).compactMap(\.entry)
    }
}

/// Why an index (or one entry in it) can't be read, in plain English for the
/// registry tool; the app says its own words (KitRegistryProblem).
nonisolated enum KitRegistryIndexReadingFailure: Error, Equatable {
    /// Not an index in either format.
    case notAnIndex
    /// An index in a format version newer than this elfhub reads.
    case newerFormatVersion
}

/// An entry an index lists that is left out, and why (for the registry tool).
nonisolated struct KitRegistryLeftOutEntry: Equatable, Sendable {
    /// Its place in the index's list, from 0.
    var position: Int
    /// Its slug, when it has one that reads as text.
    var slug: String?
    var reason: String
}

nonisolated enum KitRegistryIndexReading {
    static let kitSpecFormatIdentifier = "kit-registry"
    static let kitSpecCurrentFormatVersion = 1

    /// Kit Spec 0.1's effects (kit.schema.json's `effect`).
    static let knownEffects: Set<String> = [
        "read", "navigate", "fill", "submit", "upload", "download", "local-files", "network",
        "publish", "message", "purchase", "delete", "account",
    ]

    // MARK: Reading an index

    /// The entries an index lists that are complete and point at their own
    /// kit inside the registry, in either format, and the ones left out.
    /// Doesn't decide what elfhub adds (KitRegistryClient also leaves out a
    /// built-in kit's name, a second entry for a slug, a size over the
    /// limit); only what the index format allows.
    static func readEntries(fromIndexData indexData: Data) throws
        -> (entries: [KitRegistryEntry], leftOut: [KitRegistryLeftOutEntry]) {
        guard let indexObject = (try? JSONSerialization.jsonObject(with: indexData)) as? [String: Any] else {
            throw KitRegistryIndexReadingFailure.notAnIndex
        }
        switch indexObject["format"] as? String {
        case kitSpecFormatIdentifier?:
            return try kitSpecEntries(fromIndexObject: indexObject)
        case KitRegistryIndex.formatIdentifier?:
            return try elfhubFormat1Entries(fromIndexData: indexData)
        default:
            throw KitRegistryIndexReadingFailure.notAnIndex
        }
    }

    private static func elfhubFormat1Entries(fromIndexData indexData: Data) throws
        -> (entries: [KitRegistryEntry], leftOut: [KitRegistryLeftOutEntry]) {
        guard let registryIndex = try? JSONDecoder().decode(KitRegistryIndex.self, from: indexData) else { throw KitRegistryIndexReadingFailure.notAnIndex }
        guard registryIndex.formatVersion <= KitRegistryIndex.currentFormatVersion else { throw KitRegistryIndexReadingFailure.newerFormatVersion }
        var entries: [KitRegistryEntry] = []
        var leftOut: [KitRegistryLeftOutEntry] = []
        for (position, registryEntry) in registryIndex.kits.enumerated() {
            if isPackageFile(registryEntry.file, ofKitSlug: registryEntry.slug, version: registryEntry.version, indexFormat: .elfhubFormat1) {
                entries.append(registryEntry)
            } else {
                leftOut.append(KitRegistryLeftOutEntry(
                    position: position, slug: registryEntry.slug, reason: "its file isn't kits/<slug>.kit"
                ))
            }
        }
        return (entries, leftOut)
    }

    private static func kitSpecEntries(fromIndexObject indexObject: [String: Any]) throws
        -> (entries: [KitRegistryEntry], leftOut: [KitRegistryLeftOutEntry]) {
        guard let formatVersion = integerValue(indexObject["formatVersion"]) else { throw KitRegistryIndexReadingFailure.notAnIndex }
        guard formatVersion <= kitSpecCurrentFormatVersion else { throw KitRegistryIndexReadingFailure.newerFormatVersion }
        guard let entryValues = indexObject["kits"] as? [Any] else { throw KitRegistryIndexReadingFailure.notAnIndex }
        var entries: [KitRegistryEntry] = []
        var leftOut: [KitRegistryLeftOutEntry] = []
        for (position, entryValue) in entryValues.enumerated() {
            switch kitSpecEntry(fromJSONValue: entryValue) {
            case let .success(registryEntry):
                entries.append(registryEntry)
            case let .failure(problem):
                leftOut.append(KitRegistryLeftOutEntry(
                    position: position, slug: (entryValue as? [String: Any])?["slug"] as? String, reason: problem.reason
                ))
            }
        }
        return (entries, leftOut)
    }

    nonisolated private struct EntryProblem: Error {
        let reason: String
    }

    /// One Kit Spec entry, checked against registry-index.schema.json's
    /// rules for it (required fields, their types and patterns, exactly one
    /// of `file` and `url`) and elfhub's: no `url`, and a `file` that is its
    /// own kit's inside the registry.
    private static func kitSpecEntry(fromJSONValue entryValue: Any) -> Result<KitRegistryEntry, EntryProblem> {
        guard let entryObject = entryValue as? [String: Any] else { return .failure(EntryProblem(reason: "it isn't an object")) }
        guard let slug = entryObject["slug"] as? String, isSpecSlug(slug) else {
            return .failure(EntryProblem(reason: "its slug is missing or isn't a slug"))
        }
        guard let name = entryObject["name"] as? String else { return .failure(EntryProblem(reason: "it has no name")) }
        guard let version = entryObject["version"] as? String, isSpecVersion(version) else {
            return .failure(EntryProblem(reason: "its version is missing or isn't MAJOR.MINOR or MAJOR.MINOR.PATCH"))
        }
        guard let size = integerValue(entryObject["size"]), size >= 1 else {
            return .failure(EntryProblem(reason: "its size is missing or isn't a whole number of at least 1"))
        }
        guard let sha256 = entryObject["sha256"] as? String, isLowercaseSHA256Hex(sha256) else {
            return .failure(EntryProblem(reason: "its sha256 is missing or isn't 64 lowercase hex digits"))
        }
        let hasFile = entryObject["file"] != nil
        let hasURL = entryObject["url"] != nil
        guard hasFile != hasURL else { return .failure(EntryProblem(reason: "it needs exactly one of file and url")) }
        guard let file = entryObject["file"] as? String else {
            // elfhub reads the registry only from its own repo: never an address elsewhere.
            return .failure(EntryProblem(reason: "it gives a url, and elfhub reads kits only from inside the registry"))
        }
        guard isPackageFile(file, ofKitSlug: slug, version: version, indexFormat: .kitSpec) else {
            return .failure(EntryProblem(reason: "its file isn't a path inside the registry to <slug>.kit or <slug>-<version>.kit"))
        }

        var copiedFields = KitRegistryCopiedFields()
        func optionalText(_ key: String) throws -> String? {
            guard let value = entryObject[key] else { return nil }
            guard let text = value as? String else { throw EntryProblem(reason: "its \(key) isn't text") }
            return text
        }
        func optionalTextList(_ key: String) throws -> [String]? {
            guard let value = entryObject[key] else { return nil }
            guard let list = value as? [Any], list.allSatisfy({ $0 is String }) else { throw EntryProblem(reason: "its \(key) isn't a list of text") }
            return list.compactMap { $0 as? String }
        }
        do {
            copiedFields.description = try optionalText("description")
            copiedFields.kitSpec = try optionalText("kitSpec")
            copiedFields.sites = try optionalTextList("sites")
            copiedFields.commands = try optionalTextList("commands")
            copiedFields.categories = try optionalTextList("categories")
            copiedFields.effects = try optionalTextList("effects")
            if let effects = copiedFields.effects, let unknownEffect = effects.first(where: { !knownEffects.contains($0) }) {
                throw EntryProblem(reason: "its effects list \(unknownEffect), which isn't a Kit Spec effect")
            }
            if let publisherValue = entryObject["publisher"] {
                guard let publisherObject = publisherValue as? [String: Any] else { throw EntryProblem(reason: "its publisher isn't an object") }
                var publisherFields: [String: String] = [:]
                for (publisherKey, publisherFieldValue) in publisherObject {
                    guard let publisherText = publisherFieldValue as? String else { throw EntryProblem(reason: "its publisher's \(publisherKey) isn't text") }
                    publisherFields[publisherKey] = publisherText
                }
                copiedFields.publisher = publisherFields
            }
            if let appsValue = entryObject["apps"] {
                guard let appValues = appsValue as? [Any] else { throw EntryProblem(reason: "its apps isn't a list") }
                copiedFields.apps = try appValues.map { appValue in
                    guard let appText = canonicalJSONText(appValue) else { throw EntryProblem(reason: "one of its apps isn't JSON") }
                    return appText
                }
            }
        } catch {
            return .failure(error as? EntryProblem ?? EntryProblem(reason: "it doesn't read"))
        }
        return .success(KitRegistryEntry(
            slug: slug,
            name: name,
            description: copiedFields.description ?? "",
            version: version,
            commands: copiedFields.commands ?? [],
            file: file,
            size: size,
            sha256: sha256,
            indexFormat: .kitSpec,
            copiedFields: copiedFields
        ))
    }

    // MARK: Where an entry's kit is

    /// Whether `file` is the entry's own kit inside the registry. elfhub's
    /// own format: exactly "kits/<slug>.kit". Kit Spec's: a relative path of
    /// at most four plain parts (letters, digits, ".", "-", "_"; none
    /// hidden, empty, "." or ".."), so it can only name a file inside the
    /// registry, ending in "<slug>.kit" or "<slug>-<version>.kit", so an
    /// entry can only name its own kit.
    static func isPackageFile(_ file: String, ofKitSlug kitSlug: String, version: String, indexFormat: KitRegistryIndexFormat) -> Bool {
        switch indexFormat {
        case .elfhubFormat1:
            return file == "kits/\(kitSlug).kit"
        case .kitSpec:
            let pathParts = file.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard (1...4).contains(pathParts.count), let fileName = pathParts.last else { return false }
            for pathPart in pathParts {
                guard !pathPart.isEmpty, !pathPart.hasPrefix("."),
                      pathPart.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }) else {
                    return false
                }
            }
            return fileName == "\(kitSlug).kit" || fileName == "\(kitSlug)-\(version).kit"
        }
    }

    // MARK: Checking a kit against its entry

    /// The fields a Kit Spec entry copies that its package disagrees with,
    /// by name ([] when they all agree). `kitFiles` are the package's files
    /// by path inside the kit. Each field the entry gives is compared:
    /// name, version, description (when kit.json has one), kitSpec and the
    /// publisher's fields as given exactly; sites, apps, effects and
    /// categories as sets (kit.json's, an absent one as none); commands
    /// with the package's command folders that hold a command.json. A
    /// package without a kit.json that reads disagrees on everything.
    static func fieldsThePackageDisagreesWith(entry registryEntry: KitRegistryEntry, kitFiles: [String: Data]) -> [String] {
        guard let kitJSONData = kitFiles["kit.json"],
              let kitObject = (try? JSONSerialization.jsonObject(with: kitJSONData)) as? [String: Any] else {
            return ["kit.json"]
        }
        let copiedFields = registryEntry.copiedFields ?? KitRegistryCopiedFields()
        let targetsObject = kitObject["targets"] as? [String: Any] ?? [:]
        var disagreements: [String] = []

        if (kitObject["name"] as? String) != registryEntry.name { disagreements.append("name") }
        if (kitObject["version"] as? String) != registryEntry.version { disagreements.append("version") }
        // registry.md: a copied field is kit.json's, so a description listed for a kit.json without one disagrees too.
        if let listedDescription = copiedFields.description, (kitObject["description"] as? String) != listedDescription {
            disagreements.append("description")
        }
        if let listedKitSpec = copiedFields.kitSpec, (kitObject["kitSpec"] as? String) != listedKitSpec {
            disagreements.append("kitSpec")
        }
        if let listedPublisher = copiedFields.publisher {
            let kitPublisher = kitObject["publisher"] as? [String: Any] ?? [:]
            if listedPublisher.contains(where: { publisherKey, publisherText in (kitPublisher[publisherKey] as? String) != publisherText }) {
                disagreements.append("publisher")
            }
        }
        func textSet(_ jsonValue: Any?) -> Set<String> {
            Set((jsonValue as? [Any] ?? []).compactMap { $0 as? String })
        }
        if let listedSites = copiedFields.sites, Set(listedSites) != textSet(targetsObject["sites"]) { disagreements.append("sites") }
        if let listedApps = copiedFields.apps,
           Set(listedApps) != Set((targetsObject["apps"] as? [Any] ?? []).compactMap(canonicalJSONText)) {
            disagreements.append("apps")
        }
        if let listedEffects = copiedFields.effects, Set(listedEffects) != textSet(kitObject["effects"]) { disagreements.append("effects") }
        if let listedCategories = copiedFields.categories, Set(listedCategories) != textSet(kitObject["categories"]) {
            disagreements.append("categories")
        }
        if let listedCommands = copiedFields.commands, Set(listedCommands) != commandSlugs(inKitFiles: kitFiles) {
            disagreements.append("commands")
        }
        return disagreements
    }

    /// The command folders that hold a command.json ("commands/<slug>/command.json").
    static func commandSlugs(inKitFiles kitFiles: [String: Data]) -> Set<String> {
        Set(kitFiles.keys.compactMap { filePath -> String? in
            let pathParts = filePath.split(separator: "/", omittingEmptySubsequences: false)
            guard pathParts.count == 3, pathParts[0] == "commands", pathParts[2] == "command.json" else { return nil }
            return String(pathParts[1])
        })
    }

    // MARK: Small readers

    /// Registry-index.schema.json's slug: lowercase letters and digits in
    /// groups joined by single hyphens, at most 64 characters.
    static func isSpecSlug(_ candidate: String) -> Bool {
        guard !candidate.isEmpty, candidate.count <= 64 else { return false }
        let groups = candidate.split(separator: "-", omittingEmptySubsequences: false)
        return groups.allSatisfy { group in
            !group.isEmpty && group.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber) }
        }
    }

    /// MAJOR.MINOR or MAJOR.MINOR.PATCH, digits only (the spec's version pattern).
    static func isSpecVersion(_ candidate: String) -> Bool {
        let versionParts = candidate.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(versionParts.count) else { return false }
        return versionParts.allSatisfy { versionPart in !versionPart.isEmpty && versionPart.allSatisfy { $0.isASCII && $0.isNumber } }
    }

    static func isLowercaseSHA256Hex(_ candidate: String) -> Bool {
        candidate.count == 64 && candidate.allSatisfy { $0.isASCII && ($0.isNumber || ("a"..."f").contains($0)) }
    }

    /// A JSON whole number (not a boolean, not a fraction).
    static func integerValue(_ jsonValue: Any?) -> Int? {
        guard let numberValue = jsonValue as? NSNumber, CFGetTypeID(numberValue) != CFBooleanGetTypeID() else { return nil }
        let doubleValue = numberValue.doubleValue
        guard doubleValue.rounded() == doubleValue, abs(doubleValue) < 9_007_199_254_740_992 else { return nil }
        return Int(doubleValue)
    }

    static func canonicalJSONText(_ jsonValue: Any) -> String? {
        guard JSONSerialization.isValidJSONObject([jsonValue]),
              let jsonData = try? JSONSerialization.data(withJSONObject: [jsonValue], options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        return String(decoding: jsonData, as: UTF8.self)
    }
}

/// Which of two kit versions is newer, as semantic versions: numbers part by
/// part ("1.10" after "1.9"), a missing part counting as 0 ("1.0.0" is
/// "1.0", and "1.1.0" is newer than "1.0"), a pre-release before its release
/// ("1.0.0-beta" before "1.0.0") and build metadata ignored ("1.0.0+2" is
/// "1.0.0"). A part that isn't a number is compared as text.
nonisolated enum KitVersionOrder {
    static func isVersion(_ candidateVersion: String, newerThan currentVersion: String) -> Bool {
        compare(candidateVersion, currentVersion) == .orderedDescending
    }

    static func isSameVersion(_ firstVersion: String, _ secondVersion: String) -> Bool {
        compare(firstVersion, secondVersion) == .orderedSame
    }

    static func compare(_ firstVersion: String, _ secondVersion: String) -> ComparisonResult {
        let firstParts = versionParts(firstVersion)
        let secondParts = versionParts(secondVersion)
        for partIndex in 0..<max(firstParts.release.count, secondParts.release.count) {
            let firstPart = partIndex < firstParts.release.count ? firstParts.release[partIndex] : "0"
            let secondPart = partIndex < secondParts.release.count ? secondParts.release[partIndex] : "0"
            let partOrder = compareIdentifiers(firstPart, secondPart)
            if partOrder != .orderedSame { return partOrder }
        }
        // A release is newer than any of its pre-releases.
        switch (firstParts.preRelease.isEmpty, secondParts.preRelease.isEmpty) {
        case (true, true): return .orderedSame
        case (true, false): return .orderedDescending
        case (false, true): return .orderedAscending
        case (false, false): break
        }
        for partIndex in 0..<max(firstParts.preRelease.count, secondParts.preRelease.count) {
            // The one with more parts, the rest being equal, is newer.
            guard partIndex < firstParts.preRelease.count else { return .orderedAscending }
            guard partIndex < secondParts.preRelease.count else { return .orderedDescending }
            let partOrder = compareIdentifiers(firstParts.preRelease[partIndex], secondParts.preRelease[partIndex])
            if partOrder != .orderedSame { return partOrder }
        }
        return .orderedSame
    }

    /// "1.2.0-beta.1+build.5" → release ["1", "2", "0"], pre-release ["beta", "1"].
    private static func versionParts(_ version: String) -> (release: [String], preRelease: [String]) {
        var versionText = version.trimmingCharacters(in: .whitespaces)
        if let buildMetadataStart = versionText.firstIndex(of: "+") { versionText = String(versionText[..<buildMetadataStart]) }
        var preReleaseText = ""
        if let preReleaseStart = versionText.firstIndex(of: "-") {
            preReleaseText = String(versionText[versionText.index(after: preReleaseStart)...])
            versionText = String(versionText[..<preReleaseStart])
        }
        let releaseParts = versionText.split(separator: ".").map(String.init)
        let preReleaseParts = preReleaseText.isEmpty ? [] : preReleaseText.split(separator: ".").map(String.init)
        return (releaseParts, preReleaseParts)
    }

    /// Numbers by value, a number before text, text with its digits read as
    /// numbers ("beta10" after "beta9").
    private static func compareIdentifiers(_ firstIdentifier: String, _ secondIdentifier: String) -> ComparisonResult {
        if firstIdentifier == secondIdentifier { return .orderedSame }
        switch (Int(firstIdentifier), Int(secondIdentifier)) {
        case let (firstNumber?, secondNumber?):
            if firstNumber == secondNumber { return .orderedSame }
            return firstNumber > secondNumber ? .orderedDescending : .orderedAscending
        case (_?, nil): return .orderedAscending
        case (nil, _?): return .orderedDescending
        case (nil, nil): return firstIdentifier.compare(secondIdentifier, options: .numeric)
        }
    }
}
