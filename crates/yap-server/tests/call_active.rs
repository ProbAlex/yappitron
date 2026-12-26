//! Active-call discovery against a fake LiveKit Twirp server: membership, rate limit, matching
//! rooms by tagged metadata, list-rooms token grants, and refusing to report "no call" when the SFU
//! is unreachable.

mod common;

use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

use axum::Router;
use axum::body::{Body, Bytes};
use axum::extract::State;
use axum::http::{HeaderMap, HeaderValue, Method, StatusCode, Uri, header};
use axum::response::{IntoResponse, Response};
use axum::routing::post;
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use common::{Client, Harness, calls_harness};
use hmac::{Hmac, Mac};
use serde_json::{Value, json};
use sha2::Sha256;
use uuid::Uuid;

type HmacSha256 = Hmac<Sha256>;

const SECRET: &str = "test-livekit-secret-0123456789abcdef";
/// Must match `ROOM_TAG_DOMAIN` in `calls.rs`.
const ROOM_TAG_DOMAIN: &[u8] = b"yappitron call room tag v1";

#[derive(Clone)]
struct SeenRequest {
    method: Method,
    path: String,
    authorization: Option<String>,
    content_type: Option<String>,
    body: String,
}

#[derive(Clone)]
struct FakeSfu {
    response: Arc<Mutex<(StatusCode, Value)>>,
    seen: Arc<Mutex<Vec<SeenRequest>>>,
}

impl FakeSfu {
    fn new(response: Value) -> Self {
        Self {
            response: Arc::new(Mutex::new((StatusCode::OK, response))),
            seen: Arc::new(Mutex::new(vec![])),
        }
    }

    fn set(&self, status: StatusCode, response: Value) {
        *self.response.lock().unwrap() = (status, response);
    }

    fn last(&self) -> Option<SeenRequest> {
        self.seen.lock().unwrap().last().cloned()
    }

    fn hits(&self) -> usize {
        self.seen.lock().unwrap().len()
    }
}

async fn list_rooms(
    State(fake): State<FakeSfu>,
    method: Method,
    uri: Uri,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let header_str = |name: header::HeaderName| {
        headers
            .get(name)
            .and_then(|v| v.to_str().ok())
            .map(str::to_owned)
    };
    fake.seen.lock().unwrap().push(SeenRequest {
        method,
        path: uri.path().to_string(),
        authorization: header_str(header::AUTHORIZATION),
        content_type: header_str(header::CONTENT_TYPE),
        body: String::from_utf8_lossy(&body).into_owned(),
    });
    let (status, response) = fake.response.lock().unwrap().clone();
    (status, axum::Json(response)).into_response()
}

/// A fake LiveKit RoomService that streams raw chunks with no content-length (chunked) header.
async fn fake_livekit_chunked(chunks: Vec<Vec<u8>>) -> (String, Arc<Mutex<usize>>) {
    let hits = Arc::new(Mutex::new(0usize));
    let seen = hits.clone();
    let app = Router::new().route(
        "/twirp/livekit.RoomService/ListRooms",
        post(move || {
            let chunks = chunks.clone();
            let seen = seen.clone();
            async move {
                *seen.lock().unwrap() += 1;
                let stream = futures_util::stream::iter(
                    chunks
                        .into_iter()
                        .map(|c| Ok::<Bytes, std::io::Error>(Bytes::from(c))),
                );
                let mut resp = Response::new(Body::from_stream(stream));
                resp.headers_mut().insert(
                    header::CONTENT_TYPE,
                    HeaderValue::from_static("application/json"),
                );
                resp
            }
        }),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        axum::serve(listener, app).await.unwrap();
    });
    (format!("http://{addr}"), hits)
}

/// A fake LiveKit RoomService that answers with raw bytes and an optional content-length header.
async fn fake_livekit_raw(
    body: Vec<u8>,
    content_length: Option<String>,
) -> (String, Arc<Mutex<usize>>) {
    let hits = Arc::new(Mutex::new(0usize));
    let seen = hits.clone();
    let app = Router::new().route(
        "/twirp/livekit.RoomService/ListRooms",
        post(move || {
            let body = body.clone();
            let content_length = content_length.clone();
            let seen = seen.clone();
            async move {
                *seen.lock().unwrap() += 1;
                let mut resp = Response::new(Body::from(body));
                resp.headers_mut().insert(
                    header::CONTENT_TYPE,
                    HeaderValue::from_static("application/json"),
                );
                if let Some(len) = content_length {
                    resp.headers_mut()
                        .insert(header::CONTENT_LENGTH, HeaderValue::from_str(&len).unwrap());
                }
                resp
            }
        }),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        axum::serve(listener, app).await.unwrap();
    });
    (format!("http://{addr}"), hits)
}

