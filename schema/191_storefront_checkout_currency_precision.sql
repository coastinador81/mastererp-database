-- Round new Storefront settlement amounts using the canonical currency reference.
-- Unit prices keep their original precision; historical orders are untouched.
DO $transition$
DECLARE
 definition text;
 signature regprocedure:='ventas_digitales.checkout_crear(text,text,text,jsonb,jsonb,text,jsonb,character varying,uuid)'::regprocedure;
 old_fragment text:=$old$currency_code:=COALESCE(NULLIF(store.configuracion->>'currency','')::char(3),'USD');$old$;
 new_fragment text:=$new$currency_code:=COALESCE(NULLIF(store.configuracion->>'currency','')::char(3),'USD');
 -- Canonical settlement precision: preserve unit prices, round subtotal once.
 SELECT round(subtotal_value, currency.decimales) INTO subtotal_value
 FROM catalogo.monedas currency WHERE currency.codigo=currency_code;
 IF NOT FOUND OR subtotal_value IS NULL THEN
  RAISE EXCEPTION 'Checkout currency precision unavailable' USING ERRCODE='22023';
 END IF;$new$;
BEGIN
 definition:=pg_get_functiondef(signature);
 IF position('Canonical settlement precision: preserve unit prices' IN definition)>0 THEN RETURN; END IF;
 IF position(old_fragment IN definition)=0 THEN
  RAISE EXCEPTION 'Unexpected Storefront checkout currency definition'; END IF;
 definition:=replace(definition,old_fragment,new_fragment);
 EXECUTE definition;
END $transition$;

-- Published Delivery replaces the legacy fee; normalize its final amount too.
DO $transition$
DECLARE
 definition text;
 signature regprocedure:='ventas_digitales.checkout_metodo_entrega_crear(text,text,text,jsonb,jsonb,uuid,jsonb,character varying,uuid)'::regprocedure;
 old_fragment text:=$old$tarifa_entrega=(quote->>'fee')::numeric,actualizado_en=transaction_timestamp()$old$;
 new_fragment text:=$new$tarifa_entrega=round((quote->>'fee')::numeric,
   (SELECT currency.decimales FROM catalogo.monedas currency WHERE currency.codigo=order_row.moneda)),
  actualizado_en=transaction_timestamp()$new$;
BEGIN
 definition:=pg_get_functiondef(signature);
 IF position(new_fragment IN definition)>0 THEN RETURN; END IF;
 IF position(old_fragment IN definition)=0 THEN
  RAISE EXCEPTION 'Unexpected Storefront delivery settlement definition'; END IF;
 definition:=replace(definition,old_fragment,new_fragment);
 EXECUTE definition;
END $transition$;
