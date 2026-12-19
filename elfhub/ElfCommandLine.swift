//
//  ElfCommandLine.swift
//  elfhub
//
//  How the command tool (A3, `run_command`) reads a command line before it
//  shows it on the approval card, without running a shell:
//   - `ElfCommandLine.read` splits plain words and quotes into the words it
//     runs as (no shell at all); anything a shell would read specially — a
//     pipe, ;, &, &&, ||, $ and $(), backticks, > or <, a glob, braces,
//     a subshell, ~, #, a backslash, a variable set in front (A=1 cmd) or
//     sudo — makes it a line for zsh, which always asks on the card and runs
//     under `/bin/zsh -f -c` only after the user's yes.
//   - `ElfCommandStaticFlags` reuses the kits' shell reading
//     (KitStaticChecks) and adds the tools that reach the keychain, other
//     apps, things that start on their own or the session (security,
//     osascript, launchctl, shutdown…), and the tools that run other
//     commands as they're told (sh, env, xargs…): such a line always asks
//     and is never covered by an allowed pattern.
//   - `CommandPattern` is one of an Elf's allowed patterns
//     (`CommandPatternAllowList`): an executable, fixed leading words and an
//     optional trailing `*` for any further plain words ("git status",
//     "npm test", "ls *"), matched on the words the line runs as — never on
//     its text — so "git status; rm -rf ~" never matches "git status".
//

import Foundation

