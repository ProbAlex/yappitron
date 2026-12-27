//! Devices, key packages, conversations and the encrypted message log (REST half).
//!
//! The server never sees plaintext: it stores and orders opaque MLS messages. It records no
//! sender and no timestamp for a message; ordering is a per-conversation sequence number.

use std::sync::Arc;
use std::time::Duration;

use axum::Json;
use axum::extract::{Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;
use yap_proto::username;

use crate::auth;
use crate::error::ApiError;
use crate::hub::{Member, MemberState};
use crate::state::AppState;

type ApiResult<T> = Result<T, ApiError>;

const MAX_KEY_PACKAGES_PER_DEVICE: i64 = 200;
const MAX_UPLOAD_KEY_PACKAGES: usize = 100;
const MAX_KEY_PACKAGE_BYTES: usize = 16 * 1024;
const MAX_WELCOME_BYTES: usize = 192 * 1024;
const MAX_MESSAGE_BYTES: usize = 64 * 1024;
/// How many messages the inviter may send before the other person accepts.
const MAX_MESSAGES_BEFORE_ACCEPT: i64 = 5;
/// Recipient devices in one create or add request.
const MAX_RECIPIENTS: usize = 100;
/// Other people in a new group (the creator makes it up to 10).
const MAX_GROUP_OTHERS: usize = 9;
/// Accounts (joined or invited) in one group.
const MAX_GROUP_MEMBERS: i64 = 10;
const MAX_COMMIT_BYTES: usize = 64 * 1024;

pub struct Caller {
    pub account: Uuid,
    pub device: Uuid,
}

/// A session bound to an APPROVED device: the only kind that may read or send messages.
pub async fn caller(st: &AppState, headers: &HeaderMap) -> ApiResult<Caller> {
    let (c, approved) = caller_any(st, headers).await?;
    if !approved {
        return Err(ApiError::Forbidden("this device is not approved yet"));
    }
    Ok(c)
}

/// A session bound to a pending or approved device; the flag says which.
pub async fn caller_any(st: &AppState, headers: &HeaderMap) -> ApiResult<(Caller, bool)> {
    let s = auth::session(st, headers).await?;
    let device = s
        .device
        .ok_or(ApiError::Forbidden("register a device first"))?;
    let approved = match s.device_status.as_deref() {
        Some("approved") => true,
        Some("pending") => false,
        _ => return Err(ApiError::Unauthorized),
    };
    Ok((
        Caller {
            account: s.account,
            device,
        },
        approved,
    ))
}

pub(crate) fn b64d(s: &str) -> ApiResult<Vec<u8>> {
    B64.decode(s)
        .map_err(|_| ApiError::BadRequest("invalid encoding"))
}

// ---------- devices ----------

#[derive(Deserialize)]
pub struct NewDevice {
    name: String,
}

pub async fn create_device(
    State(st): State<AppState>,
    headers: HeaderMap,
    Json(b): Json<NewDevice>,
) -> ApiResult<(StatusCode, Json<Value>)> {
    let s = auth::session(&st, &headers).await?;
    let name = b.name.trim();
    if name.is_empty() || name.chars().count() > 64 {
        return Err(ApiError::BadRequest("device name must be 1-64 characters"));
    }
    let id = Uuid::new_v4();
    let mut tx = st.db.begin().await?;
    // Serialise device creation for this account so two concurrent logins on a fresh account
    // cannot both observe zero approved devices and both self-approve.
    sqlx::query("SELECT 1 FROM accounts WHERE id = $1 FOR UPDATE")
        .bind(s.account)
        .execute(&mut *tx)
        .await?;
    // The first device of an account is trusted by definition (the person just proved they own
    // the account). Every later one must be approved by a device that is already trusted.
    let approved_devices: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM devices WHERE account_id = $1 AND status = 'approved'",
    )
    .bind(s.account)
    .fetch_one(&mut *tx)
    .await?;
    let status = if approved_devices == 0 {
        "approved"
    } else {
        "pending"
    };
    sqlx::query("INSERT INTO devices (id, account_id, name, status) VALUES ($1, $2, $3, $4)")
        .bind(id)
        .bind(s.account)
        .bind(name)
        .bind(status)
        .execute(&mut *tx)
        .await?;
    sqlx::query("UPDATE sessions SET device_id = $1 WHERE token_hash = $2")
        .bind(id)
        .bind(&s.token_hash)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok((
        StatusCode::CREATED,
        Json(json!({ "device_id": id, "status": status })),
    ))
}

#[derive(Deserialize)]
pub struct AttachDevice {
    device_id: Uuid,
}

/// Bind this session to a device the account already registered (a later login on the same
/// installation). Returns the device's status.
pub async fn attach_device(
    State(st): State<AppState>,
    headers: HeaderMap,
    Json(b): Json<AttachDevice>,
) -> ApiResult<Json<Value>> {
    let s = auth::session(&st, &headers).await?;
    let status: Option<String> =
        sqlx::query_scalar("SELECT status FROM devices WHERE id = $1 AND account_id = $2")
            .bind(b.device_id)
            .bind(s.account)
            .fetch_optional(&st.db)
            .await?;
    let status = status.ok_or(ApiError::NotFound("no such device"))?;
    if status == "revoked" {
        return Err(ApiError::Forbidden(
            "this device was removed from the account",
        ));
    }
    sqlx::query("UPDATE sessions SET device_id = $1 WHERE token_hash = $2")
        .bind(b.device_id)
        .bind(&s.token_hash)
        .execute(&st.db)
        .await?;
    Ok(Json(json!({ "device_id": b.device_id, "status": status })))
}

// ---------- key packages ----------

#[derive(Deserialize)]
pub struct PutKeyPackages {
    key_packages: Vec<String>,
}

