//! Privacy policy, blocks, synced settings, account deletion, disappearing messages (prune) and
//! the archive cleanup that goes with them.
//!
//! Privacy notes: the server stores who blocked whom (a block is a row of two account ids; it is
//! deleted with either account). Settings are sealed under the history key, so the server only
//! keeps ciphertext and a version number. Nothing here logs request data.

use std::sync::Arc;
use std::time::Duration;

use axum::Json;
use axum::extract::{Path, State};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;
use yap_proto::username;

use crate::auth;
use crate::chat;
use crate::error::ApiError;
use crate::state::AppState;

type ApiResult<T> = Result<T, ApiError>;

/// Most accounts one account may block.
const MAX_BLOCKS: i64 = 500;
/// Largest settings blob, after decoding.
const MAX_SETTINGS_BYTES: usize = 64 * 1024;
/// Most archive rows one call may delete.
const MAX_ARCHIVE_DELETE: usize = 500;

fn limit(st: &AppState, key: String, max: u32, window: Duration) -> ApiResult<()> {
    if st.limiter.allow(&key, max, window) {
        Ok(())
    } else {
        Err(ApiError::TooManyRequests)
    }
}

async fn find_user(st: &AppState, name: &str) -> ApiResult<(Uuid, String)> {
    let canonical = username::canonicalize(name).map_err(|_| ApiError::NotFound("no such user"))?;
    let id: Uuid = sqlx::query_scalar("SELECT id FROM accounts WHERE username = $1")
        .bind(&canonical)
        .fetch_optional(&st.db)
        .await?
        .ok_or(ApiError::NotFound("no such user"))?;
    Ok((id, canonical))
}

// ---------- privacy policy ----------

#[derive(Deserialize)]
pub struct PrivacyBody {
    allow_requests: String,
    allow_groups: String,
}

fn policy(v: &str) -> ApiResult<&'static str> {
    match v {
        "everyone" => Ok("everyone"),
        "nobody" => Ok("nobody"),
        _ => Err(ApiError::BadRequest(
            "policy must be 'everyone' or 'nobody'",
        )),
    }
}

pub async fn get_privacy(State(st): State<AppState>, headers: HeaderMap) -> ApiResult<Json<Value>> {
    let s = auth::session(&st, &headers).await?;
    limit(
        &st,
        format!("privacy-read:{}", s.account),
        120,
        Duration::from_secs(600),
    )?;
    let (requests, groups): (String, String) =
        sqlx::query_as("SELECT allow_requests, allow_groups FROM accounts WHERE id = $1")
            .bind(s.account)
            .fetch_one(&st.db)
            .await?;
    Ok(Json(
        json!({ "allow_requests": requests, "allow_groups": groups }),
    ))
}

