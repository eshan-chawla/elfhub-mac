//
//  SettingsListComponents.swift
//  elfhub
//
//  The look of the Settings pages: section headings and plain rows (title,
//  grey description, control on the right) separated by hairline dividers —
//  no boxes. The row views are shared with onboarding, the menu bar panel and
//  Elf pages, where they keep their compact look with an icon; they switch to
//  the list look only when a Settings page sets `usesSettingsListStyle`.
//

import SwiftUI

// MARK: - List style flag

private struct UsesSettingsListStyleKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True on the Settings pages: shared rows drop their icon and use the
    /// larger list typography with room between rows for the dividers.
    var usesSettingsListStyle: Bool {
        get { self[UsesSettingsListStyleKey.self] }
        set { self[UsesSettingsListStyleKey.self] = newValue }
    }
}

/// The typography and spacing shared rows use in each style, so every row
/// on a Settings page lines up with the others.
enum SettingsRowMetrics {
    static func titleFont(usesSettingsListStyle: Bool) -> Font {
        usesSettingsListStyle
            ? DS.Typography.interface(size: 13, weight: .regular)
            : DS.Typography.interface(size: 13, weight: .medium)
    }

    static func titleColor(usesSettingsListStyle: Bool) -> Color {
        usesSettingsListStyle ? DS.Colors.textPrimary : DS.Colors.textSecondary
    }

    static func detailFont(usesSettingsListStyle: Bool) -> Font {
        DS.Typography.interface(size: usesSettingsListStyle ? 12 : 11)
    }

    static func detailColor(usesSettingsListStyle: Bool) -> Color {
        usesSettingsListStyle ? DS.Colors.textSecondary : DS.Colors.textTertiary
    }

    static func verticalPadding(usesSettingsListStyle: Bool) -> CGFloat {
        usesSettingsListStyle ? 10 : 4
    }
}

// MARK: - Row icon

/// A shared row's leading icon: shown in the compact look, left out on the
/// Settings pages, where rows are plain text like the rest of the list.
struct SettingsRowIcon: View {
    let systemName: String
    var color: Color = DS.Colors.textTertiary

    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    var body: some View {
        if !usesSettingsListStyle {
            Image(systemName: systemName)
                .font(DS.Typography.interface(size: 12, weight: .medium))
                .foregroundColor(color)
                .frame(width: 16)
        }
    }
}

// MARK: - Section

/// One group of settings on a page: a heading, an optional line under it,
/// then its rows. Sections are set apart by space, never by a box.
struct SettingsSection<Content: View>: View {
    let title: String
    var caption: String? = nil
    /// The caption's full explanation when the caption itself is kept short.
    var info: String? = nil
    var trailingAccessory: AnyView? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                Text(title)
                    .font(DS.Typography.headingSmall)
                    .foregroundColor(DS.Colors.textPrimary)
                Spacer(minLength: 8)
                if let trailingAccessory {
                    trailingAccessory
                }
            }
            if let caption {
                SettingsInfoLine(info: info) {
                    Text(caption)
                        .font(DS.Typography.interface(size: 12))
                        .foregroundColor(DS.Colors.textSecondary)
                }
                .padding(.top, 4)
            }
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 12)
    }
}

// MARK: - Divider

/// The hairline between two rows of a section.
struct SettingsRowDivider: View {
    var body: some View {
        Rectangle()
            .fill(DS.Colors.borderSubtle)
            .frame(height: 1)
            .frame(maxWidth: .infinity)
    }
}

/// A row that is just a title, a description and a control on the right —
/// for settings whose control isn't a switch (a button, a picker).
struct SettingsLabeledRow<Control: View>: View {
    let title: String
    var detail: String? = nil
    /// The row's full explanation; the ⓘ sits at the end of the detail line,
    /// or after the title when the row has no detail.
    var info: String? = nil
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                SettingsInfoLine(info: detail == nil ? info : nil) {
                    Text(title)
                        .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: true))
                        .foregroundColor(SettingsRowMetrics.titleColor(usesSettingsListStyle: true))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let detail {
                    SettingsInfoLine(info: info) {
                        Text(detail)
                            .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: true))
                            .foregroundColor(SettingsRowMetrics.detailColor(usesSettingsListStyle: true))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 8)
            control()
        }
        .padding(.vertical, SettingsRowMetrics.verticalPadding(usesSettingsListStyle: true))
    }
}

// MARK: - Info button

/// A small ⓘ whose popover holds a line's full explanation word for word, so
/// the visible line can stay short without losing anything (privacy and
/// network disclosures included).
struct SettingsInfoButton: View {
    let explanation: String

    @State private var isExplanationShown = false
    @State private var isHovering = false

    var body: some View {
        Button {
            isExplanationShown.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(isHovering ? DS.Colors.textSecondary : DS.Colors.textTertiary)
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .onHover { isHovering = $0 }
        .accessibilityLabel("More information")
        .help("More information")
        .popover(isPresented: $isExplanationShown, arrowEdge: .bottom) {
            // Paragraph breaks (\n\n) in an explanation render as they are.
            Text(explanation)
                .font(DS.Typography.body)
                .foregroundColor(DS.Colors.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 320, alignment: .leading)
                .padding(14)
        }
    }
}

/// A line of text with its ⓘ at the end. The ⓘ is a separate trailing view
/// (not text) so it stays clickable and keeps its own hover.
struct SettingsInfoLine<Line: View>: View {
    let info: String?
    @ViewBuilder let line: () -> Line

    var body: some View {
        if let info {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                line()
                    .fixedSize(horizontal: false, vertical: true)
                SettingsInfoButton(explanation: info)
                Spacer(minLength: 0)
            }
        } else {
            line()
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Row detail

/// The grey line under a custom row's title, in the same type as the shared
/// rows' details. Custom rows use this so the Settings text check can see
/// their wording.
struct SettingsRowDetail: View {
    let text: String

    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    var body: some View {
        Text(text)
            .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: usesSettingsListStyle))
            .foregroundColor(SettingsRowMetrics.detailColor(usesSettingsListStyle: usesSettingsListStyle))
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - More disclosure

/// Holds a section's rare rows behind a "More" row. It starts closed on every
/// visit (the state is not remembered) so the page opens short.
struct SettingsMoreDisclosure<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    @State private var isOpen = false
    @State private var isHovering = false

    init(
        title: String = String(localized: "More", comment: "Settings: default title of a disclosure that shows more rows."),
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isOpen.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(DS.Typography.interface(size: 10, weight: .semibold))
                        .frame(width: 12)
                    Text(title)
                        .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: true))
                    Spacer(minLength: 0)
                }
                .foregroundColor(isHovering ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                .padding(.vertical, SettingsRowMetrics.verticalPadding(usesSettingsListStyle: true))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .onHover { isHovering = $0 }
            .accessibilityLabel(title)
            .accessibilityValue(isOpen
                ? String(localized: "expanded", comment: "Settings: accessibility value of an open More disclosure.")
                : String(localized: "collapsed", comment: "Settings: accessibility value of a closed More disclosure."))

            if isOpen {
                VStack(alignment: .leading, spacing: 0) {
                    content()
                }
            }
        }
    }
}
