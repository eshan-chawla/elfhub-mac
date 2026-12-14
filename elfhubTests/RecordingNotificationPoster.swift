//
//  RecordingNotificationPoster.swift
//  elfhubTests
//
//  A notification poster that only remembers what it was asked, so tests can
//  check what would have been shown without touching the system's
//  notification center.
//

import Foundation
@testable import elfhub

@MainActor
final class RecordingNotificationPoster: ElfNotificationPosting {
    private(set) var postedNotifications: [ElfNotification] = []
    private(set) var permissionRequestCount = 0

    func requestPermissionIfNotYetAsked() {
        permissionRequestCount += 1
    }

    func post(_ notification: ElfNotification) {
        postedNotifications.append(notification)
    }
}
