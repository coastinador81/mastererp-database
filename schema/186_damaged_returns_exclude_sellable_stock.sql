CREATE OR REPLACE FUNCTION operaciones.devolucion_recibir(
 p_empresa uuid,p_devolucion uuid,p_version bigint,p_nodo uuid,p_items jsonb,p_detalle text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,catalogo,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); actor uuid:=plataforma.current_app_user_id();
 current operaciones.devoluciones_pedido%ROWTYPE; correlation uuid; item record; inventory catalogo.inventarios%ROWTYPE;
BEGIN
 IF p_version<1 OR p_nodo IS NULL OR jsonb_typeof(p_items)<>'array' OR jsonb_array_length(p_items)=0
 OR length(btrim(COALESCE(p_detalle,''))) NOT BETWEEN 3 AND 500
 THEN RAISE EXCEPTION 'Invalid return receipt' USING ERRCODE='22023'; END IF;
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'catalog.inventory.returns.receive'
 OR plataforma.has_current_tenant_capability('erp.catalog','catalog.inventory.returns.receive',p_empresa,p_nodo) IS NOT TRUE
 THEN RAISE EXCEPTION 'Return receipt denied' USING ERRCODE='42501'; END IF;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 SELECT * INTO current FROM operaciones.devoluciones_pedido
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_devolucion FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Return not found' USING ERRCODE='P0002'; END IF;
 IF current.version<>p_version THEN RAISE EXCEPTION 'Stale return version' USING ERRCODE='40001'; END IF;
 IF current.estado<>'AUTHORIZED' THEN RAISE EXCEPTION 'Authorized return required' USING ERRCODE='23514'; END IF;
 IF jsonb_array_length(p_items)<>(SELECT count(*) FROM operaciones.devolucion_pedido_lineas
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND devolucion_id=p_devolucion)
 OR EXISTS(SELECT 1 FROM jsonb_array_elements(p_items) i
  LEFT JOIN operaciones.devolucion_pedido_lineas l ON l.tenant_id=tenant AND l.empresa_id=p_empresa
   AND l.devolucion_id=p_devolucion AND l.id=(i->>'return_item_id')::uuid
  WHERE jsonb_typeof(i)<>'object' OR NOT(i ?& ARRAY['return_item_id','received_quantity','restocked_quantity','condition'])
   OR l.id IS NULL OR (i->>'received_quantity')::numeric<0
   OR (i->>'received_quantity')::numeric>l.cantidad_autorizada
   OR (i->>'restocked_quantity')::numeric<0
   OR (i->>'restocked_quantity')::numeric>(i->>'received_quantity')::numeric
   OR (i->>'condition'='DAMAGED' AND (i->>'restocked_quantity')::numeric>0)
   OR i->>'condition' NOT IN ('SELLABLE','DAMAGED','INCOMPLETE','OTHER'))
 OR EXISTS(SELECT i->>'return_item_id' FROM jsonb_array_elements(p_items) i GROUP BY 1 HAVING count(*)>1)
 THEN RAISE EXCEPTION 'Invalid return receipt items' USING ERRCODE='23514'; END IF;
 FOR item IN SELECT l.id,l.pedido_linea_id,ol.producto_id,(i->>'received_quantity')::numeric received,
  (i->>'restocked_quantity')::numeric restocked,i->>'condition' condition
  FROM jsonb_array_elements(p_items) i JOIN operaciones.devolucion_pedido_lineas l
   ON l.id=(i->>'return_item_id')::uuid AND l.tenant_id=tenant AND l.empresa_id=p_empresa AND l.devolucion_id=p_devolucion
  JOIN operaciones.pedido_lineas ol ON ol.id=l.pedido_linea_id
 LOOP
  UPDATE operaciones.devolucion_pedido_lineas SET cantidad_recibida=item.received,
   cantidad_reintegrada=item.restocked,condicion=item.condition WHERE id=item.id;
  IF item.restocked>0 THEN
   SELECT * INTO inventory FROM catalogo.inventarios WHERE tenant_id=tenant AND empresa_id=p_empresa
    AND nodo_id=p_nodo AND producto_id=item.producto_id FOR UPDATE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Inventory not found' USING ERRCODE='P0002'; END IF;
   UPDATE catalogo.inventarios SET existencia=existencia+item.restocked,version=version+1,
    actualizado_por=actor,actualizado_en=transaction_timestamp()
   WHERE tenant_id=tenant AND empresa_id=p_empresa AND nodo_id=p_nodo AND producto_id=item.producto_id;
   INSERT INTO catalogo.movimientos_inventario(tenant_id,empresa_id,nodo_id,producto_id,tipo,cantidad,
    anterior,nuevo,motivo,referencia,actor_id,correlation_id)
   VALUES(tenant,p_empresa,p_nodo,item.producto_id,'RETURN',item.restocked,inventory.existencia,
    inventory.existencia+item.restocked,'RETURN_RECEIVED',p_devolucion::text,actor,correlation);
  END IF;
 END LOOP;
 UPDATE operaciones.devoluciones_pedido SET estado='RECEIVED',nodo_recepcion_id=p_nodo,recibido_por=actor,
  recibido_en=transaction_timestamp(),version=version+1 WHERE id=p_devolucion;
 INSERT INTO operaciones.devolucion_pedido_eventos(tenant_id,empresa_id,devolucion_id,estado,detalle,actor_id,correlation_id)
 VALUES(tenant,p_empresa,p_devolucion,'RECEIVED',btrim(p_detalle),actor,correlation);
 RETURN operaciones.devoluciones_leer(p_empresa,current.pedido_id,p_devolucion);
END $$;
