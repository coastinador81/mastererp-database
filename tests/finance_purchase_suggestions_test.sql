BEGIN;
SET LOCAL ROLE mastererp_app;
SELECT set_config('app.current_user_id','',true),set_config('app.current_tenant_id','',true);
DO $$ BEGIN
 IF current_user<>'mastererp_app' THEN RAISE EXCEPTION 'Effective application role required'; END IF;
 IF NOT has_table_privilege(current_user,'administracion.sugerencias_compra','SELECT') THEN
  RAISE EXCEPTION 'Application read privilege missing'; END IF;
 IF has_table_privilege(current_user,'administracion.sugerencias_compra','INSERT')
 OR has_table_privilege(current_user,'administracion.sugerencias_compra','UPDATE')
 OR has_table_privilege(current_user,'administracion.sugerencias_compra','DELETE') THEN
  RAISE EXCEPTION 'Direct application writes must remain denied'; END IF;
 IF EXISTS(SELECT 1 FROM administracion.sugerencias_compra) THEN
  RAISE EXCEPTION 'Missing tenant context must reveal no suggestions'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='administracion.sugerencias_compra'::regclass) THEN
  RAISE EXCEPTION 'RLS required'; END IF;
 IF (SELECT count(*) FROM pg_trigger WHERE tgrelid='administracion.sugerencias_compra'::regclass
     AND NOT tgisinternal AND tgname IN ('proteger','conservar_recomendacion','auditar'))<>3 THEN
  RAISE EXCEPTION 'Integrity and audit triggers missing'; END IF;
END $$;
-- These fixtures run inside the surrounding test transaction and are rolled back.
INSERT INTO plataforma.roles(code,name) VALUES('qa-purchase-suggestions-114','QA purchase suggestions');
INSERT INTO plataforma.role_permissions(role_id,permission_code)
 SELECT r.id,p.code FROM plataforma.roles r CROSS JOIN plataforma.permissions p
 WHERE r.code='qa-purchase-suggestions-114' AND p.code IN ('administration.read','administration.purchases.read','administration.purchases.write','administration.purchases.approve');
INSERT INTO plataforma.users(id,email,display_name) VALUES('00011401-0000-0000-0000-000000000001','qa-suggestions-114@example.invalid','QA suggestion actor');
INSERT INTO plataforma.tenants(id,code,slug,name,status) VALUES('00011402-0000-0000-0000-000000000001','qa-suggestions-114','qa-suggestions-114','QA suggestions','active');
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
 SELECT '00011402-0000-0000-0000-000000000001','00011401-0000-0000-0000-000000000001',id,'active' FROM plataforma.roles WHERE code='qa-purchase-suggestions-114';
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
 SELECT '00011402-0000-0000-0000-000000000001',id,'active' FROM plataforma.modules WHERE code='erp.finance';
INSERT INTO organizacion.companies(id,tenant_id,legal_name,country_code,base_currency_code,timezone)
 VALUES('00011403-0000-0000-0000-000000000001','00011402-0000-0000-0000-000000000001','QA suggestions company','US','USD','UTC');
INSERT INTO organizacion.branches(id,tenant_id,company_id,code,name,branch_type,country_code)
 VALUES('00011404-0000-0000-0000-000000000001','00011402-0000-0000-0000-000000000001','00011403-0000-0000-0000-000000000001','QA-SUG-NODE','QA suggestions node','office','US');
SELECT set_config('app.current_user_id','00011401-0000-0000-0000-000000000001',true),
 set_config('app.current_tenant_id','00011402-0000-0000-0000-000000000001',true),
 set_config('app.current_company_id','00011403-0000-0000-0000-000000000001',true),
 set_config('app.current_branch_id','',true),set_config('app.correlation_id','00011409-0000-0000-0000-000000000001',true);
INSERT INTO operaciones.nodos(id,tenant_id,empresa_id,estado,creado_por)
 VALUES('00011404-0000-0000-0000-000000000001','00011402-0000-0000-0000-000000000001','00011403-0000-0000-0000-000000000001','ACTIVE','00011401-0000-0000-0000-000000000001');
INSERT INTO catalogo.terceros(id,tenant_id,codigo,nombre)
 VALUES('00011405-0000-0000-0000-000000000001','00011402-0000-0000-0000-000000000001','QA-SUG-SUP','QA suggestion supplier');
INSERT INTO catalogo.roles_tercero(tenant_id,tercero_id,rol)
 VALUES('00011402-0000-0000-0000-000000000001','00011405-0000-0000-0000-000000000001','proveedor');
INSERT INTO catalogo.proveedores_catalogo(tenant_id,tercero_id,codigo,creado_por)
 VALUES('00011402-0000-0000-0000-000000000001','00011405-0000-0000-0000-000000000001','QA-SUG-SUP','00011401-0000-0000-0000-000000000001');
INSERT INTO administracion.perfiles_tercero(tenant_id,empresa_id,tercero_id,rol)
 VALUES('00011402-0000-0000-0000-000000000001','00011403-0000-0000-0000-000000000001','00011405-0000-0000-0000-000000000001','proveedor');
