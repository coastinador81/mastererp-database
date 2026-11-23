-- Surface repeated customer-reported references and fail closed before a
-- second Finance validation. Historical decisions remain immutable and visible.
CREATE TABLE IF NOT EXISTS administracion.referencias_pago_validadas(
 tenant_id uuid NOT NULL,empresa_id uuid NOT NULL,referencia text NOT NULL,pedido_id uuid NOT NULL,
 creado_en timestamptz NOT NULL DEFAULT transaction_timestamp(),
 PRIMARY KEY(tenant_id,empresa_id,referencia),
 FOREIGN KEY(tenant_id,empresa_id,pedido_id) REFERENCES operaciones.pedidos(tenant_id,empresa_id,id)
);
ALTER TABLE administracion.referencias_pago_validadas ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON administracion.referencias_pago_validadas FROM PUBLIC,mastererp_app;

INSERT INTO administracion.referencias_pago_validadas(tenant_id,empresa_id,referencia,pedido_id)
SELECT review.tenant_id,review.empresa_id,btrim(pedido.pago_snapshot->>'reference'),min(review.pedido_id::text)::uuid
FROM administracion.revisiones_pago review JOIN operaciones.pedidos pedido
 ON (pedido.tenant_id,pedido.empresa_id,pedido.id)=(review.tenant_id,review.empresa_id,review.pedido_id)
WHERE review.estado='VALIDATED' AND NULLIF(btrim(pedido.pago_snapshot->>'reference'),'') IS NOT NULL
GROUP BY review.tenant_id,review.empresa_id,btrim(pedido.pago_snapshot->>'reference')
HAVING count(*)=1 ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION administracion.referencia_pago_validacion_guard()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,operaciones,pg_temp AS $$
DECLARE payment_reference text;
BEGIN
 IF NEW.estado<>'VALIDATED' THEN RETURN NEW; END IF;
 SELECT NULLIF(btrim(pago_snapshot->>'reference'),'') INTO payment_reference
 FROM operaciones.pedidos
 WHERE (tenant_id,empresa_id,id)=(NEW.tenant_id,NEW.empresa_id,NEW.pedido_id);
 IF payment_reference IS NULL THEN RETURN NEW; END IF;
 IF EXISTS(
  SELECT 1 FROM administracion.revisiones_pago review
  JOIN operaciones.pedidos other_order
   ON (other_order.tenant_id,other_order.empresa_id,other_order.id)=
      (review.tenant_id,review.empresa_id,review.pedido_id)
  WHERE review.tenant_id=NEW.tenant_id AND review.empresa_id=NEW.empresa_id
   AND review.pedido_id<>NEW.pedido_id AND review.estado='VALIDATED'
   AND btrim(other_order.pago_snapshot->>'reference')=payment_reference
 ) THEN
  RAISE EXCEPTION 'Payment reference already validated for another order'
   USING ERRCODE='23505',CONSTRAINT='revisiones_pago_referencia_validada_guard';
 END IF;
 INSERT INTO administracion.referencias_pago_validadas(tenant_id,empresa_id,referencia,pedido_id)
 VALUES(NEW.tenant_id,NEW.empresa_id,payment_reference,NEW.pedido_id);
 RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS revisiones_pago_referencia_validada_guard ON administracion.revisiones_pago;
CREATE TRIGGER revisiones_pago_referencia_validada_guard
 BEFORE INSERT ON administracion.revisiones_pago FOR EACH ROW
 EXECUTE FUNCTION administracion.referencia_pago_validacion_guard();

