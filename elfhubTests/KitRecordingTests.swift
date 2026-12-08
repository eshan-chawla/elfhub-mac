//
//  KitRecordingTests.swift
//  elfhubTests
//
//  Elfs making their own kit commands: the screen agent's steps as kit
//  steps (KitRecordedStep), turned into a run.sh with typed values as
//  inputs and never written (KitCommandWriter), the kit a command goes
//  into (KitCommandPlacement), saving with the kit's check and putting it
//  back when it doesn't pass (KitCommandSaver), and save_command. Throwaway
//  folders; the "model" is a closure; scripts run with /bin/sh.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct KitRecordingTests {

    private static let chrome = "com.google.Chrome"
    private static let numbers = "com.apple.iWork.Numbers"

    private static func pageTarget(domIdentifier: String? = nil, role: String? = nil, name: String? = nil, host: String = "www.linkedin.com") -> KitRecordedTarget {
        KitRecordedTarget(applicationBundleIdentifier: chrome, domIdentifier: domIdentifier, role: role, name: name, webPageHost: host)
    }

    private static func receipt(target: KitRecordedTarget?, application: String? = chrome) -> ComputerUseStepReceipt {
        ComputerUseStepReceipt(actionDescription: "click", applicationBundleIdentifier: application, kitTarget: target)
    }

    // MARK: Steps

    @Test func screenStepsBecomeKitStepsAndScrollingBecomesNothing() {
        let click = CompanionScreenAction.click(screenshotPixel: .zero, label: nil, screenNumber: nil)
        #expect(KitRecordedStep.steps(for: click, repeatCount: 2, receipt: Self.receipt(target: Self.pageTarget(domIdentifier: "send"))) == [
            .click(Self.pageTarget(domIdentifier: "send")), .click(Self.pageTarget(domIdentifier: "send")),
        ])
        let scroll = CompanionScreenAction.scroll(screenshotPixel: .zero, direction: .down, screenNumber: nil)
        #expect(KitRecordedStep.steps(for: scroll, repeatCount: 1, receipt: Self.receipt(target: nil)).isEmpty)
        #expect(KitRecordedStep.steps(for: .type(text: "hi"), repeatCount: 1, receipt: Self.receipt(target: Self.pageTarget(name: "Message"))) == [
            .type(text: "hi", applicationBundleIdentifier: Self.chrome, fieldName: "Message"),
        ])
        // A click on something with no id or name can't be found again.
        #expect(KitRecordedStep.steps(for: click, repeatCount: 1, receipt: Self.receipt(target: Self.pageTarget())) == [
            .unrepeatable("a click on something with no id or name"),
        ])
        let doubleClick = CompanionScreenAction.doubleClick(screenshotPixel: .zero, label: nil, screenNumber: nil)
        #expect(KitRecordedStep.steps(for: doubleClick, repeatCount: 1, receipt: Self.receipt(target: Self.pageTarget(domIdentifier: "x"))) == [
            .unrepeatable("a double click"),
        ])
    }

    // MARK: Writing

    private static func sendMessageRequest() -> KitSaveRequest {
        KitSaveRequest(
            kitName: nil,
            commandName: "send message",
            description: "Sends someone a LinkedIn message",
            inputs: [
                KitSaveInput(name: "recipient", description: "their profile name in the address", valueThisTime: "ada-lovelace"),
                KitSaveInput(name: "message", description: "what to say", valueThisTime: "Hello Ada"),
            ]
        )
    }

    @Test func aRecordingBecomesAScreenCommandWithTypedValuesAsInputs() throws {
        let recordedSteps: [KitRecordedStep] = [
            .openWebsite(url: try #require(URL(string: "https://www.linkedin.com/messaging/thread/ada-lovelace/?ref=abc")), browserBundleIdentifier: Self.chrome),
            .click(Self.pageTarget(domIdentifier: "msg-box")),
            .type(text: "Hello Ada", applicationBundleIdentifier: Self.chrome, fieldName: "Write a message"),
            .type(text: "a private aside", applicationBundleIdentifier: Self.chrome, fieldName: "Subject"),
            .keys(combo: "cmd+return", applicationBundleIdentifier: Self.chrome),
            .click(Self.pageTarget(role: "AXButton", name: "Send it's")),
        ]
        let draft = try KitCommandWriter.screenCommand(
            from: recordedSteps,
            saveRequest: Self.sendMessageRequest(),
            doneWhen: "the message shows in the thread",
            stepRecordLines: ["click “Send” (button) in Google Chrome (www.linkedin.com)"],
            recordedOn: Date(timeIntervalSince1970: 0)
        ).get()
        let script = try #require(draft.script)
        #expect(script.contains(#""$ELFHUB_ACT" open-url --app 'com.google.Chrome' "https://www.linkedin.com/messaging/thread/${ELFHUB_INPUT_RECIPIENT}/?ref=abc""#))
        #expect(script.contains("\"$ELFHUB_ACT\" wait --app 'com.google.Chrome' --dom-id 'msg-box' --timeout 15\n\"$ELFHUB_ACT\" click --app 'com.google.Chrome' --dom-id 'msg-box'"))
        #expect(script.contains(#""$ELFHUB_ACT" type --app 'com.google.Chrome' "$ELFHUB_INPUT_MESSAGE""#))
        #expect(script.contains(#""$ELFHUB_ACT" type --app 'com.google.Chrome' "$ELFHUB_INPUT_TEXT_1""#))
        #expect(script.contains("\"$ELFHUB_ACT\" keys --app 'com.google.Chrome' 'cmd+return'"))
        #expect(script.contains("--role 'AXButton' --title 'Send it'\\''s'"))
        #expect(script.hasPrefix("#!/bin/sh\n") && script.contains("\nset -e\n"))
        // What was typed is never written.
        #expect(!script.contains("Hello Ada"))
        #expect(!script.contains("private aside"))
        // The page opened by the command needs no check, and Chrome no open-app.
        #expect(!script.contains("open-app"))
        #expect(!script.contains("check page-address"))

        let command = draft.command
        #expect(command.slug == "send-message")
        #expect(command.kind == .screen)
        #expect(command.inputs.map(\.name) == ["recipient", "message", "text-1"])
        #expect(command.inputs.last?.description == "what to type into “Subject”")
        #expect(command.doneWhen == "the message shows in the thread")
        #expect(command.timeoutInSeconds == 30 + 15 * 6)
        #expect(command.body.contains("- click “Send” (button) in Google Chrome (www.linkedin.com)"))
        #expect(!command.body.contains("Hello Ada"))
        // A browser's pages are sites, not apps.
        #expect(draft.websiteHosts == ["www.linkedin.com"])
        #expect(draft.applicationBundleIdentifiers.isEmpty)
    }

    @Test func aStepInAnotherAppBringsItForwardAndAPageStepChecksItsSite() throws {
        let draft = try KitCommandWriter.screenCommand(
            from: [
                .click(KitRecordedTarget(applicationBundleIdentifier: Self.numbers, role: "AXButton", name: "Export")),
                .click(Self.pageTarget(domIdentifier: "upload", host: "drive.google.com")),
            ],
            saveRequest: KitSaveRequest(kitName: nil, commandName: "export and upload", description: "", inputs: []),
            doneWhen: "",
            stepRecordLines: [],
            recordedOn: Date()
        ).get()
        let script = try #require(draft.script)
        #expect(script.contains("\"$ELFHUB_ACT\" open-app --app 'com.apple.iWork.Numbers'\n\"$ELFHUB_ACT\" wait --app 'com.apple.iWork.Numbers' --role 'AXButton' --title 'Export'"))
        #expect(script.contains("\"$ELFHUB_ACT\" open-app --app 'com.google.Chrome'\n\"$ELFHUB_ACT\" check page-address --app 'com.google.Chrome' --prefix 'https://drive.google.com' --timeout 10"))
        #expect(draft.applicationBundleIdentifiers == [Self.numbers])
        #expect(draft.websiteHosts == ["drive.google.com"])
    }

    @Test func aRecordingThatCantBeRepeatedIsntWritten() {
        let unrepeatable = KitCommandWriter.screenCommand(
            from: [.click(Self.pageTarget(domIdentifier: "a")), .unrepeatable("a drag")],
            saveRequest: Self.sendMessageRequest(), doneWhen: "", stepRecordLines: [], recordedOn: Date()
        )
        #expect(unrepeatable == .failure(.unrepeatableStep(stepNumber: 2, description: "a drag")))
        let empty = KitCommandWriter.screenCommand(from: [], saveRequest: Self.sendMessageRequest(), doneWhen: "", stepRecordLines: [], recordedOn: Date())
        #expect(empty == .failure(.nothingToSave))
    }

    @Test func anAddressWithoutAnInputLosesItsQueryAndFragment() throws {
        let searchAddress = try #require(URL(string: "https://example.com/search?q=my+private+search#top"))
        #expect(KitCommandWriter.addressExpression(for: searchAddress, inputs: []) == #""https://example.com/search""#)
        let quotedAddress = try #require(URL(string: "https://example.com/$HOME"))
        #expect(KitCommandWriter.addressExpression(for: quotedAddress, inputs: []) == #""https://example.com/\$HOME""#)
        #expect(KitShell.singleQuoted("it's") == #"'it'\''s'"#)
    }

    @Test func saveAsIsReadWithItsInputsValues() throws {
        let saveRequest = try #require(KitSaveRequest(saveAsObject: [
            "command": " send message ",
            "kit": "LinkedIn",
            "description": "sends a message",
            "inputs": [["name": "Recipient Name", "value": "ada"], ["name": "", "value": "x"], ["name": "count", "value": 3]],
        ]))
        #expect(saveRequest.commandName == "send message")
        #expect(saveRequest.kitName == "LinkedIn")
        #expect(saveRequest.inputs == [
            KitSaveInput(name: "recipient-name", description: "", valueThisTime: "ada"),
            KitSaveInput(name: "count", description: "", valueThisTime: "3"),
        ])
        #expect(KitSaveRequest(saveAsObject: ["description": "no name"]) == nil)
    }

    // MARK: Which kit

    private static func makeLibrary() -> (library: KitLibrary, rootURL: URL, cleanUp: () -> Void) {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kit-recording-\(UUID().uuidString)", isDirectory: true)
        return (KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true)), rootURL, { try? FileManager.default.removeItem(at: rootURL) })
    }

    private static func elfKit(_ slug: String, apps: [String] = [], sites: [String] = [], source: KitSource = .madeByElf) -> Kit {
        Kit(slug: slug, name: slug.capitalized, description: "", applicationBundleIdentifiers: apps, websiteHosts: sites,
            version: "1", author: "", source: source, formatVersion: 1, notes: "", commands: [])
    }

    @Test func aCommandGoesToTheElfsKitForItsSiteOrAppElseANewOne() {
        let (library, _, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let pageDraft = KitCommandDraft(command: KitCommand(slug: "x", name: "x", description: "", kind: .screen, inputs: [], outputs: "", doneWhen: "", timeoutInSeconds: 60, body: ""),
                                        script: nil, applicationBundleIdentifiers: [], websiteHosts: ["www.linkedin.com"])
        var appDraft = pageDraft
        appDraft.websiteHosts = []
        appDraft.applicationBundleIdentifiers = ["org.blenderfoundation.blender"]
        let unnamedRequest = KitSaveRequest(kitName: nil, commandName: "x", description: "", inputs: [])
        let kitsInUse = [
            Self.elfKit("linkedin", sites: ["linkedin.com"]),
            Self.elfKit("blender", apps: ["org.blenderfoundation.blender"]),
            Self.elfKit("chrome", sites: ["www.linkedin.com"], source: .builtIn),
        ]
        func placement(_ draft: KitCommandDraft, _ request: KitSaveRequest, _ kits: [Kit] = kitsInUse) -> KitCommandPlacement {
            KitCommandPlacement.choose(saveRequest: request, draft: draft, kitsInUse: kits, library: library, applicationName: { _ in "Blender" })
        }
        #expect(placement(pageDraft, unnamedRequest) == KitCommandPlacement(kitSlug: "linkedin"))
        #expect(placement(appDraft, unnamedRequest) == KitCommandPlacement(kitSlug: "blender"))
        // Never into a kit Elfs didn't make, whatever it covers.
        #expect(placement(pageDraft, unnamedRequest, [Self.elfKit("chrome", sites: ["www.linkedin.com"], source: .builtIn)])
                == KitCommandPlacement(kitSlug: "linkedin", newKitName: "Linkedin"))
        #expect(placement(appDraft, unnamedRequest, []) == KitCommandPlacement(kitSlug: "blender", newKitName: "Blender"))
        // A kit the Elf names: its own, or a new one beside a built-in.
        #expect(placement(pageDraft, KitSaveRequest(kitName: "Blender", commandName: "x", description: "", inputs: [])) == KitCommandPlacement(kitSlug: "blender"))
        #expect(placement(pageDraft, KitSaveRequest(kitName: "Chrome", commandName: "x", description: "", inputs: []))
                == KitCommandPlacement(kitSlug: "chrome-2", newKitName: "Chrome"))
        #expect(KitCommandPlacement.siteName("mail.google.com") == "Google")
    }

    // MARK: Saving

    private static func auditor(_ library: KitLibrary, verdict: String = "pass") -> KitAuditor {
        KitAuditor(library: library, modelReviewer: {
            KitModelReviewer(modelName: "test model") { _ in #"{"verdict":"\#(verdict)","reason":"\#(verdict == "pass" ? "fine" : "it does more than it says")"}"# }
        })
    }

    private static func saver(_ library: KitLibrary, rootURL: URL, verdict: String = "pass") -> KitCommandSaver {
        KitCommandSaver(
            library: library,
            auditor: Self.auditor(library, verdict: verdict),
            stagingDirectory: rootURL.appendingPathComponent("Imports", isDirectory: true),
            applicationName: { _ in "Numbers" }
        )
    }

    private static func terminalDraft(_ slug: String, script: String) -> KitCommandDraft {
        KitCommandDraft(
            command: KitCommand(slug: slug, name: slug, description: "does \(slug)", kind: .terminal, inputs: [], outputs: "", doneWhen: "", timeoutInSeconds: 10, body: ""),
            script: script,
            applicationBundleIdentifiers: [Self.numbers],
            websiteHosts: []
        )
    }

    @Test func aCommandThatPassesItsCheckIsSavedInANewElfMadeKit() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let saveOutcome = await Self.saver(library, rootURL: rootURL).save(
            Self.terminalDraft("tidy", script: "echo tidy\n"),
            request: KitSaveRequest(kitName: nil, commandName: "tidy", description: "", inputs: [])
        )
        #expect(saveOutcome == .saved(reference: try #require(KitCommandReference("numbers/tidy")), kitName: "Numbers", isNewKit: true, replacedEarlierVersion: false))
        let savedKit = try #require(library.readKit(slug: "numbers"))
        #expect(savedKit.source == .madeByElf)
        #expect(savedKit.applicationBundleIdentifiers == [Self.numbers])
        #expect(savedKit.command(withSlug: "tidy")?.kind == .terminal)
        #expect(library.trust(forKitSlug: "numbers").allowsRunning)
        // The backup is gone.
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: rootURL.appendingPathComponent("Imports").path)) ?? []).isEmpty)
    }

    @Test func aCommandThatDoesntPassLeavesTheKitExactlyAsItWas() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let request = KitSaveRequest(kitName: "Numbers", commandName: "tidy", description: "", inputs: [])
        _ = await Self.saver(library, rootURL: rootURL).save(Self.terminalDraft("tidy", script: "echo tidy\n"), request: request)
        let fingerprintBefore = try library.contents(ofKitSlug: "numbers").fingerprint
        let auditBefore = library.readAuditRecord(forKitSlug: "numbers")

        let refused = await Self.saver(library, rootURL: rootURL, verdict: "fail").save(Self.terminalDraft("sweep", script: "echo sweep\n"), request: request)
        #expect(refused == .notSaved(reason: "it didn't pass elfhub's check: it does more than it says"))
        #expect(try library.contents(ofKitSlug: "numbers").fingerprint == fingerprintBefore)
        #expect(library.readAuditRecord(forKitSlug: "numbers") == auditBefore)
        #expect(library.readKit(slug: "numbers")?.command(withSlug: "sweep") == nil)

        // A new kit that doesn't pass isn't left behind at all.
        let refusedNewKit = await Self.saver(library, rootURL: rootURL, verdict: "fail").save(
            Self.terminalDraft("x", script: "echo x\n"),
            request: KitSaveRequest(kitName: "Spare", commandName: "x", description: "", inputs: [])
        )
        #expect(refusedNewKit != .saved(reference: try #require(KitCommandReference("spare/x")), kitName: "Spare", isNewKit: true, replacedEarlierVersion: false))
        #expect(library.readKit(slug: "spare") == nil)
    }

    @Test func aNewVersionKeepsTheEarlierOneOutOfTheCheck() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let request = KitSaveRequest(kitName: "Numbers", commandName: "tidy", description: "", inputs: [])
        let saver = Self.saver(library, rootURL: rootURL)
        _ = await saver.save(Self.terminalDraft("tidy", script: "echo one\n"), request: request)
        let replaced = await saver.save(Self.terminalDraft("tidy", script: "echo two\n"), request: request)
        guard case let .saved(_, _, _, replacedEarlierVersion) = replaced else {
            Issue.record("expected it saved")
            return
        }
        #expect(replacedEarlierVersion)
        let versionsURL = library.directory.appendingPathComponent("numbers/.versions/tidy")
        let keptVersions = try FileManager.default.contentsOfDirectory(atPath: versionsURL.path)
        #expect(keptVersions.count == 1)
        let keptScript = try String(contentsOf: versionsURL.appendingPathComponent(keptVersions[0]).appendingPathComponent("run.sh"), encoding: .utf8)
        #expect(keptScript == "echo one\n")
        // Earlier versions aren't part of what's checked or run.
        #expect(try library.contents(ofKitSlug: "numbers").textFiles.allSatisfy { !$0.path.hasPrefix(".versions") })
        #expect(library.trust(forKitSlug: "numbers").allowsRunning)
    }

    @Test func elfsNeverChangeAKitTheyDidntMake() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        try library.installBuiltInKits(BuiltInKits.all)
        let refused = await Self.saver(library, rootURL: rootURL).save(
            Self.terminalDraft("x", script: "echo x\n"),
            request: KitSaveRequest(kitName: nil, commandName: "x", description: "", inputs: []),
            intoKitSlug: "chrome"
        )
        #expect(refused == .notSaved(reason: "the Chrome kit isn't one your Elfs made, so they don't change it."))
        #expect(library.trust(forKitSlug: "chrome") == .elfhubsOwn)
    }

    @Test func aFinishedHandOversStepsAreSavedAndAnUnfinishedOnesAreNot() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let saver = Self.saver(library, rootURL: rootURL)
        let notDone = await saver.saveScreenSteps(nil, as: Self.sendMessageRequest())
        #expect(notDone.resultSentence == "Not saved as a kit command: the screen agent didn't report it done.")
        #expect(notDone.chatNote == nil)

        let recording = ScreenWorkForTurn.FinishedSubtaskRecording(
            subtask: ScreenAgentSubtask(task: "message Ada", contextFromElf: "", doneWhen: "the message shows"),
            recordedKitSteps: [
                .openWebsite(url: try #require(URL(string: "https://www.linkedin.com/messaging/")), browserBundleIdentifier: Self.chrome),
                .click(Self.pageTarget(domIdentifier: "msg-box")),
                .type(text: "Hello Ada", applicationBundleIdentifier: Self.chrome, fieldName: "Write a message"),
            ],
            stepRecordLines: ["open https://www.linkedin.com/messaging/", "click (text field)", "type 9 characters"]
        )
        let saved = await saver.saveScreenSteps(recording, as: Self.sendMessageRequest())
        #expect(saved.resultSentence.hasPrefix("Saved as the kit command linkedin/send-message"))
        #expect(saved.chatNote == "added “send message” to the Linkedin kit")
        let savedCommand = try #require(library.readKit(slug: "linkedin")?.command(withSlug: "send-message"))
        #expect(savedCommand.kind == .screen)
        #expect(savedCommand.doneWhen == "the message shows")
        let savedScript = try String(contentsOf: library.directory.appendingPathComponent("linkedin/commands/send-message/run.sh"), encoding: .utf8)
        #expect(!savedScript.contains("Hello Ada"))
    }

    @Test func aFailedElfMadeCommandIsRewrittenFromTheStepsThatWorked() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let saver = Self.saver(library, rootURL: rootURL)
        let firstRecording = ScreenWorkForTurn.FinishedSubtaskRecording(
            subtask: ScreenAgentSubtask(task: "message Ada", contextFromElf: "", doneWhen: ""),
            recordedKitSteps: [.click(Self.pageTarget(domIdentifier: "old-box")), .type(text: "Hello Ada", applicationBundleIdentifier: Self.chrome, fieldName: nil)],
            stepRecordLines: []
        )
        _ = await saver.saveScreenSteps(firstRecording, as: Self.sendMessageRequest())
        let kit = try #require(library.readKit(slug: "linkedin"))
        let command = try #require(kit.command(withSlug: "send-message"))

        let workedByHand = ScreenWorkForTurn.FinishedSubtaskRecording(
            subtask: ScreenAgentSubtask(task: "message Ada", contextFromElf: "", doneWhen: ""),
            recordedKitSteps: [.click(Self.pageTarget(domIdentifier: "new-box")), .type(text: "Hi Grace", applicationBundleIdentifier: Self.chrome, fieldName: nil)],
            stepRecordLines: []
        )
        let repair = try #require(await saver.repair(command, of: kit, inputsThisTime: ["recipient": "grace", "message": "Hi Grace"], recording: workedByHand))
        #expect(repair.chatNote == "repaired “send message” in the Linkedin kit")
        let rewrittenScript = try String(contentsOf: library.directory.appendingPathComponent("linkedin/commands/send-message/run.sh"), encoding: .utf8)
        #expect(rewrittenScript.contains("'new-box'"))
        #expect(rewrittenScript.contains("$ELFHUB_INPUT_MESSAGE"))
        let rewrittenCommand = try #require(library.readKit(slug: "linkedin")?.command(withSlug: "send-message"))
        #expect(rewrittenCommand.name == "send message")
        #expect(rewrittenCommand.description == command.description)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: library.directory.appendingPathComponent("linkedin/.versions/send-message").path))?.count == 1)

        // A built-in kit's command is never rewritten.
        try library.installBuiltInKits(BuiltInKits.all)
        let chromeKit = try #require(library.readKit(slug: "chrome"))
        let chromeCommand = try #require(chromeKit.command(withSlug: "load-extension"))
        #expect(await saver.repair(chromeCommand, of: chromeKit, inputsThisTime: [:], recording: workedByHand) == nil)
    }

    // MARK: save_command

    private static func toolContext() throws -> (ElfToolContext, () -> Void) {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        var configuration = home.readConfiguration()
        configuration.identity.name = "Juniper"
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: configuration),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "make a command",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        return (toolContext, { try? FileManager.default.removeItem(at: home.directory) })
    }

    @Test func saveCommandKeepsAScriptOnlyWhenItsFirstRunWorks() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let (toolContext, cleanUpContext) = try Self.toolContext()
        defer { cleanUpContext() }
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, recordAuditEntry: { _ in })
        let saveCommandTool = SaveCommandTool(saver: Self.saver(library, rootURL: rootURL), runner: runner)

        let saved = try await saveCommandTool.run(argumentsJSON: #"""
        {"kit":"Files","command":"greet","description":"says hi","inputs":[{"name":"name","description":"who"}],
         "script":"echo \"hi $ELFHUB_INPUT_NAME\"","test_inputs":{"name":"Ada"}}
        """#, context: toolContext)
        #expect(!saved.isFailure)
        #expect(saved.chatNotes == ["added “greet” to the Files kit"])
        #expect(library.readKit(slug: "files")?.command(withSlug: "greet")?.inputs.map(\.name) == ["name"])
        #expect(library.runStats(forKitSlug: "files")["greet"]?.successfulRuns == 1)

        let broken = try await saveCommandTool.run(argumentsJSON: #"""
        {"kit":"Files","command":"break","description":"fails","script":"echo nope >&2\nexit 3"}
        """#, context: toolContext)
        #expect(broken.isFailure)
        #expect(broken.resultText == "not saved: its first run didn't work: nope")
        #expect(library.readKit(slug: "files")?.command(withSlug: "break") == nil)
        #expect(library.readKit(slug: "files")?.command(withSlug: "greet") != nil)
    }

    // MARK: The prompt

    @Test func theKitsSectionSaysHowToMakeCommandsWhenTheToolsAreOffered() {
        var context = ElfPromptContext.starter
        #expect(context.kitsSection == nil)
        context.offersKitTools = true
        let kitsSection = context.kitsSection ?? ""
        #expect(kitsSection.hasPrefix("your kits — packaged commands shared by every Elf. there are none yet."))
        #expect(kitsSection.contains("add save_as"))
        #expect(kitsSection.contains("save_command"))
    }
}
