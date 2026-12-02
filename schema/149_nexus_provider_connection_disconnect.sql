-- Audited, non-destructive disconnection for NEXUS payment providers.
ALTER TABLE integraciones.proveedor_onboardings
 ADD COLUMN IF NOT EXISTS disconnected_at timestamptz,
 ADD COLUMN IF NOT EXISTS disconnected_by uuid REFERENCES plataforma.users(id);

ALTER TABLE integraciones.proveedor_onboardings
 DROP CONSTRAINT IF EXISTS proveedor_onboardings_status_check;
ALTER TABLE integraciones.proveedor_onboardings
 ADD CONSTRAINT proveedor_onboardings_status_check
 CHECK(status IN('STARTED','ACTION_REQUIRED','CONNECTED','ERROR','EXPIRED','DISCONNECTED'));

CREATE OR REPLACE FUNCTION integraciones.proveedor_conexion_desconexion_contexto(
 p_empresa uuid,p_provider_code text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,integraciones,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();current integraciones.proveedor_onboardings%ROWTYPE;
BEGIN
 IF p_empresa IS NULL OR p_provider_code !~ '^[A-Z][A-Z0-9_]{1,79}$' THEN
  RAISE EXCEPTION 'Invalid provider disconnect context' USING ERRCODE='22023';END IF;
 IF plataforma.has_current_tenant_capability('uonify.core','uonify.connections.manage',p_empresa) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.provider_connection.disconnect' THEN
  RAISE EXCEPTION 'Provider disconnect denied' USING ERRCODE='42501';END IF;
 SELECT * INTO current FROM integraciones.proveedor_onboardings
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND provider_code=p_provider_code
 ORDER BY created_at DESC LIMIT 1;
 IF NOT FOUND THEN RAISE EXCEPTION 'Provider connection not found' USING ERRCODE='P0002';END IF;
 RETURN jsonb_build_object('setup_mode',current.setup_mode,'status',current.status,
  'provider_account_ref',current.provider_account_ref,'version',current.version);
END $$;

CREATE OR REPLACE FUNCTION integraciones.proveedor_conexion_desconectar(
 p_empresa uuid,p_provider_code text,p_expected_version bigint,p_idempotency_key text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();actor uuid:=plataforma.current_app_user_id();
 current integraciones.proveedor_onboardings%ROWTYPE;corr uuid;
BEGIN
 IF p_empresa IS NULL OR p_provider_code !~ '^[A-Z][A-Z0-9_]{1,79}$'
 OR p_expected_version IS NULL OR p_expected_version<1
 OR length(btrim(p_idempotency_key)) NOT BETWEEN 8 AND 128 THEN
  RAISE EXCEPTION 'Invalid provider disconnect' USING ERRCODE='22023';END IF;
 IF plataforma.has_current_tenant_capability('uonify.core','uonify.connections.manage',p_empresa) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.provider_connection.disconnect' THEN
  RAISE EXCEPTION 'Provider disconnect denied' USING ERRCODE='42501';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(p_idempotency_key,0));
 SELECT * INTO current FROM integraciones.proveedor_onboardings
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND provider_code=p_provider_code
 ORDER BY created_at DESC LIMIT 1 FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Provider connection not found' USING ERRCODE='P0002';END IF;
 IF current.status='DISCONNECTED' THEN
  RETURN jsonb_build_object('connection_ref',current.connection_ref,'provider_code',lower(current.provider_code),
   'setup_mode',current.setup_mode,'status','DISCONNECTED','version',current.version,
   'updated_at',current.updated_at);END IF;
 IF current.version<>p_expected_version THEN
  RAISE EXCEPTION 'Stale provider connection' USING ERRCODE='40001';END IF;
 UPDATE integraciones.proveedor_onboardings SET status='DISCONNECTED',charges_enabled=false,
  payouts_enabled=false,requirements_due_count=0,disconnected_at=transaction_timestamp(),
  disconnected_by=actor,version=version+1,updated_at=transaction_timestamp() WHERE id=current.id;
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'0.3-nexus','provider_onboarding',current.id,
  'integrations.provider_connection.disconnect',corr,
  jsonb_build_object('provider_code',p_provider_code,'company_id',p_empresa,'setup_mode',current.setup_mode));
 RETURN jsonb_build_object('connection_ref',current.connection_ref,'provider_code',lower(current.provider_code),
  'setup_mode',current.setup_mode,'status','DISCONNECTED','version',current.version+1,
  'updated_at',transaction_timestamp());
END $$;

