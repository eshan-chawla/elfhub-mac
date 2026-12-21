// elfhub browser extension: service worker.
// Talks only to elfhub's native messaging host. On its own it reads the page in front and scrolls an element
// into view; it never types keys, submits or makes network requests. For elfhub's browser steps it numbers the page's
// controls, scrolls one into the middle of the view, and fills a text field elfhub names by number (never a password,
// one-time-code or card field), only in the focused window's active tab, on the site elfhub checked.
// For a kit's page command it also opens a tab of its own and closes it, loads a list or a page (scrolling, and pressing
// the page's own "Show more", "Load more" and "View more" buttons), and runs the command's code: code elfhub checked and
// sends with "runPageCode", run once, on the site elfhub names, through chrome.userScripts in a world of its own.
// Neither its result nor its error carries what a password field holds. In a tab it opened hidden for a kit command it also
// runs its fixed visibility helper (kit-tab-visibility-helper.js) in the page's own world, so the page's lists load as if
// it were on screen.

const NATIVE_HOST_NAME = "com.elfhub.browser_bridge";
const REQUEST_TIMEOUT_MILLISECONDS = 5000;
// Quick retries first (setTimeout, only while this worker stays awake). After these the alarm below
// takes over, because a suspended worker loses its timers but not its alarms.
const RECONNECT_DELAYS_MILLISECONDS = [1000, 2000, 5000];
const RECONNECT_ALARM_NAME = "elfhub-reconnect";
const RECONNECT_ALARM_PERIOD_MINUTES = 0.5;
// A connection only counts as working once elfhub has answered or the port has stayed open this long;
// a host that exits within milliseconds must not reset the backoff.
const CONNECTION_PROVEN_AFTER_MILLISECONDS = 10000;
// Focus and tab changes come in bursts; while elfhub isn't there each would start the host again, so they
// reconnect at most once per this interval (the retries and the alarm are not limited by it).
const BROWSER_EVENT_RECONNECT_INTERVAL_MILLISECONDS = 10000;
// How long a worker that just started waits before connecting to elfhub, so it hears first what woke it: a page load in a
// tab that isn't one of its kit tabs (nearly every page load in the browser) is no reason to start elfhub's bridge program.
const START_CONNECT_DELAY_MILLISECONDS = 100;
// What woke this worker, as far as connecting at its start goes (set by the page-load listener).
const WORKER_WAKE = { pageCommitOutsideKitTabs: false };

// A kit's page command (runPageCode). Its own world keeps it apart from the page's scripts and from
// page_map.js; its policy allows no eval and (where Chrome applies it) no requests.
const PAGE_CODE_WORLD_ID = "elfhub-kit-commands";
const PAGE_CODE_WORLD_POLICY = "script-src 'self'; object-src 'none'; connect-src 'none'";
const PAGE_CODE_MAXIMUM_CHARACTERS = 200000;
const PAGE_CODE_MAXIMUM_RESULT_CHARACTERS = 64000;
const PAGE_CODE_MAXIMUM_MILLISECONDS = 300000;
// Room for the injection itself, on top of the command's own time.
const PAGE_CODE_INJECTION_MARGIN_MILLISECONDS = 2000;
// The most loading the whole page first may take (elfhub's completeness check, an outline of everything).
const WHOLE_PAGE_LOAD_MILLISECONDS = 15000;
// Shorter text in a password field is never looked for in a result (it would match ordinary words).
const PASSWORD_VALUE_MINIMUM_LENGTH = 4;
// The most of a page code's error that is reported; it is checked for a password field's text whole, before the cut.
const PAGE_CODE_ERROR_CHARACTERS = 300;
// The browser lane (elfhub's browser steps): a number that no longer names an element in the page's latest numbered outline,
// and the most text one fill sets.
const BROWSER_LANE_ELEMENT_GONE_ERROR = "element gone, ask for the outline again";
// A number whose element the page reused for something else (its role or name isn't the outline's any more).
const BROWSER_LANE_ELEMENT_CHANGED_ERROR = "element changed, ask for the outline again";
const BROWSER_LANE_FILL_MAXIMUM_CHARACTERS = 20000;
// The sentences the wrapper's loadAll ends a list with. The page code can reach the list outcomes and write anything there,
// so a list's reason leaves only when it is one of these, else as "it stopped".
const LIST_LOAD_REASONS = [
  "reached the total",
  "stopped at maxItems",
  "nothing matched its item selector",
  "nothing more came after its last item",
  "it stopped growing while the page was out of sight",
  "out of time while the list still grew",
];
// A kit command's page opens in a tab the user doesn't have to look at: in the background, in a collapsed "elfhub" tab
// group, closed when the command is done. Only tabs opened this way are run in while their window isn't in front, and
// only they are ever closed by this extension.
const BACKGROUND_TAB_GROUP_TITLE = "elfhub";
const OPENED_TABS_STORAGE_KEY = "elfhubOpenedTabs";
const BACKGROUND_TAB_LOAD_MILLISECONDS = 15000;
// A page that loads its list only while it's on screen (Chrome barely draws a tab out of sight) is shown instead in a
// small window of its own, in a corner of the window last used: it doesn't take focus or touch the user's tabs, and it
// closes with its tab. Only when the user said yes to seeing the page (elfhub's "takesFocus") does that window come in
// front for the run; it still closes after.
const SHOWN_APART_WINDOW_WIDTH = 480;
const SHOWN_APART_WINDOW_HEIGHT = 640;
const SHOWN_APART_WINDOW_MARGIN = 24;
// A tab elfhub didn't close (it quit while a command ran) is closed once it is this old.
const OPENED_TAB_MAXIMUM_AGE_MILLISECONDS = 600000;
// Out of sight, a list that stopped growing for this long won't grow (the page loads more only while it's drawn), so
// loadAll stops there instead of waiting out the command's time.
const HIDDEN_LIST_QUIET_MILLISECONDS = 5000;
// The visibility helper: fixed code shipped with the extension (no kit code, no requests), run in the page's own world once
// in each document committed in a tab this extension opened hidden for a kit command, so the page reads as visible and its
// lists load as if it were on screen. Never in a tab of the user's, or one shown in a small window of its own.
const KIT_TAB_VISIBILITY_HELPER_FILE = "kit-tab-visibility-helper.js";
// The page event that tells the helper to give the page its own visibility back: sent, from the extension's own world, to
// a kit tab kept for the user once its command ended.
const KIT_TAB_VISIBILITY_HELPER_STOP_EVENT = "elfhub-kit-tab-visibility-helper-stop";
// The tabs this worker opened hidden for a kit command: the first thing a page load is checked against, so a load in any
// other tab ends before any other work. While elfhub runs a command its connection keeps this worker awake.
const KIT_TABS_OPENED_HIDDEN = new Set();
// The latest document committed in the top frame of each of those tabs.
const LATEST_COMMITTED_DOCUMENT_BY_TAB = new Map();
// The documents the helper ran in, each with its tab, so a run says it had the helper only for the document its code ran in.
const DOCUMENTS_GIVEN_THE_VISIBILITY_HELPER = new Map();
// Saves of a new kit tab's record still under way: its page may commit before openKitTab has written it down.
const KIT_TAB_RECORDS_BEING_SAVED = new Set();

let nativePort = null;
let reconnectAttemptCount = 0;
let reconnectTimerIdentifier = null;
let lastConnectAttemptTime = 0;

function connectToElfhub() {
  if (nativePort) {
    return;
  }
  lastConnectAttemptTime = Date.now();
  let newPort;
  try {
    newPort = chrome.runtime.connectNative(NATIVE_HOST_NAME);
  } catch (error) {
    scheduleReconnect();
    return;
  }
  nativePort = newPort;
  const provenTimerIdentifier = setTimeout(() => {
    if (nativePort === newPort) {
      reconnectAttemptCount = 0;
    }
  }, CONNECTION_PROVEN_AFTER_MILLISECONDS);
  newPort.onMessage.addListener((request) => {
    if (nativePort === newPort) {
      reconnectAttemptCount = 0;
    }
    handleRequest(newPort, request);
  });
  newPort.onDisconnect.addListener(() => {
    // Reading lastError marks it as handled (elfhub not installed or not running is normal).
    void chrome.runtime.lastError;
    clearTimeout(provenTimerIdentifier);
    if (nativePort === newPort) {
      nativePort = null;
    }
    scheduleReconnect();
  });
  sendHello(newPort);
}

