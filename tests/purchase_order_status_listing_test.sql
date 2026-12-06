BEGIN;
INSERT INTO plataforma.roles(code,name) VALUES('qa-po-listing-sql','Purchase order listing SQL fixture');
INSERT INTO plataforma.role_permissions(role_id,permission_code) SELECT r.id,p.code FROM plataforma.roles r CROSS JOIN plataforma.permissions p WHERE r.code='qa-po-listing-sql' AND p.code IN ('administration.parties.read','administration.parties.write','administration.purchases.read','administration.purchases.write','catalog.suppliers.read','catalog.suppliers.write');
INSERT INTO plataforma.users(id,email,display_name) VALUES('00013401-0000-0000-0000-000000000001','qa-po-listing@example.invalid','PO listing test');
INSERT INTO plataforma.tenants(id,code,slug,name,status) VALUES('00013402-0000-0000-0000-000000000001','qa-po-listing','qa-po-listing','PO listing test','active');
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
 SELECT '00013402-0000-0000-0000-000000000001','00013401-0000-0000-0000-000000000001',id,'active' FROM plataforma.roles WHERE code='qa-po-listing-sql';
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
 SELECT '00013402-0000-0000-0000-000000000001',id,'active' FROM plataforma.modules WHERE code IN ('erp.finance','erp.catalog');
INSERT INTO organizacion.companies(id,tenant_id,legal_name,country_code,base_currency_code,timezone) VALUES
 ('00013403-0000-0000-0000-000000000001','00013402-0000-0000-0000-000000000001','PO listing test','US','USD','UTC'),
 ('00013403-0000-0000-0000-000000000002','00013402-0000-0000-0000-000000000001','PO listing second company','US','USD','UTC');
SELECT set_config('app.current_user_id','00013401-0000-0000-0000-000000000001',true),
 set_config('app.current_tenant_id','00013402-0000-0000-0000-000000000001',true),
 set_config('app.correlation_id','00013404-0000-0000-0000-000000000001',true);
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE supplier jsonb; request1 jsonb; request2 jsonb; request3 jsonb; order1 jsonb; order2 jsonb; order3 jsonb; body jsonb; caught boolean; result jsonb;
 company uuid:='00013403-0000-0000-0000-000000000001';
