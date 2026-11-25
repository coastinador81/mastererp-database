-- Customer-owned projection of Uonify installation plans. Operational data
-- remains in the selected resource set; this schema stores no credentials.
CREATE TABLE IF NOT EXISTS plataforma.customer_installations (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id),
 installation_ref varchar(100) NOT NULL, environment varchar(20) NOT NULL CHECK(environment IN('DEV','STAGING','PRODUCTION')),
 region varchar(40) NOT NULL CHECK(region~'^[a-z]{2}(-gov)?-[a-z]+-[0-9]+$'), foundation_version varchar(50) NOT NULL,
 source_release varchar(100) NOT NULL, status varchar(30) NOT NULL DEFAULT 'DRAFT' CHECK(status IN(
  'DRAFT','CONNECTIONS_PENDING','PLANNING','AWAITING_APPROVAL','PROVISIONING','VALIDATING','ACTIVE',
  'ACTION_REQUIRED','FAILED_RECOVERABLE','SUSPENDED','DISCONNECTED')),
 manifest_sha256 char(64) CHECK(manifest_sha256 IS NULL OR manifest_sha256~'^[0-9a-f]{64}$'),
 version integer NOT NULL DEFAULT 1 CHECK(version>0), created_at timestamptz NOT NULL DEFAULT now(),
 updated_at timestamptz NOT NULL DEFAULT now(), UNIQUE(tenant_id,installation_ref), UNIQUE(tenant_id,id)
);
CREATE TABLE IF NOT EXISTS plataforma.capacity_assessments (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id),
 installation_id uuid NOT NULL, company_id uuid NOT NULL, answers jsonb NOT NULL CHECK(jsonb_typeof(answers)='object'),
 recommended_profile varchar(30) CHECK(recommended_profile IN('STANDARD_SERVERLESS','SCALE_RELATIONAL')),
 status varchar(30) NOT NULL DEFAULT 'DRAFT' CHECK(status IN('DRAFT','REVIEW_REQUIRED','APPROVED','REJECTED','SUPERSEDED')),
 rationale text, version integer NOT NULL DEFAULT 1 CHECK(version>0), created_by uuid NOT NULL REFERENCES plataforma.users(id),
 decided_by uuid REFERENCES plataforma.users(id), decided_at timestamptz, created_at timestamptz NOT NULL DEFAULT now(),
 updated_at timestamptz NOT NULL DEFAULT now(),
 FOREIGN KEY(tenant_id,installation_id) REFERENCES plataforma.customer_installations(tenant_id,id),
 FOREIGN KEY(tenant_id,company_id) REFERENCES organizacion.companies(tenant_id,id),
 CHECK((status IN('APPROVED','REJECTED'))=(decided_by IS NOT NULL AND decided_at IS NOT NULL)), UNIQUE(tenant_id,id)
);
CREATE TABLE IF NOT EXISTS plataforma.resource_sets (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id), installation_id uuid NOT NULL,
 resource_ref varchar(100) NOT NULL, profile varchar(30) NOT NULL CHECK(profile IN('STANDARD_SERVERLESS','SCALE_RELATIONAL')),
 isolation varchar(20) NOT NULL CHECK(isolation IN('POOLED','DEDICATED')), contract_version integer NOT NULL CHECK(contract_version>0),
 status varchar(30) NOT NULL DEFAULT 'PLANNED' CHECK(status IN('PLANNED','PROVISIONING','VALIDATING','ACTIVE','MIGRATING',
  'FAILED_RECOVERABLE','SUSPENDED','DECOMMISSIONING','DECOMMISSIONED')), version integer NOT NULL DEFAULT 1 CHECK(version>0),
 created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
 FOREIGN KEY(tenant_id,installation_id) REFERENCES plataforma.customer_installations(tenant_id,id),
 UNIQUE(installation_id,resource_ref), UNIQUE(tenant_id,installation_id,id), UNIQUE(tenant_id,id)
);
CREATE TABLE IF NOT EXISTS plataforma.company_resource_bindings (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id), company_id uuid NOT NULL,
 installation_id uuid NOT NULL, resource_set_id uuid NOT NULL, status varchar(20) NOT NULL DEFAULT 'PLANNED'
 CHECK(status IN('PLANNED','ACTIVE','MIGRATING','SUPERSEDED','ROLLED_BACK')), version integer NOT NULL DEFAULT 1 CHECK(version>0),
 activated_at timestamptz, ended_at timestamptz, created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
 FOREIGN KEY(tenant_id,company_id) REFERENCES organizacion.companies(tenant_id,id),
 FOREIGN KEY(tenant_id,installation_id) REFERENCES plataforma.customer_installations(tenant_id,id),
 FOREIGN KEY(tenant_id,installation_id,resource_set_id) REFERENCES plataforma.resource_sets(tenant_id,installation_id,id),
 CHECK((status='ACTIVE')=(activated_at IS NOT NULL AND ended_at IS NULL)), CHECK(ended_at IS NULL OR activated_at IS NULL OR ended_at>=activated_at)
);
CREATE UNIQUE INDEX IF NOT EXISTS company_resource_bindings_current_uidx ON plataforma.company_resource_bindings(tenant_id,company_id)
 WHERE status IN('PLANNED','ACTIVE','MIGRATING');
