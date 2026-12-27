//! Yappitron gateway server.

pub mod account;
pub mod auth;
pub mod avatars;
pub mod blobs;
pub mod calls;
pub mod chat;
pub mod config;
pub mod devices;
pub mod error;
pub mod hub;
pub mod legal;
pub mod limiter;
pub mod mail;
pub mod moderation;
pub mod previews;
pub mod push;
pub mod secrets;
pub mod state;
pub mod ws;

use std::path::Path;
use std::time::Duration;

use axum::Router;
use axum::extract::{DefaultBodyLimit, Request};
use axum::http::{HeaderName, HeaderValue, header};
use axum::middleware::{self, Next};
use axum::response::Response;
use axum::routing::{get, post};

pub use state::AppState;

pub async fn migrate(db: &sqlx::PgPool) -> Result<(), sqlx::migrate::MigrateError> {
    sqlx::migrate!("./migrations").run(db).await
}

pub fn router(state: AppState) -> Router {
    use tower_http::compression::CompressionLayer;

    let legal_routes = Router::new()
        .route("/privacy", get(legal::privacy))
        .route("/terms", get(legal::terms))
        .route("/support", get(legal::support))
        .route("/delete-account", get(legal::delete_account))
        .route("/child-safety", get(legal::child_safety))
        .route(
            "/.well-known/apple-app-site-association",
            get(legal::apple_app_site_association),
        )
        .route("/.well-known/assetlinks.json", get(legal::assetlinks))
        .layer(CompressionLayer::new());

    let csp = web_csp_for_domain(&state.domain);

    // NOTE: no request-logging layer. Nothing about requests is logged.
    let app = Router::new()
        .merge(legal_routes)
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
        .route("/api/v1/logout", post(auth::logout))
        .route("/api/v1/reset/request-code", post(auth::reset_request_code))
        .route("/api/v1/reset/verify-code", post(auth::reset_verify_code))
        .route("/api/v1/reset/start", post(auth::reset_start))
        .route("/api/v1/reset/finish", post(auth::reset_finish))
        .route("/api/v1/me", get(auth::me))
        .route("/api/v1/reports", post(moderation::create_report))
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
            "/api/v1/account/avatar",
            axum::routing::put(avatars::put_avatar)
                .delete(avatars::delete_avatar)
                .layer(DefaultBodyLimit::max(avatars::MAX_AVATAR_BYTES + 1)),
        )
        .route("/api/v1/users/{username}/avatar", get(avatars::get_avatar))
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
        .route(
            "/api/v1/push/voip",
            axum::routing::put(push::put_voip).delete(push::delete_voip),
        )
        .route("/api/v1/push/muted", axum::routing::put(push::put_muted))
        .route("/api/v1/calls/config", get(calls::config))
        .route("/api/v1/conversations/{id}/call", post(calls::start_call))
        .route(
            "/api/v1/conversations/{id}/call/cancel",
            post(calls::cancel_call),
        )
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
        .layer(middleware::from_fn(api_no_store))
        .with_state(state);
    apply_security_headers(app, csp)
}

/// Set `Cache-Control: no-store` on `/api/*` responses unless the handler set an explicit header
/// (for example `blobs::download` sets `private, no-store`).
async fn api_no_store(req: Request, next: Next) -> Response {
    let is_api = req.uri().path().starts_with("/api/");
    let mut resp = next.run(req).await;
    if is_api && !resp.headers().contains_key(header::CACHE_CONTROL) {
        resp.headers_mut()
            .insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    }
    resp
}

