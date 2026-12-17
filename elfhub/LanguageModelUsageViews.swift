//
//  LanguageModelUsageViews.swift
//  elfhub
//
//  The pieces of Settings › Usage & limits shared with other screens: how token
//  counts and dollars are written (`LanguageModelUsageFormatting`, also used
//  by the spend-limit and balance lines), and the two sheets that give a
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

    /// "17 Nov 2026" from "2026-11-17", or the text as it is.
    static func priceListDate(_ pricesAsOf: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        guard let priceListDate = parser.date(from: pricesAsOf) else { return pricesAsOf }
        return priceListDate.formatted(date: .abbreviated, time: .omitted)
    }
}

/// Reading a price the user typed into one of the price sheets.
enum UsagePriceText {
    /// "$2.50", "2,50" and "2.5" are 2.5; empty, negative or not a number is nil. A price can have three decimals
    /// ("0.075"), so a comma is always read as the decimal point here.
    static func price(from priceText: String) -> Double? {
        let cleanedText = priceText.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ",", with: ".")
        guard let price = Double(cleanedText), price.isFinite, price >= 0 else { return nil }
        return price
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
        guard let inputPrice = UsagePriceText.price(from: inputPriceText),
              let outputPrice = UsagePriceText.price(from: outputPriceText) else { return nil }
        return LanguageModelTokenPrices(
            input: inputPrice,
            output: outputPrice,
            cacheWrite: nil,
            cacheRead: UsagePriceText.price(from: cachedInputPriceText)
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            UsagePriceSheetHeading(
                title: "Price for \(modelName)",
                explanation: "From \(providerName)'s pricing page, in US dollars per million tokens. Used for this model's usage, past and future."
            )
            UsagePriceField(title: "Input", placeholder: "$ per 1M", text: $inputPriceText)
            UsagePriceField(title: "Cached input (optional)", placeholder: "$ per 1M", text: $cachedInputPriceText)
            UsagePriceField(title: "Output", placeholder: "$ per 1M", text: $outputPriceText)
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
                inputPriceText = String(existingPrices.input)
                outputPriceText = String(existingPrices.output)
                cachedInputPriceText = existingPrices.cacheRead.map { String($0) } ?? ""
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
        UsagePriceText.price(from: priceText)
    }

    private var unitDescription: String {
        switch layer {
        case .speechToText: return "per hour of audio"
        case .voice: return "per million characters"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            UsagePriceSheetHeading(
                title: "Price for \(modelName)",
                explanation: "From \(providerName)'s pricing page, in US dollars \(unitDescription). Used for this model's usage, past and future."
            )
            UsagePriceField(
                title: layer == .speechToText ? "Per hour of audio" : "Per million characters",
                placeholder: layer == .speechToText ? "$ per hour" : "$ per 1M",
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
                priceText = String(existingPrice)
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

private struct UsagePriceField: View {
    let title: String
    let placeholder: String
    @Binding var text: String

    var body: some View {
        HStack {
            Text(title)
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
            Spacer()
            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 120)
                .multilineTextAlignment(.trailing)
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
