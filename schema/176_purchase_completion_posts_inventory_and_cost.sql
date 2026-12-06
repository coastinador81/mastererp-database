-- Keep the purchase-completion side effects in one idempotent database function.
-- Inventory closes a validated count; Finance may confirm the completed order later.
CREATE OR REPLACE FUNCTION operaciones.recepcion_conteo_publicar(
 p_empresa uuid,p_orden uuid,p_recepcion uuid,p_origen text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,administracion,catalogo,ecommerce,plataforma,auditoria,pg_temp AS $$
DECLARE
 tenant uuid:=plataforma.current_app_tenant_id(); actor uuid:=plataforma.current_app_user_id();
 expected_operation text; receipt operaciones.recepciones_orden_compra%ROWTYPE;
 missing_lines integer; different_lines integer; expected_products integer; existing_products integer;
 product_row record; inventory_row catalogo.inventarios%ROWTYPE; cost_products integer:=0; stock_products integer:=0;
 reference_key text; caller_operation text; correlation uuid;
BEGIN
 caller_operation:=current_setting('app.current_operation',true);
 expected_operation:=CASE p_origen
  WHEN 'inventario' THEN 'operations.inventory.receipts.count.close'
  WHEN 'finanzas' THEN 'administracion.documento.orden_compra.estado'
  ELSE NULL END;
 IF expected_operation IS NULL OR caller_operation IS DISTINCT FROM expected_operation
 OR p_empresa IS NULL OR p_orden IS NULL OR p_recepcion IS NULL THEN
  RAISE EXCEPTION 'Invalid purchase completion posting request' USING ERRCODE='22023';
 END IF;
 PERFORM 1 FROM organizacion.companies WHERE tenant_id=tenant AND id=p_empresa FOR UPDATE;
 SELECT * INTO receipt FROM operaciones.recepciones_orden_compra
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND orden_compra_id=p_orden AND id=p_recepcion FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Inventory receipt not found' USING ERRCODE='P0002'; END IF;
 IF plataforma.has_current_tenant_capability('erp.catalog','catalog.inventory.write',p_empresa,receipt.nodo_id) IS NOT TRUE THEN
  RAISE EXCEPTION 'Inventory write denied' USING ERRCODE='42501';
 END IF;
 IF (p_origen='inventario' AND receipt.estado<>'conteo_registrado')
 OR (p_origen='finanzas' AND receipt.estado<>'completada') THEN
  RAISE EXCEPTION 'Validated inventory receipt is required to complete the purchase' USING ERRCODE='23514';
 END IF;
 SELECT count(*) FILTER (WHERE cantidad_contada IS NULL),
        count(*) FILTER (WHERE cantidad_contada IS NOT NULL AND cantidad_contada<>cantidad_ordenada),
        count(DISTINCT producto_id)
  INTO missing_lines,different_lines,expected_products
  FROM operaciones.recepcion_orden_compra_lineas
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND recepcion_id=receipt.id;
 IF expected_products=0 OR missing_lines>0 OR different_lines>0 THEN
  RAISE EXCEPTION 'Matching inventory count is required to complete the purchase' USING ERRCODE='23514';
 END IF;

 -- A prior successful posting is atomic with receipt closure. Its movement reference
 -- is the idempotency marker when Finance confirms the completed order later.
 reference_key:='purchase:'||p_orden::text||':receipt:'||receipt.id::text;
 SELECT count(DISTINCT producto_id) INTO existing_products FROM catalogo.movimientos_inventario
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND nodo_id=receipt.nodo_id
   AND motivo='PURCHASE_RECEIPT' AND referencia=reference_key;
 IF existing_products=expected_products THEN
  RETURN jsonb_build_object('cost_products_updated',0,'stock_products_updated',0,'already_posted',true);
 ELSIF existing_products<>0 THEN
  RAISE EXCEPTION 'Purchase receipt posting is incomplete' USING ERRCODE='23514';
 END IF;

 PERFORM set_config('app.current_operation','ecommerce.purchases.orders.cost_review',true);
 cost_products:=ecommerce.purchase_order_receipt_cost_apply(p_empresa,p_orden,receipt.id);
 PERFORM set_config('app.current_operation',caller_operation,true);
 FOR product_row IN
  SELECT producto_id,sum(cantidad_contada) AS quantity
   FROM operaciones.recepcion_orden_compra_lineas
   WHERE tenant_id=tenant AND empresa_id=p_empresa AND recepcion_id=receipt.id
   GROUP BY producto_id ORDER BY producto_id
 LOOP
  INSERT INTO catalogo.inventarios(tenant_id,empresa_id,nodo_id,producto_id,existencia,reservado,actualizado_por)
   VALUES(tenant,p_empresa,receipt.nodo_id,product_row.producto_id,0,0,actor)
   ON CONFLICT(tenant_id,empresa_id,nodo_id,producto_id) DO NOTHING;
  SELECT * INTO inventory_row FROM catalogo.inventarios
   WHERE tenant_id=tenant AND empresa_id=p_empresa AND nodo_id=receipt.nodo_id
    AND producto_id=product_row.producto_id FOR UPDATE;
  UPDATE catalogo.inventarios SET existencia=existencia+product_row.quantity,version=version+1,
   actualizado_por=actor,actualizado_en=transaction_timestamp()
   WHERE tenant_id=tenant AND empresa_id=p_empresa AND nodo_id=receipt.nodo_id
    AND producto_id=product_row.producto_id;
  INSERT INTO catalogo.movimientos_inventario(
   tenant_id,empresa_id,nodo_id,producto_id,tipo,cantidad,anterior,nuevo,motivo,referencia,actor_id,correlation_id
  ) VALUES(
   tenant,p_empresa,receipt.nodo_id,product_row.producto_id,'ADJUST',product_row.quantity,
   inventory_row.existencia,inventory_row.existencia+product_row.quantity,'PURCHASE_RECEIPT',reference_key,
   actor,NULLIF(current_setting('app.correlation_id',true),'')::uuid
  );
  stock_products:=stock_products+1;
 END LOOP;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.1.1-inventory','orden_compra_recepcion',receipt.id,
  'operations.inventory.receipts.stock_cost_post',correlation,
  jsonb_build_object('empresa_id',p_empresa,'orden_compra_id',p_orden,'nodo_id',receipt.nodo_id,
   'productos_costo_actualizados',cost_products,'productos_stock_actualizados',stock_products,'origen',p_origen));
 RETURN jsonb_build_object('cost_products_updated',cost_products,'stock_products_updated',stock_products,'already_posted',false);
