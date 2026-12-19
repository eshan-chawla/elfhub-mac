//
//  ConnectorLocalCommand.swift
//  elfhub
//
//  A connector that is a command on this Mac (Reach R7): the user types the
//  command and its arguments (and, if it needs them, environment variables,
//  a secret one's value kept only in the Keychain). Before it is saved,
//  Settings shows it exactly as it will run: the executable's full path,
//  each argument in single quotes, the PATH it gets and the empty folder it
//  runs in. It runs as the user (no sandbox is possible), so the add card
//  says "It runs on your Mac with your access".
//
//  Its environment is built from nothing: PATH (standard folders plus the
//  user's login shell PATH, read once when the command is added and shown),
//  HOME, LANG, TMPDIR and the user's own variables — never
//  elfhub's own environment, so none of the app's keys or ELFHUB_* settings
//  reach it.
//

import CryptoKit
import Foundation

/// The command as it is kept in Connectors.json (secret values aside).
nonisolated struct ConnectorLocalCommand: Codable, Equatable, Sendable {
    /// The executable's absolute path, found when the user added it.
    var executablePath: String
    var arguments: [String]
    /// PATH for the command, read once when it was added and shown to the user.
    var searchPath: String
    var environmentVariables: [ConnectorLocalEnvironmentVariable]
    /// A script's interpreter as found at Add (its `#!` line; through /usr/bin/env, the program found in the PATH),
    /// shown on the card. It is in the launch fingerprint and read again from the script on load and before every
    /// start, so what is shown is what runs; when it runs, /usr/bin/env still finds it through the PATH.
    var interpreterText: String?

    /// The command line exactly as it runs: the executable's path and each argument in single quotes.
    var displayText: String {
        ConnectorCommandLine.displayText(executablePath: executablePath, arguments: arguments)
    }

    /// SHA-256 (hex) of everything that decides what runs: the executable's path, each argument, the PATH, each
    /// variable's name, kind and plain value, and the script's interpreter shown. Kept in the Keychain at Add, so a
    /// Connectors.json edited outside elfhub (even one that keeps its display text consistent), or a script whose
    /// interpreter changed, is caught on load and before every start.
    var launchFingerprint: String {
        fingerprint(coversTheInterpreter: true)
    }

    /// The fingerprint as elfhub kept it before it covered the interpreter (only to recognise a command saved then,
    /// which is asked to be reviewed and saved again once).
    var launchFingerprintWithoutInterpreter: String {
        fingerprint(coversTheInterpreter: false)
    }

    private func fingerprint(coversTheInterpreter: Bool) -> String {
        var fingerprintedData = Data()
        func appendField(_ text: String) {
            fingerprintedData.append(contentsOf: text.utf8)
            fingerprintedData.append(0)
        }
        appendField(executablePath)
        appendField(String(arguments.count))
        arguments.forEach(appendField)
        appendField(searchPath)
        appendField(String(environmentVariables.count))
        for variable in environmentVariables {
            appendField(variable.name)
            appendField(variable.isSecret ? "secret" : "plain")
            appendField(variable.value ?? "")
        }
        if coversTheInterpreter { appendField(interpreterText ?? "") }
        return SHA256.hash(data: fingerprintedData).map { String(format: "%02x", $0) }.joined()
    }

    /// Why one of its variables can't be set, or nil: names are checked again on load (a hand-edited file could
    /// name PATH or hold an "=").
    var variableNameProblem: String? {
        for variable in environmentVariables {
            guard ConnectorLocalEnvironment.isVariableName(variable.name),
                  !ConnectorLocalEnvironment.namesTheUserCantSet.contains(variable.name) else {
                return "its variable “\(ElfEffectPayloadText.visibleOnOneLine(variable.name))” can't be set"
            }
        }
        return nil
    }

    /// The same command with its interpreter read again from the script now (what would run if it started now).
    var withInterpreterReadNow: ConnectorLocalCommand {
        var commandAsItIsNow = self
        commandAsItIsNow.interpreterText = ConnectorScriptInterpreter.interpreterText(ofExecutableAt: executablePath, searchPath: searchPath)
        return commandAsItIsNow
    }

    /// The add card's note when it downloads an unpinned package each time it starts.
    var unpinnedDownloadWarning: String? {
        ConnectorRunTimeDownload.unpinnedWarning(executablePath: executablePath, arguments: arguments)
    }

    var fetchesCodeAtRunTime: Bool {
        ConnectorRunTimeDownload.fetchesCodeAtRunTime(executablePath: executablePath, arguments: arguments)
    }

    /// The variables as the add card and the server's row show them: a secret one's value is never shown.
    var environmentDisplayLines: [String] {
        environmentVariables.map { variable in
            variable.isSecret
                ? String(localized: "\(variable.name)=•••••• (in your Keychain)", comment: "Connector command summary: a secret variable.")
                : "\(variable.name)=" + ElfEffectPayloadText.visibleOnOneLine(variable.value ?? "")
        }
    }
}

