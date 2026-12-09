//
//  KitPageCodeRunner.swift
//  elfhub
//
//  Runs a page command's run.js inside a web page, through elfhub's
//  browser extension ("runPageCode", chrome.userScripts in a world of its
//  own). Before the code is sent:
//    • the kit lists sites, and the page is on one of them (host or a
//      subdomain of it, "www." aside) and not on elfhub's private list;
//    • the browser is one the extension is connected from (the one in
//      front, else the default browser, else the first), not a private
//      app;
//    • a command with a `page:` address (inputs filled in, URL-encoded)
//      gets it opened by the extension (1.7.0 on) in a tab of its own in
//      the background — a collapsed "elfhub" tab group, out of the user's
//      way — which must reach the page's host and is closed when the run
//      ends. Hidden tabs are barely drawn, so a page that loads its list as
//      it scrolls may not load it there: a run that loaded a list in the
//      background (or failed, or didn't finish one) runs once more in
//      front, and what that shows is kept per command (KitPagePlacement,
//      in .stats.json) so later runs go straight where they work. The
//      completeness check (whole page loaded first) always runs in front;
//    • a command without a page runs in the focused window's active tab,
//      with the browser brought to the front, as does every command with an
//      older extension or several profiles connected;
//    • the browser lets the extension run user scripts ("Allow User
//      Scripts", which chrome/allow-user-scripts turns on).
//  The extension checks again that the tab is still on that host, runs the
//  code once with `elfhub.inputs`, and returns its result as JSON, which
//  it drops when it holds what a password field holds. The command's
//  timeout bounds the whole run; Stop and cancellation end the wait.
//
//  KitCommandRunner calls this for page commands, after the kit's check,
//  so the trust rules are the same as for scripts. inspect_page uses the
//  same browser and tab steps to read a page's outline ("pageOutline",
//  read only, any site but a private one) for an Elf writing page code.
//

import AppKit
import Foundation

/// A browser elfhub's extension is connected from.
nonisolated struct KitPageBrowser: Equatable, Sendable {
    let processIdentifier: pid_t
    let bundleIdentifier: String
    let name: String
}

/// The tab page code runs in: the focused window's active tab, as the
/// extension answered a ping, or one it opened for the command.
nonisolated struct KitPageTab: Equatable, Sendable {
    let connectionIdentifier: UUID
    let address: String
    let userScriptsAllowed: Bool
    /// The version the extension said on hello (nil: it didn't say).
    var extensionVersion: String? = nil
    /// The extension opened this tab for the command and closes it after
    /// (nil: the user's own tab in front).
    var tabIdentifier: Int? = nil
    /// That tab was opened in the background, out of the user's way.
    var isInBackground = false
}

/// One connection of elfhub's extension from a browser (one per profile).
nonisolated struct KitPageConnection: Equatable, Sendable {
    let connectionIdentifier: UUID
    let extensionVersion: String?
}

/// Where a page command's page opens.
nonisolated enum KitPagePlacement: Equatable, Sendable {
    /// In a tab in the background; when the code loaded a list there, once
    /// more in the front, to see whether the tab being out of sight cost
    /// part of it (a page that loads as it scrolls barely does while hidden).
    case background
    /// In a tab in the background without that check: a run there once got
    /// what a run in the front got.
    case backgroundConfirmed
    /// In the front: its page loads its list only while it's shown.
    case front
}

/// What a run in the front, after one in the background, showed.
nonisolated enum KitPagePlacementLesson: String, Codable, Equatable, Sendable {
    /// The front got more, or worked where the background didn't.
    case needsFront
    /// The front got the same.
    case worksInBackground
}

/// What running page code needs from the Mac and the bridge (faked in tests).
@MainActor
protocol KitPageCodeChannel: AnyObject {
    var frontmostProcessIdentifier: pid_t? { get }
    /// The browsers the extension is connected from, oldest connection first.
    func connectedBrowsers() -> [KitPageBrowser]
    /// The extension's connections from that browser (one per profile).
    func extensionConnections(of browser: KitPageBrowser) -> [KitPageConnection]
    func defaultBrowserBundleIdentifier() -> String?
    /// Brings the browser to the front; false when it didn't come.
    func bringToFront(_ browser: KitPageBrowser) async -> Bool
    func open(_ address: URL, in browser: KitPageBrowser) async -> Bool
    /// The tab of the browser's focused window (nil: no connection answers
    /// for a focused window).
    func focusedTab(of browser: KitPageBrowser) async -> KitPageTab?
    /// One request to the extension ("runPageCode", "pageOutline").
    func send(_ requestType: String, fields: [String: Any], on connectionIdentifier: UUID, timeoutSeconds: Double) async throws -> [String: Any]
    func isPrivacyBlockedApplication(_ bundleIdentifier: String) -> Bool
    func isPrivateWebsite(host: String) -> Bool
    func pause(seconds: Double) async
}

// MARK: - Rules

