//
//  KitActServer.swift
//  elfhub
//
//  The app's end of `elfhub act`. While a kit command runs, its run.sh
//  calls the `$ELFHUB_ACT` wrapper (written here, in Application Support/
//  elfhub/KitRuntime), which execs elfhub's own binary as a command line
//  tool (KitActCommandLine); that sends one step to this socket and prints
//  the answer. Each step is performed by KitScreenActionExecutor.
//
//  Who may ask: only elfhub's own binary, run by this user, with the token
//  of a run that is going now (KitCommandRunner begins and ends a session
//  around every run). A token is random, handed only to that run's script
//  through its environment, and dead once the run ends; the session it
//  names carries the run's deadline and Stop. Connections use the browser
//  bridge's socket server and framing (BrowserExtensionSocketServer) with
//  their own peer rule (KitActPeerRules).
//
//  Started at launch (never in the unit-test host) and stopped at quit.
//

import AppKit
import Foundation

// MARK: - Stop and session

/// Stops one run: its script is ended and every later step refused.
@MainActor
final class KitRunStopSignal {
    private(set) var isStopRequested = false
    private var stopHandlers: [(registrationIdentifier: UUID, stopHandler: () -> Void)] = []

    /// Nonisolated so it can be a default argument.
    nonisolated init() {}

    func stop() {
        guard !isStopRequested else { return }
        isStopRequested = true
        let handlersToRun = stopHandlers
        stopHandlers.removeAll()
        handlersToRun.forEach { $0.stopHandler() }
    }

    /// Runs `stopHandler` on Stop (at once when already stopped). A wait
    /// that can end before Stop takes it back with the returned id
    /// (`removeStopHandler`), so it doesn't outlive that wait.
    @discardableResult
    func onStop(_ stopHandler: @escaping () -> Void) -> UUID {
        let registrationIdentifier = UUID()
        if isStopRequested {
            stopHandler()
        } else {
            stopHandlers.append((registrationIdentifier: registrationIdentifier, stopHandler: stopHandler))
        }
        return registrationIdentifier
    }

    func removeStopHandler(_ registrationIdentifier: UUID) {
        stopHandlers.removeAll { $0.registrationIdentifier == registrationIdentifier }
    }
}

/// One running command, as its steps see it.
@MainActor
final class KitActSession {
    let token: String
    let commandReference: KitCommandReference
    let deadline: Date
    let stopSignal: KitRunStopSignal
    let onProgress: (String) -> Void
    private let currentDate: () -> Date
    /// True for a built-in or official kit: only those may log out, lock
    /// the screen, shut down or restart (a third-party kit is refused).
    let kitMayLeaveTheSession: Bool

    var performedStepCount = 0
    /// Steps of this run that worked and act: open-url, click, hover, drag, keys, type. Not open-app, which the writer
    /// puts back for the apps the hand steps act in.
    var performedActingStepCount = 0
    /// Why the latest step that failed wasn't done: the run's reason when
    /// the script then gives up.
    var lastStepFailure: String?
    private(set) var actedApplicationBundleIdentifiers: [String] = []
    /// Where the pointer was before the run's first pointer click, so it
    /// goes back there at the end (unless the user moved it since).
    private(set) var pointerLocationBeforeFirstClick: CGPoint?
    private var hasRememberedPointer = false
    /// Set when the run is over (its script ended, or elfhub stopped
    /// listening), so a step still in flight doesn't act after it.
    private(set) var hasEnded = false

    init(
        token: String,
        commandReference: KitCommandReference,
        deadline: Date,
        stopSignal: KitRunStopSignal,
        onProgress: @escaping (String) -> Void,
        currentDate: @escaping () -> Date = Date.init,
        kitMayLeaveTheSession: Bool = false
    ) {
        self.kitMayLeaveTheSession = kitMayLeaveTheSession
        self.token = token
        self.commandReference = commandReference
        self.deadline = deadline
        self.stopSignal = stopSignal
        self.onProgress = onProgress
        self.currentDate = currentDate
    }

    /// Why no further step (or typed character) may run, or nil.
    func reasonItCantGoOn() -> String? {
        if hasEnded { return "that kit command isn't running any more." }
        if stopSignal.isStopRequested { return "stopped." }
        if currentDate() >= deadline { return "the command ran out of time." }
        return nil
    }

