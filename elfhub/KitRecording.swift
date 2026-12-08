//
//  KitRecording.swift
//  elfhub
//
//  How Elfs make kit commands from their own work. While the screen agent
//  works, each step it performs is also kept as a KitRecordedStep: the
//  app, and the element as a kit finds it (DOM id, else role and name).
//  When the Elf asked for it (hand_to_screen_agent's save_as) and the
//  agent reported the job done, KitCommandWriter turns the steps into a
//  screen command's run.sh — a fixed conversion, no model — where typed
//  values become the command's inputs ($ELFHUB_INPUT_<NAME>). Typed text
//  lives only in memory until then and is never written: a value that
//  isn't one of the inputs becomes an input of its own.
//  KitCommandPlacement picks the kit: the one the Elf named, else an
//  Elf-made kit for the same site or app, else a new kit named after it —
//  so LinkedIn work lands in a LinkedIn kit and Blender work in a Blender
//  kit. Saving (with its check) is KitCommandSaver's.
//

import Foundation

// MARK: - What a step hit

/// The element a step acted on, as a kit command finds it again.
nonisolated struct KitRecordedTarget: Equatable, Sendable {
    var applicationBundleIdentifier: String?
    var domIdentifier: String?
    var role: String?
    /// Its title, else its description (what KitScreenActionExecutor matches).
    var name: String?
    var webPageHost: String?

    init(
        applicationBundleIdentifier: String?,
        domIdentifier: String? = nil,
        role: String? = nil,
        name: String? = nil,
        webPageHost: String? = nil
    ) {
        self.applicationBundleIdentifier = applicationBundleIdentifier
        self.domIdentifier = domIdentifier
        self.role = role
        self.name = name
        self.webPageHost = webPageHost
    }

    @MainActor
    init(elementFacts: AccessibilityElementFacts?, applicationBundleIdentifier: String?) {
        self.init(
            applicationBundleIdentifier: applicationBundleIdentifier,
            domIdentifier: elementFacts?.domIdentifier,
            role: elementFacts?.role,
            name: elementFacts?.nameForKitMatching?.trimmingCharacters(in: .whitespacesAndNewlines),
            webPageHost: elementFacts?.webPageHost
        )
    }

    /// By DOM id when it has one, else by role and name; nil when neither
    /// would find it again.
    var locator: KitElementLocator? {
        if let domIdentifier, !domIdentifier.isEmpty {
            return KitElementLocator(domIdentifier: domIdentifier)
        }
        if let role, !role.isEmpty, let name, !name.isEmpty {
            return KitElementLocator(role: role, title: name)
        }
        return nil
    }
}

// MARK: - Recorded steps

/// One performed step, as a kit command can repeat it. Typed text is held
/// in memory only, to be matched to the command's inputs.
nonisolated enum KitRecordedStep: Equatable, Sendable {
    case openWebsite(url: URL, browserBundleIdentifier: String)
    case openApplication(bundleIdentifier: String)
    case click(KitRecordedTarget)
    case keys(combo: String, applicationBundleIdentifier: String)
    case type(text: String, applicationBundleIdentifier: String, fieldName: String?)
    /// A step a kit command can't repeat ("a double click"): the recording
    /// can't be saved.
    case unrepeatable(String)

    /// The steps one performed screen action becomes. Scrolling and moving
    /// the pointer become nothing: a kit's click scrolls its element into
    /// view itself.
    @MainActor
    static func steps(
        for action: CompanionScreenAction,
        repeatCount: Int,
        receipt: ComputerUseStepReceipt
    ) -> [KitRecordedStep] {
        let target = receipt.kitTarget ?? KitRecordedTarget(applicationBundleIdentifier: receipt.applicationBundleIdentifier)
        let applicationBundleIdentifier = target.applicationBundleIdentifier ?? receipt.applicationBundleIdentifier
        switch action {
        case .scroll, .moveMouse:
            return []
        case .click:
            guard applicationBundleIdentifier != nil, target.locator != nil else {
                return [.unrepeatable("a click on something with no id or name")]
            }
            return Array(repeating: .click(target), count: max(1, repeatCount))
        case let .type(text):
            guard let applicationBundleIdentifier else { return [.unrepeatable("typing in an app elfhub couldn't tell")] }
            return Array(repeating: .type(text: text, applicationBundleIdentifier: applicationBundleIdentifier, fieldName: target.name), count: max(1, repeatCount))
        case let .key(comboString):
            guard let applicationBundleIdentifier else { return [.unrepeatable("keys in an app elfhub couldn't tell")] }
            return Array(repeating: .keys(combo: comboString, applicationBundleIdentifier: applicationBundleIdentifier), count: max(1, repeatCount))
        case let .openWebsite(url):
            guard let applicationBundleIdentifier else { return [.unrepeatable("opening a page in a browser elfhub couldn't tell")] }
            return [.openWebsite(url: url, browserBundleIdentifier: applicationBundleIdentifier)]
        case .openApplication:
            guard let applicationBundleIdentifier else { return [.unrepeatable("opening an app elfhub couldn't tell")] }
            return [.openApplication(bundleIdentifier: applicationBundleIdentifier)]
        case .doubleClick:
            return [.unrepeatable("a double click")]
        case .rightClick:
            return [.unrepeatable("a right click")]
        case .tripleClick:
            return [.unrepeatable("a triple click")]
        case .drag:
            return [.unrepeatable("a drag")]
        case .withModifierKeys:
            return [.unrepeatable("a click with keys held")]
        }
    }
}

