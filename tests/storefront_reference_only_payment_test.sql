BEGIN;
INSERT INTO plataforma.roles(code,name) VALUES('qa-reference-only-pay-owner','QA Storefront Payment Owner');
INSERT INTO plataforma.role_permissions(role_id,permission_code)
 SELECT r.id,p.code FROM plataforma.roles r CROSS JOIN plataforma.permissions p
 WHERE r.code='qa-reference-only-pay-owner' AND p.code='digital_sales.ecommerce.write';
INSERT INTO plataforma.users(id,email,display_name) VALUES
 ('00019500-0000-0000-0000-000000000001','reference-only-pay-owner@example.invalid','Storefront Payment Owner');
INSERT INTO plataforma.tenants(id,code,slug,name,status) VALUES
 ('00019500-0000-0000-0000-000000000002','qa-reference-only-payments','qa-reference-only-payments','QA Storefront Payments','active');
SELECT set_config('app.current_user_id','00019500-0000-0000-0000-000000000001',true),
 set_config('app.current_tenant_id','00019500-0000-0000-0000-000000000002',true),
 set_config('app.correlation_id','00019500-0000-0000-0000-000000000007',true);
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
 SELECT '00019500-0000-0000-0000-000000000002','00019500-0000-0000-0000-000000000001',id,'active'
 FROM plataforma.roles WHERE code='qa-reference-only-pay-owner';
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
 SELECT '00019500-0000-0000-0000-000000000002',id,'active' FROM plataforma.modules
 WHERE code='digital_sales.ecommerce';
INSERT INTO catalogo.monedas(codigo,nombre,decimales) VALUES('QZR','QA 50',2);
INSERT INTO organizacion.companies(id,tenant_id,legal_name,country_code,base_currency_code,timezone)
 VALUES('00019500-0000-0000-0000-000000000003','00019500-0000-0000-0000-000000000002','QA Storefront Payments','VE','QZR','UTC');
INSERT INTO organizacion.branches(id,tenant_id,company_id,code,name,branch_type,country_code,status)
 VALUES('00019500-0000-0000-0000-000000000004','00019500-0000-0000-0000-000000000002','00019500-0000-0000-0000-000000000003','QA50','QA Node','warehouse','VE','active');
INSERT INTO operaciones.nodos(tenant_id,empresa_id,id,creado_por,estado,acepta_pedidos,tarifa_entrega)
 VALUES('00019500-0000-0000-0000-000000000002','00019500-0000-0000-0000-000000000003','00019500-0000-0000-0000-000000000004','00019500-0000-0000-0000-000000000001','ACTIVE',true,2);
INSERT INTO catalogo.terceros(id,tenant_id,codigo,nombre) VALUES
 ('00019500-0000-0000-0000-000000000005','00019500-0000-0000-0000-000000000002','C50','Cliente 50');
INSERT INTO catalogo.roles_tercero VALUES('00019500-0000-0000-0000-000000000002','00019500-0000-0000-0000-000000000005','cliente');
INSERT INTO administracion.perfiles_tercero(tenant_id,empresa_id,tercero_id,rol,creado_por)
 VALUES('00019500-0000-0000-0000-000000000002','00019500-0000-0000-0000-000000000003','00019500-0000-0000-0000-000000000005','cliente','00019500-0000-0000-0000-000000000001');
INSERT INTO ventas_digitales.tiendas(id,tenant_id,empresa_id,nodo_id,dominio,nombre,estado,creado_por,configuracion)
 VALUES('00019500-0000-0000-0000-000000000006','00019500-0000-0000-0000-000000000002','00019500-0000-0000-0000-000000000003','00019500-0000-0000-0000-000000000004','qa195.example.invalid','QA Store','ACTIVE','00019500-0000-0000-0000-000000000001',
 '{"payments":{"punto-venta-entrega":true,"punto-venta-retiro":true},"paymentDetails":{"customMethods":[
  {"id":"zelle","name":"Zelle","instructions":"Envía a pagos@example.invalid","enabled":true},
  {"id":"binance","name":"Binance Pay","instructions":"ID 123456","enabled":false}]}}');
INSERT INTO catalogo.productos(id,tenant_id,codigo,nombre,precio,estado)
 VALUES('00019500-0000-0000-0000-000000000008','00019500-0000-0000-0000-000000000002','P50','Producto 50',5,'ACTIVE');
INSERT INTO catalogo.inventarios(tenant_id,empresa_id,nodo_id,producto_id,existencia,actualizado_por)
 VALUES('00019500-0000-0000-0000-000000000002','00019500-0000-0000-0000-000000000003',
  '00019500-0000-0000-0000-000000000004','00019500-0000-0000-0000-000000000008',10,
  '00019500-0000-0000-0000-000000000001');

SELECT set_config('app.current_operation','digital_sales.storefront.invitation.create',true);
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE raw_token text:='0f1e2d3c4b5a69780f1e2d3c4b5a6978';
BEGIN
 PERFORM ventas_digitales.cliente_invitacion_crear(
  '00019500-0000-0000-0000-000000000003','00019500-0000-0000-0000-000000000006',
  '00019500-0000-0000-0000-000000000005',encode(digest(convert_to(raw_token,'UTF8'),'sha256'),'hex'),
  transaction_timestamp()+interval '1 day');
 PERFORM set_config('app.current_operation','digital_sales.storefront.identity.claim',true);
 PERFORM ventas_digitales.cliente_identidad_reclamar('https://issuer.example.invalid','customer-sub-195',
  'customer50@example.invalid','Customer 50',raw_token);
