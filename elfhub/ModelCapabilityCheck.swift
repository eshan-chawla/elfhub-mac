//
//  ModelCapabilityCheck.swift
//  elfhub
//
//  When the user saves a model on an OpenAI-compatible endpoint, three tiny
//  requests to the service they chose find out what the model really does:
//  answer, call a tool, and see an image. "Uses tools" and "sees your
//  screen" are then set from the result instead of guessed — a text-only
//  model that is sent a screenshot with every message rejects it.
//

import AppKit
import Foundation

struct ModelCapabilityCheckResult: Equatable {
    var usesTools: Bool
    var seesImages: Bool
}

enum ModelCapabilityCheckStage: Equatable {
    case answering
    case usingTools
    case seeingImages
}

struct ModelCapabilityChecker {
    static let probeToolName = "report_ready"

    /// Small on purpose: the probes ask for one word or one tool call.
    private static let probeMaxOutputTokens = 512

    let makeProvider: (ProviderConfiguration) throws -> LanguageModelProvider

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

    /// Whole word "red", so "bored" doesn't count.
    static func seesImage(inReply reply: String) -> Bool {
        let words = reply.lowercased().components(separatedBy: CharacterSet.letters.inverted)
        return words.contains("red")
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

    private func probeToolCalling(_ configuration: ProviderConfiguration) async throws -> Bool {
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
            return response.toolCalls.contains { $0.toolName == Self.probeToolName }
        } catch {
            try Self.rethrowIfCancelled(error)
            return false
        }
    }

    private func probeImageSight(_ configuration: ProviderConfiguration) async throws -> Bool {
        // The provider attaches images only when the configuration says it
        // sees them.
        var imageConfiguration = configuration
        imageConfiguration.supportsVision = true
        do {
            let provider = try makeProvider(imageConfiguration)
            let response = try await provider.streamResponse(
                LanguageModelRequest(
                    systemPrompt: "Answer in one word.",
                    userText: "What colour is this square? Answer with one word.",
                    images: [LanguageModelImage(data: Self.redSquarePNGData, label: "test image")],
                    maxOutputTokens: Self.probeMaxOutputTokens
                ),
                onStreamEvent: { _ in }
            )
            return Self.seesImage(inReply: response.text)
        } catch {
            try Self.rethrowIfCancelled(error)
            return false
        }
    }

    /// A 64×64 solid red square, built once.
    private static let redSquarePNGData: Data = {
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
        for pixelRow in 0..<sideInPixels {
            for pixelColumn in 0..<sideInPixels {
                bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: pixelColumn, y: pixelRow)
            }
        }
        return bitmap.representation(using: .png, properties: [:]) ?? Data()
    }()
}
