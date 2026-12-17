//! Configuration from environment variables (see `.env.example`).

use std::net::SocketAddr;

#[derive(Clone)]
pub struct SmtpConfig {
    pub host: String,
    pub port: u16,
    pub user: String,
    pub password: String,
    pub from: String,
}

/// Calls through a self-hosted LiveKit SFU (`YAP_CALLS=on`).
#[derive(Clone)]
pub struct CallsConfig {
    /// LiveKit API key id (`YAP_LIVEKIT_KEY`), the `iss` of every access token.
    pub key: String,
    /// LiveKit API secret (`YAP_LIVEKIT_SECRET`), signs the access tokens.
    pub secret: String,
    /// Where the gateway reaches the SFU's signalling port (`YAP_LIVEKIT_INTERNAL`), plain http
    /// on a private network. Clients never use this address: the gateway proxies it at `/rtc`.
    pub internal: url::Url,
}

#[derive(Clone)]
pub struct Config {
    pub bind: SocketAddr,
    pub database_url: String,
    /// Public hostname, bound into OPAQUE as the server identifier.
    pub domain: String,
    /// Master secret (decoded). All server-side keys are derived from it.
    pub secret: Vec<u8>,
    /// Real outbound email. Required unless `dev_mail_file` is set.
    pub smtp: Option<SmtpConfig>,
    /// DEVELOPMENT ONLY: append outgoing emails to this file instead of sending them, so tests
    /// and local runs can read verification codes. Never set this in production: it writes
    /// recipient addresses and codes to disk.
    pub dev_mail_file: Option<std::path::PathBuf>,
    /// Emailed codes one client address may request per hour (`YAP_CODE_LIMIT_PER_IP`, default 10).
    pub code_limit_per_ip: u32,
    /// If set, the gateway also serves the built Flutter web app from this directory. Production
    /// uses Caddy for that; this is for local development and end-to-end tests.
    pub web_dir: Option<std::path::PathBuf>,
    /// Where encrypted attachments are stored (`YAP_BLOB_DIR`); unset turns attachments off.
    pub blob_dir: Option<std::path::PathBuf>,
    /// Largest attachment in bytes (`YAP_MAX_BLOB_MB`, default 100).
    pub max_blob_bytes: u64,
    /// Attachment storage per account in bytes (`YAP_BLOB_QUOTA_GB`, default 20).
    pub blob_quota_bytes: u64,
    /// Whether the gateway may fetch pages for link previews (`YAP_LINK_PREVIEWS=off` disables).
    pub link_previews: bool,
    /// DEVELOPMENT ONLY (`YAP_DEV_LINK_PREVIEW_PRIVATE=1`): let link previews reach private and
    /// local addresses, so tests can use a local web server. In production this would let any
    /// user make the server fetch pages from your internal network. Never set it there.
    pub dev_link_private: bool,
    /// Group calls via LiveKit (`YAP_CALLS=on`); `None` (the default) turns them off.
    pub calls: Option<CallsConfig>,
    /// Native push through Firebase (`YAP_FCM_PROJECT_ID` and `YAP_FCM_SERVICE_ACCOUNT_FILE`,
    /// both or neither). `None` (the default) turns it off.
    pub fcm: Option<FcmConfig>,
    /// DEVELOPMENT ONLY (`YAP_DEV_PUSH_ALLOW_HTTP=1`): push endpoints may be plain http and private
    /// addresses, so tests can run a fake push service. Never set it in production.
    pub dev_push_allow_http: bool,
}

/// Firebase Cloud Messaging (HTTP v1) for the native apps. See docs/PUSH.md.
#[derive(Clone)]
pub struct FcmConfig {
    pub project_id: String,
    /// The service account JSON (read-only mount in the container).
    pub service_account_file: std::path::PathBuf,
}

fn var(name: &str) -> Result<String, String> {
    std::env::var(name).map_err(|_| format!("missing environment variable {name}"))
}

/// A whole number of megabytes from the environment, as bytes.
fn mb(name: &str, default: u64) -> u64 {
    std::env::var(name)
        .ok()
        .and_then(|v| v.parse::<u64>().ok())
        .unwrap_or(default)
        * 1024
        * 1024
}

