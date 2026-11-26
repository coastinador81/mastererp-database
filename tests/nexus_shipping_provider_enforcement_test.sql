BEGIN;
DO $$ BEGIN
 IF to_regprocedure('integraciones.proveedor_conexion_acreditar(text,uuid,uuid,text,text,text,text,bigint)') IS NULL
 OR to_regprocedure('transporte.metodo_entrega_vincular_proveedor(uuid,uuid,bigint,text,text)') IS NULL THEN
  RAISE EXCEPTION 'Missing NEXUS provider enforcement contract';END IF;
 IF has_table_privilege('mastererp_app','integraciones.proveedor_conexiones','INSERT,UPDATE,DELETE')
 OR has_table_privilege('mastererp_app','transporte.metodo_entrega_proveedor','INSERT,UPDATE,DELETE') THEN
  RAISE EXCEPTION 'Direct provider binding DML leaked';END IF;
 IF has_function_privilege('mastererp_app','transporte.metodo_entrega_proveedor_valido(uuid,uuid,uuid)','EXECUTE')
 OR has_function_privilege('mastererp_app','transporte.exigir_proveedor_externo_conectado()','EXECUTE') THEN
  RAISE EXCEPTION 'Internal provider guards must not be executable';END IF;
 IF NOT EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='transporte.metodos_entrega'::regclass
  AND tgname='metodos_entrega_exigir_nexus' AND NOT tgisinternal) THEN
  RAISE EXCEPTION 'External carrier activation guard is missing';END IF;
 IF NOT EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='ventas_digitales.tienda_metodos_entrega'::regclass
  AND tgname='tienda_metodos_entrega_exigir_nexus' AND NOT tgisinternal) THEN
  RAISE EXCEPTION 'External carrier publication guard is missing';END IF;
 IF pg_get_functiondef('integraciones.proveedor_conexion_acreditar(text,uuid,uuid,text,text,text,text,bigint)'::regprocedure)
  NOT LIKE '%SET activo=false%' OR pg_get_functiondef(
  'integraciones.proveedor_conexion_acreditar(text,uuid,uuid,text,text,text,text,bigint)'::regprocedure)
  NOT LIKE '%SET habilitado=false,predeterminado=false%' THEN
  RAISE EXCEPTION 'Disconnect must deactivate and unpublish external carriers';END IF;
END $$;

INSERT INTO plataforma.users(id,email,display_name,status,identity_provider)
VALUES('00011100-0000-4000-8000-000000000001','nexus-shipping@example.invalid','NEXUS shipping','active','service');
INSERT INTO plataforma.tenants(id,code,slug,name,status)
VALUES('00011100-0000-4000-8000-000000000002','NEXUS-SHIPPING','nexus-shipping','NEXUS shipping','active');
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
SELECT '00011100-0000-4000-8000-000000000002','00011100-0000-4000-8000-000000000001',id,'active'
FROM plataforma.roles WHERE code='tenant.owner';
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
SELECT '00011100-0000-4000-8000-000000000002',id,'active' FROM plataforma.modules WHERE code='erp.transport';
INSERT INTO catalogo.monedas(codigo,nombre,decimales) VALUES('TST','Test currency',2) ON CONFLICT DO NOTHING;
INSERT INTO organizacion.companies(id,tenant_id,legal_name,country_code,base_currency_code,timezone)
VALUES('00011100-0000-4000-8000-000000000003','00011100-0000-4000-8000-000000000002','NEXUS shipping','PT','TST','UTC');
INSERT INTO plataforma.control_plane_principals(id,actor_user_id,principal_arn,status)
VALUES('00011100-0000-4000-8000-000000000004','00011100-0000-4000-8000-000000000001',
 'arn:aws:iam::000000000000:role/test/nexus-shipping','ACTIVE');
INSERT INTO plataforma.control_plane_integration_grants(principal_id,tenant_id,capability,status)
VALUES('00011100-0000-4000-8000-000000000004','00011100-0000-4000-8000-000000000002',
 'integrations.provider_connections.attest','ACTIVE');
INSERT INTO transporte.metodos_entrega(id,tenant_id,empresa_id,tipo,nombre,activo,creado_por)
VALUES('00011100-0000-4000-8000-000000000005','00011100-0000-4000-8000-000000000002',
 '00011100-0000-4000-8000-000000000003','EXTERNAL_CARRIER','CTT fixture',false,
 '00011100-0000-4000-8000-000000000001');
SELECT set_config('app.current_user_id','00011100-0000-4000-8000-000000000001',true),
 set_config('app.current_tenant_id','00011100-0000-4000-8000-000000000002',true),
 set_config('app.current_company_id','00011100-0000-4000-8000-000000000003',true),
 set_config('app.correlation_id','00011100-0000-4000-8000-000000000006',true);
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE result jsonb;BEGIN
 BEGIN
  PERFORM set_config('app.current_operation','transport.delivery_methods.update',true);
  PERFORM transporte.metodo_entrega_actualizar('00011100-0000-4000-8000-000000000003',
   '00011100-0000-4000-8000-000000000005',1,'{"active":true}');
  RAISE EXCEPTION 'Unbound external carrier was activated';
 EXCEPTION WHEN check_violation THEN NULL;END;
 result:=integraciones.proveedor_conexion_acreditar('arn:aws:iam::000000000000:role/test/nexus-shipping',
  '00011100-0000-4000-8000-000000000002','00011100-0000-4000-8000-000000000003',
  'SHIPPING','CTT_EXPRESSO','nexus-connection-fixture','CONNECTED',1);
 PERFORM set_config('app.current_operation','transport.delivery_methods.bind_provider',true);
 result:=transporte.metodo_entrega_vincular_proveedor('00011100-0000-4000-8000-000000000003',
  '00011100-0000-4000-8000-000000000005',1,'CTT_EXPRESSO','nexus-connection-fixture');
 IF result->>'active'<>'false' OR result->'provider_binding'->>'status'<>'CONNECTED' THEN
  RAISE EXCEPTION 'Binding must leave the external carrier inactive';END IF;
 PERFORM set_config('app.current_operation','transport.delivery_methods.update',true);
 result:=transporte.metodo_entrega_actualizar('00011100-0000-4000-8000-000000000003',
  '00011100-0000-4000-8000-000000000005',2,'{"active":true}');
 IF result->>'active'<>'true' THEN RAISE EXCEPTION 'Connected external carrier was not activated';END IF;
 result:=integraciones.proveedor_conexion_acreditar('arn:aws:iam::000000000000:role/test/nexus-shipping',
  '00011100-0000-4000-8000-000000000002','00011100-0000-4000-8000-000000000003',
  'SHIPPING','CTT_EXPRESSO','nexus-connection-fixture','DISCONNECTED',2);
 result:=transporte.metodos_entrega_leer('00011100-0000-4000-8000-000000000003',
  '00011100-0000-4000-8000-000000000005',NULL,1);
 IF result->>'active'<>'false' THEN
  RAISE EXCEPTION 'Disconnected external carrier remained active';END IF;
 BEGIN
  PERFORM integraciones.proveedor_conexion_acreditar('arn:aws:iam::000000000000:role/test/nexus-shipping',
   '00011100-0000-4000-8000-000000000002','00011100-0000-4000-8000-000000000003',
   'SHIPPING','CTT_EXPRESSO','nexus-connection-fixture','CONNECTED',2);
  RAISE EXCEPTION 'Stale provider attestation was accepted';
 EXCEPTION WHEN serialization_failure THEN NULL;END;
END $$;
ROLLBACK;
