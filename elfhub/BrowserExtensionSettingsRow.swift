//
//  BrowserExtensionSettingsRow.swift
//  elfhub
//
//  Settings › Tools and capabilities › Acting on your screen › "Browser
//  extension": whether elfhub's extension is connected, the installed
//  Chromium browsers each with Install or Manage (BrowserExtensionBrowserList,
//  the same list as onboarding's Browser step), and once set up Show folder
//  and Remove. It makes no network request; the user loads the extension in
//  the browser Install opens. Its state and button actions are
//  BrowserExtensionSettingsRowState (tested).
//

import AppKit
import SwiftUI

struct BrowserExtensionSettingsRow: View {
    @ObservedObject private var browserExtensionBridge = BrowserExtensionBridge.shared

    private let browserExtensionSetup = BrowserExtensionSetup()

    @State private var rowState = BrowserExtensionSettingsRowState()

    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    private var setupStatus: BrowserExtensionSetupStatus {
        BrowserExtensionSetupStatus(connectedBrowserNames: browserExtensionBridge.connectedBrowserNames, isSetUp: rowState.isSetUp)
    }

    // Green only for "connected": color is kept for meaning.
    private var statusTone: DSStatusTone {
        switch setupStatus {
        case .connected: return .success
        case .setUpButNotConnected, .notSetUp: return .neutral
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: usesSettingsListStyle ? 3 : 4) {
            HStack {
                HStack(spacing: 8) {
                    SettingsRowIcon(systemName: "puzzlepiece.extension")
                    Text("Browser extension")
                        .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: usesSettingsListStyle))
                        .foregroundColor(SettingsRowMetrics.titleColor(usesSettingsListStyle: usesSettingsListStyle))
                }
                Spacer(minLength: 16)
                DSStatusBadge(text: setupStatus.statusText, tone: statusTone)
            }

            VStack(alignment: .leading, spacing: 8) {
                if usesSettingsListStyle {
                    SettingsInfoLine(info: BrowserExtensionDescriptions.settingsRow) {
                        SettingsRowDetail(text: BrowserExtensionDescriptions.settingsRowShort)
                    }
                } else {
                    Text(BrowserExtensionDescriptions.settingsRow)
                        .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: usesSettingsListStyle))
                        .foregroundColor(SettingsRowMetrics.detailColor(usesSettingsListStyle: usesSettingsListStyle))
                        .fixedSize(horizontal: false, vertical: true)
                }

                if rowState.foundNoBrowserToSetUp {
                    Text(BrowserExtensionDescriptions.noBrowserFound)
                        .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: usesSettingsListStyle))
                        .foregroundColor(DS.Colors.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }

                BrowserExtensionBrowserList(rowState: $rowState, browserExtensionSetup: browserExtensionSetup)

                if let removedNote = rowState.removedNote {
                    Text(removedNote)
                        .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: usesSettingsListStyle))
                        .foregroundColor(DS.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if rowState.isSetUp {
                    managementButtons
                }
            }
            .padding(.leading, usesSettingsListStyle ? 0 : 24)
        }
        .padding(.vertical, SettingsRowMetrics.verticalPadding(usesSettingsListStyle: usesSettingsListStyle))
        .onAppear {
            // A snapshot test may render the row: it must not touch ~/Library.
            guard !CompanionManager.isRunningUnitTests else { return }
            rowState.refresh(using: browserExtensionSetup)
        }
    }

    // No primary action here: each browser's Install is the way in, and
    // these two only manage what's already set up.
    private var managementButtons: some View {
        HStack(spacing: 8) {
            Button("Show folder") { setUpAndShowFolder() }
                .dsSecondaryButtonStyle(size: .small)
            Button("Remove") { removeSetUp() }
                .dsGhostButtonStyle(size: .small)
        }
    }

    // MARK: Actions

    /// Writes the files and manifests again, then shows the extension folder
    /// in Finder. Writing again also restores a folder the user deleted and
    /// sets up a browser that has run since.
    private func setUpAndShowFolder() {
        if rowState.setUp(using: browserExtensionSetup) {
            NSWorkspace.shared.activateFileViewerSelecting([browserExtensionSetup.extensionFolder])
        }
    }

    private func removeSetUp() {
        rowState.remove(using: browserExtensionSetup, closingConnections: { browserExtensionBridge.closeAllConnections() })
    }
}
