//! Push notifications end to end: the routes, the background sender, Web Push (the body is
//! decrypted here with the subscriber's private key), FCM against a fake Google, and the call ring.
//!
//! The fake push service and the fake FCM run in this process on localhost, which needs the
//! `allow_http` test option (the production guard refuses plain http and private addresses).

mod common;

use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::Router;
use axum::body::Bytes;
use axum::extract::State;
use axum::http::{HeaderMap, Method, StatusCode, Uri};
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as B64_STD;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use common::{Client, Harness, Ws, push_harness};
use p256::SecretKey;
use p256::ecdh::diffie_hellman;
use p256::elliptic_curve::sec1::ToEncodedPoint;
use rand::RngCore;
use ring::rand::SystemRandom;
use ring::signature::{
    ECDSA_P256_SHA256_FIXED, ECDSA_P256_SHA256_FIXED_SIGNING, EcdsaKeyPair, KeyPair,
    RSA_PKCS1_2048_8192_SHA256, UnparsedPublicKey,
};
use serde_json::{Value, json};
use uuid::Uuid;
use yap_server::calls::Calls;
use yap_server::config::CallsConfig;
use yap_server::push::PushOptions;
use yap_server::push::apns::Apns;
use yap_server::push::fcm::Fcm;

// ---------------------------------------------------------------- fake push service and FCM

/// Scripted answers for one path: status and body, in order.
type Script = VecDeque<(u16, String)>;

/// Everything the fake received, and scripted answers per path (default 201 for web pushes).
#[derive(Clone)]
struct Fake {
    got: Arc<Mutex<Vec<Captured>>>,
    plan: Arc<Mutex<HashMap<String, Script>>>,
    /// The service account's public key, to check the FCM token request's signature.
    rsa_public: Arc<Vec<u8>>,
    token_seq: Arc<AtomicUsize>,
}

#[derive(Clone, Debug)]
struct Captured {
    path: String,
    headers: HashMap<String, String>,
    body: Vec<u8>,
}

impl Fake {
    fn new(rsa_public: Vec<u8>) -> Self {
        Self {
            got: Arc::default(),
            plan: Arc::default(),
            rsa_public: Arc::new(rsa_public),
            token_seq: Arc::new(AtomicUsize::new(0)),
        }
    }

    fn script(&self, path: &str, answers: &[(u16, &str)]) {
        self.plan.lock().unwrap().insert(
            path.to_string(),
            answers.iter().map(|(s, t)| (*s, t.to_string())).collect(),
        );
    }

    fn captured(&self, path: &str) -> Vec<Captured> {
        self.got
            .lock()
            .unwrap()
            .iter()
            .filter(|c| c.path == path)
            .cloned()
            .collect()
    }
}

async fn route(
    State(f): State<Fake>,
    uri: Uri,
    headers: HeaderMap,
    body: Bytes,
) -> (StatusCode, String) {
    let path = uri.path().to_string();
    let headers: HashMap<String, String> = headers
        .iter()
        .map(|(k, v)| {
            (
                k.as_str().to_string(),
                v.to_str().unwrap_or_default().to_string(),
            )
        })
        .collect();
    f.got.lock().unwrap().push(Captured {
        path: path.clone(),
        headers: headers.clone(),
        body: body.to_vec(),
    });
    if path == "/token" {
        verify_assertion(&body, &f.rsa_public);
        let n = f.token_seq.fetch_add(1, Ordering::SeqCst) + 1;
        return (
            StatusCode::OK,
            json!({"access_token": format!("tok-{n}"), "expires_in": 3600}).to_string(),
        );
    }
    if let Some((status, text)) = f
        .plan
        .lock()
        .unwrap()
        .get_mut(&path)
        .and_then(VecDeque::pop_front)
    {
        return (StatusCode::from_u16(status).unwrap(), text);
    }
    if path.ends_with(":send") {
        let current = f.token_seq.load(Ordering::SeqCst);
        let expected = format!("Bearer tok-{current}");
        if headers.get("authorization").map(String::as_str) != Some(expected.as_str()) {
            return (StatusCode::UNAUTHORIZED, String::new());
        }
        let text = String::from_utf8_lossy(&body);
        if text.contains("tok-dead") {
            let err = json!({"error": {"status": "NOT_FOUND", "details": [{"errorCode": "UNREGISTERED"}]}});
            return (StatusCode::NOT_FOUND, err.to_string());
        }
        return (
            StatusCode::OK,
            json!({"name": "projects/x/messages/1"}).to_string(),
        );
    }
    if path.starts_with("/3/device/") {
        return (StatusCode::OK, String::new());
    }
    (StatusCode::CREATED, String::new())
}

/// Checks the RS256 signature of the service account's JWT (RFC 7523 assertion) and its claims.
fn verify_assertion(form: &[u8], rsa_public: &[u8]) {
    let form: HashMap<String, String> = url::form_urlencoded::parse(form).into_owned().collect();
    assert_eq!(
        form["grant_type"],
        "urn:ietf:params:oauth:grant-type:jwt-bearer"
    );
    let jwt = &form["assertion"];
    let parts: Vec<&str> = jwt.split('.').collect();
    assert_eq!(parts.len(), 3);
    let header: Value = serde_json::from_slice(&B64.decode(parts[0]).unwrap()).unwrap();
    assert_eq!(header["alg"], "RS256");
    let sig = B64.decode(parts[2]).unwrap();
    UnparsedPublicKey::new(&RSA_PKCS1_2048_8192_SHA256, rsa_public)
        .verify(format!("{}.{}", parts[0], parts[1]).as_bytes(), &sig)
        .expect("the assertion is signed by the service account key");
    let claims: Value = serde_json::from_slice(&B64.decode(parts[1]).unwrap()).unwrap();
    assert_eq!(claims["iss"], "svc@yap-test.iam.example");
    assert_eq!(
        claims["scope"],
        "https://www.googleapis.com/auth/firebase.messaging"
    );
    assert!(claims["aud"].as_str().unwrap().ends_with("/token"));
}

/// Serves the fake on localhost and returns its base URL.
async fn serve_fake(f: Fake) -> String {
    let app = Router::new().fallback(route).with_state(f);
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    base
}

/// A throwaway RSA key for the service account, made now and never stored in the repository.
/// Returns the PKCS#8 PEM (what a real service account file holds) and the PKCS#1 public key.
fn fcm_key() -> (String, Vec<u8>) {
    use rsa::pkcs1::EncodeRsaPublicKey;
    use rsa::pkcs8::{EncodePrivateKey, LineEnding};
    let key = rsa::RsaPrivateKey::new(&mut rand::rngs::OsRng, 2048).unwrap();
    let pem = key.to_pkcs8_pem(LineEnding::LF).unwrap().to_string();
    let public = key
        .to_public_key()
        .to_pkcs1_der()
        .unwrap()
        .as_bytes()
        .to_vec();
    (pem, public)
}

/// Writes a service account JSON file (the same shape Google's console downloads) to a temp path.
fn write_service_account(pem: &str, base: &str) -> std::path::PathBuf {
    let json = json!({
        "type": "service_account",
        "project_id": "yap-test",
        "client_email": "svc@yap-test.iam.example",
        "private_key": pem,
        "token_uri": format!("{base}/token"),
    });
    let path = std::env::temp_dir().join(format!("yap-push-sa-{}.json", common::unique("")));
    std::fs::write(&path, json.to_string()).unwrap();
    path
}

// ---------------------------------------------------------------- a subscriber's browser

/// What a browser hands the server when it subscribes: a P-256 key and an auth secret.
struct Browser {
    secret: SecretKey,
    public: Vec<u8>,
    auth: Vec<u8>,
}

