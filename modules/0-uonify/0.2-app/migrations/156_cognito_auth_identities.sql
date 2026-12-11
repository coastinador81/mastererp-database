-- Authentication identity survives logout and technical connection revocation.
-- Never merge accounts by email; existing Cognito bindings retain their owner.
ALTER TABLE users ALTER COLUMN google_subject DROP NOT NULL;
ALTER TABLE sessions ADD COLUMN auth_provider text NOT NULL DEFAULT 'google'
    CHECK (auth_provider IN ('google','email'));
CREATE TABLE auth_identities (
    issuer text NOT NULL,
    subject text NOT NULL,
    user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (issuer, subject),
    UNIQUE (user_id, issuer)
);
INSERT INTO auth_identities(issuer,subject,user_id)
    SELECT issuer,cognito_sub,user_id FROM erp_connections;
