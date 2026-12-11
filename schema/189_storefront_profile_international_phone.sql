-- Customer contact numbers are international; payment-specific banking formats
-- remain unchanged. No identity, tenant, customer or permission reassignment.
ALTER TABLE ventas_digitales.cliente_perfiles
 DROP CONSTRAINT IF EXISTS cliente_perfiles_telefono_check;
ALTER TABLE ventas_digitales.cliente_perfiles
 ADD CONSTRAINT cliente_perfiles_telefono_check
 CHECK(telefono IS NULL OR telefono~'^\+[1-9][0-9]{6,14}$');

CREATE OR REPLACE FUNCTION ventas_digitales.cliente_perfil_actualizar(
 p_issuer text,p_subject text,p_domain text,p_name text,p_phone text,p_birth_date date,p_photo_url text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,catalogo,plataforma,pg_temp AS $$
DECLARE scope record;
BEGIN
 IF length(btrim(p_name)) NOT BETWEEN 1 AND 200 OR p_phone!~'^\+[1-9][0-9]{6,14}$'
  OR p_birth_date>current_date-interval '13 years' OR (p_photo_url IS NOT NULL AND p_photo_url!~'^https://')
  THEN RAISE EXCEPTION 'Invalid profile' USING ERRCODE='22023'; END IF;
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'digital_sales.storefront.customer.write' THEN
  RAISE EXCEPTION 'Profile update denied' USING ERRCODE='42501'; END IF;
 SELECT * INTO scope FROM ventas_digitales.cliente_contexto(p_issuer,p_subject,p_domain);
 IF scope IS NULL THEN RAISE EXCEPTION 'Customer not found' USING ERRCODE='P0002'; END IF;
 UPDATE catalogo.terceros SET nombre=btrim(p_name),version=version+1
 WHERE (tenant_id,id)=(scope.tenant_id,scope.cliente_id);
 INSERT INTO ventas_digitales.cliente_perfiles(tenant_id,empresa_id,cliente_id,telefono,fecha_nacimiento,foto_url)
 VALUES(scope.tenant_id,scope.empresa_id,scope.cliente_id,p_phone,p_birth_date,NULLIF(btrim(p_photo_url),''))
 ON CONFLICT(tenant_id,empresa_id,cliente_id) DO UPDATE SET telefono=excluded.telefono,
  fecha_nacimiento=excluded.fecha_nacimiento,foto_url=excluded.foto_url,actualizado_en=transaction_timestamp();
 RETURN ventas_digitales.cliente_portal_leer(p_issuer,p_subject,p_domain,'profile');
END $$;
