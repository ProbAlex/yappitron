//! Legal, store-compliance, support and Universal/App Links endpoints.
//!
//! All HTML pages use inline CSS only (compatible with `WEB_CSP`), make zero external requests,
//! execute zero JavaScript, and adapt automatically to light and dark system preferences using
//! Yappitron's Tidepool palette.

use axum::extract::State;
use axum::http::{HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Response};
use serde_json::json;

use crate::WEB_CSP;
use crate::config::DEFAULT_BUNDLE_ID;
use crate::state::AppState;

const STYLE: &str = r#":root {
  --canvas: #F7F6F2;
  --surface: #FFFFFF;
  --surface-raised: #EFEDE6;
  --text: #123330;
  --text-muted: #55655F;
  --accent: #0B6B68;
  --accent-soft: #CDEFEA;
  --on-accent-soft: #053B38;
  --divider: #E3E0D8;
  --danger: #B42318;
  --grad-start: #0B5F66;
  --grad-end: #1E4D7E;
}
@media (prefers-color-scheme: dark) {
  :root {
    --canvas: #0B1016;
    --surface: #121922;
    --surface-raised: #1B2430;
    --text: #E6EDF3;
    --text-muted: #9BA9B8;
    --accent: #63D3C6;
    --accent-soft: #0E4A47;
    --on-accent-soft: #C5F2EC;
    --divider: #222D3A;
    --danger: #FF8A80;
    --grad-start: #137079;
    --grad-end: #22478A;
  }
}
* { box-sizing: border-box; }
html { color-scheme: light dark; }
body {
  margin: 0;
  background: var(--canvas);
  color: var(--text);
  font-family: system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
  font-size: 16px;
  line-height: 1.65;
  -webkit-font-smoothing: antialiased;
}
a { color: var(--accent); text-underline-offset: 2px; }
a:hover { opacity: 0.85; }
.wrap {
  max-width: 760px;
  margin: 0 auto;
  padding: 24px 20px 64px;
}
header.top {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  justify-content: space-between;
  gap: 12px 20px;
  padding-bottom: 18px;
  margin-bottom: 24px;
  border-bottom: 1px solid var(--divider);
}
.brand {
  display: inline-flex;
  align-items: center;
  gap: 10px;
  text-decoration: none;
  color: var(--text);
  font-weight: 700;
  font-size: 1.125rem;
  letter-spacing: -0.01em;
}
.mark {
  width: 28px;
  height: 28px;
  border-radius: 8px;
  background: linear-gradient(135deg, var(--grad-start), var(--grad-end));
  display: inline-flex;
  align-items: center;
  justify-content: center;
  color: #FFFFFF;
  font-size: 0.9rem;
  font-weight: 700;
}
nav {
  display: flex;
  flex-wrap: wrap;
  gap: 6px 14px;
  font-size: 0.92rem;
}
nav a {
  text-decoration: none;
  color: var(--text-muted);
  padding: 2px 0;
}
nav a[aria-current="page"] {
  color: var(--accent);
  font-weight: 600;
}
main.card {
  background: var(--surface);
  border: 1px solid var(--divider);
  border-radius: 16px;
  padding: 32px 28px;
}
@media (max-width: 600px) {
  main.card { padding: 22px 18px; border-radius: 12px; }
}
h1 {
  margin: 0 0 6px;
  font-size: 1.75rem;
  line-height: 1.25;
  letter-spacing: -0.02em;
}
.meta {
  margin: 0 0 24px;
  color: var(--text-muted);
  font-size: 0.92rem;
}
h2 {
  margin: 28px 0 10px;
  font-size: 1.15rem;
  line-height: 1.35;
}
p { margin: 0 0 14px; }
ul, ol { margin: 0 0 16px; padding-left: 22px; }
li { margin-bottom: 8px; }
.callout {
  background: var(--accent-soft);
  color: var(--on-accent-soft);
  border-radius: 12px;
  padding: 14px 16px;
  margin: 18px 0;
  font-size: 0.95rem;
}
.callout strong { color: inherit; }
.callout a { color: inherit; font-weight: 600; }
.notice {
  background: var(--surface-raised);
  border-left: 3px solid var(--accent);
  border-radius: 0 10px 10px 0;
  padding: 12px 16px;
  margin: 18px 0;
  font-size: 0.95rem;
}
code {
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 0.9em;
  background: var(--surface-raised);
  padding: 2px 6px;
  border-radius: 5px;
}
footer {
  margin-top: 28px;
  color: var(--text-muted);
  font-size: 0.875rem;
  display: flex;
  flex-wrap: wrap;
  justify-content: space-between;
  gap: 8px 16px;
}
"#;

