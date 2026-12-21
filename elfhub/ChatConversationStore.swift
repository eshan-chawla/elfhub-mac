//
//  ChatConversationStore.swift
//  elfhub
//
//  The chat's messages and the files that go with them, kept only on this
//  Mac. `StoredChatMessage` is one message as every Elf's stream keeps it
//  (`ElfStreamStore`, one SQLite file per Elf); `ChatConversation` is the
//  part of a stream the chat has loaded; `ChatConversationStore` holds the
//  chat's settings and the files beside messages — attachments, screenshots
//  (only when the user turns that on) and kept lessons — in each stream's
//  folder, or in memory while chats aren't saved. The user can turn saving
//  off, reveal the folder, or clear an Elf's history.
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

/// Where a loaded message stands in its stream, as the store said: its place, its session, and whether its turn read
/// something from outside. Unknown for a message appended this launch until its write comes back.
struct ElfStreamMessagePlace: Equatable {
    let sequence: Int64
    let sessionIdentifier: UUID
    var turnReadOutsideContent: Bool
}

/// The loaded part of one stream: what the chat shows and changes. Every Elf has one stream (the tour a temporary
/// one); the messages here are its newest page, the pages the user scrolled up to, and everything said since. Changes
/// made here are written to the stream by `TextChatViewModel`; nothing here touches the disk.
struct ChatConversation: Identifiable, Equatable {
    /// The stream's identifier for the rest of elfhub (`ElfStreamLibrary.conversationIdentifier(forElf:)`): stable per
    /// stream, so a task's origin, a paused run or an approval card still finds it after a relaunch.
    let id: UUID
    /// Which stream: an Elf's identifier, or the tour's.
    let streamIdentifier: String
    /// The Elf that talks in it when it isn't the main Elf (a side Elf's own stream); nil for the main Elf's (and the tour's).
    var elfIdentifier: String?
    var messages: [StoredChatMessage]
    /// What the store said about each loaded message.
    var placeByMessageIdentifier: [UUID: ElfStreamMessagePlace] = [:]
    /// The current session's safety mark as last read from the store, or set here when a turn marked it: a turn of this
    /// stream read a page, a file, the screen, an attachment or shared text, and every later turn of the session counts
    /// it (`CompanionTurnPipeline`). Only a fresh read of the store's current session lowers it (a quiet break, a relaunch).
    var hasReadOutsideContent = false
    /// What kinds of outside content the current session read, so a task handed off from it carries the same marks.
    var outsideContentKindsRead: Set<ElfChangeLogEntry.Influence> = []
    /// The store's current session as last read; nil until the store has said.
    var currentSessionIdentifier: UUID?
    /// The stream has messages before the first one loaded here.
    var hasEarlierMessages = false
    /// The newest page has been asked of the store (a stream that only had something appended this launch hasn't).
    var hasAskedForNewestPage = false
    /// Messages of turns marked this launch: a mark can be asked for before the message's write has come back with
    /// its place, and must not be lost when it does.
    var messageIdentifiersMarkedThisLaunch: Set<UUID> = []

    /// With no stream named, the main Elf's.
    init(streamIdentifier: String = ElfManager.mainElfIdentifier, elfIdentifier: String? = nil, messages: [StoredChatMessage] = []) {
        self.id = ElfStreamLibrary.conversationIdentifier(forElf: streamIdentifier)
        self.streamIdentifier = streamIdentifier
        self.elfIdentifier = elfIdentifier
        self.messages = messages
    }

    /// An Elf's stream, before anything is loaded.
    static func stream(ofElf elfIdentifier: String) -> ChatConversation {
        ChatConversation(
            streamIdentifier: elfIdentifier,
            elfIdentifier: elfIdentifier == ElfManager.mainElfIdentifier ? nil : elfIdentifier
        )
    }

    /// When the stream last had a message (nil while nothing is loaded).
    var updatedAt: Date? {
        messages.last?.createdAt
    }

    /// The session a loaded message belongs to, when the store has said.
    func sessionIdentifier(ofMessageWithIdentifier messageIdentifier: UUID) -> UUID? {
        placeByMessageIdentifier[messageIdentifier]?.sessionIdentifier
    }

