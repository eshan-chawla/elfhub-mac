//
//  ElfStreamHistoryBuilder.swift
//  elfhub
//
//  What an Elf's model sees of its stream each turn. The current session is sent
//  whole (within the size budget); from earlier sessions only what no outside
//  content touched crosses the break: a turn that read a page, a file, the screen
//  (anything from outside) gives only the user's own question, and a background
//  report only one line with its title. So text planted in a page can't outlive
//  the safety mark, which itself ends at a quiet break or a relaunch. The running
//  summary goes first, fenced as notes from earlier conversation; then
//  `ConversationHistoryBudget` keeps the newest turns that fit.
//

import Foundation

enum ElfStreamHistoryBuilder {
    /// The most of the running summary a turn carries.
    static let maximumSummaryCharacters = 4_000

    /// The reply of an earlier session's turn that read outside content, as the model sees it: never its words.
    static let replyLeftOutAfterOutsideContentText =
        "(reply left out: that turn read something from outside, in an earlier session)"
    /// The question a background report stands in for: reports come without one, and a history turn needs both sides.
    static let backgroundReportUserText = "(no message from the user: an update on background work)"
    /// What an earlier session's report becomes, with its title when the task has one.
    static let backgroundWorkFinishedLine = "Background work finished"
    /// The question the summary turn is asked as, and the answer it gets.
    static let summaryDescription = "Notes from earlier conversation with this Elf, kept on this Mac"
    static let summaryAcknowledgement = "Noted."

    static func historyTurns(
        records: [ElfStreamMessageRecord],
        currentSessionIdentifier: UUID,
        summary: ElfStreamSummary?,
        taskTitles: [UUID: String]
    ) -> [LanguageModelHistoryTurn] {
        let fittedTurns = ConversationHistoryBudget.fitted(carriedTurns(
            records: records,
            currentSessionIdentifier: currentSessionIdentifier,
            taskTitles: taskTitles
        ))
        guard let summaryTurn = summaryTurn(for: summary) else { return fittedTurns }
        return [summaryTurn] + fittedTurns
    }

    /// The stream as the model may see it, before the size budget: the filter of the design's §3, shared with the
    /// summarizer so what it folds is what could have been sent.
    static func carriedTurns(
        records: [ElfStreamMessageRecord],
        currentSessionIdentifier: UUID,
        taskTitles: [UUID: String]
    ) -> [LanguageModelHistoryTurn] {
        carriedTurnsWithPlaces(
            records: records,
            currentSessionIdentifier: currentSessionIdentifier,
            taskTitles: taskTitles
        ).map(\.turn)
    }

    /// As `carriedTurns`, each with where in the stream it came from, so the summarizer can tell which turns the
    /// budget leaves out and how far a summary reaches.
    static func carriedTurnsWithPlaces(
        records: [ElfStreamMessageRecord],
        currentSessionIdentifier: UUID,
        taskTitles: [UUID: String]
    ) -> [ElfStreamCarriedTurn] {
        var carriedTurns: [ElfStreamCarriedTurn] = []
        var pendingQuestionRecord: ElfStreamMessageRecord?
        // One line per earlier task, at its last report ("started" and "finished" would otherwise both say finished).
        let lastEarlierReportSequenceByTaskIdentifier = lastEarlierReportSequences(
            in: records,
            currentSessionIdentifier: currentSessionIdentifier
        )

        for record in records {
            let message = record.message
            let isInCurrentSession = record.sessionIdentifier == currentSessionIdentifier
            if message.kind == .taskReport {
                pendingQuestionRecord = nil
                guard !message.isError else { continue }
                if isInCurrentSession {
                    guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    carriedTurns.append(ElfStreamCarriedTurn(
                        turn: LanguageModelHistoryTurn(userText: backgroundReportUserText, assistantText: message.text),
                        questionRecord: nil,
                        replyRecord: record
                    ))
                } else {
                    guard let taskIdentifier = message.taskIdentifier,
                          lastEarlierReportSequenceByTaskIdentifier[taskIdentifier] == record.sequence else { continue }
                    carriedTurns.append(ElfStreamCarriedTurn(
                        turn: LanguageModelHistoryTurn(
                            userText: backgroundReportUserText,
                            assistantText: backgroundWorkFinishedLine(title: taskTitles[taskIdentifier])
                        ),
                        questionRecord: nil,
                        replyRecord: record
                    ))
                }
                continue
            }

            switch message.role {
            case .user:
                pendingQuestionRecord = record
            case .assistant:
                guard let questionRecord = pendingQuestionRecord else { continue }
                pendingQuestionRecord = nil
                guard let answeredTurn = answeredTurn(question: questionRecord.message, reply: message) else { continue }
                let turnReadOutsideContent = questionRecord.turnReadOutsideContent || record.turnReadOutsideContent
                if isInCurrentSession || !turnReadOutsideContent {
                    carriedTurns.append(ElfStreamCarriedTurn(turn: answeredTurn, questionRecord: questionRecord, replyRecord: record))
                } else {
                    // Only the user's own words cross: lines a Services quote brought in were outside content too.
                    let questionMessage = questionRecord.message
                    let usersOwnQuestionText = questionMessage.quotesOutsideText
                        ? ChatAttachment.historyText(
                            userText: ServicesQuote.usersOwnWords(in: questionMessage.text),
                            attachments: questionMessage.attachments
                        )
                        : answeredTurn.userText
                    carriedTurns.append(ElfStreamCarriedTurn(
                        turn: LanguageModelHistoryTurn(
                            userText: usersOwnQuestionText,
                            assistantText: replyLeftOutAfterOutsideContentText
                        ),
                        questionRecord: questionRecord,
                        replyRecord: record
                    ))
                }
            }
        }
        return carriedTurns
    }

