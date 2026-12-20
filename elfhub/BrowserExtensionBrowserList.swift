//
//  BrowserExtensionBrowserList.swift
//  elfhub
//
//  The Chromium browsers installed on this Mac, each with whether elfhub's
//  extension is connected from it and an Install button. Shown in
//  onboarding's Browser step and in Settings › Tools and capabilities ›
//  "Browser extension".
//
//  Install writes the files (BrowserExtensionSetup, with that browser's host
//  manifest even if it has never run), copies the extension folder's path to
//  the clipboard and opens the browser on its own extensions page; the two
//  steps left to the user (Developer mode, then Load unpacked and paste the
//  path into Go to Folder) show, with "Copy path again", until that browser
//  connects. Chrome lets no app add an extension by itself, so this is as
//  direct as it gets by hand. Browsers that use Chromium's own extensions
//  page also get "Set up for me": the same preparation, then the built-in
//  Chrome kit's load-extension command (BuiltInKits) does those steps with
//  elfhub's own screen steps, with its progress line and Stop; when
//  anything is off it stops and the manual steps show with the reason. Manage, on a connected browser, opens
//  its extensions page again (to reload or remove the extension).
//
//  The installed browsers are looked up when the list appears and whenever
//  elfhub comes back to the front (a browser may have been installed since);
//  never in the unit-test host, which also never starts the bridge or writes
//  files from here.
//

import AppKit
import SwiftUI

struct BrowserExtensionBrowserList: View {
    @ObservedObject private var browserExtensionBridge = BrowserExtensionBridge.shared

    @Binding var rowState: BrowserExtensionSettingsRowState
    let browserExtensionSetup: BrowserExtensionSetup
    /// What's new's narrow list (BrowserExtensionReloadRow): only browsers
    /// the extension is connected from, each with Reload; no Install, Set up
    /// for me or Manage, and no notes about setting it up.
    var showsOnlyConnectedBrowsersWithReload = false

    @State private var installedBrowsers: [ChromiumBrowserList.KnownBrowser] = []
    @State private var applicationURLsByBundleIdentifier: [String: URL] = [:]
    @State private var hasLookedForBrowsers = false
    /// Set when the browser couldn't be opened on its extensions page.
    @State private var couldNotOpenPageText: String?

