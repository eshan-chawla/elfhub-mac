//
//  MainElfMemoryTools.swift
//  elfhub
//
//  The `remember` and `forget` tools: the main Elf changes user.md in the
//  middle of a turn, only when the user's own words in that message ask, and
//  only with words they said in it. Remembering is checked like the memory
//  keeper's additions (a quote found in the user's message, no key or
//  personal number); forgetting needs words copied from the user's message.
//  Background workers, side Elfs and tasks never get them.
//

import Foundation

/// Did the user's own words ask to remember something, or to forget it?
/// Whole words and phrases only ("note" is not "notebook", "save" is not
/// "unsaved"), and never because the Elf decided to.
nonisolated enum MainElfMemoryRequest {
    private static let rememberPhrases = [
        "remember", "note", "keep in mind", "don't forget", "save", "store", "make a note",
    ]
    private static let forgetPhrases = [
        "forget", "remove", "delete", "drop", "erase", "stop remembering", "don't remember",
    ]

    static func userAskedToRemember(userUtterance: String) -> Bool {
        utterance(userUtterance, containsAnyOf: rememberPhrases)
    }

    static func userAskedToForget(userUtterance: String) -> Bool {
        utterance(userUtterance, containsAnyOf: forgetPhrases)
    }

    private static func utterance(_ userUtterance: String, containsAnyOf phrases: [String]) -> Bool {
        let utteranceWords = UtteranceWords.words(in: userUtterance)
        return phrases.contains { UtteranceWords.firstIndex(ofPhrase: $0, in: utteranceWords) != nil }
    }
}

nonisolated enum MainElfMemoryForgetting {
    /// More matches than this and the Elf asks the user which ones.
    static let maximumLinesForgottenAtOnce = 5

    /// The list lines ("- …", under any section, never headings) whose text
    /// without its source comment contains `about`, both normalized the same
    /// way as a quote is.
    static func linesMatching(_ about: String, in userNotes: String) -> [String] {
        let normalizedAbout = MainElfMemoryChangeValidator.normalized(about)
        guard !normalizedAbout.isEmpty else { return [] }
        return userNotes.components(separatedBy: "\n").filter { noteLine in
            let trimmedLine = noteLine.trimmingCharacters(in: .whitespaces)
            guard trimmedLine.hasPrefix("- ") else { return false }
            return MainElfMemoryChangeValidator.containsAsWholeWords(normalizedAbout, in: MainElfMemoryEditor.textWithoutComment(of: trimmedLine))
        }
    }
}

enum MainElfMemoryTools {
    static let handsFreeOwnWordsRefusal = "these words were heard hands-free, so the fact may only use words from the user's own message. say it again in their words."

    /// What `remember` answers when the editor wrote nothing; nil when it has a change to write.
    static func rememberFailureText(for editOutcome: MainElfMemoryEditOutcome) -> String? {
        switch editOutcome {
        case .changed: return nil
        // Nothing the editor could write (a fact with no text left once made line-safe).
        case .nothingToChange: return "there was nothing to save, so nothing was added."
        case .noRoom: return "user.md is full, so nothing was added. ask the user what to forget first."
        }
    }

    static func tools(
        conversationTitleProvider: @escaping (UUID) -> String?,
        now: @escaping () -> Date = Date.init
    ) -> [ElfTool] {
        [
            RememberTool(conversationTitleProvider: conversationTitleProvider, now: now),
            ForgetTool(),
        ]
    }

    /// The checks both tools share, in order: a turn with the user, the main
    /// Elf, notes switched on. Nil when all pass.
    fileprivate static func refusalBeforeChangingNotes(context: ElfToolContext) -> String? {
        guard case .turn = context.origin else {
            return "user.md is changed only while the user is talking to you."
        }
        guard context.elf.isMainElf else {
            return "user.md is the main Elf's notes about the user: you can read them but not change them."
        }
        guard context.elf.configuration.behaviour.takesNotes else {
            return "taking notes about the user is switched off in your settings, so user.md can't be changed."
        }
        return nil
    }
}

private extension ElfTool {
    /// The main Elf answering the user, with notes switched on (with them
    /// off, both tools would only refuse).
    func isAvailableToTheMainElfAnsweringTheUser(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool {
        role == .mainForeground && configuration.behaviour.takesNotes
    }
}

private struct RememberTool: ElfTool {
    let conversationTitleProvider: (UUID) -> String?
    let now: () -> Date

