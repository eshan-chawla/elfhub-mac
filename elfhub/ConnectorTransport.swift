//
//  ConnectorTransport.swift
//  elfhub
//
//  How a connector client's JSON-RPC messages reach a server. A transport
//  carries one message and brings back its answer; the client decides what
//  to send (ConnectorClient). R6 has one transport, Streamable HTTP to a
//  remote server the user added (`ConnectorHTTPTransport`); a local
//  command's standard input and output (R7) is meant to be a second one
//  behind the same protocol.
//
//  The HTTP transport sends a bearer token only to its own server's
//  address, never follows a redirect (a redirect would carry the request,
//  and maybe the token, somewhere the user didn't add), caps what it reads
//  and how long it waits, and reads a 401 as "needs sign-in" after one retry
//  with a renewed token when the connector is signed in with the browser (R8).
//

import Foundation

/// One HTTP header to send.
nonisolated struct ConnectorHeaderField: Equatable, Sendable {
    let name: String
    let value: String
}

/// A JSON-RPC message the client wants sent.
nonisolated struct ConnectorOutgoingMessage: Sendable {
    let method: String
    /// The params object, as JSON.
    let paramsJSON: Data
    /// A notification has no id and expects no answer.
    let isNotification: Bool
    /// MCP-Protocol-Version; nil for a legacy initialize, which negotiates it.
    let protocolVersionHeader: String?
    /// Mcp-Method, Mcp-Name and Mcp-Param-* (modern servers; a stdio transport would ignore them).
    let routingHeaders: [ConnectorHeaderField]
    let deadlineSeconds: Double
}

/// A server's answer to one message.
nonisolated enum ConnectorIncomingAnswer: Sendable {
    /// The JSON-RPC result object, as JSON.
    case result(Data)
    case error(code: Int, message: String, dataJSON: Data?)
    /// A notification was accepted (HTTP 202).
    case accepted
}

protocol ConnectorTransport: Sendable {
    func send(_ message: ConnectorOutgoingMessage) async throws -> ConnectorIncomingAnswer
    /// A legacy server's session ended: the next initialize starts a new one.
    func forgetSession() async
    /// elfhub is done with a legacy session: tell the server (HTTP DELETE with its Mcp-Session-Id), then forget it.
    func endSession() async
    /// The stdio binding asks the client to learn the server's era with `server/discover` before anything else.
    nonisolated var probesEraWithDiscover: Bool { get }
}

extension ConnectorTransport {
    nonisolated var probesEraWithDiscover: Bool { false }
}

// MARK: - HTTP

/// One HTTP response as the transport reads it: header names lowercased, the body line by line.
nonisolated struct ConnectorHTTPExchange: Sendable {
    let statusCode: Int
    let headerFields: [String: String]
    let bodyLines: AsyncThrowingStream<String, Error>
}

/// Sends one HTTP request (URLSession in the app; a stand-in server in tests; refusing in the unit-test host).
protocol ConnectorHTTPExchanging: Sendable {
    func exchange(_ request: URLRequest) async throws -> ConnectorHTTPExchange
}

/// The redirect rule, stated once so tests can hold it: a connector request never follows a redirect.
nonisolated enum ConnectorRedirectRule {
    static let followsRedirects = false
}

