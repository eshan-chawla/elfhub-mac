//
//  AboutWindow.swift
//  elfhub
//
//  The app's own About window, in place of the system's About panel, so the
//  brand's logo (the igloo on its blue tile beside the wordmark) is on it.
//  Like the main window it is an AppKit window hosting SwiftUI: the app's
//  only SwiftUI scene is an empty Settings, so there is no scene to open.
//

import AppKit
import SwiftUI

// MARK: - Window

/// Owns the About window: one titled, closable, fixed-size window, made the
/// first time it is asked for, kept afterwards (closing only hides it) and
/// brought to the front whenever "About elfhub" is chosen again. It is not
/// the main window and nothing treats it as one.
@MainActor
enum AboutWindowPresenter {
    static let aboutWindowTitle = String(localized: "About elfhub", comment: "Title of the About window.")

    private static var aboutWindow: NSWindow?

    static func show() {
        let aboutWindow = aboutWindow ?? makeAboutWindow()
        self.aboutWindow = aboutWindow
        aboutWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private static func makeAboutWindow() -> NSWindow {
        let hostingView = NSHostingView(rootView: AboutView())
        // The view is a fixed 360 pt wide; its height is whatever its text
        // needs, so the window is made exactly that tall.
        let contentSize = hostingView.fittingSize

        let newAboutWindow = NSWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            // No resize and no minimise: an About window has nothing to
            // resize and nothing to keep out of the way.
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        newAboutWindow.title = aboutWindowTitle
        newAboutWindow.contentView = hostingView
        newAboutWindow.isReleasedWhenClosed = false
        newAboutWindow.tabbingMode = .disallowed
        newAboutWindow.center()
        return newAboutWindow
    }
}

// MARK: - Content

/// What the About window says: the logo, the version, one line on what elfhub
/// is and the licence. No buttons, and one igloo (the one in the logo).
struct AboutView: View {
    private static let width: CGFloat = 360

    private var versionLineFromBundle: String {
        let bundleInformation = Bundle.main.infoDictionary
        return Self.versionLine(
            shortVersion: bundleInformation?["CFBundleShortVersionString"] as? String,
            buildNumber: bundleInformation?["CFBundleVersion"] as? String
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.lg) {
            BrandLockup()

            if !versionLineFromBundle.isEmpty {
                Text(versionLineFromBundle)
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textSecondary)
            }

            Text("elfhub gives an Elf, an AI agent, a home on your Mac.")
                .font(DS.Typography.body)
                .foregroundColor(DS.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Open source under AGPL-3.0.")
                .font(DS.Typography.small)
                .foregroundColor(DS.Colors.textTertiary)
        }
        .padding(28)
        .frame(width: Self.width, alignment: .leading)
        .background(DS.Colors.background)
    }

    /// "Version 0.2.0 (57)", or "Version 0.2.0" with no build number, or
    /// nothing at all when the bundle has no version to show.
    static func versionLine(shortVersion: String?, buildNumber: String?) -> String {
        guard let shortVersion else { return "" }
        guard let buildNumber else {
            return String(localized: "Version \(shortVersion)", comment: "About window: version line without a build number.")
        }
        return String(localized: "Version \(shortVersion) (\(buildNumber))", comment: "About window: version line with the build number.")
    }
}

// MARK: - Logo

/// The brand's horizontal lockup: the igloo on its tile with the wordmark
/// beside it, sized from the tile's height as the brand guide sets it (a
/// 40 pt tile has a 10 pt gap and a wordmark set at 20 pt). Reads once, as
/// "elfhub", to VoiceOver.
struct BrandLockup: View {
    var tileSize: CGFloat = 40

    /// The gap between tile and wordmark, as a fraction of the tile's height.
    private static let gapAsFractionOfTile: CGFloat = 0.25
    /// The wordmark's type size, as a fraction of the tile's height.
    private static let wordmarkTypeSizeAsFractionOfTile: CGFloat = 0.5
    /// The wordmark artwork's box (ascender to descender) is 0.833 of its
    /// type size. `BrandWordmark(height:)` sizes that box, not the type.
    private static let wordmarkBoxHeightAsFractionOfTypeSize: CGFloat = 0.833

    var body: some View {
        HStack(spacing: tileSize * Self.gapAsFractionOfTile) {
            Image("BrandMark")
                .resizable()
                .interpolation(.high)
                .frame(width: tileSize, height: tileSize)
            BrandWordmark(
                height: tileSize * Self.wordmarkTypeSizeAsFractionOfTile * Self.wordmarkBoxHeightAsFractionOfTypeSize
            )
        }
        // One element for the whole logo: otherwise VoiceOver reads the tile
        // as "image" and the wordmark as "elfhub".
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("elfhub")
    }
}
