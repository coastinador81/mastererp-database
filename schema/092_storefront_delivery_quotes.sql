-- Único calculador de tarifas. Los consumidores resuelven método/distancia y
-- delegan aquí; ninguna API o interfaz debe volver a implementar la fórmula.
CREATE OR REPLACE FUNCTION transporte.tarifa_entrega_calcular(
 p_regla jsonb,p_subtotal numeric,p_distancia_km numeric)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE kind text; currency text; fee numeric:=0; value text;
 base_fee numeric:=0; percentage numeric:=0; included_km numeric:=0; per_extra_km numeric:=0;
 minimum_fee numeric; maximum_fee numeric; maximum_km numeric; free_from numeric;
BEGIN
 IF jsonb_typeof(p_regla)<>'object' OR p_subtotal<0 OR COALESCE(p_distancia_km,0)<0 THEN
  RAISE EXCEPTION 'Invalid delivery pricing input' USING ERRCODE='22023'; END IF;
 kind:=COALESCE(p_regla->>'kind','FREE'); currency:=upper(COALESCE(p_regla->>'currency','USD'));
 IF kind NOT IN ('FREE','FIXED','PERCENTAGE','DISTANCE','MIXED') OR currency !~ '^[A-Z]{3}$' THEN
  RAISE EXCEPTION 'Invalid delivery pricing rule' USING ERRCODE='22023'; END IF;
 FOREACH value IN ARRAY ARRAY[p_regla->>'base_fee',p_regla->>'percentage',p_regla->>'included_km',
  p_regla->>'per_extra_km',p_regla->>'minimum_fee',p_regla->>'maximum_fee',
  p_regla->>'maximum_km',p_regla->>'free_from'] LOOP
  IF value IS NOT NULL AND (value !~ '^[0-9]+(\.[0-9]+)?$' OR value::numeric<0) THEN
   RAISE EXCEPTION 'Invalid delivery pricing amount' USING ERRCODE='22023'; END IF;
 END LOOP;
 base_fee:=COALESCE((p_regla->>'base_fee')::numeric,0);
 percentage:=COALESCE((p_regla->>'percentage')::numeric,0);
 included_km:=COALESCE((p_regla->>'included_km')::numeric,0);
 per_extra_km:=COALESCE((p_regla->>'per_extra_km')::numeric,0);
 minimum_fee:=(p_regla->>'minimum_fee')::numeric; maximum_fee:=(p_regla->>'maximum_fee')::numeric;
 maximum_km:=(p_regla->>'maximum_km')::numeric; free_from:=(p_regla->>'free_from')::numeric;
 IF minimum_fee IS NOT NULL AND maximum_fee IS NOT NULL AND minimum_fee>maximum_fee THEN
  RAISE EXCEPTION 'Minimum fee exceeds maximum fee' USING ERRCODE='22023'; END IF;
 IF maximum_km IS NOT NULL AND p_distancia_km>maximum_km THEN
  RETURN jsonb_build_object('eligible',false,'reason','OUTSIDE_MAXIMUM_DISTANCE',
   'currency',currency,'distance_km',p_distancia_km,'maximum_km',maximum_km); END IF;
 IF (free_from IS NOT NULL AND p_subtotal>=free_from) OR kind='FREE' THEN fee:=0;
 ELSE
  fee:=base_fee;
  IF kind IN ('PERCENTAGE','MIXED') THEN fee:=fee+p_subtotal*percentage/100; END IF;
  IF kind IN ('DISTANCE','MIXED') THEN fee:=fee+greatest(0,p_distancia_km-included_km)*per_extra_km; END IF;
  IF minimum_fee IS NOT NULL THEN fee:=greatest(fee,minimum_fee); END IF;
  IF maximum_fee IS NOT NULL THEN fee:=least(fee,maximum_fee); END IF;
 END IF;
 RETURN jsonb_build_object('eligible',true,'currency',currency,'distance_km',p_distancia_km,
  'subtotal',round(p_subtotal,2),'fee',round(fee,2));
END $$;

REVOKE ALL ON FUNCTION transporte.tarifa_entrega_calcular(jsonb,numeric,numeric) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION transporte.tarifa_entrega_calcular(jsonb,numeric,numeric) TO mastererp_app;

