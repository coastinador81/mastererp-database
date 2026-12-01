-- Register a Cognito identity verified by the control plane and assign tenant ownership.
CREATE OR REPLACE FUNCTION plataforma.register_confirmed_tenant_owner(
 p_tenant_id uuid,p_email text,p_issuer text,p_subject text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,plataforma,pg_temp AS $$
DECLARE v_actor uuid:=plataforma.current_app_user_id(); v_user uuid; v_role uuid;
BEGIN
 IF p_tenant_id IS DISTINCT FROM plataforma.current_app_tenant_id()
 OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'customer.owner.assign'
 OR NOT EXISTS(
  SELECT 1 FROM plataforma.user_tenants ut JOIN plataforma.roles r ON r.id=ut.role_id
  WHERE ut.tenant_id=p_tenant_id AND ut.user_id=v_actor AND ut.status='active'
  AND r.code='tenant.owner')
 THEN RAISE EXCEPTION 'Tenant owner registration denied' USING ERRCODE='42501'; END IF;
 IF NULLIF(trim(p_email),'') IS NULL OR NULLIF(trim(p_issuer),'') IS NULL
 OR NULLIF(trim(p_subject),'') IS NULL THEN RETURN NULL; END IF;
 SELECT e.user_id INTO v_user FROM plataforma.external_identities e
 WHERE e.issuer=p_issuer AND e.subject=p_subject AND e.status='active';
 IF v_user IS NULL THEN
  SELECT u.id INTO v_user FROM plataforma.users u WHERE u.email=lower(trim(p_email));
  IF v_user IS NOT NULL THEN
   RAISE EXCEPTION 'Email belongs to another identity' USING ERRCODE='23505';
  END IF;
  v_user:=gen_random_uuid();
  INSERT INTO plataforma.users(id,email,display_name,status,identity_provider,external_identity_id)
  VALUES(v_user,lower(trim(p_email)),'Tenant owner','active','cognito',p_subject);
  INSERT INTO plataforma.external_identities(issuer,subject,user_id,status)
  VALUES(p_issuer,p_subject,v_user,'active');
 ELSIF NOT EXISTS(SELECT 1 FROM plataforma.users u WHERE u.id=v_user
                   AND u.email=lower(trim(p_email)) AND u.status='active') THEN
  RAISE EXCEPTION 'Identity does not match active owner' USING ERRCODE='23505';
 END IF;
 SELECT id INTO v_role FROM plataforma.roles WHERE code='tenant.owner';
 IF v_role IS NULL THEN RAISE EXCEPTION 'Missing owner role'; END IF;
 INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status,joined_at)
 VALUES(p_tenant_id,v_user,v_role,'active',now())
 ON CONFLICT(tenant_id,user_id) DO UPDATE SET role_id=EXCLUDED.role_id,status='active',
  joined_at=COALESCE(plataforma.user_tenants.joined_at,now()),updated_at=now();
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,
  action,correlation_id,metadata)
 VALUES(p_tenant_id,v_actor,'1.1-tenant-onboarding','tenant',p_tenant_id,
  'tenant.owner.identity_registered',
  COALESCE(NULLIF(current_setting('app.correlation_id',true),'')::uuid,gen_random_uuid()),
  jsonb_build_object('assigned_user_id',v_user));
 RETURN v_user;
END $$;
REVOKE ALL ON FUNCTION plataforma.register_confirmed_tenant_owner(uuid,text,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION plataforma.register_confirmed_tenant_owner(uuid,text,text,text) TO mastererp_app;