nonisolated enum KitPageCodeRules {
    /// The extension page where "Allow User Scripts" is.
    static let extensionDetailsAddress = "chrome://extensions/?id=\(BrowserExtensionFiles.extensionIdentifier)"

    /// Whether `host` is one of the kit's sites or under one (www. aside).
    static func isOnKitSite(host: String, siteHosts: [String]) -> Bool {
        let comparedHost = KitCommandPlacement.withoutWWW(host)
        return siteHosts.contains { siteHost in
            let comparedSite = KitCommandPlacement.withoutWWW(siteHost)
            return !comparedSite.isEmpty && (comparedHost == comparedSite || comparedHost.hasSuffix("." + comparedSite))
        }
    }

    /// The `page:` address with each `{name}` replaced by that input,
    /// URL-encoded; nil unless the result is an http or https address.
    static func resolvedPageAddress(_ addressTemplate: String, inputs: [String: String]) -> URL? {
        var resolvedAddress = addressTemplate
        for (inputName, inputValue) in inputs {
            let encodedValue = inputValue.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? ""
            resolvedAddress = resolvedAddress.replacingOccurrences(of: "{\(inputName)}", with: encodedValue)
        }
        guard let pageURL = URL(string: resolvedAddress),
              let scheme = pageURL.scheme?.lowercased(), scheme == "http" || scheme == "https",
              pageURL.host?.isEmpty == false else { return nil }
        return pageURL
    }

    /// The browser in front when the extension is connected from it, else
    /// the default browser, else the first connected.
    static func chosenBrowser(
        connectedBrowsers: [KitPageBrowser],
        frontmostProcessIdentifier: pid_t?,
        defaultBrowserBundleIdentifier: String?
    ) -> KitPageBrowser? {
        if let frontBrowser = connectedBrowsers.first(where: { $0.processIdentifier == frontmostProcessIdentifier }) {
            return frontBrowser
        }
        if let defaultBrowser = connectedBrowsers.first(where: { $0.bundleIdentifier == defaultBrowserBundleIdentifier }) {
            return defaultBrowser
        }
        return connectedBrowsers.first
    }

    /// What a run's JSON result reads as: text as it is, nothing as
    /// "Done.", anything else as compact JSON.
    static func resultText(fromResultJSON resultJSON: String) -> String {
        guard let parsedValue = try? JSONSerialization.jsonObject(with: Data(resultJSON.utf8), options: [.fragmentsAllowed]) else {
            return resultJSON
        }
        if parsedValue is NSNull { return "Done." }
        if let textValue = parsedValue as? String {
            let trimmedText = textValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedText.isEmpty ? "Done." : trimmedText
        }
        return resultJSON
    }

    static func sitesText(_ siteHosts: [String]) -> String {
        siteHosts.prefix(3).joined(separator: ", ") + (siteHosts.count > 3 ? "…" : "")
    }

    /// The extension that loads lists and pages without scrolling an
    /// endless page for ever, and outlines pages with their lists.
    static let minimumExtensionVersionForWholePages = "1.6.0"

    /// Whether code uses the list and page loaders, which an older
    /// extension runs the old way (scrolling to the page's end).
    static func usesLoaders(_ code: String) -> Bool {
        code.contains("elfhub.loadAll") || code.contains("elfhub.scrollToEnd")
    }

    /// How the list loads a run reported fell short, in a sentence; nil
    /// when every one finished.
    static func listLoadingProblem(fromListOutcomes listOutcomes: [[String: Any]]) -> String? {
        let unfinishedLoads = listOutcomes.filter { $0["complete"] as? Bool != true }
        guard !unfinishedLoads.isEmpty else { return nil }
        let loadDescriptions = unfinishedLoads.map { listOutcome -> String in
            let loadedCount = (listOutcome["count"] as? NSNumber)?.intValue ?? 0
            let reason = listOutcome["reason"] as? String ?? "it stopped"
            let shownCount = (listOutcome["shownCount"] as? NSNumber)?.intValue
            return "\(loadedCount) loaded\(shownCount.map { " of the \($0) the page shows" } ?? "") (\(reason))"
        }
        return "elfhub.loadAll stopped before its list was all there: " + loadDescriptions.joined(separator: "; ")
    }

    /// Whether "1.4.0" is at least "1.5.0", part by part; an unknown
    /// version is taken as too old.
    static func isExtensionVersion(_ version: String?, atLeast minimumVersion: String) -> Bool {
        guard let version, !version.isEmpty else { return false }
        let versionParts = version.split(separator: ".").map { Int($0) ?? 0 }
        let minimumParts = minimumVersion.split(separator: ".").map { Int($0) ?? 0 }
        for partIndex in 0..<max(versionParts.count, minimumParts.count) {
            let versionPart = partIndex < versionParts.count ? versionParts[partIndex] : 0
            let minimumPart = partIndex < minimumParts.count ? minimumParts[partIndex] : 0
            if versionPart != minimumPart { return versionPart > minimumPart }
        }
        return true
    }

    static func outdatedExtensionReason(browserName: String, version: String?) -> String {
        "elfhub's extension in \(browserName) is an older version (\(version ?? "unknown")): reload it — run chrome/reload-extension, or the user can press Reload in Settings › Browser extension — then try again."
    }

    /// The extension that opens a command's page in a tab of its own (in
    /// the background) and closes it after. Older ones get the page opened
    /// through macOS, in front, as before.
    static let minimumExtensionVersionForKitTabs = "1.7.0"

    /// Whether a run in a background tab may have got less than the page
    /// holds because the tab was out of sight: its code failed (a waitFor
    /// that never appeared, time ran out), a list didn't finish, or —
    /// until a run in the front once matched — it loaded a list there.
    static func mayHaveMissedWhileHidden(_ backgroundResult: KitCommandResult, placement: KitPagePlacement) -> Bool {
        guard backgroundResult.ranInBackgroundTab, backgroundResult.outcome != .stopped else { return false }
        if backgroundResult.outcome == .failed && backgroundResult.isTheCodesFault { return true }
        if backgroundResult.listLoadingProblem != nil { return true }
        return placement == .background && backgroundResult.loadedWhileHidden
    }

    /// Where the page should open from now on, from the run in the
    /// background and the one in the front after it; nil when the front
    /// run didn't work either, which tells nothing.
    static func placementLesson(backgroundResult: KitCommandResult, frontResult: KitCommandResult) -> KitPagePlacementLesson? {
        guard frontResult.outcome == .done, frontResult.listLoadingProblem == nil else { return nil }
        if backgroundResult.outcome != .done || backgroundResult.listLoadingProblem != nil { return .needsFront }
        guard let frontCount = KitCompletenessRules.itemCount(ofResultText: frontResult.standardOutput) else { return .worksInBackground }
        let backgroundCount = KitCompletenessRules.itemCount(ofResultText: backgroundResult.standardOutput) ?? 0
        return frontCount > backgroundCount ? .needsFront : .worksInBackground
    }
}

