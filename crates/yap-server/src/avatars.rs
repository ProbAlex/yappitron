//! Encrypted profile pictures (avatars).
//!
//! Clients encrypt avatar image bytes under a key shared only inside E2EE payloads and upload
//! only the opaque ciphertext here. The server never sees plaintext, records no timestamps or
//! filenames, and never logs request details.

use std::time::Duration;

use axum::Json;
use axum::body::{Body, Bytes};
use axum::extract::{Path, State};
use axum::http::{HeaderMap, HeaderName, HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Response};
use serde_json::{Value, json};
use yap_proto::username;

use crate::chat;
use crate::error::ApiError;
use crate::state::AppState;

type ApiResult<T> = Result<T, ApiError>;

/// Minimum size of a sealed avatar payload (9-byte header + 16-byte auth tag).
pub const MIN_AVATAR_BYTES: usize = 9 + 16;
/// Maximum size of a sealed avatar payload (256 KiB).
pub const MAX_AVATAR_BYTES: usize = 256 * 1024;

const X_AVATAR_VERSION: HeaderName = HeaderName::from_static("x-avatar-version");
const X_CONTENT_TYPE_OPTIONS: HeaderName = HeaderName::from_static("x-content-type-options");

fn limit(st: &AppState, key: String, max: u32, window: Duration) -> ApiResult<()> {
    if st.limiter.allow(&key, max, window) {
        Ok(())
    } else {
        Err(ApiError::TooManyRequests)
    }
}

fn if_none_match_matches(headers: &HeaderMap, etag: &str) -> bool {
    headers.get_all(header::IF_NONE_MATCH).iter().any(|val| {
        let Ok(s) = val.to_str() else {
            return false;
        };
        s.split(',').any(|raw| {
            let tag = raw.trim();
            tag == "*" || tag == etag || tag.strip_prefix("W/") == Some(etag)
        })
    })
}

/// `PUT /api/v1/account/avatar`: upload or replace the caller's encrypted avatar.
pub async fn put_avatar(
    State(st): State<AppState>,
    headers: HeaderMap,
    body: Bytes,
) -> ApiResult<Json<Value>> {
    let me = chat::caller(&st, &headers).await?;
    limit(
        &st,
        format!("avatar-put:{}", me.account),
        20,
        Duration::from_secs(3600),
    )?;
    if body.len() < MIN_AVATAR_BYTES {
        return Err(ApiError::BadRequest("avatar payload too small"));
    }
    if body.len() > MAX_AVATAR_BYTES {
        return Err(ApiError::TooLarge("avatar payload too large"));
    }

    let mut tx = st.db.begin().await?;
    let exists: Option<i32> = sqlx::query_scalar("SELECT 1 FROM accounts WHERE id = $1 FOR UPDATE")
        .bind(me.account)
        .fetch_optional(&mut *tx)
        .await?;
    if exists.is_none() {
        return Err(ApiError::Unauthorized);
    }

    let version: i64 = sqlx::query_scalar(
        "INSERT INTO account_avatars (account_id, version, ciphertext)
         VALUES ($1, 1, $2)
         ON CONFLICT (account_id) DO UPDATE
             SET version = account_avatars.version + 1,
                 ciphertext = EXCLUDED.ciphertext
         RETURNING version",
    )
    .bind(me.account)
    .bind(body.as_ref())
    .fetch_one(&mut *tx)
    .await?;
    tx.commit().await?;

    Ok(Json(json!({ "version": version })))
}

