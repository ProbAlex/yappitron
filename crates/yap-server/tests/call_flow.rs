//! Calls: the token endpoint (membership, room naming, JWT claims, rate limit) and the `/rtc`
//! proxy to a fake SFU. No real LiveKit is needed here; see the e2e notes in docs/spikes/calls.md.

mod common;

use std::sync::{Arc, Mutex};

use axum::extract::RawQuery;
use axum::extract::ws::{Message as AxMessage, WebSocket, WebSocketUpgrade};
use axum::http::{HeaderMap, Method, StatusCode, header};
use axum::response::IntoResponse;
use axum::routing::get;
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use common::{Client, Harness, calls_harness, calls_harness_keys, harness};
use futures_util::{SinkExt, StreamExt};
use hmac::{Hmac, Mac};
use serde_json::{Value, json};
use sha2::Sha256;
use tokio_tungstenite::tungstenite::Message;

use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use uuid::Uuid;

const SECRET: &str = "test-livekit-secret-0123456789abcdef";

/// What the fake SFU saw: the raw query string of each request, in order.
#[derive(Clone, Default)]
struct Seen(Arc<Mutex<Vec<String>>>);

impl Seen {
    fn last(&self) -> String {
        self.0.lock().unwrap().last().cloned().unwrap_or_default()
    }
}

/// A tiny SFU stand-in: `/rtc` echoes WebSocket messages (and picks the `livekit` subprotocol
/// when offered), `/rtc/validate` answers 200 for `access_token=good` and 403 otherwise.
/// Returns its base URL and what it saw.
async fn fake_sfu() -> (String, Seen) {
    let seen = Seen::default();
    let record = {
        let seen = seen.clone();
        move |raw: Option<String>| seen.0.lock().unwrap().push(raw.unwrap_or_default())
    };
    let ws_handler = {
        let record = record.clone();
        move |RawQuery(q): RawQuery, headers: HeaderMap, ws: WebSocketUpgrade| {
            let record = record.clone();
            async move {
                record(q.clone());
                if !accepted(&q, &headers) {
                    return StatusCode::UNAUTHORIZED.into_response();
                }
                ws.protocols(["livekit"]).on_upgrade(echo).into_response()
            }
        }
    };
    let validate_handler = move |RawQuery(q): RawQuery, headers: HeaderMap| {
        let record = record.clone();
        async move {
            record(q.clone());
            if accepted(&q, &headers) {
                (StatusCode::OK, "success").into_response()
            } else {
                (StatusCode::FORBIDDEN, "invalid token").into_response()
            }
        }
    };
    let app = axum::Router::new()
        .route("/rtc", get(ws_handler.clone()))
        .route("/rtc/v1", get(ws_handler))
        .route("/rtc/validate", get(validate_handler.clone()))
        .route("/rtc/v1/validate", get(validate_handler));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        axum::serve(listener, app).await.unwrap();
    });
    (format!("http://{addr}"), seen)
}

/// Web clients send the token in the query, native clients in `Authorization: Bearer`.
fn accepted(query: &Option<String>, headers: &HeaderMap) -> bool {
    let by_query = query.as_deref().unwrap_or("").contains("access_token=good");
    let by_header = headers
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        == Some("Bearer good");
    by_query || by_header
}

async fn echo(mut socket: WebSocket) {
    while let Some(Ok(msg)) = socket.recv().await {
        match msg {
            AxMessage::Text(_) | AxMessage::Binary(_) => {
                if socket.send(msg).await.is_err() {
                    break;
                }
            }
            AxMessage::Close(_) => break,
            _ => {}
        }
    }
}

/// The fixed domain prefix `calls.rs` hashes with the conversation id for room metadata tags.
const ROOM_TAG_DOMAIN: &[u8] = b"yappitron call room tag v1";

/// A valid 16-byte call id, base64url.
fn call_id(byte: u8) -> String {
    B64.encode([byte; 16])
}

/// First 128 bits of HMAC-SHA256(LiveKit secret, domain || conversation), as 32 hex chars.
fn conversation_tag(conv: &Uuid) -> String {
    let mut mac = Hmac::<Sha256>::new_from_slice(SECRET.as_bytes()).unwrap();
    mac.update(ROOM_TAG_DOMAIN);
    mac.update(conv.as_bytes());
    let digest = mac.finalize().into_bytes();
    let mut out = String::new();
    for b in &digest[..16] {
        out.push_str(&format!("{b:02x}"));
    }
    out
}

