//
//  KitPackageLayout.swift
//  elfhub
//
//  What a .kit may hold and the checks it gets before any of it is used:
//  its size, at most 1,000 files, 20 MB in all and 5 MB a file, visible
//  paths inside kit/ only, and every check a .elf gets on its zip
//  (ElfImportValidator.validatedFiles: safe paths, no duplicates, no file
//  squeezed past 100 to 1, each file matching its manifest). Foundation
//  only, because scripts/kits/kit-registry.sh compiles it (with
//  ElfPackage.swift and ElfArchive.swift) into the registry tool, so the
//  tool refuses exactly the packages elfhub would.
//

import Foundation

nonisolated enum KitPackageLayout {
    static let kitFolderPrefix = "kit/"
    static let manifestFileName = "manifest.json"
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
        if path == manifestFileName { return true }
        guard path.hasPrefix(kitFolderPrefix) else { return false }
        let pathInsideKit = path.dropFirst(kitFolderPrefix.count)
        let pathComponents = pathInsideKit.split(separator: "/", omittingEmptySubsequences: false)
        return !pathComponents.isEmpty && pathComponents.allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }

    /// The package's files (paths as in the package, "kit/…"), after every
    /// check; `manifestEntries` reads the manifest, throwing when it isn't
    /// one the caller reads.
    static func validatedFiles(
        packageData: Data,
        manifestEntries: (Data) throws -> [ElfPackageEntry]
    ) throws -> [(path: String, data: Data)] {
        guard packageData.count <= maximumPackageBytes else { throw ElfImportRejection.tooLarge }
        return try ElfImportValidator.validatedFiles(
            packageData: packageData,
            limits: limits,
            isInTheLayout: isInTheLayout,
            manifestEntries: manifestEntries
        )
    }
}
