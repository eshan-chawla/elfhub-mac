//
//  KitLibrary.swift
//  elfhub
//
//  The Kits folder (~/Library/Application Support/elfhub/Kits, beside the
//  Elfs folder — ElfManager treats every folder inside Elfs/ as an Elf) and
//  the only code that touches it, as ElfHome is for an Elf's folder: it
//  lists kits and their commands, resolves paths only inside the folder,
//  installs the built-in kits (BuiltInKits) and keeps run counts. A file
//  that doesn't parse is skipped, never written over, and nothing stores an
//  absolute path into the folder. The unit-test host uses a throwaway one.
//

import Foundation

nonisolated enum KitLibraryError: Error, Equatable {
    case pathOutsideLibrary(String)
    case noSuchCommand(String)
}

nonisolated struct KitLibrary: Equatable, Sendable {
    let directory: URL

    static let statsFileName = ".stats.json"

    /// ~/Library/Application Support/elfhub/Kits.
    static var defaultKitsDirectory: URL {
        ElfHome.defaultElfhubDataDirectory.appendingPathComponent("Kits", isDirectory: true)
    }

    // MARK: Reading

    /// Every kit with a KIT.md, sorted by name; hidden folders are skipped,
    /// and so are commands whose COMMAND.md doesn't say a known kind.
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

    func readKit(slug kitSlug: String) -> Kit? {
        guard KitCommandReference.isSlug(kitSlug) else { return nil }
        let kitFolderURL = directory.appendingPathComponent(kitSlug, isDirectory: true)
        guard let kitMarkdown = try? String(contentsOf: kitFolderURL.appendingPathComponent(Kit.fileName), encoding: .utf8) else {
            return nil
        }
        return Kit.parse(slug: kitSlug, kitMarkdown: kitMarkdown, commands: readCommands(inKitFolder: kitFolderURL))
    }

    private func readCommands(inKitFolder kitFolderURL: URL) -> [KitCommand] {
        let commandsFolderURL = kitFolderURL.appendingPathComponent(Kit.commandsFolderName, isDirectory: true)
        let commandFolderURLs = (try? FileManager.default.contentsOfDirectory(
            at: commandsFolderURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return commandFolderURLs
            .filter { KitCommandReference.isSlug($0.lastPathComponent) && Self.isDirectory($0) }
            .compactMap { commandFolderURL in
                guard let commandMarkdown = try? String(
                    contentsOf: commandFolderURL.appendingPathComponent(KitCommand.fileName),
                    encoding: .utf8
                ) else { return nil }
                return KitCommand.parse(slug: commandFolderURL.lastPathComponent, commandMarkdown: commandMarkdown)
            }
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
    /// KIT.md doesn't parse.
    func installBuiltInKits(_ builtInKits: [BuiltInKit]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for builtInKit in builtInKits {
            let kitFolderURL = try resolvedURLInsideLibrary(builtInKit.slug)
            let kitMarkdownURL = kitFolderURL.appendingPathComponent(Kit.fileName)
            if FileManager.default.fileExists(atPath: kitMarkdownURL.path) {
                guard let existingKitMarkdown = try? String(contentsOf: kitMarkdownURL, encoding: .utf8),
                      Kit.parse(slug: builtInKit.slug, kitMarkdown: existingKitMarkdown, commands: []).source == .builtIn else {
                    continue
                }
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
        guard let statsURL = try? resolvedURLInsideLibrary("\(commandReference.kitSlug)/\(Self.statsFileName)") else { return }
        var statsByCommandSlug = runStats(forKitSlug: commandReference.kitSlug)
        var commandStats = statsByCommandSlug[commandReference.commandSlug] ?? KitCommandRunStats()
        if succeeded {
            commandStats.successfulRuns += 1
        } else {
            commandStats.failedRuns += 1
        }
        commandStats.lastRunDate = runDate
        statsByCommandSlug[commandReference.commandSlug] = commandStats
        guard let statsData = try? Self.statsEncoder.encode(statsByCommandSlug) else { return }
        try? statsData.write(to: statsURL, options: .atomic)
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
