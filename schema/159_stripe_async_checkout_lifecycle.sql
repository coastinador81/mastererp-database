-- Stripe asynchronous Checkout lifecycle. A failed payment keeps its order pending and retryable.
ALTER TABLE integraciones.proveedor_pago_intentos
 DROP CONSTRAINT IF EXISTS proveedor_pago_intentos_status_check;
ALTER TABLE integraciones.proveedor_pago_intentos ADD CONSTRAINT proveedor_pago_intentos_status_check
 CHECK(status IN('CREATED','SESSION_READY','PROCESSING','PAID','EXPIRED','FAILED'));

CREATE OR REPLACE FUNCTION integraciones.stripe_checkout_evento(
 p_account text,p_session text,p_event_id text,p_event_type text,p_provider_created_at timestamptz,
 p_payment_status text,p_amount_total bigint,p_currency text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,operaciones,auditoria,pg_temp AS $$
DECLARE attempt integraciones.proveedor_pago_intentos%ROWTYPE;purchase operaciones.pedidos%ROWTYPE;
 inserted integer;target_status text;
BEGIN
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.payment.checkout.webhook'
 OR p_account!~'^acct_[A-Za-z0-9_]{3,195}$' OR p_session!~'^cs_[A-Za-z0-9_]{3,195}$'
 OR length(p_event_id) NOT BETWEEN 8 AND 200
 OR p_event_type NOT IN('checkout.session.completed','checkout.session.async_payment_succeeded','checkout.session.async_payment_failed')
 OR p_provider_created_at IS NULL OR p_payment_status NOT IN('paid','unpaid')
 OR p_amount_total<=0 OR p_currency!~'^[a-z]{3}$' THEN
  RAISE EXCEPTION 'Invalid Stripe payment event' USING ERRCODE='22023';END IF;
 target_status:=CASE WHEN p_event_type='checkout.session.async_payment_failed' THEN 'FAILED'
  WHEN p_payment_status='paid' THEN 'PAID' ELSE 'PROCESSING' END;
 SELECT * INTO attempt FROM integraciones.proveedor_pago_intentos WHERE provider_code='STRIPE'
  AND provider_account_ref=p_account AND provider_session_ref=p_session FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Payment attempt not found' USING ERRCODE='P0002';END IF;
 IF attempt.amount_minor<>p_amount_total OR lower(attempt.currency)<>p_currency THEN
  RAISE EXCEPTION 'Payment amount mismatch' USING ERRCODE='23514';END IF;
 INSERT INTO integraciones.proveedor_pago_eventos(provider_code,provider_event_id,intento_id,event_type,provider_created_at)
 VALUES('STRIPE',p_event_id,attempt.id,p_event_type,p_provider_created_at) ON CONFLICT DO NOTHING;
 GET DIAGNOSTICS inserted=ROW_COUNT;
 IF inserted=0 OR attempt.status='PAID' THEN RETURN jsonb_build_object('received',true,'duplicate',true);END IF;
 SELECT * INTO purchase FROM operaciones.pedidos WHERE (tenant_id,empresa_id,id)=
  (attempt.tenant_id,attempt.empresa_id,attempt.pedido_id) FOR UPDATE;
 IF purchase.estado<>'PENDING' OR purchase.pago_snapshot->>'status' NOT IN('PENDING_PAYMENT','PROCESSING','FAILED') THEN
  RAISE EXCEPTION 'Order is not payable' USING ERRCODE='23514';END IF;
 IF target_status='PAID' THEN
  UPDATE operaciones.pedidos SET estado='CONFIRMED',pago_snapshot=(pago_snapshot||jsonb_build_object(
   'status','PAID','provider','stripe','session_id',p_session,'paid_at',transaction_timestamp()))-'failed_at',
   version=version+1,actualizado_en=transaction_timestamp() WHERE (tenant_id,empresa_id,id)=
   (attempt.tenant_id,attempt.empresa_id,purchase.id);
  INSERT INTO operaciones.pedido_eventos(tenant_id,empresa_id,pedido_id,estado_anterior,estado_nuevo,motivo,actor_id,correlation_id)
  VALUES(attempt.tenant_id,attempt.empresa_id,attempt.pedido_id,'PENDING','CONFIRMED','STRIPE_PAYMENT',
   purchase.creado_por,gen_random_uuid());
 ELSIF target_status='PROCESSING' THEN
  UPDATE operaciones.pedidos SET pago_snapshot=pago_snapshot||jsonb_build_object(
   'status','PROCESSING','provider','stripe','session_id',p_session),
   version=version+1,actualizado_en=transaction_timestamp() WHERE (tenant_id,empresa_id,id)=
   (attempt.tenant_id,attempt.empresa_id,purchase.id);
 ELSE
  UPDATE operaciones.pedidos SET pago_snapshot=pago_snapshot||jsonb_build_object(
   'status','FAILED','provider','stripe','session_id',p_session,'failed_at',transaction_timestamp()),
   version=version+1,actualizado_en=transaction_timestamp() WHERE (tenant_id,empresa_id,id)=
   (attempt.tenant_id,attempt.empresa_id,purchase.id);
 END IF;
 UPDATE integraciones.proveedor_pago_intentos SET status=target_status,version=version+1,
  completed_at=CASE WHEN target_status IN('PAID','FAILED') THEN transaction_timestamp() ELSE completed_at END,
  updated_at=transaction_timestamp() WHERE id=attempt.id;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,metadata)
 VALUES(attempt.tenant_id,purchase.creado_por,'0.3-nexus','payment_attempt',attempt.id,
  'integrations.payment.checkout.webhook',jsonb_build_object('provider_code','STRIPE','order_id',purchase.id,'status',target_status));
 RETURN jsonb_build_object('received',true,'duplicate',false,'order_id',purchase.id,'status',target_status);
END $$;

REVOKE ALL ON FUNCTION integraciones.stripe_checkout_evento(text,text,text,text,timestamptz,text,bigint,text)
 FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION integraciones.stripe_checkout_evento(text,text,text,text,timestamptz,text,bigint,text)
 TO mastererp_app;
