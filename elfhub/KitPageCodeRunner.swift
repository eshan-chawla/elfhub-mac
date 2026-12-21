//
//  KitPageCodeRunner.swift
//  elfhub
//
//  Runs a page command's run.js inside a web page, through elfhub's
//  browser extension ("runPageCode", chrome.userScripts in a world of its
//  own). Before the code is sent:
//    • the kit lists sites, and the page is on one of them (host or a
//      subdomain of it, "www." aside), not on elfhub's private list, and
//      not on this Mac or its network (whatever the kit lists);
//    • the browser is one the extension is connected from (the one in
//      front, else the default browser, else the first), not a private
//      app;
//    • a command with a `page:` address (inputs filled in, URL-encoded)
//      gets it opened by the extension (1.8.0 on) in a tab of its own in
//      the background — a collapsed "elfhub" tab group, out of the user's
//      way — which must reach the page's host and is closed when the run
//      ends. Hidden tabs are barely drawn, so a page that loads its list as
//      it scrolls may not load it there (the extension sends it the scroll
//      events Chrome holds back, which is often enough): a run that loaded
//      a list in the background (or failed, or didn't finish one) runs once
//      more with its page shown — in a small window of its own that doesn't
//      take focus or touch the user's tabs, closed after — and what that
//      shows is kept per command (KitPagePlacement, in .stats.json) so later
//      runs go straight where they work. The completeness check (whole page
//      loaded first) always runs shown apart. The browser is never brought
//      to the front for a command with a page;
//    • a command without a page runs in the focused window's active tab,
//      with the browser brought to the front, as does every command with an
//      older extension or several profiles connected (its card says why);
//    • the browser lets the extension run user scripts ("Allow User
//      Scripts", which chrome/allow-user-scripts turns on);
//    • the extension is 1.11.0 or later, so it checks the page itself
//      (an outline needs it too), and 1.14.0 or later for a Kit Spec
//      command, whose code uses the spec's `kit` object.
//  The extension checks the host inside the page, in the code it injects,
//  and elfhub checks the address it reports before using the result. The
//  code runs once with `elfhub.inputs` (also named `kit.inputs`; a Kit Spec
//  command's numbers and booleans as their types), and its result comes back as JSON,
//  which the extension drops when it holds what a password field holds.
//  The command's timeout bounds the whole run; Stop and cancellation end
//  the wait.
//
//  KitCommandRunner calls this for page commands, after the kit's check,
//  so the trust rules are the same as for scripts. inspect_page uses the
//  same browser and tab steps to read a page's outline ("pageOutline",
//  read only unless `loadAll` is set; a page the Elf was led to or one of
//  its checked kits' sites; never a private website, this Mac or its
//  network) for an Elf writing page code.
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
    /// Where the extension says that tab's small window of its own went
    /// (global screen points, top-left origin) and its page's title, for a
    /// tab shown apart by an extension of 1.12.0 or later; nil otherwise.
    var shownApartWindow: KitPageShownApartWindow? = nil
}

/// One connection of elfhub's extension from a browser (one per profile).
nonisolated struct KitPageConnection: Equatable, Sendable {
    let connectionIdentifier: UUID
    let extensionVersion: String?
}

/// Where a page command's page opens.
nonisolated enum KitPagePlacement: Equatable, Sendable {
    /// In a tab in the background; when the code loaded a list there, once
    /// more shown apart, to see whether the tab being out of sight cost
    /// part of it (a page that loads as it scrolls barely does while hidden).
    case background
    /// In a tab in the background without that check: a run there once got
    /// what a run with the page shown got.
    case backgroundConfirmed
    /// Shown apart: its page loads its list only while it's shown.
    case shownApart
    /// Shown apart, as learnt without the extension's visibility helper
    /// (before 1.12.0, or from an older extension): tried once more in the
    /// background when the extension in use gives the helper and the code
    /// may run a second time, else shown apart.
    case shownApartUntilTriedWithTheHelper
}

/// A run's lists against the counts their page shows ("Received (31)").
nonisolated enum KitListCountVerdict: Equatable, Sendable {
    /// Every list reached the count its page shows.
    case reachedThePagesCount
    /// A list stopped below the count its page shows.
    case shortOfThePagesCount
    /// No list, or one whose page shows no count.
    case unknown
}

/// How the extension opens a tab of its own for a page. None touches the
/// user's tabs, and only one the user said yes to takes focus.
nonisolated enum KitPageOpening: Equatable, Sendable {
    /// A background tab of the window last used, in a collapsed "elfhub"
    /// tab group.
    case inBackground
    /// Shown in a small window of its own, in a corner of the window last
    /// used, so the page is drawn (and loads what it loads as it scrolls).
    case shownApart
    /// That small window in front, with the browser, for the run: only
    /// when the user said yes to seeing the page (the kit tool's
    /// show_page). The app they were in comes back after.
    case shownInFront
}

