//
//  MouseHandOffCard.swift
//  elfhub
//
//  The mouse card: while the user works alongside the screen agent (it
//  presses and fills controls in its app through Accessibility; they type
//  or click in theirs), a step that needs the pointer or the keyboard waits
//  here for "Go ahead" (ScreenActionCoordinator.pendingMouseHandOff). "Not
//  now", or a minute without an answer, pauses the run for "continue".
//
//  Answered only by a click: the panel never takes the keyboard, so the
//  user's typing keeps going to their own app and can't answer it, and no
//  model output or spoken sentence answers it either. Clicks only count
//  after a short moment, so a click already on its way can't hand over the
//  mouse unseen. No fade or slide: it is there or it isn't. Like every
//  elfhub window it is left out of screenshots.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class MouseHandOffCardManager {
    private let screenActionCoordinator: ScreenActionCoordinator
    private var cardPanel: NSPanel?
    private var shownHandOffIdentifier: UUID?
    private var pendingHandOffSubscription: AnyCancellable?
    private var pendingUsersTurnSubscription: AnyCancellable?
    private var usersTurnCardPanel: NSPanel?
    private var shownUsersTurnIdentifier: UUID?

    init(screenActionCoordinator: ScreenActionCoordinator) {
        self.screenActionCoordinator = screenActionCoordinator
    }

    func startShowingCards() {
        pendingHandOffSubscription = screenActionCoordinator.$pendingMouseHandOff.sink { [weak self] pendingHandOff in
            self?.showCard(for: pendingHandOff)
        }
        pendingUsersTurnSubscription = screenActionCoordinator.$pendingUsersTurn.sink { [weak self] pendingUsersTurn in
            self?.showUsersTurnCard(for: pendingUsersTurn)
        }
    }

    /// The user's turn at a secret field: its words and Continue, in the
    /// same place and style as the mouse card, never taking the keyboard
    /// (the user types the secret into their page).
    private func showUsersTurnCard(for pendingUsersTurn: PendingUsersTurn?) {
        guard let pendingUsersTurn else {
            usersTurnCardPanel?.orderOut(nil)
            usersTurnCardPanel = nil
            shownUsersTurnIdentifier = nil
            return
        }
        guard pendingUsersTurn.id != shownUsersTurnIdentifier else { return }
        usersTurnCardPanel?.orderOut(nil)
        shownUsersTurnIdentifier = pendingUsersTurn.id
        let cardView = UsersTurnCardView(
            pendingUsersTurn: pendingUsersTurn,
            onContinue: { [weak self] in self?.screenActionCoordinator.continueUsersTurn() }
        )
        usersTurnCardPanel = Self.floatingCardPanel(hosting: MouseHandOffFirstClickHostingView(rootView: cardView))
    }

    /// A borderless panel over every app that never becomes key, near the
    /// screen under the mouse.
    private static func floatingCardPanel<Content: View>(hosting hostingView: MouseHandOffFirstClickHostingView<Content>) -> NSPanel? {
        let mouseLocation = NSEvent.mouseLocation
        let screenUnderMouse = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let visibleScreenFrame = screenUnderMouse?.visibleFrame else { return nil }
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        let panelSize = CGSize(width: ScreenActionApprovalPanelPlacement.panelWidth, height: max(hostingView.fittingSize.height, 110))
        let panelOrigin = ScreenActionApprovalPanelPlacement.panelOrigin(panelSize: panelSize, visibleScreenFrame: visibleScreenFrame, targetPoint: nil)
        let cardPanel = NSPanel(
            contentRect: NSRect(origin: panelOrigin, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        cardPanel.isFloatingPanel = true
        cardPanel.level = .floating
        cardPanel.isOpaque = false
        cardPanel.backgroundColor = .clear
        cardPanel.hasShadow = false
        cardPanel.hidesOnDeactivate = false
        cardPanel.isExcludedFromWindowsMenu = true
        cardPanel.becomesKeyOnlyIfNeeded = true
        cardPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        cardPanel.contentView = hostingView
        cardPanel.orderFrontRegardless()
        return cardPanel
    }

    private func showCard(for pendingHandOff: PendingMouseHandOff?) {
        guard let pendingHandOff else {
            closeCard()
            return
        }
        guard pendingHandOff.id != shownHandOffIdentifier else { return }
        closeCard()
        shownHandOffIdentifier = pendingHandOff.id
        let mouseLocation = NSEvent.mouseLocation
        let screenUnderMouse = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let visibleScreenFrame = screenUnderMouse?.visibleFrame else { return }

        let cardView = MouseHandOffCardView(
            pendingHandOff: pendingHandOff,
            onGoAhead: { [weak self] in self?.screenActionCoordinator.answerMouseHandOff(goAhead: true) },
            onNotNow: { [weak self] in self?.screenActionCoordinator.answerMouseHandOff(goAhead: false) }
        )
        let hostingView = MouseHandOffFirstClickHostingView(rootView: cardView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        let panelSize = CGSize(width: ScreenActionApprovalPanelPlacement.panelWidth, height: max(hostingView.fittingSize.height, 110))
        let panelOrigin = ScreenActionApprovalPanelPlacement.panelOrigin(
            panelSize: panelSize,
            visibleScreenFrame: visibleScreenFrame,
            targetPoint: nil
        )
        let cardPanel = NSPanel(
            contentRect: NSRect(origin: panelOrigin, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        cardPanel.isFloatingPanel = true
        cardPanel.level = .floating
        cardPanel.isOpaque = false
        cardPanel.backgroundColor = .clear
        cardPanel.hasShadow = false
        cardPanel.hidesOnDeactivate = false
        cardPanel.isExcludedFromWindowsMenu = true
        cardPanel.becomesKeyOnlyIfNeeded = true
        cardPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        cardPanel.contentView = hostingView
        // Shown over every app without becoming key: the user's keys stay
        // with their app.
        cardPanel.orderFrontRegardless()
        self.cardPanel = cardPanel
    }

    private func closeCard() {
        cardPanel?.orderOut(nil)
        cardPanel = nil
        shownHandOffIdentifier = nil
    }
}

/// The card never activates elfhub, so the first click on it lands while
/// another app is active.
private final class MouseHandOffFirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The user's turn at a secret field: what to enter where (never a value)
/// and Continue. The run also picks up by itself when the page moves on.
struct UsersTurnCardView: View {
    let pendingUsersTurn: PendingUsersTurn
    let onContinue: () -> Void

    @State private var acceptsAnswers = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(pendingUsersTurn.text)
                .font(DS.Typography.bodyMedium)
                .foregroundColor(DS.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Button("Continue", action: onContinue)
                .dsPrimaryButtonStyle(isFullWidth: true, size: .small)
                .disabled(!acceptsAnswers)
                .pointerCursor(isEnabled: acceptsAnswers)

            Text("Pauses by itself after 10 minutes.")
                .font(DS.Typography.micro)
                .foregroundColor(DS.Colors.textTertiary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(16)
        .frame(width: ScreenActionApprovalPanelPlacement.panelWidth - 24)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.dialog, style: .continuous)
                .fill(DS.Colors.surface1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.dialog, style: .continuous)
                .strokeBorder(DS.Colors.borderSubtle, lineWidth: 1)
        )
        .dsShadow(.large)
        .padding(12)
        .task(id: pendingUsersTurn.id) {
            acceptsAnswers = false
            try? await Task.sleep(for: .seconds(ScreenActionApprovalPopupView.answerArmingDelaySeconds))
            acceptsAnswers = true
        }
    }
}

struct MouseHandOffCardView: View {
    let pendingHandOff: PendingMouseHandOff
    let onGoAhead: () -> Void
    let onNotNow: () -> Void

    @State private var acceptsAnswers = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("The Elf needs your mouse and keyboard for a moment")
                    .font(DS.Typography.bodyMedium)
                    .foregroundColor(DS.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Next: \(pendingHandOff.stepDescription)")
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textSecondary)
                    .lineLimit(2)
            }

            HStack(spacing: 8) {
                Button("Go ahead", action: onGoAhead)
                    .dsPrimaryButtonStyle(isFullWidth: true, size: .small)
                    .disabled(!acceptsAnswers)
                    .pointerCursor(isEnabled: acceptsAnswers)

                Button("Not now", action: onNotNow)
                    .dsSecondaryButtonStyle(isFullWidth: true, size: .small)
                    .pointerCursor()
            }

            Text("Pauses by itself after a minute.")
                .font(DS.Typography.micro)
                .foregroundColor(DS.Colors.textTertiary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(16)
        .frame(width: ScreenActionApprovalPanelPlacement.panelWidth - 24)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.dialog, style: .continuous)
                .fill(DS.Colors.surface1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.dialog, style: .continuous)
                .strokeBorder(DS.Colors.borderSubtle, lineWidth: 1)
        )
        .dsShadow(.large)
        .padding(12)
        .task(id: pendingHandOff.id) {
            acceptsAnswers = false
            try? await Task.sleep(for: .seconds(ScreenActionApprovalPopupView.answerArmingDelaySeconds))
            acceptsAnswers = true
        }
    }
}
