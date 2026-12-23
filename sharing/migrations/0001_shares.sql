-- A spent id must never become a live link again, even after a delayed POST.
-- Revocation/expiry clears every field except the one-way digest of the id.
CREATE TABLE shares (
    id_hash TEXT PRIMARY KEY NOT NULL,
    owner_hash TEXT,
    box TEXT,
    salt TEXT,
    revision INTEGER,
    updated_at INTEGER,
    expires_at INTEGER
) WITHOUT ROWID;

CREATE INDEX expiring_shares ON shares(expires_at) WHERE expires_at > 0;
