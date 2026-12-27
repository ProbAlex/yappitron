//! Store-launch compliance, moderation, account suspension, legal/well-known routes,
//! session/device WS teardown, and backend security/correctness fixes.
//!
//! Needs `TEST_DATABASE_URL` (see `scripts/check.sh server`); tests skip with a notice otherwise.

mod common;

use std::sync::Arc;
use std::time::Duration;

use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use common::*;
use http_body_util::BodyExt;
use serde_json::{Value, json};
use tower::ServiceExt;
use uuid::Uuid;
use yap_core::auth;
use yap_server::mail::MemoryMailer;
use yap_server::{AppState, migrate, router, serve_web};

async fn raw_get(
    app: &axum::Router,
    path: &str,
    extra: Option<(&str, &str)>,
) -> axum::http::Response<Body> {
    let mut req = Request::builder().method(Method::GET).uri(path);
    if let Some((k, v)) = extra {
        req = req.header(k, v);
    }
    app.clone()
        .oneshot(req.body(Body::empty()).unwrap())
        .await
        .unwrap()
}

// ---------- legal pages & .well-known ----------

#[tokio::test]
async fn legal_pages_and_well_known_routes_work_and_beat_web_fallback() {
    let Ok(url) = std::env::var("TEST_DATABASE_URL") else {
        eprintln!("SKIPPED: set TEST_DATABASE_URL to run server integration tests");
        return;
    };
    let db = sqlx::postgres::PgPoolOptions::new()
        .max_connections(5)
        .connect(&url)
        .await
        .unwrap();
    migrate(&db).await.unwrap();
    let mailer = Arc::new(MemoryMailer::default());

    // 1. Default (no Apple Team ID / Android SHA-256 configured).
    let default_state = AppState::new(db.clone(), &[9u8; 32], "yap.example.org", mailer.clone())
        .await
        .unwrap();
    let default_app = router(default_state);
    let resp = raw_get(
        &default_app,
        "/.well-known/apple-app-site-association",
        None,
    )
    .await;
    assert_eq!(resp.status(), StatusCode::OK);
    assert_eq!(resp.headers()[header::CONTENT_TYPE], "application/json");
    assert_eq!(resp.headers()[header::CACHE_CONTROL], "no-cache");
    let aasa: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(aasa, json!({"applinks": {"details": []}}));

    let resp = raw_get(&default_app, "/.well-known/assetlinks.json", None).await;
    assert_eq!(resp.status(), StatusCode::OK);
    assert_eq!(resp.headers()[header::CONTENT_TYPE], "application/json");
    assert_eq!(resp.headers()[header::CACHE_CONTROL], "no-cache");
    let links: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(links, json!([]));

    // 2. Configured Apple Team ID + Android SHA-256 + serve_web fallback.
    let dir = std::env::temp_dir().join(unique("yap-legal-web-"));
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("index.html"), "<!doctype html><title>SPA</title>").unwrap();

    let configured_state = AppState::new(db, &[9u8; 32], "yap.leafyserver.tech", mailer)
        .await
        .unwrap()
        .with_apple_team_id(Some("ABC1234567"))
        .with_android_sha256(vec!["AA:BB:CC".into(), "11:22:33".into()]);
    let app = serve_web(router(configured_state), &dir);

    for (path, must_contain) in [
        (
            "/privacy",
            &[
                "Privacy Policy",
                "OPAQUE",
                "Alexander Dial",
                "alex.dial@outlook.com",
                "yap.leafyserver.tech",
                "13",
            ][..],
        ),
        (
            "/terms",
            &[
                "Terms of Use",
                "zero tolerance",
                "24 hours",
                "New York",
                "AGPLv3",
                "Alexander Dial",
            ][..],
        ),
        (
            "/support",
            &["Support", "alex.dial@outlook.com", "24 hours"][..],
        ),
        (
            "/delete-account",
            &[
                "Delete account",
                "alex.dial@outlook.com",
                "yap.leafyserver.tech",
            ][..],
        ),
        (
            "/child-safety",
            &["CSAE", "CSAM", "NCMEC", "13", "alex.dial@outlook.com"][..],
        ),
    ] {
        let resp = raw_get(&app, path, None).await;
        assert_eq!(resp.status(), StatusCode::OK, "{path}");
        assert!(
            resp.headers()[header::CONTENT_TYPE]
                .to_str()
                .unwrap()
                .contains("text/html"),
            "{path}"
        );
        let bytes = resp.into_body().collect().await.unwrap().to_bytes();
        let html = String::from_utf8(bytes.to_vec()).unwrap();
        assert!(
            !html.contains("<title>SPA</title>"),
            "{path} must not fall through to index.html"
        );
        assert!(
            !html.to_ascii_lowercase().contains("<script"),
            "{path} must contain zero scripts"
        );
        for needle in must_contain {
            assert!(
                html.to_ascii_lowercase()
                    .contains(&needle.to_ascii_lowercase()),
                "{path} missing {needle:?}"
            );
        }

        // Compression works on legal pages too.
        let gz = raw_get(&app, path, Some(("accept-encoding", "gzip"))).await;
        assert_eq!(
            gz.headers()
                .get(header::CONTENT_ENCODING)
                .and_then(|v| v.to_str().ok()),
            Some("gzip")
        );
    }

    let resp = raw_get(&app, "/.well-known/apple-app-site-association", None).await;
    assert_eq!(resp.status(), StatusCode::OK);
    let aasa: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(
        aasa,
        json!({
            "applinks": {
                "details": [{
                    "appIDs": ["ABC1234567.tech.leafyserver.yappitron"],
                    "components": [{ "/": "/@*" }]
                }]
            }
        })
    );

    let resp = raw_get(&app, "/.well-known/assetlinks.json", None).await;
    assert_eq!(resp.status(), StatusCode::OK);
    let links: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(
        links,
        json!([{
            "relation": ["delegate_permission/common.handle_all_urls"],
            "target": {
                "namespace": "android_app",
                "package_name": "tech.leafyserver.yappitron",
                "sha256_cert_fingerprints": ["AA:BB:CC", "11:22:33"]
            }
        }])
    );

    std::fs::remove_dir_all(&dir).unwrap();
}

