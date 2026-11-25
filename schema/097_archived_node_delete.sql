CREATE OR REPLACE FUNCTION operaciones.nodo_eliminar(p_empresa uuid,p_id uuid,p_version bigint) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,plataforma,auditoria,pg_temp AS $$
DECLARE actor uuid:=plataforma.current_app_user_id();tenant uuid:=plataforma.current_app_tenant_id();current operaciones.nodos%ROWTYPE;corr uuid;
BEGIN
 IF plataforma.has_current_tenant_capability('erp.operations','operations.nodes.write',p_empresa,p_id) IS NOT TRUE OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'operations.nodes.delete' THEN RAISE EXCEPTION 'Node deletion denied' USING ERRCODE='42501';END IF;
 SELECT * INTO current FROM operaciones.nodos WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_id FOR UPDATE;IF NOT FOUND THEN RAISE EXCEPTION 'Node not found' USING ERRCODE='P0002';END IF;IF current.version<>p_version THEN RAISE EXCEPTION 'Stale node version' USING ERRCODE='40001';END IF;IF current.estado NOT IN ('DRAFT','ARCHIVED') THEN RAISE EXCEPTION 'Only unused draft or archived nodes can be deleted' USING ERRCODE='23514';END IF;
 DELETE FROM operaciones.nodos WHERE id=p_id;DELETE FROM organizacion.branches WHERE id=p_id AND tenant_id=tenant AND company_id=p_empresa;
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata) VALUES(tenant,actor,'2.1.2-nodes','nodo',p_id,'operations.nodes.delete',corr,jsonb_build_object('resultado','succeeded','previous_status',current.estado));RETURN jsonb_build_object('id',p_id,'deleted',true);
EXCEPTION WHEN foreign_key_violation THEN RAISE EXCEPTION 'Node has operational history and must remain archived' USING ERRCODE='23503';
END $$;

REVOKE ALL ON FUNCTION operaciones.nodo_eliminar(uuid,uuid,bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.nodo_eliminar(uuid,uuid,bigint) TO mastererp_app;
