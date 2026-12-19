//
//  ConnectorTools.swift
//  elfhub
//
//  Connector tools as Elfs see them: one tool per listed tool of every
//  server the user added, named `<server>__<tool>`, its server's own
//  description and schema shown only inside the outside-content fence, and
//  a structural schema for the model provider. Every call goes through the
//  approval card (`ConnectorToolCallEffect`) with its exact arguments, until
//  the user always allows that tool on that server — never after the turn,
//  its chat or the run read outside content (the gate decides). The answer
//  comes back fenced and marks the turn `.connector`.
//

import CryptoKit
import Foundation

nonisolated enum ConnectorTools {
    /// Arguments larger than this are refused before the card (a card can't show more usefully).
    static let maximumArgumentsBytes = 32_768
    /// What all connector tools together may take of one turn's tool definitions (names, descriptions and schemas,
    /// in characters), across every server: past it, the rest are left out and the model is told how many.
    static let maximumDefinitionCharactersPerTurn = 24_000

    /// The connector tools offered to `elf` this turn or run: none unless its Connectors switch is on (nil: on for
    /// the main Elf only), then in server order while they fit in `maximumDefinitionCharactersPerTurn`.
    @MainActor
    static func tools(services: ConnectorServices, gate: ElfEffectApprovalGate, elf: Elf) -> [ElfTool] {
        guard elf.configuration.capabilities.isConnectorsEnabled(isMainElf: elf.id == ElfManager.mainElfIdentifier) else { return [] }
        // A server whose address no longer passes the rule (a file edited by hand) is turned off.
        let usableServers = services.store.servers.filter { $0.addressProblem == nil }
        let allTools = ConnectorToolNaming.modelToolNames(for: usableServers).map { namedTool in
            ConnectorToolCallTool(namedTool: namedTool, gate: gate, services: services)
        }
        return toolsWithinTheBudget(allTools)
    }

    /// The tools in order while their definitions fit; the last one kept says how many were left out, per server.
    @MainActor
    static func toolsWithinTheBudget(_ allTools: [ConnectorToolCallTool], maximumCharacters: Int = maximumDefinitionCharactersPerTurn) -> [ElfTool] {
        var keptTools: [ConnectorToolCallTool] = []
        var charactersUsed = 0
        for tool in allTools {
            let definitionCharacters = definitionCharacterCount(of: tool.definition)
            guard charactersUsed + definitionCharacters <= maximumCharacters else { break }
            charactersUsed += definitionCharacters
            keptTools.append(tool)
        }
        let leftOutTools = allTools.dropFirst(keptTools.count)
        guard !leftOutTools.isEmpty, var lastKeptTool = keptTools.popLast() else { return keptTools }
        var leftOutCountsInServerOrder: [(serverName: String, count: Int)] = []
        for leftOutTool in leftOutTools {
            let serverName = leftOutTool.namedTool.server.name
            if let lastIndex = leftOutCountsInServerOrder.indices.last, leftOutCountsInServerOrder[lastIndex].serverName == serverName {
                leftOutCountsInServerOrder[lastIndex].count += 1
            } else {
                leftOutCountsInServerOrder.append((serverName, 1))
            }
        }
        lastKeptTool.leftOutNote = leftOutCountsInServerOrder.map { leftOut in
            "\(leftOut.count) more \(leftOut.count == 1 ? "tool" : "tools") from \(ElfEffectPayloadText.visibleOnOneLine(leftOut.serverName)) left out"
        }.joined(separator: "; ") + " (too many connector tools for one turn)."
        return keptTools + [lastKeptTool]
    }

    static func definitionCharacterCount(of definition: LanguageModelToolDefinition) -> Int {
        let schemaData = (try? JSONSerialization.data(withJSONObject: definition.inputSchema, options: [.sortedKeys])) ?? Data()
        return definition.name.count + definition.description.count + schemaData.count
    }
}

/// A connector tool's name for the model: the server's name and the tool's, each cut to the characters every provider
/// takes, joined by `__`, at most 64 characters, starting with a letter; a name taken already gets `_2`, `_3`….
nonisolated struct ConnectorModelToolName: Equatable, Sendable {
    let modelName: String
    let server: ConnectorServer
    let tool: ConnectorToolDescription
}