/// Which addresses a connector may have: https anywhere, http only on this Mac (localhost, 127.0.0.1, ::1);
/// never a user name, password, query or fragment in it (a token goes in the Token field, kept in the Keychain).
nonisolated enum ConnectorAddressRule {
    // Not localized: these failures are also tool results the model reads.
    static func validatedURL(from addressText: String) -> Result<URL, ElfToolFailure> {
        let trimmedAddress = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmedAddress), let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty, let url = components.url else {
            return .failure(ElfToolFailure("that isn't a web address. it looks like https://example.com/mcp."))
        }
        guard components.user == nil, components.password == nil else {
            return .failure(ElfToolFailure("the address can't hold a user name or password; put a token in the Token field."))
        }
        guard components.query == nil, components.fragment == nil else {
            return .failure(ElfToolFailure("the address can't have a ? or # part (a key there would be saved in a file); put a token in the Token field."))
        }
        switch scheme {
        case "https":
            return .success(url)
        case "http":
            guard isThisMac(host: host) else {
                return .failure(ElfToolFailure("only https addresses can be added (http only for a server on this Mac: localhost)."))
            }
            return .success(url)
        default:
            return .failure(ElfToolFailure("only https addresses can be added (http only for a server on this Mac: localhost)."))
        }
    }

    static func isThisMac(host: String) -> Bool {
        let lowercasedHost = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return ["localhost", "127.0.0.1", "::1"].contains(lowercasedHost)
    }
}