END $$;
REVOKE ALL ON FUNCTION operaciones.recepcion_conteo_publicar(uuid,uuid,uuid,text) FROM PUBLIC,mastererp_app;

-- The validated Inventory close and Finance completion both use the same poster.
CREATE OR REPLACE FUNCTION operaciones.recepcion_conteo_cerrar(
 p_empresa uuid,p_orden uuid,p_version bigint,p_resultado text,p_factura_validada boolean DEFAULT false
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,administracion,catalogo,ecommerce,plataforma,auditoria,pg_temp AS $$
DECLARE
 tenant uuid:=plataforma.current_app_tenant_id(); actor uuid:=plataforma.current_app_user_id();
 receipt operaciones.recepciones_orden_compra%ROWTYPE; purchase jsonb; purchase_version bigint;
 different_lines integer; missing_lines integer; correlation uuid; posting jsonb;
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
  PERFORM set_config('app.current_operation','operations.inventory.receipts.count.close',true);
  posting:=operaciones.recepcion_conteo_publicar(p_empresa,p_orden,receipt.id,'inventario');
 END IF;
 UPDATE operaciones.recepciones_orden_compra SET estado=p_resultado,version=version+1,
  actualizado_por=actor,actualizado_en=transaction_timestamp()
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=receipt.id;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.1.1-inventory','orden_compra_recepcion',receipt.id,
  'operations.inventory.receipts.count.close',correlation,
  jsonb_build_object('empresa_id',p_empresa,'orden_compra_id',p_orden,'nodo_id',receipt.nodo_id,
   'resultado',p_resultado,'lineas_con_diferencia',different_lines,'version',receipt.version+1,
   'productos_costo_actualizados',COALESCE((posting->>'cost_products_updated')::integer,0),
   'productos_stock_actualizados',COALESCE((posting->>'stock_products_updated')::integer,0)));
 RETURN operaciones.recepcion_conteo_serializar(p_empresa,p_orden)||
  jsonb_build_object('cost_products_updated',COALESCE((posting->>'cost_products_updated')::integer,0),
   'stock_products_updated',COALESCE((posting->>'stock_products_updated')::integer,0));
END $$;
REVOKE ALL ON FUNCTION operaciones.recepcion_conteo_cerrar(uuid,uuid,bigint,text,boolean) FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION operaciones.recepcion_conteo_cerrar(uuid,uuid,bigint,text,boolean) TO mastererp_app;

CREATE OR REPLACE FUNCTION operaciones.recepcion_conteo_cerrar(
 p_empresa uuid,p_orden uuid,p_version bigint,p_resultado text
) RETURNS jsonb LANGUAGE sql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,pg_temp AS $$
 SELECT operaciones.recepcion_conteo_cerrar(p_empresa,p_orden,p_version,p_resultado,false)
$$;
REVOKE ALL ON FUNCTION operaciones.recepcion_conteo_cerrar(uuid,uuid,bigint,text) FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION operaciones.recepcion_conteo_cerrar(uuid,uuid,bigint,text) TO mastererp_app;

