-- 139: Ecommerce purchase order cost review (Catálogo > Orden de compra).
-- Each purchase order line linked to a catalog product (detalles_documento.producto_id) is compared with
-- the catalog cost (catalogo.productos.atributos.cost_price in atributos.pricing_currency, default USD,
-- same rule as the catalog editor). Lines without producto_id are reported as sin_vinculo and never alert.
-- States: igual | diferente | sin_vinculo | sin_costo | sin_tasa | actualizado | dejado.
-- Tolerance: exact when both currencies match; 0.01 (order currency) when a conversion through VES with
-- catalogo.tasa_cambio_actual is needed. A decision is final: 'dejado' is never reopened even if the
-- catalog cost changes later. 'actualizar' changes ONLY atributos.cost_price (keeps pricing_currency,
-- converts the order price into it, rounded to 6 decimals) and never touches precio (sale price).
-- TEMP: any active user of the company may review costs and update the catalog cost (same rule as 138,
-- ecommerce.purchase_company_access). Only orders in status 'completada' accept decisions.
-- Replace with erp.catalog + catalog.products.write once the access model is decided.

-- Final decision per order line. Append-only: one row per line, never updated or deleted.
-- No FK to detalles_documento on purpose: Finance may rewrite lines of editable orders.
CREATE TABLE IF NOT EXISTS ecommerce.revision_costo_orden_compra(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id),
 empresa_id uuid NOT NULL REFERENCES organizacion.companies(id),
 documento_id uuid NOT NULL,
 linea_id uuid NOT NULL,
 posicion integer NOT NULL CHECK(posicion>0),
 producto_id uuid NOT NULL,
 decision text NOT NULL CHECK(decision IN ('actualizado','dejado')),
 moneda_orden char(3) NOT NULL,
 precio_orden numeric NOT NULL CHECK(precio_orden>=0),
 moneda_catalogo char(3) NOT NULL,
 costo_catalogo_antes numeric,
 costo_catalogo_nuevo numeric,
 producto_version_antes bigint NOT NULL,
 decidido_por uuid NOT NULL REFERENCES plataforma.users(id),
 decidido_en timestamptz NOT NULL DEFAULT transaction_timestamp(),
 correlation_id uuid NOT NULL,
 UNIQUE(tenant_id,empresa_id,linea_id),
 CHECK((decision='actualizado')=(costo_catalogo_nuevo IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS revision_costo_orden_compra_documento_idx
 ON ecommerce.revision_costo_orden_compra(tenant_id,empresa_id,documento_id);

-- Catalog cost history written by this flow (append-only).
CREATE TABLE IF NOT EXISTS ecommerce.historial_costo_catalogo(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id),
 empresa_id uuid NOT NULL REFERENCES organizacion.companies(id),
 producto_id uuid NOT NULL,
 documento_id uuid NOT NULL,
 linea_id uuid NOT NULL,
 moneda_catalogo char(3) NOT NULL,
 costo_anterior numeric,
 costo_nuevo numeric NOT NULL CHECK(costo_nuevo>0),
 producto_version_anterior bigint NOT NULL,
 producto_version_nueva bigint NOT NULL,
 origen text NOT NULL DEFAULT 'ecommerce.orden_compra' CHECK(origen='ecommerce.orden_compra'),
 actualizado_por uuid NOT NULL REFERENCES plataforma.users(id),
 actualizado_en timestamptz NOT NULL DEFAULT transaction_timestamp(),
 correlation_id uuid NOT NULL,
 FOREIGN KEY(tenant_id,producto_id) REFERENCES catalogo.productos(tenant_id,id)
);
CREATE INDEX IF NOT EXISTS historial_costo_catalogo_producto_idx
 ON ecommerce.historial_costo_catalogo(tenant_id,producto_id,actualizado_en DESC);

CREATE OR REPLACE FUNCTION ecommerce.cost_review_append_only() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 RAISE EXCEPTION '% is append-only',TG_TABLE_NAME USING ERRCODE='55000';
END $$;
DROP TRIGGER IF EXISTS revision_costo_orden_compra_append_only ON ecommerce.revision_costo_orden_compra;
CREATE TRIGGER revision_costo_orden_compra_append_only BEFORE UPDATE OR DELETE ON ecommerce.revision_costo_orden_compra
 FOR EACH ROW EXECUTE FUNCTION ecommerce.cost_review_append_only();
DROP TRIGGER IF EXISTS historial_costo_catalogo_append_only ON ecommerce.historial_costo_catalogo;
CREATE TRIGGER historial_costo_catalogo_append_only BEFORE UPDATE OR DELETE ON ecommerce.historial_costo_catalogo
 FOR EACH ROW EXECUTE FUNCTION ecommerce.cost_review_append_only();
ALTER TABLE ecommerce.revision_costo_orden_compra ENABLE ROW LEVEL SECURITY;
ALTER TABLE ecommerce.historial_costo_catalogo ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ecommerce.revision_costo_orden_compra,ecommerce.historial_costo_catalogo FROM PUBLIC,mastererp_app;
REVOKE ALL ON FUNCTION ecommerce.cost_review_append_only() FROM PUBLIC;

-- Private: current <currency>/VES rate (NULL when unknown). VES is the pivot of catalogo.tasas_cambio.
CREATE OR REPLACE FUNCTION ecommerce.purchase_cost_convert(p_amount numeric,p_from text,p_to text)
RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,catalogo,pg_temp AS $$
DECLARE ves numeric; rate numeric; source text:=upper(btrim(p_from)); target text:=upper(btrim(p_to));
BEGIN
 IF p_amount IS NULL OR source IS NULL OR target IS NULL THEN RETURN NULL; END IF;
 IF source=target THEN RETURN p_amount; END IF;
 IF source='VES' THEN ves:=p_amount;
 ELSE
  rate:=NULLIF(catalogo.tasa_cambio_actual(source,'VES')->>'rate','')::numeric;
  IF rate IS NULL OR rate<=0 THEN RETURN NULL; END IF;
  ves:=p_amount*rate;
 END IF;
 IF target='VES' THEN RETURN ves; END IF;
 rate:=NULLIF(catalogo.tasa_cambio_actual(target,'VES')->>'rate','')::numeric;
 IF rate IS NULL OR rate<=0 THEN RETURN NULL; END IF;
 RETURN ves/rate;
END $$;
REVOKE ALL ON FUNCTION ecommerce.purchase_cost_convert(numeric,text,text) FROM PUBLIC;

-- Private: per-line comparison of one order (no access check; callers check access).
CREATE OR REPLACE FUNCTION ecommerce.purchase_order_cost_lines(p_company uuid,p_id uuid,p_actionable boolean)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,ecommerce,administracion,catalogo,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); r record; result jsonb:='[]'::jsonb;
 cost numeric; cat_currency text; converted numeric; state text; difference numeric; pct numeric; raw_currency text;
