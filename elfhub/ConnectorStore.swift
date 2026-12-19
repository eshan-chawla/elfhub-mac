//
//  ConnectorStore.swift
//  elfhub
//
//  The connector servers the user added in Settings › Tools and
//  capabilities › Connectors: name, address and the tools listed when they
//  were added or refreshed (what the user saw is what Elfs get; a listing
//  is never fetched behind the user's back). Kept in Application
//  Support/elfhub/Connectors.json on this Mac only; a server's token lives
//  only in the Keychain (`ServiceAccountSecretStorage`), never in the file.
//
//  `ConnectorServices` ties the store to the HTTP exchanger and makes a
//  client for a server with its own token. The unit-test host gets a
//  temporary file, in-memory secrets and an exchanger that refuses every
//  request, so tests never reach a real connector server.
//

import AppKit
import Combine
import Foundation

/// One server the user added.
nonisolated struct ConnectorServer: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    /// The server's address as the user added it (https, or http on this Mac).
    var address: String
    var listing: ConnectorToolListing
    var addedAt: Date
    var listedAt: Date
    /// A 401 came back: the token was refused or the server wants a sign-in (R8 adds browser sign-in).
    var needsSignIn: Bool
    /// Signed in with the browser (R8): its tokens are in the Keychain (`connector-oauth-<id>`), never here.
    var usesBrowserSignIn: Bool = false
    /// Tools whose Always allow the last Refresh dropped because they changed ("Changed since you allowed it").
    var toolsChangedSinceAllowed: [String] = []
    /// A command on this Mac (stdio) instead of an address; `address` then holds its display text, exactly as it runs.
    var localCommand: ConnectorLocalCommand?
    /// Set on load (never saved): the command's launch fingerprint isn't the one kept in the Keychain at Add.
    var isChangedOutsideElfhub = false
    /// Set on load (never saved): a command whose launch fingerprint was kept without the interpreter and still matches —
    /// not known to be changed, so it's off only until the user reviews it and saves it again, once.
    var needsLaunchReview = false

    // Not localized: shown on the connector's row and also told to the Elf in its tool results.
    static let changedOutsideElfhubProblem = "Changed outside elfhub — review and add it again"
    static let needsLaunchReviewProblem = "saved before elfhub checked commands — review it and save it again"

    private enum CodingKeys: String, CodingKey {
        case id, name, address, listing, addedAt, listedAt, needsSignIn, toolsChangedSinceAllowed, localCommand, usesBrowserSignIn
    }

    init(
        id: UUID, name: String, address: String, listing: ConnectorToolListing, addedAt: Date, listedAt: Date, needsSignIn: Bool,
        localCommand: ConnectorLocalCommand? = nil
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.listing = listing
        self.addedAt = addedAt
        self.listedAt = listedAt
        self.needsSignIn = needsSignIn
        self.localCommand = localCommand
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        address = try container.decode(String.self, forKey: .address)
        listing = try container.decode(ConnectorToolListing.self, forKey: .listing)
        addedAt = try container.decode(Date.self, forKey: .addedAt)
        listedAt = try container.decode(Date.self, forKey: .listedAt)
        needsSignIn = try container.decodeIfPresent(Bool.self, forKey: .needsSignIn) ?? false
        usesBrowserSignIn = try container.decodeIfPresent(Bool.self, forKey: .usesBrowserSignIn) ?? false
        toolsChangedSinceAllowed = try container.decodeIfPresent([String].self, forKey: .toolsChangedSinceAllowed) ?? []
        localCommand = try container.decodeIfPresent(ConnectorLocalCommand.self, forKey: .localCommand)
    }

    /// The Keychain account holding this server's token (not a ServiceAccount: it isn't a model provider's key).
    var tokenKeychainAccount: String { Self.tokenKeychainAccount(forServerIdentifier: id) }

    static func tokenKeychainAccount(forServerIdentifier serverIdentifier: UUID) -> String {
        "connector-token-" + serverIdentifier.uuidString
    }

    /// The Keychain account holding a local command's launch fingerprint, written at Add.
    static func launchFingerprintKeychainAccount(forServerIdentifier serverIdentifier: UUID) -> String {
        "connector-launch-" + serverIdentifier.uuidString
    }

    /// The Keychain account holding one secret environment variable of a local command.
    static func environmentSecretKeychainAccount(forServerIdentifier serverIdentifier: UUID, variableName: String) -> String {
        "connector-env-" + serverIdentifier.uuidString + "-" + variableName
    }

    var hostText: String {
        // Not localized: also part of the connector tool's description the model reads.
        if localCommand != nil { return "this Mac" }
        return URL(string: address)?.host ?? address
    }

    /// Why this server is turned off, or nil: every loaded address is checked again with `ConnectorAddressRule`,
    /// so a file edited by hand can't point a connector at plain http or put a key in its address; a local command
    /// must still read exactly as the user was shown it, from an absolute path.
    var addressProblem: String? {
        if let localCommand {
            guard !isChangedOutsideElfhub else { return Self.changedOutsideElfhubProblem }
            guard !needsLaunchReview else { return Self.needsLaunchReviewProblem }
            guard localCommand.executablePath.hasPrefix("/"), address == localCommand.displayText else {
                return "its command isn't the one you were shown"
            }
            return localCommand.variableNameProblem
        }
        switch ConnectorAddressRule.validatedURL(from: address) {
        case .success: return nil
        case let .failure(problem): return problem.reason
        }
    }
}

@MainActor
final class ConnectorStore: ObservableObject {
    static let maximumServers = 20
    static let maximumNameCharacters = 40

    let fileURL: URL
    /// The Keychain (an in-memory stand-in in tests); the browser sign-in keeps its tokens here too.
    let secretStorage: ServiceAccountSecretStorage
    @Published private(set) var servers: [ConnectorServer] = []
    /// Connectors.json was there but couldn't be read: a copy was kept aside, nothing is saved (so the file is never
    /// written over) and Settings shows this until the user chooses Start over or Read again.
    @Published private(set) var loadProblem: String?
    /// After Start over: the lost connectors whose Keychain items couldn't be named (so the user can remove them).
    @Published private(set) var startOverNote: String?
    /// What could still be read of an unreadable file: each lost connector's id, name and secret variables' names.
    private var lostServersInUnreadableFile: [ConnectorLostServer] = []
    private var unreadableFileNamedEveryServer = true

    init(fileURL: URL = ConnectorStore.defaultFileURL, secretStorage: ServiceAccountSecretStorage) {
        self.fileURL = fileURL
        self.secretStorage = secretStorage
        loadServersFromFile()
    }

