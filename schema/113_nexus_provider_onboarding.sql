-- Intentos de onboarding del plano de control. No almacena credenciales, códigos OAuth ni URLs.
CREATE TABLE IF NOT EXISTS integraciones.proveedor_onboardings (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id),
 empresa_id uuid NOT NULL,
 provider_code varchar(80) NOT NULL CHECK(provider_code ~ '^[A-Z][A-Z0-9_]{1,79}$'),
 setup_mode varchar(24) NOT NULL CHECK(setup_mode IN('CONNECT_EXISTING','CREATE_NEW')),
 connection_ref varchar(200) NOT NULL CHECK(length(btrim(connection_ref)) BETWEEN 8 AND 200),
 state_hash char(64) NOT NULL CHECK(state_hash ~ '^[0-9a-f]{64}$'),
 status varchar(24) NOT NULL DEFAULT 'STARTED'
  CHECK(status IN('STARTED','ACTION_REQUIRED','CONNECTED','ERROR','EXPIRED')),
 provider_account_ref varchar(200) CHECK(provider_account_ref IS NULL OR length(btrim(provider_account_ref)) BETWEEN 3 AND 200),
 version bigint NOT NULL DEFAULT 1 CHECK(version>0),
 expires_at timestamptz NOT NULL,
 initiated_by uuid NOT NULL REFERENCES plataforma.users(id),
 created_at timestamptz NOT NULL DEFAULT transaction_timestamp(),
 updated_at timestamptz NOT NULL DEFAULT transaction_timestamp(),
 UNIQUE(tenant_id,state_hash),
 UNIQUE(tenant_id,empresa_id,connection_ref),
 FOREIGN KEY(tenant_id,empresa_id) REFERENCES organizacion.companies(tenant_id,id)
);
CREATE INDEX IF NOT EXISTS proveedor_onboardings_company_idx
 ON integraciones.proveedor_onboardings(tenant_id,empresa_id,provider_code,created_at DESC);
ALTER TABLE integraciones.proveedor_onboardings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON integraciones.proveedor_onboardings FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION integraciones.proveedor_onboarding_iniciar(
 p_empresa uuid,p_provider_code text,p_setup_mode text,p_state_hash text,
 p_expires_at timestamptz,p_idempotency_key varchar)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,plataforma,organizacion,auditoria,public,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();actor uuid:=plataforma.current_app_user_id();
 operation text:='integrations.provider_onboarding.start';cached plataforma.idempotency_keys%ROWTYPE;
 fingerprint text;attempt_id uuid:=gen_random_uuid();connection_ref text;response jsonb;corr uuid;
BEGIN
 IF plataforma.has_current_tenant_capability('uonify.core','uonify.connections.manage',p_empresa) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM operation THEN
  RAISE EXCEPTION 'Provider onboarding denied' USING ERRCODE='42501';END IF;
 IF p_empresa IS NULL OR p_provider_code IS NULL OR p_setup_mode IS NULL OR p_state_hash IS NULL
 OR p_expires_at IS NULL OR p_idempotency_key IS NULL
 OR p_provider_code !~ '^[A-Z][A-Z0-9_]{1,79}$'
 OR p_setup_mode NOT IN('CONNECT_EXISTING','CREATE_NEW')
 OR p_state_hash !~ '^[0-9a-f]{64}$'
 OR p_expires_at NOT BETWEEN transaction_timestamp()+interval '2 minutes' AND transaction_timestamp()+interval '30 minutes'
 OR length(btrim(p_idempotency_key)) NOT BETWEEN 8 AND 128 THEN
  RAISE EXCEPTION 'Invalid provider onboarding' USING ERRCODE='22023';END IF;
 IF NOT EXISTS(SELECT 1 FROM organizacion.companies WHERE tenant_id=tenant AND id=p_empresa AND status='active') THEN
  RAISE EXCEPTION 'Company not found' USING ERRCODE='P0002';END IF;
 fingerprint:=encode(public.digest(jsonb_build_array(p_empresa,p_provider_code,p_setup_mode)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended(p_idempotency_key,0));
 SELECT * INTO cached FROM plataforma.idempotency_keys WHERE idempotency_key=p_idempotency_key;
 IF FOUND THEN
  IF cached.actor_user_id<>actor OR cached.request_tenant_id<>tenant OR cached.operation<>operation
  OR cached.request_fingerprint<>fingerprint OR cached.response_payload IS NULL THEN
   RAISE EXCEPTION 'Idempotency conflict' USING ERRCODE='23505';END IF;
  RETURN cached.response_payload;
 END IF;
 connection_ref:='connection.'||lower(p_provider_code)||'.'||attempt_id::text;
 INSERT INTO integraciones.proveedor_onboardings(id,tenant_id,empresa_id,provider_code,setup_mode,
  connection_ref,state_hash,expires_at,initiated_by)
 VALUES(attempt_id,tenant,p_empresa,p_provider_code,p_setup_mode,connection_ref,p_state_hash,p_expires_at,actor);
 response:=jsonb_build_object('attempt_id',attempt_id,'connection_ref',connection_ref,
  'provider_code',lower(p_provider_code),'setup_mode',p_setup_mode,'status','STARTED','action',NULL,'version',1);
 INSERT INTO plataforma.idempotency_keys(idempotency_key,actor_user_id,operation,resource_id,
  request_fingerprint,request_tenant_id,response_payload)
 VALUES(p_idempotency_key,actor,operation,attempt_id,fingerprint,tenant,response);
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'0.3-nexus','provider_onboarding',attempt_id,operation,corr,
  jsonb_build_object('provider_code',p_provider_code,'setup_mode',p_setup_mode,'company_id',p_empresa));
 RETURN response;
