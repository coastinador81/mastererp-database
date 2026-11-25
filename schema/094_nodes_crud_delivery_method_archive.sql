ALTER TABLE operaciones.nodos DROP CONSTRAINT IF EXISTS nodos_estado_check;
ALTER TABLE operaciones.nodos ADD CONSTRAINT nodos_estado_check CHECK(estado IN ('DRAFT','ACTIVE','PAUSED','SUSPENDED','ARCHIVED'));
ALTER TABLE transporte.metodos_entrega ADD COLUMN IF NOT EXISTS archivado_en timestamptz;
ALTER TABLE transporte.metodos_entrega ADD COLUMN IF NOT EXISTS archivado_por uuid REFERENCES plataforma.users(id);
ALTER TABLE transporte.metodos_entrega ADD COLUMN IF NOT EXISTS motivo_archivo text;

CREATE OR REPLACE FUNCTION operaciones.nodo_crear(p_empresa uuid,p_datos jsonb,p_clave varchar) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,organizacion,plataforma,auditoria,public,pg_temp AS $$
DECLARE actor uuid:=plataforma.current_app_user_id();tenant uuid:=plataforma.current_app_tenant_id();nid uuid:=gen_random_uuid();corr uuid;cached plataforma.idempotency_keys%ROWTYPE;fingerprint text;response jsonb;
BEGIN
 IF jsonb_typeof(p_datos)<>'object' OR length(btrim(p_datos->>'code')) NOT BETWEEN 1 AND 50 OR length(btrim(p_datos->>'name')) NOT BETWEEN 2 AND 200 OR length(btrim(p_datos->>'branch_type')) NOT BETWEEN 2 AND 30 OR length(p_datos->>'country_code')<>2 OR length(p_clave) NOT BETWEEN 1 AND 128 THEN RAISE EXCEPTION 'Invalid input' USING ERRCODE='22023';END IF;
 IF plataforma.has_current_tenant_capability('erp.operations','operations.nodes.write',p_empresa) IS NOT TRUE OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'operations.nodes.create' THEN RAISE EXCEPTION 'Node creation denied' USING ERRCODE='42501';END IF;
 fingerprint:=encode(public.digest(jsonb_build_array(p_empresa,p_datos)::text,'sha256'),'hex');PERFORM pg_advisory_xact_lock(hashtextextended(p_clave,0));
 SELECT * INTO cached FROM plataforma.idempotency_keys WHERE idempotency_key=p_clave;
 IF FOUND THEN IF cached.actor_user_id<>actor OR cached.request_tenant_id<>tenant OR cached.operation<>'operations.nodes.create' OR cached.request_fingerprint<>fingerprint THEN RAISE EXCEPTION 'Idempotency conflict' USING ERRCODE='23505';END IF;RETURN cached.response_payload;END IF;
 INSERT INTO organizacion.branches(id,tenant_id,company_id,code,name,branch_type,country_code,address,status) VALUES(nid,tenant,p_empresa,upper(btrim(p_datos->>'code')),btrim(p_datos->>'name'),btrim(p_datos->>'branch_type'),upper(p_datos->>'country_code'),COALESCE(p_datos->'location','{}'),'active');
 INSERT INTO operaciones.nodos(id,tenant_id,empresa_id,ubicacion,creado_por) VALUES(nid,tenant,p_empresa,COALESCE(p_datos->'location','{}'),actor);
 PERFORM set_config('app.current_operation','operations.nodes.configure',true);response:=operaciones.nodo_configurar(p_empresa,nid,p_datos);PERFORM set_config('app.current_operation','operations.nodes.create',true);
 INSERT INTO plataforma.idempotency_keys(idempotency_key,actor_user_id,operation,resource_id,request_fingerprint,request_tenant_id,response_payload) VALUES(p_clave,actor,'operations.nodes.create',nid,fingerprint,tenant,response);
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata) VALUES(tenant,actor,'2.1.2-nodes','nodo',nid,'operations.nodes.create',corr,jsonb_build_object('empresa_id',p_empresa));RETURN response;
END $$;

CREATE OR REPLACE FUNCTION operaciones.nodo_archivar(p_empresa uuid,p_id uuid,p_version bigint,p_motivo text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,plataforma,auditoria,pg_temp AS $$
DECLARE actor uuid:=plataforma.current_app_user_id();tenant uuid:=plataforma.current_app_tenant_id();current operaciones.nodos%ROWTYPE;corr uuid;
BEGIN
 IF length(btrim(p_motivo)) NOT BETWEEN 3 AND 500 THEN RAISE EXCEPTION 'Invalid archive reason' USING ERRCODE='22023';END IF;
 IF plataforma.has_current_tenant_capability('erp.operations','operations.nodes.write',p_empresa,p_id) IS NOT TRUE OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'operations.nodes.archive' THEN RAISE EXCEPTION 'Node archive denied' USING ERRCODE='42501';END IF;
 SELECT * INTO current FROM operaciones.nodos WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_id FOR UPDATE;IF NOT FOUND THEN RAISE EXCEPTION 'Node not found' USING ERRCODE='P0002';END IF;IF current.version<>p_version THEN RAISE EXCEPTION 'Stale node version' USING ERRCODE='40001';END IF;
 UPDATE operaciones.nodos SET estado='ARCHIVED',acepta_pedidos=false,version=version+1,actualizado_en=transaction_timestamp(),configuracion=configuracion||jsonb_build_object('archive_reason',btrim(p_motivo),'archived_at',transaction_timestamp()) WHERE id=p_id;
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata) VALUES(tenant,actor,'2.1.2-nodes','nodo',p_id,'operations.nodes.archive',corr,jsonb_build_object('motivo',btrim(p_motivo)));RETURN operaciones.nodos_leer(p_empresa,p_id);
END $$;

