BEGIN;
INSERT INTO plataforma.roles(code,name) VALUES('qa-po-unified-sql','Unified purchase order status SQL fixture');
INSERT INTO plataforma.role_permissions(role_id,permission_code) SELECT r.id,p.code FROM plataforma.roles r CROSS JOIN plataforma.permissions p WHERE r.code='qa-po-unified-sql' AND p.code IN ('administration.parties.read','administration.parties.write','administration.purchases.read','administration.purchases.write','catalog.suppliers.read','catalog.suppliers.write','catalog.inventory.write');
INSERT INTO plataforma.users(id,email,display_name) VALUES('00013501-0000-0000-0000-000000000001','qa-po-unified@example.invalid','Unified PO status test');
INSERT INTO plataforma.tenants(id,code,slug,name,status) VALUES
 ('00013502-0000-0000-0000-000000000001','qa-po-unified','qa-po-unified','Unified PO status test','active'),
 ('00013502-0000-0000-0000-000000000002','qa-po-unified-b','qa-po-unified-b','Unified PO status other tenant','active');
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
 SELECT '00013502-0000-0000-0000-000000000001','00013501-0000-0000-0000-000000000001',id,'active' FROM plataforma.roles WHERE code='qa-po-unified-sql';
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
 SELECT '00013502-0000-0000-0000-000000000001',id,'active' FROM plataforma.modules WHERE code IN ('erp.finance','erp.catalog');
INSERT INTO organizacion.companies(id,tenant_id,legal_name,country_code,base_currency_code,timezone) VALUES
 ('00013503-0000-0000-0000-000000000001','00013502-0000-0000-0000-000000000001','Unified PO status test','US','USD','UTC'),
 ('00013503-0000-0000-0000-000000000002','00013502-0000-0000-0000-000000000002','Unified PO other tenant','US','USD','UTC');
SELECT set_config('app.current_user_id','00013501-0000-0000-0000-000000000001',true),
 set_config('app.current_tenant_id','00013502-0000-0000-0000-000000000001',true),
 set_config('app.correlation_id','00013504-0000-0000-0000-000000000001',true);
-- Canonical spelling and the legacy masculine spelling.
DO $$ BEGIN
 IF administracion.estado_orden_compra_normalizar('Completado')<>'completada' OR administracion.estado_orden_compra_normalizar('aprobado')<>'aprobada'
 OR administracion.estado_orden_compra_normalizar('enviado')<>'enviada' OR administracion.estado_orden_compra_normalizar('Tránsito')<>'transito'
 OR administracion.estado_orden_compra_normalizar('Recepción')<>'recepcion' OR administracion.estado_orden_compra_normalizar('cancelada') IS NOT NULL
 OR operaciones.recepcion_estado_masculino('completada')<>'completado' OR operaciones.recepcion_estado_masculino('recibida')<>'recibida' THEN
  RAISE EXCEPTION 'Status spelling map broken'; END IF;
 IF (SELECT relkind FROM pg_class WHERE oid='operaciones.orden_compra_recepcion_estado'::regclass)<>'v' THEN
  RAISE EXCEPTION 'Legacy name is not the compatibility view'; END IF;
END $$;
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE supplier jsonb; request jsonb; purchase_order jsonb; second_order jsonb; result jsonb; body jsonb; caught boolean;
 company uuid:='00013503-0000-0000-0000-000000000001'; po uuid; status text;