pub async fn put_key_packages(
    State(st): State<AppState>,
    headers: HeaderMap,
    Json(b): Json<PutKeyPackages>,
) -> ApiResult<StatusCode> {
    // A pending device uploads its key packages too: the approving device needs them to add it.
    let (me, _) = caller_any(&st, &headers).await?;
    if !st.limiter.allow(
        &format!("kp-put:{}", me.device),
        60,
        Duration::from_secs(3600),
    ) {
        return Err(ApiError::TooManyRequests);
    }
    if b.key_packages.is_empty() || b.key_packages.len() > MAX_UPLOAD_KEY_PACKAGES {
        return Err(ApiError::BadRequest("upload 1-100 key packages at a time"));
    }
    let mut decoded = Vec::with_capacity(b.key_packages.len());
    for kp in &b.key_packages {
        let data = b64d(kp)?;
        if data.is_empty() || data.len() > MAX_KEY_PACKAGE_BYTES {
            return Err(ApiError::BadRequest("invalid key package size"));
        }
        decoded.push(data);
    }
    let mut tx = st.db.begin().await?;
    // Serialise key-package uploads for this device so concurrent requests cannot race past
    // MAX_KEY_PACKAGES_PER_DEVICE or insert after revocation.
    let exists: Option<i32> = sqlx::query_scalar(
        "SELECT 1 FROM devices WHERE id = $1 AND status <> 'revoked' FOR UPDATE",
    )
    .bind(me.device)
    .fetch_optional(&mut *tx)
    .await?;
    if exists.is_none() {
        return Err(ApiError::Unauthorized);
    }
    let have: i64 = sqlx::query_scalar("SELECT count(*) FROM key_packages WHERE device_id = $1")
        .bind(me.device)
        .fetch_one(&mut *tx)
        .await?;
    if have + decoded.len() as i64 > MAX_KEY_PACKAGES_PER_DEVICE {
        return Err(ApiError::Conflict("too many key packages stored"));
    }
    for data in decoded {
        sqlx::query("INSERT INTO key_packages (device_id, data) VALUES ($1, $2)")
            .bind(me.device)
            .bind(data)
            .execute(&mut *tx)
            .await?;
    }
    tx.commit().await?;
    Ok(StatusCode::NO_CONTENT)
}

pub async fn key_package_count(
    State(st): State<AppState>,
    headers: HeaderMap,
) -> ApiResult<Json<Value>> {
    // A pending device tops up its key packages too (approvers use one per conversation).
    let (me, _) = caller_any(&st, &headers).await?;
    let count: i64 = sqlx::query_scalar("SELECT count(*) FROM key_packages WHERE device_id = $1")
        .bind(me.device)
        .fetch_one(&st.db)
        .await?;
    Ok(Json(json!({ "count": count })))
}

/// Take one key package from each of a user's devices (never the caller's own device), so the
/// caller can add them to a new conversation. Each package is handed out exactly once.
pub async fn take_key_packages(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(name): Path<String>,
) -> ApiResult<Json<Value>> {
    let me = caller(&st, &headers).await?;
    if !st.limiter.allow(
        &format!("kp:{}", me.account),
        120,
        Duration::from_secs(3600),
    ) {
        return Err(ApiError::TooManyRequests);
    }
    let name = username::canonicalize(&name).map_err(|_| ApiError::NotFound("no such user"))?;
    let account: Uuid = sqlx::query_scalar("SELECT id FROM accounts WHERE username = $1")
        .bind(&name)
        .fetch_optional(&st.db)
        .await?
        .ok_or(ApiError::NotFound("no such user"))?;
    let devices: Vec<Uuid> =
        sqlx::query_scalar(
            "SELECT id FROM devices WHERE account_id = $1 AND id <> $2 AND status = 'approved' ORDER BY id",
        )
            .bind(account)
            .bind(me.device)
            .fetch_all(&st.db)
            .await?;

    let mut out = vec![];
    for device in devices {
        let kp: Option<Vec<u8>> = sqlx::query_scalar(
            "DELETE FROM key_packages WHERE id = (
                 SELECT id FROM key_packages WHERE device_id = $1
                 ORDER BY id LIMIT 1 FOR UPDATE SKIP LOCKED)
             RETURNING data",
        )
        .bind(device)
        .fetch_optional(&st.db)
        .await?;
        if let Some(data) = kp {
            out.push(json!({ "device_id": device, "key_package": B64.encode(data) }));
        }
    }
    Ok(Json(json!({ "username": name, "devices": out })))
}

#[derive(Deserialize)]
pub struct LookupQuery {
    /// `group` asks whether the person takes group invitations. Left out, it asks about direct chats.
    #[serde(rename = "for", default)]
    purpose: Option<String>,
}

/// Exact-match check that a name can be contacted (the "New message" sheet asks before it adds a
/// chip). `200` only when the account exists, takes that kind of contact from the caller, and has
/// not blocked the caller. Everything else is the same `404` as a missing name, from the same query.
pub async fn lookup_user(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(name): Path<String>,
    Query(q): Query<LookupQuery>,
) -> ApiResult<Json<Value>> {
    let me = caller(&st, &headers).await?;
    if !st.limiter.allow(
        &format!("lookup:{}", me.account),
        60,
        Duration::from_secs(3600),
    ) {
        return Err(ApiError::TooManyRequests);
    }
    let by_group = match q.purpose.as_deref() {
        None | Some("chat") => false,
        Some("group") => true,
        Some(_) => return Err(ApiError::BadRequest("for must be 'group' or left out")),
    };
    // Never log `name`: it is what the caller is looking for.
    let Ok(name) = username::canonicalize(&name) else {
        return Err(ApiError::NotFound("no such user"));
    };
    let row: Option<(Uuid, String, String, bool)> = sqlx::query_as(
        "SELECT a.id, a.allow_requests, a.allow_groups,
                EXISTS (SELECT 1 FROM blocks b WHERE b.account_id = a.id AND b.blocked_id = $2)
           FROM accounts a WHERE a.username = $1",
    )
    .bind(&name)
    .bind(me.account)
    .fetch_optional(&st.db)
    .await?;
    let Some((id, allow_requests, allow_groups, blocked)) = row else {
        return Err(ApiError::NotFound("no such user"));
    };
    let policy = if by_group {
        allow_groups
    } else {
        allow_requests
    };
    if id == me.account || blocked || policy == "nobody" {
        return Err(ApiError::NotFound("no such user"));
    }
    Ok(Json(json!({ "username": name })))
}

// ---------- conversations ----------