    let group = ElfToolGroup.memory
    let resultFeedsBackToModel = true

    var definition: LanguageModelToolDefinition {
        LanguageModelToolDefinition(
            name: "remember",
            description: "Remember something about the user in user.md, only when they ask in this message (\"remember that…\"). Never keys, passwords, card or health numbers, emails or phone numbers.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "fact": ["type": "string", "description": "one short line"],
                    "quote": ["type": "string", "description": "their words from this message saying it, copied exactly"],
                    "section": ["type": "string", "enum": ["about_you", "talked_about"]],
                ],
                "required": ["fact", "quote"],
            ]
        )
    }

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool {
        isAvailableToTheMainElfAnsweringTheUser(for: role, configuration: configuration)
    }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        if let refusal = MainElfMemoryTools.refusalBeforeChangingNotes(context: context) { return .failure(refusal) }
        guard MainElfMemoryRequest.userAskedToRemember(userUtterance: context.userUtterance) else {
            return .failure("only remember what the user asked you to, in this message.")
        }

        let arguments = ElfToolArguments(argumentsJSON: argumentsJSON)
        let fact = arguments.string("fact")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let quote = arguments.string("quote") ?? ""
        let section = arguments.string("section").flatMap { MainElfMemorySection(rawValue: $0.lowercased()) } ?? .aboutYou

        guard context.userUtterance.count <= MainElfMemoryChangeValidator.maximumQuotableMessageCharacters else {
            return .failure("that message is too long to remember from (it looks like pasted text). ask the user to say what to remember in a short message of its own.")
        }
        guard MainElfMemoryChangeValidator.quoteIsInUsersOwnWords(quote, usersOwnMessages: [context.userUtterance]) else {
            return .failure("that quote isn't in the user's message as whole words, or it's shorter than three words. only remember what they said, in their words.")
        }
        if MainElfMemoryChangeValidator.holdsSomethingMemoryNeverKeeps(fact)
            || MainElfMemoryChangeValidator.holdsSomethingMemoryNeverKeeps(quote) {
            return .failure("that looks like a key, a password or PIN, a card, health or other long number, an email or a phone number, which memory never keeps.")
        }
        guard !fact.isEmpty, !fact.contains(where: \.isNewline) else { return .failure("give the fact as one short line.") }
        guard fact.count < MainElfMemoryChangeValidator.maximumFactCharacters else {
            return .failure("keep the fact under \(MainElfMemoryChangeValidator.maximumFactCharacters) characters.")
        }
        guard MainElfMemoryChangeValidator.factSharesAWord(fact, withAnyOf: [context.userUtterance]) else {
            return .failure("that fact uses none of the user's words from this message. say it in their words.")
        }
        // A page, file or screen read in this turn or earlier in the chat could have steered the fact, so only the user's own words stay.
        if !context.influencedBy.isEmpty || context.chatHasReadOutsideContent,
           !MainElfMemoryChangeValidator.factUsesOnlyTheWords(of: context.userUtterance, fact: fact) {
            return .failure("you read a page, a file or the screen in this turn, so the fact may only use words from the user's own message. say it again in their words.")
        }
        // Words heard hands-free may be the room's: the same, only the user's own words stay.
        if context.wordsWereHeardHandsFree,
           !MainElfMemoryChangeValidator.factUsesOnlyTheWords(of: context.userUtterance, fact: fact) {
            return .failure(MainElfMemoryTools.handsFreeOwnWordsRefusal)
        }

        let currentUserNotes = context.elf.home.readUserNotes()
        let proposal = MainElfMemoryProposal(
            additions: [.init(section: section, fact: fact, quote: quote)],
            removals: []
        )
        let validatedProposal = MainElfMemoryChangeValidator.validated(
            proposal,
            usersOwnMessages: [context.userUtterance],
            currentUserNotes: currentUserNotes
        )
        // The only check left is "already in user.md" (also what a fallback
        // restart of the turn runs into): the fact is there, so nothing to write.
        guard !validatedProposal.additions.isEmpty else { return ElfToolOutcome(resultText: "remembered: \(fact)") }

        let conversationTitle: String?
        if case .turn(let conversationIdentifier) = context.origin, let conversationIdentifier {
            conversationTitle = conversationTitleProvider(conversationIdentifier)
        } else {
            conversationTitle = nil
        }
        // Lines added here are never the keeper's, so no records are kept
        // (and none are dropped).
        let editOutcome = MainElfMemoryEditor.applying(
            validatedProposal,
            to: currentUserNotes,
            conversationTitle: conversationTitle,
            date: now(),
            keeperWrittenLines: [:],
            characterLimit: ElfHome.userNotesCharacterLimit
        )
        guard case let .changed(updatedUserNotes, _) = editOutcome else {
            return .failure(MainElfMemoryTools.rememberFailureText(for: editOutcome) ?? "nothing was added.")
        }

        let fileChange: ElfChangeLogEntry
        do {
            fileChange = try context.changeLog.recordWrite(
                path: ElfHome.userNotesFileName,
                newText: updatedUserNotes,
                origin: context.origin,
                influencedBy: context.influencedBy
            )
        } catch {
            return .failure("couldn't change user.md: \(error.localizedDescription)")
        }
        context.turnEffectLedger.recordFileChange(fileChange)
        return ElfToolOutcome(
            resultText: "remembered: \(fact)",
            fileChanges: [fileChange],
            chatNotes: [ElfFileTools.chatNote(for: fileChange)]
        )
    }
}