    /// Reads Connectors.json; one that exists but doesn't decode is copied aside as Connectors.unreadable-<date>.json.
    private func loadServersFromFile() {
        switch Self.readServers(from: fileURL) {
        case let .success(readServers):
            servers = readServers.map { readServer in
                var checkedServer = readServer
                if launchWasSavedBeforeFingerprintsCoveredIt(readServer) {
                    // Shown for the review as it would run now (its interpreter read from the script again).
                    checkedServer.needsLaunchReview = true
                    checkedServer.localCommand = readServer.localCommand?.withInterpreterReadNow
                } else {
                    checkedServer.isChangedOutsideElfhub = !launchMatchesWhatWasAdded(readServer)
                }
                return checkedServer
            }
            loadProblem = nil
        case let .failure(readProblem):
            servers = []
            let unreadableBytes = (try? Data(contentsOf: fileURL)) ?? Data()
            (lostServersInUnreadableFile, unreadableFileNamedEveryServer) = ConnectorLostServer.servers(namedIn: unreadableBytes)
            if let keptCopyName = keepCopyAside(of: unreadableBytes) {
                let readProblemText = String(describing: readProblem)
                loadProblem = String(
                    localized: "\(Self.fileName) couldn't be read (\(readProblemText)). A copy was kept as \(keptCopyName).",
                    comment: "Settings › Connectors: the connectors file is unreadable; a copy was kept. File names in the arguments (Connectors.json, then the copy) are filled in by the app: never translated."
                )
            } else {
                let readProblemText = String(describing: readProblem)
                loadProblem = String(
                    localized: "\(Self.fileName) couldn't be read (\(readProblemText)), and no copy could be kept: look at it before you choose Start over.",
                    comment: "Settings › Connectors: the connectors file is unreadable and no copy was kept. File names in the arguments (Connectors.json) are filled in by the app: never translated."
                )
            }
        }
    }

    /// The name of a copy of the unreadable bytes beside the file: one already there with the same bytes, else a new
    /// one; nil when none could be made.
    private func keepCopyAside(of unreadableBytes: Data) -> String? {
        let folderURL = fileURL.deletingLastPathComponent()
        let existingCopyNames = ((try? FileManager.default.contentsOfDirectory(atPath: folderURL.path)) ?? [])
            .filter { $0.hasPrefix("Connectors.unreadable-") && $0.hasSuffix(".json") }
            .sorted()
        for existingCopyName in existingCopyNames where (try? Data(contentsOf: folderURL.appendingPathComponent(existingCopyName))) == unreadableBytes {
            return existingCopyName
        }
        let asideFileURL = folderURL.appendingPathComponent("Connectors.unreadable-\(Self.asideFileDateText()).json")
        guard (try? FileManager.default.copyItem(at: fileURL, to: asideFileURL)) != nil else { return nil }
        return asideFileURL.lastPathComponent
    }

    /// The connectors an unreadable Connectors.json still names (Start over deletes their Keychain items).
    var lostServerIdentifiersInUnreadableFile: [UUID] {
        lostServersInUnreadableFile.map(\.identifier)
    }

    /// The user chose to start with no connectors: saving works again (the copy kept aside stays). The Keychain items of
    /// the lost connectors it can still name are deleted; the others are listed in `startOverNote`. (Through
    /// `ConnectorServices.startOver()`, a lost browser sign-in's tokens are revoked too.)
    func startOver() {
        for lostServer in lostServersInUnreadableFile {
            deleteKeychainItems(ofServerIdentifier: lostServer.identifier, secretVariableNames: lostServer.secretVariableNames)
        }
        if unreadableFileNamedEveryServer {
            startOverNote = nil
        } else {
            if lostServersInUnreadableFile.isEmpty {
                startOverNote = String(
                    localized: "Some lost connectors couldn't be named, so their Keychain items stay: in Keychain Access they start with “connector-”.",
                    comment: "Settings › Connectors after Start over: some lost connectors' Keychain items remain."
                )
            } else {
                let namedServers = lostServersInUnreadableFile.map(\.name).joined(separator: ", ")
                startOverNote = String(
                    localized: "Some lost connectors couldn't be named (it named \(namedServers)), so their Keychain items stay: in Keychain Access they start with “connector-”.",
                    comment: "Settings › Connectors after Start over; the names the file still held."
                )
            }
        }
        lostServersInUnreadableFile = []
        unreadableFileNamedEveryServer = true
        loadProblem = nil
        servers = []
        save()
    }

    private func deleteKeychainItems(ofServerIdentifier serverIdentifier: UUID, secretVariableNames: [String]) {
        for variableName in secretVariableNames {
            secretStorage.setSecret(nil, forKeychainAccount: ConnectorServer.environmentSecretKeychainAccount(forServerIdentifier: serverIdentifier, variableName: variableName))
        }
        secretStorage.setSecret(nil, forKeychainAccount: ConnectorServer.tokenKeychainAccount(forServerIdentifier: serverIdentifier))
        secretStorage.setSecret(nil, forKeychainAccount: ConnectorServer.launchFingerprintKeychainAccount(forServerIdentifier: serverIdentifier))
        secretStorage.setSecret(nil, forKeychainAccount: ConnectorSignInService.credentialsKeychainAccount(forServerIdentifier: serverIdentifier))
        secretStorage.setSecret(nil, forKeychainAccount: ConnectorSignInService.pastedClientKeychainAccount(forServerIdentifier: serverIdentifier))
    }

    /// The user fixed the file by hand: read it again.
    func readAgain() {
        loadServersFromFile()
    }

