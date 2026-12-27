//! Direct Apple Push Notification service (APNs) HTTP/2 push client for iOS (`alert`, `background`,
//! and PushKit `voip`).
//!
//! Off unless `YAP_APNS_KEY_FILE`, `YAP_APNS_KEY_ID`, and `YAP_APNS_TEAM_ID` are set.
//! Uses `reqwest` with HTTP/2 (ALPN over TLS to Apple) and `ring::signature::EcdsaKeyPair`
//! (ES256 PKCS#8 `.p8` key) with an in-memory JWT cached for 50 minutes (Apple allows 60).
//!
//! No-logging posture: only non-PII delivery diagnostics (`push_type`, `sandbox`, HTTP status and
//! Apple reason code, or transport timeout/connect flags) are logged on failure — never device
//! tokens, URLs, usernames, conversation IDs, or raw error text.

use std::path::Path;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as B64_STD;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use p256::SecretKey;
use p256::elliptic_curve::sec1::ToEncodedPoint;
use ring::rand::SystemRandom;
use ring::signature::{ECDSA_P256_SHA256_FIXED_SIGNING, EcdsaKeyPair};
use serde_json::{Value, json};
use tokio::sync::Mutex;

use super::Outcome;

pub const PRODUCTION_BASE: &str = "https://api.push.apple.com";
pub const SANDBOX_BASE: &str = "https://api.sandbox.push.apple.com";
/// Apple rejects provider JWTs older than 60 minutes; rotate every 50 minutes.
const JWT_TTL: Duration = Duration::from_secs(50 * 60);
const MESSAGE_EXPIRATION_SECS: u64 = 3600;
const CALL_EXPIRATION_SECS: u64 = 30;
const TIMEOUT: Duration = Duration::from_secs(5);

/// Payload for an incoming VoIP call push.
pub struct VoipPayload<'a> {
    pub conversation: &'a str,
    pub call_id: &'a str,
    pub call_uuid: &'a str,
    pub caller: &'a str,
    pub video: bool,
}

/// Kind of direct APNs `alert` push.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AlertKind {
    Message,
    CallFallback,
}

/// Payload for a direct APNs `alert` push (new message, or time-sensitive call fallback).
pub struct AlertPayload<'a> {
    pub kind: AlertKind,
    pub title: &'a str,
    pub body: &'a str,
    pub conversation: &'a str,
    pub call_id: Option<&'a str>,
    pub call_uuid: Option<&'a str>,
    pub caller: Option<&'a str>,
    pub video: bool,
}

/// Payload for a direct APNs `background` push cancelling a ringing call.
pub struct CallCancelPayload<'a> {
    pub conversation: &'a str,
    pub call_id: &'a str,
    pub call_uuid: &'a str,
}

struct ApnsRequest<'a> {
    token: &'a str,
    sandbox: bool,
    topic: &'a str,
    push_type: &'static str,
    priority: &'static str,
    expiration_secs: u64,
    collapse_id: Option<&'a str>,
    body: String,
}

#[derive(Debug)]
pub enum LoadError {
    Read,
    Key,
}

pub struct Apns {
    key_id: String,
    team_id: String,
    bundle_id: String,
    voip_topic: String,
    /// Optional dev/test override URL (e.g. local mock server). `None` uses real Apple endpoints.
    base_override: Option<String>,
    key: EcdsaKeyPair,
    client: reqwest::Client,
    jwt: Mutex<Option<(String, Instant)>>,
    rng: SystemRandom,
}

impl Apns {
    /// Load an APNs `.p8` PKCS#8 private key from disk.
    pub fn load(
        key_file: &Path,
        key_id: &str,
        team_id: &str,
        bundle_id: &str,
        base_override: Option<String>,
    ) -> Result<Self, LoadError> {
        let pem = std::fs::read_to_string(key_file).map_err(|_| LoadError::Read)?;
        Self::from_pkcs8_pem(&pem, key_id, team_id, bundle_id, base_override)
    }

