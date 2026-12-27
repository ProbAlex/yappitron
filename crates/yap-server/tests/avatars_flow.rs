//! Encrypted profile pictures (avatars): upload, self/peer authorization, ETag / 304
//! revalidation, monotonic versioning across delete/reupload, size boundaries, blocks,
//! conversation membership states, and account deletion cascade.
//!
//! Needs `TEST_DATABASE_URL` (see `scripts/check.sh server`); tests skip with a notice otherwise.

mod common;

use axum::body::Body;
use axum::http::{HeaderMap, Method, Request, StatusCode, header};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use common::*;
use http_body_util::BodyExt;
use serde_json::{Value, json};
use tower::ServiceExt;
use uuid::Uuid;
use yap_server::avatars::{MAX_AVATAR_BYTES, MIN_AVATAR_BYTES};

async fn put_avatar(h: &Harness, who: &Client, bytes: Vec<u8>) -> (StatusCode, Value) {
    let req = Request::builder()
        .method(Method::PUT)
        .uri("/api/v1/account/avatar")
        .header("x-forwarded-for", "203.0.113.7")
        .header("authorization", format!("Bearer {}", who.token))
        .header("content-length", bytes.len())
        .body(Body::from(bytes))
        .unwrap();
    let resp = h.app.clone().oneshot(req).await.unwrap();
    let status = resp.status();
    let body = resp.into_body().collect().await.unwrap().to_bytes();
    (status, serde_json::from_slice(&body).unwrap_or(Value::Null))
}

async fn delete_avatar(h: &Harness, who: &Client) -> (StatusCode, Value) {
    h.authed(Method::DELETE, "/api/v1/account/avatar", &who.token, None)
        .await
}

async fn get_avatar(
    h: &Harness,
    who: &Client,
    target: &str,
    if_none_match: Option<&str>,
) -> (StatusCode, HeaderMap, Vec<u8>) {
    let mut req = Request::builder()
        .method(Method::GET)
        .uri(format!("/api/v1/users/{target}/avatar"))
        .header("x-forwarded-for", "203.0.113.7")
        .header("authorization", format!("Bearer {}", who.token));
    if let Some(inm) = if_none_match {
        req = req.header(header::IF_NONE_MATCH, inm);
    }
    let resp = h
        .app
        .clone()
        .oneshot(req.body(Body::empty()).unwrap())
        .await
        .unwrap();
    let status = resp.status();
    let headers = resp.headers().clone();
    let body = resp.into_body().collect().await.unwrap().to_bytes();
    (status, headers, body.to_vec())
}

async fn create_group(h: &Harness, creator: &Client, names: &[&str]) -> Uuid {
    let conv = Uuid::new_v4();
    let mut recipients = vec![];
    let mut kps = vec![];
    for who in names {
        let (s, v) = creator
            .post(h, &format!("/api/v1/users/{who}/key-packages"), json!({}))
            .await;
        assert_eq!(s, StatusCode::OK, "{v}");
        for d in v["devices"].as_array().unwrap() {
            recipients.push(d["device_id"].as_str().unwrap().to_string());
            kps.push(B64.decode(d["key_package"].as_str().unwrap()).unwrap());
        }
    }
    creator.mls.create_conversation(conv.as_bytes()).unwrap();
    let refs: Vec<&[u8]> = kps.iter().map(|k| k.as_slice()).collect();
    let (_commit, welcome) = creator.mls.add_members(conv.as_bytes(), &refs).unwrap();
    let (s, v) = creator
        .post(
            h,
            "/api/v1/conversations",
            json!({"id": conv, "members": names, "welcome": B64.encode(welcome), "recipients": recipients}),
        )
        .await;
    assert_eq!(s, StatusCode::CREATED, "{v}");
    conv
}

