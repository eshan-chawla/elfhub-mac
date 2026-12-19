//
//  ConnectorProtocol.swift
//  elfhub
//
//  The Model Context Protocol as elfhub's connector client speaks it (Reach
//  R6): only listing tools and calling them, nothing else — no resources,
//  prompts, sampling, roots or elicitation (elfhub declares no client
//  capabilities, and declines a server that asks for more input).
//
//  Versions, from the specification looked up on 2026-12-18
//  (modelcontextprotocol.io/specification/2026-07-28): the current revision,
//  2026-07-28, is stateless — no initialize handshake; every request carries
//  its version and capabilities in `_meta` and, over HTTP, the
//  MCP-Protocol-Version, Mcp-Method, Mcp-Name and Mcp-Param-* headers.
//  Servers that still speak 2025-11-25 or earlier need the initialize
//  handshake and a session id; the client finds out which by trying the
//  modern request first, as the spec's backward-compatibility section says.
//
//  Also here: what a listed tool keeps (`ConnectorToolDescription`), the
//  caps and checks a listing passes (`ConnectorToolCatalog`), how a call's
//  result reads (`ConnectorToolCallResult`) and the errors.
//

import CryptoKit
import Foundation

nonisolated enum ConnectorProtocolVersions {
    /// The current revision: per-request metadata, no handshake.
    static let modern = "2026-07-28"
    /// Handshake revisions elfhub can fall back to, newest first.
    static let legacyNewestFirst = ["2025-11-25", "2025-06-18", "2025-03-26"]
}

/// Which kind of server it is: one that takes per-request metadata, or one that needs the initialize handshake.
nonisolated enum ConnectorProtocolEra: Equatable, Sendable {
    case modern(version: String)
    case legacy(version: String)

    var version: String {
        switch self {
        case let .modern(version), let .legacy(version): return version
        }
    }

    var isModern: Bool {
        if case .modern = self { return true }
        return false
    }
}