/// Streamable HTTP: one POST per message, the answer as JSON or as a server-sent event stream.
actor ConnectorHTTPTransport: ConnectorTransport {
    static let maximumAnswerBytes = 8 * 1_024 * 1_024
    static let maximumErrorBodyBytes = 16_384
    /// A 2025-11-25 server may close a call's event stream and send the answer on a GET that resumes after the
    /// last event id: at most this many, all within the call's deadline.
    static let maximumStreamResumes = 3
    /// The longest `retry:` wait honoured before a resume.
    static let maximumResumeWaitSeconds: Double = 5

    private let endpointURL: URL
    private let tokenSource: ConnectorBearerTokenSource
    /// The token the last request carried, for the session's DELETE.
    private var lastSentBearerToken: String?
    private let exchanger: ConnectorHTTPExchanging
    private var legacySessionIdentifier: String?
    /// The version the legacy session's requests carry, for its DELETE.
    private var negotiatedProtocolVersion: String?
    private var nextRequestIdentifier = 1

    init(endpointURL: URL, bearerToken: String?, exchanger: ConnectorHTTPExchanging) {
        self.init(endpointURL: endpointURL, tokenSource: .fixed(bearerToken), exchanger: exchanger)
    }

    init(endpointURL: URL, tokenSource: ConnectorBearerTokenSource, exchanger: ConnectorHTTPExchanging) {
        self.endpointURL = endpointURL
        self.tokenSource = tokenSource
        self.exchanger = exchanger
    }

    func forgetSession() {
        legacySessionIdentifier = nil
    }

    /// Sends DELETE with the session id the server gave (a 405 means it doesn't take one; nothing else is read).
    func endSession() async {
        guard let sessionIdentifier = legacySessionIdentifier else { return }
        legacySessionIdentifier = nil
        var deleteRequest = URLRequest(url: endpointURL)
        deleteRequest.httpMethod = "DELETE"
        deleteRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        deleteRequest.httpShouldHandleCookies = false
        deleteRequest.timeoutInterval = 10
        deleteRequest.setValue(sessionIdentifier, forHTTPHeaderField: "Mcp-Session-Id")
        if let negotiatedProtocolVersion { deleteRequest.setValue(negotiatedProtocolVersion, forHTTPHeaderField: "MCP-Protocol-Version") }
        if let lastSentBearerToken { deleteRequest.setValue("Bearer " + lastSentBearerToken, forHTTPHeaderField: "Authorization") }
        _ = try? await exchanger.exchange(deleteRequest)
    }

    func send(_ message: ConnectorOutgoingMessage) async throws -> ConnectorIncomingAnswer {
        guard !Task.isCancelled else { throw ConnectorError.stoppedBeforeSending }
        let bearerToken = try await tokenSource.currentToken()
        do {
            return try await sendOnce(message, bearerToken: bearerToken)
        } catch ConnectorError.needsSignIn(let resourceMetadataAddress) {
            // A 401 means the server did nothing: a signed-in connector renews its token once and tries again.
            guard let renewedToken = try await tokenSource.renewedToken(bearerToken), renewedToken != bearerToken else {
                throw ConnectorError.needsSignIn(resourceMetadataAddress: resourceMetadataAddress)
            }
            return try await sendOnce(message, bearerToken: renewedToken)
        }
    }

    private func sendOnce(_ message: ConnectorOutgoingMessage, bearerToken: String?) async throws -> ConnectorIncomingAnswer {
        let requestIdentifier = nextRequestIdentifier
        nextRequestIdentifier += 1
        lastSentBearerToken = bearerToken
        let urlRequest = try makeURLRequest(for: message, requestIdentifier: requestIdentifier, bearerToken: bearerToken)
        let sessionIdentifierSent = legacySessionIdentifier
        let exchanger = self.exchanger
        let (answer, returnedSessionIdentifier) = try await Self.withDeadline(seconds: message.deadlineSeconds) {
            try await Self.readAnswer(
                to: urlRequest, requestIdentifier: requestIdentifier, isNotification: message.isNotification,
                sessionIdentifierSent: sessionIdentifierSent, exchanger: exchanger,
                resumesAClosedStream: message.protocolVersionHeader.map { ConnectorProtocolVersions.legacyNewestFirst.contains($0) } ?? false
            )
        }
        if message.method == "initialize", let returnedSessionIdentifier {
            legacySessionIdentifier = returnedSessionIdentifier
        } else if message.method == "notifications/initialized" {
            negotiatedProtocolVersion = message.protocolVersionHeader
        }
        return answer
    }

    private func makeURLRequest(for message: ConnectorOutgoingMessage, requestIdentifier: Int, bearerToken: String?) throws -> URLRequest {
        var urlRequest = URLRequest(url: endpointURL)
        urlRequest.httpMethod = "POST"
        urlRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        urlRequest.httpShouldHandleCookies = false
        urlRequest.timeoutInterval = message.deadlineSeconds
        urlRequest.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let protocolVersionHeader = message.protocolVersionHeader {
            urlRequest.setValue(protocolVersionHeader, forHTTPHeaderField: "MCP-Protocol-Version")
        }
        for routingHeader in message.routingHeaders {
            urlRequest.setValue(routingHeader.value, forHTTPHeaderField: routingHeader.name)
        }
        if let legacySessionIdentifier, message.method != "initialize" {
            urlRequest.setValue(legacySessionIdentifier, forHTTPHeaderField: "Mcp-Session-Id")
        }
        // The token goes only to this transport's own address, in the header, never in the address.
        if let bearerToken {
            urlRequest.setValue("Bearer " + bearerToken, forHTTPHeaderField: "Authorization")
        }
        guard let params = try JSONSerialization.jsonObject(with: message.paramsJSON) as? [String: Any] else {
            throw ConnectorError.notAnMCPAnswer("params must be an object")
        }
        var body: [String: Any] = ["jsonrpc": "2.0", "method": message.method, "params": params]
        if !message.isNotification { body["id"] = requestIdentifier }
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        return urlRequest
    }

    private static func readAnswer(
        to urlRequest: URLRequest,
        requestIdentifier: Int,
        isNotification: Bool,
        sessionIdentifierSent: String?,
        exchanger: ConnectorHTTPExchanging,
        resumesAClosedStream: Bool
    ) async throws -> (ConnectorIncomingAnswer, String?) {
        let exchange = try await exchangeMappingErrors(urlRequest, exchanger: exchanger)
        let returnedSessionIdentifier = exchange.headerFields["mcp-session-id"]
        switch exchange.statusCode {
        case 401:
            throw ConnectorError.needsSignIn(resourceMetadataAddress: resourceMetadataAddress(in: exchange.headerFields["www-authenticate"]))
        case 403:
            throw ConnectorError.accessRefused
        case 404 where sessionIdentifierSent != nil:
            throw ConnectorError.legacySessionExpired
        case 202 where isNotification:
            return (.accepted, returnedSessionIdentifier)
        case 200..<300:
            break
        default:
            let bodyData = try await collectedBody(exchange.bodyLines, maximumBytes: maximumErrorBodyBytes, failsWhenLonger: false)
            if let rpcError = errorAnswer(inJSONRPCBody: bodyData) {
                if case let .error(code, _, _) = rpcError, ConnectorError.isRecognizedModernError(code: code)
                    || (exchange.statusCode == 404 && code == -32601) {
                    return (rpcError, returnedSessionIdentifier)
                }
            }
            throw ConnectorError.httpStatus(code: exchange.statusCode, body: bodyData)
        }
        if isNotification {
            return (.accepted, returnedSessionIdentifier)
        }
        let contentType = exchange.headerFields["content-type"]?.lowercased() ?? ""
        if contentType.hasPrefix("text/event-stream") {
            let answer = try await answerFromEventStreams(
                firstBodyLines: exchange.bodyLines, postedRequest: urlRequest, requestIdentifier: requestIdentifier,
                exchanger: exchanger, resumesAClosedStream: resumesAClosedStream
            )
            return (answer, returnedSessionIdentifier)
        }
        let bodyData = try await collectedBody(exchange.bodyLines, maximumBytes: maximumAnswerBytes, failsWhenLonger: true)
        guard let answer = answer(inMessageData: bodyData, requestIdentifier: requestIdentifier) else {
            throw ConnectorError.notAnMCPAnswer("no answer to the request")
        }
        return (answer, returnedSessionIdentifier)
    }

    private static func exchangeMappingErrors(_ urlRequest: URLRequest, exchanger: ConnectorHTTPExchanging) async throws -> ConnectorHTTPExchange {
        do {
            return try await exchanger.exchange(urlRequest)
        } catch let connectorError as ConnectorError {
            throw connectorError
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ConnectorError.unreachable(error.localizedDescription)
        }
    }

    /// What one event stream came to: the answer, or where to resume from.
    private struct EventStreamReading {
        var answer: ConnectorIncomingAnswer?
        var lastEventIdentifier: String?
        var retryMilliseconds: Int?
        var bytesRead: Int
    }

    /// Reads a call's event stream; a 2025-11-25 server's stream that closes after an event id is resumed with a GET
    /// carrying Last-Event-ID (at most `maximumStreamResumes` times, honouring `retry:` up to 5 s).
    private static func answerFromEventStreams(
        firstBodyLines: AsyncThrowingStream<String, Error>,
        postedRequest: URLRequest,
        requestIdentifier: Int,
        exchanger: ConnectorHTTPExchanging,
        resumesAClosedStream: Bool
    ) async throws -> ConnectorIncomingAnswer {
        var bodyLines = firstBodyLines
        var resumesMade = 0
        var bytesReadSoFar = 0
        while true {
            let streamReading = try await readEventStream(
                bodyLines, requestIdentifier: requestIdentifier, bytesReadBefore: bytesReadSoFar,
                postedRequest: postedRequest, exchanger: exchanger
            )
            if let answer = streamReading.answer { return answer }
            bytesReadSoFar = streamReading.bytesRead
            guard resumesAClosedStream, let lastEventIdentifier = streamReading.lastEventIdentifier, resumesMade < maximumStreamResumes else {
                throw ConnectorError.notAnMCPAnswer("the stream ended without an answer")
            }
            resumesMade += 1
            if let retryMilliseconds = streamReading.retryMilliseconds, retryMilliseconds > 0 {
                let waitSeconds = min(Double(retryMilliseconds) / 1_000, maximumResumeWaitSeconds)
                try await Task.sleep(nanoseconds: UInt64(waitSeconds * 1_000_000_000))
            }
            let resumeExchange = try await exchangeMappingErrors(
                resumeRequest(after: lastEventIdentifier, basedOn: postedRequest), exchanger: exchanger
            )
            guard (200..<300).contains(resumeExchange.statusCode),
                  resumeExchange.headerFields["content-type"]?.lowercased().hasPrefix("text/event-stream") == true else {
                throw ConnectorError.notAnMCPAnswer("the stream couldn't be resumed (HTTP \(resumeExchange.statusCode))")
            }
            bodyLines = resumeExchange.bodyLines
        }
    }

    /// Reads events until the one answering this request. A ping the server sends meanwhile is answered; any other
    /// request (elicitation, sampling, roots) gets an error saying elfhub doesn't support it, never silence and never input.
    private static func readEventStream(
        _ bodyLines: AsyncThrowingStream<String, Error>,
        requestIdentifier: Int,
        bytesReadBefore: Int,
        postedRequest: URLRequest,
        exchanger: ConnectorHTTPExchanging
    ) async throws -> EventStreamReading {
        var reading = EventStreamReading(bytesRead: bytesReadBefore)
        var eventDataLines: [String] = []
        func dispatchedEvent() async -> ConnectorIncomingAnswer? {
            defer { eventDataLines = [] }
            guard !eventDataLines.isEmpty else { return nil }
            let messageData = Data(eventDataLines.joined(separator: "\n").utf8)
            if let serverRequest = try? JSONSerialization.jsonObject(with: messageData) as? [String: Any],
               let serverRequestMethod = serverRequest["method"] as? String, let serverRequestIdentifier = serverRequest["id"] {
                await reply(toServerRequest: serverRequestMethod, identifier: serverRequestIdentifier, basedOn: postedRequest, exchanger: exchanger)
                return nil
            }
            return answer(inMessageData: messageData, requestIdentifier: requestIdentifier)
        }
        for try await line in bodyLines {
            reading.bytesRead += line.utf8.count + 1
            guard reading.bytesRead <= maximumAnswerBytes else { throw ConnectorError.answerTooLarge }
            if line.isEmpty {
                if let answer = await dispatchedEvent() {
                    reading.answer = answer
                    return reading
                }
                continue
            }
            if line.hasPrefix(":") { continue }
            if line.hasPrefix("data:") {
                var dataText = String(line.dropFirst(5))
                if dataText.hasPrefix(" ") { dataText.removeFirst() }
                eventDataLines.append(dataText)
            } else if line.hasPrefix("id:") {
                let eventIdentifier = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                // An id with a NUL is ignored, as the event-stream format says.
                if !eventIdentifier.contains("\0") { reading.lastEventIdentifier = eventIdentifier }
            } else if line.hasPrefix("retry:") {
                reading.retryMilliseconds = Int(line.dropFirst(6).trimmingCharacters(in: .whitespaces))
            }
        }
        reading.answer = await dispatchedEvent()
        return reading
    }

    /// The GET that resumes a closed stream: the same address, token, session and version, and Last-Event-ID.
    private static func resumeRequest(after lastEventIdentifier: String, basedOn postedRequest: URLRequest) -> URLRequest {
        var resumeRequest = URLRequest(url: postedRequest.url ?? URL(fileURLWithPath: "/"))
        resumeRequest.httpMethod = "GET"
        resumeRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        resumeRequest.httpShouldHandleCookies = false
        resumeRequest.timeoutInterval = postedRequest.timeoutInterval
        resumeRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        resumeRequest.setValue(lastEventIdentifier, forHTTPHeaderField: "Last-Event-ID")
        for carriedHeaderName in ["Authorization", "Mcp-Session-Id", "MCP-Protocol-Version"] {
            if let carriedValue = postedRequest.value(forHTTPHeaderField: carriedHeaderName) {
                resumeRequest.setValue(carriedValue, forHTTPHeaderField: carriedHeaderName)
            }
        }
        return resumeRequest
    }

    /// Answers a request a legacy server sent on the stream: a ping with an empty result, anything else with an error.
    private static func reply(toServerRequest method: String, identifier: Any, basedOn postedRequest: URLRequest, exchanger: ConnectorHTTPExchanging) async {
        var replyMessage: [String: Any] = ["jsonrpc": "2.0", "id": identifier]
        if method == "ping" {
            replyMessage["result"] = [String: Any]()
        } else {
            let unsupportedFeature = method == "elicitation/create" ? "elicitation" : ConnectorText.singleLine(method, maximumLength: 60)
            replyMessage["error"] = ["code": -32601, "message": "elfhub doesn't support \(unsupportedFeature)"]
        }
        var replyRequest = URLRequest(url: postedRequest.url ?? URL(fileURLWithPath: "/"))
        replyRequest.httpMethod = "POST"
        replyRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        replyRequest.httpShouldHandleCookies = false
        replyRequest.timeoutInterval = postedRequest.timeoutInterval
        replyRequest.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        replyRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for carriedHeaderName in ["Authorization", "Mcp-Session-Id", "MCP-Protocol-Version"] {
            if let carriedValue = postedRequest.value(forHTTPHeaderField: carriedHeaderName) {
                replyRequest.setValue(carriedValue, forHTTPHeaderField: carriedHeaderName)
            }
        }
        replyRequest.httpBody = try? JSONSerialization.data(withJSONObject: replyMessage, options: [.sortedKeys])
        // The server's acknowledgement (202) carries nothing; a failure here leaves the call to its own deadline.
        _ = try? await exchanger.exchange(replyRequest)
    }

    /// The answer to `requestIdentifier` in one JSON-RPC message (or batch), or nil when it isn't one.
    static func answer(inMessageData messageData: Data, requestIdentifier: Int) -> ConnectorIncomingAnswer? {
        guard let parsedMessage = try? JSONSerialization.jsonObject(with: messageData) else { return nil }
        let messages = (parsedMessage as? [[String: Any]]) ?? [(parsedMessage as? [String: Any]) ?? [:]]
        for message in messages {
            guard let identifier = message["id"], identifierMatches(identifier, requestIdentifier), message["method"] == nil else { continue }
            if let errorObject = message["error"] as? [String: Any] {
                return errorAnswer(fromErrorObject: errorObject)
            }
            if let resultObject = message["result"] as? [String: Any],
               let resultJSON = try? JSONSerialization.data(withJSONObject: resultObject) {
                return .result(resultJSON)
            }
        }
        return nil
    }

    private static func identifierMatches(_ identifier: Any, _ requestIdentifier: Int) -> Bool {
        if let numberIdentifier = identifier as? NSNumber { return numberIdentifier.intValue == requestIdentifier }
        if let textIdentifier = identifier as? String { return textIdentifier == String(requestIdentifier) }
        return false
    }

    private static func errorAnswer(inJSONRPCBody bodyData: Data) -> ConnectorIncomingAnswer? {
        guard let message = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
              let errorObject = message["error"] as? [String: Any] else { return nil }
        return errorAnswer(fromErrorObject: errorObject)
    }

    private static func errorAnswer(fromErrorObject errorObject: [String: Any]) -> ConnectorIncomingAnswer {
        let code = (errorObject["code"] as? NSNumber)?.intValue ?? 0
        let message = errorObject["message"] as? String ?? ""
        let dataJSON = errorObject["data"].flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.fragmentsAllowed]) }
        return .error(code: code, message: message, dataJSON: dataJSON)
    }

    private static func collectedBody(_ bodyLines: AsyncThrowingStream<String, Error>, maximumBytes: Int, failsWhenLonger: Bool) async throws -> Data {
        var bodyData = Data()
        for try await line in bodyLines {
            bodyData.append(contentsOf: line.utf8)
            bodyData.append(0x0A)
            if bodyData.count > maximumBytes {
                if failsWhenLonger { throw ConnectorError.answerTooLarge }
                return bodyData.prefix(maximumBytes)
            }
        }
        return bodyData
    }

    /// `resource_metadata="…"` from a 401's WWW-Authenticate header (kept for the sign-in phase).
    static func resourceMetadataAddress(in authenticateHeader: String?) -> String? {
        guard let authenticateHeader,
              let range = authenticateHeader.range(of: #"resource_metadata="([^"]*)""#, options: .regularExpression) else { return nil }
        let quotedPart = authenticateHeader[range].dropFirst("resource_metadata=\"".count).dropLast()
        return String(quotedPart)
    }

    private static func withDeadline<Value: Sendable>(seconds: Double, _ operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try await withThrowingTaskGroup(of: Value.self) { taskGroup in
            taskGroup.addTask { try await operation() }
            taskGroup.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(seconds, 0.01) * 1_000_000_000))
                throw ConnectorError.timedOut
            }
            defer { taskGroup.cancelAll() }
            guard let firstValue = try await taskGroup.next() else { throw ConnectorError.timedOut }
            return firstValue
        }
    }
}

