CREATE OR REPLACE FUNCTION administracion.purchase_read(
 p_company uuid,p_kind text,p_id uuid DEFAULT NULL,p_limit integer DEFAULT 25,p_after uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,catalogo,plataforma,organizacion,operaciones,pg_temp AS $$
DECLARE result jsonb;
BEGIN
 IF p_kind IS NULL OR p_kind NOT IN ('solicitud_compra','orden_compra','factura_proveedor')
 OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 101 THEN RAISE EXCEPTION 'Invalid purchase input' USING ERRCODE='22023'; END IF;
 IF p_company IS NULL OR plataforma.has_current_tenant_capability('erp.finance','administration.purchases.read',p_company) IS NOT TRUE THEN
  RAISE EXCEPTION 'Purchase access denied' USING ERRCODE='42501'; END IF;
 SELECT COALESCE(jsonb_agg(item ORDER BY id),'[]'::jsonb) INTO result FROM (
 SELECT d.id,jsonb_build_object('id',d.id,'company_id',d.empresa_id,'version',d.version,'clase',d.clase,
 'fecha',d.fecha,'numero',d.numero,'serie',d.serie,'proveedor_id',d.tercero_id,'proveedor',t.nombre,
 'origen_id',d.documento_origen_id,'origen',CASE
   WHEN source.generada_por='sistema_inventario' THEN 'sistema'
   WHEN source.origen_tipo='operador_nodo' THEN 'operador'
   ELSE 'jefe_compras' END,
 'nodo_id',CASE WHEN n.id IS NOT NULL THEN d.sucursal_id ELSE NULL END,
 'nodo',CASE WHEN n.id IS NOT NULL THEN b.name ELSE NULL END,
 'moneda',d.moneda,'moneda_base',d.moneda_base,
 'tipo_cambio',d.tipo_cambio::text,'cambio_fecha',d.cambio_fecha,'cambio_fuente',d.cambio_fuente,
 'total',d.total::text,'total_base',d.total_base::text,'estado',CASE WHEN source.estado='aprobada' THEN 'enviada' ELSE 'borrador' END,'editable',source.estado IS DISTINCT FROM 'aprobada' AND NOT d.cerrado AND NOT EXISTS(
 SELECT 1 FROM administracion.documentos child WHERE child.tenant_id=d.tenant_id AND child.empresa_id=d.empresa_id AND child.documento_origen_id=d.id),
 'lineas',CASE WHEN p_id IS NULL THEN NULL ELSE (SELECT COALESCE(jsonb_agg(jsonb_build_object(
 'descripcion',l.descripcion,'cantidad',l.cantidad::text,'precio_unitario',l.precio_unitario::text,
 'total',l.total::text) ORDER BY l.posicion),'[]'::jsonb) FROM administracion.detalles_documento l
 WHERE (l.tenant_id,l.empresa_id,l.documento_id)=(d.tenant_id,d.empresa_id,d.id)) END) item
 FROM administracion.documentos d
 LEFT JOIN catalogo.terceros t ON (t.tenant_id,t.id)=(d.tenant_id,d.tercero_id)
 LEFT JOIN operaciones.nodos n ON (n.tenant_id,n.empresa_id,n.id)=(d.tenant_id,d.empresa_id,d.sucursal_id)
 LEFT JOIN organizacion.branches b ON (b.tenant_id,b.company_id,b.id)=(d.tenant_id,d.empresa_id,d.sucursal_id)
 LEFT JOIN LATERAL (SELECT s.generada_por,s.origen_tipo,s.estado FROM administracion.sugerencias_compra s
  WHERE (s.tenant_id,s.empresa_id,s.orden_compra_id)=(d.tenant_id,d.empresa_id,d.id) LIMIT 1) source ON true
 WHERE d.tenant_id=plataforma.current_app_tenant_id() AND d.empresa_id=p_company AND d.clase=p_kind
 AND d.origen_sistema='mastererp.purchase-draft.v1'
 AND (p_id IS NULL OR d.id=p_id) AND (p_after IS NULL OR d.id>p_after)
 ORDER BY d.id LIMIT p_limit) q;
 IF p_id IS NOT NULL AND jsonb_array_length(result)=0 THEN RAISE EXCEPTION 'Purchase not found' USING ERRCODE='P0002'; END IF;
 RETURN CASE WHEN p_id IS NOT NULL THEN result->0 ELSE result END;
END $$;
REVOKE ALL ON FUNCTION administracion.purchase_read(uuid,text,uuid,integer,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.purchase_read(uuid,text,uuid,integer,uuid) TO mastererp_app;
