-- Platform-managed Standard installations share AWS/Git repositories. Customer-
-- owned installations retain the existing gate; no operational data moves here.
CREATE TABLE IF NOT EXISTS plataforma.standard_managed_adoptions (
 tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id),
 installation_id uuid NOT NULL,
 plan_id uuid NOT NULL REFERENCES plataforma.deployment_plans(id),
 plan_sha256 char(64) NOT NULL CHECK(plan_sha256~'^[0-9a-f]{64}$'),
 status text NOT NULL CHECK(status IN('ATTESTED','REVOKED')),
 receipt jsonb NOT NULL CHECK(jsonb_typeof(receipt)='object'),
 attested_by uuid NOT NULL REFERENCES plataforma.users(id),
 principal_id uuid NOT NULL REFERENCES plataforma.control_plane_principals(id),
 attested_at timestamptz NOT NULL DEFAULT transaction_timestamp(),
 version bigint NOT NULL DEFAULT 1 CHECK(version>0),
 PRIMARY KEY(tenant_id,installation_id),
 FOREIGN KEY(tenant_id,installation_id) REFERENCES plataforma.customer_installations(tenant_id,id)
);
ALTER TABLE plataforma.standard_managed_adoptions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON plataforma.standard_managed_adoptions FROM PUBLIC,mastererp_app;
GRANT SELECT ON plataforma.standard_managed_adoptions TO mastererp_app;
DROP POLICY IF EXISTS standard_managed_adoptions_read ON plataforma.standard_managed_adoptions;
CREATE POLICY standard_managed_adoptions_read ON plataforma.standard_managed_adoptions
 FOR SELECT TO mastererp_app USING(tenant_id=plataforma.current_app_tenant_id());