BEGIN
 IF current_user<>'mastererp_app' THEN RAISE EXCEPTION 'Wrong effective role'; END IF;
 PERFORM set_config('app.current_operation','administration.proveedor.create',true);
 supplier:=administracion.party_write_v2(company,'proveedor','create',NULL,'qa-po-unified-supplier','QA unified supplier',NULL,'qa-po-unified-supplier');
 body:=jsonb_build_object('proveedor_id',supplier->>'id','fecha','2026-11-28','moneda','USD','tipo_cambio','1',
 'cambio_fecha','2026-11-28','cambio_fuente','misma moneda','numero','QA-PO-UNIFIED-REQUEST',
 'lineas',jsonb_build_array(jsonb_build_object('descripcion','QA item','cantidad','3','precio_unitario','10')));
 PERFORM set_config('app.current_operation','administracion.documento.solicitud_compra.crear',true);
 request:=administracion.purchase_write(company,'solicitud_compra',NULL,NULL,'qa-po-unified-request',body);
 PERFORM set_config('app.current_operation','administracion.documento.orden_compra.crear',true);
 purchase_order:=administracion.purchase_write(company,'orden_compra',NULL,NULL,'qa-po-unified-order',
  body||jsonb_build_object('origen_id',request->>'id','numero','QA-PO-UNIFIED-ORDER'));
 PERFORM set_config('app.current_operation','administracion.documento.solicitud_compra.crear',true);
 second_order:=administracion.purchase_write(company,'solicitud_compra',NULL,NULL,'qa-po-unified-request-2',body||jsonb_build_object('numero','QA-PO-UNIFIED-REQUEST-2'));
 PERFORM set_config('app.current_operation','administracion.documento.orden_compra.crear',true);
 second_order:=administracion.purchase_write(company,'orden_compra',NULL,NULL,'qa-po-unified-order-2',
  body||jsonb_build_object('origen_id',second_order->>'id','numero','QA-PO-UNIFIED-ORDER-2'));
 po:=(purchase_order->>'id')::uuid;
 -- purchase_read exposes estado_version (0 = no stored status yet).
 IF (purchase_order->>'estado_version')::bigint<>0 THEN RAISE EXCEPTION 'estado_version missing'; END IF;
 -- Compatibility reader: no stored row falls back to the Finance status, masculine.
 PERFORM set_config('app.current_operation','administration.purchase.read',true);
 result:=operaciones.recepcion_orden_estado_leer(company,po,'enviada');
 IF result->>'status'<>'enviado' OR (result->>'version')::bigint<>0 THEN RAISE EXCEPTION 'Compat fallback read broken: %',result; END IF;
 -- Inventory path needs its own operation context.
 caught:=false;
 BEGIN PERFORM administracion.purchase_order_status_change(company,po,'transito',0,'inventario');
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Inventory change without context accepted'; END IF;
 PERFORM set_config('app.current_operation','operations.inventory.receipts.update',true);
 -- Finance origin cannot be used from the Inventory context.
 caught:=false;
 BEGIN PERFORM administracion.purchase_order_status_change(company,po,'transito',0,'finanzas');
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Origin/context mismatch accepted'; END IF;
 result:=administracion.purchase_order_status_change(company,po,'transito',0,'inventario');
 IF result->>'estado'<>'transito' OR (result->>'estado_version')::bigint<>1 THEN RAISE EXCEPTION 'Inventory change not persisted: %',result; END IF;
 -- Stale version is a serialization failure (Lambdas answer 409).
 caught:=false;
 BEGIN PERFORM administracion.purchase_order_status_change(company,po,'recepcion',0,'inventario');
 EXCEPTION WHEN serialization_failure THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Stale version accepted'; END IF;
 -- Any state may follow any state, Completada included, through the legacy wrapper as well.
 result:=operaciones.recepcion_orden_estado_actualizar(company,po,'transito','completado',1);
 IF result->>'status'<>'completado' OR (result->>'version')::bigint<>2 THEN RAISE EXCEPTION 'Compat update broken: %',result; END IF;
 IF (administracion.purchase_read(company,'orden_compra',po)->>'estado')<>'completada' THEN RAISE EXCEPTION 'Unified status not shared'; END IF;
 IF (SELECT count(*) FROM jsonb_array_elements(administracion.purchase_order_list_by_status(company,'completada')) x WHERE x->>'id'=po::text)<>1 THEN
  RAISE EXCEPTION 'Compras does not see the Inventory completion'; END IF;
 result:=operaciones.recepcion_orden_estado_actualizar(company,po,'completado','aprobado',2);
 IF result->>'status'<>'aprobado' THEN RAISE EXCEPTION 'Backward change rejected'; END IF;
 result:=operaciones.recepcion_orden_estado_leer(company,po,'borrador');
 IF result->>'status'<>'aprobado' OR (result->>'version')::bigint<>3 THEN RAISE EXCEPTION 'Compat read ignores unified row: %',result; END IF;
 caught:=false;
 BEGIN PERFORM operaciones.recepcion_orden_estado_actualizar(company,po,'aprobado','cancelado',3);
 EXCEPTION WHEN invalid_parameter_value THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Unknown legacy status accepted'; END IF;
 -- Finance keeps its command and context; history records the module.
 PERFORM set_config('app.current_operation','administracion.documento.orden_compra.estado',true);
 result:=administracion.purchase_order_status_set(company,po,'recibida');
 IF result->>'estado'<>'recibida' OR (result->>'estado_version')::bigint<>4 THEN RAISE EXCEPTION 'Finance command broken: %',result; END IF;
 IF (SELECT string_agg(origen_modulo||':'||estado_nuevo,',' ORDER BY creado_en,estado_nuevo) FROM administracion.historial_estados_orden_compra WHERE documento_id=po)
  IS DISTINCT FROM 'inventario:aprobada,inventario:completada,finanzas:recibida,inventario:transito' THEN
  RAISE EXCEPTION 'History origin wrong: %',(SELECT string_agg(origen_modulo||':'||estado_nuevo,',' ORDER BY creado_en,estado_nuevo) FROM administracion.historial_estados_orden_compra WHERE documento_id=po); END IF;
 -- Unknown order / other tenant company.
 PERFORM set_config('app.current_operation','operations.inventory.receipts.update',true);
 caught:=false;
 BEGIN PERFORM administracion.purchase_order_status_change(company,(request->>'id')::uuid,'enviada',NULL,'inventario');
 EXCEPTION WHEN no_data_found THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Purchase request accepted as order'; END IF;
 caught:=false;
 BEGIN PERFORM administracion.purchase_order_status_change('00013503-0000-0000-0000-000000000002',po,'enviada',NULL,'inventario');
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Cross-tenant status change accepted'; END IF;
 IF has_function_privilege('mastererp_app','administracion.purchase_order_status_import_legacy(regclass)','EXECUTE')
 OR has_table_privilege('mastererp_app','operaciones.orden_compra_recepcion_estado','SELECT') THEN
  RAISE EXCEPTION 'Legacy importer or view leaked to the app role'; END IF;
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;
RESET ROLE;
-- Legacy import: a newer legacy value wins, unknown orders are skipped, history marks 'migracion'.
CREATE TEMP TABLE qa_legacy_receipts(company_id uuid,purchase_order_id uuid,status text,version bigint,updated_by uuid,updated_at timestamptz);
INSERT INTO qa_legacy_receipts
 SELECT empresa_id,id,'completado',5,'00013501-0000-0000-0000-000000000001'::uuid,clock_timestamp()+interval '1 minute'
 FROM administracion.documentos WHERE empresa_id='00013503-0000-0000-0000-000000000001' AND numero='QA-PO-UNIFIED-ORDER-2'
 UNION ALL SELECT empresa_id,id,'enviado',1,'00013501-0000-0000-0000-000000000001'::uuid,transaction_timestamp()-interval '1 day'
 FROM administracion.documentos WHERE empresa_id='00013503-0000-0000-0000-000000000001' AND numero='QA-PO-UNIFIED-ORDER'
 UNION ALL SELECT '00013503-0000-0000-0000-000000000001'::uuid,'00013599-0000-0000-0000-000000000001'::uuid,'recibida',1,'00013501-0000-0000-0000-000000000001'::uuid,now();
