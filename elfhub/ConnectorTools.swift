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

import Foundation

nonisolated enum ConnectorTools {
    /// Arguments larger than this are refused before the card (a card can't show more usefully).
    static let maximumArgumentsBytes = 32_768

    @MainActor
    static func tools(services: ConnectorServices, gate: ElfEffectApprovalGate) -> [ElfTool] {
        ConnectorToolNaming.modelToolNames(for: services.store.servers).map { namedTool in
            ConnectorToolCallTool(namedTool: namedTool, gate: gate)
        }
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

    static func modelToolNames(for servers: [ConnectorServer]) -> [ConnectorModelToolName] {
        var takenNames: Set<String> = []
        var namedTools: [ConnectorModelToolName] = []
        for server in servers {
            let serverPart = serverPart(of: server.name)
            for tool in server.listing.tools {
                let baseName = String((serverPart + separator + toolPart(of: tool.originalName)).prefix(maximumModelNameCharacters))
                var modelName = baseName
                var suffixNumber = 2
                while takenNames.contains(modelName) {
                    let suffix = "_\(suffixNumber)"
                    modelName = String(baseName.prefix(maximumModelNameCharacters - suffix.count)) + suffix
                    suffixNumber += 1
                }
                takenNames.insert(modelName)
                namedTools.append(ConnectorModelToolName(modelName: modelName, server: server, tool: tool))
            }
        }
        return namedTools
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

    var group: ElfToolGroup { .connectors }
    var resultFeedsBackToModel: Bool { true }

    var definition: LanguageModelToolDefinition {
        let server = namedTool.server
        let tool = namedTool.tool
        let schemaText = String(decoding: tool.inputSchemaJSON, as: UTF8.self)
        var outsideText = "Tool: \(tool.originalName)\n"
        if let title = tool.title { outsideText += "Title: \(title)\n" }
        outsideText += "Description: \(tool.description)\nInputs (JSON schema): \(schemaText)"
        let description = """
        Calls the tool “\(ElfEffectPayloadText.visibleOnOneLine(tool.originalName))” on \(server.name) (\(server.hostText)), a connector the user added. \
        Every call shows the user its exact arguments and runs only if they allow it.
        \(UntrustedContentFence.fenced(outsideText, describedAs: "the connector's own description of this tool"))
        """
        return LanguageModelToolDefinition(
            name: namedTool.modelName,
            description: description,
            inputSchema: ConnectorSchemaForModel.sanitized(tool.inputSchemaObject)
        )
    }

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool {
        configuration.capabilities.isConnectorsEnabled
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
            argumentsJSON: String(decoding: prettyArgumentsData, as: UTF8.self)
        )
        let approvalRequest: ElfEffectApprovalRequest
        do {
            approvalRequest = try ElfEffectApprovalRequest.make(ConnectorToolCallEffect.self, payload: payload, offersAlwaysAllow: true, context: context)
        } catch {
            return .failure(error.localizedDescription)
        }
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
        /// The arguments as the card shows them (sorted keys, pretty-printed); exactly what is sent.
        var argumentsJSON: String
    }

    /// Always allow: this tool on this server, nothing else.
    nonisolated struct AlwaysAllowPattern: Codable, Equatable, Sendable {
        let serverIdentifier: UUID
        let toolName: String
    }

    static let kind = ElfEffectKind(rawValue: "connector-tool-call")
    static let runsCommands = false

    static func plainWords(for payload: Payload) -> String {
        "Use a tool from one of your connectors"
    }

    static func displayText(for payload: Payload) -> String {
        [
            "Connector: \(ElfEffectPayloadText.visibleOnOneLine(payload.serverName)) (\(ElfEffectPayloadText.visibleOnOneLine(payload.serverAddress)))",
            "Tool: \(ElfEffectPayloadText.visibleOnOneLine(payload.toolName))",
            "Arguments:",
            payload.argumentsJSON,
        ].joined(separator: "\n")
    }

    static func alwaysAllowOffer(for payload: Payload) -> ElfEffectAlwaysAllowProposal<AlwaysAllowPattern>? {
        ElfEffectAlwaysAllowProposal(
            pattern: AlwaysAllowPattern(serverIdentifier: payload.serverIdentifier, toolName: payload.toolName),
            label: "Use “\(ElfEffectPayloadText.visibleOnOneLine(payload.toolName))” from \(ElfEffectPayloadText.visibleOnOneLine(payload.serverName)) with any arguments"
        )
    }

    static func pattern(_ pattern: AlwaysAllowPattern, covers payload: Payload) -> Bool {
        pattern.serverIdentifier == payload.serverIdentifier && pattern.toolName == payload.toolName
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
        guard elf.configuration.capabilities.isConnectorsEnabled else {
            return "connectors are switched off for \(elf.configuration.identity.name), so nothing was called."
        }
        guard let server = services.store.server(withIdentifier: payload.serverIdentifier), server.address == payload.serverAddress else {
            return "that connector was removed, so nothing was called."
        }
        guard server.listing.tools.contains(where: { $0.originalName == payload.toolName }) else {
            return "that connector no longer lists “\(payload.toolName)”, so nothing was called."
        }
        return nil
    }

    func perform(_ payload: ConnectorToolCallEffect.Payload, approvedRequest: ElfEffectApprovalRequest, elf: Elf) async -> ElfEffectPerformanceResult {
        guard let server = services.store.server(withIdentifier: payload.serverIdentifier),
              let tool = server.listing.tools.first(where: { $0.originalName == payload.toolName }) else {
            return ElfEffectPerformanceResult(happened: false, resultText: "that connector or tool is gone, so nothing was called.")
        }
        do {
            let callResult = try await services.client(for: server).callTool(tool, argumentsJSON: payload.argumentsJSON)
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
                mayHaveHappened: connectorError.leavesTheCallUncertain
            )
        } catch is CancellationError {
            // Stopped after the call went out: the server may have carried it out.
            return ElfEffectPerformanceResult(
                happened: false, resultText: "it was stopped before the connector answered.", influencedBy: [.connector], mayHaveHappened: true
            )
        } catch {
            return ElfEffectPerformanceResult(happened: false, resultText: "the call failed: \(error.localizedDescription)")
        }
    }
}
