-- Safe read model for the current NEXUS provider connection; no credentials or tokens.
CREATE OR REPLACE FUNCTION integraciones.proveedor_conexion_actual(
 p_empresa uuid,p_provider_code text)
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
  'version',current.version,'updated_at',current.updated_at);
END $$;
REVOKE ALL ON FUNCTION integraciones.proveedor_conexion_actual(uuid,text) FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION integraciones.proveedor_conexion_actual(uuid,text) TO mastererp_app;

-- Rotate only the short-lived state for an existing Stripe account; never creates a second account.
CREATE OR REPLACE FUNCTION integraciones.proveedor_conexion_reanudar(
 p_empresa uuid,p_provider_code text,p_state_hash text,p_expires_at timestamptz,p_idempotency_key text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();actor uuid:=plataforma.current_app_user_id();
 current integraciones.proveedor_onboardings%ROWTYPE;corr uuid;
BEGIN
 IF p_empresa IS NULL OR p_provider_code !~ '^[A-Z][A-Z0-9_]{1,79}$'
 OR p_state_hash !~ '^[0-9a-f]{64}$' OR p_expires_at IS NULL
 OR p_expires_at NOT BETWEEN transaction_timestamp()+interval '2 minutes' AND transaction_timestamp()+interval '30 minutes'
 OR length(btrim(p_idempotency_key)) NOT BETWEEN 8 AND 128 THEN
  RAISE EXCEPTION 'Invalid provider connection resume' USING ERRCODE='22023';END IF;
 IF plataforma.has_current_tenant_capability('uonify.core','uonify.connections.manage',p_empresa) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.provider_connection.resume' THEN
  RAISE EXCEPTION 'Provider connection resume denied' USING ERRCODE='42501';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(p_idempotency_key,0));
 SELECT * INTO current FROM integraciones.proveedor_onboardings
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND provider_code=p_provider_code
 ORDER BY created_at DESC LIMIT 1 FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Provider connection not found' USING ERRCODE='P0002';END IF;
 IF current.setup_mode<>'CREATE_NEW' OR current.provider_account_ref IS NULL
 OR current.status NOT IN('ACTION_REQUIRED','EXPIRED','ERROR') THEN
  RAISE EXCEPTION 'Provider connection is not resumable' USING ERRCODE='23514';END IF;
 UPDATE integraciones.proveedor_onboardings SET state_hash=p_state_hash,status='ACTION_REQUIRED',
  expires_at=p_expires_at,version=version+1,updated_at=transaction_timestamp() WHERE id=current.id;
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'0.3-nexus','provider_onboarding',current.id,'integrations.provider_connection.resume',corr,
  jsonb_build_object('provider_code',p_provider_code,'company_id',p_empresa));
 RETURN jsonb_build_object('connection_ref',current.connection_ref,'provider_code',lower(current.provider_code),
  'setup_mode',current.setup_mode,'status','ACTION_REQUIRED','provider_account_ref',current.provider_account_ref,
  'version',current.version+1);
END $$;
REVOKE ALL ON FUNCTION integraciones.proveedor_conexion_reanudar(uuid,text,text,timestamptz,text)
 FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION integraciones.proveedor_conexion_reanudar(uuid,text,text,timestamptz,text) TO mastererp_app;
