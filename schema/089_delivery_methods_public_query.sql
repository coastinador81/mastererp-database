-- Reaplica la consulta pública de métodos como migración nueva.
-- No depender de editar 088: el migrador no reejecuta versiones registradas.
CREATE OR REPLACE FUNCTION ventas_digitales.metodos_entrega_publicos(
 p_dominio text,p_nodo uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,transporte,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); result jsonb;
BEGIN
 IF p_dominio IS NULL OR p_nodo IS NULL THEN
  RAISE EXCEPTION 'Store domain and node are required' USING ERRCODE='22023';
 END IF;
 SELECT COALESCE(jsonb_agg(jsonb_build_object(
  'id',m.id,'type',m.tipo,'name',m.nombre,'description',m.descripcion,
  'node_id',selection.nodo_id,'position',selection.orden,
  'default',selection.predeterminado,'configuration',
   (m.configuracion||selection.configuracion)-'internal')
  ORDER BY selection.orden,m.prioridad,m.nombre,m.id),'[]') INTO result
 FROM ventas_digitales.tiendas store
 JOIN ventas_digitales.tienda_metodos_entrega selection
  ON (selection.tenant_id,selection.empresa_id,selection.tienda_id)=
     (store.tenant_id,store.empresa_id,store.id)
 JOIN transporte.metodos_entrega m
  ON (m.tenant_id,m.empresa_id,m.id)=
     (selection.tenant_id,selection.empresa_id,selection.metodo_id)
 WHERE store.tenant_id=tenant AND lower(store.dominio)=lower(p_dominio)
  AND selection.nodo_id=p_nodo AND selection.habilitado AND m.activo;
 RETURN result;
END $$;

REVOKE ALL ON FUNCTION ventas_digitales.metodos_entrega_publicos(text,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ventas_digitales.metodos_entrega_publicos(text,uuid) TO mastererp_app;
