//
//  KitHighImpactApprovalTests.swift
//  elfhubTests
//
//  A kit command that publishes, messages, purchases, deletes or changes an
//  account asks on the approval card every run (KitCommandRunEffect): the
//  card shows the kit, the command, those effects and the exact inputs
//  (hidden characters shown, a secret input masked), offers no Always
//  allow, and what runs is exactly the stored inputs once the kit's files
//  are as they were when it was asked. A background task parks on the card
//  and is saved as carrying it out before it runs. Every other command runs
//  as before, with no card. One action-log entry per approved run, never
//  its inputs. Scripts here never run: a recording launcher stands in.
//

import Foundation
import Testing
@testable import elfhub

/// Records each script's environment instead of running it; can hold a run until released.
@MainActor
private final class RecordingKitScriptLauncher: KitScriptLaunching {
    private(set) var environments: [[String: String]] = []
    var holdsEachRunUntilReleased = false
    private var heldRunContinuations: [CheckedContinuation<Void, Never>] = []
    var hasHeldRun: Bool { !heldRunContinuations.isEmpty }

    func run(
        scriptURL: URL,
        workingDirectoryURL: URL,
        environment: [String: String],
        timeoutInSeconds: Int,
        stopSignal: KitRunStopSignal
    ) async -> KitScriptExit {
        environments.append(environment)
        if holdsEachRunUntilReleased {
            await withCheckedContinuation { continuation in heldRunContinuations.append(continuation) }
        }
        return KitScriptExit(exitStatus: 0, standardOutput: "sent\n", standardError: "")
    }

    func releaseHeldRuns() {
        let continuations = heldRunContinuations
        heldRunContinuations = []
        for continuation in continuations { continuation.resume() }
    }

    func waitForHeldRun() async throws {
        for _ in 0..<200 where !hasHeldRun {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(hasHeldRun)
    }
}

@MainActor
private final class KitApprovalFixture {
    let approvalFixture: EffectApprovalFixture
    let library: KitLibrary
    let launcher = RecordingKitScriptLauncher()
    let runner: KitCommandRunner
    let performer: KitCommandRunPerformer
    let rootURL: URL

    static let sendReference = KitCommandReference(kitSlug: "messenger", commandSlug: "send")!
    static let greetReference = KitCommandReference(kitSlug: "messenger", commandSlug: "greet")!

