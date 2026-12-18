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