/// A fake LiveKit RoomService endpoint. Update its response with `FakeSfu::set` between requests.
async fn fake_livekit(response: Value) -> (String, FakeSfu) {
    let fake = FakeSfu::new(response);
    let app = Router::new()
        .route("/twirp/livekit.RoomService/ListRooms", post(list_rooms))
        .with_state(fake.clone());
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        axum::serve(listener, app).await.unwrap();
    });
    (format!("http://{addr}"), fake)
}

/// A URL with nothing listening on it.
async fn closed_base() -> String {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    drop(listener);
    format!("http://{addr}")
}

fn call_id(byte: u8) -> String {
    B64.encode([byte; 16])
}

/// First 128 bits of HMAC-SHA256(secret, domain || conversation), as 32 hex chars.
fn conversation_tag(conv: &Uuid, secret: &str) -> String {
    let mut mac = <HmacSha256 as Mac>::new_from_slice(secret.as_bytes()).unwrap();
    mac.update(ROOM_TAG_DOMAIN);
    mac.update(conv.as_bytes());
    let digest = mac.finalize().into_bytes();
    let mut out = String::new();
    for b in &digest[..16] {
        out.push_str(&format!("{b:02x}"));
    }
    out
}

fn verify_jwt(token: &str, secret: &str) -> (Value, Value) {
    let parts: Vec<&str> = token.split('.').collect();
    assert_eq!(parts.len(), 3, "a JWT has three parts");
    let mut mac = <HmacSha256 as Mac>::new_from_slice(secret.as_bytes()).unwrap();
    mac.update(format!("{}.{}", parts[0], parts[1]).as_bytes());
    let sig = B64.decode(parts[2]).expect("signature is base64url");
    mac.verify_slice(&sig)
        .expect("signed with the LiveKit secret");
    let dec = |p: &str| -> Value {
        serde_json::from_slice(&B64.decode(p).expect("base64url")).expect("json")
    };
    (dec(parts[0]), dec(parts[1]))
}

