//
//  SharedUserNotesTests.swift
//  elfhubTests
//
//  Only the main Elf keeps user.md, the notes about the user; every side
//  Elf reads the main Elf's copy and can't change it. A side Elf's export
//  never carries the notes, an import never brings someone else's in, and
//  the main Elf's export includes them unless the user leaves them out.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct SharedUserNotesTests {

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

    @Test func onlyTheMainElfHasUserNotes() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let mainElf = fixture.elfManager.mainElf
        let sideElf = try fixture.elfManager.createElf(identity: .init(name: "Juniper"))

        #expect(FileManager.default.fileExists(atPath: mainElf.home.userNotesURL.path))
        #expect(!FileManager.default.fileExists(atPath: sideElf.home.userNotesURL.path), "a new side Elf gets no user.md")
        #expect(sideElf.home.mainElfHomeBesideThis == mainElf.home)
        #expect(mainElf.isMainElf)
        #expect(!sideElf.isMainElf)
    }

    @Test func sideElfsReadTheMainElfsNotesInTheirPrompt() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        try fixture.elfManager.mainElf.home.writeUserNotes(Self.mainElfNotes)
        let sideElf = try fixture.elfManager.createElf(identity: .init(name: "Juniper"))

        let sideElfPromptContext = ElfPromptContext.reading(home: sideElf.home, role: .sideElfForeground, isMainElf: false)
        #expect(sideElfPromptContext.userNotesAreSharedByTheMainElf)
        let sideElfNotesSection = try #require(sideElfPromptContext.profileSection)
        #expect(sideElfNotesSection.contains("drinks tea, never coffee"))
        #expect(sideElfNotesSection.contains("can't change them"))

        let backgroundSideElfPromptContext = ElfPromptContext.reading(home: sideElf.home, role: .backgroundWorker(taskInstruction: "find flights"), isMainElf: false)
        #expect(backgroundSideElfPromptContext.profileSection?.contains("drinks tea, never coffee") == true)

        let mainElfPromptContext = ElfPromptContext.reading(home: fixture.elfManager.mainElf.home)
        #expect(!mainElfPromptContext.userNotesAreSharedByTheMainElf)
        #expect(mainElfPromptContext.profileSection?.contains("your own notes in user.md") == true)
    }

    @Test func aSideElfCantWriteUserNotesButReadsTheMainElfs() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        try fixture.elfManager.mainElf.home.writeUserNotes(Self.mainElfNotes)
        let sideElf = try fixture.elfManager.createElf(identity: .init(name: "Juniper"))
        let sideElfToolContext = toolContext(for: sideElf)

        let writeOutcome = try await runTool("write_file", ["path": "user.md", "content": "- likes coffee"], in: sideElfToolContext)
        #expect(writeOutcome.isFailure)
        #expect(writeOutcome.resultText.contains("main Elf"))
        #expect(!FileManager.default.fileExists(atPath: sideElf.home.userNotesURL.path))
        #expect(fixture.elfManager.mainElf.home.readUserNotes() == Self.mainElfNotes)

        let readOutcome = try await runTool("read_file", ["path": "user.md"], in: sideElfToolContext)
        #expect(!readOutcome.isFailure)
        #expect(readOutcome.resultText.contains("drinks tea, never coffee"))

        let mainElfWriteOutcome = try await runTool("write_file", ["path": "user.md", "content": "# user\n\n- likes tea\n"], in: toolContext(for: fixture.elfManager.mainElf))
        #expect(!mainElfWriteOutcome.isFailure, "the main Elf still keeps the notes")
    }

    @Test func modelsWithoutToolsAreToldOnlyTheMainElfWritesUserNotes() {
        #expect(ElfToolTags.promptInstructions(mayWriteUserNotes: true).contains("[FILE:user.md]"))
        #expect(!ElfToolTags.promptInstructions(mayWriteUserNotes: false).contains("[FILE:user.md]"))
    }

    @Test func onlyTheMainElfsExportCarriesTheNotes() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let mainElf = fixture.elfManager.mainElf
        try mainElf.home.writeUserNotes(Self.mainElfNotes)
        let sideElf = try fixture.elfManager.createElf(identity: .init(name: "Juniper"))
        // A side Elf from an older build may still have a user.md of its own.
        try sideElf.home.writeUserNotes("# user\n\n- old side notes\n")

        let mainElfPackagePaths = try ElfExporter.packageFiles(
            home: mainElf.home,
            configuration: mainElf.home.readConfiguration(),
            options: ElfExporter.Options(),
            chats: [],
            exportedElfIdentifier: mainElf.id
        ).map(\.path)
        #expect(mainElfPackagePaths.contains("elf/user.md"), "the main Elf's export includes the notes by default")

        let mainElfPackagePathsWithoutNotes = try ElfExporter.packageFiles(
            home: mainElf.home,
            configuration: mainElf.home.readConfiguration(),
            options: ElfExporter.Options(includesProfile: false),
            chats: [],
            exportedElfIdentifier: mainElf.id
        ).map(\.path)
        #expect(!mainElfPackagePathsWithoutNotes.contains("elf/user.md"))

        let sideElfPackagePaths = try ElfExporter.packageFiles(
            home: sideElf.home,
            configuration: sideElf.home.readConfiguration(),
            options: ElfExporter.Options(includesProfile: true),
            chats: [],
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
            chats: [],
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
            importsDirectory: fixture.rootDirectory.appendingPathComponent("Imports", isDirectory: true),
            onImportedChat: { _ in }
        )
        #expect(!importedElf.isMainElf)
        #expect(!FileManager.default.fileExists(atPath: importedElf.home.userNotesURL.path))
        #expect(!fixture.elfManager.mainElf.home.readUserNotes().contains("drinks tea"), "the main Elf's notes are left alone")
    }
}