#[derive(Deserialize)]
pub struct NewConversation {
    id: Uuid,
    /// A 1:1 chat: username of the other person. Exactly one of `member` and `members`.
    #[serde(default)]
    member: Option<String>,
    /// A group: usernames of the other people (2 to 9). Exactly one of `member` and `members`.
    #[serde(default)]
    members: Option<Vec<String>>,
    /// MLS Welcome, produced by the caller's `add_members` for all `recipients` at once.
    welcome: String,
    /// Approved devices that should join: the caller's other devices and devices of the people
    /// named above (each of them at least one).
    recipients: Vec<Uuid>,
}

/// The one refusal for "this person does not take new chats or group invitations from you".
/// It is the same text for a privacy setting and for a block, so it does not say which.
const CANT_ADD: &str = "this person can't be added";

pub async fn create_conversation(
    State(st): State<AppState>,
    headers: HeaderMap,
    Json(b): Json<NewConversation>,
) -> ApiResult<StatusCode> {
    let me = caller(&st, &headers).await?;
    let (kind, names) = match (b.member, b.members) {
        (Some(one), None) => ("dm", vec![one]),
        (None, Some(many)) => ("group", many),
        _ => return Err(ApiError::BadRequest("send either member or members")),
    };
    if kind == "group" && !(2..=MAX_GROUP_OTHERS).contains(&names.len()) {
        return Err(ApiError::BadRequest("a group needs 2 to 9 other people"));
    }
    let mut canonical = vec![];
    for name in &names {
        canonical
            .push(username::canonicalize(name).map_err(|_| ApiError::NotFound("no such user"))?);
    }
    let mut distinct = canonical.clone();
    distinct.sort();
    distinct.dedup();
    if distinct.len() != canonical.len() {
        return Err(ApiError::BadRequest("each person can be added only once"));
    }

    let welcome = b64d(&b.welcome)?;
    if welcome.is_empty() || welcome.len() > MAX_WELCOME_BYTES {
        return Err(ApiError::BadRequest("invalid welcome size"));
    }
    if b.recipients.is_empty() || b.recipients.len() > MAX_RECIPIENTS {
        return Err(ApiError::BadRequest("invalid recipients"));
    }
    if !st.limiter.allow(
        &format!("newconv:{}", me.account),
        20,
        Duration::from_secs(3600),
    ) {
        return Err(ApiError::TooManyRequests);
    }

    let found: Vec<(String, Uuid, String, String)> = sqlx::query_as(
        "SELECT username, id, allow_requests, allow_groups FROM accounts WHERE username = ANY($1)",
    )
    .bind(&canonical)
    .fetch_all(&st.db)
    .await?;
    let mut others: Vec<Uuid> = vec![];
    let mut closed = false;
    for name in &canonical {
        let (_, id, allow_requests, allow_groups) = found
            .iter()
            .find(|(u, _, _, _)| u == name)
            .ok_or(ApiError::NotFound("no such user"))?;
        others.push(*id);
        let refuses = if kind == "dm" {
            allow_requests == "nobody"
        } else {
            allow_groups == "nobody"
        };
        closed |= refuses;
    }
    if others.contains(&me.account) {
        return Err(ApiError::BadRequest(
            "you cannot start a conversation with yourself",
        ));
    }
    if closed {
        return Err(ApiError::Forbidden(CANT_ADD));
    }
    let blocked: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM blocks WHERE account_id = ANY($1) AND blocked_id = $2)",
    )
    .bind(&others)
    .bind(me.account)
    .fetch_one(&st.db)
    .await?;
    if blocked {
        return Err(ApiError::Forbidden(CANT_ADD));
    }

    let mut unique = b.recipients.clone();
    unique.sort();
    unique.dedup();
    if unique.len() != b.recipients.len() {
        return Err(ApiError::BadRequest("unknown or repeated recipient device"));
    }

    let mut tx = st.db.begin().await?;
    // Verify recipient devices are still approved inside the transaction (FOR SHARE) so a
    // concurrent device revocation cannot slip past the check.
    let rows: Vec<(Uuid, Uuid)> = sqlx::query_as(
        "SELECT id, account_id FROM devices WHERE id = ANY($1) AND status = 'approved' FOR SHARE",
    )
    .bind(&unique)
    .fetch_all(&mut *tx)
    .await?;
    if rows.len() != unique.len() {
        return Err(ApiError::BadRequest("unknown or repeated recipient device"));
    }
    if rows
        .iter()
        .any(|(d, a)| *d == me.device || (*a != me.account && !others.contains(a)))
    {
        return Err(ApiError::BadRequest(
            "recipient is not a device of someone in this conversation",
        ));
    }
    if !others.iter().all(|o| rows.iter().any(|(_, a)| a == o)) {
        return Err(ApiError::BadRequest(
            "each other person needs at least one device",
        ));
    }

    let created =
        sqlx::query("INSERT INTO conversations (id, kind, creator_id) VALUES ($1, $2, $3)")
            .bind(b.id)
            .bind(kind)
            .bind(if kind == "group" {
                Some(me.account)
            } else {
                None
            })
            .execute(&mut *tx)
            .await;
    if let Err(e) = created {
        return Err(
            if e.as_database_error().and_then(|d| d.code()).as_deref() == Some("23505") {
                ApiError::Conflict("conversation id already used")
            } else {
                ApiError::Internal("database")
            },
        );
    }
    sqlx::query(
        "INSERT INTO conversation_members (conversation_id, account_id, state) VALUES ($1, $2, 'joined')",
    )
    .bind(b.id)
    .bind(me.account)
    .execute(&mut *tx)
    .await?;
    for other in &others {
        sqlx::query(
            "INSERT INTO conversation_members (conversation_id, account_id, state) VALUES ($1, $2, 'invited')",
        )
        .bind(b.id)
        .bind(other)
        .execute(&mut *tx)
        .await?;
    }
    // The creating device is a member from the start.
    sqlx::query(
        "INSERT INTO device_cursors (device_id, conversation_id, last_seq) VALUES ($1, $2, 0)",
    )
    .bind(me.device)
    .bind(b.id)
    .execute(&mut *tx)
    .await?;

    let mut pushes = vec![];
    for device in &unique {
        sqlx::query(
            "INSERT INTO device_cursors (device_id, conversation_id, last_seq) VALUES ($1, $2, 0)",
        )
        .bind(device)
        .bind(b.id)
        .execute(&mut *tx)
        .await?;
        let id: i64 = sqlx::query_scalar(
            "INSERT INTO welcomes (device_id, conversation_id, join_seq, data)
             VALUES ($1, $2, 0, $3) RETURNING id",
        )
        .bind(device)
        .bind(b.id)
        .bind(&welcome)
        .fetch_one(&mut *tx)
        .await?;
        pushes.push((*device, id));
    }
    tx.commit().await?;

    st.hub.invalidate(b.id);
    for (device, welcome_id) in pushes {
        notify(
            &st,
            &[device],
            json!({
                "t": "welcome", "id": welcome_id, "c": b.id, "join_seq": 0, "d": B64.encode(&welcome)
            }),
        );
    }
    crate::push::spawn_invite(&st, b.id, me.account, others);
    Ok(StatusCode::CREATED)
}

