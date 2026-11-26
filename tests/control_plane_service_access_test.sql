BEGIN;
INSERT INTO plataforma.tenants(id,code,slug,name)
VALUES('00011000-0000-4000-8000-000000000001','CP-ACCESS-TEST','cp-access-test','Control plane test');
INSERT INTO plataforma.users(id,email,display_name,identity_provider,external_identity_id)
VALUES('00011000-0000-4000-8000-000000000002','control-plane-test@example.invalid','Control plane test','service','control-plane-test');
INSERT INTO plataforma.roles(id,code,name)
VALUES('00011000-0000-4000-8000-000000000003','tenant.owner','Tenant owner') ON CONFLICT(code) DO NOTHING;
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
VALUES('00011000-0000-4000-8000-000000000001','00011000-0000-4000-8000-000000000002',
       (SELECT id FROM plataforma.roles WHERE code='tenant.owner'),'active');
INSERT INTO plataforma.control_plane_principals(id,actor_user_id,principal_arn)
VALUES('00011000-0000-4000-8000-000000000004','00011000-0000-4000-8000-000000000002',
       'arn:aws:iam::000000000000:role/test/control-plane');
INSERT INTO plataforma.control_plane_tenant_grants(principal_id,tenant_id,capability)
VALUES('00011000-0000-4000-8000-000000000004','00011000-0000-4000-8000-000000000001','installation.control');

DO $$ DECLARE actor uuid; BEGIN
 SELECT actor_user_id INTO actor FROM plataforma.resolve_control_plane_principal(
  'arn:aws:iam::000000000000:role/test/control-plane','00011000-0000-4000-8000-000000000001','installation.control');
 IF actor IS DISTINCT FROM '00011000-0000-4000-8000-000000000002'::uuid THEN
  RAISE EXCEPTION 'explicit service grant was not resolved'; END IF;
 IF EXISTS(SELECT 1 FROM plataforma.resolve_control_plane_principal(
  'arn:aws:iam::000000000000:role/test/control-plane','00011000-0000-4000-8000-000000000001','other')) THEN
  RAISE EXCEPTION 'unknown capability must be denied'; END IF;
 UPDATE plataforma.control_plane_tenant_grants SET status='REVOKED';
 IF EXISTS(SELECT 1 FROM plataforma.resolve_control_plane_principal(
  'arn:aws:iam::000000000000:role/test/control-plane','00011000-0000-4000-8000-000000000001','installation.control')) THEN
  RAISE EXCEPTION 'revoked grant must be denied'; END IF;
END $$;
ROLLBACK;
