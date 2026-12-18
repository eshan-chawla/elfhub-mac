//
//  ElfPromptAssemblerTests.swift
//  elfhubTests
//
//  The order and content of the elf's part of the prompt, per role: the
//  main elf (the manager), a side elf the user called by name, and an elf
//  working on a task in the background.
//

import Foundation
import Testing
@testable import elfhub

struct ElfPromptAssemblerTests {

    private func promptText(role: ElfPromptRole, ownNotePaths: [String] = [], roster: [ElfRosterEntry] = []) -> String {
        var elfPromptContext = ElfPromptContext.starter
        elfPromptContext.elfName = "Juniper"
        return ElfPromptAssembler.elfSections(
            role: role,
            context: elfPromptContext,
            ownNotePaths: ownNotePaths,
            roster: roster
        ).joined(separator: "\n\n")
    }

    private let researcherRosterEntry = ElfRosterEntry(
        name: "Researcher",
        emoji: "🔎",
        description: "looks things up",
        topSkillNames: ["Flights"],
        canWorkInBackground: true
    )

    @Test func mainIsToldItIsTheManager() {
        let mainPromptText = promptText(role: .mainForeground)
        #expect(mainPromptText.hasPrefix("you're Juniper, the user's main Elf and manager of their Elfs"))
    }

    @Test func aSideElfAndAWorkerAreToldWhoTheyAre() {
        #expect(promptText(role: .sideElfForeground).hasPrefix("you're Juniper, one of the user's Elfs"))
        let workerPromptText = promptText(role: .backgroundWorker(taskInstruction: "find flights to Lisbon"))
        #expect(workerPromptText.hasPrefix("you're Juniper, one of the user's Elfs, working in the background"))
        #expect(workerPromptText.contains("find flights to Lisbon"))
    }

    @Test func theSafetyRuleComesAfterEverythingTheUserCanEdit() {
        let mainPromptText = promptText(role: .mainForeground, ownNotePaths: ["files/trip.md"], roster: [researcherRosterEntry])
        let safetyRuleRange = mainPromptText.range(of: ElfPromptContext.screenContentSafetyRule)
        let soulRange = mainPromptText.range(of: "your soul")
        let notesRange = mainPromptText.range(of: "files/trip.md")
        let rosterRange = mainPromptText.range(of: "Researcher")
        let writingRulesRange = mainPromptText.range(of: ElfPromptContext.writingRules)
        #expect(safetyRuleRange != nil)
        #expect(soulRange!.lowerBound < notesRange!.lowerBound)
        #expect(notesRange!.lowerBound < rosterRange!.lowerBound)
        #expect(rosterRange!.lowerBound < writingRulesRange!.lowerBound)
        #expect(writingRulesRange!.lowerBound < safetyRuleRange!.lowerBound)
        #expect(mainPromptText.hasSuffix(ElfPromptContext.screenContentSafetyRule))
    }

    @Test func ownNotesIndexIsCapped() {
        let sixtyNotePaths = (1...60).map { noteNumber in "files/note-\(noteNumber).md" }
        let mainPromptText = promptText(role: .mainForeground, ownNotePaths: sixtyNotePaths)
        #expect(mainPromptText.contains("- files/note-50.md"))
        #expect(!mainPromptText.contains("- files/note-51.md"))
        #expect(mainPromptText.contains("(10 more)"))
    }

    @Test func rosterOnlyGoesToMain() {
        #expect(promptText(role: .mainForeground, roster: [researcherRosterEntry]).contains("🔎 Researcher: looks things up"))
        #expect(!promptText(role: .sideElfForeground, roster: [researcherRosterEntry]).contains("Researcher"))
        #expect(!promptText(role: .mainForeground).contains("your elfs"))
    }

    @Test func theMainElfIsToldToHandOffWithOrWithoutOtherElfs() {
        let rule = ElfPromptAssembler.foregroundHandOffRuleForMainElf
        // Without other Elfs there's no roster section, but the rule is there.
        let mainPromptText = promptText(role: .mainForeground)
        #expect(!mainPromptText.contains("your elfs"))
        #expect(mainPromptText.contains(rule))
        #expect(promptText(role: .mainForeground, roster: [researcherRosterEntry]).contains(rule))
        // Answer from what it knows; screen work as today; the web, several files or many steps to assign_task, then stop.
        #expect(rule.contains("answer from what you know, your notes and a look at the screen"))
        #expect(rule.contains("do screen work as you usually would"))
        // The screen part of the prompt names hand_to_screen_agent only when it's offered.
        #expect(!rule.contains("hand_to_screen_agent"))
        #expect(rule.contains("needs the web"))
        #expect(rule.contains("several files or many steps"))
        #expect(rule.contains("assign_task — to the Elf whose skills fit, else to yourself"))
        #expect(rule.contains("say in a few words who's on it, and stop there"))
        // A background session has the web, so it isn't told any of this.
        let workerPromptText = promptText(role: .backgroundWorker(taskInstruction: "find flights"))
        #expect(!workerPromptText.contains(rule))
        #expect(!workerPromptText.contains(ElfPromptAssembler.foregroundHandOffRuleForSideElf))
    }

