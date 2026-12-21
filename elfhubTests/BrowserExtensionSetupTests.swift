//
//  BrowserExtensionSetupTests.swift
//  elfhubTests
//
//  Setting up the browser extension from Settings: the extension's files, the
//  native messaging host script and one host manifest per installed Chromium
//  browser, all in a throwaway home folder (never the real ~/Library, a real
//  browser or the real socket). Also what the Settings row says.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct BrowserExtensionSetupTests {

    /// A fresh home folder with Library/Application Support, removed by the caller.
    private static func makeTemporaryHomeFolder() throws -> URL {
        let temporaryHomeFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-extension-setup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: temporaryHomeFolderURL.appendingPathComponent("Library/Application Support", isDirectory: true),
            withIntermediateDirectories: true
        )
        return temporaryHomeFolderURL
    }

    private static func applicationSupportFolder(in temporaryHomeFolderURL: URL) -> URL {
        temporaryHomeFolderURL.appendingPathComponent("Library/Application Support", isDirectory: true)
    }

    /// Makes a browser look installed: its profile folder exists.
    private static func makeBrowserProfileFolder(_ relativeProfileFolderPath: String, in temporaryHomeFolderURL: URL) throws {
        try FileManager.default.createDirectory(
            at: applicationSupportFolder(in: temporaryHomeFolderURL).appendingPathComponent(relativeProfileFolderPath, isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    /// The socket path has a space in it, like the real one.
    private static let testSocketPath = "/private/tmp/elfhub test/Application Support/elfhub/browser-bridge.sock"

    private static func makeSetup(home temporaryHomeFolderURL: URL) -> BrowserExtensionSetup {
        BrowserExtensionSetup(homeFolderURL: temporaryHomeFolderURL, socketPath: testSocketPath)
    }

    private static func manifestDictionary(at manifestURL: URL) throws -> [String: Any] {
        let manifestData = try Data(contentsOf: manifestURL)
        return try #require(try JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
    }

    // MARK: Folders

    @Test func everyFolderIsUnderTheHomeFoldersApplicationSupport() throws {
        let temporaryHomeFolderURL = try Self.makeTemporaryHomeFolder()
        defer { try? FileManager.default.removeItem(at: temporaryHomeFolderURL) }
        let browserExtensionSetup = Self.makeSetup(home: temporaryHomeFolderURL)
        let applicationSupportPath = Self.applicationSupportFolder(in: temporaryHomeFolderURL).path

        #expect(browserExtensionSetup.extensionFolder.path == applicationSupportPath + "/elfhub/BrowserExtension")
        #expect(browserExtensionSetup.nativeHostScriptPath == applicationSupportPath + "/elfhub/BrowserBridge/elfhub-browser-bridge")
    }

    @Test func everyKnownBrowserHasItsNativeMessagingHostsFolder() throws {
        let temporaryHomeFolderURL = try Self.makeTemporaryHomeFolder()
        defer { try? FileManager.default.removeItem(at: temporaryHomeFolderURL) }
        let browserExtensionSetup = Self.makeSetup(home: temporaryHomeFolderURL)
        let applicationSupportPath = Self.applicationSupportFolder(in: temporaryHomeFolderURL).path

        let hostFolderPathsByBundleIdentifier = Dictionary(uniqueKeysWithValues: ChromiumBrowserList.knownBrowsers.map {
            ($0.bundleIdentifier, browserExtensionSetup.nativeMessagingHostsFolder(for: $0).path)
        })
        #expect(hostFolderPathsByBundleIdentifier == [
            "com.google.Chrome": applicationSupportPath + "/Google/Chrome/NativeMessagingHosts",
            "com.google.Chrome.beta": applicationSupportPath + "/Google/Chrome Beta/NativeMessagingHosts",
            "com.google.Chrome.canary": applicationSupportPath + "/Google/Chrome Canary/NativeMessagingHosts",
            "org.chromium.Chromium": applicationSupportPath + "/Chromium/NativeMessagingHosts",
            "com.microsoft.edgemac": applicationSupportPath + "/Microsoft Edge/NativeMessagingHosts",
            "com.microsoft.edgemac.Beta": applicationSupportPath + "/Microsoft Edge Beta/NativeMessagingHosts",
            "com.microsoft.edgemac.Dev": applicationSupportPath + "/Microsoft Edge Dev/NativeMessagingHosts",
            "com.microsoft.edgemac.Canary": applicationSupportPath + "/Microsoft Edge Canary/NativeMessagingHosts",
            "com.brave.Browser": applicationSupportPath + "/BraveSoftware/Brave-Browser/NativeMessagingHosts",
            "company.thebrowser.Browser": applicationSupportPath + "/Arc/User Data/NativeMessagingHosts",
            "com.vivaldi.Vivaldi": applicationSupportPath + "/Vivaldi/NativeMessagingHosts",
            "com.operasoftware.Opera": applicationSupportPath + "/com.operasoftware.Opera/NativeMessagingHosts",
        ])
    }

    // MARK: The extension's files

    @Test func theExtensionFilesWrittenAreExactlyTheEmbeddedOnesAndReplaceOlderOnes() throws {
        let temporaryHomeFolderURL = try Self.makeTemporaryHomeFolder()
        defer { try? FileManager.default.removeItem(at: temporaryHomeFolderURL) }
        let browserExtensionSetup = Self.makeSetup(home: temporaryHomeFolderURL)

        // An older version left by an earlier Set up is written over.
        try FileManager.default.createDirectory(at: browserExtensionSetup.extensionFolder, withIntermediateDirectories: true)
        try Data("{\"version\": \"1.0.0\"}".utf8).write(to: browserExtensionSetup.extensionFolder.appendingPathComponent("manifest.json"))

        try browserExtensionSetup.writeExtensionFiles()

        let writtenFileNames = try FileManager.default.contentsOfDirectory(atPath: browserExtensionSetup.extensionFolder.path)
        #expect(Set(writtenFileNames) == Set(BrowserExtensionFiles.files.keys))
        for (fileName, embeddedContents) in BrowserExtensionFiles.files {
            let writtenContents = try String(
                contentsOf: browserExtensionSetup.extensionFolder.appendingPathComponent(fileName),
                encoding: .utf8
            )
            #expect(writtenContents == embeddedContents, "\(fileName) differs from the embedded copy")
        }
    }

    @Test func aLoadedCopyOfAnotherVersionThanTheEmbeddedOneIsToldToReload() {
        // 1.3.0 runs kits' page commands; 1.4.0 outlines pages; 1.5.0 loads whole pages; 1.6.0 loads lists, not
        // endless pages, and reloads itself when asked; 1.7.0 opens a command's page in a background tab and closes it;
        // 1.8.0 shows a page that loads only on screen in a small window of its own instead of in front; 1.9.0 stops a
        // list out of sight once it stops growing, and puts that window in front when the user said yes to seeing it;
        // 1.10.0 checks the host inside the injected code, checks errors for password text, and presses a kit's own
        // more button only when it is a Show more button; 1.11.0 runs no code on a page whose password fields it couldn't
        // read, leaves a text area's and an editor's text out of the outline, and never runs a command whose request timed out;
        // 1.12.0 gives a kit's hidden tab the visibility helper; 1.13.0 numbers a page's controls, locates one and fills
        // a text field for elfhub's browser steps; 1.14.0 names page code's object `kit` too and gives typed inputs.
        #expect(BrowserExtensionSetup.embeddedExtensionVersion == "1.14.0")
        #expect(BrowserExtensionSetup.connectedExtensionNeedsReload(
            connectedExtensionVersions: ["1.13.0"],
            embeddedExtensionVersion: BrowserExtensionSetup.embeddedExtensionVersion
        ))
    }

    // MARK: The native messaging host script

    @Test func theHostScriptConnectsNcToTheQuotedSocketPathAndIsExecutable() throws {
        let temporaryHomeFolderURL = try Self.makeTemporaryHomeFolder()
        defer { try? FileManager.default.removeItem(at: temporaryHomeFolderURL) }
        let browserExtensionSetup = Self.makeSetup(home: temporaryHomeFolderURL)

        try browserExtensionSetup.writeNativeHostScript()

        let scriptText = try String(contentsOfFile: browserExtensionSetup.nativeHostScriptPath, encoding: .utf8)
        #expect(scriptText == "#!/bin/sh\nexec /usr/bin/nc -U \"/private/tmp/elfhub test/Application Support/elfhub/browser-bridge.sock\"\n")
        let scriptAttributes = try FileManager.default.attributesOfItem(atPath: browserExtensionSetup.nativeHostScriptPath)
        #expect((scriptAttributes[.posixPermissions] as? NSNumber)?.int16Value == 0o755)
    }

    @Test func charactersTheShellWouldExpandInsideDoubleQuotesAreEscaped() {
        let scriptText = BrowserExtensionSetup.nativeHostScriptText(socketPath: #"/Users/a"b$c`d\e/browser-bridge.sock"#)
        #expect(scriptText == #"""
        #!/bin/sh
        exec /usr/bin/nc -U "/Users/a\"b\$c\`d\\e/browser-bridge.sock"

        """#)
    }

    // MARK: Host manifests

    @Test func manifestsAreWrittenOnlyForBrowsersThatAreInstalled() throws {
        let temporaryHomeFolderURL = try Self.makeTemporaryHomeFolder()
        defer { try? FileManager.default.removeItem(at: temporaryHomeFolderURL) }
        try Self.makeBrowserProfileFolder("Google/Chrome", in: temporaryHomeFolderURL)
        try Self.makeBrowserProfileFolder("BraveSoftware/Brave-Browser", in: temporaryHomeFolderURL)
        let browserExtensionSetup = Self.makeSetup(home: temporaryHomeFolderURL)

        let browsersSetUp = try browserExtensionSetup.writeNativeHostManifests()

        #expect(browsersSetUp.map(\.bundleIdentifier) == ["com.google.Chrome", "com.brave.Browser"])
        let applicationSupportFolderURL = Self.applicationSupportFolder(in: temporaryHomeFolderURL)
        #expect(FileManager.default.fileExists(atPath: applicationSupportFolderURL
            .appendingPathComponent("Google/Chrome/NativeMessagingHosts/com.elfhub.browser_bridge.json").path))
        #expect(FileManager.default.fileExists(atPath: applicationSupportFolderURL
            .appendingPathComponent("BraveSoftware/Brave-Browser/NativeMessagingHosts/com.elfhub.browser_bridge.json").path))
        // Edge isn't installed: none of its folders is made.
        #expect(!FileManager.default.fileExists(atPath: applicationSupportFolderURL.appendingPathComponent("Microsoft Edge").path))
        #expect(!FileManager.default.fileExists(atPath: applicationSupportFolderURL.appendingPathComponent("Arc").path))
    }

    @Test func theManifestNamesTheHostTheScriptAndOnlyElfhubsExtension() throws {
        let temporaryHomeFolderURL = try Self.makeTemporaryHomeFolder()
        defer { try? FileManager.default.removeItem(at: temporaryHomeFolderURL) }
        try Self.makeBrowserProfileFolder("Google/Chrome", in: temporaryHomeFolderURL)
        let browserExtensionSetup = Self.makeSetup(home: temporaryHomeFolderURL)

        try browserExtensionSetup.writeNativeHostManifests()

        let chromeBrowser = try #require(ChromiumBrowserList.knownBrowsers.first { $0.bundleIdentifier == "com.google.Chrome" })
        let manifest = try Self.manifestDictionary(at: browserExtensionSetup.nativeHostManifestURL(for: chromeBrowser))
        #expect(Set(manifest.keys) == ["name", "description", "path", "type", "allowed_origins"])
        #expect(manifest["name"] as? String == "com.elfhub.browser_bridge")
        #expect(manifest["description"] as? String == "elfhub")
        #expect(manifest["path"] as? String == browserExtensionSetup.nativeHostScriptPath)
        #expect(manifest["type"] as? String == "stdio")
        #expect(manifest["allowed_origins"] as? [String] == ["chrome-extension://plodpfgepjbibmcooefaapibpclenkdl/"])
        #expect(BrowserExtensionFiles.extensionIdentifier == "plodpfgepjbibmcooefaapibpclenkdl")
    }

    // MARK: Set up, is set up, remove

    @Test func setUpWritesAllThreeAndIsSetUpFollowsItUntilRemove() throws {
        let temporaryHomeFolderURL = try Self.makeTemporaryHomeFolder()
        defer { try? FileManager.default.removeItem(at: temporaryHomeFolderURL) }
        try Self.makeBrowserProfileFolder("Arc/User Data", in: temporaryHomeFolderURL)
        let browserExtensionSetup = Self.makeSetup(home: temporaryHomeFolderURL)
        #expect(!browserExtensionSetup.isSetUp)

        let browsersSetUp = try browserExtensionSetup.setUp()

        #expect(browsersSetUp.map(\.bundleIdentifier) == ["company.thebrowser.Browser"])
        #expect(browserExtensionSetup.isSetUp)
        #expect(FileManager.default.fileExists(atPath: browserExtensionSetup.extensionFolder.appendingPathComponent("manifest.json").path))
        #expect(FileManager.default.fileExists(atPath: browserExtensionSetup.nativeHostScriptPath))

        try browserExtensionSetup.remove()

        #expect(!browserExtensionSetup.isSetUp)
        #expect(!FileManager.default.fileExists(atPath: browserExtensionSetup.extensionFolder.path))
        #expect(!FileManager.default.fileExists(atPath: browserExtensionSetup.nativeHostScriptPath))
    }

    @Test func itIsNotSetUpWithoutAManifestOrWithOnePointingElsewhere() throws {
        let temporaryHomeFolderURL = try Self.makeTemporaryHomeFolder()
        defer { try? FileManager.default.removeItem(at: temporaryHomeFolderURL) }
        let browserExtensionSetup = Self.makeSetup(home: temporaryHomeFolderURL)

        // No browser installed: the script alone isn't set up.
        #expect(try browserExtensionSetup.setUp().isEmpty)
        #expect(!browserExtensionSetup.isSetUp)

        // A manifest from another copy of elfhub, pointing at its own script.
        try Self.makeBrowserProfileFolder("Google/Chrome", in: temporaryHomeFolderURL)
        let chromeBrowser = try #require(ChromiumBrowserList.knownBrowsers.first { $0.bundleIdentifier == "com.google.Chrome" })
        let manifestURL = browserExtensionSetup.nativeHostManifestURL(for: chromeBrowser)
        try FileManager.default.createDirectory(at: manifestURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let manifestPointingElsewhere = try JSONSerialization.data(withJSONObject: [
            "name": "com.elfhub.browser_bridge", "path": "/Applications/Other/elfhub-browser-bridge",
        ])
        try manifestPointingElsewhere.write(to: manifestURL)
        #expect(!browserExtensionSetup.isSetUp)

        // A manifest that isn't JSON.
        try Data("not json".utf8).write(to: manifestURL)
        #expect(!browserExtensionSetup.isSetUp)
    }

    @Test func removeTouchesNothingButWhatSetUpWrote() throws {
        let temporaryHomeFolderURL = try Self.makeTemporaryHomeFolder()
        defer { try? FileManager.default.removeItem(at: temporaryHomeFolderURL) }
        try Self.makeBrowserProfileFolder("Google/Chrome", in: temporaryHomeFolderURL)
        let browserExtensionSetup = Self.makeSetup(home: temporaryHomeFolderURL)
        try browserExtensionSetup.setUp()

        let applicationSupportFolderURL = Self.applicationSupportFolder(in: temporaryHomeFolderURL)
        let elfhubSiblingFileURL = applicationSupportFolderURL.appendingPathComponent("elfhub/chats.json")
        let otherHostManifestURL = applicationSupportFolderURL
            .appendingPathComponent("Google/Chrome/NativeMessagingHosts/com.example.other_host.json")
        let scriptSiblingFileURL = applicationSupportFolderURL.appendingPathComponent("elfhub/BrowserBridge/notes.txt")
        let browserProfileFileURL = applicationSupportFolderURL.appendingPathComponent("Google/Chrome/Local State")
        for siblingFileURL in [elfhubSiblingFileURL, otherHostManifestURL, scriptSiblingFileURL, browserProfileFileURL] {
            try Data("keep".utf8).write(to: siblingFileURL)
        }

        try browserExtensionSetup.remove()

        for siblingFileURL in [elfhubSiblingFileURL, otherHostManifestURL, scriptSiblingFileURL, browserProfileFileURL] {
            #expect(FileManager.default.fileExists(atPath: siblingFileURL.path), "\(siblingFileURL.lastPathComponent) was removed")
        }
        #expect(!FileManager.default.fileExists(atPath: applicationSupportFolderURL
            .appendingPathComponent("Google/Chrome/NativeMessagingHosts/com.elfhub.browser_bridge.json").path))
    }

    @Test func settingUpAgainLeavesFilesThatAreAlreadyTheSameButStillFixesTheScriptsMode() throws {
        let temporaryHomeFolderURL = try Self.makeTemporaryHomeFolder()
        defer { try? FileManager.default.removeItem(at: temporaryHomeFolderURL) }
        try Self.makeBrowserProfileFolder("Google/Chrome", in: temporaryHomeFolderURL)
        let browserExtensionSetup = Self.makeSetup(home: temporaryHomeFolderURL)
        try browserExtensionSetup.setUp()
        let chromeBrowser = try #require(ChromiumBrowserList.knownBrowsers.first { $0.bundleIdentifier == "com.google.Chrome" })
        let writtenFilePaths = [
            browserExtensionSetup.extensionFolder.appendingPathComponent("page_map.js").path,
            browserExtensionSetup.nativeHostScriptPath,
            browserExtensionSetup.nativeHostManifestURL(for: chromeBrowser).path,
        ]
        // An atomic write replaces the file, so a file left alone keeps its file number.
        func fileNumbers() throws -> [Int] {
            try writtenFilePaths.map { writtenFilePath in
                try #require(try FileManager.default.attributesOfItem(atPath: writtenFilePath)[.systemFileNumber] as? Int)
            }
        }
        let fileNumbersAfterFirstSetUp = try fileNumbers()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: browserExtensionSetup.nativeHostScriptPath)

        try browserExtensionSetup.setUp()

        #expect(try fileNumbers() == fileNumbersAfterFirstSetUp)
        let scriptAttributes = try FileManager.default.attributesOfItem(atPath: browserExtensionSetup.nativeHostScriptPath)
        #expect((scriptAttributes[.posixPermissions] as? NSNumber)?.int16Value == 0o755)
    }

    @Test func removeGoesOnPastAFailureAndThrowsTheFirstOneAtTheEnd() throws {
        let temporaryHomeFolderURL = try Self.makeTemporaryHomeFolder()
        try Self.makeBrowserProfileFolder("Google/Chrome", in: temporaryHomeFolderURL)
        let browserExtensionSetup = Self.makeSetup(home: temporaryHomeFolderURL)
        try browserExtensionSetup.setUp()
        let chromeBrowser = try #require(ChromiumBrowserList.knownBrowsers.first { $0.bundleIdentifier == "com.google.Chrome" })
        // A folder that can't be changed keeps Chrome's manifest from being removed.
        let chromeHostsFolderPath = browserExtensionSetup.nativeMessagingHostsFolder(for: chromeBrowser).path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: chromeHostsFolderPath)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chromeHostsFolderPath)
            try? FileManager.default.removeItem(at: temporaryHomeFolderURL)
        }

        #expect(throws: (any Error).self) {
            try browserExtensionSetup.remove()
        }

        // What came after the failure was still removed.
        #expect(FileManager.default.fileExists(atPath: browserExtensionSetup.nativeHostManifestURL(for: chromeBrowser).path))
        #expect(!FileManager.default.fileExists(atPath: browserExtensionSetup.nativeHostScriptPath))
        #expect(!FileManager.default.fileExists(atPath: browserExtensionSetup.extensionFolder.path))
    }

    @Test func removeWhenNothingWasSetUpDoesNothingAndDoesNotFail() throws {
        let temporaryHomeFolderURL = try Self.makeTemporaryHomeFolder()
        defer { try? FileManager.default.removeItem(at: temporaryHomeFolderURL) }
        let browserExtensionSetup = Self.makeSetup(home: temporaryHomeFolderURL)

        try browserExtensionSetup.remove()

        #expect(!browserExtensionSetup.isSetUp)
    }

    @Test func refreshingAnExistingSetUpUpdatesFilesAndAddsBrowsersInstalledSince() throws {
        let temporaryHomeFolderURL = try Self.makeTemporaryHomeFolder()
        defer { try? FileManager.default.removeItem(at: temporaryHomeFolderURL) }
        let browserExtensionSetup = Self.makeSetup(home: temporaryHomeFolderURL)

        // Not set up: refreshing writes nothing at all.
        try Self.makeBrowserProfileFolder("Google/Chrome", in: temporaryHomeFolderURL)
        #expect(try !browserExtensionSetup.refreshIfAlreadySetUp())
        #expect(!FileManager.default.fileExists(atPath: browserExtensionSetup.extensionFolder.path))
        #expect(!FileManager.default.fileExists(atPath: browserExtensionSetup.nativeHostScriptPath))

        try browserExtensionSetup.setUp()
        let oldManifestURL = browserExtensionSetup.extensionFolder.appendingPathComponent("manifest.json")
        try Data("{\"version\": \"1.0.0\"}".utf8).write(to: oldManifestURL)
        try Self.makeBrowserProfileFolder("Microsoft Edge", in: temporaryHomeFolderURL)

        #expect(try browserExtensionSetup.refreshIfAlreadySetUp())

        #expect(try String(contentsOf: oldManifestURL, encoding: .utf8) == BrowserExtensionFiles.files["manifest.json"])
        let edgeBrowser = try #require(ChromiumBrowserList.knownBrowsers.first { $0.bundleIdentifier == "com.microsoft.edgemac" })
        #expect(FileManager.default.fileExists(atPath: browserExtensionSetup.nativeHostManifestURL(for: edgeBrowser).path))
    }
}

// MARK: - Install for one browser

@MainActor
struct BrowserExtensionInstallTests {

    @Test func installingForABrowserThatHasNeverRunStillGivesItTheHostManifest() throws {
        let temporaryHomeFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-extension-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: temporaryHomeFolderURL.appendingPathComponent("Library/Application Support", isDirectory: true),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: temporaryHomeFolderURL) }
        let browserExtensionSetup = BrowserExtensionSetup(
            homeFolderURL: temporaryHomeFolderURL,
            socketPath: "/private/tmp/elfhub test/browser-bridge.sock"
        )
        let braveBrowser = try #require(ChromiumBrowserList.knownBrowsers.first { $0.bundleIdentifier == "com.brave.Browser" })
        let googleChrome = try #require(ChromiumBrowserList.knownBrowsers.first { $0.bundleIdentifier == "com.google.Chrome" })

        // No browser has a profile folder: only the chosen one gets a manifest.
        let browsersSetUp = try browserExtensionSetup.setUp(chosenBrowser: braveBrowser)
        #expect(browsersSetUp == [braveBrowser])
        #expect(FileManager.default.fileExists(atPath: browserExtensionSetup.nativeHostManifestURL(for: braveBrowser).path))
        #expect(!FileManager.default.fileExists(atPath: browserExtensionSetup.nativeHostManifestURL(for: googleChrome).path))
        #expect(browserExtensionSetup.isSetUp)
    }

    @Test func installRemembersTheBrowserUntilRemoveButShowFolderDoesNot() throws {
        let temporaryHomeFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-extension-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: temporaryHomeFolderURL.appendingPathComponent("Library/Application Support", isDirectory: true),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: temporaryHomeFolderURL) }
        let browserExtensionSetup = BrowserExtensionSetup(
            homeFolderURL: temporaryHomeFolderURL,
            socketPath: "/private/tmp/elfhub test/browser-bridge.sock"
        )
        let arcBrowser = try #require(ChromiumBrowserList.knownBrowsers.first { $0.bundleIdentifier == "company.thebrowser.Browser" })

        var rowState = BrowserExtensionSettingsRowState()
        let didInstall = rowState.setUp(using: browserExtensionSetup, chosenBrowser: arcBrowser)
        #expect(didInstall)
        #expect(rowState.browserWaitingToLoad == arcBrowser)
        #expect(!rowState.foundNoBrowserToSetUp)
        #expect(rowState.isSetUp)

        // Show folder writes again without forgetting which browser is loading.
        let didShowFolder = rowState.setUp(using: browserExtensionSetup)
        #expect(didShowFolder)
        #expect(rowState.browserWaitingToLoad == arcBrowser)

        rowState.remove(using: browserExtensionSetup, closingConnections: {})
        #expect(rowState.browserWaitingToLoad == nil)
        #expect(!rowState.isSetUp)
    }
}

// MARK: - The Settings row's state

@MainActor
struct BrowserExtensionSettingsRowStateTests {

    @Test func aSuccessfulRefreshClearsAnEarlierFailure() throws {
        let temporaryHomeFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-extension-row-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: temporaryHomeFolderURL.appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true),
            withIntermediateDirectories: true
        )
        let browserExtensionSetup = BrowserExtensionSetup(
            homeFolderURL: temporaryHomeFolderURL,
            socketPath: "/private/tmp/elfhub test/browser-bridge.sock"
        )
        var rowState = BrowserExtensionSettingsRowState()
        let didSetUp = rowState.setUp(using: browserExtensionSetup)
        #expect(didSetUp)
        #expect(rowState.isSetUp)
        #expect(rowState.setupFailureText == nil)

        // A changed file in a folder that can't be written: the refresh fails and says so.
        let extensionFolderPath = browserExtensionSetup.extensionFolder.path
        try Data("{}".utf8).write(to: browserExtensionSetup.extensionFolder.appendingPathComponent("manifest.json"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: extensionFolderPath)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: extensionFolderPath)
            try? FileManager.default.removeItem(at: temporaryHomeFolderURL)
        }
        rowState.refresh(using: browserExtensionSetup)
        #expect(rowState.setupFailureText?.hasPrefix("Couldn't update the extension's files") == true)

        // Once it can be written again, the next refresh succeeds and the old failure goes away.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: extensionFolderPath)
        rowState.refresh(using: browserExtensionSetup)
        #expect(rowState.setupFailureText == nil)
        #expect(rowState.isSetUp)

        var didCloseConnections = false
        rowState.remove(using: browserExtensionSetup, closingConnections: { didCloseConnections = true })
        #expect(didCloseConnections)
        #expect(!rowState.isSetUp)
        #expect(rowState.setupFailureText == nil)
        #expect(rowState.removedNote == "Removed from elfhub. Also remove elfhub on your browser's extensions page: only you can do that.")
        _ = rowState.setUp(using: browserExtensionSetup)
        #expect(rowState.removedNote == nil)
    }

    @Test func aFailedRemoveSaysSoAndLeavesTheConnectionsOpenWithNoRemovedNote() throws {
        let temporaryHomeFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-extension-row-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: temporaryHomeFolderURL.appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true),
            withIntermediateDirectories: true
        )
        let browserExtensionSetup = BrowserExtensionSetup(
            homeFolderURL: temporaryHomeFolderURL,
            socketPath: "/private/tmp/elfhub test/browser-bridge.sock"
        )
        var rowState = BrowserExtensionSettingsRowState()
        _ = rowState.setUp(using: browserExtensionSetup)
        let chromeBrowser = try #require(ChromiumBrowserList.knownBrowsers.first { $0.bundleIdentifier == "com.google.Chrome" })
        // A folder that can't be changed keeps Chrome's manifest from being removed.
        let chromeHostsFolderPath = browserExtensionSetup.nativeMessagingHostsFolder(for: chromeBrowser).path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: chromeHostsFolderPath)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chromeHostsFolderPath)
            try? FileManager.default.removeItem(at: temporaryHomeFolderURL)
        }

        var didCloseConnections = false
        rowState.remove(using: browserExtensionSetup, closingConnections: { didCloseConnections = true })

        #expect(!didCloseConnections)
        #expect(rowState.removedNote == nil)
        #expect(rowState.setupFailureText?.hasPrefix("Couldn't remove the extension's files") == true)
    }
}

// MARK: - What the Settings row says

@MainActor
struct BrowserExtensionSetupStatusTests {

    @Test func theDescriptionsSayThatKitsRunPageCommandsAndWhatSetUpTurnsOn() {
        for description in [BrowserExtensionDescriptions.settingsRow, BrowserExtensionDescriptions.onboardingStep] {
            #expect(!description.contains("only reads"))
            #expect(description.contains("Kits you add can also run their page commands on their own sites"))
        }
        #expect(BrowserExtensionDescriptions.automaticSetupHelp(browserName: "Google Chrome").contains("“Allow User Scripts”"))
        #expect(BrowserExtensionDescriptions.automaticSetupNote.contains("“Allow User Scripts”"))
    }

    @Test func connectedBrowsersWinOverEverythingElse() {
        #expect(BrowserExtensionSetupStatus(connectedBrowserNames: ["Google Chrome"], isSetUp: false).statusText
                == "Connected in Google Chrome")
        #expect(BrowserExtensionSetupStatus(connectedBrowserNames: ["Brave Browser", "Google Chrome"], isSetUp: true).statusText
                == "Connected in Brave Browser and Google Chrome")
        #expect(BrowserExtensionSetupStatus(connectedBrowserNames: ["Arc", "Brave Browser", "Google Chrome"], isSetUp: true).statusText
                == "Connected in Arc, Brave Browser and Google Chrome")
    }

    @Test func setUpButNotConnectedAndNotSetUpSayWhatToDo() {
        #expect(BrowserExtensionSetupStatus(connectedBrowserNames: [], isSetUp: true) == .setUpButNotConnected)
        #expect(BrowserExtensionSetupStatus(connectedBrowserNames: [], isSetUp: true).statusText == "Set up — load it in your browser")
        #expect(BrowserExtensionSetupStatus(connectedBrowserNames: [], isSetUp: false) == .notSetUp)
        #expect(BrowserExtensionSetupStatus(connectedBrowserNames: [], isSetUp: false).statusText == "Not set up")
    }

    @Test func aConnectedExtensionOfAnotherVersionNeedsReloading() {
        #expect(BrowserExtensionSetup.connectedExtensionNeedsReload(
            connectedExtensionVersions: ["1.0.0"], embeddedExtensionVersion: "1.1.0"
        ))
        #expect(BrowserExtensionSetup.connectedExtensionNeedsReload(
            connectedExtensionVersions: ["1.1.0", "1.0.0"], embeddedExtensionVersion: "1.1.0"
        ))
        #expect(!BrowserExtensionSetup.connectedExtensionNeedsReload(
            connectedExtensionVersions: ["1.1.0"], embeddedExtensionVersion: "1.1.0"
        ))
        // Before its hello arrives a connection has no version yet: not judged.
        #expect(!BrowserExtensionSetup.connectedExtensionNeedsReload(
            connectedExtensionVersions: [nil], embeddedExtensionVersion: "1.1.0"
        ))
        #expect(!BrowserExtensionSetup.connectedExtensionNeedsReload(
            connectedExtensionVersions: [], embeddedExtensionVersion: "1.1.0"
        ))
        #expect(BrowserExtensionSetup.reloadNotice == "Reload the extension in your browser to update it.")
    }

    @Test func theTwoLoadingStepsNameTheBrowserAndItsExtensionsPage() throws {
        let microsoftEdge = try #require(ChromiumBrowserList.knownBrowsers.first { $0.bundleIdentifier == "com.microsoft.edgemac" })
        #expect(BrowserExtensionSetup.loadingStepTexts(for: microsoftEdge) == [
            "In Microsoft Edge, turn on Developer mode at the top right of edge://extensions.",
            "Click Load unpacked, press ⌘⇧G, paste with ⌘V (the folder's path is copied), press Return, then Select.",
        ])
    }

    @Test func everyKnownBrowserOpensItsOwnExtensionsPage() {
        let extensionsPageAddressesByBundleIdentifier = Dictionary(
            uniqueKeysWithValues: ChromiumBrowserList.knownBrowsers.map { ($0.bundleIdentifier, $0.extensionsPageAddress) }
        )
        #expect(extensionsPageAddressesByBundleIdentifier["com.google.Chrome"] == "chrome://extensions")
        #expect(extensionsPageAddressesByBundleIdentifier["com.microsoft.edgemac.Beta"] == "edge://extensions")
        #expect(extensionsPageAddressesByBundleIdentifier["com.brave.Browser"] == "brave://extensions")
        #expect(extensionsPageAddressesByBundleIdentifier["company.thebrowser.Browser"] == "chrome://extensions")
        #expect(extensionsPageAddressesByBundleIdentifier["com.vivaldi.Vivaldi"] == "vivaldi://extensions")
        #expect(extensionsPageAddressesByBundleIdentifier["com.operasoftware.Opera"] == "opera://extensions")
        for knownBrowser in ChromiumBrowserList.knownBrowsers {
            #expect(knownBrowser.extensionsPageAddress.hasSuffix("://extensions"))
            #expect(URL(string: knownBrowser.extensionsPageAddress) != nil)
        }
    }

    @Test func onlyInstalledBrowsersAreListedInTheKnownOrder() {
        let installedBundleIdentifiers: Set<String> = ["com.brave.Browser", "com.google.Chrome", "com.apple.Safari"]
        let installedBrowsers = BrowserExtensionSetup.installedBrowsers { installedBundleIdentifiers.contains($0) }
        #expect(installedBrowsers.map(\.applicationName) == ["Google Chrome", "Brave Browser"])
        #expect(BrowserExtensionSetup.installedBrowsers { _ in false }.isEmpty)
    }

    @Test func aBrowserIsConnectedOnlyWhenAConnectionCameFromItsBundle() throws {
        let googleChrome = try #require(ChromiumBrowserList.knownBrowsers.first { $0.bundleIdentifier == "com.google.Chrome" })
        let googleChromeBeta = try #require(ChromiumBrowserList.knownBrowsers.first { $0.bundleIdentifier == "com.google.Chrome.beta" })
        let browserStatuses = BrowserExtensionBrowserStatus.statuses(
            installedBrowsers: [googleChrome, googleChromeBeta],
            connectedBrowserBundleIdentifiers: ["com.google.Chrome", "com.example.SomeOtherBrowser"]
        )
        #expect(browserStatuses == [
            BrowserExtensionBrowserStatus(knownBrowser: googleChrome, isConnected: true),
            BrowserExtensionBrowserStatus(knownBrowser: googleChromeBeta, isConnected: false),
        ])
    }

    @Test func onboardingAsksForTheExtensionAfterDictateAndBeforeYourData() {
        #expect(OnboardingPane.OnboardingStep.shortcutAndPermissions.next == .dictation)
        #expect(OnboardingPane.OnboardingStep.dictation.next == .browser)
        #expect(OnboardingPane.OnboardingStep.dictation.title == "Dictate")
        #expect(OnboardingPane.OnboardingStep.browser.next == .yourData)
        #expect(OnboardingPane.OnboardingStep.browser.title == "Browser")
    }

    @Test func aBridgeThatCouldNotStartIsSaidInsteadOfTheLoadingSteps() {
        #expect(BrowserExtensionSetupStatus.bridgeProblemText(isBridgeListening: false, lastBridgeStartError: .socketInUseByAnotherApp)
                == "Another elfhub is using the browser extension.")
        #expect(BrowserExtensionSetupStatus.bridgeProblemText(isBridgeListening: false, lastBridgeStartError: .couldNotListen("bind failed (48)"))
                == "We couldn't open the connection the extension uses.")
        // Listening, or not started yet: nothing to say.
        #expect(BrowserExtensionSetupStatus.bridgeProblemText(isBridgeListening: true, lastBridgeStartError: nil) == nil)
        #expect(BrowserExtensionSetupStatus.bridgeProblemText(isBridgeListening: false, lastBridgeStartError: nil) == nil)
    }
}

@MainActor
struct BrowserExtensionReloaderTests {
    private struct FilesCouldNotBeWritten: LocalizedError { var errorDescription: String? { "the folder is read-only" } }

    private static func reloader(writeExtensionFiles: @escaping () throws -> Void) -> BrowserExtensionReloader {
        BrowserExtensionReloader(
            bridge: BrowserExtensionBridge(socketPath: "/private/tmp/elfhub-reloader-\(UUID().uuidString).sock"),
            writeExtensionFiles: writeExtensionFiles,
            runKitCommand: { _, _ in KitCommandResult(outcome: .done, summary: "") },
            embeddedExtensionVersion: "1.11.0"
        )
    }

    @Test func reloadWritesTheFilesFirstAndSaysWhenItCouldnt() async {
        var writeCount = 0
        let sentence = await Self.reloader(writeExtensionFiles: { writeCount += 1 }).reloadEverywhere()
        #expect(writeCount == 1)
        #expect(sentence.hasPrefix("elfhub's extension isn't connected in any browser"))

        let failedSentence = await Self.reloader(writeExtensionFiles: { throw FilesCouldNotBeWritten() }).reloadEverywhere()
        #expect(failedSentence == "Couldn't update the extension's files, so it wasn't reloaded: the folder is read-only")
    }
}