// Connects once a worker has started, unless what woke it was a page load in a tab that isn't one of its kit tabs: that
// never needs elfhub, and connecting starts elfhub's bridge program. Every other event that wakes it connects through its
// own listener (startup, install, the alarm, focus and tab changes), and the alarm keeps trying.
function connectToElfhubAtStart() {
  if (WORKER_WAKE.pageCommitOutsideKitTabs) return;
  connectToElfhub();
}

function connectToElfhubAfterBrowserEvent() {
  if (nativePort || Date.now() - lastConnectAttemptTime < BROWSER_EVENT_RECONNECT_INTERVAL_MILLISECONDS) {
    return;
  }
  connectToElfhub();
}

function scheduleReconnect() {
  // Quick setTimeout tiers while the worker is awake. Once they are used up the repeating alarm
  // (and browser focus or tab events) reconnects, even after the worker was suspended and woken.
  if (reconnectTimerIdentifier !== null || reconnectAttemptCount >= RECONNECT_DELAYS_MILLISECONDS.length) {
    return;
  }
  const delayMilliseconds = RECONNECT_DELAYS_MILLISECONDS[reconnectAttemptCount];
  reconnectAttemptCount += 1;
  reconnectTimerIdentifier = setTimeout(() => {
    reconnectTimerIdentifier = null;
    connectToElfhub();
  }, delayMilliseconds);
}

async function isBrowserWindowFocused() {
  try {
    const lastFocusedWindow = await chrome.windows.getLastFocused();
    return lastFocusedWindow.focused === true;
  } catch (error) {
    return false;
  }
}

// Whether the browser lets this extension run user scripts: "Allow User Scripts" on its details page
// (Chrome 138 and later), or Developer mode before that. chrome.userScripts is missing, or throws, when not.
function areUserScriptsAllowed() {
  try {
    chrome.userScripts.getScripts().catch(() => {});
    return typeof chrome.userScripts.execute === "function";
  } catch (error) {
    return false;
  }
}

async function sendHello(port) {
  const browserWindowFocused = await isBrowserWindowFocused();
  try {
    port.postMessage({
      type: "hello",
      extensionVersion: chrome.runtime.getManifest().version,
      browserWindowFocused,
      userScriptsAllowed: areUserScriptsAllowed(),
    });
  } catch (error) {
    // The port closed meanwhile; onDisconnect schedules the reconnect.
  }
}

async function activeTabOfLastFocusedWindow() {
  const matchingTabs = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  return matchingTabs.length > 0 ? matchingTabs[0] : null;
}

function isReadableWebAddress(address) {
  return typeof address === "string" && /^https?:\/\//i.test(address);
}

// The tabs this extension opened in the background, by id, with when each was opened (and whether its window was put
// in front because elfhub asked). Kept in session storage so a service worker that was suspended still knows them; a
// tab that isn't here is never closed or run in unseen.
async function openedTabs() {
  try {
    const stored = await chrome.storage.session.get(OPENED_TABS_STORAGE_KEY);
    const openedTabsByIdentifier = stored && stored[OPENED_TABS_STORAGE_KEY];
    return openedTabsByIdentifier && typeof openedTabsByIdentifier === "object" ? openedTabsByIdentifier : {};
  } catch (error) {
    return {};
  }
}

async function saveOpenedTabs(openedTabsByIdentifier) {
  try {
    await chrome.storage.session.set({ [OPENED_TABS_STORAGE_KEY]: openedTabsByIdentifier });
  } catch (error) {
    // Not saved: that tab is then never closed by this extension, nor run in while its window isn't in front.
  }
}

async function isOpenedTab(tabIdentifier) {
  return Object.prototype.hasOwnProperty.call(await openedTabs(), String(tabIdentifier));
}

// When the tab was opened (an older entry is just that time), whether its window was put in front on purpose, and the
// id of the window made for it (null for a tab in the user's own window, and for an entry from before this was kept).
function openedTabRecord(storedValue) {
  if (storedValue && typeof storedValue === "object") {
    return {
      openedAt: Number(storedValue.openedAt),
      tookFocus: storedValue.tookFocus === true,
      ownWindowId: Number.isFinite(storedValue.ownWindowId) ? storedValue.ownWindowId : null,
    };
  }
  return { openedAt: Number(storedValue), tookFocus: false, ownWindowId: null };
}

async function forgetOpenedTab(tabIdentifier) {
  const openedTabsByIdentifier = await openedTabs();
  if (!Object.prototype.hasOwnProperty.call(openedTabsByIdentifier, String(tabIdentifier))) return;
  delete openedTabsByIdentifier[String(tabIdentifier)];
  await saveOpenedTabs(openedTabsByIdentifier);
}

// Closes a tab this extension opened (the window made for it goes with it), unless the user has gone to it: then it is
// theirs, taken out of the group. A tab in the user's window (or one dragged there) is theirs once it's the active one.
// A tab in a window of its own is theirs only once they went into that window: for the minimized normal window made when
// no browser window was open, once it is no longer minimized (Chrome's Dock icon restores it) while the tab is its active
// one, like a tab in the user's window (another tab may be in front once it's restored); for a small popup window, once
// it is in front and not minimized. A window put in front because elfhub asked (the user said yes to seeing the page for
// the run) closes when the run is done, while the tab is still in it.
// The record is forgotten only when the tab is gone, was kept for the user, or was removed: a tab that could not be
// removed, or whose window can't be read, stays remembered, so the sweep tries again.
async function closeOpenedTab(tabIdentifier) {
  const openedTabsByIdentifier = await openedTabs();
  if (!Object.prototype.hasOwnProperty.call(openedTabsByIdentifier, String(tabIdentifier))) return { closed: false };
  const { tookFocus, ownWindowId } = openedTabRecord(openedTabsByIdentifier[String(tabIdentifier)]);
  const openedTab = await chrome.tabs.get(tabIdentifier).catch(() => null);
  if (!openedTab) {
    await forgetOpenedTab(tabIdentifier);
    return { closed: false };
  }
  const tabWindow = await chrome.windows.get(openedTab.windowId).catch(() => null);
  const isInWindowOfItsOwn = ownWindowId !== null && openedTab.windowId === ownWindowId;
  if (isInWindowOfItsOwn && tabWindow === null) return { closed: false };
  const windowIsNotMinimized = isInWindowOfItsOwn && tabWindow.state !== "minimized";
  const userWentIntoItsWindow = windowIsNotMinimized && (tabWindow.type === "normal" ? openedTab.active === true : tabWindow.focused === true);
  const userWentToIt = isInWindowOfItsOwn ? !tookFocus && userWentIntoItsWindow : openedTab.active === true;
  if (userWentToIt) {
    await forgetOpenedTab(tabIdentifier);
    await chrome.tabs.ungroup(tabIdentifier).catch(() => {});
    await stopVisibilityHelperIn(tabIdentifier);
    return { closed: false, keptForUser: true };
  }
  try {
    await chrome.tabs.remove(tabIdentifier);
  } catch (error) {
    return { closed: false };
  }
  await forgetOpenedTab(tabIdentifier);
  return { closed: true };
}

// Closes the tab an openTab request opened once its answer is in. This runs when the extension's own openTab time (20 s)
// is up, before elfhub's bridge gives up (23 s) — so elfhub never gets the id of a tab that opens after that, and can't
// ask for it to be closed.
function closeTabOnceOpened(openingPromise) {
  return openingPromise
    .then((answer) => (answer && answer.tabId !== undefined ? closeOpenedTab(answer.tabId) : null))
    .catch(() => {});
}

async function closeStaleOpenedTabs() {
  const openedTabsByIdentifier = await openedTabs();
  for (const [tabIdentifier, storedValue] of Object.entries(openedTabsByIdentifier)) {
    if (Date.now() - openedTabRecord(storedValue).openedAt > OPENED_TAB_MAXIMUM_AGE_MILLISECONDS) {
      await closeOpenedTab(Number(tabIdentifier));
    }
  }
}

// The collapsed "elfhub" group of the tab's window (made when there's none), so the tab stays out of the way.
async function putInElfhubTabGroup(openedTab) {
  try {
    const existingGroups = await chrome.tabGroups.query({ windowId: openedTab.windowId, title: BACKGROUND_TAB_GROUP_TITLE });
    const groupIdentifier = existingGroups.length > 0
      ? await chrome.tabs.group({ tabIds: [openedTab.id], groupId: existingGroups[0].id })
      : await chrome.tabs.group({ tabIds: [openedTab.id], createProperties: { windowId: openedTab.windowId } });
    await chrome.tabGroups.update(groupIdentifier, { title: BACKGROUND_TAB_GROUP_TITLE, color: "grey", collapsed: true });
  } catch (error) {
    // No tab groups here (an older browser): the tab still stays in the background.
  }
}

