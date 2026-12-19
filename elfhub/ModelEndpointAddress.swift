//
//  ModelEndpointAddress.swift
//  elfhub
//
//  Turns whatever a person pastes into the "address" field of Add a model
//  into a base URL the providers can use, and turns connection errors into
//  full sentences. Pure, so it can be tested. People paste the whole
//  endpoint ("…/v1/chat/completions"), omit https://, or wrap the address in
//  quotes; none of that should stop a custom URL from working.
//

import Foundation

enum ModelEndpointAddress {
    /// Path endings a pasted OpenAI-compatible address may carry that the
    /// provider appends itself. Longer endings first, so "/chat/completions"
    /// isn't left as "/chat".
    private static let openAICompatibleEndpointSuffixes = [
        "/chat/completions", "/completions", "/responses", "/models", "/embeddings"
    ]

    /// Hosts that run on this Mac or its network, where https would fail.
    private static let localHostNames = ["localhost", "127.0.0.1", "0.0.0.0", "[::1]"]

    static func normalized(_ typedAddress: String, kind: LanguageModelProviderKind) -> String {
        var address = typedAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .chatGPTPlan { return address }

        address = address.trimmingCharacters(in: CharacterSet(charactersIn: "\"'<>"))
        address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.isEmpty { return "" }

        if let queryOrFragmentStart = address.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            address = String(address[..<queryOrFragmentStart])
        }
        // Text that was only a query or fragment ("#", "?x") has nothing left;
        // it must not become "https://".
        address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.isEmpty { return "" }

        if !address.contains("://") {
            let hostName = hostPart(ofAddressWithoutScheme: address)
            // Servers on this Mac or its network (LM Studio, Ollama) serve plain http.
            address = (isLocalHost(hostName) || isPrivateNetworkIPv4Address(hostName) ? "http://" : "https://") + address
        }
        address = removingTrailingSlashes(from: address)

