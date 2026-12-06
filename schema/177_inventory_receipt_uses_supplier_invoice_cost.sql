-- Update catalog cost from the supplier invoice validated during receipt,
-- mapping invoice prices to catalog products by the purchase order line position.
CREATE OR REPLACE FUNCTION ecommerce.purchase_order_receipt_cost_apply(
 p_company uuid,p_order uuid,p_receipt uuid
) RETURNS integer LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ecommerce,administracion,catalogo,plataforma,auditoria,pg_temp AS $$
DECLARE
 tenant uuid:=plataforma.current_app_tenant_id();
 actor uuid:=plataforma.current_app_user_id();
 correlation uuid;
 invoice administracion.documentos%ROWTYPE;
 invoice_currency text;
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
 SELECT * INTO invoice FROM administracion.documentos d
 WHERE d.tenant_id=tenant AND d.empresa_id=p_company
   AND d.documento_origen_id=p_order AND d.clase='factura_proveedor'
 ORDER BY d.creado_en DESC,d.id LIMIT 1 FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Registered supplier invoice not found for purchase order' USING ERRCODE='P0002'; END IF;
 SELECT upper(btrim(d.moneda)) INTO order_currency FROM administracion.documentos d
 WHERE d.tenant_id=tenant AND d.empresa_id=p_company AND d.id=p_order AND d.clase='orden_compra'
 FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found' USING ERRCODE='P0002'; END IF;
 invoice_currency:=upper(btrim(invoice.moneda));
 IF invoice.tercero_id IS DISTINCT FROM (SELECT tercero_id FROM administracion.documentos
      WHERE tenant_id=tenant AND empresa_id=p_company AND id=p_order)
 OR invoice_currency IS DISTINCT FROM order_currency THEN
  RAISE EXCEPTION 'Registered supplier invoice supplier or currency does not match purchase order' USING ERRCODE='23514';
 END IF;

 -- Position links each reviewed invoice line to its purchase line. Quantities
 -- must agree so a shifted or incomplete invoice cannot price the wrong product.
 IF EXISTS (
  SELECT 1 FROM administracion.detalles_documento ol
  FULL JOIN administracion.detalles_documento il
   ON il.tenant_id=ol.tenant_id AND il.empresa_id=ol.empresa_id
   AND il.documento_id=invoice.id AND il.posicion=ol.posicion
  WHERE ol.tenant_id=tenant AND ol.empresa_id=p_company AND ol.documento_id=p_order
    AND (il.id IS NULL OR il.cantidad IS DISTINCT FROM ol.cantidad
      OR il.precio_unitario<=0)
 ) OR EXISTS (
  SELECT 1 FROM administracion.detalles_documento il
  WHERE il.tenant_id=tenant AND il.empresa_id=p_company AND il.documento_id=invoice.id
    AND NOT EXISTS (SELECT 1 FROM administracion.detalles_documento ol
      WHERE ol.tenant_id=tenant AND ol.empresa_id=p_company AND ol.documento_id=p_order
        AND ol.posicion=il.posicion)
 ) THEN
  RAISE EXCEPTION 'Supplier invoice lines or quantities do not match purchase order' USING ERRCODE='23514';
 END IF;

 FOR product_row IN
  SELECT ol.producto_id, sum(il.cantidad) AS quantity,
         sum(il.cantidad*il.precio_unitario)/NULLIF(sum(il.cantidad),0) AS weighted_invoice_cost
  FROM administracion.detalles_documento ol
  JOIN administracion.detalles_documento il
    ON il.tenant_id=ol.tenant_id AND il.empresa_id=ol.empresa_id
   AND il.documento_id=invoice.id AND il.posicion=ol.posicion
  WHERE ol.tenant_id=tenant AND ol.empresa_id=p_company AND ol.documento_id=p_order
    AND ol.producto_id IS NOT NULL
  GROUP BY ol.producto_id ORDER BY ol.producto_id
 LOOP
  IF product_row.quantity<=0 OR product_row.weighted_invoice_cost<=0 THEN
   RAISE EXCEPTION 'Supplier invoice line has invalid quantity or cost' USING ERRCODE='23514';
  END IF;
  SELECT * INTO product FROM catalogo.productos
  WHERE tenant_id=tenant AND id=product_row.producto_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Catalog product not found' USING ERRCODE='P0002'; END IF;
  catalog_currency:=upper(btrim(COALESCE(product.atributos->>'pricing_currency','USD')));
  IF catalog_currency NOT IN ('VES','USD','EUR') THEN catalog_currency:='USD'; END IF;
  new_cost:=round(ecommerce.purchase_cost_convert(product_row.weighted_invoice_cost,invoice_currency,catalog_currency),6);
  IF new_cost IS NULL OR new_cost<=0 THEN
   RAISE EXCEPTION 'Unable to convert supplier invoice cost to catalog currency' USING ERRCODE='22023';
  END IF;
  old_cost:=CASE WHEN product.atributos->>'cost_price' ~ '^[0-9]+([.][0-9]+)?$'
                 THEN (product.atributos->>'cost_price')::numeric END;
  UPDATE catalogo.productos
  SET atributos=jsonb_set(COALESCE(atributos,'{}'::jsonb),'{cost_price}',to_jsonb(new_cost),true),
      version=version+1,actualizado_en=transaction_timestamp()
  WHERE tenant_id=tenant AND id=product.id;

  FOR line_row IN
   SELECT ol.id,ol.posicion,il.precio_unitario
   FROM administracion.detalles_documento ol
   JOIN administracion.detalles_documento il
     ON il.tenant_id=ol.tenant_id AND il.empresa_id=ol.empresa_id
    AND il.documento_id=invoice.id AND il.posicion=ol.posicion
   WHERE ol.tenant_id=tenant AND ol.empresa_id=p_company AND ol.documento_id=p_order
     AND ol.producto_id=product_row.producto_id
   ORDER BY ol.posicion,ol.id
  LOOP
   INSERT INTO ecommerce.revision_costo_orden_compra(
    tenant_id,empresa_id,documento_id,linea_id,posicion,producto_id,decision,
    moneda_orden,precio_orden,moneda_catalogo,costo_catalogo_antes,costo_catalogo_nuevo,
    producto_version_antes,decidido_por,correlation_id
   ) VALUES (
    tenant,p_company,p_order,line_row.id,line_row.posicion,product.id,'actualizado',
    invoice_currency,line_row.precio_unitario,catalog_currency,old_cost,new_cost,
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
   jsonb_build_object('empresa_id',p_company,'recepcion_id',p_receipt,'factura_id',invoice.id,
    'producto_id',product.id,'costo_anterior',old_cost,'costo_nuevo',new_cost,
    'moneda_factura',invoice_currency,'moneda_catalogo',catalog_currency,
    'cantidad',product_row.quantity,'metodo','promedio_ponderado_factura_proveedor'));
  updated_count:=updated_count+1;
 END LOOP;
 RETURN updated_count;
END $$;
REVOKE ALL ON FUNCTION ecommerce.purchase_order_receipt_cost_apply(uuid,uuid,uuid) FROM PUBLIC,mastererp_app;