pub async fn list_conversations(
    State(st): State<AppState>,
    headers: HeaderMap,
) -> ApiResult<Json<Value>> {
    let me = caller(&st, &headers).await?;
    let mine: Vec<(Uuid, String, i64, String, Option<String>)> = sqlx::query_as(
        "SELECT c.id, m.state, c.last_seq, c.kind, a.username
         FROM conversations c
         JOIN conversation_members m ON m.conversation_id = c.id
         LEFT JOIN accounts a ON a.id = c.creator_id
         WHERE m.account_id = $1 AND m.state IN ('joined', 'invited')
         ORDER BY c.last_seq DESC, c.id",
    )
    .bind(me.account)
    .fetch_all(&st.db)
    .await?;
    let ids: Vec<Uuid> = mine.iter().map(|(id, ..)| *id).collect();
    // Every state is listed: people who left or were removed still show as such.
    let members: Vec<(Uuid, String, String)> = sqlx::query_as(
        "SELECT m.conversation_id, a.username, m.state
         FROM conversation_members m JOIN accounts a ON a.id = m.account_id
         WHERE m.conversation_id = ANY($1)",
    )
    .bind(&ids)
    .fetch_all(&st.db)
    .await?;
    let list: Vec<Value> = mine
        .into_iter()
        .map(|(id, state, last_seq, kind, creator)| {
            let people: Vec<Value> = members
                .iter()
                .filter(|(c, _, _)| *c == id)
                .map(|(_, u, s)| json!({ "username": u, "state": s }))
                .collect();
            json!({
                "id": id, "state": state, "last_seq": last_seq, "kind": kind,
                "creator": creator, "members": people
            })
        })
        .collect();
    Ok(Json(json!({ "conversations": list })))
}

async fn set_member_state(
    st: &AppState,
    me: &Caller,
    conversation: Uuid,
    to: &'static str,
) -> ApiResult<StatusCode> {
    let mut tx = st.db.begin().await?;
    let updated = sqlx::query(
        "UPDATE conversation_members SET state = $3
         WHERE conversation_id = $1 AND account_id = $2 AND state = 'invited'",
    )
    .bind(conversation)
    .bind(me.account)
    .bind(to)
    .execute(&mut *tx)
    .await?;
    if updated.rows_affected() == 0 {
        return Err(ApiError::NotFound("no pending request"));
    }
    if to == "declined" {
        // A declined request leaves nothing behind for this account's devices.
        sqlx::query(
            "DELETE FROM device_cursors WHERE conversation_id = $1
             AND device_id IN (SELECT id FROM devices WHERE account_id = $2)",
        )
        .bind(conversation)
        .bind(me.account)
        .execute(&mut *tx)
        .await?;
        sqlx::query(
            "DELETE FROM welcomes WHERE conversation_id = $1
             AND device_id IN (SELECT id FROM devices WHERE account_id = $2)",
        )
        .bind(conversation)
        .bind(me.account)
        .execute(&mut *tx)
        .await?;
    }
    let name: String = sqlx::query_scalar("SELECT username FROM accounts WHERE id = $1")
        .bind(me.account)
        .fetch_one(&mut *tx)
        .await?;
    tx.commit().await?;

    // Invalidate first so we read the post-commit membership, then tell the other side's devices.
    st.hub.invalidate(conversation);
    let members = load_members(st, conversation).await?;
    let others: Vec<Uuid> = members
        .iter()
        .filter(|m| m.account != me.account)
        .map(|m| m.device)
        .collect();
    let msg: Arc<str> = json!({ "t": "member", "c": conversation, "u": name, "s": to })
        .to_string()
        .into();
    st.hub.send_to(&others, &msg);
    Ok(StatusCode::NO_CONTENT)
}

/// Push one event to the given devices' live connections.
fn notify(st: &AppState, devices: &[Uuid], event: Value) {
    let msg: Arc<str> = event.to_string().into();
    st.hub.send_to(devices, &msg);
}

#[derive(Deserialize)]
pub struct AddMember {
    username: String,
    commit: String,
    welcome: String,
    recipients: Vec<Uuid>,
    base_seq: i64,
}

