-- Ecommerce owns manual review only when the tenant has no active Finance module.
WITH added AS (
 INSERT INTO plataforma.permissions(code,description) VALUES
  ('digital_sales.ecommerce.payments.review','Verify a manual store payment when Finance is not enabled')
 ON CONFLICT(code) DO NOTHING RETURNING code
)
INSERT INTO plataforma.role_permissions(role_id,permission_code)
 SELECT r.id,added.code FROM plataforma.roles r CROSS JOIN added WHERE r.code='tenant.owner'
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION ventas_digitales.pago_manual_revision_contexto(p_empresa uuid,p_pedido uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,plataforma,operaciones,pg_temp AS $$
DECLARE current_order operaciones.pedidos%ROWTYPE; finance_required boolean;
BEGIN
 IF plataforma.has_current_tenant_capability('erp.operations','operations.orders.read',p_empresa) IS NOT TRUE THEN
  RAISE EXCEPTION 'Order read denied' USING ERRCODE='42501'; END IF;
 SELECT * INTO current_order FROM operaciones.pedidos
 WHERE tenant_id=plataforma.current_app_tenant_id() AND empresa_id=p_empresa AND id=p_pedido;
 IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE='P0002'; END IF;
 IF plataforma.has_current_tenant_capability('erp.operations','operations.orders.read',p_empresa,current_order.sucursal_id) IS NOT TRUE THEN
  RAISE EXCEPTION 'Order branch denied' USING ERRCODE='42501'; END IF;
 SELECT EXISTS(SELECT 1 FROM plataforma.tenant_modules tm JOIN plataforma.modules m ON m.id=tm.module_id
  WHERE tm.tenant_id=current_order.tenant_id AND tm.status='active' AND m.status='active' AND (tm.expires_at IS NULL OR tm.expires_at>now()) AND m.code='erp.finance') INTO finance_required;
 RETURN jsonb_build_object('finance_required',finance_required,'can_review_in_ecommerce',
  NOT finance_required
  AND plataforma.has_current_tenant_capability('digital_sales.ecommerce','digital_sales.ecommerce.payments.review',p_empresa,current_order.sucursal_id)
  AND plataforma.has_current_tenant_capability('erp.operations','operations.orders.write',p_empresa,current_order.sucursal_id));
END $$;

CREATE OR REPLACE FUNCTION ventas_digitales.pago_manual_revisar(p_empresa uuid,p_pedido uuid,p_version bigint,p_motivo text,p_key varchar)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,administracion,operaciones,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); actor uuid:=plataforma.current_app_user_id();
 current_order operaciones.pedidos%ROWTYPE; cached plataforma.idempotency_keys%ROWTYPE;
 fingerprint text; review_id uuid:=gen_random_uuid(); correlation uuid; result jsonb; context jsonb;
