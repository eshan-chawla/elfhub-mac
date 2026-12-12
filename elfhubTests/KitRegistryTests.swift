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
private final class FakeRegistryDownloader: KitRegistryDownloading, @unchecked Sendable {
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
    private static func writeLinkedInKit(version: String, readmeText: String = "notes\n", source: String = "made-by-elf", into library: KitLibrary) throws {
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
        workspace: Workspace,
        downloader: FakeRegistryDownloader
    ) throws -> KitRegistryEntry {
        try writeLinkedInKit(version: version, readmeText: readmeText, into: workspace.publisherLibrary)
        let publishedPackage = try packageData(kitSlug: "linkedin", from: workspace.publisherLibrary)
        let registryEntry = registryEntry(version: version, packageData: publishedPackage)
        downloader.serve(publishedPackage, at: try #require(registryLocation.packageURL(for: registryEntry)))
        downloader.serve(try indexData([registryEntry]), at: registryLocation.indexURL)
        return registryEntry
    }

    // MARK: The index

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

        let usableEntries = try KitRegistryClient.entries(fromIndexData: try Self.indexData([
            goodEntry, elsewhereEntry, anotherKitsFileEntry, badNameEntry, badHashEntry, hugeEntry, versionlessEntry, secondLinkedInEntry, aardvarkEntry,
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
        let installedSlug = try KitOfficialInstaller.install(
            verifiedPackage, library: workspace.library, stagingDirectory: workspace.stagingDirectory, currentDate: Date(timeIntervalSince1970: 1_000.6)
        )
        #expect(installedSlug == "linkedin")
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

        #expect(workspace.library.readKits().isEmpty)
    }

    @Test func anOfficialKitWhoseFilesChangedNeedsACheckLikeAnyOther() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        let downloader = FakeRegistryDownloader()
        let registryEntry = try Self.publishLinkedIn(version: "1.2", workspace: workspace, downloader: downloader)
        let verifiedPackage = try await Self.client(downloader: downloader).downloadVerifiedPackage(for: registryEntry)
        try KitOfficialInstaller.install(verifiedPackage, library: workspace.library, stagingDirectory: workspace.stagingDirectory)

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
            try await registryClient.downloadVerifiedPackage(for: firstEntry), library: workspace.library, stagingDirectory: workspace.stagingDirectory
        )
        let commandReference = try #require(KitCommandReference("linkedin/count-invitations"))
        workspace.library.recordRun(of: commandReference, succeeded: true)
        workspace.library.recordRun(of: commandReference, succeeded: false)

        let secondEntry = try Self.publishLinkedIn(version: "1.10", readmeText: "newer notes\n", workspace: workspace, downloader: downloader)
        let refreshedEntry = try #require(try await registryClient.fetchIndex().first)
        #expect(refreshedEntry == secondEntry)
        #expect(KitOfficialInstaller.status(of: refreshedEntry, library: workspace.library) == .updateAvailable(localSlug: "linkedin", addedVersion: "1.9"))

        let updatedSlug = try KitOfficialInstaller.install(
            try await registryClient.downloadVerifiedPackage(for: refreshedEntry), library: workspace.library, stagingDirectory: workspace.stagingDirectory
        )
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

    @Test func anOfficialKitNeverTakesTheNameOfTheUsersOwnKit() async throws {
        let workspace = Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.rootURL) }
        try Self.writeLinkedInKit(version: "1", readmeText: "mine\n", into: workspace.library)
        let downloader = FakeRegistryDownloader()
        let registryClient = Self.client(downloader: downloader)
        let registryEntry = try Self.publishLinkedIn(version: "1.2", workspace: workspace, downloader: downloader)
        #expect(KitOfficialInstaller.status(of: registryEntry, library: workspace.library) == .notAdded)

        let installedSlug = try KitOfficialInstaller.install(
            try await registryClient.downloadVerifiedPackage(for: registryEntry), library: workspace.library, stagingDirectory: workspace.stagingDirectory
        )
        #expect(installedSlug == "linkedin-2")
        #expect(workspace.library.readKit(slug: "linkedin")?.source == .madeByElf)
        #expect(try String(contentsOf: workspace.library.directory.appendingPathComponent("linkedin/README.md"), encoding: .utf8) == "mine\n")
        #expect(KitOfficialInstaller.status(of: registryEntry, library: workspace.library) == .added(localSlug: "linkedin-2"))
        #expect(workspace.library.slugOfOfficialKit(registrySlug: "linkedin") == "linkedin-2")

        // Its update goes to the same place.
        let newerEntry = try Self.publishLinkedIn(version: "1.3", workspace: workspace, downloader: downloader)
        let updatedSlug = try KitOfficialInstaller.install(
            try await registryClient.downloadVerifiedPackage(for: newerEntry), library: workspace.library, stagingDirectory: workspace.stagingDirectory
        )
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
                try KitOfficialInstaller.install(verifiedPackage, library: workspace.library, stagingDirectory: workspace.stagingDirectory)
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

    @Test func theDailyUpdateLeavesDeletedSameNamedAndChangedKitsAlone() async throws {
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
            library: workspace.library, stagingDirectory: workspace.stagingDirectory
        )
        #expect(workspace.library.officialKitsRemovedByUser().isEmpty)

        // Its files changed by the user: a newer version doesn't overwrite them.
        let changedScriptURL = workspace.library.directory.appendingPathComponent("linkedin/commands/count-invitations/run.js")
        try "return 0;\n".write(to: changedScriptURL, atomically: true, encoding: .utf8)
        let newerEntry = try Self.publishLinkedIn(version: "1.3", workspace: workspace, downloader: downloader)
        #expect(KitOfficialInstaller.status(of: newerEntry, library: workspace.library) == .updateAvailable(localSlug: "linkedin", addedVersion: "1.2"))
        #expect(KitRegistryUpdatePlanning.plannedChanges(for: [newerEntry], library: workspace.library).isEmpty)
        #expect(await registryUpdater.check() == KitRegistryUpdateReport())
        #expect(try String(contentsOf: changedScriptURL, encoding: .utf8) == "return 0;\n")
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
        let officialRecord = KitOfficialRecord(registrySlug: "linkedin", version: "1.2", packageSHA256: "", fingerprint: "", addedDate: Date(timeIntervalSince1970: 0))
        #expect(KitSettingsText.checkStatus(trust: .fromOfficialRegistry(officialRecord), isChecking: false).badge == "Official")
        #expect(OfficialKitsText.reportSentences(KitRegistryUpdateReport()) == "Nothing new.")
        #expect(OfficialKitsText.reportSentences(KitRegistryUpdateReport(addedKitNames: ["LinkedIn", "GitHub"], updatedKitNames: ["YouTube"]))
            == "Added LinkedIn, GitHub. Updated YouTube.")
        #expect(OfficialKitsText.reportSentences(KitRegistryUpdateReport(problems: ["Couldn't reach it.", "GitHub: too large"]))
            == "Couldn't reach it. (and 1 more)")
        #expect(KitSettingsText.sourceLabel(.official) == "Official, from elfhub's registry")
    }
}
