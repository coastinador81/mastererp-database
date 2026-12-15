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
CREATE FUNCTION pg_temp.qa50_checkout(payment jsonb,idempotency text) RETURNS jsonb LANGUAGE sql AS $f$
 SELECT ventas_digitales.checkout_crear('https://issuer.example.invalid','customer-sub-50','qa50.example.invalid',
  '[{"product_id":"00005000-0000-0000-0000-000000000008","quantity":1}]','{"address":"QA address","latitude":10.48,"longitude":-66.9}',
  'realtime',payment,idempotency,'00005000-0000-0000-0000-000000000004'::uuid) $f$;
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE pos jsonb;custom jsonb;
BEGIN
 PERFORM set_config('app.current_operation','digital_sales.storefront.checkout',true);
 pos:=pg_temp.qa50_checkout('{"method":"pos"}','qa50-pos');
 custom:=pg_temp.qa50_checkout('{"method":"custom","methodId":"zelle","reference":"778899"}','qa50-custom');
 IF pos->>'id' IS NULL OR custom->>'id' IS NULL THEN RAISE EXCEPTION 'Store payment checkout failed';END IF;
 -- This rejection is evaluated in the operations batch together with schema 050.
 BEGIN
  PERFORM ventas_digitales.checkout_crear('https://issuer.example.invalid','customer-sub-50','qa50.example.invalid',
   '[{"product_id":"00005000-0000-0000-0000-000000000008","quantity":1}]','{"address":"Missing coordinates"}',
   'realtime','{"method":"pos"}','qa50-no-location');
  RAISE EXCEPTION 'Checkout without coordinates was accepted';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 BEGIN
  PERFORM pg_temp.qa50_checkout('{"method":"custom","methodId":"binance","reference":"778899"}','qa50-disabled');
  RAISE EXCEPTION 'Disabled custom method accepted';
 EXCEPTION WHEN invalid_parameter_value THEN NULL;
 END;
 BEGIN
  PERFORM pg_temp.qa50_checkout('{"method":"custom","methodId":"unknown","reference":"778899"}','qa50-unknown');
  RAISE EXCEPTION 'Unknown custom method accepted';
 EXCEPTION WHEN invalid_parameter_value THEN NULL;
 END;
 BEGIN
  PERFORM pg_temp.qa50_checkout('{"method":"custom","methodId":"zelle"}','qa50-noref');
  RAISE EXCEPTION 'Custom method accepted without reference';
 EXCEPTION WHEN invalid_parameter_value THEN NULL;
 END;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM operaciones.pedidos WHERE idempotency_key='qa50-pos'
  AND pago_snapshot='{"method":"pos","status":"PENDING_COLLECTION","moment":"delivery"}')
 OR NOT EXISTS(SELECT 1 FROM operaciones.pedidos WHERE idempotency_key='qa50-custom'
  AND pago_snapshot @> '{"method":"custom","status":"PENDING_VERIFICATION","methodId":"zelle","name":"Zelle","reference":"778899"}')
 OR (SELECT count(*) FROM operaciones.pedidos WHERE cliente_id='00005000-0000-0000-0000-000000000005')<>2 THEN
  RAISE EXCEPTION 'Store payment snapshots mismatch';END IF;
 IF NOT EXISTS(SELECT 1 FROM operaciones.pedidos WHERE idempotency_key='qa50-pos'
  AND cliente_snapshot->>'name'='Cliente 50') THEN RAISE EXCEPTION 'Order customer name snapshot mismatch';END IF;
 IF NOT EXISTS(SELECT 1 FROM operaciones.pedidos WHERE idempotency_key='qa50-pos'
  AND cliente_snapshot->>'email'='customer50@example.invalid') THEN RAISE EXCEPTION 'Order customer email snapshot mismatch';END IF;
 IF NOT EXISTS(SELECT 1 FROM operaciones.pedidos WHERE idempotency_key='qa50-pos'
  AND cliente_snapshot->>'phone'='+584121234567') THEN RAISE EXCEPTION 'Order customer phone snapshot mismatch';END IF;
 UPDATE ventas_digitales.tiendas SET configuracion='{"payments":{"punto-venta-entrega":false}}'
  WHERE id='00005000-0000-0000-0000-000000000006';
END $$;
SET LOCAL ROLE mastererp_app;
DO $$ BEGIN
 PERFORM set_config('app.current_operation','digital_sales.storefront.checkout',true);
 BEGIN
  PERFORM pg_temp.qa50_checkout('{"method":"pos"}','qa50-pos-off');
  RAISE EXCEPTION 'Disabled Punto de venta accepted';
 EXCEPTION WHEN invalid_parameter_value THEN NULL;
 END;
