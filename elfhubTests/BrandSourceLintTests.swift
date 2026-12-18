//
//  BrandSourceLintTests.swift
//  elfhubTests
//
//  Every colour, font, size, corner radius, shadow and animation timing in
//  the app comes from DesignSystem.swift. This reads the app's sources and
//  fails on any written anywhere else, naming the file, line and text, so a
//  new literal can't slip past the design system unnoticed.
//

import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import elfhub

struct BrandSourceLintTests {

    /// One thing the design system owns, the patterns that find it written
    /// outside DesignSystem.swift, and the few places allowed to.
    private struct SourceLintRule {
        let ruleName: String
        let patterns: [String]
        /// File name → why that file may write this literal.
        var allowedFileReasons: [String: String] = [:]
        /// (file name, text the line contains) → why such a line may.
        var allowedLineReasons: [(fileName: String, lineContains: String, reason: String)] = []
        /// When set, a match only counts if its first capture group is not one of these values.
        var allowedCapturedValues: Set<String>? = nil
    }

    private static let sourceLintRules: [SourceLintRule] = [
        SourceLintRule(
            ruleName: "Raw colour",
            patterns: [
                #"Color\((hex|lightHex|red|\.sRGB)"#,
                #"NSColor\((srgbRed|deviceRed|red):"#,
                #"CGColor\(srgbRed:"#,
            ],
            allowedFileReasons: [
                "UserScreenInk.swift": "the ink burned into a screenshot; pinned to DS.Colors.overlayUserInk below",
                "ModelCapabilityCheck.swift": "a generated test image sent to the model, not interface colour",
                "ScreenshotSensitiveContentMasker.swift": "redaction fill drawn into a screenshot, not interface colour",
            ]
        ),
        SourceLintRule(
            ruleName: "Named colour",
            patterns: [
                #"Color\.(white|black|gray|blue|orange|red|green|yellow)\b"#,
                // Ends at a word boundary rather than `\)`, so `.white.opacity(0.6)` is caught too.
                #"\.foregroundColor\(\.(white|black|secondary|primary)\b"#,
            ],
            allowedFileReasons: [
                "ChatGPTPlanViews.swift": "ChatGPT's own sign-in button, drawn in OpenAI's colours",
            ],
            allowedLineReasons: [
                (fileName: "CompanionStatusPillView.swift", lineContains: ".init(color: .black",
                 reason: "an opacity mask's stop, not a colour anyone sees"),
            ]
        ),
        SourceLintRule(
            ruleName: "Raw font",
            patterns: [
                #"\.font\(\.system\("#,
                #"Font\.system\("#,
                #"NSFont\.systemFont"#,
            ]
        ),
        SourceLintRule(
            ruleName: "Off-scale size",
            patterns: [
                #"interface\(size: ([0-9]+(?:\.[0-9]+)?)"#,
            ],
            allowedCapturedValues: ["10", "11", "12", "13", "14", "15", "18"]
        ),
        SourceLintRule(
            ruleName: "Raw radius",
            patterns: [
                #"cornerRadius: [0-9]"#,
            ]
        ),
        SourceLintRule(
            ruleName: "Raw shadow",
            patterns: [
                #"\.shadow\("#,
            ]
        ),
        SourceLintRule(
            ruleName: "Raw timing",
            patterns: [
                #"\.(easeOut|easeIn|easeInOut|linear|spring)\("#,
            ]
        ),
    ]

    private static func appSourceFileURLs() throws -> [URL] {
        let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let appSourceFolderURL = repositoryRootURL.appendingPathComponent("elfhub")
        return try FileManager.default.contentsOfDirectory(at: appSourceFolderURL, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "DesignSystem.swift" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Every line, outside DesignSystem.swift and its allow-list, that writes
    /// what this rule says only the design system may.
    private func violations(of sourceLintRule: SourceLintRule, in appSourceFileURLs: [URL]) throws -> [String] {
        let regularExpressions = try sourceLintRule.patterns.map { try NSRegularExpression(pattern: $0) }
        var violationDescriptions: [String] = []
        for fileURL in appSourceFileURLs {
            let fileName = fileURL.lastPathComponent
            if sourceLintRule.allowedFileReasons[fileName] != nil { continue }
            let fileText = try String(contentsOf: fileURL, encoding: .utf8)
            for (lineIndex, lineText) in fileText.components(separatedBy: "\n").enumerated() {
                if lineText.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
                let isAllowedLine = sourceLintRule.allowedLineReasons.contains { allowedLine in
                    allowedLine.fileName == fileName && lineText.contains(allowedLine.lineContains)
                }
                if isAllowedLine { continue }
                let lineRange = NSRange(lineText.startIndex..., in: lineText)
                let lineBreaksTheRule = regularExpressions.contains { regularExpression in
                    regularExpression.matches(in: lineText, range: lineRange).contains { match in
                        guard let allowedCapturedValues = sourceLintRule.allowedCapturedValues else { return true }
                        guard let capturedRange = Range(match.range(at: 1), in: lineText) else { return true }
                        return !allowedCapturedValues.contains(String(lineText[capturedRange]))
                    }
                }
                if lineBreaksTheRule {
                    let trimmedLineText = lineText.trimmingCharacters(in: .whitespaces)
                    violationDescriptions.append("\(fileName):\(lineIndex + 1): \(trimmedLineText)")
                }
            }
        }
        return violationDescriptions
    }

    @Test(arguments: sourceLintRules.map(\.ruleName))
    func nothingOutsideTheDesignSystemWritesItsOwn(ruleName: String) throws {
        let sourceLintRule = try #require(Self.sourceLintRules.first { $0.ruleName == ruleName })
        let appSourceFileURLs = try Self.appSourceFileURLs()
        #expect(appSourceFileURLs.count > 100, "the app's source folder wasn't found")
        let violationDescriptions = try violations(of: sourceLintRule, in: appSourceFileURLs)
        #expect(
            violationDescriptions.isEmpty,
            "\(ruleName) outside DesignSystem.swift (\(violationDescriptions.count)):\n\(violationDescriptions.joined(separator: "\n"))"
        )
    }

    /// The user's ink is burned into the screenshot with a CGColor written in
    /// UserScreenInk.swift (allowed above); it must stay the overlay's ink.
    @MainActor
    @Test func theInkBurnedIntoScreenshotsIsTheOverlaysInk() throws {
        let sRGBColorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let burnedInkColor = try #require(
            UserInkAppearance.inkCGColor.converted(to: sRGBColorSpace, intent: .defaultIntent, options: nil)
        )
        let burnedInkComponents = try #require(burnedInkColor.components)

        let overlayInkColor = DS.Colors.overlayUserInk.resolve(in: EnvironmentValues())
        let overlayInkComponents = [overlayInkColor.red, overlayInkColor.green, overlayInkColor.blue, overlayInkColor.opacity]

        #expect(burnedInkComponents.count == 4)
        for (burnedComponent, overlayComponent) in zip(burnedInkComponents, overlayInkComponents) {
            #expect(abs(Double(burnedComponent) - Double(overlayComponent)) < 0.002)
        }
        // #1F74E3, written out so neither side can drift with the other.
        #expect(Int((Double(burnedInkComponents[0]) * 255).rounded()) == 0x1F)
        #expect(Int((Double(burnedInkComponents[1]) * 255).rounded()) == 0x74)
        #expect(Int((Double(burnedInkComponents[2]) * 255).rounded()) == 0xE3)
    }
}
