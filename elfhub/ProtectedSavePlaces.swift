//
//  ProtectedSavePlaces.swift
//  elfhub
//
//  A2: places where a saved file runs code or unlocks things later — SSH,
//  GnuPG, cloud and Kubernetes credentials, keychains, launch agents and
//  daemons, shell startup files, git settings and hooks, saved logins and
//  /etc. A save there by an Elf's folder tool (write_user_file, inside a
//  folder the user granted) or by the screen agent through a Save dialog
//  (when the dialog's destination can be read) asks on the approval card
//  first (ElfEffectApprovalGate, kind `protected-save`), in every mode:
//  never a refusal (the user's decision), and never "Always allow".
//
//  Places are known by their names wherever they are (a dotfiles folder's
//  .zshrc is the startup file it's linked from), case-insensitively, as
//  the disk compares; a path is judged both as written and where it really
//  lands. The Elf's own folder can't reach any of them (its tools stay
//  inside it), so only the user's granted folders and Save dialogs ask.
//

import AppKit
import ApplicationServices
import Foundation

nonisolated enum ProtectedSavePlaces {
    /// Folders whose files run or unlock things, anywhere in a path.
    static let protectedFolderNames: [String: String] = [
        ".ssh": "SSH keys and settings",
        ".gnupg": "GnuPG keys",
        ".aws": "AWS credentials",
        ".kube": "Kubernetes settings",
        ".husky": "git hooks (husky has git run them)",
    ]

    /// Two folders in a row whose files run or unlock things.
    static let protectedFolderPairs: [(parent: String, child: String, description: String)] = [
        (".config", "gcloud", "Google Cloud credentials"),
        ("library", "keychains", "keychains"),
        ("library", "launchagents", "launch agents (they run at login)"),
        ("library", "launchdaemons", "launch daemons (they run at startup)"),
        (".git", "hooks", "git hooks (git runs them)"),
        (".config", "fish", "fish shell settings (they run in every new terminal)"),
    ]

    /// Files known by their last folders and name, anywhere ("*" at the end
    /// of the name matches any ending: nvim's init.lua and init.vim).
    static let protectedPathEndings: [(components: [String], description: String)] = [
        ([".config", "git", "config"], "git settings (they can run commands)"),
        ([".config", "gh", "hosts.yml"], "GitHub CLI logins"),
        ([".config", "nvim", "init.*"], "Neovim's startup file (it runs when Neovim starts)"),
        ([".docker", "config.json"], "Docker logins"),
        ([".vscode", "tasks.json"], "editor tasks (they run commands)"),
    ]

    /// Files that run or unlock things, by name, anywhere.
    static let protectedFileNames: [String: String] = [
        ".zshrc": "a shell startup file (it runs in every new terminal)",
        ".zprofile": "a shell startup file (it runs in every new terminal)",
        ".zshenv": "a shell startup file (it runs in every new terminal)",
        ".zlogin": "a shell startup file (it runs in every new terminal)",
        ".zlogout": "a shell startup file (it runs when a terminal closes)",
        ".bashrc": "a shell startup file (it runs in every new terminal)",
        ".bash_profile": "a shell startup file (it runs in every new terminal)",
        ".bash_login": "a shell startup file (it runs in every new terminal)",
        ".bash_logout": "a shell startup file (it runs when a terminal closes)",
        ".profile": "a shell startup file (it runs in every new terminal)",
        ".gitconfig": "git settings (they can run commands)",
        ".netrc": "saved logins",
        ".git-credentials": "saved git logins",
        ".envrc": "a folder's startup file (direnv runs it on entering the folder)",
        ".npmrc": "npm settings and logins",
        ".pypirc": "Python package index logins",
        ".tmux.conf": "tmux settings (they can run commands)",
        ".vimrc": "Vim's startup file (it runs when Vim starts)",
    ]

    /// What the protected place is, in plain words, or nil for an ordinary
    /// path. Judged on the path as written and where it really lands.
    static func protectedPlace(forPath path: String) -> String? {
        let expandedPath = (path as NSString).expandingTildeInPath
        if let protectedPlace = protectedPlace(forPathComponents: URL(fileURLWithPath: expandedPath).standardizedFileURL.pathComponents) {
            return protectedPlace
        }
        let resolvedPath = ElfHome.resolvedPath(of: URL(fileURLWithPath: expandedPath))
        if let protectedPlace = protectedPlace(forPathComponents: URL(fileURLWithPath: resolvedPath).pathComponents) {
            return protectedPlace
        }
        // A folder git was set to run hooks from (core.hooksPath).
        let standardizedPath = URL(fileURLWithPath: expandedPath).standardizedFileURL.path
        for hooksFolderPath in configuredGitHooksFolders(forPath: standardizedPath) {
            let hooksFolderPrefix = hooksFolderPath.hasSuffix("/") ? hooksFolderPath : hooksFolderPath + "/"
            if standardizedPath.lowercased().hasPrefix(hooksFolderPrefix.lowercased())
                || resolvedPath.lowercased().hasPrefix(hooksFolderPrefix.lowercased()) {
                return "git hooks (git runs them)"
            }
        }
        return nil
    }

    static func protectedPlace(forPathComponents pathComponents: [String]) -> String? {
        let foldedComponents = pathComponents.map { $0.lowercased() }
        // /etc is /private/etc on a Mac.
        if foldedComponents.count >= 2, foldedComponents[0] == "/", foldedComponents[1] == "etc" {
            return "system settings in /etc"
        }
        if foldedComponents.count >= 3, foldedComponents[0] == "/", foldedComponents[1] == "private", foldedComponents[2] == "etc" {
            return "system settings in /etc"
        }
        for foldedComponent in foldedComponents.dropLast() {
            if let description = protectedFolderNames[foldedComponent] { return description }
        }
        for componentIndex in foldedComponents.indices.dropLast() {
            let parentComponent = foldedComponents[componentIndex]
            let childComponent = foldedComponents[componentIndex + 1]
            // The pair must hold the file: the child can't be the file itself.
            guard componentIndex + 1 < foldedComponents.count - 1 else { continue }
            if let protectedPair = protectedFolderPairs.first(where: { $0.parent == parentComponent && $0.child == childComponent }) {
                return protectedPair.description
            }
        }
        guard let fileName = foldedComponents.last else { return nil }
        if let description = protectedFileNames[fileName] { return description }
        for protectedPathEnding in protectedPathEndings where pathEnds(foldedComponents, with: protectedPathEnding.components) {
            return protectedPathEnding.description
        }
        // A repository's own git settings can run commands too.
        if fileName == "config", foldedComponents.dropLast().last == ".git" {
            return "a repository's git settings (they can run commands)"
        }
        return nil
    }

    /// Files that hold logins, tokens or keys: their card and a parked task
    /// show only line numbers and key names, never values.
    static let credentialFileNames: Set<String> = [".netrc", ".git-credentials", ".npmrc", ".pypirc"]
    static let credentialPathEndings: [[String]] = [[".aws", "credentials"], [".docker", "config.json"], [".config", "gh", "hosts.yml"]]
    /// What's in .ssh that isn't a key: settings and public keys.
    static let sshFilesThatArentKeys: Set<String> = ["config", "known_hosts", "known_hosts.old", "authorized_keys", "authorized_keys2", "environment", "rc"]

    /// How a credential file's values are hidden, or nil when it isn't one.
    static func credentialMasking(forPath path: String) -> ProtectedSaveDiff.ValueMasking? {
        let foldedComponents = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.pathComponents.map { $0.lowercased() }
        guard let fileName = foldedComponents.last else { return nil }
        if fileName == ".netrc" { return .netrcWords }
        if credentialFileNames.contains(fileName) { return .keyNames }
        if credentialPathEndings.contains(where: { pathEnds(foldedComponents, with: $0) }) { return .keyNames }
        if foldedComponents.dropLast().contains(".ssh"), !sshFilesThatArentKeys.contains(fileName), !fileName.hasSuffix(".pub") {
            return .everything
        }
        return nil
    }

    /// Whether the path's last components are these ("*" ends a name pattern).
    static func pathEnds(_ foldedComponents: [String], with endingComponents: [String]) -> Bool {
        guard foldedComponents.count >= endingComponents.count else { return false }
        for (pathComponent, endingComponent) in zip(foldedComponents.suffix(endingComponents.count), endingComponents) {
            if endingComponent.hasSuffix("*") {
                guard pathComponent.hasPrefix(String(endingComponent.dropLast())) else { return false }
            } else if pathComponent != endingComponent {
                return false
            }
        }
        return true
    }

    /// The folders git runs hooks from by its `core.hooksPath` setting, read
    /// from the user's git settings and the settings of the repository the
    /// path is in (a relative setting is the repository's own folder).
    static func configuredGitHooksFolders(
        forPath expandedPath: String,
        homeDirectoryPath: String = NSHomeDirectory(),
        readText: (String) -> String? = { try? String(contentsOfFile: $0, encoding: .utf8) }
    ) -> [String] {
        var repositoryRootPath: String?
        var repositoryHooksPaths: [String] = []
        var folderURL = URL(fileURLWithPath: expandedPath).deletingLastPathComponent()
        while folderURL.path != "/" {
            if let repositoryConfigText = readText(folderURL.appendingPathComponent(".git/config").path) {
                repositoryRootPath = folderURL.path
                repositoryHooksPaths = hooksPathSettings(in: repositoryConfigText)
                break
            }
            folderURL.deleteLastPathComponent()
        }
        let userHooksPaths = [
            (homeDirectoryPath as NSString).appendingPathComponent(".gitconfig"),
            (homeDirectoryPath as NSString).appendingPathComponent(".config/git/config"),
        ].compactMap(readText).flatMap(hooksPathSettings(in:))
        return (repositoryHooksPaths + userHooksPaths).compactMap { hooksPath in
            let expandedHooksPath = hooksPath.hasPrefix("~")
                ? (homeDirectoryPath as NSString).appendingPathComponent(String(hooksPath.dropFirst()))
                : hooksPath
            if expandedHooksPath.hasPrefix("/") { return URL(fileURLWithPath: expandedHooksPath).standardizedFileURL.path }
            guard let repositoryRootPath else { return nil }
            return URL(fileURLWithPath: repositoryRootPath).appendingPathComponent(expandedHooksPath).standardizedFileURL.path
        }
    }

    /// The values of `hooksPath = …` lines in a git settings file.
    static func hooksPathSettings(in gitConfigText: String) -> [String] {
        gitConfigText.split(whereSeparator: \.isNewline).compactMap { configLine in
            let parts = configLine.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, parts[0].lowercased() == "hookspath", !parts[1].isEmpty else { return nil }
            return parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
    }

    /// For a Save dialog whose full folder path can't be read: its file name
    /// and the folder's name alone.
    static func protectedPlace(forFileName fileName: String?, folderName: String?) -> String? {
        let foldedFileName = fileName?.lowercased()
        let foldedFolderName = folderName?.lowercased()
        if let foldedFileName, let description = protectedFileNames[foldedFileName] { return description }
        if let foldedFolderName, let description = protectedFolderNames[foldedFolderName] { return description }
        if let foldedFolderName, let protectedPair = protectedFolderPairs.first(where: { $0.child == foldedFolderName && $0.child != "hooks" }) {
            return protectedPair.description
        }
        if foldedFolderName == "etc" { return "system settings in /etc" }
        if foldedFileName == "config", foldedFolderName == ".git" { return "a repository's git settings (they can run commands)" }
        if let foldedFileName, let foldedFolderName,
           let protectedPathEnding = protectedPathEndings.first(where: { pathEnds([foldedFolderName, foldedFileName], with: Array($0.components.suffix(2))) }) {
            return protectedPathEnding.description
        }
        return nil
    }

    /// Folder names that are a protected place only inside another folder
    /// ("hooks" in .git): with the name alone it can't be told.
    static func folderNameIsAmbiguousWithoutItsPath(_ folderName: String) -> Bool {
        folderName.lowercased() == "hooks"
    }
}

/// A save into a protected place, as the card shows it and as it runs.
nonisolated struct ProtectedSave: Codable, Equatable, Sendable {
    /// The file's full path; for a Save dialog whose folder path can't be
    /// read, nil (the card names the file and folder instead).
    let path: String?
    /// A Save dialog's file name and folder name, as the dialog shows them.
    let dialogFileName: String?
    let dialogFolderName: String?
    /// The app whose Save dialog it is; nil for an Elf's folder tool.
    let dialogApplicationName: String?
    /// What the place is ("SSH keys and settings").
    let protectedPlace: String
    /// The whole new text of an Elf's save; nil for a Save dialog (the app
    /// writes it) and for a credential file, whose text is kept in memory
    /// only (`ProtectedSaveCredentialTexts`) so a parked card never stores it.
    let newText: String?
    /// A credential file's new text, by its SHA-256, in memory only; nil otherwise.
    var newTextSHA256InMemory: String? = nil
    /// The file's content when the card was made (nil: there was no file):
    /// the save goes ahead only while it is still exactly that.
    let previousContentSHA256: String?
    /// What the card shows of the change: every added and removed line.
    let diffSummary: String
    /// Who makes the change, for the change list (an Elf's save only).
    let origin: ElfChangeLogEntry.Origin?

    /// A save by an Elf's folder tool, with its diff from the file as it is now.
    /// `previousContent` is the file's bytes as they are now (nil: no file).
    /// A credential file's values are hidden on the card, and its new text is
    /// kept in memory only, out of the payload a parked task saves.
    @MainActor
    static func elfSave(path: String, protectedPlace: String, previousContent: Data?, newText: String, origin: ElfChangeLogEntry.Origin) -> ProtectedSave {
        let previousText = previousContent.flatMap { String(data: $0, encoding: .utf8) }
        let valueMasking = ProtectedSavePlaces.credentialMasking(forPath: path)
        var protectedSave = ProtectedSave(
            path: path,
            dialogFileName: nil,
            dialogFolderName: nil,
            dialogApplicationName: nil,
            protectedPlace: protectedPlace,
            newText: valueMasking == nil ? newText : nil,
            previousContentSHA256: previousContent.map { ElfChangeLog.sha256(of: $0) },
            diffSummary: ProtectedSaveDiff.summary(previousText: previousText, newText: newText, valueMasking: valueMasking),
            origin: origin
        )
        if valueMasking != nil {
            protectedSave.newTextSHA256InMemory = ProtectedSaveCredentialTexts.keep(newText)
        }
        return protectedSave
    }

    /// The text this save writes: its own, or a credential file's from memory.
    @MainActor
    var textToSave: String? {
        newText ?? newTextSHA256InMemory.flatMap(ProtectedSaveCredentialTexts.text(forSHA256:))
    }

    /// A save through an app's Save dialog.
    static func dialogSave(_ destination: SaveDialogDestination, protectedPlace: String) -> ProtectedSave {
        ProtectedSave(
            path: destination.fullPath,
            dialogFileName: destination.fileName,
            dialogFolderName: destination.folderName,
            dialogApplicationName: destination.applicationName,
            protectedPlace: protectedPlace,
            newText: nil,
            previousContentSHA256: nil,
            diffSummary: "\(destination.applicationName) writes the file; elfhub can't see what it will hold before it's saved.",
            origin: nil
        )
    }
}

/// Every added and removed line of a save, for its card.
nonisolated enum ProtectedSaveDiff {
    /// How a credential file's lines are shown: never their values.
    enum ValueMasking: Equatable, Sendable {
        /// "key = (hidden)", a section's "[name]", braces as they are.
        case keyNames
        /// .netrc's words: "machine … login … password …".
        case netrcWords
        /// A key file: nothing but "(hidden)".
        case everything
    }

    static func summary(previousText: String?, newText: String, valueMasking: ValueMasking? = nil) -> String {
        let newLines = lines(of: newText)
        let hiddenValuesNote = valueMasking == nil ? "" : " (values hidden)"
        guard let previousText else {
            let lineWord = newLines.count == 1 ? "line" : "lines"
            guard let valueMasking else {
                return "A new file, \(newLines.count) \(lineWord):\n" + newLines.map { "+ " + $0 }.joined(separator: "\n")
            }
            return "A new file, \(newLines.count) \(lineWord)\(hiddenValuesNote):\n"
                + newLines.enumerated().map { "+ line \($0.offset + 1): " + maskedLine($0.element, valueMasking: valueMasking) }.joined(separator: "\n")
        }
        let previousLines = lines(of: previousText)
        let lineDifference = newLines.difference(from: previousLines)
        var removedLines: [(offset: Int, line: String)] = []
        var addedLines: [(offset: Int, line: String)] = []
        for change in lineDifference {
            switch change {
            case let .remove(offset, line, _): removedLines.append((offset, line))
            case let .insert(offset, line, _): addedLines.append((offset, line))
            }
        }
        guard !removedLines.isEmpty || !addedLines.isEmpty else { return "No change to its text." }
        let countLine = "\(addedLines.count) \(addedLines.count == 1 ? "line" : "lines") added, \(removedLines.count) removed\(hiddenValuesNote):"
        func shown(_ line: String) -> String {
            valueMasking.map { maskedLine(line, valueMasking: $0) } ?? line
        }
        let shownChanges = removedLines.sorted { $0.offset < $1.offset }.map { "− line \($0.offset + 1): " + shown($0.line) }
            + addedLines.sorted { $0.offset < $1.offset }.map { "+ line \($0.offset + 1): " + shown($0.line) }
        return countLine + "\n" + shownChanges.joined(separator: "\n")
    }

    /// A key name is shown only when it can't be a value in disguise: short,
    /// and made of the characters keys are made of.
    private static let keyNamePattern = #"^[A-Za-z0-9_.\-/@ ]{1,40}$"#
    private static let netrcKeywords: Set<String> = ["machine", "default", "login", "password", "account", "macdef"]

    static func maskedLine(_ line: String, valueMasking: ValueMasking) -> String {
        let trimmedLine = line.trimmingCharacters(in: .whitespaces)
        if trimmedLine.isEmpty { return "(blank)" }
        switch valueMasking {
        case .everything:
            return "(hidden)"
        case .netrcWords:
            return trimmedLine.split(whereSeparator: \.isWhitespace)
                .map { netrcKeywords.contains($0.lowercased()) ? String($0) : "…" }
                .joined(separator: " ")
        case .keyNames:
            // Braces and brackets alone (JSON's structure) are shown as they are.
            if trimmedLine.allSatisfy({ "{}[],".contains($0) }) { return trimmedLine }
            // A section's name: "[default]".
            if trimmedLine.hasPrefix("["), trimmedLine.hasSuffix("]") {
                let sectionName = String(trimmedLine.dropFirst().dropLast())
                if sectionName.range(of: keyNamePattern, options: .regularExpression) != nil { return trimmedLine }
            }
            guard let separatorIndex = trimmedLine.firstIndex(where: { $0 == "=" || $0 == ":" }) else { return "(hidden)" }
            let keyName = trimmedLine[..<separatorIndex].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            guard keyName.range(of: keyNamePattern, options: .regularExpression) != nil else { return "(hidden)" }
            return keyName + " " + String(trimmedLine[separatorIndex]) + " (hidden)"
        }
    }

    private static func lines(of text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" }).map(String.init)
    }
}

/// The approval card's kind for a save into a protected place.
nonisolated enum ProtectedSaveEffect: ElfEffectKindDefinition {
    typealias Payload = ProtectedSave
    /// Never offered: each save into such a place is asked about.
    struct AlwaysAllowPattern: Codable, Equatable, Sendable {}

    static let kind = ElfEffectKind(rawValue: "protected-save")
    /// The text is shown with its hidden characters as code points, not refused.
    static let runsCommands = false
    // No spoken answer (spokenYesVerbKeywords stays empty): only the card's
    // buttons or typed words allow a save that runs or unlocks things later.

    // Not localized: the plain words also go to the Elf, and the card's text is the exact payload, saved with a parked
    // task and checked against a fresh rendering before the save runs.
    static func plainWords(for payload: ProtectedSave) -> String {
        "Save a file where it can run or unlock things later"
    }

    static func shownPlainWords(for payload: ProtectedSave) -> String {
        String(
            localized: "Save a file where it can run or unlock things later",
            comment: "Approval card title for a save into a protected place (SSH keys, login items, …)."
        )
    }

    static func displayText(for payload: ProtectedSave) -> String {
        let placeLine: String
        if let path = payload.path {
            placeLine = "Save to " + ElfEffectPayloadText.visibleOnOneLine(path)
        } else {
            let fileName = ElfEffectPayloadText.visibleOnOneLine(payload.dialogFileName ?? "a file")
            let folderName = ElfEffectPayloadText.visibleOnOneLine(payload.dialogFolderName ?? "a folder")
            placeLine = "Save “\(fileName)” in the folder “\(folderName)”"
        }
        let applicationPart = payload.dialogApplicationName.map { " from " + ElfEffectPayloadText.visibleOnOneLine($0) } ?? ""
        // An Elf's save of a credentials file keeps no copy for Undo (`ElfChangeLog.keepsNoUndoCopy`).
        let undoLine = payload.origin != nil && payload.path.map(ElfChangeLog.keepsNoUndoCopy(ofPath:)) == true
            ? "\n" + cantBeUndoneText
            : ""
        return placeLine + applicationPart + " — " + ElfEffectPayloadText.visibleOnOneLine(payload.protectedPlace) + ".\n"
            + ElfEffectPayloadText.visible(payload.diffSummary) + undoLine
    }

    static let cantBeUndoneText = "This can't be undone: elfhub keeps no copy of a credentials file's text."


    static func alwaysAllowOffer(for payload: ProtectedSave) -> ElfEffectAlwaysAllowProposal<AlwaysAllowPattern>? { nil }

    static func pattern(_ pattern: AlwaysAllowPattern, covers payload: ProtectedSave) -> Bool { false }
}

/// Carries out an Elf's approved save into a protected place, exactly the
/// text its card showed, through the Elf's change list (undoable).
@MainActor
final class ProtectedSavePerformer: ElfEffectPerforming {
    typealias Definition = ProtectedSaveEffect

    /// The file is there but can't be read: its change can't be shown, so it isn't saved.
    nonisolated static let unreadableExistingFileReason = "that file is there but can't be read, so its change can't be shown on the card, and it wasn't saved."

    /// Checked when the user allowed it (a parked task's card may be answered
    /// much later): the folder is still granted for writing, the path still
    /// lands where it did, and the file still holds what the diff was made from.
    func preconditionFailure(for payload: ProtectedSave, elf: Elf) async -> String? {
        guard let path = payload.path, payload.origin != nil else {
            return "a Save dialog's save is done by the screen agent's own step."
        }
        guard payload.textToSave != nil else {
            return "its new text was kept only in memory, and elfhub was restarted since the card was shown. ask for it again."
        }
        let currentAccess = (grants: elf.home.readFolderGrants(), forbiddenFolders: [elf.home.directory])
        guard let resolvedURL = try? ElfFolderTools.resolvedURL(
            forUserPath: path,
            grants: currentAccess.grants,
            forWriting: true,
            forbiddenFolders: currentAccess.forbiddenFolders
        ), resolvedURL.path == path else {
            return "that folder isn't shared with the Elf for changes any more."
        }
        if (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            return "the file became a link to somewhere else."
        }
        // A file there that can't be read is never taken for "no file".
        let currentContentSHA256: String?
        if FileManager.default.fileExists(atPath: resolvedURL.path) {
            guard let currentContent = try? Data(contentsOf: resolvedURL) else { return Self.unreadableExistingFileReason }
            currentContentSHA256 = ElfChangeLog.sha256(of: currentContent)
        } else {
            currentContentSHA256 = nil
        }
        guard currentContentSHA256 == payload.previousContentSHA256 else {
            return "the file changed since the card was shown, so the change shown there no longer fits it."
        }
        return nil
    }

    func perform(_ payload: ProtectedSave, approvedRequest: ElfEffectApprovalRequest, elf: Elf) async -> ElfEffectPerformanceResult {
        guard let path = payload.path, let newText = payload.textToSave, let origin = payload.origin else {
            return ElfEffectPerformanceResult(happened: false, resultText: "a Save dialog's save is done by the screen agent's own step.")
        }
        do {
            let fileChange = try ElfChangeLog(home: elf.home).recordWrite(
                path: path,
                newText: newText,
                origin: origin,
                influencedBy: approvedRequest.outsideContentReadThisTurn
            )
            return ElfEffectPerformanceResult(happened: true, resultText: "saved \(path).", fileChanges: [fileChange])
        } catch {
            return ElfEffectPerformanceResult(happened: false, resultText: "couldn't save it: \(error.localizedDescription)")
        }
    }
}

// MARK: - Save dialogs

/// Where a Save dialog would save, as far as Accessibility can tell.
nonisolated struct SaveDialogDestination: Codable, Equatable, Sendable {
    let applicationName: String
    /// The name field's text.
    let fileName: String?
    /// The folder's full path, when the dialog says it.
    let folderPath: String?
    /// The folder's name, as its "Where" menu shows it.
    let folderName: String?

    var fullPath: String? {
        guard let folderPath, let fileName, !fileName.isEmpty else { return nil }
        return URL(fileURLWithPath: folderPath, isDirectory: true).appendingPathComponent(fileName).path
    }

    /// Whether elfhub can tell where this saves: the folder's path or name
    /// is known (and a name alone isn't one that may be protected only
    /// inside another folder, as "hooks" in .git is).
    var isReadable: Bool {
        if folderPath != nil { return true }
        guard let folderName, !folderName.isEmpty else { return false }
        return !ProtectedSavePlaces.folderNameIsAmbiguousWithoutItsPath(folderName)
    }

    /// The protected place this save would write into, or nil.
    var protectedPlace: String? {
        if let fullPath, let protectedPlace = ProtectedSavePlaces.protectedPlace(forPath: fullPath) {
            return protectedPlace
        }
        // A protected folder, whatever the file's name.
        if let folderPath, let protectedPlace = ProtectedSavePlaces.protectedPlace(forPath: (folderPath as NSString).appendingPathComponent("file")) {
            return protectedPlace
        }
        return ProtectedSavePlaces.protectedPlace(forFileName: fileName, folderName: folderName)
    }
}

nonisolated enum SaveDialogRules {
    /// Steps that may press a Save dialog's Save (or its Replace): Return
    /// (any keys held), Space (it presses the focused button), or a click or
    /// press on any button.
    static func mayCommitASaveDialog(_ resolvedAction: ResolvedScreenAction) -> Bool {
        if TerminalCommandRules.pressesReturn(resolvedAction.action) { return true }
        switch resolvedAction.action.withoutModifierKeys {
        case let .key(comboString):
            return ConsentPolicy.canonicalKeyCombo(comboString).split(separator: "+").last == "space"
        case .click, .doubleClick, .pressElement:
            guard let targetElementFacts = resolvedAction.targetElementFacts else { return false }
            return targetElementFacts.isDefaultButton || targetElementFacts.role == kAXButtonRole as String
        default:
            return false
        }
    }

    /// A Save dialog's commit whose folder can't be read: it may be saving anywhere.
    static let unreadableDestinationReason = "I can't read where this Save dialog saves — your step"

    /// A Save dialog's Save into a protected place with no card behind it.
    static let noCardReason = "a save into that place goes ahead only after the user allowed it on its card, so it wasn't saved."

    /// The destination changed between the card and the moment of saving.
    static let changedDestinationReason = "the Save dialog's name or folder changed after the user's card, so it wasn't saved. look again; a new card shows where it would go."
}

/// Reads a Save dialog's destination for a step that may press its Save.
@MainActor
protocol SaveDialogDestinationReading: AnyObject {
    /// The destination when the step's window is a Save dialog, else nil.
    func destination(forStep resolvedAction: ResolvedScreenAction) async -> SaveDialogDestination?
}

/// The unit-test host's reader: never a Save dialog.
@MainActor
final class NoSaveDialogDestinationReader: SaveDialogDestinationReading {
    func destination(forStep resolvedAction: ResolvedScreenAction) async -> SaveDialogDestination? { nil }
}

/// Reads the dialog through Accessibility: the window of the focused
/// element (for Return) or of the element at the step's point, which is a
/// Save dialog when it holds the standard name field.
@MainActor
final class LiveSaveDialogDestinationReader: SaveDialogDestinationReading {
    /// The identifier AppKit's Save panel gives its name field.
    nonisolated static let saveAsNameFieldIdentifier = "saveAsNameTextField"
    nonisolated private static let messagingTimeoutInSeconds: Float = 0.5

    func destination(forStep resolvedAction: ResolvedScreenAction) async -> SaveDialogDestination? {
        let coreGraphicsTargetPoint = resolvedAction.coreGraphicsTargetPoint
        let frontmostName = NSWorkspace.shared.frontmostApplication?.localizedName
        return await Task.detached(priority: .userInitiated) {
            Self.readSynchronously(coreGraphicsTargetPoint: coreGraphicsTargetPoint, frontmostName: frontmostName)
        }.value
    }

    nonisolated private static func readSynchronously(coreGraphicsTargetPoint: CGPoint?, frontmostName: String?) -> SaveDialogDestination? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, messagingTimeoutInSeconds)
        var stepElement: AXUIElement?
        if let coreGraphicsTargetPoint {
            var hitElement: AXUIElement?
            if AXUIElementCopyElementAtPosition(systemWideElement, Float(coreGraphicsTargetPoint.x), Float(coreGraphicsTargetPoint.y), &hitElement) == .success {
                stepElement = hitElement
            }
        } else {
            var focusedElementValue: CFTypeRef?
            if AXUIElementCopyAttributeValue(systemWideElement, kAXFocusedUIElementAttribute as CFString, &focusedElementValue) == .success,
               let focusedElementValue, CFGetTypeID(focusedElementValue) == AXUIElementGetTypeID() {
                stepElement = (focusedElementValue as! AXUIElement)
            }
        }
        guard let stepElement else { return nil }
        AXUIElementSetMessagingTimeout(stepElement, messagingTimeoutInSeconds)
        // The nearest sheet or window holding the step's element: a Save
        // sheet's name field is searched in the sheet, not its document window.
        guard let dialogWindow = nearestSheetOrWindow(of: stepElement) else { return nil }
        var applicationName = frontmostName ?? "the app"
        var owningProcessIdentifier: pid_t = 0
        if AXUIElementGetPid(stepElement, &owningProcessIdentifier) == .success,
           let owningApplication = NSRunningApplication(processIdentifier: owningProcessIdentifier),
           let owningName = owningApplication.localizedName {
            applicationName = owningName
        }
        var nameFieldText: String?
        var popUps: [SaveDialogPopUp] = []
        var visitedElementCount = 0
        func visit(_ element: AXUIElement, depth: Int) {
            guard depth < 12, visitedElementCount < 600 else { return }
            visitedElementCount += 1
            let identifier = stringAttribute(element, "AXIdentifier")
            let role = stringAttribute(element, kAXRoleAttribute as String)
            if identifier == saveAsNameFieldIdentifier, nameFieldText == nil {
                nameFieldText = stringAttribute(element, kAXValueAttribute as String) ?? ""
            }
            if role == kAXPopUpButtonRole as String, let popUpValue = stringAttribute(element, kAXValueAttribute as String) {
                let labels = [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute].compactMap { stringAttribute(element, $0 as String) }
                popUps.append(SaveDialogPopUp(value: popUpValue, labels: labels, fileURL: urlAttribute(element, kAXURLAttribute as String)))
            }
            var childrenValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenValue) == .success,
                  let children = childrenValue as? [AXUIElement] else { return }
            for child in children { visit(child, depth: depth + 1) }
        }
        visit(dialogWindow, depth: 0)
        // Only a Save dialog has the name field.
        guard nameFieldText != nil else { return nil }
        let folder = SaveDialogFolder.read(popUps: popUps, windowDocumentURL: urlAttribute(dialogWindow, kAXDocumentAttribute as String))
        return SaveDialogDestination(applicationName: applicationName, fileName: nameFieldText, folderPath: folder.folderPath, folderName: folder.folderName)
    }

    nonisolated private static func nearestSheetOrWindow(of element: AXUIElement) -> AXUIElement? {
        var currentElement = element
        for _ in 0..<40 {
            let role = stringAttribute(currentElement, kAXRoleAttribute as String)
            if role == kAXSheetRole as String || role == kAXWindowRole as String { return currentElement }
            var parentValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(currentElement, kAXParentAttribute as CFString, &parentValue) == .success,
                  let parentValue, CFGetTypeID(parentValue) == AXUIElementGetTypeID() else { break }
            currentElement = parentValue as! AXUIElement
        }
        var windowValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &windowValue) == .success,
              let windowValue, CFGetTypeID(windowValue) == AXUIElementGetTypeID() else { return nil }
        return (windowValue as! AXUIElement)
    }

    nonisolated private static func stringAttribute(_ element: AXUIElement, _ attributeName: String) -> String? {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success else { return nil }
        return attributeValue as? String
    }

    nonisolated private static func urlAttribute(_ element: AXUIElement, _ attributeName: String) -> URL? {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success else { return nil }
        if let urlValue = attributeValue as? URL { return urlValue }
        if let addressValue = attributeValue as? String { return URL(string: addressValue) }
        return nil
    }
}