    /// The loaded messages with what the store said about them, in order; messages whose write hasn't come back yet are
    /// left out.
    var loadedRecords: [ElfStreamMessageRecord] {
        messages.compactMap { message in
            guard let place = placeByMessageIdentifier[message.id] else { return nil }
            return ElfStreamMessageRecord(
                sequence: place.sequence,
                sessionIdentifier: place.sessionIdentifier,
                turnReadOutsideContent: place.turnReadOutsideContent,
                message: message
            )
        }
    }

    /// Every loaded message as a record for the history builder: one whose write hasn't come back yet was said just
    /// now, so it counts as the current session's.
    var recordsForHistory: [ElfStreamMessageRecord] {
        let sessionIdentifierForUnwrittenMessages = currentSessionIdentifier ?? Self.unknownSessionIdentifier
        return messages.enumerated().map { messageIndex, message in
            let place = placeByMessageIdentifier[message.id]
            return ElfStreamMessageRecord(
                sequence: place?.sequence ?? Int64(Int32.max) + Int64(messageIndex),
                sessionIdentifier: place?.sessionIdentifier ?? sessionIdentifierForUnwrittenMessages,
                turnReadOutsideContent: place?.turnReadOutsideContent ?? false,
                message: message
            )
        }
    }

    /// The session the window knows as current, or one that matches no stored session while nothing has been read yet
    /// (every loaded message then counts as from an earlier session: never more trusted than the store would say).
    var currentSessionIdentifierForHistory: UUID {
        currentSessionIdentifier ?? Self.unknownSessionIdentifier
    }

    private static let unknownSessionIdentifier = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    /// The loaded messages of the session a message belongs to (a message whose write hasn't come back yet belongs to
    /// the current one): what a reply's cards may name among the chat's attachments.
    func messagesInSession(ofMessageWithIdentifier messageIdentifier: UUID) -> [StoredChatMessage] {
        let sessionIdentifier = placeByMessageIdentifier[messageIdentifier]?.sessionIdentifier ?? currentSessionIdentifier
        return messages.filter { message in
            (placeByMessageIdentifier[message.id]?.sessionIdentifier ?? currentSessionIdentifier) == sessionIdentifier
        }
    }

    /// The loaded messages of the current session.
    var messagesInCurrentSession: [StoredChatMessage] {
        messages.filter { message in
            (placeByMessageIdentifier[message.id]?.sessionIdentifier ?? currentSessionIdentifier) == currentSessionIdentifier
        }
    }

    /// The newest page as the store has it now. A message this window holds keeps its own copy (it may be newer: a
    /// reply still streaming). Messages the store has placed stay in the stream's order — an earlier page put in before
    /// this one arrived (a revealed message's neighbours) stays before it — and messages said after the page was read,
    /// not placed yet, stay at the end.
    mutating func mergeNewestPage(_ pageRecords: [ElfStreamMessageRecord], pageSize: Int) {
        let windowMessageByIdentifier = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { firstMessage, _ in firstMessage })
        let pageMessageIdentifiers = Set(pageRecords.map(\.message.id))
        for pageRecord in pageRecords {
            placeByMessageIdentifier[pageRecord.message.id] = ElfStreamMessagePlace(
                sequence: pageRecord.sequence,
                sessionIdentifier: pageRecord.sessionIdentifier,
                turnReadOutsideContent: pageRecord.turnReadOutsideContent
            )
        }
        let pageMessages = pageRecords.map { pageRecord in windowMessageByIdentifier[pageRecord.message.id] ?? pageRecord.message }
        let otherMessages = messages.filter { !pageMessageIdentifiers.contains($0.id) }
        let placedMessages = (otherMessages.filter { placeByMessageIdentifier[$0.id] != nil } + pageMessages)
            .sorted { firstMessage, secondMessage in
                (placeByMessageIdentifier[firstMessage.id]?.sequence ?? 0) < (placeByMessageIdentifier[secondMessage.id]?.sequence ?? 0)
            }
        let unplacedMessages = otherMessages.filter { placeByMessageIdentifier[$0.id] == nil }
        let hadEarlierMessagesBeforeThePage = placedMessages.first.map { pageMessageIdentifiers.contains($0.id) } == false
        messages = placedMessages + unplacedMessages
        hasEarlierMessages = hadEarlierMessagesBeforeThePage ? hasEarlierMessages : pageRecords.count >= pageSize
        hasAskedForNewestPage = true
    }

    /// An earlier page, put before what's loaded.
    mutating func mergeEarlierPage(_ pageRecords: [ElfStreamMessageRecord], pageSize: Int) {
        let loadedMessageIdentifiers = Set(messages.map(\.id))
        let earlierRecords = pageRecords.filter { !loadedMessageIdentifiers.contains($0.message.id) }
        messages = earlierRecords.map(\.message) + messages
        for earlierRecord in earlierRecords {
            placeByMessageIdentifier[earlierRecord.message.id] = ElfStreamMessagePlace(
                sequence: earlierRecord.sequence,
                sessionIdentifier: earlierRecord.sessionIdentifier,
                turnReadOutsideContent: earlierRecord.turnReadOutsideContent
            )
        }
        hasEarlierMessages = pageRecords.count >= pageSize
    }

    /// The first loaded message's place in the stream, for asking for the page before it.
    var firstLoadedSequence: Int64? {
        messages.lazy.compactMap { placeByMessageIdentifier[$0.id]?.sequence }.first
    }

    /// Adds the user's message and an empty reply bubble that the streamed reply fills in.
    @discardableResult
    mutating func appendExchange(
        userText: String,
        inputSource: StoredChatMessage.InputSource,
        speakingElfIdentifier: String? = nil,
        quotesOutsideText: Bool = false,
        attachments: [ChatAttachment] = [],
        wasHeardHandsFree: Bool = false
    ) -> (userMessageIdentifier: UUID, assistantMessageIdentifier: UUID) {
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
}

