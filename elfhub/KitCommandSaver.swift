//
//  KitCommandSaver.swift
//  elfhub
//
//  Saving a command an Elf made, into one of the Elfs' own kits. Three
//  ways a command gets made:
//    • hand_to_screen_agent with save_as: the screen agent's steps, once it
//      reported the job done (KitCommandWriter);
//    • a repair: a command of an Elf-made kit failed, the screen agent did
//      the job by hand, and its steps become the command's new version
//      (the old one kept under .versions/);
//    • save_command: a shell script the Elf wrote (terminal kind).
//  Each is saved only if the whole kit then passes its check (KitAuditor)
//  and, for save_command, its first run works; otherwise the kit is put
//  back exactly as it was (a backup copy in Imports/). Elfs improve any kit
//  but elfhub's built-in ones (which elfhub keeps as shipped and refreshes
//  at launch): their own, and imported ones too — an imported kit keeps
//  its own KIT.md unless the command adds a site or app to it. A command
//  someone wrote by hand isn't rewritten from one run's steps (its logic
//  would be lost); what worked by hand is noted with it instead, for the
//  screen agent next time. Each change is noted for Settings › Kits.
//

import Foundation

enum KitSaveOutcome: Equatable {
    case saved(reference: KitCommandReference, kitName: String, isNewKit: Bool, replacedEarlierVersion: Bool)
    case notSaved(reason: String)
}

@MainActor
final class KitCommandSaver {
    private let library: KitLibrary
    private let auditor: KitAuditor
    private let stagingDirectory: URL
    private let applicationName: (String) -> String
    private let currentDate: () -> Date

    init(
        library: KitLibrary,
        auditor: KitAuditor,
        stagingDirectory: URL = ElfImporter.defaultImportsDirectory,
        // Only ever called on the main actor (KitCommandPlacement.choose,
        // from `save`).
        applicationName: @escaping (String) -> String = { bundleIdentifier in
            MainActor.assumeIsolated { ScreenCapturePrivacyBlocklist.displayName(forBundleIdentifier: bundleIdentifier) }
        },
        currentDate: @escaping () -> Date = Date.init
    ) {
        self.library = library
        self.auditor = auditor
        self.stagingDirectory = stagingDirectory
        self.applicationName = applicationName
        self.currentDate = currentDate
    }

