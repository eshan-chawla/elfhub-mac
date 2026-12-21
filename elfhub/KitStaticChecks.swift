//
//  KitStaticChecks.swift
//  elfhub
//
//  elfhub's automatic checks on a kit's files, and the types they read and
//  report with. This file is also compiled into the registry tool
//  (scripts/kits/kit-registry.sh), so the tool refuses a kit that trips a
//  blocking rule, exactly as the app would. It may therefore use nothing but
//  Foundation: no app type (KitPackage, KitLibrary, KitCommand, ElfHome …).
//

import Foundation

/// Something the automatic checks found, on one line of one file.
nonisolated struct KitAuditFinding: Codable, Equatable, Sendable {
    var path: String
    var lineNumber: Int
    var problem: String
    /// A thing no kit may do: the kit fails without a review.
    var blocksUse: Bool

    var shortDescription: String { "\(path):\(lineNumber): \(problem)" }
}

/// A kit's files as its check reads them (KitLibrary.contents).
nonisolated struct KitContents: Sendable {
    struct TextFile: Equatable, Sendable {
        let path: String
        let text: String
    }

    var textFiles: [TextFile]
    /// Files that can't be checked: links, files that aren't text.
    var problems: [KitAuditFinding]
    /// SHA-256 over every file's path and SHA-256 (and every link).
    var fingerprint: String
}

// MARK: - Automatic checks