// Where a window of its own goes: the bottom right corner of the window last used, so it's on screen (a window out of
// sight is drawn no more than a hidden tab) without covering what the user is looking at.
function shownApartWindowBounds(lastFocusedWindow) {
  const bounds = { width: SHOWN_APART_WINDOW_WIDTH, height: SHOWN_APART_WINDOW_HEIGHT };
  if (lastFocusedWindow && Number.isFinite(lastFocusedWindow.left) && Number.isFinite(lastFocusedWindow.width)
    && Number.isFinite(lastFocusedWindow.top) && Number.isFinite(lastFocusedWindow.height)) {
    bounds.left = Math.max(lastFocusedWindow.left, lastFocusedWindow.left + lastFocusedWindow.width - SHOWN_APART_WINDOW_WIDTH - SHOWN_APART_WINDOW_MARGIN);
    bounds.top = Math.max(lastFocusedWindow.top, lastFocusedWindow.top + lastFocusedWindow.height - SHOWN_APART_WINDOW_HEIGHT - SHOWN_APART_WINDOW_MARGIN);
  }
  return bounds;
}

// Opens a kit command's page in a tab of its own: in the background of the window last used (a new window kept in the
// Dock when there is none) or, when elfhub asks for it shown apart (a page that loads its list only while it's on
// screen), in a small window of its own. That window takes focus only when elfhub asks (takesFocus: the user said yes
// to seeing the page); nothing else does. Waits for the page to load and says where it ended up. elfhub checks that
// address before running anything there, and asks for the tab to be closed when the command is done.
async function openKitTab(request) {
  if (!isReadableWebAddress(request.address)) {
    throw new Error("no web address given");
  }
  await closeStaleOpenedTabs();
  let lastFocusedWindow = null;
  try {
    const candidateWindow = await chrome.windows.getLastFocused({ windowTypes: ["normal"] });
    if (candidateWindow && candidateWindow.id !== undefined && !candidateWindow.incognito) {
      lastFocusedWindow = candidateWindow;
    }
  } catch (error) {
    lastFocusedWindow = null;
  }
  const isShownApart = request.shownApart === true;
  const takesFocus = isShownApart && request.takesFocus === true;
  // The site the tab is opened for, and the kit's own sites: only a page on one of them gets the visibility helper.
  const openedHost = new URL(request.address).hostname.toLowerCase();
  const siteHosts = Array.isArray(request.siteHosts)
    ? request.siteHosts.filter((siteHost) => typeof siteHost === "string" && siteHost !== "").map((siteHost) => siteHost.toLowerCase())
    : [];
  let openedTab = null;
  let ownWindowId = null;
  let recordSaved = () => {};
  const recordSaving = new Promise((resolve) => { recordSaved = resolve; });
  KIT_TAB_RECORDS_BEING_SAVED.add(recordSaving);
  try {
    if (isShownApart) {
      const createdWindow = await chrome.windows.create({
        url: request.address,
        type: "popup",
        focused: takesFocus,
        ...shownApartWindowBounds(lastFocusedWindow),
      });
      openedTab = createdWindow && createdWindow.tabs ? createdWindow.tabs[0] : null;
      ownWindowId = createdWindow && createdWindow.id !== undefined ? createdWindow.id : null;
    } else if (lastFocusedWindow !== null) {
      openedTab = await chrome.tabs.create({ url: request.address, active: false, windowId: lastFocusedWindow.id });
    } else {
      const createdWindow = await chrome.windows.create({ url: request.address, focused: false, state: "minimized" });
      openedTab = createdWindow && createdWindow.tabs ? createdWindow.tabs[0] : null;
      ownWindowId = createdWindow && createdWindow.id !== undefined ? createdWindow.id : null;
    }
    if (!openedTab || openedTab.id === undefined) {
      throw new Error("the page didn't open");
    }
    // Hidden: in the background, or in a minimized window of its own; never shown apart, so never in front.
    const openedTabsByIdentifier = await openedTabs();
    openedTabsByIdentifier[String(openedTab.id)] = { openedAt: Date.now(), tookFocus: takesFocus, ownWindowId, opensHidden: !isShownApart, openedHost, siteHosts };
    await saveOpenedTabs(openedTabsByIdentifier);
    if (!isShownApart) KIT_TABS_OPENED_HIDDEN.add(openedTab.id);
  } finally {
    recordSaved();
    KIT_TAB_RECORDS_BEING_SAVED.delete(recordSaving);
  }
  try {
    if (!isShownApart && lastFocusedWindow !== null) {
      await putInElfhubTabGroup(openedTab);
    }
    const loadDeadline = Date.now() + BACKGROUND_TAB_LOAD_MILLISECONDS;
    let loadingTab = openedTab;
    while (Date.now() < loadDeadline) {
      loadingTab = await chrome.tabs.get(openedTab.id).catch(() => null);
      if (!loadingTab) {
        throw new Error("the page's tab was closed");
      }
      if (loadingTab.status === "complete" && isReadableWebAddress(loadingTab.url)) break;
      await new Promise((resolve) => setTimeout(resolve, 250));
    }
    // Where a small window of its own ended up (the system may have moved it), so elfhub can tell when other windows
    // cover it and lift it above them; the extension itself never moves or raises a window.
    const shownApartWindow = isShownApart && ownWindowId !== null ? await chrome.windows.get(ownWindowId).catch(() => null) : null;
    return {
      tabId: openedTab.id,
      url: loadingTab.url || loadingTab.pendingUrl || "",
      userScriptsAllowed: areUserScriptsAllowed(),
      ...(shownApartWindow ? {
        windowBounds: { left: shownApartWindow.left, top: shownApartWindow.top, width: shownApartWindow.width, height: shownApartWindow.height },
        // The page's title, which the browser gives the window too: with the bounds, it tells elfhub which window is this one.
        windowTitle: typeof loadingTab.title === "string" ? loadingTab.title : "",
      } : {}),
    };
  } catch (error) {
    await closeOpenedTab(openedTab.id);
    throw error;
  }
}

// Whether a page's address is on one of the kit's own sites, "www." aside — that host itself, never a subdomain of it. A
// record without the kit's sites (written for an elfhub that didn't send them) allows only the host the tab was opened on.
function isOnOneOfTheKitsSites(address, siteHosts, openedHost) {
  let pageHost = "";
  try {
    pageHost = new URL(address).hostname.toLowerCase();
  } catch (error) {
    return false;
  }
  const pageSite = pageHost.replace(/^www\./, "");
  const allowedHosts = Array.isArray(siteHosts) && siteHosts.length > 0 ? siteHosts : [openedHost];
  return allowedHosts.some((allowedHost) => {
    const allowedSite = String(allowedHost || "").toLowerCase().replace(/^www\./, "");
    return allowedSite !== "" && pageSite === allowedSite;
  });
}

// At the commit of a page load in a tab's top frame: a tab this extension opened hidden for a kit command gets the
// visibility helper in the page's own world, as early as Chrome allows, in the one document that committed, while its page
// is on one of the kit's sites. No other tab ever gets it: not the user's, not one shown in a small window of its own or put
// in front. Any other page load (nearly every one in the browser, each of which may wake this worker) ends at the first
// check, before anything is read or awaited. A record still being saved (the page committed before openKitTab wrote its
// tab down) is waited for. The tab is written down as holding the helper only when it ran in that document and that
// document is still the tab's latest; the same document committed again (back from the back/forward cache) still holds it.
async function addVisibilityHelperAtCommit(details) {
  if (!details || details.frameId !== 0 || (!KIT_TABS_OPENED_HIDDEN.has(details.tabId) && KIT_TAB_RECORDS_BEING_SAVED.size === 0)) {
    WORKER_WAKE.pageCommitOutsideKitTabs = true;
    return false;
  }
  const tabIdentifier = details.tabId;
  const documentIdentifier = details.documentId;
  if (typeof documentIdentifier !== "string" || documentIdentifier === "") return false;
  LATEST_COMMITTED_DOCUMENT_BY_TAB.set(tabIdentifier, documentIdentifier);
  if (DOCUMENTS_GIVEN_THE_VISIBILITY_HELPER.has(documentIdentifier)) return true;
  await Promise.all(Array.from(KIT_TAB_RECORDS_BEING_SAVED));
  if (!KIT_TABS_OPENED_HIDDEN.has(tabIdentifier)) return false;
  const storedValue = (await openedTabs())[String(tabIdentifier)];
  if (!storedValue || typeof storedValue !== "object" || storedValue.opensHidden !== true || storedValue.tookFocus === true) return false;
  if (!isReadableWebAddress(details.url) || !isOnOneOfTheKitsSites(details.url, storedValue.siteHosts, storedValue.openedHost)) return false;
  if (!areUserScriptsAllowed()) return false;
  let injectionResults = null;
  try {
    injectionResults = await chrome.userScripts.execute({
      target: { tabId: tabIdentifier, documentIds: [documentIdentifier] },
      world: "MAIN",
      injectImmediately: true,
      js: [{ file: KIT_TAB_VISIBILITY_HELPER_FILE }],
    });
  } catch (error) {
    return false;
  }
  const ranInThatDocument = Array.isArray(injectionResults)
    && injectionResults.some((injectionResult) => injectionResult && injectionResult.documentId === documentIdentifier && !injectionResult.error);
  if (!ranInThatDocument || LATEST_COMMITTED_DOCUMENT_BY_TAB.get(tabIdentifier) !== documentIdentifier) return false;
  DOCUMENTS_GIVEN_THE_VISIBILITY_HELPER.set(documentIdentifier, tabIdentifier);
  return true;
}