    /// Saves the draft into its kit (`intoKitSlug`, or the one
    /// KitCommandPlacement picks), checks the kit, runs `trialRun` when
    /// given, and keeps it only if both work.
    func save(
        _ draft: KitCommandDraft,
        request saveRequest: KitSaveRequest,
        intoKitSlug fixedKitSlug: String? = nil,
        changeSummary: String? = nil,
        trialRun: ((KitCommandReference) async -> KitCommandResult)? = nil
    ) async -> KitSaveOutcome {
        let placement = fixedKitSlug.map { KitCommandPlacement(kitSlug: $0) } ?? KitCommandPlacement.choose(
            saveRequest: saveRequest,
            draft: draft,
            kitsInUse: library.readKitsInUse(),
            library: library,
            applicationName: applicationName
        )
        var kit: Kit
        let isNewKit: Bool
        if let existingKit = library.readKit(slug: placement.kitSlug) {
            guard existingKit.source != .builtIn else {
                return .notSaved(reason: "the \(existingKit.name) kit comes with elfhub, which keeps it as shipped, so Elfs don't change it.")
            }
            kit = existingKit
            isNewKit = false
        } else {
            let newKitName = placement.newKitName ?? placement.kitSlug
            kit = Kit(
                slug: placement.kitSlug,
                name: newKitName,
                description: "Commands your Elfs made from their own work with \(newKitName).",
                applicationBundleIdentifiers: [],
                websiteHosts: [],
                version: "1",
                author: "your Elfs",
                source: .madeByElf,
                formatVersion: Kit.currentFormatVersion,
                notes: "",
                commands: []
            )
            isNewKit = true
        }
        let kitBeforeThisCommand = kit
        for applicationBundleIdentifier in draft.applicationBundleIdentifiers where !kit.applicationBundleIdentifiers.contains(applicationBundleIdentifier) {
            kit.applicationBundleIdentifiers.append(applicationBundleIdentifier)
        }
        for websiteHost in draft.websiteHosts where !kit.websiteHosts.contains(websiteHost) {
            kit.websiteHosts.append(websiteHost)
        }
        // KIT.md is written only for a new kit or one that now covers a new
        // site or app, so an imported kit's own description stays as it is.
        let kitMarkdownToWrite = isNewKit || kit != kitBeforeThisCommand ? kit.markdown : nil
        guard let commandReference = KitCommandReference(kitSlug: kit.slug, commandSlug: draft.command.slug) else {
            return .notSaved(reason: "\(draft.command.slug) isn't a name a command can have.")
        }
        let replacesEarlierVersion = kit.command(withSlug: draft.command.slug) != nil

        let backupURL: URL?
        do {
            backupURL = try library.backUpKit(slug: kit.slug, into: stagingDirectory)
            try library.writeCommand(draft.command, script: draft.script, kitMarkdown: kitMarkdownToWrite, inKitSlug: kit.slug)
        } catch {
            return .notSaved(reason: "it couldn't be written: \(error.localizedDescription)")
        }
        func putBack(_ reason: String) -> KitSaveOutcome {
            try? library.restoreKit(slug: kit.slug, fromBackup: backupURL)
            return .notSaved(reason: reason)
        }

        switch await auditor.check(kitSlug: kit.slug) {
        case let .recorded(auditRecord) where auditRecord.verdict == .passed:
            break
        case let .recorded(auditRecord):
            return putBack("it didn't pass elfhub's check: \(auditRecord.reason)")
        case let .couldNotCheck(reason):
            return putBack("it couldn't be checked: \(reason)")
        }
        if let trialRun {
            let trialResult = await trialRun(commandReference)
            guard trialResult.outcome == .done else {
                return putBack("its first run didn't work: \(trialResult.summary)")
            }
        }

        if let backupURL {
            if replacesEarlierVersion {
                try? library.keepEarlierVersion(ofCommandSlug: draft.command.slug, inKitSlug: kit.slug, fromBackup: backupURL, date: currentDate())
            }
            try? FileManager.default.removeItem(at: backupURL)
        }
        library.recordElfChange(
            changeSummary ?? (replacesEarlierVersion ? "replaced “\(draft.command.name)”" : "added “\(draft.command.name)”"),
            forKitSlug: kit.slug,
            at: currentDate()
        )
        return .saved(reference: commandReference, kitName: kit.name, isNewKit: isNewKit, replacedEarlierVersion: replacesEarlierVersion)
    }

    /// The finished sub-task's steps saved as `saveRequest` asks: the
    /// sentence the hand-over's result gets, and the chat's note.
    func saveScreenSteps(
        _ recording: ScreenWorkForTurn.FinishedSubtaskRecording?,
        as saveRequest: KitSaveRequest
    ) async -> (resultSentence: String, chatNote: String?) {
        guard let recording else {
            return ("Not saved as a kit command: the screen agent didn't report it done.", nil)
        }
        switch KitCommandWriter.screenCommand(
            from: recording.recordedKitSteps,
            saveRequest: saveRequest,
            doneWhen: recording.subtask.doneWhen,
            stepRecordLines: recording.stepRecordLines,
            recordedOn: currentDate()
        ) {
        case let .failure(writerProblem):
            return ("Not saved as a kit command: \(writerProblem.reason)", nil)
        case let .success(draft):
            switch await save(draft, request: saveRequest) {
            case let .saved(commandReference, kitName, _, replacedEarlierVersion):
                return (
                    "Saved as the kit command \(commandReference)\(replacedEarlierVersion ? " (replacing its earlier version)" : ""): next time, call kit with it instead of handing this over.",
                    "added “\(draft.command.name)” to the \(kitName) kit"
                )
            case let .notSaved(reason):
                return ("Not saved as a kit command: \(reason)", nil)
            }
        }
    }

