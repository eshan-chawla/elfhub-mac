//
//  ElfResultPageViews.swift
//  elfhub
//
//  How a task's result page looks (ElfResultPage.swift has the page, its
//  edits and its view model). The page is drawn with the reply cards' own
//  views, each section's Markdown as a chat reply draws it, inside a quiet
//  frame that follows the design system. It updates in place as the task
//  works: nothing fades or slides in. Shown under the chat reply that
//  started the task (`ChatTaskResultPageCard`) and in the task's row in the
//  Work tab (`ElfTaskRow`). A question the task waits on shows as a question
//  card with the Work tab's answer field: an answer is typed by the user.
//

import SwiftUI

/// The page's sections, following the page as it changes.
struct ElfResultPageView: View {
    @StateObject private var pageViewModel: ElfResultPageViewModel
    private let fileLocator: ReplyCardFileLocator

    init(home: ElfHome, taskIdentifier: UUID) {
        self.init(home: home, pagePath: ElfHome.resultPagePath(taskIdentifier: taskIdentifier))
    }

    init(home: ElfHome, pagePath: String) {
        _pageViewModel = StateObject(wrappedValue: ElfResultPageViewModel(home: home, pagePath: pagePath))
        // A files card opens only files in this Elf's folder, by the Elf file tools' rules.
        fileLocator = ReplyCardFileLocator(elfHome: home)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if pageViewModel.isEmpty {
                Text("Nothing on the page yet. It fills in as the task works.")
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textTertiary)
            }
            ForEach(pageViewModel.sectionSegments) { sectionSegments in
                ReplyMarkdownWithCardsView(
                    replySegments: sectionSegments.segments,
                    fileLocator: fileLocator,
                    cardPlace: .resultPage
                )
            }
            if !pageViewModel.page.influencedBy.isEmpty {
                // What the Elf read may have steered what it wrote; nothing here is the user's own words.
                Text("Written from what the Elf read. Check before you rely on it.")
                    .font(DS.Typography.micro)
                    .foregroundColor(DS.Colors.textTertiary)
            }
            if pageViewModel.canUndo {
                // The page's own history, never the Elf's Changes list: one step back each press.
                Button("Undo last change") { pageViewModel.undoLastChange() }
                    .dsGhostButtonStyle(size: .small)
                    .help("Put the page back the way it was before its last change")
            }
            if let undoErrorMessage = pageViewModel.undoErrorMessage {
                Text(undoErrorMessage)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.destructiveText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The question a task waits on, as a question card with the answer field
/// the Work tab has. Only what the user types here answers it.
struct ElfResultPageQuestionView: View {
    let elfTask: ElfTask
    @ObservedObject var elfTaskScheduler: ElfTaskScheduler
    let fileLocator: ReplyCardFileLocator

    @State private var answerDraft = ""
    @State private var answerErrorMessage: String?

    private var isAnswerDraftEmpty: Bool {
        answerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        if let questionCard = ElfResultPageQuestion.card(for: elfTask) {
            VStack(alignment: .leading, spacing: 8) {
                ReplyCardView(replyCard: questionCard, fileLocator: fileLocator, cardPlace: .resultPage)
                HStack(spacing: 8) {
                    TextField("Your answer", text: $answerDraft, prompt: DS.noFieldPrompt)
                        .dsFieldChrome()
                        .onSubmit { sendAnswer() }
                    Button("Answer") { sendAnswer() }
                        .dsSecondaryButtonStyle(size: .small)
                        .disabled(isAnswerDraftEmpty)
                        .help("Send your answer; the task carries on")
                }
                if let answerErrorMessage {
                    Text(answerErrorMessage)
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.destructiveText)
                }
            }
        }
    }

    private func sendAnswer() {
        let trimmedAnswer = answerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAnswer.isEmpty else { return }
        do {
            try elfTaskScheduler.answer(taskIdentifier: elfTask.id, answer: trimmedAnswer)
            answerDraft = ""
            answerErrorMessage = nil
        } catch {
            answerErrorMessage = error.localizedDescription
        }
    }
}

/// "Tell it…" for a session working now: a field for the user's own words,
/// which reach the worker before its next round (`ElfTaskScheduler.tell`).
/// They narrow or redirect; a question is answered in its own field.
struct ElfTaskTellControl: View {
    let elfTask: ElfTask
    @ObservedObject var elfTaskScheduler: ElfTaskScheduler

    @State private var isWritingSteeringWords = false
    @State private var steeringDraft = ""
    @State private var toldNote: String?
    @State private var tellErrorMessage: String?
    @FocusState private var isSteeringFieldFocused: Bool

