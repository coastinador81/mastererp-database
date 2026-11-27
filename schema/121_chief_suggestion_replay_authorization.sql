-- Preserve 120 unchanged; recheck chief editing permission before any cached replay.
DO $$ BEGIN
 IF to_regprocedure('administracion.sugerencia_compra_comando_v120(uuid,text,uuid,bigint,text,jsonb)') IS NULL THEN
  ALTER FUNCTION administracion.sugerencia_compra_comando(uuid,text,uuid,bigint,text,jsonb) RENAME TO sugerencia_compra_comando_v120;
 END IF;
END $$;
REVOKE ALL ON FUNCTION administracion.sugerencia_compra_comando_v120(uuid,text,uuid,bigint,text,jsonb) FROM PUBLIC,mastererp_app;
CREATE OR REPLACE FUNCTION administracion.sugerencia_compra_comando(
 p_company uuid,p_action text,p_id uuid,p_version bigint,p_key text,p_payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,plataforma,pg_temp AS $$
DECLARE row_data jsonb;
BEGIN
 IF p_action='update' THEN
  row_data:=administracion.sugerencias_compra_leer(p_company,p_id);
  IF row_data->>'originRole'='jefe_compras' AND row_data->>'generationSource'='manual'
   AND plataforma.has_current_tenant_capability('erp.finance','administration.purchases.approve',p_company,(row_data->>'node')::uuid) IS NOT TRUE THEN
   RAISE EXCEPTION 'Chief editing denied' USING ERRCODE='42501'; END IF;
 END IF;
 RETURN administracion.sugerencia_compra_comando_v120(p_company,p_action,p_id,p_version,p_key,p_payload);
END $$;
REVOKE ALL ON FUNCTION administracion.sugerencia_compra_comando(uuid,text,uuid,bigint,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.sugerencia_compra_comando(uuid,text,uuid,bigint,text,jsonb) TO mastererp_app;
