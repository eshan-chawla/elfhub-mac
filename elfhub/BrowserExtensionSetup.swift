//
//  BrowserExtensionSetup.swift
//  elfhub
//
//  Onboarding's Browser step and Settings › Tools and capabilities › "Browser
//  extension" › Install. Writes what a Chromium browser needs to let elfhub's
//  extension reach elfhub, all under the user's ~/Library/Application Support:
//    - the extension's files (elfhub/BrowserExtension), which the user loads
//      unpacked; written over on every set up when they differ, so a reload
//      picks up a new version;
//    - the native messaging host, a two-line script (elfhub/BrowserBridge)
//      that execs /usr/bin/nc on the bridge's socket (BrowserExtensionBridge);
//    - one host manifest per installed browser, naming that script and
//      allowing only elfhub's extension ID to start it.
//  Nothing here makes a network request or launches a browser (opening the
//  browser's extensions page is BrowserExtensionBrowserList's, on Install).
//  Chrome lets no app add an extension by itself, so the user still turns on
//  Developer mode and loads the folder. The home folder and socket path are
//  injected so tests use a throwaway folder.
//

import Foundation

struct BrowserExtensionSetup {
    /// The native messaging host name the extension's connectNative asks for.
    static let nativeHostName = "com.elfhub.browser_bridge"

    /// What the Settings row shows when a connected extension is another
    /// version than the one elfhub writes (an unpacked extension updates only
    /// when it's reloaded).
    static let reloadNotice = String(
        localized: "Reload the extension in your browser to update it.",
        comment: "Settings › Tools: browser extension row when the extension needs a reload."
    )

    /// The two steps shown after Install, until that browser connects.
    /// Install has opened the browser's extensions page and copied the
    /// extension folder's path, so the folder picker's Go to Folder (⌘⇧G)
    /// takes it with a paste — no hunting through the hidden Library folder.
    static func loadingStepTexts(for knownBrowser: ChromiumBrowserList.KnownBrowser) -> [String] {
        [
            String(
                localized: "In \(knownBrowser.applicationName), turn on Developer mode at the top right of \(knownBrowser.extensionsPageAddress).",
                comment: "Browser extension install: first loading step. Browser name, extensions page address."
            ),
            String(
                localized: "Click Load unpacked, press ⌘⇧G, paste with ⌘V (the folder's path is copied), press Return, then Select.",
                comment: "Browser extension install: second loading step."
            ),
        ]
    }

    /// The known browsers that are installed on this Mac, in the list's
    /// order. `isApplicationInstalled` answers for a bundle identifier
    /// (Launch Services in the app, a fake in tests).
    static func installedBrowsers(isApplicationInstalled: (String) -> Bool) -> [ChromiumBrowserList.KnownBrowser] {
        ChromiumBrowserList.knownBrowsers.filter { knownBrowser in
            isApplicationInstalled(knownBrowser.bundleIdentifier)
        }
    }

    let homeFolderURL: URL
    let socketPath: String

    init(
        homeFolderURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        socketPath: String = BrowserExtensionBridge.productionSocketPath
    ) {
        self.homeFolderURL = homeFolderURL
        self.socketPath = socketPath
    }

    // MARK: Where things go

    private var applicationSupportFolderURL: URL {
        homeFolderURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
    }

    private var elfhubApplicationSupportFolderURL: URL {
        applicationSupportFolderURL.appendingPathComponent("elfhub", isDirectory: true)
    }

    /// The folder the user picks in "Load unpacked".
    var extensionFolder: URL {
        elfhubApplicationSupportFolderURL.appendingPathComponent("BrowserExtension", isDirectory: true)
    }

    var nativeHostScriptPath: String {
        elfhubApplicationSupportFolderURL
            .appendingPathComponent("BrowserBridge", isDirectory: true)
            .appendingPathComponent("elfhub-browser-bridge")
            .path
    }

    /// The browser's profile folder: it exists once the browser has run.
    private func applicationSupportProfileFolderURL(for knownBrowser: ChromiumBrowserList.KnownBrowser) -> URL {
        applicationSupportFolderURL.appendingPathComponent(knownBrowser.applicationSupportProfileFolder, isDirectory: true)
    }

