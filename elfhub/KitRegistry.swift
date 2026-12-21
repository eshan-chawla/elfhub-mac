//
//  KitRegistry.swift
//  elfhub
//
//  elfhub's official kits. They live in a GitHub repo of their own
//  (eshan-chawla/elfhub-kits), which holds:
//
//    index.json         every kit with its version, size and SHA-256, in
//                       Kit Spec's registry format (`kit-registry`) or
//                       elfhub's own older one (`com.elfhub.kit-registry`):
//                       KitRegistryIndexReading reads both
//    packages/…         one .kit per kit version (Kit Spec), or
//    kits/<slug>.kit    one .kit per kit (elfhub's own format)
//
//  elfhub's maintainer reviews every kit before it goes in the repo, whose
//  own build writes the index (scripts/kits/kit-registry.sh check runs
//  elfhub's checks over it). Being in that
//  repo, read over HTTPS from GitHub, is what makes a kit official: there's
//  no signature, so whoever can change the repo decides what every elfhub
//  adds (the maintainer chose this; architecture-decisions.md). A .kit is
//  still checked against its entry's size and SHA-256, against every field
//  a Kit Spec entry copies from it, and every check a .kit file gets before
//  anything is written.
//
//  elfhub reads the registry once a day while "Keep official kits up to
//  date" is on (KitRegistryUpdater, on by default), and when the user
//  presses Update now, Browse, Add or Update in Settings › Kits. An official
//  kit is added without the check other kits get (KitAudit), and Elfs leave
//  it as published. It keeps that trust while its files stay as they were
//  added (KitOfficialRecord). An update never undoes what the user changed:
//  their commands and files stay, and only new commands not like theirs
//  are added (KitOfficialMerge), in either kit format. A .kit opened from a
//  file is never official, whatever its files say (KitImporter).
//

import Foundation

/// Why the registry couldn't be read, or a kit couldn't be added from it,
/// in words for the user.
nonisolated enum KitRegistryProblem: LocalizedError, Equatable {
    case unreachable(String)
    /// An address that isn't HTTPS: nothing is fetched from it, now or later.
    case notAnHTTPSAddress
    case notAnIndex
    case madeByANewerElfhub
    case tooLarge
    case packageChanged
    case packageDoesNotMatchItsEntry
    /// A Kit Spec kit whose kit.json (or command folders) say something
    /// other than the fields its entry copies from them.
    case packageDisagreesWithItsEntry
    case namesABuiltInKit
    case unreadablePackage(String)
    /// The entry's file can't be found from it at all (no valid path).
    case entryHasNoKitAddress

    var errorDescription: String? {
        switch self {
        case let .unreachable(reason):
            return String(
                localized: "Couldn't reach the official registry on GitHub: \(reason) Try again later.",
                comment: "Settings › Kits: the official registry couldn't be reached; the reason."
            )
        case .notAnHTTPSAddress:
            return String(
                localized: "Couldn't reach the official registry on GitHub: it isn't an HTTPS address.",
                comment: "Settings › Kits: the official registry's address isn't HTTPS."
            )
        case .notAnIndex:
            return String(
                localized: "The official registry's list isn't one elfhub can read. Try again later.",
                comment: "Settings › Kits: the official registry's list couldn't be read."
            )
        case .madeByANewerElfhub:
            return String(
                localized: "The official registry needs a newer elfhub. Update elfhub to add kits from it.",
                comment: "Settings › Kits: the official registry needs a newer app version."
            )
        case .tooLarge:
            return String(localized: "That kit is larger than elfhub accepts.", comment: "Settings › Kits: an official kit is too large.")
        case .packageChanged:
            return String(
                localized: "That kit's file isn't the one the registry lists. It may have been changed, so it wasn't added. Try again later.",
                comment: "Settings › Kits: an official kit's file doesn't match its registry entry."
            )
        case .packageDoesNotMatchItsEntry:
            return String(
                localized: "That kit's file names a different kit or version than the registry lists, so it wasn't added. Try again later.",
                comment: "Settings › Kits: an official kit's file names another kit or version."
            )
        case .packageDisagreesWithItsEntry:
            return String(
                localized: "That kit's files describe it differently than the registry lists, so it wasn't added. Try again later.",
                comment: "Settings › Kits: an official kit's kit.json disagrees with what the registry lists about it."
            )
        case .namesABuiltInKit:
            return String(
                localized: "That kit has the name of a kit that comes with elfhub, which changes only with elfhub's own updates, so it wasn't added.",
                comment: "Settings › Kits: an official kit is named like a built-in kit."
            )
        case let .unreadablePackage(reason):
            return String(
                localized: "That kit couldn't be read: \(reason)",
                comment: "Settings › Kits: an official kit couldn't be read; the reason."
            )
        case .entryHasNoKitAddress:
            return String(
                localized: "That kit's entry in the registry doesn't point at a kit file, so it wasn't added.",
                comment: "Settings › Kits: an official kit's registry entry has no file address."
            )
        }
    }
}