CREATE OR REPLACE FUNCTION integraciones.proveedor_conexion_actual(p_empresa uuid,p_provider_code text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,integraciones,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();current integraciones.proveedor_onboardings%ROWTYPE;
BEGIN
 IF p_empresa IS NULL OR p_provider_code !~ '^[A-Z][A-Z0-9_]{1,79}$' THEN
  RAISE EXCEPTION 'Invalid provider connection query' USING ERRCODE='22023';END IF;
 IF plataforma.has_current_tenant_capability('uonify.core','uonify.connections.manage',p_empresa) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.provider_connection.read' THEN
  RAISE EXCEPTION 'Provider connection read denied' USING ERRCODE='42501';END IF;
 SELECT * INTO current FROM integraciones.proveedor_onboardings
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND provider_code=p_provider_code
 ORDER BY created_at DESC LIMIT 1;
 IF NOT FOUND THEN RETURN jsonb_build_object('provider_code',lower(p_provider_code),'status','DISCONNECTED');END IF;
 RETURN jsonb_build_object('connection_ref',current.connection_ref,'provider_code',lower(current.provider_code),
  'setup_mode',current.setup_mode,'status',CASE WHEN current.status='STARTED' THEN 'ACTION_REQUIRED' ELSE current.status END,
  'account_last4',CASE WHEN current.provider_account_ref IS NULL THEN NULL ELSE right(current.provider_account_ref,4) END,
  'charges_enabled',current.charges_enabled,'payouts_enabled',current.payouts_enabled,
  'details_submitted',current.details_submitted,'requirements_due_count',current.requirements_due_count,
  'version',current.version,'updated_at',current.updated_at,'disconnected_at',current.disconnected_at);
END $$;

-- Keep the original verified webhook implementation behind a disconnect guard.
DO $$ BEGIN
 IF to_regprocedure('integraciones.proveedor_onboarding_evento_activo(text,text,text,timestamp with time zone,boolean,boolean,boolean,integer)') IS NULL THEN
  ALTER FUNCTION integraciones.proveedor_onboarding_evento(text,text,text,timestamptz,boolean,boolean,boolean,integer)
   RENAME TO proveedor_onboarding_evento_activo;
 ELSE
  DROP FUNCTION integraciones.proveedor_onboarding_evento(text,text,text,timestamptz,boolean,boolean,boolean,integer);
 END IF;
END $$;
CREATE FUNCTION integraciones.proveedor_onboarding_evento(
 p_provider_account_ref text,p_event_id text,p_event_type text,p_provider_created_at timestamptz,
 p_charges_enabled boolean,p_payouts_enabled boolean,p_details_submitted boolean,p_requirements_due_count integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,pg_temp AS $$
DECLARE connection_status text;
BEGIN
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.provider_onboarding.webhook'
 OR p_provider_account_ref !~ '^acct_[A-Za-z0-9_]{3,195}$' OR length(p_event_id) NOT BETWEEN 8 AND 200
 OR length(p_event_type) NOT BETWEEN 3 AND 160 OR p_provider_created_at IS NULL
 OR p_charges_enabled IS NULL OR p_payouts_enabled IS NULL OR p_details_submitted IS NULL
 OR p_requirements_due_count IS NULL OR p_requirements_due_count<0 THEN
  RAISE EXCEPTION 'Invalid provider event' USING ERRCODE='22023';END IF;
 SELECT status INTO connection_status FROM integraciones.proveedor_onboardings
 WHERE provider_code='STRIPE' AND provider_account_ref=p_provider_account_ref
 ORDER BY created_at DESC LIMIT 1;
 IF connection_status='DISCONNECTED' THEN
  RETURN jsonb_build_object('received',true,'duplicate_or_stale',false,'ignored_disconnected',true,
   'status','DISCONNECTED');
 END IF;
 RETURN integraciones.proveedor_onboarding_evento_activo(p_provider_account_ref,p_event_id,p_event_type,
  p_provider_created_at,p_charges_enabled,p_payouts_enabled,p_details_submitted,p_requirements_due_count);
END $$;

REVOKE ALL ON FUNCTION integraciones.proveedor_conexion_desconexion_contexto(uuid,text),
 integraciones.proveedor_conexion_desconectar(uuid,text,bigint,text),
 integraciones.proveedor_onboarding_evento_activo(text,text,text,timestamptz,boolean,boolean,boolean,integer),
 integraciones.proveedor_onboarding_evento(text,text,text,timestamptz,boolean,boolean,boolean,integer)
 FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION integraciones.proveedor_conexion_desconexion_contexto(uuid,text),
 integraciones.proveedor_conexion_desconectar(uuid,text,bigint,text),
 integraciones.proveedor_onboarding_evento(text,text,text,timestamptz,boolean,boolean,boolean,integer)
 TO mastererp_app;
