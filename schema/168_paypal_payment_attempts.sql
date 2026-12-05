-- Extend canonical attempts without changing Stripe functions or historical orders.
ALTER TABLE integraciones.proveedor_pago_intentos
 DROP CONSTRAINT IF EXISTS proveedor_pago_intentos_provider_code_check,
 DROP CONSTRAINT IF EXISTS proveedor_pago_intentos_provider_account_ref_check,
 DROP CONSTRAINT IF EXISTS proveedor_pago_intentos_provider_session_ref_check;
ALTER TABLE integraciones.proveedor_pago_intentos
 ADD CONSTRAINT proveedor_pago_intentos_provider_code_check CHECK(provider_code IN('STRIPE','PAYPAL')),
 ADD CONSTRAINT proveedor_pago_intentos_provider_account_ref_check CHECK(
  (provider_code='STRIPE' AND provider_account_ref ~ '^acct_[A-Za-z0-9_]{3,195}$') OR
  (provider_code='PAYPAL' AND provider_account_ref ~ '^[A-Z0-9]{5,64}$')),
 ADD CONSTRAINT proveedor_pago_intentos_provider_session_ref_check CHECK(provider_session_ref IS NULL OR
  (provider_code='STRIPE' AND provider_session_ref ~ '^cs_[A-Za-z0-9_]{3,195}$') OR
  (provider_code='PAYPAL' AND provider_session_ref ~ '^[A-Z0-9]{5,64}$')),
 ADD COLUMN IF NOT EXISTS provider_capture_ref varchar(200);
CREATE UNIQUE INDEX IF NOT EXISTS proveedor_pago_intentos_capture_idx
 ON integraciones.proveedor_pago_intentos(provider_code,provider_capture_ref) WHERE provider_capture_ref IS NOT NULL;
ALTER TABLE integraciones.proveedor_pago_eventos DROP CONSTRAINT IF EXISTS proveedor_pago_eventos_provider_code_check;
ALTER TABLE integraciones.proveedor_pago_eventos ADD CONSTRAINT proveedor_pago_eventos_provider_code_check
 CHECK(provider_code IN('STRIPE','PAYPAL'));

