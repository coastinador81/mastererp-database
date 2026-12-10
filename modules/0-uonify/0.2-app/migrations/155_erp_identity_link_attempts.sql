-- Short-lived proof ledger for explicit Google -> existing native Cognito linking.
-- No passwords, OAuth codes, ID/access/refresh tokens or permission grants.
CREATE TABLE erp_identity_link_attempts (
    id uuid PRIMARY KEY,
    user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    session_hash text NOT NULL,
    browser_hash text NOT NULL,
    google_subject text NOT NULL,
    google_email text NOT NULL,
    cognito_issuer text NOT NULL,
    expected_cognito_sub text,
    cognito_sub text,
    cognito_username text,
    cognito_email text,
    service text NOT NULL CHECK (service IN ('erp','ecommerce')),
    status text NOT NULL CHECK (status IN
        ('google','native','ready','applying','uncertain','linked','failed','cancelled','expired')),
    state_hash text UNIQUE,
    nonce text,
    verifier_encrypted text,
    google_verified_at timestamptz,
    native_verified_at timestamptz,
    expires_at timestamptz NOT NULL,
    lease_token uuid,
    lease_until timestamptz,
    error_code text,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    CHECK (expires_at > created_at),
    CHECK (status NOT IN ('ready','applying','uncertain','linked') OR
        (google_verified_at IS NOT NULL AND native_verified_at IS NOT NULL
         AND cognito_sub IS NOT NULL AND cognito_username IS NOT NULL))
);
CREATE INDEX erp_identity_link_owner_idx
    ON erp_identity_link_attempts(user_id, created_at DESC);
CREATE UNIQUE INDEX erp_identity_link_active_owner_idx
    ON erp_identity_link_attempts(user_id)
    WHERE status IN ('google','native','ready','applying','uncertain');
CREATE UNIQUE INDEX erp_identity_link_remote_target_idx
    ON erp_identity_link_attempts(cognito_issuer, cognito_sub)
    WHERE status IN ('applying','uncertain');
