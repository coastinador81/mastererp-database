-- Remove the pickup dispatch cycle introduced by migration 155 and quote
-- pickup in the store currency instead of a hardcoded currency.
DO $transition$
DECLARE definition text; signature regprocedure:=
 'ventas_digitales.checkout_metodo_entrega_crear(text,text,text,jsonb,jsonb,uuid,jsonb,character varying,uuid)'::regprocedure;
BEGIN
 definition:=pg_get_functiondef(signature);
 IF position('RETURN ventas_digitales.checkout_pickup_crear(' IN definition)>0 THEN
  definition:=replace(definition,$old$IF selected.tipo='PICKUP' THEN
  RETURN ventas_digitales.checkout_pickup_crear(
   p_issuer,p_subject,p_dominio,p_items,p_metodo,p_pago,p_idempotency_key,p_nodo);
 END IF;
 legacy_delivery:=p_entrega;$old$,$new$legacy_delivery:=CASE WHEN selected.tipo='PICKUP' THEN jsonb_build_object(
  'address',selected.ubicacion->>'address','latitude',selected.ubicacion->'latitude',
  'longitude',selected.ubicacion->'longitude','label','Punto de retiro') ELSE p_entrega END;$new$);
  IF position('RETURN ventas_digitales.checkout_pickup_crear(' IN definition)>0 THEN
   RAISE EXCEPTION 'Could not remove recursive pickup dispatch'; END IF;
  EXECUTE definition;
 END IF;
END $transition$;

DO $transition$
DECLARE definition text; signature regprocedure:=
 'ventas_digitales.metodo_entrega_cotizar(text,uuid,uuid,numeric,jsonb)'::regprocedure;
BEGIN
 definition:=pg_get_functiondef(signature);
 IF position('selected.store_currency' IN definition)=0 THEN
  definition:=replace(definition,
   'method.configuracion||publication.configuracion configuration,node.ubicacion',
   'method.configuracion||publication.configuracion configuration,node.ubicacion, upper(COALESCE(NULLIF(store.configuracion->>''currency'',''''),''USD'')) store_currency');
  definition:=replace(definition,
   'method.configuracion || publication.configuracion AS configuration, node.ubicacion',
   'method.configuracion || publication.configuracion AS configuration, node.ubicacion, upper(COALESCE(NULLIF(store.configuracion ->> ''currency''::text, ''''::text), ''USD''::text)) AS store_currency');
  definition:=replace(definition,'''{"kind":"FREE","currency":"USD"}''::jsonb',
   'jsonb_build_object(''kind'',''FREE'',''currency'',selected.store_currency)');
  definition:=replace(definition,'''{"kind": "FREE", "currency": "USD"}''::jsonb',
   'jsonb_build_object(''kind'',''FREE'',''currency'',selected.store_currency)');
  IF position('selected.store_currency' IN definition)=0
   OR position('"currency": "USD"' IN definition)>0 THEN
   RAISE EXCEPTION 'Unexpected metodo_entrega_cotizar definition'; END IF;
  EXECUTE definition;
 END IF;
END $transition$;