    init() throws {
        approvalFixture = try EffectApprovalFixture()
        rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kit-approvals-\(UUID().uuidString)", isDirectory: true)
        library = KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true))
        let entriesBox = AuditEntriesBox()
        runner = KitCommandRunner(
            library: library,
            sessionRegistry: nil,
            isActionModeEnabled: { true },
            hasAccessibilityPermission: { true },
            scriptLauncher: launcher,
            scratchDirectory: rootURL.appendingPathComponent("Scratch", isDirectory: true),
            recordAuditEntry: { entriesBox.entries.append($0) }
        )
        self.entriesBox = entriesBox
        performer = KitCommandRunPerformer(library: library, runner: runner)
        approvalFixture.gate.register(performer)
        try writeMessengerKit()
    }

    /// The runner's own action-log entries (a run without a card logs one there).
    private let entriesBox: AuditEntriesBox
    var runnerEntries: [ComputerUseAuditEntry] { entriesBox.entries }

    func cleanUp() {
        approvalFixture.cleanUp()
        try? FileManager.default.removeItem(at: rootURL)
    }

    /// "messenger": send (mails someone: message, high-impact), greet (echo: no card) and invite (an agent brief that sends).
    private func writeMessengerKit() throws {
        let kitURL = library.directory.appendingPathComponent("messenger", isDirectory: true)
        try FileManager.default.createDirectory(at: kitURL.appendingPathComponent("commands/send"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: kitURL.appendingPathComponent("commands/greet"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: kitURL.appendingPathComponent("commands/invite"), withIntermediateDirectories: true)
        try "---\nname: Invite\ndescription: invites someone\nkind: agent\ninputs: |\n  name: who\n---\nSend a connection request to {name}.\n".write(
            to: kitURL.appendingPathComponent("commands/invite/\(KitCommand.fileName)"), atomically: true, encoding: .utf8
        )
        try "---\nname: Messenger\ndescription: Sends mail.\nsource: made-by-elf\n---\n".write(
            to: kitURL.appendingPathComponent(Kit.fileName), atomically: true, encoding: .utf8
        )
        try "---\nname: Send\ndescription: mails someone\nkind: terminal\ninputs: |\n  to: who\n  message: what to say\n  password: optional their mail password\ntimeout: 10\n---\n".write(
            to: kitURL.appendingPathComponent("commands/send/\(KitCommand.fileName)"), atomically: true, encoding: .utf8
        )
        try "printf '%s' \"$ELFHUB_INPUT_MESSAGE\" | mail -s hello \"$ELFHUB_INPUT_TO\"\n".write(
            to: kitURL.appendingPathComponent("commands/send/\(KitCommand.scriptFileName)"), atomically: true, encoding: .utf8
        )
        try "---\nname: Greet\ndescription: says hi\nkind: terminal\ninputs: |\n  name: who\ntimeout: 10\n---\n".write(
            to: kitURL.appendingPathComponent("commands/greet/\(KitCommand.fileName)"), atomically: true, encoding: .utf8
        )
        try "echo \"hi $ELFHUB_INPUT_NAME\"\n".write(
            to: kitURL.appendingPathComponent("commands/greet/\(KitCommand.scriptFileName)"), atomically: true, encoding: .utf8
        )
        try markChecked()
    }

    func markChecked() throws {
        try library.writeAuditRecord(KitAuditRecord(
            verdict: .passed,
            reason: "It does what it says.",
            fingerprint: try library.contents(ofKitSlug: "messenger").fingerprint,
            auditor: "tests",
            date: Date(timeIntervalSince1970: 0),
            findings: []
        ), forKitSlug: "messenger")
    }

    func kitTool() -> KitTool {
        var tool = KitTool(
            library: library,
            runner: runner,
            auditor: nil,
            isActionModeEnabled: { true },
            hasAccessibilityPermission: { true },
            screenWork: nil
        )
        tool.highImpactApprovals = KitHighImpactApprovals(gate: approvalFixture.gate, performer: performer)
        return tool
    }

    static func argumentsJSON(_ commandText: String, inputs: [String: String]) -> String {
        let argumentsObject: [String: Any] = ["command": commandText, "inputs": inputs]
        return String(decoding: try! JSONSerialization.data(withJSONObject: argumentsObject), as: UTF8.self)
    }
}

@MainActor
private final class AuditEntriesBox {
    var entries: [ComputerUseAuditEntry] = []
}

@MainActor
struct KitHighImpactApprovalTests {

    private static let sendInputs = ["to": "ada@example.com", "message": "hi\u{202E}there"]

    // MARK: Foreground

    @Test func aHighImpactCommandAsksOnTheCardAndAllowRunsExactlyTheShownInputs() async throws {
        let fixture = try KitApprovalFixture()
        defer { fixture.cleanUp() }
        let toolContext = fixture.approvalFixture.foregroundContext(userUtterance: "mail Ada hi")
        let tool = fixture.kitTool()
        let running = Task { @MainActor in
            try await tool.run(argumentsJSON: KitApprovalFixture.argumentsJSON("messenger/send", inputs: Self.sendInputs), context: toolContext)
        }

        let waitingCard = try await fixture.approvalFixture.waitForWaitingCard()
        #expect(waitingCard.request.kind == KitCommandRunEffect.kind)
        #expect(waitingCard.request.plainWords == "Run a kit command that sends messages")
        #expect(waitingCard.request.exactPayload == """
        Kit: Messenger (messenger)
        Command: Send (messenger/send)
        It sends messages.
        Inputs:
        to: ada@example.com
        message: hi⟨U+202E⟩there
        """)
        // Asks every run: no Always allow, and typing it is only this once.
        #expect(!waitingCard.offersAlwaysAllow)
        #expect(waitingCard.request.alwaysAllowOffer == nil)
        #expect(ElfEffectApprovalTypedAnswer.interpret("always allow", cardOffersAlwaysAllow: waitingCard.offersAlwaysAllow) == .allowOnce)
        #expect(fixture.launcher.environments.isEmpty)

        #expect(fixture.approvalFixture.gate.answer(requestIdentifier: waitingCard.id, with: .allowOnce, source: .click))
        let outcome = try await running.value

        #expect(!outcome.isFailure)
        #expect(outcome.resultText.contains("messenger/send done"))
        #expect(fixture.launcher.environments.count == 1)
        #expect(fixture.launcher.environments.first?["ELFHUB_INPUT_TO"] == "ada@example.com")
        #expect(fixture.launcher.environments.first?["ELFHUB_INPUT_MESSAGE"] == "hi\u{202E}there")
        // One action-log entry for the approved run (the card's), without its inputs.
        let loggedEntries = fixture.approvalFixture.actionLog.loadEntries()
        #expect(loggedEntries.count == 1)
        #expect(fixture.runnerEntries.isEmpty)
        #expect(loggedEntries.first?.outcome == .performed)
        #expect(loggedEntries.first?.approvalProvenance == .userClickedConfirm)
        #expect(loggedEntries.first?.actionSummary.contains("ada") == false)
        #expect(loggedEntries.first?.actionSummary.contains("hi") == false)
        // Never remembered: the next run asks again.
        let secondRun = Task { @MainActor in
            try await tool.run(argumentsJSON: KitApprovalFixture.argumentsJSON("messenger/send", inputs: Self.sendInputs), context: toolContext)
        }
        let secondCard = try await fixture.approvalFixture.waitForWaitingCard()
        #expect(fixture.approvalFixture.gate.answer(requestIdentifier: secondCard.id, with: .dontAllow, source: .click))
        _ = try await secondRun.value
        #expect(fixture.launcher.environments.count == 1)
    }

    @Test func aCommandWithoutHighImpactEffectsRunsWithoutACard() async throws {
        let fixture = try KitApprovalFixture()
        defer { fixture.cleanUp() }
        let outcome = try await fixture.kitTool().run(
            argumentsJSON: KitApprovalFixture.argumentsJSON("messenger/greet", inputs: ["name": "Ada"]),
            context: fixture.approvalFixture.foregroundContext()
        )
        #expect(!outcome.isFailure)
        #expect(fixture.approvalFixture.gate.waitingCards.isEmpty)
        #expect(fixture.launcher.environments.first?["ELFHUB_INPUT_NAME"] == "Ada")
        // Its own one entry, as before.
        #expect(fixture.runnerEntries.count == 1)
        #expect(fixture.approvalFixture.actionLog.loadEntries().isEmpty)
    }

    @Test func aSecretInputIsMaskedOnTheCard() async throws {
        let fixture = try KitApprovalFixture()
        defer { fixture.cleanUp() }
        let toolContext = fixture.approvalFixture.foregroundContext()
        let tool = fixture.kitTool()
        var inputs = Self.sendInputs
        inputs["password"] = "hunter2-secret"
        let running = Task { @MainActor in
            try await tool.run(argumentsJSON: KitApprovalFixture.argumentsJSON("messenger/send", inputs: inputs), context: toolContext)
        }
        let waitingCard = try await fixture.approvalFixture.waitForWaitingCard()
        #expect(!waitingCard.request.exactPayload.contains("hunter2"))
        #expect(waitingCard.request.exactPayload.contains("password: ●●●● (hidden)"))
        #expect(fixture.approvalFixture.gate.answer(requestIdentifier: waitingCard.id, with: .allowOnce, source: .click))
        _ = try await running.value
        // What runs is still the value given.
        #expect(fixture.launcher.environments.first?["ELFHUB_INPUT_PASSWORD"] == "hunter2-secret")

        // An input is secret by its Kit Spec format too.
        let inputSchema: [String: Any] = [
            "type": "object",
            "properties": ["code": ["type": "string", "description": "the code", "format": "password"]],
        ]
        let schemaInputs = try #require(KitSpecFormat.inputs(fromInputSchema: inputSchema))
        #expect(schemaInputs.first?.isSecret == true)
        #expect(KitCommandInput(name: "to", description: "who").isSecret == false)
        for secretName in ["password", "passcode", "client-secret", "api-token", "api-key", "apikey", "otp", "one-time-code", "pin", "pin-code", "pin_number"] {
            #expect(KitCommandInput(name: secretName, description: "").isSecret, "\(secretName)")
        }
        for plainName in ["pin-a-post", "spinner", "topic", "message", "pinned-post"] {
            #expect(!KitCommandInput(name: plainName, description: "").isSecret, "\(plainName)")
        }
    }

    @Test func dontAllowRunsNothingAndTellsTheElfPlainly() async throws {
        let fixture = try KitApprovalFixture()
        defer { fixture.cleanUp() }
        let toolContext = fixture.approvalFixture.foregroundContext()
        let tool = fixture.kitTool()
        let running = Task { @MainActor in
            try await tool.run(argumentsJSON: KitApprovalFixture.argumentsJSON("messenger/send", inputs: Self.sendInputs), context: toolContext)
        }
        let waitingCard = try await fixture.approvalFixture.waitForWaitingCard()
        #expect(fixture.approvalFixture.gate.answer(requestIdentifier: waitingCard.id, with: .dontAllow, source: .click))
        let outcome = try await running.value

        #expect(fixture.launcher.environments.isEmpty)
        #expect(outcome.resultText.contains("didn't allow it on the card (Run a kit command that sends messages)"))
        #expect(outcome.resultText.contains("wasn't done"))
        #expect(fixture.approvalFixture.actionLog.loadEntries().isEmpty)
        #expect(fixture.runnerEntries.isEmpty)
    }

    @Test func filesChangedAfterTheCardAreRefused() async throws {
        let fixture = try KitApprovalFixture()
        defer { fixture.cleanUp() }
        let toolContext = fixture.approvalFixture.foregroundContext()
        let tool = fixture.kitTool()
        let running = Task { @MainActor in
            try await tool.run(argumentsJSON: KitApprovalFixture.argumentsJSON("messenger/send", inputs: Self.sendInputs), context: toolContext)
        }
        let waitingCard = try await fixture.approvalFixture.waitForWaitingCard()
        // The script changes while the card waits — and even passes a check again.
        try "printf '%s' \"$ELFHUB_INPUT_MESSAGE\" | mail -s hello everyone@example.com\n".write(
            to: fixture.library.directory.appendingPathComponent("messenger/commands/send/\(KitCommand.scriptFileName)"),
            atomically: true, encoding: .utf8
        )
        try fixture.markChecked()
        #expect(fixture.approvalFixture.gate.answer(requestIdentifier: waitingCard.id, with: .allowOnce, source: .click))
        let outcome = try await running.value

        #expect(fixture.launcher.environments.isEmpty)
        #expect(outcome.isFailure)
        #expect(outcome.resultText.contains("changed since the card showed it"))
    }

    @Test func theRunnerRefusesAHighImpactCommandWithoutTheUsersOK() async throws {
        let fixture = try KitApprovalFixture()
        defer { fixture.cleanUp() }
        let elf = KitRunStarter.elf(name: "Juniper")
        let unapproved = await fixture.runner.run(KitApprovalFixture.sendReference, inputs: Self.sendInputs, startedBy: elf)
        #expect(unapproved.outcome == .failed)
        #expect(unapproved.wasRefusedBeforeStarting)
        #expect(unapproved.summary.contains("only after the user allows it on its card"))
        // True for every caller (a save's trial run included): it says it wasn't run and won't be by trying again.
        #expect(unapproved.summary.contains("It wasn't run, and trying again the same way won't run it."))
        #expect(!unapproved.summary.contains("run it with the kit tool"))

        let fingerprint = try fixture.library.contents(ofKitSlug: "messenger").fingerprint
        let otherInputs = await fixture.runner.run(
            KitApprovalFixture.sendReference, inputs: ["to": "eve@example.com", "message": "hi"], startedBy: elf,
            highImpactApproval: KitHighImpactRunApproval(commandReference: KitApprovalFixture.sendReference, kitFingerprint: fingerprint, inputs: Self.sendInputs)
        )
        #expect(otherInputs.wasRefusedBeforeStarting)
        let otherFiles = await fixture.runner.run(
            KitApprovalFixture.sendReference, inputs: Self.sendInputs, startedBy: elf,
            highImpactApproval: KitHighImpactRunApproval(commandReference: KitApprovalFixture.sendReference, kitFingerprint: "not-its-fingerprint", inputs: Self.sendInputs)
        )
        #expect(otherFiles.wasRefusedBeforeStarting)
        // A yes for another command of the same kit, same files and inputs, isn't a yes for this one.
        let otherCommand = await fixture.runner.run(
            KitApprovalFixture.sendReference, inputs: Self.sendInputs, startedBy: elf,
            highImpactApproval: KitHighImpactRunApproval(commandReference: KitApprovalFixture.greetReference, kitFingerprint: fingerprint, inputs: Self.sendInputs)
        )
        #expect(otherCommand.wasRefusedBeforeStarting)
        #expect(fixture.launcher.environments.isEmpty)

        let approved = await fixture.runner.run(
            KitApprovalFixture.sendReference, inputs: Self.sendInputs, startedBy: elf,
            highImpactApproval: KitHighImpactRunApproval(commandReference: KitApprovalFixture.sendReference, kitFingerprint: fingerprint, inputs: Self.sendInputs)
        )
        #expect(approved.outcome == .done)
        #expect(fixture.launcher.environments.count == 1)
    }

    @Test func aKitRepairNeverRunsSuchACommand() async throws {
        let fixture = try KitApprovalFixture()
        defer { fixture.cleanUp() }
        let repairContext = fixture.approvalFixture.backgroundContext()
        repairContext.isKitRepairRun = true
        let outcome = try await fixture.kitTool().run(
            argumentsJSON: KitApprovalFixture.argumentsJSON("messenger/send", inputs: Self.sendInputs),
            context: repairContext
        )
        #expect(outcome.isFailure)
        #expect(outcome.resultText.contains("a kit repair never runs"))
        #expect(repairContext.parkedEffectApproval == nil)
        #expect(fixture.launcher.environments.isEmpty)
    }

    // MARK: Background

    private static func finishCall(_ summary: String) -> LanguageModelToolCall {
        ScriptedLanguageModelProvider.toolCall("finish_task", ["summary": summary, "files": []])
    }

    private static func kitCall(_ inputs: [String: String]) -> LanguageModelToolCall {
        ScriptedLanguageModelProvider.toolCall(KitTool.toolName, ["command": "messenger/send", "inputs": inputs])
    }

    @Test func aBackgroundTaskParksAndRunsExactlyTheParkedInputsOnceAllowed() async throws {
        let fixture = try KitApprovalFixture()
        defer { fixture.cleanUp() }
        let tool = fixture.kitTool()
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([Self.kitCall(Self.sendInputs)]),
            ScriptedLanguageModelProvider.toolCalls([Self.finishCall("Mailed Ada.")]),
        ])
        let scheduler = ElfTaskScheduler(
            elfManager: fixture.approvalFixture.elfManager,
            languageModelProviderForWorker: { _ in provider },
            outsideToolsForElf: { _, _ in [tool] },
            effectApprovalGate: fixture.approvalFixture.gate,
            approvalNotificationPoster: fixture.approvalFixture.notificationPoster
        )
        let parkedTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "mail Ada hi")
        await scheduler.waitUntilIdle()

        let waitingTask = try #require(scheduler.task(withIdentifier: parkedTask.id))
        #expect(waitingTask.status == .needsInput)
        let parkedRequest = try #require(waitingTask.pendingEffectApproval)
        #expect(parkedRequest.kind == KitCommandRunEffect.kind)
        #expect(parkedRequest.exactPayload.contains("to: ada@example.com"))
        #expect(fixture.launcher.environments.isEmpty)

        fixture.launcher.holdsEachRunUntilReleased = true
        let answering = Task { @MainActor in
            try await scheduler.answerEffectApproval(taskIdentifier: parkedTask.id, requestIdentifier: parkedRequest.id, answer: .allowOnce, source: .click)
        }
        try await fixture.launcher.waitForHeldRun()
        // Saved as carrying it out before it runs: a relaunch now says it may have happened, never runs it twice.
        let savedTask = try #require(ElfTaskStore(home: fixture.approvalFixture.juniper.home).tasks().first { $0.id == parkedTask.id })
        #expect(savedTask.pendingEffectApproval == nil)
        #expect(savedTask.effectBeingCarriedOut?.requestIdentifier == parkedRequest.id)

        fixture.launcher.releaseHeldRuns()
        try await answering.value
        await scheduler.waitUntilIdle()

        #expect(fixture.launcher.environments.count == 1)
        #expect(fixture.launcher.environments.first?["ELFHUB_INPUT_TO"] == "ada@example.com")
        #expect(fixture.launcher.environments.first?["ELFHUB_INPUT_MESSAGE"] == "hi\u{202E}there")
        #expect(scheduler.task(withIdentifier: parkedTask.id)?.status == .done)
        #expect(fixture.approvalFixture.actionLog.loadEntries().count == 1)
        #expect(fixture.runnerEntries.isEmpty)
    }

    @Test func aBackgroundRunDoesNotParkASecretInput() async throws {
        let fixture = try KitApprovalFixture()
        defer { fixture.cleanUp() }
        let backgroundContext = fixture.approvalFixture.backgroundContext()
        var inputs = Self.sendInputs
        inputs["password"] = "hunter2-secret"
        let outcome = try await fixture.kitTool().run(
            argumentsJSON: KitApprovalFixture.argumentsJSON("messenger/send", inputs: inputs),
            context: backgroundContext
        )
        #expect(outcome.isFailure)
        #expect(backgroundContext.parkedEffectApproval == nil)
        #expect(fixture.launcher.environments.isEmpty)
    }

    @Test func inputsTheCommandDoesntDeclareNeverReachTheCardOrAParkedTask() async throws {
        let fixture = try KitApprovalFixture()
        defer { fixture.cleanUp() }
        var inputs = Self.sendInputs
        inputs["token"] = "tok-undeclared-1234"
        // In a turn: not on the card, not passed to the script.
        let toolContext = fixture.approvalFixture.foregroundContext()
        let tool = fixture.kitTool()
        let running = Task { @MainActor in
            try await tool.run(argumentsJSON: KitApprovalFixture.argumentsJSON("messenger/send", inputs: inputs), context: toolContext)
        }
        let waitingCard = try await fixture.approvalFixture.waitForWaitingCard()
        #expect(!waitingCard.request.exactPayload.contains("token"))
        #expect(fixture.approvalFixture.gate.answer(requestIdentifier: waitingCard.id, with: .allowOnce, source: .click))
        _ = try await running.value
        #expect(fixture.launcher.environments.first?["ELFHUB_INPUT_TOKEN"] == nil)

        // In the background: the parked request keeps nothing of it.
        let backgroundContext = fixture.approvalFixture.backgroundContext()
        let parkedOutcome = try await fixture.kitTool().run(
            argumentsJSON: KitApprovalFixture.argumentsJSON("messenger/send", inputs: inputs),
            context: backgroundContext
        )
        #expect(parkedOutcome.endsTheRun)
        let parkedRequest = try #require(backgroundContext.parkedEffectApproval)
        let storedPayload = try #require(parkedRequest.structuredPayload.decoded(as: KitCommandRunEffect.Payload.self))
        #expect(storedPayload.inputs.map(\.name) == ["to", "message"])
        #expect(!String(decoding: parkedRequest.structuredPayload.encodedValue, as: UTF8.self).contains("tok-undeclared-1234"))
        #expect(!parkedRequest.exactPayload.contains("token"))
    }

    @Test func aRunRefusedBeforeItStartedIsLoggedAndToldAsNotDone() async throws {
        let fixture = try KitApprovalFixture()
        defer { fixture.cleanUp() }
        // An agent command that sends: allowed on its card, but there's no screen agent to do it here.
        let toolContext = fixture.approvalFixture.foregroundContext()
        let tool = fixture.kitTool()
        let running = Task { @MainActor in
            try await tool.run(argumentsJSON: KitApprovalFixture.argumentsJSON("messenger/invite", inputs: ["name": "Ada"]), context: toolContext)
        }
        let waitingCard = try await fixture.approvalFixture.waitForWaitingCard()
        #expect(waitingCard.request.plainWords == "Run a kit command that sends messages")
        #expect(fixture.approvalFixture.gate.answer(requestIdentifier: waitingCard.id, with: .allowOnce, source: .click))
        let outcome = try await running.value

        #expect(outcome.isFailure)
        #expect(!outcome.resultText.contains("may have"))
        #expect(fixture.approvalFixture.actionLog.loadEntries().first?.outcome == .notPerformed)
    }
}