#[tokio::test]
async fn upload_fetch_etag_and_monotonic_delete_reupload() {
    let Some(h) = harness().await else { return };
    let alice = h.user("alice").await;

    // Delete before any avatar exists returns version 0.
    let (s, v) = delete_avatar(&h, &alice).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v, json!({ "version": 0 }));

    // Self-fetch before upload is 404.
    let (s, _, _) = get_avatar(&h, &alice, &alice.username, None).await;
    assert_eq!(s, StatusCode::NOT_FOUND);

    // First upload -> version 1.
    let payload1 = vec![0xA1; 128];
    let (s, v) = put_avatar(&h, &alice, payload1.clone()).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v, json!({ "version": 1 }));

    // Self fetch (even with uppercase username) returns exact bytes and required headers.
    let (s, headers, body) = get_avatar(&h, &alice, &alice.username.to_uppercase(), None).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(body, payload1);
    assert_eq!(headers[header::CONTENT_TYPE], "application/octet-stream");
    assert_eq!(headers[header::CONTENT_LENGTH], "128");
    assert_eq!(headers[header::ETAG], "\"v1\"");
    assert_eq!(headers["x-avatar-version"], "1");
    assert_eq!(headers[header::CACHE_CONTROL], "private, no-cache");
    assert_eq!(headers[header::VARY], "Authorization");
    assert_eq!(headers["x-content-type-options"], "nosniff");

    // Conditional GET (ETag 304): strong match, weak match, comma list, and wildcard.
    for inm in ["\"v1\"", "W/\"v1\"", "\"v0\", \"v1\", \"v2\"", "*"] {
        let (s, headers, body) = get_avatar(&h, &alice, &alice.username, Some(inm)).await;
        assert_eq!(s, StatusCode::NOT_MODIFIED, "inm={inm}");
        assert!(body.is_empty(), "inm={inm}");
        assert_eq!(headers[header::ETAG], "\"v1\"");
        assert_eq!(headers["x-avatar-version"], "1");
        assert_eq!(headers[header::CACHE_CONTROL], "private, no-cache");
        assert_eq!(headers[header::VARY], "Authorization");
    }

    // Mismatched If-None-Match returns 200 OK with full payload.
    let (s, headers, body) = get_avatar(&h, &alice, &alice.username, Some("\"v99\"")).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(headers[header::ETAG], "\"v1\"");
    assert_eq!(body, payload1);

    // Delete bumps version to 2 and clears ciphertext -> subsequent GET returns 404.
    let (s, v) = delete_avatar(&h, &alice).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v, json!({ "version": 2 }));

    let (s, _, _) = get_avatar(&h, &alice, &alice.username, None).await;
    assert_eq!(s, StatusCode::NOT_FOUND);

    // Repeated delete is idempotent and does not bump version again.
    let (s, v) = delete_avatar(&h, &alice).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v, json!({ "version": 2 }));

    // Reupload bumps monotonically to version 3.
    let payload3 = vec![0xB3; 256];
    let (s, v) = put_avatar(&h, &alice, payload3.clone()).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v, json!({ "version": 3 }));

    let (s, headers, body) = get_avatar(&h, &alice, &alice.username, Some("\"v1\"")).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(headers[header::ETAG], "\"v3\"");
    assert_eq!(headers["x-avatar-version"], "3");
    assert_eq!(body, payload3);
}