DO $$ DECLARE result jsonb; BEGIN
 result:=administracion.purchase_order_status_import_legacy('pg_temp.qa_legacy_receipts'::regclass);
 IF result<>'{"migrated":1,"updated":0,"skipped":2}'::jsonb THEN RAISE EXCEPTION 'Legacy import counts: %',result; END IF;
 IF (SELECT e.estado||':'||e.version FROM administracion.estados_orden_compra e JOIN administracion.documentos d ON d.id=e.documento_id
  WHERE d.numero='QA-PO-UNIFIED-ORDER-2' AND d.empresa_id='00013503-0000-0000-0000-000000000001')<>'completada:1' THEN
  RAISE EXCEPTION 'Legacy row not migrated'; END IF;
 IF NOT EXISTS(SELECT 1 FROM administracion.historial_estados_orden_compra h JOIN administracion.documentos d ON d.id=h.documento_id
  WHERE d.numero='QA-PO-UNIFIED-ORDER-2' AND h.origen_modulo='migracion' AND h.estado_anterior='borrador' AND h.estado_nuevo='completada') THEN
  RAISE EXCEPTION 'Legacy history missing'; END IF;
 -- The older legacy value did not overwrite the newer unified one.
 IF (SELECT estado FROM administracion.estados_orden_compra e JOIN administracion.documentos d ON d.id=e.documento_id
  WHERE d.numero='QA-PO-UNIFIED-ORDER' AND d.empresa_id='00013503-0000-0000-0000-000000000001')<>'recibida' THEN
  RAISE EXCEPTION 'Older legacy value overwrote unified status'; END IF;
 IF current_setting('app.current_tenant_id',true)<>'00013502-0000-0000-0000-000000000001' THEN RAISE EXCEPTION 'Import leaked context'; END IF;
 IF (SELECT status FROM operaciones.orden_compra_recepcion_estado v JOIN administracion.documentos d ON d.id=v.purchase_order_id
  WHERE d.numero='QA-PO-UNIFIED-ORDER-2')<>'completado' THEN RAISE EXCEPTION 'Compatibility view wrong'; END IF;
