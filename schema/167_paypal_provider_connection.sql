-- Business/before/PayPal Checkout, excluding send-only jurisdictions.
-- Source: https://developer.paypal.com/platforms/seller-onboarding, reviewed 2026-12-04.
CREATE OR REPLACE FUNCTION integraciones.paypal_pais_admitido(p_country text)
RETURNS boolean LANGUAGE sql IMMUTABLE SECURITY DEFINER
SET search_path=pg_catalog,pg_temp AS $$
 SELECT COALESCE(upper(p_country)=ANY(ARRAY['AL','DZ','AD','AG','AR','AU','AT','BS','BH','BB','BE','BZ','BM','BA','BW','BR','BG','CA','KY','CL','CN','CO','CR','HR','CY','CZ','DK','DM','DO','EC','EG','SV','EE','FO','FI','FJ','FR','GF','PF','GE','DE','GI','GR','GL','GD','GP','GT','HN','HK','HU','IS','IN','ID','IE','IT','JM','JP','JO','KZ','KE','KW','LV','LS','LI','LT','LU','MW','MY','MT','MQ','MU','YT','MX','MD','MC','MA','MZ','NL','NC','NZ','NI','NO','OM','PW','PA','PE','PH','PL','PT','QA','RE','RO','SM','SA','SN','RS','SC','SG','SK','SI','ZA','KR','ES','KN','LC','SZ','SE','CH','TW','TH','TT','TC','AE','GB','US','UY','VE','VN']::text[]),false)
$$;
REVOKE ALL ON FUNCTION integraciones.paypal_pais_admitido(text) FROM PUBLIC,mastererp_app;

-- PayPal sandbox connection by company. No secrets, seller tokens or historical order updates.
ALTER TABLE integraciones.proveedor_onboardings
 ADD COLUMN IF NOT EXISTS paypal_tracking_id uuid,
 ADD COLUMN IF NOT EXISTS paypal_verified_at timestamptz,
 ADD COLUMN IF NOT EXISTS paypal_evidence jsonb NOT NULL DEFAULT '{}'::jsonb;
CREATE UNIQUE INDEX IF NOT EXISTS proveedor_onboardings_paypal_tracking_idx
 ON integraciones.proveedor_onboardings(paypal_tracking_id) WHERE paypal_tracking_id IS NOT NULL;

