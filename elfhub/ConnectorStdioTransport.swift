//
//  ConnectorStdioTransport.swift
//  elfhub
//
//  A local command's connector (Reach R7): the stdio transport, the child
//  process behind it, and the run that owns it. As the MCP spec's stdio
//  binding says, messages are newline-delimited JSON-RPC on the command's
//  standard input and output, its standard error is for logs (only the last
//  16 KB is kept, in memory, for an error message), and shutdown is closing
//  its input, then SIGTERM, then SIGKILL.
//
//  The command starts only while an Elf with connectors on is working (a
//  turn or a background task calling one of its tools), on that run's first
//  call, and stops when the run ends (on Stop too), or right after an add
//  card's listing or a Refresh; elfhub's quit stops every one. Never at
//  launch. It runs in its own process group (so a child it starts, such as
//  the node behind npx, stops with it), with only the standard streams open
//  (no other file of elfhub's), in an environment built from nothing
//  (ConnectorLocalEnvironment) and an empty folder of its own.
//

import Darwin
import Foundation

// MARK: - The child process

/// A command started with posix_spawn: its own process group, only stdin/stdout/stderr inherited, signals at their
/// defaults, the given environment and working folder.
nonisolated final class ConnectorChildProcess: @unchecked Sendable {
    /// Its process id, which is also its process group's id (it leads a group of its own).
    let processIdentifier: pid_t
    /// When it started (from the kernel), so a later launch can tell it from another process that got the same id.
    let startTimeSeconds: Double?
    private let registry: ConnectorLocalProcessRegistry
    private let lock = NSLock()
    private var inputFileDescriptor: Int32
    /// The input's descriptor number as it was at launch (tests check it stays open while a write uses it).
    let inputFileDescriptorAtLaunch: Int32
    private let outputFileDescriptor: Int32
    private let errorFileDescriptor: Int32
    private var reapedExitStatus: Int32?
    /// Writes go through one queue, so a command that stops reading blocks only that queue, never the caller.
    private let inputWritingQueue = DispatchQueue(label: "elfhub.connector.stdin")

    private init(
        processIdentifier: pid_t, inputFileDescriptor: Int32, outputFileDescriptor: Int32, errorFileDescriptor: Int32,
        registry: ConnectorLocalProcessRegistry
    ) {
        self.processIdentifier = processIdentifier
        self.startTimeSeconds = ConnectorProcessInformation.startTimeSeconds(of: processIdentifier)
        self.registry = registry
        self.inputFileDescriptor = inputFileDescriptor
        self.inputFileDescriptorAtLaunch = inputFileDescriptor
        self.outputFileDescriptor = outputFileDescriptor
        self.errorFileDescriptor = errorFileDescriptor
    }

    static func launch(
        executablePath: String, arguments: [String], environment: [String: String], workingDirectoryPath: String,
        registry: ConnectorLocalProcessRegistry = .shared
    ) throws -> ConnectorChildProcess {
        var inputPipe: [Int32] = [-1, -1]
        var outputPipe: [Int32] = [-1, -1]
        var errorPipe: [Int32] = [-1, -1]
        guard pipe(&inputPipe) == 0 else { throw ConnectorError.localServerCouldNotStart("no pipe for its input") }
        guard pipe(&outputPipe) == 0 else {
            closeAll(inputPipe)
            throw ConnectorError.localServerCouldNotStart("no pipe for its output")
        }
        guard pipe(&errorPipe) == 0 else {
            closeAll(inputPipe + outputPipe)
            throw ConnectorError.localServerCouldNotStart("no pipe for its error output")
        }
        // elfhub's own ends never leak into anything else it starts; writing to a command that quit is an error, not SIGPIPE.
        for parentEnd in [inputPipe[1], outputPipe[0], errorPipe[0]] {
            _ = fcntl(parentEnd, F_SETFD, FD_CLOEXEC)
        }
        _ = fcntl(inputPipe[1], F_SETNOSIGPIPE, 1)

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_adddup2(&fileActions, inputPipe[0], STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, outputPipe[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, errorPipe[1], STDERR_FILENO)
        posix_spawn_file_actions_addchdir_np(&fileActions, workingDirectoryPath)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Its own process group; every other descriptor closed in the child; signals at their defaults, none blocked.
        let spawnFlags = Int32(POSIX_SPAWN_SETPGROUP) | Int32(POSIX_SPAWN_CLOEXEC_DEFAULT) | Int32(POSIX_SPAWN_SETSIGDEF) | Int32(POSIX_SPAWN_SETSIGMASK)
        posix_spawnattr_setflags(&attributes, Int16(spawnFlags))
        posix_spawnattr_setpgroup(&attributes, 0)
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        sigdelset(&allSignals, SIGKILL)
        sigdelset(&allSignals, SIGSTOP)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)

        let argumentStrings = [executablePath] + arguments
        var argumentPointers: [UnsafeMutablePointer<CChar>?] = argumentStrings.map { strdup($0) } + [nil]
        var environmentPointers: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argumentPointers.forEach { free($0) }
            environmentPointers.forEach { free($0) }
        }
        var processIdentifier: pid_t = 0
        let spawnResult = posix_spawn(&processIdentifier, executablePath, &fileActions, &attributes, &argumentPointers, &environmentPointers)
        // The child's ends belong to it now.
        closeAll([inputPipe[0], outputPipe[1], errorPipe[1]])
        guard spawnResult == 0 else {
            closeAll([inputPipe[1], outputPipe[0], errorPipe[0]])
            throw ConnectorError.localServerCouldNotStart(String(cString: strerror(spawnResult)))
        }
        let childProcess = ConnectorChildProcess(
            processIdentifier: processIdentifier,
            inputFileDescriptor: inputPipe[1],
            outputFileDescriptor: outputPipe[0],
            errorFileDescriptor: errorPipe[0],
            registry: registry
        )
        registry.register(childProcess)
        return childProcess
    }

    private static func closeAll(_ fileDescriptors: [Int32]) {
        for fileDescriptor in fileDescriptors where fileDescriptor >= 0 { close(fileDescriptor) }
    }

    // MARK: Input

    /// Writes the bytes on the input queue; `completion` gets nil or the error.
    func write(_ data: Data, completion: @escaping @Sendable (Error?) -> Void) {
        inputWritingQueue.async { [self] in
            lock.lock()
            let fileDescriptor = inputFileDescriptor
            lock.unlock()
            guard fileDescriptor >= 0 else {
                completion(ConnectorError.localServerStopped)
                return
            }
            var writeError: Error?
            data.withUnsafeBytes { rawBuffer in
                guard var remainingPointer = rawBuffer.baseAddress else { return }
                var remainingCount = rawBuffer.count
                while remainingCount > 0 {
                    let writtenCount = Darwin.write(fileDescriptor, remainingPointer, remainingCount)
                    if writtenCount < 0 {
                        if errno == EINTR { continue }
                        writeError = ConnectorError.localServerExited(exitDescription: "its input closed", standardErrorTail: "")
                        return
                    }
                    remainingCount -= writtenCount
                    remainingPointer = remainingPointer.advanced(by: writtenCount)
                }
            }
            completion(writeError)
        }
    }

    /// Closes its input (after any write already queued): the spec's first step of a shutdown.
    func closeInput() {
        inputWritingQueue.async { [self] in
            closeInputNow()
        }
    }

    /// No new write starts once this returns; the descriptor itself is closed on the input queue, after any write
    /// already using it (a write blocked on a command that stopped reading ends when the signals that follow end
    /// the command). Closing it here could close it under a write, and the number could then be reused by
    /// another file, which the write would go on writing to.
    func closeInputNow() {
        lock.lock()
        let fileDescriptor = inputFileDescriptor
        inputFileDescriptor = -1
        lock.unlock()
        guard fileDescriptor >= 0 else { return }
        inputWritingQueue.async {
            close(fileDescriptor)
        }
    }

    // MARK: Output

    /// Its standard output, line by line (a line longer than `maximumLineBytes` comes as `.lineTooLong`, its bytes
    /// dropped), read on a thread of its own; ends when the command and everything it started close it.
    func outputEvents(maximumLineBytes: Int) -> AsyncStream<ConnectorStdioOutputEvent> {
        let outputFileDescriptor = outputFileDescriptor
        return AsyncStream { continuation in
            let readingThread = Thread {
                var currentLine = Data()
                var isDroppingAnOverlongLine = false
                var readBuffer = [UInt8](repeating: 0, count: 65_536)
                while true {
                    let readCount = read(outputFileDescriptor, &readBuffer, readBuffer.count)
                    if readCount < 0 && errno == EINTR { continue }
                    guard readCount > 0 else { break }
                    for byte in readBuffer[0..<readCount] {
                        if byte == 0x0A {
                            if isDroppingAnOverlongLine {
                                isDroppingAnOverlongLine = false
                            } else {
                                continuation.yield(.line(currentLine))
                            }
                            currentLine.removeAll(keepingCapacity: true)
                        } else if !isDroppingAnOverlongLine {
                            currentLine.append(byte)
                            if currentLine.count > maximumLineBytes {
                                continuation.yield(.lineTooLong)
                                currentLine.removeAll(keepingCapacity: false)
                                isDroppingAnOverlongLine = true
                            }
                        }
                    }
                }
                if !currentLine.isEmpty && !isDroppingAnOverlongLine { continuation.yield(.line(currentLine)) }
                close(outputFileDescriptor)
                continuation.finish()
            }
            readingThread.name = "elfhub.connector.stdout"
            readingThread.start()
        }
    }

    /// Reads its standard error into `tail` (only the last bytes kept) on a thread of its own until it closes.
    func keepStandardErrorTail(in tail: ConnectorStandardErrorTail) {
        let errorFileDescriptor = errorFileDescriptor
        let readingThread = Thread {
            var readBuffer = [UInt8](repeating: 0, count: 16_384)
            while true {
                let readCount = read(errorFileDescriptor, &readBuffer, readBuffer.count)
                if readCount < 0 && errno == EINTR { continue }
                guard readCount > 0 else { break }
                tail.append(Data(readBuffer[0..<readCount]))
            }
            close(errorFileDescriptor)
        }
        readingThread.name = "elfhub.connector.stderr"
        readingThread.start()
    }

    /// Its standard output and standard error as raw bytes (the command tool's run, ElfCommandRunner), each read on a
    /// thread of its own until it closes; `whenBothClosed` once both have.
    func readRawStreams(
        standardOutput: @escaping @Sendable (Data) -> Void,
        standardError: @escaping @Sendable (Data) -> Void,
        whenBothClosed: @escaping @Sendable () -> Void
    ) {
        let closedStreamCount = ConnectorClosedStreamCounter(streamCount: 2, whenAllClosed: whenBothClosed)
        for (fileDescriptor, deliver, threadName) in [
            (outputFileDescriptor, standardOutput, "elfhub.command.stdout"),
            (errorFileDescriptor, standardError, "elfhub.command.stderr"),
        ] {
            let readingThread = Thread {
                var readBuffer = [UInt8](repeating: 0, count: 65_536)
                while true {
                    let readCount = read(fileDescriptor, &readBuffer, readBuffer.count)
                    if readCount < 0 && errno == EINTR { continue }
                    guard readCount > 0 else { break }
                    deliver(Data(readBuffer[0..<readCount]))
                }
                close(fileDescriptor)
                closedStreamCount.streamClosed()
            }
            readingThread.name = threadName
            readingThread.start()
        }
    }

    /// Everything it writes to standard output until it closes, the limit or the time is reached (the login shell's PATH).
    func readAllOutput(maximumBytes: Int, timeLimitSeconds: Double) async -> String {
        let collectedOutput = ConnectorStandardErrorTail(maximumBytes: maximumBytes)
        let readingTask = Task.detached { [self] in
            for await event in outputEvents(maximumLineBytes: maximumBytes) {
                if case let .line(lineData) = event { collectedOutput.append(lineData + Data([0x0A])) }
            }
        }
        let deadline = Date().addingTimeInterval(timeLimitSeconds)
        while Date() < deadline {
            if hasExited() { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        // Whatever arrived after exiting is read too, up to a moment more.
        try? await Task.sleep(nanoseconds: 50_000_000)
        readingTask.cancel()
        return collectedOutput.text
    }

    // MARK: Exit

    /// Whether it exited (reaped once, so its process id is never signalled after it may be reused).
    func hasExited() -> Bool {
        exitStatus() != nil
    }

    /// The raw wait status once it exited, else nil.
    func exitStatus() -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        if let reapedExitStatus { return reapedExitStatus }
        var waitStatus: Int32 = 0
        let waitResult = waitpid(processIdentifier, &waitStatus, WNOHANG)
        // Reaping doesn't take it off the registry: a child it started may still run in its group, and quitting must
        // reach that too. The registry lets go once the whole group is gone.
        if waitResult == processIdentifier {
            reapedExitStatus = waitStatus
            return waitStatus
        }
        if waitResult < 0 && errno == ECHILD {
            reapedExitStatus = 0
            return 0
        }
        return nil
    }

    /// "exit code 3" or "stopped by signal 9".
    func exitDescription() -> String {
        guard let waitStatus = exitStatus() else { return "still running" }
        let signalNumber = waitStatus & 0x7F
        if signalNumber == 0 { return "exit code \((waitStatus >> 8) & 0xFF)" }
        return "stopped by signal \(signalNumber)"
    }

    /// Whether anything in its process group is still running (a child it started may outlive it).
    func processGroupIsAlive() -> Bool {
        kill(-processIdentifier, 0) == 0 || errno == EPERM
    }

    func signalProcessGroup(_ signalNumber: Int32) {
        // Only while the group exists: a reaped leader's id is never reused while its group has members.
        guard !hasExited() || processGroupIsAlive() else { return }
        _ = kill(-processIdentifier, signalNumber)
    }

    /// The spec's shutdown: close its input, wait; SIGTERM to its group, wait; SIGKILL to its group.
    func terminate(gracefulSeconds: Double, terminateSeconds: Double) async {
        closeInputNow()
        if await waitUntilGone(seconds: gracefulSeconds) { return }
        signalProcessGroup(SIGTERM)
        if await waitUntilGone(seconds: terminateSeconds) { return }
        signalProcessGroup(SIGKILL)
        _ = await waitUntilGone(seconds: 1)
        registry.pruneEndedGroups()
    }

    /// Whether it exited and nothing of its group is left.
    func isEntirelyGone() -> Bool {
        hasExited() && !processGroupIsAlive()
    }

    /// Before a crashed command is started again: whatever its group left behind is killed at once (its input closed).
    func killWhatIsLeftOfItsGroupNow() {
        closeInputNow()
        signalProcessGroup(SIGKILL)
        _ = hasExited()
    }

    /// Waits until it exited and its group is empty.
    private func waitUntilGone(seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if hasExited() && !processGroupIsAlive() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        } while Date() < deadline
        return hasExited() && !processGroupIsAlive()
    }

    /// For elfhub's quit: no time to wait politely, so input closed, SIGTERM, a moment, SIGKILL.
    fileprivate func terminateNowForQuit() {
        closeInputNow()
        guard !hasExited() || processGroupIsAlive() else { return }
        _ = kill(-processIdentifier, SIGTERM)
        usleep(200_000)
        if !hasExited() || processGroupIsAlive() { _ = kill(-processIdentifier, SIGKILL) }
        _ = hasExited()
    }
}