    @Test func aSideElfIsToldToHandOffToABackgroundCopyOfItself() {
        let sidePromptText = promptText(role: .sideElfForeground)
        let rule = ElfPromptAssembler.foregroundHandOffRuleForSideElf
        #expect(sidePromptText.contains(rule))
        #expect(!sidePromptText.contains(ElfPromptAssembler.foregroundHandOffRuleForMainElf))
        // Only the tool it has: never assign_task.
        #expect(rule.contains("start_background_task"))
        #expect(!rule.contains("assign_task"))
        #expect(rule.contains("several files or many steps"))
        // Screen work stays in the foreground, as the main Elf's does.
        #expect(rule.contains("do screen work as you usually would"))
        #expect(rule.contains("screen work never goes to a background task"))
        #expect(ElfPromptAssembler.foregroundHandOffRuleForSideElfWithItsWebOff.contains("do screen work as you usually would"))
        #expect(ElfPromptAssembler.foregroundHandOffRuleForSideElfWithItsWebOff.contains("screen work never goes to a background task"))
        var webOffContext = ElfPromptContext.starter
        webOffContext.elfHasTheWeb = false
        let webOffPromptText = ElfPromptAssembler.elfSections(role: .sideElfForeground, context: webOffContext, ownNotePaths: [], roster: [])
            .joined(separator: "\n\n")
        #expect(webOffPromptText.contains(ElfPromptAssembler.foregroundHandOffRuleForSideElfWithItsWebOff))
        #expect(!webOffPromptText.contains(rule))
        // On a model without tools there's no start_background_task to promise.
        var withoutToolsContext = ElfPromptContext.starter
        withoutToolsContext.offersSideElfHandOffTool = false
        let withoutToolsPromptText = ElfPromptAssembler.elfSections(role: .sideElfForeground, context: withoutToolsContext, ownNotePaths: [], roster: [])
            .joined(separator: "\n\n")
        #expect(withoutToolsPromptText.contains(ElfPromptAssembler.foregroundHandOffRuleForSideElfWithoutTools))
        #expect(!ElfPromptAssembler.foregroundHandOffRuleForSideElfWithoutTools.contains("start_background_task"))
    }