nonisolated enum ElfCommandLine {
    /// What a command line is, read without a shell.
    enum Reading: Equatable, Sendable {
        /// Plain words and quotes only: it runs as exactly these words, with no shell.
        case plainWords([String])
        /// It needs a shell, for these reasons (each once, in the order found).
        case needsTheShell(reasons: [String])
    }

    /// The longest command line the tool takes.
    static let maximumCharacters = 4_000

    /// Characters a plain word may hold outside quotes, besides letters and digits.
    private static let plainWordSymbols: Set<Character> = ["-", "_", ".", "/", ":", "=", ",", "+", "@", "%"]

    /// Words that ask for administrator rights when they start the line.
    static let administratorWords: Set<String> = ["sudo", "doas", "su"]

    static func read(_ commandLine: String) -> Result<Reading, ElfToolFailure> {
        guard !commandLine.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .failure(ElfToolFailure("give the command line to run."))
        }
        guard commandLine.count <= maximumCharacters else {
            return .failure(ElfToolFailure("the command line is too long (at most \(maximumCharacters) characters)."))
        }
        // A line break or tab would run a second line in zsh, and reads differently on the card: one line, with spaces.
        if commandLine.unicodeScalars.contains(where: ConnectorCommandLine.isControlCharacter) {
            return .failure(ElfToolFailure("write the command on one line, with spaces and no control characters (no line breaks or tabs)."))
        }

        var words: [String] = []
        var currentWord = ""
        var isInWord = false
        var shellReasons: [String] = []
        func noteShellReason(_ reason: String) {
            if !shellReasons.contains(reason) { shellReasons.append(reason) }
        }
        func finishWord() {
            guard isInWord else { return }
            words.append(currentWord)
            currentWord = ""
            isInWord = false
        }

        enum QuoteState { case none, single, double }
        var quoteState = QuoteState.none
        let characters = Array(commandLine)
        var characterIndex = 0
        while characterIndex < characters.count {
            let character = characters[characterIndex]
            let nextCharacter: Character? = characterIndex + 1 < characters.count ? characters[characterIndex + 1] : nil
            switch quoteState {
            case .single:
                if character == "'" { quoteState = .none } else { currentWord.append(character) }
            case .double:
                if character == "\"" {
                    quoteState = .none
                } else {
                    // Inside double quotes a shell still reads $, backticks and backslashes.
                    switch character {
                    case "$": noteShellReason("$ (a variable or a command's output)")
                    case "`": noteShellReason("backticks (a command's output)")
                    case "\\": noteShellReason("a backslash")
                    default: break
                    }
                    currentWord.append(character)
                }
            case .none:
                if character == " " {
                    finishWord()
                } else if character == "'" {
                    isInWord = true
                    quoteState = .single
                } else if character == "\"" {
                    isInWord = true
                    quoteState = .double
                } else {
                    if !isPlainWordCharacter(character) {
                        noteShellReason(shellReason(for: character, nextCharacter: nextCharacter))
                    } else if character == "=" && !isInWord {
                        // zsh turns a word starting with = into a command's path.
                        noteShellReason("= at a word's start (zsh reads it as a command's path)")
                    }
                    isInWord = true
                    currentWord.append(character)
                }
            }
            characterIndex += 1
        }
        guard quoteState == .none else {
            return .failure(ElfToolFailure("a quote isn't closed."))
        }
        finishWord()
        guard let firstWord = words.first else {
            return .failure(ElfToolFailure("give the command line to run."))
        }
        // A variable set in front of the command (A=1 cmd): read from the line's raw first word, so a quoted = doesn't count.
        let rawFirstWord = commandLine.drop(while: { $0 == " " }).prefix(while: { $0 != " " })
        if rawFirstWord.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) != nil {
            noteShellReason("a variable set for the command (NAME=value)")
        }
        if administratorWords.contains(firstWord) {
            noteShellReason("administrator rights (\(firstWord))")
        }
        return .success(shellReasons.isEmpty ? .plainWords(words) : .needsTheShell(reasons: shellReasons))
    }

    static func isPlainWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || plainWordSymbols.contains(character)
    }

    /// Why a character outside quotes needs a shell, in plain words.
    private static func shellReason(for character: Character, nextCharacter: Character?) -> String {
        switch character {
        case "|": return nextCharacter == "|" ? "|| (or else)" : "a pipe (|)"
        case "&": return nextCharacter == "&" ? "&& (and then)" : "& (runs in the background)"
        case ";": return "; (one command after another)"
        case ">", "<": return "a redirection (> or <)"
        case "$": return "$ (a variable or a command's output)"
        case "`": return "backticks (a command's output)"
        case "*", "?", "[", "]": return "a glob (*, ? or [ ])"
        case "{", "}": return "braces ({ })"
        case "(", ")": return "parentheses (a subshell)"
        case "~": return "~ (the home folder, as the shell reads it)"
        case "#": return "# (a comment)"
        case "\\": return "a backslash"
        case "!": return "! (history or negation)"
        case "^": return "^ (a zsh pattern)"
        default:
            let codePoints = character.unicodeScalars.map { "U+" + String(format: "%04X", $0.value) }.joined(separator: " ")
            return "a character a shell may read specially (\(codePoints))"
        }
    }

    /// How a list of words reads on the card and in an allowed pattern: a
    /// word that holds anything but plain characters is in single quotes.
    static func displayText(ofWords words: [String]) -> String {
        words.map { word in
            !word.isEmpty && word.allSatisfy(isPlainWordCharacter) && word.first != "=" ? word : ConnectorCommandLine.quoted(word)
        }.joined(separator: " ")
    }
}

// MARK: - Lines that always ask

