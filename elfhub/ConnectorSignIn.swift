//
//  ConnectorSignIn.swift
//  elfhub
//
//  "Sign in with your browser" for a connector whose server asks for it
//  (Reach R8): MCP authorization (OAuth 2.1 with PKCE) as a public, native
//  app. When a server answers 401, elfhub reads where to sign in from the
//  server itself (its protected resource metadata, RFC 9728) and from that
//  authorization server's metadata (RFC 8414 / OpenID), registers itself
//  (dynamic client registration when the service offers it, else a client ID
//  the user pasted from the service's developer settings: a client ID
//  metadata document would need a web address elfhub doesn't have), opens
//  the authorization page in the user's default browser and takes the code
//  back on a one-request listener on 127.0.0.1.
//
//  Tokens (access, refresh, expiry and the registration) live only in the
//  Keychain under the connector's own account, are sent as a bearer token
//  only to the connector's own address, and go to the authorization server
//  only where the protocol needs them (the token and revocation endpoints).
//  Every address is https (http only on this Mac, for a connector on this
//  Mac); the issuer must match exactly; the state and the `iss` the browser
//  brings back must match; a token answer that isn't a Bearer token is
//  refused. Nothing here runs unless the user pressed Sign in, a token needs
//  renewing, or the user signs out.
//

import AppKit
import CryptoKit
import Foundation

// MARK: - Constants and errors

nonisolated enum ConnectorSignInConstants {
    /// A fixed port, so a client ID the user registered with this redirect URI keeps working.
    static let callbackPort: UInt16 = 47_819
    static let callbackPath = "/callback"
    static var fixedRedirectURI: String { "http://127.0.0.1:\(callbackPort)\(callbackPath)" }
    /// Renew this long before the access token's expiry.
    static let refreshMarginSeconds: TimeInterval = 60
    /// A token said to last less is taken to last a minute past the renewal margin (so a fresh one isn't renewed at
    /// once), and a connector's tokens are renewed at most once a minute, so a service can't have elfhub ask its token
    /// endpoint before every request.
    static let shortestTokenLifetimeSeconds: TimeInterval = refreshMarginSeconds + 60
    static let minimumSecondsBetweenRenewals: TimeInterval = 60
    /// The longest metadata, registration or token answer read.
    static let maximumAnswerBytes = 1_024 * 1_024
    /// The most one request may take, its whole answer included (not reset by each byte that arrives).
    static let requestDeadlineSeconds: TimeInterval = 30
    /// The most a sign-in's requests may take in all; the user's time in the browser isn't counted.
    static let signInNetworkBudgetSeconds: TimeInterval = 120
    static let browserWaitSeconds: Double = 300
}

