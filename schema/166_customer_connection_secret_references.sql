-- Store connection metadata without ever persisting provider credentials.
DO $$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='mastererp_control_service') THEN
  CREATE ROLE mastererp_control_service LOGIN NOINHERIT;
 END IF;
 ALTER ROLE mastererp_control_service LOGIN NOINHERIT;
 IF EXISTS(SELECT 1 FROM pg_roles WHERE rolname='rds_iam') THEN
  GRANT rds_iam TO mastererp_control_service;
 END IF;
END $$;

ALTER TABLE plataforma.installation_connections
 ADD COLUMN IF NOT EXISTS secret_reference text,
 ADD COLUMN IF NOT EXISTS contract_version varchar(80) NOT NULL DEFAULT 'customer-connection-v1',
 ADD COLUMN IF NOT EXISTS verification_evidence jsonb NOT NULL DEFAULT '{}'::jsonb,
 ADD COLUMN IF NOT EXISTS version bigint NOT NULL DEFAULT 1,
 ADD COLUMN IF NOT EXISTS revoked_at timestamptz;

ALTER TABLE plataforma.installation_connections
 DROP CONSTRAINT IF EXISTS installation_connections_secret_reference_check,
 ADD CONSTRAINT installation_connections_secret_reference_check
  CHECK(secret_reference IS NULL OR secret_reference~'^nexus-secret:[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'),
 DROP CONSTRAINT IF EXISTS installation_connections_contract_version_check,
 ADD CONSTRAINT installation_connections_contract_version_check
  CHECK(contract_version~'^[a-z0-9][a-z0-9._-]{0,79}$'),
 DROP CONSTRAINT IF EXISTS installation_connections_verification_evidence_check,
 ADD CONSTRAINT installation_connections_verification_evidence_check
  CHECK(jsonb_typeof(verification_evidence)='object'),
 DROP CONSTRAINT IF EXISTS installation_connections_version_check,
 ADD CONSTRAINT installation_connections_version_check CHECK(version>0);