    func nativeMessagingHostsFolder(for knownBrowser: ChromiumBrowserList.KnownBrowser) -> URL {
        applicationSupportProfileFolderURL(for: knownBrowser).appendingPathComponent("NativeMessagingHosts", isDirectory: true)
    }

    func nativeHostManifestURL(for knownBrowser: ChromiumBrowserList.KnownBrowser) -> URL {
        nativeMessagingHostsFolder(for: knownBrowser).appendingPathComponent("\(Self.nativeHostName).json")
    }

    // MARK: Writing

    /// Writes the file unless it already holds exactly these bytes, so
    /// opening Settings (which refreshes an existing set up) rewrites nothing
    /// that is already current.
    private func writeFileIfChanged(_ fileData: Data, to fileURL: URL) throws {
        if let existingFileData = try? Data(contentsOf: fileURL), existingFileData == fileData {
            return
        }
        try fileData.write(to: fileURL, options: .atomic)
    }

    /// Writes every embedded extension file, replacing older copies.
    func writeExtensionFiles() throws {
        try FileManager.default.createDirectory(at: extensionFolder, withIntermediateDirectories: true)
        for (fileName, fileContents) in BrowserExtensionFiles.files {
            try writeFileIfChanged(Data(fileContents.utf8), to: extensionFolder.appendingPathComponent(fileName))
        }
    }

    /// The host script. The socket path has a space in it ("Application
    /// Support"), so it's double-quoted, with the characters the shell would
    /// still expand inside double quotes escaped.
    static func nativeHostScriptText(socketPath: String) -> String {
        var quotedSocketPath = ""
        for character in socketPath {
            if character == "\\" || character == "\"" || character == "$" || character == "`" {
                quotedSocketPath.append("\\")
            }
            quotedSocketPath.append(character)
        }
        return "#!/bin/sh\nexec /usr/bin/nc -U \"\(quotedSocketPath)\"\n"
    }

    func writeNativeHostScript() throws {
        let nativeHostScriptURL = URL(fileURLWithPath: nativeHostScriptPath)
        try FileManager.default.createDirectory(
            at: nativeHostScriptURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeFileIfChanged(Data(Self.nativeHostScriptText(socketPath: socketPath).utf8), to: nativeHostScriptURL)
        // The browser runs it directly, so it must be executable (set even
        // when the text was already right).
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nativeHostScriptPath)
    }

