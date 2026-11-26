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
  "version": "1.0.0",
  "minimum_chrome_version": "116",
  "key": "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA10Oj4qiSCokMdaY/6DJ/gCGVUBHXlU/vsiiaNxyZcz/hItw0r3QS90zuRpVyyMtqP0ZPkCehbe2WeSnUAyoV6L/YXDmN22QmZdhwFeIvvrdhzf35qE5fDrPdwqrUPyGJGA6fO16TsORgoyUHTcWlJAr58rHd1sF1p61b2R4MRPrQulfKTY5bMCbl6gg0Ktsi6jwSYiCu1Ak+62bgVJ9WS6HguIKJBafZ6cF4cghG3LawAfYeLGT3dcLKalHgPkXuKS3lJ7dQZmp+DFtEypq0WSiSsXetbuqQqJ02q1U5EWdq8/9gzogx6rcHJB9zdPohr+m07R9mVHd87Fv32Jd2EQIDAQAB",
  "permissions": ["nativeMessaging", "scripting", "tabs"],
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

  const SECRET_AUTOCOMPLETE_PATTERN = /cc-|one-time-code|current-password|new-password/i;

  function collapseWhitespace(text) {
    return (text || "").replace(/\s+/g, " ").trim();
  }

  function shortened(text, maximumLength) {
    return collapseWhitespace(text).slice(0, maximumLength);
  }

  // Every element in document order, descending into open shadow roots.
  function collectElementsMatching(rootNode, selector, collectedElements) {
    for (const matchingElement of rootNode.querySelectorAll(selector)) {
      collectedElements.push(matchingElement);
    }
    return collectedElements;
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

  function isPasswordLike(element) {
    if (element.tagName.toLowerCase() !== "input") {
      return false;
    }
    const inputType = (element.getAttribute("type") || "").toLowerCase();
    return inputType === "password" || SECRET_AUTOCOMPLETE_PATTERN.test(element.getAttribute("autocomplete") || "");
  }

  function absoluteWebAddress(element) {
    const rawAddress = element.getAttribute("href");
    if (!rawAddress) {
      return undefined;
    }
    try {
      const resolvedAddress = new URL(rawAddress, document.baseURI);
      return resolvedAddress.protocol === "http:" || resolvedAddress.protocol === "https:" ? resolvedAddress.href : undefined;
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

  let nextIdentifierNumber = 1;

  // This file runs again on every read, so the counter restarts: continue after the highest id the
  // page already carries, so a new id never collides with one handed out earlier.
  function continueCounterAfterExistingIdentifiers() {
    for (const rootNode of collectAllRoots(document, [])) {
      for (const element of rootNode.querySelectorAll("[" + ELEMENT_ID_ATTRIBUTE + "]")) {
        const identifierNumber = Number((element.getAttribute(ELEMENT_ID_ATTRIBUTE) || "").replace(/^e/, ""));
        if (identifierNumber >= nextIdentifierNumber) nextIdentifierNumber = identifierNumber + 1;
      }
    }
  }

  // Reuses an id this page already carries so ids survive re-reads.
  function identifierFor(element) {
    const existingIdentifier = element.getAttribute(ELEMENT_ID_ATTRIBUTE);
    if (existingIdentifier) {
      return existingIdentifier;
    }
    const newIdentifier = "e" + nextIdentifierNumber;
    nextIdentifierNumber += 1;
    element.setAttribute(ELEMENT_ID_ATTRIBUTE, newIdentifier);
    return newIdentifier;
  }

  function elementWithIdentifier(identifier) {
    const selector = "[" + ELEMENT_ID_ATTRIBUTE + "=" + JSON.stringify(identifier) + "]";
    for (const rootNode of collectAllRoots(document, [])) {
      const matchingElement = rootNode.querySelector(selector);
      if (matchingElement) {
        return matchingElement;
      }
    }
    return null;
  }

  function rectangleOf(element) {
    const rectangle = element.getBoundingClientRect();
    return { x: rectangle.x, y: rectangle.y, width: rectangle.width, height: rectangle.height };
  }

  function qualifiesAsInteractive(element, name) {
    if (element.matches("[onclick], [tabindex]") && !element.matches(
      "a[href], button, input, select, textarea, summary, [role], [contenteditable]")) {
      // Only counted when it has a name and a non-negative tabindex (or an onclick).
      const hasOnclick = element.hasAttribute("onclick");
      const tabIndexValue = element.hasAttribute("tabindex") ? Number(element.getAttribute("tabindex")) : -1;
      return name !== "" && (hasOnclick || tabIndexValue >= 0);
    }
    return true;
  }

  function describe(element) {
    const name = accessibleName(element);
    if (!qualifiesAsInteractive(element, name)) {
      return null;
    }
    const description = { id: identifierFor(element), role: roleOf(element), name };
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
    let truncated = false;
    for (const rootNode of collectAllRoots(document, [])) {
      for (const element of collectElementsMatching(rootNode, INTERACTIVE_SELECTOR, [])) {
        if (!isVisible(element)) continue;
        const description = describe(element);
        if (!description) continue;
        if (elements.length >= MAXIMUM_ELEMENT_COUNT) {
          truncated = true;
          break;
        }
        elements.push(description);
      }
      if (truncated) break;
    }
    const wholeText = collapseWhitespace(document.body ? document.body.innerText : "");
    if (wholeText.length > MAXIMUM_TEXT_LENGTH) truncated = true;
    return {
      url: location.href,
      title: document.title,
      viewport: { width: window.innerWidth, height: window.innerHeight },
      devicePixelRatio: window.devicePixelRatio,
      elements,
      headings: readHeadings(),
      text: wholeText.slice(0, MAXIMUM_TEXT_LENGTH),
      truncated,
    };
  }

  function scrollElementIntoView(elementId) {
    const element = elementWithIdentifier(elementId);
    if (!element) {
      return { notFound: true };
    }
    element.scrollIntoView({ block: "center", inline: "nearest", behavior: "instant" });
    const rectangle = rectangleOf(element);
    const centreX = rectangle.x + rectangle.width / 2;
    const centreY = rectangle.y + rectangle.height / 2;
    const elementAtCentre = document.elementFromPoint(centreX, centreY);
    const isOnTop = !!elementAtCentre && (elementAtCentre === element || element.contains(elementAtCentre));
    return { rect: rectangle, isOnTop };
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

"""#,
    ]
}