// Whether the document a page command's code ran in (its injection result) is one the visibility helper ran in.
function pageHeldTheVisibilityHelper(injectionResult) {
  return Boolean(injectionResult && typeof injectionResult.documentId === "string"
    && DOCUMENTS_GIVEN_THE_VISIBILITY_HELPER.has(injectionResult.documentId));
}

// A kit tab kept for the user once its command ended: its later page loads are theirs (no helper), and the helper in its
// page now, if it has one, is told to give the page its own visibility back. Nothing is sent to a page without it.
async function stopVisibilityHelperIn(tabIdentifier) {
  KIT_TABS_OPENED_HIDDEN.delete(tabIdentifier);
  const latestDocumentIdentifier = LATEST_COMMITTED_DOCUMENT_BY_TAB.get(tabIdentifier);
  LATEST_COMMITTED_DOCUMENT_BY_TAB.delete(tabIdentifier);
  if (latestDocumentIdentifier === undefined || !DOCUMENTS_GIVEN_THE_VISIBILITY_HELPER.has(latestDocumentIdentifier)) return false;
  try {
    await chrome.scripting.executeScript({
      target: { tabId: tabIdentifier, documentIds: [latestDocumentIdentifier] },
      func: sendVisibilityHelperStopInPage,
      args: [KIT_TAB_VISIBILITY_HELPER_STOP_EVENT],
    });
  } catch (error) {
    return false;
  }
  return true;
}

// Runs in the page, in the extension's own world: the one event it sends there, which only the helper listens for.
function sendVisibilityHelperStopInPage(stopEventName) {
  document.dispatchEvent(new CustomEvent(stopEventName));
}

// Forgets everything about the visibility helper in a tab that is gone.
function forgetVisibilityHelperIn(tabIdentifier) {
  KIT_TABS_OPENED_HIDDEN.delete(tabIdentifier);
  LATEST_COMMITTED_DOCUMENT_BY_TAB.delete(tabIdentifier);
  for (const [documentIdentifier, documentTabIdentifier] of Array.from(DOCUMENTS_GIVEN_THE_VISIBILITY_HELPER)) {
    if (documentTabIdentifier === tabIdentifier) DOCUMENTS_GIVEN_THE_VISIBILITY_HELPER.delete(documentIdentifier);
  }
}

// The tab a request reads or runs in: one this extension opened for a kit command (named by its id), else the active
// tab of the focused window.
async function requestedTab(request) {
  if (request.tabId === undefined) {
    return await activeTabOfLastFocusedWindow();
  }
  const tabIdentifier = Number(request.tabId);
  if (!Number.isInteger(tabIdentifier) || !(await isOpenedTab(tabIdentifier))) {
    throw new Error("that tab wasn't opened by elfhub");
  }
  const openedTab = await chrome.tabs.get(tabIdentifier).catch(() => null);
  if (!openedTab) {
    throw new Error("elfhub's tab was closed");
  }
  return openedTab;
}

// Page Map: injects page_map.js (once per page load it defines functions in the extension's isolated
// world on globalThis), then calls one of them with a second executeScript. Main frame only.
async function runInActiveTab(functionToCall, functionArguments) {
  return await runInTab(await activeTabOfLastFocusedWindow(), functionToCall, functionArguments);
}

// `requestExpiry` (optional; a page command's whole-page load, an outline and the browser lane pass handleRequest's mark): checked once
// page_map.js is in, which waits for the page's document, so a request that timed out meanwhile never scrolls the page.
async function runInTab(chosenTab, functionToCall, functionArguments, requestExpiry) {
  if (!chosenTab || chosenTab.id === undefined) {
    throw new Error("no active tab");
  }
  if (!isReadableWebAddress(chosenTab.url)) {
    throw new Error("this page cannot be read (only http and https pages)");
  }
  const target = { tabId: chosenTab.id, allFrames: false };
  await chrome.scripting.executeScript({ target, files: ["page_map.js"] });
  if (requestExpiry !== undefined) throwIfTheRequestExpired(requestExpiry);
  const injectionResults = await chrome.scripting.executeScript({
    target,
    func: functionToCall,
    args: functionArguments,
  });
  if (!injectionResults || injectionResults.length === 0 || !injectionResults[0].result) {
    throw new Error("the page returned nothing");
  }
  return injectionResults[0].result;
}

// These two run inside the page; they only call what page_map.js defined.
function readPageMapInPage() {
  return globalThis.elfhubReadPageMap();
}

function scrollElementIntoViewInPage(elementId) {
  return globalThis.elfhubScrollElementIntoView(elementId);
}

function readPageOutlineInPage(withinSelector, loadsWholePageFirst) {
  return globalThis.elfhubReadPageOutline(withinSelector, loadsWholePageFirst);
}

function loadWholePageInPage(maximumMilliseconds, expectedHost) {
  return globalThis.elfhubLoadWholePage(maximumMilliseconds, expectedHost);
}

// The browser lane, for elfhub's browser steps (these three run inside the page and only call what page_map.js defined):
// the page's controls numbered, one of them scrolled into view and placed, and a text field filled.
function readNumberedOutlineInPage(expectedHost) {
  return globalThis.elfhubReadNumberedOutline(expectedHost);
}

function locateNumberedElementInPage(elementNumber, outlineToken, expectedHost, expectedRole, expectedName) {
  return globalThis.elfhubLocateNumberedElement(elementNumber, outlineToken, expectedHost, expectedRole, expectedName);
}

function usersTurnStateInPage(elementNumber, outlineToken, expectedHost) {
  return globalThis.elfhubUsersTurnState(elementNumber, outlineToken, expectedHost);
}

function fillNumberedElementInPage(elementNumber, outlineToken, text, expectedHost, expectedRole, expectedName) {
  return globalThis.elfhubFillNumberedElement(elementNumber, outlineToken, text, expectedHost, expectedRole, expectedName);
}

// What a browser lane request answers for the page's answer, or the error elfhub turns into its own words. A fill's answer
// keeps only its own fields: never the field's text.
function browserLaneAnswer(requestType, pageAnswer) {
  if (!pageAnswer || typeof pageAnswer !== "object") {
    throw new Error("the page returned nothing");
  }
  if (pageAnswer.wrongHost === true) {
    throw new Error("the tab in front is on another site now");
  }
  if (pageAnswer.gone === true) {
    throw new Error(BROWSER_LANE_ELEMENT_GONE_ERROR);
  }
  if (pageAnswer.changed === true) {
    throw new Error(BROWSER_LANE_ELEMENT_CHANGED_ERROR);
  }
  if (typeof pageAnswer.refused === "string") {
    throw new Error("refused: " + pageAnswer.refused);
  }
  // The user's turn at a secret field: whether the page moved on, and true or false for the field, never its text.
  if (requestType === "usersTurnState") {
    return {
      url: typeof pageAnswer.url === "string" ? pageAnswer.url : "",
      documentToken: typeof pageAnswer.documentToken === "string" ? pageAnswer.documentToken : "",
      fieldPresent: pageAnswer.fieldPresent === true,
      hasValue: pageAnswer.hasValue === true,
      hasFocus: pageAnswer.hasFocus === true,
    };
  }
  if (requestType === "fill") {
    return {
      filled: pageAnswer.filled === true,
      holdsTheText: pageAnswer.holdsTheText === true,
      role: typeof pageAnswer.role === "string" ? pageAnswer.role : "",
      name: typeof pageAnswer.name === "string" ? pageAnswer.name : "",
      url: typeof pageAnswer.url === "string" ? pageAnswer.url : "",
      documentToken: typeof pageAnswer.documentToken === "string" ? pageAnswer.documentToken : "",
    };
  }
  return pageAnswer;
}