// MARK: - Where it lives

nonisolated struct KitRegistryLocation: Equatable, Sendable {
    /// The folder the index and the kits are read from: the repo's main
    /// branch, as plain files.
    let baseURL: URL

    static let official = KitRegistryLocation(
        baseURL: URL(string: "https://raw.githubusercontent.com/eshan-chawla/elfhub-kits/main/")!
    )

    /// The registry's page on GitHub, for people.
    static let repositoryPageURL = URL(string: "https://github.com/eshan-chawla/elfhub-kits")!

    /// GitHub's page for adding a file to the registry's submissions
    /// folder. Someone who can't write to the repo gets a fork and a pull
    /// request from it. Opened in the user's browser; elfhub sends nothing.
    static let submissionPageURL = URL(string: "https://github.com/eshan-chawla/elfhub-kits/upload/main/submissions")!

    /// The registry's list, in either format (Kit Spec's registry.md names
    /// it index.json, at the registry's top).
    var indexURL: URL {
        baseURL.appendingPathComponent("index.json", isDirectory: false)
    }

    /// The .kit of an entry, or nil when its file isn't its own kit inside
    /// the registry (KitRegistryIndexReading.isPackageFile): elfhub's own
    /// format's "kits/<slug>.kit", or a Kit Spec entry's path relative to
    /// index.json, named after its kit. So an index can never point elfhub
    /// anywhere else.
    func packageURL(for registryEntry: KitRegistryEntry) -> URL? {
        guard KitCommandReference.isSlug(registryEntry.slug),
              KitRegistryIndexReading.isPackageFile(
                  registryEntry.file, ofKitSlug: registryEntry.slug, version: registryEntry.version, indexFormat: registryEntry.indexFormat
              ) else { return nil }
        var packageURL = baseURL
        let pathParts = registryEntry.file.split(separator: "/").map(String.init)
        for (partIndex, pathPart) in pathParts.enumerated() {
            packageURL.appendPathComponent(pathPart, isDirectory: partIndex < pathParts.count - 1)
        }
        // Checked parts only append inside the registry; this says so again.
        guard packageURL.absoluteString.hasPrefix(baseURL.absoluteString) else { return nil }
        return packageURL
    }
}

// MARK: - Downloading

/// Reads one file from the registry. The live one goes to GitHub; tests
/// use a fake.
protocol KitRegistryDownloading: Sendable {
    func download(_ fileURL: URL, maximumBytes: Int) async throws -> Data
}

/// Plain HTTPS GETs with no cookies, no cache and no stored credentials,
/// stopped as soon as a file is larger than allowed.
nonisolated struct LiveKitRegistryDownloader: KitRegistryDownloading {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()

    func download(_ fileURL: URL, maximumBytes: Int) async throws -> Data {
        guard fileURL.scheme == "https" else { throw KitRegistryProblem.notAnHTTPSAddress }
        var request = URLRequest(url: fileURL)
        request.httpMethod = "GET"
        let (responseBytes, response) = try await Self.session.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw KitRegistryProblem.unreachable(String(
                localized: "GitHub didn't answer.",
                comment: "Settings › Kits: reason the official registry couldn't be reached."
            ))
        }
        guard httpResponse.statusCode == 200 else {
            throw KitRegistryProblem.unreachable(String(
                localized: "GitHub answered \(httpResponse.statusCode).",
                comment: "Settings › Kits: reason the registry couldn't be reached; the HTTP status code."
            ))
        }
        guard httpResponse.expectedContentLength <= Int64(maximumBytes) else { throw KitRegistryProblem.tooLarge }
        var downloadedData = Data()
        downloadedData.reserveCapacity(Int(max(0, min(httpResponse.expectedContentLength, Int64(maximumBytes)))))
        for try await downloadedByte in responseBytes {
            downloadedData.append(downloadedByte)
            if downloadedData.count > maximumBytes { throw KitRegistryProblem.tooLarge }
        }
        return downloadedData
    }
}