BEGIN
 FOR r IN
  SELECT l.id,l.posicion,l.descripcion,l.cantidad,l.precio_unitario,l.total,l.producto_id,btrim(d.moneda) AS moneda_orden,
   p.id AS p_id,p.codigo,p.nombre,p.version AS p_version,p.atributos,
   v.decision,v.decidido_en,v.decidido_por,v.costo_catalogo_antes,v.costo_catalogo_nuevo,btrim(v.moneda_catalogo) AS v_moneda,v.precio_orden AS v_precio
  FROM administracion.detalles_documento l
  JOIN administracion.documentos d ON (d.tenant_id,d.empresa_id,d.id)=(l.tenant_id,l.empresa_id,l.documento_id)
  LEFT JOIN catalogo.productos p ON (p.tenant_id,p.id)=(l.tenant_id,l.producto_id)
  LEFT JOIN ecommerce.revision_costo_orden_compra v ON (v.tenant_id,v.empresa_id,v.linea_id)=(l.tenant_id,l.empresa_id,l.id)
  WHERE l.tenant_id=tenant AND l.empresa_id=p_company AND l.documento_id=p_id
  ORDER BY l.posicion
 LOOP
  cost:=NULL; cat_currency:=NULL; converted:=NULL; difference:=NULL; pct:=NULL;
  IF r.p_id IS NOT NULL THEN
   cost:=CASE WHEN r.atributos->>'cost_price' ~ '^[0-9]+([.][0-9]+)?$' THEN (r.atributos->>'cost_price')::numeric END;
   IF cost IS NOT NULL AND cost<=0 THEN cost:=NULL; END IF;
   raw_currency:=upper(btrim(COALESCE(r.atributos->>'pricing_currency','USD')));
   cat_currency:=CASE WHEN raw_currency IN ('VES','USD','EUR') THEN raw_currency ELSE 'USD' END;
   IF cost IS NOT NULL THEN
    converted:=ecommerce.purchase_cost_convert(cost,cat_currency,r.moneda_orden);
    IF converted IS NOT NULL THEN
     converted:=round(converted,6);
     difference:=r.precio_unitario-converted;
     pct:=CASE WHEN converted>0 THEN round(difference/converted*100,2) END;
    END IF;
   END IF;
  END IF;
  state:=CASE
   WHEN r.decision IS NOT NULL THEN r.decision
   WHEN r.producto_id IS NULL OR r.p_id IS NULL THEN 'sin_vinculo'
   WHEN cost IS NULL THEN 'sin_costo'
   WHEN converted IS NULL THEN 'sin_tasa'
   WHEN cat_currency=r.moneda_orden AND r.precio_unitario=cost THEN 'igual'
   WHEN cat_currency<>r.moneda_orden AND abs(difference)<=0.01 THEN 'igual'
   ELSE 'diferente' END;
  result:=result||jsonb_build_array(jsonb_build_object(
   'linea_id',r.id,'posicion',r.posicion,'descripcion',r.descripcion,'cantidad',r.cantidad::text,
   'precio_unitario',r.precio_unitario::text,'total',r.total::text,'producto_id',r.producto_id,
   'producto_codigo',r.codigo,'producto_nombre',r.nombre,'producto_version',r.p_version,
   'moneda_orden',r.moneda_orden,'moneda_catalogo',cat_currency,
   'costo_catalogo',trim_scale(cost)::text,'costo_catalogo_en_moneda_orden',trim_scale(converted)::text,
   'diferencia',trim_scale(difference)::text,'diferencia_pct',pct::text,
   'conversion',cat_currency IS NOT NULL AND cat_currency<>r.moneda_orden,
   'estado_costo',state,'accionable',p_actionable AND state='diferente',
   'revision',CASE WHEN r.decision IS NULL THEN NULL ELSE jsonb_build_object('decision',r.decision,
    'decidido_en',r.decidido_en,'decidido_por',r.decidido_por,'moneda_catalogo',r.v_moneda,'precio_orden',r.v_precio::text,
    'costo_catalogo_antes',r.costo_catalogo_antes::text,'costo_catalogo_nuevo',r.costo_catalogo_nuevo::text) END));
 END LOOP;
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION ecommerce.purchase_order_cost_lines(uuid,uuid,boolean) FROM PUBLIC;

