//
//  BrowserExtensionReloader.swift
//  elfhub
//
//  The Reload button in Settings › Tools and capabilities › Browser
//  extension: elfhub writes the extension's files again, then reloads the
//  extension in each browser it's connected from, so a new version takes
//  effect without a trip to the browser's extensions page. An extension
//  from 1.6.0 on is asked to reload itself ("reload" over the bridge); an
//  older one is reloaded with the Chrome kit's reload-extension command
//  (Chrome's own Reload button on its extensions page), in browsers that
//  use Chrome's page. Either way it waits until the extension connects
//  again with the version elfhub ships.
//

import Foundation

@MainActor
struct BrowserExtensionReloader {
    /// The first version that reloads itself when asked.
    static let minimumVersionThatReloadsItself = "1.6.0"
    static let reconnectWaitInSeconds = 15.0

    let bridge: BrowserExtensionBridge
    /// Writes the extension's files to disk again, so a reload loads the version this app embeds.
    let writeExtensionFiles: () throws -> Void
    /// Runs a built-in kit command for the user's press.
    let runKitCommand: (KitCommandReference, [String: String]) async -> KitCommandResult
    let embeddedExtensionVersion: String

    /// How it went, in a sentence for Settings.
    func reloadEverywhere() async -> String {
        do {
            try writeExtensionFiles()
        } catch {
            return String(
                localized: "Couldn't update the extension's files, so it wasn't reloaded: \(error.localizedDescription)",
                comment: "Settings: result of Reload when the extension's files couldn't be written."
            )
        }
        let connectionsByBrowser = Dictionary(grouping: bridge.connections, by: \.browserBundleIdentifier)
        guard !connectionsByBrowser.isEmpty else {
            return String(
                localized: "elfhub's extension isn't connected in any browser, so there's nothing to reload. Use Set up for me or Install by hand.",
                comment: "Settings: result of Reload when no browser has the extension connected."
            )
        }
        var outcomeSentences: [String] = []
        for (browserBundleIdentifier, browserConnections) in connectionsByBrowser.sorted(by: { $0.key < $1.key }) {
            let browserName = browserConnections.first?.browserName ?? browserBundleIdentifier
            outcomeSentences.append(await reload(in: browserBundleIdentifier, browserName: browserName, connections: browserConnections))
        }
        return outcomeSentences.joined(separator: " ")
    }

    private func reload(in browserBundleIdentifier: String, browserName: String, connections: [BrowserExtensionConnectionInfo]) async -> String {
        let selfReloadingConnections = connections.filter {
            KitPageCodeRules.isExtensionVersion($0.extensionVersion, atLeast: Self.minimumVersionThatReloadsItself)
        }
        if !selfReloadingConnections.isEmpty {
            for connection in selfReloadingConnections {
                _ = try? await bridge.request("reload", fields: [:], on: connection.connectionIdentifier, timeoutSeconds: 3)
            }
        } else if ChromiumBrowserList.KnownBrowser.bundleIdentifiersWithAutomaticSetup.contains(browserBundleIdentifier) {
            let commandResult = await runKitCommand(BuiltInKits.chromeReloadExtensionReference, ["browser": browserBundleIdentifier])
            guard commandResult.outcome == .done else {
                return String(
                    localized: "Couldn't reload it in \(browserName): \(commandResult.summary) Reload it on its extensions page.",
                    comment: "Settings: result of Reload when reloading in one browser failed."
                )
            }
        } else {
            return String(
                localized: "Reload it in \(browserName) on its extensions page (this browser's page can't be done for you).",
                comment: "Settings: result of Reload for a browser elfhub can't reload the extension in."
            )
        }
        return await waitForCurrentVersion(in: browserBundleIdentifier)
            ? String(localized: "Reloaded in \(browserName).", comment: "Settings: result of Reload in one browser.")
            : String(
                localized: "Reloaded in \(browserName), but it hasn't connected again with version \(embeddedExtensionVersion) yet.",
                comment: "Settings: result of Reload when the extension hasn't reconnected yet."
            )
    }

    private func waitForCurrentVersion(in browserBundleIdentifier: String) async -> Bool {
        let waitDeadline = Date().addingTimeInterval(Self.reconnectWaitInSeconds)
        while Date() < waitDeadline {
            if bridge.connections.contains(where: { $0.browserBundleIdentifier == browserBundleIdentifier && $0.extensionVersion == embeddedExtensionVersion }) {
                return true
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return false
    }
}
