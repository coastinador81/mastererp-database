-- Effective Stripe methods detected by NEXUS. Ecommerce consumes this snapshot
-- without provider credentials or a runtime dependency on Stripe.
ALTER TABLE integraciones.proveedor_onboardings
 ADD COLUMN IF NOT EXISTS payment_methods jsonb NOT NULL DEFAULT '[]'::jsonb;

ALTER TABLE integraciones.proveedor_onboardings
 DROP CONSTRAINT IF EXISTS proveedor_onboardings_payment_methods_check;
ALTER TABLE integraciones.proveedor_onboardings
 ADD CONSTRAINT proveedor_onboardings_payment_methods_check CHECK(
 jsonb_typeof(payment_methods)='array' AND jsonb_array_length(payment_methods)<=32);

-- Compatibility snapshot until the next completion or account event refreshes it.
UPDATE integraciones.proveedor_onboardings SET payment_methods=jsonb_build_array(
 jsonb_build_object('code','card','label','Tarjeta','settlement','synchronous'),
 jsonb_build_object('code','link','label','Link','settlement','synchronous'),
 jsonb_build_object('code','mb_way','label','MB WAY','settlement','asynchronous'))
WHERE provider_code='STRIPE' AND status='CONNECTED' AND payment_methods='[]'::jsonb;

CREATE OR REPLACE FUNCTION integraciones.proveedor_metodos_actualizar(
 p_provider_account_ref text,p_methods jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,pg_temp AS $$
DECLARE operation text:=NULLIF(current_setting('app.current_operation',true),'');
BEGIN
 IF operation NOT IN('integrations.provider_onboarding.complete','integrations.provider_onboarding.webhook')
 OR p_provider_account_ref !~ '^acct_[A-Za-z0-9_]{3,195}$'
 OR jsonb_typeof(p_methods)<>'array' OR jsonb_array_length(p_methods)>32
 OR EXISTS(SELECT 1 FROM jsonb_array_elements(p_methods) item(value) WHERE jsonb_typeof(item.value)<>'object'
  OR item.value-ARRAY['code','label','settlement']<>'{}'::jsonb
  OR item.value->>'code' !~ '^[a-z][a-z0-9_]{1,63}$'
  OR length(item.value->>'label') NOT BETWEEN 1 AND 80
  OR item.value->>'settlement' NOT IN('synchronous','asynchronous'))
 OR (SELECT count(*)<>count(DISTINCT item.value->>'code') FROM jsonb_array_elements(p_methods) item(value))
 THEN RAISE EXCEPTION 'Invalid provider payment methods' USING ERRCODE='22023';END IF;
 UPDATE integraciones.proveedor_onboardings SET payment_methods=p_methods,
  updated_at=transaction_timestamp(),version=version+1
 WHERE id=(SELECT id FROM integraciones.proveedor_onboardings
  WHERE provider_code='STRIPE' AND provider_account_ref=p_provider_account_ref
  ORDER BY created_at DESC LIMIT 1);
 IF NOT FOUND THEN RAISE EXCEPTION 'Provider onboarding not found' USING ERRCODE='P0002';END IF;
END $$;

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
  'requirements_due_count',current.requirements_due_count,'updated_at',current.updated_at,
  'methods',current.payment_methods) ORDER BY current.provider_code)
 FROM (SELECT DISTINCT ON(provider_code) provider_code,status,charges_enabled,payouts_enabled,
        requirements_due_count,updated_at,payment_methods FROM integraciones.proveedor_onboardings
       WHERE tenant_id=tenant AND empresa_id=p_empresa ORDER BY provider_code,created_at DESC) current), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION ventas_digitales.validar_proveedores_pago_tienda()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,integraciones,pg_temp AS $$