/// The Lessons folders' disk work — measuring them, writing a lesson's files, deleting a lesson's folder — with nothing
/// of the store's state, so a keep can do it off the main actor. A lesson lives in its stream's
/// `Lessons/<reply id>/<lesson id>/`, so deleting the reply or clearing the stream takes it. `writesFile` is the one
/// write (a test makes it fail).
struct LessonFolderStorage: Sendable {
    var writesFile: @Sendable (Data, URL) throws -> Void = { fileData, fileURL in
        try fileData.write(to: fileURL, options: .atomic)
    }

    static func lessonDirectoryURL(lessonsRootDirectoryURL: URL, lessonIdentifier: UUID, replyIdentifier: UUID) -> URL {
        lessonsRootDirectoryURL
            .appendingPathComponent(replyIdentifier.uuidString, isDirectory: true)
            .appendingPathComponent(lessonIdentifier.uuidString, isDirectory: true)
    }

    /// Every lesson file's size on disk in these Lessons folders; 0 with none yet, nil when one couldn't be read (a
    /// keep then makes no room).
    static func sizeOfLessonFilesOnDiskInBytes(lessonsRootDirectoryURLs: [URL]) -> Int64? {
        var totalSizeInBytes: Int64 = 0
        for lessonsRootDirectoryURL in lessonsRootDirectoryURLs where FileManager.default.fileExists(atPath: lessonsRootDirectoryURL.path) {
            var couldntReadPart = false
            guard let lessonFileEnumerator = FileManager.default.enumerator(
                at: lessonsRootDirectoryURL,
                includingPropertiesForKeys: [.fileSizeKey],
                errorHandler: { _, _ in
                    couldntReadPart = true
                    return false
                }
            ) else { return nil }
            for case let lessonFileURL as URL in lessonFileEnumerator {
                totalSizeInBytes += Int64((try? lessonFileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
            if couldntReadPart { return nil }
        }
        return totalSizeInBytes
    }

    /// False, leaving nothing behind, when a write failed.
    func writeLessonFiles(_ fileDataByName: [String: Data], into lessonDirectoryURL: URL) -> Bool {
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
}

/// The chat's settings ("Save chats", "Save screenshots with chats", keeping drawn answers as lessons) and the files
/// that go with messages: the streams themselves (`ElfStreamLibrary`), attachments (`ChatAttachmentStore`), screenshots
/// and kept lessons. A message's files live in its stream's folder — `Attachments/<message id>/` (its attachments and,
/// when the user keeps them, its screenshot `<message id>.jpg`) and `Lessons/<reply id>/<lesson id>/` — so deleting the
/// message, clearing the stream or removing the Elf takes them. While chats aren't saved they stay in memory.
@MainActor
final class ChatConversationStore: ObservableObject {
    /// When off, streams live only in memory and disappear when elfhub quits.
    @Published private(set) var isSavingChatsEnabled: Bool
    /// Off by default: screenshots can show anything on screen, so keeping
    /// them is the user's explicit choice. Only applies while chats are saved.
    @Published private(set) var isSavingScreenshotsEnabled: Bool
    /// On by default: a reply that drew is kept as a lesson once it finishes
    /// speaking. Off: only the reply's "Keep as lesson" keeps one. Lessons
    /// follow "Save chats" either way.
    @Published private(set) var isKeepingDrawnAnswersAsLessonsEnabled: Bool

    /// Every Elf's stream.
    let streamLibrary: ElfStreamLibrary
    /// The files attached to questions, beside their messages.
    let attachmentStore: ChatAttachmentStore
    private let userDefaults: UserDefaults

    private static let isSavingChatsEnabledKey = "isSavingChatsOnThisMacEnabled"
    private static let isSavingScreenshotsEnabledKey = "isSavingChatScreenshotsOnThisMacEnabled"
    private static let isKeepingDrawnAnswersAsLessonsEnabledKey = "isKeepingDrawnAnswersAsLessonsEnabled"

    /// `storageDirectoryURL`: the Streams folder; nil keeps every stream in memory (the unit-test host's default).
    init(
        storageDirectoryURL: URL? = ElfStreamLibrary.defaultStreamsDirectoryURL,
        userDefaults: UserDefaults = .standard
    ) {
        self.userDefaults = userDefaults
        let isSavingChatsEnabled = userDefaults.object(forKey: Self.isSavingChatsEnabledKey) as? Bool ?? true
        self.isSavingChatsEnabled = isSavingChatsEnabled
        self.isSavingScreenshotsEnabled = userDefaults.bool(forKey: Self.isSavingScreenshotsEnabledKey)
        self.isKeepingDrawnAnswersAsLessonsEnabled = userDefaults.object(forKey: Self.isKeepingDrawnAnswersAsLessonsEnabledKey) as? Bool ?? true
        let streamLibrary = ElfStreamLibrary(streamsDirectoryURL: storageDirectoryURL, savesChats: isSavingChatsEnabled)
        self.streamLibrary = streamLibrary
        self.attachmentStore = ChatAttachmentStore(
            attachmentsDirectoryURL: { [weak streamLibrary] streamIdentifier in
                streamLibrary?.attachmentsDirectoryURL(forElf: streamIdentifier)
            }
        )
    }

    // MARK: - Settings

    /// Off: the open streams carry on in memory and nothing more is written. On: they're written again from then on
    /// (what was said while off, and its files, stay in memory until quit).
    func setSavingChatsEnabled(_ enabled: Bool) {
        isSavingChatsEnabled = enabled
        userDefaults.set(enabled, forKey: Self.isSavingChatsEnabledKey)
        streamLibrary.setSavesChats(enabled)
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
    /// until the user deletes them (or the messages they belong to).
    func setSavingScreenshotsEnabled(_ enabled: Bool) {
        isSavingScreenshotsEnabled = enabled
        userDefaults.set(enabled, forKey: Self.isSavingScreenshotsEnabledKey)
    }

    /// Writes the screenshot a message was sent with (or a reply's marks were placed on) beside the message and returns
    /// its file name for `StoredChatMessage.screenshotFileName`; nil when screenshots aren't being kept, the stream lives
    /// in memory, or the write failed.
    func saveScreenshot(_ screenshotJPEGData: Data, forMessageWithIdentifier messageIdentifier: UUID, inStream streamIdentifier: String) -> String? {
        guard canSaveScreenshots,
              let messageFolderURL = messageFolderURL(forMessageWithIdentifier: messageIdentifier, inStream: streamIdentifier) else { return nil }
        let screenshotFileName = Self.screenshotFileName(forMessageWithIdentifier: messageIdentifier)
        do {
            try FileManager.default.createDirectory(at: messageFolderURL, withIntermediateDirectories: true)
            let savedScreenshotFileURL = messageFolderURL.appendingPathComponent(screenshotFileName)
            try screenshotJPEGData.write(to: savedScreenshotFileURL, options: .atomic)
            screenshotFileExistsByPath[savedScreenshotFileURL.path] = true
            return screenshotFileName
        } catch {
            print("⚠️ Chat history: couldn't save screenshot: \(error.localizedDescription)")
            return nil
        }
    }

    /// Whether each screenshot file is on disk, as last checked. The chat
    /// asks for every message on every redraw (each streamed word), and
    /// only this store adds or removes these files, so one check per file
    /// is enough until it does.
    private var screenshotFileExistsByPath: [String: Bool] = [:]

    /// The saved screenshot for a message, or nil if it has none or the file was deleted (e.g. with "Delete saved
    /// screenshots").
    func screenshotFileURL(for message: StoredChatMessage, inStream streamIdentifier: String) -> URL? {
        guard let screenshotFileName = message.screenshotFileName,
              screenshotFileName == Self.screenshotFileName(forMessageWithIdentifier: message.id),
              let messageFolderURL = messageFolderURL(forMessageWithIdentifier: message.id, inStream: streamIdentifier) else { return nil }
        let screenshotFileURL = messageFolderURL.appendingPathComponent(screenshotFileName)
        if let knownToExist = screenshotFileExistsByPath[screenshotFileURL.path] {
            return knownToExist ? screenshotFileURL : nil
        }
        let fileExists = FileManager.default.fileExists(atPath: screenshotFileURL.path)
        screenshotFileExistsByPath[screenshotFileURL.path] = fileExists
        return fileExists ? screenshotFileURL : nil
    }

    /// Messages were deleted or a stream cleared: the screenshot files checked so far are checked again.
    func forgetScreenshotFileChecks() {
        screenshotFileExistsByPath.removeAll()
    }

    /// Removes every saved screenshot in every stream; the messages stay.
    func deleteAllScreenshots() {
        for screenshotFileURL in everySavedScreenshotFileURL() {
            try? FileManager.default.removeItem(at: screenshotFileURL)
        }
        screenshotFileExistsByPath.removeAll()
        objectWillChange.send()
    }

    /// Disk space used by saved screenshots, shown in Settings.
    func screenshotStorageSizeInBytes() -> Int64 {
        everySavedScreenshotFileURL().reduce(Int64(0)) { totalSizeInBytes, screenshotFileURL in
            totalSizeInBytes + Int64((try? screenshotFileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    /// A message's screenshot is named after the message, so it's told apart from the attachments beside it.
    private static func screenshotFileName(forMessageWithIdentifier messageIdentifier: UUID) -> String {
        "\(messageIdentifier.uuidString).jpg"
    }

    private func messageFolderURL(forMessageWithIdentifier messageIdentifier: UUID, inStream streamIdentifier: String) -> URL? {
        streamLibrary.attachmentsDirectoryURL(forElf: streamIdentifier)?
            .appendingPathComponent(messageIdentifier.uuidString, isDirectory: true)
    }

    private func everySavedScreenshotFileURL() -> [URL] {
        streamLibrary.everyStreamSubfolderURL(named: "Attachments").flatMap { attachmentsFolderURL -> [URL] in
            let messageFolderURLs = (try? FileManager.default.contentsOfDirectory(at: attachmentsFolderURL, includingPropertiesForKeys: nil)) ?? []
            return messageFolderURLs.compactMap { messageFolderURL -> URL? in
                guard let messageIdentifier = UUID(uuidString: messageFolderURL.lastPathComponent) else { return nil }
                let screenshotFileURL = messageFolderURL.appendingPathComponent(Self.screenshotFileName(forMessageWithIdentifier: messageIdentifier))
                return FileManager.default.fileExists(atPath: screenshotFileURL.path) ? screenshotFileURL : nil
            }
        }
    }

    // MARK: - Lessons

    /// Lesson files kept only for this session (chats aren't saved, or the stream lives in memory), by
    /// `<stream>/<reply id>/<lesson id>/<file name>`.
    private var lessonFileDataKeptInMemory: [String: Data] = [:]

    /// The Lessons folders' disk work.
    var lessonFolderStorage = LessonFolderStorage()

    private func lessonDirectoryURL(lessonIdentifier: UUID, replyIdentifier: UUID, streamIdentifier: String) -> URL? {
        streamLibrary.lessonsDirectoryURL(forElf: streamIdentifier).map { lessonsRootDirectoryURL in
            LessonFolderStorage.lessonDirectoryURL(
                lessonsRootDirectoryURL: lessonsRootDirectoryURL,
                lessonIdentifier: lessonIdentifier,
                replyIdentifier: replyIdentifier
            )
        }
    }

    /// Stores a kept lesson's files beside its reply — on disk while the stream is saved, in memory for this session
    /// otherwise. False when the write failed.
    @discardableResult
    func saveLessonFiles(_ keptLessonFiles: SavedLessonKeeper.KeptLessonFiles, replyIdentifier: UUID, streamIdentifier: String) -> Bool {
        guard keptLessonFiles.fileDataByName.keys.allSatisfy(SavedLessonFileNames.isAcceptable) else { return false }
        guard let lessonDirectoryURL = lessonDirectoryURL(
            lessonIdentifier: keptLessonFiles.lesson.id,
            replyIdentifier: replyIdentifier,
            streamIdentifier: streamIdentifier
        ) else {
            keepLessonFilesInMemory(keptLessonFiles, replyIdentifier: replyIdentifier, streamIdentifier: streamIdentifier)
            return true
        }
        return lessonFolderStorage.writeLessonFiles(keptLessonFiles.fileDataByName, into: lessonDirectoryURL)
    }

    /// As `saveLessonFiles`, with the disk writes off the main actor (an
    /// automatic keep's, so the chat never waits on them).
    func saveLessonFilesOffTheMainActor(
        _ keptLessonFiles: SavedLessonKeeper.KeptLessonFiles,
        replyIdentifier: UUID,
        streamIdentifier: String
    ) async -> Bool {
        guard keptLessonFiles.fileDataByName.keys.allSatisfy(SavedLessonFileNames.isAcceptable) else { return false }
        guard let lessonDirectoryURL = lessonDirectoryURL(
            lessonIdentifier: keptLessonFiles.lesson.id,
            replyIdentifier: replyIdentifier,
            streamIdentifier: streamIdentifier
        ) else {
            keepLessonFilesInMemory(keptLessonFiles, replyIdentifier: replyIdentifier, streamIdentifier: streamIdentifier)
            return true
        }
        let lessonFolderStorage = lessonFolderStorage
        let fileDataByName = keptLessonFiles.fileDataByName
        return await Task.detached(priority: .utility) {
            lessonFolderStorage.writeLessonFiles(fileDataByName, into: lessonDirectoryURL)
        }.value
    }

    private func keepLessonFilesInMemory(_ keptLessonFiles: SavedLessonKeeper.KeptLessonFiles, replyIdentifier: UUID, streamIdentifier: String) {
        for (fileName, fileData) in keptLessonFiles.fileDataByName {
            lessonFileDataKeptInMemory[Self.lessonFileMemoryKey(
                fileName: fileName,
                lessonIdentifier: keptLessonFiles.lesson.id,
                replyIdentifier: replyIdentifier,
                streamIdentifier: streamIdentifier
            )] = fileData
        }
    }

    /// One of a lesson's files, from memory or disk; nil when it's gone.
    func lessonFileData(named fileName: String, lessonIdentifier: UUID, replyIdentifier: UUID, streamIdentifier: String) -> Data? {
        // No path is made from a name that isn't a lesson's own.
        guard SavedLessonFileNames.isAcceptable(fileName) else { return nil }
        let memoryKey = Self.lessonFileMemoryKey(
            fileName: fileName,
            lessonIdentifier: lessonIdentifier,
            replyIdentifier: replyIdentifier,
            streamIdentifier: streamIdentifier
        )
        if let fileDataKeptInMemory = lessonFileDataKeptInMemory[memoryKey] {
            return fileDataKeptInMemory
        }
        guard let lessonDirectoryURL = lessonDirectoryURL(
            lessonIdentifier: lessonIdentifier,
            replyIdentifier: replyIdentifier,
            streamIdentifier: streamIdentifier
        ) else { return nil }
        return try? Data(contentsOf: lessonDirectoryURL.appendingPathComponent(fileName))
    }

    /// Removes one lesson's files (its reply stays).
    func deleteLessonFiles(lessonIdentifier: UUID, replyIdentifier: UUID, streamIdentifier: String) {
        forgetLessonFilesKeptInMemory(lessonIdentifier: lessonIdentifier, replyIdentifier: replyIdentifier, streamIdentifier: streamIdentifier)
        if let lessonDirectoryURL = lessonDirectoryURL(lessonIdentifier: lessonIdentifier, replyIdentifier: replyIdentifier, streamIdentifier: streamIdentifier) {
            try? FileManager.default.removeItem(at: lessonDirectoryURL)
        }
    }

    /// As `deleteLessonFiles`, with the folder removed off the main actor.
    func deleteLessonFilesOffTheMainActor(lessonIdentifier: UUID, replyIdentifier: UUID, streamIdentifier: String) async {
        forgetLessonFilesKeptInMemory(lessonIdentifier: lessonIdentifier, replyIdentifier: replyIdentifier, streamIdentifier: streamIdentifier)
        guard let lessonDirectoryURL = lessonDirectoryURL(
            lessonIdentifier: lessonIdentifier,
            replyIdentifier: replyIdentifier,
            streamIdentifier: streamIdentifier
        ) else { return }
        await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: lessonDirectoryURL)
        }.value
    }

    /// Forgets the lesson files kept in memory for these messages (they were deleted) or for a whole stream (nil: it
    /// was cleared or removed).
    func forgetLessonFilesKeptInMemory(ofMessagesWithIdentifiers messageIdentifiers: Set<UUID>?, inStream streamIdentifier: String) {
        lessonFileDataKeptInMemory = lessonFileDataKeptInMemory.filter { memoryKey, _ in
            let keyParts = memoryKey.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
            guard keyParts.count == 3, String(keyParts[0]) == streamIdentifier else { return true }
            guard let messageIdentifiers else { return false }
            return !(UUID(uuidString: String(keyParts[1])).map(messageIdentifiers.contains) ?? false)
        }
    }

    private func forgetLessonFilesKeptInMemory(lessonIdentifier: UUID, replyIdentifier: UUID, streamIdentifier: String) {
        let folderKeyPrefix = Self.lessonFileMemoryKey(
            fileName: "",
            lessonIdentifier: lessonIdentifier,
            replyIdentifier: replyIdentifier,
            streamIdentifier: streamIdentifier
        )
        lessonFileDataKeptInMemory = lessonFileDataKeptInMemory.filter { !$0.key.hasPrefix(folderKeyPrefix) }
    }

    /// Space the lessons held in memory take (while "Save chats" is off).
    var lessonFilesKeptInMemorySizeInBytes: Int64 {
        lessonFileDataKeptInMemory.values.reduce(Int64(0)) { $0 + Int64($1.count) }
    }

    /// Whether a lesson's files are held in memory rather than on disk.
    func lessonIsKeptInMemory(lessonIdentifier: UUID, replyIdentifier: UUID, streamIdentifier: String) -> Bool {
        let folderKeyPrefix = Self.lessonFileMemoryKey(
            fileName: "",
            lessonIdentifier: lessonIdentifier,
            replyIdentifier: replyIdentifier,
            streamIdentifier: streamIdentifier
        )
        return lessonFileDataKeptInMemory.keys.contains { $0.hasPrefix(folderKeyPrefix) }
    }

    /// Space every lesson takes, on disk and in memory, for the total cap.
    func lessonStorageSizeInBytes() -> Int64 {
        lessonFilesKeptInMemorySizeInBytes
            + (LessonFolderStorage.sizeOfLessonFilesOnDiskInBytes(lessonsRootDirectoryURLs: streamLibrary.everyStreamSubfolderURL(named: "Lessons")) ?? 0)
    }

    /// As `lessonStorageSizeInBytes`, the folders measured off the main
    /// actor; nil when one couldn't be read.
    func lessonStorageSizeInBytesMeasuredOffTheMainActor() async -> Int64? {
        let lessonFilesKeptInMemorySizeInBytes = lessonFilesKeptInMemorySizeInBytes
        let lessonsRootDirectoryURLs = streamLibrary.everyStreamSubfolderURL(named: "Lessons")
        guard let sizeOnDiskInBytes = await Task.detached(priority: .utility, operation: {
            LessonFolderStorage.sizeOfLessonFilesOnDiskInBytes(lessonsRootDirectoryURLs: lessonsRootDirectoryURLs)
        }).value else { return nil }
        return lessonFilesKeptInMemorySizeInBytes + sizeOnDiskInBytes
    }

    private static func lessonFileMemoryKey(fileName: String, lessonIdentifier: UUID, replyIdentifier: UUID, streamIdentifier: String) -> String {
        "\(streamIdentifier)/\(replyIdentifier.uuidString)/\(lessonIdentifier.uuidString)/\(fileName)"
    }

    func revealStorageFolderInFinder() {
        guard let streamsDirectoryURL = streamLibrary.streamsDirectoryURL else { return }
        try? FileManager.default.createDirectory(at: streamsDirectoryURL, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([streamsDirectoryURL])
    }

    // MARK: - Message JSON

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
