// Removes the HTML splash in index.html once Flutter has drawn its first frame. Flutter dispatches
// a `flutter-first-frame` event on the window after that frame. The splash fades out, then goes.
// Kept as an external file because the page's Content-Security-Policy forbids inline scripts.
(function () {
  var splash = document.getElementById('yap-splash');
  if (!splash) return;

  var removed = false;
  function remove() {
    if (removed) return;
    removed = true;
    splash.classList.add('yap-gone');
    setTimeout(function () {
      if (splash.parentNode) splash.parentNode.removeChild(splash);
    }, 300);
  }

  window.addEventListener('flutter-first-frame', remove, { once: true });
  // If the event were ever missed, do not leave the splash on screen for good.
  setTimeout(remove, 30000);
})();
