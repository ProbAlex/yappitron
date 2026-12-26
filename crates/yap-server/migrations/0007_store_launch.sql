-- Store launch: account suspension, user moderation reports and developer notification events,
-- and direct APNs VoIP push subscriptions for iOS CallKit. Strictly additive.

ALTER TABLE accounts ADD COLUMN IF NOT EXISTS suspended_at TIMESTAMPTZ;

CREATE TABLE IF NOT EXISTS moderation_reports (
    id                  UUID        PRIMARY KEY,
    reporter_account_id UUID        REFERENCES accounts (id) ON DELETE SET NULL,
    target_account_id   UUID        REFERENCES accounts (id) ON DELETE SET NULL,
    target_username     TEXT,
    conversation_id     UUID,
    message_seq         BIGINT,
    reason              TEXT        NOT NULL,
    details             TEXT        NOT NULL DEFAULT '',
    excerpt             TEXT        NOT NULL DEFAULT '',
    status              TEXT        NOT NULL DEFAULT 'open',
    created_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS moderation_reports_status_idx
    ON moderation_reports (status, created_at);

CREATE TABLE IF NOT EXISTS moderation_events (
    id                UUID        PRIMARY KEY,
    kind              TEXT        NOT NULL,
    actor_account_id  UUID        REFERENCES accounts (id) ON DELETE SET NULL,
    target_account_id UUID        REFERENCES accounts (id) ON DELETE SET NULL,
    target_username   TEXT,
    report_id         UUID        REFERENCES moderation_reports (id) ON DELETE CASCADE,
    created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
    notified_at       TIMESTAMPTZ
);
CREATE UNIQUE INDEX IF NOT EXISTS moderation_events_block_uniq
    ON moderation_events (actor_account_id, target_account_id)
    WHERE kind = 'block' AND actor_account_id IS NOT NULL AND target_account_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS voip_subscriptions (
    device_id   UUID        PRIMARY KEY REFERENCES devices (id) ON DELETE CASCADE,
    account_id  UUID        NOT NULL REFERENCES accounts (id) ON DELETE CASCADE,
    token       TEXT        NOT NULL,
    sandbox     BOOLEAN     NOT NULL DEFAULT FALSE,
    show_sender BOOLEAN     NOT NULL DEFAULT FALSE,
    muted       JSONB       NOT NULL DEFAULT '{}'::jsonb,
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS voip_subscriptions_account_idx
    ON voip_subscriptions (account_id);
