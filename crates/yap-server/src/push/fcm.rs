//! Firebase Cloud Messaging (HTTP v1), for the native apps. Off unless the operator sets
//! `YAP_FCM_PROJECT_ID` and `YAP_FCM_SERVICE_ACCOUNT_FILE`.
//!
//! The service account's private key signs an RS256 JWT, which is exchanged at the token endpoint
//! for an OAuth2 access token. That token is cached until shortly before it expires. Signing uses
//! `ring` (pure Rust plus its own assembly, already compiled in for TLS); no OpenSSL.

use std::path::Path;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as B64_STD;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use ring::rand::SystemRandom;
use ring::signature::{RSA_PKCS1_SHA256, RsaKeyPair};
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::sync::Mutex;

use super::Outcome;

pub const DEFAULT_API_BASE: &str = "https://fcm.googleapis.com";
const SCOPE: &str = "https://www.googleapis.com/auth/firebase.messaging";
const DEFAULT_TOKEN_URI: &str = "https://oauth2.googleapis.com/token";
/// Refresh this long before the token's stated expiry.
const TOKEN_MARGIN: Duration = Duration::from_secs(300);
const TIMEOUT: Duration = Duration::from_secs(5);

#[derive(Deserialize)]
struct ServiceAccount {
    client_email: String,
    private_key: String,
    #[serde(default)]
    token_uri: Option<String>,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum NoticeKind {
    Message,
    Call,
    CallCancel,
}

/// What one notification says. Only the fields the client needs; never the sender's text.
pub struct Notice<'a> {
    pub kind: NoticeKind,
    /// Title shown on visible alerts: "Yappitron", or the sender's username when opted in.
    pub title: &'a str,
    /// "New message" or "Incoming call".
    pub body: &'a str,
    /// The conversation id, used as the collapse key and the notification tag.
    pub conversation: &'a str,
    /// Base64url call identifier (set for Call and CallCancel).
    pub call_id: Option<&'a str>,
    /// Deterministic UUIDv5 shared by `call` and `call_cancel` for CallKit/Telecom.
    pub call_uuid: Option<&'a str>,
    /// Caller display name for incoming call data payloads ("Yappitron" or username).
    pub caller: Option<&'a str>,
    /// Whether the incoming call includes video.
    pub video: bool,
    /// Current Unix timestamp in seconds (used for APNs expiration on call pushes).
    pub now_secs: u64,
}

pub struct Fcm {
    project_id: String,
    api_base: String,
    client_email: String,
    token_uri: String,
    key: RsaKeyPair,
    client: reqwest::Client,
    token: Mutex<Option<(String, Instant)>>,
    rng: SystemRandom,
}

#[derive(Debug)]
pub enum LoadError {
    Read,
    Parse,
    Key,
}

impl Fcm {
    /// Read the service account file. `api_base` is `DEFAULT_API_BASE` in production; tests point it
    /// at a local fake. The token URI comes from the file, as Google's own libraries read it.
    pub fn load(path: &Path, project_id: &str, api_base: &str) -> Result<Self, LoadError> {
        let text = std::fs::read_to_string(path).map_err(|_| LoadError::Read)?;
        let sa: ServiceAccount = serde_json::from_str(&text).map_err(|_| LoadError::Parse)?;
        let der = pem_body(&sa.private_key).ok_or(LoadError::Key)?;
        let key = RsaKeyPair::from_pkcs8(&der).map_err(|_| LoadError::Key)?;
        Ok(Self {
            project_id: project_id.to_string(),
            api_base: api_base.trim_end_matches('/').to_string(),
            client_email: sa.client_email,
            token_uri: sa
                .token_uri
                .unwrap_or_else(|| DEFAULT_TOKEN_URI.to_string()),
            key,
            client: reqwest::Client::builder()
                .timeout(TIMEOUT)
                .connect_timeout(Duration::from_secs(4))
                .no_proxy()
                .redirect(reqwest::redirect::Policy::none())
                .build()
                .expect("http client"),
            token: Mutex::new(None),
            rng: SystemRandom::new(),
        })
    }

