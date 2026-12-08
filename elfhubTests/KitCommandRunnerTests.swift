//
//  KitCommandRunnerTests.swift
//  elfhubTests
//
//  Running kit commands: small /bin/sh scripts in a throwaway Kits folder
//  (inputs in the environment, the result line, failures, the timeout,
//  Stop, the run's session and its action-log entry), and the `kit` tool
//  an Elf calls (listing, missing inputs, action mode, results). Screen
//  steps go to a fake session registry; nothing acts on the screen.
//

import Foundation
import Testing
@testable import elfhub

/// Hands out sessions without a socket and remembers them.
@MainActor
private final class FakeKitSessionRegistry: KitActSessionRegistering {
    var isAvailable = true
    var failureToReportForNextSession: String?
    private(set) var begunReferences: [KitCommandReference] = []
    private(set) var endedTokens: [String] = []
    private var sessionsByToken: [String: KitActSession] = [:]

    func beginSession(
        for commandReference: KitCommandReference,
        deadline: Date,
        stopSignal: KitRunStopSignal,
        onProgress: @escaping (String) -> Void
    ) -> KitActSessionTicket? {
        guard isAvailable else { return nil }
        begunReferences.append(commandReference)
        let token = "token-\(begunReferences.count)"
        let session = KitActSession(token: token, commandReference: commandReference, deadline: deadline, stopSignal: stopSignal, onProgress: onProgress)
        session.lastStepFailure = failureToReportForNextSession
        sessionsByToken[token] = session
        return KitActSessionTicket(token: token, socketPath: "/tmp/not-a-socket", actCommandPath: "/usr/bin/false")
    }

    func endSession(token: String) -> KitActSession? {
        endedTokens.append(token)
        return sessionsByToken.removeValue(forKey: token)
    }
}

@MainActor
struct KitCommandRunnerTests {

    private struct Fixture {
        let library: KitLibrary
        let registry: FakeKitSessionRegistry
        let runner: KitCommandRunner
        let auditEntries: () -> [ComputerUseAuditEntry]
        let cleanUp: () -> Void
    }

