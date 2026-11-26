// elfhub browser extension: service worker.
// Talks only to elfhub's native messaging host. It reads the page in front and scrolls an element
// into view; it never clicks, types, submits, navigates or makes network requests.

const NATIVE_HOST_NAME = "com.elfhub.browser_bridge";
const REQUEST_TIMEOUT_MILLISECONDS = 5000;
// Waits before each reconnect attempt; the last value repeats forever.
const RECONNECT_DELAYS_MILLISECONDS = [1000, 2000, 5000, 30000];

let nativePort = null;
let reconnectAttemptCount = 0;
let reconnectTimerIdentifier = null;

function connectToElfhub() {
  if (nativePort) {
    return;
  }
  let newPort;
  try {
    newPort = chrome.runtime.connectNative(NATIVE_HOST_NAME);
  } catch (error) {
    scheduleReconnect();
    return;
  }
  nativePort = newPort;
  newPort.onMessage.addListener((request) => handleRequest(newPort, request));
  newPort.onDisconnect.addListener(() => {
    // Reading lastError marks it as handled (elfhub not installed or not running is normal).
    void chrome.runtime.lastError;
    if (nativePort === newPort) {
      nativePort = null;
    }
    scheduleReconnect();
  });
  sendHello(newPort);
}

function scheduleReconnect() {
  // setTimeout rather than chrome.alarms: no extra permission. While a port is open the worker
  // stays alive; while elfhub is not running a worker that is stopped is restarted by the browser's
  // next startup/install event or the next time it wakes, which is acceptable for a bridge.
  if (reconnectTimerIdentifier !== null) {
    return;
  }
  const delayIndex = Math.min(reconnectAttemptCount, RECONNECT_DELAYS_MILLISECONDS.length - 1);
  const delayMilliseconds = RECONNECT_DELAYS_MILLISECONDS[delayIndex];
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
    // A hello that went through means the connection works: start the backoff over.
    reconnectAttemptCount = 0;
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

chrome.runtime.onStartup.addListener(connectToElfhub);
chrome.runtime.onInstalled.addListener(connectToElfhub);
connectToElfhub();
