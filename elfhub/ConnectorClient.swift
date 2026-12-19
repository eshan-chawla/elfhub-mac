//
//  ConnectorClient.swift
//  elfhub
//
//  The connector client: lists a server's tools and calls one, nothing
//  else. It speaks the current stateless revision first (2026-07-28: the
//  version, capabilities and client info in every request's `_meta`) and
//  falls back to the initialize handshake for a server that answers that
//  request with a plain 400, 404 or 405, or names only older versions, as
//  the specification's backward-compatibility section says.
//

import Foundation

actor ConnectorClient {
    static let maximumListingPages = 20
    /// Raw tools read across pages before the listing stops (the catalog keeps at most 50 of them).
    static let maximumRawToolsRead = 500
    static let listingDeadlineSeconds: Double = 30
    static let callDeadlineSeconds: Double = 120
    /// How long the stdio binding's `server/discover` probe waits before taking the server for an older one.
    static let discoverDeadlineSeconds: Double = 15
    /// A package runner (npx, uvx, …) may download its package before it answers anything: its listings, and the
    /// discover probe, wait this long.
    static let downloadingCommandDeadlineSeconds: Double = 120
    /// A command on this Mac (stdio) gets as long as any other local command to start and list its tools, on the add
    /// card and on each run's first start: an interpreter warming up or a busy Mac isn't a server that's gone. A remote
    /// server keeps `listingDeadlineSeconds`.
    static let localCommandListingDeadlineSeconds: Double = 120

    private let transport: ConnectorTransport
    private let clientVersion: String
    /// How long a listing (and the handshake before it) waits for an answer.
    nonisolated let listingDeadlineSeconds: Double
    private let callDeadlineSeconds: Double
    private(set) var protocolEra: ConnectorProtocolEra?

    init(
        transport: ConnectorTransport,
        clientVersion: String,
        listingDeadlineSeconds: Double = ConnectorClient.listingDeadlineSeconds,
        callDeadlineSeconds: Double = ConnectorClient.callDeadlineSeconds
    ) {
        self.transport = transport
        self.clientVersion = clientVersion
        self.listingDeadlineSeconds = listingDeadlineSeconds
        self.callDeadlineSeconds = callDeadlineSeconds
    }

    // MARK: Tools

    func listTools() async throws -> ConnectorToolListing {
        var rawTools: [[String: Any]] = []
        var cursor: String?
        var pagesRead = 0
        var listingWasCutShort = false
        repeat {
            var params: [String: Any] = [:]
            if let cursor { params["cursor"] = cursor }
            let result = try await request(method: "tools/list", params: params, routingHeaders: [], deadlineSeconds: listingDeadlineSeconds)
            pagesRead += 1
            rawTools += result["tools"] as? [[String: Any]] ?? []
            let nextCursor = result["nextCursor"] as? String
            cursor = nextCursor?.isEmpty == false ? nextCursor : nil
            if cursor != nil && (pagesRead >= Self.maximumListingPages || rawTools.count >= Self.maximumRawToolsRead) {
                listingWasCutShort = true
                break
            }
        } while cursor != nil
        return ConnectorToolCatalog.listing(fromRawTools: Array(rawTools.prefix(Self.maximumRawToolsRead)), listingWasCutShort: listingWasCutShort)
    }

    /// Calls the tool with the arguments exactly as the user saw them on the card.
    func callTool(_ tool: ConnectorToolDescription, argumentsJSON: String) async throws -> ConnectorToolCallResult {
        guard let argumentsData = argumentsJSON.data(using: .utf8),
              let arguments = try JSONSerialization.jsonObject(with: argumentsData) as? [String: Any] else {
            throw ConnectorError.notAnMCPAnswer("the arguments aren't a JSON object")
        }
        var routingHeaders = [ConnectorHeaderField(name: "Mcp-Name", value: ConnectorHeaderValue.encoded(tool.originalName))]
        for parameterHeader in ConnectorParameterHeaders.headerFields(for: tool.parameterHeaders, arguments: arguments) {
            routingHeaders.append(ConnectorHeaderField(name: parameterHeader.name, value: parameterHeader.value))
        }
        let result = try await request(
            method: "tools/call",
            params: ["name": tool.originalName, "arguments": arguments],
            routingHeaders: routingHeaders,
            deadlineSeconds: callDeadlineSeconds
        )
        return ConnectorToolCallResult.parsed(fromResult: result)
    }

    /// Ends a legacy server's session (a stateless server has none).
    func endSession() async {
        guard case .legacy = protocolEra else { return }
        await transport.endSession()
        protocolEra = nil
    }

    // MARK: Requests

    private func request(method: String, params: [String: Any], routingHeaders: [ConnectorHeaderField], deadlineSeconds: Double) async throws -> [String: Any] {
        switch protocolEra {
        case .modern:
            return try await modernRequest(method: method, params: params, routingHeaders: routingHeaders, deadlineSeconds: deadlineSeconds)
        case let .legacy(version):
            do {
                return try await legacyRequest(method: method, params: params, version: version, deadlineSeconds: deadlineSeconds)
            } catch ConnectorError.legacySessionExpired {
                // The spec's answer to a lost session: start a new one, once.
                await transport.forgetSession()
                let renegotiatedVersion = try await initializeLegacySession()
                return try await legacyRequest(method: method, params: params, version: renegotiatedVersion, deadlineSeconds: deadlineSeconds)
            }
        case nil where transport.probesEraWithDiscover:
            try await learnProtocolEraWithDiscover()
            return try await request(method: method, params: params, routingHeaders: routingHeaders, deadlineSeconds: deadlineSeconds)
        case nil:
            do {
                let result = try await modernRequest(method: method, params: params, routingHeaders: routingHeaders, deadlineSeconds: deadlineSeconds)
                protocolEra = .modern(version: ConnectorProtocolVersions.modern)
                return result
            } catch let connectorError as ConnectorError where Self.meansALegacyServer(connectorError) {
                let negotiatedVersion = try await initializeLegacySession()
                return try await legacyRequest(method: method, params: params, version: negotiatedVersion, deadlineSeconds: deadlineSeconds)
            }
        }
    }

    /// The stdio binding's version probe: `server/discover` with the current revision's `_meta`, before any other
    /// request. An answer, or a recognized modern error, means the current revision (never a fall back then); a
    /// version error naming only older versions, any other error, a crash or no answer in time means an older
    /// server, which gets the initialize handshake.
    private func learnProtocolEraWithDiscover() async throws {
        do {
            _ = try await modernRequest(
                method: "server/discover", params: [:], routingHeaders: [],
                deadlineSeconds: listingDeadlineSeconds >= Self.downloadingCommandDeadlineSeconds
                    ? listingDeadlineSeconds
                    : min(Self.discoverDeadlineSeconds, listingDeadlineSeconds)
            )
            protocolEra = .modern(version: ConnectorProtocolVersions.modern)
        } catch let connectorError as ConnectorError {
            switch connectorError {
            case let .unsupportedProtocolVersion(serverVersions) where !serverVersions.contains(where: { ConnectorProtocolVersions.legacyNewestFirst.contains($0) }):
                throw connectorError
            case let .serverError(code, _) where ConnectorError.isRecognizedModernError(code: code):
                throw connectorError
            case .localServerStopped, .localServerCouldNotStart, .answerTooLarge, .localServerExited, .stoppedBeforeSending:
                // A command that exited while answering the probe isn't started a second time for the handshake.
                throw connectorError
            default:
                _ = try await initializeLegacySession()
            }
        }
    }

    /// A plain 400, 404 or 405 (not a modern JSON-RPC error), or a version error that names only versions older than the current one.
    private static func meansALegacyServer(_ connectorError: ConnectorError) -> Bool {
        switch connectorError {
        case let .httpStatus(code, _):
            return [400, 404, 405].contains(code)
        case let .unsupportedProtocolVersion(serverVersions):
            return serverVersions.contains { ConnectorProtocolVersions.legacyNewestFirst.contains($0) }
        default:
            return false
        }
    }

    private func modernRequest(method: String, params: [String: Any], routingHeaders: [ConnectorHeaderField], deadlineSeconds: Double) async throws -> [String: Any] {
        var modernParams = params
        var meta = params["_meta"] as? [String: Any] ?? [:]
        meta["io.modelcontextprotocol/protocolVersion"] = ConnectorProtocolVersions.modern
        // No capabilities: elfhub never answers sampling, roots or elicitation.
        meta["io.modelcontextprotocol/clientCapabilities"] = [String: Any]()
        meta["io.modelcontextprotocol/clientInfo"] = ["name": "elfhub", "version": clientVersion]
        modernParams["_meta"] = meta
        let headers = [ConnectorHeaderField(name: "Mcp-Method", value: method)] + routingHeaders
        let answer = try await transport.send(ConnectorOutgoingMessage(
            method: method, paramsJSON: try JSONSerialization.data(withJSONObject: modernParams, options: [.sortedKeys]),
            isNotification: false, protocolVersionHeader: ConnectorProtocolVersions.modern,
            routingHeaders: headers, deadlineSeconds: deadlineSeconds
        ))
        return try Self.resultObject(from: answer)
    }

    private func legacyRequest(method: String, params: [String: Any], version: String, deadlineSeconds: Double) async throws -> [String: Any] {
        let answer = try await transport.send(ConnectorOutgoingMessage(
            method: method, paramsJSON: try JSONSerialization.data(withJSONObject: params, options: [.sortedKeys]),
            isNotification: false, protocolVersionHeader: version, routingHeaders: [], deadlineSeconds: deadlineSeconds
        ))
        return try Self.resultObject(from: answer)
    }

    /// initialize, then notifications/initialized; returns the version both sides speak.
    private func initializeLegacySession() async throws -> String {
        let initializeParams: [String: Any] = [
            "protocolVersion": ConnectorProtocolVersions.legacyNewestFirst[0],
            "capabilities": [String: Any](),
            "clientInfo": ["name": "elfhub", "version": clientVersion],
        ]
        let answer = try await transport.send(ConnectorOutgoingMessage(
            method: "initialize", paramsJSON: try JSONSerialization.data(withJSONObject: initializeParams, options: [.sortedKeys]),
            isNotification: false, protocolVersionHeader: nil, routingHeaders: [], deadlineSeconds: listingDeadlineSeconds
        ))
        let result = try Self.resultObject(from: answer)
        guard let serverVersion = result["protocolVersion"] as? String,
              ConnectorProtocolVersions.legacyNewestFirst.contains(serverVersion) else {
            let serverVersion = result["protocolVersion"] as? String
            throw ConnectorError.unsupportedProtocolVersion(serverVersions: serverVersion.map { [$0] } ?? [])
        }
        _ = try await transport.send(ConnectorOutgoingMessage(
            method: "notifications/initialized", paramsJSON: Data("{}".utf8),
            isNotification: true, protocolVersionHeader: serverVersion, routingHeaders: [], deadlineSeconds: listingDeadlineSeconds
        ))
        protocolEra = .legacy(version: serverVersion)
        return serverVersion
    }

    private static func resultObject(from answer: ConnectorIncomingAnswer) throws -> [String: Any] {
        switch answer {
        case .accepted:
            throw ConnectorError.notAnMCPAnswer("no result")
        case let .error(code, message, dataJSON):
            if code == -32022 {
                let errorData = dataJSON.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                throw ConnectorError.unsupportedProtocolVersion(serverVersions: errorData?["supported"] as? [String] ?? [])
            }
            throw ConnectorError.serverError(code: code, message: message)
        case let .result(resultJSON):
            guard let result = try? JSONSerialization.jsonObject(with: resultJSON) as? [String: Any] else {
                throw ConnectorError.notAnMCPAnswer("the result isn't an object")
            }
            // A server asking for more input partway (elicitation, sampling) gets nothing: elfhub declared none of those.
            if let resultType = result["resultType"] as? String, resultType != "complete" {
                throw ConnectorError.serverAskedForInput
            }
            return result
        }
    }
}