-- Cotización canónica para Storefront. Checkout vuelve a calcularla dentro de
-- la misma transacción que crea el pedido.
CREATE OR REPLACE FUNCTION ventas_digitales.metodo_entrega_cotizar(
 p_dominio text,p_nodo uuid,p_metodo uuid,p_subtotal numeric,p_destino jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,transporte,operaciones,plataforma,pg_temp AS $$
DECLARE
 tenant uuid:=plataforma.current_app_tenant_id(); selected record; rule jsonb;
 kind text; currency text; distance_km numeric; fee numeric:=0;
 calculation jsonb;
 lat1 double precision;lon1 double precision;lat2 double precision;lon2 double precision;
BEGIN
 IF p_dominio IS NULL OR p_nodo IS NULL OR p_metodo IS NULL OR p_subtotal<0
  OR jsonb_typeof(COALESCE(p_destino,'{}'))<>'object' THEN
  RAISE EXCEPTION 'Invalid delivery quote' USING ERRCODE='22023'; END IF;
 SELECT method.id,method.tipo,method.nombre,method.descripcion,
  method.configuracion||publication.configuracion configuration,node.ubicacion,
  upper(COALESCE(NULLIF(store.configuracion->>'currency',''),'USD')) store_currency
 INTO selected
 FROM ventas_digitales.tiendas store
 JOIN ventas_digitales.tienda_metodos_entrega publication
  ON (publication.tenant_id,publication.empresa_id,publication.tienda_id)=
     (store.tenant_id,store.empresa_id,store.id)
 JOIN transporte.metodos_entrega method
  ON (method.tenant_id,method.empresa_id,method.id)=
     (publication.tenant_id,publication.empresa_id,publication.metodo_id)
 JOIN operaciones.nodos node
  ON (node.tenant_id,node.empresa_id,node.id)=
     (publication.tenant_id,publication.empresa_id,publication.nodo_id)
 WHERE store.tenant_id=tenant AND lower(store.dominio)=lower(p_dominio)
  AND store.estado='ACTIVE' AND publication.nodo_id=p_nodo
  AND publication.metodo_id=p_metodo AND publication.habilitado
  AND method.activo AND node.estado='ACTIVE' AND node.acepta_pedidos;
 IF NOT FOUND THEN
  RAISE EXCEPTION 'Delivery method unavailable' USING ERRCODE='23514'; END IF;

 rule:=COALESCE(selected.configuration->'pricing_rules'->0,'{"kind":"FREE","currency":"USD"}'::jsonb);
 kind:=COALESCE(rule->>'kind','FREE');currency:=upper(COALESCE(rule->>'currency','USD'));
 IF kind NOT IN ('FREE','FIXED','PERCENTAGE','DISTANCE','MIXED') OR currency !~ '^[A-Z]{3}$' THEN
  RAISE EXCEPTION 'Invalid delivery pricing rule' USING ERRCODE='23514'; END IF;
 IF selected.tipo<>'PICKUP' THEN
  IF jsonb_typeof(p_destino->'latitude')<>'number' OR jsonb_typeof(p_destino->'longitude')<>'number'
   OR jsonb_typeof(selected.ubicacion->'latitude')<>'number' OR jsonb_typeof(selected.ubicacion->'longitude')<>'number' THEN
   RAISE EXCEPTION 'Geocoded delivery locations are required' USING ERRCODE='22023'; END IF;
  lat1:=radians((selected.ubicacion->>'latitude')::double precision);
  lon1:=radians((selected.ubicacion->>'longitude')::double precision);
  lat2:=radians((p_destino->>'latitude')::double precision);
  lon2:=radians((p_destino->>'longitude')::double precision);
  distance_km:=round((6371*2*asin(sqrt(power(sin((lat2-lat1)/2),2)+cos(lat1)*cos(lat2)*power(sin((lon2-lon1)/2),2))))::numeric,3);
 END IF;
 calculation:=transporte.tarifa_entrega_calcular(
  CASE WHEN selected.tipo='PICKUP' THEN jsonb_build_object(
   'kind','FREE','currency',selected.store_currency) ELSE rule END,
  p_subtotal,COALESCE(distance_km,0));
 RETURN calculation||jsonb_build_object('method_id',selected.id,'method_type',selected.tipo,
  'method_name',selected.nombre,'rule',rule);
END $$;

REVOKE ALL ON FUNCTION ventas_digitales.metodo_entrega_cotizar(text,uuid,uuid,numeric,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ventas_digitales.metodo_entrega_cotizar(text,uuid,uuid,numeric,jsonb) TO mastererp_app;

CREATE OR REPLACE FUNCTION ventas_digitales.checkout_metodo_entrega_crear(
 p_issuer text,p_subject text,p_dominio text,p_items jsonb,p_entrega jsonb,p_metodo uuid,
 p_pago jsonb,p_idempotency_key varchar,p_nodo uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,transporte,operaciones,organizacion,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); selected record;
 legacy_delivery jsonb; response jsonb; order_id uuid; quote jsonb; order_row operaciones.pedidos%ROWTYPE;
BEGIN
 SELECT store.empresa_id,method.id,method.tipo,method.nombre,method.descripcion,
  publication.nodo_id,branch.name node_name,node.ubicacion,
  method.configuracion||publication.configuracion configuration
 INTO selected
 FROM ventas_digitales.tiendas store
 JOIN ventas_digitales.tienda_metodos_entrega publication
  ON (publication.tenant_id,publication.empresa_id,publication.tienda_id)=(store.tenant_id,store.empresa_id,store.id)
 JOIN transporte.metodos_entrega method
  ON (method.tenant_id,method.empresa_id,method.id)=(publication.tenant_id,publication.empresa_id,publication.metodo_id)
 JOIN operaciones.nodos node
  ON (node.tenant_id,node.empresa_id,node.id)=(publication.tenant_id,publication.empresa_id,publication.nodo_id)
 JOIN organizacion.branches branch
  ON (branch.tenant_id,branch.company_id,branch.id)=(node.tenant_id,node.empresa_id,node.id)
 WHERE store.tenant_id=tenant AND lower(store.dominio)=lower(p_dominio) AND store.estado='ACTIVE'
  AND publication.metodo_id=p_metodo AND publication.nodo_id=p_nodo AND publication.habilitado
  AND method.activo AND node.estado='ACTIVE' AND node.acepta_pedidos;
 IF NOT FOUND THEN RAISE EXCEPTION 'Delivery method unavailable' USING ERRCODE='23514'; END IF;
 legacy_delivery:=CASE WHEN selected.tipo='PICKUP' THEN jsonb_build_object(
  'address',selected.ubicacion->>'address','latitude',selected.ubicacion->'latitude',
  'longitude',selected.ubicacion->'longitude','label','Punto de retiro') ELSE p_entrega END;
 response:=ventas_digitales.checkout_crear(p_issuer,p_subject,p_dominio,p_items,legacy_delivery,
  'realtime',p_pago,p_idempotency_key,p_nodo);
 order_id:=(response->>'id')::uuid;
 SELECT * INTO order_row FROM operaciones.pedidos
  WHERE tenant_id=tenant AND empresa_id=selected.empresa_id AND id=order_id FOR UPDATE;
 quote:=ventas_digitales.metodo_entrega_cotizar(p_dominio,p_nodo,p_metodo,order_row.subtotal,p_entrega);
 IF COALESCE((quote->>'eligible')::boolean,false) IS NOT TRUE THEN
  RAISE EXCEPTION 'Delivery address outside coverage' USING ERRCODE='23514'; END IF;
 IF quote->>'currency'<>order_row.moneda::text THEN
  RAISE EXCEPTION 'Delivery quote currency mismatch' USING ERRCODE='23514'; END IF;
 UPDATE operaciones.pedidos SET metodo_entrega_id=selected.id,
  metodo_entrega_snapshot=jsonb_build_object('id',selected.id,'type',selected.tipo,'name',selected.nombre,
   'description',selected.descripcion,'node_id',selected.nodo_id,'node_name',selected.node_name,
   'configuration',selected.configuration,'quote',quote),
  entrega_snapshot=CASE WHEN selected.tipo='PICKUP' THEN jsonb_build_object(
   'kind','PICKUP','methodId',selected.id,'methodName',selected.nombre,'nodeId',selected.nodo_id,
   'nodeName',selected.node_name,'pickupLocation',selected.ubicacion) ELSE p_entrega END,
  tarifa_entrega=(quote->>'fee')::numeric,actualizado_en=transaction_timestamp()
 WHERE tenant_id=tenant AND empresa_id=selected.empresa_id AND id=order_id;
 SELECT response||jsonb_build_object('delivery_fee',p.tarifa_entrega,'total',p.total,
  'delivery_method',p.metodo_entrega_snapshot) INTO response FROM operaciones.pedidos p WHERE p.id=order_id;
 UPDATE plataforma.idempotency_keys SET response_payload=response
 WHERE idempotency_key=p_idempotency_key AND request_tenant_id=tenant
  AND operation='digital_sales.storefront.checkout';
 RETURN response;
END $$;

REVOKE ALL ON FUNCTION ventas_digitales.checkout_metodo_entrega_crear(text,text,text,jsonb,jsonb,uuid,jsonb,varchar,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ventas_digitales.checkout_metodo_entrega_crear(text,text,text,jsonb,jsonb,uuid,jsonb,varchar,uuid) TO mastererp_app;

-- Solo OWN_DELIVERY participa en la operación interna de rutas. Los pedidos
-- legacy sin snapshot conservan compatibilidad hasta ser migrados.
CREATE OR REPLACE FUNCTION operaciones.bloquear_metodo_no_propio_en_ruta()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,pg_temp AS $$
DECLARE method_type text;
BEGIN
 SELECT p.metodo_entrega_snapshot->>'type' INTO method_type
 FROM operaciones.pedidos p
 WHERE (p.tenant_id,p.empresa_id,p.id)=(NEW.tenant_id,NEW.empresa_id,NEW.pedido_id);
 IF method_type IN ('PICKUP','EXTERNAL_CARRIER') THEN
  RAISE EXCEPTION 'Delivery method cannot be assigned to an internal route' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS ruta_paradas_bloquear_pickup ON operaciones.ruta_paradas;
DROP TRIGGER IF EXISTS ruta_paradas_bloquear_metodo_no_propio ON operaciones.ruta_paradas;
CREATE TRIGGER ruta_paradas_bloquear_pickup BEFORE INSERT OR UPDATE OF pedido_id
 ON operaciones.ruta_paradas FOR EACH ROW EXECUTE FUNCTION operaciones.bloquear_metodo_no_propio_en_ruta();
REVOKE ALL ON FUNCTION operaciones.bloquear_metodo_no_propio_en_ruta() FROM PUBLIC;

CREATE OR REPLACE FUNCTION operaciones.bloquear_metodo_no_propio_en_reparto()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,operaciones,pg_temp AS $$
BEGIN
 IF NEW.estado='OUT_FOR_DELIVERY' AND OLD.estado IS DISTINCT FROM NEW.estado
  AND NEW.metodo_entrega_snapshot->>'type' IN ('PICKUP','EXTERNAL_CARRIER') THEN
  RAISE EXCEPTION 'Delivery method cannot enter internal delivery' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS pedidos_bloquear_pickup_en_reparto ON operaciones.pedidos;
DROP TRIGGER IF EXISTS pedidos_bloquear_metodo_no_propio_en_reparto ON operaciones.pedidos;
CREATE TRIGGER pedidos_bloquear_pickup_en_reparto BEFORE UPDATE OF estado
 ON operaciones.pedidos FOR EACH ROW EXECUTE FUNCTION operaciones.bloquear_metodo_no_propio_en_reparto();
REVOKE ALL ON FUNCTION operaciones.bloquear_metodo_no_propio_en_reparto() FROM PUBLIC;

-- Compatibilidad: Pickup usa el mismo comando canónico, sin lógica paralela.
CREATE OR REPLACE FUNCTION ventas_digitales.checkout_pickup_crear(
 p_issuer text,p_subject text,p_dominio text,p_items jsonb,p_metodo uuid,
 p_pago jsonb,p_idempotency_key varchar,p_nodo uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,pg_temp AS $$
 SELECT ventas_digitales.checkout_metodo_entrega_crear(
  p_issuer,p_subject,p_dominio,p_items,'{}'::jsonb,p_metodo,p_pago,p_idempotency_key,p_nodo)
$$;
