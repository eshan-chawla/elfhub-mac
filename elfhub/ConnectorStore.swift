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
    /// Tools whose Always allow the last Refresh dropped because they changed ("Changed since you allowed it").
    var toolsChangedSinceAllowed: [String] = []

    init(id: UUID, name: String, address: String, listing: ConnectorToolListing, addedAt: Date, listedAt: Date, needsSignIn: Bool) {
        self.id = id
        self.name = name
        self.address = address
        self.listing = listing
        self.addedAt = addedAt
        self.listedAt = listedAt
        self.needsSignIn = needsSignIn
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
        toolsChangedSinceAllowed = try container.decodeIfPresent([String].self, forKey: .toolsChangedSinceAllowed) ?? []
    }

    /// The Keychain account holding this server's token (not a ServiceAccount: it isn't a model provider's key).
    var tokenKeychainAccount: String { Self.tokenKeychainAccount(forServerIdentifier: id) }

    static func tokenKeychainAccount(forServerIdentifier serverIdentifier: UUID) -> String {
        "connector-token-" + serverIdentifier.uuidString
    }

    var hostText: String { URL(string: address)?.host ?? address }

    /// Why this server is turned off, or nil: every loaded address is checked again with `ConnectorAddressRule`,
    /// so a file edited by hand can't point a connector at plain http or put a key in its address.
    var addressProblem: String? {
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
    private let secretStorage: ServiceAccountSecretStorage
    @Published private(set) var servers: [ConnectorServer] = []
    /// Connectors.json was there but couldn't be read: a copy was kept aside, nothing is saved (so the file is never
    /// written over) and Settings shows this until the user chooses Start over or Read again.
    @Published private(set) var loadProblem: String?

    init(fileURL: URL = ConnectorStore.defaultFileURL, secretStorage: ServiceAccountSecretStorage) {
        self.fileURL = fileURL
        self.secretStorage = secretStorage
        loadServersFromFile()
    }

    /// Reads Connectors.json; one that exists but doesn't decode is copied aside as Connectors.unreadable-<date>.json.
    private func loadServersFromFile() {
        switch Self.readServers(from: fileURL) {
        case let .success(readServers):
            servers = readServers
            loadProblem = nil
        case let .failure(readProblem):
            servers = []
            let asideFileURL = fileURL.deletingLastPathComponent().appendingPathComponent("Connectors.unreadable-\(Self.asideFileDateText()).json")
            try? FileManager.default.copyItem(at: fileURL, to: asideFileURL)
            loadProblem = "Connectors.json couldn't be read (\(readProblem)). A copy was kept as \(asideFileURL.lastPathComponent)."
        }
    }

    /// The user chose to start with no connectors: saving works again (the copy kept aside stays).
    func startOver() {
        loadProblem = nil
        servers = []
        save()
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

    nonisolated static var defaultFileURL: URL {
        if CompanionManager.isRunningUnitTests {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("elfhub-tests-connectors-\(ProcessInfo.processInfo.processIdentifier).json")
        }
        let applicationSupportDirectoryURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return applicationSupportDirectoryURL.appendingPathComponent("elfhub", isDirectory: true).appendingPathComponent("Connectors.json")
    }

    func server(withIdentifier serverIdentifier: UUID) -> ConnectorServer? {
        servers.first { $0.id == serverIdentifier }
    }

    func token(forServerIdentifier serverIdentifier: UUID) -> String? {
        secretStorage.secret(forKeychainAccount: ConnectorServer.tokenKeychainAccount(forServerIdentifier: serverIdentifier))
    }

    /// The name as it will be kept, or why it can't be: checked before the server is ever asked for its tools.
    nonisolated static func validatedName(_ name: String) throws -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw ElfToolFailure("give the connector a name.") }
        guard trimmedName.count <= maximumNameCharacters else { throw ElfToolFailure("a connector's name can be at most \(maximumNameCharacters) characters.") }
        return ElfEffectPayloadText.visibleOnOneLine(trimmedName)
    }

    /// Adds a server with the listing the user saw on the add card. The token goes only to the Keychain.
    @discardableResult
    func add(
        name: String, address: String, token: String?, listing: ConnectorToolListing, serverIdentifier: UUID = UUID()
    ) throws -> ConnectorServer {
        guard loadProblem == nil else {
            throw ElfToolFailure("Connectors.json couldn't be read; choose Start over or Read again in Settings first.")
        }
        let keptName = try Self.validatedName(name)
        guard servers.count < Self.maximumServers else { throw ElfToolFailure("you can add at most \(Self.maximumServers) connectors.") }
        let validatedURL = try ConnectorAddressRule.validatedURL(from: address).get()
        let addedServer = ConnectorServer(
            id: serverIdentifier, name: keptName, address: validatedURL.absoluteString,
            listing: listing, addedAt: Date(), listedAt: Date(), needsSignIn: false
        )
        let trimmedToken = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedToken.isEmpty {
            guard secretStorage.setSecret(trimmedToken, forKeychainAccount: addedServer.tokenKeychainAccount) else {
                throw ElfToolFailure("the token couldn't be saved in the Keychain, so the connector wasn't added.")
            }
        }
        servers.append(addedServer)
        save()
        return addedServer
    }

    /// Removes the server and deletes its token from the Keychain.
    func remove(serverIdentifier: UUID) {
        secretStorage.setSecret(nil, forKeychainAccount: ConnectorServer.tokenKeychainAccount(forServerIdentifier: serverIdentifier))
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
        guard let storedData = try? Data(contentsOf: fileURL) else { return .failure(ElfToolFailure("it couldn't be opened")) }
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .iso8601
        do {
            return .success(try jsonDecoder.decode([ConnectorServer].self, from: storedData))
        } catch {
            return .failure(ElfToolFailure("it isn't a list of connectors elfhub understands"))
        }
    }
}

