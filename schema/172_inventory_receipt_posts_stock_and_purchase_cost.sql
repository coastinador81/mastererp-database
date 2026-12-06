-- A matched purchase receipt is the single posting point for inventory and
-- catalog cost. Both effects run in the same transaction as receipt closure.

CREATE OR REPLACE FUNCTION ecommerce.purchase_order_receipt_cost_apply(
 p_company uuid,p_order uuid,p_receipt uuid
) RETURNS integer LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ecommerce,administracion,catalogo,plataforma,auditoria,pg_temp AS $$
DECLARE
 tenant uuid:=plataforma.current_app_tenant_id();
 actor uuid:=plataforma.current_app_user_id();
 correlation uuid;
 order_currency text;
 product_row record;
 line_row record;
 product catalogo.productos%ROWTYPE;
 catalog_currency text;
 new_cost numeric;
 old_cost numeric;
 updated_count integer:=0;
BEGIN
 IF p_company IS NULL OR p_order IS NULL OR p_receipt IS NULL
 OR current_setting('app.current_operation',true) IS DISTINCT FROM 'ecommerce.purchases.orders.cost_review'
 OR ecommerce.purchase_company_access(p_company) IS NOT TRUE THEN
  RAISE EXCEPTION 'Purchase cost update denied' USING ERRCODE='42501';
 END IF;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 SELECT upper(btrim(d.moneda)) INTO order_currency
 FROM administracion.documentos d
 WHERE d.tenant_id=tenant AND d.empresa_id=p_company AND d.id=p_order AND d.clase='orden_compra'
 FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found' USING ERRCODE='P0002'; END IF;

 -- Apply one weighted average unit cost per linked product. This handles
 -- duplicate order lines without applying several sequential costs.
 FOR product_row IN
  SELECT l.producto_id,
         sum(l.cantidad) AS quantity,
         sum(l.cantidad*l.precio_unitario)/NULLIF(sum(l.cantidad),0) AS weighted_unit_cost
  FROM administracion.detalles_documento l
  WHERE l.tenant_id=tenant AND l.empresa_id=p_company AND l.documento_id=p_order
    AND l.producto_id IS NOT NULL
  GROUP BY l.producto_id
  ORDER BY l.producto_id
 LOOP
  IF product_row.quantity<=0 OR product_row.weighted_unit_cost<=0 THEN
   RAISE EXCEPTION 'Purchase line has invalid quantity or cost' USING ERRCODE='23514';
  END IF;
  SELECT * INTO product FROM catalogo.productos
  WHERE tenant_id=tenant AND id=product_row.producto_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Catalog product not found' USING ERRCODE='P0002'; END IF;
  catalog_currency:=upper(btrim(COALESCE(product.atributos->>'pricing_currency','USD')));
  IF catalog_currency NOT IN ('VES','USD','EUR') THEN catalog_currency:='USD'; END IF;
  new_cost:=round(ecommerce.purchase_cost_convert(product_row.weighted_unit_cost,order_currency,catalog_currency),6);
  IF new_cost IS NULL OR new_cost<=0 THEN
   RAISE EXCEPTION 'Unable to convert purchase cost to catalog currency' USING ERRCODE='22023';
  END IF;
  old_cost:=CASE WHEN product.atributos->>'cost_price' ~ '^[0-9]+([.][0-9]+)?$'
                 THEN (product.atributos->>'cost_price')::numeric END;
  UPDATE catalogo.productos
  SET atributos=jsonb_set(COALESCE(atributos,'{}'::jsonb),'{cost_price}',to_jsonb(new_cost),true),
      version=version+1,actualizado_en=transaction_timestamp()
  WHERE tenant_id=tenant AND id=product.id;

  FOR line_row IN
   SELECT l.id,l.posicion,l.precio_unitario
   FROM administracion.detalles_documento l
   WHERE l.tenant_id=tenant AND l.empresa_id=p_company AND l.documento_id=p_order
     AND l.producto_id=product_row.producto_id
   ORDER BY l.posicion,l.id
  LOOP
   INSERT INTO ecommerce.revision_costo_orden_compra(
    tenant_id,empresa_id,documento_id,linea_id,posicion,producto_id,decision,
    moneda_orden,precio_orden,moneda_catalogo,costo_catalogo_antes,costo_catalogo_nuevo,
    producto_version_antes,decidido_por,correlation_id
   ) VALUES (
    tenant,p_company,p_order,line_row.id,line_row.posicion,product.id,'actualizado',
    order_currency,line_row.precio_unitario,catalog_currency,old_cost,new_cost,
    product.version,actor,correlation
   );
   INSERT INTO ecommerce.historial_costo_catalogo(
    tenant_id,empresa_id,producto_id,documento_id,linea_id,moneda_catalogo,
    costo_anterior,costo_nuevo,producto_version_anterior,producto_version_nueva,
    actualizado_por,correlation_id
   ) VALUES (
    tenant,p_company,product.id,p_order,line_row.id,catalog_currency,
    old_cost,new_cost,product.version,product.version+1,actor,correlation
   );
  END LOOP;
  INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
  VALUES(tenant,actor,'2.3.7-purchases','documento',p_order,
   'ecommerce.purchases.orders.cost_receipt_apply',correlation,
   jsonb_build_object('empresa_id',p_company,'recepcion_id',p_receipt,'producto_id',product.id,
    'costo_anterior',old_cost,'costo_nuevo',new_cost,'moneda_catalogo',catalog_currency,
    'cantidad',product_row.quantity,'metodo','promedio_ponderado_orden_compra'));
  updated_count:=updated_count+1;
 END LOOP;
 RETURN updated_count;