    /// "Background work finished: <title>", or without the title when the task has none (or is gone).
    static func backgroundWorkFinishedLine(title: String?) -> String {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            return backgroundWorkFinishedLine
        }
        return "\(backgroundWorkFinishedLine): \(UntrustedContentFence.singleLineTitle(title))"
    }

    /// A question and its reply as a history turn: error bubbles and unanswered questions are left out; a reply stopped
    /// after acting says so; notepads, the files it changed and screen work are described.
    private static func answeredTurn(question: StoredChatMessage, reply: StoredChatMessage) -> LanguageModelHistoryTurn? {
        guard !reply.isError else { return nil }
        let stoppedAfterActing = reply.wasStoppedByUser && !reply.screenSteps.isEmpty
        guard !reply.text.isEmpty || stoppedAfterActing else { return nil }
        let spokenText = reply.text.isEmpty ? CompanionTurnPipeline.stoppedBeforeAnsweringHistoryText : reply.text
        let assistantText = CompanionTurnPipeline.assistantTextForHistory(
            spokenText: spokenText,
            notepad: reply.notepad,
            fileChanges: [],
            savedFileChangeNotes: reply.fileChanges.map(historyNote(for:)),
            screenStepDescriptions: reply.screenSteps,
            screenAgentFindings: reply.screenAgentRun?.subtasks.map(\.findings) ?? [],
            screenAgentRunWasPaused: reply.screenAgentRun?.subtasks.last?.ending == .paused
        )
        // The files' names, never their content (see ChatAttachment.historyText).
        return CompanionTurnPipeline.historyTurnToRecord(
            userText: ChatAttachment.historyText(userText: question.text, attachments: question.attachments),
            assistantTextForHistory: assistantText,
            speakingElfName: nil
        )
    }

    /// "saved files/trip.md", or "…, since undone" once the user undid it, so the Elf doesn't count on it.
    nonisolated private static func historyNote(for savedFileChange: SavedElfFileChange) -> String {
        savedFileChange.isUndone ? savedFileChange.note + ", since undone" : savedFileChange.note
    }

    private static func lastEarlierReportSequences(
        in records: [ElfStreamMessageRecord],
        currentSessionIdentifier: UUID
    ) -> [UUID: Int64] {
        var lastSequenceByTaskIdentifier: [UUID: Int64] = [:]
        for record in records where record.message.kind == .taskReport && record.sessionIdentifier != currentSessionIdentifier {
            guard let taskIdentifier = record.message.taskIdentifier else { continue }
            lastSequenceByTaskIdentifier[taskIdentifier] = max(lastSequenceByTaskIdentifier[taskIdentifier] ?? record.sequence, record.sequence)
        }
        return lastSequenceByTaskIdentifier
    }

    /// The summary as the first turn: fenced, so it reads as notes and never as the user's words or instructions, with
    /// a marker made from its text so the same summary always reads the same.
    private static func summaryTurn(for summary: ElfStreamSummary?) -> LanguageModelHistoryTurn? {
        guard let summaryText = summary?.text.trimmingCharacters(in: .whitespacesAndNewlines), !summaryText.isEmpty else { return nil }
        let keptSummaryText = String(summaryText.prefix(maximumSummaryCharacters))
        return LanguageModelHistoryTurn(
            userText: UntrustedContentFence.fenced(
                keptSummaryText,
                describedAs: summaryDescription,
                marker: UntrustedContentFence.stableMarker(for: keptSummaryText)
            ),
            assistantText: summaryAcknowledgement
        )
    }
}

/// A history turn and the stream messages it was made from: a question and its reply, or a background report alone.
struct ElfStreamCarriedTurn {
    let turn: LanguageModelHistoryTurn
    /// Nil for a background report, which comes without a question.
    let questionRecord: ElfStreamMessageRecord?
    let replyRecord: ElfStreamMessageRecord

    /// The first message of the turn: where the part of the stream it stands for begins.
    var firstSequence: Int64 { questionRecord?.sequence ?? replyRecord.sequence }
    /// The last message of the turn: a summary that folded it covers the stream through here.
    var lastSequence: Int64 { replyRecord.sequence }
    /// When the turn began, as its first message shows.
    var date: Date { (questionRecord ?? replyRecord).message.createdAt }
}
