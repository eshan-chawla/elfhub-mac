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
//      app, and it is brought to the front — page code runs where the
//      user can see it, in the focused window's active tab;
//    • the command's `page:` address (inputs filled in, URL-encoded) is
//      opened first when it has one, and the tab must reach its host;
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

/// The focused window's active tab, as the extension answered a ping.
nonisolated struct KitPageTab: Equatable, Sendable {
    let connectionIdentifier: UUID
    let address: String
    let userScriptsAllowed: Bool
}

/// What running page code needs from the Mac and the bridge (faked in tests).
@MainActor
protocol KitPageCodeChannel: AnyObject {
    var frontmostProcessIdentifier: pid_t? { get }
    /// The browsers the extension is connected from, oldest connection first.
    func connectedBrowsers() -> [KitPageBrowser]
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
}

private extension CharacterSet {
    /// What may stay as it is inside a query value or a path segment.
    static let urlQueryValueAllowed: CharacterSet = {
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
        stopSignal: KitRunStopSignal
    ) async -> KitCommandResult {
        let deadline = currentDate().addingTimeInterval(TimeInterval(command.timeoutInSeconds))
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

        let browser: KitPageBrowser
        let tab: KitPageTab
        switch await preparedTab(opening: pageToOpen, deadline: deadline, stopSignal: stopSignal) {
        case let .ready(readyBrowser, readyTab):
            browser = readyBrowser
            tab = readyTab
        case let .failed(reason):
            return Self.failed(reason)
        case .stopped:
            return Self.stopped
        }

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
        if stopSignal.isStopRequested { return Self.stopped }

        let secondsLeft = deadline.timeIntervalSince(currentDate())
        guard secondsLeft > 0 else {
            return Self.failed("\(commandReference) took longer than \(command.timeoutInSeconds) s.")
        }
        let requestFields: [String: Any] = [
            "code": code,
            "inputs": inputs,
            "expectedHost": tabHost,
            "timeoutMilliseconds": Int(secondsLeft * 1000),
        ]
        let answer: [String: Any]
        do {
            answer = try await sendStoppably(
                "runPageCode",
                fields: requestFields,
                on: tab.connectionIdentifier,
                timeoutSeconds: secondsLeft + Self.answerMarginInSeconds,
                stopSignal: stopSignal
            )
        } catch {
            if stopSignal.isStopRequested || error is CancellationError { return Self.stopped }
            return Self.failed(Self.failureReason(for: error, commandReference: commandReference, command: command, browserName: browser.name))
        }
        if stopSignal.isStopRequested { return Self.stopped }

        let resultJSON = answer["resultJSON"] as? String ?? "null"
        let resultText = KitPageCodeRules.resultText(fromResultJSON: resultJSON)
        return KitCommandResult(
            outcome: .done,
            summary: String(resultText.prefix(KitCommandResult.maximumSummaryCharacters)),
            standardOutput: resultText
        )
    }

    /// A page's structure as an outline (the extension's "pageOutline",
    /// read only), for an Elf writing page code: the page at `pageToOpen`
    /// (opened first), else the tab in front; `withinSelector` narrows it
    /// to one part. Never a private website or app.
    func inspectPage(opening pageToOpen: URL?, within withinSelector: String?, stopSignal: KitRunStopSignal) async -> KitPageInspection {
        if let pageHost = pageToOpen?.host?.lowercased(), channel.isPrivateWebsite(host: pageHost) {
            return .failed(KitScreenActionExecutor.privateWebsiteRefusal)
        }
        let deadline = currentDate().addingTimeInterval(Self.inspectionTimeoutInSeconds)
        let browser: KitPageBrowser
        let tab: KitPageTab
        switch await preparedTab(opening: pageToOpen, deadline: deadline, stopSignal: stopSignal) {
        case let .ready(readyBrowser, readyTab):
            browser = readyBrowser
            tab = readyTab
        case let .failed(reason):
            return .failed(reason)
        case .stopped:
            return .stopped
        }
        guard let tabHost = BrowserPageMapBuilder.pageHost(fromWebAreaAddress: tab.address) else {
            return .failed("the tab in front in \(browser.name) isn't a web page.")
        }
        if channel.isPrivateWebsite(host: tabHost) {
            return .failed(KitScreenActionExecutor.privateWebsiteRefusal)
        }
        let answer: [String: Any]
        do {
            answer = try await sendStoppably(
                "pageOutline",
                fields: ["expectedHost": tabHost, "within": withinSelector ?? ""],
                on: tab.connectionIdentifier,
                timeoutSeconds: Self.outlineAnswerTimeoutInSeconds,
                stopSignal: stopSignal
            )
        } catch {
            if stopSignal.isStopRequested || error is CancellationError { return .stopped }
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

    /// The browser chosen, brought to the front, the page opened when
    /// given (and its tab on that page's host), and the focused window's
    /// tab as the extension sees it.
    private func preparedTab(opening pageToOpen: URL?, deadline: Date, stopSignal: KitRunStopSignal) async -> TabPreparation {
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

    static func failureReason(for error: Error, commandReference: KitCommandReference, command: KitCommand, browserName: String) -> String {
        switch error as? BrowserExtensionBridgeError {
        case let .extensionReported(extensionWords):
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

    func defaultBrowserBundleIdentifier() -> String? {
        guard let probeURL = URL(string: "https://example.com"),
              let browserURL = NSWorkspace.shared.urlForApplication(toOpen: probeURL) else { return nil }
        return Bundle(url: browserURL)?.bundleIdentifier
    }

    func bringToFront(_ browser: KitPageBrowser) async -> Bool {
        guard let runningBrowser = NSRunningApplication(processIdentifier: browser.processIdentifier) else { return false }
        runningBrowser.activate()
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
                userScriptsAllowed: pingResponse["userScriptsAllowed"] as? Bool == true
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