    /// Construct from a PKCS#8 `.p8` PEM string.
    pub fn from_pkcs8_pem(
        pem: &str,
        key_id: &str,
        team_id: &str,
        bundle_id: &str,
        base_override: Option<String>,
    ) -> Result<Self, LoadError> {
        let der = pem_body(pem).ok_or(LoadError::Key)?;
        let rng = SystemRandom::new();
        let key = load_p256_pkcs8(&der, &rng).ok_or(LoadError::Key)?;
        let client = reqwest::Client::builder()
            .http2_adaptive_window(true)
            .timeout(TIMEOUT)
            .connect_timeout(Duration::from_secs(4))
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .expect("http2 client");
        Ok(Self {
            key_id: key_id.to_string(),
            team_id: team_id.to_string(),
            bundle_id: bundle_id.to_string(),
            voip_topic: format!("{bundle_id}.voip"),
            base_override: base_override.map(|u| u.trim_end_matches('/').to_string()),
            key,
            client,
            jwt: Mutex::new(None),
            rng,
        })
    }

    /// URL for delivering to one device token.
    pub fn device_url(&self, token: &str, sandbox: bool) -> String {
        let base = match self.base_override.as_deref() {
            Some(override_base) => override_base,
            None if sandbox => SANDBOX_BASE,
            None => PRODUCTION_BASE,
        };
        format!("{base}/3/device/{token}")
    }

    /// Build a fresh ES256 provider JWT for `now_secs`.
    pub fn sign_jwt(&self, now_secs: u64) -> Option<String> {
        let header = B64.encode(
            json!({
                "alg": "ES256",
                "kid": self.key_id,
            })
            .to_string(),
        );
        let claims = B64.encode(
            json!({
                "iss": self.team_id,
                "iat": now_secs,
            })
            .to_string(),
        );
        let signing_input = format!("{header}.{claims}");
        let sig = self.key.sign(&self.rng, signing_input.as_bytes()).ok()?;
        Some(format!("{signing_input}.{}", B64.encode(sig.as_ref())))
    }

    /// Return a cached ES256 JWT (valid for 50 minutes) or mint a fresh one.
    async fn bearer_jwt(&self) -> Option<String> {
        let mut cached = self.jwt.lock().await;
        if let Some((token, expires_at)) = cached.as_ref()
            && Instant::now() < *expires_at
        {
            return Some(token.clone());
        }
        let now_secs = SystemTime::now().duration_since(UNIX_EPOCH).ok()?.as_secs();
        let jwt = self.sign_jwt(now_secs)?;
        *cached = Some((jwt.clone(), Instant::now() + JWT_TTL));
        Some(jwt)
    }

    /// JSON body sent to APNs for a VoIP push.
    pub fn body(payload: &VoipPayload<'_>) -> Value {
        json!({
            "c": payload.conversation,
            "call_id": payload.call_id,
            "uuid": payload.call_uuid,
            "caller": payload.caller,
            "video": payload.video,
        })
    }

    /// JSON body sent to APNs for a direct `alert` push.
    pub fn alert_body(payload: &AlertPayload<'_>) -> Value {
        match payload.kind {
            AlertKind::Message => json!({
                "aps": {
                    "alert": {
                        "title": payload.title,
                        "body": payload.body,
                    },
                    "sound": "default",
                    "thread-id": payload.conversation,
                },
                "t": "msg",
                "c": payload.conversation,
            }),
            AlertKind::CallFallback => json!({
                "aps": {
                    "alert": {
                        "title": payload.title,
                        "body": payload.body,
                    },
                    "sound": "default",
                    "interruption-level": "time-sensitive",
                    "thread-id": payload.conversation,
                },
                "t": "call",
                "c": payload.conversation,
                "call_id": payload.call_id.unwrap_or_default(),
                "uuid": payload.call_uuid.unwrap_or_default(),
                "caller": payload.caller.unwrap_or(payload.title),
                "video": payload.video,
            }),
        }
    }

    /// JSON body sent to APNs for a `background` call-cancel push.
    pub fn call_cancel_body(payload: &CallCancelPayload<'_>) -> Value {
        json!({
            "aps": {
                "content-available": 1,
            },
            "t": "call_cancel",
            "c": payload.conversation,
            "call_id": payload.call_id,
            "uuid": payload.call_uuid,
        })
    }

