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
/// Active-call lookups one account may make per hour.
const ACTIVE_PER_HOUR: u32 = 600;
const TOKEN_TTL_SECS: u64 = 600;
/// Short-lived token granting only room listing for the single `ListRooms` call.
const LIST_ROOMS_TOKEN_TTL_SECS: u64 = 60;
const CALL_ID_MIN: usize = 16;
const CALL_ID_MAX: usize = 32;
/// Largest WebSocket message or frame relayed in either direction.
const MAX_RELAY_BYTES: usize = 1024 * 1024;
/// Largest validate response the gateway will pass on.
const MAX_VALIDATE_BYTES: usize = 64 * 1024;
/// Largest room-list response accepted from the SFU.
const MAX_LIST_ROOMS_BYTES: usize = 4 * 1024 * 1024;
/// Version prefix of room metadata that maps an SFU room back to one call.
const ROOM_METADATA_VERSION: &str = "v1";
/// Domain separation for the conversation tag in room metadata.
const ROOM_TAG_DOMAIN: &[u8] = b"yappitron call room tag v1";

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

    fn now_secs() -> u64 {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0)
    }

    /// Sign an HS256 JWT with the LiveKit API secret.
    fn sign(&self, payload: Value) -> String {
        let b64 = |v: Value| B64.encode(v.to_string());
        let header = b64(json!({ "alg": "HS256", "typ": "JWT" }));
        let payload = b64(payload);
        let signing_input = format!("{header}.{payload}");
        let mut mac = <HmacSha256 as Mac>::new_from_slice(&self.secret).expect("any key length");
        mac.update(signing_input.as_bytes());
        let sig = B64.encode(mac.finalize().into_bytes());
        format!("{signing_input}.{sig}")
    }

    /// An HS256 LiveKit access token for one room and one identity. `roomConfig` is applied by
    /// the SFU when the first participant creates the room, tagging it with opaque metadata.
    fn token(&self, room: &str, identity: &str, metadata: &str) -> String {
        let now = Self::now_secs();
        self.sign(json!({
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
            "roomConfig": {
                "name": room,
                "metadata": metadata,
            },
        }))
    }

    /// A short-lived token that may only list rooms on the SFU.
    fn list_rooms_token(&self) -> String {
        let now = Self::now_secs();
        self.sign(json!({
            "iss": self.key,
            "sub": "yap-server",
            "nbf": now.saturating_sub(10),
            "exp": now + LIST_ROOMS_TOKEN_TTL_SECS,
            "video": {
                "roomList": true,
            },
        }))
    }

    /// An opaque tag for one conversation: the first 128 bits of HMAC-SHA256 over a fixed domain
    /// prefix plus the conversation UUID bytes, keyed by the LiveKit API secret, as 32 hex chars.
    /// The SFU stores it in room metadata, which lets the gateway recognise a call after a
    /// restart without ever putting the conversation id itself in a room name or metadata.
    fn conversation_tag(&self, conversation: &[u8]) -> String {
        let mut mac = <HmacSha256 as Mac>::new_from_slice(&self.secret).expect("any key length");
        mac.update(ROOM_TAG_DOMAIN);
        mac.update(conversation);
        let digest = mac.finalize().into_bytes();
        const HEX: &[u8; 16] = b"0123456789abcdef";
        let mut out = String::with_capacity(32);
        for b in &digest[..16] {
            out.push(HEX[(b >> 4) as usize] as char);
            out.push(HEX[(b & 0x0f) as usize] as char);
        }
        out
    }

    /// Opaque room metadata for one call: `v1:<conversation_tag>:<call_id>`.
    fn room_metadata(&self, conversation: &[u8], call_id: &str) -> String {
        format!(
            "{ROOM_METADATA_VERSION}:{}:{call_id}",
            self.conversation_tag(conversation)
        )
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
    #[serde(default)]
    video: bool,
}

#[derive(Deserialize)]
struct CancelCall {
    call_id: String,
}

/// Decode a base64url call id of 16 to 32 bytes.
fn decode_call_id(s: &str) -> Option<Vec<u8>> {
    B64.decode(s.as_bytes())
        .ok()
        .filter(|b| (CALL_ID_MIN..=CALL_ID_MAX).contains(&b.len()))
}

