BEGIN;

DO $$
BEGIN
 IF to_regprocedure('operaciones.ruta_archivar(uuid,uuid,bigint,text)') IS NULL THEN
  RAISE EXCEPTION 'Missing route archive command';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM information_schema.columns
  WHERE table_schema='operaciones' AND table_name='rutas' AND column_name='archivado_en') THEN
  RAISE EXCEPTION 'Missing route archive timestamp';
 END IF;
 IF has_function_privilege('mastererp_app','operaciones.ruta_archivar(uuid,uuid,bigint,text)','EXECUTE') IS NOT TRUE THEN
  RAISE EXCEPTION 'Application cannot execute route archive command';
 END IF;
 IF has_table_privilege('mastererp_app','operaciones.rutas','DELETE') IS TRUE THEN
  RAISE EXCEPTION 'Application must not physically delete routes';
 END IF;
 IF position('route.archivado_en IS NULL' in pg_get_functiondef(
  'operaciones.rutas_directorio_leer(uuid,text,text,integer,integer)'::regprocedure))=0 THEN
  RAISE EXCEPTION 'Operational directory must hide archived routes';
 END IF;
END $$;

ROLLBACK;
