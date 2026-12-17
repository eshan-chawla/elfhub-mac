//
//  ModelCapabilityCheck.swift
//  elfhub
//
//  When the user saves a model on an OpenAI-compatible endpoint, three tiny
//  requests to the service they chose find out what the model really does:
//  answer, call a tool, and see an image. "Uses tools" and "sees your
//  screen" are then set from the result instead of guessed — a text-only
//  model that is sent a screenshot with every message rejects it. A probe
//  cut off at its token budget (a reasoning model that thought too long)
//  proves nothing either way, so it leaves that capability as it was.
//

import AppKit
import Foundation

/// What the check found; nil for a capability whose probe was cut off at its
/// token budget before it answered (inconclusive: the draft keeps its value).
struct ModelCapabilityCheckResult: Equatable {
    var usesTools: Bool?
    var seesImages: Bool?
}

/// The colour of the image probe's square, picked anew for each check so a
/// model that can't see can't pass by guessing the usual answer.
enum ModelCapabilityProbeColour: String, CaseIterable {
    case red
    case green
    case blue
    case yellow
    case orange
    case purple

    /// The word the model must answer with.
    var name: String { rawValue }

    static func random() -> ModelCapabilityProbeColour {
        allCases.randomElement() ?? .red
    }

    private var deviceRGBComponents: (red: CGFloat, green: CGFloat, blue: CGFloat) {
        switch self {
        case .red: return (1, 0, 0)
        case .green: return (0, 0.8, 0)
        case .blue: return (0, 0, 1)
        case .yellow: return (1, 1, 0)
        case .orange: return (1, 0.55, 0)
        case .purple: return (0.5, 0, 0.5)
        }
    }

    /// A 64×64 square of this colour.
    var squarePNGData: Data {
        let sideInPixels = 64
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: sideInPixels,
            pixelsHigh: sideInPixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return Data() }
        let components = deviceRGBComponents
        let squareColour = NSColor(deviceRed: components.red, green: components.green, blue: components.blue, alpha: 1)
        for pixelRow in 0..<sideInPixels {
            for pixelColumn in 0..<sideInPixels {
                bitmap.setColor(squareColour, atX: pixelColumn, y: pixelRow)
            }
        }
        return bitmap.representation(using: .png, properties: [:]) ?? Data()
    }
}

enum ModelCapabilityCheckStage: Equatable {
    case answering
    case usingTools
    case seeingImages
}

struct ModelCapabilityChecker {
    static let probeToolName = "report_ready"

    /// The probes ask for one word or one tool call, but reasoning models
    /// (Grok 4, gpt-oss, Qwen3, R1) count their thinking toward this budget,
    /// so it leaves room for that.
    static let probeMaxOutputTokens = 4096

    let makeProvider: (ProviderConfiguration) throws -> LanguageModelProvider
    /// Picks the image probe's colour; tests pass a fixed one.
    var chooseProbeColour: () -> ModelCapabilityProbeColour = { ModelCapabilityProbeColour.random() }

    static func live(apiKey: String?) -> ModelCapabilityChecker {
        ModelCapabilityChecker(makeProvider: { configuration in
            try ProviderConfigurationStore.makeProvider(for: configuration, apiKey: apiKey)
        })
    }

    /// Only OpenAI-compatible endpoints are unknown quantities; Claude and
    /// Gemini capabilities are known from the service.
    static func needsCheck(_ configuration: ProviderConfiguration) -> Bool {
        configuration.kind == .openAICompatible
    }

