-- Store the first completed supplier visit in the tenant-wide supplier master.
ALTER TABLE catalogo.proveedores_catalogo
 ADD COLUMN IF NOT EXISTS fecha_primera_visita date;

CREATE OR REPLACE FUNCTION catalogo.proveedor_visita_actualizar(
 p_company uuid,p_supplier uuid,p_days integer,p_first_visit date)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,catalogo,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();
BEGIN
 IF tenant IS NULL OR p_company IS NULL OR p_supplier IS NULL
  OR plataforma.has_current_tenant_capability('erp.finance','administration.parties.write',p_company) IS NOT TRUE
  OR plataforma.has_current_tenant_capability('erp.finance','administration.parties.read',p_company) IS NOT TRUE THEN
  RAISE EXCEPTION 'Supplier visit update denied' USING ERRCODE='42501';
 END IF;
 IF p_days IS NOT NULL AND p_days NOT BETWEEN 1 AND 36500 THEN
  RAISE EXCEPTION 'Invalid visit interval' USING ERRCODE='22023'; END IF;
 UPDATE catalogo.proveedores_catalogo
  SET patron_visita_dias=p_days,fecha_primera_visita=p_first_visit,actualizado_en=transaction_timestamp()
  WHERE tenant_id=tenant AND tercero_id=p_supplier;
 IF NOT FOUND THEN RAISE EXCEPTION 'Supplier not found' USING ERRCODE='P0002'; END IF;
 RETURN jsonb_build_object('patron_visita_dias',p_days::text,'fecha_primera_visita',p_first_visit::text,
  'proxima_visita',CASE WHEN p_days IS NOT NULL AND p_first_visit IS NOT NULL THEN (p_first_visit+p_days)::text ELSE NULL END);
END $$;
REVOKE ALL ON FUNCTION catalogo.proveedor_visita_actualizar(uuid,uuid,integer) FROM mastererp_app;
REVOKE ALL ON FUNCTION catalogo.proveedor_visita_actualizar(uuid,uuid,integer,date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION catalogo.proveedor_visita_actualizar(uuid,uuid,integer,date) TO mastererp_app;

CREATE OR REPLACE FUNCTION administracion.parties_read_v4(
 p_company uuid,p_role text,p_id uuid DEFAULT NULL,p_limit integer DEFAULT 25,p_after uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,catalogo,plataforma,pg_temp AS $$
DECLARE result jsonb; tenant uuid:=plataforma.current_app_tenant_id();
BEGIN
 result:=administracion.parties_read_v3(p_company,p_role,p_id,p_limit,p_after);
 IF p_role<>'proveedor' THEN RETURN result; END IF;
 IF p_id IS NOT NULL THEN
  RETURN result||COALESCE((SELECT jsonb_build_object(
    'fecha_primera_visita',s.fecha_primera_visita::text,
    'proxima_visita',CASE WHEN s.fecha_primera_visita IS NOT NULL AND s.patron_visita_dias IS NOT NULL
      THEN (s.fecha_primera_visita+s.patron_visita_dias)::text ELSE NULL END)
   FROM catalogo.proveedores_catalogo s WHERE s.tenant_id=tenant AND s.tercero_id=p_id),'{}'::jsonb);
 END IF;
 SELECT COALESCE(jsonb_agg(item||COALESCE(jsonb_build_object(
    'fecha_primera_visita',s.fecha_primera_visita::text,
    'proxima_visita',CASE WHEN s.fecha_primera_visita IS NOT NULL AND s.patron_visita_dias IS NOT NULL
      THEN (s.fecha_primera_visita+s.patron_visita_dias)::text ELSE NULL END),'{}'::jsonb)
   ORDER BY item->>'id'),'[]'::jsonb) INTO result
 FROM jsonb_array_elements(result) x(item)
 LEFT JOIN catalogo.proveedores_catalogo s ON s.tenant_id=tenant AND s.tercero_id=(item->>'id')::uuid;
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION administracion.parties_read_v4(uuid,text,uuid,integer,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.parties_read_v4(uuid,text,uuid,integer,uuid) TO mastererp_app;
