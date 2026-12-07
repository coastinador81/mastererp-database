-- Cotiza en la moneda comercial de la tienda y conserva la regla original.
CREATE OR REPLACE FUNCTION ventas_digitales.metodo_entrega_cotizar(
 p_dominio text,p_nodo uuid,p_metodo uuid,p_subtotal numeric,p_destino jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,transporte,operaciones,plataforma,pg_temp AS $$
DECLARE
 tenant uuid:=plataforma.current_app_tenant_id(); selected record; rule jsonb;
 kind text; currency text; distance_km numeric:=0; calculation jsonb;
 exchange_rate numeric:=1;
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

 rule:=CASE WHEN selected.tipo='PICKUP' THEN
   jsonb_build_object('kind','FREE','currency',selected.store_currency)
  ELSE COALESCE(selected.configuration->'pricing_rules'->0,
   jsonb_build_object('kind','FREE','currency',selected.store_currency)) END;
 kind:=COALESCE(rule->>'kind','FREE');
 currency:=upper(COALESCE(rule->>'currency',selected.store_currency));
 rule:=jsonb_set(rule,'{currency}',to_jsonb(currency));
 IF kind NOT IN ('FREE','FIXED','PERCENTAGE','DISTANCE','MIXED') OR currency !~ '^[A-Z]{3}$' THEN
  RAISE EXCEPTION 'Invalid delivery pricing rule' USING ERRCODE='23514'; END IF;
 IF kind IN ('DISTANCE','MIXED') THEN
  IF jsonb_typeof(p_destino->'latitude') IS DISTINCT FROM 'number' OR jsonb_typeof(p_destino->'longitude') IS DISTINCT FROM 'number'
   OR jsonb_typeof(selected.ubicacion->'latitude') IS DISTINCT FROM 'number' OR jsonb_typeof(selected.ubicacion->'longitude') IS DISTINCT FROM 'number' THEN
   RAISE EXCEPTION 'Geocoded delivery locations are required' USING ERRCODE='22023'; END IF;
  lat1:=radians((selected.ubicacion->>'latitude')::double precision);
  lon1:=radians((selected.ubicacion->>'longitude')::double precision);
  lat2:=radians((p_destino->>'latitude')::double precision);
  lon2:=radians((p_destino->>'longitude')::double precision);
  distance_km:=round((6371*2*asin(sqrt(power(sin((lat2-lat1)/2),2)+cos(lat1)*cos(lat2)*power(sin((lon2-lon1)/2),2))))::numeric,3);
 END IF;
 -- El subtotal llega en la moneda comercial del pedido; umbrales y
 -- mínimos de la regla se evalúan en la moneda en que fueron configurados.
 IF kind<>'FREE' AND currency<>selected.store_currency THEN
  exchange_rate:=(catalogo.tasa_cambio_actual(selected.store_currency,currency)->>'rate')::numeric;
  IF exchange_rate IS NULL THEN
   exchange_rate:=1/NULLIF((catalogo.tasa_cambio_actual(currency,selected.store_currency)->>'rate')::numeric,0);
  END IF;
  IF exchange_rate IS NULL OR exchange_rate<=0 THEN
   RAISE EXCEPTION 'Delivery exchange rate unavailable' USING ERRCODE='23514';
  END IF;
 END IF;
 calculation:=transporte.tarifa_entrega_calcular(rule,p_subtotal*exchange_rate,distance_km);
 calculation:=jsonb_set(calculation,'{currency}',to_jsonb(selected.store_currency));
 IF calculation ? 'fee' THEN
  calculation:=calculation||jsonb_build_object(
   'fee',round((calculation->>'fee')::numeric/exchange_rate,2),
   'subtotal',round(p_subtotal,2));
 END IF;
 RETURN calculation||jsonb_build_object('method_id',selected.id,'method_type',selected.tipo,
  'method_name',selected.nombre,'rule',rule);
END $$;

REVOKE ALL ON FUNCTION ventas_digitales.metodo_entrega_cotizar(text,uuid,uuid,numeric,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ventas_digitales.metodo_entrega_cotizar(text,uuid,uuid,numeric,jsonb) TO mastererp_app;
