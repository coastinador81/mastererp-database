ALTER TABLE plataforma.deployment_runs
 DROP CONSTRAINT IF EXISTS deployment_runs_status_check;
ALTER TABLE plataforma.deployment_runs ADD CONSTRAINT deployment_runs_status_check
 CHECK(status IN('QUEUED','PROVISIONING','VALIDATING','SUCCEEDED',
 'FAILED_RECOVERABLE','ROLLED_BACK','SUPERSEDED'));

CREATE OR REPLACE FUNCTION plataforma.guard_deployment_run_update()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,plataforma,pg_temp AS $$
BEGIN
 IF OLD.status='QUEUED' AND NEW.status='SUPERSEDED' THEN
  IF NEW.requested_by IS DISTINCT FROM plataforma.current_app_user_id()
     OR NOT plataforma.user_owns_current_tenant(NEW.tenant_id) THEN
   RAISE EXCEPTION 'Deployment run supersession denied' USING ERRCODE='42501';
  END IF;
  RETURN NEW;
 END IF;
 IF NEW.status IS DISTINCT FROM OLD.status THEN
  RAISE EXCEPTION 'Deployment run transition denied' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS deployment_run_update_guard ON plataforma.deployment_runs;
CREATE TRIGGER deployment_run_update_guard BEFORE UPDATE ON plataforma.deployment_runs
 FOR EACH ROW EXECUTE FUNCTION plataforma.guard_deployment_run_update();
REVOKE ALL ON FUNCTION plataforma.guard_deployment_run_update() FROM PUBLIC,mastererp_app;
