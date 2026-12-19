//
//  ElfCommandRunner.swift
//  elfhub
//
//  Runs the command tool's lines (A3) once allowed, with the local
//  connectors' process machinery (R7, ConnectorChildProcess): posix_spawn,
//  a process group of its own, only the standard streams, its input closed,
//  and an environment built from nothing (PATH, HOME, LANG and TMPDIR,
//  ConnectorLocalEnvironment) — none of elfhub's keys or environment
//  variables. A plain line runs as its words, with no shell; a line that
//  needs one runs under `/bin/zsh -f -c` (no startup files). Its whole
//  group is stopped on Stop (the turn or task cancelled, or `stop`), at its
//  time limit, when it ends (whatever it left running), and at quit (the
//  shared registry); its output is collected up to a cap per stream.
//

import Darwin
import Foundation

/// How a run ended.
nonisolated enum ElfCommandRunEnding: Equatable, Sendable {
    case exited(code: Int32)
    case stoppedBySignal(Int32)
    /// It ran past its time limit and was stopped.
    case timedOut
    /// The user stopped it (Stop, Esc, the task stopped).
    case stopped
    case couldNotStart(reason: String)
}

/// What a run printed and how it ended.
nonisolated struct ElfCommandRunOutcome: Equatable, Sendable {
    var ending: ElfCommandRunEnding
    /// What it printed, up to `ElfCommandRunner.maximumKeptStandardOutputBytes`.
    var standardOutput: Data
    /// Everything it printed, counted (more than is kept when it printed past the cap).
    var standardOutputByteCount: Int
    var standardError: Data
    var standardErrorByteCount: Int
    var durationSeconds: Double
}

/// One stream's bytes, kept up to a cap and counted beyond it.
nonisolated final class ElfCommandOutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let maximumKeptBytes: Int
    private var keptBytes = Data()
    private var totalByteCount = 0

    init(maximumKeptBytes: Int) {
        self.maximumKeptBytes = maximumKeptBytes
    }

    func append(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        totalByteCount += data.count
        let roomLeft = maximumKeptBytes - keptBytes.count
        if roomLeft > 0 { keptBytes.append(data.prefix(roomLeft)) }
    }

    var snapshot: (keptBytes: Data, totalByteCount: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (keptBytes, totalByteCount)
    }
}

/// Set once to stop a run; read by the run's wait loop.
nonisolated final class ElfCommandStopRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var isRequested = false

    func request() {
        lock.lock()
        isRequested = true
        lock.unlock()
    }

    var wasRequested: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isRequested
    }
}

@MainActor
final class ElfCommandRunner {
    /// How much of each stream is kept for the output file.
    nonisolated static let maximumKeptStandardOutputBytes = 4 * 1024 * 1024
    nonisolated static let maximumKeptStandardErrorBytes = 1024 * 1024
    /// The shell a line that needs one runs under, with no startup files (-f).
    nonisolated static let shellPath = "/bin/zsh"
    nonisolated static let shellArgumentsBeforeTheLine = ["-f", "-c"]

    private let loginShellPathReader: ConnectorLoginShellPathReading
    private let parentEnvironment: [String: String]
    private let processRegistry: ConnectorLocalProcessRegistry
    /// The user's login shell PATH merged with the standard folders, read once.
    private var cachedSearchPath: String?
    private var stopRequestsByRunIdentifier: [UUID: ElfCommandStopRequest] = [:]
    /// Runs stopped before they started (a task stopped while its card's yes was being checked): they never start.
    private var stoppedRunIdentifiers: Set<UUID> = []
    /// Whether the run's task was stopped meanwhile (set by CompanionManager from the task scheduler), asked again
    /// just before it starts.
    var isRunStopped: ((UUID) -> Bool)?
    /// The process group of each run going on now (a test waits for one to start).
    private(set) var runningProcessGroupIdentifiersByRunIdentifier: [UUID: pid_t] = [:]

