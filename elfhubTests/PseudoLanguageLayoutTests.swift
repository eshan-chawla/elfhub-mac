//
//  PseudoLanguageLayoutTests.swift
//  elfhubTests
//
//  Translations run longer than English (German and Hindi often by a third or more). These tests lay out the views
//  whose text a translator will lengthen most — Settings rows and sections, a model layer's card, the approval card
//  and the status pill — at a fixed width, with each text stretched to 1.4 times its length and accented
//  (pseudo-localized), and check that the view grows to hold it.
//
//  SwiftUI draws text itself, so whether a line was cut short with "…" can't be read back. What can be measured is
//  the view's fitting height: a text that wraps makes the view taller, one cut to a single line leaves it the same.
//  So each check compares the height with a one-word text against the height with the stretched one.
//
//  The whole app can also be run in Xcode's double-length pseudolanguage: the elfhub scheme has a
//  "-NSDoubleLocalizedStrings YES" argument, off by default (Product › Scheme › Edit Scheme › Run › Arguments).
//

import AppKit
import SwiftUI
import Testing
@testable import elfhub

/// Stretches English the way a longer language would, keeping format specifiers and interpolations intact so the
/// text still reads as the same sentence.
enum Pseudolocalization {
    static let stretchFactor = 1.4

    private static let accentedLetters: [Character: Character] = [
        "a": "á", "e": "é", "i": "î", "o": "ö", "u": "ü", "y": "ý", "c": "ç", "n": "ñ", "s": "š", "z": "ž",
        "A": "Å", "E": "É", "I": "Î", "O": "Ö", "U": "Ü", "Y": "Ý", "C": "Ç", "N": "Ñ", "S": "Š", "Z": "Ž",
    ]

    static func stretched(_ englishText: String) -> String {
        var accentedText = ""
        var isInsideFormatSpecifier = false
        for character in englishText {
            if character == "%" {
                isInsideFormatSpecifier = true
                accentedText.append(character)
                continue
            }
            if isInsideFormatSpecifier {
                accentedText.append(character)
                // A specifier ends at its conversion letter (`@`, `d`, `f`, the `d` of `lld` …).
                if character == "@" || (character.isLetter && character != "l" && character != "h" && character != "q") {
                    isInsideFormatSpecifier = false
                }
                continue
            }
            accentedText.append(accentedLetters[character] ?? character)
        }
        // The padding comes as short words, so it can wrap like real text would.
        let paddingCharacterCount = Int((Double(englishText.count) * (stretchFactor - 1)).rounded(.up))
        var paddingWords: [String] = []
        var remainingPaddingCount = max(paddingCharacterCount - 1, 0)
        while remainingPaddingCount > 0 {
            let wordLength = min(remainingPaddingCount, 5)
            paddingWords.append(String(repeating: "ẋ", count: wordLength))
            remainingPaddingCount -= wordLength + 1
        }
        return paddingWords.isEmpty ? accentedText : accentedText + " " + paddingWords.joined(separator: " ")
    }
}

@MainActor
struct PseudoLanguageLayoutTests {

    /// Real texts of the kind each slot holds, long enough that a translation must wrap at these widths.
    private static let longRowTitle = "Learn kit commands as Elfs work"
    private static let longRowDetail = "Takes out ums and repeats and fixes punctuation before typing."
    private static let longSectionCaption = "Each key is saved once and used wherever its service can help."
    private static let longApprovalWords = "Post a message to the team's channel in Slack, with the summary you asked for"
    private static let longPillHint = "Press the Dictate key again to stop, or hold it while you speak"

    private static let rowWidth: CGFloat = 420
    /// Narrow enough that a stretched row title needs a second line.
    private static let titleRowWidth: CGFloat = 300
    private static let cardWidth: CGFloat = 360

