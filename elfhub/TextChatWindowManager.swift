//
//  TextChatWindowManager.swift
//  elfhub
//
//  Opens the compact text-chat window (from the menu bar panel). It shares
//  the app's single TextChatViewModel with the main window's Chat section, so
//  both show the selected Elf's stream, with a compact Elf switcher on top.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class TextChatWindowManager: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    /// For the window's Elf switcher (the roster, the selection, the profile).
    private unowned let companionManager: CompanionManager
    private let textChatViewModel: TextChatViewModel

    init(companionManager: CompanionManager, textChatViewModel: TextChatViewModel) {
        self.companionManager = companionManager
        self.textChatViewModel = textChatViewModel
        super.init()
    }

    /// Whether the compact chat window is on screen now: open, not in the
    /// Dock and not wholly covered or on another Space.
    var isWindowOnScreen: Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hostingView = NSHostingView(rootView: CompactChatWindowContent(companionManager: companionManager, textChatViewModel: textChatViewModel))

        let chatWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 560),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        chatWindow.title = String(localized: "elfhub chat", comment: "Title of the compact chat window.")
        chatWindow.contentView = hostingView
        chatWindow.isReleasedWhenClosed = false
        chatWindow.center()
        chatWindow.delegate = self

        window = chatWindow
        chatWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

/// The compact chat window: the compact Elf switcher above the selected Elf's stream.
private struct CompactChatWindowContent: View {
    let companionManager: CompanionManager
    let textChatViewModel: TextChatViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                ElfSwitcher(
                    companionManager: companionManager,
                    style: .compact,
                    onOpenProfile: { elfIdentifier in companionManager.openElfProfile(elfIdentifier: elfIdentifier) }
                )
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(DS.Colors.background)
            Divider().background(DS.Colors.borderSubtle)
            TextChatView(viewModel: textChatViewModel)
        }
    }
}
