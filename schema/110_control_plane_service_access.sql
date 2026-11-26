-- Explicit Uonify control-plane principals. Existing tenant RLS is unchanged:
-- the technical actor must also have an active tenant.owner membership.
CREATE TABLE IF NOT EXISTS plataforma.control_plane_principals (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 actor_user_id uuid NOT NULL UNIQUE REFERENCES plataforma.users(id),
 principal_arn varchar(500) NOT NULL UNIQUE,
 status varchar(20) NOT NULL DEFAULT 'ACTIVE' CHECK(status IN('ACTIVE','REVOKED')),
 created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS plataforma.control_plane_tenant_grants (
 principal_id uuid NOT NULL REFERENCES plataforma.control_plane_principals(id),
 tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id),
 capability varchar(100) NOT NULL CHECK(capability='installation.control'),
 status varchar(20) NOT NULL DEFAULT 'ACTIVE' CHECK(status IN('ACTIVE','REVOKED')),
 created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(principal_id,tenant_id,capability)
);
DROP TRIGGER IF EXISTS control_plane_principals_set_updated_at ON plataforma.control_plane_principals;
CREATE TRIGGER control_plane_principals_set_updated_at BEFORE UPDATE ON plataforma.control_plane_principals
 FOR EACH ROW EXECUTE FUNCTION plataforma.set_updated_at();
DROP TRIGGER IF EXISTS control_plane_tenant_grants_set_updated_at ON plataforma.control_plane_tenant_grants;
CREATE TRIGGER control_plane_tenant_grants_set_updated_at BEFORE UPDATE ON plataforma.control_plane_tenant_grants
 FOR EACH ROW EXECUTE FUNCTION plataforma.set_updated_at();

REVOKE ALL ON plataforma.control_plane_principals,plataforma.control_plane_tenant_grants
 FROM PUBLIC,mastererp_app;
ALTER TABLE plataforma.control_plane_principals ENABLE ROW LEVEL SECURITY;
ALTER TABLE plataforma.control_plane_tenant_grants ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION plataforma.resolve_control_plane_principal(
 p_principal_arn text,p_tenant_id uuid,p_capability text)
RETURNS TABLE(principal_id uuid,actor_user_id uuid)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,plataforma,pg_temp AS $$
 SELECT p.id,p.actor_user_id FROM plataforma.control_plane_principals p
 JOIN plataforma.control_plane_tenant_grants g ON g.principal_id=p.id
 JOIN plataforma.users u ON u.id=p.actor_user_id
 JOIN plataforma.user_tenants ut ON ut.user_id=p.actor_user_id AND ut.tenant_id=g.tenant_id
 JOIN plataforma.roles r ON r.id=ut.role_id
 WHERE p.principal_arn=p_principal_arn AND p.status='ACTIVE' AND u.status='active'
 AND g.tenant_id=p_tenant_id AND g.capability=p_capability AND g.status='ACTIVE'
 AND ut.status='active' AND r.code='tenant.owner'
$$;
REVOKE ALL ON FUNCTION plataforma.resolve_control_plane_principal(text,uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION plataforma.resolve_control_plane_principal(text,uuid,text) TO mastererp_app;
