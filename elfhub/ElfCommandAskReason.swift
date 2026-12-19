//
//  ElfCommandAskReason.swift
//  elfhub
//
//  Why a command line runs through zsh, or always asks on its approval card
//  (A3, `run_command`): a stable code with the parts of the line it names
//  (a tool, an option, a place). A parked card's payload stores the code,
//  and the gate compares the card's text rendered again from it; the card
//  shows each reason as one whole sentence in the app's language, and the
//  model and a typed pattern's error read its English (`englishText`).
//
//  A payload saved before the codes stored each reason as its English text:
//  it decodes as `.written`, and a list of only such reasons is shown in the
//  card's earlier wording, so a card parked before an update reads the same.
//

import Foundation

nonisolated enum ElfCommandAskReason: Equatable, Hashable, Sendable {
    // MARK: Why a line needs the shell (`ElfCommandLine.read`)
    case pipe
    case orElse
    case andThen
    case runsInTheBackground
    case oneCommandAfterAnother
    case redirection
    case variableOrCommandOutput
    case backticks
    case glob
    case braces
    case parentheses
    case homeFolderTilde
    case comment
    case backslash
    case historyOrNegation
    case zshPattern
    /// Any other character a shell may read specially, by its code points ("U+00A0").
    case specialCharacter(codePoints: String)
    case equalsAtAWordsStart
    case variableSetForTheCommand
    /// sudo, doas or su starting the line.
    case administratorRights(word: String)

    // MARK: Why a line always asks (`ElfCommandStaticFlags`, `ElfCommandFolders`, the request builder)
    case usesTheKeychainTool
    case usesTheAppControlTool
    case usesTheLaunchTool
    case shutsDownOrRestartsTheMac(tool: String)
    case runsOtherCommandsAsItsTold(executable: String)
    case opensAppsFilesOrAddresses
    /// "curl", "git push", "npm install"…
    case usesTheNetwork(tool: String)
    case findRunsDeletesOrWrites(action: String)
    case changesWhatGitRunsOrWhereItWorks(option: String)
    case givesGitAnAliasThatRunsACommand
    /// filter-branch, filter-repo; nil for `git bisect run` and `git submodule foreach`.
    case runsTheCommandsGitIsGiven(subcommand: String?)
    case runsCodeWrittenOnTheLine(interpreter: String, option: String)
    case runsCommandsFromAwk
    case runsCommandsOrWritesFilesFromSed
    /// A protected place by its English name (`ProtectedSavePlaces`, kept English there).
    case runsInAProtectedPlace(place: String)
    case namesAPlaceOnAnotherComputer
    case namesAProtectedPlace(place: String)
    case namesElfhubsOwnData
    case namesAPathOutsideItsFolder
    case runsAProgramFromAFolderAnElfCanChange
    case runsAFileElfhubCouldntRead
    /// Up to three of the places, and how many more there are.
    case runsWhereFilesChangedAfterOutsideContent(shownPlaces: [String], morePlaceCount: Int)
    /// A finding of the kits' checks on the line (`KitStaticChecks`), in their English.
    case kitCheckFinding(problem: String)

    /// A reason saved as English text, before the codes (or by a newer elfhub whose code this one doesn't know).
    case written(String)

    // MARK: - English

    /// The reason in plain English: what the model and a typed pattern's error read, and what a payload keeps
    /// beside the code. Not localized.
    var englishText: String {
        switch self {
        case .pipe: return "a pipe (|)"
        case .orElse: return "|| (or else)"
        case .andThen: return "&& (and then)"
        case .runsInTheBackground: return "& (runs in the background)"
        case .oneCommandAfterAnother: return "; (one command after another)"
        case .redirection: return "a redirection (> or <)"
        case .variableOrCommandOutput: return "$ (a variable or a command's output)"
        case .backticks: return "backticks (a command's output)"
        case .glob: return "a glob (*, ? or [ ])"
        case .braces: return "braces ({ })"
        case .parentheses: return "parentheses (a subshell)"
        case .homeFolderTilde: return "~ (the home folder, as the shell reads it)"
        case .comment: return "# (a comment)"
        case .backslash: return "a backslash"
        case .historyOrNegation: return "! (history or negation)"
        case .zshPattern: return "^ (a zsh pattern)"
        case let .specialCharacter(codePoints): return "a character a shell may read specially (\(codePoints))"
        case .equalsAtAWordsStart: return "= at a word's start (zsh reads it as a command's path)"
        case .variableSetForTheCommand: return "a variable set for the command (NAME=value)"
        case let .administratorRights(word): return "administrator rights (\(word))"
        case .usesTheKeychainTool: return "uses security, which reaches your keychain"
        case .usesTheAppControlTool: return "uses osascript, which can control your apps"
        case .usesTheLaunchTool: return "uses launchctl, which starts things on their own"
        case let .shutsDownOrRestartsTheMac(tool): return "shuts down or restarts the Mac (\(tool))"
        case let .runsOtherCommandsAsItsTold(executable): return "runs other commands as it's told (\(executable))"
        case .opensAppsFilesOrAddresses: return "opens apps, files or web addresses (open)"
        case let .usesTheNetwork(tool): return "uses the network (\(tool))"
        case let .findRunsDeletesOrWrites(action): return "runs a program, deletes or writes files from find (\(action))"
        case let .changesWhatGitRunsOrWhereItWorks(option): return "changes what git runs or where it works (\(option))"
        case .givesGitAnAliasThatRunsACommand: return "gives git an alias that runs a command"
        case let .runsTheCommandsGitIsGiven(subcommand?): return "runs the commands git is given (\(subcommand))"
        case .runsTheCommandsGitIsGiven(nil): return "runs the commands git is given"
        case let .runsCodeWrittenOnTheLine(interpreter, option): return "runs code written on the line (\(interpreter) \(option))"
        case .runsCommandsFromAwk: return "runs commands from awk (system, | or getline)"
        case .runsCommandsOrWritesFilesFromSed: return "runs commands or writes files from sed (its e or w command)"
        case let .runsInAProtectedPlace(place): return "runs in \(place)"
        case .namesAPlaceOnAnotherComputer: return "names a place on another computer (host:path)"
        case let .namesAProtectedPlace(place): return "names \(place)"
        case .namesElfhubsOwnData: return "names elfhub's own data"
        case .namesAPathOutsideItsFolder: return "names a path outside its folder"
        case .runsAProgramFromAFolderAnElfCanChange: return "runs a program from a folder an Elf can change"
        case .runsAFileElfhubCouldntRead: return "runs a file elfhub couldn't read to check"
        case let .runsWhereFilesChangedAfterOutsideContent(shownPlaces, morePlaceCount):
            let moreText = morePlaceCount > 0 ? " and \(morePlaceCount) more" : ""
            return "runs where files changed after an Elf read something from outside (\(shownPlaces.joined(separator: ", "))\(moreText)); "
                + "check them, then press “I checked them” in its Changes"
        case let .kitCheckFinding(problem): return problem
        case let .written(text): return text
        }
    }

    // MARK: - On the card

    /// One line of the card for a reason the line needs the shell, as a whole sentence in the app's language. The
    /// parts of the line it names are payload values, shown through `ElfEffectPayloadText`.
    var shownShellSentence: String {
        switch self {
        case .pipe:
            return String(localized: "Through zsh, because it has a pipe (|)", comment: "Command approval card: why it runs through the shell.")
        case .orElse:
            return String(localized: "Through zsh, because it has || (or else)", comment: "Command approval card: why it runs through the shell.")
        case .andThen:
            return String(localized: "Through zsh, because it has && (and then)", comment: "Command approval card: why it runs through the shell.")
        case .runsInTheBackground:
            return String(localized: "Through zsh, because it has & (runs in the background)", comment: "Command approval card: why it runs through the shell.")
        case .oneCommandAfterAnother:
            return String(localized: "Through zsh, because it has ; (one command after another)", comment: "Command approval card: why it runs through the shell.")
        case .redirection:
            return String(localized: "Through zsh, because it has a redirection (> or <)", comment: "Command approval card: why it runs through the shell.")
        case .variableOrCommandOutput:
            return String(localized: "Through zsh, because it has $ (a variable or a command's output)", comment: "Command approval card: why it runs through the shell.")
        case .backticks:
            return String(localized: "Through zsh, because it has backticks (a command's output)", comment: "Command approval card: why it runs through the shell.")
        case .glob:
            return String(localized: "Through zsh, because it has a glob (*, ? or [ ])", comment: "Command approval card: why it runs through the shell.")
        case .braces:
            return String(localized: "Through zsh, because it has braces ({ })", comment: "Command approval card: why it runs through the shell.")
        case .parentheses:
            return String(localized: "Through zsh, because it has parentheses (a subshell)", comment: "Command approval card: why it runs through the shell.")
        case .homeFolderTilde:
            return String(localized: "Through zsh, because it has ~ (the home folder, as the shell reads it)", comment: "Command approval card: why it runs through the shell.")
        case .comment:
            return String(localized: "Through zsh, because it has # (a comment)", comment: "Command approval card: why it runs through the shell.")
        case .backslash:
            return String(localized: "Through zsh, because it has a backslash", comment: "Command approval card: why it runs through the shell.")
        case .historyOrNegation:
            return String(localized: "Through zsh, because it has ! (history or negation)", comment: "Command approval card: why it runs through the shell.")
        case .zshPattern:
            return String(localized: "Through zsh, because it has ^ (a zsh pattern)", comment: "Command approval card: why it runs through the shell.")
        case let .specialCharacter(codePoints):
            let codePointsText = ElfEffectPayloadText.visibleOnOneLine(codePoints)
            return String(
                localized: "Through zsh, because it has a character a shell may read specially (\(codePointsText))",
                comment: "Command approval card: why it runs through the shell; the character's code points, such as U+00A0."
            )
        case .equalsAtAWordsStart:
            return String(
                localized: "Through zsh, because it has = at a word's start (zsh reads it as a command's path)",
                comment: "Command approval card: why it runs through the shell."
            )
        case .variableSetForTheCommand:
            return String(
                localized: "Through zsh, because it has a variable set for the command (NAME=value)",
                comment: "Command approval card: why it runs through the shell. NAME=value is code: not translated."
            )
        case let .administratorRights(word):
            let wordText = ElfEffectPayloadText.visibleOnOneLine(word)
            return String(
                localized: "Through zsh, because it asks for administrator rights (\(wordText))",
                comment: "Command approval card: why it runs through the shell; the command that asks (sudo, doas or su)."
            )
        default:
            return Self.writtenShellSentence(englishText)
        }
    }

    /// One line of the card for a reason the line always asks (no Always allow), as a whole sentence in the app's
    /// language.
    var shownAlwaysAsksSentence: String {
        switch self {
        case .usesTheKeychainTool:
            return String(localized: "Always asks: it uses security, which reaches your keychain", comment: "Command approval card: why Always allow isn't offered. security is a command: not translated.")
        case .usesTheAppControlTool:
            return String(localized: "Always asks: it uses osascript, which can control your apps", comment: "Command approval card: why Always allow isn't offered. osascript is a command: not translated.")
        case .usesTheLaunchTool:
            return String(localized: "Always asks: it uses launchctl, which starts things on their own", comment: "Command approval card: why Always allow isn't offered. launchctl is a command: not translated.")
        case let .shutsDownOrRestartsTheMac(tool):
            let toolText = ElfEffectPayloadText.visibleOnOneLine(tool)
            return String(localized: "Always asks: it shuts down or restarts the Mac (\(toolText))", comment: "Command approval card: why Always allow isn't offered; the command.")
        case let .runsOtherCommandsAsItsTold(executable):
            let executableText = ElfEffectPayloadText.visibleOnOneLine(executable)
            return String(localized: "Always asks: it runs other commands as it's told (\(executableText))", comment: "Command approval card: why Always allow isn't offered; the command (env, xargs…).")
        case .opensAppsFilesOrAddresses:
            return String(localized: "Always asks: it opens apps, files or web addresses (open)", comment: "Command approval card: why Always allow isn't offered. open is a command: not translated.")
        case let .usesTheNetwork(tool):
            let toolText = ElfEffectPayloadText.visibleOnOneLine(tool)
            return String(localized: "Always asks: it uses the network (\(toolText))", comment: "Command approval card: why Always allow isn't offered; the command (curl, git push…).")
        case let .findRunsDeletesOrWrites(action):
            let actionText = ElfEffectPayloadText.visibleOnOneLine(action)
            return String(localized: "Always asks: it runs a program, deletes or writes files from find (\(actionText))", comment: "Command approval card: why Always allow isn't offered; find's option (-exec, -delete…).")
        case let .changesWhatGitRunsOrWhereItWorks(option):
            let optionText = ElfEffectPayloadText.visibleOnOneLine(option)
            return String(localized: "Always asks: it changes what git runs or where it works (\(optionText))", comment: "Command approval card: why Always allow isn't offered; git's option (-c, -C…).")
        case .givesGitAnAliasThatRunsACommand:
            return String(localized: "Always asks: it gives git an alias that runs a command", comment: "Command approval card: why Always allow isn't offered.")
        case let .runsTheCommandsGitIsGiven(subcommand?):
            let subcommandText = ElfEffectPayloadText.visibleOnOneLine(subcommand)
            return String(localized: "Always asks: it runs the commands git is given (\(subcommandText))", comment: "Command approval card: why Always allow isn't offered; git's subcommand (filter-branch…).")
        case .runsTheCommandsGitIsGiven(nil):
            return String(localized: "Always asks: it runs the commands git is given", comment: "Command approval card: why Always allow isn't offered (git bisect run, git submodule foreach).")
        case let .runsCodeWrittenOnTheLine(interpreter, option):
            let interpreterText = ElfEffectPayloadText.visibleOnOneLine(interpreter)
            let optionText = ElfEffectPayloadText.visibleOnOneLine(option)
            return String(
                localized: "Always asks: it runs code written on the line (\(interpreterText) \(optionText))",
                comment: "Command approval card: why Always allow isn't offered; the interpreter and its option (python3 -c)."
            )
        case .runsCommandsFromAwk:
            return String(localized: "Always asks: it runs commands from awk (system, | or getline)", comment: "Command approval card: why Always allow isn't offered. awk, system and getline are code: not translated.")
        case .runsCommandsOrWritesFilesFromSed:
            return String(localized: "Always asks: it runs commands or writes files from sed (its e or w command)", comment: "Command approval card: why Always allow isn't offered. sed, e and w are code: not translated.")
        case let .runsInAProtectedPlace(place):
            let placeText = ElfEffectPayloadText.visibleOnOneLine(place)
            return String(localized: "Always asks: it runs in a protected place (\(placeText))", comment: "Command approval card: why Always allow isn't offered; the place, in English (SSH keys and settings…).")
        case .namesAPlaceOnAnotherComputer:
            return String(localized: "Always asks: it names a place on another computer (host:path)", comment: "Command approval card: why Always allow isn't offered. host:path is code: not translated.")
        case let .namesAProtectedPlace(place):
            let placeText = ElfEffectPayloadText.visibleOnOneLine(place)
            return String(localized: "Always asks: it names a protected place (\(placeText))", comment: "Command approval card: why Always allow isn't offered; the place, in English (SSH keys and settings…).")
        case .namesElfhubsOwnData:
            return String(localized: "Always asks: it names elfhub's own data", comment: "Command approval card: why Always allow isn't offered.")
        case .namesAPathOutsideItsFolder:
            return String(localized: "Always asks: it names a path outside its folder", comment: "Command approval card: why Always allow isn't offered.")
        case .runsAProgramFromAFolderAnElfCanChange:
            return String(localized: "Always asks: it runs a program from a folder an Elf can change", comment: "Command approval card: why Always allow isn't offered.")
        case .runsAFileElfhubCouldntRead:
            return String(localized: "Always asks: it runs a file elfhub couldn't read to check", comment: "Command approval card: why Always allow isn't offered.")
        case let .runsWhereFilesChangedAfterOutsideContent(shownPlaces, morePlaceCount):
            let placesText = shownPlaces.map(ElfEffectPayloadText.visibleOnOneLine).joined(separator: ", ")
            if morePlaceCount > 0 {
                return String(
                    localized: "Always asks: it runs where files changed after an Elf read something from outside (\(placesText) and \(morePlaceCount) more); check them, then press “I checked them” in its Changes",
                    comment: "Command approval card: why Always allow isn't offered; the places, then how many more. “I checked them” is the button in the Elf's Changes."
                )
            }
            return String(
                localized: "Always asks: it runs where files changed after an Elf read something from outside (\(placesText)); check them, then press “I checked them” in its Changes",
                comment: "Command approval card: why Always allow isn't offered; the places. “I checked them” is the button in the Elf's Changes."
            )
        default:
            return Self.writtenAlwaysAsksSentence(englishText)
        }
    }

    /// The card's earlier frame around English reason text: a kit check's finding, or a reason saved as text.
    private static func writtenShellSentence(_ englishReasons: String) -> String {
        let reasonsText = ElfEffectPayloadText.visibleOnOneLine(englishReasons)
        return String(
            localized: "Through zsh, because it has \(reasonsText)",
            comment: "Command approval card: why it runs through the shell; the reasons, in English."
        )
    }

    private static func writtenAlwaysAsksSentence(_ englishReasons: String) -> String {
        let reasonsText = ElfEffectPayloadText.visibleOnOneLine(englishReasons)
        return String(
            localized: "Always asks: it \(reasonsText)",
            comment: "Command approval card: why Always allow isn't offered; the reasons, in English (a kit check's finding)."
        )
    }

    /// The card's lines for why a line runs through zsh: one sentence per reason, or, for a card saved before the
    /// codes (every reason written), the one line it showed then.
    static func shownShellLines(for reasons: [ElfCommandAskReason]) -> [String] {
        let writtenReasons = reasons.compactMap(\.writtenText)
        if writtenReasons.count == reasons.count {
            return [writtenShellSentence(writtenReasons.joined(separator: ", "))]
        }
        return reasons.map(\.shownShellSentence)
    }

    /// The card's lines for why a line always asks; none when it may be allowed always.
    static func shownAlwaysAsksLines(for reasons: [ElfCommandAskReason]) -> [String] {
        guard !reasons.isEmpty else { return [] }
        let writtenReasons = reasons.compactMap(\.writtenText)
        if writtenReasons.count == reasons.count {
            return [writtenAlwaysAsksSentence(writtenReasons.joined(separator: "; "))]
        }
        return reasons.map(\.shownAlwaysAsksSentence)
    }

    private var writtenText: String? {
        if case let .written(text) = self { return text }
        return nil
    }
}

