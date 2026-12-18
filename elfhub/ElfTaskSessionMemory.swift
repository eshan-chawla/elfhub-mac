//
//  ElfTaskSessionMemory.swift
//  elfhub
//
//  What a task session starts each run from, made from the task and its
//  journal (no transcript is kept, so never a screenshot or image):
//
//  - history: the chat it was handed off from, then its own conversation
//    with the user (ElfTaskSessionMessage) as user → Elf exchanges;
//  - the first message: "work on your task now", the scheduled run's note,
//    what the main Elf passed along (fenced: its words), the user's answers, anything the user
//    asked that no run has answered yet, then where things stand (its notes,
//    its newest note when the last run didn't finish, the files it wrote;
//    nothing the history already holds is repeated) and last the
//    fenced brief of its earlier runs (ElfTaskResumeBrief).
//
//  Text the Elf wrote that lands in a user message, and any message marked
//  as coming after outside content, sits inside an UntrustedContentFence, so
//  it is never read as the user's own words. Text is cut before it is
//  fenced, never after, so no fence is ever cut in half.
//

import Foundation

enum ElfTaskSessionMemory {
    // The bounds. Each message of the session's own conversation is cut to
    // 4,000 characters (as the chat's exchanges are), a run of messages from
    // one side keeps its newest 3, and the exchanges are kept newest first
    // while they fit in 24,000 characters (the newest one always). In the
    // first message: what the main Elf passed along is cut to 8,000
    // characters, the newest 10 answers to 1,000 each (fenced when marked), the newest 3 waiting
    // requests to 4,000 each, the newest 20 notes to 500 each, the summary to
    // 4,000, and the newest 30 files to 300 characters a path. The scheduled
    // run's note and the brief are never cut: both hold fences, and each is
    // bounded where it's made (the brief lists at most 60 journal lines).
    static let maximumCharactersPerMessage = 4_000
    static let maximumMessagesPerSide = 3
    static let maximumSessionHistoryCharacters = 24_000
    static let maximumContextCharacters = 8_000
    static let maximumAnswersListed = 10
    static let maximumCharactersPerAnswer = 1_000
    static let maximumWaitingRequestsListed = 3
    static let maximumNotesListed = 20
    static let maximumCharactersPerNote = 500
    static let maximumSummaryCharacters = 4_000
    static let maximumFilesListed = 30
    static let maximumCharactersPerFilePath = 300

    /// Room a fence's description line and tags take around its text.
    private static let fenceOverheadCharacters = 200

    /// The most one exchange of the session's history can take: a side's
    /// newest 3 messages, each cut and fenced, on both sides.
    static let maximumCharactersPerExchange =
        2 * maximumMessagesPerSide * (maximumCharactersPerMessage + fenceOverheadCharacters + 40)

    /// The most the first message can take, besides a schedule's note.
    static let maximumUserTextCharactersBesidesTheScheduledRunNote: Int = {
        let fixedWords = 2_000
        let context = maximumContextCharacters + fenceOverheadCharacters
        let answers = maximumAnswersListed * (maximumCharactersPerAnswer + fenceOverheadCharacters + 4)
        let waitingRequests = maximumWaitingRequestsListed * (maximumCharactersPerMessage + fenceOverheadCharacters + 4)
        let whereThingsStand = maximumNotesListed * (maximumCharactersPerNote + 4) + maximumSummaryCharacters
            + maximumFilesListed * (maximumCharactersPerFilePath + 2) + fenceOverheadCharacters
        let brief = (ElfTaskResumeBrief.maximumLinesListed + 2) * (ElfTaskJournal.maximumFileOrCommandSummaryLength + 60)
            + fenceOverheadCharacters + 2 * ElfTaskJournal.maximumFileOrCommandSummaryLength
        return fixedWords + context + answers + waitingRequests + whereThingsStand + brief
    }()