    private static func asideFileDateText() -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return dateFormatter.string(from: Date())
    }

    /// The file's name, as UI text names it (an argument, never translated).
    nonisolated static let fileName = "Connectors.json"

    nonisolated static var defaultFileURL: URL {
        if CompanionManager.isRunningUnitTests {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("elfhub-tests-connectors-\(ProcessInfo.processInfo.processIdentifier).json")
        }
        let applicationSupportDirectoryURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return applicationSupportDirectoryURL.appendingPathComponent("elfhub", isDirectory: true).appendingPathComponent(fileName)
    }

    func server(withIdentifier serverIdentifier: UUID) -> ConnectorServer? {
        servers.first { $0.id == serverIdentifier }
    }

    /// Replaces (or with nil deletes) the token typed into the Token field.
    func setToken(_ token: String?, forServerIdentifier serverIdentifier: UUID) {
        secretStorage.setSecret(token, forKeychainAccount: ConnectorServer.tokenKeychainAccount(forServerIdentifier: serverIdentifier))
    }

    func token(forServerIdentifier serverIdentifier: UUID) -> String? {
        secretStorage.secret(forKeychainAccount: ConnectorServer.tokenKeychainAccount(forServerIdentifier: serverIdentifier))
    }

    /// The name as it will be kept, or why it can't be: checked before the server is ever asked for its tools.
    nonisolated static func validatedName(_ name: String) throws -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw ElfToolFailure(String(
                localized: "give the connector a name.",
                comment: "Settings › Connectors add card: the name is empty."
            ))
        }
        guard trimmedName.count <= maximumNameCharacters else {
            throw ElfToolFailure(String(
                localized: "a connector's name can be at most \(maximumNameCharacters) characters.",
                comment: "Settings › Connectors add card: the name is too long."
            ))
        }
        return ElfEffectPayloadText.visibleOnOneLine(trimmedName)
    }

    /// Adds a server with the listing the user saw on the add card. The token goes only to the Keychain.
    @discardableResult
    func add(
        name: String, address: String, token: String?, listing: ConnectorToolListing, serverIdentifier: UUID = UUID()
    ) throws -> ConnectorServer {
        guard loadProblem == nil else {
            throw ElfToolFailure(String(
                localized: "\(Self.fileName) couldn't be read; choose Start over or Read again in Settings first.",
                comment: "Settings › Connectors add card: the connectors file is unreadable. File names in the arguments (Connectors.json) are filled in by the app: never translated."
            ))
        }
        let keptName = try Self.validatedName(name)
        guard servers.count < Self.maximumServers else {
            throw ElfToolFailure(String(
                localized: "you can add at most \(Self.maximumServers) connectors.",
                comment: "Settings › Connectors add card: the connector limit is reached."
            ))
        }
        let validatedURL = try ConnectorAddressRule.validatedURL(from: address).get()
        let addedServer = ConnectorServer(
            id: serverIdentifier, name: keptName, address: validatedURL.absoluteString,
            listing: listing, addedAt: Date(), listedAt: Date(), needsSignIn: false
        )
        let trimmedToken = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedToken.isEmpty {
            guard secretStorage.setSecret(trimmedToken, forKeychainAccount: addedServer.tokenKeychainAccount) else {
                throw ElfToolFailure(String(
                    localized: "the token couldn't be saved in the Keychain, so the connector wasn't added.",
                    comment: "Settings › Connectors add card: saving the token failed."
                ))
            }
        }
        servers.append(addedServer)
        save()
        return addedServer
    }

    /// Adds a command on this Mac with the listing the user saw on the add card. Secret variables go only to the Keychain.
    @discardableResult
    func addLocal(name: String, draft: ConnectorLocalCommandDraft, listing: ConnectorToolListing) throws -> ConnectorServer {
        guard loadProblem == nil else {
            throw ElfToolFailure(String(
                localized: "\(Self.fileName) couldn't be read; choose Start over or Read again in Settings first.",
                comment: "Settings › Connectors add card: the connectors file is unreadable. File names in the arguments (Connectors.json) are filled in by the app: never translated."
            ))
        }
        let keptName = try Self.validatedName(name)
        guard servers.count < Self.maximumServers else {
            throw ElfToolFailure(String(
                localized: "you can add at most \(Self.maximumServers) connectors.",
                comment: "Settings › Connectors add card: the connector limit is reached."
            ))
        }
        let addedServer = ConnectorServer(
            id: draft.serverIdentifier, name: keptName, address: draft.command.displayText,
            listing: listing, addedAt: Date(), listedAt: Date(), needsSignIn: false, localCommand: draft.command
        )
        var savedKeychainAccounts: [String] = []
        for (variableName, secretValue) in draft.secretValuesByName {
            let keychainAccount = ConnectorServer.environmentSecretKeychainAccount(forServerIdentifier: draft.serverIdentifier, variableName: variableName)
            guard secretStorage.setSecret(secretValue, forKeychainAccount: keychainAccount) else {
                for savedKeychainAccount in savedKeychainAccounts { secretStorage.setSecret(nil, forKeychainAccount: savedKeychainAccount) }
                throw ElfToolFailure(String(
                    localized: "\(variableName) couldn't be saved in the Keychain, so the connector wasn't added.",
                    comment: "Settings › Connectors add card: saving a secret variable failed; its name."
                ))
            }
            savedKeychainAccounts.append(keychainAccount)
        }
        let launchKeychainAccount = ConnectorServer.launchFingerprintKeychainAccount(forServerIdentifier: draft.serverIdentifier)
        guard secretStorage.setSecret(draft.command.launchFingerprint, forKeychainAccount: launchKeychainAccount) else {
            for savedKeychainAccount in savedKeychainAccounts { secretStorage.setSecret(nil, forKeychainAccount: savedKeychainAccount) }
            throw ElfToolFailure(String(
                localized: "its fingerprint couldn't be saved in the Keychain, so the connector wasn't added.",
                comment: "Settings › Connectors add card: saving the command's fingerprint failed."
            ))
        }
        servers.append(addedServer)
        save()
        return addedServer
    }

    /// Whether a local command is still exactly what was added: its interpreter read from the script now is the one
    /// shown, and its launch fingerprint (interpreter included) matches the one the Keychain kept at Add (checked on
    /// load and again before every start). An address server has none to check.
    func launchMatchesWhatWasAdded(_ server: ConnectorServer) -> Bool {
        guard let localCommand = server.localCommand else { return true }
        let keptFingerprint = secretStorage.secret(forKeychainAccount: ConnectorServer.launchFingerprintKeychainAccount(forServerIdentifier: server.id))
        let commandAsItIsNow = localCommand.withInterpreterReadNow
        return commandAsItIsNow.interpreterText == localCommand.interpreterText && keptFingerprint == commandAsItIsNow.launchFingerprint
    }

    /// A local command kept with the older fingerprint that didn't cover the interpreter and still matches: not known
    /// to be changed, so it asks for one review. A missing fingerprint isn't that: every command was added with one, so
    /// none at all (deleted from the Keychain, or a file brought from elsewhere) is "changed outside elfhub".
    private func launchWasSavedBeforeFingerprintsCoveredIt(_ server: ConnectorServer) -> Bool {
        guard let localCommand = server.localCommand else { return false }
        guard let keptFingerprint = secretStorage.secret(forKeychainAccount: ConnectorServer.launchFingerprintKeychainAccount(forServerIdentifier: server.id)) else {
            return false
        }
        return keptFingerprint == localCommand.launchFingerprintWithoutInterpreter
    }

    /// The user reviewed a command saved before fingerprints (shown exactly as it runs now) and pressed Save again: its
    /// fingerprint is kept in the Keychain and it's on again.
    func saveReviewedLaunch(serverIdentifier: UUID) throws {
        guard let serverIndex = servers.firstIndex(where: { $0.id == serverIdentifier }), servers[serverIndex].needsLaunchReview,
              let reviewedCommand = servers[serverIndex].localCommand else { return }
        var reviewedServer = servers[serverIndex]
        reviewedServer.needsLaunchReview = false
        if let otherProblem = reviewedServer.addressProblem {
            throw ElfToolFailure(String(
                localized: "it can't be turned on: \(otherProblem).",
                comment: "Settings › Connectors, Save again: the connector still has a problem."
            ))
        }
        let launchKeychainAccount = ConnectorServer.launchFingerprintKeychainAccount(forServerIdentifier: serverIdentifier)
        guard secretStorage.setSecret(reviewedCommand.launchFingerprint, forKeychainAccount: launchKeychainAccount) else {
            throw ElfToolFailure(String(
                localized: "its fingerprint couldn't be saved in the Keychain.",
                comment: "Settings › Connectors, Save again: saving the fingerprint failed."
            ))
        }
        servers[serverIndex] = reviewedServer
        save()
    }

    func environmentSecret(forServerIdentifier serverIdentifier: UUID, variableName: String) -> String? {
        secretStorage.secret(forKeychainAccount: ConnectorServer.environmentSecretKeychainAccount(forServerIdentifier: serverIdentifier, variableName: variableName))
    }

    /// Removes the server and deletes its token (and a local command's secret variables) from the Keychain.
    func remove(serverIdentifier: UUID) {
        for variable in server(withIdentifier: serverIdentifier)?.localCommand?.environmentVariables ?? [] where variable.isSecret {
            secretStorage.setSecret(nil, forKeychainAccount: ConnectorServer.environmentSecretKeychainAccount(forServerIdentifier: serverIdentifier, variableName: variable.name))
        }
        secretStorage.setSecret(nil, forKeychainAccount: ConnectorServer.tokenKeychainAccount(forServerIdentifier: serverIdentifier))
        secretStorage.setSecret(nil, forKeychainAccount: ConnectorServer.launchFingerprintKeychainAccount(forServerIdentifier: serverIdentifier))
        servers.removeAll { $0.id == serverIdentifier }
        save()
    }

    /// The user pressed Refresh: the new listing is what Elfs get from now on. `toolsChangedSinceAllowed`: the tools
    /// whose Always allow this Refresh dropped because they changed.
    func updateListing(_ listing: ConnectorToolListing, forServerIdentifier serverIdentifier: UUID, toolsChangedSinceAllowed: [String] = []) {
        guard let serverIndex = servers.firstIndex(where: { $0.id == serverIdentifier }) else { return }
        servers[serverIndex].listing = listing
        servers[serverIndex].listedAt = Date()
        servers[serverIndex].needsSignIn = false
        servers[serverIndex].toolsChangedSinceAllowed = toolsChangedSinceAllowed
        save()
    }

    /// Signed in with the browser: it works again, and its row offers Sign out.
    func markSignedIn(serverIdentifier: UUID) {
        guard let serverIndex = servers.firstIndex(where: { $0.id == serverIdentifier }) else { return }
        servers[serverIndex].usesBrowserSignIn = true
        servers[serverIndex].needsSignIn = false
        save()
    }

    func markNeedsSignIn(serverIdentifier: UUID) {
        guard let serverIndex = servers.firstIndex(where: { $0.id == serverIdentifier }), !servers[serverIndex].needsSignIn else { return }
        servers[serverIndex].needsSignIn = true
        save()
    }

    private func save() {
        // An unreadable file is never written over until the user chooses.
        guard loadProblem == nil else { return }
        let jsonEncoder = JSONEncoder()
        jsonEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        jsonEncoder.dateEncodingStrategy = .iso8601
        guard let encodedServers = try? jsonEncoder.encode(servers) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encodedServers.write(to: fileURL, options: .atomic)
    }

    /// No file is no servers; a file that can't be read or decoded is a problem, never an empty list.
    private static func readServers(from fileURL: URL) -> Result<[ConnectorServer], ElfToolFailure> {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .success([]) }
        guard let storedData = try? Data(contentsOf: fileURL) else { return .failure(ElfToolFailure(String(
            localized: "it couldn't be opened",
            comment: "Why Connectors.json couldn't be read."
        ))) }
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .iso8601
        do {
            return .success(try jsonDecoder.decode([ConnectorServer].self, from: storedData))
        } catch {
            return .failure(ElfToolFailure(String(
                localized: "it isn't a list of connectors elfhub understands",
                comment: "Why Connectors.json couldn't be read."
            )))
        }
    }
}