// MARK: - The client

nonisolated struct KitRegistryClient: Sendable {
    /// The list is small; a larger one isn't read.
    static let maximumIndexBytes = 1024 * 1024

    let location: KitRegistryLocation
    let downloader: any KitRegistryDownloading

    init(
        location: KitRegistryLocation = .official,
        downloader: any KitRegistryDownloading = LiveKitRegistryDownloader()
    ) {
        self.location = location
        self.downloader = downloader
    }

    static func expectedFile(forSlug kitSlug: String) -> String {
        "kits/" + KitPackage.fileName(forKitSlug: kitSlug)
    }

    /// The registry's kits, read from GitHub.
    func fetchIndex() async throws -> [KitRegistryEntry] {
        let indexData: Data
        do {
            indexData = try await downloader.download(location.indexURL, maximumBytes: Self.maximumIndexBytes)
        } catch let registryProblem as KitRegistryProblem {
            throw registryProblem
        } catch {
            throw KitRegistryProblem.unreachable(error.localizedDescription)
        }
        return try Self.entries(fromIndexData: indexData)
    }

    /// The index's kits that elfhub could add, sorted by name, from an index
    /// in either format (KitRegistryIndexReading, which already leaves out
    /// one entry at a time whatever isn't complete or doesn't point at its
    /// own kit inside the registry). Also left out: a name that isn't a
    /// slug, a size over the .kit limit, a SHA-256 that isn't one, no
    /// version, a second entry with the same slug, and one named like a kit
    /// that comes with elfhub ("chrome"): those are part of the app, set
    /// once and changed only by elfhub's own updates, never the registry.
    static func entries(fromIndexData indexData: Data) throws -> [KitRegistryEntry] {
        let listedEntries: [KitRegistryEntry]
        do {
            listedEntries = try KitRegistryIndexReading.readEntries(fromIndexData: indexData).entries
        } catch KitRegistryIndexReadingFailure.newerFormatVersion {
            throw KitRegistryProblem.madeByANewerElfhub
        } catch {
            throw KitRegistryProblem.notAnIndex
        }
        var slugsSeen: Set<String> = []
        let usableEntries = listedEntries.filter { registryEntry in
            KitCommandReference.isSlug(registryEntry.slug)
                && registryEntry.size > 0 && registryEntry.size <= KitPackage.maximumPackageBytes
                && isSHA256Hex(registryEntry.sha256)
                && !registryEntry.version.trimmingCharacters(in: .whitespaces).isEmpty
                && !BuiltInKits.all.contains { $0.slug == registryEntry.slug }
                && slugsSeen.insert(registryEntry.slug).inserted
        }
        return usableEntries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Downloads an entry's .kit and checks it before anything is written:
    /// its size, its SHA-256, every check a .kit file gets, that it names
    /// the same kit and version, and, for a Kit Spec entry, that it is a
    /// Kit Spec kit agreeing with every field the entry copies from it.
    func downloadVerifiedPackage(for registryEntry: KitRegistryEntry) async throws -> KitVerifiedRegistryPackage {
        guard let packageURL = location.packageURL(for: registryEntry) else { throw KitRegistryProblem.entryHasNoKitAddress }
        let packageData: Data
        do {
            packageData = try await downloader.download(packageURL, maximumBytes: KitPackage.maximumPackageBytes)
        } catch let registryProblem as KitRegistryProblem {
            throw registryProblem
        } catch {
            throw KitRegistryProblem.unreachable(error.localizedDescription)
        }
        // Reading the zip is pure work on the bytes: off the main thread.
        return try await Task.detached(priority: .userInitiated) {
            try Self.verifiedPackage(packageData: packageData, registryEntry: registryEntry)
        }.value
    }

    static func verifiedPackage(packageData: Data, registryEntry: KitRegistryEntry) throws -> KitVerifiedRegistryPackage {
        guard packageData.count <= KitPackage.maximumPackageBytes else { throw KitRegistryProblem.tooLarge }
        // The file the index lists, whole: not one cut short or changed
        // since the index was written.
        let packageSHA256 = ElfImportValidator.sha256Hex(packageData)
        guard packageData.count == registryEntry.size, packageSHA256 == registryEntry.sha256.lowercased() else {
            throw KitRegistryProblem.packageChanged
        }
        let validatedPackage: KitValidatedPackage
        do {
            validatedPackage = try KitPackage.validate(packageData: packageData)
        } catch {
            throw KitRegistryProblem.unreadablePackage(error.localizedDescription)
        }
        guard validatedPackage.manifest.kit.slug == registryEntry.slug,
              validatedPackage.manifest.kit.version == registryEntry.version else {
            throw KitRegistryProblem.packageDoesNotMatchItsEntry
        }
        if registryEntry.indexFormat == .kitSpec {
            var kitFilesByPath: [String: Data] = [:]
            for kitFile in validatedPackage.kitFiles { kitFilesByPath[kitFile.path] = kitFile.data }
            guard KitRegistryIndexReading.fieldsThePackageDisagreesWith(entry: registryEntry, kitFiles: kitFilesByPath).isEmpty else {
                throw KitRegistryProblem.packageDisagreesWithItsEntry
            }
        }
        return KitVerifiedRegistryPackage(registryEntry: registryEntry, packageSHA256: packageSHA256, validatedPackage: validatedPackage)
    }

    private static func isSHA256Hex(_ candidate: String) -> Bool {
        candidate.count == 64 && candidate.lowercased().allSatisfy { $0.isHexDigit && $0.isASCII }
    }
}

/// A .kit from the registry whose bytes matched its entry.
nonisolated struct KitVerifiedRegistryPackage: Sendable {
    let registryEntry: KitRegistryEntry
    let packageSHA256: String
    let validatedPackage: KitValidatedPackage

    /// A Kit Spec kit inside (a kit.json), whatever format the index that listed it is in.
    var isKitSpecPackage: Bool {
        validatedPackage.kitFiles.contains { $0.path == KitSpecFormat.kitFileName }
    }
}

// MARK: - Official kits on this Mac

/// What a kit added from the registry keeps about it (.official.json,
/// outside its fingerprint, never exported): which registry kit it is,
/// and its files as they were added. While its files still have that
/// fingerprint, its commands run without a check.
nonisolated struct KitOfficialRecord: Codable, Equatable, Sendable {
    static let fileName = ".official.json"

    var registrySlug: String
    var version: String
    var packageSHA256: String
    /// KitContents.fingerprint of the registry's files as they were added
    /// (with the user's kept changes, the kit's files don't match it, so it
    /// gets the check other kits get).
    var fingerprint: String
    /// SHA-256 of each of the registry's files as added, by path inside the
    /// kit: what tells the next update which parts the user changed
    /// (KitOfficialMerge).
    var addedFileSHA256s: [String: String]
    var addedDate: Date
}

/// What adding or updating an official kit did.
nonisolated struct KitOfficialInstallResult: Equatable, Sendable {
    let installedSlug: String
    /// Parts the user had changed, kept as they had them ("count-invitations").
    let keptUserChanges: [String]
    /// The registry's new commands left out because the user has one like it.
    let leftOutAsSimilar: [String]
    /// What the user changed that the new version's format doesn't read,
    /// left out ("KIT.md"); the earlier folder, with it, went to the Trash.
    var changesNotCarriedOver: [String] = []
}

/// How a registry kit stands on this Mac.
nonisolated enum KitRegistryEntryStatus: Equatable, Sendable {
    case notAdded
    case added(localSlug: String)
    case updateAvailable(localSlug: String, addedVersion: String)
}

nonisolated enum KitOfficialInstaller {
    static func status(of registryEntry: KitRegistryEntry, library: KitLibrary) -> KitRegistryEntryStatus {
        guard let localSlug = library.slugOfOfficialKit(registrySlug: registryEntry.slug),
              let officialRecord = library.readOfficialRecord(forKitSlug: localSlug) else { return .notAdded }
        if KitVersionOrder.isVersion(registryEntry.version, newerThan: officialRecord.version) {
            return .updateAvailable(localSlug: localSlug, addedVersion: officialRecord.version)
        }
        return .added(localSlug: localSlug)
    }

    /// What the user changed that an update to this package would leave
    /// out because the new version's format doesn't read it: a format-1
    /// kit's KIT.md the user changed, when the package is Kit Spec inside (a
    /// kit.json, which describes the kit instead) — decided by the package
    /// as downloaded, never by the index's format. The daily update leaves
    /// such a kit for the user.
    static func changesThatWontCarryOver(to verifiedPackage: KitVerifiedRegistryPackage, library: KitLibrary) -> [String] {
        guard verifiedPackage.isKitSpecPackage else { return [] }
        return changedKitMarkdownOfFormatOneKit(registrySlug: verifiedPackage.registryEntry.slug, library: library)
    }

    /// For Browse, before anything is downloaded: what may not carry over
    /// into this entry — when its index is Kit Spec's, or the daily check
    /// held this version back after reading its package.
    static func changesThatMayNotCarryOver(to registryEntry: KitRegistryEntry, heldBackVersion: String?, library: KitLibrary) -> [String] {
        guard registryEntry.indexFormat == .kitSpec || heldBackVersion == registryEntry.version else { return [] }
        return changedKitMarkdownOfFormatOneKit(registrySlug: registryEntry.slug, library: library)
    }

    /// `changesThatMayNotCarryOver` for every entry with any, by registry
    /// slug: what Browse's rows show, worked out once per list or change.
    static func changesThatMayNotCarryOver(
        to registryEntries: [KitRegistryEntry],
        heldBackUpdateVersions: [String: String],
        library: KitLibrary
    ) -> [String: [String]] {
        var changesByRegistrySlug: [String: [String]] = [:]
        for registryEntry in registryEntries {
            let changes = changesThatMayNotCarryOver(
                to: registryEntry, heldBackVersion: heldBackUpdateVersions[registryEntry.slug], library: library
            )
            if !changes.isEmpty { changesByRegistrySlug[registryEntry.slug] = changes }
        }
        return changesByRegistrySlug
    }

    /// A format-1 official kit's KIT.md the user changed since it was added ([] when unchanged, or not format 1).
    static func changedKitMarkdownOfFormatOneKit(registrySlug: String, library: KitLibrary) -> [String] {
        guard let localSlug = library.slugOfOfficialKit(registrySlug: registrySlug),
              let officialRecord = library.readOfficialRecord(forKitSlug: localSlug),
              let localFiles = try? library.filesForOfficialMerge(ofKitSlug: localSlug),
              localFiles[KitSpecFormat.kitFileName] == nil,
              let localKitMarkdown = localFiles[Kit.fileName] else { return [] }
        let kitMarkdownIsAsAdded = officialRecord.addedFileSHA256s[Kit.fileName] == ElfImportValidator.sha256Hex(localKitMarkdown)
        return kitMarkdownIsAsAdded ? [] : [Kit.fileName]
    }

    /// Adds a verified registry kit, or updates the one added before (its
    /// run counts stay), keeping every part the user changed or added
    /// (KitOfficialMerge). Adding it again takes it off the kits the user
    /// removed, so the daily update keeps it current again. It goes in under
    /// its registry name unless a kit that isn't this one already has it
    /// ("linkedin-2"). A format-1 kit's KIT.md says official; a Kit Spec
    /// kit's files go in as published. Its record keeps the registry's files
    /// as added. An update's earlier folder goes to
    /// `trashItem` (tests pass one that removes it, never the Trash).
    @discardableResult
    static func install(
        _ verifiedPackage: KitVerifiedRegistryPackage,
        library: KitLibrary,
        stagingDirectory: URL = ElfImporter.defaultImportsDirectory,
        currentDate: Date = Date(),
        trashItem: (URL) throws -> Void
    ) throws -> KitOfficialInstallResult {
        let registryEntry = verifiedPackage.registryEntry
        // A kit that comes with elfhub changes only with elfhub's own
        // updates (fetchIndex leaves such entries out already).
        guard !BuiltInKits.all.contains(where: { $0.slug == registryEntry.slug }) else {
            throw KitRegistryProblem.namesABuiltInKit
        }
        let kitFiles = verifiedPackage.validatedPackage.kitFiles
        let existingSlug = library.slugOfOfficialKit(registrySlug: registryEntry.slug)
        let installSlug = existingSlug ?? library.uniqueSlug(startingFrom: registryEntry.slug)
        // The new version's files as they'd be installed on their own.
        var registryFiles: [String: Data] = [:]
        let isKitSpecPackage = verifiedPackage.isKitSpecPackage
        if isKitSpecPackage {
            // A Kit Spec kit goes in exactly as published: its source is
            // elfhub's record (.official.json), never a line in its files.
            guard let kitJSONData = kitFiles.first(where: { $0.path == KitSpecFormat.kitFileName })?.data,
                  KitSpecFormat.kit(slug: installSlug, kitJSONData: kitJSONData, skillMarkdown: nil, commands: []) != nil else {
                throw KitRegistryProblem.unreadablePackage(KitImportProblem.noKitDescription.localizedDescription)
            }
            for kitFile in kitFiles { registryFiles[kitFile.path] = kitFile.data }
        } else {
            guard let kitMarkdownData = kitFiles.first(where: { $0.path == Kit.fileName })?.data,
                  let packagedKitMarkdown = String(data: kitMarkdownData, encoding: .utf8) else {
                throw KitRegistryProblem.unreadablePackage(KitImportProblem.noKitDescription.localizedDescription)
            }
            var kit = Kit.parse(slug: installSlug, kitMarkdown: packagedKitMarkdown, commands: [])
            kit.source = .official
            // Its KIT.md marked official, as 0.2.0 wrote it.
            for kitFile in kitFiles where kitFile.path != Kit.fileName { registryFiles[kitFile.path] = kitFile.data }
            registryFiles[Kit.fileName] = Data(kit.markdown.utf8)
        }
        let earlierRecord = existingSlug.flatMap { library.readOfficialRecord(forKitSlug: $0) }
        // Part by part, so an update that changes the kit's format (KIT.md and
        // COMMAND.md on this Mac, kit.json and command.json in the registry)
        // removes every old-format part the user never changed and keeps,
        // and lists, the ones they did; kit.json and command.json win over
        // what is kept beside them (KitLibrary.readKit).
        let mergePlan = KitOfficialMerge.plan(
            registryFiles: registryFiles,
            localFiles: try existingSlug.map { try library.filesForOfficialMerge(ofKitSlug: $0) } ?? [:],
            addedFileSHA256s: earlierRecord?.addedFileSHA256s ?? [:]
        )
        var mergedKitMarkdown: String?
        if isKitSpecPackage {
            guard mergePlan.files[KitSpecFormat.kitFileName] != nil else {
                throw KitRegistryProblem.unreadablePackage(KitImportProblem.noKitDescription.localizedDescription)
            }
        } else {
            guard let mergedKitMarkdownData = mergePlan.files[Kit.fileName],
                  let mergedKitMarkdownText = String(data: mergedKitMarkdownData, encoding: .utf8) else {
                throw KitRegistryProblem.unreadablePackage(KitImportProblem.noKitDescription.localizedDescription)
            }
            mergedKitMarkdown = mergedKitMarkdownText
        }
        try library.installOfficialKit(
            files: mergePlan.files.map { (path: $0.key, data: $0.value) },
            kitMarkdown: mergedKitMarkdown,
            officialRecord: KitOfficialRecord(
                registrySlug: registryEntry.slug,
                version: registryEntry.version,
                packageSHA256: verifiedPackage.packageSHA256,
                fingerprint: KitLibrary.fingerprint(ofFileSHA256s: mergePlan.addedFileSHA256s),
                addedFileSHA256s: mergePlan.addedFileSHA256s,
                // Saved to the second, like .audit.json's dates.
                addedDate: Date(timeIntervalSince1970: currentDate.timeIntervalSince1970.rounded(.down))
            ),
            asSlug: installSlug,
            replacingExistingKit: existingSlug != nil,
            stagingDirectory: stagingDirectory,
            trashItem: trashItem
        )
        try? library.setOfficialKit(registryEntry.slug, removedByUser: false)
        return KitOfficialInstallResult(
            installedSlug: installSlug,
            keptUserChanges: mergePlan.keptUserChanges,
            leftOutAsSimilar: mergePlan.leftOutAsSimilar,
            changesNotCarriedOver: mergePlan.changesNotCarriedOver
        )
    }
}