/// Add one account to a group. Any joined member may do it. The account becomes `invited` (or is
/// invited again if it had left, declined or been removed) and gets a Welcome for each of its
/// approved devices.
pub async fn add_member(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(conv): Path<Uuid>,
    Json(b): Json<AddMember>,
) -> ApiResult<Json<Value>> {
    let me = caller(&st, &headers).await?;
    let commit = b64d(&b.commit)?;
    let welcome = b64d(&b.welcome)?;
    if commit.is_empty()
        || commit.len() > MAX_COMMIT_BYTES
        || welcome.is_empty()
        || welcome.len() > MAX_WELCOME_BYTES
    {
        return Err(ApiError::BadRequest("invalid commit or welcome size"));
    }
    let name =
        username::canonicalize(&b.username).map_err(|_| ApiError::NotFound("no such user"))?;
    let mut recipients = b.recipients.clone();
    recipients.sort();
    recipients.dedup();
    if recipients.is_empty()
        || recipients.len() > MAX_RECIPIENTS
        || recipients.len() != b.recipients.len()
    {
        return Err(ApiError::BadRequest("invalid recipients"));
    }
    if !st.limiter.allow(
        &format!("addmem:{}", me.account),
        120,
        Duration::from_secs(3600),
    ) {
        return Err(ApiError::TooManyRequests);
    }

    let kind: Option<String> = sqlx::query_scalar("SELECT kind FROM conversations WHERE id = $1")
        .bind(conv)
        .fetch_optional(&st.db)
        .await?;
    if kind.as_deref() != Some("group") {
        return Err(ApiError::NotFound("no such group"));
    }
    let target: Uuid = sqlx::query_scalar("SELECT id FROM accounts WHERE username = $1")
        .bind(&name)
        .fetch_optional(&st.db)
        .await?
        .ok_or(ApiError::NotFound("no such user"))?;

    // Read before the change, to know who must hear about the commit.
    let members = load_members(&st, conv).await?;
    let existing: Vec<Uuid> = members
        .iter()
        .filter(|m| m.device != me.device)
        .map(|m| m.device)
        .collect();

    let mut tx = st.db.begin().await?;
    // Serialize with other writers on this group.
    let exists: Option<i64> = sqlx::query_scalar(
        "SELECT last_seq FROM conversations WHERE id = $1 AND kind = 'group' FOR UPDATE",
    )
    .bind(conv)
    .fetch_optional(&mut *tx)
    .await?;
    if exists.is_none() {
        return Err(ApiError::NotFound("no such group"));
    }
    let approved_ids: Vec<Uuid> = sqlx::query_scalar(
        "SELECT id FROM devices WHERE id = ANY($1) AND account_id = $2 AND status = 'approved' FOR SHARE",
    )
    .bind(&recipients)
    .bind(target)
    .fetch_all(&mut *tx)
    .await?;
    if approved_ids.len() != recipients.len() {
        return Err(ApiError::BadRequest(
            "recipients must be approved devices of the new member",
        ));
    }
    let mine = account_state(&mut tx, conv, me.account).await?;
    if mine.as_deref() != Some("joined") {
        return Err(ApiError::Forbidden("not a member of this conversation"));
    }
    let theirs = account_state(&mut tx, conv, target).await?;
    if matches!(theirs.as_deref(), Some("joined" | "invited")) {
        return Err(ApiError::Conflict("already a member"));
    }
    let active: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM conversation_members WHERE conversation_id = $1 AND state IN ('joined', 'invited')",
    )
    .bind(conv)
    .fetch_one(&mut *tx)
    .await?;
    if active >= MAX_GROUP_MEMBERS {
        return Err(ApiError::Conflict("this group is full"));
    }
    if newer_commits(&mut tx, conv, b.base_seq).await? > 0 {
        return Err(ApiError::Conflict("conversation changed; sync and retry"));
    }
    let blocked: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM blocks WHERE account_id = $1 AND blocked_id = $2)",
    )
    .bind(target)
    .bind(me.account)
    .fetch_one(&mut *tx)
    .await?;
    let closed: String = sqlx::query_scalar("SELECT allow_groups FROM accounts WHERE id = $1")
        .bind(target)
        .fetch_one(&mut *tx)
        .await?;
    if blocked || closed == "nobody" {
        return Err(ApiError::Forbidden(CANT_ADD));
    }

    let seq: i64 = sqlx::query_scalar(
        "UPDATE conversations
         SET last_seq = last_seq + 1, last_commit_seq = last_seq + 1
         WHERE id = $1
         RETURNING last_seq",
    )
    .bind(conv)
    .fetch_one(&mut *tx)
    .await?;
    sqlx::query("INSERT INTO messages (conversation_id, seq, kind, data) VALUES ($1, $2, 0, $3)")
        .bind(conv)
        .bind(seq)
        .bind(&commit)
        .execute(&mut *tx)
        .await?;
    if theirs.is_some() {
        sqlx::query(
            "UPDATE conversation_members SET state = 'invited' WHERE conversation_id = $1 AND account_id = $2",
        )
        .bind(conv)
        .bind(target)
        .execute(&mut *tx)
        .await?;
    } else {
        sqlx::query(
            "INSERT INTO conversation_members (conversation_id, account_id, state) VALUES ($1, $2, 'invited')",
        )
        .bind(conv)
        .bind(target)
        .execute(&mut *tx)
        .await?;
    }
    let mut welcome_ids = vec![];
    for device in &recipients {
        sqlx::query(
            "INSERT INTO device_cursors (device_id, conversation_id, last_seq) VALUES ($1, $2, $3)",
        )
        .bind(device)
        .bind(conv)
        .bind(seq)
        .execute(&mut *tx)
        .await?;
        let id: i64 = sqlx::query_scalar(
            "INSERT INTO welcomes (device_id, conversation_id, join_seq, data) VALUES ($1, $2, $3, $4) RETURNING id",
        )
        .bind(device)
        .bind(conv)
        .bind(seq)
        .bind(&welcome)
        .fetch_one(&mut *tx)
        .await?;
        welcome_ids.push((*device, id));
    }
    tx.commit().await?;

    st.hub.invalidate(conv);
    notify(
        &st,
        &existing,
        json!({ "t": "msg", "c": conv, "seq": seq, "k": 0, "d": B64.encode(&commit) }),
    );
    for (device, id) in welcome_ids {
        notify(
            &st,
            &[device],
            json!({ "t": "welcome", "id": id, "c": conv, "join_seq": seq, "d": B64.encode(&welcome) }),
        );
    }
    notify(
        &st,
        &existing,
        json!({ "t": "member", "c": conv, "u": name, "s": "invited" }),
    );
    crate::push::spawn_invite(&st, conv, me.account, vec![target]);
    Ok(Json(json!({ "seq": seq })))
}

#[derive(Deserialize)]
pub struct RemoveMember {
    commit: String,
    base_seq: i64,
}

