// Prevents mobile web browsers (Android Chrome & iOS Safari) from scrolling the
// document behind Flutter's canvas when a text input focuses, and ensures Flutter's
// EngineFlutterView immediately recomputes physicalSize & viewInsets.bottom = 0
// after the virtual keyboard dismisses. External script so strict CSP holds.
(function () {
  var settleTimers = [];
  var layoutSettleTimer = null;

  function isTextInput(el) {
    if (!el) return false;
    var tag = el.tagName;
    return tag === 'INPUT' || tag === 'TEXTAREA' || el.isContentEditable === true;
  }

  function clearSettleTimers() {
    for (var i = 0; i < settleTimers.length; i++) {
      clearTimeout(settleTimers[i]);
    }
    settleTimers = [];
  }

  function resetScroll() {
    var docEl = document.documentElement;
    var body = document.body;
    if (
      window.scrollY !== 0 ||
      window.scrollX !== 0 ||
      (docEl && (docEl.scrollTop !== 0 || docEl.scrollLeft !== 0)) ||
      (body && (body.scrollTop !== 0 || body.scrollLeft !== 0))
    ) {
      window.scrollTo(0, 0);
      if (docEl) {
        docEl.scrollTop = 0;
        docEl.scrollLeft = 0;
      }
      if (body) {
        body.scrollTop = 0;
        body.scrollLeft = 0;
      }
    }
  }

  function notifyResize() {
    try {
      window.dispatchEvent(new Event('resize'));
    } catch (_) {
      // Ignore environments where Event constructor is restricted.
    }
    if (window.visualViewport && typeof window.visualViewport.dispatchEvent === 'function') {
      try {
        window.visualViewport.dispatchEvent(new Event('resize'));
      } catch (_) {
        // Ignore environments where dispatching on visualViewport is restricted.
      }
    }
  }

  function scheduleLayoutSettle() {
    if (layoutSettleTimer !== null) {
      clearTimeout(layoutSettleTimer);
    }
    layoutSettleTimer = setTimeout(function () {
      layoutSettleTimer = null;
      resetScroll();
      notifyResize();
    }, 150);
  }

  function resetViewport() {
    clearSettleTimers();
    resetScroll();
    notifyResize();
  }

  function scheduleKeyboardSettle() {
    clearSettleTimers();
    var delays = [120, 380];
    for (var i = 0; i < delays.length; i++) {
      settleTimers.push(
        setTimeout(function () {
          if (isTextInput(document.activeElement)) return;
          resetScroll();
          notifyResize();
        }, delays[i])
      );
    }
  }

  if (window.visualViewport) {
    window.visualViewport.addEventListener('resize', resetScroll, { passive: true });
    window.visualViewport.addEventListener('scroll', resetScroll, { passive: true });
  }

  window.addEventListener('scroll', resetScroll, { passive: true });
  window.addEventListener('load', scheduleLayoutSettle);
  window.addEventListener('pageshow', scheduleLayoutSettle);
  window.addEventListener('orientationchange', scheduleLayoutSettle);
  if (document.readyState === 'complete') {
    scheduleLayoutSettle();
  }

  document.addEventListener('focusin', function (event) {
    if (isTextInput(event && event.target) || isTextInput(document.activeElement)) {
      clearSettleTimers();
    }
  });

  document.addEventListener('focusout', function () {
    scheduleKeyboardSettle();
  });

  function ensureInteractiveWidget() {
    if (!document.head) return;
    var metas = document.head.querySelectorAll('meta[name="viewport"]');
    for (var i = 0; i < metas.length; i++) {
      var content = metas[i].getAttribute('content') || '';
      if (content.indexOf('interactive-widget=') === -1) {
        var next = content
          ? content + ', interactive-widget=resizes-content'
          : 'width=device-width, initial-scale=1.0, viewport-fit=cover, interactive-widget=resizes-content';
        metas[i].setAttribute('content', next);
      }
    }
  }

  ensureInteractiveWidget();
  if (typeof MutationObserver !== 'undefined' && document.head) {
    var headObserver = new MutationObserver(ensureInteractiveWidget);
    headObserver.observe(document.head, {
      childList: true,
      subtree: true,
      attributes: true,
      attributeFilter: ['content'],
    });
  }

  var root = typeof globalThis !== 'undefined' ? globalThis : window;
  root.yapResetViewport = resetViewport;
})();
