# App Store & Google Play Store Launch Guide

> **Status note (2026-12-26):** Backend, Rust core, Flutter UI, web performance overhaul, moderation reporting, Terms gate, brand icons/splash screens, native Android/iOS bridges, FFI build scripts, and mobile CI workflow are implemented and verified across Rust unit/server/WASM tests, Flutter tests, Playwright Chromium/WebKit E2E, and LiveKit calls E2E. Native `.aab` / `.ipa` store builds and end-to-end push/CallKit/Telecom verification on physical devices require your Apple Developer, Google Play, and Firebase credentials below.

This guide covers every account, credential, server variable, and store-console form needed when you are ready to connect and ship Yappitron (`tech.leafyserver.yappitron`) to the Apple App Store and Google Play Store.

---

## 1. Canonical Identifiers & Public URLs

| Item | Value |
|---|---|
| **Developer Name** | Alexander Dial |
| **Support & Abuse Email** | `alex.dial@outlook.com` |
| **Jurisdiction** | New York City, New York, United States |
| **Bundle ID / Application ID** | `tech.leafyserver.yappitron` |
| **iOS Screen-Share Extension ID** | `tech.leafyserver.yappitron.BroadcastExtension` |
| **iOS App Group** | `group.tech.leafyserver.yappitron` |
| **Production Server** | `https://yap.leafyserver.tech` |
| **Privacy Policy URL** | `https://yap.leafyserver.tech/privacy` |
| **Terms of Use / EULA URL** | `https://yap.leafyserver.tech/terms` |
| **Support URL** | `https://yap.leafyserver.tech/support` |
| **Account Deletion URL (Play)** | `https://yap.leafyserver.tech/delete-account` |
| **Child Safety Standards URL (Play)** | `https://yap.leafyserver.tech/child-safety` |
| **Apple Universal Links** | `https://yap.leafyserver.tech/.well-known/apple-app-site-association` |
| **Android App Links** | `https://yap.leafyserver.tech/.well-known/assetlinks.json` |

---

## 2. Firebase & Push / Native Call Setup (One-Time)