impl Browser {
    fn new() -> Self {
        let secret = SecretKey::random(&mut rand::rngs::OsRng);
        let public = secret
            .public_key()
            .to_encoded_point(false)
            .as_bytes()
            .to_vec();
        let mut auth = vec![0u8; 16];
        rand::rngs::OsRng.fill_bytes(&mut auth);
        Self {
            secret,
            public,
            auth,
        }
    }

    fn subscription(&self, endpoint: &str, show_sender: bool, muted: Value) -> Value {
        json!({
            "kind": "web",
            "endpoint": endpoint,
            "p256dh": B64.encode(&self.public),
            "auth": B64.encode(&self.auth),
            "show_sender": show_sender,
            "muted": muted,
        })
    }

    /// Decrypt an `aes128gcm` body (RFC 8188 / RFC 8291), independently of the server's code.
    fn decrypt(&self, body: &[u8]) -> Vec<u8> {
        use aes_gcm::aead::Aead;
        use aes_gcm::{Aes128Gcm, KeyInit, Nonce};
        use hkdf::Hkdf;
        use sha2::Sha256;

        let salt = &body[..16];
        let record_size = u32::from_be_bytes(body[16..20].try_into().unwrap());
        assert_eq!(record_size, 4096);
        let idlen = body[20] as usize;
        let sender_public = &body[21..21 + idlen];
        let ciphertext = &body[21 + idlen..];

        let sender = p256::PublicKey::from_sec1_bytes(sender_public).unwrap();
        let shared = diffie_hellman(self.secret.to_nonzero_scalar(), sender.as_affine());
        let mut key_info = b"WebPush: info\0".to_vec();
        key_info.extend_from_slice(&self.public);
        key_info.extend_from_slice(sender_public);
        let mut ikm = [0u8; 32];
        Hkdf::<Sha256>::new(Some(&self.auth), shared.raw_secret_bytes())
            .expand(&key_info, &mut ikm)
            .unwrap();
        let prk = Hkdf::<Sha256>::new(Some(salt), &ikm);
        let mut cek = [0u8; 16];
        prk.expand(b"Content-Encoding: aes128gcm\0", &mut cek)
            .unwrap();
        let mut nonce = [0u8; 12];
        prk.expand(b"Content-Encoding: nonce\0", &mut nonce)
            .unwrap();
        let padded = Aes128Gcm::new_from_slice(&cek)
            .unwrap()
            .decrypt(Nonce::from_slice(&nonce), ciphertext)
            .expect("the body decrypts with the subscriber's key");
        // Strip the padding: zeros, then the delimiter 0x02 that marks the last record.
        let end = padded.iter().rposition(|b| *b != 0).expect("delimiter");
        assert_eq!(padded[end], 0x02, "last record delimiter");
        padded[..end].to_vec()
    }
}

// ---------------------------------------------------------------- helpers