    /// `parentEnvironment` is where HOME and TMPDIR come from (elfhub's own, or a test's stand-in); nothing else of it
    /// reaches the command.
    init(
        loginShellPathReader: ConnectorLoginShellPathReading,
        parentEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        processRegistry: ConnectorLocalProcessRegistry = .shared
    ) {
        self.loginShellPathReader = loginShellPathReader
        self.parentEnvironment = parentEnvironment
        self.processRegistry = processRegistry
    }

    /// The PATH a command gets: the user's login shell PATH (read once) and the standard folders.
    func searchPath() async -> String {
        if let cachedSearchPath { return cachedSearchPath }
        let loginShellPath = await loginShellPathReader.loginShellPath()
        let searchPath = ConnectorLocalEnvironment.searchPath(mergingLoginShellPath: loginShellPath)
        cachedSearchPath = searchPath
        return searchPath
    }

    /// The whole environment a command gets.
    func environment() async -> [String: String] {
        ConnectorLocalEnvironment.environment(searchPath: await searchPath(), userVariables: [:], parentEnvironment: parentEnvironment)
    }

    /// Stops a run going on now, or one that hasn't started yet (a stopped task's approved command): it never starts.
    func stop(runIdentifier: UUID) {
        stopRequestsByRunIdentifier[runIdentifier]?.request()
        // Kept only for runs that may still come; a handful at most.
        if stoppedRunIdentifiers.count >= 100 { stoppedRunIdentifiers.removeAll() }
        stoppedRunIdentifiers.insert(runIdentifier)
    }

    /// What a run stopped before it started reports: it didn't run.
    nonisolated static let stoppedBeforeStartingReason = "it was stopped before it started, so it didn't run"

