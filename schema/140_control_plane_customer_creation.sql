-- Global customer creation is separate from tenant-scoped installation control.
-- No browser identity or email grants this capability.
CREATE TABLE IF NOT EXISTS plataforma.control_plane_global_grants (
 principal_id uuid NOT NULL REFERENCES plataforma.control_plane_principals(id),
 capability varchar(100) NOT NULL CHECK(capability='customer.create'),
 status varchar(20) NOT NULL DEFAULT 'ACTIVE' CHECK(status IN('ACTIVE','REVOKED')),
 created_at timestamptz NOT NULL DEFAULT now(),updated_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(principal_id,capability)
);
ALTER TABLE plataforma.control_plane_global_grants ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON plataforma.control_plane_global_grants FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION plataforma.resolve_global_control_plane_principal(
 p_principal_arn text,p_capability text)
RETURNS TABLE(principal_id uuid,actor_user_id uuid)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,plataforma,pg_temp AS $$
 SELECT p.id,p.actor_user_id FROM plataforma.control_plane_principals p
 JOIN plataforma.control_plane_global_grants g ON g.principal_id=p.id
 JOIN plataforma.users u ON u.id=p.actor_user_id
 WHERE p.principal_arn=p_principal_arn AND p.status='ACTIVE' AND u.status='active'
 AND g.capability=p_capability AND g.status='ACTIVE'
$$;
REVOKE ALL ON FUNCTION plataforma.resolve_global_control_plane_principal(text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION plataforma.resolve_global_control_plane_principal(text,text) TO mastererp_app;

CREATE OR REPLACE FUNCTION plataforma.grant_new_tenant_control(
 p_principal uuid,p_tenant uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,plataforma,pg_temp AS $$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM plataforma.control_plane_global_grants
  WHERE principal_id=p_principal AND capability='customer.create' AND status='ACTIVE')
 OR NOT EXISTS(SELECT 1 FROM plataforma.user_tenants
  WHERE tenant_id=p_tenant AND user_id=plataforma.current_app_user_id() AND status='active') THEN
  RAISE EXCEPTION 'Customer control grant denied' USING ERRCODE='42501';
 END IF;
 INSERT INTO plataforma.control_plane_tenant_grants(principal_id,tenant_id,capability)
 VALUES(p_principal,p_tenant,'installation.control') ON CONFLICT DO NOTHING;
END $$;
REVOKE ALL ON FUNCTION plataforma.grant_new_tenant_control(uuid,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION plataforma.grant_new_tenant_control(uuid,uuid) TO mastererp_app;
