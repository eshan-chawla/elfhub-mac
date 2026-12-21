//
//  ElfEffectApprovalCardView.swift
//  elfhub
//
//  The approval card as the user sees it — in the chat (TextChatView) and on
//  a parked task's row (ElfTaskRow): who asks, what will happen in plain
//  words, the exact payload verbatim, and Allow (the card's one main
//  button), Always allow (only where the card offers it) and Don't allow.
//  The status pill says a card waits; the card itself is answered here, by
//  a click, or by typing "allow" or "no" into the chat. Nothing on it moves
//  or fades in by itself.
//
//  Also the Elf page's "Always allowed" list, where the user takes one back.
//

import SwiftUI

struct ElfEffectApprovalCardView: View {
    let card: ElfEffectApprovalCard
    let onAnswer: (ElfEffectApprovalAnswer) -> Void

    /// Long payloads scroll inside the card rather than push the chat away.
    private static let payloadMaximumHeight: CGFloat = 160

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Text(card.title)
                .font(DS.Typography.interface(size: 13, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
            Text(card.shownPlainWords)
                .font(DS.Typography.interface(size: 13))
                .foregroundColor(DS.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            // Exactly what will run, as it will run.
            ScrollView {
                Text(card.request.exactPayload)
                    .font(DS.Typography.mono(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DS.Spacing.sm)
            }
            .frame(maxHeight: Self.payloadMaximumHeight)
            .fixedSize(horizontal: false, vertical: true)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .fill(DS.Colors.surface2)
            )
            .accessibilityLabel("What will run: \(card.request.exactPayload)")
            if let withheldAlwaysAllowNote = card.withheldAlwaysAllowNote {
                Text(withheldAlwaysAllowNote)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: DS.Spacing.sm) {
                Spacer(minLength: 0)
                Button("Don't allow") { onAnswer(.dontAllow) }
                    .dsSecondaryButtonStyle(size: .small)
                    .help("It won't be done")
                if card.offersAlwaysAllow {
                    Button("Always allow") { onAnswer(.allowAlways) }
                        .dsSecondaryButtonStyle(size: .small)
                        .help("Allow this now and from now on; take it back in the Elf's profile")
                }
                Button("Allow") { onAnswer(.allowOnce) }
                    .dsPrimaryButtonStyle(size: .small)
                    .help("Do exactly this, once")
            }
            // Always allow's scope, beside its button: what it would let run without asking.
            if let alwaysAllowScopeText = card.alwaysAllowScopeText {
                Text(alwaysAllowScopeText)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .dsCard(padding: DS.Spacing.md)
    }
}

/// The Elf page's list of effects the user chose "Always allow" for, each
/// with a way to take it back (the card asks again from then on). Shown only
/// when there is something to list.
struct ElfAlwaysAllowedSection: View {
    let home: ElfHome

    /// Read when the page is built (an empty section draws nothing, so it
    /// has no appearance to reload on) and again after each change here.
    @State private var alwaysAllowedEntries: [ElfEffectAlwaysAllowEntry]
    @State private var errorMessage: String?

    init(home: ElfHome) {
        self.home = home
        _alwaysAllowedEntries = State(initialValue: ElfEffectAlwaysAllowStore(home: home).entries())
    }

    var body: some View {
        // Always there (empty when nothing is allowed), so it reloads when the
        // page appears, when elfhub comes to the front, and when a card adds
        // or takes one back — even if it started with an empty list.
        VStack(alignment: .leading, spacing: 0) {
            if !alwaysAllowedEntries.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    LayerFieldLabel(text: String(
                        localized: "Always allowed",
                        comment: "Elf page: heading of the list of always-allowed effects."
                    ))
                    Text("Done without asking unless it read something from outside.")
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(alwaysAllowedEntries) { alwaysAllowedEntry in
                        HStack(spacing: 8) {
                            Text(alwaysAllowedEntry.label.shownText)
                                .font(DS.Typography.interface(size: 12))
                                .foregroundColor(DS.Colors.textSecondary)
                                .lineLimit(2)
                            Spacer()
                            Button("Stop allowing") { revoke(alwaysAllowedEntry) }
                                .dsSecondaryButtonStyle(size: .small)
                                .help("Ask on the card again from now on")
                        }
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(DS.Typography.interface(size: 11))
                            .foregroundColor(DS.Colors.destructiveText)
                    }
                }
                .mainAppCard()
            }
        }
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: ElfEffectAlwaysAllowStore.didChangeNotification)) { _ in reload() }
    }

    private func reload() {
        alwaysAllowedEntries = ElfEffectAlwaysAllowStore(home: home).entries()
    }

    private func revoke(_ alwaysAllowedEntry: ElfEffectAlwaysAllowEntry) {
        do {
            try ElfEffectAlwaysAllowStore(home: home).revoke(alwaysAllowedEntry)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        reload()
    }
}
