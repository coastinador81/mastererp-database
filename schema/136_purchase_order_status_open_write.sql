-- 136: TEMP, anyone authenticated in the company may change a purchase-order status.
-- Keeps JWT / tenant / company scope, the operation context, the actor, the correlation and
-- the optimistic version check. Skips administration.purchases.write and catalog.inventory.write
-- at company and node level. Still requires administration.purchases.read (needed to return
-- purchase_read). Replaces the body of administracion.purchase_order_status_change from 135;
-- purchase_order_status_set and the Inventory wrappers keep calling it.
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
 -- TEMP: todos los usuarios pueden cambiar estado.
 -- Write capabilities (administration.purchases.write / catalog.inventory.write) and the
 -- node-level write check are skipped. JWT authentication and tenant/company scoping remain.
 -- administration.purchases.read is still required so this function can return purchase_read.
 IF p_company IS NULL OR plataforma.has_current_tenant_capability('erp.finance','administration.purchases.read',p_company) IS NOT TRUE THEN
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