END $$;
REVOKE ALL ON FUNCTION ecommerce.purchase_order_receipt_cost_apply(uuid,uuid,uuid) FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION operaciones.recepcion_conteo_cerrar(
 p_empresa uuid,p_orden uuid,p_version bigint,p_resultado text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,administracion,catalogo,ecommerce,plataforma,auditoria,pg_temp AS $$
DECLARE
 tenant uuid:=plataforma.current_app_tenant_id();
 actor uuid:=plataforma.current_app_user_id();
 receipt operaciones.recepciones_orden_compra%ROWTYPE;
 purchase jsonb;
 purchase_version bigint;
 different_lines integer;
 missing_lines integer;
 correlation uuid;
 product_row record;
 inventory_row catalogo.inventarios%ROWTYPE;
 stock_products integer:=0;
 cost_products integer:=0;
BEGIN
 IF p_empresa IS NULL OR p_orden IS NULL OR p_version IS NULL OR p_version<1
 OR p_resultado IS NULL OR p_resultado NOT IN ('completada','incompleta')
 OR current_setting('app.current_operation',true) IS DISTINCT FROM 'operations.inventory.receipts.count.close' THEN
  RAISE EXCEPTION 'Invalid receipt close request' USING ERRCODE='22023';
 END IF;
 PERFORM 1 FROM organizacion.companies WHERE tenant_id=tenant AND id=p_empresa FOR UPDATE;
 SELECT * INTO receipt FROM operaciones.recepciones_orden_compra
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND orden_compra_id=p_orden FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Receipt count not found' USING ERRCODE='P0002'; END IF;
 IF plataforma.has_current_tenant_capability('erp.catalog','catalog.inventory.write',p_empresa,receipt.nodo_id) IS NOT TRUE THEN
  RAISE EXCEPTION 'Inventory write denied' USING ERRCODE='42501';
 END IF;
 IF receipt.estado<>'conteo_registrado' THEN RAISE EXCEPTION 'Receipt count is not ready to close' USING ERRCODE='23514'; END IF;
 IF receipt.version<>p_version THEN RAISE EXCEPTION 'Receipt count version is stale' USING ERRCODE='40001'; END IF;
 SELECT count(*) FILTER (WHERE cantidad_contada IS NULL),
        count(*) FILTER (WHERE cantidad_contada IS NOT NULL AND cantidad_contada<>cantidad_ordenada)
  INTO missing_lines,different_lines
  FROM operaciones.recepcion_orden_compra_lineas
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND recepcion_id=receipt.id;
 IF missing_lines>0 THEN RAISE EXCEPTION 'Receipt count is incomplete' USING ERRCODE='23514'; END IF;
 IF p_resultado='completada' AND different_lines>0 THEN
  RAISE EXCEPTION 'Receipt still has quantity differences' USING ERRCODE='23514';
 END IF;
 IF p_resultado='incompleta' AND different_lines=0 THEN
  RAISE EXCEPTION 'Receipt has no unresolved quantity differences' USING ERRCODE='23514';
 END IF;
 IF p_resultado='completada' THEN
  purchase:=administracion.purchase_read(p_empresa,'orden_compra',p_orden,1,NULL);
  purchase_version:=COALESCE((purchase->>'estado_version')::bigint,0);
  PERFORM set_config('app.current_operation','operations.inventory.receipts.update',true);
  PERFORM administracion.purchase_order_status_change(p_empresa,p_orden,'completada',purchase_version,'inventario');

  -- Cost is updated first from the purchase order's unit prices; Ecommerce's
  -- existing currency conversion and append-only audit tables are reused.
  PERFORM set_config('app.current_operation','ecommerce.purchases.orders.cost_review',true);
  cost_products:=ecommerce.purchase_order_receipt_cost_apply(p_empresa,p_orden,receipt.id);
  PERFORM set_config('app.current_operation','operations.inventory.receipts.count.close',true);

  -- Then post the physically counted quantities to the receipt node. The
  -- enclosing transaction and receipt state/version guard prevent duplicates.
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
   UPDATE catalogo.inventarios
   SET existencia=existencia+product_row.quantity,version=version+1,
       actualizado_por=actor,actualizado_en=transaction_timestamp()
   WHERE tenant_id=tenant AND empresa_id=p_empresa AND nodo_id=receipt.nodo_id
     AND producto_id=product_row.producto_id;
   INSERT INTO catalogo.movimientos_inventario(
    tenant_id,empresa_id,nodo_id,producto_id,tipo,cantidad,anterior,nuevo,motivo,referencia,actor_id,correlation_id
   ) VALUES (
    tenant,p_empresa,receipt.nodo_id,product_row.producto_id,'ADJUST',product_row.quantity,
    inventory_row.existencia,inventory_row.existencia+product_row.quantity,'PURCHASE_RECEIPT',
    'purchase:'||p_orden::text||':receipt:'||receipt.id::text,actor,
    NULLIF(current_setting('app.correlation_id',true),'')::uuid
   );
   stock_products:=stock_products+1;
  END LOOP;
  PERFORM set_config('app.current_operation','operations.inventory.receipts.count.close',true);
 END IF;
 UPDATE operaciones.recepciones_orden_compra
  SET estado=p_resultado,version=version+1,actualizado_por=actor,actualizado_en=transaction_timestamp()
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=receipt.id;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.1.1-inventory','orden_compra_recepcion',receipt.id,
  'operations.inventory.receipts.count.close',correlation,
  jsonb_build_object('empresa_id',p_empresa,'orden_compra_id',p_orden,'nodo_id',receipt.nodo_id,
   'resultado',p_resultado,'lineas_con_diferencia',different_lines,'version',receipt.version+1,
   'productos_costo_actualizados',cost_products,'productos_stock_actualizados',stock_products));
 RETURN operaciones.recepcion_conteo_serializar(p_empresa,p_orden)||
  jsonb_build_object('cost_products_updated',cost_products,'stock_products_updated',stock_products);
END $$;
REVOKE ALL ON FUNCTION operaciones.recepcion_conteo_cerrar(uuid,uuid,bigint,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.recepcion_conteo_cerrar(uuid,uuid,bigint,text) TO mastererp_app;
