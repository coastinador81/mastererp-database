-- Opaque provider-account ownership belongs to the Uonify control plane.
-- Operational connections, attempts, events and orders remain in DynamoDB.
CREATE TABLE IF NOT EXISTS plataforma.standard_payment_account_routes (
 provider_code text NOT NULL CHECK(provider_code='STRIPE'),
 environment text NOT NULL CHECK(environment IN('test','live')),
 account_ref text NOT NULL CHECK(account_ref ~ '^acct_[A-Za-z0-9_]{3,195}$'),
 tenant_id uuid NOT NULL,
 company_id uuid NOT NULL,
 resource_set_id uuid NOT NULL,
 created_by uuid NOT NULL REFERENCES plataforma.users(id),
 created_at timestamptz NOT NULL DEFAULT transaction_timestamp(),
 PRIMARY KEY(provider_code,environment,account_ref),
 FOREIGN KEY(tenant_id,company_id) REFERENCES organizacion.companies(tenant_id,id),
 FOREIGN KEY(tenant_id,resource_set_id) REFERENCES plataforma.resource_sets(tenant_id,id)
);
ALTER TABLE plataforma.standard_payment_account_routes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON plataforma.standard_payment_account_routes FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION plataforma.standard_payment_account_reserve(
 p_company uuid,p_environment text,p_account text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();resource uuid;owner record;
BEGIN
 IF p_environment IS NULL OR p_environment NOT IN('test','live') OR p_account IS NULL
 OR p_account !~ '^acct_[A-Za-z0-9_]{3,195}$' OR p_company IS NULL THEN
  RAISE EXCEPTION 'Invalid provider account route' USING ERRCODE='22023';END IF;
 IF COALESCE(current_setting('app.current_operation',true),'') NOT IN
 ('integrations.provider_onboarding.action','integrations.provider_onboarding.complete')
 OR plataforma.has_current_tenant_capability('uonify.core','uonify.connections.manage',p_company) IS NOT TRUE THEN
  RAISE EXCEPTION 'Provider account reservation denied' USING ERRCODE='42501';END IF;
 SELECT b.resource_set_id INTO resource FROM plataforma.company_resource_bindings b
 JOIN plataforma.resource_sets r ON (r.tenant_id,r.installation_id,r.id)=
  (b.tenant_id,b.installation_id,b.resource_set_id)
 JOIN plataforma.customer_installations i ON (i.tenant_id,i.id)=(b.tenant_id,b.installation_id)
 WHERE b.tenant_id=tenant AND b.company_id=p_company AND b.status='ACTIVE'
 AND r.profile='STANDARD_SERVERLESS' AND r.status='ACTIVE' AND i.status='ACTIVE';
 IF resource IS NULL THEN
  RAISE EXCEPTION 'Standard binding unavailable' USING ERRCODE='55000';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('stripe-account:'||p_account,0));
 IF EXISTS(SELECT FROM plataforma.standard_payment_account_routes a
  WHERE a.provider_code='STRIPE' AND a.account_ref=p_account
  AND (a.tenant_id,a.company_id) IS DISTINCT FROM (tenant,p_company)) OR
 EXISTS(SELECT FROM integraciones.proveedor_onboardings p
  WHERE p.provider_code='STRIPE' AND p.provider_account_ref=p_account
  AND (p.tenant_id,p.empresa_id) IS DISTINCT FROM (tenant,p_company)) THEN
  RAISE EXCEPTION 'Provider account already belongs to another company' USING ERRCODE='23505';END IF;
 INSERT INTO plataforma.standard_payment_account_routes
  (provider_code,environment,account_ref,tenant_id,company_id,resource_set_id,created_by)
 VALUES('STRIPE',p_environment,p_account,tenant,p_company,resource,plataforma.current_app_user_id())
 ON CONFLICT DO NOTHING;
 SELECT * INTO owner FROM plataforma.standard_payment_account_routes
 WHERE provider_code='STRIPE' AND environment=p_environment AND account_ref=p_account;
 IF (owner.tenant_id,owner.company_id,owner.resource_set_id) IS DISTINCT FROM (tenant,p_company,resource) THEN
  RAISE EXCEPTION 'Provider account route ownership conflict' USING ERRCODE='23505';END IF;
END $$;

