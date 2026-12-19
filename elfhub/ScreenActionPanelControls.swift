//
//  ScreenActionPanelControls.swift
//  elfhub
//
//  The menu bar panel's UI for real screen actions: the on/off toggle, the
//  Ask first / Auto / Allow all picker ("Allow all" only after a warning),
//  and the per-turn consent card (the same question as the approval popup,
//  ScreenActionApprovalPanel.swift). Split into its
//  own small views (each observing the coordinator directly) so CompanionPanelView
//  stays focused and these can evolve independently.
//

import SwiftUI

// MARK: - Action Mode Controls

/// The "Take actions" toggle plus, when enabled, the safety-mode picker.
/// Disabled entirely until Accessibility is granted, since nothing can fire
/// without it.
struct ScreenActionModeControls: View {
    @ObservedObject var coordinator: ScreenActionCoordinator
    let isAccessibilityGranted: Bool
    /// "Allow all" is only switched on after this warning is accepted.
    @State private var isConfirmingAllowEverything = false

    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    var body: some View {
        VStack(spacing: usesSettingsListStyle ? 0 : 8) {
            toggleRow

            if coordinator.isActionModeEnabled && isAccessibilityGranted {
                if usesSettingsListStyle {
                    SettingsRowDivider()
                }
                safetyModePicker
                if usesSettingsListStyle {
                    settingsSafetyModeExplanation
                        .padding(.bottom, 10)
                } else {
                    safetyModeExplanation
                }
            }
        }
        .alert("Dangerously allow everything?", isPresented: $isConfirmingAllowEverything) {
            Button("Allow everything", role: .destructive) {
                coordinator.setExecutionMode(.allowEverythingWithoutAsking)
            }
            Button("Keep asking", role: .cancel) {}
        } message: {
            Text("Your Elfs will click, type, send and delete without asking first. Only use this while you're watching the screen: press Esc, or touch the mouse or keyboard, to stop at once. Text on the screen or a web page could trick an Elf into doing something you didn't ask for. Passwords, private apps and private websites stay your step. This lasts until elfhub quits.")
        }
    }

