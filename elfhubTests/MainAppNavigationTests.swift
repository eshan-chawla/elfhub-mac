//
//  MainAppNavigationTests.swift
//  elfhubTests
//
//  The main window opens on chat (the sidebar lists every chat); Settings
//  swaps the sidebar to its categories and "Back" returns to wherever the
//  user came from — the chat or the running tutorial.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct MainAppNavigationTests {

    @Test func opensOnChat() {
        #expect(MainAppNavigation().selectedSection == .chat)
    }

    @Test func settingsRemembersWhereYouCameFrom() {
        var mainAppNavigation = MainAppNavigation()
        mainAppNavigation.open(.tutorial)
        mainAppNavigation.open(.settings(.privacy))
        #expect(mainAppNavigation.selectedSection == .settings(.privacy))
        #expect(mainAppNavigation.isShowingSettings)

        mainAppNavigation.leaveSettings()
        #expect(mainAppNavigation.selectedSection == .tutorial)
        #expect(!mainAppNavigation.isShowingSettings)
    }

    @Test func theBackRowNamesWhereItReturnsTo() {
        let elfNames = ["juniper": "Juniper"]
        let elfName: (String) -> String? = { elfNames[$0] }

        var mainAppNavigation = MainAppNavigation()
        mainAppNavigation.open(.settings(.models))
        #expect(mainAppNavigation.settingsBackTitle(elfName: elfName) == "Back to chat")

        mainAppNavigation.open(.elf("juniper"))
        mainAppNavigation.open(.settings(.general))
        #expect(mainAppNavigation.settingsBackTitle(elfName: elfName) == "Back to Juniper")

        mainAppNavigation.open(.tutorial)
        mainAppNavigation.open(.settings(.tools))
        #expect(mainAppNavigation.settingsBackTitle(elfName: elfName) == "Back to the tutorial")

        mainAppNavigation.open(.elf("gone"))
        mainAppNavigation.open(.settings(.privacy))
        #expect(mainAppNavigation.settingsBackTitle(elfName: elfName) == "Back")
    }

    @Test func leavingSettingsWithoutHistoryGoesToChat() {
        var mainAppNavigation = MainAppNavigation(selectedSection: .settings(.general))
        mainAppNavigation.leaveSettings()
        #expect(mainAppNavigation.selectedSection == .chat)
    }

    @Test func switchingCategoriesKeepsTheReturnPoint() {
        var mainAppNavigation = MainAppNavigation()
        mainAppNavigation.open(.settings(.models))
        mainAppNavigation.open(.settings(.controls))
        mainAppNavigation.leaveSettings()
        #expect(mainAppNavigation.selectedSection == .chat)
    }

    @Test func settingsPagesAreInTheirNewOrder() {
        #expect(SettingsCategory.allCases == [.general, .models, .providersAndKeys, .usageAndLimits, .tools, .kits, .controls, .privacy])
        #expect(SettingsCategory.allCases.map(\.displayTitle) == [
            "General", "Models", "Providers and keys", "Usage and limits", "Tools and capabilities", "Kits", "Controls",
            "Privacy and permissions",
        ])
        #expect(SettingsCategory.usageAndLimits.systemImageName == "chart.bar")
    }

    @Test func everyCategoryHasATitleAndIcon() {
        let categoryTitles = SettingsCategory.allCases.map(\.displayTitle)
        let categoryIcons = SettingsCategory.allCases.map(\.systemImageName)
        #expect(categoryTitles.allSatisfy { !$0.isEmpty })
        #expect(Set(categoryTitles).count == categoryTitles.count)
        #expect(Set(categoryIcons).count == categoryIcons.count)
        #expect(SettingsCategory.allCases.allSatisfy { !$0.subtitle.isEmpty })
        // Web search and the like have their own page.
        #expect(SettingsCategory.allCases.contains(.tools))
    }

    @Test func settingsBackReturnsToTheElfPage() {
        var mainAppNavigation = MainAppNavigation()
        mainAppNavigation.open(.elf("ada"))
        mainAppNavigation.open(.settings(.models))
        mainAppNavigation.leaveSettings()
        #expect(mainAppNavigation.selectedSection == .elf("ada"))
    }

    @Test func anElfPageWhoseElfIsGoneFallsBackToMain() {
        var mainAppNavigation = MainAppNavigation()
        mainAppNavigation.open(.elf("ada"))
        mainAppNavigation.showMainElfIfElfIsGone(existingElfIdentifiers: ["main"])
        #expect(mainAppNavigation.selectedSection == .elf("main"))
    }

    @Test func settingsBackDoesNotReturnToAnElfThatIsGone() {
        var mainAppNavigation = MainAppNavigation()
        mainAppNavigation.open(.elf("ada"))
        mainAppNavigation.open(.settings(.models))
        mainAppNavigation.showMainElfIfElfIsGone(existingElfIdentifiers: ["main"])
        mainAppNavigation.leaveSettings()
        #expect(mainAppNavigation.selectedSection == .elf("main"))
    }

    @Test func otherPagesAreLeftAloneWhenAnElfIsGone() {
        var mainAppNavigation = MainAppNavigation()
        mainAppNavigation.showMainElfIfElfIsGone(existingElfIdentifiers: ["main"])
        #expect(mainAppNavigation.selectedSection == .chat)
    }

    @Test func settingsNoLongerHasAnElfCategory() {
        #expect(SettingsCategory.allCases.first == .general)
        #expect(!SettingsCategory.allCases.map(\.rawValue).contains("elf"))
    }

    @Test func everyPageSubtitleFitsOneLine() {
        for category in SettingsCategory.allCases {
            #expect(category.subtitle.count <= 80, "\(category.displayTitle): \(category.subtitle.count) characters")
        }
    }

    @Test func shortenedSubtitlesKeepTheirWholeTextBehindTheInfoButton() {
        #expect(SettingsCategory.tools.subtitleInfo == "What your Elfs can do beyond the model: act on your screen, search the web, and use the web and your folders. Whatever you pick, the pages they open are fetched by this Mac.")
        #expect(SettingsCategory.providersAndKeys.subtitleInfo == "Your keys and sign-ins. Each key is saved once and used wherever its service can help: models, speech recognition, voices and web search.")
        #expect(SettingsCategory.models.subtitleInfo?.hasSuffix("Keys are saved once, under Providers and keys.") == true)
        #expect(SettingsCategory.kits.subtitleInfo?.hasPrefix("Packaged commands every Elf can run on its own") == true)
        #expect(SettingsCategory.general.subtitleInfo == nil)
    }
}

