//
//  kit-registry.swift
//
//  The maintainer's tool for elfhub's official kit registry (the
//  eshan-chawla/elfhub-kits repo). elfhub reads its index.json once a day
//  (while "Keep official kits up to date" is on) and adds or updates the
//  kits it lists, checking each .kit against the size and SHA-256 its entry
//  gives (and, in Kit Spec's format, every field the entry copies from the
//  kit). Nothing is signed: whatever is in the repo's main branch is
//  official, so review a kit before it goes in.
//
//  The index is in one of two formats (KitRegistryIndexReading, compiled in
//  by kit-registry.sh, reads both exactly as elfhub does):
//    - Kit Spec's `kit-registry` (elfhub 0.3.0 and later): what the repo
//      holds now. Its own build (scripts/build.py there) writes index.json
//      and packages/<slug>-<version>.kit from the kit folders in kits/; this
//      tool never writes it, it checks it the way elfhub will read it.
//    - elfhub's own `com.elfhub.kit-registry` (0.2.0): index.json and
//      kits/<slug>.kit, written by `index` below, unchanged.
//
//  The tool runs the same blocking rules elfhub runs on any other kit
//  (KitStaticChecks, compiled in by kit-registry.sh) and refuses a kit that
//  trips one. That is a first filter that does not replace reading the kit.
//
//    scripts/kits/kit-registry.sh --check <registry folder or index.json>
//        Checks a Kit Spec index.json against the fields
//        schemas/registry-index.schema.json requires (and their types and
//        patterns), and says which entries elfhub leaves out and why. Reads
//        no package. Exits 1 on any problem.
//    scripts/kits/kit-registry.sh check <registry folder>
//        Checks index.json against the files: for a Kit Spec index, --check
//        and then every listed package as elfhub will (its size and SHA-256,
//        its manifest and every file in it, its name and version, every
//        field the entry copies from its kit.json, elfhub's blocking rules,
//        and that the newest package of each kit is the one listed). Run it
//        before pushing.
//    scripts/kits/kit-registry.sh index <registry folder>
//        Only for a registry in elfhub's own format: checks every
//        kits/<slug>.kit (its manifest, every file's SHA-256, its name and
//        version, elfhub's blocking rules) and writes index.json with each
//        kit's size and SHA-256. A changed kit must have a new version in its
//        KIT.md: elfhub updates a kit only when the version goes up. Refuses
//        a Kit Spec registry, whose own build writes its index.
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
/// Kit Spec's package format (kit-spec.md §6).
let kitSpecPackageFormat = "kit-package"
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
    // A Kit Spec registry's own build writes its index: never write over it in elfhub's older format.
    if indexFormat(in: registryURL) == KitRegistryIndexReading.kitSpecFormatIdentifier
        || FileManager.default.fileExists(atPath: registryURL.appendingPathComponent("packages").path) {
        fail("index.json here is Kit Spec's (or packages/ is there): this registry's own build writes it. Use check or --check")
    }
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
    if indexFormat(in: registryURL) == KitRegistryIndexReading.kitSpecFormatIdentifier {
        checkKitSpecRegistry(registryURL: registryURL)
        return
    }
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

// MARK: - Kit Spec registries

/// The `format` index.json in the folder says, or nil when there's none that reads.
func indexFormat(in registryURL: URL) -> String? {
    guard let indexData = FileManager.default.contents(atPath: registryURL.appendingPathComponent("index.json").path),
          let indexObject = (try? JSONSerialization.jsonObject(with: indexData)) as? [String: Any] else { return nil }
    return indexObject["format"] as? String
}

