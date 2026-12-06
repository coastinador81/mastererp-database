BEGIN;
-- 138: Ecommerce purchase orders. A tenant member without Finance module or purchase permissions
-- (TEMP rule) lists completed orders, reads the detail and changes the status with the version check.
INSERT INTO plataforma.roles(code,name) VALUES
 ('qa-ecom-po-buyer','Ecommerce PO buyer fixture'),('qa-ecom-po-member','Ecommerce PO plain member fixture');
INSERT INTO plataforma.role_permissions(role_id,permission_code) SELECT r.id,p.code FROM plataforma.roles r CROSS JOIN plataforma.permissions p
 WHERE r.code='qa-ecom-po-buyer' AND p.code IN ('administration.parties.read','administration.parties.write','administration.purchases.read','administration.purchases.write','catalog.suppliers.read','catalog.suppliers.write');
INSERT INTO plataforma.users(id,email,display_name) VALUES
 ('00013801-0000-0000-0000-000000000001','qa-ecom-po-buyer@example.invalid','Ecommerce PO buyer'),
 ('00013801-0000-0000-0000-000000000002','qa-ecom-po-member@example.invalid','Ecommerce PO member'),
 ('00013801-0000-0000-0000-000000000003','qa-ecom-po-outsider@example.invalid','Ecommerce PO outsider');
INSERT INTO plataforma.tenants(id,code,slug,name,status) VALUES
 ('00013802-0000-0000-0000-000000000001','qa-ecom-po','qa-ecom-po','Ecommerce PO test','active'),
 ('00013802-0000-0000-0000-000000000002','qa-ecom-po-other','qa-ecom-po-other','Ecommerce PO other tenant','active');
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
 SELECT '00013802-0000-0000-0000-000000000001','00013801-0000-0000-0000-000000000001',id,'active' FROM plataforma.roles WHERE code='qa-ecom-po-buyer';
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
 SELECT '00013802-0000-0000-0000-000000000001','00013801-0000-0000-0000-000000000002',id,'active' FROM plataforma.roles WHERE code='qa-ecom-po-member';
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
 SELECT '00013802-0000-0000-0000-000000000002','00013801-0000-0000-0000-000000000003',id,'active' FROM plataforma.roles WHERE code='qa-ecom-po-member';
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
 SELECT '00013802-0000-0000-0000-000000000001',id,'active' FROM plataforma.modules WHERE code IN ('erp.finance','erp.catalog');
INSERT INTO organizacion.companies(id,tenant_id,legal_name,country_code,base_currency_code,timezone) VALUES
 ('00013803-0000-0000-0000-000000000001','00013802-0000-0000-0000-000000000001','Ecommerce PO test','US','USD','UTC'),
 ('00013803-0000-0000-0000-000000000002','00013802-0000-0000-0000-000000000001','Ecommerce PO second company','US','USD','UTC'),
 ('00013803-0000-0000-0000-000000000003','00013802-0000-0000-0000-000000000002','Ecommerce PO other tenant company','US','USD','UTC');