// Only in the active tab of the focused window (answerRequest checks the focus first), never in a tab named by id, and
// only on the site elfhub checked (never a private website), which the page checks again before it reads, scrolls or fills.
// `requestExpiry`: handleRequest's mark; a request whose time ran out while page_map.js went in never reaches the page.
async function answerBrowserLaneRequest(request, requestExpiry) {
  if (typeof request.expectedHost !== "string" || request.expectedHost === "") {
    throw new Error("no site given");
  }
  const activeTab = await activeTabOfLastFocusedWindow();
  throwIfTheRequestExpired(requestExpiry);
  if (request.type === "numberedOutline") {
    const outline = browserLaneAnswer(request.type, await runInTab(activeTab, readNumberedOutlineInPage, [request.expectedHost], requestExpiry));
    // The tab it was read in, so the user's turn at one of its secret fields is asked there only.
    return Object.assign({}, outline, { tabId: activeTab.id });
  }
  const elementNumber = Number(request.elementNumber);
  if (!Number.isInteger(elementNumber) || elementNumber < 1 || typeof request.outlineToken !== "string") {
    throw new Error(BROWSER_LANE_ELEMENT_GONE_ERROR);
  }
  // The role and name the outline gave the element, as elfhub holds them (either may be left out; the page also
  // remembers what each number named).
  const expectedRole = typeof request.expectedRole === "string" ? request.expectedRole : null;
  const expectedName = typeof request.expectedName === "string" ? request.expectedName : null;
  if (request.type === "usersTurnState") {
    // Another tab in front (the user looking up the code): nothing is asked of it; the turn is still the user's.
    if (Number.isInteger(request.tabId) && (!activeTab || activeTab.id !== request.tabId)) {
      return { otherTabActive: true };
    }
    return browserLaneAnswer(request.type, await runInTab(activeTab, usersTurnStateInPage,
      [elementNumber, request.outlineToken, request.expectedHost], requestExpiry));
  }
  if (request.type === "locate") {
    return browserLaneAnswer(request.type, await runInTab(activeTab, locateNumberedElementInPage,
      [elementNumber, request.outlineToken, request.expectedHost, expectedRole, expectedName], requestExpiry));
  }
  if (typeof request.text !== "string" || request.text.length > BROWSER_LANE_FILL_MAXIMUM_CHARACTERS) {
    throw new Error("refused: too long");
  }
  return browserLaneAnswer(request.type, await runInTab(activeTab, fillNumberedElementInPage,
    [elementNumber, request.outlineToken, request.text, request.expectedHost, expectedRole, expectedName], requestExpiry));
}

// Runs inside each frame of the page (the extension's isolated world, not the command's): what the fields page_map.js
// counts as a password hold now (a password, one-time-code or card field, or one the page masks with CSS), in the
// document and every open shadow root, so a command's result can be checked for it. Every such field is read, however
// many there are: a page full of filled decoys mustn't hide the one after them. Needs page_map.js in the frame: without
// it this throws, and a main frame that throws is never taken for one without password fields.
function readPasswordFieldValuesInPage(minimumLength) {
  const values = [];
  const keepFieldTextIfLongEnough = (fieldText) => {
    if (typeof fieldText === "string" && fieldText.length >= minimumLength) {
      values.push(fieldText);
    }
  };
  const visit = (rootNode) => {
    for (const element of rootNode.querySelectorAll("input, textarea, [contenteditable]")) {
      if (!globalThis.elfhubIsPasswordLike(element)) continue;
      if (typeof element.value === "string") {
        keepFieldTextIfLongEnough(element.value);
        continue;
      }
      // A box the page edits as text has no value. The text it holds is its textContent, what page code reads; its
      // rendered text (innerText) is the mask's bullets when CSS masks it, so that is kept as well only when it differs
      // and holds something besides mask characters (bullets alone protect nothing and would drop a saved card's "•••• 1234").
      keepFieldTextIfLongEnough(element.textContent);
      if (element.innerText !== element.textContent && /[^\s•◦■]/.test(element.innerText)) {
        keepFieldTextIfLongEnough(element.innerText);
      }
    }
    for (const element of rootNode.querySelectorAll("*")) {
      if (element.shadowRoot) visit(element.shadowRoot);
    }
  };
  visit(document);
  return values;
}

// Every frame's password field values from readPasswordFieldValuesInPage's injection results, or null when the main
// frame (frameId 0) gave no list: a page whose own fields weren't read is never taken for one without any. A subframe
// Chrome wouldn't inject into adds nothing (the page code runs in the main frame only).
function passwordValuesFromInjectionResults(injectionResults) {
  if (!Array.isArray(injectionResults)) return null;
  const mainFrameResult = injectionResults.find((injectionResult) => injectionResult && injectionResult.frameId === 0);
  if (!mainFrameResult || !Array.isArray(mainFrameResult.result)) return null;
  const passwordValues = [];
  for (const injectionResult of injectionResults) {
    if (!injectionResult || !Array.isArray(injectionResult.result)) continue;
    for (const passwordValue of injectionResult.result) {
      if (typeof passwordValue === "string") passwordValues.push(passwordValue);
    }
  }
  return passwordValues;
}

// What the password fields of every frame of the target's tab hold now, read by page_map.js's own rule, or null when
// they couldn't be read: runPageCode then runs nothing, or drops what the code answered. Both injections go in at once
// (injectImmediately) instead of waiting for every frame to finish loading, so a slow subframe can't hold the read after
// the run past its margin; the main frame alone is injected first and waits for its document; a subframe still loading
// is read as far as it has come. The main-frame injection may wait for a navigated page's document_idle; it still fails
// closed: a throw answers null, and a read that never comes back (it has no timeout of its own) is ended by the
// request's timeout, which fails the whole request.
async function passwordFieldValues(target) {
  try {
    // The main frame first, without injectImmediately, so the read waits for its document as the page code does.
    await chrome.scripting.executeScript({ target: { tabId: target.tabId }, files: ["page_map.js"] });
    await chrome.scripting.executeScript({
      target: { tabId: target.tabId, allFrames: true },
      files: ["page_map.js"],
      injectImmediately: true,
    });
    const injectionResults = await chrome.scripting.executeScript({
      target: { tabId: target.tabId, allFrames: true },
      func: readPasswordFieldValuesInPage,
      args: [PASSWORD_VALUE_MINIMUM_LENGTH],
      injectImmediately: true,
    });
    return passwordValuesFromInjectionResults(injectionResults);
  } catch (error) {
    return null;
  }
}

function pageCodeMilliseconds(request) {
  const requestedMilliseconds = Number(request.timeoutMilliseconds);
  if (!Number.isFinite(requestedMilliseconds) || requestedMilliseconds <= 0) {
    return 60000;
  }
  return Math.min(requestedMilliseconds, PAGE_CODE_MAXIMUM_MILLISECONDS);
}