-- Private: summary of the comparison (the list alert uses pendientes>0).
CREATE OR REPLACE FUNCTION ecommerce.purchase_order_cost_summary(p_lines jsonb)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path=pg_catalog,pg_temp AS $$
 SELECT jsonb_build_object(
  'lineas',count(*),
  'pendientes',count(*) FILTER(WHERE x->>'estado_costo'='diferente'),
  'iguales',count(*) FILTER(WHERE x->>'estado_costo'='igual'),
  'actualizados',count(*) FILTER(WHERE x->>'estado_costo'='actualizado'),
  'dejados',count(*) FILTER(WHERE x->>'estado_costo'='dejado'),
  'sin_vinculo',count(*) FILTER(WHERE x->>'estado_costo'='sin_vinculo'),
  'sin_costo',count(*) FILTER(WHERE x->>'estado_costo'='sin_costo'),
  'sin_tasa',count(*) FILTER(WHERE x->>'estado_costo'='sin_tasa'),
  'alerta',count(*) FILTER(WHERE x->>'estado_costo'='diferente')>0)
 FROM jsonb_array_elements(COALESCE(p_lines,'[]'::jsonb)) x
$$;
REVOKE ALL ON FUNCTION ecommerce.purchase_order_cost_summary(jsonb) FROM PUBLIC;