    private static func makeFixture() -> Fixture {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kit-runs-\(UUID().uuidString)", isDirectory: true)
        let library = KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true))
        let registry = FakeKitSessionRegistry()
        var recordedEntries: [ComputerUseAuditEntry] = []
        let runner = KitCommandRunner(library: library, sessionRegistry: registry, recordAuditEntry: { recordedEntries.append($0) })
        return Fixture(
            library: library, registry: registry, runner: runner,
            auditEntries: { recordedEntries },
            cleanUp: { try? FileManager.default.removeItem(at: rootURL) }
        )
    }

    /// A kit "tools" with one command and its run.sh.
    private static func addCommand(
        _ commandSlug: String,
        kind: KitCommandKind = .terminal,
        inputs: String = "",
        timeout: Int = 10,
        script: String,
        to library: KitLibrary
    ) throws -> KitCommandReference {
        let commandFolderURL = library.directory.appendingPathComponent("tools/commands/\(commandSlug)", isDirectory: true)
        try FileManager.default.createDirectory(at: commandFolderURL, withIntermediateDirectories: true)
        try "---\nname: Tools\nsource: made-by-elf\n---\n".write(
            to: library.directory.appendingPathComponent("tools/KIT.md"), atomically: true, encoding: .utf8
        )
        let inputsLine = inputs.isEmpty ? "" : "inputs: |\n" + inputs.components(separatedBy: "\n").map { "  " + $0 }.joined(separator: "\n") + "\n"
        try "---\nname: \(commandSlug)\ndescription: does \(commandSlug)\nkind: \(kind.rawValue)\n\(inputsLine)timeout: \(timeout)\n---\n".write(
            to: commandFolderURL.appendingPathComponent(KitCommand.fileName), atomically: true, encoding: .utf8
        )
        try script.write(to: commandFolderURL.appendingPathComponent(KitCommand.scriptFileName), atomically: true, encoding: .utf8)
        return try #require(KitCommandReference(kitSlug: "tools", commandSlug: commandSlug))
    }

    // MARK: Running

    @Test func aCommandGetsItsInputsAndReportsItsLastLine() async throws {
        let fixture = Self.makeFixture()
        defer { fixture.cleanUp() }
        let reference = try Self.addCommand(
            "greet",
            inputs: "name: who to greet\nmood: optional how",
            script: "echo starting\necho \"hello $ELFHUB_INPUT_NAME from $(basename \"$PWD\") with ${ELFHUB_INPUT_MOOD:-no mood}\"\n",
            to: fixture.library
        )
        let result = await fixture.runner.run(reference, inputs: ["name": "Ada Lovelace"], startedBy: .elf(name: "Juniper"))
        #expect(result.outcome == .done)
        #expect(result.summary == "hello Ada Lovelace from greet with no mood")
        #expect(fixture.registry.endedTokens == ["token-1"])

        let auditEntry = try #require(fixture.auditEntries().first)
        #expect(auditEntry.actionKind == "kitCommand")
        #expect(auditEntry.actionSummary == "ran the kit command tools/greet")
        #expect(auditEntry.consentDecision == "Juniper ran a kit command")
        #expect(auditEntry.outcome == .performed)
        #expect(fixture.library.runStats(forKitSlug: "tools")["greet"]?.successfulRuns == 1)
    }

    @Test func theScriptGetsAPlainEnvironmentWithTheRunsToken() throws {
        let command = KitCommand(
            slug: "x", name: "x", description: "", kind: .screen,
            inputs: [KitCommandInput(name: "folder", description: "")], outputs: "", doneWhen: "", timeoutInSeconds: 60, body: ""
        )
        let ticket = KitActSessionTicket(token: "secret", socketPath: "/tmp/kit-act.sock", actCommandPath: "/tmp/elfhub-act")
        let environment = KitCommandRunner.environment(for: command, inputs: ["folder": "/a b", "stray": "ignored"], sessionTicket: ticket)
        #expect(environment["PATH"] == KitCommandRunner.scriptSearchPath)
        #expect(environment["ELFHUB_ACT"] == "/tmp/elfhub-act")
        #expect(environment["ELFHUB_RUN_TOKEN"] == "secret")
        #expect(environment["ELFHUB_ACT_SOCKET"] == "/tmp/kit-act.sock")
        #expect(environment["ELFHUB_INPUT_FOLDER"] == "/a b")
        // Only the command's own inputs reach the script.
        #expect(environment["ELFHUB_INPUT_STRAY"] == nil)
    }

    @Test func aFailedCommandSaysWhyWithTheStepThatFailedFirst() async throws {
        let fixture = Self.makeFixture()
        defer { fixture.cleanUp() }
        let reference = try Self.addCommand("fail", script: "echo working\necho \"elfhub act: the folder picker didn't appear within 10 s.\" >&2\nexit 1\n", to: fixture.library)
        let result = await fixture.runner.run(reference, inputs: [:], startedBy: .userPress(buttonTitle: "Set up for me"))
        #expect(result.outcome == .failed)
        #expect(result.summary == "the folder picker didn't appear within 10 s.")
        #expect(fixture.auditEntries().first?.outcome == .notPerformed)
        #expect(fixture.auditEntries().first?.consentDecision == "the user pressed Set up for me")

        fixture.registry.failureToReportForNextSession = "the element with id devMode is covered or off screen."
        let resultWithStepFailure = await fixture.runner.run(reference, inputs: [:], startedBy: .elf(name: "Juniper"))
        #expect(resultWithStepFailure.summary == "the element with id devMode is covered or off screen.")
        #expect(fixture.library.runStats(forKitSlug: "tools")["fail"]?.failedRuns == 2)
    }

    @Test func aCommandThatRunsTooLongIsEnded() async throws {
        let fixture = Self.makeFixture()
        defer { fixture.cleanUp() }
        let reference = try Self.addCommand("slow", timeout: 1, script: "sleep 20\necho never\n", to: fixture.library)
        let startDate = Date()
        let result = await fixture.runner.run(reference, inputs: [:], startedBy: .elf(name: "Juniper"))
        #expect(result.outcome == .failed)
        #expect(result.summary == "tools/slow took longer than 1 s.")
        #expect(Date().timeIntervalSince(startDate) < 10)
    }

    @Test func stopEndsARunningCommand() async throws {
        let fixture = Self.makeFixture()
        defer { fixture.cleanUp() }
        let reference = try Self.addCommand("waits", timeout: 30, script: "sleep 20\necho never\n", to: fixture.library)
        let stopSignal = KitRunStopSignal()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            stopSignal.stop()
        }
        let startDate = Date()
        let result = await fixture.runner.run(reference, inputs: [:], startedBy: .elf(name: "Juniper"), stopSignal: stopSignal)
        #expect(result.outcome == .stopped)
        #expect(Date().timeIntervalSince(startDate) < 10)
        #expect(fixture.auditEntries().first?.outcome == .stoppedByUser)
    }

    @Test func nothingRunsWithoutItsInputsItsScriptOrAKindThisVersionRuns() async throws {
        let fixture = Self.makeFixture()
        defer { fixture.cleanUp() }
        let needsFolder = try Self.addCommand("needs-folder", inputs: "folder: where", script: "echo ran\n", to: fixture.library)
        let missingInput = await fixture.runner.run(needsFolder, inputs: ["folder": "  "], startedBy: .elf(name: "Juniper"))
        #expect(missingInput == KitCommandResult(outcome: .failed, summary: "tools/needs-folder needs folder."))

        let agentCommand = try Self.addCommand("by-agent", kind: .agent, script: "echo ran\n", to: fixture.library)
        let agentResult = await fixture.runner.run(agentCommand, inputs: [:], startedBy: .elf(name: "Juniper"))
        #expect(agentResult.summary == "this version of elfhub can't run agent commands yet.")

        let unknownCommand = try #require(KitCommandReference("tools/nothing"))
        #expect(await fixture.runner.run(unknownCommand, inputs: [:], startedBy: .elf(name: "Juniper")).outcome == .failed)
        // None of them started a session.
        #expect(fixture.registry.begunReferences.isEmpty)
    }

    @Test func aScreenCommandNeedsTheStepService() async throws {
        let fixture = Self.makeFixture()
        defer { fixture.cleanUp() }
        fixture.registry.isAvailable = false
        let screenCommand = try Self.addCommand("click-it", kind: .screen, script: "echo ran\n", to: fixture.library)
        let result = await fixture.runner.run(screenCommand, inputs: [:], startedBy: .elf(name: "Juniper"))
        #expect(result == KitCommandResult(outcome: .failed, summary: "elfhub's screen steps aren't available right now."))
    }

    // MARK: The kit tool

    private static func makeToolContext() throws -> (toolContext: ElfToolContext, cleanUp: () -> Void) {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        var configuration = home.readConfiguration()
        configuration.identity.name = "Juniper"
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: configuration),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "set it up",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        return (toolContext, { try? FileManager.default.removeItem(at: home.directory) })
    }

    private static func kitTool(_ fixture: Fixture, actionModeOn: Bool = true) -> KitTool {
        KitTool(
            library: fixture.library,
            runner: fixture.runner,
            isActionModeEnabled: { actionModeOn },
            hasAccessibilityPermission: { true },
            screenWork: nil
        )
    }

    @Test func theKitToolRunsACommandAndReportsItInALine() async throws {
        let fixture = Self.makeFixture()
        defer { fixture.cleanUp() }
        let (toolContext, cleanUpContext) = try Self.makeToolContext()
        defer { cleanUpContext() }
        _ = try Self.addCommand("greet", inputs: "name: who", script: "echo \"hi $ELFHUB_INPUT_NAME\"\n", to: fixture.library)

        let outcome = try await Self.kitTool(fixture).run(
            argumentsJSON: #"{"command":"tools/greet","inputs":{"name":"Ada"}}"#,
            context: toolContext
        )
        #expect(!outcome.isFailure)
        #expect(outcome.resultText == "tools/greet done: hi Ada")
        #expect(outcome.chatNotes == ["ran tools/greet"])
        // A terminal command didn't touch the screen.
        #expect(!toolContext.turnEffectLedger.didActOnScreen)
        #expect(!outcome.invalidatesEarlierGuidance)
    }

    @Test func theKitToolListsAKitAndExplainsWhatsMissing() async throws {
        let fixture = Self.makeFixture()
        defer { fixture.cleanUp() }
        let (toolContext, cleanUpContext) = try Self.makeToolContext()
        defer { cleanUpContext() }
        _ = try Self.addCommand("greet", inputs: "name: who", script: "echo hi\n", to: fixture.library)
        let kitTool = Self.kitTool(fixture)

        let listing = try await kitTool.run(argumentsJSON: #"{"command":"tools"}"#, context: toolContext)
        #expect(listing.resultText.contains("- tools/greet(name): does greet"))

        let missingInput = try await kitTool.run(argumentsJSON: #"{"command":"tools/greet"}"#, context: toolContext)
        #expect(missingInput.isFailure)
        #expect(missingInput.resultText == "tools/greet needs name in inputs.")

        let unknownKit = try await kitTool.run(argumentsJSON: #"{"command":"photoshop"}"#, context: toolContext)
        #expect(unknownKit.resultText == "there's no kit called photoshop. your kits: tools.")

        let unknownCommand = try await kitTool.run(argumentsJSON: #"{"command":"tools/fly"}"#, context: toolContext)
        #expect(unknownCommand.resultText.hasSuffix("commands: tools/greet."))
        // Nothing ran.
        #expect(fixture.auditEntries().isEmpty)
    }

    @Test func aScreenCommandNeedsActionModeWhenAnElfRunsIt() async throws {
        let fixture = Self.makeFixture()
        defer { fixture.cleanUp() }
        let (toolContext, cleanUpContext) = try Self.makeToolContext()
        defer { cleanUpContext() }
        _ = try Self.addCommand("click-it", kind: .screen, script: "echo clicked\n", to: fixture.library)

        let refused = try await Self.kitTool(fixture, actionModeOn: false).run(argumentsJSON: #"{"command":"tools/click-it"}"#, context: toolContext)
        #expect(refused.isFailure)
        #expect(refused.resultText.contains("action mode is off"))
        #expect(fixture.auditEntries().isEmpty)

        let done = try await Self.kitTool(fixture).run(argumentsJSON: #"{"command":"tools/click-it"}"#, context: toolContext)
        #expect(done.resultText == "tools/click-it done: clicked")
        #expect(done.invalidatesEarlierGuidance)
        #expect(toolContext.turnEffectLedger.didActOnScreen)
    }

    @Test func aFailedCommandWithoutTheScreenAgentIsReportedAsFailed() async throws {
        let fixture = Self.makeFixture()
        defer { fixture.cleanUp() }
        let (toolContext, cleanUpContext) = try Self.makeToolContext()
        defer { cleanUpContext() }
        _ = try Self.addCommand("broken", kind: .screen, script: "echo \"elfhub act: couldn't find the element with id x.\" >&2\nexit 1\n", to: fixture.library)
        let outcome = try await Self.kitTool(fixture).run(argumentsJSON: #"{"command":"tools/broken"}"#, context: toolContext)
        #expect(outcome.isFailure)
        #expect(outcome.resultText == "tools/broken didn't work: couldn't find the element with id x.")
    }

    @Test func aCommandsJobBecomesAScreenAgentHandOver() throws {
        let command = try #require(KitCommand.parse(slug: "load-extension", commandMarkdown: BuiltInKits.chromeLoadExtensionCommandMarkdown))
        let kit = Kit.parse(slug: "chrome", kitMarkdown: BuiltInKits.chromeKitMarkdown, commands: [command])
        let subtask = KitTool.screenAgentSubtask(
            for: command, of: kit,
            inputs: ["folder": "/Users/someone/Library/Application Support/elfhub/BrowserExtension"],
            whyHandedOver: "the folder picker didn't appear within 10 s."
        )
        #expect(subtask.task == command.description)
        #expect(subtask.doneWhen == "the extension connects to elfhub from that browser")
        #expect(subtask.contextFromElf.contains("folder: /Users/someone/Library/Application Support/elfhub/BrowserExtension"))
        #expect(subtask.contextFromElf.contains("the packaged command stopped here: the folder picker didn't appear within 10 s."))
    }
}