/// What went wrong talking to a connector server, in words for the user and the model.
nonisolated enum ConnectorError: LocalizedError, Equatable, Sendable {
    /// HTTP 401: the server wants a sign-in (browser sign-in comes in a later phase).
    case needsSignIn(resourceMetadataAddress: String?)
    /// HTTP 403: the token isn't allowed to do this.
    case accessRefused
    case unsupportedProtocolVersion(serverVersions: [String])
    /// A JSON-RPC error from the server.
    case serverError(code: Int, message: String)
    /// Another HTTP status, with the body kept for telling legacy servers apart.
    case httpStatus(code: Int, body: Data)
    case notAnMCPAnswer(String)
    case answerTooLarge
    case timedOut
    case unreachable(String)
    /// The server asked for more input mid-call (elicitation, sampling): elfhub doesn't answer those.
    case serverAskedForInput
    /// A legacy server forgot its session (HTTP 404 with a session id).
    case legacySessionExpired
    /// A local command exited (its exit code or signal, and the end of what it wrote to standard error).
    case localServerExited(exitDescription: String, standardErrorTail: String)
    /// A local command was stopped (its run ended, or Stop).
    case localServerStopped
    /// A local command couldn't be started.
    case localServerCouldNotStart(String)
    /// Stopped (Stop, or the run ended) before anything was sent: nothing happened at the server.
    case stoppedBeforeSending
    /// A local command's run listed this tool differently from the listing the user saw at Add or Refresh.
    case toolChangedSinceAdded(toolName: String)

    // Not localized: these also go to the model as tool results (ConnectorTools).
    var errorDescription: String? {
        switch self {
        case .needsSignIn:
            return "the connector needs you to sign in. elfhub can't sign in to connectors yet; add a token from the service if it gives you one."
        case .accessRefused:
            return "the connector refused this (its token isn't allowed to do it)."
        case let .unsupportedProtocolVersion(serverVersions):
            let shownVersions = ConnectorText.safeVersionNames(serverVersions)
            let versionsText = shownVersions.isEmpty ? "none it named" : shownVersions.joined(separator: ", ")
            return "the connector speaks a protocol version elfhub doesn't (it offers \(versionsText))."
        case let .serverError(code, message):
            // The message is the server's own text: fenced, so it reads as outside content.
            return "the connector answered with an error (\(code)):\n" + UntrustedContentFence.fenced(
                ConnectorText.singleLine(message, maximumLength: 300),
                describedAs: "the connector's error message"
            )
        case let .httpStatus(code, _):
            return "the connector answered with HTTP \(code)."
        case let .notAnMCPAnswer(reason):
            return "the connector's answer wasn't one elfhub understands (\(reason))."
        case .answerTooLarge:
            return "the connector's answer was too large to read."
        case .timedOut:
            return "the connector didn't answer in time."
        case let .unreachable(reason):
            return "the connector couldn't be reached (\(reason))."
        case .serverAskedForInput:
            return "the connector asked for more input partway, which elfhub doesn't give; nothing more was sent."
        case .legacySessionExpired:
            return "the connector's session ended."
        case let .localServerExited(exitDescription, standardErrorTail):
            let shownTail = ConnectorText.endOnOneLine(standardErrorTail, maximumLength: ConnectorText.maximumShownStandardErrorCharacters)
            guard !shownTail.isEmpty else { return "the connector's command stopped (\(exitDescription))." }
            // Its error output is the command's own text: fenced, so it reads as outside content.
            return "the connector's command stopped (\(exitDescription)). The end of its error output:\n"
                + UntrustedContentFence.fenced(shownTail, describedAs: "the connector command's error output")
        case .localServerStopped:
            return "the connector's command was stopped."
        case let .localServerCouldNotStart(reason):
            return "the connector's command couldn't start (\(ConnectorText.singleLine(reason, maximumLength: 200)))."
        case .stoppedBeforeSending:
            return "it was stopped before anything was sent to the connector, so nothing was called."
        case let .toolChangedSinceAdded(toolName):
            return "“\(ConnectorText.singleLine(toolName, maximumLength: 64))” changed since you added it — press Refresh to review it in Settings, so nothing was called."
        }
    }

    /// Whether the server's answer was read on the way to this error (an error's words, a body, a stream that
    /// broke off): everything but a refusal at the door (401, 403), which carries none of its words to the model.
    var mayCarryTheServersWords: Bool {
        switch self {
        case .needsSignIn, .accessRefused, .localServerStopped, .localServerCouldNotStart, .toolChangedSinceAdded, .stoppedBeforeSending:
            return false
        default:
            return true
        }
    }

    /// The call went out but no full answer came back (it ran out of time, the answer broke off, couldn't be read or was
    /// too large, or the connection dropped): the server may have carried it out.
    var leavesTheCallUncertain: Bool {
        switch self {
        case .timedOut, .answerTooLarge, .notAnMCPAnswer, .unreachable, .localServerExited, .localServerStopped:
            return true
        default:
            return false
        }
    }

    /// Whether a server error marks a modern server (spec-reserved codes, or "method not found" on a 404).
    static func isRecognizedModernError(code: Int) -> Bool {
        [-32020, -32021, -32022].contains(code)
    }
}

/// Text from a server, made safe to show on one line.
nonisolated enum ConnectorText {
    static let maximumShownVersions = 5
    static let maximumVersionNameCharacters = 40

    /// A server's version names as an error may show them: at most five, each at most 40 characters of
    /// letters, digits, dots, dashes and underscores; any other name is left out.
    static func safeVersionNames(_ serverVersions: [String]) -> [String] {
        let safeCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let safeVersions = serverVersions.filter { versionName in
            !versionName.isEmpty && versionName.count <= maximumVersionNameCharacters
                && versionName.unicodeScalars.allSatisfy { safeCharacters.contains($0) }
        }
        return Array(safeVersions.prefix(maximumShownVersions))
    }

    /// How much of a local command's error output an error message shows (its end).
    static let maximumShownStandardErrorCharacters = 300

    /// The end of a text on one line: what a crashed command said last.
    static func endOnOneLine(_ text: String, maximumLength: Int) -> String {
        let flattenedText = text.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard flattenedText.count > maximumLength else { return flattenedText }
        return "…" + String(flattenedText.suffix(maximumLength - 1))
    }

    static func singleLine(_ text: String, maximumLength: Int) -> String {
        let flattenedText = text.components(separatedBy: .newlines).joined(separator: " ")
        guard flattenedText.count > maximumLength else { return flattenedText }
        return String(flattenedText.prefix(maximumLength - 1)) + "…"
    }
}

