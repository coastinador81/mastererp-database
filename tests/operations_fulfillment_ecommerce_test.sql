BEGIN;
INSERT INTO plataforma.roles(code,name) VALUES('qa-fulfillment','Fulfillment fixture');
INSERT INTO plataforma.role_permissions(role_id,permission_code)
 SELECT r.id,p.code FROM plataforma.roles r CROSS JOIN plataforma.permissions p
 WHERE r.code='qa-fulfillment' AND p.code IN(
  'operations.orders.read','operations.orders.write','operations.preparation.read','operations.preparation.write','operations.routes.read','operations.routes.write',
  'catalog.inventory.read','catalog.inventory.reserve','catalog.inventory.returns.receive','digital_sales.ecommerce.read','digital_sales.ecommerce.write','transport.deliveries.execute','transport.routes.start','transport.drivers.read');
INSERT INTO plataforma.users(id,email,display_name) VALUES('00008001-0000-0000-0000-000000000001','qa-fulfillment@example.invalid','Fulfillment test');
INSERT INTO plataforma.tenants(id,code,slug,name,status) VALUES('00008002-0000-0000-0000-000000000001','qa-fulfillment','qa-fulfillment','Fulfillment','active');
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
 SELECT '00008002-0000-0000-0000-000000000001','00008001-0000-0000-0000-000000000001',id,'active' FROM plataforma.roles WHERE code='qa-fulfillment';
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
 SELECT '00008002-0000-0000-0000-000000000001',id,'active' FROM plataforma.modules
 WHERE code IN('erp.operations','erp.catalog','erp.transport','digital_sales.ecommerce');
INSERT INTO catalogo.monedas(codigo,nombre,decimales) VALUES('USD','US dollar',2) ON CONFLICT DO NOTHING;
INSERT INTO organizacion.companies(id,tenant_id,legal_name,country_code,base_currency_code,timezone)
 VALUES('00008003-0000-0000-0000-000000000001','00008002-0000-0000-0000-000000000001','Fulfillment','US','USD','UTC');
INSERT INTO organizacion.branches(id,tenant_id,company_id,code,name,branch_type,country_code,status)
 VALUES('00008004-0000-0000-0000-000000000001','00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','MAIN','Main','warehouse','US','active');
INSERT INTO operaciones.nodos(id,tenant_id,empresa_id,estado,acepta_pedidos,creado_por)
 VALUES('00008004-0000-0000-0000-000000000001','00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','ACTIVE',true,'00008001-0000-0000-0000-000000000001');
INSERT INTO catalogo.terceros(id,tenant_id,codigo,nombre) VALUES('00008005-0000-0000-0000-000000000001','00008002-0000-0000-0000-000000000001','CUSTOMER','Customer');
INSERT INTO catalogo.roles_tercero VALUES('00008002-0000-0000-0000-000000000001','00008005-0000-0000-0000-000000000001','cliente');
INSERT INTO catalogo.productos(id,tenant_id,codigo,nombre,precio,estado) VALUES('00008006-0000-0000-0000-000000000001','00008002-0000-0000-0000-000000000001','PRODUCT','Public product',15,'ACTIVE');
INSERT INTO catalogo.inventarios(tenant_id,empresa_id,nodo_id,producto_id,existencia,reservado,actualizado_por)
 VALUES('00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008004-0000-0000-0000-000000000001','00008006-0000-0000-0000-000000000001',10,3,'00008001-0000-0000-0000-000000000001');
INSERT INTO plataforma.idempotency_keys(idempotency_key,actor_user_id,operation,request_tenant_id,request_fingerprint)
 VALUES('fulfillment-reservation','00008001-0000-0000-0000-000000000001','catalog.inventory.reserve','00008002-0000-0000-0000-000000000001',repeat('b',64)),
 ('fulfillment-order','00008001-0000-0000-0000-000000000001','operations.orders.create','00008002-0000-0000-0000-000000000001',repeat('b',64)),
 ('fulfillment-cancel-reservation','00008001-0000-0000-0000-000000000001','catalog.inventory.reserve','00008002-0000-0000-0000-000000000001',repeat('b',64)),
 ('fulfillment-cancel-order','00008001-0000-0000-0000-000000000001','operations.orders.create','00008002-0000-0000-0000-000000000001',repeat('b',64)),
 ('fulfillment-preparing-reservation','00008001-0000-0000-0000-000000000001','catalog.inventory.reserve','00008002-0000-0000-0000-000000000001',repeat('b',64)),
 ('fulfillment-preparing-order','00008001-0000-0000-0000-000000000001','operations.orders.create','00008002-0000-0000-0000-000000000001',repeat('b',64)),
 ('fulfillment-ready-cancel-reservation','00008001-0000-0000-0000-000000000001','catalog.inventory.reserve','00008002-0000-0000-0000-000000000001',repeat('b',64)),
 ('fulfillment-ready-cancel-order','00008001-0000-0000-0000-000000000001','operations.orders.create','00008002-0000-0000-0000-000000000001',repeat('b',64));