    /// A failed screen command the screen agent then did by hand. One
    /// elfhub recorded is rewritten from the steps that worked (the earlier
    /// version kept); one someone wrote by hand keeps its script, and gets
    /// what worked noted with it (the latest few), which the screen agent
    /// reads when the command next goes to it. Never a built-in kit's.
    func repair(
        _ command: KitCommand,
        of kit: Kit,
        inputsThisTime: [String: String],
        failureReason: String,
        recording: ScreenWorkForTurn.FinishedSubtaskRecording?
    ) async -> (resultSentence: String, chatNote: String?)? {
        guard kit.source != .builtIn, command.kind == .screen, let recording,
              let commandReference = KitCommandReference(kitSlug: kit.slug, commandSlug: command.slug) else { return nil }
        let currentScript = library.readScript(of: commandReference) ?? ""
        guard currentScript.contains(KitCommandWriter.recordedScriptMarker) else {
            return await noteWhatWorkedByHand(command, of: kit, script: currentScript, failureReason: failureReason, recording: recording)
        }
        guard case var .success(draft) = KitCommandWriter.screenCommand(
            from: recording.recordedKitSteps,
            saveRequest: KitSaveRequest(repairing: command, inputsThisTime: inputsThisTime),
            doneWhen: command.doneWhen,
            stepRecordLines: recording.stepRecordLines,
            recordedOn: currentDate()
        ) else { return nil }
        draft.command.name = command.name
        draft.command.description = command.description
        switch await save(
            draft,
            request: KitSaveRequest(repairing: command, inputsThisTime: inputsThisTime),
            intoKitSlug: kit.slug,
            changeSummary: "repaired “\(command.name)” from steps that worked"
        ) {
        case let .saved(commandReference, kitName, _, _):
            return ("\(commandReference) was rewritten from these steps (its earlier version is kept).", "repaired “\(command.name)” in the \(kitName) kit")
        case let .notSaved(reason):
            return ("\(kit.slug)/\(command.slug) wasn't rewritten: \(reason)", nil)
        }
    }

    private func noteWhatWorkedByHand(
        _ command: KitCommand,
        of kit: Kit,
        script: String,
        failureReason: String,
        recording: ScreenWorkForTurn.FinishedSubtaskRecording
    ) async -> (resultSentence: String, chatNote: String?)? {
        guard !recording.stepRecordLines.isEmpty else { return nil }
        var notedCommand = command
        notedCommand.body = KitCommandWriter.bodyWithHandRunNote(
            command.body,
            failureReason: failureReason,
            stepRecordLines: recording.stepRecordLines,
            date: currentDate()
        )
        let draft = KitCommandDraft(command: notedCommand, script: script.isEmpty ? nil : script, applicationBundleIdentifiers: [], websiteHosts: [])
        switch await save(
            draft,
            request: KitSaveRequest(repairing: command, inputsThisTime: [:]),
            intoKitSlug: kit.slug,
            changeSummary: "noted how “\(command.name)” was done by hand"
        ) {
        case let .saved(commandReference, kitName, _, _):
            return (
                "\(commandReference) is written by hand, so its script was kept; what worked by hand is now noted with it for next time.",
                "noted in the \(kitName) kit how “\(command.name)” was done by hand"
            )
        case let .notSaved(reason):
            return ("what worked by hand wasn't noted with \(kit.slug)/\(command.slug): \(reason)", nil)
        }
    }
}

// MARK: - save_command

