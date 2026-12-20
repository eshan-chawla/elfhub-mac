//
//  WhatsNewSheet.swift
//  elfhub
//
//  The What's new sheet (WhatsNew.swift has the model and the rules): one
//  page at a time — a symbol, a title, a few sentences, the page's setup
//  step shown inline, and its buttons — with page dots, Back, and Next or
//  Done. Skip, Done and closing (Esc) end the walk; whether that records the
//  release as seen is `WhatsNewPresentation.marksSeenWhenClosed` (a
//  developer preview never does). A page's own button only pauses it: the
//  sidebar's "Continue What's new" opens it again on the next page. Pages
//  swap in place: the page index is plain state, never changed inside an
//  animation, so nothing slides or fades. Next or Done is the sheet's one primary button; a page's own
//  buttons are secondary. None of them sends anything (MainAppView passes
//  them to `CompanionManager.performWhatsNewAction`).
//

import SwiftUI

struct WhatsNewSheet: View {
    let presentation: WhatsNewPresentation
    /// For setup steps that act on the app (the language page's Relaunch now).
    @ObservedObject var companionManager: CompanionManager
    /// A page's button was pressed (never a setup step, which is inline).
    let onAction: (WhatsNewAction) -> Void
    /// Skip, Done or Esc.
    let onClose: () -> Void
    /// The page shown now, so a walk left part way continues there.
    let onPageShown: (Int) -> Void

    @State private var shownPageIndex: Int

    init(
        presentation: WhatsNewPresentation,
        companionManager: CompanionManager,
        onAction: @escaping (WhatsNewAction) -> Void,
        onClose: @escaping () -> Void,
        onPageShown: @escaping (Int) -> Void
    ) {
        self.presentation = presentation
        self.companionManager = companionManager
        self.onAction = onAction
        self.onClose = onClose
        self.onPageShown = onPageShown
        // A walk continued from the sidebar opens on its page.
        _shownPageIndex = State(initialValue: min(max(presentation.startPageIndex, 0), max(presentation.shownPages.count - 1, 0)))
    }

    private var shownPages: [WhatsNewPresentation.ShownPage] {
        presentation.shownPages
    }

    private var isOnLastPage: Bool {
        shownPageIndex >= shownPages.count - 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if shownPages.indices.contains(shownPageIndex) {
                header(for: shownPages[shownPageIndex])
                Divider().background(DS.Colors.borderSubtle)
                WhatsNewPageView(shownPage: shownPages[shownPageIndex], companionManager: companionManager, onAction: onAction)
                    // A fresh page each time, so an inline setup starts anew.
                    .id(shownPages[shownPageIndex].id)
                    .padding(DS.Spacing.xxl)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            Divider().background(DS.Colors.borderSubtle)
            footer
        }
        .frame(width: 560)
        .frame(minHeight: 460)
        .background(DS.Colors.background)
        .tint(DS.Colors.controlTint)
        // Esc closes it on every page, the last one (which has no Skip) too:
        // a hidden Cancel button, and the exit command for when a control
        // inside the page has the keyboard.
        .background {
            Button("", action: onClose)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .onExitCommand(perform: onClose)
        // VoiceOver hears the new page's title: the page swaps in place, so
        // nothing else would tell it the page changed.
        .onChange(of: shownPageIndex) { _, newShownPageIndex in
            onPageShown(newShownPageIndex)
            guard shownPages.indices.contains(newShownPageIndex) else { return }
            AccessibilityNotification.Announcement(shownPages[newShownPageIndex].page.title).post()
        }
        .onAppear { onPageShown(shownPageIndex) }
    }

    private func header(for shownPage: WhatsNewPresentation.ShownPage) -> some View {
        HStack(alignment: .center, spacing: DS.Spacing.sm) {
            Text(String(localized: "What's new in \(shownPage.releaseVersion)", comment: "What's new sheet: the label at its top; a version such as 0.3.0."))
                .font(DS.Typography.label)
                .dsLabelStyle()
                .foregroundColor(DS.Colors.textTertiary)
            if presentation.reason == .developerPreview {
                DSStatusBadge(text: String(
                    localized: "Preview",
                    comment: "What's new sheet: badge when a developer previews it; it isn't recorded as seen."
                ), tone: .neutral)
                .help(String(localized: "A preview: closing it doesn't mark this release as seen.", comment: "What's new sheet: tooltip of the Preview badge."))
            }
            Spacer(minLength: DS.Spacing.sm)
            if !isOnLastPage {
                Button(String(localized: "Skip", comment: "What's new sheet: closes it before the last page.")) { onClose() }
                    .dsGhostButtonStyle(size: .small)
                    .pointerCursor()
            }
        }
        .padding(.horizontal, DS.Spacing.xxl)
        .padding(.vertical, DS.Spacing.md)
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: DS.Spacing.sm) {
            WhatsNewPageDots(pageCount: shownPages.count, shownPageIndex: shownPageIndex)
            Spacer(minLength: DS.Spacing.sm)
            if shownPageIndex > 0 {
                Button(String(localized: "Back", comment: "What's new sheet: shows the page before.")) { shownPageIndex -= 1 }
                    .dsSecondaryButtonStyle(size: .small)
                    .pointerCursor()
            }
            if isOnLastPage {
                Button(String(localized: "Done", comment: "What's new sheet: closes it on the last page.")) { onClose() }
                    .dsPrimaryButtonStyle(size: .small)
                    .keyboardShortcut(.defaultAction)
                    .pointerCursor()
            } else {
                Button(String(localized: "Next", comment: "What's new sheet: shows the next page.")) { shownPageIndex += 1 }
                    .dsPrimaryButtonStyle(size: .small)
                    .keyboardShortcut(.defaultAction)
                    .pointerCursor()
            }
        }
        .padding(.horizontal, DS.Spacing.xxl)
        .padding(.vertical, DS.Spacing.lg)
    }
}

