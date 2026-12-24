//! Push notifications (docs/PUSH.md, docs/V3_PLAN.md 10.4).
//!
//! A push says that something arrived and for which chat, never what it says. It goes to a device
//! that has a subscription, no live WebSocket, and has not muted the chat. Sending happens in the
//! background, so a message is never delayed or failed by a push service.
//!
//! What the push services learn: that a device got a ping and when. Web Push payloads are encrypted
//! for the browser, so the push service sees only the ciphertext. FCM and APNs see the notification
//! fields in clear: "New message", the chat id in `data`, and the sender's username only when that
//! device's owner turned `show_sender` on.
//!
//! Logging: nothing in this module logs an endpoint, a token, a username or a conversation id.

pub mod fcm;
pub mod webpush;

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use axum::Json;
use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use reqwest::redirect::Policy;
use serde::Deserialize;
use serde_json::{Map, Value, json};
use sqlx::PgPool;
use url::Url;
use uuid::Uuid;

use crate::auth;
use crate::chat;
use crate::error::ApiError;
use crate::previews;
use crate::secrets::Secrets;
use crate::state::AppState;
use fcm::{Fcm, Notice};
use webpush::{Unreachable, Vapid};

type ApiResult<T> = Result<T, ApiError>;

/// Largest number of muted chats one subscription may carry.
const MAX_MUTED: usize = 500;
const MAX_ENDPOINT_LEN: usize = 2048;
const MAX_TOKEN_LEN: usize = 4096;
/// How long a Web Push service may hold a message for an offline browser.
const MESSAGE_TTL_SECS: u32 = 3600;
/// A call that is not answered in this time is not worth ringing.
const CALL_TTL_SECS: u32 = 30;
/// One push per device per chat per kind within this window; the rest are dropped.
const RATE_WINDOW: Duration = Duration::from_secs(3);
/// How long a call ring is remembered, so people who join the same call do not ring it again.
const RING_MEMORY: Duration = Duration::from_secs(15 * 60);
const VAPID_KEY: &str = "vapid_key_v1";

/// What a push service answered (or could not).
#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub enum Outcome {
    Delivered,
    /// The subscription is dead (404/410 from Web Push, UNREGISTERED from FCM): delete it.
    Gone,
    /// A server error or a network failure: try once more.
    Retry,
    Failed,
}

/// Options that differ between production and tests. Production uses the defaults.
#[derive(Default)]
pub struct PushOptions {
    /// DEVELOPMENT ONLY (`YAP_DEV_PUSH_ALLOW_HTTP=1`): allow plain http and private addresses for
    /// Web Push endpoints, so tests can run a fake push service on localhost.
    pub allow_http: bool,
    /// Native push through FCM; `None` leaves it off.
    pub fcm: Option<Fcm>,
}

pub struct Push {
    vapid: Arc<Vapid>,
    /// The VAPID `sub` claim: the operator's site, never an email address.
    sub: String,
    allow_http: bool,
    client: reqwest::Client,
    fcm: Option<Arc<Fcm>>,
    /// (conversation, call id) pairs already rung, with when.
    rings: Mutex<HashMap<(Uuid, Vec<u8>), Instant>>,
}

impl Push {
    pub fn new(vapid: Arc<Vapid>, domain: &str, opts: PushOptions) -> Self {
        Self {
            vapid,
            sub: format!("https://{domain}"),
            allow_http: opts.allow_http,
            client: previews::guarded_client(
                opts.allow_http,
                Policy::none(),
                Duration::from_secs(5),
            ),
            fcm: opts.fcm.map(Arc::new),
            rings: Mutex::new(HashMap::new()),
        }
    }

    pub fn vapid(&self) -> Arc<Vapid> {
        self.vapid.clone()
    }

    /// True the first time a call id is seen in a conversation. Joining an existing call must not
    /// ring everyone again.
    pub fn first_ring(&self, conversation: Uuid, call_id: &[u8]) -> bool {
        let now = Instant::now();
        let mut rings = self.rings.lock().unwrap();
        if rings.len() > 10_000 {
            rings.retain(|_, at| now.duration_since(*at) < RING_MEMORY);
        }
        let key = (conversation, call_id.to_vec());
        match rings.get(&key) {
            Some(at) if now.duration_since(*at) < RING_MEMORY => false,
            _ => {
                rings.insert(key, now);
                true
            }
        }
    }
}