    static func make(task elfTask: ElfTask, earlierRunEntries: [ElfTaskJournalEntry]) -> (history: [LanguageModelHistoryTurn], userText: String) {
        let allMessages = sessionMessages(of: elfTask)
        // Messages after the Elf's last word are the ones this run answers: they go in the first message.
        let lastElfMessageIndex = allMessages.lastIndex { $0.role == .elf }
        let answeredMessages = lastElfMessageIndex.map { Array(allMessages[...$0]) } ?? []
        let waitingMessages = lastElfMessageIndex.map { Array(allMessages[($0 + 1)...]) } ?? allMessages

        let chatHistory = elfTask.conversationExcerpt.map { LanguageModelHistoryTurn(userText: $0.userText, assistantText: $0.assistantText) }
        let sessionExchanges = exchanges(from: answeredMessages)
        let keptExchanges = newestExchangesThatFit(sessionExchanges)
        let leftOutExchangeCount = sessionExchanges.count - keptExchanges.count

        var userTextParts = ["work on your task now."]
        if let scheduledRunNote = elfTask.scheduledRunNote, !scheduledRunNote.isEmpty {
            userTextParts.append(scheduledRunNote)
        }
        let trimmedContext = elfTask.contextFromMain.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedContext.isEmpty {
            // The main Elf's own words (it may have read outside content): fenced, never the user's.
            userTextParts.append(UntrustedContentFence.fenced(
                cut(trimmedContext, to: maximumContextCharacters), describedAs: "what the main Elf passed along"
            ))
        }
        // Answers already in the history (before the Elf's last word) aren't listed again: only the ones this run acts on.
        // When earlier exchanges were left out, some answers are no longer there, so all are listed. Each is the
        // session's own message, with its mark: one passed on after outside content was read is fenced.
        let firstIndexNotInTheHistory = leftOutExchangeCount > 0 ? 0 : (lastElfMessageIndex.map { $0 + 1 } ?? 0)
        let answersNotInTheHistory = allMessages.indices
            .filter { $0 >= firstIndexNotInTheHistory && allMessages[$0].kind == .answer }
            .map { questionAndAnswer(atIndex: $0, in: allMessages) }
        if !answersNotInTheHistory.isEmpty {
            var answerLines = answersNotInTheHistory.suffix(maximumAnswersListed).map { "- " + rendered($0, cutTo: maximumCharactersPerAnswer) }
            if answersNotInTheHistory.count > maximumAnswersListed {
                answerLines.insert("- … \(answersNotInTheHistory.count - maximumAnswersListed) earlier answers", at: 0)
            }
            userTextParts.append("the user's answers to your questions:\n" + answerLines.joined(separator: "\n"))
        }
        // The first run's instruction is already the task (in the system prompt), and answers are listed above.
        // Told while an earlier run worked, after the Elf's last word: still how the user wants it done.
        let waitingToldWords = waitingMessages.filter { $0.kind == .told }.suffix(maximumWaitingRequestsListed)
        if !waitingToldWords.isEmpty {
            userTextParts.append("what the user told you while you worked (it narrows or redirects; it answers and approves nothing):\n"
                + waitingToldWords.map { rendered($0) }.joined(separator: "\n\n"))
        }
        let waitingRequests = waitingMessages.filter { $0.kind == .followUp }.suffix(maximumWaitingRequestsListed)
        if !waitingRequests.isEmpty {
            userTextParts.append("what the user asks now:\n" + waitingRequests.map { rendered($0) }.joined(separator: "\n\n"))
        }
        if let whereThingsStand = whereThingsStandSection(for: elfTask, messages: allMessages, earlierRunEntries: earlierRunEntries) {
            userTextParts.append(whereThingsStand)
        }
        if leftOutExchangeCount > 0 {
            userTextParts.append("(\(leftOutExchangeCount) earlier exchanges of this session are left out.)")
        }
        if let resumeBrief = ElfTaskResumeBrief.make(from: earlierRunEntries) {
            userTextParts.append(resumeBrief)
        }
        return (chatHistory + keptExchanges, userTextParts.joined(separator: "\n\n"))
    }

    /// The session's conversation: its own messages, or for a task saved
    /// before sessions its rebuild (`ElfTask.sessionMessagesOrTheirRebuild`,
    /// which the task also keeps once a new message arrives).
    static func sessionMessages(of elfTask: ElfTask) -> [ElfTaskSessionMessage] {
        elfTask.sessionMessagesOrTheirRebuild
    }

    // MARK: History

    /// User → Elf exchanges: messages in a row from one side are one turn
    /// (its newest 3). A turn of the Elf's with nothing before it can't
    /// start a conversation and is left out.
    private static func exchanges(from messages: [ElfTaskSessionMessage]) -> [LanguageModelHistoryTurn] {
        var sideRuns: [[ElfTaskSessionMessage]] = []
        for message in messages {
            if let lastRun = sideRuns.last, lastRun.first?.role == message.role {
                sideRuns[sideRuns.count - 1].append(message)
            } else {
                sideRuns.append([message])
            }
        }
        var sessionExchanges: [LanguageModelHistoryTurn] = []
        var pendingUserText: String?
        for sideRun in sideRuns {
            let sideText = sideRun.suffix(maximumMessagesPerSide).map { rendered($0) }.joined(separator: "\n\n")
            if sideRun.first?.role == .user {
                pendingUserText = sideText
            } else if let userText = pendingUserText {
                sessionExchanges.append(LanguageModelHistoryTurn(userText: userText, assistantText: sideText))
                pendingUserText = nil
            }
        }
        return sessionExchanges
    }

    private static func newestExchangesThatFit(_ sessionExchanges: [LanguageModelHistoryTurn]) -> [LanguageModelHistoryTurn] {
        var keptExchanges: [LanguageModelHistoryTurn] = []
        var keptCharacters = 0
        for sessionExchange in sessionExchanges.reversed() {
            let exchangeCharacters = sessionExchange.userText.count + sessionExchange.assistantText.count
            if !keptExchanges.isEmpty && keptCharacters + exchangeCharacters > maximumSessionHistoryCharacters { break }
            keptExchanges.insert(sessionExchange, at: 0)
            keptCharacters += exchangeCharacters
        }
        return keptExchanges
    }