END $$;

CREATE OR REPLACE FUNCTION integraciones.proveedor_onboarding_empresa(p_empresa uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,integraciones,plataforma,organizacion,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();company organizacion.companies%ROWTYPE;
BEGIN
 IF plataforma.has_current_tenant_capability('uonify.core','uonify.connections.manage',p_empresa) IS NOT TRUE THEN
  RAISE EXCEPTION 'Provider onboarding company denied' USING ERRCODE='42501';END IF;
 SELECT * INTO company FROM organizacion.companies
 WHERE tenant_id=tenant AND id=p_empresa AND status='active';
 IF NOT FOUND THEN RAISE EXCEPTION 'Company not found' USING ERRCODE='P0002';END IF;
 RETURN jsonb_build_object('legal_name',company.legal_name,'country_code',company.country_code,
  'currency_code',company.base_currency_code);
END $$;

CREATE OR REPLACE FUNCTION integraciones.proveedor_onboarding_accion(
 p_empresa uuid,p_attempt_id uuid,p_version bigint,p_provider_account_ref text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();actor uuid:=plataforma.current_app_user_id();current integraciones.proveedor_onboardings%ROWTYPE;corr uuid;
BEGIN
 IF p_empresa IS NULL OR p_attempt_id IS NULL OR p_version IS NULL OR p_version<1 THEN
  RAISE EXCEPTION 'Invalid provider onboarding action' USING ERRCODE='22023';END IF;
 IF plataforma.has_current_tenant_capability('uonify.core','uonify.connections.manage',p_empresa) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.provider_onboarding.action' THEN
  RAISE EXCEPTION 'Provider onboarding action denied' USING ERRCODE='42501';END IF;
 SELECT * INTO current FROM integraciones.proveedor_onboardings
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_attempt_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Provider onboarding not found' USING ERRCODE='P0002';END IF;
 IF current.status='ACTION_REQUIRED'
 AND current.provider_account_ref IS NOT DISTINCT FROM NULLIF(btrim(p_provider_account_ref),'') THEN
  RETURN jsonb_build_object('attempt_id',p_attempt_id,'connection_ref',current.connection_ref,
   'provider_code',lower(current.provider_code),'setup_mode',current.setup_mode,
   'status','ACTION_REQUIRED','action',NULL,'version',current.version);
 END IF;
 IF current.version<>p_version THEN RAISE EXCEPTION 'Stale provider onboarding' USING ERRCODE='40001';END IF;
 IF current.status<>'STARTED' OR current.expires_at<=transaction_timestamp() THEN
  RAISE EXCEPTION 'Provider onboarding is not actionable' USING ERRCODE='23514';END IF;
 UPDATE integraciones.proveedor_onboardings SET status='ACTION_REQUIRED',
  provider_account_ref=NULLIF(btrim(p_provider_account_ref),''),version=version+1,updated_at=transaction_timestamp()
 WHERE id=p_attempt_id;
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'0.3-nexus','provider_onboarding',p_attempt_id,'integrations.provider_onboarding.action',corr,
  jsonb_build_object('provider_code',current.provider_code,'setup_mode',current.setup_mode,'company_id',p_empresa));
 RETURN jsonb_build_object('attempt_id',p_attempt_id,'connection_ref',current.connection_ref,
  'provider_code',lower(current.provider_code),'setup_mode',current.setup_mode,
  'status','ACTION_REQUIRED','action',NULL,'version',current.version+1);
END $$;

REVOKE ALL ON FUNCTION integraciones.proveedor_onboarding_iniciar(uuid,text,text,text,timestamptz,varchar),
 integraciones.proveedor_onboarding_empresa(uuid),
 integraciones.proveedor_onboarding_accion(uuid,uuid,bigint,text) FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION integraciones.proveedor_onboarding_iniciar(uuid,text,text,text,timestamptz,varchar),
 integraciones.proveedor_onboarding_empresa(uuid),
 integraciones.proveedor_onboarding_accion(uuid,uuid,bigint,text) TO mastererp_app;
