CREATE TABLE IF NOT EXISTS operaciones.recepciones_entrega_fallida (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 tenant_id uuid NOT NULL,
 empresa_id uuid NOT NULL,
 pedido_id uuid NOT NULL,
 nodo_id uuid NOT NULL,
 actor_id uuid NOT NULL REFERENCES plataforma.users(id),
 idempotency_key text NOT NULL,
 version_pedido bigint NOT NULL,
 partidas jsonb NOT NULL,
 evidencia text NOT NULL,
 correlation_id uuid NOT NULL,
 creado_en timestamptz NOT NULL DEFAULT transaction_timestamp(),
 UNIQUE(tenant_id,empresa_id,pedido_id,idempotency_key),
 FOREIGN KEY(tenant_id,empresa_id,pedido_id) REFERENCES operaciones.pedidos(tenant_id,empresa_id,id),
 FOREIGN KEY(tenant_id,empresa_id,nodo_id) REFERENCES operaciones.nodos(tenant_id,empresa_id,id)
);
ALTER TABLE operaciones.recepciones_entrega_fallida ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON operaciones.recepciones_entrega_fallida FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION operaciones.retorno_entrega_fallida_leer(p_empresa uuid,p_pedido uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,operaciones,catalogo,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); result jsonb;
BEGIN
 IF plataforma.has_current_tenant_capability('erp.operations','operations.orders.read',p_empresa) IS NOT TRUE THEN
  RAISE EXCEPTION 'Failed delivery receipts read denied' USING ERRCODE='42501';
 END IF;
 WITH totals AS (
  SELECT (i->>'product_id')::uuid AS product_id,sum((i->>'sellable')::numeric) AS sellable,
   sum((i->>'damaged')::numeric) AS damaged,sum((i->>'lost')::numeric) AS lost
  FROM operaciones.recepciones_entrega_fallida receipt
  CROSS JOIN LATERAL jsonb_array_elements(receipt.partidas) i
  WHERE (receipt.tenant_id,receipt.empresa_id,receipt.pedido_id)=(tenant,p_empresa,p_pedido)
  GROUP BY 1
 )
 SELECT jsonb_agg(jsonb_build_object('product_id',l.producto_id,'quantity',l.cantidad,
  'sellable',coalesce(t.sellable,0),'damaged',coalesce(t.damaged,0),'lost',coalesce(t.lost,0),
  'pending',l.cantidad-coalesce(t.sellable+t.damaged+t.lost,0)) ORDER BY l.producto_id)
 INTO result
 FROM operaciones.pedidos o JOIN catalogo.reservas_inventario r
 ON (r.tenant_id,r.empresa_id)=(o.tenant_id,o.empresa_id)
 AND (r.id::text=o.reserva_inventario_ref OR r.referencia_externa=o.reserva_inventario_ref)
 JOIN catalogo.reserva_inventario_lineas l
 ON (l.tenant_id,l.empresa_id,l.reserva_id)=(r.tenant_id,r.empresa_id,r.id)
 LEFT JOIN totals t ON t.product_id=l.producto_id
 WHERE (o.tenant_id,o.empresa_id,o.id)=(tenant,p_empresa,p_pedido)
  AND (o.estado='READY' OR EXISTS (
   SELECT 1 FROM operaciones.recepciones_entrega_fallida receipt
   WHERE (receipt.tenant_id,receipt.empresa_id,receipt.pedido_id)=(tenant,p_empresa,p_pedido)
  ));
 RETURN coalesce(result,'[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION operaciones.retorno_entrega_fallida_registrar(
 p_empresa uuid,p_pedido uuid,p_version bigint,p_partidas jsonb,p_evidencia text,p_clave text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,catalogo,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); actor uuid:=plataforma.current_app_user_id();
 correlation uuid:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 pedido operaciones.pedidos%ROWTYPE; reserva catalogo.reservas_inventario%ROWTYPE;
 replay operaciones.recepciones_entrega_fallida%ROWTYPE; receipt_id uuid;
 line record; inventory catalogo.inventarios%ROWTYPE; totals jsonb; closing jsonb;
