//
//  ElfPromptAssemblerTests.swift
//  elfhubTests
//
//  The order and content of the elf's part of the prompt, per role: the
//  Elf the user picked, answering them (one role for every Elf), and an elf
//  working on a task in the background.
//

import Foundation
import Testing
@testable import elfhub

struct ElfPromptAssemblerTests {

    private func promptText(role: ElfPromptRole, ownNotePaths: [String] = []) -> String {
        var elfPromptContext = ElfPromptContext.starter
        elfPromptContext.elfName = "Juniper"
        return ElfPromptAssembler.elfSections(
            role: role,
            context: elfPromptContext,
            ownNotePaths: ownNotePaths
        ).joined(separator: "\n\n")
    }

    @Test func everyForegroundElfIsToldItIsOneOfTheUsersElfsPickedToTalkTo() {
        let foregroundPromptText = promptText(role: .foreground)
        #expect(foregroundPromptText.hasPrefix("you're Juniper, one of the user's Elfs; the user picked you to talk to"))
        // No Elf is anyone's manager: no roster, no other Elfs to hand work to.
        #expect(!foregroundPromptText.contains("manager"))
        #expect(!foregroundPromptText.contains("your Elfs —"))
    }

    @Test func aWorkerIsToldWhoItIs() {
        let workerPromptText = promptText(role: .backgroundWorker(taskInstruction: "find flights to Lisbon"))
        #expect(workerPromptText.hasPrefix("you're Juniper, one of the user's Elfs, working in the background"))
        #expect(workerPromptText.contains("find flights to Lisbon"))
        #expect(!workerPromptText.contains("main Elf"))
    }

    @Test func theSafetyRuleComesAfterEverythingTheUserCanEdit() {
        let mainPromptText = promptText(role: .foreground, ownNotePaths: ["files/trip.md"])
        let safetyRuleRange = mainPromptText.range(of: ElfPromptContext.screenContentSafetyRule)
        let soulRange = mainPromptText.range(of: "your soul")
        let notesRange = mainPromptText.range(of: "files/trip.md")
        let handOffRuleRange = mainPromptText.range(of: ElfPromptAssembler.foregroundHandOffRule)
        let writingRulesRange = mainPromptText.range(of: ElfPromptContext.writingRules)
        #expect(safetyRuleRange != nil)
        #expect(soulRange!.lowerBound < notesRange!.lowerBound)
        #expect(notesRange!.lowerBound < handOffRuleRange!.lowerBound)
        #expect(handOffRuleRange!.lowerBound < writingRulesRange!.lowerBound)
        #expect(writingRulesRange!.lowerBound < safetyRuleRange!.lowerBound)
        #expect(mainPromptText.hasSuffix(ElfPromptContext.screenContentSafetyRule))
    }

    @Test func ownNotesIndexIsCapped() {
        let sixtyNotePaths = (1...60).map { noteNumber in "files/note-\(noteNumber).md" }
        let mainPromptText = promptText(role: .foreground, ownNotePaths: sixtyNotePaths)
        #expect(mainPromptText.contains("- files/note-50.md"))
        #expect(!mainPromptText.contains("- files/note-51.md"))
        #expect(mainPromptText.contains("(10 more)"))
    }

