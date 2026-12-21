//
//  KitRegistryTests.swift
//  elfhubTests
//
//  elfhub's official kit registry (KitRegistry): reading the index,
//  refusing a .kit whose bytes or contents don't match its entry, adding
//  and updating official kits (KitOfficialInstaller), the trust they keep
//  only while their files are as added, and the daily update
//  (KitRegistryUpdater): what it adds and updates, what it leaves alone,
//  once a day and only with its switch on. The registry is a fake
//  downloader; throwaway folders and UserDefaults suites only, and never
//  the network.
//

import Foundation
import Testing
@testable import elfhub

/// Serves fixed files by address and remembers every address asked for.
final class FakeRegistryDownloader: KitRegistryDownloading, @unchecked Sendable {
    private let lock = NSLock()
    private var filesByAddress: [URL: Data]
    private var requestedAddresses: [URL] = []

    init(filesByAddress: [URL: Data] = [:]) {
        self.filesByAddress = filesByAddress
    }

    var addressesAskedFor: [URL] {
        lock.withLock { requestedAddresses }
    }

    func serve(_ fileData: Data, at fileURL: URL) {
        lock.withLock { filesByAddress[fileURL] = fileData }
    }

    func download(_ fileURL: URL, maximumBytes: Int) async throws -> Data {
        try lock.withLock {
            requestedAddresses.append(fileURL)
            guard let fileData = filesByAddress[fileURL] else { throw KitRegistryProblem.unreachable("GitHub answered 404.") }
            guard fileData.count <= maximumBytes else { throw KitRegistryProblem.tooLarge }
            return fileData
        }
    }
}

@MainActor
struct KitRegistryTests {
    private static let registryLocation = KitRegistryLocation(baseURL: URL(string: "https://registry.example/elfhub-kits/main/")!)
    /// An update's earlier folder is removed, never put in the user's Trash.
    private static let removeInsteadOfTrashing: (URL) throws -> Void = { itemURL in try FileManager.default.removeItem(at: itemURL) }

    private struct Workspace {
        let library: KitLibrary
        /// Where the "maintainer" makes the kits it publishes.
        let publisherLibrary: KitLibrary
        let stagingDirectory: URL
        let rootURL: URL
    }