async fn start(h: &Harness, c: &Client, conv: Uuid, call: &str) -> (StatusCode, Value) {
    c.post(
        h,
        &format!("/api/v1/conversations/{conv}/call"),
        json!({ "call_id": call }),
    )
    .await
}

/// Alice's conversation with Bob, after Bob accepted (joined). Returns (alice, bob, conv).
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

/// Split and verify an HS256 JWT with the test secret; returns (header, payload).
fn verify_jwt(token: &str) -> (Value, Value) {
    let parts: Vec<&str> = token.split('.').collect();
    assert_eq!(parts.len(), 3, "a JWT has three parts");
    let mut mac = Hmac::<Sha256>::new_from_slice(SECRET.as_bytes()).unwrap();
    mac.update(format!("{}.{}", parts[0], parts[1]).as_bytes());
    let sig = B64.decode(parts[2]).expect("signature is base64url");
    mac.verify_slice(&sig)
        .expect("signed with the LiveKit secret");
    let dec = |p: &str| -> Value {
        serde_json::from_slice(&B64.decode(p).expect("base64url")).expect("json")
    };
    (dec(parts[0]), dec(parts[1]))
}

#[tokio::test]
async fn calls_are_off_by_default() {
    let Some(h) = harness().await else { return };
    let alice = h.user("off").await;

    let (s, v) = alice.get(&h, "/api/v1/calls/config").await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["enabled"], false);
    assert_eq!(v["max_participants"], 10);
    let (s, _) = h
        .call(Method::GET, "/api/v1/calls/config", None, None)
        .await;
    assert_eq!(s, StatusCode::UNAUTHORIZED, "the config needs a session");

    let conv = Uuid::new_v4();
    let (s, _) = start(&h, &alice, conv, &call_id(1)).await;
    assert_eq!(s, StatusCode::NOT_FOUND);
    let (s, _) = h
        .call(
            Method::GET,
            &format!("/api/v1/conversations/{conv}/call/active"),
            None,
            None,
        )
        .await;
    assert_eq!(
        s,
        StatusCode::NOT_FOUND,
        "the active call route is absent when calls are off"
    );

    for path in ["/rtc", "/rtc/validate", "/rtc/v1", "/rtc/v1/validate"] {
        let (s, _) = h.call(Method::GET, path, None, None).await;
        assert_eq!(
            s,
            StatusCode::NOT_FOUND,
            "{path} must be absent when calls are off"
        );
    }
}

#[tokio::test]
async fn only_joined_approved_members_get_a_token() {
    let (upstream, _) = fake_sfu().await;
    let Some(h) = calls_harness(&upstream).await else {
        return;
    };
    let (alice, bob, conv) = joined_pair(&h, "mem").await;

    let (s, v) = alice.get(&h, "/api/v1/calls/config").await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v["enabled"], true);

    // The creator and the accepted invitee are joined.
    assert_eq!(start(&h, &alice, conv, &call_id(1)).await.0, StatusCode::OK);
    assert_eq!(start(&h, &bob, conv, &call_id(1)).await.0, StatusCode::OK);

    // An invited person who has not accepted yet.
    let carol = h.user("memcarol").await;
    let invited = alice.start_conversation(&h, &carol.username).await;
    carol.join_pending(&h).await;
    assert_eq!(
        start(&h, &carol, invited, &call_id(1)).await.0,
        StatusCode::FORBIDDEN
    );

    // A stranger.
    let outsider = h.user("memout").await;
    assert_eq!(
        start(&h, &outsider, conv, &call_id(1)).await.0,
        StatusCode::FORBIDDEN
    );

    // A pending (not yet approved) device of a member account.
    let pending = h.add_pending_device(&alice, "phone").await;
    assert_eq!(
        start(&h, &pending, conv, &call_id(1)).await.0,
        StatusCode::FORBIDDEN
    );
}