// The command's code inside a function that hands it `elfhub` (its inputs, waits that keep to its time,
// and loadAll / scrollToEnd for lists that load as they scroll), also named `kit` as Kit Spec calls it,
// and returns its result as JSON text, or
// why it failed — and whether the page went on below what the code loaded, so elfhub can say a list may
// be incomplete. It first checks, inside the page, that the page is on the host elfhub named, and every
// answer says which page it came from (`url`), which elfhub checks before it uses the result.
function wrappedPageCode(code, inputs, timeoutMilliseconds, expectedHost) {
  return `(async () => {
  // Read so that a host or address that can't be read is "", which is never the site elfhub named.
  const pageHostNow = () => {
    try { return typeof location.hostname === "string" ? location.hostname.toLowerCase() : ""; } catch (error) { return ""; }
  };
  const pageAddressNow = () => {
    try { return typeof location.href === "string" ? location.href : ""; } catch (error) { return ""; }
  };
  // elfhub named the site; the page this code is in must be on it now, whatever the tab showed when it was checked.
  const expectedPageHost = ${JSON.stringify(String(expectedHost).toLowerCase())};
  if (expectedPageHost === "" || pageHostNow() !== expectedPageHost) {
    return { ok: false, wrongHost: true, url: pageAddressNow() };
  }
  const stringify = JSON.stringify;
  const deadline = Date.now() + ${timeoutMilliseconds};
  const outOfTime = () => new Error("out of time");
  let loadedMore = false;
  // A tab out of sight is barely drawn, so a list that loads as it scrolls may not grow there: elfhub runs such a
  // command once more with its page shown (in a small window of its own) to see whether it gets more.
  let loadedWhileHidden = false;
  // Out of sight, Chrome doesn't send a page its scroll events, which is what many lists wait for to load more: after
  // scrolling, they are sent to the scrolling boxes around the element and to the page. Nothing else is sent.
  const tellPageItScrolled = (element) => {
    if (document.visibilityState !== "hidden") return;
    for (let ancestor = element ? element.parentElement : null; ancestor; ancestor = ancestor.parentElement) {
      if (ancestor.scrollHeight > ancestor.clientHeight) ancestor.dispatchEvent(new Event("scroll"));
    }
    document.dispatchEvent(new Event("scroll", { bubbles: true }));
  };
  const collectAll = (rootNode, selector, matches) => {
    matches.push(...rootNode.querySelectorAll(selector));
    for (const element of rootNode.querySelectorAll("*")) {
      if (element.shadowRoot) collectAll(element.shadowRoot, selector, matches);
    }
    return matches;
  };
  // The one test for whether the extension may press a button itself: a "Show more", "Load more" or "View more"
  // button that is enabled, visible and not a link. A kit's own selector can't name any other button to press.
  const isAShowMoreButton = (candidate) => {
    const label = (candidate.innerText || candidate.getAttribute("aria-label") || "").replace(/\\s+/g, " ").trim();
    return /^(show|load|view) more\\b/i.test(label) && !candidate.disabled && !candidate.closest("a[href]") && candidate.offsetParent !== null;
  };
  const moreButtonNear = (container, moreButtonSelector) => {
    // The list's own "Show more": inside it or right around it, never elsewhere on the page.
    const searchRoot = container.parentElement || container;
    if (moreButtonSelector) {
      const chosenButton = searchRoot.querySelector(moreButtonSelector);
      return chosenButton && isAShowMoreButton(chosenButton) ? chosenButton : null;
    }
    for (const candidate of searchRoot.querySelectorAll("button, [role=button]")) {
      if (isAShowMoreButton(candidate)) return candidate;
    }
    return null;
  };
  const pageContinuesBelow = () => {
    const documentElement = document.scrollingElement || document.documentElement;
    if (documentElement.scrollHeight - (window.scrollY + window.innerHeight) > window.innerHeight * 0.5) return true;
    let checkedCount = 0;
    for (const element of document.querySelectorAll("*")) {
      checkedCount += 1;
      if (checkedCount > 6000) break;
      if (element.clientHeight < 200) continue;
      const overflowY = getComputedStyle(element).overflowY;
      if ((overflowY === "auto" || overflowY === "scroll")
        && element.scrollHeight - element.scrollTop - element.clientHeight > element.clientHeight * 0.5) return true;
    }
    return false;
  };
  // The deepest element holding every item: the list itself.
  const listContainerOf = (items) => {
    if (items.length === 0) return null;
    let container = items[0].parentElement;
    while (container && !items.every((item) => container.contains(item))) container = container.parentElement;
    return container;
  };
  // The count the page shows for the list, from a selected tab or a heading just before it ("Received (32)"):
  // reported with the list, never used to stop loading unless the code passes it as total.
  const shownCountFor = (container) => {
    for (let ancestor = container, level = 0; ancestor && level < 4; ancestor = ancestor.parentElement, level += 1) {
      const labels = Array.from(ancestor.querySelectorAll("[role=tab][aria-selected=true], h1, h2, h3, [role=heading]"))
        .filter((label) => !container.contains(label) && (label.compareDocumentPosition(container) & Node.DOCUMENT_POSITION_FOLLOWING));
      for (const label of labels.reverse()) {
        const labelText = (label.innerText || "").replace(/\\s+/g, " ").trim();
        const numberMatch = labelText.length <= 40 ? labelText.match(/(\\d[\\d,]*)/) : null;
        if (numberMatch) return Number(numberMatch[1].replace(/,/g, ""));
      }
    }
    return null;
  };
  // What each loadAll found, so elfhub can tell whether every list was loaded whole.
  const listOutcomes = [];
  // Loads one list, not the page: brings its last item into view (what loads more on a page that loads as you
  // scroll) and presses the list's own "Show more", until nothing more comes after a few nudges, the total
  // given is reached, or time runs out. It never scrolls the page to its end, which on an endless page would
  // load other things forever.
  const loadAll = async (itemSelector, options) => {
    const settings = options || {};
    loadedMore = true;
    if (document.visibilityState === "hidden") loadedWhileHidden = true;
    const maximumItems = settings.maxItems || 2000;
    const quietMilliseconds = settings.quietMilliseconds || 1500;
    const wantedTotal = Number(settings.total) || 0;
    let items = collectAll(document, itemSelector, []);
    let lastCount = -1;
    let quietSince = Date.now();
    let nudgesWithoutGrowth = 0;
    const finish = (complete, reason) => {
      const container = listContainerOf(items);
      const shownCount = container ? shownCountFor(container) : null;
      listOutcomes.push({ count: items.length, complete, reason, shownCount });
      return { items, complete, reason, shownCount };
    };
    while (true) {
      items = collectAll(document, itemSelector, []);
      if (items.length !== lastCount) {
        lastCount = items.length;
        quietSince = Date.now();
        nudgesWithoutGrowth = 0;
      }
      if (wantedTotal > 0 && items.length >= wantedTotal) return finish(true, "reached the total");
      if (items.length >= maximumItems) return finish(false, "stopped at maxItems");
      const container = settings.container ? document.querySelector(settings.container) : listContainerOf(items);
      const moreButton = container ? moreButtonNear(container, settings.moreButton) : null;
      const isQuiet = Date.now() - quietSince >= quietMilliseconds;
      if (isQuiet && items.length === 0) return finish(false, "nothing matched its item selector");
      if (isQuiet && nudgesWithoutGrowth >= 3 && !moreButton) return finish(true, "nothing more came after its last item");
      // Out of sight the page may load no more however long it waits (even with a "Show more" button): stop, say so.
      if (document.visibilityState === "hidden" && nudgesWithoutGrowth >= 3
        && Date.now() - quietSince >= Math.max(quietMilliseconds, ${HIDDEN_LIST_QUIET_MILLISECONDS})) {
        return finish(false, "it stopped growing while the page was out of sight");
      }
      if (Date.now() >= deadline - 1000) return finish(false, "out of time while the list still grew");
      const lastItem = items[items.length - 1];
      if (lastItem) {
        lastItem.scrollIntoView({ block: "end" });
        tellPageItScrolled(lastItem);
      }
      if (moreButton) moreButton.click();
      nudgesWithoutGrowth += 1;
      await new Promise((resolve) => setTimeout(resolve, 500));
    }
  };
  // The page itself, a screen at a time, at most maxScreens (12): for a page whose content all loads as it
  // scrolls. A list is better loaded with loadAll.
  const scrollThroughPage = async (options) => {
    loadedMore = true;
    if (document.visibilityState === "hidden") loadedWhileHidden = true;
    const maximumScreens = (options && options.maxScreens) || 12;
    let lastHeight = -1;
    let roundsAtTheEnd = 0;
    for (let screenCount = 0; screenCount < maximumScreens && Date.now() < deadline - 1000; screenCount += 1) {
      const documentElement = document.scrollingElement || document.documentElement;
      window.scrollBy(0, window.innerHeight);
      tellPageItScrolled(null);
      await new Promise((resolve) => setTimeout(resolve, 500));
      const isAtTheEnd = window.scrollY + window.innerHeight >= documentElement.scrollHeight - 4;
      roundsAtTheEnd = isAtTheEnd && documentElement.scrollHeight === lastHeight ? roundsAtTheEnd + 1 : 0;
      lastHeight = documentElement.scrollHeight;
      if (roundsAtTheEnd >= 2) return { complete: true };
    }
    return { complete: false, reason: "the page kept going" };
  };
  const findDeep = (rootNode, selector) => {
    const direct = rootNode.querySelector(selector);
    if (direct) return direct;
    for (const element of rootNode.querySelectorAll("*")) {
      if (element.shadowRoot) {
        const insideShadow = findDeep(element.shadowRoot, selector);
        if (insideShadow) return insideShadow;
      }
    }
    return null;
  };
  const elfhub = Object.freeze({
    inputs: Object.freeze(${JSON.stringify(inputs)}),
    timeLeft: () => Math.max(0, deadline - Date.now()),
    sleep: (milliseconds) => new Promise((resolve, reject) => {
      if (Date.now() + milliseconds > deadline) { reject(outOfTime()); return; }
      setTimeout(resolve, milliseconds);
    }),
    find: (selector) => findDeep(document, selector),
    findAll: (selector) => {
      const matches = [];
      const collect = (rootNode) => {
        matches.push(...rootNode.querySelectorAll(selector));
        for (const element of rootNode.querySelectorAll("*")) {
          if (element.shadowRoot) collect(element.shadowRoot);
        }
      };
      collect(document);
      return matches;
    },
    text: (element) => (element ? (element.innerText || element.textContent || "") : "").replace(/\\s+/g, " ").trim(),
    loadAll,
    scrollToEnd: scrollThroughPage,
    waitFor: async (selector, timeoutMilliseconds) => {
      const waitDeadline = Math.min(deadline, Date.now() + (timeoutMilliseconds || 10000));
      while (true) {
        const element = findDeep(document, selector);
        if (element) return element;
        if (Date.now() >= waitDeadline) throw new Error(selector + " didn't appear");
        await new Promise((resolve) => setTimeout(resolve, 100));
      }
    },
  });
  try {
    // The same frozen object under both names. The code runs in a function of its own inside them, so code that
    // declares its own \`kit\` (written before the spec named it) still runs, its own name shadowing this one.
    const value = await (async (elfhub, kit) => (async () => {
${code}
    })())(elfhub, elfhub);
    return {
      ok: true,
      json: stringify(value === undefined ? null : value),
      loadedMore,
      loadedWhileHidden,
      continuesBelow: pageContinuesBelow(),
      lists: listOutcomes,
      url: pageAddressNow(),
    };
  } catch (error) {
    return { ok: false, error: String((error && error.message) || error).slice(0, 2000), url: pageAddressNow() };
  }
})()`;
}

