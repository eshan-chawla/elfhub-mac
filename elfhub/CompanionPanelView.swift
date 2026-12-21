//
//  CompanionPanelView.swift
//  elfhub
//
//  The compact floating-panel experience hosted in the menu bar NSPanel.
//  Shows the companion voice status, push-to-talk shortcut, the input mode,
//  open chat and screen actions. Models, voices and every other setting live
//  in the main window's Settings; quitting is the Dock's or ⌘Q's job. Until
//  setup is done the panel just points to the main window. All row visuals live
//  in CompanionPanelComponents.swift so the main window (MainAppView) and
//  this panel stay consistent.
//
//  Designed to feel like Loom's recording panel — dark, rounded, minimal.
//

import AppKit
import SwiftUI

struct CompanionPanelView: View {
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            panelHeader
            Divider()
                .background(DS.Colors.borderSubtle)
                .padding(.horizontal, 16)

            // The Elf you talk to (every Elf is its own profile): its stream is the one Chat opens.
            if isSetupComplete {
                ElfSwitcher(
                    companionManager: companionManager,
                    style: .compact,
                    onOpenProfile: { elfIdentifier in companionManager.openElfProfile(elfIdentifier: elfIdentifier) }
                )
                .padding(.horizontal, 12)
                .padding(.top, 10)
            }

            permissionsCopySection
                .padding(.top, 16)
                .padding(.horizontal, 16)

            if isSetupComplete {
                Spacer()
                    .frame(height: 12)

                InputModePicker(companionManager: companionManager)
                    .padding(.horizontal, 16)

                // Hands-free: only ever switched on here, by the user.
                if companionManager.interactionInputMode.isVoiceInputEnabled {
                    HandsFreeModeToggleRow(
                        handsFreeSession: companionManager.handsFreeSession,
                        setHandsFreeModeOn: { companionManager.setHandsFreeModeOn($0) }
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                }

                ScreenActionModeControls(
                    coordinator: companionManager.screenActionCoordinator,
                    isAccessibilityGranted: companionManager.hasAccessibilityPermission
                )
                .padding(.horizontal, 16)
                .padding(.top, 4)

                ScreenActionConsentCard(
                coordinator: companionManager.screenActionCoordinator,
                elfName: companionManager.elfManager.mainElf.configuration.identity.name
            )
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                // A take that couldn't be typed waits here for Copy.
                LastDictationRow(focusedFieldDictationController: companionManager.focusedFieldDictationController)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }

            if !isSetupComplete {
                Spacer()
                    .frame(height: 16)

                finishSetupButton
                    .padding(.horizontal, 16)
            }

            Spacer()
                .frame(height: 12)

            // The footer opens the main window (Chat, Settings); before
            // onboarding the window only shows setup, which the Finish setup
            // button already opens, so there's no footer.
            if companionManager.hasCompletedOnboarding {
                Divider()
                    .background(DS.Colors.borderSubtle)
                    .padding(.horizontal, 16)

                footerSection
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
        }
        .frame(width: 320)
        .background(panelBackground)
    }

    /// "Hold Control + Option to talk. Hold Fn to dictate."
    private var voiceInstructionsText: String {
        let pushToTalkShortcutText = companionManager.pushToTalkShortcutOption.displayText
        guard let dictationShortcutOption = companionManager.focusedFieldDictationController.dictationShortcutOption else {
            return String(
                localized: "Hold \(pushToTalkShortcutText) to talk.",
                comment: "Menu bar panel: how to talk; the shortcut's keys."
            )
        }
        let dictationShortcutText = dictationShortcutOption.displayText
        return String(
            localized: "Hold \(pushToTalkShortcutText) to talk. Hold \(dictationShortcutText) to dictate.",
            comment: "Menu bar panel: how to talk and dictate; the shortcuts' keys."
        )
    }

    /// Onboarded and holding the permissions the active input modes need.
    private var isSetupComplete: Bool {
        companionManager.hasCompletedOnboarding && companionManager.hasPermissionsRequiredForActiveModes
    }

    // MARK: - Header