    /// Runs `executablePath` with `arguments` in `workingFolderPath` until it ends, its time limit passes, the
    /// calling task is cancelled or `stop(runIdentifier:)` is called; whatever its group left running is stopped.
    /// `checkBeforeStarting` is asked just before it starts, with nothing awaited between: a reason not to start
    /// (a program that changed since its card) means it doesn't.
    func run(
        executablePath: String,
        arguments: [String],
        workingFolderPath: String,
        timeLimitSeconds: Double,
        runIdentifier: UUID,
        checkBeforeStarting: (() -> String?)? = nil
    ) async -> ElfCommandRunOutcome {
        let stopRequest = ElfCommandStopRequest()
        stopRequestsByRunIdentifier[runIdentifier] = stopRequest
        defer {
            stopRequestsByRunIdentifier[runIdentifier] = nil
            stoppedRunIdentifiers.remove(runIdentifier)
            runningProcessGroupIdentifiersByRunIdentifier[runIdentifier] = nil
        }
        let environment = await environment()
        // Checked again right before it starts, after every await: a Stop that came while its card's yes was being
        // checked (the folder, the program, PATH) means it never runs.
        let wasStoppedBeforeStarting = Task.isCancelled || stopRequest.wasRequested || stoppedRunIdentifiers.contains(runIdentifier)
            || isRunStopped?(runIdentifier) == true
        if wasStoppedBeforeStarting || checkBeforeStarting != nil {
            let reasonNotToStart = wasStoppedBeforeStarting ? Self.stoppedBeforeStartingReason : checkBeforeStarting?()
            if let reasonNotToStart {
                return ElfCommandRunOutcome(
                    ending: .couldNotStart(reason: reasonNotToStart), standardOutput: Data(), standardOutputByteCount: 0,
                    standardError: Data(), standardErrorByteCount: 0, durationSeconds: 0
                )
            }
        }
        let startDate = Date()
        let launchedProcess: ConnectorChildProcess
        do {
            launchedProcess = try ConnectorChildProcess.launch(
                executablePath: executablePath,
                arguments: arguments,
                environment: environment,
                workingDirectoryPath: workingFolderPath,
                registry: processRegistry
            )
        } catch {
            return ElfCommandRunOutcome(
                ending: .couldNotStart(reason: error.localizedDescription),
                standardOutput: Data(), standardOutputByteCount: 0, standardError: Data(), standardErrorByteCount: 0, durationSeconds: 0
            )
        }
        runningProcessGroupIdentifiersByRunIdentifier[runIdentifier] = launchedProcess.processIdentifier
        let processRegistry = processRegistry
        // Waited for off the main actor; the caller's cancellation (Stop, Esc) reaches it through the stop request.
        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                await Self.waitForTheEnd(
                    of: launchedProcess,
                    timeLimitSeconds: timeLimitSeconds,
                    stopRequest: stopRequest,
                    startDate: startDate,
                    processRegistry: processRegistry
                )
            }.value
        } onCancel: {
            stopRequest.request()
        }
    }

    /// The command's input is closed at once (it reads nothing from elfhub); its two streams are read until they
    /// close. A stop (this task cancelled, or the stop request) or the time limit stops its group: SIGTERM, then
    /// SIGKILL. Once its leader exits, whatever it left running in its group is killed.
    private nonisolated static func waitForTheEnd(
        of launchedProcess: ConnectorChildProcess,
        timeLimitSeconds: Double,
        stopRequest: ElfCommandStopRequest,
        startDate: Date,
        processRegistry: ConnectorLocalProcessRegistry
    ) async -> ElfCommandRunOutcome {
        launchedProcess.closeInputNow()
        let standardOutputBuffer = ElfCommandOutputBuffer(maximumKeptBytes: maximumKeptStandardOutputBytes)
        let standardErrorBuffer = ElfCommandOutputBuffer(maximumKeptBytes: maximumKeptStandardErrorBytes)
        let streamsClosed = ElfCommandStopRequest()
        launchedProcess.readRawStreams(
            standardOutput: { standardOutputBuffer.append($0) },
            standardError: { standardErrorBuffer.append($0) },
            whenBothClosed: { streamsClosed.request() }
        )

        let deadline = startDate.addingTimeInterval(timeLimitSeconds)
        var endedEarly: ElfCommandRunEnding?
        while !launchedProcess.hasExited() {
            if stopRequest.wasRequested {
                endedEarly = .stopped
                break
            }
            if Date() >= deadline {
                endedEarly = .timedOut
                break
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        if endedEarly != nil {
            await launchedProcess.terminate(gracefulSeconds: 0, terminateSeconds: 1)
        }
        // What it printed just before exiting is still read; then anything it left running is killed, which closes
        // the streams it held.
        await waitUntil(streamsClosed, atMostSeconds: 0.5)
        launchedProcess.killWhatIsLeftOfItsGroupNow()
        await waitUntil(streamsClosed, atMostSeconds: 1)
        let groupGoneDeadline = Date().addingTimeInterval(1)
        while launchedProcess.processGroupIsAlive() && Date() < groupGoneDeadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        processRegistry.pruneEndedGroups()

        let ending: ElfCommandRunEnding
        if let endedEarly {
            ending = endedEarly
        } else {
            let waitStatus = launchedProcess.exitStatus() ?? 0
            let signalNumber = waitStatus & 0x7F
            ending = signalNumber == 0 ? .exited(code: (waitStatus >> 8) & 0xFF) : .stoppedBySignal(signalNumber)
        }
        let standardOutput = standardOutputBuffer.snapshot
        let standardError = standardErrorBuffer.snapshot
        return ElfCommandRunOutcome(
            ending: ending,
            standardOutput: standardOutput.keptBytes,
            standardOutputByteCount: standardOutput.totalByteCount,
            standardError: standardError.keptBytes,
            standardErrorByteCount: standardError.totalByteCount,
            durationSeconds: Date().timeIntervalSince(startDate)
        )
    }

    private nonisolated static func waitUntil(_ streamsClosed: ElfCommandStopRequest, atMostSeconds seconds: Double) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !streamsClosed.wasRequested && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}