// MARK: - What the Elf asks to save

/// One input of a command an Elf saves, with the value it had this time
/// (used only to find where it was typed; never written).
nonisolated struct KitSaveInput: Equatable, Sendable {
    var name: String
    var description: String
    var valueThisTime: String
}

/// hand_to_screen_agent's `save_as`: what to call the command, which kit
/// it belongs in (optional) and its inputs.
nonisolated struct KitSaveRequest: Equatable, Sendable {
    var kitName: String?
    var commandName: String
    var description: String
    var inputs: [KitSaveInput]

    /// The `save_as` object; nil when it has no command name.
    init?(saveAsObject: [String: Any]) {
        let commandName = (saveAsObject["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !commandName.isEmpty else { return nil }
        self.commandName = commandName
        let kitName = (saveAsObject["kit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.kitName = kitName.isEmpty ? nil : kitName
        self.description = (saveAsObject["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let inputObjects = (saveAsObject["inputs"] as? [[String: Any]]) ?? []
        self.inputs = inputObjects.compactMap { inputObject in
            let inputName = ElfSkill.slug(forName: inputObject["name"] as? String ?? "", fallback: "")
            guard KitCommandReference.isSlug(inputName) else { return nil }
            let valueThisTime: String
            if let stringValue = inputObject["value"] as? String {
                valueThisTime = stringValue
            } else if let numberValue = inputObject["value"] as? NSNumber {
                valueThisTime = numberValue.stringValue
            } else {
                valueThisTime = ""
            }
            return KitSaveInput(
                name: inputName,
                description: (inputObject["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                valueThisTime: valueThisTime
            )
        }
    }

    init(kitName: String?, commandName: String, description: String, inputs: [KitSaveInput]) {
        self.kitName = kitName
        self.commandName = commandName
        self.description = description
        self.inputs = inputs
    }

    /// The same command again, as a repair: its name and inputs, with the
    /// values they had in the run that worked.
    init(repairing command: KitCommand, inputsThisTime: [String: String]) {
        self.init(
            kitName: nil,
            commandName: command.slug,
            description: command.description,
            inputs: command.inputs.map { commandInput in
                KitSaveInput(name: commandInput.name, description: commandInput.description, valueThisTime: inputsThisTime[commandInput.name] ?? "")
            }
        )
    }

    /// The JSON schema of `save_as`, for the hand-over tool.
    @MainActor
    static let saveAsSchema: [String: Any] = [
        "type": "object",
        "description": "Save these steps as a kit command, so the next time it's one kit call instead of a hand-over. Use it for a job likely to come back (the same steps, maybe with different values). It's saved only if the screen agent reports it done and it passes elfhub's check.",
        "properties": [
            "command": ["type": "string", "description": "the command's name, a few words: \"send message\""],
            "description": ["type": "string", "description": "what it does, in a sentence"],
            "kit": ["type": "string", "description": "the kit it belongs in (\"LinkedIn\"); left out, it's the kit for the site or app it worked in"],
            "inputs": [
                "type": "array",
                "description": "the values that change from one time to the next, each with the value it has this time (as typed or in an address)",
                "items": [
                    "type": "object",
                    "properties": [
                        "name": ["type": "string"],
                        "description": ["type": "string"],
                        "value": ["type": "string", "description": "its value this time"],
                    ],
                    "required": ["name", "value"],
                ],
            ],
        ],
        "required": ["command", "description"],
    ]
}

// MARK: - Writing the command

/// A command ready to save: its COMMAND.md, its script, and where it
/// worked (for choosing its kit).
nonisolated struct KitCommandDraft: Equatable, Sendable {
    var command: KitCommand
    var script: String?
    /// Apps it worked in that aren't browsers (a browser's pages are sites).
    var applicationBundleIdentifiers: [String]
    var websiteHosts: [String]
}

nonisolated enum KitCommandWriterProblem: Error, Equatable, Sendable {
    case nothingToSave
    case unrepeatableStep(stepNumber: Int, description: String)

    var reason: String {
        switch self {
        case .nothingToSave:
            return "the screen agent did nothing on the screen that a command could repeat."
        case let .unrepeatableStep(stepNumber, description):
            return "step \(stepNumber) was \(description), which a kit command can't repeat yet."
        }
    }
}

nonisolated enum KitCommandWriter {
    static let elementWaitSeconds = 15
    static let maximumAddressCharacters = 500

    /// The screen command for these steps. `stepRecordLines` (the run's
    /// steps as the action log words them, typed text only as its length)
    /// become its hints, for the screen agent if it ever fails.
    static func screenCommand(
        from recordedSteps: [KitRecordedStep],
        saveRequest: KitSaveRequest,
        doneWhen: String,
        stepRecordLines: [String],
        recordedOn recordingDate: Date
    ) -> Result<KitCommandDraft, KitCommandWriterProblem> {
        guard !recordedSteps.isEmpty else { return .failure(.nothingToSave) }
        for (stepIndex, recordedStep) in recordedSteps.enumerated() {
            if case let .unrepeatable(description) = recordedStep {
                return .failure(.unrepeatableStep(stepNumber: stepIndex + 1, description: description))
            }
        }

        var commandInputs = saveRequest.inputs.map { KitCommandInput(name: $0.name, description: $0.description) }
        var typedTextInputCount = 0
        var applicationBundleIdentifiers: [String] = []
        var websiteHosts: [String] = []
        func note(application applicationBundleIdentifier: String, host: String?) {
            if let host, !host.isEmpty {
                let lowercasedHost = host.lowercased()
                if !websiteHosts.contains(lowercasedHost) { websiteHosts.append(lowercasedHost) }
            } else if !applicationBundleIdentifiers.contains(applicationBundleIdentifier) {
                applicationBundleIdentifiers.append(applicationBundleIdentifier)
            }
        }

        let commandSlug = ElfSkill.slug(forName: saveRequest.commandName, fallback: "command")
        var scriptLines = [
            "#!/bin/sh",
            "# \(oneLine(saveRequest.commandName)): written by elfhub from the screen agent's steps",
            "# (\(recordingDate.formatted(.iso8601.year().month().day()))). Every step goes through \"$ELFHUB_ACT\", which checks it first.",
            "set -e",
            "\"$ELFHUB_ACT\" progress \(KitShell.doubleQuoted(oneLine(saveRequest.commandName)) + "…")",
        ]
        // The app the steps are in now: a step in another app brings that
        // one to the front first.
        var currentApplicationBundleIdentifier: String?
        var currentWebsiteHost: String?
        func bringToFront(_ applicationBundleIdentifier: String, host: String?) {
            if currentApplicationBundleIdentifier != applicationBundleIdentifier {
                scriptLines.append("\"$ELFHUB_ACT\" open-app --app \(KitShell.singleQuoted(applicationBundleIdentifier))")
                currentApplicationBundleIdentifier = applicationBundleIdentifier
                currentWebsiteHost = nil
            }
            // A page step on a site the command didn't open: it only goes
            // on when that site is the page in front.
            if let host, !host.isEmpty, currentWebsiteHost != host {
                scriptLines.append("\"$ELFHUB_ACT\" check page-address --app \(KitShell.singleQuoted(applicationBundleIdentifier)) --prefix \(KitShell.singleQuoted("https://" + host)) --timeout 10")
                currentWebsiteHost = host
            }
        }

        for recordedStep in recordedSteps {
            switch recordedStep {
            case let .openWebsite(url, browserBundleIdentifier):
                let addressExpression = addressExpression(for: url, inputs: saveRequest.inputs)
                scriptLines.append("\"$ELFHUB_ACT\" open-url --app \(KitShell.singleQuoted(browserBundleIdentifier)) \(addressExpression)")
                currentApplicationBundleIdentifier = browserBundleIdentifier
                currentWebsiteHost = url.host?.lowercased()
                note(application: browserBundleIdentifier, host: url.host)

            case let .openApplication(bundleIdentifier):
                scriptLines.append("\"$ELFHUB_ACT\" open-app --app \(KitShell.singleQuoted(bundleIdentifier))")
                currentApplicationBundleIdentifier = bundleIdentifier
                currentWebsiteHost = nil
                note(application: bundleIdentifier, host: nil)

            case let .click(target):
                guard let applicationBundleIdentifier = target.applicationBundleIdentifier, let locator = target.locator else { continue }
                bringToFront(applicationBundleIdentifier, host: target.webPageHost?.lowercased())
                let locatorArguments = KitShell.locatorArguments(locator)
                let appArgument = KitShell.singleQuoted(applicationBundleIdentifier)
                scriptLines.append("\"$ELFHUB_ACT\" wait --app \(appArgument) \(locatorArguments) --timeout \(elementWaitSeconds)")
                scriptLines.append("\"$ELFHUB_ACT\" click --app \(appArgument) \(locatorArguments)")
                note(application: applicationBundleIdentifier, host: target.webPageHost)

            case let .keys(combo, applicationBundleIdentifier):
                bringToFront(applicationBundleIdentifier, host: nil)
                scriptLines.append("\"$ELFHUB_ACT\" keys --app \(KitShell.singleQuoted(applicationBundleIdentifier)) \(KitShell.singleQuoted(combo))")
                note(application: applicationBundleIdentifier, host: currentWebsiteHost)

            case let .type(text, applicationBundleIdentifier, fieldName):
                bringToFront(applicationBundleIdentifier, host: nil)
                let inputName: String
                if let matchingInput = saveRequest.inputs.first(where: { !$0.valueThisTime.isEmpty && $0.valueThisTime == text }) {
                    inputName = matchingInput.name
                } else {
                    // A value that isn't one of the inputs is never written
                    // into the script: it becomes an input of its own.
                    typedTextInputCount += 1
                    inputName = "text-\(typedTextInputCount)"
                    let fieldDescription = fieldName.map { "“\(oneLine($0))”" } ?? "the field in front"
                    commandInputs.append(KitCommandInput(name: inputName, description: "what to type into \(fieldDescription)"))
                }
                let inputVariable = KitCommandInput(name: inputName, description: "").environmentVariableName
                scriptLines.append("\"$ELFHUB_ACT\" type --app \(KitShell.singleQuoted(applicationBundleIdentifier)) \"$\(inputVariable)\"")
                note(application: applicationBundleIdentifier, host: currentWebsiteHost)

            case .unrepeatable:
                continue
            }
        }
        scriptLines.append("echo \(KitShell.doubleQuoted("Done: " + oneLine(saveRequest.commandName) + "."))")

        let hintLines = ["Recorded from the screen agent's steps on \(recordingDate.formatted(date: .abbreviated, time: .omitted)):"]
            + stepRecordLines.map { "- " + oneLine($0) }
        let command = KitCommand(
            slug: commandSlug,
            name: oneLine(saveRequest.commandName),
            description: oneLine(saveRequest.description.isEmpty ? saveRequest.commandName : saveRequest.description),
            kind: .screen,
            inputs: commandInputs,
            outputs: "",
            doneWhen: oneLine(doneWhen),
            timeoutInSeconds: min(KitCommand.maximumTimeoutInSeconds, 30 + 15 * recordedSteps.count),
            body: hintLines.joined(separator: "\n")
        )
        return .success(KitCommandDraft(
            command: command,
            script: scriptLines.joined(separator: "\n") + "\n",
            applicationBundleIdentifiers: applicationBundleIdentifiers,
            websiteHosts: websiteHosts
        ))
    }

    /// The address as a shell word: an input's value in it becomes the
    /// input; without one, its query and fragment are left out (they can
    /// carry searches, tokens or someone's data).
    static func addressExpression(for url: URL, inputs: [KitSaveInput]) -> String {
        let fullAddress = String(url.absoluteString.prefix(maximumAddressCharacters))
        let inputsInAddress = inputs.filter { !$0.valueThisTime.isEmpty && fullAddress.contains($0.valueThisTime) }
        var addressText = fullAddress
        if inputsInAddress.isEmpty, var addressComponents = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            addressComponents.query = nil
            addressComponents.fragment = nil
            addressText = addressComponents.string ?? fullAddress
        }
        var quotedAddress = KitShell.escapedForDoubleQuotes(addressText)
        // Longest values first, so one value inside another isn't split.
        for addressInput in inputsInAddress.sorted(by: { $0.valueThisTime.count > $1.valueThisTime.count }) {
            let inputVariable = KitCommandInput(name: addressInput.name, description: "").environmentVariableName
            quotedAddress = quotedAddress.replacingOccurrences(
                of: KitShell.escapedForDoubleQuotes(addressInput.valueThisTime),
                with: "${\(inputVariable)}"
            )
        }
        return "\"" + quotedAddress + "\""
    }

    static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

/// Shell quoting for the scripts elfhub writes.
nonisolated enum KitShell {
    /// 'text', with any ' closed, escaped and reopened.
    static func singleQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The characters that matter inside double quotes, escaped.
    static func escapedForDoubleQuotes(_ text: String) -> String {
        var escapedText = ""
        for character in text {
            if ["\\", "\"", "$", "`"].contains(character) { escapedText.append("\\") }
            escapedText.append(character)
        }
        return escapedText
    }

    static func doubleQuoted(_ text: String) -> String {
        "\"" + escapedForDoubleQuotes(text) + "\""
    }

    static func locatorArguments(_ locator: KitElementLocator) -> String {
        if let domIdentifier = locator.domIdentifier {
            return "--dom-id " + singleQuoted(domIdentifier)
        }
        var locatorParts: [String] = []
        if let role = locator.role { locatorParts.append("--role " + singleQuoted(role)) }
        if let title = locator.title { locatorParts.append("--title " + singleQuoted(KitCommandWriter.oneLine(title))) }
        return locatorParts.joined(separator: " ")
    }
}

// MARK: - Which kit

/// Where a new command goes.
nonisolated struct KitCommandPlacement: Equatable, Sendable {
    var kitSlug: String
    /// Nil when the kit is already here.
    var newKitName: String?

    /// The kit the Elf named, when that's an Elf-made kit (or none by that
    /// name yet); else an Elf-made kit for the same site, then the same
    /// app; else a new kit named after the site or app. Never a built-in,
    /// official or imported kit: Elfs add only to their own.
    static func choose(
        saveRequest: KitSaveRequest,
        draft: KitCommandDraft,
        kitsInUse: [Kit],
        library: KitLibrary,
        applicationName: (String) -> String
    ) -> KitCommandPlacement {
        let elfMadeKits = kitsInUse.filter { $0.source == .madeByElf }
        if let requestedKitName = saveRequest.kitName {
            let requestedSlug = ElfSkill.slug(forName: requestedKitName, fallback: "kit")
            if elfMadeKits.contains(where: { $0.slug == requestedSlug }) {
                return KitCommandPlacement(kitSlug: requestedSlug)
            }
            return KitCommandPlacement(kitSlug: library.uniqueSlug(startingFrom: requestedSlug), newKitName: requestedKitName)
        }
        let draftHosts = Set(draft.websiteHosts.map(Self.withoutWWW))
        if let siteKit = elfMadeKits.first(where: { kit in kit.websiteHosts.contains { draftHosts.contains(Self.withoutWWW($0)) } }) {
            return KitCommandPlacement(kitSlug: siteKit.slug)
        }
        if let appKit = elfMadeKits.first(where: { kit in kit.applicationBundleIdentifiers.contains { draft.applicationBundleIdentifiers.contains($0) } }) {
            return KitCommandPlacement(kitSlug: appKit.slug)
        }
        let newKitName = draft.websiteHosts.first.map(Self.siteName)
            ?? draft.applicationBundleIdentifiers.first.map(applicationName)
            ?? "My commands"
        return KitCommandPlacement(
            kitSlug: library.uniqueSlug(startingFrom: ElfSkill.slug(forName: newKitName, fallback: "kit")),
            newKitName: newKitName
        )
    }

    static func withoutWWW(_ host: String) -> String {
        let lowercasedHost = host.lowercased()
        return lowercasedHost.hasPrefix("www.") ? String(lowercasedHost.dropFirst(4)) : lowercasedHost
    }

    /// "www.linkedin.com" → "Linkedin"; "mail.google.com" → "Google".
    static func siteName(_ host: String) -> String {
        let hostLabels = withoutWWW(host).split(separator: ".").map(String.init)
        let mainLabel = hostLabels.count >= 2 ? hostLabels[hostLabels.count - 2] : (hostLabels.first ?? host)
        return mainLabel.prefix(1).uppercased() + mainLabel.dropFirst()
    }
}
