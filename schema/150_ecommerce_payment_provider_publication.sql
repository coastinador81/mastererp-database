-- E-commerce publishes connected payment providers per store; NEXUS remains connection authority.
CREATE OR REPLACE FUNCTION ventas_digitales.proveedores_pago_publicables(p_empresa uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,integraciones,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();operation text:=NULLIF(current_setting('app.current_operation',true),'');
BEGIN
 IF p_empresa IS NULL OR operation NOT IN('digital_sales.ecommerce.read','digital_sales.ecommerce.configure') THEN
  RAISE EXCEPTION 'Invalid provider publication query' USING ERRCODE='22023';END IF;
 IF plataforma.has_current_tenant_capability('digital_sales.ecommerce',
  CASE operation WHEN 'digital_sales.ecommerce.read' THEN 'digital_sales.ecommerce.read' ELSE 'digital_sales.ecommerce.write' END,
  p_empresa) IS NOT TRUE THEN RAISE EXCEPTION 'Provider publication denied' USING ERRCODE='42501';END IF;
 RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('provider_code',lower(current.provider_code),
  'status',current.status,'charges_enabled',current.charges_enabled,'payouts_enabled',current.payouts_enabled,
  'requirements_due_count',current.requirements_due_count,'updated_at',current.updated_at) ORDER BY current.provider_code)
 FROM (SELECT DISTINCT ON(provider_code) provider_code,status,charges_enabled,payouts_enabled,
        requirements_due_count,updated_at FROM integraciones.proveedor_onboardings
       WHERE tenant_id=tenant AND empresa_id=p_empresa ORDER BY provider_code,created_at DESC) current), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION ventas_digitales.validar_proveedores_pago_tienda()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,integraciones,pg_temp AS $$
DECLARE provider record;
BEGIN
 FOR provider IN SELECT upper(key) code,value config FROM jsonb_each(CASE
  WHEN jsonb_typeof(NEW.configuracion->'paymentProviders')='object'
  THEN NEW.configuracion->'paymentProviders' ELSE '{}'::jsonb END)
 LOOP
  IF jsonb_typeof(provider.config)<>'object' OR provider.config-'enabled'<> '{}'::jsonb
   OR jsonb_typeof(provider.config->'enabled')<>'boolean' THEN
   RAISE EXCEPTION 'Invalid store payment provider configuration' USING ERRCODE='22023';END IF;
  IF (provider.config->>'enabled')::boolean AND COALESCE((
   SELECT p.status='CONNECTED' AND p.charges_enabled
   FROM integraciones.proveedor_onboardings p WHERE p.tenant_id=NEW.tenant_id
    AND p.empresa_id=NEW.empresa_id AND p.provider_code=provider.code
   ORDER BY p.created_at DESC LIMIT 1),false) IS NOT TRUE
  THEN RAISE EXCEPTION 'Payment provider unavailable' USING ERRCODE='23514';END IF;
 END LOOP;
 RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS tiendas_payment_provider_publication ON ventas_digitales.tiendas;
CREATE TRIGGER tiendas_payment_provider_publication BEFORE INSERT OR UPDATE OF configuracion
 ON ventas_digitales.tiendas FOR EACH ROW EXECUTE FUNCTION ventas_digitales.validar_proveedores_pago_tienda();

REVOKE ALL ON FUNCTION ventas_digitales.proveedores_pago_publicables(uuid),
 ventas_digitales.validar_proveedores_pago_tienda() FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION ventas_digitales.proveedores_pago_publicables(uuid) TO mastererp_app;
