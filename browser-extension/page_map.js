// elfhub browser extension: page map. Injected into the page in front (isolated world).
// It reads. It writes a data-elfhub-id attribute so ids survive re-reads, scrolls an element into view when asked, and,
// only while loading a whole page for elfhub, scrolls the page and presses its own "Show more", "Load more" and "View more"
// buttons (never a link). It never types, submits or makes network requests.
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
    if (expectedHost && location.hostname.toLowerCase() !== String(expectedHost).toLowerCase()) return { wrongHost: true };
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

  globalThis.elfhubReadPageMap = readPageMap;
  globalThis.elfhubScrollElementIntoView = scrollElementIntoView;
  globalThis.elfhubReadPageOutline = readPageOutline;
  globalThis.elfhubLoadWholePage = loadWholePage;
  // The service worker's password check (runPageCode) uses this same rule, so a field the map won't show is checked too.
  globalThis.elfhubIsPasswordLike = isPasswordLike;
})();
