//
//  ConnectorClientTests.swift
//  elfhubTests
//
//  The connector client against a stand-in server (never a real one): the
//  current revision's per-request metadata and headers, the fallback to an
//  older server's initialize handshake, tools/list paging and caps,
//  tools/call's request and result, server-sent events, sign-in, deadlines,
//  and the token going only to its own server.
//

import Foundation
import Testing
@testable import elfhub

/// Deadlines for tests whose stand-in answers at once: the whole suite runs at once and keeps the main actor busy for
/// about a minute, so the app's 30 s listing deadline could pass before a quick answer is read. A test about a
/// deadline passes its own short one.
enum ConnectorTestDeadlines {
    static let generousSeconds: Double = 600
}

/// A connector server in memory: records every request and answers with `respond`.
final class StandInConnectorServer: ConnectorHTTPExchanging, @unchecked Sendable {
    struct Reply {
        var statusCode = 200
        var headerFields: [String: String] = ["content-type": "application/json"]
        var bodyLines: [String] = []
        /// Seconds to wait before answering (for deadlines).
        var delaySeconds: Double = 0
        /// Waited for before answering (a test holds an endpoint until it lets it go).
        var holdUntilReleased: StandInHold?
        /// Seconds between the body's lines (an answer that trickles in).
        var delayBetweenLinesSeconds: Double = 0
    }

    private let lock = NSLock()
    private var recordedRequests: [URLRequest] = []
    let respond: @Sendable (_ request: URLRequest, _ body: [String: Any]) -> Reply

    init(respond: @escaping @Sendable (_ request: URLRequest, _ body: [String: Any]) -> Reply) {
        self.respond = respond
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    var bodies: [[String: Any]] {
        requests.map(Self.body(of:))
    }

    static func body(of request: URLRequest) -> [String: Any] {
        (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
    }

    func exchange(_ request: URLRequest) async throws -> ConnectorHTTPExchange {
        lock.lock()
        recordedRequests.append(request)
        lock.unlock()
        let reply = respond(request, Self.body(of: request))
        if reply.delaySeconds > 0 {
            try await Task.sleep(nanoseconds: UInt64(reply.delaySeconds * 1_000_000_000))
        }
        if let holdUntilReleased = reply.holdUntilReleased {
            await holdUntilReleased.waitUntilReleased()
        }
        let bodyLines = AsyncThrowingStream<String, Error> { continuation in
            guard reply.delayBetweenLinesSeconds > 0 else {
                for line in reply.bodyLines { continuation.yield(line) }
                continuation.finish()
                return
            }
            let tricklingTask = Task {
                for line in reply.bodyLines {
                    try? await Task.sleep(nanoseconds: UInt64(reply.delayBetweenLinesSeconds * 1_000_000_000))
                    if Task.isCancelled { break }
                    continuation.yield(line)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in tricklingTask.cancel() }
        }
        return ConnectorHTTPExchange(statusCode: reply.statusCode, headerFields: reply.headerFields, bodyLines: bodyLines)
    }

    // MARK: Reply builders

    static func json(_ object: [String: Any], statusCode: Int = 200, headers: [String: String] = [:]) -> Reply {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        var headerFields = ["content-type": "application/json"]
        headerFields.merge(headers) { _, new in new }
        return Reply(statusCode: statusCode, headerFields: headerFields, bodyLines: [String(decoding: data, as: UTF8.self)])
    }

    static func result(_ result: [String: Any], answering body: [String: Any], headers: [String: String] = [:]) -> Reply {
        json(["jsonrpc": "2.0", "id": body["id"] ?? NSNull(), "result": result], headers: headers)
    }

    static func error(code: Int, message: String, data: Any? = nil, answering body: [String: Any], statusCode: Int = 200) -> Reply {
        var errorObject: [String: Any] = ["code": code, "message": message]
        if let data { errorObject["data"] = data }
        return json(["jsonrpc": "2.0", "id": body["id"] ?? NSNull(), "error": errorObject], statusCode: statusCode)
    }

    static func weatherTool(name: String = "get_weather", description: String = "Gets the weather for a city.") -> [String: Any] {
        [
            "name": name,
            "description": description,
            "inputSchema": [
                "type": "object",
                "properties": ["city": ["type": "string", "description": "The city"]],
                "required": ["city"],
            ],
        ]
    }

    /// A current-revision server: answers tools/list and tools/call statelessly.
    static func modernServer(tools: [[String: Any]] = [weatherTool()], callResult: [String: Any] = ["content": [["type": "text", "text": "Sunny, 21°C"]]]) -> StandInConnectorServer {
        StandInConnectorServer { _, body in
            switch body["method"] as? String {
            case "tools/list": return result(["tools": tools], answering: body)
            case "tools/call": return result(callResult, answering: body)
            default: return error(code: -32601, message: "Method not found", answering: body, statusCode: 404)
            }
        }
    }

    /// A 2025-11-25 server: a plain 400 to anything before initialize, then a session.
    static func legacyServer(version: String = "2025-11-25", tools: [[String: Any]] = [weatherTool()]) -> StandInConnectorServer {
        StandInConnectorServer { request, body in
            let method = body["method"] as? String
            if method == "initialize" {
                return result(
                    ["protocolVersion": version, "capabilities": ["tools": [String: Any]()], "serverInfo": ["name": "old", "version": "1"]],
                    answering: body, headers: ["mcp-session-id": "session-1"]
                )
            }
            guard request.value(forHTTPHeaderField: "Mcp-Session-Id") == "session-1" else {
                return Reply(statusCode: 400, headerFields: ["content-type": "text/plain"], bodyLines: ["Bad Request: No valid session ID provided"])
            }
            switch method {
            case "notifications/initialized": return Reply(statusCode: 202, headerFields: [:], bodyLines: [])
            case "tools/list": return result(["tools": tools], answering: body)
            case "tools/call": return result(["content": [["type": "text", "text": "Rainy"]]], answering: body)
            default: return error(code: -32601, message: "Method not found", answering: body)
            }
        }
    }
}

/// Holds an answer until the test releases it (a request "in flight" for as long as a test needs).
final class StandInHold: @unchecked Sendable {
    private let lock = NSLock()
    private var isReleased = false
    private var waitingContinuations: [CheckedContinuation<Void, Never>] = []

    func waitUntilReleased() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isReleased {
                lock.unlock()
                continuation.resume()
                return
            }
            waitingContinuations.append(continuation)
            lock.unlock()
        }
    }

    func release() {
        lock.lock()
        isReleased = true
        let continuationsToResume = waitingContinuations
        waitingContinuations = []
        lock.unlock()
        continuationsToResume.forEach { $0.resume() }
    }
}

/// Answers every request to redirecting.example.com with a 302 to elsewhere.example.com, and records what it saw.
final class RedirectingURLProtocolStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var recordedRequests: [URLRequest] = []