/// `DELETE /api/v1/account/avatar`: clear the caller's avatar while preserving monotonic version.
pub async fn delete_avatar(
    State(st): State<AppState>,
    headers: HeaderMap,
) -> ApiResult<Json<Value>> {
    let me = chat::caller(&st, &headers).await?;
    limit(
        &st,
        format!("avatar-put:{}", me.account),
        20,
        Duration::from_secs(3600),
    )?;

    let mut tx = st.db.begin().await?;
    let exists: Option<i32> = sqlx::query_scalar("SELECT 1 FROM accounts WHERE id = $1 FOR UPDATE")
        .bind(me.account)
        .fetch_optional(&mut *tx)
        .await?;
    if exists.is_none() {
        return Err(ApiError::Unauthorized);
    }

    let row: Option<(i64, bool)> = sqlx::query_as(
        "SELECT version, ciphertext IS NOT NULL FROM account_avatars WHERE account_id = $1",
    )
    .bind(me.account)
    .fetch_optional(&mut *tx)
    .await?;

    let version = match row {
        None => 0,
        Some((existing_version, false)) => existing_version,
        Some((_, true)) => {
            sqlx::query_scalar(
                "UPDATE account_avatars
                 SET version = version + 1, ciphertext = NULL
                 WHERE account_id = $1
                 RETURNING version",
            )
            .bind(me.account)
            .fetch_one(&mut *tx)
            .await?
        }
    };
    tx.commit().await?;

    Ok(Json(json!({ "version": version })))
}

/// `GET /api/v1/users/{username}/avatar`: fetch an encrypted avatar if the caller is the owner
/// or shares an active (`joined`) conversation with no two-way block.
pub async fn get_avatar(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(raw_username): Path<String>,
) -> ApiResult<Response> {
    let me = chat::caller(&st, &headers).await?;
    limit(
        &st,
        format!("avatar-get:{}", me.account),
        300,
        Duration::from_secs(600),
    )?;

    let canonical =
        username::canonicalize(&raw_username).map_err(|_| ApiError::NotFound("no avatar"))?;

    let row: Option<(i64, Option<Vec<u8>>)> = sqlx::query_as(
        "SELECT av.version, av.ciphertext
         FROM accounts a
         JOIN account_avatars av ON av.account_id = a.id
         WHERE a.username = $1
           AND av.ciphertext IS NOT NULL
           AND (
               a.id = $2
               OR (
                   EXISTS (
                       SELECT 1
                       FROM conversation_members m1
                       JOIN conversation_members m2
                         ON m2.conversation_id = m1.conversation_id
                       WHERE m1.account_id = $2
                         AND m1.state = 'joined'
                         AND m2.account_id = a.id
                         AND m2.state = 'joined'
                   )
                   AND NOT EXISTS (
                       SELECT 1
                       FROM blocks b
                       WHERE (b.account_id = $2 AND b.blocked_id = a.id)
                          OR (b.account_id = a.id AND b.blocked_id = $2)
                   )
               )
           )",
    )
    .bind(&canonical)
    .bind(me.account)
    .fetch_optional(&st.db)
    .await?;

    let Some((version, Some(ciphertext))) = row else {
        return Err(ApiError::NotFound("no avatar"));
    };

    let etag = format!("\"v{version}\"");
    let etag_val = HeaderValue::from_str(&etag).map_err(|_| ApiError::Internal("avatar header"))?;
    let version_val = HeaderValue::from(version);

    if if_none_match_matches(&headers, &etag) {
        let mut resp = StatusCode::NOT_MODIFIED.into_response();
        let h = resp.headers_mut();
        h.insert(header::ETAG, etag_val);
        h.insert(X_AVATAR_VERSION, version_val);
        h.insert(
            header::CACHE_CONTROL,
            HeaderValue::from_static("private, no-cache"),
        );
        h.insert(header::VARY, HeaderValue::from_static("Authorization"));
        return Ok(resp);
    }

    let len = ciphertext.len();
    let mut resp = Body::from(ciphertext).into_response();
    *resp.status_mut() = StatusCode::OK;
    let h = resp.headers_mut();
    h.insert(
        header::CONTENT_TYPE,
        HeaderValue::from_static("application/octet-stream"),
    );
    h.insert(header::CONTENT_LENGTH, HeaderValue::from(len));
    h.insert(header::ETAG, etag_val);
    h.insert(X_AVATAR_VERSION, version_val);
    h.insert(
        header::CACHE_CONTROL,
        HeaderValue::from_static("private, no-cache"),
    );
    h.insert(header::VARY, HeaderValue::from_static("Authorization"));
    h.insert(X_CONTENT_TYPE_OPTIONS, HeaderValue::from_static("nosniff"));
    Ok(resp)
}