INSERT INTO catalogo.reservas_inventario(id,tenant_id,empresa_id,nodo_id,referencia_externa,idempotency_key,creado_por)
 VALUES('00008007-0000-0000-0000-000000000001','00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008004-0000-0000-0000-000000000001','ORDER-READY','fulfillment-reservation','00008001-0000-0000-0000-000000000001');
INSERT INTO catalogo.reservas_inventario(id,tenant_id,empresa_id,nodo_id,referencia_externa,idempotency_key,creado_por)
 VALUES('00008007-0000-0000-0000-000000000002','00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008004-0000-0000-0000-000000000001','ORDER-CANCEL','fulfillment-cancel-reservation','00008001-0000-0000-0000-000000000001');
INSERT INTO catalogo.reservas_inventario(id,tenant_id,empresa_id,nodo_id,estado,referencia_externa,idempotency_key,creado_por) VALUES
 ('00008007-0000-0000-0000-000000000003','00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008004-0000-0000-0000-000000000001','ACTIVE','ORDER-PREPARING','fulfillment-preparing-reservation','00008001-0000-0000-0000-000000000001'),
 ('00008007-0000-0000-0000-000000000004','00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008004-0000-0000-0000-000000000001','COMMITTED','ORDER-READY-CANCEL','fulfillment-ready-cancel-reservation','00008001-0000-0000-0000-000000000001');
INSERT INTO catalogo.reserva_inventario_lineas VALUES('00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008007-0000-0000-0000-000000000001','00008004-0000-0000-0000-000000000001','00008006-0000-0000-0000-000000000001',1);
INSERT INTO catalogo.reserva_inventario_lineas VALUES('00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008007-0000-0000-0000-000000000002','00008004-0000-0000-0000-000000000001','00008006-0000-0000-0000-000000000001',1);
INSERT INTO catalogo.reserva_inventario_lineas VALUES
 ('00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008007-0000-0000-0000-000000000003','00008004-0000-0000-0000-000000000001','00008006-0000-0000-0000-000000000001',1),
 ('00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008007-0000-0000-0000-000000000004','00008004-0000-0000-0000-000000000001','00008006-0000-0000-0000-000000000001',1);
INSERT INTO operaciones.pedidos(id,tenant_id,empresa_id,sucursal_id,cliente_id,numero,estado,moneda,subtotal,cliente_snapshot,entrega_snapshot,pago_snapshot,ventana_entrega_ref,metodo_entrega,reserva_inventario_ref,idempotency_key,creado_por,version)
 VALUES('00008008-0000-0000-0000-000000000001','00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008004-0000-0000-0000-000000000001','00008005-0000-0000-0000-000000000001','ORDER-READY','CONFIRMED','USD',15,'{}','{"latitude":10.48,"longitude":-66.9}','{}','slot','realtime','00008007-0000-0000-0000-000000000001','fulfillment-order','00008001-0000-0000-0000-000000000001',1);
INSERT INTO operaciones.pedidos(id,tenant_id,empresa_id,sucursal_id,cliente_id,numero,estado,moneda,subtotal,cliente_snapshot,entrega_snapshot,pago_snapshot,ventana_entrega_ref,metodo_entrega,reserva_inventario_ref,idempotency_key,creado_por,version)
 VALUES('00008008-0000-0000-0000-000000000002','00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008004-0000-0000-0000-000000000001','00008005-0000-0000-0000-000000000001','ORDER-CANCEL','PENDING','USD',15,'{}','{}','{"method":"cash","status":"PENDING_COLLECTION"}','slot','realtime','00008007-0000-0000-0000-000000000002','fulfillment-cancel-order','00008001-0000-0000-0000-000000000001',1);