-- Completing from Finance is allowed only after Inventory has validated the count.
-- Posting is then ensured through the same idempotent function used by Inventory.
CREATE OR REPLACE FUNCTION administracion.purchase_order_status_set(p_company uuid,p_id uuid,p_estado text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,plataforma,organizacion,auditoria,pg_temp AS $$
DECLARE
 actor uuid:=plataforma.current_app_user_id(); tenant uuid:=plataforma.current_app_tenant_id();
 operation constant text:='administracion.documento.orden_compra.estado';
 target administracion.documentos%ROWTYPE; manual_row administracion.estados_orden_compra%ROWTYPE;
 receipt operaciones.recepciones_orden_compra%ROWTYPE; previous text; correlation uuid; posting jsonb;
BEGIN
 IF p_id IS NULL OR p_estado IS NULL
 OR p_estado NOT IN ('borrador','enviada','recibida','aprobada','transito','recepcion','completada') THEN
  RAISE EXCEPTION 'Invalid purchase input' USING ERRCODE='22023'; END IF;
 IF p_company IS NULL OR plataforma.has_current_tenant_capability('erp.finance','administration.purchases.read',p_company) IS NOT TRUE
 OR plataforma.has_current_tenant_capability('erp.finance','administration.purchases.write',p_company) IS NOT TRUE THEN
  RAISE EXCEPTION 'Purchase access denied' USING ERRCODE='42501'; END IF;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 IF correlation IS NULL OR current_setting('app.current_operation',true) IS DISTINCT FROM operation THEN
  RAISE EXCEPTION 'Purchase operation context denied' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM organizacion.companies WHERE tenant_id=tenant AND id=p_company FOR UPDATE;
 SELECT * INTO target FROM administracion.documentos
  WHERE tenant_id=tenant AND empresa_id=p_company AND id=p_id AND clase='orden_compra'
   AND origen_sistema='mastererp.purchase-draft.v1';
 IF NOT FOUND THEN RAISE EXCEPTION 'Purchase not found' USING ERRCODE='P0002'; END IF;
 IF plataforma.has_current_tenant_capability('erp.finance','administration.purchases.write',p_company,target.sucursal_id) IS NOT TRUE THEN
  RAISE EXCEPTION 'Purchase node access denied' USING ERRCODE='42501'; END IF;
 SELECT * INTO manual_row FROM administracion.estados_orden_compra
  WHERE tenant_id=tenant AND empresa_id=p_company AND documento_id=p_id FOR UPDATE;
 previous:=COALESCE(manual_row.estado,administracion.purchase_read(p_company,'orden_compra',p_id)->>'estado');
 IF p_estado='completada' THEN
  SELECT * INTO receipt FROM operaciones.recepciones_orden_compra
   WHERE tenant_id=tenant AND empresa_id=p_company AND orden_compra_id=p_id FOR UPDATE;
  IF NOT FOUND OR receipt.estado<>'completada' THEN
   RAISE EXCEPTION 'Inventory must complete and validate the receipt before Finance completes the purchase' USING ERRCODE='23514';
  END IF;
  posting:=operaciones.recepcion_conteo_publicar(p_company,p_id,receipt.id,'finanzas');
 END IF;
 IF previous IS DISTINCT FROM p_estado OR manual_row.id IS NULL THEN
  IF manual_row.id IS NULL THEN
   INSERT INTO administracion.estados_orden_compra(tenant_id,empresa_id,sucursal_id,documento_id,estado,actualizado_por,actualizado_en)
    VALUES(tenant,p_company,target.sucursal_id,p_id,p_estado,actor,transaction_timestamp());
  ELSE
   UPDATE administracion.estados_orden_compra SET estado=p_estado,actualizado_por=actor,
    actualizado_en=transaction_timestamp(),version=version+1 WHERE id=manual_row.id;
  END IF;
  INSERT INTO administracion.historial_estados_orden_compra(tenant_id,empresa_id,sucursal_id,documento_id,estado_anterior,estado_nuevo)
   VALUES(tenant,p_company,target.sucursal_id,p_id,previous,p_estado);
  INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
   VALUES(tenant,actor,'2.2.1-administration','documento',p_id,operation,correlation,
    jsonb_build_object('empresa_id',p_company,'resultado','succeeded','estado_anterior',previous,
     'estado_nuevo',p_estado,'productos_costo_actualizados',COALESCE((posting->>'cost_products_updated')::integer,0),
     'productos_stock_actualizados',COALESCE((posting->>'stock_products_updated')::integer,0),
     'posting_ya_aplicado',COALESCE((posting->>'already_posted')::boolean,false)));
 END IF;
 RETURN administracion.purchase_read(p_company,'orden_compra',p_id);
END $$;
REVOKE ALL ON FUNCTION administracion.purchase_order_status_set(uuid,uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.purchase_order_status_set(uuid,uuid,text) TO mastererp_app;