// ---------- moderation reports, atomic block events & account suspension ----------

#[tokio::test]
async fn moderation_reports_record_atomically_alert_without_pii_and_rate_limit() {
    let Some(h) = harness().await else { return };
    let alice = h.user("alice").await;
    let bob = h.user("bob").await;

    // Unauthenticated rejected.
    let (s, _) = h.post("/api/v1/reports", json!({"reason": "spam"})).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);

    // Invalid reason or oversized fields rejected.
    for bad in [
        json!({"reason": "annoying"}),
        json!({"reason": "spam", "details": "x".repeat(2001)}),
        json!({"reason": "spam", "excerpt": "y".repeat(2001)}),
        json!({"reason": "spam", "message_seq": -1}),
    ] {
        let (s, _) = alice.post(&h, "/api/v1/reports", bad).await;
        assert_eq!(s, StatusCode::BAD_REQUEST);
    }

    let conv = Uuid::new_v4();
    let secret_excerpt = "TOP_SECRET_DECRYPTED_EXCERPT_999";
    let (s, v) = alice
        .post(
            &h,
            "/api/v1/reports",
            json!({
                "reason": "harassment",
                "target_username": bob.username.to_uppercase(),
                "conversation_id": conv,
                "message_seq": 7,
                "details": "repeated abusive messages",
                "excerpt": secret_excerpt,
            }),
        )
        .await;
    assert_eq!(s, StatusCode::CREATED, "{v}");
    let report_id: Uuid = v["id"].as_str().unwrap().parse().unwrap();

    // Verify moderation_reports AND moderation_events were created atomically.
    let (stored_reason, stored_target, stored_status): (String, Option<String>, String) =
        sqlx::query_as(
            "SELECT reason, target_username, status FROM moderation_reports WHERE id = $1",
        )
        .bind(report_id)
        .fetch_one(&h.db)
        .await
        .unwrap();
    assert_eq!(stored_reason, "harassment");
    assert_eq!(stored_target.as_deref(), Some(bob.username.as_str()));
    assert_eq!(stored_status, "open");

    let event_kind: String =
        sqlx::query_scalar("SELECT kind FROM moderation_events WHERE report_id = $1")
            .bind(report_id)
            .fetch_one(&h.db)
            .await
            .unwrap();
    assert_eq!(event_kind, "report");

    // Wait for best-effort operator alert email; verify NO PII or excerpt leaked over SMTP.
    let mut alert = None;
    for _ in 0..40 {
        alert = h.mailer.sent().into_iter().find(|(to, _, body)| {
            to == "alex.dial@outlook.com" && body.contains(&report_id.to_string())
        });
        if alert.is_some() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    let (_, subject, body) = alert.expect("operator alert email sent");
    assert!(subject.contains("harassment"));
    assert!(body.contains("24 hours"));
    assert!(
        !body.contains(&bob.username),
        "no target username in SMTP alert"
    );
    assert!(
        !body.contains(&alice.username),
        "no reporter username in SMTP alert"
    );
    assert!(!body.contains(secret_excerpt), "no excerpt in SMTP alert");
    assert!(
        !body.contains(&conv.to_string()),
        "no conversation id in SMTP alert"
    );

    // Rate limit: 20/hr per account (1 already filed above -> 19 more succeed, 21st gets 429).
    for _ in 0..19 {
        let (s, _) = alice
            .post(&h, "/api/v1/reports", json!({"reason": "spam"}))
            .await;
        assert_eq!(s, StatusCode::CREATED);
    }
    let (s, _) = alice
        .post(&h, "/api/v1/reports", json!({"reason": "spam"}))
        .await;
    assert_eq!(s, StatusCode::TOO_MANY_REQUESTS);
}

#[tokio::test]
async fn blocking_records_idempotent_moderation_event_and_ignores_former_group_members() {
    let Some(h) = harness().await else { return };
    let alice = h.user("alice").await;
    let bob = h.user("bob").await;
    let carol = h.user("carol").await;

    // Alice creates a group with Bob and Carol. Carol joins and then leaves.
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
    let (s, _) = carol
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/leave"),
            json!({}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);

    // Bob (still invited) blocks Carol (who already left the group):
    // 1) Records a single idempotent 'block' moderation_event.
    // 2) Does NOT decline Bob's group invite since Carol is no longer active in the group!
    let block_path = format!("/api/v1/blocks/{}", carol.username);
    assert_eq!(
        h.authed(Method::PUT, &block_path, &bob.token, None).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        h.authed(Method::PUT, &block_path, &bob.token, None).await.0,
        StatusCode::NO_CONTENT
    );

    let bob_id: Uuid = sqlx::query_scalar("SELECT id FROM accounts WHERE username = $1")
        .bind(&bob.username)
        .fetch_one(&h.db)
        .await
        .unwrap();
    let carol_id: Uuid = sqlx::query_scalar("SELECT id FROM accounts WHERE username = $1")
        .bind(&carol.username)
        .fetch_one(&h.db)
        .await
        .unwrap();
    let event_count: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM moderation_events
         WHERE kind = 'block' AND actor_account_id = $1 AND target_account_id = $2",
    )
    .bind(bob_id)
    .bind(carol_id)
    .fetch_one(&h.db)
    .await
    .unwrap();
    assert_eq!(
        event_count, 1,
        "block moderation event is atomic and idempotent"
    );

    let (_, list) = bob.get(&h, "/api/v1/conversations").await;
    assert_eq!(
        list["conversations"][0]["state"], "invited",
        "blocking a user who already left the group must not decline the group invite"
    );
}