END $$;
SELECT set_config('qa.po',(SELECT id::text FROM administracion.documentos WHERE empresa_id='00013503-0000-0000-0000-000000000001' AND numero='QA-PO-UNIFIED-ORDER'),true);
-- TEMP (136): with purchases.read, Finanzas or Inventario may move the status without write capabilities.
UPDATE plataforma.user_tenants SET permissions_override='{"administration.purchases.write":false}'::jsonb
 WHERE tenant_id='00013502-0000-0000-0000-000000000001';
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE po uuid; result jsonb; BEGIN
 po:=current_setting('qa.po')::uuid;
 PERFORM set_config('app.current_operation','administracion.documento.orden_compra.estado',true);
 result:=administracion.purchase_order_status_set('00013503-0000-0000-0000-000000000001',po,'completada');
 IF result->>'estado'<>'completada' THEN RAISE EXCEPTION 'Finance change without purchases.write rejected'; END IF;
END $$;
RESET ROLE;
UPDATE plataforma.user_tenants SET permissions_override='{"administration.purchases.write":false,"catalog.inventory.write":false}'::jsonb
 WHERE tenant_id='00013502-0000-0000-0000-000000000001';
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE po uuid; result jsonb; BEGIN
 po:=current_setting('qa.po')::uuid;
 PERFORM set_config('app.current_operation','operations.inventory.receipts.update',true);
 result:=operaciones.recepcion_orden_estado_actualizar('00013503-0000-0000-0000-000000000001',po,'completado','recibida',NULL);
 IF result->>'status'<>'recibida' THEN RAISE EXCEPTION 'Inventory change without write capabilities rejected'; END IF;
END $$;
RESET ROLE;
UPDATE plataforma.user_tenants SET permissions_override='{"administration.purchases.read":false,"administration.purchases.write":false,"catalog.inventory.write":false}'::jsonb
 WHERE tenant_id='00013502-0000-0000-0000-000000000001';
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE caught boolean:=false; po uuid; BEGIN
 po:=current_setting('qa.po')::uuid;
 PERFORM set_config('app.current_operation','administracion.documento.orden_compra.estado',true);
 BEGIN PERFORM administracion.purchase_order_status_set('00013503-0000-0000-0000-000000000001',po,'transito');
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'User without purchases.read changed status'; END IF;
END $$;
ROLLBACK;