DECLARE provider record;methods jsonb;available text[];
BEGIN
 FOR provider IN SELECT upper(key) code,value config FROM jsonb_each(CASE
  WHEN jsonb_typeof(NEW.configuracion->'paymentProviders')='object'
  THEN NEW.configuracion->'paymentProviders' ELSE '{}'::jsonb END)
 LOOP
  methods:=provider.config->'methods';
  SELECT COALESCE(array_agg(item.value->>'code'),'{}'::text[]) INTO available
  FROM integraciones.proveedor_onboardings p
  CROSS JOIN LATERAL jsonb_array_elements(p.payment_methods) item(value)
  WHERE p.id=(SELECT id FROM integraciones.proveedor_onboardings WHERE tenant_id=NEW.tenant_id
   AND empresa_id=NEW.empresa_id AND provider_code=provider.code ORDER BY created_at DESC LIMIT 1);
  IF provider.code<>'STRIPE' OR jsonb_typeof(provider.config)<>'object'
   OR provider.config-ARRAY['enabled','methods']<>'{}'::jsonb
   OR jsonb_typeof(provider.config->'enabled')<>'boolean'
   OR (methods IS NOT NULL AND (jsonb_typeof(methods)<>'object' OR methods-available<>'{}'::jsonb
    OR EXISTS(SELECT 1 FROM jsonb_each(methods) item WHERE jsonb_typeof(item.value)<>'boolean')))
   OR ((provider.config->>'enabled')::boolean AND methods IS NOT NULL AND NOT EXISTS(
       SELECT 1 FROM jsonb_each_text(methods) item WHERE item.value='true')) THEN
   RAISE EXCEPTION 'Invalid store payment provider configuration' USING ERRCODE='22023';END IF;
  IF (provider.config->>'enabled')::boolean AND COALESCE((SELECT p.status='CONNECTED' AND p.charges_enabled
   FROM integraciones.proveedor_onboardings p WHERE p.tenant_id=NEW.tenant_id
    AND p.empresa_id=NEW.empresa_id AND p.provider_code=provider.code
   ORDER BY p.created_at DESC LIMIT 1),false) IS NOT TRUE
  THEN RAISE EXCEPTION 'Payment provider unavailable' USING ERRCODE='23514';END IF;
 END LOOP;
 RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION integraciones.stripe_metodos_tienda(p_dominio text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,integraciones,ventas_digitales,plataforma,pg_temp AS $$
DECLARE config jsonb;methods jsonb;available jsonb;available_codes text[];
BEGIN
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.payment.checkout.start'
 OR length(btrim(p_dominio)) NOT BETWEEN 3 AND 253 THEN
  RAISE EXCEPTION 'Invalid Stripe method query' USING ERRCODE='22023';END IF;
 SELECT t.configuracion->'paymentProviders'->'stripe',p.payment_methods INTO config,available
 FROM ventas_digitales.tiendas t JOIN integraciones.proveedor_onboardings p
 ON p.id=(SELECT id FROM integraciones.proveedor_onboardings WHERE tenant_id=t.tenant_id
  AND empresa_id=t.empresa_id AND provider_code='STRIPE' ORDER BY created_at DESC LIMIT 1)
 WHERE t.tenant_id=plataforma.current_app_tenant_id()
  AND t.dominio=lower(btrim(p_dominio)) AND t.estado='ACTIVE';
 IF config IS NULL OR COALESCE(config->>'enabled','false')<>'true' THEN
  RAISE EXCEPTION 'Stripe is not enabled for store' USING ERRCODE='23514';END IF;
 SELECT COALESCE(array_agg(item.value->>'code'),'{}'::text[]) INTO available_codes
 FROM jsonb_array_elements(COALESCE(available,'[]'::jsonb)) item(value);
 methods:=config->'methods';
 IF methods IS NULL THEN RETURN COALESCE((SELECT jsonb_agg(item.value->>'code' ORDER BY item.value->>'code')
  FROM jsonb_array_elements(COALESCE(available,'[]'::jsonb)) item(value)
  WHERE item.value->>'settlement'='synchronous'),'[]'::jsonb);END IF;
 IF jsonb_typeof(methods)<>'object' OR methods-available_codes<>'{}'::jsonb
 OR EXISTS(SELECT 1 FROM jsonb_each(methods) item WHERE jsonb_typeof(item.value)<>'boolean') THEN
  RAISE EXCEPTION 'Invalid Stripe method configuration' USING ERRCODE='22023';END IF;
 RETURN COALESCE((SELECT jsonb_agg(key ORDER BY key) FROM jsonb_each_text(methods)
  WHERE value='true'),'[]'::jsonb);
END $$;

REVOKE ALL ON FUNCTION integraciones.proveedor_metodos_actualizar(text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION integraciones.proveedor_metodos_actualizar(text,jsonb) TO mastererp_app;
