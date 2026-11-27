//
//  BrowserExtensionFiles.swift
//  elfhub
//
//  The browser extension's files as text, so Setup can write them to a folder the user loads
//  unpacked. browser-extension/ holds the same files for developers; BrowserExtensionFilesTests
//  keeps both copies identical. The manifest's "key" pins the extension ID, which the native
//  messaging host manifest must list as an allowed origin.
//

import Foundation

enum BrowserExtensionFiles {

    /// What Chrome derives from the manifest's "key" (checked by the tests).
    static let extensionIdentifier = "plodpfgepjbibmcooefaapibpclenkdl"

    /// File name to exact file contents.
    static let files: [String: String] = [
        "manifest.json": #"""
{
  "manifest_version": 3,
  "name": "elfhub",
  "description": "Lets elfhub read the page in front for screen work. It never clicks, types or sends anything.",
  "version": "1.1.0",
  "minimum_chrome_version": "116",
  "key": "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA10Oj4qiSCokMdaY/6DJ/gCGVUBHXlU/vsiiaNxyZcz/hItw0r3QS90zuRpVyyMtqP0ZPkCehbe2WeSnUAyoV6L/YXDmN22QmZdhwFeIvvrdhzf35qE5fDrPdwqrUPyGJGA6fO16TsORgoyUHTcWlJAr58rHd1sF1p61b2R4MRPrQulfKTY5bMCbl6gg0Ktsi6jwSYiCu1Ak+62bgVJ9WS6HguIKJBafZ6cF4cghG3LawAfYeLGT3dcLKalHgPkXuKS3lJ7dQZmp+DFtEypq0WSiSsXetbuqQqJ02q1U5EWdq8/9gzogx6rcHJB9zdPohr+m07R9mVHd87Fv32Jd2EQIDAQAB",
  "permissions": ["alarms", "nativeMessaging", "scripting", "tabs"],
  "host_permissions": ["<all_urls>"],
  "background": {
    "service_worker": "service_worker.js"
  }
}

"""#,
        "page_map.js": #"""
// elfhub browser extension: page map. Injected into the page in front (isolated world).
// Read only. The one write it makes is a data-elfhub-id attribute so ids survive re-reads.
// It never clicks, types, submits, dispatches events or makes network requests.
(() => {
  const MAXIMUM_ELEMENT_COUNT = 1000;
  const MAXIMUM_HEADING_COUNT = 40;
  const MAXIMUM_TEXT_LENGTH = 20000;
  const MAXIMUM_NAME_LENGTH = 200;
  const MAXIMUM_VALUE_LENGTH = 200;
  const ELEMENT_ID_ATTRIBUTE = "data-elfhub-id";

  const INTERACTIVE_SELECTOR = [
    "a[href]", "button", "input:not([type=hidden])", "select", "textarea", "summary",
    "[role=button]", "[role=link]", "[role=checkbox]", "[role=radio]", "[role=tab]", "[role=menuitem]",
    "[role=switch]", "[role=combobox]", "[role=textbox]", "[role=searchbox]", "[role=option]",
    "[contenteditable=true]", "[contenteditable='']", "[onclick]", "[tabindex]",
  ].join(",");

  // Roles that make an element a control. Any other explicit role (presentation, dialog, main, menu,
  // listbox, ...) does not, even though the element may match a selector above.
  const INTERACTIVE_ROLES = [
    "button", "link", "checkbox", "radio", "tab", "menuitem", "switch", "combobox", "textbox", "searchbox", "option",
  ];
  const NATIVE_CONTROL_SELECTOR = "a[href], button, input, select, textarea, summary";
  const MAXIMUM_ADDRESS_LENGTH = 2000;

  const SECRET_AUTOCOMPLETE_PATTERN = /cc-|one-time-code|current-password|new-password/i;
  // Ids this file hands out; anything else found in the attribute (the page may set its own) is replaced.
  const ELEMENT_ID_PATTERN = /^e\d{1,7}$/;

  function collapseWhitespace(text) {
    return (text || "").replace(/\s+/g, " ").trim();
  }

  function shortened(text, maximumLength) {
    return collapseWhitespace(text).slice(0, maximumLength);
  }

  // Every element matching the selector in document order, each open shadow root's elements right where its
  // host sits (after the host, before the host's next sibling), as a reader sees the page. A generator, so the
  // walk stops as soon as enough elements are listed.
  function* elementsMatchingInDocumentOrder(rootNode, selector) {
    for (const element of rootNode.querySelectorAll("*")) {
      if (element.matches(selector)) {
        yield element;
      }
      if (element.shadowRoot) {
        yield* elementsMatchingInDocumentOrder(element.shadowRoot, selector);
      }
    }
  }

  function collectAllRoots(rootNode, roots) {
    roots.push(rootNode);
    for (const element of rootNode.querySelectorAll("*")) {
      if (element.shadowRoot) {
        collectAllRoots(element.shadowRoot, roots);
      }
    }
    return roots;
  }

  function isHiddenByAncestors(element) {
    for (let ancestor = element; ancestor; ancestor = ancestor.parentElement || (ancestor.getRootNode().host || null)) {
      if (ancestor.getAttribute("aria-hidden") === "true" || ancestor.hasAttribute("inert")) {
        return true;
      }
    }
    return false;
  }

  function isVisible(element) {
    const rectangle = element.getBoundingClientRect();
    if (rectangle.width <= 0 || rectangle.height <= 0) {
      return false;
    }
    const style = getComputedStyle(element);
    if (style.display === "none" || style.visibility === "hidden") {
      return false;
    }
    return !isHiddenByAncestors(element);
  }

  function textOfElementsReferencedBy(element, attributeName) {
    const referencedIdentifiers = (element.getAttribute(attributeName) || "").split(/\s+/).filter(Boolean);
    const rootNode = element.getRootNode();
    const texts = [];
    for (const referencedIdentifier of referencedIdentifiers) {
      const referencedElement = rootNode.getElementById
        ? rootNode.getElementById(referencedIdentifier)
        : document.getElementById(referencedIdentifier);
      if (referencedElement) {
        texts.push(referencedElement.innerText || referencedElement.textContent || "");
      }
    }
    return collapseWhitespace(texts.join(" "));
  }

  function labelText(element) {
    if (element.labels && element.labels.length > 0) {
      return collapseWhitespace(Array.from(element.labels).map((label) => label.innerText || label.textContent).join(" "));
    }
    return "";
  }

  function accessibleName(element) {
    const ariaLabel = shortened(element.getAttribute("aria-label"), MAXIMUM_NAME_LENGTH);
    if (ariaLabel) {
      return ariaLabel;
    }
    const labelledByText = textOfElementsReferencedBy(element, "aria-labelledby");
    if (labelledByText) {
      return labelledByText.slice(0, MAXIMUM_NAME_LENGTH);
    }
    const associatedLabelText = labelText(element);
    if (associatedLabelText) {
      return associatedLabelText.slice(0, MAXIMUM_NAME_LENGTH);
    }
    const fallbackAttributeText =
      element.getAttribute("alt") || element.getAttribute("title") || element.getAttribute("placeholder");
    if (collapseWhitespace(fallbackAttributeText)) {
      return shortened(fallbackAttributeText, MAXIMUM_NAME_LENGTH);
    }
    // A field the page masks hides its text on purpose, so its text is never used as its name.
    if (isMaskedByStyle(element)) {
      return "";
    }
    const tagName = element.tagName.toLowerCase();
    if (tagName === "input" && ["button", "submit", "reset"].includes(element.type) && element.value) {
      return shortened(element.value, MAXIMUM_NAME_LENGTH);
    }
    return shortened(element.innerText || element.textContent, MAXIMUM_NAME_LENGTH);
  }

  function roleOf(element) {
    const explicitRole = (element.getAttribute("role") || "").split(/\s+/)[0].toLowerCase();
    if (explicitRole) {
      return explicitRole;
    }
    const tagName = element.tagName.toLowerCase();
    if (tagName === "a") return "link";
    if (tagName === "button" || tagName === "summary") return "button";
    if (tagName === "select") return "combobox";
    if (tagName === "textarea") return "textbox";
    if (tagName === "input") {
      const inputType = (element.getAttribute("type") || "text").toLowerCase();
      if (inputType === "checkbox") return "checkbox";
      if (inputType === "radio") return "radio";
      if (inputType === "search") return "searchbox";
      if (["button", "submit", "reset", "image"].includes(inputType)) return "button";
      if (inputType === "range") return "slider";
      return "textbox";
    }
    if (element.isContentEditable) return "textbox";
    return "button";
  }

  // Masked by CSS (-webkit-text-security) counts as a password too: the page hides it on purpose.
  function isMaskedByStyle(element) {
    const textSecurity = getComputedStyle(element).getPropertyValue("-webkit-text-security");
    return textSecurity !== "" && textSecurity !== "none";
  }

  function isPasswordLike(element) {
    const tagName = element.tagName.toLowerCase();
    const isFormControl = tagName === "input" || tagName === "textarea" || tagName === "select";
    if (isFormControl) {
      const inputType = (element.getAttribute("type") || "").toLowerCase();
      if (tagName === "input" && inputType === "password") return true;
      if (SECRET_AUTOCOMPLETE_PATTERN.test(element.getAttribute("autocomplete") || "")) return true;
    }
    return isMaskedByStyle(element);
  }

  function absoluteWebAddress(element) {
    const rawAddress = element.getAttribute("href");
    if (!rawAddress) {
      return undefined;
    }
    try {
      const resolvedAddress = new URL(rawAddress, document.baseURI);
      return resolvedAddress.protocol === "http:" || resolvedAddress.protocol === "https:"
        ? resolvedAddress.href.slice(0, MAXIMUM_ADDRESS_LENGTH)
        : undefined;
    } catch (error) {
      return undefined;
    }
  }

  function currentValue(element) {
    const tagName = element.tagName.toLowerCase();
    if (tagName === "select") {
      const selectedOption = element.selectedOptions && element.selectedOptions[0];
      return selectedOption ? shortened(selectedOption.text, MAXIMUM_VALUE_LENGTH) : "";
    }
    if (tagName === "textarea") {
      return shortened(element.value, MAXIMUM_VALUE_LENGTH);
    }
    if (tagName === "input") {
      const inputType = (element.getAttribute("type") || "text").toLowerCase();
      if (["checkbox", "radio", "button", "submit", "reset", "image", "file"].includes(inputType)) {
        return undefined;
      }
      return shortened(element.value, MAXIMUM_VALUE_LENGTH);
    }
    return undefined;
  }

  // The counter lives on the isolated world's globalThis because this file runs again on every read.
  // It also continues after the highest id the page already carries (valid ids only), so a new id
  // never collides with one handed out earlier.
  function continueCounterAfterExistingIdentifiers() {
    let nextNumber = globalThis.elfhubNextIdentifierNumber || 1;
    for (const rootNode of collectAllRoots(document, [])) {
      for (const element of rootNode.querySelectorAll("[" + ELEMENT_ID_ATTRIBUTE + "]")) {
        const existingIdentifier = element.getAttribute(ELEMENT_ID_ATTRIBUTE) || "";
        if (!ELEMENT_ID_PATTERN.test(existingIdentifier)) continue;
        const identifierNumber = Number(existingIdentifier.slice(1));
        if (identifierNumber >= nextNumber) nextNumber = identifierNumber + 1;
      }
    }
    globalThis.elfhubNextIdentifierNumber = nextNumber;
  }

  // Reuses a valid id this page already carries so ids survive re-reads. An id the page made up, or one
  // already given to another element in this read, gets a fresh id.
  function identifierFor(element, identifiersGivenInThisRead) {
    const existingIdentifier = element.getAttribute(ELEMENT_ID_ATTRIBUTE) || "";
    if (ELEMENT_ID_PATTERN.test(existingIdentifier) && !identifiersGivenInThisRead.has(existingIdentifier)) {
      identifiersGivenInThisRead.add(existingIdentifier);
      return existingIdentifier;
    }
    const newIdentifier = "e" + globalThis.elfhubNextIdentifierNumber;
    globalThis.elfhubNextIdentifierNumber += 1;
    element.setAttribute(ELEMENT_ID_ATTRIBUTE, newIdentifier);
    identifiersGivenInThisRead.add(newIdentifier);
    return newIdentifier;
  }

  // The one element carrying this id, or null when none or several do (a page can copy the attribute, and
  // guessing which copy is meant could click the wrong control).
  function elementWithIdentifier(identifier) {
    const selector = "[" + ELEMENT_ID_ATTRIBUTE + "=" + JSON.stringify(identifier) + "]";
    const matchingElements = [];
    for (const rootNode of collectAllRoots(document, [])) {
      for (const matchingElement of rootNode.querySelectorAll(selector)) {
        matchingElements.push(matchingElement);
      }
    }
    return matchingElements.length === 1 ? matchingElements[0] : null;
  }

  // A random token for this document, kept in the isolated world, which lasts exactly as long as the document.
  // Ids restart on every page, so a page built from the same template gives the same control the same id;
  // the token tells elfhub the page is still the one it read. getRandomValues works on http pages too.
  function documentToken() {
    if (!globalThis.elfhubDocumentToken) {
      const randomBytes = crypto.getRandomValues(new Uint8Array(16));
      globalThis.elfhubDocumentToken = Array.from(randomBytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
    }
    return globalThis.elfhubDocumentToken;
  }

  function rectangleOf(element) {
    const rectangle = element.getBoundingClientRect();
    return { x: rectangle.x, y: rectangle.y, width: rectangle.width, height: rectangle.height };
  }

  function qualifiesAsInteractive(element, name) {
    const explicitRole = (element.getAttribute("role") || "").split(/\s+/)[0].toLowerCase();
    if (explicitRole === "presentation" || explicitRole === "none") {
      return false;
    }
    if (element.matches(NATIVE_CONTROL_SELECTOR) || INTERACTIVE_ROLES.includes(explicitRole)) {
      return true;
    }
    if (element.isContentEditable && element.getAttribute("contenteditable") !== "false") {
      return true;
    }
    // Anything else (a div with a click handler or a tab stop) counts only with a name and a real tab stop.
    const hasOnclick = element.hasAttribute("onclick");
    const hasTabStop = element.hasAttribute("tabindex") && Number(element.getAttribute("tabindex")) >= 0;
    return name !== "" && (hasOnclick || hasTabStop);
  }

  function describe(element, identifiersGivenInThisRead) {
    const name = accessibleName(element);
    if (!qualifiesAsInteractive(element, name)) {
      return null;
    }
    const description = {
      id: identifierFor(element, identifiersGivenInThisRead),
      role: roleOf(element),
      name,
      // elfhub's words for a control depend on it too (a <textarea> is a text area, a <select> a pop-up menu).
      tagName: element.tagName.toLowerCase(),
    };
    const address = element.tagName.toLowerCase() === "a" ? absoluteWebAddress(element) : undefined;
    if (address) description.href = address;
    if (isPasswordLike(element)) {
      description.isPassword = true;
    } else {
      const value = currentValue(element);
      if (value !== undefined) description.value = value;
    }
    if (element.type === "checkbox" || element.type === "radio") description.checked = element.checked === true;
    else if (element.getAttribute("aria-checked")) description.checked = element.getAttribute("aria-checked") === "true";
    if (element.disabled === true || element.getAttribute("aria-disabled") === "true") description.disabled = true;
    description.rect = rectangleOf(element);
    return description;
  }

  function readHeadings() {
    const headings = [];
    for (const rootNode of collectAllRoots(document, [])) {
      for (const heading of rootNode.querySelectorAll("h1,h2,h3,h4,h5,h6,[role=heading]")) {
        if (headings.length >= MAXIMUM_HEADING_COUNT) return headings;
        const headingText = shortened(heading.innerText || heading.textContent, MAXIMUM_NAME_LENGTH);
        if (headingText && isVisible(heading)) headings.push(headingText);
      }
    }
    return headings;
  }

  function readPageMap() {
    continueCounterAfterExistingIdentifiers();
    const elements = [];
    const identifiersGivenInThisRead = new Set();
    let truncated = false;
    for (const element of elementsMatchingInDocumentOrder(document, INTERACTIVE_SELECTOR)) {
      if (!isVisible(element)) continue;
      const description = describe(element, identifiersGivenInThisRead);
      if (!description) continue;
      if (elements.length >= MAXIMUM_ELEMENT_COUNT) {
        truncated = true;
        break;
      }
      elements.push(description);
    }
    const wholeText = collapseWhitespace(document.body ? document.body.innerText : "");
    if (wholeText.length > MAXIMUM_TEXT_LENGTH) truncated = true;
    return {
      url: location.href.slice(0, MAXIMUM_ADDRESS_LENGTH),
      title: document.title.slice(0, MAXIMUM_ADDRESS_LENGTH),
      viewport: { width: window.innerWidth, height: window.innerHeight },
      devicePixelRatio: window.devicePixelRatio,
      elements,
      headings: readHeadings(),
      text: wholeText.slice(0, MAXIMUM_TEXT_LENGTH),
      truncated,
      documentToken: documentToken(),
    };
  }

  // Whether the element's centre is inside the viewport and the element (or something inside it) is what a
  // click there would reach.
  function isOnTopAtItsCentre(element, rectangle) {
    const centreX = rectangle.x + rectangle.width / 2;
    const centreY = rectangle.y + rectangle.height / 2;
    if (centreX < 0 || centreY < 0 || centreX >= window.innerWidth || centreY >= window.innerHeight) {
      return false;
    }
    // Inside a shadow root document.elementFromPoint stops at the host, so ask the element's own root.
    const ownRoot = element.getRootNode();
    const hitTestRoot = ownRoot && typeof ownRoot.elementFromPoint === "function" ? ownRoot : document;
    const elementAtCentre = hitTestRoot.elementFromPoint(centreX, centreY);
    return !!elementAtCentre && (elementAtCentre === element || element.contains(elementAtCentre));
  }

  // Scrolls only an element that isn't already in view and on top, so the screenshot elfhub took still
  // matches the page. The role and name let elfhub check this is still the control it listed.
  function scrollElementIntoView(elementId) {
    const element = elementWithIdentifier(elementId);
    if (!element) {
      return { notFound: true };
    }
    let rectangle = rectangleOf(element);
    let isOnTop = isOnTopAtItsCentre(element, rectangle);
    let wasScrolled = false;
    if (!isOnTop) {
      element.scrollIntoView({ block: "center", inline: "nearest", behavior: "instant" });
      wasScrolled = true;
      rectangle = rectangleOf(element);
      isOnTop = isOnTopAtItsCentre(element, rectangle);
    }
    return {
      rect: rectangle,
      isOnTop,
      wasScrolled,
      role: roleOf(element),
      name: accessibleName(element),
      viewport: { width: window.innerWidth, height: window.innerHeight },
      documentToken: documentToken(),
    };
  }

  globalThis.elfhubReadPageMap = readPageMap;
  globalThis.elfhubScrollElementIntoView = scrollElementIntoView;
})();

"""#,
        "service_worker.js": #"""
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

"""#,
    ]
}
