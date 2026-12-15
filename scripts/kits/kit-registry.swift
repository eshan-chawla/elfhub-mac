//
//  kit-registry.swift
//
//  The maintainer's tool for elfhub's official kit registry (the
//  eshan-chawla/elfhub-kits repo: index.json and kits/<slug>.kit). elfhub
//  reads index.json once a day (while "Keep official kits up to date" is on)
//  and adds or updates the kits it lists, checking each .kit against the
//  size and SHA-256 its entry gives. Nothing is signed: whatever is in the
//  repo's main branch is official, so review a kit before it goes in.
//
//  The tool runs the same blocking rules elfhub runs on any other kit
//  (KitStaticChecks, compiled in by kit-registry.sh) and refuses a kit that
//  trips one. That is a first filter that does not replace reading the kit.
//
//    scripts/kits/kit-registry.sh index <registry folder>
//        Checks every kits/<slug>.kit (its manifest, every file's SHA-256,
//        its name and version, elfhub's blocking rules) and writes index.json
//        with each kit's size and SHA-256. A changed kit must have a new
//        version in its KIT.md: elfhub updates a kit only when the version
//        goes up.
//    scripts/kits/kit-registry.sh check <registry folder>
//        Checks index.json against the files (run it before pushing).
//

import CryptoKit
import Foundation

// MARK: - Shapes elfhub reads (KitRegistry.swift, KitPackage.swift)

struct RegistryEntry: Codable {
    var slug: String
    var name: String
    var description: String
    var version: String
    var commands: [String]
    var file: String
    var size: Int
    var sha256: String
}

struct RegistryIndex: Codable {
    var format: String
    var formatVersion: Int
    var kits: [RegistryEntry]
}

struct PackageManifest: Decodable {
    struct Identity: Decodable {
        var slug: String
        var name: String
        var description: String
        var version: String
    }
    struct Entry: Decodable {
        var path: String
        var size: Int
        var sha256: String
    }
    var format: String
    var formatVersion: Int
    var kit: Identity
    var entries: [Entry]
}

let registryFormat = "com.elfhub.kit-registry"
let registryFormatVersion = 1
let packageFormat = "com.elfhub.kit"
/// The kits that come with elfhub (BuiltInKits.all in the app). They're set
/// once and change only with elfhub's own updates, so the registry never
/// carries one; elfhub ignores an entry with one of these names anyway.
let builtInKitSlugs: Set<String> = ["chrome"]

// MARK: - Helpers

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("kit-registry: \(message)\n".utf8))
    exit(1)
}

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func isSlug(_ candidate: String) -> Bool {
    guard !candidate.isEmpty, candidate.count <= 64, candidate.first != "-", candidate.last != "-" else { return false }
    return candidate.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }
}

/// Runs /usr/bin/unzip with the arguments and returns what it printed.
func unzipOutput(_ arguments: [String]) -> Data {
    let unzipProcess = Process()
    unzipProcess.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    unzipProcess.arguments = arguments
    let outputPipe = Pipe()
    unzipProcess.standardOutput = outputPipe
    unzipProcess.standardError = FileHandle.nullDevice
    do { try unzipProcess.run() } catch { fail("couldn't run unzip: \(error.localizedDescription)") }
    let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
    unzipProcess.waitUntilExit()
    guard unzipProcess.terminationStatus == 0 else { fail("unzip \(arguments.joined(separator: " ")) failed") }
    return outputData
}

// MARK: - Reading a .kit