BEGIN
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'operations.orders.transition'
 OR plataforma.has_current_tenant_capability('erp.operations','operations.orders.write',p_empresa) IS NOT TRUE THEN
  RAISE EXCEPTION 'Failed delivery receipt denied' USING ERRCODE='42501';
 END IF;
 IF correlation IS NULL OR p_version IS NULL OR p_version<1
 OR length(btrim(coalesce(p_evidencia,''))) NOT BETWEEN 3 AND 500
 OR length(btrim(coalesce(p_clave,''))) NOT BETWEEN 1 AND 100
 OR jsonb_typeof(p_partidas) IS DISTINCT FROM 'array' THEN
  RAISE EXCEPTION 'Invalid failed delivery receipt' USING ERRCODE='22023';
 END IF;
 IF jsonb_array_length(p_partidas) NOT BETWEEN 1 AND 100 OR EXISTS (
  SELECT 1 FROM jsonb_array_elements(p_partidas) i
  WHERE jsonb_typeof(i) IS DISTINCT FROM 'object' OR NOT(i ?& ARRAY['product_id','sellable','damaged','lost'])
   OR jsonb_typeof(i->'product_id') IS DISTINCT FROM 'string'
   OR jsonb_typeof(i->'sellable') IS DISTINCT FROM 'number'
   OR jsonb_typeof(i->'damaged') IS DISTINCT FROM 'number'
   OR jsonb_typeof(i->'lost') IS DISTINCT FROM 'number'
 ) THEN RAISE EXCEPTION 'Invalid failed delivery receipt items' USING ERRCODE='22023'; END IF;
 SELECT * INTO pedido FROM operaciones.pedidos
 WHERE (tenant_id,empresa_id,id)=(tenant,p_empresa,p_pedido) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE='P0002'; END IF;
 IF plataforma.has_current_tenant_capability(
  'erp.catalog','catalog.inventory.returns.receive',p_empresa,pedido.sucursal_id) IS NOT TRUE THEN
  RAISE EXCEPTION 'Physical return receipt denied' USING ERRCODE='42501';
 END IF;
 SELECT * INTO replay FROM operaciones.recepciones_entrega_fallida
 WHERE (tenant_id,empresa_id,pedido_id,idempotency_key)=(tenant,p_empresa,p_pedido,p_clave);
 IF FOUND THEN
  IF replay.actor_id<>actor OR replay.version_pedido<>p_version OR replay.partidas<>p_partidas
  OR replay.evidencia<>btrim(p_evidencia) THEN
   RAISE EXCEPTION 'Idempotency conflict' USING ERRCODE='23505';
  END IF;
  RETURN operaciones.pedidos_leer(p_empresa,p_pedido);
 END IF;
 IF pedido.version<>p_version THEN RAISE EXCEPTION 'Stale order version' USING ERRCODE='40001'; END IF;
 IF pedido.estado<>'READY' OR pedido.ruta_ref IS NOT NULL OR NOT EXISTS (
  SELECT 1 FROM operaciones.pedido_eventos WHERE (tenant_id,empresa_id,pedido_id)=(tenant,p_empresa,p_pedido)
   AND motivo='DELIVERY_FAILED' AND estado_anterior='OUT_FOR_DELIVERY' AND estado_nuevo='READY'
 ) THEN RAISE EXCEPTION 'Failed delivery must be ready and off route for physical receipt' USING ERRCODE='23514'; END IF;
 SELECT * INTO reserva FROM catalogo.reservas_inventario
 WHERE (tenant_id,empresa_id,nodo_id)=(tenant,p_empresa,pedido.sucursal_id)
  AND (id::text=pedido.reserva_inventario_ref OR referencia_externa=pedido.reserva_inventario_ref)
 FOR UPDATE;
 IF NOT FOUND OR reserva.estado<>'COMMITTED' THEN
  RAISE EXCEPTION 'Committed stock at the original node is required for physical receipt' USING ERRCODE='23514';
 END IF;
 totals:=operaciones.retorno_entrega_fallida_leer(p_empresa,p_pedido);
 IF EXISTS (
  SELECT (i->>'product_id')::uuid FROM jsonb_array_elements(p_partidas) i GROUP BY 1 HAVING count(*)>1
 ) OR EXISTS (
  SELECT 1 FROM jsonb_to_recordset(p_partidas) AS item(product_id uuid,sellable numeric,damaged numeric,lost numeric)
  LEFT JOIN jsonb_to_recordset(totals) AS prior(product_id uuid,pending numeric) USING(product_id)
  WHERE prior.product_id IS NULL OR least(item.sellable,item.damaged,item.lost)<0
   OR greatest(scale(item.sellable),scale(item.damaged),scale(item.lost))>6
   OR item.sellable+item.damaged+item.lost<=0
   OR item.sellable+item.damaged+item.lost>prior.pending
 ) THEN RAISE EXCEPTION 'Failed delivery receipt exceeds remaining quantities' USING ERRCODE='23514'; END IF;
 INSERT INTO operaciones.recepciones_entrega_fallida(tenant_id,empresa_id,pedido_id,nodo_id,actor_id,
  idempotency_key,version_pedido,partidas,evidencia,correlation_id)
 VALUES(tenant,p_empresa,p_pedido,reserva.nodo_id,actor,p_clave,p_version,p_partidas,btrim(p_evidencia),correlation)
 RETURNING id INTO receipt_id;
 FOR line IN SELECT * FROM jsonb_to_recordset(p_partidas)
  AS item(product_id uuid,sellable numeric) WHERE sellable>0 ORDER BY product_id
 LOOP
  SELECT * INTO STRICT inventory FROM catalogo.inventarios
  WHERE (tenant_id,empresa_id,nodo_id,producto_id)=(tenant,p_empresa,reserva.nodo_id,line.product_id) FOR UPDATE;
  UPDATE catalogo.inventarios SET existencia=existencia+line.sellable,version=version+1,
   actualizado_por=actor,actualizado_en=transaction_timestamp()
  WHERE (tenant_id,empresa_id,nodo_id,producto_id)=(tenant,p_empresa,reserva.nodo_id,line.product_id);
  INSERT INTO catalogo.movimientos_inventario(tenant_id,empresa_id,nodo_id,producto_id,tipo,cantidad,
   anterior,nuevo,motivo,referencia,actor_id,correlation_id)
  VALUES(tenant,p_empresa,reserva.nodo_id,line.product_id,'RESTOCK',line.sellable,inventory.existencia,
   inventory.existencia+line.sellable,'FAILED_DELIVERY_RETURN_RECEIVED',receipt_id::text,actor,correlation);
 END LOOP;
 totals:=operaciones.retorno_entrega_fallida_leer(p_empresa,p_pedido);
 IF EXISTS (SELECT 1 FROM jsonb_array_elements(totals) row WHERE (row->>'pending')::numeric>0) THEN
  UPDATE operaciones.pedidos SET version=version+1,actualizado_en=transaction_timestamp() WHERE id=p_pedido;
  INSERT INTO operaciones.pedido_eventos(tenant_id,empresa_id,pedido_id,estado_anterior,estado_nuevo,motivo,detalle,actor_id,correlation_id)
  VALUES(tenant,p_empresa,p_pedido,'READY','READY','FAILED_DELIVERY_PARTIAL_RETURN',btrim(p_evidencia),actor,correlation);
  RETURN operaciones.pedidos_leer(p_empresa,p_pedido);
 END IF;
 UPDATE catalogo.reservas_inventario SET estado='REVERSED',actualizado_en=transaction_timestamp() WHERE id=reserva.id;
 PERFORM set_config('app.current_operation','operations.orders.cancel',true);
 closing:=operaciones.pedido_cancelar(p_empresa,p_pedido,p_version,'FAILED_DELIVERY_RETURN_RECEIVED',p_evidencia);
 PERFORM set_config('app.current_operation','operations.orders.transition',true);
 RETURN closing;
