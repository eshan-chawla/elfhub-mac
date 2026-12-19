//
//  KitPackage.swift
//  elfhub
//
//  The .kit file: one kit, shared on its own. A zip like a .elf (ElfArchive):
//
//    manifest.json   KitPackageManifest: format, version, the kit, every
//                    entry with its size and SHA-256
//    kit/…           the kit's folder: KIT.md, commands/<command>/…, and
//                    any other visible file in it
//
//  Never in it: hidden files, so never the kit's run counts (.stats.json)
//  or its check (.audit.json) — a check is this Mac's, and every import is
//  checked again before its first use. An import gets every check a .elf
//  gets (ElfImportValidator.validatedFiles) with a kit's smaller limits,
//  is shown before anything is written (KitImportPreview), and is added
//  through KitLibrary under a name of its own when it clashes
//  ("linkedin-2"), marked third-party whatever its KIT.md claimed.
//

import Foundation

nonisolated struct KitPackageIdentity: Codable, Equatable, Sendable {
    var slug: String
    var name: String
    var description: String
    var version: String
}

nonisolated struct KitPackageManifest: Codable, Equatable, Sendable {
    static let fileName = "manifest.json"
    static let formatIdentifier = "com.elfhub.kit"
    static let currentFormatVersion = 1

    var format: String
    var formatVersion: Int
    var createdBy: String
    var kit: KitPackageIdentity
    var entries: [ElfPackageEntry]
    var totals: ElfPackageTotals
}

nonisolated struct KitValidatedPackage: Sendable {
    let manifest: KitPackageManifest
    /// The kit's files, as paths inside its folder ("commands/x/run.sh").
    let kitFiles: [(path: String, data: Data)]
}

/// Why a .kit can't be imported, in words for the user.
nonisolated enum KitImportProblem: LocalizedError, Equatable {
    case notAKitFile
    case noKitDescription
    case madeByANewerElfhub
    case refused(String)

    /// A .kit over the size elfhub reads at all.
    static let tooLargeToRead = KitImportProblem.refused(String(
        localized: "This .kit is too large.",
        comment: "Kit import error: the .kit file is too large to read."
    ))

    var errorDescription: String? {
        switch self {
        case .notAKitFile:
            return String(localized: "This isn't a .kit file elfhub can read.", comment: "Kit import error: the file isn't a .kit.")
        case .noKitDescription:
            return String(
                localized: "This .kit has no \(Kit.fileName) describing it.",
                comment: "Kit import error: the .kit has no KIT.md file. File names in the arguments (KIT.md) are filled in by the app: never translated."
            )
        case .madeByANewerElfhub:
            return String(
                localized: "This .kit was made by a newer elfhub. Update elfhub to import it.",
                comment: "Kit import error: the .kit needs a newer elfhub."
            )
        case let .refused(reason): return reason
        }
    }
}

