-- Both released and reversed reservations have resolved their stock effects.
CREATE OR REPLACE FUNCTION administracion.venta_anular(
 p_empresa uuid,p_pedido uuid,p_version bigint,p_motivo text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,operaciones,plataforma,organizacion,catalogo,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); actor uuid:=plataforma.current_app_user_id();
 correlation uuid; link administracion.ventas_origen%ROWTYPE; pedido operaciones.pedidos%ROWTYPE;
BEGIN
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'administracion.venta.anular'
 OR plataforma.has_current_tenant_capability('erp.finance','administration.sales.write',p_empresa) IS NOT TRUE
 OR plataforma.has_current_tenant_capability('erp.operations','operations.orders.read',p_empresa) IS NOT TRUE
 THEN RAISE EXCEPTION 'Sale cancellation denied' USING ERRCODE='42501'; END IF;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 IF p_empresa IS NULL OR p_pedido IS NULL OR p_version IS NULL OR p_motivo IS NULL
 OR length(btrim(p_motivo)) NOT BETWEEN 1 AND 300 OR correlation IS NULL
 THEN RAISE EXCEPTION 'Invalid cancellation' USING ERRCODE='22023'; END IF;
 PERFORM 1 FROM organizacion.companies WHERE tenant_id=tenant AND id=p_empresa FOR UPDATE;
 SELECT * INTO pedido FROM operaciones.pedidos WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_pedido FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE='P0002'; END IF;
 IF plataforma.has_current_tenant_capability('erp.finance','administration.sales.write',p_empresa,pedido.sucursal_id) IS NOT TRUE
 THEN RAISE EXCEPTION 'Sale branch denied' USING ERRCODE='42501'; END IF;
 SELECT * INTO link FROM administracion.ventas_origen WHERE tenant_id=tenant AND empresa_id=p_empresa AND pedido_id=p_pedido FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Sale not found' USING ERRCODE='P0002'; END IF;
 IF link.version<>p_version THEN RAISE EXCEPTION 'Stale sale version' USING ERRCODE='40001'; END IF;
 IF pedido.estado<>'CANCELLED' THEN RAISE EXCEPTION 'Cancel order through Operations first' USING ERRCODE='23514'; END IF;
 PERFORM 1 FROM catalogo.reservas_inventario WHERE tenant_id=tenant AND empresa_id=p_empresa
 AND id::text=pedido.reserva_inventario_ref FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Inventory reservation must be resolved before cancellation' USING ERRCODE='23514'; END IF;
 PERFORM 1 FROM administracion.documentos WHERE id=link.venta_id FOR UPDATE;
 IF EXISTS(SELECT 1 FROM administracion.documentos WHERE documento_origen_id=link.venta_id)
 OR EXISTS(SELECT 1 FROM administracion.relaciones_documento WHERE origen_id=link.venta_id OR destino_id=link.venta_id)
 OR EXISTS(SELECT 1 FROM administracion.partidas_cartera WHERE documento_id=link.venta_id)
 OR EXISTS(SELECT 1 FROM catalogo.reservas_inventario WHERE tenant_id=tenant AND empresa_id=p_empresa
 AND (id::text=pedido.reserva_inventario_ref OR referencia_externa=p_pedido::text) AND estado NOT IN ('RELEASED','REVERSED'))
 THEN RAISE EXCEPTION 'Downstream effects prevent basic cancellation' USING ERRCODE='23514'; END IF;
 IF link.estado='CANCELLED' THEN RETURN jsonb_build_object('id',link.venta_id,'estado',link.estado,'version',link.version); END IF;
 UPDATE administracion.ventas_origen SET estado='CANCELLED',version=version+1,
 cancelado_por=actor,cancelado_en=transaction_timestamp(),motivo_cancelacion=btrim(p_motivo)
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND pedido_id=p_pedido;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.2.1.1.3-ventas','venta',link.venta_id,'administracion.venta.anular',correlation,
 jsonb_build_object('empresa_id',p_empresa,'resultado','succeeded'));
 RETURN jsonb_build_object('id',link.venta_id,'estado','CANCELLED','version',link.version+1);
END $$;
