ALTER TABLE conversations
  ADD COLUMN IF NOT EXISTS last_commit_seq BIGINT NOT NULL DEFAULT 0;

UPDATE conversations c
SET last_commit_seq = COALESCE(
  (SELECT MAX(m.seq) FROM messages m WHERE m.conversation_id = c.id AND m.kind = 0),
  0
)
WHERE last_commit_seq = 0;