/// Whether a page command's list is all there. A run tells: the page went
/// on below what the code loaded and it didn't load more, while its result
/// is a list. A save tells for sure: the code runs once as the page loads,
/// then once with the whole page loaded first; more the second time means
/// the code stops at what's on screen.
nonisolated enum KitCompletenessRules {
    enum Verdict: Equatable {
        case complete
        case returnsMore(asLoaded: Int, wholePageLoaded: Int)
    }

    /// How many things a result lists: an array's length; an object's
    /// "count" / "total", else its longest array; text's leading number
    /// ("9 pending invitations: …"), else its comma, semicolon or line
    /// separated parts. Nil when it doesn't look like a list.
    static func itemCount(ofResultText resultText: String) -> Int? {
        let trimmedText = resultText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsedValue = try? JSONSerialization.jsonObject(with: Data(trimmedText.utf8), options: [.fragmentsAllowed]) {
            if let arrayValue = parsedValue as? [Any] { return arrayValue.count }
            if let objectValue = parsedValue as? [String: Any] {
                for countKey in ["count", "total"] {
                    if let countValue = objectValue[countKey] as? NSNumber { return countValue.intValue }
                }
                let arrayLengths = objectValue.values.compactMap { ($0 as? [Any])?.count }
                return arrayLengths.max()
            }
            if let textValue = parsedValue as? String { return itemCount(ofPlainText: textValue) }
            return nil
        }
        return itemCount(ofPlainText: trimmedText)
    }

    private static func itemCount(ofPlainText text: String) -> Int? {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let leadingDigits = trimmedText.prefix { $0.isNumber }
        if !leadingDigits.isEmpty, let leadingNumber = Int(leadingDigits) { return leadingNumber }
        let parts = trimmedText
            .components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return parts.count >= 3 ? parts.count : nil
    }

    static func verdict(asLoadedResultText: String, wholePageResultText: String) -> Verdict {
        guard let wholePageCount = itemCount(ofResultText: wholePageResultText) else { return .complete }
        let asLoadedCount = itemCount(ofResultText: asLoadedResultText) ?? 0
        return wholePageCount > asLoadedCount ? .returnsMore(asLoaded: asLoadedCount, wholePageLoaded: wholePageCount) : .complete
    }

    /// A run's warning: a list from a page that went on below what was
    /// loaded, by code that didn't load more.
    static func mayBeIncomplete(resultText: String, pageContinuedBelow: Bool, codeLoadedMore: Bool) -> Bool {
        guard pageContinuedBelow, !codeLoadedMore, let listedCount = itemCount(ofResultText: resultText) else { return false }
        return listedCount >= 2
    }

    static let incompleteWarning = "This list may be incomplete: the page went on below what was loaded, and the command didn't load more (elfhub.loadAll)."

    static func returnsMoreReason(asLoaded asLoadedCount: Int, wholePageLoaded wholePageCount: Int) -> String {
        "it returns more once the whole page is loaded (\(asLoadedCount) as the page first loads, \(wholePageCount) after scrolling to its end), so it stops at what's on screen: load the whole list in the code — const { items } = await elfhub.loadAll(\"<one item's selector>\") — then save it again."
    }
}

private extension CharacterSet {
    /// What may stay as it is inside a query value or a path segment.
    nonisolated static let urlQueryValueAllowed: CharacterSet = {
        var allowedCharacters = CharacterSet.urlQueryAllowed
        allowedCharacters.remove(charactersIn: "&=+?#/")
        return allowedCharacters
    }()
}

// MARK: - The runner

/// What reading a page's outline came to.
nonisolated enum KitPageInspection: Equatable, Sendable {
    case outline(host: String, address: String, title: String, text: String, wasCut: Bool)
    case failed(String)
    case stopped
}

@MainActor
final class KitPageCodeRunner {
    private let channel: KitPageCodeChannel
    private let currentDate: () -> Date
    /// How long an opened page gets to reach its site.
    static let pageOpeningWaitInSeconds = 15.0
    static let pollIntervalInSeconds = 0.25
    /// Room for the extension's own answer after the code's time is up.
    static let answerMarginInSeconds = 3.0
    /// How long an inspection may take, opening its page included.
    static let inspectionTimeoutInSeconds = 30.0
    static let outlineAnswerTimeoutInSeconds = 10.0
    /// The most the extension spends loading a whole page first.
    static let wholePageLoadSeconds = 16.0
    /// The extension waits up to 15 s for a command's tab to load.
    static let kitTabOpeningTimeoutInSeconds = 23.0
    static let tabClosingTimeoutInSeconds = 3.0

