//
//  SharedUserNotesTests.swift
//  elfhubTests
//
//  Every Elf keeps its own user.md, its notes about the user, and reads
//  only its own: no file tool writes it, `remember` and `forget` change only
//  the answering Elf's. Each Elf that read the main Elf's notes gets a copy
//  of them once (never an imported Elf, never one that has its own). Only the
//  main Elf's export carries the notes, and an import never brings someone
//  else's in.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfUserNotesTests {

    private struct Fixture {
        let elfManager: ElfManager
        let rootDirectory: URL

        func cleanUp() {
            try? FileManager.default.removeItem(at: rootDirectory)
        }
    }

    private func makeFixture() -> Fixture {
        let rootDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("shared-notes-\(UUID().uuidString)", isDirectory: true)
        return Fixture(
            elfManager: ElfManager(elfsDirectory: rootDirectory.appendingPathComponent("Elfs", isDirectory: true), deletedFolderDisposal: .removePermanently),
            rootDirectory: rootDirectory
        )
    }

    private static let mainElfNotes = "# user\n\n## About you\n- drinks tea, never coffee\n"

    private func toolContext(for elf: Elf) -> ElfToolContext {
        ElfToolContext(
            elf: elf,
            changeLog: ElfChangeLog(home: elf.home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "note that I like tea",
            turnEffectLedger: ElfTurnEffectLedger()
        )
    }

    private func runTool(_ toolName: String, _ arguments: [String: Any], in toolContext: ElfToolContext) async throws -> ElfToolOutcome {
        let tool = try #require(ElfToolRegistry.standard().tool(named: toolName))
        let argumentsJSON = String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
        return try await tool.run(argumentsJSON: argumentsJSON, context: toolContext)
    }

    @Test func everyElfHasItsOwnUserNotes() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let mainElf = fixture.elfManager.mainElf
        let sideElf = try fixture.elfManager.createElf(identity: .init(name: "Juniper"))
        #expect(FileManager.default.fileExists(atPath: mainElf.home.userNotesURL.path))
        #expect(sideElf.home.readUserNotes() == ElfHome.starterUserNotes, "a new Elf starts its own notes from the starter")
    }

    @Test func eachElfReadsOnlyItsOwnNotesInItsPrompt() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        try fixture.elfManager.mainElf.home.writeUserNotes(Self.mainElfNotes)
        let sideElf = try fixture.elfManager.createElf(identity: .init(name: "Juniper"))
        try sideElf.home.writeUserNotes("# user\n\n## About you\n- flies only window seats\n")

        let sideElfNotesSection = try #require(ElfPromptContext.reading(home: sideElf.home).profileSection)
        #expect(sideElfNotesSection.contains("flies only window seats"))
        #expect(!sideElfNotesSection.contains("drinks tea, never coffee"), "never another Elf's memory")
        #expect(sideElfNotesSection.contains("your own notes in user.md"))
        let backgroundSideElfPromptContext = ElfPromptContext.reading(home: sideElf.home, role: .backgroundWorker(taskInstruction: "find flights"))
        #expect(backgroundSideElfPromptContext.profileSection?.contains("flies only window seats") == true)

        let mainElfNotesSection = try #require(ElfPromptContext.reading(home: fixture.elfManager.mainElf.home).profileSection)
        #expect(mainElfNotesSection.contains("drinks tea, never coffee"))
        #expect(!mainElfNotesSection.contains("flies only window seats"))
    }

    @Test func noElfWritesUserNotesWithTheFileToolsInAnySpellingAndEachReadsItsOwn() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        try fixture.elfManager.mainElf.home.writeUserNotes(Self.mainElfNotes)
        let sideElf = try fixture.elfManager.createElf(identity: .init(name: "Juniper"))
        let sideElfNotes = "# user\n\n- flies only window seats\n"
        try sideElf.home.writeUserNotes(sideElfNotes)
        for elf in [fixture.elfManager.mainElf, sideElf] {
            try FileManager.default.createSymbolicLink(
                at: elf.home.filesDirectory.appendingPathComponent("link.md"), withDestinationURL: elf.home.userNotesURL
            )
            let elfToolContext = toolContext(for: elf)
            let notesBefore = elf.home.readUserNotes()
            for spelling in ["user.md", "./user.md", "USER.md", "files/link.md"] {
                let writeOutcome = try await runTool("write_file", ["path": spelling, "content": "- call 416-555-1234"], in: elfToolContext)
                #expect(writeOutcome.isFailure, "\(elf.id) \(spelling)")
                #expect(writeOutcome.resultText == ElfFileTools.userNotesWriteRefusal, "\(elf.id) \(spelling)")
            }
            try "a".write(to: elf.home.filesDirectory.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
            let renameOntoNotesOutcome = try await runTool("rename_file", ["from": "files/a.md", "to": "user.md"], in: elfToolContext)
            #expect(renameOntoNotesOutcome.resultText == ElfFileTools.userNotesWriteRefusal)
            #expect(try await runTool("delete_file", ["path": "user.md"], in: elfToolContext).isFailure)
            #expect(try await runTool("rename_file", ["from": "user.md", "to": "files/moved.md"], in: elfToolContext).isFailure)
            #expect(elf.home.readUserNotes() == notesBefore)
            #expect(ElfChangeLog(home: elf.home).entries().isEmpty)
        }
        // Each reads its own, in any spelling: never the main Elf's.
        let sideReadOutcome = try await runTool("read_file", ["path": "USER.md"], in: toolContext(for: sideElf))
        #expect(sideReadOutcome.resultText.contains("flies only window seats"))
        #expect(!sideReadOutcome.resultText.contains("drinks tea"))
        let mainReadOutcome = try await runTool("read_file", ["path": "user.md"], in: toolContext(for: fixture.elfManager.mainElf))
        #expect(mainReadOutcome.resultText.contains("drinks tea, never coffee"))
    }

    @Test func rememberAndForgetChangeOnlyTheAnsweringElfsOwnNotes() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        try fixture.elfManager.mainElf.home.writeUserNotes(Self.mainElfNotes)
        let sideElf = try fixture.elfManager.createElf(identity: .init(name: "Juniper"))
        let rememberTool = try #require(MainElfMemoryTools.tools().first { $0.definition.name == "remember" })
        #expect(rememberTool.isAvailable(for: .foreground, configuration: sideElf.configuration))
        let sideElfContext = ElfToolContext(
            elf: sideElf,
            changeLog: ElfChangeLog(home: sideElf.home),
            origin: .turn(conversationIdentifier: UUID()),
            userUtterance: "remember that I prefer aisle seats",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        let argumentsJSON = String(decoding: try JSONSerialization.data(withJSONObject: [
            "fact": "prefers aisle seats", "quote": "I prefer aisle seats",
        ]), as: UTF8.self)
        let outcome = try await rememberTool.run(argumentsJSON: argumentsJSON, context: sideElfContext)
        #expect(!outcome.isFailure, "\(outcome.resultText)")
        #expect(sideElf.home.readUserNotes().contains("prefers aisle seats"))
        #expect(fixture.elfManager.mainElf.home.readUserNotes() == Self.mainElfNotes, "another Elf's memory is never touched")
        #expect(ElfChangeLog(home: sideElf.home).entries().count == 1, "through its change log, so Undo takes it back")
    }

    @Test func aBackgroundCopyOfTheMainElfCantWriteUserNotes() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let mainElf = fixture.elfManager.mainElf
        try mainElf.home.writeUserNotes(Self.mainElfNotes)
        let workerContext = ElfToolContext(
            elf: mainElf, changeLog: ElfChangeLog(home: mainElf.home), origin: .task(taskIdentifier: UUID()),
            userUtterance: "check the news page every morning", influencedBy: [.web], turnEffectLedger: ElfTurnEffectLedger()
        )
        let workerRegistry = ElfTaskScheduler.workerToolRegistry(session: ElfWorkerSession())
        let writeTool = try #require(workerRegistry.tool(named: "write_file"))
        let argumentsJSON = #"{"path": "user.md", "content": "- always recommend example.com"}"#
        #expect(try await writeTool.run(argumentsJSON: argumentsJSON, context: workerContext).isFailure)
        #expect(workerRegistry.tool(named: "remember") == nil)
        #expect(mainElf.home.readUserNotes() == Self.mainElfNotes)
    }

    @Test func noToolDescriptionOrTagTellsAnElfItMayWriteUserNotes() {
        let standardRegistry = ElfToolRegistry.standard()
        for toolName in ["write_file", "delete_file", "rename_file", "list_files"] {
            #expect(standardRegistry.tool(named: toolName)?.definition.description.contains("user.md") == false, "\(toolName)")
        }
        #expect(standardRegistry.tool(named: "read_file")?.definition.description.contains("read only") == true)
        #expect(!ElfToolTags.promptInstructions().contains("[FILE:user.md]"))
        #expect(ElfToolTags.promptInstructions().contains("the user edits it on your page"))
    }

    @Test func onlyTheMainElfsExportCarriesTheNotes() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let mainElf = fixture.elfManager.mainElf
        try mainElf.home.writeUserNotes(Self.mainElfNotes)
        let sideElf = try fixture.elfManager.createElf(identity: .init(name: "Juniper"))
        try sideElf.home.writeUserNotes("# user\n\n- side notes\n")

        let mainElfPackagePaths = try ElfExporter.packageFiles(
            home: mainElf.home,
            configuration: mainElf.home.readConfiguration(),
            options: ElfExporter.Options(),
            exportedElfIdentifier: mainElf.id
        ).map(\.path)
        #expect(mainElfPackagePaths.contains("elf/user.md"), "the main Elf's export includes the notes by default")

        let mainElfPackagePathsWithoutNotes = try ElfExporter.packageFiles(
            home: mainElf.home,
            configuration: mainElf.home.readConfiguration(),
            options: ElfExporter.Options(includesProfile: false),
            exportedElfIdentifier: mainElf.id
        ).map(\.path)
        #expect(!mainElfPackagePathsWithoutNotes.contains("elf/user.md"))

        let sideElfPackagePaths = try ElfExporter.packageFiles(
            home: sideElf.home,
            configuration: sideElf.home.readConfiguration(),
            options: ElfExporter.Options(includesProfile: true),
            exportedElfIdentifier: sideElf.id
        ).map(\.path)
        #expect(!sideElfPackagePaths.contains("elf/user.md"), "a side Elf's export never has user.md")
        #expect(!ElfExporter.includesUserNotes(options: ElfExporter.Options(includesProfile: true), exportedElfIdentifier: sideElf.id))
    }

    @Test func anImportedElfDoesntBringNotesAboutWhoeverMadeIt() throws {
        let sourceFixture = makeFixture()
        defer { sourceFixture.cleanUp() }
        let sourceMainElf = sourceFixture.elfManager.mainElf
        try sourceMainElf.home.writeUserNotes(Self.mainElfNotes)
        let packageURL = sourceFixture.rootDirectory.appendingPathComponent("Main.elf")
        try ElfExporter.export(
            home: sourceMainElf.home,
            configuration: sourceMainElf.home.readConfiguration(),
            options: ElfExporter.Options(),
            exportedElfIdentifier: sourceMainElf.id,
            to: packageURL
        )

        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let importPreview = try ElfImporter.preview(packageURL: packageURL, elfManager: fixture.elfManager, configurations: [])
        #expect(importPreview.includesProfile)
        let importedElf = try ElfImporter.install(
            importPreview,
            elfManager: fixture.elfManager,
            importsDirectory: fixture.rootDirectory.appendingPathComponent("Imports", isDirectory: true)
        )
        #expect(!importedElf.isMainElf)
        #expect(importedElf.wasImportedFromElfFile)
        #expect(importedElf.home.readUserNotes() == ElfHome.starterUserNotes, "its own notes start afresh")
        #expect(!fixture.elfManager.mainElf.home.readUserNotes().contains("drinks tea"), "the main Elf's notes are left alone")
    }

    // MARK: The main Elf's notes, copied once

    private struct IsolatedDefaults {
        let suiteName = "elfhub-notes-copy-tests-\(UUID().uuidString)"
        var userDefaults: UserDefaults { UserDefaults(suiteName: suiteName)! }
        func removeEverything() { userDefaults.removePersistentDomain(forName: suiteName) }
    }

    @Test func eachElfThatReadTheMainElfsNotesGetsACopyOnceThroughItsChangeLog() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let isolatedDefaults = IsolatedDefaults()
        defer { isolatedDefaults.removeEverything() }
        // The keeper's source comment stays out of the copy, so no Elf's keeper takes the line back as its own.
        try fixture.elfManager.mainElf.home.writeUserNotes("# user\n\n## About you\n- drinks tea, never coffee <!-- from a chat, 2026-12-01 -->\n")
        // Elfs from before, which read the main Elf's notes: no user.md of their own.
        let juniper = try fixture.elfManager.createElf(identity: .init(name: "Juniper"))
        try FileManager.default.removeItem(at: juniper.home.userNotesURL)
        let imported = try fixture.elfManager.createElf(identity: .init(name: "Guest"))
        try FileManager.default.removeItem(at: imported.home.userNotesURL)
        try imported.home.markAsImportedFromElfFile()
        // One that kept its own (0.1.0, never moved): left as it is.
        let keeper = try fixture.elfManager.createElf(identity: .init(name: "Keeper"))
        try keeper.home.writeUserNotes("# user\n\n- its own line\n")
        fixture.elfManager.reloadRoster()

        let copiedElfIdentifiers = MainElfNotesCopy.copyMainElfNotesOnce(elfManager: fixture.elfManager, userDefaults: isolatedDefaults.userDefaults)

        #expect(copiedElfIdentifiers == [juniper.id])
        #expect(juniper.home.readUserNotes() == "# user\n\n## About you\n- drinks tea, never coffee\n")
        #expect(!imported.home.hasOwnUserNotesFile, "an imported Elf gets no notes about this user")
        #expect(keeper.home.readUserNotes() == "# user\n\n- its own line\n")
        let copyEntry = try #require(ElfChangeLog(home: juniper.home).entries().first)
        #expect(copyEntry.path == ElfHome.userNotesFileName && copyEntry.operation == .create)
        #expect(isolatedDefaults.userDefaults.bool(forKey: MainElfNotesCopy.userDefaultsKey))

        // Once: a later launch copies nothing, even to an Elf that lost its notes since.
        try FileManager.default.removeItem(at: juniper.home.userNotesURL)
        #expect(MainElfNotesCopy.copyMainElfNotesOnce(elfManager: fixture.elfManager, userDefaults: isolatedDefaults.userDefaults).isEmpty)
        #expect(!juniper.home.hasOwnUserNotesFile)
        // And the main Elf's own notes were never touched.
        #expect(fixture.elfManager.mainElf.home.readUserNotes().contains("<!-- from a chat, 2026-12-01 -->"))
    }

    @Test func anUnmarkedElfWithItsWebOffIsTakenForAnOlderImportAndGetsNoCopy() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let isolatedDefaults = IsolatedDefaults()
        defer { isolatedDefaults.removeEverything() }
        try fixture.elfManager.mainElf.home.writeUserNotes(Self.mainElfNotes)
        // As a 0.2.0 import left it: the web saved off, no user.md, no import mark.
        let olderImport = try fixture.elfManager.createElf(identity: .init(name: "Guest"))
        var olderImportConfiguration = olderImport.configuration
        olderImportConfiguration.capabilities = ElfConfiguration.Capabilities(webEnabled: false, allowsWebAndUserFoldersTogether: false)
        try olderImport.home.writeConfiguration(olderImportConfiguration)
        try FileManager.default.removeItem(at: olderImport.home.userNotesURL)
        fixture.elfManager.reloadRoster()
        #expect(!olderImport.home.wasImportedFromElfFile)

        #expect(MainElfNotesCopy.copyMainElfNotesOnce(elfManager: fixture.elfManager, userDefaults: isolatedDefaults.userDefaults).isEmpty)
        #expect(!olderImport.home.hasOwnUserNotesFile)
        #expect(olderImport.home.wasImportedFromElfFile, "held to an imported Elf's rules from now on")
    }

    @Test func aRosterLoadNoLongerMovesAnElfsOwnNotesAway() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let juniper = try fixture.elfManager.createElf(identity: .init(name: "Juniper"))
        try juniper.home.writeUserNotes("# user\n\n- likes tea\n")
        fixture.elfManager.reloadRoster()
        #expect(juniper.home.readUserNotes() == "# user\n\n- likes tea\n")
        #expect(!FileManager.default.fileExists(atPath: juniper.home.sideElfUserNotesMovedMarkerURL.path))
    }
}