nonisolated struct ConnectorLocalEnvironmentVariable: Codable, Equatable, Sendable {
    var name: String
    /// Nil for a secret: its value lives only in the Keychain.
    var value: String?
    var isSecret: Bool
}

/// One variable as the user typed it on the add form.
nonisolated struct ConnectorLocalEnvironmentVariableDraft: Equatable, Sendable, Identifiable {
    var id = UUID()
    var name: String
    var value: String
    var isSecret: Bool
}

// MARK: - The command line

nonisolated enum ConnectorCommandLine {
    /// Splits what the user typed into words the way a shell would, without running one: spaces separate words,
    /// 'single quotes' keep everything, "double quotes" keep everything but \" and \\, a backslash outside quotes
    /// keeps the next character. A word that starts with ~ or ~/ outside quotes starts at the home folder. No
    /// variables, globs, pipes or anything else a shell would do: what is shown is what runs.
    static func words(in commandText: String, homeDirectoryPath: String = NSHomeDirectory()) -> Result<[String], ElfToolFailure> {
        var words: [String] = []
        var currentWord = ""
        var isInWord = false
        var currentWordStartsUnquotedTilde = false
        let characters = Array(commandText)
        var characterIndex = 0
        enum QuoteState { case none, single, double }
        var quoteState = QuoteState.none

        func finishWord() {
            guard isInWord else { return }
            if currentWordStartsUnquotedTilde {
                if currentWord == "~" {
                    currentWord = homeDirectoryPath
                } else if currentWord.hasPrefix("~/") {
                    currentWord = homeDirectoryPath + String(currentWord.dropFirst())
                }
            }
            words.append(currentWord)
            currentWord = ""
            isInWord = false
            currentWordStartsUnquotedTilde = false
        }

        while characterIndex < characters.count {
            let character = characters[characterIndex]
            switch quoteState {
            case .single:
                if character == "'" { quoteState = .none } else { currentWord.append(character) }
            case .double:
                if character == "\"" {
                    quoteState = .none
                } else if character == "\\", characterIndex + 1 < characters.count, ["\"", "\\"].contains(characters[characterIndex + 1]) {
                    characterIndex += 1
                    currentWord.append(characters[characterIndex])
                } else {
                    currentWord.append(character)
                }
            case .none:
                if character == " " || character == "\t" {
                    finishWord()
                } else if character == "'" {
                    isInWord = true
                    quoteState = .single
                } else if character == "\"" {
                    isInWord = true
                    quoteState = .double
                } else if character == "\\" {
                    isInWord = true
                    if characterIndex + 1 < characters.count {
                        characterIndex += 1
                        currentWord.append(characters[characterIndex])
                    }
                } else {
                    if !isInWord && character == "~" { currentWordStartsUnquotedTilde = true }
                    isInWord = true
                    currentWord.append(character)
                }
            }
            characterIndex += 1
        }
        guard quoteState == .none else {
            return .failure(ElfToolFailure(String(
                localized: "a quote isn't closed.",
                comment: "Connector add form: why the command can't run."
            )))
        }
        finishWord()
        guard !words.isEmpty else {
            return .failure(ElfToolFailure(String(localized: "type the command to run.", comment: "Connector add form: why the command can't run.")))
        }
        if let wordWithControlCharacter = words.first(where: { $0.unicodeScalars.contains { isControlCharacter($0) } }) {
            let shownWord = ElfEffectPayloadText.visibleOnOneLine(wordWithControlCharacter)
            return .failure(ElfToolFailure(String(
                localized: "“\(shownWord)” holds a control character, such as a line break.",
                comment: "Connector add form: why the command can't run."
            )))
        }
        return .success(words)
    }

    static func isControlCharacter(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || scalar.value == 0x7F || (0x80...0x9F).contains(scalar.value)
    }

    /// A word in single quotes, a single quote inside written as '\''.
    static func quoted(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// The executable's path (quoted only when it needs it) and every argument in single quotes, hidden characters shown.
    static func displayText(executablePath: String, arguments: [String]) -> String {
        let plainPathCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-+@")
        let shownPath = executablePath.unicodeScalars.allSatisfy { plainPathCharacters.contains($0) } ? executablePath : quoted(executablePath)
        let shownWords = [shownPath] + arguments.map(quoted)
        return ElfEffectPayloadText.visibleOnOneLine(shownWords.joined(separator: " "))
    }

    /// The executable the first word names: an absolute path as it is, a bare name found in `searchPath`'s folders
    /// (the first that holds an executable file of that name). Nil when there isn't one.
    static func resolvedExecutablePath(of commandWord: String, searchPath: String, fileManager: FileManager = .default) -> String? {
        func isExecutableFile(_ path: String) -> Bool {
            var isDirectory: ObjCBool = false
            return fileManager.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
                && fileManager.isExecutableFile(atPath: path)
        }
        if commandWord.contains("/") {
            guard commandWord.hasPrefix("/") else { return nil }
            return isExecutableFile(commandWord) ? (commandWord as NSString).standardizingPath : nil
        }
        for searchFolder in searchPath.split(separator: ":").map(String.init) where searchFolder.hasPrefix("/") {
            let candidatePath = (searchFolder as NSString).appendingPathComponent(commandWord)
            if isExecutableFile(candidatePath) { return candidatePath }
        }
        return nil
    }
}

// MARK: - Code fetched when it starts

/// Package runners (npx, bunx, pnpm dlx, uvx, uv tool run, pipx run, deno run with a remote module) download the
/// package each time they start; unless it is pinned to an exact version, the code that runs can change after Add.
nonisolated enum ConnectorRunTimeDownload {
    private enum PackageEcosystem { case node, python, deno }

    /// The runner, the arguments after its own subcommand, and which ecosystem's version rule applies; nil for
    /// anything that isn't a package runner.
    private static func runnerArguments(executablePath: String, arguments: [String]) -> (PackageEcosystem, [String])? {
        let runnerName = (executablePath as NSString).lastPathComponent
        switch runnerName {
        case "npx", "bunx":
            return (.node, arguments)
        case "pnpm" where arguments.first == "dlx":
            return (.node, Array(arguments.dropFirst()))
        case "uvx":
            return (.python, arguments)
        case "uv" where arguments.count >= 2 && arguments[0] == "tool" && arguments[1] == "run":
            return (.python, Array(arguments.dropFirst(2)))
        case "pipx" where arguments.first == "run":
            return (.python, Array(arguments.dropFirst()))
        case "deno" where arguments.first == "run":
            return (.deno, Array(arguments.dropFirst()))
        default:
            return nil
        }
    }

    /// Options of these runners that take the next word as their value.
    private static let optionsTakingAValue: Set<String> = [
        "-p", "--package", "-c", "--call", "--node-options", "--from", "--with", "--with-requirements", "--python",
        "--index", "--index-url", "--extra-index-url", "--default-index", "-w", "--constraints", "--overrides", "--spec",
        "--pip-args", "--config", "--import-map", "--lock", "--cert", "--location", "--env-file",
    ]
    /// Options that name the package itself.
    private static let optionsNamingThePackage: Set<String> = ["-p", "--package", "--from", "--spec"]

    /// The package it downloads at each start (as the user typed it), or nil when the command isn't a package runner.
    static func downloadedPackage(executablePath: String, arguments: [String]) -> String? {
        guard let (ecosystem, runnerArguments) = runnerArguments(executablePath: executablePath, arguments: arguments) else { return nil }
        if ecosystem == .deno {
            return runnerArguments.first { argument in
                ["https://", "http://", "npm:", "jsr:"].contains { argument.lowercased().hasPrefix($0) }
            }
        }
        var argumentIndex = 0
        while argumentIndex < runnerArguments.count {
            let argument = runnerArguments[argumentIndex]
            if argument == "--" { return argumentIndex + 1 < runnerArguments.count ? runnerArguments[argumentIndex + 1] : nil }
            if argument.hasPrefix("-") {
                if let equalsIndex = argument.firstIndex(of: "="), optionsNamingThePackage.contains(String(argument[..<equalsIndex])) {
                    return String(argument[argument.index(after: equalsIndex)...])
                }
                if optionsTakingAValue.contains(argument) {
                    if optionsNamingThePackage.contains(argument), argumentIndex + 1 < runnerArguments.count {
                        return runnerArguments[argumentIndex + 1]
                    }
                    argumentIndex += 2
                    continue
                }
                argumentIndex += 1
                continue
            }
            return argument
        }
        return nil
    }

    /// Whether the command downloads code when it starts (pinned or not): its first start may take a while.
    static func fetchesCodeAtRunTime(executablePath: String, arguments: [String]) -> Bool {
        downloadedPackage(executablePath: executablePath, arguments: arguments) != nil
    }

    /// The add card's note for a package runner whose package isn't pinned to an exact version; nil otherwise.
    static func unpinnedWarning(executablePath: String, arguments: [String]) -> String? {
        guard let (ecosystem, _) = runnerArguments(executablePath: executablePath, arguments: arguments),
              let package = downloadedPackage(executablePath: executablePath, arguments: arguments),
              !isPinned(package, ecosystem: ecosystem) else { return nil }
        let shownPackage = ElfEffectPayloadText.visibleOnOneLine(package)
        return String(
            localized: "This downloads the newest version of \(shownPackage) each time it starts, so its code can change. Pin a version to keep it the same.",
            comment: "Connector add card: warning about an unpinned package; the argument is the package."
        )
    }

    private static let exactSemanticVersion = #"v?[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?"#

    private static func isPinned(_ package: String, ecosystem: PackageEcosystem) -> Bool {
        switch ecosystem {
        case .node:
            // name@1.2.3 or @scope/name@1.2.3 (a range, a tag such as latest, or no version isn't pinned).
            let nameAndVersion = package.hasPrefix("@") ? String(package.dropFirst()) : package
            guard let atIndex = nameAndVersion.lastIndex(of: "@") else { return false }
            let version = String(nameAndVersion[nameAndVersion.index(after: atIndex)...])
            return version.range(of: "^" + exactSemanticVersion + "$", options: .regularExpression) != nil
        case .python:
            // name==1.2 (any exact version without a wildcard) or uvx's name@1.2.
            let versionText: String
            if let equalsRange = package.range(of: "==") {
                versionText = String(package[equalsRange.upperBound...])
            } else if let atIndex = package.lastIndex(of: "@") {
                versionText = String(package[package.index(after: atIndex)...])
            } else {
                return false
            }
            return versionText.range(of: #"^[0-9][0-9A-Za-z.+!-]*$"#, options: .regularExpression) != nil
        case .deno:
            return package.range(of: "@" + exactSemanticVersion + "(/|$)", options: .regularExpression) != nil
        }
    }
}

// MARK: - A script's interpreter

nonisolated enum ConnectorScriptInterpreter {
    /// The `#!` line's interpreter: an absolute path as written, or through /usr/bin/env the program found in
    /// `searchPath` now (display only; it is found through the PATH again when it runs). Nil for a binary.
    static func interpreterText(ofExecutableAt executablePath: String, searchPath: String) -> String? {
        guard let fileHandle = FileHandle(forReadingAtPath: executablePath) else { return nil }
        defer { try? fileHandle.close() }
        let firstBytes = (try? fileHandle.read(upToCount: 512)) ?? Data()
        guard firstBytes.starts(with: Data("#!".utf8)) else { return nil }
        let firstLine = String(decoding: firstBytes.dropFirst(2).prefix { $0 != 0x0A }, as: UTF8.self)
        let lineWords = firstLine.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let interpreterPath = lineWords.first else { return nil }
        if (interpreterPath as NSString).lastPathComponent == "env" {
            guard let programName = lineWords.dropFirst().first(where: { !$0.hasPrefix("-") }) else { return interpreterPath }
            guard let foundProgramPath = ConnectorCommandLine.resolvedExecutablePath(of: programName, searchPath: searchPath) else {
                return ElfEffectPayloadText.visibleOnOneLine("\(programName) (through \(interpreterPath); not found in its PATH)")
            }
            return ElfEffectPayloadText.visibleOnOneLine("\(foundProgramPath) (through \(interpreterPath), found through its PATH when it runs)")
        }
        return ElfEffectPayloadText.visibleOnOneLine(interpreterPath)
    }
}

// MARK: - The environment

nonisolated enum ConnectorLocalEnvironment {
    /// Where commands usually live on a Mac, Homebrew's folders first.
    static let standardSearchFolders = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    /// Variables a user can't set: PATH is the one shown on the card.
    static let namesTheUserCantSet: Set<String> = ["PATH"]

    /// The user's login shell PATH (when it could be read) first, then the standard folders not already in it;
    /// only absolute folders, each once.
    static func searchPath(mergingLoginShellPath loginShellPath: String?) -> String {
        var folders: [String] = []
        let loginShellFolders = (loginShellPath ?? "").split(separator: ":").map(String.init)
        for folder in loginShellFolders + standardSearchFolders where folder.hasPrefix("/") && !folders.contains(folder) {
            if folder.unicodeScalars.contains(where: ConnectorCommandLine.isControlCharacter) { continue }
            folders.append(folder)
        }
        return folders.joined(separator: ":")
    }

    /// The whole environment the command gets: built from nothing, never from elfhub's own; only HOME and TMPDIR are
    /// read from `parentEnvironment` (elfhub's, or a test's stand-in).
    static func environment(
        searchPath: String, userVariables: [String: String], parentEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var environment: [String: String] = [
            "PATH": searchPath,
            "HOME": parentEnvironment["HOME"] ?? NSHomeDirectory(),
            "LANG": "en_US.UTF-8",
            "TMPDIR": parentEnvironment["TMPDIR"] ?? NSTemporaryDirectory(),
        ]
        for (name, value) in userVariables where !namesTheUserCantSet.contains(name) {
            environment[name] = value
        }
        return environment
    }

    static func isVariableName(_ name: String) -> Bool {
        name.range(of: "^[A-Za-z_][A-Za-z0-9_]{0,127}$", options: .regularExpression) != nil
    }
}

// MARK: - The user's login shell PATH

/// Reads the PATH the user's own shell gives commands (where npx or uvx usually live), once, when a command is added.
protocol ConnectorLoginShellPathReading: Sendable {
    func loginShellPath() async -> String?
}

/// Runs the user's login shell once (interactive, so its rc files run too) with nothing but `printf "$PATH"`, in a
/// clean environment, its input closed, for at most 5 seconds; the PATH is read between two markers so anything
/// else the rc files print is ignored.
nonisolated struct ConnectorUsersLoginShellPathReader: ConnectorLoginShellPathReading {
    static let timeLimitSeconds: Double = 5
    private static let startMarker = "__connector_path_start__"
    private static let endMarker = "__connector_path_end__"

    func loginShellPath() async -> String? {
        let shellPath = Self.usersShellPath()
        let launchedShell: ConnectorChildProcess
        do {
            launchedShell = try ConnectorChildProcess.launch(
                executablePath: shellPath,
                arguments: ["-l", "-i", "-c", "printf '\(Self.startMarker)%s\(Self.endMarker)' \"$PATH\""],
                environment: ConnectorLocalEnvironment.environment(
                    searchPath: ConnectorLocalEnvironment.standardSearchFolders.joined(separator: ":"), userVariables: ["SHELL": shellPath]
                ),
                workingDirectoryPath: NSHomeDirectory()
            )
        } catch {
            return nil
        }
        launchedShell.closeInput()
        // What its rc files print to standard error is read and dropped, so the shell never blocks on it.
        launchedShell.keepStandardErrorTail(in: ConnectorStandardErrorTail(maximumBytes: 1_024))
        let outputText = await launchedShell.readAllOutput(maximumBytes: 65_536, timeLimitSeconds: Self.timeLimitSeconds)
        await launchedShell.terminate(gracefulSeconds: 0, terminateSeconds: 1)
        guard let startRange = outputText.range(of: Self.startMarker),
              let endRange = outputText.range(of: Self.endMarker, range: startRange.upperBound..<outputText.endIndex) else { return nil }
        let pathText = String(outputText[startRange.upperBound..<endRange.lowerBound])
        return pathText.isEmpty ? nil : pathText
    }

    /// The shell in the user's account record (not $SHELL, which is elfhub's own environment), else zsh.
    static func usersShellPath() -> String {
        if let passwordEntry = getpwuid(getuid()), let shellPointer = passwordEntry.pointee.pw_shell {
            let shellPath = String(cString: shellPointer)
            if shellPath.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: shellPath) { return shellPath }
        }
        return "/bin/zsh"
    }
}

/// The unit-test host's reader: never runs the user's shell.
nonisolated struct ConnectorFixedLoginShellPathReader: ConnectorLoginShellPathReading {
    let fixedPath: String?

    func loginShellPath() async -> String? { fixedPath }
}

// MARK: - A command before it is added

/// A command the add form checked: what the add card shows, exactly as it will run.
nonisolated struct ConnectorLocalCommandDraft: Equatable, Sendable {
    let serverIdentifier: UUID
    let command: ConnectorLocalCommand
    /// Secret variables' values, kept in memory until the user presses Add (then only in the Keychain).
    let secretValuesByName: [String: String]
    let workingFolderURL: URL

    /// Checks what the user typed and finds the executable: a command that can't run is refused here, before the
    /// card, with why.
    static func make(
        serverIdentifier: UUID,
        commandText: String,
        searchPath: String,
        environmentVariables: [ConnectorLocalEnvironmentVariableDraft],
        workingFoldersRootURL: URL
    ) -> Result<ConnectorLocalCommandDraft, ElfToolFailure> {
        let words: [String]
        switch ConnectorCommandLine.words(in: commandText) {
        case let .success(parsedWords): words = parsedWords
        case let .failure(problem): return .failure(problem)
        }
        guard let executablePath = ConnectorCommandLine.resolvedExecutablePath(of: words[0], searchPath: searchPath) else {
            let shownCommandName = ElfEffectPayloadText.visibleOnOneLine(words[0])
            return .failure(ElfToolFailure(String(
                localized: "there's no command called “\(shownCommandName)” in its PATH (give its full path if it lives elsewhere).",
                comment: "Connector add form: why the command can't run."
            )))
        }
        var keptVariables: [ConnectorLocalEnvironmentVariable] = []
        var secretValuesByName: [String: String] = [:]
        for variableDraft in environmentVariables {
            let name = variableDraft.name.trimmingCharacters(in: .whitespaces)
            if name.isEmpty && variableDraft.value.isEmpty { continue }
            guard ConnectorLocalEnvironment.isVariableName(name) else {
                let shownName = ElfEffectPayloadText.visibleOnOneLine(name)
                return .failure(ElfToolFailure(String(
                    localized: "“\(shownName)” isn't a variable name (letters, digits and _, not starting with a digit).",
                    comment: "Connector add form: why the command can't run."
                )))
            }
            guard !ConnectorLocalEnvironment.namesTheUserCantSet.contains(name) else {
                return .failure(ElfToolFailure(String(
                    localized: "PATH is set for you (it's shown below); leave it out.",
                    comment: "Connector add form: why the command can't run."
                )))
            }
            guard !keptVariables.contains(where: { $0.name == name }) else {
                return .failure(ElfToolFailure(String(
                    localized: "\(name) is there twice.",
                    comment: "Connector add form: why the command can't run."
                )))
            }
            guard !variableDraft.value.unicodeScalars.contains(where: { $0.value == 0 }) else {
                return .failure(ElfToolFailure(String(
                    localized: "\(name)'s value holds a NUL character.",
                    comment: "Connector add form: why the command can't run."
                )))
            }
            if variableDraft.isSecret {
                keptVariables.append(ConnectorLocalEnvironmentVariable(name: name, value: nil, isSecret: true))
                secretValuesByName[name] = variableDraft.value
            } else {
                keptVariables.append(ConnectorLocalEnvironmentVariable(name: name, value: variableDraft.value, isSecret: false))
            }
        }
        let command = ConnectorLocalCommand(
            executablePath: executablePath,
            arguments: Array(words.dropFirst()),
            searchPath: searchPath,
            environmentVariables: keptVariables,
            interpreterText: ConnectorScriptInterpreter.interpreterText(ofExecutableAt: executablePath, searchPath: searchPath)
        )
        return .success(ConnectorLocalCommandDraft(
            serverIdentifier: serverIdentifier,
            command: command,
            secretValuesByName: secretValuesByName,
            workingFolderURL: ConnectorLocalCommandDraft.workingFolderURL(root: workingFoldersRootURL, serverIdentifier: serverIdentifier)
        ))
    }

    /// Application Support/elfhub Connectors/<id>/: an empty folder of its own (never an Elf's folder, nor in elfhub's
    /// data folder).
    static func workingFolderURL(root: URL, serverIdentifier: UUID) -> URL {
        root.appendingPathComponent(serverIdentifier.uuidString, isDirectory: true)
    }
}
