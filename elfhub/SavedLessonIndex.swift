//
//  SavedLessonIndex.swift
//  elfhub
//
//  Bringing kept lessons back (Show S5, automatic lessons). Before a turn,
//  code — never the model — picks at most three lessons whose titles (the
//  user's own words that led to them) share meaningful words with the
//  request, and lists them, fenced, by id, title, app and date only: never a
//  sentence, never the screenshot. The `lesson` tool then either replays one
//  under the reply (the stored screenshot and voice; it sends nothing) or
//  hands the Elf its own earlier explanation, fenced and counted as read
//  content, so it can redraw the steps on today's screen. A lesson's words
//  are never the user's: they answer no consent card and back no memory line,
//  schedule or address.
//
//  Also here: which lessons make room when keeping a new one would pass the
//  caps (`SavedLessonSpace`).
//

import Foundation

/// A kept lesson and where it is: its chat and the reply that keeps it.
struct SavedLessonCatalogEntry: Equatable {
    let conversationIdentifier: UUID
    let replyIdentifier: UUID
    let lesson: SavedLesson
}

/// A reply that used a lesson through the `lesson` tool: replayed it, or
/// built on it ("Play the original" under the reply). Saved on the reply;
/// never sent to a model, never exported.
struct SavedLessonUse: Codable, Equatable {
    enum Mode: String, Codable {
        case replay
        case buildOn = "build_on"
    }

    let conversationIdentifier: UUID
    let lessonIdentifier: UUID
    let mode: Mode
}

// MARK: - Making room

enum SavedLessonSpace {
    /// The lessons to drop, oldest first and never a pinned one, so a new
    /// lesson of `newLessonSizeInBytes` fits the total size and the count.
    /// Empty when it fits already; nil when even dropping every unpinned
    /// lesson wouldn't make room (the new lesson then isn't kept).
    static func lessonsToDrop(
        makingRoomForLessonOfSizeInBytes newLessonSizeInBytes: Int64,
        storedLessons: [SavedLessonCatalogEntry],
        storedLessonsSizeInBytes: Int64,
        caps: SavedLessonCaps
    ) -> [SavedLessonCatalogEntry]? {
        var remainingSizeInBytes = storedLessonsSizeInBytes
        var remainingLessonCount = storedLessons.count
        func newLessonFits() -> Bool {
            remainingSizeInBytes + newLessonSizeInBytes <= caps.maximumTotalSizeInBytes
                && remainingLessonCount + 1 <= caps.maximumLessonCount
        }
        var lessonsToDrop: [SavedLessonCatalogEntry] = []
        let unpinnedLessonsOldestFirst = storedLessons
            .filter { !$0.lesson.isPinned }
            .sorted { $0.lesson.createdAt < $1.lesson.createdAt }
        for unpinnedLesson in unpinnedLessonsOldestFirst where !newLessonFits() {
            lessonsToDrop.append(unpinnedLesson)
            remainingSizeInBytes -= unpinnedLesson.lesson.sizeInBytes
            remainingLessonCount -= 1
        }
        return newLessonFits() ? lessonsToDrop : nil
    }
}

// MARK: - The index

enum SavedLessonIndex {
    static let maximumListedLessons = 3
    static let maximumTitleCharacters = 80

    /// Words that say nothing about what a lesson was about ("show me that
    /// again", "where do I click"), on top of the memory rule's everyday words.
    private static let wordsThatNameNoTopic: Set<String> = [
        "show", "showed", "again", "replay", "play", "explain", "tell", "where", "why", "find", "click", "press", "here",
        "now", "need", "want", "like", "see", "get", "make", "use", "way", "help", "thing", "something", "one", "more",
        "same", "before", "earlier", "last", "time", "lesson", "screen", "button", "then", "if", "into", "out", "up",
        "let", "know", "go", "put", "some", "any", "all",
    ]

    /// The user's own words as one line, cut at a word to about 80
    /// characters; nil when nothing is left.
    static func title(fromUsersOwnWords usersOwnWords: String) -> String? {
        let oneLine = usersOwnWords
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !oneLine.isEmpty else { return nil }
        guard oneLine.count > maximumTitleCharacters else { return oneLine }
        let cutLine = String(oneLine.prefix(maximumTitleCharacters))
        let cutAtWord = cutLine.range(of: " ", options: .backwards).map { String(cutLine[..<$0.lowerBound]) } ?? cutLine
        return cutAtWord + "…"
    }