    init(channel: KitPageCodeChannel, currentDate: @escaping () -> Date = Date.init) {
        self.channel = channel
        self.currentDate = currentDate
    }

    func run(
        code: String,
        of command: KitCommand,
        in kit: Kit,
        reference commandReference: KitCommandReference,
        inputs: [String: String],
        loadsWholePageFirst: Bool = false,
        placement: KitPagePlacement = .background,
        stopSignal: KitRunStopSignal,
        onProgress: @escaping (String) -> Void = { _ in }
    ) async -> KitCommandResult {
        guard !kit.websiteHosts.isEmpty else {
            return Self.failed("\(commandReference) can't run: page code runs only on its kit's sites, and the \(kit.name) kit lists none.")
        }

        var pageToOpen: URL?
        if !command.pageAddress.isEmpty {
            guard let resolvedPageURL = KitPageCodeRules.resolvedPageAddress(command.pageAddress, inputs: inputs),
                  let pageHost = resolvedPageURL.host?.lowercased() else {
                return Self.failed("\(commandReference)'s page address (\(command.pageAddress)) isn't a web address.")
            }
            guard KitPageCodeRules.isOnKitSite(host: pageHost, siteHosts: kit.websiteHosts) else {
                return Self.failed("\(commandReference)'s page (\(pageHost)) isn't one of the \(kit.name) kit's sites (\(KitPageCodeRules.sitesText(kit.websiteHosts))).")
            }
            if channel.isPrivateWebsite(host: pageHost) {
                return Self.failed(KitScreenActionExecutor.privateWebsiteRefusal)
            }
            pageToOpen = resolvedPageURL
        }

        // A command with a page of its own opens it in the background, out
        // of the user's way. Loading the whole page first scrolls it, which a
        // tab out of sight doesn't do, so the completeness check runs in front.
        let triesBackground = pageToOpen != nil && !loadsWholePageFirst && placement != .front
        if pageToOpen != nil && placement == .front && !loadsWholePageFirst {
            onProgress("in the front: its page loads its list only while it's shown")
        }
        let firstResult = await runOnce(
            code: code, of: command, in: kit, reference: commandReference, inputs: inputs,
            opening: pageToOpen, loadsWholePageFirst: loadsWholePageFirst, inBackground: triesBackground, stopSignal: stopSignal
        )
        if firstResult.ranInBackgroundTab {
            onProgress("in a background tab")
        }
        guard !stopSignal.isStopRequested, KitPageCodeRules.mayHaveMissedWhileHidden(firstResult, placement: placement) else {
            return firstResult
        }
        onProgress("once more in the front, to see whether the tab being out of sight cost part of the page")
        var frontResult = await runOnce(
            code: code, of: command, in: kit, reference: commandReference, inputs: inputs,
            opening: pageToOpen, loadsWholePageFirst: false, inBackground: false, stopSignal: stopSignal
        )
        frontResult.pagePlacementLesson = KitPageCodeRules.placementLesson(backgroundResult: firstResult, frontResult: frontResult)
        return frontResult
    }

    /// One run: the tab prepared (opened in the background when asked and
    /// the extension can), the code run there, and a tab the extension
    /// opened for it closed again, however the run ended.
    private func runOnce(
        code: String,
        of command: KitCommand,
        in kit: Kit,
        reference commandReference: KitCommandReference,
        inputs: [String: String],
        opening pageToOpen: URL?,
        loadsWholePageFirst: Bool,
        inBackground: Bool,
        stopSignal: KitRunStopSignal
    ) async -> KitCommandResult {
        let deadline = currentDate().addingTimeInterval(TimeInterval(command.timeoutInSeconds))
        let browser: KitPageBrowser
        let tab: KitPageTab
        switch await preparedTab(opening: pageToOpen, inBackground: inBackground, deadline: deadline, stopSignal: stopSignal) {
        case let .ready(readyBrowser, readyTab):
            browser = readyBrowser
            tab = readyTab
        case let .failed(reason):
            return Self.failed(reason)
        case .stopped:
            return Self.stopped
        }
        var result = await runCode(
            code, of: command, in: kit, reference: commandReference, inputs: inputs,
            browser: browser, tab: tab, loadsWholePageFirst: loadsWholePageFirst, deadline: deadline, stopSignal: stopSignal
        )
        await closeKitTab(tab)
        result.ranInBackgroundTab = tab.isInBackground && result.outcome != .stopped
        return result
    }

