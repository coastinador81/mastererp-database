BEGIN;
SET LOCAL ROLE mastererp_app;
DO $$ BEGIN
 IF has_table_privilege('mastererp_app','plataforma.control_plane_global_grants','SELECT') THEN
  RAISE EXCEPTION 'application role can read global grants';
 END IF;
 IF NOT has_function_privilege('mastererp_app',
  'plataforma.resolve_global_control_plane_principal(text,text)','EXECUTE') THEN
  RAISE EXCEPTION 'global resolver is not callable';
 END IF;
END $$;
ROLLBACK;