nonisolated enum ConnectorSignInError: Error, LocalizedError, Equatable {
    case serverDidNotAskForSignIn
    case noSignInDescribed(String)
    case addressRefused(String)
    case metadataInvalid(String)
    case issuerMismatch
    case pkceNotSupported
    case needsClientIdentifier(redirectURI: String)
    case pastedClientIssuerChanged(host: String)
    case issuerNotSentBack(host: String)
    case callbackPortTaken
    case stateMismatch
    case issuerParameterMismatch
    case authorizationRefused(String)
    case tokenRefused(String)
    case notABearerToken
    case timedOut
    case cancelled
    case randomUnavailable
    case requestTimedOut(seconds: Double)
    case signInTookTooLong
    case renewalFailed(String)
    case unreachable(String)

    var errorDescription: String? {
        switch self {
        case .serverDidNotAskForSignIn:
            return String(
                localized: "this server didn't ask for a sign-in.",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case let .noSignInDescribed(detail):
            return String(
                localized: "this server asks for a sign-in but doesn't say where (\(detail)).",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case let .addressRefused(address):
            return String(
                localized: "a sign-in address isn't https (http only for a server on this Mac): \(address).",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case let .metadataInvalid(detail):
            return String(
                localized: "the service's sign-in details can't be used (\(detail)).",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case .issuerMismatch:
            return String(
                localized: "the service's sign-in details name a different issuer than the one asked for, so nothing was sent.",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case .pkceNotSupported:
            return String(
                localized: "the service doesn't offer the secure sign-in elfhub needs (PKCE with S256).",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case let .needsClientIdentifier(redirectURI):
            return String(
                localized: "this service doesn't let apps register themselves. Paste a client ID from its developer settings, registered with the redirect URI \(redirectURI).",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case let .pastedClientIssuerChanged(host):
            return String(
                localized: "this service's sign-in moved to \(host). Paste its client ID again.",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case let .issuerNotSentBack(host):
            return String(
                localized: "\(host) doesn't say which sign-in sent your browser back, so another site could pose as it (a mix-up). If you trust \(host)'s sign-in page, tick “I trust this sign-in page” and sign in again.",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case .callbackPortTaken:
            return String(
                localized: "port \(Int(ConnectorSignInConstants.callbackPort)) on this Mac is in use, and your client ID is registered with it. Close what uses it and try again.",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case .stateMismatch:
            return String(
                localized: "the browser came back from a different sign-in, so it was ignored.",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case .issuerParameterMismatch:
            return String(
                localized: "the browser came back from a different service than the one asked, so it was ignored.",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case let .authorizationRefused(detail):
            return String(
                localized: "the service didn't sign you in (\(detail)).",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case let .tokenRefused(detail):
            return String(
                localized: "the service refused the sign-in (\(detail)).",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case .notABearerToken:
            return String(
                localized: "the service sent a kind of token elfhub doesn't use (not Bearer), so it wasn't kept.",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case .timedOut:
            return String(
                localized: "the sign-in wasn't finished in the browser within 5 minutes.",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case .cancelled:
            return String(
                localized: "the sign-in was cancelled.",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case let .requestTimedOut(seconds):
            return String(
                localized: "the sign-in service didn't answer within \(max(1, Int(seconds.rounded()))) seconds.",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case .signInTookTooLong:
            return String(
                localized: "the sign-in service took too long to answer (over \(Int(ConnectorSignInConstants.signInNetworkBudgetSeconds / 60)) minutes in all), so the sign-in stopped.",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case .randomUnavailable:
            return String(
                localized: "this Mac couldn't make the random values a safe sign-in needs, so nothing was sent.",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case let .renewalFailed(detail):
            return String(
                localized: "the sign-in couldn't be renewed just now (\(detail)); try again in a moment.",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        case let .unreachable(detail):
            return String(
                localized: "the sign-in service couldn't be reached (\(detail)).",
                comment: "Settings › Connectors: why a sign-in failed, after “Not signed in: ”."
            )
        }
    }
}

// MARK: - The 401 challenge

/// The Bearer challenge's parameters from a WWW-Authenticate header (RFC 9110 auth-params).
nonisolated struct ConnectorAuthenticationChallenge: Equatable, Sendable {
    var resourceMetadataAddress: String?
    var scope: String?
    var error: String?

    static func parsed(fromHeader headerText: String?) -> ConnectorAuthenticationChallenge {
        var challenge = ConnectorAuthenticationChallenge()
        guard let headerText else { return challenge }
        // Only the Bearer challenge's parameters count (a header may list several schemes).
        guard let bearerRange = headerText.range(of: #"(?i)(^|[\s,])bearer(\s|$)"#, options: .regularExpression) else { return challenge }
        var remainingText = Substring(headerText[bearerRange.upperBound...])
        while true {
            remainingText = remainingText.drop { $0 == " " || $0 == "," || $0 == "\t" }
            guard let equalsIndex = remainingText.firstIndex(of: "=") else { break }
            let parameterName = remainingText[..<equalsIndex].trimmingCharacters(in: .whitespaces).lowercased()
            // A new scheme starts ("Basic realm=…"): its parameters aren't the Bearer challenge's.
            if parameterName.contains(" ") { break }
            remainingText = remainingText[remainingText.index(after: equalsIndex)...]
            var parameterValue = ""
            if remainingText.first == "\"" {
                remainingText = remainingText.dropFirst()
                var isEscaped = false
                var endIndex = remainingText.endIndex
                for index in remainingText.indices {
                    let character = remainingText[index]
                    if isEscaped { parameterValue.append(character); isEscaped = false; continue }
                    if character == "\\" { isEscaped = true; continue }
                    if character == "\"" { endIndex = index; break }
                    parameterValue.append(character)
                }
                remainingText = endIndex < remainingText.endIndex ? remainingText[remainingText.index(after: endIndex)...] : ""
            } else {
                let endIndex = remainingText.firstIndex(where: { $0 == "," || $0 == " " }) ?? remainingText.endIndex
                parameterValue = String(remainingText[..<endIndex])
                remainingText = remainingText[endIndex...]
            }
            switch parameterName {
            case "resource_metadata": challenge.resourceMetadataAddress = parameterValue
            case "scope": challenge.scope = parameterValue
            case "error": challenge.error = parameterValue
            default: break
            }
        }
        return challenge
    }
}

// MARK: - Addresses

nonisolated enum ConnectorSignInAddressRule {
    /// https, or http only to this Mac when the connector itself is on this Mac; never a user, password or fragment.
    static func isAllowed(_ url: URL, connectorIsOnThisMac: Bool) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.fragment == nil else { return false }
        if scheme == "https" { return true }
        return scheme == "http" && connectorIsOnThisMac && ConnectorAddressRule.isThisMac(host: host)
    }

    static func origin(of url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        let defaultPort = scheme == "https" ? 443 : 80
        let portText = url.port.map { $0 == defaultPort ? "" : ":\($0)" } ?? ""
        let shownHost = host.contains(":") ? "[\(host)]" : host
        return "\(scheme)://\(shownHost)\(portText)"
    }

    static func haveTheSameOrigin(_ firstURL: URL, _ secondURL: URL) -> Bool {
        origin(of: firstURL) == origin(of: secondURL)
    }

    /// The server's canonical URI (RFC 8707 as MCP uses it): lowercase scheme and host, no fragment, no trailing slash.
    static func canonicalResource(_ url: URL) -> String {
        var path = url.path
        while path.hasSuffix("/") { path.removeLast() }
        var canonical = origin(of: url) + path
        if let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery { canonical += "?" + query }
        return canonical
    }
}

// MARK: - Discovery

nonisolated enum ConnectorSignInDiscovery {
    /// Where the server's protected resource metadata may be: the challenge's address (only on the server's own
    /// origin), else the path-inserted well-known address, then the root one.
    static func protectedResourceMetadataAddresses(serverURL: URL, challenge: ConnectorAuthenticationChallenge) -> Result<[URL], ConnectorSignInError> {
        if let challengeAddress = challenge.resourceMetadataAddress {
            guard let challengeURL = URL(string: challengeAddress), haveSameOrigin(challengeURL, serverURL) else {
                return .failure(.noSignInDescribed("its metadata address is on another site"))
            }
            return .success([challengeURL])
        }
        let origin = ConnectorSignInAddressRule.origin(of: serverURL)
        var path = serverURL.path
        while path.hasSuffix("/") { path.removeLast() }
        var addresses: [URL] = []
        if !path.isEmpty, let pathInsertedURL = URL(string: origin + "/.well-known/oauth-protected-resource" + path) {
            addresses.append(pathInsertedURL)
        }
        if let rootURL = URL(string: origin + "/.well-known/oauth-protected-resource") { addresses.append(rootURL) }
        return .success(addresses)
    }

    /// RFC 8414 and OpenID Connect discovery, in the order MCP gives.
    static func authorizationServerMetadataAddresses(issuer: URL) -> [URL] {
        let origin = ConnectorSignInAddressRule.origin(of: issuer)
        var path = issuer.path
        while path.hasSuffix("/") { path.removeLast() }
        let addressTexts: [String]
        if path.isEmpty {
            addressTexts = [origin + "/.well-known/oauth-authorization-server", origin + "/.well-known/openid-configuration"]
        } else {
            addressTexts = [
                origin + "/.well-known/oauth-authorization-server" + path,
                origin + "/.well-known/openid-configuration" + path,
                origin + path + "/.well-known/openid-configuration",
            ]
        }
        return addressTexts.compactMap(URL.init(string:))
    }

    private static func haveSameOrigin(_ firstURL: URL, _ secondURL: URL) -> Bool {
        ConnectorSignInAddressRule.haveTheSameOrigin(firstURL, secondURL)
    }
}

/// RFC 9728 metadata, checked against the server it describes.
nonisolated struct ConnectorProtectedResourceMetadata: Sendable {
    let resource: String
    let authorizationServer: URL
    let scopesSupported: [String]

    static func validated(from jsonObject: [String: Any], serverURL: URL, connectorIsOnThisMac: Bool) -> Result<Self, ConnectorSignInError> {
        guard let resourceText = jsonObject["resource"] as? String, let resourceURL = URL(string: resourceText) else {
            return .failure(.metadataInvalid("no resource"))
        }
        // It must name exactly this server (RFC 9728 §3.3): the same canonical address, a trailing slash aside.
        guard ConnectorSignInAddressRule.canonicalResource(resourceURL) == ConnectorSignInAddressRule.canonicalResource(serverURL) else {
            return .failure(.metadataInvalid("it describes another server"))
        }
        guard let authorizationServerTexts = jsonObject["authorization_servers"] as? [String],
              let firstAuthorizationServerText = authorizationServerTexts.first,
              let authorizationServerURL = URL(string: firstAuthorizationServerText) else {
            return .failure(.noSignInDescribed("no authorization server"))
        }
        guard ConnectorSignInAddressRule.isAllowed(authorizationServerURL, connectorIsOnThisMac: connectorIsOnThisMac) else {
            return .failure(.addressRefused(firstAuthorizationServerText))
        }
        return .success(ConnectorProtectedResourceMetadata(
            resource: ConnectorSignInAddressRule.canonicalResource(resourceURL),
            authorizationServer: authorizationServerURL,
            scopesSupported: jsonObject["scopes_supported"] as? [String] ?? []
        ))
    }
}

/// RFC 8414 metadata, checked: the issuer exactly as asked, every endpoint allowed, S256 offered.
nonisolated struct ConnectorAuthorizationServerMetadata: Sendable {
    let issuer: String
    let authorizationEndpoint: URL
    let tokenEndpoint: URL
    let registrationEndpoint: URL?
    let revocationEndpoint: URL?
    let sendsIssuerInTheCallback: Bool
    let tokenEndpointAuthenticationMethods: [String]
    let scopesSupported: [String]

    static func validated(from jsonObject: [String: Any], expectedIssuer: String, connectorIsOnThisMac: Bool) -> Result<Self, ConnectorSignInError> {
        guard let issuer = jsonObject["issuer"] as? String else { return .failure(.metadataInvalid("no issuer")) }
        guard issuer == expectedIssuer else { return .failure(.issuerMismatch) }
        func endpoint(_ name: String, required: Bool) -> Result<URL?, ConnectorSignInError> {
            guard let endpointText = jsonObject[name] as? String else {
                return required ? .failure(.metadataInvalid("no \(name)")) : .success(nil)
            }
            guard let endpointURL = URL(string: endpointText),
                  ConnectorSignInAddressRule.isAllowed(endpointURL, connectorIsOnThisMac: connectorIsOnThisMac) else {
                return .failure(.addressRefused(endpointText))
            }
            return .success(endpointURL)
        }
        let challengeMethods = jsonObject["code_challenge_methods_supported"] as? [String] ?? []
        // Absent means PKCE isn't promised, so elfhub doesn't sign in there.
        guard challengeMethods.contains("S256") else { return .failure(.pkceNotSupported) }
        do {
            guard let authorizationEndpoint = try endpoint("authorization_endpoint", required: true).get(),
                  let tokenEndpoint = try endpoint("token_endpoint", required: true).get() else {
                return .failure(.metadataInvalid("missing endpoints"))
            }
            return .success(ConnectorAuthorizationServerMetadata(
                issuer: issuer,
                authorizationEndpoint: authorizationEndpoint,
                tokenEndpoint: tokenEndpoint,
                registrationEndpoint: try endpoint("registration_endpoint", required: false).get(),
                revocationEndpoint: try endpoint("revocation_endpoint", required: false).get(),
                sendsIssuerInTheCallback: jsonObject["authorization_response_iss_parameter_supported"] as? Bool ?? false,
                tokenEndpointAuthenticationMethods: jsonObject["token_endpoint_auth_methods_supported"] as? [String] ?? ["client_secret_basic"],
                scopesSupported: jsonObject["scopes_supported"] as? [String] ?? []
            ))
        } catch let signInError as ConnectorSignInError {
            return .failure(signInError)
        } catch {
            return .failure(.metadataInvalid("unreadable"))
        }
    }

    /// The scope to ask for: the challenge's, else the resource's advertised scopes, else none (and offline_access
    /// when the service offers it, for a refresh token).
    func requestedScope(challengeScope: String?, resourceScopes: [String]) -> String? {
        var scopes = (challengeScope?.split(separator: " ").map(String.init)) ?? resourceScopes
        if scopesSupported.contains("offline_access"), !scopes.isEmpty, !scopes.contains("offline_access") {
            scopes.append("offline_access")
        }
        return scopes.isEmpty ? nil : scopes.joined(separator: " ")
    }
}

// MARK: - Registration

/// How elfhub is known to the service: registered by elfhub (DCR) or a client ID the user pasted.
nonisolated struct ConnectorClientRegistration: Codable, Equatable, Sendable {
    /// The issuer it was registered with; for a pasted one, the issuer of its first successful sign-in (nil before),
    /// so a later sign-in that names another issuer asks for a fresh paste instead of sending this client ID there.
    var issuer: String?
    var clientIdentifier: String
    var clientSecret: String?
    var redirectURI: String
    /// none, client_secret_basic or client_secret_post.
    var tokenEndpointAuthenticationMethod: String
    var isPastedByTheUser: Bool
    /// A pasted client whose service doesn't send `iss` back: the user ticked "I trust this sign-in page" (kept with
    /// the client, so per server, in the Keychain).
    var trustsSignInPageWithoutIssuer: Bool? = nil
}

nonisolated enum ConnectorClientRegistrationRequest {
    static func body(redirectURI: String, scope: String?) -> [String: Any] {
        var body: [String: Any] = [
            "client_name": "elfhub",
            "redirect_uris": [redirectURI],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none",
            "application_type": "native",
        ]
        if let scope { body["scope"] = scope }
        return body
    }
}

// MARK: - PKCE, state and forms

nonisolated enum ConnectorPKCE {
    static func makeVerifier() throws -> String { try ConnectorRandomValue.urlSafe(byteCount: 32) }

    static func challenge(forVerifier verifier: String) -> String {
        ConnectorBase64URL.encoded(Data(SHA256.hash(data: Data(verifier.utf8))))
    }
}

nonisolated enum ConnectorRandomValue {
    /// Fills the bytes and returns its status (SecRandomCopyBytes; a failing stand-in in tests).
    typealias RandomBytesSource = (_ byteCount: Int, _ bytes: UnsafeMutableRawPointer) -> OSStatus

    /// Random bytes, base64url: a sign-in whose randomness couldn't be made stops rather than use zeros.
    static func urlSafe(
        byteCount: Int, randomBytesSource: RandomBytesSource = { SecRandomCopyBytes(kSecRandomDefault, $0, $1) }
    ) throws -> String {
        var randomBytes = [UInt8](repeating: 0, count: byteCount)
        let status = randomBytes.withUnsafeMutableBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.baseAddress else { return errSecAllocate }
            return randomBytesSource(byteCount, baseAddress)
        }
        guard status == errSecSuccess else { throw ConnectorSignInError.randomUnavailable }
        return ConnectorBase64URL.encoded(Data(randomBytes))
    }
}

nonisolated enum ConnectorBase64URL {
    static func encoded(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

nonisolated enum ConnectorFormEncoding {
    private static let unreservedCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreservedCharacters) ?? text
    }

    static func body(_ pairs: [(String, String)]) -> Data {
        Data(pairs.map { encoded($0.0) + "=" + encoded($0.1) }.joined(separator: "&").utf8)
    }
}

/// One sign-in's authorization request and the checks on the browser's return.
nonisolated struct ConnectorAuthorizationRequest: Sendable {
    let metadata: ConnectorAuthorizationServerMetadata
    let registration: ConnectorClientRegistration
    let resource: String
    let scope: String?
    let state: String
    let codeVerifier: String

    var authorizationURL: URL {
        var components = URLComponents(url: metadata.authorizationEndpoint, resolvingAgainstBaseURL: false)!
        var queryItems = components.queryItems ?? []
        queryItems += [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: registration.clientIdentifier),
            URLQueryItem(name: "redirect_uri", value: registration.redirectURI),
            URLQueryItem(name: "code_challenge", value: ConnectorPKCE.challenge(forVerifier: codeVerifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "resource", value: resource),
        ]
        if let scope { queryItems.append(URLQueryItem(name: "scope", value: scope)) }
        components.percentEncodedQuery = queryItems
            .map { ConnectorFormEncoding.encoded($0.name) + "=" + ConnectorFormEncoding.encoded($0.value ?? "") }
            .joined(separator: "&")
        return components.url!
    }

    /// The code from the browser's return: its state first, then its issuer (RFC 9207), and only then an error.
    func validatedAuthorizationCode(from queryItems: [URLQueryItem]) -> Result<String, ConnectorSignInError> {
        func value(_ name: String) -> String? { queryItems.first { $0.name == name }?.value }
        guard value("state") == state else { return .failure(.stateMismatch) }
        if let returnedIssuer = value("iss") {
            guard returnedIssuer == metadata.issuer else { return .failure(.issuerParameterMismatch) }
        } else if metadata.sendsIssuerInTheCallback {
            return .failure(.issuerParameterMismatch)
        }
        if let errorCode = value("error") {
            let description = value("error_description").map { ": " + ConnectorText.singleLine($0, maximumLength: 160) } ?? ""
            return .failure(.authorizationRefused(ConnectorText.singleLine(errorCode, maximumLength: 60) + description))
        }
        guard let code = value("code"), !code.isEmpty else { return .failure(.authorizationRefused("no code")) }
        return .success(code)
    }
}

/// Token endpoint and revocation requests, with the client's own authentication.
nonisolated enum ConnectorTokenRequest {
    static func make(endpoint: URL, pairs: [(String, String)], registration: ConnectorClientRegistration) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.httpShouldHandleCookies = false
        request.timeoutInterval = ConnectorSignInConstants.requestDeadlineSeconds
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var allPairs = pairs
        if registration.tokenEndpointAuthenticationMethod == "client_secret_basic", let clientSecret = registration.clientSecret {
            let credentials = ConnectorFormEncoding.encoded(registration.clientIdentifier) + ":" + ConnectorFormEncoding.encoded(clientSecret)
            request.setValue("Basic " + Data(credentials.utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        } else {
            allPairs.append(("client_id", registration.clientIdentifier))
            if let clientSecret = registration.clientSecret { allPairs.append(("client_secret", clientSecret)) }
        }
        request.httpBody = ConnectorFormEncoding.body(allPairs)
        return request
    }

    static func codeExchangePairs(code: String, authorizationRequest: ConnectorAuthorizationRequest) -> [(String, String)] {
        [
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", authorizationRequest.registration.redirectURI),
            ("code_verifier", authorizationRequest.codeVerifier),
            ("resource", authorizationRequest.resource),
        ]
    }

    static func refreshPairs(refreshToken: String, resource: String) -> [(String, String)] {
        [("grant_type", "refresh_token"), ("refresh_token", refreshToken), ("resource", resource)]
    }

    /// A refresh the service will never accept again: sign in again.
    static func isTerminalRefreshError(_ errorCode: String?) -> Bool {
        ["invalid_grant", "invalid_client", "unauthorized_client"].contains(errorCode ?? "")
    }
}

/// A token endpoint's answer, kept only when it's a Bearer token.
nonisolated struct ConnectorTokenAnswer: Sendable {
    let accessToken: String
    let refreshToken: String?
    let expiresInSeconds: Double?
    let scope: String?

    static func validated(from jsonObject: [String: Any]) -> Result<Self, ConnectorSignInError> {
        guard let accessToken = jsonObject["access_token"] as? String, !accessToken.isEmpty else {
            return .failure(.tokenRefused("no access token"))
        }
        guard (jsonObject["token_type"] as? String)?.lowercased() == "bearer" else { return .failure(.notABearerToken) }
        return .success(ConnectorTokenAnswer(
            accessToken: accessToken,
            refreshToken: jsonObject["refresh_token"] as? String,
            expiresInSeconds: (jsonObject["expires_in"] as? NSNumber)?.doubleValue,
            scope: jsonObject["scope"] as? String
        ))
    }
}

/// What a signed-in connector keeps, as one Keychain item (`connector-oauth-<id>`).
nonisolated struct ConnectorSignInCredentials: Codable, Equatable, Sendable {
    var resource: String
    var issuer: String
    var tokenEndpoint: URL
    var revocationEndpoint: URL?
    var registration: ConnectorClientRegistration
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?
    var grantedScope: String?

    func needsRenewal(now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) < ConnectorSignInConstants.refreshMarginSeconds
    }

    mutating func apply(_ tokenAnswer: ConnectorTokenAnswer, now: Date = Date()) {
        accessToken = tokenAnswer.accessToken
        // A refresh answer without a new refresh token keeps the old one.
        if let newRefreshToken = tokenAnswer.refreshToken { refreshToken = newRefreshToken }
        expiresAt = tokenAnswer.expiresInSeconds.map { now.addingTimeInterval(max($0, ConnectorSignInConstants.shortestTokenLifetimeSeconds)) }
        if let scope = tokenAnswer.scope { grantedScope = scope }
    }
}

/// The bearer token a connector's HTTP transport sends, and one renewal after a 401.
nonisolated struct ConnectorBearerTokenSource: Sendable {
    let currentToken: @Sendable () async throws -> String?
    /// After a 401 to `refusedToken`: a new token to retry with once, or nil (the 401 stands).
    let renewedToken: @Sendable (_ refusedToken: String?) async throws -> String?

    static func fixed(_ token: String?) -> ConnectorBearerTokenSource {
        let trimmedToken = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let keptToken = trimmedToken?.isEmpty == false ? trimmedToken : nil
        return ConnectorBearerTokenSource(currentToken: { keptToken }, renewedToken: { _ in nil })
    }
}

// MARK: - The sign-in flow and the kept tokens

/// Signs a connector in, keeps its tokens in the Keychain, renews them and signs out. Everything it sends goes
/// through the connectors' own exchanger (redirects refused; the unit-test host's refuses everything).
@MainActor
final class ConnectorSignInService {
    private let secretStorage: ServiceAccountSecretStorage
    private let exchanger: ConnectorHTTPExchanging
    private let openURLInBrowser: @MainActor (URL) -> Void
    private let browserWaitSeconds: Double
    private let requestDeadlineSeconds: Double
    private let networkBudgetSeconds: Double
    /// The time (the real clock; a test's stand-in).
    private let now: () -> Date
    /// When each connector's last renewal started, for the once-a-minute rule.
    private var lastRenewalStartByServerIdentifier: [UUID: Date] = [:]
    /// Sign-ins finished on an add card before Add: in memory only, kept in the Keychain on Add.
    private var pendingCredentialsByServerIdentifier: [UUID: ConnectorSignInCredentials] = [:]
    /// One renewal at a time per connector.
    private var renewalTasksByServerIdentifier: [UUID: Task<ConnectorSignInCredentials, Error>] = [:]
    /// Bumped by every sign-in kept, sign out and forget: a renewal or sign-in that started before one of them keeps
    /// nothing.
    private var signInGenerationByServerIdentifier: [UUID: Int] = [:]

    init(
        secretStorage: ServiceAccountSecretStorage,
        exchanger: ConnectorHTTPExchanging,
        openURLInBrowser: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) },
        browserWaitSeconds: Double = ConnectorSignInConstants.browserWaitSeconds,
        requestDeadlineSeconds: Double = ConnectorSignInConstants.requestDeadlineSeconds,
        networkBudgetSeconds: Double = ConnectorSignInConstants.signInNetworkBudgetSeconds,
        now: @escaping () -> Date = { Date() }
    ) {
        self.secretStorage = secretStorage
        self.exchanger = exchanger
        self.openURLInBrowser = openURLInBrowser
        self.browserWaitSeconds = browserWaitSeconds
        self.requestDeadlineSeconds = requestDeadlineSeconds
        self.networkBudgetSeconds = networkBudgetSeconds
        self.now = now
    }

    static func credentialsKeychainAccount(forServerIdentifier serverIdentifier: UUID) -> String {
        "connector-oauth-" + serverIdentifier.uuidString
    }

    static func pastedClientKeychainAccount(forServerIdentifier serverIdentifier: UUID) -> String {
        "connector-oauth-client-" + serverIdentifier.uuidString
    }

    // MARK: Kept credentials

    func credentials(forServerIdentifier serverIdentifier: UUID) -> ConnectorSignInCredentials? {
        if let pendingCredentials = pendingCredentialsByServerIdentifier[serverIdentifier] { return pendingCredentials }
        guard let storedText = secretStorage.secret(forKeychainAccount: Self.credentialsKeychainAccount(forServerIdentifier: serverIdentifier)) else {
            return nil
        }
        return try? JSONDecoder().decode(ConnectorSignInCredentials.self, from: Data(storedText.utf8))
    }

    func isSignedIn(serverIdentifier: UUID) -> Bool {
        credentials(forServerIdentifier: serverIdentifier) != nil
    }

    private func keep(_ credentials: ConnectorSignInCredentials, forServerIdentifier serverIdentifier: UUID) {
        if pendingCredentialsByServerIdentifier[serverIdentifier] != nil {
            pendingCredentialsByServerIdentifier[serverIdentifier] = credentials
            return
        }
        guard let encodedCredentials = try? JSONEncoder().encode(credentials) else { return }
        secretStorage.setSecret(
            String(decoding: encodedCredentials, as: UTF8.self),
            forKeychainAccount: Self.credentialsKeychainAccount(forServerIdentifier: serverIdentifier)
        )
    }

    /// The user pressed Add: a sign-in made on the add card goes into the Keychain.
    func commitPendingSignIn(forServerIdentifier serverIdentifier: UUID) {
        guard let pendingCredentials = pendingCredentialsByServerIdentifier.removeValue(forKey: serverIdentifier) else { return }
        keep(pendingCredentials, forServerIdentifier: serverIdentifier)
        if pendingCredentials.registration.isPastedByTheUser { keepPastedClient(pendingCredentials.registration, forServerIdentifier: serverIdentifier) }
    }

    func hasPendingSignIn(forServerIdentifier serverIdentifier: UUID) -> Bool {
        pendingCredentialsByServerIdentifier[serverIdentifier] != nil
    }

    private func keepPastedClient(_ registration: ConnectorClientRegistration, forServerIdentifier serverIdentifier: UUID) {
        guard let encodedRegistration = try? JSONEncoder().encode(registration) else { return }
        secretStorage.setSecret(
            String(decoding: encodedRegistration, as: UTF8.self),
            forKeychainAccount: Self.pastedClientKeychainAccount(forServerIdentifier: serverIdentifier)
        )
    }

    func pastedClient(forServerIdentifier serverIdentifier: UUID) -> ConnectorClientRegistration? {
        guard let storedText = secretStorage.secret(forKeychainAccount: Self.pastedClientKeychainAccount(forServerIdentifier: serverIdentifier)) else {
            return nil
        }
        return try? JSONDecoder().decode(ConnectorClientRegistration.self, from: Data(storedText.utf8))
    }

    /// The token source a connector's transport uses: the kept access token (renewed shortly before it expires), and
    /// one renewal after a 401.
    func tokenSource(forServerIdentifier serverIdentifier: UUID) -> ConnectorBearerTokenSource {
        ConnectorBearerTokenSource(
            currentToken: { [weak self] in
                guard let self else { return nil }
                return try await self.currentAccessToken(forServerIdentifier: serverIdentifier)
            },
            renewedToken: { [weak self] refusedToken in
                guard let self else { return nil }
                return try await self.renewedAccessToken(forServerIdentifier: serverIdentifier, afterRefusing: refusedToken)
            }
        )
    }

    func currentAccessToken(forServerIdentifier serverIdentifier: UUID) async throws -> String? {
        guard let keptCredentials = credentials(forServerIdentifier: serverIdentifier) else { return nil }
        guard keptCredentials.needsRenewal(now: now()), keptCredentials.refreshToken != nil else { return keptCredentials.accessToken }
        if let runningRenewal = renewalTasksByServerIdentifier[serverIdentifier] { return try await runningRenewal.value.accessToken }
        // Renewed less than a minute ago: the token kept is used (a 401 then says so).
        guard !wasRenewedWithinTheLastMinute(serverIdentifier: serverIdentifier) else { return keptCredentials.accessToken }
        return try await renew(serverIdentifier: serverIdentifier).accessToken
    }

    func renewedAccessToken(forServerIdentifier serverIdentifier: UUID, afterRefusing refusedToken: String?) async throws -> String? {
        guard let keptCredentials = credentials(forServerIdentifier: serverIdentifier) else { return nil }
        // Another request already renewed it: use the new one.
        if keptCredentials.accessToken != refusedToken { return keptCredentials.accessToken }
        guard keptCredentials.refreshToken != nil else { return nil }
        if let runningRenewal = renewalTasksByServerIdentifier[serverIdentifier] { return try await runningRenewal.value.accessToken }
        guard !wasRenewedWithinTheLastMinute(serverIdentifier: serverIdentifier) else {
            // Temporary: the call fails for now (not "needs sign-in"), and the next one after the minute may renew.
            throw ConnectorSignInError.renewalFailed("it was renewed less than a minute ago")
        }
        return try await renew(serverIdentifier: serverIdentifier).accessToken
    }

    private func wasRenewedWithinTheLastMinute(serverIdentifier: UUID) -> Bool {
        guard let lastRenewalStart = lastRenewalStartByServerIdentifier[serverIdentifier] else { return false }
        return now().timeIntervalSince(lastRenewalStart) < ConnectorSignInConstants.minimumSecondsBetweenRenewals
    }

    private func renew(serverIdentifier: UUID) async throws -> ConnectorSignInCredentials {
        if let runningRenewal = renewalTasksByServerIdentifier[serverIdentifier] { return try await runningRenewal.value }
        lastRenewalStartByServerIdentifier[serverIdentifier] = now()
        let renewalTask = Task { @MainActor in try await self.performRenewal(serverIdentifier: serverIdentifier) }
        renewalTasksByServerIdentifier[serverIdentifier] = renewalTask
        defer {
            // A sign out may have let go of it already, and a newer renewal may have taken its place.
            if renewalTasksByServerIdentifier[serverIdentifier] == renewalTask { renewalTasksByServerIdentifier[serverIdentifier] = nil }
        }
        return try await renewalTask.value
    }

    private func signInGeneration(ofServerIdentifier serverIdentifier: UUID) -> Int {
        signInGenerationByServerIdentifier[serverIdentifier] ?? 0
    }

    /// A sign-in was kept, or the user signed out or removed the connector: any renewal under way is now stale.
    private func startNewSignInGeneration(forServerIdentifier serverIdentifier: UUID) {
        signInGenerationByServerIdentifier[serverIdentifier] = signInGeneration(ofServerIdentifier: serverIdentifier) + 1
        renewalTasksByServerIdentifier[serverIdentifier] = nil
        lastRenewalStartByServerIdentifier[serverIdentifier] = nil
    }

    private func performRenewal(serverIdentifier: UUID) async throws -> ConnectorSignInCredentials {
        guard var keptCredentials = credentials(forServerIdentifier: serverIdentifier), let refreshToken = keptCredentials.refreshToken else {
            throw ConnectorError.needsSignIn(resourceMetadataAddress: nil)
        }
        let generationAtStart = signInGeneration(ofServerIdentifier: serverIdentifier)
        let refreshRequest = ConnectorTokenRequest.make(
            endpoint: keptCredentials.tokenEndpoint,
            pairs: ConnectorTokenRequest.refreshPairs(refreshToken: refreshToken, resource: keptCredentials.resource),
            registration: keptCredentials.registration
        )
        let (statusCode, answerObject) = try await jsonExchange(refreshRequest, budget: nil, failure: { ConnectorSignInError.renewalFailed($0) })
        let isStillTheSameSignIn = signInGeneration(ofServerIdentifier: serverIdentifier) == generationAtStart
        guard (200..<300).contains(statusCode) else {
            guard isStillTheSameSignIn else { return try currentCredentialsAfterAStaleRenewal(serverIdentifier: serverIdentifier) }
            if ConnectorTokenRequest.isTerminalRefreshError(answerObject["error"] as? String) {
                // The service won't renew it again: forget it, so the connector shows "needs sign-in".
                forgetCredentials(forServerIdentifier: serverIdentifier)
                throw ConnectorError.needsSignIn(resourceMetadataAddress: nil)
            }
            throw ConnectorSignInError.renewalFailed("HTTP \(statusCode)")
        }
        let tokenAnswer = try ConnectorTokenAnswer.validated(from: answerObject).get()
        keptCredentials.apply(tokenAnswer, now: now())
        guard isStillTheSameSignIn else {
            // The user signed out, removed the connector or signed in again while this answer was on its way: the
            // tokens it brought are never kept, and the service is asked to revoke them (nobody waits for that).
            revokeInTheBackground(keptCredentials)
            return try currentCredentialsAfterAStaleRenewal(serverIdentifier: serverIdentifier)
        }
        keep(keptCredentials, forServerIdentifier: serverIdentifier)
        return keptCredentials
    }

    /// A renewal answered after a sign out, Remove or new sign-in: the connector's sign-in as it is now, when it has
    /// one, else cancelled — never "needs sign-in", which would turn a freshly signed-in connector back to "Sign in".
    private func currentCredentialsAfterAStaleRenewal(serverIdentifier: UUID) throws -> ConnectorSignInCredentials {
        guard let currentCredentials = credentials(forServerIdentifier: serverIdentifier) else { throw ConnectorSignInError.cancelled }
        return currentCredentials
    }

    private func forgetCredentials(forServerIdentifier serverIdentifier: UUID) {
        pendingCredentialsByServerIdentifier[serverIdentifier] = nil
        secretStorage.setSecret(nil, forKeychainAccount: Self.credentialsKeychainAccount(forServerIdentifier: serverIdentifier))
    }

    /// Sign out: the service is asked to revoke the tokens (when it offers that), then they're deleted. A client ID
    /// the user pasted stays until the connector is removed; one elfhub registered goes with the tokens.
    func signOut(serverIdentifier: UUID) async {
        startNewSignInGeneration(forServerIdentifier: serverIdentifier)
        guard let keptCredentials = credentials(forServerIdentifier: serverIdentifier) else { return }
        forgetCredentials(forServerIdentifier: serverIdentifier)
        await revoke(keptCredentials)
    }

    /// The connector was removed: tokens revoked and deleted, a pasted client ID too.
    func forgetEverything(serverIdentifier: UUID) async {
        startNewSignInGeneration(forServerIdentifier: serverIdentifier)
        secretStorage.setSecret(nil, forKeychainAccount: Self.pastedClientKeychainAccount(forServerIdentifier: serverIdentifier))
        await signOut(serverIdentifier: serverIdentifier)
    }

    /// Start over: the sign-in and a pasted client ID are deleted now; the caller revokes the returned tokens.
    func forgetWithoutRevoking(serverIdentifier: UUID) -> ConnectorSignInCredentials? {
        startNewSignInGeneration(forServerIdentifier: serverIdentifier)
        let keptCredentials = credentials(forServerIdentifier: serverIdentifier)
        forgetCredentials(forServerIdentifier: serverIdentifier)
        secretStorage.setSecret(nil, forKeychainAccount: Self.pastedClientKeychainAccount(forServerIdentifier: serverIdentifier))
        return keptCredentials
    }

    /// An add card was cancelled after its sign-in: nothing was kept, and the tokens are revoked.
    func discardPendingSignIn(forServerIdentifier serverIdentifier: UUID) async {
        startNewSignInGeneration(forServerIdentifier: serverIdentifier)
        guard let pendingCredentials = pendingCredentialsByServerIdentifier.removeValue(forKey: serverIdentifier) else { return }
        await revoke(pendingCredentials)
    }

    /// Revokes tokens nobody keeps, in a task of its own that nobody waits for (best effort).
    private func revokeInTheBackground(_ credentials: ConnectorSignInCredentials) {
        Task.detached { [self] in await self.revoke(credentials) }
    }

    /// Asks the service to revoke the refresh and access tokens, when it has a revocation endpoint (best effort).
    func revoke(_ credentials: ConnectorSignInCredentials) async {
        guard let revocationEndpoint = credentials.revocationEndpoint else { return }
        var tokensToRevoke: [(String, String)] = []
        if let refreshToken = credentials.refreshToken { tokensToRevoke.append((refreshToken, "refresh_token")) }
        tokensToRevoke.append((credentials.accessToken, "access_token"))
        for (token, tokenTypeHint) in tokensToRevoke {
            let revocationRequest = ConnectorTokenRequest.make(
                endpoint: revocationEndpoint, pairs: [("token", token), ("token_type_hint", tokenTypeHint)], registration: credentials.registration
            )
            _ = try? await timedExchange(revocationRequest, readsBody: false, budget: nil, failure: { ConnectorSignInError.unreachable($0) })
        }
    }

    // MARK: Signing in

    /// The whole sign-in, after the user pressed "Sign in with your browser". `keepsUntilAdd`: an add card's sign-in,
    /// kept in memory until Add. `pastedClientIdentifier`: from the service's developer settings, when it has no
    /// self-registration.
    /// `trustsSignInPage`: the user ticked "I trust this sign-in page" for a pasted client whose service doesn't send
    /// its issuer back.
    func signIn(
        serverIdentifier: UUID, serverURL: URL, keepsUntilAdd: Bool,
        pastedClientIdentifier: String? = nil, pastedClientSecret: String? = nil, trustsSignInPage: Bool = false
    ) async throws {
        // A sign out, Remove or the add card's discard while this sign-in is under way makes it keep nothing.
        let generationAtStart = signInGeneration(ofServerIdentifier: serverIdentifier)
        let connectorIsOnThisMac = ConnectorAddressRule.isThisMac(host: serverURL.host ?? "")
        let networkBudget = ConnectorSignInNetworkBudget(totalSeconds: networkBudgetSeconds)
        let challenge = try await askForChallenge(serverURL: serverURL, budget: networkBudget)
        let resourceMetadata = try await protectedResourceMetadata(
            serverURL: serverURL, challenge: challenge, connectorIsOnThisMac: connectorIsOnThisMac, budget: networkBudget
        )
        let issuerText = resourceMetadata.authorizationServer.absoluteString
        let serverMetadata = try await authorizationServerMetadata(issuerText: issuerText, connectorIsOnThisMac: connectorIsOnThisMac, budget: networkBudget)
        let scope = serverMetadata.requestedScope(challengeScope: challenge.scope, resourceScopes: resourceMetadata.scopesSupported)

        let trimmedPastedIdentifier = pastedClientIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        let freshlyPastedClient: ConnectorClientRegistration? = trimmedPastedIdentifier.flatMap { pastedIdentifier in
            guard !pastedIdentifier.isEmpty else { return nil }
            let trimmedSecret = pastedClientSecret?.trimmingCharacters(in: .whitespacesAndNewlines)
            let keptSecret = trimmedSecret?.isEmpty == false ? trimmedSecret : nil
            let authenticationMethod = keptSecret == nil ? "none"
                : (serverMetadata.tokenEndpointAuthenticationMethods.contains("client_secret_basic") ? "client_secret_basic" : "client_secret_post")
            return ConnectorClientRegistration(
                issuer: nil, clientIdentifier: pastedIdentifier, clientSecret: keptSecret,
                redirectURI: ConnectorSignInConstants.fixedRedirectURI, tokenEndpointAuthenticationMethod: authenticationMethod, isPastedByTheUser: true
            )
        }
        var pastedClient = freshlyPastedClient
        if pastedClient == nil, let keptPastedClient = self.pastedClient(forServerIdentifier: serverIdentifier) {
            // A client ID is registered with one service: one whose sign-in moved elsewhere is never sent there.
            if let keptIssuer = keptPastedClient.issuer, keptIssuer != serverMetadata.issuer {
                throw ConnectorSignInError.pastedClientIssuerChanged(host: Self.hostText(ofIssuer: serverMetadata.issuer))
            }
            pastedClient = keptPastedClient
        }
        if trustsSignInPage { pastedClient?.trustsSignInPageWithoutIssuer = true }
        guard pastedClient != nil || serverMetadata.registrationEndpoint != nil else {
            throw ConnectorSignInError.needsClientIdentifier(redirectURI: ConnectorSignInConstants.fixedRedirectURI)
        }
        // A pasted client comes back on the fixed port, where any sign-in using that client ID could land: the return
        // must say which service sent it (RFC 9207 `iss`, promised by the metadata), unless the user trusts the page.
        if let pastedClient, !serverMetadata.sendsIssuerInTheCallback, pastedClient.trustsSignInPageWithoutIssuer != true {
            throw ConnectorSignInError.issuerNotSentBack(host: Self.hostText(ofIssuer: serverMetadata.issuer))
        }

        // The state exists before anything listens, so the listener refuses every return until it's this one.
        let state = try ConnectorRandomValue.urlSafe(byteCount: 24)
        let codeVerifier = try ConnectorPKCE.makeVerifier()
        let callbackListener: LoopbackOAuthCallbackListener
        do {
            callbackListener = try await LoopbackOAuthCallbackListener.start(
                preferredPort: ConnectorSignInConstants.callbackPort, callbackPath: ConnectorSignInConstants.callbackPath, expectedState: state
            )
        } catch {
            throw ConnectorSignInError.callbackPortTaken
        }
        defer { callbackListener.stop() }
        let registration: ConnectorClientRegistration
        if let pastedClient {
            // A pasted client ID is registered with the fixed address only.
            guard callbackListener.redirectURI == pastedClient.redirectURI else { throw ConnectorSignInError.callbackPortTaken }
            registration = pastedClient
        } else {
            registration = try await registerClient(
                serverMetadata: serverMetadata, redirectURI: callbackListener.redirectURI, scope: scope, serverIdentifier: serverIdentifier,
                budget: networkBudget
            )
        }

        let authorizationRequest = ConnectorAuthorizationRequest(
            metadata: serverMetadata, registration: registration, resource: resourceMetadata.resource, scope: scope,
            state: state, codeVerifier: codeVerifier
        )
        openURLInBrowser(authorizationRequest.authorizationURL)
        let callbackQueryItems: [URLQueryItem]
        do {
            callbackQueryItems = try await callbackListener.waitForCallback(timeoutInSeconds: browserWaitSeconds)
        } catch ChatGPTPlanSignInError.signInTimedOut {
            throw ConnectorSignInError.timedOut
        } catch is CancellationError {
            throw ConnectorSignInError.cancelled
        } catch {
            throw ConnectorSignInError.unreachable("the browser's return couldn't be read")
        }
        guard signInGeneration(ofServerIdentifier: serverIdentifier) == generationAtStart else { throw ConnectorSignInError.cancelled }
        let code = try authorizationRequest.validatedAuthorizationCode(from: callbackQueryItems).get()

        let codeExchangeRequest = ConnectorTokenRequest.make(
            endpoint: serverMetadata.tokenEndpoint,
            pairs: ConnectorTokenRequest.codeExchangePairs(code: code, authorizationRequest: authorizationRequest),
            registration: registration
        )
        let (statusCode, answerObject) = try await jsonExchange(codeExchangeRequest, budget: networkBudget, failure: { ConnectorSignInError.unreachable($0) })
        guard (200..<300).contains(statusCode) else {
            let errorCode = (answerObject["error"] as? String).map { ConnectorText.singleLine($0, maximumLength: 60) } ?? "HTTP \(statusCode)"
            throw ConnectorSignInError.tokenRefused(errorCode)
        }
        let tokenAnswer = try ConnectorTokenAnswer.validated(from: answerObject).get()
        var keptRegistration = registration
        // A pasted client is tied to the issuer of its first successful sign-in.
        if keptRegistration.isPastedByTheUser && keptRegistration.issuer == nil { keptRegistration.issuer = serverMetadata.issuer }
        var signedInCredentials = ConnectorSignInCredentials(
            resource: resourceMetadata.resource, issuer: serverMetadata.issuer, tokenEndpoint: serverMetadata.tokenEndpoint,
            revocationEndpoint: serverMetadata.revocationEndpoint, registration: keptRegistration, accessToken: tokenAnswer.accessToken,
            refreshToken: nil, expiresAt: nil, grantedScope: scope
        )
        signedInCredentials.apply(tokenAnswer, now: now())
        guard signInGeneration(ofServerIdentifier: serverIdentifier) == generationAtStart else {
            // The user signed out, removed the connector or cancelled its add card while the tokens were on their way:
            // nothing is kept, and the service is asked to revoke them without making the user wait for it.
            revokeInTheBackground(signedInCredentials)
            throw ConnectorSignInError.cancelled
        }
        startNewSignInGeneration(forServerIdentifier: serverIdentifier)
        if keepsUntilAdd {
            pendingCredentialsByServerIdentifier[serverIdentifier] = signedInCredentials
        } else {
            pendingCredentialsByServerIdentifier[serverIdentifier] = nil
            keep(signedInCredentials, forServerIdentifier: serverIdentifier)
            if keptRegistration.isPastedByTheUser { keepPastedClient(keptRegistration, forServerIdentifier: serverIdentifier) }
        }
    }

    private static func hostText(ofIssuer issuer: String) -> String {
        URL(string: issuer)?.host ?? issuer
    }

    /// An unauthenticated request to the server for its 401 and challenge (where to sign in, which scope).
    private func askForChallenge(serverURL: URL, budget: ConnectorSignInNetworkBudget) async throws -> ConnectorAuthenticationChallenge {
        var probeRequest = URLRequest(url: serverURL)
        probeRequest.httpMethod = "POST"
        probeRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        probeRequest.httpShouldHandleCookies = false
        probeRequest.timeoutInterval = ConnectorSignInConstants.requestDeadlineSeconds
        probeRequest.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        probeRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        probeRequest.setValue(ConnectorProtocolVersions.modern, forHTTPHeaderField: "MCP-Protocol-Version")
        probeRequest.setValue("tools/list", forHTTPHeaderField: "Mcp-Method")
        let probeBody: [String: Any] = [
            "jsonrpc": "2.0", "id": 1, "method": "tools/list",
            "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": ConnectorProtocolVersions.modern]],
        ]
        probeRequest.httpBody = try? JSONSerialization.data(withJSONObject: probeBody, options: [.sortedKeys])
        let probeAnswer = try await timedExchange(probeRequest, readsBody: false, budget: budget, failure: { ConnectorSignInError.unreachable($0) })
        guard probeAnswer.statusCode == 401 else { throw ConnectorSignInError.serverDidNotAskForSignIn }
        return ConnectorAuthenticationChallenge.parsed(fromHeader: probeAnswer.headerFields["www-authenticate"])
    }

    private func protectedResourceMetadata(
        serverURL: URL, challenge: ConnectorAuthenticationChallenge, connectorIsOnThisMac: Bool, budget: ConnectorSignInNetworkBudget
    ) async throws -> ConnectorProtectedResourceMetadata {
        let candidateAddresses = try ConnectorSignInDiscovery.protectedResourceMetadataAddresses(serverURL: serverURL, challenge: challenge).get()
        for candidateAddress in candidateAddresses {
            guard let metadataObject = try await metadataDocument(at: candidateAddress, budget: budget) else { continue }
            return try ConnectorProtectedResourceMetadata.validated(
                from: metadataObject, serverURL: serverURL, connectorIsOnThisMac: connectorIsOnThisMac
            ).get()
        }
        throw ConnectorSignInError.noSignInDescribed("no protected resource metadata")
    }

    private func authorizationServerMetadata(
        issuerText: String, connectorIsOnThisMac: Bool, budget: ConnectorSignInNetworkBudget
    ) async throws -> ConnectorAuthorizationServerMetadata {
        guard let issuerURL = URL(string: issuerText) else { throw ConnectorSignInError.metadataInvalid("issuer address") }
        for candidateAddress in ConnectorSignInDiscovery.authorizationServerMetadataAddresses(issuer: issuerURL) {
            guard let metadataObject = try await metadataDocument(at: candidateAddress, budget: budget) else { continue }
            return try ConnectorAuthorizationServerMetadata.validated(
                from: metadataObject, expectedIssuer: issuerText, connectorIsOnThisMac: connectorIsOnThisMac
            ).get()
        }
        throw ConnectorSignInError.noSignInDescribed("no authorization server metadata")
    }

    /// A metadata document, or nil when that address has none (any non-200).
    private func metadataDocument(at address: URL, budget: ConnectorSignInNetworkBudget) async throws -> [String: Any]? {
        var metadataRequest = URLRequest(url: address)
        metadataRequest.httpMethod = "GET"
        metadataRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        metadataRequest.httpShouldHandleCookies = false
        metadataRequest.timeoutInterval = ConnectorSignInConstants.requestDeadlineSeconds
        metadataRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        let (statusCode, metadataObject) = try await jsonExchange(metadataRequest, budget: budget, failure: { ConnectorSignInError.unreachable($0) })
        return statusCode == 200 ? metadataObject : nil
    }

    /// Registers elfhub with the service (RFC 7591), or reuses this connector's earlier registration with the same
    /// issuer and redirect address.
    private func registerClient(
        serverMetadata: ConnectorAuthorizationServerMetadata, redirectURI: String, scope: String?, serverIdentifier: UUID,
        budget: ConnectorSignInNetworkBudget
    ) async throws -> ConnectorClientRegistration {
        if let earlierRegistration = credentials(forServerIdentifier: serverIdentifier)?.registration,
           !earlierRegistration.isPastedByTheUser, earlierRegistration.issuer == serverMetadata.issuer, earlierRegistration.redirectURI == redirectURI {
            return earlierRegistration
        }
        guard let registrationEndpoint = serverMetadata.registrationEndpoint else {
            throw ConnectorSignInError.needsClientIdentifier(redirectURI: ConnectorSignInConstants.fixedRedirectURI)
        }
        var registrationRequest = URLRequest(url: registrationEndpoint)
        registrationRequest.httpMethod = "POST"
        registrationRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        registrationRequest.httpShouldHandleCookies = false
        registrationRequest.timeoutInterval = ConnectorSignInConstants.requestDeadlineSeconds
        registrationRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        registrationRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        registrationRequest.httpBody = try? JSONSerialization.data(
            withJSONObject: ConnectorClientRegistrationRequest.body(redirectURI: redirectURI, scope: scope), options: [.sortedKeys, .withoutEscapingSlashes]
        )
        let (statusCode, answerObject) = try await jsonExchange(registrationRequest, budget: budget, failure: { ConnectorSignInError.unreachable($0) })
        guard (200..<300).contains(statusCode), let clientIdentifier = answerObject["client_id"] as? String, !clientIdentifier.isEmpty else {
            throw ConnectorSignInError.needsClientIdentifier(redirectURI: ConnectorSignInConstants.fixedRedirectURI)
        }
        let clientSecret = answerObject["client_secret"] as? String
        let authenticationMethod = answerObject["token_endpoint_auth_method"] as? String ?? (clientSecret == nil ? "none" : "client_secret_basic")
        return ConnectorClientRegistration(
            issuer: serverMetadata.issuer, clientIdentifier: clientIdentifier, clientSecret: clientSecret,
            redirectURI: redirectURI, tokenEndpointAuthenticationMethod: authenticationMethod, isPastedByTheUser: false
        )
    }

    /// One request and its JSON object answer (at most 1 MB; an empty object when the body isn't one), within its
    /// deadline (and the sign-in's budget, when there is one).
    private func jsonExchange(
        _ request: URLRequest, budget: ConnectorSignInNetworkBudget?, failure: (String) -> ConnectorSignInError
    ) async throws -> (statusCode: Int, jsonObject: [String: Any]) {
        let answer = try await timedExchange(request, readsBody: true, budget: budget, failure: failure)
        let jsonObject = (try? JSONSerialization.jsonObject(with: answer.bodyData)) as? [String: Any] ?? [:]
        return (answer.statusCode, jsonObject)
    }

    /// One request, its whole answer (when `readsBody`; at most 1 MB) read within one overall deadline — the request's
    /// own, or less when the sign-in's budget has less left — never a deadline that each arriving byte would reset.
    private func timedExchange(
        _ request: URLRequest, readsBody: Bool, budget: ConnectorSignInNetworkBudget?, failure: (String) -> ConnectorSignInError
    ) async throws -> (statusCode: Int, headerFields: [String: String], bodyData: Data) {
        let remainingBudgetSeconds = budget?.remainingSeconds ?? .infinity
        guard remainingBudgetSeconds > 0 else { throw ConnectorSignInError.signInTookTooLong }
        let deadlineSeconds = min(requestDeadlineSeconds, remainingBudgetSeconds)
        let startedAt = Date()
        defer { budget?.spend(Date().timeIntervalSince(startedAt)) }
        let exchanger = self.exchanger
        do {
            return try await Self.withinDeadline(seconds: deadlineSeconds) {
                let exchange = try await exchanger.exchange(request)
                var bodyData = Data()
                if readsBody {
                    for try await line in exchange.bodyLines {
                        bodyData.append(contentsOf: line.utf8)
                        bodyData.append(0x0A)
                        guard bodyData.count <= ConnectorSignInConstants.maximumAnswerBytes else {
                            throw ConnectorSignInError.metadataInvalid("the answer is over 1 MB")
                        }
                    }
                } else {
                    Self.endUnreadBody(of: exchange)
                }
                return (exchange.statusCode, exchange.headerFields, bodyData)
            }
        } catch is ConnectorSignInDeadlineReached {
            throw remainingBudgetSeconds < requestDeadlineSeconds
                ? ConnectorSignInError.signInTookTooLong
                : ConnectorSignInError.requestTimedOut(seconds: requestDeadlineSeconds)
        } catch let signInError as ConnectorSignInError {
            throw signInError
        } catch is CancellationError {
            throw ConnectorSignInError.cancelled
        } catch {
            throw failure(ConnectorText.singleLine(error.localizedDescription, maximumLength: 120))
        }
    }

    /// Nothing of this answer's body is wanted: its stream is ended now (an iteration cancelled before it starts), which
    /// cancels the exchanger's reading and with it the request, so no connection stays open behind a service that
    /// never ends its answer — not left to whenever the stream happens to be let go of.
    private nonisolated static func endUnreadBody(of exchange: ConnectorHTTPExchange) {
        let bodyLines = exchange.bodyLines
        let endingTask = Task { for try await _ in bodyLines {} }
        endingTask.cancel()
    }

    /// Runs `operation`, or throws `ConnectorSignInDeadlineReached` once `seconds` have passed (the operation is
    /// cancelled then).
    private nonisolated static func withinDeadline<Value: Sendable>(
        seconds: Double, _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await withThrowingTaskGroup(of: Value.self) { taskGroup in
            taskGroup.addTask { try await operation() }
            taskGroup.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(seconds, 0.01) * 1_000_000_000))
                throw ConnectorSignInDeadlineReached()
            }
            defer { taskGroup.cancelAll() }
            guard let firstValue = try await taskGroup.next() else { throw ConnectorSignInDeadlineReached() }
            return firstValue
        }
    }
}

/// A sign-in request ran past its deadline.
nonisolated struct ConnectorSignInDeadlineReached: Error {}

/// The time one sign-in's requests may still take, in all (the user's time in the browser isn't counted).
@MainActor
final class ConnectorSignInNetworkBudget {
    private(set) var remainingSeconds: Double

    init(totalSeconds: Double) {
        remainingSeconds = totalSeconds
    }

    func spend(_ seconds: Double) {
        remainingSeconds -= max(seconds, 0)
    }
}