    // "Set up for me": the run in progress (its Stop), its browser and
    // latest progress line, and why the last one fell back to the manual steps.
    @State private var automaticSetupStopSignal: KitRunStopSignal?
    @State private var automaticSetupBrowser: ChromiumBrowserList.KnownBrowser?
    @State private var automaticSetupProgressText: String?
    @State private var automaticSetupFallbackText: String?
    @State private var hasAccessibilityPermission = true
    // Reload: running, and how the last one went.
    @State private var isReloadingExtension = false
    @State private var reloadStatusText: String?

    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    private var browserStatuses: [BrowserExtensionBrowserStatus] {
        BrowserExtensionBrowserStatus.statuses(
            installedBrowsers: installedBrowsers,
            connectedBrowserBundleIdentifiers: browserExtensionBridge.connections.map(\.browserBundleIdentifier)
        )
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
            embeddedExtensionVersion: BrowserExtensionSetup.embeddedExtensionVersion ?? ""
        )
    }

    /// The browser Install was pressed for, while it isn't connected yet.
    private var browserStillLoading: ChromiumBrowserList.KnownBrowser? {
        guard let browserWaitingToLoad = rowState.browserWaitingToLoad else { return nil }
        let isConnected = browserStatuses.contains { browserStatus in
            browserStatus.knownBrowser == browserWaitingToLoad && browserStatus.isConnected
        }
        return isConnected ? nil : browserWaitingToLoad
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if connectedExtensionNeedsReload {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    noticeText(BrowserExtensionSetup.reloadNotice)
                    Spacer(minLength: 8)
                    reloadExtensionButton
                }
            }
            if let reloadStatusText {
                detailText(reloadStatusText)
            }
            if let setupFailureText = rowState.setupFailureText {
                noticeText(setupFailureText)
            }
            if let couldNotOpenPageText {
                noticeText(couldNotOpenPageText)
            }
            if !showsOnlyConnectedBrowsersWithReload && !hasAccessibilityPermission
                && installedBrowsers.contains(where: \.supportsAutomaticSetup) {
                detailText(String(
                    localized: "Set up for me needs Accessibility (Settings › Privacy and permissions); Install works without it.",
                    comment: "Browser extension list: note when Accessibility is off."
                ))
            }

            if showsOnlyConnectedBrowsersWithReload {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(browserStatuses.filter(\.isConnected)) { browserStatus in
                        browserRow(browserStatus)
                    }
                }
            } else if hasLookedForBrowsers && installedBrowsers.isEmpty {
                detailText(String(
                    localized: "We didn't find Chrome, Edge, Brave, Arc, Vivaldi or Opera on this Mac. Safari and other browsers are read from the screen, without an extension.",
                    comment: "Browser extension list: empty state when no supported browser is installed."
                ))
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(browserStatuses) { browserStatus in
                        browserRow(browserStatus)
                    }
                }
            }

            // When the bridge couldn't start, loading the extension wouldn't
            // help, so the list says why instead of the steps.
            if let bridgeProblemText {
                noticeText(bridgeProblemText)
            } else if showsOnlyConnectedBrowsersWithReload {
                EmptyView()
            } else if let automaticSetupBrowser, let automaticSetupProgressText {
                automaticSetupProgress(browser: automaticSetupBrowser, progressText: automaticSetupProgressText)
            } else if let browserStillLoading {
                if let automaticSetupFallbackText {
                    noticeText(String(localized: "\(automaticSetupFallbackText) Finish by hand:", comment: "Browser extension list: reason Set up for me stopped, then manual steps."))
                }
                loadingSteps(for: browserStillLoading)
            }
        }
        .onAppear {
            // A snapshot test may render the list: it must not touch the real
            // socket, ~/Library or Launch Services.
            guard !CompanionManager.isRunningUnitTests else { return }
            startBridgeIfNotListening()
            lookForInstalledBrowsers()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard !CompanionManager.isRunningUnitTests else { return }
            lookForInstalledBrowsers()
        }
        .onDisappear {
            // Leaving the page (onboarding's next step, another Settings
            // section) stops a run rather than leaving it unseen.
            automaticSetupStopSignal?.stop()
        }
    }

    // MARK: Rows

    private func browserRow(_ browserStatus: BrowserExtensionBrowserStatus) -> some View {
        HStack(spacing: 8) {
            browserIcon(for: browserStatus.knownBrowser)
            Text(browserStatus.knownBrowser.applicationName)
                .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: usesSettingsListStyle))
                .foregroundColor(DS.Colors.textPrimary)
            Spacer(minLength: 12)
            if browserStatus.isConnected {
                // Green only for "connected": color is kept for meaning.
                DSStatusBadge(text: "Connected", tone: .success)
                reloadExtensionButton
                if !showsOnlyConnectedBrowsersWithReload {
                    Button("Manage") { openExtensionsPage(in: browserStatus.knownBrowser) }
                        .dsGhostButtonStyle(size: .small)
                        .help("Open \(browserStatus.knownBrowser.extensionsPageAddress) to reload or remove the extension")
                        .pointerCursor()
                }
            } else if browserStatus.knownBrowser.supportsAutomaticSetup {
                Button("Install by hand") { install(in: browserStatus.knownBrowser) }
                    .dsGhostButtonStyle(size: .small)
                    .disabled(automaticSetupStopSignal != nil)
                    .help("Opens \(browserStatus.knownBrowser.applicationName) on its extensions page and copies the extension folder's path")
                Button("Set up for me") { startAutomaticSetup(in: browserStatus.knownBrowser) }
                    .dsSecondaryButtonStyle(size: .small)
                    .disabled(automaticSetupStopSignal != nil || !hasAccessibilityPermission)
                    .help(BrowserExtensionDescriptions.automaticSetupHelp(browserName: browserStatus.knownBrowser.applicationName))
            } else {
                Button("Install") { install(in: browserStatus.knownBrowser) }
                    .dsSecondaryButtonStyle(size: .small)
                    .disabled(automaticSetupStopSignal != nil)
                    .help("Opens \(browserStatus.knownBrowser.applicationName) on its extensions page and copies the extension folder's path")
            }
        }
    }

    private func automaticSetupProgress(browser knownBrowser: ChromiumBrowserList.KnownBrowser, progressText: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Setting up in \(knownBrowser.applicationName): \(progressText)")
                .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: usesSettingsListStyle))
                .foregroundColor(DS.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Stop") { automaticSetupStopSignal?.stop() }
                .dsGhostButtonStyle(size: .small)
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private func browserIcon(for knownBrowser: ChromiumBrowserList.KnownBrowser) -> some View {
        if let applicationURL = applicationURLsByBundleIdentifier[knownBrowser.bundleIdentifier] {
            Image(nsImage: NSWorkspace.shared.icon(forFile: applicationURL.path))
                .resizable()
                .frame(width: 18, height: 18)
        } else {
            Image(systemName: "globe")
                .frame(width: 18, height: 18)
                .foregroundColor(DS.Colors.textTertiary)
        }
    }

    private func loadingSteps(for knownBrowser: ChromiumBrowserList.KnownBrowser) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(BrowserExtensionSetup.loadingStepTexts(for: knownBrowser).enumerated()), id: \.offset) { stepIndex, stepText in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(stepIndex + 1).")
                        .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: usesSettingsListStyle))
                        .foregroundColor(DS.Colors.textTertiary)
                    Text(stepText)
                        .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: usesSettingsListStyle))
                        .foregroundColor(DS.Colors.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // The clipboard may have been used for something else since Install.
            Button("Copy path again") { copyExtensionFolderPath() }
                .dsGhostButtonStyle(size: .small)
                .help(browserExtensionSetup.extensionFolder.path)
        }
        .padding(.top, 2)
    }

    private func detailText(_ text: String) -> some View {
        Text(text)
            .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: usesSettingsListStyle))
            .foregroundColor(SettingsRowMetrics.detailColor(usesSettingsListStyle: usesSettingsListStyle))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func noticeText(_ text: String) -> some View {
        Text(text)
            .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: usesSettingsListStyle))
            .foregroundColor(DS.Colors.warning)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Actions

    private func lookForInstalledBrowsers() {
        var foundApplicationURLs: [String: URL] = [:]
        for knownBrowser in ChromiumBrowserList.knownBrowsers {
            if let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: knownBrowser.bundleIdentifier) {
                foundApplicationURLs[knownBrowser.bundleIdentifier] = applicationURL
            }
        }
        applicationURLsByBundleIdentifier = foundApplicationURLs
        installedBrowsers = BrowserExtensionSetup.installedBrowsers { bundleIdentifier in
            foundApplicationURLs[bundleIdentifier] != nil
        }
        hasLookedForBrowsers = true
        hasAccessibilityPermission = AXIsProcessTrusted()
    }

    /// Writes the files (this browser's host manifest included), copies the
    /// folder's path for Load unpacked's Go to Folder, then brings the
    /// browser up on its extensions page. The clipboard is written only on
    /// this press, and the steps say it was.
    private func install(in knownBrowser: ChromiumBrowserList.KnownBrowser) {
        guard rowState.setUp(using: browserExtensionSetup, chosenBrowser: knownBrowser) else { return }
        automaticSetupFallbackText = nil
        copyExtensionFolderPath()
        openExtensionsPage(in: knownBrowser)
    }

    /// Prepares as Install does (files, this browser's manifest, the path
    /// copied so the manual steps are ready), then runs the Chrome kit's
    /// load-extension command: the user's press is what starts it, so it
    /// needs no model and no action mode. Brings elfhub back when the
    /// extension connects, so "Connected" is seen; otherwise the manual
    /// steps show with the reason.
    private func startAutomaticSetup(in knownBrowser: ChromiumBrowserList.KnownBrowser) {
        guard automaticSetupStopSignal == nil else { return }
        guard rowState.setUp(using: browserExtensionSetup, chosenBrowser: knownBrowser) else { return }
        copyExtensionFolderPath()
        couldNotOpenPageText = nil
        automaticSetupFallbackText = nil

        let companionManager = CompanionManager.shared
        // Normally written at launch; written again here in case that failed.
        try? companionManager.kitLibrary.installBuiltInKits(BuiltInKits.all)
        let stopSignal = KitRunStopSignal()
        automaticSetupStopSignal = stopSignal
        automaticSetupBrowser = knownBrowser
        automaticSetupProgressText = String(localized: "Starting…", comment: "Browser extension list: progress when Set up for me begins.")
        let commandInputs = [
            "folder": browserExtensionSetup.extensionFolder.path,
            "browser": knownBrowser.bundleIdentifier,
        ]
        Task { @MainActor in
            let result = await companionManager.kitCommandRunner.run(
                BuiltInKits.chromeLoadExtensionReference,
                inputs: commandInputs,
                startedBy: .userPress(buttonTitle: "Set up for me"),
                stopSignal: stopSignal
            ) { progressText in
                automaticSetupProgressText = progressText
            }
            automaticSetupStopSignal = nil
            automaticSetupBrowser = nil
            automaticSetupProgressText = nil
            switch result.outcome {
            case .done:
                NSApp.activate(ignoringOtherApps: true)
            case .stopped:
                automaticSetupFallbackText = String(localized: "Stopped.", comment: "Browser extension list: Set up for me was stopped by the user.")
            case .failed:
                automaticSetupFallbackText = Self.sentenceStartingWithCapital(result.summary)
            }
        }
    }

    /// Reloads elfhub's extension where it's connected, after writing its
    /// files again (BrowserExtensionReloader).
    private var reloadExtensionButton: some View {
        Button(isReloadingExtension
               ? String(localized: "Reloading…", comment: "Browser extension list: Reload button while reloading.")
               : String(localized: "Reload", comment: "Browser extension list: button that reloads the extension.")) { reloadExtension() }
            .dsGhostButtonStyle(size: .small)
            .disabled(isReloadingExtension || automaticSetupStopSignal != nil)
            .help("Reload elfhub's extension in your browser, so the version elfhub ships takes effect")
            .pointerCursor()
    }

    private func reloadExtension() {
        guard !isReloadingExtension else { return }
        isReloadingExtension = true
        reloadStatusText = nil
        let companionManager = CompanionManager.shared
        try? companionManager.kitLibrary.installBuiltInKits(BuiltInKits.all)
        let reloader = BrowserExtensionReloader(
            bridge: browserExtensionBridge,
            writeExtensionFiles: { [browserExtensionSetup] in try browserExtensionSetup.writeExtensionFiles() },
            runKitCommand: { commandReference, commandInputs in
                await companionManager.kitCommandRunner.run(
                    commandReference,
                    inputs: commandInputs,
                    startedBy: .userPress(buttonTitle: "Reload")
                )
            },
            embeddedExtensionVersion: BrowserExtensionSetup.embeddedExtensionVersion ?? ""
        )
        Task { @MainActor in
            reloadStatusText = await reloader.reloadEverywhere()
            isReloadingExtension = false
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// A command's reason ("the element with id devMode didn't appear…")
    /// as a sentence for the list.
    static func sentenceStartingWithCapital(_ text: String) -> String {
        guard let firstCharacter = text.first else { return text }
        return firstCharacter.uppercased() + text.dropFirst()
    }

    private func copyExtensionFolderPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(browserExtensionSetup.extensionFolder.path, forType: .string)
    }

    private func openExtensionsPage(in knownBrowser: ChromiumBrowserList.KnownBrowser) {
        couldNotOpenPageText = nil
        let couldNotOpenText = String(
            localized: "Couldn't open \(knownBrowser.applicationName). Open it and go to \(knownBrowser.extensionsPageAddress).",
            comment: "Browser extension list: the browser's extensions page couldn't be opened."
        )
        guard let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: knownBrowser.bundleIdentifier),
              let extensionsPageURL = URL(string: knownBrowser.extensionsPageAddress) else {
            couldNotOpenPageText = couldNotOpenText
            return
        }
        let openConfiguration = NSWorkspace.OpenConfiguration()
        openConfiguration.activates = true
        Task { @MainActor in
            do {
                _ = try await NSWorkspace.shared.open([extensionsPageURL], withApplicationAt: applicationURL, configuration: openConfiguration)
            } catch {
                couldNotOpenPageText = couldNotOpenText
            }
        }
    }

    /// The bridge starts at launch; when another elfhub had the socket then,
    /// it may have quit since, so showing the list tries once more (the
    /// failure is kept on the bridge and shown above).
    private func startBridgeIfNotListening() {
        guard !browserExtensionBridge.isListening else { return }
        try? browserExtensionBridge.start()
    }
}
