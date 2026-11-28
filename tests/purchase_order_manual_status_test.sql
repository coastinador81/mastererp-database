BEGIN;
INSERT INTO plataforma.roles(code,name) VALUES('qa-po-status-sql','Purchase order status SQL fixture');
INSERT INTO plataforma.role_permissions(role_id,permission_code) SELECT r.id,p.code FROM plataforma.roles r CROSS JOIN plataforma.permissions p WHERE r.code='qa-po-status-sql' AND p.code IN ('administration.parties.read','administration.parties.write','administration.purchases.read','administration.purchases.write','catalog.suppliers.read','catalog.suppliers.write');
INSERT INTO plataforma.users(id,email,display_name) VALUES('00013301-0000-0000-0000-000000000001','qa-po-status@example.invalid','PO status test');
INSERT INTO plataforma.tenants(id,code,slug,name,status) VALUES('00013302-0000-0000-0000-000000000001','qa-po-status','qa-po-status','PO status test','active');
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
 SELECT '00013302-0000-0000-0000-000000000001','00013301-0000-0000-0000-000000000001',id,'active' FROM plataforma.roles WHERE code='qa-po-status-sql';
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
 SELECT '00013302-0000-0000-0000-000000000001',id,'active' FROM plataforma.modules WHERE code IN ('erp.finance','erp.catalog');
INSERT INTO organizacion.companies(id,tenant_id,legal_name,country_code,base_currency_code,timezone) VALUES
 ('00013303-0000-0000-0000-000000000001','00013302-0000-0000-0000-000000000001','PO status test','US','USD','UTC'),
 ('00013303-0000-0000-0000-000000000002','00013302-0000-0000-0000-000000000001','PO status second company','US','USD','UTC');
SELECT set_config('app.current_user_id','00013301-0000-0000-0000-000000000001',true),
 set_config('app.current_tenant_id','00013302-0000-0000-0000-000000000001',true),
 set_config('app.correlation_id','00013304-0000-0000-0000-000000000001',true);
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE supplier jsonb; request jsonb; purchase_order jsonb; result jsonb; body jsonb; caught boolean;
 company uuid:='00013303-0000-0000-0000-000000000001'; status text;
