//! User-initiated abuse reporting and moderation event recording.
//!
//! Privacy & no-logging notes: Yappitron messages are end-to-end encrypted, so reports are
//! voluntarily submitted by a participant. Nothing about the reporter, target, conversation,
//! or report contents is ever written to logs or sent in plaintext operator alert emails.

use std::time::Duration;

use axum::Json;
use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;
use yap_proto::username;

use crate::auth;
use crate::error::ApiError;
use crate::state::AppState;

type ApiResult<T> = Result<T, ApiError>;

const MAX_REPORTS_PER_HOUR: u32 = 20;
const MAX_DETAILS_CHARS: usize = 2000;
const MAX_EXCERPT_CHARS: usize = 2000;
const MAX_TARGET_USERNAME_CHARS: usize = 64;

const ALLOWED_REASONS: &[&str] = &[
    "harassment",
    "hate",
    "spam",
    "ncii",
    "csae",
    "threats",
    "other",
];

#[derive(Deserialize)]
pub struct CreateReportBody {
    reason: String,
    #[serde(default)]
    target_username: Option<String>,
    #[serde(default)]
    conversation_id: Option<Uuid>,
    #[serde(default)]
    message_seq: Option<i64>,
    #[serde(default)]
    details: String,
    #[serde(default)]
    excerpt: String,
}

/// `POST /api/v1/reports`: file a moderation report and queue an operator alert.
pub async fn create_report(
    State(st): State<AppState>,
    headers: HeaderMap,
    Json(b): Json<CreateReportBody>,
) -> ApiResult<(StatusCode, Json<Value>)> {
    let s = auth::session(&st, &headers).await?;

    let reason = b.reason.as_str();
    if !ALLOWED_REASONS.contains(&reason) {
        return Err(ApiError::BadRequest("invalid report reason"));
    }
    if b.details.chars().count() > MAX_DETAILS_CHARS {
        return Err(ApiError::BadRequest(
            "details must be at most 2000 characters",
        ));
    }
    if b.excerpt.chars().count() > MAX_EXCERPT_CHARS {
        return Err(ApiError::BadRequest(
            "excerpt must be at most 2000 characters",
        ));
    }
    if b.message_seq.is_some_and(|seq| seq < 0) {
        return Err(ApiError::BadRequest("invalid message_seq"));
    }

    let raw_target = b
        .target_username
        .as_deref()
        .map(str::trim)
        .filter(|u| !u.is_empty());
    if raw_target.is_some_and(|u| u.chars().count() > MAX_TARGET_USERNAME_CHARS) {
        return Err(ApiError::BadRequest("invalid target_username"));
    }

    if !st.limiter.allow(
        &format!("report:{}", s.account),
        MAX_REPORTS_PER_HOUR,
        Duration::from_secs(3600),
    ) {
        return Err(ApiError::TooManyRequests);
    }
    let (target_account_id, target_username): (Option<Uuid>, Option<String>) = match raw_target {
        Some(raw) => match username::canonicalize(raw) {
            Ok(canonical) => {
                let id: Option<Uuid> =
                    sqlx::query_scalar("SELECT id FROM accounts WHERE username = $1")
                        .bind(&canonical)
                        .fetch_optional(&st.db)
                        .await?;
                (id, Some(canonical))
            }
            Err(_) => (None, Some(raw.to_string())),
        },
        None => (None, None),
    };

    let report_id = Uuid::new_v4();
    let event_id = Uuid::new_v4();

    let mut tx = st.db.begin().await?;
    sqlx::query(
        "INSERT INTO moderation_reports
             (id, reporter_account_id, target_account_id, target_username,
              conversation_id, message_seq, reason, details, excerpt, status)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, 'open')",
    )
    .bind(report_id)
    .bind(s.account)
    .bind(target_account_id)
    .bind(target_username.as_deref())
    .bind(b.conversation_id)
    .bind(b.message_seq)
    .bind(reason)
    .bind(&b.details)
    .bind(&b.excerpt)
    .execute(&mut *tx)
    .await?;

    sqlx::query(
        "INSERT INTO moderation_events
             (id, kind, actor_account_id, target_account_id, target_username, report_id)
         VALUES ($1, 'report', $2, $3, $4, $5)",
    )
    .bind(event_id)
    .bind(s.account)
    .bind(target_account_id)
    .bind(target_username.as_deref())
    .bind(report_id)
    .execute(&mut *tx)
    .await?;

    tx.commit().await?;

    // Best-effort operator alert. Contains only the report id and reason category — never
    // usernames, conversation ids, or decrypted excerpts over plaintext SMTP.
    let mailer = st.mailer.clone();
    let db = st.db.clone();
    let to = st.moderation_email.to_string();
    let reason_owned = reason.to_string();
    tokio::spawn(async move {
        let subject = format!("Yappitron moderation report ({reason_owned})");
        let body = format!(
            "A new Yappitron moderation report ({report_id}, reason: {reason_owned}) was filed \
             and must be reviewed within 24 hours."
        );
        if mailer.send(&to, &subject, &body).await.is_ok() {
            let _ = sqlx::query("UPDATE moderation_events SET notified_at = now() WHERE id = $1")
                .bind(event_id)
                .execute(&db)
                .await;
        } else {
            tracing::error!("failed to send moderation alert");
        }
    });

    Ok((StatusCode::CREATED, Json(json!({ "id": report_id }))))
}