/// What registry-index.schema.json (Kit Spec 0.1) requires of an index, checked by hand: the required fields, their
/// types, patterns and constants, exactly one of file and url per entry, and known effects. Each problem is one line.
func schemaProblems(inIndexObject indexValue: Any) -> [String] {
    guard let indexObject = indexValue as? [String: Any] else { return ["index.json isn't a JSON object"] }
    var problems: [String] = []
    for requiredKey in ["format", "formatVersion", "kits"] where indexObject[requiredKey] == nil {
        problems.append("index.json has no \(requiredKey)")
    }
    if let formatValue = indexObject["format"], (formatValue as? String) != KitRegistryIndexReading.kitSpecFormatIdentifier {
        problems.append("format must be \"kit-registry\"")
    }
    if indexObject["formatVersion"] != nil, KitRegistryIndexReading.integerValue(indexObject["formatVersion"]) != 1 {
        problems.append("formatVersion must be 1")
    }
    for textKey in ["name", "homepage"] where indexObject[textKey] != nil && !(indexObject[textKey] is String) {
        problems.append("\(textKey) must be text")
    }
    guard let entryValues = indexObject["kits"] as? [Any] else {
        if indexObject["kits"] != nil { problems.append("kits must be a list") }
        return problems
    }
    for (position, entryValue) in entryValues.enumerated() {
        guard let entryObject = entryValue as? [String: Any] else {
            problems.append("kits[\(position)] isn't an object")
            continue
        }
        let place = "kits[\(position)] (\(entryObject["slug"] as? String ?? "no slug"))"
        for requiredKey in ["slug", "name", "version", "size", "sha256"] where entryObject[requiredKey] == nil {
            problems.append("\(place) has no \(requiredKey)")
        }
        if (entryObject["file"] != nil) == (entryObject["url"] != nil) { problems.append("\(place) needs exactly one of file and url") }
        if let slugValue = entryObject["slug"], !((slugValue as? String).map(KitRegistryIndexReading.isSpecSlug) ?? false) {
            problems.append("\(place): slug must be 1–64 lowercase letters, digits and single hyphens")
        }
        if let versionValue = entryObject["version"], !((versionValue as? String).map(KitRegistryIndexReading.isSpecVersion) ?? false) {
            problems.append("\(place): version must be MAJOR.MINOR or MAJOR.MINOR.PATCH")
        }
        if let sizeValue = entryObject["size"], (KitRegistryIndexReading.integerValue(sizeValue) ?? 0) < 1 {
            problems.append("\(place): size must be a whole number of at least 1")
        }
        if let shaValue = entryObject["sha256"], !((shaValue as? String).map(KitRegistryIndexReading.isLowercaseSHA256Hex) ?? false) {
            problems.append("\(place): sha256 must be 64 lowercase hex digits")
        }
        for textKey in ["name", "description", "file", "kitSpec"] where entryObject[textKey] != nil && !(entryObject[textKey] is String) {
            problems.append("\(place): \(textKey) must be text")
        }
        if let urlValue = entryObject["url"], !((urlValue as? String)?.hasPrefix("https://") ?? false) {
            problems.append("\(place): url must start with https://")
        }
        for listKey in ["sites", "commands", "categories", "effects"] {
            guard let listValue = entryObject[listKey] else { continue }
            guard let listItems = listValue as? [Any], listItems.allSatisfy({ $0 is String }) else {
                problems.append("\(place): \(listKey) must be a list of text")
                continue
            }
            if listKey == "effects" {
                for unknownEffect in listItems.compactMap({ $0 as? String }) where !KitRegistryIndexReading.knownEffects.contains(unknownEffect) {
                    problems.append("\(place): \(unknownEffect) isn't a Kit Spec effect")
                }
            }
        }
        if let appsValue = entryObject["apps"], !(appsValue is [Any]) { problems.append("\(place): apps must be a list") }
        for objectKey in ["publisher", "signature"] {
            guard let objectValue = entryObject[objectKey] else { continue }
            guard let fieldsObject = objectValue as? [String: Any] else {
                problems.append("\(place): \(objectKey) must be an object")
                continue
            }
            let textFields = objectKey == "publisher" ? ["name", "domain"] : ["type", "bundle"]
            for textField in textFields where fieldsObject[textField] != nil && !(fieldsObject[textField] is String) {
                problems.append("\(place): \(objectKey).\(textField) must be text")
            }
        }
    }
    return problems
}

/// `--check`: the schema's required fields, and the entries elfhub leaves out. Returns the problem count.
@discardableResult
func checkIndexAgainstSchema(indexURL: URL) -> Int {
    guard let indexData = FileManager.default.contents(atPath: indexURL.path) else { fail("there's no \(indexURL.path)") }
    guard let indexValue = try? JSONSerialization.jsonObject(with: indexData) else { fail("index.json isn't JSON") }
    var problems = schemaProblems(inIndexObject: indexValue)
    do {
        let reading = try KitRegistryIndexReading.readEntries(fromIndexData: indexData)
        for leftOutEntry in reading.leftOut {
            problems.append("kits[\(leftOutEntry.position)] (\(leftOutEntry.slug ?? "no slug")): elfhub leaves it out: \(leftOutEntry.reason)")
        }
        var slugsSeen: Set<String> = []
        for registryEntry in reading.entries {
            if !slugsSeen.insert(registryEntry.slug).inserted { problems.append("\(registryEntry.slug) is listed twice: elfhub reads only the first") }
            if builtInKitSlugs.contains(registryEntry.slug) { problems.append("\(registryEntry.slug) is named like a kit that comes with elfhub") }
        }
        if problems.isEmpty { print("ok         index.json: \(reading.entries.count) kit\(reading.entries.count == 1 ? "" : "s") elfhub reads") }
    } catch {
        problems.append("elfhub can't read this index (\(error))")
    }
    for problem in problems { print("BAD        \(problem)") }
    return problems.count
}

