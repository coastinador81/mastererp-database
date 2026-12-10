-- One Cognito principal belongs to one Uonify account. No account merging,
-- credential changes or tenant permission grants. Existing duplicates abort
-- this migration and must be investigated before retrying.
CREATE UNIQUE INDEX IF NOT EXISTS erp_connections_identity_unique
    ON erp_connections (issuer, cognito_sub);
