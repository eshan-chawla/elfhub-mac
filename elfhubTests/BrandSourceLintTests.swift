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
                #"Color\(white:"#,
                #"NSColor\((srgbRed|deviceRed|red):"#,
                #"CGColor\(srgbRed:"#,
                // The system's own colours, which follow its palette rather than the brand's.
                #"Color\(nsColor:"#,
                #"NSColor\.system[A-Z]"#,
                #"NSColor\(calibrated"#,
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
                #"NSColor\.(white|black)\b"#,
                // Ends at a word boundary rather than `\)`, so `.white.opacity(0.6)` is caught too.
                #"\.foregroundColor\(\.(white|black|secondary|primary)\b"#,
                #"\.(foregroundStyle|fill|stroke|strokeBorder|background|tint|border)\(\.(white|black)\b"#,
                // A ternary's branch (`isOn ? .white : .black`) or a labelled argument (`color: .black`).
                #"[?:]\s*\.(white|black)\b"#,
            ],
            allowedLineReasons: [
                (fileName: "CompanionStatusPillView.swift", lineContains: ".init(color: .black",
                 reason: "an opacity mask's stop, not a colour anyone sees"),
                // ChatGPT's own sign-in button, drawn in OpenAI's colours: its label, fill and edge.
                (fileName: "ChatGPTPlanViews.swift", lineContains: ".foregroundColor(.white)",
                 reason: "the label of ChatGPT's own sign-in button, in OpenAI's colours"),
                (fileName: "ChatGPTPlanViews.swift", lineContains: ".fill(Color.black.opacity(isHovered",
                 reason: "the fill of ChatGPT's own sign-in button, in OpenAI's colours"),
                (fileName: "ChatGPTPlanViews.swift", lineContains: ".stroke(Color.white.opacity(0.2)",
                 reason: "the edge of ChatGPT's own sign-in button, in OpenAI's colours"),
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
                // JetBrains Mono keeps to the same steps (code 13, keys 11 and 12, dense panels 10 and 11).
                #"\bmono\(size: ([0-9]+(?:\.[0-9]+)?)"#,
                #"literalMono\(size: ([0-9]+(?:\.[0-9]+)?)"#,
            ],
            allowedCapturedValues: ["10", "11", "12", "13", "14", "15", "18"]
        ),
        SourceLintRule(
            ruleName: "Off-scale display size",
            // Fraunces is set at three sizes only, `DS.Typography.DisplaySize`.
            patterns: [
                #"dsDisplayHeading\(size: ([0-9]+(?:\.[0-9]+)?)"#,
                #"fraunces\(size: ([0-9]+(?:\.[0-9]+)?)"#,
            ],
            allowedCapturedValues: ["24", "30", "40"]
        ),
        SourceLintRule(
            ruleName: "Raw radius",
            patterns: [
                #"cornerRadius:\s*[0-9]"#,
                // The modifier with a number in it; a zero radius is a square corner, not a size.
                #"\.cornerRadius\((?!\s*0+(\.0+)?\s*[,)])\s*[0-9.]"#,
            ]
        ),
        SourceLintRule(
            ruleName: "Raw shadow",
            patterns: [
                #"\.shadow\("#,
            ]
        ),
        SourceLintRule(
            ruleName: "Native text field border",
            // The brand field is `dsFieldChrome()`; the system's rounded border is a second look for the same thing.
            patterns: [
                #"\.textFieldStyle\(\.roundedBorder\)"#,
            ]
        ),
        SourceLintRule(
            ruleName: "Field without an example",
            // A field's title is its name, and a field with no `prompt:` draws that title inside itself in its
            // own text colour, as a name and as dark as typed text. `prompt: DS.fieldPrompt(...)` draws an
            // example in the tertiary colour instead, or nothing when it is `nil`: and a secret's field never
            // shows an example, so a `SecureField` carries `DS.fieldPrompt(nil)`.
            patterns: [
                #"\bTextField\((?![^\n]*DS\.fieldPrompt\()"#,
                #"\bSecureField\((?![^\n]*DS\.fieldPrompt\(nil\))"#,
            ]
        ),
        SourceLintRule(
            ruleName: "Key written in lowercase",
            // A key is written the way the brand writes it: Esc, Fn, Control + Option. A keycap or a tooltip that
            // says "esc" or "fn" is the old spelling.
            patterns: [
                #"DSKeycap\("(esc|escape|fn|ctrl|control|option|shift|space|return|tab|delete)""#,
                #"\((esc|escape)\)""#,
            ]
        ),
        SourceLintRule(
            ruleName: "Raw timing",
            patterns: [
                // With or without arguments (`.easeOut`, `.spring(response: 0.3)`), except the progress bar's `.progressViewStyle(.linear)`.
                #"(?<!progressViewStyle\()\.(easeOut|easeIn|easeInOut|linear|spring|snappy|smooth|bouncy|interactiveSpring|interpolatingSpring|timingCurve)\b"#,
                // SwiftUI's own default animation: no animation given at all, or `.default`.
                #"withAnimation\s*(\(\s*\))?\s*\{"#,
                #"\.animation\(\.default\b"#,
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

    /// Whether one line of source writes what the rule says only the design system may,
    /// before any allow-list is looked at.
    private static func lineBreaksTheRule(
        _ lineText: String,
        sourceLintRule: SourceLintRule,
        regularExpressions: [NSRegularExpression]
    ) -> Bool {
        let lineRange = NSRange(lineText.startIndex..., in: lineText)
        return regularExpressions.contains { regularExpression in
            regularExpression.matches(in: lineText, range: lineRange).contains { match in
                guard let allowedCapturedValues = sourceLintRule.allowedCapturedValues else { return true }
                guard let capturedRange = Range(match.range(at: 1), in: lineText) else { return true }
                return !allowedCapturedValues.contains(String(lineText[capturedRange]))
            }
        }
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
                if Self.lineBreaksTheRule(lineText, sourceLintRule: sourceLintRule, regularExpressions: regularExpressions) {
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
            """
            \(ruleName) outside DesignSystem.swift (\(violationDescriptions.count)):
            \(violationDescriptions.joined(separator: "\n"))
            Use a DS token from DesignSystem.swift instead. If the line really must write its own (AppKit bridging that \
            needs an NSColor, say), add a narrow allow-list entry with its reason to this rule in BrandSourceLintTests.
            """
        )
    }

    /// Each form the lint exists to stop, written the way someone would write it, and the near
    /// misses it must leave alone: the lint is only a guard if its patterns really match.
    @Test func theRulesCatchEachFormTheyAreMeantToStop() throws {
        let linesEachRuleMustFlag: [(ruleName: String, sourceLine: String)] = [
            ("Raw radius", "RoundedRectangle(cornerRadius:8)"),
            ("Raw radius", "RoundedRectangle(cornerRadius: 8, style: .continuous)"),
            ("Raw radius", ".cornerRadius(8)"),
            ("Raw radius", ".cornerRadius( 6.5 )"),
            ("Raw timing", ".animation(.easeOut, value: isOn)"),
            ("Raw timing", "withAnimation(.easeInOut(duration: 0.2)) {"),
            ("Raw timing", ".animation(.easeIn, value: isOn)"),
            ("Raw timing", ".animation(.linear, value: isOn)"),
            ("Raw timing", "withAnimation(.spring()) {"),
            ("Raw timing", "withAnimation(.snappy) {"),
            ("Raw timing", "withAnimation(.smooth) {"),
            ("Raw timing", "withAnimation(.bouncy) {"),
            ("Raw timing", ".animation(.interactiveSpring(response: 0.3), value: isOn)"),
            ("Raw timing", "withAnimation(.timingCurve(0.2, 0.8, 0.2, 1)) {"),
            ("Native text field border", ".textFieldStyle(.roundedBorder)"),
            ("Key written in lowercase", "DSKeycap(\"esc\")"),
            ("Key written in lowercase", "DSKeycap(\"fn\", isOnNight: true)"),
            ("Key written in lowercase", ".help(\"Stop the reply (esc)\")"),
            ("Field without an example", "TextField(\"Name\", text: $name)"),
            ("Field without an example", "SecureField(\"API key\", text: keyInput)"),
            ("Field without an example", "TextField(\"Reminder\", text: $draft.text, axis: .vertical)"),
            ("Field without an example", "TextField(\"Name\", text: $name, prompt: Text(\"Juniper\"))"),
            ("Field without an example", "SecureField(\"API key\", text: keyInput, prompt: DS.fieldPrompt(\"sk-example\"))"),
            ("Field without an example", "SecureField(\"Key\", text: $keyInput, prompt: Text(\"paste your key\"))"),
            ("Raw colour", "Color(white: 0.5)"),
            ("Raw colour", "NSColor(white: 0.5, alpha: 1)"),
            ("Named colour", "NSColor.white"),
            ("Named colour", "NSColor.black.setFill()"),
            ("Named colour", ".foregroundStyle(.white)"),
            ("Named colour", ".foregroundStyle(.black.opacity(0.5))"),
            ("Named colour", ".fill(.white)"),
            ("Named colour", ".stroke(.black, lineWidth: 1)"),
            ("Named colour", ".foregroundColor(isOn ? .white : DS.Colors.textPrimary)"),
            ("Named colour", ".foregroundColor(isOn ? DS.Colors.textPrimary : .black)"),
            ("Named colour", "gradientStop(color: .black, location: 0)"),
            ("Named colour", ".strokeBorder(.white, lineWidth: 1)"),
            ("Named colour", ".background(.black)"),
            ("Named colour", ".tint(.white)"),
            ("Named colour", ".border(.black, width: 1)"),
            ("Raw colour", "Color(hex: \"#1F1E4A\")"),
            ("Raw colour", "NSColor(srgbRed: 0.1, green: 0.1, blue: 0.3, alpha: 1)"),
            ("Raw colour", "Color(nsColor: .windowBackgroundColor)"),
            ("Raw colour", "NSColor.systemBlue"),
            ("Raw colour", "NSColor(calibratedRed: 0.1, green: 0.1, blue: 0.3, alpha: 1)"),
            ("Raw colour", "NSColor(calibratedWhite: 0.5, alpha: 1)"),
            ("Raw font", "Font.system(size: 13)"),
            ("Raw font", ".font(.system(size: 13, weight: .medium))"),
            ("Raw shadow", ".shadow(radius: 4)"),
            ("Off-scale size", ".font(DS.Typography.interface(size: 16))"),
            ("Off-scale size", ".font(DS.Typography.mono(size: 16))"),
            ("Off-scale size", ".font(DS.Typography.literalMono(size: 9))"),
            ("Off-scale display size", ".dsDisplayHeading(size: 28)"),
            ("Off-scale display size", "DS.Typography.fraunces(size: 20)"),
            ("Raw timing", ".animation(.interpolatingSpring(stiffness: 170, damping: 15), value: isOn)"),
            ("Raw timing", "withAnimation {"),
            ("Raw timing", "withAnimation() {"),
            ("Raw timing", ".animation(.default, value: isOn)"),
        ]
        for (ruleName, sourceLine) in linesEachRuleMustFlag {
            let sourceLintRule = try #require(Self.sourceLintRules.first { $0.ruleName == ruleName })
            let regularExpressions = try sourceLintRule.patterns.map { try NSRegularExpression(pattern: $0) }
            #expect(
                Self.lineBreaksTheRule(sourceLine, sourceLintRule: sourceLintRule, regularExpressions: regularExpressions),
                "\(ruleName) should flag: \(sourceLine)"
            )
        }

        let linesNoRuleMayFlag = [
            ".cornerRadius(0)",
            ".cornerRadius(0.0)",
            ".cornerRadius(DS.CornerRadius.control)",
            "RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)",
            ".progressViewStyle(.linear)",
            ".textFieldStyle(.plain)",
            "DSKeycap(\"Esc\", isOnNight: true)",
            "DSKeycap(keyLabel)",
            ".help(\"Stop the reply (Esc)\")",
            "TextField(\"Name\", text: $name, prompt: DS.fieldPrompt(\"Juniper\"))",
            "SecureField(\"API key\", text: keyInput, prompt: DS.fieldPrompt(nil))",
            "TextField(\"Reminder\", text: $draft.text, prompt: DS.fieldPrompt(nil), axis: .vertical)",
            "LinearGradient(colors: [DS.Colors.accent], startPoint: .top, endPoint: .bottom)",
            ".foregroundStyle(DS.Colors.textPrimary)",
            ".fill(DS.Colors.surface1)",
            ".foregroundColor(isOn ? DS.Colors.textOnAccent : DS.Colors.textPrimary)",
            "let title: String = isOn ? \"On\" : \"Off\"",
            ".background(DS.Colors.surface1)",
            ".tint(DS.Colors.accent)",
            "withAnimation(DS.Motion.animation(DS.Motion.fast, reduceMotion: reduceMotion)) {",
            ".font(DS.Typography.mono(size: 11, weight: .medium))",
            ".font(DS.Typography.literalMono(size: 12))",
            ".dsDisplayHeading(size: DS.Typography.DisplaySize.mainViewTitle)",
            ".dsDisplayHeading(size: 30)",
            "Image(nsImage: chatGPTLogo)",
        ]
        for sourceLine in linesNoRuleMayFlag {
            for sourceLintRule in Self.sourceLintRules {
                let regularExpressions = try sourceLintRule.patterns.map { try NSRegularExpression(pattern: $0) }
                #expect(
                    !Self.lineBreaksTheRule(sourceLine, sourceLintRule: sourceLintRule, regularExpressions: regularExpressions),
                    "\(sourceLintRule.ruleName) should leave alone: \(sourceLine)"
                )
            }
        }
    }

    /// Every capsule that is outlined, written as `Capsule()` or `Capsule(style: .continuous)` with a stroke on its
    /// own line or one of the next two. Continuous corners overshoot a pill's height, which shows as small ticks at
    /// its ends once it has an edge; `Capsule(style: .circular)` doesn't.
    private static func outlinedCapsulesWithoutCircularEnds(inSourceText sourceText: String, fileName: String) -> [String] {
        let sourceLines = sourceText.components(separatedBy: "\n")
        var outlinedCapsuleDescriptions: [String] = []
        for (lineIndex, lineText) in sourceLines.enumerated() {
            if lineText.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
            guard lineText.contains("Capsule()") || lineText.contains("Capsule(style: .continuous)") else { continue }
            let linesThatMayOutlineIt = sourceLines[lineIndex..<min(lineIndex + 3, sourceLines.count)]
            if linesThatMayOutlineIt.contains(where: { $0.contains(".stroke(") || $0.contains(".strokeBorder(") }) {
                outlinedCapsuleDescriptions.append("\(fileName):\(lineIndex + 1): \(lineText.trimmingCharacters(in: .whitespaces))")
            }
        }
        return outlinedCapsuleDescriptions
    }

    @Test func everyOutlinedCapsuleHasCircularEnds() throws {
        // The forms that showed ticks, and the ones that don't.
        let capsulesThatMustBeFlagged = [
            ".overlay(Capsule().strokeBorder(DS.Colors.elfPenEdge, lineWidth: 1))",
            ".overlay(Capsule().stroke(DS.Colors.borderSubtle, lineWidth: 0.8))",
            "Capsule(style: .continuous)\n    .fill(DS.Colors.night)\n    .overlay(Capsule(style: .circular).strokeBorder(DS.Colors.hairlineOnNight))",
        ]
        for sourceText in capsulesThatMustBeFlagged {
            #expect(!Self.outlinedCapsulesWithoutCircularEnds(inSourceText: sourceText, fileName: "Sample.swift").isEmpty, "should flag: \(sourceText)")
        }
        let capsulesToLeaveAlone = [
            ".overlay(Capsule(style: .circular).strokeBorder(DS.Colors.elfPenEdge, lineWidth: 1))",
            ".background(Capsule().fill(DS.Colors.success.opacity(0.12)))",
            "Capsule(style: .continuous)\n    .fill(DS.Colors.textSecondary.opacity(0.1))\n)\n.contentShape(Capsule(style: .continuous))",
        ]
        for sourceText in capsulesToLeaveAlone {
            #expect(Self.outlinedCapsulesWithoutCircularEnds(inSourceText: sourceText, fileName: "Sample.swift").isEmpty, "should leave alone: \(sourceText)")
        }

        // DesignSystem.swift is read too: its badge was the first to need circular ends.
        let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let designSystemFileURL = repositoryRootURL.appendingPathComponent("elfhub/DesignSystem.swift")
        var outlinedCapsuleDescriptions: [String] = []
        for fileURL in try Self.appSourceFileURLs() + [designSystemFileURL] {
            let sourceText = try String(contentsOf: fileURL, encoding: .utf8)
            outlinedCapsuleDescriptions += Self.outlinedCapsulesWithoutCircularEnds(inSourceText: sourceText, fileName: fileURL.lastPathComponent)
        }
        #expect(
            outlinedCapsuleDescriptions.isEmpty,
            "Outlined capsules without circular ends; write Capsule(style: .circular):\n\(outlinedCapsuleDescriptions.joined(separator: "\n"))"
        )
    }

    /// The Elf's pen (its line, bold and dashed emphasis, a note's edge)
    /// takes its widths from `DS.Pen`; only the label's hairline edge is
    /// written in place.
    @Test func theElfsPenTakesItsWidthsFromTheDesignSystem() throws {
        let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let penSource = try String(
            contentsOf: repositoryRootURL.appendingPathComponent("elfhub/ScreenAnnotationLayerView.swift"),
            encoding: .utf8
        )
        let lineWidthExpression = try NSRegularExpression(pattern: #"lineWidth:\s*([0-9][0-9.]*)"#)
        let writtenLineWidths = lineWidthExpression
            .matches(in: penSource, range: NSRange(penSource.startIndex..., in: penSource))
            .compactMap { Range($0.range(at: 1), in: penSource).map { String(penSource[$0]) } }
        #expect(writtenLineWidths.allSatisfy { $0 == "1" })
        #expect(penSource.range(of: #"dash:\s*\["#, options: .regularExpression) == nil)
        // An emphasis picks between tokens, never between numbers.
        #expect(penSource.range(of: #"(isEmphasized|\.bold|\.dashed)\s*\?\s*[\[0-9]"#, options: .regularExpression) == nil)
        #expect(DS.Pen.lineWidth == 2.5)
        #expect(DS.Pen.boldLineWidth == 4)
        #expect(DS.Pen.dashPattern == [8, 7])
        #expect(DS.Pen.noteEdgeWidth == 3)
        #expect(DS.Pen.boldNoteEdgeWidth == 6)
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
