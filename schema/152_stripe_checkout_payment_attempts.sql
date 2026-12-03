-- Persistent Stripe Checkout attempts. Secrets and Checkout URLs stay in NEXUS.
CREATE TABLE IF NOT EXISTS integraciones.proveedor_pago_intentos (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id),
 empresa_id uuid NOT NULL,
 tienda_id uuid NOT NULL,
 pedido_id uuid NOT NULL,
 cliente_id uuid NOT NULL,
 onboarding_id uuid NOT NULL REFERENCES integraciones.proveedor_onboardings(id),
 provider_code varchar(80) NOT NULL CHECK(provider_code='STRIPE'),
 provider_account_ref varchar(200) NOT NULL CHECK(provider_account_ref ~ '^acct_[A-Za-z0-9_]{3,195}$'),
 provider_session_ref varchar(200) CHECK(provider_session_ref IS NULL OR provider_session_ref ~ '^cs_[A-Za-z0-9_]{3,195}$'),
 idempotency_key varchar(128) NOT NULL CHECK(length(btrim(idempotency_key)) BETWEEN 8 AND 128),
 amount_minor bigint NOT NULL CHECK(amount_minor>0),
 currency char(3) NOT NULL REFERENCES catalogo.monedas(codigo),
 status varchar(24) NOT NULL DEFAULT 'CREATED'
  CHECK(status IN('CREATED','SESSION_READY','PAID','EXPIRED','FAILED')),
 version bigint NOT NULL DEFAULT 1 CHECK(version>0),
 created_at timestamptz NOT NULL DEFAULT transaction_timestamp(),
 updated_at timestamptz NOT NULL DEFAULT transaction_timestamp(),
 completed_at timestamptz,
 UNIQUE(tenant_id,cliente_id,idempotency_key),
 UNIQUE(provider_code,provider_session_ref),
 UNIQUE(tenant_id,empresa_id,pedido_id),
 FOREIGN KEY(tenant_id,empresa_id) REFERENCES organizacion.companies(tenant_id,id),
 FOREIGN KEY(tenant_id,empresa_id,tienda_id) REFERENCES ventas_digitales.tiendas(tenant_id,empresa_id,id),
 FOREIGN KEY(tenant_id,empresa_id,pedido_id) REFERENCES operaciones.pedidos(tenant_id,empresa_id,id),
 FOREIGN KEY(tenant_id,cliente_id) REFERENCES catalogo.terceros(tenant_id,id)
);
CREATE INDEX IF NOT EXISTS proveedor_pago_intentos_order_idx
 ON integraciones.proveedor_pago_intentos(tenant_id,empresa_id,pedido_id,created_at DESC);
ALTER TABLE integraciones.proveedor_pago_intentos ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON integraciones.proveedor_pago_intentos FROM PUBLIC,mastererp_app;

CREATE TABLE IF NOT EXISTS integraciones.proveedor_pago_eventos (
 provider_code varchar(80) NOT NULL CHECK(provider_code='STRIPE'),
 provider_event_id varchar(200) NOT NULL CHECK(length(provider_event_id) BETWEEN 8 AND 200),
 intento_id uuid NOT NULL REFERENCES integraciones.proveedor_pago_intentos(id),
 event_type varchar(160) NOT NULL,
 provider_created_at timestamptz NOT NULL,
 received_at timestamptz NOT NULL DEFAULT transaction_timestamp(),
 PRIMARY KEY(provider_code,provider_event_id)
);
ALTER TABLE integraciones.proveedor_pago_eventos ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON integraciones.proveedor_pago_eventos FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION integraciones.stripe_checkout_iniciar(
 p_issuer text,p_subject text,p_dominio text,p_pedido uuid,p_idempotency_key varchar)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,ventas_digitales,operaciones,plataforma,public,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();actor uuid;customer uuid;
 store ventas_digitales.tiendas%ROWTYPE;purchase operaciones.pedidos%ROWTYPE;
 connection integraciones.proveedor_onboardings%ROWTYPE;attempt integraciones.proveedor_pago_intentos%ROWTYPE;
 amount_value bigint;
