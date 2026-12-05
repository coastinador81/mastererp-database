-- Transactional contract tests; prepared for the migrator, not executed by this change.
BEGIN;
DO $$ BEGIN
 IF has_table_privilege('mastererp_app','integraciones.proveedor_onboardings','SELECT,INSERT,UPDATE,DELETE')
 OR has_table_privilege('mastererp_app','integraciones.proveedor_pago_intentos','SELECT,INSERT,UPDATE,DELETE') THEN
  RAISE EXCEPTION 'Direct PayPal table access leaked';END IF;
 IF NOT integraciones.paypal_pais_admitido('ES') OR NOT integraciones.paypal_pais_admitido('VE')
 OR integraciones.paypal_pais_admitido('NG') OR integraciones.paypal_pais_admitido('ZZ') THEN
  RAISE EXCEPTION 'Incorrect PayPal receiving country policy';END IF;
END $$;
INSERT INTO plataforma.users(id,email,display_name,status,identity_provider)
VALUES('00016700-0000-4000-8000-000000000001','paypal-onboarding@example.invalid','NEXUS onboarding','active','service');
INSERT INTO plataforma.tenants(id,code,slug,name,status)
VALUES('00016700-0000-4000-8000-000000000002','PAYPAL-ONBOARD','paypal-onboard','NEXUS onboard','active');
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
SELECT '00016700-0000-4000-8000-000000000002','00016700-0000-4000-8000-000000000001',id,'active'
FROM plataforma.roles WHERE code='tenant.owner';
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
SELECT '00016700-0000-4000-8000-000000000002',id,'active' FROM plataforma.modules
WHERE code IN('uonify.core','digital_sales.ecommerce');
INSERT INTO catalogo.monedas(codigo,nombre,decimales) VALUES('NXE','Nexus euro',2) ON CONFLICT DO NOTHING;
INSERT INTO organizacion.companies(id,tenant_id,legal_name,country_code,base_currency_code,timezone)
VALUES('00016700-0000-4000-8000-000000000003','00016700-0000-4000-8000-000000000002',
 'Loja Portugal','ES','NXE','Europe/Lisbon');
SELECT set_config('app.current_user_id','00016700-0000-4000-8000-000000000001',true),
 set_config('app.current_tenant_id','00016700-0000-4000-8000-000000000002',true),
 set_config('app.current_company_id','00016700-0000-4000-8000-000000000003',true),
 set_config('app.current_operation','integrations.provider_onboarding.start',true),
 set_config('app.correlation_id','00016700-0000-4000-8000-000000000004',true);

SET LOCAL ROLE mastererp_app;
DO $$ DECLARE initial jsonb;replayed jsonb;connected jsonb;visible jsonb;disconnected jsonb;
 company uuid:='00016700-0000-4000-8000-000000000003';request jsonb;
BEGIN
 request:=jsonb_build_object('company_id',company,'state_hash',repeat('a',64),'key','paypal-fixture-key',
  'expires_at',transaction_timestamp()+interval '15 minutes');
 PERFORM set_config('app.current_operation','integrations.paypal.connection.start',true);
 initial:=integraciones.paypal_conexion('start',request);
 replayed:=integraciones.paypal_conexion('start',request);
 IF initial<>replayed OR initial->>'status'<>'ACTION_REQUIRED' THEN
  RAISE EXCEPTION 'PayPal start replay created another attempt';END IF;
 PERFORM set_config('app.current_operation','integrations.paypal.connection.context',true);
 BEGIN
  PERFORM integraciones.paypal_conexion('context',jsonb_build_object('company_id',company,'state_hash',repeat('b',64)));
  RAISE EXCEPTION 'Wrong state accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 PERFORM set_config('app.current_operation','integrations.paypal.connection.complete',true);
 request:=jsonb_build_object('company_id',company,'attempt_id',initial->>'attempt_id','version',initial->'version',
  'merchant_id','SELLER167TEST','ready',true,'email_confirmed',true,'payments_receivable',true,
  'consent_verified',true,'checkout_capable',true);
 connected:=integraciones.paypal_conexion('complete',request);
 IF connected->>'status'<>'CONNECTED' THEN RAISE EXCEPTION 'Verified merchant not connected';END IF;
 BEGIN
  PERFORM integraciones.paypal_conexion('complete',request);
  RAISE EXCEPTION 'Stale completion accepted';
 EXCEPTION WHEN serialization_failure THEN NULL;END;
 PERFORM set_config('app.current_operation','integrations.paypal.connection.read',true);
 visible:=integraciones.paypal_conexion('read',jsonb_build_object('company_id',company));
 IF visible ?| ARRAY['provider_account_ref','state_hash','tracking_id']
 OR visible->>'account_last4'<>'TEST' THEN RAISE EXCEPTION 'Unsafe public PayPal projection';END IF;
 PERFORM set_config('app.current_tenant_id','00016700-0000-4000-8000-000000000099',true);
 BEGIN
  PERFORM integraciones.paypal_conexion('read',jsonb_build_object('company_id',company));
  RAISE EXCEPTION 'Cross tenant access accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 PERFORM set_config('app.current_tenant_id','00016700-0000-4000-8000-000000000002',true);
 PERFORM set_config('app.current_operation','integrations.paypal.connection.disconnect',true);
 disconnected:=integraciones.paypal_conexion('disconnect',jsonb_build_object('company_id',company,'version',connected->'version'));
 IF disconnected->>'status'<>'DISCONNECTED' THEN RAISE EXCEPTION 'Disconnect failed';END IF;
 PERFORM set_config('app.current_operation','integrations.paypal.connection.complete',true);
 BEGIN
  PERFORM integraciones.paypal_conexion('complete',request||jsonb_build_object('version',disconnected->'version'));
  RAISE EXCEPTION 'Disconnected merchant reactivated by stale response';
 EXCEPTION WHEN serialization_failure THEN NULL;END;
END $$;
ROLLBACK;