// Whether text holds what a password or one-time-code field holds, as it is or as JSON text writes it.
function holdsPasswordFieldText(text, passwordValues) {
  for (const passwordValue of passwordValues) {
    if (text.includes(passwordValue) || text.includes(JSON.stringify(passwordValue).slice(1, -1))) {
      return true;
    }
  }
  return false;
}

// What runPageCode answers for the wrapper's outcome, or throws the error it reports. Neither carries what a password
// field held before the run or holds after it (`passwordValues`); a list's numbers and state leave as numbers and
// booleans, and its reason only as one of the wrapper's own sentences, since the page code can write anything there.
// `wholePageLoad`: page_map.js's answer when the whole page was loaded before the code (else null); how that load ended
// goes back as two booleans, so elfhub's completeness check knows whether it saw the whole page.
function pageCodeAnswer(codeOutcome, passwordValues, wholePageLoad) {
  if (!codeOutcome || typeof codeOutcome !== "object") {
    throw new Error("the page code returned nothing (it may have a syntax error)");
  }
  // The page had moved to another site by the time the code was in it: none of the code ran.
  if (codeOutcome.wrongHost === true) {
    throw new Error("the tab in front is on another site now");
  }
  if (codeOutcome.ok !== true) {
    const errorText = codeOutcome.error ? String(codeOutcome.error) : "";
    if (holdsPasswordFieldText(errorText, passwordValues)) {
      throw new Error("the page code failed: its error held what's in a password field, so it was dropped");
    }
    throw new Error("the page code failed: " + (errorText.slice(0, PAGE_CODE_ERROR_CHARACTERS) || "no reason given"));
  }
  const resultJSON = typeof codeOutcome.json === "string" ? codeOutcome.json : "null";
  if (resultJSON.length > PAGE_CODE_MAXIMUM_RESULT_CHARACTERS) {
    throw new Error("its result is longer than " + PAGE_CODE_MAXIMUM_RESULT_CHARACTERS + " characters");
  }
  if (holdsPasswordFieldText(resultJSON, passwordValues)) {
    throw new Error("its result held what's in a password field, so it was dropped");
  }
  const reportedLists = Array.isArray(codeOutcome.lists) ? codeOutcome.lists.slice(0, 20) : [];
  const answer = {
    resultJSON,
    // The page's own address at the end of the run, read inside it; elfhub checks it before using the result.
    url: typeof codeOutcome.url === "string" ? codeOutcome.url : "",
    loadedMore: codeOutcome.loadedMore === true,
    loadedWhileHidden: codeOutcome.loadedWhileHidden === true,
    continuesBelow: codeOutcome.continuesBelow === true,
    lists: reportedLists.map((reportedList) => {
      const listOutcome = reportedList && typeof reportedList === "object" ? reportedList : {};
      return {
        count: Number.isFinite(listOutcome.count) ? listOutcome.count : 0,
        complete: listOutcome.complete === true,
        shownCount: Number.isFinite(listOutcome.shownCount) ? listOutcome.shownCount : null,
        reason: LIST_LOAD_REASONS.includes(listOutcome.reason) ? listOutcome.reason : "it stopped",
      };
    }),
  };
  if (wholePageLoad && typeof wholePageLoad === "object") {
    answer.wholePageLoad = { complete: wholePageLoad.complete === true, endless: wholePageLoad.endless === true };
  }
  return answer;
}

// elfhub was told a request failed once its time ran out (handleRequest), while its answer may still be on its way: what
// would act on the page after a wait (the whole-page load, an outline's load_all, the page code) must then not happen.
function throwIfTheRequestExpired(requestExpiry) {
  if (requestExpiry.expired === true) {
    throw new Error("the request timed out");
  }
}

// `requestExpiry`: handleRequest's mark, set when the request's time ran out; checked after every wait before acting.
async function runPageCode(request, requestExpiry) {
  if (typeof request.code !== "string" || request.code.length === 0 || request.code.length > PAGE_CODE_MAXIMUM_CHARACTERS) {
    throw new Error("no page code, or more than this extension runs");
  }
  if (typeof request.expectedHost !== "string" || request.expectedHost.length === 0) {
    throw new Error("no site given");
  }
  // Text, and a Kit Spec command's numbers and booleans as their types; nothing else (no objects) reaches the page.
  const inputs = {};
  for (const [inputName, inputValue] of Object.entries(request.inputs || {})) {
    const isText = typeof inputValue === "string";
    const isNumber = typeof inputValue === "number" && Number.isFinite(inputValue);
    if (isText || isNumber || typeof inputValue === "boolean") inputs[inputName] = inputValue;
  }
  if (!areUserScriptsAllowed()) {
    throw new Error("user scripts are off");
  }
  const chosenTab = await requestedTab(request);
  throwIfTheRequestExpired(requestExpiry);
  if (!chosenTab || chosenTab.id === undefined || !isReadableWebAddress(chosenTab.url)) {
    throw new Error("the tab in front isn't a web page");
  }
  // elfhub chose the site from the tab it saw; the tab must still be on it. This refuses early; the page
  // itself is checked again inside it, by the whole-page load and by the code's own wrapper.
  if (new URL(chosenTab.url).hostname.toLowerCase() !== request.expectedHost.toLowerCase()) {
    throw new Error("the tab in front is on another site now");
  }
  const target = { tabId: chosenTab.id, allFrames: false };
  // elfhub's completeness check runs the code a second time with everything the page loads as it
  // scrolls already loaded; the answer says how that load ended.
  let wholePageLoad = null;
  if (request.loadWholePageFirst === true) {
    wholePageLoad = await runInTab(chosenTab, loadWholePageInPage, [WHOLE_PAGE_LOAD_MILLISECONDS, request.expectedHost], requestExpiry);
    throwIfTheRequestExpired(requestExpiry);
    if (wholePageLoad.wrongHost === true) {
      throw new Error("the tab in front is on another site now");
    }
  }
  const passwordValuesBefore = await passwordFieldValues(target);
  throwIfTheRequestExpired(requestExpiry);
  // What the code answers can't be checked on a page whose password fields can't be read, so it isn't run there.
  if (passwordValuesBefore === null) {
    throw new Error("couldn't read the page's password fields, so the code wasn't run");
  }
  await chrome.userScripts.configureWorld({
    worldId: PAGE_CODE_WORLD_ID,
    csp: PAGE_CODE_WORLD_POLICY,
    messaging: false,
  });
  throwIfTheRequestExpired(requestExpiry);
  const injectionResults = await chrome.userScripts.execute({
    target,
    worldId: PAGE_CODE_WORLD_ID,
    js: [{ code: wrappedPageCode(request.code, inputs, pageCodeMilliseconds(request), request.expectedHost) }],
  });
  // The code may have filled a password field in; what any of them held before or holds now never leaves, in its
  // result or in its error, so they are read before anything is thrown; unread, nothing the code answered leaves.
  const passwordValuesAfter = await passwordFieldValues(target);
  if (passwordValuesAfter === null) {
    throw new Error("couldn't check its result against the page's password fields, so it was dropped");
  }
  const injectionResult = injectionResults && injectionResults[0];
  if (!injectionResult) {
    throw new Error("the page returned nothing");
  }
  // Chrome's own words for a script that didn't run can quote what the code threw, so they're checked the same way.
  if (injectionResult.error) {
    return pageCodeAnswer({ ok: false, error: String(injectionResult.error) }, passwordValuesBefore.concat(passwordValuesAfter));
  }
  const answer = pageCodeAnswer(injectionResult.result, passwordValuesBefore.concat(passwordValuesAfter), wholePageLoad);
  // Whether the document the code ran in held the visibility helper (a kit tab opened hidden), so elfhub knows what a list
  // that stopped short means.
  if (request.tabId !== undefined && pageHeldTheVisibilityHelper(injectionResult)) answer.visibilityHelper = true;
  return answer;
}

