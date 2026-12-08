-- La mercadería de una entrega fallida sigue fuera del inventario del nodo.
CREATE OR REPLACE FUNCTION operaciones.pedido_cancelar(
 p_empresa uuid,p_pedido uuid,p_version bigint,p_motivo text,p_detalle text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,catalogo,administracion,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); actor uuid:=plataforma.current_app_user_id();
 current operaciones.pedidos%ROWTYPE; prep operaciones.preparaciones%ROWTYPE;
 reservation catalogo.reservas_inventario%ROWTYPE; sale administracion.ventas_origen%ROWTYPE;
 inventory_result jsonb; sale_result jsonb; correlation uuid; failed_delivery boolean; receiving_return boolean;
BEGIN
 IF p_empresa IS NULL OR p_pedido IS NULL OR p_version IS NULL
 OR length(btrim(p_motivo)) NOT BETWEEN 1 AND 80 OR (p_detalle IS NOT NULL AND length(p_detalle)>500)
 THEN RAISE EXCEPTION 'Invalid cancellation' USING ERRCODE='22023'; END IF;
 IF plataforma.has_current_tenant_capability('erp.operations','operations.orders.write',p_empresa) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'operations.orders.cancel'
 THEN RAISE EXCEPTION 'Order cancellation denied' USING ERRCODE='42501'; END IF;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 IF correlation IS NULL THEN RAISE EXCEPTION 'Correlation required' USING ERRCODE='22023'; END IF;
 SELECT * INTO current FROM operaciones.pedidos
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_pedido FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE='P0002'; END IF;
 IF current.estado='CANCELLED' THEN RETURN operaciones.pedidos_leer(p_empresa,p_pedido); END IF;
 IF current.version<>p_version THEN RAISE EXCEPTION 'Stale order version' USING ERRCODE='40001'; END IF;
 IF current.estado='OUT_FOR_DELIVERY' THEN
  RAISE EXCEPTION 'Close delivery as failed before cancellation' USING ERRCODE='23514'; END IF;
 IF current.estado NOT IN ('PENDING','CONFIRMED','PREPARING','READY') THEN
  RAISE EXCEPTION 'Order cannot be cancelled' USING ERRCODE='23514'; END IF;
 SELECT EXISTS (
  SELECT 1 FROM operaciones.pedido_eventos
  WHERE (tenant_id,empresa_id,pedido_id)=(tenant,p_empresa,p_pedido)
   AND motivo='DELIVERY_FAILED' AND estado_anterior='OUT_FOR_DELIVERY' AND estado_nuevo='READY'
 ) INTO failed_delivery;
 receiving_return:=btrim(p_motivo)='FAILED_DELIVERY_RETURN_RECEIVED';
 IF receiving_return THEN
  IF current.estado<>'READY' OR NOT failed_delivery OR current.ruta_ref IS NOT NULL THEN
   RAISE EXCEPTION 'Failed delivery must be ready and off route for physical receipt' USING ERRCODE='23514';
  END IF;
  IF length(btrim(COALESCE(p_detalle,'')))<3 THEN
   RAISE EXCEPTION 'Physical return evidence required' USING ERRCODE='22023';
  END IF;
 ELSIF current.estado='READY' AND failed_delivery THEN
  RAISE EXCEPTION 'Physical return required before cancelling failed delivery' USING ERRCODE='23514';
 END IF;
 SELECT * INTO reservation FROM catalogo.reservas_inventario
 WHERE tenant_id=tenant AND empresa_id=p_empresa
 AND (id::text=current.reserva_inventario_ref OR referencia_externa=current.reserva_inventario_ref) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Inventory reservation not found' USING ERRCODE='P0002'; END IF;
 IF receiving_return THEN
  IF plataforma.has_current_tenant_capability(
   'erp.catalog','catalog.inventory.returns.receive',p_empresa,reservation.nodo_id) IS NOT TRUE THEN
   RAISE EXCEPTION 'Physical return receipt denied' USING ERRCODE='42501';
  END IF;
  IF reservation.estado<>'COMMITTED' OR reservation.nodo_id IS DISTINCT FROM current.sucursal_id THEN
   RAISE EXCEPTION 'Committed stock at the original node is required for physical receipt' USING ERRCODE='23514';
  END IF;
 END IF;
 IF reservation.estado='ACTIVE' THEN
  PERFORM set_config('app.current_operation','catalog.inventory.reservation.finalize',true);
  inventory_result:=catalogo.inventario_reserva_finalizar(p_empresa,reservation.id,'RELEASE',btrim(p_motivo));
 ELSIF reservation.estado='COMMITTED' AND current.estado='READY' THEN
  PERFORM set_config('app.current_operation','operations.orders.cancel.inventory',true);
  inventory_result:=catalogo.inventario_reserva_revertir(p_empresa,reservation.id,btrim(p_motivo));
 ELSE
  RAISE EXCEPTION 'Inventory state prevents cancellation' USING ERRCODE='23514';
 END IF;
 SELECT * INTO prep FROM operaciones.preparaciones
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND pedido_id=p_pedido FOR UPDATE;
 IF FOUND THEN
  IF current.estado='PREPARING' AND prep.estado<>'IN_PROGRESS' OR current.estado='READY' AND prep.estado<>'COMPLETED'
  THEN RAISE EXCEPTION 'Preparation state prevents cancellation' USING ERRCODE='23514'; END IF;
  UPDATE operaciones.preparaciones SET estado='CANCELLED',version=version+1
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND pedido_id=p_pedido;
 END IF;
 UPDATE operaciones.pedidos SET estado='CANCELLED',ruta_ref=NULL,version=version+1,
  actualizado_en=transaction_timestamp() WHERE id=p_pedido;
 INSERT INTO operaciones.pedido_eventos(tenant_id,empresa_id,pedido_id,estado_anterior,estado_nuevo,
  motivo,detalle,actor_id,correlation_id)
 VALUES(tenant,p_empresa,p_pedido,current.estado,'CANCELLED',btrim(p_motivo),
  NULLIF(btrim(p_detalle),''),actor,correlation);
 SELECT * INTO sale FROM administracion.ventas_origen
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND pedido_id=p_pedido FOR UPDATE;
 IF FOUND THEN
  PERFORM set_config('app.current_operation','administracion.venta.anular',true);
  sale_result:=administracion.venta_anular(p_empresa,p_pedido,sale.version,btrim(p_motivo));
 END IF;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,
  correlation_id,metadata)
 VALUES(tenant,actor,'2.3.1-orders','pedido',p_pedido,'operations.orders.cancel',correlation,
  jsonb_build_object('empresa_id',p_empresa,'estado_anterior',current.estado,'resultado','succeeded',
   'retorno_fisico',receiving_return));
 PERFORM set_config('app.current_operation','operations.orders.cancel',true);
 RETURN operaciones.pedidos_leer(p_empresa,p_pedido)
  || jsonb_build_object('inventory',inventory_result,'sale',sale_result);