END $$;
RESET ROLE;
-- New manual fields use the same authenticated checkout and pending snapshot.
UPDATE ventas_digitales.tiendas SET configuracion=jsonb_set(configuracion,'{paymentDetails}',
 '{"customMethods":[{"id":"mbway","name":"MB WAY manual","instructions":"Dados da loja","enabled":true,"referenceFormat":"text","fields":[{"id":"phone","label":"Telefone","type":"tel","required":true}]}]}')
 WHERE id='00005000-0000-0000-0000-000000000006';
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE first_order jsonb; replay jsonb;
BEGIN
 PERFORM set_config('app.current_operation','digital_sales.storefront.checkout',true);
 first_order:=pg_temp.qa50_checkout('{"method":"custom","methodId":"mbway","reference":"MB-001234","fields":{"phone":"+351912345678"}}','qa50-manual-fields');
 replay:=pg_temp.qa50_checkout('{"method":"custom","methodId":"mbway","reference":"MB-001234","fields":{"phone":"+351912345678"}}','qa50-manual-fields');
 IF first_order IS DISTINCT FROM replay THEN RAISE EXCEPTION 'Manual checkout is not idempotent'; END IF;
 -- Compatibility entry point must apply the same validation and snapshot.
 PERFORM ventas_digitales.checkout_crear('https://issuer.example.invalid','customer-sub-50','qa50.example.invalid',
  '[{"product_id":"00005000-0000-0000-0000-000000000008","quantity":1}]',
  '{"address":"QA address","latitude":10.48,"longitude":-66.9}', 'realtime',
  '{"method":"custom","methodId":"mbway","reference":"MB-LEGACY01","fields":{"phone":"+351912345678"}}','qa50-legacy-manual');
 BEGIN
  PERFORM pg_temp.qa50_checkout('{"method":"custom","methodId":"mbway","reference":"MB-009999"}','qa50-missing-manual-field');
  RAISE EXCEPTION 'Missing required manual field accepted';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM operaciones.pedidos WHERE idempotency_key='qa50-manual-fields'
  AND estado='PENDING' AND pago_snapshot @> '{"method":"custom","status":"PENDING_VERIFICATION","fields":{"phone":"+351912345678"}}') THEN
  RAISE EXCEPTION 'Manual declaration was not persisted pending verification'; END IF;
 IF NOT EXISTS(SELECT 1 FROM operaciones.pedidos WHERE idempotency_key='qa50-legacy-manual'
  AND pago_snapshot @> '{"status":"PENDING_VERIFICATION","fields":{"phone":"+351912345678"}}') THEN
  RAISE EXCEPTION 'Historical checkout lost manual fields'; END IF;
 IF EXISTS(SELECT 1 FROM operaciones.pedidos WHERE idempotency_key='qa50-missing-manual-field') THEN
  RAISE EXCEPTION 'Invalid declaration persisted an order'; END IF;
END $$;
-- International transfer is the same method, requires no Venezuelan payer,
-- and remains unpaid until an authorized human verifies the actual receipt.
UPDATE ventas_digitales.tiendas SET configuracion='{"payments":{"transferencia":true},"paymentDetails":{"bankTransfer":{"schemaVersion":2,"accountHolder":"QA Salas","accountDetails":"IBAN PT50 QA BANK DETAILS","bankAddress":"Lisboa","customerInformation":"Use o número da encomenda","showOnConfirmation":true}}}'
 WHERE id='00005000-0000-0000-0000-000000000006';
INSERT INTO plataforma.role_permissions(role_id,permission_code)
 SELECT r.id,p.code FROM plataforma.roles r CROSS JOIN plataforma.permissions p
 WHERE r.code='qa-storefront-store-pay-owner' AND p.code IN ('operations.orders.read','operations.orders.write') ON CONFLICT DO NOTHING;
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
 SELECT '00005000-0000-0000-0000-000000000002',id,'active' FROM plataforma.modules WHERE code='erp.operations'
 ON CONFLICT DO NOTHING;
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE response jsonb; order_id uuid;
BEGIN
 PERFORM set_config('app.current_operation','digital_sales.storefront.checkout',true);
 response:=pg_temp.qa50_checkout('{"method":"transfer","format":"bank-transfer-v2"}','qa50-international');
 order_id:=(response->>'id')::uuid;
 IF response->'payment'->>'format' IS DISTINCT FROM 'bank-transfer-v2' THEN RAISE EXCEPTION 'Authoritative bank instructions missing'; END IF;
 PERFORM set_config('app.current_operation','operations.orders.transition',true);
 BEGIN
  PERFORM ventas_digitales.pago_manual_revisar('00005000-0000-0000-0000-000000000003',order_id,1,'Buyer cannot validate their own payment','qa50-buyer-review');
  RAISE EXCEPTION 'Buyer self-validation accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 PERFORM set_config('app.current_user_id','00005000-0000-0000-0000-000000000001',true);
 PERFORM set_config('app.current_operation','operations.orders.transition',true);
 BEGIN
  PERFORM ventas_digitales.pago_manual_revisar('00005000-0000-0000-0000-000000000003',order_id,1,'QA bank receipt verified','qa50-payment-review');
  RAISE EXCEPTION 'Review without explicit permission accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