    private var panelHeader: some View {
        HStack {
            // No status label: the on-screen pill already shows listening,
            // thinking and acting, so the header stays just the wordmark.
            BrandWordmark(height: 14)

            Spacer()

            Button(action: {
                NotificationCenter.default.post(name: .dismissCompanionPanel, object: nil)
            }) {
                Image(systemName: "xmark")
                    .font(DS.Typography.interface(size: 10, weight: .semibold))
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(width: 20, height: 20)
                    .background(
                        Circle()
                            .fill(DS.Colors.contrastTint.opacity(0.08))
                    )
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .help("Close")
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    // MARK: - Permissions Copy

    @ViewBuilder
    private var permissionsCopySection: some View {
        if isSetupComplete {
            Text(companionManager.interactionInputMode.isVoiceInputEnabled
                 ? voiceInstructionsText
                 : String(
                     localized: "Click Chat below and ask your Elf, an AI agent, anything.",
                     comment: "Menu bar panel hint in text-only mode."
                 ))
                .font(DS.Typography.interface(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if companionManager.hasCompletedOnboarding {
            // Permissions were revoked after onboarding — tell user to re-grant
            VStack(alignment: .leading, spacing: 6) {
                Text("Permissions needed")
                    .font(DS.Typography.interface(size: 12, weight: .bold))
                    .foregroundColor(DS.Colors.textSecondary)

                Text("Some permissions were revoked. Grant them in the elfhub window to keep using it.")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Welcome to elfhub.")
                    .font(DS.Typography.interface(size: 12, weight: .bold))
                    .foregroundColor(DS.Colors.textSecondary)

                Text("Pick your speech, language and voice models, confirm the shortcut and grant permissions in the elfhub window.")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Finish Setup Button

    private var finishSetupButton: some View {
        Button(action: { companionManager.showMainWindow() }) {
            Text(companionManager.hasCompletedOnboarding
                 ? String(localized: "Open elfhub", comment: "Menu bar panel button that opens the main window.")
                 : String(localized: "Finish setup", comment: "Menu bar panel button before onboarding is done."))
        }
        .dsPrimaryButtonStyle(isFullWidth: true)
    }

    // MARK: - Footer

    /// Chat opens the main window on the selected Elf's stream; Settings opens
    /// it on Settings › General, like ⌘, does.
    private var footerSection: some View {
        HStack {
            PanelFooterButton(
                iconName: "bubble.left.and.text.bubble.right",
                title: String(localized: "Chat", comment: "Menu bar panel footer button.")
            ) {
                companionManager.showMainWindow(section: .chat)
            }

            Spacer()

            PanelFooterButton(iconName: "gearshape", title: String(localized: "Settings", comment: "Menu bar panel footer button.")) {
                companionManager.showMainWindow(section: .settings(.general))
            }
        }
    }

    // MARK: - Visual Helpers

    /// The panel floats over other windows, so it gets a hairline edge as
    /// well as its shadow.
    private var panelBackground: some View {
        RoundedRectangle(cornerRadius: DS.CornerRadius.dialog, style: .continuous)
            .fill(DS.Colors.background)
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.dialog, style: .continuous)
                    .strokeBorder(DS.Colors.borderSubtle, lineWidth: 1)
            )
            .dsShadow(.extraLarge)
    }
}

/// The switch for hands-free mode. Follows the session, so it shows off as
/// soon as the mode ends itself (quiet, lock, a spend limit).
private struct HandsFreeModeToggleRow: View {
    @ObservedObject var handsFreeSession: HandsFreeSession
    let setHandsFreeModeOn: (Bool) -> Void

    var body: some View {
        HStack {
            HStack(spacing: 8) {
                SettingsRowIcon(systemName: "waveform")

                VStack(alignment: .leading, spacing: 1) {
                    Text("Hands-free")
                        .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: false))
                        .foregroundColor(SettingsRowMetrics.titleColor(usesSettingsListStyle: false))
                    Text(handsFreeSession.isOn
                         ? String(
                             localized: "listening for a sentence; off after two quiet minutes",
                             comment: "Menu bar panel: Hands-free row while on."
                         )
                         : String(localized: "talk without holding a key", comment: "Menu bar panel: Hands-free row while off."))
                        .font(DS.Typography.interface(size: 10, weight: .regular))
                        .foregroundColor(DS.Colors.textTertiary)
                }
            }

            Spacer()

            Toggle("", isOn: Binding(
                get: { handsFreeSession.isOn },
                set: { setHandsFreeModeOn($0) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .tint(DS.Colors.controlTint)
            .scaleEffect(0.8)
            .pointerCursor()
            .accessibilityLabel("Hands-free")
        }
        .padding(.vertical, SettingsRowMetrics.verticalPadding(usesSettingsListStyle: false))
    }
}

/// A quiet text button for the panel's footer: grey, darkening on hover so
/// it reads as clickable, with the pointer cursor.
private struct PanelFooterButton: View {
    let iconName: String
    let title: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: iconName)
                    .font(DS.Typography.interface(size: 11, weight: .medium))
                Text(title)
                    .font(DS.Typography.interface(size: 12, weight: .medium))
            }
            .foregroundColor(isHovered ? DS.Colors.textSecondary : DS.Colors.textTertiary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .onHover { isHovering in
            isHovered = isHovering
        }
    }
}
