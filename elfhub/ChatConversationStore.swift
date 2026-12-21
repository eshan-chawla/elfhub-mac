//
//  ChatConversationStore.swift
//  elfhub
//
//  Keeps conversations on this Mac — never on a server. Each conversation is
//  one JSON file in ~/Library/Application Support/elfhub/Conversations,
//  holding what the user typed or said and the replies. Only when the user
//  turns it on, the screenshot each turn sent to the model is kept too, as a
//  JPEG under Conversations/Screenshots/<conversation id>/. A reply the user
//  kept as a lesson has its masked screenshot and voice audio under
//  Conversations/Lessons/<conversation id>/<lesson id>/ (in memory only while
//  saving is off). Files attached in the composer are kept under
//  Conversations/Attachments/<conversation id>/ (ChatAttachmentStore), in
//  memory only while chats aren't saved. The user can turn saving off,
//  reveal the folder, or delete everything in Settings.
//

import AppKit
import Combine
import Foundation
import os

struct StoredChatMessage: Codable, Identifiable, Equatable {
    enum Role: String, Codable {
        case user
        case assistant
    }

    /// How the user's message arrived — typed in chat or spoken with push-to-talk.
    enum InputSource: String, Codable {
        case typed
        case spoken
    }

    let id: UUID
    let role: Role
    var text: String
    let createdAt: Date
    /// True for an assistant bubble that shows an error instead of a reply,
    /// so it's never sent back to the model as conversation history.
    var isError: Bool
    var inputSource: InputSource
    /// File name of the screenshot sent with this (user) message, when the
    /// user chose to keep screenshots. Resolved by ChatConversationStore.
    /// A reply has one only when its marks were placed on a later screen
    /// (after the screen agent changed it).
    var screenshotFileName: String?
    /// On a reply: the pointer and marks it drew, saved as data and drawn
    /// over the question's screenshot — or over the reply's own, when it has
    /// one.
    var screenGuidance: SavedScreenGuidance?
    /// On a question: what the user drew while asking, redrawn over the
    /// saved (original) screenshot for the "after" view.
    var userInk: SavedUserInk?
    /// On a reply: the notepad it wrote on screen, kept whole with the chat.
    var notepad: SavedNotepad?
    /// On a reply: files the elf changed in its folder, each with Undo.
    var fileChanges: [SavedElfFileChange]
    /// On a reply: the elf that answered, when it wasn't the main elf.
    var speakingElfIdentifier: String?
    /// On a reply: what it did on the screen, step by step ("click
    /// “Export”"; typed text only as a length), recorded as each step ran.
    var screenSteps: [String]
    /// On a reply: the user stopped it (Esc, or speaking again). Its text and
    /// steps are what arrived before that point.
    var wasStoppedByUser: Bool
    /// On a reply: every sub-task it handed to the screen agent and how each
    /// went, saved as the work ran. Shown in chat, never sent to a model,
    /// never exported.
    var screenAgentRun: SavedScreenAgentRun?
    /// On a reply: what it did with kits (commands run or saved, pages
    /// inspected), saved as each happened. Shown in chat, never sent to a
    /// model, never exported.
    var kitActivities: [SavedKitActivity]
    /// On a reply: the drawn explanation the user kept as a lesson (Show
    /// S5). Its screenshot and audio are in the chat's lesson folder. Shown
    /// in chat, never sent to a model, never exported.
    var keptLesson: SavedLesson?
    /// On a reply: the kept lesson it replayed or built on through the
    /// `lesson` tool (its replay card, or "Play the original", shows under
    /// it). Never sent to a model, never exported.
    var lessonUse: SavedLessonUse?
    /// On a question: the files the user attached (images and documents),
    /// kept beside the chat by ChatAttachmentStore. Never the user's own
    /// words: what they hold went to the model as outside content.
    var attachments: [ChatAttachment]

    enum Kind: String, Codable {
        /// A question or its reply.
        case exchange
        /// An elf's background task finished, or asks something.
        case taskReport
    }

    var kind: Kind
    /// For a task report: the task.
    var taskIdentifier: UUID?
    /// On a reply: the background tasks it handed off or continued, whose
    /// result pages show under it as they fill in. This Mac's only: never
    /// sent to a model, never exported.
    var startedTaskIdentifiers: [UUID]
    /// A user message that carries text from another app, quoted through
    /// Services › Ask elfhub: its quoted lines are never the user's own
    /// words, also when it is tried again or folded into memory.
    var quotesOutsideText: Bool
    /// A spoken message heard by hands-free mode, not a held key: its words
    /// may be the room's, so the memory keeper never quotes it.
    var wasHeardHandsFree: Bool

    init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        createdAt: Date = Date(),
        isError: Bool = false,
        inputSource: InputSource = .typed,
        screenshotFileName: String? = nil,
        screenGuidance: SavedScreenGuidance? = nil,
        userInk: SavedUserInk? = nil,
        notepad: SavedNotepad? = nil,
        fileChanges: [SavedElfFileChange] = [],
        speakingElfIdentifier: String? = nil,
        screenSteps: [String] = [],
        wasStoppedByUser: Bool = false,
        screenAgentRun: SavedScreenAgentRun? = nil,
        kitActivities: [SavedKitActivity] = [],
        keptLesson: SavedLesson? = nil,
        lessonUse: SavedLessonUse? = nil,
        attachments: [ChatAttachment] = [],
        kind: Kind = .exchange,
        taskIdentifier: UUID? = nil,
        startedTaskIdentifiers: [UUID] = [],
        quotesOutsideText: Bool = false,
        wasHeardHandsFree: Bool = false
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.isError = isError
        self.inputSource = inputSource
        self.screenshotFileName = screenshotFileName
        self.screenGuidance = screenGuidance
        self.userInk = userInk
        self.notepad = notepad
        self.fileChanges = fileChanges
        self.speakingElfIdentifier = speakingElfIdentifier
        self.screenSteps = screenSteps
        self.wasStoppedByUser = wasStoppedByUser
        self.screenAgentRun = screenAgentRun
        self.kitActivities = kitActivities
        self.keptLesson = keptLesson
        self.lessonUse = lessonUse
        self.attachments = attachments
        self.kind = kind
        self.taskIdentifier = taskIdentifier
        self.startedTaskIdentifiers = startedTaskIdentifiers
        self.quotesOutsideText = quotesOutsideText
        self.wasHeardHandsFree = wasHeardHandsFree
    }

    private enum CodingKeys: String, CodingKey {
        case id, role, text, createdAt, isError, inputSource, screenshotFileName, screenGuidance, userInk, notepad, fileChanges, speakingElfIdentifier, screenSteps, wasStoppedByUser, screenAgentRun, kitActivities, keptLesson, lessonUse, kind, taskIdentifier, startedTaskIdentifiers, quotesOutsideText, attachments, wasHeardHandsFree
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        role = try container.decode(Role.self, forKey: .role)
        text = try container.decode(String.self, forKey: .text)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        isError = try container.decodeIfPresent(Bool.self, forKey: .isError) ?? false
        // Chats saved before voice turns and screenshots were recorded.
        inputSource = (try? container.decodeIfPresent(InputSource.self, forKey: .inputSource)) ?? .typed
        screenshotFileName = try container.decodeIfPresent(String.self, forKey: .screenshotFileName)
        screenGuidance = try container.decodeIfPresent(SavedScreenGuidance.self, forKey: .screenGuidance)
        userInk = try container.decodeIfPresent(SavedUserInk.self, forKey: .userInk)
        notepad = try container.decodeIfPresent(SavedNotepad.self, forKey: .notepad)
        fileChanges = try container.decodeIfPresent([SavedElfFileChange].self, forKey: .fileChanges) ?? []
        // Replies saved before side elfs were all the main elf's.
        speakingElfIdentifier = try container.decodeIfPresent(String.self, forKey: .speakingElfIdentifier)
        // Replies saved before steps and stops were recorded.
        screenSteps = try container.decodeIfPresent([String].self, forKey: .screenSteps) ?? []
        wasStoppedByUser = try container.decodeIfPresent(Bool.self, forKey: .wasStoppedByUser) ?? false
        // A damaged or unreadable record is dropped, never the chat.
        screenAgentRun = (try? container.decodeIfPresent(SavedScreenAgentRun.self, forKey: .screenAgentRun)) ?? nil
        // Replies saved before kit activities were kept; an unreadable list is dropped, never the chat.
        kitActivities = (try? container.decodeIfPresent([SavedKitActivity].self, forKey: .kitActivities)) ?? []
        // Replies saved before lessons; an unreadable lesson is dropped, never the chat.
        keptLesson = (try? container.decodeIfPresent(SavedLesson.self, forKey: .keptLesson)) ?? nil
        // Replies saved before the lesson tool; an unreadable record is dropped, never the chat.
        lessonUse = (try? container.decodeIfPresent(SavedLessonUse.self, forKey: .lessonUse)) ?? nil
        // Questions saved before attachments; an unreadable list is dropped, never the chat.
        attachments = (try? container.decodeIfPresent([ChatAttachment].self, forKey: .attachments)) ?? []
        kind = (try? container.decodeIfPresent(Kind.self, forKey: .kind)) ?? .exchange
        taskIdentifier = try container.decodeIfPresent(UUID.self, forKey: .taskIdentifier)
        // Replies saved before result pages started none; an unreadable list is dropped, never the chat.
        startedTaskIdentifiers = (try? container.decodeIfPresent([UUID].self, forKey: .startedTaskIdentifiers)) ?? []
        // Messages saved before Services quotes were marked carry none.
        quotesOutsideText = (try? container.decodeIfPresent(Bool.self, forKey: .quotesOutsideText)) ?? false
        // Messages saved before hands-free was marked were never heard by it.
        wasHeardHandsFree = (try? container.decodeIfPresent(Bool.self, forKey: .wasHeardHandsFree)) ?? false
    }
}

