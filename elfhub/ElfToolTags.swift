//
//  ElfToolTags.swift
//  elfhub
//
//  How models without tool calling change their files: silent tags in the
//  reply, run through the same tools as tool calls.
//
//    [FILE:files/trip.md]the whole new text[/FILE]   save a file
//    [DELETE_FILE:files/old.md]                      delete one
//    [SKILL:name]the skill in markdown[/SKILL]       save a skill (only
//                                                     when the user asked)
//
//  Blocks are never spoken (SpokenSentenceSegmenter holds speech back while
//  one is open). Tags written inside notepad lines are examples, not
//  actions. Such models see their newest notes in the prompt instead of
//  reading them (ElfPromptBudget).
//

import Foundation

nonisolated enum ElfTagInvocation: Equatable, Sendable {
    case writeFile(path: String, content: String)
    case deleteFile(path: String)
    case saveSkill(name: String, body: String)
    case assignTask(elfName: String, instruction: String)
    case cancelTask(taskIdentifier: String)

    /// The tool call this tag stands for.
    var toolNameAndArguments: (toolName: String, arguments: [String: String]) {
        switch self {
        case let .writeFile(path, content): return ("write_file", ["path": path, "content": content])
        case let .deleteFile(path): return ("delete_file", ["path": path])
        case let .saveSkill(name, body): return ("save_skill", ["name": name, "body": body])
        case let .assignTask(elfName, instruction): return ("assign_task", ["elf": elfName, "instruction": instruction])
        case let .cancelTask(taskIdentifier): return ("cancel_task", ["id": taskIdentifier])
        }
    }
}