/// Alice starts a chat with Bob, who accepts it. Returns (alice, bob, conversation).
async fn pair(h: &Harness) -> (Client, Client, Uuid) {
    let (alice, bob) = (h.user("alice").await, h.user("bob").await);
    let conv = alice.start_conversation(h, &bob.username).await;
    bob.join_pending(h).await;
    let (s, _) = bob
        .post(
            h,
            &format!("/api/v1/conversations/{conv}/accept"),
            json!({}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    (alice, bob, conv)
}

/// Encrypt and post a message. `notify` is left out when `None` (what an old client sends).
async fn say(
    h: &Harness,
    from: &Client,
    conv: Uuid,
    text: &str,
    notify: Option<bool>,
) -> StatusCode {
    let ct = from.mls.encrypt(conv.as_bytes(), text.as_bytes()).unwrap();
    let mut body = json!({"kind": 1, "data": B64.encode(ct)});
    if let Some(n) = notify {
        body["notify"] = json!(n);
    }
    let (s, v) = from
        .post(h, &format!("/api/v1/conversations/{conv}/messages"), body)
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");
    s
}

/// Wait until `path` has received `n` requests, or give up after `ms`.
async fn wait_for(f: &Fake, path: &str, n: usize, ms: u64) -> Vec<Captured> {
    let deadline = tokio::time::Instant::now() + Duration::from_millis(ms);
    loop {
        let got = f.captured(path);
        if got.len() >= n || tokio::time::Instant::now() >= deadline {
            return got;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}

async fn settle() {
    tokio::time::sleep(Duration::from_millis(500)).await;
}

async fn subscribe(h: &Harness, device: &Client, body: Value) {
    let (s, v) = h
        .authed(
            Method::PUT,
            "/api/v1/push/subscription",
            &device.token,
            Some(body),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");
}

async fn subscription_rows(h: &Harness, device: &Client) -> i64 {
    let id: Uuid = device.device_id.parse().unwrap();
    sqlx::query_scalar("SELECT count(*) FROM push_subscriptions WHERE device_id = $1")
        .bind(id)
        .fetch_one(&h.db)
        .await
        .unwrap()
}

// ---------------------------------------------------------------- tests

#[tokio::test]
async fn config_and_subscription_routes_are_checked() {
    let fake = Fake::new(vec![]);
    let base = serve_fake(fake.clone()).await;
    // Production rules: https only, no private addresses.
    let Some(h) = push_harness(PushOptions::default(), None).await else {
        return;
    };
    let alice = h.user("alice").await;

    let (s, v) = h.call(Method::GET, "/api/v1/push/config", None, None).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED, "{v}");
    let (s, v) = alice.get(&h, "/api/v1/push/config").await;
    assert_eq!(s, StatusCode::OK);
    let public = B64
        .decode(v["web"]["vapid_public"].as_str().unwrap())
        .unwrap();
    assert_eq!(public.len(), 65);
    assert_eq!(public[0], 0x04);
    assert_eq!(v["fcm"], false);
    assert_eq!(v["apns"], false);
    assert_eq!(v["apns_voip"], false);

    let browser = Browser::new();
    let path = "/api/v1/push/subscription";
    let refused = [
        browser.subscription("http://push.example.test/x", false, json!({})),
        browser.subscription("https://127.0.0.1/x", false, json!({})),
        browser.subscription("https://localhost/x", false, json!({})),
        browser.subscription("https://user:pw@push.example.test/x", false, json!({})),
        browser.subscription("https://push.example.test:8443/x", false, json!({})),
        browser.subscription(
            "https://push.example.test/x",
            false,
            json!({"not-a-chat": -1}),
        ),
        json!({"kind": "web", "endpoint": "https://push.example.test/x", "p256dh": B64.encode([4u8; 65]), "auth": B64.encode([0u8; 16])}),
        json!({"kind": "web", "endpoint": "https://push.example.test/x", "p256dh": B64.encode(&browser.public), "auth": B64.encode([0u8; 8])}),
        json!({"kind": "fcm", "token": "abc", "platform": "ios"}),
        json!({"kind": "apns", "token": "aabbcc"}),
        json!({"kind": "carrier-pigeon"}),
    ];
    for body in refused {
        let (s, v) = h.authed(Method::PUT, path, &alice.token, Some(body)).await;
        assert_eq!(s, StatusCode::BAD_REQUEST, "{v}");
    }
    let conv = Uuid::new_v4();
    let (s, _) = h
        .authed(
            Method::PUT,
            path,
            &alice.token,
            Some(browser.subscription(&format!("{base}/a"), false, json!({conv.to_string(): -5}))),
        )
        .await;
    assert_eq!(s, StatusCode::BAD_REQUEST);

    // A good subscription, then mute, unmute and delete.
    subscribe(
        &h,
        &alice,
        browser.subscription(
            "https://push.example.test/ok",
            true,
            json!({conv.to_string().to_uppercase(): -1}),
        ),
    )
    .await;
    assert_eq!(subscription_rows(&h, &alice).await, 1);
    let (s, _) = alice
        .post(&h, "/api/v1/push/muted", json!({"muted": {}}))
        .await;
    // PUT is the method for muted; POST is not routed.
    assert_eq!(s, StatusCode::METHOD_NOT_ALLOWED);
    let (s, v) = h
        .authed(
            Method::PUT,
            "/api/v1/push/muted",
            &alice.token,
            Some(json!({"muted": {conv.to_string(): 4_000_000_000_000i64}})),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");
    let (s, v) = h
        .authed(
            Method::DELETE,
            "/api/v1/push/subscription",
            &alice.token,
            None,
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");
    assert_eq!(subscription_rows(&h, &alice).await, 0);
}

#[tokio::test]
async fn web_ping_is_encrypted_and_carries_only_the_chat_id() {
    let fake = Fake::new(vec![]);
    let base = serve_fake(fake.clone()).await;
    let Some(h) = push_harness(
        PushOptions {
            allow_http: true,
            fcm: None,
            apns: None,
        },
        None,
    )
    .await
    else {
        return;
    };
    let (alice, bob, conv) = pair(&h).await;
    let bob_browser = Browser::new();
    subscribe(
        &h,
        &bob,
        bob_browser.subscription(&format!("{base}/bob"), false, json!({})),
    )
    .await;

    assert_eq!(
        say(&h, &alice, conv, "secret text", Some(true)).await,
        StatusCode::OK
    );
    let got = wait_for(&fake, "/bob", 1, 5000).await;
    assert_eq!(got.len(), 1, "one ping for Bob");
    let req = &got[0];
    assert_eq!(req.headers["ttl"], "3600");
    assert_eq!(req.headers["urgency"], "normal");
    let topic = &req.headers["topic"];
    assert_eq!(topic.len(), 32, "Topic: 32 characters");
    assert!(
        !topic.contains(&conv.simple().to_string()[..8]),
        "Topic is a hash, not the chat id"
    );
    assert!(
        topic
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_'),
        "Topic: URL-safe characters only"
    );
    assert_eq!(req.headers["content-encoding"], "aes128gcm");

    // Authorization: vapid t=<JWT>, k=<the server's VAPID public key>, audience = the origin only.
    let (_, cfg) = bob.get(&h, "/api/v1/push/config").await;
    let auth = &req.headers["authorization"];
    let rest = auth.strip_prefix("vapid t=").expect("vapid scheme");
    let (jwt, k) = rest.split_once(", k=").expect("k parameter");
    assert_eq!(k, cfg["web"]["vapid_public"].as_str().unwrap());
    let claims: Value =
        serde_json::from_slice(&B64.decode(jwt.split('.').nth(1).unwrap()).unwrap()).unwrap();
    assert_eq!(claims["aud"], base.as_str());
    assert_eq!(claims["sub"], "https://yap.test");

    // The body decrypts, with Bob's key, to the chat id and nothing else.
    let plain = bob_browser.decrypt(&req.body);
    let payload: Value = serde_json::from_slice(&plain).unwrap();
    assert_eq!(payload, json!({"t": "msg", "c": conv.to_string()}));
    assert!(!String::from_utf8_lossy(&plain).contains("secret text"));
}

#[tokio::test]
async fn show_sender_adds_the_username_and_nothing_else() {
    let fake = Fake::new(vec![]);
    let base = serve_fake(fake.clone()).await;
    let Some(h) = push_harness(
        PushOptions {
            allow_http: true,
            fcm: None,
            apns: None,
        },
        None,
    )
    .await
    else {
        return;
    };
    let (alice, bob, conv) = pair(&h).await;
    let browser = Browser::new();
    subscribe(
        &h,
        &bob,
        browser.subscription(&format!("{base}/bob"), true, json!({})),
    )
    .await;
    say(&h, &alice, conv, "hi", Some(true)).await;
    let got = wait_for(&fake, "/bob", 1, 5000).await;
    let payload: Value = serde_json::from_slice(&browser.decrypt(&got[0].body)).unwrap();
    assert_eq!(
        payload,
        json!({"t": "msg", "c": conv.to_string(), "f": alice.username})
    );
}

#[tokio::test]
async fn old_clients_and_explicit_false_never_push() {
    let fake = Fake::new(vec![]);
    let base = serve_fake(fake.clone()).await;
    let Some(h) = push_harness(
        PushOptions {
            allow_http: true,
            fcm: None,
            apns: None,
        },
        None,
    )
    .await
    else {
        return;
    };
    let (alice, bob, conv) = pair(&h).await;
    subscribe(
        &h,
        &bob,
        Browser::new().subscription(&format!("{base}/bob"), false, json!({})),
    )
    .await;
    say(&h, &alice, conv, "no notify field", None).await;
    say(&h, &alice, conv, "notify false", Some(false)).await;
    settle().await;
    assert!(fake.captured("/bob").is_empty());
}

#[tokio::test]
async fn the_sender_never_gets_a_push_and_a_connected_device_gets_none() {
    let fake = Fake::new(vec![]);
    let base = serve_fake(fake.clone()).await;
    let Some(h) = push_harness(
        PushOptions {
            allow_http: true,
            fcm: None,
            apns: None,
        },
        None,
    )
    .await
    else {
        return;
    };
    let (alice, bob, conv) = pair(&h).await;
    subscribe(
        &h,
        &alice,
        Browser::new().subscription(&format!("{base}/alice"), false, json!({})),
    )
    .await;
    subscribe(
        &h,
        &bob,
        Browser::new().subscription(&format!("{base}/bob"), false, json!({})),
    )
    .await;

    // Bob is online: his own socket already shows him the message, so no push.
    let addr = h.serve().await;
    let mut ws = Ws::connect(addr, &bob.token).await;
    say(&h, &alice, conv, "are you there", Some(true)).await;
    settle().await;
    assert!(
        fake.captured("/bob").is_empty(),
        "a connected device gets no push"
    );
    assert!(
        fake.captured("/alice").is_empty(),
        "the sender never gets a push"
    );
    assert!(
        ws.next_of("msg", 2000).await.is_some(),
        "the live socket still gets the message"
    );
    drop(ws);
}

#[tokio::test]
async fn a_muted_chat_gets_no_push_until_unmuted() {
    let fake = Fake::new(vec![]);
    let base = serve_fake(fake.clone()).await;
    let Some(h) = push_harness(
        PushOptions {
            allow_http: true,
            fcm: None,
            apns: None,
        },
        None,
    )
    .await
    else {
        return;
    };
    let (alice, bob, conv) = pair(&h).await;
    let browser = Browser::new();
    subscribe(
        &h,
        &bob,
        browser.subscription(&format!("{base}/bob"), false, json!({conv.to_string(): -1})),
    )
    .await;
    say(&h, &alice, conv, "muted", Some(true)).await;
    settle().await;
    assert!(fake.captured("/bob").is_empty());

    let (s, v) = h
        .authed(
            Method::PUT,
            "/api/v1/push/muted",
            &bob.token,
            Some(json!({"muted": {}})),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");
    say(&h, &alice, conv, "unmuted", Some(true)).await;
    assert_eq!(wait_for(&fake, "/bob", 1, 5000).await.len(), 1);
}

#[tokio::test]
async fn a_blocked_sender_never_pushes_until_unblocked() {
    let fake = Fake::new(vec![]);
    let base = serve_fake(fake.clone()).await;
    let Some(h) = push_harness(
        PushOptions {
            allow_http: true,
            fcm: None,
            apns: None,
        },
        None,
    )
    .await
    else {
        return;
    };
    let (alice, bob, conv) = pair(&h).await;
    let browser = Browser::new();
    subscribe(
        &h,
        &bob,
        browser.subscription(&format!("{base}/bob"), false, json!({})),
    )
    .await;
    let path = format!("/api/v1/blocks/{}", alice.username);
    let (status, _) = h.authed(Method::PUT, &path, &bob.token, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    say(&h, &alice, conv, "blocked", Some(true)).await;
    settle().await;
    assert!(fake.captured("/bob").is_empty());

    let (status, _) = h.authed(Method::DELETE, &path, &bob.token, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    say(&h, &alice, conv, "unblocked", Some(true)).await;
    assert_eq!(wait_for(&fake, "/bob", 1, 5000).await.len(), 1);
}

#[tokio::test]
async fn a_dead_subscription_is_deleted() {
    let fake = Fake::new(vec![]);
    let base = serve_fake(fake.clone()).await;
    let Some(h) = push_harness(
        PushOptions {
            allow_http: true,
            fcm: None,
            apns: None,
        },
        None,
    )
    .await
    else {
        return;
    };
    let (alice, bob, conv) = pair(&h).await;
    fake.script("/bob", &[(410, "")]);
    subscribe(
        &h,
        &bob,
        Browser::new().subscription(&format!("{base}/bob"), false, json!({})),
    )
    .await;
    say(&h, &alice, conv, "gone", Some(true)).await;
    assert_eq!(wait_for(&fake, "/bob", 1, 5000).await.len(), 1);
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    while subscription_rows(&h, &bob).await != 0 {
        assert!(
            tokio::time::Instant::now() < deadline,
            "the row was not deleted"
        );
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}

#[tokio::test]
async fn a_server_error_is_retried_once_and_then_given_up() {
    let fake = Fake::new(vec![]);
    let base = serve_fake(fake.clone()).await;
    let Some(h) = push_harness(
        PushOptions {
            allow_http: true,
            fcm: None,
            apns: None,
        },
        None,
    )
    .await
    else {
        return;
    };
    let (alice, bob, conv) = pair(&h).await;
    fake.script("/bob", &[(503, ""), (201, "")]);
    subscribe(
        &h,
        &bob,
        Browser::new().subscription(&format!("{base}/bob"), false, json!({})),
    )
    .await;
    say(&h, &alice, conv, "retry me", Some(true)).await;
    assert_eq!(
        wait_for(&fake, "/bob", 2, 5000).await.len(),
        2,
        "one retry after a 503"
    );

    // Two failures in a row: exactly one retry, then nothing more.
    let (alice2, bob2, conv2) = pair(&h).await;
    let base2 = format!("{base}/bob2");
    fake.script("/bob2", &[(500, ""), (500, ""), (500, "")]);
    subscribe(
        &h,
        &bob2,
        Browser::new().subscription(&base2, false, json!({})),
    )
    .await;
    say(&h, &alice2, conv2, "still down", Some(true)).await;
    settle().await;
    assert_eq!(fake.captured("/bob2").len(), 2);
    assert_eq!(
        subscription_rows(&h, &bob2).await,
        1,
        "a 500 does not delete the subscription"
    );
}

#[tokio::test]
async fn one_push_per_device_per_chat_every_three_seconds() {
    let fake = Fake::new(vec![]);
    let base = serve_fake(fake.clone()).await;
    let Some(h) = push_harness(
        PushOptions {
            allow_http: true,
            fcm: None,
            apns: None,
        },
        None,
    )
    .await
    else {
        return;
    };
    let (alice, bob, conv) = pair(&h).await;
    subscribe(
        &h,
        &bob,
        Browser::new().subscription(&format!("{base}/bob"), false, json!({})),
    )
    .await;
    say(&h, &alice, conv, "one", Some(true)).await;
    say(&h, &alice, conv, "two", Some(true)).await;
    say(&h, &alice, conv, "three", Some(true)).await;
    settle().await;
    assert_eq!(fake.captured("/bob").len(), 1, "a burst is one banner");
}

#[tokio::test]
async fn a_call_rings_once_with_a_call_payload() {
    let fake = Fake::new(vec![]);
    let base = serve_fake(fake.clone()).await;
    let calls = Calls::new(&CallsConfig {
        key: "APItest".into(),
        secret: "test-livekit-secret-0123456789abcdef".into(),
        internal: url::Url::parse("http://127.0.0.1:9").unwrap(),
    });
    let Some(h) = push_harness(
        PushOptions {
            allow_http: true,
            fcm: None,
            apns: None,
        },
        Some(calls),
    )
    .await
    else {
        return;
    };
    let (alice, bob, conv) = pair(&h).await;
    let browser = Browser::new();
    subscribe(
        &h,
        &bob,
        browser.subscription(&format!("{base}/bob"), true, json!({})),
    )
    .await;
    subscribe(
        &h,
        &alice,
        Browser::new().subscription(&format!("{base}/alice"), false, json!({})),
    )
    .await;

    let mut call_id = [0u8; 16];
    rand::rngs::OsRng.fill_bytes(&mut call_id);
    let call_id = B64.encode(call_id);
    let (s, v) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/call"),
            json!({"call_id": call_id}),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let got = wait_for(&fake, "/bob", 1, 5000).await;
    assert_eq!(got.len(), 1);
    assert_eq!(got[0].headers["ttl"], "30");
    assert_eq!(got[0].headers["urgency"], "high");
    // Call honors show_sender and carries call_id, deterministic UUIDv5, and video flag.
    let payload: Value = serde_json::from_slice(&browser.decrypt(&got[0].body)).unwrap();
    let expected_uuid = yap_server::push::call_uuid(conv, &call_id).to_string();
    assert_eq!(
        payload,
        json!({
            "t": "call",
            "c": conv.to_string(),
            "f": alice.username,
            "call_id": call_id,
            "uuid": expected_uuid,
            "video": false,
        })
    );

    // Joining the same call again does not ring Bob again; the sender is never rung.
    let (s, _) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/call"),
            json!({"call_id": call_id}),
        )
        .await;
    assert_eq!(s, StatusCode::OK);
    settle().await;
    assert_eq!(fake.captured("/bob").len(), 1);
    assert!(fake.captured("/alice").is_empty());
}

#[tokio::test]
async fn native_push_goes_through_fcm_with_collapse_keys() {
    let (pem, public) = fcm_key();
    let fake = Fake::new(public);
    let base = serve_fake(fake.clone()).await;
    let sa_path = write_service_account(&pem, &base);
    let fcm = Fcm::load(&sa_path, "yap-test", &base).expect("service account loads");
    let Some(h) = push_harness(
        PushOptions {
            allow_http: true,
            fcm: Some(fcm),
            apns: None,
        },
        None,
    )
    .await
    else {
        return;
    };
    let (alice, bob, conv) = pair(&h).await;

    let (_, cfg) = bob.get(&h, "/api/v1/push/config").await;
    assert_eq!(cfg["fcm"], true);
    subscribe(&h, &bob, json!({"kind": "fcm", "token": "tok-bob", "platform": "ios", "show_sender": false, "muted": {}})).await;
    say(&h, &alice, conv, "native", Some(true)).await;
    let sent = wait_for(&fake, "/v1/projects/yap-test/messages:send", 1, 5000).await;
    assert_eq!(sent.len(), 1);
    assert_eq!(fake.captured("/token").len(), 1, "one token exchange");
    let msg: Value = serde_json::from_slice(&sent[0].body).unwrap();
    let m = &msg["message"];
    assert_eq!(m["token"], "tok-bob");
    assert_eq!(
        m["notification"],
        json!({"title": "Yappitron", "body": "New message"})
    );
    assert_eq!(m["data"], json!({"c": conv.to_string(), "t": "msg"}));
    assert_eq!(m["android"]["priority"], "HIGH");
    assert_eq!(m["android"]["ttl"], "3600s");
    assert_eq!(m["android"]["collapse_key"], conv.to_string());
    assert_eq!(m["android"]["notification"]["tag"], conv.to_string());
    assert_eq!(m["android"]["notification"]["channel_id"], "messages");
    assert_eq!(m["apns"]["headers"]["apns-push-type"], "alert");
    assert_eq!(m["apns"]["headers"]["apns-priority"], "10");
    assert_eq!(m["apns"]["headers"]["apns-collapse-id"], conv.to_string());
    assert_eq!(m["apns"]["payload"]["aps"]["sound"], "default");
    assert!(!sent[0].body.is_empty());

    // With show_sender, the username is the title. Nothing else changes. (Same chat within 3 s:
    // wait out the rate window first.)
    tokio::time::sleep(Duration::from_millis(3100)).await;
    subscribe(&h, &bob, json!({"kind": "fcm", "token": "tok-bob", "platform": "android", "show_sender": true, "muted": {}})).await;
    say(&h, &alice, conv, "again", Some(true)).await;
    let sent = wait_for(&fake, "/v1/projects/yap-test/messages:send", 2, 5000).await;
    let msg: Value = serde_json::from_slice(&sent[1].body).unwrap();
    assert_eq!(msg["message"]["notification"]["title"], alice.username);
    assert_eq!(msg["message"]["notification"]["body"], "New message");

    // A token FCM calls UNREGISTERED is deleted.
    subscribe(&h, &bob, json!({"kind": "fcm", "token": "tok-dead", "platform": "ios", "show_sender": false, "muted": {}})).await;
    // Wait past the rate window so the next message is pushed.
    tokio::time::sleep(Duration::from_millis(3100)).await;
    say(&h, &alice, conv, "bye", Some(true)).await;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    while subscription_rows(&h, &bob).await != 0 {
        assert!(
            tokio::time::Instant::now() < deadline,
            "UNREGISTERED was not acted on"
        );
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    let _ = std::fs::remove_file(sa_path);
}

fn apns_key() -> (String, Vec<u8>) {
    let rng = SystemRandom::new();
    let doc = EcdsaKeyPair::generate_pkcs8(&ECDSA_P256_SHA256_FIXED_SIGNING, &rng).unwrap();
    let pair =
        EcdsaKeyPair::from_pkcs8(&ECDSA_P256_SHA256_FIXED_SIGNING, doc.as_ref(), &rng).unwrap();
    let public = pair.public_key().as_ref().to_vec();
    let pem = format!(
        "-----BEGIN PRIVATE KEY-----\n{}\n-----END PRIVATE KEY-----\n",
        B64_STD.encode(doc.as_ref())
    );
    (pem, public)
}

async fn voip_rows(h: &Harness, device: &Client) -> i64 {
    let id: Uuid = device.device_id.parse().unwrap();
    sqlx::query_scalar("SELECT count(*) FROM voip_subscriptions WHERE device_id = $1")
        .bind(id)
        .fetch_one(&h.db)
        .await
        .unwrap()
}

#[tokio::test]
async fn apns_voip_delivers_without_duplicate_fcm_and_call_cancel_uses_same_uuid() {
    let (rsa_pem, rsa_pub) = fcm_key();
    let (p8_pem, p256_pub) = apns_key();
    let fake = Fake::new(rsa_pub);
    let base = serve_fake(fake.clone()).await;
    let sa_path = write_service_account(&rsa_pem, &base);
    let fcm = Fcm::load(&sa_path, "yap-test", &base).expect("fcm loads");
    let apns = Apns::from_pkcs8_pem(
        &p8_pem,
        "KEY1234567",
        "TEAM123456",
        "tech.leafyserver.yappitron",
        Some(base.clone()),
    )
    .expect("apns loads");
    let calls = Calls::new(&CallsConfig {
        key: "APItest".into(),
        secret: "test-livekit-secret-0123456789abcdef".into(),
        internal: url::Url::parse("http://127.0.0.1:9").unwrap(),
    });
    let Some(h) = push_harness(
        PushOptions {
            allow_http: true,
            fcm: Some(fcm),
            apns: Some(apns),
        },
        Some(calls),
    )
    .await
    else {
        return;
    };
    let (alice, bob, conv) = pair(&h).await;

    let (_, cfg) = bob.get(&h, "/api/v1/push/config").await;
    assert_eq!(cfg["fcm"], true);
    assert_eq!(cfg["apns_voip"], true);

    // Invalid VoIP tokens are refused.
    for bad in ["", "has space", "../etc/passwd", "a?b=1"] {
        let (s, _) = h
            .authed(
                Method::PUT,
                "/api/v1/push/voip",
                &bob.token,
                Some(json!({"token": bad})),
            )
            .await;
        assert_eq!(s, StatusCode::BAD_REQUEST, "{bad:?}");
    }

    // Bob's iOS device registers BOTH an FCM token (for messages & call_cancel) AND a VoIP token.
    subscribe(
        &h,
        &bob,
        json!({"kind": "fcm", "token": "tok-bob-ios", "platform": "ios", "show_sender": true, "muted": {}}),
    )
    .await;
    let (s, v) = h
        .authed(
            Method::PUT,
            "/api/v1/push/voip",
            &bob.token,
            Some(json!({"token": "aabbccdd11223344", "sandbox": true, "show_sender": true})),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");
    assert_eq!(voip_rows(&h, &bob).await, 1);

    // Alice starts a video call: Bob gets a direct APNs VoIP push and NO duplicate FCM alert.
    let call_id = B64.encode([42u8; 16]);
    let expected_uuid = yap_server::push::call_uuid(conv, &call_id).to_string();
    let (s, v) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/call"),
            json!({"call_id": call_id, "video": true}),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");

    let voip_hits = wait_for(&fake, "/3/device/aabbccdd11223344", 1, 5000).await;
    assert_eq!(voip_hits.len(), 1);
    settle().await;
    assert!(
        fake.captured("/v1/projects/yap-test/messages:send")
            .is_empty(),
        "iOS device with VoIP token must not receive a duplicate FCM call alert"
    );

    let req = &voip_hits[0];
    assert_eq!(req.headers["apns-topic"], "tech.leafyserver.yappitron.voip");
    assert_eq!(req.headers["apns-push-type"], "voip");
    assert_eq!(req.headers["apns-priority"], "10");
    assert!(req.headers["apns-expiration"].parse::<u64>().is_ok());

    // Verify ES256 provider JWT signature and claims.
    let jwt = req.headers["authorization"]
        .strip_prefix("bearer ")
        .expect("bearer jwt");
    let parts: Vec<&str> = jwt.split('.').collect();
    assert_eq!(parts.len(), 3);
    let jwt_header: Value = serde_json::from_slice(&B64.decode(parts[0]).unwrap()).unwrap();
    let jwt_claims: Value = serde_json::from_slice(&B64.decode(parts[1]).unwrap()).unwrap();
    assert_eq!(jwt_header, json!({"alg": "ES256", "kid": "KEY1234567"}));
    assert_eq!(jwt_claims["iss"], "TEAM123456");
    UnparsedPublicKey::new(&ECDSA_P256_SHA256_FIXED, &p256_pub)
        .verify(
            format!("{}.{}", parts[0], parts[1]).as_bytes(),
            &B64.decode(parts[2]).unwrap(),
        )
        .expect("valid ES256 signature");

    let payload: Value = serde_json::from_slice(&req.body).unwrap();
    assert_eq!(
        payload,
        json!({
            "c": conv.to_string(),
            "call_id": call_id,
            "uuid": expected_uuid,
            "caller": alice.username,
            "video": true,
        })
    );

    // Alice cancels the call: sent via regular FCM background push with exact same UUID, NEVER VoIP.
    let (s, v) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/call/cancel"),
            json!({"call_id": call_id}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");
    let fcm_hits = wait_for(&fake, "/v1/projects/yap-test/messages:send", 1, 5000).await;
    assert_eq!(fcm_hits.len(), 1);
    let cancel_msg: Value = serde_json::from_slice(&fcm_hits[0].body).unwrap();
    let cm = &cancel_msg["message"];
    assert!(cm.get("notification").is_none());
    assert_eq!(
        cm["data"],
        json!({
            "t": "call_cancel",
            "c": conv.to_string(),
            "call_id": call_id,
            "uuid": expected_uuid,
        })
    );
    assert_eq!(cm["apns"]["headers"]["apns-push-type"], "background");
    assert_eq!(cm["apns"]["headers"]["apns-priority"], "5");
    assert_eq!(cm["apns"]["payload"]["aps"]["content-available"], 1);
    settle().await;
    assert_eq!(
        fake.captured("/3/device/aabbccdd11223344").len(),
        1,
        "call_cancel must never send a second VoIP push"
    );

    // APNs 410 Gone cleans up the dead VoIP token.
    fake.script(
        "/3/device/deadvoip410",
        &[(410, r#"{"reason":"Unregistered"}"#)],
    );
    let (s, _) = h
        .authed(
            Method::PUT,
            "/api/v1/push/voip",
            &bob.token,
            Some(json!({"token": "deadvoip410", "sandbox": false, "show_sender": false})),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    tokio::time::sleep(Duration::from_millis(3100)).await;
    let call_id2 = B64.encode([43u8; 16]);
    let (s, _) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/call"),
            json!({"call_id": call_id2}),
        )
        .await;
    assert_eq!(s, StatusCode::OK);
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    while voip_rows(&h, &bob).await != 0 {
        assert!(
            tokio::time::Instant::now() < deadline,
            "APNs 410 did not delete voip_subscriptions row"
        );
        tokio::time::sleep(Duration::from_millis(20)).await;
    }

    // APNs 400 BadDeviceToken also cleans up the dead VoIP token.
    fake.script(
        "/3/device/badvoip400",
        &[(400, r#"{"reason":"BadDeviceToken"}"#)],
    );
    let (s, _) = h
        .authed(
            Method::PUT,
            "/api/v1/push/voip",
            &bob.token,
            Some(json!({"token": "badvoip400", "sandbox": false, "show_sender": false})),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    tokio::time::sleep(Duration::from_millis(3100)).await;
    let call_id3 = B64.encode([44u8; 16]);
    let (s, _) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/call"),
            json!({"call_id": call_id3}),
        )
        .await;
    assert_eq!(s, StatusCode::OK);
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    while voip_rows(&h, &bob).await != 0 {
        assert!(
            tokio::time::Instant::now() < deadline,
            "APNs 400 BadDeviceToken did not delete voip_subscriptions row"
        );
        tokio::time::sleep(Duration::from_millis(20)).await;
    }

    // DELETE /api/v1/push/voip removes a live token cleanly.
    let (s, _) = h
        .authed(
            Method::PUT,
            "/api/v1/push/voip",
            &bob.token,
            Some(json!({"token": "livevoiptok", "sandbox": false})),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    assert_eq!(voip_rows(&h, &bob).await, 1);
    let (s, _) = h
        .authed(Method::DELETE, "/api/v1/push/voip", &bob.token, None)
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    assert_eq!(voip_rows(&h, &bob).await, 0);

    let _ = std::fs::remove_file(sa_path);
}

#[tokio::test]
async fn fcm_401_refreshes_token_and_android_call_is_data_only() {
    let (rsa_pem, rsa_pub) = fcm_key();
    let fake = Fake::new(rsa_pub);
    let base = serve_fake(fake.clone()).await;
    let sa_path = write_service_account(&rsa_pem, &base);
    let fcm = Fcm::load(&sa_path, "yap-test", &base).expect("fcm loads");
    let calls = Calls::new(&CallsConfig {
        key: "APItest".into(),
        secret: "test-livekit-secret-0123456789abcdef".into(),
        internal: url::Url::parse("http://127.0.0.1:9").unwrap(),
    });
    let Some(h) = push_harness(
        PushOptions {
            allow_http: true,
            fcm: Some(fcm),
            apns: None,
        },
        Some(calls),
    )
    .await
    else {
        return;
    };
    let (alice, bob, conv) = pair(&h).await;
    subscribe(
        &h,
        &bob,
        json!({"kind": "fcm", "token": "tok-android", "platform": "android", "show_sender": true, "muted": {}}),
    )
    .await;

    // First :send returns 401 Unauthorized: Fcm must clear the cached OAuth2 token, fetch a
    // second token, and immediately retry the send.
    fake.script(
        "/v1/projects/yap-test/messages:send",
        &[(401, r#"{"error":{"code":401,"status":"UNAUTHENTICATED"}}"#)],
    );
    let call_id = B64.encode([77u8; 16]);
    let expected_uuid = yap_server::push::call_uuid(conv, &call_id).to_string();
    let (s, v) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/call"),
            json!({"call_id": call_id, "video": true}),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");

    let sends = wait_for(&fake, "/v1/projects/yap-test/messages:send", 2, 5000).await;
    assert_eq!(sends.len(), 2, "401 must trigger an immediate retry");
    assert_eq!(
        fake.captured("/token").len(),
        2,
        "401 must fetch a fresh OAuth2 access token"
    );
    assert_eq!(sends[0].headers["authorization"], "Bearer tok-1");
    assert_eq!(sends[1].headers["authorization"], "Bearer tok-2");

    // Android call payload must be pure data-only (no top-level `notification`).
    let msg: Value = serde_json::from_slice(&sends[1].body).unwrap();
    let m = &msg["message"];
    assert!(m.get("notification").is_none());
    assert!(m["android"].get("notification").is_none());
    assert_eq!(m["android"]["priority"], "HIGH");
    assert_eq!(m["android"]["ttl"], "30s");
    assert_eq!(
        m["data"],
        json!({
            "t": "call",
            "c": conv.to_string(),
            "call_id": call_id,
            "uuid": expected_uuid,
            "caller": alice.username,
            "video": "true",
        })
    );
    assert_eq!(m["apns"]["headers"]["apns-push-type"], "alert");
    assert_eq!(m["apns"]["headers"]["apns-priority"], "10");
    assert_eq!(
        m["apns"]["payload"]["aps"]["interruption-level"],
        "time-sensitive"
    );

    let _ = std::fs::remove_file(sa_path);
}

#[tokio::test]
async fn message_requests_and_group_invites_push_to_offline_devices() {
    let fake = Fake::new(vec![]);
    let base = serve_fake(fake.clone()).await;
    let Some(h) = push_harness(
        PushOptions {
            allow_http: true,
            fcm: None,
            apns: None,
        },
        None,
    )
    .await
    else {
        return;
    };
    let alice = h.user("alice").await;
    let bob = h.user("bob").await;
    let carol = h.user("carol").await;
    let dan = h.user("dan").await;

    let bob_browser = Browser::new();
    subscribe(
        &h,
        &bob,
        bob_browser.subscription(&format!("{base}/bob"), true, json!({})),
    )
    .await;

    // 1. Creating a 1:1 conversation pushes a message request to Bob immediately.
    let dm = alice.start_conversation(&h, &bob.username).await;
    let got = wait_for(&fake, "/bob", 1, 5000).await;
    assert_eq!(got.len(), 1);
    let payload: Value = serde_json::from_slice(&bob_browser.decrypt(&got[0].body)).unwrap();
    assert_eq!(
        payload,
        json!({"t": "msg", "c": dm.to_string(), "f": alice.username})
    );

    // 2. Sending a message while Bob is still `invited` (not yet accepted) also pushes!
    tokio::time::sleep(Duration::from_millis(3100)).await;
    say(&h, &alice, dm, "hello request", Some(true)).await;
    let got = wait_for(&fake, "/bob", 2, 5000).await;
    assert_eq!(got.len(), 2, "invited recipient receives message pushes");

    // 3. Adding Dan to a group pushes an invite to Dan only (not to already-joined Carol).
    let carol_browser = Browser::new();
    let dan_browser = Browser::new();
    let conv = Uuid::new_v4();
    let mut recipients = vec![];
    let mut kps = vec![];
    for who in [&bob.username, &carol.username] {
        let (_, v) = alice
            .post(&h, &format!("/api/v1/users/{who}/key-packages"), json!({}))
            .await;
        for d in v["devices"].as_array().unwrap() {
            recipients.push(d["device_id"].as_str().unwrap().to_string());
            kps.push(B64.decode(d["key_package"].as_str().unwrap()).unwrap());
        }
    }
    alice.mls.create_conversation(conv.as_bytes()).unwrap();
    let refs: Vec<&[u8]> = kps.iter().map(|k| k.as_slice()).collect();
    let (_c, welcome) = alice.mls.add_members(conv.as_bytes(), &refs).unwrap();
    let (s, v) = alice
        .post(
            &h,
            "/api/v1/conversations",
            json!({"id": conv, "members": [&bob.username, &carol.username], "welcome": B64.encode(welcome), "recipients": recipients}),
        )
        .await;
    assert_eq!(s, StatusCode::CREATED, "{v}");
    carol.join_pending(&h).await;
    carol
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/accept"),
            json!({}),
        )
        .await;

    subscribe(
        &h,
        &carol,
        carol_browser.subscription(&format!("{base}/carol"), false, json!({})),
    )
    .await;
    subscribe(
        &h,
        &dan,
        dan_browser.subscription(&format!("{base}/dan"), true, json!({})),
    )
    .await;

    let (_, dv) = alice
        .post(
            &h,
            &format!("/api/v1/users/{}/key-packages", dan.username),
            json!({}),
        )
        .await;
    let dan_dev = dv["devices"][0]["device_id"].as_str().unwrap().to_string();
    let dan_kp = B64
        .decode(dv["devices"][0]["key_package"].as_str().unwrap())
        .unwrap();
    let (commit, welcome) = alice
        .mls
        .add_members_staged(conv.as_bytes(), &[dan_kp.as_slice()])
        .unwrap();
    let (s, v) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/members"),
            json!({
                "username": dan.username,
                "commit": B64.encode(commit),
                "welcome": B64.encode(welcome),
                "recipients": [dan_dev],
                "base_seq": 0,
            }),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");
    alice.mls.confirm_pending(conv.as_bytes()).unwrap();

    let dan_got = wait_for(&fake, "/dan", 1, 5000).await;
    assert_eq!(dan_got.len(), 1);
    let dan_payload: Value =
        serde_json::from_slice(&dan_browser.decrypt(&dan_got[0].body)).unwrap();
    assert_eq!(
        dan_payload,
        json!({"t": "msg", "c": conv.to_string(), "f": alice.username})
    );
    settle().await;
    assert!(
        fake.captured("/carol").is_empty(),
        "already-joined members do not get a push when someone else is invited"
    );
}

#[tokio::test]
async fn apns_only_message_voip_call_cancel_and_cleanup() {
    let (p8_pem, p256_pub) = apns_key();
    let fake = Fake::new(vec![]);
    let base = serve_fake(fake.clone()).await;
    let apns = Apns::from_pkcs8_pem(
        &p8_pem,
        "KEY1234567",
        "TEAM123456",
        "tech.leafyserver.yappitron",
        Some(base),
    )
    .expect("apns loads");
    let calls = Calls::new(&CallsConfig {
        key: "APItest".into(),
        secret: "test-livekit-secret-0123456789abcdef".into(),
        internal: url::Url::parse("http://127.0.0.1:9").unwrap(),
    });
    // APNs ONLY — no FCM configured!
    let Some(h) = push_harness(
        PushOptions {
            allow_http: true,
            fcm: None,
            apns: Some(apns),
        },
        Some(calls),
    )
    .await
    else {
        return;
    };
    let (alice, bob, conv) = pair(&h).await;

    let (_, cfg) = bob.get(&h, "/api/v1/push/config").await;
    assert_eq!(cfg["fcm"], false);
    assert_eq!(cfg["apns"], true);
    assert_eq!(cfg["apns_voip"], true);

    // Invalid APNs tokens are refused.
    for bad in ["", "has space", "../etc/passwd", "a?b=1"] {
        let (s, _) = h
            .authed(
                Method::PUT,
                "/api/v1/push/subscription",
                &bob.token,
                Some(json!({"kind": "apns", "token": bad, "sandbox": true})),
            )
            .await;
        assert_eq!(s, StatusCode::BAD_REQUEST, "{bad:?}");
    }

    // Bob registers an APNs alert token (muted initially) and then a VoIP token (omitting muted
    // so it seeds from push_subscriptions).
    subscribe(
        &h,
        &bob,
        json!({
            "kind": "apns",
            "token": "apnsalert01",
            "sandbox": true,
            "show_sender": true,
            "muted": { conv.to_string(): -1 }
        }),
    )
    .await;
    let (s, v) = h
        .authed(
            Method::PUT,
            "/api/v1/push/voip",
            &bob.token,
            Some(json!({"token": "apnsvoip01", "sandbox": true, "show_sender": true})),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");

    // While muted, neither message nor call pushes fire.
    say(&h, &alice, conv, "muted msg", Some(true)).await;
    settle().await;
    assert!(fake.captured("/3/device/apnsalert01").is_empty());

    // Unmuting via PUT /api/v1/push/subscription clears muted for BOTH alert and VoIP (no stale
    // vs.muted shadowing).
    subscribe(
        &h,
        &bob,
        json!({
            "kind": "apns",
            "token": "apnsalert01",
            "sandbox": true,
            "show_sender": true,
            "muted": {}
        }),
    )
    .await;

    // 1. Direct APNs message alert.
    say(&h, &alice, conv, "hello apns", Some(true)).await;
    let msg_hits = wait_for(&fake, "/3/device/apnsalert01", 1, 5000).await;
    assert_eq!(msg_hits.len(), 1);
    let req = &msg_hits[0];
    assert_eq!(req.headers["apns-topic"], "tech.leafyserver.yappitron");
    assert_eq!(req.headers["apns-push-type"], "alert");
    assert_eq!(req.headers["apns-priority"], "10");
    assert_eq!(req.headers["apns-collapse-id"], conv.to_string());
    assert!(req.headers["apns-expiration"].parse::<u64>().is_ok());

    let jwt = req.headers["authorization"]
        .strip_prefix("bearer ")
        .expect("bearer jwt");
    let parts: Vec<&str> = jwt.split('.').collect();
    UnparsedPublicKey::new(&ECDSA_P256_SHA256_FIXED, &p256_pub)
        .verify(
            format!("{}.{}", parts[0], parts[1]).as_bytes(),
            &B64.decode(parts[2]).unwrap(),
        )
        .expect("valid ES256 signature");

    let body: Value = serde_json::from_slice(&req.body).unwrap();
    assert_eq!(
        body,
        json!({
            "aps": {
                "alert": {
                    "title": alice.username,
                    "body": "New message",
                },
                "sound": "default",
                "thread-id": conv.to_string(),
            },
            "t": "msg",
            "c": conv.to_string(),
        })
    );

    // 2. Call start: VoIP push ONLY, no duplicate APNs alert.
    let call_id = B64.encode([51u8; 16]);
    let expected_uuid = yap_server::push::call_uuid(conv, &call_id).to_string();
    let (s, v) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/call"),
            json!({"call_id": call_id, "video": true}),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let voip_hits = wait_for(&fake, "/3/device/apnsvoip01", 1, 5000).await;
    assert_eq!(voip_hits.len(), 1);
    assert_eq!(
        voip_hits[0].headers["apns-topic"],
        "tech.leafyserver.yappitron.voip"
    );
    assert_eq!(voip_hits[0].headers["apns-push-type"], "voip");
    settle().await;
    assert_eq!(
        fake.captured("/3/device/apnsalert01").len(),
        1,
        "VoIP-capable iOS device must not receive a duplicate APNs alert on call start"
    );

    // 3. Call cancel: APNs background push on the alert token with matching UUID, NEVER VoIP.
    let (s, v) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/call/cancel"),
            json!({"call_id": call_id}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");
    let hits = wait_for(&fake, "/3/device/apnsalert01", 2, 5000).await;
    assert_eq!(hits.len(), 2);
    let cancel_req = &hits[1];
    assert_eq!(
        cancel_req.headers["apns-topic"],
        "tech.leafyserver.yappitron"
    );
    assert_eq!(cancel_req.headers["apns-push-type"], "background");
    assert_eq!(cancel_req.headers["apns-priority"], "5");
    assert!(!cancel_req.headers.contains_key("apns-collapse-id"));
    let cancel_body: Value = serde_json::from_slice(&cancel_req.body).unwrap();
    assert_eq!(
        cancel_body,
        json!({
            "aps": { "content-available": 1 },
            "t": "call_cancel",
            "c": conv.to_string(),
            "call_id": call_id,
            "uuid": expected_uuid,
        })
    );
    settle().await;
    assert_eq!(
        fake.captured("/3/device/apnsvoip01").len(),
        1,
        "call_cancel must never send a second VoIP push"
    );

    // 4. Without a VoIP token, call falls back to APNs time-sensitive CallFallback alert.
    let (s, _) = h
        .authed(Method::DELETE, "/api/v1/push/voip", &bob.token, None)
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    tokio::time::sleep(Duration::from_millis(3100)).await;
    let call_id2 = B64.encode([52u8; 16]);
    let expected_uuid2 = yap_server::push::call_uuid(conv, &call_id2).to_string();
    let (s, v) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/call"),
            json!({"call_id": call_id2, "video": false}),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let hits = wait_for(&fake, "/3/device/apnsalert01", 3, 5000).await;
    assert_eq!(hits.len(), 3);
    let fb_req = &hits[2];
    assert_eq!(fb_req.headers["apns-topic"], "tech.leafyserver.yappitron");
    assert_eq!(fb_req.headers["apns-push-type"], "alert");
    assert_eq!(fb_req.headers["apns-priority"], "10");
    assert_eq!(fb_req.headers["apns-collapse-id"], conv.to_string());
    let fb_body: Value = serde_json::from_slice(&fb_req.body).unwrap();
    assert_eq!(
        fb_body,
        json!({
            "aps": {
                "alert": {
                    "title": alice.username,
                    "body": "Incoming call",
                },
                "sound": "default",
                "interruption-level": "time-sensitive",
                "thread-id": conv.to_string(),
            },
            "t": "call",
            "c": conv.to_string(),
            "call_id": call_id2,
            "uuid": expected_uuid2,
            "caller": alice.username,
            "video": false,
        })
    );

    // 5. APNs 410 Gone deletes the APNs push_subscriptions row.
    fake.script(
        "/3/device/apnsdead410",
        &[(410, r#"{"reason":"Unregistered"}"#)],
    );
    subscribe(
        &h,
        &bob,
        json!({"kind": "apns", "token": "apnsdead410", "sandbox": false, "show_sender": false}),
    )
    .await;
    tokio::time::sleep(Duration::from_millis(3100)).await;
    say(&h, &alice, conv, "gone 410", Some(true)).await;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    while subscription_rows(&h, &bob).await != 0 {
        assert!(
            tokio::time::Instant::now() < deadline,
            "APNs 410 did not delete push_subscriptions row"
        );
        tokio::time::sleep(Duration::from_millis(20)).await;
    }

    // 6. APNs 400 BadDeviceToken also deletes the APNs push_subscriptions row.
    fake.script(
        "/3/device/apnsbad400",
        &[(400, r#"{"reason":"BadDeviceToken"}"#)],
    );
    subscribe(
        &h,
        &bob,
        json!({"kind": "apns", "token": "apnsbad400", "sandbox": false, "show_sender": false}),
    )
    .await;
    tokio::time::sleep(Duration::from_millis(3100)).await;
    say(&h, &alice, conv, "bad 400", Some(true)).await;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    while subscription_rows(&h, &bob).await != 0 {
        assert!(
            tokio::time::Instant::now() < deadline,
            "APNs 400 BadDeviceToken did not delete push_subscriptions row"
        );
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}

#[tokio::test]
async fn call_push_gates_on_device_cursors_and_ws_bg_disconnects_immediately() {
    let (p8_pem, _) = apns_key();
    let fake = Fake::new(vec![]);
    let base = serve_fake(fake.clone()).await;
    let apns = Apns::from_pkcs8_pem(
        &p8_pem,
        "KEY1234567",
        "TEAM123456",
        "tech.leafyserver.yappitron",
        Some(base),
    )
    .expect("apns loads");
    let calls = Calls::new(&CallsConfig {
        key: "APItest".into(),
        secret: "test-livekit-secret-0123456789abcdef".into(),
        internal: url::Url::parse("http://127.0.0.1:9").unwrap(),
    });
    let Some(h) = push_harness(
        PushOptions {
            allow_http: true,
            fcm: None,
            apns: Some(apns),
        },
        Some(calls),
    )
    .await
    else {
        return;
    };
    let (alice, bob, conv) = pair(&h).await;

    // Second approved device for Bob that has NOT been added to `conv` (no device_cursors row).
    let bob_unjoined = h.add_device(&bob, "bob-ipad").await;

    // Register APNs + VoIP tokens for both devices.
    subscribe(
        &h,
        &bob,
        json!({"kind": "apns", "token": "bob-main-alert", "sandbox": false}),
    )
    .await;
    let (s, v) = h
        .authed(
            Method::PUT,
            "/api/v1/push/voip",
            &bob.token,
            Some(json!({"token": "bob-main-voip", "sandbox": false})),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");

    subscribe(
        &h,
        &bob_unjoined,
        json!({"kind": "apns", "token": "bob-unjoined-alert", "sandbox": false}),
    )
    .await;
    let (s, v) = h
        .authed(
            Method::PUT,
            "/api/v1/push/voip",
            &bob_unjoined.token,
            Some(json!({"token": "bob-unjoined-voip", "sandbox": false})),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");

    // Connect Bob's main device over WebSocket, then send {"t":"bg"} as the mobile client does
    // when backgrounding. The server must close and disconnect immediately.
    let addr = h.serve().await;
    let mut ws = Ws::connect(addr, &bob.token).await;
    let started = tokio::time::Instant::now();
    ws.send(json!({"t": "bg"})).await;
    assert!(
        ws.next(500).await.is_none(),
        "server must close the socket immediately upon {{\"t\":\"bg\"}}"
    );
    assert!(
        started.elapsed() < Duration::from_millis(300),
        "bg disconnect should complete promptly"
    );

    // Immediately start a call: Bob's main device (disconnected via bg AND MLS-joined) gets the
    // VoIP push; Bob's unjoined device (no device_cursors row) gets nothing at all.
    let call_id = B64.encode([61u8; 16]);
    let (s, v) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/call"),
            json!({"call_id": call_id, "video": false}),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");

    let main_voip = wait_for(&fake, "/3/device/bob-main-voip", 1, 5000).await;
    assert_eq!(
        main_voip.len(),
        1,
        "device disconnected via bg must receive push immediately"
    );
    settle().await;
    assert!(
        fake.captured("/3/device/bob-unjoined-voip").is_empty(),
        "device without device_cursors row must not receive VoIP push"
    );
    assert!(
        fake.captured("/3/device/bob-unjoined-alert").is_empty(),
        "device without device_cursors row must not receive APNs alert push"
    );
}