#[tokio::test]
async fn size_bounds_and_auth_enforcement() {
    let Some(h) = harness().await else { return };
    let alice = h.user("alice").await;
    let pending = h.add_pending_device(&alice, "pending laptop").await;

    // Unauthenticated requests are rejected with 401.
    let req = Request::builder()
        .method(Method::PUT)
        .uri("/api/v1/account/avatar")
        .body(Body::from(vec![0u8; MIN_AVATAR_BYTES]))
        .unwrap();
    let resp = h.app.clone().oneshot(req).await.unwrap();
    assert_eq!(resp.status(), StatusCode::UNAUTHORIZED);

    // Pending (unapproved) device cannot upload, delete, or fetch.
    let (s, _) = put_avatar(&h, &pending, vec![1u8; MIN_AVATAR_BYTES]).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    let (s, _) = delete_avatar(&h, &pending).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    let (s, _, _) = get_avatar(&h, &pending, &alice.username, None).await;
    assert_eq!(s, StatusCode::FORBIDDEN);

    // Below minimum size -> 400.
    let (s, _) = put_avatar(&h, &alice, vec![]).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    let (s, _) = put_avatar(&h, &alice, vec![0x42; MIN_AVATAR_BYTES - 1]).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);

    // Exact minimum size -> 200.
    let min_payload = vec![0x42; MIN_AVATAR_BYTES];
    let (s, v) = put_avatar(&h, &alice, min_payload.clone()).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v, json!({ "version": 1 }));
    let (s, _, body) = get_avatar(&h, &alice, &alice.username, None).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(body, min_payload);

    // Exact maximum size (256 * 1024 bytes) fits cleanly inside DefaultBodyLimit -> 200.
    let max_payload = vec![0x7E; MAX_AVATAR_BYTES];
    let (s, v) = put_avatar(&h, &alice, max_payload.clone()).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v, json!({ "version": 2 }));
    let (s, _, body) = get_avatar(&h, &alice, &alice.username, None).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(body.len(), MAX_AVATAR_BYTES);
    assert_eq!(body, max_payload);

    // MAX_AVATAR_BYTES + 1 -> 413 Payload Too Large with consistent JSON error body.
    let (s, v) = put_avatar(&h, &alice, vec![0x7E; MAX_AVATAR_BYTES + 1]).await;
    assert_eq!(s, StatusCode::PAYLOAD_TOO_LARGE);
    assert_eq!(v, json!({ "error": "avatar payload too large" }));
}

