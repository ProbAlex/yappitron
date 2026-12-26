# Push notifications

A push tells a device that something arrived in a chat. It never carries the message, the sender's
text, or the group's name. The default banner says "New message", and a call says "Incoming call".
Tapping the banner opens the app, which fetches and decrypts the message as usual.

Pushes go only to a device that has no open connection to the server, has not muted the chat, has not blocked the sender, and
has a subscription. The sender's own devices never get one. A device gets at most one push per chat
every 3 seconds, so a burst of messages is one banner. What each party learns is written down in
[THREAT_MODEL.md](THREAT_MODEL.md#push-notifications).

## Desktop browsers (Web Push)

Nothing to set up. The server makes its VAPID key pair the first time it starts and keeps it sealed in
the database under `YAP_SERVER_SECRET`, like the login setup. The public key is available to a signed-in device at
`GET /api/v1/push/config`. Back up `YAP_SERVER_SECRET` as before: losing it loses the VAPID key too,
and every browser would need to subscribe again.

The server calls the browser vendor's push service over outbound HTTPS. Only `https` endpoints are
accepted, and never a private, loopback or local address.

## Native apps (iOS and Android, through Firebase)

Apple and Google only deliver pushes to their own apps through their own services, so the owner has
to create a Firebase project. The server then sends through Firebase Cloud Messaging (FCM). On iOS,
FCM passes the notification on to Apple (APNs). Everything below is done once, by the owner.

1. **Create the Firebase project.** In the [Firebase console](https://console.firebase.google.com),
   add a project. Google Analytics is not needed.
2. **Add the apps.** Add an Android app and an iOS app with the same bundle ids the store builds use.
   Note the values the console shows: the Web API key, the app id for each platform, the sender id
   (project number) and the project id.
3. **Enable Cloud Messaging.** In project settings, open Cloud Messaging and check that the
   Firebase Cloud Messaging API (V1) is enabled.
4. **Give FCM your Apple key.** In the Apple Developer account, create an APNs authentication key
   (a `.p8` file). Upload it in the Firebase project settings under Cloud Messaging, with its key id
   and team id. Without this, iOS devices get no pushes.
5. **Make a service account for the server.** In Google Cloud (IAM and admin, the project's service
   accounts), create one and give it the role that can send Firebase messages (Firebase Cloud
   Messaging API Admin). Create a JSON key for it and download the file. This file is a password for
   your Firebase project. Do not commit it, and do not paste it anywhere else.
6. **Put the file on the server** where only the gateway's user can read it, for example
   `/srv/yappitron/secrets/fcm-service-account.json` with mode `0400`, owned by uid `10001` (the
   gateway's user in the container).
7. **Mount it read-only** in the gateway's service. Add `:ro` for read-only, and `:z` as well on a
   host with SELinux (Fedora, RHEL), so the container may read the label:

   ```yaml
   gateway:
     volumes:
       - /srv/yappitron/secrets/fcm-service-account.json:/run/secrets/fcm-service-account.json:ro,z
   ```

8. **Set two variables** for the gateway, both or neither:

   ```
   YAP_FCM_PROJECT_ID=your-firebase-project-id
   YAP_FCM_SERVICE_ACCOUNT_FILE=/run/secrets/fcm-service-account.json
   ```

   The gateway refuses to start if only one of them is set. It reads the file at start, so restart
   the gateway after changing it.
9. **Build the app with the Firebase values.** The app reads them at build time from
   `--dart-define` (no config files are shipped):

   ```
   --dart-define=YAP_FIREBASE_API_KEY=...
   --dart-define=YAP_FIREBASE_APP_ID=...        # the app id for this platform
   --dart-define=YAP_FIREBASE_SENDER_ID=...     # the project number
   --dart-define=YAP_FIREBASE_PROJECT_ID=...
   ```

   Without these values the app shows no push setting and does nothing with FCM.

### Direct APNs VoIP pushes (iOS PushKit + CallKit incoming calls)

To ring locked iPhones and iPads like a native phone call, the gateway also supports direct HTTP/2 VoIP pushes to Apple (`api.push.apple.com` / `api.sandbox.push.apple.com`) using the same Apple `.p8` APNs authentication key:

```
YAP_APNS_KEY_FILE=/run/secrets/AuthKey_XXXXXXXXXX.p8
YAP_APNS_KEY_ID=XXXXXXXXXX
YAP_APNS_TEAM_ID=YYYYYYYYYY
YAP_APNS_BUNDLE_ID=tech.leafyserver.yappitron
```

iOS devices register their PushKit VoIP token via `PUT /api/v1/push/voip` alongside their regular FCM alert token. Incoming calls ring via PushKit + CallKit; if the caller hangs up before answer, `POST /api/v1/conversations/{id}/call/cancel` sends a regular silent background push (`call_cancel`, never a second VoIP push) to dismiss CallKit cleanly.

Android incoming calls use high-priority data-only FCM messages (`t: "call"` / `"call_cancel"`) handled natively by `YapFirebaseMessagingService`, `YapCallService`, `YapConnectionService`, and `IncomingCallActivity` (`CallStyle` full-screen ring on the `calls` channel).

### App-side steps (iOS and Android)

These are pre-wired in the Xcode and Android projects (`tech.leafyserver.yappitron`, see [STORE_LAUNCH.md](STORE_LAUNCH.md)):

- **iOS capability.** `Runner/Runner.entitlements` is linked in `project.pbxproj` with `aps-environment`, App Group `group.tech.leafyserver.yappitron`, and Associated Domains `applinks:yap.leafyserver.tech`; `Info.plist` includes `audio`, `voip`, and `remote-notification` background modes. Add your signing Team ID in Xcode or GitHub Secrets when archiving.
- **iOS deployment target.** Set to iOS 15.0 to match `firebase_messaging` 17.2.0 and SwiftPM.
- **Android.** `POST_NOTIFICATIONS`, `USE_FULL_SCREEN_INTENT`, `MANAGE_OWN_CALLS`, and `FOREGROUND_SERVICE_{PHONE_CALL,MICROPHONE,MEDIA_PROJECTION}` are declared; `YapNotificationChannels.kt` creates the `messages`, `calls`, and `ongoing_call` channels at startup, and `ic_stat_yappitron.xml` supplies the monochrome status-bar icon. Firebase auto-init is disabled until user opt-in.
- **Test a build.** Install a build that has the four `--dart-define` values, sign in, turn the switch on
  under Settings, Notifications, then send a message or start a call from a second account with the app closed.

Builds for the desktop platforms (Windows and macOS) include the Firebase plugins as well, because the
plugin registrants are generated from the same `pubspec.yaml`. Native desktop apps are not supported, and
the Firebase code does nothing there, but those builds now depend on the Firebase native SDKs.

### Checking it works

- `GET /api/v1/push/config` returns `"fcm": true` once the gateway has the service account.
- Send a message with `notify: true` from another device, with the app closed on the receiving
  phone. The banner should say "New message". If it does not, check that the app has the
  notification permission, that it registered a push token after sign-in, and that the gateway
  was restarted after the service account was mounted.
- A dead subscription or token is removed when a push to it is rejected as gone: a `404` or `410`
  from a browser push service, or `UNREGISTERED` from FCM. That is expected and needs no action.

## What the server logs

The push code writes no log lines of its own: no endpoints, no tokens, no usernames, no conversation
ids. Its HTTP errors are dropped before they could be printed, because the error text of an HTTP
client includes the address it was calling. A database failure in a push route surfaces only as the
gateway's generic internal error kind.

## Limits

- A push service may hold a push for a device that is offline: 1 hour for messages and 30 seconds for
  calls. After that, the app catches up on its own when it opens.
- Web Push endpoints are retried once on a server error or a network failure. FCM is retried once the
  same way. A `404` or `410` from a browser push service, or `UNREGISTERED` from FCM, removes the
  subscription.
- The rate limit and the list of recent call rings are held in memory. A restart forgets them, which
  at worst allows one extra push.

## Development only

`YAP_DEV_PUSH_ALLOW_HTTP=1` lets pushes reach plain `http` and private addresses. The tests use it to
talk to a fake push service on localhost. Never set it on a real server: it would let any user make
the gateway send requests into your network.
