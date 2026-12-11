#!/usr/bin/env swift
//
//  kit-registry.swift
//
//  The maintainer's tool for elfhub's official kit registry (the
//  eshan-chawla/elfhub-kits repo: index.json and kits/<slug>.kit). elfhub
//  adds a registry kit only when its entry's signature matches the public
//  key built into the app (KitRegistrySignature in elfhub/KitRegistry.swift);
//  this tool makes that key and signs the kits.
//
//    swift scripts/kits/kit-registry.swift make-key
//        Makes the Ed25519 signing key, keeps its private half in your login
//        keychain ("elfhub kit registry signing key") and prints the public
//        half to put in KitRegistrySignature.officialPublicKeyBase64. Back
//        the private half up somewhere safe: without it, no kit can be
//        signed for the elfhub builds that carry its public half.
//    swift scripts/kits/kit-registry.swift public-key
//        Prints the public half again.
//    swift scripts/kits/kit-registry.swift sign <registry folder>
//        Checks every kits/<slug>.kit (its manifest, every file's SHA-256,
//        its name and version) and writes index.json with each kit's size,
//        SHA-256 and signature. An unchanged kit keeps its signature; a
//        changed one must have a new version in its KIT.md.
//    swift scripts/kits/kit-registry.swift verify <registry folder> [--public-key <base64>]
//        Checks index.json against the files and the public key.
//
//  --key-file <path> uses a key in a file instead of the keychain (for
//  trying the tool out; never for the real key).
//
//  What is signed, exactly as elfhub checks it:
//    "elfhub-kit-signature-v1\n<slug>\n<version>\n<SHA-256 of the .kit, lowercase hex>"
//

import CryptoKit
import Foundation
import Security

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
    var signature: String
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
let keychainService = "elfhub kit registry signing key"
let keychainAccount = "elfhub-kits"

// MARK: - Helpers

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("kit-registry: \(message)\n".utf8))
    exit(1)
}

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func signedMessage(slug: String, version: String, packageSHA256: String) -> Data {
    Data("elfhub-kit-signature-v1\n\(slug)\n\(version)\n\(packageSHA256.lowercased())".utf8)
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

// MARK: - The key

func optionValue(_ optionName: String, in arguments: [String]) -> String? {
    guard let optionIndex = arguments.firstIndex(of: optionName), optionIndex + 1 < arguments.count else { return nil }
    return arguments[optionIndex + 1]
}

func storePrivateKey(_ privateKey: Curve25519.Signing.PrivateKey, keyFilePath: String?) {
    let privateKeyBase64 = privateKey.rawRepresentation.base64EncodedString()
    if let keyFilePath {
        guard !FileManager.default.fileExists(atPath: keyFilePath) else { fail("\(keyFilePath) already exists") }
        guard FileManager.default.createFile(atPath: keyFilePath, contents: Data(privateKeyBase64.utf8), attributes: [.posixPermissions: 0o600]) else {
            fail("couldn't write \(keyFilePath)")
        }
        return
    }
    let addQuery: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: keychainService,
        kSecAttrAccount as String: keychainAccount,
        kSecAttrLabel as String: keychainService,
        kSecAttrComment as String: "Ed25519 key that signs elfhub's official kits. Back it up somewhere safe.",
        kSecValueData as String: Data(privateKeyBase64.utf8),
    ]
    let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    if addStatus == errSecDuplicateItem { fail("the keychain already has an \"\(keychainService)\": keep using it") }
    guard addStatus == errSecSuccess else { fail("couldn't add the key to the keychain (\(addStatus))") }
}

func loadPrivateKey(keyFilePath: String?) -> Curve25519.Signing.PrivateKey {
    let privateKeyBase64: String
    if let keyFilePath {
        guard let keyFileData = FileManager.default.contents(atPath: keyFilePath),
              let keyFileText = String(data: keyFileData, encoding: .utf8) else { fail("couldn't read \(keyFilePath)") }
        privateKeyBase64 = keyFileText
    } else {
        let readQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var keychainItem: CFTypeRef?
        let readStatus = SecItemCopyMatching(readQuery as CFDictionary, &keychainItem)
        guard readStatus == errSecSuccess, let keyData = keychainItem as? Data,
              let keyText = String(data: keyData, encoding: .utf8) else {
            fail("no \"\(keychainService)\" in the keychain (make one with make-key)")
        }
        privateKeyBase64 = keyText
    }
    guard let rawKey = Data(base64Encoded: privateKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
          let privateKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: rawKey) else {
        fail("the signing key isn't an Ed25519 key")
    }
    return privateKey
}