/// A file an elf changed in its folder during a reply, shown under the
/// reply with Undo. The change itself is in the elf's change log.
struct SavedElfFileChange: Codable, Equatable {
    let changeEntryIdentifier: UUID
    let elfIdentifier: String
    /// "saved files/trip.md"
    let note: String
    var isUndone: Bool

    init(changeEntryIdentifier: UUID, elfIdentifier: String, note: String, isUndone: Bool = false) {
        self.changeEntryIdentifier = changeEntryIdentifier
        self.elfIdentifier = elfIdentifier
        self.note = note
        self.isUndone = isUndone
    }

    /// Whether Undo is offered: not for a credentials file, of which no copy
    /// was kept (its note says so, `ElfFileTools.notUndoableNoteSuffix`).
    var isUndoable: Bool {
        !note.hasSuffix(ElfFileTools.notUndoableNoteSuffix)
    }

    /// The path the change left a file at, read from its note
    /// (`ElfFileTools.chatNote(for:)`: "saved x", "moved x to y"), or nil
    /// when it left none. A hint for the row only (whether to offer "Open
    /// page"); the click judges the change from the Elf's change log.
    var notedPath: String? {
        if note.hasPrefix("saved ") {
            return String(note.dropFirst("saved ".count))
        }
        if note.hasPrefix("moved "), let lastToRange = note.range(of: " to ", options: .backwards) {
            return String(note[lastToRange.upperBound...])
        }
        return nil
    }
}

/// Where a chat's title came from, so a generated title never replaces one
/// the user typed, and a title is only generated once.
enum ChatTitleSource: String, Codable, Equatable {
    /// The first thing the user said, cut short (every chat starts with it).
    case firstMessage
    /// Written by the model after the first reply (ChatTitleGenerator).
    case generated
    /// Renamed by the user from the chat list.
    case userRenamed
}

struct ChatConversation: Codable, Identifiable, Equatable {
    let id: UUID
    /// The saved title. A chat with none yet is saved as `untitledConversationTitle`
    /// and shows `displayTitle`; setting a title marks it titled.
    var title: String {
        didSet { isUntitled = false }
    }
    /// No title yet (no message, or only blank ones): what decides "untitled",
    /// never the title's text, which may be the user's own "New chat".
    private(set) var isUntitled: Bool
    /// Nil in chats saved before titles were tracked: treated as the first
    /// message.
    var titleSource: ChatTitleSource?
    let createdAt: Date
    var updatedAt: Date
    var messages: [StoredChatMessage]
    /// Nil for the main elf's chats (the sidebar's list). A side elf's one
    /// ongoing chat — everything the user says to it, wherever they said
    /// it — carries that elf's identifier and shows on its page.
    var elfIdentifier: String?
    /// A turn in this chat read a page, a file, the screen or an Elf's
    /// report: that text stays in the history the model sees, so every later
    /// turn starts as having read it (`CompanionTurnPipeline`). Never cleared.
    var hasReadOutsideContent = false
    /// What kinds of outside content it read (a page, a file, the screen),
    /// so a task handed off from it carries the same marks — the web's
    /// warning included. Empty in a chat saved before the kinds were kept,
    /// whose mark then counts as a file's. Never cleared.
    var outsideContentKindsRead: Set<ElfChangeLogEntry.Influence> = []
    /// True for the one chat made from an imported .elf's chats: its user lines were written by whoever made the file.
    /// Memory never folds it, even after its Elf is deleted and it becomes a main chat. Never cleared.
    var wasImportedWithAnElf: Bool = false

    /// What an untitled chat is saved as. Not localized: it's saved, and an older
    /// build shows it as is; this build shows `displayTitle`.
    static let untitledConversationTitle = "New chat"
    static var untitledConversationDisplayTitle: String {
        String(localized: "New chat", comment: "Sidebar: title of a chat with no messages yet.")
    }

    /// The title as the chat list and the chat show it, in the app's language for an untitled chat.
    var displayTitle: String {
        isUntitled ? Self.untitledConversationDisplayTitle : title
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, titleSource, createdAt, updatedAt, messages, elfIdentifier, hasReadOutsideContent, wasImportedWithAnElf
        case outsideContentKindsRead, isUntitled
    }