CREATE OR REPLACE FUNCTION integraciones.paypal_conexion(p_action text,p_values jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,plataforma,organizacion,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();actor uuid:=plataforma.current_app_user_id();
 company uuid:=(p_values->>'company_id')::uuid;c integraciones.proveedor_onboardings%ROWTYPE;
 operation text:='integrations.paypal.connection.'||p_action;expires timestamptz;ready boolean;
 evidence jsonb;merchant text;country text;currency text;
BEGIN
 IF p_action IS NULL OR p_action NOT IN('start','read','context','complete','disconnect')
 OR jsonb_typeof(p_values) IS DISTINCT FROM 'object' OR company IS NULL OR tenant IS NULL OR actor IS NULL
 OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM operation
 OR plataforma.has_current_tenant_capability('uonify.core','uonify.connections.manage',company) IS NOT TRUE
 THEN RAISE EXCEPTION 'PayPal connection denied' USING ERRCODE='42501';END IF;
 SELECT country_code,base_currency_code INTO country,currency FROM organizacion.companies
 WHERE tenant_id=tenant AND id=company AND status='active';
 IF NOT FOUND THEN RAISE EXCEPTION 'Company not found' USING ERRCODE='P0002';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(tenant::text||company::text||':paypal',0));
 SELECT * INTO c FROM integraciones.proveedor_onboardings WHERE tenant_id=tenant
  AND empresa_id=company AND provider_code='PAYPAL' ORDER BY created_at DESC LIMIT 1 FOR UPDATE;
 IF p_action='read' THEN
  RETURN CASE WHEN c.id IS NULL THEN jsonb_build_object('provider_code','paypal','status','DISCONNECTED')
   ELSE jsonb_build_object('provider_code','paypal','connection_ref',c.connection_ref,
    'status',CASE WHEN c.status='STARTED' THEN 'ACTION_REQUIRED' ELSE c.status END,
    'charges_enabled',c.charges_enabled,'version',c.version,'updated_at',c.updated_at,
    'verified_at',c.paypal_verified_at,'account_last4',right(c.provider_account_ref,4),
    'methods',c.payment_methods,'environment','sandbox') END;
 END IF;
 IF p_action='start' THEN
  IF NOT integraciones.paypal_pais_admitido(country) THEN
   RAISE EXCEPTION 'PayPal jurisdiction not enabled' USING ERRCODE='23514';END IF;
  expires:=(p_values->>'expires_at')::timestamptz;
  IF COALESCE(p_values->>'state_hash','') !~ '^[0-9a-f]{64}$'
  OR length(COALESCE(p_values->>'key','')) NOT BETWEEN 8 AND 128 OR expires IS NULL
  OR expires NOT BETWEEN transaction_timestamp()+interval '2 minutes' AND transaction_timestamp()+interval '30 minutes'
  THEN RAISE EXCEPTION 'Invalid PayPal onboarding' USING ERRCODE='22023';END IF;
  IF c.id IS NULL THEN
   INSERT INTO integraciones.proveedor_onboardings(tenant_id,empresa_id,provider_code,setup_mode,
    connection_ref,state_hash,expires_at,initiated_by,paypal_tracking_id,status)
   VALUES(tenant,company,'PAYPAL','CONNECT_EXISTING','connection.paypal.'||gen_random_uuid(),
    p_values->>'state_hash',expires,actor,gen_random_uuid(),'ACTION_REQUIRED') RETURNING * INTO c;
  ELSIF c.status<>'CONNECTED' AND (c.state_hash<>p_values->>'state_hash' OR c.status='DISCONNECTED') THEN
   UPDATE integraciones.proveedor_onboardings SET state_hash=p_values->>'state_hash',expires_at=expires,
    status='ACTION_REQUIRED',charges_enabled=false,payment_methods='[]'::jsonb,
    disconnected_at=NULL,disconnected_by=NULL,version=version+1,updated_at=transaction_timestamp()
   WHERE id=c.id RETURNING * INTO c;
  END IF;
 ELSIF c.id IS NULL THEN
  RAISE EXCEPTION 'PayPal connection not found' USING ERRCODE='P0002';
 ELSIF p_action='context' THEN
  IF c.status='DISCONNECTED' THEN RAISE EXCEPTION 'PayPal disconnected' USING ERRCODE='23514';END IF;
  IF p_values->>'state_hash' IS NOT NULL AND
   (c.state_hash<>p_values->>'state_hash' OR c.expires_at<=transaction_timestamp()) THEN
   RAISE EXCEPTION 'Invalid PayPal return state' USING ERRCODE='42501';END IF;
 ELSIF p_action='complete' THEN
  IF c.id IS DISTINCT FROM (p_values->>'attempt_id')::uuid
  OR c.version IS DISTINCT FROM (p_values->>'version')::bigint OR c.status='DISCONNECTED' THEN
   RAISE EXCEPTION 'PayPal connection changed' USING ERRCODE='40001';END IF;
  merchant:=p_values->>'merchant_id';
  IF COALESCE(merchant,'') !~ '^[A-Z0-9]{5,64}$'
   OR (c.provider_account_ref IS NOT NULL AND c.provider_account_ref<>merchant)
   OR EXISTS(SELECT 1 FROM unnest(ARRAY['ready','email_confirmed','payments_receivable',
      'consent_verified','checkout_capable']) k WHERE jsonb_typeof(p_values->k) IS DISTINCT FROM 'boolean')
  THEN RAISE EXCEPTION 'Invalid PayPal capabilities' USING ERRCODE='22023';END IF;
  ready:=(p_values->>'ready')::boolean AND (p_values->>'email_confirmed')::boolean
   AND (p_values->>'payments_receivable')::boolean AND (p_values->>'consent_verified')::boolean
   AND (p_values->>'checkout_capable')::boolean AND integraciones.paypal_pais_admitido(country);
  evidence:=jsonb_build_object('email_confirmed',p_values->'email_confirmed',
   'payments_receivable',p_values->'payments_receivable','consent_verified',p_values->'consent_verified',
   'checkout_capable',p_values->'checkout_capable','policy_version','2026-12-04-sandbox-v1');
  UPDATE integraciones.proveedor_onboardings SET provider_account_ref=merchant,
   status=CASE WHEN ready THEN 'CONNECTED' ELSE 'ACTION_REQUIRED' END,charges_enabled=ready,
   details_submitted=(p_values->>'email_confirmed')::boolean,paypal_evidence=evidence,
   paypal_verified_at=transaction_timestamp(),version=version+1,updated_at=transaction_timestamp(),
   payment_methods=CASE WHEN ready THEN '[{"code":"paypal","label":"PayPal","settlement":"asynchronous"}]'::jsonb
     ELSE '[]'::jsonb END WHERE id=c.id RETURNING * INTO c;
 ELSIF p_action='disconnect' THEN
  IF c.status<>'DISCONNECTED' THEN
   IF c.version IS DISTINCT FROM (p_values->>'version')::bigint THEN
    RAISE EXCEPTION 'PayPal connection changed' USING ERRCODE='40001';END IF;
   UPDATE integraciones.proveedor_onboardings SET status='DISCONNECTED',charges_enabled=false,
    payment_methods='[]'::jsonb,disconnected_at=transaction_timestamp(),disconnected_by=actor,
    version=version+1,updated_at=transaction_timestamp() WHERE id=c.id RETURNING * INTO c;
  END IF;
 END IF;
 IF p_action IN('start','complete','disconnect') THEN
  INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,metadata)
  VALUES(tenant,actor,'0.3-nexus','provider_onboarding',c.id,operation,
   jsonb_build_object('provider_code','PAYPAL','company_id',company,'status',c.status));
 END IF;
 RETURN jsonb_build_object('attempt_id',c.id,'provider_code','paypal','status',c.status,
  'connection_ref',c.connection_ref,'tracking_id',c.paypal_tracking_id,
  'provider_account_ref',c.provider_account_ref,'version',c.version);
