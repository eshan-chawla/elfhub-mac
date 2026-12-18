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
