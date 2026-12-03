BEGIN;
DO $$
BEGIN
 IF to_regclass('plataforma.user_company_store_preferences') IS NULL THEN
  RAISE EXCEPTION 'Store preference table missing'; END IF;
 IF to_regprocedure('ventas_digitales.tienda_preferencia_actual(uuid)') IS NULL
 OR to_regprocedure('ventas_digitales.tienda_preferencia_guardar(uuid,uuid)') IS NULL THEN
  RAISE EXCEPTION 'Store preference functions missing'; END IF;
 IF has_table_privilege('mastererp_app','plataforma.user_company_store_preferences','SELECT')
 OR has_table_privilege('mastererp_app','plataforma.user_company_store_preferences','INSERT') THEN
  RAISE EXCEPTION 'Store preferences exposed as direct table access'; END IF;
 IF has_function_privilege('public','ventas_digitales.tienda_preferencia_guardar(uuid,uuid)','EXECUTE') THEN
  RAISE EXCEPTION 'Store preference write exposed to PUBLIC'; END IF;
END $$;
ROLLBACK;
