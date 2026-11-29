BEGIN;
-- 139: cost review of Ecommerce purchase orders. A plain tenant member (TEMP rule) compares order lines
-- with the catalog cost, keeps or updates the catalog cost_price, and the decision is final.
INSERT INTO plataforma.roles(code,name) VALUES
 ('qa-ecom-cost-buyer','Ecommerce cost buyer fixture'),('qa-ecom-cost-member','Ecommerce cost plain member fixture');
INSERT INTO plataforma.role_permissions(role_id,permission_code) SELECT r.id,p.code FROM plataforma.roles r CROSS JOIN plataforma.permissions p
 WHERE r.code='qa-ecom-cost-buyer' AND p.code IN ('administration.parties.read','administration.parties.write','administration.purchases.read','administration.purchases.write','catalog.suppliers.read','catalog.suppliers.write');
INSERT INTO plataforma.users(id,email,display_name) VALUES
 ('00013901-0000-0000-0000-000000000001','qa-ecom-cost-buyer@example.invalid','Ecommerce cost buyer'),
 ('00013901-0000-0000-0000-000000000002','qa-ecom-cost-member@example.invalid','Ecommerce cost member'),
 ('00013901-0000-0000-0000-000000000003','qa-ecom-cost-outsider@example.invalid','Ecommerce cost outsider');
INSERT INTO plataforma.tenants(id,code,slug,name,status) VALUES
 ('00013902-0000-0000-0000-000000000001','qa-ecom-cost','qa-ecom-cost','Ecommerce cost test','active'),
 ('00013902-0000-0000-0000-000000000002','qa-ecom-cost-other','qa-ecom-cost-other','Ecommerce cost other tenant','active');
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
 SELECT '00013902-0000-0000-0000-000000000001','00013901-0000-0000-0000-000000000001',id,'active' FROM plataforma.roles WHERE code='qa-ecom-cost-buyer';
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
 SELECT '00013902-0000-0000-0000-000000000001','00013901-0000-0000-0000-000000000002',id,'active' FROM plataforma.roles WHERE code='qa-ecom-cost-member';
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
 SELECT '00013902-0000-0000-0000-000000000002','00013901-0000-0000-0000-000000000003',id,'active' FROM plataforma.roles WHERE code='qa-ecom-cost-member';
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
 SELECT '00013902-0000-0000-0000-000000000001',id,'active' FROM plataforma.modules WHERE code IN ('erp.finance','erp.catalog');
INSERT INTO organizacion.companies(id,tenant_id,legal_name,country_code,base_currency_code,timezone) VALUES
 ('00013903-0000-0000-0000-000000000001','00013902-0000-0000-0000-000000000001','Ecommerce cost test','US','USD','UTC'),
 ('00013903-0000-0000-0000-000000000003','00013902-0000-0000-0000-000000000002','Ecommerce cost other tenant company','US','USD','UTC');
-- Catalog products (cost in atributos.cost_price / pricing_currency, as the catalog editor stores them).
INSERT INTO catalogo.productos(id,tenant_id,codigo,nombre,precio,atributos) VALUES
 ('00013905-0000-0000-0000-000000000001','00013902-0000-0000-0000-000000000001','QA-C1','QA igual',9,'{"cost_price":5,"pricing_currency":"USD"}'),
 ('00013905-0000-0000-0000-000000000002','00013902-0000-0000-0000-000000000001','QA-C2','QA menor en catalogo',9,'{"cost_price":4,"pricing_currency":"USD","profit_margin":30}'),
 ('00013905-0000-0000-0000-000000000003','00013902-0000-0000-0000-000000000001','QA-C3','QA mayor en catalogo',9,'{"cost_price":6}'),
 ('00013905-0000-0000-0000-000000000004','00013902-0000-0000-0000-000000000001','QA-C4','QA sin costo',9,'{"pricing_currency":"USD"}'),
 ('00013905-0000-0000-0000-000000000005','00013902-0000-0000-0000-000000000001','QA-C5','QA VES igual',9,'{"cost_price":180,"pricing_currency":"VES"}'),
 ('00013905-0000-0000-0000-000000000006','00013902-0000-0000-0000-000000000001','QA-C6','QA EUR sin tasa',9,'{"cost_price":5,"pricing_currency":"EUR"}'),
 ('00013905-0000-0000-0000-000000000007','00013902-0000-0000-0000-000000000001','QA-C7','QA VES distinto',9,'{"cost_price":170,"pricing_currency":"VES"}');
