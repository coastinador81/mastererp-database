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

INSERT INTO catalogo.productos(id,tenant_id,codigo,nombre,precio,atributos,creado_por)
 VALUES('00011406-0000-0000-0000-000000000002','00011402-0000-0000-0000-000000000001','QA-SUG-P2','QA second suggestion product',99,'{"cost_price":"5","pricing_currency":"USD"}','00011401-0000-0000-0000-000000000001');
INSERT INTO catalogo.producto_proveedores(tenant_id,producto_id,tercero_id)
 VALUES('00011402-0000-0000-0000-000000000001','00011406-0000-0000-0000-000000000002','00011405-0000-0000-0000-000000000001');
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE payload jsonb; a jsonb; replay jsonb; edited jsonb; v bigint; BEGIN
 IF current_user<>'mastererp_app' THEN RAISE EXCEPTION 'Effective application role required'; END IF;
 payload:='{"date":"2026-11-27","node_id":"00011404-0000-0000-0000-000000000001","supplier_id":"00011405-0000-0000-0000-000000000001","origin_role":"jefe_compras","reason":"QA chief purchase","lines":[{"product_id":"00011406-0000-0000-0000-000000000001","quantity":"3"}]}';
 PERFORM set_config('app.current_operation','administration.purchase.suggestion.create',true);
 a:=administracion.sugerencia_compra_comando('00011403-0000-0000-0000-000000000001','create',NULL,NULL,'qa-chief-create-119',payload);
 replay:=administracion.sugerencia_compra_comando('00011403-0000-0000-0000-000000000001','create',NULL,NULL,'qa-chief-create-119',payload);
 IF a->>'status'<>'aprobada' OR a->>'orderId' IS NULL OR replay->>'orderId' IS DISTINCT FROM a->>'orderId' OR (a->>'editable')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'Chief create must approve exactly once'; END IF;
 PERFORM set_config('qa.chief_id',a->>'id',true);PERFORM set_config('qa.chief_order_id',a->>'orderId',true);
 PERFORM set_config('app.current_operation','administration.purchase.suggestion.update',true);
 payload:='{"lines":[{"product_id":"00011406-0000-0000-0000-000000000001","quantity":"4"},{"product_id":"00011406-0000-0000-0000-000000000002","quantity":"2"}]}';
 edited:=administracion.sugerencia_compra_comando('00011403-0000-0000-0000-000000000001','update',(a->>'id')::uuid,(a->>'version')::bigint,'qa-chief-edit-119',payload);
 IF jsonb_array_length(edited->'lines')<>2 OR edited->>'orderId' IS DISTINCT FROM a->>'orderId' OR edited->>'status'<>'aprobada' THEN RAISE EXCEPTION 'Chief edit lost products or order'; END IF;
 IF (SELECT total FROM administracion.documentos WHERE id=(a->>'orderId')::uuid)<>50 THEN RAISE EXCEPTION 'Order not synchronized'; END IF;
 IF (SELECT count(*) FROM administracion.detalles_documento WHERE documento_id=(a->>'orderId')::uuid AND producto_id IS NOT NULL)<>2 THEN RAISE EXCEPTION 'Order product association missing'; END IF;
 PERFORM set_config('qa.chief_version',edited->>'version',true);
 PERFORM pg_temp.suggestion_reject(format('SELECT administracion.sugerencia_compra_comando(%L,''update'',%L,%s,''qa-chief-stale-119'',%L::jsonb)','00011403-0000-0000-0000-000000000001',a->>'id',a->>'version',payload),'40001');
 payload:='{"lines":[{"product_id":"00011406-0000-0000-0000-000000000001","quantity":"8"},{"product_id":"00011406-0000-0000-0000-000000000002","quantity":"2"},{"product_id":"00011406-0000-0000-0000-000000000099","quantity":"1"}]}';
 PERFORM pg_temp.suggestion_reject(format('SELECT administracion.sugerencia_compra_comando(%L,''update'',%L,%s,''qa-chief-invalid-119'',%L::jsonb)','00011403-0000-0000-0000-000000000001',a->>'id',edited->>'version',payload),'22023');
 IF (SELECT cantidad_final FROM administracion.detalles_sugerencia_compra WHERE sugerencia_id=(a->>'id')::uuid AND producto_id='00011406-0000-0000-0000-000000000001')<>4 THEN RAISE EXCEPTION 'Partial edit leaked'; END IF;