    /// Deliver one VoIP push. Retries once on 5xx, network failure, or expired provider token.
    /// Returns `Outcome::Gone` on `410` or `400 BadDeviceToken`/`Unregistered`.
    pub async fn send_voip(
        &self,
        token: &str,
        sandbox: bool,
        payload: &VoipPayload<'_>,
    ) -> Outcome {
        self.send_raw(ApnsRequest {
            token,
            sandbox,
            topic: &self.voip_topic,
            push_type: "voip",
            priority: "10",
            expiration_secs: CALL_EXPIRATION_SECS,
            collapse_id: None,
            body: Self::body(payload).to_string(),
        })
        .await
    }

    /// Deliver one direct APNs `alert` push (new message or time-sensitive call fallback).
    pub async fn send_alert(
        &self,
        token: &str,
        sandbox: bool,
        payload: &AlertPayload<'_>,
    ) -> Outcome {
        let expiration_secs = match payload.kind {
            AlertKind::Message => MESSAGE_EXPIRATION_SECS,
            AlertKind::CallFallback => CALL_EXPIRATION_SECS,
        };
        self.send_raw(ApnsRequest {
            token,
            sandbox,
            topic: &self.bundle_id,
            push_type: "alert",
            priority: "10",
            expiration_secs,
            collapse_id: Some(payload.conversation),
            body: Self::alert_body(payload).to_string(),
        })
        .await
    }

    /// Deliver one direct APNs `background` push cancelling a ringing call.
    pub async fn send_call_cancel(
        &self,
        token: &str,
        sandbox: bool,
        payload: &CallCancelPayload<'_>,
    ) -> Outcome {
        self.send_raw(ApnsRequest {
            token,
            sandbox,
            topic: &self.bundle_id,
            push_type: "background",
            priority: "5",
            expiration_secs: CALL_EXPIRATION_SECS,
            collapse_id: None,
            body: Self::call_cancel_body(payload).to_string(),
        })
        .await
    }

    /// Unified HTTP/2 APNs delivery with 1x retry on transport failure, 5xx, or
    /// `403 ExpiredProviderToken`, and `Outcome::Gone` on `410` or `400 BadDeviceToken`/`Unregistered`.
    async fn send_raw(&self, req: ApnsRequest<'_>) -> Outcome {
        let url = self.device_url(req.token, req.sandbox);
        for attempt in 0..2 {
            let Some(jwt) = self.bearer_jwt().await else {
                return Outcome::Failed;
            };
            let expiration = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_secs() + req.expiration_secs)
                .unwrap_or(0);
            let mut builder = self
                .client
                .post(&url)
                .header("authorization", format!("bearer {jwt}"))
                .header("apns-topic", req.topic)
                .header("apns-push-type", req.push_type)
                .header("apns-priority", req.priority)
                .header("apns-expiration", expiration.to_string())
                .header("content-type", "application/json");
            if let Some(collapse_id) = req.collapse_id {
                builder = builder.header("apns-collapse-id", collapse_id);
            }
            let sent = builder.body(req.body.clone()).send().await;
            let resp = match sent {
                Ok(resp) => resp,
                Err(err) => {
                    if attempt == 0 {
                        continue;
                    }
                    tracing::warn!(
                        push_type = req.push_type,
                        sandbox = req.sandbox,
                        timeout = err.is_timeout(),
                        connect = err.is_connect(),
                        "apns push transport failed"
                    );
                    return Outcome::Failed;
                }
            };
            let status = resp.status();
            if status.is_success() {
                return Outcome::Delivered;
            }
            let text = resp.text().await.unwrap_or_default();
            let reason = serde_json::from_str::<Value>(&text)
                .ok()
                .and_then(|v| v["reason"].as_str().map(str::to_owned));
            if status == reqwest::StatusCode::GONE
                || (status == reqwest::StatusCode::BAD_REQUEST
                    && matches!(reason.as_deref(), Some("BadDeviceToken" | "Unregistered")))
            {
                tracing::warn!(
                    push_type = req.push_type,
                    sandbox = req.sandbox,
                    status = status.as_u16(),
                    reason = reason.as_deref().unwrap_or("unknown"),
                    "apns device token invalid or unregistered"
                );
                return Outcome::Gone;
            }
            if status == reqwest::StatusCode::FORBIDDEN
                && reason.as_deref() == Some("ExpiredProviderToken")
            {
                // Only clear the cached JWT if it still matches the rejected one, so a concurrent
                // refresh by another task is not wiped.
                let mut cached = self.jwt.lock().await;
                if cached.as_ref().is_some_and(|(t, _)| t == &jwt) {
                    *cached = None;
                }
                if attempt == 0 {
                    continue;
                }
            }
            if status.is_server_error() && attempt == 0 {
                continue;
            }
            tracing::warn!(
                push_type = req.push_type,
                sandbox = req.sandbox,
                status = status.as_u16(),
                reason = reason.as_deref().unwrap_or("unknown"),
                "apns push rejected"
            );
            return Outcome::Failed;
        }
        Outcome::Failed
    }
}

