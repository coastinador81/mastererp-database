BEGIN;
DO $$
BEGIN
 IF plataforma.connection_evidence_is_sanitized('{"account_id":"123456789012","region":"us-west-1"}') IS NOT TRUE THEN
  RAISE EXCEPTION 'sanitized evidence rejected';END IF;
 IF plataforma.connection_evidence_is_sanitized('{"access_token":"never"}') IS NOT FALSE
 OR plataforma.connection_evidence_is_sanitized('{"nested":{"external_id":"never"}}') IS NOT FALSE THEN
  RAISE EXCEPTION 'secret-bearing evidence accepted';END IF;
 IF has_table_privilege('mastererp_app','plataforma.installation_connections','INSERT,UPDATE,DELETE') THEN
  RAISE EXCEPTION 'application role can mutate connection rows directly';END IF;
 IF has_function_privilege('public',
  'plataforma.installation_connection_verify(text,uuid,uuid,bigint,jsonb)','EXECUTE') THEN
  RAISE EXCEPTION 'public can verify connections';END IF;
 IF to_regprocedure('plataforma.installation_connection_register(text,uuid,uuid,text,text,text,text,text,text,bigint,text)') IS NULL
 OR to_regprocedure('plataforma.installation_connection_revoke(text,uuid,uuid,bigint,jsonb)') IS NULL THEN
  RAISE EXCEPTION 'connection control functions missing';END IF;
 IF has_function_privilege('mastererp_app',
  'plataforma.installation_connection_verify(text,uuid,uuid,bigint,jsonb)','EXECUTE') THEN
  RAISE EXCEPTION 'application role can verify connections';END IF;
 IF NOT has_function_privilege('mastererp_control_service',
  'plataforma.installation_connection_verify(text,uuid,uuid,bigint,jsonb)','EXECUTE') THEN
  RAISE EXCEPTION 'control service cannot verify connections';END IF;
END $$;
ROLLBACK;