/// The registry entry for one .kit, after checking it the way elfhub will:
/// its manifest, every file against its SHA-256 and size, and that it's
/// named after its slug.
func registryEntry(forPackageAt packageURL: URL) -> RegistryEntry {
    let fileName = packageURL.lastPathComponent
    guard let packageData = FileManager.default.contents(atPath: packageURL.path) else { fail("couldn't read \(fileName)") }
    guard packageData.count <= 25 * 1024 * 1024 else { fail("\(fileName) is over 25 MB") }
    guard let manifest = try? JSONDecoder().decode(PackageManifest.self, from: unzipOutput(["-p", packageURL.path, "manifest.json"])),
          manifest.format == packageFormat else { fail("\(fileName) isn't a .kit elfhub exported") }
    let packageSlug = String(fileName.dropLast(".kit".count))
    guard isSlug(manifest.kit.slug), manifest.kit.slug == packageSlug else {
        fail("\(fileName) holds the kit \"\(manifest.kit.slug)\": name the file \(manifest.kit.slug).kit")
    }
    guard !builtInKitSlugs.contains(manifest.kit.slug) else {
        fail("\(fileName) is named like a kit that comes with elfhub, which only elfhub's own updates change: give it another name")
    }
    guard !manifest.kit.version.trimmingCharacters(in: .whitespaces).isEmpty else {
        fail("\(fileName) has no version: add one to its KIT.md (version: 1.0) and export it again")
    }
    let listedNames = Set(String(decoding: unzipOutput(["-Z1", packageURL.path]), as: UTF8.self)
        .split(separator: "\n").map(String.init).filter { !$0.hasSuffix("/") })
    guard listedNames == Set(manifest.entries.map(\.path) + ["manifest.json"]) else {
        fail("\(fileName)'s files aren't the ones its manifest lists")
    }
    var kitTextFiles: [KitContents.TextFile] = []
    for manifestEntry in manifest.entries {
        guard manifestEntry.path.hasPrefix("kit/") else { fail("\(fileName) has \(manifestEntry.path) outside kit/") }
        let entryData = unzipOutput(["-p", packageURL.path, manifestEntry.path])
        guard entryData.count == manifestEntry.size, sha256Hex(entryData) == manifestEntry.sha256 else {
            fail("\(fileName): \(manifestEntry.path) doesn't match its manifest")
        }
        guard let entryText = String(data: entryData, encoding: .utf8) else {
            fail("\(fileName): \(manifestEntry.path) isn't text, so it can't be checked")
        }
        // elfhub's checks name files without the kit/ prefix.
        kitTextFiles.append(KitContents.TextFile(path: String(manifestEntry.path.dropFirst("kit/".count)), text: entryText))
    }
    let staticCheckFindings = KitStaticChecks.findings(inFiles: kitTextFiles)
    for finding in staticCheckFindings where !finding.blocksUse {
        print("look at    \(fileName): \(finding.shortDescription)")
    }
    if let blockingFinding = staticCheckFindings.first(where: { $0.blocksUse }) {
        fail("\(fileName): \(blockingFinding.shortDescription) — elfhub blocks a kit that does this")
    }
    guard manifest.entries.contains(where: { $0.path == "kit/KIT.md" }) else { fail("\(fileName) has no KIT.md") }
    let commandSlugs = manifest.entries.compactMap { manifestEntry -> String? in
        let pathParts = manifestEntry.path.split(separator: "/").map(String.init)
        guard pathParts.count == 4, pathParts[1] == "commands", pathParts[3] == "COMMAND.md" else { return nil }
        return pathParts[2]
    }.sorted()
    return RegistryEntry(
        slug: manifest.kit.slug,
        name: manifest.kit.name,
        description: manifest.kit.description,
        version: manifest.kit.version,
        commands: commandSlugs,
        file: "kits/\(fileName)",
        size: packageData.count,
        sha256: sha256Hex(packageData)
    )
}

func readIndex(in registryURL: URL) -> RegistryIndex? {
    guard let indexData = FileManager.default.contents(atPath: registryURL.appendingPathComponent("index.json").path) else { return nil }
    guard let registryIndex = try? JSONDecoder().decode(RegistryIndex.self, from: indexData), registryIndex.format == registryFormat else {
        fail("index.json isn't a registry index")
    }
    return registryIndex
}