/// Reads every app source file and agent doc, so it runs off the main actor: reading them there held up the rest of the
/// suite, which waits on the main actor.
struct MainAppOldPageNameTests {

    @Test func noTextNamesTheOldPages() throws {
        let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let appSourceFolderURL = repositoryRootURL.appendingPathComponent("elfhub")
        let appSourceFileURLs = try FileManager.default.contentsOfDirectory(at: appSourceFolderURL, includingPropertiesForKeys: nil)
            .filter { ["swift", "json"].contains($0.pathExtension) }
        let documentURLs = ["CLAUDE.md", "README.md", "docs/agents/architecture.md", "docs/agents/architecture-decisions.md",
                            "docs/agents/key-files.md", "docs/agents/tests.md"].map { repositoryRootURL.appendingPathComponent($0) }
        let oldPageNames = ["› Accounts", "in Accounts", "under Accounts", "Accounts page", "General › Usage", "General › Balance",
                            "Providers & keys", "Usage & limits", "Tools & capabilities", "Privacy & permissions"]
        for fileURL in appSourceFileURLs + documentURLs {
            let fileText = try String(contentsOf: fileURL, encoding: .utf8)
            for oldPageName in oldPageNames {
                #expect(!fileText.contains(oldPageName), "\(fileURL.lastPathComponent) still says “\(oldPageName)”")
            }
        }
    }
}