/// Saves a shell script the Elf wrote as a terminal command in one of the
/// Elfs' kits — kept only when it passes elfhub's check and its first run
/// (with `test_inputs`) works.
@MainActor
struct SaveCommandTool: ElfTool {
    static let toolName = "save_command"
    static let maximumScriptCharacters = 32_000

    static let toolDefinition = LanguageModelToolDefinition(
        name: toolName,
        description: "Save a shell script (sh; osascript works inside it) as a terminal command in a kit, so you and every other Elf can run it later with kit. Use it for a job done with commands that's likely to come back. elfhub checks it and runs it once with test_inputs; it's kept only if both work, and the result says why not. Inputs reach the script as $ELFHUB_INPUT_<NAME> (\"file-name\" → $ELFHUB_INPUT_FILE_NAME); its last line of output is its result. For steps on the screen, use hand_to_screen_agent's save_as instead.",
        inputSchema: [
            "type": "object",
            "properties": [
                "kit": ["type": "string", "description": "the kit it belongs in, by what it's about (\"Files\", \"GitHub\")"],
                "command": ["type": "string", "description": "the command's name, a few words"],
                "description": ["type": "string", "description": "what it does, in a sentence"],
                "inputs": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": ["name": ["type": "string"], "description": ["type": "string"]],
                        "required": ["name"],
                    ],
                ],
                "script": ["type": "string", "description": "the run.sh, run with /bin/sh in the command's folder"],
                "test_inputs": ["type": "object", "description": "the inputs for its first run", "additionalProperties": ["type": "string"]],
            ],
            "required": ["kit", "command", "description", "script"],
        ]
    )

    let saver: KitCommandSaver
    let runner: KitCommandRunner

    let group = ElfToolGroup.kits
    let resultFeedsBackToModel = true
    var definition: LanguageModelToolDefinition { Self.toolDefinition }

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let parsedObject = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any] ?? [:]
        let kitName = (parsedObject["kit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let script = parsedObject["script"] as? String ?? ""
        guard var saveRequest = KitSaveRequest(saveAsObject: parsedObject), !kitName.isEmpty else {
            return .failure("say the kit and the command's name.")
        }
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure("the script is empty.")
        }
        guard script.count <= Self.maximumScriptCharacters else {
            return .failure("the script is over \(Self.maximumScriptCharacters) characters; keep a command short.")
        }
        saveRequest.kitName = kitName
        let testInputs = KitTool.stringValues(of: parsedObject["test_inputs"])
        let command = KitCommand(
            slug: ElfSkill.slug(forName: saveRequest.commandName, fallback: "command"),
            name: KitCommandWriter.oneLine(saveRequest.commandName),
            description: KitCommandWriter.oneLine(saveRequest.description),
            kind: .terminal,
            inputs: saveRequest.inputs.map { KitCommandInput(name: $0.name, description: $0.description) },
            outputs: "",
            doneWhen: "",
            timeoutInSeconds: KitCommand.defaultTimeoutInSeconds,
            body: "Written by an Elf."
        )
        let draft = KitCommandDraft(
            command: command,
            script: script.hasSuffix("\n") ? script : script + "\n",
            applicationBundleIdentifiers: [],
            websiteHosts: []
        )
        let elfName = context.elf.configuration.identity.name
        let saveOutcome = await saver.save(draft, request: saveRequest, trialRun: { commandReference in
            await runner.run(commandReference, inputs: testInputs, startedBy: .elf(name: elfName))
        })
        try Task.checkCancellation()
        switch saveOutcome {
        case let .saved(commandReference, savedKitName, _, replacedEarlierVersion):
            return ElfToolOutcome(
                resultText: "saved as \(commandReference)\(replacedEarlierVersion ? " (replacing its earlier version)" : "") — it passed the check and its first run worked. Run it with kit.",
                chatNotes: ["added “\(command.name)” to the \(savedKitName) kit"]
            )
        case let .notSaved(reason):
            return .failure("not saved: \(reason)")
        }
    }
}
