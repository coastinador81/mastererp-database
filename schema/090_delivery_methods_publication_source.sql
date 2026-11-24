-- La publicación tienda-metodo-nodo es la única fuente de disponibilidad en Storefront.
-- Las validaciones operativas (stock, cobertura, ubicación) pertenecen a cotización/checkout.
CREATE OR REPLACE FUNCTION ventas_digitales.metodos_entrega_publicos(
 p_dominio text,p_nodo uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,transporte,plataforma,pg_temp AS $$
DECLARE current_tenant uuid:=plataforma.current_app_tenant_id(); result jsonb;
BEGIN
 IF p_dominio IS NULL OR p_nodo IS NULL THEN
  RAISE EXCEPTION 'Store domain and node are required' USING ERRCODE='22023';
 END IF;
 SELECT COALESCE(jsonb_agg(jsonb_build_object(
  'id',method.id,'type',method.tipo,'name',method.nombre,
  'description',method.descripcion,'node_id',publication.nodo_id,
  'position',publication.orden,'default',publication.predeterminado,
  'configuration',(method.configuracion||publication.configuracion)-'internal')
  ORDER BY publication.orden,method.prioridad,method.nombre,method.id),'[]')
 INTO result
 FROM ventas_digitales.tiendas store
 JOIN ventas_digitales.tienda_metodos_entrega publication
  ON (publication.tenant_id,publication.empresa_id,publication.tienda_id)=
     (store.tenant_id,store.empresa_id,store.id)
 JOIN transporte.metodos_entrega method
  ON (method.tenant_id,method.empresa_id,method.id)=
     (publication.tenant_id,publication.empresa_id,publication.metodo_id)
 WHERE store.tenant_id=current_tenant
  AND lower(store.dominio)=lower(p_dominio)
  AND publication.nodo_id=p_nodo
  AND publication.habilitado
  AND method.activo;
 RETURN result;
END $$;

REVOKE ALL ON FUNCTION ventas_digitales.metodos_entrega_publicos(text,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ventas_digitales.metodos_entrega_publicos(text,uuid) TO mastererp_app;
