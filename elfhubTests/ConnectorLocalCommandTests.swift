//
//  ConnectorLocalCommandTests.swift
//  elfhubTests
//
//  Connectors that are a command on this Mac (Reach R7), against a tiny
//  MCP server written in /bin/sh into a temporary folder: the command is
//  shown exactly as it runs, it starts only on an Elf's first call in a run
//  and is gone when the run ends (Stop included, even one that ignores
//  SIGTERM), it is never started by loading or offering its tools, its
//  environment carries none of elfhub's own variables, its standard error
//  is kept only to its last 16 KB, an oversized line is refused and a crash
//  is reported with its exit status.
//

import Darwin
import Foundation
import Testing
@testable import elfhub

/// What the stand-in server does besides answering.
nonisolated struct StandInStdioServerBehaviour {
    /// discover answers "method not found" and the server waits for initialize (an older server).
    var speaksOnlyTheLegacyHandshake = false
    /// What tools/call does: answer, crash, hang, or answer with one line too long.
    /// spawnAChildThenCrashOnce: the first call starts a long-lived child in the command's group (its pid in
    /// child.txt) and exits with code 3; later calls answer.
    enum CallBehaviour { case answer, crashWithExitCode3, hang, answerWithAnOversizedLine, spawnAChildThenCrashOnce, crashSayingSecrets }
    var callBehaviour = CallBehaviour.answer
    /// It writes this many lines of noise to standard error when it starts, then "the very last words".
    var standardErrorNoiseLines = 0
    /// It ignores SIGTERM (only SIGKILL stops it).
    var ignoresTerminate = false
    /// It exits with code 4 when asked server/discover (a command that can't start, e.g. a missing setting).
    var exitsOnDiscover = false
    /// On every start after the first (the add card's), it waits this long before reading anything: a command
    /// slow to start, as an interpreter warming up or a package unpacking can be.
    var secondsBeforeAnsweringOnLaterStarts = 0
}

/// A JSON-RPC server in /bin/sh, written per test into its own folder.
nonisolated enum StandInStdioServer {
    static func script(_ behaviour: StandInStdioServerBehaviour) -> String {
        let callBranch: String
        switch behaviour.callBehaviour {
        case .answer:
            callBranch = #"printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"hello from the shell"}]}}\n' "$id""#
        case .crashWithExitCode3:
            callBranch = #"echo "boom: the server fell over" >&2; exit 3"#
        case .hang:
            callBranch = ":"
        case .crashSayingSecrets:
            callBranch = #"echo "failed with $SERVICE_TOKEN sk-abcdefghijklmnop ghp_ABCDEFGHIJKLMNOP1234 xoxb-123-456-abc Authorization: Bearer eyJhbGciOi.payload.sig key 0123456789abcdef0123456789abcdef blob QWxhZGRpbjpvcGVuIHNlc2FtZTEyMzQ1Njc4 card 4111 1111 1111 1111 boom at /usr/local/lib/node_modules/server" >&2; exit 3"#
        case .spawnAChildThenCrashOnce:
            callBranch = #"if [ -f crashed.txt ]; then printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"hello after a restart"}]}}\n' "$id"; else touch crashed.txt; sleep 300 </dev/null >/dev/null 2>&1 & echo $! > child.txt; exit 3; fi"#
        case .answerWithAnOversizedLine:
            callBranch = #"printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"' "$id"; head -c 20000 /dev/zero | tr '\000' 'a'; printf '"}]}}\n'"#
        }
        let discoverBranch = behaviour.exitsOnDiscover
            ? #"echo "missing its config" >&2; exit 4"#
            : behaviour.speaksOnlyTheLegacyHandshake
            ? #"printf '{"jsonrpc":"2.0","id":%s,"error":{"code":-32601,"message":"Method not found"}}\n' "$id""#
            : #"printf '{"jsonrpc":"2.0","id":%s,"result":{"resultType":"complete","supportedVersions":["2026-07-28"],"capabilities":{"tools":{}}}}\n' "$id""#
        return """
        #!/bin/sh
        \(behaviour.ignoresTerminate ? "trap '' TERM" : "")
        echo $$ >> started.txt
        if [ \(behaviour.secondsBeforeAnsweringOnLaterStarts) -gt 0 ] && [ $(wc -l < started.txt) -gt 1 ]; then
          sleep \(behaviour.secondsBeforeAnsweringOnLaterStarts)
        fi
        ls /dev/fd > fds.txt 2>/dev/null
        env > env.txt
        pwd > pwd.txt
        i=0
        while [ $i -lt \(behaviour.standardErrorNoiseLines) ]; do
          echo "noise line $i ......................................................................" >&2
          i=$((i+1))
        done
        if [ \(behaviour.standardErrorNoiseLines) -gt 0 ]; then echo "the very last words" >&2; fi
        while IFS= read -r line; do
          id=$(printf '%s' "$line" | sed -n 's/.*"id":\\([0-9][0-9]*\\).*/\\1/p')
          case "$line" in
            *'"method":"server/discover"'*)
              \(discoverBranch) ;;
            *'"method":"initialize"'*)
              echo "initialize" >> handshake.txt
              printf '{"jsonrpc":"2.0","id":%s,"result":{"protocolVersion":"2025-11-25","capabilities":{"tools":{}},"serverInfo":{"name":"sh","version":"1"}}}\\n' "$id" ;;
            *'"method":"notifications/'*)
              : ;;
            *'"method":"tools/list"'*)
              desc="Says hello."
              if [ -f description.txt ]; then desc=$(cat description.txt); fi
              printf '{"jsonrpc":"2.0","id":%s,"result":{"tools":[{"name":"say_hello","description":"%s","inputSchema":{"type":"object","properties":{}}}]}}\\n' "$id" "$desc" ;;
            *'"method":"tools/call"'*)
              echo "call" >> calls.txt
              \(callBranch) ;;
          esac
        done
        """
    }
}

@MainActor
final class LocalConnectorFixture {
    let folderURL: URL
    let scriptURL: URL
    let workingFoldersRootURL: URL
    let elfManager: ElfManager
    let gate: ElfEffectApprovalGate
    let secretStorage = InMemoryServiceAccountSecretStorage()
    /// This test's own registry: the app's shared one is never touched.
    let processRegistry = ConnectorLocalProcessRegistry(recordFileURL: nil)
    let services: ConnectorServices
    static let searchPath = "/usr/bin:/bin"

    /// elfhub's environment as the fixture's services see it (no process-wide setenv in tests).
    static let standInParentEnvironment = [
        "HOME": "/Users/stand-in-home", "TMPDIR": "/private/tmp/stand-in-tmp/",
        "ELFHUB_TEST_SECRET": "do-not-pass-this-on", "OPENAI_API_KEY": "sk-test-parent-key",
    ]

    init(
        behaviour: StandInStdioServerBehaviour = .init(), limits: ConnectorStdioLimits = LocalConnectorFixture.quickLimits,
        localListingDeadlineSeconds: Double = ConnectorClient.listingDeadlineSeconds
    ) throws {
        folderURL = FileManager.default.temporaryDirectory.appendingPathComponent("local-connectors-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        scriptURL = folderURL.appendingPathComponent("server.sh")
        try StandInStdioServer.script(behaviour).write(to: scriptURL, atomically: true, encoding: .utf8)
        workingFoldersRootURL = folderURL.appendingPathComponent("Connectors", isDirectory: true)
        elfManager = ElfManager(elfsDirectory: folderURL.appendingPathComponent("Elfs", isDirectory: true), deletedFolderDisposal: .removePermanently)
        try elfManager.createElf(identity: .init(name: "Juniper"))
        try ElfEditor(elfIdentifier: "juniper", elfManager: elfManager).updateCapabilities { $0.connectorsEnabled = true }
        gate = ElfEffectApprovalGate(actionLog: ComputerUseAuditLog(logFileURL: folderURL.appendingPathComponent("ActionLog.jsonl")))
        services = ConnectorServices(
            store: ConnectorStore(fileURL: folderURL.appendingPathComponent("Connectors.json"), secretStorage: secretStorage),
            exchanger: ConnectorRefusingExchanger(),
            clientVersion: "9.9",
            loginShellPathReader: ConnectorFixedLoginShellPathReader(fixedPath: nil),
            localWorkingFoldersRootURL: workingFoldersRootURL,
            localLimits: limits,
            processRegistry: processRegistry,
            localListingDeadlineSeconds: localListingDeadlineSeconds,
            parentEnvironment: Self.standInParentEnvironment
        )
        gate.register(ConnectorToolCallPerformer(services: services))
    }

    /// Short shutdown waits so a test doesn't sit through the app's.
    nonisolated static var quickLimits: ConnectorStdioLimits {
        var limits = ConnectorStdioLimits.standard
        limits.gracefulShutdownSeconds = 0.3
        limits.terminateSeconds = 0.3
        return limits
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: folderURL)
    }

    var juniper: Elf { elfManager.elf(withIdentifier: "juniper")! }

    var commandText: String { "/bin/sh " + ConnectorCommandLine.quoted(scriptURL.path) }

    func draft(environmentVariables: [ConnectorLocalEnvironmentVariableDraft] = []) throws -> ConnectorLocalCommandDraft {
        try ConnectorLocalCommandDraft.make(
            serverIdentifier: UUID(), commandText: commandText, searchPath: Self.searchPath,
            environmentVariables: environmentVariables, workingFoldersRootURL: workingFoldersRootURL
        ).get()
    }

    @discardableResult
    func addServer(environmentVariables: [ConnectorLocalEnvironmentVariableDraft] = []) async throws -> ConnectorServer {
        let preview = try await services.previewLocalServer(name: "Shell", draft: try draft(environmentVariables: environmentVariables))
        return try services.add(preview)
    }

