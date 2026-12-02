BEGIN;
DO $$ BEGIN
 IF to_regprocedure('integraciones.proveedor_onboarding_iniciar(uuid,text,text,text,timestamptz,character varying)') IS NULL
 OR to_regprocedure('integraciones.proveedor_onboarding_empresa(uuid)') IS NULL
 OR to_regprocedure('integraciones.proveedor_onboarding_accion(uuid,uuid,bigint,text)') IS NULL
 OR to_regprocedure('integraciones.proveedor_onboarding_resolver(uuid,text)') IS NULL
 OR to_regprocedure('integraciones.proveedor_onboarding_completar(uuid,text,text,boolean,boolean,boolean,integer)') IS NULL
 OR to_regprocedure('integraciones.proveedor_onboarding_evento(text,text,text,timestamp with time zone,boolean,boolean,boolean,integer)') IS NULL
 OR to_regprocedure('integraciones.proveedor_conexion_actual(uuid,text)') IS NULL
 OR to_regprocedure('integraciones.proveedor_conexion_reanudar(uuid,text,text,timestamp with time zone,text)') IS NULL
 OR to_regprocedure('integraciones.proveedor_conexion_desconexion_contexto(uuid,text)') IS NULL
 OR to_regprocedure('integraciones.proveedor_conexion_desconectar(uuid,text,bigint,text)') IS NULL THEN
  RAISE EXCEPTION 'Missing NEXUS provider onboarding contract';END IF;
 IF has_table_privilege('mastererp_app','integraciones.proveedor_onboardings','SELECT,INSERT,UPDATE,DELETE') THEN
  RAISE EXCEPTION 'Direct provider onboarding table access leaked';END IF;
 IF has_table_privilege('mastererp_app','integraciones.proveedor_eventos_recibidos','SELECT,INSERT,UPDATE,DELETE') THEN
  RAISE EXCEPTION 'Direct provider event table access leaked';END IF;
END $$;

INSERT INTO plataforma.users(id,email,display_name,status,identity_provider)
VALUES('00011200-0000-4000-8000-000000000001','nexus-onboarding@example.invalid','NEXUS onboarding','active','service');
INSERT INTO plataforma.tenants(id,code,slug,name,status)
VALUES('00011200-0000-4000-8000-000000000002','NEXUS-ONBOARD','nexus-onboard','NEXUS onboard','active');
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
SELECT '00011200-0000-4000-8000-000000000002','00011200-0000-4000-8000-000000000001',id,'active'
FROM plataforma.roles WHERE code='tenant.owner';
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
SELECT '00011200-0000-4000-8000-000000000002',id,'active' FROM plataforma.modules
WHERE code IN('uonify.core','digital_sales.ecommerce');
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
DO $$ DECLARE first jsonb;replayed jsonb;action jsonb;company jsonb;resumed jsonb;BEGIN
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
 PERFORM set_config('app.current_operation','integrations.provider_connection.resume',true);
 resumed:=integraciones.proveedor_conexion_reanudar('00011200-0000-4000-8000-000000000003','STRIPE',
  repeat('c',64),transaction_timestamp()+interval '15 minutes','nexus-resume-fixture');
 IF resumed->>'provider_account_ref'<>'acct_portugal_fixture' OR (resumed->>'version')::bigint<>3 THEN
  RAISE EXCEPTION 'Provider connection resume did not reuse the account';END IF;
