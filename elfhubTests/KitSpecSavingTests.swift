//
//  KitSpecSavingTests.swift
//  elfhubTests
//
//  Elf saves in Kit Spec 0.1's format: a new kit for a site or app is
//  written as kit.json, SKILL.md and command.json (with run.sh or run.js
//  and notes.md), its effects worked out by elfhub, its version bumped by
//  each kept save; format-1 kits stay format 1; kits Elfs didn't make, and
//  command.json files they didn't write, are left alone. Throwaway Kits
//  folders only.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct KitSpecSavingTests {
    private static let notes = "com.apple.Notes"

    private static func makeLibrary() -> (library: KitLibrary, rootURL: URL, cleanUp: () -> Void) {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kit-spec-saving-\(UUID().uuidString)", isDirectory: true)
        return (KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true)), rootURL, { try? FileManager.default.removeItem(at: rootURL) })
    }

    private static func saver(_ library: KitLibrary, rootURL: URL, verdict: String = "pass", applicationName: String? = nil) -> KitCommandSaver {
        KitCommandSaver(
            library: library,
            auditor: KitAuditor(library: library, modelReviewer: {
                KitModelReviewer(modelName: "test model") { _ in #"{"verdict":"\#(verdict)","reason":"checked"}"# }
            }),
            stagingDirectory: rootURL.appendingPathComponent("Imports", isDirectory: true),
            applicationName: { bundleIdentifier in applicationName ?? (bundleIdentifier == Self.notes ? "Notes" : bundleIdentifier) }
        )
    }

    /// A finished sub-task that made a note in Notes with the title typed.
    private static func newNoteRecording() -> ScreenWorkForTurn.FinishedSubtaskRecording {
        let titleField = KitRecordedTarget(applicationBundleIdentifier: Self.notes, role: "AXTextField", name: "Title", pointInWindow: CGPoint(x: 200, y: 40))
        return ScreenWorkForTurn.FinishedSubtaskRecording(
            subtaskNumber: 1,
            subtask: ScreenAgentSubtask(task: "make a note", doneWhen: "the note is there"),
            recordedKitSteps: [
                .openApplication(bundleIdentifier: Self.notes),
                .keys(combo: "cmd+n", applicationBundleIdentifier: Self.notes),
                .click(titleField),
                .type(text: "Groceries", applicationBundleIdentifier: Self.notes, fieldName: "Title"),
            ],
            stepRecordLines: ["open Notes", "⌘N", "click Title", "type 9 characters"]
        )
    }

    private static let newNoteRequest = KitSaveRequest(kitName: nil, commandName: "new note", description: "Makes a new note with a title", inputs: [
        KitSaveInput(name: "title", description: "", valueThisTime: "Groceries"),
    ])

    private static func jsonObject(atPath relativePath: String, in library: KitLibrary) throws -> [String: Any] {
        let fileData = try Data(contentsOf: library.directory.appendingPathComponent(relativePath))
        return try #require(try JSONSerialization.jsonObject(with: fileData) as? [String: Any])
    }

    private static func text(atPath relativePath: String, in library: KitLibrary) throws -> String {
        try String(contentsOf: library.directory.appendingPathComponent(relativePath), encoding: .utf8)
    }

    private static func exists(_ relativePath: String, in library: KitLibrary) -> Bool {
        FileManager.default.fileExists(atPath: library.directory.appendingPathComponent(relativePath).path)
    }

    // MARK: A new kit

    @Test func aNewElfKitForAnAppIsWrittenInKitSpecFormat() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let saving = await Self.saver(library, rootURL: rootURL).saveScreenSteps(Self.newNoteRecording(), as: Self.newNoteRequest, mayReplaceHandWrittenCode: true)
        #expect(saving.chatNote != nil, "\(saving.resultSentence)")

        for specFile in ["notes/kit.json", "notes/SKILL.md", "notes/commands/new-note/command.json", "notes/commands/new-note/run.sh",
                         "notes/commands/new-note/notes.md", "notes/\(KitLibrary.madeByElfFileName)"] {
            #expect(Self.exists(specFile, in: library), "\(specFile)")
        }
        for formatOneFile in ["notes/KIT.md", "notes/commands/new-note/COMMAND.md"] {
            #expect(!Self.exists(formatOneFile, in: library), "\(formatOneFile)")
        }

        let kitJSON = try Self.jsonObject(atPath: "notes/kit.json", in: library)
        #expect(kitJSON["kitSpec"] as? String == "0.1")
        #expect(kitJSON["name"] as? String == "Notes")
        #expect(kitJSON["version"] as? String == "1.0.0")
        #expect(kitJSON["publisher"] == nil)
        let targets = try #require(kitJSON["targets"] as? [String: Any])
        let apps = try #require(targets["apps"] as? [[String: String]])
        #expect(apps == [["platform": "macos", "id": Self.notes]])
        let kitEffects = Set(try #require(kitJSON["effects"] as? [String]))

        let commandJSON = try Self.jsonObject(atPath: "notes/commands/new-note/command.json", in: library)
        #expect(commandJSON["name"] as? String == "new note")
        #expect(commandJSON["description"] as? String == "Makes a new note with a title")
        #expect(commandJSON["kind"] as? String == "screen")
        #expect(commandJSON["app"] as? String == Self.notes)
        let commandEffects = try #require(commandJSON["effects"] as? [String])
        // Typing into a field fills it; elfhub works the effects out from the steps, never asking the model.
        #expect(commandEffects.contains("fill") && commandEffects.contains("navigate"))
        #expect(Set(commandEffects).isSubset(of: kitEffects))
        let inputSchema = try #require(commandJSON["inputSchema"] as? [String: Any])
        #expect(inputSchema["type"] as? String == "object")
        let properties = try #require(inputSchema["properties"] as? [String: [String: String]])
        // An input with no description gets one, as the spec requires.
        #expect(properties["title"] == ["type": "string", "description": "The title."])
        #expect(inputSchema["required"] as? [String] == ["title"])
        #expect(commandJSON["doneWhen"] as? String == "the note is there")

        let skillMarkdown = try Self.text(atPath: "notes/SKILL.md", in: library)
        #expect(skillMarkdown.hasPrefix("---\nname: \"notes\"\n"))
        #expect(skillMarkdown.contains("kit-spec: \"0.1\""))
        #expect(skillMarkdown.contains("## Commands"))
        #expect(skillMarkdown.contains("- `new-note` (" + commandEffects.joined(separator: ", ") + "): Makes a new note with a title"))
        #expect(try Self.text(atPath: "notes/commands/new-note/notes.md", in: library).contains("Recorded from the screen agent's steps"))

        let kit = try #require(library.readKit(slug: "notes"))
        #expect(kit.format.isKitSpec)
        #expect(kit.source == .madeByElf)
        #expect(kit.reasonElfsDontChangeIt == nil)
        #expect(kit.command(withSlug: "new-note")?.format.isKitSpec == true)
        #expect(library.trust(forKitSlug: "notes").allowsRunning)
    }

    @Test func eachKeptSaveBumpsTheKitsPatchVersionAndListsItsCommands() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        _ = await Self.saver(library, rootURL: rootURL).saveScreenSteps(Self.newNoteRecording(), as: Self.newNoteRequest, mayReplaceHandWrittenCode: true)
        var secondRequest = Self.newNoteRequest
        secondRequest.commandName = "new titled note"
        secondRequest.description = "Makes a note and names it"
        let second = await Self.saver(library, rootURL: rootURL).saveScreenSteps(Self.newNoteRecording(), as: secondRequest, mayReplaceHandWrittenCode: true)
        #expect(second.chatNote != nil, "\(second.resultSentence)")
        #expect(try Self.jsonObject(atPath: "notes/kit.json", in: library)["version"] as? String == "1.0.1")
        let skillMarkdown = try Self.text(atPath: "notes/SKILL.md", in: library)
        #expect(skillMarkdown.contains("`new-note`") && skillMarkdown.contains("`new-titled-note`"))

        // A save that isn't kept leaves the version and the kit's description as they were, and nothing of its own.
        let kitJSONBefore = try Self.text(atPath: "notes/kit.json", in: library)
        var thirdRequest = Self.newNoteRequest
        thirdRequest.commandName = "third note"
        let refused = await Self.saver(library, rootURL: rootURL, verdict: "fail").saveScreenSteps(Self.newNoteRecording(), as: thirdRequest, mayReplaceHandWrittenCode: true)
        #expect(refused.chatNote == nil)
        #expect(try Self.text(atPath: "notes/kit.json", in: library) == kitJSONBefore)
        #expect(try Self.text(atPath: "notes/SKILL.md", in: library) == skillMarkdown)
        #expect(!Self.exists("notes/commands/third-note", in: library))
    }

    @Test func savingAnElfsOwnSpecCommandAgainReplacesIt() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        _ = await Self.saver(library, rootURL: rootURL).saveScreenSteps(Self.newNoteRecording(), as: Self.newNoteRequest, mayReplaceHandWrittenCode: true)
        let again = await Self.saver(library, rootURL: rootURL).saveScreenSteps(Self.newNoteRecording(), as: Self.newNoteRequest, mayReplaceHandWrittenCode: false)
        #expect(again.chatNote != nil, "\(again.resultSentence)")
        #expect(again.resultSentence.contains("replacing its earlier version"))
    }

    // MARK: Kits and files Elfs leave alone

    @Test func aCommandJSONTheElfDidntWriteIsNeverReplaced() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        _ = await Self.saver(library, rootURL: rootURL).saveScreenSteps(Self.newNoteRecording(), as: Self.newNoteRequest, mayReplaceHandWrittenCode: true)
        // The user edits the command's description by hand.
        let commandJSONPath = "notes/commands/new-note/command.json"
        var editedCommand = try Self.jsonObject(atPath: commandJSONPath, in: library)
        editedCommand["description"] = "My own words"
        let editedData = try JSONSerialization.data(withJSONObject: editedCommand, options: [.sortedKeys])
        try editedData.write(to: library.directory.appendingPathComponent(commandJSONPath))
        let refused = await Self.saver(library, rootURL: rootURL).saveScreenSteps(Self.newNoteRecording(), as: Self.newNoteRequest, mayReplaceHandWrittenCode: true)
        #expect(refused.chatNote == nil)
        #expect(refused.resultSentence.contains("command.json"))
        #expect(try Data(contentsOf: library.directory.appendingPathComponent(commandJSONPath)) == editedData)
    }

    @Test func aSpecKitTheElfDidntMakeIsLeftAlone() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        try KitSpecFixtures.write(KitSpecFixtures.linkedInExampleFiles, asKitSlug: "linkedin", into: library.directory)
        let thirdPartyKit = try #require(library.readKit(slug: "linkedin"))
        #expect(thirdPartyKit.reasonElfsDontChangeIt != nil)
        var request = Self.newNoteRequest
        request.kitName = "linkedin"
        let saving = await Self.saver(library, rootURL: rootURL).saveScreenSteps(Self.newNoteRecording(), as: request, mayReplaceHandWrittenCode: true)
        // Placement passes it by: the command goes into a kit of the Elfs' own.
        #expect(saving.chatNote != nil)
        #expect(!Self.exists("linkedin/KIT.md", in: library))
        #expect(!Self.exists("linkedin/commands/new-note", in: library))
    }

    /// A kit folder holding an exactly named kit.json gets no KIT.md from a save: a kit.json elfhub can't read is
    /// refused for a stated reason, never taken for a new kit.
    @Test func aKitFolderWithAKitJSONNeverGetsAKITmd() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let kitFolderURL = library.directory.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: kitFolderURL, withIntermediateDirectories: true)
        try "{ not json".write(to: kitFolderURL.appendingPathComponent("kit.json"), atomically: true, encoding: .utf8)
        var request = Self.newNoteRequest
        request.kitName = "Notes"
        let outcome = await Self.saver(library, rootURL: rootURL).save(
            try KitCommandWriter.screenCommand(from: Self.newNoteRecording().recordedKitSteps, saveRequest: request, doneWhen: "", recordedOn: Date()).get(),
            request: request, intoKitSlug: "notes"
        )
        guard case let .notSaved(reason) = outcome else {
            Issue.record("a kit whose kit.json can't be read takes no save")
            return
        }
        #expect(reason.contains("kit.json"))
        #expect(!Self.exists("notes/KIT.md", in: library))
        #expect(!Self.exists("notes/commands", in: library))
    }

    // MARK: Format-1 kits stay format 1

    @Test func aSaveIntoAFormatOneElfKitStaysFormatOne() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let formatOneKit = Kit(
            slug: "notes", name: "Notes", description: "Notes commands", applicationBundleIdentifiers: [Self.notes], websiteHosts: [],
            version: "1", author: "your Elfs", source: .madeByElf, formatVersion: 1, notes: "", commands: []
        )
        let anyCommand = KitCommand(slug: "tidy", name: "tidy", description: "tidies", kind: .terminal, inputs: [], outputs: "", doneWhen: "", timeoutInSeconds: 10, body: "")
        try library.writeCommand(anyCommand, script: "echo tidy\n", kitMarkdown: formatOneKit.markdown, inKitSlug: "notes")
        try library.recordMadeByElf(kitSlug: "notes")
        let saving = await Self.saver(library, rootURL: rootURL).saveScreenSteps(Self.newNoteRecording(), as: Self.newNoteRequest, mayReplaceHandWrittenCode: true)
        #expect(saving.chatNote != nil, "\(saving.resultSentence)")
        #expect(Self.exists("notes/commands/new-note/COMMAND.md", in: library))
        #expect(!Self.exists("notes/kit.json", in: library))
        #expect(!Self.exists("notes/commands/new-note/command.json", in: library))
    }

    // MARK: Putting a save back

    /// Every description file a save created is removed when it's put back, not only those it had backed up.
    @Test func puttingASaveBackRemovesTheDescriptionFilesItCreated() throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let formatOneKit = Kit(
            slug: "notes", name: "Notes", description: "Notes commands", applicationBundleIdentifiers: [Self.notes], websiteHosts: [],
            version: "1", author: "your Elfs", source: .madeByElf, formatVersion: 1, notes: "", commands: []
        )
        let anyCommand = KitCommand(slug: "tidy", name: "tidy", description: "tidies", kind: .terminal, inputs: [], outputs: "", doneWhen: "", timeoutInSeconds: 10, body: "")
        try library.writeCommand(anyCommand, script: "echo tidy\n", kitMarkdown: formatOneKit.markdown, inKitSlug: "notes")
        let backupURL = try library.backUpCommand(slug: "new-note", inKitSlug: "notes", into: rootURL.appendingPathComponent("Imports"))
        // The save wrote a SKILL.md and a kit.json the kit didn't have.
        try "---\nname: notes\n---\n".write(to: library.directory.appendingPathComponent("notes/SKILL.md"), atomically: true, encoding: .utf8)
        try "{}".write(to: library.directory.appendingPathComponent("notes/kit.json"), atomically: true, encoding: .utf8)
        try library.restoreCommand(slug: "new-note", inKitSlug: "notes", fromBackup: backupURL, restoringKitDescriptionFiles: true)
        #expect(!Self.exists("notes/SKILL.md", in: library))
        #expect(!Self.exists("notes/kit.json", in: library))
        #expect(Self.exists("notes/KIT.md", in: library))
    }

    /// SKILL.md's frontmatter scalars are YAML double-quoted strings, so a name or description holding ": ", or
    /// starting with "#" or "-", reads back as written (backslashes and quotes escaped).
    @Test func skillFrontmatterScalarsAreDoubleQuoted() {
        for kitName in [#"Ops: daily"#, "#team", "- lists", #"Say "hi" \ bye"#] {
            let skillMarkdown = KitSpecWriter.skillMarkdown(kitSlug: "ops", kitName: kitName, kitDescription: "", commands: [], earlierSkillMarkdown: nil)
            let frontmatterLines = skillMarkdown.components(separatedBy: "\n").prefix(8)
            let descriptionLine = frontmatterLines.first { $0.hasPrefix("description: ") } ?? ""
            #expect(descriptionLine.hasPrefix("description: \""), "\(kitName): \(descriptionLine)")
            #expect(descriptionLine.hasSuffix("\""), "\(kitName): \(descriptionLine)")
            #expect(frontmatterLines.contains("name: \"ops\""), "\(kitName)")
            #expect(frontmatterLines.contains { $0.hasPrefix("compatibility: \"") }, "\(kitName)")
            let escapedName = kitName.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            #expect(descriptionLine == "description: \"Commands your Elfs made for \(escapedName).\"", "\(kitName)")
            let readBack = SkillFrontmatterParser.parse(skillMarkdown, keysToRead: ["name", "description"]).frontmatterValues
            #expect(readBack["description"] == "Commands your Elfs made for \(kitName).", "\(kitName)")
            #expect(readBack["name"] == "ops")
        }
    }

    // MARK: Effects, worked out by elfhub

    @Test func effectsComeFromTheCommandsKindAndCode() {
        let readingPage = KitCommand(slug: "list", name: "list", description: "", kind: .page, inputs: [], outputs: "", doneWhen: "", timeoutInSeconds: 10, body: "")
        #expect(KitDeclaredEffects.effects(of: readingPage, code: "return [...document.querySelectorAll('li')].map(item => item.textContent)") == [.read, .navigate])
        #expect(KitDeclaredEffects.effects(of: readingPage, code: "document.querySelector('button').click()") == [.read, .navigate, .fill, .submit])

        let terminal = KitCommand(slug: "fetch", name: "fetch", description: "", kind: .terminal, inputs: [], outputs: "", doneWhen: "", timeoutInSeconds: 10, body: "")
        #expect(KitDeclaredEffects.effects(of: terminal, code: "echo hi\n") == [.read])
        #expect(KitDeclaredEffects.effects(of: terminal, code: "curl -s https://example.com\n") == [.read, .network])
        #expect(KitDeclaredEffects.effects(of: terminal, code: "echo x > ~/notes.txt\n") == [.read, .localFiles])

        let screen = KitCommand(slug: "s", name: "s", description: "", kind: .screen, inputs: [], outputs: "", doneWhen: "", timeoutInSeconds: 10, body: "")
        #expect(KitDeclaredEffects.effects(of: screen, code: "\"$ELFHUB_ACT\" open-app --app 'com.apple.Notes'\n") == [.navigate])
        #expect(KitDeclaredEffects.effects(of: screen, code: "\"$ELFHUB_ACT\" type --app 'com.apple.Notes' \"$ELFHUB_INPUT_TEXT\"\n") == [.navigate, .fill])
        // A control whose words commit something: what it commits.
        #expect(KitDeclaredEffects.effects(of: screen, code: "\"$ELFHUB_ACT\" click --app 'com.apple.mail' --role 'AXButton' --title 'Send'\n") == [.navigate, .message])
        #expect(KitDeclaredEffects.effects(of: screen, code: "\"$ELFHUB_ACT\" menu --app 'com.apple.finder' 'File' 'Move to Trash'\n") == [.navigate, .delete])
        #expect(KitDeclaredEffects.effects(of: screen, code: "\"$ELFHUB_ACT\" click --app 'com.apple.Safari' --role 'AXButton' --title 'Place order'\n") == [.navigate, .purchase])
        #expect(KitDeclaredEffects.effects(of: screen, code: "\"$ELFHUB_ACT\" click --app 'com.apple.Safari' --role 'AXButton' --title 'Submit'\n") == [.navigate, .submit])
    }

    /// A recorded click on an app's Send button: the command declares that it sends a message, in its command.json and
    /// its kit's kit.json, and its first run asks on the card.
    @Test func aRecordedSendClickDeclaresThatItSendsAMessage() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let slack = "com.tinyspeck.slackmacgap"
        let sendButton = KitRecordedTarget(applicationBundleIdentifier: slack, role: "AXButton", name: "Send", pointInWindow: CGPoint(x: 700, y: 640))
        let recording = ScreenWorkForTurn.FinishedSubtaskRecording(
            subtaskNumber: 1,
            subtask: ScreenAgentSubtask(task: "send it", doneWhen: "sent"),
            recordedKitSteps: [.openApplication(bundleIdentifier: slack), .click(sendButton)],
            stepRecordLines: ["open", "click Send"]
        )
        let request = KitSaveRequest(kitName: nil, commandName: "send message", description: "Sends the typed message", inputs: [])
        let saving = await Self.saver(library, rootURL: rootURL, applicationName: "Slack").saveScreenSteps(recording, as: request, mayReplaceHandWrittenCode: true)
        #expect(saving.chatNote != nil, "\(saving.resultSentence)")
        let commandJSON = try Self.jsonObject(atPath: "slack/commands/send-message/command.json", in: library)
        #expect((commandJSON["effects"] as? [String])?.contains("message") == true)
        #expect(commandJSON["app"] as? String == slack)
        let kitJSON = try Self.jsonObject(atPath: "slack/kit.json", in: library)
        #expect((kitJSON["effects"] as? [String])?.contains("message") == true)
        // elfhub reads the same in its code, so its first run asks on the card.
        let sendReference = try #require(KitCommandReference("slack/send-message"))
        let (kit, command) = try #require(library.command(sendReference))
        #expect(KitEffectInference.effects(of: command, in: kit, library: library).highImpact == [.message])
    }

    /// A job on a website, done in a browser: the browser is never a kit's app or a command's (as format 1 always kept
    /// it out), so a screen command on a site, which Kit Spec says must name the app it acts in, is kept in elfhub's
    /// format 1; an Elf-made Kit Spec kit for that site refuses it, saying to save a page command instead.
    @Test func aSiteJobInABrowserNeverMakesTheBrowserAKitApp() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let chrome = "com.google.Chrome"
        let sendButton = KitRecordedTarget(applicationBundleIdentifier: chrome, domIdentifier: "b42", role: "AXButton", name: "Send", webPageHost: "www.linkedin.com")
        let recording = ScreenWorkForTurn.FinishedSubtaskRecording(
            subtaskNumber: 1,
            subtask: ScreenAgentSubtask(task: "send it", doneWhen: "sent"),
            recordedKitSteps: [
                .openWebsite(url: try #require(URL(string: "https://www.linkedin.com/messaging/")), browserBundleIdentifier: chrome),
                .keys(combo: "cmd+l", applicationBundleIdentifier: chrome),
                .click(sendButton),
            ],
            stepRecordLines: ["open", "address bar", "click Send"]
        )
        let request = KitSaveRequest(kitName: nil, commandName: "send message", description: "Sends the open message", inputs: [])
        let saving = await Self.saver(library, rootURL: rootURL).saveScreenSteps(recording, as: request, mayReplaceHandWrittenCode: true)
        #expect(saving.chatNote != nil, "\(saving.resultSentence)")
        let linkedInKit = try #require(library.readKit(slug: "linkedin"))
        #expect(linkedInKit.format == .elfhubFormat1)
        #expect(linkedInKit.applicationBundleIdentifiers.isEmpty)
        #expect(linkedInKit.websiteHosts == ["www.linkedin.com"])
        // The Send button keeps its role and name in the script, so the first run asks on the card.
        let linkedInSendReference = try #require(KitCommandReference("linkedin/send-message"))
        let (kit, command) = try #require(library.command(linkedInSendReference))
        #expect(KitEffectInference.effects(of: command, in: kit, library: library).highImpact == [.message])

        // An Elf-made Kit Spec kit for the site (from a page command) refuses a screen command, with what to do instead.
        var listNames = KitCommand(slug: "list-names", name: "list names", description: "", kind: .page, inputs: [], outputs: "", doneWhen: "", timeoutInSeconds: 60, body: "")
        listNames.pageAddress = "https://github.com/notifications"
        let pageCommandSave = await Self.saver(library, rootURL: rootURL).save(
            KitCommandDraft(command: listNames, script: "return 1;\n", applicationBundleIdentifiers: [], websiteHosts: ["github.com"]),
            request: KitSaveRequest(kitName: "GitHub", commandName: "list names", description: "", inputs: [])
        )
        guard case .saved = pageCommandSave else {
            Issue.record("the page command wasn't saved: \(pageCommandSave)")
            return
        }
        #expect(library.readKit(slug: "github")?.format.isKitSpec == true)
        let githubRecording = ScreenWorkForTurn.FinishedSubtaskRecording(
            subtaskNumber: 1, subtask: recording.subtask,
            recordedKitSteps: [
                .openWebsite(url: try #require(URL(string: "https://github.com/notifications")), browserBundleIdentifier: chrome),
                .click(KitRecordedTarget(applicationBundleIdentifier: chrome, role: "AXButton", name: "Mark all as read", webPageHost: "github.com")),
            ],
            stepRecordLines: ["open", "click"]
        )
        let refused = await Self.saver(library, rootURL: rootURL).saveScreenSteps(githubRecording, as: KitSaveRequest(kitName: nil, commandName: "mark read", description: "", inputs: []), mayReplaceHandWrittenCode: true)
        #expect(refused.chatNote == nil)
        #expect(refused.resultSentence.contains(KitCommandSaver.siteScreenCommandInAKitSpecKitReason(kitName: "GitHub")))
    }

    /// A link or row clicked by its id keeps its name out of the script; what its name says it does still reaches the
    /// command: a Kit Spec command declares it, and a kit in elfhub's own format, which can't, doesn't keep it.
    @Test func whatAnUnwrittenNameDoesIsDeclaredOrTheSaveIsRefused() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let chrome = "com.google.Chrome"
        let deleteLink = KitRecordedTarget(applicationBundleIdentifier: chrome, domIdentifier: "del-7", role: "AXLink", name: "Delete conversation", webPageHost: "www.linkedin.com")
        let siteRecording = ScreenWorkForTurn.FinishedSubtaskRecording(
            subtaskNumber: 1,
            subtask: ScreenAgentSubtask(task: "clean up", doneWhen: "gone"),
            recordedKitSteps: [
                .openWebsite(url: try #require(URL(string: "https://www.linkedin.com/messaging/")), browserBundleIdentifier: chrome),
                .click(deleteLink),
            ],
            stepRecordLines: ["open", "click"]
        )
        let refused = await Self.saver(library, rootURL: rootURL).saveScreenSteps(
            siteRecording, as: KitSaveRequest(kitName: nil, commandName: "clean up", description: "", inputs: []), mayReplaceHandWrittenCode: true
        )
        #expect(refused.chatNote == nil)
        #expect(refused.resultSentence.contains(KitCommandSaver.unstatedHighImpactEffectReason([.delete])), "\(refused.resultSentence)")
        #expect(library.readKit(slug: "linkedin") == nil)

        // In an app, saved in Kit Spec: declared, so its first run asks.
        var draft = try KitCommandWriter.screenCommand(
            from: Self.newNoteRecording().recordedKitSteps, saveRequest: Self.newNoteRequest, doneWhen: "", recordedOn: Date()
        ).get()
        draft.effectsOfRecordedSteps = [.delete]
        let saved = await Self.saver(library, rootURL: rootURL).save(draft, request: Self.newNoteRequest)
        guard case .saved = saved else {
            Issue.record("not saved: \(saved)")
            return
        }
        let commandJSON = try Self.jsonObject(atPath: "notes/commands/new-note/command.json", in: library)
        #expect((commandJSON["effects"] as? [String])?.contains("delete") == true)
        let newNoteReference = try #require(KitCommandReference("notes/new-note"))
        let (kit, command) = try #require(library.command(newNoteReference))
        #expect(KitEffectInference.effects(of: command, in: kit, library: library).highImpact == [.delete])
    }

    /// A kit is never chosen because it lists a browser: a github.com job doesn't go into a LinkedIn kit an older save
    /// gave Chrome as an app.
    @Test func aKitIsNeverChosenByABrowserItLists() throws {
        let (library, _, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let chrome = "com.google.Chrome"
        let linkedInWithChrome = Kit(slug: "linkedin", name: "LinkedIn", description: "", applicationBundleIdentifiers: [chrome], websiteHosts: ["www.linkedin.com"],
                                     version: "1", author: "", source: .madeByElf, formatVersion: 1, notes: "", commands: [])
        let githubDraft = KitCommandDraft(
            command: KitCommand(slug: "x", name: "x", description: "", kind: .screen, inputs: [], outputs: "", doneWhen: "", timeoutInSeconds: 60, body: ""),
            script: nil, applicationBundleIdentifiers: [chrome], websiteHosts: ["github.com"]
        )
        let placement = KitCommandPlacement.choose(
            saveRequest: KitSaveRequest(kitName: nil, commandName: "x", description: "", inputs: []),
            draft: githubDraft, kitsInUse: [linkedInWithChrome], library: library, applicationName: { _ in "Chrome" }
        )
        #expect(placement == KitCommandPlacement(kitSlug: "github", newKitName: "Github"))
        // And the writer leaves a browser out of a site job's apps.
        let draft = try KitCommandWriter.screenCommand(
            from: [
                .openWebsite(url: try #require(URL(string: "https://github.com/notifications")), browserBundleIdentifier: chrome),
                .keys(combo: "cmd+r", applicationBundleIdentifier: chrome),
            ],
            saveRequest: KitSaveRequest(kitName: nil, commandName: "reload", description: "", inputs: []),
            doneWhen: "", recordedOn: Date()
        ).get()
        #expect(draft.applicationBundleIdentifiers.isEmpty)
        #expect(draft.websiteHosts == ["github.com"])
    }

    // MARK: Shape (Kit Spec 0.1's schemas)

    /// What elfhub writes keeps to the schemas' shape: only their fields, the required ones there, effects one or more
    /// known ones each once, a version of numbers, an input schema of slugs with a type and a description.
    @Test func whatElfhubWritesKeepsToTheSchemasShape() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        _ = await Self.saver(library, rootURL: rootURL).saveScreenSteps(Self.newNoteRecording(), as: Self.newNoteRequest, mayReplaceHandWrittenCode: true)
        let kitJSON = try Self.jsonObject(atPath: "notes/kit.json", in: library)
        let kitFields: Set<String> = ["kitSpec", "name", "version", "description", "targets", "effects", "publisher", "license", "homepage", "repository", "categories", "requires"]
        #expect(Set(kitJSON.keys).isSubset(of: kitFields))
        #expect(["kitSpec", "name", "version", "targets", "effects"].allSatisfy { kitJSON[$0] != nil })
        let version = try #require(kitJSON["version"] as? String)
        #expect(version.range(of: #"^[0-9]+\.[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil)
        let name = try #require(kitJSON["name"] as? String)
        #expect((1...64).contains(name.count))

        let commandJSON = try Self.jsonObject(atPath: "notes/commands/new-note/command.json", in: library)
        let commandFields: Set<String> = ["name", "description", "kind", "effects", "inputSchema", "outputSchema", "doneWhen", "timeoutSeconds", "page", "site", "app", "steps"]
        #expect(Set(commandJSON.keys).isSubset(of: commandFields))
        #expect(["name", "description", "kind", "effects"].allSatisfy { commandJSON[$0] != nil })
        for effects in [kitJSON["effects"], commandJSON["effects"]] {
            let effectNames = try #require(effects as? [String])
            #expect(!effectNames.isEmpty && Set(effectNames).count == effectNames.count)
            #expect(effectNames.allSatisfy { KitEffect(rawValue: $0) != nil })
        }
        let timeout = try #require(commandJSON["timeoutSeconds"] as? Int)
        #expect((1...300).contains(timeout))
        let inputSchema = try #require(commandJSON["inputSchema"] as? [String: Any])
        #expect(Set(inputSchema.keys).isSubset(of: ["type", "properties", "required"]))
        for (inputName, property) in try #require(inputSchema["properties"] as? [String: [String: String]]) {
            #expect(KitCommandReference.isSlug(inputName))
            #expect(["string", "number", "integer", "boolean"].contains(property["type"] ?? ""))
            #expect(!(property["description"] ?? "").isEmpty)
        }
    }

    // MARK: A save aimed at elfhub's own kit

    @Test func aSaveAimedAtABuiltInKitGoesToTheElfsOwnKitUnderItsOwnName() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        try library.installBuiltInKits(BuiltInKits.all)
        let chromePage = KitRecordedTarget(applicationBundleIdentifier: "com.google.Chrome", domIdentifier: "search", webPageHost: "www.example.com")
        let recording = ScreenWorkForTurn.FinishedSubtaskRecording(
            subtaskNumber: 1,
            subtask: ScreenAgentSubtask(task: "open my site", doneWhen: "it's open"),
            recordedKitSteps: [.openWebsite(url: try #require(URL(string: "https://www.example.com/")), browserBundleIdentifier: "com.google.Chrome"), .click(chromePage)],
            stepRecordLines: ["open", "click"]
        )
        let request = KitSaveRequest(kitName: "Chrome", commandName: "open portfolio site", description: "Opens my site", inputs: [])
        let saving = await Self.saver(library, rootURL: rootURL).saveScreenSteps(recording, as: request, mayReplaceHandWrittenCode: true)
        #expect(saving.chatNote != nil, "\(saving.resultSentence)")
        let elfKit = try #require(library.readKits().first { $0.source == .madeByElf })
        #expect(elfKit.name == "Chrome — my commands")
        #expect(elfKit.slug != "chrome")
        // A second save aimed at Chrome finds that kit again.
        var secondRequest = request
        secondRequest.commandName = "open blog"
        _ = await Self.saver(library, rootURL: rootURL).saveScreenSteps(recording, as: secondRequest, mayReplaceHandWrittenCode: true)
        #expect(library.readKits().filter { $0.source == .madeByElf }.count == 1)
    }

    @Test func settingsNeverShowsTwoKitsWithTheSameName() {
        func kit(_ slug: String, name: String, source: KitSource) -> Kit {
            Kit(slug: slug, name: name, description: "", applicationBundleIdentifiers: [], websiteHosts: [], version: "1", author: "",
                source: source, formatVersion: 1, notes: "", commands: [])
        }
        let kits = [kit("chrome", name: "Chrome", source: .builtIn), kit("chrome-2", name: "Chrome", source: .madeByElf), kit("notes", name: "Notes", source: .madeByElf)]
        let shownNames = KitSettingsText.shownNames(of: kits)
        #expect(shownNames["chrome"] == "Chrome")
        #expect(shownNames["chrome-2"] == "Chrome (chrome-2)")
        #expect(shownNames["notes"] == "Notes")
    }

    // MARK: View code

    @Test func viewCodeShowsASpecCommandsOwnFiles() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        _ = await Self.saver(library, rootURL: rootURL).saveScreenSteps(Self.newNoteRecording(), as: Self.newNoteRequest, mayReplaceHandWrittenCode: true)
        let commandReference = try #require(KitCommandReference(kitSlug: "notes", commandSlug: "new-note"))
        let files = library.filesToView(of: commandReference)
        #expect(files.map(\.fileName) == ["command.json", "run.sh", "notes.md"])
        #expect(files.first?.text.contains("\"kind\"") == true)
    }

    // MARK: The kit tool's words

    @Test func saveCommandSaysHowInputsReachTheCodeAndAsksForTheirDescriptions() throws {
        // Kit Spec's names (elfhub's own ELFHUB_INPUT_ ones are still set), and a description for every input.
        #expect(SaveCommandTool.toolDefinition.description.contains("$KIT_INPUT_<NAME>"))
        let schema = SaveCommandTool.toolDefinition.inputSchema as [String: Any]
        let properties = try #require(schema["properties"] as? [String: Any])
        let inputsItems = try #require((properties["inputs"] as? [String: Any])?["items"] as? [String: Any])
        #expect(inputsItems["required"] as? [String] == ["name", "description"])
    }
}
