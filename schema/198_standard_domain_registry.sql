-- Global ownership registry, retained in Uonify's control plane.
CREATE TABLE IF NOT EXISTS plataforma.standard_store_domain_ownership(
 domain text PRIMARY KEY CHECK(domain=lower(domain) AND domain~'^[a-z0-9.-]+$'),
 tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id),
 company_id uuid NOT NULL,
 store_id uuid NOT NULL,
 reserved_at timestamptz NOT NULL DEFAULT transaction_timestamp(),
 FOREIGN KEY(tenant_id,company_id) REFERENCES organizacion.companies(tenant_id,id)
);
ALTER TABLE plataforma.standard_store_domain_ownership ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON plataforma.standard_store_domain_ownership FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION plataforma.standard_store_domain_reserve(p_company uuid,p_store uuid,p_domain text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); owner record;
BEGIN
 IF plataforma.has_current_tenant_capability('digital_sales.ecommerce','digital_sales.ecommerce.write',p_company) IS NOT TRUE
 OR current_setting('app.current_operation',true) IS DISTINCT FROM 'digital_sales.ecommerce.configure'
 OR p_store IS NULL OR p_domain IS NULL OR p_domain!~'^[a-z0-9][a-z0-9.-]{1,251}[a-z0-9]$'
 OR position('.' IN p_domain)=0 THEN RAISE EXCEPTION 'Domain reservation denied' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT FROM plataforma.company_resource_bindings b
 JOIN plataforma.resource_sets r ON (r.tenant_id,r.id)=(b.tenant_id,b.resource_set_id)
 JOIN plataforma.customer_installations i ON (i.tenant_id,i.id)=(b.tenant_id,b.installation_id)
 WHERE b.tenant_id=tenant AND b.company_id=p_company AND b.status='ACTIVE'
 AND r.profile='STANDARD_SERVERLESS' AND r.status='ACTIVE' AND i.status='ACTIVE') THEN
  RAISE EXCEPTION 'Standard binding unavailable' USING ERRCODE='55000';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(p_domain,0));
 IF EXISTS(SELECT FROM ventas_digitales.tienda_dominios d WHERE d.dominio=p_domain
 AND (d.tenant_id,d.empresa_id,d.tienda_id) IS DISTINCT FROM (tenant,p_company,p_store))
 OR EXISTS(SELECT FROM ventas_digitales.tiendas s WHERE s.dominio=p_domain
 AND (s.tenant_id,s.empresa_id,s.id) IS DISTINCT FROM (tenant,p_company,p_store)) THEN
  RAISE EXCEPTION 'Domain already owned' USING ERRCODE='23505';END IF;
 INSERT INTO plataforma.standard_store_domain_ownership(domain,tenant_id,company_id,store_id)
 VALUES(p_domain,tenant,p_company,p_store) ON CONFLICT(domain) DO NOTHING;
 SELECT * INTO owner FROM plataforma.standard_store_domain_ownership WHERE domain=p_domain;
 IF (owner.tenant_id,owner.company_id,owner.store_id) IS DISTINCT FROM (tenant,p_company,p_store) THEN
  RAISE EXCEPTION 'Domain already reserved' USING ERRCODE='23505';END IF;
END $$;
REVOKE ALL ON FUNCTION plataforma.standard_store_domain_reserve(uuid,uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION plataforma.standard_store_domain_reserve(uuid,uuid,text) TO mastererp_app;

-- Legacy writes must also respect names reserved by Standard stores.
CREATE OR REPLACE FUNCTION plataforma.standard_store_domain_owner_guard()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE store uuid;
BEGIN
 store:=(to_jsonb(NEW)->>CASE WHEN TG_TABLE_NAME='tiendas' THEN 'id' ELSE 'tienda_id' END)::uuid;
 PERFORM pg_advisory_xact_lock(hashtextextended(NEW.dominio,0));
 IF EXISTS(SELECT FROM plataforma.standard_store_domain_ownership r WHERE r.domain=NEW.dominio
 AND (r.tenant_id,r.company_id,r.store_id) IS DISTINCT FROM (NEW.tenant_id,NEW.empresa_id,store)) THEN
  RAISE EXCEPTION 'Domain already reserved' USING ERRCODE='23505';END IF;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS standard_domain_owner_guard ON ventas_digitales.tiendas;
CREATE TRIGGER standard_domain_owner_guard BEFORE INSERT OR UPDATE OF dominio
 ON ventas_digitales.tiendas FOR EACH ROW EXECUTE FUNCTION plataforma.standard_store_domain_owner_guard();
DROP TRIGGER IF EXISTS standard_domain_owner_guard ON ventas_digitales.tienda_dominios;
CREATE TRIGGER standard_domain_owner_guard BEFORE INSERT OR UPDATE OF dominio
 ON ventas_digitales.tienda_dominios FOR EACH ROW EXECUTE FUNCTION plataforma.standard_store_domain_owner_guard();
REVOKE ALL ON FUNCTION plataforma.standard_store_domain_owner_guard() FROM PUBLIC,mastererp_app;