    /// One message as the model reads it: cut, then fenced when it came
    /// after outside content.
    private static func rendered(_ message: ElfTaskSessionMessage, cutTo maximumCharacters: Int = maximumCharactersPerMessage) -> String {
        var messageText = cut(message.text, to: maximumCharacters)
        if message.kind == .couldNotFinish {
            messageText = "I couldn't finish: " + messageText
        }
        if message.kind == .told {
            // What the user said, as the run that read it did, not the main Elf's wording of it.
            messageText = "(told while you worked) " + cut(message.usersOwnWords ?? message.text, to: maximumCharacters)
        }
        guard !message.influencedBy.isEmpty else { return messageText }
        let sourceDescription = message.role == .user
            ? "words passed on after outside content was read"
            : "what you wrote after reading outside content"
        return UntrustedContentFence.fenced(messageText, describedAs: sourceDescription)
    }

    /// An answer as listed in the first message: "question → answer" when
    /// the Elf's question is the message just before it (a file from before
    /// sessions has the pair in the answer already), marked when either was.
    private static func questionAndAnswer(atIndex answerIndex: Int, in messages: [ElfTaskSessionMessage]) -> ElfTaskSessionMessage {
        let answerMessage = messages[answerIndex]
        guard answerIndex > 0, messages[answerIndex - 1].kind == .question else { return answerMessage }
        let questionMessage = messages[answerIndex - 1]
        return ElfTaskSessionMessage(
            kind: .answer,
            text: questionMessage.text + " → " + answerMessage.text,
            date: answerMessage.date,
            influencedBy: questionMessage.influencedBy.union(answerMessage.influencedBy)
        )
    }

    // MARK: Where things stand

    /// The Elf's own notes, where things stand (its newest note when the
    /// last run didn't finish; a summary is in the history) and
    /// the files the task wrote — all the Elf's words, so fenced; nil when
    /// there's none yet (a first run).
    private static func whereThingsStandSection(
        for elfTask: ElfTask,
        messages: [ElfTaskSessionMessage],
        earlierRunEntries: [ElfTaskJournalEntry]
    ) -> String? {
        var sectionLines: [String] = []
        if !elfTask.progressNotes.isEmpty {
            var noteLines = elfTask.progressNotes.suffix(maximumNotesListed).map { "- " + cut($0, to: maximumCharactersPerNote) }
            if elfTask.progressNotes.count > maximumNotesListed {
                noteLines.insert("- … \(elfTask.progressNotes.count - maximumNotesListed) earlier notes", at: 0)
            }
            sectionLines.append("your notes so far:\n" + noteLines.joined(separator: "\n"))
        }
        // The Elf's summaries are in the history already, so they aren't repeated here: when the last run finished, its
        // summary is the newest thing it said there; otherwise where things stand is its newest note.
        let newestElfMessage = messages.last { $0.role == .elf }
        let whereThingsStand = newestElfMessage?.kind == .result ? nil : elfTask.progressNotes.last
        if let whereThingsStand {
            sectionLines.append("where things stand: " + cut(whereThingsStand, to: maximumSummaryCharacters))
        }
        let writtenFilePaths = filePathsWritten(by: elfTask, earlierRunEntries: earlierRunEntries)
        if !writtenFilePaths.isEmpty {
            sectionLines.append("files written for this task: " + writtenFilePaths.joined(separator: ", "))
        }
        guard !sectionLines.isEmpty else { return nil }
        return "you're picking this up again.\n" + UntrustedContentFence.fenced(
            sectionLines.joined(separator: "\n"),
            describedAs: "what you wrote about this task in earlier runs"
        )
    }

    /// Files the task created or changed (journal) or listed in its result,
    /// in the order first written, without the ones it deleted or moved
    /// away since: the newest 30.
    private static func filePathsWritten(by elfTask: ElfTask, earlierRunEntries: [ElfTaskJournalEntry]) -> [String] {
        var orderedFilePaths: [String] = []
        var goneFilePaths: Set<String> = []
        for journalEntry in earlierRunEntries {
            guard case .outsideEffect(.fileChange, let summary) = journalEntry.event,
                  let operationEnd = summary.firstIndex(of: " ") else { continue }
            let operationName = String(summary[..<operationEnd])
            let filePath = String(summary[summary.index(after: operationEnd)...])
            switch ElfChangeLogEntry.Operation(rawValue: operationName) {
            case .create, .modify, .revert:
                goneFilePaths.remove(filePath)
                if !orderedFilePaths.contains(filePath) { orderedFilePaths.append(filePath) }
            case .delete, .rename:
                goneFilePaths.insert(filePath)
            case nil:
                continue
            }
        }
        for resultFilePath in elfTask.result?.filePaths ?? [] where !orderedFilePaths.contains(resultFilePath) {
            orderedFilePaths.append(resultFilePath)
        }
        return orderedFilePaths
            .filter { !goneFilePaths.contains($0) }
            .suffix(maximumFilesListed)
            .map { cut($0, to: maximumCharactersPerFilePath) }
    }

    private static func cut(_ text: String, to maximumCharacters: Int) -> String {
        guard text.count > maximumCharacters else { return text }
        return String(text.prefix(maximumCharacters)) + "…"
    }
}