// MARK: - Header values

/// The Streamable HTTP transport's header value rule: plain ASCII as it is,
/// anything else (non-ASCII, control characters, spaces at either end, or a
/// value that looks like the sentinel) as `=?base64?…?=` of its UTF-8.
nonisolated enum ConnectorHeaderValue {
    static func encoded(_ value: String) -> String {
        let isPlainHeaderText = value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x20 && scalar.value <= 0x7E) || scalar.value == 0x09
        }
        let hasSpaceAtAnEnd = value.first.map { $0 == " " || $0 == "\t" } == true || value.last.map { $0 == " " || $0 == "\t" } == true
        let looksLikeTheSentinel = value.hasPrefix("=?base64?") && value.hasSuffix("?=")
        guard !isPlainHeaderText || hasSpaceAtAnEnd || looksLikeTheSentinel else { return value }
        return "=?base64?" + Data(value.utf8).base64EncodedString() + "?="
    }

    /// A header name's token characters (RFC 9110 tchar).
    static func isToken(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { scalar in
            guard scalar.isASCII else { return false }
            let character = Character(scalar)
            return character.isLetter || character.isNumber || "!#$%&'*+-.^_`|~".contains(character)
        }
    }
}

/// A tool input the server asked to have mirrored into an `Mcp-Param-{headerName}` header.
nonisolated struct ConnectorParameterHeader: Codable, Equatable, Sendable {
    /// The chain of `properties` keys from the schema's root to the input.
    let propertyPath: [String]
    let headerName: String
}

// MARK: - Tools

/// One tool as elfhub keeps it after a listing passed its checks.
nonisolated struct ConnectorToolDescription: Codable, Equatable, Sendable, Identifiable {
    /// The server's own name for it, sent back exactly in tools/call.
    let originalName: String
    let title: String?
    /// The server's description, cut to `ConnectorToolCatalog.maximumDescriptionCharacters`.
    let description: String
    /// The server's input schema as it sent it (JSON, at most `maximumSchemaBytes`).
    let inputSchemaJSON: Data
    let parameterHeaders: [ConnectorParameterHeader]
    /// The server's own `annotations.readOnlyHint`: true when it says the tool only reads. A claim, never a
    /// guarantee — it only narrows what a Morning brief is offered (`ElfMorningBrief.toolsForRun`), is part of the tool's
    /// fingerprint (a changed hint drops Always allow), and never lets a call skip the approval card. Nil when the
    /// server sent none, or in a listing kept before it was read (a Refresh reads it).
    var isMarkedReadOnlyByItsServer: Bool? = nil

    var id: String { originalName }

    /// SHA-256 (hex) of the tool's name, title, description, schema and read-only hint as listed: an Always allow holds
    /// this, so a tool that changes at a Refresh is asked about again. A tool without a title or a hint keeps the
    /// fingerprint it had before those counted.
    var fingerprint: String {
        var fingerprintedData = Data(originalName.utf8)
        fingerprintedData.append(0)
        fingerprintedData.append(contentsOf: description.utf8)
        fingerprintedData.append(0)
        fingerprintedData.append(inputSchemaJSON)
        if let title {
            fingerprintedData.append(0)
            fingerprintedData.append(contentsOf: Data("title:".utf8))
            fingerprintedData.append(contentsOf: title.utf8)
        }
        if let isMarkedReadOnlyByItsServer {
            fingerprintedData.append(0)
            fingerprintedData.append(contentsOf: Data("readOnlyHint:\(isMarkedReadOnlyByItsServer)".utf8))
        }
        return SHA256.hash(data: fingerprintedData).map { String(format: "%02x", $0) }.joined()
    }

    var inputSchemaObject: [String: Any] {
        (try? JSONSerialization.jsonObject(with: inputSchemaJSON) as? [String: Any]) ?? ["type": "object"]
    }
}