/// Remove a member from a group with an MLS Remove commit. The creator may remove anyone; any
/// other joined member may remove someone who has left or declined (finishing their exit).
pub async fn remove_member(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path((conv, who)): Path<(Uuid, String)>,
    Json(b): Json<RemoveMember>,
) -> ApiResult<Json<Value>> {
    let me = caller(&st, &headers).await?;
    let commit = b64d(&b.commit)?;
    if commit.is_empty() || commit.len() > MAX_COMMIT_BYTES {
        return Err(ApiError::BadRequest("invalid commit size"));
    }
    if !st.limiter.allow(
        &format!("rmmem:{}", me.account),
        120,
        Duration::from_secs(3600),
    ) {
        return Err(ApiError::TooManyRequests);
    }
    let name = username::canonicalize(&who).map_err(|_| ApiError::NotFound("not a member"))?;
    let target: Uuid = sqlx::query_scalar("SELECT id FROM accounts WHERE username = $1")
        .bind(&name)
        .fetch_optional(&st.db)
        .await?
        .ok_or(ApiError::NotFound("not a member"))?;
    if target == me.account {
        return Err(ApiError::BadRequest("use leave to leave a group"));
    }

    // Read before the change: these devices must hear about the removal even though their
    // cursors are about to go.
    let members = load_members(&st, conv).await?;

    let mut tx = st.db.begin().await?;
    let seq: i64 = sqlx::query_scalar(
        "UPDATE conversations
         SET last_seq = last_seq + 1, last_commit_seq = last_seq + 1
         WHERE id = $1 AND kind = 'group'
         RETURNING last_seq",
    )
    .bind(conv)
    .fetch_optional(&mut *tx)
    .await?
    .ok_or(ApiError::NotFound("no such group"))?;
    if account_state(&mut tx, conv, me.account).await?.as_deref() != Some("joined") {
        return Err(ApiError::Forbidden("not a member of this conversation"));
    }
    let theirs = account_state(&mut tx, conv, target)
        .await?
        .ok_or(ApiError::NotFound("not a member"))?;
    if theirs == "removed" {
        return Err(ApiError::Conflict("already removed"));
    }
    let creator: Option<Uuid> =
        sqlx::query_scalar("SELECT creator_id FROM conversations WHERE id = $1")
            .bind(conv)
            .fetch_one(&mut *tx)
            .await?;
    if creator != Some(me.account) && !matches!(theirs.as_str(), "left" | "declined") {
        return Err(ApiError::Forbidden(
            "only the creator can remove a member who has not left",
        ));
    }
    if newer_commits(&mut tx, conv, b.base_seq).await? > 0 {
        return Err(ApiError::Conflict("conversation changed; sync and retry"));
    }
    let target_devices: Vec<Uuid> =
        sqlx::query_scalar("SELECT id FROM devices WHERE account_id = $1 AND status = 'approved'")
            .bind(target)
            .fetch_all(&mut *tx)
            .await?;

    sqlx::query(
        "UPDATE conversation_members SET state = 'removed' WHERE conversation_id = $1 AND account_id = $2",
    )
    .bind(conv)
    .bind(target)
    .execute(&mut *tx)
    .await?;
    sqlx::query(
        "DELETE FROM device_cursors WHERE conversation_id = $1
         AND device_id IN (SELECT id FROM devices WHERE account_id = $2)",
    )
    .bind(conv)
    .bind(target)
    .execute(&mut *tx)
    .await?;
    sqlx::query(
        "DELETE FROM welcomes WHERE conversation_id = $1
         AND device_id IN (SELECT id FROM devices WHERE account_id = $2)",
    )
    .bind(conv)
    .bind(target)
    .execute(&mut *tx)
    .await?;
    sqlx::query("INSERT INTO messages (conversation_id, seq, kind, data) VALUES ($1, $2, 0, $3)")
        .bind(conv)
        .bind(seq)
        .bind(&commit)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;

    // The commit goes to the members who stay; the event goes to everyone, the removed
    // account's devices included. Then the membership cache is dropped.
    let stay: Vec<Uuid> = members
        .iter()
        .filter(|m| m.device != me.device && m.account != target)
        .map(|m| m.device)
        .collect();
    notify(
        &st,
        &stay,
        json!({ "t": "msg", "c": conv, "seq": seq, "k": 0, "d": B64.encode(&commit) }),
    );
    let mut everyone: Vec<Uuid> = members
        .iter()
        .filter(|m| m.device != me.device)
        .map(|m| m.device)
        .chain(target_devices)
        .collect();
    everyone.sort();
    everyone.dedup();
    notify(
        &st,
        &everyone,
        json!({ "t": "member", "c": conv, "u": name, "s": "removed" }),
    );
    st.hub.invalidate(conv);
    Ok(Json(json!({ "seq": seq })))
}

/// Leave a conversation (a group, or a 1:1 chat). The leaver's devices stop receiving it at once;
/// their MLS leaves stay in the group until a remaining member removes them.
pub async fn leave(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(conv): Path<Uuid>,
) -> ApiResult<StatusCode> {
    let me = caller(&st, &headers).await?;
    let members = load_members(&st, conv).await?;
    let name: String = sqlx::query_scalar("SELECT username FROM accounts WHERE id = $1")
        .bind(me.account)
        .fetch_one(&st.db)
        .await?;

    let mut tx = st.db.begin().await?;
    let updated = sqlx::query(
        "UPDATE conversation_members SET state = 'left'
         WHERE conversation_id = $1 AND account_id = $2 AND state IN ('joined', 'invited')",
    )
    .bind(conv)
    .bind(me.account)
    .execute(&mut *tx)
    .await?;
    if updated.rows_affected() == 0 {
        return Err(ApiError::NotFound("not a member of this conversation"));
    }
    sqlx::query(
        "DELETE FROM device_cursors WHERE conversation_id = $1
         AND device_id IN (SELECT id FROM devices WHERE account_id = $2)",
    )
    .bind(conv)
    .bind(me.account)
    .execute(&mut *tx)
    .await?;
    sqlx::query(
        "DELETE FROM welcomes WHERE conversation_id = $1
         AND device_id IN (SELECT id FROM devices WHERE account_id = $2)",
    )
    .bind(conv)
    .bind(me.account)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;

    let others: Vec<Uuid> = members
        .iter()
        .filter(|m| m.device != me.device)
        .map(|m| m.device)
        .collect();
    notify(
        &st,
        &others,
        json!({ "t": "member", "c": conv, "u": name, "s": "left" }),
    );
    st.hub.invalidate(conv);
    Ok(StatusCode::NO_CONTENT)
}

