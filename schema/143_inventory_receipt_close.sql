-- Close a blind-count receipt through Finance's private invoice API, which
-- receives an object name from the scoped invoice listing before calling here.
CREATE OR REPLACE FUNCTION operaciones.recepcion_conteo_cerrar(
 p_empresa uuid,p_orden uuid,p_version bigint,p_resultado text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,administracion,plataforma,auditoria,pg_temp AS $$
DECLARE
 tenant uuid:=plataforma.current_app_tenant_id();
 actor uuid:=plataforma.current_app_user_id();
 receipt operaciones.recepciones_orden_compra%ROWTYPE;
 purchase jsonb;
 purchase_version bigint;
 different_lines integer;
 missing_lines integer;
 correlation uuid;
BEGIN
 IF p_empresa IS NULL OR p_orden IS NULL OR p_version IS NULL OR p_version<1
 OR p_resultado IS NULL OR p_resultado NOT IN ('completada','incompleta')
 OR current_setting('app.current_operation',true) IS DISTINCT FROM 'operations.inventory.receipts.count.close' THEN
  RAISE EXCEPTION 'Invalid receipt close request' USING ERRCODE='22023';
 END IF;
 PERFORM 1 FROM organizacion.companies WHERE tenant_id=tenant AND id=p_empresa FOR UPDATE;
 SELECT * INTO receipt FROM operaciones.recepciones_orden_compra
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND orden_compra_id=p_orden FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Receipt count not found' USING ERRCODE='P0002'; END IF;
 IF plataforma.has_current_tenant_capability('erp.catalog','catalog.inventory.write',p_empresa,receipt.nodo_id) IS NOT TRUE THEN
  RAISE EXCEPTION 'Inventory write denied' USING ERRCODE='42501';
 END IF;
 IF receipt.estado<>'conteo_registrado' THEN RAISE EXCEPTION 'Receipt count is not ready to close' USING ERRCODE='23514'; END IF;
 IF receipt.version<>p_version THEN RAISE EXCEPTION 'Receipt count version is stale' USING ERRCODE='40001'; END IF;
 SELECT count(*) FILTER (WHERE cantidad_contada IS NULL),
        count(*) FILTER (WHERE cantidad_contada IS NOT NULL AND cantidad_contada<>cantidad_ordenada)
  INTO missing_lines,different_lines
  FROM operaciones.recepcion_orden_compra_lineas
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND recepcion_id=receipt.id;
 IF missing_lines>0 THEN RAISE EXCEPTION 'Receipt count is incomplete' USING ERRCODE='23514'; END IF;
 IF p_resultado='completada' AND different_lines>0 THEN
  RAISE EXCEPTION 'Receipt still has quantity differences' USING ERRCODE='23514';
 END IF;
 IF p_resultado='incompleta' AND different_lines=0 THEN
  RAISE EXCEPTION 'Receipt has no unresolved quantity differences' USING ERRCODE='23514';
 END IF;
 IF p_resultado='completada' THEN
  purchase:=administracion.purchase_read(p_empresa,'orden_compra',p_orden,1,NULL);
  purchase_version:=COALESCE((purchase->>'estado_version')::bigint,0);
  PERFORM set_config('app.current_operation','operations.inventory.receipts.update',true);
  PERFORM administracion.purchase_order_status_change(p_empresa,p_orden,'completada',purchase_version,'inventario');
  PERFORM set_config('app.current_operation','operations.inventory.receipts.count.close',true);
 END IF;
 UPDATE operaciones.recepciones_orden_compra
  SET estado=p_resultado,version=version+1,actualizado_por=actor,actualizado_en=transaction_timestamp()
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=receipt.id;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.1.1-inventory','orden_compra_recepcion',receipt.id,
  'operations.inventory.receipts.count.close',correlation,
  jsonb_build_object('empresa_id',p_empresa,'orden_compra_id',p_orden,'nodo_id',receipt.nodo_id,
   'resultado',p_resultado,'lineas_con_diferencia',different_lines,'version',receipt.version+1));
 RETURN operaciones.recepcion_conteo_serializar(p_empresa,p_orden);
END $$;
REVOKE ALL ON FUNCTION operaciones.recepcion_conteo_cerrar(uuid,uuid,bigint,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.recepcion_conteo_cerrar(uuid,uuid,bigint,text) TO mastererp_app;
