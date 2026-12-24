//! `GET /api/v1/users/{username}`: the exact-match check behind the "New message" sheet.
//!
//! Needs `TEST_DATABASE_URL` (see `just test-server`); tests skip with a notice otherwise.

mod common;

use axum::http::{Method, StatusCode};
use common::*;
use serde_json::{Value, json};

fn path(name: &str) -> String {
    format!("/api/v1/users/{name}")
}

async fn lookup(h: &Harness, by: &Client, name: &str) -> (StatusCode, Value) {
    by.get(h, &path(name)).await
}

async fn lookup_group(h: &Harness, by: &Client, name: &str) -> (StatusCode, Value) {
    by.get(h, &format!("{}?for=group", path(name))).await
}

async fn set_privacy(h: &Harness, who: &Client, allow_requests: &str, allow_groups: &str) {
    let (s, v) = who
        .authed_put(
            h,
            "/api/v1/account/privacy",
            json!({"allow_requests": allow_requests, "allow_groups": allow_groups}),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{v}");
}

/// The one refusal body, which must be identical for every "no" answer.
fn not_found() -> (StatusCode, Value) {
    (StatusCode::NOT_FOUND, json!({"error": "no such user"}))
}

#[tokio::test]
async fn an_existing_contactable_name_is_found_in_canonical_form() {
    let Some(h) = harness().await else { return };
    let (alice, bob) = (h.user("alice").await, h.user("bob").await);

    let upper = bob.username.to_uppercase();
    let (s, v) = lookup(&h, &alice, &upper).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v, json!({"username": bob.username}));

    let (s, v) = lookup_group(&h, &alice, &bob.username).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["username"], bob.username.as_str());
}

#[tokio::test]
async fn a_missing_or_invalid_name_is_not_found() {
    let Some(h) = harness().await else { return };
    let alice = h.user("alice").await;
    let missing = unique("nobody");
    assert_eq!(lookup(&h, &alice, &missing).await, not_found());
    // Exact match only: a prefix of a real name is a different name.
    let bob = h.user("bob").await;
    let prefix = &bob.username[..bob.username.len() - 1];
    assert_eq!(lookup(&h, &alice, prefix).await, not_found());
    // Not a valid username at all.
    assert_eq!(lookup(&h, &alice, "bad%20name").await, not_found());
    assert_eq!(lookup(&h, &alice, "ab").await, not_found());
}

#[tokio::test]
async fn a_name_that_does_not_take_chats_looks_missing() {
    let Some(h) = harness().await else { return };
    let (alice, bob) = (h.user("alice").await, h.user("bob").await);
    set_privacy(&h, &bob, "nobody", "everyone").await;
    assert_eq!(lookup(&h, &alice, &bob.username).await, not_found());
    // Group invitations are a separate setting, so the group check still answers.
    let (s, _) = lookup_group(&h, &alice, &bob.username).await;
    assert_eq!(s, StatusCode::OK);
}

#[tokio::test]
async fn a_name_that_blocked_the_caller_looks_missing() {
    let Some(h) = harness().await else { return };
    let (alice, bob) = (h.user("alice").await, h.user("bob").await);
    // Bob blocks Alice: Alice must not be able to tell this from a missing name.
    let (s, _) = h
        .authed(
            Method::PUT,
            &format!("/api/v1/blocks/{}", alice.username),
            &bob.token,
            None,
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    assert_eq!(lookup(&h, &alice, &bob.username).await, not_found());
    assert_eq!(lookup_group(&h, &alice, &bob.username).await, not_found());
    // The block is one-way: Bob can still be found by someone else.
    let carol = h.user("carol").await;
    let (s, _) = lookup(&h, &carol, &bob.username).await;
    assert_eq!(s, StatusCode::OK);
}

#[tokio::test]
async fn groups_flag_is_checked_only_for_group_lookups() {
    let Some(h) = harness().await else { return };
    let (alice, bob) = (h.user("alice").await, h.user("bob").await);
    set_privacy(&h, &bob, "everyone", "nobody").await;
    let (s, _) = lookup(&h, &alice, &bob.username).await;
    assert_eq!(s, StatusCode::OK, "direct chats are still open");
    assert_eq!(lookup_group(&h, &alice, &bob.username).await, not_found());
}

#[tokio::test]
async fn looking_up_yourself_is_not_found() {
    let Some(h) = harness().await else { return };
    let alice = h.user("alice").await;
    assert_eq!(lookup(&h, &alice, &alice.username).await, not_found());
    assert_eq!(lookup_group(&h, &alice, &alice.username).await, not_found());
}

#[tokio::test]
async fn an_unknown_purpose_is_refused_without_leaking_anything() {
    let Some(h) = harness().await else { return };
    let (alice, bob) = (h.user("alice").await, h.user("bob").await);
    let (s, _) = alice
        .get(&h, &format!("{}?for=admin", path(&bob.username)))
        .await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn needs_a_signed_in_approved_device() {
    let Some(h) = harness().await else { return };
    let (alice, bob) = (h.user("alice").await, h.user("bob").await);
    let (s, v) = h.call(Method::GET, &path(&bob.username), None, None).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED, "{v}");

    let pending = h.add_pending_device(&alice, "new laptop").await;
    let (s, _) = pending.get(&h, &path(&bob.username)).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn lookups_are_rate_limited_per_caller() {
    let Some(h) = harness().await else { return };
    let (alice, bob) = (h.user("alice").await, h.user("bob").await);
    let mut statuses = vec![];
    for _ in 0..61 {
        statuses.push(lookup(&h, &alice, &bob.username).await.0);
    }
    assert!(statuses[..60].iter().all(|s| *s == StatusCode::OK));
    assert_eq!(statuses[60], StatusCode::TOO_MANY_REQUESTS);

    // Another caller has their own allowance.
    let carol = h.user("carol").await;
    assert_eq!(lookup(&h, &carol, &bob.username).await.0, StatusCode::OK);
}

#[tokio::test]
async fn every_no_answer_has_the_same_status_and_body() {
    let Some(h) = harness().await else { return };
    let (alice, bob, carol, dave) = (
        h.user("alice").await,
        h.user("bob").await,
        h.user("carol").await,
        h.user("dave").await,
    );
    set_privacy(&h, &bob, "nobody", "nobody").await;
    set_privacy(&h, &carol, "everyone", "everyone").await;
    h.authed(
        Method::PUT,
        &format!("/api/v1/blocks/{}", alice.username),
        &carol.token,
        None,
    )
    .await;
    let answers = [
        lookup(&h, &alice, &unique("missing")).await,
        lookup(&h, &alice, &bob.username).await,
        lookup(&h, &alice, &carol.username).await,
        lookup(&h, &alice, &alice.username).await,
    ];
    for a in &answers {
        assert_eq!(a, &not_found());
    }
    // Sanity: the same account is findable by someone it has not blocked.
    assert_eq!(lookup(&h, &dave, &carol.username).await.0, StatusCode::OK);
}
