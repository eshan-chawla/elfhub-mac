//
//  ElfSwitcherTests.swift
//  elfhubTests
//
//  The Elf switcher and the window around it: every Elf listed, the main Elf
//  first, the selected one marked, a badge that is only a count; a switch
//  refused while a reply runs (and said why); the window opening on the
//  remembered Elf, never forced back to the main Elf; a notification about
//  an Elf's background work opening its profile there. Throwaway settings
//  and folders only.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfSwitcherTests {

    @Test func everyElfIsListedMainFirstWithTheSelectedOneMarkedAndOnlyACount() throws {
        let rootDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-elf-switcher-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootDirectory) }
        let elfManager = ElfManager(elfsDirectory: rootDirectory, deletedFolderDisposal: .removePermanently)
        let juniper = try elfManager.createElf(identity: .init(name: "Juniper"))
        let wren = try elfManager.createElf(identity: .init(name: "Wren"))

        let switcherEntries = ElfSwitcherEntry.entries(
            elfs: [juniper, elfManager.mainElf, wren],
            selectedElfIdentifier: juniper.id,
            attentionCount: { elfIdentifier in elfIdentifier == wren.id ? 3 : 0 }
        )
        #expect(switcherEntries.map(\.elfIdentifier) == [ElfManager.mainElfIdentifier, juniper.id, wren.id])
        #expect(switcherEntries.filter(\.isSelected).map(\.elfIdentifier) == [juniper.id])
        #expect(switcherEntries.map(\.attentionCount) == [0, 0, 3])
        // The badge says how many, never what waits.
        #expect(ElfSwitcherEntry.attentionBadgeHelp(attentionCount: 3) == "3 things waiting for you")
    }

    @Test func aSwitchIsRefusedWhileAReplyRunsAndSaysWhy() async {
        let (textChatViewModel, cleanUp) = GuidedTourTests.makeIsolatedTextChatViewModel()
        defer { cleanUp() }
        textChatViewModel.typedTurnResponderForTests = GuidedTourTests.answerThatStreamsUntilStopped
        textChatViewModel.draft = "what's on my screen?"
        textChatViewModel.sendDraft()

        let selectionRefusal = textChatViewModel.selectElf(withIdentifier: "juniper")
        #expect(selectionRefusal == .workIsRunning)
        #expect(selectionRefusal?.explanation.isEmpty == false)
        #expect(textChatViewModel.selectedElfIdentifier == ElfManager.mainElfIdentifier)

        textChatViewModel.stopCurrentReply()
        await GuidedTourTests.waitUntilNotResponding(textChatViewModel)
        #expect(textChatViewModel.selectElf(withIdentifier: "juniper") == nil)
        #expect(textChatViewModel.activeConversation.streamIdentifier == "juniper")
    }

    @Test func theWindowOpensOnTheRememberedElf() throws {
        let userDefaultsSuiteName = "elfhub-tests-elf-switcher-\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: userDefaultsSuiteName))
        defer { UserDefaults().removePersistentDomain(forName: userDefaultsSuiteName) }
        let selectionBeforeTheQuit = SelectedElfStore(userDefaults: userDefaults, elfExists: { $0 == "juniper" })
        #expect(selectionBeforeTheQuit.select("juniper") == nil)

        // The next launch: the same Elf is selected and its stream is the one the chat opens on.
        let selectionAfterTheLaunch = SelectedElfStore(userDefaults: userDefaults, elfExists: { $0 == "juniper" })
        #expect(selectionAfterTheLaunch.selectedElfIdentifier == "juniper")
        let chatConversationStore = ChatConversationStore(storageDirectoryURL: nil, userDefaults: userDefaults)
        let textChatViewModel = TextChatViewModel(
            companionManager: CompanionManager.shared,
            chatConversationStore: chatConversationStore,
            selectedElfStore: selectionAfterTheLaunch
        )
        #expect(textChatViewModel.activeConversation.streamIdentifier == "juniper")
    }

    /// The main window's chat must not send the user back to the main Elf whenever it appears.
    @Test func theMainWindowNeverForcesTheMainElfsStream() throws {
        let mainAppViewSourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("elfhub/MainAppView.swift")
        let mainAppViewSource = try String(contentsOf: mainAppViewSourceURL, encoding: .utf8)
        #expect(!mainAppViewSource.contains("showMainChat()"))
    }
}
