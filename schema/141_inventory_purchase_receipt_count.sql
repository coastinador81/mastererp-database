-- Persist the first, blind-count step of a purchase-order receipt.
-- Expected quantities stay server-side and are never returned by the count reader.
CREATE TABLE IF NOT EXISTS operaciones.recepciones_orden_compra (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 tenant_id uuid NOT NULL,
 empresa_id uuid NOT NULL,
 nodo_id uuid NOT NULL,
 orden_compra_id uuid NOT NULL,
 numero_factura text NOT NULL CHECK(length(btrim(numero_factura)) BETWEEN 1 AND 120),
 estado text NOT NULL DEFAULT 'conteo_abierto' CHECK(estado IN ('conteo_abierto','conteo_registrado','incompleta','completada')),
 version bigint NOT NULL DEFAULT 1 CHECK(version>0),
 creado_por uuid NOT NULL REFERENCES plataforma.users(id),
 creado_en timestamptz NOT NULL DEFAULT transaction_timestamp(),
 actualizado_por uuid NOT NULL REFERENCES plataforma.users(id),
 actualizado_en timestamptz NOT NULL DEFAULT transaction_timestamp(),
 UNIQUE(tenant_id,empresa_id,id),
 UNIQUE(tenant_id,empresa_id,orden_compra_id),
 FOREIGN KEY(tenant_id,empresa_id,nodo_id) REFERENCES operaciones.nodos(tenant_id,empresa_id,id),
 FOREIGN KEY(tenant_id,empresa_id,orden_compra_id) REFERENCES administracion.documentos(tenant_id,empresa_id,id)
);

CREATE TABLE IF NOT EXISTS operaciones.recepcion_orden_compra_lineas (
 tenant_id uuid NOT NULL,
 empresa_id uuid NOT NULL,
 recepcion_id uuid NOT NULL,
 orden_linea_id uuid NOT NULL,
 producto_id uuid NOT NULL,
 posicion integer NOT NULL CHECK(posicion>0),
 sku text NOT NULL,
 descripcion text NOT NULL,
 cantidad_ordenada numeric NOT NULL CHECK(cantidad_ordenada>0 AND cantidad_ordenada<1000000000000000000 AND scale(cantidad_ordenada)<=6),
 cantidad_contada numeric CHECK(cantidad_contada IS NULL OR (cantidad_contada>=0 AND cantidad_contada<1000000000000000000 AND scale(cantidad_contada)<=6)),
 actualizado_en timestamptz NOT NULL DEFAULT transaction_timestamp(),
 PRIMARY KEY(tenant_id,empresa_id,recepcion_id,orden_linea_id),
 FOREIGN KEY(tenant_id,empresa_id,recepcion_id) REFERENCES operaciones.recepciones_orden_compra(tenant_id,empresa_id,id),
 FOREIGN KEY(tenant_id,empresa_id,orden_linea_id) REFERENCES administracion.detalles_documento(tenant_id,empresa_id,id),
 FOREIGN KEY(tenant_id,producto_id) REFERENCES catalogo.productos(tenant_id,id)
);

CREATE INDEX IF NOT EXISTS recepciones_orden_compra_scope_idx
 ON operaciones.recepciones_orden_compra(tenant_id,empresa_id,nodo_id,estado,actualizado_en DESC);
