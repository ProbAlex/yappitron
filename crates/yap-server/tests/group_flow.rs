//! Group chats over REST and WebSocket, with real MLS clients: creation, the pre-accept limits,
//! adding and removing members (with base_seq conflicts), leaving and the finishing removals,
//! live typing for joined members only, and the privacy and block rules.
//!
//! Needs `TEST_DATABASE_URL` (see `scripts/check.sh server`); tests skip with a notice otherwise.

mod common;

use axum::http::StatusCode;
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use common::*;
use serde_json::{Value, json};
use uuid::Uuid;
use yap_core::typing;

/// Every approved device's key package for `who`, as (device id, package). Each is handed out once.
async fn key_packages_of(h: &Harness, by: &Client, who: &str) -> Vec<(String, Vec<u8>)> {
    let (s, v) = by
        .post(h, &format!("/api/v1/users/{who}/key-packages"), json!({}))
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");
    v["devices"]
        .as_array()
        .unwrap()
        .iter()
        .map(|d| {
            (
                d["device_id"].as_str().unwrap().to_string(),
                B64.decode(d["key_package"].as_str().unwrap()).unwrap(),
            )
        })
        .collect()
}

/// Build a group (or a 1:1 chat when `dm`) with `names` and post it. Returns the id and response.
async fn post_new(
    h: &Harness,
    creator: &Client,
    names: &[&str],
    dm: bool,
) -> (Uuid, StatusCode, Value) {
    let conv = Uuid::new_v4();
    let mut recipients = vec![];
    let mut kps = vec![];
    for who in names {
        for (device, kp) in key_packages_of(h, creator, who).await {
            recipients.push(device);
            kps.push(kp);
        }
    }
    creator.mls.create_conversation(conv.as_bytes()).unwrap();
    let refs: Vec<&[u8]> = kps.iter().map(|k| k.as_slice()).collect();
    let (_commit, welcome) = creator.mls.add_members(conv.as_bytes(), &refs).unwrap();
    let body = if dm {
        json!({"id": conv, "member": names[0], "welcome": B64.encode(welcome), "recipients": recipients})
    } else {
        json!({"id": conv, "members": names, "welcome": B64.encode(welcome), "recipients": recipients})
    };
    let (s, v) = creator.post(h, "/api/v1/conversations", body).await;
    (conv, s, v)
}

async fn create_group(h: &Harness, creator: &Client, names: &[&str]) -> Uuid {
    let (conv, s, v) = post_new(h, creator, names, false).await;
    assert_eq!(s, StatusCode::CREATED, "{v}");
    conv
}