// MARK: - Stored form

/// Stored as {"code", "values", "english"}: the code and the parts of the line it names, and its English for an
/// elfhub that doesn't know the code. A plain string is a reason saved before the codes.
extension ElfCommandAskReason: Codable {
    private struct StoredReason: Codable {
        let code: String
        var values: [String] = []
        var count: Int?
        let english: String
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let writtenText = try? container.decode(String.self) {
            self = .written(writtenText)
            return
        }
        let storedReason = try container.decode(StoredReason.self)
        self = Self(code: storedReason.code, values: storedReason.values, count: storedReason.count) ?? .written(storedReason.english)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if case let .written(text) = self {
            try container.encode(text)
            return
        }
        let (code, values, count) = codeValuesAndCount
        try container.encode(StoredReason(code: code, values: values, count: count, english: englishText))
    }

    private var codeValuesAndCount: (code: String, values: [String], count: Int?) {
        switch self {
        case .pipe: return ("pipe", [], nil)
        case .orElse: return ("or-else", [], nil)
        case .andThen: return ("and-then", [], nil)
        case .runsInTheBackground: return ("background", [], nil)
        case .oneCommandAfterAnother: return ("sequence", [], nil)
        case .redirection: return ("redirection", [], nil)
        case .variableOrCommandOutput: return ("variable-or-output", [], nil)
        case .backticks: return ("backticks", [], nil)
        case .glob: return ("glob", [], nil)
        case .braces: return ("braces", [], nil)
        case .parentheses: return ("parentheses", [], nil)
        case .homeFolderTilde: return ("tilde", [], nil)
        case .comment: return ("comment", [], nil)
        case .backslash: return ("backslash", [], nil)
        case .historyOrNegation: return ("history-or-negation", [], nil)
        case .zshPattern: return ("zsh-pattern", [], nil)
        case let .specialCharacter(codePoints): return ("special-character", [codePoints], nil)
        case .equalsAtAWordsStart: return ("equals-at-word-start", [], nil)
        case .variableSetForTheCommand: return ("variable-for-command", [], nil)
        case let .administratorRights(word): return ("administrator-rights", [word], nil)
        case .usesTheKeychainTool: return ("uses-security", [], nil)
        case .usesTheAppControlTool: return ("uses-osascript", [], nil)
        case .usesTheLaunchTool: return ("uses-launchctl", [], nil)
        case let .shutsDownOrRestartsTheMac(tool): return ("shuts-down-or-restarts", [tool], nil)
        case let .runsOtherCommandsAsItsTold(executable): return ("runs-other-commands", [executable], nil)
        case .opensAppsFilesOrAddresses: return ("opens", [], nil)
        case let .usesTheNetwork(tool): return ("network", [tool], nil)
        case let .findRunsDeletesOrWrites(action): return ("find-action", [action], nil)
        case let .changesWhatGitRunsOrWhereItWorks(option): return ("git-option", [option], nil)
        case .givesGitAnAliasThatRunsACommand: return ("git-alias", [], nil)
        case let .runsTheCommandsGitIsGiven(subcommand): return ("git-runs-commands", subcommand.map { [$0] } ?? [], nil)
        case let .runsCodeWrittenOnTheLine(interpreter, option): return ("inline-code", [interpreter, option], nil)
        case .runsCommandsFromAwk: return ("awk-runs-commands", [], nil)
        case .runsCommandsOrWritesFilesFromSed: return ("sed-runs-or-writes", [], nil)
        case let .runsInAProtectedPlace(place): return ("runs-in-protected-place", [place], nil)
        case .namesAPlaceOnAnotherComputer: return ("names-remote-place", [], nil)
        case let .namesAProtectedPlace(place): return ("names-protected-place", [place], nil)
        case .namesElfhubsOwnData: return ("names-elfhub-data", [], nil)
        case .namesAPathOutsideItsFolder: return ("names-path-outside", [], nil)
        case .runsAProgramFromAFolderAnElfCanChange: return ("program-in-changeable-folder", [], nil)
        case .runsAFileElfhubCouldntRead: return ("unreadable-file", [], nil)
        case let .runsWhereFilesChangedAfterOutsideContent(shownPlaces, morePlaceCount):
            return ("changed-after-outside-content", shownPlaces, morePlaceCount)
        case let .kitCheckFinding(problem): return ("kit-check", [problem], nil)
        case let .written(text): return ("written", [text], nil)
        }
    }