        switch kind {
        case .openAICompatible:
            let lowercasedAddress = address.lowercased()
            if let endpointSuffix = openAICompatibleEndpointSuffixes.first(where: { lowercasedAddress.hasSuffix($0) }) {
                address = String(address.dropLast(endpointSuffix.count))
            }
            return removingTrailingSlashes(from: address)
        case .anthropic:
            // ClaudeAPI appends /v1/messages itself, so the base has neither.
            let lowercasedAddress = address.lowercased()
            if lowercasedAddress.hasSuffix("/v1/messages") {
                address = String(address.dropLast("/v1/messages".count))
            } else if lowercasedAddress.hasSuffix("/messages") {
                address = String(address.dropLast("/messages".count))
            }
            address = removingTrailingSlashes(from: address)
            if address.lowercased().hasSuffix("/v1") {
                address = String(address.dropLast("/v1".count))
            }
            return removingTrailingSlashes(from: address)
        case .gemini:
            // Gemini's base ends at its version; everything from /models on is ours.
            // Only the path is searched: "https://models.example.com" has "/models" inside "://".
            if let schemeRange = address.range(of: "://"),
               let pathStart = address[schemeRange.upperBound...].firstIndex(of: "/"),
               let modelsRange = address.range(of: "/models", options: .caseInsensitive, range: pathStart..<address.endIndex) {
                address = String(address[..<modelsRange.lowerBound])
            }
            return removingTrailingSlashes(from: address)
        case .chatGPTPlan:
            return address
        }
    }

    /// The base URLs worth trying, in order. A bare host also tries /v1,
    /// because most OpenAI-compatible services keep their API there.
    static func candidateBaseURLs(forNormalizedAddress normalizedAddress: String, kind: LanguageModelProviderKind) -> [String] {
        if normalizedAddress.isEmpty { return [] }
        guard kind == .openAICompatible else { return [normalizedAddress] }

        let addressHasEmptyPath = pathComponent(ofNormalizedAddress: normalizedAddress).isEmpty
        return addressHasEmptyPath ? [normalizedAddress, normalizedAddress + "/v1"] : [normalizedAddress]
    }

    static func likelyKind(forNormalizedAddress normalizedAddress: String) -> LanguageModelProviderKind {
        let lowercasedHost = (host(of: normalizedAddress) ?? "").lowercased()
        if lowercasedHost.hasSuffix("anthropic.com") { return .anthropic }
        if lowercasedHost.hasSuffix("generativelanguage.googleapis.com") { return .gemini }
        return .openAICompatible
    }

    /// Whether pasted text is an address rather than a name or a key, so the
    /// first field of Add a model can tell "groq" from "api.groq.com/openai/v1".
    static func looksLikeAddress(_ text: String) -> Bool {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedText.isEmpty || trimmedText.contains(where: { $0.isWhitespace }) { return false }
        if trimmedText.contains("://") { return true }
        if trimmedText.lowercased().hasPrefix("localhost") { return true }

        let hostAndPort = trimmedText.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        // An underscore is never in a host name but is in nearly every API key.
        guard hostAndPort.contains("."), !hostAndPort.contains("_") else { return false }

        let hasPort = hostAndPort.range(of: #":\d+$"#, options: .regularExpression) != nil
        let textAfterLastDot = hostAndPort.split(separator: ".", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        let endsInLetterAfterDot = textAfterLastDot.first?.isLetter ?? false
        return hasPort || endsInLetterAfterDot
    }

    /// The host name without a port, or nil when the address has none.
    static func host(of normalizedAddress: String) -> String? {
        guard let host = URL(string: normalizedAddress)?.host, !host.isEmpty else { return nil }
        return host
    }

    /// The host with its port when there is one ("localhost:1234"), for messages.
    fileprivate static func hostWithPort(of address: String) -> String? {
        guard let url = URL(string: address), let host = url.host, !host.isEmpty else { return nil }
        if let port = url.port { return "\(host):\(port)" }
        return host
    }

    private static func pathComponent(ofNormalizedAddress normalizedAddress: String) -> String {
        guard let schemeRange = normalizedAddress.range(of: "://") else { return "" }
        let afterScheme = normalizedAddress[schemeRange.upperBound...]
        guard let firstSlash = afterScheme.firstIndex(of: "/") else { return "" }
        return String(afterScheme[firstSlash...])
    }

    private static func hostPart(ofAddressWithoutScheme address: String) -> String {
        let beforePath = address.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? address
        // Drop a :port, but keep the brackets of an IPv6 address like [::1]:8080 intact.
        if beforePath.hasPrefix("["), let closingBracket = beforePath.firstIndex(of: "]") {
            return String(beforePath[...closingBracket])
        }
        return beforePath.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? beforePath
    }

    private static func isLocalHost(_ hostName: String) -> Bool {
        let lowercasedHostName = hostName.lowercased()
        return localHostNames.contains(lowercasedHostName) || lowercasedHostName.hasSuffix(".local")
    }

    /// A speech or voice server on this Mac or on the user's own network usually
    /// needs no key; one on the internet always does. A key saved for it is still sent.
    static func isKeyOptionalForSpeech(_ address: String) -> Bool {
        LocalModelServerPreset.isLocalBaseURL(address) || isOnPrivateNetwork(address)
    }

    /// The row label for where a speech or voice endpoint runs.
    static func whereAnEndpointRuns(_ address: String) -> String {
        if LocalModelServerPreset.isLocalBaseURL(address) {
            return String(localized: "on this Mac", comment: "Speech or voice endpoint row: the server runs on this Mac.")
        }
        return isOnPrivateNetwork(address)
            ? String(localized: "on your network", comment: "Speech or voice endpoint row: the server is on the user's network.")
            : String(localized: "cloud", comment: "Speech or voice endpoint row: the server is on the internet.")
    }

    /// Whether an address's host is on the user's own network (see below), not this Mac or the internet.
    static func isOnPrivateNetwork(_ address: String) -> Bool {
        guard let hostName = host(of: address) else { return false }
        return isPrivateNetworkIPv4Address(hostName)
    }

    /// 10.0.0.0/8, 172.16.0.0/12 and 192.168.0.0/16 — addresses on the user's own network.
    static func isPrivateNetworkIPv4Address(_ hostName: String) -> Bool {
        let octets = hostName.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ $0 != nil && (0...255).contains($0!) }) else { return false }
        let firstOctet = octets[0]!
        let secondOctet = octets[1]!
        return firstOctet == 10
            || (firstOctet == 172 && (16...31).contains(secondOctet))
            || (firstOctet == 192 && secondOctet == 168)
    }

    private static func removingTrailingSlashes(from address: String) -> String {
        var trimmedAddress = address
        while trimmedAddress.hasSuffix("/") { trimmedAddress.removeLast() }
        return trimmedAddress
    }
}

