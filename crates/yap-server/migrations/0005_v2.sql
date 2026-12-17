-- v2: groups, privacy policy, blocks, synced settings. Everything here is additive: existing rows
-- keep working and old clients keep their request shapes (see docs/V2_PLAN.md).

-- Who may start a chat with this account / add it to a group. 'nobody' means new requests and
-- invitations are refused (people already in a conversation with the account are unaffected).
ALTER TABLE accounts
    ADD COLUMN allow_requests TEXT NOT NULL DEFAULT 'everyone' CHECK (allow_requests IN ('everyone', 'nobody')),
    ADD COLUMN allow_groups   TEXT NOT NULL DEFAULT 'everyone' CHECK (allow_groups IN ('everyone', 'nobody'));

-- A conversation is a 1:1 chat or a group (up to 10 accounts). The group's name and picture live
-- inside the end-to-end encrypted messages, never here. creator_id is who may remove other
-- members (NULL for old 1:1 chats, where it does not matter).
ALTER TABLE conversations
    ADD COLUMN kind       TEXT NOT NULL DEFAULT 'dm' CHECK (kind IN ('dm', 'group')),
    ADD COLUMN creator_id UUID REFERENCES accounts (id) ON DELETE SET NULL;

-- 'left' and 'removed' are people no longer in the group. Their devices stay in the MLS tree
-- until a remaining member commits a Remove; the server stops delivering to them right away.
ALTER TABLE conversation_members DROP CONSTRAINT IF EXISTS conversation_members_state_check;
ALTER TABLE conversation_members
    ADD CONSTRAINT conversation_members_state_check
    CHECK (state IN ('joined', 'invited', 'declined', 'left', 'removed'));

-- An account that blocked another cannot be messaged or added to groups by it.
CREATE TABLE blocks (
    account_id UUID NOT NULL REFERENCES accounts (id) ON DELETE CASCADE,
    blocked_id UUID NOT NULL REFERENCES accounts (id) ON DELETE CASCADE,
    PRIMARY KEY (account_id, blocked_id),
    CHECK (account_id <> blocked_id)
);
CREATE INDEX blocks_blocked ON blocks (blocked_id);

-- The person's settings, sealed under their history key (the server cannot read them). One row
-- per account; `version` increases on every write so two devices cannot overwrite each other.
CREATE TABLE account_settings (
    account_id UUID   PRIMARY KEY REFERENCES accounts (id) ON DELETE CASCADE,
    version    BIGINT NOT NULL,
    data       BYTEA  NOT NULL
);