    /// The reason a stored code names, or nil for a code this elfhub doesn't know (or values that don't fit it).
    private init?(code: String, values: [String], count: Int?) {
        let firstValue = values.first
        switch (code, values.count) {
        case ("pipe", 0): self = .pipe
        case ("or-else", 0): self = .orElse
        case ("and-then", 0): self = .andThen
        case ("background", 0): self = .runsInTheBackground
        case ("sequence", 0): self = .oneCommandAfterAnother
        case ("redirection", 0): self = .redirection
        case ("variable-or-output", 0): self = .variableOrCommandOutput
        case ("backticks", 0): self = .backticks
        case ("glob", 0): self = .glob
        case ("braces", 0): self = .braces
        case ("parentheses", 0): self = .parentheses
        case ("tilde", 0): self = .homeFolderTilde
        case ("comment", 0): self = .comment
        case ("backslash", 0): self = .backslash
        case ("history-or-negation", 0): self = .historyOrNegation
        case ("zsh-pattern", 0): self = .zshPattern
        case ("special-character", 1): self = .specialCharacter(codePoints: firstValue!)
        case ("equals-at-word-start", 0): self = .equalsAtAWordsStart
        case ("variable-for-command", 0): self = .variableSetForTheCommand
        case ("administrator-rights", 1): self = .administratorRights(word: firstValue!)
        case ("uses-security", 0): self = .usesTheKeychainTool
        case ("uses-osascript", 0): self = .usesTheAppControlTool
        case ("uses-launchctl", 0): self = .usesTheLaunchTool
        case ("shuts-down-or-restarts", 1): self = .shutsDownOrRestartsTheMac(tool: firstValue!)
        case ("runs-other-commands", 1): self = .runsOtherCommandsAsItsTold(executable: firstValue!)
        case ("opens", 0): self = .opensAppsFilesOrAddresses
        case ("network", 1): self = .usesTheNetwork(tool: firstValue!)
        case ("find-action", 1): self = .findRunsDeletesOrWrites(action: firstValue!)
        case ("git-option", 1): self = .changesWhatGitRunsOrWhereItWorks(option: firstValue!)
        case ("git-alias", 0): self = .givesGitAnAliasThatRunsACommand
        case ("git-runs-commands", 0): self = .runsTheCommandsGitIsGiven(subcommand: nil)
        case ("git-runs-commands", 1): self = .runsTheCommandsGitIsGiven(subcommand: firstValue!)
        case ("inline-code", 2): self = .runsCodeWrittenOnTheLine(interpreter: values[0], option: values[1])
        case ("awk-runs-commands", 0): self = .runsCommandsFromAwk
        case ("sed-runs-or-writes", 0): self = .runsCommandsOrWritesFilesFromSed
        case ("runs-in-protected-place", 1): self = .runsInAProtectedPlace(place: firstValue!)
        case ("names-remote-place", 0): self = .namesAPlaceOnAnotherComputer
        case ("names-protected-place", 1): self = .namesAProtectedPlace(place: firstValue!)
        case ("names-elfhub-data", 0): self = .namesElfhubsOwnData
        case ("names-path-outside", 0): self = .namesAPathOutsideItsFolder
        case ("program-in-changeable-folder", 0): self = .runsAProgramFromAFolderAnElfCanChange
        case ("unreadable-file", 0): self = .runsAFileElfhubCouldntRead
        case ("changed-after-outside-content", _) where !values.isEmpty:
            self = .runsWhereFilesChangedAfterOutsideContent(shownPlaces: values, morePlaceCount: max(count ?? 0, 0))
        case ("kit-check", 1): self = .kitCheckFinding(problem: firstValue!)
        case ("written", 1): self = .written(firstValue!)
        default: return nil
        }
    }
}