BEGIN
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.payment.checkout.start'
 OR p_issuer!~'^https://' OR length(p_subject) NOT BETWEEN 1 AND 255 OR p_pedido IS NULL
 OR length(btrim(p_dominio)) NOT BETWEEN 3 AND 253 OR length(btrim(p_idempotency_key)) NOT BETWEEN 8 AND 128
 THEN RAISE EXCEPTION 'Invalid Stripe checkout request' USING ERRCODE='22023';END IF;
 SELECT e.user_id,l.cliente_id INTO actor,customer FROM plataforma.external_identities e
 JOIN ventas_digitales.cliente_identidades l ON l.user_id=e.user_id AND l.tenant_id=tenant
 WHERE e.issuer=p_issuer AND e.subject=p_subject AND e.status='active';
 IF actor IS NULL THEN RAISE EXCEPTION 'Customer identity not found' USING ERRCODE='42501';END IF;
 SELECT * INTO store FROM ventas_digitales.tiendas WHERE tenant_id=tenant
  AND dominio=lower(btrim(p_dominio)) AND estado='ACTIVE';
 IF NOT FOUND THEN RAISE EXCEPTION 'Store not found' USING ERRCODE='P0002';END IF;
 SELECT * INTO purchase FROM operaciones.pedidos WHERE tenant_id=tenant AND empresa_id=store.empresa_id
  AND id=p_pedido AND cliente_id=customer FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE='P0002';END IF;
 IF purchase.estado<>'PENDING' OR purchase.pago_snapshot->>'method'<>'stripe'
 OR purchase.pago_snapshot->>'status'<>'PENDING_PAYMENT' THEN
  RAISE EXCEPTION 'Order is not payable' USING ERRCODE='23514';END IF;
 IF COALESCE(store.configuracion->'paymentProviders'->'stripe'->>'enabled','false')<>'true' THEN
  RAISE EXCEPTION 'Stripe is not enabled for store' USING ERRCODE='23514';END IF;
 SELECT * INTO connection FROM integraciones.proveedor_onboardings WHERE tenant_id=tenant
  AND empresa_id=store.empresa_id AND provider_code='STRIPE' ORDER BY created_at DESC LIMIT 1;
 IF NOT FOUND OR connection.status<>'CONNECTED' OR NOT connection.charges_enabled
 OR connection.provider_account_ref IS NULL THEN
  RAISE EXCEPTION 'Stripe connection unavailable' USING ERRCODE='23514';END IF;
 IF purchase.moneda<>'EUR' THEN RAISE EXCEPTION 'Unsupported Stripe currency' USING ERRCODE='22023';END IF;
 amount_value:=round(purchase.total*100);
 INSERT INTO integraciones.proveedor_pago_intentos(tenant_id,empresa_id,tienda_id,pedido_id,cliente_id,
  onboarding_id,provider_code,provider_account_ref,idempotency_key,amount_minor,currency)
 VALUES(tenant,store.empresa_id,store.id,purchase.id,customer,connection.id,'STRIPE',
  connection.provider_account_ref,btrim(p_idempotency_key),amount_value,purchase.moneda)
 ON CONFLICT(tenant_id,cliente_id,idempotency_key) DO NOTHING;
 SELECT * INTO attempt FROM integraciones.proveedor_pago_intentos WHERE tenant_id=tenant
  AND cliente_id=customer AND idempotency_key=btrim(p_idempotency_key);
 IF attempt.pedido_id<>purchase.id OR attempt.provider_account_ref<>connection.provider_account_ref THEN
  RAISE EXCEPTION 'Idempotency conflict' USING ERRCODE='23505';END IF;
 RETURN jsonb_build_object('attempt_id',attempt.id,'order_id',purchase.id,'order_number',purchase.numero,
  'amount_minor',attempt.amount_minor,'currency',lower(attempt.currency),
  'provider_account_ref',attempt.provider_account_ref,'domain',store.dominio,'status',attempt.status);
