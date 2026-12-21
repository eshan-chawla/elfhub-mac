//
//  KitSpecWriting.swift
//  elfhub
//
//  Writing Kit Spec 0.1's files for a kit Elfs made: kit.json, SKILL.md
//  and each command's command.json (KitSpecWriter), and the effects elfhub
//  declares for a command an Elf saved, from its kind and code
//  (KitDeclaredEffects), never asked of a model. Pure text and data; only KitLibrary writes the
//  files (KitCommandSaver decides what goes in them).
//

import Foundation

// MARK: - Effects

/// A command's effects as elfhub reads them from its kind and code, in Kit
/// Spec's order. They are what the command says about itself (the check's
/// review holds the code to them), so they never understate it: an agent
/// command, which the screen agent carries out, gets the widest a screen
/// job has, and every effect elfhub's own reading finds in the code
/// (`KitEffectInference`, which decides whether a run asks on the card) is
/// declared too.
enum KitDeclaredEffects {
    static func effects(of command: KitCommand, code: String?) -> [KitEffect] {
        var effects: Set<KitEffect> = []
        switch command.kind {
        case .page:
            effects = [.read, .navigate]
            if let code, KitPageCodeRules.pageCodeMayChangeThePage(code) {
                effects.formUnion([.fill, .submit])
            }
        case .terminal:
            effects = [.read]
            let findings = KitStaticChecks.findings(inFiles: [KitContents.TextFile(path: "commands/\(command.slug)/run.sh", text: code ?? "")])
            if findings.contains(where: { $0.problem == "uses the network" }) { effects.insert(.network) }
            if findings.contains(where: { $0.problem == "writes outside the kit" || $0.problem == "deletes folders" }) { effects.insert(.localFiles) }
        case .screen:
            effects = [.navigate]
            for actLine in (code ?? "").components(separatedBy: .newlines) {
                effects.formUnion(effectsOfScreenStep(actLine))
            }
        case .agent:
            effects = [.read, .navigate, .fill, .submit]
        case .chain:
            effects = [.read]
        }
        effects.formUnion(KitEffectInference.effects(of: command, code: code).inferred.map(\.effect))
        return KitEffect.allCases.filter { effects.contains($0) }
    }

    /// What one `elfhub act` line does: typing fills a field, and a click or menu item whose words commit something
    /// (Send, Post, Delete, Place order, Submit — as the consent gate reads a control's title) has that effect.
    private static func effectsOfScreenStep(_ actLine: String) -> Set<KitEffect> {
        let trimmedLine = actLine.trimmingCharacters(in: .whitespaces)
        guard trimmedLine.hasPrefix("\"$ELFHUB_ACT\" ") || trimmedLine.hasPrefix("\"$KIT_ACT\" ") else { return [] }
        let stepWords = trimmedLine.split(separator: " ", maxSplits: 2).map(String.init)
        guard stepWords.count >= 2 else { return [] }
        switch stepWords[1] {
        case "type":
            return [.fill]
        case "click", "menu":
            var stepEffects: Set<KitEffect> = []
            for quotedTitle in singleQuotedWords(in: trimmedLine) {
                stepEffects.formUnion(effects(ofControlTitle: quotedTitle))
            }
            return stepEffects
        default:
            return []
        }
    }

    /// What pressing a control or choosing a menu item with this name does, as the consent gate reads it.
    static func effects(ofControlTitle controlTitle: String) -> Set<KitEffect> {
        guard let sensitiveEffect = ConsentPolicy.sensitiveEffect(forTargetText: controlTitle) else { return [] }
        switch sensitiveEffect {
        case .send:
            let publishingWords = ["post", "publish", "share", "tweet"]
            let lowercasedTitle = controlTitle.lowercased()
            return [publishingWords.contains { lowercasedTitle.contains($0) } ? .publish : .message]
        case .delete: return [.delete]
        case .purchase: return [.purchase]
        case .submit: return [.submit]
        case .closeOrQuit: return []
        }
    }

    /// The '…' words of a line elfhub wrote (its app id and titles).
    private static func singleQuotedWords(in line: String) -> [String] {
        var quotedWords: [String] = []
        var currentWord: String?
        for character in line {
            if character == "'" {
                if let finishedWord = currentWord {
                    quotedWords.append(finishedWord)
                    currentWord = nil
                } else {
                    currentWord = ""
                }
            } else if currentWord != nil {
                currentWord?.append(character)
            }
        }
        return quotedWords
    }
}