    @Test func theMainElfIsToldToContinueEarlierWorkByItsId() {
        let followUpRule = ElfPromptAssembler.followUpRuleForMainElf
        #expect(followUpRule == "a follow-up to earlier work (a session listed in [elfhub status]) → continue_task with its id; new work → assign_task.")
        #expect(promptText(role: .mainForeground).contains(followUpRule))
        var webOffContext = ElfPromptContext.starter
        webOffContext.elfHasTheWeb = false
        #expect(ElfPromptAssembler.elfSections(role: .mainForeground, context: webOffContext, ownNotePaths: [], roster: [])
            .joined(separator: "\n\n").contains(followUpRule))
        // Not where there's no continue_task: a side Elf, a worker, a model that hands off with tags.
        #expect(!promptText(role: .sideElfForeground).contains("continue_task"))
        #expect(!promptText(role: .backgroundWorker(taskInstruction: "find flights")).contains("continue_task"))
        var tagContext = ElfPromptContext.starter
        tagContext.mainElfHandsOffWithTaskTags = true
        #expect(!ElfPromptAssembler.elfSections(role: .mainForeground, context: tagContext, ownNotePaths: [], roster: [])
            .joined(separator: "\n\n").contains("continue_task"))
    }

    @Test func aMainElfWhoseWebIsOffIsNotToldToHandWebWorkToItself() {
        var elfPromptContext = ElfPromptContext.starter
        elfPromptContext.elfHasTheWeb = false
        let mainPromptText = ElfPromptAssembler.elfSections(role: .mainForeground, context: elfPromptContext, ownNotePaths: [], roster: [])
            .joined(separator: "\n\n")
        let webOffRule = ElfPromptAssembler.foregroundHandOffRuleForMainElfWithItsWebOff
        #expect(!mainPromptText.contains(ElfPromptAssembler.foregroundHandOffRuleForMainElf))
        #expect(mainPromptText.contains(webOffRule))
        #expect(webOffRule.contains("work that needs the web (looking things up, the latest news, prices) goes only to another Elf whose skills fit"))
        #expect(webOffRule.contains("say your web is off"))
    }

    @Test func aMainElfWithoutToolsIsToldToHandOffWithTheTagAndOnlyWhenAskedOutright() {
        var elfPromptContext = ElfPromptContext.starter
        elfPromptContext.mainElfHandsOffWithTaskTags = true
        let mainPromptText = ElfPromptAssembler.elfSections(role: .mainForeground, context: elfPromptContext, ownNotePaths: [], roster: [])
            .joined(separator: "\n\n")
        let tagRule = ElfPromptAssembler.foregroundHandOffRuleForMainElfWithTaskTags
        #expect(mainPromptText.contains(tagRule))
        #expect(!mainPromptText.contains(ElfPromptAssembler.foregroundHandOffRuleForMainElf))
        #expect(tagRule.contains("[ASSIGN_TASK:elf name:what to do]"))
        #expect(!tagRule.contains("assign_task"))
        #expect(tagRule.contains("only when the user's own message asks for it outright"))
        #expect(tagRule.contains("don't say anyone is on it"))
        elfPromptContext.elfHasTheWeb = false
        let webOffPromptText = ElfPromptAssembler.elfSections(role: .mainForeground, context: elfPromptContext, ownNotePaths: [], roster: [])
            .joined(separator: "\n\n")
        let webOffTagRule = ElfPromptAssembler.foregroundHandOffRuleForMainElfWithItsWebOffWithTaskTags
        #expect(webOffPromptText.contains(webOffTagRule))
        #expect(webOffTagRule.contains("[ASSIGN_TASK:elf name:what to do]") && !webOffTagRule.contains("assign_task"))
        #expect(webOffTagRule.contains("only when the user's own message asks for it outright"))
    }

    @Test func aWorkerThatHasFoldersAndTheWebIsToldToPickOne() {
        func workerPromptText(hasUserFolderGrants: Bool, elfHasTheWeb: Bool, allowsBoth: Bool) -> String {
            var elfPromptContext = ElfPromptContext.starter
            elfPromptContext.hasUserFolderGrants = hasUserFolderGrants
            elfPromptContext.elfHasTheWeb = elfHasTheWeb
            elfPromptContext.allowsWebAndUserFoldersTogether = allowsBoth
            return ElfPromptAssembler.elfSections(
                role: .backgroundWorker(taskInstruction: "compare prices"), context: elfPromptContext, ownNotePaths: [], roster: []
            ).joined(separator: "\n\n")
        }
        #expect(workerPromptText(hasUserFolderGrants: true, elfHasTheWeb: true, allowsBoth: false).contains(ElfPromptAssembler.webOrFoldersRuleForWorkers))
        #expect(!workerPromptText(hasUserFolderGrants: true, elfHasTheWeb: true, allowsBoth: true).contains(ElfPromptAssembler.webOrFoldersRuleForWorkers))
        #expect(!workerPromptText(hasUserFolderGrants: false, elfHasTheWeb: true, allowsBoth: false).contains(ElfPromptAssembler.webOrFoldersRuleForWorkers))
        #expect(!workerPromptText(hasUserFolderGrants: true, elfHasTheWeb: false, allowsBoth: false).contains(ElfPromptAssembler.webOrFoldersRuleForWorkers))
        // Never in the foreground, where neither comes with the web.
        var mainPromptContext = ElfPromptContext.starter
        mainPromptContext.hasUserFolderGrants = true
        #expect(!ElfPromptAssembler.elfSections(role: .mainForeground, context: mainPromptContext, ownNotePaths: [], roster: [])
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
        #expect(promptText(role: .mainForeground).contains(ElfPromptContext.writingRules))
        #expect(promptText(role: .sideElfForeground).contains(ElfPromptContext.writingRules))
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
        #expect(promptText(role: .mainForeground).contains("never start your reply with a name in brackets"))
        #expect(promptText(role: .sideElfForeground).contains("never start your reply with a name in brackets"))
    }
}