END $$;

CREATE OR REPLACE FUNCTION integraciones.stripe_checkout_sesion_adjuntar(
 p_attempt uuid,p_provider_session_ref text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,plataforma,pg_temp AS $$
DECLARE attempt integraciones.proveedor_pago_intentos%ROWTYPE;
BEGIN
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.payment.checkout.attach'
 OR p_attempt IS NULL OR p_provider_session_ref!~'^cs_[A-Za-z0-9_]{3,195}$' THEN
  RAISE EXCEPTION 'Invalid Stripe Checkout session' USING ERRCODE='22023';END IF;
 SELECT * INTO attempt FROM integraciones.proveedor_pago_intentos WHERE id=p_attempt
  AND tenant_id=plataforma.current_app_tenant_id() FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Payment attempt not found' USING ERRCODE='P0002';END IF;
 IF attempt.provider_session_ref IS NOT NULL AND attempt.provider_session_ref<>p_provider_session_ref THEN
  RAISE EXCEPTION 'Payment session conflict' USING ERRCODE='23505';END IF;
 UPDATE integraciones.proveedor_pago_intentos SET provider_session_ref=p_provider_session_ref,
  status=CASE WHEN status='CREATED' THEN 'SESSION_READY' ELSE status END,version=version+1,
  updated_at=transaction_timestamp() WHERE id=p_attempt;
 RETURN jsonb_build_object('attempt_id',p_attempt,'session_id',p_provider_session_ref,'status','SESSION_READY');
END $$;

CREATE OR REPLACE FUNCTION integraciones.stripe_checkout_evento(
 p_account text,p_session text,p_event_id text,p_event_type text,p_provider_created_at timestamptz,
 p_payment_status text,p_amount_total bigint,p_currency text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,operaciones,auditoria,pg_temp AS $$
DECLARE attempt integraciones.proveedor_pago_intentos%ROWTYPE;purchase operaciones.pedidos%ROWTYPE;inserted integer;
BEGIN
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.payment.checkout.webhook'
 OR p_account!~'^acct_[A-Za-z0-9_]{3,195}$' OR p_session!~'^cs_[A-Za-z0-9_]{3,195}$'
 OR length(p_event_id) NOT BETWEEN 8 AND 200 OR p_event_type<>'checkout.session.completed'
 OR p_provider_created_at IS NULL OR p_payment_status<>'paid' OR p_amount_total<=0 OR p_currency!~'^[a-z]{3}$'
 THEN RAISE EXCEPTION 'Invalid Stripe payment event' USING ERRCODE='22023';END IF;
 SELECT * INTO attempt FROM integraciones.proveedor_pago_intentos WHERE provider_code='STRIPE'
  AND provider_account_ref=p_account AND provider_session_ref=p_session FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Payment attempt not found' USING ERRCODE='P0002';END IF;
 IF attempt.amount_minor<>p_amount_total OR lower(attempt.currency)<>p_currency THEN
  RAISE EXCEPTION 'Payment amount mismatch' USING ERRCODE='23514';END IF;
 INSERT INTO integraciones.proveedor_pago_eventos(
  provider_code,provider_event_id,intento_id,event_type,provider_created_at)
 VALUES('STRIPE',p_event_id,attempt.id,p_event_type,p_provider_created_at)
 ON CONFLICT DO NOTHING;GET DIAGNOSTICS inserted=ROW_COUNT;
 IF inserted=0 OR attempt.status='PAID' THEN RETURN jsonb_build_object('received',true,'duplicate',true);END IF;
 SELECT * INTO purchase FROM operaciones.pedidos WHERE (tenant_id,empresa_id,id)=
  (attempt.tenant_id,attempt.empresa_id,attempt.pedido_id) FOR UPDATE;
 IF purchase.estado<>'PENDING' OR purchase.pago_snapshot->>'status'<>'PENDING_PAYMENT' THEN
  RAISE EXCEPTION 'Order is not payable' USING ERRCODE='23514';END IF;
 UPDATE operaciones.pedidos SET estado='CONFIRMED',pago_snapshot=pago_snapshot||jsonb_build_object(
  'status','PAID','provider','stripe','session_id',p_session,'paid_at',transaction_timestamp()),
  version=version+1,actualizado_en=transaction_timestamp() WHERE (tenant_id,empresa_id,id)=
  (attempt.tenant_id,attempt.empresa_id,purchase.id);
 INSERT INTO operaciones.pedido_eventos(tenant_id,empresa_id,pedido_id,estado_anterior,estado_nuevo,motivo,actor_id,correlation_id)
 VALUES(attempt.tenant_id,attempt.empresa_id,attempt.pedido_id,'PENDING','CONFIRMED','STRIPE_PAYMENT',
  purchase.creado_por,gen_random_uuid());
 UPDATE integraciones.proveedor_pago_intentos SET status='PAID',version=version+1,
  completed_at=transaction_timestamp(),updated_at=transaction_timestamp() WHERE id=attempt.id;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,metadata)
 VALUES(attempt.tenant_id,purchase.creado_por,'0.3-nexus','payment_attempt',attempt.id,
  'integrations.payment.checkout.webhook',jsonb_build_object('provider_code','STRIPE','order_id',purchase.id));
 RETURN jsonb_build_object('received',true,'duplicate',false,'order_id',purchase.id,'status','PAID');
END $$;

CREATE OR REPLACE FUNCTION integraciones.stripe_checkout_estado(
 p_issuer text,p_subject text,p_pedido uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,integraciones,ventas_digitales,operaciones,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();customer uuid;attempt integraciones.proveedor_pago_intentos%ROWTYPE;
 purchase operaciones.pedidos%ROWTYPE;
BEGIN
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'integrations.payment.checkout.read'
 OR p_issuer!~'^https://' OR length(p_subject) NOT BETWEEN 1 AND 255 OR p_pedido IS NULL THEN
  RAISE EXCEPTION 'Invalid payment status request' USING ERRCODE='22023';END IF;
 SELECT l.cliente_id INTO customer FROM plataforma.external_identities e
 JOIN ventas_digitales.cliente_identidades l ON l.user_id=e.user_id AND l.tenant_id=tenant
 WHERE e.issuer=p_issuer AND e.subject=p_subject AND e.status='active';
 IF customer IS NULL THEN RAISE EXCEPTION 'Customer identity not found' USING ERRCODE='42501';END IF;
 SELECT * INTO purchase FROM operaciones.pedidos WHERE tenant_id=tenant AND id=p_pedido AND cliente_id=customer;
 IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE='P0002';END IF;
 SELECT * INTO attempt FROM integraciones.proveedor_pago_intentos
 WHERE tenant_id=tenant AND pedido_id=p_pedido AND cliente_id=customer;
 IF NOT FOUND THEN RAISE EXCEPTION 'Payment attempt not found' USING ERRCODE='P0002';END IF;
 RETURN jsonb_build_object('order_id',purchase.id,'order_number',purchase.numero,'order_status',purchase.estado,
  'payment_status',attempt.status,'amount_minor',attempt.amount_minor,'currency',lower(attempt.currency));
END $$;

REVOKE ALL ON FUNCTION integraciones.stripe_checkout_iniciar(text,text,text,uuid,varchar),
 integraciones.stripe_checkout_sesion_adjuntar(uuid,text),
 integraciones.stripe_checkout_evento(text,text,text,text,timestamptz,text,bigint,text),
 integraciones.stripe_checkout_estado(text,text,uuid) FROM PUBLIC,mastererp_app;
GRANT EXECUTE ON FUNCTION integraciones.stripe_checkout_iniciar(text,text,text,uuid,varchar),
 integraciones.stripe_checkout_sesion_adjuntar(uuid,text),
 integraciones.stripe_checkout_evento(text,text,text,text,timestamptz,text,bigint,text),
 integraciones.stripe_checkout_estado(text,text,uuid) TO mastererp_app;