/// The VAPID key pair: made on first start and kept sealed in `server_config`, like the OPAQUE
/// setup, so every gateway node and every restart uses the same key.
pub async fn load_or_create_vapid(db: &PgPool, secrets: &Secrets) -> Result<Vapid, String> {
    let fetch = || async {
        sqlx::query_scalar::<_, Vec<u8>>("SELECT value FROM server_config WHERE key = $1")
            .bind(VAPID_KEY)
            .fetch_optional(db)
            .await
            .map_err(|e| format!("reading server_config: {e}"))
    };
    if fetch().await?.is_none() {
        let fresh = Vapid::generate();
        // ON CONFLICT: two gateways starting at once; the first insert wins.
        sqlx::query(
            "INSERT INTO server_config (key, value) VALUES ($1, $2) ON CONFLICT (key) DO NOTHING",
        )
        .bind(VAPID_KEY)
        .bind(secrets.seal(&fresh.scalar()))
        .execute(db)
        .await
        .map_err(|e| format!("writing server_config: {e}"))?;
    }
    let sealed = fetch().await?.ok_or("server_config row vanished")?;
    let bytes = secrets
        .open(&sealed)
        .ok_or("cannot open stored VAPID key: wrong YAP_SERVER_SECRET?")?;
    Vapid::from_scalar(&bytes).map_err(|e| e.to_string())
}

// ---------------------------------------------------------------- endpoint checks

/// A Web Push endpoint we are willing to call: https (http only in tests), no credentials, a
/// public address. The same SSRF rules as link previews, enforced again when the push is sent.
pub fn validate_endpoint(raw: &str, allow_http: bool) -> ApiResult<Url> {
    if raw.is_empty() || raw.len() > MAX_ENDPOINT_LEN || raw.chars().any(char::is_whitespace) {
        return Err(ApiError::BadRequest("invalid push endpoint"));
    }
    let url = Url::parse(raw).map_err(|_| ApiError::BadRequest("invalid push endpoint"))?;
    if url.scheme() != "https" && !(allow_http && url.scheme() == "http") {
        return Err(ApiError::BadRequest("push endpoints must use https"));
    }
    previews::check_url(&url, allow_http)
        .map_err(|_| ApiError::BadRequest("that push endpoint cannot be used"))?;
    Ok(url)
}

// ---------------------------------------------------------------- HTTP routes

/// `GET /api/v1/push/config`: the public VAPID key for browsers, and whether FCM is on.
pub async fn config(State(st): State<AppState>, headers: HeaderMap) -> ApiResult<Json<Value>> {
    auth::session(&st, &headers).await?;
    Ok(Json(json!({
        "web": { "vapid_public": st.push.vapid.public_b64() },
        "fcm": st.push.fcm.is_some(),
    })))
}

#[derive(Deserialize)]
pub struct SubscriptionBody {
    kind: String,
    #[serde(default)]
    endpoint: Option<String>,
    #[serde(default)]
    p256dh: Option<String>,
    #[serde(default)]
    auth: Option<String>,
    /// FCM registration token (`kind: "fcm"`).
    #[serde(default)]
    token: Option<String>,
    #[serde(default)]
    platform: Option<String>,
    #[serde(default)]
    show_sender: bool,
    #[serde(default)]
    muted: HashMap<String, i64>,
}

/// Checked and normalised form of the muted map: `{conversation id: expiry ms or -1}`.
fn check_muted(muted: &HashMap<String, i64>) -> ApiResult<Value> {
    if muted.len() > MAX_MUTED {
        return Err(ApiError::BadRequest("too many muted chats"));
    }
    let mut out = Map::new();
    for (id, until) in muted {
        let id = Uuid::parse_str(id).map_err(|_| ApiError::BadRequest("invalid muted chat"))?;
        if *until < -1 {
            return Err(ApiError::BadRequest("invalid mute expiry"));
        }
        out.insert(id.to_string(), json!(until));
    }
    Ok(Value::Object(out))
}

