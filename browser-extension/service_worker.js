// elfhub browser extension: service worker.
// Talks only to elfhub's native messaging host. It reads the page in front and scrolls an element
// into view; on its own it never clicks, types, submits, navigates or makes network requests.
// The one thing that changes a page is a kit's page command: code elfhub checked and sends with
// "runPageCode", run once in the tab in front (on the site elfhub names) through chrome.userScripts,
// in a world of its own. Its result never carries what a password field holds.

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

// A kit's page command (runPageCode). Its own world keeps it apart from the page's scripts and from
// page_map.js; its policy allows no eval and (where Chrome applies it) no requests.
const PAGE_CODE_WORLD_ID = "elfhub-kit-commands";
const PAGE_CODE_WORLD_POLICY = "script-src 'self'; object-src 'none'; connect-src 'none'";
const PAGE_CODE_MAXIMUM_CHARACTERS = 200000;
const PAGE_CODE_MAXIMUM_RESULT_CHARACTERS = 64000;
const PAGE_CODE_MAXIMUM_MILLISECONDS = 300000;
// Room for the injection itself, on top of the command's own time.
const PAGE_CODE_INJECTION_MARGIN_MILLISECONDS = 2000;
// Shorter text in a password field is never looked for in a result (it would match ordinary words).
const PASSWORD_VALUE_MINIMUM_LENGTH = 4;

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

