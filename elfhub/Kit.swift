//
//  Kit.swift
//  elfhub
//
//  A kit is a package of commands for one domain (a browser, LinkedIn,
//  GitHub, Premiere Pro…), shared by every Elf. Elfs find kits the way they
//  find skills (an index in the prompt) and call a command the way they
//  call a tool (the one `kit` tool); the command runs outside the
//  conversation and reports back in a line, so the main conversation stays
//  small. Skills are what an Elf knows; kits are what it can just do.
//
//  On disk (KitLibrary is the only code that touches the Kits folder):
//    <kit>/KIT.md                          name, description, apps, sites,
//                                          version, author, source; body = notes
//    <kit>/commands/<command>/COMMAND.md   name, description, kind, inputs,
//                                          outputs, done_when, timeout, runs;
//                                          body = hints (an agent kind's brief)
//    <kit>/commands/<command>/run.sh       the code of terminal and screen kinds
//    <kit>/commands/<command>/run.js       the code of a page kind
//    <kit>/.stats.json                     run counts (KitCommandRunStats)
//    <kit>/.audit.json                     its check (KitAuditRecord)
//    <kit>/.made-by-elf.json               the record that Elfs made it
//  Both .md files use the skill frontmatter (SkillFrontmatterParser), so
//  they read like a SKILL.md. A kit written to Kit Spec 0.1 has kit.json,
//  SKILL.md and commands/<command>/command.json instead (KitSpecFormat);
//  where both are in a folder the spec's files win, and no kit on disk is
//  ever rewritten from one format to the other.
//
//  Five kinds: terminal (shell, osascript), page (JavaScript in a website
//  through the extension), screen (code driving app controls through
//  `elfhub act`), agent (a short-lived screen-agent run with a saved brief)
//  and chain (other commands in order, its `runs:` list). A page command
//  runs its run.js in the browser's tab through elfhub's extension
//  (KitPageCodeRunner), on one of its kit's sites, after opening its
//  `page:` address when it has one. A kit that isn't elfhub's own runs only
//  once it has passed its check (KitAudit).
//

import Foundation

nonisolated enum KitCommandKind: String, Codable, CaseIterable, Sendable {
    case terminal
    case page
    case screen
    case agent
    case chain

    /// Kinds whose run.sh KitCommandRunner runs with /bin/sh.
    var runsScript: Bool {
        self == .terminal || self == .screen
    }

    /// The file holding the command's code: run.sh for a shell script,
    /// run.js for page code; nil for kinds without code.
    var codeFileName: String? {
        switch self {
        case .terminal, .screen: return KitCommand.scriptFileName
        case .page: return KitCommand.pageScriptFileName
        case .agent, .chain: return nil
        }
    }

    /// Kinds that drive apps through Accessibility (screen steps, the
    /// screen agent). Page code runs through the extension instead.
    var needsAccessibility: Bool {
        self == .screen || self == .agent
    }

    // Not localized: also named to the model (kit repairs, the kit tool's saved activity).
    var displayName: String {
        switch self {
        case .terminal: return "Terminal"
        case .page: return "Web page"
        case .screen: return "Screen"
        case .agent: return "Agent"
        case .chain: return "Chain"
        }
    }

    /// Kinds that act on the user's screen: they need action mode when an
    /// Elf runs them.
    var actsOnScreen: Bool {
        self == .screen || self == .agent || self == .page
    }
}

/// Which files describe a kit or a command: elfhub's own KIT.md and
/// COMMAND.md (format 1), or Kit Spec's kit.json, SKILL.md and command.json
/// with the spec version the kit says it follows ("0.1").
nonisolated enum KitFormat: Equatable, Sendable {
    case elfhubFormat1
    case kitSpec(version: String)

    var isKitSpec: Bool {
        if case .kitSpec = self { return true }
        return false
    }
}