CREATE OR REPLACE FUNCTION administracion.pagos_pendientes_leer(p_empresa uuid,p_limit integer DEFAULT 50)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,operaciones,plataforma,organizacion,pg_temp AS $$
DECLARE result jsonb;
BEGIN
 IF p_empresa IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Invalid input' USING ERRCODE='22023'; END IF;
 IF plataforma.has_current_tenant_capability('erp.finance','administration.receipts.validate',p_empresa) IS NOT TRUE
 THEN RAISE EXCEPTION 'Payment review denied' USING ERRCODE='42501'; END IF;
 SELECT COALESCE(jsonb_agg(item ORDER BY created_at DESC,id DESC),'[]') INTO result FROM (
  SELECT p.id,p.creado_en created_at,jsonb_build_object('order_id',p.id,'number',p.numero,'version',p.version,
   'created_at',p.creado_en,'currency',p.moneda,'base_currency',c.base_currency_code,'total',p.total,
   'customer',p.cliente_snapshot,'payment',p.pago_snapshot,'branch_id',p.sucursal_id,'order_status',p.estado,
   'reference_matches',(SELECT COALESCE(jsonb_agg(jsonb_build_object('order_id',other.id,'number',other.numero,
    'total',other.total,'currency',other.moneda,'payment_status',other.pago_snapshot->>'status',
    'review_decision',other_review.estado,'created_at',other.creado_en) ORDER BY other.creado_en DESC),'[]')
    FROM operaciones.pedidos other
    LEFT JOIN administracion.revisiones_pago other_review
     ON (other_review.tenant_id,other_review.empresa_id,other_review.pedido_id)=
        (other.tenant_id,other.empresa_id,other.id)
    WHERE other.tenant_id=p.tenant_id AND other.empresa_id=p.empresa_id AND other.id<>p.id
     AND NULLIF(btrim(p.pago_snapshot->>'reference'),'') IS NOT NULL
     AND btrim(other.pago_snapshot->>'reference')=btrim(p.pago_snapshot->>'reference')),
   'sale_status',v.estado,'financial_status',CASE WHEN rp.id IS NOT NULL THEN 'REFUNDED'
    WHEN p.estado='CANCELLED' AND r.estado='VALIDATED' THEN 'REFUND_REQUIRED'
    WHEN r.estado='VALIDATED' THEN 'PAYMENT_VALIDATED' WHEN r.estado='REJECTED' THEN 'PAYMENT_REJECTED'
    ELSE 'PAYMENT_PENDING_REVIEW' END,
   'refund',CASE WHEN rp.id IS NULL THEN NULL ELSE jsonb_build_object('id',rp.id,'method',rp.metodo,
    'reference',rp.referencia,'operation_id',rp.operacion_id,'movement_id',rp.movimiento_id,
    'credit_note_id',rp.nota_credito_id,'credit_note_number',nc.numero,'date',op.fecha,'recorded_at',rp.creado_en) END,
   'review',CASE WHEN r.id IS NULL THEN NULL ELSE jsonb_build_object('id',r.id,'decision',r.estado,
    'reason',r.motivo,'evidence',r.evidencia,'reviewed_by',r.creado_por,'reviewed_at',r.creado_en) END) item
  FROM operaciones.pedidos p JOIN organizacion.companies c ON c.tenant_id=p.tenant_id AND c.id=p.empresa_id
  LEFT JOIN administracion.revisiones_pago r ON (r.tenant_id,r.empresa_id,r.pedido_id)=(p.tenant_id,p.empresa_id,p.id)
  LEFT JOIN administracion.ventas_origen v ON (v.tenant_id,v.empresa_id,v.pedido_id)=(p.tenant_id,p.empresa_id,p.id)
  LEFT JOIN administracion.reembolsos_pedido rp ON (rp.tenant_id,rp.empresa_id,rp.pedido_id)=(p.tenant_id,p.empresa_id,p.id)
  LEFT JOIN administracion.operaciones_tesoreria op ON (op.tenant_id,op.empresa_id,op.id)=(rp.tenant_id,rp.empresa_id,rp.operacion_id)
  LEFT JOIN administracion.documentos nc ON (nc.tenant_id,nc.empresa_id,nc.id)=(rp.tenant_id,rp.empresa_id,rp.nota_credito_id)
  WHERE p.tenant_id=plataforma.current_app_tenant_id() AND p.empresa_id=p_empresa
  AND p.pago_snapshot->>'method' IN ('mobile','transfer','mobile_payment','bank_transfer')
  AND (p.pago_snapshot->>'status'='PENDING_VERIFICATION' OR r.id IS NOT NULL)
  ORDER BY p.creado_en DESC,p.id DESC LIMIT p_limit) pending;
 RETURN result;
END $$;

REVOKE ALL ON FUNCTION administracion.referencia_pago_validacion_guard(),
 administracion.pagos_pendientes_leer(uuid,integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.pagos_pendientes_leer(uuid,integer) TO mastererp_app;
