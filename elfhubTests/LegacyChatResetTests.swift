//
//  LegacyChatResetTests.swift
//  elfhubTests
//
//  The one-time fresh start: the old chats' folder (attachments, screenshots and lessons
//  inside it) goes to the Trash once, and never again; with none there is nothing to
//  move, and a failed move is tried again at the next launch. Throwaway folders and a
//  throwaway UserDefaults suite; the Trash is replaced by a closure that records or
//  deletes, so no real folder is ever touched.
//

import Foundation
import Testing
@testable import elfhub

struct LegacyChatResetTests {
    private struct Fixture {
        let applicationSupportURL: URL
        let defaults: UserDefaults
        let suiteName: String

        var conversationsURL: URL { LegacyChatReset.legacyConversationsDirectoryURL(applicationSupportDirectoryURL: applicationSupportURL) }
        var elfsFolderURL: URL { applicationSupportURL.appendingPathComponent("elfhub/Elfs", isDirectory: true) }

        func cleanUp() {
            try? FileManager.default.removeItem(at: applicationSupportURL)
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    private func makeFixture(withOldChats: Bool) throws -> Fixture {
        let applicationSupportURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LegacyChatResetTests-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "LegacyChatResetTests-\(UUID().uuidString)"
        let fixture = Fixture(
            applicationSupportURL: applicationSupportURL,
            defaults: try #require(UserDefaults(suiteName: suiteName)),
            suiteName: suiteName
        )
        try FileManager.default.createDirectory(at: fixture.elfsFolderURL, withIntermediateDirectories: true)
        try Data("memory".utf8).write(to: fixture.elfsFolderURL.appendingPathComponent("user.md"))
        if withOldChats {
            for subfolder in ["Attachments/chat-1", "Lessons/chat-1/lesson-1", "Screenshots"] {
                try FileManager.default.createDirectory(
                    at: fixture.conversationsURL.appendingPathComponent(subfolder, isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
            try Data("{}".utf8).write(to: fixture.conversationsURL.appendingPathComponent("chat-1.json"))
            try Data("a".utf8).write(to: fixture.conversationsURL.appendingPathComponent("Attachments/chat-1/file.png"))
            try Data("b".utf8).write(to: fixture.conversationsURL.appendingPathComponent("Lessons/chat-1/lesson-1/screenshot.jpg"))
        }
        return fixture
    }

    @Test func theOldChatsAreMovedToTheTrashOnceWithTheirAttachmentsAndLessonsInside() throws {
        let fixture = try makeFixture(withOldChats: true)
        defer { fixture.cleanUp() }
        var movedURLs: [URL] = []

        LegacyChatReset.runOnce(
            applicationSupportDirectoryURL: fixture.applicationSupportURL,
            defaults: fixture.defaults,
            moveToTrash: { folderURL in
                movedURLs.append(folderURL)
                try FileManager.default.removeItem(at: folderURL)
            }
        )

        #expect(movedURLs == [fixture.conversationsURL], "the one folder that holds the chats, attachments and lessons")
        #expect(!FileManager.default.fileExists(atPath: fixture.conversationsURL.path))
        #expect(fixture.defaults.bool(forKey: "legacyChatsWereResetForElfStreams"))
        #expect(FileManager.default.fileExists(atPath: fixture.elfsFolderURL.appendingPathComponent("user.md").path), "nothing else is touched")
    }

    @Test func itNeverRunsAgainAndSoNeverMovesChatsMadeAfterwards() throws {
        let fixture = try makeFixture(withOldChats: true)
        defer { fixture.cleanUp() }
        var moveCount = 0
        let countingMove: (URL) throws -> Void = { folderURL in
            moveCount += 1
            try FileManager.default.removeItem(at: folderURL)
        }

        LegacyChatReset.runOnce(applicationSupportDirectoryURL: fixture.applicationSupportURL, defaults: fixture.defaults, moveToTrash: countingMove)
        // A folder with the same name appears again (an older build run, or a restored Trash): it is not ours to move now.
        try FileManager.default.createDirectory(at: fixture.conversationsURL, withIntermediateDirectories: true)
        LegacyChatReset.runOnce(applicationSupportDirectoryURL: fixture.applicationSupportURL, defaults: fixture.defaults, moveToTrash: countingMove)

        #expect(moveCount == 1)
        #expect(FileManager.default.fileExists(atPath: fixture.conversationsURL.path))
    }

    @Test func withNoOldChatsNothingIsMovedAndItIsRecordedAnyway() throws {
        let fixture = try makeFixture(withOldChats: false)
        defer { fixture.cleanUp() }
        var moveCount = 0

        LegacyChatReset.runOnce(
            applicationSupportDirectoryURL: fixture.applicationSupportURL,
            defaults: fixture.defaults,
            moveToTrash: { _ in moveCount += 1 }
        )

        #expect(moveCount == 0)
        #expect(fixture.defaults.bool(forKey: "legacyChatsWereResetForElfStreams"), "there is nothing to look for next time")
    }

    @Test func aMoveThatFailsIsTriedAgainAtTheNextLaunchAndLeavesTheChatsAlone() throws {
        let fixture = try makeFixture(withOldChats: true)
        defer { fixture.cleanUp() }
        struct TrashUnavailable: Error {}

        LegacyChatReset.runOnce(
            applicationSupportDirectoryURL: fixture.applicationSupportURL,
            defaults: fixture.defaults,
            moveToTrash: { _ in throw TrashUnavailable() }
        )

        #expect(!fixture.defaults.bool(forKey: "legacyChatsWereResetForElfStreams"))
        #expect(FileManager.default.fileExists(atPath: fixture.conversationsURL.appendingPathComponent("chat-1.json").path))

        var movedURLs: [URL] = []
        LegacyChatReset.runOnce(
            applicationSupportDirectoryURL: fixture.applicationSupportURL,
            defaults: fixture.defaults,
            moveToTrash: { folderURL in
                movedURLs.append(folderURL)
                try FileManager.default.removeItem(at: folderURL)
            }
        )
        #expect(movedURLs == [fixture.conversationsURL])
        #expect(fixture.defaults.bool(forKey: "legacyChatsWereResetForElfStreams"))
    }

    @Test func theFolderItLooksInIsTheOneTodaysChatStoreUses() {
        // ChatConversationStore's default is Application Support/elfhub/Conversations (its own default is a throwaway
        // folder in the unit-test host, so the path is spelled out here).
        let applicationSupportURL = URL(fileURLWithPath: "/tmp/example-application-support", isDirectory: true)

        let conversationsURL = LegacyChatReset.legacyConversationsDirectoryURL(applicationSupportDirectoryURL: applicationSupportURL)

        #expect(conversationsURL.path == "/tmp/example-application-support/elfhub/Conversations")
    }
}
