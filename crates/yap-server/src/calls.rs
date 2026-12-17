//! Group calls through a self-hosted LiveKit SFU (off unless `YAP_CALLS=on`).
//!
//! The gateway only mints access tokens and relays the SFU's signalling. Media never passes
//! through the gateway: clients encrypt it end to end with keys from their MLS group, and the SFU
//! forwards opaque frames. Nothing here is logged; no URL, token or identity is ever formatted
//! into an error or a log line.
//!
//! Signalling is proxied on the gateway's own origin (`/rtc`, `/rtc/validate`, and the `/rtc/v1`
//! paths the v1 SDK prefers) so the web app's `connect-src 'self'` holds.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use axum::body::Bytes;
use axum::extract::ws::rejection::WebSocketUpgradeRejection;
use axum::extract::ws::{Message as AxMessage, WebSocket};
use axum::extract::{Path, RawQuery, State, WebSocketUpgrade};
use axum::http::{HeaderMap, HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Response};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use futures_util::{SinkExt, StreamExt};
use hmac::{Hmac, Mac};
use serde::Deserialize;
use serde_json::{Value, json};
use sha2::Sha256;
use tokio::net::TcpStream;
use tokio_tungstenite::tungstenite::Message as UpMessage;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::protocol::WebSocketConfig;
use tokio_tungstenite::{MaybeTlsStream, WebSocketStream, connect_async_with_config};
use uuid::Uuid;

use crate::auth;
use crate::chat::caller;
use crate::config::CallsConfig;
use crate::error::ApiError;
use crate::state::AppState;

type HmacSha256 = Hmac<Sha256>;
type ApiResult<T> = Result<T, ApiError>;
type Upstream = WebSocketStream<MaybeTlsStream<TcpStream>>;

/// Participants per room. Enforced by the SFU (`room.max_participants` in its config).
pub const MAX_PARTICIPANTS: u32 = 10;
/// Access tokens one account may request per hour.
const TOKENS_PER_HOUR: u32 = 60;
const TOKEN_TTL_SECS: u64 = 600;
const CALL_ID_MIN: usize = 16;
const CALL_ID_MAX: usize = 32;
/// Largest WebSocket message or frame relayed in either direction.
const MAX_RELAY_BYTES: usize = 1024 * 1024;
/// Largest validate response the gateway will pass on.
const MAX_VALIDATE_BYTES: usize = 64 * 1024;

/// Runtime state for calls: the SFU credentials and where to reach it.
pub struct Calls {
    key: String,
    secret: Vec<u8>,
    /// `http://host:port/` (signalling, validate).
    http_base: url::Url,
    /// `ws://host:port/` (proxied WebSocket).
    ws_base: url::Url,
    client: reqwest::Client,
}

impl Calls {
    pub fn new(cfg: &CallsConfig) -> Self {
        let http_base = cfg.internal.clone();
        let mut ws_base = http_base.clone();
        ws_base
            .set_scheme("ws")
            .expect("http to ws is always a valid scheme change");
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(10))
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .expect("a plain HTTP client always builds");
        Self {
            key: cfg.key.clone(),
            secret: cfg.secret.as_bytes().to_vec(),
            http_base,
            ws_base,
            client,
        }
    }

    /// An HS256 LiveKit access token for one room and one identity.
    fn token(&self, room: &str, identity: &str) -> String {
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0);
        let b64 = |v: Value| B64.encode(v.to_string());
        let header = b64(json!({ "alg": "HS256", "typ": "JWT" }));
        let payload = b64(json!({
            "iss": self.key,
            "sub": identity,
            "nbf": now.saturating_sub(10),
            "exp": now + TOKEN_TTL_SECS,
            "video": {
                "room": room,
                "roomJoin": true,
                "canPublish": true,
                "canSubscribe": true,
                "canPublishData": false,
            },
        }));
        let signing_input = format!("{header}.{payload}");
        let mut mac = <HmacSha256 as Mac>::new_from_slice(&self.secret).expect("any key length");
        mac.update(signing_input.as_bytes());
        let sig = B64.encode(mac.finalize().into_bytes());
        format!("{signing_input}.{sig}")
    }

    /// `base` with the given path and the caller's raw query string.
    fn at(base: &url::Url, path: &str, query: Option<&str>) -> url::Url {
        let mut u = base.clone();
        u.set_path(path);
        u.set_query(query);
        u
    }
}

fn disabled() -> ApiError {
    ApiError::NotFound("calls are disabled")
}