// MARK: - The files

/// Kit Spec 0.1's files as elfhub writes them for a kit its Elfs made: only
/// the schemas' fields, never a publisher (the kit is the user's own).
nonisolated enum KitSpecWriter {
    static let specVersion = "0.1"
    /// A new Elf-made kit's version; each kept save bumps its patch number.
    static let firstVersion = "1.0.0"
    static let maximumNameCharacters = 64
    static let maximumDescriptionCharacters = 1_024
    static let compatibilityLine = "Commands need a Kit Spec host (such as elfhub); the instructions work in any agent that can use a browser."

    /// "1.0.0" → "1.0.1", "1.0" → "1.0.1", "2" → "2.0.1"; anything else starts again at 1.0.0's next.
    static func nextPatchVersion(after version: String) -> String {
        let versionParts = version.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...3).contains(versionParts.count), versionParts.allSatisfy({ $0 != nil && $0! >= 0 }) else { return "1.0.1" }
        let numbers = versionParts.compactMap { $0 } + Array(repeating: 0, count: 3 - versionParts.count)
        return "\(numbers[0]).\(numbers[1]).\(numbers[2] + 1)"
    }

    /// The command's command.json: its name, description, kind and effects; its inputs as an object schema of
    /// strings, each with a description (the spec requires one: "The <name>." when the Elf gave none), the ones not
    /// marked optional required; its outputs as a schema (an object schema it wrote, else one that describes them);
    /// done-when, timeout, page, site and, for a screen command, the app it acts in.
    static func commandJSONData(for command: KitCommand, effects: [KitEffect]) -> Data {
        var commandObject: [String: Any] = [
            "name": String(command.name.prefix(maximumNameCharacters)),
            "description": String((command.description.isEmpty ? command.name : command.description).prefix(maximumDescriptionCharacters)),
            "kind": command.kind.rawValue,
            "effects": (effects.isEmpty ? [.read] : effects).map(\.rawValue),
            "timeoutSeconds": min(max(command.timeoutInSeconds, 1), KitCommand.maximumTimeoutInSeconds),
        ]
        if !command.inputs.isEmpty {
            var properties: [String: Any] = [:]
            var requiredNames: [String] = []
            for commandInput in command.inputs {
                let trimmedDescription = commandInput.description.trimmingCharacters(in: .whitespacesAndNewlines)
                properties[commandInput.name] = [
                    "type": commandInput.valueType.rawValue,
                    "description": trimmedDescription.isEmpty ? "The \(commandInput.name.replacingOccurrences(of: "-", with: " "))." : trimmedDescription,
                ]
                if !commandInput.isOptional { requiredNames.append(commandInput.name) }
            }
            var inputSchema: [String: Any] = ["type": "object", "properties": properties]
            if !requiredNames.isEmpty { inputSchema["required"] = requiredNames }
            commandObject["inputSchema"] = inputSchema
        }
        let trimmedOutputs = command.outputs.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOutputs.isEmpty {
            if let outputSchema = (try? JSONSerialization.jsonObject(with: Data(trimmedOutputs.utf8))) as? [String: Any] {
                commandObject["outputSchema"] = outputSchema
            } else {
                commandObject["outputSchema"] = ["description": trimmedOutputs]
            }
        }
        if !command.doneWhen.isEmpty { commandObject["doneWhen"] = command.doneWhen }
        if !command.pageAddress.isEmpty { commandObject["page"] = command.pageAddress }
        if !command.siteHost.isEmpty { commandObject["site"] = command.siteHost }
        if !command.applicationIdentifier.isEmpty { commandObject["app"] = command.applicationIdentifier }
        return jsonData(commandObject)
    }

    /// The kit's kit.json: spec version, name, version, description, its sites and its Mac apps, and its effects
    /// (at least one: a kit whose commands only read says read).
    static func kitJSONData(
        name: String,
        version: String,
        description: String,
        websiteHosts: [String],
        applicationBundleIdentifiers: [String],
        effects: [KitEffect]
    ) -> Data {
        var targets: [String: Any] = [:]
        if !websiteHosts.isEmpty { targets["sites"] = websiteHosts }
        if !applicationBundleIdentifiers.isEmpty {
            targets["apps"] = applicationBundleIdentifiers.map { ["platform": "macos", "id": $0] }
        }
        var kitObject: [String: Any] = [
            "kitSpec": specVersion,
            "name": String(name.prefix(maximumNameCharacters)),
            "version": version,
            "targets": targets,
            "effects": (effects.isEmpty ? [.read] : effects).map(\.rawValue),
        ]
        if !description.isEmpty { kitObject["description"] = String(description.prefix(maximumDescriptionCharacters)) }
        return jsonData(kitObject)
    }

    /// One command as SKILL.md's Commands section lists it.
    struct ListedCommand: Equatable {
        var slug: String
        var description: String
        var effects: [KitEffect]
        var hasNotes: Bool
    }

    /// The kit's SKILL.md: Agent Skills frontmatter (name is the kit's slug) and a body that stands on its own for an
    /// agent that can't run commands — what the kit does, a Commands section listing every command with its effects
    /// and where its notes on doing it by hand are, and the safety notes. Of an earlier SKILL.md, every section but
    /// Commands is kept as it was.
    static func skillMarkdown(
        kitSlug: String,
        kitName: String,
        kitDescription: String,
        commands: [ListedCommand],
        earlierSkillMarkdown: String?
    ) -> String {
        let oneLineDescription = KitCommandWriter.oneLine(kitDescription.isEmpty ? "Commands your Elfs made for \(kitName)." : kitDescription)
        let frontmatter = [
            "---",
            "name: \(yamlDoubleQuoted(kitSlug))",
            "description: \(yamlDoubleQuoted(String(oneLineDescription.prefix(maximumDescriptionCharacters))))",
            "compatibility: \(yamlDoubleQuoted(compatibilityLine))",
            "metadata:",
            "  kit-spec: \"\(specVersion)\"",
            "---",
        ].joined(separator: "\n")

        let commandLines = commands.sorted { $0.slug < $1.slug }.map { listedCommand in
            let effectsText = (listedCommand.effects.isEmpty ? [KitEffect.read] : listedCommand.effects).map(\.rawValue).joined(separator: ", ")
            let byHandText = listedCommand.hasNotes ? " By hand: see `commands/\(listedCommand.slug)/notes.md`." : ""
            return "- `\(listedCommand.slug)` (\(effectsText)): \(KitCommandWriter.oneLine(listedCommand.description))\(byHandText)"
        }
        let commandsSection = (["## Commands", ""] + commandLines).joined(separator: "\n")

        let earlierBody = earlierSkillMarkdown.map { SkillFrontmatterParser.parse($0, keysToRead: []).body } ?? ""
        let bodySections: [String]
        if earlierBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            bodySections = [
                "# \(kitName)",
                oneLineDescription + " Your Elfs saved these commands from jobs they did, and elfhub checked them.",
                commandsSection,
                "## Safety\n\nSending, posting, paying and deleting are always the user's to approve, unless they asked for exactly that.",
            ]
        } else {
            bodySections = [Self.replacingCommandsSection(in: earlierBody, with: commandsSection)]
        }
        return frontmatter + "\n\n" + bodySections.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "\n\n") + "\n"
    }

    /// A YAML double-quoted string: a name or description holding ": " or starting with "#" or "-" reads back as
    /// written. Backslashes and quotes are escaped; the text is one line already.
    static func yamlDoubleQuoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The body with its "## Commands" section (to the next "## " heading or the end) replaced, or the section added
    /// before "## Safety" (else at the end) when it has none.
    private static func replacingCommandsSection(in body: String, with commandsSection: String) -> String {
        var bodyLines = body.components(separatedBy: "\n")
        if let commandsHeadingIndex = bodyLines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "## Commands" }) {
            let sectionEndIndex = bodyLines[(commandsHeadingIndex + 1)...].firstIndex { $0.hasPrefix("## ") } ?? bodyLines.endIndex
            bodyLines.replaceSubrange(commandsHeadingIndex..<sectionEndIndex, with: commandsSection.components(separatedBy: "\n") + [""])
        } else if let safetyHeadingIndex = bodyLines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "## Safety" }) {
            bodyLines.insert(contentsOf: commandsSection.components(separatedBy: "\n") + [""], at: safetyHeadingIndex)
        } else {
            bodyLines.append(contentsOf: [""] + commandsSection.components(separatedBy: "\n"))
        }
        return bodyLines.joined(separator: "\n")
    }

    private static func jsonData(_ jsonObject: [String: Any]) -> Data {
        let writtenData = (try? JSONSerialization.data(withJSONObject: jsonObject, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return writtenData + Data("\n".utf8)
    }
}
