//! Yappitron gateway server.

pub mod account;
pub mod auth;
pub mod blobs;
pub mod calls;
pub mod chat;
pub mod config;
pub mod devices;
pub mod error;
pub mod hub;
pub mod limiter;
pub mod mail;
pub mod previews;
pub mod push;
pub mod secrets;
pub mod state;
pub mod ws;

use std::time::Duration;

use std::path::Path;

use axum::Router;
use axum::extract::DefaultBodyLimit;
use axum::http::{HeaderName, HeaderValue};
use axum::routing::{get, post};

pub use state::AppState;

pub async fn migrate(db: &sqlx::PgPool) -> Result<(), sqlx::migrate::MigrateError> {
    sqlx::migrate!("./migrations").run(db).await
}

pub fn router(state: AppState) -> Router {
    // NOTE: no request-logging layer. Nothing about requests is logged.
    Router::new()
        .route("/healthz", get(|| async { "ok" }))
        .route(
            "/api/v1/signup/request-code",
            post(auth::signup_request_code),
        )
        .route("/api/v1/signup/verify-code", post(auth::signup_verify_code))
        .route("/api/v1/signup/start", post(auth::signup_start))
        .route("/api/v1/signup/finish", post(auth::signup_finish))
        .route("/api/v1/login/start", post(auth::login_start))
        .route("/api/v1/login/finish", post(auth::login_finish))
        .route("/api/v1/reset/request-code", post(auth::reset_request_code))
        .route("/api/v1/reset/verify-code", post(auth::reset_verify_code))
        .route("/api/v1/reset/start", post(auth::reset_start))
        .route("/api/v1/reset/finish", post(auth::reset_finish))
        .route("/api/v1/me", get(auth::me))
        .route("/api/v1/devices", post(chat::create_device))
        .route("/api/v1/devices/attach", post(chat::attach_device))
        .route("/api/v1/devices", get(devices::list_devices))
        .route("/api/v1/devices/me", get(devices::my_device))
        .route(
            "/api/v1/devices/me/link-request",
            post(devices::link_request),
        )
        .route("/api/v1/devices/me/recover", post(devices::recover))
        .route(
            "/api/v1/devices/me/bundle",
            get(devices::get_bundle).delete(devices::delete_bundle),
        )
        .route("/api/v1/devices/pending", get(devices::pending_devices))
        .route(
            "/api/v1/devices/{id}/key-package",
            post(devices::take_device_key_package),
        )
        .route(
            "/api/v1/devices/{id}/approve",
            post(devices::approve_device),
        )
        .route("/api/v1/devices/{id}/revoke", post(devices::revoke_device))
        .route(
            "/api/v1/conversations/{id}/devices",
            post(devices::add_devices),
        )
        .route(
            "/api/v1/archive/{id}",
            get(devices::get_archive).put(devices::put_archive),
        )
        .route(
            "/api/v1/account/keys",
            get(devices::get_account_keys).put(devices::put_account_keys),
        )
        .route(
            "/api/v1/devices/me/key-packages",
            axum::routing::put(chat::put_key_packages),
        )
        .route(
            "/api/v1/devices/me/key-packages/count",
            get(chat::key_package_count),
        )
        .route(
            "/api/v1/users/{username}/key-packages",
            post(chat::take_key_packages),
        )
        .route("/api/v1/users/{username}", get(chat::lookup_user))
        .route(
            "/api/v1/conversations",
            get(chat::list_conversations).post(chat::create_conversation),
        )
        .route("/api/v1/conversations/{id}/members", post(chat::add_member))
        .route(
            "/api/v1/conversations/{id}/members/{username}/remove",
            post(chat::remove_member),
        )
        .route("/api/v1/conversations/{id}/leave", post(chat::leave))
        .route("/api/v1/conversations/{id}/accept", post(chat::accept))
        .route("/api/v1/conversations/{id}/decline", post(chat::decline))
        .route(
            "/api/v1/conversations/{id}/messages",
            get(chat::get_messages).post(chat::post_message),
        )
        .route("/api/v1/conversations/{id}/ack", post(chat::ack))
        .route("/api/v1/welcomes", get(chat::list_welcomes))
        .route(
            "/api/v1/welcomes/{id}",
            axum::routing::delete(chat::delete_welcome),
        )
        .route(
            "/api/v1/conversations/{id}/blobs",
            axum::routing::put(blobs::upload),
        )
        .route(
            "/api/v1/blobs/{id}",
            get(blobs::download).delete(blobs::delete),
        )
        .route("/api/v1/link-preview", post(previews::link_preview))
        .route(
            "/api/v1/account/privacy",
            get(account::get_privacy).put(account::put_privacy),
        )
        .route("/api/v1/blocks", get(account::list_blocks))
        .route(
            "/api/v1/blocks/{username}",
            axum::routing::put(account::block).delete(account::unblock),
        )
        .route(
            "/api/v1/account/settings",
            get(account::get_settings).put(account::put_settings),
        )
        .route(
            "/api/v1/account",
            axum::routing::delete(account::delete_account),
        )
        .route("/api/v1/conversations/{id}/prune", post(account::prune))
        .route(
            "/api/v1/archive/{id}",
            axum::routing::delete(account::delete_archive),
        )
        .route("/api/v1/push/config", get(push::config))
        .route(
            "/api/v1/push/subscription",
            axum::routing::put(push::put_subscription).delete(push::delete_subscription),
        )
        .route("/api/v1/push/muted", axum::routing::put(push::put_muted))
        .route("/api/v1/calls/config", get(calls::config))
        .route("/api/v1/conversations/{id}/call", post(calls::start_call))
        .route(
            "/api/v1/conversations/{id}/call/active",
            get(calls::active_call),
        )
        // Signalling for the SFU, on this origin. `/rtc/v1` is what the v1 SDK tries first.
        .route("/rtc", get(calls::rtc))
        .route("/rtc/validate", get(calls::rtc_validate))
        .route("/rtc/v1", get(calls::rtc_v1))
        .route("/rtc/v1/validate", get(calls::rtc_v1_validate))
        .route("/ws", get(ws::ws_handler))
        .layer(DefaultBodyLimit::max(256 * 1024))
        .with_state(state)
}