/// An account's membership state in a conversation, read inside a transaction.
async fn account_state(
    tx: &mut sqlx::Transaction<'_, sqlx::Postgres>,
    conv: Uuid,
    account: Uuid,
) -> ApiResult<Option<String>> {
    Ok(sqlx::query_scalar(
        "SELECT state FROM conversation_members WHERE conversation_id = $1 AND account_id = $2",
    )
    .bind(conv)
    .bind(account)
    .fetch_optional(&mut **tx)
    .await?)
}

/// Someone who is no longer in a conversation (declined, left or removed).
fn is_gone(state: &str) -> bool {
    matches!(state, "declined" | "left" | "removed")
}

/// Commits logged after `base_seq`. Non-zero means the caller's view of the group is stale.
async fn newer_commits(
    tx: &mut sqlx::Transaction<'_, sqlx::Postgres>,
    conv: Uuid,
    base_seq: i64,
) -> ApiResult<i64> {
    Ok(sqlx::query_scalar(
        "SELECT count(*) FROM messages WHERE conversation_id = $1 AND kind = 0 AND seq > $2",
    )
    .bind(conv)
    .bind(base_seq)
    .fetch_one(&mut **tx)
    .await?)
}

pub async fn accept(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<Uuid>,
) -> ApiResult<StatusCode> {
    let me = caller(&st, &headers).await?;
    set_member_state(&st, &me, id, "joined").await
}

pub async fn decline(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<Uuid>,
) -> ApiResult<StatusCode> {
    let me = caller(&st, &headers).await?;
    set_member_state(&st, &me, id, "declined").await
}

/// Devices that are MLS members of a conversation, with their account's state, for accounts
/// still part of it and not suspended. Cached briefly because the typing relay asks for it several
/// times a second.
pub async fn load_members(st: &AppState, conversation: Uuid) -> ApiResult<Arc<Vec<Member>>> {
    let cache_gen = match st.hub.cached_members(conversation) {
        Ok(cached) => return Ok(cached),
        Err(cache_gen) => cache_gen,
    };
    let rows: Vec<(Uuid, Uuid, String)> = sqlx::query_as(
        "SELECT dc.device_id, d.account_id, m.state
         FROM device_cursors dc
         JOIN devices d ON d.id = dc.device_id AND d.status = 'approved'
         JOIN accounts a ON a.id = d.account_id AND a.suspended_at IS NULL
         JOIN conversation_members m ON m.conversation_id = dc.conversation_id AND m.account_id = d.account_id
         WHERE dc.conversation_id = $1 AND m.state IN ('joined', 'invited')",
    )
    .bind(conversation)
    .fetch_all(&st.db)
    .await?;
    let members = rows
        .into_iter()
        .map(|(device, account, state)| Member {
            device,
            account,
            state: if state == "joined" {
                MemberState::Joined
            } else {
                MemberState::Invited
            },
        })
        .collect();
    Ok(st.hub.cache_members(conversation, cache_gen, members))
}

// ---------- messages ----------

#[derive(Deserialize)]
pub struct PostMessage {
    /// 0 = MLS commit, 1 = application message.
    kind: i16,
    data: String,
    /// Ask for a push to the other members' devices that are offline (see `push`). Clients set
    /// it for ordinary messages and leave it false for control messages.
    #[serde(default)]
    notify: bool,
    /// Highest log sequence number the sender has processed. When provided, if an MLS commit
    /// landed after `base_seq`, the server refuses with `409 Conflict` so the sender syncs to
    /// the new epoch and re-encrypts before posting.
    #[serde(default)]
    base_seq: Option<i64>,
}

pub async fn post_message(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<Uuid>,
    Json(b): Json<PostMessage>,
) -> ApiResult<Json<Value>> {
    let me = caller(&st, &headers).await?;
    if !matches!(b.kind, 0 | 1) {
        return Err(ApiError::BadRequest("kind must be 0 or 1"));
    }
    let data = b64d(&b.data)?;
    if data.is_empty() || data.len() > MAX_MESSAGE_BYTES {
        return Err(ApiError::BadRequest("invalid message size"));
    }
    if !st
        .limiter
        .allow(&format!("msg:{}", me.account), 600, Duration::from_secs(60))
    {
        return Err(ApiError::TooManyRequests);
    }

    let mut tx = st.db.begin().await?;
    // Taking the row lock here serializes writers, so sequence numbers are gapless and ordered.
    let row: Option<(i64, i64)> = sqlx::query_as(
        "SELECT last_seq, last_commit_seq FROM conversations WHERE id = $1 FOR UPDATE",
    )
    .bind(id)
    .fetch_optional(&mut *tx)
    .await?;
    let Some((_last_seq, last_commit_seq)) = row else {
        return Err(ApiError::Forbidden("not a member of this conversation"));
    };

    // Re-verify caller's joined state, MLS device cursor, and approved device status inside the
    // transaction so a 30 s member cache entry can never allow a TOCTOU write after leave/removal.
    let caller_ok: bool = sqlx::query_scalar(
        "SELECT EXISTS (
             SELECT 1
             FROM conversation_members m
             JOIN device_cursors dc ON dc.conversation_id = m.conversation_id AND dc.device_id = $3
             JOIN devices d ON d.id = dc.device_id AND d.status = 'approved'
             WHERE m.conversation_id = $1 AND m.account_id = $2 AND m.state = 'joined')",
    )
    .bind(id)
    .bind(me.account)
    .bind(me.device)
    .fetch_one(&mut *tx)
    .await?;
    if !caller_ok {
        return Err(ApiError::Forbidden("not a member of this conversation"));
    }

    if b.base_seq.is_some_and(|base| last_commit_seq > base) {
        return Err(ApiError::Conflict("conversation changed; sync and retry"));
    }

    let others: Vec<(String,)> = sqlx::query_as(
        "SELECT state FROM conversation_members WHERE conversation_id = $1 AND account_id <> $2",
    )
    .bind(id)
    .bind(me.account)
    .fetch_all(&mut *tx)
    .await?;
    // Nobody left to read it: every other person declined, left or was removed.
    if !others.is_empty() && others.iter().all(|(s,)| is_gone(s)) {
        return Err(ApiError::Forbidden(
            if others.iter().any(|(s,)| s == "declined") {
                "the other person declined this conversation"
            } else {
                "nobody else is in this conversation"
            },
        ));
    }
    // Until someone has joined, the sender may only send a few messages (all kinds: commits
    // and application messages alike cannot bypass the pre-accept cap).
    let someone_joined = others.iter().any(|(s,)| s == "joined");
    if !someone_joined && others.iter().any(|(s,)| s == "invited") {
        let sent: i64 =
            sqlx::query_scalar("SELECT count(*) FROM messages WHERE conversation_id = $1")
                .bind(id)
                .fetch_one(&mut *tx)
                .await?;
        if sent >= MAX_MESSAGES_BEFORE_ACCEPT {
            return Err(ApiError::Forbidden(
                "waiting for the other person to accept",
            ));
        }
    }

    let seq: i64 = if b.kind == 0 {
        sqlx::query_scalar(
            "UPDATE conversations
             SET last_seq = last_seq + 1, last_commit_seq = last_seq + 1
             WHERE id = $1
             RETURNING last_seq",
        )
        .bind(id)
        .fetch_one(&mut *tx)
        .await?
    } else {
        sqlx::query_scalar(
            "UPDATE conversations SET last_seq = last_seq + 1 WHERE id = $1 RETURNING last_seq",
        )
        .bind(id)
        .fetch_one(&mut *tx)
        .await?
    };

    sqlx::query("INSERT INTO messages (conversation_id, seq, kind, data) VALUES ($1, $2, $3, $4)")
        .bind(id)
        .bind(seq)
        .bind(b.kind)
        .bind(&data)
        .execute(&mut *tx)
        .await?;
    // The sender's cursor is NOT advanced here: that could skip another member's message that is
    // still in flight. Clients acknowledge contiguous progress themselves (their own sequence
    // numbers included), and replayed own messages are recognised and skipped.
    tx.commit().await?;

    let members = load_members(&st, id).await?;
    let msg: Arc<str> =
        json!({ "t": "msg", "c": id, "seq": seq, "k": b.kind, "d": B64.encode(&data) })
            .to_string()
            .into();
    let recipients: Vec<Uuid> = members
        .iter()
        .filter(|m| m.device != me.device)
        .map(|m| m.device)
        .collect();
    st.hub.send_to(&recipients, &msg);
    if b.notify {
        crate::push::spawn_message(&st, id, me.account);
    }
    Ok(Json(json!({ "seq": seq })))
}

