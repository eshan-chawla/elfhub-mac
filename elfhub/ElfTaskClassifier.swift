//
//  ElfTaskClassifier.swift
//  elfhub
//
//  When the user calls a side elf by name, what kind of request it is:
//
//    quick   answer now, in the foreground (and point if it helps)
//    long    say "on it" and do it in the background as a task
//    screen  take the screen and do it there
//
//  Clear phrases decide on their own; anything else is one small model call
//  asked for {"kind": "quick|long|screen"} with about a second to answer.
//  A timeout, an error or an answer that can't be read counts as quick —
//  the user gets an answer either way.
//

import Foundation

nonisolated enum ElfTaskKind: String, Equatable, Sendable {
    case quick
    case long
    case screen
}

enum ElfTaskClassifier {
    /// How long the model gets to answer before the request counts as quick.
    static let defaultModelAnswerTimeoutInSeconds: Double = 1.2

    /// Long work, when the request starts with it ("research …", "can you
    /// draft …") — not when it's a word in a question ("explain this draft").
    private static let longWorkLeadingPhrases = [
        "research", "look into", "write up", "draft", "find out", "dig into", "put together", "compile", "write",
    ]
    private static let politeOpenings = ["please", "can you", "could you", "would you", "will you", "i need you to", "go"]
    private static let screenWorkPhrases = [
        "do it", "click", "go to", "fill in", "fill out", "on my screen", "open the", "type it", "press",
    ]
    /// Work that needs the web, anywhere in the request (a question too:
    /// "what's the latest news on …?"), unless it's about something on
    /// screen, the user's own things, an app, or how to do something. The
    /// web is used only in background tasks. Bare "search" and "latest" are
    /// left to the model: "search my mail", "what's my latest task?".
    private static let webWorkPhrases = ["look up", "find out", "research", "latest news"]
    /// Words before an app's name: "inside Xcode", "using Numbers". Any
    /// capitalised word after these counts as an app.
    private static let wordsBeforeAnAppName: Set<String> = ["inside", "using"]
    /// "in" and "with" are followed by places and people as often ("in
    /// Paris", "with Alex"), so after them only a well-known app's name counts.
    private static let wordsBeforeAKnownAppName: Set<String> = ["in", "with"]
    private static let wellKnownAppNames: Set<String> = [
        "excel", "numbers", "pages", "keynote", "word", "powerpoint", "outlook", "safari", "chrome", "firefox", "finder", "mail",
        "notes", "reminders", "calendar", "messages", "photos", "preview", "music", "xcode", "terminal", "figma", "slack",
        "notion", "obsidian", "photoshop", "illustrator", "lightroom", "sheets", "docs", "slides", "gmail", "teams", "zoom",
        "spotify", "vscode", "discord", "trello", "jira", "airtable", "canva", "elfhub",
    ]
    private static let quickQuestionPhrases = [
        "what's this", "what is this", "what's that", "what is that", "explain", "what does", "where is", "where's",
    ]
    /// Words that point at the screen: a request with them needs the
    /// screenshot, so it's never sent to the background by a shortcut.
    private static let screenPointingWords: Set<String> = ["this", "that", "these", "those", "here"]

    /// The kind decided by clear phrases alone, or nil when a model should
    /// decide. Quick questions and schedules come first; long work only when
    /// the request starts with it, says "in the background" or needs the web,
    /// and isn't about something on screen.
    static func shortcutKind(for requestText: String) -> ElfTaskKind? {
        let requestWords = UtteranceWords.words(in: requestText)
        func containsPhrase(_ phrase: String) -> Bool {
            UtteranceWords.firstIndex(ofPhrase: phrase, in: requestWords) != nil
        }
        if quickQuestionPhrases.contains(where: containsPhrase) { return .quick }
        // A reminder or a repeat is made by the schedule tool, which only a
        // foreground turn has; as a background task it would have no way in.
        if ElfScheduleRequest.asksForAScheduleOutright(requestText) { return .quick }
        if containsPhrase("in the background") { return .long }
        let pointsAtTheScreen = requestWords.contains { screenPointingWords.contains($0) }
        let isAQuestion = requestText.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
        if !pointsAtTheScreen, !isAQuestion, startsWithLongWork(requestWords) { return .long }
        let asksForScreenWork = screenWorkPhrases.contains(where: containsPhrase)
        if !pointsAtTheScreen, !asksForScreenWork, !isAboutTheUsersThingsAnAppOrHowTo(requestText, requestWords: requestWords),
           webWorkPhrases.contains(where: containsPhrase) {
            return .long
        }
        if asksForScreenWork { return .screen }
        return nil
    }

