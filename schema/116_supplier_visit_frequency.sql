-- Supplier visit cadence belongs to the tenant-wide supplier master, not a company profile.
ALTER TABLE catalogo.proveedores_catalogo
 ADD COLUMN IF NOT EXISTS patron_visita_dias integer;

DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM pg_constraint WHERE conname='proveedores_catalogo_visit_frequency_valid'
   AND conrelid='catalogo.proveedores_catalogo'::regclass) THEN
  ALTER TABLE catalogo.proveedores_catalogo ADD CONSTRAINT proveedores_catalogo_visit_frequency_valid
   CHECK(patron_visita_dias IS NULL OR patron_visita_dias BETWEEN 1 AND 2147483647);
 END IF;
END $$;

CREATE OR REPLACE FUNCTION catalogo.proveedor_visita_actualizar(p_company uuid,p_supplier uuid,p_days integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,catalogo,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();
BEGIN
 IF tenant IS NULL OR p_company IS NULL OR p_supplier IS NULL
  OR plataforma.has_current_tenant_capability('erp.finance','administration.parties.write',p_company) IS NOT TRUE
  OR plataforma.has_current_tenant_capability('erp.finance','administration.parties.read',p_company) IS NOT TRUE THEN
  RAISE EXCEPTION 'Supplier visit update denied' USING ERRCODE='42501';
 END IF;
 IF p_days IS NOT NULL AND p_days<1 THEN RAISE EXCEPTION 'Invalid visit interval' USING ERRCODE='22023'; END IF;
 UPDATE catalogo.proveedores_catalogo SET patron_visita_dias=p_days,actualizado_en=transaction_timestamp()
  WHERE tenant_id=tenant AND tercero_id=p_supplier;
 IF NOT FOUND THEN RAISE EXCEPTION 'Supplier not found' USING ERRCODE='P0002'; END IF;
 RETURN jsonb_build_object('patron_visita_dias',p_days::text);
END $$;
REVOKE ALL ON FUNCTION catalogo.proveedor_visita_actualizar(uuid,uuid,integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION catalogo.proveedor_visita_actualizar(uuid,uuid,integer) TO mastererp_app;

CREATE OR REPLACE FUNCTION administracion.parties_read_v3(
 p_company uuid,p_role text,p_id uuid DEFAULT NULL,p_limit integer DEFAULT 25,p_after uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,catalogo,plataforma,pg_temp AS $$
DECLARE result jsonb; tenant uuid:=plataforma.current_app_tenant_id(); days text;
BEGIN
 result:=administracion.parties_read_v2(p_company,p_role,p_id,p_limit,p_after);
 IF p_role<>'proveedor' THEN RETURN result; END IF;
 IF p_id IS NOT NULL THEN
  SELECT s.patron_visita_dias::text INTO days FROM catalogo.proveedores_catalogo s
   WHERE s.tenant_id=tenant AND s.tercero_id=p_id;
  RETURN result||jsonb_build_object('patron_visita_dias',days);
 END IF;
 SELECT COALESCE(jsonb_agg(item||jsonb_build_object('patron_visita_dias',s.patron_visita_dias::text)
   ORDER BY item->>'id'),'[]'::jsonb) INTO result
 FROM jsonb_array_elements(result) x(item)
 LEFT JOIN catalogo.proveedores_catalogo s ON s.tenant_id=tenant AND s.tercero_id=(item->>'id')::uuid;
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION administracion.parties_read_v3(uuid,text,uuid,integer,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.parties_read_v3(uuid,text,uuid,integer,uuid) TO mastererp_app;