    /// The JWT the token endpoint expects (RFC 7523 jwt-bearer grant).
    fn assertion(&self, now: u64) -> Result<String, ()> {
        let header = B64.encode(br#"{"alg":"RS256","typ":"JWT"}"#);
        let claims = json!({
            "iss": self.client_email,
            "scope": SCOPE,
            "aud": self.token_uri,
            "iat": now,
            "exp": now + 3600,
        });
        let input = format!("{header}.{}", B64.encode(claims.to_string()));
        let mut sig = vec![0u8; self.key.public().modulus_len()];
        self.key
            .sign(&RSA_PKCS1_SHA256, &self.rng, input.as_bytes(), &mut sig)
            .map_err(|_| ())?;
        Ok(format!("{input}.{}", B64.encode(sig)))
    }

    /// A valid access token, from the cache or a fresh exchange.
    async fn access_token(&self) -> Result<String, ()> {
        let mut cached = self.token.lock().await;
        if let Some((token, until)) = cached.as_ref()
            && Instant::now() < *until
        {
            return Ok(token.clone());
        }
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_err(|_| ())?
            .as_secs();
        let assertion = self.assertion(now)?;
        let form = url::form_urlencoded::Serializer::new(String::new())
            .append_pair("grant_type", "urn:ietf:params:oauth:grant-type:jwt-bearer")
            .append_pair("assertion", &assertion)
            .finish();
        let resp = self
            .client
            .post(&self.token_uri)
            .header("Content-Type", "application/x-www-form-urlencoded")
            .body(form)
            .send()
            .await
            .map_err(|_| ())?;
        if !resp.status().is_success() {
            return Err(());
        }
        let v: Value =
            serde_json::from_slice(&resp.bytes().await.map_err(|_| ())?).map_err(|_| ())?;
        let token = v["access_token"].as_str().ok_or(())?.to_string();
        let lifetime = Duration::from_secs(v["expires_in"].as_u64().unwrap_or(3600));
        let until = Instant::now() + lifetime.saturating_sub(TOKEN_MARGIN);
        *cached = Some((token.clone(), until));
        Ok(token)
    }

    /// The HTTP v1 message for one registration token.
    ///
    /// - Messages carry a visible notification, Android `HIGH` priority with `3600s` TTL and
    ///   `channel_id: "messages"`, and iOS alert headers with default sound.
    /// - Incoming calls are **data-only** on Android (no top-level `notification` field so
    ///   background/killed Android apps wake cleanly in `onMessageReceived`), and carry an iOS
    ///   time-sensitive alert fallback in `apns` for iOS devices without a VoIP token.
    /// - Call cancellations are data-only on Android and silent background pushes on iOS.
    pub fn message(token: &str, notice: &Notice) -> Value {
        let exp_30 = (notice.now_secs + 30).to_string();
        match notice.kind {
            NoticeKind::Message => json!({
                "message": {
                    "token": token,
                    "notification": { "title": notice.title, "body": notice.body },
                    // Data values must all be strings.
                    "data": { "c": notice.conversation, "t": "msg" },
                    "android": {
                        "collapse_key": notice.conversation,
                        "priority": "HIGH",
                        "ttl": "3600s",
                        "notification": {
                            "tag": notice.conversation,
                            "channel_id": "messages",
                        },
                    },
                    "apns": {
                        "headers": {
                            "apns-push-type": "alert",
                            "apns-priority": "10",
                            "apns-collapse-id": notice.conversation,
                        },
                        "payload": {
                            "aps": {
                                "sound": "default",
                            },
                        },
                    },
                }
            }),
            NoticeKind::Call => json!({
                "message": {
                    "token": token,
                    // No top-level `notification` field so Android receives a pure data-only push.
                    "data": {
                        "t": "call",
                        "c": notice.conversation,
                        "call_id": notice.call_id.unwrap_or_default(),
                        "uuid": notice.call_uuid.unwrap_or_default(),
                        "caller": notice.caller.unwrap_or(notice.title),
                        "video": if notice.video { "true" } else { "false" },
                    },
                    "android": {
                        "priority": "HIGH",
                        "ttl": "30s",
                    },
                    // Fallback alert for iOS devices that have an FCM token but no APNs VoIP token.
                    "apns": {
                        "headers": {
                            "apns-push-type": "alert",
                            "apns-priority": "10",
                            "apns-expiration": exp_30,
                            "apns-collapse-id": notice.conversation,
                        },
                        "payload": {
                            "aps": {
                                "alert": { "title": notice.title, "body": notice.body },
                                "sound": "default",
                                "interruption-level": "time-sensitive",
                            },
                        },
                    },
                }
            }),
            NoticeKind::CallCancel => json!({
                "message": {
                    "token": token,
                    "data": {
                        "t": "call_cancel",
                        "c": notice.conversation,
                        "call_id": notice.call_id.unwrap_or_default(),
                        "uuid": notice.call_uuid.unwrap_or_default(),
                    },
                    "android": {
                        "priority": "HIGH",
                        "ttl": "30s",
                    },
                    "apns": {
                        "headers": {
                            "apns-push-type": "background",
                            "apns-priority": "5",
                            "apns-expiration": exp_30,
                        },
                        "payload": {
                            "aps": {
                                "content-available": 1,
                            },
                        },
                    },
                }
            }),
        }
    }

    /// Send one notification. Retries once on a server error, an expired/refused OAuth2 token
    /// (`401 Unauthorized`), or a network failure. A token FCM reports as UNREGISTERED is gone
    /// for good. Nothing about the request is logged.
    pub async fn send(&self, token: &str, notice: &Notice<'_>) -> Outcome {
        let body = Self::message(token, notice).to_string();
        let url = format!(
            "{}/v1/projects/{}/messages:send",
            self.api_base, self.project_id
        );
        for attempt in 0..2 {
            let Ok(bearer) = self.access_token().await else {
                return if attempt == 0 {
                    Outcome::Retry
                } else {
                    Outcome::Failed
                };
            };
            let sent = self
                .client
                .post(&url)
                .header("Authorization", format!("Bearer {bearer}"))
                .header("Content-Type", "application/json")
                .body(body.clone())
                .send()
                .await;
            let resp = match sent {
                Ok(resp) => resp,
                Err(_) if attempt == 0 => continue,
                Err(_) => return Outcome::Failed,
            };
            let status = resp.status();
            if status.is_success() {
                return Outcome::Delivered;
            }
            let text = resp.text().await.unwrap_or_default();
            if text.contains("UNREGISTERED") {
                return Outcome::Gone;
            }
            if status == reqwest::StatusCode::UNAUTHORIZED {
                // Only clear the cached token if it still matches the rejected bearer, so a
                // concurrent refresh by another task is not wiped.
                let mut cached = self.token.lock().await;
                if cached.as_ref().is_some_and(|(t, _)| t == &bearer) {
                    *cached = None;
                }
            }
            if (status.is_server_error() || status == reqwest::StatusCode::UNAUTHORIZED)
                && attempt == 0
            {
                continue;
            }
            return Outcome::Failed;
        }
        Outcome::Failed
    }
}

/// The base64 body of a PEM block (the DER bytes of a PKCS#8 key).
fn pem_body(pem: &str) -> Option<Vec<u8>> {
    let body: String = pem
        .lines()
        .filter(|l| !l.starts_with("-----"))
        .flat_map(|l| l.chars())
        .filter(|c| !c.is_whitespace())
        .collect();
    B64_STD.decode(body).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pem_body_strips_armour_and_whitespace() {
        let pem = "-----BEGIN PRIVATE KEY-----\nAAEC\nAw==\n-----END PRIVATE KEY-----\n";
        assert_eq!(pem_body(pem), Some(vec![0, 1, 2, 3]));
        assert_eq!(pem_body("-----BEGIN PRIVATE KEY-----\n!!\n"), None);
    }

    #[test]
    fn message_call_and_cancel_payloads_match_platform_requirements() {
        let msg = Fcm::message(
            "tok",
            &Notice {
                kind: NoticeKind::Message,
                title: "alice",
                body: "New message",
                conversation: "c1",
                call_id: None,
                call_uuid: None,
                caller: None,
                video: false,
                now_secs: 1_700_000_000,
            },
        );
        assert_eq!(msg["message"]["android"]["priority"], "HIGH");
        assert_eq!(msg["message"]["android"]["ttl"], "3600s");
        assert_eq!(msg["message"]["android"]["collapse_key"], "c1");
        assert_eq!(msg["message"]["android"]["notification"]["tag"], "c1");
        assert_eq!(
            msg["message"]["android"]["notification"]["channel_id"],
            "messages"
        );
        assert_eq!(msg["message"]["apns"]["headers"]["apns-push-type"], "alert");
        assert_eq!(msg["message"]["apns"]["headers"]["apns-priority"], "10");
        assert_eq!(msg["message"]["apns"]["headers"]["apns-collapse-id"], "c1");
        assert_eq!(msg["message"]["apns"]["payload"]["aps"]["sound"], "default");

        let call = Fcm::message(
            "tok",
            &Notice {
                kind: NoticeKind::Call,
                title: "alice",
                body: "Incoming call",
                conversation: "c1",
                call_id: Some("call123"),
                call_uuid: Some("uuid-1"),
                caller: Some("alice"),
                video: true,
                now_secs: 1_700_000_000,
            },
        );
        assert!(
            call["message"].get("notification").is_none(),
            "Android calls must be data-only with no top-level notification"
        );
        assert!(call["message"]["android"].get("notification").is_none());
        assert_eq!(call["message"]["android"]["priority"], "HIGH");
        assert_eq!(call["message"]["android"]["ttl"], "30s");
        assert_eq!(
            call["message"]["data"],
            json!({
                "t": "call",
                "c": "c1",
                "call_id": "call123",
                "uuid": "uuid-1",
                "caller": "alice",
                "video": "true",
            })
        );
        assert_eq!(
            call["message"]["apns"]["headers"]["apns-push-type"],
            "alert"
        );
        assert_eq!(call["message"]["apns"]["headers"]["apns-priority"], "10");
        assert_eq!(
            call["message"]["apns"]["headers"]["apns-expiration"],
            "1700000030"
        );
        assert_eq!(
            call["message"]["apns"]["payload"]["aps"]["interruption-level"],
            "time-sensitive"
        );

        let cancel = Fcm::message(
            "tok",
            &Notice {
                kind: NoticeKind::CallCancel,
                title: "Yappitron",
                body: "",
                conversation: "c1",
                call_id: Some("call123"),
                call_uuid: Some("uuid-1"),
                caller: None,
                video: false,
                now_secs: 1_700_000_000,
            },
        );
        assert!(cancel["message"].get("notification").is_none());
        assert_eq!(cancel["message"]["android"]["priority"], "HIGH");
        assert_eq!(
            cancel["message"]["data"],
            json!({
                "t": "call_cancel",
                "c": "c1",
                "call_id": "call123",
                "uuid": "uuid-1",
            })
        );
        assert_eq!(
            cancel["message"]["apns"]["headers"]["apns-push-type"],
            "background"
        );
        assert_eq!(cancel["message"]["apns"]["headers"]["apns-priority"], "5");
        assert_eq!(
            cancel["message"]["apns"]["payload"]["aps"]["content-available"],
            1
        );
    }
}
