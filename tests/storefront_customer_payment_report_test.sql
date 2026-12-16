BEGIN;
INSERT INTO plataforma.roles(code,name) VALUES('qa-storefront-store-pay-owner','QA Storefront Payment Owner');
INSERT INTO plataforma.role_permissions(role_id,permission_code)
 SELECT r.id,p.code FROM plataforma.roles r CROSS JOIN plataforma.permissions p
 WHERE r.code='qa-storefront-store-pay-owner' AND p.code='digital_sales.ecommerce.write';
INSERT INTO plataforma.users(id,email,display_name) VALUES
 ('00005000-0000-0000-0000-000000000001','storefront-store-pay-owner@example.invalid','Storefront Payment Owner');
INSERT INTO plataforma.tenants(id,code,slug,name,status) VALUES
 ('00005000-0000-0000-0000-000000000002','qa-storefront-store-payments','qa-storefront-store-payments','QA Storefront Payments','active');
SELECT set_config('app.current_user_id','00005000-0000-0000-0000-000000000001',true),
 set_config('app.current_tenant_id','00005000-0000-0000-0000-000000000002',true),
 set_config('app.correlation_id','00005000-0000-0000-0000-000000000007',true);
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
 SELECT '00005000-0000-0000-0000-000000000002','00005000-0000-0000-0000-000000000001',id,'active'
 FROM plataforma.roles WHERE code='qa-storefront-store-pay-owner';
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
 SELECT '00005000-0000-0000-0000-000000000002',id,'active' FROM plataforma.modules
 WHERE code='digital_sales.ecommerce';
INSERT INTO catalogo.monedas(codigo,nombre,decimales) VALUES('QZX','QA 50',2);
INSERT INTO organizacion.companies(id,tenant_id,legal_name,country_code,base_currency_code,timezone)
 VALUES('00005000-0000-0000-0000-000000000003','00005000-0000-0000-0000-000000000002','QA Storefront Payments','VE','QZX','UTC');
INSERT INTO organizacion.branches(id,tenant_id,company_id,code,name,branch_type,country_code,status)
 VALUES('00005000-0000-0000-0000-000000000004','00005000-0000-0000-0000-000000000002','00005000-0000-0000-0000-000000000003','QA50','QA Node','warehouse','VE','active');
INSERT INTO operaciones.nodos(tenant_id,empresa_id,id,creado_por,estado,acepta_pedidos,tarifa_entrega)
 VALUES('00005000-0000-0000-0000-000000000002','00005000-0000-0000-0000-000000000003','00005000-0000-0000-0000-000000000004','00005000-0000-0000-0000-000000000001','ACTIVE',true,2);
INSERT INTO catalogo.terceros(id,tenant_id,codigo,nombre) VALUES
 ('00005000-0000-0000-0000-000000000005','00005000-0000-0000-0000-000000000002','C50','Cliente 50');
INSERT INTO catalogo.roles_tercero VALUES('00005000-0000-0000-0000-000000000002','00005000-0000-0000-0000-000000000005','cliente');
INSERT INTO administracion.perfiles_tercero(tenant_id,empresa_id,tercero_id,rol,creado_por)
 VALUES('00005000-0000-0000-0000-000000000002','00005000-0000-0000-0000-000000000003','00005000-0000-0000-0000-000000000005','cliente','00005000-0000-0000-0000-000000000001');
INSERT INTO ventas_digitales.tiendas(id,tenant_id,empresa_id,nodo_id,dominio,nombre,estado,creado_por,configuracion)
 VALUES('00005000-0000-0000-0000-000000000006','00005000-0000-0000-0000-000000000002','00005000-0000-0000-0000-000000000003','00005000-0000-0000-0000-000000000004','qa50.example.invalid','QA Store','ACTIVE','00005000-0000-0000-0000-000000000001',
 '{"payments":{"punto-venta-entrega":true,"punto-venta-retiro":true},"paymentDetails":{"customMethods":[
  {"id":"zelle","name":"Zelle","instructions":"Envía a pagos@example.invalid","enabled":true},
  {"id":"binance","name":"Binance Pay","instructions":"ID 123456","enabled":false}]}}');