/// Counts closed streams and calls back once when the last one closes.
nonisolated final class ConnectorClosedStreamCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var remainingStreamCount: Int
    private let whenAllClosed: @Sendable () -> Void

    init(streamCount: Int, whenAllClosed: @escaping @Sendable () -> Void) {
        remainingStreamCount = streamCount
        self.whenAllClosed = whenAllClosed
    }

    func streamClosed() {
        lock.lock()
        remainingStreamCount -= 1
        let allClosed = remainingStreamCount == 0
        lock.unlock()
        if allClosed { whenAllClosed() }
    }
}

nonisolated enum ConnectorStdioOutputEvent: Sendable {
    case line(Data)
    case lineTooLong
}

/// The last bytes a command wrote to standard error, kept only in memory for an error message, never logged.
nonisolated final class ConnectorStandardErrorTail: @unchecked Sendable {
    private let lock = NSLock()
    private let maximumBytes: Int
    private var keptBytes = Data()

    init(maximumBytes: Int) {
        self.maximumBytes = maximumBytes
    }

    func append(_ data: Data) {
        lock.lock()
        keptBytes.append(data)
        if keptBytes.count > maximumBytes { keptBytes = keptBytes.suffix(maximumBytes) }
        lock.unlock()
    }

    var byteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return keptBytes.count
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: keptBytes, as: UTF8.self)
    }
}