#[tokio::test]
async fn suspended_accounts_are_blocked_from_sessions_login_and_ws() {
    let Some(h) = harness().await else { return };
    let alice = h.user("alice").await;
    let addr = h.serve().await;

    // Start a login BEFORE suspension to test `login_finish` suspension check too.
    let (req_bytes, client_state) = auth::login_start(PASSWORD).unwrap();
    let (s, start_v) = h
        .post(
            "/api/v1/login/start",
            json!({"username": alice.username, "request": B64.encode(&req_bytes)}),
        )
        .await;
    assert_eq!(s, StatusCode::OK);

    // Suspend Alice's account.
    sqlx::query("UPDATE accounts SET suspended_at = now() WHERE username = $1")
        .bind(&alice.username)
        .execute(&h.db)
        .await
        .unwrap();

    // Existing bearer session -> 403 "account suspended".
    let (s, v) = h.me(&alice.token).await;
    assert_eq!(s, StatusCode::FORBIDDEN, "{v}");
    assert_eq!(v["error"], "account suspended");

    // In-flight login_finish -> 403 "account suspended".
    let resp_bytes = B64.decode(start_v["response"].as_str().unwrap()).unwrap();
    let out = auth::login_finish(
        client_state,
        PASSWORD,
        alice.username.as_bytes(),
        SERVER_ID,
        &resp_bytes,
    )
    .unwrap();
    let (s, v) = h
        .post(
            "/api/v1/login/finish",
            json!({"login_id": start_v["login_id"], "finalization": B64.encode(&out.finalization)}),
        )
        .await;
    assert_eq!(s, StatusCode::FORBIDDEN, "{v}");
    assert_eq!(v["error"], "account suspended");

    // New login_start on a suspended account MUST return 200 (indistinguishable from an unknown
    // account or active account so unauthenticated callers cannot enumerate suspended accounts),
    // and only reject with 403 once the real password is verified in login_finish.
    let (req_bytes2, client_state2) = auth::login_start(PASSWORD).unwrap();
    let (s, start_v2) = h
        .post(
            "/api/v1/login/start",
            json!({"username": alice.username, "request": B64.encode(&req_bytes2)}),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{start_v2}");
    let resp_bytes2 = B64.decode(start_v2["response"].as_str().unwrap()).unwrap();
    let out2 = auth::login_finish(
        client_state2,
        PASSWORD,
        alice.username.as_bytes(),
        SERVER_ID,
        &resp_bytes2,
    )
    .unwrap();
    let (s, v) = h
        .post(
            "/api/v1/login/finish",
            json!({"login_id": start_v2["login_id"], "finalization": B64.encode(&out2.finalization)}),
        )
        .await;
    assert_eq!(s, StatusCode::FORBIDDEN, "{v}");
    assert_eq!(v["error"], "account suspended");

    // WebSocket auth refused.
    let mut ws = Ws::raw(addr).await;
    ws.send(json!({"t": "auth", "token": alice.token})).await;
    assert!(
        ws.next(1000).await.is_none(),
        "suspended account cannot connect WS"
    );
}

// ---------- logout, reset_finish, revoke_device WS close & purge_device push cleanup ----------

#[tokio::test]
async fn logout_reset_and_revoke_close_websockets_and_purge_push_subscriptions() {
    let Some(h) = harness().await else { return };
    let addr = h.serve().await;
    let email = format!("{}@example.test", unique("wsclose"));
    let username = unique("wsclose");
    h.signup(&email, &username, PASSWORD).await;
    let tok1 = h.login(&username, PASSWORD).await.unwrap();
    let (s, d1) = h
        .authed(
            Method::POST,
            "/api/v1/devices",
            &tok1,
            Some(json!({"name": "phone"})),
        )
        .await;
    assert_eq!(s, StatusCode::CREATED);
    let dev1: Uuid = d1["device_id"].as_str().unwrap().parse().unwrap();

    // 1. POST /api/v1/logout revokes session and closes WS.
    let mut ws1 = Ws::connect(addr, &tok1).await;
    let (s, _) = h.authed(Method::POST, "/api/v1/logout", &tok1, None).await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    assert_eq!(h.me(&tok1).await.0, StatusCode::UNAUTHORIZED);
    assert!(ws1.next(1500).await.is_none(), "logout closes WS");

    // Re-login on dev1 and add a second approved device dev2.
    let tok1b = h.login(&username, PASSWORD).await.unwrap();
    let (s, _) = h
        .authed(
            Method::POST,
            "/api/v1/devices/attach",
            &tok1b,
            Some(json!({"device_id": dev1})),
        )
        .await;
    assert_eq!(s, StatusCode::OK);

    let tok2 = h.login(&username, PASSWORD).await.unwrap();
    let (_, d2) = h
        .authed(
            Method::POST,
            "/api/v1/devices",
            &tok2,
            Some(json!({"name": "laptop"})),
        )
        .await;
    let dev2: Uuid = d2["device_id"].as_str().unwrap().parse().unwrap();
    let (_, pub_key) = yap_core::link::keypair();
    h.authed(
        Method::POST,
        "/api/v1/devices/me/link-request",
        &tok2,
        Some(json!({"link_pub": B64.encode(pub_key)})),
    )
    .await;
    h.authed(
        Method::POST,
        &format!("/api/v1/devices/{dev2}/approve"),
        &tok1b,
        Some(json!({"bundle": B64.encode(b"bundle")})),
    )
    .await;

    // Seed push_subscriptions and voip_subscriptions for dev2 directly so we verify purge_device cleans both.
    let account_id: Uuid = sqlx::query_scalar("SELECT id FROM accounts WHERE username = $1")
        .bind(&username)
        .fetch_one(&h.db)
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO push_subscriptions (device_id, account_id, kind, endpoint) VALUES ($1, $2, 'fcm', 'tok-fcm')",
    )
    .bind(dev2)
    .bind(account_id)
    .execute(&h.db)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO voip_subscriptions (device_id, account_id, token) VALUES ($1, $2, 'tok-voip')",
    )
    .bind(dev2)
    .bind(account_id)
    .execute(&h.db)
    .await
    .unwrap();

    // 2. revoke_device sends `revoked`, closes WS, and deletes push + voip subscriptions.
    let mut ws2 = Ws::connect(addr, &tok2).await;
    let (s, _) = h
        .authed(
            Method::POST,
            &format!("/api/v1/devices/{dev2}/revoke"),
            &tok1b,
            Some(json!({})),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    assert!(
        ws2.next_of("revoked", 2000).await.is_some(),
        "revoked frame delivered before close"
    );
    assert!(
        ws2.next(1500).await.is_none(),
        "WS closed after revoked frame"
    );

    let push_left: i64 =
        sqlx::query_scalar("SELECT count(*) FROM push_subscriptions WHERE device_id = $1")
            .bind(dev2)
            .fetch_one(&h.db)
            .await
            .unwrap();
    let voip_left: i64 =
        sqlx::query_scalar("SELECT count(*) FROM voip_subscriptions WHERE device_id = $1")
            .bind(dev2)
            .fetch_one(&h.db)
            .await
            .unwrap();
    assert_eq!(push_left, 0, "purge_device removed push_subscriptions");
    assert_eq!(voip_left, 0, "purge_device removed voip_subscriptions");

    // 3. reset_finish closes all live WS connections of the account.
    let mut ws1b = Ws::connect(addr, &tok1b).await;
    let ticket = h.ticket("reset", &email).await;
    h.register(
        "reset",
        &ticket,
        &username,
        b"new password after reset",
        StatusCode::NO_CONTENT,
    )
    .await;
    assert!(
        ws1b.next(1500).await.is_none(),
        "reset_finish closes live WS"
    );
}

