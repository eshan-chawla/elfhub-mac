//
//  OpenAppOrWebsite.swift
//  elfhub
//
//  The direct route during a run: open an app by name or a web address
//  straight away (NSWorkspace) instead of hunting for it with Spotlight or
//  in the Dock — quicker, and it can't land on the wrong icon. It goes
//  through the same consent as every step (an app on the privacy list or a
//  private website is the user's step; a new app asks when the run is
//  scoped to others) and returns a fresh screenshot like any step.
//

import AppKit
import Foundation

extension GuidanceToolDefinitions {
    static let openAppOrWebsiteToolName = "open_app_or_website"

    /// Offered beside the screen steps (Claude's toolset or
    /// perform_screen_action) during a run.
    static let openAppOrWebsiteToolDefinition = LanguageModelToolDefinition(
        name: openAppOrWebsiteToolName,
        description: "Open an app by its name (\"Numbers\", \"Safari\") or a website address (\"https://example.com/pricing\") right away — quicker and surer than finding it on screen. Give one of the two. Returns a fresh screenshot.",
        inputSchema: [
            "type": "object",
            "properties": [
                "app": ["type": "string", "description": "the app's name as it appears in Applications"],
                "website": ["type": "string", "description": "a full https address"],
            ],
        ]
    )
}

/// Finds an installed app by its name.
enum ApplicationLocator {
    /// Where apps live, in the order they're looked through.
    static var applicationFolders: [URL] {
        [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
        ]
    }

    /// The app called `applicationName` (any case, with or without ".app"),
    /// in these folders or one level down (Utilities), or nil.
    static func applicationURL(named applicationName: String, in folders: [URL] = applicationFolders) -> URL? {
        var wantedName = applicationName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if wantedName.hasSuffix(".app") {
            wantedName.removeLast(4)
        }
        guard !wantedName.isEmpty else { return nil }
        let fileManager = FileManager.default
        for folder in folders {
            var foldersToSearch = [folder]
            if let subfolders = try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) {
                foldersToSearch += subfolders.filter { $0.pathExtension.isEmpty }
            }
            for searchedFolder in foldersToSearch {
                guard let folderItems = try? fileManager.contentsOfDirectory(at: searchedFolder, includingPropertiesForKeys: nil) else { continue }
                if let matchingApplication = folderItems.first(where: { folderItem in
                    folderItem.pathExtension == "app" && folderItem.deletingPathExtension().lastPathComponent.lowercased() == wantedName
                }) {
                    return matchingApplication
                }
            }
        }
        return nil
    }

    /// The app's bundle identifier, or nil.
    static func bundleIdentifier(ofApplicationNamed applicationName: String) -> String? {
        applicationURL(named: applicationName).flatMap { Bundle(url: $0)?.bundleIdentifier }
    }

    /// The user's default browser for the address.
    static func defaultBrowserBundleIdentifier(for websiteURL: URL) -> String? {
        NSWorkspace.shared.urlForApplication(toOpen: websiteURL).flatMap { Bundle(url: $0)?.bundleIdentifier }
    }

    /// The browser a website opens in, given the app in front.
    static func browserBundleIdentifier(for websiteURL: URL, frontmostApplicationBundleIdentifier: String?) -> String? {
        let bundleIdentifiersOfAppsThatOpenWebsites = NSWorkspace.shared.urlsForApplications(toOpen: websiteURL)
            .compactMap { Bundle(url: $0)?.bundleIdentifier }
        return browserBundleIdentifier(
            frontmostApplicationBundleIdentifier: frontmostApplicationBundleIdentifier,
            bundleIdentifiersOfAppsThatOpenWebsites: bundleIdentifiersOfAppsThatOpenWebsites,
            defaultBrowserBundleIdentifier: defaultBrowserBundleIdentifier(for: websiteURL)
        )
    }

    /// The browser in front when there is one, so a run working in Chrome
    /// opens the page in Chrome too — the default browser (Safari, say)
    /// would pull the work into a second browser, away from the tabs and
    /// sign-ins it was using. Otherwise the default browser.
    static func browserBundleIdentifier(
        frontmostApplicationBundleIdentifier: String?,
        bundleIdentifiersOfAppsThatOpenWebsites: [String],
        defaultBrowserBundleIdentifier: String?
    ) -> String? {
        if let frontmostApplicationBundleIdentifier,
           bundleIdentifiersOfAppsThatOpenWebsites.contains(frontmostApplicationBundleIdentifier) {
            return frontmostApplicationBundleIdentifier
        }
        return defaultBrowserBundleIdentifier
    }

    /// Opens the app (or brings it to the front); false when it isn't installed or won't open.
    static func openApplication(named applicationName: String) async -> Bool {
        guard let applicationURL = applicationURL(named: applicationName) else { return false }
        let openConfiguration = NSWorkspace.OpenConfiguration()
        openConfiguration.activates = true
        return (try? await NSWorkspace.shared.openApplication(at: applicationURL, configuration: openConfiguration)) != nil
    }

    /// Opens the address in the browser chosen for it (see
    /// `browserBundleIdentifier(for:frontmostApplicationBundleIdentifier:)`),
    /// or the default browser when that one can't be found.
    static func openWebsite(_ websiteURL: URL, inBrowserWithBundleIdentifier browserBundleIdentifier: String?) async -> Bool {
        guard ["http", "https"].contains(websiteURL.scheme?.lowercased()) else { return false }
        let openConfiguration = NSWorkspace.OpenConfiguration()
        openConfiguration.activates = true
        if let browserBundleIdentifier,
           let browserApplicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browserBundleIdentifier) {
            return (try? await NSWorkspace.shared.open([websiteURL], withApplicationAt: browserApplicationURL, configuration: openConfiguration)) != nil
        }
        return (try? await NSWorkspace.shared.open(websiteURL, configuration: openConfiguration)) != nil
    }
}
