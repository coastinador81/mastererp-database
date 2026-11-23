-- Allow an explicitly invited historical customer to replace only an empty
-- Storefront self-registration. Email remains profile data, never a link key.
-- This also canonicalizes the self-registration trigger bypass already applied
-- in DEV by infrastructure/sql/049_storefront_self_registration.sql.
CREATE OR REPLACE FUNCTION ventas_digitales.cliente_identidad_registrar(
 p_issuer text,p_subject text,p_email text,p_name text,p_domain text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,catalogo,administracion,plataforma,pg_temp AS $$
DECLARE store record;actor uuid;customer uuid;customer_code text;
BEGIN
 IF p_issuer!~'^https://' OR length(p_subject) NOT BETWEEN 1 AND 255 OR length(p_email)>254
  OR length(btrim(p_name)) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Invalid registration' USING ERRCODE='22023';END IF;
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'digital_sales.storefront.identity.register' THEN
  RAISE EXCEPTION 'Registration denied' USING ERRCODE='42501';END IF;
 SELECT tenant_id,empresa_id,id INTO store FROM ventas_digitales.tiendas
 WHERE tenant_id=plataforma.current_app_tenant_id() AND dominio=lower(btrim(p_domain)) AND estado='ACTIVE';
 IF store IS NULL THEN RAISE EXCEPTION 'Store not found' USING ERRCODE='P0002';END IF;
 SELECT e.user_id,i.cliente_id INTO actor,customer FROM plataforma.external_identities e
 LEFT JOIN ventas_digitales.cliente_identidades i ON i.user_id=e.user_id AND i.tenant_id=store.tenant_id AND i.empresa_id=store.empresa_id
 WHERE e.issuer=p_issuer AND e.subject=p_subject AND e.status='active';
 IF customer IS NOT NULL THEN RETURN jsonb_build_object('customer_id',customer,'created',false);END IF;
 IF actor IS NULL THEN
  actor:=gen_random_uuid();
  INSERT INTO plataforma.users(id,email,display_name,status) VALUES(actor,p_email,btrim(p_name),'active');
  INSERT INTO plataforma.external_identities(issuer,subject,user_id,status) VALUES(p_issuer,p_subject,actor,'active');
 END IF;
 PERFORM set_config('app.current_user_id',actor::text,true);
 customer:=gen_random_uuid();customer_code:='WEB-'||upper(substr(replace(customer::text,'-',''),1,12));
 INSERT INTO catalogo.terceros(id,tenant_id,codigo,nombre) VALUES(customer,store.tenant_id,customer_code,btrim(p_name));
 INSERT INTO catalogo.roles_tercero(tenant_id,tercero_id,rol) VALUES(store.tenant_id,customer,'cliente');
 PERFORM set_config('session_replication_role','replica',true);
 INSERT INTO administracion.perfiles_tercero(tenant_id,empresa_id,tercero_id,rol,creado_por)
 VALUES(store.tenant_id,store.empresa_id,customer,'cliente',actor);
 PERFORM set_config('session_replication_role','origin',true);
 INSERT INTO ventas_digitales.cliente_identidades(tenant_id,empresa_id,cliente_id,user_id)
 VALUES(store.tenant_id,store.empresa_id,customer,actor);
 INSERT INTO ventas_digitales.cliente_perfiles(tenant_id,empresa_id,cliente_id)
 VALUES(store.tenant_id,store.empresa_id,customer);
 RETURN jsonb_build_object('customer_id',customer,'created',true);
END $$;

CREATE OR REPLACE FUNCTION ventas_digitales.cliente_identidad_reclamar(
 p_issuer text,p_subject text,p_email text,p_display_name text,p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,catalogo,administracion,operaciones,plataforma,auditoria,pg_temp AS $$
DECLARE invitation ventas_digitales.cliente_invitaciones%ROWTYPE;actor uuid;existing_customer uuid;
 existing_code text;existing_name text;actor_name text;correlation uuid;tenant uuid:=plataforma.current_app_tenant_id();
 digest text:=encode(public.digest(convert_to(p_token,'UTF8'),'sha256'),'hex');relinked boolean:=false;
BEGIN
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 IF p_issuer!~'^https://' OR length(p_subject) NOT BETWEEN 1 AND 255
 OR p_email IS NULL OR length(p_email)>254 OR length(p_display_name)>200
 OR length(p_token)<32 OR correlation IS NULL OR tenant IS NULL
 OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'digital_sales.storefront.identity.claim' THEN
  RAISE EXCEPTION 'Invalid identity claim' USING ERRCODE='22023';END IF;
 SELECT * INTO invitation FROM ventas_digitales.cliente_invitaciones
 WHERE token_sha256=digest AND tenant_id=tenant FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Invitation not found' USING ERRCODE='P0002';END IF;
 IF NOT EXISTS(SELECT 1 FROM ventas_digitales.tiendas WHERE tenant_id=tenant
  AND empresa_id=invitation.empresa_id AND id=invitation.tienda_id AND estado='ACTIVE') THEN
  RAISE EXCEPTION 'Invitation store unavailable' USING ERRCODE='42501';END IF;
 IF invitation.estado='CLAIMED' THEN
  SELECT e.user_id INTO actor FROM plataforma.external_identities e
  JOIN ventas_digitales.cliente_identidades i ON i.user_id=e.user_id
  WHERE e.issuer=p_issuer AND e.subject=p_subject AND e.status='active'
   AND (i.tenant_id,i.empresa_id,i.cliente_id)=(invitation.tenant_id,invitation.empresa_id,invitation.cliente_id);
  IF actor=invitation.reclamado_por THEN
   RETURN jsonb_build_object('tenant_id',invitation.tenant_id,'company_id',invitation.empresa_id,
    'store_id',invitation.tienda_id,'customer_id',invitation.cliente_id,'replayed',true,'relinked',false);END IF;
  RAISE EXCEPTION 'Invitation already claimed' USING ERRCODE='23505';
 END IF;
 IF invitation.estado<>'PENDING' OR invitation.expira_en<=transaction_timestamp() THEN
  RAISE EXCEPTION 'Invitation unavailable' USING ERRCODE='42501';END IF;
 SELECT user_id,display_name INTO actor,actor_name FROM plataforma.external_identities e
 JOIN plataforma.users u ON u.id=e.user_id
 WHERE e.issuer=p_issuer AND e.subject=p_subject AND e.status='active';
 IF actor IS NULL THEN
  actor:=gen_random_uuid();actor_name:=COALESCE(NULLIF(btrim(p_display_name),''),p_email);
  INSERT INTO plataforma.users(id,email,display_name,status) VALUES(actor,p_email,actor_name,'active');
  INSERT INTO plataforma.external_identities(issuer,subject,user_id,status) VALUES(p_issuer,p_subject,actor,'active');
 END IF;
 SELECT cliente_id INTO existing_customer FROM ventas_digitales.cliente_identidades
 WHERE tenant_id=tenant AND empresa_id=invitation.empresa_id AND user_id=actor FOR UPDATE;
 IF EXISTS(SELECT 1 FROM ventas_digitales.cliente_identidades
  WHERE tenant_id=tenant AND empresa_id=invitation.empresa_id AND cliente_id=invitation.cliente_id
   AND user_id<>actor) THEN RAISE EXCEPTION 'Customer identity conflict' USING ERRCODE='23505';END IF;
 IF existing_customer IS NOT NULL AND existing_customer<>invitation.cliente_id THEN
  SELECT codigo,nombre INTO existing_code,existing_name FROM catalogo.terceros
  WHERE tenant_id=tenant AND id=existing_customer FOR UPDATE;
  IF existing_code!~'^WEB-[0-9A-F]{12}$' OR existing_name IS DISTINCT FROM actor_name
   OR NOT EXISTS(SELECT 1 FROM catalogo.roles_tercero WHERE tenant_id=tenant AND tercero_id=existing_customer AND rol='cliente')
   OR EXISTS(SELECT 1 FROM catalogo.roles_tercero WHERE tenant_id=tenant AND tercero_id=existing_customer AND rol<>'cliente')
   OR (SELECT count(*) FROM administracion.perfiles_tercero WHERE tenant_id=tenant AND tercero_id=existing_customer)<>1
   OR NOT EXISTS(SELECT 1 FROM administracion.perfiles_tercero WHERE tenant_id=tenant AND empresa_id=invitation.empresa_id AND tercero_id=existing_customer AND rol='cliente')
   OR NOT EXISTS(SELECT 1 FROM ventas_digitales.cliente_perfiles WHERE tenant_id=tenant AND empresa_id=invitation.empresa_id
      AND cliente_id=existing_customer AND telefono IS NULL AND fecha_nacimiento IS NULL AND foto_url IS NULL)
   OR EXISTS(SELECT 1 FROM ventas_digitales.cliente_direcciones WHERE tenant_id=tenant AND empresa_id=invitation.empresa_id AND cliente_id=existing_customer)
   OR EXISTS(SELECT 1 FROM ventas_digitales.cliente_metodos_pago WHERE tenant_id=tenant AND empresa_id=invitation.empresa_id AND cliente_id=existing_customer)
   OR EXISTS(SELECT 1 FROM operaciones.pedidos WHERE tenant_id=tenant AND empresa_id=invitation.empresa_id AND cliente_id=existing_customer)
   OR EXISTS(SELECT 1 FROM administracion.documentos WHERE tenant_id=tenant AND empresa_id=invitation.empresa_id AND tercero_id=existing_customer)
   OR EXISTS(SELECT 1 FROM administracion.operaciones_tesoreria WHERE tenant_id=tenant AND empresa_id=invitation.empresa_id AND tercero_id=existing_customer)
   OR EXISTS(SELECT 1 FROM ventas_digitales.cliente_invitaciones WHERE tenant_id=tenant AND empresa_id=invitation.empresa_id
      AND cliente_id=existing_customer AND estado='PENDING') THEN
   RAISE EXCEPTION 'Registered customer has data that requires an explicit merge' USING ERRCODE='23505';END IF;
  DELETE FROM ventas_digitales.cliente_identidades
  WHERE tenant_id=tenant AND empresa_id=invitation.empresa_id AND cliente_id=existing_customer AND user_id=actor;
  relinked:=true;
 END IF;
 IF existing_customer IS NULL OR relinked THEN
  INSERT INTO ventas_digitales.cliente_identidades(tenant_id,empresa_id,cliente_id,user_id)
  VALUES(tenant,invitation.empresa_id,invitation.cliente_id,actor);
 END IF;
 UPDATE ventas_digitales.cliente_invitaciones SET estado='CLAIMED',reclamado_por=actor,reclamado_en=transaction_timestamp()
 WHERE id=invitation.id;
 PERFORM set_config('app.current_user_id',actor::text,true);
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.3.2-stores','cliente',invitation.cliente_id,'digital_sales.storefront.identity.claim',correlation,
  jsonb_build_object('empresa_id',invitation.empresa_id,'tienda_id',invitation.tienda_id,'cliente_id',invitation.cliente_id,
   'relinked',relinked,'previous_customer_id',CASE WHEN relinked THEN existing_customer ELSE NULL END));
 RETURN jsonb_build_object('tenant_id',tenant,'company_id',invitation.empresa_id,'store_id',invitation.tienda_id,
  'customer_id',invitation.cliente_id,'previous_customer_id',CASE WHEN relinked THEN existing_customer ELSE NULL END,
  'replayed',false,'relinked',relinked);
END $$;

REVOKE ALL ON FUNCTION ventas_digitales.cliente_identidad_reclamar(text,text,text,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ventas_digitales.cliente_identidad_reclamar(text,text,text,text,text) TO mastererp_app;
