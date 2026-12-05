-- Country/currency policy for canonical payment attempts; no currency conversion.
-- Stripe presentment support is checked against live Country Specs by NEXUS.
-- PayPal: https://developer.paypal.com/reference/currency-codes
CREATE OR REPLACE FUNCTION integraciones.paypal_moneda_admitida(country text,currency text)
RETURNS boolean LANGUAGE sql IMMUTABLE
SET search_path=pg_catalog,integraciones,pg_temp AS $$
 SELECT COALESCE(integraciones.paypal_pais_admitido(country) AND currency=ANY(
  string_to_array('AUD BRL CAD CNY CZK DKK EUR HKD HUF ILS JPY MYR MXN TWD NZD NOK PHP PLN GBP SGD SEK CHF THB USD',' '))
  AND CASE currency WHEN 'BRL' THEN country='BR' WHEN 'CNY' THEN country='CN'
   WHEN 'MYR' THEN country='MY' ELSE true END,false)
$$;

CREATE OR REPLACE FUNCTION integraciones.pago_factor(provider text,currency text)
RETURNS integer LANGUAGE plpgsql IMMUTABLE
SET search_path=pg_catalog,pg_temp AS $$
BEGIN
 IF provider NOT IN('STRIPE','PAYPAL') OR provider IS NULL OR currency IS NULL OR currency !~ '^[A-Z]{3}$'
 THEN RAISE EXCEPTION 'Invalid payment denomination' USING ERRCODE='22023';END IF;
 IF provider='PAYPAL' AND currency IN('HUF','JPY','TWD') THEN RETURN 1;END IF;
 IF provider='STRIPE' AND currency=ANY(string_to_array('BIF CLP DJF GNF JPY KMF KRW MGA PYG RWF VND VUV XAF XOF XPF',' '))
 THEN RETURN 1;END IF;
 IF provider='STRIPE' AND currency IN('BHD','JOD','KWD','OMR','TND') THEN RETURN 1000;END IF;
 RETURN 100;
END $$;

CREATE OR REPLACE FUNCTION integraciones.pago_unidades(provider text,currency text,amount numeric)
RETURNS bigint LANGUAGE plpgsql IMMUTABLE
SET search_path=pg_catalog,integraciones,pg_temp AS $$
DECLARE units numeric:=amount*integraciones.pago_factor(provider,currency);
BEGIN
 IF amount IS NULL OR amount<=0 OR amount::text IN('NaN','Infinity','-Infinity') OR units<>trunc(units)
 OR (provider='STRIPE' AND currency IN('ISK','UGX') AND amount<>trunc(amount))
 OR (provider='STRIPE' AND currency IN('BHD','JOD','KWD','OMR','TND') AND mod(units,10)<>0)
 THEN RAISE EXCEPTION 'Amount cannot be represented by provider' USING ERRCODE='22023';END IF;
 RETURN units::bigint;
END $$;
REVOKE ALL ON FUNCTION integraciones.paypal_moneda_admitida(text,text),
 integraciones.pago_factor(text,text),integraciones.pago_unidades(text,text,numeric) FROM PUBLIC,mastererp_app;