-- Deterministic rates inside this rolled-back transaction: USD/VES=36 is the newest one, EUR/VES is unknown.
DELETE FROM catalogo.tasas_cambio WHERE moneda_base='EUR' AND moneda_cotizada='VES';
INSERT INTO catalogo.tasas_cambio(moneda_base,moneda_cotizada,fecha_valor,fuente,tasa) VALUES('USD','VES',CURRENT_DATE+3650,'QA 139',36);
CREATE TEMP TABLE qa_ecom_cost(name text PRIMARY KEY,id uuid) ON COMMIT DROP;
GRANT ALL ON qa_ecom_cost TO mastererp_app;
SELECT set_config('app.current_user_id','00013901-0000-0000-0000-000000000001',true),
 set_config('app.current_tenant_id','00013902-0000-0000-0000-000000000001',true),
 set_config('app.correlation_id','00013904-0000-0000-0000-000000000001',true);
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE supplier jsonb; base jsonb; req jsonb; ord jsonb; company uuid:='00013903-0000-0000-0000-000000000001';
 l jsonb:=jsonb_build_array(); i int; lines jsonb[];
BEGIN
 PERFORM set_config('app.current_operation','administration.proveedor.create',true);
 supplier:=administracion.party_write_v2(company,'proveedor','create',NULL,'qa-ecom-cost-supplier','QA Ecommerce cost supplier',NULL,'qa-ecom-cost-supplier');
 base:=jsonb_build_object('proveedor_id',supplier->>'id','fecha','2026-11-28','moneda','USD','tipo_cambio','1',
  'cambio_fecha','2026-11-28','cambio_fuente','misma moneda');
 lines:=ARRAY[
  -- o1: one line per state
  (SELECT jsonb_agg(jsonb_build_object('descripcion','QA linea '||n,'cantidad','1','precio_unitario','5')) FROM generate_series(1,8) n),
  -- o2: in transit, same product as o1 line 2
  jsonb_build_array(jsonb_build_object('descripcion','QA transito','cantidad','1','precio_unitario','5')),
  -- o3: the same product twice
  jsonb_build_array(jsonb_build_object('descripcion','QA dup 1','cantidad','1','precio_unitario','5'),
   jsonb_build_object('descripcion','QA dup 2','cantidad','1','precio_unitario','7'))];
 FOR i IN 1..3 LOOP
  PERFORM set_config('app.current_operation','administracion.documento.solicitud_compra.crear',true);
  req:=administracion.purchase_write(company,'solicitud_compra',NULL,NULL,'qa-ecom-cost-request-'||i,base||jsonb_build_object('numero','QA-COST-R'||i,'lineas',lines[i]));
  PERFORM set_config('app.current_operation','administracion.documento.orden_compra.crear',true);
  ord:=administracion.purchase_write(company,'orden_compra',NULL,NULL,'qa-ecom-cost-order-'||i,base||jsonb_build_object('origen_id',req->>'id','numero','QA-COST-O'||i,'lineas',lines[i]));
  INSERT INTO qa_ecom_cost VALUES('o'||i,(ord->>'id')::uuid);
 END LOOP;
 PERFORM set_config('app.current_operation','administracion.documento.orden_compra.estado',true);
 PERFORM administracion.purchase_order_status_set(company,(SELECT id FROM qa_ecom_cost WHERE name='o1'),'completada');
 PERFORM administracion.purchase_order_status_set(company,(SELECT id FROM qa_ecom_cost WHERE name='o2'),'transito');
 PERFORM administracion.purchase_order_status_set(company,(SELECT id FROM qa_ecom_cost WHERE name='o3'),'completada');