    private var nativeHostManifestData: Data {
        get throws {
            let nativeHostManifest: [String: Any] = [
                "name": Self.nativeHostName,
                "description": "elfhub",
                "path": nativeHostScriptPath,
                "type": "stdio",
                // Only elfhub's extension (its ID is pinned by the manifest's key)
                // may start the host.
                "allowed_origins": ["chrome-extension://\(BrowserExtensionFiles.extensionIdentifier)/"],
            ]
            return try JSONSerialization.data(
                withJSONObject: nativeHostManifest,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
        }
    }

    /// Writes the host manifest for every installed browser (its profile
    /// folder exists; only the NativeMessagingHosts leaf is created) and
    /// returns those browsers, in the list's order. `chosenBrowser` (the one
    /// the user pressed Install for) gets its manifest even when it has never
    /// run and so has no profile folder yet: Install is about to open it, and
    /// the extension it loads must find the host.
    @discardableResult
    func writeNativeHostManifests(chosenBrowser: ChromiumBrowserList.KnownBrowser? = nil) throws -> [ChromiumBrowserList.KnownBrowser] {
        let manifestData = try nativeHostManifestData
        var browsersSetUp: [ChromiumBrowserList.KnownBrowser] = []
        for knownBrowser in ChromiumBrowserList.knownBrowsers {
            var isDirectory: ObjCBool = false
            let profileFolderExists = FileManager.default.fileExists(
                atPath: applicationSupportProfileFolderURL(for: knownBrowser).path,
                isDirectory: &isDirectory
            )
            let isChosenBrowser = knownBrowser == chosenBrowser
            guard (profileFolderExists && isDirectory.boolValue) || isChosenBrowser else { continue }
            // For a browser that has run this makes only the leaf (and leaves
            // one that's already there as it is); for the chosen browser that
            // hasn't, its profile folder too.
            try FileManager.default.createDirectory(at: nativeMessagingHostsFolder(for: knownBrowser), withIntermediateDirectories: true)
            try writeFileIfChanged(manifestData, to: nativeHostManifestURL(for: knownBrowser))
            browsersSetUp.append(knownBrowser)
        }
        return browsersSetUp
    }

    /// Writes the extension's files, the host script and the manifests
    /// (`chosenBrowser`'s even before it has run). Returns the browsers the
    /// host was set up for.
    @discardableResult
    func setUp(chosenBrowser: ChromiumBrowserList.KnownBrowser? = nil) throws -> [ChromiumBrowserList.KnownBrowser] {
        try writeExtensionFiles()
        try writeNativeHostScript()
        return try writeNativeHostManifests(chosenBrowser: chosenBrowser)
    }

    /// When already set up, writes everything again: a newer elfhub's
    /// extension files replace the old ones (the user then reloads), and a
    /// browser installed since gets its manifest. Returns whether it did.
    @discardableResult
    func refreshIfAlreadySetUp() throws -> Bool {
        guard isSetUp else { return false }
        try setUp()
        return true
    }

    // MARK: State and removal

    /// The script is there and at least one browser's manifest points at it.
    var isSetUp: Bool {
        guard FileManager.default.fileExists(atPath: nativeHostScriptPath) else { return false }
        return ChromiumBrowserList.knownBrowsers.contains { knownBrowser in
            guard let manifestData = try? Data(contentsOf: nativeHostManifestURL(for: knownBrowser)),
                  let manifest = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any] else { return false }
            return manifest["path"] as? String == nativeHostScriptPath
        }
    }

    /// Deletes exactly what set up wrote: each browser's host manifest, the
    /// script and the extension folder. The folders around them stay. One
    /// that can't be removed doesn't stop the rest; the first error is
    /// thrown once everything else has been tried.
    func remove() throws {
        var pathsToRemove = ChromiumBrowserList.knownBrowsers.map { nativeHostManifestURL(for: $0).path }
        pathsToRemove.append(nativeHostScriptPath)
        pathsToRemove.append(extensionFolder.path)
        var firstRemovalError: Error?
        for pathToRemove in pathsToRemove where FileManager.default.fileExists(atPath: pathToRemove) {
            do {
                try FileManager.default.removeItem(atPath: pathToRemove)
            } catch {
                if firstRemovalError == nil {
                    firstRemovalError = error
                }
            }
        }
        if let firstRemovalError {
            throw firstRemovalError
        }
    }

    // MARK: Versions

    /// The "version" in the embedded manifest.json.
    static var embeddedExtensionVersion: String? {
        guard let manifestText = BrowserExtensionFiles.files["manifest.json"],
              let manifest = try? JSONSerialization.jsonObject(with: Data(manifestText.utf8)) as? [String: Any] else { return nil }
        return manifest["version"] as? String
    }

    /// True when a connected extension said (in its hello) it is another
    /// version than the embedded one. A connection whose hello hasn't
    /// arrived yet has no version and isn't judged.
    static func connectedExtensionNeedsReload(connectedExtensionVersions: [String?], embeddedExtensionVersion: String?) -> Bool {
        guard let embeddedExtensionVersion else { return false }
        return connectedExtensionVersions.contains { connectedExtensionVersion in
            guard let connectedExtensionVersion else { return false }
            return connectedExtensionVersion != embeddedExtensionVersion
        }
    }
}