/// `GET /api/v1/calls/config`: whether calls are on, and the room size.
pub async fn config(
    State(st): State<AppState>,
    headers: HeaderMap,
) -> ApiResult<axum::Json<Value>> {
    auth::session(&st, &headers).await?;
    Ok(axum::Json(json!({
        "enabled": st.calls.is_some(),
        "max_participants": MAX_PARTICIPANTS,
    })))
}

#[derive(Deserialize)]
struct StartCall {
    call_id: String,
}

/// `POST /api/v1/conversations/{id}/call`: a join token for one call. Every member who joins
/// with the same `call_id` lands in the same room.
pub async fn start_call(
    State(st): State<AppState>,
    Path(conversation): Path<Uuid>,
    headers: HeaderMap,
    body: Bytes,
) -> ApiResult<axum::Json<Value>> {
    let calls = st.calls.clone().ok_or_else(disabled)?;
    let me = caller(&st, &headers).await?;
    if !st.limiter.allow(
        &format!("call:{}", me.account),
        TOKENS_PER_HOUR,
        Duration::from_secs(3600),
    ) {
        return Err(ApiError::TooManyRequests);
    }
    let req: StartCall =
        serde_json::from_slice(&body).map_err(|_| ApiError::BadRequest("expected {call_id}"))?;
    let call_id = B64
        .decode(req.call_id.as_bytes())
        .ok()
        .filter(|b| (CALL_ID_MIN..=CALL_ID_MAX).contains(&b.len()))
        .ok_or(ApiError::BadRequest(
            "call_id must be 16 to 32 bytes, base64url",
        ))?;

    // The device must be an MLS member of the conversation too: a joined account whose device was
    // never added to the group cannot decrypt the call's keys.
    let member: bool = sqlx::query_scalar(
        "SELECT EXISTS (
             SELECT 1 FROM conversation_members m
             JOIN device_cursors dc ON dc.conversation_id = m.conversation_id AND dc.device_id = $3
             WHERE m.conversation_id = $1 AND m.account_id = $2 AND m.state = 'joined')",
    )
    .bind(conversation)
    .bind(me.account)
    .bind(me.device)
    .fetch_one(&st.db)
    .await?;
    if !member {
        return Err(ApiError::Forbidden(
            "only joined members can start or join a call",
        ));
    }

    // Joining a call that is already ringing does not ring the others again.
    if st.push.first_ring(conversation, &call_id) {
        crate::push::spawn_call(&st, conversation, me.account);
    }

    let room = st.secrets.call_room(conversation.as_bytes(), &call_id);
    let identity = me.device.to_string();
    Ok(axum::Json(json!({
        "token": calls.token(&room, &identity),
        "room": room,
        "identity": identity,
        // The SDK appends `/rtc/v1` (or `/rtc`) to this path itself, so the origin root is the
        // base. `/rtc` here would make it request `/rtc/rtc/v1`.
        "url": "/",
    })))
}

/// `GET /rtc` and `/rtc/v1`: the SFU's WebSocket signalling, relayed to the same path upstream.
pub async fn rtc(
    state: State<AppState>,
    query: RawQuery,
    headers: HeaderMap,
    ws: Result<WebSocketUpgrade, WebSocketUpgradeRejection>,
) -> Response {
    relay_ws(state, "/rtc", query, headers, ws).await
}

pub async fn rtc_v1(
    state: State<AppState>,
    query: RawQuery,
    headers: HeaderMap,
    ws: Result<WebSocketUpgrade, WebSocketUpgradeRejection>,
) -> Response {
    relay_ws(state, "/rtc/v1", query, headers, ws).await
}

/// `GET /rtc/validate` and `/rtc/v1/validate`: the SDK's pre-connect check, forwarded as is.
pub async fn rtc_validate(state: State<AppState>, query: RawQuery, headers: HeaderMap) -> Response {
    validate(state, "/rtc/validate", query, headers).await
}

pub async fn rtc_v1_validate(
    state: State<AppState>,
    query: RawQuery,
    headers: HeaderMap,
) -> Response {
    validate(state, "/rtc/v1/validate", query, headers).await
}