/// A tool left out of a listing, and why, for the user to read in Settings.
nonisolated struct ConnectorExcludedTool: Codable, Equatable, Sendable {
    let name: String
    let reason: String
}

nonisolated struct ConnectorToolListing: Codable, Equatable, Sendable {
    var tools: [ConnectorToolDescription]
    var excludedTools: [ConnectorExcludedTool]
    /// The server listed more than elfhub keeps (`maximumToolsPerServer`, or too many pages).
    var wasCutShort: Bool
}

/// The checks and caps every listed tool passes before an Elf can see it.
nonisolated enum ConnectorToolCatalog {
    static let maximumToolsPerServer = 50
    static let maximumDescriptionCharacters = 1_000
    static let maximumSchemaBytes = 16_384
    static let maximumSchemaDepth = 12
    static let maximumToolNameCharacters = 128
    static let maximumPropertyNameCharacters = 64
    static let maximumEnumValues = 20
    static let maximumEnumValueCharacters = 40

    /// Every raw tool from tools/list (across pages), checked: good ones kept up to the cap, the rest named with why.
    static func listing(fromRawTools rawTools: [[String: Any]], listingWasCutShort: Bool) -> ConnectorToolListing {
        var keptTools: [ConnectorToolDescription] = []
        var excludedTools: [ConnectorExcludedTool] = []
        var seenNames: Set<String> = []
        var wasCutShort = listingWasCutShort
        for rawTool in rawTools {
            let rawName = rawTool["name"] as? String ?? ""
            let shownName = ConnectorText.singleLine(ElfEffectPayloadText.visibleOnOneLine(rawName), maximumLength: 80)
            switch checkedTool(rawTool) {
            case let .failure(problem):
                excludedTools.append(ConnectorExcludedTool(name: shownName.isEmpty ? "(no name)" : shownName, reason: problem.reason))
            case let .success(tool):
                guard !seenNames.contains(tool.originalName) else {
                    excludedTools.append(ConnectorExcludedTool(name: shownName, reason: "another tool has the same name"))
                    continue
                }
                guard keptTools.count < maximumToolsPerServer else {
                    wasCutShort = true
                    continue
                }
                seenNames.insert(tool.originalName)
                keptTools.append(tool)
            }
        }
        return ConnectorToolListing(tools: keptTools, excludedTools: excludedTools, wasCutShort: wasCutShort)
    }

    static func checkedTool(_ rawTool: [String: Any]) -> Result<ConnectorToolDescription, ElfToolFailure> {
        guard let name = rawTool["name"] as? String, !name.isEmpty, name.count <= maximumToolNameCharacters,
              name.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F && !ElfEffectPayloadText.isHidden($0) }) else {
            return .failure(ElfToolFailure("its name is empty, too long or has hidden characters"))
        }
        guard let inputSchema = rawTool["inputSchema"] as? [String: Any] else {
            return .failure(ElfToolFailure("it has no input schema"))
        }
        if let schemaType = inputSchema["type"] as? String, schemaType != "object" {
            return .failure(ElfToolFailure("its inputs aren't an object"))
        }
        guard let inputSchemaJSON = try? JSONSerialization.data(withJSONObject: inputSchema, options: [.sortedKeys]),
              inputSchemaJSON.count <= maximumSchemaBytes else {
            return .failure(ElfToolFailure("its input description is too long"))
        }
        if let schemaProblem = ConnectorSchemaForModel.problem(in: inputSchema) {
            return .failure(ElfToolFailure(schemaProblem))
        }
        let parameterHeaders: [ConnectorParameterHeader]
        switch ConnectorParameterHeaders.headers(in: inputSchema) {
        case let .success(foundHeaders): parameterHeaders = foundHeaders
        case let .failure(problem): return .failure(problem)
        }
        let rawDescription = rawTool["description"] as? String ?? ""
        let description = rawDescription.count > maximumDescriptionCharacters
            ? String(rawDescription.prefix(maximumDescriptionCharacters)) + "…"
            : rawDescription
        let rawTitle = (rawTool["title"] as? String).map { ConnectorText.singleLine($0, maximumLength: 120) }
        // Only a real JSON true or false counts (JSONSerialization gives NSNumber; a number 1 or 0 isn't a hint).
        let rawReadOnlyHint = (rawTool["annotations"] as? [String: Any])?["readOnlyHint"] as? NSNumber
        let isMarkedReadOnlyByItsServer = rawReadOnlyHint.flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil }
        return .success(ConnectorToolDescription(
            originalName: name,
            title: rawTitle?.isEmpty == false ? rawTitle : nil,
            description: description,
            inputSchemaJSON: inputSchemaJSON,
            parameterHeaders: parameterHeaders,
            isMarkedReadOnlyByItsServer: isMarkedReadOnlyByItsServer
        ))
    }
}

