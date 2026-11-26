-- Finalización y eventos Stripe. Nunca persiste códigos OAuth, tokens ni secretos.
ALTER TABLE integraciones.proveedor_onboardings
 ADD COLUMN IF NOT EXISTS charges_enabled boolean NOT NULL DEFAULT false,
 ADD COLUMN IF NOT EXISTS payouts_enabled boolean NOT NULL DEFAULT false,
 ADD COLUMN IF NOT EXISTS details_submitted boolean NOT NULL DEFAULT false,
 ADD COLUMN IF NOT EXISTS requirements_due_count integer NOT NULL DEFAULT 0 CHECK(requirements_due_count>=0),
 ADD COLUMN IF NOT EXISTS completed_at timestamptz,
 ADD COLUMN IF NOT EXISTS last_provider_event_at timestamptz;

CREATE UNIQUE INDEX IF NOT EXISTS proveedor_onboardings_account_idx
 ON integraciones.proveedor_onboardings(provider_code,provider_account_ref)
 WHERE provider_account_ref IS NOT NULL;

CREATE TABLE IF NOT EXISTS integraciones.proveedor_eventos_recibidos (
 provider_code varchar(80) NOT NULL,
 provider_event_id varchar(200) NOT NULL,
 tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id),
 onboarding_id uuid NOT NULL REFERENCES integraciones.proveedor_onboardings(id),
 event_type varchar(160) NOT NULL,
 provider_created_at timestamptz NOT NULL,
 received_at timestamptz NOT NULL DEFAULT transaction_timestamp(),
 PRIMARY KEY(provider_code,provider_event_id)
);
ALTER TABLE integraciones.proveedor_eventos_recibidos ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON integraciones.proveedor_eventos_recibidos FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION integraciones.proveedor_onboarding_resolver(
 p_empresa uuid,p_state_hash text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();current integraciones.proveedor_onboardings%ROWTYPE;
BEGIN
 IF p_empresa IS NULL OR p_state_hash !~ '^[0-9a-f]{64}$' THEN
  RAISE EXCEPTION 'Invalid provider onboarding state' USING ERRCODE='22023';END IF;
 IF plataforma.has_current_tenant_capability('uonify.core','uonify.connections.manage',p_empresa) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.provider_onboarding.complete' THEN
  RAISE EXCEPTION 'Provider onboarding completion denied' USING ERRCODE='42501';END IF;
 SELECT * INTO current FROM integraciones.proveedor_onboardings
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND provider_code='STRIPE' AND state_hash=p_state_hash;
 IF NOT FOUND THEN RAISE EXCEPTION 'Provider onboarding not found' USING ERRCODE='P0002';END IF;
 IF current.status NOT IN('ACTION_REQUIRED','CONNECTED') THEN
  RAISE EXCEPTION 'Provider onboarding is not completable' USING ERRCODE='23514';END IF;
 IF current.status<>'CONNECTED' AND current.expires_at<=transaction_timestamp() THEN
  UPDATE integraciones.proveedor_onboardings SET status='EXPIRED',version=version+1,
   updated_at=transaction_timestamp() WHERE id=current.id;
  RAISE EXCEPTION 'Provider onboarding expired' USING ERRCODE='23514';END IF;
 RETURN jsonb_build_object('attempt_id',current.id,'connection_ref',current.connection_ref,
  'setup_mode',current.setup_mode,'status',current.status,'provider_account_ref',current.provider_account_ref,
  'charges_enabled',current.charges_enabled,'payouts_enabled',current.payouts_enabled,
  'details_submitted',current.details_submitted,'requirements_due_count',current.requirements_due_count,
  'version',current.version);
END $$;

CREATE OR REPLACE FUNCTION integraciones.proveedor_onboarding_completar(
 p_empresa uuid,p_state_hash text,p_provider_account_ref text,p_charges_enabled boolean,
 p_payouts_enabled boolean,p_details_submitted boolean,p_requirements_due_count integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();actor uuid:=plataforma.current_app_user_id();
 current integraciones.proveedor_onboardings%ROWTYPE;next_status text;corr uuid;
BEGIN
 IF p_empresa IS NULL OR p_state_hash !~ '^[0-9a-f]{64}$'
 OR p_provider_account_ref !~ '^acct_[A-Za-z0-9_]{3,195}$'
 OR p_charges_enabled IS NULL OR p_payouts_enabled IS NULL OR p_details_submitted IS NULL
 OR p_requirements_due_count IS NULL OR p_requirements_due_count<0 THEN
  RAISE EXCEPTION 'Invalid provider onboarding completion' USING ERRCODE='22023';END IF;
 IF plataforma.has_current_tenant_capability('uonify.core','uonify.connections.manage',p_empresa) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.provider_onboarding.complete' THEN
  RAISE EXCEPTION 'Provider onboarding completion denied' USING ERRCODE='42501';END IF;
 SELECT * INTO current FROM integraciones.proveedor_onboardings
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND provider_code='STRIPE' AND state_hash=p_state_hash FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Provider onboarding not found' USING ERRCODE='P0002';END IF;
 IF current.provider_account_ref IS NOT NULL AND current.provider_account_ref<>p_provider_account_ref THEN
  RAISE EXCEPTION 'Provider account mismatch' USING ERRCODE='23514';END IF;
 IF current.status='CONNECTED' AND current.provider_account_ref=p_provider_account_ref THEN
  RETURN jsonb_build_object('connection_ref',current.connection_ref,'provider_code','stripe','status',current.status,
   'charges_enabled',current.charges_enabled,'payouts_enabled',current.payouts_enabled,
   'details_submitted',current.details_submitted,'requirements_due_count',current.requirements_due_count,
   'version',current.version);END IF;
 IF current.status<>'ACTION_REQUIRED' OR current.expires_at<=transaction_timestamp() THEN
  RAISE EXCEPTION 'Provider onboarding is not completable' USING ERRCODE='23514';END IF;
 next_status:=CASE WHEN p_charges_enabled THEN 'CONNECTED' ELSE 'ACTION_REQUIRED' END;
 UPDATE integraciones.proveedor_onboardings SET provider_account_ref=p_provider_account_ref,status=next_status,
  charges_enabled=p_charges_enabled,payouts_enabled=p_payouts_enabled,details_submitted=p_details_submitted,
  requirements_due_count=p_requirements_due_count,completed_at=CASE WHEN next_status='CONNECTED' THEN transaction_timestamp() END,
  version=version+1,updated_at=transaction_timestamp() WHERE id=current.id;
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'0.3-nexus','provider_onboarding',current.id,'integrations.provider_onboarding.complete',corr,
  jsonb_build_object('provider_code','STRIPE','company_id',p_empresa,'status',next_status,
   'charges_enabled',p_charges_enabled,'payouts_enabled',p_payouts_enabled));
 RETURN jsonb_build_object('connection_ref',current.connection_ref,'provider_code','stripe','status',next_status,
  'charges_enabled',p_charges_enabled,'payouts_enabled',p_payouts_enabled,'details_submitted',p_details_submitted,
  'requirements_due_count',p_requirements_due_count,'version',current.version+1);
END $$;

CREATE OR REPLACE FUNCTION integraciones.proveedor_onboarding_evento(
 p_provider_account_ref text,p_event_id text,p_event_type text,p_provider_created_at timestamptz,
 p_charges_enabled boolean,p_payouts_enabled boolean,p_details_submitted boolean,p_requirements_due_count integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,auditoria,pg_temp AS $$
DECLARE current integraciones.proveedor_onboardings%ROWTYPE;next_status text;inserted integer;
BEGIN
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.provider_onboarding.webhook'
 OR p_provider_account_ref !~ '^acct_[A-Za-z0-9_]{3,195}$' OR length(p_event_id) NOT BETWEEN 8 AND 200
 OR length(p_event_type) NOT BETWEEN 3 AND 160 OR p_provider_created_at IS NULL
 OR p_charges_enabled IS NULL OR p_payouts_enabled IS NULL OR p_details_submitted IS NULL
 OR p_requirements_due_count IS NULL OR p_requirements_due_count<0 THEN
  RAISE EXCEPTION 'Invalid provider event' USING ERRCODE='22023';END IF;
 SELECT * INTO current FROM integraciones.proveedor_onboardings
 WHERE provider_code='STRIPE' AND provider_account_ref=p_provider_account_ref ORDER BY created_at DESC LIMIT 1 FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Provider onboarding not found' USING ERRCODE='P0002';END IF;
 INSERT INTO integraciones.proveedor_eventos_recibidos(provider_code,provider_event_id,tenant_id,onboarding_id,event_type,provider_created_at)
 VALUES('STRIPE',p_event_id,current.tenant_id,current.id,p_event_type,p_provider_created_at)
 ON CONFLICT DO NOTHING;
 GET DIAGNOSTICS inserted=ROW_COUNT;
 IF inserted=0 OR current.last_provider_event_at IS NOT NULL AND p_provider_created_at<current.last_provider_event_at THEN
  RETURN jsonb_build_object('received',true,'duplicate_or_stale',true);END IF;
 next_status:=CASE WHEN p_charges_enabled THEN 'CONNECTED' ELSE 'ACTION_REQUIRED' END;
 UPDATE integraciones.proveedor_onboardings SET status=next_status,charges_enabled=p_charges_enabled,
  payouts_enabled=p_payouts_enabled,details_submitted=p_details_submitted,
  requirements_due_count=p_requirements_due_count,last_provider_event_at=p_provider_created_at,
  completed_at=CASE WHEN next_status='CONNECTED' THEN COALESCE(completed_at,transaction_timestamp()) END,
  version=version+1,updated_at=transaction_timestamp() WHERE id=current.id;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,metadata)
 VALUES(current.tenant_id,current.initiated_by,'0.3-nexus','provider_onboarding',current.id,
  'integrations.provider_onboarding.webhook',jsonb_build_object('provider_code','STRIPE','event_type',p_event_type,
   'status',next_status,'company_id',current.empresa_id));
 RETURN jsonb_build_object('received',true,'duplicate_or_stale',false,'status',next_status);
END $$;

REVOKE ALL ON FUNCTION integraciones.proveedor_onboarding_resolver(uuid,text),
 integraciones.proveedor_onboarding_completar(uuid,text,text,boolean,boolean,boolean,integer),
 integraciones.proveedor_onboarding_evento(text,text,text,timestamptz,boolean,boolean,boolean,integer)
 FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION integraciones.proveedor_onboarding_resolver(uuid,text),
 integraciones.proveedor_onboarding_completar(uuid,text,text,boolean,boolean,boolean,integer),
 integraciones.proveedor_onboarding_evento(text,text,text,timestamptz,boolean,boolean,boolean,integer)
 TO mastererp_app;
