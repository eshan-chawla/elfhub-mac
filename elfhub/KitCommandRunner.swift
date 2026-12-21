//
//  KitCommandRunner.swift
//  elfhub
//
//  Runs one kit command: a page command's run.js inside a web page
//  (KitPageCodeRunner), or its run.sh, as `/bin/sh run.sh` in a
//  scratch folder made for the run and removed after it (ELFHUB_COMMAND_FOLDER is
//  the command's own folder; an exported kit loses the file's execute bit), with
//  these three set for a screen command only:
//    ELFHUB_ACT          the `elfhub act` wrapper, for screen steps
//    ELFHUB_RUN_TOKEN    the run's token, so those steps are accepted
//    ELFHUB_ACT_SOCKET   where to send them
//  (and KIT_ACT, Kit Spec's name for the same wrapper) and, for every command,
//    ELFHUB_COMMAND_FOLDER the command's own folder (and KIT_COMMAND_FOLDER)
//    ELFHUB_INPUT_<NAME> each input ("folder" → ELFHUB_INPUT_FOLDER)
//    ELFHUB_URLENCODED_INPUT_<NAME> the same value percent-encoded for a web
//                        address (letters, digits and -._~ kept)
//    KIT_INPUT_<NAME>    each input under Kit Spec's name, for any kit
//  and a plain PATH. The command's timeout (COMMAND.md, at most 5 minutes)
//  ends it, and so do Stop and the task being cancelled. The first and
//  last 32 KB of output are kept, and the Elf is told when the middle was
//  left out. A run that worked reports its last line of output (or
//  "Done."); one that didn't reports why: the step that failed
//  (KitActSession.lastStepFailure), else its last line of errors.
//
//  Every run is one action-log entry, and is counted in the kit's
//  .stats.json. A script runs only when its kit is elfhub's own as shipped
//  or passed its check for its current files (KitLibrary.trust) — checked
//  here, where every script starts. Whether a run may start at all (action
//  mode for an Elf, Accessibility for everyone) is decided in `run`, which
//  every caller passes: the `kit` tool and its chains, the saver's trial
//  runs, and the user's own button for a built-in command ("Set up for
//  me"). A refused run is neither counted nor logged.
//

import Foundation

nonisolated enum KitCommandOutcome: String, Equatable, Sendable {
    case done
    case failed
    case stopped
}

nonisolated struct KitCommandResult: Equatable, Sendable {
    var outcome: KitCommandOutcome
    /// One or two lines for whoever asked: the command's last line of
    /// output, or why it didn't work. At most 600 characters.
    var summary: String
    var standardOutput: String = ""
    /// Its output was over the cap, so the middle of standardOutput was left out.
    var outputWasCut = false
    /// A page command's list came from a page that went on below what its
    /// code loaded (KitCompletenessRules.mayBeIncomplete).
    var mayBeIncomplete = false
    /// It failed because of its own code (it threw, ran out of time, a
    /// list never finished loading) — not the browser, the extension or
    /// the page in front — so rewriting it could help.
    var isTheCodesFault = false
    /// How a list it loaded with elfhub.loadAll fell short, when one did.
    var listLoadingProblem: String? = nil
    /// A page command ran in a tab opened in the background.
    var ranInBackgroundTab = false
    /// It loaded a list (or scrolled) while its tab was out of sight,
    /// where a page that loads as it scrolls may not load more.
    var loadedWhileHidden = false
    /// Its page held the extension's visibility helper (a tab the
    /// extension opened hidden, 1.12.0 on), so the page read as on screen.
    var ranWithVisibilityHelper = false
    /// Its lists against the counts their page shows.
    var listCountVerdict: KitListCountVerdict = .unknown
    /// What a run with the page shown apart after one in the background showed about
    /// where the command's page should open from now on.
    var pagePlacementLesson: KitPagePlacementLesson? = nil
    /// How loading the whole page before a page command's run ended, for a run that asked for it
    /// (`loadsWholePageFirst`); nil for any other run, and from an extension too old to say.
    var wholePageLoad: KitWholePageLoad? = nil
    /// The run was refused before it began (action mode, Accessibility, the kit's check, a missing kit or
    /// command, …): its summary is safe to pass to the Elf as it is: elfhub's own words, with anything else in
    /// it fenced, and nothing was counted or logged.
    var wasRefusedBeforeStarting = false
    /// The summary is elfhub's own words, with anything a script or page wrote already fenced in it, so it
    /// goes to the Elf as it is. Unlike `wasRefusedBeforeStarting`, the run did happen (a completeness check
    /// of a trial), so it was counted and logged.
    var summaryIsSafeToPassPlain = false
    /// How many acting screen steps a script performed before it ended (0 for other kinds).
    var actingStepsPerformed = 0

    static let maximumSummaryCharacters = 600
}

