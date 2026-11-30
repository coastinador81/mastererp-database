-- Explicit control-plane assignment of a previously verified identity as tenant owner.
-- Email never creates or links an identity: the target must already have an active
-- external identity established by the trusted authentication flow.
CREATE OR REPLACE FUNCTION plataforma.assign_verified_tenant_owner(
 p_tenant_id uuid,p_email text)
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
 THEN RAISE EXCEPTION 'Tenant owner assignment denied' USING ERRCODE='42501'; END IF;
 SELECT u.id INTO v_user FROM plataforma.users u
 WHERE u.email=lower(trim(p_email)) AND u.status='active'
 AND EXISTS(SELECT 1 FROM plataforma.external_identities e
            WHERE e.user_id=u.id AND e.status='active');
 IF v_user IS NULL THEN RETURN NULL; END IF;
 SELECT id INTO v_role FROM plataforma.roles WHERE code='tenant.owner';
 IF v_role IS NULL THEN RAISE EXCEPTION 'Missing owner role'; END IF;
 INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status,joined_at)
 VALUES(p_tenant_id,v_user,v_role,'active',now())
 ON CONFLICT(tenant_id,user_id) DO UPDATE SET role_id=EXCLUDED.role_id,
  status='active',joined_at=COALESCE(plataforma.user_tenants.joined_at,now()),updated_at=now();
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,
  action,correlation_id,metadata)
 VALUES(p_tenant_id,v_actor,'1.1-tenant-onboarding','tenant',p_tenant_id,
  'tenant.owner.assigned',COALESCE(NULLIF(current_setting('app.correlation_id',true),'')::uuid,gen_random_uuid()),
  jsonb_build_object('assigned_user_id',v_user));
 RETURN v_user;
END $$;
REVOKE ALL ON FUNCTION plataforma.assign_verified_tenant_owner(uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION plataforma.assign_verified_tenant_owner(uuid,text) TO mastererp_app;