fn calls_from_env() -> Result<CallsConfig, String> {
    let key = var("YAP_LIVEKIT_KEY")?;
    if key.is_empty()
        || key.len() > 64
        || !key
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
    {
        return Err("YAP_LIVEKIT_KEY must be 1-64 letters, digits, '-' or '_'".into());
    }
    let secret = var("YAP_LIVEKIT_SECRET")?;
    if secret.len() < 32 {
        return Err("YAP_LIVEKIT_SECRET must be at least 32 characters".into());
    }
    let internal = url::Url::parse(&var("YAP_LIVEKIT_INTERNAL")?).map_err(|_| {
        "YAP_LIVEKIT_INTERNAL must be a URL such as http://livekit:7880".to_string()
    })?;
    // Plain http only: the gateway's upstream WebSocket has no TLS. The SFU sits on a private network.
    if internal.scheme() != "http" || internal.host().is_none() || internal.query().is_some() {
        return Err("YAP_LIVEKIT_INTERNAL must be http://host:port with no query".into());
    }
    Ok(CallsConfig {
        key,
        secret,
        internal,
    })
}

impl Config {
    pub fn from_env() -> Result<Self, String> {
        use base64::Engine as _;
        let secret = base64::engine::general_purpose::STANDARD
            .decode(var("YAP_SERVER_SECRET")?.trim())
            .map_err(|_| "YAP_SERVER_SECRET must be base64".to_string())?;
        if secret.len() < 32 {
            return Err("YAP_SERVER_SECRET must decode to at least 32 bytes".into());
        }
        let dev_mail_file: Option<std::path::PathBuf> =
            std::env::var("YAP_DEV_MAIL_FILE").ok().map(Into::into);
        let smtp = match std::env::var("SMTP_HOST") {
            Ok(host) => Some(SmtpConfig {
                host,
                port: var("SMTP_PORT")?
                    .parse()
                    .map_err(|_| "SMTP_PORT must be a number".to_string())?,
                user: var("SMTP_USER")?,
                password: var("SMTP_PASSWORD")?,
                from: var("SMTP_FROM")?,
            }),
            Err(_) => None,
        };
        if smtp.is_none() && dev_mail_file.is_none() {
            return Err("set SMTP_HOST (and the other SMTP_* variables) to send email".into());
        }
        let calls = match std::env::var("YAP_CALLS").as_deref() {
            Err(_) | Ok("off") => None,
            Ok("on") => Some(calls_from_env()?),
            Ok(_) => return Err("YAP_CALLS must be on or off".into()),
        };
        let fcm = match (
            std::env::var("YAP_FCM_PROJECT_ID"),
            std::env::var("YAP_FCM_SERVICE_ACCOUNT_FILE"),
        ) {
            (Err(_), Err(_)) => None,
            (Ok(project_id), Ok(file)) if !project_id.is_empty() && !file.is_empty() => {
                Some(FcmConfig {
                    project_id,
                    service_account_file: file.into(),
                })
            }
            _ => {
                return Err(
                    "set both YAP_FCM_PROJECT_ID and YAP_FCM_SERVICE_ACCOUNT_FILE, or neither"
                        .into(),
                );
            }
        };
        Ok(Self {
            calls,
            fcm,
            dev_push_allow_http: std::env::var("YAP_DEV_PUSH_ALLOW_HTTP").is_ok_and(|v| v == "1"),
            bind: var("YAP_BIND")?
                .parse()
                .map_err(|_| "YAP_BIND must look like 0.0.0.0:8080".to_string())?,
            database_url: var("DATABASE_URL")?,
            domain: var("YAP_DOMAIN")?,
            secret,
            smtp,
            dev_mail_file,
            code_limit_per_ip: std::env::var("YAP_CODE_LIMIT_PER_IP")
                .ok()
                .and_then(|v| v.parse().ok())
                .unwrap_or(10),
            web_dir: std::env::var("YAP_WEB_DIR").ok().map(Into::into),
            blob_dir: std::env::var("YAP_BLOB_DIR").ok().map(Into::into),
            max_blob_bytes: mb("YAP_MAX_BLOB_MB", 100),
            blob_quota_bytes: mb("YAP_BLOB_QUOTA_GB", 20) * 1024,
            dev_link_private: std::env::var("YAP_DEV_LINK_PREVIEW_PRIVATE").is_ok_and(|v| v == "1"),
            link_previews: !matches!(
                std::env::var("YAP_LINK_PREVIEWS").as_deref(),
                Ok("off" | "0" | "false")
            ),
        })
    }
}