/// What of a command's error output may be shown or saved: its own secret values, anything token-shaped (sk-…, ghp_…,
/// xox…-, AKIA…, Bearer …, long base64 or hex runs), the value of a password=, pwd= or secret= pair (any length) and
/// personal numbers removed from the whole kept tail first, then only the last 300 characters on one line. The raw tail
/// stays in memory only.
nonisolated enum ConnectorStandardErrorCleaner {
    static let hiddenText = "[hidden]"

    private static let tokenPatterns: [NSRegularExpression] = [
        #"(?i)\bbearer\s+[A-Za-z0-9._~+/=-]+"#,
        #"\bsk-[A-Za-z0-9_-]{6,}"#,
        #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{6,}"#,
        #"\bgithub_pat_[A-Za-z0-9_]{6,}"#,
        #"\bxox[abposr]-[A-Za-z0-9-]+"#,
        #"\bAKIA[0-9A-Z]{16}\b"#,
        // A temporary (STS) AWS access key.
        #"\bASIA[0-9A-Z]{16}\b"#,
        #"\b[0-9A-Fa-f]{24,}\b"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }
    /// A key that names a password or secret (db_password, client_secret, PWD, "secret" in JSON…), then = or :, then its
    /// value, however short: the key stays, the value goes.
    private static let passwordPairPattern = try? NSRegularExpression(
        pattern: #"(?i)([A-Za-z0-9_.-]*(?:password|passwd|pwd|secret)["']?)(\s*[=:]\s*)("[^"]*"|'[^']*'|[^\s,;&"'}]+)"#
    )
    /// The user (and password) in an address — scheme://user:password@host —: the scheme and host stay.
    private static let addressUserInformationPattern = try? NSRegularExpression(pattern: #"(?i)\b([a-z][a-z0-9+.-]*://)[^\s/?#@]+@"#)
    /// A run of 24 or more base64 characters holding both a letter and a digit (a key, not a word or a path).
    private static let base64RunPattern = try? NSRegularExpression(pattern: #"[A-Za-z0-9+/_-]{24,}={0,2}"#)

    static func cleanedExcerpt(of standardErrorTail: String, secretValues: [String]) -> String {
        ConnectorText.endOnOneLine(
            cleanedText(of: standardErrorTail, secretValues: secretValues), maximumLength: ConnectorText.maximumShownStandardErrorCharacters
        )
    }

    /// The same cleaning, the whole text kept as it is laid out (the command tool's error output, ElfCommandResultText).
    static func cleanedText(of standardErrorTail: String, secretValues: [String]) -> String {
        var cleanedText = standardErrorTail
        for secretValue in secretValues.filter({ $0.count >= 3 }).sorted(by: { $0.count > $1.count }) {
            cleanedText = cleanedText.replacingOccurrences(of: secretValue, with: hiddenText)
            // The kept tail may begin partway through a secret: its end is removed too.
            for suffixLength in stride(from: secretValue.count - 1, through: 4, by: -1) {
                let secretEnd = String(secretValue.suffix(suffixLength))
                if cleanedText.hasPrefix(secretEnd) {
                    cleanedText = hiddenText + String(cleanedText.dropFirst(secretEnd.count))
                    break
                }
            }
        }
        if let addressUserInformationPattern {
            cleanedText = addressUserInformationPattern.stringByReplacingMatches(
                in: cleanedText, range: NSRange(cleanedText.startIndex..., in: cleanedText), withTemplate: "$1" + hiddenText + "@"
            )
        }
        if let passwordPairPattern {
            cleanedText = passwordPairPattern.stringByReplacingMatches(
                in: cleanedText, range: NSRange(cleanedText.startIndex..., in: cleanedText), withTemplate: "$1$2" + hiddenText
            )
        }
        for tokenPattern in tokenPatterns {
            cleanedText = tokenPattern.stringByReplacingMatches(
                in: cleanedText, range: NSRange(cleanedText.startIndex..., in: cleanedText), withTemplate: hiddenText
            )
        }
        if let base64RunPattern {
            let matches = base64RunPattern.matches(in: cleanedText, range: NSRange(cleanedText.startIndex..., in: cleanedText))
            for match in matches.reversed() {
                guard let matchRange = Range(match.range, in: cleanedText) else { continue }
                let run = cleanedText[matchRange]
                if run.contains(where: \.isLetter) && run.contains(where: \.isNumber) {
                    cleanedText.replaceSubrange(matchRange, with: hiddenText)
                }
            }
        }
        return SensitiveIdentifierDetector.textHidingPersonalNumbers(cleanedText)
    }
}

/// The elfhub that started a recorded command: its process id and its start time (so a process that later got the same
/// id isn't taken for it).
nonisolated struct ConnectorProcessOwner: Codable, Equatable, Sendable {
    let processIdentifier: Int32
    let startTimeSeconds: Double?

    static var thisProcess: ConnectorProcessOwner {
        let processIdentifier = getpid()
        return ConnectorProcessOwner(
            processIdentifier: processIdentifier, startTimeSeconds: ConnectorProcessInformation.startTimeSeconds(of: processIdentifier)
        )
    }

    /// Whether that elfhub is still running: its process id is alive with the same start time. One whose start time
    /// wasn't known, or whose start time the kernel won't give now, counts as running while its id is alive (its
    /// commands are never killed on a guess).
    var isStillRunning: Bool {
        let processIdentifier = self.processIdentifier
        return Self.isRunning(
            recordedStartTimeSeconds: startTimeSeconds,
            startTimeNow: ConnectorProcessInformation.startTimeLookup(of: processIdentifier),
            answersSignalZero: { kill(processIdentifier, 0) == 0 || errno == EPERM }
        )
    }

    /// The decision behind `isStillRunning`. `answersSignalZero`: kill(pid, 0) succeeds or is refused with EPERM (a
    /// process someone else owns is still a process).
    static func isRunning(
        recordedStartTimeSeconds: Double?, startTimeNow: ConnectorProcessStartTimeLookup, answersSignalZero: () -> Bool
    ) -> Bool {
        guard let recordedStartTimeSeconds else { return answersSignalZero() }
        switch startTimeNow {
        case let .startedAt(startTimeSecondsNow): return startTimeSecondsNow == recordedStartTimeSeconds
        case .noSuchProcess: return false
        case .kernelDidNotSay: return answersSignalZero()
        }
    }
}

/// What the kernel says about when a process started.
nonisolated enum ConnectorProcessStartTimeLookup: Equatable, Sendable {
    /// Seconds since 1970 (microsecond precision).
    case startedAt(Double)
    case noSuchProcess
    /// sysctl failed: nothing is known either way.
    case kernelDidNotSay
}

/// Every local command elfhub started whose process group isn't gone yet (its leader may have exited while a child
/// it started still runs), so quitting stops them all. Their group ids and start times are also written to a small
/// file, so a launch after a crash can stop the ones left running (`terminateLeftoversFromALastRun`). The file is one
/// per bundle id (a dev build and the published app share elfhub's data folder), each elfhub writes only its own part
/// of it, under a lock, and a launch never touches the part of an elfhub that is still running.
nonisolated final class ConnectorLocalProcessRegistry: @unchecked Sendable {
    static let shared = ConnectorLocalProcessRegistry(recordFileURL: defaultRecordFileURL)

    private let lock = NSLock()
    private var processesByIdentifier: [pid_t: ConnectorChildProcess] = [:]
    private let recordFileURL: URL?
    /// Whose part of the record file this registry writes (this elfhub; a stand-in in tests).
    private let owner: ConnectorProcessOwner

    /// `recordFileURL`: where the running groups are written (nil keeps none, for a throwaway registry).
    init(recordFileURL: URL?, owner: ConnectorProcessOwner = .thisProcess) {
        self.recordFileURL = recordFileURL
        self.owner = owner
    }

    static var defaultRecordFileURL: URL {
        if CompanionManager.isRunningUnitTests {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("elfhub-tests-connector-processes-\(ProcessInfo.processInfo.processIdentifier).json")
        }
        return ConnectorStore.defaultFileURL.deletingLastPathComponent()
            .appendingPathComponent(recordFileName(forBundleIdentifier: Bundle.main.bundleIdentifier ?? "elfhub"))
    }

    /// ConnectorProcesses-<bundle id>.json: the published app and a dev build each keep their own.
    static func recordFileName(forBundleIdentifier bundleIdentifier: String) -> String {
        let allowedCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-")
        let safeBundleIdentifier = String(String.UnicodeScalarView(bundleIdentifier.unicodeScalars.map { allowedCharacters.contains($0) ? $0 : "_" }))
        return "ConnectorProcesses-\(safeBundleIdentifier).json"
    }

    /// The file locked (flock) while the record is read or written, beside it.
    static func lockFileURL(forRecordFileURL recordFileURL: URL) -> URL {
        recordFileURL.appendingPathExtension("lock")
    }

    func register(_ childProcess: ConnectorChildProcess) {
        lock.lock()
        defer { lock.unlock() }
        processesByIdentifier[childProcess.processIdentifier] = childProcess
        removeEndedGroupsWhileLocked()
        saveRecordWhileLocked()
    }

    /// Lets go of every command whose leader exited and whose group is empty, and writes the record again. The record
    /// is written under the same lock as the snapshot it's made of, so an older snapshot never overwrites a newer one.
    func pruneEndedGroups() {
        lock.lock()
        defer { lock.unlock() }
        removeEndedGroupsWhileLocked()
        saveRecordWhileLocked()
    }

    /// The commands still running. A plain read: the record is written only when a command turned out to have ended.
    var runningProcessIdentifiers: Set<pid_t> {
        lock.lock()
        defer { lock.unlock() }
        if removeEndedGroupsWhileLocked() { saveRecordWhileLocked() }
        return Set(processesByIdentifier.keys)
    }

    /// Takes the commands whose whole group is gone off the list; whether it took any. Called with `lock` held.
    @discardableResult
    private func removeEndedGroupsWhileLocked() -> Bool {
        let endedProcessIdentifiers = processesByIdentifier.values.filter { $0.isEntirelyGone() }.map(\.processIdentifier)
        for endedProcessIdentifier in endedProcessIdentifiers { processesByIdentifier[endedProcessIdentifier] = nil }
        return !endedProcessIdentifiers.isEmpty
    }

    /// Called with `lock` held.
    private func saveRecordWhileLocked() {
        saveRecord(of: Array(processesByIdentifier.values))
    }

    /// elfhub is quitting: every command it started, and whatever their groups still hold, is stopped now.
    func terminateEveryProcessNow() {
        lock.lock()
        let runningProcesses = Array(processesByIdentifier.values)
        lock.unlock()
        for runningProcess in runningProcesses { runningProcess.terminateNowForQuit() }
        pruneEndedGroups()
    }

    // MARK: After a crash

    /// The record file: one part per elfhub that has commands running.
    private struct Record: Codable {
        struct OwnerPart: Codable {
            struct Entry: Codable {
                let processGroupIdentifier: Int32
                let leaderStartTimeSeconds: Double?
            }
            let owner: ConnectorProcessOwner
            let bootTimeSeconds: Double?
            /// When this part was last written (seconds since 1970).
            let savedAtSeconds: Double
            let entries: [Entry]
        }
        var ownerParts: [OwnerPart]
    }

    /// Writes this elfhub's part of the record (removing it when nothing runs), leaving every other elfhub's part as it is.
    private func saveRecord(of runningProcesses: [ConnectorChildProcess]) {
        withLockedRecord { record, _ in
            record.ownerParts.removeAll { $0.owner == owner }
            guard !runningProcesses.isEmpty else { return }
            record.ownerParts.append(Record.OwnerPart(
                owner: owner,
                bootTimeSeconds: ConnectorProcessInformation.bootTimeSeconds(),
                savedAtSeconds: Date().timeIntervalSince1970,
                entries: runningProcesses.map {
                    Record.OwnerPart.Entry(processGroupIdentifier: $0.processIdentifier, leaderStartTimeSeconds: $0.startTimeSeconds)
                }
            ))
        }
    }

    /// Reads the record, lets `change` edit it and writes it back (the file removed when no part is left), all while
    /// holding an exclusive flock on the lock file beside it, so two elfhubs never write over each other's parts.
    /// `change` also gets the file's modification time (seconds since 1970), when there was a file.
    private func withLockedRecord(_ change: (inout Record, Double?) -> Void) {
        guard let recordFileURL else { return }
        try? FileManager.default.createDirectory(at: recordFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lockFileDescriptor = open(Self.lockFileURL(forRecordFileURL: recordFileURL).path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard lockFileDescriptor >= 0 else { return }
        defer { close(lockFileDescriptor) }
        while flock(lockFileDescriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { return }
        }
        defer { flock(lockFileDescriptor, LOCK_UN) }

        let recordData = try? Data(contentsOf: recordFileURL)
        let modificationDate = (try? FileManager.default.attributesOfItem(atPath: recordFileURL.path))?[.modificationDate] as? Date
        // A file that doesn't decode is an empty record (never a reason to kill anything).
        var record = recordData.flatMap { try? JSONDecoder().decode(Record.self, from: $0) } ?? Record(ownerParts: [])
        change(&record, recordData == nil ? nil : modificationDate?.timeIntervalSince1970)
        if record.ownerParts.isEmpty {
            try? FileManager.default.removeItem(at: recordFileURL)
            return
        }
        guard let changedData = try? JSONEncoder().encode(record) else { return }
        try? changedData.write(to: recordFileURL, options: .atomic)
    }

    /// At launch: the groups an elfhub that isn't running any more (it crashed) left running are killed — never a
    /// running elfhub's (its process id alive with its recorded start time), only from the same boot, and only a group
    /// that is provably the recorded one (`ConnectorLeftoverGroup.mayBeKilled`); any other entry is just dropped.
    /// Returns the groups killed; the crashed elfhubs' parts are dropped.
    @discardableResult
    func terminateLeftoversFromALastRun() -> [pid_t] {
        var killedGroups: [pid_t] = []
        withLockedRecord { record, fileModifiedAtSeconds in
            var keptOwnerParts: [Record.OwnerPart] = []
            for ownerPart in record.ownerParts {
                if ownerPart.owner == owner || ownerPart.owner.isStillRunning {
                    keptOwnerParts.append(ownerPart)
                    continue
                }
                guard let recordedBootTime = ownerPart.bootTimeSeconds, recordedBootTime == ConnectorProcessInformation.bootTimeSeconds() else { continue }
                // The latest a group member of that elfhub's can have started: when its part was last written.
                let recordWrittenAtSeconds = [ownerPart.savedAtSeconds, fileModifiedAtSeconds].compactMap { $0 }.min()
                for entry in ownerPart.entries where entry.processGroupIdentifier > 1 {
                    let processGroupIdentifier = entry.processGroupIdentifier
                    let mayBeKilled = ConnectorLeftoverGroup.mayBeKilled(
                        recordedLeaderStartTimeSeconds: entry.leaderStartTimeSeconds,
                        leaderStartTimeSecondsNow: ConnectorProcessInformation.startTimeSeconds(of: processGroupIdentifier),
                        members: ConnectorProcessInformation.processesInGroup(processGroupIdentifier),
                        recordWrittenAtSeconds: recordWrittenAtSeconds
                    )
                    if mayBeKilled, kill(-processGroupIdentifier, SIGKILL) == 0 { killedGroups.append(processGroupIdentifier) }
                }
            }
            record.ownerParts = keptOwnerParts
        }
        return killedGroups
    }
}

/// Whether a group a crashed elfhub recorded is provably still its own, so it may be killed at the next launch.
nonisolated enum ConnectorLeftoverGroup {
    struct Member: Equatable, Sendable {
        let processIdentifier: pid_t
        let startTimeSeconds: Double
    }

    /// While the leader runs: only when it is the very process recorded (same start time; a group id is its leader's
    /// process id, so it can't name another group while the leader lives). Once the leader is gone: only when every
    /// member started between the recorded leader's start and the record's last write (each was started by the
    /// recorded command while elfhub still recorded it); anything else is left alone and its entry dropped.
    static func mayBeKilled(
        recordedLeaderStartTimeSeconds: Double?, leaderStartTimeSecondsNow: Double?, members: [Member], recordWrittenAtSeconds: Double?
    ) -> Bool {
        guard let recordedLeaderStartTimeSeconds else { return false }
        if let leaderStartTimeSecondsNow {
            return leaderStartTimeSecondsNow == recordedLeaderStartTimeSeconds
        }
        guard let recordWrittenAtSeconds, !members.isEmpty else { return false }
        return members.allSatisfy { member in
            member.startTimeSeconds >= recordedLeaderStartTimeSeconds && member.startTimeSeconds <= recordWrittenAtSeconds
        }
    }
}

/// What the kernel says about a process and the machine (sysctl).
nonisolated enum ConnectorProcessInformation {
    /// When the process started, in seconds since 1970 (microsecond precision), or nil when there's no such process
    /// or the kernel didn't say.
    static func startTimeSeconds(of processIdentifier: pid_t) -> Double? {
        guard case let .startedAt(startTimeSeconds) = startTimeLookup(of: processIdentifier) else { return nil }
        return startTimeSeconds
    }

    /// When the process started, that there's no such process (sysctl answers with nothing), or that sysctl failed.
    static func startTimeLookup(of processIdentifier: pid_t) -> ConnectorProcessStartTimeLookup {
        var processInformation = kinfo_proc()
        var informationSize = MemoryLayout<kinfo_proc>.stride
        var managementInformationBase: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, processIdentifier]
        guard sysctl(&managementInformationBase, 4, &processInformation, &informationSize, nil, 0) == 0 else { return .kernelDidNotSay }
        guard informationSize > 0 else { return .noSuchProcess }
        let startTime = processInformation.kp_proc.p_un.__p_starttime
        return .startedAt(Double(startTime.tv_sec) + Double(startTime.tv_usec) / 1_000_000)
    }

    /// Every process in a process group, with its start time (KERN_PROC_PGRP); empty when the group has none or the
    /// kernel couldn't list it (then nothing is killed).
    static func processesInGroup(_ processGroupIdentifier: pid_t) -> [ConnectorLeftoverGroup.Member] {
        var managementInformationBase: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PGRP, processGroupIdentifier]
        var listSize = 0
        guard sysctl(&managementInformationBase, 4, nil, &listSize, nil, 0) == 0, listSize > 0 else { return [] }
        let entryStride = MemoryLayout<kinfo_proc>.stride
        // Room for a few more, in case the group grew between the two calls.
        let capacity = listSize / entryStride + 8
        var processList = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
        listSize = capacity * entryStride
        guard sysctl(&managementInformationBase, 4, &processList, &listSize, nil, 0) == 0 else { return [] }
        return processList.prefix(listSize / entryStride).map { processInformation in
            let startTime = processInformation.kp_proc.p_un.__p_starttime
            return ConnectorLeftoverGroup.Member(
                processIdentifier: processInformation.kp_proc.p_pid,
                startTimeSeconds: Double(startTime.tv_sec) + Double(startTime.tv_usec) / 1_000_000
            )
        }
    }

    static func bootTimeSeconds() -> Double? {
        var bootTime = timeval()
        var bootTimeSize = MemoryLayout<timeval>.stride
        var managementInformationBase: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&managementInformationBase, 2, &bootTime, &bootTimeSize, nil, 0) == 0 else { return nil }
        return Double(bootTime.tv_sec) + Double(bootTime.tv_usec) / 1_000_000
    }
}

// MARK: - The transport

/// What a local command may send and keep.
nonisolated struct ConnectorStdioLimits: Sendable {
    /// One line of its output (one message).
    var maximumLineBytes = 8 * 1_024 * 1_024
    /// Everything read while waiting for one answer (notifications and logs on stdout included).
    var maximumBytesPerAnswer = 16 * 1_024 * 1_024
    /// The end of its standard error kept for an error message.
    var maximumStandardErrorBytes = 16_384
    /// After its input closes, how long it has to exit before SIGTERM, then before SIGKILL.
    var gracefulShutdownSeconds: Double = 2
    var terminateSeconds: Double = 2

    static let standard = ConnectorStdioLimits()
}

/// How to start the command.
nonisolated struct ConnectorStdioLaunch: Sendable {
    let executablePath: String
    let arguments: [String]
    let environment: [String: String]
    let workingFolderURL: URL
    var registry: ConnectorLocalProcessRegistry = .shared
    /// Its secret variables' values: removed from its error output before any of it is shown.
    var secretValues: [String] = []
}

/// Newline-delimited JSON-RPC over a command's standard input and output. Started on the first message, stopped by
/// `stop()` (the run ended); a command that exits on its own is reported with its exit status and the end of its
/// standard error, and the next message starts it again (a legacy session is told it's gone, so it re-initializes).
actor ConnectorStdioTransport: ConnectorTransport {
    nonisolated var probesEraWithDiscover: Bool { true }

    private let launch: ConnectorStdioLaunch
    private let limits: ConnectorStdioLimits
    private var childProcess: ConnectorChildProcess?
    /// Every command this transport started (one per restart): `stop()` makes sure each group is gone.
    private var startedProcesses: [ConnectorChildProcess] = []
    private var standardErrorTail: ConnectorStandardErrorTail?
    private var processGeneration = 0
    private var currentProcessHasEnded = false
    private var currentProcessHadLegacySession = false
    private var pendingAnswers: [Int: CheckedContinuation<ConnectorIncomingAnswer, Error>] = [:]
    private var deadlineTasks: [Int: Task<Void, Never>] = [:]
    private var bytesReadWhileWaiting = 0
    private var nextRequestIdentifier = 1
    private var isStopped = false
    /// Every process this transport started (tests check each is gone).
    private(set) var launchedProcessIdentifiers: [pid_t] = []

    init(launch: ConnectorStdioLaunch, limits: ConnectorStdioLimits = .standard) {
        self.launch = launch
        self.limits = limits
    }

    /// How much of its standard error is kept (at most `maximumStandardErrorBytes`).
    var standardErrorTailByteCount: Int { standardErrorTail?.byteCount ?? 0 }

    var runningProcessIdentifier: pid_t? {
        guard let childProcess, !childProcess.hasExited() else { return nil }
        return childProcess.processIdentifier
    }

    func forgetSession() {
        currentProcessHadLegacySession = false
    }

    /// A local command's session ends with the command itself (`stop()`).
    func endSession() {}

    func send(_ message: ConnectorOutgoingMessage) async throws -> ConnectorIncomingAnswer {
        // Nothing has gone out yet: a stop here is "not done", never "may have happened".
        guard !isStopped, !Task.isCancelled else { throw ConnectorError.stoppedBeforeSending }
        if childProcess == nil || currentProcessHasEnded {
            // A legacy session lived in the command that stopped: the client starts a new one.
            if currentProcessHadLegacySession && message.method != "initialize" {
                currentProcessHadLegacySession = false
                throw ConnectorError.legacySessionExpired
            }
            try startProcess()
        }
        if message.method == "initialize" { currentProcessHadLegacySession = true }
        let requestIdentifier = nextRequestIdentifier
        nextRequestIdentifier += 1
        let lineData = try Self.encodedLine(for: message, requestIdentifier: requestIdentifier)
        guard let childProcess else { throw ConnectorError.localServerStopped }
        if message.isNotification {
            try await write(lineData, to: childProcess)
            return .accepted
        }
        let generation = processGeneration
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ConnectorIncomingAnswer, Error>) in
                pendingAnswers[requestIdentifier] = continuation
                let sendsCancellation = message.method != "server/discover"
                deadlineTasks[requestIdentifier] = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(max(message.deadlineSeconds, 0.01) * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    await self?.abandon(requestIdentifier, because: ConnectorError.timedOut, sendsCancellation: sendsCancellation)
                }
                childProcess.write(lineData) { [weak self] writeError in
                    guard let writeError else { return }
                    Task { await self?.failIfStillCurrent(requestIdentifier, generation: generation, error: writeError) }
                }
            }
        } onCancel: {
            Task { [weak self] in await self?.abandon(requestIdentifier, because: CancellationError(), sendsCancellation: true) }
        }
    }

    /// The run ended (or Stop, or the add card's listing is done): fail what waits, and shut the command down.
    func stop() async {
        isStopped = true
        failEveryPendingAnswer(with: ConnectorError.localServerStopped)
        if let childProcess {
            await childProcess.terminate(gracefulSeconds: limits.gracefulShutdownSeconds, terminateSeconds: limits.terminateSeconds)
        }
        // An earlier start's group (a command that crashed and was started again) may have left a child behind.
        for startedProcess in startedProcesses where !startedProcess.isEntirelyGone() {
            await startedProcess.terminate(gracefulSeconds: 0, terminateSeconds: limits.terminateSeconds)
        }
    }

    // MARK: Starting

    private func startProcess() throws {
        // A command that exited may have left a child in its group: it goes before the new one starts.
        childProcess?.killWhatIsLeftOfItsGroupNow()
        try? FileManager.default.createDirectory(at: launch.workingFolderURL, withIntermediateDirectories: true)
        let launchedProcess = try ConnectorChildProcess.launch(
            executablePath: launch.executablePath,
            arguments: launch.arguments,
            environment: launch.environment,
            workingDirectoryPath: launch.workingFolderURL.path,
            registry: launch.registry
        )
        startedProcesses.append(launchedProcess)
        processGeneration += 1
        let generation = processGeneration
        childProcess = launchedProcess
        currentProcessHasEnded = false
        currentProcessHadLegacySession = false
        bytesReadWhileWaiting = 0
        launchedProcessIdentifiers.append(launchedProcess.processIdentifier)
        let standardErrorTail = ConnectorStandardErrorTail(maximumBytes: limits.maximumStandardErrorBytes)
        self.standardErrorTail = standardErrorTail
        launchedProcess.keepStandardErrorTail(in: standardErrorTail)
        let outputEvents = launchedProcess.outputEvents(maximumLineBytes: limits.maximumLineBytes)
        Task { [weak self] in
            for await outputEvent in outputEvents {
                await self?.handle(outputEvent, generation: generation)
            }
            await self?.handleOutputEnded(generation: generation)
        }
    }

    // MARK: Reading

    private func handle(_ outputEvent: ConnectorStdioOutputEvent, generation: Int) async {
        guard generation == processGeneration else { return }
        switch outputEvent {
        case .lineTooLong:
            // The stream can't be trusted past a line that big: what waits fails, and the command is stopped.
            failEveryPendingAnswer(with: ConnectorError.answerTooLarge)
            await stopCurrentProcessAfterABrokenStream()
        case let .line(lineData):
            if !pendingAnswers.isEmpty {
                bytesReadWhileWaiting += lineData.count + 1
                if bytesReadWhileWaiting > limits.maximumBytesPerAnswer {
                    failEveryPendingAnswer(with: ConnectorError.answerTooLarge)
                    await stopCurrentProcessAfterABrokenStream()
                    return
                }
            }
            handleMessageLine(lineData)
        }
    }

    private func handleMessageLine(_ lineData: Data) {
        // A line that isn't a JSON object (a log printed to stdout by mistake) is skipped.
        guard let message = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else { return }
        if let method = message["method"] as? String {
            if let serverRequestIdentifier = message["id"] {
                answer(serverRequest: method, identifier: serverRequestIdentifier)
            }
            return
        }
        guard let identifier = message["id"], let requestIdentifier = Self.integerIdentifier(identifier),
              pendingAnswers[requestIdentifier] != nil,
              let answer = ConnectorHTTPTransport.answer(inMessageData: lineData, requestIdentifier: requestIdentifier) else { return }
        resolve(requestIdentifier, with: .success(answer))
    }

    /// A legacy server's own request: a ping gets an empty result, anything else (elicitation, sampling, roots) an error.
    private func answer(serverRequest method: String, identifier: Any) {
        var replyMessage: [String: Any] = ["jsonrpc": "2.0", "id": identifier]
        if method == "ping" {
            replyMessage["result"] = [String: Any]()
        } else {
            let unsupportedFeature = method == "elicitation/create" ? "elicitation" : ConnectorText.singleLine(method, maximumLength: 60)
            replyMessage["error"] = ["code": -32601, "message": "elfhub doesn't support \(unsupportedFeature)"]
        }
        guard let childProcess, var replyData = try? JSONSerialization.data(withJSONObject: replyMessage, options: [.sortedKeys]) else { return }
        replyData.append(0x0A)
        childProcess.write(replyData) { _ in }
    }

    private func handleOutputEnded(generation: Int) async {
        guard generation == processGeneration, let childProcess else { return }
        // Its output closed: it exited (or is about to). Wait a moment for its status, then report it.
        let deadline = Date().addingTimeInterval(1)
        while !childProcess.hasExited() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        currentProcessHasEnded = true
        let tailText = cleanedStandardErrorExcerpt()
        failEveryPendingAnswer(with: isStopped
            ? ConnectorError.localServerStopped
            : ConnectorError.localServerExited(exitDescription: childProcess.exitDescription(), standardErrorTail: tailText))
    }

    /// The only part of its error output that leaves this transport (into an error a model or the action log reads).
    private func cleanedStandardErrorExcerpt() -> String {
        ConnectorStandardErrorCleaner.cleanedExcerpt(of: standardErrorTail?.text ?? "", secretValues: launch.secretValues)
    }

    private func stopCurrentProcessAfterABrokenStream() async {
        guard let childProcess else { return }
        currentProcessHasEnded = true
        processGeneration += 1
        await childProcess.terminate(gracefulSeconds: 0, terminateSeconds: limits.terminateSeconds)
    }

    // MARK: Answers

    private func write(_ lineData: Data, to childProcess: ConnectorChildProcess) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            childProcess.write(lineData) { writeError in
                if let writeError { continuation.resume(throwing: writeError) } else { continuation.resume() }
            }
        }
    }

    private func resolve(_ requestIdentifier: Int, with result: Result<ConnectorIncomingAnswer, Error>) {
        deadlineTasks.removeValue(forKey: requestIdentifier)?.cancel()
        guard let continuation = pendingAnswers.removeValue(forKey: requestIdentifier) else { return }
        if pendingAnswers.isEmpty { bytesReadWhileWaiting = 0 }
        continuation.resume(with: result)
    }

    private func failIfStillCurrent(_ requestIdentifier: Int, generation: Int, error: Error) {
        guard generation == processGeneration else { return }
        let tailText = cleanedStandardErrorExcerpt()
        let reportedError: Error
        if let childProcess, childProcess.hasExited() {
            reportedError = ConnectorError.localServerExited(exitDescription: childProcess.exitDescription(), standardErrorTail: tailText)
        } else {
            reportedError = error
        }
        resolve(requestIdentifier, with: .failure(reportedError))
    }

    /// A request given up on (its deadline, Stop): it fails here, and the command is told with notifications/cancelled
    /// (never for the version probe, which an older server may not expect before initialize).
    private func abandon(_ requestIdentifier: Int, because error: Error, sendsCancellation: Bool) {
        guard pendingAnswers[requestIdentifier] != nil else { return }
        resolve(requestIdentifier, with: .failure(error))
        guard sendsCancellation, !currentProcessHasEnded, let childProcess,
              let cancellationLine = try? Self.encodedLine(for: ConnectorOutgoingMessage(
                  method: "notifications/cancelled",
                  paramsJSON: (try? JSONSerialization.data(withJSONObject: ["requestId": requestIdentifier, "reason": "elfhub stopped waiting"])) ?? Data("{}".utf8),
                  isNotification: true, protocolVersionHeader: nil, routingHeaders: [], deadlineSeconds: 1
              ), requestIdentifier: 0) else { return }
        childProcess.write(cancellationLine) { _ in }
    }

    private func failEveryPendingAnswer(with error: Error) {
        for requestIdentifier in Array(pendingAnswers.keys) {
            resolve(requestIdentifier, with: .failure(error))
        }
    }

    // MARK: Lines

    /// One JSON-RPC message on one line (JSON text never holds a raw newline: they're escaped inside strings).
    static func encodedLine(for message: ConnectorOutgoingMessage, requestIdentifier: Int) throws -> Data {
        guard let params = try JSONSerialization.jsonObject(with: message.paramsJSON) as? [String: Any] else {
            throw ConnectorError.notAnMCPAnswer("params must be an object")
        }
        var body: [String: Any] = ["jsonrpc": "2.0", "method": message.method, "params": params]
        if !message.isNotification { body["id"] = requestIdentifier }
        var lineData = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        lineData.append(0x0A)
        return lineData
    }

    private static func integerIdentifier(_ identifier: Any) -> Int? {
        if let numberIdentifier = identifier as? NSNumber { return numberIdentifier.intValue }
        if let textIdentifier = identifier as? String { return Int(textIdentifier) }
        return nil
    }
}

