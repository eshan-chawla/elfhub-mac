//
//  KitRegistry.swift
//  elfhub
//
//  elfhub's official kits. They live in a GitHub repo of their own
//  (eshan-chawla/elfhub-kits), which holds:
//
//    index.json         KitRegistryIndex: every kit with its version, size,
//                       SHA-256 and signature
//    kits/<slug>.kit    one .kit per kit (KitPackage), as elfhub exports it
//
//  elfhub's maintainer reviews every kit and then signs it with an Ed25519
//  key (scripts/kits/kit-registry.swift). The key's public half is built in
//  here. A signature covers the kit's name, its version and the SHA-256 of
//  its .kit's bytes, so nobody who can change the repo can slip in a kit, or
//  swap one kit's files for another's. The index itself isn't signed: what
//  it says only lists kits, and every .kit is checked against its signature
//  before anything is written.
//
//  elfhub asks GitHub for the index and the .kit files only when the user
//  presses Browse, Add or Update in Settings › Kits. A signed kit is added
//  without the check other kits get (KitAudit), as an official kit that
//  Elfs leave as signed. It keeps that trust while its files stay as they
//  were added (KitOfficialRecord). A .kit opened from a file is never
//  official, whatever its KIT.md says (KitImporter).
//

import CryptoKit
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
    /// The maintainer's Ed25519 signature of KitRegistrySignature.signedMessage, in base64.
    var signature: String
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
    case notSetUp
    case unreachable(String)
    case notAnIndex
    case madeByANewerElfhub
    case tooLarge
    case packageChanged
    case signatureDoesNotMatch
    case packageDoesNotMatchItsEntry
    case unreadablePackage(String)

    var errorDescription: String? {
        switch self {
        case .notSetUp:
            return "This build of elfhub has no key for the official registry, so it can't add kits from it."
        case let .unreachable(reason):
            return "Couldn't reach the official registry on GitHub: \(reason)"
        case .notAnIndex:
            return "The official registry's list isn't one elfhub can read."
        case .madeByANewerElfhub:
            return "The official registry needs a newer elfhub. Update elfhub to add kits from it."
        case .tooLarge:
            return "That kit is larger than elfhub accepts."
        case .packageChanged:
            return "That kit's file isn't the one the registry lists. It may have been changed, so it wasn't added."
        case .signatureDoesNotMatch:
            return "That kit isn't signed by elfhub's maintainer, so it wasn't added."
        case .packageDoesNotMatchItsEntry:
            return "That kit's file names a different kit or version than the registry lists, so it wasn't added."
        case let .unreadablePackage(reason):
            return "That kit couldn't be read: \(reason)"
        }
    }
}

// MARK: - Signatures