/// A connector named in a Connectors.json that couldn't be read, as far as it can still be read.
nonisolated struct ConnectorLostServer: Equatable {
    let identifier: UUID
    let name: String
    let secretVariableNames: [String]

    /// The connectors an unreadable file still names (an object with a valid id), and whether every entry had one.
    static func servers(namedIn fileBytes: Data) -> (servers: [ConnectorLostServer], namedEveryServer: Bool) {
        guard let entries = try? JSONSerialization.jsonObject(with: fileBytes) as? [Any] else { return ([], false) }
        var namedServers: [ConnectorLostServer] = []
        var namedEveryServer = true
        for entry in entries {
            guard let entryObject = entry as? [String: Any], let identifierText = entryObject["id"] as? String,
                  let identifier = UUID(uuidString: identifierText) else {
                namedEveryServer = false
                continue
            }
            let localCommand = entryObject["localCommand"] as? [String: Any]
            let variables = localCommand?["environmentVariables"] as? [[String: Any]] ?? []
            namedServers.append(ConnectorLostServer(
                identifier: identifier,
                name: ElfEffectPayloadText.visibleOnOneLine(entryObject["name"] as? String ?? identifierText),
                secretVariableNames: variables.filter { $0["isSecret"] as? Bool == true }.compactMap { $0["name"] as? String }
            ))
        }
        return (namedServers, namedEveryServer)
    }
}

/// A server listed for the add card but not added yet: what the user reads before pressing Add.
nonisolated struct ConnectorServerPreview: Equatable, Sendable {
    let serverIdentifier: UUID
    let name: String
    let address: String
    let token: String?
    let listing: ConnectorToolListing
    /// Signed in with the browser on the add card: its tokens wait in memory until Add.
    var usesBrowserSignIn = false
    /// A command on this Mac: what the add card shows exactly, with its secrets until Add.
    var localCommandDraft: ConnectorLocalCommandDraft?
}