    private var isSteeringDraftEmpty: Bool {
        steeringDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isWritingSteeringWords {
                HStack(spacing: 8) {
                    TextField("What to tell it", text: $steeringDraft, prompt: DS.noFieldPrompt)
                        .dsFieldExample(String(
                            localized: "Only hotels near the river",
                            comment: "Task page: example in the Tell it field."
                        ), isShown: steeringDraft.isEmpty)
                        .dsFieldChrome()
                        .focused($isSteeringFieldFocused)
                        .onSubmit { sendSteeringWords() }
                        .onExitCommand { stopWritingSteeringWords() }
                        .onAppear { isSteeringFieldFocused = true }
                    Button("Tell") { sendSteeringWords() }
                        .dsSecondaryButtonStyle(size: .small)
                        .disabled(isSteeringDraftEmpty)
                        .help("The Elf reads this before its next step")
                    Button("Cancel") { stopWritingSteeringWords() }
                        .dsGhostButtonStyle(size: .small)
                }
            } else {
                Button("Tell it…") {
                    steeringDraft = ""
                    tellErrorMessage = nil
                    isWritingSteeringWords = true
                }
                .dsGhostButtonStyle(size: .small)
                .help("Narrow or redirect this task while it works")
            }
            if let toldNote {
                Text(toldNote)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let tellErrorMessage {
                Text(tellErrorMessage)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.destructiveText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func stopWritingSteeringWords() {
        steeringDraft = ""
        tellErrorMessage = nil
        isWritingSteeringWords = false
    }

    /// The typed words are the user's own; a refusal keeps what was typed.
    private func sendSteeringWords() {
        guard !isSteeringDraftEmpty else {
            stopWritingSteeringWords()
            return
        }
        let trimmedWords = steeringDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try elfTaskScheduler.tell(taskIdentifier: elfTask.id, words: trimmedWords, usersOwnWords: trimmedWords)
            let toldElfName = elfTaskScheduler.elfName(forTask: elfTask)
                ?? String(localized: "the Elf", comment: "Task page: stands in for an unknown Elf's name.")
            toldNote = String(
                localized: "Told \(toldElfName): \(trimmedWords)",
                comment: "Task page: note after the user told a working Elf something."
            )
            stopWritingSteeringWords()
        } catch {
            tellErrorMessage = error.localizedDescription
        }
    }
}

/// Under the chat reply that started a task: the task's name and state, a
/// "working in the background" line with Stop while it works, its question
/// when it waits on one, and its page, updating as it works. The reply keeps
/// the task's identifier in the Elf's stream, so the card comes back with it.
struct ChatTaskResultPageCard: View {
    let taskIdentifier: UUID
    @ObservedObject var elfTaskScheduler: ElfTaskScheduler

    /// The line shows while the session is queued or working; a question it waits on has its own view.
    static func showsWorkingInTheBackgroundLine(for elfTask: ElfTask) -> Bool {
        elfTask.status == .queued || elfTask.status == .running
    }

    /// Stop is offered while the session hasn't finished, as on the Work tab.
    static func offersStop(for elfTask: ElfTask) -> Bool {
        ElfTaskRowActions.available(for: elfTask).contains(.stop)
    }

    var body: some View {
        if let elfTask = elfTaskScheduler.task(withIdentifier: taskIdentifier),
           elfTask.kitRepairCommand == nil,
           let home = elfTaskScheduler.home(forTask: elfTask) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "doc.text")
                        .font(DS.Typography.interface(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.textTertiary)
                        .accessibilityHidden(true)
                    Text(elfTask.displayTitle)
                        .font(DS.Typography.interface(size: 13, weight: .semibold))
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineLimit(2)
                    Spacer()
                    DSStatusBadge(text: elfTask.status.statusText, tone: elfTask.status.statusTone)
                }
                if Self.offersStop(for: elfTask) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if Self.showsWorkingInTheBackgroundLine(for: elfTask) {
                            Text("Working on it in the background")
                                .font(DS.Typography.interface(size: 12))
                                .foregroundColor(DS.Colors.textSecondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button("Stop") { elfTaskScheduler.cancel(taskIdentifier: elfTask.id) }
                            .buttonStyle(DSButtonStyle(kind: .ghost, size: .small))
                            .pointerCursor()
                            .help("Stop this task")
                    }
                }
                ElfResultPageQuestionView(
                    elfTask: elfTask,
                    elfTaskScheduler: elfTaskScheduler,
                    fileLocator: ReplyCardFileLocator(elfHome: home)
                )
                if ElfTaskRowActions.available(for: elfTask).contains(.tell) {
                    ElfTaskTellControl(elfTask: elfTask, elfTaskScheduler: elfTaskScheduler)
                }
                // A scheduled run shows its schedule's page, shared by all its runs.
                ElfResultPageView(home: home, pagePath: ElfHome.resultPagePath(for: elfTask))
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 1)
            )
        }
    }
}