    private func runCode(
        _ code: String,
        of command: KitCommand,
        in kit: Kit,
        reference commandReference: KitCommandReference,
        inputs: [String: String],
        browser: KitPageBrowser,
        tab: KitPageTab,
        loadsWholePageFirst: Bool,
        deadline: Date,
        stopSignal: KitRunStopSignal
    ) async -> KitCommandResult {
        guard let tabHost = BrowserPageMapBuilder.pageHost(fromWebAreaAddress: tab.address) else {
            return Self.failed("the tab in front in \(browser.name) isn't a web page: open one of the \(kit.name) kit's sites (\(KitPageCodeRules.sitesText(kit.websiteHosts))) first.")
        }
        if channel.isPrivateWebsite(host: tabHost) {
            return Self.failed(KitScreenActionExecutor.privateWebsiteRefusal)
        }
        guard KitPageCodeRules.isOnKitSite(host: tabHost, siteHosts: kit.websiteHosts) else {
            return Self.failed("the tab in front is on \(tabHost), not one of the \(kit.name) kit's sites (\(KitPageCodeRules.sitesText(kit.websiteHosts))): open one of them first.")
        }
        guard tab.userScriptsAllowed else {
            return Self.failed("\(browser.name) doesn't let elfhub's extension run page code yet: \"Allow User Scripts\" is off on its details page (\(KitPageCodeRules.extensionDetailsAddress)). The chrome/allow-user-scripts command turns it on.")
        }
        if loadsWholePageFirst || KitPageCodeRules.usesLoaders(code),
           !KitPageCodeRules.isExtensionVersion(tab.extensionVersion, atLeast: KitPageCodeRules.minimumExtensionVersionForWholePages) {
            return Self.failed(KitPageCodeRules.outdatedExtensionReason(browserName: browser.name, version: tab.extensionVersion))
        }
        if stopSignal.isStopRequested { return Self.stopped }

        let secondsLeft = deadline.timeIntervalSince(currentDate())
        guard secondsLeft > 0 else {
            return Self.failed("\(commandReference) took longer than \(command.timeoutInSeconds) s.")
        }
        var requestFields: [String: Any] = [
            "code": code,
            "inputs": inputs,
            "expectedHost": tabHost,
            "timeoutMilliseconds": Int(secondsLeft * 1000),
        ]
        if loadsWholePageFirst { requestFields["loadWholePageFirst"] = true }
        if let tabIdentifier = tab.tabIdentifier { requestFields["tabId"] = tabIdentifier }
        let answer: [String: Any]
        do {
            answer = try await sendStoppably(
                "runPageCode",
                fields: requestFields,
                on: tab.connectionIdentifier,
                timeoutSeconds: secondsLeft + Self.answerMarginInSeconds + (loadsWholePageFirst ? Self.wholePageLoadSeconds : 0),
                stopSignal: stopSignal
            )
        } catch {
            if stopSignal.isStopRequested || error is CancellationError { return Self.stopped }
            var failedResult = Self.failed(Self.failureReason(for: error, commandReference: commandReference, command: command, browserName: browser.name, extensionVersion: tab.extensionVersion))
            failedResult.isTheCodesFault = Self.isTheCodesFault(error)
            return failedResult
        }
        if stopSignal.isStopRequested { return Self.stopped }

        let resultJSON = answer["resultJSON"] as? String ?? "null"
        let resultText = KitPageCodeRules.resultText(fromResultJSON: resultJSON)
        let listLoadingProblem = KitPageCodeRules.listLoadingProblem(fromListOutcomes: answer["lists"] as? [[String: Any]] ?? [])
        return KitCommandResult(
            outcome: .done,
            summary: String(resultText.prefix(KitCommandResult.maximumSummaryCharacters)),
            standardOutput: resultText,
            mayBeIncomplete: listLoadingProblem != nil || KitCompletenessRules.mayBeIncomplete(
                resultText: resultText,
                pageContinuedBelow: answer["continuesBelow"] as? Bool == true,
                codeLoadedMore: answer["loadedMore"] as? Bool == true
            ),
            isTheCodesFault: listLoadingProblem != nil,
            listLoadingProblem: listLoadingProblem,
            loadedWhileHidden: answer["loadedWhileHidden"] as? Bool == true
        )
    }

    /// A page's structure as an outline (the extension's "pageOutline",
    /// read only), for an Elf writing page code: the page at `pageToOpen`
    /// (opened first), else the tab in front; `withinSelector` narrows it
    /// to one part. Never a private website or app.
    func inspectPage(opening pageToOpen: URL?, within withinSelector: String?, loadsWholePageFirst: Bool = false, stopSignal: KitRunStopSignal) async -> KitPageInspection {
        if let pageHost = pageToOpen?.host?.lowercased(), channel.isPrivateWebsite(host: pageHost) {
            return .failed(KitScreenActionExecutor.privateWebsiteRefusal)
        }
        let deadline = currentDate().addingTimeInterval(Self.inspectionTimeoutInSeconds)
        let browser: KitPageBrowser
        let tab: KitPageTab
        // An address given opens in the background, like a command's page;
        // loading the whole page first scrolls it, which needs it in front.
        switch await preparedTab(opening: pageToOpen, inBackground: !loadsWholePageFirst, deadline: deadline, stopSignal: stopSignal) {
        case let .ready(readyBrowser, readyTab):
            browser = readyBrowser
            tab = readyTab
        case let .failed(reason):
            return .failed(reason)
        case .stopped:
            return .stopped
        }
        let inspection = await outline(of: tab, in: browser, within: withinSelector, loadsWholePageFirst: loadsWholePageFirst, stopSignal: stopSignal)
        await closeKitTab(tab)
        return inspection
    }