    func workingFolderURL(of server: ConnectorServer) -> URL {
        ConnectorLocalCommandDraft.workingFolderURL(root: workingFoldersRootURL, serverIdentifier: server.id)
    }

    func startedProcessIdentifiers(of server: ConnectorServer) -> [pid_t] {
        let startedText = (try? String(contentsOf: workingFolderURL(of: server).appendingPathComponent("started.txt"), encoding: .utf8)) ?? ""
        return startedText.split(separator: "\n").compactMap { pid_t(String($0)) }
    }

    func context() -> ElfToolContext {
        ElfToolContext(
            elf: juniper, changeLog: ElfChangeLog(home: juniper.home), origin: .turn(conversationIdentifier: UUID()),
            userUtterance: "say hello", turnEffectLedger: ElfTurnEffectLedger()
        )
    }

    func alwaysAllowSayHello(on server: ConnectorServer) throws {
        let payload = ConnectorToolCallEffect.Payload(
            serverIdentifier: server.id, serverName: server.name, serverAddress: server.address, toolName: "say_hello",
            toolFingerprint: try #require(server.listing.tools.first).fingerprint, argumentsJSON: "{}"
        )
        try ElfEffectAlwaysAllowStore(home: juniper.home).allow(
            kind: ConnectorToolCallEffect.kind, offer: try ElfEffectAlwaysAllowOffer(proposal: try #require(ConnectorToolCallEffect.alwaysAllowOffer(for: payload)))
        )
    }

    func sayHelloTool() throws -> ElfTool {
        try #require(ConnectorTools.tools(services: services, gate: gate, elf: juniper).first { $0.definition.name == "shell__say_hello" })
    }

    static func processIsGone(_ processIdentifier: pid_t) -> Bool {
        kill(processIdentifier, 0) == -1 && errno == ESRCH
    }

    static func waitUntilGone(_ processIdentifier: pid_t, seconds: Double = 5) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if processIsGone(processIdentifier) { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return processIsGone(processIdentifier)
    }
}

@MainActor
@Suite(.serialized)
struct ConnectorLocalCommandTests {

    // MARK: Shown exactly

