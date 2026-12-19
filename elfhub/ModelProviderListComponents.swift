//
//  ModelProviderListComponents.swift
//  elfhub
//
//  The pieces every layer on Settings › Models (and onboarding) is built
//  from, so speech-to-text, the language model and the voice read the same
//  way: a row per provider set up (the one in use marked, with a blue edge),
//  an "Add" link, a grid of providers grouped by where they run, and an
//  inline editor panel with a header and Done.
//

import AppKit
import SwiftUI

/// A small coloured tag on a provider row ("sees screen", "needs key").
struct ModelProviderRowBadge: Identifiable {
    enum Tone {
        case positive
        case neutral
        case warning
    }

    let text: String
    let tone: Tone

    var id: String { text }

    /// The status badge's tone whose colours the pill takes: the tone's words on its soft fill (and the neutral
    /// tone's edge), the pairs `BrandContrastTests` pins at 4.5 to 1.
    var statusTone: DSStatusTone {
        switch tone {
        case .positive: return .success
        case .neutral: return .neutral
        case .warning: return .warning
        }
    }
}

/// One provider that's set up: click it to use it; pencil edits, trash removes.
struct ModelProviderRow: View {
    let title: String
    var detail: String? = nil
    let isActive: Bool
    var badges: [ModelProviderRowBadge] = []
    /// Lighter text, for a row that turns something off ("Don't speak").
    var isQuiet: Bool = false
    let onSelect: () -> Void
    var onEdit: (() -> Void)? = nil
    var onRemove: (() -> Void)? = nil
    var editHelp: String = String(localized: "Edit", comment: "Model provider row: help and label of the pencil button.")
    var removeHelp: String = String(localized: "Remove", comment: "Model provider row: help and label of the trash button.")
    var selectAccessibilityName: String = String(
        localized: "Use this",
        comment: "Model provider row: accessibility name of the select button."
    )

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isActive ? "largecircle.fill.circle" : "circle")
                .font(DS.Typography.interface(size: 14))
                .foregroundColor(isActive ? DS.Colors.accentText : DS.Colors.textTertiary)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(DS.Typography.interface(size: 13, weight: .medium))
                    .foregroundColor(isQuiet && !isActive ? DS.Colors.textSecondary : DS.Colors.textPrimary)
                    .lineLimit(1)
                    .help(Text(title))
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(Text(detail))
                }
            }

            Spacer(minLength: 4)

            if isActive {
                InUseBadge()
            }

            ForEach(badges) { badge in
                ModelProviderBadgeView(badge: badge)
            }

            if let onEdit {
                Button(action: onEdit) {
                    Image(systemName: "pencil").foregroundColor(DS.Colors.textTertiary)
                }
                .buttonStyle(.plain)
                .help(editHelp)
                .accessibilityLabel(editHelp)
                .pointerCursor()
            }

            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "trash").foregroundColor(DS.Colors.textTertiary)
                }
                .buttonStyle(.plain)
                .help(removeHelp)
                .accessibilityLabel(removeHelp)
                .pointerCursor()
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                .fill(DS.Colors.contrastTint.opacity(isActive ? 0.08 : 0.03))
        )
        // The provider in use gets a blue edge, so it stands out from a
        // glance rather than only by its radio dot.
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                .strokeBorder(DS.Colors.accentText, lineWidth: isActive ? 1 : 0)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: selectAccessibilityName, onSelect)
        .pointerCursor()
    }
}

struct ModelProviderBadgeView: View {
    let badge: ModelProviderRowBadge

    var body: some View {
        Text(badge.text)
            .font(DS.Typography.interface(size: 10, weight: .medium))
            .foregroundColor(badge.statusTone.textColor)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            // Circular ends, so the neutral pill's edge shows no ticks where it turns.
            .background(Capsule(style: .circular).fill(badge.statusTone.backgroundColor))
            .overlay {
                if let edgeColor = badge.statusTone.edgeColor {
                    Capsule(style: .circular).strokeBorder(edgeColor, lineWidth: 1)
                }
            }
    }
}

/// "+ Add a model" (or a voice, or speech recognition).
struct ModelProviderAddButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                Text(title)
            }
            .font(DS.Typography.interface(size: 12, weight: .medium))
            .foregroundColor(DS.Colors.accentText)
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }
}

/// One tile in an "Add" grid.
struct ModelProviderPresetTile: View {
    let title: String
    var subtitle: String? = nil
    /// Keeps an empty second line, so tiles in a row where another has a
    /// subtitle are the same height.
    var reservesSubtitleLine: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                    .help(Text(title))
                if subtitle != nil || reservesSubtitleLine {
                    Text(subtitle ?? " ")
                        .font(DS.Typography.interface(size: 10))
                        .foregroundColor(DS.Colors.textTertiary)
                        .lineLimit(1)
                        .help(Text(subtitle ?? " "))
                        .accessibilityHidden(subtitle == nil)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .fill(DS.Colors.contrastTint.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }
}

/// A titled group of tiles in an "Add" grid.
struct ModelProviderPresetGroup<Tiles: View>: View {
    let group: ModelProviderAddGroup
    @ViewBuilder let tiles: () -> Tiles

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(group.displayTitle)
                .dsLabelStyle()
                .foregroundColor(DS.Colors.textTertiary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 6)], alignment: .leading, spacing: 6) {
                tiles()
            }
        }
    }
}

/// An "Add" grid with its groups and a Cancel (when there's a list to go
/// back to).
struct ModelProviderAddPicker<Groups: View>: View {
    var onCancel: (() -> Void)? = nil
    @ViewBuilder let groups: () -> Groups

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            groups()
            if let onCancel {
                Button("Cancel", action: onCancel)
                    .pointerCursor()
            }
        }
    }
}

/// An inline editor for one provider: a header (with the key page when
/// there is one), its fields, and Done / Cancel.
struct ModelProviderEditorPanel<Content: View>: View {
    let title: String
    var explanation: String? = nil
    var apiKeyPageURL: URL? = nil
    var primaryTitle: String = String(localized: "Done", comment: "Model provider editor panel: default primary button.")
    let onPrimary: () -> Void
    /// Nil hides Cancel (fields that save as they change have nothing to undo).
    var onCancel: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title)
                    .font(DS.Typography.interface(size: 13, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                Spacer()
                if let apiKeyPageURL {
                    Button(action: { NSWorkspace.shared.open(apiKeyPageURL) }) {
                        HStack(spacing: 3) {
                            Text("Get an API key")
                            Image(systemName: "arrow.up.right")
                        }
                        .font(DS.Typography.interface(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.accentText)
                    }
                    .buttonStyle(.plain)
                    .help("Opens the provider's key page in your browser")
                    .pointerCursor()
                }
            }

            if let explanation {
                Text(explanation)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            content()

            HStack(spacing: 10) {
                Button(action: onPrimary) {
                    Text(primaryTitle)
                }
                .dsPrimaryButtonStyle(isFullWidth: true)

                if let onCancel {
                    Button(action: onCancel) {
                        Text("Cancel")
                    }
                    .dsSecondaryButtonStyle(isFullWidth: true)
                }
            }
            .padding(.top, 4)
        }
    }
}
