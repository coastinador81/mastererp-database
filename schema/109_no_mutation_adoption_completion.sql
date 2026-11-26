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
 IF OLD.status='QUEUED' AND NEW.status='SUCCEEDED' THEN
  IF NEW.operation_mode<>'ADOPT_EXISTING'
     OR NEW.requested_by IS DISTINCT FROM plataforma.current_app_user_id()
     OR NOT plataforma.user_owns_current_tenant(NEW.tenant_id)
     OR NEW.receipt#>>'{adoption_review,strategy}'<>'NO_MUTATION'
     OR NOT NEW.receipt@>'{"steps":[{"code":"DISCOVERY_COMPLETED","status":"SUCCEEDED"}]}'::jsonb
     OR NOT NEW.receipt@>'{"steps":[{"code":"COMPARISON_REVIEWED","status":"SUCCEEDED"}]}'::jsonb
     OR NOT NEW.receipt@>'{"steps":[{"code":"NO_MUTATION_CONFIRMED","status":"SUCCEEDED"}]}'::jsonb
     OR NEW.finished_at IS NULL THEN
   RAISE EXCEPTION 'Deployment adoption completion denied' USING ERRCODE='23514';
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