async fn relay_ws(
    State(st): State<AppState>,
    path: &'static str,
    RawQuery(query): RawQuery,
    headers: HeaderMap,
    ws: Result<WebSocketUpgrade, WebSocketUpgradeRejection>,
) -> Response {
    let Some(calls) = st.calls.clone() else {
        return disabled().into_response();
    };
    let ws = match ws {
        Ok(ws) => ws,
        Err(rejection) => return rejection.into_response(),
    };
    // Connect upstream first: the browser's upgrade is only answered once the SFU has accepted,
    // so an invalid token is reported with the SFU's own status instead of a socket that closes.
    let url = Calls::at(&calls.ws_base, path, query.as_deref());
    let Ok(mut request) = url.as_str().into_client_request() else {
        return StatusCode::BAD_GATEWAY.into_response();
    };
    // Native clients send the token as `Authorization: Bearer`; web clients put it in the query.
    // Both are forwarded unchanged and only ever sent to the SFU.
    for name in [header::SEC_WEBSOCKET_PROTOCOL, header::AUTHORIZATION] {
        if let Some(value) = headers.get(&name) {
            request.headers_mut().insert(name, value.clone());
        }
    }
    let config = WebSocketConfig::default()
        .max_message_size(Some(MAX_RELAY_BYTES))
        .max_frame_size(Some(MAX_RELAY_BYTES));
    let (upstream, response) = match connect_async_with_config(request, Some(config), false).await {
        Ok(pair) => pair,
        Err(tokio_tungstenite::tungstenite::Error::Http(rejected)) => {
            let status =
                StatusCode::from_u16(rejected.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
            return status.into_response();
        }
        Err(_) => return StatusCode::BAD_GATEWAY.into_response(),
    };
    let mut ws = ws
        .max_message_size(MAX_RELAY_BYTES)
        .max_frame_size(MAX_RELAY_BYTES);
    // Browsers drop the socket if the protocol they asked for is not echoed back.
    if let Some(chosen) = response
        .headers()
        .get(header::SEC_WEBSOCKET_PROTOCOL)
        .and_then(|v| v.to_str().ok())
    {
        ws = ws.protocols([chosen.to_owned()]);
    }
    ws.on_upgrade(move |socket| pump(socket, upstream))
}

/// Copy messages both ways until either side closes or fails. Ping and pong are answered by
/// each socket itself, so they are not relayed.
async fn pump(mut client: WebSocket, mut upstream: Upstream) {
    loop {
        tokio::select! {
            incoming = client.recv() => match incoming {
                Some(Ok(AxMessage::Text(text))) => {
                    if upstream.send(UpMessage::Text(text.as_str().into())).await.is_err() { break; }
                }
                Some(Ok(AxMessage::Binary(bytes))) => {
                    if upstream.send(UpMessage::Binary(bytes)).await.is_err() { break; }
                }
                Some(Ok(AxMessage::Close(_))) | Some(Err(_)) | None => break,
                Some(Ok(_)) => {}
            },
            incoming = upstream.next() => match incoming {
                Some(Ok(UpMessage::Text(text))) => {
                    if client.send(AxMessage::Text(text.as_str().into())).await.is_err() { break; }
                }
                Some(Ok(UpMessage::Binary(bytes))) => {
                    if client.send(AxMessage::Binary(bytes)).await.is_err() { break; }
                }
                Some(Ok(UpMessage::Close(_))) | Some(Err(_)) | None => break,
                Some(Ok(_)) => {}
            },
        }
    }
    let _ = upstream.close(None).await;
    let _ = client.send(AxMessage::Close(None)).await;
}

async fn validate(
    State(st): State<AppState>,
    path: &'static str,
    RawQuery(query): RawQuery,
    headers: HeaderMap,
) -> Response {
    let Some(calls) = st.calls.clone() else {
        return disabled().into_response();
    };
    let url = Calls::at(&calls.http_base, path, query.as_deref());
    let mut request = calls.client.get(url);
    if let Some(auth) = headers.get(header::AUTHORIZATION) {
        request = request.header(header::AUTHORIZATION, auth.clone());
    }
    let Ok(resp) = request.send().await else {
        return StatusCode::BAD_GATEWAY.into_response();
    };
    let status = StatusCode::from_u16(resp.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
    let content_type: Option<HeaderValue> = resp.headers().get(header::CONTENT_TYPE).cloned();
    let Ok(body) = resp.bytes().await else {
        return StatusCode::BAD_GATEWAY.into_response();
    };
    if body.len() > MAX_VALIDATE_BYTES {
        return StatusCode::BAD_GATEWAY.into_response();
    }
    let mut out = (status, body).into_response();
    if let Some(ct) = content_type {
        out.headers_mut().insert(header::CONTENT_TYPE, ct);
    }
    out
}