async fn joined_pair(h: &Harness, label: &str) -> (Client, Client, Uuid) {
    let alice = h.user(&format!("{label}a")).await;
    let bob = h.user(&format!("{label}b")).await;
    let conv = alice.start_conversation(h, &bob.username).await;
    bob.join_pending(h).await;
    let (s, v) = bob
        .post(
            h,
            &format!("/api/v1/conversations/{conv}/accept"),
            json!({}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");
    (alice, bob, conv)
}

async fn active(h: &Harness, c: &Client, conv: Uuid) -> (StatusCode, Value) {
    c.get(h, &format!("/api/v1/conversations/{conv}/call/active"))
        .await
}

#[tokio::test]
async fn active_call_requires_a_session_and_joined_membership() {
    let (upstream, fake) = fake_livekit(json!({"rooms": []})).await;
    let Some(h) = calls_harness(&upstream).await else {
        return;
    };
    let (alice, bob, conv) = joined_pair(&h, "auth").await;
    let path = format!("/api/v1/conversations/{conv}/call/active");

    // No session.
    let (s, _) = h.call(Method::GET, &path, None, None).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    assert_eq!(
        fake.hits(),
        0,
        "unauthenticated requests never reach the SFU"
    );

    // A stranger.
    let outsider = h.user("outs").await;
    assert_eq!(active(&h, &outsider, conv).await.0, StatusCode::FORBIDDEN);

    // A pending device of a member account.
    let pending = h.add_pending_device(&alice, "phone").await;
    assert_eq!(active(&h, &pending, conv).await.0, StatusCode::FORBIDDEN);

    // An invited member who has not accepted yet.
    let carol = h.user("carol").await;
    let invited = alice.start_conversation(&h, &carol.username).await;
    carol.join_pending(&h).await;
    assert_eq!(active(&h, &carol, invited).await.0, StatusCode::FORBIDDEN);
    assert_eq!(fake.hits(), 0, "non-members never reach the SFU");

    // Joined members (creator and accepted invitee) may ask.
    let (s, v) = active(&h, &alice, conv).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v, json!({"call_id": null}));
    let (s, _) = active(&h, &bob, conv).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(fake.hits(), 2);
}

#[tokio::test]
async fn active_call_returns_the_best_matching_active_room() {
    let (upstream, fake) = fake_livekit(json!({"rooms": []})).await;
    let Some(h) = calls_harness(&upstream).await else {
        return;
    };
    let (alice, _bob, conv) = joined_pair(&h, "match").await;
    let tag = conversation_tag(&conv, SECRET);
    let other_tag = "0".repeat(32);

    fake.set(
        StatusCode::OK,
        json!({"rooms": [
            // Same conversation, but nobody is in it: not an ongoing call.
            {
                "name": "room-zero",
                "metadata": format!("v1:{tag}:{}", call_id(1)),
                "num_participants": 0,
                "creation_time": "999",
            },
            // Missing metadata and a different conversation tag are ignored.
            {
                "name": "room-untagged",
                "metadata": "",
                "num_participants": 7,
            },
            {
                "name": "room-other",
                "metadata": format!("v1:{other_tag}:{}", call_id(2)),
                "num_participants": 9,
                "creation_time": "999",
            },
            // A malformed call id is ignored.
            {
                "name": "room-bad",
                "metadata": format!("v1:{tag}:not-base64"),
                "num_participants": 8,
            },
            // Ties on participants prefer the newest room.
            {
                "name": "room-two",
                "metadata": format!("v1:{tag}:{}", call_id(3)),
                "num_participants": 2,
                "creation_time": "100",
            },
            {
                "name": "room-two-newer",
                "metadata": format!("v1:{tag}:{}", call_id(4)),
                "numParticipants": 2,
                "creationTime": "200",
            },
            // More participants wins; same count among the top two uses creation time, and the
            // camelCase aliases LiveKit may emit are accepted too.
            {
                "name": "room-top-old",
                "metadata": format!("v1:{tag}:{}", call_id(5)),
                "num_participants": 3,
                "creation_time": "300",
            },
            {
                "name": "room-top-new",
                "metadata": format!("v1:{tag}:{}", call_id(6)),
                "numParticipants": 3,
                "creationTime": "500",
            },
        ]}),
    );

    let (s, v) = active(&h, &alice, conv).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v, json!({"call_id": call_id(6)}));

    let seen = fake.last().expect("the gateway called ListRooms");
    assert_eq!(seen.method, Method::POST);
    assert_eq!(seen.path, "/twirp/livekit.RoomService/ListRooms");
    assert_eq!(seen.body, "{}");
    assert_eq!(
        seen.content_type
            .as_deref()
            .and_then(|v| v.split(';').next())
            .map(str::trim),
        Some("application/json")
    );

    let auth = seen.authorization.expect("ListRooms Authorization header");
    let token = auth.strip_prefix("Bearer ").expect("Bearer list-rooms JWT");
    let (header, claims) = verify_jwt(token, SECRET);
    assert_eq!(header, json!({"alg": "HS256", "typ": "JWT"}));
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs() as i64;
    assert_eq!(claims["iss"], "APItest");
    assert_eq!(claims["sub"], "yap-server");
    assert!(claims["nbf"].as_i64().unwrap() <= now);
    let exp = claims["exp"].as_i64().unwrap();
    assert!(
        exp > now && exp - now <= 120,
        "list-rooms token is short-lived, got {}",
        exp - now
    );
    assert_eq!(
        claims["video"],
        json!({"roomList": true}),
        "the ListRooms JWT carries only roomList"
    );
}

#[tokio::test]
async fn active_call_returns_null_only_when_the_sfu_answered_with_no_active_room() {
    let (upstream, fake) = fake_livekit(json!({"rooms": []})).await;
    let Some(h) = calls_harness(&upstream).await else {
        return;
    };
    let (alice, _bob, conv) = joined_pair(&h, "none").await;
    let tag = conversation_tag(&conv, SECRET);

    // Empty JSON response (protojson may omit an empty repeated field).
    let (s, v) = active(&h, &alice, conv).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v, json!({"call_id": null}));

    // Matching room but no participants, and an active room for another conversation.
    fake.set(
        StatusCode::OK,
        json!({"rooms": [
            {
                "name": "room-empty",
                "metadata": format!("v1:{tag}:{}", call_id(1)),
                "num_participants": 0,
            },
            {
                "name": "room-other",
                "metadata": format!("v1:{}:{}", "f".repeat(32), call_id(2)),
                "num_participants": 4,
            },
        ]}),
    );
    let (s, v) = active(&h, &alice, conv).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v, json!({"call_id": null}));
}