-- Preserve the existing authorization, locks, idempotency and financial lifecycle.
-- Fail deployment rather than silently patch an unknown function definition.
DO $transition$
DECLARE definition text;signature regprocedure:='integraciones.stripe_checkout_iniciar(text,text,text,uuid,character varying)'::regprocedure;
BEGIN
 definition:=pg_get_functiondef(signature);
 IF position($marker$pago_unidades('STRIPE'$marker$ IN definition)>0 THEN RETURN;END IF;
 IF position($old$IF purchase.moneda<>'EUR' THEN RAISE EXCEPTION 'Unsupported Stripe currency' USING ERRCODE='22023';END IF;$old$ IN definition)=0 THEN RAISE EXCEPTION 'Unexpected definition: integraciones.stripe_checkout_iniciar(text,text,text,uuid,character varying)';END IF;
 definition:=replace(definition,$old$IF purchase.moneda<>'EUR' THEN RAISE EXCEPTION 'Unsupported Stripe currency' USING ERRCODE='22023';END IF;$old$,$new$-- Country Specs verifies presentment support before any provider charge.$new$);
 IF position($old$amount_value:=round(purchase.total*100);$old$ IN definition)=0 THEN RAISE EXCEPTION 'Unexpected definition: integraciones.stripe_checkout_iniciar(text,text,text,uuid,character varying)';END IF;
 definition:=replace(definition,$old$amount_value:=round(purchase.total*100);$old$,$new$amount_value:=integraciones.pago_unidades('STRIPE',purchase.moneda,purchase.total);$new$);
 IF position($old$'provider_account_ref',attempt.provider_account_ref,'domain',store.dominio$old$ IN definition)=0 THEN RAISE EXCEPTION 'Unexpected definition: integraciones.stripe_checkout_iniciar(text,text,text,uuid,character varying)';END IF;
 definition:=replace(definition,$old$'provider_account_ref',attempt.provider_account_ref,'domain',store.dominio$old$,$new$'country_code',(SELECT country_code FROM organizacion.companies WHERE id=store.empresa_id AND tenant_id=tenant),
  'provider_account_ref',attempt.provider_account_ref,'domain',store.dominio$new$);
 EXECUTE definition;
END $transition$;

DO $transition$
DECLARE definition text;signature regprocedure:='integraciones.paypal_pago(text,jsonb)'::regprocedure;
BEGIN
 definition:=pg_get_functiondef(signature);
 IF position($marker$pago_unidades('PAYPAL'$marker$ IN definition)>0 THEN RETURN;END IF;
 IF position($old$round(purchase.total*100)$old$ IN definition)=0 THEN RAISE EXCEPTION 'Unexpected definition: integraciones.paypal_pago(text,jsonb)';END IF;
 definition:=replace(definition,$old$round(purchase.total*100)$old$,$new$integraciones.pago_unidades('PAYPAL',purchase.moneda,purchase.total)$new$);
 IF position($old$purchase.moneda NOT IN('EUR','USD')$old$ IN definition)=0 THEN RAISE EXCEPTION 'Unexpected definition: integraciones.paypal_pago(text,jsonb)';END IF;
 definition:=replace(definition,$old$purchase.moneda NOT IN('EUR','USD')$old$,$new$NOT EXISTS(SELECT 1 FROM organizacion.companies company WHERE company.id=store.empresa_id
    AND company.tenant_id=tenant AND integraciones.paypal_moneda_admitida(company.country_code,purchase.moneda))$new$);
 EXECUTE definition;
END $transition$;

DO $transition$
DECLARE definition text;signature regprocedure:='integraciones.paypal_captura_aplicar(jsonb)'::regprocedure;
BEGIN
 definition:=pg_get_functiondef(signature);
 IF position($marker$pago_factor('PAYPAL'$marker$ IN definition)>0 THEN RETURN;END IF;
 IF position($old$a.amount_minor/100.0$old$ IN definition)=0 THEN RAISE EXCEPTION 'Unexpected definition: integraciones.paypal_captura_aplicar(jsonb)';END IF;
 definition:=replace(definition,$old$a.amount_minor/100.0$old$,$new$a.amount_minor::numeric/integraciones.pago_factor('PAYPAL',a.currency)$new$);
 EXECUTE definition;
END $transition$;

DO $transition$
DECLARE definition text;signature regprocedure:='ventas_digitales.validar_proveedores_pago_tienda()'::regprocedure;
BEGIN
 definition:=pg_get_functiondef(signature);
 IF position($marker$integraciones.paypal_moneda_admitida$marker$ IN definition)>0 THEN RETURN;END IF;
 IF position($old$COALESCE(NULLIF(NEW.configuracion->>'currency',''),'USD') NOT IN('EUR','USD') OR NOT EXISTS($old$ IN definition)=0 THEN RAISE EXCEPTION 'Unexpected definition: ventas_digitales.validar_proveedores_pago_tienda()';END IF;
 definition:=replace(definition,$old$COALESCE(NULLIF(NEW.configuracion->>'currency',''),'USD') NOT IN('EUR','USD') OR NOT EXISTS($old$,$new$NOT EXISTS($new$);
 IF position($old$AND integraciones.paypal_pais_admitido(c.country_code)$old$ IN definition)=0 THEN RAISE EXCEPTION 'Unexpected definition: ventas_digitales.validar_proveedores_pago_tienda()';END IF;
 definition:=replace(definition,$old$AND integraciones.paypal_pais_admitido(c.country_code)$old$,$new$AND integraciones.paypal_moneda_admitida(c.country_code,COALESCE(NULLIF(NEW.configuracion->>'currency',''),'USD'))$new$);
 EXECUTE definition;
END $transition$;

DO $transition$
DECLARE definition text;signature regprocedure:='integraciones.paypal_tienda_disponible(uuid)'::regprocedure;
BEGIN
 definition:=pg_get_functiondef(signature);
 IF position($marker$integraciones.paypal_moneda_admitida$marker$ IN definition)>0 THEN RETURN;END IF;
 IF position($old$AND COALESCE(NULLIF(t.configuracion->>'currency',''),'USD') IN('EUR','USD')$old$ IN definition)=0 THEN RAISE EXCEPTION 'Unexpected definition: integraciones.paypal_tienda_disponible(uuid)';END IF;
 definition:=replace(definition,$old$AND COALESCE(NULLIF(t.configuracion->>'currency',''),'USD') IN('EUR','USD')$old$,$new$$new$);
 IF position($old$integraciones.paypal_pais_admitido(c.country_code)$old$ IN definition)=0 THEN RAISE EXCEPTION 'Unexpected definition: integraciones.paypal_tienda_disponible(uuid)';END IF;
 definition:=replace(definition,$old$integraciones.paypal_pais_admitido(c.country_code)$old$,$new$integraciones.paypal_moneda_admitida(c.country_code,COALESCE(NULLIF(t.configuracion->>'currency',''),'USD'))$new$);
 EXECUTE definition;
END $transition$;

