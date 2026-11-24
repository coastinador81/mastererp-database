BEGIN;

DO $$
BEGIN
 IF to_regprocedure('ventas_digitales.metodos_entrega_publicos(text,uuid)') IS NULL
 OR to_regprocedure('ventas_digitales.checkout_pickup_crear(text,text,text,jsonb,uuid,jsonb,character varying,uuid)') IS NULL THEN
  RAISE EXCEPTION 'Missing Storefront pickup contract';
 END IF;
 IF to_regprocedure('operaciones.pedido_pickup_entregar(uuid,uuid,bigint,jsonb)') IS NULL
 OR to_regprocedure('operaciones.pedido_metodo_entrega_leer(uuid,uuid)') IS NULL THEN
  RAISE EXCEPTION 'Missing authorized pickup order commands';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM information_schema.columns
  WHERE table_schema='operaciones' AND table_name='pedidos'
   AND column_name='metodo_entrega_snapshot' AND data_type='jsonb') THEN
  RAISE EXCEPTION 'Missing immutable delivery method snapshot';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM pg_trigger
  WHERE tgrelid='operaciones.ruta_paradas'::regclass
   AND tgname='ruta_paradas_bloquear_pickup' AND NOT tgisinternal) THEN
  RAISE EXCEPTION 'Pickup route stop guard is missing';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM pg_trigger
  WHERE tgrelid='operaciones.pedidos'::regclass
   AND tgname='pedidos_bloquear_pickup_en_reparto' AND NOT tgisinternal) THEN
  RAISE EXCEPTION 'Pickup delivery state guard is missing';
 END IF;
 IF has_function_privilege('mastererp_app',
  'operaciones.pedido_pickup_entregar(uuid,uuid,bigint,jsonb)','EXECUTE') IS NOT TRUE THEN
  RAISE EXCEPTION 'Application cannot complete authorized pickup';
 END IF;
 IF has_function_privilege('mastererp_app',
  'operaciones.bloquear_pickup_en_ruta()','EXECUTE') IS TRUE THEN
  RAISE EXCEPTION 'Internal pickup guard must not be directly executable';
 END IF;
END $$;

ROLLBACK;
