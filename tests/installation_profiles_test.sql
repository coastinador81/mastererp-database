BEGIN;
DO $$
DECLARE tenant uuid; actor uuid; company uuid; installation uuid; assessment uuid; resource_set uuid; plan uuid;
 deployment_run uuid;
 plan_hash char(64):=repeat('a',64); v_manifest jsonb;
BEGIN
 INSERT INTO plataforma.users(email,display_name) VALUES('profiles@example.invalid','Profiles Test') RETURNING id INTO actor;
 INSERT INTO plataforma.tenants(code,slug,name,tenant_type,status) VALUES('profiles-test','profiles-test','Profiles Test','business','active') RETURNING id INTO tenant;
 INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status) SELECT tenant,actor,id,'active' FROM plataforma.roles WHERE code='tenant.owner';
 INSERT INTO organizacion.companies(tenant_id,legal_name,country_code,base_currency_code,timezone)
 VALUES(tenant,'Profiles Company','PT','EUR','Europe/Lisbon') RETURNING id INTO company;
 INSERT INTO plataforma.customer_installations(tenant_id,installation_ref,environment,region,foundation_version,source_release,status)
 VALUES(tenant,'pilot-portugal','DEV','eu-west-1','1.0.0','pilot','PLANNING') RETURNING id INTO installation;
 INSERT INTO plataforma.capacity_assessments(tenant_id,installation_id,company_id,answers,recommended_profile,status,rationale,
  created_by,decided_by,decided_at) VALUES(tenant,installation,company,'{"orders_per_month":100}','STANDARD_SERVERLESS',
  'APPROVED','Known access patterns',actor,actor,now()) RETURNING id INTO assessment;
 INSERT INTO plataforma.resource_sets(tenant_id,installation_id,resource_ref,profile,isolation,contract_version)
 VALUES(tenant,installation,'standard-dedicated-1','STANDARD_SERVERLESS','DEDICATED',1) RETURNING id INTO resource_set;
 INSERT INTO plataforma.company_resource_bindings(tenant_id,company_id,installation_id,resource_set_id,status)
 VALUES(tenant,company,installation,resource_set,'PLANNED');
 v_manifest:=jsonb_build_object('schema_version','mastererp-installation-v1','installation',jsonb_build_object('ref','pilot-portugal'));
 INSERT INTO plataforma.deployment_plans(tenant_id,installation_id,assessment_id,plan_version,manifest,manifest_sha256,status,created_by)
 VALUES(tenant,installation,assessment,1,v_manifest,plan_hash,'AWAITING_APPROVAL',actor) RETURNING id INTO plan;
 PERFORM set_config('app.current_user_id',actor::text,true); PERFORM set_config('app.current_tenant_id',tenant::text,true);
 BEGIN INSERT INTO plataforma.deployment_plan_approvals(tenant_id,plan_id,plan_sha256,decision,reason,actor_user_id)
  VALUES(tenant,plan,repeat('b',64),'APPROVED','Wrong hash',actor); RAISE EXCEPTION 'Mismatched hash accepted';
  EXCEPTION WHEN foreign_key_violation OR check_violation THEN NULL; END;
 INSERT INTO plataforma.deployment_plan_approvals(tenant_id,plan_id,plan_sha256,decision,reason,actor_user_id)
 VALUES(tenant,plan,plan_hash,'APPROVED','Approved fixture',actor);
 IF (SELECT status FROM plataforma.deployment_plans WHERE id=plan)<>'APPROVED' THEN RAISE EXCEPTION 'Approval transition failed'; END IF;
 IF NOT EXISTS(SELECT 1 FROM auditoria.events WHERE entity_id=plan AND action='deployment.plan.approved'
  AND metadata->>'plan_sha256'=plan_hash::text) THEN RAISE EXCEPTION 'Approval audit is missing'; END IF;
 SET LOCAL ROLE mastererp_app;
 IF NOT EXISTS(SELECT 1 FROM plataforma.deployment_plans WHERE id=plan) THEN RAISE EXCEPTION 'Owner cannot read its plan'; END IF;
 INSERT INTO plataforma.customer_installations(tenant_id,installation_ref,environment,region,foundation_version,source_release)
 VALUES(tenant,'owner-api-write','DEV','eu-west-1','1.0.0','test');
 INSERT INTO plataforma.deployment_runs(tenant_id,plan_id,attempt,status,operation_mode,idempotency_key,
  plan_sha256,requested_by,receipt) VALUES(tenant,plan,1,'QUEUED','ADOPT_EXISTING','portugal-adopt-1',
  plan_hash,actor,'{"schema_version":"deployment-receipt-v1","adoption_review":{"strategy":"NO_MUTATION"},
  "steps":[{"code":"DISCOVERY_COMPLETED","status":"SUCCEEDED"},{"code":"COMPARISON_REVIEWED","status":"SUCCEEDED"},
  {"code":"NO_MUTATION_CONFIRMED","status":"SUCCEEDED"}]}') RETURNING id INTO deployment_run;
 IF deployment_run IS NULL THEN RAISE EXCEPTION 'Deployment run was not created'; END IF;
 BEGIN INSERT INTO plataforma.deployment_runs(tenant_id,plan_id,attempt,status,operation_mode,idempotency_key,
  plan_sha256,requested_by) VALUES(tenant,plan,2,'QUEUED','CREATE_NEW','portugal-create-2',
  repeat('b',64),actor); RAISE EXCEPTION 'Unapproved deployment hash accepted';
  EXCEPTION WHEN foreign_key_violation OR check_violation THEN NULL; END;
 RESET ROLE;
 BEGIN UPDATE plataforma.deployment_plans SET manifest=v_manifest||'{"changed":true}' WHERE id=plan;
  RAISE EXCEPTION 'Approved plan was mutable'; EXCEPTION WHEN check_violation THEN NULL; END;
 BEGIN INSERT INTO plataforma.company_resource_bindings(tenant_id,company_id,installation_id,resource_set_id,status)
  VALUES(tenant,company,installation,resource_set,'PLANNED'); RAISE EXCEPTION 'Multiple current bindings accepted';
  EXCEPTION WHEN unique_violation THEN NULL; END;
 BEGIN UPDATE plataforma.customer_installations SET status='ACTIVE' WHERE id=installation;
  RAISE EXCEPTION 'Incomplete installation was activated'; EXCEPTION WHEN check_violation THEN NULL; END;
 INSERT INTO plataforma.installation_connections(tenant_id,installation_id,connection_type,status,
  aws_account_id,aws_region,aws_role_arn,verified_at,verified_by)
 VALUES(tenant,installation,'AWS','VERIFIED','123456789012','eu-west-1',
  'arn:aws:iam::123456789012:role/MasterERPProvisioner',now(),actor);
 INSERT INTO plataforma.installation_connections(tenant_id,installation_id,connection_type,status,
  github_installation_id,github_owner,verified_at,verified_by)
 VALUES(tenant,installation,'GITHUB','VERIFIED',123456,'customer-org',now(),actor);
 INSERT INTO plataforma.installation_repositories(tenant_id,installation_id,repository_type,
  github_owner,repository_name,status,workflow_verified_at)
 SELECT tenant,installation,kind,'customer-org','mastererp-'||lower(kind),'READY',now()
 FROM unnest(ARRAY['PLATFORM','INFRASTRUCTURE','DATABASE','DOCUMENTATION']) kind;
 INSERT INTO plataforma.installation_validation_evidence(tenant_id,installation_id,evidence_type,
  status,receipt_ref,checked_at,checked_by)
 SELECT tenant,installation,kind,'PASSED','receipt:'||lower(kind),now(),actor
 FROM unnest(ARRAY['FUNCTIONAL','ISOLATION','BACKUP_RESTORE','ACCESS']) kind;
 UPDATE plataforma.deployment_runs SET status='SUCCEEDED',started_at=now(),finished_at=now() WHERE id=deployment_run;
 IF NOT COALESCE((plataforma.installation_activation_readiness(installation)->>'ready')::boolean,false) THEN
  RAISE EXCEPTION 'Complete installation was not ready'; END IF;
 UPDATE plataforma.customer_installations SET status='ACTIVE' WHERE id=installation;
 IF (SELECT status FROM plataforma.customer_installations WHERE id=installation)<>'ACTIVE' THEN
  RAISE EXCEPTION 'Ready installation was not activated'; END IF;
END $$;
ROLLBACK;