    func markEnded() {
        hasEnded = true
    }

    func secondsLeft() -> Double {
        max(0, deadline.timeIntervalSince(currentDate()))
    }

    func recordActed(inApplication applicationBundleIdentifier: String) {
        if actedApplicationBundleIdentifiers.last != applicationBundleIdentifier {
            actedApplicationBundleIdentifiers.append(applicationBundleIdentifier)
        }
    }

    func rememberPointerBeforeFirstClick(_ pointerLocation: CGPoint?) {
        guard !hasRememberedPointer else { return }
        hasRememberedPointer = true
        pointerLocationBeforeFirstClick = pointerLocation
    }
}

/// What a run's script is given to reach this server.
struct KitActSessionTicket: Equatable {
    let token: String
    let socketPath: String
    /// The `elfhub-act` wrapper the script calls as `$ELFHUB_ACT`.
    let actCommandPath: String
}

@MainActor
protocol KitActSessionRegistering: AnyObject {
    /// A session for a run, or nil when steps can't be taken (the server
    /// isn't listening).
    func beginSession(
        for commandReference: KitCommandReference,
        deadline: Date,
        stopSignal: KitRunStopSignal,
        onProgress: @escaping (String) -> Void,
        kitMayLeaveTheSession: Bool
    ) -> KitActSessionTicket?

    /// Ends the session (its token is dead from now on) and returns it.
    func endSession(token: String) -> KitActSession?
}

// MARK: - Who may connect

nonisolated enum KitActPeerRules {
    /// Accepts only this user's process running elfhub's own binary.
    /// The connection is filed under a placeholder "browser": the bridge's
    /// socket server is reused, and nothing here reads that part.
    static func acceptance(for peerFacts: BridgePeerFacts, appExecutablePath: String) -> BridgePeerAcceptance? {
        guard let peerUserIdentifier = peerFacts.peerUserIdentifier,
              peerUserIdentifier == peerFacts.ourUserIdentifier,
              let peerExecutablePath = peerFacts.peerExecutablePath,
              resolvedPath(peerExecutablePath) == resolvedPath(appExecutablePath) else { return nil }
        return BridgePeerAcceptance(
            browserProcessIdentifier: peerFacts.parentProcessIdentifier ?? 0,
            browserBundleIdentifier: "elfhub-act",
            browserName: "elfhub act"
        )
    }

    static func resolvedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// The wrapper script: elfhub's binary in its command line mode, with
    /// the step's arguments. The path is double-quoted with the characters
    /// that matter inside double quotes escaped.
    static func wrapperScriptText(appExecutablePath: String) -> String {
        var escapedPath = ""
        for character in appExecutablePath {
            if ["\\", "\"", "$", "`"].contains(character) {
                escapedPath.append("\\")
            }
            escapedPath.append(character)
        }
        return "#!/bin/sh\nexec \"\(escapedPath)\" act \"$@\"\n"
    }
}

// MARK: - The server

@MainActor
final class KitActServer: KitActSessionRegistering {
    static let shared = KitActServer(
        socketPath: KitActServer.productionSocketPath,
        runtimeDirectory: KitActServer.productionRuntimeDirectory,
        makeExecutor: { KitScreenActionExecutor(controller: AccessibilityKitScreenController()) }
    )

    /// ~/Library/Application Support/elfhub/kit-act.sock
    nonisolated static var productionSocketPath: String {
        ElfHome.defaultElfhubDataDirectory.appendingPathComponent("kit-act.sock").path
    }

    /// ~/Library/Application Support/elfhub/KitRuntime: the wrapper script.
    nonisolated static var productionRuntimeDirectory: URL {
        ElfHome.defaultElfhubDataDirectory.appendingPathComponent("KitRuntime", isDirectory: true)
    }

    static let actWrapperFileName = "elfhub-act"

    private let socketPath: String
    private let runtimeDirectory: URL
    private let makeExecutor: () -> KitScreenActionExecutor
    private lazy var executor = makeExecutor()
    private var socketServer: BrowserExtensionSocketServer?
    private var socketServerGeneration = 0
    private var sessionsByToken: [String: KitActSession] = [:]

    private(set) var isListening = false

    init(socketPath: String, runtimeDirectory: URL, makeExecutor: @escaping () -> KitScreenActionExecutor) {
        self.socketPath = socketPath
        self.runtimeDirectory = runtimeDirectory
        self.makeExecutor = makeExecutor
    }