/// Strip PEM armor and whitespace and base64-decode to DER bytes.
fn pem_body(pem: &str) -> Option<Vec<u8>> {
    let body: String = pem
        .lines()
        .filter(|l| !l.trim().starts_with("-----"))
        .flat_map(|l| l.chars())
        .filter(|c| !c.is_whitespace())
        .collect();
    if body.is_empty() {
        return None;
    }
    B64_STD.decode(body).ok()
}

/// Parse a P-256 PKCS#8 key into a `ring::signature::EcdsaKeyPair`.
///
/// Tries `EcdsaKeyPair::from_pkcs8` first (works whenever the embedded public key is present),
/// and falls back to extracting the 32-byte P-256 scalar from Apple's `.p8` PKCS#8 keys (which
/// omit the optional RFC 5915 `[1] publicKey` field) and deriving the public point via `p256`.
fn load_p256_pkcs8(der: &[u8], rng: &SystemRandom) -> Option<EcdsaKeyPair> {
    if let Ok(pair) = EcdsaKeyPair::from_pkcs8(&ECDSA_P256_SHA256_FIXED_SIGNING, der, rng) {
        return Some(pair);
    }
    let scalar = extract_p256_pkcs8_scalar(der)?;
    let secret = SecretKey::from_slice(&scalar).ok()?;
    let public = secret.public_key().to_encoded_point(false);
    EcdsaKeyPair::from_private_key_and_public_key(
        &ECDSA_P256_SHA256_FIXED_SIGNING,
        &scalar,
        public.as_bytes(),
        rng,
    )
    .ok()
}

/// Minimal DER TLV reader: returns `(tag, value, rest)`.
fn der_tlv(input: &[u8]) -> Option<(u8, &[u8], &[u8])> {
    let (&tag, rest) = input.split_first()?;
    let (&first_len, rest) = rest.split_first()?;
    let (len, rest) = if first_len & 0x80 == 0 {
        (first_len as usize, rest)
    } else {
        let count = (first_len & 0x7f) as usize;
        if count == 0 || count > 4 || rest.len() < count {
            return None;
        }
        let mut len = 0usize;
        for &b in &rest[..count] {
            len = (len << 8) | (b as usize);
        }
        (len, &rest[count..])
    };
    if rest.len() < len {
        return None;
    }
    Some((tag, &rest[..len], &rest[len..]))
}

/// Extract the 32-byte P-256 private scalar from an RFC 5958 PKCS#8 `PrivateKeyInfo`
/// wrapping an RFC 5915 `ECPrivateKey`.
fn extract_p256_pkcs8_scalar(der: &[u8]) -> Option<[u8; 32]> {
    // OID 1.2.840.10045.2.1 (ecPublicKey) + OID 1.2.840.10045.3.1.7 (prime256v1 / P-256)
    const P256_ALG_ID: &[u8] = &[
        0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce,
        0x3d, 0x03, 0x01, 0x07,
    ];
    let (tag, body, tail) = der_tlv(der)?;
    if tag != 0x30 || !tail.is_empty() {
        return None;
    }
    // version INTEGER (0 or 1)
    let (v_tag, v_bytes, rest) = der_tlv(body)?;
    if v_tag != 0x02 || v_bytes.len() != 1 || v_bytes[0] > 1 {
        return None;
    }
    // privateKeyAlgorithm SEQUENCE
    let (alg_tag, alg_bytes, rest) = der_tlv(rest)?;
    if alg_tag != 0x30 || alg_bytes != P256_ALG_ID {
        return None;
    }
    // privateKey OCTET STRING -> ECPrivateKey SEQUENCE
    let (pk_tag, pk_bytes, _) = der_tlv(rest)?;
    if pk_tag != 0x04 {
        return None;
    }
    let (ec_tag, ec_body, ec_tail) = der_tlv(pk_bytes)?;
    if ec_tag != 0x30 || !ec_tail.is_empty() {
        return None;
    }
    // ECPrivateKey version INTEGER 1
    let (ev_tag, ev_bytes, rest) = der_tlv(ec_body)?;
    if ev_tag != 0x02 || ev_bytes != [1] {
        return None;
    }
    // privateKey OCTET STRING (32 bytes)
    let (s_tag, scalar_bytes, _) = der_tlv(rest)?;
    if s_tag != 0x04 || scalar_bytes.len() != 32 {
        return None;
    }
    let mut scalar = [0u8; 32];
    scalar.copy_from_slice(scalar_bytes);
    Some(scalar)
}

