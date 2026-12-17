//
//  KitInspectPageTool.swift
//  elfhub
//
//  inspect_page: how a web page in the user's browser is built, as an
//  outline of CSS selectors with roles, labels, link paths and each
//  element's own text (the extension's "pageOutline", read only unless
//  `loadAll` is set), so an Elf can write a page command that reads data
//  off that page or acts on it — the first time a question like "what
//  invitations are pending on LinkedIn?" comes up; the command answers it
//  from then on.
//
//  It opens the address it's given (a page the Elf was led to, or one of
//  its kits' sites; in the browser in front, else the default one) in a
//  background tab that's closed after — with load_all,
//  which scrolls the page, in a small window of its own that doesn't take
//  focus, closed after too — or reads the tab in front, through
//  KitPageCodeRunner's browser steps: never a private website or app. It
//  opens pages in the user's browser, so it needs action mode, like
//  running a page command. Shown under the reply as a kit activity.
//

import Foundation

@MainActor
struct InspectPageTool: ElfTool {
    static let toolName = "inspect_page"

    static let toolDefinition = LanguageModelToolDefinition(
        name: toolName,
        description: "See how a web page in the user's browser is built, to write a page command (save_command kind page) that reads data off it or acts on it: an outline of its elements as CSS selectors (tag#id.class) with roles, labels, link paths and their own text; a run of items alike shows three of them and how many more. Pass address to open that page first (a page you were led to, or one of your kits' sites), in a background tab that's closed after (where they're signed in); leave it out for the tab in front. Pass within (a CSS selector) to outline only that part, for a big page, and load_all true to scroll the page to its end and press its Show more buttons first (for a list, so you see everything and how more loads). It starts with facts: how tall the page is, what scrolls, what loads more, and the counts the page shows. It only reads, apart from load_all's scrolling and Show more presses; it needs action mode, since it opens pages in the user's browser.",
        inputSchema: [
            "type": "object",
            "properties": [
                "address": ["type": "string", "description": "the page to open first, like https://www.linkedin.com/mynetwork/invitation-manager/"],
                "within": ["type": "string", "description": "optional CSS selector of the part to outline"],
                "load_all": ["type": "boolean", "description": "load the whole page first (scrolling it and pressing Show more)"],
            ],
        ]
    )

    /// Reaches pages through the extension (nil: it can't here).
    let pageCodeRunner: KitPageCodeRunner?
    let isActionModeEnabled: () -> Bool
    /// The sites of the kits that may run (checked, official or elfhub's
    /// own), which inspect_page opens besides the pages the Elf was led to.
    let kitWebsiteHosts: () -> [String]
    /// Where the inspection's record goes, for the reply's card.
    var reportKitActivity: ((SavedKitActivity) -> Void)? = nil
    /// Whether the outline's personal numbers are hidden before the Elf reads
    /// it: the screenshot setting, so one switch covers what the model sees.
    var hidesPersonalNumbers: () -> Bool = { ScreenshotSensitiveContentMasker.isEnabled }