CREATE OR REPLACE FUNCTION operaciones.nodo_eliminar(p_empresa uuid,p_id uuid,p_version bigint) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,plataforma,auditoria,pg_temp AS $$
DECLARE actor uuid:=plataforma.current_app_user_id();tenant uuid:=plataforma.current_app_tenant_id();current operaciones.nodos%ROWTYPE;corr uuid;
BEGIN
 IF plataforma.has_current_tenant_capability('erp.operations','operations.nodes.write',p_empresa,p_id) IS NOT TRUE OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'operations.nodes.delete' THEN RAISE EXCEPTION 'Node deletion denied' USING ERRCODE='42501';END IF;
 SELECT * INTO current FROM operaciones.nodos WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_id FOR UPDATE;IF NOT FOUND THEN RAISE EXCEPTION 'Node not found' USING ERRCODE='P0002';END IF;IF current.version<>p_version THEN RAISE EXCEPTION 'Stale node version' USING ERRCODE='40001';END IF;IF current.estado<>'DRAFT' THEN RAISE EXCEPTION 'Only unused draft nodes can be deleted' USING ERRCODE='23514';END IF;
 DELETE FROM operaciones.nodos WHERE id=p_id;DELETE FROM organizacion.branches WHERE id=p_id AND tenant_id=tenant AND company_id=p_empresa;
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata) VALUES(tenant,actor,'2.1.2-nodes','nodo',p_id,'operations.nodes.delete',corr,'{"resultado":"succeeded"}');RETURN jsonb_build_object('id',p_id,'deleted',true);
EXCEPTION WHEN foreign_key_violation THEN RAISE EXCEPTION 'Node has operational history and must be archived' USING ERRCODE='23503';
END $$;

CREATE OR REPLACE FUNCTION transporte.metodo_entrega_archivar(p_empresa uuid,p_id uuid,p_version bigint,p_motivo text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,transporte,plataforma,auditoria,ventas_digitales,pg_temp AS $$
DECLARE actor uuid:=plataforma.current_app_user_id();tenant uuid:=plataforma.current_app_tenant_id();current transporte.metodos_entrega%ROWTYPE;corr uuid;
BEGIN
 IF length(btrim(p_motivo)) NOT BETWEEN 3 AND 500 THEN RAISE EXCEPTION 'Invalid archive reason' USING ERRCODE='22023';END IF;
 IF plataforma.has_current_tenant_capability('erp.transport','transport.delivery_methods.write',p_empresa) IS NOT TRUE OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'transport.delivery_methods.archive' THEN RAISE EXCEPTION 'Delivery method archive denied' USING ERRCODE='42501';END IF;
 SELECT * INTO current FROM transporte.metodos_entrega WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_id FOR UPDATE;IF NOT FOUND THEN RAISE EXCEPTION 'Delivery method not found' USING ERRCODE='P0002';END IF;IF current.version<>p_version THEN RAISE EXCEPTION 'Stale delivery method version' USING ERRCODE='40001';END IF;
 UPDATE transporte.metodos_entrega SET activo=false,archivado_en=transaction_timestamp(),archivado_por=actor,motivo_archivo=btrim(p_motivo),version=version+1,actualizado_en=transaction_timestamp() WHERE id=p_id;
 UPDATE ventas_digitales.tienda_metodos_entrega SET habilitado=false,predeterminado=false,version=version+1,actualizado_en=transaction_timestamp() WHERE tenant_id=tenant AND empresa_id=p_empresa AND metodo_id=p_id;
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata) VALUES(tenant,actor,'2.10.6-delivery-methods','metodo_entrega',p_id,'transport.delivery_methods.archive',corr,jsonb_build_object('motivo',btrim(p_motivo)));RETURN transporte.metodo_entrega_respuesta(tenant,p_empresa,p_id);
END $$;

CREATE OR REPLACE FUNCTION transporte.metodo_entrega_respuesta(p_tenant uuid,p_empresa uuid,p_id uuid) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,transporte,pg_temp AS $$ SELECT jsonb_build_object('id',m.id,'type',m.tipo,'name',m.nombre,'description',m.descripcion,'active',m.activo,'priority',m.prioridad,'archived_at',m.archivado_en,'archive_reason',m.motivo_archivo,'version',m.version,'configuration',m.configuracion||jsonb_build_object('node_ids',(SELECT COALESCE(jsonb_agg(n.nodo_id ORDER BY n.nodo_id),'[]') FROM transporte.metodo_entrega_nodos n WHERE (n.tenant_id,n.empresa_id,n.metodo_id)=(m.tenant_id,m.empresa_id,m.id))),'created_at',m.creado_en,'updated_at',m.actualizado_en) FROM transporte.metodos_entrega m WHERE (m.tenant_id,m.empresa_id,m.id)=(p_tenant,p_empresa,p_id) $$;

REVOKE ALL ON FUNCTION operaciones.nodo_crear(uuid,jsonb,varchar),operaciones.nodo_archivar(uuid,uuid,bigint,text),operaciones.nodo_eliminar(uuid,uuid,bigint),transporte.metodo_entrega_archivar(uuid,uuid,bigint,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.nodo_crear(uuid,jsonb,varchar),operaciones.nodo_archivar(uuid,uuid,bigint,text),operaciones.nodo_eliminar(uuid,uuid,bigint),transporte.metodo_entrega_archivar(uuid,uuid,bigint,text) TO mastererp_app;