END $$;
RESET ROLE;
UPDATE administracion.documentos SET version=version+1 WHERE id=current_setting('qa.chief_order_id')::uuid;
SET LOCAL ROLE mastererp_app;
SELECT set_config('app.current_operation','administration.purchase.suggestion.update',true);
SELECT pg_temp.suggestion_reject(format('SELECT administracion.sugerencia_compra_comando(%L,''update'',%L,%s,''qa-chief-order-stale-119'',%L::jsonb)',
 '00011403-0000-0000-0000-000000000001',current_setting('qa.chief_id'),current_setting('qa.chief_version'),'{"lines":[{"product_id":"00011406-0000-0000-0000-000000000001","quantity":"4"},{"product_id":"00011406-0000-0000-0000-000000000002","quantity":"2"}]}'),'40001');
RESET ROLE;
INSERT INTO catalogo.productos(id,tenant_id,codigo,nombre,precio,atributos,creado_por)
 VALUES('00011406-0000-0000-0000-000000000003','00011402-0000-0000-0000-000000000001','QA-SUG-P3','QA VES product',99,'{"cost_price":"10","pricing_currency":"VES"}','00011401-0000-0000-0000-000000000001');
INSERT INTO catalogo.producto_proveedores(tenant_id,producto_id,tercero_id)
 VALUES('00011402-0000-0000-0000-000000000001','00011406-0000-0000-0000-000000000003','00011405-0000-0000-0000-000000000001');
INSERT INTO catalogo.tasas_cambio(moneda_base,moneda_cotizada,fecha_valor,fuente,tasa)
 VALUES('VES','USD',CURRENT_DATE+1,'qa-suggestions-119',0.25);
SET LOCAL ROLE mastererp_app;
DO $$ BEGIN
 PERFORM set_config('app.current_operation','administration.purchase.suggestion.create',true);
 PERFORM pg_temp.suggestion_reject($q$SELECT administracion.sugerencia_compra_comando('00011403-0000-0000-0000-000000000001','create',NULL,NULL,'qa-chief-rate-119','{"date":"2026-11-27","node_id":"00011404-0000-0000-0000-000000000001","supplier_id":"00011405-0000-0000-0000-000000000001","origin_role":"jefe_compras","reason":"QA foreign currency blocked","lines":[{"product_id":"00011406-0000-0000-0000-000000000003","quantity":"2"}]}')$q$,'22023');
END $$;
RESET ROLE;
UPDATE plataforma.user_tenants SET permissions_override='{"administration.purchases.approve":false}'
 WHERE tenant_id='00011402-0000-0000-0000-000000000001' AND user_id='00011401-0000-0000-0000-000000000001';
SET LOCAL ROLE mastererp_app;
SELECT set_config('app.current_operation','administration.purchase.suggestion.update',true);
DO $$ DECLARE a jsonb; BEGIN
 a:=administracion.sugerencia_compra_comando('00011403-0000-0000-0000-000000000001','update',current_setting('qa.chief_id')::uuid,2,'qa-chief-edit-119','{"lines":[{"product_id":"00011406-0000-0000-0000-000000000001","quantity":"4"},{"product_id":"00011406-0000-0000-0000-000000000002","quantity":"2"}]}');
 IF a->>'status'<>'aprobada' THEN RAISE EXCEPTION 'Write user should edit chief purchase without approve capability'; END IF;
 PERFORM set_config('app.current_operation','administration.purchase.suggestion.create',true);
 a:=administracion.sugerencia_compra_comando('00011403-0000-0000-0000-000000000001','create',NULL,NULL,'qa-writer-create-approval','{"date":"2026-11-27","node_id":"00011404-0000-0000-0000-000000000001","supplier_id":"00011405-0000-0000-0000-000000000001","origin_role":"operador_nodo","reason":"QA writer approval","lines":[{"product_id":"00011406-0000-0000-0000-000000000001","quantity":"1","operator_quantity":"1"}]}');
 PERFORM set_config('app.current_operation','administration.purchase.suggestion.approve',true);
 a:=administracion.sugerencia_compra_comando('00011403-0000-0000-0000-000000000001','approve',(a->>'id')::uuid,(a->>'version')::bigint,'qa-writer-approve','{}');
 IF a->>'status'<>'aprobada' OR a->>'orderId' IS NULL THEN RAISE EXCEPTION 'Write user should approve without approve capability'; END IF;
END $$;
-- TEMP (137): chief create is allowed without administration.purchases.approve.
SELECT set_config('app.current_operation','administration.purchase.suggestion.create',true);
DO $$ DECLARE a jsonb; BEGIN
 a:=administracion.sugerencia_compra_comando('00011403-0000-0000-0000-000000000001','create',NULL,NULL,'qa-chief-open-137','{"date":"2026-11-27","node_id":"00011404-0000-0000-0000-000000000001","supplier_id":"00011405-0000-0000-0000-000000000001","origin_role":"jefe_compras","reason":"QA open write","lines":[{"product_id":"00011406-0000-0000-0000-000000000001","quantity":"3"}]}');
 IF a->>'id' IS NULL THEN RAISE EXCEPTION 'Chief create without approve was rejected'; END IF;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
