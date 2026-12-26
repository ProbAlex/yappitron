use std::sync::Arc;

use opaque_ke::ServerSetup;
use opaque_ke::rand::rngs::OsRng;
use sqlx::PgPool;
use yap_proto::auth::{YapOpaque, opaque_ke};

use crate::blobs::BlobStore;
use crate::calls::Calls;
use crate::config::DEFAULT_MODERATION_EMAIL;
use crate::hub::Hub;
use crate::limiter::RateLimiter;
use crate::mail::Mailer;
use crate::previews::LinkFetcher;
use crate::push::{Push, PushOptions, load_or_create_vapid};
use crate::secrets::Secrets;

pub type Setup = ServerSetup<YapOpaque>;

#[derive(Clone)]
pub struct AppState {
    pub db: PgPool,
    pub secrets: Arc<Secrets>,
    pub setup: Arc<Setup>,
    pub mailer: Arc<dyn Mailer>,
    pub limiter: Arc<RateLimiter>,
    /// Separate rate limiter for unauthenticated / pre-account auth endpoints so unauthenticated
    /// traffic can never evict authenticated per-account buckets (`recover`, `report`, `delete`).
    pub auth_limiter: Arc<RateLimiter>,
    /// Live connections and the typing relay (in-process; becomes a bus across nodes).
    pub hub: Arc<Hub>,
    /// Public hostname; the OPAQUE server identifier.
    pub domain: Arc<str>,
    /// How many emailed codes one address may request per hour (in-memory counters).
    pub code_limit_per_ip: u32,
    /// Encrypted attachments; `None` turns the feature off.
    pub blobs: Option<Arc<BlobStore>>,
    /// Fetches pages for link previews; `None` turns the feature off.
    pub links: Option<Arc<LinkFetcher>>,
    /// LiveKit calls; `None` (the default) turns them off.
    pub calls: Option<Arc<Calls>>,
    /// Push notifications. Web Push is always on (the VAPID key is made on first start); FCM and
    /// APNs VoIP only when configured. See `with_push`.
    pub push: Arc<Push>,
    /// Operator email notified on new moderation reports and shown on legal/support pages.
    pub moderation_email: Arc<str>,
    /// Apple Developer Team ID for `/.well-known/apple-app-site-association`.
    pub apple_team_id: Option<Arc<str>>,
    /// Android signing certificate SHA-256 fingerprints for `/.well-known/assetlinks.json`.
    pub android_sha256: Arc<[String]>,
}

impl AppState {
    pub async fn new(
        db: PgPool,
        master_secret: &[u8],
        domain: &str,
        mailer: Arc<dyn Mailer>,
    ) -> Result<Self, String> {
        let secrets = Secrets::derive(master_secret);
        let setup = load_or_create_setup(&db, &secrets).await?;
        let vapid = load_or_create_vapid(&db, &secrets).await?;
        Ok(Self {
            db,
            secrets: Arc::new(secrets),
            setup: Arc::new(setup),
            mailer,
            limiter: Arc::new(RateLimiter::default()),
            auth_limiter: Arc::new(RateLimiter::default()),
            hub: Arc::new(Hub::default()),
            domain: domain.into(),
            code_limit_per_ip: 10,
            blobs: None,
            links: None,
            calls: None,
            push: Arc::new(Push::new(Arc::new(vapid), domain, PushOptions::default())),
            moderation_email: DEFAULT_MODERATION_EMAIL.into(),
            apple_team_id: None,
            android_sha256: Arc::from([]),
        })
    }

    /// Development switches, FCM and APNs VoIP for push (see `PushOptions`). Keeps the same VAPID key.
    pub fn with_push(mut self, opts: PushOptions) -> Self {
        let vapid = self.push.vapid();
        self.push = Arc::new(Push::new(vapid, &self.domain, opts));
        self
    }

    /// Turn on encrypted attachments, stored under the store's directory.
    pub fn with_blobs(mut self, store: BlobStore) -> Self {
        self.blobs = Some(Arc::new(store));
        self
    }

    /// Turn on link previews (the gateway fetches pages on the sender's behalf).
    pub fn with_link_previews(mut self, fetcher: LinkFetcher) -> Self {
        self.links = Some(Arc::new(fetcher));
        self
    }

    /// Turn on calls through the LiveKit SFU.
    pub fn with_calls(mut self, calls: Calls) -> Self {
        self.calls = Some(Arc::new(calls));
        self
    }

    /// Override how many emailed codes one address may request per hour (default 10).
    pub fn with_code_limit_per_ip(mut self, limit: u32) -> Self {
        self.code_limit_per_ip = limit;
        self
    }

    /// Set the operator email for moderation alerts and legal/support pages.
    pub fn with_moderation_email(mut self, email: &str) -> Self {
        self.moderation_email = email.into();
        self
    }

    /// Set the Apple Developer Team ID for `/.well-known/apple-app-site-association`.
    pub fn with_apple_team_id(mut self, team_id: Option<&str>) -> Self {
        self.apple_team_id = team_id.map(Into::into);
        self
    }

    /// Set Android signing certificate SHA-256 fingerprints for `/.well-known/assetlinks.json`.
    pub fn with_android_sha256(mut self, fingerprints: Vec<String>) -> Self {
        self.android_sha256 = Arc::from(fingerprints);
        self
    }
}

/// The OPAQUE server setup (OPRF seed + AKE key pair) must be identical across restarts and
/// across gateway nodes, so it is stored sealed under a key derived from the master secret.
async fn load_or_create_setup(db: &PgPool, secrets: &Secrets) -> Result<Setup, String> {
    const KEY: &str = "opaque_setup_v1";
    let fetch = || async {
        sqlx::query_scalar::<_, Vec<u8>>("SELECT value FROM server_config WHERE key = $1")
            .bind(KEY)
            .fetch_optional(db)
            .await
            .map_err(|e| format!("reading server_config: {e}"))
    };

    if fetch().await?.is_none() {
        let fresh = Setup::new(&mut OsRng);
        // ON CONFLICT: two gateways starting at once; the first insert wins.
        sqlx::query(
            "INSERT INTO server_config (key, value) VALUES ($1, $2) ON CONFLICT (key) DO NOTHING",
        )
        .bind(KEY)
        .bind(secrets.seal(&fresh.serialize()))
        .execute(db)
        .await
        .map_err(|e| format!("writing server_config: {e}"))?;
    }
    let sealed = fetch().await?.ok_or("server_config row vanished")?;
    let bytes = secrets
        .open(&sealed)
        .ok_or("cannot open stored OPAQUE setup: wrong YAP_SERVER_SECRET?")?;
    Setup::deserialize(&bytes).map_err(|e| format!("corrupt OPAQUE setup: {e:?}"))
}