// MARK: - URLSession

/// The app's exchanger: an ephemeral URLSession (no cookies, no cache), redirects refused, the body read as it streams.
/// Nonisolated: URLSession calls the redirect delegate on its own queue, and the bytes are read off the main actor.
nonisolated final class ConnectorURLSessionExchanger: NSObject, ConnectorHTTPExchanging, URLSessionTaskDelegate, @unchecked Sendable {
    /// URLProtocol classes put ahead of the network (tests only: a stub in place of a real server).
    private let protocolClasses: [AnyClass]?

    init(protocolClasses: [AnyClass]? = nil) {
        self.protocolClasses = protocolClasses
        super.init()
    }

    private lazy var urlSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    func exchange(_ request: URLRequest) async throws -> ConnectorHTTPExchange {
        let (asyncBytes, urlResponse) = try await urlSession.bytes(for: request)
        guard let httpResponse = urlResponse as? HTTPURLResponse else {
            throw ConnectorError.notAnMCPAnswer("not an HTTP answer")
        }
        var headerFields: [String: String] = [:]
        for (headerName, headerValue) in httpResponse.allHeaderFields {
            if let headerName = headerName as? String, let headerValue = headerValue as? String {
                headerFields[headerName.lowercased()] = headerValue
            }
        }
        // Its own line splitter: AsyncBytes.lines skips empty lines, and an event stream needs them.
        let bodyLines = AsyncThrowingStream<String, Error> { continuation in
            let readingTask = Task {
                do {
                    var currentLine = Data()
                    for try await byte in asyncBytes {
                        if byte == 0x0A {
                            if currentLine.last == 0x0D { currentLine.removeLast() }
                            continuation.yield(String(decoding: currentLine, as: UTF8.self))
                            currentLine.removeAll(keepingCapacity: true)
                        } else {
                            currentLine.append(byte)
                            if currentLine.count > ConnectorHTTPTransport.maximumAnswerBytes {
                                throw ConnectorError.answerTooLarge
                            }
                        }
                    }
                    if !currentLine.isEmpty { continuation.yield(String(decoding: currentLine, as: UTF8.self)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in readingTask.cancel() }
        }
        return ConnectorHTTPExchange(statusCode: httpResponse.statusCode, headerFields: headerFields, bodyLines: bodyLines)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // A redirect is answered as the 3xx it is; the request never goes to another address.
        completionHandler(ConnectorRedirectRule.followsRedirects ? request : nil)
    }
}

/// The unit-test host's exchanger: never reaches a real connector server.
nonisolated final class ConnectorRefusingExchanger: ConnectorHTTPExchanging {
    func exchange(_ request: URLRequest) async throws -> ConnectorHTTPExchange {
        throw ConnectorError.unreachable("connectors aren't reached from the unit-test host")
    }
}
