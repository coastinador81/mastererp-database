-- Finance and Ecommerce list the same tenant supplier master.
-- Company-specific commercial conditions remain in administration.perfiles_tercero.
CREATE OR REPLACE FUNCTION catalogo.proveedores_pagina(p_estado text,p_busqueda text,p_limit integer,p_offset integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,catalogo,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();items jsonb;total bigint;
BEGIN
 IF p_limit NOT BETWEEN 1 AND 100 OR p_offset<0 THEN RAISE EXCEPTION 'Invalid pagination' USING ERRCODE='22023'; END IF;
 IF plataforma.has_current_tenant_capability('erp.catalog','catalog.suppliers.read') IS NOT TRUE THEN
  RAISE EXCEPTION 'Supplier access denied' USING ERRCODE='42501'; END IF;
 SELECT count(*) INTO total FROM catalogo.proveedores_catalogo s
 JOIN catalogo.terceros t ON (t.tenant_id,t.id)=(s.tenant_id,s.tercero_id)
 WHERE s.tenant_id=tenant AND (p_estado IS NULL OR s.estado=p_estado)
  AND (NULLIF(btrim(p_busqueda),'') IS NULL OR t.nombre ILIKE '%'||btrim(p_busqueda)||'%'
   OR t.codigo ILIKE '%'||btrim(p_busqueda)||'%');
 SELECT COALESCE(jsonb_agg(item ORDER BY name,id),'[]') INTO items FROM (
  SELECT t.nombre name,t.id,jsonb_build_object('id',t.id,'code',t.codigo,'name',t.nombre,
   'status',s.estado,'contact',COALESCE(t.datos_administrativos,s.contacto,'{}'::jsonb),
   'terms',s.condiciones,'version',s.version,'updated_at',s.actualizado_en) item
  FROM catalogo.proveedores_catalogo s
  JOIN catalogo.terceros t ON (t.tenant_id,t.id)=(s.tenant_id,s.tercero_id)
  WHERE s.tenant_id=tenant AND (p_estado IS NULL OR s.estado=p_estado)
   AND (NULLIF(btrim(p_busqueda),'') IS NULL OR t.nombre ILIKE '%'||btrim(p_busqueda)||'%'
    OR t.codigo ILIKE '%'||btrim(p_busqueda)||'%')
  ORDER BY t.nombre,t.id LIMIT p_limit OFFSET p_offset) q;
 RETURN jsonb_build_object('items',items,'total',total,'limit',p_limit,'offset',p_offset);
END $$;

CREATE OR REPLACE FUNCTION catalogo.proveedores_leer(p_id uuid DEFAULT NULL,p_estado text DEFAULT NULL,p_limit integer DEFAULT 100)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,catalogo,plataforma,pg_temp AS $$
DECLARE result jsonb;
BEGIN
 IF p_limit NOT BETWEEN 1 AND 101 THEN RAISE EXCEPTION 'Invalid input' USING ERRCODE='22023'; END IF;
 IF plataforma.has_current_tenant_capability('erp.catalog','catalog.suppliers.read') IS NOT TRUE THEN
  RAISE EXCEPTION 'Supplier access denied' USING ERRCODE='42501'; END IF;
 SELECT COALESCE(jsonb_agg(item ORDER BY nombre,id),'[]') INTO result FROM (
  SELECT t.nombre,t.id,jsonb_build_object('id',t.id,'code',t.codigo,'name',t.nombre,
   'status',s.estado,'contact',COALESCE(t.datos_administrativos,s.contacto,'{}'::jsonb),
   'terms',s.condiciones,'version',s.version,'updated_at',s.actualizado_en) item
  FROM catalogo.proveedores_catalogo s
  JOIN catalogo.terceros t ON (t.tenant_id,t.id)=(s.tenant_id,s.tercero_id)
  WHERE s.tenant_id=plataforma.current_app_tenant_id() AND (p_id IS NULL OR s.tercero_id=p_id)
   AND (p_estado IS NULL OR s.estado=p_estado)
  ORDER BY t.nombre,t.id LIMIT p_limit) q;
 IF p_id IS NOT NULL AND jsonb_array_length(result)=0 THEN
  RAISE EXCEPTION 'Supplier not found' USING ERRCODE='P0002'; END IF;
 RETURN CASE WHEN p_id IS NULL THEN result ELSE result->0 END;
END $$;

REVOKE ALL ON FUNCTION catalogo.proveedores_pagina(text,text,integer,integer),
 catalogo.proveedores_leer(uuid,text,integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION catalogo.proveedores_pagina(text,text,integer,integer),
 catalogo.proveedores_leer(uuid,text,integer) TO mastererp_app;

CREATE OR REPLACE FUNCTION administracion.parties_read_v2(
 p_company uuid,p_role text,p_id uuid DEFAULT NULL,p_limit integer DEFAULT 25,p_after uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,catalogo,plataforma,organizacion,pg_temp AS $$
DECLARE result jsonb;
BEGIN
 IF p_company IS NULL OR p_role IS NULL OR p_role NOT IN ('cliente','proveedor')
 OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 101 THEN
  RAISE EXCEPTION 'Invalid input' USING ERRCODE='22023'; END IF;
 IF plataforma.has_current_tenant_capability('erp.finance','administration.parties.read',p_company) IS NOT TRUE THEN
  RAISE EXCEPTION 'Party access denied' USING ERRCODE='42501'; END IF;

 IF p_role='proveedor' THEN
  SELECT COALESCE(jsonb_agg(item ORDER BY id),'[]') INTO result FROM (
   SELECT t.id,jsonb_build_object(
    'id',t.id,'profile_id',p.id,'company_id',p_company,
    'company_linked',p.id IS NOT NULL,'codigo',t.codigo,'nombre',t.nombre,'version',t.version,
    'profile_version',COALESCE(p.version,0),
    'datos_generales',COALESCE((SELECT jsonb_object_agg(k,v)
      FROM jsonb_each(COALESCE(t.datos_administrativos,s.contacto,'{}'::jsonb)) e(k,v)
      WHERE k IN ('nombre_comercial','tipo_persona','pais_fiscal','tipo_identificacion','numero_identificacion',
       'direccion','direccion_complementaria','ciudad','municipio','region','codigo_postal','pais','email',
       'telefono','telefono_alterno','sitio_web','observaciones')),'{}'::jsonb),
    'contactos',CASE WHEN jsonb_typeof(COALESCE(t.datos_administrativos,s.contacto)->'personas')='array'
      THEN COALESCE(t.datos_administrativos,s.contacto)->'personas' ELSE '[]'::jsonb END,
    'catalog_version',s.version,'catalog_status',s.estado,
    'condiciones',COALESCE(p.datos_comerciales,'{}'::jsonb)||jsonb_build_object(
      'plazo_pago_dias',COALESCE((SELECT c.dias_plazo::text FROM administracion.condiciones_comerciales c
       WHERE c.id=p.condicion_id AND c.tenant_id=p.tenant_id AND c.empresa_id=p.empresa_id),''),
      'descuento_pronto_pago',COALESCE((SELECT d.porcentaje::text FROM administracion.descuentos_pronto_pago d
       WHERE d.condicion_id=p.condicion_id AND d.tenant_id=p.tenant_id AND d.empresa_id=p.empresa_id LIMIT 1),''),
      'plazo_pronto_pago_dias',COALESCE((SELECT d.hasta_dias::text FROM administracion.descuentos_pronto_pago d
       WHERE d.condicion_id=p.condicion_id AND d.tenant_id=p.tenant_id AND d.empresa_id=p.empresa_id LIMIT 1),'')),
    'origen','catalogo',
    'contacto_ecommerce',NULL,
    'roles',COALESCE((SELECT jsonb_agg(x.rol ORDER BY x.rol) FROM administracion.perfiles_tercero x
      WHERE x.tenant_id=t.tenant_id AND x.empresa_id=p_company AND x.tercero_id=t.id),'[]'::jsonb)) item
   FROM catalogo.proveedores_catalogo s
   JOIN catalogo.terceros t ON (t.tenant_id,t.id)=(s.tenant_id,s.tercero_id)
   LEFT JOIN administracion.perfiles_tercero p ON (p.tenant_id,p.empresa_id,p.tercero_id,p.rol)=
      (t.tenant_id,p_company,t.id,'proveedor')
   WHERE t.tenant_id=plataforma.current_app_tenant_id()
    AND (p_id IS NULL OR t.id=p_id) AND (p_after IS NULL OR t.id>p_after)
   ORDER BY t.id LIMIT p_limit) q;
 ELSE
  SELECT COALESCE(jsonb_agg(item ORDER BY id),'[]') INTO result FROM (
   SELECT t.id,jsonb_build_object('id',t.id,'profile_id',p.id,'company_id',p.empresa_id,
    'company_linked',true,'codigo',t.codigo,'nombre',t.nombre,'version',t.version,'profile_version',p.version,
    'datos_generales',COALESCE((SELECT jsonb_object_agg(k,v) FROM jsonb_each(COALESCE(t.datos_administrativos,s.contacto,'{}'::jsonb)) e(k,v)
      WHERE k IN ('nombre_comercial','tipo_persona','pais_fiscal','tipo_identificacion','numero_identificacion',
       'direccion','direccion_complementaria','ciudad','municipio','region','codigo_postal','pais','email',
       'telefono','telefono_alterno','sitio_web','observaciones')),'{}'::jsonb),
    'contactos',CASE WHEN jsonb_typeof(COALESCE(t.datos_administrativos,s.contacto)->'personas')='array'
      THEN COALESCE(t.datos_administrativos,s.contacto)->'personas' ELSE '[]'::jsonb END,
    'catalog_version',COALESCE(s.version,0),'catalog_status',s.estado,
    'condiciones',COALESCE(p.datos_comerciales,'{}'::jsonb)||jsonb_build_object(
      'plazo_pago_dias',COALESCE((SELECT c.dias_plazo::text FROM administracion.condiciones_comerciales c
       WHERE c.id=p.condicion_id AND c.tenant_id=p.tenant_id AND c.empresa_id=p.empresa_id),''),
      'descuento_pronto_pago',COALESCE((SELECT d.porcentaje::text FROM administracion.descuentos_pronto_pago d
       WHERE d.condicion_id=p.condicion_id AND d.tenant_id=p.tenant_id AND d.empresa_id=p.empresa_id LIMIT 1),''),
      'plazo_pronto_pago_dias',COALESCE((SELECT d.hasta_dias::text FROM administracion.descuentos_pronto_pago d
       WHERE d.condicion_id=p.condicion_id AND d.tenant_id=p.tenant_id AND d.empresa_id=p.empresa_id LIMIT 1),'')),
    'origen',CASE WHEN EXISTS(SELECT 1 FROM ventas_digitales.cliente_identidades ci
      WHERE ci.tenant_id=p.tenant_id AND ci.empresa_id=p.empresa_id AND ci.cliente_id=t.id)
      THEN 'ecommerce' ELSE 'sin_canal_identificado' END,
    'contacto_ecommerce',CASE WHEN p_role='cliente' THEN (SELECT jsonb_build_object('telefono',ec.telefono,'email',u.email)
      FROM ventas_digitales.cliente_identidades ci JOIN plataforma.users u ON u.id=ci.user_id
      LEFT JOIN ventas_digitales.cliente_perfiles ec ON (ec.tenant_id,ec.empresa_id,ec.cliente_id)=(ci.tenant_id,ci.empresa_id,ci.cliente_id)
      WHERE (ci.tenant_id,ci.empresa_id,ci.cliente_id)=(p.tenant_id,p.empresa_id,t.id)) ELSE NULL END,
    'roles',(SELECT jsonb_agg(x.rol ORDER BY x.rol) FROM administracion.perfiles_tercero x
      WHERE x.tenant_id=p.tenant_id AND x.empresa_id=p.empresa_id AND x.tercero_id=t.id)) item
   FROM catalogo.terceros t JOIN administracion.perfiles_tercero p
    ON (p.tenant_id,p.tercero_id)=(t.tenant_id,t.id)
   LEFT JOIN catalogo.proveedores_catalogo s ON (s.tenant_id,s.tercero_id)=(t.tenant_id,t.id)
   WHERE t.tenant_id=plataforma.current_app_tenant_id() AND p.empresa_id=p_company AND p.rol=p_role
    AND (p_id IS NULL OR t.id=p_id) AND (p_after IS NULL OR t.id>p_after)
   ORDER BY t.id LIMIT p_limit) q;
 END IF;

 IF p_id IS NOT NULL AND jsonb_array_length(result)=0 THEN
  RAISE EXCEPTION 'Party not found' USING ERRCODE='P0002'; END IF;
 RETURN CASE WHEN p_id IS NULL THEN result ELSE result->0 END;
END $$;
REVOKE ALL ON FUNCTION administracion.parties_read_v2(uuid,text,uuid,integer,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.parties_read_v2(uuid,text,uuid,integer,uuid) TO mastererp_app;