#[tokio::test]
async fn peer_authorization_strangers_blocks_and_membership_states() {
    let Some(h) = harness().await else { return };
    let alice = h.user("alice").await;
    let bob = h.user("bob").await;
    let carol = h.user("carol").await;
    let dave = h.user("dave").await;

    let alice_pic = vec![0x11; 64];
    let bob_pic = vec![0x22; 64];
    let carol_pic = vec![0x33; 64];
    assert_eq!(
        put_avatar(&h, &alice, alice_pic.clone()).await.0,
        StatusCode::OK
    );
    assert_eq!(
        put_avatar(&h, &bob, bob_pic.clone()).await.0,
        StatusCode::OK
    );
    assert_eq!(
        put_avatar(&h, &carol, carol_pic.clone()).await.0,
        StatusCode::OK
    );

    // Strangers and unknown/invalid usernames all return identical 404.
    for target in [bob.username.as_str(), "nonexistent_user_xyz", "bad!name"] {
        let (s, _, _) = get_avatar(&h, &alice, target, None).await;
        assert_eq!(s, StatusCode::NOT_FOUND, "target={target}");
    }

    // Message request (Alice joined, Bob invited): NEITHER can fetch the other's avatar before
    // acceptance so an inviter cannot probe an unaccepted target's avatar blob/size/version.
    let dm = alice.start_conversation(&h, &bob.username).await;
    assert_eq!(
        get_avatar(&h, &bob, &alice.username, None).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        get_avatar(&h, &alice, &bob.username, None).await.0,
        StatusCode::NOT_FOUND
    );

    // Once Bob accepts the DM request (both sides 'joined'), BOTH can fetch each other's avatar.
    bob.join_pending(&h).await;
    let (s, _) = bob
        .post(&h, &format!("/api/v1/conversations/{dm}/accept"), json!({}))
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    let (s, _, body) = get_avatar(&h, &bob, &alice.username, None).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(body, alice_pic);
    let (s, _, body) = get_avatar(&h, &alice, &bob.username, None).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(body, bob_pic);

    // Unaccepted request that gets declined stays 404 both before and after decline.
    let declined_dm = bob.start_conversation(&h, &carol.username).await;
    assert_eq!(
        get_avatar(&h, &bob, &carol.username, None).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        get_avatar(&h, &carol, &bob.username, None).await.0,
        StatusCode::NOT_FOUND
    );
    let (s, _) = carol
        .post(
            &h,
            &format!("/api/v1/conversations/{declined_dm}/decline"),
            json!({}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    assert_eq!(
        get_avatar(&h, &carol, &bob.username, None).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        get_avatar(&h, &bob, &carol.username, None).await.0,
        StatusCode::NOT_FOUND
    );

    // Group with Alice (creator), Carol, Dave: invited members get 404 until they accept.
    let grp = create_group(&h, &alice, &[&carol.username, &dave.username]).await;
    assert_eq!(
        get_avatar(&h, &carol, &alice.username, None).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        get_avatar(&h, &alice, &carol.username, None).await.0,
        StatusCode::NOT_FOUND
    );
    carol.join_pending(&h).await;
    dave.join_pending(&h).await;
    for who in [&carol, &dave] {
        let (s, _) = who
            .post(
                &h,
                &format!("/api/v1/conversations/{grp}/accept"),
                json!({}),
            )
            .await;
        assert_eq!(s, StatusCode::NO_CONTENT);
    }

    // Joined peers can fetch each other's avatars.
    let (s, _, body) = get_avatar(&h, &carol, &alice.username, None).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(body, alice_pic);

    // Two-way block hides avatars in BOTH directions:
    // Alice blocks Carol -> neither Alice nor Carol can fetch the other's avatar.
    let (s, _) = h
        .authed(
            Method::PUT,
            &format!("/api/v1/blocks/{}", carol.username),
            &alice.token,
            None,
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    assert_eq!(
        get_avatar(&h, &alice, &carol.username, None).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        get_avatar(&h, &carol, &alice.username, None).await.0,
        StatusCode::NOT_FOUND
    );

    // Unblocking restores access.
    let (s, _) = h
        .authed(
            Method::DELETE,
            &format!("/api/v1/blocks/{}", carol.username),
            &alice.token,
            None,
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    assert_eq!(
        get_avatar(&h, &carol, &alice.username, None).await.0,
        StatusCode::OK
    );

    // Carol leaves the group -> 'left' state revokes access both ways.
    let (s, _) = carol
        .post(&h, &format!("/api/v1/conversations/{grp}/leave"), json!({}))
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    assert_eq!(
        get_avatar(&h, &carol, &alice.username, None).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        get_avatar(&h, &alice, &carol.username, None).await.0,
        StatusCode::NOT_FOUND
    );

    // Alice removes Dave from the group -> 'removed' state revokes access.
    let (_, convs) = alice.get(&h, "/api/v1/conversations").await;
    let base_seq = convs["conversations"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["id"] == grp.to_string())
        .unwrap()["last_seq"]
        .as_i64()
        .unwrap();
    let commit = alice
        .mls
        .remove_members_staged(grp.as_bytes(), &[format!("{}/", dave.username).as_bytes()])
        .unwrap();
    let (s, v) = alice
        .post(
            &h,
            &format!(
                "/api/v1/conversations/{grp}/members/{}/remove",
                dave.username
            ),
            json!({"commit": B64.encode(commit), "base_seq": base_seq}),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");
    alice.mls.confirm_pending(grp.as_bytes()).unwrap();

    assert_eq!(
        get_avatar(&h, &dave, &alice.username, None).await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn account_deletion_cascades_avatar() {
    let Some(h) = harness().await else { return };
    let alice = h.user("alice").await;
    let bob = h.user("bob").await;

    let conv = alice.start_conversation(&h, &bob.username).await;
    bob.join_pending(&h).await;
    let (s, _) = bob
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/accept"),
            json!({}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    let (s, _) = put_avatar(&h, &alice, vec![0x55; 96]).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(
        get_avatar(&h, &bob, &alice.username, None).await.0,
        StatusCode::OK
    );

    let alice_id: Uuid = sqlx::query_scalar("SELECT id FROM accounts WHERE username = $1")
        .bind(&alice.username)
        .fetch_one(&h.db)
        .await
        .unwrap();

    let (s, v) = h
        .authed(
            Method::DELETE,
            "/api/v1/account",
            &alice.token,
            Some(json!({"username": alice.username})),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");

    let remaining: i64 =
        sqlx::query_scalar("SELECT count(*) FROM account_avatars WHERE account_id = $1")
            .bind(alice_id)
            .fetch_one(&h.db)
            .await
            .unwrap();
    assert_eq!(remaining, 0);

    assert_eq!(
        get_avatar(&h, &bob, &alice.username, None).await.0,
        StatusCode::NOT_FOUND
    );
}
