-- 138: Ecommerce purchase orders (Catálogo > Orden de compra), served by mastererp-<env>-ecommerce-purchases.
-- Same documents and unified status table as Finance (administracion.documentos clase='orden_compra' and
-- administracion.estados_orden_compra), exposed through ecommerce.* functions so a company user does not
-- need the Finance module.
-- TEMP: any active user of the current tenant may list, read and change the status of the company's
-- purchase orders (no module or permission check). Tenant membership, company containment, the
-- operation context, the actor, the correlation id and the optimistic estado_version check remain.
-- Replace with erp.catalog + a catalog purchase permission once the access model is decided.
CREATE SCHEMA IF NOT EXISTS ecommerce;
GRANT USAGE ON SCHEMA ecommerce TO mastererp_app;

-- History rows written from Ecommerce carry origen_modulo='ecommerce'.
ALTER TABLE administracion.historial_estados_orden_compra
 DROP CONSTRAINT IF EXISTS historial_estados_orden_compra_origen_modulo_check;
ALTER TABLE administracion.historial_estados_orden_compra ADD CONSTRAINT historial_estados_orden_compra_origen_modulo_check
 CHECK(origen_modulo IN ('finanzas','inventario','migracion','ecommerce'));

-- TEMP access rule: active member of the current tenant and an active company of that tenant.
CREATE OR REPLACE FUNCTION ecommerce.purchase_company_access(p_company uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,plataforma,organizacion,pg_temp AS $$
 SELECT p_company IS NOT NULL AND plataforma.current_app_tenant_id() IS NOT NULL
 AND plataforma.user_has_tenant_access(plataforma.current_app_tenant_id())
 AND EXISTS(SELECT 1 FROM organizacion.companies c WHERE c.id=p_company
  AND c.tenant_id=plataforma.current_app_tenant_id() AND c.status='active');
$$;
REVOKE ALL ON FUNCTION ecommerce.purchase_company_access(uuid) FROM PUBLIC;

-- Private reader: same JSON shape as administracion.purchase_read_filtered (135) for orden_compra.
-- Keep both in sync when the purchase order shape changes.
CREATE OR REPLACE FUNCTION ecommerce.purchase_order_read_core(
 p_company uuid,p_id uuid,p_limit integer,p_after uuid,p_estado text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,administracion,catalogo,plataforma,organizacion,operaciones,pg_temp AS $$
DECLARE result jsonb;
BEGIN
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
 'estado_version',COALESCE(manual.version,0),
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
  ON (manual.tenant_id,manual.empresa_id,manual.documento_id)=(d.tenant_id,d.empresa_id,d.id)
 WHERE d.tenant_id=plataforma.current_app_tenant_id() AND d.empresa_id=p_company AND d.clase='orden_compra'
 AND d.origen_sistema='mastererp.purchase-draft.v1'
 AND (p_estado IS NULL OR COALESCE(manual.estado,CASE WHEN source.estado='aprobada' THEN 'enviada' ELSE 'borrador' END)=p_estado)
 AND (p_id IS NULL OR d.id=p_id) AND (p_after IS NULL OR d.id>p_after)
 ORDER BY d.id LIMIT p_limit) q;
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION ecommerce.purchase_order_read_core(uuid,uuid,integer,uuid,text) FROM PUBLIC;

-- Listing for Catálogo > Orden de compra: only completed orders (like Finance Compras), keyset by id.
CREATE OR REPLACE FUNCTION ecommerce.purchase_order_list(p_company uuid,p_limit integer DEFAULT 25,p_after uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,ecommerce,pg_temp AS $$
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 101 THEN RAISE EXCEPTION 'Invalid purchase input' USING ERRCODE='22023'; END IF;
 IF ecommerce.purchase_company_access(p_company) IS NOT TRUE THEN
  RAISE EXCEPTION 'Purchase access denied' USING ERRCODE='42501'; END IF;
 RETURN ecommerce.purchase_order_read_core(p_company,NULL,p_limit,p_after,'completada');
END $$;
REVOKE ALL ON FUNCTION ecommerce.purchase_order_list(uuid,integer,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ecommerce.purchase_order_list(uuid,integer,uuid) TO mastererp_app;

-- Detail with lines, in any status (the order stays readable after its status is changed).
CREATE OR REPLACE FUNCTION ecommerce.purchase_order_read(p_company uuid,p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,ecommerce,pg_temp AS $$
DECLARE result jsonb;
BEGIN
 IF p_id IS NULL THEN RAISE EXCEPTION 'Invalid purchase input' USING ERRCODE='22023'; END IF;
 IF ecommerce.purchase_company_access(p_company) IS NOT TRUE THEN
  RAISE EXCEPTION 'Purchase access denied' USING ERRCODE='42501'; END IF;
 result:=ecommerce.purchase_order_read_core(p_company,p_id,1,NULL,NULL);
 IF jsonb_array_length(result)=0 THEN RAISE EXCEPTION 'Purchase not found' USING ERRCODE='P0002'; END IF;
 RETURN result->0;
END $$;
REVOKE ALL ON FUNCTION ecommerce.purchase_order_read(uuid,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ecommerce.purchase_order_read(uuid,uuid) TO mastererp_app;

-- Manual status change from Ecommerce over the unified table. Same rules as
-- administracion.purchase_order_status_change (135/136): any state may follow any state,
-- p_expected_version (NULL = skip) must match estado_version, history + audit on every change.
-- Requires app.current_operation='ecommerce.purchases.orders.estado'.
CREATE OR REPLACE FUNCTION ecommerce.purchase_order_status_change(
 p_company uuid,p_id uuid,p_estado text,p_expected_version bigint DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ecommerce,administracion,plataforma,organizacion,auditoria,pg_temp AS $$
DECLARE actor uuid:=plataforma.current_app_user_id(); tenant uuid:=plataforma.current_app_tenant_id();
 target administracion.documentos%ROWTYPE; manual_row administracion.estados_orden_compra%ROWTYPE;
 previous text; current_version bigint; correlation uuid; raw text;
BEGIN
 IF p_id IS NULL OR p_estado IS NULL
 OR p_estado NOT IN ('borrador','enviada','recibida','aprobada','transito','recepcion','completada')
 OR (p_expected_version IS NOT NULL AND p_expected_version<0) THEN
  RAISE EXCEPTION 'Invalid purchase input' USING ERRCODE='22023'; END IF;
 -- TEMP: todos los usuarios de la empresa pueden cambiar estado desde Ecommerce.
 IF ecommerce.purchase_company_access(p_company) IS NOT TRUE THEN
  RAISE EXCEPTION 'Purchase access denied' USING ERRCODE='42501'; END IF;
 raw:=NULLIF(current_setting('app.correlation_id',true),'');
 correlation:=CASE WHEN raw ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN raw::uuid END;
 IF correlation IS NULL OR actor IS NULL
 OR current_setting('app.current_operation',true) IS DISTINCT FROM 'ecommerce.purchases.orders.estado' THEN
  RAISE EXCEPTION 'Purchase operation context denied' USING ERRCODE='42501'; END IF;
 -- Same lock order as purchase_write, the suggestion commands and the Finance status command.
 PERFORM 1 FROM organizacion.companies WHERE tenant_id=tenant AND id=p_company FOR UPDATE;
 SELECT * INTO target FROM administracion.documentos
  WHERE tenant_id=tenant AND empresa_id=p_company AND id=p_id AND clase='orden_compra'
  AND origen_sistema='mastererp.purchase-draft.v1';
 IF NOT FOUND THEN RAISE EXCEPTION 'Purchase not found' USING ERRCODE='P0002'; END IF;
 SELECT * INTO manual_row FROM administracion.estados_orden_compra
  WHERE tenant_id=tenant AND empresa_id=p_company AND documento_id=p_id FOR UPDATE;
 current_version:=COALESCE(manual_row.version,0);
 IF p_expected_version IS NOT NULL AND p_expected_version<>current_version THEN
  RAISE EXCEPTION 'Purchase order status version is stale' USING ERRCODE='40001'; END IF;
 previous:=COALESCE(manual_row.estado,ecommerce.purchase_order_read_core(p_company,p_id,1,NULL,NULL)->0->>'estado');
 IF previous IS DISTINCT FROM p_estado OR manual_row.id IS NULL THEN
  IF manual_row.id IS NULL THEN
   INSERT INTO administracion.estados_orden_compra(tenant_id,empresa_id,sucursal_id,documento_id,estado,actualizado_por,actualizado_en)
    VALUES(tenant,p_company,target.sucursal_id,p_id,p_estado,actor,transaction_timestamp());
  ELSE
   UPDATE administracion.estados_orden_compra SET estado=p_estado,actualizado_por=actor,actualizado_en=transaction_timestamp(),
    version=version+1 WHERE id=manual_row.id;
  END IF;
  INSERT INTO administracion.historial_estados_orden_compra(tenant_id,empresa_id,sucursal_id,documento_id,estado_anterior,estado_nuevo,origen_modulo)
   VALUES(tenant,p_company,target.sucursal_id,p_id,previous,p_estado,'ecommerce');
  INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
   VALUES(tenant,actor,'2.3.7-purchases','documento',p_id,'ecommerce.purchases.orders.estado',correlation,
    jsonb_build_object('empresa_id',p_company,'resultado','succeeded','estado_anterior',previous,'estado_nuevo',p_estado,'origen_modulo','ecommerce'));
 END IF;
 RETURN ecommerce.purchase_order_read_core(p_company,p_id,1,NULL,NULL)->0;
END $$;
REVOKE ALL ON FUNCTION ecommerce.purchase_order_status_change(uuid,uuid,text,bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ecommerce.purchase_order_status_change(uuid,uuid,text,bigint) TO mastererp_app;
