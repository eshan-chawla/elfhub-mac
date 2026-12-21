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
//    • save_command: a shell script (terminal kind) or page code (page kind,
//      run.js) the Elf wrote;
//    • save_screen_steps: steps the screen agent already did this turn, one
//      or more finished sub-tasks as one command, saved after the fact.
//  With "Learn kit commands as Elfs work" on (KitLearningSettings, the
//  default), Elfs save reusable jobs without being asked, and a finished
//  hand-over that wasn't saved reminds the Elf to.
//  Each is saved only if the whole kit then passes its check (KitAuditor)
//  and, for save_command, its first run works, and the kit's trust lets it
//  run with the files on disk after each; otherwise the command is put
//  back as it was (a backup of it, KIT.md and the check in Imports/).
//  Elfs improve any kit but elfhub's built-in ones (which elfhub keeps as
//  shipped and refreshes at launch): their own, and imported ones too — an
//  imported kit keeps its own KIT.md unless the command adds a site or app
//  to it. A command's code is the Elf's only while it is exactly what an
//  Elf's kept save wrote (KitCommandAuthorship: its SHA-256 against the
//  one kept in .stats.json). Any other — written by hand, imported or
//  edited by the user — isn't rewritten from one run's steps (its logic
//  would be lost) nor replaced by a save in a background task (save_command,
//  save_as, save_screen_steps); what worked by hand is noted with it
//  instead, for the screen agent next time, and a note never changes the
//  code. Each change is noted for Settings › Kits.
//

import Foundation
import os

enum KitSaveOutcome: Equatable {
    case saved(reference: KitCommandReference, kitName: String, isNewKit: Bool, replacedEarlierVersion: Bool)
    /// `reason` is what the Elf reads: words a script or the check's reviewer wrote are fenced in it
    /// (the user's card shows them plain, see `SavedKitActivity.finish`).
    case notSaved(reason: String)
}

@MainActor
final class KitCommandSaver {
    private let library: KitLibrary
    private let auditor: KitAuditor
    private let stagingDirectory: URL
    private let applicationName: (String) -> String
    private let currentDate: () -> Date
    /// Kits a save holds now, and the saves waiting for each: a save takes its kit before it reads it for writing and
    /// holds it until it is kept or put back, so a second one neither reads the kit for writing nor writes it in the
    /// window of the first's check and trial run (its placement, which picks the kit, may read the kits before).
    private var kitSlugsBeingSaved: Set<String> = []
    private var savesWaitingByKitSlug: [String: [CheckedContinuation<Void, Never>]] = [:]

    /// Notes that the code now on disk passed the two-run completeness check, so its runs aren't warned by the page's length.
    func recordCompleteListCode(of commandReference: KitCommandReference) {
        guard let savedCode = library.readScript(of: commandReference) else { return }
        library.updateRunStats(of: commandReference) { $0.completeListCodeSHA256 = KitCommandAuthorship.codeSHA256(savedCode) }
    }

    /// Why a save isn't kept when the check passed files that changed while it ran (the user edited the kit meanwhile).
    static let filesChangedDuringCheckReason = "it couldn't be checked: the kit's files changed while it was being checked. Save it again."
    /// Why a save isn't kept when its first run changed the kit's files: what it left was never checked.
    static let trialChangedFilesReason = "its first run left the kit different from what was checked, so it isn't kept. A command must not write into its own folder."
    /// Why a save isn't kept when it couldn't be backed up or written: elfhub's words, never the error's.
    static let couldNotWriteReason = "it couldn't be written into the kit; ask the user to look at it in Settings › Kits."

    /// Why a save isn't written into a command folder that holds Kit Spec's command.json.
    static func describedByACommandJSONReason(_ commandReference: KitCommandReference) -> String {
        "\(commandReference) is described by a command.json (Kit Spec's format) that an Elf's save didn't write, so it was left as it is."
    }

    /// Why a save isn't written into a kit folder whose kit.json elfhub can't read.
    static func unreadableKitJSONReason(kitSlug: String) -> String {
        "the \(kitSlug) kit's kit.json can't be read, so nothing was written into it; ask the user to look at it in Settings › Kits."
    }

    /// Why a Kit Spec save isn't written into a command folder described by a COMMAND.md.
    static func describedByACommandMarkdownReason(_ commandReference: KitCommandReference) -> String {
        "\(commandReference) is described by its COMMAND.md, which a Kit Spec save's command.json would hide, so it was left as it is."
    }

