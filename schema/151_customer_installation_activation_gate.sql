-- Persist customer-owned installation connections and block premature activation.
CREATE TABLE IF NOT EXISTS plataforma.installation_connections (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id),
 installation_id uuid NOT NULL,
 connection_type varchar(20) NOT NULL CHECK(connection_type IN('AWS','GITHUB')),
 status varchar(20) NOT NULL DEFAULT 'PENDING' CHECK(status IN('PENDING','VERIFIED','REVOKED','FAILED')),
 aws_account_id char(12), aws_region varchar(40), aws_role_arn text, github_installation_id bigint,
 github_owner varchar(100), verified_at timestamptz, verified_by uuid REFERENCES plataforma.users(id),
 created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
 FOREIGN KEY(tenant_id,installation_id) REFERENCES plataforma.customer_installations(tenant_id,id),
 CHECK((connection_type='AWS')=(aws_account_id IS NOT NULL AND aws_region IS NOT NULL AND aws_role_arn IS NOT NULL)),
 CHECK((connection_type='GITHUB')=(github_installation_id IS NOT NULL AND github_owner IS NOT NULL)),
 CHECK(aws_account_id IS NULL OR aws_account_id~'^[0-9]{12}$'),
 CHECK(aws_region IS NULL OR aws_region~'^[a-z]{2}(-gov)?-[a-z]+-[0-9]+$'),
 CHECK(aws_role_arn IS NULL OR aws_role_arn~'^arn:[a-z0-9-]+:iam::[0-9]{12}:role/.+$'),
 CHECK((status='VERIFIED')=(verified_at IS NOT NULL AND verified_by IS NOT NULL)),
 UNIQUE(installation_id,connection_type), UNIQUE(tenant_id,id)
);

CREATE TABLE IF NOT EXISTS plataforma.installation_repositories (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id),
 installation_id uuid NOT NULL, repository_type varchar(30) NOT NULL
 CHECK(repository_type IN('PLATFORM','INFRASTRUCTURE','DATABASE','DOCUMENTATION')),
 github_owner varchar(100) NOT NULL, repository_name varchar(100) NOT NULL,
 default_branch varchar(100) NOT NULL DEFAULT 'dev', status varchar(20) NOT NULL DEFAULT 'PENDING'
 CHECK(status IN('PENDING','READY','DIVERGED','REVOKED','FAILED')),
 release_ref varchar(100), workflow_verified_at timestamptz,
 created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
 FOREIGN KEY(tenant_id,installation_id) REFERENCES plataforma.customer_installations(tenant_id,id),
 CHECK(github_owner~'^[A-Za-z0-9][A-Za-z0-9-]{0,99}$'),
 CHECK(repository_name~'^[A-Za-z0-9._-]{1,100}$'),
 CHECK((status='READY')=(workflow_verified_at IS NOT NULL)),
 UNIQUE(installation_id,repository_type), UNIQUE(github_owner,repository_name), UNIQUE(tenant_id,id)
);

CREATE TABLE IF NOT EXISTS plataforma.installation_validation_evidence (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id),
 installation_id uuid NOT NULL, evidence_type varchar(20) NOT NULL
 CHECK(evidence_type IN('FUNCTIONAL','ISOLATION','BACKUP_RESTORE','ACCESS')),
 status varchar(20) NOT NULL CHECK(status IN('PENDING','PASSED','FAILED','EXPIRED')),
 receipt_ref text, checked_at timestamptz, checked_by uuid REFERENCES plataforma.users(id),
 created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
 FOREIGN KEY(tenant_id,installation_id) REFERENCES plataforma.customer_installations(tenant_id,id),
 CHECK((status='PASSED')=(receipt_ref IS NOT NULL AND checked_at IS NOT NULL AND checked_by IS NOT NULL)),
 UNIQUE(installation_id,evidence_type), UNIQUE(tenant_id,id)
);

CREATE OR REPLACE FUNCTION plataforma.installation_activation_readiness(p_installation_id uuid)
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

CREATE OR REPLACE FUNCTION plataforma.guard_customer_installation_activation()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,plataforma,pg_temp AS $$
DECLARE readiness jsonb;
BEGIN
 IF NEW.status='ACTIVE' AND OLD.status IS DISTINCT FROM 'ACTIVE' THEN
  PERFORM set_config('app.current_tenant_id',NEW.tenant_id::text,true);
  readiness:=plataforma.installation_activation_readiness(NEW.id);
  IF NOT COALESCE((readiness->>'ready')::boolean,false) THEN
   RAISE EXCEPTION 'Installation activation requirements are incomplete' USING ERRCODE='23514',DETAIL=readiness::text;
  END IF;
 END IF;
 RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS customer_installation_activation_guard ON plataforma.customer_installations;
CREATE TRIGGER customer_installation_activation_guard BEFORE UPDATE OF status ON plataforma.customer_installations
FOR EACH ROW EXECUTE FUNCTION plataforma.guard_customer_installation_activation();
DO $$ DECLARE n text; BEGIN FOREACH n IN ARRAY ARRAY['installation_connections','installation_repositories','installation_validation_evidence'] LOOP
 EXECUTE format('DROP TRIGGER IF EXISTS %I_set_updated_at ON plataforma.%I',n,n);
 EXECUTE format('CREATE TRIGGER %I_set_updated_at BEFORE UPDATE ON plataforma.%I FOR EACH ROW EXECUTE FUNCTION plataforma.set_updated_at()',n,n);
 EXECUTE format('ALTER TABLE plataforma.%I ENABLE ROW LEVEL SECURITY',n);
 EXECUTE format('DROP POLICY IF EXISTS %I_tenant_read ON plataforma.%I',n,n);
 EXECUTE format('CREATE POLICY %I_tenant_read ON plataforma.%I FOR SELECT TO mastererp_app USING (plataforma.user_has_tenant_access(tenant_id))',n,n);
END LOOP; END $$;
REVOKE ALL ON plataforma.installation_connections,plataforma.installation_repositories,
 plataforma.installation_validation_evidence FROM PUBLIC,mastererp_app;
GRANT SELECT ON plataforma.installation_connections,plataforma.installation_repositories,
 plataforma.installation_validation_evidence TO mastererp_app;
REVOKE ALL ON FUNCTION plataforma.installation_activation_readiness(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION plataforma.installation_activation_readiness(uuid) TO mastererp_app;