// MARK: - The run that owns the commands

/// The local commands one turn or background task started: each on its first call there, all stopped when the run
/// ends (`stop`, from the turn's or task's end — Stop included). A call outside any run (a parked card answered later,
/// an add card's listing, a Refresh) gets a run of its own, stopped as soon as it's done.
@MainActor
final class ConnectorLocalRun {
    private var clientsByServerIdentifier: [UUID: (commandText: String, transport: ConnectorStdioTransport, client: ConnectorClient)] = [:]
    private(set) var isStopped = false
    /// Per command, the tools its first start in this run listed differently from the listing the user saw.
    private var changedToolNamesByServerIdentifier: [UUID: Set<String>] = [:]

    func changedToolNames(forServerIdentifier serverIdentifier: UUID) -> Set<String>? {
        changedToolNamesByServerIdentifier[serverIdentifier]
    }

    func recordChangedToolNames(_ changedToolNames: Set<String>, forServerIdentifier serverIdentifier: UUID) {
        changedToolNamesByServerIdentifier[serverIdentifier] = changedToolNames
    }

    func client(for server: ConnectorServer, making makeClient: () -> (ConnectorStdioTransport, ConnectorClient)) throws -> ConnectorClient {
        guard !isStopped else { throw ConnectorError.stoppedBeforeSending }
        if let existingEntry = clientsByServerIdentifier[server.id], existingEntry.commandText == server.address {
            return existingEntry.client
        }
        let (transport, client) = makeClient()
        clientsByServerIdentifier[server.id] = (server.address, transport, client)
        return client
    }

    /// An add card's listing or a Refresh: the client made for it belongs to this run, so stopping the run stops it.
    func adopt(transport: ConnectorStdioTransport, client: ConnectorClient, serverIdentifier: UUID, commandText: String) {
        clientsByServerIdentifier[serverIdentifier] = (commandText, transport, client)
    }

    var transports: [ConnectorStdioTransport] {
        clientsByServerIdentifier.values.map(\.transport)
    }

    /// Stops every command this run started and waits until each is gone.
    func stop() async {
        isStopped = true
        let startedTransports = transports
        clientsByServerIdentifier.removeAll()
        for transport in startedTransports { await transport.stop() }
    }

    /// For a turn's or task's `defer`, which can't wait: the commands stop in the background.
    func stopSoon() {
        guard !isStopped else { return }
        isStopped = true
        let startedTransports = transports
        clientsByServerIdentifier.removeAll()
        guard !startedTransports.isEmpty else { return }
        Task {
            for transport in startedTransports { await transport.stop() }
        }
    }
}