func packageURLs(in registryURL: URL) -> [URL] {
    let kitsFolderURL = registryURL.appendingPathComponent("kits", isDirectory: true)
    let fileNames = (try? FileManager.default.contentsOfDirectory(atPath: kitsFolderURL.path)) ?? []
    return fileNames.filter { $0.hasSuffix(".kit") }.sorted().map { kitsFolderURL.appendingPathComponent($0) }
}

// MARK: - Commands

func writeIndex(registryURL: URL) {
    let earlierEntriesBySlug = Dictionary(uniqueKeysWithValues: (readIndex(in: registryURL)?.kits ?? []).map { ($0.slug, $0) })
    var indexedEntries: [RegistryEntry] = []
    for packageURL in packageURLs(in: registryURL) {
        let entry = registryEntry(forPackageAt: packageURL)
        if let earlierEntry = earlierEntriesBySlug[entry.slug] {
            if earlierEntry.sha256 == entry.sha256 {
                print("unchanged  \(entry.slug) \(entry.version)")
            } else if earlierEntry.version == entry.version {
                fail("\(entry.slug) changed but is still version \(entry.version): raise the version in its KIT.md so elfhub updates it")
            } else {
                print("updated    \(entry.slug) \(earlierEntry.version) → \(entry.version)")
            }
        } else {
            print("new        \(entry.slug) \(entry.version)")
        }
        indexedEntries.append(entry)
    }
    let registryIndex = RegistryIndex(format: registryFormat, formatVersion: registryFormatVersion, kits: indexedEntries.sorted { $0.slug < $1.slug })
    let indexEncoder = JSONEncoder()
    indexEncoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    guard var indexData = try? indexEncoder.encode(registryIndex) else { fail("couldn't write index.json") }
    indexData.append(Data("\n".utf8))
    do {
        try indexData.write(to: registryURL.appendingPathComponent("index.json"), options: .atomic)
    } catch {
        fail("couldn't write index.json: \(error.localizedDescription)")
    }
    print("wrote index.json with \(indexedEntries.count) kit\(indexedEntries.count == 1 ? "" : "s")")
}

func checkIndex(registryURL: URL) {
    guard let registryIndex = readIndex(in: registryURL) else { fail("there's no index.json") }
    var problemCount = 0
    for listedEntry in registryIndex.kits {
        let packageURL = registryURL.appendingPathComponent(listedEntry.file)
        guard listedEntry.file == "kits/\(listedEntry.slug).kit", FileManager.default.fileExists(atPath: packageURL.path) else {
            print("MISSING    \(listedEntry.slug): \(listedEntry.file)")
            problemCount += 1
            continue
        }
        let packageEntry = registryEntry(forPackageAt: packageURL)
        if packageEntry.sha256 == listedEntry.sha256, packageEntry.size == listedEntry.size, packageEntry.version == listedEntry.version {
            print("ok         \(listedEntry.slug) \(listedEntry.version)")
        } else {
            print("BAD        \(listedEntry.slug): its file, size or version doesn't match index.json (run index again)")
            problemCount += 1
        }
    }
    let listedFiles = Set(registryIndex.kits.map(\.file))
    for packageURL in packageURLs(in: registryURL) where !listedFiles.contains("kits/\(packageURL.lastPathComponent)") {
        print("UNLISTED   kits/\(packageURL.lastPathComponent) isn't in index.json yet (run index)")
        problemCount += 1
    }
    if problemCount > 0 { exit(1) }
}

// MARK: - Main

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "index":
    guard arguments.count >= 2 else { fail("say which registry folder to index") }
    writeIndex(registryURL: URL(fileURLWithPath: arguments[1], isDirectory: true))
case "check":
    guard arguments.count >= 2 else { fail("say which registry folder to check") }
    checkIndex(registryURL: URL(fileURLWithPath: arguments[1], isDirectory: true))
default:
    fail("use index <registry folder> or check <registry folder> (see the top of this file)")
}