CREATE OR REPLACE FUNCTION plataforma.standard_managed_adoption_attest(
 p_installation uuid,p_plan uuid,p_receipt jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();actor uuid:=plataforma.current_app_user_id();
 principal uuid:=nullif(current_setting('app.control_plane_principal_id',true),'')::uuid;
 plan plataforma.deployment_plans%ROWTYPE;installation plataforma.customer_installations%ROWTYPE;
 evidence jsonb;repo jsonb;kind text;result jsonb;
BEGIN
 IF principal IS NULL OR NOT EXISTS(
  SELECT 1 FROM plataforma.control_plane_principals p JOIN plataforma.control_plane_tenant_grants g
   ON g.principal_id=p.id WHERE p.id=principal AND p.actor_user_id=actor AND p.status='ACTIVE'
   AND g.tenant_id=tenant AND g.capability='installation.control' AND g.status='ACTIVE'
 ) THEN RAISE EXCEPTION 'Managed adoption requires the authorized control plane' USING ERRCODE='42501'; END IF;
 SELECT * INTO installation FROM plataforma.customer_installations
 WHERE tenant_id=tenant AND id=p_installation FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Installation not found' USING ERRCODE='P0002'; END IF;
 SELECT * INTO plan FROM plataforma.deployment_plans
 WHERE tenant_id=tenant AND installation_id=p_installation AND id=p_plan FOR UPDATE;
 IF NOT FOUND OR (plan.manifest->'resource_sets'->0->>'profile') IS DISTINCT FROM 'STANDARD_SERVERLESS' OR plan.status NOT IN('AWAITING_APPROVAL','APPROVED')
 OR EXISTS(SELECT 1 FROM jsonb_array_elements(plan.manifest->'resource_sets') rs
  WHERE rs->>'profile' IS DISTINCT FROM 'STANDARD_SERVERLESS')
 OR installation.status='ACTIVE' OR EXISTS(SELECT 1 FROM plataforma.deployment_plans newer
  WHERE newer.tenant_id=tenant AND newer.installation_id=p_installation AND newer.plan_version>plan.plan_version)
 THEN RAISE EXCEPTION 'Current Standard plan required' USING ERRCODE='23514'; END IF;
 IF jsonb_typeof(p_receipt) IS DISTINCT FROM 'object'
 OR p_receipt->>'schema_version' IS DISTINCT FROM 'managed-standard-adoption-v1'
 OR p_receipt->>'plan_sha256' IS DISTINCT FROM btrim(plan.manifest_sha256)
 OR p_receipt->>'installation_id' IS DISTINCT FROM p_installation::text
 OR p_receipt->>'tenant_id' IS DISTINCT FROM tenant::text
 OR p_receipt->>'region' IS DISTINCT FROM installation.region
 OR coalesce(p_receipt->>'account_id','')!~'^[0-9]{12}$'
 OR coalesce(p_receipt->'adoption'->>'inventory_sha256','')!~'^[0-9a-f]{64}$'
 OR coalesce(p_receipt->'adoption'->>'comparison_sha256','')!~'^[0-9a-f]{64}$'
 OR nullif(p_receipt->>'service_ref','') IS NULL
 OR plataforma.connection_evidence_is_sanitized(p_receipt) IS NOT TRUE
 THEN RAISE EXCEPTION 'Invalid managed adoption receipt scope' USING ERRCODE='22023'; END IF;
 IF jsonb_typeof(p_receipt->'repositories') IS DISTINCT FROM 'array'
 OR jsonb_array_length(p_receipt->'repositories')<>4 THEN
  RAISE EXCEPTION 'Four canonical repository receipts required' USING ERRCODE='22023'; END IF;
 FOREACH kind IN ARRAY ARRAY['PLATFORM','INFRASTRUCTURE','DATABASE','DOCUMENTATION'] LOOP
  IF (SELECT count(*) FROM jsonb_array_elements(p_receipt->'repositories') value WHERE value->>'type'=kind)<>1 THEN
   RAISE EXCEPTION 'Unique canonical repository types required' USING ERRCODE='22023'; END IF;
 END LOOP;
 FOR repo IN SELECT value FROM jsonb_array_elements(p_receipt->'repositories') LOOP
  IF coalesce(repo->>'owner','')!~'^[A-Za-z0-9][A-Za-z0-9-]{0,99}$'
  OR coalesce(repo->>'name','')!~'^[A-Za-z0-9._-]{1,100}$'
  OR coalesce(repo->>'commit','')!~'^([0-9a-f]{40}|[0-9a-f]{64})$'
  OR nullif(repo->>'receipt_ref','') IS NULL THEN
   RAISE EXCEPTION 'Repository verification receipt required' USING ERRCODE='22023'; END IF;
 END LOOP;
 FOREACH kind IN ARRAY ARRAY['FUNCTIONAL','ISOLATION','BACKUP_RESTORE','ACCESS'] LOOP
  evidence:=p_receipt->'evidence'->kind;
  IF evidence IS NULL OR evidence->>'status' IS DISTINCT FROM 'PASSED'
  OR coalesce(evidence->>'sha256','')!~'^[0-9a-f]{64}$'
  OR nullif(evidence->>'receipt_ref','') IS NULL THEN
   RAISE EXCEPTION 'Passing reviewed acceptance receipts required' USING ERRCODE='23514'; END IF;
 END LOOP;
 INSERT INTO plataforma.standard_managed_adoptions(tenant_id,installation_id,plan_id,plan_sha256,
  status,receipt,attested_by,principal_id) VALUES(tenant,p_installation,p_plan,plan.manifest_sha256,
  'ATTESTED',p_receipt,actor,principal)
 ON CONFLICT(tenant_id,installation_id) DO UPDATE SET plan_id=excluded.plan_id,
  plan_sha256=excluded.plan_sha256,status='ATTESTED',receipt=excluded.receipt,attested_by=actor,
  principal_id=principal,attested_at=transaction_timestamp(),version=standard_managed_adoptions.version+1
 RETURNING jsonb_build_object('installation_id',installation_id,'plan_id',plan_id,
  'status',status,'version',version,'source','OPERATOR_ATTESTATION') INTO result;
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION plataforma.standard_managed_adoption_attest(uuid,uuid,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION plataforma.standard_managed_adoption_attest(uuid,uuid,jsonb) TO mastererp_app;

-- Preserve the original customer-owned readiness query under a separate name.
CREATE OR REPLACE FUNCTION plataforma.installation_customer_activation_readiness(p_installation_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,plataforma,pg_temp AS $$
 WITH target AS (SELECT id,tenant_id FROM plataforma.customer_installations
  WHERE id=p_installation_id AND tenant_id=plataforma.current_app_tenant_id()),
 missing_connections AS (SELECT required FROM (VALUES('AWS'),('GITHUB')) expected(required)
  WHERE NOT EXISTS(SELECT 1 FROM target t JOIN plataforma.installation_connections c
   ON c.installation_id=t.id AND c.tenant_id=t.tenant_id
   WHERE c.connection_type=required AND c.status='VERIFIED')),
 missing_repositories AS (SELECT required FROM (VALUES('PLATFORM'),('INFRASTRUCTURE'),('DATABASE'),('DOCUMENTATION')) expected(required)
  WHERE NOT EXISTS(SELECT 1 FROM target t JOIN plataforma.installation_repositories r
   ON r.installation_id=t.id AND r.tenant_id=t.tenant_id
   WHERE r.repository_type=required AND r.status='READY')),
 missing_evidence AS (SELECT required FROM (VALUES('FUNCTIONAL'),('ISOLATION'),('BACKUP_RESTORE'),('ACCESS')) expected(required)
  WHERE NOT EXISTS(SELECT 1 FROM target t JOIN plataforma.installation_validation_evidence e
   ON e.installation_id=t.id AND e.tenant_id=t.tenant_id
   WHERE e.evidence_type=required AND e.status='PASSED')),
 deployment AS (SELECT EXISTS(SELECT 1 FROM target t JOIN plataforma.deployment_plans p
  ON p.installation_id=t.id AND p.tenant_id=t.tenant_id JOIN plataforma.deployment_runs r
  ON r.plan_id=p.id AND r.tenant_id=t.tenant_id WHERE r.status='SUCCEEDED') ready)
 SELECT jsonb_build_object('ready',EXISTS(SELECT 1 FROM target)
  AND NOT EXISTS(SELECT 1 FROM missing_connections) AND NOT EXISTS(SELECT 1 FROM missing_repositories)
  AND NOT EXISTS(SELECT 1 FROM missing_evidence) AND COALESCE((SELECT ready FROM deployment),false),
  'missing_connections',COALESCE((SELECT jsonb_agg(required ORDER BY required) FROM missing_connections),'[]'::jsonb),
  'missing_repositories',COALESCE((SELECT jsonb_agg(required ORDER BY required) FROM missing_repositories),'[]'::jsonb),
  'missing_evidence',COALESCE((SELECT jsonb_agg(required ORDER BY required) FROM missing_evidence),'[]'::jsonb),
  'deployment_succeeded',COALESCE((SELECT ready FROM deployment),false));
$$;
REVOKE ALL ON FUNCTION plataforma.installation_customer_activation_readiness(uuid) FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION plataforma.installation_activation_readiness(p_installation_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,plataforma,pg_temp AS $$
DECLARE adoption plataforma.standard_managed_adoptions%ROWTYPE; deployment boolean;valid boolean;
BEGIN
 SELECT * INTO adoption FROM plataforma.standard_managed_adoptions
 WHERE tenant_id=plataforma.current_app_tenant_id() AND installation_id=p_installation_id;
 IF NOT FOUND THEN RETURN plataforma.installation_customer_activation_readiness(p_installation_id); END IF;
 SELECT EXISTS(SELECT 1 FROM plataforma.deployment_plans p
  JOIN plataforma.control_plane_principals principal ON principal.id=adoption.principal_id
  JOIN plataforma.control_plane_tenant_grants g ON g.principal_id=principal.id
  WHERE p.tenant_id=adoption.tenant_id AND p.installation_id=adoption.installation_id AND p.id=adoption.plan_id
   AND p.manifest->'resource_sets'->0->>'profile'='STANDARD_SERVERLESS' AND p.manifest_sha256=adoption.plan_sha256
   AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p.manifest->'resource_sets') rs
    WHERE rs->>'profile' IS DISTINCT FROM 'STANDARD_SERVERLESS')
   AND p.status IN('APPROVED','ACTIVE') AND principal.status='ACTIVE' AND g.status='ACTIVE'
   AND g.tenant_id=adoption.tenant_id AND g.capability='installation.control'
   AND NOT EXISTS(SELECT 1 FROM plataforma.deployment_plans newer WHERE newer.tenant_id=p.tenant_id
    AND newer.installation_id=p.installation_id AND newer.plan_version>p.plan_version))
 INTO valid;
 SELECT EXISTS(SELECT 1 FROM plataforma.deployment_runs r WHERE r.tenant_id=adoption.tenant_id
  AND r.plan_id=adoption.plan_id AND r.status='SUCCEEDED') INTO deployment;
 valid:=valid AND adoption.status='ATTESTED';
 RETURN jsonb_build_object('ready',valid AND deployment,'management_model','PLATFORM_MANAGED',
  'attestation_valid',valid,'deployment_succeeded',deployment,
  'missing_connections',CASE WHEN valid THEN '[]'::jsonb ELSE '["MANAGED_SERVICE_ATTESTATION"]'::jsonb END,
  'missing_repositories',CASE WHEN valid THEN '[]'::jsonb ELSE '["MANAGED_SERVICE_ATTESTATION"]'::jsonb END,
  'missing_evidence',CASE WHEN valid THEN '[]'::jsonb ELSE '["MANAGED_SERVICE_ATTESTATION"]'::jsonb END);
END $$;
REVOKE ALL ON FUNCTION plataforma.installation_activation_readiness(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION plataforma.installation_activation_readiness(uuid) TO mastererp_app;
