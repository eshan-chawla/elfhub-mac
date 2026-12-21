//
//  KitTests.swift
//  elfhubTests
//
//  Kits: KIT.md and COMMAND.md as read and written, command references,
//  the Kits folder (KitLibrary: reading, path safety, built-in installs,
//  run counts — always a throwaway folder), the built-in Chrome kit, and
//  the kits' index in the prompt.
//

import Foundation
import Testing
@testable import elfhub

struct KitTests {

    private static func makeTemporaryLibrary() -> (library: KitLibrary, cleanUp: () -> Void) {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kits-\(UUID().uuidString)", isDirectory: true)
        let library = KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true))
        return (library, { try? FileManager.default.removeItem(at: rootURL) })
    }

    private static func write(_ text: String, to relativePath: String, in library: KitLibrary) throws {
        let fileURL = library.directory.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    private static let sampleCommandMarkdown = """
    ---
    name: Post an update
    description: Posts a short update.
    kind: page
    inputs: |
      text: what to post
      visibility: optional who sees it
    done_when: the post shows on the profile
    timeout: 9000
    ---

    Use the composer at the top of the feed.
    """

    // MARK: Files

    @Test func aCommandReadsItsKindInputsAndLimits() throws {
        let command = try #require(KitCommand.parse(slug: "post-update", commandMarkdown: Self.sampleCommandMarkdown))
        #expect(command.name == "Post an update")
        #expect(command.kind == .page)
        #expect(command.inputs == [
            KitCommandInput(name: "text", description: "what to post"),
            KitCommandInput(name: "visibility", description: "optional who sees it"),
        ])
        #expect(command.inputs[1].isOptional)
        #expect(!command.inputs[0].isOptional)
        #expect(command.doneWhen == "the post shows on the profile")
        // A timeout is held to five minutes, whatever the file says.
        #expect(command.timeoutInSeconds == KitCommand.maximumTimeoutInSeconds)
        #expect(command.body == "Use the composer at the top of the feed.")
        #expect(command.signatureForIndex == "post-update(text, visibility?)")
        #expect(command.inputs[0].environmentVariableName == "ELFHUB_INPUT_TEXT")
    }

    @Test func aCommandWithoutAKnownKindIsNeverRead() {
        #expect(KitCommand.parse(slug: "x", commandMarkdown: "---\nname: X\n---\nbody") == nil)
        #expect(KitCommand.parse(slug: "x", commandMarkdown: "---\nname: X\nkind: teleport\n---\nbody") == nil)
    }

    @Test func aCommandAndAKitSurviveWritingAndReadingBack() throws {
        let command = try #require(KitCommand.parse(slug: "post-update", commandMarkdown: Self.sampleCommandMarkdown))
        #expect(KitCommand.parse(slug: "post-update", commandMarkdown: command.markdown) == command)

        let kit = Kit(
            slug: "linkedin", name: "LinkedIn", description: "Posting: and messaging on LinkedIn.",
            applicationBundleIdentifiers: ["com.google.Chrome"], websiteHosts: ["linkedin.com", "www.linkedin.com"],
            version: "2", author: "an Elf", source: .madeByElf, formatVersion: 1, notes: "Signed in as the user.",
            commands: [command]
        )
        #expect(Kit.parse(slug: "linkedin", kitMarkdown: kit.markdown, commands: [command]) == kit)
    }

    @Test func aKitThatDoesntSayWhereItCameFromIsTreatedAsThirdParty() {
        let kit = Kit.parse(slug: "mystery", kitMarkdown: "---\nname: Mystery\n---\n", commands: [])
        #expect(kit.source == .thirdParty)
    }

    @Test func aCommandReferenceIsTwoSlugsAndNeverAPath() {
        #expect(KitCommandReference("chrome/load-extension")?.description == "chrome/load-extension")
        #expect(KitCommandReference("chrome") == nil)
        #expect(KitCommandReference("../load-extension") == nil)
        #expect(KitCommandReference("chrome/../../x") == nil)
        #expect(KitCommandReference("Chrome/Load") == nil)
        #expect(KitCommandReference("chrome/-x") == nil)
    }

    // MARK: The folder

    @Test func theLibraryReadsKitsWithTheirCommandsAndSkipsWhatItCantRead() throws {
        let (library, cleanUp) = Self.makeTemporaryLibrary()
        defer { cleanUp() }
        try Self.write("---\nname: LinkedIn\ndescription: Posting.\nsource: made-by-elf\n---\n", to: "linkedin/KIT.md", in: library)
        try Self.write(Self.sampleCommandMarkdown, to: "linkedin/commands/post-update/COMMAND.md", in: library)
        try Self.write("---\nname: Broken\n---\n", to: "linkedin/commands/broken/COMMAND.md", in: library)
        try Self.write("no kit file here", to: "not-a-kit/notes.txt", in: library)
        try Self.write("---\nname: Hidden\n---\n", to: ".hidden/KIT.md", in: library)

        let kits = library.readKits()
        #expect(kits.map(\.slug) == ["linkedin"])
        #expect(kits.first?.commands.map(\.slug) == ["post-update"])
        let reference = try #require(KitCommandReference("linkedin/post-update"))
        #expect(library.command(reference)?.command.kind == .page)
        #expect(library.command(try #require(KitCommandReference("linkedin/broken"))) == nil)
    }

    @Test func pathsNeverLeaveTheKitsFolder() throws {
        let (library, cleanUp) = Self.makeTemporaryLibrary()
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: library.directory, withIntermediateDirectories: true)
        #expect(throws: KitLibraryError.self) { try library.resolvedURLInsideLibrary("/etc/passwd") }
        #expect(throws: KitLibraryError.self) { try library.resolvedURLInsideLibrary("../Elfs/main/soul.md") }
        #expect(throws: KitLibraryError.self) { try library.resolvedURLInsideLibrary("~/Desktop") }
        // A symlink pointing out of the folder is outside too.
        try FileManager.default.createSymbolicLink(
            at: library.directory.appendingPathComponent("escape"),
            withDestinationURL: FileManager.default.temporaryDirectory
        )
        #expect(throws: KitLibraryError.self) { try library.resolvedURLInsideLibrary("escape/file.txt") }
        #expect(try library.resolvedURLInsideLibrary("chrome/KIT.md").lastPathComponent == "KIT.md")
    }

    @Test func builtInKitsAreWrittenAndRefreshedButNeverOverAKitThatIsntBuiltIn() throws {
        let (library, cleanUp) = Self.makeTemporaryLibrary()
        defer { cleanUp() }
        try library.installBuiltInKits(BuiltInKits.all)
        let chromeKit = try #require(library.readKit(slug: "chrome"))
        #expect(chromeKit.source == .builtIn)

        // A changed built-in file is put back.
        try Self.write("echo changed", to: "chrome/commands/load-extension/run.sh", in: library)
        try library.installBuiltInKits(BuiltInKits.all)
        let scriptURL = library.directory.appendingPathComponent("chrome/commands/load-extension/run.sh")
        #expect(try String(contentsOf: scriptURL, encoding: .utf8) == BuiltInKits.chromeLoadExtensionScript)

        // The user's own kit with the same name stays as it is.
        let (otherLibrary, otherCleanUp) = Self.makeTemporaryLibrary()
        defer { otherCleanUp() }
        let usersKitMarkdown = "---\nname: My Chrome\nsource: made-by-elf\n---\n"
        try Self.write(usersKitMarkdown, to: "chrome/KIT.md", in: otherLibrary)
        try otherLibrary.installBuiltInKits(BuiltInKits.all)
        #expect(try String(contentsOf: otherLibrary.directory.appendingPathComponent("chrome/KIT.md"), encoding: .utf8) == usersKitMarkdown)
        #expect(!FileManager.default.fileExists(atPath: otherLibrary.directory.appendingPathComponent("chrome/commands").path))
    }

    @Test func runsAreCountedAndACommandIsProvenAfterThreeSuccesses() throws {
        let (library, cleanUp) = Self.makeTemporaryLibrary()
        defer { cleanUp() }
        try library.installBuiltInKits(BuiltInKits.all)
        let reference = BuiltInKits.chromeLoadExtensionReference
        library.recordRun(of: reference, succeeded: false)
        for _ in 0..<3 { library.recordRun(of: reference, succeeded: true) }
        let stats = try #require(library.runStats(forKitSlug: "chrome")["load-extension"])
        #expect(stats.successfulRuns == 3)
        #expect(stats.failedRuns == 1)
        #expect(stats.isProven)
    }

    @Test func restoringOneCommandLeavesTheRestOfTheKitAsItIs() throws {
        let (library, cleanUp) = Self.makeTemporaryLibrary()
        defer { cleanUp() }
        let stagingDirectory = library.directory.deletingLastPathComponent().appendingPathComponent("Imports", isDirectory: true)
        func text(_ relativePath: String) -> String? { try? String(contentsOf: library.directory.appendingPathComponent(relativePath), encoding: .utf8) }
        try Self.write("---\nname: Notes\n---\n", to: "notes/KIT.md", in: library)
        try Self.write("echo one\n", to: "notes/commands/save/run.sh", in: library)
        try Self.write("echo other\n", to: "notes/commands/other/run.sh", in: library)
        try Self.write("{\"before\": true}\n", to: "notes/.audit.json", in: library)
        let backupURL = try #require(try library.backUpCommand(slug: "save", inKitSlug: "notes", into: stagingDirectory))
        #expect(!FileManager.default.fileExists(atPath: backupURL.appendingPathComponent("commands/other").path))

        // This save's changes, and another save's in the meantime.
        try Self.write("echo two\n", to: "notes/commands/save/run.sh", in: library)
        try Self.write("left behind\n", to: "notes/commands/save/extra.txt", in: library)
        try Self.write("---\nname: Notes\nsites: example.com\n---\n", to: "notes/KIT.md", in: library)
        try Self.write("echo other two\n", to: "notes/commands/other/run.sh", in: library)
        try Self.write("echo third\n", to: "notes/commands/third/run.sh", in: library)
        try Self.write("{\"before\": false}\n", to: "notes/.audit.json", in: library)

        try library.restoreCommand(slug: "save", inKitSlug: "notes", fromBackup: backupURL, restoringKitDescriptionFiles: true)
        #expect(text("notes/commands/save/run.sh") == "echo one\n")
        #expect(text("notes/commands/save/extra.txt") == nil)
        #expect(text("notes/KIT.md") == "---\nname: Notes\n---\n")
        #expect(text("notes/.audit.json") == "{\"before\": true}\n")
        #expect(text("notes/commands/other/run.sh") == "echo other two\n")
        #expect(text("notes/commands/third/run.sh") == "echo third\n")
        #expect(!FileManager.default.fileExists(atPath: backupURL.path))
    }

    @Test func restoringACommandThatWasNewRemovesOnlyIt() throws {
        let (library, cleanUp) = Self.makeTemporaryLibrary()
        defer { cleanUp() }
        let stagingDirectory = library.directory.deletingLastPathComponent().appendingPathComponent("Imports", isDirectory: true)
        try Self.write("---\nname: Notes\n---\n", to: "notes/KIT.md", in: library)
        try Self.write("echo other\n", to: "notes/commands/other/run.sh", in: library)
        func exists(_ relativePath: String) -> Bool { FileManager.default.fileExists(atPath: library.directory.appendingPathComponent(relativePath).path) }
        let backupURL = try library.backUpCommand(slug: "fresh", inKitSlug: "notes", into: stagingDirectory)
        try Self.write("echo fresh\n", to: "notes/commands/fresh/run.sh", in: library)
        try Self.write("---\nname: Edited by the user meanwhile\n---\n", to: "notes/KIT.md", in: library)
        try library.restoreCommand(slug: "fresh", inKitSlug: "notes", fromBackup: backupURL, restoringKitDescriptionFiles: false)
        #expect(!exists("notes/commands/fresh") && exists("notes/commands/other/run.sh"))
        #expect(try String(contentsOf: library.directory.appendingPathComponent("notes/KIT.md"), encoding: .utf8).contains("Edited by the user"))

        // A kit that was new has no backup: it goes when its last command does, and stays while another is there.
        #expect(try library.backUpCommand(slug: "first", inKitSlug: "brand-new", into: stagingDirectory) == nil)
        try Self.write("---\nname: Brand new\n---\n", to: "brand-new/KIT.md", in: library)
        try Self.write("echo first\n", to: "brand-new/commands/first/run.sh", in: library)
        try Self.write("echo second\n", to: "brand-new/commands/second/run.sh", in: library)
        try library.restoreCommand(slug: "first", inKitSlug: "brand-new", fromBackup: nil, restoringKitDescriptionFiles: true)
        #expect(exists("brand-new/commands/second/run.sh") && exists("brand-new/KIT.md"))
        try library.restoreCommand(slug: "second", inKitSlug: "brand-new", fromBackup: nil, restoringKitDescriptionFiles: true)
        #expect(!exists("brand-new"))
    }

    @Test func aRestoreThatFailsPutsTheCurrentCommandBackAndLeavesNothingBehind() throws {
        let (library, cleanUp) = Self.makeTemporaryLibrary()
        defer { cleanUp() }
        let stagingDirectory = library.directory.deletingLastPathComponent().appendingPathComponent("Imports", isDirectory: true)
        try Self.write("---\nname: Notes\n---\n", to: "notes/KIT.md", in: library)
        try Self.write("echo one\n", to: "notes/commands/save/run.sh", in: library)
        let backupURL = try #require(try library.backUpCommand(slug: "save", inKitSlug: "notes", into: stagingDirectory))
        try Self.write("echo two\n", to: "notes/commands/save/run.sh", in: library)

        // A file the copy can't read makes the copy into place fail.
        let unreadableURL = backupURL.appendingPathComponent("commands/save/run.sh")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadableURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadableURL.path) }
        #expect(throws: (any Error).self) {
            try library.restoreCommand(slug: "save", inKitSlug: "notes", fromBackup: backupURL, restoringKitDescriptionFiles: false)
        }
        #expect(try String(contentsOf: library.directory.appendingPathComponent("notes/commands/save/run.sh"), encoding: .utf8) == "echo two\n")
        let libraryEntryNames = try FileManager.default.contentsOfDirectory(atPath: library.directory.path)
        #expect(libraryEntryNames == ["notes"])
        #expect(FileManager.default.fileExists(atPath: backupURL.path))
    }

    @Test func aRestoreThatStoppedPartWayCanBeRunAgainWithTheSameBackup() throws {
        let (library, cleanUp) = Self.makeTemporaryLibrary()
        defer { cleanUp() }
        let stagingDirectory = library.directory.deletingLastPathComponent().appendingPathComponent("Imports", isDirectory: true)
        func text(_ relativePath: String) -> String? { try? String(contentsOf: library.directory.appendingPathComponent(relativePath), encoding: .utf8) }
        try Self.write("---\nname: Notes\n---\n", to: "notes/KIT.md", in: library)
        try Self.write("echo one\n", to: "notes/commands/save/run.sh", in: library)
        try Self.write("audit one\n", to: "notes/.audit.json", in: library)
        let backupURL = try #require(try library.backUpCommand(slug: "save", inKitSlug: "notes", into: stagingDirectory))
        try Self.write("echo two\n", to: "notes/commands/save/run.sh", in: library)
        try Self.write("audit two\n", to: "notes/.audit.json", in: library)

        // The command's folder is put back, then the .audit.json step fails.
        let unreadableURL = backupURL.appendingPathComponent(".audit.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadableURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadableURL.path) }
        #expect(throws: (any Error).self) {
            try library.restoreCommand(slug: "save", inKitSlug: "notes", fromBackup: backupURL, restoringKitDescriptionFiles: true)
        }
        #expect(text("notes/commands/save/run.sh") == "echo one\n")
        #expect(text("notes/.audit.json") == "audit two\n")

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadableURL.path)
        try library.restoreCommand(slug: "save", inKitSlug: "notes", fromBackup: backupURL, restoringKitDescriptionFiles: true)
        #expect(text("notes/commands/save/run.sh") == "echo one\n")
        #expect(text("notes/.audit.json") == "audit one\n")
        #expect(!FileManager.default.fileExists(atPath: backupURL.path))
    }

    @Test func aKitThatWasNewStaysWhenItHoldsAFileOfTheUsers() throws {
        let (library, cleanUp) = Self.makeTemporaryLibrary()
        defer { cleanUp() }
        func exists(_ relativePath: String) -> Bool { FileManager.default.fileExists(atPath: library.directory.appendingPathComponent(relativePath).path) }
        try Self.write("---\nname: Brand new\n---\n", to: "brand-new/KIT.md", in: library)
        try Self.write("echo first\n", to: "brand-new/commands/first/run.sh", in: library)
        try Self.write("my notes\n", to: "brand-new/README.md", in: library)
        try Self.write("{}\n", to: "brand-new/.stats.json", in: library)
        try library.restoreCommand(slug: "first", inKitSlug: "brand-new", fromBackup: nil, restoringKitDescriptionFiles: true)
        #expect(!exists("brand-new/commands/first"))
        #expect(exists("brand-new/README.md") && exists("brand-new/KIT.md"))
    }

    @Test func restoringOneCommandFromAWholeKitBackupLeavesTheRestOfTheKitAsItIs() throws {
        let (library, cleanUp) = Self.makeTemporaryLibrary()
        defer { cleanUp() }
        let stagingDirectory = library.directory.deletingLastPathComponent().appendingPathComponent("Imports", isDirectory: true)
        func text(_ relativePath: String) -> String? { try? String(contentsOf: library.directory.appendingPathComponent(relativePath), encoding: .utf8) }
        try Self.write("---\nname: Notes\n---\n", to: "notes/KIT.md", in: library)
        try Self.write("echo one\n", to: "notes/commands/save/run.sh", in: library)
        try Self.write("echo other\n", to: "notes/commands/other/run.sh", in: library)
        let wholeKitBackupURL = try #require(try library.backUpKit(slug: "notes", into: stagingDirectory))
        try Self.write("echo two\n", to: "notes/commands/save/run.sh", in: library)
        try Self.write("echo other two\n", to: "notes/commands/other/run.sh", in: library)
        try library.restoreCommand(slug: "save", inKitSlug: "notes", fromBackup: wholeKitBackupURL, restoringKitDescriptionFiles: false)
        #expect(text("notes/commands/save/run.sh") == "echo one\n")
        #expect(text("notes/commands/other/run.sh") == "echo other two\n")
    }

    // MARK: The built-in Chrome kit

    @Test func theChromeKitsLoadExtensionCommandIsAScreenCommandByDomIds() throws {
        let command = try #require(KitCommand.parse(slug: "load-extension", commandMarkdown: BuiltInKits.chromeLoadExtensionCommandMarkdown))
        #expect(command.kind == .screen)
        #expect(command.inputs.map(\.name) == ["browser"])
        #expect(command.inputs.map(\.isOptional) == [true])
        let kit = Kit.parse(slug: "chrome", kitMarkdown: BuiltInKits.chromeKitMarkdown, commands: [command])
        #expect(kit.applicationBundleIdentifiers.contains("com.brave.Browser"))
        // Its KIT.md's `source: built-in` alone makes nothing built-in: KitLibrary's records do (see KitSpecFormatTests).
        #expect(Kit.markdownSaysBuiltIn(BuiltInKits.chromeKitMarkdown))
        #expect(kit.source == .thirdParty)
        // The page's controls by DOM id, never by English title; the picker
        // confirmed with Return, never by its button's name.
        let script = BuiltInKits.chromeLoadExtensionScript
        #expect(script.contains("--dom-id devMode"))
        #expect(script.contains("--dom-id loadUnpacked"))
        #expect(!script.contains("--title"))
        #expect(script.contains("check browser-extension-connected"))
        #expect(script.contains("ELFHUB_EXTENSION_FOLDER") && !script.contains("ELFHUB_INPUT_FOLDER"))
    }

    // MARK: The prompt

    @Test func theKitsIndexListsEachKitWithItsCommandsAfterTheSkills() throws {
        let command = try #require(KitCommand.parse(slug: "load-extension", commandMarkdown: BuiltInKits.chromeLoadExtensionCommandMarkdown))
        var context = ElfPromptContext.starter
        context.skills = [ElfSkill(slug: "deploy", name: "deploy", description: "ship it", body: "")]
        context.kits = [Kit.parse(slug: "chrome", kitMarkdown: BuiltInKits.chromeKitMarkdown, commands: [command])]
        let kitsSection = try #require(context.kitsSection)
        #expect(kitsSection.contains("- chrome (Set up Chromium browsers"))
        #expect(kitsSection.contains("load-extension(browser?)"))

        let sections = context.promptSections
        let skillsIndex = try #require(sections.firstIndex { $0.hasPrefix("skills you've learned") })
        let kitsIndex = try #require(sections.firstIndex { $0.hasPrefix("your kits") })
        #expect(kitsIndex == skillsIndex + 1)
        // The app's own rules stay last.
        #expect(sections.last == ElfPromptContext.screenContentSafetyRule)
    }

    @Test func kitsWithoutCommandsAreLeftOutAndTheIndexKeepsToItsBudget() {
        var context = ElfPromptContext.starter
        context.kits = [Kit.parse(slug: "empty", kitMarkdown: "---\nname: Empty\n---\n", commands: [])]
        #expect(context.kitsSection == nil)

        let longCommand = KitCommand(
            slug: "do-it", name: "Do it", description: "", kind: .terminal, inputs: [], outputs: "", doneWhen: "",
            timeoutInSeconds: 60, body: ""
        )
        context.kits = (0..<200).map { kitNumber in
            Kit(
                slug: "kit-\(kitNumber)", name: "Kit \(kitNumber)", description: String(repeating: "x", count: 60),
                applicationBundleIdentifiers: [], websiteHosts: [], version: "", author: "", source: .madeByElf,
                formatVersion: 1, notes: "", commands: [longCommand]
            )
        }
        let kitsSection = context.kitsSection ?? ""
        #expect(kitsSection.contains("more kits — call kit with a kit's name"))
        #expect(kitsSection.count < ElfPromptContext.kitsIndexCharacterBudget + 600)
    }

    @Test func anInputLineWithoutANameIsSkippedAndNeverCrashes() {
        #expect(KitCommand.inputs(fromFrontmatterValue: ":").isEmpty)
        #expect(KitCommand.inputs(fromFrontmatterValue: "::").isEmpty)
        #expect(KitCommand.inputs(fromFrontmatterValue: ": text").isEmpty)
        #expect(KitCommand.inputs(fromFrontmatterValue: "folder: where\n:\nbrowser").map(\.name) == ["folder", "browser"])
        #expect(KitCommand.inputs(fromFrontmatterValue: "url: https://example.com/a:b")
            == [KitCommandInput(name: "url", description: "https://example.com/a:b")])
        let command = KitCommand.parse(slug: "x", commandMarkdown: "---\nkind: terminal\ninputs: |\n  :\n  name: who\n---\n")
        #expect(command?.inputs.map(\.name) == ["name"])
    }
}