CREATE TEMP TABLE qa_ecom_po(name text PRIMARY KEY,id uuid) ON COMMIT DROP;
GRANT ALL ON qa_ecom_po TO mastererp_app;
-- The buyer (Finance permissions) prepares three orders: two completed, one in transit.
SELECT set_config('app.current_user_id','00013801-0000-0000-0000-000000000001',true),
 set_config('app.current_tenant_id','00013802-0000-0000-0000-000000000001',true),
 set_config('app.correlation_id','00013804-0000-0000-0000-000000000001',true);
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE supplier jsonb; body jsonb; req jsonb; ord jsonb; company uuid:='00013803-0000-0000-0000-000000000001'; i int;
BEGIN
 PERFORM set_config('app.current_operation','administration.proveedor.create',true);
 supplier:=administracion.party_write_v2(company,'proveedor','create',NULL,'qa-ecom-po-supplier','QA Ecommerce PO supplier',NULL,'qa-ecom-po-supplier');
 body:=jsonb_build_object('proveedor_id',supplier->>'id','fecha','2026-11-28','moneda','USD','tipo_cambio','1',
 'cambio_fecha','2026-11-28','cambio_fuente','misma moneda',
 'lineas',jsonb_build_array(jsonb_build_object('descripcion','QA item','cantidad','2','precio_unitario','5')));
 FOR i IN 1..3 LOOP
  PERFORM set_config('app.current_operation','administracion.documento.solicitud_compra.crear',true);
  req:=administracion.purchase_write(company,'solicitud_compra',NULL,NULL,'qa-ecom-request-'||i,body||jsonb_build_object('numero','QA-ECOM-R'||i));
  PERFORM set_config('app.current_operation','administracion.documento.orden_compra.crear',true);
  ord:=administracion.purchase_write(company,'orden_compra',NULL,NULL,'qa-ecom-order-'||i,body||jsonb_build_object('origen_id',req->>'id','numero','QA-ECOM-O'||i));
  INSERT INTO qa_ecom_po VALUES('o'||i,(ord->>'id')::uuid);
 END LOOP;
 PERFORM set_config('app.current_operation','administracion.documento.orden_compra.estado',true);
 PERFORM administracion.purchase_order_status_set(company,(SELECT id FROM qa_ecom_po WHERE name='o1'),'completada');
 PERFORM administracion.purchase_order_status_set(company,(SELECT id FROM qa_ecom_po WHERE name='o3'),'completada');
 PERFORM administracion.purchase_order_status_set(company,(SELECT id FROM qa_ecom_po WHERE name='o2'),'transito');
END $$;
RESET ROLE;
-- The tenant loses the Finance module: Ecommerce must not depend on it (TEMP rule).
UPDATE plataforma.tenant_modules SET status='suspended' WHERE tenant_id='00013802-0000-0000-0000-000000000001'
 AND module_id=(SELECT id FROM plataforma.modules WHERE code='erp.finance');
