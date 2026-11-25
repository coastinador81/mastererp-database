CREATE OR REPLACE FUNCTION plataforma.guard_deployment_plan_immutable()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,plataforma,pg_temp AS $$
BEGIN
 IF OLD.status<>'DRAFT' AND (NEW.manifest IS DISTINCT FROM OLD.manifest OR NEW.manifest_sha256 IS DISTINCT FROM OLD.manifest_sha256
  OR NEW.installation_id IS DISTINCT FROM OLD.installation_id OR NEW.assessment_id IS DISTINCT FROM OLD.assessment_id
  OR NEW.plan_version IS DISTINCT FROM OLD.plan_version) THEN
  RAISE EXCEPTION 'Approved plan content is immutable' USING ERRCODE='23514'; END IF;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS deployment_plan_immutable ON plataforma.deployment_plans;
CREATE TRIGGER deployment_plan_immutable BEFORE UPDATE ON plataforma.deployment_plans FOR EACH ROW
 EXECUTE FUNCTION plataforma.guard_deployment_plan_immutable();
CREATE OR REPLACE FUNCTION plataforma.guard_plan_approval_state()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,plataforma,auditoria,pg_temp AS $$
DECLARE plan plataforma.deployment_plans%ROWTYPE;
BEGIN
 SELECT * INTO plan FROM plataforma.deployment_plans WHERE id=NEW.plan_id FOR UPDATE;
 IF NOT FOUND OR plan.tenant_id<>NEW.tenant_id OR plan.status<>'AWAITING_APPROVAL' OR plan.manifest_sha256<>NEW.plan_sha256 THEN
  RAISE EXCEPTION 'Plan approval does not match the pending plan' USING ERRCODE='23514'; END IF;
 IF NEW.actor_user_id IS DISTINCT FROM plataforma.current_app_user_id() OR NOT plataforma.user_owns_current_tenant(NEW.tenant_id) THEN
  RAISE EXCEPTION 'Plan approval denied' USING ERRCODE='42501'; END IF;
 UPDATE plataforma.deployment_plans SET status=NEW.decision,version=version+1 WHERE id=NEW.plan_id;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(NEW.tenant_id,NEW.actor_user_id,'1.1-tenant-onboarding','deployment_plan',NEW.plan_id,
  CASE WHEN NEW.decision='APPROVED' THEN 'deployment.plan.approved' ELSE 'deployment.plan.rejected' END,
  NULLIF(current_setting('app.correlation_id',true),'')::uuid,jsonb_build_object('plan_sha256',NEW.plan_sha256,'decision',NEW.decision));
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS deployment_plan_approval_guard ON plataforma.deployment_plan_approvals;
CREATE TRIGGER deployment_plan_approval_guard BEFORE INSERT ON plataforma.deployment_plan_approvals FOR EACH ROW
 EXECUTE FUNCTION plataforma.guard_plan_approval_state();
REVOKE ALL ON FUNCTION plataforma.guard_deployment_plan_immutable(),plataforma.guard_plan_approval_state() FROM PUBLIC,mastererp_app;