END $$;
RESET ROLE;
-- Link lines to products the way the suggestion approval does (position 4 of o1 stays unlinked).
UPDATE administracion.detalles_documento l SET producto_id=m.producto_id::uuid,version=l.version+1
 FROM (VALUES('o1',1,'00013905-0000-0000-0000-000000000001'),('o1',2,'00013905-0000-0000-0000-000000000002'),
  ('o1',3,'00013905-0000-0000-0000-000000000003'),('o1',5,'00013905-0000-0000-0000-000000000004'),
  ('o1',6,'00013905-0000-0000-0000-000000000005'),('o1',7,'00013905-0000-0000-0000-000000000006'),
  ('o1',8,'00013905-0000-0000-0000-000000000007'),('o2',1,'00013905-0000-0000-0000-000000000002'),
  ('o3',1,'00013905-0000-0000-0000-000000000003'),('o3',2,'00013905-0000-0000-0000-000000000003')) m(o,pos,producto_id)
 JOIN qa_ecom_cost q ON q.name=m.o
 WHERE l.documento_id=q.id AND l.posicion=m.pos;
-- Ecommerce must not depend on Finance (TEMP rule).
UPDATE plataforma.tenant_modules SET status='suspended' WHERE tenant_id='00013902-0000-0000-0000-000000000001'
 AND module_id=(SELECT id FROM plataforma.modules WHERE code='erp.finance');
SELECT set_config('app.current_user_id','00013901-0000-0000-0000-000000000002',true),
 set_config('app.correlation_id','00013904-0000-0000-0000-000000000002',true),
 set_config('app.current_operation','',true);
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE company uuid:='00013903-0000-0000-0000-000000000001'; o1 uuid; o2 uuid; o3 uuid; list jsonb; item jsonb; detail jsonb;
 cmp jsonb; states text[]; lid jsonb; caught boolean; result jsonb; l2 text; l3 text; l8 text; l1 text; p2v bigint; p7v bigint; p3v bigint;