#[cfg(test)]
mod tests {
    use super::*;
    use ring::signature::{ECDSA_P256_SHA256_FIXED, KeyPair, UnparsedPublicKey};

    fn der_to_pem(der: &[u8]) -> String {
        let b64 = B64_STD.encode(der);
        let mut pem = String::from("-----BEGIN PRIVATE KEY-----\n");
        for chunk in b64.as_bytes().chunks(64) {
            pem.push_str(std::str::from_utf8(chunk).unwrap());
            pem.push('\n');
        }
        pem.push_str("-----END PRIVATE KEY-----\n");
        pem
    }

    #[test]
    fn loads_ring_pkcs8_and_signs_verifiable_es256_jwt() {
        let rng = SystemRandom::new();
        let doc = EcdsaKeyPair::generate_pkcs8(&ECDSA_P256_SHA256_FIXED_SIGNING, &rng).unwrap();
        let pem = der_to_pem(doc.as_ref());
        let apns = Apns::from_pkcs8_pem(
            &pem,
            "KEY1234567",
            "TEAM123456",
            "tech.leafyserver.yappitron",
            None,
        )
        .expect("loads pkcs8");

        assert_eq!(
            apns.device_url("deadbeef", false),
            "https://api.push.apple.com/3/device/deadbeef"
        );
        assert_eq!(
            apns.device_url("deadbeef", true),
            "https://api.sandbox.push.apple.com/3/device/deadbeef"
        );

        let jwt = apns.sign_jwt(1_700_000_000).unwrap();
        let parts: Vec<&str> = jwt.split('.').collect();
        assert_eq!(parts.len(), 3);
        let header: Value = serde_json::from_slice(&B64.decode(parts[0]).unwrap()).unwrap();
        let claims: Value = serde_json::from_slice(&B64.decode(parts[1]).unwrap()).unwrap();
        assert_eq!(header, json!({"alg": "ES256", "kid": "KEY1234567"}));
        assert_eq!(claims, json!({"iss": "TEAM123456", "iat": 1_700_000_000}));

        let sig = B64.decode(parts[2]).unwrap();
        assert_eq!(sig.len(), 64, "ES256 raw r||s signature");
        UnparsedPublicKey::new(&ECDSA_P256_SHA256_FIXED, apns.key.public_key().as_ref())
            .verify(format!("{}.{}", parts[0], parts[1]).as_bytes(), &sig)
            .expect("ES256 signature verifies");
    }

