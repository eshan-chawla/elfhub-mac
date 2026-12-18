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

    /// The Keychain account holding this server's token (not a ServiceAccount: it isn't a model provider's key).
    var tokenKeychainAccount: String { Self.tokenKeychainAccount(forServerIdentifier: id) }

    static func tokenKeychainAccount(forServerIdentifier serverIdentifier: UUID) -> String {
        "connector-token-" + serverIdentifier.uuidString
    }

    var hostText: String { URL(string: address)?.host ?? address }
}

@MainActor
final class ConnectorStore: ObservableObject {
    static let maximumServers = 20
    static let maximumNameCharacters = 40

    let fileURL: URL
    private let secretStorage: ServiceAccountSecretStorage
    @Published private(set) var servers: [ConnectorServer] = []

    init(fileURL: URL = ConnectorStore.defaultFileURL, secretStorage: ServiceAccountSecretStorage) {
        self.fileURL = fileURL
        self.secretStorage = secretStorage
        servers = Self.readServers(from: fileURL)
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

    /// Adds a server with the listing the user is about to see. The token goes only to the Keychain.
    @discardableResult
    func add(name: String, address: String, token: String?, listing: ConnectorToolListing) throws -> ConnectorServer {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw ElfToolFailure("give the connector a name.") }
        guard trimmedName.count <= Self.maximumNameCharacters else { throw ElfToolFailure("a connector's name can be at most \(Self.maximumNameCharacters) characters.") }
        guard servers.count < Self.maximumServers else { throw ElfToolFailure("you can add at most \(Self.maximumServers) connectors.") }
        let validatedURL = try ConnectorAddressRule.validatedURL(from: address).get()
        let addedServer = ConnectorServer(
            id: UUID(), name: ElfEffectPayloadText.visibleOnOneLine(trimmedName), address: validatedURL.absoluteString,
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

    /// The user pressed Refresh: the new listing is what Elfs get from now on.
    func updateListing(_ listing: ConnectorToolListing, forServerIdentifier serverIdentifier: UUID) {
        guard let serverIndex = servers.firstIndex(where: { $0.id == serverIdentifier }) else { return }
        servers[serverIndex].listing = listing
        servers[serverIndex].listedAt = Date()
        servers[serverIndex].needsSignIn = false
        save()
    }

    func markNeedsSignIn(serverIdentifier: UUID) {
        guard let serverIndex = servers.firstIndex(where: { $0.id == serverIdentifier }), !servers[serverIndex].needsSignIn else { return }
        servers[serverIndex].needsSignIn = true
        save()
    }

    private func save() {
        let jsonEncoder = JSONEncoder()
        jsonEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        jsonEncoder.dateEncodingStrategy = .iso8601
        guard let encodedServers = try? jsonEncoder.encode(servers) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encodedServers.write(to: fileURL, options: .atomic)
    }

    private static func readServers(from fileURL: URL) -> [ConnectorServer] {
        guard let storedData = try? Data(contentsOf: fileURL) else { return [] }
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .iso8601
        return (try? jsonDecoder.decode([ConnectorServer].self, from: storedData)) ?? []
    }
}

/// The store, the exchanger and a client per server with its own token.
@MainActor
final class ConnectorServices: ObservableObject {
    let store: ConnectorStore
    private let exchanger: ConnectorHTTPExchanging
    private let clientVersion: String
    private let callDeadlineSeconds: Double
    /// One client per server for the app's life (a legacy server's session lives in it); dropped when the server changes.
    private var clientsByServerIdentifier: [UUID: (address: String, client: ConnectorClient)] = [:]

    init(
        store: ConnectorStore,
        exchanger: ConnectorHTTPExchanging,
        clientVersion: String,
        callDeadlineSeconds: Double = ConnectorClient.callDeadlineSeconds
    ) {
        self.store = store
        self.exchanger = exchanger
        self.clientVersion = clientVersion
        self.callDeadlineSeconds = callDeadlineSeconds
    }

    static func makeForThisProcess() -> ConnectorServices {
        let clientVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        if CompanionManager.isRunningUnitTests {
            return ConnectorServices(
                store: ConnectorStore(secretStorage: InMemoryServiceAccountSecretStorage()),
                exchanger: exchangerForThisProcess(),
                clientVersion: clientVersion
            )
        }
        return ConnectorServices(
            store: ConnectorStore(secretStorage: ServiceAccountStore.shared.secretStorage),
            exchanger: exchangerForThisProcess(),
            clientVersion: clientVersion
        )
    }

    nonisolated static func exchangerForThisProcess() -> ConnectorHTTPExchanging {
        CompanionManager.isRunningUnitTests ? ConnectorRefusingExchanger() : ConnectorURLSessionExchanger()
    }

    /// Lists the server's tools, then adds it: a server that can't be listed (a bad address, a 401) isn't added.
    @discardableResult
    func addServer(name: String, address: String, token: String?) async throws -> ConnectorServer {
        let validatedURL = try ConnectorAddressRule.validatedURL(from: address).get()
        let listingClient = makeClient(endpointURL: validatedURL, token: token)
        let listing = try await listingClient.listTools()
        return try store.add(name: name, address: validatedURL.absoluteString, token: token, listing: listing)
    }

    /// The user pressed Refresh.
    func refreshListing(ofServerIdentifier serverIdentifier: UUID) async throws {
        guard let server = store.server(withIdentifier: serverIdentifier) else { return }
        do {
            let listing = try await client(for: server).listTools()
            store.updateListing(listing, forServerIdentifier: serverIdentifier)
        } catch ConnectorError.needsSignIn(let resourceMetadataAddress) {
            store.markNeedsSignIn(serverIdentifier: serverIdentifier)
            throw ConnectorError.needsSignIn(resourceMetadataAddress: resourceMetadataAddress)
        }
    }

    func removeServer(serverIdentifier: UUID) {
        clientsByServerIdentifier[serverIdentifier] = nil
        store.remove(serverIdentifier: serverIdentifier)
    }

    func client(for server: ConnectorServer) -> ConnectorClient {
        if let cachedClient = clientsByServerIdentifier[server.id], cachedClient.address == server.address {
            return cachedClient.client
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
