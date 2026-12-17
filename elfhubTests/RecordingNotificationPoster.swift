//
//  RecordingNotificationPoster.swift
//  elfhubTests
//
//  A notification poster that only remembers what it was asked, so tests can
//  check what would have been shown without touching the system's
//  notification center. A test can make it report a notification permission
//  and fail its posts, to see how the schedules cope with either.
//

import Foundation
@testable import elfhub

@MainActor
final class RecordingNotificationPoster: ElfNotificationPosting {
    /// What would really have been shown; a post that is made to fail isn't here.
    private(set) var postedNotifications: [ElfNotification] = []
    /// Every post asked for, whether or not it went through.
    private(set) var attemptedNotifications: [ElfNotification] = []
    private(set) var permissionRequestCount = 0
    private(set) var permissionReadCount = 0
    var permissionToReport: ElfNotificationPermission = .allowed
    /// Set to `.notPosted` to act as a denied permission or a failed `add`.
    var postResultToReturn: ElfNotificationPostResult = .posted

    func requestPermissionIfNotYetAsked() {
        permissionRequestCount += 1
    }

    func currentPermission() async -> ElfNotificationPermission {
        permissionReadCount += 1
        return permissionToReport
    }

    /// Called as a post starts, before it answers: lets a test see what happens first or change things while it is in flight.
    var onPostStarted: (() -> Void)?

    func post(_ notification: ElfNotification) async -> ElfNotificationPostResult {
        onPostStarted?()
        attemptedNotifications.append(notification)
        if postResultToReturn == .posted { postedNotifications.append(notification) }
        return postResultToReturn
    }
}