    private func outline(of tab: KitPageTab, in browser: KitPageBrowser, within withinSelector: String?, loadsWholePageFirst: Bool, stopSignal: KitRunStopSignal) async -> KitPageInspection {
        guard let tabHost = BrowserPageMapBuilder.pageHost(fromWebAreaAddress: tab.address) else {
            return .failed("the tab in front in \(browser.name) isn't a web page.")
        }
        if channel.isPrivateWebsite(host: tabHost) {
            return .failed(KitScreenActionExecutor.privateWebsiteRefusal)
        }
        guard KitPageCodeRules.isExtensionVersion(tab.extensionVersion, atLeast: KitPageCodeRules.minimumExtensionVersionForWholePages) else {
            return .failed(KitPageCodeRules.outdatedExtensionReason(browserName: browser.name, version: tab.extensionVersion))
        }
        var outlineFields: [String: Any] = ["expectedHost": tabHost, "within": withinSelector ?? "", "loadAll": loadsWholePageFirst]
        if let tabIdentifier = tab.tabIdentifier { outlineFields["tabId"] = tabIdentifier }
        let answer: [String: Any]
        do {
            answer = try await sendStoppably(
                "pageOutline",
                fields: outlineFields,
                on: tab.connectionIdentifier,
                timeoutSeconds: Self.outlineAnswerTimeoutInSeconds + (loadsWholePageFirst ? Self.wholePageLoadSeconds : 0),
                stopSignal: stopSignal
            )
        } catch {
            if stopSignal.isStopRequested || error is CancellationError { return .stopped }
            if case .extensionReported("unknown request type")? = error as? BrowserExtensionBridgeError {
                return .failed(KitPageCodeRules.outdatedExtensionReason(browserName: browser.name, version: tab.extensionVersion))
            }
            if case let .extensionReported(extensionWords)? = error as? BrowserExtensionBridgeError, !extensionWords.isEmpty {
                return .failed(extensionWords)
            }
            return .failed("elfhub's extension in \(browser.name) didn't send the page's outline.")
        }
        // The tab may have moved on since it was checked.
        let returnedAddress = answer["url"] as? String ?? tab.address
        guard let returnedHost = BrowserPageMapBuilder.pageHost(fromWebAreaAddress: returnedAddress),
              !channel.isPrivateWebsite(host: returnedHost) else {
            return .failed(KitScreenActionExecutor.privateWebsiteRefusal)
        }
        return .outline(
            host: returnedHost,
            address: returnedAddress,
            title: answer["title"] as? String ?? "",
            text: answer["outline"] as? String ?? "",
            wasCut: answer["truncated"] as? Bool == true
        )
    }

    // MARK: The browser and its tab

    private enum TabPreparation {
        case ready(KitPageBrowser, KitPageTab)
        case failed(String)
        case stopped
    }

    /// The browser chosen and the tab the code runs in. A page to open is
    /// opened by the extension in a tab of its own — in the background
    /// when asked, else in front — which it closes after; an older
    /// extension, or several profiles connected (only the window in front
    /// tells which one to use), gets it opened through macOS in front, as
    /// before. Without a page, the focused window's tab, brought to the front.
    private func preparedTab(opening pageToOpen: URL?, inBackground: Bool, deadline: Date, stopSignal: KitRunStopSignal) async -> TabPreparation {
        guard let browser = KitPageCodeRules.chosenBrowser(
            connectedBrowsers: channel.connectedBrowsers(),
            frontmostProcessIdentifier: channel.frontmostProcessIdentifier,
            defaultBrowserBundleIdentifier: channel.defaultBrowserBundleIdentifier()
        ) else {
            return .failed("pages are reached through elfhub's browser extension, and it isn't connected in any browser (Settings › Browser extension).")
        }
        if channel.isPrivacyBlockedApplication(browser.bundleIdentifier) {
            return .failed("\(browser.name) is on the private apps list: that's the user's step.")
        }
        if stopSignal.isStopRequested { return .stopped }
        if let pageToOpen, let kitTabConnection = kitTabConnection(of: browser) {
            return await openedKitTab(pageToOpen, in: browser, on: kitTabConnection, inBackground: inBackground, stopSignal: stopSignal)
        }
        if channel.frontmostProcessIdentifier != browser.processIdentifier {
            guard await channel.bringToFront(browser) else {
                return .failed("\(browser.name) didn't come to the front.")
            }
        }

        guard let pageToOpen else {
            guard let focusedTab = await channel.focusedTab(of: browser) else {
                return .failed("elfhub's extension doesn't answer for \(browser.name)'s window in front (a private window, or another profile without the extension).")
            }
            return .ready(browser, focusedTab)
        }
        guard await channel.open(pageToOpen, in: browser) else {
            return .failed("couldn't open \(pageToOpen.absoluteString) in \(browser.name).")
        }
        let wantedHost = KitCommandPlacement.withoutWWW(pageToOpen.host ?? "")
        let openingDeadline = min(deadline, currentDate().addingTimeInterval(Self.pageOpeningWaitInSeconds))
        while true {
            if stopSignal.isStopRequested { return .stopped }
            if let focusedTab = await channel.focusedTab(of: browser),
               BrowserPageMapBuilder.pageHost(fromWebAreaAddress: focusedTab.address).map(KitCommandPlacement.withoutWWW) == wantedHost {
                return .ready(browser, focusedTab)
            }
            guard currentDate() < openingDeadline else {
                return .failed("\(pageToOpen.absoluteString) didn't open in \(browser.name)'s window in front.")
            }
            await channel.pause(seconds: Self.pollIntervalInSeconds)
        }
    }

    /// The browser's one connection from an extension that opens a
    /// command's tab itself; nil for an older one, or several profiles.
    private func kitTabConnection(of browser: KitPageBrowser) -> KitPageConnection? {
        let connections = channel.extensionConnections(of: browser)
        guard connections.count == 1, let onlyConnection = connections.first,
              KitPageCodeRules.isExtensionVersion(onlyConnection.extensionVersion, atLeast: KitPageCodeRules.minimumExtensionVersionForKitTabs) else {
            return nil
        }
        return onlyConnection
    }