/// Whether the account's device is a joined member of the conversation.
async fn joined_member(
    st: &AppState,
    conversation: Uuid,
    account: Uuid,
    device: Uuid,
) -> ApiResult<bool> {
    // The device must be an MLS member of the conversation too: a joined account whose device was
    // never added to the group cannot decrypt the call's keys.
    let member: bool = sqlx::query_scalar(
        "SELECT EXISTS (
             SELECT 1 FROM conversation_members m
             JOIN device_cursors dc ON dc.conversation_id = m.conversation_id AND dc.device_id = $3
             WHERE m.conversation_id = $1 AND m.account_id = $2 AND m.state = 'joined')",
    )
    .bind(conversation)
    .bind(account)
    .bind(device)
    .fetch_one(&st.db)
    .await?;
    Ok(member)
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
    let call_id = decode_call_id(&req.call_id).ok_or(ApiError::BadRequest(
        "call_id must be 16 to 32 bytes, base64url",
    ))?;
    let call_id_text = B64.encode(&call_id);

    if !joined_member(&st, conversation, me.account, me.device).await? {
        return Err(ApiError::Forbidden(
            "only joined members can start or join a call",
        ));
    }

    // Joining a call that is already ringing does not ring the others again.
    if st.push.first_ring(conversation, &call_id) {
        crate::push::spawn_call(
            &st,
            conversation,
            me.account,
            call_id_text.clone(),
            req.video,
        );
    }

    let room = st.secrets.call_room(conversation.as_bytes(), &call_id);
    let metadata = calls.room_metadata(conversation.as_bytes(), &call_id_text);
    let identity = me.device.to_string();
    Ok(axum::Json(json!({
        "token": calls.token(&room, &identity, &metadata),
        "room": room,
        "identity": identity,
        // The SDK appends `/rtc/v1` (or `/rtc`) to this path itself, so the origin root is the
        // base. `/rtc` here would make it request `/rtc/rtc/v1`.
        "url": "/",
    })))
}

/// `POST /api/v1/conversations/{id}/call/cancel`: dismiss a ringing call on offline devices.
pub async fn cancel_call(
    State(st): State<AppState>,
    Path(conversation): Path<Uuid>,
    headers: HeaderMap,
    body: Bytes,
) -> ApiResult<StatusCode> {
    let _calls = st.calls.clone().ok_or_else(disabled)?;
    let me = caller(&st, &headers).await?;
    if !st.limiter.allow(
        &format!("call_cancel:{}", me.account),
        TOKENS_PER_HOUR,
        Duration::from_secs(3600),
    ) {
        return Err(ApiError::TooManyRequests);
    }
    let req: CancelCall =
        serde_json::from_slice(&body).map_err(|_| ApiError::BadRequest("expected {call_id}"))?;
    let call_id = decode_call_id(&req.call_id).ok_or(ApiError::BadRequest(
        "call_id must be 16 to 32 bytes, base64url",
    ))?;
    let call_id_text = B64.encode(&call_id);

    if !joined_member(&st, conversation, me.account, me.device).await? {
        return Err(ApiError::Forbidden("only joined members can cancel a call"));
    }

    crate::push::spawn_call_cancel(&st, conversation, me.account, call_id_text);
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct ListRoomsResponse {
    #[serde(default)]
    rooms: Option<Vec<LiveKitRoom>>,
}

#[derive(Deserialize)]
struct LiveKitRoom {
    #[serde(default)]
    name: String,
    #[serde(default)]
    metadata: String,
    #[serde(default, alias = "numParticipants")]
    num_participants: Value,
    #[serde(default, alias = "creationTime")]
    creation_time: Value,
}

/// A protobuf-JSON integer, which LiveKit may send as a number or a string.
fn json_u64(v: &Value) -> u64 {
    match v {
        Value::Number(n) => n.as_u64().unwrap_or(0),
        Value::String(s) => s.parse().unwrap_or(0),
        _ => 0,
    }
}

/// The call id from our room metadata, if it is for this conversation tag.
fn call_id_from_metadata<'a>(metadata: &'a str, tag: &str) -> Option<&'a str> {
    let mut parts = metadata.split(':');
    if parts.next()? != ROOM_METADATA_VERSION {
        return None;
    }
    if parts.next()? != tag {
        return None;
    }
    let call_id = parts.next()?;
    if parts.next().is_some() {
        return None;
    }
    decode_call_id(call_id)?;
    Some(call_id)
}