    @Test func everyForegroundElfIsToldToHandOffToABackgroundCopyOfItself() {
        let rule = ElfPromptAssembler.foregroundHandOffRule
        let foregroundPromptText = promptText(role: .foreground)
        #expect(foregroundPromptText.contains(rule))
        // Answer from what it knows; screen work as today; the web, several files or many steps to a copy of itself, then stop.
        #expect(rule.contains("answer from what you know, your notes and a look at the screen"))
        #expect(rule.contains("do screen work as you usually would"))
        #expect(rule.contains("screen work never goes to a background task"))
        // The screen part of the prompt names hand_to_screen_agent only when it's offered.
        #expect(!rule.contains("hand_to_screen_agent"))
        #expect(rule.contains("needs the web"))
        #expect(rule.contains("several files or many steps"))
        #expect(rule.contains("a background copy of you with start_background_task"))
        #expect(!rule.contains("assign_task"))
        #expect(rule.contains("say in a few words that you're on it, and stop there"))
        // A background session has the web, so it isn't told any of this.
        let workerPromptText = promptText(role: .backgroundWorker(taskInstruction: "find flights"))
        #expect(!workerPromptText.contains(rule))
        // Its web switched off: web work is declined, never passed on.
        var webOffContext = ElfPromptContext.starter
        webOffContext.elfHasTheWeb = false
        let webOffPromptText = ElfPromptAssembler.elfSections(role: .foreground, context: webOffContext, ownNotePaths: [])
            .joined(separator: "\n\n")
        #expect(webOffPromptText.contains(ElfPromptAssembler.foregroundHandOffRuleWithItsWebOff))
        #expect(!webOffPromptText.contains(rule))
        #expect(ElfPromptAssembler.foregroundHandOffRuleWithItsWebOff.contains("the user switched your web off"))
        #expect(!ElfPromptAssembler.foregroundHandOffRuleWithItsWebOff.contains("another Elf"))
        // On a model without tools and without tags there's no start_background_task to promise.
        var withoutToolsContext = ElfPromptContext.starter
        withoutToolsContext.offersBackgroundTaskTool = false
        let withoutToolsPromptText = ElfPromptAssembler.elfSections(role: .foreground, context: withoutToolsContext, ownNotePaths: [])
            .joined(separator: "\n\n")
        #expect(withoutToolsPromptText.contains(ElfPromptAssembler.foregroundHandOffRuleWithoutTools))
        #expect(!ElfPromptAssembler.foregroundHandOffRuleWithoutTools.contains("start_background_task"))
    }