1. **Create a Firebase Project** in [Firebase Console](https://console.firebase.google.com) (Google Analytics is **not** needed and stays disabled in the manifest).
2. **Enable Cloud Messaging API (V1)** under Project Settings -> Cloud Messaging.
3. **Register Android App:** Package name `tech.leafyserver.yappitron`. Record:
   - `YAP_FIREBASE_ANDROID_API_KEY`
   - `YAP_FIREBASE_ANDROID_APP_ID`
   - `YAP_FIREBASE_SENDER_ID` (Project Number)
   - `YAP_FIREBASE_PROJECT_ID`
4. **Register iOS App:** Bundle ID `tech.leafyserver.yappitron`. Upload your Apple **APNs Auth Key (`.p8`)**, Key ID, and Team ID under Project Settings -> Cloud Messaging -> Apple app configuration. Record:
   - `YAP_FIREBASE_IOS_API_KEY`
   - `YAP_FIREBASE_IOS_APP_ID`
5. **Create Firebase Service Account for `yap-server`:**
   - In Google Cloud IAM -> Service Accounts, create an account with role **Firebase Cloud Messaging API Admin**.
   - Download its JSON key (`fcm-service-account.json`). Never commit it.
6. **Mount Secrets on `leafy-server` (`/home/adial/office`):**
   - Place both `fcm-service-account.json` and your Apple APNs `AuthKey_<KEYID>.p8` under `/home/adial/office/yappitron/secrets/` owned by uid `10001` with mode `0400`.
   - Mount `/home/adial/office/yappitron/secrets:/run/secrets:ro,Z` on `yappitron-gateway` in `docker-compose.yml`.
   - Add to `/home/adial/office/yappitron.env`:
     ```env
     # Push notifications (FCM v1 for messages & Android calls)
     YAP_FCM_PROJECT_ID=<your-firebase-project-id>
     YAP_FCM_SERVICE_ACCOUNT_FILE=/run/secrets/fcm-service-account.json

     # Direct APNs HTTP/2 VoIP pushes (iOS PushKit + CallKit incoming calls)
     YAP_APNS_KEY_FILE=/run/secrets/AuthKey_<KEYID>.p8
     YAP_APNS_KEY_ID=<10-char-key-id>
     YAP_APNS_TEAM_ID=<10-char-apple-team-id>
     YAP_APNS_BUNDLE_ID=tech.leafyserver.yappitron

     # Universal Links & Android App Links (/.well-known/*)
     YAP_APPLE_TEAM_ID=<10-char-apple-team-id>
     YAP_ANDROID_SHA256=<AA:BB:...:FF from Play App Signing>

     # Moderation alerts
     YAP_MODERATION_EMAIL=alex.dial@outlook.com
     ```
   - Recreate only `yappitron-gateway` (`docker compose up -d --no-deps yappitron-gateway`) and confirm `GET /api/v1/push/config` (authenticated) returns `"fcm": true, "apns_voip": true`.

---

## 3. Apple Developer & App Store Connect Checklist

### 3.1 Apple Developer Portal
- [ ] Enroll in the **Apple Developer Program** ($99/yr) and note your 10-character **Team ID**.
- [ ] Register **App ID** `tech.leafyserver.yappitron` with capabilities:
  - **Push Notifications**
  - **App Groups** (`group.tech.leafyserver.yappitron`)
  - **Associated Domains** (`applinks:yap.leafyserver.tech`)
- [ ] Register **App ID** `tech.leafyserver.yappitron.BroadcastExtension` with capability:
  - **App Groups** (`group.tech.leafyserver.yappitron`)
- [ ] Create one **APNs Authentication Key (`.p8`)** (used both in Firebase Console and directly on `yap-server` for PushKit VoIP pushes).
- [ ] Create Distribution Certificate (`.p12`) and Provisioning Profiles for `Runner` and `BroadcastExtension` (or configure Xcode Automatic Signing on a Mac).

### 3.2 Export Compliance (Custom E2EE Cryptography)
Yappitron uses custom end-to-end encryption (`openmls`, `opaque-ke`, `chacha20poly1305`, LiveKit E2EE). `Info.plist` intentionally omits `ITSAppUsesNonExemptEncryption` until you obtain an `ITSEncryptionExportComplianceCode` from App Store Connect (setting `true` without a compliance code triggers `ITMS-90592`), so you answer the Export Compliance prompt in App Store Connect when releasing builds.
- [ ] **US EAR Open-Source Notice (15 CFR 742.15(b)):** Send the one-time public-source notification email containing `https://github.com/ProbAlex/yappitron` to `crypt@bis.doc.gov` and `enc@nsa.gov` (or complete ENC self-classification if applicable).
- [ ] **France Storefront:** Either file an ANSSI encryption declaration for France or exclude France from App Store territories initially.
- [ ] **China Mainland Storefront:** CallKit is restricted in China Mainland. `YapCallKitManager.swift` automatically bypasses CallKit when `Locale.current.region?.identifier == "CN"`, or you can exclude China Mainland in App Store Connect territories.

### 3.3 App Store Connect Metadata & Questionnaires
- **Privacy Policy URL:** `https://yap.leafyserver.tech/privacy`
- **Support URL:** `https://yap.leafyserver.tech/support`
- **Screenshots:** Capture on **iPhone (6.9")** and **iPad (13" / 11" M3)** in Light/Dark mode. Ensure **no text anywhere in screenshots, title, subtitle, or keywords says "Free"** or mentions pricing (Guideline 2.3.7).
- **App Privacy Nutrition Labels:**
  - **Tracking:** No (`NSPrivacyTracking = false`, no IDFA, no ATT).
  - **Data Linked to User (App Functionality):**
    - *Contact Info -> Email Address* (signup/password reset verification; stored as keyed HMAC)
    - *Identifiers -> User ID* (username, account UUID)
    - *Identifiers -> Device ID* (device UUID, FCM/APNs push & VoIP tokens)
    - *User Content -> Messages / Photos or Videos / Audio Data / Other User Content* (end-to-end encrypted; sender-opt-in link previews and user-submitted abuse reports disclosed)
- **Age Rating & Social Media Questionnaire (Sept 2026+):** Answer honestly for private messaging / unrestricted links / user-generated content (do **not** enroll in Kids Category).
- **Privacy Report Verification (on Mac):** In Xcode, run **Product -> Archive -> Generate Privacy Report** and confirm all merged Required Reason APIs are declared.

### 3.4 Physical Device & Network Verification Before Submit
- [ ] Build with `scripts/build-ios-ffi.sh` + Xcode Archive (or `.github/workflows/release-mobile.yml`).
- [ ] Test on a physical iPhone & iPad: signup/login, EULA gate, HEIC photo sending, voice note recording/playback, E2EE video call + speaker/camera flip + Broadcast Extension screen share, APNs message push, PushKit+CallKit locked-screen call ring, Report & Block, Account Deletion.
- [ ] **IPv6 NAT64 Check (Guideline 2.5.5):** Test login, messaging, AND a LiveKit call on a macOS NAT64/IPv6-only Wi-Fi hotspot. Because `yap.leafyserver.tech` currently advertises IPv4 `LIVEKIT_NODE_IP=129.80.102.135` without TURN, verify calls connect over NAT64; if not, add an IPv6 `AAAA` record or enable LiveKit embedded TURN-TLS on port 443.

### 3.5 Draft "Notes for Review" (Paste into App Store Connect)
> **Demo Accounts (Zero Prior Devices — Avoids Multi-Device Approval Screen):**
> - Primary Reviewer Account (iPhone): Username `<reviewer_iphone>`, Password `<password>`
> - Secondary Reviewer Account (iPad / Messaging Peer): Username `<reviewer_ipad>`, Password `<password>`
> - *(Important: Create both accounts cleanly on the server or provide two separate single-device accounts so testing on both iPhone and iPad never hits the new-device approval screen! If an account already has a device, include its Recovery Key here.)*
>
> **How to Test Core Flows:**
> 1. On fresh launch, review and check the Terms of Use & Privacy Policy checkbox, then sign in with the demo account.
> 2. Tap **New message**, enter the secondary reviewer username, and send a message (live typing appears in real time once both accounts have accepted the chat).
> 3. Long-press any message or chat row to test **Report** (submits a moderation report reviewed within 24 hours; offending accounts are suspended/ejected) and **Block** (immediately hides content and notifies the developer).
> 4. Tap the phone/video icon in an accepted chat to place an end-to-end encrypted voice or video call.
> 5. Open **Settings -> Account -> Delete account** to verify in-app account deletion (note: please test deletion only after finishing other checks, or on a newly registered account).
>
> **Background Modes Justification:**
> - `audio`: Keeps active end-to-end encrypted voice/video calls and voice notes running when the screen locks or the user switches apps.
> - `voip`: Receives PushKit VoIP pushes to present incoming calls via CallKit on the Lock Screen.
> - `remote-notification`: Delivers silent call-cancellation signals so CallKit stops ringing if a caller hangs up before the call is answered.
>
> **End-to-End Encryption & UGC Moderation:**
> Messages, attachments, and call media are end-to-end encrypted using MLS (RFC 9420). Because the server cannot decrypt chats automatically, users must accept zero-tolerance Terms of Use before signing in or creating an account, all new contacts start behind a Message Request gate, blocking immediately hides content and logs a moderation event to the developer, and users can report any user or message (optionally forwarding the specific decrypted excerpt to `alex.dial@outlook.com` / our moderation queue). All reports are reviewed within 24 hours, with violating content removed where server-reachable and offending accounts permanently suspended.

---

## 4. Google Play Console Checklist

### 4.1 Signing & Build
1. Generate an **Android Upload Keystore** (keep it backed up securely — never commit):
   ```sh
   keytool -genkey -v -keystore upload-keystore.jks -keyalg RSA -keysize 2048 -validity 10000 -alias yappitron
   ```
2. For local builds, create `app/android/key.properties` (git-ignored):
   ```properties
   storeFile=/path/to/upload-keystore.jks
   storePassword=<store-password>
   keyAlias=yappitron
   keyPassword=<key-password>
   ```
   Or configure the GitHub Actions secrets in Section 5 for `.github/workflows/release-mobile.yml`.
3. Enable **Play App Signing** in Play Console and copy the **App signing key certificate SHA-256 fingerprint** into `YAP_ANDROID_SHA256` on `leafy-server` (for `/.well-known/assetlinks.json`) and into Firebase Android app settings.
4. Note: New personal Google Play developer accounts require a **14-day closed test with 12+ opted-in testers** before Production release access is unlocked.

### 4.2 Mandatory Play Console Declarations
- **Privacy Policy URL:** `https://yap.leafyserver.tech/privacy`
- **Account Deletion URL:** `https://yap.leafyserver.tech/delete-account`
- **Data Safety Form:**
  - Data collected & transferred: **Yes**
  - Encrypted in transit: **Yes** (`usesCleartextTraffic="false"`, HTTPS enforced in release builds)
  - Request data / account deletion: **Yes** (in-app + web URL above)
  - *Personal info -> Email address*: Collected, Ephemeral/Hashed, Account management + App functionality, Required
  - *Personal info -> User IDs*: Collected (username, account UUID, contacts/blocks), Account management + App functionality, Required
  - *Device or other IDs*: Collected (device UUID, FCM token / Firebase Installation ID when notifications enabled), App functionality, Optional (push opt-in)
  - *Messages / Photos / Videos / Audio / Files*: **End-to-End Encrypted** (exempt under Play E2EE rules; disclose optional user-submitted abuse reports & optional link-preview URLs in Privacy Policy)
  - Data shared with third parties: **No** (Firebase/APNs/SMTP act strictly as service providers)
- **Child Safety Standards (CSAE):**
  - Standards URL: `https://yap.leafyserver.tech/child-safety`
  - Child Safety Point of Contact: `alex.dial@outlook.com`
  - Confirm in-app reporting, zero tolerance for CSAE, and legal reporting compliance.
- **Foreground Services Declaration (Record short demo videos showing each in action):**
  - `phoneCall`: Real-time incoming/ongoing VoIP call notification (`CallStyle`) and Telecom connection management.
  - `microphone`: Keeps user-initiated live E2EE voice/video call audio active when switching apps or locking the screen.
  - `mediaProjection`: User-initiated screen sharing during an active video call (`MediaProjection` consent dialog shown every time).
- **Full-Screen Intent (`USE_FULL_SCREEN_INTENT`):** Declare core functionality as **Calling** (incoming VoIP call screen over Lock Screen).
- **App Access (Login Credentials):** Provide fresh single-device reviewer credentials (with 0 prior approved devices) so Google Play reviewers land directly in Chats rather than `LinkScreen`.
- **Target Audience & Content Rating:** Target **13+** (or 16+/18+); complete IARC rating honestly for private messaging; Ads = **No**.

---

## 5. GitHub Actions Mobile Release Secrets (`.github/workflows/release-mobile.yml`)

The workflow runs on manual `workflow_dispatch` only. Configure these repository secrets when ready:

| Secret | Platform | Purpose |
|---|---|---|
| `YAP_FIREBASE_PROJECT_ID` | Both | Firebase project ID |
| `YAP_FIREBASE_SENDER_ID` | Both | Firebase sender ID (project number) |
| `YAP_FIREBASE_ANDROID_API_KEY` | Android | Firebase Android Web API key |
| `YAP_FIREBASE_ANDROID_APP_ID` | Android | Firebase Android App ID |
| `YAP_ANDROID_KEYSTORE_BASE64` | Android | Base64-encoded upload keystore `.jks` |
| `YAP_ANDROID_KEYSTORE_PASSWORD` | Android | Keystore password |
| `YAP_ANDROID_KEY_ALIAS` | Android | Key alias |
| `YAP_ANDROID_KEY_PASSWORD` | Android | Key password |
| `YAP_FIREBASE_IOS_API_KEY` | iOS | Firebase iOS API key |
| `YAP_FIREBASE_IOS_APP_ID` | iOS | Firebase iOS App ID |
| `YAP_IOS_CERT_P12_BASE64` | iOS | Base64-encoded Apple Distribution `.p12` |
| `YAP_IOS_CERT_PASSWORD` | iOS | `.p12` password |
| `YAP_IOS_KEYCHAIN_PASSWORD` | iOS | Optional ephemeral CI keychain password |
| `YAP_IOS_PROVISIONING_PROFILE_BASE64` | iOS | Base64 `.mobileprovision` for `tech.leafyserver.yappitron` |
| `YAP_IOS_BROADCAST_PROFILE_BASE64` | iOS | Base64 `.mobileprovision` for `tech.leafyserver.yappitron.BroadcastExtension` |
| `YAP_APPLE_TEAM_ID` | iOS | 10-character Apple Team ID |
| `YAP_ASC_API_KEY_ID` / `YAP_ASC_ISSUER_ID` / `YAP_ASC_API_KEY_P8` | iOS | App Store Connect API Key for `altool` validation & TestFlight upload |

---

## 6. Operator Moderation Playbook (24-Hour SLA)

When a user reports a message/account or blocks someone, `yap-server` records the event in `moderation_reports` / `moderation_events` (and sends a non-PII alert email to `alex.dial@outlook.com` when SMTP is configured).

Inspect open reports on `leafy-server`:
```sh
docker exec yappitron-db psql -U yappitron -d yappitron -c \
  "SELECT id, reason, target_username, status, created_at, left(excerpt, 120) FROM moderation_reports WHERE status = 'open' ORDER BY created_at;"
```

Suspend/eject an offending account (blocks all logins and API calls immediately; revoke active sessions too):
```sh
docker exec yappitron-db psql -U yappitron -d yappitron -c \
  "UPDATE accounts SET suspended_at = now() WHERE username = '<offending_username>';
   DELETE FROM sessions WHERE account_id = (SELECT id FROM accounts WHERE username = '<offending_username>');
   UPDATE moderation_reports SET status = 'actioned' WHERE id = '<report_uuid>';"
```

---

## 7. Security & Privacy Follow-Ups on Your Infrastructure

1. **Rotate the `leafy-server` SSH password** and switch to an SSH key (`~/.ssh/authorized_keys`) for future deployments.
2. **VPS `frps` log level (`docs/CALLS.md`):** Raise `log.level = "warn"` on the VPS `frp` server during a maintenance window so call media client IPs are not written to systemd journal.
