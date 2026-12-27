-- Direct APNs push subscriptions (alert & background) alongside Web Push and FCM. Strictly additive.

ALTER TABLE push_subscriptions
    ADD COLUMN IF NOT EXISTS sandbox BOOLEAN NOT NULL DEFAULT FALSE;

ALTER TABLE push_subscriptions
    DROP CONSTRAINT IF EXISTS push_subscriptions_kind_check,
    DROP CONSTRAINT IF EXISTS push_subscriptions_check,
    ADD CONSTRAINT push_subscriptions_kind_check CHECK (kind IN ('web', 'fcm', 'apns')),
    ADD CONSTRAINT push_subscriptions_check CHECK (kind <> 'web' OR (p256dh IS NOT NULL AND auth IS NOT NULL));