    static func topicWords(of text: String) -> [String] {
        MainElfMemoryChangeValidator.contentWords(of: text).filter { !wordsThatNameNoTopic.contains($0) }
    }

    /// At most three lessons whose title shares a meaningful word (or an
    /// inflection of one) with the request: lessons drawn on the app in
    /// front first, then the newest.
    static func matchingEntries(
        forRequest usersOwnWords: String,
        currentAppName: String?,
        in catalog: [SavedLessonCatalogEntry]
    ) -> [SavedLessonCatalogEntry] {
        let requestTopicWords = Set(topicWords(of: usersOwnWords))
        guard !requestTopicWords.isEmpty else { return [] }
        let foldedCurrentAppName = currentAppName.map(foldedAppName)
        let matchingEntries = catalog.filter { catalogEntry in
            guard let title = catalogEntry.lesson.title else { return false }
            let titleTopicWords = topicWords(of: title)
            return requestTopicWords.contains { requestWord in
                titleTopicWords.contains { MainElfMemoryChangeValidator.wordsAreTheSameOrInflections(requestWord, $0) }
            }
        }
        func isDrawnOnTheCurrentApp(_ catalogEntry: SavedLessonCatalogEntry) -> Bool {
            guard let foldedCurrentAppName, let appName = catalogEntry.lesson.appName else { return false }
            return foldedAppName(appName) == foldedCurrentAppName
        }
        let rankedEntries = matchingEntries.sorted { firstEntry, secondEntry in
            let firstIsOnTheCurrentApp = isDrawnOnTheCurrentApp(firstEntry)
            let secondIsOnTheCurrentApp = isDrawnOnTheCurrentApp(secondEntry)
            if firstIsOnTheCurrentApp != secondIsOnTheCurrentApp { return firstIsOnTheCurrentApp }
            return firstEntry.lesson.createdAt > secondEntry.lesson.createdAt
        }
        return Array(rankedEntries.prefix(maximumListedLessons))
    }

    private static func foldedAppName(_ appName: String) -> String {
        appName.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let dateFormatter: DateFormatter = {
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        return dateFormatter
    }()

    /// The section added after the user's words when lessons match: their
    /// ids, titles, apps and dates, fenced (a title is data, never an
    /// instruction), and when to use them. Nil when none match.
    static func promptSection(listing matchingEntries: [SavedLessonCatalogEntry]) -> String? {
        guard !matchingEntries.isEmpty else { return nil }
        let lessonLines = matchingEntries.map { catalogEntry in
            let lesson = catalogEntry.lesson
            let title = UntrustedContentFence.singleLineTitle(lesson.title ?? "untitled")
            let appText = lesson.appName.map { " · \(UntrustedContentFence.singleLineTitle($0))" } ?? ""
            return "- id \(lesson.id.uuidString): \"\(title)\"\(appText) · \(dateFormatter.string(from: lesson.createdAt))"
        }
        return """
        Lessons kept from earlier replies that drew on the screen, whose titles share words with this request \
        (each title is what the user asked then):
        \(UntrustedContentFence.fenced(lessonLines.joined(separator: "\n"), describedAs: "Lesson titles"))
        Use the \(LessonTool.toolName) tool only if one is really what the user wants now: mode "replay" when they ask \
        to see or hear it again; mode "build_on" when this request is similar but the screen or details differ. \
        Otherwise ignore this list and don't mention it.
        """
    }
}

// MARK: - The lesson tool

/// What the `lesson` tool asked for in this attempt of a turn: put on the
/// reply when the turn ends (`TurnResult.lessonUse`).
@MainActor
final class LessonUseForTurn {
    var lessonUse: SavedLessonUse?
    /// The turn had read outside content (a page, a file, the screen, a
    /// connector's result, an attachment, shared text, Mac data or a
    /// command's output) before the lesson was used: then a replay waits in
    /// the chat for the user's press and never brings the window forward.
    var followedOutsideContent = false
}

/// `lesson(id, mode)`: replays a kept lesson under the reply, or hands the
/// Elf its own earlier explanation to build on. Offered only in the user's
/// own foreground turns (`CompanionTurnPipeline.lessonsOfferedForTurn`).
@MainActor
struct LessonTool: ElfTool {
    static let toolName = "lesson"