INSERT INTO plataforma.role_permissions(role_id,permission_code)
 SELECT id,'digital_sales.ecommerce.payments.review' FROM plataforma.roles WHERE code='qa-storefront-store-pay-owner';
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE current_order jsonb; response jsonb; replay jsonb; order_id uuid; version_value bigint;
BEGIN
 -- Read through the authorized company-scoped API function.
 PERFORM set_config('app.current_operation','digital_sales.storefront.checkout',true);
 response:=pg_temp.qa50_checkout('{"method":"transfer","format":"bank-transfer-v2"}','qa50-international');
 order_id:=(response->>'id')::uuid;
 PERFORM set_config('app.current_user_id','00005000-0000-0000-0000-000000000001',true);
 current_order:=operaciones.pedidos_leer('00005000-0000-0000-0000-000000000003',order_id);
 version_value:=(current_order->>'version')::bigint;
 IF current_order->'payment_snapshot'->>'status' IS DISTINCT FROM 'PENDING_VERIFICATION' THEN
  RAISE EXCEPTION 'Bank transfer was marked paid at checkout'; END IF;
 IF ventas_digitales.pago_manual_revision_contexto('00005000-0000-0000-0000-000000000003',order_id)->>'can_review_in_ecommerce' IS DISTINCT FROM 'true' THEN
  RAISE EXCEPTION 'Authorized store reviewer not available without Finance'; END IF;
 PERFORM set_config('app.current_operation','operations.orders.transition',true);
 response:=ventas_digitales.pago_manual_revisar('00005000-0000-0000-0000-000000000003',order_id,version_value,'QA bank receipt verified','qa50-payment-review');
 replay:=ventas_digitales.pago_manual_revisar('00005000-0000-0000-0000-000000000003',order_id,version_value,'QA bank receipt verified','qa50-payment-review');
 IF response IS DISTINCT FROM replay OR response->>'status'<>'CONFIRMED' THEN
  RAISE EXCEPTION 'Manual review failed confirmation/idempotency'; END IF;
END $$;
RESET ROLE;
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
 SELECT '00005000-0000-0000-0000-000000000002',id,'active' FROM plataforma.modules WHERE code='erp.finance'
 ON CONFLICT DO NOTHING;
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE response jsonb; order_id uuid;
BEGIN
 PERFORM set_config('app.current_operation','digital_sales.storefront.checkout',true);
 response:=pg_temp.qa50_checkout('{"method":"transfer","format":"bank-transfer-v2"}','qa50-finance-required');
 order_id:=(response->>'id')::uuid;
 PERFORM set_config('app.current_user_id','00005000-0000-0000-0000-000000000001',true);
 PERFORM set_config('app.current_operation','operations.orders.transition',true);
 BEGIN
  PERFORM ventas_digitales.pago_manual_revisar('00005000-0000-0000-0000-000000000003',order_id,1,'QA receipt','qa50-finance-bypass');
  RAISE EXCEPTION 'Finance contract bypass accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
-- A subscribed tenant continues through the existing Finance command, including
-- custom manual methods; the Ecommerce-only review above remains prohibited.
INSERT INTO plataforma.role_permissions(role_id,permission_code)
 SELECT r.id,p.code FROM plataforma.roles r CROSS JOIN plataforma.permissions p
 WHERE r.code='qa-storefront-store-pay-owner' AND p.code IN ('administration.receipts.validate','administration.sales.write','administration.read') ON CONFLICT DO NOTHING;
UPDATE ventas_digitales.tiendas SET configuracion=jsonb_set(configuracion,'{paymentDetails,customMethods}',
 '[{"id":"finance-custom","name":"QA manual","instructions":"QA bank details","enabled":true}]')
 WHERE id='00005000-0000-0000-0000-000000000006';
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE response jsonb; review jsonb;
BEGIN
 PERFORM set_config('app.current_operation','digital_sales.storefront.checkout',true);
 response:=pg_temp.qa50_checkout('{"method":"custom","methodId":"finance-custom","reference":"99112233"}','qa50-finance-custom');
 PERFORM set_config('app.current_operation','administration.receipts.validate',true);
 review:=administracion.pago_revisar('00005000-0000-0000-0000-000000000003',(response->>'id')::uuid,1,
  'VALIDATED','QA Finance verification',jsonb_build_object('exchange_rate',jsonb_build_object('rate',1,'date',current_date,'source','QA fixture')),'qa50-finance-custom-review');
 IF review->>'decision'<>'VALIDATED' OR review->'sale' IS NULL OR review->'sale'='null'::jsonb THEN
  RAISE EXCEPTION 'Finance custom method did not retain the financial posting flow'; END IF;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