INSERT INTO operaciones.pedidos(id,tenant_id,empresa_id,sucursal_id,cliente_id,numero,estado,moneda,subtotal,cliente_snapshot,entrega_snapshot,pago_snapshot,ventana_entrega_ref,metodo_entrega,reserva_inventario_ref,idempotency_key,creado_por,version) VALUES
 ('00008008-0000-0000-0000-000000000003','00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008004-0000-0000-0000-000000000001','00008005-0000-0000-0000-000000000001','ORDER-PREPARING','PREPARING','USD',15,'{}','{}','{}','slot','realtime','00008007-0000-0000-0000-000000000003','fulfillment-preparing-order','00008001-0000-0000-0000-000000000001',2),
 ('00008008-0000-0000-0000-000000000004','00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008004-0000-0000-0000-000000000001','00008005-0000-0000-0000-000000000001','ORDER-READY-CANCEL','READY','USD',15,'{}','{}','{}','slot','realtime','00008007-0000-0000-0000-000000000004','fulfillment-ready-cancel-order','00008001-0000-0000-0000-000000000001',3);
INSERT INTO operaciones.preparaciones(tenant_id,empresa_id,pedido_id,nodo_id,estado,iniciado_por,completado_en,version) VALUES
 ('00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000003','00008004-0000-0000-0000-000000000001','IN_PROGRESS','00008001-0000-0000-0000-000000000001',NULL,1),
 ('00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000004','00008004-0000-0000-0000-000000000001','COMPLETED','00008001-0000-0000-0000-000000000001',transaction_timestamp(),2);
INSERT INTO operaciones.pedido_lineas(id,tenant_id,empresa_id,pedido_id,posicion,producto_id,producto_nombre,cantidad,precio_unitario)
 VALUES('00008009-0000-0000-0000-000000000001','00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000001',1,'00008006-0000-0000-0000-000000000001','Public product',1,15);
INSERT INTO operaciones.pedido_lineas(id,tenant_id,empresa_id,pedido_id,posicion,producto_id,producto_nombre,cantidad,precio_unitario)
 VALUES('00008009-0000-0000-0000-000000000002','00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000002',1,'00008006-0000-0000-0000-000000000001','Public product',1,15);
INSERT INTO transporte.repartidores(id,tenant_id,usuario_id,codigo,nombre,telefono,estado,disponibilidad,acceso_estado,creado_por)
 VALUES('00008010-0000-0000-0000-000000000001','00008002-0000-0000-0000-000000000001','00008001-0000-0000-0000-000000000001','DRIVER','Driver','04140000000','ACTIVE','AVAILABLE','LINKED','00008001-0000-0000-0000-000000000001');
INSERT INTO transporte.repartidor_nodos VALUES('00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001','00008004-0000-0000-0000-000000000001','00008010-0000-0000-0000-000000000001',true,transaction_timestamp());
SELECT set_config('app.current_user_id','00008001-0000-0000-0000-000000000001',true),set_config('app.current_tenant_id','00008002-0000-0000-0000-000000000001',true),set_config('app.current_company_id','00008003-0000-0000-0000-000000000001',true),set_config('app.correlation_id','00008011-0000-0000-0000-000000000001',true),set_config('app.current_operation','operations.preparation.start',true);
INSERT INTO operaciones.pedido_eventos(tenant_id,empresa_id,pedido_id,estado_anterior,estado_nuevo,motivo,actor_id,correlation_id)
 VALUES('00008002-0000-0000-0000-000000000001','00008003-0000-0000-0000-000000000001',
  '00008008-0000-0000-0000-000000000004','OUT_FOR_DELIVERY','READY','DELIVERY_FAILED',
  '00008001-0000-0000-0000-000000000001','00008011-0000-0000-0000-000000000001');
