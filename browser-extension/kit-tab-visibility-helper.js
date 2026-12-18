// elfhub browser extension: the visibility helper for a kit command's hidden tab.
// Fixed code shipped with the extension: it holds no kit code and makes no request. The service worker runs it in the page's
// own world, at the commit of each page load in the tab's top frame, and only in a tab the extension opened hidden for a kit
// command (in the background or in a minimized window of its own): never a tab of the user's, never a page shown in a small
// window of its own, never one in front. Chrome barely draws a tab out of sight, and many lists load more only while the page
// says it is visible or while their last item is seen; so here the page reads as visible (document.visibilityState is
// "visible", document.hidden is false), and while the tab is really out of sight, every element the page's own
// IntersectionObservers watch is reported to them as in view: when they start watching it, and every 500 ms after.
(() => {
  const HELPER_MARK = Symbol.for("elfhub.kitTabVisibilityHelper");
  if (globalThis[HELPER_MARK] === true) return;
  Object.defineProperty(globalThis, HELPER_MARK, { value: true });

  const REPORT_INTERVAL_MILLISECONDS = 500;
  const documentPrototype = Document.prototype;
  const realVisibilityStateGetter = (Object.getOwnPropertyDescriptor(documentPrototype, "visibilityState") || {}).get;
  // Whether the tab is really out of sight, read through Chrome's own getter, which the lines below hide from the page.
  const documentIsReallyHidden = () => {
    try {
      return typeof realVisibilityStateGetter === "function" && realVisibilityStateGetter.call(document) === "hidden";
    } catch (error) {
      return false;
    }
  };
  Object.defineProperty(documentPrototype, "visibilityState", { configurable: true, enumerable: true, get() { return "visible"; } });
  Object.defineProperty(documentPrototype, "hidden", { configurable: true, enumerable: true, get() { return false; } });

  const RealIntersectionObserver = globalThis.IntersectionObserver;
  if (typeof RealIntersectionObserver !== "function") return;
  // Taken now, so a page that replaces the timers later doesn't change when the reports come.
  const startTimeout = globalThis.setTimeout.bind(globalThis);
  const startInterval = globalThis.setInterval.bind(globalThis);
  const stopInterval = globalThis.clearInterval.bind(globalThis);
  const currentTime = () => (typeof performance !== "undefined" && typeof performance.now === "function" ? performance.now() : Date.now());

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

  // Each observer's callback, the elements it watches, and its 500 ms timer (null while it watches nothing).
  const watchStateByObserver = new WeakMap();

  const reportInView = (observer, targets) => {
    const watchState = watchStateByObserver.get(observer);
    if (!watchState || !documentIsReallyHidden()) return;
    const watchedTargets = targets.filter((target) => watchState.targets.has(target));
    if (watchedTargets.length === 0) return;
    try {
      watchState.callback.call(observer, watchedTargets.map(entryInView), observer);
    } catch (error) {
      // The page's own callback failed; the next report tries again.
    }
  };

  const stopReporting = (watchState) => {
    if (watchState.timer !== null) {
      stopInterval(watchState.timer);
      watchState.timer = null;
    }
  };

  class IntersectionObserver extends RealIntersectionObserver {
    constructor(callback, options) {
      super(callback, options);
      watchStateByObserver.set(this, { callback, targets: new Set(), timer: null });
    }

    observe(target) {
      super.observe(target);
      const watchState = watchStateByObserver.get(this);
      if (!watchState) return;
      watchState.targets.add(target);
      // As a real observer does, the first report comes a moment after it starts watching.
      startTimeout(() => reportInView(this, [target]), 0);
      if (watchState.timer === null) {
        watchState.timer = startInterval(() => reportInView(this, Array.from(watchState.targets)), REPORT_INTERVAL_MILLISECONDS);
      }
    }

    unobserve(target) {
      super.unobserve(target);
      const watchState = watchStateByObserver.get(this);
      if (!watchState) return;
      watchState.targets.delete(target);
      if (watchState.targets.size === 0) stopReporting(watchState);
    }

    disconnect() {
      super.disconnect();
      const watchState = watchStateByObserver.get(this);
      if (!watchState) return;
      watchState.targets.clear();
      stopReporting(watchState);
    }
  }

  globalThis.IntersectionObserver = IntersectionObserver;
})();
