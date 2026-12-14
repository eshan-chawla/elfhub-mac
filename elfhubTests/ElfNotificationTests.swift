//
//  ElfNotificationTests.swift
//  elfhubTests
//
//  Which task reports become macOS notifications, where a click on one
//  leads, and that the unit-test host never reaches the notification center.
//

import Foundation
import Testing
@testable import elfhub

@Suite(.serialized)
struct ElfNotificationTests {

    private func scheduledTask(status: ElfTaskStatus) -> ElfTask {
        var scheduledTask = ElfTask(
            elfIdentifier: "juniper",
            instruction: "check the flights",
            origin: .schedule(identifier: UUID(), revision: 1)
        )
        scheduledTask.status = status
        scheduledTask.result = ElfTaskResult(summary: "All good.", filePaths: [])
        scheduledTask.failureReason = "the site was down"
        return scheduledTask
    }

    @Test func aRouteSurvivesTheNotificationsUserInfo() {
        let chatRoute = ElfNotificationRoute.chat(conversationIdentifier: UUID())
        let elfWorkRoute = ElfNotificationRoute.elfWork(elfIdentifier: "juniper")
        #expect(ElfNotificationRoute(userInfo: chatRoute.userInfo) == chatRoute)
        #expect(ElfNotificationRoute(userInfo: elfWorkRoute.userInfo) == elfWorkRoute)
        #expect(ElfNotificationRoute(userInfo: [:]) == nil)
        #expect(ElfNotificationRoute(userInfo: ["route": "somewhere-else", "elfIdentifier": "juniper"]) == nil)
    }

    @Test func aScheduledTasksResultIsPosted() {
        for resultStatus in [ElfTaskStatus.done, ElfTaskStatus.failed] {
            let elfTask = scheduledTask(status: resultStatus)
            let notification = ElfNotificationPolicy.notification(forTaskReport: elfTask, elfName: "Juniper", isAppActive: true)
            #expect(notification?.title == elfTask.displayTitle)
            // The summary here is short and has nothing to mask, so the body is the whole report.
            #expect(notification?.body == ElfTaskReportText.report(for: elfTask, elfName: "Juniper"))
            #expect(notification?.route == .elfWork(elfIdentifier: "juniper"))
            let expectedSuffix = resultStatus == .done ? "done" : "failed"
            #expect(notification?.identifier == "task-\(elfTask.id.uuidString)-\(expectedSuffix)")
        }
    }

    @Test func aSummaryWithAKeyIsPostedWithTheKeyMasked() throws {
        let leakedKey = "sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789ABCDEF"
        var elfTask = scheduledTask(status: .done)
        elfTask.result = ElfTaskResult(summary: "The login worked with \(leakedKey) as the key.", filePaths: [])
        let notification = try #require(ElfNotificationPolicy.notification(forTaskReport: elfTask, elfName: "Juniper", isAppActive: true))
        #expect(!notification.body.contains("abcdefghijklmnop"))
        #expect(!notification.body.contains(leakedKey))
    }

    @Test func aLongSummaryIsPostedCutShortWithAnEllipsis() throws {
        var elfTask = scheduledTask(status: .done)
        elfTask.result = ElfTaskResult(summary: String(repeating: "word ", count: 400), filePaths: [])
        let notification = try #require(ElfNotificationPolicy.notification(forTaskReport: elfTask, elfName: "Juniper", isAppActive: true))
        #expect(notification.body.count <= 401)
        #expect(notification.body.hasSuffix("…"))

        var askingTask = ElfTask(elfIdentifier: "juniper", instruction: "book a hotel")
        askingTask.status = .needsInput
        askingTask.pendingQuestion = String(repeating: "which area? ", count: 200)
        let questionNotification = try #require(ElfNotificationPolicy.notification(forTaskReport: askingTask, elfName: "Juniper", isAppActive: false))
        #expect(questionNotification.body.count <= 401)
        #expect(questionNotification.body.hasSuffix("…"))
    }

    @Test func anOrdinaryTasksResultIsNotPosted() {
        var ordinaryTask = ElfTask(elfIdentifier: "juniper", instruction: "find flights", origin: .chat)
        ordinaryTask.status = .done
        #expect(ElfNotificationPolicy.notification(forTaskReport: ordinaryTask, elfName: "Juniper", isAppActive: false) == nil)
    }

    @Test func aCancelledScheduledTaskIsNotPosted() {
        let cancelledTask = scheduledTask(status: .cancelled)
        #expect(ElfNotificationPolicy.notification(forTaskReport: cancelledTask, elfName: "Juniper", isAppActive: false) == nil)
    }

    @Test func aQuestionIsPostedOnlyWhileElfhubIsntInFront() {
        var askingTask = ElfTask(elfIdentifier: "juniper", instruction: "book a hotel")
        askingTask.status = .needsInput
        askingTask.pendingQuestion = "which area?"
        #expect(ElfNotificationPolicy.notification(forTaskReport: askingTask, elfName: "Juniper", isAppActive: true) == nil)
        let notification = ElfNotificationPolicy.notification(forTaskReport: askingTask, elfName: "Juniper", isAppActive: false)
        #expect(notification?.title == "Juniper has a question")
        #expect(notification?.route == .elfWork(elfIdentifier: "juniper"))
    }

    @MainActor
    @Test func theTestHostGetsTheSilentPoster() {
        #expect(CompanionManager.makeNotificationPoster(isRunningUnitTests: true) is SilentNotificationPoster)
    }
}