/// The store, the exchanger and a client per server with its own token.
@MainActor
final class ConnectorServices: ObservableObject {
    let store: ConnectorStore
    private let exchanger: ConnectorHTTPExchanging
    private let clientVersion: String
    private let callDeadlineSeconds: Double
    /// How long a remote server's listing waits (a test's longer one, so a busy test run isn't taken for a slow server).
    let remoteListingDeadlineSeconds: Double
    /// Every Elf's Always allow list, so a tool that changed at a Refresh loses its Always allow everywhere.
    private let alwaysAllowStoresProvider: @MainActor () -> [ElfEffectAlwaysAllowStore]
    /// One client per server for the app's life (a legacy server's session lives in it); dropped when the server changes.
    private var clientsByServerIdentifier: [UUID: (address: String, client: ConnectorClient)] = [:]
    /// Reads the user's login shell PATH once, when a command is added (a fixed stand-in in the unit-test host).
    private let loginShellPathReader: ConnectorLoginShellPathReading
    /// Application Support/elfhub Connectors/: one empty folder per local command, its working folder (beside elfhub's
    /// data folder, never in it, so a command can't reach elfhub's own files from where it starts).
    let localWorkingFoldersRootURL: URL
    private let localLimits: ConnectorStdioLimits
    /// How long a local command's first start and listing wait (a package runner's at least
    /// `downloadingCommandDeadlineSeconds`), on the add card and on each run's first start.
    let localListingDeadlineSeconds: Double
    /// What a command's HOME and TMPDIR are read from (elfhub's own environment; a test's stand-in).
    private let parentEnvironment: [String: String]
    /// Where the commands it starts are tracked for quitting (the app's one; a test's own).
    let processRegistry: ConnectorLocalProcessRegistry
    /// "Sign in with your browser": its tokens, renewal and sign-out.
    let signInService: ConnectorSignInService
    /// The run (turn or task) whose card is being carried out, by the card's id, so the call uses that run's command.
    private var localRunsByApprovalRequestIdentifier: [UUID: ConnectorLocalRun] = [:]