/// The user's yes on the approval card for one run of a high-impact
/// command (`KitCommandRunEffect`): which command, the kit's files as the
/// card showed them and the exact inputs it showed. The runner runs it only
/// while all three hold.
nonisolated struct KitHighImpactRunApproval: Equatable, Sendable {
    let commandReference: KitCommandReference
    let kitFingerprint: String
    let inputs: [String: String]
}

/// Who started a run, for the action log.
nonisolated enum KitRunStarter: Equatable, Sendable {
    /// The user's own press on a button that runs a built-in command.
    case userPress(buttonTitle: String)
    /// An Elf, through the `kit` tool.
    case elf(name: String)

    var consentDecisionText: String {
        switch self {
        case let .userPress(buttonTitle): return "the user pressed \(buttonTitle)"
        case let .elf(name): return "\(name) ran a kit command"
        }
    }
}

// MARK: - Starting the script

nonisolated struct KitScriptExit: Equatable, Sendable {
    var exitStatus: Int32
    var standardOutput: String
    var standardError: String
    var didTimeOut = false
    var wasStopped = false
    /// Its output was over the cap, so the middle of standardOutput was left out.
    var standardOutputWasCut = false
}

@MainActor
protocol KitScriptLaunching {
    func run(
        scriptURL: URL,
        workingDirectoryURL: URL,
        environment: [String: String],
        timeoutInSeconds: Int,
        stopSignal: KitRunStopSignal
    ) async -> KitScriptExit
}

/// Runs the script with /bin/sh as a child process.
@MainActor
final class ProcessKitScriptLauncher: KitScriptLaunching {
    static let maximumCapturedBytes = 64 * 1024

    /// Nonisolated so it can be a default argument.
    nonisolated init() {}

