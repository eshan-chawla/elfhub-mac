//
//  ElfNotifications.swift
//  elfhub
//
//  macOS notifications for what an Elf has to tell the user while elfhub
//  isn't in front: a scheduled task's result, or a question a task asks.
//  Everything goes through ElfNotificationPosting, so the unit-test host
//  gets a poster that does nothing and never reaches the notification
//  center (no permission prompt, no post).
//

import AppKit
import Foundation
import UserNotifications

/// Where a click on a notification leads.
nonisolated enum ElfNotificationRoute: Equatable, Sendable {
    case chat(conversationIdentifier: UUID)
    case elfWork(elfIdentifier: String)

    private static let routeKey = "route"
    private static let conversationIdentifierKey = "conversationIdentifier"
    private static let elfIdentifierKey = "elfIdentifier"

    /// What the notification carries so a click can find its way back here.
    var userInfo: [String: String] {
        switch self {
        case .chat(let conversationIdentifier):
            return [Self.routeKey: "chat", Self.conversationIdentifierKey: conversationIdentifier.uuidString]
        case .elfWork(let elfIdentifier):
            return [Self.routeKey: "elfWork", Self.elfIdentifierKey: elfIdentifier]
        }
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let routeName = userInfo[Self.routeKey] as? String else { return nil }
        switch routeName {
        case "chat":
            guard let conversationIdentifierText = userInfo[Self.conversationIdentifierKey] as? String,
                  let conversationIdentifier = UUID(uuidString: conversationIdentifierText) else { return nil }
            self = .chat(conversationIdentifier: conversationIdentifier)
        case "elfWork":
            guard let elfIdentifier = userInfo[Self.elfIdentifierKey] as? String else { return nil }
            self = .elfWork(elfIdentifier: elfIdentifier)
        default:
            return nil
        }
    }
}

nonisolated struct ElfNotification: Equatable, Sendable {
    let identifier: String
    let title: String
    let body: String
    let route: ElfNotificationRoute
}

@MainActor
protocol ElfNotificationPosting: AnyObject {
    /// Asks the system for permission only the first time; later calls do nothing.
    func requestPermissionIfNotYetAsked()
    func post(_ notification: ElfNotification)
}

/// The real poster. It touches `UNUserNotificationCenter.current()` only
/// inside its methods, never in `init`.
@MainActor
final class UserNotificationCenterPoster: NSObject, ElfNotificationPosting, UNUserNotificationCenterDelegate {
    var onOpen: ((ElfNotificationRoute) -> Void)?

    /// Makes this the center's delegate so a click on a notification, and a
    /// notification arriving while elfhub is open, reach this poster.
    func startHandlingClicks() {
        UNUserNotificationCenter.current().delegate = self
    }

    func requestPermissionIfNotYetAsked() {
        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.getNotificationSettings { notificationSettings in
            guard notificationSettings.authorizationStatus == .notDetermined else { return }
            notificationCenter.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    func post(_ notification: ElfNotification) {
        let notificationContent = UNMutableNotificationContent()
        notificationContent.title = notification.title
        notificationContent.body = notification.body
        notificationContent.sound = .default
        notificationContent.userInfo = notification.route.userInfo
        // No trigger: delivered right away.
        let notificationRequest = UNNotificationRequest(identifier: notification.identifier, content: notificationContent, trigger: nil)
        UNUserNotificationCenter.current().add(notificationRequest)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard let route = ElfNotificationRoute(userInfo: response.notification.request.content.userInfo) else { return }
        await MainActor.run { onOpen?(route) }
    }
}

/// Used by the unit-test host: does nothing.
@MainActor
final class SilentNotificationPoster: ElfNotificationPosting {
    func requestPermissionIfNotYetAsked() {}
    func post(_ notification: ElfNotification) {}
}

nonisolated enum ElfNotificationPolicy {
    /// A scheduled task's result is always worth a notification (nobody
    /// asked for it at the moment it arrives); a question is, for any task,
    /// but only while elfhub isn't in front, since otherwise the user sees it.
    static func notification(forTaskReport elfTask: ElfTask, elfName: String, isAppActive: Bool) -> ElfNotification? {
        let route = ElfNotificationRoute.elfWork(elfIdentifier: elfTask.elfIdentifier)
        switch elfTask.status {
        case .done, .failed:
            guard case .schedule = elfTask.origin else { return nil }
            let resultName = elfTask.status == .done ? "done" : "failed"
            return ElfNotification(
                identifier: "task-\(elfTask.id.uuidString)-\(resultName)",
                title: elfTask.displayTitle,
                body: notificationBody(forTaskReport: elfTask, elfName: elfName),
                route: route
            )
        case .needsInput:
            guard !isAppActive else { return nil }
            return ElfNotification(
                identifier: "task-\(elfTask.id.uuidString)-question",
                title: "\(elfName) has a question",
                body: notificationBody(forTaskReport: elfTask, elfName: elfName),
                route: route
            )
        case .queued, .running, .cancelled:
            return nil
        }
    }

    /// Notification Center stores bodies and may show them on the lock screen,
    /// so the model's words go out masked and short. The full report stays in
    /// the chat and on the task card.
    static let maximumBodyCharacters = 400

    private static func notificationBody(forTaskReport elfTask: ElfTask, elfName: String) -> String {
        let fullReportText = ElfTaskReportText.report(for: elfTask, elfName: elfName)
        let redactedBody = ErrorReportRedactor.redactedPrefix(
            fullReportText, keepingCharacters: maximumBodyCharacters, redactingCharacters: 4_000
        )
        // redactedPrefix cuts at the character count; the source was longer if it could have produced more.
        let wasCut = fullReportText.count > maximumBodyCharacters
        return wasCut ? redactedBody + "…" : redactedBody
    }
}