CREATE OR REPLACE FUNCTION integraciones.paypal_pago(p_action text,p_values jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,ventas_digitales,operaciones,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();actor uuid:=plataforma.current_app_user_id();customer uuid;
 purchase operaciones.pedidos%ROWTYPE;store ventas_digitales.tiendas%ROWTYPE;
 c integraciones.proveedor_onboardings%ROWTYPE;a integraciones.proveedor_pago_intentos%ROWTYPE;
 order_id uuid:=(p_values->>'order_id')::uuid;external_ref text;
BEGIN
 IF p_action IS NULL OR p_action NOT IN('start','context','attach','status') OR tenant IS NULL OR actor IS NULL
 OR order_id IS NULL OR NULLIF(current_setting('app.current_operation',true),'')
 IS DISTINCT FROM 'integrations.paypal.payment.'||p_action THEN
  RAISE EXCEPTION 'PayPal checkout denied' USING ERRCODE='42501';END IF;
 SELECT l.cliente_id INTO customer FROM plataforma.external_identities e
 JOIN ventas_digitales.cliente_identidades l ON l.user_id=e.user_id AND l.tenant_id=tenant
 WHERE e.user_id=actor AND e.issuer=p_values->>'issuer' AND e.subject=p_values->>'subject' AND e.status='active';
 IF customer IS NULL THEN RAISE EXCEPTION 'Customer identity not found' USING ERRCODE='42501';END IF;
 SELECT * INTO purchase FROM operaciones.pedidos WHERE tenant_id=tenant AND id=order_id
  AND cliente_id=customer FOR UPDATE;
 IF NOT FOUND OR purchase.pago_snapshot->>'provider' IS DISTINCT FROM 'paypal' THEN
  RAISE EXCEPTION 'PayPal order not found' USING ERRCODE='P0002';END IF;
 SELECT * INTO store FROM ventas_digitales.tiendas WHERE tenant_id=tenant AND empresa_id=purchase.empresa_id
  AND id=(purchase.pago_snapshot->>'store_id')::uuid;
 IF NOT FOUND THEN RAISE EXCEPTION 'Order store not found' USING ERRCODE='P0002';END IF;
 SELECT * INTO a FROM integraciones.proveedor_pago_intentos WHERE tenant_id=tenant
  AND empresa_id=purchase.empresa_id AND pedido_id=order_id AND provider_code='PAYPAL' FOR UPDATE;
 IF p_action='status' THEN
  RETURN jsonb_build_object('order_id',order_id,'order_number',purchase.numero,'order_status',purchase.estado,
   'payment_status',COALESCE(a.status,'CREATED'),'provider','paypal',
   'amount_minor',round(purchase.total*100),'currency',purchase.moneda);
 END IF;
 IF p_action='start' THEN
  IF store.dominio IS DISTINCT FROM p_values->>'domain' OR store.estado<>'ACTIVE'
   OR store.configuracion->'paymentProviders'->'paypal'->'enabled' IS DISTINCT FROM 'true'::jsonb
   OR store.configuracion->'paymentProviders'->'paypal'->'methods'->'paypal' IS DISTINCT FROM 'true'::jsonb
   OR purchase.estado<>'PENDING' OR purchase.moneda NOT IN('EUR','USD') THEN
   RAISE EXCEPTION 'PayPal order is not payable' USING ERRCODE='23514';END IF;
  SELECT * INTO c FROM integraciones.proveedor_onboardings WHERE tenant_id=tenant
   AND empresa_id=store.empresa_id AND provider_code='PAYPAL' ORDER BY created_at DESC LIMIT 1;
  IF NOT FOUND OR c.status<>'CONNECTED' OR NOT c.charges_enabled OR c.paypal_verified_at IS NULL THEN
   RAISE EXCEPTION 'PayPal connection unavailable' USING ERRCODE='23514';END IF;
  IF a.id IS NULL THEN
   INSERT INTO integraciones.proveedor_pago_intentos(tenant_id,empresa_id,tienda_id,pedido_id,cliente_id,
    onboarding_id,provider_code,provider_account_ref,idempotency_key,amount_minor,currency)
   VALUES(tenant,store.empresa_id,store.id,order_id,customer,c.id,'PAYPAL',c.provider_account_ref,
    'paypal-'||order_id::text,round(purchase.total*100),purchase.moneda) RETURNING * INTO a;
  END IF;
  IF a.provider_session_ref IS NULL AND a.created_at<transaction_timestamp()-interval '5 hours' THEN
   RAISE EXCEPTION 'Unresolved PayPal creation requires reconciliation' USING ERRCODE='23514';END IF;
  IF a.provider_account_ref<>c.provider_account_ref OR a.amount_minor<>round(purchase.total*100)
   OR a.currency<>purchase.moneda THEN RAISE EXCEPTION 'Payment attempt changed' USING ERRCODE='23514';END IF;
 ELSIF a.id IS NULL THEN RAISE EXCEPTION 'Payment attempt not found' USING ERRCODE='P0002';
 END IF;
 IF p_action='context' AND a.status<>'PAID' THEN
  -- Reconciliation is still allowed after disconnect; the connector must not capture when false.
  SELECT * INTO c FROM integraciones.proveedor_onboardings WHERE id=a.onboarding_id;
 END IF;
 IF p_action='attach' THEN
  external_ref:=p_values->>'external_id';
  IF COALESCE(external_ref,'') !~ '^[A-Z0-9]{5,64}$'
   OR (a.provider_session_ref IS NOT NULL AND a.provider_session_ref<>external_ref) THEN
   RAISE EXCEPTION 'PayPal order reference conflict' USING ERRCODE='23505';END IF;
  UPDATE integraciones.proveedor_pago_intentos SET provider_session_ref=external_ref,
   status=CASE WHEN status='CREATED' THEN 'SESSION_READY' ELSE status END,
   version=version+1,updated_at=transaction_timestamp() WHERE id=a.id RETURNING * INTO a;
 END IF;
 RETURN jsonb_build_object('tenant_id',tenant,'company_id',store.empresa_id,'store_id',store.id,
  'order_id',order_id,'attempt_id',a.id,'provider_account_ref',a.provider_account_ref,
  'external_id',a.provider_session_ref,'amount_minor',a.amount_minor,'currency',a.currency,
  'domain',store.dominio,'status',a.status,'order_number',purchase.numero,
  'capture_allowed',COALESCE(c.status='CONNECTED' AND c.charges_enabled AND purchase.estado='PENDING'
   AND integraciones.paypal_tienda_disponible(store.id),false));
END $$;
REVOKE ALL ON FUNCTION integraciones.paypal_pago(text,jsonb) FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION integraciones.paypal_pago(text,jsonb) TO mastererp_app;

-- Same transaction for capture evidence, attempt, order, event receipt and audit.
CREATE OR REPLACE FUNCTION integraciones.paypal_captura_aplicar(p jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,operaciones,auditoria,pg_temp AS $$
DECLARE a integraciones.proveedor_pago_intentos%ROWTYPE;o operaciones.pedidos%ROWTYPE;
 target text;inserted integer;event_id text:=p->>'event_id';
BEGIN
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.paypal.webhook'
 OR COALESCE(p->>'merchant_id','') !~ '^[A-Z0-9]{5,64}$'
 OR COALESCE(p->>'external_id','') !~ '^[A-Z0-9]{5,64}$'
 OR COALESCE(p->>'capture_id','') !~ '^[A-Z0-9]{5,64}$'
 OR length(COALESCE(event_id,'')) NOT BETWEEN 8 AND 200
 OR p->>'provider_status' IS NULL OR p->>'provider_status' NOT IN('COMPLETED','PENDING','DECLINED','DENIED')
 OR (p->>'amount_minor')::bigint IS NULL OR p->>'currency' IS NULL
 OR p->>'created_at' IS NULL THEN RAISE EXCEPTION 'Invalid PayPal capture evidence' USING ERRCODE='22023';END IF;
 SELECT * INTO a FROM integraciones.proveedor_pago_intentos WHERE provider_code='PAYPAL'
  AND provider_session_ref=p->>'external_id' AND provider_account_ref=p->>'merchant_id';
 IF NOT FOUND THEN RAISE EXCEPTION 'Payment attempt not found' USING ERRCODE='P0002';END IF;
 -- Lock order before attempt, matching checkout, to avoid deadlocks with browser reconciliation.
 SELECT * INTO o FROM operaciones.pedidos WHERE tenant_id=a.tenant_id AND empresa_id=a.empresa_id
  AND id=a.pedido_id FOR UPDATE;
 SELECT * INTO a FROM integraciones.proveedor_pago_intentos WHERE id=a.id FOR UPDATE;
 IF a.amount_minor IS DISTINCT FROM (p->>'amount_minor')::bigint OR a.currency IS DISTINCT FROM p->>'currency'
 OR (a.provider_capture_ref IS NOT NULL AND a.provider_capture_ref<>p->>'capture_id') THEN
  RAISE EXCEPTION 'Capture mismatch' USING ERRCODE='23514';END IF;
 INSERT INTO integraciones.proveedor_pago_eventos(provider_code,provider_event_id,intento_id,event_type,provider_created_at)
 VALUES('PAYPAL',event_id,a.id,'PAYMENT.CAPTURE.'||(p->>'provider_status'),(p->>'created_at')::timestamptz)
 ON CONFLICT DO NOTHING;GET DIAGNOSTICS inserted=ROW_COUNT;
 IF inserted=0 OR a.status='PAID' THEN RETURN jsonb_build_object('received',true,'duplicate',true);END IF;
 target:=CASE p->>'provider_status' WHEN 'COMPLETED' THEN 'PAID' WHEN 'PENDING' THEN 'PROCESSING' ELSE 'FAILED' END;
 IF target='PROCESSING' AND a.status='FAILED' THEN RETURN jsonb_build_object('received',true,'stale',true);END IF;
 UPDATE integraciones.proveedor_pago_intentos SET provider_capture_ref=p->>'capture_id',status=target,
  completed_at=CASE WHEN target='PAID' THEN (p->>'created_at')::timestamptz ELSE completed_at END,
  version=version+1,updated_at=transaction_timestamp() WHERE id=a.id;
 UPDATE operaciones.pedidos SET estado=CASE WHEN target='PAID' AND estado='PENDING' THEN 'CONFIRMED' ELSE estado END,
  pago_snapshot=pago_snapshot||jsonb_build_object('status',target,'provider','paypal','method','paypal',
   'provider_status',p->>'provider_status','capture_id',p->>'capture_id','amount',a.amount_minor/100.0,
   'currency',a.currency)||CASE WHEN target='PAID' THEN jsonb_build_object('paid_at',p->>'created_at') ELSE '{}'::jsonb END,
  version=version+1,actualizado_en=transaction_timestamp()
 WHERE tenant_id=a.tenant_id AND empresa_id=a.empresa_id AND id=a.pedido_id;
 IF target='PAID' AND o.estado='PENDING' THEN
  INSERT INTO operaciones.pedido_eventos(tenant_id,empresa_id,pedido_id,estado_anterior,estado_nuevo,motivo,actor_id,correlation_id)
  VALUES(a.tenant_id,a.empresa_id,a.pedido_id,'PENDING','CONFIRMED','PAYPAL_PAYMENT',o.creado_por,gen_random_uuid());
 END IF;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,metadata)
 VALUES(a.tenant_id,o.creado_por,'0.3-nexus','payment_attempt',a.id,'integrations.paypal.webhook',
  jsonb_build_object('provider_code','PAYPAL','status',target,'order_id',a.pedido_id));
 RETURN jsonb_build_object('received',true,'status',target);
END $$;
REVOKE ALL ON FUNCTION integraciones.paypal_captura_aplicar(jsonb) FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION integraciones.paypal_captura_aplicar(jsonb) TO mastererp_app;