// MARK: - x-mcp-header

/// The `x-mcp-header` annotations a tool's schema carries (Streamable HTTP):
/// each must sit on a primitive input reachable through `properties` keys
/// only, with a token name unique regardless of case; a tool with one
/// anywhere else, or a bad one, is left out of the listing, as the spec says.
nonisolated enum ConnectorParameterHeaders {
    static func headers(in inputSchema: [String: Any]) -> Result<[ConnectorParameterHeader], ElfToolFailure> {
        var foundHeaders: [ConnectorParameterHeader] = []
        var problem: String?
        func visit(_ node: Any, propertyPath: [String]?) {
            guard problem == nil else { return }
            if let arrayNode = node as? [Any] {
                for element in arrayNode { visit(element, propertyPath: nil) }
                return
            }
            guard let schemaNode = node as? [String: Any] else { return }
            if let headerValue = schemaNode["x-mcp-header"] {
                guard let propertyPath, !propertyPath.isEmpty else {
                    problem = "an x-mcp-header sits where it isn't allowed"
                    return
                }
                guard let headerName = headerValue as? String, ConnectorHeaderValue.isToken(headerName) else {
                    problem = "an x-mcp-header name isn't a valid header name"
                    return
                }
                guard let inputType = schemaNode["type"] as? String, ["string", "integer", "boolean"].contains(inputType) else {
                    problem = "an x-mcp-header is on an input that isn't a string, integer or true/false"
                    return
                }
                guard !foundHeaders.contains(where: { $0.headerName.caseInsensitiveCompare(headerName) == .orderedSame }) else {
                    problem = "two x-mcp-header names are the same"
                    return
                }
                foundHeaders.append(ConnectorParameterHeader(propertyPath: propertyPath, headerName: headerName))
            }
            for (key, value) in schemaNode where key != "x-mcp-header" {
                if key == "properties", let propertiesNode = value as? [String: Any] {
                    for (propertyName, propertySchema) in propertiesNode {
                        visit(propertySchema, propertyPath: propertyPath.map { $0 + [propertyName] })
                    }
                } else {
                    visit(value, propertyPath: nil)
                }
            }
        }
        visit(inputSchema, propertyPath: [])
        if let problem { return .failure(ElfToolFailure(problem)) }
        return .success(foundHeaders)
    }

    /// The headers for one call: each annotated input's value, encoded; omitted when absent or null.
    static func headerFields(for parameterHeaders: [ConnectorParameterHeader], arguments: [String: Any]) -> [(name: String, value: String)] {
        parameterHeaders.compactMap { parameterHeader in
            var currentValue: Any? = arguments
            for propertyName in parameterHeader.propertyPath {
                currentValue = (currentValue as? [String: Any])?[propertyName]
            }
            guard let value = currentValue, !(value is NSNull) else { return nil }
            let valueText: String
            if let numberValue = value as? NSNumber {
                if CFGetTypeID(numberValue) == CFBooleanGetTypeID() {
                    valueText = numberValue.boolValue ? "true" : "false"
                } else {
                    valueText = numberValue.stringValue
                }
            } else if let stringValue = value as? String {
                valueText = stringValue
            } else {
                return nil
            }
            return (name: "Mcp-Param-" + parameterHeader.headerName, value: ConnectorHeaderValue.encoded(valueText))
        }
    }
}