BEGIN
 IF current_user<>'mastererp_app' THEN RAISE EXCEPTION 'Wrong effective role'; END IF;
 PERFORM set_config('app.current_operation','administration.proveedor.create',true);
 supplier:=administracion.party_write_v2(company,'proveedor','create',NULL,'qa-po-status-supplier','QA PO status supplier',NULL,'qa-po-status-supplier');
 body:=jsonb_build_object('proveedor_id',supplier->>'id','fecha','2026-11-28','moneda','USD','tipo_cambio','1',
 'cambio_fecha','2026-11-28','cambio_fuente','misma moneda','numero','QA-PO-STATUS-REQUEST',
 'lineas',jsonb_build_array(jsonb_build_object('descripcion','QA item','cantidad','3','precio_unitario','10')));
 PERFORM set_config('app.current_operation','administracion.documento.solicitud_compra.crear',true);
 request:=administracion.purchase_write(company,'solicitud_compra',NULL,NULL,'qa-po-status-request',body);
 PERFORM set_config('app.current_operation','administracion.documento.orden_compra.crear',true);
 purchase_order:=administracion.purchase_write(company,'orden_compra',NULL,NULL,'qa-po-status-order',
  body||jsonb_build_object('origen_id',request->>'id','numero','QA-PO-STATUS-ORDER'));
 IF purchase_order->>'estado'<>'borrador' OR (purchase_order->>'estado_manual')::boolean THEN RAISE EXCEPTION 'Computed fallback lost'; END IF;
 -- Wrong operation context is rejected.
 caught:=false;
 BEGIN PERFORM administracion.purchase_order_status_set(company,(purchase_order->>'id')::uuid,'enviada');
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Missing status operation context accepted'; END IF;
 PERFORM set_config('app.current_operation','administracion.documento.orden_compra.estado',true);
 -- Every state can be chosen manually, in any order.
 FOREACH status IN ARRAY ARRAY['transito','enviada','completada','borrador','recibida','aprobada','recepcion'] LOOP
  result:=administracion.purchase_order_status_set(company,(purchase_order->>'id')::uuid,status);
  IF result->>'estado'<>status OR (result->>'estado_manual')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'Status % not persisted',status; END IF;
 END LOOP;
 IF (SELECT count(*) FROM administracion.historial_estados_orden_compra WHERE documento_id=(purchase_order->>'id')::uuid)<>7 THEN
  RAISE EXCEPTION 'Status history incomplete'; END IF;
 IF NOT EXISTS(SELECT 1 FROM administracion.historial_estados_orden_compra WHERE documento_id=(purchase_order->>'id')::uuid
  AND estado_anterior='borrador' AND estado_nuevo='transito' AND creado_por='00013301-0000-0000-0000-000000000001') THEN
  RAISE EXCEPTION 'Status history lost actor or previous state'; END IF;
 -- Same state again is a no-op.
 result:=administracion.purchase_order_status_set(company,(purchase_order->>'id')::uuid,'recepcion');
 IF (SELECT count(*) FROM administracion.historial_estados_orden_compra WHERE documento_id=(purchase_order->>'id')::uuid)<>7 THEN
  RAISE EXCEPTION 'No-op change recorded'; END IF;
 -- The document version is untouched so suggestion sync keeps working.
 IF (result->>'version')::bigint<>(purchase_order->>'version')::bigint THEN RAISE EXCEPTION 'Document version changed'; END IF;
 IF (SELECT x->>'estado' FROM jsonb_array_elements(administracion.purchase_read(company,'orden_compra')) x WHERE x->>'id'=purchase_order->>'id')<>'recepcion' THEN
  RAISE EXCEPTION 'List does not expose manual status'; END IF;
 caught:=false;
 BEGIN PERFORM administracion.purchase_order_status_set(company,(purchase_order->>'id')::uuid,'cancelada');
 EXCEPTION WHEN invalid_parameter_value THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Unknown status accepted'; END IF;
 caught:=false;
 BEGIN PERFORM administracion.purchase_order_status_set(company,(request->>'id')::uuid,'enviada');
 EXCEPTION WHEN no_data_found THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Purchase request accepted as order'; END IF;
 caught:=false;
 BEGIN PERFORM administracion.purchase_order_status_set('00013303-0000-0000-0000-000000000002',(purchase_order->>'id')::uuid,'enviada');
 EXCEPTION WHEN no_data_found THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Cross-company status change accepted'; END IF;
 IF has_table_privilege('mastererp_app','administracion.estados_orden_compra','INSERT,UPDATE,DELETE')
 OR has_table_privilege('mastererp_app','administracion.historial_estados_orden_compra','INSERT,UPDATE,DELETE') THEN
  RAISE EXCEPTION 'Direct DML leaked'; END IF;
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;
RESET ROLE;
UPDATE plataforma.user_tenants SET permissions_override='{"administration.purchases.write":false}'::jsonb
 WHERE tenant_id='00013302-0000-0000-0000-000000000001';
SELECT set_config('app.current_tenant_id','00013302-0000-0000-0000-000000000001',true);
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE target uuid; result jsonb; BEGIN
 IF current_user<>'mastererp_app' THEN RAISE EXCEPTION 'Wrong effective role'; END IF;
 SELECT x->>'id' INTO target FROM jsonb_array_elements(administracion.purchase_read('00013303-0000-0000-0000-000000000001','orden_compra')) x LIMIT 1;
 PERFORM set_config('app.current_operation','administracion.documento.orden_compra.estado',true);
 -- TEMP: todos los usuarios pueden cambiar estado (136).
 result:=administracion.purchase_order_status_set('00013303-0000-0000-0000-000000000001',target,'completada');
 IF result->>'estado'<>'completada' THEN RAISE EXCEPTION 'Read-only user could not change status'; END IF;
END $$;
ROLLBACK;