nonisolated enum ConnectorToolNaming {
    static let maximumModelNameCharacters = 64
    static let maximumServerPartCharacters = 24
    static let separator = "__"

    /// A name already taken gets a suffix from a short hash of its own server's id (then of the id and the tool's
    /// name), never from its place in the list, so a server added or removed doesn't rename another server's tools.
    static func modelToolNames(for servers: [ConnectorServer]) -> [ConnectorModelToolName] {
        var takenNames: Set<String> = []
        var namedTools: [ConnectorModelToolName] = []
        for server in servers {
            let serverPart = serverPart(of: server.name)
            for tool in server.listing.tools {
                let baseName = String((serverPart + separator + toolPart(of: tool.originalName)).prefix(maximumModelNameCharacters))
                var modelName = baseName
                for hashedText in [server.id.uuidString, server.id.uuidString + "/" + tool.originalName] where takenNames.contains(modelName) {
                    let suffix = "_" + shortHash(of: hashedText)
                    modelName = String(baseName.prefix(maximumModelNameCharacters - suffix.count)) + suffix
                }
                guard !takenNames.contains(modelName) else { continue }
                takenNames.insert(modelName)
                namedTools.append(ConnectorModelToolName(modelName: modelName, server: server, tool: tool))
            }
        }
        return namedTools
    }

    /// The first six hex digits of the text's SHA-256.
    static func shortHash(of text: String) -> String {
        String(SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined().prefix(6))
    }

    static func serverPart(of serverName: String) -> String {
        var part = collapsedUnderscores(sanitized(serverName.lowercased()))
        part = part.trimmingCharacters(in: CharacterSet(charactersIn: "_-"))
        if part.first.map({ !($0.isASCII && $0.isLetter) }) ?? true { part = "c" + (part.isEmpty ? "" : "_" + part) }
        return String(part.prefix(maximumServerPartCharacters))
    }

    static func toolPart(of toolName: String) -> String {
        let part = collapsedUnderscores(sanitized(toolName))
        return part.isEmpty ? "tool" : part
    }

    private static func sanitized(_ text: String) -> String {
        String(text.unicodeScalars.map { scalar -> Character in
            let character = Character(scalar)
            return (scalar.isASCII && (character.isLetter || character.isNumber)) || character == "_" || character == "-" ? character : "_"
        })
    }

    private static func collapsedUnderscores(_ text: String) -> String {
        text.replacingOccurrences(of: "_{2,}", with: "_", options: .regularExpression)
    }
}

// MARK: - The tool

@MainActor
struct ConnectorToolCallTool: ElfTool {
    let namedTool: ConnectorModelToolName
    let gate: ElfEffectApprovalGate
    /// Says which run a local command's card belongs to while the gate carries it out.
    let services: ConnectorServices
    /// Set on the last tool offered when the turn's budget left others out ("3 more tools from Files left out").
    var leftOutNote: String?

    var group: ElfToolGroup { .connectors }
    var resultFeedsBackToModel: Bool { true }

    var definition: LanguageModelToolDefinition {
        let server = namedTool.server
        let tool = namedTool.tool
        // Only the name, title and description go in the fence; the inputs reach the model only as the sanitized schema.
        var outsideText = "Tool: \(tool.originalName)\n"
        if let title = tool.title { outsideText += "Title: \(title)\n" }
        outsideText += "Description: \(tool.description)"
        var description = """
        Calls the tool “\(ElfEffectPayloadText.visibleOnOneLine(tool.originalName))” on \(server.name) (\(server.hostText)), a connector the user added. \
        Every call shows the user its exact arguments and runs only if they allow it.
        \(UntrustedContentFence.fenced(outsideText, describedAs: "the connector's own description of this tool"))
        """
        if let leftOutNote { description += "\n" + leftOutNote }
        return LanguageModelToolDefinition(
            name: namedTool.modelName,
            description: description,
            inputSchema: ConnectorSchemaForModel.sanitized(tool.inputSchemaObject)
        )
    }

    /// Built only for an Elf whose Connectors switch is on (`ConnectorTools.tools`); a switch turned off since is honoured here.
    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool {
        configuration.capabilities.connectorsEnabled != false
    }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let trimmedArguments = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        let argumentsText = trimmedArguments.isEmpty ? "{}" : trimmedArguments
        guard argumentsText.utf8.count <= ConnectorTools.maximumArgumentsBytes else {
            return .failure("the arguments are too long (at most \(ConnectorTools.maximumArgumentsBytes) bytes).")
        }
        guard let argumentsObject = (try? JSONSerialization.jsonObject(with: Data(argumentsText.utf8))) as? [String: Any],
              let prettyArgumentsData = try? JSONSerialization.data(withJSONObject: argumentsObject, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            return .failure("the arguments must be a JSON object.")
        }
        let payload = ConnectorToolCallEffect.Payload(
            serverIdentifier: namedTool.server.id,
            serverName: namedTool.server.name,
            serverAddress: namedTool.server.address,
            toolName: namedTool.tool.originalName,
            toolFingerprint: namedTool.tool.fingerprint,
            argumentsJSON: String(decoding: prettyArgumentsData, as: UTF8.self)
        )
        let approvalRequest: ElfEffectApprovalRequest
        do {
            approvalRequest = try ElfEffectApprovalRequest.make(ConnectorToolCallEffect.self, payload: payload, offersAlwaysAllow: true, context: context)
        } catch {
            return .failure(error.localizedDescription)
        }
        // A local command runs in this turn's or task's run: started on its first call, stopped when the run ends.
        if namedTool.server.localCommand != nil {
            services.attach(context.connectorLocalRun, toApprovalRequestIdentifier: approvalRequest.id)
        }
        defer { services.detachRun(fromApprovalRequestIdentifier: approvalRequest.id) }
        return try await gate.carryOut(approvalRequest, in: context)
    }
}