#[tokio::test]
async fn token_is_a_valid_livekit_grant_for_the_room() {
    let (upstream, _) = fake_sfu().await;
    let Some(h) = calls_harness(&upstream).await else {
        return;
    };
    let (alice, bob, conv) = joined_pair(&h, "tok").await;

    let (s, v) = start(&h, &alice, conv, &call_id(7)).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let token = v["token"].as_str().unwrap();
    let room = v["room"].as_str().unwrap();
    assert_eq!(v["identity"], alice.device_id);
    assert_eq!(
        v["url"], "/",
        "the SDK appends /rtc itself, so the base is the origin root"
    );

    let (header, claims) = verify_jwt(token);
    assert_eq!(header, json!({"alg": "HS256", "typ": "JWT"}));
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs() as i64;
    assert_eq!(claims["iss"], "APItest");
    assert_eq!(claims["sub"], alice.device_id);
    assert!(claims["nbf"].as_i64().unwrap() <= now);
    let exp = claims["exp"].as_i64().unwrap();
    assert!(
        (exp - now - 600).abs() <= 5,
        "ttl is 10 minutes, got {}",
        exp - now
    );
    assert!(claims.get("name").is_none() && claims.get("metadata").is_none());
    assert_eq!(
        claims["video"],
        json!({
            "room": room,
            "roomJoin": true,
            "canPublish": true,
            "canSubscribe": true,
            "canPublishData": false,
        })
    );
    let tag = conversation_tag(&conv);
    assert_eq!(tag.len(), 32);
    assert!(tag.chars().all(|c| c.is_ascii_hexdigit()));
    let metadata = format!("v1:{tag}:{}", call_id(7));
    assert_eq!(
        claims["roomConfig"],
        json!({"name": room, "metadata": metadata})
    );
    // The metadata tag is a keyed hash, never the conversation id itself.
    assert!(!metadata.contains(&conv.to_string()));
    assert!(!metadata.contains(&B64.encode(conv.as_bytes())));
    assert!(!metadata.contains(&conv.simple().to_string()));

    // Same call, same room and metadata for every member; another call id, another room.
    let (_, bob_v) = start(&h, &bob, conv, &call_id(7)).await;
    assert_eq!(bob_v["room"], room);
    let (_, bob_claims) = verify_jwt(bob_v["token"].as_str().unwrap());
    assert_eq!(bob_claims["roomConfig"]["metadata"], metadata);
    let (_, other_call) = start(&h, &alice, conv, &call_id(8)).await;
    assert_ne!(other_call["room"], room);
    let (_, other_claims) = verify_jwt(other_call["token"].as_str().unwrap());
    assert_ne!(other_claims["roomConfig"]["metadata"], metadata);

    // The room name never contains the conversation id, in any encoding.
    let conv_bytes = conv.as_bytes();
    assert!(!room.contains(&conv.to_string()));
    assert!(!room.contains(&B64.encode(conv_bytes)));
    assert!(!room.contains(&conv.simple().to_string()));
    let room_bytes = B64.decode(room).expect("room is base64url");
    assert_eq!(room_bytes.len(), 32, "a 256-bit HMAC");
    assert!(!room_bytes.windows(16).any(|w| w == conv_bytes));
}

#[tokio::test]
async fn bad_call_ids_are_rejected() {
    let (upstream, _) = fake_sfu().await;
    let Some(h) = calls_harness(&upstream).await else {
        return;
    };
    let (alice, _bob, conv) = joined_pair(&h, "bad").await;

    let too_short = B64.encode([1u8; 15]);
    let too_long = B64.encode([1u8; 33]);
    for bad in [
        "",
        too_short.as_str(),
        too_long.as_str(),
        "not base64 at all!",
        "a+b/c=",
    ] {
        let (s, v) = start(&h, &alice, conv, bad).await;
        assert_eq!(s, StatusCode::BAD_REQUEST, "{bad:?}: {v}");
    }
    let (s, _) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/call"),
            json!({"id": 5}),
        )
        .await;
    assert_eq!(s, StatusCode::BAD_REQUEST, "missing call_id");

    // The 16 and 32 byte ends are allowed.
    assert_eq!(start(&h, &alice, conv, &call_id(2)).await.0, StatusCode::OK);
    let max = B64.encode([3u8; 32]);
    assert_eq!(start(&h, &alice, conv, &max).await.0, StatusCode::OK);
}

#[tokio::test]
async fn tokens_are_rate_limited_per_account() {
    let (upstream, _) = fake_sfu().await;
    let Some(h) = calls_harness(&upstream).await else {
        return;
    };
    let (alice, _bob, conv) = joined_pair(&h, "rate").await;

    for n in 0..60u8 {
        let (s, v) = start(&h, &alice, conv, &call_id(n)).await;
        assert_eq!(s, StatusCode::OK, "request {n}: {v}");
    }
    let (s, _) = start(&h, &alice, conv, &call_id(200)).await;
    assert_eq!(s, StatusCode::TOO_MANY_REQUESTS);
}