END $$;

REVOKE ALL ON FUNCTION operaciones.retorno_entrega_fallida_leer(uuid,uuid),
 operaciones.retorno_entrega_fallida_registrar(uuid,uuid,bigint,jsonb,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.retorno_entrega_fallida_leer(uuid,uuid),
 operaciones.retorno_entrega_fallida_registrar(uuid,uuid,bigint,jsonb,text,text) TO mastererp_app;

CREATE OR REPLACE FUNCTION operaciones.pedido_cancelar(
 p_empresa uuid,p_pedido uuid,p_version bigint,p_motivo text,p_detalle text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,catalogo,administracion,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); actor uuid:=plataforma.current_app_user_id();
 current operaciones.pedidos%ROWTYPE; prep operaciones.preparaciones%ROWTYPE;
 reservation catalogo.reservas_inventario%ROWTYPE; sale administracion.ventas_origen%ROWTYPE;
 inventory_result jsonb; sale_result jsonb; correlation uuid; failed_delivery boolean; receiving_return boolean; refund_review boolean:=false;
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
  IF EXISTS(SELECT 1 FROM operaciones.recepciones_entrega_fallida
    WHERE (tenant_id,empresa_id,pedido_id)=(tenant,p_empresa,p_pedido)) AND (
     reservation.estado<>'REVERSED' OR EXISTS (
      SELECT 1 FROM jsonb_array_elements(operaciones.retorno_entrega_fallida_leer(p_empresa,p_pedido)) line
      WHERE (line->>'pending')::numeric<>0
     )
  ) THEN
   RAISE EXCEPTION 'Only the recorded return quantities may close this order' USING ERRCODE='23514';
  END IF;
  IF plataforma.has_current_tenant_capability(
   'erp.catalog','catalog.inventory.returns.receive',p_empresa,reservation.nodo_id) IS NOT TRUE THEN
   RAISE EXCEPTION 'Physical return receipt denied' USING ERRCODE='42501';
  END IF;
  IF reservation.estado NOT IN ('COMMITTED','REVERSED') OR reservation.nodo_id IS DISTINCT FROM current.sucursal_id THEN
   RAISE EXCEPTION 'Committed stock at the original node is required for physical receipt' USING ERRCODE='23514';
  END IF;
 END IF;
 IF receiving_return AND reservation.estado='REVERSED' THEN
  refund_review:=COALESCE(current.pago_snapshot->>'status' IN ('VALIDATED','PAID'),false)
   OR NULLIF(current.pago_snapshot->>'paid_at','') IS NOT NULL;
  inventory_result:=jsonb_build_object('reservation_ref',reservation.id,'status','REVERSED');
 ELSIF reservation.estado='ACTIVE' THEN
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
 IF FOUND AND NOT refund_review THEN
  PERFORM set_config('app.current_operation','administracion.venta.anular',true);
  sale_result:=administracion.venta_anular(p_empresa,p_pedido,sale.version,btrim(p_motivo));
 END IF;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,
  correlation_id,metadata)
 VALUES(tenant,actor,'2.3.1-orders','pedido',p_pedido,'operations.orders.cancel',correlation,
  jsonb_build_object('empresa_id',p_empresa,'estado_anterior',current.estado,'resultado','succeeded',
   'retorno_fisico',receiving_return,'revision_reembolso',refund_review));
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
  IF order_status IS DISTINCT FROM 'READY' OR assigned_route IS NOT NULL OR EXISTS (
   SELECT 1 FROM operaciones.recepciones_entrega_fallida
   WHERE (tenant_id,empresa_id,pedido_id)=(NEW.tenant_id,NEW.empresa_id,NEW.pedido_id)
  ) THEN
   RAISE EXCEPTION 'Failed delivery is not available for another route' USING ERRCODE='23514';
  END IF;
 END IF;
 RETURN NEW;
END $$;

REVOKE ALL ON FUNCTION operaciones.bloquear_ruta_durante_retorno_fisico() FROM PUBLIC;
DROP TRIGGER IF EXISTS ruta_paradas_guardar_retorno_fisico ON operaciones.ruta_paradas;
CREATE TRIGGER ruta_paradas_guardar_retorno_fisico BEFORE INSERT ON operaciones.ruta_paradas
 FOR EACH ROW EXECUTE FUNCTION operaciones.bloquear_ruta_durante_retorno_fisico();
