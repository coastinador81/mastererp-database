-- Canonical administrative store selection per user, tenant and company.
CREATE TABLE IF NOT EXISTS plataforma.user_company_store_preferences(
 tenant_id uuid NOT NULL,
 user_id uuid NOT NULL,
 company_id uuid NOT NULL,
 store_id uuid NOT NULL,
 updated_at timestamptz NOT NULL DEFAULT transaction_timestamp(),
 PRIMARY KEY(tenant_id,user_id,company_id),
 FOREIGN KEY(tenant_id,user_id) REFERENCES plataforma.user_tenants(tenant_id,user_id) ON DELETE CASCADE,
 FOREIGN KEY(tenant_id,company_id,store_id)
  REFERENCES ventas_digitales.tiendas(tenant_id,empresa_id,id) ON DELETE CASCADE
);
ALTER TABLE plataforma.user_company_store_preferences ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON plataforma.user_company_store_preferences FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION ventas_digitales.tienda_preferencia_actual(p_empresa uuid)
RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,plataforma,pg_temp AS $$
DECLARE selected uuid;
BEGIN
 IF plataforma.has_current_tenant_capability(
  'digital_sales.ecommerce','digital_sales.ecommerce.read',p_empresa) IS NOT TRUE THEN
  RAISE EXCEPTION 'Store preference access denied' USING ERRCODE='42501'; END IF;
 SELECT p.store_id INTO selected
 FROM plataforma.user_company_store_preferences p
 JOIN ventas_digitales.tiendas s ON s.tenant_id=p.tenant_id
  AND s.empresa_id=p.company_id AND s.id=p.store_id
 WHERE p.tenant_id=plataforma.current_app_tenant_id()
  AND p.user_id=plataforma.current_app_user_id() AND p.company_id=p_empresa;
 RETURN selected;
END $$;

CREATE OR REPLACE FUNCTION ventas_digitales.tienda_preferencia_guardar(
 p_empresa uuid,p_tienda uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();
 actor uuid:=plataforma.current_app_user_id(); corr uuid;
BEGIN
 IF plataforma.has_current_tenant_capability(
  'digital_sales.ecommerce','digital_sales.ecommerce.read',p_empresa) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'')
  IS DISTINCT FROM 'digital_sales.ecommerce.configure' THEN
  RAISE EXCEPTION 'Store preference access denied' USING ERRCODE='42501'; END IF;
 IF NOT EXISTS(SELECT 1 FROM ventas_digitales.tiendas s
  WHERE s.tenant_id=tenant AND s.empresa_id=p_empresa AND s.id=p_tienda) THEN
  RAISE EXCEPTION 'Store not found' USING ERRCODE='P0002'; END IF;
 INSERT INTO plataforma.user_company_store_preferences(
  tenant_id,user_id,company_id,store_id,updated_at)
 VALUES(tenant,actor,p_empresa,p_tienda,transaction_timestamp())
 ON CONFLICT(tenant_id,user_id,company_id) DO UPDATE
 SET store_id=EXCLUDED.store_id,updated_at=EXCLUDED.updated_at;
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,
  entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.4.2-ecommerce','tienda',p_tienda,
  'digital_sales.ecommerce.store.select',corr,jsonb_build_object('company_id',p_empresa));
 RETURN p_tienda;
END $$;

REVOKE ALL ON FUNCTION ventas_digitales.tienda_preferencia_actual(uuid),
 ventas_digitales.tienda_preferencia_guardar(uuid,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ventas_digitales.tienda_preferencia_actual(uuid),
 ventas_digitales.tienda_preferencia_guardar(uuid,uuid) TO mastererp_app;
