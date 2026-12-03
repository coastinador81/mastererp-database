-- Solo las reglas que usan distancia requieren coordenadas del nodo/destino.
-- FIXED/PERCENTAGE/FREE conservan el mismo calculador y no inventan distancia.
CREATE OR REPLACE FUNCTION ventas_digitales.metodo_entrega_cotizar(
 p_dominio text,p_nodo uuid,p_metodo uuid,p_subtotal numeric,p_destino jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,transporte,operaciones,plataforma,pg_temp AS $$
DECLARE
 tenant uuid:=plataforma.current_app_tenant_id(); selected record; rule jsonb;
 kind text; currency text; distance_km numeric:=0; calculation jsonb;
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
 IF kind IN ('DISTANCE','MIXED') THEN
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
  p_subtotal,distance_km);
 RETURN calculation||jsonb_build_object('method_id',selected.id,'method_type',selected.tipo,
  'method_name',selected.nombre,'rule',rule);
END $$;

REVOKE ALL ON FUNCTION ventas_digitales.metodo_entrega_cotizar(text,uuid,uuid,numeric,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ventas_digitales.metodo_entrega_cotizar(text,uuid,uuid,numeric,jsonb) TO mastererp_app;
