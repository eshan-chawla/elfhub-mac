//
//  ElfPageWindow.swift
//  elfhub
//
//  The window an Elf's page opens in ("Open page" on a files card, under a
//  reply's saved file, or a reply's link to the page): the page in its
//  sandbox (ElfPageSandboxView) under a bar with its path, a Versions menu
//  (earlier versions from the Elf's change log, each shown read only from
//  memory), Save as PDF and Show in Finder. A web link the
//  user clicks in the page is only shown here, with "Open in browser".
//  Like the About window it is an AppKit window hosting SwiftUI; the frame
//  follows the design system and the page inside is the Elf's content.
//

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// MARK: - Opening

/// One window per page: opening a page that is already open brings its
/// window to the front.
@MainActor
enum ElfPageWindowPresenter {

    private struct OpenPageWindow {
        let window: NSWindow
        let model: ElfPageWindowModel
        let closeObserver: NSObjectProtocol
    }

    private static var openPageWindowsByPagePath: [String: OpenPageWindow] = [:]

    static let defaultContentSize = NSSize(width: 960, height: 720)

    static func open(_ page: ElfPageLocation, elfHome: ElfHome) {
        let pageWindowKey = page.pageFileURL.standardizedFileURL.path
        if let openPageWindow = openPageWindowsByPagePath[pageWindowKey] {
            openPageWindow.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let pageWindowModel = ElfPageWindowModel(page: page, elfHome: elfHome)
        let pageWindow = NSWindow(
            contentRect: NSRect(origin: .zero, size: defaultContentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        pageWindow.title = page.pageFileName
        pageWindow.contentView = NSHostingView(rootView: ElfPageWindowView(model: pageWindowModel))
        pageWindow.contentMinSize = NSSize(width: 480, height: 360)
        pageWindow.isReleasedWhenClosed = false
        pageWindow.tabbingMode = .disallowed
        pageWindow.center()

        let closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: pageWindow,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                closePageWindow(withKey: pageWindowKey)
            }
        }
        openPageWindowsByPagePath[pageWindowKey] = OpenPageWindow(window: pageWindow, model: pageWindowModel, closeObserver: closeObserver)
        pageWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Task { await pageWindowModel.showCurrentPage() }
    }

    private static func closePageWindow(withKey pageWindowKey: String) {
        guard let openPageWindow = openPageWindowsByPagePath.removeValue(forKey: pageWindowKey) else { return }
        NotificationCenter.default.removeObserver(openPageWindow.closeObserver)
        openPageWindow.model.pageWindowClosed()
    }
}

// MARK: - What the window shows

@MainActor
final class ElfPageWindowModel: ObservableObject {
    /// The page as it was opened; asked of `ElfHome` again before each load,
    /// Show in Finder and every change the Elf makes to it.
    let page: ElfPageLocation
    let elfHome: ElfHome

    /// The web view showing the page, or nil before it loads and when it
    /// can't be shown. A new one is made for each version shown.
    @Published private(set) var webView: WKWebView?
    /// The earlier version shown, or nil for the page as it is now.
    @Published private(set) var shownEarlierVersion: ElfFileVersion?
    /// Read from the change log when the Versions list opens, never on a
    /// load or a save, so the window doesn't read the whole log each time.
    @Published private(set) var earlierVersions: [ElfFileVersion] = []
    /// The Versions list is open.
    @Published var isShowingVersionsList = false
    /// A web address the user clicked in the page, shown until they open
    /// it in their browser or dismiss it.
    @Published var offeredWebAddress: URL?
    @Published private(set) var problemMessage: String?

    private var webViewDelegate: ElfPageWebViewDelegate?
    private var changeLogObserver: NSObjectProtocol?
    private let ruleListStoreFolderURL: URL

    init(page: ElfPageLocation, elfHome: ElfHome, ruleListStoreFolderURL: URL = ElfPageSandbox.defaultRuleListStoreFolderURL) {
        self.page = page
        self.elfHome = elfHome
        self.ruleListStoreFolderURL = ruleListStoreFolderURL
        changeLogObserver = NotificationCenter.default.addObserver(
            forName: ElfChangeLog.didRecordChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] changeNotification in
            let changedElfDirectoryPath = changeNotification.userInfo?[ElfChangeLog.changedElfDirectoryPathKey] as? String
            let changedPaths = changeNotification.userInfo?[ElfChangeLog.changedPathsKey] as? [String] ?? []
            MainActor.assumeIsolated {
                self?.elfChangedAFile(inElfDirectoryPath: changedElfDirectoryPath, changedPaths: changedPaths)
            }
        }
    }