    /// One line under the picker saying what the chosen mode does.
    private var safetyModeExplanation: some View {
        HStack(alignment: .top, spacing: 6) {
            if coordinator.executionMode == .allowEverythingWithoutAsking {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(DS.Typography.interface(size: 10, weight: .semibold))
                    .foregroundColor(DS.Colors.destructiveText)
            }
            Text(Self.explanation(for: coordinator.executionMode))
                .font(DS.Typography.interface(size: 11, weight: .regular))
                .foregroundColor(coordinator.executionMode == .allowEverythingWithoutAsking ? DS.Colors.destructiveText : DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    /// Settings: a short line for the chosen mode only, with the full sentence
    /// of every mode (each after its name) behind the ⓘ.
    private var settingsSafetyModeExplanation: some View {
        let isDangerous = coordinator.executionMode == .allowEverythingWithoutAsking
        return SettingsInfoLine(info: Self.everyModeExplanation) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if isDangerous {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(DS.Typography.interface(size: 10, weight: .semibold))
                        .foregroundColor(DS.Colors.destructiveText)
                }
                Text(Self.shortExplanation(for: coordinator.executionMode))
                    .font(DS.Typography.interface(size: 12, weight: .regular))
                    .foregroundColor(isDangerous ? DS.Colors.destructiveText : DS.Colors.textSecondary)
            }
        }
    }

    /// Every mode's full sentence, each after its name (the ⓘ in Settings).
    static var everyModeExplanation: String {
        safetyModeChoices
            .map { safetyModeChoice in "\(safetyModeChoice.label): \(explanation(for: safetyModeChoice.mode))" }
            .joined(separator: "\n\n")
    }

    /// The picker's segments, in order, with their short labels.
    private static let safetyModeChoices: [(label: String, mode: ScreenActionExecutionMode)] = [
        (String(localized: "Ask first", comment: "Before acting picker: ask before each new task and app."), .confirmEachAction),
        (String(localized: "Auto", comment: "Before acting picker: ask only before permanent actions."), .autoFire),
        (String(localized: "Allow all", comment: "Before acting picker: never ask first."), .allowEverythingWithoutAsking),
    ]

    static func explanation(for executionMode: ScreenActionExecutionMode) -> String {
        switch executionMode {
        case .confirmEachAction:
            return String(
                localized: "A popup asks before each new task and each new app. Press Return to go ahead.",
                comment: "Before acting picker: explanation of Ask first."
            )
        case .autoFire:
            return String(
                localized: "Acts without asking, except before sending, deleting or anything else that can't be taken back.",
                comment: "Before acting picker: explanation of Auto."
            )
        case .allowEverythingWithoutAsking:
            return String(
                localized: "Nothing asks first. Watch the screen and press Esc to stop. Goes back to asking when elfhub quits.",
                comment: "Before acting picker: explanation of Allow all."
            )
        }
    }

    /// The one-line version of `explanation(for:)` for Settings, which shows
    /// only the chosen mode; the menu bar panel keeps the full sentence.
    static func shortExplanation(for executionMode: ScreenActionExecutionMode) -> String {
        switch executionMode {
        case .confirmEachAction:
            return String(
                localized: "A popup asks before each new task and each new app.",
                comment: "Settings: short explanation of the Ask first mode."
            )
        case .autoFire:
            return String(
                localized: "Acts without asking, except before sending, deleting or anything permanent.",
                comment: "Settings: short explanation of the Auto mode."
            )
        case .allowEverythingWithoutAsking:
            return String(
                localized: "Nothing asks first. Press Esc to stop. Resets when elfhub quits.",
                comment: "Settings: short explanation of the Allow all mode."
            )
        }
    }

    private var toggleRow: some View {
        HStack {
            HStack(spacing: 8) {
                SettingsRowIcon(systemName: "hand.tap")

                VStack(alignment: .leading, spacing: usesSettingsListStyle ? 3 : 1) {
                    Text("Take actions")
                        .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: usesSettingsListStyle))
                        .foregroundColor(SettingsRowMetrics.titleColor(usesSettingsListStyle: usesSettingsListStyle))

                    if usesSettingsListStyle {
                        Text(isAccessibilityGranted
                             ? String(
                                 localized: "Let your Elfs click, type and scroll for you, step by step.",
                                 comment: "Settings: detail of the Take actions switch."
                             )
                             : String(
                                 localized: "Needs the Accessibility permission (Privacy and permissions).",
                                 comment: "Settings: detail of the Take actions switch without Accessibility."
                             ))
                            .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: true))
                            .foregroundColor(SettingsRowMetrics.detailColor(usesSettingsListStyle: true))
                    } else {
                        Text(isAccessibilityGranted
                             ? String(
                                 localized: "let your Elfs click, type and scroll for you",
                                 comment: "Menu bar panel: detail of the Take actions switch."
                             )
                             : String(
                                 localized: "needs accessibility permission",
                                 comment: "Menu bar panel: detail of the Take actions switch without Accessibility."
                             ))
                            .font(DS.Typography.interface(size: 10, weight: .regular))
                            .foregroundColor(DS.Colors.textTertiary)
                    }
                }
            }

            Spacer()

            Toggle("", isOn: Binding(
                get: { coordinator.isActionModeEnabled },
                set: { coordinator.setActionModeEnabled($0) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .tint(DS.Colors.controlTint)
            .scaleEffect(0.8)
            .disabled(!isAccessibilityGranted)
        }
        .padding(.vertical, SettingsRowMetrics.verticalPadding(usesSettingsListStyle: usesSettingsListStyle))
        .opacity(isAccessibilityGranted ? 1 : 0.5)
    }

    private var safetyModePicker: some View {
        HStack {
            Text("Before acting")
                .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: usesSettingsListStyle))
                .foregroundColor(SettingsRowMetrics.titleColor(usesSettingsListStyle: usesSettingsListStyle))

            Spacer()

            HStack(spacing: 0) {
                ForEach(Self.safetyModeChoices, id: \.label) { safetyModeChoice in
                    safetyModeButton(label: safetyModeChoice.label, mode: safetyModeChoice.mode)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .fill(DS.Colors.contrastTint.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
            )
        }
        .padding(.top, SettingsRowMetrics.verticalPadding(usesSettingsListStyle: usesSettingsListStyle))
        .padding(.bottom, usesSettingsListStyle ? 6 : 4)
    }

    private func safetyModeButton(label: String, mode: ScreenActionExecutionMode) -> some View {
        let isSelected = coordinator.executionMode == mode
        let isDangerous = mode == .allowEverythingWithoutAsking
        return Button(action: {
            if isDangerous && !isSelected {
                isConfirmingAllowEverything = true
            } else {
                coordinator.setExecutionMode(mode)
            }
        }) {
            Text(label)
                .font(DS.Typography.interface(size: 11, weight: .medium))
                .foregroundColor(isSelected ? (isDangerous ? DS.Colors.destructiveText : DS.Colors.textPrimary) : DS.Colors.textTertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(isSelected ? DS.Colors.contrastTint.opacity(0.1) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help(Self.explanation(for: mode))
    }
}

// MARK: - Consent Card

/// The per-turn consent card. Appears while an action is waiting on the user's
/// go-ahead, showing exactly what elfhub will do plus Confirm / Cancel. The
/// hands-free path is saying "go"; this card is the on-screen equivalent.
struct ScreenActionConsentCard: View {
    @ObservedObject var coordinator: ScreenActionCoordinator
    /// The main elf's name: "Juniper wants to".
    let elfName: String

    var body: some View {
        if let pendingConsent = coordinator.pendingConsent {
            // An approval waiting on you (brand chapter 07): a card with an
            // amber left edge; going ahead is the primary button and
            // declining the quiet secondary one — never a red button here.
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: pendingConsent.includesHighRiskAction
                          ? "exclamationmark.triangle"
                          : "hand.tap")
                        .font(DS.Typography.interface(size: 12, weight: .semibold))
                        .foregroundColor(DS.Colors.warning)

                    Text(pendingConsent.includesHighRiskAction
                         ? String(localized: "Confirm this action", comment: "Screen action consent card: heading for a high-risk step.")
                         : String(localized: "\(elfName) wants to", comment: "Screen action consent card: heading before what the Elf wants to do."))
                        .font(DS.Typography.smallMedium)
                        .foregroundColor(DS.Colors.textSecondary)

                    Spacer()

                    DSStatusBadge(text: String(localized: "Waiting on you", comment: "Screen action consent card: status badge."), tone: .warning)
                }

                Text(pendingConsent.summary)
                    .font(DS.Typography.body)
                    .foregroundColor(DS.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button("Go ahead") { coordinator.confirmPendingActions() }
                        .dsPrimaryButtonStyle(isFullWidth: true, size: .small)
                    Button("Cancel") { coordinator.cancelPendingActions() }
                        .dsSecondaryButtonStyle(isFullWidth: true, size: .small)
                }

                // The spoken word is the parser's own, passed in so no translation can change it.
                Text(
                    "Or press Return in the popup, or just say \u{201C}\(SpokenConfirmationParser.shortestSpokenYes)\u{201D}.",
                    comment: "Screen action approval panel: other ways to say yes. The argument is the English word to say (“go”): it is matched in English, so the app fills it in and it is never translated."
                )
                    .font(DS.Typography.micro)
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(12)
            .padding(.leading, 3)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous)
                    .fill(DS.Colors.surface1)
            )
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(DS.Colors.warning)
                    .frame(width: 3)
            }
            .clipShape(RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous)
                    .strokeBorder(DS.Colors.borderSubtle, lineWidth: 1)
            )
        }
    }
}