#[tokio::test]
async fn rtc_relays_websocket_frames_and_the_query() {
    let (upstream, seen) = fake_sfu().await;
    let Some(h) = calls_harness(&upstream).await else {
        return;
    };
    let addr = h.serve().await;

    let mut request = format!("ws://{addr}/rtc?access_token=good&auto_subscribe=1&sdk=test")
        .into_client_request()
        .unwrap();
    request
        .headers_mut()
        .insert(header::SEC_WEBSOCKET_PROTOCOL, "livekit".parse().unwrap());
    let (mut ws, response) = tokio_tungstenite::connect_async(request).await.unwrap();
    assert_eq!(
        response
            .headers()
            .get(header::SEC_WEBSOCKET_PROTOCOL)
            .unwrap(),
        "livekit",
        "the upstream's chosen subprotocol is echoed"
    );
    assert_eq!(seen.last(), "access_token=good&auto_subscribe=1&sdk=test");

    ws.send(Message::Text("hello sfu".into())).await.unwrap();
    let echoed = next_text(&mut ws).await;
    assert_eq!(echoed, "hello sfu");
    ws.send(Message::Binary(vec![1, 2, 3].into()))
        .await
        .unwrap();
    let back = next_binary(&mut ws).await;
    assert_eq!(back, vec![1, 2, 3]);
    ws.close(None).await.ok();

    // The v1 path is relayed the same way.
    let request = format!("ws://{addr}/rtc/v1?access_token=good")
        .into_client_request()
        .unwrap();
    let (mut ws1, _) = tokio_tungstenite::connect_async(request).await.unwrap();
    ws1.send(Message::Text("v1".into())).await.unwrap();
    assert_eq!(next_text(&mut ws1).await, "v1");
    assert_eq!(seen.last(), "access_token=good");
}

#[tokio::test]
async fn native_clients_send_the_token_in_the_authorization_header() {
    let (upstream, seen) = fake_sfu().await;
    let Some(h) = calls_harness(&upstream).await else {
        return;
    };
    let addr = h.serve().await;

    // The validate request carries no query token at all.
    let http = reqwest::Client::new();
    let ok = http
        .get(format!("http://{addr}/rtc/validate"))
        .header("authorization", "Bearer good")
        .send()
        .await
        .unwrap();
    assert_eq!(ok.status(), 200);
    assert_eq!(ok.text().await.unwrap(), "success");

    // So does the WebSocket: no query token, the bearer header only.
    let mut request = format!("ws://{addr}/rtc?auto_subscribe=1")
        .into_client_request()
        .unwrap();
    request
        .headers_mut()
        .insert(header::AUTHORIZATION, "Bearer good".parse().unwrap());
    let (mut ws, _) = tokio_tungstenite::connect_async(request).await.unwrap();
    ws.send(Message::Text("native".into())).await.unwrap();
    assert_eq!(next_text(&mut ws).await, "native");
    assert_eq!(seen.last(), "auto_subscribe=1");

    // A wrong bearer is refused by the SFU, with its status.
    let mut request = format!("ws://{addr}/rtc").into_client_request().unwrap();
    request
        .headers_mut()
        .insert(header::AUTHORIZATION, "Bearer nope".parse().unwrap());
    match tokio_tungstenite::connect_async(request).await.unwrap_err() {
        tokio_tungstenite::tungstenite::Error::Http(resp) => {
            assert_eq!(resp.status(), StatusCode::UNAUTHORIZED);
        }
        other => panic!("expected the upstream status, got {other:?}"),
    }
}

#[tokio::test]
async fn rtc_reports_the_upstream_rejection() {
    let (upstream, _) = fake_sfu().await;
    let Some(h) = calls_harness(&upstream).await else {
        return;
    };
    let addr = h.serve().await;

    let request = format!("ws://{addr}/rtc?access_token=bad")
        .into_client_request()
        .unwrap();
    let err = tokio_tungstenite::connect_async(request).await.unwrap_err();
    match err {
        tokio_tungstenite::tungstenite::Error::Http(resp) => {
            assert_eq!(resp.status(), StatusCode::UNAUTHORIZED);
        }
        other => panic!("expected the upstream's HTTP status, got {other:?}"),
    }
}

#[tokio::test]
async fn rtc_validate_forwards_status_and_body() {
    let (upstream, seen) = fake_sfu().await;
    let Some(h) = calls_harness(&upstream).await else {
        return;
    };
    let addr = h.serve().await;
    let http = reqwest::Client::new();

    for path in ["/rtc/validate", "/rtc/v1/validate"] {
        let ok = http
            .get(format!(
                "http://{addr}{path}?access_token=good&join_request=x"
            ))
            .send()
            .await
            .unwrap();
        assert_eq!(ok.status(), 200);
        assert_eq!(ok.text().await.unwrap(), "success");

        let denied = http
            .get(format!("http://{addr}{path}?access_token=bad"))
            .send()
            .await
            .unwrap();
        assert_eq!(denied.status(), 403);
        assert_eq!(denied.text().await.unwrap(), "invalid token");
        assert_eq!(seen.last(), "access_token=bad");
    }
}