END $$;
DO $$ DECLARE resolved jsonb;completed jsonb;event_result jsonb;connection_status jsonb;
 disconnect_context jsonb;disconnected jsonb;BEGIN
 PERFORM set_config('app.current_operation','integrations.provider_onboarding.complete',true);
 resolved:=integraciones.proveedor_onboarding_resolver('00011200-0000-4000-8000-000000000003',repeat('c',64));
 IF resolved->>'setup_mode'<>'CREATE_NEW' OR resolved->>'provider_account_ref'<>'acct_portugal_fixture' THEN
  RAISE EXCEPTION 'Onboarding state resolution failed';END IF;
 completed:=integraciones.proveedor_onboarding_completar('00011200-0000-4000-8000-000000000003',
  repeat('c',64),'acct_portugal_fixture',true,true,true,0);
 IF completed->>'status'<>'CONNECTED' OR (completed->>'version')::bigint<>4 THEN
  RAISE EXCEPTION 'Onboarding completion failed';END IF;
 completed:=integraciones.proveedor_onboarding_completar('00011200-0000-4000-8000-000000000003',
  repeat('c',64),'acct_portugal_fixture',true,true,true,0);
 IF (completed->>'version')::bigint<>4 THEN RAISE EXCEPTION 'Completion replay was not idempotent';END IF;
 PERFORM set_config('app.current_operation','integrations.provider_onboarding.webhook',true);
 event_result:=integraciones.proveedor_onboarding_evento('acct_portugal_fixture','evt_nexus_fixture_0001',
  'account.updated',transaction_timestamp(),true,true,true,0);
 IF (event_result->>'duplicate_or_stale')::boolean THEN RAISE EXCEPTION 'New event was ignored';END IF;
 event_result:=integraciones.proveedor_onboarding_evento('acct_portugal_fixture','evt_nexus_fixture_0001',
  'account.updated',transaction_timestamp(),false,false,false,2);
 IF (event_result->>'duplicate_or_stale')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'Event replay was applied';END IF;
 PERFORM set_config('app.current_operation','integrations.provider_onboarding.complete',true);
 resolved:=integraciones.proveedor_onboarding_resolver('00011200-0000-4000-8000-000000000003',repeat('c',64));
 IF resolved->>'status'<>'CONNECTED' OR (resolved->>'charges_enabled')::boolean IS NOT TRUE THEN
  RAISE EXCEPTION 'Duplicate webhook changed provider state';END IF;
 PERFORM set_config('app.current_operation','integrations.provider_connection.read',true);
 connection_status:=integraciones.proveedor_conexion_actual('00011200-0000-4000-8000-000000000003','STRIPE');
 IF connection_status->>'status'<>'CONNECTED' OR connection_status->>'account_last4'<>'ture'
 OR connection_status ? 'provider_account_ref' THEN
  RAISE EXCEPTION 'Provider connection projection is invalid';END IF;
 PERFORM set_config('app.current_operation','digital_sales.ecommerce.read',true);
 connection_status:=ventas_digitales.proveedores_pago_publicables('00011200-0000-4000-8000-000000000003');
 IF jsonb_array_length(connection_status)<>1 OR connection_status->0->>'provider_code'<>'stripe'
 OR (connection_status->0->>'charges_enabled')::boolean IS NOT TRUE THEN
  RAISE EXCEPTION 'E-commerce provider publication projection is invalid';END IF;
 PERFORM set_config('app.current_operation','integrations.provider_connection.disconnect',true);
 disconnect_context:=integraciones.proveedor_conexion_desconexion_contexto(
  '00011200-0000-4000-8000-000000000003','STRIPE');
 IF disconnect_context->>'provider_account_ref'<>'acct_portugal_fixture'
 OR disconnect_context->>'setup_mode'<>'CREATE_NEW' THEN
  RAISE EXCEPTION 'Provider disconnect context is invalid';END IF;
 disconnected:=integraciones.proveedor_conexion_desconectar('00011200-0000-4000-8000-000000000003',
  'STRIPE',(disconnect_context->>'version')::bigint,'nexus-disconnect-fixture');
 IF disconnected->>'status'<>'DISCONNECTED' THEN RAISE EXCEPTION 'Provider was not disconnected';END IF;
 disconnected:=integraciones.proveedor_conexion_desconectar('00011200-0000-4000-8000-000000000003',
  'STRIPE',(disconnect_context->>'version')::bigint,'nexus-disconnect-fixture');
 IF disconnected->>'status'<>'DISCONNECTED' THEN RAISE EXCEPTION 'Disconnect replay failed';END IF;
 PERFORM set_config('app.current_operation','integrations.provider_onboarding.webhook',true);
 event_result:=integraciones.proveedor_onboarding_evento('acct_portugal_fixture','evt_nexus_fixture_0002',
  'account.updated',transaction_timestamp(),true,true,true,0);
 IF (event_result->>'ignored_disconnected')::boolean IS NOT TRUE THEN
  RAISE EXCEPTION 'Webhook reactivated a disconnected provider';END IF;
 PERFORM set_config('app.current_operation','integrations.provider_connection.read',true);
 connection_status:=integraciones.proveedor_conexion_actual('00011200-0000-4000-8000-000000000003','STRIPE');
 IF connection_status->>'status'<>'DISCONNECTED' OR (connection_status->>'charges_enabled')::boolean THEN
  RAISE EXCEPTION 'Disconnected provider projection is invalid';END IF;
END $$;
ROLLBACK;