    func run(
        scriptURL: URL,
        workingDirectoryURL: URL,
        environment: [String: String],
        timeoutInSeconds: Int,
        stopSignal: KitRunStopSignal
    ) async -> KitScriptExit {
        let scriptProcess = Process()
        scriptProcess.executableURL = URL(fileURLWithPath: "/bin/sh")
        scriptProcess.arguments = [scriptURL.path]
        scriptProcess.currentDirectoryURL = workingDirectoryURL
        scriptProcess.environment = environment
        scriptProcess.standardInput = FileHandle.nullDevice
        let standardOutputCollector = CappedOutputCollector(maximumBytes: Self.maximumCapturedBytes)
        let standardErrorCollector = CappedOutputCollector(maximumBytes: Self.maximumCapturedBytes)
        let standardOutputPipe = Pipe()
        let standardErrorPipe = Pipe()
        scriptProcess.standardOutput = standardOutputPipe
        scriptProcess.standardError = standardErrorPipe
        // Output is only ever taken as it arrives, never with a blocking
        // read: a command the script left running could hold a pipe open
        // for as long as it likes, and the run must not wait on it.
        for (outputPipe, outputCollector) in [(standardOutputPipe, standardOutputCollector), (standardErrorPipe, standardErrorCollector)] {
            outputPipe.fileHandleForReading.readabilityHandler = { readHandle in
                let availableData = readHandle.availableData
                if availableData.isEmpty {
                    // The end of the pipe: every process writing to it is gone.
                    readHandle.readabilityHandler = nil
                    outputCollector.markEndOfFile()
                } else {
                    outputCollector.append(availableData)
                }
            }
        }

        let runFlags = ScriptRunFlags()
        let exitStatus: Int32 = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Int32, Never>) in
                scriptProcess.terminationHandler = { finishedProcess in
                    continuation.resume(returning: finishedProcess.terminationStatus)
                }
                do {
                    try scriptProcess.run()
                } catch {
                    scriptProcess.terminationHandler = nil
                    runFlags.couldNotStart = true
                    standardErrorCollector.append(Data("couldn't start the command: \(error.localizedDescription)".utf8))
                    continuation.resume(returning: -1)
                    return
                }
                stopSignal.onStop {
                    runFlags.wasStopped = true
                    if scriptProcess.isRunning { Self.endProcessGroup(of: scriptProcess) }
                }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(timeoutInSeconds) * 1_000_000_000)
                    if scriptProcess.isRunning {
                        runFlags.didTimeOut = true
                        Self.endProcessGroup(of: scriptProcess)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in stopSignal.stop() }
        }

        // What's still in the pipes arrives through the handlers. When
        // something the script started still holds them open after a short
        // while, its whole group is ended too: a command runs and reports
        // back, it leaves nothing behind.
        if !runFlags.couldNotStart, !(await Self.waitForEndOfOutput(standardOutputCollector, standardErrorCollector)) {
            Self.endProcessGroup(of: scriptProcess)
            _ = await Self.waitForEndOfOutput(standardOutputCollector, standardErrorCollector)
        }
        standardOutputPipe.fileHandleForReading.readabilityHandler = nil
        standardErrorPipe.fileHandleForReading.readabilityHandler = nil
        return KitScriptExit(
            exitStatus: exitStatus,
            standardOutput: standardOutputCollector.text,
            standardError: standardErrorCollector.text,
            didTimeOut: runFlags.didTimeOut,
            wasStopped: runFlags.wasStopped,
            standardOutputWasCut: standardOutputCollector.wasCut
        )
    }

    /// Ends the script and everything it started. Process starts it as the
    /// leader of its own process group, so the group gets the signal; and
    /// since a command can leave the group (or the group may not have been
    /// made), every process it started is found first, by parent, and
    /// ended too. Whatever ignores the polite signal in the group is
    /// killed a second later.
    private static func endProcessGroup(of scriptProcess: Process) {
        let scriptProcessIdentifier = scriptProcess.processIdentifier
        guard scriptProcessIdentifier > 0 else { return }
        // Found before anything ends: once the script is gone, what it
        // started no longer has it as its parent.
        let startedProcessIdentifiers = descendantProcessIdentifiers(of: scriptProcessIdentifier)
        kill(-scriptProcessIdentifier, SIGTERM)
        for startedProcessIdentifier in startedProcessIdentifiers {
            kill(startedProcessIdentifier, SIGTERM)
        }
        kill(scriptProcessIdentifier, SIGTERM)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            kill(-scriptProcessIdentifier, SIGKILL)
        }
    }

    /// Every process below `parentProcessIdentifier` (children, their
    /// children…), at most 256.
    static func descendantProcessIdentifiers(of parentProcessIdentifier: pid_t) -> [pid_t] {
        var descendantIdentifiers: [pid_t] = []
        var parentsToVisit = [parentProcessIdentifier]
        while let visitedParent = parentsToVisit.popLast(), descendantIdentifiers.count < 256 {
            let childCount = proc_listchildpids(visitedParent, nil, 0)
            guard childCount > 0 else { continue }
            var childIdentifiers = [pid_t](repeating: 0, count: Int(childCount) + 16)
            let filledCount = childIdentifiers.withUnsafeMutableBytes { childBuffer in
                proc_listchildpids(visitedParent, childBuffer.baseAddress, Int32(childBuffer.count))
            }
            guard filledCount > 0 else { continue }
            for childIdentifier in childIdentifiers.prefix(Int(filledCount)) where childIdentifier > 0 && !descendantIdentifiers.contains(childIdentifier) {
                descendantIdentifiers.append(childIdentifier)
                parentsToVisit.append(childIdentifier)
            }
        }
        return descendantIdentifiers
    }

    /// Waits (without blocking) until both pipes reached their end, for
    /// at most `maximumSeconds`; false when one is still open.
    private static func waitForEndOfOutput(
        _ standardOutputCollector: CappedOutputCollector,
        _ standardErrorCollector: CappedOutputCollector,
        maximumSeconds: Double = 2
    ) async -> Bool {
        let waitDeadline = Date().addingTimeInterval(maximumSeconds)
        while !(standardOutputCollector.isAtEndOfFile && standardErrorCollector.isAtEndOfFile) {
            guard Date() < waitDeadline else { return false }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return true
    }

    /// What ended the script, set from the stop and timeout handlers.
    @MainActor
    private final class ScriptRunFlags {
        var didTimeOut = false
        var wasStopped = false
        var couldNotStart = false
    }
}

