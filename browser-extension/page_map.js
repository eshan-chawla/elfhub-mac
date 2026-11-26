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
