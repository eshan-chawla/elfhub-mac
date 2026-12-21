//
//  BrowserExtensionFilesTests.swift
//  elfhubTests
//
//  The browser extension ships twice: as plain files in browser-extension/ (what a developer loads
//  unpacked) and as text embedded in the app (what Setup writes to disk). These tests keep the two
//  identical, keep the embedded extension ID equal to the one Chrome derives from the manifest's
//  key, and keep the manifest's permissions as narrow as the extension needs.
//

import CryptoKit
import Foundation
import Testing
@testable import elfhub

struct BrowserExtensionFilesTests {

    @Test func theExtensionsOwnWordsMatchWhatItsCodeDoes() throws {
        let pageMap = try #require(BrowserExtensionFiles.files["page_map.js"])
        let serviceWorker = try #require(BrowserExtensionFiles.files["service_worker.js"])
        let readme = try String(contentsOf: Self.extensionFolderURL.appendingPathComponent("README.md"), encoding: .utf8)
        for text in [pageMap, serviceWorker, readme] {
            #expect(!text.contains("never clicks, types, submits"))
            #expect(!text.contains("It never clicks"))
        }
        #expect(serviceWorker.contains("never taking focus") == false)
        #expect(readme.contains("host permission"))
        #expect(readme.contains("`ping`"))
    }