    let group = ElfToolGroup.kits
    let resultFeedsBackToModel = true
    var definition: LanguageModelToolDefinition { Self.toolDefinition }

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }

    static let addressNotAllowedRefusal = "inspect_page only opens pages from your search results, links on pages you opened, addresses the user gave you, or your kits' own sites. For any other page, ask the user to open it, then call inspect_page without an address."
    static let privateNetworkRefusal = "inspect_page never opens pages on this Mac or its own network."

    /// What the Elf reads of an outline: elfhub's own header and cut note outside the fence; the page's own text,
    /// title and address inside it, since a page chooses its title and (by redirect) its address.
    static func outlineResultText(address: String, title: String, withinSelector: String, outlineText: String, wasCut: Bool) -> String {
        var resultText = "the page as an outline"
        if !withinSelector.isEmpty { resultText += " within \(withinSelector)" }
        let singleLineTitle = UntrustedContentFence.singleLineTitle(title)
        let titleLine = singleLineTitle.isEmpty ? "" : "title: \(singleLineTitle)\n"
        let fencedText = "address: \(address)\n\(titleLine)\n" + outlineText
        resultText += ":\n" + UntrustedContentFence.fenced(fencedText, describedAs: "page outline, with the page's own address and title")
        if wasCut {
            resultText += "\n… (cut short: pass within, a selector from above, to see one part whole)"
        }
        return resultText
    }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let parsedObject = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any] ?? [:]
        let addressText = (parsedObject["address"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let withinSelector = (parsedObject["within"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let loadsWholePageFirst = parsedObject["load_all"] as? Bool == true
        guard isActionModeEnabled() else {
            return .failure("inspect_page opens pages in the user's browser, and action mode is off: tell the user, who can turn it on.")
        }
        guard let pageCodeRunner else {
            return .failure("pages can't be inspected here.")
        }
        var pageToOpen: URL?
        if !addressText.isEmpty {
            guard let pageURL = KitPageCodeRules.resolvedPageAddress(addressText, inputs: [:]) else {
                return .failure("address must be an http or https address.")
            }
            // As with fetch_page: never this Mac or its network (nor any raw
            // IP address, which the browser reads its own way), even when the
            // user or a kit names it, and only a page the Elf was led to or
            // one on its kits' sites — so a page it read can't send it to
            // an address of the page's choosing. Both before the card.
            guard let pageHost = pageURL.host, !KitPageCodeRules.isOnThisMacOrItsNetwork(host: pageHost) else {
                return .failure(Self.privateNetworkRefusal)
            }
            guard context.fetchPageURLPolicy.allows(pageURL)
                    || KitPageCodeRules.isOnKitSite(host: pageHost.lowercased(), siteHosts: kitWebsiteHosts()) else {
                return .failure(Self.addressNotAllowedRefusal)
            }
            pageToOpen = pageURL
        }

        let activityReport = KitActivityReport(
            SavedKitActivity(purpose: .inspect, title: pageToOpen?.host ?? "the page in front"),
            send: reportKitActivity
        )
        let stopSignal = KitRunStopSignal()
        let inspection = await pageCodeRunner.inspectPage(
            opening: pageToOpen,
            within: withinSelector.isEmpty ? nil : withinSelector,
            loadsWholePageFirst: loadsWholePageFirst,
            stopSignal: stopSignal
        )
        try Task.checkCancellation()
        // The browser came forward (and may show another page) either way.
        context.turnEffectLedger.didActOnScreen = true

        switch inspection {
        case let .outline(host, address, title, outlineText, wasCut):
            let lineCount = outlineText.isEmpty ? 0 : outlineText.components(separatedBy: "\n").count
            activityReport.finish(.done, result: "\(lineCount) lines of \(host)\(wasCut ? " (cut short)" : "")")
            // Masked before the fence goes round it, so "[hidden]" never lands in the fence's own lines.
            let hidesNumbers = hidesPersonalNumbers()
            // A cut can split a number in two halves that no longer match a pattern, so the partial last line goes first.
            let outlineTextWithoutPartialLine = wasCut && hidesNumbers
                ? outlineText.components(separatedBy: "\n").dropLast().joined(separator: "\n")
                : outlineText
            let resultText = Self.outlineResultText(
                address: address,
                title: hidesNumbers ? SensitiveIdentifierDetector.textHidingPersonalNumbers(title) : title,
                withinSelector: withinSelector,
                outlineText: hidesNumbers ? SensitiveIdentifierDetector.textHidingPersonalNumbers(outlineTextWithoutPartialLine) : outlineText,
                wasCut: wasCut
            )
            // What the elf reads on the page may steer what it does next.
            context.influencedBy.insert(.web)
            return ElfToolOutcome(resultText: resultText, invalidatesEarlierGuidance: true)
        case let .failed(reason):
            activityReport.finish(.failed, result: reason)
            return ElfToolOutcome(resultText: reason, isFailure: true, invalidatesEarlierGuidance: true)
        case .stopped:
            activityReport.finish(.stopped, result: "")
            return .failure("inspecting the page was stopped.")
        }
    }
}