    /// The first app a screen script acts in that isn't a browser (its --app), the command.json's `app`. A browser
    /// is never a kit's app: its pages are sites, as elfhub's format 1 always kept them.
    static func firstApplicationActedIn(script: String?) -> String? {
        guard let script, let appPattern = try? NSRegularExpression(pattern: #"--app '([^']+)'"#) else { return nil }
        let scriptRange = NSRange(script.startIndex..., in: script)
        for appMatch in appPattern.matches(in: script, range: scriptRange) {
            guard let bundleIdentifierRange = Range(appMatch.range(at: 1), in: script) else { continue }
            let bundleIdentifier = String(script[bundleIdentifierRange])
            if !AccessibilityElementLocator.isBrowser(bundleIdentifier: bundleIdentifier) { return bundleIdentifier }
        }
        return nil
    }

    /// Why a command whose recording clicked something that sends, deletes or buys, found by an id that doesn't say so,
    /// isn't saved into a kit in elfhub's own format.
    static func unstatedHighImpactEffectReason(_ effects: [KitEffect]) -> String {
        "it clicks something that \(KitEffectInference.plainWordsList(effects)) by an id that doesn't say so, and a kit in elfhub's own format can't declare it, so its runs wouldn't ask first."
    }

    /// Why a screen command on a site isn't saved into a Kit Spec kit: Kit Spec's screen commands name the app they act
    /// in, and a browser is never a kit's app.
    static func siteScreenCommandInAKitSpecKitReason(kitName: String) -> String {
        "the \(kitName) kit is in the Kit Spec format, whose screen commands act in an app, not on a site in a browser; save a page command for the site instead."
    }

    /// Why a note isn't written when the command's code changed (or the command went) after the note read it.
    static func codeChangedWhileNotingReason(_ commandReference: KitCommandReference) -> String {
        "\(commandReference) changed while the note was being written, so nothing was noted."
    }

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
    /// given, and keeps it only if both work and the kit may run with its
    /// files as they are after each. Without `mayReplaceHandWrittenCode`
    /// (a background task's save, a repair) it never replaces code that
    /// isn't an Elf's (`KitCommandAuthorship`). A kept save that wrote new
    /// code marks that code as the Elf's. A note (`onlyAddsANote`) changes
    /// only COMMAND.md: the draft carries the code as the note read it, the
    /// save is refused when the code on disk isn't that any more, and it
    /// never marks the code.
    func save(
        _ draft: KitCommandDraft,
        request saveRequest: KitSaveRequest,
        intoKitSlug fixedKitSlug: String? = nil,
        changeSummary: String? = nil,
        mayReplaceHandWrittenCode: Bool = true,
        onlyAddsANote: Bool = false,
        keepsEarlierDetails: Bool = false,
        trialRun: ((KitCommandReference) async -> KitCommandResult)? = nil
    ) async -> KitSaveOutcome {
        let placement = fixedKitSlug.map { KitCommandPlacement(kitSlug: $0) } ?? KitCommandPlacement.choose(
            saveRequest: saveRequest,
            draft: draft,
            kitsInUse: library.readKitsInUse(),
            library: library,
            applicationName: applicationName
        )
        // Taken before the kit is read, so it is read as the save before this one left it.
        await waitForTurn(toSaveIntoKitSlug: placement.kitSlug)
        defer { endTurn(toSaveIntoKitSlug: placement.kitSlug) }
        // A save already stopped when it holds the kit writes nothing, whether it waited or took the kit at once: a
        // turn that waited may come long after the Elf's turn that asked for it ended.
        if Task.isCancelled {
            return .notSaved(reason: "it was stopped before it was written.")
        }
        var kit: Kit
        let isNewKit: Bool
        if let existingKit = library.readKit(slug: placement.kitSlug) {
            if let reasonElfsDontChangeIt = existingKit.reasonElfsDontChangeIt {
                return .notSaved(reason: reasonElfsDontChangeIt)
            }
            kit = existingKit
            isNewKit = false
        } else if library.kitFolderHoldsKitJSON(slug: placement.kitSlug) {
            // A kit.json elfhub can't read is still what elfhub reads for that kit: a KIT.md written beside it would
            // never be read, and the folder isn't a new kit.
            return .notSaved(reason: Self.unreadableKitJSONReason(kitSlug: placement.kitSlug))
        } else {
            // A kit the placement found may be gone by this save's turn (the save before it was put back): it is made
            // again under the name the Elf gave, or under its slug when the save named no kit.
            let newKitName = placement.newKitName ?? saveRequest.kitName ?? placement.kitSlug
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
            // Kit Spec's format for a kit with a site or app to name (the spec's targets), and a page command only on
            // an https page; else elfhub's format 1. Kits already on disk are never rewritten into another format.
            // A screen command needs an app that isn't a browser (Kit Spec's screen commands name the app they act in);
            // one only on a site stays in format 1, which keeps browsers out of a kit's apps.
            let draftNamesATarget = !draft.websiteHosts.isEmpty || !draft.applicationBundleIdentifiers.isEmpty
            let opensAPlainHTTPPage = draft.command.kind == .page && draft.command.pageAddress.lowercased().hasPrefix("http://")
            let isAScreenCommandOnlyOnASite = draft.command.kind == .screen && Self.firstApplicationActedIn(script: draft.script) == nil
            if draftNamesATarget && !opensAPlainHTTPPage && !isAScreenCommandOnlyOnASite {
                kit.format = .kitSpec(version: KitSpecWriter.specVersion)
                kit.version = KitSpecWriter.firstVersion
            }
            isNewKit = true
        }
        let writesKitSpec = kit.format.isKitSpec
        if writesKitSpec, draft.command.kind == .page, draft.command.pageAddress.lowercased().hasPrefix("http://") {
            return .notSaved(reason: "the \(kit.name) kit is in the Kit Spec format, whose page commands open https addresses only.")
        }
        // A control found by its id whose name isn't in the script (a link or row named Delete) is known by the
        // recording alone: a Kit Spec command declares it, and elfhub's format 1, which declares nothing, can't keep it
        // (its first run wouldn't ask).
        let highImpactEffectsOnlyTheRecordingNames = KitEffect.ordered(draft.effectsOfRecordedSteps.filter { recordedEffect in
            KitEffect.highImpactEffects.contains(recordedEffect)
                && !KitEffectInference.effects(of: draft.command, code: draft.script).highImpact.contains(recordedEffect)
        })
        if !writesKitSpec, !highImpactEffectsOnlyTheRecordingNames.isEmpty {
            return .notSaved(reason: Self.unstatedHighImpactEffectReason(highImpactEffectsOnlyTheRecordingNames))
        }
        if writesKitSpec, draft.command.kind == .screen, draft.command.applicationIdentifier.isEmpty,
           Self.firstApplicationActedIn(script: draft.script) == nil {
            return .notSaved(reason: Self.siteScreenCommandInAKitSpecKitReason(kitName: kit.name))
        }
        let kitBeforeThisCommand = kit
        for applicationBundleIdentifier in draft.applicationBundleIdentifiers
            where !kit.applicationBundleIdentifiers.contains(applicationBundleIdentifier) && !AccessibilityElementLocator.isBrowser(bundleIdentifier: applicationBundleIdentifier) {
            kit.applicationBundleIdentifiers.append(applicationBundleIdentifier)
        }
        for websiteHost in draft.websiteHosts where !kit.websiteHosts.contains(websiteHost) {
            kit.websiteHosts.append(websiteHost)
        }
        // KIT.md is written only for a new format-1 kit or one that now covers a new site or app, so an imported kit's
        // own description stays as it is; never for a Kit Spec kit, whose kit.json and SKILL.md every save writes.
        let kitMarkdownToWrite = !writesKitSpec && (isNewKit || kit != kitBeforeThisCommand) ? kit.markdown : nil
        guard let commandReference = KitCommandReference(kitSlug: kit.slug, commandSlug: draft.command.slug) else {
            return .notSaved(reason: "\(draft.command.slug) isn't a name a command can have.")
        }
        // A command.json in the folder is what elfhub reads for the command (parsing or not, `KitLibrary.readCommands`): a
        // format-1 save's COMMAND.md would never be read beside it, and a Kit Spec save replaces only a command.json an
        // Elf's kept save wrote, exactly as it wrote it (a note, which leaves command.json as it is, aside).
        let commandJSONBeforeThisSave = library.readCommandJSON(of: commandReference)
        if library.commandFolderHoldsCommandJSON(commandReference) {
            let elfWroteIt = commandJSONBeforeThisSave.map { KitCommandAuthorship.dataSHA256($0) }
                == library.runStats(forKitSlug: kit.slug)[draft.command.slug]?.elfWrittenCommandJSONSHA256
            guard writesKitSpec, onlyAddsANote || elfWroteIt else {
                return .notSaved(reason: Self.describedByACommandJSONReason(commandReference))
            }
        } else if writesKitSpec, library.commandFolderHoldsCommandMarkdown(commandReference) {
            return .notSaved(reason: Self.describedByACommandMarkdownReason(commandReference))
        }
        let replacesEarlierVersion = kit.command(withSlug: draft.command.slug) != nil
        // The earlier command is read while this save holds the kit, so its details are as the save before this one
        // left them. Only COMMAND.md's details are carried, never the code, so authorship (the mark) is unaffected.
        var commandToWrite = draft.command
        if keepsEarlierDetails, let earlierCommand = kit.command(withSlug: draft.command.slug) {
            commandToWrite = Self.carryingOverDetails(of: earlierCommand, into: draft.command)
        }
        // Kit Spec's files: the command's effects as elfhub works them out from its code (never asked of a model), a
        // screen command's app, and the kit's kit.json (its version bumped) and SKILL.md listing every command.
        var specFilesToWrite: (commandJSON: Data?, kitJSON: Data, skillMarkdown: String)?
        if writesKitSpec {
            commandToWrite.format = .kitSpec(version: KitSpecWriter.specVersion)
            commandToWrite.effects = KitEffect.ordered(Array(
                Set(KitDeclaredEffects.effects(of: commandToWrite, code: draft.script)).union(draft.effectsOfRecordedSteps)
            ))
            if commandToWrite.kind == .screen, commandToWrite.applicationIdentifier.isEmpty,
               let actingApplication = Self.firstApplicationActedIn(script: draft.script) {
                commandToWrite.applicationIdentifier = actingApplication
                if !kit.applicationBundleIdentifiers.contains(actingApplication) { kit.applicationBundleIdentifiers.append(actingApplication) }
            }
            let otherCommands = kit.commands.filter { $0.slug != commandToWrite.slug }
            let kitEffects = KitEffect.allCases.filter { effect in
                kit.effects.contains(effect) || commandToWrite.effects.contains(effect) || otherCommands.contains { $0.effects.contains(effect) }
            }
            let listedCommands = (otherCommands + [commandToWrite]).map { listedCommand in
                KitSpecWriter.ListedCommand(slug: listedCommand.slug, description: listedCommand.description.isEmpty ? listedCommand.name : listedCommand.description,
                                            effects: listedCommand.effects, hasNotes: true)
            }
            specFilesToWrite = (
                commandJSON: onlyAddsANote ? nil : KitSpecWriter.commandJSONData(for: commandToWrite, effects: commandToWrite.effects),
                kitJSON: KitSpecWriter.kitJSONData(
                    name: kit.name,
                    version: isNewKit ? KitSpecWriter.firstVersion : KitSpecWriter.nextPatchVersion(after: kit.version),
                    description: kit.description,
                    websiteHosts: kit.websiteHosts,
                    applicationBundleIdentifiers: kit.applicationBundleIdentifiers,
                    effects: kitEffects
                ),
                skillMarkdown: KitSpecWriter.skillMarkdown(
                    kitSlug: kit.slug, kitName: kit.name, kitDescription: kit.description,
                    commands: listedCommands, earlierSkillMarkdown: library.readSkillMarkdown(ofKitSlug: kit.slug)
                )
            )
        }
        // Read while this save holds the kit, so it is the code as the save before this one left it.
        let codeBeforeThisSave = library.readScript(of: commandReference)
        // Both refusals come before anything is backed up or written.
        if onlyAddsANote {
            // The note read the code before this save held the kit; the user or another save may have changed it (or
            // removed the command) since. Writing the note then would put the code it read back over the newer code.
            guard replacesEarlierVersion, codeBeforeThisSave == draft.script else {
                return .notSaved(reason: Self.codeChangedWhileNotingReason(commandReference))
            }
        } else if !mayReplaceHandWrittenCode {
            // A command is there when its kit lists it or its folder holds code (run.sh or run.js), even beside a
            // COMMAND.md that doesn't parse: someone's code is still there.
            let commandIsThere = replacesEarlierVersion || library.commandFolderHoldsCode(commandReference)
            if commandIsThere, codeBeforeThisSave != draft.script,
               !KitCommandAuthorship.isElfWritten(commandReference, library: library) {
                return .notSaved(reason: KitCommandAuthorship.handWrittenRefusal(commandReference))
            }
        }

        func logCouldNotWrite(_ error: Error) {
            // elfhub's own sentence for the Elf, never the error's words (they can name a path with the user's name or a
            // kit's file names); those go only to this Mac's log.
            companionLogger.error("A kit save couldn't be written (\(kit.slug, privacy: .public)/\(draft.command.slug, privacy: .public)): \(error.localizedDescription, privacy: .private)")
        }
        let backupURL: URL?
        do {
            backupURL = try library.backUpCommand(slug: draft.command.slug, inKitSlug: kit.slug, into: stagingDirectory)
        } catch {
            logCouldNotWrite(error)
            return .notSaved(reason: Self.couldNotWriteReason)
        }
        // Only what this save wrote is put back (its command's folder, KIT.md when it wrote it, and the check's record),
        // so an edit the user made elsewhere in the kit while it was checked stays.
        func putBack(_ reason: String) -> KitSaveOutcome {
            do {
                try library.restoreCommand(
                    slug: draft.command.slug, inKitSlug: kit.slug, fromBackup: backupURL,
                    restoringKitDescriptionFiles: kitMarkdownToWrite != nil || specFilesToWrite != nil
                )
            } catch {
                // The Elf must not take the kit to be as it was: it may still hold this save's command. It reads
                // elfhub's own sentence, never the error's words, which can name a path with the user's name or a kit's
                // file names; those go only to this Mac's log.
                companionLogger.error("A kit save that wasn't kept couldn't be put back (\(kit.slug, privacy: .public)/\(draft.command.slug, privacy: .public)): \(error.localizedDescription, privacy: .private)")
                return .notSaved(reason: "\(reason) The kit couldn't be put back as it was; ask the user to look at it in Settings › Kits.")
            }
            return .notSaved(reason: reason)
        }
        do {
            if let specFilesToWrite {
                try library.writeSpecCommand(
                    slug: commandToWrite.slug, kind: commandToWrite.kind,
                    commandJSON: specFilesToWrite.commandJSON, script: draft.script,
                    notes: commandToWrite.body.isEmpty ? SaveCommandTool.defaultBody + "\n" : commandToWrite.body + "\n",
                    kitJSON: specFilesToWrite.kitJSON, skillMarkdown: specFilesToWrite.skillMarkdown, inKitSlug: kit.slug
                )
            } else {
                try library.writeCommand(commandToWrite, script: draft.script, kitMarkdown: kitMarkdownToWrite, inKitSlug: kit.slug)
            }
            // elfhub's own record of who made the kit, so its source never rests on what its KIT.md says.
            if isNewKit { try library.recordMadeByElf(kitSlug: kit.slug) }
        } catch {
            // Part of the save may be on disk, unchecked, while the Elf is told nothing was saved: it is put back.
            logCouldNotWrite(error)
            return putBack(Self.couldNotWriteReason)
        }
        // The reviewing model's words, about code its author can steer: fenced for the Elf.
        func putBackForFailedCheck(_ failedAuditRecord: KitAuditRecord) -> KitSaveOutcome {
            putBack("it didn't pass elfhub's check: " + KitCommandRunner.fencedCheckReason(failedAuditRecord.reason))
        }

        // The check's verdict is for the files it read, which may be older than the files now (the user edited the kit
        // while it ran), so the save is kept only when the kit may run with the files on disk.
        let checkOutcome = await auditor.check(kitSlug: kit.slug)
        let kitTrustAfterCheck = library.trust(forKitSlug: kit.slug)
        if !kitTrustAfterCheck.allowsRunning {
            if case let .failedCheck(auditRecord) = kitTrustAfterCheck {
                return putBackForFailedCheck(auditRecord)
            }
            switch checkOutcome {
            case let .recorded(auditRecord) where auditRecord.verdict == .failed:
                // Said even when the files changed since: the check read them after this command was written.
                return putBackForFailedCheck(auditRecord)
            case let .couldNotCheck(reason):
                return putBack("it couldn't be checked: \(reason)")
            case .recorded:
                // A pass for files that changed while they were checked.
                return putBack(Self.filesChangedDuringCheckReason)
            }
        }
        // A trial of a command that publishes, sends, buys, deletes or changes an account would really do it, so such
        // a command is kept after its check without one; its first real run asks the user on its card
        // (KitCommandRunner refuses it without that yes anyway).
        if let trialRun, highImpactEffects(of: commandReference).isEmpty {
            let trialResult = await trialRun(commandReference)
            guard trialResult.outcome == .done else {
                // What the script said reaches the Elf in this reason, so it is fenced here, once (a refusal
                // before the run started is elfhub's own and stays plain).
                return putBack("its first run didn't work: \(KitTool.failureReasonForModel(trialResult))")
            }
            // A run that wrote into the kit (its own folder, say) left files that were never checked.
            guard library.trust(forKitSlug: kit.slug).allowsRunning else {
                return putBack(Self.trialChangedFilesReason)
            }
        }

        // Kept: new code is the Elf's from now on (.stats.json is outside the check's fingerprint, so this leaves the
        // kit's trust as it is). A note never marks the code, and a save that kept the code leaves the mark as it was.
        if !onlyAddsANote, let savedCode = draft.script, savedCode != codeBeforeThisSave {
            library.updateRunStats(of: commandReference) { $0.elfWrittenCodeSHA256 = KitCommandAuthorship.codeSHA256(savedCode) }
        }
        if let writtenCommandJSON = specFilesToWrite?.commandJSON {
            library.updateRunStats(of: commandReference) { $0.elfWrittenCommandJSONSHA256 = KitCommandAuthorship.dataSHA256(writtenCommandJSON) }
        }
        if let backupURL {
            if replacesEarlierVersion {
                try? library.keepEarlierVersion(ofCommandSlug: draft.command.slug, inKitSlug: kit.slug, fromBackup: backupURL, date: currentDate())
            }
            try? FileManager.default.removeItem(at: backupURL)
        }
        library.recordElfChange(
            changeSummary ?? (replacesEarlierVersion ? "replaced “\(commandToWrite.name)”" : "added “\(commandToWrite.name)”"),
            forKitSlug: kit.slug,
            at: currentDate()
        )
        return .saved(reference: commandReference, kitName: kit.name, isNewKit: isNewKit, replacedEarlierVersion: replacesEarlierVersion)
    }

    /// The effects of a saved command that ask the user on its card every run (as its files are now).
    func highImpactEffects(of commandReference: KitCommandReference) -> [KitEffect] {
        guard let (kit, command) = library.command(commandReference) else { return [] }
        return KitEffectInference.effects(of: command, in: kit, library: library).highImpact
    }

    /// `newCommand` with what an earlier command of the same kind had and the new one leaves out, so replacing a command's
    /// code doesn't drop its details (a repair that made an optional input required, say): the earlier name and timeout,
    /// the earlier description of each input the new one names (inputs it doesn't name are dropped: its code doesn't
    /// take them), the earlier outputs, done-when and description when the new one's are empty, and the earlier hints
    /// when the new ones are `SaveCommandTool.defaultBody`. Its slug, kind and page address are the new command's, and
    /// another kind of command is another command: nothing is carried. Never touches code.
    static func carryingOverDetails(of earlierCommand: KitCommand, into newCommand: KitCommand) -> KitCommand {
        guard earlierCommand.kind == newCommand.kind else {
            return newCommand
        }
        var keptCommand = newCommand
        keptCommand.name = earlierCommand.name
        keptCommand.timeoutInSeconds = earlierCommand.timeoutInSeconds
        keptCommand.inputs = newCommand.inputs.map { newInput in
            guard newInput.description.isEmpty,
                  let earlierInput = earlierCommand.inputs.first(where: { $0.name == newInput.name }) else {
                return newInput
            }
            return KitCommandInput(name: newInput.name, description: earlierInput.description)
        }
        if newCommand.outputs.isEmpty {
            keptCommand.outputs = earlierCommand.outputs
        }
        if newCommand.doneWhen.isEmpty {
            keptCommand.doneWhen = earlierCommand.doneWhen
        }
        if newCommand.description.isEmpty {
            keptCommand.description = earlierCommand.description
        }
        if newCommand.body == SaveCommandTool.defaultBody {
            keptCommand.body = earlierCommand.body
        }
        return keptCommand
    }

    /// Takes the kit at once when no save holds it, else waits behind the saves already waiting for it. Returns only
    /// holding the kit, even when the save was stopped meanwhile, so every call is matched by one `endTurn`.
    private func waitForTurn(toSaveIntoKitSlug kitSlug: String) async {
        guard kitSlugsBeingSaved.contains(kitSlug) else {
            kitSlugsBeingSaved.insert(kitSlug)
            return
        }
        await withCheckedContinuation { continuation in
            savesWaitingByKitSlug[kitSlug, default: []].append(continuation)
        }
    }

    /// Hands the kit to the save that has waited longest (it stays taken, so no save arriving now can go first), or
    /// frees it when none is waiting.
    private func endTurn(toSaveIntoKitSlug kitSlug: String) {
        guard var waitingSaves = savesWaitingByKitSlug[kitSlug], !waitingSaves.isEmpty else {
            kitSlugsBeingSaved.remove(kitSlug)
            return
        }
        let nextSave = waitingSaves.removeFirst()
        savesWaitingByKitSlug[kitSlug] = waitingSaves.isEmpty ? nil : waitingSaves
        nextSave.resume()
    }

    /// The finished sub-task's steps saved as `saveRequest` asks: the
    /// sentence the hand-over's result gets, and the chat's note. Its tools
    /// pass `mayReplaceHandWrittenCode` as their context's origin allows
    /// (`KitCommandAuthorship.mayReplaceHandWrittenCode(savingFrom:)`).
    func saveScreenSteps(
        _ recording: ScreenWorkForTurn.FinishedSubtaskRecording?,
        as saveRequest: KitSaveRequest,
        mayReplaceHandWrittenCode: Bool
    ) async -> (resultSentence: String, chatNote: String?) {
        guard var recording else {
            return ("Not saved as a kit command: the screen agent didn't report it done.", nil)
        }
        if !saveRequest.stepNumbers.isEmpty {
            switch recording.choosingSteps(saveRequest.stepNumbers) {
            case let .success(chosenRecording): recording = chosenRecording
            case let .failure(choiceProblem): return ("Not saved as a kit command: \(choiceProblem.reason)", nil)
            }
        }
        switch KitCommandWriter.screenCommand(
            from: recording.recordedKitSteps,
            saveRequest: saveRequest,
            doneWhen: recording.subtask.doneWhen,
            recordedOn: currentDate()
        ) {
        case let .failure(writerProblem):
            return ("Not saved as a kit command: \(writerProblem.reason)", nil)
        case let .success(draft):
            switch await save(draft, request: saveRequest, mayReplaceHandWrittenCode: mayReplaceHandWrittenCode) {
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

    /// A failed screen or page command the screen agent then did by hand.
    /// A screen command whose code is exactly what an Elf's save wrote
    /// (`KitCommandAuthorship`) is rewritten from the steps that worked
    /// (the earlier version kept), when those steps are the whole job
    /// (`handStepsAreTheWholeJob`); any other — written by hand, imported or
    /// edited by the user, or one whose steps by hand only finished what its
    /// script began —, and any page command, keeps its code and gets what
    /// worked noted with it (the latest few), which the screen agent reads
    /// when the command next goes to it. A failure of the Mac's state
    /// (`isFailureOfTheMacsState`) changes nothing. Never a built-in kit's.
    func repair(
        _ command: KitCommand,
        of kit: Kit,
        inputsThisTime: [String: String],
        failureReason: String,
        actingStepsPerformedByScript: Int,
        recording: ScreenWorkForTurn.FinishedSubtaskRecording?
    ) async -> (resultSentence: String, chatNote: String?)? {
        guard kit.reasonElfsDontChangeIt == nil, command.kind == .screen || command.kind == .page, let recording,
              let commandReference = KitCommandReference(kitSlug: kit.slug, commandSlug: command.slug) else { return nil }
        // An app that wasn't in front, a locked screen or one of elfhub's hard lines: no other code would have done
        // better, so neither a rewrite nor a note.
        guard !Self.isFailureOfTheMacsState(failureReason) else { return nil }
        let isElfWrittenScreenCommand = command.kind == .screen && KitCommandAuthorship.isElfWritten(commandReference, library: library)
        guard isElfWrittenScreenCommand,
              Self.handStepsAreTheWholeJob(recordedSteps: recording.recordedKitSteps, actingStepsPerformedByScript: actingStepsPerformedByScript) else {
            return await noteWhatWorkedByHand(
                command, of: kit, codeAsRead: library.readScript(of: commandReference), inputsThisTime: inputsThisTime,
                failureReason: failureReason, recording: recording,
                whyItsScriptIsKept: isElfWrittenScreenCommand ? "failed part-way and the steps by hand only finished its job" : "is written by hand"
            )
        }
        guard case var .success(draft) = KitCommandWriter.screenCommand(
            from: recording.recordedKitSteps,
            saveRequest: KitSaveRequest(repairing: command, inputsThisTime: inputsThisTime),
            doneWhen: command.doneWhen,
            recordedOn: currentDate()
        ) else { return nil }
        draft.command.name = command.name
        draft.command.description = command.description
        // Checked again once the save holds the kit: the user may edit the code while an earlier save holds it.
        switch await save(
            draft,
            request: KitSaveRequest(repairing: command, inputsThisTime: inputsThisTime),
            intoKitSlug: kit.slug,
            changeSummary: "repaired “\(command.name)” from steps that worked",
            mayReplaceHandWrittenCode: false
        ) {
        case let .saved(commandReference, kitName, _, _):
            return ("\(commandReference) was rewritten from these steps (its earlier version is kept).", "repaired “\(command.name)” in the \(kitName) kit")
        case let .notSaved(reason):
            return ("\(kit.slug)/\(command.slug) wasn't rewritten: \(reason)", nil)
        }
    }

    /// Whether the steps done by hand are the command's whole job, so they may become its script: its script acted
    /// on nothing before it failed, or the steps by hand start by opening an address. Otherwise they began where the
    /// script stopped, and as a script they would be only the job's last part. Opening an app isn't a fresh start: it
    /// brings the app forward with its window and page as they were.
    static func handStepsAreTheWholeJob(recordedSteps: [KitRecordedStep], actingStepsPerformedByScript: Int) -> Bool {
        if actingStepsPerformedByScript == 0 {
            return true
        }
        if case .openWebsite = recordedSteps.first {
            return true
        }
        return false
    }

    /// Whether a run failed because of the Mac rather than its code: the app left the front, the screen locked, or one
    /// of elfhub's hard lines (a private app or website, a page that can't be told, a password field), which the
    /// screen agent keeps too. The executor's own sentences, so the two can't drift apart.
    static func isFailureOfTheMacsState(_ failureReason: String) -> Bool {
        failureReason.hasSuffix(KitScreenActionExecutor.notInFrontEnding)
            || failureReason == KitScreenActionExecutor.screenUnavailableRefusal
            || failureReason.hasSuffix(KitScreenActionExecutor.usersStepEnding)
            || failureReason == KitScreenActionExecutor.passwordFieldTypingRefusal
            || failureReason == KitScreenActionExecutor.passwordFieldKeysRefusal
            || AppAccessLevelPolicy.isLevelRefusal(failureReason)
    }

    private func noteWhatWorkedByHand(
        _ command: KitCommand,
        of kit: Kit,
        codeAsRead: String?,
        inputsThisTime: [String: String],
        failureReason: String,
        recording: ScreenWorkForTurn.FinishedSubtaskRecording,
        whyItsScriptIsKept: String
    ) async -> (resultSentence: String, chatNote: String?)? {
        guard !recording.recordedKitSteps.isEmpty else { return nil }
        var notedCommand = command
        notedCommand.body = KitCommandWriter.bodyWithHandRunNote(
            command.body,
            failureReason: failureReason,
            recordedSteps: recording.recordedKitSteps,
            inputs: KitSaveRequest(repairing: command, inputsThisTime: inputsThisTime).inputs,
            date: currentDate()
        )
        let draft = KitCommandDraft(command: notedCommand, script: codeAsRead, applicationBundleIdentifiers: [], websiteHosts: [])
        // The code was read before the save holds the kit, so the user or another save may change it meanwhile: a note's
        // save is refused then, so it never writes the code it read back over newer code, and it never marks the code.
        switch await save(
            draft,
            request: KitSaveRequest(repairing: command, inputsThisTime: [:]),
            intoKitSlug: kit.slug,
            changeSummary: "noted how “\(command.name)” was done by hand",
            onlyAddsANote: true
        ) {
        case let .saved(commandReference, kitName, _, _):
            return (
                "\(commandReference) \(whyItsScriptIsKept), so its script was kept; what worked by hand is now noted with it for next time.",
                "noted in the \(kitName) kit how “\(command.name)” was done by hand"
            )
        case let .notSaved(reason):
            return ("what worked by hand wasn't noted with \(kit.slug)/\(command.slug): \(reason)", nil)
        }
    }
}

// MARK: - Whose code a command is

/// A command's code is an Elf's only while it is exactly what an Elf's kept
/// save wrote: its SHA-256 equals the one kept in the kit's .stats.json
/// (`KitCommandRunStats.elfWrittenCodeSHA256`). So a command the user
/// edited, one from a .kit (.stats.json is never exported) and one written
/// by hand are hand-written without any rule about them, and a mark that
/// can't be read fails towards "hand-written". Its COMMAND.md (a
/// description, a note) doesn't count: the rule protects the logic. Only
/// an Elf's code is rewritten by a repair or replaced by a save in a
/// background task (save_command, save_as or save_screen_steps).
nonisolated enum KitCommandAuthorship {
    static func codeSHA256(_ code: String) -> String {
        ElfImportValidator.sha256Hex(Data(code.utf8))
    }

    /// A file's SHA-256 as written (a command.json's, `KitCommandRunStats.elfWrittenCommandJSONSHA256`).
    static func dataSHA256(_ fileData: Data) -> String {
        ElfImportValidator.sha256Hex(fileData)
    }

    /// Whether a save made from `origin` may replace code that isn't an Elf's: only in the user's own turn, never in a
    /// background task (a repair, a scheduled run) or anywhere else. save_command, save_as and save_screen_steps all ask.
    static func mayReplaceHandWrittenCode(savingFrom origin: ElfChangeLogEntry.Origin) -> Bool {
        if case .turn = origin {
            return true
        }
        return false
    }

    static func isElfWritten(_ commandReference: KitCommandReference, library: KitLibrary) -> Bool {
        guard let elfWrittenCodeSHA256 = library.runStats(forKitSlug: commandReference.kitSlug)[commandReference.commandSlug]?.elfWrittenCodeSHA256,
              let currentCode = library.readScript(of: commandReference) else { return false }
        return codeSHA256(currentCode) == elfWrittenCodeSHA256
    }

    /// elfhub's own words, with slugs only: plain for the Elf.
    static func handWrittenRefusal(_ commandReference: KitCommandReference) -> String {
        "\(commandReference) was written by hand, so elfhub doesn't rewrite it in the background. Tell the user what was wrong; you can save a command of your own under another name with save_command."
    }
}

// MARK: - save_command

/// Saves a shell script the Elf wrote as a terminal command, or JavaScript
/// as a page command, in one of the Elfs' kits — kept only when it passes
/// elfhub's check and its first run (with `test_inputs`) works.
@MainActor
struct SaveCommandTool: ElfTool {
    static let toolName = "save_command"
    static let maximumScriptCharacters = 32_000
    /// The hints a command saved without any gets, so a replaced command's own hints are told from them.
    static let defaultBody = "Written by an Elf."

    static let toolDefinition = LanguageModelToolDefinition(
        name: toolName,
        description: "Save code as a kit command any Elf can run with kit. elfhub checks it and runs it once with test_inputs; it's kept only if both work, and you get the first run's result. kind terminal: a shell script; inputs come as $KIT_INPUT_<NAME> (\"file-name\" → $KIT_INPUT_FILE_NAME); its last output line is its result. kind page: written after inspect_page, whose result says how. outputs: what it returns, if data. For screen steps, use hand_to_screen_agent's save_as.",
        inputSchema: [
            "type": "object",
            "properties": [
                "kit": ["type": "string", "description": "by topic (\"Files\")"],
                "command": ["type": "string", "description": "its name, a few words"],
                "description": ["type": "string"],
                "inputs": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": ["name": ["type": "string"], "description": ["type": "string", "description": "a few words"]],
                        "required": ["name", "description"],
                    ],
                ],
                "kind": ["type": "string", "enum": ["terminal", "page"]],
                "script": ["type": "string", "description": "run.sh (sh, in a scratch folder; \"$ELFHUB_COMMAND_FOLDER\" is its own folder), or a page command's function body"],
                "page": ["type": "string", "description": "page kind: the address it opens ({input-name}: an input)"],
                "site": ["type": "string", "description": "page kind without page: its host"],
                "outputs": ["type": "string"],
                "test_inputs": ["type": "object", "additionalProperties": ["type": "string"]],
            ],
            "required": ["kit", "command", "description", "script"],
        ]
    )

    let saver: KitCommandSaver
    let runner: KitCommandRunner
    /// Where the save's record goes, for the reply's card (nil: nowhere).
    var reportKitActivity: ((SavedKitActivity) -> Void)? = nil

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
        let kindText = (parsedObject["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let commandKind: KitCommandKind
        switch kindText {
        case "", "terminal": commandKind = .terminal
        case "page": commandKind = .page
        default: return .failure("kind is terminal or page.")
        }
        var pageAddress = ""
        var websiteHosts: [String] = []
        if commandKind == .page {
            switch Self.pageCommandSite(page: parsedObject["page"] as? String, site: parsedObject["site"] as? String) {
            case let .success(pageCommandSite):
                pageAddress = pageCommandSite.pageAddress
                websiteHosts = [pageCommandSite.host]
            case let .failure(siteProblem):
                return .failure(siteProblem.reason)
            }
        }
        var command = KitCommand(
            slug: ElfSkill.slug(forName: saveRequest.commandName, fallback: "command"),
            name: KitCommandWriter.oneLine(saveRequest.commandName),
            description: KitCommandWriter.oneLine(saveRequest.description),
            kind: commandKind,
            inputs: saveRequest.inputs.map { KitCommandInput(name: $0.name, description: $0.description) },
            outputs: "",
            doneWhen: "",
            timeoutInSeconds: KitCommand.defaultTimeoutInSeconds,
            body: Self.defaultBody
        )
        command.pageAddress = pageAddress
        command.outputs = KitCommandWriter.oneLine((parsedObject["outputs"] as? String) ?? "")
        let draft = KitCommandDraft(
            command: command,
            script: script.hasSuffix("\n") ? script : script + "\n",
            applicationBundleIdentifiers: [],
            websiteHosts: websiteHosts
        )
        let elfName = context.elf.configuration.identity.name
        let activityReport = KitActivityReport(
            SavedKitActivity(
                purpose: .save,
                // Not localized: saved; the card words it from `wordedTitle`.
                title: "“\(command.name)” in \(kitName)",
                wordedTitle: .commandInKit(commandName: command.name, kitName: kitName),
                kindName: commandKind.displayName
            ),
            send: reportKitActivity,
            // A save the user didn't ask for shows its card once its trial run starts (something then really runs)
            // or once it is kept; one its check refuses leaves nothing in the chat.
            holdsBackUntilShown: context.kitSavesWereNotAskedFor
        )
        /// The first run's result, kept for the Elf's answer.
        final class TrialRunRecord {
            var result: KitCommandResult?
        }
        let trialRunRecord = TrialRunRecord()
        var wasSecondRunMade = false
        var didSecondRunAgree = false
        var didSecondRunAgreeWithoutTheWholePage = false
        // Only in the user's own turn may a save replace code that isn't an Elf's: a background task (a repair, say)
        // never rewrites a hand-written, imported or edited command.
        let mayReplaceHandWrittenCode = KitCommandAuthorship.mayReplaceHandWrittenCode(savingFrom: context.origin)
        let saveOutcome = await saver.save(draft, request: saveRequest, mayReplaceHandWrittenCode: mayReplaceHandWrittenCode, keepsEarlierDetails: true, trialRun: { commandReference in
            let commandReferenceText = commandReference.description
            activityReport.showHeldBackCard()
            activityReport.addProgressLine(String(
                localized: "checked; first run of \(commandReferenceText)",
                comment: "Kit activity card progress line: a saved command passed its check and runs once."
            ))
            // Set before the run so a failed or stopped one counts too.
            context.turnEffectLedger.recordKitCommandStarted(commandReference.description)
            var trialResult = await runner.run(
                commandReference,
                inputs: testInputs,
                startedBy: .elf(name: elfName),
                onProgress: { progressLine in activityReport.addProgressLine(progressLine) }
            )
            if commandKind.actsOnScreen {
                context.turnEffectLedger.didActOnScreen = true
            }
            // Page code that only reads must get all of a list, not what the
            // page shows at first: a second run with the whole page loaded
            // must not return more. Code that presses or types is never run
            // again, since that would repeat the action.
            if trialResult.outcome == .done, Self.runsSecondTimeWithWholePageLoaded(kind: commandKind, pageCode: script) {
                wasSecondRunMade = true
                activityReport.addProgressLine(String(
                    localized: "second run with the whole page loaded first, to check it gets everything",
                    comment: "Kit activity card progress line: a page command's completeness check."
                ))
                let wholePageResult = await runner.run(
                    commandReference,
                    inputs: testInputs,
                    startedBy: .elf(name: elfName),
                    loadsWholePageFirst: true,
                    onProgress: { progressLine in activityReport.addProgressLine(progressLine) }
                )
                trialResult = Self.completenessChecked(asLoaded: trialResult, wholePageLoaded: wholePageResult)
                // Agreeing proves the code gets everything only when the whole page did load: a load cut short or
                // stopped on an endless page keeps the command but proves nothing (nil: an extension too old to say).
                switch wholePageResult.wholePageLoad {
                case .complete?, nil:
                    didSecondRunAgree = trialResult.outcome == .done
                case .cutShort?, .endless?:
                    didSecondRunAgreeWithoutTheWholePage = trialResult.outcome == .done
                }
            }
            trialRunRecord.result = trialResult
            return trialResult
        })
        try Task.checkCancellation()
        switch saveOutcome {
        case let .saved(commandReference, savedKitName, _, replacedEarlierVersion):
            if didSecondRunAgree {
                saver.recordCompleteListCode(of: commandReference)
            }
            let savedAs = "saved as \(commandReference)\(replacedEarlierVersion ? " (replacing its earlier version)" : "")"
            var resultText: String
            if let trialResult = trialRunRecord.result {
                resultText = "\(savedAs) — it passed the check and its first run worked. Run it with kit."
                resultText += " Its first run returned:\n" + KitTool.resultForModel(of: draft.command, result: trialResult)
            } else {
                // Not tried: a trial would have really sent, posted, bought, deleted or changed an account.
                resultText = "\(savedAs) — it passed the check. Run it with kit. "
                    + Self.highImpactTrialSkippedNote(effects: saver.highImpactEffects(of: commandReference))
            }
            if commandKind == .page, !wasSecondRunMade, trialRunRecord.result != nil {
                resultText += " " + Self.secondRunSkippedNote
            }
            if didSecondRunAgreeWithoutTheWholePage {
                resultText += " " + Self.wholePageNotLoadedNote
            }
            let savedCommandReferenceText = commandReference.description
            activityReport.finish(
                .done,
                result: trialRunRecord.result.map { KitTool.textHidingPersonalNumbersWhileSwitchedOn($0.summary) }
                    ?? String(localized: "saved as \(savedCommandReferenceText)", comment: "Kit activity card result after a command was saved.")
            )
            return ElfToolOutcome(
                resultText: resultText,
                chatNotes: ["added “\(command.name)” to the \(savedKitName) kit"]
            )
        case let .notSaved(reason):
            activityReport.finish(.failed, result: reason)
            // One the user didn't ask for isn't a failure to report: the Elf goes on without mentioning it.
            guard !context.kitSavesWereNotAskedFor else {
                return ElfToolOutcome(resultText: "not saved: \(reason) " + KitLearningSettings.unaskedSaveNotKeptNote)
            }
            return .failure("not saved: \(reason)")
        }
    }

    /// Whether a page command's trial is followed by a run with the whole
    /// page loaded first: only for code that just reads. Code that presses,
    /// types or submits would do it a second time.
    static func runsSecondTimeWithWholePageLoaded(kind: KitCommandKind, pageCode: String) -> Bool {
        kind == .page && !KitPageCodeRules.pageCodeMayChangeThePage(pageCode)
    }

    static let secondRunSkippedNote = "It presses or changes things on its page, so elfhub didn't run it a second time to check that it gets everything."

    /// Said of a command saved without a trial run because a trial would really send, post, buy, delete or change an
    /// account (`KitCommandSaver`): kept after its check, and its first real run asks the user on its card.
    static func highImpactTrialSkippedNote(effects highImpactEffects: [KitEffect]) -> String {
        "It \(KitEffectInference.plainWordsList(highImpactEffects)), so elfhub didn't run it to try it (a trial would really do it): "
            + "it's kept after its check, and its first run asks the user on a card."
    }

    /// Said when the second run agreed but its load of the whole page didn't finish (`KitWholePageLoad.cutShort` or
    /// `.endless`): the command is kept, and not recorded as getting everything.
    static let wholePageNotLoadedNote = "elfhub's check couldn't load its whole page (the page was too long or kept loading more as it was scrolled, or the load ran out of time), so elfhub couldn't confirm that it gets everything."

    /// The first run's result when the run with the whole page loaded
    /// first agrees; else why the command isn't kept.
    static func completenessChecked(asLoaded asLoadedResult: KitCommandResult, wholePageLoaded wholePageResult: KitCommandResult) -> KitCommandResult {
        // The advice below is elfhub's own, so it reaches the Elf plain; only words from the command's second
        // run (a script's or the page's) are fenced, inside the one sentence that holds them.
        func elfhubsOwnFailure(_ summary: String) -> KitCommandResult {
            KitCommandResult(outcome: .failed, summary: summary, summaryIsSafeToPassPlain: true)
        }
        // A list that stopped while its page was out of sight says nothing
        // about the code: the site loads more only on screen.
        if (asLoadedResult.listLoadingProblem != nil && asLoadedResult.loadedWhileHidden)
            || (wholePageResult.listLoadingProblem != nil && wholePageResult.loadedWhileHidden) {
            return elfhubsOwnFailure("its page was out of sight while its list loaded (the small window elfhub shows it in was behind other windows), so the check couldn't tell whether the code gets everything: save it again.")
        }
        if let listLoadingProblem = asLoadedResult.listLoadingProblem ?? wholePageResult.listLoadingProblem {
            return elfhubsOwnFailure(String("\(listLoadingProblem). Wait for the list's first item, then load it with elfhub.loadAll(<one item's selector>) (pass total when the page shows the count), and save it again.".prefix(KitCommandResult.maximumSummaryCharacters)))
        }
        guard wholePageResult.outcome == .done else {
            // Not cut to the usual 600 characters: a cut could drop the fence's closing tag.
            return elfhubsOwnFailure("its second run, with the whole page loaded first, didn't work: \(KitTool.failureReasonForModel(wholePageResult))")
        }
        switch KitCompletenessRules.verdict(asLoadedResultText: asLoadedResult.standardOutput, wholePageResultText: wholePageResult.standardOutput) {
        case .complete:
            return asLoadedResult
        case let .returnsMore(asLoadedCount, wholePageCount):
            return elfhubsOwnFailure(String(KitCompletenessRules.returnsMoreReason(asLoaded: asLoadedCount, wholePageLoaded: wholePageCount).prefix(KitCommandResult.maximumSummaryCharacters)))
        }
    }

    struct PageCommandSiteProblem: Error, Equatable {
        let reason: String
    }

    /// A page command's address (when given) and the host it runs on: the
    /// address's host, else `site` (a bare host, or an address's host).
    static func pageCommandSite(page: String?, site: String?) -> Result<(pageAddress: String, host: String), PageCommandSiteProblem> {
        let trimmedPage = page?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedPage.isEmpty {
            // Inputs aren't known yet, so each {name} is tried as plain text.
            let probeAddress = trimmedPage.replacingOccurrences(of: #"\{[a-z0-9-]+\}"#, with: "x", options: .regularExpression)
            guard let probeURL = KitPageCodeRules.resolvedPageAddress(probeAddress, inputs: [:]),
                  let pageHost = probeURL.host?.lowercased(), !trimmedPage.lowercased().hasPrefix("http://{"),
                  !trimmedPage.lowercased().hasPrefix("https://{") else {
                return .failure(PageCommandSiteProblem(reason: "page must be an http or https address on one site (inputs only after the site, as {name})."))
            }
            return .success((trimmedPage, pageHost))
        }
        let trimmedSite = site?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let siteHost = URL(string: trimmedSite.contains("://") ? trimmedSite : "https://" + trimmedSite)?.host ?? ""
        guard !siteHost.isEmpty, siteHost.contains("."), !siteHost.contains("{") else {
            return .failure(PageCommandSiteProblem(reason: "a page command needs page (the address it opens) or site (the host it runs on)."))
        }
        return .success(("", siteHost))
    }
}

// MARK: - Learning

/// "Learn kit commands as Elfs work" (Settings › Kits), on unless the user
/// turned it off. On: Elfs save jobs that could come back as kit commands
/// without being asked, and repair the ones they recorded. Off: they save
/// only when the user asks, and don't repair.
nonisolated enum KitLearningSettings {
    static let learnsCommandsAutomaticallyKey = "learnsKitCommandsAutomatically"
    /// Ends the tool result of a save the user didn't ask for that wasn't
    /// kept (learning on; `ElfToolContext.kitSavesWereNotAskedFor`): the
    /// user sees no card for it, and the Elf doesn't bring it up.
    static let unaskedSaveNotKeptNote = "The user didn't ask for this save, so don't mention it to them."

    static func learnsCommandsAutomatically(userDefaults: UserDefaults = .standard) -> Bool {
        userDefaults.object(forKey: learnsCommandsAutomaticallyKey) as? Bool ?? true
    }
}

// MARK: - save_screen_steps

/// Saves what the screen agent already did this turn as a screen command:
/// the finished sub-tasks the Elf names, in order, as one command. For a
/// job the Elf didn't mark with save_as, or one done in several hand-overs.
@MainActor
struct SaveScreenStepsTool: ElfTool {
    static let toolName = "save_screen_steps"

    static let toolDefinition = LanguageModelToolDefinition(
        name: toolName,
        description: "Save what the screen agent did this turn as a kit command that elfhub replays next time without it. subtasks: the sub-tasks that did the job, in order (each reported done; default the latest) — several become one command. Name it for the job (\"upload to drive and share\"), not this time's values, and list as inputs the values that change, each with its value this time (typed text, an address, or the exact name of something clicked). Kept only if it passes elfhub's check.",
        inputSchema: [
            "type": "object",
            "properties": [
                "subtasks": ["type": "array", "items": ["type": "integer"], "description": "sub-task numbers in this turn, in order"],
                "steps": KitSaveRequest.stepsSchema,
                "command": ["type": "string", "description": "the command's name, a few words"],
                "description": ["type": "string", "description": "what it does, in a sentence"],
                "kit": ["type": "string", "description": "the kit it belongs in (\"Google Drive\"); left out, the kit for the site or app it worked in"],
                "inputs": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "name": ["type": "string"],
                            "description": ["type": "string"],
                            "value": ["type": "string", "description": "its value this time"],
                        ],
                        "required": ["name"],
                    ],
                ],
            ],
            "required": ["command", "description"],
        ]
    )

    let screenWork: ScreenWorkForTurn
    let commandSaver: KitCommandSaver
    /// Where the save's record goes, for the reply's card (nil: nowhere).
    var reportKitActivity: ((SavedKitActivity) -> Void)? = nil

    let group = ElfToolGroup.kits
    let resultFeedsBackToModel = true
    var definition: LanguageModelToolDefinition { Self.toolDefinition }

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let parsedObject = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any] ?? [:]
        guard var saveRequest = KitSaveRequest(saveAsObject: parsedObject) else {
            return .failure("say the command's name in command.")
        }
        switch Self.stepNumbers(from: parsedObject["steps"]) {
        case let .success(stepNumbers): saveRequest.stepNumbers = stepNumbers
        case let .failure(stepsProblem): return .failure(stepsProblem.reason)
        }
        let requestedNumbers = (parsedObject["subtasks"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue }
        let chosenRecordings: [ScreenWorkForTurn.FinishedSubtaskRecording]
        switch Self.chosenRecordings(requestedNumbers: requestedNumbers, finishedRecordings: screenWork.finishedSubtaskRecordings) {
        case let .success(recordings): chosenRecordings = recordings
        case let .failure(choiceProblem): return .failure(choiceProblem.reason)
        }
        // A save the user didn't ask for shows its card only once it is kept.
        let activityReport = KitActivityReport(
            SavedKitActivity(purpose: .save, title: "“\(saveRequest.commandName)”", kindName: KitCommandKind.screen.displayName),
            send: reportKitActivity,
            holdsBackUntilShown: context.kitSavesWereNotAskedFor
        )
        let chosenSubtaskNumbersText = chosenRecordings.map { String($0.subtaskNumber) }.joined(separator: ", ")
        activityReport.addProgressLine(chosenRecordings.count == 1
            ? String(
                localized: "from sub-task \(chosenSubtaskNumbersText)",
                comment: "Kit activity card progress line: the one screen sub-task a command is saved from."
            )
            : String(
                localized: "from sub-tasks \(chosenSubtaskNumbersText)",
                comment: "Kit activity card progress line: the screen sub-tasks a command is saved from."
            ))
        let saving = await commandSaver.saveScreenSteps(
            Self.combined(chosenRecordings), as: saveRequest,
            mayReplaceHandWrittenCode: KitCommandAuthorship.mayReplaceHandWrittenCode(savingFrom: context.origin)
        )
        try Task.checkCancellation()
        // A chat note comes only with a saved command.
        guard let chatNote = saving.chatNote else {
            activityReport.finish(.failed, result: saving.resultSentence)
            // One the user didn't ask for isn't a failure to report: the Elf goes on without mentioning it.
            guard !context.kitSavesWereNotAskedFor else {
                return ElfToolOutcome(resultText: saving.resultSentence + " " + KitLearningSettings.unaskedSaveNotKeptNote)
            }
            return .failure(saving.resultSentence)
        }
        activityReport.finish(.done, result: chatNote)
        return ElfToolOutcome(resultText: saving.resultSentence, chatNotes: [chatNote])
    }

