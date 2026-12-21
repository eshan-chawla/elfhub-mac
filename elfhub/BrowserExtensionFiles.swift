//
//  BrowserExtensionFiles.swift
//  elfhub
//
//  The browser extension's files as text, so Setup can write them to a folder the user loads
//  unpacked. browser-extension/ holds the same files for developers; this file is written from
//  them by `swift scripts/extension/embed-browser-extension.swift` and never edited by hand
//  (BrowserExtensionFilesTests fails when the two differ). The manifest's "key" pins the
//  extension ID, which the native messaging host manifest must list as an allowed origin.
//

import Foundation

enum BrowserExtensionFiles {

    /// What Chrome derives from the manifest's "key" (checked by the tests).
    nonisolated static let extensionIdentifier = "plodpfgepjbibmcooefaapibpclenkdl"

    /// File name to exact file contents.
    static let files: [String: String] = [
        "kit-tab-visibility-helper.js": #"""
// elfhub browser extension: the visibility helper for a kit command's hidden tab.
// Fixed code shipped with the extension: it holds no kit code and makes no request. The service worker runs it in the page's
// own world, once in each document committed in the tab's top frame, and only in a tab the extension opened hidden for a kit
// command (in the background or in a minimized window of its own): never a tab of the user's, never a page shown in a small
// window of its own, never one in front. Chrome barely draws a tab out of sight, and many lists load more only while the page
// says it is visible or while their last item is seen; so here the page reads as visible (document.visibilityState is
// "visible", document.hidden is false), and while the tab is really out of sight, every element the page's own
// IntersectionObservers watch is reported to them as in view: when they start watching it, and every 500 ms after.
// It gives the page its own visibility and IntersectionObserver back, and stops every timer, as soon as the page is really on
// screen (the user went to the tab), or when the extension sends its stop event (the command ended and the tab was kept for
// the user). It leaves no mark of its own on the page's globals: what it knows stays in this closure.
(() => {
  const REPORT_INTERVAL_MILLISECONDS = 500;
  // The page event the extension sends, from its own world (which shares the page's document), when the kit command ended
  // and the tab was kept for the user.
  const STOP_EVENT_NAME = "elfhub-kit-tab-visibility-helper-stop";
  const documentPrototype = Document.prototype;
  const realVisibilityStateDescriptor = Object.getOwnPropertyDescriptor(documentPrototype, "visibilityState");
  const realHiddenDescriptor = Object.getOwnPropertyDescriptor(documentPrototype, "hidden");
  const realVisibilityStateGetter = (realVisibilityStateDescriptor || {}).get;
  // Whether the tab is really out of sight, read through Chrome's own getter, which the lines below hide from the page.
  const documentIsReallyHidden = () => {
    try {
      return typeof realVisibilityStateGetter === "function" && realVisibilityStateGetter.call(document) === "hidden";
    } catch (error) {
      return false;
    }
  };
  // False once the page has its own visibility and observers back; nothing then reports or starts a timer.
  let isHelping = true;
  Object.defineProperty(documentPrototype, "visibilityState", { configurable: true, enumerable: true, get() { return "visible"; } });
  Object.defineProperty(documentPrototype, "hidden", { configurable: true, enumerable: true, get() { return false; } });

  const RealIntersectionObserver = globalThis.IntersectionObserver;
  const pageHasIntersectionObserver = typeof RealIntersectionObserver === "function";
  // Taken now, so a page that replaces the timers later doesn't change when the reports come.
  const startTimeout = globalThis.setTimeout.bind(globalThis);
  const startInterval = globalThis.setInterval.bind(globalThis);
  const stopInterval = globalThis.clearInterval.bind(globalThis);
  const currentTime = () => (typeof performance !== "undefined" && typeof performance.now === "function" ? performance.now() : Date.now());
  // Watched elements are held weakly, so one the page let go of can be collected; where WeakRef is missing, strongly.
  const WeakReference = globalThis.WeakRef;
  const holdWeakly = (target) => (typeof WeakReference === "function" ? new WeakReference(target) : { deref: () => target });

  // What an IntersectionObserver hands its callback for an element fully in view.
  const entryInView = (target) => {
    let bounds = null;
    try {
      bounds = target.getBoundingClientRect();
    } catch (error) {
      bounds = null;
    }
    return {
      target,
      isIntersecting: true,
      intersectionRatio: 1,
      boundingClientRect: bounds,
      intersectionRect: bounds,
      rootBounds: null,
      time: currentTime(),
    };
  };

  // Each observer's callback, the elements it watches (weakly: `targetReferences` to go through them, `referenceByTarget`
  // to find one), and its 500 ms timer (null while it watches nothing).
  const watchStateByObserver = new WeakMap();
  // The watch states whose timer runs, so stopping can end them all.
  const watchStatesWithATimer = new Set();

  const stopReporting = (watchState) => {
    if (watchState.timer !== null) {
      stopInterval(watchState.timer);
      watchState.timer = null;
    }
    watchStatesWithATimer.delete(watchState);
  };

  // The elements still watched and still in the page; one taken out of the page, or already collected, is let go of.
  const watchedTargetsStillInThePage = (watchState) => {
    const targets = [];
    for (const targetReference of Array.from(watchState.targetReferences)) {
      const target = targetReference.deref();
      if (target === undefined || target.isConnected === false) {
        watchState.targetReferences.delete(targetReference);
        if (target !== undefined) watchState.referenceByTarget.delete(target);
        continue;
      }
      targets.push(target);
    }
    return targets;
  };

  const reportInView = (observer, targets) => {
    const watchState = watchStateByObserver.get(observer);
    if (!isHelping || !watchState || !documentIsReallyHidden()) return;
    const watchedTargets = targets.filter((target) => watchState.referenceByTarget.has(target) && target.isConnected !== false);
    if (watchedTargets.length === 0) return;
    try {
      watchState.callback.call(observer, watchedTargets.map(entryInView), observer);
    } catch (error) {
      // The page's own callback failed; the next report tries again.
    }
  };

  class IntersectionObserver extends (pageHasIntersectionObserver ? RealIntersectionObserver : Object) {
    constructor(callback, options) {
      super(callback, options);
      watchStateByObserver.set(this, { callback, targetReferences: new Set(), referenceByTarget: new WeakMap(), timer: null });
    }

    observe(target) {
      super.observe(target);
      const watchState = watchStateByObserver.get(this);
      if (!isHelping || !watchState) return;
      if (!watchState.referenceByTarget.has(target)) {
        const targetReference = holdWeakly(target);
        watchState.referenceByTarget.set(target, targetReference);
        watchState.targetReferences.add(targetReference);
      }
      // As a real observer does, the first report comes a moment after it starts watching.
      startTimeout(() => reportInView(this, [target]), 0);
      if (watchState.timer === null) {
        watchStatesWithATimer.add(watchState);
        watchState.timer = startInterval(() => {
          const targets = watchedTargetsStillInThePage(watchState);
          if (targets.length === 0) {
            stopReporting(watchState);
            return;
          }
          reportInView(this, targets);
        }, REPORT_INTERVAL_MILLISECONDS);
      }
    }

    unobserve(target) {
      super.unobserve(target);
      const watchState = watchStateByObserver.get(this);
      if (!watchState) return;
      const targetReference = watchState.referenceByTarget.get(target);
      if (targetReference !== undefined) {
        watchState.targetReferences.delete(targetReference);
        watchState.referenceByTarget.delete(target);
      }
      if (watchState.targetReferences.size === 0) stopReporting(watchState);
    }

    disconnect() {
      super.disconnect();
      const watchState = watchStateByObserver.get(this);
      if (!watchState) return;
      watchState.targetReferences.clear();
      watchState.referenceByTarget = new WeakMap();
      stopReporting(watchState);
    }
  }

  // Chrome's own getter back where it was (or the page's prototype without one, as it was).
  const restoreProperty = (propertyName, realDescriptor) => {
    if (realDescriptor) {
      Object.defineProperty(documentPrototype, propertyName, realDescriptor);
    } else {
      delete documentPrototype[propertyName];
    }
  };

  // The page gets its own visibility and IntersectionObserver back, every timer stops, and nothing of the helper listens
  // any more. Observers the page made meanwhile keep working as its own (they are Chrome's, underneath).
  const giveThePageItsOwnBack = () => {
    if (!isHelping) return;
    isHelping = false;
    restoreProperty("visibilityState", realVisibilityStateDescriptor);
    restoreProperty("hidden", realHiddenDescriptor);
    if (pageHasIntersectionObserver && globalThis.IntersectionObserver === IntersectionObserver) {
      globalThis.IntersectionObserver = RealIntersectionObserver;
    }
    for (const watchState of Array.from(watchStatesWithATimer)) stopReporting(watchState);
    document.removeEventListener("visibilitychange", stopOnceReallyOnScreen, true);
    document.removeEventListener(STOP_EVENT_NAME, giveThePageItsOwnBack, true);
  };
  // The user went to the tab: it is really on screen now.
  const stopOnceReallyOnScreen = () => {
    if (!documentIsReallyHidden()) giveThePageItsOwnBack();
  };
  document.addEventListener("visibilitychange", stopOnceReallyOnScreen, true);
  document.addEventListener(STOP_EVENT_NAME, giveThePageItsOwnBack, true);

  if (pageHasIntersectionObserver) globalThis.IntersectionObserver = IntersectionObserver;
})();

"""#,
        "manifest.json": #"""
{
  "manifest_version": 3,
  "name": "elfhub",
  "description": "Lets elfhub read the page in front for screen work, and run your kits' page commands on their sites, in tabs it opens out of your way.",
  "version": "1.14.0",
  "minimum_chrome_version": "116",
  "key": "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA10Oj4qiSCokMdaY/6DJ/gCGVUBHXlU/vsiiaNxyZcz/hItw0r3QS90zuRpVyyMtqP0ZPkCehbe2WeSnUAyoV6L/YXDmN22QmZdhwFeIvvrdhzf35qE5fDrPdwqrUPyGJGA6fO16TsORgoyUHTcWlJAr58rHd1sF1p61b2R4MRPrQulfKTY5bMCbl6gg0Ktsi6jwSYiCu1Ak+62bgVJ9WS6HguIKJBafZ6cF4cghG3LawAfYeLGT3dcLKalHgPkXuKS3lJ7dQZmp+DFtEypq0WSiSsXetbuqQqJ02q1U5EWdq8/9gzogx6rcHJB9zdPohr+m07R9mVHd87Fv32Jd2EQIDAQAB",
  "permissions": ["alarms", "nativeMessaging", "scripting", "storage", "tabGroups", "tabs", "userScripts", "webNavigation"],
  "host_permissions": ["<all_urls>"],
  "background": {
    "service_worker": "service_worker.js"
  }
}

"""#,
        "page_map.js": #"""
// elfhub browser extension: page map. Injected into the page in front (isolated world).
// It reads. It writes a data-elfhub-id attribute so ids survive re-reads, scrolls an element into view when asked, and,
// only while loading a whole page for elfhub, scrolls the page and presses its own "Show more", "Load more" and "View more"
// buttons (never a link). For elfhub's browser steps it numbers the page's controls, scrolls one into the middle of the view
// and fills a text field elfhub names by number (never a password, one-time-code or card field). It never types keys,
// submits or makes network requests.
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

  // The page's structure as an outline, for an Elf writing a kit's page code: one line per element with
  // what a CSS selector would use (tag#id.class), its role, labels and link, and its own text (never a
  // field's value). A wrapper with nothing of its own and one child is shown as that child; a run of
  // siblings alike is shown three times with how many more. Read only.
  const OUTLINE_MAXIMUM_LINES = 1500;
  const OUTLINE_MAXIMUM_CHARACTERS = 40000;
  const OUTLINE_TEXT_LENGTH = 80;
  const OUTLINE_MAXIMUM_DEPTH = 40;
  const OUTLINE_REPEATS_SHOWN = 3;
  const OUTLINE_SKIPPED_TAGS = new Set([
    "script", "style", "noscript", "template", "svg", "link", "meta", "iframe", "canvas", "br", "hr", "head",
  ]);
  const OUTLINE_ATTRIBUTES = [
    "role", "aria-label", "data-testid", "data-test-id", "data-control-name", "name", "type", "placeholder", "title", "alt",
  ];

  function outlineSelector(element) {
    let selector = element.tagName.toLowerCase();
    if (element.id && element.id.length <= 60) selector += "#" + CSS.escape(element.id);
    const classNames = Array.from(element.classList).filter((className) => className.length <= 40).slice(0, 3);
    for (const className of classNames) selector += "." + CSS.escape(className);
    return selector;
  }

  function outlineAttributes(element) {
    const parts = [];
    for (const attributeName of OUTLINE_ATTRIBUTES) {
      const attributeValue = collapseWhitespace(element.getAttribute(attributeName));
      if (attributeValue) parts.push(attributeName + "=" + JSON.stringify(attributeValue.slice(0, OUTLINE_TEXT_LENGTH)));
    }
    const address = element.tagName.toLowerCase() === "a" ? absoluteWebAddress(element) : undefined;
    if (address) {
      const linkedAddress = new URL(address);
      const shownAddress = linkedAddress.origin === location.origin ? linkedAddress.pathname : linkedAddress.origin + linkedAddress.pathname;
      parts.push("href=" + JSON.stringify(shownAddress.slice(0, OUTLINE_TEXT_LENGTH)));
    }
    if (isPasswordLike(element)) parts.push("password field");
    return parts.length > 0 ? " [" + parts.join(" ") + "]" : "";
  }

  // A text area's or an editor's text is what the user typed into it, a field's value, so it is never shown.
  function holdsWhatAUserTyped(element) {
    return element.tagName.toLowerCase() === "textarea" || element.isContentEditable === true;
  }

  function ownText(element) {
    if (isMaskedByStyle(element) || holdsWhatAUserTyped(element)) return "";
    let text = "";
    for (const childNode of element.childNodes) {
      if (childNode.nodeType === Node.TEXT_NODE) text += childNode.textContent + " ";
    }
    return shortened(text, OUTLINE_TEXT_LENGTH);
  }

  function childElementsForOutline(element) {
    // An editor's children (its paragraphs, spans) are its typed text too.
    if (element.isContentEditable === true) return [];
    const children = element.shadowRoot ? Array.from(element.shadowRoot.children) : [];
    children.push(...element.children);
    return children.filter((child) => !OUTLINE_SKIPPED_TAGS.has(child.tagName.toLowerCase())
      && getComputedStyle(child).display !== "none");
  }

  function outlineOf(rootElement) {
    const lines = [];
    let characterCount = 0;
    let truncated = false;
    const addLine = (line) => {
      if (lines.length >= OUTLINE_MAXIMUM_LINES || characterCount + line.length > OUTLINE_MAXIMUM_CHARACTERS) {
        truncated = true;
        return;
      }
      lines.push(line);
      characterCount += line.length + 1;
    };
    const visit = (element, depth) => {
      if (truncated) return;
      const children = childElementsForOutline(element);
      const text = ownText(element);
      const attributes = outlineAttributes(element);
      const isPlainWrapper = depth > 0 && children.length === 1 && !text && !attributes && !element.id
        && element.classList.length === 0 && !element.shadowRoot;
      if (isPlainWrapper) {
        visit(children[0], depth);
        return;
      }
      addLine("  ".repeat(depth) + outlineSelector(element) + attributes + (text ? " " + JSON.stringify(text) : ""));
      if (depth >= OUTLINE_MAXIMUM_DEPTH) return;
      let childIndex = 0;
      while (childIndex < children.length && !truncated) {
        const signature = outlineSelector(children[childIndex]);
        let runEndIndex = childIndex;
        while (runEndIndex + 1 < children.length && outlineSelector(children[runEndIndex + 1]) === signature) runEndIndex += 1;
        const runLength = runEndIndex - childIndex + 1;
        const shownCount = Math.min(runLength, OUTLINE_REPEATS_SHOWN);
        for (let shownIndex = 0; shownIndex < shownCount; shownIndex += 1) visit(children[childIndex + shownIndex], depth + 1);
        if (runLength > shownCount) addLine("  ".repeat(depth + 1) + "(" + (runLength - shownCount) + " more " + signature + ")");
        childIndex = runEndIndex + 1;
      }
    };
    visit(rootElement, 0);
    return { lines, truncated };
  }

  function firstElementMatching(rootNode, selector) {
    const directMatch = rootNode.querySelector(selector);
    if (directMatch) return directMatch;
    for (const element of rootNode.querySelectorAll("*")) {
      if (element.shadowRoot) {
        const matchInShadow = firstElementMatching(element.shadowRoot, selector);
        if (matchInShadow) return matchInShadow;
      }
    }
    return null;
  }

  // Loading the whole page, for elfhub's completeness check on a kit's page code and for an outline of
  // everything: scrolls the page and every area that scrolls to its end and presses "Show more" / "Load
  // more" / "View more" buttons (never links), until nothing new appears for a moment or the time runs out.
  const MORE_BUTTON_PATTERN = /^(show|load|view) more\b/i;
  const LOAD_QUIET_MILLISECONDS = 1500;
  const LOAD_ROUND_MILLISECONDS = 450;

  function scrollAreasWithMoreBelow() {
    const scrollAreas = [];
    let checkedCount = 0;
    for (const element of document.querySelectorAll("*")) {
      checkedCount += 1;
      if (checkedCount > 6000) break;
      if (element.clientHeight < 150) continue;
      const overflowY = getComputedStyle(element).overflowY;
      if ((overflowY === "auto" || overflowY === "scroll") && element.scrollHeight > element.clientHeight + 20) {
        scrollAreas.push(element);
      }
    }
    return scrollAreas;
  }

  function visibleMoreButtons() {
    const moreButtons = [];
    for (const rootNode of collectAllRoots(document, [])) {
      for (const candidate of rootNode.querySelectorAll("button, [role=button]")) {
        const label = collapseWhitespace(candidate.innerText || candidate.getAttribute("aria-label") || "");
        if (MORE_BUTTON_PATTERN.test(label) && !candidate.disabled && !candidate.closest("a[href]") && isVisible(candidate)) {
          moreButtons.push(candidate);
        }
      }
    }
    return moreButtons;
  }

  function pageSizeSignature() {
    const documentElement = document.scrollingElement || document.documentElement;
    let signature = documentElement.scrollHeight + ":" + document.getElementsByTagName("*").length;
    for (const scrollArea of scrollAreasWithMoreBelow()) signature += ":" + scrollArea.scrollHeight;
    return signature;
  }

  // A screen at a time, at most this many (rounds that only wait for the page don't count): an endless page
  // (more keeps coming as it scrolls) is never scrolled for ever.
  const WHOLE_PAGE_MAXIMUM_SCREENS = 12;

  function isScrolledToTheEnd() {
    const documentElement = document.scrollingElement || document.documentElement;
    if (window.scrollY + window.innerHeight < documentElement.scrollHeight - 4) return false;
    return scrollAreasWithMoreBelow().every((scrollArea) => scrollArea.scrollTop + scrollArea.clientHeight >= scrollArea.scrollHeight - 4);
  }

  // `expectedHost`: the site elfhub named for a page command; a page on another one now isn't scrolled at all.
  // How it ended: `complete` (at the end and nothing new for a moment), `endless` (it scrolled its most screens and
  // the page still grew during the last one), or neither (out of time, or a page longer than its most screens);
  // `stillGrowing`: the page grew during the last screen it scrolled.
  async function loadWholePage(maximumMilliseconds, expectedHost) {
    if (expectedHost && comparableHost(location.hostname) !== comparableHost(expectedHost)) return { wrongHost: true };
    const deadline = Date.now() + Math.min(Math.max(Number(maximumMilliseconds) || 15000, 1000), 30000);
    let lastSignature = "";
    let quietSince = Date.now();
    let screenCount = 0;
    let pressedButtonCount = 0;
    let signatureAfterTheLastScreen = pageSizeSignature();
    let grewDuringTheLastScreen = false;
    while (screenCount < WHOLE_PAGE_MAXIMUM_SCREENS) {
      const signature = pageSizeSignature();
      if (signature !== lastSignature) {
        lastSignature = signature;
        quietSince = Date.now();
      } else if (Date.now() - quietSince >= LOAD_QUIET_MILLISECONDS && isScrolledToTheEnd()) {
        return { complete: true, endless: false, stillGrowing: false, screens: screenCount, pressedButtons: pressedButtonCount };
      }
      // A round is started only when the time left holds all of it, so the load never runs past its time. Checked
      // after the end is looked for, so a page that went quiet at its end during the last round is still complete.
      if (Date.now() + LOAD_ROUND_MILLISECONDS > deadline) break;
      const windowScrollBefore = window.scrollY;
      window.scrollBy(0, window.innerHeight);
      const scrollAreas = scrollAreasWithMoreBelow().slice(0, 2);
      const scrollAreaTopsBefore = scrollAreas.map((scrollArea) => scrollArea.scrollTop);
      for (const scrollArea of scrollAreas) scrollArea.scrollTop += scrollArea.clientHeight;
      const movedSinceTheScroll = () => window.scrollY !== windowScrollBefore
        || scrollAreas.some((scrollArea, scrollAreaIndex) => scrollArea.scrollTop !== scrollAreaTopsBefore[scrollAreaIndex]);
      // Right after the scroll calls: a page that snaps back during the wait has had its scroll events all the same.
      const movedRightAfterTheScroll = movedSinceTheScroll();
      let pressedAButton = false;
      for (const moreButton of visibleMoreButtons().slice(0, 3)) {
        moreButton.click();
        pressedButtonCount += 1;
        pressedAButton = true;
      }
      await new Promise((resolve) => setTimeout(resolve, LOAD_ROUND_MILLISECONDS));
      // Only a round that scrolled the page or one of its areas, or pressed a button, is a screen: at the end of a
      // list that loads in slow batches, rounds that only wait for the next one would otherwise use up the screens.
      // Measured right after the scroll calls (so a page that snaps back still uses up its screens) and again after
      // the wait (so a page that scrolls smoothly has moved by then).
      if (pressedAButton || movedRightAfterTheScroll || movedSinceTheScroll()) {
        screenCount += 1;
        const signatureNow = pageSizeSignature();
        grewDuringTheLastScreen = signatureNow !== signatureAfterTheLastScreen;
        signatureAfterTheLastScreen = signatureNow;
      }
    }
    // Still growing at the last screen it may scroll: the page loads more for as long as it's scrolled. Out of time,
    // it is neither: part of it may not have loaded yet.
    const scrolledItsMostScreens = screenCount >= WHOLE_PAGE_MAXIMUM_SCREENS;
    return {
      complete: false,
      endless: scrolledItsMostScreens && grewDuringTheLastScreen,
      stillGrowing: grewDuringTheLastScreen,
      screens: screenCount,
      pressedButtons: pressedButtonCount,
    };
  }

  // An editor or a text area: what's typed in one is the user's text, so an element holding one never lends its text to
  // the page facts.
  const TYPED_TEXT_HOLDER_SELECTOR = "[contenteditable]:not([contenteditable=false]), textarea";

  // The page's lists: runs of three or more siblings alike, each with the count the page shows just before it.
  function nearestShownLabel(container) {
    for (let ancestor = container, level = 0; ancestor && level < 4; ancestor = ancestor.parentElement, level += 1) {
      // A heading typed into an editor is the user's text (isContentEditable is inherited), never a label; so is one
      // that holds an editor.
      const labels = Array.from(ancestor.querySelectorAll("[role=tab][aria-selected=true], h1, h2, h3, [role=heading]"))
        .filter((label) => !label.isContentEditable && !label.querySelector(TYPED_TEXT_HOLDER_SELECTOR)
          && !container.contains(label) && (label.compareDocumentPosition(container) & Node.DOCUMENT_POSITION_FOLLOWING));
      for (const label of labels.reverse()) {
        const labelText = shortened(label.innerText || label.textContent, 60);
        if (labelText && labelText.length <= 40) return labelText;
      }
    }
    return "";
  }

  function listFacts() {
    const foundLists = [];
    let checkedCount = 0;
    for (const parent of document.querySelectorAll("*")) {
      checkedCount += 1;
      if (checkedCount > 6000) break;
      if (parent.children.length < 3 || OUTLINE_SKIPPED_TAGS.has(parent.tagName.toLowerCase())) continue;
      // A list typed into an editor is the user's text, not the page's.
      if (parent.isContentEditable) continue;
      const countsBySelector = new Map();
      for (const child of parent.children) {
        const childSelector = outlineSelector(child);
        countsBySelector.set(childSelector, (countsBySelector.get(childSelector) || 0) + 1);
      }
      let largestRun = null;
      for (const [childSelector, childCount] of countsBySelector) {
        if (childCount >= 3 && (!largestRun || childCount > largestRun.count)) largestRun = { itemSelector: childSelector, count: childCount };
      }
      if (largestRun && isVisible(parent)) foundLists.push({ parent, ...largestRun });
    }
    foundLists.sort((first, second) => second.count - first.count);
    return foundLists.slice(0, 4).map((foundList) => {
      const label = nearestShownLabel(foundList.parent);
      return "list: " + outlineSelector(foundList.parent) + " > " + foundList.itemSelector + " (" + foundList.count + " now"
        + (label ? ", under " + JSON.stringify(label) : "") + ")";
    });
  }

  // What an Elf writing page code needs to know beyond the elements: how far the page goes, what scrolls,
  // which buttons load more, and the counts the page itself shows (a tab saying "Received 32").
  function pageFacts() {
    const facts = [];
    const documentElement = document.scrollingElement || document.documentElement;
    const screensTall = documentElement.scrollHeight / Math.max(window.innerHeight, 1);
    facts.push("page: " + screensTall.toFixed(1) + " screens tall" + (window.scrollY > 0 ? ", scrolled " + (window.scrollY / Math.max(window.innerHeight, 1)).toFixed(1) + " screens down" : ""));
    for (const scrollArea of scrollAreasWithMoreBelow().slice(0, 3)) {
      const screensMore = (scrollArea.scrollHeight - scrollArea.scrollTop - scrollArea.clientHeight) / Math.max(scrollArea.clientHeight, 1);
      facts.push("scroll area: " + outlineSelector(scrollArea) + " (" + screensMore.toFixed(1) + " more of its height below)");
    }
    for (const moreButton of visibleMoreButtons().slice(0, 3)) {
      facts.push("loads more: " + outlineSelector(moreButton) + " " + JSON.stringify(shortened(moreButton.innerText || moreButton.getAttribute("aria-label"), OUTLINE_TEXT_LENGTH)));
    }
    const countTexts = [];
    for (const rootNode of collectAllRoots(document, [])) {
      for (const candidate of rootNode.querySelectorAll("h1, h2, h3, [role=tab], [role=heading], button, a")) {
        const text = shortened(candidate.innerText || candidate.textContent, 60);
        // A link or heading typed into an editor is the user's text (isContentEditable is inherited), never a count the page
        // shows; so is one that holds an editor.
        if (candidate.isContentEditable || candidate.querySelector(TYPED_TEXT_HOLDER_SELECTOR)) continue;
        if (text && /\d/.test(text) && text.length <= 40 && isVisible(candidate) && !countTexts.includes(text)) countTexts.push(text);
        if (countTexts.length >= 10) break;
      }
    }
    if (countTexts.length > 0) facts.push("counts shown: " + countTexts.map((text) => JSON.stringify(text)).join(", "));
    facts.push(...listFacts());
    return facts;
  }

  async function readPageOutline(withinSelector, loadsWholePageFirst) {
    const loading = loadsWholePageFirst ? await loadWholePage(15000) : null;
    let rootElement = document.body;
    if (withinSelector) {
      try {
        rootElement = firstElementMatching(document, withinSelector);
      } catch (error) {
        return { notFound: true };
      }
    }
    if (!rootElement) {
      return { notFound: true };
    }
    const outline = outlineOf(rootElement);
    // How the load ended, when the page didn't finish loading: endless at its most screens, or out of time while it
    // still grew (a page that was only long says nothing).
    const loadingFacts = [];
    if (loading && loading.endless) {
      loadingFacts.push("endless: the page kept loading more for " + loading.screens + " screens; load a list by its items (elfhub.loadAll), never the page to its end");
    } else if (loading && !loading.complete && loading.stillGrowing) {
      loadingFacts.push("still loading: the page was still loading more when the load stopped after " + loading.screens + " screens; load a list by its items (elfhub.loadAll), never the page to its end");
    }
    return {
      url: location.href.slice(0, MAXIMUM_ADDRESS_LENGTH),
      title: document.title.slice(0, MAXIMUM_NAME_LENGTH),
      outline: pageFacts().concat(loadingFacts).join("\n") + "\n\n" + outline.lines.join("\n"),
      truncated: outline.truncated,
    };
  }

  // The browser lane, for elfhub's browser steps: a numbered outline of the page's controls, where one of them is on
  // screen, and filling one text field. A number belongs to the latest numbered outline of this document only: its
  // elements are kept by WeakRef in this isolated world (which lasts as long as the document), a newer outline replaces
  // them all, and a new document starts with none, so a stale number finds nothing. Never a field's value: a field is
  // listed by its type and label. Filling never touches a password, one-time-code or card field, or one that is hidden,
  // disabled or read-only.
  const NUMBERED_OUTLINE_MAXIMUM_ELEMENTS = 1000;
  const FILL_MAXIMUM_CHARACTERS = 20000;
  const FILLABLE_INPUT_TYPES = ["text", "search", "email", "url", "tel", "number"];
  const TYPED_TEXT_FIELD_TAGS = ["input", "textarea", "select"];
  const NON_TEXT_CONTROL_TAGS = ["a", "button", "summary"];
  // Matched against a field's describing words (its name, id, autocomplete, label, placeholder, title), folded by
  // describingWords. elfhub's BrowserLaneSensitiveFieldClassifier has the same patterns, source for source, so it can
  // classify a field again (the tests check both agree); change both together.
  const PASSWORD_WORDS_PATTERN = /\b(password|passwords|passwd|passwort|pwd|pw|pass|kennwort|contrasena|mot de passe|senha|wachtwoord|haslo|losenord|passord|adgangskode|salasana|sifre|kata sandi)\b|hasło|пароль|パスワード|密码|密碼|पासवर्ड|비밀번호|كلمة المرور|סיסמה/;
  const CARD_WORDS_PATTERN = /\b(card ?(number|num|no)|cc ?(number|num|no|csc|exp)|credit ?card|debit ?card|cvc2?|cvv2?|csc|cvn|card ?(code|verification|security)|security ?code|expiry|expiration|exp ?(date|month|year)|mm ?\/ ?yy(yy)?|kartennummer|kreditkarte|kartenprufnummer|prufnummer|sicherheitscode|ablaufdatum|gultig bis|numero de (la )?tarjeta|tarjeta de (credito|debito)|codigo de seguridad|fecha de (vencimiento|caducidad|expiracion)|numero de (la )?carte|carte (bancaire|de credit)|cryptogramme|date d.?expiration|numero do cartao|cartao de (credito|debito)|codigo de seguranca|validade|numero (della )?carta|carta di credito|scadenza|kaartnummer)\b|カード番号|セキュリティコード|有効期限|卡号|卡號|信用卡|安全码|安全碼|有效期|कार्ड नंबर|कार्ड संख्या|номер карты/;
  // A national identity or tax number (a US SSN, a national ID or insurance number, a tax ID) and bank account details
  // (an IBAN, an account, routing or sort code number): the user's step too, a ruling taken on the safe side.
  const IDENTITY_NUMBER_WORDS_PATTERN = /\b(ssn|social security|social insurance|national (id|identity|identification|insurance)|nino|tax ?id|tax identification|taxpayer|tin|itin|employer identification|passport (number|no)|aadhaa?r|steuer ?id|steueridentifikationsnummer|steuernummer|sozialversicherungsnummer|personalausweis(nummer)?|ausweisnummer|dni|nif|numero de (la )?seguridad social|cpf|curp|numero de securite sociale|codice fiscale|bsn|burgerservicenummer|personnummer|henkilotunnus|pesel)\b|マイナンバー|個人番号|身份证|身分證|आधार|주민등록번호/;
  const BANK_ACCOUNT_WORDS_PATTERN = /\b(iban|bank ?account|account ?(number|no|num)|acct ?(number|no|num)|routing ?(number|no)|aba ?(number|routing)|sort ?code|bsb|kontonummer|bankverbindung|bankleitzahl|blz|numero de cuenta|cuenta bancaria|clabe|numero de compte|compte bancaire|rib|conta bancaria|numero da conta|rekeningnummer|conto corrente)\b|口座番号|银行账号|銀行帳號|बैंक खाता|계좌번호/;
  // A field whose words say it holds a one-time code, a PIN or a passcode, whatever its type.
  const ONE_TIME_CODE_WORDS_PATTERN = /\b(otp|one ?time|2fa|mfa|totp|passcode|pin|two ?factor|2 ?step|verification ?code|auth(entication)? ?code|sms ?code|login ?code|confirmation ?code|codigo|code de (verification|confirmation|securite)|bestatigungscode|verifizierungscode|einmalcode|einmalpasswort|verificatiecode|codice di verifica|codigo de verificacao)\b|認証コード|確認コード|ワンタイム|验证码|驗證碼|动态码|校验码|सत्यापन कोड|ओटीपी|код подтверждения|인증번호/;
  // A short number field near one of these words is taken for a one-time code too.
  const CODE_WORDS_PATTERN = /\b(code|otp|verification|verify)\b/;
  // A postal code (a ZIP, India's "PIN code") and a promotion or discount code are never one-time codes, whatever else
  // their words say.
  const POSTAL_CODE_WORDS_PATTERN = /\b(zip|postal|post ?code|postcode|pin ?code|plz|postleitzahl|cep|code postal|codigo postal|codice postale|postnummer)\b|郵便番号|邮编|邮政编码|पिन ?कोड/;
  const NOT_A_SECRET_CODE_WORDS_PATTERN = /\b(promo|promotional|promocional|coupon|cupon|discount|descuento|voucher|referral|gutschein|rabatt)\b/;
  const ONE_TIME_CODE_MAXIMUM_LENGTH = 8;
  // A field's pattern attribute that asks for digits.
  const DIGIT_PATTERN_PATTERN = /0-9|\\d/;

  function describingWords(element) {
    const words = [
      element.getAttribute("name"), element.getAttribute("id"), element.getAttribute("autocomplete"),
      element.getAttribute("aria-label"), element.getAttribute("placeholder"), element.getAttribute("title"),
      textOfElementsReferencedBy(element, "aria-labelledby"), labelText(element),
    ].filter(Boolean).join(" ");
    const separatedWords = words.replace(/([a-z])([A-Z])/g, "$1 $2").toLowerCase().replace(/[_\-.:\[\]]+/g, " ");
    // Accents off (é → e, ñ → n), so one spelling of a word matches however a page writes it; a Japanese or Devanagari
    // word keeps its marks, which aren't in the combining accents' block.
    return separatedWords.normalize("NFD").replace(/[\u0300-\u036f]/g, "").normalize("NFC");
  }

  function inputTypeOf(element) {
    const typeAttribute = (element.getAttribute("type") || "").toLowerCase();
    return typeAttribute || "text";
  }

  // Whether this is a field filling can set: a text-like input, a text area, or an element the page edits as text.
  // A link, a button or any other control inside an editor is editable too (isContentEditable is inherited), but it is
  // no text field.
  function isTextField(element) {
    const tagName = element.tagName.toLowerCase();
    if (tagName === "input") return FILLABLE_INPUT_TYPES.includes(inputTypeOf(element));
    if (tagName === "textarea") return true;
    if (TYPED_TEXT_FIELD_TAGS.includes(tagName) || NON_TEXT_CONTROL_TAGS.includes(tagName)) return false;
    const explicitRole = (element.getAttribute("role") || "").split(/\s+/)[0].toLowerCase();
    if (explicitRole && !TYPED_TEXT_ROLES.includes(explicitRole)) return false;
    return element.isContentEditable === true;
  }

  // Whether the element, or anything it sits in, is fully transparent: nothing typed there could be seen.
  function isFullyTransparent(element) {
    for (let ancestor = element; ancestor; ancestor = ancestor.parentElement || (ancestor.getRootNode().host || null)) {
      if (Number.parseFloat(getComputedStyle(ancestor).opacity) === 0) return true;
    }
    return false;
  }

  function autocompleteTokens(element) {
    return (element.getAttribute("autocomplete") || "").toLowerCase().split(/\s+/).filter(Boolean);
  }

  // "password", "card", "identity number", "bank account" or "one-time code" for a field that holds one (or one the page
  // masks), else null. Any field may be one, a text field or not.
  function sensitiveFieldKind(element) {
    const tagName = element.tagName.toLowerCase();
    const tokens = autocompleteTokens(element);
    const words = describingWords(element);
    if ((tagName === "input" && inputTypeOf(element) === "password") || tokens.includes("current-password")
      || tokens.includes("new-password") || isMaskedByStyle(element) || PASSWORD_WORDS_PATTERN.test(words)) {
      return "password";
    }
    if (tokens.some((token) => token.startsWith("cc-")) || CARD_WORDS_PATTERN.test(words)) {
      return "card";
    }
    if (IDENTITY_NUMBER_WORDS_PATTERN.test(words)) return "identity number";
    if (BANK_ACCOUNT_WORDS_PATTERN.test(words)) return "bank account";
    if (tokens.includes("one-time-code")) return "one-time code";
    if (POSTAL_CODE_WORDS_PATTERN.test(words) || NOT_A_SECRET_CODE_WORDS_PATTERN.test(words)) return null;
    if (ONE_TIME_CODE_WORDS_PATTERN.test(words)) return "one-time code";
    const inputMode = (element.getAttribute("inputmode") || "").toLowerCase();
    // A pattern asking for digits ("[0-9]*", "\d{6}") makes a field a number field as much as its type does.
    const asksForDigits = DIGIT_PATTERN_PATTERN.test(element.getAttribute("pattern") || "");
    const isNumberField = inputMode === "numeric" || inputMode === "decimal" || asksForDigits
      || (tagName === "input" && ["number", "tel"].includes(inputTypeOf(element)));
    const maximumLength = Number(element.getAttribute("maxlength"));
    const isShort = Number.isFinite(maximumLength) && maximumLength >= 1 && maximumLength <= ONE_TIME_CODE_MAXIMUM_LENGTH;
    // One box of a code split into single characters usually has no words at all, and may be a plain text box.
    const isTextLikeInput = tagName === "input" && FILLABLE_INPUT_TYPES.includes(inputTypeOf(element));
    if (isTextLikeInput && maximumLength === 1) return "one-time code";
    if (isNumberField && isShort && CODE_WORDS_PATTERN.test(words)) return "one-time code";
    return null;
  }

  // A frame's content is another document, which this extension doesn't read (the main frame only): the numbered outline
  // lists each frame as one opaque entry with its origin. Card fields a payment processor puts in a frame of its own are
  // the user's step like any card field, so a frame from one of these hosts ("*." also takes any subdomain) is listed as a
  // card field. The list names js.stripe.com, *.braintreegateway.com, *.adyen.com (checkoutshopper-*.adyen.com among
  // them), *.paypal.com, *.squareup.com and *.checkout.com, and a few more processors' card frames. elfhub's
  // BrowserLanePaymentFrames has the same list; change both together.
  const PAYMENT_PROCESSOR_FRAME_HOSTS = [
    "js.stripe.com", "*.stripe.com", "*.braintreegateway.com", "*.braintree-api.com", "*.adyen.com", "*.paypal.com",
    "*.squareup.com", "*.squarecdn.com", "*.checkout.com", "*.authorize.net", "*.cybersource.com", "*.recurly.com",
    "*.spreedly.com", "*.mollie.com", "*.worldpay.com", "*.chargebee.com", "*.razorpay.com", "*.shopifycs.com",
    "*.shopifyinc.com",
  ];
  const FRAME_TAGS = ["iframe", "frame"];

  function isFrame(element) {
    return FRAME_TAGS.includes(element.tagName.toLowerCase());
  }

  // The origin of the document a frame shows: its address's, or the page's own for a frame with none (about:blank,
  // srcdoc), which takes the page's origin.
  function frameOrigin(frame) {
    const source = (frame.getAttribute("src") || "").trim();
    if (source === "" || /^about:/i.test(source)) return location.origin;
    try {
      return new URL(source, document.baseURI).origin;
    } catch (error) {
      return "null";
    }
  }

  // A control's role in the numbered outline: a frame's is "frame", anything else's as in the page map.
  function numberedOutlineRole(element) {
    return isFrame(element) ? "frame" : roleOf(element);
  }

  function isPaymentProcessorOrigin(origin) {
    let host;
    try {
      host = /^https?:\/\//i.test(origin) ? new URL(origin).hostname.toLowerCase() : "";
    } catch (error) {
      return false;
    }
    if (!host) return false;
    return PAYMENT_PROCESSOR_FRAME_HOSTS.some((hostPattern) => {
      if (!hostPattern.startsWith("*.")) return host === hostPattern;
      const baseHost = hostPattern.slice(2);
      return host === baseHost || host.endsWith("." + baseHost);
    });
  }

  function isDisabledField(element) {
    if (element.disabled === true || element.getAttribute("aria-disabled") === "true") return true;
    try {
      return typeof element.matches === "function" && element.matches(":disabled");
    } catch (error) {
      return false;
    }
  }

  function isReadOnlyField(element) {
    return element.readOnly === true || element.getAttribute("aria-readonly") === "true";
  }

  // Why this field may not be filled, or null when it may: "not a text field", "password", "one-time code", "card",
  // "identity number", "bank account", "hidden", "disabled" or "read-only".
  function fillRefusal(element) {
    // A frame is never filled from here; a payment processor's is refused as the card field it is.
    if (isFrame(element)) return isPaymentProcessorOrigin(frameOrigin(element)) ? "card" : "not a text field";
    // A password input isn't a field filling sets, but it is refused as what it is, so elfhub knows it's the user's step.
    const isPasswordInput = element.tagName.toLowerCase() === "input" && inputTypeOf(element) === "password";
    if (!isTextField(element) && !isPasswordInput) return "not a text field";
    const sensitiveKind = sensitiveFieldKind(element);
    if (sensitiveKind) return sensitiveKind;
    if (!isVisible(element) || isFullyTransparent(element)) return "hidden";
    if (isDisabledField(element)) return "disabled";
    if (isReadOnlyField(element)) return "read-only";
    return null;
  }

  // Roles a page gives an element the user types into (a custom text box, search box, combo box or spin button).
  const TYPED_TEXT_ROLES = ["textbox", "searchbox", "combobox", "spinbutton"];
  // An element inside which the user may have typed: its text (innerText) would carry what they typed.
  const EDITABLE_DESCENDANT_SELECTOR = TYPED_TEXT_HOLDER_SELECTOR
    + ", input, [role=textbox], [role=searchbox], [role=combobox], [role=spinbutton]";

  // Whether the element's own text may be what the user typed: a form field, an editor, an element with a typing role,
  // or one that holds any of these.
  function holdsTypedText(element) {
    const tagName = element.tagName.toLowerCase();
    if (TYPED_TEXT_FIELD_TAGS.includes(tagName) || element.isContentEditable === true) return true;
    const explicitRole = (element.getAttribute("role") || "").split(/\s+/)[0].toLowerCase();
    if (TYPED_TEXT_ROLES.includes(explicitRole)) return true;
    try {
      return typeof element.querySelector === "function" && element.querySelector(EDITABLE_DESCENDANT_SELECTOR) !== null;
    } catch (error) {
      return true;
    }
  }

  // A control's name for the numbered outline. A field's (or anything holding typed text) comes only from its label,
  // title or placeholder, never from its text or value (what the user typed); anything else's as in the page map.
  function numberedOutlineName(element) {
    const tagName = element.tagName.toLowerCase();
    const isButtonInput = tagName === "input" && ["button", "submit", "reset"].includes(inputTypeOf(element));
    if (!holdsTypedText(element) || isButtonInput) return accessibleName(element);
    const ariaLabel = shortened(element.getAttribute("aria-label"), MAXIMUM_NAME_LENGTH);
    if (ariaLabel) return ariaLabel;
    const labelledByText = textOfElementsReferencedBy(element, "aria-labelledby");
    if (labelledByText) return labelledByText.slice(0, MAXIMUM_NAME_LENGTH);
    const associatedLabelText = labelText(element);
    if (associatedLabelText) return associatedLabelText.slice(0, MAXIMUM_NAME_LENGTH);
    return shortened(element.getAttribute("title") || element.getAttribute("placeholder"), MAXIMUM_NAME_LENGTH);
  }

  // The name of the part of a form a control is in (never a field's value), so elfhub knows a "Continue" in a "Pay with
  // card" form as a payment: the form's own label or title, else the legend of the nearest fieldset around the control,
  // else the nearest heading before it within its own section (the closest container around it, up to the form, that has
  // one), so a page-wide form names each part by its own heading, not the page's first. Null when the control is in no
  // form or nothing names its part.
  function formContextOf(element) {
    const form = element.closest("form");
    if (!form) return null;
    const ariaLabel = shortened(form.getAttribute("aria-label"), MAXIMUM_NAME_LENGTH);
    if (ariaLabel) return ariaLabel;
    const labelledByText = textOfElementsReferencedBy(form, "aria-labelledby");
    if (labelledByText) return labelledByText.slice(0, MAXIMUM_NAME_LENGTH);
    const title = shortened(form.getAttribute("title"), MAXIMUM_NAME_LENGTH);
    if (title) return title;
    const fieldset = element.closest("fieldset");
    if (fieldset && fieldset !== form && formContains(form, fieldset)) {
      const legend = fieldset.querySelector("legend");
      const legendText = legend ? shortened(legend.innerText || legend.textContent, MAXIMUM_NAME_LENGTH) : "";
      if (legendText) return legendText;
    }
    for (let section = element.parentElement; section; section = section.parentElement) {
      const headings = Array.from(section.querySelectorAll("legend, h1, h2, h3, h4, h5, h6"));
      const headingsBefore = headings.filter((heading) => comesBefore(heading, element));
      for (let headingIndex = headingsBefore.length - 1; headingIndex >= 0; headingIndex -= 1) {
        const headingText = shortened(headingsBefore[headingIndex].innerText || headingsBefore[headingIndex].textContent, MAXIMUM_NAME_LENGTH);
        if (headingText) return headingText;
      }
      if (section === form) break;
    }
    return null;
  }

  function formContains(form, element) {
    for (let ancestor = element; ancestor; ancestor = ancestor.parentElement) if (ancestor === form) return true;
    return false;
  }

  // Whether `first` comes before `second` in the document (true when the page can't say).
  function comesBefore(first, second) {
    if (typeof first.compareDocumentPosition !== "function") return true;
    return (first.compareDocumentPosition(second) & Node.DOCUMENT_POSITION_FOLLOWING) !== 0;
  }

  // A button that submits its form when pressed: a <button> with no type or type "submit", or an input of type submit or
  // image, inside a form. Only such a button takes its form's name as what it does.
  function isSubmitButton(element) {
    if (!element.closest("form")) return false;
    const tagName = element.tagName.toLowerCase();
    const typeAttribute = (element.getAttribute("type") || "").toLowerCase();
    if (tagName === "button") return typeAttribute === "" || typeAttribute === "submit";
    return tagName === "input" && (typeAttribute === "submit" || typeAttribute === "image");
  }

  // The button Return in one of a form's fields presses: its first submit button (the browser's default button).
  function defaultSubmitButtonOf(form) {
    try {
      return form.querySelector("button:not([type]), button[type=submit], input[type=submit], input[type=image]");
    } catch (error) {
      return null;
    }
  }

  // A price or a recurring charge: "$9.99", "9,99 €", "/month", "per year".
  const PRICE_PATTERN = /[$€£¥₹₩₽]\s?\d|\d[\d.,]*\s?(?:€|\$|£|¥|₹|₩|₽|zł|руб|usd|eur|gbp|chf|pln|jpy|inr)(?![\p{L}])|\/\s?(?:mo|month|yr|year)\b|\bper (?:month|year)\b|\ba (?:month|year)\b/iu;
  // Buttons whose words commit money only with money around them (a free "Subscribe" to a channel, a "Transfer" of a file).
  const NEEDS_MONEY_AROUND_PATTERN = /subscri|abonn|suscri|abbona|assin|订阅|訂閱|定期購入|सदस्यता|구독|подпис|subskry|اشتراك|transfer|wire|überweis|virement|bonifico|overmak|overboek|振込|送金|转账|轉帳|ट्रांसफर|이체|перев|przelew|تحويل/i;
  const PRICE_SEARCH_ANCESTOR_COUNT = 3;
  const PRICE_SEARCH_MAXIMUM_TEXT_LENGTH = 600;

  // Whether a price shows next to a control that commits money only with money around it: in its own name or in the
  // short text of its nearest containers (a pricing card's). Only for such controls, so the outline stays quick.
  function hasPriceNearby(element, name) {
    if (!NEEDS_MONEY_AROUND_PATTERN.test(name || "")) return false;
    if (PRICE_PATTERN.test(name || "")) return true;
    let ancestor = element.parentElement;
    for (let level = 0; ancestor && level < PRICE_SEARCH_ANCESTOR_COUNT; level += 1, ancestor = ancestor.parentElement) {
      const ancestorText = collapseWhitespace(ancestor.textContent || "");
      if (ancestorText.length > PRICE_SEARCH_MAXIMUM_TEXT_LENGTH) break;
      if (PRICE_PATTERN.test(ancestorText)) return true;
    }
    return false;
  }

  function randomToken() {
    const randomBytes = crypto.getRandomValues(new Uint8Array(16));
    return Array.from(randomBytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
  }

  // A host as compared: lowercased, an IPv6 address without its brackets (location.hostname keeps them, elfhub may not).
  function comparableHost(host) {
    return String(host).toLowerCase().replace(/^\[(.*)\]$/, "$1");
  }

  function isOnTheExpectedHost(expectedHost) {
    return typeof expectedHost === "string" && expectedHost !== ""
      && comparableHost(location.hostname) === comparableHost(expectedHost);
  }

  // A heading typed into an editor is the user's text, never one of the page's headings.
  function isTypedHeading(heading) {
    if (heading.isContentEditable === true) return true;
    try {
      return typeof heading.closest === "function" && heading.closest(TYPED_TEXT_HOLDER_SELECTOR) !== null;
    } catch (error) {
      return false;
    }
  }

  function readNumberedOutline(expectedHost) {
    if (!isOnTheExpectedHost(expectedHost)) return { wrongHost: true };
    const numberedElements = new Map();
    // What each number named when the outline was read, so a page that reuses the element for something else (a list or
    // form that recycles its elements) is caught before it is scrolled to or filled.
    const numberedElementIdentities = new Map();
    const elements = [];
    let truncated = false;
    for (const element of elementsMatchingInDocumentOrder(document, INTERACTIVE_SELECTOR + ", " + FRAME_TAGS.join(", "))) {
      if (!isVisible(element)) continue;
      const name = numberedOutlineName(element);
      if (!isFrame(element) && !qualifiesAsInteractive(element, name)) continue;
      if (elements.length >= NUMBERED_OUTLINE_MAXIMUM_ELEMENTS) {
        truncated = true;
        break;
      }
      const number = elements.length + 1;
      numberedElements.set(number, new WeakRef(element));
      const tagName = element.tagName.toLowerCase();
      const description = { number, role: numberedOutlineRole(element), name, tagName, rect: rectangleOf(element) };
      numberedElementIdentities.set(number, { role: description.role, name });
      if (isFrame(element)) {
        description.frameOrigin = frameOrigin(element);
        if (isPaymentProcessorOrigin(description.frameOrigin)) description.sensitiveField = "card";
        elements.push(description);
        continue;
      }
      if (tagName === "input") description.fieldType = inputTypeOf(element);
      if (description.role === "button") {
        const formContext = formContextOf(element);
        if (formContext) description.formContext = formContext;
        if (isSubmitButton(element)) description.submitButton = true;
      }
      if ((description.role === "button" || description.role === "link") && hasPriceNearby(element, name)) {
        description.priceNearby = true;
      }
      // A field in a form: Return there presses the form's default button, named with its part of the form.
      if (TYPED_TEXT_FIELD_TAGS.includes(tagName) && element.closest("form")) {
        const defaultSubmitButton = defaultSubmitButtonOf(element.closest("form"));
        const submitName = defaultSubmitButton ? accessibleName(defaultSubmitButton) : "";
        if (submitName) description.formSubmitName = shortened(submitName, MAXIMUM_NAME_LENGTH);
        const fieldFormContext = formContextOf(defaultSubmitButton || element);
        if (fieldFormContext) description.formContext = fieldFormContext;
      }
      const address = tagName === "a" ? absoluteWebAddress(element) : undefined;
      if (address) description.href = address;
      // Only a field holds a secret (a button labelled "Show password" doesn't).
      const isField = TYPED_TEXT_FIELD_TAGS.includes(tagName) || element.isContentEditable === true;
      const sensitiveKind = isField ? sensitiveFieldKind(element) : null;
      if (sensitiveKind) description.sensitiveField = sensitiveKind;
      if (isTextField(element) && fillRefusal(element) === null) description.fillable = true;
      if (element.type === "checkbox" || element.type === "radio") description.checked = element.checked === true;
      else if (element.getAttribute("aria-checked")) description.checked = element.getAttribute("aria-checked") === "true";
      if (isDisabledField(element)) description.disabled = true;
      elements.push(description);
    }
    const headings = [];
    for (const rootNode of collectAllRoots(document, [])) {
      for (const heading of rootNode.querySelectorAll("h1,h2,h3,h4,h5,h6,[role=heading]")) {
        if (headings.length >= MAXIMUM_HEADING_COUNT) break;
        if (isTypedHeading(heading)) continue;
        const headingText = shortened(heading.innerText || heading.textContent, MAXIMUM_NAME_LENGTH);
        if (headingText && isVisible(heading)) headings.push(headingText);
      }
    }
    globalThis.elfhubNumberedElements = numberedElements;
    globalThis.elfhubNumberedElementIdentities = numberedElementIdentities;
    globalThis.elfhubNumberedOutlineToken = randomToken();
    return {
      url: location.href.slice(0, MAXIMUM_ADDRESS_LENGTH),
      title: document.title.slice(0, MAXIMUM_NAME_LENGTH),
      viewport: { width: window.innerWidth, height: window.innerHeight },
      devicePixelRatio: window.devicePixelRatio,
      elements,
      headings,
      truncated,
      outlineToken: globalThis.elfhubNumberedOutlineToken,
      documentToken: documentToken(),
    };
  }

  // The element numbered so in the latest numbered outline of this document, or null when it is gone (removed from the
  // page, or the number is from an older outline or another document).
  function numberedElement(number, outlineToken) {
    if (typeof outlineToken !== "string" || outlineToken === "" || outlineToken !== globalThis.elfhubNumberedOutlineToken) {
      return null;
    }
    const numberedElements = globalThis.elfhubNumberedElements;
    const elementReference = numberedElements ? numberedElements.get(Number(number)) : undefined;
    const element = elementReference ? elementReference.deref() : undefined;
    if (!element || element.isConnected === false) return null;
    return element;
  }

  // Scrolls the element into the middle of the view and says where it is: its rect in the viewport (CSS pixels), whether
  // its centre is in view and whether something else covers it there, and what elfhub needs to place the viewport on
  // screen (the window's position and size in screen points, the viewport's size, the device pixel ratio).
  // Whether the element's role or name is no longer what its number named in the outline, or not what elfhub expects
  // (`expectedRole` and `expectedName`, the outline's as elfhub holds them; either may be left out).
  function elementChangedSinceTheOutline(number, element, expectedRole, expectedName) {
    const role = numberedOutlineRole(element);
    const name = numberedOutlineName(element);
    const identities = globalThis.elfhubNumberedElementIdentities;
    const listedIdentity = identities ? identities.get(Number(number)) : undefined;
    if (!listedIdentity || listedIdentity.role !== role || listedIdentity.name !== name) return true;
    if (typeof expectedRole === "string" && expectedRole !== role) return true;
    if (typeof expectedName === "string" && expectedName !== name) return true;
    return false;
  }

  // While a secret field is the user's turn: whether the page has moved on (its address and document) and whether the
  // field holds something and has the focus — true or false only, never what it holds. A host that changed answers
  // wrongHost, and a field that left the page (or a new outline) answers fieldPresent false.
  function usersTurnState(number, outlineToken, expectedHost) {
    if (!isOnTheExpectedHost(expectedHost)) return { wrongHost: true };
    const element = numberedElement(number, outlineToken);
    const fieldPresent = !!element && element.isConnected !== false;
    let hasValue = false;
    if (fieldPresent) {
      hasValue = typeof element.value === "string" ? element.value.length > 0 : collapseWhitespace(element.textContent).length > 0;
    }
    return {
      url: location.href.slice(0, MAXIMUM_ADDRESS_LENGTH),
      documentToken: documentToken(),
      fieldPresent,
      hasValue: hasValue === true,
      hasFocus: fieldPresent && document.activeElement === element,
    };
  }

  function locateNumberedElement(number, outlineToken, expectedHost, expectedRole, expectedName) {
    if (!isOnTheExpectedHost(expectedHost)) return { wrongHost: true };
    const element = numberedElement(number, outlineToken);
    if (!element) return { gone: true };
    if (elementChangedSinceTheOutline(number, element, expectedRole, expectedName)) return { changed: true };
    // Scrolled only when it isn't wholly in view already, so a page isn't moved under the user for nothing.
    if (!isWhollyInTheViewport(rectangleOf(element))) {
      element.scrollIntoView({ block: "center", inline: "center", behavior: "instant" });
    }
    const rectangle = rectangleOf(element);
    const centreX = rectangle.x + rectangle.width / 2;
    const centreY = rectangle.y + rectangle.height / 2;
    const shownPart = shownPartOfTheViewport();
    const isInViewport = rectangle.width > 0 && rectangle.height > 0 && centreX >= shownPart.x && centreY >= shownPart.y
      && centreX < shownPart.x + shownPart.width && centreY < shownPart.y + shownPart.height;
    const answer = {
      rect: rectangle,
      isInViewport,
      isCovered: isInViewport && !isOnTopAtItsCentre(element, rectangle),
      role: numberedOutlineRole(element),
      name: numberedOutlineName(element),
      viewport: { width: window.innerWidth, height: window.innerHeight },
      window: { screenX: window.screenX, screenY: window.screenY, outerWidth: window.outerWidth, outerHeight: window.outerHeight },
      devicePixelRatio: window.devicePixelRatio,
      url: location.href.slice(0, MAXIMUM_ADDRESS_LENGTH),
      documentToken: documentToken(),
    };
    // A link's address as it is now: elfhub checks it again after the user decided on a card.
    const linkAddress = element.tagName.toLowerCase() === "a" ? absoluteWebAddress(element) : undefined;
    if (linkAddress) answer.href = linkAddress;
    // Pinch zoom shows part of the layout viewport, offset and scaled: elfhub places the point where the element shows.
    const visualViewport = window.visualViewport;
    if (visualViewport && visualViewport.scale > 0) {
      answer.visualViewport = { offsetLeft: visualViewport.offsetLeft, offsetTop: visualViewport.offsetTop, scale: visualViewport.scale };
    }
    return answer;
  }

  // The part of the layout viewport that shows, in its CSS pixels: all of it, or less of it under pinch zoom.
  function shownPartOfTheViewport() {
    const visualViewport = window.visualViewport;
    if (visualViewport && visualViewport.scale > 0 && visualViewport.width > 0 && visualViewport.height > 0) {
      return { x: visualViewport.offsetLeft, y: visualViewport.offsetTop, width: visualViewport.width, height: visualViewport.height };
    }
    return { x: 0, y: 0, width: window.innerWidth, height: window.innerHeight };
  }

  function isWhollyInTheViewport(rectangle) {
    const shownPart = shownPartOfTheViewport();
    return rectangle.width > 0 && rectangle.height > 0 && rectangle.x >= shownPart.x && rectangle.y >= shownPart.y
      && rectangle.x + rectangle.width <= shownPart.x + shownPart.width && rectangle.y + rectangle.height <= shownPart.y + shownPart.height;
  }

  // Whether a person could type into the field where it is: it is on top at its centre, or its own label is (a floating
  // label drawn over its field focuses the field when clicked).
  function isOnTopForTyping(element, rectangle) {
    if (isOnTopAtItsCentre(element, rectangle)) return true;
    const ownRoot = element.getRootNode();
    const hitTestRoot = ownRoot && typeof ownRoot.elementFromPoint === "function" ? ownRoot : document;
    const elementAtCentre = hitTestRoot.elementFromPoint(rectangle.x + rectangle.width / 2, rectangle.y + rectangle.height / 2);
    if (!elementAtCentre || !element.labels) return false;
    const labelAtCentre = typeof elementAtCentre.closest === "function" ? elementAtCentre.closest("label") : null;
    return Array.from(element.labels).some((label) => label === elementAtCentre || label === labelAtCentre);
  }

  // The page's frameworks listen for these, so a value set from here reaches them as if typed.
  function tellThePageAFieldWasFilled(element, text) {
    element.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertReplacementText", data: text }));
    element.dispatchEvent(new Event("change", { bubbles: true }));
  }

  // Sets the text field's whole text: through the browser's own value setter for an input or a text area (a framework's
  // own setter on the element is passed by, so it sees the change in the events), through the editing command for an
  // element the page edits as text. Answers whether the field now holds that text, never what it holds.
  // The element the user had focused and its text selection (or the page's selection), before a fill.
  function rememberFocusAndSelection() {
    const focusedElement = document.activeElement || null;
    const remembered = { focusedElement, fieldSelection: null, pageRanges: [] };
    try {
      if (focusedElement && typeof focusedElement.selectionStart === "number" && typeof focusedElement.selectionEnd === "number") {
        remembered.fieldSelection = {
          start: focusedElement.selectionStart, end: focusedElement.selectionEnd, direction: focusedElement.selectionDirection || "none",
        };
      }
    } catch (error) {
      // Some inputs (email, number) have no selection to read.
    }
    try {
      const selection = typeof window.getSelection === "function" ? window.getSelection() : null;
      if (selection) {
        for (let rangeIndex = 0; rangeIndex < selection.rangeCount; rangeIndex += 1) {
          remembered.pageRanges.push(selection.getRangeAt(rangeIndex).cloneRange());
        }
      }
    } catch (error) {
      // A page that won't give its selection keeps whatever it has.
    }
    return remembered;
  }

  // Puts back what the user had focused and selected, when the page allows it; with nothing focused
  // before, the filled field lets go of the focus. A page that refuses is left as it is.
  function putBackFocusAndSelection(remembered, filledElement) {
    const previousFocus = remembered.focusedElement;
    if (previousFocus === filledElement) return;
    const hadAFocusedElement = previousFocus && previousFocus !== document.body && previousFocus !== document.documentElement;
    try {
      if (hadAFocusedElement && previousFocus.isConnected !== false && typeof previousFocus.focus === "function") {
        previousFocus.focus({ preventScroll: true });
        if (remembered.fieldSelection && typeof previousFocus.setSelectionRange === "function") {
          const fieldSelection = remembered.fieldSelection;
          previousFocus.setSelectionRange(fieldSelection.start, fieldSelection.end, fieldSelection.direction);
        }
      } else if (typeof filledElement.blur === "function") {
        filledElement.blur();
      }
    } catch (error) {
      // The page wouldn't take the focus back.
    }
    if (remembered.fieldSelection || remembered.pageRanges.length === 0) return;
    try {
      const selection = window.getSelection();
      selection.removeAllRanges();
      remembered.pageRanges.forEach((range) => selection.addRange(range));
    } catch (error) {
      // The selection's text is gone from the page.
    }
  }

  function fillNumberedElement(number, outlineToken, text, expectedHost, expectedRole, expectedName) {
    if (typeof text !== "string" || text.length > FILL_MAXIMUM_CHARACTERS) return { refused: "too long" };
    if (!isOnTheExpectedHost(expectedHost)) return { wrongHost: true };
    const element = numberedElement(number, outlineToken);
    if (!element) return { gone: true };
    if (elementChangedSinceTheOutline(number, element, expectedRole, expectedName)) return { changed: true };
    const refusal = fillRefusal(element);
    if (refusal) return { refused: refusal };
    const tagName = element.tagName.toLowerCase();
    const maximumLength = Number(element.getAttribute("maxlength"));
    if ((tagName === "input" || tagName === "textarea") && Number.isFinite(maximumLength) && maximumLength > 0
      && text.length > maximumLength) {
      return { refused: "longer than the field takes" };
    }
    // Only a field a person could type into where it is: brought into view first when it isn't, then on top at its centre.
    if (!isWhollyInTheViewport(rectangleOf(element))) {
      element.scrollIntoView({ block: "center", inline: "center", behavior: "instant" });
    }
    if (!isOnTopForTyping(element, rectangleOf(element))) return { refused: "covered" };
    // The fill takes the keyboard focus only for itself: what the user had is put back after.
    const focusBeforeTheFill = rememberFocusAndSelection();
    element.focus();
    let holdsTheText = false;
    if (tagName === "input" || tagName === "textarea") {
      const fieldPrototype = tagName === "input" ? HTMLInputElement.prototype : HTMLTextAreaElement.prototype;
      const nativeValueSetter = Object.getOwnPropertyDescriptor(fieldPrototype, "value").set;
      nativeValueSetter.call(element, text);
      tellThePageAFieldWasFilled(element, text);
      holdsTheText = element.value === text;
    } else {
      const selection = window.getSelection();
      const wholeText = document.createRange();
      wholeText.selectNodeContents(element);
      selection.removeAllRanges();
      selection.addRange(wholeText);
      const inserted = document.execCommand("insertText", false, text);
      if (!inserted) {
        element.textContent = text;
        tellThePageAFieldWasFilled(element, text);
      }
      holdsTheText = collapseWhitespace(element.innerText || element.textContent) === collapseWhitespace(text);
    }
    putBackFocusAndSelection(focusBeforeTheFill, element);
    return {
      filled: true,
      holdsTheText,
      role: numberedOutlineRole(element),
      name: numberedOutlineName(element),
      url: location.href.slice(0, MAXIMUM_ADDRESS_LENGTH),
      documentToken: documentToken(),
    };
  }

  globalThis.elfhubReadPageMap = readPageMap;
  globalThis.elfhubReadNumberedOutline = readNumberedOutline;
  globalThis.elfhubLocateNumberedElement = locateNumberedElement;
  globalThis.elfhubUsersTurnState = usersTurnState;
  globalThis.elfhubFillNumberedElement = fillNumberedElement;
  globalThis.elfhubFillRefusal = fillRefusal;
  globalThis.elfhubSensitiveFieldKind = sensitiveFieldKind;
  globalThis.elfhubPaymentProcessorFrameHosts = PAYMENT_PROCESSOR_FRAME_HOSTS;
  // For elfhub's tests: the patterns its own classifier must match source for source.
  globalThis.elfhubSensitiveFieldPatterns = {
    password: PASSWORD_WORDS_PATTERN.source, card: CARD_WORDS_PATTERN.source, oneTimeCode: ONE_TIME_CODE_WORDS_PATTERN.source,
    identityNumber: IDENTITY_NUMBER_WORDS_PATTERN.source, bankAccount: BANK_ACCOUNT_WORDS_PATTERN.source,
    code: CODE_WORDS_PATTERN.source, postalCode: POSTAL_CODE_WORDS_PATTERN.source,
    notASecretCode: NOT_A_SECRET_CODE_WORDS_PATTERN.source, digitPattern: DIGIT_PATTERN_PATTERN.source,
  };
  globalThis.elfhubScrollElementIntoView = scrollElementIntoView;
  globalThis.elfhubReadPageOutline = readPageOutline;
  globalThis.elfhubLoadWholePage = loadWholePage;
  // The service worker's password check (runPageCode) uses this same rule, so a field the map won't show is checked too.
  globalThis.elfhubIsPasswordLike = isPasswordLike;
})();

"""#,
        "service_worker.js": #"""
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

"""#,
    ]
}
