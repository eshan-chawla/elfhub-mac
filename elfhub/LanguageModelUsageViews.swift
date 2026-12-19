//
//  LanguageModelUsageViews.swift
//  elfhub
//
//  The pieces of Settings › Usage and limits shared with other screens: how token
//  counts and dollars are written (`LanguageModelUsageFormatting`, also used
//  by the spend-limit and balance lines), how a typed amount is read
//  (`UsageAmountText`, for limits and prices alike), and the two sheets that give a
//  model the price lists don't have a price — per million tokens for a
//  language model, per hour of audio or per million characters for speech.
//  The page itself is `UsageAndLimitsPage` (UsageAndLimitsViews.swift).
//

import SwiftUI

enum LanguageModelUsageFormatting {
    /// 950, 12.4K, 3.2M.
    static func compactTokenCount(_ tokenCount: Int) -> String {
        let absoluteCount = Double(tokenCount)
        if absoluteCount >= 1_000_000_000 { return String(format: "%.1fB", absoluteCount / 1_000_000_000) }
        if absoluteCount >= 1_000_000 { return String(format: "%.1fM", absoluteCount / 1_000_000) }
        if absoluteCount >= 1_000 { return String(format: "%.1fK", absoluteCount / 1_000) }
        return "\(tokenCount)"
    }

    /// $0.00, <$0.01, $1.24, $1,240.
    static func dollars(_ amountInDollars: Double) -> String {
        if amountInDollars > 0 && amountInDollars < 0.01 { return "<$0.01" }
        if amountInDollars >= 1_000 {
            return "$" + amountInDollars.formatted(.number.precision(.fractionLength(0)))
        }
        return "$" + amountInDollars.formatted(.number.precision(.fractionLength(2)))
    }
}

/// Reading an amount of US dollars the user typed, and writing one back for editing: a monthly limit
/// (`SpendLimitEditorSheet`) and a price (the price sheets) read text the same way.
enum UsageAmountText {
    /// The dollars typed, or nil when the text isn't an amount of zero or more. "$", spaces and apostrophes are ignored;
    /// anything else but digits, "," and "." (a minus sign, a letter, "1e19") makes it no amount. The separators:
    /// - With both "," and ".", the last one is the decimal point and the other groups thousands: "1,234.56", "1.234,56".
    /// - One of them more than once groups thousands: "1,000,000", "1.000.000".
    /// - A single "." is the decimal point: "12.50", "0.125", "1.125".
    /// - A single "," is the decimal point ("7,5", "0,125"), except before exactly three digits after a whole number other
    ///   than 0, where it groups thousands: "1,000".
    static func dollars(from amountText: String) -> Double? {
        let ignoredCharacters: Set<Character> = ["$", "'", "’"]
        let amountCharacters = amountText.filter { !$0.isWhitespace && !ignoredCharacters.contains($0) }
        let isDigitOrSeparator: (Character) -> Bool = { ("0"..."9").contains($0) || $0 == "," || $0 == "." }
        guard amountCharacters.allSatisfy(isDigitOrSeparator), amountCharacters.contains(where: { ("0"..."9").contains($0) }) else {
            return nil
        }

        let commaCount = amountCharacters.filter { $0 == "," }.count
        let pointCount = amountCharacters.filter { $0 == "." }.count
        var decimalSeparator: Character?
        if commaCount > 0 && pointCount > 0 {
            decimalSeparator = amountCharacters.last { $0 == "," || $0 == "." }
        } else if pointCount == 1 {
            decimalSeparator = "."
        } else if commaCount == 1 {
            let partsAroundComma = amountCharacters.split(separator: ",", omittingEmptySubsequences: false)
            let wholePart = partsAroundComma[0]
            let partAfterComma = partsAroundComma[1]
            let groupsThousands = partAfterComma.count == 3 && wholePart.contains { $0 != "0" }
            decimalSeparator = groupsThousands ? nil : ","
        }

        let normalizedText: String
        if let decimalSeparator {
            let partsAroundDecimalSeparator = amountCharacters.split(separator: decimalSeparator, omittingEmptySubsequences: false)
            // A decimal point appears once: "1.234,5,6" is no amount.
            guard partsAroundDecimalSeparator.count == 2 else { return nil }
            let wholeDigits = partsAroundDecimalSeparator[0].filter { $0 != "," && $0 != "." }
            normalizedText = (wholeDigits.isEmpty ? "0" : wholeDigits) + "." + partsAroundDecimalSeparator[1]
        } else {
            normalizedText = amountCharacters.filter { $0 != "," && $0 != "." }
        }
        guard let amountDollars = Double(normalizedText), amountDollars.isFinite, amountDollars >= 0 else { return nil }
        return amountDollars
    }