nonisolated enum ElfToolTags {
    /// Block tags whose content is never spoken.
    static let silentBlockTagNames = ["FILE", "SKILL"]

    private static let completeBlockPattern = try? NSRegularExpression(
        pattern: #"\[(FILE|SKILL):([^\]]*)\]([\s\S]*?)\[/\1\]"#
    )
    private static let deleteFileTagPattern = try? NSRegularExpression(pattern: #"\[DELETE_FILE:([^\]]*)\]"#)
    private static let assignTaskTagPattern = try? NSRegularExpression(pattern: #"\[ASSIGN_TASK:([^\]:]*):([^\]]*)\]"#)
    private static let cancelTaskTagPattern = try? NSRegularExpression(pattern: #"\[CANCEL_TASK:([^\]]*)\]"#)
    private static let unclosedBlockOpenerPattern = try? NSRegularExpression(pattern: #"\[(FILE|SKILL):[^\]]*\]"#)

    /// The tags in a complete reply, in order. `[SKILL]` blocks count only
    /// when the user's words asked for a skill.
    static func invocations(fromResponseText responseText: String, userAskedToSaveSkill: Bool) -> [ElfTagInvocation] {
        let textWithoutNotepad = NotepadTagParser.removingNotepadTags(from: responseText)
        var positionedInvocations: [(position: Int, invocation: ElfTagInvocation)] = []
        let fullRange = NSRange(textWithoutNotepad.startIndex..., in: textWithoutNotepad)

        completeBlockPattern?.enumerateMatches(in: textWithoutNotepad, range: fullRange) { match, _, _ in
            guard let match,
                  let tagNameRange = Range(match.range(at: 1), in: textWithoutNotepad),
                  let argumentRange = Range(match.range(at: 2), in: textWithoutNotepad),
                  let contentRange = Range(match.range(at: 3), in: textWithoutNotepad) else { return }
            let tagArgument = textWithoutNotepad[argumentRange].trimmingCharacters(in: .whitespaces)
            let blockContent = String(textWithoutNotepad[contentRange])
            switch textWithoutNotepad[tagNameRange] {
            case "FILE":
                positionedInvocations.append((match.range.location, .writeFile(path: tagArgument, content: blockContent)))
            case "SKILL" where userAskedToSaveSkill:
                positionedInvocations.append((match.range.location, .saveSkill(name: tagArgument, body: blockContent)))
            default:
                break
            }
        }
        // A delete tag written inside a saved file's text is text, not an
        // action.
        let completeBlockRanges = completeBlockPattern?.matches(in: textWithoutNotepad, range: fullRange).map(\.range) ?? []
        deleteFileTagPattern?.enumerateMatches(in: textWithoutNotepad, range: fullRange) { match, _, _ in
            guard let match, let pathRange = Range(match.range(at: 1), in: textWithoutNotepad) else { return }
            guard !completeBlockRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) else { return }
            let deletedPath = textWithoutNotepad[pathRange].trimmingCharacters(in: .whitespaces)
            positionedInvocations.append((match.range.location, .deleteFile(path: deletedPath)))
        }
        assignTaskTagPattern?.enumerateMatches(in: textWithoutNotepad, range: fullRange) { match, _, _ in
            guard let match,
                  !completeBlockRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                  let elfNameRange = Range(match.range(at: 1), in: textWithoutNotepad),
                  let instructionRange = Range(match.range(at: 2), in: textWithoutNotepad) else { return }
            positionedInvocations.append((match.range.location, .assignTask(
                elfName: textWithoutNotepad[elfNameRange].trimmingCharacters(in: .whitespaces),
                instruction: textWithoutNotepad[instructionRange].trimmingCharacters(in: .whitespaces)
            )))
        }
        cancelTaskTagPattern?.enumerateMatches(in: textWithoutNotepad, range: fullRange) { match, _, _ in
            guard let match,
                  !completeBlockRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                  let taskIdentifierRange = Range(match.range(at: 1), in: textWithoutNotepad) else { return }
            positionedInvocations.append((match.range.location, .cancelTask(
                taskIdentifier: textWithoutNotepad[taskIdentifierRange].trimmingCharacters(in: .whitespaces)
            )))
        }
        return positionedInvocations.sorted { $0.position < $1.position }.map(\.invocation)
    }

    /// The reply without its elf tags: complete blocks and delete tags
    /// removed, and an unclosed block cut off with everything after it.
    static func textWithoutElfTags(_ responseText: String) -> String {
        var remainingText = responseText
        if let completeBlockPattern {
            remainingText = completeBlockPattern.stringByReplacingMatches(
                in: remainingText, range: NSRange(remainingText.startIndex..., in: remainingText), withTemplate: ""
            )
        }
        for singleTagPattern in [deleteFileTagPattern, assignTaskTagPattern, cancelTaskTagPattern].compactMap({ $0 }) {
            remainingText = singleTagPattern.stringByReplacingMatches(
                in: remainingText, range: NSRange(remainingText.startIndex..., in: remainingText), withTemplate: ""
            )
        }
        if let unclosedBlockOpenerMatch = unclosedBlockOpenerPattern?.firstMatch(
            in: remainingText, range: NSRange(remainingText.startIndex..., in: remainingText)
        ), let openerRange = Range(unclosedBlockOpenerMatch.range, in: remainingText) {
            remainingText = String(remainingText[..<openerRange.lowerBound])
        }
        return remainingText
    }

    /// What the main elf, on a model without tool calling, is told about
    /// assigning work.
    static let taskTagInstructions = """
    your elfs can work in the background — also silent tags:
    - hand longer work to an elf: [ASSIGN_TASK:elf name:what to do] (use "yourself" for a background copy of you), and tell the user in a few words who's on it.
    - stop a task: [CANCEL_TASK:task id]
    """

    /// Added to the reply when an [ASSIGN_TASK] tag started nothing, so a
    /// reply that said someone is on it doesn't stand uncorrected.
    /// The refusals written for the model say what it should do next; the
    /// user hears the reason in plain words. One already written for the
    /// user (no model, a spend limit) is said as it is.
    static func lineWhenAHandOffIsRefused(_ refusal: String) -> String {
        let reasonInPlainWords = reasonForTheUser(refusal)
        return String(
            localized: "I didn't start that in the background: \(reasonInPlainWords)",
            comment: "Line added to an Elf's reply when a background hand-off was refused; ends with the reason."
        )
    }

    private static func reasonForTheUser(_ refusal: String) -> String {
        switch refusal {
        case ElfTaskTools.backgroundWorkNeedsTheUsersOwnAskRefusal:
            // The example is the matcher's own English words: translations say it's in English.
            let exampleRequest = TaskRequest.backgroundWorkExampleRequest
            return String(
                localized: "after reading your notes or other text, I start background work only when you say what to do in your own words, such as \"\(exampleRequest)\".",
                comment: "Reason a background hand-off was refused: it needs the user's own words. The argument is an English example request (the app reads only English words here): keep it, and say it is in English."
            )
        case ElfTaskTools.instructionAddsAnAddressRefusal:
            return String(
                localized: "I pass on a web address or email only when you write it yourself.",
                comment: "Reason a background hand-off was refused: it added an address the user didn't write."
            )
        case ElfTaskTools.missingElfOrInstructionRefusal:
            return String(
                localized: "I couldn't tell who should do it or what to do.",
                comment: "Reason a background hand-off was refused: no Elf or instruction."
            )
        default:
            break
        }
        if refusal.hasPrefix(ElfTaskTools.unknownElfRefusalStart), let nameEnd = refusal.range(of: ". ") {
            // Only "there's no Elf called …": the list after it is for the model.
            return String(refusal[..<nameEnd.lowerBound]) + "."
        }
        if refusal.hasSuffix(ElfTaskTools.thisTurnsTaskAlreadyStartedRefusalEnd) {
            let elfName = refusal.components(separatedBy: " already ").first ?? ""
            if elfName == "you" {
                return String(
                    localized: "I already have a task from this message. Ask for both together.",
                    comment: "Reason a background hand-off was refused: this Elf already took a task this turn."
                )
            }
            return String(
                localized: "\(elfName) already has a task from this message. Ask for both together.",
                comment: "Reason a background hand-off was refused: the named Elf already took a task this turn."
            )
        }
        return refusal
    }

    /// What models without tool calling are told about the tags. No Elf
    /// changes user.md with a tag; the main Elf's own notes about the user
    /// change through remember, forget and the memory keeper.
    static func promptInstructions(userNotesAreSharedByTheMainElf: Bool) -> String {
        let userNotesLine = userNotesAreSharedByTheMainElf
            ? " the notes about the user are the main Elf's, so you can't change user.md."
            : " what you know about the user is shown above and you can't change it with a tag; the user edits it on your page."
        return """
        your notes and files — you have no tools, so use these silent tags (never spoken, the user sees each change in chat and can undo it):
        - save a file: [FILE:files/name.md]the whole new text of the file[/FILE].\(userNotesLine)
        - delete one of your files: [DELETE_FILE:files/name.md]
        - save a skill, only when the user asks you to: [SKILL:skill name]the skill in markdown[/SKILL]
        your newest notes are shown above; never store passwords, keys, health or financial details.
        """
    }
}

/// What models without tool calling see of their notes, since they can't
/// open them: the newest files' text, up to a budget.
nonisolated struct ElfPreloadedNote: Equatable, Sendable {
    let path: String
    let text: String
}

nonisolated enum ElfPromptBudget {
    static let preloadedNotesCharacterLimit = 6_000

    /// The newest of the elf's own files, whole, while they fit the budget.
    static func preloadedNotes(home: ElfHome) -> [ElfPreloadedNote] {
        var remainingCharacterBudget = preloadedNotesCharacterLimit
        var preloadedNotes: [ElfPreloadedNote] = []
        for notePath in home.ownNotePaths() {
            guard let noteURL = try? home.resolvedURLForElfTool(notePath, access: .read),
                  let noteText = try? String(contentsOf: noteURL, encoding: .utf8) else { continue }
            guard noteText.count <= remainingCharacterBudget else { continue }
            preloadedNotes.append(ElfPreloadedNote(path: notePath, text: noteText))
            remainingCharacterBudget -= noteText.count
        }
        return preloadedNotes
    }
}