// The ping's answer: the active tab's address, the address it is loading (pendingUrl, set until the navigation commits)
// and whether it finished loading, so elfhub can tell where a step led once the tab settles.
function pingAnswer(activeTab, browserWindowFocused, userScriptsAllowed) {
  return {
    browserWindowFocused,
    url: activeTab && activeTab.url ? activeTab.url : "",
    pendingUrl: activeTab && activeTab.pendingUrl ? activeTab.pendingUrl : "",
    status: activeTab && activeTab.status ? activeTab.status : "",
    // Which tab: the user's turn at a secret field is pinned to the tab the outline was read in.
    tabId: activeTab && Number.isInteger(activeTab.id) ? activeTab.id : null,
    userScriptsAllowed,
  };
}

async function answerRequest(request, requestExpiry) {
  if (request.type === "ping") {
    const activeTab = await activeTabOfLastFocusedWindow();
    return pingAnswer(activeTab, await isBrowserWindowFocused(), areUserScriptsAllowed());
  }
  // The user's Reload button in elfhub: the extension reloads itself (its new files take effect) and reconnects.
  if (request.type === "reload") {
    setTimeout(() => chrome.runtime.reload(), 200);
    return { reloading: true };
  }
  // A kit command's page, in a tab of its own (in the background, or shown in a small window of its own when elfhub
  // asks; taking focus only when elfhub asks (takesFocus)); and closing that tab when the command is done.
  if (request.type === "openTab") {
    return await openKitTab(request);
  }
  if (request.type === "closeTab") {
    return await closeOpenedTab(Number(request.tabId));
  }
  // A page is read, scrolled or run in only while its browser window is the one the user is in, so nothing
  // can reach pages in the background while the user works in another app or a window this extension can't see.
  // The one exception: a tab this extension opened for a kit command (named by its id, which requestedTab checks),
  // so a command can run in the background without taking over the screen.
  const needsWindowInFront = request.type === "pageMap" || request.type === "scrollIntoView" || request.type === "runPageCode"
    || request.type === "pageOutline" || request.type === "numberedOutline" || request.type === "locate" || request.type === "fill"
    || request.type === "usersTurnState";
  const isInOwnBackgroundTab = (request.type === "runPageCode" || request.type === "pageOutline") && request.tabId !== undefined;
  if (needsWindowInFront && !isInOwnBackgroundTab && !(await isBrowserWindowFocused())) {
    throw new Error("browser window not in front");
  }
  if (request.type === "runPageCode") {
    return await runPageCode(request, requestExpiry);
  }
  // Reads the page's structure, which an Elf needs to write a kit's page code; with loadAll it first scrolls the page and
  // presses its Show more buttons.
  if (request.type === "pageOutline") {
    const chosenTab = await requestedTab(request);
    throwIfTheRequestExpired(requestExpiry);
    if (chosenTab && isReadableWebAddress(chosenTab.url) && typeof request.expectedHost === "string"
      && new URL(chosenTab.url).hostname.toLowerCase() !== request.expectedHost.toLowerCase()) {
      throw new Error("the tab in front is on another site now");
    }
    const withinSelector = typeof request.within === "string" ? request.within.slice(0, 500) : "";
    const outlineResult = await runInTab(chosenTab, readPageOutlineInPage, [withinSelector, request.loadAll === true], requestExpiry);
    if (outlineResult.notFound) {
      throw new Error("nothing on the page matches " + withinSelector);
    }
    return outlineResult;
  }
  if (request.type === "pageMap") {
    return await runInActiveTab(readPageMapInPage, []);
  }
  if (request.type === "numberedOutline" || request.type === "locate" || request.type === "fill" || request.type === "usersTurnState") {
    return await answerBrowserLaneRequest(request, requestExpiry);
  }
  if (request.type === "scrollIntoView") {
    if (typeof request.elementId !== "string" || request.elementId.length === 0) {
      throw new Error("element not found");
    }
    const scrollResult = await runInActiveTab(scrollElementIntoViewInPage, [request.elementId]);
    if (scrollResult.notFound) {
      throw new Error("element not found");
    }
    return scrollResult;
  }
  throw new Error("unknown request type");
}

async function handleRequest(port, request) {
  // Never lose the id: it is how elfhub matches the answer to its question.
  const requestIdentifier = request && request.id;
  let response;
  try {
    if (!request || typeof request !== "object") {
      throw new Error("bad request");
    }
    // Page code gets the command's own time; everything else is quick.
    let requestTimeoutMilliseconds = REQUEST_TIMEOUT_MILLISECONDS;
    if (request.type === "runPageCode") {
      requestTimeoutMilliseconds = pageCodeMilliseconds(request) + PAGE_CODE_INJECTION_MARGIN_MILLISECONDS
        + (request.loadWholePageFirst === true ? WHOLE_PAGE_LOAD_MILLISECONDS : 0);
    } else if (request.type === "pageOutline") {
      requestTimeoutMilliseconds = REQUEST_TIMEOUT_MILLISECONDS + (request.loadAll === true ? WHOLE_PAGE_LOAD_MILLISECONDS : 0);
    } else if (request.type === "openTab") {
      requestTimeoutMilliseconds = REQUEST_TIMEOUT_MILLISECONDS + BACKGROUND_TAB_LOAD_MILLISECONDS;
    }
    let timeoutIdentifier;
    // Set when the time runs out, so a page command or an outline still on its way never acts after elfhub was told it failed.
    const requestExpiry = { expired: false };
    const answerPromise = answerRequest(request, requestExpiry);
    const timeoutPromise = new Promise((_, reject) => {
      timeoutIdentifier = setTimeout(() => {
        requestExpiry.expired = true;
        // The tab may still open after elfhub stopped waiting; close it when it does.
        if (request.type === "openTab") closeTabOnceOpened(answerPromise);
        reject(new Error("timed out"));
      }, requestTimeoutMilliseconds);
    });
    try {
      const payload = await Promise.race([answerPromise, timeoutPromise]);
      response = { ...payload, id: requestIdentifier, ok: true };
    } finally {
      clearTimeout(timeoutIdentifier);
    }
  } catch (error) {
    response = { id: requestIdentifier, ok: false, error: String((error && error.message) || error).slice(0, 200) };
  }
  try {
    port.postMessage(response);
  } catch (error) {
    // The port closed while answering; onDisconnect handles the reconnect.
  }
}

// Listeners are registered synchronously at top level so a woken worker receives the event that woke it.
// connectToElfhub does nothing while a port is already open.
chrome.runtime.onStartup.addListener(connectToElfhub);
chrome.runtime.onInstalled.addListener(connectToElfhub);
chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === RECONNECT_ALARM_NAME) {
    connectToElfhub();
    closeStaleOpenedTabs();
  }
});
chrome.windows.onFocusChanged.addListener(connectToElfhubAfterBrowserEvent);
chrome.tabs.onActivated.addListener(connectToElfhubAfterBrowserEvent);
chrome.tabs.onRemoved.addListener((tabIdentifier) => {
  forgetVisibilityHelperIn(tabIdentifier);
  forgetOpenedTab(tabIdentifier);
});
chrome.webNavigation.onCommitted.addListener((details) => {
  addVisibilityHelperAtCommit(details);
}, { url: [{ schemes: ["http", "https"] }] });
chrome.alarms.get(RECONNECT_ALARM_NAME).then((existingAlarm) => {
  if (!existingAlarm) {
    chrome.alarms.create(RECONNECT_ALARM_NAME, { periodInMinutes: RECONNECT_ALARM_PERIOD_MINUTES });
  }
});
setTimeout(connectToElfhubAtStart, START_CONNECT_DELAY_MILLISECONDS);
