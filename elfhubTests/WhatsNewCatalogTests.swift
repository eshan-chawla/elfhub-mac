//
//  WhatsNewCatalogTests.swift
//  elfhubTests
//
//  The What's new pages of every release, and the standard that keeps them
//  coming: every release from 0.3.0 on either has pages in
//  `WhatsNewCatalog.releases` or is listed in `releasesWithoutPages` (a
//  patch release). A release is known by its notes in release-notes/ (the
//  release script needs them) and by the app's own version when the build
//  carries one (Xcode builds are 0.0.0).
//

import AppKit
import Foundation
import Testing
@testable import elfhub

@MainActor
struct WhatsNewCatalogTests {

    private static let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    /// The versions that have release notes: release-notes/v<version>.md.
    private static func versionsWithReleaseNotes() throws -> [String] {
        let releaseNotesFolderURL = repositoryRootURL.appendingPathComponent("release-notes", isDirectory: true)
        let fileNames = try FileManager.default.contentsOfDirectory(atPath: releaseNotesFolderURL.path)
        return fileNames.compactMap { fileName in
            guard fileName.hasPrefix("v"), fileName.hasSuffix(".md") else { return nil }
            return String(fileName.dropFirst().dropLast(".md".count))
        }
    }

    /// Whether a version has pages or was listed as having none.
    private static func isCovered(_ version: String) -> Bool {
        guard let appVersion = AppVersion(version) else { return false }
        let hasPages = WhatsNewCatalog.releases.contains { AppVersion($0.version) == appVersion && !$0.pages.isEmpty }
        let isListedWithoutPages = WhatsNewCatalog.releasesWithoutPages.contains { AppVersion($0) == appVersion }
        return hasPages || isListedWithoutPages
    }

    // MARK: - The standard for every release

    @Test func everyReleaseFromTheFirstWithWhatsNewHasPagesOrIsListedWithout() throws {
        let firstVersionWithWhatsNew = try #require(AppVersion(WhatsNewCatalog.firstVersionWithWhatsNew))
        let releaseNotesVersions = try Self.versionsWithReleaseNotes()
        #expect(releaseNotesVersions.contains("0.3.0"), "\(releaseNotesVersions)")
        for version in releaseNotesVersions {
            guard let appVersion = AppVersion(version), appVersion >= firstVersionWithWhatsNew else { continue }
            #expect(
                Self.isCovered(version),
                "release-notes/v\(version).md has no What's new: add its pages to WhatsNewCatalog.releases, or its version to WhatsNewCatalog.releasesWithoutPages for a patch release."
            )
        }
    }

    @Test func thisBuildsOwnVersionHasPagesOrIsListedWithout() throws {
        let bundleShortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let appVersion = try #require(AppVersion(bundleShortVersion), "The app's version \(bundleShortVersion) doesn't read as a version.")
        // An Xcode or test build carries the project's 0.0.0; only a build
        // made by scripts/release.sh has the version it will ship as.
        guard !appVersion.isDevelopmentBuild else { return }
        #expect(
            Self.isCovered(bundleShortVersion),
            "\(bundleShortVersion) has no What's new: add its pages to WhatsNewCatalog.releases, or its version to WhatsNewCatalog.releasesWithoutPages."
        )
    }

    @Test func theStandardCatchesAMissingRelease() {
        #expect(!Self.isCovered("9.9.0"))
        #expect(!Self.isCovered("not a version"))
        #expect(Self.isCovered("0.3.0"))
    }

    // MARK: - The catalog's shape

    @Test func everyReleaseReadsAsAVersionOnceAndIsNotAlsoListedWithoutPages() {
        var seenVersions: Set<AppVersion> = []
        for release in WhatsNewCatalog.releases {
            let appVersion = AppVersion(release.version)
            #expect(appVersion != nil, "\(release.version)")
            #expect(appVersion.map { !$0.isDevelopmentBuild } == true, "\(release.version)")
            if let appVersion {
                #expect(seenVersions.insert(appVersion).inserted, "\(release.version) is in the catalog twice")
            }
            #expect(!WhatsNewCatalog.releasesWithoutPages.contains(release.version), "\(release.version)")
        }
        for version in WhatsNewCatalog.releasesWithoutPages {
            #expect(AppVersion(version) != nil, "\(version)")
        }
    }

    @Test func everyReleaseFitsOnOneShowingWithWordsAndASymbolOnEveryPage() {
        var seenPageIdentifiers: Set<String> = []
        for release in WhatsNewCatalog.releases {
            #expect(!release.pages.isEmpty, "\(release.version)")
            #expect(release.pages.count <= WhatsNewPresentationPolicy.maximumPagesShownAtOnce, "\(release.version)")
            for page in release.pages {
                #expect(seenPageIdentifiers.insert(page.id).inserted, "\(page.id) is used twice")
                #expect(!page.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(page.id)")
                #expect(!page.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(page.id)")
                #expect(NSImage(systemSymbolName: page.symbolName, accessibilityDescription: nil) != nil, "\(page.id): \(page.symbolName)")
                // One setup step at most: the page shows it inline, under its words.
                #expect(page.actions.filter(\.isSetupStep).count <= 1, "\(page.id)")
                for action in page.actions {
                    if case .tryInChat(let exampleWords) = action {
                        #expect(!exampleWords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(page.id)")
                    }
                }
            }
        }
    }

    // MARK: - 0.3.0

    @Test func theFirstReleaseWithWhatsNewIsThreePointZero() throws {
        #expect(WhatsNewCatalog.firstVersionWithWhatsNew == "0.3.0")
        let firstRelease = try #require(WhatsNewCatalog.releases.first { $0.version == "0.3.0" })
        let allActions = firstRelease.pages.flatMap(\.actions)
        // The setup this release needs, offered where it's explained.
        #expect(allActions.contains(.setup(.reloadBrowserExtension)))
        #expect(allActions.contains(.setup(.appLanguage)))
        #expect(allActions.contains { if case .tryInChat = $0 { return true } else { return false } })
        // It ends on the new tour.
        #expect(firstRelease.pages.last?.actions == [.startTour])
    }

    @Test func aBackgroundWorkExampleIsOneTheBackgroundWorkMatcherAccepts() throws {
        // The examples go into the composer in English: an English-only
        // matcher reads a request for background work.
        let firstRelease = try #require(WhatsNewCatalog.releases.first { $0.version == "0.3.0" })
        let backgroundTasksPage = try #require(firstRelease.pages.first { $0.id == "0.3.0.background-tasks" })
        let exampleWords = try #require(backgroundTasksPage.actions.compactMap { action -> String? in
            if case .tryInChat(let exampleWords) = action { return exampleWords }
            return nil
        }.first)
        #expect(TaskRequest.userAskedForBackgroundWork(userUtterance: exampleWords))
    }
}
