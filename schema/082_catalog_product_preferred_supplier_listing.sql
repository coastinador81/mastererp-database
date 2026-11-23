-- Expose the preferred supplier in Ecommerce's paginated product directory.
CREATE OR REPLACE FUNCTION catalogo.productos_pagina(p_estado text,p_busqueda text,p_limit integer,p_offset integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,catalogo,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();items jsonb;total bigint;
BEGIN
 IF p_limit NOT BETWEEN 1 AND 100 OR p_offset<0 THEN RAISE EXCEPTION 'Invalid pagination' USING ERRCODE='22023';END IF;
 IF plataforma.has_current_tenant_capability('erp.catalog','catalog.products.read') IS NOT TRUE THEN RAISE EXCEPTION 'Product access denied' USING ERRCODE='42501';END IF;
 SELECT count(*) INTO total FROM catalogo.productos p WHERE p.tenant_id=tenant AND(p_estado IS NULL OR p.estado=p_estado)AND(NULLIF(btrim(p_busqueda),'')IS NULL OR p.nombre ILIKE '%'||btrim(p_busqueda)||'%' OR p.codigo ILIKE '%'||btrim(p_busqueda)||'%');
 SELECT COALESCE(jsonb_agg(item ORDER BY name,id),'[]') INTO items FROM(
  SELECT p.nombre name,p.id,jsonb_build_object(
   'id',p.id,'code',p.codigo,'name',p.nombre,'description',p.descripcion,'price',p.precio,'status',p.estado,
   'category_ref',p.categoria_ref,'image_url',p.imagen_url,'attributes',p.atributos,'external_reference',p.referencia_externa,
   'created_at',p.creado_en,'updated_at',p.actualizado_en,'version',p.version,
   'preferred_supplier_id',supplier.tercero_id,'preferred_supplier_name',supplier.nombre,'preferred_supplier_code',supplier.codigo
  )item
  FROM catalogo.productos p
  LEFT JOIN LATERAL(
   SELECT t.id AS tercero_id,t.nombre,COALESCE(pp.codigo_proveedor,pc.codigo) AS codigo
   FROM catalogo.producto_proveedores pp
   JOIN catalogo.proveedores_catalogo pc ON pc.tenant_id=pp.tenant_id AND pc.tercero_id=pp.tercero_id
   JOIN catalogo.terceros t ON t.tenant_id=pp.tenant_id AND t.id=pp.tercero_id
   WHERE pp.tenant_id=p.tenant_id AND pp.producto_id=p.id AND pp.preferido IS TRUE
   ORDER BY t.nombre,t.id LIMIT 1
  )supplier ON TRUE
  WHERE p.tenant_id=tenant AND(p_estado IS NULL OR p.estado=p_estado)
   AND(NULLIF(btrim(p_busqueda),'')IS NULL OR p.nombre ILIKE '%'||btrim(p_busqueda)||'%' OR p.codigo ILIKE '%'||btrim(p_busqueda)||'%')
  ORDER BY p.nombre,p.id LIMIT p_limit OFFSET p_offset
 )q;
 RETURN jsonb_build_object('items',items,'total',total,'limit',p_limit,'offset',p_offset);
END $$;

REVOKE ALL ON FUNCTION catalogo.productos_pagina(text,text,integer,integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION catalogo.productos_pagina(text,text,integer,integer) TO mastererp_app;
