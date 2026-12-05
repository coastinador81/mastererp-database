-- Explicit publication per store; disabling the connection withdraws every affected store.
CREATE OR REPLACE FUNCTION ventas_digitales.validar_proveedores_pago_tienda()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,integraciones,pg_temp AS $$
DECLARE provider record;methods jsonb;available text[];
BEGIN
 FOR provider IN SELECT upper(key) code,value config FROM jsonb_each(CASE
  WHEN jsonb_typeof(NEW.configuracion->'paymentProviders')='object'
  THEN NEW.configuracion->'paymentProviders' ELSE '{}'::jsonb END)
 LOOP
  IF TG_OP='UPDATE' AND NEW.configuracion->'paymentProviders'->lower(provider.code)
   IS NOT DISTINCT FROM OLD.configuracion->'paymentProviders'->lower(provider.code) AND NEW.configuracion->>'currency' IS NOT DISTINCT FROM OLD.configuracion->>'currency' THEN CONTINUE;END IF;
  methods:=provider.config->'methods';
  -- Disabling remains possible after the provider withdraws its published methods.
  IF provider.config->'enabled'='false'::jsonb AND provider.code='PAYPAL'
   AND provider.config=jsonb_build_object('enabled',false,'methods',jsonb_build_object('paypal',false)) THEN
   CONTINUE;
  END IF;
  SELECT COALESCE(array_agg(item.value->>'code'),'{}'::text[]) INTO available
  FROM integraciones.proveedor_onboardings p
  CROSS JOIN LATERAL jsonb_array_elements(p.payment_methods) item(value)
  WHERE p.id=(SELECT id FROM integraciones.proveedor_onboardings WHERE tenant_id=NEW.tenant_id
   AND empresa_id=NEW.empresa_id AND provider_code=provider.code ORDER BY created_at DESC LIMIT 1);
  IF provider.code NOT IN('STRIPE','PAYPAL') OR jsonb_typeof(provider.config)<>'object'
   OR provider.config-ARRAY['enabled','methods']<>'{}'::jsonb
   OR jsonb_typeof(provider.config->'enabled')<>'boolean'
   OR (methods IS NOT NULL AND (jsonb_typeof(methods)<>'object' OR methods-available<>'{}'::jsonb
    OR EXISTS(SELECT 1 FROM jsonb_each(methods) item WHERE jsonb_typeof(item.value)<>'boolean')))
   OR ((provider.config->>'enabled')::boolean AND methods IS NOT NULL AND NOT EXISTS(
       SELECT 1 FROM jsonb_each_text(methods) item WHERE item.value='true')) THEN
   RAISE EXCEPTION 'Invalid store payment provider configuration' USING ERRCODE='22023';END IF;
  IF provider.code='PAYPAL' AND provider.config->'enabled'='true'::jsonb AND (
   COALESCE(NULLIF(NEW.configuracion->>'currency',''),'USD') NOT IN('EUR','USD') OR NOT EXISTS(
    SELECT 1 FROM organizacion.companies c WHERE c.id=NEW.empresa_id AND c.tenant_id=NEW.tenant_id
     AND integraciones.paypal_pais_admitido(c.country_code))) THEN
   RAISE EXCEPTION 'PayPal store jurisdiction unavailable' USING ERRCODE='23514';END IF;
  IF (provider.config->>'enabled')::boolean AND COALESCE((SELECT p.status='CONNECTED' AND p.charges_enabled
    AND (provider.code<>'PAYPAL' OR p.paypal_verified_at IS NOT NULL)
   FROM integraciones.proveedor_onboardings p WHERE p.tenant_id=NEW.tenant_id
    AND p.empresa_id=NEW.empresa_id AND p.provider_code=provider.code
   ORDER BY p.created_at DESC LIMIT 1),false) IS NOT TRUE
  THEN RAISE EXCEPTION 'Payment provider unavailable' USING ERRCODE='23514';END IF;
 END LOOP;
 RETURN NEW;
END $$;