    /// Runs the three probes. A failure of the plain answer is thrown so the
    /// user sees why (bad key, wrong address); a failure of the tool or
    /// image probe only means the model can't do that. Cancellation is
    /// always rethrown.
    @MainActor
    func check(
        _ configuration: ProviderConfiguration,
        onStage: @MainActor (ModelCapabilityCheckStage) -> Void
    ) async throws -> ModelCapabilityCheckResult {
        onStage(.answering)
        let answeringProvider = try makeProvider(configuration)
        _ = try await answeringProvider.streamResponse(
            LanguageModelRequest(
                systemPrompt: "Reply with exactly: ok",
                userText: "connection test",
                maxOutputTokens: Self.probeMaxOutputTokens
            ),
            onStreamEvent: { _ in }
        )

        onStage(.usingTools)
        let usesTools = try await probeToolCalling(configuration)

        onStage(.seeingImages)
        let seesImages = try await probeImageSight(configuration)

        return ModelCapabilityCheckResult(usesTools: usesTools, seesImages: seesImages)
    }

    /// The square's colour as a whole word ("red", not "bored"); any other
    /// colour's name doesn't count.
    static func seesImage(inReply reply: String, probeColour: ModelCapabilityProbeColour) -> Bool {
        let words = reply.lowercased().components(separatedBy: CharacterSet.letters.inverted)
        return words.contains(probeColour.name)
    }

    /// A probe that didn't pass proves "no" only when the model finished; one
    /// cut off at the token limit may not have reached its answer yet.
    private static func probeOutcome(passed: Bool, response: LanguageModelResponse) -> Bool? {
        if passed { return true }
        return response.stopReason == .outputTokenLimit ? nil : false
    }

    // MARK: - Probes

    /// A cancel during a request usually surfaces as URLError(.cancelled),
    /// not CancellationError; either must stop the check instead of
    /// counting as "the model can't".
    private static func rethrowIfCancelled(_ error: Error) throws {
        if error is CancellationError { throw CancellationError() }
        if let urlError = error as? URLError, urlError.code == .cancelled { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func probeToolCalling(_ configuration: ProviderConfiguration) async throws -> Bool? {
        // Providers that read the flag need it set to offer tools, and it
        // matches what will be saved; the OpenAI-compatible provider sends
        // tools whenever the request has them.
        var toolConfiguration = configuration
        toolConfiguration.supportsToolCalling = true
        let readyTool = LanguageModelToolDefinition(
            name: Self.probeToolName,
            description: "Reports that the model is ready.",
            inputSchema: [
                "type": "object",
                "properties": ["status": ["type": "string"]],
                "required": ["status"],
            ]
        )
        do {
            let provider = try makeProvider(toolConfiguration)
            let response = try await provider.streamResponse(
                LanguageModelRequest(
                    systemPrompt: "Call the report_ready tool with status \"ok\". Write nothing else.",
                    userText: "Are you ready?",
                    tools: [readyTool],
                    maxOutputTokens: Self.probeMaxOutputTokens
                ),
                onStreamEvent: { _ in }
            )
            let calledTheTool = response.toolCalls.contains { $0.toolName == Self.probeToolName }
            return Self.probeOutcome(passed: calledTheTool, response: response)
        } catch {
            try Self.rethrowIfCancelled(error)
            return false
        }
    }

    private func probeImageSight(_ configuration: ProviderConfiguration) async throws -> Bool? {
        // The provider attaches images only when the configuration says it
        // sees them.
        var imageConfiguration = configuration
        imageConfiguration.supportsVision = true
        let probeColour = chooseProbeColour()
        do {
            let provider = try makeProvider(imageConfiguration)
            let response = try await provider.streamResponse(
                LanguageModelRequest(
                    systemPrompt: "Answer in one word.",
                    userText: "What colour is this square? Answer with one word.",
                    images: [LanguageModelImage(data: probeColour.squarePNGData, label: "test image")],
                    maxOutputTokens: Self.probeMaxOutputTokens
                ),
                onStreamEvent: { _ in }
            )
            let namedTheColour = Self.seesImage(inReply: response.text, probeColour: probeColour)
            return Self.probeOutcome(passed: namedTheColour, response: response)
        } catch {
            try Self.rethrowIfCancelled(error)
            return false
        }
    }
}