    var isShowingEarlierVersion: Bool { shownEarlierVersion != nil }

    /// The page as it is now, checked again by `ElfHome`.
    func showCurrentPage() async {
        guard let currentPage = elfHome.elfPage(forPath: page.homeRelativePath) else {
            shownEarlierVersion = nil
            showProblem(String(localized: "This page is no longer in the Elf's folder.", comment: "Elf page window: the page was removed."))
            return
        }
        await load(currentPage, earlierVersionContent: nil)
        shownEarlierVersion = nil
    }

    /// An earlier version, read only: its kept HTML served from memory in
    /// place of the page, the files beside it read from the page's folder
    /// as it is now. With the page gone from the Elf's folder, only the
    /// HTML is shown (nothing beside it is served).
    func showEarlierVersion(_ earlierVersion: ElfFileVersion) async {
        guard let versionContent = ElfChangeLog(home: elfHome).keptContent(of: earlierVersion) else {
            showProblem(String(
                localized: "That version is no longer kept.",
                comment: "Elf page window: the chosen earlier version is gone."
            ))
            return
        }
        let versionPage = elfHome.elfPage(forPath: page.homeRelativePath) ?? ElfPageLocation(
            pageFileURL: page.pageFileURL,
            homeRelativePath: page.homeRelativePath,
            servesWholeFolder: false
        )
        await load(versionPage, earlierVersionContent: versionContent)
        shownEarlierVersion = earlierVersion
    }

