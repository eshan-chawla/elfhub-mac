//
//  KitSpecFormat.swift
//  elfhub
//
//  Reads kits written to Kit Spec 0.1 (github.com/eshan-chawla/kits-spec):
//    <kit>/kit.json                         kitSpec, name, version, targets,
//                                           effects, publisher…
//    <kit>/SKILL.md                         Agent Skills front matter (name =
//                                           the kit's slug, description);
//                                           body = notes
//    <kit>/commands/<command>/command.json  name, description, kind, effects,
//                                           inputSchema, outputSchema…
//    <kit>/commands/<command>/notes.md      hints for doing it by hand
//    <kit>/commands/<command>/brief.md      an agent command's brief
//  into the same Kit and KitCommand elfhub's own format (KIT.md and
//  COMMAND.md) gives, so everything after reading — the check, the runner,
//  the kit tool — works the same for both. Fields it doesn't know (and the
//  spec's `x-` vendor fields) are ignored, as the spec asks. Nothing here
//  decides trust: a kit's source comes from elfhub's own records
//  (KitLibrary), never from these files. Only KitLibrary reads the Kits
//  folder; this file reads the files' text it is given.
//

import Foundation

nonisolated enum KitSpecFormat {
    static let kitFileName = "kit.json"
    static let skillFileName = "SKILL.md"
    static let commandFileName = "command.json"
    static let notesFileName = "notes.md"
    static let briefFileName = "brief.md"

    /// The files that describe a kit in either format: KitLibrary backs them
    /// up and puts them back together with a save, and a kit folder holding
    /// nothing else is an empty kit.
    static let kitDescriptionFileNames = [Kit.fileName, kitFileName, skillFileName]

    /// Whether elfhub reads kits that say they follow this spec version:
    /// every 0.x (the spec asks hosts to run any 0.x they know and ignore
    /// what they don't), never a later major one.
    static func isReadableSpecVersion(_ specVersion: String) -> Bool {
        let versionParts = specVersion.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
        guard versionParts.count >= 2, versionParts[0] == "0" else { return false }
        return versionParts.dropFirst().allSatisfy { versionPart in !versionPart.isEmpty && versionPart.allSatisfy(\.isASCII) && versionPart.allSatisfy(\.isNumber) }
    }

    // MARK: kit.json and SKILL.md

    /// The kit a kit.json (with its SKILL.md, when there is one) describes;
    /// nil when kit.json isn't a JSON object or says no spec version elfhub
    /// reads. Its source is left third-party: KitLibrary sets it from its
    /// own records.
    static func kit(slug kitSlug: String, kitJSONData: Data, skillMarkdown: String?, commands: [KitCommand]) -> Kit? {
        guard let kitObject = jsonObject(kitJSONData),
              let specVersion = kitObject["kitSpec"] as? String,
              isReadableSpecVersion(specVersion) else { return nil }
        let parsedSkillFile = skillMarkdown.map { SkillFrontmatterParser.parse($0, keysToRead: ["name", "description"]) }
        let kitName = trimmedText(kitObject["name"])
        let kitDescription = trimmedText(kitObject["description"])
        let targetsObject = kitObject["targets"] as? [String: Any] ?? [:]
        let publisherObject = kitObject["publisher"] as? [String: Any] ?? [:]
        return Kit(
            slug: kitSlug,
            name: kitName.isEmpty ? kitSlug.replacingOccurrences(of: "-", with: " ") : kitName,
            description: kitDescription.isEmpty
                ? (parsedSkillFile?.frontmatterValues["description"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                : kitDescription,
            applicationBundleIdentifiers: macApplicationIdentifiers(fromTargetApps: targetsObject["apps"]),
            websiteHosts: siteHosts(fromTargetSites: targetsObject["sites"]),
            version: trimmedText(kitObject["version"]),
            author: trimmedText(publisherObject["name"]),
            source: .thirdParty,
            formatVersion: Kit.currentFormatVersion,
            notes: parsedSkillFile?.body ?? "",
            commands: commands.sorted { $0.slug < $1.slug },
            format: .kitSpec(version: specVersion),
            effects: effects(fromJSONValue: kitObject["effects"])
        )
    }

    /// The spec's site pattern: a bare host of two or more labels (no
    /// scheme, port, path or wildcard), so no entry can name a whole
    /// top-level domain. Entries that don't match are left out.
    private static let siteHostExpression = try? NSRegularExpression(
        pattern: #"^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$"#
    )

    static func siteHosts(fromTargetSites sitesValue: Any?) -> [String] {
        var siteHosts: [String] = []
        for siteValue in sitesValue as? [Any] ?? [] {
            guard let siteText = siteValue as? String else { continue }
            let siteHost = siteText.trimmingCharacters(in: .whitespaces).lowercased()
            let wholeRange = NSRange(siteHost.startIndex..., in: siteHost)
            guard siteHostExpression?.firstMatch(in: siteHost, range: wholeRange) != nil, !siteHosts.contains(siteHost) else { continue }
            siteHosts.append(siteHost)
        }
        return siteHosts
    }

    /// The bundle ids of `targets.apps` entries for macOS.
    static func macApplicationIdentifiers(fromTargetApps appsValue: Any?) -> [String] {
        var applicationIdentifiers: [String] = []
        for appValue in appsValue as? [Any] ?? [] {
            guard let appObject = appValue as? [String: Any],
                  (appObject["platform"] as? String)?.lowercased() == "macos" else { continue }
            let applicationIdentifier = trimmedText(appObject["id"])
            guard !applicationIdentifier.isEmpty, !applicationIdentifiers.contains(applicationIdentifier) else { continue }
            applicationIdentifiers.append(applicationIdentifier)
        }
        return applicationIdentifiers
    }

    /// The effects elfhub knows, in the order given, each once. One it
    /// doesn't know is left out here; the check flags it for the review.
    static func effects(fromJSONValue effectsValue: Any?) -> [KitEffect] {
        var effects: [KitEffect] = []
        for effectValue in effectsValue as? [Any] ?? [] {
            guard let effectText = effectValue as? String, let effect = KitEffect(rawValue: effectText), !effects.contains(effect) else { continue }
            effects.append(effect)
        }
        return effects
    }

    // MARK: command.json

    /// The command a command.json describes, with its notes.md (hints) or,
    /// for an agent command, its brief.md as the body. Nil, as for a
    /// COMMAND.md without a known kind, when it isn't a JSON object, its
    /// kind isn't one of the five, or an input is a file (`"format":
    /// "file"`, a draft elfhub doesn't run: page code would get a path).
    static func command(
        slug commandSlug: String,
        commandJSONData: Data,
        notesMarkdown: String?,
        briefMarkdown: String?,
        specVersion: String
    ) -> KitCommand? {
        guard let commandObject = jsonObject(commandJSONData),
              let kindText = commandObject["kind"] as? String,
              let kind = KitCommandKind(rawValue: kindText.trimmingCharacters(in: .whitespaces).lowercased()),
              let inputs = inputs(fromInputSchema: commandObject["inputSchema"]) else { return nil }
        let commandName = trimmedText(commandObject["name"])
        let declaredTimeout = (commandObject["timeoutSeconds"] as? NSNumber).flatMap { numberValue in
            Int(exactly: numberValue.doubleValue)
        }
        let chainSteps = chainSteps(fromStepsValue: commandObject["steps"])
        let commandBody = kind == .agent ? briefMarkdown : notesMarkdown
        return KitCommand(
            slug: commandSlug,
            name: commandName.isEmpty ? commandSlug.replacingOccurrences(of: "-", with: " ") : commandName,
            description: trimmedText(commandObject["description"]),
            kind: kind,
            inputs: inputs,
            outputs: outputsText(fromOutputSchema: commandObject["outputSchema"]),
            doneWhen: trimmedText(commandObject["doneWhen"]),
            timeoutInSeconds: min(max(declaredTimeout ?? KitCommand.defaultTimeoutInSeconds, 1), KitCommand.maximumTimeoutInSeconds),
            body: (commandBody ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            pageAddress: trimmedText(commandObject["page"]),
            chainSteps: chainSteps.readSteps,
            unreadableChainLines: chainSteps.unreadableSteps,
            format: .kitSpec(version: specVersion),
            effects: effects(fromJSONValue: commandObject["effects"]),
            siteHost: trimmedText(commandObject["site"]).lowercased(),
            applicationIdentifier: trimmedText(commandObject["app"])
        )
    }

    /// The inputSchema's properties as inputs: the `required` ones first in
    /// that list's order, then the rest by name. Names that aren't slugs are
    /// left out (they couldn't be given). Nil when an input is a file.
    static func inputs(fromInputSchema inputSchemaValue: Any?) -> [KitCommandInput]? {
        guard let inputSchemaObject = inputSchemaValue as? [String: Any] else { return [] }
        let propertiesObject = inputSchemaObject["properties"] as? [String: Any] ?? [:]
        let requiredNames = (inputSchemaObject["required"] as? [Any] ?? []).compactMap { $0 as? String }
        var inputs: [KitCommandInput] = []
        let orderedNames = requiredNames.filter { propertiesObject[$0] != nil }
            + propertiesObject.keys.filter { !requiredNames.contains($0) }.sorted()
        for inputName in orderedNames where KitCommandReference.isSlug(inputName) {
            guard !inputs.contains(where: { $0.name == inputName }) else { continue }
            let propertyObject = propertiesObject[inputName] as? [String: Any] ?? [:]
            if (propertyObject["format"] as? String)?.lowercased() == "file" { return nil }
            inputs.append(KitCommandInput(
                name: inputName,
                description: trimmedText(propertyObject["description"]),
                isRequiredBySchema: requiredNames.contains(inputName),
                valueType: (propertyObject["type"] as? String).flatMap(KitInputValueType.init(rawValue:)) ?? .string,
                declaredFormat: propertyObject["format"] as? String
            ))
        }
        return inputs
    }

    /// An outputSchema as compact JSON text (keys sorted), so the command
    /// counts as declaring outputs and the Elf gets its whole result.
    private static func outputsText(fromOutputSchema outputSchemaValue: Any?) -> String {
        guard let outputSchemaObject = outputSchemaValue as? [String: Any],
              let outputSchemaData = try? JSONSerialization.data(withJSONObject: outputSchemaObject, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return ""
        }
        return String(decoding: outputSchemaData, as: UTF8.self)
    }

    /// A chain's `steps` as steps; each one that doesn't read (no
    /// "kit/command", a value that isn't text, an input name that isn't a
    /// slug) is kept as unreadable, so the chain never runs.
    private static func chainSteps(fromStepsValue stepsValue: Any?) -> (readSteps: [KitChainStep], unreadableSteps: [String]) {
        var readSteps: [KitChainStep] = []
        var unreadableSteps: [String] = []
        for stepValue in stepsValue as? [Any] ?? [] {
            guard let stepObject = stepValue as? [String: Any],
                  let runText = stepObject["run"] as? String,
                  let commandReference = KitCommandReference(runText),
                  let inputValues = stepInputValues(stepObject["inputs"]) else {
                unreadableSteps.append(describedUnreadableStep(stepValue))
                continue
            }
            readSteps.append(KitChainStep(commandReference: commandReference, inputValues: inputValues))
        }
        return (readSteps, unreadableSteps)
    }

    private static func stepInputValues(_ inputsValue: Any?) -> [String: String]? {
        guard let inputsValue else { return [:] }
        guard let inputsObject = inputsValue as? [String: Any] else { return nil }
        var inputValues: [String: String] = [:]
        for (inputName, inputValue) in inputsObject {
            guard KitCommandReference.isSlug(inputName), let inputText = inputValue as? String else { return nil }
            inputValues[inputName] = inputText
        }
        return inputValues
    }

    private static func describedUnreadableStep(_ stepValue: Any) -> String {
        guard JSONSerialization.isValidJSONObject([stepValue]),
              let stepData = try? JSONSerialization.data(withJSONObject: [stepValue], options: [.sortedKeys]) else { return "an unreadable step" }
        return String(decoding: stepData, as: UTF8.self)
    }

    // MARK: Typed inputs

    /// The inputs as page code gets them: a Kit Spec command's number,
    /// integer and boolean inputs as JSON numbers and booleans (the spec's
    /// `kit.inputs`), everything else — and every format-1 input — as text.
    /// A value that doesn't read as its type stays text.
    static func typedInputValues(_ inputs: [String: String], of command: KitCommand) -> [String: Any] {
        var typedValues: [String: Any] = [:]
        for (inputName, inputText) in inputs {
            let declaredType = command.format.isKitSpec
                ? command.inputs.first(where: { $0.name == inputName })?.valueType ?? .string
                : .string
            typedValues[inputName] = typedValue(inputText, as: declaredType)
        }
        return typedValues
    }

    private static func typedValue(_ inputText: String, as valueType: KitInputValueType) -> Any {
        let trimmedText = inputText.trimmingCharacters(in: .whitespaces)
        switch valueType {
        case .string:
            return inputText
        case .integer:
            return Int(trimmedText) ?? inputText
        case .number:
            guard let numberValue = Double(trimmedText), numberValue.isFinite else { return inputText }
            return numberValue
        case .boolean:
            // The kit tool reads a JSON true as 1 (NSNumber's text), so 1 and 0 count too.
            switch trimmedText.lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return inputText
            }
        }
    }

    // MARK: Reading JSON

    private static func jsonObject(_ jsonData: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any]
    }

    private static func trimmedText(_ jsonValue: Any?) -> String {
        (jsonValue as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