    private static func makeWorkspace() -> Workspace {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kit-registry-\(UUID().uuidString)", isDirectory: true)
        return Workspace(
            library: KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true)),
            publisherLibrary: KitLibrary(directory: rootURL.appendingPathComponent("Publisher", isDirectory: true)),
            stagingDirectory: rootURL.appendingPathComponent("Imports", isDirectory: true),
            rootURL: rootURL
        )
    }

    /// A LinkedIn kit at `version` in `library`, with one page command and
    /// a README whose text is `readmeText`.
    private static func writeLinkedInKit(
        version: String,
        readmeText: String = "notes\n",
        source: String = "made-by-elf",
        extraCommandNamesBySlug: [String: String] = [:],
        into library: KitLibrary
    ) throws {
        let kitFolderURL = library.directory.appendingPathComponent("linkedin", isDirectory: true)
        try? FileManager.default.removeItem(at: kitFolderURL)
        let commandFolderURL = kitFolderURL.appendingPathComponent("commands/count-invitations", isDirectory: true)
        try FileManager.default.createDirectory(at: commandFolderURL, withIntermediateDirectories: true)
        try "---\nname: LinkedIn\ndescription: invitations and messages\nsites: linkedin.com\nversion: \(version)\nsource: \(source)\n---\nBe gentle.\n".write(
            to: kitFolderURL.appendingPathComponent(Kit.fileName), atomically: true, encoding: .utf8
        )
        try "---\nname: count invitations\ndescription: counts pending invitations\nkind: page\npage: https://www.linkedin.com/mynetwork/invitation-manager/\n---\n".write(
            to: commandFolderURL.appendingPathComponent(KitCommand.fileName), atomically: true, encoding: .utf8
        )
        try "return document.querySelectorAll('li').length;\n".write(
            to: commandFolderURL.appendingPathComponent(KitCommand.pageScriptFileName), atomically: true, encoding: .utf8
        )
        try readmeText.write(to: kitFolderURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        for (extraCommandSlug, extraCommandName) in extraCommandNamesBySlug {
            try writeCommand(slug: extraCommandSlug, name: extraCommandName, inKitFolder: kitFolderURL)
        }
    }

    private static func writeCommand(slug commandSlug: String, name commandName: String, inKitFolder kitFolderURL: URL) throws {
        let commandFolderURL = kitFolderURL.appendingPathComponent("commands/\(commandSlug)", isDirectory: true)
        try FileManager.default.createDirectory(at: commandFolderURL, withIntermediateDirectories: true)
        try commandMarkdown(name: commandName).write(to: commandFolderURL.appendingPathComponent(KitCommand.fileName), atomically: true, encoding: .utf8)
        try "return '\(commandSlug)';\n".write(to: commandFolderURL.appendingPathComponent(KitCommand.pageScriptFileName), atomically: true, encoding: .utf8)
    }

    private static func commandMarkdown(name commandName: String) -> String {
        "---\nname: \(commandName)\ndescription: \(commandName) on LinkedIn\nkind: page\npage: https://www.linkedin.com/mynetwork/\n---\n"
    }

    private static func packageData(kitSlug: String, from library: KitLibrary) throws -> Data {
        let kit = try #require(library.readKit(slug: kitSlug))
        return try KitPackage.packageData(kit: kit, kitFiles: try library.filesForExport(kitSlug: kitSlug), createdBy: "elfhub tests")
    }

    /// The index entry the maintainer's tool would write for the package.
    private static func registryEntry(
        slug: String = "linkedin",
        version: String,
        packageData: Data
    ) -> KitRegistryEntry {
        KitRegistryEntry(
            slug: slug,
            name: "LinkedIn",
            description: "invitations and messages",
            version: version,
            commands: ["count-invitations"],
            file: "kits/\(slug).kit",
            size: packageData.count,
            sha256: ElfImportValidator.sha256Hex(packageData)
        )
    }

    private static func indexData(_ registryEntries: [KitRegistryEntry], formatVersion: Int = 1, format: String = KitRegistryIndex.formatIdentifier) throws -> Data {
        try JSONEncoder().encode(KitRegistryIndex(format: format, formatVersion: formatVersion, kits: registryEntries))
    }

    private static func client(downloader: FakeRegistryDownloader) -> KitRegistryClient {
        KitRegistryClient(location: registryLocation, downloader: downloader)
    }

    /// Publishes the publisher's LinkedIn kit at `version` and serves it with
    /// its index.
    @discardableResult
    private static func publishLinkedIn(
        version: String,
        readmeText: String = "notes\n",
        extraCommandNamesBySlug: [String: String] = [:],
        workspace: Workspace,
        downloader: FakeRegistryDownloader
    ) throws -> KitRegistryEntry {
        try writeLinkedInKit(version: version, readmeText: readmeText, extraCommandNamesBySlug: extraCommandNamesBySlug, into: workspace.publisherLibrary)
        let publishedPackage = try packageData(kitSlug: "linkedin", from: workspace.publisherLibrary)
        let registryEntry = registryEntry(version: version, packageData: publishedPackage)
        downloader.serve(publishedPackage, at: try #require(registryLocation.packageURL(for: registryEntry)))
        downloader.serve(try indexData([registryEntry]), at: registryLocation.indexURL)
        return registryEntry
    }

    // MARK: The index

    @Test func aProblemThatMayPassSaysToTryAgainLater() {
        #expect(KitRegistryProblem.unreachable("GitHub didn't answer.").errorDescription
            == "Couldn't reach the official registry on GitHub: GitHub didn't answer. Try again later.")
        #expect(KitRegistryProblem.packageChanged.errorDescription
            == "That kit's file isn't the one the registry lists. It may have been changed, so it wasn't added. Try again later.")
        #expect(KitRegistryProblem.packageDoesNotMatchItsEntry.errorDescription
            == "That kit's file names a different kit or version than the registry lists, so it wasn't added. Try again later.")
        // Nothing later would change these, so they only say what happened.
        #expect(KitRegistryProblem.tooLarge.errorDescription == "That kit is larger than elfhub accepts.")
        #expect(KitRegistryProblem.notAnHTTPSAddress.errorDescription
            == "Couldn't reach the official registry on GitHub: it isn't an HTTPS address.")
        #expect(KitRegistryProblem.entryHasNoKitAddress.errorDescription
            == "That kit's entry in the registry doesn't point at a kit file, so it wasn't added.")
    }

    @Test func theIndexKeepsOnlyKitsElfhubCouldAdd() throws {
        let packageBytes = Data("a kit".utf8)
        let goodEntry = Self.registryEntry(version: "1.0", packageData: packageBytes)
        var aardvarkEntry = goodEntry
        aardvarkEntry.slug = "aardvark"
        aardvarkEntry.name = "Aardvark"
        aardvarkEntry.file = "kits/aardvark.kit"
        var elsewhereEntry = goodEntry
        elsewhereEntry.slug = "elsewhere"
        elsewhereEntry.file = "../elsewhere.kit"
        var anotherKitsFileEntry = goodEntry
        anotherKitsFileEntry.slug = "borrowed"
        anotherKitsFileEntry.file = "kits/linkedin.kit"
        var badNameEntry = goodEntry
        badNameEntry.slug = "Bad Name"
        badNameEntry.file = "kits/Bad Name.kit"
        var badHashEntry = goodEntry
        badHashEntry.slug = "bad-hash"
        badHashEntry.file = "kits/bad-hash.kit"
        badHashEntry.sha256 = "not-a-hash"
        var hugeEntry = goodEntry
        hugeEntry.slug = "huge"
        hugeEntry.file = "kits/huge.kit"
        hugeEntry.size = KitPackage.maximumPackageBytes + 1
        var versionlessEntry = goodEntry
        versionlessEntry.slug = "versionless"
        versionlessEntry.file = "kits/versionless.kit"
        versionlessEntry.version = " "
        var secondLinkedInEntry = goodEntry
        secondLinkedInEntry.name = "LinkedIn again"
        // Named like the Chrome kit that comes with elfhub, which only
        // elfhub's own updates change.
        var builtInNamedEntry = goodEntry
        builtInNamedEntry.slug = "chrome"
        builtInNamedEntry.name = "Chrome"
        builtInNamedEntry.file = "kits/chrome.kit"

        let usableEntries = try KitRegistryClient.entries(fromIndexData: try Self.indexData([
            goodEntry, elsewhereEntry, anotherKitsFileEntry, badNameEntry, badHashEntry, hugeEntry, versionlessEntry, secondLinkedInEntry, aardvarkEntry,
            builtInNamedEntry,
        ]))
        #expect(usableEntries.map(\.slug) == ["aardvark", "linkedin"])
        #expect(usableEntries.last?.name == "LinkedIn")

        #expect(throws: KitRegistryProblem.notAnIndex) { try KitRegistryClient.entries(fromIndexData: Data("<html>".utf8)) }
        #expect(throws: KitRegistryProblem.notAnIndex) { try KitRegistryClient.entries(fromIndexData: try Self.indexData([goodEntry], format: "com.elfhub.kit")) }
        #expect(throws: KitRegistryProblem.madeByANewerElfhub) { try KitRegistryClient.entries(fromIndexData: try Self.indexData([goodEntry], formatVersion: 2)) }
    }

    @Test func anEntryCanOnlyPointAtItsOwnKitInTheRegistry() throws {
        let registryEntry = Self.registryEntry(version: "1.0", packageData: Data("x".utf8))
        #expect(Self.registryLocation.indexURL.absoluteString == "https://registry.example/elfhub-kits/main/index.json")
        #expect(Self.registryLocation.packageURL(for: registryEntry)?.absoluteString == "https://registry.example/elfhub-kits/main/kits/linkedin.kit")
        var elsewhereEntry = registryEntry
        elsewhereEntry.file = "https://elsewhere.example/linkedin.kit"
        #expect(Self.registryLocation.packageURL(for: elsewhereEntry) == nil)
        // The real registry is the elfhub-kits repo on GitHub, over HTTPS.
        #expect(KitRegistryLocation.official.indexURL.absoluteString == "https://raw.githubusercontent.com/eshan-chawla/elfhub-kits/main/index.json")
        #expect(KitRegistryLocation.submissionPageURL.absoluteString.hasPrefix("https://github.com/eshan-chawla/elfhub-kits/"))
    }

    // MARK: Adding

    @Test func aRegistryKitIsCheckedAddedAsOfficialAndRunsWithoutACheck() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        let downloader = FakeRegistryDownloader()
        try Self.publishLinkedIn(version: "1.2", workspace: workspace, downloader: downloader)
        let registryClient = Self.client(downloader: downloader)

        let registryEntries = try await registryClient.fetchIndex()
        let registryEntry = try #require(registryEntries.first)
        #expect(KitOfficialInstaller.status(of: registryEntry, library: workspace.library) == .notAdded)

        let verifiedPackage = try await registryClient.downloadVerifiedPackage(for: registryEntry)
        let installResult = try KitOfficialInstaller.install(
            verifiedPackage, library: workspace.library, stagingDirectory: workspace.stagingDirectory, currentDate: Date(timeIntervalSince1970: 1_000.6),
            trashItem: Self.removeInsteadOfTrashing
        )
        #expect(installResult == KitOfficialInstallResult(installedSlug: "linkedin", keptUserChanges: [], leftOutAsSimilar: []))
        let installedKit = try #require(workspace.library.readKit(slug: "linkedin"))
        // Whatever its KIT.md said, it's official now, and Elfs leave it as published.
        #expect(installedKit.source == .official)
        #expect(installedKit.source.isKeptAsPublished)
        #expect(installedKit.reasonElfsDontChangeIt?.contains("official registry") == true)
        #expect(installedKit.commands.map(\.slug) == ["count-invitations"])
        #expect(installedKit.notes == "Be gentle.")

        let officialRecord = try #require(workspace.library.readOfficialRecord(forKitSlug: "linkedin"))
        #expect(officialRecord.registrySlug == "linkedin")
        #expect(officialRecord.version == "1.2")
        #expect(officialRecord.packageSHA256 == registryEntry.sha256)
        #expect(officialRecord.addedDate == Date(timeIntervalSince1970: 1_000))
        #expect(workspace.library.trust(forKitSlug: "linkedin") == .fromOfficialRegistry(officialRecord))
        #expect(workspace.library.trust(forKitSlug: "linkedin").allowsRunning)
        #expect(KitCommandRunner.reasonItCantRun(trust: workspace.library.trust(forKitSlug: "linkedin"), kitSlug: "linkedin") == nil)
        #expect(workspace.library.readAuditRecord(forKitSlug: "linkedin") == nil)
        #expect(KitOfficialInstaller.status(of: registryEntry, library: workspace.library) == .added(localSlug: "linkedin"))

        // Its record is this Mac's: never in its fingerprint, never exported.
        #expect(try workspace.library.filesForExport(kitSlug: "linkedin").allSatisfy { !$0.path.contains(KitOfficialRecord.fileName) })
        // Only the index and its own .kit were asked for, from the registry.
        #expect(downloader.addressesAskedFor.map(\.absoluteString) == [
            "https://registry.example/elfhub-kits/main/index.json",
            "https://registry.example/elfhub-kits/main/kits/linkedin.kit",
        ])
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: workspace.stagingDirectory.path)) ?? []).isEmpty)
    }

    @Test func aKitWhoseBytesOrContentsDontMatchItsEntryIsNeverAdded() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        let downloader = FakeRegistryDownloader()
        let registryEntry = try Self.publishLinkedIn(version: "1.2", workspace: workspace, downloader: downloader)
        let packageURL = try #require(Self.registryLocation.packageURL(for: registryEntry))
        let publishedPackage = try await downloader.download(packageURL, maximumBytes: .max)
        let registryClient = Self.client(downloader: downloader)

        // Its bytes changed after the index was written.
        var changedPackage = publishedPackage
        changedPackage.append(0)
        downloader.serve(changedPackage, at: packageURL)
        await #expect(throws: KitRegistryProblem.packageChanged) { try await registryClient.downloadVerifiedPackage(for: registryEntry) }

        // Cut short, or the index's size is wrong.
        downloader.serve(publishedPackage, at: packageURL)
        var wrongSizeEntry = registryEntry
        wrongSizeEntry.size -= 1
        await #expect(throws: KitRegistryProblem.packageChanged) { try await registryClient.downloadVerifiedPackage(for: wrongSizeEntry) }

        // Listed under a version its files don't say.
        var wrongVersionEntry = registryEntry
        wrongVersionEntry.version = "2.0"
        await #expect(throws: KitRegistryProblem.packageDoesNotMatchItsEntry) { try await registryClient.downloadVerifiedPackage(for: wrongVersionEntry) }

        // Listed, but not a .kit.
        let notAKit = Data("not a zip".utf8)
        downloader.serve(notAKit, at: packageURL)
        let notAKitEntry = Self.registryEntry(version: "1.2", packageData: notAKit)
        await #expect(throws: KitRegistryProblem.self) { try await registryClient.downloadVerifiedPackage(for: notAKitEntry) }

        // Named like a kit that comes with elfhub: never installed, even
        // when it reaches the installer.
        downloader.serve(publishedPackage, at: packageURL)
        let verifiedPackage = try await registryClient.downloadVerifiedPackage(for: registryEntry)
        var builtInNamedEntry = registryEntry
        builtInNamedEntry.slug = "chrome"
        builtInNamedEntry.file = "kits/chrome.kit"
        #expect(throws: KitRegistryProblem.namesABuiltInKit) {
            try KitOfficialInstaller.install(
                KitVerifiedRegistryPackage(
                    registryEntry: builtInNamedEntry,
                    packageSHA256: verifiedPackage.packageSHA256,
                    validatedPackage: verifiedPackage.validatedPackage
                ),
                library: workspace.library,
                stagingDirectory: workspace.stagingDirectory,
                trashItem: Self.removeInsteadOfTrashing
            )
        }

        #expect(workspace.library.readKits().isEmpty)
    }

    @Test func anOfficialKitWhoseFilesChangedNeedsACheckLikeAnyOther() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        let downloader = FakeRegistryDownloader()
        let registryEntry = try Self.publishLinkedIn(version: "1.2", workspace: workspace, downloader: downloader)
        let verifiedPackage = try await Self.client(downloader: downloader).downloadVerifiedPackage(for: registryEntry)
        try KitOfficialInstaller.install(
            verifiedPackage, library: workspace.library, stagingDirectory: workspace.stagingDirectory, trashItem: Self.removeInsteadOfTrashing
        )

        // Run counts and checks don't count as changes.
        workspace.library.recordRun(of: try #require(KitCommandReference("linkedin/count-invitations")), succeeded: true)
        guard case .fromOfficialRegistry = workspace.library.trust(forKitSlug: "linkedin") else {
            Issue.record("run counts cost an official kit its trust")
            return
        }
        try "return 0;\n".write(
            to: workspace.library.directory.appendingPathComponent("linkedin/commands/count-invitations/run.js"), atomically: true, encoding: .utf8
        )
        #expect(workspace.library.trust(forKitSlug: "linkedin") == .needsCheck)
        // It's still the registry's kit, so an update can put it right.
        #expect(workspace.library.slugOfOfficialKit(registrySlug: "linkedin") == "linkedin")
    }

    @Test func anUpdateReplacesTheFilesKeepsTheRunCountsAndStaysOfficial() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        let downloader = FakeRegistryDownloader()
        let registryClient = Self.client(downloader: downloader)
        let firstEntry = try Self.publishLinkedIn(version: "1.9", workspace: workspace, downloader: downloader)
        try KitOfficialInstaller.install(
            try await registryClient.downloadVerifiedPackage(for: firstEntry), library: workspace.library, stagingDirectory: workspace.stagingDirectory,
            trashItem: Self.removeInsteadOfTrashing
        )
        let commandReference = try #require(KitCommandReference("linkedin/count-invitations"))
        workspace.library.recordRun(of: commandReference, succeeded: true)
        workspace.library.recordRun(of: commandReference, succeeded: false)

        let secondEntry = try Self.publishLinkedIn(version: "1.10", readmeText: "newer notes\n", workspace: workspace, downloader: downloader)
        let refreshedEntry = try #require(try await registryClient.fetchIndex().first)
        #expect(refreshedEntry == secondEntry)
        #expect(KitOfficialInstaller.status(of: refreshedEntry, library: workspace.library) == .updateAvailable(localSlug: "linkedin", addedVersion: "1.9"))

        let updatedSlug = try KitOfficialInstaller.install(
            try await registryClient.downloadVerifiedPackage(for: refreshedEntry), library: workspace.library, stagingDirectory: workspace.stagingDirectory,
            trashItem: Self.removeInsteadOfTrashing
        ).installedSlug
        #expect(updatedSlug == "linkedin")
        #expect(workspace.library.readKits().map(\.slug) == ["linkedin"])
        #expect(workspace.library.readKit(slug: "linkedin")?.version == "1.10")
        let readmeText = try String(contentsOf: workspace.library.directory.appendingPathComponent("linkedin/README.md"), encoding: .utf8)
        #expect(readmeText == "newer notes\n")
        let runStats = try #require(workspace.library.runStats(forKitSlug: "linkedin")["count-invitations"])
        #expect(runStats.successfulRuns == 1 && runStats.failedRuns == 1)
        guard case let .fromOfficialRegistry(officialRecord) = workspace.library.trust(forKitSlug: "linkedin") else {
            Issue.record("an updated official kit lost its trust")
            return
        }
        #expect(officialRecord.version == "1.10")
        #expect(KitOfficialInstaller.status(of: refreshedEntry, library: workspace.library) == .added(localSlug: "linkedin"))
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: workspace.stagingDirectory.path)) ?? []).isEmpty)
    }

    @Test func anUpdateKeepsTheUsersHiddenFilesAndWhatItCantRead() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        let downloader = FakeRegistryDownloader()
        let registryClient = Self.client(downloader: downloader)
        let firstEntry = try Self.publishLinkedIn(version: "1.9", workspace: workspace, downloader: downloader)
        try KitOfficialInstaller.install(
            try await registryClient.downloadVerifiedPackage(for: firstEntry), library: workspace.library, stagingDirectory: workspace.stagingDirectory,
            trashItem: Self.removeInsteadOfTrashing
        )
        let kitFolderURL = workspace.library.directory.appendingPathComponent("linkedin", isDirectory: true)
        try "TOKEN=1\n".write(to: kitFolderURL.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: kitFolderURL.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "[core]\n".write(to: kitFolderURL.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: kitFolderURL.appendingPathComponent("shortcut").path, withDestinationPath: "README.md")
        workspace.library.recordElfChange("a note", forKitSlug: "linkedin")
        // Finder's file in a command's folder is elfhub's own: it doesn't make the command the user's.
        try Data("finder".utf8).write(to: kitFolderURL.appendingPathComponent("commands/count-invitations/.DS_Store"))
        // A file too large to read (sparse: its size is set, no bytes are written).
        let largeFileURL = kitFolderURL.appendingPathComponent("recording.mov")
        #expect(FileManager.default.createFile(atPath: largeFileURL.path, contents: nil))
        let largeFileHandle = try FileHandle(forWritingTo: largeFileURL)
        try largeFileHandle.truncate(atOffset: UInt64(KitLibrary.maximumCheckedFileBytes) + 1)
        try largeFileHandle.close()

        var trashedFolderNames: [String] = []
        let secondEntry = try Self.publishLinkedIn(version: "1.10", readmeText: "newer notes\n", workspace: workspace, downloader: downloader)
        let installResult = try KitOfficialInstaller.install(
            try await registryClient.downloadVerifiedPackage(for: secondEntry), library: workspace.library,
            stagingDirectory: workspace.stagingDirectory,
            trashItem: { itemURL in
                trashedFolderNames.append(itemURL.lastPathComponent)
                try FileManager.default.removeItem(at: itemURL)
            }
        )
        #expect(try String(contentsOf: kitFolderURL.appendingPathComponent(".env"), encoding: .utf8) == "TOKEN=1\n")
        #expect(try String(contentsOf: kitFolderURL.appendingPathComponent(".git/config"), encoding: .utf8) == "[core]\n")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: kitFolderURL.appendingPathComponent("shortcut").path) == "README.md")
        #expect(workspace.library.elfChanges(forKitSlug: "linkedin").map(\.summary) == ["a note"])
        #expect(try String(contentsOf: kitFolderURL.appendingPathComponent("README.md"), encoding: .utf8) == "newer notes\n")
        #expect(workspace.library.readOfficialRecord(forKitSlug: "linkedin")?.version == "1.10")
        #expect(installResult.keptUserChanges.isEmpty)
        #expect(FileManager.default.fileExists(atPath: kitFolderURL.appendingPathComponent("commands/count-invitations/.DS_Store").path))
        let largeFileSize = (try FileManager.default.attributesOfItem(atPath: largeFileURL.path)[.size] as? NSNumber)?.intValue
        #expect(largeFileSize == KitLibrary.maximumCheckedFileBytes + 1)
        // The earlier folder went to the Trash, once, and nothing is left beside the kit or in staging.
        #expect(trashedFolderNames.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: workspace.library.directory.path).sorted() == ["linkedin"])
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: workspace.stagingDirectory.path)) ?? []).isEmpty)
    }

    @Test func anOfficialKitsRecordGoesInWithItsFilesAndAFailedUpdateChangesNothing() throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        func officialRecord(version: String) -> KitOfficialRecord {
            KitOfficialRecord(registrySlug: "linkedin", version: version, packageSHA256: "p", fingerprint: "f", addedFileSHA256s: [:], addedDate: Date(timeIntervalSince1970: 0))
        }
        let kitMarkdown = "---\nname: LinkedIn\nsource: official\n---\n"
        try workspace.library.installOfficialKit(
            files: [(path: "README.md", data: Data("notes\n".utf8))], kitMarkdown: kitMarkdown, officialRecord: officialRecord(version: "1.0"),
            asSlug: "linkedin", replacingExistingKit: false, stagingDirectory: workspace.stagingDirectory, trashItem: Self.removeInsteadOfTrashing
        )
        #expect(workspace.library.readOfficialRecord(forKitSlug: "linkedin")?.version == "1.0")

        // A file that can't be staged stops the update before anything moves.
        #expect(throws: KitLibraryError.self) {
            try workspace.library.installOfficialKit(
                files: [(path: "../escape.sh", data: Data("echo".utf8))], kitMarkdown: kitMarkdown, officialRecord: officialRecord(version: "2.0"),
                asSlug: "linkedin", replacingExistingKit: true, stagingDirectory: workspace.stagingDirectory, trashItem: Self.removeInsteadOfTrashing
            )
        }
        #expect(workspace.library.readOfficialRecord(forKitSlug: "linkedin")?.version == "1.0")
        #expect(try String(contentsOf: workspace.library.directory.appendingPathComponent("linkedin/README.md"), encoding: .utf8) == "notes\n")
    }

    @Test func anUpdateStillGoesInWhenTheOneStepSwapFailsAndNeverLosesTheKit() throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        struct OneStepSwapFailed: Error {}
        let kitFolderURL = workspace.library.directory.appendingPathComponent("linkedin", isDirectory: true)
        let stagedKitURL = workspace.stagingDirectory.appendingPathComponent("staged", isDirectory: true)
        for (folderURL, readmeText) in [(kitFolderURL, "earlier\n"), (stagedKitURL, "new\n")] {
            try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
            try readmeText.write(to: folderURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        }

        // The swap in one step fails with both folders where they were: the two moves it stands for.
        let earlierKitURL = try KitLibrary.swapInStagedKitFolder(
            stagedKitURL, forKitFolder: kitFolderURL, earlierFolderName: ".linkedin-earlier",
            replaceItem: { _, _, _ in throw OneStepSwapFailed() }
        )
        #expect(earlierKitURL == workspace.library.directory.appendingPathComponent(".linkedin-earlier", isDirectory: true))
        #expect(try String(contentsOf: kitFolderURL.appendingPathComponent("README.md"), encoding: .utf8) == "new\n")
        #expect(try String(contentsOf: earlierKitURL.appendingPathComponent("README.md"), encoding: .utf8) == "earlier\n")
        #expect(!FileManager.default.fileExists(atPath: stagedKitURL.path))

        // With no staged folder to put in, neither way moves the kit.
        #expect(throws: (any Error).self) {
            try KitLibrary.swapInStagedKitFolder(stagedKitURL, forKitFolder: kitFolderURL, earlierFolderName: ".linkedin-unused")
        }
        #expect(throws: (any Error).self) {
            try KitLibrary.swapInStagedKitFolder(
                stagedKitURL, forKitFolder: kitFolderURL, earlierFolderName: ".linkedin-unused",
                replaceItem: { _, _, _ in throw OneStepSwapFailed() }
            )
        }
        #expect(try String(contentsOf: kitFolderURL.appendingPathComponent("README.md"), encoding: .utf8) == "new\n")
        #expect(!FileManager.default.fileExists(atPath: workspace.library.directory.appendingPathComponent(".linkedin-unused").path))
    }

    @Test func aOneStepSwapThatStopsPartWayNeverLeavesTheEarlierFolderInStaging() throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        struct OneStepSwapStoppedPartWay: Error {}
        let kitFolderURL = workspace.library.directory.appendingPathComponent("linkedin", isDirectory: true)
        let stagedKitURL = workspace.stagingDirectory.appendingPathComponent("staged", isDirectory: true)
        func makeBothFolders() throws {
            for (folderURL, readmeText) in [(kitFolderURL, "earlier\n"), (stagedKitURL, "new\n")] {
                try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
                try readmeText.write(to: folderURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
            }
        }
        func readmeText(inFolder folderURL: URL) throws -> String {
            try String(contentsOf: folderURL.appendingPathComponent("README.md"), encoding: .utf8)
        }
        // Leftovers here are deleted at the next launch (ElfImporter.removeLeftoverStagingFolders).
        func stagingFolderNames() -> [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: workspace.stagingDirectory.path)) ?? []
        }

        // The folders exchanged, then a throw: the earlier folder was left where the staged one was.
        try makeBothFolders()
        #expect(throws: OneStepSwapStoppedPartWay.self) {
            try KitLibrary.swapInStagedKitFolder(
                stagedKitURL, forKitFolder: kitFolderURL, earlierFolderName: ".linkedin-earlier-exchanged",
                replaceItem: { kitFolderURL, stagedKitURL, _ in
                    let exchangeURL = stagedKitURL.deletingLastPathComponent().appendingPathComponent("exchange", isDirectory: true)
                    try FileManager.default.moveItem(at: kitFolderURL, to: exchangeURL)
                    try FileManager.default.moveItem(at: stagedKitURL, to: kitFolderURL)
                    try FileManager.default.moveItem(at: exchangeURL, to: stagedKitURL)
                    throw OneStepSwapStoppedPartWay()
                }
            )
        }
        #expect(try readmeText(inFolder: workspace.library.directory.appendingPathComponent(".linkedin-earlier-exchanged")) == "earlier\n")
        #expect(try readmeText(inFolder: kitFolderURL) == "new\n")
        #expect(stagingFolderNames().isEmpty)

        // The earlier folder left somewhere else, and the error says where.
        try FileManager.default.removeItem(at: workspace.rootURL)
        try makeBothFolders()
        let elsewhereURL = workspace.stagingDirectory.appendingPathComponent("elsewhere", isDirectory: true)
        #expect(throws: (any Error).self) {
            try KitLibrary.swapInStagedKitFolder(
                stagedKitURL, forKitFolder: kitFolderURL, earlierFolderName: ".linkedin-earlier-reported",
                replaceItem: { kitFolderURL, stagedKitURL, _ in
                    try FileManager.default.moveItem(at: kitFolderURL, to: elsewhereURL)
                    try FileManager.default.moveItem(at: stagedKitURL, to: kitFolderURL)
                    throw NSError(
                        domain: NSCocoaErrorDomain, code: CocoaError.Code.fileWriteUnknown.rawValue,
                        userInfo: ["NSFileOriginalItemLocationKey": elsewhereURL]
                    )
                }
            )
        }
        #expect(try readmeText(inFolder: workspace.library.directory.appendingPathComponent(".linkedin-earlier-reported")) == "earlier\n")
        #expect(stagingFolderNames().isEmpty)

        // The earlier folder taken out and nothing put in its place: it goes back where the user sees it.
        try FileManager.default.removeItem(at: workspace.rootURL)
        try makeBothFolders()
        #expect(throws: (any Error).self) {
            try KitLibrary.swapInStagedKitFolder(
                stagedKitURL, forKitFolder: kitFolderURL, earlierFolderName: ".linkedin-earlier-emptied",
                replaceItem: { kitFolderURL, _, _ in
                    try FileManager.default.moveItem(at: kitFolderURL, to: elsewhereURL)
                    throw NSError(
                        domain: NSCocoaErrorDomain, code: CocoaError.Code.fileWriteUnknown.rawValue,
                        userInfo: ["NSFileOriginalItemLocationKey": elsewhereURL]
                    )
                }
            )
        }
        #expect(try readmeText(inFolder: kitFolderURL) == "earlier\n")
        #expect(!FileManager.default.fileExists(atPath: workspace.library.directory.appendingPathComponent(".linkedin-earlier-emptied").path))
        // Only the staged folder is left, for the caller to remove.
        #expect(stagingFolderNames() == ["staged"])
    }

    @Test func anOfficialKitNeverTakesTheNameOfTheUsersOwnKit() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        try Self.writeLinkedInKit(version: "1", readmeText: "mine\n", into: workspace.library)
        let downloader = FakeRegistryDownloader()
        let registryClient = Self.client(downloader: downloader)
        let registryEntry = try Self.publishLinkedIn(version: "1.2", workspace: workspace, downloader: downloader)
        #expect(KitOfficialInstaller.status(of: registryEntry, library: workspace.library) == .notAdded)

        let installedSlug = try KitOfficialInstaller.install(
            try await registryClient.downloadVerifiedPackage(for: registryEntry), library: workspace.library, stagingDirectory: workspace.stagingDirectory,
            trashItem: Self.removeInsteadOfTrashing
        ).installedSlug
        #expect(installedSlug == "linkedin-2")
        #expect(workspace.library.readKit(slug: "linkedin")?.source == .madeByElf)
        #expect(try String(contentsOf: workspace.library.directory.appendingPathComponent("linkedin/README.md"), encoding: .utf8) == "mine\n")
        #expect(KitOfficialInstaller.status(of: registryEntry, library: workspace.library) == .added(localSlug: "linkedin-2"))
        #expect(workspace.library.slugOfOfficialKit(registrySlug: "linkedin") == "linkedin-2")

        // Its update goes to the same place.
        let newerEntry = try Self.publishLinkedIn(version: "1.3", workspace: workspace, downloader: downloader)
        let updatedSlug = try KitOfficialInstaller.install(
            try await registryClient.downloadVerifiedPackage(for: newerEntry), library: workspace.library, stagingDirectory: workspace.stagingDirectory,
            trashItem: Self.removeInsteadOfTrashing
        ).installedSlug
        #expect(updatedSlug == "linkedin-2")
        #expect(workspace.library.readKit(slug: "linkedin-2")?.version == "1.3")
        #expect(workspace.library.readKit(slug: "linkedin")?.source == .madeByElf)
    }

    @Test func aKitFromAFileIsNeverOfficialWhateverItSays() throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        try Self.writeLinkedInKit(version: "1.2", source: "official", into: workspace.publisherLibrary)
        let importPreview = try KitImporter.preview(
            validatedPackage: try KitPackage.validate(packageData: try Self.packageData(kitSlug: "linkedin", from: workspace.publisherLibrary)),
            library: workspace.library
        )
        #expect(importPreview.kit.source == .thirdParty)
        try KitImporter.install(importPreview, library: workspace.library, stagingDirectory: workspace.stagingDirectory)
        #expect(workspace.library.trust(forKitSlug: "linkedin") == .needsCheck)
        #expect(workspace.library.slugOfOfficialKit(registrySlug: "linkedin") == nil)
    }

    // MARK: The daily update

    private static func makeUserDefaults() throws -> (userDefaults: UserDefaults, suiteName: String) {
        let suiteName = "kit-registry-\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suiteName)), suiteName)
    }

    private static func updater(
        workspace: Workspace,
        downloader: FakeRegistryDownloader,
        userDefaults: UserDefaults,
        currentDate: @escaping () -> Date = Date.init
    ) -> KitRegistryUpdater {
        KitRegistryUpdater(
            registryClient: client(downloader: downloader),
            library: workspace.library,
            userDefaults: userDefaults,
            currentDate: currentDate,
            installVerifiedPackage: { verifiedPackage in
                try KitOfficialInstaller.install(
                    verifiedPackage, library: workspace.library, stagingDirectory: workspace.stagingDirectory, trashItem: Self.removeInsteadOfTrashing
                )
            }
        )
    }

    @Test func theDailyUpdateAddsNewOfficialKitsAndUpdatesAddedOnes() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        let (userDefaults, suiteName) = try Self.makeUserDefaults()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let downloader = FakeRegistryDownloader()
        try Self.publishLinkedIn(version: "1.2", workspace: workspace, downloader: downloader)
        let checkDate = Date(timeIntervalSince1970: 2_000_000)
        let registryUpdater = Self.updater(workspace: workspace, downloader: downloader, userDefaults: userDefaults, currentDate: { checkDate })

        let firstReport = await registryUpdater.check()
        #expect(firstReport == KitRegistryUpdateReport(addedKitNames: ["LinkedIn"]))
        #expect(workspace.library.readKit(slug: "linkedin")?.source == .official)
        guard case .fromOfficialRegistry = workspace.library.trust(forKitSlug: "linkedin") else {
            Issue.record("an automatically added kit isn't trusted as official")
            return
        }
        #expect(registryUpdater.lastCheckDate == checkDate)
        #expect(registryUpdater.lastReport == firstReport)

        try Self.publishLinkedIn(version: "1.3", readmeText: "newer\n", workspace: workspace, downloader: downloader)
        #expect(await registryUpdater.check() == KitRegistryUpdateReport(updatedKitNames: ["LinkedIn"]))
        #expect(workspace.library.readKit(slug: "linkedin")?.version == "1.3")
        #expect(workspace.library.readKits().map(\.slug) == ["linkedin"])

        // Nothing newer: only the index is read.
        let addressCountBefore = downloader.addressesAskedFor.count
        #expect(await registryUpdater.check() == KitRegistryUpdateReport())
        #expect(downloader.addressesAskedFor.count == addressCountBefore + 1)
    }

    @Test func theDailyUpdateLeavesDeletedAndSameNamedKitsAloneAndKeepsWhatTheUserChanged() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        let (userDefaults, suiteName) = try Self.makeUserDefaults()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let downloader = FakeRegistryDownloader()
        let registryUpdater = Self.updater(workspace: workspace, downloader: downloader, userDefaults: userDefaults)
        let registryEntry = try Self.publishLinkedIn(version: "1.2", workspace: workspace, downloader: downloader)

        // One of the user's own kits has its name: not added beside it.
        try Self.writeLinkedInKit(version: "1", readmeText: "mine\n", into: workspace.library)
        #expect(KitRegistryUpdatePlanning.plannedChanges(for: [registryEntry], library: workspace.library).isEmpty)
        #expect(await registryUpdater.check() == KitRegistryUpdateReport())
        #expect(workspace.library.readKit(slug: "linkedin")?.source == .madeByElf)
        #expect(workspace.library.readKit(slug: "linkedin-2") == nil)
        try FileManager.default.removeItem(at: workspace.library.directory.appendingPathComponent("linkedin", isDirectory: true))

        // Added, then deleted by the user: not added back.
        #expect(await registryUpdater.check() == KitRegistryUpdateReport(addedKitNames: ["LinkedIn"]))
        try workspace.library.moveKitToTrash(slug: "linkedin", trashItem: { itemURL in try FileManager.default.removeItem(at: itemURL) })
        #expect(workspace.library.officialKitsRemovedByUser() == ["linkedin"])
        #expect(await registryUpdater.check() == KitRegistryUpdateReport())
        #expect(workspace.library.readKit(slug: "linkedin") == nil)
        // Added again by hand: it's kept up to date again.
        try KitOfficialInstaller.install(
            try await Self.client(downloader: downloader).downloadVerifiedPackage(for: registryEntry),
            library: workspace.library, stagingDirectory: workspace.stagingDirectory, trashItem: Self.removeInsteadOfTrashing
        )
        #expect(workspace.library.officialKitsRemovedByUser().isEmpty)

        // A command the user changed stays theirs through an update; the
        // rest of the new version, and its new command, go in.
        let changedScriptURL = workspace.library.directory.appendingPathComponent("linkedin/commands/count-invitations/run.js")
        try "return 0;\n".write(to: changedScriptURL, atomically: true, encoding: .utf8)
        try Self.publishLinkedIn(
            version: "1.3", readmeText: "newer\n", extraCommandNamesBySlug: ["send-message": "send a message"],
            workspace: workspace, downloader: downloader
        )
        #expect(await registryUpdater.check() == KitRegistryUpdateReport(
            updatedKitNames: ["LinkedIn"], notes: ["LinkedIn: kept your changes to count-invitations."]
        ))
        #expect(try String(contentsOf: changedScriptURL, encoding: .utf8) == "return 0;\n")
        #expect(try String(contentsOf: workspace.library.directory.appendingPathComponent("linkedin/README.md"), encoding: .utf8) == "newer\n")
        #expect(workspace.library.readKit(slug: "linkedin")?.commands.map(\.slug).sorted() == ["count-invitations", "send-message"])
        #expect(workspace.library.readKit(slug: "linkedin")?.source == .official)
        // With the user's code in it, it's checked like any kit before it runs.
        #expect(workspace.library.trust(forKitSlug: "linkedin") == .needsCheck)
        #expect(workspace.library.readOfficialRecord(forKitSlug: "linkedin")?.version == "1.3")

        // And the next version still leaves it alone.
        try Self.publishLinkedIn(version: "1.4", extraCommandNamesBySlug: ["send-message": "send a message"], workspace: workspace, downloader: downloader)
        #expect(await registryUpdater.check().notes == ["LinkedIn: kept your changes to count-invitations."])
        #expect(try String(contentsOf: changedScriptURL, encoding: .utf8) == "return 0;\n")
        #expect(try String(contentsOf: workspace.library.directory.appendingPathComponent("linkedin/README.md"), encoding: .utf8) == "notes\n")
    }

    @Test func anUpdateKeepsWhatTheUserChangedAndAddsOnlyNewCommandsNotLikeTheirs() {
        func data(_ text: String) -> Data { Data(text.utf8) }
        func sha256s(_ files: [String: Data]) -> [String: String] { files.mapValues(ElfImportValidator.sha256Hex) }
        let firstVersion: [String: Data] = [
            "KIT.md": data("kit 1"),
            "README.md": data("readme 1"),
            "commands/count-invitations/COMMAND.md": data(Self.commandMarkdown(name: "count invitations")),
            "commands/count-invitations/run.js": data("count 1"),
            "commands/accept-invitations/COMMAND.md": data(Self.commandMarkdown(name: "accept invitations")),
            "commands/accept-invitations/run.js": data("accept 1"),
            "commands/old-command/COMMAND.md": data(Self.commandMarkdown(name: "old command")),
            "commands/deleted-one/COMMAND.md": data(Self.commandMarkdown(name: "deleted one")),
        ]
        var localFiles = firstVersion
        localFiles["commands/count-invitations/run.js"] = data("count, my way")
        localFiles["commands/deleted-one/COMMAND.md"] = nil
        localFiles["commands/list-invites/COMMAND.md"] = data(Self.commandMarkdown(name: "List pending invitations"))
        let secondVersion: [String: Data] = [
            "KIT.md": data("kit 2"),
            "README.md": data("readme 2"),
            "commands/count-invitations/COMMAND.md": data(Self.commandMarkdown(name: "count invitations")),
            "commands/count-invitations/run.js": data("count 2"),
            "commands/accept-invitations/COMMAND.md": data(Self.commandMarkdown(name: "accept invitations")),
            "commands/accept-invitations/run.js": data("accept 2"),
            "commands/deleted-one/COMMAND.md": data(Self.commandMarkdown(name: "deleted one, improved")),
            "commands/list-pending-invitations/COMMAND.md": data(Self.commandMarkdown(name: "list pending invitations")),
            "commands/list-invites/COMMAND.md": data(Self.commandMarkdown(name: "list invites")),
            "commands/send-message/COMMAND.md": data(Self.commandMarkdown(name: "send a message")),
        ]

        let mergePlan = KitOfficialMerge.plan(registryFiles: secondVersion, localFiles: localFiles, addedFileSHA256s: sha256s(firstVersion))
        #expect(mergePlan.files == [
            // Left as added: the new version.
            "KIT.md": data("kit 2"),
            "README.md": data("readme 2"),
            "commands/accept-invitations/COMMAND.md": secondVersion["commands/accept-invitations/COMMAND.md"]!,
            "commands/accept-invitations/run.js": data("accept 2"),
            // Changed by the user: theirs.
            "commands/count-invitations/COMMAND.md": firstVersion["commands/count-invitations/COMMAND.md"]!,
            "commands/count-invitations/run.js": data("count, my way"),
            // Added by the user: theirs (the registry's list-invites and the
            // like-named list-pending-invitations stay out).
            "commands/list-invites/COMMAND.md": localFiles["commands/list-invites/COMMAND.md"]!,
            // New and like nothing of theirs: added.
            "commands/send-message/COMMAND.md": secondVersion["commands/send-message/COMMAND.md"]!,
            // old-command is gone from the new version; deleted-one stays deleted.
        ])
        #expect(mergePlan.keptUserChanges == ["count-invitations", "deleted-one"])
        #expect(mergePlan.leftOutAsSimilar == ["list-invites", "list-pending-invitations"])
        // The registry's versions of the parts the user kept are what the
        // next update compares with, so they stay the user's.
        #expect(mergePlan.addedFileSHA256s["commands/count-invitations/run.js"] == ElfImportValidator.sha256Hex(data("count 2")))
        #expect(mergePlan.addedFileSHA256s["commands/deleted-one/COMMAND.md"] != nil)
        #expect(mergePlan.addedFileSHA256s["commands/list-invites/COMMAND.md"] == nil)
        #expect(mergePlan.addedFileSHA256s["commands/list-pending-invitations/COMMAND.md"] == nil)
        #expect(mergePlan.addedFileSHA256s["commands/old-command/COMMAND.md"] == nil)

        // A first add takes everything; a change the user made that matches
        // the new version counts as nothing kept.
        let firstAdd = KitOfficialMerge.plan(registryFiles: firstVersion, localFiles: [:], addedFileSHA256s: [:])
        #expect(firstAdd.files == firstVersion && firstAdd.keptUserChanges.isEmpty && firstAdd.leftOutAsSimilar.isEmpty)
        #expect(firstAdd.addedFileSHA256s == sha256s(firstVersion))
        var caughtUp = firstVersion
        caughtUp["README.md"] = data("readme 2")
        let caughtUpPlan = KitOfficialMerge.plan(registryFiles: secondVersion, localFiles: caughtUp, addedFileSHA256s: sha256s(firstVersion))
        #expect(!caughtUpPlan.keptUserChanges.contains("README.md"))
        // Names compare as words: "List pending invitations" is "list-pending-invitations".
        #expect(KitOfficialMerge.normalizedName("List  pending-invitations!") == "list pending invitations")
    }

    @Test func theRegistryIsReadAtMostOnceADayAndOnlyWithTheSwitchOn() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        let (userDefaults, suiteName) = try Self.makeUserDefaults()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let downloader = FakeRegistryDownloader()
        var now = Date(timeIntervalSince1970: 5_000_000)
        let registryUpdater = Self.updater(workspace: workspace, downloader: downloader, userDefaults: userDefaults, currentDate: { now })

        // On unless turned off.
        #expect(KitRegistryUpdateSettings.keepsOfficialKitsUpToDate(userDefaults: userDefaults))
        userDefaults.set(false, forKey: KitRegistryUpdateSettings.keepsOfficialKitsUpToDateKey)
        await registryUpdater.checkIfDue()
        #expect(downloader.addressesAskedFor.isEmpty)
        #expect(registryUpdater.lastCheckDate == nil)

        // On and never checked: it checks. GitHub not answering still counts as the day's check.
        userDefaults.set(true, forKey: KitRegistryUpdateSettings.keepsOfficialKitsUpToDateKey)
        await registryUpdater.checkIfDue()
        #expect(downloader.addressesAskedFor.count == 1)
        #expect(registryUpdater.lastReport?.problems.first?.contains("Couldn't reach the official registry") == true)
        #expect(registryUpdater.lastCheckDate == now)

        now = now.addingTimeInterval(23 * 60 * 60)
        await registryUpdater.checkIfDue()
        #expect(downloader.addressesAskedFor.count == 1)
        now = now.addingTimeInterval(60 * 60)
        await registryUpdater.checkIfDue()
        #expect(downloader.addressesAskedFor.count == 2)

        #expect(KitRegistryUpdatePlanning.isCheckDue(lastCheckDate: nil, now: now))
        #expect(!KitRegistryUpdatePlanning.isCheckDue(lastCheckDate: now.addingTimeInterval(-60), now: now))
        // A clock set back doesn't stop the checks.
        #expect(KitRegistryUpdatePlanning.isCheckDue(lastCheckDate: now.addingTimeInterval(3_600), now: now))
    }

    // MARK: Versions and words

    @Test func versionsCompareByTheirNumbers() {
        #expect(KitVersionOrder.isVersion("1.10", newerThan: "1.9"))
        #expect(KitVersionOrder.isVersion("2", newerThan: "1.9.3"))
        #expect(KitVersionOrder.isVersion("1.2.1", newerThan: "1.2"))
        #expect(!KitVersionOrder.isVersion("1.2", newerThan: "1.2"))
        #expect(!KitVersionOrder.isVersion("1.0", newerThan: "1"))
        #expect(!KitVersionOrder.isVersion("1.9", newerThan: "1.10"))
        #expect(KitVersionOrder.isVersion("1.0-beta2", newerThan: "1.0-beta1"))
        // Semantic versions: a missing part is 0, so a kit published as 1.1.0 updates one added as 1.0, and 1.0.0
        // is 1.0 (which is why Kit Spec's LinkedIn goes out as 1.1.0).
        #expect(KitVersionOrder.isVersion("1.1.0", newerThan: "1.0"))
        #expect(!KitVersionOrder.isVersion("1.0.0", newerThan: "1.0") && !KitVersionOrder.isVersion("1.0", newerThan: "1.0.0"))
        #expect(KitVersionOrder.isSameVersion("1.0.0", "1.0") && KitVersionOrder.isSameVersion("1", "1.0.0"))
        // A pre-release comes before its release; build metadata doesn't count.
        #expect(KitVersionOrder.isVersion("1.0.0", newerThan: "1.0.0-beta"))
        #expect(!KitVersionOrder.isVersion("1.0.0-rc.1", newerThan: "1.0.0"))
        #expect(KitVersionOrder.isVersion("1.0.0-alpha.1", newerThan: "1.0.0-alpha"))
        #expect(KitVersionOrder.isVersion("1.0.0-beta", newerThan: "1.0.0-alpha.1"))
        #expect(KitVersionOrder.isVersion("1.0.0-10", newerThan: "1.0.0-2"))
        #expect(KitVersionOrder.isVersion("1.0.0-beta", newerThan: "1.0.0-10"))
        #expect(KitVersionOrder.isSameVersion("1.0.0+build.7", "1.0.0"))
        #expect(KitVersionOrder.isVersion("1.0.1+build.1", newerThan: "1.0.0+build.9"))
    }

    @Test func elfsLeaveBuiltInAndOfficialKitsAsTheyAre() {
        #expect(KitSource.builtIn.isKeptAsPublished)
        #expect(KitSource.official.isKeptAsPublished)
        #expect(!KitSource.madeByElf.isKeptAsPublished)
        #expect(!KitSource.thirdParty.isKeptAsPublished)
    }

    @Test func settingsSaysWhatEachRegistryKitIsAndWhatPressingDoes() {
        let registryEntry = KitRegistryEntry(
            slug: "linkedin", name: "LinkedIn", description: "", version: "1.2", commands: ["a", "b"],
            file: "kits/linkedin.kit", size: 1, sha256: String(repeating: "a", count: 64)
        )
        #expect(OfficialKitsText.actionTitle(for: .notAdded) == "Add")
        #expect(OfficialKitsText.actionTitle(for: .updateAvailable(localSlug: "linkedin", addedVersion: "1.1")) == "Update")
        #expect(OfficialKitsText.actionTitle(for: .added(localSlug: "linkedin")) == nil)
        #expect(OfficialKitsText.detailLine(registryEntry: registryEntry, entryStatus: .notAdded) == "version 1.2 · 2 commands")
        #expect(OfficialKitsText.detailLine(registryEntry: registryEntry, entryStatus: .added(localSlug: "linkedin-2")) == "version 1.2 · added as linkedin-2 · 2 commands")
        #expect(OfficialKitsText.detailLine(registryEntry: registryEntry, entryStatus: .updateAvailable(localSlug: "linkedin", addedVersion: "1.1")) == "version 1.2 · you have 1.1 · 2 commands")
        let officialRecord = KitOfficialRecord(registrySlug: "linkedin", version: "1.2", packageSHA256: "", fingerprint: "", addedFileSHA256s: [:], addedDate: Date(timeIntervalSince1970: 0))
        #expect(KitSettingsText.checkStatus(trust: .fromOfficialRegistry(officialRecord), isChecking: false).badge == "Official")
        #expect(OfficialKitsText.reportSentences(KitRegistryUpdateReport()) == "Nothing new.")
        #expect(OfficialKitsText.reportSentences(KitRegistryUpdateReport(addedKitNames: ["LinkedIn", "GitHub"], updatedKitNames: ["YouTube"]))
            == "Added LinkedIn, GitHub. Updated YouTube.")
        #expect(OfficialKitsText.reportSentences(KitRegistryUpdateReport(updatedKitNames: ["LinkedIn"], notes: ["LinkedIn: kept your changes to count-invitations."]))
            == "Updated LinkedIn. LinkedIn: kept your changes to count-invitations.")
        #expect(KitRegistryUpdatePlanning.notes(
            about: KitOfficialInstallResult(installedSlug: "linkedin", keptUserChanges: [], leftOutAsSimilar: ["a", "b"]), kitName: "LinkedIn"
        ) == ["LinkedIn: left out a, b, like commands you have."])
        #expect(OfficialKitsText.reportSentences(KitRegistryUpdateReport(problems: ["Couldn't reach it.", "GitHub: too large"]))
            == "Couldn't reach it. (and 1 more)")
        #expect(KitSettingsText.sourceLabel(.official) == "Official, from elfhub's registry")
    }
}