END $$;
REVOKE ALL ON FUNCTION integraciones.paypal_conexion(text,jsonb) FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION integraciones.paypal_conexion(text,jsonb) TO mastererp_app;

-- Revocation never reactivates a disconnected account. Provider events remain auditable.
CREATE OR REPLACE FUNCTION integraciones.paypal_conexion_revocar(
 p_merchant text,p_event text,p_created timestamptz)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,auditoria,pg_temp AS $$
DECLARE c integraciones.proveedor_onboardings%ROWTYPE;inserted integer;
BEGIN
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.paypal.webhook'
 OR COALESCE(p_merchant,'') !~ '^[A-Z0-9]{5,64}$' OR length(COALESCE(p_event,'')) NOT BETWEEN 1 AND 200
 OR p_created IS NULL THEN RAISE EXCEPTION 'Invalid PayPal revocation' USING ERRCODE='22023';END IF;
 SELECT * INTO c FROM integraciones.proveedor_onboardings WHERE provider_code='PAYPAL'
  AND provider_account_ref=p_merchant FOR UPDATE;
 IF NOT FOUND THEN RETURN jsonb_build_object('received',true,'unmatched',true);END IF;
 INSERT INTO integraciones.proveedor_eventos_recibidos(provider_code,provider_event_id,tenant_id,
  onboarding_id,event_type,provider_created_at)
 VALUES('PAYPAL',p_event,c.tenant_id,c.id,'MERCHANT.PARTNER-CONSENT.REVOKED',p_created)
 ON CONFLICT DO NOTHING;GET DIAGNOSTICS inserted=ROW_COUNT;
 IF inserted=0 THEN RETURN jsonb_build_object('received',true,'duplicate',true);END IF;
 UPDATE integraciones.proveedor_onboardings SET status='DISCONNECTED',charges_enabled=false,
  payment_methods='[]'::jsonb,disconnected_at=transaction_timestamp(),version=version+1,
  updated_at=transaction_timestamp() WHERE id=c.id;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,metadata)
 VALUES(c.tenant_id,c.initiated_by,'0.3-nexus','provider_onboarding',c.id,'integrations.paypal.webhook',
  jsonb_build_object('provider_code','PAYPAL','event_type','MERCHANT.PARTNER-CONSENT.REVOKED'));
 RETURN jsonb_build_object('received',true);
END $$;
REVOKE ALL ON FUNCTION integraciones.paypal_conexion_revocar(text,text,timestamptz) FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION integraciones.paypal_conexion_revocar(text,text,timestamptz) TO mastererp_app;
