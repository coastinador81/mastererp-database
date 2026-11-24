-- Administrative route archival preserves history while repairing active assignments.
ALTER TABLE operaciones.rutas
 ADD COLUMN IF NOT EXISTS archivado_en timestamptz,
 ADD COLUMN IF NOT EXISTS archivado_por uuid REFERENCES plataforma.users(id),
 ADD COLUMN IF NOT EXISTS archivo_motivo text;

DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM pg_constraint WHERE conname='rutas_archivo_motivo_check') THEN
  ALTER TABLE operaciones.rutas ADD CONSTRAINT rutas_archivo_motivo_check CHECK(
   (archivado_en IS NULL AND archivado_por IS NULL AND archivo_motivo IS NULL) OR
   (archivado_en IS NOT NULL AND archivado_por IS NOT NULL AND length(btrim(archivo_motivo)) BETWEEN 3 AND 300));
 END IF;
END $$;

CREATE OR REPLACE FUNCTION operaciones.ruta_respuesta(p_tenant uuid,p_empresa uuid,p_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,operaciones,ventas_digitales,pg_temp AS $$
 SELECT jsonb_build_object(
  'id',r.id,'node_id',r.nodo_id,'driver_id',r.repartidor_id,'date',r.fecha,
  'status',r.estado,'delivery_window_ref',r.ventana_ref,'version',r.version,
  'created_at',r.creado_en,'updated_at',r.actualizado_en,'archived_at',r.archivado_en,
  'archived_by',r.archivado_por,'archive_reason',r.archivo_motivo,
  'stops',(SELECT COALESCE(jsonb_agg(jsonb_build_object(
   'order_id',s.pedido_id,'order_number',p.numero,'sequence',s.secuencia,'status',s.estado,
   'delivery',p.entrega_snapshot,'customer',jsonb_build_object(
    'name',p.cliente_snapshot->>'name','phone',COALESCE(NULLIF(p.cliente_snapshot->>'phone',''),profile.telefono)),
   'items',(SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id',line.id,'product_id',line.producto_id,'name',line.producto_nombre,
    'quantity',line.cantidad,'position',line.posicion) ORDER BY line.posicion),'[]')
    FROM operaciones.pedido_lineas line
    WHERE (line.tenant_id,line.empresa_id,line.pedido_id)=(p.tenant_id,p.empresa_id,p.id)),
   'evidence',s.evidencia,'updated_at',s.actualizado_en) ORDER BY s.secuencia),'[]')
   FROM operaciones.ruta_paradas s JOIN operaciones.pedidos p
    ON (p.tenant_id,p.empresa_id,p.id)=(s.tenant_id,s.empresa_id,s.pedido_id)
   LEFT JOIN ventas_digitales.cliente_perfiles profile
    ON (profile.tenant_id,profile.empresa_id,profile.cliente_id)=(p.tenant_id,p.empresa_id,p.cliente_id)
   WHERE (s.tenant_id,s.empresa_id,s.ruta_id)=(r.tenant_id,r.empresa_id,r.id)))
 FROM operaciones.rutas r WHERE r.tenant_id=p_tenant AND r.empresa_id=p_empresa AND r.id=p_id
$$;

CREATE OR REPLACE FUNCTION operaciones.ruta_archivar(p_empresa uuid,p_id uuid,p_version bigint,p_motivo text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,transporte,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); actor uuid:=plataforma.current_app_user_id();
 route operaciones.rutas%ROWTYPE; correlation uuid; previous_status text; released_orders integer:=0;
BEGIN
 IF p_version IS NULL OR length(btrim(COALESCE(p_motivo,''))) NOT BETWEEN 3 AND 300 THEN
  RAISE EXCEPTION 'Archive reason required' USING ERRCODE='22023'; END IF;
 SELECT * INTO route FROM operaciones.rutas WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Route not found' USING ERRCODE='P0002'; END IF;
 IF plataforma.has_current_tenant_capability('erp.operations','operations.routes.write',p_empresa,route.nodo_id) IS NOT TRUE
  OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'operations.routes.archive' THEN
  RAISE EXCEPTION 'Route archive denied' USING ERRCODE='42501'; END IF;
 IF route.version<>p_version THEN RAISE EXCEPTION 'Stale route version' USING ERRCODE='40001'; END IF;
 IF route.archivado_en IS NOT NULL THEN RETURN operaciones.ruta_respuesta(tenant,p_empresa,p_id); END IF;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 IF actor IS NULL OR correlation IS NULL THEN RAISE EXCEPTION 'Archive context required' USING ERRCODE='22023'; END IF;
 previous_status:=route.estado;
 INSERT INTO operaciones.pedido_eventos(tenant_id,empresa_id,pedido_id,estado_anterior,estado_nuevo,
  motivo,detalle,actor_id,correlation_id,creado_en)
 SELECT p.tenant_id,p.empresa_id,p.id,p.estado,'READY','ROUTE_ARCHIVED',
  jsonb_build_object('route_id',route.id,'reason',btrim(p_motivo))::text,actor,correlation,transaction_timestamp()
 FROM operaciones.pedidos p JOIN operaciones.ruta_paradas s
  ON (s.tenant_id,s.empresa_id,s.pedido_id)=(p.tenant_id,p.empresa_id,p.id)
 WHERE (s.tenant_id,s.empresa_id,s.ruta_id)=(tenant,p_empresa,p_id)
  AND s.estado='PENDING' AND p.ruta_ref=p_id::text AND p.estado='OUT_FOR_DELIVERY';
 UPDATE operaciones.pedidos p SET estado=CASE WHEN p.estado='OUT_FOR_DELIVERY' THEN 'READY' ELSE p.estado END,
  ruta_ref=NULL,version=p.version+1,actualizado_en=transaction_timestamp()
 FROM operaciones.ruta_paradas s
 WHERE (s.tenant_id,s.empresa_id,s.ruta_id)=(tenant,p_empresa,p_id)
  AND (p.tenant_id,p.empresa_id,p.id)=(s.tenant_id,s.empresa_id,s.pedido_id)
  AND s.estado='PENDING' AND p.ruta_ref=p_id::text AND p.estado IN('READY','OUT_FOR_DELIVERY');
 GET DIAGNOSTICS released_orders=ROW_COUNT;
 UPDATE operaciones.rutas SET estado=CASE WHEN estado IN('PLANNED','ASSIGNED','IN_ROUTE') THEN 'CANCELLED' ELSE estado END,
  archivado_en=transaction_timestamp(),archivado_por=actor,archivo_motivo=btrim(p_motivo),
  version=version+1,actualizado_en=transaction_timestamp()
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_id;
 IF route.repartidor_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM operaciones.rutas active
  WHERE active.tenant_id=tenant AND active.repartidor_id=route.repartidor_id AND active.id<>p_id
   AND active.estado IN('ASSIGNED','IN_ROUTE') AND active.archivado_en IS NULL) THEN
  UPDATE transporte.repartidores SET disponibilidad='AVAILABLE',version=version+1,actualizado_en=transaction_timestamp()
   WHERE tenant_id=tenant AND id=route.repartidor_id;
 END IF;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.10.5-routes','ruta',p_id,'operations.routes.archive',correlation,
  jsonb_build_object('empresa_id',p_empresa,'estado_anterior',previous_status,'repartidor_id',route.repartidor_id,
   'pedidos_liberados',released_orders,'motivo',btrim(p_motivo),'resultado','succeeded'));
 RETURN operaciones.ruta_respuesta(tenant,p_empresa,p_id);