SET LOCAL ROLE mastererp_app;
DO $$ DECLARE item jsonb; route jsonb; store jsonb; rid uuid; stock_before numeric; BEGIN
 IF operaciones.preparacion_directorio_leer('00008003-0000-0000-0000-000000000001',NULL,'ORDER',1,0)->>'total'<>'2'
  OR jsonb_array_length(operaciones.preparacion_directorio_leer('00008003-0000-0000-0000-000000000001',NULL,'ORDER',1,0)->'items')<>1
  OR operaciones.preparacion_directorio_leer('00008003-0000-0000-0000-000000000001',NULL,'ORDER',1,0)->>'next_offset'<>'1'
 THEN RAISE EXCEPTION 'Preparation directory pagination mismatch'; END IF;
 PERFORM set_config('app.current_operation','operations.orders.cancel',true);
 item:=operaciones.pedido_cancelar('00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000002',1,'CUSTOMER_REQUEST',NULL);
 IF item->>'status'<>'CANCELLED' OR item->'inventory'->>'status'<>'RELEASED'
 OR catalogo.inventario_leer('00008003-0000-0000-0000-000000000001','00008004-0000-0000-0000-000000000001','00008006-0000-0000-0000-000000000001')->>'reserved'<>'2'
 THEN RAISE EXCEPTION 'Coordinated cancellation mismatch'; END IF;
 PERFORM set_config('app.current_operation','operations.orders.cancel',true);
 item:=operaciones.pedido_cancelar('00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000003',2,'CUSTOMER_REQUEST',NULL);
 IF item->>'status'<>'CANCELLED' OR item->'inventory'->>'status'<>'RELEASED'
  OR operaciones.preparacion_leer('00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000003')->>'status'<>'CANCELLED'
 THEN RAISE EXCEPTION 'Preparing cancellation mismatch'; END IF;
 PERFORM set_config('app.current_operation','operations.orders.cancel',true);
 stock_before:=(catalogo.inventario_leer('00008003-0000-0000-0000-000000000001',
  '00008004-0000-0000-0000-000000000001','00008006-0000-0000-0000-000000000001')->>'stock')::numeric;
 PERFORM set_config('app.current_operation','operations.orders.transition',true);
 item:=operaciones.retorno_entrega_fallida_registrar('00008003-0000-0000-0000-000000000001',
  '00008008-0000-0000-0000-000000000004',3,
  '[{"product_id":"00008006-0000-0000-0000-000000000001","sellable":0.25,"damaged":0.25,"lost":0}]',
  'Recepción de prueba parcial','qa-failed-partial-first');
 IF item->>'status'<>'READY' OR item->>'version'<>'4'
 OR (operaciones.retorno_entrega_fallida_leer('00008003-0000-0000-0000-000000000001',
  '00008008-0000-0000-0000-000000000004')->0->>'pending')::numeric IS DISTINCT FROM 0.5
 THEN RAISE EXCEPTION 'Partial receipt must leave remaining units open'; END IF;
 PERFORM operaciones.retorno_entrega_fallida_registrar('00008003-0000-0000-0000-000000000001',
  '00008008-0000-0000-0000-000000000004',3,
  '[{"product_id":"00008006-0000-0000-0000-000000000001","sellable":0.25,"damaged":0.25,"lost":0}]',
  'Recepción de prueba parcial','qa-failed-partial-first');
 BEGIN
  PERFORM operaciones.retorno_entrega_fallida_registrar('00008003-0000-0000-0000-000000000001',
   '00008008-0000-0000-0000-000000000004',4,
   '[{"product_id":"00008006-0000-0000-0000-000000000001","sellable":1,"damaged":0,"lost":0}]',
   'Excede lo pendiente','qa-failed-partial-over');
  RAISE EXCEPTION 'Excess receipt was accepted';
 EXCEPTION WHEN check_violation THEN NULL; END;
 item:=operaciones.retorno_entrega_fallida_registrar('00008003-0000-0000-0000-000000000001',
  '00008008-0000-0000-0000-000000000004',4,
  '[{"product_id":"00008006-0000-0000-0000-000000000001","sellable":0,"damaged":0,"lost":0.5}]',
  'Faltante conciliado como merma','qa-failed-partial-last');
 IF item->>'status'<>'CANCELLED' OR item->'inventory'->>'status'<>'REVERSED'
  OR operaciones.preparacion_leer('00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000004')->>'status'<>'CANCELLED'
 THEN RAISE EXCEPTION 'Physical return cancellation mismatch'; END IF;
 IF NOT item->'history' @> '[{"reason":"FAILED_DELIVERY_RETURN_RECEIVED"}]'
 OR (catalogo.inventario_leer('00008003-0000-0000-0000-000000000001',
  '00008004-0000-0000-0000-000000000001','00008006-0000-0000-0000-000000000001')->>'stock')::numeric IS DISTINCT FROM stock_before+0.25
 THEN RAISE EXCEPTION 'Only sellable units must be restored once'; END IF;
 PERFORM set_config('app.current_operation','operations.preparation.start',true);
 item:=operaciones.preparacion_iniciar('00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000001','00008004-0000-0000-0000-000000000001',1);
 PERFORM set_config('app.current_operation','operations.preparation.item.update',true);
 item:=operaciones.preparacion_linea_marcar('00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000001','00008009-0000-0000-0000-000000000001',1,'DONE',NULL);
 PERFORM set_config('app.current_operation','operations.preparation.complete',true);
 item:=operaciones.preparacion_completar('00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000001',2);
 IF item->>'status'<>'COMPLETED' OR operaciones.pedidos_leer('00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000001')->>'status'<>'READY' THEN RAISE EXCEPTION 'Preparation completion mismatch'; END IF;
 PERFORM set_config('app.current_operation','operations.routes.create',true);
 route:=operaciones.ruta_crear('00008003-0000-0000-0000-000000000001','00008004-0000-0000-0000-000000000001',current_date,'slot','["00008008-0000-0000-0000-000000000001"]','fulfillment-route');rid:=(route->>'id')::uuid;
 IF operaciones.rutas_directorio_leer('00008003-0000-0000-0000-000000000001',NULL,'ORDER-READY',1,0)->>'total'<>'1'
  OR operaciones.rutas_directorio_leer('00008003-0000-0000-0000-000000000001',NULL,rid::text,1,0)->'items'->0->>'id'<>rid::text
 THEN RAISE EXCEPTION 'Routes directory search mismatch'; END IF;
 IF route->'stops'->0->>'order_number'<>'ORDER-READY'
  OR route->'stops'->0->'items'->0->>'name'<>'Public product'
  OR route->'stops'->0->'items'->0->>'quantity'<>'1'
 THEN RAISE EXCEPTION 'Driver route order detail mismatch'; END IF;
 PERFORM set_config('app.current_operation','operations.routes.assign',true);route:=operaciones.ruta_asignar('00008003-0000-0000-0000-000000000001',rid,1,'00008010-0000-0000-0000-000000000001');
 PERFORM set_config('app.current_operation','transport.routes.start',true);route:=operaciones.ruta_repartidor_iniciar('00008003-0000-0000-0000-000000000001');
 IF route->'route'->>'status'<>'IN_ROUTE' THEN RAISE EXCEPTION 'Driver route start mismatch'; END IF;
 item:=operaciones.pedidos_leer('00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000001');
 IF NOT item->'history' @> jsonb_build_array(jsonb_build_object(
  'status','OUT_FOR_DELIVERY','reason','ROUTE_STARTED','detail',rid::text))
 THEN RAISE EXCEPTION 'Route start history mismatch'; END IF;
 PERFORM set_config('app.current_operation','operations.orders.cancel',true);
 BEGIN
  PERFORM operaciones.pedido_cancelar('00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000001',(item->>'version')::bigint,'CUSTOMER_REQUEST',NULL);
  RAISE EXCEPTION 'In-route cancellation was accepted';
 EXCEPTION WHEN check_violation THEN NULL; END;
 PERFORM set_config('app.current_operation','transport.deliveries.execute',true);
 BEGIN
  PERFORM operaciones.ruta_entrega_registrar('00008003-0000-0000-0000-000000000001',rid,'00008008-0000-0000-0000-000000000001','DELIVERED','{"latitude":11.48,"longitude":-66.9,"accuracy_meters":10}');
 RAISE EXCEPTION 'Distant delivery evidence was accepted';
 EXCEPTION WHEN check_violation THEN NULL; END;
 route:=operaciones.ruta_entrega_registrar('00008003-0000-0000-0000-000000000001',rid,'00008008-0000-0000-0000-000000000001','FAILED','{"reason":"Customer absent"}');
 IF route->>'route_completed'<>'true' OR route->'route'->>'status'<>'COMPLETED'
  OR operaciones.pedidos_leer('00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000001')->>'status'<>'READY'
 THEN RAISE EXCEPTION 'Failed delivery coordination mismatch'; END IF;
 item:=operaciones.pedidos_leer('00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000001');
 IF item->'delivery_attempts'->0->>'status'<>'FAILED'
  OR item->'delivery_attempts'->0->>'stop_sequence'<>'1'
  OR item->'delivery_attempts'->0->'evidence'->>'reason'<>'Customer absent'
  OR NOT item->'history' @> '[{"reason":"DELIVERY_FAILED"}]'
 THEN RAISE EXCEPTION 'Failed delivery trace mismatch'; END IF;
 PERFORM set_config('app.current_operation','operations.orders.cancel',true);
 BEGIN
  PERFORM operaciones.pedido_cancelar('00008003-0000-0000-0000-000000000001',
   '00008008-0000-0000-0000-000000000001',(item->>'version')::bigint,'CUSTOMER_REQUEST',NULL);
  RAISE EXCEPTION 'Failed delivery was cancelled before physical receipt';
 EXCEPTION WHEN check_violation THEN
  IF SQLERRM<>'Physical return required before cancelling failed delivery' THEN RAISE; END IF;
 END;
 PERFORM set_config('app.current_operation','transport.deliveries.execute',true);
 IF transporte.repartidores_leer('00008003-0000-0000-0000-000000000001',NULL,'00008010-0000-0000-0000-000000000001')->>'availability'<>'AVAILABLE'
 THEN RAISE EXCEPTION 'Driver was not released after failed route'; END IF;
 PERFORM set_config('app.current_operation','operations.routes.create',true);
 route:=operaciones.ruta_crear('00008003-0000-0000-0000-000000000001','00008004-0000-0000-0000-000000000001',current_date,'slot','["00008008-0000-0000-0000-000000000001"]','fulfillment-route-retry');rid:=(route->>'id')::uuid;
 PERFORM set_config('app.current_operation','operations.routes.assign',true);route:=operaciones.ruta_asignar('00008003-0000-0000-0000-000000000001',rid,1,'00008010-0000-0000-0000-000000000001');
 PERFORM set_config('app.current_operation','operations.routes.transition',true);route:=operaciones.ruta_transicionar('00008003-0000-0000-0000-000000000001',rid,2,'IN_ROUTE');
 PERFORM set_config('app.current_operation','transport.deliveries.execute',true);
 route:=operaciones.ruta_entrega_registrar('00008003-0000-0000-0000-000000000001',rid,'00008008-0000-0000-0000-000000000001','DELIVERED','{"latitude":10.48,"longitude":-66.9,"accuracy_meters":10}');
 IF route->>'route_completed'<>'true' OR route->'route'->>'status'<>'COMPLETED' OR operaciones.pedidos_leer('00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000001')->>'status'<>'DELIVERED' THEN RAISE EXCEPTION 'Driver route completion mismatch'; END IF;
 item:=operaciones.pedidos_leer('00008003-0000-0000-0000-000000000001','00008008-0000-0000-0000-000000000001');
 IF jsonb_array_length(item->'delivery_attempts')<>2
  OR NOT item->'delivery_attempts' @> '[{"status":"DELIVERED"}]'
  OR NOT item->'history' @> '[{"reason":"DELIVERY_COMPLETED"}]'
 THEN RAISE EXCEPTION 'Completed delivery trace mismatch'; END IF;
 route:=operaciones.ruta_entrega_registrar('00008003-0000-0000-0000-000000000001',rid,'00008008-0000-0000-0000-000000000001','DELIVERED','{"latitude":10.48,"longitude":-66.9,"accuracy_meters":10}');
 IF route->>'idempotent'<>'true' OR route->>'route_completed'<>'true' THEN RAISE EXCEPTION 'Driver delivery retry mismatch'; END IF;
 IF transporte.repartidores_leer('00008003-0000-0000-0000-000000000001',NULL,'00008010-0000-0000-0000-000000000001')->>'availability'<>'AVAILABLE' THEN RAISE EXCEPTION 'Driver was not released'; END IF;
 route:=operaciones.ruta_repartidor_actual('00008003-0000-0000-0000-000000000001');
 IF route->'route'<>'null'::jsonb OR jsonb_array_length(route->'routes')<>2
  OR route->'routes'->0->>'status'<>'COMPLETED' OR route->'routes'->0->>'created_at' IS NULL
 THEN RAISE EXCEPTION 'Driver route history mismatch'; END IF;
 PERFORM set_config('app.current_operation','digital_sales.ecommerce.configure',true);store:=ventas_digitales.tienda_configurar('00008003-0000-0000-0000-000000000001',NULL,'00008004-0000-0000-0000-000000000001','shop.example.test','Test shop',NULL,'{"branding":{"primaryColor":"#123456"}}');
 store:=ventas_digitales.tienda_configurar('00008003-0000-0000-0000-000000000001',(store->>'id')::uuid,NULL,NULL,NULL,1,'{"status":"ACTIVE"}');
 store:=ventas_digitales.catalogo_publico('shop.example.test',20);
 IF jsonb_array_length(store->'products')<>1 OR store->'store'->>'name'<>'Test shop' THEN RAISE EXCEPTION 'Public catalog mismatch'; END IF;
 IF has_table_privilege('mastererp_app','operaciones.rutas','INSERT,UPDATE,DELETE') OR has_table_privilege('mastererp_app','ventas_digitales.tiendas','INSERT,UPDATE,DELETE') THEN RAISE EXCEPTION 'Direct fulfillment DML leaked'; END IF;
END $$;
ROLLBACK;