pub async fn put_privacy(
    State(st): State<AppState>,
    headers: HeaderMap,
    Json(b): Json<PrivacyBody>,
) -> ApiResult<StatusCode> {
    let s = auth::session(&st, &headers).await?;
    let requests = policy(&b.allow_requests)?;
    let groups = policy(&b.allow_groups)?;
    limit(
        &st,
        format!("privacy:{}", s.account),
        30,
        Duration::from_secs(3600),
    )?;
    sqlx::query("UPDATE accounts SET allow_requests = $2, allow_groups = $3 WHERE id = $1")
        .bind(s.account)
        .bind(requests)
        .bind(groups)
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

// ---------- blocks ----------

pub async fn list_blocks(State(st): State<AppState>, headers: HeaderMap) -> ApiResult<Json<Value>> {
    let me = chat::caller(&st, &headers).await?;
    let blocked: Vec<String> = sqlx::query_scalar(
        "SELECT a.username FROM blocks b JOIN accounts a ON a.id = b.blocked_id
         WHERE b.account_id = $1 ORDER BY a.username",
    )
    .bind(me.account)
    .fetch_all(&st.db)
    .await?;
    Ok(Json(json!({ "blocked": blocked })))
}

/// Decline, on behalf of `blocker`, every request it is still waiting on from `blocked`. The
/// effects are those of `chat::decline`. Returns the conversations it declined.
async fn decline_requests(
    tx: &mut sqlx::PgConnection,
    blocker: Uuid,
    blocked: Uuid,
) -> ApiResult<Vec<Uuid>> {
    let convs: Vec<Uuid> = sqlx::query_scalar(
        "SELECT me.conversation_id FROM conversation_members me
         JOIN conversation_members them ON them.conversation_id = me.conversation_id
         WHERE me.account_id = $1 AND me.state = 'invited'
           AND them.account_id = $2 AND them.state IN ('joined', 'invited')",
    )
    .bind(blocker)
    .bind(blocked)
    .fetch_all(&mut *tx)
    .await?;
    for conv in &convs {
        sqlx::query(
            "UPDATE conversation_members SET state = 'declined'
             WHERE conversation_id = $1 AND account_id = $2 AND state = 'invited'",
        )
        .bind(conv)
        .bind(blocker)
        .execute(&mut *tx)
        .await?;
        sqlx::query(
            "DELETE FROM device_cursors WHERE conversation_id = $1
             AND device_id IN (SELECT id FROM devices WHERE account_id = $2)",
        )
        .bind(conv)
        .bind(blocker)
        .execute(&mut *tx)
        .await?;
        sqlx::query(
            "DELETE FROM welcomes WHERE conversation_id = $1
             AND device_id IN (SELECT id FROM devices WHERE account_id = $2)",
        )
        .bind(conv)
        .bind(blocker)
        .execute(&mut *tx)
        .await?;
    }
    Ok(convs)
}

pub async fn block(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(name): Path<String>,
) -> ApiResult<StatusCode> {
    let me = chat::caller(&st, &headers).await?;
    limit(
        &st,
        format!("blocks:{}", me.account),
        60,
        Duration::from_secs(600),
    )?;
    let (target, target_username) = find_user(&st, &name).await?;
    if target == me.account {
        return Err(ApiError::BadRequest("you cannot block yourself"));
    }

    let mut tx = st.db.begin().await?;
    // Serialises this account's block writes, so the cap below cannot be overshot.
    sqlx::query("SELECT 1 FROM accounts WHERE id = $1 FOR UPDATE")
        .bind(me.account)
        .execute(&mut *tx)
        .await?;
    let count: i64 = sqlx::query_scalar("SELECT count(*) FROM blocks WHERE account_id = $1")
        .bind(me.account)
        .fetch_one(&mut *tx)
        .await?;
    let already: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM blocks WHERE account_id = $1 AND blocked_id = $2)",
    )
    .bind(me.account)
    .bind(target)
    .fetch_one(&mut *tx)
    .await?;
    if !already {
        if count >= MAX_BLOCKS {
            return Err(ApiError::BadRequest("you can block at most 500 accounts"));
        }
        sqlx::query(
            "INSERT INTO blocks (account_id, blocked_id) VALUES ($1, $2)
             ON CONFLICT DO NOTHING",
        )
        .bind(me.account)
        .bind(target)
        .execute(&mut *tx)
        .await?;
    }
    // Atomically record a developer-facing moderation notification event for the block
    // (idempotent per (actor, target) via partial unique index).
    sqlx::query(
        "INSERT INTO moderation_events (id, kind, actor_account_id, target_account_id, target_username)
         VALUES ($1, 'block', $2, $3, $4)
         ON CONFLICT (actor_account_id, target_account_id)
         WHERE kind = 'block' AND actor_account_id IS NOT NULL AND target_account_id IS NOT NULL
         DO NOTHING",
    )
    .bind(Uuid::new_v4())
    .bind(me.account)
    .bind(target)
    .bind(&target_username)
    .execute(&mut *tx)
    .await?;
    let declined = decline_requests(&mut tx, me.account, target).await?;
    tx.commit().await?;

    if !declined.is_empty() {
        let name: String = sqlx::query_scalar("SELECT username FROM accounts WHERE id = $1")
            .bind(me.account)
            .fetch_one(&st.db)
            .await?;
        for conv in declined {
            st.hub.invalidate(conv);
            let members = chat::load_members(&st, conv).await?;
            let others: Vec<Uuid> = members
                .iter()
                .filter(|m| m.account != me.account)
                .map(|m| m.device)
                .collect();
            let msg: Arc<str> = json!({ "t": "member", "c": conv, "u": name, "s": "declined" })
                .to_string()
                .into();
            st.hub.send_to(&others, &msg);
        }
    }
    Ok(StatusCode::NO_CONTENT)
}

