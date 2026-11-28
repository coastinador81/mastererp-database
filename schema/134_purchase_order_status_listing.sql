-- Compras reads purchase orders by effective estado (e.g. 'completada').
-- The 133 purchase_read query moves into a private filtered reader; purchase_read keeps its
-- signature and behaviour as a thin wrapper, so purchase_write and existing callers are unchanged.
CREATE OR REPLACE FUNCTION administracion.purchase_read_filtered(
 p_company uuid,p_kind text,p_id uuid DEFAULT NULL,p_limit integer DEFAULT 25,p_after uuid DEFAULT NULL,p_estado text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,catalogo,plataforma,organizacion,operaciones,pg_temp AS $$
DECLARE result jsonb;
BEGIN
 IF p_kind IS NULL OR p_kind NOT IN ('solicitud_compra','orden_compra','factura_proveedor')
 OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 101
 OR (p_estado IS NOT NULL AND (p_kind<>'orden_compra' OR p_estado NOT IN ('borrador','enviada','recibida','aprobada','transito','recepcion','completada'))) THEN RAISE EXCEPTION 'Invalid purchase input' USING ERRCODE='22023'; END IF;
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
 'total',d.total::text,'total_base',d.total_base::text,
 'estado',COALESCE(manual.estado,CASE WHEN source.estado='aprobada' THEN 'enviada' ELSE 'borrador' END),
 'estado_manual',manual.estado IS NOT NULL,'estado_actualizado_en',manual.actualizado_en,
 'editable',source.estado IS DISTINCT FROM 'aprobada' AND NOT d.cerrado AND NOT EXISTS(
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
 LEFT JOIN administracion.estados_orden_compra manual
  ON d.clase='orden_compra' AND (manual.tenant_id,manual.empresa_id,manual.documento_id)=(d.tenant_id,d.empresa_id,d.id)
 WHERE d.tenant_id=plataforma.current_app_tenant_id() AND d.empresa_id=p_company AND d.clase=p_kind
 AND d.origen_sistema='mastererp.purchase-draft.v1'
 AND (p_estado IS NULL OR COALESCE(manual.estado,CASE WHEN source.estado='aprobada' THEN 'enviada' ELSE 'borrador' END)=p_estado)
 AND (p_id IS NULL OR d.id=p_id) AND (p_after IS NULL OR d.id>p_after)
 ORDER BY d.id LIMIT p_limit) q;
 IF p_id IS NOT NULL AND jsonb_array_length(result)=0 THEN RAISE EXCEPTION 'Purchase not found' USING ERRCODE='P0002'; END IF;
 RETURN CASE WHEN p_id IS NOT NULL THEN result->0 ELSE result END;
END $$;
REVOKE ALL ON FUNCTION administracion.purchase_read_filtered(uuid,text,uuid,integer,uuid,text) FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION administracion.purchase_read(
 p_company uuid,p_kind text,p_id uuid DEFAULT NULL,p_limit integer DEFAULT 25,p_after uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER
SET search_path=pg_catalog,administracion,pg_temp AS $$
 SELECT administracion.purchase_read_filtered(p_company,p_kind,p_id,p_limit,p_after,NULL);
$$;
REVOKE ALL ON FUNCTION administracion.purchase_read(uuid,text,uuid,integer,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.purchase_read(uuid,text,uuid,integer,uuid) TO mastererp_app;

-- Same read contract and authorization as purchase_read (administration.purchases.read on the company).
CREATE OR REPLACE FUNCTION administracion.purchase_order_list_by_status(
 p_company uuid,p_estado text,p_limit integer DEFAULT 25,p_after uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,pg_temp AS $$
BEGIN
 IF p_estado IS NULL THEN RAISE EXCEPTION 'Invalid purchase input' USING ERRCODE='22023'; END IF;
 RETURN administracion.purchase_read_filtered(p_company,'orden_compra',NULL,p_limit,p_after,p_estado);
END $$;
REVOKE ALL ON FUNCTION administracion.purchase_order_list_by_status(uuid,text,integer,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.purchase_order_list_by_status(uuid,text,integer,uuid) TO mastererp_app;