/// Periodically delete expired short-lived rows.
pub async fn sweep_forever(db: sqlx::PgPool) {
    let mut tick = tokio::time::interval(Duration::from_secs(60));
    loop {
        tick.tick().await;
        for table in ["email_codes", "tickets", "login_states", "sessions"] {
            let sql = format!("DELETE FROM {table} WHERE expires_at < now()");
            if sqlx::query(&sql).execute(&db).await.is_err() {
                tracing::warn!(table, "sweep failed");
            }
        }
    }
}

/// Content-Security-Policy for the web app. Everything is self-hosted (CanvasKit, fonts and the
/// WASM core are bundled), so no third-party origin is ever contacted. Keep in sync with
/// `deploy/home/caddy/Caddyfile`.
pub const WEB_CSP: &str = "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; \
    style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; media-src 'self' blob:; connect-src 'self'; \
    worker-src 'self' blob:; frame-ancestors 'none'; base-uri 'self'; form-action 'self'";

/// Serve the built web app (with security headers) for any path the API does not handle.
pub fn serve_web(router: Router, dir: &Path) -> Router {
    use tower_http::services::{ServeDir, ServeFile};
    use tower_http::set_header::SetResponseHeaderLayer;

    // The app files carry a modified date but no version in their names, so without a cache header
    // a browser guesses how long it may reuse them (about a tenth of the file's age) and can keep
    // showing an old build for days after an update. `no-cache` makes it ask on every load; the
    // answer is a cheap 304 when nothing changed. Only the app files get this: the API sets its own.
    let files = Router::new()
        .fallback_service(ServeDir::new(dir).fallback(ServeFile::new(dir.join("index.html"))))
        .layer(SetResponseHeaderLayer::if_not_present(
            HeaderName::from_static("cache-control"),
            HeaderValue::from_static("no-cache"),
        ));
    let header = |name: &'static str, value: &'static str| {
        SetResponseHeaderLayer::if_not_present(
            HeaderName::from_static(name),
            HeaderValue::from_static(value),
        )
    };
    router
        .fallback_service(files)
        .layer(header("content-security-policy", WEB_CSP))
        .layer(header("x-content-type-options", "nosniff"))
        .layer(header("referrer-policy", "no-referrer"))
        .layer(header("x-frame-options", "DENY"))
        .layer(header(
            "permissions-policy",
            "camera=(self), microphone=(self), display-capture=(self), geolocation=()",
        ))
}