/// Explains a failed connection in a full sentence the person can act on.
enum ModelConnectionProblem {
    private static let longestDetailLength = 400

    static func message(for error: Error, baseURL: String, runsLocally: Bool) -> String {
        if let providerError = error as? LanguageModelProviderError {
            switch providerError {
            case let .httpError(statusCode, body):
                return message(forHTTPStatusCode: statusCode, body: body)
            case let .missingConfiguration(detail):
                // `makeProvider` reports a missing Claude or Gemini key this way too;
                // that isn't the address's fault.
                return LanguageModelProviderError.isMissingAPIKeyDetail(detail) ? missingKeyMessage : invalidAddressMessage
            default:
                return error.localizedDescription
            }
        }

        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotFindHost, .cannotConnectToHost, .timedOut, .notConnectedToInternet, .networkConnectionLost, .dnsLookupFailed:
                let hostWithPort = ModelEndpointAddress.hostWithPort(of: baseURL) ?? baseURL
                if runsLocally {
                    return String(
                        localized: "Couldn't reach the server at \(hostWithPort). Is it running?",
                        comment: "Connection problem: a server on this Mac didn't answer."
                    )
                }
                return String(
                    localized: "Couldn't reach \(hostWithPort). Check the address and your internet connection.",
                    comment: "Connection problem: a server on the internet couldn't be reached."
                )
            case .unsupportedURL, .badURL:
                return invalidAddressMessage
            default:
                return error.localizedDescription
            }
        }

        return error.localizedDescription
    }

    private static let invalidAddressMessage = String(
        localized: "That address isn't valid. It should look like https://api.example.com/v1.",
        comment: "Connection problem: the typed server address isn't valid."
    )
    private static let missingKeyMessage = String(localized: "Add its API key.", comment: "Connection problem: the service needs a key.")

    private static func message(forHTTPStatusCode statusCode: Int, body: String) -> String {
        switch statusCode {
        case 401, 403:
            let problemSentence = String(
                localized: "The key was rejected (HTTP \(statusCode))",
                comment: "Connection problem: the service refused the key."
            )
            return problemSentence + detailSuffix(from: jsonDetail(inBody: body))
        case 404:
            // OpenAI, Groq and Ollama answer an unknown model with 404 and say so in
            // JSON; that sentence beats a guess about the address. An HTML or empty
            // 404 means nothing is at this address.
            if let detail = jsonDetail(inBody: body), !detail.isEmpty {
                let problemSentence = String(
                    localized: "The service answered HTTP 404",
                    comment: "Connection problem: the service answered Not Found, with its detail."
                )
                return problemSentence + detailSuffix(from: detail)
            }
            return String(
                localized: "Nothing answered at this address (HTTP 404). Check it — most end in /v1.",
                comment: "Connection problem: nothing is at the typed address."
            )
        case 429:
            let problemSentence = String(
                localized: "The service is rate-limiting this key (HTTP 429)",
                comment: "Connection problem: the service is rate-limiting."
            )
            return problemSentence + detailSuffix(from: jsonDetail(inBody: body))
        default:
            let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
            // An HTML error page says nothing a person can use.
            let detail = jsonDetail(inBody: body) ?? (trimmedBody.hasPrefix("<") ? nil : trimmedBody)
            let problemSentence = String(
                localized: "The service answered HTTP \(statusCode)",
                comment: "Connection problem: the service answered with an HTTP error code."
            )
            return problemSentence + detailSuffix(from: detail)
        }
    }

    private static func detailSuffix(from detail: String?) -> String {
        guard let detail, !detail.isEmpty else { return "" }
        let shortenedDetail = detail.count > longestDetailLength ? String(detail.prefix(longestDetailLength)) + "…" : detail
        return ": " + shortenedDetail
    }

    /// The error text services put in JSON: error.message, message, or error as a string.
    private static func jsonDetail(inBody body: String) -> String? {
        guard let bodyData = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] else { return nil }
        if let errorObject = json["error"] as? [String: Any], let errorMessage = errorObject["message"] as? String {
            return errorMessage
        }
        if let message = json["message"] as? String { return message }
        if let errorText = json["error"] as? String { return errorText }
        return nil
    }
}