/// The next text frame from a WebSocket client (pings and pongs skipped).
async fn next_text<S>(ws: &mut S) -> String
where
    S: StreamExt<Item = Result<Message, tokio_tungstenite::tungstenite::Error>> + Unpin,
{
    loop {
        match ws.next().await.expect("open").expect("frame") {
            Message::Text(t) => return t.to_string(),
            Message::Ping(_) | Message::Pong(_) => {}
            other => panic!("expected text, got {other:?}"),
        }
    }
}

/// The next binary frame from a WebSocket client.
async fn next_binary<S>(ws: &mut S) -> Vec<u8>
where
    S: StreamExt<Item = Result<Message, tokio_tungstenite::tungstenite::Error>> + Unpin,
{
    loop {
        match ws.next().await.expect("open").expect("frame") {
            Message::Binary(b) => return b.to_vec(),
            Message::Ping(_) | Message::Pong(_) => {}
            other => panic!("expected binary, got {other:?}"),
        }
    }
}

/// Against a real LiveKit SFU, only when `YAP_TEST_LIVEKIT` names one, e.g.
/// `YAP_TEST_LIVEKIT=http://127.0.0.1:17920 YAP_TEST_LIVEKIT_KEY=... YAP_TEST_LIVEKIT_SECRET=...`
/// (the SFU must be running with that key pair). The token the endpoint issues must pass the
/// SFU's validation through the gateway; a token signed with another secret must not.
#[tokio::test]
async fn real_sfu_accepts_the_issued_token() {
    let Ok(sfu) = std::env::var("YAP_TEST_LIVEKIT") else {
        eprintln!("SKIPPED: set YAP_TEST_LIVEKIT (and _KEY, _SECRET) to run against a real SFU");
        return;
    };
    let key = std::env::var("YAP_TEST_LIVEKIT_KEY").expect("YAP_TEST_LIVEKIT_KEY");
    let secret = std::env::var("YAP_TEST_LIVEKIT_SECRET").expect("YAP_TEST_LIVEKIT_SECRET");
    let Some(h) = calls_harness_keys(&sfu, &key, &secret).await else {
        return;
    };
    let addr = h.serve().await;
    let (alice, _bob, conv) = joined_pair(&h, "real").await;
    let (s, v) = start(&h, &alice, conv, &call_id(9)).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let http = reqwest::Client::new();
    let token = v["token"].as_str().unwrap();
    let ok = http
        .get(format!("http://{addr}/rtc/validate?access_token={token}"))
        .send()
        .await
        .unwrap();
    assert_eq!(ok.status(), 200, "the SFU must accept the token");
    assert_eq!(ok.text().await.unwrap(), "success");
    // Native clients send the same token as a bearer header instead of the query. (The v1 validate
    // also needs the SDK's join_request parameter, so this uses the v0 path.)
    let native = http
        .get(format!("http://{addr}/rtc/validate"))
        .header("authorization", format!("Bearer {token}"))
        .send()
        .await
        .unwrap();
    assert_eq!(native.status(), 200, "the header path must be accepted too");

    // The signalling socket through the gateway: the SFU answers a valid join with binary frames.
    let request = format!("ws://{addr}/rtc?access_token={token}&auto_subscribe=1&protocol=9")
        .into_client_request()
        .unwrap();
    let (mut ws, _) = tokio_tungstenite::connect_async(request).await.unwrap();
    let frame = tokio::time::timeout(std::time::Duration::from_secs(10), ws.next())
        .await
        .expect("the SFU answers within 10 s")
        .expect("open")
        .expect("frame");
    assert!(
        matches!(frame, Message::Binary(_)),
        "expected the SFU's join response, got {frame:?}"
    );
    ws.close(None).await.ok();

    let Some(wrong) =
        calls_harness_keys(&sfu, &key, "another-secret-that-is-long-enough-0123").await
    else {
        return;
    };
    let waddr = wrong.serve().await;
    let (alice, _bob, conv) = joined_pair(&wrong, "real2").await;
    let (_, v) = start(&wrong, &alice, conv, &call_id(9)).await;
    let bad = http
        .get(format!(
            "http://{waddr}/rtc/validate?access_token={}",
            v["token"].as_str().unwrap()
        ))
        .send()
        .await
        .unwrap();
    assert_ne!(
        bad.status(),
        200,
        "a token signed with the wrong secret must be refused"
    );
}