END $$;
RESET ROLE;
INSERT INTO ventas_digitales.cliente_perfiles(tenant_id,empresa_id,cliente_id,telefono)
 VALUES('00019500-0000-0000-0000-000000000002','00019500-0000-0000-0000-000000000003',
  '00019500-0000-0000-0000-000000000005','+584121234567')
 ON CONFLICT(tenant_id,empresa_id,cliente_id) DO UPDATE SET telefono=EXCLUDED.telefono;
CREATE FUNCTION pg_temp.qa195_checkout(payment jsonb,idempotency text) RETURNS jsonb LANGUAGE sql AS $f$
 SELECT ventas_digitales.checkout_crear('https://issuer.example.invalid','customer-sub-195','qa195.example.invalid',
  '[{"product_id":"00019500-0000-0000-0000-000000000008","quantity":1}]','{"address":"QA address","latitude":10.48,"longitude":-66.9}',
  'realtime',payment,idempotency,'00019500-0000-0000-0000-000000000004'::uuid) $f$;
UPDATE ventas_digitales.tiendas SET configuracion='{"payments":{"pago-movil":true,"transferencia":true},"paymentDetails":{"mobilePayment":{"document":"V12345678","phone":"04121234567","bankCode":"0102"},"bankTransfer":{"document":"V12345678","bankCode":"0102","accountNumber":"01021234123412341234"}}}'
 WHERE id='00019500-0000-0000-0000-000000000006';
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE mobile jsonb; transfer_order jsonb; replay jsonb; declaration jsonb;
BEGIN
 IF current_user<>'mastererp_app' THEN RAISE EXCEPTION 'Effective app role required';END IF;
 PERFORM set_config('app.current_operation','digital_sales.storefront.checkout',true);
 mobile:=pg_temp.qa195_checkout('{"method":"mobile","reference":"19500001"}','qa195-mobile');
 replay:=pg_temp.qa195_checkout('{"method":"mobile","reference":"19500001"}','qa195-mobile');
 IF mobile IS DISTINCT FROM replay THEN RAISE EXCEPTION 'Reference-only replay changed order';END IF;
 transfer_order:=pg_temp.qa195_checkout('{"method":"transfer","reference":"19500002"}','qa195-transfer');
 declaration:=jsonb_build_object('payer',NULL,'paymentDate',current_date::text,'amountUSD','5',
   'amountVES','5','exchangeRate','1','exchangeRateSource','QA reference-only fixture');
 PERFORM ventas_digitales.pago_declaracion_registrar((mobile->>'id')::uuid,declaration);
 PERFORM ventas_digitales.pago_declaracion_registrar((transfer_order->>'id')::uuid,declaration);
 -- Existing supplied-payer reports remain valid.
 PERFORM ventas_digitales.pago_declaracion_registrar((mobile->>'id')::uuid,
  declaration||'{"payer":{"bankCode":"0102","document":"V12345678","phone":"04121234567"}}');
 BEGIN
  PERFORM ventas_digitales.pago_declaracion_registrar((mobile->>'id')::uuid,declaration||'{"payer":false}');
  RAISE EXCEPTION 'Invalid supplied payer accepted';
 EXCEPTION WHEN invalid_parameter_value THEN NULL;END;
 PERFORM set_config('app.current_operation','not.checkout',true);
 BEGIN
  PERFORM ventas_digitales.pago_declaracion_registrar((mobile->>'id')::uuid,declaration);
  RAISE EXCEPTION 'Wrong operation accepted';
 EXCEPTION WHEN invalid_parameter_value THEN NULL;END;
 PERFORM set_config('app.current_operation','digital_sales.storefront.checkout',true);
 PERFORM set_config('app.current_user_id','00019500-0000-0000-0000-000000000099',true);
 BEGIN
  PERFORM ventas_digitales.pago_declaracion_registrar((mobile->>'id')::uuid,declaration);
  RAISE EXCEPTION 'Other actor accepted';
 EXCEPTION WHEN no_data_found THEN NULL;END;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF (SELECT count(*) FROM operaciones.pedidos WHERE tenant_id='00019500-0000-0000-0000-000000000002')<>2 THEN
  RAISE EXCEPTION 'Unexpected reference-only order count';END IF;
 IF EXISTS(SELECT 1 FROM operaciones.pedidos WHERE tenant_id='00019500-0000-0000-0000-000000000002'
  AND (estado<>'PENDING' OR pago_snapshot->>'status'<>'PENDING_VERIFICATION')) THEN
  RAISE EXCEPTION 'Reporting reference incorrectly confirmed order/payment';END IF;
 IF NOT EXISTS(SELECT 1 FROM operaciones.pedidos WHERE tenant_id='00019500-0000-0000-0000-000000000002'
  AND pago_snapshot->>'method'='transfer' AND pago_snapshot->'payer'='null'::jsonb
  AND pago_snapshot->>'reference'='19500002') THEN RAISE EXCEPTION 'Unknown payer/reference not retained';END IF;
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