#[tokio::test]
async fn active_call_reports_sfu_errors_instead_of_a_null_call() {
    let (upstream, fake) = fake_livekit(json!({"rooms": []})).await;
    let Some(h) = calls_harness(&upstream).await else {
        return;
    };
    let (alice, _bob, conv) = joined_pair(&h, "serr").await;

    // An SFU error status must not be reported as "no active call". Its body is not forwarded.
    fake.set(
        StatusCode::INTERNAL_SERVER_ERROR,
        json!({"error": "room-secret-name"}),
    );
    let (s, v) = active(&h, &alice, conv).await;
    assert_eq!(s, StatusCode::BAD_GATEWAY, "{v}");
    assert!(v.get("call_id").is_none(), "must not lie with null: {v}");
    assert_eq!(v["error"], "calls service unavailable");
    assert!(!v.to_string().contains("room-secret-name"));

    // Unparseable success body is also an upstream failure.
    fake.set(StatusCode::OK, json!("not a room list"));
    let (s, v) = active(&h, &alice, conv).await;
    assert_eq!(s, StatusCode::BAD_GATEWAY, "{v}");
    assert!(v.get("call_id").is_none(), "must not lie with null: {v}");
}

#[tokio::test]
async fn active_call_reports_an_unreachable_sfu() {
    let upstream = closed_base().await;
    let Some(h) = calls_harness(&upstream).await else {
        return;
    };
    let (alice, _bob, conv) = joined_pair(&h, "down").await;
    let (s, v) = active(&h, &alice, conv).await;
    assert_eq!(s, StatusCode::BAD_GATEWAY, "{v}");
    assert!(v.get("call_id").is_none(), "must not lie with null: {v}");
    assert_eq!(v["error"], "calls service unavailable");
}

#[tokio::test]
async fn active_call_rejects_an_oversized_sfu_response() {
    let limit = 4 * 1024 * 1024;

    // A chunked response that grows past the cap is rejected while streaming.
    let mut chunks = vec![vec![b' '; 1024 * 1024]; 4];
    chunks.push(br#"{"rooms":[]}"#.to_vec());
    let (upstream, hits) = fake_livekit_chunked(chunks).await;
    let Some(h) = calls_harness(&upstream).await else {
        return;
    };
    let (alice, _bob, conv) = joined_pair(&h, "big").await;
    let (s, v) = active(&h, &alice, conv).await;
    assert_eq!(s, StatusCode::BAD_GATEWAY, "{v}");
    assert_eq!(v["error"], "calls service unavailable");
    assert!(v.get("call_id").is_none());
    assert_eq!(*hits.lock().unwrap(), 1);

    // A declared content-length over the cap is refused before reading the body.
    let (upstream, hits) =
        fake_livekit_raw(br#"{"rooms":[]}"#.to_vec(), Some((limit + 1).to_string())).await;
    let Some(h) = calls_harness(&upstream).await else {
        return;
    };
    let (alice, _bob, conv) = joined_pair(&h, "biglen").await;
    let (s, v) = active(&h, &alice, conv).await;
    assert_eq!(s, StatusCode::BAD_GATEWAY, "{v}");
    assert_eq!(v["error"], "calls service unavailable");
    assert!(v.get("call_id").is_none());
    assert_eq!(*hits.lock().unwrap(), 1);
}

#[tokio::test]
async fn active_call_is_rate_limited_per_account() {
    let (upstream, _fake) = fake_livekit(json!({"rooms": []})).await;
    let Some(h) = calls_harness(&upstream).await else {
        return;
    };
    let (alice, bob, conv) = joined_pair(&h, "rate").await;

    for n in 0..600 {
        let (s, v) = active(&h, &alice, conv).await;
        assert_eq!(s, StatusCode::OK, "request {n}: {v}");
    }
    let (s, _) = active(&h, &alice, conv).await;
    assert_eq!(s, StatusCode::TOO_MANY_REQUESTS);

    // Another account has its own budget.
    let (s, _) = active(&h, &bob, conv).await;
    assert_eq!(s, StatusCode::OK);
}
