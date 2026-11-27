-- Uonify Core is the non-commercial platform base. Existing and future tenants
-- receive its binding; permissions remain independently enforced by their role.
INSERT INTO plataforma.tenant_modules (tenant_id, module_id, status)
SELECT t.id, m.id, 'active'
FROM plataforma.tenants t
JOIN plataforma.modules m ON m.code = 'uonify.core'
WHERE t.deleted_at IS NULL
ON CONFLICT (tenant_id, module_id) DO NOTHING;

CREATE OR REPLACE FUNCTION plataforma.create_tenant_with_owner(
 p_code varchar,p_slug varchar,p_name varchar,p_tenant_type varchar,
 p_owner_user_id uuid,p_idempotency_key varchar DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, plataforma, pg_temp AS $$
DECLARE
 v_tenant_id uuid; v_role uuid; v_cache plataforma.idempotency_keys%ROWTYPE;
 v_fingerprint text;
BEGIN
 IF plataforma.current_app_user_id() IS NULL
 OR p_owner_user_id IS DISTINCT FROM plataforma.current_app_user_id()
 OR plataforma.current_app_tenant_id() IS NOT NULL
 OR NOT EXISTS(SELECT 1 FROM plataforma.users WHERE id=p_owner_user_id AND status='active')
 THEN RAISE EXCEPTION 'Unauthorized tenant creation' USING ERRCODE='42501'; END IF;
 v_fingerprint:=encode(sha256(convert_to(jsonb_build_object(
  'actor',p_owner_user_id,'tenant_context',NULL,'operation','tenant.create',
  'code',p_code,'slug',p_slug,'name',p_name,'type',p_tenant_type)::text,'UTF8')),'hex');
 IF p_idempotency_key IS NOT NULL THEN
  IF length(p_idempotency_key) NOT BETWEEN 1 AND 128 THEN
   RAISE EXCEPTION 'Invalid idempotency key' USING ERRCODE='22023'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_idempotency_key,0));
  SELECT * INTO v_cache FROM plataforma.idempotency_keys WHERE idempotency_key=p_idempotency_key;
  IF FOUND THEN
   IF v_cache.actor_user_id<>p_owner_user_id OR v_cache.operation<>'tenant.create' THEN
    RAISE EXCEPTION 'Idempotency key unavailable' USING ERRCODE='42501'; END IF;
   IF v_cache.request_fingerprint IS DISTINCT FROM v_fingerprint OR v_cache.expires_at<=now() THEN
    RAISE EXCEPTION 'Idempotency request conflict' USING ERRCODE='23505'; END IF;
   RETURN (v_cache.response_body->>'tenant_id')::uuid;
  END IF;
 END IF;
 SELECT id INTO v_role FROM plataforma.roles WHERE code='tenant.owner';
 IF v_role IS NULL THEN RAISE EXCEPTION 'Missing owner role'; END IF;
 INSERT INTO plataforma.tenants(code,slug,name,tenant_type,status)
 VALUES(p_code,p_slug,p_name,p_tenant_type,'draft') RETURNING id INTO v_tenant_id;
 INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status,joined_at)
 VALUES(v_tenant_id,p_owner_user_id,v_role,'active',now());
 INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
 SELECT v_tenant_id,id,'active' FROM plataforma.modules WHERE code='uonify.core';
 IF NOT FOUND THEN RAISE EXCEPTION 'Missing Uonify Core module'; END IF;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(v_tenant_id,p_owner_user_id,'1.1-tenant-onboarding','tenant',v_tenant_id,'tenant.created',
 COALESCE(NULLIF(current_setting('app.correlation_id',true),'')::uuid,gen_random_uuid()),jsonb_build_object('result','succeeded'));
 IF p_idempotency_key IS NOT NULL THEN
  INSERT INTO plataforma.idempotency_keys(idempotency_key,actor_user_id,operation,resource_id,response_body,request_fingerprint)
  VALUES(p_idempotency_key,p_owner_user_id,'tenant.create',v_tenant_id,
   jsonb_build_object('tenant_id',v_tenant_id),v_fingerprint);
 END IF;
 RETURN v_tenant_id;
END $$;
REVOKE ALL ON FUNCTION plataforma.create_tenant_with_owner(varchar,varchar,varchar,varchar,uuid,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION plataforma.create_tenant_with_owner(varchar,varchar,varchar,varchar,uuid,varchar) TO mastererp_app;
