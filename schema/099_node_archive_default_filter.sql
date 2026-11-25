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
  AND (p_id IS NULL OR n.id=p_id)
  AND (p_estado IS NOT NULL OR p_id IS NOT NULL OR n.estado<>'ARCHIVED')
  AND (p_estado IS NULL OR n.estado=p_estado)
  ORDER BY b.name,n.id LIMIT p_limit
 ) q;
 IF p_id IS NOT NULL AND jsonb_array_length(result)=0 THEN RAISE EXCEPTION 'Node not found' USING ERRCODE='P0002'; END IF;
 RETURN CASE WHEN p_id IS NULL THEN result ELSE result->0 END;
END $$;

REVOKE ALL ON FUNCTION operaciones.nodos_leer(uuid,uuid,text,integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.nodos_leer(uuid,uuid,text,integer) TO mastererp_app;
