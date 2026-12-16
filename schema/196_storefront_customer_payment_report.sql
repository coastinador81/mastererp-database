-- Customer payment reports are declarations, never settlement or order confirmation.
-- Keep the existing payment review status for compatibility with Finance/Ecommerce.
DO $projection$
DECLARE definition text;
BEGIN
 definition:=pg_get_functiondef('ventas_digitales.cliente_portal_leer(text,text,text,text,uuid,integer)'::regprocedure);
 IF position($old$'version',p.version$old$ IN definition)=0 THEN
  IF position($old$'number',p.numero,'status',p.estado$old$ IN definition)=0 THEN
   RAISE EXCEPTION 'Unexpected customer order projection'; END IF;
  EXECUTE replace(definition,$old$'number',p.numero,'status',p.estado$old$,$new$'number',p.numero,'version',p.version,'status',p.estado$new$);
 END IF;
END $projection$;

CREATE TABLE IF NOT EXISTS ventas_digitales.cliente_pago_reportes (
 tenant_id uuid NOT NULL, empresa_id uuid NOT NULL, pedido_id uuid NOT NULL,
 actor_id uuid NOT NULL REFERENCES plataforma.users(id),
 idempotency_key text NOT NULL CHECK(length(idempotency_key) BETWEEN 1 AND 100),
 fingerprint text NOT NULL, creado_en timestamptz NOT NULL DEFAULT transaction_timestamp(),
 PRIMARY KEY(tenant_id,empresa_id,pedido_id),
 FOREIGN KEY(tenant_id,empresa_id,pedido_id) REFERENCES operaciones.pedidos(tenant_id,empresa_id,id)
);
ALTER TABLE ventas_digitales.cliente_pago_reportes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ventas_digitales.cliente_pago_reportes FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION ventas_digitales.cliente_pago_reportar(
 p_issuer text,p_subject text,p_domain text,p_pedido uuid,p_version bigint,
 p_referencia text,p_banco text,p_key text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,operaciones,administracion,plataforma,auditoria,pg_temp AS $$
DECLARE scope record; current_order operaciones.pedidos%ROWTYPE; actor uuid;
 previous ventas_digitales.cliente_pago_reportes%ROWTYPE; fingerprint text; correlation uuid;
BEGIN
 IF NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'digital_sales.storefront.customer.write' THEN
  RAISE EXCEPTION 'Payment report denied' USING ERRCODE='42501'; END IF;
 IF p_version IS NULL OR p_version<1 OR p_referencia IS NULL OR length(btrim(p_referencia)) NOT BETWEEN 1 AND 80
  OR p_referencia ~ '[[:cntrl:]]' OR p_banco IS NULL OR length(btrim(p_banco))>120 OR p_banco ~ '[[:cntrl:]]'
  OR p_key IS NULL OR length(p_key) NOT BETWEEN 1 AND 100 THEN
  RAISE EXCEPTION 'Invalid payment report' USING ERRCODE='22023'; END IF;
 SELECT * INTO scope FROM ventas_digitales.cliente_contexto(p_issuer,p_subject,p_domain);
 IF scope IS NULL THEN RAISE EXCEPTION 'Customer not found' USING ERRCODE='P0002'; END IF;
 SELECT user_id INTO actor FROM plataforma.external_identities
 WHERE issuer=p_issuer AND subject=p_subject AND status='active';
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 IF actor IS NULL OR correlation IS NULL THEN RAISE EXCEPTION 'Payment report identity required' USING ERRCODE='42501'; END IF;
 SELECT * INTO current_order FROM operaciones.pedidos p
 WHERE (p.tenant_id,p.empresa_id,p.cliente_id,p.id)=(scope.tenant_id,scope.empresa_id,scope.cliente_id,p_pedido)
 FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE='P0002'; END IF;
 fingerprint:=encode(public.digest(jsonb_build_object('version',p_version,'reference',btrim(p_referencia),'bank',btrim(p_banco))::text,'sha256'),'hex');
 SELECT * INTO previous FROM ventas_digitales.cliente_pago_reportes
 WHERE (tenant_id,empresa_id,pedido_id)=(scope.tenant_id,scope.empresa_id,p_pedido);
 IF FOUND THEN
  IF previous.actor_id<>actor OR previous.idempotency_key<>p_key OR previous.fingerprint<>fingerprint THEN
   RAISE EXCEPTION 'Payment report already registered' USING ERRCODE='23505'; END IF;
  RETURN ventas_digitales.cliente_portal_leer(p_issuer,p_subject,p_domain,'orders',p_pedido,1);
 END IF;
 IF current_order.version<>p_version THEN RAISE EXCEPTION 'Stale order version' USING ERRCODE='40001'; END IF;
 IF current_order.estado<>'PENDING' OR COALESCE(current_order.pago_snapshot->>'status','') NOT IN ('PENDING_PAYMENT','PENDING_VERIFICATION')
  OR COALESCE(current_order.pago_snapshot->>'method','') NOT IN ('transfer','bank_transfer','mobile','mobile_payment','custom')
  OR NULLIF(btrim(current_order.pago_snapshot->>'reference'),'') IS NOT NULL THEN
  RAISE EXCEPTION 'Pending unreported manual payment required' USING ERRCODE='23514'; END IF;
 -- Reserve the same canonical reference namespace as checkout, including concurrent reports.
 INSERT INTO administracion.referencias_pago_reportadas(tenant_id,empresa_id,referencia,pedido_id)
 VALUES(scope.tenant_id,scope.empresa_id,btrim(p_referencia),p_pedido);
 INSERT INTO ventas_digitales.cliente_pago_reportes(tenant_id,empresa_id,pedido_id,actor_id,idempotency_key,fingerprint)
 VALUES(scope.tenant_id,scope.empresa_id,p_pedido,actor,p_key,fingerprint);
 UPDATE operaciones.pedidos SET pago_snapshot=pago_snapshot||jsonb_build_object(
  'reference',btrim(p_referencia),'customerBank',NULLIF(btrim(p_banco),''),'customerReportStatus','REPORTED',
  'reported_at',transaction_timestamp(),'status','PENDING_VERIFICATION'),
  version=version+1,actualizado_en=transaction_timestamp()
 WHERE tenant_id=scope.tenant_id AND empresa_id=scope.empresa_id AND id=p_pedido;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(scope.tenant_id,actor,'2.3-ecommerce','pedido',p_pedido,'digital_sales.storefront.payment.report',correlation,
  jsonb_build_object('empresa_id',scope.empresa_id,'resultado','succeeded'));
 RETURN ventas_digitales.cliente_portal_leer(p_issuer,p_subject,p_domain,'orders',p_pedido,1);
END $$;
REVOKE ALL ON FUNCTION ventas_digitales.cliente_pago_reportar(text,text,text,uuid,bigint,text,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ventas_digitales.cliente_pago_reportar(text,text,text,uuid,bigint,text,text,text) TO mastererp_app;
