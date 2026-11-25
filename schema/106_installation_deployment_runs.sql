ALTER TABLE plataforma.deployment_runs
 ADD COLUMN IF NOT EXISTS operation_mode varchar(20),
 ADD COLUMN IF NOT EXISTS idempotency_key varchar(200),
 ADD COLUMN IF NOT EXISTS plan_sha256 char(64),
 ADD COLUMN IF NOT EXISTS requested_by uuid REFERENCES plataforma.users(id);

UPDATE plataforma.deployment_runs r SET
 operation_mode=COALESCE(operation_mode,'CREATE_NEW'),
 idempotency_key=COALESCE(idempotency_key,'legacy-'||r.id::text),
 plan_sha256=COALESCE(plan_sha256,p.manifest_sha256),
 requested_by=COALESCE(requested_by,p.created_by)
FROM plataforma.deployment_plans p WHERE p.id=r.plan_id
 AND (r.operation_mode IS NULL OR r.idempotency_key IS NULL
      OR r.plan_sha256 IS NULL OR r.requested_by IS NULL);

ALTER TABLE plataforma.deployment_runs
 ALTER COLUMN operation_mode SET NOT NULL,
 ALTER COLUMN idempotency_key SET NOT NULL,
 ALTER COLUMN plan_sha256 SET NOT NULL,
 ALTER COLUMN requested_by SET NOT NULL;

ALTER TABLE plataforma.deployment_runs
 DROP CONSTRAINT IF EXISTS deployment_runs_operation_mode_check;
ALTER TABLE plataforma.deployment_runs ADD CONSTRAINT deployment_runs_operation_mode_check
 CHECK(operation_mode IN('ADOPT_EXISTING','CREATE_NEW'));
ALTER TABLE plataforma.deployment_runs
 DROP CONSTRAINT IF EXISTS deployment_runs_plan_hash_fk;
ALTER TABLE plataforma.deployment_runs ADD CONSTRAINT deployment_runs_plan_hash_fk
 FOREIGN KEY(plan_id,plan_sha256) REFERENCES plataforma.deployment_plans(id,manifest_sha256);
CREATE UNIQUE INDEX IF NOT EXISTS deployment_runs_idempotency_uidx
 ON plataforma.deployment_runs(tenant_id,idempotency_key);

CREATE OR REPLACE FUNCTION plataforma.guard_deployment_run_insert()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,plataforma,pg_temp AS $$
DECLARE plan plataforma.deployment_plans%ROWTYPE;
BEGIN
 SELECT * INTO plan FROM plataforma.deployment_plans WHERE id=NEW.plan_id FOR SHARE;
 IF NOT FOUND OR plan.tenant_id<>NEW.tenant_id OR plan.status<>'APPROVED'
    OR plan.manifest_sha256<>NEW.plan_sha256 THEN
  RAISE EXCEPTION 'Deployment run requires the approved plan hash' USING ERRCODE='23514';
 END IF;
 IF NEW.requested_by IS DISTINCT FROM plataforma.current_app_user_id()
    OR NOT plataforma.user_owns_current_tenant(NEW.tenant_id) THEN
  RAISE EXCEPTION 'Deployment run denied' USING ERRCODE='42501';
 END IF;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS deployment_run_insert_guard ON plataforma.deployment_runs;
CREATE TRIGGER deployment_run_insert_guard BEFORE INSERT ON plataforma.deployment_runs
 FOR EACH ROW EXECUTE FUNCTION plataforma.guard_deployment_run_insert();
REVOKE ALL ON FUNCTION plataforma.guard_deployment_run_insert() FROM PUBLIC,mastererp_app;

GRANT INSERT,UPDATE ON plataforma.deployment_runs TO mastererp_app;
DROP POLICY IF EXISTS deployment_runs_owner_insert ON plataforma.deployment_runs;
DROP POLICY IF EXISTS deployment_runs_owner_update ON plataforma.deployment_runs;
CREATE POLICY deployment_runs_owner_insert ON plataforma.deployment_runs FOR INSERT TO mastererp_app
 WITH CHECK(plataforma.user_owns_current_tenant(tenant_id));
CREATE POLICY deployment_runs_owner_update ON plataforma.deployment_runs FOR UPDATE TO mastererp_app
 USING(plataforma.user_owns_current_tenant(tenant_id))
 WITH CHECK(plataforma.user_owns_current_tenant(tenant_id));