/// Bytes from a pipe, kept up to a cap; appended to from the pipe's queue.
/// Over the cap it keeps the first and the last half of the cap, so a
/// command's last line (usually its answer) survives a long progress log.
nonisolated final class CappedOutputCollector: @unchecked Sendable {
    private let maximumBytes: Int
    private var headData = Data()
    private var tailData = Data()
    private var totalByteCount = 0
    private var hasReachedEndOfFile = false
    private let lock = NSLock()

    init(maximumBytes: Int) {
        self.maximumBytes = maximumBytes
    }

    private var headMaximumBytes: Int { maximumBytes / 2 }
    // The rest of the cap, so head plus tail is exactly the cap even when it is odd.
    private var tailMaximumBytes: Int { maximumBytes - headMaximumBytes }

    func markEndOfFile() {
        lock.lock()
        defer { lock.unlock() }
        hasReachedEndOfFile = true
    }

    var isAtEndOfFile: Bool {
        lock.lock()
        defer { lock.unlock() }
        return hasReachedEndOfFile
    }

    func append(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !data.isEmpty else { return }
        totalByteCount += data.count
        var bytesForTail = data
        let roomLeftInHead = headMaximumBytes - headData.count
        if roomLeftInHead > 0 {
            headData.append(data.prefix(roomLeftInHead))
            bytesForTail = data.dropFirst(roomLeftInHead)
        }
        tailData.append(bytesForTail)
        if tailData.count > tailMaximumBytes {
            tailData = Data(tailData.suffix(tailMaximumBytes))
        }
    }

    /// More came than the cap, so the middle was left out of `text`.
    var wasCut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return totalByteCount > maximumBytes
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        guard totalByteCount > maximumBytes else {
            return String(decoding: headData + tailData, as: UTF8.self)
        }
        // Neither cut may land inside a character, or it would decode as U+FFFD.
        let completeHead = Self.withoutIncompleteLastCharacter(headData)
        let completeTail = Data(tailData.drop(while: { ($0 & 0b1100_0000) == 0b1000_0000 }))
        let leftOutByteCount = totalByteCount - completeHead.count - completeTail.count
        return String(decoding: completeHead, as: UTF8.self)
            + "\n… (\(leftOutByteCount) bytes left out) …\n"
            + String(decoding: completeTail, as: UTF8.self)
    }

    private static func withoutIncompleteLastCharacter(_ bytes: Data) -> Data {
        guard !bytes.isEmpty else { return bytes }
        // Look back at most 3 bytes for the lead byte of the last character.
        for distanceFromEnd in 1...min(3, bytes.count) {
            let byte = bytes[bytes.endIndex - distanceFromEnd]
            if (byte & 0b1100_0000) == 0b1000_0000 { continue }   // a continuation byte
            let expectedLength: Int
            if byte >= 0b1111_0000 { expectedLength = 4 }
            else if byte >= 0b1110_0000 { expectedLength = 3 }
            else if byte >= 0b1100_0000 { expectedLength = 2 }
            else { expectedLength = 1 }
            return expectedLength > distanceFromEnd ? Data(bytes.dropLast(distanceFromEnd)) : bytes
        }
        return bytes
    }
}

// MARK: - The runner

@MainActor
final class KitCommandRunner {
    private let library: KitLibrary
    private let sessionRegistry: KitActSessionRegistering?
    /// Read as each run starts, so a switch turned off a moment ago holds.
    private let isActionModeEnabled: () -> Bool
    private let hasAccessibilityPermission: () -> Bool
    private let scriptLauncher: KitScriptLaunching
    /// Runs page commands' code through the browser extension (nil: page
    /// commands can't run, as in the unit-test host unless a test gives one).
    /// inspect_page reaches pages through it too.
    let pageCodeRunner: KitPageCodeRunner?
    /// Where elfhub's own extension is, told only to a built-in kit as shipped.
    private let elfhubExtensionFolderPath: @MainActor () -> String
    private let recordAuditEntry: @MainActor (ComputerUseAuditEntry) -> Void
    private let currentDate: () -> Date
    /// Told when a screen or page command is about to run.
    private let onScreenOrPageCommandStarting: @MainActor () -> Void
    /// The user's app levels: a page command that changes its page needs
    /// its browser at Full (tests give a throwaway store).
    private let appAccessLevelStore: AppAccessLevelStore
    /// Where each run's own working folder is made (tests give a throwaway one).
    private let scratchDirectory: URL

    /// The PATH a script gets: the system's own tools only.
    static let scriptSearchPath = "/usr/bin:/bin:/usr/sbin:/sbin"

    init(
        library: KitLibrary,
        sessionRegistry: KitActSessionRegistering?,
        isActionModeEnabled: @escaping () -> Bool,
        hasAccessibilityPermission: @escaping () -> Bool,
        scriptLauncher: KitScriptLaunching = ProcessKitScriptLauncher(),
        scratchDirectory: URL = FileManager.default.temporaryDirectory,
        pageCodeRunner: KitPageCodeRunner? = nil,
        elfhubExtensionFolderPath: @escaping @MainActor () -> String = { BrowserExtensionSetup().extensionFolder.path },
        recordAuditEntry: @escaping @MainActor (ComputerUseAuditEntry) -> Void = { ComputerUseAuditLog.shared.record($0) },
        currentDate: @escaping () -> Date = Date.init,
        onScreenOrPageCommandStarting: @escaping @MainActor () -> Void = {},
        appAccessLevelStore: AppAccessLevelStore = .shared
    ) {
        self.appAccessLevelStore = appAccessLevelStore
        self.onScreenOrPageCommandStarting = onScreenOrPageCommandStarting
        self.library = library
        self.sessionRegistry = sessionRegistry
        self.isActionModeEnabled = isActionModeEnabled
        self.hasAccessibilityPermission = hasAccessibilityPermission
        self.scriptLauncher = scriptLauncher
        self.scratchDirectory = scratchDirectory
        self.pageCodeRunner = pageCodeRunner
        self.elfhubExtensionFolderPath = elfhubExtensionFolderPath
        self.recordAuditEntry = recordAuditEntry
        self.currentDate = currentDate
    }

