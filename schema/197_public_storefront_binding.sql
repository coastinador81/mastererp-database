-- Public storefronts may resolve only their domain's operational binding.
CREATE OR REPLACE FUNCTION plataforma.storefront_public_binding(p_domain text)
RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, pg_temp AS $$
 SELECT to_jsonb(binding) FROM (
  SELECT d.tenant_id,d.empresa_id AS company_id,b.resource_set_id,b.version AS binding_version,
   b.status AS binding_status,r.resource_ref,r.profile,r.status AS resource_status,
   r.contract_version,i.status AS installation_status,i.environment,i.region
  FROM ventas_digitales.tienda_dominios d
  LEFT JOIN plataforma.company_resource_bindings b
   ON (b.tenant_id,b.company_id)=(d.tenant_id,d.empresa_id)
   AND b.status IN ('ACTIVE','PLANNED','MIGRATING')
  LEFT JOIN plataforma.resource_sets r
   ON (r.tenant_id,r.installation_id,r.id)=(b.tenant_id,b.installation_id,b.resource_set_id)
  LEFT JOIN plataforma.customer_installations i
   ON (i.tenant_id,i.id)=(b.tenant_id,b.installation_id)
  WHERE d.tenant_id=plataforma.current_app_tenant_id() AND d.dominio=lower(p_domain)
   AND d.estado='ACTIVE'
 ) binding
$$;
REVOKE ALL ON FUNCTION plataforma.storefront_public_binding(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION plataforma.storefront_public_binding(text) TO mastererp_app;

-- Persist a verified principal independently of the tenant's operational customer.
CREATE OR REPLACE FUNCTION plataforma.storefront_registration_actor(
 p_domain text,p_issuer text,p_subject text,p_email text,p_name text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE actor uuid;
BEGIN
 IF coalesce(current_setting('app.current_operation',true),'') NOT IN
 ('digital_sales.storefront.identity.register','digital_sales.storefront.identity.claim')
 OR NOT EXISTS(SELECT 1 FROM plataforma.storefront_public_binding(p_domain) b
  WHERE b->>'profile'='STANDARD_SERVERLESS' AND b->>'binding_status'='ACTIVE'
  AND b->>'installation_status'='ACTIVE' AND b->>'resource_status'='ACTIVE') THEN
  RAISE EXCEPTION 'Store registration unavailable' USING ERRCODE='42501';
 END IF;
 IF p_issuer IS NULL OR p_issuer NOT LIKE 'https://%' OR coalesce(length(p_subject),0) NOT BETWEEN 1 AND 255
 OR coalesce(length(p_email),0) NOT BETWEEN 1 AND 254 OR coalesce(length(trim(p_name)),0) NOT BETWEEN 1 AND 200 THEN
  RAISE EXCEPTION 'Invalid registration' USING ERRCODE='22023';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(jsonb_build_array(p_issuer,p_subject)::text,0));
 actor:=plataforma.resolve_external_identity(p_issuer,p_subject);
 IF actor IS NOT NULL THEN RETURN actor; END IF;
 IF EXISTS(SELECT 1 FROM plataforma.external_identities WHERE issuer=p_issuer AND subject=p_subject) THEN
  RAISE EXCEPTION 'Identity inactive' USING ERRCODE='42501';
 END IF;
 INSERT INTO plataforma.users(email,display_name,status) VALUES(p_email,trim(p_name),'active') RETURNING id INTO actor;
 INSERT INTO plataforma.external_identities(issuer,subject,user_id,status) VALUES(p_issuer,p_subject,actor,'active');
 RETURN actor;
END $$;
REVOKE ALL ON FUNCTION plataforma.storefront_registration_actor(text,text,text,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION plataforma.storefront_registration_actor(text,text,text,text,text) TO mastererp_app;

-- Products belong to the tenant. A company partition can serve the catalog
-- only when it contains the tenant's sole company.
CREATE OR REPLACE FUNCTION plataforma.catalog_operational_company()
RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); company uuid;
BEGIN
 IF plataforma.user_has_tenant_access(tenant) IS NOT TRUE THEN
  RAISE EXCEPTION 'Tenant access denied' USING ERRCODE='42501';
 END IF;
 IF NOT EXISTS(SELECT FROM plataforma.company_resource_bindings b
  JOIN plataforma.resource_sets r ON (r.tenant_id,r.id)=(b.tenant_id,b.resource_set_id)
  WHERE b.tenant_id=tenant AND b.status IN ('ACTIVE','PLANNED','MIGRATING')
  AND r.profile='STANDARD_SERVERLESS') THEN RETURN NULL; END IF;
 SELECT CASE WHEN count(*)=1 THEN (array_agg(id))[1] END INTO company
  FROM organizacion.companies WHERE tenant_id=tenant;
 IF company IS NULL THEN
  RAISE EXCEPTION 'Tenant-wide catalog requires a shared catalog binding' USING ERRCODE='55000';
 END IF;
 RETURN company;
END $$;
REVOKE ALL ON FUNCTION plataforma.catalog_operational_company() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION plataforma.catalog_operational_company() TO mastererp_app;
