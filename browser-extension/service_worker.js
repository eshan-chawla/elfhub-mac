// elfhub browser extension: service worker.
// Talks only to elfhub's native messaging host. It reads the page in front and scrolls an element
// into view; it never clicks, types, submits, navigates or makes network requests.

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

async function sendHello(port) {
  const browserWindowFocused = await isBrowserWindowFocused();
  try {
    port.postMessage({
      type: "hello",
      extensionVersion: chrome.runtime.getManifest().version,
      browserWindowFocused,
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

async function answerRequest(request) {
  if (request.type === "ping") {
    const activeTab = await activeTabOfLastFocusedWindow();
    return {
      browserWindowFocused: await isBrowserWindowFocused(),
      url: activeTab && activeTab.url ? activeTab.url : "",
    };
  }
  // A page is read or scrolled only while its browser window is the one the user is in, so nothing can
  // read pages in the background while the user works in another app or a window this extension can't see.
  if ((request.type === "pageMap" || request.type === "scrollIntoView") && !(await isBrowserWindowFocused())) {
    throw new Error("browser window not in front");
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
    let timeoutIdentifier;
    const timeoutPromise = new Promise((_, reject) => {
      timeoutIdentifier = setTimeout(() => reject(new Error("timed out")), REQUEST_TIMEOUT_MILLISECONDS);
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