/// A server listed for the add card but not added yet: what the user reads before pressing Add.
nonisolated struct ConnectorServerPreview: Equatable, Sendable {
    let serverIdentifier: UUID
    let name: String
    let address: String
    let token: String?
    let listing: ConnectorToolListing
}

/// The store, the exchanger and a client per server with its own token.
@MainActor
final class ConnectorServices: ObservableObject {
    let store: ConnectorStore
    private let exchanger: ConnectorHTTPExchanging
    private let clientVersion: String
    private let callDeadlineSeconds: Double
    /// Every Elf's Always allow list, so a tool that changed at a Refresh loses its Always allow everywhere.
    private let alwaysAllowStoresProvider: @MainActor () -> [ElfEffectAlwaysAllowStore]
    /// One client per server for the app's life (a legacy server's session lives in it); dropped when the server changes.
    private var clientsByServerIdentifier: [UUID: (address: String, client: ConnectorClient)] = [:]

    init(
        store: ConnectorStore,
        exchanger: ConnectorHTTPExchanging,
        clientVersion: String,
        callDeadlineSeconds: Double = ConnectorClient.callDeadlineSeconds,
        alwaysAllowStoresProvider: @escaping @MainActor () -> [ElfEffectAlwaysAllowStore] = { [] }
    ) {
        self.store = store
        self.exchanger = exchanger
        self.clientVersion = clientVersion
        self.callDeadlineSeconds = callDeadlineSeconds
        self.alwaysAllowStoresProvider = alwaysAllowStoresProvider
    }

    static func makeForThisProcess(alwaysAllowStoresProvider: @escaping @MainActor () -> [ElfEffectAlwaysAllowStore] = { [] }) -> ConnectorServices {
        let clientVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        if CompanionManager.isRunningUnitTests {
            return ConnectorServices(
                store: ConnectorStore(secretStorage: InMemoryServiceAccountSecretStorage()),
                exchanger: exchangerForThisProcess(),
                clientVersion: clientVersion,
                alwaysAllowStoresProvider: alwaysAllowStoresProvider
            )
        }
        return ConnectorServices(
            store: ConnectorStore(secretStorage: ServiceAccountStore.shared.secretStorage),
            exchanger: exchangerForThisProcess(),
            clientVersion: clientVersion,
            alwaysAllowStoresProvider: alwaysAllowStoresProvider
        )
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

    /// The user pressed Add on the add card: the server is kept with the listing they saw.
    @discardableResult
    func add(_ preview: ConnectorServerPreview) throws -> ConnectorServer {
        try store.add(name: preview.name, address: preview.address, token: preview.token, listing: preview.listing, serverIdentifier: preview.serverIdentifier)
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
            throw ElfToolFailure("this connector is turned off: \(addressProblem)")
        }
        do {
            let listing = try await client(for: server).listTools()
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
        store.remove(serverIdentifier: serverIdentifier)
        await cachedClient?.client.endSession()
    }

    func client(for server: ConnectorServer) -> ConnectorClient {
        if let cachedClient = clientsByServerIdentifier[server.id], cachedClient.address == server.address {
            return cachedClient.client
        }
        if let replacedClient = clientsByServerIdentifier[server.id]?.client {
            Task { await replacedClient.endSession() }
        }
        let endpointURL = URL(string: server.address) ?? URL(fileURLWithPath: "/")
        let newClient = makeClient(endpointURL: endpointURL, token: store.token(forServerIdentifier: server.id))
        clientsByServerIdentifier[server.id] = (server.address, newClient)
        return newClient
    }

    private func makeClient(endpointURL: URL, token: String?) -> ConnectorClient {
        ConnectorClient(
            transport: ConnectorHTTPTransport(endpointURL: endpointURL, bearerToken: token, exchanger: exchanger),
            clientVersion: clientVersion,
            callDeadlineSeconds: callDeadlineSeconds
        )
    }
}