END $$;

-- Serializar la nueva ruta con la recepción de un intento fallido.
CREATE OR REPLACE FUNCTION operaciones.bloquear_ruta_durante_retorno_fisico()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,pg_temp AS $$
DECLARE order_status text; assigned_route text;
BEGIN
 IF EXISTS (
  SELECT 1 FROM operaciones.pedido_eventos
  WHERE (tenant_id,empresa_id,pedido_id)=(NEW.tenant_id,NEW.empresa_id,NEW.pedido_id)
   AND motivo='DELIVERY_FAILED' AND estado_anterior='OUT_FOR_DELIVERY' AND estado_nuevo='READY'
 ) THEN
  SELECT estado,ruta_ref INTO order_status,assigned_route FROM operaciones.pedidos
  WHERE (tenant_id,empresa_id,id)=(NEW.tenant_id,NEW.empresa_id,NEW.pedido_id)
  FOR UPDATE;
  IF order_status IS DISTINCT FROM 'READY' OR assigned_route IS NOT NULL THEN
   RAISE EXCEPTION 'Failed delivery is not available for another route' USING ERRCODE='23514';
  END IF;
 END IF;
 RETURN NEW;
END $$;

REVOKE ALL ON FUNCTION operaciones.bloquear_ruta_durante_retorno_fisico() FROM PUBLIC;
DROP TRIGGER IF EXISTS ruta_paradas_guardar_retorno_fisico ON operaciones.ruta_paradas;
CREATE TRIGGER ruta_paradas_guardar_retorno_fisico BEFORE INSERT ON operaciones.ruta_paradas
 FOR EACH ROW EXECUTE FUNCTION operaciones.bloquear_ruta_durante_retorno_fisico();