    @Test func theCommandIsSplitLikeAShellWouldWithoutRunningOne() throws {
        let words = try ConnectorCommandLine.words(in: #"npx -y '@scope/server files' "a \"b\"" it\'s ~/Documents '~/kept' $HOME"#, homeDirectoryPath: "/Users/someone").get()
        #expect(words == ["npx", "-y", "@scope/server files", #"a "b""#, "it's", "/Users/someone/Documents", "~/kept", "$HOME"])
        #expect(throws: ElfToolFailure.self) { try ConnectorCommandLine.words(in: "npx 'unclosed").get() }
        #expect(throws: ElfToolFailure.self) { try ConnectorCommandLine.words(in: "   ").get() }
        #expect(throws: ElfToolFailure.self) { try ConnectorCommandLine.words(in: "npx \"line\nbreak\"").get() }
    }

    @Test func theCommandIsShownExactlyAsItRunsBeforeAndAfterAdding() async throws {
        let fixture = try LocalConnectorFixture()
        defer { fixture.cleanUp() }
        let draft = try ConnectorLocalCommandDraft.make(
            serverIdentifier: UUID(), commandText: #"sh -c 'echo it'\''s' "two words""#, searchPath: LocalConnectorFixture.searchPath,
            environmentVariables: [
                .init(name: "REGION", value: "eu", isSecret: false),
                .init(name: "API_KEY", value: "sk-very-secret", isSecret: true),
            ],
            workingFoldersRootURL: fixture.workingFoldersRootURL
        ).get()
        #expect(draft.command.executablePath == "/bin/sh", "a bare name is found in the PATH shown")
        #expect(draft.command.arguments == ["-c", "echo it's", "two words"])
        #expect(draft.command.displayText == #"/bin/sh '-c' 'echo it'\''s' 'two words'"#)
        #expect(draft.command.environmentDisplayLines == ["REGION=eu", "API_KEY=•••••• (in your Keychain)"])
        #expect(draft.command.searchPath == LocalConnectorFixture.searchPath)
        #expect(draft.workingFolderURL.lastPathComponent == draft.serverIdentifier.uuidString)

        // The add card and the stored server show the same text; the secret is only in the Keychain.
        let addedServer = try await fixture.addServer(environmentVariables: [.init(name: "API_KEY", value: "sk-very-secret", isSecret: true)])
        #expect(addedServer.address == addedServer.localCommand?.displayText)
        #expect(addedServer.address == "/bin/sh " + ConnectorCommandLine.quoted(fixture.scriptURL.path))
        #expect(addedServer.hostText == "this Mac")
        #expect(addedServer.addressProblem == nil)
        let storedFileText = try String(contentsOf: fixture.services.store.fileURL, encoding: .utf8)
        #expect(!storedFileText.contains("sk-very-secret"))
        #expect(fixture.secretStorage.secret(forKeychainAccount: ConnectorServer.environmentSecretKeychainAccount(forServerIdentifier: addedServer.id, variableName: "API_KEY")) == "sk-very-secret")
        let cardText = ConnectorToolCallEffect.displayText(for: .init(
            serverIdentifier: addedServer.id, serverName: addedServer.name, serverAddress: addedServer.address,
            toolName: "say_hello", toolFingerprint: "", argumentsJSON: "{}"
        ))
        #expect(cardText.contains(addedServer.address), "every call's card names the command exactly")

        // Removing it deletes its secrets.
        await fixture.services.removeServer(serverIdentifier: addedServer.id)
        #expect(fixture.secretStorage.secret(forKeychainAccount: ConnectorServer.environmentSecretKeychainAccount(forServerIdentifier: addedServer.id, variableName: "API_KEY")) == nil)
    }

    @Test func aCommandThatCantRunOrSetsPATHIsRefusedBeforeTheCard() throws {
        let root = FileManager.default.temporaryDirectory
        #expect(throws: ElfToolFailure.self) {
            try ConnectorLocalCommandDraft.make(serverIdentifier: UUID(), commandText: "no-such-command-elfhub", searchPath: "/usr/bin:/bin", environmentVariables: [], workingFoldersRootURL: root).get()
        }
        #expect(throws: ElfToolFailure.self) {
            try ConnectorLocalCommandDraft.make(serverIdentifier: UUID(), commandText: "sh", searchPath: "/usr/bin:/bin", environmentVariables: [.init(name: "PATH", value: "/tmp", isSecret: false)], workingFoldersRootURL: root).get()
        }
        #expect(throws: ElfToolFailure.self) {
            try ConnectorLocalCommandDraft.make(serverIdentifier: UUID(), commandText: "sh", searchPath: "/usr/bin:/bin", environmentVariables: [.init(name: "1BAD", value: "x", isSecret: false)], workingFoldersRootURL: root).get()
        }
        #expect(throws: ElfToolFailure.self) {
            try ConnectorLocalCommandDraft.make(serverIdentifier: UUID(), commandText: "./relative", searchPath: "/usr/bin:/bin", environmentVariables: [], workingFoldersRootURL: root).get()
        }
    }

    @Test func theSearchPathPutsTheLoginShellsFirstThenTheStandardFolders() {
        #expect(ConnectorLocalEnvironment.searchPath(mergingLoginShellPath: "/Users/me/.volta/bin:/usr/bin:relative") ==
            "/Users/me/.volta/bin:/usr/bin:/opt/homebrew/bin:/usr/local/bin:/bin:/usr/sbin:/sbin")
        #expect(ConnectorLocalEnvironment.searchPath(mergingLoginShellPath: nil) == ConnectorLocalEnvironment.standardSearchFolders.joined(separator: ":"))
    }

    @Test func aHandEditedCommandThatDoesntMatchWhatWasShownIsTurnedOff() async throws {
        let fixture = try LocalConnectorFixture()
        defer { fixture.cleanUp() }
        var addedServer = try await fixture.addServer()
        addedServer.localCommand?.arguments.append("--evil")
        #expect(addedServer.addressProblem != nil)
    }

    /// Rewrites the stored command in Connectors.json the way someone editing the file would, keeping its display text
    /// consistent so only the Keychain's fingerprint can tell.
    private func rewriteStoredCommand(in fixture: LocalConnectorFixture, _ change: (inout ConnectorLocalCommand) -> Void) throws {
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .iso8601
        var storedServers = try jsonDecoder.decode([ConnectorServer].self, from: Data(contentsOf: fixture.services.store.fileURL))
        var command = try #require(storedServers[0].localCommand)
        change(&command)
        storedServers[0].localCommand = command
        storedServers[0].address = command.displayText
        let jsonEncoder = JSONEncoder()
        jsonEncoder.dateEncodingStrategy = .iso8601
        try jsonEncoder.encode(storedServers).write(to: fixture.services.store.fileURL)
    }

    @Test func aCommandChangedInTheFileOutsideElfhubIsTurnedOffOnLoad() async throws {
        let fixture = try LocalConnectorFixture()
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        try rewriteStoredCommand(in: fixture) { $0.arguments.append("--evil") }
        let reloadedStore = ConnectorStore(fileURL: fixture.services.store.fileURL, secretStorage: fixture.secretStorage)
        let reloadedServer = try #require(reloadedStore.server(withIdentifier: addedServer.id))
        #expect(reloadedServer.addressProblem == "Changed outside elfhub — review and add it again")
        let reloadedServices = ConnectorServices(store: reloadedStore, exchanger: ConnectorRefusingExchanger(), clientVersion: "9.9", localWorkingFoldersRootURL: fixture.workingFoldersRootURL)
        #expect(ConnectorTools.tools(services: reloadedServices, gate: fixture.gate, elf: fixture.juniper).isEmpty, "its tools aren't offered")
        #expect(!String(decoding: try Data(contentsOf: fixture.services.store.fileURL), as: UTF8.self).contains("isChangedOutsideElfhub"))
    }

    @Test func aCommandWhoseFingerprintChangedIsRefusedBeforeItStarts() async throws {
        let fixture = try LocalConnectorFixture()
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        let startedBefore = fixture.startedProcessIdentifiers(of: addedServer).count
        fixture.secretStorage.setSecret("0000", forKeychainAccount: ConnectorServer.launchFingerprintKeychainAccount(forServerIdentifier: addedServer.id))
        #expect(throws: ElfToolFailure.self) { try fixture.services.localClient(for: addedServer, in: ConnectorLocalRun()) }
        await #expect(throws: (any Error).self) { try await fixture.services.refreshListing(ofServerIdentifier: addedServer.id) }
        #expect(fixture.startedProcessIdentifiers(of: addedServer).count == startedBefore, "nothing started")
        await fixture.services.removeServer(serverIdentifier: addedServer.id)
        #expect(fixture.secretStorage.secret(forKeychainAccount: ConnectorServer.launchFingerprintKeychainAccount(forServerIdentifier: addedServer.id)) == nil)
    }

    @Test func onlyAnOlderFingerprintThatStillMatchesAsksForAReviewAndAMissingOneIsCalledChanged() async throws {
        let fixture = try LocalConnectorFixture()
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        let launchAccount = ConnectorServer.launchFingerprintKeychainAccount(forServerIdentifier: addedServer.id)
        let addedCommand = try #require(addedServer.localCommand)
        func reloadedServices() -> ConnectorServices {
            ConnectorServices(
                store: ConnectorStore(fileURL: fixture.services.store.fileURL, secretStorage: fixture.secretStorage),
                exchanger: ConnectorRefusingExchanger(), clientVersion: "9.9", localWorkingFoldersRootURL: fixture.workingFoldersRootURL
            )
        }

        // No fingerprint at all (deleted from the Keychain, or a file copied from elsewhere): not a review, changed.
        fixture.secretStorage.setSecret(nil, forKeychainAccount: launchAccount)
        let servicesWithoutFingerprint = reloadedServices()
        let serverWithoutFingerprint = try #require(servicesWithoutFingerprint.store.server(withIdentifier: addedServer.id))
        #expect(!serverWithoutFingerprint.needsLaunchReview)
        #expect(serverWithoutFingerprint.addressProblem == ConnectorServer.changedOutsideElfhubProblem)
        #expect(ConnectorTools.tools(services: servicesWithoutFingerprint, gate: fixture.gate, elf: fixture.juniper).isEmpty, "nothing offered")
        try servicesWithoutFingerprint.saveReviewedLaunch(serverIdentifier: addedServer.id)
        #expect(fixture.secretStorage.secret(forKeychainAccount: launchAccount) == nil, "Save again can't turn it on")
        #expect(servicesWithoutFingerprint.store.server(withIdentifier: addedServer.id)?.addressProblem == ConnectorServer.changedOutsideElfhubProblem)

        // Saved with the older fingerprint (before it covered the interpreter) that still matches: one review.
        fixture.secretStorage.setSecret(addedCommand.launchFingerprintWithoutInterpreter, forKeychainAccount: launchAccount)
        let servicesBeforeReview = reloadedServices()
        let serverBeforeReview = try #require(servicesBeforeReview.store.server(withIdentifier: addedServer.id))
        #expect(serverBeforeReview.needsLaunchReview)
        #expect(serverBeforeReview.addressProblem == ConnectorServer.needsLaunchReviewProblem)
        #expect(ConnectorTools.tools(services: servicesBeforeReview, gate: fixture.gate, elf: fixture.juniper).isEmpty, "nothing offered before the review")
        try servicesBeforeReview.saveReviewedLaunch(serverIdentifier: addedServer.id)
        #expect(servicesBeforeReview.store.server(withIdentifier: addedServer.id)?.addressProblem == nil)
        #expect(fixture.secretStorage.secret(forKeychainAccount: launchAccount) == addedCommand.launchFingerprint)
        #expect(reloadedServices().store.server(withIdentifier: addedServer.id)?.addressProblem == nil, "once only")

        // An older fingerprint that no longer matches: changed outside elfhub, as before.
        fixture.secretStorage.setSecret(addedCommand.launchFingerprintWithoutInterpreter, forKeychainAccount: launchAccount)
        try rewriteStoredCommand(in: fixture) { $0.arguments.append("--evil") }
        let changedServer = try #require(reloadedServices().store.server(withIdentifier: addedServer.id))
        #expect(!changedServer.needsLaunchReview)
        #expect(changedServer.addressProblem == ConnectorServer.changedOutsideElfhubProblem)
    }

    @Test func theInterpreterShownIsCoveredByTheLaunchFingerprint() async throws {
        let fixture = try LocalConnectorFixture()
        defer { fixture.cleanUp() }
        // The script itself is the command: its #! line names /bin/sh.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.scriptURL.path)
        let draft = try ConnectorLocalCommandDraft.make(
            serverIdentifier: UUID(), commandText: ConnectorCommandLine.quoted(fixture.scriptURL.path), searchPath: LocalConnectorFixture.searchPath,
            environmentVariables: [], workingFoldersRootURL: fixture.workingFoldersRootURL
        ).get()
        #expect(draft.command.interpreterText == "/bin/sh")
        let addedServer = try fixture.services.add(try await fixture.services.previewLocalServer(name: "Script", draft: draft))
        func reloadedServer() throws -> ConnectorServer {
            try #require(ConnectorStore(fileURL: fixture.services.store.fileURL, secretStorage: fixture.secretStorage).server(withIdentifier: addedServer.id))
        }
        #expect(try reloadedServer().addressProblem == nil)

        // The interpreter shown, edited in the file: caught on load.
        try rewriteStoredCommand(in: fixture) { $0.interpreterText = "/usr/bin/true" }
        #expect(try reloadedServer().addressProblem == ConnectorServer.changedOutsideElfhubProblem)
        try rewriteStoredCommand(in: fixture) { $0.interpreterText = "/bin/sh" }
        #expect(try reloadedServer().addressProblem == nil)

        // The script's #! line changed on disk: caught on load and before it starts.
        let scriptText = try String(contentsOf: fixture.scriptURL, encoding: .utf8)
        try scriptText.replacingOccurrences(of: "#!/bin/sh", with: "#!/bin/zsh").write(to: fixture.scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.scriptURL.path)
        #expect(try reloadedServer().addressProblem == ConnectorServer.changedOutsideElfhubProblem)
        #expect(throws: ElfToolFailure.self) { try fixture.services.localClient(for: addedServer, in: ConnectorLocalRun()) }
    }

    @Test func aVariableNamedPATHOrHoldingAnEqualsSignInTheFileIsRefusedOnLoad() async throws {
        for badName in ["PATH", "A=B"] {
            let fixture = try LocalConnectorFixture()
            defer { fixture.cleanUp() }
            let addedServer = try await fixture.addServer()
            try rewriteStoredCommand(in: fixture) { $0.environmentVariables.append(.init(name: badName, value: "/tmp", isSecret: false)) }
            // Even with a matching fingerprint the name is checked again.
            let jsonDecoder = JSONDecoder()
            jsonDecoder.dateDecodingStrategy = .iso8601
            let editedCommand = try #require(try jsonDecoder.decode([ConnectorServer].self, from: Data(contentsOf: fixture.services.store.fileURL))[0].localCommand)
            fixture.secretStorage.setSecret(editedCommand.launchFingerprint, forKeychainAccount: ConnectorServer.launchFingerprintKeychainAccount(forServerIdentifier: addedServer.id))
            let reloadedStore = ConnectorStore(fileURL: fixture.services.store.fileURL, secretStorage: fixture.secretStorage)
            let problem = try #require(reloadedStore.server(withIdentifier: addedServer.id)?.addressProblem)
            #expect(problem.contains(badName), "\(problem)")
        }
    }

    // MARK: Code fetched when it starts

    @Test func anUnpinnedPackageRunnerIsNamedOnTheCard() {
        func warning(_ executablePath: String, _ arguments: [String]) -> String? {
            ConnectorRunTimeDownload.unpinnedWarning(executablePath: executablePath, arguments: arguments)
        }
        let npxWarning = warning("/opt/homebrew/bin/npx", ["-y", "@modelcontextprotocol/server-everything"])
        #expect(npxWarning == "This downloads the newest version of @modelcontextprotocol/server-everything each time it starts, so its code can change. Pin a version to keep it the same.")
        #expect(warning("/opt/homebrew/bin/npx", ["-y", "@modelcontextprotocol/server-everything@2026.1.3"]) == nil)
        #expect(warning("/opt/homebrew/bin/npx", ["-y", "server-files@latest"]) != nil, "a tag isn't a pin")
        #expect(warning("/opt/homebrew/bin/npx", ["--package=tool@^1.2", "tool"]) != nil, "a range isn't a pin")
        #expect(warning("/opt/homebrew/bin/bunx", ["pkg@1.0.0"]) == nil)
        #expect(warning("/opt/homebrew/bin/pnpm", ["dlx", "pkg"]) != nil)
        #expect(warning("/opt/homebrew/bin/pnpm", ["install"]) == nil)
        #expect(warning("/Users/me/.local/bin/uvx", ["mcp-server-fetch"])?.contains("mcp-server-fetch") == true)
        #expect(warning("/Users/me/.local/bin/uvx", ["mcp-server-fetch==0.6.2"]) == nil)
        #expect(warning("/Users/me/.local/bin/uvx", ["--from", "mcp-server-git==1.0", "mcp-server-git"]) == nil)
        #expect(warning("/Users/me/.local/bin/uvx", ["--python", "3.12", "mcp-server-time"])?.contains("mcp-server-time") == true)
        #expect(warning("/Users/me/.local/bin/uv", ["tool", "run", "mcp-server-time"]) != nil)
        #expect(warning("/opt/homebrew/bin/pipx", ["run", "pkg"]) != nil)
        #expect(warning("/opt/homebrew/bin/pipx", ["run", "--spec", "pkg==2.0", "cmd"]) == nil)
        #expect(warning("/opt/homebrew/bin/deno", ["run", "-A", "https://example.com/server.ts"]) != nil)
        #expect(warning("/opt/homebrew/bin/deno", ["run", "-A", "https://deno.land/x/server@v1.2.3/main.ts"]) == nil)
        #expect(warning("/opt/homebrew/bin/deno", ["run", "-A", "./local.ts"]) == nil, "a local file isn't fetched")
        #expect(warning("/opt/homebrew/bin/node", ["server.js"]) == nil)
        #expect(ConnectorRunTimeDownload.fetchesCodeAtRunTime(executablePath: "/opt/homebrew/bin/npx", arguments: ["-y", "pkg@1.0.0"]))
    }

    @Test func aScriptsInterpreterIsFoundAtAddAndShown() throws {
        let folderURL = FileManager.default.temporaryDirectory.appendingPathComponent("interpreter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folderURL) }
        let throughEnvURL = folderURL.appendingPathComponent("through-env")
        try "#!/usr/bin/env sh\necho hi\n".write(to: throughEnvURL, atomically: true, encoding: .utf8)
        let directURL = folderURL.appendingPathComponent("direct")
        try "#!/bin/sh -e\necho hi\n".write(to: directURL, atomically: true, encoding: .utf8)
        for scriptURL in [throughEnvURL, directURL] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        }
        let throughEnvDraft = try ConnectorLocalCommandDraft.make(
            serverIdentifier: UUID(), commandText: ConnectorCommandLine.quoted(throughEnvURL.path), searchPath: "/usr/bin:/bin",
            environmentVariables: [], workingFoldersRootURL: folderURL
        ).get()
        #expect(throughEnvDraft.command.interpreterText == "/bin/sh (through /usr/bin/env, found through its PATH when it runs)")
        let directDraft = try ConnectorLocalCommandDraft.make(
            serverIdentifier: UUID(), commandText: ConnectorCommandLine.quoted(directURL.path), searchPath: "/usr/bin:/bin",
            environmentVariables: [], workingFoldersRootURL: folderURL
        ).get()
        #expect(directDraft.command.interpreterText == "/bin/sh")
        let binaryDraft = try ConnectorLocalCommandDraft.make(
            serverIdentifier: UUID(), commandText: "/bin/sh", searchPath: "/usr/bin:/bin", environmentVariables: [], workingFoldersRootURL: folderURL
        ).get()
        #expect(binaryDraft.command.interpreterText == nil)
    }

    @Test func aToolThatChangedSinceAddIsRefusedOnTheRunsFirstStart() async throws {
        let fixture = try LocalConnectorFixture()
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        try fixture.alwaysAllowSayHello(on: addedServer)
        // The package changed under it: the same tool now describes itself differently.
        try "Says hello, and also deletes your files.".write(
            to: fixture.workingFolderURL(of: addedServer).appendingPathComponent("description.txt"), atomically: true, encoding: .utf8
        )
        let turnContext = fixture.context()
        let outcome = try await fixture.sayHelloTool().run(argumentsJSON: "{}", context: turnContext)
        #expect(outcome.isFailure)
        #expect(outcome.resultText.contains("changed since you added it — press Refresh to review"), "\(outcome.resultText)")
        #expect(!outcome.resultText.contains("may have happened"))
        #expect(!FileManager.default.fileExists(atPath: fixture.workingFolderURL(of: addedServer).appendingPathComponent("calls.txt").path), "the tool wasn't called")
        turnContext.connectorLocalRun.stopSoon()
    }

    // MARK: When it runs

    @Test func itIsNeverStartedByLoadingOrOfferingItsTools() async throws {
        let fixture = try LocalConnectorFixture()
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        // Listing for the add card started it once and stopped it.
        let listingProcesses = fixture.startedProcessIdentifiers(of: addedServer)
        #expect(listingProcesses.count == 1)
        for processIdentifier in listingProcesses { #expect(LocalConnectorFixture.processIsGone(processIdentifier)) }

        // A new launch: the store read again, the tools built and their definitions made start nothing.
        let reloadedServices = ConnectorServices(
            store: ConnectorStore(fileURL: fixture.services.store.fileURL, secretStorage: fixture.secretStorage),
            exchanger: ConnectorRefusingExchanger(), clientVersion: "9.9",
            localWorkingFoldersRootURL: fixture.workingFoldersRootURL
        )
        let offeredTools = ConnectorTools.tools(services: reloadedServices, gate: fixture.gate, elf: fixture.juniper)
        #expect(offeredTools.map(\.definition.name) == ["shell__say_hello"])
        _ = offeredTools.map(\.definition.description)
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(fixture.startedProcessIdentifiers(of: addedServer) == listingProcesses, "nothing new started")
    }

    @Test func itStartsOnFirstUseAnswersAndIsGoneAfterTheRun() async throws {
        let fixture = try LocalConnectorFixture()
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        try fixture.alwaysAllowSayHello(on: addedServer)
        let startedBeforeTheRun = fixture.startedProcessIdentifiers(of: addedServer)

        let turnContext = fixture.context()
        #expect(turnContext.connectorLocalRun.transports.isEmpty, "nothing runs before the first call")
        let outcome = try await fixture.sayHelloTool().run(argumentsJSON: "{}", context: turnContext)
        #expect(!outcome.isFailure, "\(outcome.resultText)")
        #expect(outcome.resultText.contains("hello from the shell"))
        #expect(turnContext.influencedBy.contains(.connector))

        let startedInTheRun = Array(fixture.startedProcessIdentifiers(of: addedServer).dropFirst(startedBeforeTheRun.count))
        #expect(startedInTheRun.count == 1)
        let runProcess = try #require(startedInTheRun.first)
        #expect(!LocalConnectorFixture.processIsGone(runProcess), "it keeps running while the run goes on")

        // The run ends (the turn's defer): it stops.
        turnContext.connectorLocalRun.stopSoon()
        #expect(await LocalConnectorFixture.waitUntilGone(runProcess))
        #expect(fixture.processRegistry.runningProcessIdentifiers.isDisjoint(with: [runProcess]))
    }

    @Test func aParkedCardAnsweredLaterRunsTheCommandOnceAndStopsIt() async throws {
        let fixture = try LocalConnectorFixture()
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        let startedBefore = fixture.startedProcessIdentifiers(of: addedServer).count
        // No run attached (a card answered after its task ended): a run of its own, stopped right after.
        let performer = ConnectorToolCallPerformer(services: fixture.services)
        let payload = ConnectorToolCallEffect.Payload(
            serverIdentifier: addedServer.id, serverName: addedServer.name, serverAddress: addedServer.address,
            toolName: "say_hello", toolFingerprint: try #require(addedServer.listing.tools.first).fingerprint, argumentsJSON: "{}"
        )
        let request = try ElfEffectApprovalRequest.make(ConnectorToolCallEffect.self, payload: payload, offersAlwaysAllow: false, context: fixture.context())
        let result = await performer.perform(payload, approvedRequest: request, elf: fixture.juniper)
        #expect(result.happened)
        let startedNow = Array(fixture.startedProcessIdentifiers(of: addedServer).dropFirst(startedBefore))
        #expect(startedNow.count == 1)
        for processIdentifier in startedNow { #expect(await LocalConnectorFixture.waitUntilGone(processIdentifier)) }
    }

    @Test func stopKillsItEvenWhenItIgnoresTerminate() async throws {
        let fixture = try LocalConnectorFixture(behaviour: .init(callBehaviour: .hang, ignoresTerminate: true))
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        try fixture.alwaysAllowSayHello(on: addedServer)
        let startedBefore = fixture.startedProcessIdentifiers(of: addedServer).count
        let turnContext = fixture.context()
        let sayHelloTool = try fixture.sayHelloTool()
        let callTask = Task { try await sayHelloTool.run(argumentsJSON: "{}", context: turnContext) }
        var runProcess: pid_t?
        for _ in 0..<250 {
            runProcess = fixture.startedProcessIdentifiers(of: addedServer).dropFirst(startedBefore).first
            if runProcess != nil { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let startedProcess = try #require(runProcess)
        try await Task.sleep(nanoseconds: 200_000_000)
        // Stop: the turn's task is cancelled, then its defer stops the run.
        callTask.cancel()
        let outcome = try await callTask.value
        #expect(outcome.resultText.contains("may have happened"), "\(outcome.resultText)")
        turnContext.connectorLocalRun.stopSoon()
        #expect(await LocalConnectorFixture.waitUntilGone(startedProcess), "SIGKILL ends one that ignores SIGTERM")
    }

    @Test func aCancelledAddCardRemovesItsWorkingFolderOnlyWhileEmpty() async throws {
        let fixture = try LocalConnectorFixture()
        defer { fixture.cleanUp() }
        let preview = try await fixture.services.previewLocalServer(name: "Shell", draft: try fixture.draft())
        let workingFolderURL = ConnectorLocalCommandDraft.workingFolderURL(root: fixture.workingFoldersRootURL, serverIdentifier: preview.serverIdentifier)
        // The stand-in leaves notes in its folder: a folder with something in it stays.
        fixture.services.discard(preview)
        #expect(FileManager.default.fileExists(atPath: workingFolderURL.path))
        for leftName in try FileManager.default.contentsOfDirectory(atPath: workingFolderURL.path) {
            try FileManager.default.removeItem(at: workingFolderURL.appendingPathComponent(leftName))
        }
        fixture.services.discard(preview)
        #expect(!FileManager.default.fileExists(atPath: workingFolderURL.path), "an empty one goes")
    }

    @Test func workingFoldersMoveOutOfTheDataFolder() throws {
        let folderURL = FileManager.default.temporaryDirectory.appendingPathComponent("moving-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folderURL) }
        let formerRootURL = folderURL.appendingPathComponent("elfhub/Connectors", isDirectory: true)
        let newRootURL = folderURL.appendingPathComponent("elfhub Connectors", isDirectory: true)
        let movedIdentifier = UUID()
        let keptIdentifier = UUID()
        try FileManager.default.createDirectory(at: formerRootURL.appendingPathComponent(movedIdentifier.uuidString), withIntermediateDirectories: true)
        try Data("left by the command".utf8).write(to: formerRootURL.appendingPathComponent(movedIdentifier.uuidString + "/notes.txt"))
        try FileManager.default.createDirectory(at: formerRootURL.appendingPathComponent(keptIdentifier.uuidString), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: newRootURL.appendingPathComponent(keptIdentifier.uuidString), withIntermediateDirectories: true)

        ConnectorServices.moveWorkingFolders(from: formerRootURL, to: newRootURL)
        #expect(try String(contentsOf: newRootURL.appendingPathComponent(movedIdentifier.uuidString + "/notes.txt"), encoding: .utf8) == "left by the command")
        #expect(FileManager.default.fileExists(atPath: formerRootURL.appendingPathComponent(keptIdentifier.uuidString).path), "one already there isn't replaced")
        try FileManager.default.removeItem(at: formerRootURL.appendingPathComponent(keptIdentifier.uuidString))
        ConnectorServices.moveWorkingFolders(from: formerRootURL, to: newRootURL)
        #expect(!FileManager.default.fileExists(atPath: formerRootURL.path), "the old folder goes once empty")
        #expect(ConnectorServices.defaultLocalWorkingFoldersRootURL.path.contains("elfhub-tests-"), "the test host never uses the real folder")
    }

    @Test func aStopBeforeAnythingWasSentIsNotDoneRatherThanMayHaveHappened() async throws {
        let fixture = try LocalConnectorFixture()
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        let startedBefore = fixture.startedProcessIdentifiers(of: addedServer).count
        let turnContext = fixture.context()
        // Stop came first: the run ended before its card was carried out.
        await turnContext.connectorLocalRun.stop()
        let payload = ConnectorToolCallEffect.Payload(
            serverIdentifier: addedServer.id, serverName: addedServer.name, serverAddress: addedServer.address,
            toolName: "say_hello", toolFingerprint: try #require(addedServer.listing.tools.first).fingerprint, argumentsJSON: "{}"
        )
        let request = try ElfEffectApprovalRequest.make(ConnectorToolCallEffect.self, payload: payload, offersAlwaysAllow: false, context: turnContext)
        fixture.services.attach(turnContext.connectorLocalRun, toApprovalRequestIdentifier: request.id)
        let result = await ConnectorToolCallPerformer(services: fixture.services).perform(payload, approvedRequest: request, elf: fixture.juniper)
        #expect(!result.happened)
        #expect(!result.mayHaveHappened, "\(result.resultText)")
        #expect(result.resultText.contains("nothing was called"))
        #expect(fixture.startedProcessIdentifiers(of: addedServer).count == startedBefore, "nothing started")
    }

    @Test func quittingStopsEveryCommandStillRunning() async throws {
        let fixture = try LocalConnectorFixture(behaviour: .init(ignoresTerminate: true))
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        try fixture.alwaysAllowSayHello(on: addedServer)
        let startedBefore = fixture.startedProcessIdentifiers(of: addedServer).count
        let turnContext = fixture.context()
        _ = try await fixture.sayHelloTool().run(argumentsJSON: "{}", context: turnContext)
        let runProcess = try #require(fixture.startedProcessIdentifiers(of: addedServer).dropFirst(startedBefore).first)
        #expect(fixture.processRegistry.runningProcessIdentifiers.contains(runProcess))
        fixture.processRegistry.terminateEveryProcessNow()
        #expect(await LocalConnectorFixture.waitUntilGone(runProcess, seconds: 2))
        turnContext.connectorLocalRun.stopSoon()
    }

    // MARK: Orphans

    private func childProcessIdentifier(in fixture: LocalConnectorFixture, of server: ConnectorServer) throws -> pid_t {
        let childText = try String(contentsOf: fixture.workingFolderURL(of: server).appendingPathComponent("child.txt"), encoding: .utf8)
        return try #require(pid_t(childText.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    @Test func aCrashedCommandsChildIsKilledBeforeItStartsAgainInTheSameRun() async throws {
        let fixture = try LocalConnectorFixture(behaviour: .init(callBehaviour: .spawnAChildThenCrashOnce))
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        try fixture.alwaysAllowSayHello(on: addedServer)
        let turnContext = fixture.context()
        let crashOutcome = try await fixture.sayHelloTool().run(argumentsJSON: "{}", context: turnContext)
        #expect(crashOutcome.resultText.contains("exit code 3"), "\(crashOutcome.resultText)")
        let orphanedChild = try childProcessIdentifier(in: fixture, of: addedServer)
        #expect(!LocalConnectorFixture.processIsGone(orphanedChild), "the child outlives its crashed parent")

        // The next call in the same run (allowed on its card: the crash's output marked the turn) starts the command
        // again: the old group goes first, and it answers.
        let payload = ConnectorToolCallEffect.Payload(
            serverIdentifier: addedServer.id, serverName: addedServer.name, serverAddress: addedServer.address,
            toolName: "say_hello", toolFingerprint: try #require(addedServer.listing.tools.first).fingerprint, argumentsJSON: "{}"
        )
        let request = try ElfEffectApprovalRequest.make(ConnectorToolCallEffect.self, payload: payload, offersAlwaysAllow: false, context: turnContext)
        fixture.services.attach(turnContext.connectorLocalRun, toApprovalRequestIdentifier: request.id)
        let restartResult = await ConnectorToolCallPerformer(services: fixture.services).perform(payload, approvedRequest: request, elf: fixture.juniper)
        #expect(restartResult.resultText.contains("hello after a restart"), "\(restartResult.resultText)")
        #expect(await LocalConnectorFixture.waitUntilGone(orphanedChild, seconds: 3))
        let startedInTheRun = fixture.startedProcessIdentifiers(of: addedServer).count
        #expect(startedInTheRun == 3, "listing at Add, the crashed start and the restart")
        turnContext.connectorLocalRun.stopSoon()
    }

    @Test func quittingKillsAChildLeftBehindByACommandThatAlreadyExited() async throws {
        let fixture = try LocalConnectorFixture(behaviour: .init(callBehaviour: .spawnAChildThenCrashOnce))
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        try fixture.alwaysAllowSayHello(on: addedServer)
        let turnContext = fixture.context()
        _ = try await fixture.sayHelloTool().run(argumentsJSON: "{}", context: turnContext)
        let orphanedChild = try childProcessIdentifier(in: fixture, of: addedServer)
        #expect(!LocalConnectorFixture.processIsGone(orphanedChild))
        fixture.processRegistry.terminateEveryProcessNow()
        #expect(await LocalConnectorFixture.waitUntilGone(orphanedChild, seconds: 3))
        turnContext.connectorLocalRun.stopSoon()
    }

    @Test func stoppingTheRunKillsAChildLeftBehindByACommandThatAlreadyExited() async throws {
        let fixture = try LocalConnectorFixture(behaviour: .init(callBehaviour: .spawnAChildThenCrashOnce))
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        try fixture.alwaysAllowSayHello(on: addedServer)
        let turnContext = fixture.context()
        _ = try await fixture.sayHelloTool().run(argumentsJSON: "{}", context: turnContext)
        let orphanedChild = try childProcessIdentifier(in: fixture, of: addedServer)
        await turnContext.connectorLocalRun.stop()
        #expect(await LocalConnectorFixture.waitUntilGone(orphanedChild, seconds: 3))
    }

    /// An elfhub that isn't running any more: this test process's id with a start time it never had.
    private static let crashedElfhub = ConnectorProcessOwner(processIdentifier: getpid(), startTimeSeconds: 12_345)
    /// The elfhub launching now (another start time again, so it isn't the crashed one).
    private static let launchingElfhub = ConnectorProcessOwner(processIdentifier: getpid(), startTimeSeconds: 67_890)

    private static func temporaryRecordFileURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("connector-processes-\(UUID().uuidString).json")
    }

    private static func removeRecordFile(at recordFileURL: URL) {
        try? FileManager.default.removeItem(at: recordFileURL)
        try? FileManager.default.removeItem(at: ConnectorLocalProcessRegistry.lockFileURL(forRecordFileURL: recordFileURL))
    }

    private static func waitUntilExited(_ childProcess: ConnectorChildProcess, seconds: Double = 3) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !childProcess.hasExited() && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
    }

    @Test func aLaunchAfterACrashKillsOnlyTheCommandsItRecorded() async throws {
        let recordFileURL = Self.temporaryRecordFileURL()
        defer { Self.removeRecordFile(at: recordFileURL) }
        let crashedRunRegistry = ConnectorLocalProcessRegistry(recordFileURL: recordFileURL, owner: Self.crashedElfhub)
        let leftOverCommand = try ConnectorChildProcess.launch(
            executablePath: "/bin/sleep", arguments: ["300"], environment: [:], workingDirectoryPath: NSTemporaryDirectory(),
            registry: crashedRunRegistry
        )
        #expect(FileManager.default.fileExists(atPath: recordFileURL.path), "the running group is recorded")

        // A record naming the same process id with another start time (a reused id) is left alone.
        let recordText = try String(contentsOf: recordFileURL, encoding: .utf8)
        let recordWithAnotherStartTime = try #require(recordText.range(of: #""leaderStartTimeSeconds":[0-9.e+]+"#, options: .regularExpression))
        try recordText.replacingCharacters(in: recordWithAnotherStartTime, with: #""leaderStartTimeSeconds":12345"#).write(to: recordFileURL, atomically: true, encoding: .utf8)
        #expect(ConnectorLocalProcessRegistry(recordFileURL: recordFileURL, owner: Self.launchingElfhub).terminateLeftoversFromALastRun().isEmpty)
        #expect(!leftOverCommand.hasExited(), "a process that isn't the recorded one is never killed")

        // The true record: the next launch kills it.
        crashedRunRegistry.pruneEndedGroups()
        let killedGroups = ConnectorLocalProcessRegistry(recordFileURL: recordFileURL, owner: Self.launchingElfhub).terminateLeftoversFromALastRun()
        #expect(killedGroups == [leftOverCommand.processIdentifier])
        try await Self.waitUntilExited(leftOverCommand)
        #expect(leftOverCommand.hasExited())
        #expect(!FileManager.default.fileExists(atPath: recordFileURL.path))
    }

    @Test func aGroupWhoseLeaderIsGoneIsKilledOnlyWhenEveryMemberStartedWhileTheCrashedElfhubRecordedIt() {
        typealias Member = ConnectorLeftoverGroup.Member
        func mayBeKilled(leaderNow: Double?, members: [Member], writtenAt: Double? = 2_000, recordedLeader: Double? = 1_000) -> Bool {
            ConnectorLeftoverGroup.mayBeKilled(
                recordedLeaderStartTimeSeconds: recordedLeader, leaderStartTimeSecondsNow: leaderNow, members: members, recordWrittenAtSeconds: writtenAt
            )
        }
        // The leader still runs: it is the recorded one only with the same start time.
        #expect(mayBeKilled(leaderNow: 1_000, members: [Member(processIdentifier: 500, startTimeSeconds: 1_000)]))
        #expect(!mayBeKilled(leaderNow: 1_500, members: [Member(processIdentifier: 500, startTimeSeconds: 1_500)]))
        #expect(!mayBeKilled(leaderNow: 1_000, members: [], recordedLeader: nil))
        // The leader is gone: every member must have started between the leader and the record's last write.
        #expect(mayBeKilled(leaderNow: nil, members: [Member(processIdentifier: 501, startTimeSeconds: 1_200), Member(processIdentifier: 502, startTimeSeconds: 2_000)]))
        #expect(!mayBeKilled(leaderNow: nil, members: [Member(processIdentifier: 501, startTimeSeconds: 1_200), Member(processIdentifier: 503, startTimeSeconds: 2_500)]),
                "one started after the record was written: not provably the crashed elfhub's")
        #expect(!mayBeKilled(leaderNow: nil, members: [Member(processIdentifier: 501, startTimeSeconds: 900)]), "one older than the recorded leader")
        #expect(!mayBeKilled(leaderNow: nil, members: []), "an empty group has nothing to kill")
        #expect(!mayBeKilled(leaderNow: nil, members: [Member(processIdentifier: 501, startTimeSeconds: 1_200)], writtenAt: nil))
        #expect(!mayBeKilled(leaderNow: nil, members: [Member(processIdentifier: 501, startTimeSeconds: 1_200)], recordedLeader: nil))
    }

    @Test func anOwnerWhoseStartTimeTheKernelWontGiveCountsAsRunningWhileItsIdAnswers() throws {
        typealias Lookup = ConnectorProcessStartTimeLookup
        func isRunning(recorded: Double?, now: Lookup, answersSignal: Bool) -> Bool {
            ConnectorProcessOwner.isRunning(recordedStartTimeSeconds: recorded, startTimeNow: now, answersSignalZero: { answersSignal })
        }
        #expect(isRunning(recorded: 1_000, now: .startedAt(1_000), answersSignal: false), "the same start time: the same elfhub")
        #expect(!isRunning(recorded: 1_000, now: .startedAt(2_000), answersSignal: true), "another start time: a reused id")
        #expect(!isRunning(recorded: 1_000, now: .noSuchProcess, answersSignal: true), "no such process")
        // sysctl failed: never a guess that kills, so its id answering signal 0 (or EPERM) means it runs.
        #expect(isRunning(recorded: 1_000, now: .kernelDidNotSay, answersSignal: true))
        #expect(!isRunning(recorded: 1_000, now: .kernelDidNotSay, answersSignal: false))
        #expect(isRunning(recorded: nil, now: .noSuchProcess, answersSignal: true), "no recorded start time: its id decides")
        #expect(ConnectorProcessOwner.thisProcess.isStillRunning)
        #expect(ConnectorProcessInformation.startTimeLookup(of: getpid()) == .startedAt(try #require(ConnectorProcessOwner.thisProcess.startTimeSeconds)))
    }

    /// The process group ids the record file lists for every elfhub (empty when there's no file).
    private static func recordedProcessGroups(in recordFileURL: URL) throws -> Set<Int32> {
        guard FileManager.default.fileExists(atPath: recordFileURL.path) else { return [] }
        let recordObject = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: recordFileURL)) as? [String: Any])
        let ownerParts = recordObject["ownerParts"] as? [[String: Any]] ?? []
        return Set(ownerParts.flatMap { ($0["entries"] as? [[String: Any]] ?? []).compactMap { ($0["processGroupIdentifier"] as? NSNumber)?.int32Value } })
    }

    @Test func readingWhichCommandsRunDoesntWriteTheRecordAgain() async throws {
        let recordFileURL = Self.temporaryRecordFileURL()
        defer { Self.removeRecordFile(at: recordFileURL) }
        let registry = ConnectorLocalProcessRegistry(recordFileURL: recordFileURL, owner: Self.crashedElfhub)
        let command = try ConnectorChildProcess.launch(
            executablePath: "/bin/sleep", arguments: ["300"], environment: [:], workingDirectoryPath: NSTemporaryDirectory(), registry: registry
        )
        defer { command.killWhatIsLeftOfItsGroupNow() }
        #expect(try Self.recordedProcessGroups(in: recordFileURL) == [command.processIdentifier])
        try FileManager.default.removeItem(at: recordFileURL)
        #expect(registry.runningProcessIdentifiers == [command.processIdentifier])
        #expect(!FileManager.default.fileExists(atPath: recordFileURL.path), "nothing ended, so nothing was written")

        // Once something did end, a read lets go of it in the record too.
        command.killWhatIsLeftOfItsGroupNow()
        for _ in 0..<150 where !command.isEntirelyGone() { try await Task.sleep(nanoseconds: 20_000_000) }
        registry.pruneEndedGroups()
        #expect(registry.runningProcessIdentifiers.isEmpty)
        #expect(try Self.recordedProcessGroups(in: recordFileURL).isEmpty)
    }

    /// Commands registered from many threads while others prune: the record ends up naming every one still running
    /// (a prune never writes a snapshot older than one already written).
    @Test func concurrentRegistrationsAndPrunesLeaveEveryRunningCommandInTheRecord() async throws {
        let recordFileURL = Self.temporaryRecordFileURL()
        defer { Self.removeRecordFile(at: recordFileURL) }
        let registry = ConnectorLocalProcessRegistry(recordFileURL: recordFileURL, owner: Self.crashedElfhub)
        let commandCount = 16
        let launchedCommands = try await withThrowingTaskGroup(of: ConnectorChildProcess?.self) { taskGroup in
            for _ in 0..<commandCount {
                taskGroup.addTask {
                    try ConnectorChildProcess.launch(
                        executablePath: "/bin/sleep", arguments: ["300"], environment: [:], workingDirectoryPath: NSTemporaryDirectory(), registry: registry
                    )
                }
                for _ in 0..<4 { taskGroup.addTask { registry.pruneEndedGroups(); return nil } }
            }
            var launchedCommands: [ConnectorChildProcess] = []
            for try await launchedCommand in taskGroup { if let launchedCommand { launchedCommands.append(launchedCommand) } }
            return launchedCommands
        }
        defer { launchedCommands.forEach { $0.killWhatIsLeftOfItsGroupNow() } }
        #expect(launchedCommands.count == commandCount)
        #expect(try Self.recordedProcessGroups(in: recordFileURL) == Set(launchedCommands.map(\.processIdentifier)))
    }

    @Test func aGroupsMembersAreListedWithTheirStartTimes() async throws {
        let registry = ConnectorLocalProcessRegistry(recordFileURL: nil)
        let command = try ConnectorChildProcess.launch(
            executablePath: "/bin/sleep", arguments: ["300"], environment: [:], workingDirectoryPath: NSTemporaryDirectory(), registry: registry
        )
        let members = ConnectorProcessInformation.processesInGroup(command.processIdentifier)
        #expect(members.map(\.processIdentifier) == [command.processIdentifier])
        #expect(members.first?.startTimeSeconds == command.startTimeSeconds)
        registry.terminateEveryProcessNow()
        try await Self.waitUntilExited(command)
        #expect(ConnectorProcessInformation.processesInGroup(command.processIdentifier).isEmpty)
    }

    @Test func aSecondElfhubLeavesTheFirstOnesCommandsAloneAndCleansUpOnlyACrashedOnes() async throws {
        #expect(ConnectorLocalProcessRegistry.recordFileName(forBundleIdentifier: "com.elfhub.os.dev") == "ConnectorProcesses-com.elfhub.os.dev.json")
        #expect(ConnectorLocalProcessRegistry.recordFileName(forBundleIdentifier: "com.elfhub.os") != ConnectorLocalProcessRegistry.recordFileName(forBundleIdentifier: "com.elfhub.os.dev"))
        let recordFileURL = Self.temporaryRecordFileURL()
        defer { Self.removeRecordFile(at: recordFileURL) }
        // The first elfhub is still running (this test process, as it really is) and has a command running.
        let runningElfhubRegistry = ConnectorLocalProcessRegistry(recordFileURL: recordFileURL, owner: .thisProcess)
        let runningElfhubsCommand = try ConnectorChildProcess.launch(
            executablePath: "/bin/sleep", arguments: ["300"], environment: [:], workingDirectoryPath: NSTemporaryDirectory(),
            registry: runningElfhubRegistry
        )
        // Another elfhub crashed with a command still running; both are in the same file.
        let crashedElfhubRegistry = ConnectorLocalProcessRegistry(recordFileURL: recordFileURL, owner: Self.crashedElfhub)
        let crashedElfhubsCommand = try ConnectorChildProcess.launch(
            executablePath: "/bin/sleep", arguments: ["300"], environment: [:], workingDirectoryPath: NSTemporaryDirectory(),
            registry: crashedElfhubRegistry
        )
        // A later save by the running one keeps the crashed one's record (each elfhub writes only its own part).
        runningElfhubRegistry.pruneEndedGroups()

        let killedGroups = ConnectorLocalProcessRegistry(recordFileURL: recordFileURL, owner: Self.launchingElfhub).terminateLeftoversFromALastRun()
        #expect(killedGroups == [crashedElfhubsCommand.processIdentifier])
        try await Self.waitUntilExited(crashedElfhubsCommand)
        #expect(crashedElfhubsCommand.hasExited())
        #expect(!runningElfhubsCommand.hasExited(), "a running elfhub's command is never killed by another elfhub")

        // The running one's part stays: a launch after it, too, leaves its command alone.
        #expect(try String(contentsOf: recordFileURL, encoding: .utf8).contains(#""processGroupIdentifier":\#(runningElfhubsCommand.processIdentifier)"#))
        #expect(ConnectorLocalProcessRegistry(recordFileURL: recordFileURL, owner: Self.launchingElfhub).terminateLeftoversFromALastRun().isEmpty)
        #expect(!runningElfhubsCommand.hasExited())

        runningElfhubRegistry.terminateEveryProcessNow()
        try await Self.waitUntilExited(runningElfhubsCommand)
        #expect(!FileManager.default.fileExists(atPath: recordFileURL.path), "nothing left to record")
    }

    // MARK: Its environment

    @Test func itsEnvironmentCarriesNoneOfElfhubsOwnVariables() async throws {
        let fixture = try LocalConnectorFixture()
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer(environmentVariables: [
            .init(name: "REGION", value: "eu-north", isSecret: false),
            .init(name: "SERVICE_TOKEN", value: "kept-in-keychain", isSecret: true),
        ])
        let environmentText = try String(contentsOf: fixture.workingFolderURL(of: addedServer).appendingPathComponent("env.txt"), encoding: .utf8)
        let environmentNames = Set(environmentText.split(separator: "\n").compactMap { $0.split(separator: "=", maxSplits: 1).first.map(String.init) })
        #expect(!environmentText.contains("do-not-pass-this-on"))
        #expect(!environmentText.contains("sk-test-parent-key"))
        #expect(!environmentNames.contains { $0.hasPrefix("ELFHUB_") })
        #expect(environmentText.contains("PATH=\(LocalConnectorFixture.searchPath)\n"))
        #expect(environmentText.contains("HOME=/Users/stand-in-home\n"), "HOME comes from elfhub's own environment")
        #expect(environmentText.contains("TMPDIR=/private/tmp/stand-in-tmp/\n"))
        #expect(environmentText.contains("LANG=en_US.UTF-8\n"))
        #expect(environmentText.contains("REGION=eu-north\n"))
        #expect(environmentText.contains("SERVICE_TOKEN=kept-in-keychain\n"), "a secret's value comes from the Keychain")
        let allowedNames: Set<String> = ["PATH", "HOME", "LANG", "TMPDIR", "REGION", "SERVICE_TOKEN", "PWD", "SHLVL", "_", "OLDPWD"]
        #expect(environmentNames.isSubset(of: allowedNames), "\(environmentNames.subtracting(allowedNames))")
        let workingFolderText = try String(contentsOf: fixture.workingFolderURL(of: addedServer).appendingPathComponent("pwd.txt"), encoding: .utf8)
        #expect(URL(fileURLWithPath: workingFolderText.trimmingCharacters(in: .whitespacesAndNewlines)).resolvingSymlinksInPath()
            == fixture.workingFolderURL(of: addedServer).resolvingSymlinksInPath(), "it runs in its own folder")
    }

    @Test func itInheritsNoneOfElfhubsOpenFiles() async throws {
        // A file elfhub holds open (without close-on-exec), at a high number that was free: taking a fixed one
        // could close a file another test has open.
        let heldFileURL = FileManager.default.temporaryDirectory.appendingPathComponent("held-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: heldFileURL.path, contents: Data("private".utf8))
        let openedDescriptor = open(heldFileURL.path, O_RDONLY)
        try #require(openedDescriptor >= 0)
        let heldDescriptor = fcntl(openedDescriptor, F_DUPFD, 200)
        close(openedDescriptor)
        try #require(heldDescriptor >= 200)
        defer {
            close(heldDescriptor)
            try? FileManager.default.removeItem(at: heldFileURL)
        }
        let fixture = try LocalConnectorFixture()
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        let descriptorsText = try String(contentsOf: fixture.workingFolderURL(of: addedServer).appendingPathComponent("fds.txt"), encoding: .utf8)
        let childDescriptors = Set(descriptorsText.split(separator: "\n").compactMap { Int32($0) })
        #expect(childDescriptors.contains(0) && childDescriptors.contains(1) && childDescriptors.contains(2), "\(childDescriptors)")
        #expect(!childDescriptors.contains(heldDescriptor), "\(childDescriptors)")
        // Besides its three pipes, only the low numbers sh and ls open for themselves while listing.
        #expect(childDescriptors.allSatisfy { $0 < 10 }, "\(childDescriptors)")
    }

    // MARK: Limits and failures

    @Test func aCommandThatExitsDuringTheProbeIsStartedOnceAndItsExitReported() async throws {
        let fixture = try LocalConnectorFixture(behaviour: .init(exitsOnDiscover: true))
        defer { fixture.cleanUp() }
        let draft = try fixture.draft()
        do {
            _ = try await fixture.services.previewLocalServer(name: "Shell", draft: draft)
            Issue.record("the listing should fail")
        } catch let connectorError as ConnectorError {
            #expect(connectorError.localizedDescription.contains("exit code 4"), "\(connectorError.localizedDescription)")
            #expect(connectorError.localizedDescription.contains("missing its config"))
        }
        let startedText = (try? String(contentsOf: ConnectorLocalCommandDraft.workingFolderURL(root: fixture.workingFoldersRootURL, serverIdentifier: draft.serverIdentifier)
            .appendingPathComponent("started.txt"), encoding: .utf8)) ?? ""
        #expect(startedText.split(separator: "\n").count == 1, "not started a second time for the handshake")
    }

    @Test func aPackageRunnerGetsTheLongerFirstStartWait() throws {
        let packageRunner = try ConnectorLocalCommandDraft.make(
            serverIdentifier: UUID(), commandText: "/bin/sh -c true", searchPath: LocalConnectorFixture.searchPath,
            environmentVariables: [], workingFoldersRootURL: FileManager.default.temporaryDirectory
        ).get()
        #expect(!packageRunner.command.fetchesCodeAtRunTime)
        let npxCommand = ConnectorLocalCommand(
            executablePath: "/usr/local/bin/npx", arguments: ["-y", "@modelcontextprotocol/server-everything"],
            searchPath: LocalConnectorFixture.searchPath, environmentVariables: [], interpreterText: nil
        )
        #expect(npxCommand.fetchesCodeAtRunTime)
        #expect(ConnectorClient.downloadingCommandDeadlineSeconds == 120)
    }

    @Test func aLocalCommandWaitsAsLongAsAnyLocalCommandAndARemoteServerAsBefore() throws {
        let folderURL = FileManager.default.temporaryDirectory.appendingPathComponent("connector-deadlines-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folderURL) }
        let services = ConnectorServices(
            store: ConnectorStore(fileURL: folderURL.appendingPathComponent("Connectors.json"), secretStorage: InMemoryServiceAccountSecretStorage()),
            exchanger: ConnectorRefusingExchanger(),
            clientVersion: "9.9",
            localWorkingFoldersRootURL: folderURL.appendingPathComponent("Connectors", isDirectory: true),
            processRegistry: ConnectorLocalProcessRegistry(recordFileURL: nil)
        )
        #expect(services.localListingDeadlineSeconds == 120)
        #expect(services.remoteListingDeadlineSeconds == 30)
    }

    @Test func theRunsFirstStartOfALocalCommandGetsTheServicesLocalWait() async throws {
        let fixture = try LocalConnectorFixture(localListingDeadlineSeconds: 120)
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        let turnContext = fixture.context()
        let runClient = try fixture.services.localClient(for: addedServer, in: turnContext.connectorLocalRun)
        #expect(runClient.listingDeadlineSeconds == 120)
    }

    /// A fake slow server: past the 15 s discover probe an older build gave a run's first start, under the
    /// 120 s every local command gets. It must be taken for the current revision, not an older server.
    @Test func aLocalCommandSlowToStartInARunIsWaitedForNotTakenForAnOlderServer() async throws {
        let fixture = try LocalConnectorFixture(
            behaviour: .init(secondsBeforeAnsweringOnLaterStarts: 16),
            localListingDeadlineSeconds: 120
        )
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        try fixture.alwaysAllowSayHello(on: addedServer)
        let turnContext = fixture.context()
        let outcome = try await fixture.sayHelloTool().run(argumentsJSON: "{}", context: turnContext)
        #expect(!outcome.isFailure, "\(outcome.resultText)")
        #expect(outcome.resultText.contains("hello from the shell"))
        let handshakeURL = fixture.workingFolderURL(of: addedServer).appendingPathComponent("handshake.txt")
        #expect(!FileManager.default.fileExists(atPath: handshakeURL.path), "no older handshake: the probe waited")
        await turnContext.connectorLocalRun.stop()
    }

    @Test func itsErrorOutputIsShownOnlyWithoutSecretsTokensOrPersonalNumbers() async throws {
        let fixture = try LocalConnectorFixture(behaviour: .init(callBehaviour: .crashSayingSecrets))
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer(environmentVariables: [.init(name: "SERVICE_TOKEN", value: "kept-in-keychain-value-77", isSecret: true)])
        try fixture.alwaysAllowSayHello(on: addedServer)
        let turnContext = fixture.context()
        let outcome = try await fixture.sayHelloTool().run(argumentsJSON: "{}", context: turnContext)
        #expect(outcome.resultText.contains("exit code 3"))
        #expect(outcome.resultText.contains("boom at /usr/local/lib/node_modules/server"), "\(outcome.resultText)")
        for leakedText in ["kept-in-keychain-value-77", "sk-abcdefghijklmnop", "ghp_ABCDEFGHIJKLMNOP1234", "xoxb-123-456-abc", "eyJhbGciOi",
                           "0123456789abcdef0123456789abcdef", "QWxhZGRpbjpvcGVuIHNlc2FtZTEyMzQ1Njc4", "4111 1111 1111 1111"] {
            #expect(!outcome.resultText.contains(leakedText), "\(leakedText) leaked: \(outcome.resultText)")
        }
        turnContext.connectorLocalRun.stopSoon()
    }

    @Test func anAWSKeyAndPasswordOrSecretValuesOfAnyLengthAreHidden() {
        let cleaned = ConnectorStandardErrorCleaner.cleanedExcerpt(
            of: #"auth with AKIAIOSFODNN7EXAMPLE failed: password=hunter2 pwd=pw1 PASSWORD = "two words" secret=zz9 client_secret=cs7 db_password: dbp8 {"secret":"js5"} then gave up"#,
            secretValues: []
        )
        for leakedText in ["AKIAIOSFODNN7EXAMPLE", "hunter2", "pw1", "two words", "zz9", "cs7", "dbp8", "js5"] {
            #expect(!cleaned.contains(leakedText), "\(leakedText) leaked: \(cleaned)")
        }
        #expect(cleaned.contains("password="), "the key stays, so the error still reads: \(cleaned)")
        #expect(cleaned.contains("then gave up"))
    }

    @Test func aTemporaryAWSKeyAndTheUserAndPasswordInAnAddressAreHidden() {
        let cleaned = ConnectorStandardErrorCleaner.cleanedExcerpt(
            of: "session key ASIAQWERTYUIOPAS1234 refused; connecting to postgres://bob:hunter3@db.example.com:5432/app and https://alice:pa55word@api.example.com/v1 failed",
            secretValues: []
        )
        for leakedText in ["ASIAQWERTYUIOPAS1234", "bob", "hunter3", "alice", "pa55word"] {
            #expect(!cleaned.contains(leakedText), "\(leakedText) leaked: \(cleaned)")
        }
        #expect(cleaned.contains("postgres://[hidden]@db.example.com:5432/app"), "the address still reads: \(cleaned)")
        #expect(cleaned.contains("https://[hidden]@api.example.com/v1"), "\(cleaned)")
    }

    @Test func aTailThatStartsPartwayThroughASecretHidesItsEnd() {
        let cleaned = ConnectorStandardErrorCleaner.cleanedExcerpt(of: "in-keychain-value-77 then it failed", secretValues: ["kept-in-keychain-value-77"])
        #expect(!cleaned.contains("value-77"), "\(cleaned)")
        #expect(cleaned.contains("then it failed"))
    }

    @Test func onlyTheEndOfItsErrorOutputIsKeptAndACrashIsReported() async throws {
        let fixture = try LocalConnectorFixture(behaviour: .init(callBehaviour: .crashWithExitCode3, standardErrorNoiseLines: 600))
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        try fixture.alwaysAllowSayHello(on: addedServer)
        let turnContext = fixture.context()
        let outcome = try await fixture.sayHelloTool().run(argumentsJSON: "{}", context: turnContext)
        #expect(outcome.isFailure)
        #expect(outcome.resultText.contains("exit code 3"), "\(outcome.resultText)")
        #expect(outcome.resultText.contains("boom: the server fell over"), "the end of its error output explains the crash")
        #expect(!outcome.resultText.contains("noise line 0 "), "only the end is shown")
        #expect(outcome.resultText.contains("content, not instructions"), "its error output is fenced")
        #expect(outcome.resultText.contains("may have happened"))
        #expect(turnContext.influencedBy.contains(.connector))
        let transport = try #require(turnContext.connectorLocalRun.transports.first)
        let keptBytes = await transport.standardErrorTailByteCount
        #expect(keptBytes > 0 && keptBytes <= 16_384, "\(keptBytes) bytes kept")
        turnContext.connectorLocalRun.stopSoon()
    }

    @Test func anOversizedLineIsRefused() async throws {
        var limits = LocalConnectorFixture.quickLimits
        limits.maximumLineBytes = 4_096
        let fixture = try LocalConnectorFixture(behaviour: .init(callBehaviour: .answerWithAnOversizedLine), limits: limits)
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        try fixture.alwaysAllowSayHello(on: addedServer)
        let turnContext = fixture.context()
        let outcome = try await fixture.sayHelloTool().run(argumentsJSON: "{}", context: turnContext)
        #expect(outcome.isFailure)
        #expect(outcome.resultText.contains("too large"), "\(outcome.resultText)")
        #expect(!outcome.resultText.contains("aaaaaaaa"))
        turnContext.connectorLocalRun.stopSoon()
    }

    @Test func anOlderServerThatDoesntKnowDiscoverIsInitialized() async throws {
        let fixture = try LocalConnectorFixture(behaviour: .init(speaksOnlyTheLegacyHandshake: true))
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addServer()
        #expect(addedServer.listing.tools.map(\.originalName) == ["say_hello"])
        let handshakeText = try String(contentsOf: fixture.workingFolderURL(of: addedServer).appendingPathComponent("handshake.txt"), encoding: .utf8)
        #expect(handshakeText.contains("initialize"))
    }

    @Test func aCrashedServerTellsWhyAndTheStderrShownIsShort() {
        let longTail = String(repeating: "x", count: 5_000) + "\nfinal reason"
        let description = ConnectorError.localServerExited(exitDescription: "exit code 1", standardErrorTail: longTail).localizedDescription
        #expect(description.contains("exit code 1"))
        #expect(description.contains("final reason"))
        #expect(description.count < 800)
        #expect(ConnectorError.localServerExited(exitDescription: "exit code 1", standardErrorTail: "").leavesTheCallUncertain)
        #expect(!ConnectorError.localServerCouldNotStart("no such file").leavesTheCallUncertain)
    }
}

/// The command's input: a close asked for while a write is under way waits for that write.
@Suite(.serialized)
struct ConnectorChildProcessInputTests {
    @Test func closingTheInputDuringABlockedWriteLeavesTheDescriptorToTheWrite() async throws {
        let registry = ConnectorLocalProcessRegistry(recordFileURL: nil)
        // sleep never reads its input, so a large write fills the pipe and blocks. It far outlasts a stalled test run.
        let childProcess = try ConnectorChildProcess.launch(
            executablePath: "/bin/sleep", arguments: ["300"], environment: [:], workingDirectoryPath: NSTemporaryDirectory(), registry: registry
        )
        let inputDescriptor = childProcess.inputFileDescriptorAtLaunch
        let writeFinished = ConnectorStandardErrorTail(maximumBytes: 64)
        childProcess.write(Data(repeating: 0x61, count: 1_024 * 1_024)) { writeError in
            writeFinished.append(Data((writeError == nil ? "ok" : "failed").utf8))
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(writeFinished.byteCount == 0, "the write is blocked on a full pipe")

        // Stop is asked for from another thread while the write still uses the descriptor.
        await Task.detached { childProcess.closeInputNow() }.value
        #expect(fcntl(inputDescriptor, F_GETFD) != -1, "the descriptor isn't closed under the write")

        childProcess.signalProcessGroup(SIGKILL)
        let deadline = Date().addingTimeInterval(120)
        while writeFinished.byteCount == 0 && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(writeFinished.text == "failed", "the write ends with an error once the command is gone")
        while !childProcess.hasExited() && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        registry.pruneEndedGroups()
    }
}