END $$;

CREATE OR REPLACE FUNCTION operaciones.rutas_directorio_leer(
 p_empresa uuid,p_estado text DEFAULT NULL,p_query text DEFAULT NULL,
 p_limit integer DEFAULT 50,p_offset integer DEFAULT 0)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); total bigint; items jsonb;
BEGIN
 IF p_limit NOT BETWEEN 1 AND 100 OR p_offset<0 OR length(COALESCE(p_query,''))>120 THEN
  RAISE EXCEPTION 'Invalid input' USING ERRCODE='22023'; END IF;
 IF plataforma.has_current_tenant_capability('erp.operations','operations.routes.read',p_empresa) IS NOT TRUE THEN
  RAISE EXCEPTION 'Route access denied' USING ERRCODE='42501'; END IF;
 SELECT count(*) INTO total FROM operaciones.rutas route WHERE route.tenant_id=tenant AND route.empresa_id=p_empresa
  AND route.archivado_en IS NULL AND (p_estado IS NULL OR route.estado=p_estado)
  AND (NULLIF(btrim(p_query),'') IS NULL OR route.id::text ILIKE '%'||btrim(p_query)||'%'
   OR EXISTS(SELECT 1 FROM operaciones.ruta_paradas stop JOIN operaciones.pedidos ord
    ON (ord.tenant_id,ord.empresa_id,ord.id)=(stop.tenant_id,stop.empresa_id,stop.pedido_id)
    WHERE (stop.tenant_id,stop.empresa_id,stop.ruta_id)=(route.tenant_id,route.empresa_id,route.id)
     AND (ord.numero ILIKE '%'||btrim(p_query)||'%' OR COALESCE(ord.cliente_snapshot->>'name','') ILIKE '%'||btrim(p_query)||'%')));
 SELECT COALESCE(jsonb_agg(operaciones.ruta_respuesta(tenant,p_empresa,q.id) ORDER BY q.fecha DESC,q.creado_en DESC,q.id),'[]')
 INTO items FROM (SELECT route.id,route.fecha,route.creado_en FROM operaciones.rutas route
 WHERE route.tenant_id=tenant AND route.empresa_id=p_empresa AND route.archivado_en IS NULL
  AND (p_estado IS NULL OR route.estado=p_estado)
  AND (NULLIF(btrim(p_query),'') IS NULL OR route.id::text ILIKE '%'||btrim(p_query)||'%'
   OR EXISTS(SELECT 1 FROM operaciones.ruta_paradas stop JOIN operaciones.pedidos ord
    ON (ord.tenant_id,ord.empresa_id,ord.id)=(stop.tenant_id,stop.empresa_id,stop.pedido_id)
    WHERE (stop.tenant_id,stop.empresa_id,stop.ruta_id)=(route.tenant_id,route.empresa_id,route.id)
     AND (ord.numero ILIKE '%'||btrim(p_query)||'%' OR COALESCE(ord.cliente_snapshot->>'name','') ILIKE '%'||btrim(p_query)||'%')))
 ORDER BY route.fecha DESC,route.creado_en DESC,route.id LIMIT p_limit OFFSET p_offset)q;
 RETURN jsonb_build_object('items',items,'total',total,'next_offset',
  CASE WHEN p_offset+jsonb_array_length(items)<total THEN p_offset+jsonb_array_length(items) END);
END $$;

REVOKE ALL ON FUNCTION operaciones.ruta_archivar(uuid,uuid,bigint,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.ruta_archivar(uuid,uuid,bigint,text) TO mastererp_app;