/// What a Kit Spec command says it does to the world (Kit Spec §5). The
/// check fails a kit whose code does more than its effects say; elfhub adds
/// what it finds in the code itself (KitEffectInference), and a command with
/// a high-impact effect asks on the approval card every run (KitCommandRunEffect).
nonisolated enum KitEffect: String, CaseIterable, Codable, Sendable {
    case read
    case navigate
    case fill
    case submit
    case upload
    case download
    case localFiles = "local-files"
    case network
    case publish
    case message
    case purchase
    case delete
    case account
}

/// The JSON type a Kit Spec input's value has; format-1 inputs are text.
nonisolated enum KitInputValueType: String, Equatable, Sendable {
    case string
    case number
    case integer
    case boolean
}

/// Where a kit came from. Only built-in kits are written by elfhub itself
/// (and refreshed at launch), and official ones come from elfhub's
/// registry (KitRegistry); Elfs never change either. KitLibrary decides it
/// from its own records (a built-in kit's name, .official.json,
/// .made-by-elf.json), never from what a kit's files say about themselves.
nonisolated enum KitSource: String, Codable, Sendable {
    case builtIn = "built-in"
    case official
    case thirdParty = "third-party"
    case madeByElf = "made-by-elf"

    /// Kept as elfhub shipped them or as the registry published them: Elfs
    /// save no commands into them and repair none of theirs.
    var isKeptAsPublished: Bool {
        self == .builtIn || self == .official
    }
}

