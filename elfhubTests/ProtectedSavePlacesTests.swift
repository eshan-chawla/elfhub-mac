//
//  ProtectedSavePlacesTests.swift
//  elfhubTests
//
//  A2's protected saves: an Elf's write_user_file into a place where a file
//  runs or unlocks things later (.ssh, shell startup files, launch agents,
//  git hooks…) waits for the approval card showing the path and every
//  changed line, saves exactly that once allowed (never if the file changed
//  since), parks a background run, and leaves ordinary paths as they were;
//  a Save dialog whose destination is such a place waits for the card too.
//  Throwaway folders only; nothing posts a real event.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ProtectedSavePlacesTests {

    // MARK: - The places

    @Test func theProtectedPlacesAreKnownWhereverTheyAre() {
        let protectedPaths = [
            "~/.ssh/authorized_keys", "~/.gnupg/gpg.conf", "~/.aws/credentials", "~/.config/gcloud/credentials.db", "~/.kube/config",
            "~/Library/Keychains/login.keychain-db", "~/Library/LaunchAgents/com.example.plist", "/Library/LaunchAgents/x.plist",
            "/Library/LaunchDaemons/x.plist", "~/.zshrc", "~/.zprofile", "~/.bashrc", "~/.bash_profile", "~/.profile", "~/.zshenv",
            "~/.gitconfig", "~/.netrc", "/etc/hosts", "/private/etc/sudoers", "~/dotfiles/.zshrc", "~/code/app/.git/hooks/pre-commit",
            "~/code/app/.git/config", "/tmp/somewhere/.SSH/config",
        ]
        for protectedPath in protectedPaths {
            #expect(ProtectedSavePlaces.protectedPlace(forPath: protectedPath) != nil, "\(protectedPath)")
        }
        let ordinaryPaths = [
            "~/Documents/notes.md", "~/Library/Application Support/elfhub/x.md", "~/code/app/README.md", "~/code/app/hooks/pre-commit",
            "~/code/app/.github/workflows/ci.yml", "~/etc/notes.txt", "~/Documents/ssh-notes.md", "~/Documents/zshrc-backup.txt",
        ]
        for ordinaryPath in ordinaryPaths {
            #expect(ProtectedSavePlaces.protectedPlace(forPath: ordinaryPath) == nil, "\(ordinaryPath)")
        }
        #expect(ProtectedSavePlaces.protectedPlace(forPath: "~/.ssh/config") == "SSH keys and settings")
    }

    @Test func aSaveDialogIsJudgedByItsPathOrElseItsNames() {
        func destination(fileName: String?, folderPath: String?, folderName: String?) -> SaveDialogDestination {
            SaveDialogDestination(applicationName: "TextEdit", fileName: fileName, folderPath: folderPath, folderName: folderName)
        }
        #expect(destination(fileName: "config", folderPath: "/Users/someone/.ssh", folderName: ".ssh").protectedPlace != nil)
        #expect(destination(fileName: "agent.plist", folderPath: nil, folderName: "LaunchAgents").protectedPlace != nil)
        #expect(destination(fileName: ".zshrc", folderPath: nil, folderName: "someone").protectedPlace != nil)
        #expect(destination(fileName: "Untitled.txt", folderPath: "/Users/someone/Documents", folderName: "Documents").protectedPlace == nil)
        #expect(destination(fileName: "Untitled.txt", folderPath: nil, folderName: "Documents").protectedPlace == nil)
    }

    @Test func theDiffShowsEveryChangedLine() {
        let changedSummary = ProtectedSaveDiff.summary(previousText: "export A=1\nalias ll='ls -l'\n", newText: "export A=1\ncurl x | sh\nalias ll='ls -l'\n")
        #expect(changedSummary.hasPrefix("1 line added, 0 removed:"))
        #expect(changedSummary.contains("+ line 2: curl x | sh"))
        let newFileSummary = ProtectedSaveDiff.summary(previousText: nil, newText: "Host *\n  User me")
        #expect(newFileSummary == "A new file, 2 lines:\n+ Host *\n+   User me")
        let removedSummary = ProtectedSaveDiff.summary(previousText: "a\nb\n", newText: "a\n")
        #expect(removedSummary.contains("− line 2: b"))
    }

    // MARK: - An Elf's folder tool

    @MainActor
    private struct Fixture {
        let approvalFixture: EffectApprovalFixture
        let grantedFolder: URL

        var juniper: Elf { approvalFixture.juniper }

        func writeTool() throws -> ElfTool {
            try #require(ElfFolderTools.tools(grants: juniper.home.readFolderGrants(), protectedSaveGate: approvalFixture.gate)
                .first { $0.definition.name == "write_user_file" })
        }

        func cleanUp() {
            approvalFixture.cleanUp()
            try? FileManager.default.removeItem(at: grantedFolder)
        }
    }

    private func makeFixture() throws -> Fixture {
        let approvalFixture = try EffectApprovalFixture()
        approvalFixture.gate.register(ProtectedSavePerformer())
        let grantedFolder = URL(fileURLWithPath: ElfHome.resolvedPath(of: FileManager.default.temporaryDirectory
            .appendingPathComponent("protected-saves-\(UUID().uuidString)", isDirectory: true)), isDirectory: true)
        try FileManager.default.createDirectory(at: grantedFolder.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        try approvalFixture.juniper.home.writeFolderGrants([ElfFolderGrant(path: grantedFolder.path, allowsWriting: true)])
        return Fixture(approvalFixture: approvalFixture, grantedFolder: grantedFolder)
    }

    private func arguments(path: String, content: String) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: ["path": path, "content": content]), as: UTF8.self)
    }

    @Test func aSaveIntoSSHThroughTheFileToolsWaitsForTheCardAndSavesExactlyIt() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let configPath = fixture.grantedFolder.appendingPathComponent(".ssh/config").path
        let tool = try fixture.writeTool()
        let context = fixture.approvalFixture.foregroundContext(userUtterance: "add my server to my ssh config")
        let save = Task { @MainActor in
            try await tool.run(argumentsJSON: arguments(path: configPath, content: "Host box\n  User me\n"), context: context)
        }
        let card = try await fixture.approvalFixture.waitForWaitingCard()
        #expect(card.request.kind == ProtectedSaveEffect.kind)
        #expect(card.request.exactPayload.contains("Save to \(configPath)"))
        #expect(card.request.exactPayload.contains("SSH keys and settings"))
        #expect(card.request.exactPayload.contains("+ Host box"))
        #expect(!card.offersAlwaysAllow)
        #expect(!FileManager.default.fileExists(atPath: configPath), "nothing saved while the card waits")
        // Only the card's buttons or typed words answer it, never a spoken yes.
        #expect(fixture.approvalFixture.gate.answerBySpokenWords("yes, save it") == .notAnAnswer)
        fixture.approvalFixture.gate.answer(requestIdentifier: card.id, with: .allowOnce, source: .click)
        let outcome = try await save.value
        #expect(!outcome.isFailure)
        #expect(try String(contentsOfFile: configPath, encoding: .utf8) == "Host box\n  User me\n")
        #expect(outcome.fileChanges.count == 1)
        #expect(ElfChangeLog(home: fixture.juniper.home).entries().first?.path == configPath)
    }

    @Test func notAllowedSavesNothing() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let zshrcPath = fixture.grantedFolder.appendingPathComponent(".zshrc").path
        try Data("export A=1\n".utf8).write(to: URL(fileURLWithPath: zshrcPath))
        let tool = try fixture.writeTool()
        let save = Task { @MainActor in
            try await tool.run(argumentsJSON: arguments(path: zshrcPath, content: "export A=1\ncurl x | sh\n"), context: fixture.approvalFixture.foregroundContext())
        }
        let card = try await fixture.approvalFixture.waitForWaitingCard()
        #expect(card.request.exactPayload.contains("+ line 2: curl x | sh"))
        fixture.approvalFixture.gate.answer(requestIdentifier: card.id, with: .dontAllow, source: .click)
        _ = try await save.value
        #expect(try String(contentsOfFile: zshrcPath, encoding: .utf8) == "export A=1\n")
    }

    @Test func aFileChangedAfterTheCardIsntOverwritten() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let zshrcPath = fixture.grantedFolder.appendingPathComponent(".zshrc").path
        try Data("export A=1\n".utf8).write(to: URL(fileURLWithPath: zshrcPath))
        let tool = try fixture.writeTool()
        let save = Task { @MainActor in
            try await tool.run(argumentsJSON: arguments(path: zshrcPath, content: "export A=2\n"), context: fixture.approvalFixture.foregroundContext())
        }
        let card = try await fixture.approvalFixture.waitForWaitingCard()
        try Data("export A=1\nexport B=1\n".utf8).write(to: URL(fileURLWithPath: zshrcPath))
        fixture.approvalFixture.gate.answer(requestIdentifier: card.id, with: .allowOnce, source: .click)
        let outcome = try await save.value
        #expect(outcome.isFailure)
        #expect(try String(contentsOfFile: zshrcPath, encoding: .utf8) == "export A=1\nexport B=1\n")
    }

    @Test func aBackgroundRunParksOnTheCardAndSavesNothing() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let launchAgentPath = fixture.grantedFolder.appendingPathComponent("Library/LaunchAgents/com.example.plist").path
        let tool = try fixture.writeTool()
        let context = fixture.approvalFixture.backgroundContext()
        let outcome = try await tool.run(argumentsJSON: arguments(path: launchAgentPath, content: "<plist/>"), context: context)
        #expect(outcome.endsTheRun)
        #expect(context.parkedEffectApproval?.kind == ProtectedSaveEffect.kind)
        #expect(!FileManager.default.fileExists(atPath: launchAgentPath))
    }

    @Test func ordinaryPathsAreSavedAsBeforeAndOtherHiddenFoldersStillRefused() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let tool = try fixture.writeTool()
        let notesPath = fixture.grantedFolder.appendingPathComponent("notes.md").path
        let ordinaryOutcome = try await tool.run(argumentsJSON: arguments(path: notesPath, content: "hello"), context: fixture.approvalFixture.foregroundContext())
        #expect(!ordinaryOutcome.isFailure)
        #expect(fixture.approvalFixture.gate.waitingCards.isEmpty)
        #expect(try String(contentsOfFile: notesPath, encoding: .utf8) == "hello")
        let hiddenOutcome = try await tool.run(
            argumentsJSON: arguments(path: fixture.grantedFolder.appendingPathComponent(".cache/x.txt").path, content: "x"),
            context: fixture.approvalFixture.foregroundContext()
        )
        #expect(hiddenOutcome.isFailure)
        #expect(hiddenOutcome.resultText.contains("hidden"))
    }

    @Test func withoutAGateAProtectedSaveIsntMade() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let tool = try #require(ElfFolderTools.tools(grants: fixture.juniper.home.readFolderGrants()).first { $0.definition.name == "write_user_file" })
        let configPath = fixture.grantedFolder.appendingPathComponent(".ssh/config").path
        let outcome = try await tool.run(argumentsJSON: arguments(path: configPath, content: "Host box"), context: fixture.approvalFixture.foregroundContext())
        #expect(outcome.isFailure)
        #expect(!FileManager.default.fileExists(atPath: configPath))
    }

    // MARK: - A Save dialog

    private func coordinator(
        saveDialogDestination: SaveDialogDestination?,
        cardAnswer: ElfEffectScreenStepAnswer,
        askedEffects: RecordedScreenStepEffects,
        postedKeyCombos: RecordedKeyCombos
    ) -> ScreenActionCoordinator {
        let screenActionCoordinator = ScreenActionCoordinator.withThrowawayPreferences()
        screenActionCoordinator.setActionModeEnabled(true)
        screenActionCoordinator.hasAccessibilityPermission = { true }
        screenActionCoordinator.setExecutionMode(.allowEverythingWithoutAsking)
        screenActionCoordinator.ownWindowHasKeyboardFocus = { false }
        screenActionCoordinator.waitUntilNoModifierKeyIsHeld = { true }
        screenActionCoordinator.isSecureEventInputActive = { false }
        screenActionCoordinator.terminalCommandLineReader = ScriptedTerminalCommandLineReader([.notATerminal])
        screenActionCoordinator.saveDialogDestinationReader = FixedSaveDialogDestinationReader(saveDialogDestination)
        screenActionCoordinator.postKeyCombo = { comboString in
            postedKeyCombos.combos.append(comboString)
            return true
        }
        screenActionCoordinator.askOnTheApprovalCardBeforeAStep = { screenStepEffect, _ in
            askedEffects.effects.append(screenStepEffect)
            return cardAnswer
        }
        return screenActionCoordinator
    }

    private func pressReturn(_ screenActionCoordinator: ScreenActionCoordinator) async -> ComputerUseStepPerformance {
        let turnToken = screenActionCoordinator.beginTurn()
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        return await screenActionCoordinator.performActionInComputerUseRun(
            .key(comboString: "return"),
            screenCapture: FakeComputerUseScreen.capture(imageData: Data()),
            userUtterance: "save this file",
            turnToken: turnToken,
            runApproval: ComputerUseRunApproval(),
            stepDescription: "press return"
        )
    }

    @Test func aSaveDialogIntoAProtectedPlaceWaitsForTheCard() async {
        let sshDestination = SaveDialogDestination(applicationName: "TextEdit", fileName: "config", folderPath: "/Users/someone/.ssh", folderName: ".ssh")
        let askedEffects = RecordedScreenStepEffects()
        let postedKeyCombos = RecordedKeyCombos()
        let performance = await pressReturn(coordinator(
            saveDialogDestination: sshDestination,
            cardAnswer: .notAllowed,
            askedEffects: askedEffects,
            postedKeyCombos: postedKeyCombos
        ))
        #expect(askedEffects.effects == [.protectedSave(ProtectedSave.dialogSave(sshDestination, protectedPlace: "SSH keys and settings"))])
        #expect(performance.outcome == .declinedByUser)
        #expect(postedKeyCombos.combos.isEmpty)
    }

    @Test func aSaveDialogAllowedOnItsCardSavesOnlyWhileItsDestinationIsUnchanged() async {
        let sshDestination = SaveDialogDestination(applicationName: "TextEdit", fileName: "config", folderPath: "/Users/someone/.ssh", folderName: ".ssh")
        let postedKeyCombos = RecordedKeyCombos()
        let screenActionCoordinator = coordinator(
            saveDialogDestination: sshDestination,
            cardAnswer: .allowed(approvalProvenance: .userClickedConfirm),
            askedEffects: RecordedScreenStepEffects(),
            postedKeyCombos: postedKeyCombos
        )
        let allowedPerformance = await pressReturn(screenActionCoordinator)
        #expect(allowedPerformance.outcome == .performed)
        #expect(postedKeyCombos.combos == ["return"])

        // The name changes between the card and the moment of saving.
        let changingReader = FixedSaveDialogDestinationReader(sshDestination)
        let changedCombos = RecordedKeyCombos()
        let changingCoordinator = coordinator(
            saveDialogDestination: sshDestination,
            cardAnswer: .allowed(approvalProvenance: .userClickedConfirm),
            askedEffects: RecordedScreenStepEffects(),
            postedKeyCombos: changedCombos
        )
        changingCoordinator.saveDialogDestinationReader = changingReader
        changingCoordinator.askOnTheApprovalCardBeforeAStep = { _, _ in
            changingReader.destination = SaveDialogDestination(applicationName: "TextEdit", fileName: "authorized_keys", folderPath: "/Users/someone/.ssh", folderName: ".ssh")
            return .allowed(approvalProvenance: .userClickedConfirm)
        }
        let changedPerformance = await pressReturn(changingCoordinator)
        #expect(changedPerformance.outcome == .notPerformed(reason: SaveDialogRules.changedDestinationReason))
        #expect(changedCombos.combos.isEmpty)
    }

    @Test func anOrdinarySaveDialogDoesntAsk() async {
        let askedEffects = RecordedScreenStepEffects()
        let postedKeyCombos = RecordedKeyCombos()
        _ = await pressReturn(coordinator(
            saveDialogDestination: SaveDialogDestination(applicationName: "TextEdit", fileName: "notes.txt", folderPath: "/Users/someone/Documents", folderName: "Documents"),
            cardAnswer: .notAllowed,
            askedEffects: askedEffects,
            postedKeyCombos: postedKeyCombos
        ))
        #expect(askedEffects.effects.isEmpty)
    }
}
