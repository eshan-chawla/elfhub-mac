//
//  LegacyChatReset.swift
//  elfhub
//
//  The one-time fresh start for the Elf streams: the chats saved before them
//  (`Conversations/`, which holds the chat files and, inside it, `Attachments/`,
//  `Screenshots/` and the kept lessons' `Lessons/`) are not carried over, so
//  the first launch of a build with streams moves that folder to the Trash,
//  once. The Trash and not a delete, so a mistake can be undone; nothing else
//  (Elfs, memory, files, schedules, kits) is touched. The caller passes the real
//  Application Support folder; the unit-test host never does.
//

import Foundation

nonisolated enum LegacyChatReset {
    /// Set once the reset has run (or found nothing to do), so it never looks again.
    static let didResetDefaultsKey = "legacyChatsWereResetForElfStreams"

    /// Where today's chats live under Application Support: the same path `ChatConversationStore` uses. The kept lessons are
    /// inside it (`LessonFolderStorage` roots them at `Conversations/Lessons`), so moving this one folder takes them too.
    static func legacyConversationsDirectoryURL(applicationSupportDirectoryURL: URL) -> URL {
        applicationSupportDirectoryURL
            .appendingPathComponent("elfhub", isDirectory: true)
            .appendingPathComponent("Conversations", isDirectory: true)
    }

    /// Moves the old chats (with their attachments, screenshots and lessons) to the Trash the first time it runs, and
    /// never again. When there are none, it only records that. A move that fails is tried again at the next launch.
    static func runOnce(
        applicationSupportDirectoryURL: URL,
        defaults: UserDefaults,
        moveToTrash: (URL) throws -> Void
    ) {
        guard !defaults.bool(forKey: didResetDefaultsKey) else { return }

        let conversationsDirectoryURL = legacyConversationsDirectoryURL(applicationSupportDirectoryURL: applicationSupportDirectoryURL)
        if FileManager.default.fileExists(atPath: conversationsDirectoryURL.path) {
            do {
                try moveToTrash(conversationsDirectoryURL)
            } catch {
                print("⚠️ Chat history: couldn't move the old chats to the Trash, will try again at the next launch: \(error.localizedDescription)")
                return
            }
        }
        defaults.set(true, forKey: didResetDefaultsKey)
    }
}
