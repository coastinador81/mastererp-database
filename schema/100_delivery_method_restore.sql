CREATE OR REPLACE FUNCTION transporte.metodos_entrega_leer_v2(
 p_empresa uuid,p_id uuid DEFAULT NULL,p_activo boolean DEFAULT NULL,
 p_estado text DEFAULT NULL,p_limit integer DEFAULT 50)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,transporte,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); result jsonb;
BEGIN
 IF p_empresa IS NULL OR p_limit NOT BETWEEN 1 AND 100
 OR p_estado NOT IN ('ARCHIVED') THEN
  RAISE EXCEPTION 'Invalid input' USING ERRCODE='22023'; END IF;
 IF plataforma.has_current_tenant_capability(
  'erp.transport','transport.delivery_methods.read',p_empresa) IS NOT TRUE THEN
  RAISE EXCEPTION 'Delivery method access denied' USING ERRCODE='42501'; END IF;
 SELECT COALESCE(jsonb_agg(item ORDER BY priority,name,id),'[]') INTO result FROM (
  SELECT m.prioridad priority,m.nombre name,m.id,
   transporte.metodo_entrega_respuesta(tenant,p_empresa,m.id) item
  FROM transporte.metodos_entrega m
  WHERE m.tenant_id=tenant AND m.empresa_id=p_empresa
   AND (p_id IS NULL OR m.id=p_id)
   AND (p_id IS NOT NULL OR (p_estado='ARCHIVED' AND m.archivado_en IS NOT NULL)
        OR (p_estado IS NULL AND m.archivado_en IS NULL))
   AND (p_activo IS NULL OR m.activo=p_activo)
  ORDER BY m.prioridad,m.nombre,m.id LIMIT p_limit
 ) q;
 IF p_id IS NOT NULL AND jsonb_array_length(result)=0 THEN
  RAISE EXCEPTION 'Delivery method not found' USING ERRCODE='P0002'; END IF;
 RETURN CASE WHEN p_id IS NULL THEN result ELSE result->0 END;
END $$;

CREATE OR REPLACE FUNCTION transporte.metodo_entrega_archivado_inmutable()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,transporte,pg_temp AS $$
BEGIN
 IF OLD.archivado_en IS NOT NULL AND NOT (
  NEW.archivado_en IS NULL AND NEW.activo=false
  AND NULLIF(current_setting('app.current_operation',true),'')='transport.delivery_methods.restore'
 ) THEN RAISE EXCEPTION 'Archived delivery methods are immutable' USING ERRCODE='23514'; END IF;
 RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION transporte.metodo_entrega_restaurar(
 p_empresa uuid,p_id uuid,p_version bigint,p_motivo text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,transporte,plataforma,auditoria,ventas_digitales,pg_temp AS $$
DECLARE actor uuid:=plataforma.current_app_user_id();tenant uuid:=plataforma.current_app_tenant_id();
 current transporte.metodos_entrega%ROWTYPE;corr uuid;
BEGIN
 IF length(btrim(p_motivo)) NOT BETWEEN 3 AND 500 THEN
  RAISE EXCEPTION 'Invalid restore reason' USING ERRCODE='22023';END IF;
 IF plataforma.has_current_tenant_capability('erp.transport','transport.delivery_methods.write',p_empresa) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'transport.delivery_methods.restore' THEN
  RAISE EXCEPTION 'Delivery method restore denied' USING ERRCODE='42501';END IF;
 SELECT * INTO current FROM transporte.metodos_entrega
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Delivery method not found' USING ERRCODE='P0002';END IF;
 IF current.version<>p_version THEN RAISE EXCEPTION 'Stale delivery method version' USING ERRCODE='40001';END IF;
 IF current.archivado_en IS NULL THEN
  RAISE EXCEPTION 'Only archived delivery methods can be restored' USING ERRCODE='23514';END IF;
 UPDATE transporte.metodos_entrega SET activo=false,archivado_en=NULL,archivado_por=NULL,
  motivo_archivo=NULL,version=version+1,actualizado_en=transaction_timestamp()
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_id;
 UPDATE ventas_digitales.tienda_metodos_entrega SET habilitado=false,predeterminado=false,
  version=version+1,actualizado_en=transaction_timestamp()
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND metodo_id=p_id;
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,
  action,correlation_id,metadata)
 VALUES(tenant,actor,'2.10.6-delivery-methods','metodo_entrega',p_id,
  'transport.delivery_methods.restore',corr,
  jsonb_build_object('motivo',btrim(p_motivo),'previous_status','ARCHIVED',
                     'previous_active',current.activo));
 RETURN transporte.metodo_entrega_respuesta(tenant,p_empresa,p_id);
END $$;

REVOKE ALL ON FUNCTION transporte.metodos_entrega_leer_v2(uuid,uuid,boolean,text,integer),
 transporte.metodo_entrega_archivado_inmutable(),
 transporte.metodo_entrega_restaurar(uuid,uuid,bigint,text) FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION transporte.metodos_entrega_leer_v2(uuid,uuid,boolean,text,integer),
 transporte.metodo_entrega_restaurar(uuid,uuid,bigint,text) TO mastererp_app;
