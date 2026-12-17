//! Privacy policy, blocks, synced settings, account deletion, disappearing-message pruning and
//! the archive cleanup. Real Postgres, the router in-process, real socket for the live events.
//!
//! Needs `TEST_DATABASE_URL` (see `scripts/check.sh server`); tests skip with a notice otherwise.

mod common;

use axum::http::{Method, StatusCode};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use common::*;
use serde_json::{Value, json};
use uuid::Uuid;

/// Alice and Bob with a request from Alice that Bob has not answered yet.
async fn request_from_alice(h: &Harness) -> (Client, Client, Uuid) {
    let (alice, bob) = (h.user("alice").await, h.user("bob").await);
    let conv = alice.start_conversation(h, &bob.username).await;
    bob.join_pending(h).await;
    (alice, bob, conv)
}

/// Alice and Bob in an accepted conversation.
async fn chatting(h: &Harness) -> (Client, Client, Uuid) {
    let (alice, bob, conv) = request_from_alice(h).await;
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

fn state_of(list: &Value, conv: Uuid, who: &str) -> Option<String> {
    let c = list["conversations"]
        .as_array()?
        .iter()
        .find(|c| c["id"] == json!(conv))?;
    c["members"]
        .as_array()?
        .iter()
        .find(|m| m["username"] == who)
        .map(|m| m["state"].as_str().unwrap().to_string())
}

// ---------- privacy policy ----------

#[tokio::test]
async fn privacy_policy_get_put_and_validation() {
    let Some(h) = harness().await else { return };
    let alice = h.user("alice").await;

    let (s, v) = alice.get(&h, "/api/v1/account/privacy").await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(
        v,
        json!({"allow_requests": "everyone", "allow_groups": "everyone"})
    );

    let (s, _) = alice
        .authed_put(
            &h,
            "/api/v1/account/privacy",
            json!({"allow_requests": "nobody", "allow_groups": "everyone"}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    let (_, v) = alice.get(&h, "/api/v1/account/privacy").await;
    assert_eq!(
        v,
        json!({"allow_requests": "nobody", "allow_groups": "everyone"})
    );

    for bad in [
        json!({"allow_requests": "friends", "allow_groups": "everyone"}),
        json!({"allow_requests": "everyone", "allow_groups": "NOBODY"}),
        json!({"allow_requests": "", "allow_groups": ""}),
    ] {
        let (s, _) = alice.authed_put(&h, "/api/v1/account/privacy", bad).await;
        assert_eq!(s, StatusCode::BAD_REQUEST);
    }
    let (_, v) = alice.get(&h, "/api/v1/account/privacy").await;
    assert_eq!(v["allow_requests"], "nobody", "bad values change nothing");

    let (s, _) = h
        .call(Method::GET, "/api/v1/account/privacy", None, None)
        .await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
}

// ---------- blocks ----------

#[tokio::test]
async fn blocks_crud_and_blocking_declines_a_waiting_request() {
    let Some(h) = harness().await else { return };
    let (alice, bob, conv) = request_from_alice(&h).await;
    let mut alice_ws = Ws::connect(h.serve().await, &alice.token).await;

    let path = format!("/api/v1/blocks/{}", alice.username);
    assert_eq!(
        h.authed(Method::GET, "/api/v1/blocks", &bob.token, None)
            .await
            .1,
        json!({"blocked": []})
    );

    // Bob blocks Alice: the request she sent is declined on the spot.
    let (s, v) = h.authed(Method::PUT, &path, &bob.token, None).await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");
    // Idempotent.
    let (s, _) = h.authed(Method::PUT, &path, &bob.token, None).await;
    assert_eq!(s, StatusCode::NO_CONTENT);

    let (_, blocked) = h
        .authed(Method::GET, "/api/v1/blocks", &bob.token, None)
        .await;
    assert_eq!(blocked, json!({"blocked": [alice.username]}));
    let (_, bob_list) = bob.get(&h, "/api/v1/conversations").await;
    assert_eq!(
        state_of(&bob_list, conv, &alice.username),
        None,
        "gone from Bob's requests"
    );
    let (_, alice_list) = alice.get(&h, "/api/v1/conversations").await;
    assert_eq!(
        state_of(&alice_list, conv, &bob.username).as_deref(),
        Some("declined")
    );
    let declined = alice_ws
        .next_of("member", 3000)
        .await
        .expect("member event");
    assert_eq!(declined["c"], json!(conv));
    assert_eq!(declined["u"], json!(bob.username));
    assert_eq!(declined["s"], "declined");

    // Declined means no more messages for Bob's devices.
    let (s, _) = alice.send(&h, conv, "still there?").await;
    assert_eq!(s, StatusCode::FORBIDDEN);

    // Blocking yourself, or someone who does not exist.
    let (s, _) = h
        .authed(
            Method::PUT,
            &format!("/api/v1/blocks/{}", bob.username),
            &bob.token,
            None,
        )
        .await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    let (s, _) = h
        .authed(
            Method::PUT,
            "/api/v1/blocks/nobody-by-this-name",
            &bob.token,
            None,
        )
        .await;
    assert_eq!(s, StatusCode::NOT_FOUND);

    // Unblock.
    let (s, _) = h.authed(Method::DELETE, &path, &bob.token, None).await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    let (_, blocked) = h
        .authed(Method::GET, "/api/v1/blocks", &bob.token, None)
        .await;
    assert_eq!(blocked, json!({"blocked": []}));
}

// ---------- synced settings ----------

#[tokio::test]
async fn settings_version_conflicts_between_two_devices() {
    let Some(h) = harness().await else { return };
    let phone = h.user("alice").await;
    let laptop = h.add_device(&phone, "laptop").await;

    let (s, v) = phone.get(&h, "/api/v1/account/settings").await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v, json!({"version": 0, "data": null}));

    let first = B64.encode(b"sealed settings, v1");
    let (s, v) = phone
        .authed_put(
            &h,
            "/api/v1/account/settings",
            json!({"version": 0, "data": first}),
        )
        .await;
    assert_eq!((s, &v), (StatusCode::OK, &json!({"version": 1})));

    // The laptop still believes version 0: its write is refused and it gets the current copy.
    let second = B64.encode(b"laptop edit");
    let (s, v) = laptop
        .authed_put(
            &h,
            "/api/v1/account/settings",
            json!({"version": 0, "data": second}),
        )
        .await;
    assert_eq!(s, StatusCode::CONFLICT);
    assert_eq!(
        v,
        json!({"error": "settings changed", "version": 1, "data": first})
    );

    // After reading, the laptop writes on top of version 1.
    let (_, v) = laptop.get(&h, "/api/v1/account/settings").await;
    assert_eq!(v, json!({"version": 1, "data": first}));
    let (s, v) = laptop
        .authed_put(
            &h,
            "/api/v1/account/settings",
            json!({"version": 1, "data": second}),
        )
        .await;
    assert_eq!((s, &v), (StatusCode::OK, &json!({"version": 2})));
}

#[tokio::test]
async fn settings_racing_first_writes_exactly_one_wins() {
    let Some(h) = harness().await else { return };
    let phone = h.user("alice").await;
    let laptop = h.add_device(&phone, "laptop").await;
    let a = json!({"version": 0, "data": B64.encode(b"from the phone")});
    let b = json!({"version": 0, "data": B64.encode(b"from the laptop")});
    let (ra, rb) = tokio::join!(
        h.authed(
            Method::PUT,
            "/api/v1/account/settings",
            &phone.token,
            Some(a)
        ),
        h.authed(
            Method::PUT,
            "/api/v1/account/settings",
            &laptop.token,
            Some(b)
        ),
    );
    let mut codes = vec![ra.0, rb.0];
    codes.sort_by_key(|c| c.as_u16());
    assert_eq!(codes, vec![StatusCode::OK, StatusCode::CONFLICT]);
    let (_, v) = phone.get(&h, "/api/v1/account/settings").await;
    assert_eq!(v["version"], 1);
}

#[tokio::test]
async fn settings_size_and_encoding_limits() {
    let Some(h) = harness().await else { return };
    let alice = h.user("alice").await;
    let too_big = vec![7u8; 64 * 1024 + 1];
    let (s, _) = alice
        .authed_put(
            &h,
            "/api/v1/account/settings",
            json!({"version": 0, "data": B64.encode(&too_big)}),
        )
        .await;
    assert_eq!(s, StatusCode::PAYLOAD_TOO_LARGE);
    let (s, _) = alice
        .authed_put(
            &h,
            "/api/v1/account/settings",
            json!({"version": 0, "data": "not base64!"}),
        )
        .await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    let just_fits = vec![7u8; 64 * 1024];
    let (s, _) = alice
        .authed_put(
            &h,
            "/api/v1/account/settings",
            json!({"version": 0, "data": B64.encode(&just_fits)}),
        )
        .await;
    assert_eq!(s, StatusCode::OK);
}

// ---------- account deletion ----------

#[tokio::test]
async fn deleting_an_account_removes_its_files_rows_and_sessions() {
    let Some((h, dir)) = blob_harness_dir(1 << 20, 1 << 30).await else {
        return;
    };
    let (alice, bob, conv) = chatting(&h).await;
    let mut bob_ws = Ws::connect(h.serve().await, &bob.token).await;

    // Alice uploads an attachment; the file is on disk under its id.
    let sealed = yap_core::blob::seal(&rand::random::<[u8; 32]>(), b"a photo of a cat");
    let (s, v) = h
        .call_raw(
            Method::PUT,
            &format!("/api/v1/conversations/{conv}/blobs"),
            sealed,
            Some(&alice.token),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{}", String::from_utf8_lossy(&v));
    let id: Uuid = serde_json::from_slice::<Value>(&v).unwrap()["id"]
        .as_str()
        .unwrap()
        .parse()
        .unwrap();
    let simple = id.simple().to_string();
    let file = dir.join(&simple[..2]).join(&simple);
    assert!(file.exists(), "the upload is on disk");

    // Someone else's confirmation: nothing happens.
    let (s, v) = h
        .authed(
            Method::DELETE,
            "/api/v1/account",
            &alice.token,
            Some(json!({"username": bob.username})),
        )
        .await;
    assert_eq!(s, StatusCode::BAD_REQUEST, "{v}");
    assert!(file.exists());

    // The real confirmation, typed in capitals: canonicalised, so it still matches.
    let (s, v) = h
        .authed(
            Method::DELETE,
            "/api/v1/account",
            &alice.token,
            Some(json!({"username": alice.username.to_uppercase()})),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");

    assert!(!file.exists(), "the attachment file is gone");
    let accounts: i64 = sqlx::query_scalar("SELECT count(*) FROM accounts WHERE username = $1")
        .bind(&alice.username)
        .fetch_one(&h.db)
        .await
        .unwrap();
    assert_eq!(accounts, 0);
    let blobs: i64 = sqlx::query_scalar("SELECT count(*) FROM blobs WHERE id = $1")
        .bind(id)
        .fetch_one(&h.db)
        .await
        .unwrap();
    assert_eq!(blobs, 0);

    // The other member is told, live.
    let left = bob_ws.next_of("member", 3000).await.expect("member event");
    assert_eq!(
        left,
        json!({"t": "member", "c": conv, "u": alice.username, "s": "left"})
    );

    // The old token no longer works anywhere.
    let (s, _) = h.me(&alice.token).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    let (s, _) = h
        .authed(Method::GET, "/api/v1/blocks", &alice.token, None)
        .await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
}

async fn prune_as(h: &Harness, conv: Uuid, who: &Client, upto: i64) -> (StatusCode, Value) {
    let path = format!("/api/v1/conversations/{conv}/prune");
    h.authed(
        Method::POST,
        &path,
        &who.token,
        Some(json!({"upto_seq": upto})),
    )
    .await
}

// ---------- disappearing messages ----------

#[tokio::test]
async fn prune_never_deletes_unacknowledged_entries_or_commits() {
    let Some(h) = harness().await else { return };
    let (alice, bob, conv) = chatting(&h).await;
    let laptop = h.add_device(&alice, "laptop").await;
    let laptop_uuid: Uuid = laptop.device_id.parse().unwrap();
    // The laptop is an MLS member of the conversation but has not processed anything yet.
    sqlx::query(
        "INSERT INTO device_cursors (device_id, conversation_id, last_seq) VALUES ($1, $2, 0)",
    )
    .bind(laptop_uuid)
    .bind(conv)
    .execute(&h.db)
    .await
    .unwrap();

    // seq 1 becomes a commit (kind 0), seq 2 and 3 are application messages.
    assert_eq!(alice.send(&h, conv, "one").await.1, 1);
    assert_eq!(bob.send(&h, conv, "two").await.1, 2);
    assert_eq!(alice.send(&h, conv, "three").await.1, 3);
    sqlx::query("UPDATE messages SET kind = 0 WHERE conversation_id = $1 AND seq = 1")
        .bind(conv)
        .execute(&h.db)
        .await
        .unwrap();

    let remaining = || async {
        sqlx::query_scalar::<_, i64>("SELECT count(*) FROM messages WHERE conversation_id = $1")
            .bind(conv)
            .fetch_one(&h.db)
            .await
            .unwrap()
    };

    // Bob and Alice's first device have seen everything; the laptop has seen nothing.
    bob.post(
        &h,
        &format!("/api/v1/conversations/{conv}/ack"),
        json!({"seq": 3}),
    )
    .await;
    alice
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/ack"),
            json!({"seq": 3}),
        )
        .await;
    assert_eq!(
        prune_as(&h, conv, &alice, 3).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(remaining().await, 3, "the laptop is behind: nothing goes");

    // The laptop catches up to seq 2: only what everyone has seen may go.
    laptop
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/ack"),
            json!({"seq": 2}),
        )
        .await;
    assert_eq!(
        prune_as(&h, conv, &alice, 3).await.0,
        StatusCode::NO_CONTENT
    );
    let kept: Vec<(i64, i16)> =
        sqlx::query_as("SELECT seq, kind FROM messages WHERE conversation_id = $1 ORDER BY seq")
            .bind(conv)
            .fetch_all(&h.db)
            .await
            .unwrap();
    // seq 2 is acknowledged by all and goes; seq 3 is not acknowledged by the laptop; seq 1 is a
    // commit and always stays.
    assert_eq!(kept, vec![(1, 0), (3, 1)]);

    // A non-member cannot prune.
    let stranger = h.user("mallory").await;
    assert_eq!(
        prune_as(&h, conv, &stranger, 3).await.0,
        StatusCode::FORBIDDEN
    );
}

#[tokio::test]
async fn archive_delete_touches_only_the_callers_rows() {
    let Some(h) = harness().await else { return };
    let (alice, bob, conv) = chatting(&h).await;
    // Two messages exist, so seq 1 and 2 are real.
    assert_eq!(alice.send(&h, conv, "one").await.1, 1);
    assert_eq!(bob.send(&h, conv, "two").await.1, 2);
    // Both keep an archive copy of seq 1 and 2 (the sealed bytes do not matter here).
    let entries = json!({"entries": [
        {"seq": 1, "data": B64.encode(b"sealed one")},
        {"seq": 2, "data": B64.encode(b"sealed two")},
    ]});
    for who in [&alice, &bob] {
        let (s, v) = who
            .authed_put(&h, &format!("/api/v1/archive/{conv}"), entries.clone())
            .await;
        assert_eq!(s, StatusCode::NO_CONTENT, "{v}");
    }

    let path = format!("/api/v1/archive/{conv}");
    let (s, v) = h
        .authed(
            Method::DELETE,
            &path,
            &alice.token,
            Some(json!({"seqs": [1]})),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");

    let seqs = |v: &Value| -> Vec<i64> {
        v["entries"]
            .as_array()
            .unwrap()
            .iter()
            .map(|e| e["seq"].as_i64().unwrap())
            .collect()
    };
    let (_, v) = alice.get(&h, &format!("{path}?after=0")).await;
    assert_eq!(seqs(&v), vec![2], "alice lost only seq 1");
    let (_, v) = bob.get(&h, &format!("{path}?after=0")).await;
    assert_eq!(seqs(&v), vec![1, 2], "bob's copy is untouched");

    // Too many at once is refused.
    let many: Vec<i64> = (1..=501).collect();
    let (s, _) = h
        .authed(
            Method::DELETE,
            &path,
            &alice.token,
            Some(json!({"seqs": many})),
        )
        .await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
}