    struct RecordingChoiceProblem: Error, Equatable {
        let reason: String
    }

    /// `steps` as the Elf gave it: left out, every step ([]); else a non-empty list of whole numbers from 1. Anything
    /// else is refused, never read as every step.
    static func stepNumbers(from stepsValue: Any?) -> Result<[Int], RecordingChoiceProblem> {
        guard let stepsValue else { return .success([]) }
        let refusal = RecordingChoiceProblem(
            reason: "steps must be a list of step numbers (1, 2, …) as the report's \"steps it took\" numbers them; leave it out to save every step."
        )
        guard let stepValues = stepsValue as? [Any], !stepValues.isEmpty else { return .failure(refusal) }
        var stepNumbers: [Int] = []
        for stepValue in stepValues {
            // JSON true and 2.0 also arrive as NSNumber: only a whole number that isn't a boolean counts.
            guard let stepNumber = stepValue as? NSNumber, CFGetTypeID(stepNumber) != CFBooleanGetTypeID(),
                  stepNumber.doubleValue == stepNumber.doubleValue.rounded(), stepNumber.intValue >= 1 else { return .failure(refusal) }
            stepNumbers.append(stepNumber.intValue)
        }
        return .success(stepNumbers)
    }

    /// The finished sub-tasks by number, in the order given (the latest
    /// when none is given); a number that isn't a finished one is refused.
    static func chosenRecordings(
        requestedNumbers: [Int],
        finishedRecordings: [ScreenWorkForTurn.FinishedSubtaskRecording]
    ) -> Result<[ScreenWorkForTurn.FinishedSubtaskRecording], RecordingChoiceProblem> {
        guard let latestRecording = finishedRecordings.last else {
            return .failure(RecordingChoiceProblem(reason: "no sub-task finished in this turn, so there are no steps to save. Hand the job over (with save_as) first."))
        }
        guard !requestedNumbers.isEmpty else { return .success([latestRecording]) }
        var chosenRecordings: [ScreenWorkForTurn.FinishedSubtaskRecording] = []
        for requestedNumber in requestedNumbers {
            guard let matchingRecording = finishedRecordings.first(where: { $0.subtaskNumber == requestedNumber }) else {
                let finishedNumbers = finishedRecordings.map { String($0.subtaskNumber) }.joined(separator: ", ")
                return .failure(RecordingChoiceProblem(reason: "sub-task \(requestedNumber) didn't finish in this turn (finished: \(finishedNumbers))."))
            }
            chosenRecordings.append(matchingRecording)
        }
        return .success(chosenRecordings)
    }

    /// Several finished sub-tasks as one: their steps in order, the last
    /// one's "done when".
    static func combined(_ recordings: [ScreenWorkForTurn.FinishedSubtaskRecording]) -> ScreenWorkForTurn.FinishedSubtaskRecording? {
        guard let lastRecording = recordings.last else { return nil }
        return ScreenWorkForTurn.FinishedSubtaskRecording(
            subtaskNumber: lastRecording.subtaskNumber,
            subtask: lastRecording.subtask,
            recordedKitSteps: recordings.flatMap(\.recordedKitSteps),
            stepRecordLines: recordings.flatMap(\.stepRecordLines),
            // Numbered on through the sub-tasks in order.
            recordedKitStepsByPerformedStep: recordings.flatMap { recording in
                recording.recordedKitStepsByPerformedStep ?? recording.recordedKitSteps.map { [$0] }
            }
        )
    }
}