/// A .kit's manifest and files, after the checks elfhub gives a .kit on import (`KitPackageLayout.validatedFiles`,
/// compiled in from the app: at most 1,000 files, 20 MB in all and 5 MB a file, no hidden path part, safe paths, no
/// file squeezed past 100 to 1, and its files exactly the ones its manifest lists, each with its size and SHA-256).
/// Paths are inside the kit (no "kit/").
func packageContents(packageData: Data, displayName: String) -> (format: String, slug: String, version: String, files: [String: Data])? {
    var manifestFormat = ""
    var manifestSlug = ""
    var manifestVersion = ""
    let validatedFiles: [(path: String, data: Data)]
    do {
        validatedFiles = try KitPackageLayout.validatedFiles(packageData: packageData, manifestEntries: { manifestData in
            guard let manifestObject = (try? JSONSerialization.jsonObject(with: manifestData)) as? [String: Any],
                  let format = manifestObject["format"] as? String, [packageFormat, kitSpecPackageFormat].contains(format),
                  let kitIdentity = manifestObject["kit"] as? [String: Any],
                  let slug = kitIdentity["slug"] as? String, let version = kitIdentity["version"] as? String,
                  let entryObjects = manifestObject["entries"] as? [[String: Any]] else {
                throw ElfImportRejection.missingOrDamagedManifest
            }
            manifestFormat = format
            manifestSlug = slug
            manifestVersion = version
            return try entryObjects.map { entryObject in
                guard let path = entryObject["path"] as? String, let size = KitRegistryIndexReading.integerValue(entryObject["size"]),
                      let sha256 = entryObject["sha256"] as? String else { throw ElfImportRejection.missingOrDamagedManifest }
                return ElfPackageEntry(path: path, size: size, sha256: sha256)
            }
        })
    } catch let rejection as ElfImportRejection {
        print("BAD        \(displayName): \(packageRefusal(rejection)) — elfhub refuses it")
        return nil
    } catch {
        print("BAD        \(displayName) isn't a .kit elfhub reads")
        return nil
    }
    var kitFiles: [String: Data] = [:]
    for validatedFile in validatedFiles where validatedFile.path.hasPrefix(KitPackageLayout.kitFolderPrefix) {
        kitFiles[String(validatedFile.path.dropFirst(KitPackageLayout.kitFolderPrefix.count))] = validatedFile.data
    }
    return (manifestFormat, manifestSlug, manifestVersion, kitFiles)
}

/// Why elfhub refuses a package, for the registry's maintainer.
func packageRefusal(_ rejection: ElfImportRejection) -> String {
    let limits = KitPackageLayout.limits
    switch rejection {
    case .notAnElfFile, .madeByAnEarlyTestBuild: return "it isn't a zip elfhub reads"
    case .missingOrDamagedManifest: return "its manifest.json doesn't read"
    case .madeByANewerElfhub: return "its manifest is of a newer format"
    case .tooManyEntries: return "it has more than \(limits.maximumEntryCount) files"
    case .tooLarge:
        return "it is over \(KitPackageLayout.maximumPackageBytes / 1_048_576) MB, its files over \(limits.maximumTotalBytes / 1_048_576) MB "
            + "in all, a file over \(limits.maximumFileBytes / 1_048_576) MB, or a file is compressed more than "
            + "\(ElfImportValidator.maximumCompressionRatio) to 1"
    case let .unsupportedEntry(path): return "\(path) is stored in a way elfhub doesn't read (encrypted, a link or zip64)"
    case let .unsafePath(path): return "\(path) has a name elfhub won't write"
    case let .unexpectedEntry(path): return "\(path) doesn't belong in a .kit (outside kit/, or a hidden name)"
    case let .duplicateEntry(path): return "\(path) appears twice"
    case let .checksumMismatch(path): return "\(path) isn't the file its manifest lists"
    }
}

