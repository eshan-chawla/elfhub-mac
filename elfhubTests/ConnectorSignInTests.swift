//
//  ConnectorSignInTests.swift
//  elfhubTests
//
//  "Sign in with your browser" for connectors (Reach R8), against a
//  stand-in service (the connectors' own exchanger: the MCP server, its
//  protected resource metadata, the authorization server's metadata,
//  registration, token and revocation endpoints) and a stand-in browser that
//  comes back to the real loopback listener. Tokens go only into the
//  in-memory Keychain stand-in.
//

import Foundation
import Testing
@testable import elfhub

/// A whole stand-in service: one MCP server and its authorization server, with what each was sent.
final class StandInSignInService: @unchecked Sendable {
    let serverAddress: String
    /// The authorization server's issuer (a test may move it).
    var issuer: String
    private let lock = NSLock()
    private var issuedAccessTokens: [String] = []
    private var refreshCount = 0
    var advertisesRegistration = true
    /// Whether its metadata says the browser's return carries `iss` (RFC 9207).
    var advertisesIssuerParameter = true
    var protectedResourceMetadataAtWellKnownOnly = false
    var metadataIssuer: String?
    var authorizationServerAddress: String?
    var tokenType = "Bearer"
    var expiresInSeconds = 3_600
    var refusesRefresh = false
    /// Set: a refresh's answer (its new tokens already issued) waits until the test releases it.
    var refreshHold: StandInHold?
    /// Set: a code exchange's answer (its tokens already issued) waits until the test releases it.
    var codeExchangeHold: StandInHold?
    /// Set: the revocation endpoint's answer waits until the test releases it.
    var revocationHold: StandInHold?
    /// Seconds every answer waits before it starts.
    var answerDelaySeconds: Double = 0
    /// Seconds between the lines of the protected resource metadata's answer (it trickles in).
    var protectedResourceMetadataLineDelaySeconds: Double = 0
    private var issuedRefreshTokens: [String] = []
    var acceptedTokens: Set<String> { lock.lock(); defer { lock.unlock() }; return Set(issuedAccessTokens.suffix(1)) }

    init(serverAddress: String = "https://mcp.example.com/mcp", issuer: String = "https://auth.example.com") {
        self.serverAddress = serverAddress
        self.issuer = issuer
    }

    var refreshesMade: Int { lock.lock(); defer { lock.unlock() }; return refreshCount }
    var lastIssuedAccessToken: String? { lock.lock(); defer { lock.unlock() }; return issuedAccessTokens.last }
    var lastIssuedRefreshToken: String? { lock.lock(); defer { lock.unlock() }; return issuedRefreshTokens.last }

    private func issueRefreshToken() -> String {
        lock.lock()
        defer { lock.unlock() }
        let refreshToken = "refresh-" + UUID().uuidString
        issuedRefreshTokens.append(refreshToken)
        return refreshToken
    }

    private func issueToken() -> String {
        lock.lock()
        defer { lock.unlock() }
        let accessToken = "access-\(issuedAccessTokens.count + 1)-" + UUID().uuidString.prefix(8)
        issuedAccessTokens.append(accessToken)
        return accessToken
    }

    private func countRefresh() { lock.lock(); refreshCount += 1; lock.unlock() }

    static func formPairs(of request: URLRequest) -> [String: String] {
        let bodyText = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        var pairs: [String: String] = [:]
        for pair in bodyText.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            if parts.count == 2 { pairs[parts[0]] = parts[1] }
        }
        return pairs
    }

    lazy var exchanger = StandInConnectorServer { [unowned self] request, body in
        var reply = self.reply(to: request, body: body)
        reply.delaySeconds = self.answerDelaySeconds
        return reply
    }

    private func reply(to request: URLRequest, body: [String: Any]) -> StandInConnectorServer.Reply {
        let address = request.url?.absoluteString ?? ""
        let serverURL = URL(string: serverAddress)!
        let origin = ConnectorSignInAddressRule.origin(of: serverURL)
        let authorizationServer = authorizationServerAddress ?? issuer
        if address == serverAddress {
            let authorization = request.value(forHTTPHeaderField: "Authorization") ?? ""
            guard authorization.hasPrefix("Bearer "), acceptedTokens.contains(String(authorization.dropFirst(7))) else {
                let metadataPart = protectedResourceMetadataAtWellKnownOnly ? "" : #"resource_metadata="\#(origin)/.well-known/oauth-protected-resource/mcp", "#
                return StandInConnectorServer.Reply(
                    statusCode: 401, headerFields: ["www-authenticate": #"Bearer \#(metadataPart)scope="files:read""#], bodyLines: []
                )
            }
            if body["method"] as? String == "tools/list" {
                return StandInConnectorServer.result(["tools": [StandInConnectorServer.weatherTool()]], answering: body)
            }
            return StandInConnectorServer.result(["content": [["type": "text", "text": "signed-in answer"]]], answering: body)
        }
        if address == origin + "/.well-known/oauth-protected-resource/mcp" {
            var metadataReply = StandInConnectorServer.json([
                "resource": serverAddress, "authorization_servers": [authorizationServer], "scopes_supported": ["files:read"],
            ])
            if protectedResourceMetadataLineDelaySeconds > 0 {
                metadataReply.bodyLines = Array(repeating: " ", count: 10) + metadataReply.bodyLines
                metadataReply.delayBetweenLinesSeconds = protectedResourceMetadataLineDelaySeconds
            }
            return metadataReply
        }
        if address.hasPrefix(issuer + "/.well-known/oauth-authorization-server") {
            var metadata: [String: Any] = [
                "issuer": metadataIssuer ?? issuer,
                "authorization_endpoint": issuer + "/authorize",
                "token_endpoint": issuer + "/token",
                "revocation_endpoint": issuer + "/revoke",
                "code_challenge_methods_supported": ["S256"],
                "scopes_supported": ["files:read", "offline_access"],
            ]
            if advertisesIssuerParameter { metadata["authorization_response_iss_parameter_supported"] = true }
            if advertisesRegistration { metadata["registration_endpoint"] = issuer + "/register" }
            return StandInConnectorServer.json(metadata)
        }
        if address == issuer + "/register" {
            return StandInConnectorServer.json(["client_id": "registered-client-1", "token_endpoint_auth_method": "none"], statusCode: 201)
        }
        if address == issuer + "/token" {
            let pairs = Self.formPairs(of: request)
            let isRefresh = pairs["grant_type"] == "refresh_token"
            if isRefresh {
                countRefresh()
                if refusesRefresh { return StandInConnectorServer.json(["error": "invalid_grant"], statusCode: 400) }
            }
            var tokenReply = StandInConnectorServer.json([
                "access_token": issueToken(), "token_type": tokenType, "expires_in": expiresInSeconds, "refresh_token": issueRefreshToken(),
            ])
            tokenReply.holdUntilReleased = isRefresh ? refreshHold : codeExchangeHold
            return tokenReply
        }
        if address == issuer + "/revoke" {
            var revocationReply = StandInConnectorServer.Reply(statusCode: 200, headerFields: [:], bodyLines: [])
            revocationReply.holdUntilReleased = revocationHold
            return revocationReply
        }
        return StandInConnectorServer.Reply(statusCode: 404, headerFields: [:], bodyLines: [])
    }
}