    @Test func everyForegroundElfIsToldToContinueEarlierWorkByItsId() {
        let followUpRule = ElfPromptAssembler.followUpRule
        #expect(followUpRule == "a follow-up to earlier work (a session listed in [elfhub status]) → continue_task with its id; new work → start_background_task.")
        #expect(promptText(role: .foreground).contains(followUpRule))
        var webOffContext = ElfPromptContext.starter
        webOffContext.elfHasTheWeb = false
        #expect(ElfPromptAssembler.elfSections(role: .foreground, context: webOffContext, ownNotePaths: [])
            .joined(separator: "\n\n").contains(followUpRule))
        // Not where there's no continue_task: a worker, a model that hands off with tags.
        #expect(!promptText(role: .backgroundWorker(taskInstruction: "find flights")).contains("continue_task"))
        var tagContext = ElfPromptContext.starter
        tagContext.handsOffWithTaskTags = true
        #expect(!ElfPromptAssembler.elfSections(role: .foreground, context: tagContext, ownNotePaths: [])
            .joined(separator: "\n\n").contains("continue_task"))
    }

    @Test func anElfWithoutToolsIsToldToHandOffWithTheTagAndOnlyWhenAskedOutright() {
        var elfPromptContext = ElfPromptContext.starter
        elfPromptContext.handsOffWithTaskTags = true
        let tagPromptText = ElfPromptAssembler.elfSections(role: .foreground, context: elfPromptContext, ownNotePaths: [])
            .joined(separator: "\n\n")
        let tagRule = ElfPromptAssembler.foregroundHandOffRuleWithTaskTags
        #expect(tagPromptText.contains(tagRule))
        #expect(!tagPromptText.contains(ElfPromptAssembler.foregroundHandOffRule))
        #expect(tagRule.contains("[BACKGROUND_TASK:what to do]"))
        #expect(!tagRule.contains("start_background_task") && !tagRule.contains("ASSIGN_TASK"))
        #expect(tagRule.contains("only when the user's own message asks for it outright"))
        #expect(tagRule.contains("don't say you're on it"))
        elfPromptContext.elfHasTheWeb = false
        let webOffPromptText = ElfPromptAssembler.elfSections(role: .foreground, context: elfPromptContext, ownNotePaths: [])
            .joined(separator: "\n\n")
        let webOffTagRule = ElfPromptAssembler.foregroundHandOffRuleWithItsWebOffWithTaskTags
        #expect(webOffPromptText.contains(webOffTagRule))
        #expect(webOffTagRule.contains("[BACKGROUND_TASK:what to do]") && !webOffTagRule.contains("start_background_task"))
        #expect(webOffTagRule.contains("only when the user's own message asks for it outright"))
    }

    @Test func aWorkerThatHasFoldersAndTheWebIsToldToPickOne() {
        func workerPromptText(hasUserFolderGrants: Bool, elfHasTheWeb: Bool, allowsBoth: Bool) -> String {
            var elfPromptContext = ElfPromptContext.starter
            elfPromptContext.hasUserFolderGrants = hasUserFolderGrants
            elfPromptContext.elfHasTheWeb = elfHasTheWeb
            elfPromptContext.allowsWebAndUserFoldersTogether = allowsBoth
            return ElfPromptAssembler.elfSections(
                role: .backgroundWorker(taskInstruction: "compare prices"), context: elfPromptContext, ownNotePaths: []
            ).joined(separator: "\n\n")
        }
        #expect(workerPromptText(hasUserFolderGrants: true, elfHasTheWeb: true, allowsBoth: false).contains(ElfPromptAssembler.webOrFoldersRuleForWorkers))
        #expect(!workerPromptText(hasUserFolderGrants: true, elfHasTheWeb: true, allowsBoth: true).contains(ElfPromptAssembler.webOrFoldersRuleForWorkers))
        #expect(!workerPromptText(hasUserFolderGrants: false, elfHasTheWeb: true, allowsBoth: false).contains(ElfPromptAssembler.webOrFoldersRuleForWorkers))
        #expect(!workerPromptText(hasUserFolderGrants: true, elfHasTheWeb: false, allowsBoth: false).contains(ElfPromptAssembler.webOrFoldersRuleForWorkers))
        // Never in the foreground, where neither comes with the web.
        var mainPromptContext = ElfPromptContext.starter
        mainPromptContext.hasUserFolderGrants = true
        #expect(!ElfPromptAssembler.elfSections(role: .foreground, context: mainPromptContext, ownNotePaths: [])
            .contains(ElfPromptAssembler.webOrFoldersRuleForWorkers))
    }

    @Test func theContextReadsTheElfsWebAndFolderSwitches() throws {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        #expect(ElfPromptContext.reading(home: home).elfHasTheWeb)
        #expect(!ElfPromptContext.reading(home: home).hasUserFolderGrants)
        var configuration = home.readConfiguration()
        configuration.capabilities.webEnabled = false
        configuration.capabilities.allowsWebAndUserFoldersTogether = true
        try home.writeConfiguration(configuration)
        try home.writeFolderGrants([ElfFolderGrant(path: home.directory.path + "-shared", allowsWriting: false)])
        let promptContext = ElfPromptContext.reading(home: home)
        #expect(!promptContext.elfHasTheWeb)
        #expect(promptContext.hasUserFolderGrants)
        #expect(promptContext.allowsWebAndUserFoldersTogether)
    }

    @Test func writingRulesAreAlwaysPresent() {
        #expect(promptText(role: .foreground).contains(ElfPromptContext.writingRules))
        #expect(promptText(role: .backgroundWorker(taskInstruction: "x")).contains(ElfPromptContext.writingRules))
    }

    @Test func theElfsOwnFilesAreListedNewestFirst() throws {
        let homeDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: homeDirectory) }
        let home = ElfHome(directory: homeDirectory)
        try home.createIfNeeded()
        let olderNoteURL = home.filesDirectory.appendingPathComponent("older.md")
        let newerNoteURL = home.filesDirectory.appendingPathComponent("trips/newer.md")
        try FileManager.default.createDirectory(at: newerNoteURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: olderNoteURL)
        try Data("b".utf8).write(to: newerNoteURL)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: olderNoteURL.path)
        try Data("hidden".utf8).write(to: home.filesDirectory.appendingPathComponent(".DS_Store"))
        #expect(home.ownNotePaths() == ["files/trips/newer.md", "files/older.md"])
        #expect(ElfPromptContext.reading(home: home).ownNotePaths == ["files/trips/newer.md", "files/older.md"])
    }

    @Test func elfsAreToldWhatBracketedNamesInTheHistoryMean() {
        #expect(promptText(role: .foreground).contains("never start your reply with a name in brackets"))
    }
}
