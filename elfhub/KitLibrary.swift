//
//  KitLibrary.swift
//  elfhub
//
//  The Kits folder (~/Library/Application Support/elfhub/Kits, beside the
//  Elfs folder — ElfManager treats every folder inside Elfs/ as an Elf) and
//  the only code that touches it, as ElfHome is for an Elf's folder: it
//  lists kits and their commands, resolves paths only inside the folder,
//  installs the built-in kits (BuiltInKits) and keeps run counts. It also
//  reads a kit's files for its check and fingerprint and says whether its
//  commands may run (`trust`), keeps the checks and the kits the user
//  turned off, deletes kits to the Trash, and reads and adds .kit files'
//  contents (KitPackage) and official kits from the registry (KitRegistry). A file that doesn't parse is skipped, never
//  written over, and nothing stores an absolute path into the folder. The
//  unit-test host uses a throwaway one.
//

import Foundation

nonisolated enum KitLibraryError: LocalizedError, Equatable {
    case pathOutsideLibrary(String)
    case noSuchCommand(String)
    case noSuchKit(String)
    case kitAlreadyExists(String)
    case cannotDeleteBuiltInKit(String)
    case couldNotPutBack(String)

    var errorDescription: String? {
        switch self {
        case let .pathOutsideLibrary(path):
            return String(localized: "\(path) isn't a place inside the Kits folder.", comment: "Kits error: a path outside the Kits folder.")
        case let .noSuchCommand(reference):
            return String(localized: "There's no command \(reference).", comment: "Kits error: the named kit command doesn't exist.")
        case let .noSuchKit(kitSlug):
            return String(localized: "There's no kit \(kitSlug).", comment: "Kits error: the named kit doesn't exist.")
        case let .kitAlreadyExists(kitSlug):
            return String(localized: "A kit called \(kitSlug) is already here.", comment: "Kits error: a kit with this name exists.")
        case let .cannotDeleteBuiltInKit(kitSlug):
            return String(
                localized: "\(kitSlug) comes with elfhub: it can be turned off, not deleted.",
                comment: "Kits error: built-in kits can't be deleted."
            )
        case let .couldNotPutBack(setAsidePath):
            return String(
                localized: "Couldn't put a file back; the copy is kept at \(setAsidePath).",
                comment: "Kits error: a file couldn't be restored; names where its copy is."
            )
        }
    }
}

/// One thing Elfs changed in a kit ("added “send message”").
nonisolated struct KitElfChange: Codable, Equatable, Sendable {
    var date: Date
    var summary: String
}