/// A pop-up menu in a Save dialog, as Accessibility describes it.
nonisolated struct SaveDialogPopUp: Equatable, Sendable {
    /// What it shows (the "Where" menu: the folder's name).
    let value: String
    /// Its description, title and help, in the Mac's language.
    let labels: [String]
    /// Its file address, when it gives one (the "Where" menu may).
    let fileURL: URL?
}

/// Which folder a Save dialog saves into, in any language: a menu's file
/// address, else the window's document address, else the menu labelled
/// "Where" (English), the one menu there is, or a menu naming a protected
/// folder. Nil for both when it can't be told.
nonisolated enum SaveDialogFolder {
    static func read(popUps: [SaveDialogPopUp], windowDocumentURL: URL?) -> (folderPath: String?, folderName: String?) {
        if let addressedPopUp = popUps.first(where: { $0.fileURL?.isFileURL == true }), let folderURL = addressedPopUp.fileURL {
            return (folderURL.path, addressedPopUp.value.isEmpty ? folderURL.lastPathComponent : addressedPopUp.value)
        }
        if let windowDocumentURL, windowDocumentURL.isFileURL {
            // The window's document is the folder shown, or a file in it.
            var isDirectory: ObjCBool = false
            let pointsAtAFolder = windowDocumentURL.hasDirectoryPath
                || (FileManager.default.fileExists(atPath: windowDocumentURL.path, isDirectory: &isDirectory) && isDirectory.boolValue)
            let folderURL = pointsAtAFolder ? windowDocumentURL : windowDocumentURL.deletingLastPathComponent()
            return (folderURL.path, folderURL.lastPathComponent)
        }
        let namedPopUps = popUps.filter { !$0.value.isEmpty }
        if let wherePopUp = namedPopUps.first(where: { popUp in popUp.labels.contains { $0.lowercased().contains("where") } }) {
            return (nil, wherePopUp.value)
        }
        if namedPopUps.count == 1 { return (nil, namedPopUps[0].value) }
        if let protectedPopUp = namedPopUps.first(where: { ProtectedSavePlaces.protectedPlace(forFileName: nil, folderName: $0.value) != nil }) {
            return (nil, protectedPopUp.value)
        }
        return (nil, nil)
    }
}

/// A credential file's new text, kept in memory only between its card and
/// its save, by its SHA-256: the card and a parked task's saved payload
/// never hold it. Gone when elfhub quits (the save is then asked again).
@MainActor
enum ProtectedSaveCredentialTexts {
    private static var textsBySHA256: [String: String] = [:]

    static func keep(_ text: String) -> String {
        let textSHA256 = ElfChangeLog.sha256(of: Data(text.utf8))
        textsBySHA256[textSHA256] = text
        return textSHA256
    }

    static func text(forSHA256 textSHA256: String) -> String? {
        textsBySHA256[textSHA256]
    }
}
