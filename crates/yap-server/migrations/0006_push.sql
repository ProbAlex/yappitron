-- Push notifications (docs/PUSH.md). One subscription per device, upserted by the device itself.
-- Everything here is what the server needs to send a ping: the push service address and, for Web
-- Push, the browser's public key and auth secret. The VAPID key pair lives in server_config.

CREATE TABLE push_subscriptions (
    device_id   UUID        PRIMARY KEY REFERENCES devices (id) ON DELETE CASCADE,
    account_id  UUID        NOT NULL REFERENCES accounts (id) ON DELETE CASCADE,
    kind        TEXT        NOT NULL CHECK (kind IN ('web', 'fcm')),
    endpoint    TEXT        NOT NULL,            -- Web Push URL, or the FCM registration token
    p256dh      BYTEA,                           -- Web Push only: the browser's public key (65 bytes)
    auth        BYTEA,                           -- Web Push only: the browser's auth secret (16 bytes)
    show_sender BOOLEAN     NOT NULL DEFAULT false,
    -- Chats this device muted: {conversation id: expiry in ms, or -1 for no end}.
    muted       JSONB       NOT NULL DEFAULT '{}'::jsonb,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (kind = 'fcm' OR (p256dh IS NOT NULL AND auth IS NOT NULL))
);
CREATE INDEX push_subscriptions_account ON push_subscriptions (account_id);
