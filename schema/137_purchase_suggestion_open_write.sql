-- 137: TEMP, any authenticated company member with purchases.read may create, update,
-- cancel or approve a purchase suggestion. Skips administration.purchases.write and
-- administration.purchases.approve at company and node level. JWT, tenant and company
-- scope remain. Replaces sugerencia_compra_comando_v120 (from 129) and the 131 wrapper.
CREATE OR REPLACE FUNCTION administracion.sugerencia_compra_comando_v120(
 p_company uuid,p_action text,p_id uuid,p_version bigint,p_key text,p_payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,catalogo,operaciones,organizacion,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); actor uuid:=plataforma.current_app_user_id();
 operation text:='administration.purchase.suggestion.'||p_action; cache_key text; fingerprint text;
 cached plataforma.idempotency_keys%ROWTYPE; target administracion.sugerencias_compra%ROWTYPE;
 product catalogo.productos%ROWTYPE; line jsonb; pos integer:=0; node uuid; supplier uuid;
 quantity numeric; cost numeric; currency text; base_currency text; document jsonb; request_result jsonb; order_result jsonb;
 order_row administracion.documentos%ROWTYPE; stored_rate jsonb; chief_edit boolean;
 source_currency text; conversion_rate numeric:=1; conversion_date date; conversion_source text;
 request_key text; order_key text; lock_key text; result jsonb; correlation uuid;