/// One page: its symbol, title, words, its setup step inline and its buttons.
private struct WhatsNewPageView: View {
    let shownPage: WhatsNewPresentation.ShownPage
    let companionManager: CompanionManager
    let onAction: (WhatsNewAction) -> Void

    private var setupStep: WhatsNewSetupStep? {
        for action in shownPage.page.actions {
            if case .setup(let setupStep) = action { return setupStep }
        }
        return nil
    }

    private var buttonActions: [WhatsNewAction] {
        shownPage.page.actions.filter { !$0.isSetupStep }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.lg) {
            Image(systemName: shownPage.page.symbolName)
                .font(DS.Typography.icon(.hero))
                .foregroundColor(DS.Colors.accentText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                Text(shownPage.page.title)
                    .font(DS.Typography.headingMedium)
                    .foregroundColor(DS.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(shownPage.page.body)
                    .font(DS.Typography.body)
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let setupStep {
                WhatsNewSetupStepView(setupStep: setupStep, companionManager: companionManager, onAction: onAction)
            }
            if !buttonActions.isEmpty {
                HStack(spacing: DS.Spacing.sm) {
                    ForEach(Array(buttonActions.enumerated()), id: \.offset) { _, buttonAction in
                        Button(buttonAction.buttonTitle) { onAction(buttonAction) }
                            .dsSecondaryButtonStyle(size: .small)
                            .help(buttonAction.buttonHelp ?? buttonAction.buttonTitle)
                            .pointerCursor()
                    }
                }
            }
        }
    }
}

/// The dots under the pages: the shown one in Igloo Blue (the selected
/// item). Only a picture of where you are; Back and Next move.
private struct WhatsNewPageDots: View {
    let pageCount: Int
    let shownPageIndex: Int

    private static let dotDiameter: CGFloat = 6

    var body: some View {
        HStack(spacing: DS.Spacing.sm) {
            ForEach(0..<pageCount, id: \.self) { pageIndex in
                Circle()
                    .fill(pageIndex == shownPageIndex ? DS.Colors.accent : DS.Colors.borderStrong)
                    .frame(width: Self.dotDiameter, height: Self.dotDiameter)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(
            localized: "Page \(shownPageIndex + 1) of \(pageCount)",
            comment: "What's new sheet: the page dots, read aloud; the page shown and how many there are."
        ))
    }
}

// MARK: - Setup steps

/// A page's setup, shown inline under its words. Each `WhatsNewSetupStep`
/// has its view here.
private struct WhatsNewSetupStepView: View {
    let setupStep: WhatsNewSetupStep
    let companionManager: CompanionManager
    /// For a step's link to where the rest of its setup is.
    let onAction: (WhatsNewAction) -> Void

    var body: some View {
        switch setupStep {
        case .appLanguage:
            WhatsNewAppLanguageStepView(companionManager: companionManager)
        case .reloadBrowserExtension:
            // Whether the extension is connected, and Reload for each browser
            // it's connected from; never set up yet, a link to Settings.
            BrowserExtensionReloadRow(onOpenSettings: { onAction(.openSettings(.tools)) })
        }
    }
}

/// The app-language step of What's new: Settings › General's Language row
/// itself, inline, so choosing a language (and Relaunch now) never closes
/// the sheet. A relaunch from here doesn't record the release as seen, so
/// What's new opens again after it, in the chosen language.
struct WhatsNewAppLanguageStepView: View {
    let companionManager: CompanionManager

    var body: some View {
        AppLanguageSettingsRow(companionManager: companionManager)
            // The row's own list look, as in Settings.
            .environment(\.usesSettingsListStyle, true)
    }
}

// MARK: - Button words

extension WhatsNewAction {
    /// The words on a page's button for this action.
    var buttonTitle: String {
        switch self {
        case .tryInChat:
            return String(localized: "Try it in chat", comment: "What's new sheet: button that puts an example into the chat box, unsent.")
        case .openSettings(let settingsCategory):
            return String(
                localized: "Open \(settingsCategory.displayTitle)",
                comment: "What's new sheet: button that opens a Settings page; the page's title."
            )
        case .openLink:
            return String(localized: "Show me", comment: "What's new sheet: button that opens the page this feature is on.")
        case .startTour:
            return String(localized: "Take the tour", comment: "What's new sheet: button that starts the tour.")
        case .setup:
            // Shown inline on its page, never as a button.
            return ""
        }
    }

    /// The button's tooltip, where it says more than the button.
    var buttonHelp: String? {
        switch self {
        case .tryInChat:
            return String(
                localized: "Puts an example in the chat box. Nothing is sent until you send it.",
                comment: "What's new sheet: tooltip of Try it in chat."
            )
        case .openSettings, .openLink, .startTour, .setup:
            return nil
        }
    }
}