    /// The page opened by the extension in a tab of its own ("openTab"),
    /// and that tab on the page's host — a sign-in page elsewhere closes it.
    private func openedKitTab(
        _ pageToOpen: URL,
        in browser: KitPageBrowser,
        on connection: KitPageConnection,
        inBackground: Bool,
        stopSignal: KitRunStopSignal
    ) async -> TabPreparation {
        if !inBackground, channel.frontmostProcessIdentifier != browser.processIdentifier {
            guard await channel.bringToFront(browser) else {
                return .failed("\(browser.name) didn't come to the front.")
            }
        }
        let answer: [String: Any]
        do {
            answer = try await sendStoppably(
                "openTab",
                fields: ["address": pageToOpen.absoluteString, "inFront": !inBackground],
                on: connection.connectionIdentifier,
                timeoutSeconds: Self.kitTabOpeningTimeoutInSeconds,
                stopSignal: stopSignal
            )
        } catch {
            if stopSignal.isStopRequested || error is CancellationError { return .stopped }
            if case let .extensionReported(extensionWords)? = error as? BrowserExtensionBridgeError, !extensionWords.isEmpty {
                return .failed("couldn't open \(pageToOpen.absoluteString) in \(browser.name): \(extensionWords).")
            }
            return .failed("couldn't open \(pageToOpen.absoluteString) in \(browser.name).")
        }
        guard let tabIdentifier = (answer["tabId"] as? NSNumber)?.intValue else {
            return .failed("couldn't open \(pageToOpen.absoluteString) in \(browser.name).")
        }
        let openedTab = KitPageTab(
            connectionIdentifier: connection.connectionIdentifier,
            address: answer["url"] as? String ?? "",
            userScriptsAllowed: answer["userScriptsAllowed"] as? Bool == true,
            extensionVersion: connection.extensionVersion,
            tabIdentifier: tabIdentifier,
            isInBackground: inBackground
        )
        if stopSignal.isStopRequested {
            await closeKitTab(openedTab)
            return .stopped
        }
        let wantedHost = KitCommandPlacement.withoutWWW(pageToOpen.host ?? "")
        let reachedHost = BrowserPageMapBuilder.pageHost(fromWebAreaAddress: openedTab.address).map(KitCommandPlacement.withoutWWW)
        guard reachedHost == wantedHost else {
            await closeKitTab(openedTab)
            if let reachedHost, channel.isPrivateWebsite(host: reachedHost) {
                return .failed(KitScreenActionExecutor.privateWebsiteRefusal)
            }
            return .failed("\(pageToOpen.absoluteString) went to \(reachedHost ?? "a page that isn't a web page") instead in \(browser.name): the user may be signed out of \(wantedHost) there.")
        }
        return .ready(browser, openedTab)
    }

    /// Closes a tab the extension opened for a command — also when the run
    /// was stopped, so in a task of its own, which cancellation doesn't end.
    /// Nothing for the user's own tab. The extension leaves it open when the
    /// user has gone to it.
    private func closeKitTab(_ tab: KitPageTab) async {
        guard let tabIdentifier = tab.tabIdentifier else { return }
        let channel = self.channel
        await Task { @MainActor in
            _ = try? await channel.send(
                "closeTab",
                fields: ["tabId": tabIdentifier],
                on: tab.connectionIdentifier,
                timeoutSeconds: Self.tabClosingTimeoutInSeconds
            )
        }.value
    }

    /// Sends a request that Stop and cancellation end at once.
    private func sendStoppably(
        _ requestType: String,
        fields: [String: Any],
        on connectionIdentifier: UUID,
        timeoutSeconds: Double,
        stopSignal: KitRunStopSignal
    ) async throws -> [String: Any] {
        let channel = self.channel
        let requestTask = Task { @MainActor in
            try await channel.send(requestType, fields: fields, on: connectionIdentifier, timeoutSeconds: timeoutSeconds)
        }
        stopSignal.onStop { requestTask.cancel() }
        return try await withTaskCancellationHandler {
            try await requestTask.value
        } onCancel: {
            requestTask.cancel()
        }
    }

    static func failureReason(for error: Error, commandReference: KitCommandReference, command: KitCommand, browserName: String, extensionVersion: String? = nil) -> String {
        switch error as? BrowserExtensionBridgeError {
        case let .extensionReported(extensionWords):
            if extensionWords == "unknown request type" {
                return KitPageCodeRules.outdatedExtensionReason(browserName: browserName, version: extensionVersion)
            }
            if extensionWords == "timed out" || extensionWords.hasSuffix("out of time") {
                return "\(commandReference) took longer than \(command.timeoutInSeconds) s."
            }
            if extensionWords == "user scripts are off" {
                return "\(browserName) doesn't let elfhub's extension run page code yet: \"Allow User Scripts\" is off. The chrome/allow-user-scripts command turns it on."
            }
            return extensionWords.isEmpty ? "the page code didn't work." : extensionWords
        case .timedOut:
            return "\(commandReference) took longer than \(command.timeoutInSeconds) s."
        case .notConnected, .connectionClosed:
            return "elfhub's extension in \(browserName) went away while the page code ran."
        case .couldNotListen, .socketInUseByAnotherApp:
            return "elfhub's browser bridge isn't running."
        case nil:
            return "the page code didn't work: \(error.localizedDescription)"
        }
    }

    /// Errors that come from the command's own code (it threw, returned
    /// nothing or too much, ran out of time), not from reaching the page.
    static func isTheCodesFault(_ error: Error) -> Bool {
        switch error as? BrowserExtensionBridgeError {
        case let .extensionReported(extensionWords):
            return extensionWords.hasPrefix("the page code failed")
                || extensionWords.hasPrefix("the page code returned nothing")
                || extensionWords.hasPrefix("its result is longer than")
                || extensionWords == "timed out"
                || extensionWords.hasSuffix("out of time")
        case .timedOut:
            return true
        default:
            return false
        }
    }

    private static let stopped = KitCommandResult(outcome: .stopped, summary: "stopped.")

    private static func failed(_ reason: String) -> KitCommandResult {
        KitCommandResult(outcome: .failed, summary: String(reason.prefix(KitCommandResult.maximumSummaryCharacters)))
    }
}

// MARK: - The real Mac

@MainActor
final class LiveKitPageCodeChannel: KitPageCodeChannel {
    private let bridge: BrowserExtensionBridge
    /// A ping is quick; a slow one means the extension isn't really there.
    static let pingTimeoutSeconds = 2.0
    static let bringToFrontWaitInSeconds = 3.0