/// One installed browser in the Install list, and whether elfhub's extension
/// is connected from it right now.
nonisolated struct BrowserExtensionBrowserStatus: Equatable, Identifiable {
    let knownBrowser: ChromiumBrowserList.KnownBrowser
    let isConnected: Bool

    var id: String { knownBrowser.bundleIdentifier }

    /// One status per installed browser, in the list's order; a browser is
    /// connected when a bridge connection came from it (matched by bundle
    /// identifier, not the name the browser reports).
    static func statuses(
        installedBrowsers: [ChromiumBrowserList.KnownBrowser],
        connectedBrowserBundleIdentifiers: [String]
    ) -> [BrowserExtensionBrowserStatus] {
        installedBrowsers.map { installedBrowser in
            BrowserExtensionBrowserStatus(
                knownBrowser: installedBrowser,
                isConnected: connectedBrowserBundleIdentifiers.contains(installedBrowser.bundleIdentifier)
            )
        }
    }
}

/// What the Settings row says about the extension.
nonisolated enum BrowserExtensionSetupStatus: Equatable {
    case connected(browserNames: [String])
    case setUpButNotConnected
    case notSetUp

    init(connectedBrowserNames: [String], isSetUp: Bool) {
        if !connectedBrowserNames.isEmpty {
            self = .connected(browserNames: connectedBrowserNames)
        } else if isSetUp {
            self = .setUpButNotConnected
        } else {
            self = .notSetUp
        }
    }

    var statusText: String {
        switch self {
        case let .connected(browserNames):
            return String(
                localized: "Connected in \(Self.joinedBrowserNames(browserNames))",
                comment: "Browser extension status. The argument lists browser names."
            )
        case .setUpButNotConnected:
            return String(localized: "Set up — load it in your browser", comment: "Browser extension status when set up but not connected.")
        case .notSetUp:
            return String(localized: "Not set up", comment: "Browser extension status when not set up.")
        }
    }

    /// What the row says, in place of the loading steps, when the bridge
    /// isn't listening because it couldn't start (nil while it listens or
    /// before it was ever started).
    static func bridgeProblemText(isBridgeListening: Bool, lastBridgeStartError: BrowserExtensionBridgeError?) -> String? {
        guard !isBridgeListening, let lastBridgeStartError else { return nil }
        switch lastBridgeStartError {
        case .socketInUseByAnotherApp:
            // The published app beside an Xcode build: the first one keeps it.
            return String(
                localized: "Another elfhub is using the browser extension.",
                comment: "Browser extension row when another elfhub copy holds the bridge."
            )
        default:
            return String(
                localized: "We couldn't open the connection the extension uses.",
                comment: "Browser extension row when the bridge could not start."
            )
        }
    }

    /// "A", "A and B", "A, B and C".
    private static func joinedBrowserNames(_ browserNames: [String]) -> String {
        guard let lastBrowserName = browserNames.last else { return "" }
        guard browserNames.count > 1 else { return lastBrowserName }
        let leadingBrowserNames = browserNames.dropLast().joined(separator: ", ")
        return String(
            localized: "\(leadingBrowserNames) and \(lastBrowserName)",
            comment: "Joins browser names: the earlier names, comma-separated, and the last one."
        )
    }
}

/// The words the Settings row and onboarding's Browser step use to say what
/// the extension does, kept in one place so the two can't drift apart.
nonisolated enum BrowserExtensionDescriptions {
    static let settingsRow = String(
        localized: "Lets your Elf read the page in your browser straight from the page itself — faster and more complete than reading the screen. Clicks still ask as usual. Kits you add can also run their page commands on their own sites, in tabs the extension opens and closes.",
        comment: "Settings › Tools: browser extension row explanation (behind the info button)."
    )

    /// The one-line version of `settingsRow`; the full text sits behind the ⓘ in Settings.
    static let settingsRowShort = String(
        localized: "Lets your Elf read pages straight from the page. Clicks still ask.",
        comment: "Settings › Tools: browser extension row detail."
    )

    static let onboardingStep = String(
        localized: "Add elfhub's extension to your browsers so your Elf reads web pages straight from the page — faster and more complete than reading the screen. Clicks still ask you first. Kits you add can also run their page commands on their own sites.",
        comment: "Onboarding › Browser step: what the extension does."
    )

    static let automaticSetupNote = String(
        localized: "Set up for me lets elfhub load it for you in a few seconds (Chrome, Brave, Vivaldi): it turns on Developer mode and the extension's “Allow User Scripts” switch, which kits' page commands need. Or install it by hand: elfhub opens the browser on its extensions page and copies the folder's path for you to paste. You can do this later in Settings › Tools and capabilities.",
        comment: "Onboarding › Browser step: note on automatic and manual setup."
    )

    static let noBrowserFound = String(
        localized: "We didn't find a browser we can add the extension to on this Mac. Open your browser once, then press Show folder again.",
        comment: "Browser extension setup when no Chromium browser was found."
    )

    static func automaticSetupHelp(browserName: String) -> String {
        String(
            localized: "elfhub opens \(browserName), turns on Developer mode, loads the extension and turns on its “Allow User Scripts” switch. Takes a few seconds; don't type meanwhile.",
            comment: "Help on the Set up for me button. The argument is a browser name."
        )
    }
}