CREATE TABLE IF NOT EXISTS plataforma.deployment_plans (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id), installation_id uuid NOT NULL,
 assessment_id uuid, plan_version integer NOT NULL CHECK(plan_version>0), manifest jsonb NOT NULL
 CHECK(jsonb_typeof(manifest)='object' AND manifest->>'schema_version'='mastererp-installation-v1'),
 manifest_sha256 char(64) NOT NULL CHECK(manifest_sha256~'^[0-9a-f]{64}$'), status varchar(30) NOT NULL DEFAULT 'DRAFT'
 CHECK(status IN('DRAFT','AWAITING_APPROVAL','APPROVED','REJECTED','PROVISIONING','VALIDATING','ACTIVE','FAILED_RECOVERABLE','SUPERSEDED')),
 version integer NOT NULL DEFAULT 1 CHECK(version>0), created_by uuid NOT NULL REFERENCES plataforma.users(id),
 created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
 FOREIGN KEY(tenant_id,installation_id) REFERENCES plataforma.customer_installations(tenant_id,id),
 FOREIGN KEY(tenant_id,assessment_id) REFERENCES plataforma.capacity_assessments(tenant_id,id),
 UNIQUE(installation_id,plan_version), UNIQUE(id,manifest_sha256), UNIQUE(tenant_id,id)
);
CREATE TABLE IF NOT EXISTS plataforma.deployment_plan_approvals (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id), plan_id uuid NOT NULL,
 plan_sha256 char(64) NOT NULL CHECK(plan_sha256~'^[0-9a-f]{64}$'), decision varchar(20) NOT NULL CHECK(decision IN('APPROVED','REJECTED')),
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 3 AND 1000), actor_user_id uuid NOT NULL REFERENCES plataforma.users(id),
 created_at timestamptz NOT NULL DEFAULT now(), FOREIGN KEY(tenant_id,plan_id) REFERENCES plataforma.deployment_plans(tenant_id,id),
 FOREIGN KEY(plan_id,plan_sha256) REFERENCES plataforma.deployment_plans(id,manifest_sha256), UNIQUE(plan_id)
);
CREATE TABLE IF NOT EXISTS plataforma.deployment_runs (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id), plan_id uuid NOT NULL,
 attempt integer NOT NULL CHECK(attempt>0), status varchar(30) NOT NULL DEFAULT 'QUEUED'
 CHECK(status IN('QUEUED','PROVISIONING','VALIDATING','SUCCEEDED','FAILED_RECOVERABLE','ROLLED_BACK')),
 receipt jsonb NOT NULL DEFAULT '{}'::jsonb CHECK(jsonb_typeof(receipt)='object'), error_code varchar(100), started_at timestamptz,
 finished_at timestamptz, created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
 FOREIGN KEY(tenant_id,plan_id) REFERENCES plataforma.deployment_plans(tenant_id,id), CHECK(finished_at IS NULL OR started_at IS NOT NULL),
 UNIQUE(plan_id,attempt)
);
CREATE INDEX IF NOT EXISTS installations_tenant_status_idx ON plataforma.customer_installations(tenant_id,status);
CREATE INDEX IF NOT EXISTS assessments_company_status_idx ON plataforma.capacity_assessments(tenant_id,company_id,status);
CREATE INDEX IF NOT EXISTS resource_sets_installation_status_idx ON plataforma.resource_sets(installation_id,status);
CREATE INDEX IF NOT EXISTS deployment_plans_installation_status_idx ON plataforma.deployment_plans(installation_id,status);
CREATE INDEX IF NOT EXISTS deployment_runs_plan_status_idx ON plataforma.deployment_runs(plan_id,status);
DO $$ DECLARE n text; BEGIN FOREACH n IN ARRAY ARRAY['customer_installations','capacity_assessments','resource_sets',
 'company_resource_bindings','deployment_plans','deployment_runs'] LOOP
 EXECUTE format('DROP TRIGGER IF EXISTS %I_set_updated_at ON plataforma.%I',n,n);
 EXECUTE format('CREATE TRIGGER %I_set_updated_at BEFORE UPDATE ON plataforma.%I FOR EACH ROW EXECUTE FUNCTION plataforma.set_updated_at()',n,n);
 END LOOP; END $$;
REVOKE ALL ON plataforma.customer_installations,plataforma.capacity_assessments,plataforma.resource_sets,
 plataforma.company_resource_bindings,plataforma.deployment_plans,plataforma.deployment_plan_approvals,plataforma.deployment_runs
 FROM PUBLIC,mastererp_app;
GRANT SELECT ON plataforma.customer_installations,plataforma.capacity_assessments,plataforma.resource_sets,
 plataforma.company_resource_bindings,plataforma.deployment_plans,plataforma.deployment_plan_approvals,plataforma.deployment_runs TO mastererp_app;
DO $$ DECLARE n text; BEGIN FOREACH n IN ARRAY ARRAY['customer_installations','capacity_assessments','resource_sets',
 'company_resource_bindings','deployment_plans','deployment_plan_approvals','deployment_runs'] LOOP
 EXECUTE format('ALTER TABLE plataforma.%I ENABLE ROW LEVEL SECURITY',n);
 EXECUTE format('DROP POLICY IF EXISTS %I_tenant_read ON plataforma.%I',n,n);
 EXECUTE format('CREATE POLICY %I_tenant_read ON plataforma.%I FOR SELECT TO mastererp_app USING (plataforma.user_has_tenant_access(tenant_id))',n,n);
 END LOOP; END $$;