/// The app's own exchanger (a real URLSession) with this stub in place of the network: it answers as a stand-in sign-in
/// service would, except that the chosen addresses answer 302 to elsewhere.example.com; every request is recorded.
final class SignInURLProtocolStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var respond: (@Sendable (URLRequest) -> StandInConnectorServer.Reply)?
    nonisolated(unsafe) private static var redirectedAddresses: Set<String> = []
    nonisolated(unsafe) private static var recordedRequests: [URLRequest] = []

    static func serve(_ service: StandInSignInService, redirecting addresses: Set<String>) {
        let exchanger = service.exchanger
        lock.lock()
        respond = { request in exchanger.respond(request, StandInConnectorServer.body(of: request)) }
        redirectedAddresses = addresses
        recordedRequests = []
        lock.unlock()
    }

    static var seenRequests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // URLSession hands a protocol the body as a stream: read it back so the stand-in can answer from it.
        var fullRequest = request
        if fullRequest.httpBody == nil, let bodyStream = request.httpBodyStream {
            bodyStream.open()
            var bodyData = Data()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while bodyStream.hasBytesAvailable {
                let readCount = bodyStream.read(&buffer, maxLength: buffer.count)
                if readCount <= 0 { break }
                bodyData.append(buffer, count: readCount)
            }
            bodyStream.close()
            fullRequest.httpBody = bodyData
        }
        Self.lock.lock()
        Self.recordedRequests.append(fullRequest)
        let respond = Self.respond
        let isRedirected = Self.redirectedAddresses.contains(fullRequest.url?.absoluteString ?? "")
        Self.lock.unlock()
        let requestURL = fullRequest.url ?? URL(string: "https://unknown.example.com")!
        if isRedirected {
            let redirectResponse = HTTPURLResponse(
                url: requestURL, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": "https://elsewhere.example.com/taken"]
            )!
            var redirectedRequest = fullRequest
            redirectedRequest.url = URL(string: "https://elsewhere.example.com/taken")
            client?.urlProtocol(self, wasRedirectedTo: redirectedRequest, redirectResponse: redirectResponse)
            client?.urlProtocol(self, didReceive: redirectResponse, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let reply = respond?(fullRequest) ?? StandInConnectorServer.Reply(statusCode: 404, headerFields: [:], bodyLines: [])
        let response = HTTPURLResponse(url: requestURL, statusCode: reply.statusCode, httpVersion: "HTTP/1.1", headerFields: reply.headerFields)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.bodyLines.joined(separator: "\n").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// An exchanger whose answers never end their body (the stream stays open, as a URLSession reading task keeps it, and
/// it keeps a reference to each stream, so only the reader ending it closes it — not the stream being let go of), and
/// that records each answer whose body stream was ended (in the app that cancels the URLSession task).
final class NeverEndingAnswerExchanger: ConnectorHTTPExchanging, @unchecked Sendable {
    private let lock = NSLock()
    private var openContinuations: [AsyncThrowingStream<String, Error>.Continuation] = []
    private var openStreams: [AsyncThrowingStream<String, Error>] = []
    private var answeredCount = 0
    private var endedCount = 0

    var answered: Int { lock.lock(); defer { lock.unlock() }; return answeredCount }
    var ended: Int { lock.lock(); defer { lock.unlock() }; return endedCount }

    func exchange(_ request: URLRequest) async throws -> ConnectorHTTPExchange {
        let bodyLines = AsyncThrowingStream<String, Error> { continuation in
            continuation.yield("still going")
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock(); self.endedCount += 1; self.lock.unlock()
            }
            lock.lock(); openContinuations.append(continuation); answeredCount += 1; lock.unlock()
        }
        lock.lock(); openStreams.append(bodyLines); lock.unlock()
        return ConnectorHTTPExchange(statusCode: 200, headerFields: [:], bodyLines: bodyLines)
    }
}

/// The sign-in's clock: real time plus however far a test moved it on.
final class StandInClock: @unchecked Sendable {
    private let lock = NSLock()
    private var offsetSeconds: TimeInterval = 0

    var now: Date { lock.lock(); defer { lock.unlock() }; return Date().addingTimeInterval(offsetSeconds) }

    func advance(bySeconds seconds: TimeInterval) {
        lock.lock()
        offsetSeconds += seconds
        lock.unlock()
    }
}

/// A flag set from any task (a test polls it to see that something ended without waiting for it).
final class StandInFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var wasSet = false

    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return wasSet }

    func set() {
        lock.lock()
        wasSet = true
        lock.unlock()
    }
}

/// The user's browser: reads the authorization address and comes back to its redirect address, as the service would.
@MainActor
final class StandInBrowser {
    private(set) var openedAddresses: [URL] = []
    /// What the service sends back; by default the code, the same state and the issuer.
    var callbackQuery: (_ authorizationQuery: [String: String]) -> [String: String] = { authorizationQuery in
        ["code": "code-123", "state": authorizationQuery["state"] ?? "", "iss": "https://auth.example.com"]
    }

    func open(_ authorizationURL: URL) {
        openedAddresses.append(authorizationURL)
        var authorizationQuery: [String: String] = [:]
        for queryItem in URLComponents(url: authorizationURL, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            authorizationQuery[queryItem.name] = queryItem.value
        }
        var callbackComponents = URLComponents(string: authorizationQuery["redirect_uri"] ?? "")!
        callbackComponents.queryItems = callbackQuery(authorizationQuery).map { URLQueryItem(name: $0.key, value: $0.value) }
        let callbackURL = callbackComponents.url!
        Task.detached {
            _ = try? await URLSession.shared.data(from: callbackURL)
        }
    }
}

@MainActor
final class ConnectorSignInFixture {
    let folderURL: URL
    let service: StandInSignInService
    let browser = StandInBrowser()
    let clock = StandInClock()
    let secretStorage = InMemoryServiceAccountSecretStorage()
    let services: ConnectorServices

    init(
        service: StandInSignInService = StandInSignInService(),
        signInRequestDeadlineSeconds: Double = ConnectorSignInConstants.requestDeadlineSeconds,
        signInNetworkBudgetSeconds: Double = ConnectorSignInConstants.signInNetworkBudgetSeconds,
        exchanger: ConnectorHTTPExchanging? = nil
    ) throws {
        folderURL = FileManager.default.temporaryDirectory.appendingPathComponent("connector-sign-in-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        self.service = service
        let browser = self.browser
        let clock = self.clock
        services = ConnectorServices(
            store: ConnectorStore(fileURL: folderURL.appendingPathComponent("Connectors.json"), secretStorage: secretStorage),
            exchanger: exchanger ?? service.exchanger,
            clientVersion: "9.9",
            signInBrowserOpener: { browser.open($0) },
            signInBrowserWaitSeconds: 10,
            signInRequestDeadlineSeconds: signInRequestDeadlineSeconds,
            signInNetworkBudgetSeconds: signInNetworkBudgetSeconds,
            signInClock: { clock.now }
        )
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: folderURL)
    }

    var requests: [URLRequest] { service.exchanger.requests }

    func addSignedInServer() async throws -> ConnectorServer {
        let preview = try await services.previewServerSigningIn(name: "Files", address: service.serverAddress)
        return try services.add(preview)
    }
}

@MainActor
@Suite(.serialized)
struct ConnectorSignInTests {

    // MARK: Pieces