/// The Install list's state (onboarding's Browser step and the Settings
/// row) and what its buttons do, apart from the views so it can be tested
/// with a throwaway home folder.
struct BrowserExtensionSettingsRowState {
    var isSetUp = false
    /// Set by Show folder when no Chromium browser has a profile folder yet.
    var foundNoBrowserToSetUp = false
    var setupFailureText: String?
    /// The browser Install was last pressed for: its loading steps show
    /// until it connects.
    var browserWaitingToLoad: ChromiumBrowserList.KnownBrowser?
    /// Set by Remove: elfhub can delete its own files and close the
    /// connections, but only the user can remove the extension from the browser.
    var removedNote: String?

    /// Install (with the browser) or Show folder (without): writes
    /// everything; returns whether it worked, so the view opens the browser
    /// and shows the folder only then.
    mutating func setUp(using browserExtensionSetup: BrowserExtensionSetup, chosenBrowser: ChromiumBrowserList.KnownBrowser? = nil) -> Bool {
        var didSetUp = false
        removedNote = nil
        do {
            let browsersSetUp = try browserExtensionSetup.setUp(chosenBrowser: chosenBrowser)
            foundNoBrowserToSetUp = browsersSetUp.isEmpty
            setupFailureText = nil
            didSetUp = true
            if let chosenBrowser {
                browserWaitingToLoad = chosenBrowser
            }
        } catch {
            setupFailureText = String(
                localized: "Couldn't set up the extension: \(error.localizedDescription)",
                comment: "Browser extension row when setup failed. The argument is the error."
            )
        }
        isSetUp = browserExtensionSetup.isSetUp
        return didSetUp
    }

    mutating func remove(using browserExtensionSetup: BrowserExtensionSetup, closingConnections closeConnections: () -> Void) {
        do {
            try browserExtensionSetup.remove()
            setupFailureText = nil
            // The browser still has the extension loaded, so "Connected" would stay until it is closed here.
            // Only after every file is gone: a partial removal leaves manifests, and the extension would reconnect.
            closeConnections()
            removedNote = String(
                localized: "Removed from elfhub. Also remove elfhub on your browser's extensions page: only you can do that.",
                comment: "Browser extension row after Remove."
            )
        } catch {
            setupFailureText = String(
                localized: "Couldn't remove the extension's files: \(error.localizedDescription)",
                comment: "Browser extension row when removal failed. The argument is the error."
            )
        }
        foundNoBrowserToSetUp = false
        browserWaitingToLoad = nil
        isSetUp = browserExtensionSetup.isSetUp
    }

    /// When the row appears: a newer elfhub writes its newer extension files
    /// over the old ones, so "Reload the extension" is true advice; nothing
    /// is written when it was never set up. A refresh that works clears an
    /// earlier failure, which no longer describes the files.
    mutating func refresh(using browserExtensionSetup: BrowserExtensionSetup) {
        do {
            try browserExtensionSetup.refreshIfAlreadySetUp()
            setupFailureText = nil
        } catch {
            setupFailureText = String(
                localized: "Couldn't update the extension's files: \(error.localizedDescription)",
                comment: "Browser extension row when refreshing files failed. The argument is the error."
            )
        }
        isSetUp = browserExtensionSetup.isSetUp
    }
}