CREATE OR REPLACE FUNCTION plataforma.standard_payment_account_binding(
 p_environment text,p_account text)
RETURNS SETOF jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
 IF p_environment IS NULL OR p_environment NOT IN('test','live') OR p_account IS NULL
 OR p_account !~ '^acct_[A-Za-z0-9_]{3,195}$' THEN
  RAISE EXCEPTION 'Invalid provider account lookup' USING ERRCODE='22023';END IF;
 IF COALESCE(current_setting('app.current_operation',true),'') NOT IN
 ('integrations.provider_onboarding.webhook','integrations.payment.checkout.webhook') THEN
  RAISE EXCEPTION 'Provider account lookup denied' USING ERRCODE='42501';END IF;
 RETURN QUERY WITH owners AS (
  SELECT a.tenant_id,a.company_id FROM plataforma.standard_payment_account_routes a
   WHERE a.provider_code='STRIPE' AND a.environment=p_environment AND a.account_ref=p_account
  UNION
  -- Existing account ownership remains authoritative while its route is adopted.
  SELECT p.tenant_id,p.empresa_id FROM integraciones.proveedor_onboardings p
   JOIN plataforma.company_resource_bindings b ON (b.tenant_id,b.company_id)=(p.tenant_id,p.empresa_id)
    AND b.status IN('ACTIVE','PLANNED','MIGRATING')
   JOIN plataforma.resource_sets r ON (r.tenant_id,r.id)=(b.tenant_id,b.resource_set_id)
    AND r.profile='STANDARD_SERVERLESS'
   WHERE p.provider_code='STRIPE' AND p.provider_account_ref=p_account
   AND NOT EXISTS(SELECT FROM plataforma.standard_payment_account_routes a
    WHERE a.provider_code='STRIPE' AND a.environment=p_environment AND a.account_ref=p_account)
 ) SELECT to_jsonb(route) FROM (
  SELECT a.tenant_id,a.company_id,b.resource_set_id,b.version AS binding_version,
   b.status AS binding_status,r.resource_ref,r.profile,r.status AS resource_status,
   r.contract_version,i.status AS installation_status,i.environment,i.region
  FROM owners a
  LEFT JOIN plataforma.company_resource_bindings b ON (b.tenant_id,b.company_id)=
   (a.tenant_id,a.company_id) AND b.status IN('ACTIVE','PLANNED','MIGRATING')
  LEFT JOIN plataforma.resource_sets r ON (r.tenant_id,r.installation_id,r.id)=
   (b.tenant_id,b.installation_id,b.resource_set_id)
  LEFT JOIN plataforma.customer_installations i ON (i.tenant_id,i.id)=(b.tenant_id,b.installation_id)
 ) route;
END $$;

-- Legacy writes must respect Standard ownership under the same advisory lock.
CREATE OR REPLACE FUNCTION plataforma.guard_standard_payment_account_owner()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
 IF NEW.provider_code='STRIPE' AND NEW.provider_account_ref IS NOT NULL THEN
  PERFORM pg_advisory_xact_lock(hashtextextended('stripe-account:'||NEW.provider_account_ref,0));
  IF EXISTS(SELECT FROM plataforma.standard_payment_account_routes a
   WHERE a.provider_code='STRIPE' AND a.account_ref=NEW.provider_account_ref
   AND (a.tenant_id,a.company_id) IS DISTINCT FROM (NEW.tenant_id,NEW.empresa_id)) THEN
   RAISE EXCEPTION 'Provider account reserved for another company' USING ERRCODE='23505';END IF;
 END IF;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS guard_standard_payment_account_owner ON integraciones.proveedor_onboardings;
CREATE TRIGGER guard_standard_payment_account_owner
 BEFORE INSERT OR UPDATE OF provider_account_ref,provider_code,tenant_id,empresa_id
 ON integraciones.proveedor_onboardings FOR EACH ROW
 EXECUTE FUNCTION plataforma.guard_standard_payment_account_owner();

REVOKE ALL ON FUNCTION plataforma.standard_payment_account_reserve(uuid,text,text),
 plataforma.standard_payment_account_binding(text,text),
 plataforma.guard_standard_payment_account_owner() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION plataforma.standard_payment_account_reserve(uuid,text,text),
 plataforma.standard_payment_account_binding(text,text) TO mastererp_app;