BEGIN
 IF p_action IS NULL OR p_action NOT IN ('create','update','cancel','approve') OR jsonb_typeof(p_payload) IS DISTINCT FROM 'object'
 OR octet_length(p_payload::text)>60000 THEN RAISE EXCEPTION 'Invalid suggestion input' USING ERRCODE='22023'; END IF;
 -- TEMP: todos los usuarios pueden cambiar estado / operar sugerencias.
 -- Skip administration.purchases.write and administration.purchases.approve (company and node).
 -- JWT, tenant/company scope and administration.purchases.read remain.
 IF plataforma.has_current_tenant_capability('erp.finance','administration.purchases.read',p_company) IS NOT TRUE THEN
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
  IF p_id IS NOT NULL OR p_version IS NOT NULL OR EXISTS(SELECT 1 FROM jsonb_object_keys(p_payload) k WHERE k NOT IN ('date','node_id','supplier_id','origin_role','reason','lines','approval_mode'))
  OR (p_payload ? 'approval_mode' AND (p_payload->>'approval_mode' IS DISTINCT FROM 'on_create' OR p_payload->>'origin_role' IS DISTINCT FROM 'jefe_compras'))
  OR p_payload->>'origin_role' IS NULL OR p_payload->>'origin_role' NOT IN ('jefe_compras','operador_nodo')
  OR jsonb_typeof(p_payload->'reason') IS DISTINCT FROM 'string' OR jsonb_typeof(p_payload->'date') IS DISTINCT FROM 'string'
  OR NULLIF(p_payload->>'date','') IS NULL OR length(btrim(COALESCE(p_payload->>'reason',''))) NOT BETWEEN 1 AND 2000
  OR jsonb_typeof(p_payload->'lines') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Invalid suggestion fields' USING ERRCODE='22023'; END IF;
  IF jsonb_array_length(p_payload->'lines') NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Invalid line count' USING ERRCODE='22023'; END IF;
  node:=(p_payload->>'node_id')::uuid;supplier:=(p_payload->>'supplier_id')::uuid;
  IF node IS NULL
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
  chief_edit:=p_action='update' AND target.origen_tipo='jefe_compras' AND target.generada_por='manual' AND target.estado IN ('pendiente','aprobada');
  IF target.estado<>'pendiente' AND NOT chief_edit THEN RAISE EXCEPTION 'Suggestion already decided' USING ERRCODE='55000'; END IF;
  IF p_action='update' THEN
   IF EXISTS(SELECT 1 FROM jsonb_object_keys(p_payload) k WHERE k<>'lines') OR jsonb_typeof(p_payload->'lines') IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Only final quantities may be updated' USING ERRCODE='22023'; END IF;
   IF NOT chief_edit AND jsonb_array_length(p_payload->'lines')<>(SELECT count(*) FROM administracion.detalles_sugerencia_compra WHERE sugerencia_id=target.id) THEN
    RAISE EXCEPTION 'All suggestion lines required' USING ERRCODE='22023'; END IF;
   IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_payload->'lines') x GROUP BY x->>'product_id' HAVING count(*)>1) THEN
    RAISE EXCEPTION 'Duplicate product' USING ERRCODE='22023'; END IF;
   IF jsonb_array_length(p_payload->'lines') NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Invalid line count' USING ERRCODE='22023'; END IF;
   IF chief_edit THEN
    IF target.estado='aprobada' THEN
     SELECT * INTO order_row FROM administracion.documentos WHERE (tenant_id,empresa_id,id)=(tenant,p_company,target.orden_compra_id) FOR UPDATE;
     IF order_row.cerrado OR EXISTS(SELECT 1 FROM administracion.documentos child WHERE child.documento_origen_id=order_row.id) THEN RAISE EXCEPTION 'Purchase has downstream document' USING ERRCODE='55000'; END IF;
     IF target.orden_version_sincronizada IS NULL OR order_row.version<>target.orden_version_sincronizada THEN RAISE EXCEPTION 'Order changed outside suggestion' USING ERRCODE='40001'; END IF;
    END IF;
   END IF;
   IF chief_edit THEN
    DELETE FROM administracion.detalles_sugerencia_compra d WHERE d.tenant_id=tenant AND d.empresa_id=p_company AND d.sugerencia_id=target.id
     AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p_payload->'lines') x WHERE x->>'product_id'=d.producto_id::text);
   END IF;
   FOR line IN SELECT * FROM jsonb_array_elements(p_payload->'lines') LOOP
    IF COALESCE(line->>'quantity','') !~ '^[0-9]+([.][0-9]{1,6})?$' OR EXISTS(SELECT 1 FROM jsonb_object_keys(line) k WHERE k NOT IN ('product_id','quantity')) THEN
     RAISE EXCEPTION 'Invalid final quantity' USING ERRCODE='22023'; END IF;
    UPDATE administracion.detalles_sugerencia_compra SET cantidad_final=(line->>'quantity')::numeric,version=version+1
     WHERE tenant_id=tenant AND empresa_id=p_company AND sugerencia_id=target.id AND producto_id=(line->>'product_id')::uuid;
    IF NOT FOUND THEN
     IF NOT chief_edit THEN RAISE EXCEPTION 'Suggestion product mismatch' USING ERRCODE='23503'; END IF;
     SELECT * INTO product FROM catalogo.productos p WHERE p.tenant_id=tenant AND p.id=(line->>'product_id')::uuid AND p.estado='ACTIVE' FOR SHARE;
     IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM catalogo.producto_proveedores x WHERE x.tenant_id=tenant AND x.producto_id=product.id AND x.tercero_id=target.proveedor_id) THEN RAISE EXCEPTION 'Product not associated with supplier' USING ERRCODE='22023'; END IF;
     cost:=CASE WHEN product.atributos->>'cost_price' ~ '^[0-9]+([.][0-9]{1,6})?$' THEN (product.atributos->>'cost_price')::numeric ELSE NULL END;
     currency:=CASE WHEN product.atributos->>'pricing_currency' IN ('VES','USD','EUR') THEN product.atributos->>'pricing_currency' ELSE NULL END;
     SELECT COALESCE(max(posicion),0)+1 INTO pos FROM administracion.detalles_sugerencia_compra WHERE sugerencia_id=target.id;
     INSERT INTO administracion.detalles_sugerencia_compra(tenant_id,empresa_id,sucursal_id,sugerencia_id,posicion,producto_id,producto_version,cantidad_final,costo_unitario,moneda)
      VALUES(tenant,p_company,target.nodo_id,target.id,pos,product.id,product.version,(line->>'quantity')::numeric,cost,currency);
    END IF;
   END LOOP;
   IF chief_edit AND target.estado='aprobada' THEN
    source_currency:=CASE WHEN left(COALESCE(order_row.cambio_fuente,''),12)='BCV USD/VES=' THEN 'USD' ELSE order_row.moneda END;
    conversion_rate:=CASE WHEN left(COALESCE(order_row.cambio_fuente,''),12)='BCV USD/VES=' THEN substring(order_row.cambio_fuente from '^BCV USD/VES=([0-9]+([.][0-9]+)?)')::numeric ELSE 1 END;
    IF conversion_rate IS NULL OR conversion_rate<=0 OR EXISTS(SELECT 1 FROM administracion.detalles_sugerencia_compra WHERE sugerencia_id=target.id AND (costo_unitario IS NULL OR moneda IS DISTINCT FROM source_currency)) THEN RAISE EXCEPTION 'One known currency required' USING ERRCODE='22023'; END IF;
    SELECT jsonb_build_object('fecha',order_row.fecha,'numero',order_row.numero,'serie',order_row.serie,'proveedor_id',target.proveedor_id,'origen_id',target.solicitud_compra_id,'moneda',order_row.moneda,'tipo_cambio',order_row.tipo_cambio::text,'cambio_fecha',order_row.cambio_fecha,'cambio_fuente',order_row.cambio_fuente,
     'lineas',jsonb_agg(jsonb_build_object('descripcion',p.nombre,'cantidad',d.cantidad_final::text,'precio_unitario',CASE WHEN source_currency='USD' AND order_row.moneda='VES' THEN round(d.costo_unitario*conversion_rate,2)::text ELSE d.costo_unitario::text END) ORDER BY d.posicion)) INTO document
     FROM administracion.detalles_sugerencia_compra d JOIN catalogo.productos p ON (p.tenant_id,p.id)=(d.tenant_id,d.producto_id) WHERE d.sugerencia_id=target.id;
    PERFORM set_config('app.current_operation','administracion.documento.orden_compra.actualizar',true);
    PERFORM administracion.purchase_write(p_company,'orden_compra',order_row.id,order_row.version,p_key,document);
    UPDATE administracion.detalles_documento l SET producto_id=d.producto_id,sucursal_id=target.nodo_id,version=l.version+1
     FROM (SELECT d.producto_id,row_number() OVER(ORDER BY d.posicion)::integer AS posicion FROM administracion.detalles_sugerencia_compra d WHERE d.sugerencia_id=target.id) d
     WHERE l.posicion=d.posicion AND l.documento_id=order_row.id AND l.tenant_id=tenant AND l.empresa_id=p_company;
    PERFORM set_config('app.current_operation',operation,true);
   END IF;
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
   SELECT d.moneda INTO source_currency FROM administracion.detalles_sugerencia_compra d WHERE d.sugerencia_id=target.id LIMIT 1;
   SELECT c.base_currency_code INTO base_currency FROM organizacion.companies c WHERE c.tenant_id=tenant AND c.id=p_company;
   currency:=source_currency; conversion_rate:=1; conversion_date:=target.fecha; conversion_source:='same-currency';
   IF source_currency IS DISTINCT FROM base_currency THEN
    IF source_currency<>'USD' OR base_currency<>'VES' THEN RAISE EXCEPTION 'Only USD can be converted to the VES company base currency using BCV' USING ERRCODE='22023'; END IF;
    stored_rate:=catalogo.tasa_cambio_actual('USD','VES');
    conversion_rate:=COALESCE(NULLIF(p_payload->>'tipo_cambio','')::numeric,NULLIF(stored_rate->>'rate','')::numeric);
    conversion_date:=COALESCE(NULLIF(p_payload->>'cambio_fecha','')::date,NULLIF(stored_rate->>'effectiveDate','')::date);
    conversion_source:=COALESCE(NULLIF(btrim(p_payload->>'cambio_fuente'),''),stored_rate->>'source');
    IF conversion_rate IS NULL OR conversion_rate<=0 OR conversion_date IS NULL OR conversion_source IS NULL THEN RAISE EXCEPTION 'Current BCV USD/VES rate is unavailable' USING ERRCODE='22023'; END IF;
    conversion_source:='BCV USD/VES='||conversion_rate::text||'; '||left(conversion_source,60);
   END IF;
   SELECT jsonb_build_object('fecha',target.fecha,'proveedor_id',target.proveedor_id,'moneda',currency,
    'tipo_cambio',conversion_rate::text,
    'cambio_fecha',conversion_date::text,
    'cambio_fuente',conversion_source,
    'lineas',jsonb_agg(jsonb_build_object('descripcion',p.nombre,'cantidad',d.cantidad_final::text,'precio_unitario',CASE WHEN source_currency='USD' AND currency='VES' THEN round(d.costo_unitario*conversion_rate,2)::text ELSE d.costo_unitario::text END) ORDER BY d.posicion)) INTO document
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
 IF p_action='create' AND target.origen_tipo='jefe_compras' AND target.generada_por='manual' THEN
  PERFORM set_config('app.current_operation','administration.purchase.suggestion.approve',true);
  PERFORM administracion.sugerencia_compra_comando(p_company,'approve',target.id,target.version,'auto.'||target.id::text,'{}'::jsonb);
  PERFORM set_config('app.current_operation',operation,true);
 END IF;
 result:=administracion.sugerencias_compra_leer(p_company,target.id)||jsonb_build_object('replayed',false);
 INSERT INTO plataforma.idempotency_keys(idempotency_key,actor_user_id,operation,resource_id,request_fingerprint,request_tenant_id,response_payload)
  VALUES(cache_key,actor,operation,target.id,fingerprint,tenant,result);
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
  VALUES(tenant,actor,'2.2.1-administration','sugerencia_compra',target.id,operation,correlation,jsonb_build_object('empresa_id',p_company,'resultado','succeeded'));
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION administracion.sugerencia_compra_comando_v120(uuid,text,uuid,bigint,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.sugerencia_compra_comando_v120(uuid,text,uuid,bigint,text,jsonb) TO mastererp_app;

-- TEMP: supplier profile on approve no longer requires purchases.write.
-- Ensure an active supplier selected for a purchase suggestion is available in that company.
-- The profile is created in the same transaction as approval and rolls back on failure.
CREATE OR REPLACE FUNCTION administracion.sugerencia_compra_comando(
 p_company uuid,p_action text,p_id uuid,p_version bigint,p_key text,p_payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,catalogo,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); supplier uuid;
BEGIN
 IF p_action='approve'
 THEN
  SELECT s.proveedor_id INTO supplier
   FROM administracion.sugerencias_compra s
   JOIN catalogo.proveedores_catalogo c ON (c.tenant_id,c.tercero_id)=(s.tenant_id,s.proveedor_id)
   WHERE s.tenant_id=tenant AND s.empresa_id=p_company AND s.id=p_id AND c.estado='ACTIVE'
;
  IF supplier IS NOT NULL THEN
   INSERT INTO catalogo.roles_tercero(tenant_id,tercero_id,rol)
    VALUES(tenant,supplier,'proveedor') ON CONFLICT DO NOTHING;
   INSERT INTO administracion.perfiles_tercero(tenant_id,empresa_id,tercero_id,rol)
    VALUES(tenant,p_company,supplier,'proveedor') ON CONFLICT(tenant_id,empresa_id,tercero_id,rol) DO NOTHING;
  END IF;
 END IF;
 IF p_action='update' THEN
  PERFORM administracion.sugerencias_compra_leer(p_company,p_id);
 END IF;
 RETURN administracion.sugerencia_compra_comando_v120(p_company,p_action,p_id,p_version,p_key,p_payload);
END $$;
REVOKE ALL ON FUNCTION administracion.sugerencia_compra_comando(uuid,text,uuid,bigint,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.sugerencia_compra_comando(uuid,text,uuid,bigint,text,jsonb) TO mastererp_app;