    func run(
        _ commandReference: KitCommandReference,
        inputs: [String: String],
        startedBy runStarter: KitRunStarter,
        stopSignal: KitRunStopSignal = KitRunStopSignal(),
        loadsWholePageFirst: Bool = false,
        showsPageInFront: Bool = false,
        highImpactApproval: KitHighImpactRunApproval? = nil,
        onProgress: @escaping (String) -> Void = { _ in }
    ) async -> KitCommandResult {
        let readCommand = library.command(commandReference)
        // Every caller passes here (the `kit` tool, chains, the saver's trial
        // runs, repairs, the user's own buttons), so none can start a
        // command around action mode or Accessibility.
        if let readCommand,
           let reasonItMayNotStart = Self.reasonARunMayNotStart(
               commandKind: readCommand.command.kind,
               commandReference: commandReference,
               startedBy: runStarter,
               isActionModeEnabled: isActionModeEnabled(),
               hasAccessibilityPermission: hasAccessibilityPermission()
           ) {
            return KitCommandResult(outcome: .failed, summary: reasonItMayNotStart, wasRefusedBeforeStarting: true)
        }
        // A screen or page command can edit the field a Dictate take typed into.
        if let readCommand, readCommand.command.kind == .screen || readCommand.command.kind == .page {
            onScreenOrPageCommandStarting()
        }
        let result = await runCommand(
            readCommand: readCommand,
            commandReference, inputs: inputs, loadsWholePageFirst: loadsWholePageFirst, showsPageInFront: showsPageInFront,
            highImpactApproval: highImpactApproval, stopSignal: stopSignal, onProgress: onProgress
        )
        // Nothing started, so nothing is counted or logged.
        if result.wasRefusedBeforeStarting { return result }
        library.recordRun(of: commandReference, succeeded: result.outcome == .done, at: currentDate())
        // A run the user allowed on its card has the card's one entry (ElfEffectApprovalGate), never a second.
        if highImpactApproval == nil {
            recordAuditEntry(Self.auditEntry(for: commandReference, result: result, startedBy: runStarter, date: currentDate()))
        }
        return result
    }

    /// `readCommand` is the command as `run` read it, so the kit is read once.
    private func runCommand(
        readCommand: (kit: Kit, command: KitCommand)?,
        _ commandReference: KitCommandReference,
        inputs: [String: String],
        loadsWholePageFirst: Bool,
        showsPageInFront: Bool,
        highImpactApproval: KitHighImpactRunApproval?,
        stopSignal: KitRunStopSignal,
        onProgress: @escaping (String) -> Void
    ) async -> KitCommandResult {
        guard let (kit, command) = readCommand else {
            return Self.refusedBeforeStarting("there's no command \(commandReference).")
        }
        guard command.kind.runsScript || command.kind == .page else {
            return Self.refusedBeforeStarting("\(commandReference) has no script to run (its kind is \(command.kind.rawValue)).")
        }
        // The one place a script starts, so no path around the check.
        let kitTrust = library.trust(forKitSlug: commandReference.kitSlug)
        if let reasonItCantRun = Self.reasonItCantRun(trust: kitTrust, kitSlug: commandReference.kitSlug) {
            return Self.refusedBeforeStarting(reasonItCantRun)
        }
        let missingInputNames = Self.missingInputNames(of: command, given: inputs)
        guard missingInputNames.isEmpty else {
            return Self.refusedBeforeStarting("\(commandReference) needs \(missingInputNames.joined(separator: ", ")).")
        }
        // A command that publishes, messages, purchases, deletes or changes an account runs only with the user's yes
        // on its card for this run: these inputs, the kit's files as the card showed them. Every caller passes here
        // (chains, the saver's trial runs, repairs, the user's own buttons), so none runs one around the card.
        let highImpactEffects = KitEffectInference.effects(of: command, in: kit, library: library).highImpact
        if !highImpactEffects.isEmpty {
            let kitFingerprintNow = try? library.contents(ofKitSlug: commandReference.kitSlug).fingerprint
            if let reasonItMayNotRun = Self.reasonAHighImpactRunMayNotStart(
                commandReference, kitName: kit.name, highImpactEffects: highImpactEffects,
                inputs: inputs, kitFingerprintNow: kitFingerprintNow, approval: highImpactApproval
            ) {
                return Self.refusedBeforeStarting(reasonItMayNotRun)
            }
        }
        if command.kind == .page {
            guard let pageCode = library.readScript(of: commandReference),
                  !pageCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return Self.refusedBeforeStarting("\(commandReference) has no \(KitCommand.pageScriptFileName).")
            }
            guard let pageCodeRunner else {
                return Self.refusedBeforeStarting("page commands can't run here.")
            }
            if stopSignal.isStopRequested {
                return KitCommandResult(outcome: .stopped, summary: "stopped.")
            }
            // Code that presses or changes its page needs its browser at
            // Full; code that only reads runs at any level.
            if KitPageCodeRules.pageCodeMayChangeThePage(pageCode), let browser = pageCodeRunner.browserItWouldUse() {
                let browserLevel = appAccessLevelStore.level(forBundleIdentifier: browser.bundleIdentifier)
                if browserLevel != .full {
                    return Self.refusedBeforeStarting(AppAccessLevelPolicy.refusalText(applicationName: browser.name, level: browserLevel))
                }
            }
            var pageResult = await pageCodeRunner.run(
                code: pageCode,
                of: command,
                in: kit,
                reference: commandReference,
                inputs: inputs,
                loadsWholePageFirst: loadsWholePageFirst,
                placement: library.pagePlacement(of: commandReference),
                showsPageInFront: showsPageInFront,
                stopSignal: stopSignal,
                onProgress: onProgress
            )
            if let pagePlacementLesson = pageResult.pagePlacementLesson {
                library.recordPagePlacementLesson(pagePlacementLesson, of: commandReference)
            }
            // Code that passed save_command's two-run completeness check isn't warned by the page's length; a list
            // load that didn't finish is still said. Another version of the code has another hash.
            if pageResult.listLoadingProblem == nil,
               let completeListCodeSHA256 = library.runStats(forKitSlug: commandReference.kitSlug)[commandReference.commandSlug]?.completeListCodeSHA256,
               completeListCodeSHA256 == KitCommandAuthorship.codeSHA256(pageCode) {
                pageResult.mayBeIncomplete = false
            }
            return pageResult
        }
        guard let commandFolderURL = try? library.commandFolderURL(for: commandReference) else {
            return Self.refusedBeforeStarting("there's no command \(commandReference).")
        }
        let scriptURL = commandFolderURL.appendingPathComponent(KitCommand.scriptFileName)
        guard FileManager.default.fileExists(atPath: scriptURL.path) else {
            return Self.refusedBeforeStarting("\(commandReference) has no \(KitCommand.scriptFileName).")
        }
        if stopSignal.isStopRequested {
            return KitCommandResult(outcome: .stopped, summary: "stopped.")
        }