INSERT INTO catalogo.productos(id,tenant_id,codigo,nombre,precio,estado)
 VALUES('00005000-0000-0000-0000-000000000008','00005000-0000-0000-0000-000000000002','P50','Producto 50',5,'ACTIVE');
INSERT INTO catalogo.inventarios(tenant_id,empresa_id,nodo_id,producto_id,existencia,actualizado_por)
 VALUES('00005000-0000-0000-0000-000000000002','00005000-0000-0000-0000-000000000003',
  '00005000-0000-0000-0000-000000000004','00005000-0000-0000-0000-000000000008',10,
  '00005000-0000-0000-0000-000000000001');

SELECT set_config('app.current_operation','digital_sales.storefront.invitation.create',true);
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE raw_token text:='0f1e2d3c4b5a69780f1e2d3c4b5a6978';
BEGIN
 PERFORM ventas_digitales.cliente_invitacion_crear(
  '00005000-0000-0000-0000-000000000003','00005000-0000-0000-0000-000000000006',
  '00005000-0000-0000-0000-000000000005',encode(digest(convert_to(raw_token,'UTF8'),'sha256'),'hex'),
  transaction_timestamp()+interval '1 day');
 PERFORM set_config('app.current_operation','digital_sales.storefront.identity.claim',true);
 PERFORM ventas_digitales.cliente_identidad_reclamar('https://issuer.example.invalid','customer-sub-50',
  'customer50@example.invalid','Customer 50',raw_token);
END $$;
RESET ROLE;
INSERT INTO ventas_digitales.cliente_perfiles(tenant_id,empresa_id,cliente_id,telefono)
 VALUES('00005000-0000-0000-0000-000000000002','00005000-0000-0000-0000-000000000003',
  '00005000-0000-0000-0000-000000000005','+584121234567')
 ON CONFLICT(tenant_id,empresa_id,cliente_id) DO UPDATE SET telefono=EXCLUDED.telefono;

INSERT INTO plataforma.idempotency_keys(idempotency_key,actor_user_id,operation,resource_id,request_fingerprint,request_tenant_id)
 VALUES('qa-report-order','00005000-0000-0000-0000-000000000001','qa.test','00005000-0000-0000-0000-000000000099','qa','00005000-0000-0000-0000-000000000002');
INSERT INTO operaciones.pedidos(id,tenant_id,empresa_id,sucursal_id,cliente_id,numero,estado,moneda,subtotal,
 cliente_snapshot,entrega_snapshot,pago_snapshot,ventana_entrega_ref,metodo_entrega,reserva_inventario_ref,idempotency_key)
 VALUES('00005000-0000-0000-0000-000000000099','00005000-0000-0000-0000-000000000002',
 '00005000-0000-0000-0000-000000000003','00005000-0000-0000-0000-000000000004',
 '00005000-0000-0000-0000-000000000005','QA-REPORT','PENDING','QZX',5,'{}','{}',
 '{"method":"transfer","format":"bank-transfer-v2","status":"PENDING_VERIFICATION"}',
 'qa','realtime','qa','qa-report-order');