/// Among rooms tagged for this conversation, pick the active one. Rooms with no participants are
/// ignored. The room with the most participants wins; ties go to the newest room, then to the
/// lexicographically smallest room name so the choice is deterministic.
fn active_call_id(rooms: &[LiveKitRoom], tag: &str) -> Option<String> {
    let mut best: Option<(u64, u64, &str, &str)> = None;
    for room in rooms {
        let participants = json_u64(&room.num_participants);
        if participants == 0 || room.name.is_empty() {
            continue;
        }
        let Some(call_id) = call_id_from_metadata(&room.metadata, tag) else {
            continue;
        };
        let created = json_u64(&room.creation_time);
        let better = match best {
            None => true,
            Some((best_participants, best_created, best_name, _)) => {
                participants > best_participants
                    || (participants == best_participants
                        && (created > best_created
                            || (created == best_created && room.name.as_str() < best_name)))
            }
        };
        if better {
            best = Some((participants, created, &room.name, call_id));
        }
    }
    best.map(|(_, _, _, call_id)| call_id.to_owned())
}

enum ActiveError {
    Api(ApiError),
    Unavailable,
}

impl From<ApiError> for ActiveError {
    fn from(e: ApiError) -> Self {
        Self::Api(e)
    }
}

async fn list_active_call(calls: &Calls, tag: &str) -> Result<Option<String>, ActiveError> {
    let url = Calls::at(
        &calls.http_base,
        "/twirp/livekit.RoomService/ListRooms",
        None,
    );
    let resp = calls
        .client
        .post(url)
        .header(
            header::AUTHORIZATION,
            format!("Bearer {}", calls.list_rooms_token()),
        )
        .header(header::CONTENT_TYPE, "application/json")
        .body("{}")
        .send()
        .await
        .map_err(|_| ActiveError::Unavailable)?;
    if !resp.status().is_success() {
        return Err(ActiveError::Unavailable);
    }
    let declared = resp
        .headers()
        .get(header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.trim().parse::<u64>().ok());
    if declared.is_some_and(|len| len > MAX_LIST_ROOMS_BYTES as u64) {
        return Err(ActiveError::Unavailable);
    }
    let mut body =
        Vec::with_capacity(declared.unwrap_or(0).min(MAX_LIST_ROOMS_BYTES as u64) as usize);
    let mut stream = resp.bytes_stream();
    while let Some(chunk) = stream.next().await {
        let chunk = chunk.map_err(|_| ActiveError::Unavailable)?;
        if body.len().saturating_add(chunk.len()) > MAX_LIST_ROOMS_BYTES {
            return Err(ActiveError::Unavailable);
        }
        body.extend_from_slice(&chunk);
    }
    let list: ListRoomsResponse =
        serde_json::from_slice(&body).map_err(|_| ActiveError::Unavailable)?;
    Ok(active_call_id(&list.rooms.unwrap_or_default(), tag))
}

async fn find_active_call(
    st: &AppState,
    conversation: Uuid,
    headers: &HeaderMap,
) -> Result<Option<String>, ActiveError> {
    let calls = st.calls.clone().ok_or_else(disabled)?;
    let me = caller(st, headers).await?;
    if !st.limiter.allow(
        &format!("call_active:{}", me.account),
        ACTIVE_PER_HOUR,
        Duration::from_secs(3600),
    ) {
        return Err(ApiError::TooManyRequests.into());
    }
    if !joined_member(st, conversation, me.account, me.device).await? {
        return Err(ApiError::Forbidden("only joined members can see an active call").into());
    }
    let tag = calls.conversation_tag(conversation.as_bytes());
    list_active_call(&calls, &tag).await
}

/// `GET /api/v1/conversations/{id}/call/active`: discover the ongoing call for a conversation
/// from the SFU's tagged rooms, so a client that missed the original ring can join it. Returns
/// `{call_id: null}` only when the SFU answered and has no active room for this conversation.
pub async fn active_call(
    State(st): State<AppState>,
    Path(conversation): Path<Uuid>,
    headers: HeaderMap,
) -> Response {
    match find_active_call(&st, conversation, &headers).await {
        Ok(Some(call_id)) => axum::Json(json!({ "call_id": call_id })).into_response(),
        Ok(None) => axum::Json(json!({ "call_id": null })).into_response(),
        Err(ActiveError::Api(e)) => e.into_response(),
        Err(ActiveError::Unavailable) => (
            StatusCode::BAD_GATEWAY,
            axum::Json(json!({ "error": "calls service unavailable" })),
        )
            .into_response(),
    }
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
    let (upstream, response) = match tokio::time::timeout(
        Duration::from_secs(10),
        connect_async_with_config(request, Some(config), false),
    )
    .await
    {
        Ok(Ok(pair)) => pair,
        Ok(Err(tokio_tungstenite::tungstenite::Error::Http(rejected))) => {
            let status =
                StatusCode::from_u16(rejected.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
            return status.into_response();
        }
        Ok(Err(_)) | Err(_) => return StatusCode::BAD_GATEWAY.into_response(),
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