    init(bridge: BrowserExtensionBridge) {
        self.bridge = bridge
    }

    var frontmostProcessIdentifier: pid_t? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    func connectedBrowsers() -> [KitPageBrowser] {
        var browsers: [KitPageBrowser] = []
        for connection in bridge.connections where !browsers.contains(where: { $0.processIdentifier == connection.browserProcessIdentifier }) {
            browsers.append(KitPageBrowser(
                processIdentifier: connection.browserProcessIdentifier,
                bundleIdentifier: connection.browserBundleIdentifier,
                name: connection.browserName
            ))
        }
        return browsers
    }

    func extensionConnections(of browser: KitPageBrowser) -> [KitPageConnection] {
        bridge.connections(forBrowserProcessIdentifier: browser.processIdentifier).map { connection in
            KitPageConnection(connectionIdentifier: connection.connectionIdentifier, extensionVersion: connection.extensionVersion)
        }
    }

    func defaultBrowserBundleIdentifier() -> String? {
        guard let probeURL = URL(string: "https://example.com"),
              let browserURL = NSWorkspace.shared.urlForApplication(toOpen: probeURL) else { return nil }
        return Bundle(url: browserURL)?.bundleIdentifier
    }

    /// Through Launch Services, as `elfhub act open-app` does: an app that
    /// isn't in front itself (elfhub while the user works elsewhere) can't
    /// make another one active with NSRunningApplication.activate on
    /// recent macOS, which is why a run once failed with "didn't come to
    /// the front".
    func bringToFront(_ browser: KitPageBrowser) async -> Bool {
        guard let browserURL = NSRunningApplication(processIdentifier: browser.processIdentifier)?.bundleURL else { return false }
        let openConfiguration = NSWorkspace.OpenConfiguration()
        openConfiguration.activates = true
        _ = try? await NSWorkspace.shared.openApplication(at: browserURL, configuration: openConfiguration)
        var secondsWaited = 0.0
        while secondsWaited < Self.bringToFrontWaitInSeconds {
            if frontmostProcessIdentifier == browser.processIdentifier { return true }
            await pause(seconds: 0.1)
            secondsWaited += 0.1
        }
        return frontmostProcessIdentifier == browser.processIdentifier
    }

    func open(_ address: URL, in browser: KitPageBrowser) async -> Bool {
        guard let browserURL = NSRunningApplication(processIdentifier: browser.processIdentifier)?.bundleURL else { return false }
        let openConfiguration = NSWorkspace.OpenConfiguration()
        openConfiguration.activates = true
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.open([address], withApplicationAt: browserURL, configuration: openConfiguration) { _, openError in
                continuation.resume(returning: openError == nil)
            }
        }
    }

    func focusedTab(of browser: KitPageBrowser) async -> KitPageTab? {
        var focusedTabs: [KitPageTab] = []
        for connection in bridge.connections(forBrowserProcessIdentifier: browser.processIdentifier) {
            guard let pingResponse = try? await bridge.request(
                "ping",
                elementIdentifier: nil,
                on: connection.connectionIdentifier,
                timeoutSeconds: Self.pingTimeoutSeconds
            ), pingResponse["browserWindowFocused"] as? Bool == true else { continue }
            focusedTabs.append(KitPageTab(
                connectionIdentifier: connection.connectionIdentifier,
                address: pingResponse["url"] as? String ?? "",
                userScriptsAllowed: pingResponse["userScriptsAllowed"] as? Bool == true,
                extensionVersion: connection.extensionVersion
            ))
        }
        // One profile's window is focused; two answering "focused" means
        // the extension can't tell which window is in front.
        return focusedTabs.count == 1 ? focusedTabs[0] : nil
    }

    func send(_ requestType: String, fields: [String: Any], on connectionIdentifier: UUID, timeoutSeconds: Double) async throws -> [String: Any] {
        try await bridge.request(requestType, fields: fields, on: connectionIdentifier, timeoutSeconds: timeoutSeconds)
    }

    func isPrivacyBlockedApplication(_ bundleIdentifier: String) -> Bool {
        ScreenCapturePrivacyBlocklist.shared.isBlocked(bundleIdentifier: bundleIdentifier)
    }

    func isPrivateWebsite(host: String) -> Bool {
        PrivateWebsiteList.shared.isPrivate(host: host)
    }

    func pause(seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
    }
}