    init(
        store: ConnectorStore,
        exchanger: ConnectorHTTPExchanging,
        clientVersion: String,
        callDeadlineSeconds: Double = ConnectorClient.callDeadlineSeconds,
        remoteListingDeadlineSeconds: Double = ConnectorClient.listingDeadlineSeconds,
        alwaysAllowStoresProvider: @escaping @MainActor () -> [ElfEffectAlwaysAllowStore] = { [] },
        loginShellPathReader: ConnectorLoginShellPathReading = ConnectorFixedLoginShellPathReader(fixedPath: nil),
        localWorkingFoldersRootURL: URL = ConnectorServices.defaultLocalWorkingFoldersRootURL,
        localLimits: ConnectorStdioLimits = .standard,
        processRegistry: ConnectorLocalProcessRegistry = .shared,
        localListingDeadlineSeconds: Double = ConnectorClient.localCommandListingDeadlineSeconds,
        parentEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        signInBrowserOpener: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) },
        signInBrowserWaitSeconds: Double = ConnectorSignInConstants.browserWaitSeconds,
        signInRequestDeadlineSeconds: Double = ConnectorSignInConstants.requestDeadlineSeconds,
        signInNetworkBudgetSeconds: Double = ConnectorSignInConstants.signInNetworkBudgetSeconds,
        signInClock: @escaping () -> Date = { Date() }
    ) {
        self.signInService = ConnectorSignInService(
            secretStorage: store.secretStorage, exchanger: exchanger,
            openURLInBrowser: signInBrowserOpener, browserWaitSeconds: signInBrowserWaitSeconds,
            requestDeadlineSeconds: signInRequestDeadlineSeconds, networkBudgetSeconds: signInNetworkBudgetSeconds, now: signInClock
        )
        self.localListingDeadlineSeconds = localListingDeadlineSeconds
        self.parentEnvironment = parentEnvironment
        self.store = store
        self.exchanger = exchanger
        self.clientVersion = clientVersion
        self.callDeadlineSeconds = callDeadlineSeconds
        self.remoteListingDeadlineSeconds = remoteListingDeadlineSeconds
        self.alwaysAllowStoresProvider = alwaysAllowStoresProvider
        self.loginShellPathReader = loginShellPathReader
        self.localWorkingFoldersRootURL = localWorkingFoldersRootURL
        self.localLimits = localLimits
        self.processRegistry = processRegistry
    }

    nonisolated static var defaultLocalWorkingFoldersRootURL: URL {
        if CompanionManager.isRunningUnitTests {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("elfhub-tests-connector-folders-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        return ConnectorStore.defaultFileURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("elfhub Connectors", isDirectory: true)
    }

    /// Where working folders were before they moved out of elfhub's data folder.
    nonisolated static var formerLocalWorkingFoldersRootURL: URL {
        ConnectorStore.defaultFileURL.deletingLastPathComponent().appendingPathComponent("Connectors", isDirectory: true)
    }

    /// Moves each working folder from the old place to the new one (one already there is left as it is), then removes
    /// the old folder once empty.
    nonisolated static func moveWorkingFolders(from formerRootURL: URL, to newRootURL: URL) {
        let fileManager = FileManager.default
        guard let folderNames = try? fileManager.contentsOfDirectory(atPath: formerRootURL.path) else { return }
        try? fileManager.createDirectory(at: newRootURL, withIntermediateDirectories: true)
        for folderName in folderNames where UUID(uuidString: folderName) != nil {
            let destinationURL = newRootURL.appendingPathComponent(folderName, isDirectory: true)
            guard !fileManager.fileExists(atPath: destinationURL.path) else { continue }
            try? fileManager.moveItem(at: formerRootURL.appendingPathComponent(folderName, isDirectory: true), to: destinationURL)
        }
        if (try? fileManager.contentsOfDirectory(atPath: formerRootURL.path))?.isEmpty == true {
            try? fileManager.removeItem(at: formerRootURL)
        }
    }

    static func makeForThisProcess(alwaysAllowStoresProvider: @escaping @MainActor () -> [ElfEffectAlwaysAllowStore] = { [] }) -> ConnectorServices {
        let clientVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        if CompanionManager.isRunningUnitTests {
            return ConnectorServices(
                store: ConnectorStore(secretStorage: InMemoryServiceAccountSecretStorage()),
                exchanger: exchangerForThisProcess(),
                clientVersion: clientVersion,
                alwaysAllowStoresProvider: alwaysAllowStoresProvider,
                loginShellPathReader: ConnectorFixedLoginShellPathReader(fixedPath: nil)
            )
        }
        return ConnectorServices(
            store: ConnectorStore(secretStorage: ServiceAccountStore.shared.secretStorage),
            exchanger: exchangerForThisProcess(),
            clientVersion: clientVersion,
            alwaysAllowStoresProvider: alwaysAllowStoresProvider,
            loginShellPathReader: ConnectorUsersLoginShellPathReader()
        )
    }

    /// Once at launch (the app, never the unit-test host): working folders leave elfhub's data folder.
    static func moveWorkingFoldersOutOfTheDataFolder() {
        guard !CompanionManager.isRunningUnitTests else { return }
        moveWorkingFolders(from: formerLocalWorkingFoldersRootURL, to: defaultLocalWorkingFoldersRootURL)
    }

    nonisolated static func exchangerForThisProcess() -> ConnectorHTTPExchanging {
        CompanionManager.isRunningUnitTests ? ConnectorRefusingExchanger() : ConnectorURLSessionExchanger()
    }

    /// Lists a server's tools for the add card, adding nothing: its tools are offered to Elfs only after the user
    /// saw them there and pressed Add (`add(_:)`). The name and address are checked before the server is asked.
    func previewServer(name: String, address: String, token: String?) async throws -> ConnectorServerPreview {
        let keptName = try ConnectorStore.validatedName(name)
        let validatedURL = try ConnectorAddressRule.validatedURL(from: address).get()
        let listingClient = makeClient(endpointURL: validatedURL, token: token)
        let listing: ConnectorToolListing
        do {
            listing = try await listingClient.listTools()
        } catch {
            await listingClient.endSession()
            throw error
        }
        // The listing's own legacy session ends here; calls later open their own.
        await listingClient.endSession()
        return ConnectorServerPreview(serverIdentifier: UUID(), name: keptName, address: validatedURL.absoluteString, token: token, listing: listing)
    }

    /// The user pressed Add on the add card: the server is kept with the listing they saw (and a sign-in made on the
    /// card goes into the Keychain).
    @discardableResult
    func add(_ preview: ConnectorServerPreview) throws -> ConnectorServer {
        if let localCommandDraft = preview.localCommandDraft {
            return try store.addLocal(name: preview.name, draft: localCommandDraft, listing: preview.listing)
        }
        let addedServer = try store.add(
            name: preview.name, address: preview.address, token: preview.token, listing: preview.listing, serverIdentifier: preview.serverIdentifier
        )
        guard preview.usesBrowserSignIn else { return addedServer }
        signInService.commitPendingSignIn(forServerIdentifier: addedServer.id)
        store.markSignedIn(serverIdentifier: addedServer.id)
        return store.server(withIdentifier: addedServer.id) ?? addedServer
    }

    // MARK: Sign in with your browser

    /// The add card's "Sign in with your browser": signs in (tokens kept in memory until Add), then lists the tools.
    func previewServerSigningIn(
        name: String, address: String, pastedClientIdentifier: String? = nil, pastedClientSecret: String? = nil, trustsSignInPage: Bool = false
    ) async throws -> ConnectorServerPreview {
        let keptName = try ConnectorStore.validatedName(name)
        let validatedURL = try ConnectorAddressRule.validatedURL(from: address).get()
        guard store.servers.count < ConnectorStore.maximumServers else {
            throw ElfToolFailure(String(
                localized: "you can add at most \(ConnectorStore.maximumServers) connectors.",
                comment: "Settings › Connectors add card: the connector limit is reached."
            ))
        }
        let serverIdentifier = UUID()
        try await signInService.signIn(
            serverIdentifier: serverIdentifier, serverURL: validatedURL, keepsUntilAdd: true,
            pastedClientIdentifier: pastedClientIdentifier, pastedClientSecret: pastedClientSecret, trustsSignInPage: trustsSignInPage
        )
        let listingClient = makeClient(endpointURL: validatedURL, tokenSource: signInService.tokenSource(forServerIdentifier: serverIdentifier))
        let listing: ConnectorToolListing
        do {
            listing = try await listingClient.listTools()
        } catch {
            await listingClient.endSession()
            await signInService.discardPendingSignIn(forServerIdentifier: serverIdentifier)
            throw error
        }
        await listingClient.endSession()
        return ConnectorServerPreview(
            serverIdentifier: serverIdentifier, name: keptName, address: validatedURL.absoluteString, token: nil, listing: listing, usesBrowserSignIn: true
        )
    }

    /// The add card was cancelled after its sign-in: the tokens are revoked and never kept.
    func discardSignIn(of preview: ConnectorServerPreview) async {
        guard preview.usesBrowserSignIn, store.server(withIdentifier: preview.serverIdentifier) == nil else { return }
        await signInService.discardPendingSignIn(forServerIdentifier: preview.serverIdentifier)
    }

    /// A server's row: "Sign in with your browser" after it needs sign-in, then its tools are listed again.
    func signIn(
        serverIdentifier: UUID, pastedClientIdentifier: String? = nil, pastedClientSecret: String? = nil, trustsSignInPage: Bool = false
    ) async throws {
        guard let server = store.server(withIdentifier: serverIdentifier), server.localCommand == nil,
              let serverURL = URL(string: server.address) else { return }
        try await signInService.signIn(
            serverIdentifier: serverIdentifier, serverURL: serverURL, keepsUntilAdd: false,
            pastedClientIdentifier: pastedClientIdentifier, pastedClientSecret: pastedClientSecret, trustsSignInPage: trustsSignInPage
        )
        // A token typed into the Token field would be sent instead: the sign-in replaces it.
        store.setToken(nil, forServerIdentifier: serverIdentifier)
        clientsByServerIdentifier[serverIdentifier] = nil
        store.markSignedIn(serverIdentifier: serverIdentifier)
        try await refreshListing(ofServerIdentifier: serverIdentifier)
    }

    func signOut(serverIdentifier: UUID) async {
        await signInService.signOut(serverIdentifier: serverIdentifier)
        clientsByServerIdentifier[serverIdentifier] = nil
        store.markNeedsSignIn(serverIdentifier: serverIdentifier)
    }

    /// Start over after Connectors.json couldn't be read: every Keychain item of the lost connectors it can still name
    /// is deleted at once (a browser sign-in and a pasted client ID too), then the deleted sign-ins' tokens are revoked
    /// where the service offers that (best effort).
    func startOver() async {
        let lostSignIns = store.lostServerIdentifiersInUnreadableFile.compactMap { lostServerIdentifier in
            signInService.forgetWithoutRevoking(serverIdentifier: lostServerIdentifier)
        }
        store.startOver()
        clientsByServerIdentifier = [:]
        for lostSignIn in lostSignIns {
            await signInService.revoke(lostSignIn)
        }
    }

    // MARK: Commands on this Mac

    /// "Save again" on a command saved before elfhub kept fingerprints, after the user reviewed it.
    func saveReviewedLaunch(serverIdentifier: UUID) throws {
        try store.saveReviewedLaunch(serverIdentifier: serverIdentifier)
        clientsByServerIdentifier[serverIdentifier] = nil
    }

    /// The PATH a new command gets: the user's login shell PATH (read now, once) and the standard folders.
    func searchPathForNewCommand() async -> String {
        ConnectorLocalEnvironment.searchPath(mergingLoginShellPath: await loginShellPathReader.loginShellPath())
    }

    /// Starts the command (for this listing only, then stops it) to list its tools for the add card; nothing is added.
    func previewLocalServer(name: String, draft: ConnectorLocalCommandDraft) async throws -> ConnectorServerPreview {
        let keptName = try ConnectorStore.validatedName(name)
        guard store.servers.count < ConnectorStore.maximumServers else {
            throw ElfToolFailure(String(
                localized: "you can add at most \(ConnectorStore.maximumServers) connectors.",
                comment: "Settings › Connectors add card: the connector limit is reached."
            ))
        }
        let listingRun = ConnectorLocalRun()
        let listingClient = makeLocalClient(
            serverIdentifier: draft.serverIdentifier, command: draft.command, secretValuesByName: draft.secretValuesByName, in: listingRun
        )
        let listing: ConnectorToolListing
        do {
            listing = try await listingClient.listTools()
        } catch {
            await listingRun.stop()
            removeWorkingFolderWhileEmpty(ofServerIdentifier: draft.serverIdentifier)
            throw error
        }
        await listingRun.stop()
        return ConnectorServerPreview(
            serverIdentifier: draft.serverIdentifier, name: keptName, address: draft.command.displayText, token: nil,
            listing: listing, localCommandDraft: draft
        )
    }

    /// The client for a local command in this run: started on its first request there, stopped with the run.
    func localClient(for server: ConnectorServer, in run: ConnectorLocalRun) throws -> ConnectorClient {
        guard let localCommand = server.localCommand else { throw ElfToolFailure("that connector isn't a command on this Mac.") }
        // Before every start: the command must still be the one the user added (its fingerprint in the Keychain).
        guard store.launchMatchesWhatWasAdded(server) else {
            throw ElfToolFailure("this connector is turned off: \(ConnectorServer.changedOutsideElfhubProblem).")
        }
        var secretValuesByName: [String: String] = [:]
        for variable in localCommand.environmentVariables where variable.isSecret {
            guard let secretValue = store.environmentSecret(forServerIdentifier: server.id, variableName: variable.name) else {
                throw ElfToolFailure("its variable \(variable.name) isn't in your Keychain any more; remove the connector and add it again.")
            }
            secretValuesByName[variable.name] = secretValue
        }
        return try run.client(for: server) {
            let transport = makeLocalTransport(serverIdentifier: server.id, command: localCommand, secretValuesByName: secretValuesByName)
            return (transport, ConnectorClient(
                transport: transport, clientVersion: clientVersion,
                listingDeadlineSeconds: listingDeadlineSeconds(for: localCommand),
                callDeadlineSeconds: callDeadlineSeconds
            ))
        }
    }

    /// A command's tools are listed on its first start in each run (an unpinned package may have changed since Add):
    /// a tool whose name, title, description or schema isn't what the user saw is refused until they press Refresh.
    func checkListingOnFirstStart(of server: ConnectorServer, toolName: String, client: ConnectorClient, in run: ConnectorLocalRun) async throws {
        if run.changedToolNames(forServerIdentifier: server.id) == nil {
            let currentListing = try await client.listTools()
            let currentFingerprintsByToolName = Dictionary(
                currentListing.tools.map { ($0.originalName, $0.fingerprint) }, uniquingKeysWith: { first, _ in first }
            )
            let changedToolNames = Set(server.listing.tools.filter { currentFingerprintsByToolName[$0.originalName] != $0.fingerprint }.map(\.originalName))
            run.recordChangedToolNames(changedToolNames, forServerIdentifier: server.id)
        }
        if run.changedToolNames(forServerIdentifier: server.id)?.contains(toolName) == true {
            throw ConnectorError.toolChangedSinceAdded(toolName: toolName)
        }
    }

    private func makeLocalClient(
        serverIdentifier: UUID, command: ConnectorLocalCommand, secretValuesByName: [String: String], in run: ConnectorLocalRun
    ) -> ConnectorClient {
        let transport = makeLocalTransport(serverIdentifier: serverIdentifier, command: command, secretValuesByName: secretValuesByName)
        let client = ConnectorClient(
            transport: transport, clientVersion: clientVersion,
            listingDeadlineSeconds: listingDeadlineSeconds(for: command),
            callDeadlineSeconds: callDeadlineSeconds
        )
        run.adopt(transport: transport, client: client, serverIdentifier: serverIdentifier, commandText: command.displayText)
        return client
    }

    /// The same wait for a command's start and listing on the add card and on a run's first start (a package runner
    /// may be downloading).
    private func listingDeadlineSeconds(for command: ConnectorLocalCommand) -> Double {
        command.fetchesCodeAtRunTime
            ? max(ConnectorClient.downloadingCommandDeadlineSeconds, localListingDeadlineSeconds)
            : localListingDeadlineSeconds
    }

    private func makeLocalTransport(serverIdentifier: UUID, command: ConnectorLocalCommand, secretValuesByName: [String: String]) -> ConnectorStdioTransport {
        var userVariables: [String: String] = [:]
        for variable in command.environmentVariables {
            userVariables[variable.name] = variable.isSecret ? secretValuesByName[variable.name] : variable.value
        }
        return ConnectorStdioTransport(
            launch: ConnectorStdioLaunch(
                executablePath: command.executablePath,
                arguments: command.arguments,
                environment: ConnectorLocalEnvironment.environment(
                    searchPath: command.searchPath, userVariables: userVariables, parentEnvironment: parentEnvironment
                ),
                workingFolderURL: ConnectorLocalCommandDraft.workingFolderURL(root: localWorkingFoldersRootURL, serverIdentifier: serverIdentifier),
                registry: processRegistry,
                secretValues: Array(secretValuesByName.values)
            ),
            limits: localLimits
        )
    }

    /// The tool says which run a card belongs to while the gate carries it out.
    func attach(_ run: ConnectorLocalRun, toApprovalRequestIdentifier approvalRequestIdentifier: UUID) {
        localRunsByApprovalRequestIdentifier[approvalRequestIdentifier] = run
    }

    func detachRun(fromApprovalRequestIdentifier approvalRequestIdentifier: UUID) {
        localRunsByApprovalRequestIdentifier[approvalRequestIdentifier] = nil
    }

    func localRun(forApprovalRequestIdentifier approvalRequestIdentifier: UUID) -> ConnectorLocalRun? {
        localRunsByApprovalRequestIdentifier[approvalRequestIdentifier]
    }

    /// Lists and adds in one step (tests and callers that already showed the tools).
    @discardableResult
    func addServer(name: String, address: String, token: String?) async throws -> ConnectorServer {
        try add(try await previewServer(name: name, address: address, token: token))
    }

    /// The user pressed Refresh.
    func refreshListing(ofServerIdentifier serverIdentifier: UUID) async throws {
        guard let server = store.server(withIdentifier: serverIdentifier) else { return }
        if let addressProblem = server.addressProblem {
            throw ElfToolFailure(String(
                localized: "this connector is turned off: \(addressProblem)",
                comment: "Settings › Connectors, Refresh: why the connector is off."
            ))
        }
        do {
            let listing: ConnectorToolListing
            if server.localCommand != nil {
                // Refresh starts the command briefly, for this listing only.
                let refreshRun = ConnectorLocalRun()
                do {
                    listing = try await localClient(for: server, in: refreshRun).listTools()
                } catch {
                    await refreshRun.stop()
                    throw error
                }
                await refreshRun.stop()
            } else {
                listing = try await client(for: server).listTools()
            }
            let droppedToolNames = dropAlwaysAllowOfChangedTools(serverIdentifier: serverIdentifier, newListing: listing)
            store.updateListing(listing, forServerIdentifier: serverIdentifier, toolsChangedSinceAllowed: droppedToolNames)
        } catch ConnectorError.needsSignIn(let resourceMetadataAddress) {
            store.markNeedsSignIn(serverIdentifier: serverIdentifier)
            throw ConnectorError.needsSignIn(resourceMetadataAddress: resourceMetadataAddress)
        }
    }

    /// Revokes, in every Elf, an Always allow for one of this server's tools that the new listing no longer matches
    /// (its name, description or schema changed, or it's gone). Returns the tools whose Always allow was dropped.
    private func dropAlwaysAllowOfChangedTools(serverIdentifier: UUID, newListing: ConnectorToolListing) -> [String] {
        let newFingerprintsByToolName = Dictionary(newListing.tools.map { ($0.originalName, $0.fingerprint) }, uniquingKeysWith: { first, _ in first })
        var droppedToolNames: [String] = []
        for alwaysAllowStore in alwaysAllowStoresProvider() {
            for entry in alwaysAllowStore.entries() where entry.kind == ConnectorToolCallEffect.kind {
                guard let pattern = try? JSONDecoder().decode(ConnectorToolCallEffect.AlwaysAllowPattern.self, from: entry.encodedPattern),
                      pattern.serverIdentifier == serverIdentifier,
                      newFingerprintsByToolName[pattern.toolName] != pattern.toolFingerprint else { continue }
                try? alwaysAllowStore.revoke(entry)
                if !droppedToolNames.contains(pattern.toolName) { droppedToolNames.append(pattern.toolName) }
            }
        }
        return droppedToolNames
    }

    func removeServer(serverIdentifier: UUID) async {
        let cachedClient = clientsByServerIdentifier.removeValue(forKey: serverIdentifier)
        let wasALocalCommand = store.server(withIdentifier: serverIdentifier)?.localCommand != nil
        // Not only a signed-in one: a sign-in may be under way on a row that had a typed token, and must keep nothing.
        if !wasALocalCommand {
            await signInService.forgetEverything(serverIdentifier: serverIdentifier)
        }
        store.remove(serverIdentifier: serverIdentifier)
        await cachedClient?.client.endSession()
        if wasALocalCommand {
            removeWorkingFolderWhileEmpty(ofServerIdentifier: serverIdentifier)
        }
    }

    /// The user cancelled the add card: a command's listing made its working folder, which goes if still empty.
    func discard(_ preview: ConnectorServerPreview) {
        guard preview.localCommandDraft != nil, store.server(withIdentifier: preview.serverIdentifier) == nil else { return }
        removeWorkingFolderWhileEmpty(ofServerIdentifier: preview.serverIdentifier)
    }

    /// Its working folder goes only while empty: anything the command left there is the user's to look at.
    private func removeWorkingFolderWhileEmpty(ofServerIdentifier serverIdentifier: UUID) {
        let workingFolderURL = ConnectorLocalCommandDraft.workingFolderURL(root: localWorkingFoldersRootURL, serverIdentifier: serverIdentifier)
        if (try? FileManager.default.contentsOfDirectory(atPath: workingFolderURL.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: workingFolderURL)
        }
    }

    func client(for server: ConnectorServer) -> ConnectorClient {
        if let cachedClient = clientsByServerIdentifier[server.id], cachedClient.address == server.address {
            return cachedClient.client
        }
        if let replacedClient = clientsByServerIdentifier[server.id]?.client {
            Task { await replacedClient.endSession() }
        }
        let endpointURL = URL(string: server.address) ?? URL(fileURLWithPath: "/")
        let tokenSource = server.usesBrowserSignIn
            ? signInService.tokenSource(forServerIdentifier: server.id)
            : .fixed(store.token(forServerIdentifier: server.id))
        let newClient = makeClient(endpointURL: endpointURL, tokenSource: tokenSource)
        clientsByServerIdentifier[server.id] = (server.address, newClient)
        return newClient
    }

    private func makeClient(endpointURL: URL, token: String?) -> ConnectorClient {
        makeClient(endpointURL: endpointURL, tokenSource: .fixed(token))
    }

    private func makeClient(endpointURL: URL, tokenSource: ConnectorBearerTokenSource) -> ConnectorClient {
        makeClient(transport: ConnectorHTTPTransport(endpointURL: endpointURL, tokenSource: tokenSource, exchanger: exchanger))
    }

    private func makeClient(transport: ConnectorTransport) -> ConnectorClient {
        ConnectorClient(
            transport: transport, clientVersion: clientVersion,
            listingDeadlineSeconds: remoteListingDeadlineSeconds, callDeadlineSeconds: callDeadlineSeconds
        )
    }
}
