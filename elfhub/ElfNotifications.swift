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
import os
import UserNotifications

/// Where a click on a notification leads.
nonisolated enum ElfNotificationRoute: Equatable, Sendable {
    case chat(conversationIdentifier: UUID)
    case elfWork(elfIdentifier: String)
    /// A message in an Elf's stream (a report that came while another Elf was selected): a click selects that Elf,
    /// when switching is allowed, and shows the message.
    case streamMessage(elfIdentifier: String, messageIdentifier: UUID)

    private static let routeKey = "route"
    private static let conversationIdentifierKey = "conversationIdentifier"
    private static let elfIdentifierKey = "elfIdentifier"
    private static let messageIdentifierKey = "messageIdentifier"

    /// What the notification carries so a click can find its way back here.
    var userInfo: [String: String] {
        switch self {
        case .chat(let conversationIdentifier):
            return [Self.routeKey: "chat", Self.conversationIdentifierKey: conversationIdentifier.uuidString]
        case .elfWork(let elfIdentifier):
            return [Self.routeKey: "elfWork", Self.elfIdentifierKey: elfIdentifier]
        case .streamMessage(let elfIdentifier, let messageIdentifier):
            return [
                Self.routeKey: "streamMessage",
                Self.elfIdentifierKey: elfIdentifier,
                Self.messageIdentifierKey: messageIdentifier.uuidString,
            ]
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
        case "streamMessage":
            guard let elfIdentifier = userInfo[Self.elfIdentifierKey] as? String,
                  let messageIdentifierText = userInfo[Self.messageIdentifierKey] as? String,
                  let messageIdentifier = UUID(uuidString: messageIdentifierText) else { return nil }
            self = .streamMessage(elfIdentifier: elfIdentifier, messageIdentifier: messageIdentifier)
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

/// Whether the user lets elfhub show notifications (provisional and ephemeral grants count as allowed).
nonisolated enum ElfNotificationPermission: Equatable, Sendable {
    case allowed
    case denied
    case notDetermined
}

/// Whether a notification was handed to the system. Not posted: the permission isn't granted, or adding it failed.
nonisolated enum ElfNotificationPostResult: Equatable, Sendable {
    case posted
    case notPosted
}

@MainActor
protocol ElfNotificationPosting: AnyObject {
    /// Asks the system for permission only the first time; later calls do nothing.
    func requestPermissionIfNotYetAsked()
    /// What the user has allowed, read from the system's notification settings.
    func currentPermission() async -> ElfNotificationPermission
    /// Never throws: a notification that couldn't be shown comes back as `.notPosted`, so the caller can keep it visible.
    func post(_ notification: ElfNotification) async -> ElfNotificationPostResult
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

    func currentPermission() async -> ElfNotificationPermission {
        let notificationSettings = await UNUserNotificationCenter.current().notificationSettings()
        return ElfNotificationPermission(authorizationStatus: notificationSettings.authorizationStatus)
    }

    func post(_ notification: ElfNotification) async -> ElfNotificationPostResult {
        // Without permission the system drops the request without a word, so it is not even tried.
        guard await currentPermission() == .allowed else {
            // The identifier names the schedule or task; the notification's own words are never logged.
            companionLogger.error("A notification wasn't posted because notifications aren't allowed: \(notification.identifier, privacy: .public)")
            return .notPosted
        }
        let notificationContent = UNMutableNotificationContent()
        notificationContent.title = notification.title
        notificationContent.body = notification.body
        notificationContent.sound = .default
        notificationContent.userInfo = notification.route.userInfo
        // No trigger: delivered right away.
        let notificationRequest = UNNotificationRequest(identifier: notification.identifier, content: notificationContent, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(notificationRequest)
            return .posted
        } catch {
            companionLogger.error("A notification couldn't be added: \(notification.identifier, privacy: .public) — \(error.localizedDescription, privacy: .public)")
            return .notPosted
        }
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
    func currentPermission() async -> ElfNotificationPermission { .allowed }
    func post(_ notification: ElfNotification) async -> ElfNotificationPostResult { .posted }
}

extension ElfNotificationPermission {
    init(authorizationStatus: UNAuthorizationStatus) {
        switch authorizationStatus {
        case .denied: self = .denied
        case .notDetermined: self = .notDetermined
        default: self = .allowed
        }
    }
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
            // A task parked on an approval card was already notified when it parked
            // (`notification(forApprovalCardOf:)`), whether or not elfhub was in front.
            guard !isAppActive, elfTask.pendingEffectApproval == nil else { return nil }
            return ElfNotification(
                identifier: "task-\(elfTask.id.uuidString)-question",
                title: String(
                    localized: "\(elfName) has a question",
                    comment: "Notification title when a background task asks the user; the Elf's name."
                ),
                body: notificationBody(forTaskReport: elfTask, elfName: elfName),
                route: route
            )
        case .queued, .running, .cancelled:
            return nil
        }
    }

    /// A background task parked on an approval card: always worth a
    /// notification, since it waits for the user with no time limit. It says
    /// only who needs an OK and where to answer — never the plain words or the
    /// payload (an event's title, a command's arguments): Notification Center
    /// keeps bodies and may show them on the lock screen. A click opens the
    /// chat it came from, where the card is, else the Elf's Work tab.
    static func notification(forApprovalCardOf elfTask: ElfTask, request: ElfEffectApprovalRequest, elfName: String) -> ElfNotification {
        let route: ElfNotificationRoute = elfTask.originConversationIdentifier.map { .chat(conversationIdentifier: $0) }
            ?? .elfWork(elfIdentifier: elfTask.elfIdentifier)
        return ElfNotification(
            identifier: "task-\(elfTask.id.uuidString)-approval-\(request.id.uuidString)",
            title: String(
                localized: "\(elfName) needs your OK",
                comment: "Notification title when a background task waits on an approval card."
            ),
            body: approvalCardNotificationBody,
            route: route
        )
    }

    /// A background report of an Elf that isn't the selected one: it isn't spoken, so it is always notified, whether
    /// or not elfhub is in front. It says only which Elf has something and that it waits in elfhub — never the
    /// report's or the question's words, nor the task's title (both can name an effect: what was sent, booked or
    /// deleted), since Notification Center keeps bodies and may show them on the lock screen. A click selects that
    /// Elf and shows the message in its stream. A parked card was notified when it parked; nothing more is posted.
    static func notification(
        forReportOfAnElfNotSelected elfTask: ElfTask,
        elfName: String,
        reportMessageIdentifier: UUID?
    ) -> ElfNotification? {
        let route: ElfNotificationRoute = reportMessageIdentifier.map {
            .streamMessage(elfIdentifier: elfTask.elfIdentifier, messageIdentifier: $0)
        } ?? .elfWork(elfIdentifier: elfTask.elfIdentifier)
        switch elfTask.status {
        case .done, .failed:
            return ElfNotification(
                identifier: "task-\(elfTask.id.uuidString)-\(elfTask.status == .done ? "done" : "failed")",
                title: String(
                    localized: "\(elfName) has a report",
                    comment: "Notification title when a background task of an Elf that isn't the selected one ends; the Elf's name."
                ),
                body: reportOfAnElfNotSelectedNotificationBody,
                route: route
            )
        case .needsInput:
            guard elfTask.pendingEffectApproval == nil else { return nil }
            return ElfNotification(
                identifier: "task-\(elfTask.id.uuidString)-question",
                title: String(
                    localized: "\(elfName) has a question",
                    comment: "Notification title when a background task asks the user; the Elf's name."
                ),
                body: questionOfAnElfNotSelectedNotificationBody,
                route: route
            )
        case .queued, .running, .cancelled:
            return nil
        }
    }

    static let reportOfAnElfNotSelectedNotificationBody = String(
        localized: "It's waiting in its stream in elfhub.",
        comment: "Notification body when an Elf that isn't the selected one has a report; never the report's words."
    )

    static let questionOfAnElfNotSelectedNotificationBody = String(
        localized: "Answer it in its stream in elfhub.",
        comment: "Notification body when an Elf that isn't the selected one asks a question; never the question's words."
    )

    static let approvalCardNotificationBody = String(
        localized: "Allow it or not on its card in elfhub.",
        comment: "Notification body when a background task waits on an approval card."
    )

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