    /// The repo's browser-extension/ folder, found from this file's own location.
    private static var extensionFolderURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("browser-extension", isDirectory: true)
    }

    private static func manifestDictionary() throws -> [String: Any] {
        let manifestData = try Data(contentsOf: extensionFolderURL.appendingPathComponent("manifest.json"))
        return try #require(try JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
    }

    @Test func everyExtensionFileMatchesItsEmbeddedCopyAndNoneIsMissingOrExtra() throws {
        let fileNamesOnDisk = try FileManager.default
            .contentsOfDirectory(atPath: Self.extensionFolderURL.path)
            .filter { $0 != "README.md" && !$0.hasPrefix(".") }
        #expect(Set(fileNamesOnDisk) == Set(BrowserExtensionFiles.files.keys))

        for (fileName, embeddedContents) in BrowserExtensionFiles.files {
            let contentsOnDisk = try String(
                contentsOf: Self.extensionFolderURL.appendingPathComponent(fileName),
                encoding: .utf8
            )
            #expect(contentsOnDisk == embeddedContents, "\(fileName) differs from its embedded copy")
        }
    }

    @Test func theExtensionIdentifierIsWhatChromeDerivesFromTheManifestKey() throws {
        let manifestKeyBase64 = try #require(try Self.manifestDictionary()["key"] as? String)
        let publicKeyDER = try #require(Data(base64Encoded: manifestKeyBase64))
        let firstSixteenBytesOfHash = Array(SHA256.hash(data: publicKeyDER).prefix(16))
        // Each hex digit 0-f becomes a-p.
        let derivedIdentifier = firstSixteenBytesOfHash.flatMap { byte in [byte >> 4, byte & 0x0f] }
            .map { String(UnicodeScalar(UInt8(ascii: "a") + $0)) }
            .joined()
        #expect(derivedIdentifier.count == 32)
        #expect(BrowserExtensionFiles.extensionIdentifier == derivedIdentifier)
    }

    @Test func theManifestAsksForNoMorePermissionsThanItNeeds() throws {
        let manifest = try Self.manifestDictionary()
        #expect(manifest["manifest_version"] as? Int == 3)
        #expect(Set(manifest["permissions"] as? [String] ?? []) == ["alarms", "nativeMessaging", "scripting", "storage", "tabGroups", "tabs", "userScripts", "webNavigation"])
        #expect(manifest["host_permissions"] as? [String] == ["<all_urls>"])
        #expect(manifest["optional_permissions"] == nil)
        #expect(manifest["optional_host_permissions"] == nil)
        #expect(manifest["content_security_policy"] == nil)
        #expect(manifest["externally_connectable"] == nil)
        #expect(manifest["content_scripts"] == nil)
    }

    @Test func theExtensionCodeNeverActsOrUsesTheNetwork() {
        let forbiddenCalls = [".click(", "dispatchEvent", ".submit(", "fetch(", "XMLHttpRequest", "WebSocket", "sendBeacon"]
        for (fileName, embeddedContents) in BrowserExtensionFiles.files where fileName.hasSuffix(".js") {
            // The one press it makes: a page's own "Show more" / "Load more" button (never a link), while loading a
            // whole page for a kit command's check, an outline the Elf asked for, or the command's own loadAll.
            // The one event it sends: "scroll", while loading a list whose tab is out of sight, where Chrome holds
            // the page's own scroll events back.
            // And, to a kit tab kept for the user, the visibility helper's own stop event (`sendVisibilityHelperStopInPage`).
            // And, for a text field the browser lane filled (elfhub's browser step), the input and change events that tell
            // the page's frameworks (`tellThePageAFieldWasFilled`).
            let contentsWithoutMoreButtonPresses = embeddedContents
                .replacingOccurrences(of: "moreButton.click()", with: "")
                .replacingOccurrences(of: "element.dispatchEvent(new InputEvent(\"input\", { bubbles: true, inputType: \"insertReplacementText\", data: text }));", with: "")
                .replacingOccurrences(of: "element.dispatchEvent(new Event(\"change\", { bubbles: true }));", with: "")
                .replacingOccurrences(of: "document.dispatchEvent(new CustomEvent(stopEventName))", with: "")
                .replacingOccurrences(of: "ancestor.dispatchEvent(new Event(\"scroll\"))", with: "")
                .replacingOccurrences(of: "document.dispatchEvent(new Event(\"scroll\", { bubbles: true }))", with: "")
            for forbiddenCall in forbiddenCalls {
                #expect(!contentsWithoutMoreButtonPresses.contains(forbiddenCall), "\(fileName) contains \(forbiddenCall)")
            }
        }
        // loadAll moves only its list (its last item into view), never the page to its end; the page loader is bounded.
        let serviceWorker = BrowserExtensionFiles.files["service_worker.js"] ?? ""
        let loadAllCode = serviceWorker.components(separatedBy: "const loadAll = async").last?.components(separatedBy: "const scrollThroughPage").first ?? ""
        #expect(loadAllCode.contains("lastItem.scrollIntoView({ block: \"end\" })"))
        #expect(!loadAllCode.contains("scrollTo("))
        #expect(!loadAllCode.contains("scrollTop ="))
        #expect(BrowserExtensionFiles.files["page_map.js"]?.contains("const WHOLE_PAGE_MAXIMUM_SCREENS = 12;") == true)
        // Reloading itself is what Settings' Reload button asks for.
        #expect(serviceWorker.contains("if (request.type === \"reload\") {\n    setTimeout(() => chrome.runtime.reload(), 200);"))
        // Those buttons are found by their words, never inside a link.
        let pageMap = BrowserExtensionFiles.files["page_map.js"] ?? ""
        #expect(pageMap.contains("const MORE_BUTTON_PATTERN = /^(show|load|view) more\\b/i;"))
        #expect(pageMap.contains("!candidate.closest(\"a[href]\")"))
    }

    @Test func kitTabsTakeFocusOnlyWhenAskedAndOnlyTabsItOpenedAreEverClosed() throws {
        let serviceWorker = try #require(BrowserExtensionFiles.files["service_worker.js"])
        // In the background of the window last used, in a collapsed group…
        #expect(serviceWorker.contains("chrome.tabs.create({ url: request.address, active: false, windowId: lastFocusedWindow.id })"))
        #expect(serviceWorker.contains("collapsed: true"))
        // …or shown in a small window of its own, which takes focus only when elfhub asks (the user said yes to seeing it).
        #expect(serviceWorker.contains("const isShownApart = request.shownApart === true;"))
        #expect(serviceWorker.contains("const takesFocus = isShownApart && request.takesFocus === true;"))
        #expect(serviceWorker.contains("type: \"popup\",\n        focused: takesFocus,"))
        #expect(serviceWorker.components(separatedBy: "focused: takesFocus").count == 2)
        // Nothing it opens is made the active tab, and no other window is focused.
        #expect(!serviceWorker.contains("chrome.tabs.update(") && !serviceWorker.contains("chrome.windows.update("))
        #expect(!serviceWorker.contains("focused: true"))
        #expect(!serviceWorker.contains("inFront"))
        // The only tabs it closes are those it opened, and not one the user has gone to (unless its window was put in
        // front on elfhub's asking, for the run).
        #expect(serviceWorker.components(separatedBy: "chrome.tabs.remove(").count == 2)
        #expect(serviceWorker.contains("async function closeOpenedTab(tabIdentifier) {\n  const openedTabsByIdentifier = await openedTabs();\n  if (!Object.prototype.hasOwnProperty.call(openedTabsByIdentifier, String(tabIdentifier))) return { closed: false };"))
        #expect(serviceWorker.contains("const userWentIntoItsWindow = windowIsNotMinimized && (tabWindow.type === \"normal\" ? openedTab.active === true : tabWindow.focused === true);"))
        #expect(serviceWorker.contains("const userWentToIt = isInWindowOfItsOwn ? !tookFocus && userWentIntoItsWindow : openedTab.active === true;"))
        #expect(serviceWorker.contains("openedTabsByIdentifier[String(openedTab.id)] = { openedAt: Date.now(), tookFocus: takesFocus, ownWindowId, opensHidden: !isShownApart, openedHost, siteHosts };"))
        #expect(serviceWorker.contains("if (alarm.name === RECONNECT_ALARM_NAME) {\n    connectToElfhub();\n    closeStaleOpenedTabs();"))
        #expect(serviceWorker.contains("if (request.type === \"openTab\") closeTabOnceOpened(answerPromise);"))
        // A list loaded out of sight is reported, so elfhub can check it shown.
        #expect(serviceWorker.contains("if (document.visibilityState === \"hidden\") loadedWhileHidden = true;"))
    }

    @Test func theExtensionsOwnOpenTabTimeoutEndsBeforeElfhubsSoTheLateTabIsClosedByTheExtension() throws {
        let serviceWorker = try #require(BrowserExtensionFiles.files["service_worker.js"])
        func millisecondsConstant(_ name: String) throws -> Double {
            let line = try #require(serviceWorker.components(separatedBy: "\n").first { $0.hasPrefix("const \(name) = ") })
            return try #require(Double(line.dropFirst("const \(name) = ".count).dropLast()))
        }
        let extensionOpenTabTimeoutSeconds = try millisecondsConstant("REQUEST_TIMEOUT_MILLISECONDS")
            / 1000 + millisecondsConstant("BACKGROUND_TAB_LOAD_MILLISECONDS") / 1000
        #expect(extensionOpenTabTimeoutSeconds < KitPageCodeRunner.kitTabOpeningTimeoutInSeconds)
        // Those two constants are what an openTab request is given.
        #expect(serviceWorker.contains("requestTimeoutMilliseconds = REQUEST_TIMEOUT_MILLISECONDS + BACKGROUND_TAB_LOAD_MILLISECONDS;"))
    }

    @Test func outOfSightAListThatStoppedGrowingEndsInsteadOfWaitingOutTheTime() throws {
        let serviceWorker = try #require(BrowserExtensionFiles.files["service_worker.js"])
        #expect(serviceWorker.contains("const HIDDEN_LIST_QUIET_MILLISECONDS = 5000;"))
        #expect(serviceWorker.contains("if (document.visibilityState === \"hidden\" && nudgesWithoutGrowth >= 3\n        && Date.now() - quietSince >= Math.max(quietMilliseconds, ${HIDDEN_LIST_QUIET_MILLISECONDS})) {\n        return finish(false, \"it stopped growing while the page was out of sight\");"))
    }

    @Test func outOfSightTheListLoaderSendsOnlyScrollEvents() throws {
        let serviceWorker = try #require(BrowserExtensionFiles.files["service_worker.js"])
        #expect(serviceWorker.contains("const tellPageItScrolled = (element) => {\n    if (document.visibilityState !== \"hidden\") return;"))
        #expect(serviceWorker.contains("ancestor.dispatchEvent(new Event(\"scroll\"))"))
        #expect(serviceWorker.contains("document.dispatchEvent(new Event(\"scroll\", { bubbles: true }))"))
        // No other event is made up.
        #expect(serviceWorker.components(separatedBy: "new Event(").count == 3)
        #expect(!serviceWorker.contains("new MouseEvent(") && !serviceWorker.contains("new KeyboardEvent(") && !serviceWorker.contains("new WheelEvent("))
    }

    @Test func pageCodeRunsOnlyThroughOneExecuteCallInItsOwnWorldAndNeverAsARegisteredScript() throws {
        let serviceWorker = try #require(BrowserExtensionFiles.files["service_worker.js"])
        // Two execute calls: the page code's, in its own world, and the fixed visibility helper's (below).
        #expect(serviceWorker.components(separatedBy: "chrome.userScripts.execute(").count == 3)
        #expect(serviceWorker.contains("worldId: PAGE_CODE_WORLD_ID"))
        #expect(!serviceWorker.contains("chrome.userScripts.register"))
        // The page's own world is only ever given the extension's fixed visibility helper, never code from elfhub.
        #expect(serviceWorker.components(separatedBy: "world: \"MAIN\"").count == 2)
        #expect(serviceWorker.contains("world: \"MAIN\",\n      injectImmediately: true,\n      js: [{ file: KIT_TAB_VISIBILITY_HELPER_FILE }],"))
        // Run (and outlined) only while the browser window is the one in front, like reading a page — except in a tab
        // the extension itself opened for a kit command, which it names by id and checks against the tabs it opened.
        #expect(serviceWorker.contains("const isInOwnBackgroundTab = (request.type === \"runPageCode\" || request.type === \"pageOutline\") && request.tabId !== undefined;\n  if (needsWindowInFront && !isInOwnBackgroundTab && !(await isBrowserWindowFocused()))"))
        #expect(serviceWorker.contains("if (!Number.isInteger(tabIdentifier) || !(await isOpenedTab(tabIdentifier))) {\n    throw new Error(\"that tab wasn't opened by elfhub\");"))
        // The outline is read through page_map.js, which never reads a field's value into it.
        #expect(BrowserExtensionFiles.files["page_map.js"]?.contains("globalThis.elfhubReadPageOutline = readPageOutline;") == true)
        // A result holding a password field's text never leaves the page.
        #expect(serviceWorker.contains("its result held what's in a password field"))
        #expect(serviceWorker.contains("const answer = pageCodeAnswer(injectionResult.result, passwordValuesBefore.concat(passwordValuesAfter), wholePageLoad);"))
        // The page's host is checked inside the page, by the code that runs there and before loading the whole page,
        // whose answer is kept so the code's answer says how the load ended.
        #expect(serviceWorker.contains("js: [{ code: wrappedPageCode(request.code, inputs, pageCodeMilliseconds(request), request.expectedHost) }]"))
        #expect(serviceWorker.contains("wholePageLoad = await runInTab(chosenTab, loadWholePageInPage, [WHOLE_PAGE_LOAD_MILLISECONDS, request.expectedHost], requestExpiry);"))
        #expect(BrowserExtensionFiles.files["page_map.js"]?.contains("if (expectedHost && comparableHost(location.hostname) !== comparableHost(expectedHost)) return { wrongHost: true };") == true)
    }

    @Test func aPageCommandWhoseRequestTimedOutIsNeverRun() throws {
        let serviceWorker = try #require(BrowserExtensionFiles.files["service_worker.js"])
        // The timeout marks the request, and runPageCode checks the mark after each wait before it acts on the page: the
        // whole-page load, setting up the code's world and, last, running the code.
        #expect(serviceWorker.contains("requestExpiry.expired = true;"))
        #expect(serviceWorker.contains("const passwordValuesBefore = await passwordFieldValues(target);\n  throwIfTheRequestExpired(requestExpiry);"))
        #expect(serviceWorker.contains("throwIfTheRequestExpired(requestExpiry);\n  const injectionResults = await chrome.userScripts.execute({"))
        #expect(serviceWorker.contains("[WHOLE_PAGE_LOAD_MILLISECONDS, request.expectedHost], requestExpiry);\n    throwIfTheRequestExpired(requestExpiry);"))
        // runInTab checks it once page_map.js is in, before the function that loads or reads the page runs; an outline
        // checks it after finding its tab too.
        #expect(serviceWorker.contains("await chrome.scripting.executeScript({ target, files: [\"page_map.js\"] });\n  if (requestExpiry !== undefined) throwIfTheRequestExpired(requestExpiry);\n  const injectionResults = await chrome.scripting.executeScript({"))
        #expect(serviceWorker.contains("if (request.type === \"pageOutline\") {\n    const chosenTab = await requestedTab(request);\n    throwIfTheRequestExpired(requestExpiry);"))
        #expect(serviceWorker.contains("await runInTab(chosenTab, readPageOutlineInPage, [withinSelector, request.loadAll === true], requestExpiry);"))
    }

    @Test func passwordFieldsAreReadInEveryFrameByThePageMapsRuleAndAPageWhoseFieldsCantBeReadAnswersNothing() throws {
        let serviceWorker = try #require(BrowserExtensionFiles.files["service_worker.js"])
        // page_map.js, whose isPasswordLike is the one rule for a password field, goes into every frame before the read.
        #expect(serviceWorker.contains("target: { tabId: target.tabId, allFrames: true }"))
        // The main frame alone goes first, waiting for its document, so a half-parsed page isn't what is read.
        #expect(serviceWorker.contains("await chrome.scripting.executeScript({ target: { tabId: target.tabId }, files: [\"page_map.js\"] });"))
        let mainFrameInjectionPosition = try #require(serviceWorker.range(of: "await chrome.scripting.executeScript({ target: { tabId: target.tabId }, files: [\"page_map.js\"] });"))
        let everyFrameInjectionPosition = try #require(serviceWorker.range(of: "target: { tabId: target.tabId, allFrames: true }"))
        #expect(mainFrameInjectionPosition.lowerBound < everyFrameInjectionPosition.lowerBound)
        // Both go in at once, without waiting for every frame to finish loading (a slow subframe would hold the read
        // after the run past its margin).
        #expect(serviceWorker.contains("await chrome.scripting.executeScript({\n      target: { tabId: target.tabId, allFrames: true },\n      files: [\"page_map.js\"],\n      injectImmediately: true,\n    });"))
        #expect(serviceWorker.contains("const injectionResults = await chrome.scripting.executeScript({\n      target: { tabId: target.tabId, allFrames: true },\n      func: readPasswordFieldValuesInPage,\n      args: [PASSWORD_VALUE_MINIMUM_LENGTH],\n      injectImmediately: true,\n    });"))
        #expect(BrowserExtensionFiles.files["page_map.js"]?.contains("globalThis.elfhubIsPasswordLike = isPasswordLike;") == true)
        // The fields it looks at (the JavaScript tests' fake page answers every selector alike).
        #expect(serviceWorker.contains("rootNode.querySelectorAll(\"input, textarea, [contenteditable]\")"))
        // The page code itself, and every other read, still runs in the main frame only.
        #expect(serviceWorker.components(separatedBy: "allFrames: false").count == 3)
        // Fails closed: unread before the run, nothing is run; unread after it, nothing it answered leaves.
        #expect(serviceWorker.contains("couldn't read the page's password fields, so the code wasn't run"))
        #expect(serviceWorker.contains("couldn't check its result against the page's password fields, so it was dropped"))
        #expect(serviceWorker.contains("if (passwordValuesBefore === null) {\n    throw new Error(\"couldn't read the page's password fields, so the code wasn't run\");\n  }\n  await chrome.userScripts.configureWorld({"))
        #expect(serviceWorker.contains("const passwordValuesAfter = await passwordFieldValues(target);\n  if (passwordValuesAfter === null) {\n    throw new Error(\"couldn't check its result against the page's password fields, so it was dropped\");\n  }"))
    }

    @Test func theBrowserLaneWorksOnlyInTheFocusedWindowsActiveTabOnTheSiteElfhubChecked() throws {
        let serviceWorker = try #require(BrowserExtensionFiles.files["service_worker.js"])
        let pageMap = try #require(BrowserExtensionFiles.files["page_map.js"])
        // Only while the browser window is the one in front, and never in a tab named by id.
        #expect(serviceWorker.contains("|| request.type === \"numberedOutline\" || request.type === \"locate\" || request.type === \"fill\"\n    || request.type === \"usersTurnState\";"))
        #expect(serviceWorker.contains("const activeTab = await activeTabOfLastFocusedWindow();\n  throwIfTheRequestExpired(requestExpiry);"))
        #expect(serviceWorker.contains("const outline = browserLaneAnswer(request.type, await runInTab(activeTab, readNumberedOutlineInPage, [request.expectedHost], requestExpiry));"))
        #expect(!serviceWorker.contains("runInTab(await requestedTab(request), readNumberedOutlineInPage"))
        // Every one names the site elfhub checked, which the page checks before it reads, scrolls or fills.
        #expect(serviceWorker.contains("if (typeof request.expectedHost !== \"string\" || request.expectedHost === \"\") {\n    throw new Error(\"no site given\");"))
        #expect(pageMap.contains("if (!isOnTheExpectedHost(expectedHost)) return { wrongHost: true };"))
        #expect(pageMap.components(separatedBy: "if (!isOnTheExpectedHost(expectedHost)) return { wrongHost: true };").count == 5)
        // A fill goes through the browser's own value setter and refuses before it touches the field.
        #expect(pageMap.contains("const refusal = fillRefusal(element);\n    if (refusal) return { refused: refusal };"))
        #expect(pageMap.contains("Object.getOwnPropertyDescriptor(fieldPrototype, \"value\").set"))
        // Numbers are held by WeakRef only, replaced by each outline.
        #expect(pageMap.contains("numberedElements.set(number, new WeakRef(element));"))
        #expect(pageMap.contains("globalThis.elfhubNumberedElements = numberedElements;"))
    }

    // MARK: The visibility helper of a kit's hidden tab

    @Test func theManifestAsksForWebNavigationAndIsVersionOneFourteenZero() throws {
        let manifest = try Self.manifestDictionary()
        #expect(manifest["version"] as? String == "1.14.0")
        #expect((manifest["permissions"] as? [String] ?? []).contains("webNavigation"))
        // Still no content script: the helper goes in only where the service worker puts it.
        #expect(manifest["content_scripts"] == nil)
        #expect(manifest["web_accessible_resources"] == nil)
    }

    @Test func theHelperRunsInTheMainWorldAtCommit() throws {
        let serviceWorker = try #require(BrowserExtensionFiles.files["service_worker.js"])
        // At the commit of an http or https page load, registered at the top level so a woken worker hears it.
        #expect(serviceWorker.contains("\nchrome.webNavigation.onCommitted.addListener((details) => {\n  addVisibilityHelperAtCommit(details);\n}, { url: [{ schemes: [\"http\", \"https\"] }] });"))
        #expect(serviceWorker.contains("const KIT_TAB_VISIBILITY_HELPER_FILE = \"kit-tab-visibility-helper.js\";"))
        // Into the one document that committed, never whatever the tab holds by the time Chrome gets to it.
        #expect(serviceWorker.contains("injectionResults = await chrome.userScripts.execute({\n      target: { tabId: tabIdentifier, documentIds: [documentIdentifier] },\n      world: \"MAIN\",\n      injectImmediately: true,\n      js: [{ file: KIT_TAB_VISIBILITY_HELPER_FILE }],\n    });"))
        // A worker woken for a page load doesn't connect to elfhub at its start until it knows it wasn't only that.
        #expect(serviceWorker.contains("\nsetTimeout(connectToElfhubAtStart, START_CONNECT_DELAY_MILLISECONDS);\n"))
        #expect(!serviceWorker.contains("\nconnectToElfhub();\n"))
        // The helper and the service worker name the same stop event.
        let stopEventLine = "const KIT_TAB_VISIBILITY_HELPER_STOP_EVENT = \"elfhub-kit-tab-visibility-helper-stop\";"
        #expect(serviceWorker.contains(stopEventLine))
        // The helper is fixed code: no kit code, no request, no event and nothing it presses, and no mark of its own on
        // the page's globals or in the symbol registry.
        let helper = try #require(BrowserExtensionFiles.files["kit-tab-visibility-helper.js"])
        #expect(helper.contains("  " + stopEventLine.replacingOccurrences(of: "KIT_TAB_VISIBILITY_HELPER_STOP_EVENT", with: "STOP_EVENT_NAME")))
        for forbiddenText in ["fetch(", "XMLHttpRequest", "WebSocket", "sendBeacon", "eval(", "Function(", "import(", "dispatchEvent", ".click(",
                              "chrome.", "postMessage", "document.cookie", "localStorage", "sessionStorage", "Symbol.for", "globalThis["] {
            #expect(!helper.contains(forbiddenText), "the helper contains \(forbiddenText)")
        }
        #expect(helper.contains("Object.defineProperty(documentPrototype, \"visibilityState\", { configurable: true, enumerable: true, get() { return \"visible\"; } });"))
        #expect(helper.contains("Object.defineProperty(documentPrototype, \"hidden\", { configurable: true, enumerable: true, get() { return false; } });"))
        #expect(helper.contains("const REPORT_INTERVAL_MILLISECONDS = 500;"))
    }

    @Test func theHelperIsInjectedOnlyIntoTabsOpenedHiddenForAKit() throws {
        let serviceWorker = try #require(BrowserExtensionFiles.files["service_worker.js"])
        // Only a tab this extension opened, whose record says it was opened hidden and never put in front; only the
        // top frame; only while the page is on the site the tab was opened for.
        // First, before anything is read or awaited: a subframe, or a tab this worker didn't open hidden for a kit.
        #expect(serviceWorker.contains("if (!details || details.frameId !== 0 || (!KIT_TABS_OPENED_HIDDEN.has(details.tabId) && KIT_TAB_RECORDS_BEING_SAVED.size === 0)) {\n    WORKER_WAKE.pageCommitOutsideKitTabs = true;\n    return false;\n  }"))
        #expect(serviceWorker.contains("if (!storedValue || typeof storedValue !== \"object\" || storedValue.opensHidden !== true || storedValue.tookFocus === true) return false;"))
        #expect(serviceWorker.contains("if (!isReadableWebAddress(details.url) || !isOnOneOfTheKitsSites(details.url, storedValue.siteHosts, storedValue.openedHost)) return false;"))
        // A tab is written down as hidden only when it isn't shown apart (which is also the only way it takes focus).
        #expect(serviceWorker.contains("ownWindowId, opensHidden: !isShownApart, openedHost, siteHosts };"))
        // The run says when its page held the helper, only for a tab the extension opened, from the document its code ran in.
        #expect(serviceWorker.contains("if (request.tabId !== undefined && pageHeldTheVisibilityHelper(injectionResult)) answer.visibilityHelper = true;"))
        // One execute call in the main world, and it names the helper's file: no code string goes there.
        let mainWorldCalls = serviceWorker.components(separatedBy: "world: \"MAIN\"").dropFirst()
        #expect(mainWorldCalls.count == 1)
        #expect(mainWorldCalls.allSatisfy { $0.hasPrefix(",\n      injectImmediately: true,\n      js: [{ file: KIT_TAB_VISIBILITY_HELPER_FILE }],") })
    }

    @Test func aSmallWindowOfItsOwnSaysWhereItWentSoElfhubCanLiftItWhenCovered() throws {
        let serviceWorker = try #require(BrowserExtensionFiles.files["service_worker.js"])
        // Read once the page loaded (the system may have moved it), and only for a tab shown apart.
        #expect(serviceWorker.contains("const shownApartWindow = isShownApart && ownWindowId !== null ? await chrome.windows.get(ownWindowId).catch(() => null) : null;"))
        #expect(serviceWorker.contains("windowBounds: { left: shownApartWindow.left, top: shownApartWindow.top, width: shownApartWindow.width, height: shownApartWindow.height }"))
        // With its page's title, which macOS gives the window too, so elfhub lifts that window and no other of the browser's.
        #expect(serviceWorker.contains("windowTitle: typeof loadingTab.title === \"string\" ? loadingTab.title : \"\","))
        // Nothing in the extension moves or raises a window itself.
        #expect(!serviceWorker.contains("chrome.windows.update("))
    }
}