async fn accept_conv(h: &Harness, c: &Client, conv: Uuid) {
    let (s, v) = c
        .post(
            h,
            &format!("/api/v1/conversations/{conv}/accept"),
            json!({}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");
}

/// The conversation's current sequence number, as `c` sees it.
async fn head(h: &Harness, c: &Client, conv: Uuid) -> i64 {
    let (_, v) = c.get(h, "/api/v1/conversations").await;
    v["conversations"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["id"] == conv.to_string())
        .expect("listed")["last_seq"]
        .as_i64()
        .unwrap()
}

/// `who`'s state in `conv` as `c` lists it (joined, invited, declined, left or removed).
async fn state_of(h: &Harness, c: &Client, conv: Uuid, who: &str) -> String {
    let (_, v) = c.get(h, "/api/v1/conversations").await;
    let entry = v["conversations"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["id"] == conv.to_string())
        .expect("listed");
    entry["members"]
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["username"] == who)
        .expect("member listed")["state"]
        .as_str()
        .unwrap()
        .to_string()
}

/// `adder` adds `who` to the group. The commit is applied locally only if the server took it.
async fn add(
    h: &Harness,
    adder: &Client,
    conv: Uuid,
    who: &str,
    base_seq: i64,
) -> (StatusCode, Value) {
    let mut recipients = vec![];
    let mut kps = vec![];
    for (device, kp) in key_packages_of(h, adder, who).await {
        recipients.push(device);
        kps.push(kp);
    }
    let refs: Vec<&[u8]> = kps.iter().map(|k| k.as_slice()).collect();
    let (commit, welcome) = adder
        .mls
        .add_members_staged(conv.as_bytes(), &refs)
        .unwrap();
    let (s, v) = adder
        .post(
            h,
            &format!("/api/v1/conversations/{conv}/members"),
            json!({
                "username": who,
                "commit": B64.encode(commit),
                "welcome": B64.encode(welcome),
                "recipients": recipients,
                "base_seq": base_seq,
            }),
        )
        .await;
    if s == StatusCode::OK {
        adder.mls.confirm_pending(conv.as_bytes()).unwrap();
    } else {
        adder.mls.discard_pending(conv.as_bytes()).unwrap();
    }
    (s, v)
}

/// `remover` removes every device of `who` from the group with a Remove commit.
async fn remove(
    h: &Harness,
    remover: &Client,
    conv: Uuid,
    who: &str,
    base_seq: i64,
) -> (StatusCode, Value) {
    let commit = remover
        .mls
        .remove_members_staged(conv.as_bytes(), &[format!("{who}/").as_bytes()])
        .unwrap();
    let (s, v) = remover
        .post(
            h,
            &format!("/api/v1/conversations/{conv}/members/{who}/remove"),
            json!({"commit": B64.encode(commit), "base_seq": base_seq}),
        )
        .await;
    if s == StatusCode::OK {
        remover.mls.confirm_pending(conv.as_bytes()).unwrap();
    } else {
        remover.mls.discard_pending(conv.as_bytes()).unwrap();
    }
    (s, v)
}

async fn leave(h: &Harness, c: &Client, conv: Uuid) -> StatusCode {
    c.post(h, &format!("/api/v1/conversations/{conv}/leave"), json!({}))
        .await
        .0
}

fn identity(c: &Client) -> Vec<u8> {
    format!("{}/{}", c.username, c.device_id).into_bytes()
}

fn seal(c: &Client, conv: Uuid, seq: u64, text: &str) -> String {
    B64.encode(
        c.mls
            .typing_seal(conv.as_bytes(), seq, typing::MODE_PREVIEW, text)
            .unwrap(),
    )
}

#[tokio::test]
async fn group_of_three_exchanges_messages() {
    let Some(h) = harness().await else { return };
    let (alice, bob, carol) = (
        h.user("alice").await,
        h.user("bob").await,
        h.user("carol").await,
    );
    let conv = create_group(&h, &alice, &[&bob.username, &carol.username]).await;

    let (_, v) = alice.get(&h, "/api/v1/conversations").await;
    let entry = &v["conversations"][0];
    assert_eq!(entry["kind"], "group");
    assert_eq!(entry["state"], "joined");
    assert_eq!(entry["creator"], alice.username);
    assert_eq!(state_of(&h, &alice, conv, &bob.username).await, "invited");
    assert_eq!(state_of(&h, &alice, conv, &carol.username).await, "invited");

    assert_eq!(bob.join_pending(&h).await, vec![conv]);
    assert_eq!(carol.join_pending(&h).await, vec![conv]);
    let (_, v) = bob.get(&h, "/api/v1/conversations").await;
    assert_eq!(v["conversations"][0]["state"], "invited");
    assert_eq!(v["conversations"][0]["creator"], alice.username);
    accept_conv(&h, &bob, conv).await;
    accept_conv(&h, &carol, conv).await;

    assert_eq!(alice.send(&h, conv, "hi both").await, (StatusCode::OK, 1));
    assert_eq!(bob.read(&h, conv, 0).await, vec!["hi both"]);
    assert_eq!(carol.read(&h, conv, 0).await, vec!["hi both"]);
    assert_eq!(bob.send(&h, conv, "hey").await, (StatusCode::OK, 2));
    assert_eq!(alice.read(&h, conv, 1).await, vec!["hey"]);
    assert_eq!(carol.read(&h, conv, 1).await, vec!["hey"]);
    assert_eq!(carol.send(&h, conv, "yo").await, (StatusCode::OK, 3));
    assert_eq!(alice.read(&h, conv, 2).await, vec!["yo"]);
    assert_eq!(bob.read(&h, conv, 2).await, vec!["yo"]);
}

#[tokio::test]
async fn typing_goes_only_to_joined_members() {
    let Some(h) = harness().await else { return };
    let addr = h.serve().await;
    let (alice, bob, carol) = (
        h.user("alice").await,
        h.user("bob").await,
        h.user("carol").await,
    );
    let conv = create_group(&h, &alice, &[&bob.username, &carol.username]).await;
    bob.join_pending(&h).await;
    carol.join_pending(&h).await;
    accept_conv(&h, &bob, conv).await;
    let mut ws_alice = Ws::connect(addr, &alice.token).await;
    let mut ws_bob = Ws::connect(addr, &bob.token).await;
    let mut ws_carol = Ws::connect(addr, &carol.token).await;

    // Carol is only invited: she hears nothing; Bob (joined) hears alice, with a verified sender.
    ws_alice
        .send(json!({"t": "typing", "c": conv, "f": seal(&alice, conv, 1, "hi")}))
        .await;
    let frame = ws_bob.next_of("typing", 2000).await.expect("bob is joined");
    let got = bob
        .mls
        .typing_open(
            conv.as_bytes(),
            &B64.decode(frame["f"].as_str().unwrap()).unwrap(),
        )
        .unwrap();
    assert_eq!((got.seq, got.text.as_str()), (1, "hi"));
    assert_eq!(got.sender, identity(&alice));
    assert!(ws_carol.next_of("typing", 400).await.is_none());

    // An invited member cannot type into the group at all.
    ws_carol
        .send(json!({"t": "typing", "c": conv, "f": seal(&carol, conv, 1, "x")}))
        .await;
    assert!(ws_alice.next_of("typing", 400).await.is_none());
    assert!(ws_bob.next_of("typing", 400).await.is_none());

    // Once carol accepts, she hears typing too.
    accept_conv(&h, &carol, conv).await;
    ws_alice
        .send(json!({"t": "typing", "c": conv, "f": seal(&alice, conv, 2, "again")}))
        .await;
    let frame = ws_carol
        .next_of("typing", 2000)
        .await
        .expect("carol is joined now");
    let got = carol
        .mls
        .typing_open(
            conv.as_bytes(),
            &B64.decode(frame["f"].as_str().unwrap()).unwrap(),
        )
        .unwrap();
    assert_eq!(got.sender, identity(&alice));
}

#[tokio::test]
async fn pre_accept_cap_lifts_when_someone_joins() {
    let Some(h) = harness().await else { return };
    let (alice, bob, carol) = (
        h.user("alice").await,
        h.user("bob").await,
        h.user("carol").await,
    );
    let conv = create_group(&h, &alice, &[&bob.username, &carol.username]).await;

    for i in 1..=5 {
        assert_eq!(
            alice.send(&h, conv, &format!("spam {i}")).await.0,
            StatusCode::OK
        );
    }
    assert_eq!(
        alice.send(&h, conv, "spam 6").await.0,
        StatusCode::FORBIDDEN
    );

    bob.join_pending(&h).await;
    accept_conv(&h, &bob, conv).await;
    assert_eq!(
        alice.send(&h, conv, "now it's fine").await.0,
        StatusCode::OK
    );
}

#[tokio::test]
async fn one_decline_does_not_block_the_others() {
    let Some(h) = harness().await else { return };
    let (alice, bob, carol) = (
        h.user("alice").await,
        h.user("bob").await,
        h.user("carol").await,
    );
    let conv = create_group(&h, &alice, &[&bob.username, &carol.username]).await;
    bob.join_pending(&h).await;
    carol.join_pending(&h).await;

    let (s, _) = bob
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/decline"),
            json!({}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    assert_eq!(state_of(&h, &alice, conv, &bob.username).await, "declined");

    // Bob is out: no listing, no messages, no posting.
    let (_, v) = bob.get(&h, "/api/v1/conversations").await;
    assert!(v["conversations"].as_array().unwrap().is_empty());
    assert_eq!(
        bob.send(&h, conv, "still here?").await.0,
        StatusCode::FORBIDDEN
    );

    // Carol still gets the chat, and the creator can keep writing.
    accept_conv(&h, &carol, conv).await;
    assert_eq!(carol.send(&h, conv, "hi alice").await, (StatusCode::OK, 1));
    assert_eq!(alice.read(&h, conv, 0).await, vec!["hi alice"]);
    assert_eq!(
        alice.send(&h, conv, "good to have you").await,
        (StatusCode::OK, 2)
    );
    assert_eq!(carol.read(&h, conv, 1).await, vec!["good to have you"]);
}

#[tokio::test]
async fn adding_a_fourth_member() {
    let Some(h) = harness().await else { return };
    let addr = h.serve().await;
    let (alice, bob, carol) = (
        h.user("alice").await,
        h.user("bob").await,
        h.user("carol").await,
    );
    let conv = create_group(&h, &alice, &[&bob.username, &carol.username]).await;
    bob.join_pending(&h).await;
    carol.join_pending(&h).await;
    accept_conv(&h, &bob, conv).await;
    accept_conv(&h, &carol, conv).await;
    assert_eq!(
        alice.send(&h, conv, "before dan").await,
        (StatusCode::OK, 1)
    );
    let mut ws_bob = Ws::connect(addr, &bob.token).await;

    let dan = h.user("dan").await;
    let (s, v) = add(&h, &alice, conv, &dan.username, 1).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["seq"], 2);

    // Existing members get the commit in the log and a `member` event.
    let commit = ws_bob.next_of("msg", 2000).await.expect("commit pushed");
    assert_eq!(
        (commit["k"].as_i64(), commit["seq"].as_i64()),
        (Some(0), Some(2))
    );
    let event = ws_bob.next_of("member", 2000).await.expect("member event");
    assert_eq!(
        (event["u"].as_str(), event["s"].as_str()),
        (Some(dan.username.as_str()), Some("invited"))
    );

    assert_eq!(bob.sync(&h, conv, 1).await.0, 2);
    assert_eq!(carol.sync(&h, conv, 1).await.0, 2);

    // Dan joins from the Welcome and reads what comes after it.
    assert_eq!(dan.join_pending(&h).await, vec![conv]);
    accept_conv(&h, &dan, conv).await;
    assert_eq!(
        alice.send(&h, conv, "welcome dan").await,
        (StatusCode::OK, 3)
    );
    assert_eq!(dan.read(&h, conv, 2).await, vec!["welcome dan"]);
    let (_, bob_saw) = bob.sync(&h, conv, 2).await;
    assert_eq!(
        bob_saw.iter().map(|(_, t)| t.as_str()).collect::<Vec<_>>(),
        vec!["welcome dan"]
    );
    let (_, carol_saw) = carol.sync(&h, conv, 2).await;
    assert_eq!(
        carol_saw
            .iter()
            .map(|(_, t)| t.as_str())
            .collect::<Vec<_>>(),
        vec!["welcome dan"]
    );
}

#[tokio::test]
async fn stale_base_seq_is_refused_and_a_retry_works() {
    let Some(h) = harness().await else { return };
    let (alice, bob, carol) = (
        h.user("alice").await,
        h.user("bob").await,
        h.user("carol").await,
    );
    let conv = create_group(&h, &alice, &[&bob.username, &carol.username]).await;
    bob.join_pending(&h).await;
    carol.join_pending(&h).await;
    accept_conv(&h, &bob, conv).await;
    accept_conv(&h, &carol, conv).await;
    let base = head(&h, &alice, conv).await;

    // Bob adds dan first, so alice's view (based on `base`) is stale.
    let dan = h.user("dan").await;
    let (s, v) = add(&h, &bob, conv, &dan.username, base).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let eve = h.user("eve").await;
    let (s, v) = add(&h, &alice, conv, &eve.username, base).await;
    assert_eq!(s, StatusCode::CONFLICT, "{v}");
    assert_eq!(v["error"], "conversation changed; sync and retry");

    // Alice catches up (applying bob's commit) and retries.
    assert_eq!(alice.sync(&h, conv, base).await.0, 1);
    let fresh = head(&h, &alice, conv).await;
    let (s, v) = add(&h, &alice, conv, &eve.username, fresh).await;
    assert_eq!(s, StatusCode::OK, "{v}");
}

#[tokio::test]
async fn group_is_full_at_ten() {
    let Some(h) = harness().await else { return };
    let (alice, bob, carol) = (
        h.user("alice").await,
        h.user("bob").await,
        h.user("carol").await,
    );
    let conv = create_group(&h, &alice, &[&bob.username, &carol.username]).await;
    // Sign-ups are limited per IP and per harness: each extra account comes from a fresh one.
    // Creator, bob and carol plus seven more make ten.
    for _ in 0..7 {
        let extra = harness().await.unwrap().user("extra").await;
        let base = head(&h, &alice, conv).await;
        let (s, v) = add(&h, &alice, conv, &extra.username, base).await;
        assert_eq!(s, StatusCode::OK, "{v}");
    }
    // Ten accounts now. One more is refused, even though the group had room before.
    let last = harness().await.unwrap().user("last").await;
    let base = head(&h, &alice, conv).await;
    let (s, v) = add(&h, &alice, conv, &last.username, base).await;
    assert_eq!(s, StatusCode::CONFLICT, "{v}");
    assert_eq!(v["error"], "this group is full");
}

#[tokio::test]
async fn creator_removes_a_member() {
    let Some(h) = harness().await else { return };
    let addr = h.serve().await;
    let (alice, bob, carol) = (
        h.user("alice").await,
        h.user("bob").await,
        h.user("carol").await,
    );
    let conv = create_group(&h, &alice, &[&bob.username, &carol.username]).await;
    bob.join_pending(&h).await;
    carol.join_pending(&h).await;
    accept_conv(&h, &bob, conv).await;
    accept_conv(&h, &carol, conv).await;
    let mut ws_carol = Ws::connect(addr, &carol.token).await;
    let mut ws_bob = Ws::connect(addr, &bob.token).await;

    let base = head(&h, &alice, conv).await;
    let (s, v) = remove(&h, &alice, conv, &carol.username, base).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["seq"], base + 1);

    // Carol hears she is out, and gets no more of the chat.
    let event = ws_carol
        .next_of("member", 2000)
        .await
        .expect("removed event");
    assert_eq!(
        (event["u"].as_str(), event["s"].as_str()),
        (Some(carol.username.as_str()), Some("removed"))
    );
    assert!(ws_carol.next_of("msg", 300).await.is_none());
    assert_eq!(state_of(&h, &alice, conv, &carol.username).await, "removed");
    let (s, _) = carol
        .get(&h, &format!("/api/v1/conversations/{conv}/messages"))
        .await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    assert_eq!(
        carol.send(&h, conv, "let me back in").await.0,
        StatusCode::FORBIDDEN
    );

    // Bob applies the removal commit and reads on; the removed commit was pushed to him.
    let commit = ws_bob
        .next_of("msg", 2000)
        .await
        .expect("commit pushed to bob");
    assert_eq!(commit["k"], 0);
    assert_eq!(
        alice.send(&h, conv, "bye carol").await,
        (StatusCode::OK, base + 2)
    );
    // The live push stops for her as well as the commit: nothing reaches her socket now.
    assert!(ws_carol.next_of("msg", 400).await.is_none());
    let (_, texts) = bob.sync(&h, conv, base).await;
    assert_eq!(
        texts.iter().map(|(_, t)| t.as_str()).collect::<Vec<_>>(),
        vec!["bye carol"]
    );
}

