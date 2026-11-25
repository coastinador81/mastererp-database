BEGIN;

DO $$
BEGIN
 IF to_regprocedure('transporte.metodos_entrega_leer_v2(uuid,uuid,boolean,text,integer)') IS NULL
 OR to_regprocedure('transporte.metodo_entrega_restaurar(uuid,uuid,bigint,text)') IS NULL THEN
  RAISE EXCEPTION 'Missing delivery method archive listing or restore contract';
 END IF;
 IF has_function_privilege('mastererp_app',
  'transporte.metodo_entrega_restaurar(uuid,uuid,bigint,text)','EXECUTE') IS NOT TRUE THEN
  RAISE EXCEPTION 'Application cannot invoke authorized delivery method restore';
 END IF;
 IF has_function_privilege('mastererp_app',
  'transporte.metodo_entrega_archivado_inmutable()','EXECUTE') IS TRUE THEN
  RAISE EXCEPTION 'Archive guard must not be directly executable';
 END IF;
END $$;

ROLLBACK;