BEGIN
 IF current_user<>'mastererp_app' THEN RAISE EXCEPTION 'Wrong effective role'; END IF;
 PERFORM set_config('app.current_operation','administration.proveedor.create',true);
 supplier:=administracion.party_write_v2(company,'proveedor','create',NULL,'qa-po-listing-supplier','QA PO listing supplier',NULL,'qa-po-listing-supplier');
 body:=jsonb_build_object('proveedor_id',supplier->>'id','fecha','2026-11-28','moneda','USD','tipo_cambio','1',
 'cambio_fecha','2026-11-28','cambio_fuente','misma moneda','numero','QA-LIST-REQUEST',
 'lineas',jsonb_build_array(jsonb_build_object('descripcion','QA item','cantidad','2','precio_unitario','5')));
 PERFORM set_config('app.current_operation','administracion.documento.solicitud_compra.crear',true);
 request1:=administracion.purchase_write(company,'solicitud_compra',NULL,NULL,'qa-list-request-1',body||'{"numero":"QA-LIST-R1"}');
 request2:=administracion.purchase_write(company,'solicitud_compra',NULL,NULL,'qa-list-request-2',body||'{"numero":"QA-LIST-R2"}');
 request3:=administracion.purchase_write(company,'solicitud_compra',NULL,NULL,'qa-list-request-3',body||'{"numero":"QA-LIST-R3"}');
 PERFORM set_config('app.current_operation','administracion.documento.orden_compra.crear',true);
 order1:=administracion.purchase_write(company,'orden_compra',NULL,NULL,'qa-list-order-1',body||jsonb_build_object('origen_id',request1->>'id','numero','QA-LIST-O1'));
 order2:=administracion.purchase_write(company,'orden_compra',NULL,NULL,'qa-list-order-2',body||jsonb_build_object('origen_id',request2->>'id','numero','QA-LIST-O2'));
 order3:=administracion.purchase_write(company,'orden_compra',NULL,NULL,'qa-list-order-3',body||jsonb_build_object('origen_id',request3->>'id','numero','QA-LIST-O3'));
 -- Nothing is completed yet.
 IF jsonb_array_length(administracion.purchase_order_list_by_status(company,'completada'))<>0 THEN RAISE EXCEPTION 'Unexpected completed orders'; END IF;
 IF jsonb_array_length(administracion.purchase_order_list_by_status(company,'borrador'))<>3 THEN RAISE EXCEPTION 'Computed fallback not filterable'; END IF;
 PERFORM set_config('app.current_operation','administracion.documento.orden_compra.estado',true);
 PERFORM administracion.purchase_order_status_set(company,(order1->>'id')::uuid,'completada');
 PERFORM administracion.purchase_order_status_set(company,(order3->>'id')::uuid,'completada');
 PERFORM administracion.purchase_order_status_set(company,(order2->>'id')::uuid,'transito');
 result:=administracion.purchase_order_list_by_status(company,'completada');
 IF jsonb_array_length(result)<>2 OR EXISTS(SELECT 1 FROM jsonb_array_elements(result) x WHERE x->>'estado'<>'completada' OR x->>'clase'<>'orden_compra') THEN
  RAISE EXCEPTION 'Completed listing wrong'; END IF;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(result) x WHERE (x->>'numero')=(order1->>'numero') AND x->>'proveedor'='QA PO listing supplier' AND x->>'moneda'='USD' AND x->>'total'='10' AND x ? 'nodo' AND x ? 'fecha') THEN
  RAISE EXCEPTION 'Completed listing lacks Compras fields'; END IF;
 IF jsonb_typeof(result->0->'lineas')<>'null' THEN RAISE EXCEPTION 'List must not carry lines'; END IF;
 IF jsonb_array_length(administracion.purchase_order_list_by_status(company,'transito'))<>1 THEN RAISE EXCEPTION 'Transit listing wrong'; END IF;
 -- Keyset pagination keeps the filter.
 result:=administracion.purchase_order_list_by_status(company,'completada',1);
 IF jsonb_array_length(result)<>1 THEN RAISE EXCEPTION 'Limit ignored'; END IF;
 IF jsonb_array_length(administracion.purchase_order_list_by_status(company,'completada',5,(result->0->>'id')::uuid))<>1 THEN RAISE EXCEPTION 'Keyset page wrong'; END IF;
 -- purchase_read keeps listing everything and exposing the same state.
 IF jsonb_array_length(administracion.purchase_read(company,'orden_compra'))<>3 THEN RAISE EXCEPTION 'purchase_read changed'; END IF;
 caught:=false;
 BEGIN PERFORM administracion.purchase_order_list_by_status(company,'cancelada');
 EXCEPTION WHEN invalid_parameter_value THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Unknown status filter accepted'; END IF;
 caught:=false;
 BEGIN PERFORM administracion.purchase_order_list_by_status(company,NULL);
 EXCEPTION WHEN invalid_parameter_value THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Null status filter accepted'; END IF;
 -- Another company of the same tenant sees nothing.
 IF jsonb_array_length(administracion.purchase_order_list_by_status('00013403-0000-0000-0000-000000000002','completada'))<>0 THEN RAISE EXCEPTION 'Cross-company listing leaked'; END IF;
 caught:=false;
 BEGIN PERFORM administracion.purchase_read_filtered(company,'orden_compra',NULL,25,NULL,'completada');
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Private filtered reader exposed'; END IF;
END $$;
RESET ROLE;
UPDATE plataforma.user_tenants SET permissions_override='{"administration.purchases.read":false}'::jsonb
 WHERE tenant_id='00013402-0000-0000-0000-000000000001';
SELECT set_config('app.current_tenant_id','00013402-0000-0000-0000-000000000001',true);
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE caught boolean:=false; BEGIN
 IF current_user<>'mastererp_app' THEN RAISE EXCEPTION 'Wrong effective role'; END IF;
 BEGIN PERFORM administracion.purchase_order_list_by_status('00013403-0000-0000-0000-000000000001','completada');
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'User without read permission listed orders'; END IF;
END $$;
ROLLBACK;
