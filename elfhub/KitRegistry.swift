//
//  KitRegistry.swift
//  elfhub
//
//  elfhub's official kits. They live in a GitHub repo of their own
//  (eshan-chawla/elfhub-kits), which holds:
//
//    index.json         KitRegistryIndex: every kit with its version, size
//                       and SHA-256
//    kits/<slug>.kit    one .kit per kit (KitPackage), as elfhub exports it
//
//  elfhub's maintainer reviews every kit before it goes in the repo and
//  writes the index with scripts/kits/kit-registry.sh. Being in that
//  repo, read over HTTPS from GitHub, is what makes a kit official: there's
//  no signature, so whoever can change the repo decides what every elfhub
//  adds (the maintainer chose this; architecture-decisions.md). A .kit is
//  still checked against its entry's size and SHA-256 and every check a
//  .kit file gets before anything is written.
//
//  elfhub reads the registry once a day while "Keep official kits up to
//  date" is on (KitRegistryUpdater, on by default), and when the user
//  presses Update now, Browse, Add or Update in Settings › Kits. An official
//  kit is added without the check other kits get (KitAudit), and Elfs leave
//  it as published. It keeps that trust while its files stay as they were
//  added (KitOfficialRecord). An update never undoes what the user changed:
//  their commands and files stay, and only new commands not like theirs
//  are added (KitOfficialMerge). A .kit opened from a file is never
//  official, whatever its KIT.md says (KitImporter).
//

import Foundation

/// One kit in the registry's index.json.
nonisolated struct KitRegistryEntry: Codable, Equatable, Sendable {
    var slug: String
    var name: String
    var description: String
    var version: String
    /// Its commands' slugs, to show before it's added.
    var commands: [String]
    /// Where its .kit is in the repo. It can only be "kits/<slug>.kit".
    var file: String
    var size: Int
    var sha256: String
}