CREATE OR REPLACE FUNCTION plataforma.connection_evidence_is_sanitized(p_value jsonb)
RETURNS boolean LANGUAGE plpgsql IMMUTABLE
SET search_path=pg_catalog,pg_temp AS $$
DECLARE item record;member jsonb;
BEGIN
 IF p_value IS NULL OR octet_length(p_value::text)>8192 THEN RETURN false;END IF;
 IF jsonb_typeof(p_value)='object' THEN
  FOR item IN SELECT key,value FROM jsonb_each(p_value) LOOP
   IF item.key~*'(secret|token|password|credential|access.?key|private.?key|external.?id)'
   OR NOT plataforma.connection_evidence_is_sanitized(item.value) THEN RETURN false;END IF;
  END LOOP;
 ELSIF jsonb_typeof(p_value)='array' THEN
  FOR member IN SELECT value FROM jsonb_array_elements(p_value) LOOP
   IF NOT plataforma.connection_evidence_is_sanitized(member) THEN RETURN false;END IF;
  END LOOP;
 ELSIF jsonb_typeof(p_value)='string' AND length(p_value#>>'{}')>500 THEN RETURN false;
 END IF;
 RETURN true;
END $$;

CREATE OR REPLACE FUNCTION plataforma.installation_connection_register(
 p_principal_arn text,p_tenant_id uuid,p_installation_id uuid,p_connection_type text,
 p_secret_reference text,p_contract_version text,p_aws_account_id text DEFAULT NULL,
 p_aws_region text DEFAULT NULL,p_aws_role_arn text DEFAULT NULL,
 p_github_installation_id bigint DEFAULT NULL,p_github_owner text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,plataforma,pg_temp AS $$
DECLARE actor uuid;connection_id uuid;connection_version bigint;
BEGIN
 SELECT r.actor_user_id INTO actor FROM plataforma.resolve_control_plane_principal(
  p_principal_arn,p_tenant_id,'installation.control') r;
 IF actor IS NULL THEN RAISE EXCEPTION 'Control-plane connection access denied' USING ERRCODE='42501';END IF;
 IF p_secret_reference IS NULL OR p_secret_reference!~
  '^nexus-secret:[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$' THEN
  RAISE EXCEPTION 'Opaque secret reference required' USING ERRCODE='22023';END IF;
 IF NOT EXISTS(SELECT 1 FROM plataforma.customer_installations
  WHERE tenant_id=p_tenant_id AND id=p_installation_id) THEN
  RAISE EXCEPTION 'Installation not found' USING ERRCODE='P0002';END IF;
 INSERT INTO plataforma.installation_connections(
  tenant_id,installation_id,connection_type,secret_reference,contract_version,
  aws_account_id,aws_region,aws_role_arn,github_installation_id,github_owner)
 VALUES(p_tenant_id,p_installation_id,upper(p_connection_type),p_secret_reference,
  p_contract_version,p_aws_account_id,p_aws_region,p_aws_role_arn,
  p_github_installation_id,p_github_owner)
 ON CONFLICT(installation_id,connection_type) DO UPDATE SET
  secret_reference=EXCLUDED.secret_reference,contract_version=EXCLUDED.contract_version,
  aws_account_id=EXCLUDED.aws_account_id,aws_region=EXCLUDED.aws_region,
  aws_role_arn=EXCLUDED.aws_role_arn,github_installation_id=EXCLUDED.github_installation_id,
  github_owner=EXCLUDED.github_owner,status='PENDING',verification_evidence='{}',
  verified_at=NULL,verified_by=NULL,revoked_at=NULL,version=installation_connections.version+1
 RETURNING id,version INTO connection_id,connection_version;
 RETURN jsonb_build_object('id',connection_id,'status','PENDING','version',connection_version);
END $$;

CREATE OR REPLACE FUNCTION plataforma.installation_connection_verify(
 p_principal_arn text,p_tenant_id uuid,p_connection_id uuid,p_expected_version bigint,
 p_evidence jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,plataforma,pg_temp AS $$
DECLARE actor uuid;result jsonb;
BEGIN
 SELECT r.actor_user_id INTO actor FROM plataforma.resolve_control_plane_principal(
  p_principal_arn,p_tenant_id,'installation.control') r;
 IF actor IS NULL THEN RAISE EXCEPTION 'Control-plane connection access denied' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(p_evidence) IS DISTINCT FROM 'object'
 OR plataforma.connection_evidence_is_sanitized(p_evidence) IS NOT TRUE THEN
  RAISE EXCEPTION 'Connection evidence is not sanitized' USING ERRCODE='22023';END IF;
 UPDATE plataforma.installation_connections SET status='VERIFIED',verification_evidence=p_evidence,
  verified_at=transaction_timestamp(),verified_by=actor,revoked_at=NULL,version=version+1
 WHERE tenant_id=p_tenant_id AND id=p_connection_id AND version=p_expected_version
 RETURNING jsonb_build_object('id',id,'status',status,'version',version) INTO result;
 IF result IS NULL THEN RAISE EXCEPTION 'Connection version conflict' USING ERRCODE='40001';END IF;
 RETURN result;
END $$;

CREATE OR REPLACE FUNCTION plataforma.installation_connection_revoke(
 p_principal_arn text,p_tenant_id uuid,p_connection_id uuid,p_expected_version bigint,
 p_evidence jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,plataforma,pg_temp AS $$
DECLARE actor uuid;result jsonb;
BEGIN
 SELECT r.actor_user_id INTO actor FROM plataforma.resolve_control_plane_principal(
  p_principal_arn,p_tenant_id,'installation.control') r;
 IF actor IS NULL THEN RAISE EXCEPTION 'Control-plane connection access denied' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(p_evidence) IS DISTINCT FROM 'object'
 OR plataforma.connection_evidence_is_sanitized(p_evidence) IS NOT TRUE THEN
  RAISE EXCEPTION 'Connection evidence is not sanitized' USING ERRCODE='22023';END IF;
 UPDATE plataforma.installation_connections SET status='REVOKED',secret_reference=NULL,
  verification_evidence=p_evidence,verified_at=NULL,verified_by=NULL,
  revoked_at=transaction_timestamp(),version=version+1
 WHERE tenant_id=p_tenant_id AND id=p_connection_id AND version=p_expected_version
 RETURNING jsonb_build_object('id',id,'status',status,'version',version) INTO result;
 IF result IS NULL THEN RAISE EXCEPTION 'Connection version conflict' USING ERRCODE='40001';END IF;
 RETURN result;
END $$;

REVOKE ALL ON FUNCTION plataforma.connection_evidence_is_sanitized(jsonb),
 plataforma.installation_connection_register(text,uuid,uuid,text,text,text,text,text,text,bigint,text),
 plataforma.installation_connection_verify(text,uuid,uuid,bigint,jsonb),
 plataforma.installation_connection_revoke(text,uuid,uuid,bigint,jsonb) FROM PUBLIC;
REVOKE ALL ON FUNCTION
 plataforma.installation_connection_register(text,uuid,uuid,text,text,text,text,text,text,bigint,text),
 plataforma.installation_connection_verify(text,uuid,uuid,bigint,jsonb),
 plataforma.installation_connection_revoke(text,uuid,uuid,bigint,jsonb) FROM mastererp_app;
GRANT EXECUTE ON FUNCTION
 plataforma.installation_connection_register(text,uuid,uuid,text,text,text,text,text,text,bigint,text),
 plataforma.installation_connection_verify(text,uuid,uuid,bigint,jsonb),
 plataforma.installation_connection_revoke(text,uuid,uuid,bigint,jsonb) TO mastererp_control_service;