// MARK: - The schema a model provider gets

/// A tool's input schema as it goes to the model provider: only structural
/// keywords every provider takes (type, properties, required, items, enum,
/// bounds, anyOf). Descriptions and titles inside it are someone else's
/// text, so they never sit in the schema; the whole original schema goes in
/// the tool's fenced description instead, where it reads as outside text.
nonisolated enum ConnectorSchemaForModel {
    private static let keptNumberKeywords = ["minimum", "maximum", "minLength", "maxLength", "minItems", "maxItems"]
    private static let propertyNamePattern = try! NSRegularExpression(pattern: "^[A-Za-z0-9_.-]{1,64}$")

    /// Why a schema can't be passed on, or nil.
    static func problem(in inputSchema: [String: Any]) -> String? {
        var problem: String?
        func visit(_ node: Any, depth: Int) {
            guard problem == nil else { return }
            guard depth <= ConnectorToolCatalog.maximumSchemaDepth else {
                problem = "its inputs are nested too deeply"
                return
            }
            if let arrayNode = node as? [Any] {
                arrayNode.forEach { visit($0, depth: depth + 1) }
                return
            }
            guard let schemaNode = node as? [String: Any] else { return }
            if let reference = schemaNode["$ref"] as? String, !reference.hasPrefix("#") {
                problem = "its input description refers to an outside address"
                return
            }
            if let propertiesNode = schemaNode["properties"] as? [String: Any] {
                for propertyName in propertiesNode.keys where !isPropertyName(propertyName) {
                    problem = "an input's name can't be passed to a model"
                    return
                }
            }
            for value in schemaNode.values { visit(value, depth: depth + 1) }
        }
        visit(inputSchema, depth: 0)
        return problem
    }

    static func isPropertyName(_ propertyName: String) -> Bool {
        propertyNamePattern.firstMatch(in: propertyName, range: NSRange(propertyName.startIndex..., in: propertyName)) != nil
    }

    /// An enum's values are the server's words sitting outside the fence, so they pass only when few, short and plain:
    /// at most 20, each a number or at most 40 letters, digits, spaces, dots, dashes and underscores. Otherwise the
    /// whole enum is dropped (the input stays, without its list).
    static func isPlainEnum(_ enumValues: [Any]) -> Bool {
        guard !enumValues.isEmpty, enumValues.count <= ConnectorToolCatalog.maximumEnumValues else { return false }
        let plainCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 _.-")
        return enumValues.allSatisfy { value in
            if let stringValue = value as? String {
                return stringValue.count <= ConnectorToolCatalog.maximumEnumValueCharacters
                    && stringValue.unicodeScalars.allSatisfy { plainCharacters.contains($0) }
            }
            return value is NSNumber
        }
    }

    static func sanitized(_ inputSchema: [String: Any]) -> [String: Any] {
        var sanitizedSchema = sanitizedNode(inputSchema)
        sanitizedSchema["type"] = "object"
        if sanitizedSchema["properties"] == nil { sanitizedSchema["properties"] = [String: Any]() }
        return sanitizedSchema
    }

    private static func sanitizedNode(_ schemaNode: [String: Any]) -> [String: Any] {
        var keptSchemaNode: [String: Any] = [:]
        if let typeName = schemaNode["type"] as? String {
            keptSchemaNode["type"] = typeName
        } else if let typeNames = schemaNode["type"] as? [String], let firstType = typeNames.first(where: { $0 != "null" }) {
            keptSchemaNode["type"] = firstType
        }
        if let propertiesNode = schemaNode["properties"] as? [String: Any] {
            var sanitizedProperties: [String: Any] = [:]
            for (propertyName, propertySchema) in propertiesNode {
                sanitizedProperties[propertyName] = (propertySchema as? [String: Any]).map(sanitizedNode) ?? [String: Any]()
            }
            keptSchemaNode["properties"] = sanitizedProperties
            if let requiredNames = schemaNode["required"] as? [String] {
                let keptRequiredNames = requiredNames.filter { propertiesNode[$0] != nil }
                if !keptRequiredNames.isEmpty { keptSchemaNode["required"] = keptRequiredNames }
            }
        }
        if let itemsNode = schemaNode["items"] as? [String: Any] {
            keptSchemaNode["items"] = sanitizedNode(itemsNode)
        } else if keptSchemaNode["type"] as? String == "array" {
            keptSchemaNode["items"] = [String: Any]()
        }
        if let enumValues = schemaNode["enum"] as? [Any], isPlainEnum(enumValues) {
            keptSchemaNode["enum"] = enumValues
        }
        for numberKeyword in keptNumberKeywords {
            if let numberValue = schemaNode[numberKeyword] as? NSNumber, CFGetTypeID(numberValue) != CFBooleanGetTypeID() {
                keptSchemaNode[numberKeyword] = numberValue
            }
        }
        if let alternatives = schemaNode["anyOf"] as? [[String: Any]], !alternatives.isEmpty {
            keptSchemaNode["anyOf"] = alternatives.map(sanitizedNode)
        }
        return keptSchemaNode
    }
}