nonisolated struct KitRegistryIndex: Codable, Equatable, Sendable {
    static let formatIdentifier = "com.elfhub.kit-registry"
    static let currentFormatVersion = 1

    var format: String
    var formatVersion: Int
    var kits: [KitRegistryEntry]
}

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

    var indexURL: URL {
        baseURL.appendingPathComponent("index.json", isDirectory: false)
    }

    /// The .kit of an entry, or nil when its file isn't "kits/<slug>.kit".
    /// So an index can never point elfhub anywhere else.
    func packageURL(for registryEntry: KitRegistryEntry) -> URL? {
        guard KitCommandReference.isSlug(registryEntry.slug),
              registryEntry.file == KitRegistryClient.expectedFile(forSlug: registryEntry.slug) else { return nil }
        return baseURL
            .appendingPathComponent("kits", isDirectory: true)
            .appendingPathComponent(KitPackage.fileName(forKitSlug: registryEntry.slug), isDirectory: false)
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

    /// The index's kits that elfhub could add, sorted by name. An entry with
    /// a name that isn't a slug, a file other than "kits/<slug>.kit", a
    /// size over the .kit limit or a SHA-256 that isn't one is left out, and
    /// so is a second entry with the same slug. So is one named like a kit
    /// that comes with elfhub ("chrome"): those are part of the app, set
    /// once and changed only by elfhub's own updates, never the registry.
    static func entries(fromIndexData indexData: Data) throws -> [KitRegistryEntry] {
        guard let registryIndex = try? JSONDecoder().decode(KitRegistryIndex.self, from: indexData),
              registryIndex.format == KitRegistryIndex.formatIdentifier else {
            throw KitRegistryProblem.notAnIndex
        }
        guard registryIndex.formatVersion <= KitRegistryIndex.currentFormatVersion else {
            throw KitRegistryProblem.madeByANewerElfhub
        }
        var slugsSeen: Set<String> = []
        let usableEntries = registryIndex.kits.filter { registryEntry in
            KitCommandReference.isSlug(registryEntry.slug)
                && registryEntry.file == expectedFile(forSlug: registryEntry.slug)
                && registryEntry.size > 0 && registryEntry.size <= KitPackage.maximumPackageBytes
                && isSHA256Hex(registryEntry.sha256)
                && !registryEntry.version.trimmingCharacters(in: .whitespaces).isEmpty
                && !BuiltInKits.all.contains { $0.slug == registryEntry.slug }
                && slugsSeen.insert(registryEntry.slug).inserted
        }
        return usableEntries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Downloads an entry's .kit and checks it before anything is written:
    /// its size, its SHA-256, every check a .kit file gets, and that it
    /// names the same kit and version.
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
}

/// How a registry kit stands on this Mac.
nonisolated enum KitRegistryEntryStatus: Equatable, Sendable {
    case notAdded
    case added(localSlug: String)
    case updateAvailable(localSlug: String, addedVersion: String)
}

nonisolated enum KitVersionOrder {
    /// "1.10" is newer than "1.9", and "2" than "1.9.3". Parts that aren't
    /// numbers are compared as text.
    static func isVersion(_ candidateVersion: String, newerThan currentVersion: String) -> Bool {
        let candidateParts = candidateVersion.trimmingCharacters(in: .whitespaces).split(separator: ".").map(String.init)
        let currentParts = currentVersion.trimmingCharacters(in: .whitespaces).split(separator: ".").map(String.init)
        for partIndex in 0..<max(candidateParts.count, currentParts.count) {
            let candidatePart = partIndex < candidateParts.count ? candidateParts[partIndex] : "0"
            let currentPart = partIndex < currentParts.count ? currentParts[partIndex] : "0"
            if candidatePart == currentPart { continue }
            if let candidateNumber = Int(candidatePart), let currentNumber = Int(currentPart) {
                return candidateNumber > currentNumber
            }
            return candidatePart.compare(currentPart, options: .numeric) == .orderedDescending
        }
        return false
    }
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

    /// Adds a verified registry kit, or updates the one added before (its
    /// run counts stay), keeping every part the user changed or added
    /// (KitOfficialMerge). Adding it again takes it off the kits the user
    /// removed, so the daily update keeps it current again. It goes in under
    /// its registry name unless a kit that isn't this one already has it
    /// ("linkedin-2"). Its KIT.md says official, and its record keeps the
    /// registry's files as added. An update's earlier folder goes to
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
        guard let kitMarkdownData = kitFiles.first(where: { $0.path == Kit.fileName })?.data,
              let packagedKitMarkdown = String(data: kitMarkdownData, encoding: .utf8) else {
            throw KitRegistryProblem.unreadablePackage(KitImportProblem.noKitDescription.localizedDescription)
        }
        let existingSlug = library.slugOfOfficialKit(registrySlug: registryEntry.slug)
        let installSlug = existingSlug ?? library.uniqueSlug(startingFrom: registryEntry.slug)
        var kit = Kit.parse(slug: installSlug, kitMarkdown: packagedKitMarkdown, commands: [])
        kit.source = .official
        // The new version's files as they'd be installed on their own: its
        // KIT.md marked official.
        var registryFiles: [String: Data] = [:]
        for kitFile in kitFiles where kitFile.path != Kit.fileName { registryFiles[kitFile.path] = kitFile.data }
        registryFiles[Kit.fileName] = Data(kit.markdown.utf8)
        let earlierRecord = existingSlug.flatMap { library.readOfficialRecord(forKitSlug: $0) }
        let mergePlan = KitOfficialMerge.plan(
            registryFiles: registryFiles,
            localFiles: try existingSlug.map { try library.filesForOfficialMerge(ofKitSlug: $0) } ?? [:],
            addedFileSHA256s: earlierRecord?.addedFileSHA256s ?? [:]
        )
        guard let mergedKitMarkdownData = mergePlan.files[Kit.fileName],
              let mergedKitMarkdown = String(data: mergedKitMarkdownData, encoding: .utf8) else {
            throw KitRegistryProblem.unreadablePackage(KitImportProblem.noKitDescription.localizedDescription)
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
            leftOutAsSimilar: mergePlan.leftOutAsSimilar
        )
    }
}