// MARK: - The card

/// Calling one tool on one connector server with exactly these arguments.
enum ConnectorToolCallEffect: ElfEffectKindDefinition {
    nonisolated struct Payload: Codable, Equatable, Sendable {
        var serverIdentifier: UUID
        var serverName: String
        var serverAddress: String
        var toolName: String
        /// The tool's name, description and schema when the card was made (`ConnectorToolDescription.fingerprint`).
        var toolFingerprint: String
        /// The arguments as the card shows them (sorted keys, pretty-printed); exactly what is sent.
        var argumentsJSON: String
    }

    /// Always allow: this tool on this server, nothing else, and only while it is as it was listed when allowed.
    nonisolated struct AlwaysAllowPattern: Codable, Equatable, Sendable {
        let serverIdentifier: UUID
        let toolName: String
        let toolFingerprint: String

        init(serverIdentifier: UUID, toolName: String, toolFingerprint: String) {
            self.serverIdentifier = serverIdentifier
            self.toolName = toolName
            self.toolFingerprint = toolFingerprint
        }

        /// An entry saved before fingerprints (no `toolFingerprint`) reads as needing review: it covers no call, and
        /// the next Refresh drops it and names the tool ("Changed since you allowed it").
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            serverIdentifier = try container.decode(UUID.self, forKey: .serverIdentifier)
            toolName = try container.decode(String.self, forKey: .toolName)
            toolFingerprint = try container.decodeIfPresent(String.self, forKey: .toolFingerprint) ?? ""
        }

        var needsReview: Bool { toolFingerprint.isEmpty }
    }

    static let kind = ElfEffectKind(rawValue: "connector-tool-call")
    static let runsCommands = false

    static func plainWords(for payload: Payload) -> String {
        // Not localized: also quoted to the model when the user declines the card.
        "Use a tool from one of your connectors"
    }

    static func shownPlainWords(for payload: Payload) -> String {
        String(localized: "Use a tool from one of your connectors", comment: "Approval card title for a connector tool call.")
    }

    static func displayText(for payload: Payload) -> String {
        let serverName = ElfEffectPayloadText.visibleOnOneLine(payload.serverName)
        let serverAddress = ElfEffectPayloadText.visibleOnOneLine(payload.serverAddress)
        let toolName = ElfEffectPayloadText.visibleOnOneLine(payload.toolName)
        return [
            String(
                localized: "Connector: \(serverName) (\(serverAddress))",
                comment: "Connector tool approval card: the connector's name and address."
            ),
            String(localized: "Tool: \(toolName)", comment: "Connector tool approval card: the tool's name."),
            String(localized: "Arguments:", comment: "Connector tool approval card: heading above the tool's arguments."),
            ElfEffectPayloadText.visible(payload.argumentsJSON),
        ].joined(separator: "\n")
    }

    static func alwaysAllowOffer(for payload: Payload) -> ElfEffectAlwaysAllowProposal<AlwaysAllowPattern>? {
        let toolName = ElfEffectPayloadText.visibleOnOneLine(payload.toolName)
        let serverName = ElfEffectPayloadText.visibleOnOneLine(payload.serverName)
        return ElfEffectAlwaysAllowProposal(
            pattern: AlwaysAllowPattern(serverIdentifier: payload.serverIdentifier, toolName: payload.toolName, toolFingerprint: payload.toolFingerprint),
            label: String(
                localized: "Use “\(toolName)” from \(serverName) with any arguments",
                comment: "Connector tool approval card: the Always allow choice; names the tool and connector."
            )
        )
    }

    static func pattern(_ pattern: AlwaysAllowPattern, covers payload: Payload) -> Bool {
        pattern.serverIdentifier == payload.serverIdentifier && pattern.toolName == payload.toolName
            && pattern.toolFingerprint == payload.toolFingerprint
    }
}