        // The script runs in a folder of its own, not in its kit: whatever it writes
        // there would change the kit's files and void the kit's check. Removed when
        // the run ends, however it ends (this scope's exit covers every return).
        let runFolderURL = scratchDirectory.appendingPathComponent("elfhub-kit-run-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: runFolderURL, withIntermediateDirectories: true)
        } catch {
            return Self.refusedBeforeStarting("elfhub couldn't make a folder for the run.")
        }
        defer { try? FileManager.default.removeItem(at: runFolderURL) }

        let deadline = currentDate().addingTimeInterval(TimeInterval(command.timeoutInSeconds))
        // Only a screen command gets `elfhub act` and a run token: a terminal script
        // holding them could act on the screen with action mode off.
        let sessionTicket = command.kind == .screen
            ? sessionRegistry?.beginSession(
                for: commandReference,
                deadline: deadline,
                stopSignal: stopSignal,
                onProgress: onProgress,
                kitMayLeaveTheSession: Self.kitMayLeaveTheSession(trust: kitTrust)
            )
            : nil
        if command.kind == .screen, sessionTicket == nil {
            return Self.refusedBeforeStarting("elfhub's screen steps aren't available right now.")
        }

        let scriptExit = await scriptLauncher.run(
            scriptURL: scriptURL,
            workingDirectoryURL: runFolderURL,
            environment: Self.environment(
                for: command, inputs: inputs, sessionTicket: sessionTicket,
                // Only elfhub's own kit as shipped is told where the extension is, so no
                // other script can type that folder (or any folder it chose) into a picker.
                elfhubExtensionFolderPath: kitTrust == .elfhubsOwn ? elfhubExtensionFolderPath() : nil,
                commandFolderPath: commandFolderURL.path
            ),
            timeoutInSeconds: command.timeoutInSeconds,
            stopSignal: stopSignal
        )
        let endedSession = sessionTicket.flatMap { sessionRegistry?.endSession(token: $0.token) }
        // However it ended, so a repair knows whether the job done by hand
        // began where the script began or only where it stopped.
        let actingStepsPerformed = endedSession?.performedActingStepCount ?? 0