    var actWrapperPath: String {
        runtimeDirectory.appendingPathComponent(Self.actWrapperFileName).path
    }

    /// Writes the wrapper script and starts listening (does nothing while
    /// already listening).
    func start() throws {
        guard socketServer == nil else { return }
        guard let appExecutablePath = Bundle.main.executablePath else {
            throw BrowserExtensionBridgeError.couldNotListen("elfhub's own binary wasn't found")
        }
        try writeWrapperScript(appExecutablePath: appExecutablePath)

        socketServerGeneration += 1
        let generation = socketServerGeneration
        let newSocketServer = BrowserExtensionSocketServer(
            socketPath: socketPath,
            peerValidator: { peerFacts in
                KitActPeerRules.acceptance(for: peerFacts, appExecutablePath: appExecutablePath)
            },
            eventHandler: { [weak self] socketEvent in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.handle(socketEvent, fromGeneration: generation)
                    }
                }
            }
        )
        try newSocketServer.startListening()
        socketServer = newSocketServer
        isListening = true
    }

    func stop() {
        socketServer?.stop()
        socketServer = nil
        socketServerGeneration += 1
        isListening = false
        for session in sessionsByToken.values {
            session.markEnded()
            session.stopSignal.stop()
        }
        sessionsByToken.removeAll()
    }

    private func writeWrapperScript(appExecutablePath: String) throws {
        try FileManager.default.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)
        let wrapperURL = runtimeDirectory.appendingPathComponent(Self.actWrapperFileName)
        let wrapperText = KitActPeerRules.wrapperScriptText(appExecutablePath: appExecutablePath)
        if (try? String(contentsOf: wrapperURL, encoding: .utf8)) != wrapperText {
            try wrapperText.write(to: wrapperURL, atomically: true, encoding: .utf8)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapperURL.path)
    }

    // MARK: Sessions

    func beginSession(
        for commandReference: KitCommandReference,
        deadline: Date,
        stopSignal: KitRunStopSignal,
        onProgress: @escaping (String) -> Void,
        kitMayLeaveTheSession: Bool
    ) -> KitActSessionTicket? {
        guard isListening else { return nil }
        let token = UUID().uuidString + UUID().uuidString
        sessionsByToken[token] = KitActSession(
            token: token,
            commandReference: commandReference,
            deadline: deadline,
            stopSignal: stopSignal,
            onProgress: onProgress,
            kitMayLeaveTheSession: kitMayLeaveTheSession
        )
        return KitActSessionTicket(token: token, socketPath: socketPath, actCommandPath: actWrapperPath)
    }

    func endSession(token: String) -> KitActSession? {
        guard let endedSession = sessionsByToken.removeValue(forKey: token) else { return nil }
        // Before the pointer goes back: a step still running (typing, or
        // waiting for a page to settle) is refused at its next check, so it
        // can't act, or move the pointer, after the run is reported over.
        endedSession.markEnded()
        if let pointerLocationBeforeFirstClick = endedSession.pointerLocationBeforeFirstClick {
            ScreenActionSynthesizer.restorePointerIfUntouched(to: pointerLocationBeforeFirstClick)
        }
        return endedSession
    }

    // MARK: Steps

    private func handle(_ socketEvent: BrowserExtensionSocketEvent, fromGeneration generation: Int) {
        guard generation == socketServerGeneration else { return }
        guard case let .messageReceived(connectionIdentifier, receivedMessage) = socketEvent else { return }
        guard let requestData = try? JSONSerialization.data(withJSONObject: receivedMessage.jsonObject),
              let request = try? JSONDecoder().decode(KitActRequest.self, from: requestData) else {
            send(.failure("elfhub couldn't read that step."), toConnection: connectionIdentifier)
            return
        }
        guard let session = sessionsByToken[request.token] else {
            send(.failure("that kit command isn't running any more."), toConnection: connectionIdentifier)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let response = await executor.perform(request, in: session)
            send(response, toConnection: connectionIdentifier)
        }
    }

    private func send(_ response: KitActResponse, toConnection connectionIdentifier: UUID) {
        guard let socketServer, let responseData = try? JSONEncoder().encode(response) else { return }
        socketServer.send(NativeMessageFraming.frame(responseData), toConnection: connectionIdentifier)
    }
}
