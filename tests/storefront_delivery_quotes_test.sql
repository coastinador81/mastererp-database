BEGIN;

DO $$ BEGIN
 IF (transporte.tarifa_entrega_calcular(
  '{"kind":"DISTANCE","currency":"USD","base_fee":2,"included_km":5,"per_extra_km":0.5,"maximum_km":15}'::jsonb,
  20,8)->>'fee')::numeric<>3.50 THEN
  RAISE EXCEPTION 'Distance pricing does not produce the expected fee'; END IF;
 IF (transporte.tarifa_entrega_calcular(
  '{"kind":"PERCENTAGE","currency":"USD","base_fee":0,"percentage":5,"minimum_fee":2,"maximum_fee":8}'::jsonb,
  300,0)->>'fee')::numeric<>8 THEN
  RAISE EXCEPTION 'Percentage cap is not enforced'; END IF;
 IF (transporte.tarifa_entrega_calcular(
  '{"kind":"FIXED","currency":"USD","base_fee":4,"free_from":50}'::jsonb,
  50,0)->>'fee')::numeric<>0 THEN
  RAISE EXCEPTION 'Free threshold is not enforced'; END IF;
 IF to_regprocedure('ventas_digitales.metodo_entrega_cotizar(text,uuid,uuid,numeric,jsonb)') IS NULL THEN
  RAISE EXCEPTION 'Canonical delivery quote function missing'; END IF;
 IF to_regprocedure('ventas_digitales.checkout_metodo_entrega_crear(text,text,text,jsonb,jsonb,uuid,jsonb,character varying,uuid)') IS NULL THEN
  RAISE EXCEPTION 'Canonical delivery checkout function missing'; END IF;
 IF pg_get_functiondef('ventas_digitales.checkout_metodo_entrega_crear(text,text,text,jsonb,jsonb,uuid,jsonb,character varying,uuid)'::regprocedure)
  NOT LIKE '%metodo_entrega_cotizar%' THEN
  RAISE EXCEPTION 'Checkout does not recalculate the canonical quote'; END IF;
 IF pg_get_functiondef('ventas_digitales.checkout_metodo_entrega_crear(text,text,text,jsonb,jsonb,uuid,jsonb,character varying,uuid)'::regprocedure)
  NOT LIKE '%RETURN ventas_digitales.checkout_pickup_crear(%' THEN
  RAISE EXCEPTION 'Pickup checkout does not use its dedicated contract'; END IF;
 IF pg_get_functiondef('ventas_digitales.checkout_pickup_crear(text,text,text,jsonb,uuid,jsonb,character varying,uuid)'::regprocedure)
  NOT LIKE '%ventas_digitales.checkout_crear(%'
  OR pg_get_functiondef('ventas_digitales.checkout_pickup_crear(text,text,text,jsonb,uuid,jsonb,character varying,uuid)'::regprocedure)
  LIKE '%checkout_metodo_entrega_crear(%' THEN
  RAISE EXCEPTION 'Pickup checkout does not call the shared checkout directly'; END IF;
 IF pg_get_functiondef('ventas_digitales.metodo_entrega_cotizar(text,uuid,uuid,numeric,jsonb)'::regprocedure)
  NOT LIKE '%selected.store_currency%' THEN
  RAISE EXCEPTION 'Pickup quote does not use the store currency'; END IF;
 IF pg_get_functiondef('ventas_digitales.metodo_entrega_cotizar(text,uuid,uuid,numeric,jsonb)'::regprocedure)
  NOT LIKE '%kind IN (''DISTANCE'',''MIXED'')%' THEN
  RAISE EXCEPTION 'Coordinates are not scoped to distance-based pricing'; END IF;
 IF to_regprocedure('operaciones.bloquear_metodo_no_propio_en_ruta()') IS NULL
  OR to_regprocedure('operaciones.bloquear_metodo_no_propio_en_reparto()') IS NULL THEN
  RAISE EXCEPTION 'Non-owned delivery methods are not protected from internal routes'; END IF;
END $$;

ROLLBACK;