    @Test func theChallengeIsReadFromWWWAuthenticate() {
        let challenge = ConnectorAuthenticationChallenge.parsed(
            fromHeader: #"Basic realm="x", Bearer error="invalid_token", resource_metadata="https://mcp.example.com/.well-known/oauth-protected-resource/mcp", scope="files:read files:write""#
        )
        #expect(challenge.resourceMetadataAddress == "https://mcp.example.com/.well-known/oauth-protected-resource/mcp")
        #expect(challenge.scope == "files:read files:write")
        #expect(challenge.error == "invalid_token")
        #expect(ConnectorAuthenticationChallenge.parsed(fromHeader: #"Basic realm="x""#) == ConnectorAuthenticationChallenge())
    }

    @Test func discoveryAddressesFollowTheSpecsOrder() throws {
        let serverURL = URL(string: "https://mcp.example.com/tools/mcp")!
        let wellKnown = try ConnectorSignInDiscovery.protectedResourceMetadataAddresses(serverURL: serverURL, challenge: .init()).get()
        #expect(wellKnown.map(\.absoluteString) == [
            "https://mcp.example.com/.well-known/oauth-protected-resource/tools/mcp", "https://mcp.example.com/.well-known/oauth-protected-resource",
        ])
        let fromChallenge = ConnectorAuthenticationChallenge(resourceMetadataAddress: "https://mcp.example.com/meta")
        #expect(try ConnectorSignInDiscovery.protectedResourceMetadataAddresses(serverURL: serverURL, challenge: fromChallenge).get().map(\.absoluteString)
            == ["https://mcp.example.com/meta"])
        let elsewhere = ConnectorAuthenticationChallenge(resourceMetadataAddress: "https://attacker.example.net/meta")
        #expect(throws: ConnectorSignInError.self) {
            try ConnectorSignInDiscovery.protectedResourceMetadataAddresses(serverURL: serverURL, challenge: elsewhere).get()
        }
        #expect(ConnectorSignInDiscovery.authorizationServerMetadataAddresses(issuer: URL(string: "https://auth.example.com/tenant1")!).map(\.absoluteString) == [
            "https://auth.example.com/.well-known/oauth-authorization-server/tenant1",
            "https://auth.example.com/.well-known/openid-configuration/tenant1",
            "https://auth.example.com/tenant1/.well-known/openid-configuration",
        ])
    }

    @Test func pkceUsesS256() throws {
        #expect(ConnectorPKCE.challenge(forVerifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(try ConnectorPKCE.makeVerifier().count >= 43)
        #expect(try ConnectorPKCE.makeVerifier() != ConnectorPKCE.makeVerifier())
    }

    @Test func aSignInStopsWhenTheMacCantMakeRandomValues() {
        #expect(throws: ConnectorSignInError.randomUnavailable) {
            try ConnectorRandomValue.urlSafe(byteCount: 32, randomBytesSource: { _, _ in errSecAllocate })
        }
        #expect((try? ConnectorRandomValue.urlSafe(byteCount: 32))?.count == 43)
    }

    @Test func theBrowsersReturnIsCheckedForStateAndIssuerBeforeAnything() throws {
        let metadata = try ConnectorAuthorizationServerMetadata.validated(from: [
            "issuer": "https://auth.example.com", "authorization_endpoint": "https://auth.example.com/authorize",
            "token_endpoint": "https://auth.example.com/token", "code_challenge_methods_supported": ["S256"],
            "authorization_response_iss_parameter_supported": true,
        ], expectedIssuer: "https://auth.example.com", connectorIsOnThisMac: false).get()
        let registration = ConnectorClientRegistration(
            issuer: nil, clientIdentifier: "client", clientSecret: nil, redirectURI: ConnectorSignInConstants.fixedRedirectURI,
            tokenEndpointAuthenticationMethod: "none", isPastedByTheUser: true
        )
        let request = ConnectorAuthorizationRequest(
            metadata: metadata, registration: registration, resource: "https://mcp.example.com/mcp", scope: "files:read", state: "state-1", codeVerifier: "verifier"
        )
        func items(_ pairs: [String: String]) -> [URLQueryItem] { pairs.map { URLQueryItem(name: $0.key, value: $0.value) } }
        #expect(request.validatedAuthorizationCode(from: items(["code": "c", "state": "other", "iss": "https://auth.example.com"])) == .failure(.stateMismatch))
        #expect(request.validatedAuthorizationCode(from: items(["error": "access_denied", "state": "other"])) == .failure(.stateMismatch))
        #expect(request.validatedAuthorizationCode(from: items(["code": "c", "state": "state-1", "iss": "https://evil.example.com"])) == .failure(.issuerParameterMismatch))
        #expect(request.validatedAuthorizationCode(from: items(["code": "c", "state": "state-1"])) == .failure(.issuerParameterMismatch), "promised but absent")
        #expect(request.validatedAuthorizationCode(from: items(["code": "c", "state": "state-1", "iss": "https://auth.example.com"])) == .success("c"))
        let query = URLComponents(url: request.authorizationURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.first { $0.name == "code_challenge_method" }?.value == "S256")
        #expect(query.first { $0.name == "resource" }?.value == "https://mcp.example.com/mcp")
        #expect(query.first { $0.name == "code_challenge" }?.value == ConnectorPKCE.challenge(forVerifier: "verifier"))
    }

    @Test func anIssuerMismatchOrAnHttpAuthorizationServerIsRefused() throws {
        let metadataObject: [String: Any] = [
            "issuer": "https://other.example.com", "authorization_endpoint": "https://auth.example.com/authorize",
            "token_endpoint": "https://auth.example.com/token", "code_challenge_methods_supported": ["S256"],
        ]
        #expect(throws: ConnectorSignInError.issuerMismatch) {
            try ConnectorAuthorizationServerMetadata.validated(from: metadataObject, expectedIssuer: "https://auth.example.com", connectorIsOnThisMac: false).get()
        }
        var withoutPKCE = metadataObject
        withoutPKCE["issuer"] = "https://auth.example.com"
        withoutPKCE["code_challenge_methods_supported"] = nil
        #expect(throws: ConnectorSignInError.pkceNotSupported) {
            try ConnectorAuthorizationServerMetadata.validated(from: withoutPKCE, expectedIssuer: "https://auth.example.com", connectorIsOnThisMac: false).get()
        }
        #expect(!ConnectorSignInAddressRule.isAllowed(URL(string: "http://auth.example.com")!, connectorIsOnThisMac: false))
        #expect(!ConnectorSignInAddressRule.isAllowed(URL(string: "http://auth.example.com")!, connectorIsOnThisMac: true))
        #expect(!ConnectorSignInAddressRule.isAllowed(URL(string: "http://127.0.0.1:9000")!, connectorIsOnThisMac: false))
        #expect(ConnectorSignInAddressRule.isAllowed(URL(string: "http://127.0.0.1:9000")!, connectorIsOnThisMac: true))
        let resourceObject: [String: Any] = ["resource": "https://mcp.example.com/mcp", "authorization_servers": ["http://auth.example.com"]]
        #expect(throws: ConnectorSignInError.addressRefused("http://auth.example.com")) {
            try ConnectorProtectedResourceMetadata.validated(from: resourceObject, serverURL: URL(string: "https://mcp.example.com/mcp")!, connectorIsOnThisMac: false).get()
        }
        let otherResource: [String: Any] = ["resource": "https://other.example.com/mcp", "authorization_servers": ["https://auth.example.com"]]
        #expect(throws: ConnectorSignInError.self) {
            try ConnectorProtectedResourceMetadata.validated(from: otherResource, serverURL: URL(string: "https://mcp.example.com/mcp")!, connectorIsOnThisMac: false).get()
        }
    }

    @Test func theResourceMetadataMustNameExactlyThisServer() {
        let serverURL = URL(string: "https://mcp.example.com/tools/mcp")!
        func isAccepted(_ resource: String) -> Bool {
            (try? ConnectorProtectedResourceMetadata.validated(
                from: ["resource": resource, "authorization_servers": ["https://auth.example.com"]], serverURL: serverURL, connectorIsOnThisMac: false
            ).get()) != nil
        }
        #expect(isAccepted("https://mcp.example.com/tools/mcp"))
        #expect(isAccepted("https://mcp.example.com/tools/mcp/"), "a trailing slash aside")
        #expect(isAccepted("https://MCP.example.com:443/tools/mcp"), "the same origin written differently")
        #expect(!isAccepted("https://mcp.example.com/tools"), "a parent path is another resource")
        #expect(!isAccepted("https://mcp.example.com"))
        #expect(!isAccepted("https://mcp.example.com/tools/mcp/more"))
    }

    @Test func aTokenAnswerThatIsntBearerIsRefused() {
        #expect(throws: ConnectorSignInError.notABearerToken) {
            try ConnectorTokenAnswer.validated(from: ["access_token": "a", "token_type": "DPoP"]).get()
        }
        #expect((try? ConnectorTokenAnswer.validated(from: ["access_token": "a", "token_type": "bearer"]).get())?.accessToken == "a")
    }

    // MARK: The whole sign-in

    @Test func signingInDiscoversRegistersAndKeepsTokensOnlyInTheKeychain() async throws {
        let fixture = try ConnectorSignInFixture()
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addSignedInServer()
        #expect(addedServer.usesBrowserSignIn)
        #expect(addedServer.listing.tools.map(\.originalName) == ["get_weather"])

        let paths = fixture.requests.map { ($0.httpMethod ?? "") + " " + ($0.url?.absoluteString ?? "") }
        #expect(paths.prefix(5) == [
            "POST https://mcp.example.com/mcp",
            "GET https://mcp.example.com/.well-known/oauth-protected-resource/mcp",
            "GET https://auth.example.com/.well-known/oauth-authorization-server",
            "POST https://auth.example.com/register",
            "POST https://auth.example.com/token",
        ], "\(paths)")

        // Dynamic registration: a native public client with the loopback redirect.
        let registrationBody = StandInConnectorServer.body(of: try #require(fixture.requests.first { $0.url?.path == "/register" }))
        #expect(registrationBody["application_type"] as? String == "native")
        #expect(registrationBody["token_endpoint_auth_method"] as? String == "none")
        #expect(registrationBody["grant_types"] as? [String] == ["authorization_code", "refresh_token"])
        #expect((registrationBody["redirect_uris"] as? [String])?.first?.hasPrefix("http://127.0.0.1:") == true)

        // The authorization page: PKCE S256, state, resource and the challenge's scope.
        let authorizationQuery = Dictionary(uniqueKeysWithValues: (URLComponents(url: try #require(fixture.browser.openedAddresses.first), resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
        #expect(authorizationQuery["code_challenge_method"] == "S256")
        #expect(authorizationQuery["resource"] == "https://mcp.example.com/mcp")
        #expect(authorizationQuery["scope"] == "files:read offline_access")
        #expect(authorizationQuery["client_id"] == "registered-client-1")

        // The code exchange carries the verifier and the resource.
        let tokenPairs = StandInSignInService.formPairs(of: try #require(fixture.requests.first { $0.url?.path == "/token" }))
        #expect(tokenPairs["grant_type"] == "authorization_code")
        #expect(tokenPairs["code"] == "code-123")
        #expect(tokenPairs["resource"] == "https://mcp.example.com/mcp")
        #expect(ConnectorPKCE.challenge(forVerifier: tokenPairs["code_verifier"] ?? "") == authorizationQuery["code_challenge"])

        // Tokens: only in the Keychain stand-in, never in Connectors.json.
        let keptText = try #require(fixture.secretStorage.secret(forKeychainAccount: ConnectorSignInService.credentialsKeychainAccount(forServerIdentifier: addedServer.id)))
        let kept = try JSONDecoder().decode(ConnectorSignInCredentials.self, from: Data(keptText.utf8))
        #expect(kept.accessToken.hasPrefix("access-"))
        #expect(kept.refreshToken != nil)
        let fileText = try String(contentsOf: fixture.folderURL.appendingPathComponent("Connectors.json"), encoding: .utf8)
        #expect(!fileText.contains(kept.accessToken))
        #expect(!fileText.contains(kept.refreshToken ?? "-"))
    }

    @Test func theMetadataIsFoundAtTheWellKnownAddressWithoutAChallengeAddress() async throws {
        let service = StandInSignInService()
        service.protectedResourceMetadataAtWellKnownOnly = true
        let fixture = try ConnectorSignInFixture(service: service)
        defer { fixture.cleanUp() }
        _ = try await fixture.addSignedInServer()
        #expect(fixture.requests.contains { $0.url?.absoluteString == "https://mcp.example.com/.well-known/oauth-protected-resource/mcp" })
    }

    @Test func aMismatchedIssuerStopsTheSignInBeforeTheBrowserOpens() async throws {
        let service = StandInSignInService()
        service.metadataIssuer = "https://evil.example.com"
        let fixture = try ConnectorSignInFixture(service: service)
        defer { fixture.cleanUp() }
        await #expect(throws: ConnectorSignInError.issuerMismatch) {
            _ = try await fixture.services.previewServerSigningIn(name: "Files", address: service.serverAddress)
        }
        #expect(fixture.browser.openedAddresses.isEmpty)
        #expect(!fixture.requests.contains { $0.url?.path == "/register" || $0.url?.path == "/token" })
    }

    @Test func aStateMismatchAtTheListenerIsIgnoredAndTheSignInTimesOut() async throws {
        let fixture = try ConnectorSignInFixture()
        defer { fixture.cleanUp() }
        fixture.browser.callbackQuery = { _ in ["code": "stolen", "state": "someone-elses", "iss": "https://auth.example.com"] }
        let services = ConnectorServices(
            store: ConnectorStore(fileURL: fixture.folderURL.appendingPathComponent("Other.json"), secretStorage: fixture.secretStorage),
            exchanger: fixture.service.exchanger, clientVersion: "9.9",
            signInBrowserOpener: { [browser = fixture.browser] in browser.open($0) }, signInBrowserWaitSeconds: 1.5
        )
        await #expect(throws: ConnectorSignInError.timedOut) {
            _ = try await services.previewServerSigningIn(name: "Files", address: fixture.service.serverAddress)
        }
        #expect(!fixture.requests.contains { $0.url?.path == "/token" }, "a code with the wrong state is never exchanged")
    }

    @Test func anAnswerThatTricklesInIsStoppedAtItsRequestsDeadline() async throws {
        let service = StandInSignInService()
        service.protectedResourceMetadataLineDelaySeconds = 0.2
        let fixture = try ConnectorSignInFixture(service: service, signInRequestDeadlineSeconds: 0.5)
        defer { fixture.cleanUp() }
        let startedAt = Date()
        await #expect(throws: ConnectorSignInError.requestTimedOut(seconds: 0.5)) {
            _ = try await fixture.services.previewServerSigningIn(name: "Files", address: service.serverAddress)
        }
        #expect(Date().timeIntervalSince(startedAt) < 1.5, "the whole answer, not each byte, has the deadline")
        #expect(fixture.browser.openedAddresses.isEmpty)
    }

    @Test func aSlowServiceStopsTheSignInWhenItsRequestsTookTheirTimeInAll() async throws {
        let service = StandInSignInService()
        service.answerDelaySeconds = 0.15
        let fixture = try ConnectorSignInFixture(service: service, signInNetworkBudgetSeconds: 0.4)
        defer { fixture.cleanUp() }
        await #expect(throws: ConnectorSignInError.signInTookTooLong) {
            _ = try await fixture.services.previewServerSigningIn(name: "Files", address: service.serverAddress)
        }
        #expect(fixture.browser.openedAddresses.isEmpty)
        #expect(ConnectorSignInConstants.signInNetworkBudgetSeconds == 120)
        #expect(ConnectorSignInConstants.requestDeadlineSeconds == 30)
    }

    @Test func aServiceWithoutRegistrationNeedsAPastedClientID() async throws {
        let service = StandInSignInService()
        service.advertisesRegistration = false
        let fixture = try ConnectorSignInFixture(service: service)
        defer { fixture.cleanUp() }
        await #expect(throws: ConnectorSignInError.needsClientIdentifier(redirectURI: "http://127.0.0.1:47819/callback")) {
            _ = try await fixture.services.previewServerSigningIn(name: "Files", address: service.serverAddress)
        }
        let preview = try await fixture.services.previewServerSigningIn(
            name: "Files", address: service.serverAddress, pastedClientIdentifier: "pasted-client", pastedClientSecret: "pasted-secret"
        )
        let addedServer = try fixture.services.add(preview)
        let tokenRequest = try #require(fixture.requests.last { $0.url?.path == "/token" })
        #expect(StandInSignInService.formPairs(of: tokenRequest)["redirect_uri"] == "http://127.0.0.1:47819/callback")
        #expect(StandInSignInService.formPairs(of: tokenRequest)["client_secret"] == nil, "client_secret_basic: in the header, not the form")
        #expect(tokenRequest.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
        #expect(fixture.secretStorage.secret(forKeychainAccount: ConnectorSignInService.pastedClientKeychainAccount(forServerIdentifier: addedServer.id))?.contains("pasted-secret") == true)
    }

    @Test func aPastedClientIsTiedToItsIssuerAndASignInThatMovedAsksForAFreshPaste() async throws {
        let service = StandInSignInService()
        service.advertisesRegistration = false
        let fixture = try ConnectorSignInFixture(service: service)
        defer { fixture.cleanUp() }
        let preview = try await fixture.services.previewServerSigningIn(name: "Files", address: service.serverAddress, pastedClientIdentifier: "pasted-client")
        let addedServer = try fixture.services.add(preview)
        let pastedClient = try #require(fixture.services.signInService.pastedClient(forServerIdentifier: addedServer.id))
        #expect(pastedClient.issuer == "https://auth.example.com", "the issuer of its first sign-in is kept with it")

        // The service's resource now names another authorization server.
        await fixture.services.signOut(serverIdentifier: addedServer.id)
        service.issuer = "https://login.example.org"
        fixture.browser.callbackQuery = { query in ["code": "code-456", "state": query["state"] ?? "", "iss": "https://login.example.org"] }
        let openedBefore = fixture.browser.openedAddresses.count
        await #expect(throws: ConnectorSignInError.pastedClientIssuerChanged(host: "login.example.org")) {
            try await fixture.services.signIn(serverIdentifier: addedServer.id)
        }
        #expect(ConnectorSignInError.pastedClientIssuerChanged(host: "login.example.org").localizedDescription
            == "this service's sign-in moved to login.example.org. Paste its client ID again.")
        #expect(fixture.browser.openedAddresses.count == openedBefore, "the browser never opened with the old client ID")

        // A fresh paste signs in, and is tied to the new issuer.
        try await fixture.services.signIn(serverIdentifier: addedServer.id, pastedClientIdentifier: "new-pasted-client")
        #expect(fixture.services.signInService.pastedClient(forServerIdentifier: addedServer.id)?.issuer == "https://login.example.org")
        #expect(fixture.services.signInService.isSignedIn(serverIdentifier: addedServer.id))
    }

    @Test func aPastedClientWhoseServiceDoesntSendItsIssuerBackSignsInOnlyWhenTheUserTrustsThePage() async throws {
        let service = StandInSignInService()
        service.advertisesRegistration = false
        service.advertisesIssuerParameter = false
        let fixture = try ConnectorSignInFixture(service: service)
        defer { fixture.cleanUp() }
        await #expect(throws: ConnectorSignInError.issuerNotSentBack(host: "auth.example.com")) {
            _ = try await fixture.services.previewServerSigningIn(name: "Files", address: service.serverAddress, pastedClientIdentifier: "pasted-client")
        }
        #expect(fixture.browser.openedAddresses.isEmpty, "refused before the browser opens")

        let preview = try await fixture.services.previewServerSigningIn(
            name: "Files", address: service.serverAddress, pastedClientIdentifier: "pasted-client", trustsSignInPage: true
        )
        let addedServer = try fixture.services.add(preview)
        #expect(fixture.services.signInService.pastedClient(forServerIdentifier: addedServer.id)?.trustsSignInPageWithoutIssuer == true, "kept for this server")
        // The row's sign-in later uses the kept trust.
        await fixture.services.signOut(serverIdentifier: addedServer.id)
        try await fixture.services.signIn(serverIdentifier: addedServer.id)
        #expect(fixture.services.signInService.isSignedIn(serverIdentifier: addedServer.id))

        // A return that names another issuer is still refused.
        await fixture.services.signOut(serverIdentifier: addedServer.id)
        fixture.browser.callbackQuery = { query in ["code": "c", "state": query["state"] ?? "", "iss": "https://evil.example.com"] }
        await #expect(throws: ConnectorSignInError.issuerParameterMismatch) {
            try await fixture.services.signIn(serverIdentifier: addedServer.id)
        }
    }

    @Test func aRegisteredClientDoesntNeedTheIssuerSentBack() async throws {
        let service = StandInSignInService()
        service.advertisesIssuerParameter = false
        let fixture = try ConnectorSignInFixture(service: service)
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addSignedInServer()
        #expect(fixture.services.signInService.isSignedIn(serverIdentifier: addedServer.id))
    }

    /// The app's own exchanger on a real URLSession (a URLProtocol stub in place of the network): a 3xx from the
    /// metadata or token endpoints is answered as the 3xx it is, never followed, and the sign-in stops.
    @Test func aRedirectFromAMetadataOrTokenEndpointIsNeverFollowed() async throws {
        let redirectCases: [(address: String, expectedError: ConnectorSignInError)] = [
            ("https://mcp.example.com/.well-known/oauth-protected-resource/mcp", .noSignInDescribed("no protected resource metadata")),
            ("https://auth.example.com/.well-known/oauth-authorization-server", .noSignInDescribed("no authorization server metadata")),
            ("https://auth.example.com/token", .tokenRefused("HTTP 302")),
        ]
        for redirectCase in redirectCases {
            let service = StandInSignInService()
            SignInURLProtocolStub.serve(service, redirecting: [redirectCase.address])
            let fixture = try ConnectorSignInFixture(
                service: service, exchanger: ConnectorURLSessionExchanger(protocolClasses: [SignInURLProtocolStub.self])
            )
            defer { fixture.cleanUp() }
            await #expect(throws: redirectCase.expectedError, "\(redirectCase.address)") {
                _ = try await fixture.services.previewServerSigningIn(name: "Files", address: service.serverAddress)
            }
            let seenRequests = SignInURLProtocolStub.seenRequests
            #expect(seenRequests.contains { $0.url?.absoluteString == redirectCase.address })
            #expect(!seenRequests.contains { $0.url?.host == "elsewhere.example.com" }, "the redirect's target is never asked")
        }
    }

    // MARK: Using, renewing and signing out

    @Test func anExpiringTokenIsRenewedBeforeItsUsedAndA401IsRetriedOnceWithARenewedOne() async throws {
        let service = StandInSignInService()
        let fixture = try ConnectorSignInFixture(service: service)
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addSignedInServer()
        #expect(service.refreshesMade == 0)
        var expiring = try #require(fixture.services.signInService.credentials(forServerIdentifier: addedServer.id))
        expiring.expiresAt = fixture.clock.now.addingTimeInterval(30)
        fixture.secretStorage.setSecret(
            String(decoding: try JSONEncoder().encode(expiring), as: UTF8.self),
            forKeychainAccount: ConnectorSignInService.credentialsKeychainAccount(forServerIdentifier: addedServer.id)
        )
        _ = try await fixture.services.client(for: addedServer).listTools()
        let refreshesAfterAdd = service.refreshesMade
        #expect(refreshesAfterAdd == 1, "a token 30 s from its expiry was renewed before the listing used it")

        // A token the server no longer accepts: one 401, one renewal, one retry (a minute after the last renewal).
        fixture.clock.advance(bySeconds: 61)
        var kept = try #require(fixture.services.signInService.credentials(forServerIdentifier: addedServer.id))
        kept.accessToken = "revoked-by-the-server"
        kept.expiresAt = Date().addingTimeInterval(3_600)
        fixture.secretStorage.setSecret(
            String(decoding: try JSONEncoder().encode(kept), as: UTF8.self),
            forKeychainAccount: ConnectorSignInService.credentialsKeychainAccount(forServerIdentifier: addedServer.id)
        )
        let listing = try await fixture.services.client(for: addedServer).listTools()
        #expect(listing.tools.count == 1)
        #expect(service.refreshesMade == refreshesAfterAdd + 1)
        let refreshPairs = StandInSignInService.formPairs(of: try #require(fixture.requests.last { StandInSignInService.formPairs(of: $0)["grant_type"] == "refresh_token" }))
        #expect(refreshPairs["resource"] == "https://mcp.example.com/mcp")
    }

    @Test func aShortLivedTokenIsntRenewedAtOnceAndIsRenewedAtMostOnceAMinute() async throws {
        for saidLifetimeSeconds in [5, 60] {
            let service = StandInSignInService()
            service.expiresInSeconds = saidLifetimeSeconds
            let fixture = try ConnectorSignInFixture(service: service)
            defer { fixture.cleanUp() }
            let addedServer = try await fixture.addSignedInServer()
            let kept = try #require(fixture.services.signInService.credentials(forServerIdentifier: addedServer.id))
            #expect(try #require(kept.expiresAt).timeIntervalSince(fixture.clock.now) > ConnectorSignInConstants.refreshMarginSeconds + 55,
                    "a token said to last \(saidLifetimeSeconds) s lasts a minute past the renewal margin")
            #expect(service.refreshesMade == 0, "a fresh \(saidLifetimeSeconds) s token isn't renewed at once")

            for _ in 0..<3 { _ = try await fixture.services.client(for: addedServer).listTools() }
            #expect(service.refreshesMade == 0, "not renewed within its first minute")

            fixture.clock.advance(bySeconds: 61)
            _ = try await fixture.services.client(for: addedServer).listTools()
            #expect(service.refreshesMade == 1, "renewed once its minute is over")

            // A 401 within the minute after a renewal isn't a reason to renew again: the call fails for now.
            var refusedCredentials = try #require(fixture.services.signInService.credentials(forServerIdentifier: addedServer.id))
            refusedCredentials.accessToken = "refused-by-the-server"
            fixture.secretStorage.setSecret(
                String(decoding: try JSONEncoder().encode(refusedCredentials), as: UTF8.self),
                forKeychainAccount: ConnectorSignInService.credentialsKeychainAccount(forServerIdentifier: addedServer.id)
            )
            await #expect(throws: ConnectorSignInError.self) { _ = try await fixture.services.client(for: addedServer).listTools() }
            #expect(service.refreshesMade == 1)

            fixture.clock.advance(bySeconds: 61)
            _ = try await fixture.services.client(for: addedServer).listTools()
            #expect(service.refreshesMade == 2)
        }
    }

    @Test func aRefusedRenewalMeansSignInAgain() async throws {
        let service = StandInSignInService()
        let fixture = try ConnectorSignInFixture(service: service)
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addSignedInServer()
        service.refusesRefresh = true
        var kept = try #require(fixture.services.signInService.credentials(forServerIdentifier: addedServer.id))
        kept.expiresAt = Date().addingTimeInterval(5)
        fixture.secretStorage.setSecret(
            String(decoding: try JSONEncoder().encode(kept), as: UTF8.self),
            forKeychainAccount: ConnectorSignInService.credentialsKeychainAccount(forServerIdentifier: addedServer.id)
        )
        await #expect(throws: ConnectorError.needsSignIn(resourceMetadataAddress: nil)) {
            _ = try await fixture.services.client(for: addedServer).listTools()
        }
        #expect(fixture.secretStorage.secret(forKeychainAccount: ConnectorSignInService.credentialsKeychainAccount(forServerIdentifier: addedServer.id)) == nil)
    }

    @Test func signingOutRevokesAndDeletesTheTokens() async throws {
        let fixture = try ConnectorSignInFixture()
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addSignedInServer()
        let kept = try #require(fixture.services.signInService.credentials(forServerIdentifier: addedServer.id))
        await fixture.services.signOut(serverIdentifier: addedServer.id)
        #expect(fixture.secretStorage.secret(forKeychainAccount: ConnectorSignInService.credentialsKeychainAccount(forServerIdentifier: addedServer.id)) == nil)
        let revokedTokens = fixture.requests.filter { $0.url?.path == "/revoke" }.compactMap { StandInSignInService.formPairs(of: $0)["token"] }
        #expect(revokedTokens.contains(kept.accessToken))
        #expect(revokedTokens.contains(kept.refreshToken ?? "-"))
        #expect(fixture.services.store.server(withIdentifier: addedServer.id)?.needsSignIn == true)
    }

    /// Sign out (or Remove) while a renewal waits on the token endpoint: the late answer is never kept, and the
    /// tokens it brought are revoked.
    @Test func signingOutOrRemovingDuringARenewalNeverBringsTheTokensBack() async throws {
        for endsWithRemove in [false, true] {
            let service = StandInSignInService()
            let fixture = try ConnectorSignInFixture(service: service)
            defer { fixture.cleanUp() }
            let addedServer = try await fixture.addSignedInServer()
            let credentialsAccount = ConnectorSignInService.credentialsKeychainAccount(forServerIdentifier: addedServer.id)
            var kept = try #require(fixture.services.signInService.credentials(forServerIdentifier: addedServer.id))
            kept.expiresAt = Date().addingTimeInterval(5)
            fixture.secretStorage.setSecret(String(decoding: try JSONEncoder().encode(kept), as: UTF8.self), forKeychainAccount: credentialsAccount)

            let refreshHold = StandInHold()
            service.refreshHold = refreshHold
            let signInService = fixture.services.signInService
            let renewal = Task { try await signInService.currentAccessToken(forServerIdentifier: addedServer.id) }
            for _ in 0..<250 where service.refreshesMade == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
            #expect(service.refreshesMade == 1, "the renewal is waiting on the token endpoint")

            if endsWithRemove {
                await fixture.services.removeServer(serverIdentifier: addedServer.id)
            } else {
                await fixture.services.signOut(serverIdentifier: addedServer.id)
            }
            refreshHold.release()
            await #expect(throws: ConnectorSignInError.cancelled) { _ = try await renewal.value }

            #expect(fixture.secretStorage.secret(forKeychainAccount: credentialsAccount) == nil, "removeServer: \(endsWithRemove)")
            #expect(!signInService.isSignedIn(serverIdentifier: addedServer.id))
            let lateAccessToken = try #require(service.lastIssuedAccessToken)
            func revokedTokens() -> [String] {
                fixture.requests.filter { $0.url?.path == "/revoke" }.compactMap { StandInSignInService.formPairs(of: $0)["token"] }
            }
            // The revocation runs on its own, after the renewal has ended.
            for _ in 0..<250 where !revokedTokens().contains(lateAccessToken) { try await Task.sleep(nanoseconds: 20_000_000) }
            #expect(revokedTokens().contains(lateAccessToken), "the late access token is revoked")
            #expect(revokedTokens().contains(try #require(service.lastIssuedRefreshToken)), "the late refresh token is revoked")
        }
    }

    /// Sign out and sign in again while a renewal waits on the token endpoint: the late renewal hands back the new
    /// sign-in's token (so the connector never flips to "Sign in"), and revokes its own tokens without waiting for that.
    @Test func aRenewalAnsweredAfterSignOutAndSignInAgainUsesTheNewSignInAndDoesntWaitForItsRevocation() async throws {
        let service = StandInSignInService()
        let fixture = try ConnectorSignInFixture(service: service)
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addSignedInServer()
        let credentialsAccount = ConnectorSignInService.credentialsKeychainAccount(forServerIdentifier: addedServer.id)
        var kept = try #require(fixture.services.signInService.credentials(forServerIdentifier: addedServer.id))
        kept.expiresAt = Date().addingTimeInterval(5)
        fixture.secretStorage.setSecret(String(decoding: try JSONEncoder().encode(kept), as: UTF8.self), forKeychainAccount: credentialsAccount)

        let refreshHold = StandInHold()
        service.refreshHold = refreshHold
        let services = fixture.services
        let staleRefresh = Task { @MainActor in try await services.refreshListing(ofServerIdentifier: addedServer.id) }
        for _ in 0..<250 where service.refreshesMade == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(service.refreshesMade == 1, "the renewal is waiting on the token endpoint")
        let lateAccessToken = try #require(service.lastIssuedAccessToken)

        await fixture.services.signOut(serverIdentifier: addedServer.id)
        try await fixture.services.signIn(serverIdentifier: addedServer.id)
        let newSignIn = try #require(fixture.services.signInService.credentials(forServerIdentifier: addedServer.id))
        #expect(newSignIn.accessToken != lateAccessToken)

        // The service takes its time to revoke: the late renewal mustn't wait for it.
        let revocationHold = StandInHold()
        service.revocationHold = revocationHold
        let staleRefreshEnded = StandInFlag()
        let staleRefreshOutcome = Task { @MainActor () -> Result<Void, Error> in
            defer { staleRefreshEnded.set() }
            do { try await staleRefresh.value; return .success(()) } catch { return .failure(error) }
        }
        refreshHold.release()
        for _ in 0..<250 where !staleRefreshEnded.isSet { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(staleRefreshEnded.isSet, "the late renewal ended while its revocation was still held")
        revocationHold.release()
        if case let .failure(error) = await staleRefreshOutcome.value { Issue.record("the late renewal failed: \(error)") }

        let serverAfterwards = try #require(fixture.services.store.server(withIdentifier: addedServer.id))
        #expect(!serverAfterwards.needsSignIn, "a freshly signed-in connector doesn't flip to Sign in")
        #expect(fixture.services.signInService.credentials(forServerIdentifier: addedServer.id) == newSignIn, "the new sign-in is kept as it was")
        func revokedTokens() -> [String] {
            fixture.requests.filter { $0.url?.path == "/revoke" }.compactMap { StandInSignInService.formPairs(of: $0)["token"] }
        }
        for _ in 0..<250 where !revokedTokens().contains(lateAccessToken) { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(revokedTokens().contains(lateAccessToken), "the late renewal's token is revoked")
    }

    /// Sign out, Remove or the add card's discard while a sign-in's code exchange waits on the token endpoint: the
    /// sign-in ends as cancelled, keeps nothing, and the tokens it was given are revoked.
    @Test func signingOutRemovingOrDiscardingDuringASignInKeepsNothingAndRevokesItsTokens() async throws {
        enum Ending: CaseIterable { case signOut, removeAServerThatHadATypedToken, discardTheAddCardsSignIn }
        for ending in Ending.allCases {
            let service = StandInSignInService()
            let fixture = try ConnectorSignInFixture(service: service)
            defer { fixture.cleanUp() }
            let signedInServer = try await fixture.addSignedInServer()
            let signInService = fixture.services.signInService
            let serverIdentifier: UUID
            switch ending {
            case .signOut:
                await fixture.services.signOut(serverIdentifier: signedInServer.id)
                serverIdentifier = signedInServer.id
            case .removeAServerThatHadATypedToken:
                serverIdentifier = try fixture.services.store.add(
                    name: "Typed", address: service.serverAddress, token: "typed-token", listing: signedInServer.listing
                ).id
            case .discardTheAddCardsSignIn:
                serverIdentifier = UUID()
            }
            let credentialsAccount = ConnectorSignInService.credentialsKeychainAccount(forServerIdentifier: serverIdentifier)
            func codeExchangesSent() -> Int {
                fixture.requests.filter { StandInSignInService.formPairs(of: $0)["grant_type"] == "authorization_code" }.count
            }
            let codeExchangesBefore = codeExchangesSent()

            let codeExchangeHold = StandInHold()
            service.codeExchangeHold = codeExchangeHold
            let signIn = Task { @MainActor in
                if ending == .discardTheAddCardsSignIn {
                    try await signInService.signIn(
                        serverIdentifier: serverIdentifier, serverURL: URL(string: service.serverAddress)!, keepsUntilAdd: true
                    )
                } else {
                    try await fixture.services.signIn(serverIdentifier: serverIdentifier)
                }
            }
            for _ in 0..<250 where codeExchangesSent() == codeExchangesBefore { try await Task.sleep(nanoseconds: 20_000_000) }
            #expect(codeExchangesSent() == codeExchangesBefore + 1, "the sign-in is waiting on the token endpoint (\(ending))")
            let issuedAccessToken = try #require(service.lastIssuedAccessToken)
            let issuedRefreshToken = try #require(service.lastIssuedRefreshToken)

            switch ending {
            case .signOut: await fixture.services.signOut(serverIdentifier: serverIdentifier)
            case .removeAServerThatHadATypedToken: await fixture.services.removeServer(serverIdentifier: serverIdentifier)
            case .discardTheAddCardsSignIn: await signInService.discardPendingSignIn(forServerIdentifier: serverIdentifier)
            }
            codeExchangeHold.release()
            await #expect(throws: ConnectorSignInError.cancelled) { try await signIn.value }

            #expect(fixture.secretStorage.secret(forKeychainAccount: credentialsAccount) == nil, "\(ending)")
            #expect(!signInService.isSignedIn(serverIdentifier: serverIdentifier), "\(ending)")
            #expect(!signInService.hasPendingSignIn(forServerIdentifier: serverIdentifier), "\(ending)")
            func revokedTokens() -> [String] {
                fixture.requests.filter { $0.url?.path == "/revoke" }.compactMap { StandInSignInService.formPairs(of: $0)["token"] }
            }
            for _ in 0..<250 where !revokedTokens().contains(issuedAccessToken) { try await Task.sleep(nanoseconds: 20_000_000) }
            #expect(revokedTokens().contains(issuedAccessToken), "the sign-in's access token is revoked (\(ending))")
            #expect(revokedTokens().contains(issuedRefreshToken), "the sign-in's refresh token is revoked (\(ending))")
            if ending == .signOut {
                #expect(fixture.services.store.server(withIdentifier: serverIdentifier)?.needsSignIn == true)
            }
        }
    }

    /// A revocation (whose answer isn't read) whose service never ends its answer: its body stream is ended, which
    /// stops the request, so no connection stays open.
    @Test func anAnswerThatIsntReadIsEndedInsteadOfLeftOpen() async throws {
        let exchanger = NeverEndingAnswerExchanger()
        let signInService = ConnectorSignInService(
            secretStorage: InMemoryServiceAccountSecretStorage(), exchanger: exchanger, openURLInBrowser: { _ in }, requestDeadlineSeconds: 2
        )
        let credentials = ConnectorSignInCredentials(
            resource: "https://mcp.example.com/mcp", issuer: "https://auth.example.com", tokenEndpoint: URL(string: "https://auth.example.com/token")!,
            revocationEndpoint: URL(string: "https://auth.example.com/revoke")!,
            registration: ConnectorClientRegistration(
                issuer: "https://auth.example.com", clientIdentifier: "client-1", clientSecret: nil, redirectURI: ConnectorSignInConstants.fixedRedirectURI,
                tokenEndpointAuthenticationMethod: "none", isPastedByTheUser: false
            ),
            accessToken: "access-1", refreshToken: "refresh-1", expiresAt: nil, grantedScope: nil
        )
        await signInService.revoke(credentials)
        #expect(exchanger.answered == 2, "the refresh token and the access token")
        for _ in 0..<150 where exchanger.ended < 2 { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(exchanger.ended == 2, "each answer that wasn't read is ended")
    }

    @Test func startOverDeletesALostConnectorsSignInAndPastedClientAndRevokesItsTokens() async throws {
        let fixture = try ConnectorSignInFixture()
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addSignedInServer()
        let kept = try #require(fixture.services.signInService.credentials(forServerIdentifier: addedServer.id))
        let credentialsAccount = ConnectorSignInService.credentialsKeychainAccount(forServerIdentifier: addedServer.id)
        let pastedClientAccount = ConnectorSignInService.pastedClientKeychainAccount(forServerIdentifier: addedServer.id)
        fixture.secretStorage.setSecret(#"{"clientIdentifier":"pasted"}"#, forKeychainAccount: pastedClientAccount)

        // Connectors.json can't be read any more, but still names the connector.
        let fileURL = fixture.folderURL.appendingPathComponent("Connectors.json")
        try Data(#"[{"id":"\#(addedServer.id.uuidString)","name":"Files"}]"#.utf8).write(to: fileURL)
        let reloadedServices = ConnectorServices(
            store: ConnectorStore(fileURL: fileURL, secretStorage: fixture.secretStorage), exchanger: fixture.service.exchanger, clientVersion: "9.9"
        )
        #expect(reloadedServices.store.loadProblem != nil)
        await reloadedServices.startOver()
        #expect(reloadedServices.store.loadProblem == nil)
        #expect(fixture.secretStorage.secret(forKeychainAccount: credentialsAccount) == nil)
        #expect(fixture.secretStorage.secret(forKeychainAccount: pastedClientAccount) == nil)
        let revokedTokens = fixture.requests.filter { $0.url?.path == "/revoke" }.compactMap { StandInSignInService.formPairs(of: $0)["token"] }
        #expect(revokedTokens.contains(kept.refreshToken ?? "-"), "its refresh token is revoked where the service offers that")
    }

    @Test func aCancelledAddCardsSignInIsRevokedAndNeverKept() async throws {
        let fixture = try ConnectorSignInFixture()
        defer { fixture.cleanUp() }
        let preview = try await fixture.services.previewServerSigningIn(name: "Files", address: fixture.service.serverAddress)
        #expect(fixture.secretStorage.secret(forKeychainAccount: ConnectorSignInService.credentialsKeychainAccount(forServerIdentifier: preview.serverIdentifier)) == nil,
                "nothing in the Keychain before Add")
        await fixture.services.discardSignIn(of: preview)
        #expect(fixture.requests.contains { $0.url?.path == "/revoke" })
        #expect(!fixture.services.signInService.isSignedIn(serverIdentifier: preview.serverIdentifier))
    }

    @Test func theAccessTokenGoesOnlyToTheServersOwnAddress() async throws {
        let fixture = try ConnectorSignInFixture()
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addSignedInServer()
        _ = try await fixture.services.client(for: addedServer).listTools()
        let kept = try #require(fixture.services.signInService.credentials(forServerIdentifier: addedServer.id))
        await fixture.services.signOut(serverIdentifier: addedServer.id)
        for request in fixture.requests {
            let authorization = request.value(forHTTPHeaderField: "Authorization") ?? ""
            if authorization.hasPrefix("Bearer ") {
                #expect(request.url?.host == "mcp.example.com", "a bearer token went to \(request.url?.absoluteString ?? "")")
            }
            let bodyText = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
            if bodyText.contains(kept.accessToken) {
                #expect(request.url?.path == "/revoke", "the access token reaches the service only to be revoked")
            }
        }
    }

    @Test func anExistingServerThatNeedsSignInCanSignIn() async throws {
        let fixture = try ConnectorSignInFixture()
        defer { fixture.cleanUp() }
        let addedServer = try await fixture.addSignedInServer()
        await fixture.services.signOut(serverIdentifier: addedServer.id)
        try await fixture.services.signIn(serverIdentifier: addedServer.id)
        let signedInServer = try #require(fixture.services.store.server(withIdentifier: addedServer.id))
        #expect(!signedInServer.needsSignIn)
        #expect(fixture.services.signInService.isSignedIn(serverIdentifier: addedServer.id))
        await fixture.services.removeServer(serverIdentifier: addedServer.id)
        #expect(fixture.secretStorage.secret(forKeychainAccount: ConnectorSignInService.credentialsKeychainAccount(forServerIdentifier: addedServer.id)) == nil)
    }
}