pub async fn unblock(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(name): Path<String>,
) -> ApiResult<StatusCode> {
    let me = chat::caller(&st, &headers).await?;
    limit(
        &st,
        format!("blocks:{}", me.account),
        60,
        Duration::from_secs(600),
    )?;
    let (target, _) = find_user(&st, &name).await?;
    sqlx::query("DELETE FROM blocks WHERE account_id = $1 AND blocked_id = $2")
        .bind(me.account)
        .bind(target)
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

// ---------- synced settings ----------

#[derive(Deserialize)]
pub struct SettingsBody {
    version: i64,
    data: String,
}

/// `{version, data}`: `data` is absent (null) with version 0 when nothing is stored yet.
fn settings_view(row: Option<(i64, Vec<u8>)>) -> (i64, Value) {
    match row {
        Some((version, data)) => (version, json!(B64.encode(data))),
        None => (0, Value::Null),
    }
}

pub async fn get_settings(
    State(st): State<AppState>,
    headers: HeaderMap,
) -> ApiResult<Json<Value>> {
    let me = chat::caller(&st, &headers).await?;
    limit(
        &st,
        format!("settings:{}", me.account),
        120,
        Duration::from_secs(600),
    )?;
    let row: Option<(i64, Vec<u8>)> =
        sqlx::query_as("SELECT version, data FROM account_settings WHERE account_id = $1")
            .bind(me.account)
            .fetch_optional(&st.db)
            .await?;
    let (version, data) = settings_view(row);
    Ok(Json(json!({ "version": version, "data": data })))
}

pub async fn put_settings(
    State(st): State<AppState>,
    headers: HeaderMap,
    Json(b): Json<SettingsBody>,
) -> ApiResult<Response> {
    let me = chat::caller(&st, &headers).await?;
    if b.version < 0 {
        return Err(ApiError::BadRequest("invalid version"));
    }
    limit(
        &st,
        format!("settings:{}", me.account),
        60,
        Duration::from_secs(600),
    )?;
    // Reject oversized text before decoding it (base64 is 4/3 of the bytes).
    if b.data.len() > MAX_SETTINGS_BYTES * 4 / 3 + 4 {
        return Err(ApiError::TooLarge("settings are limited to 64 KB"));
    }
    let data = B64
        .decode(&b.data)
        .map_err(|_| ApiError::BadRequest("invalid encoding"))?;
    if data.is_empty() {
        return Err(ApiError::BadRequest("settings data is empty"));
    }
    if data.len() > MAX_SETTINGS_BYTES {
        return Err(ApiError::TooLarge("settings are limited to 64 KB"));
    }

    let mut tx = st.db.begin().await?;
    // The account row is the lock: two devices writing at once queue here, so the second one
    // sees the first one's version. (A FOR UPDATE on the settings row would lock nothing when
    // there is no row yet.)
    sqlx::query("SELECT 1 FROM accounts WHERE id = $1 FOR UPDATE")
        .bind(me.account)
        .execute(&mut *tx)
        .await?;
    let current: Option<(i64, Vec<u8>)> =
        sqlx::query_as("SELECT version, data FROM account_settings WHERE account_id = $1")
            .bind(me.account)
            .fetch_optional(&mut *tx)
            .await?;
    let current_version = current.as_ref().map_or(0, |(v, _)| *v);
    if b.version != current_version {
        let (version, data) = settings_view(current);
        let body = json!({ "error": "settings changed", "version": version, "data": data });
        return Ok((StatusCode::CONFLICT, Json(body)).into_response());
    }
    let new_version = current_version + 1;
    sqlx::query(
        "INSERT INTO account_settings (account_id, version, data) VALUES ($1, $2, $3)
         ON CONFLICT (account_id) DO UPDATE SET version = EXCLUDED.version, data = EXCLUDED.data",
    )
    .bind(me.account)
    .bind(new_version)
    .bind(&data)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(Json(json!({ "version": new_version })).into_response())
}

// ---------- account deletion ----------

#[derive(Deserialize)]
pub struct DeleteAccountBody {
    username: String,
}

pub async fn delete_account(
    State(st): State<AppState>,
    headers: HeaderMap,
    Json(b): Json<DeleteAccountBody>,
) -> ApiResult<StatusCode> {
    let s = auth::session(&st, &headers).await?;
    let my_name: String = sqlx::query_scalar("SELECT username FROM accounts WHERE id = $1")
        .bind(s.account)
        .fetch_optional(&st.db)
        .await?
        .ok_or(ApiError::Unauthorized)?;
    let typed = username::canonicalize(&b.username).ok();
    if typed.as_deref() != Some(my_name.as_str()) {
        return Err(ApiError::BadRequest("type your username to confirm"));
    }
    limit(
        &st,
        format!("delete:{}", s.account),
        3,
        Duration::from_secs(3600),
    )?;

    let mut tx = st.db.begin().await?;
    // Lock the account row so no concurrent upload can sneak in after we snapshot blob_ids.
    sqlx::query("SELECT 1 FROM accounts WHERE id = $1 FOR UPDATE")
        .bind(s.account)
        .execute(&mut *tx)
        .await?;

    // Capture memberships, devices, and blob IDs inside the transaction before DELETE cascades.
    let memberships: Vec<(Uuid, String)> = sqlx::query_as(
        "SELECT conversation_id, state FROM conversation_members WHERE account_id = $1",
    )
    .bind(s.account)
    .fetch_all(&mut *tx)
    .await?;
    let mut leaving: Vec<(Uuid, Vec<Uuid>)> = vec![];
    for (conv, state) in &memberships {
        if state != "joined" {
            continue;
        }
        let others: Vec<Uuid> = sqlx::query_scalar(
            "SELECT dc.device_id
             FROM device_cursors dc
             JOIN devices d ON d.id = dc.device_id AND d.status = 'approved'
             JOIN conversation_members m
               ON m.conversation_id = dc.conversation_id AND m.account_id = d.account_id
             WHERE dc.conversation_id = $1
               AND d.account_id <> $2
               AND m.state IN ('joined', 'invited')",
        )
        .bind(*conv)
        .bind(s.account)
        .fetch_all(&mut *tx)
        .await?;
        leaving.push((*conv, others));
    }
    let own_devices: Vec<Uuid> = sqlx::query_scalar("SELECT id FROM devices WHERE account_id = $1")
        .bind(s.account)
        .fetch_all(&mut *tx)
        .await?;
    let blob_ids: Vec<Uuid> = sqlx::query_scalar("SELECT id FROM blobs WHERE account_id = $1")
        .bind(s.account)
        .fetch_all(&mut *tx)
        .await?;

    let conv_ids: Vec<Uuid> = memberships.iter().map(|(c, _)| *c).collect();
    // Delete from DB FIRST so a failed transaction never destroys attachments of a still-live
    // account. Cascades to sessions, devices, key packages, cursors, welcomes, archive, blocks,
    // settings, account keys, push/voip subscriptions, blob rows and memberships.
    sqlx::query("DELETE FROM accounts WHERE id = $1")
        .bind(s.account)
        .execute(&mut *tx)
        .await?;
    // Conversations that nobody is in any more have nothing left to show.
    sqlx::query(
        "DELETE FROM conversations c WHERE c.id = ANY($1)
         AND NOT EXISTS (SELECT 1 FROM conversation_members m WHERE m.conversation_id = c.id)",
    )
    .bind(&conv_ids)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;

    // Remove attachment files on disk only after the database delete has committed.
    if let Some(store) = st.blobs.as_deref() {
        for id in blob_ids {
            if let Err(e) = tokio::fs::remove_file(store.path(id)).await
                && e.kind() != std::io::ErrorKind::NotFound
            {
                tracing::warn!("failed to remove attachment file after account deletion");
            }
        }
    }

    for conv in &conv_ids {
        st.hub.invalidate(*conv);
    }
    for (conv, others) in leaving {
        let msg: Arc<str> = json!({ "t": "member", "c": conv, "u": my_name, "s": "left" })
            .to_string()
            .into();
        st.hub.send_to(&others, &msg);
    }
    st.hub.close_devices(&own_devices);
    Ok(StatusCode::NO_CONTENT)
}

// ---------- disappearing messages ----------

#[derive(Deserialize)]
pub struct PruneBody {
    upto_seq: i64,
}

/// Delete application messages (never commits) up to `upto_seq` that every device of the
/// conversation has already acknowledged.
pub async fn prune(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(conv): Path<Uuid>,
    Json(b): Json<PruneBody>,
) -> ApiResult<StatusCode> {
    let me = chat::caller(&st, &headers).await?;
    if b.upto_seq < 0 {
        return Err(ApiError::BadRequest("upto_seq must not be negative"));
    }
    limit(
        &st,
        format!("prune:{}", me.account),
        60,
        Duration::from_secs(600),
    )?;
    let mine: Option<String> = sqlx::query_scalar(
        "SELECT state FROM conversation_members WHERE conversation_id = $1 AND account_id = $2",
    )
    .bind(conv)
    .bind(me.account)
    .fetch_optional(&st.db)
    .await?;
    if mine.as_deref() != Some("joined") {
        return Err(ApiError::Forbidden("not a member of this conversation"));
    }
    // While a message request is unanswered, the history is what limits the sender (a few
    // messages before acceptance). Pruning it would reset that limit, so nothing is pruned.
    let pending: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM conversation_members WHERE conversation_id = $1 AND state = 'invited')",
    )
    .bind(conv)
    .fetch_one(&st.db)
    .await?;
    if pending {
        return Ok(StatusCode::NO_CONTENT);
    }
    // The lowest acknowledged position over every device: with no device at all, nothing goes.
    sqlx::query(
        "DELETE FROM messages WHERE conversation_id = $1 AND kind = 1 AND seq <= $2
         AND seq <= (SELECT COALESCE(MIN(last_seq), 0) FROM device_cursors WHERE conversation_id = $1)",
    )
    .bind(conv)
    .bind(b.upto_seq)
    .execute(&st.db)
    .await?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