// ---------- oversized login_start username, pre-accept commit cap, archive after leave, aborted blob ----------

#[tokio::test]
async fn oversized_login_start_username_is_never_stored_in_login_states() {
    let Some(h) = harness().await else { return };
    let huge = "x".repeat(50_000);
    let (req_bytes, _) = auth::login_start(PASSWORD).unwrap();
    let (s, v) = h
        .post(
            "/api/v1/login/start",
            json!({"username": huge, "request": B64.encode(&req_bytes)}),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let login_id: Uuid = v["login_id"].as_str().unwrap().parse().unwrap();
    let stored: String = sqlx::query_scalar("SELECT username FROM login_states WHERE id = $1")
        .bind(login_id)
        .fetch_one(&h.db)
        .await
        .unwrap();
    assert_eq!(
        stored, "_invalid_",
        "oversized username must be replaced with dummy identifier"
    );
}

#[tokio::test]
async fn pre_accept_cap_applies_to_commits_and_archive_is_readable_after_leave() {
    let Some(h) = harness().await else { return };
    let alice = h.user("alice").await;
    let bob = h.user("bob").await;
    let conv = alice.start_conversation(&h, &bob.username).await;

    // 5 kind=0 commits hit MAX_MESSAGES_BEFORE_ACCEPT; the 6th is rejected!
    for _ in 0..5 {
        let (s, v) = alice
            .post(
                &h,
                &format!("/api/v1/conversations/{conv}/messages"),
                json!({"kind": 0, "data": B64.encode(b"fake commit")}),
            )
            .await;
        assert_eq!(s, StatusCode::OK, "{v}");
    }
    let (s, _) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/messages"),
            json!({"kind": 0, "data": B64.encode(b"commit 6")}),
        )
        .await;
    assert_eq!(
        s,
        StatusCode::FORBIDDEN,
        "kind=0 commits cannot bypass MAX_MESSAGES_BEFORE_ACCEPT"
    );

    // Upload archive rows, then leave: Alice can still read her own archive and delete with `all: true`.
    let (s, v) = alice
        .authed_put(
            &h,
            &format!("/api/v1/archive/{conv}"),
            json!({"entries": [
                {"seq": 1, "data": B64.encode(b"a1")},
                {"seq": 2, "data": B64.encode(b"a2")},
            ]}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");
    let (s, _) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/leave"),
            json!({}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);

    let (s, arch) = alice
        .get(&h, &format!("/api/v1/archive/{conv}?after=0"))
        .await;
    assert_eq!(s, StatusCode::OK, "{arch}");
    assert_eq!(arch["entries"].as_array().unwrap().len(), 2);

    let (s, v) = h
        .authed(
            Method::DELETE,
            &format!("/api/v1/archive/{conv}"),
            &alice.token,
            Some(json!({"all": true})),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");
    let (_, arch) = alice
        .get(&h, &format!("/api/v1/archive/{conv}?after=0"))
        .await;
    assert!(arch["entries"].as_array().unwrap().is_empty());
}

#[tokio::test]
async fn aborted_blob_upload_cleans_up_tmp_file() {
    let Some((h, dir)) = blob_harness_dir(1 << 20, 1 << 30).await else {
        return;
    };
    let alice = h.user("alice").await;
    let bob = h.user("bob").await;
    let conv = alice.start_conversation(&h, &bob.username).await;
    bob.join_pending(&h).await;
    bob.post(
        &h,
        &format!("/api/v1/conversations/{conv}/accept"),
        json!({}),
    )
    .await;

    // Stream one chunk then stall forever; cancel the request future mid-upload!
    let (tx, rx) = tokio::sync::mpsc::channel::<Result<axum::body::Bytes, std::io::Error>>(2);
    tx.send(Ok(axum::body::Bytes::from(vec![5u8; 4096])))
        .await
        .unwrap();
    let stream = futures_util::stream::unfold(rx, |mut rx| async move {
        rx.recv().await.map(|item| (item, rx))
    });
    let req = Request::builder()
        .method(Method::PUT)
        .uri(format!("/api/v1/conversations/{conv}/blobs"))
        .header("authorization", format!("Bearer {}", alice.token))
        .header("x-forwarded-for", "203.0.113.7")
        .body(Body::from_stream(stream))
        .unwrap();

    let app = h.app.clone();
    let upload_task = tokio::spawn(async move { app.oneshot(req).await });
    // Wait until the temp file appears in tmp/ (proving the write started).
    let tmp_dir = dir.join("tmp");
    let mut saw_tmp = false;
    for _ in 0..100 {
        if let Ok(mut rd) = std::fs::read_dir(&tmp_dir)
            && rd.next().is_some()
        {
            saw_tmp = true;
            break;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    assert!(saw_tmp, "expected partial file in tmp/ during upload");

    // Abort the upload (simulates client disconnect mid-stream).
    upload_task.abort();
    let _ = upload_task.await;
    drop(tx);

    // TempFileGuard offloads unlink via spawn_blocking on cancellation; wait briefly for cleanup.
    let mut remaining = Vec::new();
    for _ in 0..100 {
        remaining = std::fs::read_dir(&tmp_dir)
            .unwrap()
            .filter_map(Result::ok)
            .collect();
        if remaining.is_empty() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    assert!(
        remaining.is_empty(),
        "aborted upload leaked files in tmp/: {remaining:?}"
    );
    let _ = std::fs::remove_dir_all(&dir);
}

#[tokio::test]
async fn pending_device_gets_no_ws_backlog_or_live_messages_and_cannot_ack() {
    let Some(h) = harness().await else { return };
    let addr = h.serve().await;
    let alice = h.user("alice").await;
    let bob = h.user("bob").await;
    let conv = alice.start_conversation(&h, &bob.username).await;
    bob.join_pending(&h).await;
    bob.post(
        &h,
        &format!("/api/v1/conversations/{conv}/accept"),
        json!({}),
    )
    .await;
    assert_eq!(alice.send(&h, conv, "hello before add").await.1, 1);

    let mut pending = h.add_pending_device(&alice, "pending-laptop").await;
    pending.request_link(&h).await;

    // Add the STILL-PENDING laptop to `conv` (inserts device_cursors + welcomes before approval!).
    let (s, v) = alice.add_to_conversation(&h, conv, &pending, 1).await;
    assert_eq!(s, StatusCode::OK, "{v}");

    // Connect WS as the pending device: must get NO welcome or msg backlog!
    let mut ws_pending = Ws::connect_keeping_replay(addr, &pending.token).await;
    let replay = ws_pending.drain(400).await;
    assert!(
        replay.iter().any(|f| f["t"] == "synced"),
        "pending device still gets synced"
    );
    assert!(
        replay
            .iter()
            .all(|f| f["t"] != "welcome" && f["t"] != "msg"),
        "pending device must not receive welcome or msg backlog: {replay:?}"
    );

    // Bob sends a live message while laptop is still pending: laptop must NOT receive it!
    assert_eq!(bob.sync(&h, conv, 1).await.0, 2);
    assert_eq!(bob.send(&h, conv, "secret while pending").await.1, 3);
    assert!(
        ws_pending.next_of("msg", 400).await.is_none(),
        "pending device must not receive live conversation messages"
    );

    // Pending device sending `ack` must not advance its device_cursor.
    ws_pending
        .send(json!({"t": "ack", "c": conv, "seq": 3}))
        .await;
    ws_pending.send(json!({"t": "ping"})).await;
    assert_eq!(ws_pending.next_of("pong", 2000).await.unwrap()["t"], "pong");
    let pending_uuid: Uuid = pending.device_id.parse().unwrap();
    let cursor: i64 = sqlx::query_scalar(
        "SELECT last_seq FROM device_cursors WHERE device_id = $1 AND conversation_id = $2",
    )
    .bind(pending_uuid)
    .bind(conv)
    .fetch_one(&h.db)
    .await
    .unwrap();
    assert_eq!(
        cursor, 2,
        "pending device cannot advance device_cursors via WS ack"
    );
}

#[tokio::test]
async fn recover_delivers_revoked_then_closes_old_device_ws() {
    let Some(h) = harness().await else { return };
    let addr = h.serve().await;
    let phone = h.user("recover").await;
    let recovery_auth = [11u8; 32];
    let (s, _) = phone
        .authed_put(
            &h,
            "/api/v1/account/keys",
            json!({
                "wrapped_hist_key": B64.encode(b"wrapped"),
                "recovery_auth": B64.encode(recovery_auth),
            }),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);

    let mut ws_phone = Ws::connect(addr, &phone.token).await;
    let replacement = h.add_pending_device(&phone, "replacement").await;
    let (s, v) = replacement
        .post(
            &h,
            "/api/v1/devices/me/recover",
            json!({"recovery_auth": B64.encode(recovery_auth)}),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert!(
        ws_phone.next_of("revoked", 2000).await.is_some(),
        "old device gets revoked frame before disconnect"
    );
    assert!(
        ws_phone.next(1500).await.is_none(),
        "recover closes old device's live WS"
    );
}

#[tokio::test]
async fn ws_idle_timeout_drops_silent_sockets_and_keeps_pinging_ones_alive() {
    let Ok(url) = std::env::var("TEST_DATABASE_URL") else {
        eprintln!("SKIPPED: set TEST_DATABASE_URL to run server integration tests");
        return;
    };
    let db = sqlx::postgres::PgPoolOptions::new()
        .max_connections(5)
        .connect(&url)
        .await
        .unwrap();
    migrate(&db).await.unwrap();
    let mailer = Arc::new(MemoryMailer::default());
    let state = AppState::new(db.clone(), &[9u8; 32], "yap.test", mailer.clone())
        .await
        .unwrap();

    // Serve a fast-idle /ws route (200ms idle timeout).
    let ws_app = axum::Router::new()
        .route(
            "/ws",
            axum::routing::get(
                |axum::extract::State(st): axum::extract::State<AppState>,
                 ws: axum::extract::ws::WebSocketUpgrade| async move {
                    ws.on_upgrade(move |socket| {
                        yap_server::ws::serve_with_idle_timeout(
                            st,
                            socket,
                            Duration::from_millis(200),
                        )
                    })
                },
            ),
        )
        .with_state(state.clone());
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let ws_addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, ws_app).await.unwrap() });

    let h = Harness {
        app: router(state),
        mailer,
        db,
    };
    let alice = h.user("idle").await;

    // 1. Pinging before 200ms keeps the socket alive.
    let mut alive = Ws::connect(ws_addr, &alice.token).await;
    for _ in 0..3 {
        tokio::time::sleep(Duration::from_millis(100)).await;
        alive.send(json!({"t": "ping"})).await;
        assert_eq!(alive.next_of("pong", 1000).await.unwrap()["t"], "pong");
    }
    drop(alive);

    // 2. Going completely silent drops the zombie socket shortly after 200ms.
    let mut zombie = Ws::connect(ws_addr, &alice.token).await;
    assert!(
        zombie.next(1000).await.is_none(),
        "silent socket must be closed by server idle liveness timeout"
    );
}

// ---------- security & reliability audit regressions ----------

#[tokio::test]
async fn single_ip_spray_cannot_evict_ip_or_victim_buckets_or_authenticated_limiter() {
    let Ok(url) = std::env::var("TEST_DATABASE_URL") else {
        eprintln!("SKIPPED: set TEST_DATABASE_URL to run server integration tests");
        return;
    };
    let db = sqlx::postgres::PgPoolOptions::new()
        .max_connections(5)
        .connect(&url)
        .await
        .unwrap();
    migrate(&db).await.unwrap();
    let mailer = Arc::new(MemoryMailer::default());
    let mut state = AppState::new(db.clone(), &[9u8; 32], "yap.test", mailer.clone())
        .await
        .unwrap();
    // Use a tight auth_limiter capacity (80) to prove single-IP spray cannot force eviction of
    // itself or another victim's bucket, nor touch the authenticated `limiter`.
    state.auth_limiter = Arc::new(yap_server::limiter::RateLimiter::with_capacity(80));
    let auth_limiter = state.auth_limiter.clone();
    let authed_limiter = state.limiter.clone();
    let app = router(state);

    // Seed an authenticated limiter bucket and a victim IP bucket in auth_limiter.
    assert!(authed_limiter.allow("recover:victim-acct", 1, Duration::from_secs(3600)));
    assert!(auth_limiter.allow("login-ip:198.51.100.99", 1, Duration::from_secs(600)));

    let (req_bytes, _) = auth::login_start(PASSWORD).unwrap();
    let req_b64 = B64.encode(&req_bytes);

    // Spray 200 login_start attempts with distinct usernames from one attacker IP.
    // The first 60 succeed (200); the remaining 140 MUST short-circuit on login-ip and return 429
    // WITHOUT inserting any further login-user:* buckets into auth_limiter!
    let mut ok_count = 0usize;
    let mut limited_count = 0usize;
    for i in 0..200 {
        let req = Request::builder()
            .method(Method::POST)
            .uri("/api/v1/login/start")
            .header("content-type", "application/json")
            .header("x-forwarded-for", "203.0.113.200")
            .body(Body::from(
                json!({"username": format!("spray{i:04}"), "request": &req_b64}).to_string(),
            ))
            .unwrap();
        let resp = app.clone().oneshot(req).await.unwrap();
        match resp.status() {
            StatusCode::OK => ok_count += 1,
            StatusCode::TOO_MANY_REQUESTS => limited_count += 1,
            other => panic!("unexpected login_start status {other} at i={i}"),
        }
    }
    assert_eq!(ok_count, 60);
    assert_eq!(limited_count, 140);
    // 1 victim IP + 1 attacker IP + 60 allowed usernames = 62 (never triggered eviction!).
    assert_eq!(auth_limiter.len(), 62);
    // Both the saturated victim IP and the authenticated bucket are still intact and blocked.
    assert!(!auth_limiter.allow("login-ip:198.51.100.99", 1, Duration::from_secs(600)));
    assert!(!authed_limiter.allow("recover:victim-acct", 1, Duration::from_secs(3600)));

    // Same short-circuit check on request-code: after code_limit_per_ip (10), spraying distinct
    // emails from the same IP returns 429 and never inserts additional code-email:* buckets.
    let len_before = auth_limiter.len();
    for i in 0..30 {
        let req = Request::builder()
            .method(Method::POST)
            .uri("/api/v1/signup/request-code")
            .header("content-type", "application/json")
            .header("x-forwarded-for", "203.0.113.201")
            .body(Body::from(
                json!({"email": format!("spray-{i}@example.test")}).to_string(),
            ))
            .unwrap();
        let resp = app.clone().oneshot(req).await.unwrap();
        if i < 10 {
            assert_eq!(resp.status(), StatusCode::ACCEPTED);
        } else {
            assert_eq!(resp.status(), StatusCode::TOO_MANY_REQUESTS);
        }
    }
    // Only 1 code-ip bucket + 10 code-email buckets were inserted (11 total).
    assert_eq!(auth_limiter.len(), len_before + 11);
}

#[tokio::test]
async fn signup_start_rate_limits_username_enumeration() {
    let Some(h) = harness().await else { return };
    let email = format!("{}@example.test", unique("enum"));
    let ticket = h.ticket("signup", &email).await;
    let (req_bytes, _) = auth::register_start(PASSWORD).unwrap();
    let req_b64 = B64.encode(&req_bytes);

    for i in 0..20 {
        let (s, v) = h
            .post(
                "/api/v1/signup/start",
                json!({"ticket": &ticket, "username": format!("probe{i:04}"), "request": &req_b64}),
            )
            .await;
        assert_eq!(s, StatusCode::OK, "attempt {i}: {v}");
    }
    let (s, _) = h
        .post(
            "/api/v1/signup/start",
            json!({"ticket": &ticket, "username": "probe9999", "request": &req_b64}),
        )
        .await;
    assert_eq!(s, StatusCode::TOO_MANY_REQUESTS);
}

#[tokio::test]
async fn suspended_account_is_disconnected_from_live_ws_on_revalidation_tick() {
    let Ok(url) = std::env::var("TEST_DATABASE_URL") else {
        eprintln!("SKIPPED: set TEST_DATABASE_URL to run server integration tests");
        return;
    };
    let db = sqlx::postgres::PgPoolOptions::new()
        .max_connections(5)
        .connect(&url)
        .await
        .unwrap();
    migrate(&db).await.unwrap();
    let mailer = Arc::new(MemoryMailer::default());
    let state = AppState::new(db.clone(), &[9u8; 32], "yap.test", mailer.clone())
        .await
        .unwrap();

    // Serve /ws with a 150ms revalidation interval and long idle timeout.
    let ws_app = axum::Router::new()
        .route(
            "/ws",
            axum::routing::get(
                |axum::extract::State(st): axum::extract::State<AppState>,
                 ws: axum::extract::ws::WebSocketUpgrade| async move {
                    ws.on_upgrade(move |socket| {
                        yap_server::ws::serve_with_timeouts(
                            st,
                            socket,
                            Duration::from_secs(30),
                            Duration::from_millis(150),
                        )
                    })
                },
            ),
        )
        .with_state(state.clone());
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let ws_addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, ws_app).await.unwrap() });

    let h = Harness {
        app: router(state),
        mailer,
        db,
    };
    let alice = h.user("suspws").await;

    let mut ws = Ws::connect(ws_addr, &alice.token).await;
    ws.send(json!({"t": "ping"})).await;
    assert_eq!(ws.next_of("pong", 1000).await.unwrap()["t"], "pong");

    // Out-of-band DB suspension (does not call hub.close_devices).
    sqlx::query("UPDATE accounts SET suspended_at = now() WHERE username = $1")
        .bind(&alice.username)
        .execute(&h.db)
        .await
        .unwrap();

    // Next revalidation tick (<= 150ms) must send Close and terminate the WebSocket.
    assert!(
        ws.next(1500).await.is_none(),
        "live WS of suspended account must close on periodic revalidation tick"
    );
}

#[tokio::test]
async fn reporter_account_deletion_preserves_open_moderation_report() {
    let Some(h) = harness().await else { return };
    let reporter = h.user("reporter").await;
    let target = h.user("target").await;

    let (s, v) = reporter
        .post(
            &h,
            "/api/v1/reports",
            json!({
                "reason": "harassment",
                "target_username": target.username,
                "details": "abusive content",
            }),
        )
        .await;
    assert_eq!(s, StatusCode::CREATED, "{v}");
    let report_id: Uuid = v["id"].as_str().unwrap().parse().unwrap();

    // Reporter deletes their account.
    let (s, v) = h
        .authed(
            Method::DELETE,
            "/api/v1/account",
            &reporter.token,
            Some(json!({"username": reporter.username})),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");

    // The open moderation_reports row and its moderation_events row MUST survive with NULL
    // reporter/actor account id.
    let (reporter_id, status, details): (Option<Uuid>, String, String) = sqlx::query_as(
        "SELECT reporter_account_id, status, details FROM moderation_reports WHERE id = $1",
    )
    .bind(report_id)
    .fetch_one(&h.db)
    .await
    .expect("moderation report must survive reporter account deletion");
    assert!(reporter_id.is_none());
    assert_eq!(status, "open");
    assert_eq!(details, "abusive content");

    let actor_id: Option<Uuid> =
        sqlx::query_scalar("SELECT actor_account_id FROM moderation_events WHERE report_id = $1")
            .bind(report_id)
            .fetch_one(&h.db)
            .await
            .expect("moderation event must survive reporter account deletion");
    assert!(actor_id.is_none());
}

#[tokio::test]
async fn api_responses_carry_no_store_security_headers_and_are_never_compressed() {
    let Ok(url) = std::env::var("TEST_DATABASE_URL") else {
        eprintln!("SKIPPED: set TEST_DATABASE_URL to run server integration tests");
        return;
    };
    let db = sqlx::postgres::PgPoolOptions::new()
        .max_connections(5)
        .connect(&url)
        .await
        .unwrap();
    migrate(&db).await.unwrap();
    let mailer = Arc::new(MemoryMailer::default());
    let state = AppState::new(db.clone(), &[9u8; 32], "yap.test", mailer.clone())
        .await
        .unwrap();

    let dir = std::env::temp_dir().join(unique("yap-api-sec-"));
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(
        dir.join("index.html"),
        format!("<!doctype html><title>SPA</title>{}", " ".repeat(200)),
    )
    .unwrap();

    let bare_app = router(state.clone());
    let web_app = yap_server::serve_web_for_domain(router(state), &dir, "yap.test");

    // Sign up a user via the bare router (no serve_web).
    let h = Harness {
        app: bare_app.clone(),
        mailer,
        db,
    };
    let alice = h.user("secapi").await;

    for (label, app) in [("bare router", &bare_app), ("serve_web", &web_app)] {
        let req = Request::builder()
            .method(Method::GET)
            .uri("/api/v1/me")
            .header("authorization", format!("Bearer {}", alice.token))
            .header("accept-encoding", "br, gzip, zstd")
            .body(Body::empty())
            .unwrap();
        let resp = app.clone().oneshot(req).await.unwrap();
        assert_eq!(resp.status(), StatusCode::OK, "{label}");
        assert_eq!(
            resp.headers()
                .get(header::CACHE_CONTROL)
                .and_then(|v| v.to_str().ok()),
            Some("no-store"),
            "{label}: /api/v1/me must have Cache-Control: no-store"
        );
        assert!(
            resp.headers().get(header::CONTENT_ENCODING).is_none(),
            "{label}: /api/v1/me must NOT be compressed (BREACH protection)"
        );
        assert_eq!(
            resp.headers()
                .get("x-content-type-options")
                .and_then(|v| v.to_str().ok()),
            Some("nosniff"),
            "{label}"
        );
        assert_eq!(
            resp.headers()
                .get("referrer-policy")
                .and_then(|v| v.to_str().ok()),
            Some("no-referrer"),
            "{label}"
        );
        assert_eq!(
            resp.headers()
                .get("x-frame-options")
                .and_then(|v| v.to_str().ok()),
            Some("DENY"),
            "{label}"
        );
        assert!(resp.headers().contains_key("permissions-policy"), "{label}");
        let csp = resp
            .headers()
            .get(header::CONTENT_SECURITY_POLICY)
            .and_then(|v| v.to_str().ok())
            .expect("CSP header");
        assert!(
            csp.contains("connect-src 'self' blob: wss://yap.test"),
            "{label}: unexpected CSP {csp:?}"
        );
    }

    // Static web fallback served via serve_web_for_domain still compresses and pins wss://domain.
    let index_resp = raw_get(&web_app, "/", Some(("accept-encoding", "gzip"))).await;
    assert_eq!(index_resp.status(), StatusCode::OK);
    assert_eq!(
        index_resp
            .headers()
            .get(header::CONTENT_ENCODING)
            .and_then(|v| v.to_str().ok()),
        Some("gzip")
    );
    let index_csp = index_resp
        .headers()
        .get(header::CONTENT_SECURITY_POLICY)
        .and_then(|v| v.to_str().ok())
        .unwrap();
    assert!(index_csp.contains("connect-src 'self' blob: wss://yap.test"));
    assert!(
        yap_server::web_csp_for_domain("127.0.0.1")
            .to_str()
            .unwrap()
            .contains("connect-src 'self' blob: wss://127.0.0.1:* ws://127.0.0.1:*")
    );

    std::fs::remove_dir_all(&dir).unwrap();
}

#[tokio::test]
async fn remove_member_does_not_leak_conversation_id_to_pending_devices() {
    let Some(h) = harness().await else { return };
    let addr = h.serve().await;
    let alice = h.user("rmal").await;
    let bob = h.user("rmbo").await;
    let carol = h.user("rmca").await;

    // Alice creates a group with Bob and Carol.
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
    bob.join_pending(&h).await;
    let (s, _) = bob
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/accept"),
            json!({}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);

    // Bob adds a second, UNAPPROVED (pending) device and connects both WS clients.
    let bob_pending = h.add_pending_device(&bob, "pending-tablet").await;
    let mut ws_approved = Ws::connect(addr, &bob.token).await;
    let mut ws_pending = Ws::connect(addr, &bob_pending.token).await;

    // Alice removes Bob from the group.
    let (s, v) = alice
        .post(
            &h,
            &format!(
                "/api/v1/conversations/{conv}/members/{}/remove",
                bob.username
            ),
            json!({"commit": B64.encode(b"fake-remove-commit"), "base_seq": 0}),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");

    // Bob's approved device receives the removal event; Bob's pending device MUST NOT.
    let ev = ws_approved
        .next_of("member", 2000)
        .await
        .expect("approved device receives removal event");
    assert_eq!(ev["c"], conv.to_string());
    assert_eq!(ev["s"], "removed");

    let leaked = ws_pending.drain(400).await;
    assert!(
        leaked.is_empty(),
        "pending device must not receive conversation UUID on remove_member: {leaked:?}"
    );
}

#[tokio::test]
async fn voip_only_device_honors_put_muted_and_suspended_account_gets_no_voip_push() {
    use base64::engine::general_purpose::STANDARD as B64_STD;
    use ring::rand::SystemRandom;
    use ring::signature::{ECDSA_P256_SHA256_FIXED_SIGNING, EcdsaKeyPair};

    let received: Arc<std::sync::Mutex<Vec<String>>> = Arc::default();
    let rec_clone = received.clone();
    let mock_apns = axum::Router::new().fallback(move |uri: axum::http::Uri| {
        let rec = rec_clone.clone();
        async move {
            rec.lock().unwrap().push(uri.path().to_string());
            StatusCode::OK
        }
    });
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let apns_base = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, mock_apns).await.unwrap() });

    let rng = SystemRandom::new();
    let doc = EcdsaKeyPair::generate_pkcs8(&ECDSA_P256_SHA256_FIXED_SIGNING, &rng).unwrap();
    let b64 = B64_STD.encode(doc.as_ref());
    let pem = format!("-----BEGIN PRIVATE KEY-----\n{b64}\n-----END PRIVATE KEY-----\n");
    let apns = yap_server::push::apns::Apns::from_pkcs8_pem(
        &pem,
        "KEY1234567",
        "TEAM123456",
        "tech.leafyserver.yappitron",
        Some(apns_base),
    )
    .unwrap();
    let calls = yap_server::calls::Calls::new(&yap_server::config::CallsConfig {
        key: "APItest".into(),
        secret: "test-livekit-secret-0123456789abcdef".into(),
        internal: url::Url::parse("http://127.0.0.1:7880").unwrap(),
    });
    let Some(h) = push_harness(
        yap_server::push::PushOptions {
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

    let alice = h.user("voipm1").await;
    let bob = h.user("voipm2").await;
    let conv = alice.start_conversation(&h, &bob.username).await;
    let conv2 = alice.start_conversation(&h, &bob.username).await;
    bob.join_pending(&h).await;
    bob.post(
        &h,
        &format!("/api/v1/conversations/{conv}/accept"),
        json!({}),
    )
    .await;
    bob.post(
        &h,
        &format!("/api/v1/conversations/{conv2}/accept"),
        json!({}),
    )
    .await;

    // Bob registers ONLY a VoIP subscription (NO push_subscriptions row!).
    let (s, v) = bob
        .authed_put(
            &h,
            "/api/v1/push/voip",
            json!({"token": "bob-voip-only-token", "sandbox": false, "show_sender": false}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");

    // Bob mutes `conv` via PUT /api/v1/push/muted.
    let (s, v) = bob
        .authed_put(
            &h,
            "/api/v1/push/muted",
            json!({"muted": { conv.to_string(): -1 }}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");

    // Alice starts a call on `conv` -> Bob's VoIP-only device MUST NOT be rung while muted.
    let call_id_1 = B64.encode([1u8; 16]);
    let (s, v) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/call"),
            json!({"call_id": call_id_1, "video": false}),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(
        received.lock().unwrap().is_empty(),
        "muted VoIP-only device must not receive call push: {:?}",
        received.lock().unwrap()
    );

    // Bob unmutes -> Alice starts a new call on `conv` -> Bob's VoIP-only device IS rung.
    let (s, v) = bob
        .authed_put(&h, "/api/v1/push/muted", json!({"muted": {}}))
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");
    let call_id_2 = B64.encode([2u8; 16]);
    let (s, v) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/call"),
            json!({"call_id": call_id_2, "video": false}),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let mut got = 0;
    for _ in 0..40 {
        got = received.lock().unwrap().len();
        if got == 1 {
            break;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    assert_eq!(got, 1, "unmuted VoIP-only device must receive call push");

    // Suspend Bob's account -> starting a call on `conv2` MUST NOT send a VoIP push to Bob.
    sqlx::query("UPDATE accounts SET suspended_at = now() WHERE username = $1")
        .bind(&bob.username)
        .execute(&h.db)
        .await
        .unwrap();
    let call_id_3 = B64.encode([3u8; 16]);
    let (s, v) = alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv2}/call"),
            json!({"call_id": call_id_3, "video": false}),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(
        received.lock().unwrap().len(),
        1,
        "suspended account must not receive VoIP call push"
    );
}