    private func fittingHeight<Content: View>(of view: Content, width: CGFloat) -> CGFloat {
        let hostingView = NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true))
        hostingView.layoutSubtreeIfNeeded()
        return hostingView.fittingSize.height
    }

    /// The stretched text must make the view at least one line taller than a one-word text does.
    private func expectGrowsToHoldStretchedText<Content: View>(
        _ slotName: String,
        width: CGFloat,
        minimumGrowth: CGFloat = 8,
        sourceLocation: SourceLocation = #_sourceLocation,
        _ makeView: (String) -> Content
    ) {
        let oneWordHeight = fittingHeight(of: makeView("Word"), width: width)
        let stretchedHeight = fittingHeight(of: makeView(Pseudolocalization.stretched(longText(for: slotName))), width: width)
        #expect(stretchedHeight >= oneWordHeight + minimumGrowth,
                "\(slotName): \(oneWordHeight) → \(stretchedHeight); the stretched text was cut instead of wrapped",
                sourceLocation: sourceLocation)
    }

    private func longText(for slotName: String) -> String {
        switch slotName {
        case let name where name.hasSuffix("caption"), let name where name.hasSuffix("subtitle"): return Self.longSectionCaption
        case let name where name.hasSuffix("title"): return Self.longRowTitle
        case let name where name.hasPrefix("approval"): return Self.longApprovalWords
        case let name where name.hasPrefix("pill"): return Self.longPillHint
        default: return Self.longRowDetail
        }
    }

    // MARK: - The stretching itself

    @Test func stretchingLengthensByATwoFifthsAndKeepsArguments() {
        let stretchedText = Pseudolocalization.stretched("Up to %lld steps for %@")
        #expect(stretchedText.count >= Int(Double("Up to %lld steps for %@".count) * 1.4))
        #expect(StringCatalogScanner.formatSpecifierConversions(in: stretchedText) == ["%lld", "%@"])
        #expect(stretchedText.hasPrefix("Üp tö %lld štépš för %@"))
    }

    // MARK: - Settings

    @Test func settingsToggleRowWrapsItsTitleAndDetail() {
        expectGrowsToHoldStretchedText("toggle row title", width: Self.titleRowWidth) { text in
            SettingsToggleRow(iconName: "bell", title: text, detail: "Short.", isOn: .constant(true))
        }
        expectGrowsToHoldStretchedText("toggle row detail", width: Self.rowWidth) { text in
            SettingsToggleRow(iconName: "bell", title: "Title", detail: text, isOn: .constant(true))
        }
    }

    @Test func settingsLabeledRowWrapsItsTitleAndDetail() {
        expectGrowsToHoldStretchedText("labeled row title", width: Self.titleRowWidth) { text in
            SettingsLabeledRow(title: text, detail: "Short.") { Toggle("", isOn: .constant(true)).labelsHidden() }
        }
        expectGrowsToHoldStretchedText("labeled row detail", width: Self.rowWidth) { text in
            SettingsLabeledRow(title: "Title", detail: text) { Toggle("", isOn: .constant(true)).labelsHidden() }
        }
    }

    @Test func settingsSectionWrapsItsCaptionAndRowDetailsWrap() {
        expectGrowsToHoldStretchedText("section caption", width: Self.rowWidth) { text in
            SettingsSection(title: "Section", caption: text) { Text("Row") }
        }
        expectGrowsToHoldStretchedText("row detail text", width: Self.rowWidth) { text in
            SettingsRowDetail(text: text)
        }
    }

    @Test func modelLayerCardWrapsItsSubtitle() {
        expectGrowsToHoldStretchedText("model layer subtitle", width: Self.rowWidth) { text in
            ModelLayerCard(title: "Language model", subtitle: text, isReady: true) { Text("Model") }
        }
    }

    // MARK: - Approval card and pill

    @Test func approvalCardWrapsWhatTheElfWillDo() {
        expectGrowsToHoldStretchedText("approval words", width: Self.cardWidth) { text in
            ElfEffectApprovalCardView(card: Self.approvalCard(plainWords: text), onAnswer: { _ in })
        }
    }

    @Test func statusPillWrapsAHint() {
        expectGrowsToHoldStretchedText("pill hint", width: 600) { text in
            CompanionStatusPillView(statusPillPhase: .hint(text), audioPowerLevel: 0)
        }
    }

    private static func approvalCard(plainWords: String) -> ElfEffectApprovalCard {
        ElfEffectApprovalCard(
            request: ElfEffectApprovalRequest(
                kind: TestLogEffect.kind,
                elfIdentifier: "juniper",
                elfName: "Juniper",
                plainWords: plainWords,
                exactPayload: "hello",
                structuredPayload: try! ElfEffectStructuredPayload(encoding: TestLogEffect.Payload(message: "hello"), kind: TestLogEffect.kind),
                alwaysAllowOffer: nil,
                usersOwnWords: "post hello",
                outsideContentReadThisTurn: [],
                chatHasReadOutsideContent: false,
                conversationIdentifier: nil
            ),
            waitingTaskIdentifier: nil
        )
    }
}
