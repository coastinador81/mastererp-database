-- Narrow currency contract for delivery pricing; no direct company-table grant.
CREATE OR REPLACE FUNCTION transporte.moneda_base_empresa(p_empresa uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,plataforma,organizacion,transporte,pg_temp AS $$
DECLARE currency text;
BEGIN
 IF p_empresa IS NULL OR NOT plataforma.has_current_tenant_capability(
  'erp.transport','transport.delivery_methods.read',p_empresa,NULL) THEN
  RAISE EXCEPTION 'Company currency denied' USING ERRCODE='42501';
 END IF;
 SELECT upper(c.base_currency_code) INTO currency FROM organizacion.companies c
 WHERE c.id=p_empresa AND c.tenant_id=plataforma.current_app_tenant_id() AND c.status='active';
 IF currency IS NULL THEN RAISE EXCEPTION 'Company not found' USING ERRCODE='P0002'; END IF;
 RETURN currency;
END $$;
REVOKE ALL ON FUNCTION transporte.moneda_base_empresa(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION transporte.moneda_base_empresa(uuid) TO mastererp_app;
