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
//                                          outputs, done_when, timeout; body =
//                                          hints (an agent kind's brief)
//    <kit>/commands/<command>/run.sh       the code, for kinds that run code
//    <kit>/.stats.json                     run counts (KitCommandRunStats)
//  Both .md files use the skill frontmatter (SkillFrontmatterParser), so
//  they read like a SKILL.md.
//
//  Five kinds: terminal (shell, osascript), page (JavaScript in a website
//  through the extension), screen (code driving app controls through
//  `elfhub act`), agent (a short-lived screen-agent run with a saved brief)
//  and chain (other commands in order). This version runs screen and
//  terminal commands; the others are recognised and handed to the screen
//  agent by the `kit` tool.
//

import Foundation

nonisolated enum KitCommandKind: String, Codable, CaseIterable, Sendable {
    case terminal
    case page
    case screen
    case agent
    case chain

    /// Kinds whose run.sh elfhub runs now (`KitCommandRunner`).
    var runsScriptInThisVersion: Bool {
        self == .terminal || self == .screen
    }

    /// Kinds that act on the user's screen: they need action mode when an
    /// Elf runs them.
    var actsOnScreen: Bool {
        self == .screen || self == .agent || self == .page
    }
}

/// Where a kit came from. Only built-in kits are written by elfhub itself
/// (and refreshed at launch); Elfs never change them.
nonisolated enum KitSource: String, Codable, Sendable {
    case builtIn = "built-in"
    case official
    case thirdParty = "third-party"
    case madeByElf = "made-by-elf"
}

/// One input a command takes, as `name: description` in COMMAND.md. Inputs
/// whose description starts with "optional" may be left out.
nonisolated struct KitCommandInput: Equatable, Sendable {
    var name: String
    var description: String

    var isOptional: Bool {
        description.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("optional")
    }

    /// The environment variable the input reaches the script as:
    /// ELFHUB_INPUT_FOLDER for "folder".
    var environmentVariableName: String {
        let uppercasedName = name.uppercased().map { character -> Character in
            (character.isASCII && (character.isLetter || character.isNumber)) ? character : "_"
        }
        return "ELFHUB_INPUT_" + String(uppercasedName)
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

nonisolated struct KitCommand: Equatable, Sendable {
    static let fileName = "COMMAND.md"
    static let scriptFileName = "run.sh"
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

    static let frontmatterKeys: Set<String> = ["name", "description", "kind", "inputs", "outputs", "done_when", "timeout"]

    /// Reads a COMMAND.md; nil when its kind is missing or unknown (a
    /// command that can't say how it runs is never run).
    static func parse(slug: String, commandMarkdown: String) -> KitCommand? {
        let parsedFile = SkillFrontmatterParser.parse(commandMarkdown, keysToRead: frontmatterKeys)
        let frontmatterValues = parsedFile.frontmatterValues
        guard let kindText = frontmatterValues["kind"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let kind = KitCommandKind(rawValue: kindText) else { return nil }
        let frontmatterName = frontmatterValues["name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let declaredTimeout = frontmatterValues["timeout"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        return KitCommand(
            slug: slug,
            name: frontmatterName.isEmpty ? slug.replacingOccurrences(of: "-", with: " ") : frontmatterName,
            description: frontmatterValues["description"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            kind: kind,
            inputs: Self.inputs(fromFrontmatterValue: frontmatterValues["inputs"] ?? ""),
            outputs: frontmatterValues["outputs"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            doneWhen: frontmatterValues["done_when"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            timeoutInSeconds: min(max(declaredTimeout ?? defaultTimeoutInSeconds, 1), maximumTimeoutInSeconds),
            body: parsedFile.body
        )
    }

    /// One `name: description` per line (a `|` block); names are slugs.
    static func inputs(fromFrontmatterValue inputsValue: String) -> [KitCommandInput] {
        inputsValue.components(separatedBy: "\n").compactMap { inputLine in
            let trimmedLine = inputLine.trimmingCharacters(in: .whitespaces)
            guard !trimmedLine.isEmpty else { return nil }
            let lineParts = trimmedLine.split(separator: ":", maxSplits: 1)
            let inputName = String(lineParts[0]).trimmingCharacters(in: .whitespaces)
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
    /// What anyone using the kit should know (KIT.md's body).
    var notes: String
    var commands: [KitCommand]

    static let frontmatterKeys: Set<String> = ["name", "description", "apps", "sites", "version", "author", "source", "format_version"]

    static func parse(slug: String, kitMarkdown: String, commands: [KitCommand]) -> Kit {
        let parsedFile = SkillFrontmatterParser.parse(kitMarkdown, keysToRead: frontmatterKeys)
        let frontmatterValues = parsedFile.frontmatterValues
        let frontmatterName = frontmatterValues["name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sourceText = frontmatterValues["source"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return Kit(
            slug: slug,
            name: frontmatterName.isEmpty ? slug.replacingOccurrences(of: "-", with: " ") : frontmatterName,
            description: frontmatterValues["description"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            applicationBundleIdentifiers: listValues(frontmatterValues["apps"]),
            websiteHosts: listValues(frontmatterValues["sites"]).map { $0.lowercased() },
            version: frontmatterValues["version"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            author: frontmatterValues["author"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            // A kit that doesn't say where it came from is treated as the
            // least trusted kind.
            source: KitSource(rawValue: sourceText) ?? .thirdParty,
            formatVersion: frontmatterValues["format_version"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? currentFormatVersion,
            notes: parsedFile.body,
            commands: commands.sorted { $0.slug < $1.slug }
        )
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
}

/// How often each command of a kit ran, kept in the kit's .stats.json
/// (outside what an audit fingerprints, so counting never changes it).
nonisolated struct KitCommandRunStats: Codable, Equatable, Sendable {
    var successfulRuns = 0
    var failedRuns = 0
    var lastRunDate: Date?

    /// A command is new until it has worked this many times.
    static let successfulRunsToBeProven = 3

    var isProven: Bool { successfulRuns >= Self.successfulRunsToBeProven }
}
