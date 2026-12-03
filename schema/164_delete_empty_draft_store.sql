-- Permanently delete an unused draft store while preserving commercial history.
CREATE OR REPLACE FUNCTION ventas_digitales.tienda_borrador_eliminar(
 p_empresa uuid,p_tienda uuid,p_version bigint,p_confirmacion text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,integraciones,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();
 actor uuid:=plataforma.current_app_user_id();store ventas_digitales.tiendas%ROWTYPE;
 corr uuid;result jsonb;
BEGIN
 SELECT * INTO store FROM ventas_digitales.tiendas
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_tienda FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Store not found' USING ERRCODE='P0002';END IF;
 IF plataforma.has_current_tenant_capability(
  'digital_sales.ecommerce','digital_sales.ecommerce.write',p_empresa,store.nodo_id) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'')
  IS DISTINCT FROM 'digital_sales.ecommerce.configure' THEN
  RAISE EXCEPTION 'Store deletion denied' USING ERRCODE='42501';END IF;
 IF store.version<>p_version THEN
  RAISE EXCEPTION 'Stale store version' USING ERRCODE='40001';END IF;
 IF store.estado<>'DRAFT' THEN
  RAISE EXCEPTION 'Only an unused draft store can be deleted' USING ERRCODE='55000';END IF;
 IF p_confirmacion IS DISTINCT FROM store.nombre THEN
  RAISE EXCEPTION 'Store name confirmation does not match' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM ventas_digitales.cliente_invitaciones
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND tienda_id=p_tienda)
 OR EXISTS(SELECT 1 FROM integraciones.proveedor_pago_intentos
  WHERE tenant_id=tenant AND empresa_id=p_empresa AND tienda_id=p_tienda)
 OR EXISTS(SELECT 1 FROM auditoria.events
  WHERE tenant_id=tenant AND action='digital_sales.storefront.checkout'
   AND metadata->>'tienda_id'=p_tienda::text) THEN
  RAISE EXCEPTION 'Store has commercial activity' USING ERRCODE='55000';END IF;
 result:=jsonb_build_object('id',store.id,'name',store.nombre,'domain',store.dominio,
  'deleted',true);
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,
  entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.4.2-ecommerce','tienda',store.id,
  'digital_sales.ecommerce.store.delete',corr,
  jsonb_build_object('company_id',p_empresa,'name',store.nombre,'domain',store.dominio));
 DELETE FROM ventas_digitales.tiendas
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_tienda;
 RETURN result;
END $$;

REVOKE ALL ON FUNCTION ventas_digitales.tienda_borrador_eliminar(uuid,uuid,bigint,text)
 FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ventas_digitales.tienda_borrador_eliminar(uuid,uuid,bigint,text)
 TO mastererp_app;