// MARK: - Reading a .kit

/// The registry entry for one .kit, unsigned, after checking it the way
/// elfhub will: its manifest, every file against its SHA-256 and size, and
/// that it's named after its slug.
func unsignedEntry(forPackageAt packageURL: URL) -> RegistryEntry {
    let fileName = packageURL.lastPathComponent
    guard let packageData = FileManager.default.contents(atPath: packageURL.path) else { fail("couldn't read \(fileName)") }
    guard packageData.count <= 25 * 1024 * 1024 else { fail("\(fileName) is over 25 MB") }
    guard let manifest = try? JSONDecoder().decode(PackageManifest.self, from: unzipOutput(["-p", packageURL.path, "manifest.json"])),
          manifest.format == packageFormat else { fail("\(fileName) isn't a .kit elfhub exported") }
    let packageSlug = String(fileName.dropLast(".kit".count))
    guard isSlug(manifest.kit.slug), manifest.kit.slug == packageSlug else {
        fail("\(fileName) holds the kit \"\(manifest.kit.slug)\": name the file \(manifest.kit.slug).kit")
    }
    guard !manifest.kit.version.trimmingCharacters(in: .whitespaces).isEmpty else {
        fail("\(fileName) has no version: add one to its KIT.md (version: 1.0) and export it again")
    }
    let listedNames = Set(String(decoding: unzipOutput(["-Z1", packageURL.path]), as: UTF8.self)
        .split(separator: "\n").map(String.init).filter { !$0.hasSuffix("/") })
    guard listedNames == Set(manifest.entries.map(\.path) + ["manifest.json"]) else {
        fail("\(fileName)'s files aren't the ones its manifest lists")
    }
    for manifestEntry in manifest.entries {
        guard manifestEntry.path.hasPrefix("kit/") else { fail("\(fileName) has \(manifestEntry.path) outside kit/") }
        let entryData = unzipOutput(["-p", packageURL.path, manifestEntry.path])
        guard entryData.count == manifestEntry.size, sha256Hex(entryData) == manifestEntry.sha256 else {
            fail("\(fileName): \(manifestEntry.path) doesn't match its manifest")
        }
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
        sha256: sha256Hex(packageData),
        signature: ""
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

func sign(registryURL: URL, privateKey: Curve25519.Signing.PrivateKey) {
    let earlierEntriesBySlug = Dictionary(uniqueKeysWithValues: (readIndex(in: registryURL)?.kits ?? []).map { ($0.slug, $0) })
    var signedEntries: [RegistryEntry] = []
    for packageURL in packageURLs(in: registryURL) {
        var registryEntry = unsignedEntry(forPackageAt: packageURL)
        let message = signedMessage(slug: registryEntry.slug, version: registryEntry.version, packageSHA256: registryEntry.sha256)
        if let earlierEntry = earlierEntriesBySlug[registryEntry.slug] {
            if earlierEntry.sha256 == registryEntry.sha256,
               let earlierSignature = Data(base64Encoded: earlierEntry.signature),
               privateKey.publicKey.isValidSignature(earlierSignature, for: message) {
                registryEntry.signature = earlierEntry.signature
                signedEntries.append(registryEntry)
                print("unchanged  \(registryEntry.slug) \(registryEntry.version)")
                continue
            }
            if earlierEntry.sha256 != registryEntry.sha256, earlierEntry.version == registryEntry.version {
                fail("\(registryEntry.slug) changed but is still version \(registryEntry.version): raise the version in its KIT.md so elfhub offers the update")
            }
        }
        guard let signature = try? privateKey.signature(for: message) else { fail("couldn't sign \(registryEntry.slug)") }
        registryEntry.signature = signature.base64EncodedString()
        signedEntries.append(registryEntry)
        print("signed     \(registryEntry.slug) \(registryEntry.version)")
    }
    let registryIndex = RegistryIndex(format: registryFormat, formatVersion: registryFormatVersion, kits: signedEntries.sorted { $0.slug < $1.slug })
    let indexEncoder = JSONEncoder()
    indexEncoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    guard var indexData = try? indexEncoder.encode(registryIndex) else { fail("couldn't write index.json") }
    indexData.append(Data("\n".utf8))
    do {
        try indexData.write(to: registryURL.appendingPathComponent("index.json"), options: .atomic)
    } catch {
        fail("couldn't write index.json: \(error.localizedDescription)")
    }
    print("wrote index.json with \(signedEntries.count) kit\(signedEntries.count == 1 ? "" : "s")")
}

func verify(registryURL: URL, publicKey: Curve25519.Signing.PublicKey) {
    guard let registryIndex = readIndex(in: registryURL) else { fail("there's no index.json") }
    var problemCount = 0
    for registryEntry in registryIndex.kits {
        let packageURL = registryURL.appendingPathComponent(registryEntry.file)
        guard registryEntry.file == "kits/\(registryEntry.slug).kit", FileManager.default.fileExists(atPath: packageURL.path) else {
            print("MISSING    \(registryEntry.slug): \(registryEntry.file)")
            problemCount += 1
            continue
        }
        let packageEntry = unsignedEntry(forPackageAt: packageURL)
        let message = signedMessage(slug: registryEntry.slug, version: registryEntry.version, packageSHA256: packageEntry.sha256)
        let signatureMatches = Data(base64Encoded: registryEntry.signature).map { publicKey.isValidSignature($0, for: message) } ?? false
        if packageEntry.sha256 == registryEntry.sha256, packageEntry.size == registryEntry.size,
           packageEntry.version == registryEntry.version, signatureMatches {
            print("ok         \(registryEntry.slug) \(registryEntry.version)")
        } else {
            print("BAD        \(registryEntry.slug): its file, size, version or signature doesn't match")
            problemCount += 1
        }
    }
    let listedFiles = Set(registryIndex.kits.map(\.file))
    for packageURL in packageURLs(in: registryURL) where !listedFiles.contains("kits/\(packageURL.lastPathComponent)") {
        print("UNSIGNED   kits/\(packageURL.lastPathComponent) isn't in index.json yet")
        problemCount += 1
    }
    if problemCount > 0 { exit(1) }
}

// MARK: - Main

let arguments = Array(CommandLine.arguments.dropFirst())
let keyFilePath = optionValue("--key-file", in: arguments)
switch arguments.first {
case "make-key":
    let privateKey = Curve25519.Signing.PrivateKey()
    storePrivateKey(privateKey, keyFilePath: keyFilePath)
    print("Public key (put it in KitRegistrySignature.officialPublicKeyBase64, elfhub/KitRegistry.swift):")
    print(privateKey.publicKey.rawRepresentation.base64EncodedString())
    if keyFilePath == nil {
        print("The private key is in your login keychain as \"\(keychainService)\". Back it up somewhere safe.")
    }
case "public-key":
    print(loadPrivateKey(keyFilePath: keyFilePath).publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard arguments.count >= 2 else { fail("say which registry folder to sign") }
    sign(registryURL: URL(fileURLWithPath: arguments[1], isDirectory: true), privateKey: loadPrivateKey(keyFilePath: keyFilePath))
case "verify":
    guard arguments.count >= 2 else { fail("say which registry folder to verify") }
    let publicKey: Curve25519.Signing.PublicKey
    if let publicKeyBase64 = optionValue("--public-key", in: arguments) {
        guard let publicKeyData = Data(base64Encoded: publicKeyBase64),
              let givenPublicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKeyData) else { fail("that public key isn't one") }
        publicKey = givenPublicKey
    } else {
        publicKey = loadPrivateKey(keyFilePath: keyFilePath).publicKey
    }
    verify(registryURL: URL(fileURLWithPath: arguments[1], isDirectory: true), publicKey: publicKey)
default:
    fail("use make-key, public-key, sign <registry folder> or verify <registry folder> (see the top of this file)")
}
