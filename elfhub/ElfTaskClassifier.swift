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
//  When that elf has a session from the same chat that ended in the last
//  day, the call also gets its title and answers "continues": true|false —
//  long work that follows on from it continues that session instead of
//  starting a new one. No answer in time means a new session.
//

import Foundation

nonisolated enum ElfTaskKind: String, Equatable, Sendable {
    case quick
    case long
    case screen
}

/// What a request to a side elf is, and whether long work continues the
/// elf's recent session.
nonisolated struct ElfTaskClassification: Equatable, Sendable {
    let kind: ElfTaskKind
    let continuesRecentSession: Bool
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
    /// Paris", "with Alex"), so after them only a well-known app's name
    /// counts, typed with a capital ("in Mail", never "in mail order").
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
            if wordsBeforeAKnownAppName.contains(previousWord), typedWord.first?.isUppercase == true, wellKnownAppNames.contains(bareWord) {
                return true
            }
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

    /// Whether a model's answer says the request follows on from the recent
    /// session; false when it doesn't say so plainly.
    static func continuesRecentSession(fromModelAnswer modelAnswer: String) -> Bool {
        modelAnswer.lowercased().range(of: #""continues"\s*:\s*true"#, options: .regularExpression) != nil
    }

    /// How long after a session ended a request to its elf may continue it.
    static let recentSessionLifetimeInSeconds: TimeInterval = 24 * 3_600

    /// The side elf's session a long request may continue: its own, from the
    /// same chat, finished in the last 24 hours (the most recently active),
    /// started in that chat by the user's request to this elf — never a
    /// schedule's run or work the main elf handed over (those report into
    /// the chat but aren't the side elf's conversation), nor a kit repair.
    /// Nil without a chat.
    nonisolated static func recentSessionToContinue(
        forElfIdentifier elfIdentifier: String,
        originConversationIdentifier: UUID?,
        among allTasks: [ElfTask],
        now: Date
    ) -> ElfTask? {
        guard let originConversationIdentifier else { return nil }
        return allTasks
            .filter { elfTask in
                elfTask.elfIdentifier == elfIdentifier
                    && elfTask.originConversationIdentifier == originConversationIdentifier
                    && elfTask.status.isFinished
                    && elfTask.kitRepairCommand == nil
                    && elfTask.origin == .chat
                    && !elfTask.wasAssignedByMainElf
                    && now.timeIntervalSince(elfTask.lastActivityAt) <= recentSessionLifetimeInSeconds
            }
            .max { $0.lastActivityAt < $1.lastActivityAt }
    }

    /// How the recent session's title is described inside its fence (it may
    /// have come from outside content).
    static let recentSessionTitleDescription = "the title of the work this assistant finished recently in this chat"

    static let followUpInstruction = """
     also say whether the request follows on from the recent work named below (more of it, a change to it, a question about what it found): add "continues": true, or "continues": false for anything else. reply like {"kind": "long", "continues": true}.
    """

    static let classificationInstruction = """
    you sort requests for an assistant. reply with only json: {"kind": "quick"} if it can be answered right away in a sentence or two (a question, an explanation, pointing at something), {"kind": "long"} if it needs research, writing or several steps that take a while, or needs the web (looking something up, the latest news, prices, anything it may not know), or {"kind": "screen"} if the user wants something done on their screen (clicking, typing, filling in).
    """

    /// Finishes (with no answer) when the classifier's time is up.
    @concurrent
    nonisolated private static func classifierTimeLimitPassed(timeoutInSeconds: Double) async -> String? {
        try? await Task.sleep(nanoseconds: UInt64(timeoutInSeconds * 1_000_000_000))
        return nil
    }

    /// Shortcuts first, else one small model call with a short time limit.
    static func classify(
        requestText: String,
        languageModelProvider: LanguageModelProvider,
        modelAnswerTimeoutInSeconds: Double = defaultModelAnswerTimeoutInSeconds
    ) async -> ElfTaskKind {
        await classifyConsideringARecentSession(
            requestText: requestText,
            languageModelProvider: languageModelProvider,
            recentSessionTitle: nil,
            modelAnswerTimeoutInSeconds: modelAnswerTimeoutInSeconds
        ).kind
    }

    /// A shortcut decides alone, with no model call, when there's no session
    /// to follow or when the work isn't long; nil when the model must be asked.
    /// The side-Elf route checks it before it even makes the classifier's model.
    static func classificationDecidedByAShortcutAlone(requestText: String, recentSessionTitle: String?) -> ElfTaskClassification? {
        guard let shortcutKind = shortcutKind(for: requestText), recentSessionTitle == nil || shortcutKind != .long else { return nil }
        return ElfTaskClassification(kind: shortcutKind, continuesRecentSession: false)
    }

    /// As `classify`, and with a recent session's title, whether long work
    /// continues it. A shortcut's kind stands; with a recent session the
    /// model is still asked whether a long request follows on (one call,
    /// both answers). Only long work continues; a timeout, an error or an
    /// unclear answer means a new session.
    static func classifyConsideringARecentSession(
        requestText: String,
        languageModelProvider: LanguageModelProvider,
        recentSessionTitle: String?,
        modelAnswerTimeoutInSeconds: Double = defaultModelAnswerTimeoutInSeconds
    ) async -> ElfTaskClassification {
        if let decidedClassification = classificationDecidedByAShortcutAlone(requestText: requestText, recentSessionTitle: recentSessionTitle) {
            return decidedClassification
        }
        let shortcutKind = shortcutKind(for: requestText)
        let answer = await modelAnswer(
            requestText: requestText,
            recentSessionTitle: recentSessionTitle,
            languageModelProvider: languageModelProvider,
            modelAnswerTimeoutInSeconds: modelAnswerTimeoutInSeconds
        )
        let requestKind = shortcutKind ?? answer.map(kind(fromModelAnswer:)) ?? .quick
        let continuesRecentSession = requestKind == .long
            && recentSessionTitle != nil
            && (answer.map(continuesRecentSession(fromModelAnswer:)) ?? false)
        return ElfTaskClassification(kind: requestKind, continuesRecentSession: continuesRecentSession)
    }

    /// One small model call with a short time limit: its whole answer, or
    /// nil when it didn't come in time or failed.
    private static func modelAnswer(
        requestText: String,
        recentSessionTitle: String?,
        languageModelProvider: LanguageModelProvider,
        modelAnswerTimeoutInSeconds: Double
    ) async -> String? {
        var userText = requestText
        var systemPrompt = classificationInstruction
        if let recentSessionTitle {
            systemPrompt += followUpInstruction
            userText = "request: " + requestText + "\n\n"
                + UntrustedContentFence.fenced(UntrustedContentFence.singleLineTitle(recentSessionTitle), describedAs: recentSessionTitleDescription)
        }
        var classificationRequestBeingBuilt = LanguageModelRequest(
            systemPrompt: systemPrompt,
            userText: userText,
            maxOutputTokens: 64,
            reasoningEffort: .low
        )
        classificationRequestBeingBuilt.usageCategory = .other
        // A constant, so the task below can use it.
        let classificationRequest = classificationRequestBeingBuilt
        return await withTaskGroup(of: String?.self) { taskGroup in
            taskGroup.addTask { @MainActor in
                try? await languageModelProvider.streamResponse(classificationRequest, onStreamEvent: { _ in }).text
            }
            // The time limit runs off the main thread, so a busy main thread
            // can't let a slow answer win the race.
            taskGroup.addTask { await classifierTimeLimitPassed(timeoutInSeconds: modelAnswerTimeoutInSeconds) }
            let firstResult = await taskGroup.next() ?? nil
            taskGroup.cancelAll()
            return firstResult
        }
    }
}
