-- Ensure an active supplier selected for a purchase suggestion is available in that company.
-- The profile is created in the same transaction as approval and rolls back on failure.
CREATE OR REPLACE FUNCTION administracion.sugerencia_compra_comando(
 p_company uuid,p_action text,p_id uuid,p_version bigint,p_key text,p_payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,catalogo,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); supplier uuid;
BEGIN
 IF p_action='approve'
 AND plataforma.has_current_tenant_capability('erp.finance','administration.purchases.write',p_company) IS TRUE THEN
  SELECT s.proveedor_id INTO supplier
   FROM administracion.sugerencias_compra s
   JOIN catalogo.proveedores_catalogo c ON (c.tenant_id,c.tercero_id)=(s.tenant_id,s.proveedor_id)
   WHERE s.tenant_id=tenant AND s.empresa_id=p_company AND s.id=p_id AND c.estado='ACTIVE'
    AND plataforma.has_current_tenant_capability('erp.finance','administration.purchases.write',p_company,s.nodo_id) IS TRUE;
  IF supplier IS NOT NULL THEN
   INSERT INTO catalogo.roles_tercero(tenant_id,tercero_id,rol)
    VALUES(tenant,supplier,'proveedor') ON CONFLICT DO NOTHING;
   INSERT INTO administracion.perfiles_tercero(tenant_id,empresa_id,tercero_id,rol)
    VALUES(tenant,p_company,supplier,'proveedor') ON CONFLICT(tenant_id,empresa_id,tercero_id,rol) DO NOTHING;
  END IF;
 END IF;
 IF p_action='update' THEN
  PERFORM administracion.sugerencias_compra_leer(p_company,p_id);
 END IF;
 RETURN administracion.sugerencia_compra_comando_v120(p_company,p_action,p_id,p_version,p_key,p_payload);
END $$;
REVOKE ALL ON FUNCTION administracion.sugerencia_compra_comando(uuid,text,uuid,bigint,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.sugerencia_compra_comando(uuid,text,uuid,bigint,text,jsonb) TO mastererp_app;