nonisolated enum KitPackage {
    static let fileExtension = "kit"
    static let kitFolderPrefix = "kit/"
    /// A .kit larger than this isn't even read.
    static let maximumPackageBytes = 25 * 1024 * 1024
    static let limits = ElfImportValidator.PackageLimits(
        maximumEntryCount: 1_000,
        maximumTotalBytes: 20 * 1024 * 1024,
        maximumFileBytes: 5 * 1024 * 1024
    )

    /// manifest.json, and visible files inside kit/ (no part of the path
    /// starts with "." — so no .audit.json can come with it).
    static func isInTheLayout(_ path: String) -> Bool {
        if path == KitPackageManifest.fileName { return true }
        guard path.hasPrefix(kitFolderPrefix) else { return false }
        let pathInsideKit = path.dropFirst(kitFolderPrefix.count)
        let pathComponents = pathInsideKit.split(separator: "/", omittingEmptySubsequences: false)
        return !pathComponents.isEmpty && pathComponents.allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }

    // MARK: Writing

    /// The .kit for the kit's files (from KitLibrary.filesForExport).
    static func packageData(kit: Kit, kitFiles: [ElfArchiveFileToWrite], createdBy: String) throws -> Data {
        guard kitFiles.count < limits.maximumEntryCount else {
            throw KitImportProblem.refused(String(
                localized: "\(kit.name) has more than \(limits.maximumEntryCount) files, too many for a .kit.",
                comment: "Kit export error: the kit has too many files."
            ))
        }
        guard kitFiles.reduce(0, { $0 + $1.data.count }) <= limits.maximumTotalBytes else {
            throw KitImportProblem.refused(String(
                localized: "\(kit.name)'s files together are over 20 MB, too large for a .kit.",
                comment: "Kit export error: the kit's files are too large."
            ))
        }
        var foldedPathsSeen: Set<String> = []
        for kitFile in kitFiles {
            let shownPath = String(kitFile.path.dropFirst(kitFolderPrefix.count))
            guard ElfImportValidator.isSafePath(kitFile.path), isInTheLayout(kitFile.path),
                  kitFile.data.count <= limits.maximumFileBytes else {
                throw KitImportProblem.refused(String(
                    localized: "\(shownPath) can't go in a .kit (its name, folder depth or size).",
                    comment: "Kit export error: one file can't be packed; the value is its path."
                ))
            }
            guard foldedPathsSeen.insert(ElfImportValidator.foldedForDiskComparison(kitFile.path)).inserted else {
                throw KitImportProblem.refused(String(
                    localized: "\(shownPath) has the same name as another file apart from capitals.",
                    comment: "Kit export error: two files differ only in capitals."
                ))
            }
        }
        let packageManifest = KitPackageManifest(
            format: KitPackageManifest.formatIdentifier,
            formatVersion: KitPackageManifest.currentFormatVersion,
            createdBy: createdBy,
            kit: KitPackageIdentity(slug: kit.slug, name: kit.name, description: kit.description, version: kit.version),
            entries: kitFiles.map { ElfPackageEntry(path: $0.path, size: $0.data.count, sha256: ElfImportValidator.sha256Hex($0.data)) },
            totals: ElfPackageTotals(entryCount: kitFiles.count, byteCount: kitFiles.reduce(0) { $0 + $1.data.count })
        )
        let manifestEncoder = JSONEncoder()
        manifestEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestFile = ElfArchiveFileToWrite(path: KitPackageManifest.fileName, data: try manifestEncoder.encode(packageManifest))
        return try ElfArchive.zipData(files: [manifestFile] + kitFiles)
    }

    // MARK: Reading

    /// Reads (at most 25 MB, following links to the real file) and checks
    /// a .kit. Pure work on the file — run it off the main thread.
    static func readAndValidate(packageURL: URL) throws -> KitValidatedPackage {
        let resolvedPackageURL = packageURL.resolvingSymlinksInPath()
        guard let packageSize = (try? resolvedPackageURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])).flatMap({ resourceValues in
            resourceValues.isRegularFile == true ? resourceValues.fileSize : nil
        }) else { throw KitImportProblem.notAKitFile }
        guard packageSize <= maximumPackageBytes,
              let packageData = try? Data(contentsOf: resolvedPackageURL), packageData.count <= maximumPackageBytes else {
            throw KitImportProblem.tooLargeToRead
        }
        return try validate(packageData: packageData)
    }

    static func validate(packageData: Data) throws -> KitValidatedPackage {
        var packageManifest: KitPackageManifest?
        let validatedFiles: [(path: String, data: Data)]
        do {
            validatedFiles = try ElfImportValidator.validatedFiles(
                packageData: packageData,
                limits: limits,
                isInTheLayout: isInTheLayout,
                manifestEntries: { manifestData in
                    guard let decodedManifest = try? JSONDecoder().decode(KitPackageManifest.self, from: manifestData),
                          decodedManifest.format == KitPackageManifest.formatIdentifier else {
                        throw KitImportProblem.notAKitFile
                    }
                    guard decodedManifest.formatVersion <= KitPackageManifest.currentFormatVersion else {
                        throw KitImportProblem.madeByANewerElfhub
                    }
                    packageManifest = decodedManifest
                    return decodedManifest.entries
                }
            )
        } catch let importProblem as KitImportProblem {
            throw importProblem
        } catch let elfRejection as ElfImportRejection {
            throw kitProblem(for: elfRejection)
        }
        guard let packageManifest else { throw KitImportProblem.notAKitFile }
        let kitFiles = validatedFiles.compactMap { validatedFile -> (path: String, data: Data)? in
            guard validatedFile.path.hasPrefix(kitFolderPrefix) else { return nil }
            return (String(validatedFile.path.dropFirst(kitFolderPrefix.count)), validatedFile.data)
        }
        guard kitFiles.contains(where: { $0.path == Kit.fileName }) else { throw KitImportProblem.noKitDescription }
        return KitValidatedPackage(manifest: packageManifest, kitFiles: kitFiles)
    }

    /// The .elf checks' reasons, said about a .kit.
    static func kitProblem(for elfRejection: ElfImportRejection) -> KitImportProblem {
        switch elfRejection {
        case .notAnElfFile, .madeByAnEarlyTestBuild, .missingOrDamagedManifest: return .notAKitFile
        case .madeByANewerElfhub: return .madeByANewerElfhub
        case .tooManyEntries:
            return .refused(String(localized: "This .kit has too many files.", comment: "Kit import error: the .kit has too many files."))
        case .tooLarge:
            return .refused(String(
                localized: "This .kit is too large, or one of its files is.",
                comment: "Kit import error: the .kit or one of its files is too large."
            ))
        case let .unsupportedEntry(path):
            return .refused(String(
                localized: "\(path) is stored in a way elfhub doesn't import (encrypted, a link, or zip64).",
                comment: "Kit import error: a file is stored in an unsupported way."
            ))
        case let .unsafePath(path):
            return .refused(String(
                localized: "\(path) has a name elfhub won't write.",
                comment: "Kit import error: a file has an unsafe name."
            ))
        case let .unexpectedEntry(path):
            return .refused(String(
                localized: "\(path) doesn't belong in a .kit file.",
                comment: "Kit import error: a file that doesn't belong in a kit."
            ))
        case let .duplicateEntry(path):
            return .refused(String(localized: "\(path) appears twice.", comment: "Kit import error: a file appears twice in the .kit."))
        case let .checksumMismatch(path):
            return .refused(String(
                localized: "\(path) doesn't match the file's description — it may have been changed.",
                comment: "Kit import error: a file's checksum doesn't match."
            ))
        }
    }

    /// "linkedin" → "linkedin.kit".
    static func fileName(forKitSlug kitSlug: String) -> String {
        "\(kitSlug).\(fileExtension)"
    }
}