fn apply_security_headers(router: Router, csp: HeaderValue) -> Router {
    use tower_http::set_header::SetResponseHeaderLayer;

    let header = |name: &'static str, value: &'static str| {
        SetResponseHeaderLayer::if_not_present(
            HeaderName::from_static(name),
            HeaderValue::from_static(value),
        )
    };
    router
        .layer(SetResponseHeaderLayer::if_not_present(
            header::CONTENT_SECURITY_POLICY,
            csp,
        ))
        .layer(header("x-content-type-options", "nosniff"))
        .layer(header("referrer-policy", "no-referrer"))
        .layer(header("x-frame-options", "DENY"))
        .layer(header(
            "permissions-policy",
            "camera=(self), microphone=(self), display-capture=(self), geolocation=()",
        ))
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
/// WASM core are bundled), so no third-party origin is ever contacted. Includes `wss:` so Safari /
/// WebKit accepts WebSocket upgrades when `serve_web` is used without an explicit domain. Keep in
/// sync with `deploy/home/caddy/Caddyfile`.
pub const WEB_CSP: &str = "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; \
    style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; media-src 'self' blob:; \
    connect-src 'self' blob: wss:; worker-src 'self' blob:; frame-ancestors 'none'; base-uri 'self'; \
    form-action 'self'";

/// Build a domain-scoped Content-Security-Policy pinning WebSocket connections to `wss://{domain}`
/// (plus loopback `ws://{domain}:*` / `wss://{domain}:*` in local development) so Safari/WebKit
/// accepts WebSocket upgrades to `/ws` and `/rtc` without loosening `connect-src`.
pub fn web_csp_for_domain(domain: &str) -> HeaderValue {
    let clean = domain.trim();
    let valid = !clean.is_empty()
        && !clean
            .chars()
            .any(|c| c.is_whitespace() || matches!(c, ';' | '\'' | '"' | '\\' | ','));
    let connect_src = if !valid {
        "connect-src 'self' blob: wss:".to_string()
    } else if clean == "localhost" || clean == "127.0.0.1" {
        format!("connect-src 'self' blob: wss://{clean}:* ws://{clean}:*")
    } else {
        format!("connect-src 'self' blob: wss://{clean}")
    };
    let csp = format!(
        "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; \
         style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; media-src 'self' blob:; \
         {connect_src}; worker-src 'self' blob:; frame-ancestors 'none'; base-uri 'self'; \
         form-action 'self'"
    );
    HeaderValue::from_str(&csp).unwrap_or_else(|_| HeaderValue::from_static(WEB_CSP))
}

/// True when `path`'s filename ends with `.<8+ lowercase hex chars>.(otf|ttf|woff2)`,
/// matching content-hashed fonts generated by `scripts/compress-web.mjs`.
fn is_fingerprinted_font(path: &str) -> bool {
    let filename = path.rsplit('/').next().unwrap_or("");
    let Some(stem) = filename
        .strip_suffix(".otf")
        .or_else(|| filename.strip_suffix(".ttf"))
        .or_else(|| filename.strip_suffix(".woff2"))
    else {
        return false;
    };
    let Some((prefix, hash)) = stem.rsplit_once('.') else {
        return false;
    };
    !prefix.is_empty()
        && hash.len() >= 8
        && hash
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// Smart `Cache-Control` for static web app files:
/// - App entrypoints (`index.html`, `main.dart.js`, `flutter_bootstrap.js`, `yap_boot.js`,
///   `yap_splash.js`, `sw.js`, `version.json`, `manifest.json`, `/yap_wasm/*`,
///   `/e2ee.worker.dart.js`, SPA fallback routes) and unversioned assets (`/canvaskit/*`,
///   unhashed `/assets/*`, `/fonts/*` outside `/fonts/s/`) stay `no-cache` so updates land
///   immediately via cheap 304 revalidation.
/// - Content-addressed font assets (`/fonts/s/*` versioned Noto slices and fingerprinted
///   `/assets/*.<8+hex>.(otf|ttf|woff2)` files) get `public, max-age=31536000, immutable`
///   (unless a missing path fell back to `index.html`).
async fn web_cache_control(req: Request, next: Next) -> Response {
    let path = req.uri().path().to_owned();
    let mut resp = next.run(req).await;
    if !resp.headers().contains_key(header::CACHE_CONTROL) {
        let is_html = resp
            .headers()
            .get(header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .is_some_and(|v| v.contains("text/html"));
        let immutable = !is_html
            && (path.starts_with("/fonts/s/")
                || (path.starts_with("/assets/") && is_fingerprinted_font(&path)));
        let value = if immutable {
            HeaderValue::from_static("public, max-age=31536000, immutable")
        } else {
            HeaderValue::from_static("no-cache")
        };
        resp.headers_mut().insert(header::CACHE_CONTROL, value);
    }
    if resp.headers().contains_key(header::CONTENT_ENCODING)
        && !resp.headers().contains_key(header::VARY)
    {
        resp.headers_mut()
            .insert(header::VARY, HeaderValue::from_static("accept-encoding"));
    }
    resp
}

fn serve_web_with_csp(router: Router, dir: &Path, csp: HeaderValue) -> Router {
    use tower_http::compression::CompressionLayer;
    use tower_http::compression::predicate::{DefaultPredicate, NotForContentType, Predicate};
    use tower_http::services::{ServeDir, ServeFile};

    let serve_files = ServeDir::new(dir)
        .precompressed_br()
        .precompressed_gzip()
        .fallback(
            ServeFile::new(dir.join("index.html"))
                .precompressed_br()
                .precompressed_gzip(),
        );
    let compress = CompressionLayer::new().compress_when(
        DefaultPredicate::new().and(NotForContentType::new("application/octet-stream")),
    );
    // Apply compression ONLY to static web assets (never to authenticated `/api/*` responses,
    // preventing BREACH compression side-channels on API JSON).
    let files = Router::new()
        .fallback_service(serve_files)
        .layer(middleware::from_fn(web_cache_control))
        .layer(compress);
    apply_security_headers(router.fallback_service(files), csp)
}

/// Serve the built web app (with compression, smart caching, and security headers) for any path
/// the API and legal routes do not handle.
pub fn serve_web(router: Router, dir: &Path) -> Router {
    serve_web_with_csp(router, dir, HeaderValue::from_static(WEB_CSP))
}

/// Like `serve_web`, pinning `connect-src` in the Content-Security-Policy to `wss://{domain}`
/// (plus loopback `ws:` in local development).
pub fn serve_web_for_domain(router: Router, dir: &Path, domain: &str) -> Router {
    serve_web_with_csp(router, dir, web_csp_for_domain(domain))
}