        if scriptExit.wasStopped || stopSignal.isStopRequested {
            return KitCommandResult(
                outcome: .stopped, summary: "stopped.", standardOutput: scriptExit.standardOutput, outputWasCut: scriptExit.standardOutputWasCut,
                actingStepsPerformed: actingStepsPerformed
            )
        }
        if scriptExit.didTimeOut {
            return Self.failed(
                "\(commandReference) took longer than \(command.timeoutInSeconds) s.",
                standardOutput: scriptExit.standardOutput, outputWasCut: scriptExit.standardOutputWasCut, actingStepsPerformed: actingStepsPerformed
            )
        }
        guard scriptExit.exitStatus == 0 else {
            let failureReason = endedSession?.lastStepFailure
                ?? Self.lastLine(of: scriptExit.standardError).map(Self.withoutActPrefix)
                ?? "it ended with status \(scriptExit.exitStatus)."
            return Self.failed(
                failureReason,
                standardOutput: scriptExit.standardOutput, outputWasCut: scriptExit.standardOutputWasCut, actingStepsPerformed: actingStepsPerformed
            )
        }
        let doneSummary = Self.lastLine(of: scriptExit.standardOutput) ?? "Done."
        return KitCommandResult(
            outcome: .done,
            summary: String(doneSummary.prefix(KitCommandResult.maximumSummaryCharacters)),
            standardOutput: scriptExit.standardOutput,
            outputWasCut: scriptExit.standardOutputWasCut,
            actingStepsPerformed: actingStepsPerformed
        )
    }

    /// Counts and logs a run that wasn't a script (an agent's brief done by
    /// the screen agent, a chain), as a script's run is. A run the user
    /// allowed on its card isn't logged again (`recordsActionLogEntry`).
    func recordRunWithoutScript(
        of commandReference: KitCommandReference,
        result: KitCommandResult,
        startedBy runStarter: KitRunStarter,
        recordsActionLogEntry: Bool = true
    ) {
        library.recordRun(of: commandReference, succeeded: result.outcome == .done, at: currentDate())
        if recordsActionLogEntry {
            recordAuditEntry(Self.auditEntry(for: commandReference, result: result, startedBy: runStarter, date: currentDate()))
        }
    }

    /// Why a high-impact command may not run now, or nil when the user's yes
    /// covers exactly this run: no yes (it's asked on the card first, by the
    /// kit tool), other inputs than the card showed, or the kit's files
    /// changed since (a changed or unreadable fingerprint).
    static func reasonAHighImpactRunMayNotStart(
        _ commandReference: KitCommandReference,
        kitName: String,
        highImpactEffects: [KitEffect],
        inputs: [String: String],
        kitFingerprintNow: String?,
        approval: KitHighImpactRunApproval?
    ) -> String? {
        guard let approval else {
            // Read by whoever called the runner (the kit tool never gets here without the card's yes; a save's trial
            // run or a repair might): true for each of them, and never an invitation to try again.
            return "\(commandReference) \(KitEffectInference.plainWordsList(highImpactEffects)), so it runs only after the user allows it on its card, "
                + "every run. It wasn't run, and trying again the same way won't run it."
        }
        guard approval.commandReference == commandReference else {
            return "\(commandReference) wasn't run: the user's yes on the card was for \(approval.commandReference)."
        }
        guard approval.inputs == inputs else {
            return "\(commandReference) wasn't run: its inputs aren't the ones the user allowed on the card."
        }
        guard let kitFingerprintNow, kitFingerprintNow == approval.kitFingerprint else {
            return "the \(kitName) kit's files changed since the card showed it, so \(commandReference) wasn't run."
        }
        return nil
    }

    // MARK: Pure helpers

    /// Why a run of a command of this kind may not start, or nil when it may.
    /// A command that acts on the screen needs action mode when an Elf
    /// started it (the user's own button is their say-so), and one that
    /// drives apps needs Accessibility whoever started it. The `kit` tool
    /// asks this too, so an Elf reads the same sentence from either.
    static func reasonARunMayNotStart(
        commandKind: KitCommandKind,
        commandReference: KitCommandReference,
        startedBy runStarter: KitRunStarter,
        isActionModeEnabled: Bool,
        hasAccessibilityPermission: Bool
    ) -> String? {
        guard commandKind.actsOnScreen else { return nil }
        if case .elf = runStarter, !isActionModeEnabled {
            return "\(commandReference) acts on the screen and action mode is off: tell the user, who can turn it on."
        }
        guard commandKind.needsAccessibility, !hasAccessibilityPermission else { return nil }
        switch runStarter {
        case .elf:
            return "\(commandReference) acts on the screen and elfhub doesn't have Accessibility: tell the user."
        case .userPress:
            // The user reads this one, as the first step would have said it.
            return String(
                localized: "elfhub needs Accessibility (System Settings › Privacy & Security › Accessibility).",
                comment: "Kits: why the user's own button can't run a screen command."
            )
        }
    }

    /// The most of a check's reason put in front of a model, so a refusal's 600-character cut can't drop the fence's closing tag.
    static let maximumCheckReasonCharacters = 300

    /// A failed check's reason as a model reads it: the reviewing model's own words, about files their author
    /// can steer, so they're fenced as content.
    static func fencedCheckReason(_ checkReason: String) -> String {
        UntrustedContentFence.fenced(String(checkReason.prefix(maximumCheckReasonCharacters)), describedAs: "what the check said")
    }

    /// Only elfhub's own kits as shipped and official kits as added may log
    /// out, lock the screen, shut down or restart.
    static func kitMayLeaveTheSession(trust: KitTrust) -> Bool {
        switch trust {
        case .elfhubsOwn, .fromOfficialRegistry: return true
        case .passedCheck, .failedCheck, .needsCheck: return false
        }
    }

    /// Why a kit's commands can't run (never checked, or didn't pass), or
    /// nil when they can.
    static func reasonItCantRun(trust: KitTrust, kitSlug: String) -> String? {
        switch trust {
        case .elfhubsOwn, .fromOfficialRegistry, .passedCheck:
            return nil
        case .needsCheck:
            return "the \(kitSlug) kit hasn't been checked since it was added or changed, so its commands can't run yet."
        case let .failedCheck(auditRecord):
            return "the \(kitSlug) kit didn't pass its check, so its commands can't run. What the check said: "
                + Self.fencedCheckReason(auditRecord.reason)
        }
    }

    static func missingInputNames(of command: KitCommand, given inputs: [String: String]) -> [String] {
        command.inputs
            .filter { !$0.isOptional }
            .filter { (inputs[$0.name]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty }
            .map(\.name)
    }

    static func environment(
        for command: KitCommand,
        inputs: [String: String],
        sessionTicket: KitActSessionTicket?,
        elfhubExtensionFolderPath: String?,
        commandFolderPath: String
    ) -> [String: String] {
        var environment: [String: String] = [
            "PATH": scriptSearchPath,
            "HOME": NSHomeDirectory(),
            "LANG": "en_US.UTF-8",
            "TMPDIR": NSTemporaryDirectory(),
            // The script runs in a scratch folder; this is where its own files are (under elfhub's name and Kit Spec's).
            "ELFHUB_COMMAND_FOLDER": commandFolderPath,
            "KIT_COMMAND_FOLDER": commandFolderPath,
        ]
        if let sessionTicket {
            environment["ELFHUB_ACT"] = sessionTicket.actCommandPath
            environment["KIT_ACT"] = sessionTicket.actCommandPath
            environment[KitActCommandLine.tokenEnvironmentVariable] = sessionTicket.token
            environment[KitActCommandLine.socketEnvironmentVariable] = sessionTicket.socketPath
        }
        if let elfhubExtensionFolderPath {
            environment["ELFHUB_EXTENSION_FOLDER"] = elfhubExtensionFolderPath
        }
        for commandInput in command.inputs {
            if let inputValue = inputs[commandInput.name] {
                environment[commandInput.environmentVariableName] = inputValue
                environment[commandInput.kitSpecEnvironmentVariableName] = inputValue
                // The same value ready for a web address, so a script that opens one needs no encoding code of its own.
                environment[commandInput.percentEncodedEnvironmentVariableName] = KitCommandInput.percentEncodedForAWebAddress(inputValue)
            }
        }
        return environment
    }

    static func lastLine(of text: String) -> String? {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty }
    }

    private static func withoutActPrefix(_ line: String) -> String {
        line.hasPrefix("elfhub act: ") ? String(line.dropFirst("elfhub act: ".count)) : line
    }

    /// A refusal that comes before any script or page code starts: the reason is elfhub's own words.
    private static func refusedBeforeStarting(_ reason: String) -> KitCommandResult {
        KitCommandResult(
            outcome: .failed,
            summary: String(reason.prefix(KitCommandResult.maximumSummaryCharacters)),
            wasRefusedBeforeStarting: true
        )
    }

    private static func failed(_ reason: String, standardOutput: String = "", outputWasCut: Bool = false, actingStepsPerformed: Int = 0) -> KitCommandResult {
        KitCommandResult(
            outcome: .failed,
            summary: String(reason.prefix(KitCommandResult.maximumSummaryCharacters)),
            standardOutput: standardOutput,
            outputWasCut: outputWasCut,
            actingStepsPerformed: actingStepsPerformed
        )
    }

    static func auditEntry(
        for commandReference: KitCommandReference,
        result: KitCommandResult,
        startedBy runStarter: KitRunStarter,
        date: Date
    ) -> ComputerUseAuditEntry {
        let auditOutcome: ComputerUseAuditOutcome
        switch result.outcome {
        case .done: auditOutcome = .performed
        case .failed: auditOutcome = .notPerformed
        case .stopped: auditOutcome = .stoppedByUser
        }
        return ComputerUseAuditEntry(
            date: date,
            actionKind: "kitCommand",
            actionSummary: "ran the kit command \(commandReference)",
            targetRole: nil,
            targetTitle: nil,
            targetApplicationBundleIdentifier: nil,
            webPageHost: nil,
            frontmostApplicationBundleIdentifier: nil,
            consentDecision: runStarter.consentDecisionText,
            approvalProvenance: nil,
            outcome: auditOutcome
        )
    }
}