nonisolated enum KitRegistrySignature {
    /// The public half of the maintainer's signing key, in base64 (32 raw
    /// bytes). Made once with `swift scripts/kits/kit-registry.swift
    /// make-key`, which keeps the private half in the maintainer's login
    /// keychain. While it's empty, no kit can be added from the registry.
    static let officialPublicKeyBase64 = ""

    /// What the maintainer signs for one kit. The first line keeps a kit
    /// signature from ever being mistaken for any other signed text.
    static func signedMessage(slug: String, version: String, packageSHA256: String) -> Data {
        Data("elfhub-kit-signature-v1\n\(slug)\n\(version)\n\(packageSHA256.lowercased())".utf8)
    }

    static func publicKey(fromBase64 publicKeyBase64: String) -> Curve25519.Signing.PublicKey? {
        guard let publicKeyData = Data(base64Encoded: publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: publicKeyData)
    }

    static func isSignatureValid(
        _ signatureBase64: String,
        slug: String,
        version: String,
        packageSHA256: String,
        publicKey: Curve25519.Signing.PublicKey
    ) -> Bool {
        guard let signatureData = Data(base64Encoded: signatureBase64.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return publicKey.isValidSignature(
            signatureData,
            for: signedMessage(slug: slug, version: version, packageSHA256: packageSHA256)
        )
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
        guard fileURL.scheme == "https" else { throw KitRegistryProblem.unreachable("it isn't an HTTPS address.") }
        var request = URLRequest(url: fileURL)
        request.httpMethod = "GET"
        let (responseBytes, response) = try await Self.session.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw KitRegistryProblem.unreachable("GitHub didn't answer.")
        }
        guard httpResponse.statusCode == 200 else {
            throw KitRegistryProblem.unreachable("GitHub answered \(httpResponse.statusCode).")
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
    let publicKeyBase64: String
    let downloader: any KitRegistryDownloading

    init(
        location: KitRegistryLocation = .official,
        publicKeyBase64: String = KitRegistrySignature.officialPublicKeyBase64,
        downloader: any KitRegistryDownloading = LiveKitRegistryDownloader()
    ) {
        self.location = location
        self.publicKeyBase64 = publicKeyBase64
        self.downloader = downloader
    }

    /// False while this build has no key: nothing can be added, so the
    /// registry isn't asked anything.
    var isSetUp: Bool {
        KitRegistrySignature.publicKey(fromBase64: publicKeyBase64) != nil
    }

    static func expectedFile(forSlug kitSlug: String) -> String {
        "kits/" + KitPackage.fileName(forKitSlug: kitSlug)
    }

    /// The registry's kits, read from GitHub.
    func fetchIndex() async throws -> [KitRegistryEntry] {
        guard isSetUp else { throw KitRegistryProblem.notSetUp }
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
    /// so is a second entry with the same slug.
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
                && slugsSeen.insert(registryEntry.slug).inserted
        }
        return usableEntries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Downloads an entry's .kit and checks it before anything is written:
    /// its size, its SHA-256, the maintainer's signature, every check a
    /// .kit file gets, and that it names the same kit and version.
    func downloadVerifiedPackage(for registryEntry: KitRegistryEntry) async throws -> KitVerifiedRegistryPackage {
        guard let publicKey = KitRegistrySignature.publicKey(fromBase64: publicKeyBase64) else { throw KitRegistryProblem.notSetUp }
        guard let packageURL = location.packageURL(for: registryEntry) else { throw KitRegistryProblem.packageDoesNotMatchItsEntry }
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
            try Self.verifiedPackage(packageData: packageData, registryEntry: registryEntry, publicKey: publicKey)
        }.value
    }

    static func verifiedPackage(
        packageData: Data,
        registryEntry: KitRegistryEntry,
        publicKey: Curve25519.Signing.PublicKey
    ) throws -> KitVerifiedRegistryPackage {
        guard packageData.count <= KitPackage.maximumPackageBytes else { throw KitRegistryProblem.tooLarge }
        let packageSHA256 = ElfImportValidator.sha256Hex(packageData)
        guard packageSHA256 == registryEntry.sha256.lowercased() else { throw KitRegistryProblem.packageChanged }
        guard KitRegistrySignature.isSignatureValid(
            registryEntry.signature,
            slug: registryEntry.slug,
            version: registryEntry.version,
            packageSHA256: packageSHA256,
            publicKey: publicKey
        ) else { throw KitRegistryProblem.signatureDoesNotMatch }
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

/// A .kit from the registry whose bytes matched their entry and signature.
nonisolated struct KitVerifiedRegistryPackage: Sendable {
    let registryEntry: KitRegistryEntry
    let packageSHA256: String
    let validatedPackage: KitValidatedPackage
}

// MARK: - Official kits on this Mac

/// What a kit added from the registry keeps about it (.official.json,
/// outside its fingerprint, never exported): which registry kit it is,
/// and the fingerprint of its files as they were added. While its files
/// still have that fingerprint, its commands run without a check.
nonisolated struct KitOfficialRecord: Codable, Equatable, Sendable {
    static let fileName = ".official.json"

    var registrySlug: String
    var version: String
    var packageSHA256: String
    /// KitContents.fingerprint of the files as they were added.
    var fingerprint: String
    var addedDate: Date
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
    /// run counts stay). It goes in under its registry name unless a kit
    /// that isn't this one already has it ("linkedin-2"). Its KIT.md says
    /// official, and its record keeps the fingerprint of the files as
    /// added. Returns the slug it was added as.
    @discardableResult
    static func install(
        _ verifiedPackage: KitVerifiedRegistryPackage,
        library: KitLibrary,
        stagingDirectory: URL = ElfImporter.defaultImportsDirectory,
        currentDate: Date = Date()
    ) throws -> String {
        let registryEntry = verifiedPackage.registryEntry
        let kitFiles = verifiedPackage.validatedPackage.kitFiles
        guard let kitMarkdownData = kitFiles.first(where: { $0.path == Kit.fileName })?.data,
              let packagedKitMarkdown = String(data: kitMarkdownData, encoding: .utf8) else {
            throw KitRegistryProblem.unreadablePackage(KitImportProblem.noKitDescription.localizedDescription)
        }
        let existingSlug = library.slugOfOfficialKit(registrySlug: registryEntry.slug)
        let installSlug = existingSlug ?? library.uniqueSlug(startingFrom: registryEntry.slug)
        var kit = Kit.parse(slug: installSlug, kitMarkdown: packagedKitMarkdown, commands: [])
        kit.source = .official
        try library.installOfficialKit(
            files: kitFiles,
            kitMarkdown: kit.markdown,
            asSlug: installSlug,
            replacingExistingKit: existingSlug != nil,
            stagingDirectory: stagingDirectory
        )
        let installedContents = try library.contents(ofKitSlug: installSlug)
        try library.writeOfficialRecord(KitOfficialRecord(
            registrySlug: registryEntry.slug,
            version: registryEntry.version,
            packageSHA256: verifiedPackage.packageSHA256,
            fingerprint: installedContents.fingerprint,
            // Saved to the second, like .audit.json's dates.
            addedDate: Date(timeIntervalSince1970: currentDate.timeIntervalSince1970.rounded(.down))
        ), forKitSlug: installSlug)
        return installSlug
    }
}