BEGIN
 SELECT id INTO o1 FROM qa_ecom_cost WHERE name='o1'; SELECT id INTO o2 FROM qa_ecom_cost WHERE name='o2'; SELECT id INTO o3 FROM qa_ecom_cost WHERE name='o3';
 -- List: completed orders with the cost_review summary.
 list:=ecommerce.purchase_order_list(company);
 IF jsonb_array_length(list)<>2 THEN RAISE EXCEPTION 'Completed listing wrong: %',list; END IF;
 SELECT x INTO item FROM jsonb_array_elements(list) x WHERE x->>'id'=o1::text;
 IF item->'cost_review' IS DISTINCT FROM jsonb_build_object('lineas',8,'pendientes',3,'iguales',2,'actualizados',0,'dejados',0,
   'sin_vinculo',1,'sin_costo',1,'sin_tasa',1,'alerta',true) THEN RAISE EXCEPTION 'List summary wrong: %',item->'cost_review'; END IF;
 SELECT x INTO item FROM jsonb_array_elements(list) x WHERE x->>'id'=o3::text;
 IF (item->'cost_review'->>'pendientes')::int<>2 THEN RAISE EXCEPTION 'Duplicate order summary wrong'; END IF;
 -- Detail: lines carry id/producto_id and the comparison.
 detail:=ecommerce.purchase_order_read(company,o1);
 IF jsonb_array_length(detail->'cost_lines')<>8 OR detail->'lineas'->0->>'producto_id'<>'00013905-0000-0000-0000-000000000001'
  OR detail->'lineas'->3->'producto_id'<>'null'::jsonb OR NOT (detail->'lineas'->0 ? 'id') OR (detail->>'cost_review_accionable')::boolean IS NOT TRUE THEN
  RAISE EXCEPTION 'Detail lines wrong: %',detail; END IF;
 SELECT array_agg(x->>'estado_costo' ORDER BY (x->>'posicion')::int) INTO states FROM jsonb_array_elements(detail->'cost_lines') x;
 IF states<>ARRAY['igual','diferente','diferente','sin_vinculo','sin_costo','igual','sin_tasa','diferente'] THEN
  RAISE EXCEPTION 'States wrong: %',states; END IF;
 lid:=detail->'cost_lines';
 IF lid->1->>'diferencia'<>'1' OR lid->1->>'diferencia_pct'<>'25.00' OR lid->1->>'costo_catalogo'<>'4' OR (lid->1->>'accionable')::boolean IS NOT TRUE
  OR lid->2->>'diferencia'<>'-1' OR lid->2->>'diferencia_pct'<>'-16.67' OR lid->2->>'moneda_catalogo'<>'USD'
  OR (lid->5->>'conversion')::boolean IS NOT TRUE OR lid->5->>'costo_catalogo_en_moneda_orden'<>'5' OR lid->5->>'moneda_catalogo'<>'VES'
  OR lid->7->>'costo_catalogo_en_moneda_orden'<>'4.722222' OR (lid->0->>'accionable')::boolean OR lid->3->>'producto_codigo' IS NOT NULL THEN
  RAISE EXCEPTION 'Comparison values wrong: %',lid; END IF;
 l1:=lid->0->>'linea_id'; l2:=lid->1->>'linea_id'; l3:=lid->2->>'linea_id'; l8:=lid->7->>'linea_id';
 p2v:=(lid->1->>'producto_version')::bigint; p3v:=(lid->2->>'producto_version')::bigint; p7v:=(lid->7->>'producto_version')::bigint;
 -- Compare function: same lines; a non-completed order is not actionable.
 cmp:=ecommerce.purchase_order_cost_compare(company,o1);
 IF cmp->'lineas'<>detail->'cost_lines' OR (cmp->>'accionable')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'Compare differs from detail'; END IF;
 cmp:=ecommerce.purchase_order_cost_compare(company,o2);
 IF (cmp->>'accionable')::boolean OR cmp->'lineas'->0->>'estado_costo'<>'diferente' OR (cmp->'lineas'->0->>'accionable')::boolean THEN
  RAISE EXCEPTION 'Transit order must not be actionable: %',cmp; END IF;
 -- Apply needs the operation context.
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_cost_apply(company,o1,jsonb_build_array(jsonb_build_object('line_id',l3,'action','dejar')),'qa-139-a');
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Apply without operation context'; END IF;
 PERFORM set_config('app.current_operation','ecommerce.purchases.orders.cost_review',true);
 -- Input validation.
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_cost_apply(company,o1,jsonb_build_array(jsonb_build_object('line_id',l3,'action','dejar')),NULL);
 EXCEPTION WHEN invalid_parameter_value THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Missing idempotency key accepted'; END IF;
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_cost_apply(company,o1,jsonb_build_array(jsonb_build_object('line_id',l2,'action','actualizar')),'qa-139-b');
 EXCEPTION WHEN invalid_parameter_value THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Update without product version accepted'; END IF;
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_cost_apply(company,o1,jsonb_build_array(jsonb_build_object('line_id',l2,'action','borrar')),'qa-139-c');
 EXCEPTION WHEN invalid_parameter_value THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Unknown action accepted'; END IF;
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_cost_apply(company,o1,'[]'::jsonb,'qa-139-d');
 EXCEPTION WHEN invalid_parameter_value THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Empty decisions accepted'; END IF;
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_cost_apply(company,o1,jsonb_build_array(jsonb_build_object('line_id',l1,'action','dejar')),'qa-139-e');
 EXCEPTION WHEN invalid_parameter_value THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Equal line accepted a decision'; END IF;
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_cost_apply(company,o1,jsonb_build_array(jsonb_build_object('line_id','00013999-0000-0000-0000-000000000001','action','dejar')),'qa-139-f');
 EXCEPTION WHEN no_data_found THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Foreign line accepted'; END IF;
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_cost_apply(company,o1,jsonb_build_array(jsonb_build_object('line_id',l2,'action','actualizar','expected_product_version',p2v+5)),'qa-139-g');
 EXCEPTION WHEN serialization_failure THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Stale product version accepted'; END IF;
 -- Only completed orders.
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_cost_apply(company,o2,jsonb_build_array(jsonb_build_object('line_id',
   (ecommerce.purchase_order_cost_compare(company,o2)->'lineas'->0->>'linea_id'),'action','dejar')),'qa-139-h');
 EXCEPTION WHEN object_not_in_prerequisite_state THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Non-completed order accepted a decision'; END IF;
 -- The same product cannot be updated twice in one request.
 cmp:=ecommerce.purchase_order_cost_compare(company,o3);
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_cost_apply(company,o3,(SELECT jsonb_agg(jsonb_build_object('line_id',x->>'linea_id','action','actualizar',
   'expected_product_version',(x->>'producto_version')::bigint)) FROM jsonb_array_elements(cmp->'lineas') x),'qa-139-i');
 EXCEPTION WHEN invalid_parameter_value THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Repeated product update accepted'; END IF;
 -- Bulk apply on o1: update l2 (USD), keep l3, update l8 (VES catalog, converted from USD).
 result:=ecommerce.purchase_order_cost_apply(company,o1,jsonb_build_array(
  jsonb_build_object('line_id',l2,'action','actualizar','expected_product_version',p2v),
  jsonb_build_object('line_id',l3,'action','dejar'),
  jsonb_build_object('line_id',l8,'action','actualizar','expected_product_version',p7v)),'qa-139-ok');
 SELECT array_agg(x->>'estado_costo' ORDER BY (x->>'posicion')::int) INTO states FROM jsonb_array_elements(result->'cost_lines') x;
 IF states<>ARRAY['igual','actualizado','dejado','sin_vinculo','sin_costo','igual','sin_tasa','actualizado'] OR (result->>'replayed')::boolean
  OR (result->'cost_review'->>'pendientes')::int<>0 OR (result->'cost_review'->>'alerta')::boolean OR (result->'cost_review'->>'actualizados')::int<>2 THEN
  RAISE EXCEPTION 'Apply result wrong: % %',states,result->'cost_review'; END IF;
 IF result->'cost_lines'->1->'revision'->>'costo_catalogo_antes'<>'4' OR result->'cost_lines'->1->'revision'->>'costo_catalogo_nuevo'<>'5'
  OR result->'cost_lines'->7->'revision'->>'costo_catalogo_nuevo'<>'180' OR result->'cost_lines'->2->'revision'->>'costo_catalogo_nuevo' IS NOT NULL THEN
  RAISE EXCEPTION 'Revision payload wrong: %',result->'cost_lines'; END IF;
 -- Replay with the same key returns the cached response; a different payload conflicts.
 result:=ecommerce.purchase_order_cost_apply(company,o1,jsonb_build_array(
  jsonb_build_object('line_id',l2,'action','actualizar','expected_product_version',p2v),
  jsonb_build_object('line_id',l3,'action','dejar'),
  jsonb_build_object('line_id',l8,'action','actualizar','expected_product_version',p7v)),'qa-139-ok');
 IF (result->>'replayed')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'Replay not detected'; END IF;
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_cost_apply(company,o1,jsonb_build_array(jsonb_build_object('line_id',l3,'action','dejar')),'qa-139-ok');
 EXCEPTION WHEN unique_violation THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Idempotency conflict not detected'; END IF;
 -- A decided line cannot be decided again.
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_cost_apply(company,o1,jsonb_build_array(jsonb_build_object('line_id',l3,'action','actualizar','expected_product_version',p3v)),'qa-139-again');
 EXCEPTION WHEN serialization_failure THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Decided line reopened'; END IF;
 -- The list alert is gone for o1.
 SELECT x INTO item FROM jsonb_array_elements(ecommerce.purchase_order_list(company)) x WHERE x->>'id'=o1::text;
 IF (item->'cost_review'->>'alerta')::boolean OR (item->'cost_review'->>'dejados')::int<>1 THEN RAISE EXCEPTION 'List alert not cleared'; END IF;
 -- Tables and private functions stay closed to the application role.
 caught:=false;
 BEGIN PERFORM 1 FROM ecommerce.revision_costo_orden_compra;
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Revision table exposed'; END IF;
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_cost_lines(company,o1,true);
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Private comparison exposed'; END IF;
 -- Other tenant company denied.
 caught:=false;
 BEGIN PERFORM ecommerce.purchase_order_cost_compare('00013903-0000-0000-0000-000000000003',o1);
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Foreign tenant company accepted'; END IF;
END $$;
RESET ROLE;
DO $$
DECLARE p2 catalogo.productos%ROWTYPE; p7 catalogo.productos%ROWTYPE; states text[]; caught boolean;
BEGIN
 SELECT * INTO p2 FROM catalogo.productos WHERE id='00013905-0000-0000-0000-000000000002';
 SELECT * INTO p7 FROM catalogo.productos WHERE id='00013905-0000-0000-0000-000000000007';
 -- Only cost_price changed; pricing_currency, the other attributes and the sale price stay.
 IF p2.atributos<>'{"cost_price":5,"pricing_currency":"USD","profit_margin":30}'::jsonb OR p2.precio<>9 OR p2.version<>2 THEN
  RAISE EXCEPTION 'USD product update wrong: % % %',p2.atributos,p2.precio,p2.version; END IF;
 IF p7.atributos<>'{"cost_price":180,"pricing_currency":"VES"}'::jsonb OR p7.precio<>9 OR p7.version<>2 THEN
  RAISE EXCEPTION 'VES product update wrong: %',p7.atributos; END IF;
 IF (SELECT atributos FROM catalogo.productos WHERE id='00013905-0000-0000-0000-000000000003')<>'{"cost_price":6}'::jsonb THEN
  RAISE EXCEPTION 'Kept product changed'; END IF;
 IF (SELECT count(*) FROM ecommerce.revision_costo_orden_compra WHERE tenant_id='00013902-0000-0000-0000-000000000001')<>3
  OR (SELECT count(*) FROM ecommerce.historial_costo_catalogo WHERE tenant_id='00013902-0000-0000-0000-000000000001')<>2
  OR NOT EXISTS(SELECT 1 FROM ecommerce.historial_costo_catalogo WHERE producto_id=p7.id AND costo_anterior=170 AND costo_nuevo=180
   AND moneda_catalogo='VES' AND producto_version_anterior=1 AND producto_version_nueva=2 AND actualizado_por='00013901-0000-0000-0000-000000000002') THEN
  RAISE EXCEPTION 'Revision or history rows wrong'; END IF;
 IF (SELECT count(*) FROM auditoria.events WHERE tenant_id='00013902-0000-0000-0000-000000000001' AND action='ecommerce.purchases.orders.cost_review'
  AND actor_user_id='00013901-0000-0000-0000-000000000002' AND module_code='2.3.7-purchases')<>3 THEN
  RAISE EXCEPTION 'Cost review audit wrong'; END IF;
 -- Append-only.
 caught:=false;
 BEGIN UPDATE ecommerce.revision_costo_orden_compra SET decision='actualizado' WHERE tenant_id='00013902-0000-0000-0000-000000000001';
 EXCEPTION WHEN object_not_in_prerequisite_state THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Revision rows are mutable'; END IF;
 caught:=false;
 BEGIN DELETE FROM ecommerce.historial_costo_catalogo WHERE tenant_id='00013902-0000-0000-0000-000000000001';
 EXCEPTION WHEN object_not_in_prerequisite_state THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'History rows are deletable'; END IF;
 -- Decisions are final: later catalog changes do not reopen them.
 UPDATE catalogo.productos SET atributos='{"cost_price":7}',version=version+1 WHERE id='00013905-0000-0000-0000-000000000003';
 UPDATE catalogo.productos SET atributos='{"cost_price":9,"pricing_currency":"USD"}',version=version+1 WHERE id='00013905-0000-0000-0000-000000000002';
END $$;
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE states text[]; BEGIN
 SELECT array_agg(x->>'estado_costo' ORDER BY (x->>'posicion')::int) INTO states
  FROM jsonb_array_elements(ecommerce.purchase_order_cost_compare('00013903-0000-0000-0000-000000000001',(SELECT id FROM qa_ecom_cost WHERE name='o1'))->'lineas') x;
 IF states[2]<>'actualizado' OR states[3]<>'dejado' THEN RAISE EXCEPTION 'Final decision reopened: %',states; END IF;
END $$;
RESET ROLE;
-- A user of another tenant cannot use this tenant's context.
SELECT set_config('app.current_user_id','00013901-0000-0000-0000-000000000003',true);
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE caught boolean:=false; BEGIN
 BEGIN PERFORM ecommerce.purchase_order_cost_compare('00013903-0000-0000-0000-000000000001',(SELECT id FROM qa_ecom_cost WHERE name='o1'));
 EXCEPTION WHEN insufficient_privilege THEN caught:=true; END;
 IF NOT caught THEN RAISE EXCEPTION 'Non-member compared costs'; END IF;
END $$;
RESET ROLE;
ROLLBACK;