/// `check` on a Kit Spec registry: --check, then every listed package as elfhub 0.3.0 will verify and add it.
func checkKitSpecRegistry(registryURL: URL) {
    let indexURL = registryURL.appendingPathComponent("index.json")
    var problemCount = checkIndexAgainstSchema(indexURL: indexURL)
    guard let indexData = FileManager.default.contents(atPath: indexURL.path),
          let reading = try? KitRegistryIndexReading.readEntries(fromIndexData: indexData) else { exit(1) }
    for registryEntry in reading.entries {
        let packageURL = registryURL.appendingPathComponent(registryEntry.file)
        guard let packageData = FileManager.default.contents(atPath: packageURL.path) else {
            print("MISSING    \(registryEntry.slug): \(registryEntry.file)")
            problemCount += 1
            continue
        }
        guard packageData.count == registryEntry.size, sha256Hex(packageData) == registryEntry.sha256 else {
            print("BAD        \(registryEntry.slug): \(registryEntry.file)'s size or SHA-256 isn't the one index.json lists")
            problemCount += 1
            continue
        }
        guard let package = packageContents(packageData: packageData, displayName: registryEntry.file) else {
            problemCount += 1
            continue
        }
        var entryProblems: [String] = []
        if package.slug != registryEntry.slug || package.version != registryEntry.version {
            entryProblems.append("its manifest names \(package.slug) \(package.version), not \(registryEntry.slug) \(registryEntry.version)")
        }
        let disagreements = KitRegistryIndexReading.fieldsThePackageDisagreesWith(entry: registryEntry, kitFiles: package.files)
        if !disagreements.isEmpty {
            entryProblems.append("its kit.json disagrees with index.json on \(disagreements.joined(separator: ", ")): elfhub refuses it")
        }
        var kitTextFiles: [KitContents.TextFile] = []
        for (filePath, fileData) in package.files.sorted(by: { $0.key < $1.key }) {
            guard let fileText = String(data: fileData, encoding: .utf8) else {
                entryProblems.append("\(filePath) isn't text, so it can't be checked")
                continue
            }
            kitTextFiles.append(KitContents.TextFile(path: filePath, text: fileText))
        }
        let staticCheckFindings = KitStaticChecks.findings(inFiles: kitTextFiles)
        for finding in staticCheckFindings where !finding.blocksUse {
            print("look at    \(registryEntry.file): \(finding.shortDescription)")
        }
        if let blockingFinding = staticCheckFindings.first(where: { $0.blocksUse }) {
            entryProblems.append("\(blockingFinding.shortDescription) — elfhub blocks a kit that does this")
        }
        // Earlier packages stay beside the listed one; a newer one beside it means index.json is behind.
        let packageFolderURL = packageURL.deletingLastPathComponent()
        let siblingNames = (try? FileManager.default.contentsOfDirectory(atPath: packageFolderURL.path)) ?? []
        let versionPrefix = "\(registryEntry.slug)-"
        for siblingName in siblingNames where siblingName.hasPrefix(versionPrefix) && siblingName.hasSuffix(".kit") {
            let siblingVersion = String(siblingName.dropFirst(versionPrefix.count).dropLast(".kit".count))
            if KitRegistryIndexReading.isSpecVersion(siblingVersion),
               KitVersionOrder.isVersion(siblingVersion, newerThan: registryEntry.version) {
                entryProblems.append("\(siblingName) is newer than the \(registryEntry.version) index.json lists")
            }
        }
        if entryProblems.isEmpty {
            print("ok         \(registryEntry.slug) \(registryEntry.version) (\(registryEntry.file))")
        } else {
            for entryProblem in entryProblems { print("BAD        \(registryEntry.slug): \(entryProblem)") }
            problemCount += entryProblems.count
        }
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
case "--check":
    guard arguments.count >= 2 else { fail("say which registry folder or index.json to check") }
    var indexURL = URL(fileURLWithPath: arguments[1])
    var isDirectory: ObjCBool = false
    if FileManager.default.fileExists(atPath: indexURL.path, isDirectory: &isDirectory), isDirectory.boolValue {
        indexURL.appendPathComponent("index.json")
    }
    if checkIndexAgainstSchema(indexURL: indexURL) > 0 { exit(1) }
default:
    fail("use --check <registry folder or index.json>, check <registry folder> or index <registry folder> (see the top of this file)")
}
