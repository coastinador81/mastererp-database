-- New commands over the unpublished 114 candidate; no changes to applied migrations.
WITH added AS (
 INSERT INTO plataforma.permissions(code,description) VALUES
 ('administration.purchases.approve','Approve purchase suggestions and create canonical purchase drafts')
 ON CONFLICT DO NOTHING RETURNING code
)
INSERT INTO plataforma.role_permissions(role_id,permission_code)
SELECT r.id,a.code FROM plataforma.roles r CROSS JOIN added a WHERE r.code='tenant.finance_admin'
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION administracion.sugerencias_compra_leer(p_company uuid,p_id uuid DEFAULT NULL,p_limit integer DEFAULT 25,p_after uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,catalogo,operaciones,organizacion,plataforma,pg_temp AS $$
DECLARE result jsonb;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 101 THEN RAISE EXCEPTION 'Invalid limit' USING ERRCODE='22023'; END IF;
 IF plataforma.has_current_tenant_capability('erp.finance','administration.purchases.read',p_company) IS NOT TRUE THEN
  RAISE EXCEPTION 'Purchase suggestion access denied' USING ERRCODE='42501'; END IF;
 SELECT COALESCE(jsonb_agg(item ORDER BY id),'[]'::jsonb) INTO result FROM (
 SELECT s.id,jsonb_build_object('id',s.id,'reference','SC-'||left(s.id::text,8),'version',s.version,
 'tenantId',s.tenant_id,'companyId',s.empresa_id,'node',s.nodo_id,'nodeName',b.name,
 'baseCurrency',(SELECT c.base_currency_code FROM organizacion.companies c WHERE c.tenant_id=s.tenant_id AND c.id=s.empresa_id),
 'date',s.fecha,'originRole',s.origen_tipo,'generationSource',s.generada_por,'supplierId',s.proveedor_id,
 'supplier',t.nombre,'reason',s.motivo,'status',s.estado,'responsibleName',u.display_name,
 'orderId',s.orden_compra_id,'requestId',s.solicitud_compra_id,'localOnly',false,'createdAt',s.creado_en,
 'lines',(SELECT COALESCE(jsonb_agg(jsonb_build_object('id',d.producto_id,'code',p.codigo,'name',p.nombre,
  'quantity',d.cantidad_final::text,'systemQuantity',d.cantidad_sistema::text,'operatorQuantity',d.cantidad_operador::text,
  'cost',d.costo_unitario::text,'currency',d.moneda,'version',d.producto_version) ORDER BY d.posicion),'[]'::jsonb)
  FROM administracion.detalles_sugerencia_compra d JOIN catalogo.productos p ON (p.tenant_id,p.id)=(d.tenant_id,d.producto_id)
  WHERE (d.tenant_id,d.empresa_id,d.sugerencia_id)=(s.tenant_id,s.empresa_id,s.id))) item
 FROM administracion.sugerencias_compra s JOIN organizacion.branches b ON (b.tenant_id,b.company_id,b.id)=(s.tenant_id,s.empresa_id,s.nodo_id)
 JOIN catalogo.terceros t ON (t.tenant_id,t.id)=(s.tenant_id,s.proveedor_id)
 LEFT JOIN plataforma.users u ON u.id=s.responsable_id
 WHERE s.tenant_id=plataforma.current_app_tenant_id() AND s.empresa_id=p_company
 AND plataforma.has_current_tenant_capability('erp.finance','administration.purchases.read',p_company,s.nodo_id)
 AND (p_id IS NULL OR s.id=p_id) AND (p_after IS NULL OR s.id>p_after) ORDER BY s.id LIMIT p_limit) q;
 IF p_id IS NOT NULL AND jsonb_array_length(result)=0 THEN RAISE EXCEPTION 'Suggestion not found' USING ERRCODE='P0002'; END IF;
 RETURN CASE WHEN p_id IS NULL THEN result ELSE result->0 END;
END $$;

CREATE OR REPLACE FUNCTION administracion.sugerencia_compra_comando(
 p_company uuid,p_action text,p_id uuid,p_version bigint,p_key text,p_payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,catalogo,operaciones,organizacion,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); actor uuid:=plataforma.current_app_user_id();
 operation text:='administration.purchase.suggestion.'||p_action; cache_key text; fingerprint text;
 cached plataforma.idempotency_keys%ROWTYPE; target administracion.sugerencias_compra%ROWTYPE;
 product catalogo.productos%ROWTYPE; line jsonb; pos integer:=0; node uuid; supplier uuid;
 quantity numeric; cost numeric; currency text; base_currency text; document jsonb; request_result jsonb; order_result jsonb;
 request_key text; order_key text; lock_key text; result jsonb; correlation uuid;
BEGIN
 IF p_action IS NULL OR p_action NOT IN ('create','update','cancel','approve') OR jsonb_typeof(p_payload) IS DISTINCT FROM 'object'
 OR octet_length(p_payload::text)>60000 THEN RAISE EXCEPTION 'Invalid suggestion input' USING ERRCODE='22023'; END IF;
 IF plataforma.has_current_tenant_capability('erp.finance','administration.purchases.read',p_company) IS NOT TRUE
 OR plataforma.has_current_tenant_capability('erp.finance','administration.purchases.write',p_company) IS NOT TRUE
 OR (p_action='approve' AND plataforma.has_current_tenant_capability('erp.finance','administration.purchases.approve',p_company) IS NOT TRUE) THEN
  RAISE EXCEPTION 'Suggestion operation denied' USING ERRCODE='42501'; END IF;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 IF correlation IS NULL OR current_setting('app.current_operation',true) IS DISTINCT FROM operation THEN
  RAISE EXCEPTION 'Suggestion operation context denied' USING ERRCODE='42501'; END IF;
 IF p_key IS NULL OR p_key !~ '^[A-Za-z0-9._:-]{1,128}$' THEN RAISE EXCEPTION 'Idempotency key required' USING ERRCODE='22023'; END IF;
 cache_key:=encode(sha256(convert_to(jsonb_build_array(actor,tenant,p_company,operation,p_key)::text,'UTF8')),'hex');
 fingerprint:=encode(sha256(convert_to(jsonb_build_array(p_id,p_version,p_payload)::text,'UTF8')),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended(cache_key,0));
 SELECT * INTO cached FROM plataforma.idempotency_keys WHERE idempotency_key=cache_key;
 IF FOUND THEN
  IF (cached.actor_user_id,cached.request_tenant_id,cached.operation,cached.request_fingerprint)
    IS DISTINCT FROM (actor,tenant,operation,fingerprint) OR cached.response_payload IS NULL THEN
   RAISE EXCEPTION 'Suggestion idempotency conflict' USING ERRCODE='23505'; END IF;
  PERFORM administracion.sugerencias_compra_leer(p_company,cached.resource_id);
  RETURN cached.response_payload||jsonb_build_object('replayed',true);
 END IF;
 IF p_action='approve' THEN
  request_key:='suggestion.'||p_id::text||'.request'; order_key:='suggestion.'||p_id::text||'.order';
  -- Acquire nested-command advisory locks before the company lock, like purchase_write.
  FOR lock_key IN SELECT encode(sha256(convert_to(jsonb_build_array(actor,tenant,p_company,op,k)::text,'UTF8')),'hex')
   FROM (VALUES('administracion.documento.solicitud_compra.crear',request_key),('administracion.documento.orden_compra.crear',order_key)) v(op,k) ORDER BY 1 LOOP
   PERFORM pg_advisory_xact_lock(hashtextextended(lock_key,0));
  END LOOP;
 END IF;
 PERFORM 1 FROM organizacion.companies WHERE tenant_id=tenant AND id=p_company FOR UPDATE;
 IF p_action='create' THEN
  IF p_id IS NOT NULL OR p_version IS NOT NULL OR EXISTS(SELECT 1 FROM jsonb_object_keys(p_payload) k WHERE k NOT IN ('date','node_id','supplier_id','origin_role','reason','lines'))
  OR p_payload->>'origin_role' IS NULL OR p_payload->>'origin_role' NOT IN ('jefe_compras','operador_nodo')
  OR jsonb_typeof(p_payload->'reason') IS DISTINCT FROM 'string' OR jsonb_typeof(p_payload->'date') IS DISTINCT FROM 'string'
  OR NULLIF(p_payload->>'date','') IS NULL OR length(btrim(COALESCE(p_payload->>'reason',''))) NOT BETWEEN 1 AND 2000
  OR jsonb_typeof(p_payload->'lines') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Invalid suggestion fields' USING ERRCODE='22023'; END IF;
  IF jsonb_array_length(p_payload->'lines') NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Invalid line count' USING ERRCODE='22023'; END IF;
  node:=(p_payload->>'node_id')::uuid;supplier:=(p_payload->>'supplier_id')::uuid;
  IF node IS NULL OR plataforma.has_current_tenant_capability('erp.finance','administration.purchases.write',p_company,node) IS NOT TRUE
  OR NOT EXISTS(SELECT 1 FROM operaciones.nodos n JOIN organizacion.branches b ON (b.tenant_id,b.company_id,b.id)=(n.tenant_id,n.empresa_id,n.id)
   WHERE (n.tenant_id,n.empresa_id,n.id)=(tenant,p_company,node) AND n.estado<>'ARCHIVED' AND b.status='active') THEN
   RAISE EXCEPTION 'Node unavailable in company' USING ERRCODE='42501'; END IF;
  IF NOT EXISTS(SELECT 1 FROM catalogo.proveedores_catalogo s WHERE s.tenant_id=tenant AND s.tercero_id=supplier AND s.estado='ACTIVE') THEN
   RAISE EXCEPTION 'Supplier unavailable' USING ERRCODE='22023'; END IF;
  INSERT INTO administracion.sugerencias_compra(tenant_id,empresa_id,sucursal_id,nodo_id,fecha,origen_tipo,referencia_origen,proveedor_id,motivo)
   VALUES(tenant,p_company,node,node,(p_payload->>'date')::date,p_payload->>'origin_role',cache_key,supplier,p_payload->>'reason') RETURNING * INTO target;
  FOR line IN SELECT * FROM jsonb_array_elements(p_payload->'lines') LOOP
   IF jsonb_typeof(line) IS DISTINCT FROM 'object' OR EXISTS(SELECT 1 FROM jsonb_object_keys(line) k WHERE k NOT IN ('product_id','quantity','operator_quantity'))
   OR COALESCE(line->>'quantity','') !~ '^[0-9]+([.][0-9]{1,6})?$' THEN RAISE EXCEPTION 'Invalid suggestion line' USING ERRCODE='22023'; END IF;
   SELECT * INTO product FROM catalogo.productos p WHERE p.tenant_id=tenant AND p.id=(line->>'product_id')::uuid AND p.estado='ACTIVE';
   IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM catalogo.producto_proveedores x WHERE x.tenant_id=tenant AND x.producto_id=product.id AND x.tercero_id=supplier) THEN
    RAISE EXCEPTION 'Product not associated with supplier' USING ERRCODE='22023'; END IF;
   IF line ? 'operator_quantity' AND (target.origen_tipo<>'operador_nodo' OR COALESCE(line->>'operator_quantity','') !~ '^[0-9]+([.][0-9]{1,6})?$') THEN RAISE EXCEPTION 'Invalid operator proposal' USING ERRCODE='22023'; END IF;
   quantity:=(line->>'quantity')::numeric;pos:=pos+1;
   cost:=CASE WHEN product.atributos->>'cost_price' ~ '^[0-9]+([.][0-9]{1,6})?$' THEN (product.atributos->>'cost_price')::numeric ELSE NULL END;
   currency:=CASE WHEN product.atributos->>'pricing_currency' IN ('VES','USD','EUR') THEN product.atributos->>'pricing_currency' ELSE NULL END;
   INSERT INTO administracion.detalles_sugerencia_compra(tenant_id,empresa_id,sucursal_id,sugerencia_id,posicion,producto_id,producto_version,cantidad_operador,cantidad_final,costo_unitario,moneda)
    VALUES(tenant,p_company,node,target.id,pos,product.id,product.version,CASE WHEN target.origen_tipo='operador_nodo' THEN COALESCE((line->>'operator_quantity')::numeric,quantity) ELSE NULL END,quantity,cost,currency);
  END LOOP;
 ELSE
  SELECT * INTO target FROM administracion.sugerencias_compra WHERE tenant_id=tenant AND empresa_id=p_company AND id=p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Suggestion not found' USING ERRCODE='P0002'; END IF;
  IF p_version IS NULL OR target.version<>p_version THEN RAISE EXCEPTION 'Stale suggestion version' USING ERRCODE='40001'; END IF;
  IF plataforma.has_current_tenant_capability('erp.finance','administration.purchases.write',p_company,target.nodo_id) IS NOT TRUE THEN
   RAISE EXCEPTION 'Suggestion node access denied' USING ERRCODE='42501'; END IF;
  IF target.estado<>'pendiente' THEN RAISE EXCEPTION 'Suggestion already decided' USING ERRCODE='55000'; END IF;
  IF p_action='update' THEN
   IF EXISTS(SELECT 1 FROM jsonb_object_keys(p_payload) k WHERE k<>'lines') OR jsonb_typeof(p_payload->'lines') IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Only final quantities may be updated' USING ERRCODE='22023'; END IF;
   IF jsonb_array_length(p_payload->'lines')<>(SELECT count(*) FROM administracion.detalles_sugerencia_compra WHERE sugerencia_id=target.id) THEN
    RAISE EXCEPTION 'All suggestion lines required' USING ERRCODE='22023'; END IF;
   IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_payload->'lines') x GROUP BY x->>'product_id' HAVING count(*)>1) THEN
    RAISE EXCEPTION 'Duplicate product' USING ERRCODE='22023'; END IF;
   FOR line IN SELECT * FROM jsonb_array_elements(p_payload->'lines') LOOP
    IF COALESCE(line->>'quantity','') !~ '^[0-9]+([.][0-9]{1,6})?$' OR EXISTS(SELECT 1 FROM jsonb_object_keys(line) k WHERE k NOT IN ('product_id','quantity')) THEN
     RAISE EXCEPTION 'Invalid final quantity' USING ERRCODE='22023'; END IF;
    UPDATE administracion.detalles_sugerencia_compra SET cantidad_final=(line->>'quantity')::numeric,version=version+1
     WHERE tenant_id=tenant AND empresa_id=p_company AND sugerencia_id=target.id AND producto_id=(line->>'product_id')::uuid;
    IF NOT FOUND THEN RAISE EXCEPTION 'Suggestion product mismatch' USING ERRCODE='23503'; END IF;
   END LOOP;
   UPDATE administracion.sugerencias_compra SET version=version+1 WHERE id=target.id;
  ELSIF p_action='cancel' THEN
   IF p_payload<>'{}'::jsonb THEN RAISE EXCEPTION 'Invalid cancellation' USING ERRCODE='22023'; END IF;
   UPDATE administracion.sugerencias_compra SET estado='cancelada',version=version+1 WHERE id=target.id;
  ELSE
   IF EXISTS(SELECT 1 FROM jsonb_object_keys(p_payload) k WHERE k NOT IN ('tipo_cambio','cambio_fecha','cambio_fuente')) THEN
    RAISE EXCEPTION 'Invalid approval metadata' USING ERRCODE='22023'; END IF;
   PERFORM 1 FROM catalogo.productos p JOIN administracion.detalles_sugerencia_compra d ON (d.tenant_id,d.producto_id)=(p.tenant_id,p.id) WHERE d.sugerencia_id=target.id ORDER BY p.id FOR SHARE OF p;
   PERFORM 1 FROM catalogo.proveedores_catalogo s WHERE s.tenant_id=tenant AND s.tercero_id=target.proveedor_id FOR SHARE;
   IF EXISTS(SELECT 1 FROM administracion.detalles_sugerencia_compra d JOIN catalogo.productos p ON (p.tenant_id,p.id)=(d.tenant_id,d.producto_id)
    WHERE d.sugerencia_id=target.id AND (d.costo_unitario IS NULL OR d.moneda IS NULL OR p.estado<>'ACTIVE' OR p.version<>d.producto_version
    OR NOT EXISTS(SELECT 1 FROM catalogo.producto_proveedores x WHERE x.tenant_id=tenant AND x.producto_id=p.id AND x.tercero_id=target.proveedor_id))) THEN
    RAISE EXCEPTION 'Product or cost snapshot requires review' USING ERRCODE='40001'; END IF;
   IF (SELECT count(DISTINCT moneda) FROM administracion.detalles_sugerencia_compra WHERE sugerencia_id=target.id)<>1 THEN
    RAISE EXCEPTION 'One currency per purchase order required' USING ERRCODE='22023'; END IF;
   SELECT d.moneda INTO currency FROM administracion.detalles_sugerencia_compra d WHERE d.sugerencia_id=target.id LIMIT 1;
   SELECT c.base_currency_code INTO base_currency FROM organizacion.companies c WHERE c.tenant_id=tenant AND c.id=p_company;
   SELECT jsonb_build_object('fecha',target.fecha,'proveedor_id',target.proveedor_id,'moneda',currency,
    'tipo_cambio',CASE WHEN currency=base_currency THEN '1' ELSE p_payload->>'tipo_cambio' END,
    'cambio_fecha',CASE WHEN currency=base_currency THEN target.fecha::text ELSE p_payload->>'cambio_fecha' END,
    'cambio_fuente',CASE WHEN currency=base_currency THEN 'same-currency' ELSE p_payload->>'cambio_fuente' END,
    'lineas',jsonb_agg(jsonb_build_object('descripcion',p.nombre,'cantidad',d.cantidad_final::text,'precio_unitario',d.costo_unitario::text) ORDER BY d.posicion)) INTO document
    FROM administracion.detalles_sugerencia_compra d JOIN catalogo.productos p ON (p.tenant_id,p.id)=(d.tenant_id,d.producto_id) WHERE d.sugerencia_id=target.id;
   PERFORM set_config('app.current_operation','administracion.documento.solicitud_compra.crear',true);
   request_result:=administracion.purchase_write(p_company,'solicitud_compra',NULL,NULL,request_key,document);
   PERFORM set_config('app.current_operation','administracion.documento.orden_compra.crear',true);
   order_result:=administracion.purchase_write(p_company,'orden_compra',NULL,NULL,order_key,document||jsonb_build_object('origen_id',request_result->>'id'));
   PERFORM set_config('app.current_operation',operation,true);
   -- Preserve canonical product IDs and the node on both existing document types.
   UPDATE administracion.documentos SET sucursal_id=target.nodo_id,version=version+1
    WHERE tenant_id=tenant AND empresa_id=p_company AND id IN ((request_result->>'id')::uuid,(order_result->>'id')::uuid);
   UPDATE administracion.detalles_documento l SET producto_id=d.producto_id,sucursal_id=target.nodo_id,version=l.version+1
    FROM administracion.detalles_sugerencia_compra d WHERE d.sugerencia_id=target.id AND l.posicion=d.posicion
    AND l.tenant_id=tenant AND l.empresa_id=p_company AND l.documento_id IN ((request_result->>'id')::uuid,(order_result->>'id')::uuid);
   UPDATE administracion.sugerencias_compra SET estado='aprobada',responsable_id=actor,solicitud_compra_id=(request_result->>'id')::uuid,
    orden_compra_id=(order_result->>'id')::uuid,version=version+1 WHERE id=target.id;
  END IF;
 END IF;
 result:=administracion.sugerencias_compra_leer(p_company,target.id)||jsonb_build_object('replayed',false);
 INSERT INTO plataforma.idempotency_keys(idempotency_key,actor_user_id,operation,resource_id,request_fingerprint,request_tenant_id,response_payload)
  VALUES(cache_key,actor,operation,target.id,fingerprint,tenant,result);
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
  VALUES(tenant,actor,'2.2.1-administration','sugerencia_compra',target.id,operation,correlation,jsonb_build_object('empresa_id',p_company,'resultado','succeeded'));
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION administracion.sugerencias_compra_leer(uuid,uuid,integer,uuid),
 administracion.sugerencia_compra_comando(uuid,text,uuid,bigint,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.sugerencias_compra_leer(uuid,uuid,integer,uuid),
 administracion.sugerencia_compra_comando(uuid,text,uuid,bigint,text,jsonb) TO mastererp_app;