-- Lines now carry their id and producto_id (Ecommerce reader only; Finance shape unchanged).
CREATE OR REPLACE FUNCTION ecommerce.purchase_order_read_core(
 p_company uuid,p_id uuid,p_limit integer,p_after uuid,p_estado text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,administracion,catalogo,plataforma,organizacion,operaciones,pg_temp AS $$
DECLARE result jsonb;
BEGIN
 SELECT COALESCE(jsonb_agg(item ORDER BY id),'[]'::jsonb) INTO result FROM (
 SELECT d.id,jsonb_build_object('id',d.id,'company_id',d.empresa_id,'version',d.version,'clase',d.clase,
 'fecha',d.fecha,'numero',d.numero,'serie',d.serie,'proveedor_id',d.tercero_id,'proveedor',t.nombre,
 'origen_id',d.documento_origen_id,'origen',CASE
   WHEN source.generada_por='sistema_inventario' THEN 'sistema'
   WHEN source.origen_tipo='operador_nodo' THEN 'operador'
   ELSE 'jefe_compras' END,
 'nodo_id',CASE WHEN n.id IS NOT NULL THEN d.sucursal_id ELSE NULL END,
 'nodo',CASE WHEN n.id IS NOT NULL THEN b.name ELSE NULL END,
 'moneda',d.moneda,'moneda_base',d.moneda_base,
 'tipo_cambio',d.tipo_cambio::text,'cambio_fecha',d.cambio_fecha,'cambio_fuente',d.cambio_fuente,
 'total',d.total::text,'total_base',d.total_base::text,
 'estado',COALESCE(manual.estado,CASE WHEN source.estado='aprobada' THEN 'enviada' ELSE 'borrador' END),
 'estado_manual',manual.estado IS NOT NULL,'estado_actualizado_en',manual.actualizado_en,
 'estado_version',COALESCE(manual.version,0),
 'editable',source.estado IS DISTINCT FROM 'aprobada' AND NOT d.cerrado AND NOT EXISTS(
 SELECT 1 FROM administracion.documentos child WHERE child.tenant_id=d.tenant_id AND child.empresa_id=d.empresa_id AND child.documento_origen_id=d.id),
 'lineas',CASE WHEN p_id IS NULL THEN NULL ELSE (SELECT COALESCE(jsonb_agg(jsonb_build_object(
 'id',l.id,'producto_id',l.producto_id,
 'descripcion',l.descripcion,'cantidad',l.cantidad::text,'precio_unitario',l.precio_unitario::text,
 'total',l.total::text) ORDER BY l.posicion),'[]'::jsonb) FROM administracion.detalles_documento l
 WHERE (l.tenant_id,l.empresa_id,l.documento_id)=(d.tenant_id,d.empresa_id,d.id)) END) item
 FROM administracion.documentos d
 LEFT JOIN catalogo.terceros t ON (t.tenant_id,t.id)=(d.tenant_id,d.tercero_id)
 LEFT JOIN operaciones.nodos n ON (n.tenant_id,n.empresa_id,n.id)=(d.tenant_id,d.empresa_id,d.sucursal_id)
 LEFT JOIN organizacion.branches b ON (b.tenant_id,b.company_id,b.id)=(d.tenant_id,d.empresa_id,d.sucursal_id)
 LEFT JOIN LATERAL (SELECT s.generada_por,s.origen_tipo,s.estado FROM administracion.sugerencias_compra s
  WHERE (s.tenant_id,s.empresa_id,s.orden_compra_id)=(d.tenant_id,d.empresa_id,d.id) LIMIT 1) source ON true
 LEFT JOIN administracion.estados_orden_compra manual
  ON (manual.tenant_id,manual.empresa_id,manual.documento_id)=(d.tenant_id,d.empresa_id,d.id)
 WHERE d.tenant_id=plataforma.current_app_tenant_id() AND d.empresa_id=p_company AND d.clase='orden_compra'
 AND d.origen_sistema='mastererp.purchase-draft.v1'
 AND (p_estado IS NULL OR COALESCE(manual.estado,CASE WHEN source.estado='aprobada' THEN 'enviada' ELSE 'borrador' END)=p_estado)
 AND (p_id IS NULL OR d.id=p_id) AND (p_after IS NULL OR d.id>p_after)
 ORDER BY d.id LIMIT p_limit) q;
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION ecommerce.purchase_order_read_core(uuid,uuid,integer,uuid,text) FROM PUBLIC;

-- Listing: 138 contract + cost_review summary per order.
CREATE OR REPLACE FUNCTION ecommerce.purchase_order_list(p_company uuid,p_limit integer DEFAULT 25,p_after uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,ecommerce,pg_temp AS $$
DECLARE result jsonb;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 101 THEN RAISE EXCEPTION 'Invalid purchase input' USING ERRCODE='22023'; END IF;
 IF ecommerce.purchase_company_access(p_company) IS NOT TRUE THEN
  RAISE EXCEPTION 'Purchase access denied' USING ERRCODE='42501'; END IF;
 result:=ecommerce.purchase_order_read_core(p_company,NULL,p_limit,p_after,'completada');
 SELECT COALESCE(jsonb_agg(x||jsonb_build_object('cost_review',ecommerce.purchase_order_cost_summary(
   ecommerce.purchase_order_cost_lines(p_company,(x->>'id')::uuid,true))) ORDER BY o),'[]'::jsonb)
  INTO result FROM jsonb_array_elements(result) WITH ORDINALITY AS e(x,o);
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION ecommerce.purchase_order_list(uuid,integer,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ecommerce.purchase_order_list(uuid,integer,uuid) TO mastererp_app;

-- Comparison of one order: lines with estado_costo plus the summary.
CREATE OR REPLACE FUNCTION ecommerce.purchase_order_cost_compare(p_company uuid,p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,ecommerce,pg_temp AS $$
DECLARE head jsonb; actionable boolean; lines jsonb;
BEGIN
 IF p_id IS NULL THEN RAISE EXCEPTION 'Invalid purchase input' USING ERRCODE='22023'; END IF;
 IF ecommerce.purchase_company_access(p_company) IS NOT TRUE THEN
  RAISE EXCEPTION 'Purchase access denied' USING ERRCODE='42501'; END IF;
 head:=ecommerce.purchase_order_read_core(p_company,p_id,1,NULL,NULL)->0;
 IF head IS NULL THEN RAISE EXCEPTION 'Purchase not found' USING ERRCODE='P0002'; END IF;
 actionable:=head->>'estado'='completada';
 lines:=ecommerce.purchase_order_cost_lines(p_company,p_id,actionable);
 RETURN jsonb_build_object('order_id',p_id,'estado',head->>'estado','moneda',head->>'moneda','accionable',actionable,
  'cost_review',ecommerce.purchase_order_cost_summary(lines),'lineas',lines);
END $$;
REVOKE ALL ON FUNCTION ecommerce.purchase_order_cost_compare(uuid,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ecommerce.purchase_order_cost_compare(uuid,uuid) TO mastererp_app;

-- Detail: 138 contract + cost_review summary + cost_lines (comparison per line).
CREATE OR REPLACE FUNCTION ecommerce.purchase_order_read(p_company uuid,p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,ecommerce,pg_temp AS $$
DECLARE result jsonb; compare jsonb;
BEGIN
 IF p_id IS NULL THEN RAISE EXCEPTION 'Invalid purchase input' USING ERRCODE='22023'; END IF;
 IF ecommerce.purchase_company_access(p_company) IS NOT TRUE THEN
  RAISE EXCEPTION 'Purchase access denied' USING ERRCODE='42501'; END IF;
 result:=ecommerce.purchase_order_read_core(p_company,p_id,1,NULL,NULL);
 IF jsonb_array_length(result)=0 THEN RAISE EXCEPTION 'Purchase not found' USING ERRCODE='P0002'; END IF;
 compare:=ecommerce.purchase_order_cost_compare(p_company,p_id);
 RETURN result->0||jsonb_build_object('cost_review',compare->'cost_review','cost_lines',compare->'lineas',
  'cost_review_accionable',compare->'accionable');
END $$;
REVOKE ALL ON FUNCTION ecommerce.purchase_order_read(uuid,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ecommerce.purchase_order_read(uuid,uuid) TO mastererp_app;

-- Apply review decisions in one transaction.
-- p_decisions: [{"line_id":uuid,"action":"actualizar"|"dejar","expected_product_version":bigint}] (1..200);
-- expected_product_version is required for 'actualizar' (40001 when stale), optional for 'dejar'.
-- Only lines in estado_costo 'diferente' of a 'completada' order; a product may be updated once per request.
-- Requires app.current_operation='ecommerce.purchases.orders.cost_review' and an idempotency key.
CREATE OR REPLACE FUNCTION ecommerce.purchase_order_cost_apply(p_company uuid,p_id uuid,p_decisions jsonb,p_key text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ecommerce,administracion,catalogo,plataforma,organizacion,auditoria,pg_temp AS $$
DECLARE actor uuid:=plataforma.current_app_user_id(); tenant uuid:=plataforma.current_app_tenant_id();
 operation text:='ecommerce.purchases.orders.cost_review'; correlation uuid; raw text; cache_key text; fingerprint text;
 cached plataforma.idempotency_keys%ROWTYPE; head jsonb; lines jsonb; item jsonb; line jsonb; product catalogo.productos%ROWTYPE;
 action text; expected bigint; new_cost numeric; old_cost numeric; result jsonb;
BEGIN
 IF p_id IS NULL OR jsonb_typeof(p_decisions) IS DISTINCT FROM 'array' OR jsonb_array_length(p_decisions) NOT BETWEEN 1 AND 200 THEN
  RAISE EXCEPTION 'Invalid cost review input' USING ERRCODE='22023'; END IF;
 -- TEMP: todos los usuarios de la empresa pueden revisar y actualizar el costo del catálogo desde Ecommerce.
 IF ecommerce.purchase_company_access(p_company) IS NOT TRUE THEN
  RAISE EXCEPTION 'Purchase access denied' USING ERRCODE='42501'; END IF;
 raw:=NULLIF(current_setting('app.correlation_id',true),'');
 correlation:=CASE WHEN raw ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN raw::uuid END;
 IF correlation IS NULL OR actor IS NULL OR current_setting('app.current_operation',true) IS DISTINCT FROM operation THEN
  RAISE EXCEPTION 'Purchase operation context denied' USING ERRCODE='42501'; END IF;
 IF p_key IS NULL OR p_key !~ '^[A-Za-z0-9._:-]{1,128}$' THEN RAISE EXCEPTION 'Idempotency key required' USING ERRCODE='22023'; END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_decisions) x WHERE jsonb_typeof(x)<>'object'
   OR EXISTS(SELECT 1 FROM jsonb_object_keys(x) k WHERE k NOT IN ('line_id','action','expected_product_version'))
   OR COALESCE(x->>'line_id','') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
   OR x->>'action' IS NULL OR x->>'action' NOT IN ('actualizar','dejar')
   OR (x ? 'expected_product_version' AND jsonb_typeof(x->'expected_product_version') NOT IN ('number','null'))
   OR (x->>'action'='actualizar' AND jsonb_typeof(x->'expected_product_version') IS DISTINCT FROM 'number'))
  OR (SELECT count(DISTINCT lower(x->>'line_id')) FROM jsonb_array_elements(p_decisions) x)<>jsonb_array_length(p_decisions) THEN
  RAISE EXCEPTION 'Invalid cost review decisions' USING ERRCODE='22023'; END IF;
 cache_key:=encode(sha256(convert_to(jsonb_build_array(actor,tenant,p_company,operation,p_key)::text,'UTF8')),'hex');
 fingerprint:=encode(sha256(convert_to(jsonb_build_array(p_id,p_decisions)::text,'UTF8')),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended(cache_key,0));
 SELECT * INTO cached FROM plataforma.idempotency_keys WHERE idempotency_key=cache_key;
 IF FOUND THEN
  IF (cached.actor_user_id,cached.request_tenant_id,cached.operation,cached.request_fingerprint)
    IS DISTINCT FROM (actor,tenant,operation,fingerprint) OR cached.response_payload IS NULL THEN
   RAISE EXCEPTION 'Cost review idempotency conflict' USING ERRCODE='23505'; END IF;
  RETURN cached.response_payload||jsonb_build_object('replayed',true);
 END IF;
 -- Same lock order as the purchase commands (company first), then the products by id.
 PERFORM 1 FROM organizacion.companies WHERE tenant_id=tenant AND id=p_company FOR UPDATE;
 head:=ecommerce.purchase_order_read_core(p_company,p_id,1,NULL,NULL)->0;
 IF head IS NULL THEN RAISE EXCEPTION 'Purchase not found' USING ERRCODE='P0002'; END IF;
 IF head->>'estado' IS DISTINCT FROM 'completada' THEN
  RAISE EXCEPTION 'Cost review requires a completed purchase order' USING ERRCODE='55000'; END IF;
 PERFORM 1 FROM catalogo.productos p WHERE p.tenant_id=tenant AND p.id IN (
  SELECT l.producto_id FROM administracion.detalles_documento l
  WHERE l.tenant_id=tenant AND l.empresa_id=p_company AND l.documento_id=p_id AND l.producto_id IS NOT NULL)
  ORDER BY p.id FOR UPDATE OF p;
 lines:=ecommerce.purchase_order_cost_lines(p_company,p_id,true);
 -- A product may be updated only once per request (two lines of the same product would race each other).
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_decisions) x
   JOIN jsonb_array_elements(lines) l ON lower(l->>'linea_id')=lower(x->>'line_id')
   WHERE x->>'action'='actualizar' GROUP BY l->>'producto_id' HAVING count(*)>1) THEN
  RAISE EXCEPTION 'Product repeated in cost update' USING ERRCODE='22023'; END IF;
 FOR item IN SELECT x FROM jsonb_array_elements(p_decisions) x LOOP
  SELECT l INTO line FROM jsonb_array_elements(lines) l WHERE lower(l->>'linea_id')=lower(item->>'line_id');
  IF line IS NULL THEN RAISE EXCEPTION 'Purchase line not found' USING ERRCODE='P0002'; END IF;
  IF line->>'estado_costo' IN ('actualizado','dejado') THEN
   RAISE EXCEPTION 'Cost review already decided' USING ERRCODE='40001'; END IF;
  IF line->>'estado_costo'<>'diferente' THEN
   RAISE EXCEPTION 'Line has no cost difference to review' USING ERRCODE='22023'; END IF;
  SELECT * INTO product FROM catalogo.productos WHERE tenant_id=tenant AND id=(line->>'producto_id')::uuid;
  action:=item->>'action';
  expected:=CASE WHEN jsonb_typeof(item->'expected_product_version')='number' THEN (item->>'expected_product_version')::bigint END;
  IF expected IS NOT NULL AND expected<>product.version THEN
   RAISE EXCEPTION 'Stale product version' USING ERRCODE='40001'; END IF;
  old_cost:=(line->>'costo_catalogo')::numeric;
  new_cost:=NULL;
  IF action='actualizar' THEN
   new_cost:=trim_scale(round(ecommerce.purchase_cost_convert((line->>'precio_unitario')::numeric,line->>'moneda_orden',line->>'moneda_catalogo'),6));
   IF new_cost IS NULL THEN RAISE EXCEPTION 'Exchange rate unavailable' USING ERRCODE='22023'; END IF;
   IF new_cost<=0 THEN RAISE EXCEPTION 'Catalog cost must be positive' USING ERRCODE='22023'; END IF;
   -- Only cost_price changes; pricing_currency and precio (sale price) stay as they are.
   UPDATE catalogo.productos SET atributos=jsonb_set(atributos,'{cost_price}',to_jsonb(new_cost),true),
    version=version+1,actualizado_en=transaction_timestamp() WHERE tenant_id=tenant AND id=product.id;
   INSERT INTO ecommerce.historial_costo_catalogo(tenant_id,empresa_id,producto_id,documento_id,linea_id,moneda_catalogo,
    costo_anterior,costo_nuevo,producto_version_anterior,producto_version_nueva,actualizado_por,correlation_id)
    VALUES(tenant,p_company,product.id,p_id,(line->>'linea_id')::uuid,line->>'moneda_catalogo',old_cost,new_cost,
    product.version,product.version+1,actor,correlation);
  END IF;
  INSERT INTO ecommerce.revision_costo_orden_compra(tenant_id,empresa_id,documento_id,linea_id,posicion,producto_id,decision,
   moneda_orden,precio_orden,moneda_catalogo,costo_catalogo_antes,costo_catalogo_nuevo,producto_version_antes,decidido_por,correlation_id)
   VALUES(tenant,p_company,p_id,(line->>'linea_id')::uuid,(line->>'posicion')::integer,product.id,
   CASE WHEN action='actualizar' THEN 'actualizado' ELSE 'dejado' END,line->>'moneda_orden',(line->>'precio_unitario')::numeric,
   line->>'moneda_catalogo',old_cost,new_cost,product.version,actor,correlation);
  INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
   VALUES(tenant,actor,'2.3.7-purchases','documento',p_id,operation,correlation,jsonb_build_object('empresa_id',p_company,
   'resultado','succeeded','linea_id',line->>'linea_id','producto_id',product.id,
   'decision',CASE WHEN action='actualizar' THEN 'actualizado' ELSE 'dejado' END,
   'moneda_orden',line->>'moneda_orden','precio_orden',line->>'precio_unitario','moneda_catalogo',line->>'moneda_catalogo',
   'costo_catalogo_antes',old_cost,'costo_catalogo_nuevo',new_cost));
 END LOOP;
 result:=ecommerce.purchase_order_read(p_company,p_id)||jsonb_build_object('replayed',false);
 INSERT INTO plataforma.idempotency_keys(idempotency_key,actor_user_id,operation,resource_id,request_fingerprint,request_tenant_id,response_payload)
  VALUES(cache_key,actor,operation,p_id,fingerprint,tenant,result);
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION ecommerce.purchase_order_cost_apply(uuid,uuid,jsonb,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ecommerce.purchase_order_cost_apply(uuid,uuid,jsonb,text) TO mastererp_app;