    /// "my …" (their mail, their notes), an app ("in Excel", "using
    /// Numbers"), or a "how do I …" question: the
    /// web words then aren't a sign of the web.
    private static func isAboutTheUsersThingsAnAppOrHowTo(_ requestText: String, requestWords: [String]) -> Bool {
        if requestWords.contains("my") { return true }
        if ["how do i", "how can i", "how to"].contains(where: { requestWords.starts(with: UtteranceWords.words(in: $0)) }) { return true }
        let typedWords = requestText.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        for (wordIndex, typedWord) in typedWords.enumerated().dropFirst() {
            let previousWord = typedWords[wordIndex - 1].lowercased()
            if wordsBeforeAnAppName.contains(previousWord), typedWord.first?.isUppercase == true { return true }
            let bareWord = typedWord.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if wordsBeforeAKnownAppName.contains(previousWord), wellKnownAppNames.contains(bareWord) { return true }
        }
        return false
    }

    private static func startsWithLongWork(_ requestWords: [String]) -> Bool {
        var remainingWords = requestWords[...]
        var droppedAnOpening = true
        while droppedAnOpening {
            droppedAnOpening = false
            for politeOpening in politeOpenings {
                let openingWords = UtteranceWords.words(in: politeOpening)
                if remainingWords.starts(with: openingWords) {
                    remainingWords = remainingWords.dropFirst(openingWords.count)
                    droppedAnOpening = true
                }
            }
        }
        return longWorkLeadingPhrases.contains { remainingWords.starts(with: UtteranceWords.words(in: $0)) }
    }

    /// The kind in a model's answer, read leniently; quick when unclear.
    static func kind(fromModelAnswer modelAnswer: String) -> ElfTaskKind {
        let loweredAnswer = modelAnswer.lowercased()
        if let kindRange = loweredAnswer.range(of: #""kind"\s*:\s*"(quick|long|screen)""#, options: .regularExpression) {
            let kindText = loweredAnswer[kindRange]
            if kindText.contains("long") { return .long }
            if kindText.contains("screen") { return .screen }
            return .quick
        }
        return .quick
    }

    static let classificationInstruction = """
    you sort requests for an assistant. reply with only json: {"kind": "quick"} if it can be answered right away in a sentence or two (a question, an explanation, pointing at something), {"kind": "long"} if it needs research, writing or several steps that take a while, or needs the web (looking something up, the latest news, prices, anything it may not know), or {"kind": "screen"} if the user wants something done on their screen (clicking, typing, filling in).
    """

    /// Finishes (with no answer) when the classifier's time is up.
    @concurrent
    nonisolated private static func classifierTimeLimitPassed(timeoutInSeconds: Double) async -> ElfTaskKind? {
        try? await Task.sleep(nanoseconds: UInt64(timeoutInSeconds * 1_000_000_000))
        return nil
    }

    /// Shortcuts first, else one small model call with a short time limit.
    static func classify(
        requestText: String,
        languageModelProvider: LanguageModelProvider,
        modelAnswerTimeoutInSeconds: Double = defaultModelAnswerTimeoutInSeconds
    ) async -> ElfTaskKind {
        if let shortcutKind = shortcutKind(for: requestText) { return shortcutKind }
        var classificationRequestBeingBuilt = LanguageModelRequest(
            systemPrompt: classificationInstruction,
            userText: requestText,
            maxOutputTokens: 64,
            reasoningEffort: .low
        )
        classificationRequestBeingBuilt.usageCategory = .other
        // A constant, so the task below can use it.
        let classificationRequest = classificationRequestBeingBuilt
        return await withTaskGroup(of: ElfTaskKind?.self) { taskGroup in
            taskGroup.addTask { @MainActor in
                guard let classificationResponse = try? await languageModelProvider.streamResponse(classificationRequest, onStreamEvent: { _ in }) else {
                    return .quick
                }
                return kind(fromModelAnswer: classificationResponse.text)
            }
            // The time limit runs off the main thread, so a busy main thread
            // can't let a slow answer win the race.
            taskGroup.addTask { await classifierTimeLimitPassed(timeoutInSeconds: modelAnswerTimeoutInSeconds) }
            let firstResult = await taskGroup.next() ?? nil
            taskGroup.cancelAll()
            return firstResult ?? .quick
        }
    }
}
