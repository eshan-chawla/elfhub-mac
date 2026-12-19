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
        "nice", "time", "timeout", "watch", "caffeinate", "sudo", "doas", "su", "script",
    ]

    /// Tools that reach the keychain, other apps, things that start on their
    /// own or the session, by name wherever a command starts.
    private static let toolsThatAlwaysAskPattern = try! NSRegularExpression(
        pattern: #"(?:^|[\s;&|(`])(?:[^\s;&|(`]*/)?(security|osascript|launchctl|shutdown|reboot|halt)(?=$|[\s;&|)`])"#
    )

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
        if let executableWord = plainWords?.first {
            let executableName = (executableWord as NSString).lastPathComponent
            if executablesThatRunOtherCommands.contains(executableName) {
                note("runs other commands as it's told (\(executableName))")
            }
        }
        return reasons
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
            ? "Run “\(shownPattern)”: those words, then any plain words"
            : "Run “\(shownPattern)”: exactly these words"
    }

    /// Whether a plain line's words are this pattern: the same executable
    /// word and fixed words, then nothing more (or, with `*`, anything more).
    func covers(_ words: [String]) -> Bool {
        let leadingWordCount = 1 + fixedArguments.count
        guard words.count >= leadingWordCount else { return false }
        guard words[0] == executable, Array(words[1..<leadingWordCount]) == fixedArguments else { return false }
        return allowsMoreArguments || words.count == leadingWordCount
    }

    /// A pattern as the user types it in Settings: plain words, optionally
    /// ending in " *". Refused when it isn't plain, or when its first word
    /// runs other commands or reaches what always asks.
    static func parse(_ patternText: String) -> Result<CommandPattern, ElfToolFailure> {
        var trimmedText = patternText.trimmingCharacters(in: .whitespaces)
        var allowsMoreArguments = false
        if trimmedText == "*" {
            return .failure(ElfToolFailure("start the pattern with the command, like “ls *”."))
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
            return .failure(ElfToolFailure("a pattern is plain words only, with at most a * at the end; this one has \(reasons.joined(separator: ", "))."))
        case let .success(.plainWords(plainWords)):
            words = plainWords
        }
        let alwaysAskReasons = ElfCommandStaticFlags.reasons(commandLine: trimmedText, plainWords: words)
        guard alwaysAskReasons.isEmpty else {
            return .failure(ElfToolFailure("that always asks on the card: it \(alwaysAskReasons.joined(separator: "; "))."))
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