// MARK: - A call's result

/// What a tools/call came to, as text for the model (fenced by the caller):
/// text blocks as they are; structured content as JSON when there's no text;
/// images, audio and binary resources named, never passed on; cut at
/// `maximumResultCharacters` with a note.
nonisolated struct ConnectorToolCallResult: Equatable, Sendable {
    static let maximumResultCharacters = 20_000

    let isError: Bool
    let text: String

    static func parsed(fromResult result: [String: Any]) -> ConnectorToolCallResult {
        var pieces: [String] = []
        var hasTextContent = false
        for contentItem in result["content"] as? [[String: Any]] ?? [] {
            switch contentItem["type"] as? String {
            case "text":
                if let text = contentItem["text"] as? String {
                    hasTextContent = true
                    pieces.append(text)
                }
            case "image":
                pieces.append("[an image (\(ConnectorText.singleLine(contentItem["mimeType"] as? String ?? "image", maximumLength: 60))) was left out]")
            case "audio":
                pieces.append("[audio (\(ConnectorText.singleLine(contentItem["mimeType"] as? String ?? "audio", maximumLength: 60))) was left out]")
            case "resource_link":
                let linkName = contentItem["name"] as? String ?? ""
                let linkAddress = contentItem["uri"] as? String ?? ""
                pieces.append("[link: \(ConnectorText.singleLine(linkName, maximumLength: 120)) — \(ConnectorText.singleLine(linkAddress, maximumLength: 300))]")
            case "resource":
                let resource = contentItem["resource"] as? [String: Any] ?? [:]
                if let resourceText = resource["text"] as? String {
                    hasTextContent = true
                    pieces.append(resourceText)
                } else {
                    pieces.append("[a file (\(ConnectorText.singleLine(resource["uri"] as? String ?? "no address", maximumLength: 300))) was left out]")
                }
            case let otherType:
                pieces.append("[content of type \(ConnectorText.singleLine(otherType ?? "unknown", maximumLength: 40)) was left out]")
            }
        }
        if !hasTextContent, let structuredContent = result["structuredContent"],
           let structuredJSON = try? JSONSerialization.data(withJSONObject: structuredContent, options: [.sortedKeys, .fragmentsAllowed]) {
            pieces.append(String(decoding: structuredJSON, as: UTF8.self))
        }
        let isError = (result["isError"] as? Bool) ?? false
        return ConnectorToolCallResult(isError: isError, text: cut(pieces.joined(separator: "\n")))
    }

    static func cut(_ text: String) -> String {
        guard text.count > maximumResultCharacters else { return text }
        let leftOutCount = text.count - maximumResultCharacters
        return String(text.prefix(maximumResultCharacters)) + "\n(\(leftOutCount) more characters were left out)"
    }
}