ALTER TABLE operaciones.recepciones_orden_compra ENABLE ROW LEVEL SECURITY;
ALTER TABLE operaciones.recepcion_orden_compra_lineas ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON operaciones.recepciones_orden_compra,operaciones.recepcion_orden_compra_lineas FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION operaciones.recepcion_conteo_serializar(p_empresa uuid,p_orden uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,operaciones,catalogo,pg_temp AS $$
DECLARE result jsonb;
BEGIN
 SELECT jsonb_build_object(
  'id',r.id,'company_id',r.empresa_id,'node_id',r.nodo_id,'purchase_order_id',r.orden_compra_id,
  'invoice_number',r.numero_factura,'status',r.estado,'version',r.version,
  'comparison_status',CASE WHEN r.estado='conteo_abierto' THEN NULL
    WHEN EXISTS(SELECT 1 FROM operaciones.recepcion_orden_compra_lineas x
      WHERE x.tenant_id=r.tenant_id AND x.empresa_id=r.empresa_id AND x.recepcion_id=r.id
        AND x.cantidad_contada IS DISTINCT FROM x.cantidad_ordenada) THEN 'diferencias'
    ELSE 'coincide' END,
  'matching_lines',(SELECT count(*) FROM operaciones.recepcion_orden_compra_lineas x
    WHERE x.tenant_id=r.tenant_id AND x.empresa_id=r.empresa_id AND x.recepcion_id=r.id
      AND x.cantidad_contada=x.cantidad_ordenada),
  'different_lines',(SELECT count(*) FROM operaciones.recepcion_orden_compra_lineas x
    WHERE x.tenant_id=r.tenant_id AND x.empresa_id=r.empresa_id AND x.recepcion_id=r.id
      AND x.cantidad_contada IS NOT NULL AND x.cantidad_contada<>x.cantidad_ordenada),
  'created_at',r.creado_en,'updated_at',r.actualizado_en,
  'lines',(SELECT COALESCE(jsonb_agg(
    jsonb_build_object('line_id',l.orden_linea_id,'product_id',l.producto_id,'sku',l.sku,
      'description',l.descripcion,'counted_quantity',l.cantidad_contada) ||
    CASE WHEN r.estado<>'conteo_abierto' AND l.cantidad_contada IS NOT NULL THEN
      jsonb_build_object('ordered_quantity',l.cantidad_ordenada,
        'difference',l.cantidad_contada-l.cantidad_ordenada,
        'matches',l.cantidad_contada=l.cantidad_ordenada)
      ELSE '{}'::jsonb END
    ORDER BY l.posicion,l.orden_linea_id),'[]'::jsonb)
   FROM operaciones.recepcion_orden_compra_lineas l
   WHERE (l.tenant_id,l.empresa_id,l.recepcion_id)=(r.tenant_id,r.empresa_id,r.id))
 ) INTO result
 FROM operaciones.recepciones_orden_compra r
 WHERE r.tenant_id=plataforma.current_app_tenant_id()
   AND r.empresa_id=p_empresa AND r.orden_compra_id=p_orden;
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION operaciones.recepcion_conteo_serializar(uuid,uuid) FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION operaciones.recepcion_conteo_leer(p_empresa uuid,p_orden uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,plataforma,pg_temp AS $$
DECLARE result jsonb; receipt operaciones.recepciones_orden_compra%ROWTYPE;
BEGIN
 IF p_empresa IS NULL OR p_orden IS NULL
 OR current_setting('app.current_operation',true) IS DISTINCT FROM 'operations.inventory.receipts.count.read' THEN
  RAISE EXCEPTION 'Invalid receipt count request' USING ERRCODE='22023'; END IF;
 SELECT * INTO receipt FROM operaciones.recepciones_orden_compra
  WHERE tenant_id=plataforma.current_app_tenant_id() AND empresa_id=p_empresa AND orden_compra_id=p_orden;
 IF NOT FOUND THEN RAISE EXCEPTION 'Receipt count not found' USING ERRCODE='P0002'; END IF;
 IF plataforma.has_current_tenant_capability('erp.catalog','catalog.inventory.read',p_empresa,receipt.nodo_id) IS NOT TRUE THEN
  RAISE EXCEPTION 'Inventory read denied' USING ERRCODE='42501'; END IF;
 result:=operaciones.recepcion_conteo_serializar(p_empresa,p_orden);
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION operaciones.recepcion_conteo_leer(uuid,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.recepcion_conteo_leer(uuid,uuid) TO mastererp_app;

CREATE OR REPLACE FUNCTION operaciones.recepcion_conteo_iniciar(p_empresa uuid,p_orden uuid,p_numero_factura text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,administracion,catalogo,organizacion,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); actor uuid:=plataforma.current_app_user_id();
 doc administracion.documentos%ROWTYPE; receipt operaciones.recepciones_orden_compra%ROWTYPE;
 purchase jsonb; current_status text; current_version bigint; line_count integer; correlation uuid;
BEGIN
 IF p_empresa IS NULL OR p_orden IS NULL OR length(btrim(COALESCE(p_numero_factura,''))) NOT BETWEEN 1 AND 120
 OR current_setting('app.current_operation',true) IS DISTINCT FROM 'operations.inventory.receipts.count.write' THEN
  RAISE EXCEPTION 'Invalid receipt count request' USING ERRCODE='22023'; END IF;
 PERFORM 1 FROM organizacion.companies WHERE tenant_id=tenant AND id=p_empresa FOR UPDATE;
 SELECT * INTO doc FROM administracion.documentos
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_orden AND clase='orden_compra'
  AND origen_sistema='mastererp.purchase-draft.v1' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found' USING ERRCODE='P0002'; END IF;
 IF doc.sucursal_id IS NULL OR NOT EXISTS(
  SELECT 1 FROM operaciones.nodos n WHERE n.tenant_id=tenant AND n.empresa_id=p_empresa AND n.id=doc.sucursal_id AND n.estado='ACTIVE') THEN
  RAISE EXCEPTION 'Purchase order has no active inventory node' USING ERRCODE='23514'; END IF;
 IF plataforma.has_current_tenant_capability('erp.catalog','catalog.inventory.write',p_empresa,doc.sucursal_id) IS NOT TRUE THEN
  RAISE EXCEPTION 'Inventory write denied' USING ERRCODE='42501'; END IF;
 purchase:=administracion.purchase_read(p_empresa,'orden_compra',p_orden,1,NULL);
 current_status:=purchase->>'estado';
 current_version:=COALESCE((purchase->>'estado_version')::bigint,0);
 IF current_status IS DISTINCT FROM 'transito' AND current_status IS DISTINCT FROM 'recepcion' THEN
  RAISE EXCEPTION 'Purchase order is not in transit' USING ERRCODE='23514'; END IF;
 SELECT * INTO receipt FROM operaciones.recepciones_orden_compra
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND orden_compra_id=p_orden FOR UPDATE;
 IF FOUND THEN
  IF receipt.numero_factura<>btrim(p_numero_factura) THEN
   RAISE EXCEPTION 'A different invoice is already attached to this receipt' USING ERRCODE='23514'; END IF;
  RETURN operaciones.recepcion_conteo_serializar(p_empresa,p_orden);
 END IF;
 IF NOT EXISTS(SELECT 1 FROM administracion.detalles_documento
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND documento_id=p_orden) THEN
  RAISE EXCEPTION 'Purchase order has no lines' USING ERRCODE='23514'; END IF;
 IF EXISTS(SELECT 1 FROM administracion.detalles_documento
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND documento_id=p_orden AND producto_id IS NULL) THEN
  RAISE EXCEPTION 'Every purchase line must be linked to a catalog product before blind count' USING ERRCODE='23514'; END IF;
 INSERT INTO operaciones.recepciones_orden_compra
  (tenant_id,empresa_id,nodo_id,orden_compra_id,numero_factura,creado_por,actualizado_por)
 VALUES(tenant,p_empresa,doc.sucursal_id,p_orden,btrim(p_numero_factura),actor,actor)
 RETURNING * INTO receipt;
 INSERT INTO operaciones.recepcion_orden_compra_lineas
  (tenant_id,empresa_id,recepcion_id,orden_linea_id,producto_id,posicion,sku,descripcion,cantidad_ordenada)
 SELECT tenant,p_empresa,receipt.id,l.id,l.producto_id,l.posicion,p.codigo,COALESCE(NULLIF(btrim(p.nombre),''),l.descripcion),l.cantidad
  FROM administracion.detalles_documento l JOIN catalogo.productos p
   ON p.tenant_id=l.tenant_id AND p.id=l.producto_id
  WHERE l.tenant_id=tenant AND l.empresa_id=p_empresa AND l.documento_id=p_orden
  ORDER BY l.posicion,l.id;
 GET DIAGNOSTICS line_count=ROW_COUNT;
 IF line_count=0 THEN RAISE EXCEPTION 'Purchase order lines are not linked to catalog products' USING ERRCODE='23514'; END IF;
 PERFORM set_config('app.current_operation','operations.inventory.receipts.update',true);
 PERFORM administracion.purchase_order_status_change(p_empresa,p_orden,'recepcion',current_version,'inventario');
 PERFORM set_config('app.current_operation','operations.inventory.receipts.count.write',true);
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.1.1-inventory','orden_compra_recepcion',receipt.id,
  'operations.inventory.receipts.count.start',correlation,
  jsonb_build_object('empresa_id',p_empresa,'orden_compra_id',p_orden,'nodo_id',doc.sucursal_id,'resultado','succeeded'));
 RETURN operaciones.recepcion_conteo_serializar(p_empresa,p_orden);
END $$;
REVOKE ALL ON FUNCTION operaciones.recepcion_conteo_iniciar(uuid,uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.recepcion_conteo_iniciar(uuid,uuid,text) TO mastererp_app;

CREATE OR REPLACE FUNCTION operaciones.recepcion_conteo_guardar(p_empresa uuid,p_orden uuid,p_version bigint,p_lineas jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); actor uuid:=plataforma.current_app_user_id();
 receipt operaciones.recepciones_orden_compra%ROWTYPE; input_count integer; line_count integer; bad_count integer; correlation uuid;
BEGIN
 IF p_empresa IS NULL OR p_orden IS NULL OR p_version IS NULL OR p_version<1
 OR current_setting('app.current_operation',true) IS DISTINCT FROM 'operations.inventory.receipts.count.write' THEN
  RAISE EXCEPTION 'Invalid receipt count request' USING ERRCODE='22023'; END IF;
 IF jsonb_typeof(p_lineas) IS DISTINCT FROM 'array' THEN
  RAISE EXCEPTION 'Invalid receipt count lines' USING ERRCODE='22023'; END IF;
 IF jsonb_array_length(p_lineas) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION 'Invalid receipt count line count' USING ERRCODE='22023'; END IF;
 SELECT * INTO receipt FROM operaciones.recepciones_orden_compra
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND orden_compra_id=p_orden FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Receipt count not found' USING ERRCODE='P0002'; END IF;
 IF plataforma.has_current_tenant_capability('erp.catalog','catalog.inventory.write',p_empresa,receipt.nodo_id) IS NOT TRUE THEN
  RAISE EXCEPTION 'Inventory write denied' USING ERRCODE='42501'; END IF;
 IF receipt.estado NOT IN ('conteo_abierto','conteo_registrado') THEN RAISE EXCEPTION 'Receipt count is not editable' USING ERRCODE='23514'; END IF;
 IF receipt.version<>p_version THEN RAISE EXCEPTION 'Receipt count version is stale' USING ERRCODE='40001'; END IF;
 SELECT count(*) INTO input_count FROM jsonb_array_elements(p_lineas);
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_lineas) e WHERE jsonb_typeof(e)<>'object'
  OR NOT(e ?& ARRAY['line_id','quantity']) OR (e - 'line_id' - 'quantity')<>'{}'::jsonb
  OR COALESCE(e->>'line_id','') !~* '^[0-9a-f-]{36}$'
  OR COALESCE(e->>'quantity','') !~ '^(0|[1-9][0-9]{0,11})(\.[0-9]{1,6})?$') THEN
  RAISE EXCEPTION 'Invalid receipt count line' USING ERRCODE='22023'; END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_lineas) e GROUP BY e->>'line_id' HAVING count(*)>1) THEN
  RAISE EXCEPTION 'Duplicate receipt count line' USING ERRCODE='22023'; END IF;
 SELECT count(*) INTO line_count FROM operaciones.recepcion_orden_compra_lineas
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND recepcion_id=receipt.id;
 IF input_count<>line_count THEN RAISE EXCEPTION 'A quantity is required for every purchase line' USING ERRCODE='22023'; END IF;
 SELECT count(*) INTO bad_count FROM jsonb_array_elements(p_lineas) e
  WHERE NOT EXISTS(SELECT 1 FROM operaciones.recepcion_orden_compra_lineas l
   WHERE l.tenant_id=tenant AND l.empresa_id=p_empresa AND l.recepcion_id=receipt.id AND l.orden_linea_id=(e->>'line_id')::uuid);
 IF bad_count>0 THEN RAISE EXCEPTION 'Unknown purchase line' USING ERRCODE='22023'; END IF;
 UPDATE operaciones.recepcion_orden_compra_lineas l SET cantidad_contada=(e->>'quantity')::numeric,
  actualizado_en=transaction_timestamp()
 FROM jsonb_array_elements(p_lineas) e
 WHERE l.tenant_id=tenant AND l.empresa_id=p_empresa AND l.recepcion_id=receipt.id
  AND l.orden_linea_id=(e->>'line_id')::uuid;
 UPDATE operaciones.recepciones_orden_compra SET estado='conteo_registrado',version=version+1,actualizado_por=actor,actualizado_en=transaction_timestamp()
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=receipt.id;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.1.1-inventory','orden_compra_recepcion',receipt.id,
  'operations.inventory.receipts.count.save',correlation,
  jsonb_build_object('empresa_id',p_empresa,'orden_compra_id',p_orden,'nodo_id',receipt.nodo_id,
   'lineas_contadas',input_count,'version',receipt.version+1,'resultado','succeeded'));
 RETURN operaciones.recepcion_conteo_serializar(p_empresa,p_orden);
END $$;
REVOKE ALL ON FUNCTION operaciones.recepcion_conteo_guardar(uuid,uuid,bigint,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.recepcion_conteo_guardar(uuid,uuid,bigint,jsonb) TO mastererp_app;
