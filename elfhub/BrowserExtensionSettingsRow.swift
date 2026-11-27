//
//  BrowserExtensionSettingsRow.swift
//  elfhub
//
//  Settings › Tools & capabilities › Acting on your screen › "Browser
//  extension": whether elfhub's extension is connected, Set up (which writes
//  the files with BrowserExtensionSetup and shows them in Finder), the two
//  steps to load it in the browser (or, when the bridge couldn't start, why),
//  Show folder and Remove. It never launches a browser or makes a network
//  request; the user loads the extension. Its state and button actions are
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

    private var bridgeProblemText: String? {
        BrowserExtensionSetupStatus.bridgeProblemText(
            isBridgeListening: browserExtensionBridge.isListening,
            lastBridgeStartError: browserExtensionBridge.lastStartError
        )
    }

    private var connectedExtensionNeedsReload: Bool {
        BrowserExtensionSetup.connectedExtensionNeedsReload(
            connectedExtensionVersions: browserExtensionBridge.connections.map(\.extensionVersion),
            embeddedExtensionVersion: BrowserExtensionSetup.embeddedExtensionVersion
        )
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
                Text("Lets the Elf read the page in Chrome, Edge, Brave or Arc straight from the page itself — faster and more complete than reading the screen. It only reads; every click still asks as usual.")
                    .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: usesSettingsListStyle))
                    .foregroundColor(SettingsRowMetrics.detailColor(usesSettingsListStyle: usesSettingsListStyle))
                    .fixedSize(horizontal: false, vertical: true)

                if connectedExtensionNeedsReload {
                    noticeText(BrowserExtensionSetup.reloadNotice)
                }
                if rowState.foundNoBrowserToSetUp {
                    noticeText("elfhub didn't find Chrome, Edge, Brave or Arc on this Mac. Open your browser once, then press Set up again.")
                }
                if let setupFailureText = rowState.setupFailureText {
                    noticeText(setupFailureText)
                }

                // The steps stay until the extension connects; when the bridge
                // couldn't start, loading the extension wouldn't help, so the
                // row says why instead.
                if let bridgeProblemText {
                    noticeText(bridgeProblemText)
                } else if setupStatus == .setUpButNotConnected {
                    loadingSteps
                }

                actionButtons
            }
            .padding(.leading, usesSettingsListStyle ? 0 : 24)
        }
        .padding(.vertical, SettingsRowMetrics.verticalPadding(usesSettingsListStyle: usesSettingsListStyle))
        .onAppear {
            // A snapshot test may render the row: it must not touch the real
            // socket or ~/Library.
            guard !CompanionManager.isRunningUnitTests else { return }
            startBridgeIfNotListening()
            rowState.refresh(using: browserExtensionSetup)
        }
    }

    private func noticeText(_ text: String) -> some View {
        Text(text)
            .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: usesSettingsListStyle))
            .foregroundColor(DS.Colors.warning)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var loadingSteps: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(BrowserExtensionSetup.loadingStepTexts.enumerated()), id: \.offset) { stepIndex, stepText in
                loadingStep(number: stepIndex + 1, text: stepText)
            }
        }
    }

    private func loadingStep(number: Int, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(number).")
                .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: usesSettingsListStyle))
                .foregroundColor(DS.Colors.textTertiary)
            Text(text)
                .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: usesSettingsListStyle))
                .foregroundColor(DS.Colors.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // One primary action: Set up while it isn't set up; afterwards only the
    // secondary Show folder and the quiet Remove.
    @ViewBuilder
    private var actionButtons: some View {
        HStack(spacing: 8) {
            if rowState.isSetUp {
                Button("Show folder") { setUpAndShowFolder() }
                    .dsSecondaryButtonStyle(size: .small)
                Button("Remove") { removeSetUp() }
                    .dsGhostButtonStyle(size: .small)
            } else {
                Button("Set up") { setUpAndShowFolder() }
                    .dsPrimaryButtonStyle(size: .small)
            }
        }
    }

    // MARK: Actions

    /// Writes (or writes again) the files and manifests, then shows the
    /// extension folder in Finder for "Load unpacked". Writing again on Show
    /// folder also restores a folder the user deleted and sets up a browser
    /// installed since.
    private func setUpAndShowFolder() {
        if rowState.setUp(using: browserExtensionSetup) {
            NSWorkspace.shared.activateFileViewerSelecting([browserExtensionSetup.extensionFolder])
        }
    }

    private func removeSetUp() {
        rowState.remove(using: browserExtensionSetup)
    }

    /// The bridge starts at launch; when another elfhub had the socket then,
    /// it may have quit since, so opening the row tries once more (the
    /// failure is kept on the bridge and shown above).
    private func startBridgeIfNotListening() {
        guard !browserExtensionBridge.isListening else { return }
        try? browserExtensionBridge.start()
    }
}