nonisolated struct KitLibrary: Equatable, Sendable {
    let directory: URL

    /// The most one file of a .kit may hold, so nothing an import or the
    /// registry can add is affected. A bigger file is never read.
    static let maximumCheckedFileBytes = KitPackage.limits.maximumFileBytes

    static let statsFileName = ".stats.json"

    /// ~/Library/Application Support/elfhub/Kits.
    static var defaultKitsDirectory: URL {
        ElfHome.defaultElfhubDataDirectory.appendingPathComponent("Kits", isDirectory: true)
    }

    // MARK: Reading

    /// Every kit with a KIT.md or a Kit Spec kit.json, sorted by name; hidden
    /// folders are skipped, and so are commands whose COMMAND.md or
    /// command.json doesn't say a known kind.
    func readKits() -> [Kit] {
        let kitFolderURLs = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return kitFolderURLs
            .filter { KitCommandReference.isSlug($0.lastPathComponent) && Self.isDirectory($0) }
            .compactMap { readKit(slug: $0.lastPathComponent) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The kit in the folder: from its kit.json (and SKILL.md) when it has
    /// one — a KIT.md beside it is then not read, and a kit.json that
    /// doesn't read makes no kit rather than falling back to it — else from
    /// its KIT.md. A folder with only a SKILL.md is a plain skill, no kit.
    /// Its source is elfhub's to say (`sourceFromRecords`). Only exactly
    /// named files are read (`exactlyNamedFileURL`).
    func readKit(slug kitSlug: String) -> Kit? {
        guard KitCommandReference.isSlug(kitSlug) else { return nil }
        let kitFolderURL = directory.appendingPathComponent(kitSlug, isDirectory: true)
        let fileNamesInKitFolder = Self.fileNames(inFolder: kitFolderURL)
        var kit: Kit
        if let kitJSONURL = Self.exactlyNamedFileURL(KitSpecFormat.kitFileName, inFolder: kitFolderURL, fileNames: fileNamesInKitFolder) {
            let skillURL = Self.exactlyNamedFileURL(KitSpecFormat.skillFileName, inFolder: kitFolderURL, fileNames: fileNamesInKitFolder)
            guard let kitJSONData = try? Data(contentsOf: kitJSONURL),
                  let specKit = KitSpecFormat.kit(
                      slug: kitSlug,
                      kitJSONData: kitJSONData,
                      skillMarkdown: skillURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) },
                      commands: []
                  ) else { return nil }
            kit = specKit
        } else {
            guard let kitMarkdownURL = Self.exactlyNamedFileURL(Kit.fileName, inFolder: kitFolderURL, fileNames: fileNamesInKitFolder),
                  let kitMarkdown = try? String(contentsOf: kitMarkdownURL, encoding: .utf8) else {
                return nil
            }
            kit = Kit.parse(slug: kitSlug, kitMarkdown: kitMarkdown, commands: [])
        }
        var specVersionOfCommandFiles = Self.specVersionOfLoneCommandFiles
        if case let .kitSpec(kitSpecVersion) = kit.format { specVersionOfCommandFiles = kitSpecVersion }
        kit.commands = readCommands(inKitFolder: kitFolderURL, specVersion: specVersionOfCommandFiles).sorted { $0.slug < $1.slug }
        kit.source = sourceFromRecords(ofKitSlug: kitSlug, kitFolderURL: kitFolderURL, sourceItsFilesMayGive: kit.source)
        return kit
    }

    /// The Kit Spec version a command.json is read as in a kit that doesn't
    /// say one (a format-1 kit with such a command).
    static let specVersionOfLoneCommandFiles = "0.1"

    /// Each command folder's command: from its command.json when it has one
    /// (a COMMAND.md beside it is then not read, and a command.json that
    /// doesn't read makes no command), else from its COMMAND.md; each only
    /// when exactly so named.
    private func readCommands(inKitFolder kitFolderURL: URL, specVersion: String) -> [KitCommand] {
        let commandsFolderURL = kitFolderURL.appendingPathComponent(Kit.commandsFolderName, isDirectory: true)
        let commandFolderURLs = (try? FileManager.default.contentsOfDirectory(
            at: commandsFolderURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return commandFolderURLs
            .filter { KitCommandReference.isSlug($0.lastPathComponent) && Self.isDirectory($0) }
            .compactMap { commandFolderURL in
                let fileNamesInCommandFolder = Self.fileNames(inFolder: commandFolderURL)
                func exactlyNamedFileText(_ fileName: String) -> String? {
                    Self.exactlyNamedFileURL(fileName, inFolder: commandFolderURL, fileNames: fileNamesInCommandFolder)
                        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                }
                if let commandJSONURL = Self.exactlyNamedFileURL(
                    KitSpecFormat.commandFileName, inFolder: commandFolderURL, fileNames: fileNamesInCommandFolder
                ) {
                    guard let commandJSONData = try? Data(contentsOf: commandJSONURL) else { return nil }
                    return KitSpecFormat.command(
                        slug: commandFolderURL.lastPathComponent,
                        commandJSONData: commandJSONData,
                        notesMarkdown: exactlyNamedFileText(KitSpecFormat.notesFileName),
                        briefMarkdown: exactlyNamedFileText(KitSpecFormat.briefFileName),
                        specVersion: specVersion
                    )
                }
                guard let commandMarkdown = exactlyNamedFileText(KitCommand.fileName) else { return nil }
                return KitCommand.parse(slug: commandFolderURL.lastPathComponent, commandMarkdown: commandMarkdown)
            }
    }

    /// The names of the files and folders in a folder, as they are spelled
    /// on disk (links included); empty when it can't be read.
    static func fileNames(inFolder folderURL: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: folderURL.path)) ?? [])
    }

    /// The file of exactly this name in the folder, or nil. On a
    /// case-insensitive volume (APFS's default) a lookup by path also finds
    /// Kit.JSON for kit.json, but the check (`KitStaticChecks`) and a .kit's
    /// reading (`KitPackage`) compare names exactly, so the library reads
    /// only the files they take for a kit's or command's description.
    static func exactlyNamedFileURL(_ fileName: String, inFolder folderURL: URL, fileNames: Set<String>? = nil) -> URL? {
        (fileNames ?? Self.fileNames(inFolder: folderURL)).contains(fileName) ? folderURL.appendingPathComponent(fileName) : nil
    }

    // MARK: Where a kit came from

    /// The hidden record that Elfs made a kit (`recordMadeByElf`): elfhub's
    /// own file, outside the kit's fingerprint, never exported or imported.
    static let madeByElfFileName = ".made-by-elf.json"

    /// Where the kit came from, by elfhub's own records, never by what the
    /// kit's files claim: built in when it has a built-in kit's name and is
    /// the folder `installBuiltInKits` writes (whose KIT.md elfhub writes
    /// over at every launch), read as it writes it — no kit.json or
    /// command.json added, which would be read instead; official when it has the registry's record
    /// (.official.json); made by an Elf when it has .made-by-elf.json. Else
    /// what its files may give (`Kit.parse`: made-by-elf for kits Elfs made
    /// before that record was kept, which grants nothing more), else
    /// third-party.
    private func sourceFromRecords(ofKitSlug kitSlug: String, kitFolderURL: URL, sourceItsFilesMayGive: KitSource) -> KitSource {
        if BuiltInKits.all.contains(where: { $0.slug == kitSlug }),
           let kitMarkdownURL = Self.exactlyNamedFileURL(Kit.fileName, inFolder: kitFolderURL),
           let kitMarkdown = try? String(contentsOf: kitMarkdownURL, encoding: .utf8),
           Kit.markdownSaysBuiltIn(kitMarkdown),
           !Self.holdsKitSpecDescriptionFiles(kitFolderURL: kitFolderURL) {
            return .builtIn
        }
        if readOfficialRecord(forKitSlug: kitSlug) != nil { return .official }
        if FileManager.default.fileExists(atPath: kitFolderURL.appendingPathComponent(Self.madeByElfFileName).path) { return .madeByElf }
        return sourceItsFilesMayGive == .madeByElf ? .madeByElf : .thirdParty
    }

    /// Whether the kit's folder holds a kit.json or any command folder a
    /// command.json (exactly so named, as `readKit` reads them).
    private static func holdsKitSpecDescriptionFiles(kitFolderURL: URL) -> Bool {
        if exactlyNamedFileURL(KitSpecFormat.kitFileName, inFolder: kitFolderURL) != nil { return true }
        let commandsFolderURL = kitFolderURL.appendingPathComponent(Kit.commandsFolderName, isDirectory: true)
        return fileNames(inFolder: commandsFolderURL).contains { commandFolderName in
            exactlyNamedFileURL(KitSpecFormat.commandFileName, inFolder: commandsFolderURL.appendingPathComponent(commandFolderName)) != nil
        }
    }

    /// Keeps the record that Elfs made the kit (a new kit an Elf's save
    /// wrote), so its source never depends on its files.
    func recordMadeByElf(kitSlug: String) throws {
        let recordURL = try resolvedURLInsideLibrary("\(kitSlug)/\(Self.madeByElfFileName)")
        try Self.statsEncoder.encode(["madeByElf": true]).write(to: recordURL, options: .atomic)
    }

    /// The kit and command a reference names, or nil.
    func command(_ commandReference: KitCommandReference) -> (kit: Kit, command: KitCommand)? {
        guard let kit = readKit(slug: commandReference.kitSlug),
              let command = kit.command(withSlug: commandReference.commandSlug) else { return nil }
        return (kit, command)
    }

    /// The command's folder, where its run.sh runs.
    func commandFolderURL(for commandReference: KitCommandReference) throws -> URL {
        try resolvedURLInsideLibrary("\(commandReference.kitSlug)/\(Kit.commandsFolderName)/\(commandReference.commandSlug)")
    }

    // MARK: Paths

    /// A path inside the Kits folder: relative, no "..", and still inside
    /// once symlinks are resolved.
    func resolvedURLInsideLibrary(_ relativePath: String) throws -> URL {
        let trimmedPath = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty, !trimmedPath.hasPrefix("/"), !trimmedPath.hasPrefix("~"),
              !trimmedPath.split(separator: "/").contains("..") else {
            throw KitLibraryError.pathOutsideLibrary(relativePath)
        }
        let candidateURL = directory.appendingPathComponent(trimmedPath)
        let libraryPath = ElfHome.resolvedPath(of: directory)
        let candidatePath = ElfHome.resolvedPath(of: candidateURL)
        guard candidatePath == libraryPath || candidatePath.hasPrefix(libraryPath + "/") else {
            throw KitLibraryError.pathOutsideLibrary(relativePath)
        }
        return candidateURL
    }

    // MARK: Built-in kits

    /// Writes each built-in kit's files when they're missing or differ.
    /// A folder with the same name whose KIT.md isn't a built-in one (the
    /// user's own, or one they imported) is left alone, and so is one whose
    /// KIT.md doesn't parse and a Kit Spec kit with no KIT.md. The built-in
    /// folder with files added (a kit.json or command.json too, which make
    /// it third-party: `sourceFromRecords`) still gets its shipped files
    /// back; what was added stays.
    func installBuiltInKits(_ builtInKits: [BuiltInKit]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for builtInKit in builtInKits {
            let kitFolderURL = try resolvedURLInsideLibrary(builtInKit.slug)
            let kitMarkdownURL = kitFolderURL.appendingPathComponent(Kit.fileName)
            if FileManager.default.fileExists(atPath: kitMarkdownURL.path) {
                guard let existingKitMarkdown = try? String(contentsOf: kitMarkdownURL, encoding: .utf8),
                      Kit.markdownSaysBuiltIn(existingKitMarkdown) else {
                    continue
                }
            } else if FileManager.default.fileExists(atPath: kitFolderURL.appendingPathComponent(KitSpecFormat.kitFileName).path) {
                // A Kit Spec kit the user put at the name is theirs too.
                continue
            }
            for (relativePath, fileText) in builtInKit.files {
                let fileURL = try resolvedURLInsideLibrary("\(builtInKit.slug)/\(relativePath)")
                try Self.writeFileIfChanged(fileText, to: fileURL)
            }
        }
    }

    private static func writeFileIfChanged(_ fileText: String, to fileURL: URL) throws {
        if let existingText = try? String(contentsOf: fileURL, encoding: .utf8), existingText == fileText { return }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileText.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    // MARK: Run counts

    func runStats(forKitSlug kitSlug: String) -> [String: KitCommandRunStats] {
        guard let statsURL = try? resolvedURLInsideLibrary("\(kitSlug)/\(Self.statsFileName)"),
              let statsData = try? Data(contentsOf: statsURL) else { return [:] }
        return (try? Self.statsDecoder.decode([String: KitCommandRunStats].self, from: statsData)) ?? [:]
    }

    /// Counts one run of a command. A count that can't be written is lost,
    /// never an error for the run.
    func recordRun(of commandReference: KitCommandReference, succeeded: Bool, at runDate: Date = Date()) {
        updateRunStats(of: commandReference) { commandStats in
            if succeeded {
                commandStats.successfulRuns += 1
            } else {
                commandStats.failedRuns += 1
            }
            commandStats.lastRunDate = runDate
        }
    }

    /// Changes one command's entry in .stats.json. A change that can't be written is lost, never an error.
    func updateRunStats(of commandReference: KitCommandReference, _ change: (inout KitCommandRunStats) -> Void) {
        guard let statsURL = try? resolvedURLInsideLibrary("\(commandReference.kitSlug)/\(Self.statsFileName)") else { return }
        var statsByCommandSlug = runStats(forKitSlug: commandReference.kitSlug)
        let commandStatsBefore = statsByCommandSlug[commandReference.commandSlug] ?? KitCommandRunStats()
        var commandStats = commandStatsBefore
        change(&commandStats)
        // A change that changes nothing writes nothing (no file for a kit that had none).
        guard commandStats != commandStatsBefore else { return }
        statsByCommandSlug[commandReference.commandSlug] = commandStats
        guard let statsData = try? Self.statsEncoder.encode(statsByCommandSlug) else { return }
        try? statsData.write(to: statsURL, options: .atomic)
    }

    /// Where a page command's page opens: in the background until a run
    /// showed it loads only while shown (or confirmed the background works).
    /// A page found to need showing without the extension's visibility
    /// helper gets a run in the background with it first.
    func pagePlacement(of commandReference: KitCommandReference) -> KitPagePlacement {
        switch runStats(forKitSlug: commandReference.kitSlug)[commandReference.commandSlug]?.pagePlacementLesson {
        case .needsShowing?: return .shownApartUntilTriedWithTheHelper
        case .needsShowingEvenWithTheHelper?: return .shownApart
        case .worksInBackground?: return .backgroundConfirmed
        case nil: return .background
        }
    }

    /// Keeps (or, with nil, forgets) what a run showed about where the
    /// command's page opens. Lives in .stats.json, outside the check's
    /// fingerprint, so it never makes the kit need checking again.
    func recordPagePlacementLesson(_ pagePlacementLesson: KitPagePlacementLesson?, of commandReference: KitCommandReference) {
        updateRunStats(of: commandReference) { $0.pagePlacementLesson = pagePlacementLesson }
    }

    // MARK: Contents and trust

    /// Every file in the kit's folder that its commands could use (hidden
    /// ones too; not .stats.json, .audit.json, .official.json, .made-by-elf.json or Finder's .DS_Store), as
    /// text for its check, and their fingerprint. A link, a file that
    /// isn't text, or a file over 5 MB (which is never read) is a problem
    /// that fails the check.
    func contents(ofKitSlug kitSlug: String) throws -> KitContents {
        guard KitCommandReference.isSlug(kitSlug) else { throw KitLibraryError.pathOutsideLibrary(kitSlug) }
        let kitFolderURL = try resolvedURLInsideLibrary(kitSlug)
        guard Self.isDirectory(kitFolderURL) else { throw KitLibraryError.noSuchKit(kitSlug) }
        guard let folderEnumerator = FileManager.default.enumerator(
            at: kitFolderURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey],
            options: []
        ) else { throw KitLibraryError.noSuchKit(kitSlug) }
        let kitFolderPath = kitFolderURL.standardizedFileURL.path
        var fingerprintLines: [String] = []
        var textFiles: [KitContents.TextFile] = []
        var problems: [KitAuditFinding] = []
        for case let itemURL as URL in folderEnumerator {
            let itemPath = itemURL.standardizedFileURL.path
            guard itemPath.hasPrefix(kitFolderPath + "/") else { continue }
            let relativePath = String(itemPath.dropFirst(kitFolderPath.count + 1))
            let resourceValues = try? itemURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey])
            if Self.isElfhubsOwnFile(atRelativePath: relativePath) {
                // Earlier versions of repaired commands are kept, not run.
                Self.skipDescendantsIfVersionsFolder(relativePath: relativePath, resourceValues: resourceValues, in: folderEnumerator)
                continue
            }
            if resourceValues?.isSymbolicLink == true {
                let linkDestination = (try? FileManager.default.destinationOfSymbolicLink(atPath: itemURL.path)) ?? ""
                fingerprintLines.append("link\t\(relativePath)\t\(linkDestination)")
                // Not localized: findings are fragments after a path, saved in the kit's check record, as KitAudit's are.
                problems.append(KitAuditFinding(path: relativePath, lineNumber: 0, problem: "is a link, which kits can't have", blocksUse: true))
                continue
            }
            if resourceValues?.isDirectory == true { continue }
            // The logical size, so a huge file is never read just to be fingerprinted.
            let fileReadDecision = Self.readDecision(isRegularFile: resourceValues?.isRegularFile == true, fileSize: resourceValues?.fileSize)
            if case let .tooLarge(fileSize) = fileReadDecision {
                Self.appendTooLargeToCheck(relativePath: relativePath, fileSize: fileSize, fingerprintLines: &fingerprintLines, problems: &problems)
                continue
            }
            guard fileReadDecision == .read, let fileData = try? Data(contentsOf: itemURL) else {
                fingerprintLines.append("other\t\(relativePath)")
                problems.append(KitAuditFinding(path: relativePath, lineNumber: 0, problem: "can't be read", blocksUse: true))
                continue
            }
            // The file may have grown between the size check and the read.
            if fileData.count > Self.maximumCheckedFileBytes {
                Self.appendTooLargeToCheck(relativePath: relativePath, fileSize: fileData.count, fingerprintLines: &fingerprintLines, problems: &problems)
                continue
            }
            fingerprintLines.append("file\t\(relativePath)\t\(ElfImportValidator.sha256Hex(fileData))")
            if let fileText = String(data: fileData, encoding: .utf8) {
                textFiles.append(KitContents.TextFile(path: relativePath, text: fileText))
            } else {
                problems.append(KitAuditFinding(path: relativePath, lineNumber: 0, problem: "isn't text, so it can't be checked", blocksUse: true))
            }
        }
        return KitContents(
            textFiles: textFiles.sorted { $0.path < $1.path },
            problems: problems,
            fingerprint: Self.fingerprint(ofLines: fingerprintLines)
        )
    }

    /// elfhub's own files beside a kit's (run counts, its check, its record,
    /// what Elfs changed, earlier versions of commands, Finder's .DS_Store
    /// anywhere): never part of what the kit is, so never checked,
    /// fingerprinted or merged.
    private static func isElfhubsOwnFile(atRelativePath relativePath: String) -> Bool {
        if [statsFileName, KitAuditRecord.fileName, elfChangesFileName, KitOfficialRecord.fileName, madeByElfFileName].contains(relativePath) {
            return true
        }
        if (relativePath as NSString).lastPathComponent == ".DS_Store" { return true }
        return relativePath == versionsFolderName || relativePath.hasPrefix(versionsFolderName + "/")
    }

    /// What's in .versions/ is elfhub's own too, so it isn't walked. Only a
    /// real folder's contents are skipped: after a file or a link, the
    /// enumerator would skip what's in the next folder it comes to instead
    /// (a kit's commands/, unchecked).
    private static func skipDescendantsIfVersionsFolder(
        relativePath: String, resourceValues: URLResourceValues?, in folderEnumerator: FileManager.DirectoryEnumerator
    ) {
        guard relativePath == versionsFolderName, resourceValues?.isDirectory == true, resourceValues?.isSymbolicLink != true else { return }
        folderEnumerator.skipDescendants()
    }

    enum FileReadDecision: Equatable {
        case read
        case tooLarge(Int)
        case doNotRead
    }

    /// Whether a file may be read to be checked. A file whose size can't be
    /// told is never read: fail closed, as for any file that can't be read.
    static func readDecision(isRegularFile: Bool, fileSize: Int?) -> FileReadDecision {
        guard isRegularFile, let fileSize else { return .doNotRead }
        return fileSize > maximumCheckedFileBytes ? .tooLarge(fileSize) : .read
    }

    private static func appendTooLargeToCheck(
        relativePath: String, fileSize: Int, fingerprintLines: inout [String], problems: inout [KitAuditFinding]
    ) {
        fingerprintLines.append("large\t\(relativePath)\t\(fileSize)")
        problems.append(KitAuditFinding(path: relativePath, lineNumber: 0, problem: "is too large to check", blocksUse: true))
    }

    /// The fingerprint a built-in kit has when its files are as shipped.
    static func fingerprint(ofBuiltInKit builtInKit: BuiltInKit) -> String {
        fingerprint(ofLines: builtInKit.files.map { relativePath, fileText in
            "file\t\(relativePath)\t\(ElfImportValidator.sha256Hex(Data(fileText.utf8)))"
        })
    }

    /// The fingerprint `contents` would give a kit made of exactly these
    /// files (path → SHA-256).
    static func fingerprint(ofFileSHA256s fileSHA256s: [String: String]) -> String {
        fingerprint(ofLines: fileSHA256s.map { filePath, fileSHA256 in "file\t\(filePath)\t\(fileSHA256)" })
    }

    private static func fingerprint(ofLines fingerprintLines: [String]) -> String {
        ElfImportValidator.sha256Hex(Data(fingerprintLines.sorted().joined(separator: "\n").utf8))
    }

    /// Whether the kit's commands may run: a built-in kit exactly as
    /// shipped, an official kit exactly as added from the registry, or one
    /// whose saved check passed for its current files.
    func trust(forKitSlug kitSlug: String, builtInKits: [BuiltInKit] = BuiltInKits.all) -> KitTrust {
        guard let kitContents = try? contents(ofKitSlug: kitSlug) else { return .needsCheck }
        if let builtInKit = builtInKits.first(where: { $0.slug == kitSlug }),
           kitContents.problems.isEmpty,
           kitContents.fingerprint == Self.fingerprint(ofBuiltInKit: builtInKit) {
            return .elfhubsOwn
        }
        if let officialRecord = readOfficialRecord(forKitSlug: kitSlug),
           kitContents.problems.isEmpty,
           officialRecord.fingerprint == kitContents.fingerprint {
            return .fromOfficialRegistry(officialRecord)
        }
        guard let auditRecord = readAuditRecord(forKitSlug: kitSlug),
              auditRecord.fingerprint == kitContents.fingerprint else { return .needsCheck }
        return auditRecord.verdict == .passed ? .passedCheck(auditRecord) : .failedCheck(auditRecord)
    }

    func readAuditRecord(forKitSlug kitSlug: String) -> KitAuditRecord? {
        guard let auditURL = try? resolvedURLInsideLibrary("\(kitSlug)/\(KitAuditRecord.fileName)"),
              let auditData = try? Data(contentsOf: auditURL) else { return nil }
        return try? Self.statsDecoder.decode(KitAuditRecord.self, from: auditData)
    }

    func writeAuditRecord(_ auditRecord: KitAuditRecord, forKitSlug kitSlug: String) throws {
        let auditURL = try resolvedURLInsideLibrary("\(kitSlug)/\(KitAuditRecord.fileName)")
        try Self.statsEncoder.encode(auditRecord).write(to: auditURL, options: .atomic)
    }

    // MARK: Official kits

    func readOfficialRecord(forKitSlug kitSlug: String) -> KitOfficialRecord? {
        guard KitCommandReference.isSlug(kitSlug),
              let recordURL = try? resolvedURLInsideLibrary("\(kitSlug)/\(KitOfficialRecord.fileName)"),
              let recordData = try? Data(contentsOf: recordURL) else { return nil }
        return try? Self.statsDecoder.decode(KitOfficialRecord.self, from: recordData)
    }

    /// The slug the registry kit was added as here ("linkedin", or
    /// "linkedin-2" when another kit had the name), or nil.
    func slugOfOfficialKit(registrySlug: String) -> String? {
        let kitSlugs = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter(KitCommandReference.isSlug)
            .sorted()
        return kitSlugs.first { kitSlug in readOfficialRecord(forKitSlug: kitSlug)?.registrySlug == registrySlug }
    }

    /// Every plain file in the kit's folder by path, hidden ones too, for an official kit's update. Not elfhub's own
    /// files beside them (.stats.json, .audit.json, .official.json, .elf-changes.json, .versions/, .DS_Store), and
    /// not a link, a file over maximumCheckedFileBytes or anything that isn't a plain file: those are never read,
    /// and installOfficialKit carries them over as they are.
    func filesForOfficialMerge(ofKitSlug kitSlug: String) throws -> [String: Data] {
        guard KitCommandReference.isSlug(kitSlug) else { throw KitLibraryError.pathOutsideLibrary(kitSlug) }
        let kitFolderURL = try resolvedURLInsideLibrary(kitSlug)
        guard Self.isDirectory(kitFolderURL), let folderEnumerator = FileManager.default.enumerator(
            at: kitFolderURL,
            includingPropertiesForKeys: Array(Self.officialMergeResourceKeys),
            options: []
        ) else { throw KitLibraryError.noSuchKit(kitSlug) }
        let kitFolderPath = kitFolderURL.standardizedFileURL.path
        var filesByPath: [String: Data] = [:]
        for case let itemURL as URL in folderEnumerator {
            let itemPath = itemURL.standardizedFileURL.path
            guard itemPath.hasPrefix(kitFolderPath + "/") else { continue }
            let relativePath = String(itemPath.dropFirst(kitFolderPath.count + 1))
            let resourceValues = try? itemURL.resourceValues(forKeys: Self.officialMergeResourceKeys)
            if Self.isElfhubsOwnFile(atRelativePath: relativePath) {
                Self.skipDescendantsIfVersionsFolder(relativePath: relativePath, resourceValues: resourceValues, in: folderEnumerator)
                continue
            }
            guard Self.isReadForOfficialMerge(resourceValues) else { continue }
            let fileData = try Data(contentsOf: itemURL)
            // It may have grown since its size was read: then it isn't read
            // either, and goes over as it is.
            guard fileData.count <= Self.maximumCheckedFileBytes else { continue }
            filesByPath[relativePath] = fileData
        }
        return filesByPath
    }

    private static let officialMergeResourceKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey]

    /// Whether an official kit's update reads the item to merge it: a plain
    /// file whose size is told and within the limit (readDecision). Links,
    /// anything else and files it won't read are carried over as they are.
    private static func isReadForOfficialMerge(_ resourceValues: URLResourceValues?) -> Bool {
        guard resourceValues?.isSymbolicLink != true else { return false }
        return readDecision(isRegularFile: resourceValues?.isRegularFile == true, fileSize: resourceValues?.fileSize) == .read
    }

    /// Adds an official kit's files as `kitSlug` (with `kitMarkdown` as its
    /// KIT.md when given; a Kit Spec kit's files go in as they are), or puts
    /// them in place of that kit's files when `replacingExistingKit` (an
    /// update). They're
    /// staged first like an import, with the kit's record (.official.json),
    /// so the kit is never in place without it. An update swaps the staged
    /// folder in, in one step, moves into it what filesForOfficialMerge
    /// didn't read from the earlier folder and the new one doesn't have (run
    /// counts, what Elfs changed, earlier versions, links, files too large
    /// to read), then sends the earlier folder to the Trash (`trashItem`).
    /// Nothing of the user's is deleted before the new folder is in place,
    /// and a failure before the swap leaves the kit as it was.
    func installOfficialKit(
        files kitFiles: [(path: String, data: Data)],
        kitMarkdown: String?,
        officialRecord: KitOfficialRecord,
        asSlug kitSlug: String,
        replacingExistingKit: Bool,
        stagingDirectory: URL,
        trashItem: (URL) throws -> Void
    ) throws {
        guard KitCommandReference.isSlug(kitSlug) else { throw KitLibraryError.pathOutsideLibrary(kitSlug) }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let kitFolderURL = try resolvedURLInsideLibrary(kitSlug)
        if replacingExistingKit {
            guard Self.isDirectory(kitFolderURL) else { throw KitLibraryError.noSuchKit(kitSlug) }
        } else {
            guard !fileManager.fileExists(atPath: kitFolderURL.path) else { throw KitLibraryError.kitAlreadyExists(kitSlug) }
        }
        let stagedKitURL = try stagedKitFolder(files: kitFiles, kitMarkdown: kitMarkdown, stagingDirectory: stagingDirectory)
        let stagedFolderIdentity = Self.fileIdentity(atPath: stagedKitURL.path)
        defer {
            // Still there only when something failed. Removed only while it's
            // the folder staged here, never one a swap left part way.
            if Self.fileIdentity(atPath: stagedKitURL.path) == stagedFolderIdentity { try? fileManager.removeItem(at: stagedKitURL) }
        }
        try Self.statsEncoder.encode(officialRecord).write(to: stagedKitURL.appendingPathComponent(KitOfficialRecord.fileName), options: .atomic)
        guard replacingExistingKit else {
            try fileManager.moveItem(at: stagedKitURL, to: kitFolderURL)
            return
        }
        // Hidden, so readKits and slugOfOfficialKit never take it for a kit
        // if it can't be trashed.
        let earlierKitURL = try Self.swapInStagedKitFolder(
            stagedKitURL, forKitFolder: kitFolderURL, earlierFolderName: ".\(kitSlug)-earlier-\(UUID().uuidString)"
        )
        Self.carryOverWhatWasNotRead(from: earlierKitURL, into: kitFolderURL)
        try? trashItem(earlierKitURL)
    }

    /// Puts the staged folder in the kit folder's place and keeps the
    /// earlier folder beside it as `earlierFolderName`, returning where: in
    /// one step (`replaceItem`, FileManager's replaceItemAt) or, if that
    /// fails while both folders are still as they were, in the two moves it
    /// stands for (the earlier folder put back if the second fails). If the
    /// one step went part way, only the earlier folder is moved, from
    /// wherever the swap left it: back to the kit's place if that's empty,
    /// else to its hidden name beside the kit.
    @discardableResult
    static func swapInStagedKitFolder(
        _ stagedKitURL: URL,
        forKitFolder kitFolderURL: URL,
        earlierFolderName: String,
        replaceItem: (_ kitFolderURL: URL, _ stagedKitURL: URL, _ backupItemName: String) throws -> Void = { kitFolderURL, stagedKitURL, backupItemName in
            _ = try FileManager.default.replaceItemAt(kitFolderURL, withItemAt: stagedKitURL, backupItemName: backupItemName, options: .withoutDeletingBackupItem)
        }
    ) throws -> URL {
        let fileManager = FileManager.default
        let earlierKitURL = kitFolderURL.deletingLastPathComponent().appendingPathComponent(earlierFolderName, isDirectory: true)
        let kitFolderIdentity = fileIdentity(atPath: kitFolderURL.path)
        let stagedFolderIdentity = fileIdentity(atPath: stagedKitURL.path)
        do {
            try replaceItem(kitFolderURL, stagedKitURL, earlierFolderName)
        } catch {
            guard kitFolderIdentity != nil, stagedFolderIdentity != nil,
                  fileIdentity(atPath: kitFolderURL.path) == kitFolderIdentity,
                  fileIdentity(atPath: stagedKitURL.path) == stagedFolderIdentity else {
                rescueEarlierFolderLeftElsewhere(
                    identifiedBy: kitFolderIdentity, kitFolderURL: kitFolderURL, stagedKitURL: stagedKitURL,
                    swapError: error, earlierKitURL: earlierKitURL
                )
                throw error
            }
            try fileManager.moveItem(at: kitFolderURL, to: earlierKitURL)
            do {
                try fileManager.moveItem(at: stagedKitURL, to: kitFolderURL)
            } catch {
                try? fileManager.moveItem(at: earlierKitURL, to: kitFolderURL)
                throw error
            }
        }
        return earlierKitURL
    }

    /// The key replaceItemAt's error uses for where it left the original
    /// item (Foundation has no Swift name for it).
    private static let originalItemLocationErrorKey = "NSFileOriginalItemLocationKey"

    /// After a one-step swap that went part way: when the earlier folder is
    /// no longer in the kit's place, it's moved from where the swap left it
    /// (the staged folder's place, or where the error says) back to the
    /// kit's place if nothing is there, so the kit stays where the user sees
    /// it, else (the new folder is there) to its hidden name beside the kit.
    /// Left in staging, it would be deleted with the leftovers at the next
    /// launch (ElfImporter.removeLeftoverStagingFolders).
    private static func rescueEarlierFolderLeftElsewhere(
        identifiedBy kitFolderIdentity: [Int]?,
        kitFolderURL: URL,
        stagedKitURL: URL,
        swapError: Error,
        earlierKitURL: URL
    ) {
        // Still in the kit's place (the swap never started): it stays there.
        guard let kitFolderIdentity, fileIdentity(atPath: kitFolderURL.path) != kitFolderIdentity else { return }
        var possibleLocationURLs = [stagedKitURL]
        if let reportedLocationURL = (swapError as NSError).userInfo[originalItemLocationErrorKey] as? URL {
            possibleLocationURLs.append(reportedLocationURL)
        }
        let isKitsPlaceEmpty = fileIdentity(atPath: kitFolderURL.path) == nil
        let destinationURL = isKitsPlaceEmpty ? kitFolderURL : earlierKitURL
        guard let earlierFolderLocationURL = possibleLocationURLs.first(where: { fileIdentity(atPath: $0.path) == kitFolderIdentity }),
              earlierFolderLocationURL.standardizedFileURL.path != destinationURL.standardizedFileURL.path else { return }
        try? FileManager.default.moveItem(at: earlierFolderLocationURL, to: destinationURL)
    }

    /// Moves into an updated kit's folder what the update didn't read from
    /// the earlier folder and the new one has nothing at: elfhub's own files
    /// (not the record or the check, which were for the earlier files),
    /// links, files too large to read or whose size can't be told, empty
    /// folders, anything that isn't a plain file. What can't be moved stays
    /// in the earlier folder, which goes to the Trash.
    private static func carryOverWhatWasNotRead(from earlierKitURL: URL, into kitFolderURL: URL) {
        let fileManager = FileManager.default
        guard let folderEnumerator = fileManager.enumerator(
            at: earlierKitURL,
            includingPropertiesForKeys: Array(officialMergeResourceKeys),
            options: []
        ) else { return }
        let earlierFolderPath = earlierKitURL.standardizedFileURL.path
        // Every item found first, then moved, so nothing moves under the enumerator.
        var relativePathsToCarryOver: [String] = []
        for case let itemURL as URL in folderEnumerator {
            let itemPath = itemURL.standardizedFileURL.path
            guard itemPath.hasPrefix(earlierFolderPath + "/") else { continue }
            let relativePath = String(itemPath.dropFirst(earlierFolderPath.count + 1))
            let resourceValues = try? itemURL.resourceValues(forKeys: officialMergeResourceKeys)
            if isElfhubsOwnFile(atRelativePath: relativePath) {
                // .versions/ goes over whole.
                skipDescendantsIfVersionsFolder(relativePath: relativePath, resourceValues: resourceValues, in: folderEnumerator)
                let isForTheEarlierFiles = relativePath == KitOfficialRecord.fileName || relativePath == KitAuditRecord.fileName
                if !isForTheEarlierFiles { relativePathsToCarryOver.append(relativePath) }
            } else if resourceValues?.isDirectory == true && resourceValues?.isSymbolicLink != true {
                // An empty folder goes over as it is; what's in one is looked at item by item.
                if ((try? fileManager.contentsOfDirectory(atPath: itemURL.path)) ?? []).isEmpty {
                    relativePathsToCarryOver.append(relativePath)
                }
            } else if !isReadForOfficialMerge(resourceValues) {
                relativePathsToCarryOver.append(relativePath)
            }
        }
        for relativePath in relativePathsToCarryOver {
            let destinationURL = kitFolderURL.appendingPathComponent(relativePath)
            // What the new folder has at the path is the update's (without following a link there).
            guard (try? fileManager.attributesOfItem(atPath: destinationURL.path)) == nil else { continue }
            try? fileManager.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fileManager.moveItem(at: earlierKitURL.appendingPathComponent(relativePath), to: destinationURL)
        }
    }

    /// The volume and file number of what's at the path (nil: nothing), to
    /// tell whether it's still the same folder.
    private static func fileIdentity(atPath path: String) -> [Int]? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let volumeNumber = (attributes[.systemNumber] as? NSNumber)?.intValue,
              let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.intValue else { return nil }
        return [volumeNumber, fileNumber]
    }

    // MARK: Commands Elfs save

    /// Where a repaired command's earlier versions go:
    /// .versions/<command>/<date>/.
    static let versionsFolderName = ".versions"

    /// Writes one command (its COMMAND.md, and its code file — run.sh, or
    /// run.js for a page command — when it has code; a code file it doesn't
    /// use any more is removed) and, when given, the kit's KIT.md — left as
    /// it is otherwise, so an imported kit keeps its own.
    func writeCommand(_ command: KitCommand, script: String?, kitMarkdown: String?, inKitSlug kitSlug: String) throws {
        guard KitCommandReference.isSlug(kitSlug), KitCommandReference.isSlug(command.slug) else {
            throw KitLibraryError.pathOutsideLibrary("\(kitSlug)/\(command.slug)")
        }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let kitFolderURL = try resolvedURLInsideLibrary(kitSlug)
        try fileManager.createDirectory(at: kitFolderURL, withIntermediateDirectories: true)
        if let kitMarkdown {
            try kitMarkdown.write(to: kitFolderURL.appendingPathComponent(Kit.fileName), atomically: true, encoding: .utf8)
        }
        let commandFolderURL = try resolvedURLInsideLibrary("\(kitSlug)/\(Kit.commandsFolderName)/\(command.slug)")
        try fileManager.createDirectory(at: commandFolderURL, withIntermediateDirectories: true)
        try command.markdown.write(to: commandFolderURL.appendingPathComponent(KitCommand.fileName), atomically: true, encoding: .utf8)
        let codeFileName = script == nil ? nil : (command.kind.codeFileName ?? KitCommand.scriptFileName)
        for possibleCodeFileName in [KitCommand.scriptFileName, KitCommand.pageScriptFileName] {
            let codeFileURL = commandFolderURL.appendingPathComponent(possibleCodeFileName)
            if possibleCodeFileName == codeFileName, let script {
                try script.write(to: codeFileURL, atomically: true, encoding: .utf8)
            } else if fileManager.fileExists(atPath: codeFileURL.path) {
                try fileManager.removeItem(at: codeFileURL)
            }
        }
        // New code may load its page differently: where it opens is found out again.
        if let commandReference = KitCommandReference(kitSlug: kitSlug, commandSlug: command.slug) {
            recordPagePlacementLesson(nil, of: commandReference)
        }
    }

    /// Writes one command of a Kit Spec kit Elfs made: its command.json (nil: left as it is, for a note), its code
    /// file (run.sh, or run.js for a page command; the other removed) when it has code, its notes.md (brief.md for an
    /// agent command, the other removed), and the kit's kit.json and SKILL.md. Never a KIT.md or COMMAND.md.
    func writeSpecCommand(
        slug commandSlug: String,
        kind: KitCommandKind,
        commandJSON: Data?,
        script: String?,
        notes: String,
        kitJSON: Data,
        skillMarkdown: String,
        inKitSlug kitSlug: String
    ) throws {
        guard KitCommandReference.isSlug(kitSlug), KitCommandReference.isSlug(commandSlug) else {
            throw KitLibraryError.pathOutsideLibrary("\(kitSlug)/\(commandSlug)")
        }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let kitFolderURL = try resolvedURLInsideLibrary(kitSlug)
        try fileManager.createDirectory(at: kitFolderURL, withIntermediateDirectories: true)
        try kitJSON.write(to: kitFolderURL.appendingPathComponent(KitSpecFormat.kitFileName), options: .atomic)
        try skillMarkdown.write(to: kitFolderURL.appendingPathComponent(KitSpecFormat.skillFileName), atomically: true, encoding: .utf8)
        let commandFolderURL = try resolvedURLInsideLibrary("\(kitSlug)/\(Kit.commandsFolderName)/\(commandSlug)")
        try fileManager.createDirectory(at: commandFolderURL, withIntermediateDirectories: true)
        let notesFileName = kind == .agent ? KitSpecFormat.briefFileName : KitSpecFormat.notesFileName
        for possibleNotesFileName in [KitSpecFormat.notesFileName, KitSpecFormat.briefFileName] where possibleNotesFileName != notesFileName {
            let unusedNotesURL = commandFolderURL.appendingPathComponent(possibleNotesFileName)
            if fileManager.fileExists(atPath: unusedNotesURL.path) { try fileManager.removeItem(at: unusedNotesURL) }
        }
        try notes.write(to: commandFolderURL.appendingPathComponent(notesFileName), atomically: true, encoding: .utf8)
        guard let commandJSON else { return }
        try commandJSON.write(to: commandFolderURL.appendingPathComponent(KitSpecFormat.commandFileName), options: .atomic)
        let codeFileName = script == nil ? nil : (kind.codeFileName ?? KitCommand.scriptFileName)
        for possibleCodeFileName in [KitCommand.scriptFileName, KitCommand.pageScriptFileName] {
            let codeFileURL = commandFolderURL.appendingPathComponent(possibleCodeFileName)
            if possibleCodeFileName == codeFileName, let script {
                try script.write(to: codeFileURL, atomically: true, encoding: .utf8)
            } else if fileManager.fileExists(atPath: codeFileURL.path) {
                try fileManager.removeItem(at: codeFileURL)
            }
        }
        if let commandReference = KitCommandReference(kitSlug: kitSlug, commandSlug: commandSlug) {
            recordPagePlacementLesson(nil, of: commandReference)
        }
    }

    /// Whether the kit's folder holds Kit Spec's kit.json, exactly so named (as `readKit` reads it), whether it parses
    /// or not: a save then never writes a KIT.md there, which would never be read.
    func kitFolderHoldsKitJSON(slug kitSlug: String) -> Bool {
        guard let kitFolderURL = try? resolvedURLInsideLibrary(kitSlug) else { return false }
        return Self.exactlyNamedFileURL(KitSpecFormat.kitFileName, inFolder: kitFolderURL) != nil
    }

    /// The kit's SKILL.md as it is now, or nil.
    func readSkillMarkdown(ofKitSlug kitSlug: String) -> String? {
        guard let kitFolderURL = try? resolvedURLInsideLibrary(kitSlug),
              let skillURL = Self.exactlyNamedFileURL(KitSpecFormat.skillFileName, inFolder: kitFolderURL) else { return nil }
        return try? String(contentsOf: skillURL, encoding: .utf8)
    }

    /// The command's command.json as it is now, or nil.
    func readCommandJSON(of commandReference: KitCommandReference) -> Data? {
        guard let commandFolderURL = try? commandFolderURL(for: commandReference),
              let commandJSONURL = Self.exactlyNamedFileURL(KitSpecFormat.commandFileName, inFolder: commandFolderURL) else { return nil }
        return try? Data(contentsOf: commandJSONURL)
    }

    /// Whether the command's folder holds a COMMAND.md, exactly so named.
    func commandFolderHoldsCommandMarkdown(_ commandReference: KitCommandReference) -> Bool {
        guard let commandFolderURL = try? commandFolderURL(for: commandReference) else { return false }
        return Self.exactlyNamedFileURL(KitCommand.fileName, inFolder: commandFolderURL) != nil
    }

    /// One file of a command as Settings › Kits' View code shows it.
    struct CommandFileToView: Equatable {
        var fileName: String
        var text: String
    }

    /// The files that are the command, as they are now: a Kit Spec command's command.json, its code (run.sh or run.js)
    /// and its notes.md or brief.md; a format-1 command's code, else its COMMAND.md. Only exactly named files.
    func filesToView(of commandReference: KitCommandReference) -> [CommandFileToView] {
        guard let commandFolderURL = try? commandFolderURL(for: commandReference) else { return [] }
        let fileNamesInCommandFolder = Self.fileNames(inFolder: commandFolderURL)
        func fileToView(_ fileName: String) -> CommandFileToView? {
            Self.exactlyNamedFileURL(fileName, inFolder: commandFolderURL, fileNames: fileNamesInCommandFolder)
                .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                .map { CommandFileToView(fileName: fileName, text: $0) }
        }
        let codeFiles = [KitCommand.scriptFileName, KitCommand.pageScriptFileName].compactMap(fileToView)
        if fileNamesInCommandFolder.contains(KitSpecFormat.commandFileName) {
            return [fileToView(KitSpecFormat.commandFileName)].compactMap { $0 } + codeFiles
                + [KitSpecFormat.notesFileName, KitSpecFormat.briefFileName].compactMap(fileToView)
        }
        return codeFiles.isEmpty ? [fileToView(KitCommand.fileName)].compactMap { $0 } : codeFiles
    }

    /// Whether the command's folder holds Kit Spec's command.json, exactly
    /// so named (as `readCommands` reads it), whether it parses or not.
    func commandFolderHoldsCommandJSON(_ commandReference: KitCommandReference) -> Bool {
        guard let commandFolderURL = try? commandFolderURL(for: commandReference) else { return false }
        return Self.exactlyNamedFileURL(KitSpecFormat.commandFileName, inFolder: commandFolderURL) != nil
    }

    /// A command's code (run.sh, or run.js for a page command) as it is
    /// now, or nil.
    func readScript(of commandReference: KitCommandReference) -> String? {
        guard let commandFolderURL = try? commandFolderURL(for: commandReference) else { return nil }
        let codeFileName = command(commandReference)?.1.kind.codeFileName ?? KitCommand.scriptFileName
        return try? String(contentsOf: commandFolderURL.appendingPathComponent(codeFileName), encoding: .utf8)
    }

    /// Whether the command's folder holds a code file (run.sh or run.js, a link counting too), whatever its COMMAND.md
    /// says or whether it parses at all.
    func commandFolderHoldsCode(_ commandReference: KitCommandReference) -> Bool {
        guard let commandFolderURL = try? commandFolderURL(for: commandReference) else { return false }
        return [KitCommand.scriptFileName, KitCommand.pageScriptFileName].contains { codeFileName in
            (try? FileManager.default.attributesOfItem(atPath: commandFolderURL.appendingPathComponent(codeFileName).path)) != nil
        }
    }

    // MARK: What Elfs changed

    /// What Elfs added to or changed in a kit, newest last (shown in
    /// Settings › Kits); outside the fingerprint, and never exported.
    static let elfChangesFileName = ".elf-changes.json"
    static let maximumElfChangesKept = 20

    func elfChanges(forKitSlug kitSlug: String) -> [KitElfChange] {
        guard let changesURL = try? resolvedURLInsideLibrary("\(kitSlug)/\(Self.elfChangesFileName)"),
              let changesData = try? Data(contentsOf: changesURL) else { return [] }
        return (try? Self.statsDecoder.decode([KitElfChange].self, from: changesData)) ?? []
    }

    /// Notes one change; one that can't be written is lost, never an error.
    func recordElfChange(_ changeSummary: String, forKitSlug kitSlug: String, at changeDate: Date = Date()) {
        guard let changesURL = try? resolvedURLInsideLibrary("\(kitSlug)/\(Self.elfChangesFileName)") else { return }
        let changes = Array((elfChanges(forKitSlug: kitSlug) + [KitElfChange(date: changeDate, summary: changeSummary)]).suffix(Self.maximumElfChangesKept))
        guard let changesData = try? Self.statsEncoder.encode(changes) else { return }
        try? changesData.write(to: changesURL, options: .atomic)
    }

    /// A copy of the kit's folder in `stagingDirectory`, to put back if a
    /// change doesn't pass; nil when there's no such kit yet.
    func backUpKit(slug kitSlug: String, into stagingDirectory: URL) throws -> URL? {
        let kitFolderURL = try resolvedURLInsideLibrary(kitSlug)
        guard FileManager.default.fileExists(atPath: kitFolderURL.path) else { return nil }
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        let backupURL = stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.copyItem(at: kitFolderURL, to: backupURL)
        return backupURL
    }

    /// Puts the kit back as it was: its folder replaced by the backup, or
    /// removed when there was none (it was new).
    func restoreKit(slug kitSlug: String, fromBackup backupURL: URL?) throws {
        let kitFolderURL = try resolvedURLInsideLibrary(kitSlug)
        if FileManager.default.fileExists(atPath: kitFolderURL.path) {
            try FileManager.default.removeItem(at: kitFolderURL)
        }
        if let backupURL {
            try FileManager.default.moveItem(at: backupURL, to: kitFolderURL)
        }
    }

    /// A copy of what one save can change, in `stagingDirectory`: the files that describe the kit (KIT.md, or Kit Spec's
    /// kit.json and SKILL.md), its .audit.json and the one command's folder, laid out as in the kit. Nil when there's no
    /// such kit yet.
    func backUpCommand(slug commandSlug: String, inKitSlug kitSlug: String, into stagingDirectory: URL) throws -> URL? {
        guard KitCommandReference.isSlug(kitSlug), KitCommandReference.isSlug(commandSlug) else {
            throw KitLibraryError.pathOutsideLibrary("\(kitSlug)/\(commandSlug)")
        }
        let fileManager = FileManager.default
        let kitFolderURL = try resolvedURLInsideLibrary(kitSlug)
        guard fileManager.fileExists(atPath: kitFolderURL.path) else { return nil }
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        // A UUID name, so launch cleanup of the staging folder removes it if the app quits mid-save.
        let backupURL = stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: backupURL, withIntermediateDirectories: true)
        do {
            // copyItem copies a link as a link and keeps hidden files, so nothing a save can change is left out.
            for fileName in KitSpecFormat.kitDescriptionFileNames + [KitAuditRecord.fileName] {
                let fileURL = kitFolderURL.appendingPathComponent(fileName)
                if (try? fileManager.attributesOfItem(atPath: fileURL.path)) != nil {
                    try fileManager.copyItem(at: fileURL, to: backupURL.appendingPathComponent(fileName))
                }
            }
            let commandFolderURL = try resolvedURLInsideLibrary("\(kitSlug)/\(Kit.commandsFolderName)/\(commandSlug)")
            if (try? fileManager.attributesOfItem(atPath: commandFolderURL.path)) != nil {
                let backedUpCommandURL = backupURL
                    .appendingPathComponent(Kit.commandsFolderName, isDirectory: true)
                    .appendingPathComponent(commandSlug, isDirectory: true)
                try fileManager.createDirectory(at: backedUpCommandURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fileManager.copyItem(at: commandFolderURL, to: backedUpCommandURL)
            }
        } catch {
            try? fileManager.removeItem(at: backupURL)
            throw error
        }
        return backupURL
    }

    /// Puts one command back as it was in the backup: its folder replaced by a copy of the backup's, or removed when
    /// the backup has none. The kit's description files (KIT.md, kit.json, SKILL.md) are put back only when
    /// `restoringKitDescriptionFiles` (the save wrote one); .audit.json when
    /// the backup has one (it counts only if the files match it again). Nothing else in the kit is touched. With no
    /// backup (the kit was new) the command's folder is removed, and the kit's folder too when nothing but its
    /// description files, elfhub's own files and an empty commands/ folder is left. The backup is copied from, not consumed, so a restore
    /// that stops part way can be run again with the same backup; it's removed only at the very end. What a restore
    /// replaces is first set aside, hidden, beside the kits (`.<kit>-<command>-set-aside-…`) and kept there if it
    /// can't be put back: nothing cleans it up.
    func restoreCommand(slug commandSlug: String, inKitSlug kitSlug: String, fromBackup backupURL: URL?, restoringKitDescriptionFiles: Bool) throws {
        guard KitCommandReference.isSlug(kitSlug), KitCommandReference.isSlug(commandSlug) else {
            throw KitLibraryError.pathOutsideLibrary("\(kitSlug)/\(commandSlug)")
        }
        let fileManager = FileManager.default
        let kitFolderURL = try resolvedURLInsideLibrary(kitSlug)
        let commandFolderURL = try resolvedURLInsideLibrary("\(kitSlug)/\(Kit.commandsFolderName)/\(commandSlug)")
        func itemExists(at url: URL) -> Bool { (try? fileManager.attributesOfItem(atPath: url.path)) != nil }

        guard let backupURL else {
            if itemExists(at: commandFolderURL) { try fileManager.removeItem(at: commandFolderURL) }
            if itemExists(at: kitFolderURL), kitFolderHoldsNothingButAnEmptyKit(at: kitFolderURL) {
                try fileManager.removeItem(at: kitFolderURL)
            }
            return
        }

        let backedUpCommandURL = backupURL
            .appendingPathComponent(Kit.commandsFolderName, isDirectory: true)
            .appendingPathComponent(commandSlug, isDirectory: true)
        try replaceByCopy(
            itemAt: commandFolderURL, withCopyOf: itemExists(at: backedUpCommandURL) ? backedUpCommandURL : nil,
            setAsideAs: ".\(kitSlug)-\(commandSlug)-set-aside-\(UUID().uuidString)"
        )
        var fileNamesToPutBack = [KitAuditRecord.fileName]
        if restoringKitDescriptionFiles { fileNamesToPutBack += KitSpecFormat.kitDescriptionFileNames }
        for fileName in fileNamesToPutBack {
            let backedUpFileURL = backupURL.appendingPathComponent(fileName)
            let kitFileURL = kitFolderURL.appendingPathComponent(fileName)
            // The backup holds every description file the kit had, so one it lacks is one the save created: removed.
            // (.audit.json is only ever put back.)
            guard itemExists(at: backedUpFileURL) || (fileName != KitAuditRecord.fileName && itemExists(at: kitFileURL)) else { continue }
            try replaceByCopy(
                itemAt: kitFileURL, withCopyOf: itemExists(at: backedUpFileURL) ? backedUpFileURL : nil,
                setAsideAs: ".\(kitSlug)-\(commandSlug)-set-aside-\(UUID().uuidString)"
            )
        }
        // The restore worked: a backup that can't be removed is a leftover for launch cleanup, never an error.
        try? fileManager.removeItem(at: backupURL)
    }

    /// True when the kit's folder holds nothing the user could have added: its description files (KIT.md, kit.json,
    /// SKILL.md), elfhub's own files and a commands/ folder with no command folder in it.
    private func kitFolderHoldsNothingButAnEmptyKit(at kitFolderURL: URL) -> Bool {
        let fileManager = FileManager.default
        let entryNames = (try? fileManager.contentsOfDirectory(atPath: kitFolderURL.path)) ?? []
        for entryName in entryNames {
            if KitSpecFormat.kitDescriptionFileNames.contains(entryName) || Self.isElfhubsOwnFile(atRelativePath: entryName) { continue }
            guard entryName == Kit.commandsFolderName else { return false }
            let commandsFolderURL = kitFolderURL.appendingPathComponent(entryName, isDirectory: true)
            let commandsEntryURLs = (try? fileManager.contentsOfDirectory(
                at: commandsFolderURL, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            let aCommandFolderIsLeft = commandsEntryURLs.contains { entryURL in
                (try? entryURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            if aCommandFolderIsLeft { return false }
        }
        return true
    }

    /// Swaps `destinationURL` for a copy of `sourceURL` (nil: just removes it) so that there is never a moment when
    /// neither is on disk: the current item is moved aside first, hidden beside the kits as `setAsideName` (never
    /// cleaned up, so a crash or a failed put-back can't lose it), and moved back if the copy fails.
    private func replaceByCopy(itemAt destinationURL: URL, withCopyOf sourceURL: URL?, setAsideAs setAsideName: String) throws {
        let fileManager = FileManager.default
        var setAsideURL: URL?
        if (try? fileManager.attributesOfItem(atPath: destinationURL.path)) != nil {
            let uniqueSetAsideURL = directory.appendingPathComponent(setAsideName)
            try fileManager.moveItem(at: destinationURL, to: uniqueSetAsideURL)
            setAsideURL = uniqueSetAsideURL
        }
        if let sourceURL {
            do {
                try fileManager.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fileManager.copyItem(at: sourceURL, to: destinationURL)
            } catch {
                try? fileManager.removeItem(at: destinationURL)
                if let setAsideURL {
                    do {
                        try fileManager.moveItem(at: setAsideURL, to: destinationURL)
                    } catch {
                        throw KitLibraryError.couldNotPutBack(setAsideURL.path)
                    }
                }
                throw error
            }
        }
        if let setAsideURL { try? fileManager.removeItem(at: setAsideURL) }
    }

    /// Keeps the command as it was in the backup under
    /// .versions/<command>/<date>/ (nothing when it wasn't there).
    func keepEarlierVersion(ofCommandSlug commandSlug: String, inKitSlug kitSlug: String, fromBackup backupURL: URL, date: Date) throws {
        let earlierCommandURL = backupURL
            .appendingPathComponent(Kit.commandsFolderName, isDirectory: true)
            .appendingPathComponent(commandSlug, isDirectory: true)
        guard FileManager.default.fileExists(atPath: earlierCommandURL.path) else { return }
        let versionName = date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "-")
        let versionURL = try resolvedURLInsideLibrary("\(kitSlug)/\(Self.versionsFolderName)/\(commandSlug)/\(versionName)")
        try FileManager.default.createDirectory(at: versionURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: versionURL.path) {
            try FileManager.default.removeItem(at: versionURL)
        }
        try FileManager.default.copyItem(at: earlierCommandURL, to: versionURL)
    }

    // MARK: Turning kits off

    static let turnedOffFileName = ".turned-off.json"

    /// Kits the user turned off in Settings › Kits: Elfs don't see them.
    func turnedOffKitSlugs() -> Set<String> {
        guard let turnedOffData = try? Data(contentsOf: directory.appendingPathComponent(Self.turnedOffFileName)),
              let turnedOffSlugs = try? JSONDecoder().decode([String].self, from: turnedOffData) else { return [] }
        return Set(turnedOffSlugs)
    }

    func setKit(_ kitSlug: String, turnedOn: Bool) throws {
        var turnedOffSlugs = turnedOffKitSlugs()
        if turnedOn {
            turnedOffSlugs.remove(kitSlug)
        } else {
            turnedOffSlugs.insert(kitSlug)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(turnedOffSlugs.sorted())
            .write(to: directory.appendingPathComponent(Self.turnedOffFileName), options: .atomic)
    }

    /// The kits Elfs see: every kit the user hasn't turned off.
    func readKitsInUse() -> [Kit] {
        let turnedOffSlugs = turnedOffKitSlugs()
        return readKits().filter { !turnedOffSlugs.contains($0.slug) }
    }

    /// The kits as the system prompt's index lists them. A kit's description is written by whoever made the kit, and
    /// until its check has passed nothing of it but slugs (its own and its commands') goes into a system prompt, so a
    /// kit whose commands may not run keeps an empty description here. The name, sites and command descriptions are
    /// never written into the index at all.
    func readKitsForPromptIndex(builtInKits: [BuiltInKit] = BuiltInKits.all) -> [Kit] {
        readKitsInUse().map { kit in
            guard !trust(forKitSlug: kit.slug, builtInKits: builtInKits).allowsRunning else { return kit }
            var kitWithoutDescription = kit
            kitWithoutDescription.description = ""
            return kitWithoutDescription
        }
    }

    // MARK: Official kits the user removed

    static let removedOfficialKitsFileName = ".removed-official.json"

    /// Registry slugs of official kits the user deleted: the daily update
    /// doesn't add them again (Add in Settings › Kits does).
    func officialKitsRemovedByUser() -> Set<String> {
        guard let removedData = try? Data(contentsOf: directory.appendingPathComponent(Self.removedOfficialKitsFileName)),
              let removedSlugs = try? JSONDecoder().decode([String].self, from: removedData) else { return [] }
        return Set(removedSlugs)
    }

    func setOfficialKit(_ registrySlug: String, removedByUser: Bool) throws {
        var removedSlugs = officialKitsRemovedByUser()
        let wasRemoved = removedSlugs.contains(registrySlug)
        guard wasRemoved != removedByUser else { return }
        if removedByUser {
            removedSlugs.insert(registrySlug)
        } else {
            removedSlugs.remove(registrySlug)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(removedSlugs.sorted())
            .write(to: directory.appendingPathComponent(Self.removedOfficialKitsFileName), options: .atomic)
    }

    // MARK: Deleting

    /// Moves a kit's folder to the Trash (so a mistake can be undone in
    /// Finder). Built-in kits can only be turned off: they come back at
    /// launch. An official kit is remembered as removed, so the daily
    /// update doesn't bring it back.
    /// `trashItem` is the move itself; tests pass one that deletes their
    /// throwaway folder instead of filling the user's Trash.
    func moveKitToTrash(
        slug kitSlug: String,
        builtInKits: [BuiltInKit] = BuiltInKits.all,
        trashItem: (URL) throws -> Void = { itemURL in try FileManager.default.trashItem(at: itemURL, resultingItemURL: nil) }
    ) throws {
        guard KitCommandReference.isSlug(kitSlug), !builtInKits.contains(where: { $0.slug == kitSlug }) else {
            throw KitLibraryError.cannotDeleteBuiltInKit(kitSlug)
        }
        let officialRecord = readOfficialRecord(forKitSlug: kitSlug)
        let kitFolderURL = try resolvedURLInsideLibrary(kitSlug)
        try trashItem(kitFolderURL)
        try? setKit(kitSlug, turnedOn: true)
        if let officialRecord {
            try? setOfficialKit(officialRecord.registrySlug, removedByUser: true)
        }
    }

    // MARK: Sharing

    /// The kit's files for a .kit: every visible, plain file (no hidden
    /// ones, so never its run counts, check or records), as "kit/…" paths,
    /// in whichever format the kit is written.
    func filesForExport(kitSlug: String) throws -> [ElfArchiveFileToWrite] {
        let kitFolderURL = try resolvedURLInsideLibrary(kitSlug)
        guard readKit(slug: kitSlug) != nil,
              let folderEnumerator = FileManager.default.enumerator(
                  at: kitFolderURL,
                  includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                  options: [.skipsHiddenFiles]
              ) else { throw KitLibraryError.noSuchKit(kitSlug) }
        let kitFolderPath = kitFolderURL.standardizedFileURL.path
        var exportedFiles: [ElfArchiveFileToWrite] = []
        for case let fileURL as URL in folderEnumerator {
            let resourceValues = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard resourceValues?.isSymbolicLink != true, resourceValues?.isRegularFile == true else { continue }
            let filePath = fileURL.standardizedFileURL.path
            guard filePath.hasPrefix(kitFolderPath + "/") else { continue }
            let relativePath = String(filePath.dropFirst(kitFolderPath.count + 1))
            exportedFiles.append(ElfArchiveFileToWrite(path: KitPackage.kitFolderPrefix + relativePath, data: try Data(contentsOf: fileURL)))
        }
        return exportedFiles.sorted { $0.path < $1.path }
    }

    /// A slug no kit here has and no built-in kit uses: "linkedin",
    /// else "linkedin-2", "linkedin-3"…
    func uniqueSlug(startingFrom proposedSlug: String, builtInKits: [BuiltInKit] = BuiltInKits.all) -> String {
        let baseSlug = KitCommandReference.isSlug(proposedSlug) ? String(proposedSlug.prefix(60)) : "kit"
        let takenSlugs = Set(((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).map { $0.lowercased() })
            .union(builtInKits.map(\.slug))
        if !takenSlugs.contains(baseSlug) { return baseSlug }
        for suffixNumber in 2...999 where !takenSlugs.contains("\(baseSlug)-\(suffixNumber)") {
            return "\(baseSlug)-\(suffixNumber)"
        }
        return "kit-\(UUID().uuidString.prefix(8).lowercased())"
    }

    /// Adds an imported kit: its files are written into a staging folder
    /// first (each path checked to stay inside it), its KIT.md replaced by
    /// `kitMarkdown` when given (a Kit Spec kit's files go in as they are),
    /// and the folder moved into the Kits folder as `kitSlug` (which must be
    /// free).
    func installImportedKit(
        files kitFiles: [(path: String, data: Data)],
        kitMarkdown: String?,
        asSlug kitSlug: String,
        stagingDirectory: URL
    ) throws {
        guard KitCommandReference.isSlug(kitSlug) else { throw KitLibraryError.pathOutsideLibrary(kitSlug) }
        let fileManager = FileManager.default
        let stagedKitURL = try stagedKitFolder(files: kitFiles, kitMarkdown: kitMarkdown, stagingDirectory: stagingDirectory)
        var hasMovedIntoLibrary = false
        defer { if !hasMovedIntoLibrary { try? fileManager.removeItem(at: stagedKitURL) } }

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let kitFolderURL = try resolvedURLInsideLibrary(kitSlug)
        guard !fileManager.fileExists(atPath: kitFolderURL.path) else { throw KitLibraryError.kitAlreadyExists(kitSlug) }
        try fileManager.moveItem(at: stagedKitURL, to: kitFolderURL)
        hasMovedIntoLibrary = true
    }

    /// A new folder in `stagingDirectory` holding the kit's files (each
    /// path checked to stay inside it) with `kitMarkdown` as its KIT.md, or
    /// the files as they are when it's nil.
    private func stagedKitFolder(files kitFiles: [(path: String, data: Data)], kitMarkdown: String?, stagingDirectory: URL) throws -> URL {
        let fileManager = FileManager.default
        let stagedKitURL = stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: stagedKitURL, withIntermediateDirectories: true)
        do {
            let stagingLibrary = KitLibrary(directory: stagedKitURL)
            for kitFile in kitFiles where kitMarkdown == nil || kitFile.path != Kit.fileName {
                let destinationURL = try stagingLibrary.resolvedURLInsideLibrary(kitFile.path)
                try fileManager.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Written fresh: plain files, never executable (run.sh runs
                // through /bin/sh).
                try kitFile.data.write(to: destinationURL, options: .atomic)
            }
            if let kitMarkdown {
                try kitMarkdown.write(to: stagedKitURL.appendingPathComponent(Kit.fileName), atomically: true, encoding: .utf8)
            }
        } catch {
            try? fileManager.removeItem(at: stagedKitURL)
            throw error
        }
        return stagedKitURL
    }

    private static let statsEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let statsDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}

/// A kit shipped inside elfhub: its slug and files (paths relative to the
/// kit's folder). Kept as text in code (BuiltInKits) because the app's
/// resources are copied flat, so same-named files would collide.
nonisolated struct BuiltInKit: Equatable, Sendable {
    let slug: String
    let files: [String: String]
}