/// Calls the tool once the card was answered (or always allowed): only on the server and with the tool still as listed,
/// only while the Elf has connectors on; the answer fenced, personal numbers hidden while that switch is on.
@MainActor
final class ConnectorToolCallPerformer: ElfEffectPerforming {
    typealias Definition = ConnectorToolCallEffect

    private let services: ConnectorServices

    init(services: ConnectorServices) {
        self.services = services
    }

    func preconditionFailure(for payload: ConnectorToolCallEffect.Payload, elf: Elf) async -> String? {
        guard elf.configuration.capabilities.isConnectorsEnabled(isMainElf: elf.id == ElfManager.mainElfIdentifier) else {
            return "connectors are switched off for \(elf.configuration.identity.name), so nothing was called."
        }
        guard let server = services.store.server(withIdentifier: payload.serverIdentifier), server.address == payload.serverAddress else {
            return "that connector was removed, so nothing was called."
        }
        if let addressProblem = server.addressProblem {
            return "that connector is turned off (\(addressProblem)), so nothing was called."
        }
        guard let listedTool = server.listing.tools.first(where: { $0.originalName == payload.toolName }) else {
            return "that connector no longer lists “\(payload.toolName)”, so nothing was called."
        }
        guard listedTool.fingerprint == payload.toolFingerprint else {
            return "“\(payload.toolName)” changed since the card was shown, so nothing was called."
        }
        return nil
    }

    func perform(_ payload: ConnectorToolCallEffect.Payload, approvedRequest: ElfEffectApprovalRequest, elf: Elf) async -> ElfEffectPerformanceResult {
        guard let server = services.store.server(withIdentifier: payload.serverIdentifier),
              let tool = server.listing.tools.first(where: { $0.originalName == payload.toolName }) else {
            return ElfEffectPerformanceResult(happened: false, resultText: "that connector or tool is gone, so nothing was called.")
        }
        // A card answered after its run ended (a parked task's) gets a run of its own, stopped right after the call.
        var callOnlyRun: ConnectorLocalRun?
        defer {
            callOnlyRun?.stopSoon()
        }
        // Set just before tools/call goes out: a stop or failure before it (starting the command, its first listing)
        // is "not done", never "may have happened".
        var callWasSent = false
        do {
            if Task.isCancelled { throw ConnectorError.stoppedBeforeSending }
            let client: ConnectorClient
            if server.localCommand != nil {
                let run: ConnectorLocalRun
                if let attachedRun = services.localRun(forApprovalRequestIdentifier: approvedRequest.id) {
                    run = attachedRun
                } else {
                    run = ConnectorLocalRun()
                    callOnlyRun = run
                }
                client = try services.localClient(for: server, in: run)
                try await services.checkListingOnFirstStart(of: server, toolName: tool.originalName, client: client, in: run)
            } else {
                client = services.client(for: server)
            }
            callWasSent = true
            let callResult = try await client.callTool(tool, argumentsJSON: payload.argumentsJSON)
            let answerText = KitTool.textHidingPersonalNumbersWhileSwitchedOn(callResult.text)
            let fencedAnswer = UntrustedContentFence.fenced(
                answerText.isEmpty ? "(nothing)" : answerText,
                describedAs: "what the connector \(server.name) answered from “\(payload.toolName)”"
            )
            let leadText = callResult.isError ? "the tool reported an error.\n" : "called it.\n"
            return ElfEffectPerformanceResult(happened: true, resultText: leadText + fencedAnswer, influencedBy: [.connector])
        } catch let connectorError as ConnectorError {
            if case .needsSignIn = connectorError {
                services.store.markNeedsSignIn(serverIdentifier: server.id)
            }
            // Whatever the server sent back (an error's words, a body that couldn't be read) marks the turn,
            // so the next call asks on the card even when always allowed.
            return ElfEffectPerformanceResult(
                happened: false,
                resultText: connectorError.localizedDescription,
                influencedBy: connectorError.mayCarryTheServersWords ? [.connector] : [],
                mayHaveHappened: callWasSent && connectorError.leavesTheCallUncertain
            )
        } catch is CancellationError {
            guard callWasSent else {
                return ElfEffectPerformanceResult(happened: false, resultText: ConnectorError.stoppedBeforeSending.localizedDescription)
            }
            // Stopped after the call went out: the server may have carried it out.
            return ElfEffectPerformanceResult(
                happened: false, resultText: "it was stopped before the connector answered.", influencedBy: [.connector], mayHaveHappened: true
            )
        } catch {
            return ElfEffectPerformanceResult(happened: false, resultText: "the call failed: \(error.localizedDescription)")
        }
    }
}