fn escape_html(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            _ => out.push(ch),
        }
    }
    out
}

fn nav_link(href: &str, label: &str, active: &str) -> String {
    if href == active {
        format!(r#"<a href="{href}" aria-current="page">{label}</a>"#)
    } else {
        format!(r#"<a href="{href}">{label}</a>"#)
    }
}

fn render_page(st: &AppState, active: &str, title: &str, body: &str) -> Response {
    let domain = escape_html(&st.domain);
    let email = escape_html(&st.moderation_email);
    let nav = [
        nav_link("/privacy", "Privacy", active),
        nav_link("/terms", "Terms", active),
        nav_link("/support", "Support", active),
        nav_link("/delete-account", "Delete Account", active),
        nav_link("/child-safety", "Child Safety", active),
    ]
    .join("");

    let html = format!(
        r#"<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title} — Yappitron</title>
<style>{STYLE}</style>
</head>
<body>
<div class="wrap">
  <header class="top">
    <a class="brand" href="/"><span class="mark" aria-hidden="true">Y</span><span>Yappitron</span></a>
    <nav aria-label="Legal and support">{nav}</nav>
  </header>
  <main class="card">
    {body}
  </main>
  <footer>
    <span>Yappitron &middot; https://{domain} &middot; Operated by Alexander Dial (New York, NY, USA)</span>
    <span>Contact: <a href="mailto:{email}">{email}</a></span>
  </footer>
</div>
</body>
</html>"#
    );

    let mut resp = (StatusCode::OK, html).into_response();
    let h = resp.headers_mut();
    h.insert(
        header::CONTENT_TYPE,
        HeaderValue::from_static("text/html; charset=utf-8"),
    );
    h.insert(
        header::CACHE_CONTROL,
        HeaderValue::from_static("public, max-age=3600"),
    );
    h.insert(
        header::CONTENT_SECURITY_POLICY,
        HeaderValue::from_static(WEB_CSP),
    );
    h.insert(
        header::X_CONTENT_TYPE_OPTIONS,
        HeaderValue::from_static("nosniff"),
    );
    h.insert(
        header::REFERRER_POLICY,
        HeaderValue::from_static("no-referrer"),
    );
    h.insert(header::X_FRAME_OPTIONS, HeaderValue::from_static("DENY"));
    resp
}

/// `GET /privacy` — Yappitron Privacy Policy.
pub async fn privacy(State(st): State<AppState>) -> Response {
    let domain = escape_html(&st.domain);
    let email = escape_html(&st.moderation_email);
    let body = format!(
        r#"<h1>Privacy Policy</h1>
<p class="meta">Effective date: December 2026 &middot; Service: <code>https://{domain}</code> &middot; Operator: Alexander Dial (New York City, NY, USA)</p>

<div class="callout">
  <strong>Plain summary:</strong> Yappitron is an end-to-end encrypted messenger. Your messages, live typing previews, attachments, encrypted history archive, synced settings, and voice/video calls are encrypted on your devices so the server cannot read them. We do not run analytics, ads, third-party trackers, or HTTP access logs.
</div>

<h2>1. Who operates this service</h2>
<p>Yappitron at <code>https://{domain}</code> is operated by <strong>Alexander Dial</strong>, based in New York City, New York, United States. For privacy questions or data requests, email <a href="mailto:{email}">{email}</a>.</p>

<h2>2. Account credentials &amp; verification</h2>
<ul>
  <li><strong>OPAQUE password login:</strong> Yappitron uses the OPAQUE asymmetric password-authenticated key exchange protocol. Your password never leaves your device in plaintext and is never sent to or readable by our server.</li>
  <li><strong>Ephemeral verification email:</strong> We ask for an email address only to send one-time 6-digit verification codes during sign-up and password reset. We do <em>not</em> store your plaintext email address in our database; we store only a server-keyed cryptographic HMAC-SHA256 hash of the normalized address to prevent duplicate accounts and enable password recovery.</li>
  <li><strong>Usernames:</strong> You choose a lowercase username (3&ndash;24 characters) used for exact-match contact discovery, subject to your in-app privacy settings.</li>
</ul>

<h2>3. End-to-end encrypted content</h2>
<p>Conversations use Messaging Layer Security (MLS). The server stores and relays only opaque ciphertext and sequence numbers for:</p>
<ul>
  <li>Chat messages and reactions (the server records no sender ID or timestamp on message rows),</li>
  <li>Live typing previews (relayed transiently in memory, never stored),</li>
  <li>Encrypted file, photo, video, and voice attachments,</li>
  <li>Your per-account encrypted message history archive and synced encrypted settings (sealed under keys derived on your devices),</li>
  <li>Voice and video call media (encrypted end-to-end with keys derived from your MLS group).</li>
</ul>

<h2>4. Metadata necessarily known to operate the service</h2>
<p>To deliver encrypted messages and protect the service from abuse, the server must process limited operational metadata:</p>
<ul>
  <li><strong>Account &amp; device records:</strong> your username, keyed email hash, registered device IDs, device labels (for example, &ldquo;iPhone&rdquo;), approval/revocation status, and active session tokens (stored hashed).</li>
  <li><strong>Conversation structure:</strong> conversation IDs, whether a conversation is a direct chat or group, member accounts and membership states (invited, joined, declined, left, removed), and per-device delivery cursors.</li>
  <li><strong>Contacts, blocks &amp; notification preferences:</strong> accounts you have blocked, who may send you message requests or group invites, per-device muted conversation IDs, and whether you opted in to show sender usernames on push banners.</li>
  <li><strong>Transient network addresses:</strong> IP addresses are used strictly in volatile RAM for short-lived rate limiting (such as limiting verification codes and login attempts). IP addresses are never written to the database or log files.</li>
  <li><strong>Calls (LiveKit SFU):</strong> when you join a voice or video call, the gateway mints a short-lived room token keyed to your device ID and an opaque HMAC-derived room name. Media itself remains end-to-end encrypted.</li>
  <li><strong>Strict no-logging posture:</strong> HTTP access logs, database query logs, IP logs, usernames, email addresses, tokens, and conversation IDs are not logged.</li>
</ul>

<h2>5. Optional link previews</h2>
<p>Link previews are opt-in on the sender&rsquo;s device. If a sender enables link previews and posts a URL, the gateway fetches that public web page server-side without forwarding user cookies or account identifiers, extracts the page title, description, site name, and thumbnail image, and returns them to the sender so the sender&rsquo;s device can include them inside the encrypted message. Recipients never contact the linked website directly.</p>

<h2>6. Push notification services</h2>
<p>If you turn on notifications, Yappitron delivers wake-up pings through your platform&rsquo;s push provider:</p>
<ul>
  <li><strong>Web Push (browsers):</strong> Push payloads are encrypted end-to-end to your browser&rsquo;s P-256 key (RFC 8291) so the browser vendor&rsquo;s push service cannot read them.</li>
  <li><strong>Google Firebase Cloud Messaging (FCM) &amp; Apple Push Notification service (APNs / VoIP):</strong> These services receive your device push token, delivery timing, generic notification text (&ldquo;New message&rdquo; or &ldquo;Incoming call&rdquo;), and the opaque conversation ID so tapping the alert opens the right chat. Message text is never included. Your sender&rsquo;s username is included only if you explicitly enable &ldquo;Show sender on notifications&rdquo; in settings.</li>
</ul>

<h2>7. User-submitted abuse reports</h2>
<p>Because the server cannot read encrypted chats, reporting an abusive user or message is voluntary and user-initiated. If you submit a report in-app or by email, the server stores the report details you submit&mdash;including any decrypted message excerpt you choose to attach&mdash;so the developer can review it within 24 hours, take enforcement action (including account suspension/ejection), and comply with applicable law. Blocking a user also records a minimal moderation event so the developer can monitor abuse patterns.</p>

<h2>8. Data retention &amp; account deletion</h2>
<p>You may permanently delete your account at any time from Settings or by following the instructions on our <a href="/delete-account">Account Deletion page</a>. Deleting your account immediately deletes your account record, devices, sessions, key packages, encrypted archive, uploaded encrypted attachments, synced settings, blocks, and push subscriptions from our servers. Copies of messages already delivered and decrypted on other participants&rsquo; devices remain on those devices because Yappitron does not control peers&rsquo; local storage.</p>

<h2>9. Children&rsquo;s privacy</h2>
<p>Yappitron is intended only for people aged <strong>13 and older</strong> (or <strong>16 and older</strong> where required by local law, including in the EEA and UK). We do not knowingly collect personal data from anyone below the applicable minimum age. See our <a href="/child-safety">Child Safety Standards</a> for more information.</p>

<h2>10. Changes &amp; contact</h2>
<p>If we make material changes to this policy, we will update this page and its effective date. Questions or requests can be sent to <a href="mailto:{email}">{email}</a>.</p>"#
    );
    render_page(&st, "/privacy", "Privacy Policy", &body)
}

/// `GET /terms` — Yappitron Terms of Use / EULA.
pub async fn terms(State(st): State<AppState>) -> Response {
    let domain = escape_html(&st.domain);
    let email = escape_html(&st.moderation_email);
    let body = format!(
        r#"<h1>Terms of Use (EULA)</h1>
<p class="meta">Effective date: December 2026 &middot; Service: <code>https://{domain}</code> &middot; Operator: Alexander Dial (New York City, NY, USA)</p>

<p>By creating an account or using the Yappitron apps or web client at <code>https://{domain}</code>, you agree to these Terms of Use and our <a href="/privacy">Privacy Policy</a>.</p>

<h2>1. Eligibility</h2>
<p>You must be at least <strong>13 years old</strong> to use Yappitron, or at least <strong>16 years old</strong> if you live in the European Economic Area (EEA), the United Kingdom, or another jurisdiction where local law requires a higher minimum age for digital consent.</p>

<h2>2. Zero tolerance for objectionable content &amp; abusive behavior</h2>
<div class="notice">
  <strong>Zero-Tolerance Policy:</strong> Yappitron has <strong>zero tolerance</strong> for objectionable content or abusive users. Violating these rules results in immediate enforcement, up to and including permanent account ban and ejection from the service.
</div>
<p>You agree that you will <strong>never</strong> use Yappitron to send, share, solicit, or facilitate:</p>
<ul>
  <li><strong>Child Sexual Abuse Material (CSAM) or Child Sexual Abuse and Exploitation (CSAE)</strong> of any kind (see our <a href="/child-safety">Child Safety Standards</a>),</li>
  <li><strong>Harassment, stalking, bullying, or targeted abuse</strong> of any person,</li>
  <li><strong>Credible threats of violence, self-harm encouragement, or doxxing</strong>,</li>
  <li><strong>Hate speech</strong> or content promoting violence or hatred against protected groups,</li>
  <li><strong>Nonconsensual intimate imagery (NCII)</strong> or sexual extortion,</li>
  <li><strong>Spam, phishing, scams, malware, or automated abuse</strong> of the platform or its infrastructure,</li>
  <li>Any content or conduct that is illegal under applicable U.S. federal, New York state, or local law.</li>
</ul>

<h2>3. Reporting, blocking &amp; 24-hour moderation commitment</h2>
<ul>
  <li><strong>In-app reporting:</strong> You can report objectionable content or abusive users directly inside the app (and optionally attach a decrypted message excerpt) or by emailing <a href="mailto:{email}">{email}</a>.</li>
  <li><strong>24-hour SLA:</strong> The developer reviews and acts on valid reports within <strong>24 hours</strong> by removing offending content where server-reachable and <strong>ejecting (suspending or permanently banning) the offending account</strong>.</li>
  <li><strong>Blocking notifies the developer:</strong> You can block any user at any time. Blocking immediately prevents new conversations, group invitations, and notifications from that account, and automatically records a moderation notification event for the developer so abusive behavior can be reviewed and acted upon.</li>
</ul>

<h2>4. Your account &amp; security</h2>
<p>You are responsible for safeguarding your password, devices, and recovery key. Because Yappitron is end-to-end encrypted, we cannot recover lost encryption keys or decrypt your message archive on your behalf. You may delete your account at any time; see <a href="/delete-account">Account Deletion</a>.</p>

<h2>5. Open-source license</h2>
<p>The Yappitron client and server software is free and open-source software licensed under the <strong>GNU Affero General Public License v3.0 or later (AGPLv3)</strong>. Your rights to copy, study, modify, and redistribute the source code are governed by the AGPLv3 license included with the repository; these Terms govern your use of the hosted service operated at <code>https://{domain}</code>.</p>

<h2>6. Availability, disclaimer &amp; limitation of liability</h2>
<p>Yappitron is provided on an &ldquo;as is&rdquo; and &ldquo;as available&rdquo; basis without warranties of any kind, express or implied. To the fullest extent permitted by law, Alexander Dial is not liable for indirect, incidental, special, consequential, or punitive damages, or loss of data arising out of your use of or inability to use the service.</p>

<h2>7. Termination</h2>
<p>We may suspend or permanently terminate accounts that violate these Terms, pose a safety or security risk, or are subject to valid abuse reports, with or without prior notice.</p>

<h2>8. Governing law &amp; venue</h2>
<p>These Terms are governed by the laws of the <strong>State of New York, United States</strong>, without regard to conflict-of-law principles. Any dispute arising out of these Terms or the service shall be brought in the state or federal courts located in New York County (New York City), New York.</p>

<h2>9. Contact</h2>
<p>Questions, legal notices, and abuse reports may be sent to Alexander Dial at <a href="mailto:{email}">{email}</a>.</p>"#
    );
    render_page(&st, "/terms", "Terms of Use", &body)
}

/// `GET /support` — Support & Contact page.
pub async fn support(State(st): State<AppState>) -> Response {
    let domain = escape_html(&st.domain);
    let email = escape_html(&st.moderation_email);
    let body = format!(
        r#"<h1>Support &amp; Contact</h1>
<p class="meta">Yappitron at <code>https://{domain}</code> &middot; Developer: Alexander Dial</p>

<div class="callout">
  <strong>Direct support &amp; abuse contact:</strong> Email <a href="mailto:{email}">{email}</a>. Abuse and safety reports are reviewed and acted upon within 24 hours.
</div>

<h2>Account &amp; app help</h2>
<ul>
  <li><strong>Password reset:</strong> Use &ldquo;Forgot password&rdquo; on the sign-in screen to receive a 6-digit reset code at the email address you verified during sign-up.</li>
  <li><strong>Linking a new device:</strong> Sign in on your new device, then approve it from an already signed-in device under Settings &rarr; Devices and compare the verification fingerprint.</li>
  <li><strong>Lost all devices:</strong> Sign in on a new device and enter your saved recovery key to restore access to your encrypted history archive and revoke lost devices.</li>
  <li><strong>Deleting your account:</strong> Open Settings &rarr; Account &rarr; Delete account, or review the steps on our <a href="/delete-account">Account Deletion page</a>.</li>
</ul>

<h2>Reporting abuse or objectionable content</h2>
<p>If someone sends you abusive, harassing, or objectionable content:</p>
<ol>
  <li><strong>Block the user immediately</strong> from the conversation menu or profile. Blocking stops further requests and notifies the developer.</li>
  <li><strong>Submit a report in-app</strong> from the conversation or message menu, choosing a reason and optionally including an excerpt.</li>
  <li>Or email <a href="mailto:{email}">{email}</a> with the offending username and any relevant details. Reports are acted on within 24 hours.</li>
</ol>

<h2>Security disclosures</h2>
<p>If you discover a security vulnerability in Yappitron&rsquo;s cryptography, mobile apps, web client, or server, please report it privately to <a href="mailto:{email}">{email}</a> before public disclosure so it can be fixed promptly.</p>

<h2>Policies</h2>
<ul>
  <li><a href="/privacy">Privacy Policy</a></li>
  <li><a href="/terms">Terms of Use (EULA)</a></li>
  <li><a href="/delete-account">Account &amp; Data Deletion</a></li>
  <li><a href="/child-safety">Child Safety Standards (CSAE Policy)</a></li>
</ul>"#
    );
    render_page(&st, "/support", "Support", &body)
}

/// `GET /delete-account` — Google Play Account Deletion public URL.
pub async fn delete_account(State(st): State<AppState>) -> Response {
    let domain = escape_html(&st.domain);
    let email = escape_html(&st.moderation_email);
    let body = format!(
        r#"<h1>Account &amp; Data Deletion</h1>
<p class="meta">Yappitron &middot; <code>https://{domain}</code></p>

<p>You can permanently delete your Yappitron account and all associated server-side data at any time&mdash;either directly inside the mobile app (iOS / Android) or through the web app.</p>

<h2>How to delete your account immediately</h2>
<ol>
  <li>Open Yappitron on your phone or visit <a href="https://{domain}/">https://{domain}/</a> and sign in.</li>
  <li>Open <strong>Settings &rarr; Account &rarr; Delete account</strong>.</li>
  <li>Type your username to confirm permanent deletion and submit.</li>
</ol>

<h2>What is deleted immediately</h2>
<p>When you confirm deletion, the server deletes the following data immediately and permanently:</p>
<ul>
  <li>Your account record (username, keyed email hash, and OPAQUE login record),</li>
  <li>All registered devices, active login sessions, and device link bundles,</li>
  <li>All uploaded MLS key packages, pending welcomes, and delivery cursors,</li>
  <li>Your entire encrypted message history archive,</li>
  <li>All encrypted media attachments (photos, videos, voice notes, files) uploaded by your account,</li>
  <li>Your synced encrypted settings and account recovery key record,</li>
  <li>Your block list, conversation memberships (and any conversations with no remaining members),</li>
  <li>All Web Push, FCM, and APNs VoIP push subscriptions for your devices.</li>
</ul>

<h2>What cannot be deleted remotely</h2>
<ul>
  <li><strong>Copies on peers&rsquo; devices:</strong> Because Yappitron is end-to-end encrypted, messages and files that were already delivered to and decrypted on another participant&rsquo;s device live on their device and cannot be remotely erased by our server.</li>
  <li><strong>Legal / safety records:</strong> Minimal moderation records may be retained only where required by applicable law (such as statutory CSAM reporting obligations).</li>
</ul>

<h2>Unable to access the app?</h2>
<p>If you cannot sign in to delete your account yourself, email <a href="mailto:{email}">{email}</a> with your username and a deletion request. We will verify ownership and assist with permanent account removal.</p>"#
    );
    render_page(&st, "/delete-account", "Account Deletion", &body)
}

/// `GET /child-safety` — Google Play Child Safety Standards (CSAE Policy).
pub async fn child_safety(State(st): State<AppState>) -> Response {
    let domain = escape_html(&st.domain);
    let email = escape_html(&st.moderation_email);
    let body = format!(
        r#"<h1>Child Safety Standards (CSAE Policy)</h1>
<p class="meta">Yappitron &middot; <code>https://{domain}</code> &middot; Operator: Alexander Dial (New York City, NY, USA)</p>

<div class="notice">
  <strong>Zero Tolerance for CSAM &amp; CSAE:</strong> Yappitron strictly prohibits Child Sexual Abuse Material (CSAM) and Child Sexual Abuse and Exploitation (CSAE) in any form. Any account found to be involved in CSAM or CSAE is immediately and permanently banned and reported to the appropriate authorities.
</div>

<h2>1. Minimum age requirement</h2>
<p>Yappitron is restricted to users aged <strong>13 years and older</strong>, or <strong>16 years and older</strong> where required by local law (including the European Economic Area and the United Kingdom). Accounts identified as belonging to underage users are removed.</p>

<h2>2. Safeguards &amp; in-app user controls</h2>
<ul>
  <li><strong>No public discovery or feeds:</strong> Yappitron has no public profiles, searchable directories, or open public rooms. Someone can only contact you if they know your exact username and your privacy settings allow it.</li>
  <li><strong>Message-request gating &amp; privacy controls:</strong> New contacts are placed in a separate message-request queue with strict message limits until accepted, and users can disable incoming message requests or group invitations altogether in Settings &rarr; Privacy.</li>
  <li><strong>In-app reporting &amp; blocking:</strong> Users can report suspected CSAM/CSAE directly inside the app using the dedicated <code>csae</code> report category and immediately block the offending user. Blocking stops further contact and automatically records a moderation notification event for the developer.</li>
</ul>

<h2>3. Child Safety Point of Contact</h2>
<p>Yappitron&rsquo;s designated Child Safety Point of Contact is:</p>
<div class="callout">
  <strong>Alexander Dial</strong><br>
  Email: <a href="mailto:{email}">{email}</a><br>
  Location: New York City, New York, United States
</div>

<h2>4. Enforcement &amp; reporting to authorities</h2>
<p>Upon receiving a report of suspected CSAM or CSAE (in-app or via email):</p>
<ol>
  <li>We review the report urgently (within 24 hours, and immediately upon receipt for CSAE reports).</li>
  <li>We immediately suspend and permanently eject/ban the offending account from the service.</li>
  <li>We preserve relevant report evidence and report confirmed or apparent CSAM/CSAE to the <strong>National Center for Missing &amp; Exploited Children (NCMEC)</strong> via the CyberTipline and cooperate with law enforcement agencies as required by 18 U.S.C. &sect; 2258A and other applicable laws.</li>
</ol>"#
    );
    render_page(&st, "/child-safety", "Child Safety Standards", &body)
}

fn well_known_json(value: serde_json::Value) -> Response {
    let mut resp = (StatusCode::OK, value.to_string()).into_response();
    let h = resp.headers_mut();
    h.insert(
        header::CONTENT_TYPE,
        HeaderValue::from_static("application/json"),
    );
    h.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-cache"));
    h.insert(
        header::X_CONTENT_TYPE_OPTIONS,
        HeaderValue::from_static("nosniff"),
    );
    resp
}

/// `GET /.well-known/apple-app-site-association` — iOS Universal Links for `/@*`.
pub async fn apple_app_site_association(State(st): State<AppState>) -> Response {
    let details = match st.apple_team_id.as_deref() {
        Some(team_id) => json!([
            {
                "appIDs": [format!("{team_id}.{DEFAULT_BUNDLE_ID}")],
                "components": [
                    { "/": "/@*" }
                ]
            }
        ]),
        None => json!([]),
    };
    well_known_json(json!({
        "applinks": {
            "details": details
        }
    }))
}

/// `GET /.well-known/assetlinks.json` — Android App Links for `tech.leafyserver.yappitron`.
pub async fn assetlinks(State(st): State<AppState>) -> Response {
    let body = if st.android_sha256.is_empty() {
        json!([])
    } else {
        json!([
            {
                "relation": ["delegate_permission/common.handle_all_urls"],
                "target": {
                    "namespace": "android_app",
                    "package_name": DEFAULT_BUNDLE_ID,
                    "sha256_cert_fingerprints": st.android_sha256.as_ref()
                }
            }
        ])
    };
    well_known_json(body)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn html_escaping_handles_all_special_chars() {
        assert_eq!(
            escape_html(r#"<script>"a" & 'b'</script>"#),
            "&lt;script&gt;&quot;a&quot; &amp; &#39;b&#39;&lt;/script&gt;"
        );
    }
}