/// One input a command takes, as `name: description` in COMMAND.md (inputs
/// whose description starts with "optional" may be left out), or a property
/// of a Kit Spec command's inputSchema (its `required` list says which
/// can't be left out, and its type how page code gets the value).
nonisolated struct KitCommandInput: Equatable, Sendable {
    var name: String
    var description: String
    /// A Kit Spec input's place in its schema's `required` list; nil for a
    /// format-1 input, whose description says it.
    var isRequiredBySchema: Bool? = nil
    var valueType: KitInputValueType = .string
    /// A Kit Spec input's schema `format` ("password", "date"…); nil for format 1.
    var declaredFormat: String? = nil

    /// A value the approval card shows masked: a Kit Spec input whose format
    /// says password or secret, or one named like a password, passcode,
    /// secret, token, API key, one-time code or PIN ("pin", "pin-code",
    /// "pin_number"; never "pin-a-post"). Kit Spec says kits must not ask for
    /// passwords; one that does is still never shown.
    var isSecret: Bool {
        if let declaredFormat, ["password", "secret"].contains(declaredFormat.lowercased()) { return true }
        let nameWords = name
            .replacingOccurrences(of: #"([a-z0-9])([A-Z])"#, with: "$1 $2", options: .regularExpression)
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
        let secretWords: Set<String> = ["password", "passwd", "passphrase", "passcode", "secret", "token", "apikey", "otp"]
        if !Set(nameWords).isDisjoint(with: secretWords) { return true }
        let joinedNameWords = " " + nameWords.joined(separator: " ") + " "
        if joinedNameWords.contains(" api key ") || joinedNameWords.contains(" one time code ") { return true }
        return [["pin"], ["pin", "code"], ["pin", "number"]].contains(nameWords)
    }

    var isOptional: Bool {
        if let isRequiredBySchema { return !isRequiredBySchema }
        return description.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("optional")
    }

    /// The variable Kit Spec names for the input (KIT_INPUT_FOLDER for
    /// "folder"), set beside elfhub's own for every kit.
    var kitSpecEnvironmentVariableName: String {
        "KIT_INPUT_" + nameForEnvironmentVariables
    }

    /// The environment variable the input reaches the script as:
    /// ELFHUB_INPUT_FOLDER for "folder".
    var environmentVariableName: String {
        "ELFHUB_INPUT_" + nameForEnvironmentVariables
    }

    /// The variable holding the same value percent-encoded for a place in a
    /// web address (`percentEncodedForAWebAddress`): ELFHUB_URLENCODED_INPUT_QUERY
    /// for "query". Its own prefix, so no input's name ("query-urlencoded")
    /// can be spelled the same as another input's encoded copy.
    var percentEncodedEnvironmentVariableName: String {
        "ELFHUB_URLENCODED_INPUT_" + nameForEnvironmentVariables
    }

    /// The name in capitals, every character that isn't an ASCII letter or
    /// digit made `_` ("full-name" → FULL_NAME).
    private var nameForEnvironmentVariables: String {
        String(name.uppercased().map { character -> Character in
            (character.isASCII && (character.isLetter || character.isNumber)) ? character : "_"
        })
    }

    /// ASCII letters, digits and -._~ (RFC 3986's unreserved characters).
    private static let charactersKeptInAWebAddress = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    /// The value with every UTF-8 byte but ASCII letters, digits and -._~
    /// as %XX, so wherever a recorded address puts it, it stays one query
    /// value or one path segment: an &, #, +, / or space in it can't add a
    /// query item, a fragment or a path segment.
    static func percentEncodedForAWebAddress(_ value: String) -> String {
        // Every Swift string is valid Unicode, so this never fails; nothing rather than the raw value if it did.
        value.addingPercentEncoding(withAllowedCharacters: charactersKeptInAWebAddress) ?? ""
    }
}

/// "chrome/load-extension": a kit's slug and one of its commands' slugs.
nonisolated struct KitCommandReference: Equatable, Hashable, Sendable, CustomStringConvertible {
    let kitSlug: String
    let commandSlug: String

    /// Reads "kit/command"; nil when either part isn't a slug.
    init?(_ referenceText: String) {
        let referenceParts = referenceText.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        guard referenceParts.count == 2 else { return nil }
        self.init(kitSlug: String(referenceParts[0]), commandSlug: String(referenceParts[1]))
    }

    init?(kitSlug: String, commandSlug: String) {
        guard Self.isSlug(kitSlug), Self.isSlug(commandSlug) else { return nil }
        self.kitSlug = kitSlug
        self.commandSlug = commandSlug
    }

    var description: String { "\(kitSlug)/\(commandSlug)" }

    /// Lowercase ASCII letters, digits and inner hyphens, at most 64
    /// characters: what `ElfSkill.slug(forName:)` makes, and never a path.
    static func isSlug(_ candidate: String) -> Bool {
        guard !candidate.isEmpty, candidate.count <= 64,
              candidate.first != "-", candidate.last != "-" else { return false }
        return candidate.allSatisfy { character in
            character.isASCII && (character.isLowercase || character.isNumber || character == "-")
        }
    }
}

/// One command a chain runs, as a line of its `runs:` list:
///   chrome/load-extension folder={folder} browser=Brave
/// Values are written without spaces; `{name}` stands for one of the
/// chain's own inputs (which may hold spaces). A step also gets every input
/// of the chain whose name matches one of its own.
nonisolated struct KitChainStep: Equatable, Sendable {
    var commandReference: KitCommandReference
    var inputValues: [String: String]

    /// The most commands one chain runs.
    static let maximumStepCount = 10

    /// A Kit Spec chain step (`{ "run": "kit/command", "inputs": {…} }`),
    /// whose values may hold spaces.
    init(commandReference: KitCommandReference, inputValues: [String: String]) {
        self.commandReference = commandReference
        self.inputValues = inputValues
    }

    /// One `runs:` line; nil when it doesn't start with "kit/command" or a
    /// value isn't `name=value`.
    init?(line runsLine: String) {
        let lineParts = runsLine.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let referenceText = lineParts.first, let commandReference = KitCommandReference(referenceText) else { return nil }
        var inputValues: [String: String] = [:]
        for valuePart in lineParts.dropFirst() {
            let nameAndValue = valuePart.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard nameAndValue.count == 2, KitCommandReference.isSlug(String(nameAndValue[0])) else { return nil }
            inputValues[String(nameAndValue[0])] = String(nameAndValue[1])
        }
        self.commandReference = commandReference
        self.inputValues = inputValues
    }

    var line: String {
        ([commandReference.description] + inputValues.keys.sorted().map { "\($0)=\(inputValues[$0] ?? "")" }).joined(separator: " ")
    }

    /// This step's inputs, given the chain's: its own values (with `{name}`
    /// filled in), and the chain's inputs it shares a name with.
    func resolvedInputs(chainInputs: [String: String], stepInputNames: [String]) -> [String: String] {
        var resolvedInputs: [String: String] = [:]
        for stepInputName in stepInputNames {
            if let chainValue = chainInputs[stepInputName] { resolvedInputs[stepInputName] = chainValue }
        }
        for (inputName, valueTemplate) in inputValues {
            var resolvedValue = valueTemplate
            for (chainInputName, chainValue) in chainInputs {
                resolvedValue = resolvedValue.replacingOccurrences(of: "{\(chainInputName)}", with: chainValue)
            }
            resolvedInputs[inputName] = resolvedValue
        }
        return resolvedInputs
    }
}

nonisolated struct KitCommand: Equatable, Sendable {
    static let fileName = "COMMAND.md"
    static let scriptFileName = "run.sh"
    static let pageScriptFileName = "run.js"
    static let defaultTimeoutInSeconds = 60
    static let maximumTimeoutInSeconds = 300

    var slug: String
    var name: String
    var description: String
    var kind: KitCommandKind
    var inputs: [KitCommandInput]
    var outputs: String
    var doneWhen: String
    var timeoutInSeconds: Int
    /// Hints for whoever runs it by hand, or an agent kind's brief.
    var body: String
    /// A page command's address, opened first (`page:`): `{name}` stands
    /// for an input. Empty: it runs on the page already in front.
    var pageAddress: String = ""
    /// A chain's commands, in order (its `runs:` list).
    var chainSteps: [KitChainStep] = []
    /// `runs:` lines that don't read as a step: a chain with any never runs
    /// (it would skip a step it was written to take).
    var unreadableChainLines: [String] = []
    /// COMMAND.md, or Kit Spec's command.json (with notes.md or brief.md).
    var format: KitFormat = .elfhubFormat1
    /// What a Kit Spec command says it does; none for a format-1 command.
    var effects: [KitEffect] = []
    /// A Kit Spec command's `site` (for a kit with several) and `app`.
    var siteHost: String = ""
    var applicationIdentifier: String = ""

    static let frontmatterKeys: Set<String> = ["name", "description", "kind", "inputs", "outputs", "done_when", "timeout", "runs", "page"]

    /// Reads a COMMAND.md; nil when its kind is missing or unknown (a
    /// command that can't say how it runs is never run).
    static func parse(slug: String, commandMarkdown: String) -> KitCommand? {
        let parsedFile = SkillFrontmatterParser.parse(commandMarkdown, keysToRead: frontmatterKeys)
        let frontmatterValues = parsedFile.frontmatterValues
        guard let kindText = frontmatterValues["kind"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let kind = KitCommandKind(rawValue: kindText) else { return nil }
        let frontmatterName = frontmatterValues["name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let declaredTimeout = frontmatterValues["timeout"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let runsLines = (frontmatterValues["runs"] ?? "")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return KitCommand(
            slug: slug,
            name: frontmatterName.isEmpty ? slug.replacingOccurrences(of: "-", with: " ") : frontmatterName,
            description: frontmatterValues["description"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            kind: kind,
            inputs: Self.inputs(fromFrontmatterValue: frontmatterValues["inputs"] ?? ""),
            outputs: frontmatterValues["outputs"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            doneWhen: frontmatterValues["done_when"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            timeoutInSeconds: min(max(declaredTimeout ?? defaultTimeoutInSeconds, 1), maximumTimeoutInSeconds),
            body: parsedFile.body,
            pageAddress: frontmatterValues["page"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            chainSteps: runsLines.compactMap(KitChainStep.init(line:)),
            unreadableChainLines: runsLines.filter { KitChainStep(line: $0) == nil }
        )
    }

    /// One `name: description` per line (a `|` block); names are slugs.
    static func inputs(fromFrontmatterValue inputsValue: String) -> [KitCommandInput] {
        inputsValue.components(separatedBy: "\n").compactMap { inputLine in
            let trimmedLine = inputLine.trimmingCharacters(in: .whitespaces)
            guard !trimmedLine.isEmpty else { return nil }
            // Keep empty parts: a line like ": text" then has an empty name (refused below) instead of
            // its description being promoted to the name, and ":" can't leave no parts to index.
            let lineParts = trimmedLine.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard let namePart = lineParts.first else { return nil }
            let inputName = String(namePart).trimmingCharacters(in: .whitespaces)
            guard KitCommandReference.isSlug(inputName) else { return nil }
            let inputDescription = lineParts.count > 1 ? String(lineParts[1]).trimmingCharacters(in: .whitespaces) : ""
            return KitCommandInput(name: inputName, description: inputDescription)
        }
    }

    var markdown: String {
        var markdownLines = [
            "---",
            "name: " + ElfSkill.frontmatterScalar(name),
            "description: " + ElfSkill.frontmatterBlockOrScalar(description),
            "kind: " + kind.rawValue,
        ]
        if !inputs.isEmpty {
            markdownLines.append("inputs: " + ElfSkill.frontmatterBlockOrScalar(
                inputs.map { "\($0.name): \($0.description)" }.joined(separator: "\n")
            ))
        }
        if !outputs.isEmpty { markdownLines.append("outputs: " + ElfSkill.frontmatterBlockOrScalar(outputs)) }
        if !doneWhen.isEmpty { markdownLines.append("done_when: " + ElfSkill.frontmatterBlockOrScalar(doneWhen)) }
        if !pageAddress.isEmpty { markdownLines.append("page: " + ElfSkill.frontmatterScalar(pageAddress)) }
        let runsLines = chainSteps.map(\.line) + unreadableChainLines
        if !runsLines.isEmpty {
            // Always a block, so a single step stays a list.
            markdownLines.append("runs: |")
            markdownLines += runsLines.map { "  " + $0 }
        }
        markdownLines.append("timeout: \(timeoutInSeconds)")
        markdownLines.append("---")
        markdownLines.append("")
        markdownLines.append(body.trimmingCharacters(in: .whitespacesAndNewlines))
        return markdownLines.joined(separator: "\n") + "\n"
    }

    /// "load-extension(folder, browser?)", as the prompt's index lists it.
    var signatureForIndex: String {
        let inputNames = inputs.map { $0.isOptional ? $0.name + "?" : $0.name }
        return "\(slug)(\(inputNames.joined(separator: ", ")))"
    }
}

nonisolated struct Kit: Equatable, Sendable {
    static let fileName = "KIT.md"
    static let commandsFolderName = "commands"
    static let currentFormatVersion = 1

    var slug: String
    var name: String
    var description: String
    /// The apps it works in, by bundle id: how a new command finds its kit.
    var applicationBundleIdentifiers: [String]
    /// The websites it works on, by host.
    var websiteHosts: [String]
    var version: String
    var author: String
    var source: KitSource
    var formatVersion: Int
    /// What anyone using the kit should know (KIT.md's body, or SKILL.md's).
    var notes: String
    var commands: [KitCommand]
    /// KIT.md, or Kit Spec's kit.json and SKILL.md.
    var format: KitFormat = .elfhubFormat1
    /// Every effect a Kit Spec kit says its commands have; none for format 1.
    var effects: [KitEffect] = []

    static let frontmatterKeys: Set<String> = ["name", "description", "apps", "sites", "version", "author", "source", "format_version"]

    static func parse(slug: String, kitMarkdown: String, commands: [KitCommand]) -> Kit {
        let parsedFile = SkillFrontmatterParser.parse(kitMarkdown, keysToRead: frontmatterKeys)
        let frontmatterValues = parsedFile.frontmatterValues
        let frontmatterName = frontmatterValues["name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Kit(
            slug: slug,
            name: frontmatterName.isEmpty ? slug.replacingOccurrences(of: "-", with: " ") : frontmatterName,
            description: frontmatterValues["description"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            applicationBundleIdentifiers: listValues(frontmatterValues["apps"]),
            websiteHosts: listValues(frontmatterValues["sites"]).map { $0.lowercased() },
            version: frontmatterValues["version"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            author: frontmatterValues["author"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            source: claimedSourceTheFileMayGive(frontmatterValues["source"]),
            formatVersion: frontmatterValues["format_version"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? currentFormatVersion,
            notes: parsedFile.body,
            commands: commands.sorted { $0.slug < $1.slug }
        )
    }

    /// A file can't say it is built in or official (KitLibrary decides that
    /// from elfhub's own records), so a KIT.md's `source:` line counts only
    /// when it says made-by-elf, as kits Elfs made before .made-by-elf.json
    /// was kept say — a label that grants nothing a third-party kit lacks.
    /// Anything else is third-party.
    private static func claimedSourceTheFileMayGive(_ sourceValue: String?) -> KitSource {
        let sourceText = sourceValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return sourceText == KitSource.madeByElf.rawValue ? .madeByElf : .thirdParty
    }

    /// Whether a KIT.md's `source:` line says built-in: only how
    /// `KitLibrary.installBuiltInKits` tells a folder it wrote from one at
    /// a built-in kit's name that it didn't, so it writes its shipped files
    /// over its own folder and leaves the other alone. Never trust: a
    /// built-in kit runs only while its files are exactly as shipped.
    static func markdownSaysBuiltIn(_ kitMarkdown: String) -> Bool {
        let frontmatterValues = SkillFrontmatterParser.parse(kitMarkdown, keysToRead: ["source"]).frontmatterValues
        return frontmatterValues["source"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == KitSource.builtIn.rawValue
    }

    /// "a, b, c" (or one per line) as a list.
    static func listValues(_ frontmatterValue: String?) -> [String] {
        (frontmatterValue ?? "")
            .components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    var markdown: String {
        var markdownLines = [
            "---",
            "name: " + ElfSkill.frontmatterScalar(name),
            "description: " + ElfSkill.frontmatterBlockOrScalar(description),
        ]
        if !applicationBundleIdentifiers.isEmpty {
            markdownLines.append("apps: " + ElfSkill.frontmatterScalar(applicationBundleIdentifiers.joined(separator: ", ")))
        }
        if !websiteHosts.isEmpty {
            markdownLines.append("sites: " + ElfSkill.frontmatterScalar(websiteHosts.joined(separator: ", ")))
        }
        if !version.isEmpty { markdownLines.append("version: " + ElfSkill.frontmatterScalar(version)) }
        if !author.isEmpty { markdownLines.append("author: " + ElfSkill.frontmatterScalar(author)) }
        markdownLines.append("source: " + source.rawValue)
        markdownLines.append("format_version: \(formatVersion)")
        markdownLines.append("---")
        markdownLines.append("")
        markdownLines.append(notes.trimmingCharacters(in: .whitespacesAndNewlines))
        return markdownLines.joined(separator: "\n") + "\n"
    }

    func command(withSlug commandSlug: String) -> KitCommand? {
        commands.first { $0.slug == commandSlug }
    }

    /// Why Elfs leave this kit as it is, or nil when they may change it.
    var reasonElfsDontChangeIt: String? {
        switch source {
        case .builtIn: return "the \(name) kit comes with elfhub, which keeps it as shipped, so Elfs don't change it."
        case .official: return "the \(name) kit is from elfhub's official registry, which keeps it as published, so Elfs don't change it."
        case .madeByElf:
            // Elfs write their own kits in whichever format the kit is in (Kit Spec for the ones they made since 0.3.0).
            return nil
        case .thirdParty:
            // A Kit Spec kit someone else wrote is theirs as published: Elfs save into their own kits instead.
            if format.isKitSpec {
                return "the \(name) kit is someone else's, written in the Kit Spec format, so Elfs don't change it."
            }
            return nil
        }
    }
}

/// How often each command of a kit ran, kept in the kit's .stats.json
/// (outside what an audit fingerprints, so counting never changes it).
nonisolated struct KitCommandRunStats: Codable, Equatable, Sendable {
    var successfulRuns = 0
    var failedRuns = 0
    var lastRunDate: Date?
    /// Where a page command's page opens, as a run with the page shown
    /// apart after one in the background showed (nil: not found out yet).
    /// Cleared when the command is saved again.
    var pagePlacementLesson: KitPagePlacementLesson?
    /// The SHA-256 of the command's code as an Elf's kept save wrote it (nil: no Elf wrote it).
    var elfWrittenCodeSHA256: String?
    /// The code that passed save_command's two-run completeness check: its runs aren't warned by the page's length.
    var completeListCodeSHA256: String?
    /// The code an automatic repair was already started for: one per version of the code.
    var automaticRepairStartedForCodeSHA256: String?
    /// The SHA-256 of a Kit Spec command's command.json as an Elf's kept save wrote it (nil: no Elf wrote it): a
    /// save replaces only a command.json that is still exactly that.
    var elfWrittenCommandJSONSHA256: String?

    /// A command is new until it has worked this many times.
    static let successfulRunsToBeProven = 3

    var isProven: Bool { successfulRuns >= Self.successfulRunsToBeProven }

    init(successfulRuns: Int = 0, failedRuns: Int = 0, lastRunDate: Date? = nil, pagePlacementLesson: KitPagePlacementLesson? = nil) {
        self.successfulRuns = successfulRuns
        self.failedRuns = failedRuns
        self.lastRunDate = lastRunDate
        self.pagePlacementLesson = pagePlacementLesson
    }

    private enum CodingKeys: String, CodingKey {
        case successfulRuns, failedRuns, lastRunDate, pagePlacementLesson, elfWrittenCodeSHA256
        case completeListCodeSHA256, automaticRepairStartedForCodeSHA256, elfWrittenCommandJSONSHA256
    }

    /// A lesson this version doesn't know (an earlier "needsFront") reads
    /// as none, so it's found out again — and never costs the run counts.
    /// A mark of the Elf's code that can't be read reads as none: the
    /// command then counts as written by hand.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        successfulRuns = try container.decodeIfPresent(Int.self, forKey: .successfulRuns) ?? 0
        failedRuns = try container.decodeIfPresent(Int.self, forKey: .failedRuns) ?? 0
        lastRunDate = try container.decodeIfPresent(Date.self, forKey: .lastRunDate)
        pagePlacementLesson = (try? container.decodeIfPresent(String.self, forKey: .pagePlacementLesson)).flatMap { $0.flatMap(KitPagePlacementLesson.init(rawValue:)) }
        elfWrittenCodeSHA256 = (try? container.decodeIfPresent(String.self, forKey: .elfWrittenCodeSHA256)) ?? nil
        completeListCodeSHA256 = (try? container.decodeIfPresent(String.self, forKey: .completeListCodeSHA256)) ?? nil
        automaticRepairStartedForCodeSHA256 = (try? container.decodeIfPresent(String.self, forKey: .automaticRepairStartedForCodeSHA256)) ?? nil
        elfWrittenCommandJSONSHA256 = (try? container.decodeIfPresent(String.self, forKey: .elfWrittenCommandJSONSHA256)) ?? nil
    }
}