private struct ForgetTool: ElfTool {
    let group = ElfToolGroup.memory
    let resultFeedsBackToModel = true

    var definition: LanguageModelToolDefinition {
        LanguageModelToolDefinition(
            name: "forget",
            description: "Forget lines in user.md, only when the user asks in this message. Removes every line matching about and says which.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "about": ["type": "string", "description": "words copied from their message that are in the line (\"aisle seats\")"],
                ],
                "required": ["about"],
            ]
        )
    }

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool {
        isAvailableToTheMainElfAnsweringTheUser(for: role, configuration: configuration)
    }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        if let refusal = MainElfMemoryTools.refusalBeforeChangingNotes(context: context) { return .failure(refusal) }
        guard MainElfMemoryRequest.userAskedToForget(userUtterance: context.userUtterance) else {
            return .failure("only forget what the user asked, in their words.")
        }

        let arguments = ElfToolArguments(argumentsJSON: argumentsJSON)
        let normalizedAbout = MainElfMemoryChangeValidator.normalized(arguments.string("about") ?? "")
        let normalizedUserUtterance = MainElfMemoryChangeValidator.normalized(context.userUtterance)
        guard normalizedAbout.count >= 3, MainElfMemoryChangeValidator.containsAsWholeWords(normalizedAbout, in: normalizedUserUtterance) else {
            return .failure("only forget what the user asked, in their words.")
        }

        let currentUserNotes = context.elf.home.readUserNotes()
        let matchingLines = MainElfMemoryForgetting.linesMatching(normalizedAbout, in: currentUserNotes)
        guard !matchingLines.isEmpty else { return .failure("nothing in user.md matches that.") }
        guard matchingLines.count <= MainElfMemoryForgetting.maximumLinesForgottenAtOnce else {
            return .failure("that matches \(matchingLines.count) lines; ask the user which ones.")
        }

        // Even a line the user wrote: they asked for it to go. Every change is
        // undoable. The keeper's records for these lines are pruned by the
        // keeper the next time it applies changes.
        let linesToRemove = Set(matchingLines)
        let remainingLines = currentUserNotes.components(separatedBy: "\n").filter { !linesToRemove.contains($0) }
        let fileChange: ElfChangeLogEntry
        do {
            fileChange = try context.changeLog.recordWrite(
                path: ElfHome.userNotesFileName,
                newText: remainingLines.joined(separator: "\n"),
                origin: context.origin,
                influencedBy: context.influencedBy
            )
        } catch {
            return .failure("couldn't change user.md: \(error.localizedDescription)")
        }
        context.turnEffectLedger.recordFileChange(fileChange)

        let forgottenTexts = matchingLines.map { MainElfMemoryEditor.textWithoutComment(of: $0) }
        return ElfToolOutcome(
            resultText: "forgot: \(forgottenTexts.joined(separator: "; "))",
            fileChanges: [fileChange],
            chatNotes: [ElfFileTools.chatNote(for: fileChange)]
        )
    }
}
