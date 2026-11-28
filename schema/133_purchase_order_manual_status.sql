-- Manual purchase-order status: Finance sets it explicitly; no transition rules yet.
-- Kept outside administracion.documentos so the document version (used by the
-- chief-suggestion sync in 120/125/129) and sealed-document immutability stay intact.
CREATE TABLE IF NOT EXISTS administracion.estados_orden_compra (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 tenant_id uuid NOT NULL, empresa_id uuid NOT NULL, sucursal_id uuid,
 documento_id uuid NOT NULL,
 estado text NOT NULL CHECK(estado IN ('borrador','enviada','recibida','aprobada','transito','recepcion','completada')),
 creado_por uuid NOT NULL DEFAULT plataforma.current_app_user_id() REFERENCES plataforma.users(id),
 creado_en timestamptz NOT NULL DEFAULT transaction_timestamp(), version bigint NOT NULL DEFAULT 1 CHECK(version>0),
 actualizado_por uuid REFERENCES plataforma.users(id), actualizado_en timestamptz,
 UNIQUE(tenant_id,empresa_id,id), UNIQUE(tenant_id,empresa_id,documento_id),
 FOREIGN KEY(tenant_id,empresa_id) REFERENCES organizacion.companies(tenant_id,id),
 FOREIGN KEY(tenant_id,empresa_id,sucursal_id) REFERENCES organizacion.branches(tenant_id,company_id,id),
 FOREIGN KEY(tenant_id,empresa_id,documento_id) REFERENCES administracion.documentos(tenant_id,empresa_id,id)
);
-- Append-only history of every manual change (who, when, from, to).
CREATE TABLE IF NOT EXISTS administracion.historial_estados_orden_compra (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 tenant_id uuid NOT NULL, empresa_id uuid NOT NULL, sucursal_id uuid,
 documento_id uuid NOT NULL,
 estado_anterior text NOT NULL CHECK(estado_anterior IN ('borrador','enviada','recibida','aprobada','transito','recepcion','completada')),
 estado_nuevo text NOT NULL CHECK(estado_nuevo IN ('borrador','enviada','recibida','aprobada','transito','recepcion','completada')),
 creado_por uuid NOT NULL DEFAULT plataforma.current_app_user_id() REFERENCES plataforma.users(id),
 creado_en timestamptz NOT NULL DEFAULT transaction_timestamp(), version bigint NOT NULL DEFAULT 1 CHECK(version>0),
 UNIQUE(tenant_id,empresa_id,id),
 FOREIGN KEY(tenant_id,empresa_id) REFERENCES organizacion.companies(tenant_id,id),
 FOREIGN KEY(tenant_id,empresa_id,sucursal_id) REFERENCES organizacion.branches(tenant_id,company_id,id),
 FOREIGN KEY(tenant_id,empresa_id,documento_id) REFERENCES administracion.documentos(tenant_id,empresa_id,id)
);
CREATE INDEX IF NOT EXISTS historial_estados_orden_compra_doc_idx
 ON administracion.historial_estados_orden_compra(tenant_id,empresa_id,documento_id,creado_en);

DO $$ DECLARE name text; BEGIN
 FOREACH name IN ARRAY ARRAY['estados_orden_compra','historial_estados_orden_compra'] LOOP
  EXECUTE format('ALTER TABLE administracion.%I ENABLE ROW LEVEL SECURITY',name);
  EXECUTE format('REVOKE ALL ON administracion.%I FROM PUBLIC,mastererp_app',name);
  EXECUTE format('GRANT SELECT ON administracion.%I TO mastererp_app',name);
  EXECUTE format('DROP POLICY IF EXISTS lectura_autorizada ON administracion.%I',name);
  EXECUTE format('CREATE POLICY lectura_autorizada ON administracion.%I FOR SELECT TO mastererp_app USING (tenant_id=plataforma.current_app_tenant_id() AND plataforma.has_current_tenant_capability(''erp.finance'',''administration.purchases.read'',empresa_id,sucursal_id))',name);
  EXECUTE format('DROP TRIGGER IF EXISTS proteger ON administracion.%I',name);
  EXECUTE format('CREATE TRIGGER proteger BEFORE INSERT OR UPDATE OR DELETE ON administracion.%I FOR EACH ROW EXECUTE FUNCTION administracion.proteger_fila()',name);
  EXECUTE format('DROP TRIGGER IF EXISTS auditar ON administracion.%I',name);
  EXECUTE format('CREATE TRIGGER auditar AFTER INSERT OR UPDATE OR DELETE ON administracion.%I FOR EACH ROW EXECUTE FUNCTION administracion.auditar_fila()',name);
 END LOOP;
END $$;