    #[test]
    fn loads_apple_style_p8_without_embedded_public_key() {
        // Build an RFC 5958 PKCS#8 key without the optional [1] publicKey field (how Apple's
        // developer portal exports AuthKey_*.p8 files).
        let secret = SecretKey::random(&mut rand::rngs::OsRng);
        let scalar = secret.to_bytes();
        // ECPrivateKey ::= SEQUENCE { version INTEGER(1), privateKey OCTET STRING(32) }
        let mut ec = vec![0x30, 3 + 2 + 32, 0x02, 0x01, 0x01, 0x04, 0x20];
        ec.extend_from_slice(&scalar);
        // AlgorithmIdentifier for ecPublicKey + prime256v1
        let alg = [
            0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a,
            0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07,
        ];
        // PrivateKeyInfo ::= SEQUENCE { version 0, alg, OCTET STRING(ec) }
        let inner_len = 3 + alg.len() + 2 + ec.len();
        let mut pkcs8 = vec![0x30, inner_len as u8, 0x02, 0x01, 0x00];
        pkcs8.extend_from_slice(&alg);
        pkcs8.push(0x04);
        pkcs8.push(ec.len() as u8);
        pkcs8.extend_from_slice(&ec);

        let pem = der_to_pem(&pkcs8);
        let apns = Apns::from_pkcs8_pem(
            &pem,
            "APPLEKEY01",
            "TEAM987654",
            "tech.leafyserver.yappitron",
            None,
        )
        .expect("loads Apple-style .p8 without public key");
        let jwt = apns.sign_jwt(1_700_000_000).unwrap();
        let parts: Vec<&str> = jwt.split('.').collect();
        let expected_pub = secret.public_key().to_encoded_point(false);
        UnparsedPublicKey::new(&ECDSA_P256_SHA256_FIXED, expected_pub.as_bytes())
            .verify(
                format!("{}.{}", parts[0], parts[1]).as_bytes(),
                &B64.decode(parts[2]).unwrap(),
            )
            .expect("signature matches derived public key");
    }

    #[test]
    fn alert_and_call_cancel_bodies_match_apns_schema() {
        let msg = Apns::alert_body(&AlertPayload {
            kind: AlertKind::Message,
            title: "alice",
            body: "New message",
            conversation: "conv-1",
            call_id: None,
            call_uuid: None,
            caller: None,
            video: false,
        });
        assert_eq!(
            msg,
            json!({
                "aps": {
                    "alert": {
                        "title": "alice",
                        "body": "New message",
                    },
                    "sound": "default",
                    "thread-id": "conv-1",
                },
                "t": "msg",
                "c": "conv-1",
            })
        );

        let call = Apns::alert_body(&AlertPayload {
            kind: AlertKind::CallFallback,
            title: "Yappitron",
            body: "Incoming call",
            conversation: "conv-2",
            call_id: Some("cid-9"),
            call_uuid: Some("uuid-9"),
            caller: Some("Yappitron"),
            video: true,
        });
        assert_eq!(
            call,
            json!({
                "aps": {
                    "alert": {
                        "title": "Yappitron",
                        "body": "Incoming call",
                    },
                    "sound": "default",
                    "interruption-level": "time-sensitive",
                    "thread-id": "conv-2",
                },
                "t": "call",
                "c": "conv-2",
                "call_id": "cid-9",
                "uuid": "uuid-9",
                "caller": "Yappitron",
                "video": true,
            })
        );

        let cancel = Apns::call_cancel_body(&CallCancelPayload {
            conversation: "conv-2",
            call_id: "cid-9",
            call_uuid: "uuid-9",
        });
        assert_eq!(
            cancel,
            json!({
                "aps": {
                    "content-available": 1,
                },
                "t": "call_cancel",
                "c": "conv-2",
                "call_id": "cid-9",
                "uuid": "uuid-9",
            })
        );
    }