INSERT INTO catalogo.productos(id,tenant_id,codigo,nombre,precio,atributos,creado_por)
 VALUES('00011406-0000-0000-0000-000000000001','00011402-0000-0000-0000-000000000001','QA-SUG-P','QA suggestion product',99,'{"cost_price":"10","pricing_currency":"USD"}','00011401-0000-0000-0000-000000000001');
INSERT INTO catalogo.producto_proveedores(tenant_id,producto_id,tercero_id)
 VALUES('00011402-0000-0000-0000-000000000001','00011406-0000-0000-0000-000000000001','00011405-0000-0000-0000-000000000001');

CREATE FUNCTION pg_temp.suggestion_reject(sql text,expected text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE actual text;
BEGIN
 BEGIN EXECUTE sql;SET CONSTRAINTS ALL IMMEDIATE;
 EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS actual=RETURNED_SQLSTATE; END;
 IF actual IS DISTINCT FROM expected THEN RAISE EXCEPTION 'Expected SQLSTATE %, got %',expected,COALESCE(actual,'success'); END IF;
 SET CONSTRAINTS ALL DEFERRED;
END $$;
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE payload jsonb; a jsonb; replay jsonb; BEGIN
 IF current_user<>'mastererp_app' THEN RAISE EXCEPTION 'Effective app role required'; END IF;
 payload:='{"date":"2026-11-26","node_id":"00011404-0000-0000-0000-000000000001","supplier_id":"00011405-0000-0000-0000-000000000001","origin_role":"operador_nodo","reason":"QA suggestion only","lines":[{"product_id":"00011406-0000-0000-0000-000000000001","quantity":"3","operator_quantity":"2"}]}';
 PERFORM set_config('app.current_operation','administration.purchase.suggestion.create',true);
 a:=administracion.sugerencia_compra_comando('00011403-0000-0000-0000-000000000001','create',NULL,NULL,'qa-create-114',payload);
 replay:=administracion.sugerencia_compra_comando('00011403-0000-0000-0000-000000000001','create',NULL,NULL,'qa-create-114',payload);
 IF replay->>'id' IS DISTINCT FROM a->>'id' OR (replay->>'replayed')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'Create replay failed'; END IF;
 IF a->'lines'->0->>'operatorQuantity' IS DISTINCT FROM '2' OR a->'lines'->0->>'quantity' IS DISTINCT FROM '3' THEN RAISE EXCEPTION 'Proposal history lost'; END IF;
 PERFORM set_config('qa.suggestion_id',a->>'id',true);
 PERFORM pg_temp.suggestion_reject(format('SELECT administracion.sugerencia_compra_comando(%L,''create'',NULL,NULL,''qa-create-114'',%L::jsonb)',
  '00011403-0000-0000-0000-000000000001',payload||'{"reason":"different"}'::jsonb),'23505');
END $$;
DO $$ DECLARE a jsonb; again jsonb; order_data jsonb; id uuid:=current_setting('qa.suggestion_id')::uuid; BEGIN
 PERFORM set_config('app.current_operation','administration.purchase.suggestion.approve',true);
 a:=administracion.sugerencia_compra_comando('00011403-0000-0000-0000-000000000001','approve',id,1,'qa-approve-114','{}');
 again:=administracion.sugerencia_compra_comando('00011403-0000-0000-0000-000000000001','approve',id,1,'qa-approve-114','{}');
 IF a->>'orderId' IS NULL OR a->>'requestId' IS NULL OR a->>'orderId' IS DISTINCT FROM again->>'orderId' THEN RAISE EXCEPTION 'Order replay mismatch'; END IF;
 order_data:=administracion.purchase_read('00011403-0000-0000-0000-000000000001','orden_compra',(a->>'orderId')::uuid);
 IF order_data->>'origen' IS DISTINCT FROM 'operador' OR order_data->>'nodo' IS DISTINCT FROM 'QA suggestions node' OR order_data->>'nodo_id' IS DISTINCT FROM '00011404-0000-0000-0000-000000000001' THEN
  RAISE EXCEPTION 'Purchase origin and node must be exposed by the database read model'; END IF;
 IF (SELECT count(*) FROM administracion.documentos doc WHERE doc.id=(a->>'orderId')::uuid AND clase='orden_compra' AND total=30 AND sucursal_id='00011404-0000-0000-0000-000000000001')<>1 THEN RAISE EXCEPTION 'Canonical order not persisted'; END IF;
 IF a->'lines'->0->>'operatorQuantity' IS DISTINCT FROM '2' THEN RAISE EXCEPTION 'Operator original overwritten'; END IF;
 PERFORM pg_temp.suggestion_reject(format('SELECT administracion.sugerencia_compra_comando(%L,''approve'',%L,1,''qa-other-114'',''{}'')','00011403-0000-0000-0000-000000000001',id),'40001');
 PERFORM set_config('app.current_tenant_id','00011402-0000-0000-0000-000000000099',true);
 IF EXISTS(SELECT 1 FROM administracion.sugerencias_compra) THEN RAISE EXCEPTION 'Foreign tenant read leaked'; END IF;
 PERFORM pg_temp.suggestion_reject(format('SELECT administracion.sugerencias_compra_leer(%L,%L)','00011403-0000-0000-0000-000000000001',id),'42501');
END $$;
SELECT set_config('app.current_tenant_id','00011402-0000-0000-0000-000000000001',true);
RESET ROLE;

SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
