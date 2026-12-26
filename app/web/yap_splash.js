// Removes the HTML splash in index.html once Flutter has drawn its first frame. Flutter dispatches
// a `flutter-first-frame` event on the window after that frame. The splash fades out, then goes.
// On slow or dropped mobile connections, shows calm progress text and a reload button instead of
// vanishing to an empty screen. Kept as an external file so the strict Content-Security-Policy holds.
(function () {
  var splash = document.getElementById('yap-splash');
  if (!splash) return;
  var statusEl = document.getElementById('yap-splash-status');
  var retryEl = document.getElementById('yap-splash-retry');

  var removed = false;
  var timers = [];

  function clearTimers() {
    for (var i = 0; i < timers.length; i++) clearTimeout(timers[i]);
    timers = [];
  }

  function showStatus(text, showRetry) {
    if (removed) return;
    if (statusEl) {
      statusEl.textContent = text;
      statusEl.classList.add('yap-visible');
    }
    if (retryEl && showRetry) {
      retryEl.hidden = false;
    }
  }

  function remove() {
    if (removed) return;
    removed = true;
    clearTimers();
    splash.classList.add('yap-gone');
    setTimeout(function () {
      if (splash.parentNode) splash.parentNode.removeChild(splash);
    }, 300);
  }

  if (retryEl) {
    retryEl.addEventListener('click', function () {
      window.location.reload();
    });
  }

  window.addEventListener('flutter-first-frame', remove, { once: true });
  window.addEventListener('yap-boot-error', function () {
    showStatus('Could not load Yappitron. Check your connection and try again.', true);
  });

  timers.push(setTimeout(function () {
    showStatus('Still loading\u2026', false);
  }, 8000));

  timers.push(setTimeout(function () {
    showStatus('Taking longer than usual on a slow connection\u2026', true);
  }, 18000));

  // If flutter-first-frame was somehow missed after Flutter mounted its view, dismiss safely.
  timers.push(setTimeout(function () {
    if (document.querySelector('flt-glass-pane, flutter-view')) {
      remove();
    } else {
      showStatus('Still waiting for the app to load. Tap Reload to try again.', true);
    }
  }, 45000));
})();
