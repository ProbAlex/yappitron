// Yappitron service worker. It shows desktop notifications for pushes and handles a click on one.
//
// It handles `push` and `notificationclick` ONLY. It must never get a fetch listener: a fetch
// listener would serve every page and file through this worker, and an update of the app would
// then keep showing the old build until the worker itself changed (the stale-app bug). The app
// files are revalidated on every load by the server (no-cache), which is what keeps them current.
//
// A push carries no message text. Its JSON is {t: "msg" | "call", c: chat id, f?: sender name}.
// Nothing about a message is ever put into a notification or logged here.

const TITLE = 'Yappitron';
const ICON = '/icons/Icon-192.png';

function parsePush(event) {
  let data = null;
  try {
    data = event.data ? event.data.json() : null;
  } catch (_) {
    data = null;
  }
  if (!data || typeof data !== 'object') data = {};
  const call = data.t === 'call';
  const chat = typeof data.c === 'string' && data.c.length > 0 && data.c.length <= 128 ? data.c : '';
  const sender = typeof data.f === 'string' && data.f.length > 0 && data.f.length <= 128 ? data.f : '';
  return { call, chat, sender };
}

async function onPush(event) {
  const { call, chat, sender } = parsePush(event);
  const windows = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
  // The person is looking at the app: the open chat shows the message, no banner needed.
  if (windows.some((w) => w.visibilityState === 'visible' && w.focused)) return;
  await self.registration.showNotification(sender || TITLE, {
    body: call ? 'Incoming call' : 'New message',
    tag: chat || 'yappitron',
    renotify: true,
    data: { c: chat },
    icon: ICON,
    requireInteraction: call,
  });
}

async function onClick(event) {
  event.notification.close();
  const chat = event.notification.data && typeof event.notification.data.c === 'string'
    ? event.notification.data.c
    : '';
  const windows = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
  const target = windows.find((w) => w.visibilityState === 'visible') || windows[0];
  if (target) {
    await target.focus();
    target.postMessage({ type: 'open-chat', c: chat });
    return;
  }
  await self.clients.openWindow(chat ? '/?open=' + encodeURIComponent(chat) : '/');
}

self.addEventListener('push', (event) => {
  event.waitUntil(onPush(event));
});

self.addEventListener('notificationclick', (event) => {
  event.waitUntil(onClick(event));
});