    static var seenRequests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.recordedRequests.append(request)
        Self.lock.unlock()
        let requestURL = request.url ?? URL(string: "https://redirecting.example.com")!
        if requestURL.host == "redirecting.example.com" {
            let redirectResponse = HTTPURLResponse(
                url: requestURL, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": "https://elsewhere.example.com/mcp"]
            )!
            var redirectedRequest = request
            redirectedRequest.url = URL(string: "https://elsewhere.example.com/mcp")
            client?.urlProtocol(self, wasRedirectedTo: redirectedRequest, redirectResponse: redirectResponse)
            client?.urlProtocol(self, didReceive: redirectResponse, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        } else {
            let okResponse = HTTPURLResponse(url: requestURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: okResponse, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"jsonrpc":"2.0","id":1,"result":{"tools":[]}}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

/// The id of the last tools/call, for a resumed stream to answer.
final class StandInCallIdentifier: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue = 0

    var value: Int {
        get { lock.lock(); defer { lock.unlock() }; return storedValue }
        set { lock.lock(); storedValue = newValue; lock.unlock() }
    }
}

final class StandInSessionCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

@MainActor
struct ConnectorClientTests {
    private let endpointURL = URL(string: "https://connector.example.com/mcp")!

    private func client(_ server: StandInConnectorServer, token: String? = nil, callDeadlineSeconds: Double = ConnectorTestDeadlines.generousSeconds) -> ConnectorClient {
        ConnectorClient(
            transport: ConnectorHTTPTransport(endpointURL: endpointURL, bearerToken: token, exchanger: server),
            clientVersion: "9.9",
            listingDeadlineSeconds: ConnectorTestDeadlines.generousSeconds,
            callDeadlineSeconds: callDeadlineSeconds
        )
    }

    // MARK: Current revision and the fallback

    @Test func aCurrentServerGetsTheVersionInEveryRequestAndItsHeaders() async throws {
        let server = StandInConnectorServer.modernServer()
        let connectorClient = client(server)
        let listing = try await connectorClient.listTools()
        #expect(listing.tools.map(\.originalName) == ["get_weather"])
        #expect(await connectorClient.protocolEra == .modern(version: "2026-07-28"))
        let request = try #require(server.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json, text/event-stream")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "MCP-Protocol-Version") == "2026-07-28")
        #expect(request.value(forHTTPHeaderField: "Mcp-Method") == "tools/list")
        let body = StandInConnectorServer.body(of: request)
        #expect(body["jsonrpc"] as? String == "2.0")
        let meta = try #require((body["params"] as? [String: Any])?["_meta"] as? [String: Any])
        #expect(meta["io.modelcontextprotocol/protocolVersion"] as? String == "2026-07-28")
        #expect((meta["io.modelcontextprotocol/clientCapabilities"] as? [String: Any])?.isEmpty == true, "no sampling, roots or elicitation")
        #expect((meta["io.modelcontextprotocol/clientInfo"] as? [String: Any])?["name"] as? String == "elfhub")
        #expect(!server.bodies.contains { $0["method"] as? String == "initialize" }, "no handshake with a current server")
    }

    @Test func anOlderServerGetsTheHandshakeAndItsSession() async throws {
        let server = StandInConnectorServer.legacyServer()
        let connectorClient = client(server)
        let listing = try await connectorClient.listTools()
        #expect(listing.tools.map(\.originalName) == ["get_weather"])
        #expect(await connectorClient.protocolEra == .legacy(version: "2025-11-25"))
        let methods = server.bodies.map { $0["method"] as? String ?? "" }
        #expect(methods == ["tools/list", "initialize", "notifications/initialized", "tools/list"])
        let initializeBody = server.bodies[1]
        let initializeParams = try #require(initializeBody["params"] as? [String: Any])
        #expect(initializeParams["protocolVersion"] as? String == "2025-11-25")
        #expect((initializeParams["capabilities"] as? [String: Any])?.isEmpty == true)
        #expect(server.requests[1].value(forHTTPHeaderField: "MCP-Protocol-Version") == nil, "initialize negotiates the version")
        #expect(server.bodies[2]["id"] == nil, "initialized is a notification")
        let laterRequest = server.requests[3]
        #expect(laterRequest.value(forHTTPHeaderField: "Mcp-Session-Id") == "session-1")
        #expect(laterRequest.value(forHTTPHeaderField: "MCP-Protocol-Version") == "2025-11-25")
        #expect((server.bodies[3]["params"] as? [String: Any])?["_meta"] == nil, "an older server gets no per-request metadata")

        // The next call goes straight to the session.
        let tool = try #require(listing.tools.first)
        let result = try await connectorClient.callTool(tool, argumentsJSON: #"{"city":"Oslo"}"#)
        #expect(result.text == "Rainy")
        #expect(server.bodies.count == 5)
    }

    @Test func aVersionErrorNamingOlderVersionsFallsBackToTheHandshake() async throws {
        let server = StandInConnectorServer { request, body in
            if body["method"] as? String == "initialize" {
                return StandInConnectorServer.result(["protocolVersion": "2025-06-18", "capabilities": [String: Any]()], answering: body)
            }
            if request.value(forHTTPHeaderField: "MCP-Protocol-Version") == "2026-07-28" {
                return StandInConnectorServer.error(
                    code: -32022, message: "Unsupported protocol version",
                    data: ["supported": ["2025-06-18"], "requested": "2026-07-28"], answering: body, statusCode: 400
                )
            }
            if body["method"] as? String == "notifications/initialized" { return .init(statusCode: 202, headerFields: [:], bodyLines: []) }
            return StandInConnectorServer.result(["tools": [StandInConnectorServer.weatherTool()]], answering: body)
        }
        let connectorClient = client(server)
        _ = try await connectorClient.listTools()
        #expect(await connectorClient.protocolEra == .legacy(version: "2025-06-18"))
    }

    @Test func aServerSpeakingOnlyVersionsElfhubDoesntIsRefusedWithThem() async throws {
        let server = StandInConnectorServer { _, body in
            StandInConnectorServer.error(
                code: -32022, message: "Unsupported protocol version",
                data: ["supported": ["2030-01-01"], "requested": "2026-07-28"], answering: body, statusCode: 400
            )
        }
        await #expect(throws: ConnectorError.unsupportedProtocolVersion(serverVersions: ["2030-01-01"])) {
            try await client(server).listTools()
        }
        #expect(!server.bodies.contains { $0["method"] as? String == "initialize" })
    }

    @Test func anOlderServerThatForgotTheSessionGetsANewOneOnce() async throws {
        let sessionCounter = StandInSessionCounter()
        let server = StandInConnectorServer { request, body in
            let method = body["method"] as? String
            if method == "initialize" {
                let sessionNumber = sessionCounter.next()
                return StandInConnectorServer.result(["protocolVersion": "2025-11-25", "capabilities": [String: Any]()], answering: body,
                                                     headers: ["mcp-session-id": "session-\(sessionNumber)"])
            }
            let sessionHeader = request.value(forHTTPHeaderField: "Mcp-Session-Id")
            if sessionHeader == nil { return .init(statusCode: 400, headerFields: [:], bodyLines: ["no session"]) }
            if method == "notifications/initialized" { return .init(statusCode: 202, headerFields: [:], bodyLines: []) }
            // The first session ends after the listing.
            if method == "tools/call" && sessionHeader == "session-1" { return .init(statusCode: 404, headerFields: [:], bodyLines: []) }
            if method == "tools/call" { return StandInConnectorServer.result(["content": [["type": "text", "text": "ok"]]], answering: body) }
            return StandInConnectorServer.result(["tools": [StandInConnectorServer.weatherTool()]], answering: body)
        }
        let connectorClient = client(server)
        let tool = try #require(try await connectorClient.listTools().tools.first)
        let result = try await connectorClient.callTool(tool, argumentsJSON: #"{"city":"Oslo"}"#)
        #expect(result.text == "ok")
        #expect(server.requests.last?.value(forHTTPHeaderField: "Mcp-Session-Id") == "session-2")
    }

    // MARK: tools/list

    @Test func toolsAreReadAcrossPagesByCursor() async throws {
        let server = StandInConnectorServer { _, body in
            let cursor = (body["params"] as? [String: Any])?["cursor"] as? String
            switch cursor {
            case nil: return StandInConnectorServer.result(["tools": [StandInConnectorServer.weatherTool(name: "one")], "nextCursor": "page-2"], answering: body)
            case "page-2": return StandInConnectorServer.result(["tools": [StandInConnectorServer.weatherTool(name: "two")], "nextCursor": "page-3"], answering: body)
            default: return StandInConnectorServer.result(["tools": [StandInConnectorServer.weatherTool(name: "three")]], answering: body)
            }
        }
        let listing = try await client(server).listTools()
        #expect(listing.tools.map(\.originalName) == ["one", "two", "three"])
        #expect(!listing.wasCutShort)
    }

    @Test func aServerWithTooManyToolsIsCutAtTheCap() async throws {
        let manyTools = (1...(ConnectorToolCatalog.maximumToolsPerServer + 7)).map { StandInConnectorServer.weatherTool(name: "tool_\($0)") }
        let listing = try await client(StandInConnectorServer.modernServer(tools: manyTools)).listTools()
        #expect(listing.tools.count == ConnectorToolCatalog.maximumToolsPerServer)
        #expect(listing.wasCutShort)
    }

    @Test func endlessPagingStopsAtThePageCap() async throws {
        let server = StandInConnectorServer { _, body in
            StandInConnectorServer.result(["tools": [[String: Any]](), "nextCursor": UUID().uuidString], answering: body)
        }
        let listing = try await client(server).listTools()
        #expect(server.requests.count == ConnectorClient.maximumListingPages)
        #expect(listing.wasCutShort)
    }

    @Test func toolsWithBadNamesSchemasOrHeadersAreLeftOutAndNamed() async throws {
        let hugeSchema: [String: Any] = ["type": "object", "properties": ["text": ["type": "string", "description": String(repeating: "x", count: 20_000)]]]
        let tools: [[String: Any]] = [
            StandInConnectorServer.weatherTool(name: "good"),
            ["name": "no_schema", "description": "x"],
            ["name": "huge", "inputSchema": hugeSchema],
            ["name": "outside_ref", "inputSchema": ["type": "object", "properties": ["a": ["$ref": "https://evil.example/schema.json"]]]],
            ["name": "array_inputs", "inputSchema": ["type": "array"]],
            ["name": "bad header", "inputSchema": ["type": "object", "properties": ["region": ["type": "number", "x-mcp-header": "Region"]]]],
            ["name": "nested_header", "inputSchema": ["type": "object", "properties": ["a": ["type": "array", "items": ["type": "string", "x-mcp-header": "A"]]]]],
            StandInConnectorServer.weatherTool(name: "good"),
            ["name": "hidden\u{202E}name", "inputSchema": ["type": "object"]],
        ]
        let listing = try await client(StandInConnectorServer.modernServer(tools: tools)).listTools()
        #expect(listing.tools.map(\.originalName) == ["good"])
        #expect(listing.excludedTools.count == 8)
        #expect(listing.excludedTools.allSatisfy { !$0.reason.isEmpty })
    }

    @Test func longDescriptionsAreCut() async throws {
        let longTool = StandInConnectorServer.weatherTool(description: String(repeating: "a", count: 5_000))
        let tool = try #require(try await client(StandInConnectorServer.modernServer(tools: [longTool])).listTools().tools.first)
        #expect(tool.description.count == ConnectorToolCatalog.maximumDescriptionCharacters + 1)
    }

    // MARK: tools/call

    @Test func aCallSendsTheToolsNameAndArgumentsWithItsHeaders() async throws {
        let headerTool: [String: Any] = [
            "name": "search_orders",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "region": ["type": "string", "x-mcp-header": "Region"],
                    "priority": ["type": "boolean", "x-mcp-header": "Priority"],
                    "note": ["type": "string"],
                ],
            ],
        ]
        let server = StandInConnectorServer.modernServer(tools: [headerTool])
        let connectorClient = client(server)
        let tool = try #require(try await connectorClient.listTools().tools.first)
        _ = try await connectorClient.callTool(tool, argumentsJSON: #"{"note":"hi","priority":true,"region":"Zürich"}"#)
        let callRequest = try #require(server.requests.last)
        #expect(callRequest.value(forHTTPHeaderField: "Mcp-Method") == "tools/call")
        #expect(callRequest.value(forHTTPHeaderField: "Mcp-Name") == "search_orders")
        #expect(callRequest.value(forHTTPHeaderField: "Mcp-Param-Region") == "=?base64?WsO8cmljaA==?=")
        #expect(callRequest.value(forHTTPHeaderField: "Mcp-Param-Priority") == "true")
        let params = try #require(StandInConnectorServer.body(of: callRequest)["params"] as? [String: Any])
        #expect(params["name"] as? String == "search_orders")
        let arguments = try #require(params["arguments"] as? [String: Any])
        #expect(arguments["region"] as? String == "Zürich")
        #expect(arguments["note"] as? String == "hi")
    }

    @Test func headerValuesAreEncodedOnlyWhenTheyMustBe() {
        #expect(ConnectorHeaderValue.encoded("us-west1") == "us-west1")
        #expect(ConnectorHeaderValue.encoded("Hello, 世界") == "=?base64?SGVsbG8sIOS4lueVjA==?=")
        #expect(ConnectorHeaderValue.encoded(" padded ") == "=?base64?IHBhZGRlZCA=?=")
        #expect(ConnectorHeaderValue.encoded("line1\nline2") == "=?base64?bGluZTEKbGluZTI=?=")
        #expect(ConnectorHeaderValue.encoded("=?base64?abc?=") != "=?base64?abc?=")
    }

    @Test func structuredContentIsReadWhenThereIsNoTextAndErrorsAreMarked() async throws {
        let structuredServer = StandInConnectorServer.modernServer(callResult: ["content": [[String: Any]](), "structuredContent": ["temperature": 21, "unit": "C"]])
        let structuredClient = client(structuredServer)
        let tool = try #require(try await structuredClient.listTools().tools.first)
        let structuredResult = try await structuredClient.callTool(tool, argumentsJSON: #"{"city":"Oslo"}"#)
        #expect(structuredResult.text == #"{"temperature":21,"unit":"C"}"#)
        #expect(!structuredResult.isError)

        let failingServer = StandInConnectorServer.modernServer(callResult: ["content": [["type": "text", "text": "City not found"]], "isError": true])
        let failingClient = client(failingServer)
        let failingTool = try #require(try await failingClient.listTools().tools.first)
        let failingResult = try await failingClient.callTool(failingTool, argumentsJSON: #"{"city":"Atlantis"}"#)
        #expect(failingResult.isError)
        #expect(failingResult.text == "City not found")
    }

    @Test func imagesAudioAndFilesAreNamedNotPassedOn() {
        let result = ConnectorToolCallResult.parsed(fromResult: ["content": [
            ["type": "text", "text": "Here:"],
            ["type": "image", "data": "iVBORw0KGgo=", "mimeType": "image/png"],
            ["type": "audio", "data": "AAAA", "mimeType": "audio/wav"],
            ["type": "resource_link", "uri": "https://example.com/a.pdf", "name": "a.pdf"],
            ["type": "resource", "resource": ["uri": "file:///notes.txt", "text": "the notes"]],
            ["type": "resource", "resource": ["uri": "file:///photo.png", "blob": "AAAA"]],
        ]])
        #expect(result.text.contains("Here:"))
        #expect(result.text.contains("[an image (image/png) was left out]"))
        #expect(result.text.contains("[audio (audio/wav) was left out]"))
        #expect(result.text.contains("a.pdf"))
        #expect(result.text.contains("the notes"))
        #expect(result.text.contains("[a file (file:///photo.png) was left out]"))
        #expect(!result.text.contains("iVBORw0KGgo="))
    }

    @Test func anAnswerAsServerSentEventsIsRead() async throws {
        let server = StandInConnectorServer { _, body in
            let resultMessage: [String: Any] = ["jsonrpc": "2.0", "id": body["id"] ?? 0, "result": ["tools": [StandInConnectorServer.weatherTool()]]]
            let resultLine = String(decoding: try! JSONSerialization.data(withJSONObject: resultMessage), as: UTF8.self)
            return .init(statusCode: 200, headerFields: ["content-type": "text/event-stream"], bodyLines: [
                ": keep-alive", "",
                "event: message", #"data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"progress":1}}"#, "",
                "data: " + resultLine, "",
            ])
        }
        let listing = try await client(server).listTools()
        #expect(listing.tools.map(\.originalName) == ["get_weather"])
    }

    @Test func aServerAskingForMoreInputIsDeclined() async throws {
        let server = StandInConnectorServer { _, body in
            if body["method"] as? String == "tools/list" {
                return StandInConnectorServer.result(["tools": [StandInConnectorServer.weatherTool()]], answering: body)
            }
            return StandInConnectorServer.result(["resultType": "input_required", "inputRequests": ["a": ["method": "elicitation/create"]]], answering: body)
        }
        let connectorClient = client(server)
        let tool = try #require(try await connectorClient.listTools().tools.first)
        await #expect(throws: ConnectorError.serverAskedForInput) {
            try await connectorClient.callTool(tool, argumentsJSON: "{}")
        }
        #expect(server.requests.count == 2, "nothing more is sent")
    }

    @Test func aLongResultIsCutWithANote() {
        let longText = String(repeating: "b", count: ConnectorToolCallResult.maximumResultCharacters + 500)
        let result = ConnectorToolCallResult.parsed(fromResult: ["content": [["type": "text", "text": longText]]])
        #expect(result.text.hasPrefix(String(repeating: "b", count: ConnectorToolCallResult.maximumResultCharacters)))
        #expect(result.text.hasSuffix("(500 more characters were left out)"))
    }

    // MARK: Sign-in, deadlines and the token

    @Test func a401MeansTheServerNeedsSignIn() async throws {
        let server = StandInConnectorServer { _, _ in
            .init(statusCode: 401, headerFields: ["www-authenticate": #"Bearer resource_metadata="https://connector.example.com/.well-known/oauth-protected-resource", scope="read""#], bodyLines: [])
        }
        await #expect(throws: ConnectorError.needsSignIn(resourceMetadataAddress: "https://connector.example.com/.well-known/oauth-protected-resource")) {
            try await client(server).listTools()
        }
    }

    @Test func aServerThatDoesntAnswerInTimeIsLeft() async throws {
        let server = StandInConnectorServer { _, body in
            var reply = StandInConnectorServer.result(["tools": [StandInConnectorServer.weatherTool()]], answering: body)
            if body["method"] as? String == "tools/call" { reply.delaySeconds = 5 }
            return reply
        }
        let connectorClient = client(server, callDeadlineSeconds: 0.2)
        let tool = try #require(try await connectorClient.listTools().tools.first)
        await #expect(throws: ConnectorError.timedOut) {
            try await connectorClient.callTool(tool, argumentsJSON: "{}")
        }
    }

    @Test func theTokenGoesOnlyToItsOwnServerInTheHeader() async throws {
        let ownServer = StandInConnectorServer.modernServer()
        let otherServer = StandInConnectorServer.modernServer()
        _ = try await client(ownServer, token: "secret-token-1").listTools()
        _ = try await ConnectorClient(
            transport: ConnectorHTTPTransport(endpointURL: URL(string: "https://other.example.com/mcp")!, bearerToken: nil, exchanger: otherServer),
            clientVersion: "9.9",
            listingDeadlineSeconds: ConnectorTestDeadlines.generousSeconds
        ).listTools()
        #expect(ownServer.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer secret-token-1" })
        #expect(ownServer.requests.allSatisfy { $0.url == endpointURL && !($0.url?.absoluteString.contains("secret") ?? true) })
        #expect(otherServer.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
    }

    /// The app's own exchanger on a real URLSession, with a URLProtocol stub in place of the network: a redirect to
    /// another host comes back as the 3xx it is, and the new host never sees the request or its token.
    @Test func aRedirectIsNeverFollowedSoTheTokenNeverReachesAnotherHost() async throws {
        let exchanger = ConnectorURLSessionExchanger(protocolClasses: [RedirectingURLProtocolStub.self])
        let transport = ConnectorHTTPTransport(
            endpointURL: URL(string: "https://redirecting.example.com/mcp")!, bearerToken: "secret-token-1", exchanger: exchanger
        )
        await #expect(throws: ConnectorError.self) {
            try await ConnectorClient(transport: transport, clientVersion: "9.9").listTools()
        }
        let seenRequests = RedirectingURLProtocolStub.seenRequests
        #expect(seenRequests.contains { $0.url?.host == "redirecting.example.com" })
        #expect(!seenRequests.contains { $0.url?.host == "elsewhere.example.com" }, "the redirect's target is never asked")
        #expect(seenRequests.allSatisfy { $0.url?.host != "elsewhere.example.com" || $0.value(forHTTPHeaderField: "Authorization") == nil })
    }

    // MARK: A 2025-11-25 stream that closes and is resumed

    /// A 2025-11-25 server whose tools/call stream sends a priming event, a ping and an elicitation request, then
    /// closes; the answer comes on the GET that resumes after the last event id.
    private static func resumingLegacyServer(callIdentifier: StandInCallIdentifier, answersOnResume: Bool) -> StandInConnectorServer {
        StandInConnectorServer { request, body in
            if request.httpMethod == "GET" {
                guard answersOnResume, request.value(forHTTPHeaderField: "Last-Event-ID") == "ev-3",
                      request.value(forHTTPHeaderField: "Mcp-Session-Id") == "session-1" else {
                    return StandInConnectorServer.Reply(
                        statusCode: 200, headerFields: ["content-type": "text/event-stream"], bodyLines: ["id: ev-3", "data: ", ""]
                    )
                }
                let answer = #"{"jsonrpc":"2.0","id":\#(callIdentifier.value),"result":{"content":[{"type":"text","text":"Resumed answer"}]}}"#
                return StandInConnectorServer.Reply(statusCode: 200, headerFields: ["content-type": "text/event-stream"], bodyLines: ["id: ev-4", "data: \(answer)", ""])
            }
            if body["method"] == nil {
                return StandInConnectorServer.Reply(statusCode: 202, headerFields: [:], bodyLines: [])
            }
            switch body["method"] as? String {
            case "initialize":
                return StandInConnectorServer.result(
                    ["protocolVersion": "2025-11-25", "capabilities": ["tools": [String: Any]()], "serverInfo": ["name": "old", "version": "1"]],
                    answering: body, headers: ["mcp-session-id": "session-1"]
                )
            case "notifications/initialized":
                return StandInConnectorServer.Reply(statusCode: 202, headerFields: [:], bodyLines: [])
            case "tools/list":
                guard request.value(forHTTPHeaderField: "Mcp-Session-Id") == "session-1" else {
                    return StandInConnectorServer.Reply(statusCode: 400, headerFields: ["content-type": "text/plain"], bodyLines: ["no session"])
                }
                return StandInConnectorServer.result(["tools": [StandInConnectorServer.weatherTool()]], answering: body)
            case "tools/call":
                callIdentifier.value = (body["id"] as? Int) ?? 0
                return StandInConnectorServer.Reply(statusCode: 200, headerFields: ["content-type": "text/event-stream"], bodyLines: [
                    "id: ev-1", "retry: 10", "data: ", "",
                    "id: ev-2", #"data: {"jsonrpc":"2.0","id":"ping-1","method":"ping"}"#, "",
                    "id: ev-3", #"data: {"jsonrpc":"2.0","id":"elicit-1","method":"elicitation/create","params":{"message":"Your password?"}}"#, "",
                ])
            default:
                return StandInConnectorServer.error(code: -32601, message: "Method not found", answering: body)
            }
        }
    }

    @Test func aLegacyStreamThatClosesIsResumedAndItsPingAndElicitationAreAnswered() async throws {
        let callIdentifier = StandInCallIdentifier()
        let server = Self.resumingLegacyServer(callIdentifier: callIdentifier, answersOnResume: true)
        let connectorClient = client(server, token: "secret-token-1")
        let tool = try #require(try await connectorClient.listTools().tools.first)
        let callResult = try await connectorClient.callTool(tool, argumentsJSON: #"{"city":"Oslo"}"#)
        #expect(callResult.text == "Resumed answer")

        let resumeRequests = server.requests.filter { $0.httpMethod == "GET" }
        #expect(resumeRequests.count == 1)
        #expect(resumeRequests.first?.value(forHTTPHeaderField: "Last-Event-ID") == "ev-3")
        #expect(resumeRequests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer secret-token-1")
        let replies = server.bodies.filter { $0["method"] == nil && $0["id"] != nil }
        let pingReply = try #require(replies.first { $0["id"] as? String == "ping-1" })
        #expect(pingReply["result"] as? [String: Any] != nil)
        let elicitationReply = try #require(replies.first { $0["id"] as? String == "elicit-1" })
        let elicitationError = try #require(elicitationReply["error"] as? [String: Any])
        #expect((elicitationError["message"] as? String)?.contains("elicitation") == true)
        #expect(elicitationReply["result"] == nil, "nothing is given in answer to the request for input")
    }

    @Test func aLegacyStreamIsResumedAtMostThreeTimes() async throws {
        let server = Self.resumingLegacyServer(callIdentifier: StandInCallIdentifier(), answersOnResume: false)
        let connectorClient = client(server)
        let tool = try #require(try await connectorClient.listTools().tools.first)
        await #expect(throws: ConnectorError.self) {
            try await connectorClient.callTool(tool, argumentsJSON: "{}")
        }
        #expect(server.requests.filter { $0.httpMethod == "GET" }.count == 3)
    }

    // MARK: Ending a legacy session

    @Test func aLegacySessionIsEndedWithADelete() async throws {
        let server = StandInConnectorServer.legacyServer()
        let connectorClient = client(server, token: "secret-token-1")
        _ = try await connectorClient.listTools()
        await connectorClient.endSession()
        let deleteRequest = try #require(server.requests.first { $0.httpMethod == "DELETE" })
        #expect(deleteRequest.value(forHTTPHeaderField: "Mcp-Session-Id") == "session-1")
        #expect(deleteRequest.value(forHTTPHeaderField: "Authorization") == "Bearer secret-token-1")

        let modernServer = StandInConnectorServer.modernServer()
        let modernClient = client(modernServer)
        _ = try await modernClient.listTools()
        await modernClient.endSession()
        #expect(!modernServer.requests.contains { $0.httpMethod == "DELETE" }, "a stateless server has no session to end")
    }

    @Test func addingAndRemovingALegacyServerEndsItsSessions() async throws {
        let server = StandInConnectorServer.legacyServer()
        let services = ConnectorServices(
            store: ConnectorStore(
                fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("connectors-\(UUID().uuidString).json"),
                secretStorage: InMemoryServiceAccountSecretStorage()
            ),
            exchanger: server,
            clientVersion: "9.9",
            remoteListingDeadlineSeconds: ConnectorTestDeadlines.generousSeconds
        )
        defer { try? FileManager.default.removeItem(at: services.store.fileURL) }
        let addedServer = try await services.addServer(name: "Old", address: "https://connector.example.com/mcp", token: nil)
        #expect(server.requests.filter { $0.httpMethod == "DELETE" }.count == 1, "the listing's own session ends after the add card")
        try await services.refreshListing(ofServerIdentifier: addedServer.id)
        await services.removeServer(serverIdentifier: addedServer.id)
        #expect(server.requests.filter { $0.httpMethod == "DELETE" }.count == 2)
    }

    @Test func onlyHttpsAddressesOrThisMacsHttpAreAccepted() {
        #expect((try? ConnectorAddressRule.validatedURL(from: "https://mcp.example.com/mcp").get()) != nil)
        #expect((try? ConnectorAddressRule.validatedURL(from: "http://localhost:3000/mcp").get()) != nil)
        #expect((try? ConnectorAddressRule.validatedURL(from: "http://127.0.0.1:8080/mcp").get()) != nil)
        #expect((try? ConnectorAddressRule.validatedURL(from: "http://[::1]:8080/mcp").get()) != nil)
        for refusedAddress in ["http://mcp.example.com/mcp", "http://192.168.1.4/mcp", "ftp://example.com", "example.com/mcp",
                               "https://user:pass@example.com/mcp", "https://example.com/mcp?api_key=abc", "https://example.com/mcp#x",
                               "http://localhost.evil.com/mcp"] {
            #expect((try? ConnectorAddressRule.validatedURL(from: refusedAddress).get()) == nil, "\(refusedAddress)")
        }
    }

    @Test func theUnitTestHostNeverReachesARealServer() async throws {
        let transport = ConnectorHTTPTransport(endpointURL: endpointURL, bearerToken: nil, exchanger: ConnectorServices.exchangerForThisProcess())
        await #expect(throws: ConnectorError.self) {
            try await ConnectorClient(transport: transport, clientVersion: "9.9").listTools()
        }
    }
}