// MARK: - What Continue's model lists add up to

/// One model-list request Continue made: what a base URL listed (maybe
/// nothing), or why it failed.
enum ModelEndpointListingAttempt {
    case listed(baseURL: String, modelIdentifiers: [String])
    case failed(baseURL: String, error: Error)
}

enum ModelEndpointListingDecision: Equatable {
    /// Go to Pick a model with this list (maybe empty: then a typed ID).
    case showModels(modelIdentifiers: [String], workingBaseURL: String)
    /// Stay on Connect and say this.
    case showProblem(message: String)
}

enum ModelEndpointListing {
    /// Continue tries the address and, for a bare host, `/v1` too. The first
    /// list with models wins. Otherwise a rejected key (401/403) says what to
    /// fix, so it beats a page that listed nothing; among empty answers the
    /// `/v1` one is likelier the API. With only failures, a 404 just says
    /// that guess was wrong, so another failure (no connection) is told first.
    static func decision(
        for attempts: [ModelEndpointListingAttempt],
        fallbackBaseURL: String,
        runsLocally: Bool
    ) -> ModelEndpointListingDecision {
        var emptyListBaseURLs: [String] = []
        var failedAttempts: [(baseURL: String, error: Error)] = []
        for attempt in attempts {
            switch attempt {
            case let .listed(baseURL, modelIdentifiers):
                if !modelIdentifiers.isEmpty {
                    return .showModels(modelIdentifiers: modelIdentifiers, workingBaseURL: baseURL)
                }
                emptyListBaseURLs.append(baseURL)
            case let .failed(baseURL, error):
                failedAttempts.append((baseURL: baseURL, error: error))
            }
        }

        if let rejectedKeyAttempt = failedAttempts.first(where: { isRejectedKey($0.error) }) {
            return .showProblem(message: ModelConnectionProblem.message(
                for: rejectedKeyAttempt.error, baseURL: rejectedKeyAttempt.baseURL, runsLocally: runsLocally))
        }

        if let emptyListBaseURL = emptyListBaseURLs.first(where: { $0.lowercased().hasSuffix("/v1") }) ?? emptyListBaseURLs.first {
            return .showModels(modelIdentifiers: [], workingBaseURL: emptyListBaseURL)
        }

        let mostUsefulFailedAttempt = failedAttempts.first { !isNotFound($0.error) } ?? failedAttempts.first
        guard let mostUsefulFailedAttempt else {
            return .showProblem(message: ModelConnectionProblem.message(
                for: LanguageModelProviderError.missingConfiguration("invalid base URL"),
                baseURL: fallbackBaseURL,
                runsLocally: runsLocally
            ))
        }
        return .showProblem(message: ModelConnectionProblem.message(
            for: mostUsefulFailedAttempt.error, baseURL: mostUsefulFailedAttempt.baseURL, runsLocally: runsLocally))
    }

    private static func httpStatusCode(of error: Error) -> Int? {
        guard let providerError = error as? LanguageModelProviderError,
              case let .httpError(statusCode, _) = providerError else { return nil }
        return statusCode
    }

    private static func isRejectedKey(_ error: Error) -> Bool {
        httpStatusCode(of: error) == 401 || httpStatusCode(of: error) == 403
    }

    private static func isNotFound(_ error: Error) -> Bool {
        httpStatusCode(of: error) == 404
    }
}