    /// An amount as the field shows it for editing: no grouping and a "." decimal point, so it reads back as the same
    /// amount ("20", "12.5", "0.075", "1000000"). Never through `Int`, which can't hold every amount stored.
    static func editableText(for amountDollars: Double) -> String {
        amountDollars.formatted(
            .number.precision(.fractionLength(0...6)).grouping(.never).locale(Locale(identifier: "en_US_POSIX"))
        )
    }

    /// What will be saved, shown under the field: "$1,000.00", "$0.125".
    static func previewText(for amountDollars: Double) -> String {
        "$" + amountDollars.formatted(.number.precision(.fractionLength(2...6)))
    }
}

/// Giving a language model the price list doesn't have a price, per million tokens.
struct LanguageModelPriceEditorSheet: View {
    let modelName: String
    let providerName: String
    let existingPrices: LanguageModelTokenPrices?
    let onSave: (LanguageModelTokenPrices?) -> Void
    let onCancel: () -> Void

    @State private var inputPriceText = ""
    @State private var cachedInputPriceText = ""
    @State private var outputPriceText = ""

    private var enteredPrices: LanguageModelTokenPrices? {
        guard let inputPrice = UsageAmountText.dollars(from: inputPriceText),
              let outputPrice = UsageAmountText.dollars(from: outputPriceText) else { return nil }
        // An optional field left empty is no price; one with text that isn't an amount keeps Save off.
        let isCachedInputPriceEmpty = cachedInputPriceText.trimmingCharacters(in: .whitespaces).isEmpty
        let cachedInputPrice = UsageAmountText.dollars(from: cachedInputPriceText)
        guard isCachedInputPriceEmpty || cachedInputPrice != nil else { return nil }
        return LanguageModelTokenPrices(
            input: inputPrice,
            output: outputPrice,
            cacheWrite: nil,
            cacheRead: cachedInputPrice
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            UsagePriceSheetHeading(
                title: String(localized: "Price for \(modelName)", comment: "Price sheet title; the argument is the model's name."),
                explanation: String(
                    localized: "From \(providerName)'s pricing page, in US dollars per million tokens. Used for this model's usage, past and future.",
                    comment: "Language model price sheet explanation; the argument is the provider."
                )
            )
            UsagePriceField(
                title: String(localized: "Input", comment: "Language model price sheet: input tokens price field."),
                example: "2.50",
                text: $inputPriceText
            )
            UsagePriceField(
                title: String(localized: "Cached input (optional)", comment: "Language model price sheet: cached input price field."),
                example: "2.50",
                text: $cachedInputPriceText
            )
            UsagePriceField(
                title: String(localized: "Output", comment: "Language model price sheet: output tokens price field."),
                example: "2.50",
                text: $outputPriceText
            )
            UsagePriceSheetButtons(
                canRemove: existingPrices != nil,
                canSave: enteredPrices != nil,
                onRemove: { onSave(nil) },
                onCancel: onCancel,
                onSave: { onSave(enteredPrices) }
            )
        }
        .padding(20)
        .frame(width: 400)
        .background(DS.Colors.background)
        .onAppear {
            if let existingPrices {
                inputPriceText = UsageAmountText.editableText(for: existingPrices.input)
                outputPriceText = UsageAmountText.editableText(for: existingPrices.output)
                cachedInputPriceText = existingPrices.cacheRead.map { UsageAmountText.editableText(for: $0) } ?? ""
            }
        }
    }
}