    func saveAsPDF() async {
        guard let webView else { return }
        let pdfData: Data
        do {
            pdfData = try await webView.pdf(configuration: WKPDFConfiguration())
        } catch {
            problemMessageForSave = String(
                localized: "The PDF couldn't be made.",
                comment: "Elf page window: Save as PDF failed to make the PDF."
            )
            return
        }
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.pdf]
        savePanel.canCreateDirectories = true
        savePanel.nameFieldStringValue = (page.pageFileName as NSString).deletingPathExtension + ".pdf"
        guard savePanel.runModal() == .OK, let chosenPDFURL = savePanel.url else { return }
        do {
            try pdfData.write(to: chosenPDFURL, options: .atomic)
            problemMessageForSave = nil
        } catch {
            problemMessageForSave = String(
                localized: "The PDF couldn't be saved there.",
                comment: "Elf page window: Save as PDF couldn't write to the chosen place."
            )
        }
    }

    /// Shown under the bar when Save as PDF fails; the page stays.
    @Published private(set) var problemMessageForSave: String?

    /// Shows the page in Finder after `ElfHome` checks it again.
    func showInFinder() {
        guard let currentPage = elfHome.elfPage(forPath: page.homeRelativePath) else {
            showProblem(String(localized: "This page is no longer in the Elf's folder.", comment: "Elf page window: the page was removed."))
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([currentPage.pageFileURL])
    }

    func openOfferedWebAddressInBrowser() {
        guard let offeredWebAddress,
              let openableURL = ReplyCardSourceLink.openableURL(fromAddress: offeredWebAddress.absoluteString) else { return }
        NSWorkspace.shared.open(openableURL)
        self.offeredWebAddress = nil
    }

    func pageWindowClosed() {
        if let changeLogObserver {
            NotificationCenter.default.removeObserver(changeLogObserver)
        }
        changeLogObserver = nil
        webView?.stopLoading()
        webView = nil
        webViewDelegate = nil
    }

    // MARK: Loading

    /// A fresh web view for each load, with a fresh window token, so nothing
    /// from one version (its script's state, an offered address, its
    /// addresses) carries into the next. The page never opens without its
    /// content rules.
    private func load(_ pageToLoad: ElfPageLocation, earlierVersionContent: Data?) async {
        let contentRuleList: WKContentRuleList
        do {
            contentRuleList = try await ElfPageSandbox.compileContentRuleList(
                ruleStore: ElfPageSandbox.makeRuleListStore(inFolder: ruleListStoreFolderURL)
            )
        } catch {
            showProblem(error.localizedDescription)
            return
        }
        let fileServer = ElfPageFileServer(
            page: pageToLoad,
            windowToken: ElfPageAddress.makeWindowToken(),
            earlierVersionContent: earlierVersionContent
        )
        let pageWebViewDelegate = ElfPageWebViewDelegate(
            windowToken: fileServer.windowToken,
            offerToOpenInBrowser: { [weak self] openableURL in self?.offeredWebAddress = openableURL },
            pageStopped: { [weak self] in
                self?.showProblem(String(
                    localized: "This page stopped. Close the window and open it again.",
                    comment: "Elf page window: the page's web content stopped."
                ))
            }
        )
        let pageWebView = ElfPageWebView(
            frame: .zero,
            configuration: ElfPageSandbox.makeConfiguration(
                contentRuleList: contentRuleList,
                pageSchemeHandler: ElfPageSchemeHandler(fileServer: fileServer)
            )
        )
        pageWebView.navigationDelegate = pageWebViewDelegate
        pageWebView.uiDelegate = pageWebViewDelegate
        pageWebView.allowsBackForwardNavigationGestures = false
        pageWebView.allowsMagnification = true
        webView?.stopLoading()
        webViewDelegate = pageWebViewDelegate
        offeredWebAddress = nil
        problemMessage = nil
        ElfPageSandbox.load(fileServer, into: pageWebView)
        webView = pageWebView
    }

    private func showProblem(_ message: String) {
        webView?.stopLoading()
        webView = nil
        webViewDelegate = nil
        problemMessage = message
    }

    /// Reads the page's earlier versions from the Elf's change log.
    func readEarlierVersions() {
        earlierVersions = ElfChangeLog(home: elfHome).earlierVersions(ofPath: page.homeRelativePath)
    }

    func openVersionsList() {
        readEarlierVersions()
        isShowingVersionsList = true
    }

    /// The Elf saved the page again: the page as it is now reloads unless
    /// an earlier version is being read (the Versions list reads the
    /// version it replaced the next time it opens).
    private func elfChangedAFile(inElfDirectoryPath changedElfDirectoryPath: String?, changedPaths: [String]) {
        guard changedElfDirectoryPath == elfHome.directory.standardizedFileURL.path,
              changedPaths.contains(page.homeRelativePath) else { return }
        guard !isShowingEarlierVersion else { return }
        Task { await showCurrentPage() }
    }
}

// MARK: - The window's content

struct ElfPageWindowView: View {
    @ObservedObject var model: ElfPageWindowModel

    var body: some View {
        VStack(spacing: 0) {
            pageBar
            if let offeredWebAddress = model.offeredWebAddress {
                ElfPageOfferedAddressBar(
                    offeredWebAddress: offeredWebAddress,
                    openInBrowser: { model.openOfferedWebAddressInBrowser() },
                    dismiss: { model.offeredWebAddress = nil }
                )
            }
            Rectangle()
                .fill(DS.Colors.borderSubtle)
                .frame(height: 1)
            pageContent
        }
        .background(DS.Colors.background)
    }