#[tokio::test]
async fn only_the_creator_removes_a_joined_member_and_no_one_removes_themselves() {
    let Some(h) = harness().await else { return };
    let (alice, bob, carol) = (
        h.user("alice").await,
        h.user("bob").await,
        h.user("carol").await,
    );
    let conv = create_group(&h, &alice, &[&bob.username, &carol.username]).await;
    bob.join_pending(&h).await;
    carol.join_pending(&h).await;
    accept_conv(&h, &bob, conv).await;
    accept_conv(&h, &carol, conv).await;
    let base = head(&h, &alice, conv).await;

    let (s, v) = remove(&h, &bob, conv, &carol.username, base).await;
    assert_eq!(s, StatusCode::FORBIDDEN, "{v}");
    assert_eq!(state_of(&h, &alice, conv, &carol.username).await, "joined");

    let (s, _) = bob
        .post(
            &h,
            &format!(
                "/api/v1/conversations/{conv}/members/{}/remove",
                bob.username
            ),
            json!({"commit": B64.encode(b"x"), "base_seq": base}),
        )
        .await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn leaving_then_a_finishing_removal() {
    let Some(h) = harness().await else { return };
    let addr = h.serve().await;
    let (alice, bob, carol) = (
        h.user("alice").await,
        h.user("bob").await,
        h.user("carol").await,
    );
    let conv = create_group(&h, &alice, &[&bob.username, &carol.username]).await;
    bob.join_pending(&h).await;
    carol.join_pending(&h).await;
    accept_conv(&h, &bob, conv).await;
    accept_conv(&h, &carol, conv).await;
    let mut ws_bob = Ws::connect(addr, &bob.token).await;
    let mut ws_carol = Ws::connect(addr, &carol.token).await;

    assert_eq!(leave(&h, &carol, conv).await, StatusCode::NO_CONTENT);
    let event = ws_bob.next_of("member", 2000).await.expect("left event");
    assert_eq!(
        (event["u"].as_str(), event["s"].as_str()),
        (Some(carol.username.as_str()), Some("left"))
    );
    // After leaving, a message from bob does not reach carol's socket.
    assert_eq!(
        bob.send(&h, conv, "after carol left").await.0,
        StatusCode::OK
    );
    assert!(ws_carol.next_of("msg", 400).await.is_none());
    assert_eq!(state_of(&h, &bob, conv, &carol.username).await, "left");
    let (_, v) = carol.get(&h, "/api/v1/conversations").await;
    assert!(v["conversations"].as_array().unwrap().is_empty());
    let (s, _) = carol
        .get(&h, &format!("/api/v1/conversations/{conv}/messages"))
        .await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    assert_eq!(leave(&h, &carol, conv).await, StatusCode::NOT_FOUND);

    // Bob (not the creator) may finish the exit of someone who left.
    let base = head(&h, &bob, conv).await;
    let (s, v) = remove(&h, &bob, conv, &carol.username, base).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(state_of(&h, &alice, conv, &carol.username).await, "removed");

    // The second finisher learns it is already done.
    let (s, v) = remove(&h, &alice, conv, &carol.username, base).await;
    assert_eq!(s, StatusCode::CONFLICT, "{v}");
    assert_eq!(v["error"], "already removed");
}

#[tokio::test]
async fn declined_member_is_finished_the_same_way() {
    let Some(h) = harness().await else { return };
    let (alice, bob, carol) = (
        h.user("alice").await,
        h.user("bob").await,
        h.user("carol").await,
    );
    let conv = create_group(&h, &alice, &[&bob.username, &carol.username]).await;
    bob.join_pending(&h).await;
    carol.join_pending(&h).await;
    accept_conv(&h, &bob, conv).await;
    let (s, _) = carol
        .post(
            &h,
            &format!("/api/v1/conversations/{conv}/decline"),
            json!({}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);

    let base = head(&h, &bob, conv).await;
    let (s, v) = remove(&h, &bob, conv, &carol.username, base).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let (s, v) = remove(&h, &alice, conv, &carol.username, base).await;
    assert_eq!(s, StatusCode::CONFLICT, "{v}");
    assert_eq!(v["error"], "already removed");
}

#[tokio::test]
async fn privacy_settings_and_blocks_refuse_new_chats_and_additions() {
    let Some(h) = harness().await else { return };
    let (alice, bob, carol, dan, eve) = (
        h.user("alice").await,
        h.user("bob").await,
        h.user("carol").await,
        h.user("dan").await,
        h.user("eve").await,
    );
    let set = |name: &str, column: &'static str| {
        let (name, pool) = (name.to_string(), h.db.clone());
        async move {
            let sql = format!("UPDATE accounts SET {column} = 'nobody' WHERE username = $1");
            sqlx::query(&sql).bind(name).execute(&pool).await.unwrap();
        }
    };
    let refused = "this person can't be added";

    // allow_requests closes 1:1 requests only; a group with the same person still works.
    set(&bob.username, "allow_requests").await;
    let (_, s, v) = post_new(&h, &alice, &[&bob.username], true).await;
    assert_eq!(
        (s, v["error"].as_str()),
        (StatusCode::FORBIDDEN, Some(refused))
    );
    let (g, s, v) = post_new(&h, &alice, &[&bob.username, &carol.username], false).await;
    assert_eq!(s, StatusCode::CREATED, "{v}");

    // allow_groups closes groups (creation and adding), not 1:1 chats.
    set(&dan.username, "allow_groups").await;
    let (_, s, v) = post_new(&h, &alice, &[&carol.username, &dan.username], false).await;
    assert_eq!(
        (s, v["error"].as_str()),
        (StatusCode::FORBIDDEN, Some(refused)),
        "{v}"
    );
    let (s, v) = add(&h, &alice, g, &dan.username, head(&h, &alice, g).await).await;
    assert_eq!(
        (s, v["error"].as_str()),
        (StatusCode::FORBIDDEN, Some(refused)),
        "{v}"
    );

    // A block refuses both shapes, from the blocked side's point of view.
    let (carol_id, alice_id): (Uuid, Uuid) = (
        sqlx::query_scalar("SELECT id FROM accounts WHERE username = $1")
            .bind(&carol.username)
            .fetch_one(&h.db)
            .await
            .unwrap(),
        sqlx::query_scalar("SELECT id FROM accounts WHERE username = $1")
            .bind(&alice.username)
            .fetch_one(&h.db)
            .await
            .unwrap(),
    );
    sqlx::query("INSERT INTO blocks (account_id, blocked_id) VALUES ($1, $2)")
        .bind(carol_id)
        .bind(alice_id)
        .execute(&h.db)
        .await
        .unwrap();
    let (_, s, v) = post_new(&h, &alice, &[&carol.username], true).await;
    assert_eq!(
        (s, v["error"].as_str()),
        (StatusCode::FORBIDDEN, Some(refused))
    );
    let (_, s, v) = post_new(&h, &alice, &[&bob.username, &carol.username], false).await;
    assert_eq!(
        (s, v["error"].as_str()),
        (StatusCode::FORBIDDEN, Some(refused))
    );

    // And an account that blocked alice cannot be added to a group either.
    sqlx::query("INSERT INTO blocks (account_id, blocked_id) VALUES ((SELECT id FROM accounts WHERE username = $1), $2)")
        .bind(&eve.username)
        .bind(alice_id)
        .execute(&h.db)
        .await
        .unwrap();
    let (s, v) = add(&h, &alice, g, &eve.username, head(&h, &alice, g).await).await;
    assert_eq!(
        (s, v["error"].as_str()),
        (StatusCode::FORBIDDEN, Some(refused)),
        "{v}"
    );
}

#[tokio::test]
async fn group_creation_is_validated() {
    let Some(h) = harness().await else { return };
    let (alice, bob, carol) = (
        h.user("alice").await,
        h.user("bob").await,
        h.user("carol").await,
    );
    let raw = |members: Value| {
        json!({
            "id": Uuid::new_v4(), "members": members,
            "welcome": B64.encode(b"welcome"), "recipients": [Uuid::new_v4()],
        })
    };
    let post = |body: Value| {
        let h = &h;
        let alice = &alice;
        async move { alice.post(h, "/api/v1/conversations", body).await }
    };

    let (s, v) = post(raw(json!([bob.username]))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST, "{v}");
    let (s, v) = post(raw(json!([bob.username, bob.username]))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST, "{v}");
    let (s, v) = post(raw(json!([alice.username, bob.username]))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST, "{v}");
    let (s, v) = post(raw(json!([bob.username, "nobody-here-xyz"]))).await;
    assert_eq!(
        (s, v["error"].as_str()),
        (StatusCode::NOT_FOUND, Some("no such user"))
    );

    // Both shapes at once, or neither, is not a conversation.
    let (s, _) = post(json!({
        "id": Uuid::new_v4(), "member": bob.username, "members": [carol.username],
        "welcome": B64.encode(b"welcome"), "recipients": [Uuid::new_v4()],
    }))
    .await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn direct_chats_list_as_dm_and_leaving_stops_delivery() {
    let Some(h) = harness().await else { return };
    let (alice, bob) = (h.user("alice").await, h.user("bob").await);
    let conv = alice.start_conversation(&h, &bob.username).await;
    let (_, v) = alice.get(&h, "/api/v1/conversations").await;
    assert_eq!(v["conversations"][0]["kind"], "dm");
    assert!(v["conversations"][0]["creator"].is_null());

    bob.join_pending(&h).await;
    assert_eq!(leave(&h, &bob, conv).await, StatusCode::NO_CONTENT);
    let (s, _) = bob
        .get(&h, &format!("/api/v1/conversations/{conv}/messages"))
        .await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    // The other person is left: nobody is there to read.
    assert_eq!(
        alice.send(&h, conv, "hello?").await.0,
        StatusCode::FORBIDDEN
    );
}