/// Giving a speech-to-text or voice model the price list doesn't have a price: per hour of audio for speech-to-text, per
/// million characters for a voice, as those services bill.
struct SpeechServicePriceEditorSheet: View {
    let modelName: String
    let providerName: String
    let layer: SpeechUsageLayer
    let existingPrice: Double?
    let onSave: (Double?) -> Void
    let onCancel: () -> Void

    @State private var priceText = ""

    private var enteredPrice: Double? {
        UsageAmountText.dollars(from: priceText)
    }

    private var priceExplanation: String {
        switch layer {
        case .speechToText:
            return String(
                localized: "From \(providerName)'s pricing page, in US dollars per hour of audio. Used for this model's usage, past and future.",
                comment: "Speech-to-text price sheet explanation; the argument is the provider."
            )
        case .voice:
            return String(
                localized: "From \(providerName)'s pricing page, in US dollars per million characters. Used for this model's usage, past and future.",
                comment: "Voice price sheet explanation; the argument is the provider."
            )
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            UsagePriceSheetHeading(
                title: String(localized: "Price for \(modelName)", comment: "Price sheet title; the argument is the model's name."),
                explanation: priceExplanation
            )
            UsagePriceField(
                title: layer == .speechToText
                    ? String(localized: "Per hour of audio", comment: "Speech-to-text price sheet: price field.")
                    : String(localized: "Per million characters", comment: "Voice price sheet: price field."),
                example: "2.50",
                text: $priceText
            )
            UsagePriceSheetButtons(
                canRemove: existingPrice != nil,
                canSave: enteredPrice != nil,
                onRemove: { onSave(nil) },
                onCancel: onCancel,
                onSave: { onSave(enteredPrice) }
            )
        }
        .padding(20)
        .frame(width: 400)
        .background(DS.Colors.background)
        .onAppear {
            if let existingPrice {
                priceText = UsageAmountText.editableText(for: existingPrice)
            }
        }
    }
}

// MARK: - Shared sheet parts

private struct UsagePriceSheetHeading: View {
    let title: String
    let explanation: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(DS.Typography.headingSmall)
                .foregroundColor(DS.Colors.textPrimary)
            Text(explanation)
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A price field, with what will be saved under it once something is typed (or how to type it when it isn't an amount).
private struct UsagePriceField: View {
    let title: String
    /// What the empty field shows: an amount, like the one its hint asks for.
    let example: String
    @Binding var text: String

    private var underFieldText: String? {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let enteredDollars = UsageAmountText.dollars(from: text) else {
            return String(localized: "Type an amount, like 2.50", comment: "Price field hint when the text isn't an amount.")
        }
        return UsageAmountText.previewText(for: enteredDollars)
    }

    /// Something is typed, and it isn't an amount: the hint under the field says how to type one.
    private var isTextNotAnAmount: Bool {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        return UsageAmountText.dollars(from: text) == nil
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                TextField(title, text: $text, prompt: DS.noFieldPrompt)
                    .dsFieldExample(example, isShown: text.isEmpty)
                    .dsFieldChrome(hasError: isTextNotAnAmount)
                    .frame(width: 120)
                    .multilineTextAlignment(.trailing)
                if let underFieldText {
                    Text(underFieldText)
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                        .monospacedDigit()
                }
            }
        }
    }
}

/// Remove price (when there is one), Cancel and Save — Save the sheet's one primary action.
private struct UsagePriceSheetButtons: View {
    let canRemove: Bool
    let canSave: Bool
    let onRemove: () -> Void
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if canRemove {
                Button("Remove price", action: onRemove)
                    .dsGhostButtonStyle(size: .small)
            }
            Spacer()
            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
                .dsSecondaryButtonStyle(size: .small)
            Button("Save", action: onSave)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
                .dsPrimaryButtonStyle(size: .small)
        }
    }
}