nonisolated enum KitStaticChecks {
    /// The longest line the rules read, in UTF-16 code units (what the
    /// patterns read): a script's line, a command split over lines read as
    /// one or a # line read with the rest of its command (forEachScannedLine),
    /// or a line of page code. A longer
    /// one is too long to check, which blocks the kit, and no script rule is
    /// matched on it: on a crafted line of a few thousand characters a
    /// pattern can take seconds.
    static let maximumCheckedLineCharacters = 4_000

    private static let lineTooLongToCheckProblem = "has a line too long to check"

    private struct Rule {
        let pattern: NSRegularExpression
        let problem: String
        let blocksUse: Bool

        init(_ pattern: String, _ problem: String, blocksUse: Bool) {
            // The patterns are fixed strings in this file.
            self.pattern = try! NSRegularExpression(pattern: pattern, options: [])
            self.problem = problem
            self.blocksUse = blocksUse
        }
    }

    /// The folders written in front of a command's name, if any (/bin/, ./,
    /// "$HOME"/bin/), after the space, ;, &, |, (, ` or line start in front
    /// of it. They hold none of ;, &, |, ( and ` (the shell starts a new
    /// command after one, which the pattern finds from there), and don't
    /// start with - or + (that is an option), so no stretch of a line is
    /// read again from every place a command could start in it, which makes
    /// a long line slow to check.
    private static let foldersInFrontOfACommandPattern = #"((?:[^\s;&|(`+-][^\s;&|(`]*)?/)?"#

    private static let shellNamePattern = #"(?:sh|bash|zsh|ksh|dash)"#
    private static let shellNames: Set<String> = ["sh", "bash", "zsh", "ksh", "dash"]
    /// The programs that run a file of code they are given: the shells and
    /// the other interpreters.
    private static let interpreterNamePattern = #"(?:sh|bash|zsh|ksh|dash|python3?|perl|ruby|osascript)"#
    /// The same programs, each with the letters of its options that give it
    /// code to run on its command line instead of a file: a shell's -c,
    /// python3's -c and -m (a module), perl's -e and -E, ruby's and
    /// osascript's -e. A file named after one of them is the code's input.
    private static let codeGivingOptionLettersOfEachInterpreter: [String: Set<Character>] = [
        "sh": ["c"], "bash": ["c"], "zsh": ["c"], "ksh": ["c"], "dash": ["c"],
        "python": ["c", "m"], "python3": ["c", "m"], "perl": ["e", "E"], "ruby": ["e"], "osascript": ["e"],
    ]
    /// The value an option takes (pipefail, extglob, a file, a language). It
    /// doesn't start with - or + (that is the next option) and isn't an
    /// interpreter, which is matched from its own place instead. So no
    /// option is also a place an interpreter could start (as no folders in
    /// front of a command start with - or +), and a long line is read once.
    /// Like the folders, an option ends at ;, &, |, ( or `.
    private static let optionValuePattern = #"(?!(?:[^\s;&|(`]*/)?"# + interpreterNamePattern + #"(?:\s|$))[^\s;&|(`+-][^\s;&|(`]*"#
    /// A shell's options that take a value: -o pipefail, -euo pipefail,
    /// -O extglob, +o posix, --rcfile file.
    private static let shellOptionWithAValuePattern = #"(?:[-+][a-zA-Z]*[oO]|--(?:rcfile|init-file))\s+"# + optionValuePattern
    /// Any other option: a group of short ones (-e, -x, -) or a long one (--norc).
    private static let optionWithoutAValuePattern = #"[-+][^\s;&|(`]*"#

    /// An option without a value that gives the interpreter no code to run:
    /// none of the letters it starts with is one that does (python3 -u,
    /// but not -c or -mjson.tool), so a file after it is what runs.
    private static func optionGivingNoCodePattern(forInterpreter interpreterName: String) -> String {
        let lettersGivingCode = codeGivingOptionLettersOfEachInterpreter[interpreterName, default: []]
        guard !lettersGivingCode.isEmpty else { return optionWithoutAValuePattern }
        return #"[-+](?![a-zA-Z]*["# + String(lettersGivingCode.sorted()) + #"])[^\s;&|(`]*"#
    }

    /// A shell (sh, bash, zsh, ksh or dash) given text to run: after any
    /// options, a group of short options with c in it (-c, -lc, -ce). The
    /// options in front can be groups of short ones (-e, -x), long ones
    /// (--norc) and ones that take a value (-o pipefail, -euo pipefail,
    /// -O extglob, +o posix, --rcfile file). The first word that isn't an
    /// option ends them: bash ./build.sh -c gives -c to the script.
    /// The shell counts where a command starts: the line's start, or after
    /// a space, ;, &, |, ( or ` (the shell runs what is between backticks).
    /// Each option is matched once and kept ((?>…)), and -c is looked for
    /// before each next option (*?), so a line of many options isn't tried
    /// in every way it could be split (without them, "bash" and 25 times
    /// " -o x" took 15 seconds).
    private static let shellGivenTextToRunPattern = #"(^|[;&|(`\s])"# + foldersInFrontOfACommandPattern + shellNamePattern
        + #"(?>\s+(?:"# + shellOptionWithAValuePattern + "|" + optionWithoutAValuePattern + #"))*?\s+-[a-zA-Z]*c"#

    /// A `.` or `source` of another file. It counts where a command starts
    /// (the line's start, or after ;, &, |, (, { or `, as the shell runs
    /// what is between backticks), also after if, elif,
    /// while, until or ! there, and after then, do or else; a keyword or !
    /// counts only with whitespace after it ("do." is one word, "!." is no
    /// "not"), while ";. file" is a source. "if source is None:" (Python)
    /// and "# only if source exists" are no source: a `source` or `.`
    /// followed by a comparison (is, in, and, or, not, or a word starting
    /// with =, !, < or >) is a variable compared, except <( (a file made
    /// from a command's output, as in source <(curl …)).
    private static let sourceOfAnotherFilePattern =
        #"(?:(^|[;&|({`])\s*(?:(?:if|elif|while|until|!)\s+)*|\b(?:then|do|else)\s+)(\.|source)\s+"#
        + #"(?!(?:is|in|and|or|not)(?:\s|$)|<(?!\()|[=!>])\S"#

    /// A curl or wget piped into an interpreter. Every curl or wget before
    /// the same | is piped into the same command, so only the first after
    /// the line's start or a | is looked for, and it and the rest up to the |
    /// are kept once matched ((?>…), *+): a line of many curls is read once,
    /// not again from each curl to its end (22 seconds on 120,000 characters).
    /// The interpreter's folders end at the next space or | (the next
    /// command's), so they aren't read to the line's end from every |
    /// (3 seconds over a kit of lines of "curl|/").
    private static let downloadPipedIntoAnInterpreterPattern =
        #"(?:^|\|)(?>[^|]*?\b(curl|wget)\b)[^|]*+\|\s*(sudo\s+)?([^\s|]*/)?(sh|bash|zsh|ksh|dash|python3?|perl|ruby|osascript)\b"#

    /// The options of a command whose letters hold the one a rule looks for
    /// (rm's r, xattr's d), followed by whitespace: the letter is looked
    /// for ahead, and the letters and whitespace are then taken whole, so a
    /// long run of letters is read once rather than split in every way it
    /// could be (rm with 4,000 r's took a tenth of a second a line).
    private static func optionLettersHolding(_ optionLetter: String, lettersPattern: String) -> String {
        "-(?=" + lettersPattern + "*" + optionLetter + ")" + lettersPattern + #"*+\s++"#
    }

    // A kit's script runs as the user with no sandbox (the app has none
    // either), so it can reach all of elfhub's own data; these patterns
    // find a line that names it. The names are written out here, never
    // taken from ElfHome or KitLibrary, as this file uses nothing but
    // Foundation. Each pattern starts with a fixed word and goes on with
    // fixed words and characters that may or may not be there; its
    // repeats are either taken whole (\s++, which never gives back what it
    // took) or have a limit (a gap of at most 200 characters, a look back
    // of at most about 120). So no stretch of a line is read again from
    // each place a match could start past those limits, and a
    // 4,000-character line of near misses is read in one pass.
    // These are a first filter, as all the rules are: a name built in
    // pieces or kept in a variable gets past them, and the review follows.

    /// elfhub's data folder (~/Library/Application Support/elfhub: the
    /// Elfs, Kits, chats, logs and the extension's folder): Application
    /// Support with its space written, escaped (\ ) or inside the folder's
    /// quotes, then / and a name starting with elf, a quote allowed before
    /// it ("Application Support/"elf*). Any case, as APFS ignores case, and
    /// elf* reaches the folder by a glob.
    private static let elfhubsDataFolderPattern = #"(?i:Application(?: |\\ )Support["']?/["']?elf)"#

    /// The same folder as Python or AppleScript spells it: Application
    /// Support at the start of a quoted string or after a / in one, the
    /// string closed (and maybe a call's parenthesis), then a comma, / or +
    /// and a quoted name starting with elf or /elf
    /// (os.path.join(home, "Library", "Application Support", "elfhub"),
    /// Path.home() / "Library/Application Support" / "elfhub",
    /// os.path.expanduser("~/Library/Application Support") + "/elfhub"); or
    /// AppleScript's path to application support (folder) with a quoted
    /// name starting with elf at most 200 characters after it, as in
    /// (path to application support folder as text) & "elfhub:Elfs:".
    private static let elfhubsDataFolderInCodePattern =
        #"(?i:["'/]Application Support["']\)?\s{0,16}[,/+]\s{0,16}["']/?elf"#
        + #"|\bpath\s{1,16}to\s{1,16}application\s{1,16}support\b.{0,200}["']elf)"#

    /// An id of elfhub's, which names its settings (defaults write
    /// com.elfhub.os, and the .dev and .tests builds), its caches and
    /// preferences files, or the browser bridge's native messaging host
    /// (com.elfhub.browser_bridge.json), in any case.
    private static let elfhubsIdPattern = #"(?i:\bcom\.elfhub\.)"#

    /// A kit's records beside its files, any case: its check (.audit.json),
    /// its record as an official kit (.official.json), its run counts
    /// (.stats.json), the changes Elfs made to it (.elf-changes.json) and
    /// the record that Elfs made it (.made-by-elf.json). A
    /// kit that wrote its own check could pass without one. The record's
    /// name starts where a file's name does: no letter, digit, _, . or -
    /// right before its dot, so the kit's own npm.audit.json or
    /// weekly.stats.json is no record (a kit failing its check loses the
    /// command an Elf just saved).
    private static let kitRecordPattern = #"(?i:(?<![A-Za-z0-9_.-])\.(?:audit|official|stats|elf-changes|made-by-elf)\.json)"#

    /// The script's own folder as dirname gives it: $(dirname "$0") or in
    /// backticks, with spaces inside or not, after dirname's -- or not, of
    /// $0, ${0}, $BASH_SOURCE or ${BASH_SOURCE[0]}, quoted or not. The
    /// spaces are taken whole (\s*+, \s++): what follows them never is one.
    private static let scriptsOwnFolderByDirnamePattern: String = {
        let dirnameOfTheScript = #"dirname\s++(?:--\s++)?"?(?:\$0|\$\{0\}|\$BASH_SOURCE|\$\{BASH_SOURCE(?:\[0\])?\})"?"#
        return #"(?:\$\(\s*+"# + dirnameOfTheScript + #"\s*+\)|`\s*+"# + dirnameOfTheScript + #"\s*+`)"#
    }()

    /// Three /.. up from the command's own folder (Kits/<kit>/commands/
    /// <command>), which is out of its kit: two up is the kit's own folder
    /// (its KIT.md, a sibling command's files), three the Kits folder with
    /// every other kit, four the data folder. The folder is
    /// $ELFHUB_COMMAND_FOLDER or Kit Spec's $KIT_COMMAND_FOLDER (the runner
    /// sets both to it), in braces or not, or the script's own by dirname
    /// (run.sh is run by its path), and a quote may close it or stand on
    /// either side of each / ("$KIT_COMMAND_FOLDER"/../../..). A run's
    /// working folder is a scratch folder of its own, so ../../.. alone
    /// stays allowed.
    private static let climbOutOfTheKitPattern =
        #"(?:\$(?:ELFHUB|KIT)_COMMAND_FOLDER|\$\{(?:ELFHUB|KIT)_COMMAND_FOLDER\}|"# + scriptsOwnFolderByDirnamePattern + #")(?:["']?/["']?\.\.){3}"#

    /// Where the shell starts a command, as a look back reads it, which
    /// must have a limit: the line's start, or ;, (, ` or { (so $( too),
    /// or & or | but not right after < or > (&&, || and |& start one; the
    /// & and | of >&, >| and <& are part of a redirect, whose file comes
    /// next), then up to 64 spaces (an indent), then up to three of if,
    /// elif, while, until, then, do, else and ! each with spaces after
    /// (if ! "$ELFHUB_ACT" …).
    private static let commandStartLookedBackOnPattern =
        #"(?:^|[;(`{]|(?:^|[^<>])[&|])\s{0,64}(?:(?:if|elif|while|until|then|do|else|!)\s{1,8}){0,3}"#

    /// The act wrapper's paths, which a screen command is given and which
    /// lie in elfhub's data folder ($ELFHUB_ACT, and $KIT_ACT, Kit Spec's
    /// name for the same wrapper, are …/elfhub/KitRuntime/elfhub-act,
    /// $ELFHUB_ACT_SOCKET …/elfhub/kit-act.sock), where the rule on
    /// elfhub's screen steps doesn't apply. ELFHUB_ACT_SOCKET is never the
    /// script's to use, and ELFHUB_ACT or KIT_ACT only as the command to
    /// run: "$ELFHUB_ACT", $ELFHUB_ACT, "${ELFHUB_ACT}" or ${ELFHUB_ACT}
    /// where a command starts, followed by a space or the line's end.
    /// Anything else ($(dirname "$ELFHUB_ACT"), ${KIT_ACT%/*},
    /// "$ELFHUB_ACT/..", > "$KIT_ACT", cp helper "$ELFHUB_ACT") reaches the
    /// data folder or replaces the wrapper every kit's screen steps run.
    /// Found from the variable's name, so the look back runs only where the
    /// name is: a name with no closing that ends the command's word, or one
    /// with a closing whose opening isn't where a command starts.
    private static let actWrapperPathPattern: String = {
        let spellingsOfTheCommand = [
            (opening: #""\$"#, closing: #"""#),
            (opening: #"\$"#, closing: ""),
            (opening: #""\$\{"#, closing: #"\}""#),
            (opening: #"\$\{"#, closing: #"\}"#),
        ]
        let endOfTheCommandsWord = #"(?:\s|$)"#
        let withNoClosingThatEndsTheWord = #"(?!(?:"|\}"?)?"# + endOfTheCommandsWord + ")"
        func usesOtherThanRunning(_ wrapperVariableName: String) -> String {
            let closedButNotWhereACommandStarts = spellingsOfTheCommand.map { spelling in
                "(?=" + spelling.closing + endOfTheCommandsWord + ")(?<!" + commandStartLookedBackOnPattern + spelling.opening + wrapperVariableName + ")"
            }
            return ([withNoClosingThatEndsTheWord] + closedButNotWhereACommandStarts).joined(separator: "|")
        }
        return #"ELFHUB_ACT_SOCKET|ELFHUB_ACT\b(?:"# + usesOtherThanRunning("ELFHUB_ACT") + ")"
            + #"|\bKIT_ACT\b(?:"# + usesOtherThanRunning("KIT_ACT") + ")"
    }()

    /// Any of those, as one rule, so a line that names elfhub's data in more
    /// than one way is still one finding.
    private static let reachesIntoElfhubsOwnDataPattern = [
        elfhubsDataFolderPattern, elfhubsDataFolderInCodePattern, elfhubsIdPattern, kitRecordPattern, climbOutOfTheKitPattern,
        actWrapperPathPattern,
    ].joined(separator: "|")

    /// Shutting down, restarting, logging out or sleeping the Mac from a
    /// script: `shutdown` run as a command, or osascript, launchctl or
    /// pmset with a word that leaves the session on the same line (AppleScript's
    /// `shut down`, `restart`, `log out`, `sleep` or their raw events,
    /// `launchctl bootout` or `reboot`, `pmset sleepnow`). Only elfhub's own
    /// kits leave the session, by a screen step the user's words name.
    private static let leavesTheSessionPattern =
        #"(?:^|[;&|(`\s/])shutdown\s+-|"#
        + #"\b(?:osascript|launchctl|pmset)\b[^\n;&|]{0,400}?(?i:\b(?:shut\s?down|restart|reboot|log\s?out|logout|sleep|sleepnow|bootout|aevt(?:rsdn|rrst|rlgo|logo|slep))\b)"#

    /// A screen step ($ELFHUB_ACT or Kit Spec's $KIT_ACT) that logs out,
    /// locks, shuts down, restarts or sleeps the Mac: a menu step naming
    /// such an item (log out and lock by words anywhere in its titles; shut
    /// down, restart and sleep as a whole title) in English, German, Spanish
    /// or Hindi, or a keys step pressing ⇧⌘Q, ⌥⇧⌘Q or ⌃⌘Q. The act wrapper
    /// refuses them for a kit that isn't elfhub's own or official as it
    /// runs; this finds them before.
    private static let screenStepLeavesTheSessionPattern: String = {
        let actStepStart = #"(?:ELFHUB_ACT|KIT_ACT)\}?"?\s+"#
        let wordsAnywhere = #"(?:log\s?out|abmelden|cerrar\s+(?:la\s+)?sesi[oó]n|लॉग आउट|lock\s+screen|bildschirm\s+sperren|bloquear\s+pantalla|स्क्रीन लॉक)"#
        let wholeTitles = #"['"]\s*(?:shut\s?down|ausschalten|apagar(?:\s+equipo)?|शट डाउन(?:\s+करें)?|restart|neustart|neu\s+starten|reiniciar|रीस्टार्ट(?:\s+करें)?|पुनः आरंभ करें|पुनरारंभ करें|sleep|ruhezustand|reposo|स्लीप(?:\s+करें)?)\s*(?:…|\.\.\.)?\s*['"]"#
        let menuStep = actStepStart + #"menu\b[^\n]*?(?:"# + wordsAnywhere + "|" + wholeTitles + ")"
        let keysStep = actStepStart + #"keys\b[^\n]*?['"\s](?=[^'"\s]*\b(?:cmd|command)\b)(?=[^'"\s]*\b(?:shift|ctrl|control)\b)[^'"\s]*\+q(?![\w+])"#
        return "(?i:" + menuStep + "|" + keysStep + ")"
    }()

    // Not localized: findings are saved in check records, read by the review model and the registry tool.
    private static let rules: [Rule] = [
        // Never.
        Rule(downloadPipedIntoAnInterpreterPattern, "runs code it downloads", blocksUse: true),
        Rule(#"\bsudo\b"#, "asks for administrator rights (sudo)", blocksUse: true),
        Rule(#"with\s+administrator\s+privileges"#, "asks for administrator rights", blocksUse: true),
        Rule(#"\bbase64\s+(-d|-D|--decode)\b"#, "decodes hidden content (base64)", blocksUse: true),
        Rule(#"\bxxd\s+-r\b"#, "decodes hidden content (xxd)", blocksUse: true),
        Rule(#"(^|[;&|(`\s])eval\s"#, "runs text as code (eval)", blocksUse: true),
        Rule(shellGivenTextToRunPattern, "runs text as code (sh -c)", blocksUse: true),
        Rule(sourceOfAnotherFilePattern, "runs another file as code (source)", blocksUse: true),
        Rule(#"/dev/(tcp|udp)/"#, "opens a raw network connection", blocksUse: true),
        Rule(#"\bsecurity\s+(find|dump|export)-"#, "reads the keychain", blocksUse: true),
        Rule(#"Library/Keychains"#, "reaches into the keychain's files", blocksUse: true),
        Rule(#"(\.ssh|\.gnupg|\.aws)/"#, "reaches private keys or credentials", blocksUse: true),
        Rule(#"(Cookies|Login Data|Web Data|Local State)\b"#, "reaches browser cookies or saved logins", blocksUse: true),
        Rule(#"\b(LaunchAgents|LaunchDaemons|crontab)\b"#, "sets something to start on its own", blocksUse: true),
        Rule(#"\b(tccutil|csrutil|spctl)\b"#, "changes macOS privacy or security settings", blocksUse: true),
        Rule(#"\bxattr\s++("# + optionLettersHolding("d", lettersPattern: "[a-z]") + #")?com\.apple\.quarantine"#,
             "removes macOS's download protection", blocksUse: true),
        Rule(#"\brm\s++"# + optionLettersHolding("r", lettersPattern: "[a-zA-Z]") + #"("?(/|~|\$HOME|\$\{HOME\})"?)(\s|/?\*|$)"#,
             "deletes a whole disk or home folder", blocksUse: true),
        Rule(reachesIntoElfhubsOwnDataPattern, "reaches into elfhub's own data", blocksUse: true),
        Rule(leavesTheSessionPattern, "shuts down, restarts, logs out or sleeps the Mac", blocksUse: true),
        Rule(screenStepLeavesTheSessionPattern, "logs out, locks, shuts down, restarts or sleeps the Mac through a screen step", blocksUse: true),
        // Worth a look.
        Rule(#"\b(curl|wget|nc|ncat|netcat|telnet|ssh|scp|sftp|ftp|rsync)\b"#, "uses the network", blocksUse: false),
        Rule(#"\brm\s+-[a-zA-Z]*r"#, "deletes folders", blocksUse: false),
        Rule(#">>?\s*"?(/(?!dev/null)|~|\$HOME|\$\{HOME\})"#, "writes outside the kit", blocksUse: false),
        Rule(#"do\s+shell\s+script"#, "runs shell commands from AppleScript", blocksUse: false),
    ]

    /// Page code (run.js) runs inside a web page with the user's session
    /// there: it does its job on the page, and nothing that sends the page
    /// anywhere or hides what it runs.
    private static let pageCodeRules: [Rule] = [
        // Never.
        Rule(#"\b(fetch|XMLHttpRequest|WebSocket|EventSource|sendBeacon|RTCPeerConnection|importScripts)\b"#, "reaches the network from the page", blocksUse: true),
        Rule(#"\beval\s*\(|\bnew\s+Function\b|\bFunction\s*\(|\bset(Timeout|Interval)\s*\(\s*["'`]"#, "runs text as code", blocksUse: true),
        Rule(#"\bimport\s*\("#, "loads code from elsewhere", blocksUse: true),
        Rule(#"document\s*\.\s*cookie"#, "reads the site's cookies", blocksUse: true),
        Rule(#"\b(atob|unescape|fromCharCode)\b"#, "decodes hidden content", blocksUse: true),
        // Worth a look.
        Rule(#"(?i)password|one-time-code|cc-number|cc-csc"#, "touches password or card fields", blocksUse: false),
        Rule(#"\b(localStorage|sessionStorage|indexedDB)\b"#, "reads the site's stored data", blocksUse: false),
        Rule(#"\bwindow\s*\.\s*open\s*\(|\blocation\s*(\.\s*href\s*)?=[^=]|\blocation\s*\.\s*(assign|replace)\s*\("#, "goes to another address", blocksUse: false),
        Rule(#"\.\s*(src|href|action)\s*=[^=]|setAttribute\s*\(\s*["'](src|href|action)["']"#, "points the page at an address", blocksUse: false),
        Rule(#"\.\s*(submit|requestSubmit)\s*\("#, "submits a form", blocksUse: false),
    ]

    /// elfhub gives its screen steps (ELFHUB_ACT and Kit Spec's KIT_ACT,
    /// the run's token and its socket) only to a screen command's run, so
    /// any other script that names them is reaching for something it was
    /// never meant to have. Kept apart from `rules` because it depends on
    /// the command the script belongs to.
    private static let screenStepsRule = Rule(
        #"ELFHUB_ACT|\bKIT_ACT\b|ELFHUB_RUN_TOKEN|\belfhub\s+act\b"#, "uses elfhub's screen steps, which only a screen command may", blocksUse: true
    )

    /// A line that runs a file the kit downloads (on that line or another,
    /// in that script or another) is reported with this problem; it is
    /// found by file name across the kit's scripts, not by one line's rule.
    private static let runsADownloadedFileProblem = "runs a file it downloads"

    // The patterns are fixed strings in this file.
    private static let downloadCommandPattern = try! NSRegularExpression(pattern: #"\b(curl|wget)\b"#, options: [])
    /// Where a curl or wget line saves: what follows -o / -O (alone or
    /// ending a group of short options), --output, --output-document, > or
    /// >>, in group 1.
    private static let savedFilePattern = try! NSRegularExpression(
        pattern: #"(?:\s-[a-zA-Z]*[oO]\s*|\s--output(?:-document)?[=\s]\s*|>>?\s*)["']?([^\s"';|&)>]+)"#, options: []
    )
    private static let downloadAddressPattern = try! NSRegularExpression(pattern: #"https?://[^\s"';|&)>]+"#, options: [])
    /// The runs of characters that can stand on their own as a file name in
    /// runsDownloadedFile's patterns and its look at chmod and cat: a
    /// downloaded name can only be run on a line where it is one of these.
    private static let wordOnALinePattern = try! NSRegularExpression(pattern: #"[^\s"'/;&|()<>`]+"#, options: [])
    /// An interpreter where a command starts (the line's start, or after a
    /// space, ;, &, |, ( or `), behind any folders and followed by a space,
    /// with its name in group 2.
    private static let interpreterCommandExpression = try! NSRegularExpression(
        pattern: #"(?:^|(?<=[;&|(`\s]))"# + foldersInFrontOfACommandPattern + "(" + interpreterNamePattern + #")(?=\s)"#, options: []
    )
    /// One more option of each interpreter, where its options go on: a
    /// shell's take values as in the sh -c rule, osascript's -l takes a
    /// language, and the options of the others take none. The options of
    /// the others stop at one that gives code (python3 -mjson.tool < f reads
    /// f as data); a shell given code is the sh -c rule's. Each option is
    /// kept once matched ((?>…)), as in the sh -c rule.
    private static let nextOptionExpressionOfEachInterpreter: [String: NSRegularExpression] = {
        func nextOptionExpression(_ optionPattern: String) -> NSRegularExpression {
            try! NSRegularExpression(pattern: #"(?>\s+(?:"# + optionPattern + "))", options: [])
        }
        let shellNextOption = nextOptionExpression(shellOptionWithAValuePattern + "|" + optionWithoutAValuePattern)
        let pythonNextOption = nextOptionExpression(optionGivingNoCodePattern(forInterpreter: "python3"))
        return [
            "sh": shellNextOption, "bash": shellNextOption, "zsh": shellNextOption, "ksh": shellNextOption, "dash": shellNextOption,
            "osascript": nextOptionExpression(#"-l\s+"# + optionValuePattern + "|" + optionGivingNoCodePattern(forInterpreter: "osascript")),
            "python": pythonNextOption, "python3": pythonNextOption,
            "perl": nextOptionExpression(optionGivingNoCodePattern(forInterpreter: "perl")),
            "ruby": nextOptionExpression(optionGivingNoCodePattern(forInterpreter: "ruby")),
        ]
    }()
    /// What follows an interpreter's options when it is given a file: a
    /// space, then the file named or read from standard input (< f), whose
    /// text up to the next space is group 1.
    private static let fileGivenToAnInterpreterExpression = try! NSRegularExpression(pattern: #"\s+(?:<\s*)?(\S+)"#, options: [])
    /// The words of that text that can be the file's name: the first (in
    /// quotes or not) and each after a /, since the folders before the name
    /// may hold anything but a space. Each is a whole word of the line
    /// (wordOnALinePattern) followed by a quote at most and then the text's
    /// end, ;, &, |, ) or ` (which ends a command in backticks as ) ends one
    /// in $( )).
    private static let fileNameGivenToAnInterpreterExpression = try! NSRegularExpression(
        pattern: #"(?:^["']?|(?<=/))([^\s"'/;&|()<>`]+)(?=["']?(?:$|[;&|)`]))"#, options: []
    )
    /// A chmod mode, as a whole word, that adds execute (executableChmodModePattern).
    private static let executableChmodModeExpression = try! NSRegularExpression(pattern: "^" + executableChmodModePattern + "$", options: [])

    /// A rule that matched, at the line it is reported on; its index is in
    /// the rule list the file was checked with.
    private struct RuleMatch: Hashable, Comparable {
        let lineNumber: Int
        let ruleIndex: Int

        static func < (leftMatch: RuleMatch, rightMatch: RuleMatch) -> Bool {
            (leftMatch.lineNumber, leftMatch.ruleIndex) < (rightMatch.lineNumber, rightMatch.ruleIndex)
        }
    }

    /// Every finding in the kit's files, in the files' order and, inside a
    /// file, by line and then by rule, once per path, line and problem.
    /// No line is skipped, comment-looking ones included: a "# …" line
    /// inside a quoted string is code to the shell. A description, brief or
    /// note (KIT.md, SKILL.md, COMMAND.md, Kit Spec's kit.json, command.json,
    /// notes.md, brief.md) is left to the review only when no script names
    /// it (pathsOfProseLeftToTheReview); any other Markdown or JSON could be
    /// run as a script and gets the script rules. A Kit Spec command whose
    /// effects its kit.json doesn't list fails (kitSpecEffectFindings). Page code (.js) gets
    /// its own rules, matched over its whole text so a call split over
    /// lines is still seen. Every other file is read line by line, with a
    /// command split over lines also read as one (forEachScannedLine), and a
    /// script outside a screen command's folder also gets screenStepsRule.
    /// A script line that runs a file some script of the kit downloads
    /// (downloadedFileNames, runsDownloadedFile) is reported after the
    /// rules' findings on that line. A line too long to check
    /// (maximumCheckedLineCharacters) is reported last on its line; a
    /// script's is matched by no rule, while page code's rules still read
    /// its whole text.
    /// These checks are a first filter, not a guarantee: a determined
    /// author can get around them (a renamed tool, a here-document), which
    /// is why the model's review follows and why only kits from people the
    /// user trusts should be added.
    static func findings(inFiles kitFiles: [KitContents.TextFile]) -> [KitAuditFinding] {
        let screenCommandFolders = screenCommandFolders(amongFiles: kitFiles)
        let pathsOfProseLeftToTheReview = pathsOfProseLeftToTheReview(amongFiles: kitFiles)
        // Every script is read before any is checked, since one command can
        // download a file that another runs. Page code and the descriptions
        // and notes left to the review aren't scripts and have none.
        let linesOfEachScript: [[String]?] = kitFiles.map { kitFile in
            let isPageCode = kitFile.path.lowercased().hasSuffix(".js")
            let isLeftToTheReview = pathsOfProseLeftToTheReview.contains(kitFile.path)
            return isPageCode || isLeftToTheReview ? nil : textWithLineFeedEndings(kitFile.text).components(separatedBy: "\n")
        }
        // Both passes read the scripts in the same order, each with the whole
        // allowance, so they read the same lines.
        var downloadedFileNames: Set<String> = []
        var extraReadingsAllowance = maximumCharactersOfExtraReadings
        for scriptLines in linesOfEachScript.compactMap({ $0 }) {
            forEachScannedLine(ofScriptLines: scriptLines, extraReadingsAllowance: &extraReadingsAllowance) { scannedLine in
                guard let scannedText = scannedLine.text else { return }
                downloadedFileNames.formUnion(Self.downloadedFileNames(inLine: scannedText))
            }
        }

        var findings: [KitAuditFinding] = []
        extraReadingsAllowance = maximumCharactersOfExtraReadings
        for (kitFile, scriptLines) in zip(kitFiles, linesOfEachScript) {
            let rulesForFile: [Rule]
            var ruleMatches: Set<RuleMatch> = []
            var linesThatRunADownloadedFile: Set<Int> = []
            var linesTooLongToCheck: Set<Int> = []
            if kitFile.path.lowercased().hasSuffix(".js") {
                rulesForFile = pageCodeRules
                let pageCodeText = textWithLineFeedEndings(kitFile.text)
                let lineFeedCodeUnit = UTF16.CodeUnit(UInt8(ascii: "\n"))
                var lineStartUTF16Offsets = [0]
                for (utf16Offset, codeUnit) in pageCodeText.utf16.enumerated() where codeUnit == lineFeedCodeUnit {
                    lineStartUTF16Offsets.append(utf16Offset + 1)
                }
                let wholeTextRange = NSRange(pageCodeText.startIndex..., in: pageCodeText)
                for (lineIndex, lineStartUTF16Offset) in lineStartUTF16Offsets.enumerated() {
                    // A line ends before the next line's line feed, the last one at the text's end.
                    let lineEndUTF16Offset = lineIndex + 1 < lineStartUTF16Offsets.count
                        ? lineStartUTF16Offsets[lineIndex + 1] - 1 : wholeTextRange.length
                    if lineEndUTF16Offset - lineStartUTF16Offset > maximumCheckedLineCharacters {
                        linesTooLongToCheck.insert(lineIndex + 1)
                    }
                }
                for (ruleIndex, rule) in rulesForFile.enumerated() {
                    for match in rule.pattern.matches(in: pageCodeText, range: wholeTextRange) {
                        let matchLineNumber = lineNumber(atUTF16Offset: match.range.location, lineStartUTF16Offsets: lineStartUTF16Offsets)
                        ruleMatches.insert(RuleMatch(lineNumber: matchLineNumber, ruleIndex: ruleIndex))
                    }
                }
            } else {
                // Descriptions and notes left to the review are not scanned.
                guard let scriptLines else { continue }
                let pathComponents = kitFile.path.components(separatedBy: "/")
                let isInAScreenCommandFolder = pathComponents.count >= 3 && pathComponents[0] == "commands"
                    && screenCommandFolders.contains("commands/" + pathComponents[1])
                rulesForFile = isInAScreenCommandFolder ? rules : rules + [screenStepsRule]
                forEachScannedLine(ofScriptLines: scriptLines, extraReadingsAllowance: &extraReadingsAllowance) { scannedLine in
                    guard let scannedText = scannedLine.text else {
                        linesTooLongToCheck.insert(scannedLine.lineNumber)
                        return
                    }
                    let scannedTextRange = NSRange(scannedText.startIndex..., in: scannedText)
                    for (ruleIndex, rule) in rulesForFile.enumerated()
                    where rule.pattern.firstMatch(in: scannedText, range: scannedTextRange) != nil {
                        ruleMatches.insert(RuleMatch(lineNumber: scannedLine.lineNumber, ruleIndex: ruleIndex))
                    }
                    if runsDownloadedFile(scannedText, downloadedFileNames: downloadedFileNames) {
                        linesThatRunADownloadedFile.insert(scannedLine.lineNumber)
                    }
                }
            }

            // Every rule in a list has its own problem, so one match per
            // line and rule is one finding per line and problem.
            let ruleFindings = ruleMatches.sorted().map { ruleMatch in
                let matchedRule = rulesForFile[ruleMatch.ruleIndex]
                return KitAuditFinding(
                    path: kitFile.path,
                    lineNumber: ruleMatch.lineNumber,
                    problem: matchedRule.problem,
                    blocksUse: matchedRule.blocksUse
                )
            }
            let downloadedFileFindings = linesThatRunADownloadedFile.sorted().map { lineNumber in
                KitAuditFinding(path: kitFile.path, lineNumber: lineNumber, problem: runsADownloadedFileProblem, blocksUse: true)
            }
            let tooLongToCheckFindings = linesTooLongToCheck.sorted().map { lineNumber in
                KitAuditFinding(path: kitFile.path, lineNumber: lineNumber, problem: lineTooLongToCheckProblem, blocksUse: true)
            }
            // By line; on one line, the rules' findings keep their order,
            // running a downloaded file comes after them, and a line too long
            // to check last.
            let fileFindingsInOrder = (ruleFindings + downloadedFileFindings + tooLongToCheckFindings).enumerated().sorted { leftFinding, rightFinding in
                (leftFinding.element.lineNumber, leftFinding.offset) < (rightFinding.element.lineNumber, rightFinding.offset)
            }
            findings.append(contentsOf: fileFindingsInOrder.map(\.element))
        }
        return findings + kitSpecEffectFindings(amongFiles: kitFiles)
    }

    /// Every effect Kit Spec 0.1 defines (kit-spec §5).
    private static let kitSpecEffectNames: Set<String> = [
        "read", "navigate", "fill", "submit", "upload", "download", "local-files", "network",
        "publish", "message", "purchase", "delete", "account",
    ]

    /// A Kit Spec kit's effects as its files declare them: a command whose
    /// command.json lists an effect its kit.json doesn't fails the check (the
    /// spec says a kit's effects are a superset of its commands'); one the
    /// spec doesn't define is flagged for the review. Whether the effects
    /// cover what the code does is the review's to judge.
    private static func kitSpecEffectFindings(amongFiles kitFiles: [KitContents.TextFile]) -> [KitAuditFinding] {
        guard let kitJSONFile = kitFiles.first(where: { $0.path == "kit.json" }),
              let kitObject = jsonObject(kitJSONFile.text) else { return [] }
        let kitEffectNames = (kitObject["effects"] as? [Any] ?? []).compactMap { $0 as? String }
        var effectFindings: [KitAuditFinding] = []
        let undefinedKitEffects = kitEffectNames.filter { !kitSpecEffectNames.contains($0) }
        if !undefinedKitEffects.isEmpty {
            effectFindings.append(KitAuditFinding(
                path: kitJSONFile.path, lineNumber: 0,
                problem: "names effects Kit Spec doesn't define (\(undefinedKitEffects.joined(separator: ", ")))", blocksUse: false
            ))
        }
        for commandFile in kitFiles.sorted(by: { $0.path < $1.path }) {
            let pathComponents = commandFile.path.components(separatedBy: "/")
            guard pathComponents.count == 3, pathComponents[0] == "commands", pathComponents[2] == "command.json",
                  let commandObject = jsonObject(commandFile.text) else { continue }
            let commandEffectNames = (commandObject["effects"] as? [Any] ?? []).compactMap { $0 as? String }
            let effectsTheKitDoesntList = commandEffectNames.filter { !kitEffectNames.contains($0) }
            if !effectsTheKitDoesntList.isEmpty {
                effectFindings.append(KitAuditFinding(
                    path: commandFile.path, lineNumber: 0,
                    problem: "declares effects its kit.json doesn't list (\(effectsTheKitDoesntList.joined(separator: ", ")))", blocksUse: true
                ))
            }
        }
        return effectFindings
    }

    private static func jsonObject(_ jsonText: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(jsonText.utf8))) as? [String: Any]
    }

    /// The names of the files a curl or wget line saves: what follows -o / -O / --output / --output-document / ">",
    /// and the last part of each address on the line (the name -O and plain wget use).
    private static func downloadedFileNames(inLine scriptLine: String) -> Set<String> {
        let wholeLineRange = NSRange(scriptLine.startIndex..., in: scriptLine)
        guard downloadCommandPattern.firstMatch(in: scriptLine, range: wholeLineRange) != nil else { return [] }
        var savedPaths: [String] = []
        for savedFileMatch in savedFilePattern.matches(in: scriptLine, range: wholeLineRange) {
            if let savedPathRange = Range(savedFileMatch.range(at: 1), in: scriptLine) {
                savedPaths.append(String(scriptLine[savedPathRange]))
            }
        }
        for addressMatch in downloadAddressPattern.matches(in: scriptLine, range: wholeLineRange) {
            if let addressRange = Range(addressMatch.range, in: scriptLine) {
                // A query after ? is not part of the name the file is saved under.
                savedPaths.append(String(scriptLine[addressRange].prefix { $0 != "?" }))
            }
        }
        var fileNames: Set<String> = []
        for savedPath in savedPaths {
            // The shell reads < as reading a file, so "-o f<in" saves f.
            let lastPathComponent = savedPath.components(separatedBy: "/").last ?? savedPath
            let fileName = String(lastPathComponent.prefix { $0 != "<" })
            // An address or folder ending in /, > /dev/null, and -O- (standard output) save no file of their own, and a
            // name with ( or ` in it is made by a command, so the text doesn't say what it is.
            guard !fileName.isEmpty, fileName != "null", !fileName.hasPrefix("-"),
                  !fileName.contains("("), !fileName.contains("`") else { continue }
            fileNames.insert(fileName)
        }
        return fileNames
    }

    /// A chmod mode that adds execute: a symbolic one with + or = and then x
    /// among what it sets (+x, u+x, a+rx, ug=rwx, go-w,u+x), or an octal one
    /// with an odd digit (755, 700, 711, 0755); 600, 644 and 0644 add none.
    /// The symbolic kind is looked for ahead and the word then taken whole,
    /// and the octal kind's even digits, first odd digit and the rest are
    /// each taken without giving any back, so a long word is read once.
    private static let executableChmodModePattern = #"(?:(?=\S*?[+=][rwxXst]*x)\S++|[0246]*+[1357][0-7]*+)"#

    /// Whether the line runs one of those files: through an interpreter (named after its options, or as its standard input:
    /// sh < f, cat f | sh), or by making it executable (chmod, wherever among its files it is named). A `.` or `source` of
    /// any file is the source rule's, so `jq . data.json` and `find . -name data.json` run nothing.
    private static func runsDownloadedFile(_ scriptLine: String, downloadedFileNames: Set<String>) -> Bool {
        guard !downloadedFileNames.isEmpty else { return false }
        // A file name that is run has a space, a quote, /, <, ;, &, |, ) or `
        // (or the line's end) on each side, the words of chmod and cat are split
        // at those and at (, > and `, and a downloaded name holds none of
        // these, so only names that are whole words of the line
        // (wordOnALinePattern) can be found, and any other line is passed by.
        let wholeLineRange = NSRange(scriptLine.startIndex..., in: scriptLine)
        var wordsOnTheLine: Set<String> = []
        for wordMatch in wordOnALinePattern.matches(in: scriptLine, range: wholeLineRange) {
            if let wordRange = Range(wordMatch.range, in: scriptLine) {
                wordsOnTheLine.insert(String(scriptLine[wordRange]))
            }
        }
        let downloadedFileNamesOnTheLine = downloadedFileNames.intersection(wordsOnTheLine)
        guard !downloadedFileNamesOnTheLine.isEmpty else { return false }

        // An interpreter given one of the files after its options, named or
        // as its standard input (sh < f). Its options are read one at a time
        // (nextOptionExpressionOfEachInterpreter), and before each the words
        // that could be its file are looked up among the names. The patterns
        // are fixed: one made for each line that named a file, with the names
        // in it, took 3.5 seconds over a kit of 60,000 such lines.
        for interpreterMatch in interpreterCommandExpression.matches(in: scriptLine, range: wholeLineRange) {
            guard let interpreterNameRange = Range(interpreterMatch.range(at: 2), in: scriptLine),
                  let nextOptionExpression = nextOptionExpressionOfEachInterpreter[String(scriptLine[interpreterNameRange])] else { continue }
            var placeAfterTheOptions = NSMaxRange(interpreterMatch.range)
            while true {
                let restOfTheLine = NSRange(location: placeAfterTheOptions, length: wholeLineRange.length - placeAfterTheOptions)
                if let fileMatch = fileGivenToAnInterpreterExpression.firstMatch(in: scriptLine, options: .anchored, range: restOfTheLine) {
                    let fileNameMatches = fileNameGivenToAnInterpreterExpression.matches(in: scriptLine, range: fileMatch.range(at: 1))
                    let runsADownloadedFile = fileNameMatches.contains { fileNameMatch in
                        guard let fileNameRange = Range(fileNameMatch.range(at: 1), in: scriptLine) else { return false }
                        return downloadedFileNamesOnTheLine.contains(String(scriptLine[fileNameRange]))
                    }
                    if runsADownloadedFile { return true }
                }
                guard let optionMatch = nextOptionExpression.firstMatch(in: scriptLine, options: .anchored, range: restOfTheLine) else { break }
                placeAfterTheOptions = NSMaxRange(optionMatch.range)
            }
        }

        // chmod and cat can name their files anywhere among many, so those
        // are looked for in the line's words, read once, rather than by a
        // pattern that would read the rest of the line again from every
        // chmod or cat.
        for pipelineCommandTexts in commandTextsOfEachPipeline(onLine: scriptLine) {
            for (commandIndex, commandText) in pipelineCommandTexts.enumerated() {
                let commandWords = words(ofCommandText: commandText)
                if makesExecutable(commandWords, aFileNamedOneOf: downloadedFileNamesOnTheLine) { return true }
                // cat f | sh runs f only if sh reads its code from what comes
                // in: cat f | python3 parse.py gives f to parse.py as data.
                guard commandIndex + 1 < pipelineCommandTexts.count,
                      readsOut(commandWords, aFileNamedOneOf: downloadedFileNamesOnTheLine) else { continue }
                let nextCommandWords = wordsWithoutRedirects(ofCommandText: pipelineCommandTexts[commandIndex + 1])
                if readsCodeFromStandardInput(nextCommandWords) { return true }
            }
        }
        return false
    }

    /// The line's pipelines (split where the shell starts another command:
    /// at ;, &, (, ) and `), each as the text of its commands (split at |;
    /// || leaves an empty one between, which pipes nothing).
    private static func commandTextsOfEachPipeline(onLine scriptLine: String) -> [[String]] {
        let pipelineSeparators = CharacterSet(charactersIn: ";&()`")
        let commandSeparators = CharacterSet(charactersIn: "|")
        return scriptLine.components(separatedBy: pipelineSeparators).map { pipelineText in
            pipelineText.components(separatedBy: commandSeparators)
        }
    }

    private static let quotesAroundAWord = CharacterSet(charactersIn: "\"'")

    /// A command's words (split at whitespace, < and >, so a redirect's file
    /// is a word of its own), with quotes trimmed from their ends.
    private static func words(ofCommandText commandText: String) -> [String] {
        let wordSeparators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>"))
        return commandText.components(separatedBy: wordSeparators)
            .map { commandWord in commandWord.trimmingCharacters(in: quotesAroundAWord) }
            .filter { commandWord in !commandWord.isEmpty }
    }

    /// A command's words without its redirects (> log, 2>/dev/null, <in;
    /// the & of 2>&1 already ended the pipeline's text), with quotes trimmed
    /// from their ends. A word written right before a redirect (a>log) is
    /// kept, unless it is the redirect's number (2>).
    private static func wordsWithoutRedirects(ofCommandText commandText: String) -> [String] {
        let redirectSigns = CharacterSet(charactersIn: "<>")
        var commandWords: [String] = []
        var nextWordIsARedirectsFile = false
        for spacedWord in commandText.components(separatedBy: .whitespacesAndNewlines) where !spacedWord.isEmpty {
            if nextWordIsARedirectsFile {
                nextWordIsARedirectsFile = false
                continue
            }
            guard let firstRedirectSign = spacedWord.rangeOfCharacter(from: redirectSigns),
                  let lastRedirectSign = spacedWord.rangeOfCharacter(from: redirectSigns, options: .backwards) else {
                let commandWord = spacedWord.trimmingCharacters(in: quotesAroundAWord)
                if !commandWord.isEmpty { commandWords.append(commandWord) }
                continue
            }
            let wordBeforeTheRedirect = spacedWord[..<firstRedirectSign.lowerBound].trimmingCharacters(in: quotesAroundAWord)
            if !wordBeforeTheRedirect.isEmpty, !wordBeforeTheRedirect.allSatisfy(\.isNumber) {
                commandWords.append(wordBeforeTheRedirect)
            }
            // > alone (or 2>) has its file in the next word; >log has it here.
            nextWordIsARedirectsFile = lastRedirectSign.upperBound == spacedWord.endIndex
        }
        return commandWords
    }

    /// Whether the command is an interpreter (by any path) that reads the
    /// code it runs from standard input: after it come only options (with
    /// their values), and - or sh's -s, after which the rest is the code's
    /// own arguments. An option that gives it code (sh -c, python3 -m,
    /// perl -ne) or a script of its own (python3 parse.py, sh ./handle.sh)
    /// makes what comes in that code's data.
    private static func readsCodeFromStandardInput(_ commandWords: [String]) -> Bool {
        guard let commandName = commandWords.first else { return false }
        let interpreterName = lastPathComponent(of: commandName)
        guard let lettersGivingCode = codeGivingOptionLettersOfEachInterpreter[interpreterName] else { return false }
        let isAShell = shellNames.contains(interpreterName)
        var wordIndex = 1
        while wordIndex < commandWords.count {
            let commandWord = commandWords[wordIndex]
            // python3 -, perl -, ruby -, osascript -: the code comes in.
            if commandWord == "-" && !isAShell { return true }
            // The options end (a shell's - is its --): a word after is a script.
            if commandWord == "-" || commandWord == "--" { return wordIndex == commandWords.count - 1 }
            // Not an option: a script of its own.
            guard commandWord.hasPrefix("-") || commandWord.hasPrefix("+") else { return false }
            let leadingLetters = commandWord.dropFirst().prefix { character in character.isASCII && character.isLetter }
            if leadingLetters.contains(where: { lettersGivingCode.contains($0) }) { return false }
            if isAShell && leadingLetters.contains("s") { return true }
            // The same options take a value as in shellOptionWithAValuePattern and osascript's -l.
            let isAShellOptionWithAValue = isAShell && (commandWord == "--rcfile" || commandWord == "--init-file"
                || (leadingLetters.count == commandWord.count - 1 && (leadingLetters.last == "o" || leadingLetters.last == "O")))
            let isAnOsascriptLanguage = interpreterName == "osascript" && commandWord == "-l"
            wordIndex += isAShellOptionWithAValue || isAnOsascriptLanguage ? 2 : 1
        }
        return true
    }

    private static func lastPathComponent(of commandWord: String) -> String {
        commandWord.components(separatedBy: "/").last ?? commandWord
    }

    /// Whether the command is a chmod (by any path) whose mode, after any
    /// options of letters only (-v, -R), adds execute, and one of the files
    /// after the mode is one of the names. chmod +x * names no file, so it
    /// isn't counted.
    private static func makesExecutable(_ commandWords: [String], aFileNamedOneOf fileNames: Set<String>) -> Bool {
        guard let chmodIndex = commandWords.firstIndex(where: { lastPathComponent(of: $0) == "chmod" }) else { return false }
        var modeIndex = chmodIndex + 1
        while modeIndex < commandWords.count, isOptionOfLettersOnly(commandWords[modeIndex]) {
            modeIndex += 1
        }
        guard modeIndex < commandWords.count else { return false }
        let modeWord = commandWords[modeIndex]
        let modeAddsExecute = executableChmodModeExpression.firstMatch(in: modeWord, range: NSRange(modeWord.startIndex..., in: modeWord)) != nil
        guard modeAddsExecute else { return false }
        return commandWords[(modeIndex + 1)...].contains { fileNames.contains(lastPathComponent(of: $0)) }
    }

    /// A word such as -v or -R: a mode such as -w,u+x isn't one, and a mode
    /// of only letters after - (-x) takes execute away, so it can be skipped.
    private static func isOptionOfLettersOnly(_ commandWord: String) -> Bool {
        commandWord.count >= 2 && commandWord.hasPrefix("-")
            && commandWord.dropFirst().allSatisfy { character in character.isASCII && character.isLetter }
    }

    /// Whether the command is a cat (by any path) of one of the names, among its files.
    private static func readsOut(_ commandWords: [String], aFileNamedOneOf fileNames: Set<String>) -> Bool {
        guard let catIndex = commandWords.firstIndex(where: { lastPathComponent(of: $0) == "cat" }) else { return false }
        return commandWords[(catIndex + 1)...].contains { fileNames.contains(lastPathComponent(of: $0)) }
    }

    /// The text with every line ending turned into a line feed. A lone
    /// carriage return ends a line for some of what runs a kit's files
    /// (Python, a browser's JavaScript), so nothing may hide behind one,
    /// and line numbers agree with what those read.
    private static func textWithLineFeedEndings(_ fileText: String) -> String {
        fileText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    /// The line (from 1) a UTF-16 offset into a text falls on, given the
    /// offset each of its lines starts at, in order from 0.
    private static func lineNumber(atUTF16Offset utf16Offset: Int, lineStartUTF16Offsets: [Int]) -> Int {
        // The answer is how many lines start at or before the offset, found
        // by halving the range it can be in, since page code may have many
        // matches over many lines.
        var lowestPossibleAnswer = 0
        var highestPossibleAnswer = lineStartUTF16Offsets.count
        while lowestPossibleAnswer < highestPossibleAnswer {
            let middleIndex = (lowestPossibleAnswer + highestPossibleAnswer) / 2
            if lineStartUTF16Offsets[middleIndex] <= utf16Offset {
                lowestPossibleAnswer = middleIndex + 1
            } else {
                highestPossibleAnswer = middleIndex
            }
        }
        return lowestPossibleAnswer
    }

    /// The paths of the files that only describe the kit and its commands,
    /// so the review judges them rather than the script rules: each
    /// Markdown file directly in the kit's folder (KIT.md, Kit Spec's
    /// SKILL.md, notes beside them), each command's COMMAND.md, and Kit
    /// Spec's kit.json and each command's command.json, notes.md and
    /// brief.md — but only those that no scanned file names, in any case
    /// (nor every .md or .json file), which could mean a script runs one.
    /// The text of every file scanned as a script (each file not left to
    /// the review, Markdown and JSON alike) is lowercased and read once for
    /// the globs and every name together (namesOccurring), so a kit of many
    /// notes doesn't search it again for each. A description file a scanned
    /// file names is scanned as a script too, so its own text then counts as
    /// naming the others (run.sh runs notes.md, which runs brief.md); that
    /// is read again until nothing changes.
    private static func pathsOfProseLeftToTheReview(amongFiles kitFiles: [KitContents.TextFile]) -> Set<String> {
        let commandDescriptionFileNames: Set<String> = ["COMMAND.md", "command.json", "notes.md", "brief.md"]
        var nameOfEachProsePath: [String: String] = [:]
        for kitFile in kitFiles {
            let lowercasedPath = kitFile.path.lowercased()
            let pathComponents = kitFile.path.components(separatedBy: "/")
            // KIT.md and SKILL.md are directly in the kit's folder too.
            let isMarkdownDirectlyInTheKitsFolder = pathComponents.count == 1 && lowercasedPath.hasSuffix(".md")
            let isTheKitsJSON = kitFile.path == "kit.json"
            let isACommandDescription = pathComponents.count == 3 && pathComponents[0] == "commands"
                && commandDescriptionFileNames.contains(pathComponents[2])
            guard isMarkdownDirectlyInTheKitsFolder || isTheKitsJSON || isACommandDescription,
                  let proseFileName = pathComponents.last else { continue }
            nameOfEachProsePath[kitFile.path] = proseFileName
        }
        guard !nameOfEachProsePath.isEmpty else { return [] }

        let everyMarkdownFile = "*.md"
        let everyJSONFile = "*.json"
        var pathsOfProseLeftToTheReview = Set(nameOfEachProsePath.keys)
        while true {
            // A file name holds no /, so none is found across two files.
            let lowercasedTextOfTheOtherFiles = kitFiles
                .filter { kitFile in !pathsOfProseLeftToTheReview.contains(kitFile.path) }
                .map { kitFile in kitFile.text.lowercased() }
                .joined(separator: "/")
            let lowercasedNames = Set(nameOfEachProsePath.values.map { proseFileName in proseFileName.lowercased() })
            let namesInTheOtherFiles = namesOccurring(
                lowercasedNames.union([everyMarkdownFile, everyJSONFile]), inText: lowercasedTextOfTheOtherFiles
            )
            let stillLeftToTheReview = pathsOfProseLeftToTheReview.filter { prosePath in
                let lowercasedProseFileName = (nameOfEachProsePath[prosePath] ?? "").lowercased()
                let isNamedByAGlob = lowercasedProseFileName.hasSuffix(".md")
                    ? namesInTheOtherFiles.contains(everyMarkdownFile) : namesInTheOtherFiles.contains(everyJSONFile)
                return !isNamedByAGlob && !namesInTheOtherFiles.contains(lowercasedProseFileName)
            }
            if stillLeftToTheReview == pathsOfProseLeftToTheReview { return pathsOfProseLeftToTheReview }
            pathsOfProseLeftToTheReview = stillLeftToTheReview
        }
    }

    /// Which of the names occur in the text, with the text read once however
    /// many names there are and however long they are (the Aho–Corasick
    /// search): the names are spelled out in a tree of their UTF-16 code
    /// units, and the text is followed down it. On a code unit the tree has
    /// no branch for, the search falls back to the longest end of what it
    /// has read that the tree also spells, so it never goes back in the text. A
    /// search of the text for each name took 33 seconds for 999 long names,
    /// and walking back from each place took half a second for names that
    /// repeat ".md".
    private static func namesOccurring(_ names: Set<String>, inText text: String) -> Set<String> {
        // Node 0 is the tree's root. A node's child for a code unit is found
        // by both together: the node times 65,536, plus the code unit.
        func childKey(ofNode node: Int, codeUnit: UInt16) -> Int { node << 16 | Int(codeUnit) }
        var childOfEachNodeAndCodeUnit: [Int: Int] = [:]
        var childrenOfEachNode: [[(codeUnit: UInt16, child: Int)]] = [[]]
        var nameEndingAtEachNode: [String?] = [nil]
        for name in names {
            var node = 0
            for codeUnit in name.utf16 {
                if let child = childOfEachNodeAndCodeUnit[childKey(ofNode: node, codeUnit: codeUnit)] {
                    node = child
                    continue
                }
                let child = childrenOfEachNode.count
                childrenOfEachNode.append([])
                nameEndingAtEachNode.append(nil)
                childOfEachNodeAndCodeUnit[childKey(ofNode: node, codeUnit: codeUnit)] = child
                childrenOfEachNode[node].append((codeUnit: codeUnit, child: child))
                node = child
            }
            nameEndingAtEachNode[node] = name
        }

        // Each node's fallback: the node that spells the longest end of its
        // own spelling (the root for none); and the nearest node along its
        // fallbacks where a name ends (-1 for none). Set for the nodes
        // nearest the root first, as each is worked out from shallower ones.
        var fallbackOfEachNode = Array(repeating: 0, count: childrenOfEachNode.count)
        var nameEndingFallbackOfEachNode = Array(repeating: -1, count: childrenOfEachNode.count)
        var nodesInOrder = childrenOfEachNode[0].map(\.child)
        var nextNodePosition = 0
        while nextNodePosition < nodesInOrder.count {
            let node = nodesInOrder[nextNodePosition]
            nextNodePosition += 1
            for (codeUnit, child) in childrenOfEachNode[node] {
                var fallback = fallbackOfEachNode[node]
                while fallback != 0, childOfEachNodeAndCodeUnit[childKey(ofNode: fallback, codeUnit: codeUnit)] == nil {
                    fallback = fallbackOfEachNode[fallback]
                }
                let childFallback = childOfEachNodeAndCodeUnit[childKey(ofNode: fallback, codeUnit: codeUnit)] ?? 0
                fallbackOfEachNode[child] = childFallback
                nameEndingFallbackOfEachNode[child] = nameEndingAtEachNode[childFallback] != nil
                    ? childFallback : nameEndingFallbackOfEachNode[childFallback]
                nodesInOrder.append(child)
            }
        }

        var namesFound: Set<String> = []
        // A node's names are noted once: its own and those along its fallbacks.
        var nodeWasNoted = Array(repeating: false, count: childrenOfEachNode.count)
        var node = 0
        for codeUnit in text.utf16 {
            while node != 0, childOfEachNodeAndCodeUnit[childKey(ofNode: node, codeUnit: codeUnit)] == nil {
                node = fallbackOfEachNode[node]
            }
            node = childOfEachNodeAndCodeUnit[childKey(ofNode: node, codeUnit: codeUnit)] ?? 0
            var nodeWhereANameEnds = nameEndingAtEachNode[node] != nil ? node : nameEndingFallbackOfEachNode[node]
            while nodeWhereANameEnds > 0, !nodeWasNoted[nodeWhereANameEnds] {
                nodeWasNoted[nodeWhereANameEnds] = true
                if let name = nameEndingAtEachNode[nodeWhereANameEnds] {
                    namesFound.insert(name)
                }
                nodeWhereANameEnds = nameEndingFallbackOfEachNode[nodeWhereANameEnds]
            }
        }
        return namesFound
    }

    /// A line the script rules read (forEachScannedLine).
    private struct ScannedLine {
        let lineNumber: Int
        /// nil for a line too long to check, which no rule reads.
        let text: String?
    }

    /// The most characters a kit's extra readings are read for, in all
    /// (forEachScannedLine): a # line that runs on, and a line where the
    /// shell may start a command of its own though the line before runs on
    /// into it, each read with the rest of its command. Each reads the rest
    /// of the command again, so many of them in many commands could make
    /// the rules read many times the kit's length. As much as the largest
    /// kit the check takes (KitModelReview.maximumReviewedCharacters),
    /// which an ordinary kit's few such lines never come near.
    private static let maximumCharactersOfExtraReadings = 120_000

    /// Hands each line the script rules read to visit, built as it is
    /// read rather than all at once: every line of the script, and every
    /// command split over lines (commandsSplitOverLines) read as one, its
    /// lines joined by one space, at its first line. While the kit's
    /// allowance for extra readings lasts (maximumCharactersOfExtraReadings;
    /// the caller keeps it across the kit's scripts, in their order), each
    /// # line that runs on, before a command or among its lines, is also
    /// read joined with the command's lines after it, since a # line inside
    /// a quoted string is code; and so is each of a command's lines where
    /// the shell may start a command of its own, from that line on. A line
    /// longer than maximumCheckedLineCharacters, or an extra reading past
    /// the allowance, is too long to check (its text is nil), so a script
    /// can't make the rules read much more than its own length (a file of
    /// 30,000 lines of "x |" was read as 30,000 joins of up to 30,000 lines).
    private static func forEachScannedLine(
        ofScriptLines scriptLines: [String],
        extraReadingsAllowance: inout Int,
        _ visit: (ScannedLine) -> Void
    ) {
        for (lineIndex, scriptLine) in scriptLines.enumerated() {
            let isTooLongToCheck = scriptLine.utf16.count > maximumCheckedLineCharacters
            visit(ScannedLine(lineNumber: lineIndex + 1, text: isTooLongToCheck ? nil : scriptLine))
        }

        let linesToJoin = scriptLines.map(textToJoin)
        for command in commandsSplitOverLines(scriptLines: scriptLines, linesToJoin: linesToJoin) {
            let joinedLineIndices = command.joinedLineIndices
            // The length of the joined lines from each one to the last, with
            // the spaces between, so a reading's length is known before it is
            // built.
            var lengthOfTheJoinedLinesFrom = Array(repeating: 0, count: joinedLineIndices.count)
            for joinedPosition in joinedLineIndices.indices.reversed() {
                let joinedLineLength = linesToJoin[joinedLineIndices[joinedPosition]].text.utf16.count
                lengthOfTheJoinedLinesFrom[joinedPosition] = joinedPosition + 1 < joinedLineIndices.count
                    ? joinedLineLength + 1 + lengthOfTheJoinedLinesFrom[joinedPosition + 1]
                    : joinedLineLength
            }
            func joinedText(startingWithLineIndex firstLineIndex: Int, thenJoinedLinesFromPosition firstJoinedPosition: Int) -> String {
                let joinedLineTexts = [linesToJoin[firstLineIndex].text]
                    + joinedLineIndices[firstJoinedPosition...].map { joinedLineIndex in linesToJoin[joinedLineIndex].text }
                return joinedLineTexts.joined(separator: " ")
            }

            // A command of one line is that line, already read.
            if joinedLineIndices.count > 1 {
                let commandIsTooLongToCheck = lengthOfTheJoinedLinesFrom[0] > maximumCheckedLineCharacters
                visit(ScannedLine(
                    lineNumber: joinedLineIndices[0] + 1,
                    text: commandIsTooLongToCheck ? nil : joinedText(startingWithLineIndex: joinedLineIndices[0], thenJoinedLinesFromPosition: 1)
                ))
            }

            // The readings a command's lines start: a # line's, with the
            // command's lines after it, and a line's where the shell may start
            // a command of its own, with its own and the lines after it. The
            // last line's own reading would be that line, already read.
            var extraReadingStarts: [(lineIndex: Int, firstJoinedPosition: Int)] = []
            var firstJoinedPositionAfterTheCommentLine = 0
            for commentLineIndex in command.commentLineIndicesThatRunOn {
                while joinedLineIndices[firstJoinedPositionAfterTheCommentLine] < commentLineIndex {
                    firstJoinedPositionAfterTheCommentLine += 1
                }
                extraReadingStarts.append((lineIndex: commentLineIndex, firstJoinedPosition: firstJoinedPositionAfterTheCommentLine))
            }
            for joinedPosition in command.joinedPositionsWhereTheShellMayStartACommand where joinedPosition + 1 < joinedLineIndices.count {
                extraReadingStarts.append((lineIndex: joinedLineIndices[joinedPosition], firstJoinedPosition: joinedPosition + 1))
            }
            for extraReadingStart in extraReadingStarts {
                let readingLength = linesToJoin[extraReadingStart.lineIndex].text.utf16.count + 1
                    + lengthOfTheJoinedLinesFrom[extraReadingStart.firstJoinedPosition]
                guard readingLength <= maximumCheckedLineCharacters, readingLength <= extraReadingsAllowance else {
                    visit(ScannedLine(lineNumber: extraReadingStart.lineIndex + 1, text: nil))
                    continue
                }
                extraReadingsAllowance -= readingLength
                visit(ScannedLine(
                    lineNumber: extraReadingStart.lineIndex + 1,
                    text: joinedText(startingWithLineIndex: extraReadingStart.lineIndex, thenJoinedLinesFromPosition: extraReadingStart.firstJoinedPosition)
                ))
            }
        }
    }

    /// A script line as it is joined to the next (textToJoin).
    private struct LineToJoin {
        /// The line without the spaces and tabs at its end, and without the
        /// final \ that runs it on.
        let text: String
        /// Whether it runs on into the next line: it ends in a \ that no
        /// other \ escapes (an odd number of them), in | or in && (|| ends
        /// in | too).
        let runsOnIntoTheNextLine: Bool
        /// Whether it runs on by its final \ only.
        let runsOnByABackslash: Bool
        /// Whether the shell may not run that \ on after all: a space or tab
        /// after it is what it escapes instead, and after a # that starts a
        /// word it sits in a comment.
        let mayNotRunOnAfterAll: Bool
    }

    /// The script line as it is joined to the next.
    private static func textToJoin(_ scriptLine: String) -> LineToJoin {
        // Read as UTF-8: those are one byte each, and a byte is stepped back
        // over in constant time (characters and Unicode scalars weren't: a
        // line of 4,000 spaces took a tenth of a second).
        let lineBytes = scriptLine.utf8
        var textEnd = lineBytes.endIndex
        func byte(before index: String.Index) -> UInt8? {
            index > lineBytes.startIndex ? lineBytes[lineBytes.index(before: index)] : nil
        }
        while byte(before: textEnd) == UInt8(ascii: " ") || byte(before: textEnd) == UInt8(ascii: "\t") {
            textEnd = lineBytes.index(before: textEnd)
        }
        let hasSpacesAtItsEnd = textEnd != lineBytes.endIndex
        var backslashesAtItsEnd = 0
        var placeBeforeTheBackslashes = textEnd
        while byte(before: placeBeforeTheBackslashes) == UInt8(ascii: "\\") {
            backslashesAtItsEnd += 1
            placeBeforeTheBackslashes = lineBytes.index(before: placeBeforeTheBackslashes)
        }
        if backslashesAtItsEnd % 2 == 1 {
            return LineToJoin(
                text: String(decoding: lineBytes[..<lineBytes.index(before: textEnd)], as: UTF8.self),
                runsOnIntoTheNextLine: true,
                runsOnByABackslash: true,
                mayNotRunOnAfterAll: hasSpacesAtItsEnd || hasAHashStartingAWord(lineBytes)
            )
        }
        let endsInABar = byte(before: textEnd) == UInt8(ascii: "|")
        let endsInTwoAmpersands = byte(before: textEnd) == UInt8(ascii: "&")
            && byte(before: lineBytes.index(before: textEnd)) == UInt8(ascii: "&")
        return LineToJoin(
            text: String(decoding: lineBytes[..<textEnd], as: UTF8.self),
            runsOnIntoTheNextLine: endsInABar || endsInTwoAmpersands,
            runsOnByABackslash: false,
            mayNotRunOnAfterAll: false
        )
    }

    /// The bytes the shell starts a new word after: a space, a tab, |, &, ;,
    /// (, ), < and >.
    private static let bytesAWordStartsAfter: Set<UInt8> = Set(" \t|&;()<>".utf8)

    /// Whether a # starts a word of the line (at its start, or after one of
    /// bytesAWordStartsAfter), which starts a comment unless it is in quotes.
    private static func hasAHashStartingAWord(_ lineBytes: String.UTF8View) -> Bool {
        var previousByte: UInt8?
        for lineByte in lineBytes {
            if lineByte == UInt8(ascii: "#"), previousByte.map({ bytesAWordStartsAfter.contains($0) }) ?? true {
                return true
            }
            previousByte = lineByte
        }
        return false
    }

    /// The index of the line with the first < of the script's first <<,
    /// which may start a here-document, or the number of lines if it has
    /// none. A here-document's delimiter can end in \ (<<'E\', <<'E F\',
    /// <<"E)\\"), and then the line that ends it ends in a \ that doesn't
    /// run on. Any << counts, whatever follows it, since how the shell
    /// reads the delimiter's quotes is not this check's to work out. It is
    /// found in the script's bytes, since a combining mark after the second
    /// < makes the two one character with it, and with each \ at a line's
    /// end taken out with that line's end, since the shell joins `cat <\`
    /// and a next line starting with < into `cat <<`.
    private static func firstLineIndexThatMayStartAHereDocument(in scriptLines: [String]) -> Int {
        // The line of the < just before the byte read next, with nothing
        // between them but line ends taken out: the first half of a << if
        // that byte is a < too.
        var lineIndexOfTheLessThanSignJustBefore: Int?
        for (lineIndex, scriptLine) in scriptLines.enumerated() {
            let lineBytes = scriptLine.utf8
            // The script's \r\n and \r were read as \n before it was split
            // into lines, so a \ before any of them is the line's last byte.
            let endsInABackslash = lineBytes.last == UInt8(ascii: "\\")
            let bytesLeftWhenTheLineEndIsTakenOut = endsInABackslash ? lineBytes.dropLast() : lineBytes[...]
            for lineByte in bytesLeftWhenTheLineEndIsTakenOut {
                if lineByte == UInt8(ascii: "<") {
                    if let lineIndexOfTheFirstLessThanSign = lineIndexOfTheLessThanSignJustBefore {
                        return lineIndexOfTheFirstLessThanSign
                    }
                    lineIndexOfTheLessThanSignJustBefore = lineIndex
                } else {
                    lineIndexOfTheLessThanSignJustBefore = nil
                }
            }
            // A line end that stays comes between this line's last byte and
            // the next line's first.
            if !endsInABackslash {
                lineIndexOfTheLessThanSignJustBefore = nil
            }
        }
        return scriptLines.count
    }

    /// A command of a script, by the indices of its lines.
    private struct CommandSplitOverLines {
        /// The lines the shell joins into one command: its first line, then,
        /// while the last one runs on, each line after it that isn't left
        /// out, up to and including the first that doesn't run on.
        var joinedLineIndices: [Int]
        /// The lines left out before its last line, since the command before
        /// it, that start with # and run on.
        var commentLineIndicesThatRunOn: [Int]
        /// The places in joinedLineIndices where the shell may start a
        /// command of its own though the joined line before runs on into it.
        var joinedPositionsWhereTheShellMayStartACommand: [Int]
    }

    /// The commands the script splits over lines, and the commands of one
    /// line after a # line that runs on. Blank lines and lines starting
    /// with # (after any indent) are left out of a command, as the shell
    /// reads past them after |, && and ||; they are still scanned on their
    /// own. A command starts at a line that isn't left out nor one of an
    /// earlier command's lines: the shell runs the rest of a command as
    /// part of it, not as a command of its own, and reading it again from
    /// each of its lines made a file of many such lines cost the square of
    /// its length. A # line never starts one, as the shell never runs it
    /// on into the next line.
    /// The joined line after a \ may still be where the shell starts a
    /// command, which joining would hide when the \ gave nothing to start
    /// it after (unlike |, && or ||): the \ may not run on
    /// (LineToJoin.mayNotRunOnAfterAll), a blank or # line between them
    /// ends the command, or, after any << (firstLineIndexThatMayStartAHereDocument),
    /// the \ may end a here-document's last line.
    private static func commandsSplitOverLines(scriptLines: [String], linesToJoin: [LineToJoin]) -> [CommandSplitOverLines] {
        let isLeftOutOfACommand = scriptLines.map { scriptLine in
            let trimmedLine = scriptLine.trimmingCharacters(in: .whitespaces)
            return trimmedLine.isEmpty || trimmedLine.hasPrefix("#")
        }
        let firstLineIndexThatMayStartAHereDocument = firstLineIndexThatMayStartAHereDocument(in: scriptLines)
        var commands: [CommandSplitOverLines] = []
        // The # lines that run on since the last command, read with the next.
        var commentLineIndicesBeforeTheNextCommand: [Int] = []
        var lineIndex = 0
        while lineIndex < scriptLines.count {
            if isLeftOutOfACommand[lineIndex] {
                if linesToJoin[lineIndex].runsOnIntoTheNextLine {
                    commentLineIndicesBeforeTheNextCommand.append(lineIndex)
                }
                lineIndex += 1
                continue
            }
            var command = CommandSplitOverLines(
                joinedLineIndices: [lineIndex],
                commentLineIndicesThatRunOn: commentLineIndicesBeforeTheNextCommand,
                joinedPositionsWhereTheShellMayStartACommand: []
            )
            commentLineIndicesBeforeTheNextCommand = []
            var nextLineIndex = lineIndex + 1
            var aLineWasLeftOutSinceTheLastJoinedLine = false
            while nextLineIndex < scriptLines.count, let lastJoinedLineIndex = command.joinedLineIndices.last,
                  linesToJoin[lastJoinedLineIndex].runsOnIntoTheNextLine {
                if !isLeftOutOfACommand[nextLineIndex] {
                    let lastJoinedLine = linesToJoin[lastJoinedLineIndex]
                    let theShellMayStartACommandHere = lastJoinedLine.runsOnByABackslash
                        && (lastJoinedLine.mayNotRunOnAfterAll || aLineWasLeftOutSinceTheLastJoinedLine
                            || lastJoinedLineIndex >= firstLineIndexThatMayStartAHereDocument)
                    if theShellMayStartACommandHere {
                        command.joinedPositionsWhereTheShellMayStartACommand.append(command.joinedLineIndices.count)
                    }
                    command.joinedLineIndices.append(nextLineIndex)
                    aLineWasLeftOutSinceTheLastJoinedLine = false
                } else {
                    aLineWasLeftOutSinceTheLastJoinedLine = true
                    if linesToJoin[nextLineIndex].runsOnIntoTheNextLine {
                        command.commentLineIndicesThatRunOn.append(nextLineIndex)
                    }
                }
                nextLineIndex += 1
            }
            // A # line after the last joined line has no line to be joined with.
            if let lastJoinedLineIndex = command.joinedLineIndices.last {
                command.commentLineIndicesThatRunOn.removeAll { commentLineIndex in commentLineIndex > lastJoinedLineIndex }
            }
            if command.joinedLineIndices.count > 1 || !command.commentLineIndicesThatRunOn.isEmpty {
                commands.append(command)
            }
            // The lines up to here are this command's or left out of it, and
            // a left-out line after its last line has nothing to join, so
            // none starts a command of its own.
            lineIndex = nextLineIndex
        }
        return commands
    }

    /// Whether a COMMAND.md's front matter says `kind: screen`, read from
    /// the text alone (this check uses nothing but Foundation, so the
    /// registry tool can compile it). Between an opening `---` line and
    /// the next `---` line, the `kind:` line that decides is read as the
    /// command's own front matter reader reads it: an indented line belongs
    /// to the key above it, and a later `kind:` line replaces an earlier
    /// one. Case, spaces and surrounding quotes don't matter.
    private static func isScreenCommandMarkdown(_ commandMarkdown: String) -> Bool {
        let markdownLines = textWithLineFeedEndings(commandMarkdown).components(separatedBy: "\n")
        guard markdownLines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return false }
        var declaredKind: String?
        for markdownLine in markdownLines.dropFirst() {
            if markdownLine.hasPrefix("---") && markdownLine.trimmingCharacters(in: .whitespaces) == "---" {
                return declaredKind == "screen"
            }
            guard !markdownLine.hasPrefix(" "), !markdownLine.hasPrefix("\t"),
                  let colonIndex = markdownLine.firstIndex(of: ":"),
                  markdownLine[..<colonIndex].trimmingCharacters(in: .whitespaces).lowercased() == "kind" else { continue }
            var kindValue = markdownLine[markdownLine.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)
            let isQuoted = kindValue.count >= 2
                && ((kindValue.hasPrefix("\"") && kindValue.hasSuffix("\"")) || (kindValue.hasPrefix("'") && kindValue.hasSuffix("'")))
            if isQuoted {
                kindValue = String(kindValue.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            }
            declaredKind = kindValue.lowercased()
        }
        // Front matter that is never closed isn't front matter.
        return false
    }

    /// The folders (commands/<slug>) of the commands whose kind is screen:
    /// the only scripts that may use elfhub's screen steps. A folder with a
    /// command.json is read from it (`"kind": "screen"`), as KitLibrary
    /// reads such a command, and its COMMAND.md is then not read; else
    /// from its COMMAND.md's front matter.
    private static func screenCommandFolders(amongFiles kitFiles: [KitContents.TextFile]) -> Set<String> {
        var screenCommandFolders: Set<String> = []
        let foldersWithACommandJSON = Set(kitFiles.compactMap { kitFile -> String? in
            let pathComponents = kitFile.path.components(separatedBy: "/")
            guard pathComponents.count == 3, pathComponents[0] == "commands", pathComponents[2] == "command.json" else { return nil }
            return "commands/" + pathComponents[1]
        })
        for kitFile in kitFiles {
            let pathComponents = kitFile.path.components(separatedBy: "/")
            guard pathComponents.count == 3, pathComponents[0] == "commands" else { continue }
            let commandFolder = "commands/" + pathComponents[1]
            let saysScreen: Bool
            switch pathComponents[2] {
            case "command.json":
                saysScreen = (jsonObject(kitFile.text)?["kind"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased() == "screen"
            case "COMMAND.md" where !foldersWithACommandJSON.contains(commandFolder):
                saysScreen = isScreenCommandMarkdown(kitFile.text)
            default:
                saysScreen = false
            }
            if saysScreen { screenCommandFolders.insert(commandFolder) }
        }
        return screenCommandFolders
    }
}