    private var pageBar: some View {
        HStack(spacing: DS.Spacing.md) {
            Image(systemName: "doc.richtext")
                .font(DS.Typography.interface(size: 13, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: model.page.homeRelativePath)
                    .font(DS.Typography.interface(size: 13, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(pageStatusLine)
                    .font(DS.Typography.micro)
                    .foregroundColor(DS.Colors.textTertiary)
                    .lineLimit(1)
                    .help(Text(pageStatusLine))
                if let problemMessageForSave = model.problemMessageForSave {
                    Text(problemMessageForSave)
                        .font(DS.Typography.micro)
                        .foregroundColor(DS.Colors.warning)
                }
            }
            Spacer(minLength: DS.Spacing.sm)
            versionsMenu
            Button("Save as PDF") {
                Task { await model.saveAsPDF() }
            }
            .buttonStyle(DSButtonStyle(kind: .ghost, size: .small))
            .pointerCursor(isEnabled: model.webView != nil)
            .disabled(model.webView == nil)
            Button("Show in Finder") {
                model.showInFinder()
            }
            .buttonStyle(DSButtonStyle(kind: .ghost, size: .small))
            .pointerCursor()
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.sm)
        .background(DS.Colors.surface1)
    }

    /// "Made by the Elf · no network", or which earlier version is shown.
    private var pageStatusLine: String {
        if let shownEarlierVersion = model.shownEarlierVersion {
            return String(
                localized: "Earlier version from \(shownEarlierVersion.savedDate.formatted(date: .abbreviated, time: .shortened)) · read only",
                comment: "Elf page window: status line while an earlier version is shown; its date."
            )
        }
        return String(localized: "Made by the Elf · runs with no network", comment: "Elf page window: status line for the current page.")
    }

    /// Opens a list of the page's earlier versions, read from the Elf's
    /// change log only now.
    private var versionsMenu: some View {
        Button("Versions") {
            model.openVersionsList()
        }
        .buttonStyle(DSButtonStyle(kind: .ghost, size: .small))
        .pointerCursor()
        .help("Open an earlier version, read only")
        .popover(isPresented: $model.isShowingVersionsList, arrowEdge: .bottom) {
            ElfPageVersionsList(model: model)
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        if let problemMessage = model.problemMessage {
            VStack {
                Text(problemMessage)
                    .font(DS.Typography.body)
                    .foregroundColor(DS.Colors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(DS.Spacing.xxl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let webView = model.webView {
            ElfPageSandboxView(webView: webView)
                .id(ObjectIdentifier(webView))
        } else {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The Versions list: the page as it is now, then each earlier version,
/// newest first; choosing one shows it read only and closes the list.
private struct ElfPageVersionsList: View {
    @ObservedObject var model: ElfPageWindowModel

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            versionButton(
                title: String(localized: "Current version", comment: "Elf page window: Versions list entry for the page as it is now."),
                isShown: !model.isShowingEarlierVersion
            ) {
                await model.showCurrentPage()
            }
            if model.earlierVersions.isEmpty {
                Text("No earlier versions are kept.")
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textTertiary)
                    .padding(.horizontal, DS.Spacing.sm)
            } else {
                Rectangle()
                    .fill(DS.Colors.borderSubtle)
                    .frame(height: 1)
                ForEach(model.earlierVersions) { earlierVersion in
                    versionButton(
                        title: earlierVersion.savedDate.formatted(date: .abbreviated, time: .shortened),
                        isShown: model.shownEarlierVersion == earlierVersion
                    ) {
                        await model.showEarlierVersion(earlierVersion)
                    }
                }
            }
        }
        .padding(DS.Spacing.sm)
        .frame(minWidth: 220, alignment: .leading)
    }

    /// The version shown can't be chosen again.
    private func versionButton(title: String, isShown: Bool, show: @escaping () async -> Void) -> some View {
        Button(title) {
            model.isShowingVersionsList = false
            Task { await show() }
        }
        .buttonStyle(DSButtonStyle(kind: .ghost, size: .small))
        .disabled(isShown)
        .pointerCursor(isEnabled: !isShown)
    }
}

/// A web link the user clicked in the page: nothing loaded, the address
/// shown with its host whole (in punycode), opening only on "Open in
/// browser".
private struct ElfPageOfferedAddressBar: View {
    let offeredWebAddress: URL
    let openInBrowser: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: DS.Spacing.sm) {
            Image(systemName: "link")
                .font(DS.Typography.interface(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
                .accessibilityHidden(true)
            Text("The page links to")
                .font(DS.Typography.small)
                .foregroundColor(DS.Colors.textSecondary)
            if let displayedAddress = ReplyCardSourceLink.displayedAddress(fromAddress: offeredWebAddress.absoluteString) {
                (Text(verbatim: displayedAddress.host).fontWeight(.semibold) + Text(verbatim: displayedAddress.pathAndQuery))
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: DS.Spacing.sm)
            Button("Open in browser", action: openInBrowser)
                .buttonStyle(DSButtonStyle(kind: .secondary, size: .small))
                .pointerCursor()
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(DS.Typography.interface(size: 11, weight: .medium))
            }
            .buttonStyle(DSButtonStyle(kind: .ghost, size: .small))
            .pointerCursor()
            .accessibilityLabel("Dismiss")
            .help("Dismiss")
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.sm)
        .background(DS.Colors.surface2)
    }
}
