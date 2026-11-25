CREATE OR REPLACE FUNCTION operaciones.nodos_leer(p_empresa uuid,p_id uuid DEFAULT NULL,p_estado text DEFAULT NULL,p_limit integer DEFAULT 50)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,organizacion,plataforma,pg_temp AS $$
DECLARE result jsonb;
BEGIN
 IF p_empresa IS NULL OR p_limit NOT BETWEEN 1 AND 101 OR (p_estado IS NOT NULL AND p_estado NOT IN ('DRAFT','ACTIVE','PAUSED','SUSPENDED','ARCHIVED'))
 THEN RAISE EXCEPTION 'Invalid input' USING ERRCODE='22023'; END IF;
 IF plataforma.has_current_tenant_capability('erp.operations','operations.nodes.read',p_empresa) IS NOT TRUE THEN RAISE EXCEPTION 'Node access denied' USING ERRCODE='42501'; END IF;
 SELECT COALESCE(jsonb_agg(item ORDER BY nombre,id),'[]') INTO result FROM (
  SELECT b.name nombre,n.id,jsonb_build_object('id',n.id,'company_id',n.empresa_id,'code',b.code,'name',b.name,
   'branch_type',b.branch_type,'country_code',b.country_code,'status',n.estado,'accepts_orders',n.acepta_pedidos,
   'coverage_radius_km',n.radio_cobertura_km,'daily_capacity',n.capacidad_diaria,'minimum_order',n.pedido_minimo,
   'delivery_fee',n.tarifa_entrega,'opening_time',n.apertura,'closing_time',n.cierre,'location',n.ubicacion,
   'configuration',n.configuracion,'created_at',n.creado_en,'updated_at',n.actualizado_en,'version',n.version) item
  FROM operaciones.nodos n JOIN organizacion.branches b ON b.id=n.id AND b.tenant_id=n.tenant_id AND b.company_id=n.empresa_id
  WHERE n.tenant_id=plataforma.current_app_tenant_id() AND n.empresa_id=p_empresa
  AND (p_id IS NULL OR n.id=p_id) AND (p_estado IS NULL OR n.estado=p_estado)
  ORDER BY b.name,n.id LIMIT p_limit
 ) q;
 IF p_id IS NOT NULL AND jsonb_array_length(result)=0 THEN RAISE EXCEPTION 'Node not found' USING ERRCODE='P0002'; END IF;
 RETURN CASE WHEN p_id IS NULL THEN result ELSE result->0 END;
END $$;

CREATE OR REPLACE FUNCTION operaciones.nodo_archivado_inmutable()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,operaciones,pg_temp AS $$
BEGIN
 IF OLD.estado='ARCHIVED' AND NOT (
  NEW.estado='DRAFT' AND
  NULLIF(current_setting('app.current_operation',true),'')='operations.nodes.restore'
 ) THEN RAISE EXCEPTION 'Archived nodes are immutable' USING ERRCODE='23514'; END IF;
 RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION operaciones.nodo_restaurar(p_empresa uuid,p_id uuid,p_version bigint,p_motivo text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,plataforma,auditoria,pg_temp AS $$
DECLARE actor uuid:=plataforma.current_app_user_id();tenant uuid:=plataforma.current_app_tenant_id();current operaciones.nodos%ROWTYPE;corr uuid;
BEGIN
 IF length(btrim(p_motivo)) NOT BETWEEN 3 AND 500 THEN RAISE EXCEPTION 'Invalid restore reason' USING ERRCODE='22023';END IF;
 IF plataforma.has_current_tenant_capability('erp.operations','operations.nodes.write',p_empresa,p_id) IS NOT TRUE OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'operations.nodes.restore' THEN RAISE EXCEPTION 'Node restore denied' USING ERRCODE='42501';END IF;
 SELECT * INTO current FROM operaciones.nodos WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Node not found' USING ERRCODE='P0002';END IF;
 IF current.version<>p_version THEN RAISE EXCEPTION 'Stale node version' USING ERRCODE='40001';END IF;
 IF current.estado<>'ARCHIVED' THEN RAISE EXCEPTION 'Only archived nodes can be restored' USING ERRCODE='23514';END IF;
 UPDATE operaciones.nodos SET estado='DRAFT',acepta_pedidos=false,version=version+1,actualizado_en=transaction_timestamp(),configuracion=(configuracion-'archive_reason'-'archived_at')||jsonb_build_object('restored_at',transaction_timestamp(),'restore_reason',btrim(p_motivo)) WHERE id=p_id;
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata) VALUES(tenant,actor,'2.1.2-nodes','nodo',p_id,'operations.nodes.restore',corr,jsonb_build_object('motivo',btrim(p_motivo),'previous_status',current.estado));
 RETURN operaciones.nodos_leer(p_empresa,p_id);
END $$;

REVOKE ALL ON FUNCTION operaciones.nodos_leer(uuid,uuid,text,integer),operaciones.nodo_archivado_inmutable(),operaciones.nodo_restaurar(uuid,uuid,bigint,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.nodos_leer(uuid,uuid,text,integer),operaciones.nodo_restaurar(uuid,uuid,bigint,text) TO mastererp_app;