// MARK: - Importing

/// What a .kit would add, before anything is written.
nonisolated struct KitImportPreview: Sendable {
    /// The kit as it would be added: under `installSlug`, marked third-party.
    let kit: Kit
    let installSlug: String
    /// Its KIT.md as it will be written (source: third-party).
    let kitMarkdown: String
    let kitFiles: [(path: String, data: Data)]
    /// The name it came with differed from the one it gets here.
    var wasRenamed: Bool

    var fileCount: Int { kitFiles.count }
}

nonisolated enum KitImporter {
    static func preview(validatedPackage: KitValidatedPackage, library: KitLibrary) throws -> KitImportPreview {
        guard let kitMarkdownData = validatedPackage.kitFiles.first(where: { $0.path == Kit.fileName })?.data,
              let kitMarkdown = String(data: kitMarkdownData, encoding: .utf8) else {
            throw KitImportProblem.noKitDescription
        }
        let commands: [KitCommand] = validatedPackage.kitFiles.compactMap { kitFile in
            let pathComponents = kitFile.path.split(separator: "/")
            guard pathComponents.count == 3, pathComponents[0] == Kit.commandsFolderName,
                  pathComponents[2] == KitCommand.fileName,
                  KitCommandReference.isSlug(String(pathComponents[1])),
                  let commandMarkdown = String(data: kitFile.data, encoding: .utf8) else { return nil }
            return KitCommand.parse(slug: String(pathComponents[1]), commandMarkdown: commandMarkdown)
        }
        let manifestSlug = validatedPackage.manifest.kit.slug
        var kit = Kit.parse(slug: manifestSlug, kitMarkdown: kitMarkdown, commands: commands)
        let proposedSlug = KitCommandReference.isSlug(manifestSlug) ? manifestSlug : ElfSkill.slug(forName: kit.name, fallback: "kit")
        let installSlug = library.uniqueSlug(startingFrom: proposedSlug)
        kit.slug = installSlug
        // Whatever the file says, a kit from a file is someone else's: it
        // is checked before its first use.
        kit.source = .thirdParty
        return KitImportPreview(
            kit: kit,
            installSlug: installSlug,
            kitMarkdown: kit.markdown,
            kitFiles: validatedPackage.kitFiles,
            wasRenamed: installSlug != proposedSlug
        )
    }

    /// Adds the previewed kit (under a fresh name if one appeared since)
    /// and returns the slug it was added as.
    @discardableResult
    static func install(
        _ importPreview: KitImportPreview,
        library: KitLibrary,
        stagingDirectory: URL = ElfImporter.defaultImportsDirectory
    ) throws -> String {
        let installSlug = library.uniqueSlug(startingFrom: importPreview.installSlug)
        try library.installImportedKit(
            files: importPreview.kitFiles,
            kitMarkdown: importPreview.kitMarkdown,
            asSlug: installSlug,
            stagingDirectory: stagingDirectory
        )
        return installSlug
    }
}