CREATE OR REPLACE FUNCTION integraciones.paypal_tienda_disponible(p_store uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,integraciones,ventas_digitales,organizacion,pg_temp AS $$
 SELECT COALESCE((SELECT t.estado='ACTIVE'
  AND t.configuracion->'paymentProviders'->'paypal'->'enabled'='true'::jsonb
  AND t.configuracion->'paymentProviders'->'paypal'->'methods'->'paypal'='true'::jsonb
  AND COALESCE(NULLIF(t.configuracion->>'currency',''),'USD') IN('EUR','USD')
  AND integraciones.paypal_pais_admitido(c.country_code) AND p.status='CONNECTED' AND p.charges_enabled
  AND p.paypal_verified_at IS NOT NULL
 FROM ventas_digitales.tiendas t JOIN organizacion.companies c ON c.id=t.empresa_id AND c.tenant_id=t.tenant_id
 JOIN integraciones.proveedor_onboardings p ON p.id=(SELECT id FROM integraciones.proveedor_onboardings
  WHERE tenant_id=t.tenant_id AND empresa_id=t.empresa_id AND provider_code='PAYPAL' ORDER BY created_at DESC LIMIT 1)
 WHERE t.id=p_store),false)
$$;
REVOKE ALL ON FUNCTION integraciones.paypal_tienda_disponible(uuid) FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION integraciones.paypal_tiendas_desactivar()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,ventas_digitales,pg_temp AS $$
BEGIN
 IF NEW.provider_code='PAYPAL' AND (NEW.status<>'CONNECTED' OR NOT NEW.charges_enabled) THEN
  UPDATE ventas_digitales.tiendas SET configuracion=jsonb_set(configuracion,'{paymentProviders,paypal}',
   '{"enabled":false,"methods":{"paypal":false}}'::jsonb),version=version+1,actualizado_en=transaction_timestamp()
  WHERE tenant_id=NEW.tenant_id AND empresa_id=NEW.empresa_id
   AND configuracion->'paymentProviders'->'paypal'->'enabled'='true'::jsonb;
 END IF;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS paypal_tiendas_desactivar ON integraciones.proveedor_onboardings;
CREATE TRIGGER paypal_tiendas_desactivar AFTER UPDATE OF status,charges_enabled
 ON integraciones.proveedor_onboardings FOR EACH ROW EXECUTE FUNCTION integraciones.paypal_tiendas_desactivar();
REVOKE ALL ON FUNCTION integraciones.paypal_tiendas_desactivar() FROM PUBLIC,mastererp_app;

-- Guarded forward transition: retain canonical pricing, identity, inventory and idempotency.
DO $transition$
DECLARE definition text;signature regprocedure:=
 'ventas_digitales.checkout_crear(text,text,text,jsonb,jsonb,text,jsonb,character varying,uuid)'::regprocedure;
BEGIN
 definition:=pg_get_functiondef(signature);
 IF position($new$payment_method NOT IN ('cash','pos','mobile','transfer','custom','stripe','paypal')$new$ IN definition)>0 THEN RETURN;END IF;
 IF position($old$payment_method NOT IN ('cash','pos','mobile','transfer','custom','stripe')$old$ IN definition)=0
 OR position($old$IF payment_method='stripe' THEN$old$ IN definition)=0
 OR position($old$payment_method NOT IN ('cash','pos','stripe')$old$ IN definition)=0 THEN
  RAISE EXCEPTION 'Unexpected checkout_crear definition';END IF;
 definition:=replace(definition,$old$payment_method NOT IN ('cash','pos','mobile','transfer','custom','stripe')$old$,
  $new$payment_method NOT IN ('cash','pos','mobile','transfer','custom','stripe','paypal')$new$);
 definition:=replace(definition,$old$payment_method NOT IN ('cash','pos','stripe')$old$,
  $new$payment_method NOT IN ('cash','pos','stripe','paypal')$new$);
 definition:=replace(definition,$old$IF payment_method='stripe' THEN$old$,
 $paypal$IF payment_method='paypal' THEN
  IF integraciones.paypal_tienda_disponible(store.id) IS NOT TRUE THEN
   RAISE EXCEPTION 'PayPal unavailable for store' USING ERRCODE='23514';END IF;
  payment_snapshot:=jsonb_build_object('method','paypal','provider','paypal','status','PENDING_PAYMENT','store_id',store.id);
 ELSIF payment_method='stripe' THEN$paypal$);
 EXECUTE definition;
END $transition$;

-- Internal verified webhook lookup: never exposed as a public cross-tenant endpoint.
CREATE OR REPLACE FUNCTION integraciones.paypal_evento_contexto(p jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,integraciones,ventas_digitales,pg_temp AS $$
DECLARE result jsonb;
BEGIN
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.paypal.webhook'
 OR COALESCE(p->>'capture_id','') !~ '^[A-Z0-9]{5,64}$' THEN
  RAISE EXCEPTION 'Invalid PayPal event lookup' USING ERRCODE='42501';END IF;
 SELECT jsonb_build_object('tenant_id',a.tenant_id,'company_id',a.empresa_id,'store_id',a.tienda_id,
  'order_id',a.pedido_id,'attempt_id',a.id,'provider_account_ref',a.provider_account_ref,
  'external_id',a.provider_session_ref,'amount_minor',a.amount_minor,'currency',a.currency,'domain',t.dominio)
 INTO result FROM integraciones.proveedor_pago_intentos a JOIN ventas_digitales.tiendas t
 ON t.id=a.tienda_id AND t.tenant_id=a.tenant_id AND t.empresa_id=a.empresa_id
 WHERE a.provider_code='PAYPAL' AND ((p->>'external_id' IS NOT NULL AND a.provider_session_ref=p->>'external_id')
  OR (p->>'external_id' IS NULL AND a.provider_capture_ref=p->>'capture_id'));
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION integraciones.paypal_evento_contexto(jsonb) FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION integraciones.paypal_evento_contexto(jsonb) TO mastererp_app;

CREATE OR REPLACE FUNCTION ventas_digitales.paypal_publico(p_domain text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,integraciones,pg_temp AS $$
 SELECT COALESCE((SELECT integraciones.paypal_tienda_disponible(id) FROM ventas_digitales.tiendas
 WHERE dominio=lower(btrim(p_domain)) AND estado='ACTIVE'),false)
$$;
REVOKE ALL ON FUNCTION ventas_digitales.paypal_publico(text) FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION ventas_digitales.paypal_publico(text) TO mastererp_app;