/// `PUT /api/v1/push/subscription`: this device's subscription (one per device, replaced on each PUT).
pub async fn put_subscription(
    State(st): State<AppState>,
    headers: HeaderMap,
    Json(b): Json<SubscriptionBody>,
) -> ApiResult<StatusCode> {
    let me = chat::caller(&st, &headers).await?;
    if !st.limiter.allow(
        &format!("push-sub:{}", me.account),
        60,
        Duration::from_secs(60),
    ) {
        return Err(ApiError::TooManyRequests);
    }
    let muted = check_muted(&b.muted)?;
    let row: (&str, String, Option<Vec<u8>>, Option<Vec<u8>>) = match b.kind.as_str() {
        "web" => {
            let endpoint = b
                .endpoint
                .ok_or(ApiError::BadRequest("endpoint is required"))?;
            validate_endpoint(&endpoint, st.push.allow_http)?;
            let p256dh = chat::b64d(b.p256dh.as_deref().unwrap_or_default())?;
            if p256dh.len() != 65 || p256dh[0] != 0x04 {
                return Err(ApiError::BadRequest("invalid p256dh key"));
            }
            p256::PublicKey::from_sec1_bytes(&p256dh)
                .map_err(|_| ApiError::BadRequest("invalid p256dh key"))?;
            let auth = chat::b64d(b.auth.as_deref().unwrap_or_default())?;
            if auth.len() != 16 {
                return Err(ApiError::BadRequest("invalid auth secret"));
            }
            ("web", endpoint, Some(p256dh), Some(auth))
        }
        "fcm" => {
            if st.push.fcm.is_none() {
                return Err(ApiError::BadRequest(
                    "native push is not enabled on this server",
                ));
            }
            let token = b.token.unwrap_or_default();
            if token.is_empty()
                || token.len() > MAX_TOKEN_LEN
                || token.chars().any(|c| c.is_whitespace() || c.is_control())
            {
                return Err(ApiError::BadRequest("invalid push token"));
            }
            if !matches!(b.platform.as_deref(), Some("ios" | "android")) {
                return Err(ApiError::BadRequest("platform must be ios or android"));
            }
            ("fcm", token, None, None)
        }
        _ => return Err(ApiError::BadRequest("kind must be web or fcm")),
    };

    sqlx::query(
        "INSERT INTO push_subscriptions (device_id, account_id, kind, endpoint, p256dh, auth, show_sender, muted)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8::text::jsonb)
         ON CONFLICT (device_id) DO UPDATE SET
             account_id = EXCLUDED.account_id, kind = EXCLUDED.kind, endpoint = EXCLUDED.endpoint,
             p256dh = EXCLUDED.p256dh, auth = EXCLUDED.auth,
             show_sender = EXCLUDED.show_sender, muted = EXCLUDED.muted",
    )
    .bind(me.device)
    .bind(me.account)
    .bind(row.0)
    .bind(row.1)
    .bind(row.2)
    .bind(row.3)
    .bind(b.show_sender)
    .bind(muted.to_string())
    .execute(&st.db)
    .await?;
    Ok(StatusCode::NO_CONTENT)
}