SELECT set_config('app.current_operation','digital_sales.storefront.customer.write',true);
DO $$
DECLARE state text;
BEGIN
 FOREACH state IN ARRAY ARRAY['CANCELLED','CONFIRMED','DELIVERED'] LOOP
  BEGIN
   UPDATE operaciones.pedidos SET estado=state WHERE id='00005000-0000-0000-0000-000000000099';
   SET LOCAL ROLE mastererp_app;
   PERFORM ventas_digitales.cliente_pago_reportar('https://issuer.example.invalid','customer-sub-50','qa50.example.invalid',
    '00005000-0000-0000-0000-000000000099',1,'PT-ABC-001','','report-1');
   RAISE EXCEPTION 'Nonpending order accepted';
  EXCEPTION WHEN check_violation THEN NULL; END;
 END LOOP;
 BEGIN
  UPDATE operaciones.pedidos SET pago_snapshot=pago_snapshot||'{"status":"PAID"}' WHERE id='00005000-0000-0000-0000-000000000099';
  SET LOCAL ROLE mastererp_app;
  PERFORM ventas_digitales.cliente_pago_reportar('https://issuer.example.invalid','customer-sub-50','qa50.example.invalid',
   '00005000-0000-0000-0000-000000000099',1,'PT-ABC-001','','report-1');
  RAISE EXCEPTION 'Paid order accepted';
 EXCEPTION WHEN check_violation THEN NULL; END;
 BEGIN
  INSERT INTO administracion.referencias_pago_reportadas(tenant_id,empresa_id,referencia,pedido_id)
   VALUES('00005000-0000-0000-0000-000000000002','00005000-0000-0000-0000-000000000003','RESERVED','00005000-0000-0000-0000-000000000099');
  SET LOCAL ROLE mastererp_app;
  PERFORM ventas_digitales.cliente_pago_reportar('https://issuer.example.invalid','customer-sub-50','qa50.example.invalid',
   '00005000-0000-0000-0000-000000000099',1,'RESERVED','','report-1');
  RAISE EXCEPTION 'Reserved reference accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
END $$;
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE result jsonb;
BEGIN
 BEGIN
  PERFORM ventas_digitales.cliente_pago_reportar('https://issuer.example.invalid','other-sub','qa50.example.invalid',
   '00005000-0000-0000-0000-000000000099',1,'PT-ABC-001','Banco global','report-1');
  RAISE EXCEPTION 'Foreign identity accepted';
 EXCEPTION WHEN no_data_found THEN NULL; END;
 BEGIN
  PERFORM ventas_digitales.cliente_pago_reportar('https://issuer.example.invalid','customer-sub-50','qa50.example.invalid',
   '00005000-0000-0000-0000-000000000099',8,'PT-ABC-001','Banco global','report-1');
  RAISE EXCEPTION 'Stale version accepted';
 EXCEPTION WHEN serialization_failure THEN NULL; END;
 result:=ventas_digitales.cliente_pago_reportar('https://issuer.example.invalid','customer-sub-50','qa50.example.invalid',
  '00005000-0000-0000-0000-000000000099',1,'PT-ABC-001','Banco global','report-1');
 IF result->>'status'<>'PENDING' OR result->'payment'->>'status'<>'PENDING_VERIFICATION'
  OR result->'payment'->>'reference'<>'PT-ABC-001' OR (result->>'version')::int<>2 THEN
  RAISE EXCEPTION 'Report changed settlement or lost fields'; END IF;
 result:=ventas_digitales.cliente_pago_reportar('https://issuer.example.invalid','customer-sub-50','qa50.example.invalid',
  '00005000-0000-0000-0000-000000000099',1,'PT-ABC-001','Banco global','report-1');
 IF (result->>'version')::int<>2 THEN RAISE EXCEPTION 'Replay mutated order'; END IF;
 BEGIN
  PERFORM ventas_digitales.cliente_pago_reportar('https://issuer.example.invalid','customer-sub-50','qa50.example.invalid',
   '00005000-0000-0000-0000-000000000099',2,'REPLACE','Banco global','report-2');
  RAISE EXCEPTION 'Existing report overwritten';
 EXCEPTION WHEN unique_violation THEN NULL; END;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM auditoria.events WHERE entity_id='00005000-0000-0000-0000-000000000099'
 AND action='digital_sales.storefront.payment.report') THEN RAISE EXCEPTION 'Audit missing'; END IF;
END $$;
ROLLBACK;