// Page Map: injects page_map.js (once per page load it defines functions in the extension's isolated
// world on globalThis), then calls one of them with a second executeScript. Main frame only.
async function runInActiveTab(functionToCall, functionArguments) {
  const activeTab = await activeTabOfLastFocusedWindow();
  if (!activeTab || activeTab.id === undefined) {
    throw new Error("no active tab");
  }
  if (!isReadableWebAddress(activeTab.url)) {
    throw new Error("this page cannot be read (only http and https pages)");
  }
  const target = { tabId: activeTab.id, allFrames: false };
  await chrome.scripting.executeScript({ target, files: ["page_map.js"] });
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

function readPageOutlineInPage(withinSelector) {
  return globalThis.elfhubReadPageOutline(withinSelector);
}

// Runs inside the page (the extension's isolated world, not the command's): what password and
// one-time-code fields hold now, so a command's result can be checked for it.
function readPasswordFieldValuesInPage(minimumLength) {
  const secretAutocompletePattern = /cc-|one-time-code|current-password|new-password/i;
  const values = [];
  const visit = (rootNode) => {
    for (const element of rootNode.querySelectorAll("*")) {
      if (element.shadowRoot) visit(element.shadowRoot);
      if (values.length >= 50) return;
      const tagName = element.tagName.toLowerCase();
      if (tagName !== "input" && tagName !== "textarea") continue;
      const isPassword = (tagName === "input" && (element.getAttribute("type") || "").toLowerCase() === "password")
        || secretAutocompletePattern.test(element.getAttribute("autocomplete") || "");
      if (isPassword && typeof element.value === "string" && element.value.length >= minimumLength) {
        values.push(element.value);
      }
    }
  };
  visit(document);
  return values;
}

async function passwordFieldValues(target) {
  try {
    const injectionResults = await chrome.scripting.executeScript({
      target,
      func: readPasswordFieldValuesInPage,
      args: [PASSWORD_VALUE_MINIMUM_LENGTH],
    });
    return injectionResults && injectionResults[0] && Array.isArray(injectionResults[0].result) ? injectionResults[0].result : [];
  } catch (error) {
    return [];
  }
}

function pageCodeMilliseconds(request) {
  const requestedMilliseconds = Number(request.timeoutMilliseconds);
  if (!Number.isFinite(requestedMilliseconds) || requestedMilliseconds <= 0) {
    return 60000;
  }
  return Math.min(requestedMilliseconds, PAGE_CODE_MAXIMUM_MILLISECONDS);
}

// The command's code inside a function that hands it `elfhub` (its inputs and a few waits that keep
// to its time) and returns its result as JSON text, or why it failed.
function wrappedPageCode(code, inputs, timeoutMilliseconds) {
  return `(async () => {
  const stringify = JSON.stringify;
  const deadline = Date.now() + ${timeoutMilliseconds};
  const outOfTime = () => new Error("out of time");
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
    text: (element) => (element ? (element.innerText || element.textContent || "") : "").replace(/\s+/g, " ").trim(),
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
    const value = await (async (elfhub) => {
${code}
    })(elfhub);
    return { ok: true, json: stringify(value === undefined ? null : value) };
  } catch (error) {
    return { ok: false, error: String((error && error.message) || error).slice(0, 300) };
  }
})()`;
}

async function runPageCode(request) {
  if (typeof request.code !== "string" || request.code.length === 0 || request.code.length > PAGE_CODE_MAXIMUM_CHARACTERS) {
    throw new Error("no page code, or more than this extension runs");
  }
  if (typeof request.expectedHost !== "string" || request.expectedHost.length === 0) {
    throw new Error("no site given");
  }
  const inputs = {};
  for (const [inputName, inputValue] of Object.entries(request.inputs || {})) {
    if (typeof inputValue === "string") inputs[inputName] = inputValue;
  }
  if (!areUserScriptsAllowed()) {
    throw new Error("user scripts are off");
  }
  const activeTab = await activeTabOfLastFocusedWindow();
  if (!activeTab || activeTab.id === undefined || !isReadableWebAddress(activeTab.url)) {
    throw new Error("the tab in front isn't a web page");
  }
  // elfhub chose the site from the tab it saw; the tab must still be on it.
  if (new URL(activeTab.url).hostname.toLowerCase() !== request.expectedHost.toLowerCase()) {
    throw new Error("the tab in front is on another site now");
  }
  const target = { tabId: activeTab.id, allFrames: false };
  const passwordValuesBefore = await passwordFieldValues(target);
  await chrome.userScripts.configureWorld({
    worldId: PAGE_CODE_WORLD_ID,
    csp: PAGE_CODE_WORLD_POLICY,
    messaging: false,
  });
  const injectionResults = await chrome.userScripts.execute({
    target,
    worldId: PAGE_CODE_WORLD_ID,
    js: [{ code: wrappedPageCode(request.code, inputs, pageCodeMilliseconds(request)) }],
  });
  const injectionResult = injectionResults && injectionResults[0];
  if (!injectionResult) {
    throw new Error("the page returned nothing");
  }
  if (injectionResult.error) {
    throw new Error("the page code failed: " + String(injectionResult.error));
  }
  const codeOutcome = injectionResult.result;
  if (!codeOutcome || typeof codeOutcome !== "object") {
    throw new Error("the page code returned nothing (it may have a syntax error)");
  }
  if (codeOutcome.ok !== true) {
    throw new Error("the page code failed: " + String(codeOutcome.error || "no reason given"));
  }
  const resultJSON = typeof codeOutcome.json === "string" ? codeOutcome.json : "null";
  if (resultJSON.length > PAGE_CODE_MAXIMUM_RESULT_CHARACTERS) {
    throw new Error("its result is longer than " + PAGE_CODE_MAXIMUM_RESULT_CHARACTERS + " characters");
  }
  // The code may have filled a password field in; what any of them held before or holds now never leaves.
  const passwordValuesAfter = await passwordFieldValues(target);
  for (const passwordValue of passwordValuesBefore.concat(passwordValuesAfter)) {
    if (resultJSON.includes(passwordValue) || resultJSON.includes(JSON.stringify(passwordValue).slice(1, -1))) {
      throw new Error("its result held what's in a password field, so it was dropped");
    }
  }
  const tabAfterRun = await chrome.tabs.get(activeTab.id).catch(() => null);
  return { resultJSON, url: tabAfterRun && tabAfterRun.url ? tabAfterRun.url : activeTab.url };
}

async function answerRequest(request) {
  if (request.type === "ping") {
    const activeTab = await activeTabOfLastFocusedWindow();
    return {
      browserWindowFocused: await isBrowserWindowFocused(),
      url: activeTab && activeTab.url ? activeTab.url : "",
      userScriptsAllowed: areUserScriptsAllowed(),
    };
  }
  // A page is read, scrolled or run in only while its browser window is the one the user is in, so nothing
  // can reach pages in the background while the user works in another app or a window this extension can't see.
  const needsWindowInFront = request.type === "pageMap" || request.type === "scrollIntoView" || request.type === "runPageCode"
    || request.type === "pageOutline";
  if (needsWindowInFront && !(await isBrowserWindowFocused())) {
    throw new Error("browser window not in front");
  }
  if (request.type === "runPageCode") {
    return await runPageCode(request);
  }
  // Read only, like pageMap: the structure an Elf needs to write a kit's page code.
  if (request.type === "pageOutline") {
    const activeTab = await activeTabOfLastFocusedWindow();
    if (activeTab && isReadableWebAddress(activeTab.url) && typeof request.expectedHost === "string"
      && new URL(activeTab.url).hostname.toLowerCase() !== request.expectedHost.toLowerCase()) {
      throw new Error("the tab in front is on another site now");
    }
    const withinSelector = typeof request.within === "string" ? request.within.slice(0, 500) : "";
    const outlineResult = await runInActiveTab(readPageOutlineInPage, [withinSelector]);
    if (outlineResult.notFound) {
      throw new Error("nothing on the page matches " + withinSelector);
    }
    return outlineResult;
  }
  if (request.type === "pageMap") {
    return await runInActiveTab(readPageMapInPage, []);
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
    const requestTimeoutMilliseconds = request.type === "runPageCode"
      ? pageCodeMilliseconds(request) + PAGE_CODE_INJECTION_MARGIN_MILLISECONDS
      : REQUEST_TIMEOUT_MILLISECONDS;
    let timeoutIdentifier;
    const timeoutPromise = new Promise((_, reject) => {
      timeoutIdentifier = setTimeout(() => reject(new Error("timed out")), requestTimeoutMilliseconds);
    });
    try {
      const payload = await Promise.race([answerRequest(request), timeoutPromise]);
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
  }
});
chrome.windows.onFocusChanged.addListener(connectToElfhubAfterBrowserEvent);
chrome.tabs.onActivated.addListener(connectToElfhubAfterBrowserEvent);
chrome.alarms.get(RECONNECT_ALARM_NAME).then((existingAlarm) => {
  if (!existingAlarm) {
    chrome.alarms.create(RECONNECT_ALARM_NAME, { periodInMinutes: RECONNECT_ALARM_PERIOD_MINUTES });
  }
});
connectToElfhub();