BEGIN
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'operations.orders.transition' THEN
  RAISE EXCEPTION 'Payment review operation denied' USING ERRCODE='42501'; END IF;
 context:=ventas_digitales.pago_manual_revision_contexto(p_empresa,p_pedido);
 IF (context->>'can_review_in_ecommerce')::boolean IS NOT TRUE THEN
  RAISE EXCEPTION 'Payment review requires Finance or an authorized Ecommerce reviewer' USING ERRCODE='42501'; END IF;
 IF p_version IS NULL OR p_version<1 OR p_motivo IS NULL OR length(btrim(p_motivo)) NOT BETWEEN 3 AND 300
  OR p_key IS NULL OR length(p_key) NOT BETWEEN 1 AND 100 THEN
  RAISE EXCEPTION 'Payment review evidence and idempotency key required' USING ERRCODE='22023'; END IF;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 IF correlation IS NULL THEN RAISE EXCEPTION 'Correlation required' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(p_key,0));
 fingerprint:=encode(public.digest(jsonb_build_object('company',p_empresa,'order',p_pedido,'version',p_version,'reason',btrim(p_motivo))::text,'sha256'),'hex');
 SELECT * INTO cached FROM plataforma.idempotency_keys WHERE idempotency_key=p_key;
 IF FOUND THEN
  IF cached.actor_user_id<>actor OR cached.request_tenant_id<>tenant OR cached.operation<>'digital_sales.ecommerce.payments.review'
   OR cached.request_fingerprint<>fingerprint OR cached.response_payload IS NULL THEN
   RAISE EXCEPTION 'Idempotency conflict' USING ERRCODE='23505'; END IF;
  RETURN cached.response_payload;
 END IF;
 SELECT * INTO current_order FROM operaciones.pedidos WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_pedido FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE='P0002'; END IF;
 IF current_order.version<>p_version THEN RAISE EXCEPTION 'Stale order version' USING ERRCODE='40001'; END IF;
 IF current_order.estado<>'PENDING' OR current_order.pago_snapshot->>'status' IS DISTINCT FROM 'PENDING_VERIFICATION'
  OR COALESCE(current_order.pago_snapshot->>'method','') NOT IN ('mobile','transfer','mobile_payment','bank_transfer','custom') THEN
  RAISE EXCEPTION 'Pending manual payment required' USING ERRCODE='23514'; END IF;
 INSERT INTO plataforma.idempotency_keys(idempotency_key,actor_user_id,operation,resource_id,request_fingerprint,request_tenant_id)
 VALUES(p_key,actor,'digital_sales.ecommerce.payments.review',review_id,fingerprint,tenant);
 INSERT INTO administracion.revisiones_pago(id,tenant_id,empresa_id,pedido_id,estado,motivo,evidencia,creado_por,idempotency_key)
 VALUES(review_id,tenant,p_empresa,p_pedido,'VALIDATED',btrim(p_motivo),'{"source":"ecommerce"}',actor,p_key);
 UPDATE operaciones.pedidos SET pago_snapshot=pago_snapshot||jsonb_build_object('status','VALIDATED','review_id',review_id,
  'reviewed_at',transaction_timestamp(),'reviewed_by',actor,'review_owner','ecommerce'),actualizado_en=transaction_timestamp()
 WHERE tenant_id=tenant AND id=p_pedido;
 result:=operaciones.pedido_transicionar(p_empresa,p_pedido,p_version,'CONFIRMED','PAYMENT_VALIDATED',btrim(p_motivo));
 UPDATE plataforma.idempotency_keys SET response_payload=result WHERE idempotency_key=p_key;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.3-ecommerce','pedido',p_pedido,'digital_sales.ecommerce.payments.review',correlation,
  jsonb_build_object('empresa_id',p_empresa,'review_id',review_id,'decision','VALIDATED','resultado','succeeded'));
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION ventas_digitales.pago_manual_revision_contexto(uuid,uuid),
 ventas_digitales.pago_manual_revisar(uuid,uuid,bigint,text,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ventas_digitales.pago_manual_revision_contexto(uuid,uuid),
 ventas_digitales.pago_manual_revisar(uuid,uuid,bigint,text,varchar) TO mastererp_app;

-- Finance keeps its existing review/posting command when subscribed. Extend its
-- existing allowlist so custom manual methods are not stranded outside the queue.
DO $transition$
DECLARE signature regprocedure; definition text;
 old_methods text:=$old$('mobile','transfer','mobile_payment','bank_transfer')$old$;
 new_methods text:=$new$('mobile','transfer','mobile_payment','bank_transfer','custom')$new$;
BEGIN
 FOREACH signature IN ARRAY ARRAY[
  'administracion.pago_revisar(uuid,uuid,bigint,text,text,jsonb,character varying)'::regprocedure,
  'administracion.pagos_pendientes_leer(uuid,integer)'::regprocedure
 ] LOOP
  definition:=pg_get_functiondef(signature);
  IF position(new_methods IN definition)>0 THEN CONTINUE; END IF;
  IF position(old_methods IN definition)=0 THEN RAISE EXCEPTION 'Unexpected Finance review method definition'; END IF;
  EXECUTE replace(definition,old_methods,new_methods);
 END LOOP;
END $transition$;