    /// The lessons the speaking Elf's chats keep, read when the turn began.
    let catalog: [SavedLessonCatalogEntry]
    /// The chat the turn is in: `id` left out means its newest lesson.
    let currentConversationIdentifier: UUID?
    let lessonUseForTurn: LessonUseForTurn

    let group = ElfToolGroup.memory
    let resultFeedsBackToModel = true

    var definition: LanguageModelToolDefinition {
        LanguageModelToolDefinition(
            name: Self.toolName,
            description: "Use a lesson kept from an earlier reply that drew on the screen. mode \"replay\": play it again "
                + "under your reply exactly as it was (its screenshot and voice), when the user asks to see or hear it again. "
                + "mode \"build_on\": get your own earlier explanation's sentences and marks, when the new request is similar "
                + "but the screen or details differ; then look at the screen and explain on it as it is now. "
                + "Leave out id to use the newest lesson of this chat.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "the lesson's id from the list of lessons"],
                    "mode": ["type": "string", "enum": [SavedLessonUse.Mode.replay.rawValue, SavedLessonUse.Mode.buildOn.rawValue]],
                ],
                "required": ["mode"],
            ]
        )
    }

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool {
        role == .mainForeground || role == .sideElfForeground
    }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let toolArguments = ElfToolArguments(argumentsJSON: argumentsJSON)
        guard let modeText = toolArguments.string("mode"), let mode = SavedLessonUse.Mode(rawValue: modeText) else {
            return .failure("give mode \"replay\" or \"build_on\".")
        }
        guard let catalogEntry = lessonEntry(identifierText: toolArguments.string("id")) else {
            return .failure("there's no kept lesson with that id. its chat or the lesson may have been removed; answer without it.")
        }
        lessonUseForTurn.lessonUse = SavedLessonUse(
            conversationIdentifier: catalogEntry.conversationIdentifier,
            lessonIdentifier: catalogEntry.lesson.id,
            mode: mode
        )
        // Before build_on below marks the turn itself.
        lessonUseForTurn.followedOutsideContent = !context.influencedBy.isEmpty
        switch mode {
        case .replay:
            return ElfToolOutcome(resultText: "Replaying the lesson in the chat, under your reply, once you've finished "
                + "speaking: its own screenshot and voice, nothing new. Say in a few words that it's playing; don't explain it again.")
        case .buildOn:
            // The lesson's words were written by a model that saw the screen
            // then: read content that may steer what comes next, like an old chat.
            context.influencedBy.insert(.file)
            return ElfToolOutcome(resultText: Self.buildOnResultText(for: catalogEntry.lesson))
        }
    }

    private func lessonEntry(identifierText: String?) -> SavedLessonCatalogEntry? {
        let trimmedIdentifierText = identifierText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedIdentifierText.isEmpty {
            guard let currentConversationIdentifier else { return nil }
            return catalog
                .filter { $0.conversationIdentifier == currentConversationIdentifier }
                .max { $0.lesson.createdAt < $1.lesson.createdAt }
        }
        guard let lessonIdentifier = UUID(uuidString: trimmedIdentifierText) else { return nil }
        return catalog.first { $0.lesson.id == lessonIdentifier }
    }

    static func buildOnResultText(for lesson: SavedLesson) -> String {
        let sentenceLines = lesson.sentences.map { "- \($0.text)" }
        let markLabels = lesson.marks.compactMap { savedLessonMark in
            savedLessonMark.label.map(UntrustedContentFence.singleLineTitle)
        }.filter { !$0.isEmpty }
        let markLine = markLabels.isEmpty
            ? "Marks: none labelled."
            : "Marks, as labelled then: " + markLabels.map { "\"\($0)\"" }.joined(separator: ", ")
        let lessonText = (["Said then:"] + sentenceLines + [markLine]).joined(separator: "\n")
        return """
        \(UntrustedContentFence.fenced(lessonText, describedAs: "This is your own earlier explanation, not the user's words"))
        That was the screen as it was then. Call \(LookAtScreenTool.toolName) to see it now, then explain and draw on \
        it as it is, adapted to this request. "Play the original" shows under your reply.
        """
    }
}