/// `DELETE /api/v1/push/subscription`: stop pushes to this device.
pub async fn delete_subscription(
    State(st): State<AppState>,
    headers: HeaderMap,
) -> ApiResult<StatusCode> {
    let me = chat::caller(&st, &headers).await?;
    sqlx::query("DELETE FROM push_subscriptions WHERE device_id = $1")
        .bind(me.device)
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
pub struct MutedBody {
    muted: HashMap<String, i64>,
}

/// `PUT /api/v1/push/muted`: replace this device's muted chats. A device without a subscription
/// is left alone; its next subscription PUT carries the mutes anyway.
pub async fn put_muted(
    State(st): State<AppState>,
    headers: HeaderMap,
    Json(b): Json<MutedBody>,
) -> ApiResult<StatusCode> {
    let me = chat::caller(&st, &headers).await?;
    let muted = check_muted(&b.muted)?;
    sqlx::query("UPDATE push_subscriptions SET muted = $2::text::jsonb WHERE device_id = $1")
        .bind(me.device)
        .bind(muted.to_string())
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

// ---------------------------------------------------------------- sending

#[derive(Clone, Copy, PartialEq, Eq)]
enum Kind {
    Message,
    Call,
}

impl Kind {
    fn tag(self) -> &'static str {
        match self {
            Kind::Message => "msg",
            Kind::Call => "call",
        }
    }
}

#[derive(sqlx::FromRow)]
struct Recipient {
    device_id: Uuid,
    kind: String,
    endpoint: String,
    p256dh: Option<Vec<u8>>,
    auth: Option<Vec<u8>>,
    show_sender: bool,
    muted: String,
}

fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn is_muted(muted: &Value, conversation: Uuid) -> bool {
    let now_ms = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    match muted.get(conversation.to_string()).and_then(Value::as_i64) {
        Some(-1) => true,
        Some(until) => until > now_ms,
        None => false,
    }
}

/// After a `notify: true` message is stored: ping the other members' devices in the background.
pub fn spawn_message(st: &AppState, conversation: Uuid, sender: Uuid) {
    let st = st.clone();
    tokio::spawn(async move { fan_out(&st, conversation, sender, Kind::Message).await });
}

/// After a call ring is accepted for the first time: ring the other members' devices.
pub fn spawn_call(st: &AppState, conversation: Uuid, sender: Uuid) {
    let st = st.clone();
    tokio::spawn(async move { fan_out(&st, conversation, sender, Kind::Call).await });
}

async fn fan_out(st: &AppState, conversation: Uuid, sender: Uuid, kind: Kind) {
    let rows: Vec<Recipient> = match sqlx::query_as(
        "SELECT ps.device_id, ps.kind, ps.endpoint, ps.p256dh, ps.auth, ps.show_sender, ps.muted::text AS muted
         FROM push_subscriptions ps
         JOIN devices d ON d.id = ps.device_id AND d.status = 'approved'
         JOIN conversation_members m
           ON m.conversation_id = $1 AND m.account_id = ps.account_id AND m.state = 'joined'
         WHERE ps.account_id <> $2
           AND NOT EXISTS (SELECT 1 FROM blocks b WHERE b.account_id = ps.account_id AND b.blocked_id = $2)",
    )
    .bind(conversation)
    .bind(sender)
    .fetch_all(&st.db)
    .await
    {
        Ok(rows) => rows,
        Err(_) => return,
    };
    if rows.is_empty() {
        return;
    }

    // Only fetched when someone asked to see the sender's name.
    let mut name: Option<String> = None;
    for row in rows {
        if st.hub.is_online(row.device_id) {
            continue;
        }
        let muted: Value = serde_json::from_str(&row.muted).unwrap_or(Value::Null);
        if is_muted(&muted, conversation) {
            continue;
        }
        if !st.limiter.allow(
            &format!("push:{}:{}:{}", kind.tag(), row.device_id, conversation),
            1,
            RATE_WINDOW,
        ) {
            continue;
        }
        let sender_name = if row.show_sender && kind == Kind::Message {
            if name.is_none() {
                name = sqlx::query_scalar("SELECT username FROM accounts WHERE id = $1")
                    .bind(sender)
                    .fetch_optional(&st.db)
                    .await
                    .ok()
                    .flatten();
            }
            name.clone()
        } else {
            None
        };
        let job = Job {
            device: row.device_id,
            conversation,
            kind,
            sender_name,
            endpoint: row.endpoint,
            p256dh: row.p256dh,
            auth: row.auth,
            show_sender: row.show_sender,
            web: row.kind == "web",
        };
        let push = st.push.clone();
        let db = st.db.clone();
        tokio::spawn(async move { deliver(&push, &db, job).await });
    }
}

struct Job {
    device: Uuid,
    conversation: Uuid,
    kind: Kind,
    sender_name: Option<String>,
    endpoint: String,
    p256dh: Option<Vec<u8>>,
    auth: Option<Vec<u8>>,
    show_sender: bool,
    web: bool,
}

async fn deliver(push: &Push, db: &PgPool, job: Job) {
    let outcome = if job.web {
        send_web(push, &job).await
    } else {
        send_fcm(push, &job).await
    };
    if outcome == Outcome::Gone {
        // The push service says this subscription is dead. Nothing about it is logged.
        let _ = sqlx::query("DELETE FROM push_subscriptions WHERE device_id = $1")
            .bind(job.device)
            .execute(db)
            .await;
    }
}

async fn send_web(push: &Push, job: &Job) -> Outcome {
    let (Some(p256dh), Some(auth)) = (job.p256dh.as_deref(), job.auth.as_deref()) else {
        return Outcome::Failed;
    };
    let Ok(url) = validate_endpoint(&job.endpoint, push.allow_http) else {
        return Outcome::Failed;
    };
    // The payload is the only thing the browser's push service sees, and it is encrypted.
    let mut payload = json!({ "t": job.kind.tag(), "c": job.conversation.to_string() });
    if let (true, Some(name)) = (
        job.show_sender && job.kind == Kind::Message,
        &job.sender_name,
    ) {
        payload["f"] = json!(name);
    }
    let Ok(body) = webpush::encrypt(payload.to_string().as_bytes(), p256dh, auth) else {
        return Outcome::Failed;
    };
    let topic = topic_for(job.conversation);
    let call = job.kind == Kind::Call;
    let ttl = if call {
        CALL_TTL_SECS
    } else {
        MESSAGE_TTL_SECS
    };
    for attempt in 0..2 {
        let authorization = push.vapid.authorization(&url, &push.sub, now_secs());
        let sent = webpush::post(
            &push.client,
            &url,
            &authorization,
            body.clone(),
            ttl,
            call,
            &topic,
        )
        .await;
        let outcome = match sent {
            Ok(status) if status.is_success() => Outcome::Delivered,
            Ok(status) if status == StatusCode::NOT_FOUND || status == StatusCode::GONE => {
                Outcome::Gone
            }
            Ok(status) if status.is_server_error() => Outcome::Retry,
            Ok(_) => Outcome::Failed,
            Err(Unreachable) => Outcome::Retry,
        };
        if outcome != Outcome::Retry || attempt == 1 {
            return outcome;
        }
    }
    Outcome::Failed
}

async fn send_fcm(push: &Push, job: &Job) -> Outcome {
    let Some(fcm) = push.fcm.as_ref() else {
        return Outcome::Failed;
    };
    let conversation = job.conversation.to_string();
    let call = job.kind == Kind::Call;
    let title = match (&job.sender_name, job.show_sender) {
        (Some(name), true) => name.as_str(),
        _ => "Yappitron",
    };
    let notice = Notice {
        title,
        body: if call { "Incoming call" } else { "New message" },
        conversation: &conversation,
        kind: job.kind.tag(),
        call,
    };
    let mut outcome = Outcome::Failed;
    for _ in 0..2 {
        outcome = fcm.send(&job.endpoint, &notice).await;
        if outcome != Outcome::Retry {
            break;
        }
    }
    outcome
}

/// The `Topic` header for a chat: the push service replaces a waiting ping that has the same topic,
/// so a burst becomes one. It is a hash, so the chat's id never reaches the push service. 32
/// characters of URL-safe base64, which is the longest topic RFC 8030 allows.
fn topic_for(conversation: uuid::Uuid) -> String {
    use base64::Engine as _;
    use sha2::{Digest, Sha256};
    let mut h = Sha256::new();
    h.update(b"yappitron push topic v1");
    h.update(conversation.as_bytes());
    let out = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(h.finalize());
    out.chars().take(32).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn endpoints_must_be_https_and_public() {
        assert!(validate_endpoint("https://fcm.example.test/send/abc", false).is_ok());
        assert!(validate_endpoint("http://fcm.example.test/send/abc", false).is_err());
        assert!(validate_endpoint("https://127.0.0.1/send/abc", false).is_err());
        assert!(validate_endpoint("https://10.0.0.5/send/abc", false).is_err());
        assert!(validate_endpoint("https://localhost/send/abc", false).is_err());
        assert!(validate_endpoint("https://user:pw@push.example.test/x", false).is_err());
        assert!(validate_endpoint("https://push.example.test:8443/x", false).is_err());
        assert!(validate_endpoint("https://push.example.test/a b", false).is_err());
        // Tests only: plain http to localhost.
        assert!(validate_endpoint("http://127.0.0.1:9000/send", true).is_ok());
    }

    #[test]
    fn muted_map_is_checked_and_normalised() {
        let id = Uuid::new_v4();
        let mut m = HashMap::new();
        m.insert(id.as_hyphenated().to_string().to_uppercase(), -1);
        let v = check_muted(&m).unwrap();
        assert_eq!(v[id.to_string()], -1);
        m.insert("not-a-uuid".into(), 5);
        assert!(check_muted(&m).is_err());
        let mut bad = HashMap::new();
        bad.insert(id.to_string(), -5);
        assert!(check_muted(&bad).is_err());
        let many: HashMap<String, i64> = (0..=MAX_MUTED)
            .map(|_| (Uuid::new_v4().to_string(), 0))
            .collect();
        assert!(check_muted(&many).is_err());
    }

    #[test]
    fn muted_respects_expiry() {
        let id = Uuid::new_v4();
        assert!(is_muted(&json!({ id.to_string(): -1 }), id));
        assert!(!is_muted(&json!({ id.to_string(): 1 }), id));
        let later = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_millis() as i64
            + 60_000;
        assert!(is_muted(&json!({ id.to_string(): later }), id));
        assert!(!is_muted(&json!({}), id));
    }

    #[test]
    fn first_ring_only_once_per_call() {
        let push = Push::new(
            Arc::new(Vapid::generate()),
            "yap.example.test",
            PushOptions::default(),
        );
        let conv = Uuid::new_v4();
        assert!(push.first_ring(conv, b"call-1"));
        assert!(!push.first_ring(conv, b"call-1"));
        assert!(push.first_ring(conv, b"call-2"));
    }
}
