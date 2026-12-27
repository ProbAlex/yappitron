-- Encrypted profile pictures (avatars).
--
-- The server stores only opaque ciphertext and a monotonically increasing version number;
-- keys travel inside E2EE payloads, never here.

CREATE TABLE IF NOT EXISTS account_avatars (
    account_id UUID   PRIMARY KEY REFERENCES accounts (id) ON DELETE CASCADE,
    version    BIGINT NOT NULL DEFAULT 1,
    ciphertext BYTEA  NULL
);

CREATE INDEX IF NOT EXISTS idx_conversation_members_account_state
    ON conversation_members (account_id, state);
