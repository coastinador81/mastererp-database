-- Single source of truth for purchase-order status, shared by Finance (Compras, Órdenes de compra,
-- Sugerencias) and Inventory (Recepciones). For now anyone with permission may move an order to any
-- state; Completada is set manually from Inventory. Optimistic concurrency uses estados_orden_compra.version.
-- Inventory's earlier operaciones.orden_compra_recepcion_estado (masculine values, no tenant scope, no
-- history) is migrated here when present, kept as *_legacy and replaced by a read-only compatibility view;
-- its two functions stay with the same signatures as wrappers over the unified table.

ALTER TABLE administracion.historial_estados_orden_compra
 ADD COLUMN IF NOT EXISTS origen_modulo text NOT NULL DEFAULT 'finanzas';
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM pg_constraint WHERE conname='historial_estados_orden_compra_origen_modulo_check'
  AND conrelid='administracion.historial_estados_orden_compra'::regclass) THEN
  ALTER TABLE administracion.historial_estados_orden_compra ADD CONSTRAINT historial_estados_orden_compra_origen_modulo_check
   CHECK(origen_modulo IN ('finanzas','inventario','migracion'));
 END IF;
END $$;

-- Canonical (feminine) value for any spelling used by Finance, Inventory or English clients; NULL if unknown.
CREATE OR REPLACE FUNCTION administracion.estado_orden_compra_normalizar(p_value text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT CASE replace(replace(replace(lower(btrim(COALESCE(p_value,''))),'á','a'),'ó','o'),' ','_')
  WHEN 'borrador' THEN 'borrador' WHEN 'draft' THEN 'borrador'
  WHEN 'aprobada' THEN 'aprobada' WHEN 'aprobado' THEN 'aprobada' WHEN 'approved' THEN 'aprobada'
  WHEN 'enviada' THEN 'enviada' WHEN 'enviado' THEN 'enviada' WHEN 'sent' THEN 'enviada' WHEN 'issued' THEN 'enviada'
  WHEN 'transito' THEN 'transito' WHEN 'en_transito' THEN 'transito' WHEN 'in_transit' THEN 'transito'
  WHEN 'recepcion' THEN 'recepcion' WHEN 'en_recepcion' THEN 'recepcion' WHEN 'receiving' THEN 'recepcion' WHEN 'partial_receipt' THEN 'recepcion'
  WHEN 'recibida' THEN 'recibida' WHEN 'recibido' THEN 'recibida' WHEN 'received' THEN 'recibida'
  WHEN 'completada' THEN 'completada' WHEN 'completado' THEN 'completada' WHEN 'completed' THEN 'completada'
  ELSE NULL END;
$$;
-- Legacy Inventory spelling (aprobado/enviado/completado), only for the compatibility wrappers and view.
CREATE OR REPLACE FUNCTION operaciones.recepcion_estado_masculino(p_value text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT CASE p_value WHEN 'aprobada' THEN 'aprobado' WHEN 'enviada' THEN 'enviado' WHEN 'completada' THEN 'completado' ELSE p_value END;
$$;
REVOKE ALL ON FUNCTION administracion.estado_orden_compra_normalizar(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.estado_orden_compra_normalizar(text) TO mastererp_app;
REVOKE ALL ON FUNCTION operaciones.recepcion_estado_masculino(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.recepcion_estado_masculino(text) TO mastererp_app;

-- Same reader as 134, now also exposing estado_version (0 while the order has no stored status).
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

-- Unified status command. p_origen selects the caller's operation context and audit module:
--  finanzas   -> app.current_operation 'administracion.documento.orden_compra.estado'
--  inventario -> app.current_operation 'operations.inventory.receipts.update'
-- Authorization: administration.purchases.read on the company, plus administration.purchases.write
-- (company and node) or, for Inventory, catalog.inventory.write (company and node).
-- Any state may follow any state. p_expected_version (NULL = skip) must match estado_version.
CREATE OR REPLACE FUNCTION administracion.purchase_order_status_change(
 p_company uuid,p_id uuid,p_estado text,p_expected_version bigint DEFAULT NULL,p_origen text DEFAULT 'finanzas')
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,plataforma,organizacion,auditoria,pg_temp AS $$
DECLARE actor uuid:=plataforma.current_app_user_id(); tenant uuid:=plataforma.current_app_tenant_id();
 operation text; module_code text; target administracion.documentos%ROWTYPE;
 manual_row administracion.estados_orden_compra%ROWTYPE; previous text; current_version bigint; correlation uuid; raw text;
BEGIN
 IF p_id IS NULL OR p_estado IS NULL OR p_origen IS NULL OR p_origen NOT IN ('finanzas','inventario')
 OR p_estado NOT IN ('borrador','enviada','recibida','aprobada','transito','recepcion','completada')
 OR (p_expected_version IS NOT NULL AND p_expected_version<0) THEN
  RAISE EXCEPTION 'Invalid purchase input' USING ERRCODE='22023'; END IF;
 operation:=CASE p_origen WHEN 'finanzas' THEN 'administracion.documento.orden_compra.estado' ELSE 'operations.inventory.receipts.update' END;
 module_code:=CASE p_origen WHEN 'finanzas' THEN '2.2.1-administration' ELSE '2.1.1-inventory' END;
 IF p_company IS NULL OR plataforma.has_current_tenant_capability('erp.finance','administration.purchases.read',p_company) IS NOT TRUE
 OR (plataforma.has_current_tenant_capability('erp.finance','administration.purchases.write',p_company) IS NOT TRUE
  AND (p_origen<>'inventario' OR plataforma.has_current_tenant_capability('erp.catalog','catalog.inventory.write',p_company) IS NOT TRUE)) THEN
  RAISE EXCEPTION 'Purchase access denied' USING ERRCODE='42501'; END IF;
 raw:=NULLIF(current_setting('app.correlation_id',true),'');
 correlation:=CASE WHEN raw ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN raw::uuid END;
 IF correlation IS NULL OR actor IS NULL OR current_setting('app.current_operation',true) IS DISTINCT FROM operation THEN
  RAISE EXCEPTION 'Purchase operation context denied' USING ERRCODE='42501'; END IF;
 -- Same lock order as purchase_write and the suggestion commands.
 PERFORM 1 FROM organizacion.companies WHERE tenant_id=tenant AND id=p_company FOR UPDATE;
 SELECT * INTO target FROM administracion.documentos
  WHERE tenant_id=tenant AND empresa_id=p_company AND id=p_id AND clase='orden_compra'
  AND origen_sistema='mastererp.purchase-draft.v1';
 IF NOT FOUND THEN RAISE EXCEPTION 'Purchase not found' USING ERRCODE='P0002'; END IF;
 IF plataforma.has_current_tenant_capability('erp.finance','administration.purchases.write',p_company,target.sucursal_id) IS NOT TRUE
 AND (p_origen<>'inventario' OR plataforma.has_current_tenant_capability('erp.catalog','catalog.inventory.write',p_company,target.sucursal_id) IS NOT TRUE) THEN
  RAISE EXCEPTION 'Purchase node access denied' USING ERRCODE='42501'; END IF;
 SELECT * INTO manual_row FROM administracion.estados_orden_compra
  WHERE tenant_id=tenant AND empresa_id=p_company AND documento_id=p_id FOR UPDATE;
 current_version:=COALESCE(manual_row.version,0);
 IF p_expected_version IS NOT NULL AND p_expected_version<>current_version THEN
  RAISE EXCEPTION 'Purchase order status version is stale' USING ERRCODE='40001'; END IF;
 previous:=COALESCE(manual_row.estado,administracion.purchase_read(p_company,'orden_compra',p_id)->>'estado');
 IF previous IS DISTINCT FROM p_estado OR manual_row.id IS NULL THEN
  IF manual_row.id IS NULL THEN
   INSERT INTO administracion.estados_orden_compra(tenant_id,empresa_id,sucursal_id,documento_id,estado,actualizado_por,actualizado_en)
    VALUES(tenant,p_company,target.sucursal_id,p_id,p_estado,actor,transaction_timestamp());
  ELSE
   UPDATE administracion.estados_orden_compra SET estado=p_estado,actualizado_por=actor,actualizado_en=transaction_timestamp(),
    version=version+1 WHERE id=manual_row.id;
  END IF;
  INSERT INTO administracion.historial_estados_orden_compra(tenant_id,empresa_id,sucursal_id,documento_id,estado_anterior,estado_nuevo,origen_modulo)
   VALUES(tenant,p_company,target.sucursal_id,p_id,previous,p_estado,p_origen);
  INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
   VALUES(tenant,actor,module_code,'documento',p_id,operation,correlation,
    jsonb_build_object('empresa_id',p_company,'resultado','succeeded','estado_anterior',previous,'estado_nuevo',p_estado,'origen_modulo',p_origen));
 END IF;
 RETURN administracion.purchase_read(p_company,'orden_compra',p_id);
END $$;
REVOKE ALL ON FUNCTION administracion.purchase_order_status_change(uuid,uuid,text,bigint,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.purchase_order_status_change(uuid,uuid,text,bigint,text) TO mastererp_app;

-- Finance's 133 command keeps its signature and contract.
CREATE OR REPLACE FUNCTION administracion.purchase_order_status_set(p_company uuid,p_id uuid,p_estado text)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,administracion,pg_temp AS $$
 SELECT administracion.purchase_order_status_change(p_company,p_id,p_estado,NULL,'finanzas');
$$;
REVOKE ALL ON FUNCTION administracion.purchase_order_status_set(uuid,uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.purchase_order_status_set(uuid,uuid,text) TO mastererp_app;

-- Inventory compatibility wrappers: same signatures and masculine {status, version} as before.
CREATE OR REPLACE FUNCTION operaciones.recepcion_orden_estado_leer(p_company_id uuid,p_purchase_order_id uuid,p_finance_status text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,operaciones,administracion,plataforma,pg_temp AS $$
DECLARE v_estado text; v_version bigint;
BEGIN
 IF p_company_id IS NULL OR plataforma.has_current_tenant_capability('erp.finance','administration.purchases.read',p_company_id) IS NOT TRUE THEN
  RAISE EXCEPTION 'Purchase access denied' USING ERRCODE='42501'; END IF;
 SELECT estado,version INTO v_estado,v_version FROM administracion.estados_orden_compra
  WHERE tenant_id=plataforma.current_app_tenant_id() AND empresa_id=p_company_id AND documento_id=p_purchase_order_id;
 IF NOT FOUND THEN
  v_estado:=COALESCE(administracion.estado_orden_compra_normalizar(p_finance_status),lower(COALESCE(p_finance_status,'')));
  v_version:=0;
 END IF;
 RETURN jsonb_build_object('status',operaciones.recepcion_estado_masculino(v_estado),'version',v_version);
END $$;

CREATE OR REPLACE FUNCTION operaciones.recepcion_orden_estado_actualizar(
 p_company_id uuid,p_purchase_order_id uuid,p_current_status text,p_status text,p_expected_version bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,administracion,pg_temp AS $$
DECLARE v_estado text:=administracion.estado_orden_compra_normalizar(p_status); result jsonb;
BEGIN
 -- p_current_status is accepted for compatibility; transitions are free and concurrency is the version check.
 IF v_estado IS NULL THEN RAISE EXCEPTION 'Invalid receipt status' USING ERRCODE='22023'; END IF;
 result:=administracion.purchase_order_status_change(p_company_id,p_purchase_order_id,v_estado,p_expected_version,'inventario');
 RETURN jsonb_build_object('status',operaciones.recepcion_estado_masculino(result->>'estado'),'version',(result->>'estado_version')::bigint);
END $$;
REVOKE ALL ON FUNCTION operaciones.recepcion_orden_estado_leer(uuid,uuid,text) FROM PUBLIC;
REVOKE ALL ON FUNCTION operaciones.recepcion_orden_estado_actualizar(uuid,uuid,text,text,bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.recepcion_orden_estado_leer(uuid,uuid,text) TO mastererp_app;
GRANT EXECUTE ON FUNCTION operaciones.recepcion_orden_estado_actualizar(uuid,uuid,text,text,bigint) TO mastererp_app;

-- One-off importer for Inventory's legacy table shape (company_id, purchase_order_id, status, version,
-- updated_by, updated_at). Each row runs under its own tenant/actor/correlation so row protection and
-- audit triggers apply (rows restart at version 1 with server timestamps; the original values stay in
-- *_legacy). Orders that no longer exist or have no active actor are skipped and counted.
-- A newer legacy value wins over an older unified one. Owner-only (not granted to mastererp_app).
CREATE OR REPLACE FUNCTION administracion.purchase_order_status_import_legacy(p_source regclass)
RETURNS jsonb LANGUAGE plpgsql SET search_path=pg_catalog,administracion,plataforma,organizacion,pg_temp AS $$
DECLARE r record; v_estado text; v_tenant uuid; v_sucursal uuid; v_actor uuid; v_previous text;
 manual_row administracion.estados_orden_compra%ROWTYPE; migrated integer:=0; updated integer:=0; skipped integer:=0;
 saved_tenant text:=current_setting('app.current_tenant_id',true); saved_user text:=current_setting('app.current_user_id',true);
 saved_correlation text:=current_setting('app.correlation_id',true);
BEGIN
 FOR r IN EXECUTE format('SELECT company_id,purchase_order_id,status,version,updated_by,updated_at FROM %s ORDER BY updated_at,purchase_order_id',p_source) LOOP
  v_estado:=administracion.estado_orden_compra_normalizar(r.status);
  SELECT d.tenant_id,d.sucursal_id,COALESCE(
    (SELECT ut.user_id FROM plataforma.user_tenants ut JOIN plataforma.users u ON u.id=ut.user_id
      WHERE ut.tenant_id=d.tenant_id AND ut.user_id=r.updated_by AND ut.status='active' AND u.status='active'),
    (SELECT ut.user_id FROM plataforma.user_tenants ut JOIN plataforma.users u ON u.id=ut.user_id
      WHERE ut.tenant_id=d.tenant_id AND ut.user_id=d.creado_por AND ut.status='active' AND u.status='active'))
   INTO v_tenant,v_sucursal,v_actor
   FROM administracion.documentos d JOIN organizacion.companies c ON c.id=d.empresa_id AND c.tenant_id=d.tenant_id
   WHERE d.empresa_id=r.company_id AND d.id=r.purchase_order_id AND d.clase='orden_compra'
   AND d.origen_sistema='mastererp.purchase-draft.v1';
  IF v_estado IS NULL OR v_tenant IS NULL OR v_actor IS NULL THEN
   skipped:=skipped+1; RAISE NOTICE 'Legacy receipt status skipped: company % order % status %',r.company_id,r.purchase_order_id,r.status;
   CONTINUE; END IF;
  PERFORM set_config('app.current_tenant_id',v_tenant::text,true),set_config('app.current_user_id',v_actor::text,true),
   set_config('app.correlation_id',gen_random_uuid()::text,true);
  BEGIN
   SELECT * INTO manual_row FROM administracion.estados_orden_compra
    WHERE tenant_id=v_tenant AND empresa_id=r.company_id AND documento_id=r.purchase_order_id FOR UPDATE;
   IF manual_row.id IS NULL THEN
    SELECT CASE WHEN s.estado='aprobada' THEN 'enviada' ELSE 'borrador' END INTO v_previous
     FROM (SELECT NULL) x LEFT JOIN LATERAL (SELECT estado FROM administracion.sugerencias_compra s
      WHERE s.tenant_id=v_tenant AND s.empresa_id=r.company_id AND s.orden_compra_id=r.purchase_order_id LIMIT 1) s ON true;
    INSERT INTO administracion.estados_orden_compra(tenant_id,empresa_id,sucursal_id,documento_id,estado,actualizado_por,actualizado_en)
     VALUES(v_tenant,r.company_id,v_sucursal,r.purchase_order_id,v_estado,v_actor,transaction_timestamp());
    migrated:=migrated+1;
   ELSIF manual_row.estado IS DISTINCT FROM v_estado AND r.updated_at>COALESCE(manual_row.actualizado_en,manual_row.creado_en) THEN
    v_previous:=manual_row.estado;
    UPDATE administracion.estados_orden_compra SET estado=v_estado,version=version+1,actualizado_por=v_actor,actualizado_en=transaction_timestamp()
     WHERE id=manual_row.id;
    updated:=updated+1;
   ELSE
    skipped:=skipped+1; v_previous:=NULL;
   END IF;
   IF v_previous IS NOT NULL THEN
    INSERT INTO administracion.historial_estados_orden_compra(tenant_id,empresa_id,sucursal_id,documento_id,estado_anterior,estado_nuevo,origen_modulo)
     VALUES(v_tenant,r.company_id,v_sucursal,r.purchase_order_id,v_previous,v_estado,'migracion');
   END IF;
  EXCEPTION WHEN OTHERS THEN
   skipped:=skipped+1; RAISE NOTICE 'Legacy receipt status skipped: company % order % (%)',r.company_id,r.purchase_order_id,SQLERRM;
  END;
  v_previous:=NULL; manual_row:=NULL;
 END LOOP;
 PERFORM set_config('app.current_tenant_id',COALESCE(saved_tenant,''),true),set_config('app.current_user_id',COALESCE(saved_user,''),true),
  set_config('app.correlation_id',COALESCE(saved_correlation,''),true);
 RETURN jsonb_build_object('migrated',migrated,'updated',updated,'skipped',skipped);
END $$;
REVOKE ALL ON FUNCTION administracion.purchase_order_status_import_legacy(regclass) FROM PUBLIC,mastererp_app;

-- Migrate Inventory's legacy table when it exists as a table (not on fresh databases), keep it as *_legacy,
-- then expose the old name as a read-only compatibility view over the unified status.
DO $$ DECLARE kind "char"; result jsonb; BEGIN
 SELECT c.relkind INTO kind FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='operaciones' AND c.relname='orden_compra_recepcion_estado';
 IF kind='r' THEN
  result:=administracion.purchase_order_status_import_legacy('operaciones.orden_compra_recepcion_estado'::regclass);
  RAISE NOTICE 'Legacy receipt status import: %',result;
  IF to_regclass('operaciones.orden_compra_recepcion_estado_legacy') IS NOT NULL THEN
   RAISE EXCEPTION 'operaciones.orden_compra_recepcion_estado_legacy already exists'; END IF;
  ALTER TABLE operaciones.orden_compra_recepcion_estado RENAME TO orden_compra_recepcion_estado_legacy;
  REVOKE ALL ON operaciones.orden_compra_recepcion_estado_legacy FROM PUBLIC,mastererp_app;
 END IF;
END $$;
CREATE OR REPLACE VIEW operaciones.orden_compra_recepcion_estado WITH (security_barrier) AS
 SELECT e.empresa_id AS company_id,e.documento_id AS purchase_order_id,operaciones.recepcion_estado_masculino(e.estado) AS status,
  e.version,COALESCE(e.actualizado_por,e.creado_por) AS updated_by,COALESCE(e.actualizado_en,e.creado_en) AS updated_at
 FROM administracion.estados_orden_compra e;
REVOKE ALL ON operaciones.orden_compra_recepcion_estado FROM PUBLIC,mastererp_app;