nonisolated enum ElfCommandStaticFlags {
    /// Tools that run other commands as they're told, or with other rights: an
    /// allowed pattern starting with one would allow anything.
    static let executablesThatRunOtherCommands: Set<String> = [
        "sh", "bash", "zsh", "ksh", "dash", "fish", "csh", "tcsh", "env", "xargs", "exec", "eval", "nohup", "command", "builtin",
        "nice", "time", "timeout", "watch", "caffeinate", "sudo", "doas", "su", "script", "arch", "taskpolicy", "expect",
    ]

    /// Interpreters and the options that hand them code on the line itself
    /// (python -c, perl -e…): the code isn't a file anyone can look at.
    /// Each value: the option letters that take inline code in a single-dash
    /// cluster (-ne, -Ic), and the long options that do.
    private static let interpreterInlineCodeOptions: [String: (letters: Set<Character>, longOptions: Set<String>)] = [
        "python": (["c"], []),
        "perl": (["e", "E"], []),
        "ruby": (["e"], []),
        "node": (["e", "p"], ["--eval", "--print"]),
        "bun": (["e"], ["--eval", "--print"]),
        "deno": ([], ["eval"]),
        "php": (["r"], []),
        "lua": (["e"], []),
        "Rscript": (["e"], []),
        "osascript": (["e"], []),
    ]

    /// git options that make it run a program, read settings from elsewhere
    /// or work on another repository (whose settings and hooks run), by
    /// their exact word or as `--option=value`.
    private static let gitOptionsThatRunOrRedirect: Set<String> = [
        "-c", "--config-env", "-C", "--exec-path", "--upload-pack", "--receive-pack", "-u", "--git-dir", "--work-tree",
        "--exec", "-x", "--extcmd", "--namespace",
    ]

    /// git subcommands that run commands they're given.
    private static let gitSubcommandsThatRunCommands: Set<String> = ["filter-branch", "filter-repo"]

    /// find's actions that run a program, delete or write files.
    private static let findActionsThatRunDeleteOrWrite: Set<String> = ["-exec", "-execdir", "-ok", "-okdir", "-delete", "-fls"]

    /// Tools that reach the keychain, other apps, things that start on their
    /// own or the session, by name wherever a command starts.
    private static let toolsThatAlwaysAskPattern = try! NSRegularExpression(
        pattern: #"(?:^|[\s;&|(`])(?:[^\s;&|(`]*/)?(security|osascript|launchctl|shutdown|reboot|halt)(?=$|[\s;&|)`])"#
    )

    // Not localized: these reasons also go to the model in tool results.
    private static func reason(forToolNamed toolName: String) -> String {
        switch toolName {
        case "security": return "uses security, which reaches your keychain"
        case "osascript": return "uses osascript, which can control your apps"
        case "launchctl": return "uses launchctl, which starts things on their own"
        default: return "shuts down or restarts the Mac (\(toolName))"
        }
    }

    /// Why this line always asks on the card and no allowed pattern covers
    /// it, from its text alone (each reason once): the kits' checks on a
    /// script's line, the tools above, and a first word that runs other commands.
    static func reasons(commandLine: String, plainWords: [String]?) -> [String] {
        var reasons: [String] = []
        func note(_ reason: String) {
            if !reasons.contains(reason) { reasons.append(reason) }
        }
        let kitFindings = KitStaticChecks.findings(inFiles: [KitContents.TextFile(path: "command", text: commandLine)])
        for kitFinding in kitFindings {
            note(kitFinding.problem)
        }
        let wholeLineRange = NSRange(commandLine.startIndex..., in: commandLine)
        for match in toolsThatAlwaysAskPattern.matches(in: commandLine, range: wholeLineRange) {
            guard let toolNameRange = Range(match.range(at: 1), in: commandLine) else { continue }
            note(reason(forToolNamed: String(commandLine[toolNameRange])))
        }
        if let plainWords, let executableWord = plainWords.first {
            let executableName = (executableWord as NSString).lastPathComponent
            if executablesThatRunOtherCommands.contains(executableName) {
                note("runs other commands as it's told (\(executableName))")
            }
            for wordReason in Self.reasons(forExecutableNamed: executableName, arguments: Array(plainWords.dropFirst())) {
                note(wordReason)
            }
        }
        return reasons
    }

    /// Programs that run a script file they're handed (python3 build.py, node x.js, bash x.sh).
    private static let otherScriptInterpreterNames: Set<String> = [
        "sh", "bash", "zsh", "ksh", "dash", "fish", "csh", "tcsh", "swift", "tsx", "ts-node", "pwsh", "tclsh", "wish", "expect",
    ]

    static func isScriptInterpreter(_ executableName: String) -> Bool {
        interpreterFamily(ofExecutableNamed: executableName) != nil || otherScriptInterpreterNames.contains(executableName)
    }

    /// The name an interpreter is known by in `interpreterInlineCodeOptions`
    /// (python3, python3.12 → python), or nil.
    static func interpreterFamily(ofExecutableNamed executableName: String) -> String? {
        if executableName.range(of: #"^python[0-9.]*$"#, options: .regularExpression) != nil { return "python" }
        if executableName.range(of: #"^(perl|ruby|php|lua)[0-9.]*$"#, options: .regularExpression) != nil {
            return executableName.prefix(while: { $0.isLetter }).description
        }
        return interpreterInlineCodeOptions[executableName] != nil ? executableName : nil
    }

    /// What a plain line's own words make it always ask for: an option that
    /// runs a program or code given on the line (find -exec, git -c, python
    /// -c, awk's system(), sed's e and w), and `open`.
    static func reasons(forExecutableNamed executableName: String, arguments: [String]) -> [String] {
        var reasons: [String] = []
        func note(_ reason: String) {
            if !reasons.contains(reason) { reasons.append(reason) }
        }
        /// An option's own name, without the value after its = ("--upload-pack=x" → "--upload-pack").
        func optionName(of word: String) -> String {
            guard word.hasPrefix("-"), let equalsIndex = word.firstIndex(of: "=") else { return word }
            return String(word[..<equalsIndex])
        }
        if executableName == "open" {
            note("opens apps, files or web addresses (open)")
        }
        if let networkTool = networkTool(executableName: executableName, arguments: arguments) {
            note("uses the network (\(networkTool))")
        }
        if executableName == "find" {
            for argument in arguments where findActionsThatRunDeleteOrWrite.contains(argument) || argument.hasPrefix("-fprint") {
                note("runs a program, deletes or writes files from find (\(argument))")
            }
        }
        if executableName == "git" {
            for argument in arguments {
                let argumentOptionName = optionName(of: argument)
                if gitOptionsThatRunOrRedirect.contains(argumentOptionName)
                    // -cname=value and -C<path> run together.
                    || (argument.hasPrefix("-c") && !argument.hasPrefix("--") && argument.count > 2)
                    || (argument.hasPrefix("-C") && argument.count > 2) {
                    note("changes what git runs or where it works (\(argumentOptionName))")
                }
                if argument.hasPrefix("!") || argument.contains("=!") || argument.lowercased().contains("alias.") {
                    note("gives git an alias that runs a command")
                }
                if gitSubcommandsThatRunCommands.contains(argument) {
                    note("runs the commands git is given (\(argument))")
                }
            }
            // git bisect run and git submodule foreach run the command after them.
            if arguments.contains("bisect") && arguments.contains("run") || arguments.contains("foreach") {
                note("runs the commands git is given")
            }
        }
        if let interpreterFamily = interpreterFamily(ofExecutableNamed: executableName),
           let inlineCodeOptions = interpreterInlineCodeOptions[interpreterFamily] {
            for argument in arguments {
                let isLongInlineCodeOption = inlineCodeOptions.longOptions.contains(optionName(of: argument))
                // A single-dash cluster holding one of the letters (-c, -Ic, -ne, -pe).
                let isClusterWithInlineCodeLetter = argument.hasPrefix("-") && !argument.hasPrefix("--")
                    && argument.dropFirst().contains(where: { inlineCodeOptions.letters.contains($0) })
                if isLongInlineCodeOption || isClusterWithInlineCodeLetter {
                    note("runs code written on the line (\(executableName) \(optionName(of: argument)))")
                }
            }
        }
        if ["awk", "gawk", "nawk", "mawk"].contains(executableName) {
            if arguments.contains(where: { $0.contains("system") || $0.contains("|") || $0.contains("getline") }) {
                note("runs commands from awk (system, | or getline)")
            }
        }
        if ["sed", "gsed"].contains(executableName), arguments.contains(where: sedScriptRunsOrWrites) {
            note("runs commands or writes files from sed (its e or w command)")
        }
        return reasons
    }

    /// Package managers' subcommands that download or publish.
    private static let packageManagerNetworkSubcommands: Set<String> = [
        "install", "i", "add", "ci", "publish", "update", "upgrade", "up", "dlx", "create", "download", "sync", "upload", "fetch", "get",
    ]

    /// The tool and subcommand when a plain line reaches the network by its
    /// words (git fetch/pull/clone/push, npm/pnpm/yarn install|add|publish,
    /// pip install, brew, npx…); curl, wget, ssh and the like are the kits'
    /// own network finding.
    static func networkTool(executableName: String, arguments: [String]) -> String? {
        let subcommands = arguments.filter { !$0.hasPrefix("-") }
        let firstSubcommand = subcommands.first ?? ""
        switch executableName {
        case "git":
            let networkSubcommands: Set<String> = ["fetch", "pull", "clone", "push", "ls-remote", "submodule", "remote", "archive", "send-email", "request-pull"]
            return networkSubcommands.contains(firstSubcommand) ? "git \(firstSubcommand)" : nil
        case "npm", "pnpm", "yarn", "bun", "cargo", "gem", "pipx", "uv", "poetry", "go", "composer", "pod", "swift":
            // yarn with nothing after it installs.
            if executableName == "yarn" && subcommands.isEmpty { return "yarn" }
            if executableName == "swift" { return firstSubcommand == "package" ? "swift package" : nil }
            return packageManagerNetworkSubcommands.contains(firstSubcommand) ? "\(executableName) \(firstSubcommand)" : nil
        case "npx", "pnpx", "bunx", "brew", "port", "softwareupdate", "mas":
            return executableName
        default:
            if executableName.range(of: #"^pip[0-9.]*$"#, options: .regularExpression) != nil {
                return packageManagerNetworkSubcommands.contains(firstSubcommand) ? "\(executableName) \(firstSubcommand)" : nil
            }
            // python3 -m pip install
            if interpreterFamily(ofExecutableNamed: executableName) == "python", let moduleIndex = arguments.firstIndex(of: "-m"),
               moduleIndex + 2 < arguments.count, arguments[moduleIndex + 1].hasPrefix("pip"),
               packageManagerNetworkSubcommands.contains(arguments[moduleIndex + 2]) {
                return "pip \(arguments[moduleIndex + 2])"
            }
            return nil
        }
    }

    /// Whether a word, read as a sed script, holds its `e` (run a command),
    /// `w`/`W` (write a file) or `r`/`R` command, or the s command's e or w
    /// flag. Read broadly: a file name that only looks like one asks too.
    static func sedScriptRunsOrWrites(_ word: String) -> Bool {
        let patterns = [
            // The s command's flags after its last delimiter: s/a/b/gw file, s/a/b/e.
            #"s(.).*\1.*\1[0-9gpiImM]*[ewEW]"#,
            // A command e, w, W, r or R at the script's start, after ; { } or an address (1e, $w, /x/w).
            #"(^|[;{}]|[0-9$/])\s*[ewWrR](\s|$)"#,
        ]
        return patterns.contains { word.range(of: $0, options: .regularExpression) != nil }
    }
}

// MARK: - Allowed patterns

/// One of an Elf's allowed command patterns: an executable, fixed leading
/// words and, with a trailing `*`, any further plain words. Matched on the
/// words a plain line runs as, never on its text.
nonisolated struct CommandPattern: Codable, Equatable, Hashable, Sendable {
    let executable: String
    let fixedArguments: [String]
    let allowsMoreArguments: Bool

    init(executable: String, fixedArguments: [String], allowsMoreArguments: Bool) {
        self.executable = executable
        self.fixedArguments = fixedArguments
        self.allowsMoreArguments = allowsMoreArguments
    }

    /// "git status", "ls *".
    var displayText: String {
        ElfCommandLine.displayText(ofWords: [executable] + fixedArguments) + (allowsMoreArguments ? " *" : "")
    }

    /// What the Elf page and the card call it.
    var label: String {
        let shownPattern = ElfEffectPayloadText.visibleOnOneLine(displayText)
        return allowsMoreArguments
            ? String(
                localized: "Run “\(shownPattern)”: those words, then any plain words (no options)",
                comment: "Elf page and approval card: an allowed command pattern ending in *."
            )
            : String(
                localized: "Run “\(shownPattern)”: exactly these words",
                comment: "Elf page and approval card: an allowed command pattern of exact words."
            )
    }

    /// Whether a plain line's words are this pattern: the same executable
    /// word and fixed words, then nothing more (or, with `*`, more words
    /// that aren't options: an option is covered only where the pattern
    /// spells it, so "find *" never covers `find . -exec …` nor "sort *"
    /// `sort -o ~/.zshrc`).
    func covers(_ words: [String]) -> Bool {
        let leadingWordCount = 1 + fixedArguments.count
        guard words.count >= leadingWordCount else { return false }
        guard words[0] == executable, Array(words[1..<leadingWordCount]) == fixedArguments else { return false }
        guard allowsMoreArguments else { return words.count == leadingWordCount }
        return !words.dropFirst(leadingWordCount).contains { $0.hasPrefix("-") }
    }

    /// A pattern as the user types it in Settings: plain words, optionally
    /// ending in " *". Refused when it isn't plain, or when its first word
    /// runs other commands or reaches what always asks.
    static func parse(_ patternText: String) -> Result<CommandPattern, ElfToolFailure> {
        var trimmedText = patternText.trimmingCharacters(in: .whitespaces)
        var allowsMoreArguments = false
        if trimmedText == "*" {
            return .failure(ElfToolFailure(String(
                localized: "start the pattern with the command, like “ls *”.",
                comment: "Elf settings: why a typed command pattern of only * wasn't added."
            )))
        }
        if trimmedText.hasSuffix(" *") {
            allowsMoreArguments = true
            trimmedText = String(trimmedText.dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        let words: [String]
        switch ElfCommandLine.read(trimmedText) {
        case let .failure(problem):
            return .failure(problem)
        case .success(.needsTheShell(let reasons)):
            // The reasons stay English: the same reasons go to the model in tool results.
            return .failure(ElfToolFailure(String(
                localized: "a pattern is plain words only, with at most a * at the end; this one has \(reasons.joined(separator: ", ")).",
                comment: "Elf settings: why a typed command pattern wasn't added; English reasons follow."
            )))
        case let .success(.plainWords(plainWords)):
            words = plainWords
        }
        let alwaysAskReasons = ElfCommandStaticFlags.reasons(commandLine: trimmedText, plainWords: words)
        guard alwaysAskReasons.isEmpty else {
            return .failure(ElfToolFailure(String(
                localized: "that always asks on the card: it \(alwaysAskReasons.joined(separator: "; ")).",
                comment: "Elf settings: why a typed command pattern wasn't added; English reasons follow."
            )))
        }
        return .success(CommandPattern(executable: words[0], fixedArguments: Array(words.dropFirst()), allowsMoreArguments: allowsMoreArguments))
    }
}

/// An Elf's allowed command patterns, kept with its other "Always allow"
/// choices (`ElfEffectAlwaysAllowStore`, per Mac, never exported): added by
/// the user in the Elf's settings or with "Always allow" on a command's card,
/// taken back on the Elf page.
nonisolated struct CommandPatternAllowList {
    let home: ElfHome

    func patterns() -> [CommandPattern] {
        let jsonDecoder = JSONDecoder()
        return ElfEffectAlwaysAllowStore(home: home).entries()
            .filter { $0.kind == RunCommandEffect.kind }
            .compactMap { try? jsonDecoder.decode(CommandPattern.self, from: $0.encodedPattern) }
    }

    /// Every allowed command pattern goes (the "Can run commands" switch went off).
    func removeAll() throws {
        let alwaysAllowStore = ElfEffectAlwaysAllowStore(home: home)
        for commandEntry in alwaysAllowStore.entries() where commandEntry.kind == RunCommandEffect.kind {
            try alwaysAllowStore.revoke(commandEntry)
        }
    }

    /// The user's own pattern, typed in the Elf's settings.
    @discardableResult
    func add(patternText: String) throws -> CommandPattern {
        let pattern = try CommandPattern.parse(patternText).get()
        try ElfEffectAlwaysAllowStore(home: home).allow(
            kind: RunCommandEffect.kind,
            offer: try ElfEffectAlwaysAllowOffer(proposal: ElfEffectAlwaysAllowProposal(pattern: pattern, label: pattern.label))
        )
        return pattern
    }
}