-- A plain member without any purchase permission.
SELECT set_config('app.current_user_id','00013801-0000-0000-0000-000000000002',true),
 set_config('app.correlation_id','00013804-0000-0000-0000-000000000002',true),
 set_config('app.current_operation','',true);
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE company uuid:='00013803-0000-0000-0000-000000000001'; result jsonb; detail jsonb; caught boolean; o1 uuid; o2 uuid;
BEGIN
 IF current_user<>'mastererp_app' THEN RAISE EXCEPTION 'Wrong effective role'; END IF;
 SELECT id INTO o1 FROM qa_ecom_po WHERE name='o1'; SELECT id INTO o2 FROM qa_ecom_po WHERE name='o2';
 -- Finance functions stay closed to this user.
 caught:=false;
 BEGIN PERFORM administracion.purchase_order_list_by_status(company,'completada');
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Finance listing opened unexpectedly'; END IF;
 -- Listing: only completed orders, Compras shape, no lines.
 result:=ecommerce.purchase_order_list(company);
 IF jsonb_array_length(result)<>2 OR EXISTS(SELECT 1 FROM jsonb_array_elements(result) x WHERE x->>'estado'<>'completada' OR x->>'clase'<>'orden_compra' OR x->>'company_id'<>company::text) THEN
  RAISE EXCEPTION 'Ecommerce completed listing wrong'; END IF;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(result) x WHERE x->>'numero' ~ '^OC-2026-[0-9]{6}$' AND x->>'proveedor'='QA Ecommerce PO supplier'
  AND x->>'moneda'='USD' AND x->>'total'='10' AND x ? 'nodo' AND x ? 'nodo_id' AND x ? 'fecha' AND x ? 'estado_version') THEN
  RAISE EXCEPTION 'Ecommerce listing lacks Compras fields'; END IF;
 IF jsonb_typeof(result->0->'lineas')<>'null' THEN RAISE EXCEPTION 'List must not carry lines'; END IF;
 -- Same keys as the Finance reader (135 purchase_read_filtered) plus cost_review (139).
 IF (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(result->0) k) IS DISTINCT FROM
  (SELECT array_agg(k ORDER BY k) FROM unnest(ARRAY['id','company_id','version','clase','fecha','numero','serie','proveedor_id','proveedor',
   'origen_id','origen','nodo_id','nodo','moneda','moneda_base','tipo_cambio','cambio_fecha','cambio_fuente','total','total_base',
   'estado','estado_manual','estado_actualizado_en','estado_version','editable','lineas','cost_review']) k) THEN
  RAISE EXCEPTION 'Ecommerce shape drifted from Finance'; END IF;
 -- Keyset pagination.
 result:=ecommerce.purchase_order_list(company,1);
 IF jsonb_array_length(result)<>1 THEN RAISE EXCEPTION 'Limit ignored'; END IF;
 IF jsonb_array_length(ecommerce.purchase_order_list(company,5,(result->0->>'id')::uuid))<>1 THEN RAISE EXCEPTION 'Keyset page wrong'; END IF;
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_list(company,0);
 EXCEPTION WHEN invalid_parameter_value THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Invalid limit accepted'; END IF;
 -- Detail: any status, with lines.
 detail:=ecommerce.purchase_order_read(company,o2);
 IF detail->>'estado'<>'transito' OR jsonb_array_length(detail->'lineas')<>1 OR detail->'lineas'->0->>'cantidad'<>'2' THEN
  RAISE EXCEPTION 'Ecommerce detail wrong'; END IF;
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_read(company,'00013899-0000-0000-0000-000000000001');
 EXCEPTION WHEN no_data_found THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Missing order not reported'; END IF;
 -- Other company of the same tenant: empty listing, detail not found.
 IF jsonb_array_length(ecommerce.purchase_order_list('00013803-0000-0000-0000-000000000002'))<>0 THEN RAISE EXCEPTION 'Cross-company listing leaked'; END IF;
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_read('00013803-0000-0000-0000-000000000002',o1);
 EXCEPTION WHEN no_data_found THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Cross-company detail leaked'; END IF;
 -- A company of another tenant is denied.
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_list('00013803-0000-0000-0000-000000000003');
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Foreign tenant company accepted'; END IF;
 -- Status change needs the operation context.
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_status_change(company,o1,'recepcion',1);
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Status change without operation context'; END IF;
 PERFORM set_config('app.current_operation','ecommerce.purchases.orders.estado',true);
 -- Stale version is rejected.
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_status_change(company,o1,'recepcion',7);
 EXCEPTION WHEN serialization_failure THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Stale version accepted'; END IF;
 detail:=ecommerce.purchase_order_read(company,o1);
 detail:=ecommerce.purchase_order_status_change(company,o1,'recepcion',(detail->>'estado_version')::bigint);
 IF detail->>'estado'<>'recepcion' OR (detail->>'estado_version')::bigint<>2 OR detail->>'id'<>o1::text THEN
  RAISE EXCEPTION 'Ecommerce status change wrong: %',detail; END IF;
 -- The completed listing no longer contains it; the detail still opens.
 IF jsonb_array_length(ecommerce.purchase_order_list(company))<>1 THEN RAISE EXCEPTION 'Listing ignores new status'; END IF;
 -- Unknown status.
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_status_change(company,o1,'cancelada',NULL);
 EXCEPTION WHEN invalid_parameter_value THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Unknown status accepted'; END IF;
 -- Back to completada without version (NULL skips the check).
 detail:=ecommerce.purchase_order_status_change(company,o1,'completada',NULL);
 IF detail->>'estado'<>'completada' THEN RAISE EXCEPTION 'Return to completada failed'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF (SELECT count(*) FROM administracion.historial_estados_orden_compra WHERE tenant_id='00013802-0000-0000-0000-000000000001' AND origen_modulo='ecommerce')<>2 THEN
  RAISE EXCEPTION 'Ecommerce history not recorded'; END IF;
 IF (SELECT count(*) FROM auditoria.events WHERE tenant_id='00013802-0000-0000-0000-000000000001' AND action='ecommerce.purchases.orders.estado'
  AND actor_user_id='00013801-0000-0000-0000-000000000002' AND module_code='2.3.7-purchases')<>2 THEN
  RAISE EXCEPTION 'Ecommerce audit not recorded'; END IF;
END $$;
-- A user of another tenant cannot use this tenant's context.
SELECT set_config('app.current_user_id','00013801-0000-0000-0000-000000000003',true);
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE caught boolean:=false; BEGIN
 BEGIN PERFORM ecommerce.purchase_order_list('00013803-0000-0000-0000-000000000001');
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Non-member listed orders'; END IF;
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_read_core('00013803-0000-0000-0000-000000000001',NULL,10,NULL,NULL);
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Private Ecommerce reader exposed'; END IF;
END $$;
RESET ROLE;
ROLLBACK;