    // Custom decoding so a value a newer build added (a new title source,
    // say) doesn't make the whole chat unreadable after a downgrade.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        titleSource = try? container.decodeIfPresent(ChatTitleSource.self, forKey: .titleSource)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        messages = try container.decode([StoredChatMessage].self, forKey: .messages)
        elfIdentifier = try container.decodeIfPresent(String.self, forKey: .elfIdentifier)
        hasReadOutsideContent = (try? container.decodeIfPresent(Bool.self, forKey: .hasReadOutsideContent)) ?? false
        // A kind a later build added still counts, as a file.
        let outsideContentKindNames = (try? container.decodeIfPresent([String].self, forKey: .outsideContentKindsRead)) ?? []
        outsideContentKindsRead = Set(outsideContentKindNames.map { ElfChangeLogEntry.Influence(rawValue: $0) ?? .file })
        wasImportedWithAnElf = (try? container.decodeIfPresent(Bool.self, forKey: .wasImportedWithAnElf)) ?? false
        // Only a chat saved before the flag was kept is judged by its title: the untitled one from then
        // (English, or the one translated then).
        isUntitled = (try? container.decodeIfPresent(Bool.self, forKey: .isUntitled))
            ?? (title == Self.untitledConversationTitle || title == Self.untitledConversationDisplayTitle)
    }

    /// A side elf's ongoing chat, before its first message.
    static func elfThread(elfIdentifier: String, title: String) -> ChatConversation {
        var elfThread = ChatConversation(title: title)
        elfThread.elfIdentifier = elfIdentifier
        return elfThread
    }

    /// An imported elf's chats as its one ongoing chat, oldest message
    /// first; nil when there were none.
    static func mergedElfThread(from importedChats: [ChatConversation], elfIdentifier: String, title: String) -> ChatConversation? {
        guard !importedChats.isEmpty else { return nil }
        let orderedChats = importedChats.sorted { $0.createdAt < $1.createdAt }
        var mergedThread = ChatConversation(
            title: title,
            createdAt: orderedChats.first?.createdAt ?? Date(),
            messages: orderedChats.flatMap(\.messages)
        )
        mergedThread.elfIdentifier = elfIdentifier
        mergedThread.updatedAt = orderedChats.map(\.updatedAt).max() ?? mergedThread.createdAt
        // Its messages are someone else's, and it becomes a main chat if the Elf is deleted.
        mergedThread.hasReadOutsideContent = true
        return mergedThread
    }

    /// A chat without a title (nil) is untitled until its first message names it.
    init(id: UUID = UUID(), title: String? = nil, createdAt: Date = Date(), messages: [StoredChatMessage] = []) {
        self.id = id
        self.title = title ?? Self.untitledConversationTitle
        self.isUntitled = title == nil
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.messages = messages
    }

    /// Adds the user's message and an empty reply bubble that the streamed
    /// reply fills in. The first message also names the conversation.
    @discardableResult
    mutating func appendExchange(
        userText: String,
        inputSource: StoredChatMessage.InputSource,
        speakingElfIdentifier: String? = nil,
        quotesOutsideText: Bool = false,
        attachments: [ChatAttachment] = [],
        wasHeardHandsFree: Bool = false
    ) -> (userMessageIdentifier: UUID, assistantMessageIdentifier: UUID) {
        // A side elf's chat keeps its name as its title. A message that is
        // only a file is titled with the file's name.
        if messages.isEmpty, elfIdentifier == nil {
            let titleText = userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (attachments.first?.displayName ?? userText)
                : userText
            if let firstMessageTitle = ChatConversation.titleIfAny(forFirstUserMessage: titleText) {
                title = firstMessageTitle
                titleSource = .firstMessage
            }
        }
        let userMessage = StoredChatMessage(
            role: .user,
            text: userText,
            inputSource: inputSource,
            attachments: attachments,
            quotesOutsideText: quotesOutsideText,
            wasHeardHandsFree: wasHeardHandsFree
        )
        // A side elf's reply is marked from the start, so a reply stopped
        // with Esc or restarted on the fallback model stays its.
        let assistantMessage = StoredChatMessage(
            role: .assistant,
            text: "",
            speakingElfIdentifier: speakingElfIdentifier == ElfManager.mainElfIdentifier ? nil : speakingElfIdentifier
        )
        messages.append(userMessage)
        messages.append(assistantMessage)
        return (userMessage.id, assistantMessage.id)
    }

    mutating func setText(_ text: String, ofMessageWithIdentifier messageIdentifier: UUID) {
        guard let messageIndex = messages.firstIndex(where: { $0.id == messageIdentifier }) else { return }
        messages[messageIndex].text = text
    }

    /// How each attached file went in its turn's latest attempt ("Stopped at
    /// page 8 of 20"), shown on its chip; a file without a note went whole,
    /// so a fallback that could send what the first model couldn't clears
    /// the earlier note.
    mutating func setAttachmentDeliveryNotes(_ deliveryNotes: [UUID: String], userMessageIdentifier: UUID) {
        guard let userMessageIndex = messages.firstIndex(where: { $0.id == userMessageIdentifier }) else { return }
        for attachmentIndex in messages[userMessageIndex].attachments.indices {
            let attachmentIdentifier = messages[userMessageIndex].attachments[attachmentIndex].id
            messages[userMessageIndex].attachments[attachmentIndex].deliveryNote = deliveryNotes[attachmentIdentifier]
        }
    }

    /// Attaches a turn's saved screenshot: the file name and the user's own
    /// drawing to the question, elfhub's marks to the reply. Without a saved
    /// file nothing is recorded, so marks never exist without an image.
    mutating func recordScreenshot(
        fileName screenshotFileName: String?,
        screenGuidance: SavedScreenGuidance?,
        userInk: SavedUserInk? = nil,
        userMessageIdentifier: UUID,
        assistantMessageIdentifier: UUID
    ) {
        guard let screenshotFileName,
              let userMessageIndex = messages.firstIndex(where: { $0.id == userMessageIdentifier }) else { return }
        messages[userMessageIndex].screenshotFileName = screenshotFileName
        messages[userMessageIndex].userInk = userInk
        if let assistantMessageIndex = messages.firstIndex(where: { $0.id == assistantMessageIdentifier }) {
            messages[assistantMessageIndex].screenGuidance = screenGuidance
        }
    }

    /// A reply whose marks were placed on a later screenshot (the one its
    /// Elf got after the screen agent changed the screen) keeps that image
    /// as its own, with its marks. Without a saved file nothing is recorded.
    mutating func recordReplyScreenshot(
        fileName replyScreenshotFileName: String?,
        screenGuidance: SavedScreenGuidance?,
        assistantMessageIdentifier: UUID
    ) {
        guard let replyScreenshotFileName,
              let assistantMessageIndex = messages.firstIndex(where: { $0.id == assistantMessageIdentifier }) else { return }
        messages[assistantMessageIndex].screenshotFileName = replyScreenshotFileName
        messages[assistantMessageIndex].screenGuidance = screenGuidance
    }

    /// What a reply's "Screenshot with marks" shows: its own image when it
    /// has one (a later screen, so without the user's drawing), else its
    /// question's image with the user's drawing. Nil when it drew nothing
    /// or there's no image to draw it on.
    func markedScreenshot(
        forReplyWithIdentifier replyMessageIdentifier: UUID
    ) -> (imageMessage: StoredChatMessage, userInk: SavedUserInk?, screenGuidance: SavedScreenGuidance)? {
        guard let replyMessage = messages.first(where: { $0.id == replyMessageIdentifier }),
              replyMessage.role == .assistant,
              let replyScreenGuidance = replyMessage.screenGuidance else { return nil }
        if replyMessage.screenshotFileName != nil {
            return (replyMessage, nil, replyScreenGuidance)
        }
        guard let screenshotExchange = screenshotExchange(containingMessageWithIdentifier: replyMessageIdentifier) else { return nil }
        return (screenshotExchange.questionMessage, screenshotExchange.questionMessage.userInk, replyScreenGuidance)
    }

    /// Keeps the notepad a reply wrote with that reply.
    mutating func recordFileChanges(_ fileChanges: [SavedElfFileChange], assistantMessageIdentifier: UUID) {
        guard !fileChanges.isEmpty,
              let assistantMessageIndex = messages.firstIndex(where: { $0.id == assistantMessageIdentifier }) else { return }
        let alreadyShownChangeIdentifiers = Set(messages[assistantMessageIndex].fileChanges.map(\.changeEntryIdentifier))
        messages[assistantMessageIndex].fileChanges += fileChanges.filter { !alreadyShownChangeIdentifiers.contains($0.changeEntryIdentifier) }
    }

    /// A background task's report (finished, or a question), shown as its
    /// own bubble. It has no question before it, so the model's history
    /// leaves it out — the main elf hears about tasks in its status block.
    mutating func appendTaskReport(_ reportText: String, elfIdentifier: String, taskIdentifier: UUID) {
        messages.append(StoredChatMessage(
            role: .assistant,
            text: reportText,
            speakingElfIdentifier: elfIdentifier == ElfManager.mainElfIdentifier ? nil : elfIdentifier,
            kind: .taskReport,
            taskIdentifier: taskIdentifier
        ))
        updatedAt = Date()
    }

    /// Marks a reply as answered by a side elf (nil or main: the main elf).
    /// The tasks a reply handed off or continued, each once, so their
    /// result pages show under it.
    mutating func recordStartedTasks(_ startedTaskIdentifiers: [UUID], assistantMessageIdentifier: UUID) {
        guard !startedTaskIdentifiers.isEmpty,
              let assistantMessageIndex = messages.firstIndex(where: { $0.id == assistantMessageIdentifier }) else { return }
        for startedTaskIdentifier in startedTaskIdentifiers
        where !messages[assistantMessageIndex].startedTaskIdentifiers.contains(startedTaskIdentifier) {
            messages[assistantMessageIndex].startedTaskIdentifiers.append(startedTaskIdentifier)
        }
    }

    mutating func recordSpeakingElf(_ speakingElfIdentifier: String?, assistantMessageIdentifier: UUID) {
        guard let assistantMessageIndex = messages.firstIndex(where: { $0.id == assistantMessageIdentifier }) else { return }
        messages[assistantMessageIndex].speakingElfIdentifier =
            speakingElfIdentifier == ElfManager.mainElfIdentifier ? nil : speakingElfIdentifier
    }

    mutating func markFileChangeUndone(changeEntryIdentifier: UUID) {
        for messageIndex in messages.indices {
            for fileChangeIndex in messages[messageIndex].fileChanges.indices
            where messages[messageIndex].fileChanges[fileChangeIndex].changeEntryIdentifier == changeEntryIdentifier {
                messages[messageIndex].fileChanges[fileChangeIndex].isUndone = true
            }
        }
    }

    mutating func recordScreenStep(_ stepDescription: String, assistantMessageIdentifier: UUID) {
        guard let assistantMessageIndex = messages.firstIndex(where: { $0.id == assistantMessageIdentifier }) else { return }
        messages[assistantMessageIndex].screenSteps.append(stepDescription)
    }

    /// The reply's record of its screen work, replaced whole each time it
    /// changes (the newest copy has everything the earlier ones had).
    mutating func recordScreenAgentRun(_ screenAgentRun: SavedScreenAgentRun, assistantMessageIdentifier: UUID) {
        guard let assistantMessageIndex = messages.firstIndex(where: { $0.id == assistantMessageIdentifier }) else { return }
        messages[assistantMessageIndex].screenAgentRun = screenAgentRun
    }

    /// The reply ended with a sub-task still open: it ends the same way.
    mutating func closeOpenScreenAgentSubtasks(
        assistantMessageIdentifier: UUID,
        as ending: SavedScreenAgentSubtask.Ending,
        at finishedAt: Date
    ) {
        guard let assistantMessageIndex = messages.firstIndex(where: { $0.id == assistantMessageIdentifier }),
              messages[assistantMessageIndex].screenAgentRun?.hasOpenSubtask == true else { return }
        messages[assistantMessageIndex].screenAgentRun?.closeOpenSubtasks(as: ending, at: finishedAt)
    }

    /// One kit activity's newest record, in place of its earlier copy.
    mutating func recordKitActivity(_ kitActivity: SavedKitActivity, assistantMessageIdentifier: UUID) {
        guard let assistantMessageIndex = messages.firstIndex(where: { $0.id == assistantMessageIdentifier }) else { return }
        if let activityIndex = messages[assistantMessageIndex].kitActivities.firstIndex(where: { $0.id == kitActivity.id }) {
            messages[assistantMessageIndex].kitActivities[activityIndex] = kitActivity
        } else {
            messages[assistantMessageIndex].kitActivities.append(kitActivity)
        }
    }

    /// The reply ended with a kit activity still running: it ends too.
    mutating func closeRunningKitActivities(assistantMessageIdentifier: UUID, wasStoppedByUser: Bool, at finishedAt: Date) {
        guard let assistantMessageIndex = messages.firstIndex(where: { $0.id == assistantMessageIdentifier }) else { return }
        for activityIndex in messages[assistantMessageIndex].kitActivities.indices
        where messages[assistantMessageIndex].kitActivities[activityIndex].status == .running {
            messages[assistantMessageIndex].kitActivities[activityIndex].status = wasStoppedByUser ? .stopped : .interrupted
            messages[assistantMessageIndex].kitActivities[activityIndex].finishedAt = finishedAt
        }
    }

    /// Keeps (or, with nil, removes) the lesson kept from a reply.
    mutating func recordKeptLesson(_ keptLesson: SavedLesson?, assistantMessageIdentifier: UUID) {
        guard let assistantMessageIndex = messages.firstIndex(where: { $0.id == assistantMessageIdentifier }) else { return }
        messages[assistantMessageIndex].keptLesson = keptLesson
    }

    /// The kept lesson a reply replayed or built on (the `lesson` tool).
    mutating func recordLessonUse(_ lessonUse: SavedLessonUse?, assistantMessageIdentifier: UUID) {
        guard let assistantMessageIndex = messages.firstIndex(where: { $0.id == assistantMessageIdentifier }) else { return }
        messages[assistantMessageIndex].lessonUse = lessonUse
    }

    mutating func markStoppedByUser(assistantMessageIdentifier: UUID) {
        guard let assistantMessageIndex = messages.firstIndex(where: { $0.id == assistantMessageIdentifier }) else { return }
        messages[assistantMessageIndex].wasStoppedByUser = true
    }

    mutating func recordNotepad(_ notepad: SavedNotepad?, assistantMessageIdentifier: UUID) {
        guard let notepad,
              let assistantMessageIndex = messages.firstIndex(where: { $0.id == assistantMessageIdentifier }) else { return }
        messages[assistantMessageIndex].notepad = notepad
    }

    /// The question that carries a screenshot and its reply, found from
    /// either bubble: a reply needs its question's screenshot, a question
    /// needs its reply's marks. Nil when that exchange has no screenshot.
    func screenshotExchange(
        containingMessageWithIdentifier messageIdentifier: UUID
    ) -> (questionMessage: StoredChatMessage, replyMessage: StoredChatMessage?)? {
        guard let messageIndex = messages.firstIndex(where: { $0.id == messageIdentifier }) else { return nil }

        let questionIndex: Int
        if messages[messageIndex].role == .user {
            questionIndex = messageIndex
        } else if let precedingQuestionIndex = messages[..<messageIndex].lastIndex(where: { $0.role == .user }) {
            questionIndex = precedingQuestionIndex
        } else {
            return nil
        }

        let questionMessage = messages[questionIndex]
        guard questionMessage.screenshotFileName != nil else { return nil }
        let replyIndex = questionIndex + 1
        let replyMessage = replyIndex < messages.count && messages[replyIndex].role == .assistant
            ? messages[replyIndex]
            : nil
        return (questionMessage, replyMessage)
    }

    /// Push-to-talk turns join the open conversation, but after half an hour
    /// of quiet a new question is very likely a new topic — starting a fresh
    /// conversation keeps the history list readable and the model unconfused.
    static let quietPeriodBeforeNewVoiceConversation: TimeInterval = 30 * 60

    func shouldStartNewConversation(forVoiceTurnAt voiceTurnDate: Date) -> Bool {
        guard let lastMessageDate = messages.last?.createdAt else { return false }
        return voiceTurnDate.timeIntervalSince(lastMessageDate) > Self.quietPeriodBeforeNewVoiceConversation
    }

    /// How long the chat had been quiet at `date` (nil when it's empty).
    func quietDuration(at date: Date) -> TimeInterval? {
        messages.last.map { date.timeIntervalSince($0.createdAt) }
    }

    /// Whether a new question to the main Elf starts a new chat instead of
    /// joining this one: after the same half hour of quiet, spoken or typed
    /// — so a chat left open all day doesn't grow forever and send more to
    /// the model each time. Typing in a chat the user reopened themselves
    /// continues it: that was on purpose. (Side Elfs keep one ongoing chat.)
    func startsNewConversation(
        forQuestionAt questionDate: Date,
        inputSource: StoredChatMessage.InputSource,
        wasReopenedByUser: Bool
    ) -> Bool {
        guard elfIdentifier == nil, shouldStartNewConversation(forVoiceTurnAt: questionDate) else { return false }
        return inputSource == .spoken || !wasReopenedByUser
    }

    /// Completed user → assistant exchanges, oldest first, for giving the
    /// model the conversation so far when the user reopens a chat. Error
    /// bubbles and unanswered messages are left out.
    /// `elfNameForIdentifier` names the side elfs that answered, so each
    /// elf can tell its own replies from the others'.
    func historyTurns(
        maximumTurnCount: Int,
        elfNameForIdentifier: (String) -> String? = { _ in nil }
    ) -> [LanguageModelHistoryTurn] {
        var historyTurns: [LanguageModelHistoryTurn] = []
        var pendingUserText: String?
        for message in messages {
            switch message.role {
            case .user:
                // The files' names, never their content (see ChatAttachment.historyText).
                pendingUserText = ChatAttachment.historyText(userText: message.text, attachments: message.attachments)
            case .assistant:
                let userText = pendingUserText
                pendingUserText = nil
                guard let userText, !message.isError else { continue }
                let stoppedAfterActing = message.wasStoppedByUser && !message.screenSteps.isEmpty
                guard !message.text.isEmpty || stoppedAfterActing else { continue }
                let spokenText = message.text.isEmpty
                    ? CompanionTurnPipeline.stoppedBeforeAnsweringHistoryText
                    : message.text
                let assistantText = CompanionTurnPipeline.assistantTextForHistory(
                    spokenText: spokenText,
                    notepad: message.notepad,
                    fileChanges: [],
                    screenStepDescriptions: message.screenSteps,
                    // As saved with the reply, so a reopened chat reads the same.
                    screenAgentFindings: message.screenAgentRun?.subtasks.map(\.findings) ?? [],
                    screenAgentRunWasPaused: message.screenAgentRun?.subtasks.last?.ending == .paused
                )
                if let historyTurn = CompanionTurnPipeline.historyTurnToRecord(
                    userText: userText,
                    assistantTextForHistory: assistantText,
                    speakingElfName: message.speakingElfIdentifier.flatMap(elfNameForIdentifier)
                ) {
                    historyTurns.append(historyTurn)
                }
            }
        }
        return Array(historyTurns.suffix(maximumTurnCount))
    }

    /// A short title from the first thing the user typed.
    static func title(forFirstUserMessage firstUserMessage: String) -> String {
        titleIfAny(forFirstUserMessage: firstUserMessage) ?? untitledConversationTitle
    }

    /// A short title from the first thing the user typed; nil when it was blank.
    static func titleIfAny(forFirstUserMessage firstUserMessage: String) -> String? {
        let singleLineMessage = firstUserMessage
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !singleLineMessage.isEmpty else { return nil }
        let maximumTitleLength = 48
        if singleLineMessage.count <= maximumTitleLength {
            return singleLineMessage
        }
        return String(singleLineMessage.prefix(maximumTitleLength)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// Where a new exchange is recorded.
enum ChatExchangeDestination: Equatable {
    /// The chat on screen.
    case activeConversation
    /// That side elf's ongoing chat (made if it has none yet).
    case elfThread(String)
    /// The main elf's latest chat (or a new one), because a side elf's chat
    /// is on screen.
    case mainChat
}

/// Each side elf has one ongoing chat: whatever the user says to it — by
/// name or with the picker, typed or spoken, from any page — goes there,
/// and whatever goes to the main elf goes to the main elf's chats.
enum ChatThreadRouting {
    static func destination(speakingElfIdentifier: String?, activeConversation: ChatConversation) -> ChatExchangeDestination {
        let sideElfIdentifier = speakingElfIdentifier == ElfManager.mainElfIdentifier ? nil : speakingElfIdentifier
        if let sideElfIdentifier {
            return activeConversation.elfIdentifier == sideElfIdentifier ? .activeConversation : .elfThread(sideElfIdentifier)
        }
        return activeConversation.elfIdentifier == nil ? .activeConversation : .mainChat
    }
}

/// The Lessons folder's disk work — measuring it, writing a lesson's files,
/// deleting a lesson's folder — with nothing of the store's state, so a keep
/// can do it off the main actor. `writesFile` is the one write (a test makes
/// it fail).
struct LessonFolderStorage: Sendable {
    let lessonsRootDirectoryURL: URL
    var writesFile: @Sendable (Data, URL) throws -> Void = { fileData, fileURL in
        try fileData.write(to: fileURL, options: .atomic)
    }

    func lessonDirectoryURL(lessonIdentifier: UUID, conversationIdentifier: UUID) -> URL {
        lessonsRootDirectoryURL
            .appendingPathComponent(conversationIdentifier.uuidString, isDirectory: true)
            .appendingPathComponent(lessonIdentifier.uuidString, isDirectory: true)
    }

    /// Every lesson file's size on disk; 0 with no Lessons folder yet, nil
    /// when the folder couldn't be read (a keep then makes no room).
    func sizeOfLessonFilesOnDiskInBytes() -> Int64? {
        guard FileManager.default.fileExists(atPath: lessonsRootDirectoryURL.path) else { return 0 }
        var couldntReadPart = false
        guard let lessonFileEnumerator = FileManager.default.enumerator(
            at: lessonsRootDirectoryURL,
            includingPropertiesForKeys: [.fileSizeKey],
            errorHandler: { _, _ in
                couldntReadPart = true
                return false
            }
        ) else { return nil }
        var totalSizeInBytes: Int64 = 0
        for case let lessonFileURL as URL in lessonFileEnumerator {
            totalSizeInBytes += Int64((try? lessonFileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return couldntReadPart ? nil : totalSizeInBytes
    }

    /// False, leaving nothing behind, when a write failed.
    func writeLessonFiles(_ fileDataByName: [String: Data], lessonIdentifier: UUID, conversationIdentifier: UUID) -> Bool {
        let lessonDirectoryURL = lessonDirectoryURL(lessonIdentifier: lessonIdentifier, conversationIdentifier: conversationIdentifier)
        do {
            try FileManager.default.createDirectory(at: lessonDirectoryURL, withIntermediateDirectories: true)
            for (fileName, fileData) in fileDataByName {
                try writesFile(fileData, lessonDirectoryURL.appendingPathComponent(fileName))
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: lessonDirectoryURL)
            print("⚠️ Chat history: couldn't save a lesson: \(error.localizedDescription)")
            return false
        }
    }

    func deleteLessonFolder(lessonIdentifier: UUID, conversationIdentifier: UUID) {
        try? FileManager.default.removeItem(at: lessonDirectoryURL(lessonIdentifier: lessonIdentifier, conversationIdentifier: conversationIdentifier))
    }
}

@MainActor
final class ChatConversationStore: ObservableObject {
    /// Saved conversations, most recently updated first.
    @Published private(set) var conversations: [ChatConversation] = []
    /// When off, chats live only in memory and disappear when elfhub quits.
    @Published private(set) var isSavingChatsEnabled: Bool
    /// Off by default: screenshots can show anything on screen, so keeping
    /// them is the user's explicit choice. Only applies while chats are saved.
    @Published private(set) var isSavingScreenshotsEnabled: Bool
    /// On by default: a reply that drew is kept as a lesson once it finishes
    /// speaking. Off: only the reply's "Keep as lesson" keeps one. Lessons
    /// follow "Save chats" either way.
    @Published private(set) var isKeepingDrawnAnswersAsLessonsEnabled: Bool

    let storageDirectoryURL: URL
    /// The files attached to questions, beside the chats (Attachments/).
    let attachmentStore: ChatAttachmentStore
    private let userDefaults: UserDefaults

    private static let isSavingChatsEnabledKey = "isSavingChatsOnThisMacEnabled"
    private static let isSavingScreenshotsEnabledKey = "isSavingChatScreenshotsOnThisMacEnabled"
    private static let isKeepingDrawnAnswersAsLessonsEnabledKey = "isKeepingDrawnAnswersAsLessonsEnabled"

    nonisolated static var defaultStorageDirectoryURL: URL {
        // The unit-test host starts the whole app, and its Elf roster is a
        // throwaway one: pointed at the real chats, it would turn every side
        // Elf's chat into a main chat on disk. Tests get their own folder.
        if CompanionManager.isRunningUnitTests {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("elfhub-tests-conversations-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        let applicationSupportDirectoryURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return applicationSupportDirectoryURL
            .appendingPathComponent("elfhub", isDirectory: true)
            .appendingPathComponent("Conversations", isDirectory: true)
    }

    init(
        storageDirectoryURL: URL = ChatConversationStore.defaultStorageDirectoryURL,
        userDefaults: UserDefaults = .standard
    ) {
        self.storageDirectoryURL = storageDirectoryURL
        self.userDefaults = userDefaults
        let isSavingChatsEnabled = userDefaults.object(forKey: Self.isSavingChatsEnabledKey) as? Bool ?? true
        self.isSavingChatsEnabled = isSavingChatsEnabled
        self.isSavingScreenshotsEnabled = userDefaults.bool(forKey: Self.isSavingScreenshotsEnabledKey)
        self.isKeepingDrawnAnswersAsLessonsEnabled = userDefaults.object(forKey: Self.isKeepingDrawnAnswersAsLessonsEnabledKey) as? Bool ?? true
        self.attachmentStore = ChatAttachmentStore(
            rootDirectoryURL: storageDirectoryURL.appendingPathComponent("Attachments", isDirectory: true),
            isSavingToDisk: isSavingChatsEnabled
        )
        conversations = isSavingChatsEnabled ? loadConversationsFromDisk() : []
    }

    // MARK: - Reading

    func conversation(withIdentifier conversationIdentifier: UUID) -> ChatConversation? {
        conversations.first { $0.id == conversationIdentifier }
    }

    /// A side elf's ongoing chat, once it has one.
    func elfThread(forElfIdentifier elfIdentifier: String) -> ChatConversation? {
        conversations.first { $0.elfIdentifier == elfIdentifier }
    }

    /// The sidebar's chats: the main elf's, plus the chats of elfs that
    /// have since been deleted (so nothing said to them disappears).
    func mainConversations(existingElfIdentifiers: Set<String>) -> [ChatConversation] {
        conversations.filter { conversation in
            guard let elfIdentifier = conversation.elfIdentifier else { return true }
            return !existingElfIdentifiers.contains(elfIdentifier)
        }
    }

    // MARK: - Writing

    /// Adds or replaces a conversation and writes it to disk. Empty
    /// conversations stay out of the list until the first message.
    func save(_ conversation: ChatConversation) {
        guard !conversation.messages.isEmpty else { return }
        var updatedConversation = conversation
        updatedConversation.updatedAt = Date()
        // The chat window's copy may be from before a turn marked the chat.
        if let storedConversation = self.conversation(withIdentifier: updatedConversation.id), storedConversation.hasReadOutsideContent {
            updatedConversation.hasReadOutsideContent = true
            updatedConversation.outsideContentKindsRead.formUnion(storedConversation.outsideContentKindsRead)
        }

        conversations.removeAll { $0.id == updatedConversation.id }
        conversations.insert(updatedConversation, at: 0)

        guard isSavingChatsEnabled else { return }
        writeConversationToDisk(updatedConversation)
    }

    /// Marks a chat whose turn read outside content. Like a rename, it keeps
    /// the chat's place in the list and its "updated" time.
    func markReadOutsideContent(conversationIdentifier: UUID, kinds: Set<ElfChangeLogEntry.Influence> = []) {
        guard let conversationIndex = conversations.firstIndex(where: { $0.id == conversationIdentifier }) else { return }
        let markedConversation = conversations[conversationIndex]
        guard !markedConversation.hasReadOutsideContent || !kinds.isSubset(of: markedConversation.outsideContentKindsRead) else { return }
        conversations[conversationIndex].hasReadOutsideContent = true
        conversations[conversationIndex].outsideContentKindsRead.formUnion(kinds)
        if isSavingChatsEnabled {
            writeConversationToDisk(conversations[conversationIndex])
        }
    }

    /// The chats of elfs that are gone (deleted, or removed in Finder)
    /// become ordinary main-elf chats, in place — so nothing said to them
    /// disappears, and a new elf that gets the same name starts its own.
    /// Skipped when the roster has no main elf (it's always there; an empty
    /// roster means it couldn't be read).
    func detachElfThreads(ofElfsNotIn existingElfIdentifiers: Set<String>) {
        guard existingElfIdentifiers.contains(ElfManager.mainElfIdentifier) else { return }
        for conversationIndex in conversations.indices {
            guard let elfIdentifier = conversations[conversationIndex].elfIdentifier,
                  !existingElfIdentifiers.contains(elfIdentifier) else { continue }
            conversations[conversationIndex].elfIdentifier = nil
            if isSavingChatsEnabled {
                writeConversationToDisk(conversations[conversationIndex])
            }
        }
    }

    /// Puts back a chat's changed copy where it is in the list, keeping its
    /// "updated" time (nothing was said in it): a lesson pinned, unpinned or
    /// dropped to make room. Nothing happens for a chat that isn't here.
    func replaceConversationInPlace(_ changedConversation: ChatConversation) {
        guard let conversationIndex = conversations.firstIndex(where: { $0.id == changedConversation.id }) else { return }
        var replacedConversation = changedConversation
        let storedConversation = conversations[conversationIndex]
        replacedConversation.updatedAt = storedConversation.updatedAt
        if storedConversation.hasReadOutsideContent {
            replacedConversation.hasReadOutsideContent = true
            replacedConversation.outsideContentKindsRead.formUnion(storedConversation.outsideContentKindsRead)
        }
        conversations[conversationIndex] = replacedConversation
        if isSavingChatsEnabled {
            writeConversationToDisk(replacedConversation)
        }
    }

    /// Gives a saved chat a new title — the user's own, or a generated one.
    /// Unlike `save`, it keeps the chat where it is in the list and its
    /// "updated" time, since nothing was said in it. Empty titles are
    /// ignored. Returns whether the title changed.
    @discardableResult
    func renameConversation(withIdentifier conversationIdentifier: UUID, to newTitle: String, source: ChatTitleSource) -> Bool {
        let trimmedTitle = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty,
              let conversationIndex = conversations.firstIndex(where: { $0.id == conversationIdentifier }) else { return false }
        conversations[conversationIndex].title = trimmedTitle
        conversations[conversationIndex].titleSource = source
        if isSavingChatsEnabled {
            writeConversationToDisk(conversations[conversationIndex])
        }
        return true
    }

    func deleteConversation(withIdentifier conversationIdentifier: UUID) {
        conversations.removeAll { $0.id == conversationIdentifier }
        try? FileManager.default.removeItem(at: fileURL(forConversationIdentifier: conversationIdentifier))
        try? FileManager.default.removeItem(at: screenshotDirectoryURL(forConversationIdentifier: conversationIdentifier))
        screenshotFileExistsByPath.removeAll()
        deleteLessons(ofConversationWithIdentifier: conversationIdentifier)
        attachmentStore.deleteAttachments(ofConversationWithIdentifier: conversationIdentifier)
    }

    /// Removes every saved chat from memory and disk.
    func deleteAllConversations() {
        conversations.removeAll()
        let savedConversationFileURLs = (try? FileManager.default.contentsOfDirectory(
            at: storageDirectoryURL,
            includingPropertiesForKeys: nil
        )) ?? []
        for savedConversationFileURL in savedConversationFileURLs where savedConversationFileURL.pathExtension == "json" {
            try? FileManager.default.removeItem(at: savedConversationFileURL)
        }
        deleteAllScreenshots()
        deleteAllLessons()
        attachmentStore.deleteAllAttachments()
    }

    /// Turning saving on writes the chats from this session to disk; turning
    /// it off stops writing but keeps existing files until the user deletes them.
    func setSavingChatsEnabled(_ enabled: Bool) {
        isSavingChatsEnabled = enabled
        attachmentStore.isSavingToDisk = enabled
        userDefaults.set(enabled, forKey: Self.isSavingChatsEnabledKey)
        if enabled {
            for conversation in conversations {
                writeConversationToDisk(conversation)
            }
            writeLessonFilesKeptInMemoryToDisk()
            attachmentStore.writeAttachmentsKeptInMemoryToDisk()
        }
    }

    func setKeepingDrawnAnswersAsLessonsEnabled(_ enabled: Bool) {
        isKeepingDrawnAnswersAsLessonsEnabled = enabled
        userDefaults.set(enabled, forKey: Self.isKeepingDrawnAnswersAsLessonsEnabledKey)
    }

    // MARK: - Screenshots

    /// Screenshots are kept only while both settings are on.
    var canSaveScreenshots: Bool {
        isSavingChatsEnabled && isSavingScreenshotsEnabled
    }

    /// Turning it off stops keeping new screenshots; ones already saved stay
    /// until the user deletes them (or the chats they belong to).
    func setSavingScreenshotsEnabled(_ enabled: Bool) {
        isSavingScreenshotsEnabled = enabled
        userDefaults.set(enabled, forKey: Self.isSavingScreenshotsEnabledKey)
    }

    /// Writes the screenshot a user message was sent with and returns its file
    /// name for `StoredChatMessage.screenshotFileName`; nil when screenshots
    /// aren't being kept or the write failed.
    func saveScreenshot(
        _ screenshotJPEGData: Data,
        forMessageWithIdentifier messageIdentifier: UUID,
        inConversationWithIdentifier conversationIdentifier: UUID
    ) -> String? {
        guard canSaveScreenshots else { return nil }
        let screenshotDirectoryURL = screenshotDirectoryURL(forConversationIdentifier: conversationIdentifier)
        let screenshotFileName = "\(messageIdentifier.uuidString).jpg"
        do {
            try FileManager.default.createDirectory(at: screenshotDirectoryURL, withIntermediateDirectories: true)
            let savedScreenshotFileURL = screenshotDirectoryURL.appendingPathComponent(screenshotFileName)
            try screenshotJPEGData.write(to: savedScreenshotFileURL, options: .atomic)
            screenshotFileExistsByPath[savedScreenshotFileURL.path] = true
            return screenshotFileName
        } catch {
            print("⚠️ Chat history: couldn't save screenshot: \(error.localizedDescription)")
            return nil
        }
    }

    /// The saved screenshot for a message, or nil if it has none or the file
    /// was deleted (e.g. with "Delete saved screenshots").
    /// Whether each screenshot file is on disk, as last checked. The chat
    /// asks for every message on every redraw (each streamed word), and
    /// only this store adds or removes these files, so one check per file
    /// is enough until it does.
    private var screenshotFileExistsByPath: [String: Bool] = [:]

    func screenshotFileURL(for message: StoredChatMessage, inConversationWithIdentifier conversationIdentifier: UUID) -> URL? {
        guard let screenshotFileName = message.screenshotFileName else { return nil }
        let screenshotFileURL = screenshotDirectoryURL(forConversationIdentifier: conversationIdentifier)
            .appendingPathComponent(screenshotFileName)
        if let knownToExist = screenshotFileExistsByPath[screenshotFileURL.path] {
            return knownToExist ? screenshotFileURL : nil
        }
        let fileExists = FileManager.default.fileExists(atPath: screenshotFileURL.path)
        screenshotFileExistsByPath[screenshotFileURL.path] = fileExists
        return fileExists ? screenshotFileURL : nil
    }

    /// Removes every saved screenshot; the chats themselves stay.
    func deleteAllScreenshots() {
        try? FileManager.default.removeItem(at: screenshotsRootDirectoryURL)
        screenshotFileExistsByPath.removeAll()
        objectWillChange.send()
    }

    /// Disk space used by saved screenshots, shown in Settings.
    func screenshotStorageSizeInBytes() -> Int64 {
        guard let screenshotFileEnumerator = FileManager.default.enumerator(
            at: screenshotsRootDirectoryURL,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        var totalSizeInBytes: Int64 = 0
        for case let screenshotFileURL as URL in screenshotFileEnumerator {
            let fileSizeInBytes = (try? screenshotFileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            totalSizeInBytes += Int64(fileSizeInBytes)
        }
        return totalSizeInBytes
    }

    private var screenshotsRootDirectoryURL: URL {
        storageDirectoryURL.appendingPathComponent("Screenshots", isDirectory: true)
    }

    private func screenshotDirectoryURL(forConversationIdentifier conversationIdentifier: UUID) -> URL {
        screenshotsRootDirectoryURL.appendingPathComponent(conversationIdentifier.uuidString, isDirectory: true)
    }

    // MARK: - Lessons

    /// Lesson files kept only for this session while "Save chats" is off, by
    /// their path relative to the conversations folder.
    private var lessonFileDataKeptInMemory: [String: Data] = [:]

    /// The Lessons folder's disk work, made from the store's folder.
    lazy var lessonFolderStorage = LessonFolderStorage(lessonsRootDirectoryURL: lessonsRootDirectoryURL)

    /// Stores a kept lesson's files beside its chat — in
    /// `Lessons/<conversation id>/<lesson id>/` while chats are saved, in
    /// memory for this session otherwise. False when the write failed.
    @discardableResult
    func saveLessonFiles(_ keptLessonFiles: SavedLessonKeeper.KeptLessonFiles, conversationIdentifier: UUID) -> Bool {
        guard keptLessonFiles.fileDataByName.keys.allSatisfy(SavedLessonFileNames.isAcceptable) else { return false }
        guard isSavingChatsEnabled else {
            keepLessonFilesInMemory(keptLessonFiles, conversationIdentifier: conversationIdentifier)
            return true
        }
        return lessonFolderStorage.writeLessonFiles(
            keptLessonFiles.fileDataByName,
            lessonIdentifier: keptLessonFiles.lesson.id,
            conversationIdentifier: conversationIdentifier
        )
    }

    /// As `saveLessonFiles`, with the disk writes off the main actor (an
    /// automatic keep's, so the chat never waits on them).
    func saveLessonFilesOffTheMainActor(_ keptLessonFiles: SavedLessonKeeper.KeptLessonFiles, conversationIdentifier: UUID) async -> Bool {
        guard keptLessonFiles.fileDataByName.keys.allSatisfy(SavedLessonFileNames.isAcceptable) else { return false }
        guard isSavingChatsEnabled else {
            keepLessonFilesInMemory(keptLessonFiles, conversationIdentifier: conversationIdentifier)
            return true
        }
        let lessonFolderStorage = lessonFolderStorage
        let fileDataByName = keptLessonFiles.fileDataByName
        let lessonIdentifier = keptLessonFiles.lesson.id
        return await Task.detached(priority: .utility) {
            lessonFolderStorage.writeLessonFiles(fileDataByName, lessonIdentifier: lessonIdentifier, conversationIdentifier: conversationIdentifier)
        }.value
    }

    private func keepLessonFilesInMemory(_ keptLessonFiles: SavedLessonKeeper.KeptLessonFiles, conversationIdentifier: UUID) {
        for (fileName, fileData) in keptLessonFiles.fileDataByName {
            lessonFileDataKeptInMemory[lessonFileRelativePath(
                fileName: fileName,
                lessonIdentifier: keptLessonFiles.lesson.id,
                conversationIdentifier: conversationIdentifier
            )] = fileData
        }
    }

    /// One of a lesson's files, from memory or disk; nil when it's gone.
    func lessonFileData(named fileName: String, lessonIdentifier: UUID, conversationIdentifier: UUID) -> Data? {
        // No path is made from a name that isn't a lesson's own.
        guard SavedLessonFileNames.isAcceptable(fileName) else { return nil }
        let relativePath = lessonFileRelativePath(
            fileName: fileName,
            lessonIdentifier: lessonIdentifier,
            conversationIdentifier: conversationIdentifier
        )
        if let fileDataKeptInMemory = lessonFileDataKeptInMemory[relativePath] {
            return fileDataKeptInMemory
        }
        return try? Data(contentsOf: storageDirectoryURL.appendingPathComponent(relativePath))
    }

    /// Removes one lesson's files (its chat stays).
    func deleteLessonFiles(lessonIdentifier: UUID, conversationIdentifier: UUID) {
        forgetLessonFilesKeptInMemory(lessonIdentifier: lessonIdentifier, conversationIdentifier: conversationIdentifier)
        lessonFolderStorage.deleteLessonFolder(lessonIdentifier: lessonIdentifier, conversationIdentifier: conversationIdentifier)
    }

    /// As `deleteLessonFiles`, with the folder removed off the main actor.
    func deleteLessonFilesOffTheMainActor(lessonIdentifier: UUID, conversationIdentifier: UUID) async {
        forgetLessonFilesKeptInMemory(lessonIdentifier: lessonIdentifier, conversationIdentifier: conversationIdentifier)
        let lessonFolderStorage = lessonFolderStorage
        await Task.detached(priority: .utility) {
            lessonFolderStorage.deleteLessonFolder(lessonIdentifier: lessonIdentifier, conversationIdentifier: conversationIdentifier)
        }.value
    }

    private func forgetLessonFilesKeptInMemory(lessonIdentifier: UUID, conversationIdentifier: UUID) {
        let relativeFolderPath = lessonFileRelativePath(fileName: "", lessonIdentifier: lessonIdentifier, conversationIdentifier: conversationIdentifier)
        lessonFileDataKeptInMemory = lessonFileDataKeptInMemory.filter { !$0.key.hasPrefix(relativeFolderPath) }
    }

    /// Space the lessons held in memory take (while "Save chats" is off).
    var lessonFilesKeptInMemorySizeInBytes: Int64 {
        lessonFileDataKeptInMemory.values.reduce(Int64(0)) { $0 + Int64($1.count) }
    }

    /// Whether a lesson's files are held in memory rather than on disk.
    func lessonIsKeptInMemory(lessonIdentifier: UUID, conversationIdentifier: UUID) -> Bool {
        let relativeFolderPath = lessonFileRelativePath(fileName: "", lessonIdentifier: lessonIdentifier, conversationIdentifier: conversationIdentifier)
        return lessonFileDataKeptInMemory.keys.contains { $0.hasPrefix(relativeFolderPath) }
    }

    /// Space every lesson takes, on disk and in memory, for the total cap.
    func lessonStorageSizeInBytes() -> Int64 {
        lessonFilesKeptInMemorySizeInBytes + (lessonFolderStorage.sizeOfLessonFilesOnDiskInBytes() ?? 0)
    }

    /// As `lessonStorageSizeInBytes`, the folder measured off the main
    /// actor; nil when it couldn't be read.
    func lessonStorageSizeInBytesMeasuredOffTheMainActor() async -> Int64? {
        let lessonFilesKeptInMemorySizeInBytes = lessonFilesKeptInMemorySizeInBytes
        let lessonFolderStorage = lessonFolderStorage
        guard let sizeOnDiskInBytes = await Task.detached(priority: .utility, operation: {
            lessonFolderStorage.sizeOfLessonFilesOnDiskInBytes()
        }).value else { return nil }
        return lessonFilesKeptInMemorySizeInBytes + sizeOnDiskInBytes
    }

    /// At launch: lesson folders whose chat is gone (no `<id>.json` beside
    /// them), and — while chats are saved, so they're loaded — lesson folders
    /// no reply of their chat keeps (a quit between storing the files and
    /// saving the chat). Only our own folders, named by a UUID, under the
    /// Lessons folder; anything else there is left alone.
    func removeOrphanedLessonFolders() {
        for conversationFolderURL in uuidNamedSubfolderURLs(of: lessonsRootDirectoryURL) {
            guard let conversationIdentifier = UUID(uuidString: conversationFolderURL.lastPathComponent) else { continue }
            guard FileManager.default.fileExists(atPath: fileURL(forConversationIdentifier: conversationIdentifier).path) else {
                try? FileManager.default.removeItem(at: conversationFolderURL)
                continue
            }
            guard isSavingChatsEnabled, let conversation = conversation(withIdentifier: conversationIdentifier) else { continue }
            let keptLessonIdentifiers = Set(conversation.messages.compactMap { $0.keptLesson?.id })
            for lessonFolderURL in uuidNamedSubfolderURLs(of: conversationFolderURL) {
                guard let lessonIdentifier = UUID(uuidString: lessonFolderURL.lastPathComponent),
                      !keptLessonIdentifiers.contains(lessonIdentifier) else { continue }
                try? FileManager.default.removeItem(at: lessonFolderURL)
            }
        }
    }

    private func uuidNamedSubfolderURLs(of folderURL: URL) -> [URL] {
        let itemURLs = (try? FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [.isDirectoryKey]
        )) ?? []
        return itemURLs.filter { itemURL in
            UUID(uuidString: itemURL.lastPathComponent) != nil
                && (try? itemURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }

    private func deleteLessons(ofConversationWithIdentifier conversationIdentifier: UUID) {
        let relativeFolderPath = "Lessons/\(conversationIdentifier.uuidString)/"
        lessonFileDataKeptInMemory = lessonFileDataKeptInMemory.filter { !$0.key.hasPrefix(relativeFolderPath) }
        try? FileManager.default.removeItem(at: lessonsRootDirectoryURL.appendingPathComponent(conversationIdentifier.uuidString, isDirectory: true))
    }

    private func deleteAllLessons() {
        lessonFileDataKeptInMemory.removeAll()
        try? FileManager.default.removeItem(at: lessonsRootDirectoryURL)
    }

    /// "Save chats" turned on: this session's lessons go to disk with their chats.
    private func writeLessonFilesKeptInMemoryToDisk() {
        for (relativePath, fileData) in lessonFileDataKeptInMemory {
            let lessonFileURL = storageDirectoryURL.appendingPathComponent(relativePath)
            do {
                try FileManager.default.createDirectory(at: lessonFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fileData.write(to: lessonFileURL, options: .atomic)
            } catch {
                print("⚠️ Chat history: couldn't save a lesson: \(error.localizedDescription)")
                return
            }
        }
        lessonFileDataKeptInMemory.removeAll()
    }

    private var lessonsRootDirectoryURL: URL {
        storageDirectoryURL.appendingPathComponent("Lessons", isDirectory: true)
    }


    private func lessonFileRelativePath(fileName: String, lessonIdentifier: UUID, conversationIdentifier: UUID) -> String {
        "Lessons/\(conversationIdentifier.uuidString)/\(lessonIdentifier.uuidString)/\(fileName)"
    }

    func revealStorageFolderInFinder() {
        try? FileManager.default.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([storageDirectoryURL])
    }

    // MARK: - Disk

    private func fileURL(forConversationIdentifier conversationIdentifier: UUID) -> URL {
        storageDirectoryURL.appendingPathComponent("\(conversationIdentifier.uuidString).json")
    }

    private func writeConversationToDisk(_ conversation: ChatConversation) {
        do {
            try FileManager.default.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
            let conversationData = try Self.makeJSONEncoder().encode(conversation)
            try conversationData.write(to: fileURL(forConversationIdentifier: conversation.id), options: .atomic)
        } catch {
            print("⚠️ Chat history: couldn't save conversation: \(error.localizedDescription)")
        }
    }

    private func loadConversationsFromDisk() -> [ChatConversation] {
        let savedConversationFileURLs = (try? FileManager.default.contentsOfDirectory(
            at: storageDirectoryURL,
            includingPropertiesForKeys: nil
        )) ?? []
        let jsonDecoder = Self.makeJSONDecoder()
        return savedConversationFileURLs
            .filter { $0.pathExtension == "json" }
            .compactMap { savedConversationFileURL in
                guard let conversationData = try? Data(contentsOf: savedConversationFileURL) else { return nil }
                do {
                    return try jsonDecoder.decode(ChatConversation.self, from: conversationData)
                } catch {
                    // Left on disk untouched (nothing writes to a chat that
                    // isn't loaded); logged so a missing chat can be traced.
                    companionLogger.error("A saved chat couldn't be read and is skipped: \(savedConversationFileURL.lastPathComponent, privacy: .public) — \(error.localizedDescription, privacy: .public)")
                    return nil
                }
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    static func makeJSONEncoder() -> JSONEncoder {
        let jsonEncoder = JSONEncoder()
        // ISO 8601 with milliseconds: plain .iso8601 drops fractions of a
        // second, so chats saved within the same second reloaded in random order.
        jsonEncoder.dateEncodingStrategy = .custom { date, encoder in
            var singleValueContainer = encoder.singleValueContainer()
            try singleValueContainer.encode(makeISO8601DateFormatter(includesFractionalSeconds: true).string(from: date))
        }
        jsonEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return jsonEncoder
    }

    static func makeJSONDecoder() -> JSONDecoder {
        let jsonDecoder = JSONDecoder()
        // Accepts dates with and without milliseconds (earlier saves had none).
        jsonDecoder.dateDecodingStrategy = .custom { decoder in
            let singleValueContainer = try decoder.singleValueContainer()
            let dateText = try singleValueContainer.decode(String.self)
            if let date = makeISO8601DateFormatter(includesFractionalSeconds: true).date(from: dateText)
                ?? makeISO8601DateFormatter(includesFractionalSeconds: false).date(from: dateText) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: singleValueContainer, debugDescription: "Not an ISO 8601 date: \(dateText)")
        }
        return jsonDecoder
    }

    private nonisolated static func makeISO8601DateFormatter(includesFractionalSeconds: Bool) -> ISO8601DateFormatter {
        let iso8601DateFormatter = ISO8601DateFormatter()
        iso8601DateFormatter.formatOptions = includesFractionalSeconds
            ? [.withInternetDateTime, .withFractionalSeconds]
            : [.withInternetDateTime]
        return iso8601DateFormatter
    }
}
