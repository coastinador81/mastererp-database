-- Inventory consumes the supplier invoice already registered from Finance.
-- The invoice is only exposed after blind counting has been submitted.
CREATE OR REPLACE FUNCTION operaciones.recepcion_conteo_serializar(p_empresa uuid,p_orden uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,operaciones,catalogo,administracion,plataforma,pg_temp AS $$
DECLARE result jsonb;
BEGIN
 SELECT jsonb_build_object(
  'id',r.id,'company_id',r.empresa_id,'node_id',r.nodo_id,'purchase_order_id',r.orden_compra_id,
  'invoice_number',r.numero_factura,'status',r.estado,'version',r.version,
  'comparison_status',CASE WHEN r.estado='conteo_abierto' THEN NULL
    WHEN EXISTS(SELECT 1 FROM operaciones.recepcion_orden_compra_lineas x
      WHERE x.tenant_id=r.tenant_id AND x.empresa_id=r.empresa_id AND x.recepcion_id=r.id
        AND x.cantidad_contada IS DISTINCT FROM x.cantidad_ordenada) THEN 'diferencias'
    ELSE 'coincide' END,
  'matching_lines',(SELECT count(*) FROM operaciones.recepcion_orden_compra_lineas x
    WHERE x.tenant_id=r.tenant_id AND x.empresa_id=r.empresa_id AND x.recepcion_id=r.id
      AND x.cantidad_contada=x.cantidad_ordenada),
  'different_lines',(SELECT count(*) FROM operaciones.recepcion_orden_compra_lineas x
    WHERE x.tenant_id=r.tenant_id AND x.empresa_id=r.empresa_id AND x.recepcion_id=r.id
      AND x.cantidad_contada IS NOT NULL AND x.cantidad_contada<>x.cantidad_ordenada),
  'created_at',r.creado_en,'updated_at',r.actualizado_en,
  'lines',(SELECT COALESCE(jsonb_agg(
    jsonb_build_object('line_id',l.orden_linea_id,'product_id',l.producto_id,'sku',l.sku,
      'description',l.descripcion,'counted_quantity',l.cantidad_contada) ||
    CASE WHEN r.estado<>'conteo_abierto' AND l.cantidad_contada IS NOT NULL THEN
      jsonb_build_object('ordered_quantity',l.cantidad_ordenada,
        'difference',l.cantidad_contada-l.cantidad_ordenada,'matches',l.cantidad_contada=l.cantidad_ordenada)
      ELSE '{}'::jsonb END
    ORDER BY l.posicion,l.orden_linea_id),'[]'::jsonb)
   FROM operaciones.recepcion_orden_compra_lineas l
   WHERE (l.tenant_id,l.empresa_id,l.recepcion_id)=(r.tenant_id,r.empresa_id,r.id)),
  'supplier_invoice',CASE WHEN r.estado='conteo_abierto' THEN NULL ELSE (
    SELECT jsonb_build_object('id',d.id,'number',d.numero,'date',d.fecha,'supplier_id',d.tercero_id,
      'currency',d.moneda,'total',d.total,
      'lines',(SELECT COALESCE(jsonb_agg(jsonb_build_object('product_id',dl.producto_id,
        'description',dl.descripcion,'quantity',dl.cantidad) ORDER BY dl.posicion),'[]'::jsonb)
        FROM administracion.detalles_documento dl
        WHERE dl.tenant_id=d.tenant_id AND dl.empresa_id=d.empresa_id AND dl.documento_id=d.id))
    FROM administracion.documentos d
    WHERE d.tenant_id=r.tenant_id AND d.empresa_id=r.empresa_id AND d.documento_origen_id=r.orden_compra_id
      AND d.clase='factura_proveedor'
    ORDER BY d.creado_en DESC,d.id LIMIT 1) END
 ) INTO result
 FROM operaciones.recepciones_orden_compra r
 WHERE r.tenant_id=plataforma.current_app_tenant_id() AND r.empresa_id=p_empresa AND r.orden_compra_id=p_orden;
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION operaciones.recepcion_conteo_serializar(uuid,uuid) FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION operaciones.recepcion_conteo_cerrar(
 p_empresa uuid,p_orden uuid,p_version bigint,p_resultado text,p_factura_validada boolean DEFAULT false
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,administracion,catalogo,ecommerce,plataforma,auditoria,pg_temp AS $$
DECLARE
 tenant uuid:=plataforma.current_app_tenant_id(); actor uuid:=plataforma.current_app_user_id();
 receipt operaciones.recepciones_orden_compra%ROWTYPE; purchase jsonb; purchase_version bigint;
 different_lines integer; missing_lines integer; correlation uuid; product_row record;
 inventory_row catalogo.inventarios%ROWTYPE; stock_products integer:=0; cost_products integer:=0;
 invoice administracion.documentos%ROWTYPE; invoice_line_count integer; order_line_count integer;
 order_supplier uuid; order_currency text;
BEGIN
 IF p_empresa IS NULL OR p_orden IS NULL OR p_version IS NULL OR p_version<1
 OR p_resultado IS NULL OR p_resultado NOT IN ('completada','incompleta')
 OR current_setting('app.current_operation',true) IS DISTINCT FROM 'operations.inventory.receipts.count.close' THEN
  RAISE EXCEPTION 'Invalid receipt close request' USING ERRCODE='22023'; END IF;
 PERFORM 1 FROM organizacion.companies WHERE tenant_id=tenant AND id=p_empresa FOR UPDATE;
 SELECT * INTO receipt FROM operaciones.recepciones_orden_compra
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND orden_compra_id=p_orden FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Receipt count not found' USING ERRCODE='P0002'; END IF;
 IF plataforma.has_current_tenant_capability('erp.catalog','catalog.inventory.write',p_empresa,receipt.nodo_id) IS NOT TRUE THEN
  RAISE EXCEPTION 'Inventory write denied' USING ERRCODE='42501'; END IF;
 IF receipt.estado<>'conteo_registrado' THEN RAISE EXCEPTION 'Receipt count is not ready to close' USING ERRCODE='23514'; END IF;
 IF receipt.version<>p_version THEN RAISE EXCEPTION 'Receipt count version is stale' USING ERRCODE='40001'; END IF;
 SELECT count(*) FILTER (WHERE cantidad_contada IS NULL),
        count(*) FILTER (WHERE cantidad_contada IS NOT NULL AND cantidad_contada<>cantidad_ordenada)
  INTO missing_lines,different_lines FROM operaciones.recepcion_orden_compra_lineas
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND recepcion_id=receipt.id;
 IF missing_lines>0 THEN RAISE EXCEPTION 'Receipt count is incomplete' USING ERRCODE='23514'; END IF;
 IF p_resultado='completada' AND different_lines>0 THEN RAISE EXCEPTION 'Receipt still has quantity differences' USING ERRCODE='23514'; END IF;
 IF p_resultado='incompleta' AND different_lines=0 THEN RAISE EXCEPTION 'Receipt has no unresolved quantity differences' USING ERRCODE='23514'; END IF;
 IF p_resultado='completada' THEN
  IF p_factura_validada IS NOT TRUE THEN RAISE EXCEPTION 'Supplier invoice validation is required' USING ERRCODE='23514'; END IF;
  SELECT * INTO invoice FROM administracion.documentos d
   WHERE d.tenant_id=tenant AND d.empresa_id=p_empresa AND d.documento_origen_id=p_orden
     AND d.clase='factura_proveedor' ORDER BY d.creado_en DESC,d.id LIMIT 1 FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Registered supplier invoice not found for purchase order' USING ERRCODE='P0002'; END IF;
  SELECT tercero_id,moneda INTO order_supplier,order_currency FROM administracion.documentos
   WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_orden AND clase='orden_compra';
  IF invoice.numero IS DISTINCT FROM receipt.numero_factura OR invoice.tercero_id IS DISTINCT FROM order_supplier
    OR invoice.moneda IS DISTINCT FROM order_currency THEN
   RAISE EXCEPTION 'Registered supplier invoice number, supplier or currency does not match receipt' USING ERRCODE='23514'; END IF;
  SELECT count(*) INTO invoice_line_count FROM administracion.detalles_documento
   WHERE tenant_id=tenant AND empresa_id=p_empresa AND documento_id=invoice.id;
  SELECT count(*) INTO order_line_count FROM operaciones.recepcion_orden_compra_lineas
   WHERE tenant_id=tenant AND empresa_id=p_empresa AND recepcion_id=receipt.id;
  IF invoice_line_count=0 OR invoice_line_count<>order_line_count THEN
   RAISE EXCEPTION 'Registered supplier invoice lines do not match purchase order lines' USING ERRCODE='23514'; END IF;
  purchase:=administracion.purchase_read(p_empresa,'orden_compra',p_orden,1,NULL);
  purchase_version:=COALESCE((purchase->>'estado_version')::bigint,0);
  PERFORM set_config('app.current_operation','operations.inventory.receipts.update',true);
  PERFORM administracion.purchase_order_status_change(p_empresa,p_orden,'completada',purchase_version,'inventario');
  PERFORM set_config('app.current_operation','ecommerce.purchases.orders.cost_review',true);
  cost_products:=ecommerce.purchase_order_receipt_cost_apply(p_empresa,p_orden,receipt.id);
  PERFORM set_config('app.current_operation','operations.inventory.receipts.count.close',true);
  FOR product_row IN
   SELECT producto_id,sum(cantidad_contada) AS quantity FROM operaciones.recepcion_orden_compra_lineas
   WHERE tenant_id=tenant AND empresa_id=p_empresa AND recepcion_id=receipt.id GROUP BY producto_id ORDER BY producto_id
  LOOP
   INSERT INTO catalogo.inventarios(tenant_id,empresa_id,nodo_id,producto_id,existencia,reservado,actualizado_por)
   VALUES(tenant,p_empresa,receipt.nodo_id,product_row.producto_id,0,0,actor)
   ON CONFLICT(tenant_id,empresa_id,nodo_id,producto_id) DO NOTHING;
   SELECT * INTO inventory_row FROM catalogo.inventarios WHERE tenant_id=tenant AND empresa_id=p_empresa
    AND nodo_id=receipt.nodo_id AND producto_id=product_row.producto_id FOR UPDATE;
   UPDATE catalogo.inventarios SET existencia=existencia+product_row.quantity,version=version+1,
    actualizado_por=actor,actualizado_en=transaction_timestamp()
    WHERE tenant_id=tenant AND empresa_id=p_empresa AND nodo_id=receipt.nodo_id AND producto_id=product_row.producto_id;
   INSERT INTO catalogo.movimientos_inventario(tenant_id,empresa_id,nodo_id,producto_id,tipo,cantidad,anterior,nuevo,motivo,referencia,actor_id,correlation_id)
   VALUES(tenant,p_empresa,receipt.nodo_id,product_row.producto_id,'ADJUST',product_row.quantity,
    inventory_row.existencia,inventory_row.existencia+product_row.quantity,'PURCHASE_RECEIPT',
    'purchase:'||p_orden::text||':receipt:'||receipt.id::text,actor,NULLIF(current_setting('app.correlation_id',true),'')::uuid);
   stock_products:=stock_products+1;
  END LOOP;
  PERFORM set_config('app.current_operation','operations.inventory.receipts.count.close',true);
 END IF;
 UPDATE operaciones.recepciones_orden_compra SET estado=p_resultado,version=version+1,actualizado_por=actor,actualizado_en=transaction_timestamp()
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=receipt.id;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.1.1-inventory','orden_compra_recepcion',receipt.id,'operations.inventory.receipts.count.close',correlation,
  jsonb_build_object('empresa_id',p_empresa,'orden_compra_id',p_orden,'nodo_id',receipt.nodo_id,'resultado',p_resultado,
   'lineas_con_diferencia',different_lines,'version',receipt.version+1,'productos_costo_actualizados',cost_products,'productos_stock_actualizados',stock_products));
 RETURN operaciones.recepcion_conteo_serializar(p_empresa,p_orden)||jsonb_build_object('cost_products_updated',cost_products,'stock_products_updated',stock_products);
END $$;
REVOKE ALL ON FUNCTION operaciones.recepcion_conteo_cerrar(uuid,uuid,bigint,text) FROM PUBLIC,mastererp_app;
REVOKE ALL ON FUNCTION operaciones.recepcion_conteo_cerrar(uuid,uuid,bigint,text,boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.recepcion_conteo_cerrar(uuid,uuid,bigint,text,boolean) TO mastererp_app;

-- Preserve the prior callable signature without leaving a way to bypass invoice validation.
CREATE OR REPLACE FUNCTION operaciones.recepcion_conteo_cerrar(
 p_empresa uuid,p_orden uuid,p_version bigint,p_resultado text
) RETURNS jsonb LANGUAGE sql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,pg_temp AS $$
 SELECT operaciones.recepcion_conteo_cerrar(p_empresa,p_orden,p_version,p_resultado,false)
$$;
REVOKE ALL ON FUNCTION operaciones.recepcion_conteo_cerrar(uuid,uuid,bigint,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.recepcion_conteo_cerrar(uuid,uuid,bigint,text) TO mastererp_app;
