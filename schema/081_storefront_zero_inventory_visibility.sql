-- Active products remain discoverable in Storefront before Inventory records real stock.
-- Missing or zero stock is projected as unavailable; this function never creates inventory.
CREATE OR REPLACE FUNCTION ventas_digitales.catalogo_publico(
 p_dominio text,p_limit integer,p_nodo uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,catalogo,operaciones,plataforma,pg_temp AS $$
DECLARE store ventas_digitales.tiendas%ROWTYPE; selected_node operaciones.nodos%ROWTYPE;
BEGIN
 IF p_limit NOT BETWEEN 1 AND 201 THEN RAISE EXCEPTION 'Invalid input' USING ERRCODE='22023';END IF;
 SELECT * INTO store FROM ventas_digitales.tiendas
 WHERE tenant_id=plataforma.current_app_tenant_id() AND dominio=lower(p_dominio) AND estado='ACTIVE';
 IF NOT FOUND THEN RAISE EXCEPTION 'Store not found' USING ERRCODE='P0002';END IF;
 SELECT * INTO selected_node FROM operaciones.nodos
 WHERE tenant_id=store.tenant_id AND empresa_id=store.empresa_id
 AND id=COALESCE(p_nodo,store.nodo_id) AND estado='ACTIVE' AND acepta_pedidos;
 IF NOT FOUND THEN RAISE EXCEPTION 'Store node unavailable' USING ERRCODE='P0002';END IF;
 RETURN jsonb_build_object(
  'store',jsonb_build_object('id',store.id,'name',store.nombre,'node_id',selected_node.id,
   'default_node_id',store.nodo_id,'branding',store.marca,
   'configuration',store.configuracion||jsonb_build_object('deliveryFee',selected_node.tarifa_entrega),
   'modules',store.modulos,'nodes',(SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id',n.id,'name',b.name) ORDER BY b.name),'[]') FROM operaciones.nodos n
    JOIN organizacion.branches b ON (b.tenant_id,b.company_id,b.id)=(n.tenant_id,n.empresa_id,n.id)
    WHERE n.tenant_id=store.tenant_id AND n.empresa_id=store.empresa_id
    AND n.estado='ACTIVE' AND n.acepta_pedidos)),
  'categories',(SELECT COALESCE(jsonb_agg(jsonb_build_object(
   'slug',slug,'name',nombre,'image_url',imagen_url) ORDER BY orden,nombre),'[]')
   FROM catalogo.categorias WHERE tenant_id=store.tenant_id AND estado='ACTIVE'),
  'products',(SELECT COALESCE(jsonb_agg(product ORDER BY product->>'name'),'[]') FROM (
   SELECT jsonb_build_object('id',p.id,'name',p.nombre,'description',p.descripcion,
    'price',p.precio,'image_url',p.imagen_url,'category_ref',p.categoria_ref,
    'brand_ref',p.marca_ref,'attributes',p.atributos,'available',COALESCE(i.disponible,0)) product
   FROM catalogo.productos p LEFT JOIN catalogo.inventarios i
    ON i.tenant_id=p.tenant_id AND i.producto_id=p.id AND i.empresa_id=store.empresa_id
    AND i.nodo_id=selected_node.id
   WHERE p.tenant_id=store.tenant_id AND p.estado='ACTIVE'
   AND (i.producto_id IS NULL OR i.ventas_habilitadas)
   ORDER BY p.nombre,p.id LIMIT p_limit) visible_products));
END $$;

REVOKE ALL ON FUNCTION ventas_digitales.catalogo_publico(text,integer,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ventas_digitales.catalogo_publico(text,integer,uuid) TO mastererp_app;
