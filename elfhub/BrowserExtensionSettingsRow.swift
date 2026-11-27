//
//  BrowserExtensionSettingsRow.swift
//  elfhub
//
//  Settings › Tools & capabilities › Acting on your screen › "Browser
//  extension": whether elfhub's extension is connected, Set up (which writes
//  the files with BrowserExtensionSetup and shows them in Finder), the two
//  steps to load it in the browser, Show folder and Remove. It never launches
//  a browser or makes a network request; the user loads the extension.
//

import AppKit
import SwiftUI

struct BrowserExtensionSettingsRow: View {
    @ObservedObject private var browserExtensionBridge = BrowserExtensionBridge.shared

    private let browserExtensionSetup = BrowserExtensionSetup()

    @State private var isSetUp = false
    /// Set by Set up when no Chromium browser has a profile folder yet.
    @State private var foundNoBrowserToSetUp = false
    @State private var setupFailureText: String?

    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    private var setupStatus: BrowserExtensionSetupStatus {
        BrowserExtensionSetupStatus(connectedBrowserNames: browserExtensionBridge.connectedBrowserNames, isSetUp: isSetUp)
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
                if foundNoBrowserToSetUp {
                    noticeText("elfhub didn't find Chrome, Edge, Brave or Arc on this Mac. Open your browser once, then press Set up again.")
                }
                if let setupFailureText {
                    noticeText(setupFailureText)
                }

                // The steps stay until the extension connects.
                if setupStatus == .setUpButNotConnected {
                    loadingSteps
                }

                actionButtons
            }
            .padding(.leading, usesSettingsListStyle ? 0 : 24)
        }
        .padding(.vertical, SettingsRowMetrics.verticalPadding(usesSettingsListStyle: usesSettingsListStyle))
        .onAppear { refreshExistingSetUp() }
    }

    private func noticeText(_ text: String) -> some View {
        Text(text)
            .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: usesSettingsListStyle))
            .foregroundColor(DS.Colors.warning)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var loadingSteps: some View {
        VStack(alignment: .leading, spacing: 4) {
            loadingStep(number: 1, text: "Open chrome://extensions (or edge://extensions, brave://extensions) and turn on Developer mode.")
            loadingStep(number: 2, text: "Choose Load unpacked and pick the folder elfhub just showed you.")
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
            if isSetUp {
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
        do {
            let browsersSetUp = try browserExtensionSetup.setUp()
            foundNoBrowserToSetUp = browsersSetUp.isEmpty
            setupFailureText = nil
            NSWorkspace.shared.activateFileViewerSelecting([browserExtensionSetup.extensionFolder])
        } catch {
            setupFailureText = "Couldn't set up the extension: \(error.localizedDescription)"
        }
        isSetUp = browserExtensionSetup.isSetUp
    }

    private func removeSetUp() {
        do {
            try browserExtensionSetup.remove()
            setupFailureText = nil
        } catch {
            setupFailureText = "Couldn't remove the extension's files: \(error.localizedDescription)"
        }
        foundNoBrowserToSetUp = false
        isSetUp = browserExtensionSetup.isSetUp
    }

    /// A newer elfhub writes its newer extension files over the old ones, so
    /// "Reload the extension" is true advice; nothing is written when it was
    /// never set up.
    private func refreshExistingSetUp() {
        do {
            try browserExtensionSetup.refreshIfAlreadySetUp()
        } catch {
            setupFailureText = "Couldn't update the extension's files: \(error.localizedDescription)"
        }
        isSetUp = browserExtensionSetup.isSetUp
    }
}