    #[tokio::test]
    async fn send_alert_and_call_cancel_emit_expected_headers_and_bodies() {
        use std::collections::HashMap;
        use std::sync::{Arc, Mutex};

        use axum::Router;
        use axum::body::Bytes;
        use axum::extract::State;
        use axum::http::{HeaderMap, StatusCode, Uri};

        #[derive(Clone)]
        struct Req {
            path: String,
            headers: HashMap<String, String>,
            body: Value,
        }

        let captured: Arc<Mutex<Vec<Req>>> = Arc::default();
        let app = Router::new()
            .fallback(
                |State(cap): State<Arc<Mutex<Vec<Req>>>>,
                 uri: Uri,
                 headers: HeaderMap,
                 body: Bytes| async move {
                    let hdrs = headers
                        .iter()
                        .map(|(k, v)| {
                            (
                                k.as_str().to_string(),
                                v.to_str().unwrap_or_default().to_string(),
                            )
                        })
                        .collect();
                    let json_body: Value = serde_json::from_slice(&body).unwrap();
                    cap.lock().unwrap().push(Req {
                        path: uri.path().to_string(),
                        headers: hdrs,
                        body: json_body,
                    });
                    StatusCode::OK
                },
            )
            .with_state(captured.clone());
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });

        let rng = SystemRandom::new();
        let doc = EcdsaKeyPair::generate_pkcs8(&ECDSA_P256_SHA256_FIXED_SIGNING, &rng).unwrap();
        let pem = der_to_pem(doc.as_ref());
        let apns = Apns::from_pkcs8_pem(
            &pem,
            "KEY1234567",
            "TEAM123456",
            "tech.leafyserver.yappitron",
            Some(base),
        )
        .unwrap();

        let out = apns
            .send_alert(
                "tok-msg",
                true,
                &AlertPayload {
                    kind: AlertKind::Message,
                    title: "alice",
                    body: "New message",
                    conversation: "conv-1",
                    call_id: None,
                    call_uuid: None,
                    caller: None,
                    video: false,
                },
            )
            .await;
        assert_eq!(out, Outcome::Delivered);

        let out = apns
            .send_alert(
                "tok-call",
                false,
                &AlertPayload {
                    kind: AlertKind::CallFallback,
                    title: "alice",
                    body: "Incoming call",
                    conversation: "conv-2",
                    call_id: Some("cid-1"),
                    call_uuid: Some("uuid-1"),
                    caller: Some("alice"),
                    video: true,
                },
            )
            .await;
        assert_eq!(out, Outcome::Delivered);

        let out = apns
            .send_call_cancel(
                "tok-cancel",
                true,
                &CallCancelPayload {
                    conversation: "conv-2",
                    call_id: "cid-1",
                    call_uuid: "uuid-1",
                },
            )
            .await;
        assert_eq!(out, Outcome::Delivered);

        let reqs = captured.lock().unwrap();
        assert_eq!(reqs.len(), 3);

        // 1. AlertKind::Message
        assert_eq!(reqs[0].path, "/3/device/tok-msg");
        assert_eq!(reqs[0].headers["apns-topic"], "tech.leafyserver.yappitron");
        assert_eq!(reqs[0].headers["apns-push-type"], "alert");
        assert_eq!(reqs[0].headers["apns-priority"], "10");
        assert_eq!(reqs[0].headers["apns-collapse-id"], "conv-1");
        assert!(reqs[0].headers["apns-expiration"].parse::<u64>().is_ok());
        assert_eq!(reqs[0].body["t"], "msg");
        assert_eq!(reqs[0].body["c"], "conv-1");
        assert_eq!(reqs[0].body["aps"]["thread-id"], "conv-1");
        assert_eq!(reqs[0].body["aps"]["sound"], "default");

        // 2. AlertKind::CallFallback
        assert_eq!(reqs[1].path, "/3/device/tok-call");
        assert_eq!(reqs[1].headers["apns-topic"], "tech.leafyserver.yappitron");
        assert_eq!(reqs[1].headers["apns-push-type"], "alert");
        assert_eq!(reqs[1].headers["apns-priority"], "10");
        assert_eq!(reqs[1].headers["apns-collapse-id"], "conv-2");
        assert_eq!(reqs[1].body["t"], "call");
        assert_eq!(reqs[1].body["aps"]["interruption-level"], "time-sensitive");
        assert_eq!(reqs[1].body["call_id"], "cid-1");
        assert_eq!(reqs[1].body["uuid"], "uuid-1");
        assert_eq!(reqs[1].body["caller"], "alice");
        assert_eq!(reqs[1].body["video"], true);

        // 3. CallCancel
        assert_eq!(reqs[2].path, "/3/device/tok-cancel");
        assert_eq!(reqs[2].headers["apns-topic"], "tech.leafyserver.yappitron");
        assert_eq!(reqs[2].headers["apns-push-type"], "background");
        assert_eq!(reqs[2].headers["apns-priority"], "5");
        assert!(!reqs[2].headers.contains_key("apns-collapse-id"));
        assert_eq!(reqs[2].body["aps"]["content-available"], 1);
        assert_eq!(reqs[2].body["t"], "call_cancel");
        assert_eq!(reqs[2].body["call_id"], "cid-1");
        assert_eq!(reqs[2].body["uuid"], "uuid-1");
    }
}
