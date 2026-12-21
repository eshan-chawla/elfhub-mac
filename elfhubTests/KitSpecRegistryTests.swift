//
//  KitSpecRegistryTests.swift
//  elfhubTests
//
//  The official registry in Kit Spec's format (KitRegistryIndexReading,
//  KitRegistryClient, KitOfficialInstaller, KitOfficialMerge): its index read
//  one entry at a time beside elfhub's own format, every kit only from inside
//  the registry, a kit refused when it disagrees with a field its entry
//  copies, Kit Spec kits added and updated as published while the user's
//  changes stay theirs, and an official kit moving from elfhub's own format
//  to Kit Spec's. The registry is a fake downloader; throwaway folders only,
//  and never the network.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct KitSpecRegistryTests {
    private static let registryLocation = KitRegistryLocation(baseURL: URL(string: "https://registry.example/elfhub-kits/main/")!)
    private static let removeInsteadOfTrashing: (URL) throws -> Void = { itemURL in try FileManager.default.removeItem(at: itemURL) }

    private struct Workspace {
        let library: KitLibrary
        let publisherLibrary: KitLibrary
        let stagingDirectory: URL
        let rootURL: URL
    }

    private static func makeWorkspace() -> Workspace {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kit-spec-registry-\(UUID().uuidString)", isDirectory: true)
        return Workspace(
            library: KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true)),
            publisherLibrary: KitLibrary(directory: rootURL.appendingPathComponent("Publisher", isDirectory: true)),
            stagingDirectory: rootURL.appendingPathComponent("Imports", isDirectory: true),
            rootURL: rootURL
        )
    }

    private static func client(downloader: FakeRegistryDownloader) -> KitRegistryClient {
        KitRegistryClient(location: registryLocation, downloader: downloader)
    }

    // MARK: Publishing, as the elfhub-kits repo's build does

    /// A command elfhub's own format had, written to Kit Spec.
    private static let countInvitationsCommandFiles: [String: String] = [
        "commands/count-invitations/command.json": #"""
        {
          "name": "Count invitations",
          "description": "Counts the pending connection invitations.",
          "kind": "page",
          "effects": ["read", "navigate"],
          "page": "https://www.linkedin.com/mynetwork/invitation-manager/"
        }
        """#,
        "commands/count-invitations/run.js": "return document.querySelectorAll('li').length;\n",
    ]

    /// Kit Spec's LinkedIn example at `version`, with any extra files.
    private static func specLinkedInFiles(version: String, extraFiles: [String: String] = [:]) -> [String: String] {
        var kitFiles = KitSpecFixtures.linkedInExampleFiles
        kitFiles["kit.json"] = kitFiles["kit.json"]!.replacingOccurrences(of: #""version": "1.0.0""#, with: #""version": "\#(version)""#)
        kitFiles.merge(extraFiles) { _, extraFile in extraFile }
        return kitFiles
    }

    private static func packageData(kitFiles: [String: String], into publisherLibrary: KitLibrary) throws -> Data {
        try? FileManager.default.removeItem(at: publisherLibrary.directory.appendingPathComponent("linkedin", isDirectory: true))
        try KitSpecFixtures.write(kitFiles, asKitSlug: "linkedin", into: publisherLibrary.directory)
        let kit = try #require(publisherLibrary.readKit(slug: "linkedin"))
        return try KitPackage.packageData(kit: kit, kitFiles: try publisherLibrary.filesForExport(kitSlug: "linkedin"), createdBy: "elfhub tests")
    }

    /// The entry the elfhub-kits build writes for a package (its
    /// index_entry): kit.json's fields copied beside its size and SHA-256.
    private static func specEntryObject(version: String, packageData: Data, commands: [String] = ["list-pending-invitations"]) -> [String: Any] {
        [
            "slug": "linkedin",
            "name": "LinkedIn",
            "description": "Reads LinkedIn for you, starting with the connection invitations waiting for you.",
            "version": version,
            "file": "packages/linkedin-\(version).kit",
            "size": packageData.count,
            "sha256": ElfImportValidator.sha256Hex(packageData),
            "kitSpec": "0.1",
            "publisher": ["name": "elfhub", "url": "https://github.com/eshan-chawla/elfhub-kits"],
            "sites": ["www.linkedin.com"],
            "apps": [Any](),
            "effects": ["read", "navigate"],
            "commands": commands,
            "categories": ["social", "jobs"],
        ]
    }

    private static func specIndexData(_ entryValues: [Any], formatVersion: Any = 1, format: String = "kit-registry") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "format": format, "formatVersion": formatVersion, "name": "elfhub kits",
            "homepage": "https://github.com/eshan-chawla/elfhub-kits", "kits": entryValues,
        ])
    }

    /// Publishes Kit Spec LinkedIn at `version` and serves it with its index.
    @discardableResult
    private static func publishSpecLinkedIn(
        version: String,
        extraFiles: [String: String] = [:],
        workspace: Workspace,
        downloader: FakeRegistryDownloader
    ) throws -> [String: Any] {
        let kitFiles = specLinkedInFiles(version: version, extraFiles: extraFiles)
        let publishedPackage = try packageData(kitFiles: kitFiles, into: workspace.publisherLibrary)
        let commandSlugs = KitRegistryIndexReading.commandSlugs(inKitFiles: kitFiles.mapValues { Data($0.utf8) }).sorted()
        let entryObject = specEntryObject(version: version, packageData: publishedPackage, commands: commandSlugs)
        downloader.serve(publishedPackage, at: registryLocation.baseURL.appendingPathComponent("packages/linkedin-\(version).kit"))
        downloader.serve(try specIndexData([entryObject]), at: registryLocation.indexURL)
        return entryObject
    }

    /// elfhub's own format: LinkedIn as 0.2.0's registry had it, with one
    /// page command and a README, published at kits/linkedin.kit.
    private static func publishFormatOneLinkedIn(version: String, workspace: Workspace, downloader: FakeRegistryDownloader) throws {
        let kitFolderURL = workspace.publisherLibrary.directory.appendingPathComponent("linkedin", isDirectory: true)
        try? FileManager.default.removeItem(at: kitFolderURL)
        let commandFolderURL = kitFolderURL.appendingPathComponent("commands/count-invitations", isDirectory: true)
        try FileManager.default.createDirectory(at: commandFolderURL, withIntermediateDirectories: true)
        try "---\nname: LinkedIn\ndescription: invitations and messages\nsites: linkedin.com\nversion: \(version)\n---\nBe gentle.\n".write(
            to: kitFolderURL.appendingPathComponent(Kit.fileName), atomically: true, encoding: .utf8
        )
        try "---\nname: count invitations\ndescription: counts pending invitations\nkind: page\npage: https://www.linkedin.com/mynetwork/invitation-manager/\n---\n".write(
            to: commandFolderURL.appendingPathComponent(KitCommand.fileName), atomically: true, encoding: .utf8
        )
        try "return document.querySelectorAll('li').length;\n".write(
            to: commandFolderURL.appendingPathComponent(KitCommand.pageScriptFileName), atomically: true, encoding: .utf8
        )
        try "notes\n".write(to: kitFolderURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let kit = try #require(workspace.publisherLibrary.readKit(slug: "linkedin"))
        let publishedPackage = try KitPackage.packageData(
            kit: kit, kitFiles: try workspace.publisherLibrary.filesForExport(kitSlug: "linkedin"), createdBy: "elfhub tests"
        )
        let registryEntry = KitRegistryEntry(
            slug: "linkedin", name: "LinkedIn", description: "invitations and messages", version: version, commands: ["count-invitations"],
            file: "kits/linkedin.kit", size: publishedPackage.count, sha256: ElfImportValidator.sha256Hex(publishedPackage)
        )
        downloader.serve(publishedPackage, at: try #require(registryLocation.packageURL(for: registryEntry)))
        downloader.serve(
            try JSONEncoder().encode(KitRegistryIndex(format: KitRegistryIndex.formatIdentifier, formatVersion: 1, kits: [registryEntry])),
            at: registryLocation.indexURL
        )
    }

    private static func updater(workspace: Workspace, downloader: FakeRegistryDownloader, userDefaults: UserDefaults) -> KitRegistryUpdater {
        KitRegistryUpdater(
            registryClient: client(downloader: downloader),
            library: workspace.library,
            userDefaults: userDefaults,
            installVerifiedPackage: { verifiedPackage in
                try KitOfficialInstaller.install(
                    verifiedPackage, library: workspace.library, stagingDirectory: workspace.stagingDirectory, trashItem: removeInsteadOfTrashing
                )
            }
        )
    }

    @discardableResult
    private static func addOrUpdateFromTheIndex(workspace: Workspace, downloader: FakeRegistryDownloader) async throws -> KitOfficialInstallResult {
        let registryClient = client(downloader: downloader)
        let registryEntry = try #require(try await registryClient.fetchIndex().first)
        return try KitOfficialInstaller.install(
            try await registryClient.downloadVerifiedPackage(for: registryEntry), library: workspace.library,
            stagingDirectory: workspace.stagingDirectory, trashItem: removeInsteadOfTrashing
        )
    }

    private static func filePaths(inKitSlug kitSlug: String, library: KitLibrary) throws -> [String] {
        try library.filesForOfficialMerge(ofKitSlug: kitSlug).keys.sorted()
    }

    // MARK: The index

    @Test func aKitSpecIndexIsReadWithEachKitAtItsPathInsideTheRegistry() throws {
        let packageBytes = Data("a kit".utf8)
        var shortPathEntry = Self.specEntryObject(version: "2.0", packageData: packageBytes)
        shortPathEntry["slug"] = "aardvark"
        shortPathEntry["name"] = "Aardvark"
        shortPathEntry["file"] = "kits/aardvark.kit"
        let registryEntries = try KitRegistryClient.entries(fromIndexData: try Self.specIndexData([
            Self.specEntryObject(version: "1.1.0", packageData: packageBytes), shortPathEntry,
        ]))
        #expect(registryEntries.map(\.slug) == ["aardvark", "linkedin"])
        let linkedInEntry = try #require(registryEntries.last)
        #expect(linkedInEntry.indexFormat == .kitSpec)
        #expect(linkedInEntry.description == "Reads LinkedIn for you, starting with the connection invitations waiting for you.")
        #expect(linkedInEntry.commands == ["list-pending-invitations"])
        #expect(linkedInEntry.copiedFields == KitRegistryCopiedFields(
            kitSpec: "0.1", description: linkedInEntry.description,
            publisher: ["name": "elfhub", "url": "https://github.com/eshan-chawla/elfhub-kits"],
            sites: ["www.linkedin.com"], apps: [], effects: ["read", "navigate"], commands: ["list-pending-invitations"], categories: ["social", "jobs"]
        ))
        // Relative to index.json, on the registry's own host and branch.
        #expect(Self.registryLocation.packageURL(for: linkedInEntry)?.absoluteString
            == "https://registry.example/elfhub-kits/main/packages/linkedin-1.1.0.kit")
        #expect(Self.registryLocation.packageURL(for: registryEntries[0])?.absoluteString
            == "https://registry.example/elfhub-kits/main/kits/aardvark.kit")
        // The same index.json address as before: Kit Spec's registry.md names it, and the elfhub-kits repo serves it there.
        #expect(KitRegistryLocation.official.indexURL.absoluteString == "https://raw.githubusercontent.com/eshan-chawla/elfhub-kits/main/index.json")

        // Never a path out of the registry, or another kit's file.
        for strayFile in ["../linkedin-1.1.0.kit", "packages/../linkedin-1.1.0.kit", "/packages/linkedin-1.1.0.kit", "packages/.hidden/linkedin.kit",
                          "packages//linkedin.kit", "packages/other-1.1.0.kit", "packages/linkedin-1.0.0.kit", "packages/linkedin%2F.kit",
                          "https://elsewhere.example/linkedin.kit", "a/b/c/d/linkedin.kit", "packages\\linkedin.kit"] {
            var strayEntry = linkedInEntry
            strayEntry.file = strayFile
            #expect(Self.registryLocation.packageURL(for: strayEntry) == nil, "\(strayFile)")
        }
    }

    @Test func oneBadEntryIsLeftOutAloneInEitherFormat() throws {
        let packageBytes = Data("a kit".utf8)
        func entry(_ slug: String, changing changes: [String: Any?] = [:]) -> [String: Any] {
            var entryObject = Self.specEntryObject(version: "1.0", packageData: packageBytes)
            entryObject["slug"] = slug
            entryObject["file"] = "packages/\(slug)-1.0.kit"
            for (key, value) in changes { entryObject[key] = value }
            return entryObject
        }
        let entryValues: [Any] = [
            entry("linkedin"),
            entry("nameless", changing: ["name": nil]),
            entry("prerelease", changing: ["version": "1.0.0-beta", "file": "packages/prerelease.kit"]),
            entry("text-size", changing: ["size": "12"]),
            entry("true-size", changing: ["size": true]),
            entry("upper-hash", changing: ["sha256": String(repeating: "A", count: 64)]),
            entry("both", changing: ["url": "https://registry.example/elfhub-kits/main/packages/both-1.0.kit"]),
            entry("elsewhere", changing: ["file": nil, "url": "https://elsewhere.example/elsewhere.kit"]),
            entry("climb", changing: ["file": "../climb-1.0.kit"]),
            entry("borrowed", changing: ["file": "packages/linkedin-1.0.kit"]),
            entry("teleport", changing: ["effects": ["read", "teleport"]]),
            entry("flat-publisher", changing: ["publisher": "elfhub"]),
            entry("one-site", changing: ["sites": "www.linkedin.com"]),
            entry("Bad-Name"),
            entry("chrome"),
            entry("aardvark", changing: ["name": "Aardvark", "description": nil, "commands": nil]),
            entry("linkedin", changing: ["name": "LinkedIn again"]),
            42,
        ]
        let reading = try KitRegistryIndexReading.readEntries(fromIndexData: try Self.specIndexData(entryValues))
        #expect(reading.leftOut.count == 14)
        #expect(reading.leftOut.allSatisfy { !$0.reason.isEmpty })
        #expect(reading.leftOut.first { $0.slug == "elsewhere" }?.reason.contains("url") == true)
        let usableEntries = try KitRegistryClient.entries(fromIndexData: try Self.specIndexData(entryValues))
        #expect(usableEntries.map(\.slug) == ["aardvark", "linkedin"])
        #expect(usableEntries[0].description == "" && usableEntries[0].commands.isEmpty)
        #expect(usableEntries[1].name == "LinkedIn")

        // elfhub's own format: an entry without a description or commands still reads, and one without a SHA-256
        // drops only itself (0.2.0 dropped the whole index).
        let legacyIndex: [String: Any] = [
            "format": KitRegistryIndex.formatIdentifier, "formatVersion": 1,
            "kits": [
                ["slug": "linkedin", "name": "LinkedIn", "version": "1.0", "file": "kits/linkedin.kit", "size": 5,
                 "sha256": ElfImportValidator.sha256Hex(packageBytes)],
                ["slug": "hashless", "name": "Hashless", "description": "", "version": "1.0", "commands": [String](),
                 "file": "kits/hashless.kit", "size": 5],
            ],
        ]
        let legacyEntries = try KitRegistryClient.entries(fromIndexData: try JSONSerialization.data(withJSONObject: legacyIndex))
        #expect(legacyEntries.map(\.slug) == ["linkedin"])
        #expect(legacyEntries[0].indexFormat == .elfhubFormat1 && legacyEntries[0].copiedFields == nil)
        #expect(legacyEntries[0].description == "" && legacyEntries[0].commands.isEmpty)
    }

    @Test func anIndexOfANewerFormatOrNeitherFormatIsRefused() throws {
        let entryObject = Self.specEntryObject(version: "1.0", packageData: Data("a kit".utf8))
        #expect(throws: KitRegistryProblem.madeByANewerElfhub) {
            try KitRegistryClient.entries(fromIndexData: try Self.specIndexData([entryObject], formatVersion: 2))
        }
        #expect(throws: KitRegistryProblem.notAnIndex) {
            try KitRegistryClient.entries(fromIndexData: try Self.specIndexData([entryObject], format: "kit-package"))
        }
        #expect(throws: KitRegistryProblem.notAnIndex) {
            try KitRegistryClient.entries(fromIndexData: try Self.specIndexData([entryObject], formatVersion: "1"))
        }
        #expect(throws: KitRegistryProblem.notAnIndex) {
            try KitRegistryClient.entries(fromIndexData: try JSONSerialization.data(withJSONObject: ["format": "kit-registry", "formatVersion": 1]))
        }
        #expect(throws: KitRegistryProblem.notAnIndex) { try KitRegistryClient.entries(fromIndexData: Data("[]".utf8)) }
    }

    // MARK: Checking a kit against its entry

    @Test func aKitSpecKitMustAgreeWithEveryFieldItsEntryCopies() throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        let publishedPackage = try Self.packageData(kitFiles: Self.specLinkedInFiles(version: "1.1.0"), into: workspace.publisherLibrary)
        let entryObject = Self.specEntryObject(version: "1.1.0", packageData: publishedPackage)
        func verify(_ entryObject: [String: Any]) throws -> KitVerifiedRegistryPackage {
            let registryEntry = try #require(try KitRegistryClient.entries(fromIndexData: try Self.specIndexData([entryObject])).first)
            return try KitRegistryClient.verifiedPackage(packageData: publishedPackage, registryEntry: registryEntry)
        }

        #expect(try verify(entryObject).registryEntry.version == "1.1.0")
        // An entry giving only what the schema requires has nothing to disagree with.
        let requiredOnly = entryObject.filter { ["slug", "name", "version", "file", "size", "sha256"].contains($0.key) }
        #expect(try verify(requiredOnly).registryEntry.commands.isEmpty)

        let disagreeingFields: [String: Any] = [
            "name": "LinkedIn Pro",
            "description": "Sends messages for you.",
            "kitSpec": "0.2",
            "publisher": ["name": "someone else"],
            "sites": ["www.linkedin.com", "evil.example"],
            "apps": [["platform": "macos", "id": "com.example.app"]],
            "effects": ["read", "navigate", "submit"],
            "commands": ["list-pending-invitations", "send-message"],
            "categories": ["social"],
        ]
        for (fieldName, disagreeingValue) in disagreeingFields {
            var disagreeingEntry = entryObject
            disagreeingEntry[fieldName] = disagreeingValue
            #expect(throws: KitRegistryProblem.packageDisagreesWithItsEntry, "\(fieldName)") { try verify(disagreeingEntry) }
        }
        // Sets compare as sets: the same sites, effects and categories in another order agree.
        var reorderedEntry = entryObject
        reorderedEntry["effects"] = ["navigate", "read"]
        reorderedEntry["categories"] = ["jobs", "social"]
        #expect(try verify(reorderedEntry).registryEntry.slug == "linkedin")
        // A version the package doesn't have.
        var otherVersionEntry = entryObject
        otherVersionEntry["version"] = "1.2.0"
        otherVersionEntry["file"] = "packages/linkedin-1.2.0.kit"
        #expect(throws: KitRegistryProblem.packageDoesNotMatchItsEntry) { try verify(otherVersionEntry) }

        // A Kit Spec entry for a kit in elfhub's own format: it has no kit.json to agree with.
        let formatOneFolderURL = workspace.publisherLibrary.directory.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: formatOneFolderURL, withIntermediateDirectories: true)
        try "---\nname: LinkedIn\nsites: www.linkedin.com\nversion: 1.1.0\n---\n".write(
            to: formatOneFolderURL.appendingPathComponent(Kit.fileName), atomically: true, encoding: .utf8
        )
        var formatOneKit = try #require(workspace.publisherLibrary.readKit(slug: "plain"))
        formatOneKit.slug = "linkedin"
        let formatOnePackage = try KitPackage.packageData(
            kit: formatOneKit, kitFiles: try workspace.publisherLibrary.filesForExport(kitSlug: "plain"), createdBy: "elfhub tests"
        )
        let formatOneEntry = try #require(try KitRegistryClient.entries(fromIndexData: try Self.specIndexData([
            Self.specEntryObject(version: "1.1.0", packageData: formatOnePackage),
        ])).first)
        #expect(throws: KitRegistryProblem.packageDisagreesWithItsEntry) {
            try KitRegistryClient.verifiedPackage(packageData: formatOnePackage, registryEntry: formatOneEntry)
        }
        #expect(KitRegistryProblem.packageDisagreesWithItsEntry.errorDescription
            == "That kit's files describe it differently than the registry lists, so it wasn't added. Try again later.")
    }

    /// registry.md: an entry's copied field must be kit.json's. A description listed for a kit.json without one is no copy.
    @Test func anEntryDescribingAKitWhoseKitJSONHasNoDescriptionIsRefused() throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        var kitFiles = Self.specLinkedInFiles(version: "1.1.0")
        let kitJSONText = try #require(kitFiles["kit.json"])
        var kitObject = try #require(try JSONSerialization.jsonObject(with: Data(kitJSONText.utf8)) as? [String: Any])
        kitObject["description"] = nil
        kitFiles["kit.json"] = String(decoding: try JSONSerialization.data(withJSONObject: kitObject, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self)
        let publishedPackage = try Self.packageData(kitFiles: kitFiles, into: workspace.publisherLibrary)
        let entryObject = Self.specEntryObject(version: "1.1.0", packageData: publishedPackage)
        #expect(entryObject["description"] != nil)
        let registryEntry = try #require(try KitRegistryClient.entries(fromIndexData: try Self.specIndexData([entryObject])).first)
        #expect(throws: KitRegistryProblem.packageDisagreesWithItsEntry) {
            try KitRegistryClient.verifiedPackage(packageData: publishedPackage, registryEntry: registryEntry)
        }
        // Without a description in the entry either, the two agree.
        var undescribedEntry = entryObject
        undescribedEntry["description"] = nil
        let undescribedRegistryEntry = try #require(try KitRegistryClient.entries(fromIndexData: try Self.specIndexData([undescribedEntry])).first)
        #expect(try KitRegistryClient.verifiedPackage(packageData: publishedPackage, registryEntry: undescribedRegistryEntry).registryEntry.version == "1.1.0")
    }

    // MARK: The registry tool's limits

    /// A package with its manifest listing every file, as a .kit is made.
    private static func packageData(withKitFiles kitFiles: [(path: String, data: Data)], allowingAnyCompressionRatio: Bool = false) throws -> Data {
        let entries = kitFiles.map { ElfPackageEntry(path: "kit/" + $0.path, size: $0.data.count, sha256: ElfImportValidator.sha256Hex($0.data)) }
        let manifestObject: [String: Any] = [
            "format": "kit-package", "formatVersion": 1,
            "kit": ["slug": "linkedin", "name": "LinkedIn", "description": "", "version": "1.1.0"],
            "entries": entries.map { ["path": $0.path, "size": $0.size, "sha256": $0.sha256] },
            "totals": ["entryCount": entries.count, "byteCount": kitFiles.reduce(0) { $0 + $1.data.count }],
        ]
        let manifestData = try JSONSerialization.data(withJSONObject: manifestObject)
        return try ElfArchive.zipData(
            files: [ElfArchiveFileToWrite(path: "manifest.json", data: manifestData)]
                + kitFiles.map { ElfArchiveFileToWrite(path: "kit/" + $0.path, data: $0.data) },
            allowingAnyCompressionRatio: allowingAnyCompressionRatio
        )
    }

    /// The checks a .kit gets on import live in code the registry tool compiles too, so `check` refuses what elfhub
    /// would: more than 1,000 files, over 20 MB in all or 5 MB a file, a hidden path part, a file squeezed past 100 to 1.
    @Test func theRegistryToolAndTheImportShareTheKitPackageLimits() throws {
        let kitJSON = (path: "kit.json", data: Data(#"{"kitSpec":"0.1"}"#.utf8))
        func manifestEntries(_ manifestData: Data) throws -> [ElfPackageEntry] {
            let manifestObject = try #require(try JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
            let entryObjects = try #require(manifestObject["entries"] as? [[String: Any]])
            return entryObjects.compactMap { entryObject in
                guard let path = entryObject["path"] as? String, let size = entryObject["size"] as? Int,
                      let sha256 = entryObject["sha256"] as? String else { return nil }
                return ElfPackageEntry(path: path, size: size, sha256: sha256)
            }
        }
        func refusal(_ packageData: Data) -> ElfImportRejection? {
            do {
                _ = try KitPackageLayout.validatedFiles(packageData: packageData, manifestEntries: manifestEntries)
                return nil
            } catch let rejection as ElfImportRejection {
                return rejection
            } catch {
                return .notAnElfFile
            }
        }
        #expect(refusal(try Self.packageData(withKitFiles: [kitJSON])) == nil)
        let tooManyFiles = [kitJSON] + (1...1_000).map { (path: "notes/\($0).md", data: Data("\($0)".utf8)) }
        #expect(refusal(try Self.packageData(withKitFiles: tooManyFiles)) == .tooManyEntries)
        #expect(refusal(try Self.packageData(withKitFiles: [kitJSON, (path: "commands/x/.hidden", data: Data("x".utf8))]))
                == .unexpectedEntry("kit/commands/x/.hidden"))
        let squeezed = (path: "notes.md", data: Data(repeating: UInt8(ascii: "a"), count: 1_000_000))
        #expect(refusal(try Self.packageData(withKitFiles: [kitJSON, squeezed], allowingAnyCompressionRatio: true)) == .tooLarge)
        let overFiveMegabytes = (path: "big.md", data: Data(count: 5 * 1024 * 1024 + 1))
        #expect(refusal(try Self.packageData(withKitFiles: [kitJSON, overFiveMegabytes], allowingAnyCompressionRatio: true)) == .tooLarge)
        // The import uses exactly these.
        #expect(KitPackage.limits.maximumEntryCount == 1_000)
        #expect(KitPackage.limits.maximumTotalBytes == KitPackageLayout.limits.maximumTotalBytes)
        #expect(KitPackage.maximumPackageBytes == KitPackageLayout.maximumPackageBytes)

        // And so does the registry tool: its build compiles them in, and its Kit Spec check reads packages through them.
        let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let buildScript = try String(contentsOf: repositoryRootURL.appendingPathComponent("scripts/kits/kit-registry.sh"), encoding: .utf8)
        for sharedFile in ["elfhub/KitPackageLayout.swift", "elfhub/ElfPackage.swift", "elfhub/ElfArchive.swift"] {
            #expect(buildScript.contains("$repository_root/\(sharedFile)"), "\(sharedFile)")
        }
        let toolSource = try String(contentsOf: repositoryRootURL.appendingPathComponent("scripts/kits/kit-registry.swift"), encoding: .utf8)
        #expect(toolSource.contains("KitPackageLayout.validatedFiles("))
    }

    // MARK: Adding and updating

    @Test func aKitSpecKitIsAddedAsOfficialExactlyAsPublished() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        let downloader = FakeRegistryDownloader()
        try Self.publishSpecLinkedIn(version: "1.1.0", workspace: workspace, downloader: downloader)

        let installResult = try await Self.addOrUpdateFromTheIndex(workspace: workspace, downloader: downloader)
        #expect(installResult == KitOfficialInstallResult(installedSlug: "linkedin", keptUserChanges: [], leftOutAsSimilar: []))
        let installedKit = try #require(workspace.library.readKit(slug: "linkedin"))
        #expect(installedKit.format == .kitSpec(version: "0.1"))
        #expect(installedKit.source == .official)
        #expect(installedKit.reasonElfsDontChangeIt?.contains("official registry") == true)
        #expect(installedKit.version == "1.1.0")
        #expect(installedKit.commands.map(\.slug) == ["list-pending-invitations"])
        // Its files as published: no KIT.md written beside them.
        #expect(try Self.filePaths(inKitSlug: "linkedin", library: workspace.library) == [
            "SKILL.md", "commands/list-pending-invitations/command.json", "commands/list-pending-invitations/run.js", "kit.json",
        ])
        let installedKitJSON = try String(contentsOf: workspace.library.directory.appendingPathComponent("linkedin/kit.json"), encoding: .utf8)
        #expect(installedKitJSON == Self.specLinkedInFiles(version: "1.1.0")["kit.json"])
        let officialRecord = try #require(workspace.library.readOfficialRecord(forKitSlug: "linkedin"))
        #expect(officialRecord.version == "1.1.0")
        #expect(workspace.library.trust(forKitSlug: "linkedin") == .fromOfficialRegistry(officialRecord))
        // Only the index and its own package, from inside the registry.
        #expect(downloader.addressesAskedFor.map(\.absoluteString) == [
            "https://registry.example/elfhub-kits/main/index.json",
            "https://registry.example/elfhub-kits/main/packages/linkedin-1.1.0.kit",
        ])
    }

    @Test func anUpdateOfAKitSpecKitKeepsWhatTheUserChanged() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        let downloader = FakeRegistryDownloader()
        try Self.publishSpecLinkedIn(version: "1.1.0", workspace: workspace, downloader: downloader)
        try await Self.addOrUpdateFromTheIndex(workspace: workspace, downloader: downloader)
        workspace.library.recordRun(of: try #require(KitCommandReference("linkedin/list-pending-invitations")), succeeded: true)
        let changedScriptURL = workspace.library.directory.appendingPathComponent("linkedin/commands/list-pending-invitations/run.js")
        try "return [];\n".write(to: changedScriptURL, atomically: true, encoding: .utf8)

        try Self.publishSpecLinkedIn(version: "1.2.0", extraFiles: Self.countInvitationsCommandFiles, workspace: workspace, downloader: downloader)
        let registryEntry = try #require(try await Self.client(downloader: downloader).fetchIndex().first)
        #expect(KitOfficialInstaller.status(of: registryEntry, library: workspace.library) == .updateAvailable(localSlug: "linkedin", addedVersion: "1.1.0"))
        let installResult = try await Self.addOrUpdateFromTheIndex(workspace: workspace, downloader: downloader)
        #expect(installResult.keptUserChanges == ["list-pending-invitations"])
        #expect(try String(contentsOf: changedScriptURL, encoding: .utf8) == "return [];\n")
        let updatedKit = try #require(workspace.library.readKit(slug: "linkedin"))
        #expect(updatedKit.version == "1.2.0")
        #expect(updatedKit.commands.map(\.slug) == ["count-invitations", "list-pending-invitations"])
        #expect(workspace.library.runStats(forKitSlug: "linkedin")["list-pending-invitations"]?.successfulRuns == 1)
        // With the user's code in it, it's checked like any kit before it runs.
        #expect(workspace.library.trust(forKitSlug: "linkedin") == .needsCheck)
        #expect(workspace.library.readKit(slug: "linkedin")?.source == .official)
    }

    @Test func anOfficialKitMovesToKitSpecOnlyWhenItsVersionGoesUp() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        let downloader = FakeRegistryDownloader()
        // Added by 0.2.0 from its registry: elfhub's own format, version 1.0.
        try Self.publishFormatOneLinkedIn(version: "1.0", workspace: workspace, downloader: downloader)
        try await Self.addOrUpdateFromTheIndex(workspace: workspace, downloader: downloader)
        #expect(workspace.library.readKit(slug: "linkedin")?.format == .elfhubFormat1)

        // The registry in Kit Spec's format, still at 1.0.0: the same version, so nothing changes.
        let sameVersionEntry = try Self.publishSpecLinkedIn(version: "1.0.0", workspace: workspace, downloader: downloader)
        let sameVersion = try #require(try await Self.client(downloader: downloader).fetchIndex().first)
        #expect(sameVersion.version == sameVersionEntry["version"] as? String)
        #expect(KitOfficialInstaller.status(of: sameVersion, library: workspace.library) == .added(localSlug: "linkedin"))

        // Published as 1.1.0: an update, after which nothing of the old format is left.
        try Self.publishSpecLinkedIn(version: "1.1.0", workspace: workspace, downloader: downloader)
        let newerVersion = try #require(try await Self.client(downloader: downloader).fetchIndex().first)
        #expect(KitOfficialInstaller.status(of: newerVersion, library: workspace.library) == .updateAvailable(localSlug: "linkedin", addedVersion: "1.0"))
        let installResult = try await Self.addOrUpdateFromTheIndex(workspace: workspace, downloader: downloader)
        #expect(installResult == KitOfficialInstallResult(installedSlug: "linkedin", keptUserChanges: [], leftOutAsSimilar: []))
        #expect(try Self.filePaths(inKitSlug: "linkedin", library: workspace.library) == [
            "SKILL.md", "commands/list-pending-invitations/command.json", "commands/list-pending-invitations/run.js", "kit.json",
        ])
        let updatedKit = try #require(workspace.library.readKit(slug: "linkedin"))
        #expect(updatedKit.format == .kitSpec(version: "0.1"))
        #expect(updatedKit.version == "1.1.0")
        guard case let .fromOfficialRegistry(officialRecord) = workspace.library.trust(forKitSlug: "linkedin") else {
            Issue.record("a kit updated to Kit Spec lost its official trust")
            return
        }
        #expect(officialRecord.version == "1.1.0")
    }

    @Test func aFormatChangeKeepsAndListsWhatTheUserChangedAndLoadsTheNewFilesFirst() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        let downloader = FakeRegistryDownloader()
        try Self.publishFormatOneLinkedIn(version: "1.0", workspace: workspace, downloader: downloader)
        try await Self.addOrUpdateFromTheIndex(workspace: workspace, downloader: downloader)
        let kitFolderURL = workspace.library.directory.appendingPathComponent("linkedin", isDirectory: true)
        let kitMarkdownURL = kitFolderURL.appendingPathComponent(Kit.fileName)
        let userKitMarkdown = try String(contentsOf: kitMarkdownURL, encoding: .utf8) + "My own notes.\n"
        try userKitMarkdown.write(to: kitMarkdownURL, atomically: true, encoding: .utf8)
        let userScriptURL = kitFolderURL.appendingPathComponent("commands/count-invitations/run.js")
        try "return 7;\n".write(to: userScriptURL, atomically: true, encoding: .utf8)

        try Self.publishSpecLinkedIn(version: "1.1.0", extraFiles: Self.countInvitationsCommandFiles, workspace: workspace, downloader: downloader)
        let installResult = try await Self.addOrUpdateFromTheIndex(workspace: workspace, downloader: downloader)
        // The changed command is kept; the changed KIT.md isn't, since kit.json describes the kit now and KIT.md would
        // never be read again. Never "kept" for a file that no longer takes effect.
        #expect(installResult.keptUserChanges == ["count-invitations"])
        #expect(installResult.changesNotCarriedOver == ["KIT.md"])
        #expect(KitRegistryUpdatePlanning.notes(about: installResult, kitName: "LinkedIn") == [
            "LinkedIn: kept your changes to count-invitations.",
            "LinkedIn: your changes to KIT.md don't carry into its new format; the earlier copy, with them, is in the Trash.",
        ])
        // Kept exactly as the user had them, and never mixed with the new version's files in one command folder;
        // what the user didn't change (README.md) is gone.
        #expect(try Self.filePaths(inKitSlug: "linkedin", library: workspace.library) == [
            "SKILL.md", "commands/count-invitations/COMMAND.md", "commands/count-invitations/run.js",
            "commands/list-pending-invitations/command.json", "commands/list-pending-invitations/run.js", "kit.json",
        ])
        #expect(try String(contentsOf: userScriptURL, encoding: .utf8) == "return 7;\n")
        // kit.json describes the kit; the user's command is their COMMAND.md one.
        let mixedKit = try #require(workspace.library.readKit(slug: "linkedin"))
        #expect(mixedKit.format == .kitSpec(version: "0.1"))
        #expect(mixedKit.version == "1.1.0")
        #expect(mixedKit.commands.map(\.slug) == ["count-invitations", "list-pending-invitations"])
        #expect(mixedKit.commands.first { $0.slug == "count-invitations" }?.format == .elfhubFormat1)
        #expect(mixedKit.commands.first { $0.slug == "list-pending-invitations" }?.format == .kitSpec(version: "0.1"))
        #expect(workspace.library.trust(forKitSlug: "linkedin") == .needsCheck)
        #expect(mixedKit.source == .official)
    }

    /// An official kit moving to Kit Spec whose KIT.md the user changed: the daily update leaves it exactly as it is,
    /// still official, and says why; Update in Browse is the user's own choice, which leaves KIT.md out so the kit is
    /// as published and stays trusted.
    @Test func aFormatChangeTheUsersKITmdWouldntCarryIntoWaitsForTheUser() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        let downloader = FakeRegistryDownloader()
        try Self.publishFormatOneLinkedIn(version: "1.0", workspace: workspace, downloader: downloader)
        try await Self.addOrUpdateFromTheIndex(workspace: workspace, downloader: downloader)
        let kitFolderURL = workspace.library.directory.appendingPathComponent("linkedin", isDirectory: true)
        let kitMarkdownURL = kitFolderURL.appendingPathComponent(Kit.fileName)
        let userKitMarkdown = try String(contentsOf: kitMarkdownURL, encoding: .utf8) + "My own notes.\n"
        try userKitMarkdown.write(to: kitMarkdownURL, atomically: true, encoding: .utf8)
        let filesBefore = try workspace.library.filesForOfficialMerge(ofKitSlug: "linkedin")

        try Self.publishSpecLinkedIn(version: "1.1.0", extraFiles: Self.countInvitationsCommandFiles, workspace: workspace, downloader: downloader)
        let registryClient = Self.client(downloader: downloader)
        let registryEntry = try #require(try await registryClient.fetchIndex().first)
        // Decided by the package as downloaded (a kit.json in it), never by the index.
        let verifiedPackage = try await registryClient.downloadVerifiedPackage(for: registryEntry)
        #expect(KitOfficialInstaller.changesThatWontCarryOver(to: verifiedPackage, library: workspace.library) == ["KIT.md"])
        #expect(KitOfficialInstaller.status(of: registryEntry, library: workspace.library) == .updateAvailable(localSlug: "linkedin", addedVersion: "1.0"))

        // The daily check: nothing changes, and it says why, once for this version.
        let suiteName = "kit-spec-registry-\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let updater = Self.updater(workspace: workspace, downloader: downloader, userDefaults: userDefaults)
        let report = await updater.check()
        #expect(report.updatedKitNames.isEmpty)
        #expect(report.notes == ["LinkedIn: version 1.1.0 is in a new format your changes to KIT.md won't carry into, so it waits for you to update it."])
        #expect(try workspace.library.filesForOfficialMerge(ofKitSlug: "linkedin") == filesBefore)
        #expect(workspace.library.readOfficialRecord(forKitSlug: "linkedin")?.version == "1.0")
        #expect(workspace.library.readKit(slug: "linkedin")?.source == .official)
        // The next day's check says nothing more about the same version, and doesn't download it again.
        let packageDownloadsBefore = downloader.addressesAskedFor.filter { $0.pathExtension == "kit" }.count
        let nextReport = await updater.check()
        #expect(nextReport.notes.isEmpty)
        #expect(nextReport.updatedKitNames.isEmpty)
        #expect(downloader.addressesAskedFor.filter { $0.pathExtension == "kit" }.count == packageDownloadsBefore)
        // Browse shows the update with what it means.
        #expect(KitOfficialInstaller.changesThatMayNotCarryOver(to: registryEntry, heldBackVersion: "1.1.0", library: workspace.library) == ["KIT.md"])
        // Worked out for the whole list at once, by registry slug (Settings does it off the main thread when the list
        // loads or the kits change, never while drawing a row).
        #expect(KitOfficialInstaller.changesThatMayNotCarryOver(
            to: [registryEntry], heldBackUpdateVersions: KitRegistryUpdateSettings.heldBackUpdateVersions(userDefaults: userDefaults), library: workspace.library
        ) == ["linkedin": ["KIT.md"]])
        #expect(OfficialKitsText.changesNotCarriedOverNote(["KIT.md"]) == "Your changes to KIT.md won't carry into this version's new format.")
        // A newer version that is held back too is said once more.
        try Self.publishSpecLinkedIn(version: "1.2.0", extraFiles: Self.countInvitationsCommandFiles, workspace: workspace, downloader: downloader)
        let newerReport = await updater.check()
        #expect(newerReport.notes == ["LinkedIn: version 1.2.0 is in a new format your changes to KIT.md won't carry into, so it waits for you to update it."])

        // Update, pressed by the user: KIT.md goes, so the kit is exactly as published and trusted.
        let installResult = try await Self.addOrUpdateFromTheIndex(workspace: workspace, downloader: downloader)
        #expect(installResult.keptUserChanges.isEmpty)
        #expect(installResult.changesNotCarriedOver == ["KIT.md"])
        #expect(try Self.filePaths(inKitSlug: "linkedin", library: workspace.library) == [
            "SKILL.md", "commands/count-invitations/command.json", "commands/count-invitations/run.js",
            "commands/list-pending-invitations/command.json", "commands/list-pending-invitations/run.js", "kit.json",
        ])
        guard case .fromOfficialRegistry = workspace.library.trust(forKitSlug: "linkedin") else {
            Issue.record("a kit updated to Kit Spec without the user's KIT.md lost its official trust")
            return
        }
        #expect(KitOfficialInstaller.changesThatWontCarryOver(to: verifiedPackage, library: workspace.library).isEmpty)
    }

    /// An index in elfhub's own format can list a package that is Kit Spec inside (a kit.json): the package decides, so
    /// the user's changed KIT.md still holds the update back rather than going to the Trash.
    @Test func aKitSpecPackageListedInAFormatOneIndexIsHeldBackToo() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        let downloader = FakeRegistryDownloader()
        try Self.publishFormatOneLinkedIn(version: "1.0", workspace: workspace, downloader: downloader)
        try await Self.addOrUpdateFromTheIndex(workspace: workspace, downloader: downloader)
        let kitMarkdownURL = workspace.library.directory.appendingPathComponent("linkedin/\(Kit.fileName)")
        try (try String(contentsOf: kitMarkdownURL, encoding: .utf8) + "My own notes.\n").write(to: kitMarkdownURL, atomically: true, encoding: .utf8)
        let filesBefore = try workspace.library.filesForOfficialMerge(ofKitSlug: "linkedin")

        let kitFiles = Self.specLinkedInFiles(version: "1.1.0")
        let publishedPackage = try Self.packageData(kitFiles: kitFiles, into: workspace.publisherLibrary)
        let registryEntry = KitRegistryEntry(
            slug: "linkedin", name: "LinkedIn", description: "invitations and messages", version: "1.1.0", commands: ["list-pending-invitations"],
            file: "kits/linkedin.kit", size: publishedPackage.count, sha256: ElfImportValidator.sha256Hex(publishedPackage)
        )
        downloader.serve(publishedPackage, at: try #require(Self.registryLocation.packageURL(for: registryEntry)))
        downloader.serve(
            try JSONEncoder().encode(KitRegistryIndex(format: KitRegistryIndex.formatIdentifier, formatVersion: 1, kits: [registryEntry])),
            at: Self.registryLocation.indexURL
        )
        let listedEntry = try #require(try await Self.client(downloader: downloader).fetchIndex().first)
        #expect(listedEntry.indexFormat == .elfhubFormat1)

        let suiteName = "kit-spec-registry-\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let report = await Self.updater(workspace: workspace, downloader: downloader, userDefaults: userDefaults).check()
        #expect(report.updatedKitNames.isEmpty, "\(report)")
        #expect(report.notes == ["LinkedIn: version 1.1.0 is in a new format your changes to KIT.md won't carry into, so it waits for you to update it."])
        #expect(try workspace.library.filesForOfficialMerge(ofKitSlug: "linkedin") == filesBefore)
    }

    @Test func theMergeComparesKitSpecCommandNamesAndNeverLeavesAKitWithoutItsKitJSON() {
        func data(_ text: String) -> Data { Data(text.utf8) }
        func sha256s(_ files: [String: Data]) -> [String: String] { files.mapValues(ElfImportValidator.sha256Hex) }
        let firstVersion: [String: Data] = [
            "kit.json": data(#"{"kitSpec": "0.1", "name": "LinkedIn", "version": "1.1.0"}"#),
            "SKILL.md": data("---\nname: linkedin\n---\n"),
        ]
        var localFiles = firstVersion
        localFiles["kit.json"] = nil
        localFiles["commands/my-invites/COMMAND.md"] = data("---\nname: my invites\nkind: page\n---\n")
        var secondVersion = firstVersion
        secondVersion["kit.json"] = data(#"{"kitSpec": "0.1", "name": "LinkedIn", "version": "1.2.0"}"#)
        secondVersion["commands/list-mine/command.json"] = data(#"{"name": "My invites", "kind": "page"}"#)
        secondVersion["commands/list-mine/run.js"] = data("return 1;")

        let mergePlan = KitOfficialMerge.plan(registryFiles: secondVersion, localFiles: localFiles, addedFileSHA256s: sha256s(firstVersion))
        // A command.json's name counts like a COMMAND.md's: "My invites" is like the user's "my invites".
        #expect(mergePlan.leftOutAsSimilar == ["list-mine"])
        #expect(mergePlan.files["commands/list-mine/command.json"] == nil)
        // The user deleted kit.json: the new version's goes back, since without it there's no kit.
        #expect(mergePlan.files["kit.json"] == secondVersion["kit.json"])
        #expect(!mergePlan.keptUserChanges.contains("kit.json"))
        #expect(mergePlan.files["KIT.md"] == nil)
        #expect(KitOfficialMerge.comparableNames(ofCommandPart: "commands/list-mine", files: secondVersion) == ["list mine", "my invites"])
    }

    @Test func kitSpecsEffectsAreTheOnesElfhubKnows() {
        #expect(KitRegistryIndexReading.knownEffects == Set(KitEffect.allCases.map(\.rawValue)))
    }
}