/// What a run with the page shown apart, after one in the background,
/// showed. Stored in .stats.json by its raw value, which never changes; an
/// earlier value that isn't one of these ("needsFront", from when such runs
/// took over the user's window) reads as nothing learnt yet.
nonisolated enum KitPagePlacementLesson: String, Codable, Equatable, Sendable {
    /// Shown, it got more, or worked where the background didn't, while the
    /// background tab didn't have the extension's visibility helper (every
    /// lesson from before 1.12.0): tried again with the helper once there.
    case needsShowing
    /// Shown, it got the same; or, with the visibility helper, the
    /// background run alone got every list to the count its page shows.
    case worksInBackground
    /// Shown, it got more, though the background tab had the helper.
    case needsShowingEvenWithTheHelper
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
    /// Makes the app the user was in the one in front again, after a page
    /// was shown in front for a run.
    func bringBack(processIdentifier: pid_t) async
    /// Lifts the browser's small window of its own above other apps'
    /// windows when they cover more than half of it, only while the browser
    /// isn't the app in front — AXRaise on that one window (found by its
    /// frame and title), never activating the browser; true when it was
    /// lifted.
    func raiseShownApartWindowIfCovered(of browser: KitPageBrowser, window: KitPageShownApartWindow) async -> Bool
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

    /// Why page code never runs, and no page is opened, on `host`
    /// (`isOnThisMacOrItsNetwork`), whatever a kit lists, so no page or kit
    /// can reach the user's router or printer.
    static func privateNetworkRefusal(host: String) -> String {
        "\(host) is on this Mac or its own network, which elfhub never opens or runs page code on."
    }

    /// Whether `host` may be on this Mac or its network, so no page there is
    /// opened and no page code runs there. It goes further than fetch_page's
    /// `FetchPageURLPolicy.isPrivateNetworkHost` (which it includes): here the
    /// browser looks the name up and reads numbers its own way, so:
    /// - every IP literal, public or not, is refused: IPv6, and any host the
    ///   browser reads as IPv4, which is one whose last label is a number in
    ///   decimal, octal or hex (the URL standard's rule), so 0x7f.1, 127.1
    ///   and 2130706433 too. Kits and Elfs name sites, so little is lost;
    /// - so are one-word names, localhost, and names under .localhost,
    ///   .local, .lan, .home.arpa, .internal or .intranet.
    /// A host that can't be read is refused.
    static func isOnThisMacOrItsNetwork(host: String) -> Bool {
        if FetchPageURLPolicy.isPrivateNetworkHost(host) { return true }
        var normalizedHost = host.lowercased()
        while normalizedHost.hasSuffix(".") { normalizedHost.removeLast() }
        guard !normalizedHost.isEmpty else { return true }
        if normalizedHost.contains(":") || normalizedHost.hasPrefix("[") { return true }
        let hostLabels = normalizedHost.split(separator: ".", omittingEmptySubsequences: false)
        guard hostLabels.count > 1, let lastLabel = hostLabels.last else { return true }
        if isIPv4Number(lastLabel) { return true }
        return localNetworkNames.contains { localNetworkName in
            normalizedHost == localNetworkName || normalizedHost.hasSuffix("." + localNetworkName)
        }
    }

    /// Names that only ever reach this Mac or the network it's on.
    private static let localNetworkNames = ["localhost", "local", "lan", "home.arpa", "internal", "intranet"]

    /// Whether a host's label is a number the browser reads as part of an
    /// IPv4 address: digits (decimal, or octal after a leading 0), or 0x
    /// and hex digits (0x alone is 0).
    private static func isIPv4Number(_ hostLabel: Substring) -> Bool {
        let decimalDigits = "0123456789"
        if !hostLabel.isEmpty, hostLabel.allSatisfy({ decimalDigits.contains($0) }) { return true }
        guard hostLabel.hasPrefix("0x") else { return false }
        return hostLabel.dropFirst(2).allSatisfy { (decimalDigits + "abcdef").contains($0) }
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
        ["elfhub.loadAll", "elfhub.scrollToEnd", "kit.loadAll", "kit.scrollToEnd"].contains { code.contains($0) }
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
        "elfhub's extension in \(browserName) is an older version (\(version ?? "unknown")): reload it — run chrome/reload-extension, or the user can press Reload in Settings › Tools and capabilities › Browser extension — then try again."
    }

    /// The extension that opens a command's page in a tab of its own (in
    /// the background, or shown in a small window of its own) and closes it
    /// after. Older ones get the page opened through macOS, in front.
    static let minimumExtensionVersionForKitTabs = "1.8.0"

    /// The extension that can put the small window in front when the user
    /// said yes to seeing the page (and close it after).
    static let minimumExtensionVersionForPagesShownInFront = "1.9.0"

    /// The extension that checks the page's host inside the page, in the
    /// code it injects, and says which page the code ran on; runs nothing on
    /// a page whose password fields it couldn't read, nor once a request
    /// timed out; and leaves a text area's and an editor's text out of a
    /// page's outline. No older one gets page code (its check could pass for
    /// a tab that then moved on) or is asked for an outline.
    static let minimumExtensionVersionForCheckedPageCode = "1.11.0"

    /// The extension that hands page code Kit Spec's `kit` object (the same
    /// frozen object as `elfhub`) and gives number and boolean inputs as
    /// their types. A Kit Spec page command needs it: an older one would
    /// fail on its first `kit.` with "kit is not defined".
    static let minimumExtensionVersionForKitObject = "1.14.0"

    /// Why a command's page opens in front, through macOS, rather than in a
    /// tab of the extension's own: said on the command's card.
    static func reasonForOpeningInFront(browserName: String, connections: [KitPageConnection]) -> String {
        if connections.count > 1 {
            return "in the front: elfhub's extension is connected from \(connections.count) \(browserName) profiles, and only the window in front tells which one to use"
        }
        let versionText = connections.first?.extensionVersion.map { "is version \($0)" } ?? "hasn't said which version it is"
        return "in the front: elfhub's extension in \(browserName) \(versionText) and can't open pages out of the way (from \(minimumExtensionVersionForKitTabs)); Reload it in Settings › Tools and capabilities › Browser extension"
    }

    /// Whether a run in a background tab may have got less than the page
    /// holds because the tab was out of sight: its code failed (a waitFor
    /// that never appeared, time ran out), a list didn't finish, or —
    /// until a run with the page shown once matched — it loaded a list there.
    static func mayHaveMissedWhileHidden(_ backgroundResult: KitCommandResult, placement: KitPagePlacement) -> Bool {
        guard backgroundResult.ranInBackgroundTab, backgroundResult.outcome != .stopped else { return false }
        if backgroundResult.outcome == .failed && backgroundResult.isTheCodesFault { return true }
        if backgroundResult.listLoadingProblem != nil { return true }
        if backgroundResult.ranWithVisibilityHelper && backgroundResult.listCountVerdict == .shortOfThePagesCount { return true }
        return placement == .background && backgroundResult.loadedWhileHidden
    }

    /// The extension that gives a tab it opened hidden its visibility
    /// helper (and says where a small window of its own went).
    static let minimumExtensionVersionForVisibilityHelper = "1.12.0"

    /// A run's lists against the counts their page shows: short when any
    /// list stopped below its page's count, reached when every list has a
    /// count and loaded exactly that many, else unknown. A list that loaded
    /// more than its page shows says the number read near it wasn't its
    /// count, so it tells nothing.
    static func listCountVerdict(fromListOutcomes listOutcomes: [[String: Any]]) -> KitListCountVerdict {
        guard !listOutcomes.isEmpty else { return .unknown }
        var everyListLoadedExactlyItsCount = true
        for listOutcome in listOutcomes {
            let loadedCount = (listOutcome["count"] as? NSNumber)?.intValue ?? 0
            guard let shownCount = (listOutcome["shownCount"] as? NSNumber)?.intValue else {
                everyListLoadedExactlyItsCount = false
                continue
            }
            if loadedCount < shownCount { return .shortOfThePagesCount }
            if loadedCount != shownCount { everyListLoadedExactlyItsCount = false }
        }
        return everyListLoadedExactlyItsCount ? .reachedThePagesCount : .unknown
    }

    /// Whether a background run with the visibility helper got all of its
    /// page: done, every list finished and loaded the count its page
    /// shows. Two such runs that agree (`backgroundRunsAgree`) need no run
    /// shown apart to compare, and the command is learnt as working in the
    /// background.
    static func helperGotTheWholeList(_ backgroundResult: KitCommandResult) -> Bool {
        backgroundResult.ranInBackgroundTab && backgroundResult.ranWithVisibilityHelper && backgroundResult.outcome == .done
            && backgroundResult.listLoadingProblem == nil && backgroundResult.listCountVerdict == .reachedThePagesCount
    }

    /// Whether two background runs with the visibility helper both got
    /// their whole list and got the same: the same number of things, or,
    /// when the result says no number, the same result. A count read wrong
    /// once (a number near the list that isn't its count) seldom matches a
    /// list twice.
    static func backgroundRunsAgree(_ firstResult: KitCommandResult, _ secondResult: KitCommandResult) -> Bool {
        guard helperGotTheWholeList(firstResult), helperGotTheWholeList(secondResult) else { return false }
        let firstCount = KitCompletenessRules.itemCount(ofResultText: firstResult.standardOutput)
        let secondCount = KitCompletenessRules.itemCount(ofResultText: secondResult.standardOutput)
        if let firstCount, let secondCount { return firstCount == secondCount }
        return firstCount == nil && secondCount == nil && firstResult.standardOutput == secondResult.standardOutput
    }

    /// Whether a background run whose page had the extension's visibility
    /// helper still came back short: its code failed, a list it loaded
    /// stopped before its end, or below the count its page shows. Only then
    /// is the shown-apart run's small window lifted above others when they
    /// cover it (`KitPageWindowRaiser`).
    static func helperFellShort(_ backgroundResult: KitCommandResult) -> Bool {
        guard backgroundResult.ranInBackgroundTab, backgroundResult.ranWithVisibilityHelper, backgroundResult.outcome != .stopped else { return false }
        if backgroundResult.outcome == .failed { return backgroundResult.isTheCodesFault }
        return backgroundResult.listLoadingProblem != nil || backgroundResult.listCountVerdict == .shortOfThePagesCount
    }

    /// Any assignment operator (`=`, `+=`, `||=`, `??=`, `**=`, `>>>=` …),
    /// whitespace allowed before it; never a comparison (`==`, `===`, `!=`,
    /// `<=`, `>=`), since `=` mustn't be followed by another `=`.
    private static let assignmentOperatorPattern = #"\s*(?:\*\*|<<|>>>?|\|\||&&|\?\?|[-+*/%&|^])?=(?!=)"#

    /// What changes a page, or sends something from it, other than a click,
    /// judged from the text. A false match only means one run instead of two,
    /// so these are wide; each stays linear (no nested repeats), as page code
    /// can be long:
    /// - names that submit, send events, type or set an attribute, as whole
    ///   words anywhere, so `form["submit"]()` and `.submit.call(form)` count;
    /// - any assignment to a field's value, checked or selected state, after
    ///   "." or as `["value"]` (a bare `selectedIndex` too). Text can't tell
    ///   a field's textContent from any element's, so that isn't counted;
    /// - setting properties another way: `Object.assign(`, `Reflect.`,
    ///   `defineProperty`;
    /// - a form's `.reset(`;
    /// - a property whose name is built at run time, which the text can't
    ///   tell: a string joined inside brackets (`el["cl" + "ick"]`), a
    ///   template literal in them, or any bracket access called at once
    ///   (`el[name]()`). Unsure counts as changing.
    private static let changesMoreThanClicksPattern = [
        #"\b(?:submit|requestSubmit|dispatchEvent|execCommand|setAttribute)\b"#,
        #"\[[^\]\n]*["'`][^\]\n]*\+[^\]\n]*\]|\[[^\]\n]*\+[^\]\n]*["'`][^\]\n]*\]"#,
        #"\[\s*`"#,
        #"\[[^\]\n]*\]\s*\("#,
        #"(?:\.|\[\s*["'`])(?:value|checked|selected)(?:["'`]\s*\])?"# + assignmentOperatorPattern,
        #"\bselectedIndex(?:["'`]\s*\])?"# + assignmentOperatorPattern,
        #"\bObject\.assign\s*\("#,
        #"\bReflect\."#,
        #"\bdefineProperty"#,
        #"\.reset\s*\("#,
    ].joined(separator: "|")

    /// The words "click" and "onclick" anywhere, as a name or as text, so a
    /// method call, `["click"]`, `.click.call` and `element.onclick()` all
    /// count. Only an attribute selector such as `[onclick]`, which reads,
    /// doesn't. A false match only means one run instead of two.
    private static let clickPattern = #"\bclick\b|(?<!\[)\bonclick\b"#

    private static func pageCode(_ pageCode: String, matches pattern: String) -> Bool {
        pageCode.range(of: pattern, options: .regularExpression) != nil
    }

    /// Whether page code could submit, type into or press something on the
    /// page, judged from its text alone.
    static func pageCodeMayChangeThePage(_ pageCode: String) -> Bool {
        Self.pageCode(pageCode, matches: changesMoreThanClicksPattern) || Self.pageCode(pageCode, matches: clickPattern)
    }

    /// Like `pageCodeMayChangeThePage`, but not counting clicks.
    static func pageCodeChangesMoreThanClicks(_ pageCode: String) -> Bool {
        Self.pageCode(pageCode, matches: changesMoreThanClicksPattern)
    }

    /// Whether a run that may have missed part of the page may be repeated
    /// by itself, shown apart: only code that presses, submits and types
    /// nothing, since running anything else twice could repeat its effect.
    /// The list loaders' own "Show more" presses are the extension's, not in
    /// the code's text, so a list command that uses `elfhub.loadAll` still
    /// runs again; code that presses anything itself never does, whatever it
    /// declares.
    static func mayRunPageCodeAgainAutomatically(_ pageCode: String) -> Bool {
        !pageCodeMayChangeThePage(pageCode)
    }

    /// The earlier form: what a command declares no longer matters.
    static func mayRunPageCodeAgainAutomatically(_ pageCode: String, declaresOutputs: Bool) -> Bool {
        mayRunPageCodeAgainAutomatically(pageCode)
    }

    /// Where the page should open from now on, from the run in the
    /// background and the one shown apart after it; nil when the shown run
    /// didn't work either, or its window was out of sight too (behind other
    /// windows), which tells nothing.
    /// Which run's result the Elf gets, once the page was shown apart after
    /// the background: the background's when the shown run didn't work, or
    /// listed fewer things (its window was out of sight too, or the page
    /// changed); else the shown run's.
    static func betterResult(backgroundResult: KitCommandResult, shownResult: KitCommandResult) -> KitCommandResult {
        guard backgroundResult.outcome == .done else { return shownResult }
        guard shownResult.outcome == .done else { return backgroundResult }
        let shownCount = KitCompletenessRules.itemCount(ofResultText: shownResult.standardOutput) ?? 0
        let backgroundCount = KitCompletenessRules.itemCount(ofResultText: backgroundResult.standardOutput) ?? 0
        return backgroundCount > shownCount ? backgroundResult : shownResult
    }

    static func placementLesson(backgroundResult: KitCommandResult, shownResult: KitCommandResult) -> KitPagePlacementLesson? {
        guard shownResult.outcome == .done, shownResult.listLoadingProblem == nil, !shownResult.loadedWhileHidden else { return nil }
        // Learnt with the helper, it stays shown apart; without it, it is tried with the helper once the extension gives it.
        let needsShowing: KitPagePlacementLesson = backgroundResult.ranWithVisibilityHelper ? .needsShowingEvenWithTheHelper : .needsShowing
        if backgroundResult.outcome != .done || backgroundResult.listLoadingProblem != nil { return needsShowing }
        guard let shownCount = KitCompletenessRules.itemCount(ofResultText: shownResult.standardOutput) else { return .worksInBackground }
        let backgroundCount = KitCompletenessRules.itemCount(ofResultText: backgroundResult.standardOutput) ?? 0
        return shownCount > backgroundCount ? needsShowing : .worksInBackground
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

    /// How many things a result lists when it is a real list: a JSON array's length, or the longest array in a JSON
    /// object. Nil for text, a number or an object without an array.
    static func listedItemCount(ofResultText resultText: String) -> Int? {
        let trimmedText = resultText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsedValue = try? JSONSerialization.jsonObject(with: Data(trimmedText.utf8), options: [.fragmentsAllowed]) else { return nil }
        if let arrayValue = parsedValue as? [Any] { return arrayValue.count }
        if let objectValue = parsedValue as? [String: Any] {
            return objectValue.values.compactMap { ($0 as? [Any])?.count }.max()
        }
        return nil
    }

    /// A run's warning: a real list (a JSON array, or an object holding one) from a page that went on below what was
    /// loaded, by code that didn't load more. A date or a "count" in a text answer is not a list.
    static func mayBeIncomplete(resultText: String, pageContinuedBelow: Bool, codeLoadedMore: Bool) -> Bool {
        guard pageContinuedBelow, !codeLoadedMore, let listedCount = listedItemCount(ofResultText: resultText) else { return false }
        return listedCount >= 2
    }

    static let incompleteWarning = "This list may be incomplete: the page went on below what was loaded, and the command didn't load more (elfhub.loadAll)."

    static let outOfSightWarning = "This list may be incomplete: its page loads more only while it's on screen, and it was out of sight while it loaded (the small window elfhub shows it in can end up behind other windows). That isn't the command's fault, so don't fix it: say how many loaded, and that the rest show on the page itself. If the whole list matters, offer to run it again with the page shown for the run (show_page: true puts a small window in front for those seconds, then brings back what the user was in), and do it only once the user says yes."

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

/// How the extension's load of the whole page before a run ended (its `wholePageLoad` answer): it reached the
/// page's end and nothing more came for a moment; it stopped at its most screens while the page still grew
/// (more comes for as long as it is scrolled); or neither (it ran out of time, or the page is longer than the
/// screens it may scroll), so part of the page may never have loaded.
nonisolated enum KitWholePageLoad: String, Equatable, Sendable {
    case complete
    case endless
    case cutShort

    /// From the extension's `wholePageLoad` answer, `{ complete, endless }`.
    init(extensionAnswer: [String: Any]) {
        if extensionAnswer["complete"] as? Bool == true {
            self = .complete
        } else if extensionAnswer["endless"] as? Bool == true {
            self = .endless
        } else {
            self = .cutShort
        }
    }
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

    /// Whether elfhub's extension is connected from any browser now.
    var isExtensionConnected: Bool {
        !channel.connectedBrowsers().isEmpty
    }

    /// Whether the run should end: Stop was pressed, or the task running it
    /// was cancelled (the Elf's turn was).
    private func isStopped(_ stopSignal: KitRunStopSignal) -> Bool {
        stopSignal.isStopRequested || Task.isCancelled
    }

    /// Cancelling the task that runs it stops its `stopSignal`, whoever
    /// calls: Esc cancels the Elf's turn, and the run ends as stopped.
    /// The browser a run would use now (KitPageCodeRules.chosenBrowser), for
    /// its app level; nil when the extension isn't connected anywhere.
    func browserItWouldUse() -> KitPageBrowser? {
        KitPageCodeRules.chosenBrowser(
            connectedBrowsers: channel.connectedBrowsers(),
            frontmostProcessIdentifier: channel.frontmostProcessIdentifier,
            defaultBrowserBundleIdentifier: channel.defaultBrowserBundleIdentifier()
        )
    }

    func run(
        code: String,
        of command: KitCommand,
        in kit: Kit,
        reference commandReference: KitCommandReference,
        inputs: [String: String],
        loadsWholePageFirst: Bool = false,
        placement: KitPagePlacement = .background,
        showsPageInFront: Bool = false,
        stopSignal: KitRunStopSignal,
        onProgress: @escaping (String) -> Void = { _ in }
    ) async -> KitCommandResult {
        await withTaskCancellationHandler {
            await runUntilStopped(
                code: code, of: command, in: kit, reference: commandReference, inputs: inputs,
                loadsWholePageFirst: loadsWholePageFirst, placement: placement, showsPageInFront: showsPageInFront,
                stopSignal: stopSignal, onProgress: onProgress
            )
        } onCancel: {
            Task { @MainActor in stopSignal.stop() }
        }
    }

    private func runUntilStopped(
        code: String,
        of command: KitCommand,
        in kit: Kit,
        reference commandReference: KitCommandReference,
        inputs: [String: String],
        loadsWholePageFirst: Bool = false,
        placement: KitPagePlacement = .background,
        showsPageInFront: Bool = false,
        stopSignal: KitRunStopSignal,
        onProgress: @escaping (String) -> Void = { _ in }
    ) async -> KitCommandResult {
        guard !kit.websiteHosts.isEmpty else {
            return Self.failed("\(commandReference) can't run: page code runs only on its kit's sites, and the \(kit.name) kit lists none.")
        }
        // A Kit Spec command naming its `site` (in a kit of several) runs only there: every host check below, the page it
        // opens, the tab in front and the address after the run, reads the kit's sites as that one.
        var kit = kit
        if !command.siteHost.isEmpty {
            guard KitPageCodeRules.isOnKitSite(host: command.siteHost, siteHosts: kit.websiteHosts) else {
                return Self.failed("\(commandReference)'s site (\(command.siteHost)) isn't one of the \(kit.name) kit's sites (\(KitPageCodeRules.sitesText(kit.websiteHosts))).")
            }
            kit.websiteHosts = [command.siteHost]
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
            if KitPageCodeRules.isOnThisMacOrItsNetwork(host: pageHost) {
                return Self.failed(KitPageCodeRules.privateNetworkRefusal(host: pageHost))
            }
            if channel.isPrivateWebsite(host: pageHost) {
                return Self.failed(KitScreenActionExecutor.privateWebsiteRefusal)
            }
            pageToOpen = resolvedPageURL
        }

        // The user said yes to seeing the page: one run with it in front,
        // then back to the app they were in (when the browser is still the
        // one in front: they may have gone elsewhere meanwhile).
        if showsPageInFront, pageToOpen != nil {
            onProgress("shown in front for the run, as the user agreed, then back to what they were in")
            let processIdentifierToComeBackTo = channel.frontmostProcessIdentifier
            let shownInFrontResult = await runOnce(
                code: code, of: command, in: kit, reference: commandReference, inputs: inputs,
                opening: pageToOpen, as: .shownInFront, loadsWholePageFirst: loadsWholePageFirst,
                stopSignal: stopSignal, onProgress: onProgress
            )
            if let processIdentifierToComeBackTo,
               let frontmostProcessIdentifier = channel.frontmostProcessIdentifier,
               frontmostProcessIdentifier != processIdentifierToComeBackTo,
               channel.connectedBrowsers().contains(where: { $0.processIdentifier == frontmostProcessIdentifier }) {
                await channel.bringBack(processIdentifier: processIdentifierToComeBackTo)
            }
            return shownInFrontResult
        }

        // A page found to need showing without the extension's visibility
        // helper is tried once more in the background when the extension in
        // use gives it, unless the code may not run a second time (should the
        // background fall short, it couldn't be run shown apart after).
        var placement = placement
        // An old lesson tried in the background with the helper: unless that
        // run gets its whole list twice, a run shown apart settles it.
        var isTryingAnOldLessonWithTheHelper = false
        if placement == .shownApartUntilTriedWithTheHelper {
            isTryingAnOldLessonWithTheHelper = KitPageCodeRules.mayRunPageCodeAgainAutomatically(code)
                && chosenBrowsersExtensionGivesTheVisibilityHelper()
            placement = isTryingAnOldLessonWithTheHelper ? .background : .shownApart
        }

        // A command with a page of its own opens it in the background, out
        // of the user's way. Loading the whole page first scrolls it, which a
        // tab out of sight doesn't do, so the completeness check shows it
        // apart, as does a command whose page loads its list only while shown.
        let showsPageApart = loadsWholePageFirst || placement == .shownApart
        if pageToOpen != nil && placement == .shownApart && !loadsWholePageFirst {
            onProgress("in a small window of its own, without taking focus: its page loads its list only while it's shown")
        }
        let firstResult = await runOnce(
            code: code, of: command, in: kit, reference: commandReference, inputs: inputs,
            opening: pageToOpen, as: showsPageApart ? .shownApart : .inBackground, loadsWholePageFirst: loadsWholePageFirst,
            stopSignal: stopSignal, onProgress: onProgress
        )
        if firstResult.ranInBackgroundTab {
            onProgress("in a background tab")
        }
        // Page code that presses, submits or types isn't run a second time by
        // itself: its effect could happen twice. The first result keeps its
        // own "may be incomplete" signalling.
        let mayRunAgain = KitPageCodeRules.mayRunPageCodeAgainAutomatically(code)
        // With the visibility helper every list loaded the count its page
        // shows. Already known to work in the background, that's all. Else
        // it is learnt only when a second background run agrees (a number
        // near a list may not be its count): then nothing was missed, no
        // window is shown to compare, and the command stays in the
        // background from now on. Runs that don't agree are compared shown
        // apart, as without the helper.
        var backgroundResult = firstResult
        if KitPageCodeRules.helperGotTheWholeList(firstResult) {
            if placement == .backgroundConfirmed {
                onProgress("its whole list loaded in the background, with the page reading as on screen")
                return firstResult
            }
            guard mayRunAgain, !isStopped(stopSignal) else { return firstResult }
            onProgress("once more in a background tab, to see that its whole list comes the same way again")
            let secondBackgroundResult = await runOnce(
                code: code, of: command, in: kit, reference: commandReference, inputs: inputs,
                opening: pageToOpen, as: .inBackground, loadsWholePageFirst: false,
                stopSignal: stopSignal, onProgress: onProgress
            )
            if isStopped(stopSignal) { return secondBackgroundResult }
            if KitPageCodeRules.backgroundRunsAgree(firstResult, secondBackgroundResult) {
                onProgress("its whole list loaded in the background twice, with the page reading as on screen")
                var wholeListResult = firstResult
                wholeListResult.pagePlacementLesson = .worksInBackground
                return wholeListResult
            }
            backgroundResult = KitPageCodeRules.betterResult(backgroundResult: firstResult, shownResult: secondBackgroundResult)
        }
        // An old lesson whose run with the helper can't tell whether it got
        // everything (no count reached or missed) is settled shown apart.
        let oldLessonStillUnsettled = isTryingAnOldLessonWithTheHelper && backgroundResult.ranInBackgroundTab
            && backgroundResult.outcome != .stopped
        guard !isStopped(stopSignal), mayRunAgain,
              KitPageCodeRules.mayHaveMissedWhileHidden(backgroundResult, placement: placement) || oldLessonStillUnsettled else {
            return backgroundResult
        }
        onProgress("once more in a small window of its own, without taking focus, to see whether the tab being out of sight cost part of the page")
        let shownResult = await runOnce(
            code: code, of: command, in: kit, reference: commandReference, inputs: inputs,
            opening: pageToOpen, as: .shownApart, loadsWholePageFirst: false,
            raisesWindowWhenCovered: KitPageCodeRules.helperFellShort(backgroundResult),
            stopSignal: stopSignal, onProgress: onProgress
        )
        if isStopped(stopSignal) { return shownResult }
        // The Elf gets whichever found more: a shown run that didn't work, or
        // whose window was out of sight too, may have got less.
        var betterResult = KitPageCodeRules.betterResult(backgroundResult: backgroundResult, shownResult: shownResult)
        betterResult.pagePlacementLesson = KitPageCodeRules.placementLesson(backgroundResult: backgroundResult, shownResult: shownResult)
        return betterResult
    }

    /// One run: the tab prepared (opened in the background when asked and
    /// the extension can), the code run there, and a tab the extension
    /// opened for it closed again, however the run ended. With
    /// `raisesWindowWhenCovered` (a shown-apart run after the visibility
    /// helper fell short), a small window of its own that other windows
    /// cover more than half of is lifted above them before the code runs.
    private func runOnce(
        code: String,
        of command: KitCommand,
        in kit: Kit,
        reference commandReference: KitCommandReference,
        inputs: [String: String],
        opening pageToOpen: URL?,
        as pageOpening: KitPageOpening,
        loadsWholePageFirst: Bool,
        raisesWindowWhenCovered: Bool = false,
        stopSignal: KitRunStopSignal,
        onProgress: @escaping (String) -> Void
    ) async -> KitCommandResult {
        let deadline = currentDate().addingTimeInterval(TimeInterval(command.timeoutInSeconds))
        let browser: KitPageBrowser
        let tab: KitPageTab
        switch await preparedTab(
            opening: pageToOpen, as: pageOpening, siteHosts: kit.websiteHosts, deadline: deadline, stopSignal: stopSignal, onProgress: onProgress
        ) {
        case let .ready(readyBrowser, readyTab):
            browser = readyBrowser
            tab = readyTab
        case let .failed(reason):
            return Self.failed(reason)
        case .stopped:
            return Self.stopped
        }
        if raisesWindowWhenCovered, pageOpening == .shownApart, let shownApartWindow = tab.shownApartWindow, !isStopped(stopSignal),
           await channel.raiseShownApartWindowIfCovered(of: browser, window: shownApartWindow) {
            onProgress("its small window was behind other windows, so it was lifted above them, without bringing the browser forward")
        }
        var result = await runCode(
            code, of: command, in: kit, reference: commandReference, inputs: inputs,
            browser: browser, tab: tab, loadsWholePageFirst: loadsWholePageFirst, deadline: deadline, stopSignal: stopSignal
        )
        await closeKitTab(tab)
        result.ranInBackgroundTab = tab.isInBackground && result.outcome != .stopped
        return result
    }

    /// Whether the browser a run would use has one connection, from an
    /// extension that gives a tab it opens hidden the visibility helper.
    private func chosenBrowsersExtensionGivesTheVisibilityHelper() -> Bool {
        guard let browser = KitPageCodeRules.chosenBrowser(
            connectedBrowsers: channel.connectedBrowsers(),
            frontmostProcessIdentifier: channel.frontmostProcessIdentifier,
            defaultBrowserBundleIdentifier: channel.defaultBrowserBundleIdentifier()
        ), let connection = Self.kitTabConnection(among: channel.extensionConnections(of: browser)) else { return false }
        return KitPageCodeRules.isExtensionVersion(connection.extensionVersion, atLeast: KitPageCodeRules.minimumExtensionVersionForVisibilityHelper)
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
        // Before the kit-site check, so a tab on this Mac or its network
        // gets this reason whether the kit lists its host or not.
        if KitPageCodeRules.isOnThisMacOrItsNetwork(host: tabHost) {
            return Self.failed(KitPageCodeRules.privateNetworkRefusal(host: tabHost))
        }
        if channel.isPrivateWebsite(host: tabHost) {
            return Self.failed(KitScreenActionExecutor.privateWebsiteRefusal)
        }
        guard KitPageCodeRules.isOnKitSite(host: tabHost, siteHosts: kit.websiteHosts) else {
            return Self.failed("the tab in front is on \(tabHost), not one of the \(kit.name) kit's sites (\(KitPageCodeRules.sitesText(kit.websiteHosts))): open one of them first.")
        }
        // An older extension checks only the tab before injecting, so a page
        // that moved on in between would still get the code.
        guard KitPageCodeRules.isExtensionVersion(tab.extensionVersion, atLeast: KitPageCodeRules.minimumExtensionVersionForCheckedPageCode) else {
            return Self.failed(KitPageCodeRules.outdatedExtensionReason(browserName: browser.name, version: tab.extensionVersion))
        }
        guard tab.userScriptsAllowed else {
            return Self.failed("\(browser.name) doesn't let elfhub's extension run page code yet: \"Allow User Scripts\" is off on its details page (\(KitPageCodeRules.extensionDetailsAddress)). The chrome/allow-user-scripts command turns it on.")
        }
        if loadsWholePageFirst || KitPageCodeRules.usesLoaders(code),
           !KitPageCodeRules.isExtensionVersion(tab.extensionVersion, atLeast: KitPageCodeRules.minimumExtensionVersionForWholePages) {
            return Self.failed(KitPageCodeRules.outdatedExtensionReason(browserName: browser.name, version: tab.extensionVersion))
        }
        if command.format.isKitSpec,
           !KitPageCodeRules.isExtensionVersion(tab.extensionVersion, atLeast: KitPageCodeRules.minimumExtensionVersionForKitObject) {
            return Self.failed(KitPageCodeRules.outdatedExtensionReason(browserName: browser.name, version: tab.extensionVersion))
        }
        if isStopped(stopSignal) { return Self.stopped }

        let secondsLeft = deadline.timeIntervalSince(currentDate())
        guard secondsLeft > 0 else {
            return Self.failed("\(commandReference) took longer than \(command.timeoutInSeconds) s.")
        }
        var requestFields: [String: Any] = [
            "code": code,
            // A Kit Spec command's numbers and booleans as their JSON types; everything else as text.
            "inputs": KitSpecFormat.typedInputValues(inputs, of: command),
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
            if isStopped(stopSignal) || error is CancellationError { return Self.stopped }
            var failedResult = Self.failed(Self.failureReason(for: error, commandReference: commandReference, command: command, browserName: browser.name, extensionVersion: tab.extensionVersion))
            failedResult.isTheCodesFault = Self.isTheCodesFault(error)
            return failedResult
        }
        if isStopped(stopSignal) { return Self.stopped }

        // The extension checked the host inside the page; the address the
        // page reports at the end of the run is checked here again, so no
        // result from another site, a private one or this Mac's network is
        // used. None of these is the code's fault.
        guard let returnedAddress = answer["url"] as? String,
              let returnedHost = BrowserPageMapBuilder.pageHost(fromWebAreaAddress: returnedAddress),
              !returnedHost.isEmpty else {
            return Self.failed("elfhub's extension in \(browser.name) didn't say which page the code ran on, so its result was dropped.")
        }
        if channel.isPrivateWebsite(host: returnedHost) {
            return Self.failed(KitScreenActionExecutor.privateWebsiteRefusal)
        }
        if KitPageCodeRules.isOnThisMacOrItsNetwork(host: returnedHost)
            || !KitPageCodeRules.isOnKitSite(host: returnedHost, siteHosts: kit.websiteHosts) {
            return Self.failed("the page moved to \(returnedHost) while \(commandReference) ran, so its result was dropped.")
        }

        let resultJSON = answer["resultJSON"] as? String ?? "null"
        let resultText = KitPageCodeRules.resultText(fromResultJSON: resultJSON)
        let listOutcomes = answer["lists"] as? [[String: Any]] ?? []
        let listLoadingProblem = KitPageCodeRules.listLoadingProblem(fromListOutcomes: listOutcomes)
        let listCountVerdict = KitPageCodeRules.listCountVerdict(fromListOutcomes: listOutcomes)
        let loadedWhileHidden = answer["loadedWhileHidden"] as? Bool == true
        // Only a run that asked for the load hears how it ended; an extension too old to say leaves it nil.
        let wholePageLoad = loadsWholePageFirst ? (answer["wholePageLoad"] as? [String: Any]).map(KitWholePageLoad.init(extensionAnswer:)) : nil
        var result = KitCommandResult(
            outcome: .done,
            summary: String(resultText.prefix(KitCommandResult.maximumSummaryCharacters)),
            standardOutput: resultText,
            // Out of sight, a list that ended below the count its page shows
            // may be the page not loading more there.
            mayBeIncomplete: listLoadingProblem != nil || (loadedWhileHidden && listCountVerdict == .shortOfThePagesCount) || KitCompletenessRules.mayBeIncomplete(
                resultText: resultText,
                pageContinuedBelow: answer["continuesBelow"] as? Bool == true,
                codeLoadedMore: answer["loadedMore"] as? Bool == true
            ),
            isTheCodesFault: listLoadingProblem != nil,
            listLoadingProblem: listLoadingProblem,
            loadedWhileHidden: loadedWhileHidden,
            wholePageLoad: wholePageLoad
        )
        result.listCountVerdict = listCountVerdict
        // The extension (1.12.0 on) says when the page held its visibility helper (a tab it opened hidden).
        result.ranWithVisibilityHelper = answer["visibilityHelper"] as? Bool == true
        return result
    }

    /// A page's structure as an outline (the extension's "pageOutline",
    /// read only), for an Elf writing page code: the page at `pageToOpen`
    /// (opened first), else the tab in front; `withinSelector` narrows it
    /// to one part. Never a private website or app, and never a page it
    /// opens on this Mac or its network.
    func inspectPage(opening pageToOpen: URL?, within withinSelector: String?, loadsWholePageFirst: Bool = false, stopSignal: KitRunStopSignal) async -> KitPageInspection {
        await withTaskCancellationHandler {
            await inspectPageUntilStopped(opening: pageToOpen, within: withinSelector, loadsWholePageFirst: loadsWholePageFirst, stopSignal: stopSignal)
        } onCancel: {
            Task { @MainActor in stopSignal.stop() }
        }
    }

    private func inspectPageUntilStopped(opening pageToOpen: URL?, within withinSelector: String?, loadsWholePageFirst: Bool, stopSignal: KitRunStopSignal) async -> KitPageInspection {
        if let pageToOpen {
            // An address without a host that can be read is refused, not opened.
            guard let pageHost = pageToOpen.host?.lowercased(), !pageHost.isEmpty else {
                return .failed("\(pageToOpen.absoluteString) isn't a web address.")
            }
            if KitPageCodeRules.isOnThisMacOrItsNetwork(host: pageHost) {
                return .failed(KitPageCodeRules.privateNetworkRefusal(host: pageHost))
            }
            if channel.isPrivateWebsite(host: pageHost) {
                return .failed(KitScreenActionExecutor.privateWebsiteRefusal)
            }
        }
        let deadline = currentDate().addingTimeInterval(Self.inspectionTimeoutInSeconds)
        let browser: KitPageBrowser
        let tab: KitPageTab
        // An address given opens in the background, like a command's page;
        // loading the whole page first scrolls it, which needs it shown.
        switch await preparedTab(
            opening: pageToOpen,
            as: loadsWholePageFirst ? .shownApart : .inBackground,
            deadline: deadline,
            stopSignal: stopSignal,
            onProgress: { _ in }
        ) {
        case let .ready(readyBrowser, readyTab):
            browser = readyBrowser
            tab = readyTab
        case let .failed(reason):
            return .failed(reason)
        case .stopped:
            return .stopped
        }
        let inspection = await outline(
            of: tab, in: browser, within: withinSelector, loadsWholePageFirst: loadsWholePageFirst,
            pageWasOpenedForIt: pageToOpen != nil, stopSignal: stopSignal
        )
        await closeKitTab(tab)
        return inspection
    }

    /// `pageWasOpenedForIt`: elfhub opened the page (in a tab of the
    /// extension's own, or through macOS with several profiles), so it
    /// mustn't have ended up on this Mac or its network; the user's own tab
    /// in front may be there, and is read as read_page reads it.
    private func outline(
        of tab: KitPageTab,
        in browser: KitPageBrowser,
        within withinSelector: String?,
        loadsWholePageFirst: Bool,
        pageWasOpenedForIt: Bool,
        stopSignal: KitRunStopSignal
    ) async -> KitPageInspection {
        guard let tabHost = BrowserPageMapBuilder.pageHost(fromWebAreaAddress: tab.address) else {
            return .failed("the tab in front in \(browser.name) isn't a web page.")
        }
        if channel.isPrivateWebsite(host: tabHost) {
            return .failed(KitScreenActionExecutor.privateWebsiteRefusal)
        }
        // An older extension's outline can hold what was typed into a text area or an editor.
        guard KitPageCodeRules.isExtensionVersion(tab.extensionVersion, atLeast: KitPageCodeRules.minimumExtensionVersionForCheckedPageCode) else {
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
            if isStopped(stopSignal) || error is CancellationError { return .stopped }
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
        if pageWasOpenedForIt, KitPageCodeRules.isOnThisMacOrItsNetwork(host: returnedHost) {
            return .failed(KitPageCodeRules.privateNetworkRefusal(host: returnedHost))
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
    /// opened by the extension in a tab of its own — in the background, or
    /// shown in a small window of its own, never taking focus — which it
    /// closes after; an older extension, or several profiles connected (only
    /// the window in front tells which one to use), gets it opened through
    /// macOS in front, and `onProgress` hears why. Without a page, the focused
    /// window's tab, brought to the front.
    private func preparedTab(
        opening pageToOpen: URL?,
        as pageOpening: KitPageOpening,
        siteHosts: [String] = [],
        deadline: Date,
        stopSignal: KitRunStopSignal,
        onProgress: (String) -> Void
    ) async -> TabPreparation {
        guard let browser = KitPageCodeRules.chosenBrowser(
            connectedBrowsers: channel.connectedBrowsers(),
            frontmostProcessIdentifier: channel.frontmostProcessIdentifier,
            defaultBrowserBundleIdentifier: channel.defaultBrowserBundleIdentifier()
        ) else {
            return .failed("pages are reached through elfhub's browser extension, and it isn't connected in any browser (Settings › Tools and capabilities › Browser extension).")
        }
        if channel.isPrivacyBlockedApplication(browser.bundleIdentifier) {
            return .failed("\(browser.name) is on the private apps list: that's the user's step.")
        }
        if isStopped(stopSignal) { return .stopped }
        if let pageToOpen {
            let connections = await introducedConnections(of: browser, stopSignal: stopSignal)
            if let kitTabConnection = Self.kitTabConnection(among: connections) {
                return await openedKitTab(pageToOpen, in: browser, on: kitTabConnection, as: pageOpening, siteHosts: siteHosts, stopSignal: stopSignal)
            }
            onProgress(KitPageCodeRules.reasonForOpeningInFront(browserName: browser.name, connections: connections))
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
            if isStopped(stopSignal) { return .stopped }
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

    /// How long a connection that just opened gets to say its version
    /// (its hello) before it's taken as an older extension.
    static let extensionHelloWaitInSeconds = 2.0

    /// The extension's connections from the browser, once each has said
    /// its version: one that just connected (as after elfhub starts) says it
    /// in its hello, a moment later — taking it as older meanwhile would
    /// open the page in front.
    private func introducedConnections(of browser: KitPageBrowser, stopSignal: KitRunStopSignal) async -> [KitPageConnection] {
        let waitDeadline = currentDate().addingTimeInterval(Self.extensionHelloWaitInSeconds)
        var connections = channel.extensionConnections(of: browser)
        while connections.contains(where: { $0.extensionVersion == nil }), currentDate() < waitDeadline, !isStopped(stopSignal) {
            await channel.pause(seconds: Self.pollIntervalInSeconds)
            connections = channel.extensionConnections(of: browser)
        }
        return connections
    }

    /// The browser's one connection from an extension that opens a
    /// command's tab itself; nil for an older one, or several profiles.
    static func kitTabConnection(among connections: [KitPageConnection]) -> KitPageConnection? {
        guard connections.count == 1, let onlyConnection = connections.first,
              KitPageCodeRules.isExtensionVersion(onlyConnection.extensionVersion, atLeast: KitPageCodeRules.minimumExtensionVersionForKitTabs) else {
            return nil
        }
        return onlyConnection
    }

    /// The page opened by the extension in a tab of its own ("openTab"),
    /// and that tab on the page's host — a sign-in page elsewhere closes it.
    /// The browser isn't brought to the front: the extension opens it
    /// without taking focus — except a page the user said yes to seeing,
    /// whose window the extension puts in front and the browser with it.
    private func openedKitTab(
        _ pageToOpen: URL,
        in browser: KitPageBrowser,
        on connection: KitPageConnection,
        as pageOpening: KitPageOpening,
        siteHosts: [String],
        stopSignal: KitRunStopSignal
    ) async -> TabPreparation {
        if isStopped(stopSignal) { return .stopped }
        if pageOpening == .shownInFront,
           !KitPageCodeRules.isExtensionVersion(connection.extensionVersion, atLeast: KitPageCodeRules.minimumExtensionVersionForPagesShownInFront) {
            return .failed(KitPageCodeRules.outdatedExtensionReason(browserName: browser.name, version: connection.extensionVersion))
        }
        let answer: [String: Any]
        do {
            guard let openingAnswer = try await openTabWithoutLeavingItBehind(
                fields: [
                    "address": pageToOpen.absoluteString,
                    "shownApart": pageOpening != .inBackground,
                    "takesFocus": pageOpening == .shownInFront,
                    // The kit's own sites (none for an outline): the extension
                    // gives its visibility helper only to a page on one of them.
                    "siteHosts": siteHosts,
                ],
                on: connection.connectionIdentifier,
                stopSignal: stopSignal
            ) else {
                return .stopped
            }
            answer = openingAnswer
        } catch {
            if isStopped(stopSignal) || error is CancellationError { return .stopped }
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
            isInBackground: pageOpening == .inBackground,
            shownApartWindow: pageOpening == .inBackground ? nil : Self.windowFrame(fromExtensionBounds: answer["windowBounds"]).map {
                KitPageShownApartWindow(frame: $0, title: answer["windowTitle"] as? String)
            }
        )
        if isStopped(stopSignal) {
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
        if pageOpening == .shownInFront, channel.frontmostProcessIdentifier != browser.processIdentifier {
            _ = await channel.bringToFront(browser)
        }
        return .ready(browser, openedTab)
    }

    /// The frame of the small window the extension says it opened
    /// (`windowBounds`: left, top, width and height in screen points, as
    /// the browser has them); nil when it didn't say, or said something
    /// that isn't a window.
    static func windowFrame(fromExtensionBounds extensionBounds: Any?) -> CGRect? {
        guard let bounds = extensionBounds as? [String: Any],
              let left = (bounds["left"] as? NSNumber)?.doubleValue, let top = (bounds["top"] as? NSNumber)?.doubleValue,
              let width = (bounds["width"] as? NSNumber)?.doubleValue, let height = (bounds["height"] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        return CGRect(x: left, y: top, width: width, height: height)
    }

    /// Sends "openTab" and never cancels it: a cancelled request drops the
    /// extension's answer, and with it the id of the tab it opens anyway,
    /// which nothing would then close. The wait ends with whichever comes
    /// first — the answer, Stop, or the caller's cancellation. Nil: Stop or
    /// cancellation came first; the request is left to finish, and a task of
    /// its own closes the tab it opened, when it comes.
    private func openTabWithoutLeavingItBehind(
        fields: [String: Any],
        on connectionIdentifier: UUID,
        stopSignal: KitRunStopSignal
    ) async throws -> [String: Any]? {
        let channel = self.channel
        let tabOpeningWait = TabOpeningWait()
        let openingRequest = Task { @MainActor in
            defer { tabOpeningWait.end(by: .answer) }
            return try await channel.send("openTab", fields: fields, on: connectionIdentifier, timeoutSeconds: Self.kitTabOpeningTimeoutInSeconds)
        }
        let stopHandlerIdentifier = stopSignal.onStop { tabOpeningWait.end(by: .stop) }
        let firstWayOut = await withTaskCancellationHandler {
            await tabOpeningWait.waitForTheFirstWayOut()
        } onCancel: {
            Task { @MainActor in tabOpeningWait.end(by: .cancellation) }
        }
        stopSignal.removeStopHandler(stopHandlerIdentifier)
        if firstWayOut == .answer {
            return try await openingRequest.value
        }
        // Only the tab this request opened is closed: a request that failed,
        // or an answer without a tab id, closes nothing.
        Task { @MainActor in
            guard let lateAnswer = try? await openingRequest.value,
                  let tabIdentifier = (lateAnswer["tabId"] as? NSNumber)?.intValue else { return }
            _ = try? await channel.send(
                "closeTab",
                fields: ["tabId": tabIdentifier],
                on: connectionIdentifier,
                timeoutSeconds: Self.tabClosingTimeoutInSeconds
            )
        }
        return nil
    }

    /// The wait for an "openTab" answer, ended by the first of its three ways
    /// out; a later one changes nothing, and one that came before the wait
    /// began (Stop already pressed) ends it at once. On the main actor, so
    /// the continuation is resumed exactly once, whichever comes first.
    @MainActor
    private final class TabOpeningWait {
        enum WayOut {
            case answer
            case stop
            case cancellation
        }

        private var firstWayOut: WayOut?
        private var waitingContinuation: CheckedContinuation<WayOut, Never>?

        func end(by wayOut: WayOut) {
            guard firstWayOut == nil else { return }
            firstWayOut = wayOut
            waitingContinuation?.resume(returning: wayOut)
            waitingContinuation = nil
        }

        func waitForTheFirstWayOut() async -> WayOut {
            if let firstWayOut { return firstWayOut }
            return await withCheckedContinuation { continuation in
                waitingContinuation = continuation
            }
        }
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
        let stopHandlerIdentifier = stopSignal.onStop { requestTask.cancel() }
        defer { stopSignal.removeStopHandler(stopHandlerIdentifier) }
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

    /// Through Launch Services, like bringToFront: elfhub isn't in front
    /// itself at that moment (the browser is), so it can't just activate.
    func bringBack(processIdentifier: pid_t) async {
        guard let applicationURL = NSRunningApplication(processIdentifier: processIdentifier)?.bundleURL else { return }
        let openConfiguration = NSWorkspace.OpenConfiguration()
        openConfiguration.activates = true
        _ = try? await NSWorkspace.shared.openApplication(at: applicationURL, configuration: openConfiguration)
    }

    func pause(seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
    }

    func raiseShownApartWindowIfCovered(of browser: KitPageBrowser, window: KitPageShownApartWindow) async -> Bool {
        KitPageWindowRaiser(windowSystem: LiveKitPageWindowSystem())
            .raiseIfCovered(browserProcessIdentifier: browser.processIdentifier, window: window)
    }
}