#[derive(Deserialize)]
pub struct MessagesQuery {
    #[serde(default)]
    after: i64,
    limit: Option<i64>,
}

pub async fn get_messages(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<Uuid>,
    Query(q): Query<MessagesQuery>,
) -> ApiResult<Json<Value>> {
    let me = caller(&st, &headers).await?;
    let allowed: bool = sqlx::query_scalar(
        "SELECT EXISTS (
             SELECT 1
             FROM device_cursors dc
             JOIN devices d ON d.id = dc.device_id AND d.status = 'approved'
             JOIN accounts a ON a.id = d.account_id AND a.suspended_at IS NULL
             JOIN conversation_members m
               ON m.conversation_id = dc.conversation_id AND m.account_id = d.account_id
             WHERE dc.conversation_id = $1
               AND dc.device_id = $2
               AND d.account_id = $3
               AND m.state IN ('joined', 'invited'))",
    )
    .bind(id)
    .bind(me.device)
    .bind(me.account)
    .fetch_one(&st.db)
    .await?;
    if !allowed {
        return Err(ApiError::Forbidden("not a member of this conversation"));
    }
    let rows: Vec<(i64, i16, Vec<u8>)> = sqlx::query_as(
        "SELECT seq, kind, data FROM messages WHERE conversation_id = $1 AND seq > $2 ORDER BY seq LIMIT $3",
    )
    .bind(id)
    .bind(q.after)
    .bind(q.limit.unwrap_or(200).clamp(1, 500))
    .fetch_all(&st.db)
    .await?;
    let list: Vec<Value> = rows
        .into_iter()
        .map(|(seq, kind, data)| json!({ "seq": seq, "kind": kind, "data": B64.encode(data) }))
        .collect();
    Ok(Json(json!({ "messages": list })))
}

#[derive(Deserialize)]
pub struct Ack {
    seq: i64,
}

pub async fn ack(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<Uuid>,
    Json(b): Json<Ack>,
) -> ApiResult<StatusCode> {
    let me = caller(&st, &headers).await?;
    ack_cursor(&st, me.device, id, b.seq).await?;
    Ok(StatusCode::NO_CONTENT)
}

pub async fn ack_cursor(
    st: &AppState,
    device: Uuid,
    conversation: Uuid,
    seq: i64,
) -> ApiResult<()> {
    sqlx::query(
        "UPDATE device_cursors SET last_seq = GREATEST(last_seq, $3)
         WHERE device_id = $1 AND conversation_id = $2
           AND EXISTS (SELECT 1 FROM devices WHERE id = $1 AND status = 'approved')
           AND $3 <= (SELECT last_seq FROM conversations WHERE id = $2)",
    )
    .bind(device)
    .bind(conversation)
    .bind(seq)
    .execute(&st.db)
    .await?;
    Ok(())
}

// ---------- welcomes ----------

pub async fn list_welcomes(
    State(st): State<AppState>,
    headers: HeaderMap,
) -> ApiResult<Json<Value>> {
    let me = caller(&st, &headers).await?;
    let rows: Vec<(i64, Uuid, i64, Vec<u8>)> = sqlx::query_as(
        "SELECT id, conversation_id, join_seq, data FROM welcomes WHERE device_id = $1 ORDER BY id",
    )
    .bind(me.device)
    .fetch_all(&st.db)
    .await?;
    let list: Vec<Value> = rows
        .into_iter()
        .map(|(id, c, join_seq, data)| json!({ "id": id, "conversation_id": c, "join_seq": join_seq, "data": B64.encode(data) }))
        .collect();
    Ok(Json(json!({ "welcomes": list })))
}

pub async fn delete_welcome(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<i64>,
) -> ApiResult<StatusCode> {
    let me = caller(&st, &headers).await?;
    sqlx::query("DELETE FROM welcomes WHERE id = $1 AND device_id = $2")
        .bind(id)
        .bind(me.device)
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}
