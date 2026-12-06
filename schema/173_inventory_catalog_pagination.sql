-- Return every catalog product to Inventory in stable, tenant-scoped pages.
CREATE OR REPLACE FUNCTION catalogo.inventario_pagina(
 p_empresa uuid,p_nodo uuid,p_limit integer,p_offset integer
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,catalogo,plataforma,operaciones,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();items jsonb;total bigint;
BEGIN
 IF p_empresa IS NULL OR p_nodo IS NULL OR p_limit NOT BETWEEN 1 AND 200 OR p_offset<0 THEN
  RAISE EXCEPTION 'Invalid pagination' USING ERRCODE='22023';
 END IF;
 IF plataforma.has_current_tenant_capability('erp.catalog','catalog.inventory.read',p_empresa,p_nodo) IS NOT TRUE THEN
  RAISE EXCEPTION 'Inventory access denied' USING ERRCODE='42501';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM operaciones.nodos n
  WHERE n.tenant_id=tenant AND n.empresa_id=p_empresa AND n.id=p_nodo) THEN
  RAISE EXCEPTION 'Node not found' USING ERRCODE='P0002';
 END IF;
 SELECT count(*) INTO total FROM catalogo.productos p WHERE p.tenant_id=tenant;
 SELECT COALESCE(jsonb_agg(item ORDER BY nombre,id),'[]') INTO items FROM(
  SELECT p.nombre,p.id,jsonb_build_object(
   'company_id',p_empresa,'node_id',p_nodo,'product_id',p.id,'product_code',p.codigo,
   'product_name',p.nombre,'category_ref',p.categoria_ref,
   'category_name',COALESCE(c.nombre,p.categoria_ref),
   'preferred_supplier_id',supplier.tercero_id,'preferred_supplier_name',supplier.nombre,
   'preferred_supplier_code',supplier.codigo,
   'stock',COALESCE(i.existencia,0),'reserved',COALESCE(i.reservado,0),
   'available',COALESCE(i.disponible,0),'sales_enabled',COALESCE(i.ventas_habilitadas,true),
   'initialized',i.producto_id IS NOT NULL,'updated_at',i.actualizado_en,
   'version',COALESCE(i.version,0)) item
  FROM catalogo.productos p
  LEFT JOIN catalogo.categorias c ON c.tenant_id=p.tenant_id AND c.slug=p.categoria_ref
  LEFT JOIN LATERAL(
   SELECT t.id AS tercero_id,t.nombre,COALESCE(pp.codigo_proveedor,pc.codigo) AS codigo
   FROM catalogo.producto_proveedores pp
   JOIN catalogo.proveedores_catalogo pc ON pc.tenant_id=pp.tenant_id AND pc.tercero_id=pp.tercero_id
   JOIN catalogo.terceros t ON t.tenant_id=pp.tenant_id AND t.id=pp.tercero_id
   WHERE pp.tenant_id=p.tenant_id AND pp.producto_id=p.id AND pp.preferido IS TRUE
   ORDER BY t.nombre,t.id LIMIT 1
  ) supplier ON TRUE
  LEFT JOIN catalogo.inventarios i ON i.tenant_id=p.tenant_id AND i.producto_id=p.id
   AND i.empresa_id=p_empresa AND i.nodo_id=p_nodo
  WHERE p.tenant_id=tenant
  ORDER BY p.nombre,p.id LIMIT p_limit OFFSET p_offset
 ) q;
 RETURN jsonb_build_object('items',items,'total',total,'limit',p_limit,'offset',p_offset);
END $$;

REVOKE ALL ON FUNCTION catalogo.inventario_pagina(uuid,uuid,integer,integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION catalogo.inventario_pagina(uuid,uuid,integer,integer) TO mastererp_app;
