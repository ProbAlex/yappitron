// Prevents mobile web browsers (Android Chrome & iOS Safari) from scrolling the
// document behind Flutter's canvas when a text input focuses, and ensures Flutter's
// EngineFlutterView immediately recomputes physicalSize & viewInsets.bottom = 0
// after the virtual keyboard dismisses. External script so strict CSP holds.
(function () {
  var settleTimers = [];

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

  document.addEventListener('focusin', function (event) {
    if (isTextInput(event && event.target) || isTextInput(document.activeElement)) {
      clearSettleTimers();
    }
  });

  document.addEventListener('focusout', function () {
    scheduleKeyboardSettle();
  });

  var root = typeof globalThis !== 'undefined' ? globalThis : window;
  root.yapResetViewport = resetViewport;
})();