pub struct ArchiveDeleteBody {
    #[serde(default)]
    seqs: Vec<i64>,
    #[serde(default)]
    all: bool,
}

/// Delete the CALLER's own archive entries for a conversation. Other accounts' rows are never
/// touched, because the archive is keyed by account.
pub async fn delete_archive(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(conv): Path<Uuid>,
    Json(b): Json<ArchiveDeleteBody>,
) -> ApiResult<StatusCode> {
    let me = chat::caller(&st, &headers).await?;
    if !b.all && (b.seqs.is_empty() || b.seqs.len() > MAX_ARCHIVE_DELETE) {
        return Err(ApiError::BadRequest(
            "delete 1-500 archive entries at a time",
        ));
    }
    limit(
        &st,
        format!("archive-del:{}", me.account),
        60,
        Duration::from_secs(600),
    )?;
    if b.all {
        sqlx::query("DELETE FROM archive WHERE account_id = $1 AND conversation_id = $2")
            .bind(me.account)
            .bind(conv)
            .execute(&st.db)
            .await?;
    } else {
        sqlx::query(
            "DELETE FROM archive WHERE account_id = $1 AND conversation_id = $2 AND seq = ANY($3)",
        )
        .bind(me.account)
        .bind(conv)
        .bind(&b.seqs)
        .execute(&st.db)
        .await?;
    }
    Ok(StatusCode::NO_CONTENT)
}
