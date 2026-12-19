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

    @Test func theLaterAddedPlacesAreKnownToo() {
        let protectedPaths = [
            "~/.config/git/config", "~/.git-credentials", "~/.config/fish/config.fish", "~/.config/fish/functions/ls.fish",
            "~/code/app/.envrc", "~/code/app/.vscode/tasks.json", "~/code/app/.husky/pre-commit", "~/.docker/config.json", "~/.npmrc",
            "~/code/app/.npmrc", "~/.pypirc", "~/.config/gh/hosts.yml", "~/.tmux.conf", "~/.vimrc", "~/.config/nvim/init.lua",
            "~/.config/nvim/init.vim",
        ]
        for protectedPath in protectedPaths {
            #expect(ProtectedSavePlaces.protectedPlace(forPath: protectedPath) != nil, "\(protectedPath)")
        }
        for ordinaryPath in ["~/code/app/.vscode/settings.json", "~/.config/nvim/lua/plugins.lua", "~/.docker/notes.md", "~/code/app/config.json"] {
            #expect(ProtectedSavePlaces.protectedPlace(forPath: ordinaryPath) == nil, "\(ordinaryPath)")
        }
        // A Save dialog's names alone.
        #expect(ProtectedSavePlaces.protectedPlace(forFileName: "config.json", folderName: ".docker") != nil)
        #expect(ProtectedSavePlaces.protectedPlace(forFileName: "tasks.json", folderName: ".vscode") != nil)
        #expect(ProtectedSavePlaces.protectedPlace(forFileName: "init.lua", folderName: "nvim") != nil)
        #expect(ProtectedSavePlaces.protectedPlace(forFileName: "pre-commit", folderName: ".husky") != nil)
    }

    /// A folder git was told to run hooks from (`core.hooksPath`), in the repository's settings or the user's.
    @Test func aConfiguredGitHooksFolderIsProtected() throws {
        let repositoryFolder = URL(fileURLWithPath: ElfHome.resolvedPath(of: FileManager.default.temporaryDirectory
            .appendingPathComponent("hooks-path-\(UUID().uuidString)", isDirectory: true)), isDirectory: true)
        defer { try? FileManager.default.removeItem(at: repositoryFolder) }
        try FileManager.default.createDirectory(at: repositoryFolder.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try Data("[core]\n\thooksPath = scripts/git-hooks\n".utf8).write(to: repositoryFolder.appendingPathComponent(".git/config"))
        let hookPath = repositoryFolder.appendingPathComponent("scripts/git-hooks/pre-push").path
        #expect(ProtectedSavePlaces.protectedPlace(forPath: hookPath) == "git hooks (git runs them)")
        #expect(ProtectedSavePlaces.protectedPlace(forPath: repositoryFolder.appendingPathComponent("scripts/build.sh").path) == nil)
        // The user's own setting, from their git settings.
        let userSettings = ["/home/someone/.gitconfig": "[core]\n  hooksPath = ~/.githooks\n"]
        let userHooksFolders = ProtectedSavePlaces.configuredGitHooksFolders(
            forPath: "/home/someone/.githooks/pre-commit",
            homeDirectoryPath: "/home/someone",
            readText: { userSettings[$0] }
        )
        #expect(userHooksFolders == ["/home/someone/.githooks"])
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

    /// A credential file's card shows line numbers and key names, never a value, and its text isn't in the payload.
    @Test func credentialFilesShowOnlyLineNumbersAndKeyNames() throws {
        let origin = ElfChangeLogEntry.Origin.turn(conversationIdentifier: nil)
        let awsSave = ProtectedSave.elfSave(
            path: "/Users/someone/.aws/credentials",
            protectedPlace: "AWS credentials",
            previousContent: Data("[default]\naws_access_key_id = AKIAOLDOLD\n".utf8),
            newText: "[default]\naws_access_key_id = AKIANEWNEW\naws_secret_access_key = s3cr3tValue/xyz\n",
            origin: origin
        )
        #expect(awsSave.diffSummary.contains("line 2: aws_access_key_id = (hidden)"))
        #expect(awsSave.diffSummary.contains("+ line 3: aws_secret_access_key = (hidden)"))
        #expect(awsSave.diffSummary.contains("(values hidden)"))
        for secret in ["AKIAOLDOLD", "AKIANEWNEW", "s3cr3tValue"] {
            #expect(!awsSave.diffSummary.contains(secret))
            #expect(!ProtectedSaveEffect.displayText(for: awsSave).contains(secret))
            #expect(!String(decoding: try JSONEncoder().encode(awsSave), as: UTF8.self).contains(secret), "the parked payload keeps no value")
        }
        #expect(awsSave.newText == nil)
        #expect(awsSave.textToSave == "[default]\naws_access_key_id = AKIANEWNEW\naws_secret_access_key = s3cr3tValue/xyz\n")

        let netrcSave = ProtectedSave.elfSave(
            path: "/Users/someone/.netrc", protectedPlace: "saved logins", previousContent: nil,
            newText: "machine api.example.com login me password hunter2", origin: origin
        )
        #expect(netrcSave.diffSummary == "A new file, 1 line (values hidden):\n+ line 1: machine … login … password …")
        let keySave = ProtectedSave.elfSave(
            path: "/Users/someone/.ssh/id_ed25519", protectedPlace: "SSH keys and settings", previousContent: nil,
            newText: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA\n", origin: origin
        )
        #expect(!keySave.diffSummary.contains("b3BlbnNzaC1rZXktdjEAAAAA"))
        #expect(!keySave.diffSummary.contains("BEGIN"))
        let dockerSave = ProtectedSave.elfSave(
            path: "/Users/someone/.docker/config.json", protectedPlace: "Docker logins", previousContent: nil,
            newText: "{\n  \"auths\": {\n    \"ghcr.io\": { \"auth\": \"dXNlcjpwYXNz\" }\n  }\n}", origin: origin
        )
        #expect(!dockerSave.diffSummary.contains("dXNlcjpwYXNz"))
        #expect(dockerSave.diffSummary.contains("+ line 2: auths : (hidden)"))
        // Settings that aren't logins are shown whole.
        let sshConfigSave = ProtectedSave.elfSave(
            path: "/Users/someone/.ssh/config", protectedPlace: "SSH keys and settings", previousContent: nil, newText: "Host box", origin: origin
        )
        #expect(sshConfigSave.diffSummary == "A new file, 1 line:\n+ Host box")
        #expect(sshConfigSave.newText == "Host box")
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

    /// A file that appears, unreadable, between the card for a new file and the user's yes isn't "still no file": it
    /// isn't overwritten.
    @Test func anExistingFileThatCantBeReadIsNeverTakenForANewOne() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let configPath = fixture.grantedFolder.appendingPathComponent(".ssh/config").path
        let tool = try fixture.writeTool()
        let save = Task { @MainActor in
            try await tool.run(argumentsJSON: arguments(path: configPath, content: "Host box\n"), context: fixture.approvalFixture.foregroundContext())
        }
        let card = try await fixture.approvalFixture.waitForWaitingCard()
        #expect(card.request.exactPayload.contains("A new file"))
        try Data("Host other\n".utf8).write(to: URL(fileURLWithPath: configPath))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: configPath)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configPath) }
        fixture.approvalFixture.gate.answer(requestIdentifier: card.id, with: .allowOnce, source: .click)
        let outcome = try await save.value
        #expect(outcome.isFailure)
        #expect(outcome.resultText.contains(ProtectedSavePerformer.unreadableExistingFileReason))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configPath)
        #expect(try String(contentsOfFile: configPath, encoding: .utf8) == "Host other\n")
    }

    /// Through the folder tool: the card hides the values, and the text saved is exactly the Elf's.
    @Test func aCredentialFileIsSavedExactlyWithItsValuesHiddenOnTheCard() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let credentialsPath = fixture.grantedFolder.appendingPathComponent(".aws/credentials").path
        let newText = "[default]\naws_secret_access_key = s3cr3tValue\n"
        let tool = try fixture.writeTool()
        let save = Task { @MainActor in
            try await tool.run(argumentsJSON: arguments(path: credentialsPath, content: newText), context: fixture.approvalFixture.foregroundContext())
        }
        let card = try await fixture.approvalFixture.waitForWaitingCard()
        #expect(!card.request.exactPayload.contains("s3cr3tValue"))
        #expect(!String(decoding: card.request.structuredPayload.encodedValue, as: UTF8.self).contains("s3cr3tValue"))
        fixture.approvalFixture.gate.answer(requestIdentifier: card.id, with: .allowOnce, source: .click)
        let outcome = try await save.value
        #expect(!outcome.isFailure)
        #expect(try String(contentsOfFile: credentialsPath, encoding: .utf8) == newText)
    }

    /// A credential file's old and new text never reach the change log's backups: its card says it can't be undone,
    /// its change list entry says why, and Undo refuses it. An ordinary protected file stays undoable.
    @Test func aCredentialFileKeepsNoUndoCopyOnDisk() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let credentialsPath = fixture.grantedFolder.appendingPathComponent(".aws/credentials").path
        try FileManager.default.createDirectory(atPath: (credentialsPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data("[default]\naws_secret_access_key = 0ldS3cretValue\n".utf8).write(to: URL(fileURLWithPath: credentialsPath))
        let tool = try fixture.writeTool()
        let save = Task { @MainActor in
            try await tool.run(
                argumentsJSON: arguments(path: credentialsPath, content: "[default]\naws_secret_access_key = n3wS3cretValue\n"),
                context: fixture.approvalFixture.foregroundContext()
            )
        }
        let card = try await fixture.approvalFixture.waitForWaitingCard()
        #expect(card.request.exactPayload.contains("This can't be undone"))
        fixture.approvalFixture.gate.answer(requestIdentifier: card.id, with: .allowOnce, source: .click)
        let outcome = try await save.value
        #expect(!outcome.isFailure)
        #expect(try String(contentsOfFile: credentialsPath, encoding: .utf8).contains("n3wS3cretValue"))

        let changeLog = ElfChangeLog(home: fixture.juniper.home)
        let backupNames = (try? FileManager.default.contentsOfDirectory(atPath: changeLog.backupsDirectory.path)) ?? []
        for backupName in backupNames {
            let backupText = (try? String(contentsOf: changeLog.backupsDirectory.appendingPathComponent(backupName), encoding: .utf8)) ?? ""
            #expect(!backupText.contains("S3cretValue"), "no copy of the credentials file's text is kept")
        }
        let credentialEntry = try #require(changeLog.entries().first { $0.path == credentialsPath })
        #expect(!credentialEntry.isUndoable)
        #expect(credentialEntry.previousContentSHA256 == nil && credentialEntry.newContentSHA256 == nil)
        #expect(ElfFileTools.chatNote(for: credentialEntry).contains("not undoable (credentials file)"))
        #expect(throws: ElfChangeLogError.notUndoableCredentialsFile) {
            try changeLog.undo(entryIdentifier: credentialEntry.id, force: true)
        }
        #expect(try String(contentsOfFile: credentialsPath, encoding: .utf8).contains("n3wS3cretValue"))

        // A protected file that isn't a credentials file keeps its Undo.
        let zshrcPath = fixture.grantedFolder.appendingPathComponent(".zshrc").path
        let zshrcSave = Task { @MainActor in
            try await tool.run(argumentsJSON: arguments(path: zshrcPath, content: "export A=1\n"), context: fixture.approvalFixture.foregroundContext())
        }
        let zshrcCard = try await fixture.approvalFixture.waitForWaitingCard()
        #expect(!zshrcCard.request.exactPayload.contains("This can't be undone"))
        fixture.approvalFixture.gate.answer(requestIdentifier: zshrcCard.id, with: .allowOnce, source: .click)
        _ = try await zshrcSave.value
        let zshrcEntry = try #require(changeLog.entries().first { $0.path == zshrcPath })
        #expect(zshrcEntry.isUndoable)
        try changeLog.undo(entryIdentifier: zshrcEntry.id, force: false)
        #expect(!FileManager.default.fileExists(atPath: zshrcPath))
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

    /// A Save dialog whose folder can't be read may be saving anywhere, a protected place included: its commit is the
    /// user's step, before any card or key.
    @Test func aCommitWhoseDestinationCantBeReadIsTheUsersStep() async {
        let askedEffects = RecordedScreenStepEffects()
        let postedKeyCombos = RecordedKeyCombos()
        let performance = await pressReturn(coordinator(
            saveDialogDestination: SaveDialogDestination(applicationName: "TextEdit", fileName: "notes.txt", folderPath: nil, folderName: nil),
            cardAnswer: .allowed(approvalProvenance: .userClickedConfirm),
            askedEffects: askedEffects,
            postedKeyCombos: postedKeyCombos
        ))
        #expect(performance.outcome == .handedToUser(reason: SaveDialogRules.unreadableDestinationReason))
        #expect(askedEffects.effects.isEmpty)
        #expect(postedKeyCombos.combos.isEmpty)
        // A protected name alone still asks on the card, folder or not.
        #expect(SaveDialogDestination(applicationName: "TextEdit", fileName: ".zshrc", folderPath: nil, folderName: nil).protectedPlace != nil)
        #expect(!SaveDialogDestination(applicationName: "TextEdit", fileName: "notes.txt", folderPath: nil, folderName: nil).isReadable)
        // "hooks" alone may be a repository's git hooks: that can't be told without the path.
        #expect(!SaveDialogDestination(applicationName: "TextEdit", fileName: "pre-commit", folderPath: nil, folderName: "hooks").isReadable)
        #expect(SaveDialogDestination(applicationName: "TextEdit", fileName: "config", folderPath: nil, folderName: ".git").protectedPlace != nil)
    }

    /// Space presses the focused button and a click on any button (Save, Replace) may commit: each reads the
    /// destination first. A click in the name field or the file list doesn't.
    @Test func spaceAndAnyButtonMayCommitASaveDialog() {
        func resolved(_ action: CompanionScreenAction, role: String? = nil, isDefaultButton: Bool = false) -> ResolvedScreenAction {
            let facts = role.map {
                AccessibilityElementFacts(
                    frameInCoreGraphicsGlobalCoordinates: nil, role: $0, subrole: nil, title: "Replace",
                    isSecureTextField: false, isDefaultButton: isDefaultButton, owningApplicationBundleIdentifier: "com.apple.TextEdit"
                )
            }
            return TerminalCommandApprovalTests.resolved(action, targetElementFacts: facts)
        }
        let click = CompanionScreenAction.click(screenshotPixel: CGPoint(x: 10, y: 10), label: nil, screenNumber: nil)
        #expect(SaveDialogRules.mayCommitASaveDialog(resolved(.key(comboString: "space"))))
        #expect(SaveDialogRules.mayCommitASaveDialog(resolved(.key(comboString: "return"))))
        #expect(SaveDialogRules.mayCommitASaveDialog(resolved(click, role: "AXButton")))
        #expect(SaveDialogRules.mayCommitASaveDialog(resolved(click, role: "AXButton", isDefaultButton: true)))
        #expect(SaveDialogRules.mayCommitASaveDialog(resolved(.pressElement(identifier: "4", title: "Save"), role: "AXButton")))
        #expect(!SaveDialogRules.mayCommitASaveDialog(resolved(click, role: "AXTextField")))
        #expect(!SaveDialogRules.mayCommitASaveDialog(resolved(click, role: "AXRow")))
        #expect(!SaveDialogRules.mayCommitASaveDialog(resolved(.type(text: "notes"))))
    }

    /// The "Where" menu's label is in the Mac's language, so the folder is found without it: a menu's or the
    /// window's file address first, then the one menu there is, or the menu that names a protected folder.
    @Test func theFolderIsFoundInAnyLanguage() {
        let wherePopUp = SaveDialogPopUp(value: "Dokumente", labels: ["Wo:"], fileURL: nil)
        let formatPopUp = SaveDialogPopUp(value: "RTF-Dokument", labels: ["Dateiformat:"], fileURL: nil)
        // The window's document address names the folder.
        let fromTheDocument = SaveDialogFolder.read(popUps: [wherePopUp, formatPopUp], windowDocumentURL: URL(fileURLWithPath: "/Users/someone/.ssh", isDirectory: true))
        #expect(fromTheDocument.folderPath == "/Users/someone/.ssh")
        // A menu with a file address.
        let addressedPopUp = SaveDialogPopUp(value: "LaunchAgents", labels: [], fileURL: URL(fileURLWithPath: "/Users/someone/Library/LaunchAgents", isDirectory: true))
        let fromAMenu = SaveDialogFolder.read(popUps: [formatPopUp, addressedPopUp], windowDocumentURL: nil)
        #expect(fromAMenu.folderPath == "/Users/someone/Library/LaunchAgents")
        #expect(fromAMenu.folderName == "LaunchAgents")
        // The one menu there is.
        #expect(SaveDialogFolder.read(popUps: [wherePopUp], windowDocumentURL: nil).folderName == "Dokumente")
        // A menu naming a protected folder, whatever the labels say.
        #expect(SaveDialogFolder.read(popUps: [formatPopUp, SaveDialogPopUp(value: ".ssh", labels: ["Où :"], fileURL: nil)], windowDocumentURL: nil).folderName == ".ssh")
        // English "Where" still works.
        #expect(SaveDialogFolder.read(popUps: [formatPopUp, SaveDialogPopUp(value: "Desktop", labels: ["Where:"], fileURL: nil)], windowDocumentURL: nil).folderName == "Desktop")
        // Two menus, neither labelled in a known way nor naming a protected folder: the folder can't be told.
        let unknown = SaveDialogFolder.read(popUps: [wherePopUp, formatPopUp], windowDocumentURL: nil)
        #expect(unknown.folderName == nil && unknown.folderPath == nil)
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
