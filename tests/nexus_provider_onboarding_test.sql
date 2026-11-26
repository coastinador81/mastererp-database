BEGIN;
DO $$ BEGIN
 IF to_regprocedure('integraciones.proveedor_onboarding_iniciar(uuid,text,text,text,timestamptz,character varying)') IS NULL
 OR to_regprocedure('integraciones.proveedor_onboarding_empresa(uuid)') IS NULL
 OR to_regprocedure('integraciones.proveedor_onboarding_accion(uuid,uuid,bigint,text)') IS NULL THEN
  RAISE EXCEPTION 'Missing NEXUS provider onboarding contract';END IF;
 IF has_table_privilege('mastererp_app','integraciones.proveedor_onboardings','SELECT,INSERT,UPDATE,DELETE') THEN
  RAISE EXCEPTION 'Direct provider onboarding table access leaked';END IF;
END $$;

INSERT INTO plataforma.users(id,email,display_name,status,identity_provider)
VALUES('00011200-0000-4000-8000-000000000001','nexus-onboarding@example.invalid','NEXUS onboarding','active','service');
INSERT INTO plataforma.tenants(id,code,slug,name,status)
VALUES('00011200-0000-4000-8000-000000000002','NEXUS-ONBOARD','nexus-onboard','NEXUS onboard','active');
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
SELECT '00011200-0000-4000-8000-000000000002','00011200-0000-4000-8000-000000000001',id,'active'
FROM plataforma.roles WHERE code='tenant.owner';
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
SELECT '00011200-0000-4000-8000-000000000002',id,'active' FROM plataforma.modules WHERE code='uonify.core';
INSERT INTO catalogo.monedas(codigo,nombre,decimales) VALUES('NXE','Nexus euro',2) ON CONFLICT DO NOTHING;
INSERT INTO organizacion.companies(id,tenant_id,legal_name,country_code,base_currency_code,timezone)
VALUES('00011200-0000-4000-8000-000000000003','00011200-0000-4000-8000-000000000002',
 'Loja Portugal','PT','NXE','Europe/Lisbon');
SELECT set_config('app.current_user_id','00011200-0000-4000-8000-000000000001',true),
 set_config('app.current_tenant_id','00011200-0000-4000-8000-000000000002',true),
 set_config('app.current_company_id','00011200-0000-4000-8000-000000000003',true),
 set_config('app.current_operation','integrations.provider_onboarding.start',true),
 set_config('app.correlation_id','00011200-0000-4000-8000-000000000004',true);
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE first jsonb;replayed jsonb;action jsonb;company jsonb;BEGIN
 first:=integraciones.proveedor_onboarding_iniciar('00011200-0000-4000-8000-000000000003',
  'STRIPE','CREATE_NEW',repeat('a',64),transaction_timestamp()+interval '15 minutes','nexus-onboarding-fixture');
 replayed:=integraciones.proveedor_onboarding_iniciar('00011200-0000-4000-8000-000000000003',
  'STRIPE','CREATE_NEW',repeat('b',64),transaction_timestamp()+interval '15 minutes','nexus-onboarding-fixture');
 IF first<>replayed OR first->>'status'<>'STARTED' OR first ?| array['secret_key','oauth_code','access_token','url'] THEN
  RAISE EXCEPTION 'Onboarding start is not safe and idempotent';END IF;
 company:=integraciones.proveedor_onboarding_empresa('00011200-0000-4000-8000-000000000003');
 IF company<>jsonb_build_object('legal_name','Loja Portugal','country_code','PT','currency_code','NXE') THEN
  RAISE EXCEPTION 'Company projection is invalid';END IF;
 PERFORM set_config('app.current_operation','integrations.provider_onboarding.action',true);
 action:=integraciones.proveedor_onboarding_accion('00011200-0000-4000-8000-000000000003',
  (first->>'attempt_id')::uuid,1,'acct_portugal_fixture');
 IF action->>'status'<>'ACTION_REQUIRED' OR (action->>'version')::bigint<>2 THEN
  RAISE EXCEPTION 'Onboarding action was not recorded';END IF;
 action:=integraciones.proveedor_onboarding_accion('00011200-0000-4000-8000-000000000003',
  (first->>'attempt_id')::uuid,1,'acct_portugal_fixture');
 IF (action->>'version')::bigint<>2 THEN RAISE EXCEPTION 'Action replay was not idempotent';END IF;
END $$;
ROLLBACK;