-- Same contract as 132; the exposed estado prefers the manual value.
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
 AND (p_id IS NULL OR d.id=p_id) AND (p_after IS NULL OR d.id>p_after)
 ORDER BY d.id LIMIT p_limit) q;
 IF p_id IS NOT NULL AND jsonb_array_length(result)=0 THEN RAISE EXCEPTION 'Purchase not found' USING ERRCODE='P0002'; END IF;
 RETURN CASE WHEN p_id IS NOT NULL THEN result->0 ELSE result END;
END $$;
REVOKE ALL ON FUNCTION administracion.purchase_read(uuid,text,uuid,integer,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.purchase_read(uuid,text,uuid,integer,uuid) TO mastererp_app;

-- Manual status command. Same authorization and context contract as purchase_write,
-- plus node scope when the order belongs to a node.
CREATE OR REPLACE FUNCTION administracion.purchase_order_status_set(p_company uuid,p_id uuid,p_estado text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,plataforma,organizacion,auditoria,pg_temp AS $$
DECLARE actor uuid:=plataforma.current_app_user_id(); tenant uuid:=plataforma.current_app_tenant_id();
 operation constant text:='administracion.documento.orden_compra.estado';
 target administracion.documentos%ROWTYPE; manual_row administracion.estados_orden_compra%ROWTYPE;
 previous text; correlation uuid;
BEGIN
 IF p_id IS NULL OR p_estado IS NULL
 OR p_estado NOT IN ('borrador','enviada','recibida','aprobada','transito','recepcion','completada') THEN
  RAISE EXCEPTION 'Invalid purchase input' USING ERRCODE='22023'; END IF;
 IF p_company IS NULL OR plataforma.has_current_tenant_capability('erp.finance','administration.purchases.read',p_company) IS NOT TRUE
 OR plataforma.has_current_tenant_capability('erp.finance','administration.purchases.write',p_company) IS NOT TRUE THEN
  RAISE EXCEPTION 'Purchase access denied' USING ERRCODE='42501'; END IF;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 IF correlation IS NULL OR current_setting('app.current_operation',true) IS DISTINCT FROM operation THEN
  RAISE EXCEPTION 'Purchase operation context denied' USING ERRCODE='42501'; END IF;
 -- Same lock order as purchase_write and the suggestion commands.
 PERFORM 1 FROM organizacion.companies WHERE tenant_id=tenant AND id=p_company FOR UPDATE;
 SELECT * INTO target FROM administracion.documentos
  WHERE tenant_id=tenant AND empresa_id=p_company AND id=p_id AND clase='orden_compra'
  AND origen_sistema='mastererp.purchase-draft.v1';
 IF NOT FOUND THEN RAISE EXCEPTION 'Purchase not found' USING ERRCODE='P0002'; END IF;
 IF plataforma.has_current_tenant_capability('erp.finance','administration.purchases.write',p_company,target.sucursal_id) IS NOT TRUE THEN
  RAISE EXCEPTION 'Purchase node access denied' USING ERRCODE='42501'; END IF;
 SELECT * INTO manual_row FROM administracion.estados_orden_compra
  WHERE tenant_id=tenant AND empresa_id=p_company AND documento_id=p_id FOR UPDATE;
 previous:=COALESCE(manual_row.estado,administracion.purchase_read(p_company,'orden_compra',p_id)->>'estado');
 IF previous IS DISTINCT FROM p_estado OR manual_row.id IS NULL THEN
  IF manual_row.id IS NULL THEN
   INSERT INTO administracion.estados_orden_compra(tenant_id,empresa_id,sucursal_id,documento_id,estado,actualizado_por,actualizado_en)
    VALUES(tenant,p_company,target.sucursal_id,p_id,p_estado,actor,transaction_timestamp());
  ELSE
   UPDATE administracion.estados_orden_compra SET estado=p_estado,actualizado_por=actor,actualizado_en=transaction_timestamp(),
    version=version+1 WHERE id=manual_row.id;
  END IF;
  INSERT INTO administracion.historial_estados_orden_compra(tenant_id,empresa_id,sucursal_id,documento_id,estado_anterior,estado_nuevo)
   VALUES(tenant,p_company,target.sucursal_id,p_id,previous,p_estado);
  INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
   VALUES(tenant,actor,'2.2.1-administration','documento',p_id,operation,correlation,
    jsonb_build_object('empresa_id',p_company,'resultado','succeeded','estado_anterior',previous,'estado_nuevo',p_estado));
 END IF;
 RETURN administracion.purchase_read(p_company,'orden_compra',p_id);
END $$;
REVOKE ALL ON FUNCTION administracion.purchase_order_status_set(uuid,uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.purchase_order_status_set(uuid,uuid,text) TO mastererp_app;
