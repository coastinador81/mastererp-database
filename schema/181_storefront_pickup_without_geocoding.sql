-- Keep the shared order, stock and payment logic for pickup without geocoding.
DO $transition$
DECLARE
 checkout regprocedure:='ventas_digitales.checkout_crear(text,text,text,jsonb,jsonb,text,jsonb,character varying,uuid)'::regprocedure;
 pickup regprocedure:='ventas_digitales.checkout_pickup_crear(text,text,text,jsonb,uuid,jsonb,character varying,uuid)'::regprocedure;
 definition text;
 delivery_validation text:=$old$OR jsonb_typeof(p_entrega)<>'object' OR length(COALESCE(btrim(p_entrega->>'address'),'')) NOT BETWEEN 5 AND 500
 OR jsonb_typeof(p_entrega->'latitude') IS DISTINCT FROM 'number' OR (p_entrega->>'latitude')::numeric NOT BETWEEN -90 AND 90
 OR jsonb_typeof(p_entrega->'longitude') IS DISTINCT FROM 'number' OR (p_entrega->>'longitude')::numeric NOT BETWEEN -180 AND 180
 OR p_metodo_entrega<>'realtime'$old$;
 pickup_location_filter text:=$old$
  AND length(btrim(COALESCE(node.ubicacion->>'address',''))) BETWEEN 5 AND 500
  AND CASE WHEN COALESCE(node.ubicacion->>'latitude','') ~ '^-?[0-9]{1,3}([.][0-9]{1,10})?$'
    THEN (node.ubicacion->>'latitude')::numeric END BETWEEN -90 AND 90
  AND CASE WHEN COALESCE(node.ubicacion->>'longitude','') ~ '^-?[0-9]{1,3}([.][0-9]{1,10})?$'
    THEN (node.ubicacion->>'longitude')::numeric END BETWEEN -180 AND 180$old$;
 legacy_call text:=$old$legacy_delivery:=jsonb_build_object(
  'address',selection.ubicacion->>'address',
  'latitude',(selection.ubicacion->>'latitude')::numeric,
  'longitude',(selection.ubicacion->>'longitude')::numeric,
  'label','Punto de retiro');
 response:=ventas_digitales.checkout_crear(
  p_issuer,p_subject,p_dominio,p_items,legacy_delivery,'realtime',p_pago,
  p_idempotency_key,p_nodo);$old$;
BEGIN
 definition:=pg_get_functiondef(checkout);
 IF position('Pickup selection required' IN definition)=0 THEN
  IF position(delivery_validation IN definition)=0 OR position('fingerprint:=encode(' IN definition)=0
   OR position('node.tarifa_entrega,jsonb_build_object' IN definition)=0
   OR position($old$payment_snapshot,'immediate',p_metodo_entrega,$old$ IN definition)=0
  THEN RAISE EXCEPTION 'Unexpected shared checkout definition';END IF;
  definition:=replace(definition,delivery_validation,$new$OR jsonb_typeof(p_entrega) IS DISTINCT FROM 'object'
 OR p_metodo_entrega IS NULL OR p_metodo_entrega NOT IN ('realtime','pickup')
 OR (p_metodo_entrega='realtime' AND (
    length(COALESCE(btrim(p_entrega->>'address'),'')) NOT BETWEEN 5 AND 500
 OR jsonb_typeof(p_entrega->'latitude') IS DISTINCT FROM 'number' OR (p_entrega->>'latitude')::numeric NOT BETWEEN -90 AND 90
 OR jsonb_typeof(p_entrega->'longitude') IS DISTINCT FROM 'number' OR (p_entrega->>'longitude')::numeric NOT BETWEEN -180 AND 180))
 OR (p_metodo_entrega='pickup' AND (p_entrega->>'methodId' IS NULL OR p_entrega->>'kind' IS DISTINCT FROM 'PICKUP'))$new$);
  definition:=replace(definition,'fingerprint:=encode(',$new$IF p_metodo_entrega='pickup' THEN
  IF NOT EXISTS (
   SELECT 1 FROM ventas_digitales.tienda_metodos_entrega selected
   JOIN transporte.metodos_entrega m ON (m.tenant_id,m.empresa_id,m.id)=
    (selected.tenant_id,selected.empresa_id,selected.metodo_id)
   WHERE (selected.tenant_id,selected.empresa_id,selected.tienda_id,selected.nodo_id)=
    (tenant,store.empresa_id,store.id,node.id)
    AND selected.metodo_id::text=p_entrega->>'methodId' AND selected.habilitado
    AND m.activo AND m.tipo='PICKUP'
  ) THEN RAISE EXCEPTION 'Pickup selection required' USING ERRCODE='23514';END IF;
 END IF;
 fingerprint:=encode($new$);
  definition:=replace(definition,'node.tarifa_entrega,jsonb_build_object',
   $new$CASE WHEN p_metodo_entrega='pickup' THEN 0 ELSE node.tarifa_entrega END,jsonb_build_object$new$);
  definition:=replace(definition,$old$payment_snapshot,'immediate',p_metodo_entrega,$old$,
   $new$payment_snapshot,'immediate',CASE WHEN p_metodo_entrega='pickup' THEN 'realtime' ELSE p_metodo_entrega END,$new$);
  definition:=replace(definition,'INSERT INTO operaciones.pedido_lineas(',$new$IF p_metodo_entrega='pickup' THEN
  UPDATE operaciones.pedidos p SET
   metodo_entrega_id=m.id,
   metodo_entrega_snapshot=jsonb_build_object('id',m.id,'type','PICKUP','name',m.nombre,
    'node_id',node.id,'pickup_location',node.ubicacion,'configuration',m.configuracion||selected.configuracion),
   entrega_snapshot=jsonb_build_object('kind','PICKUP','methodId',m.id,'methodName',m.nombre,
    'nodeId',node.id,'pickupLocation',node.ubicacion)
  FROM ventas_digitales.tienda_metodos_entrega selected
  JOIN transporte.metodos_entrega m ON (m.tenant_id,m.empresa_id,m.id)=
   (selected.tenant_id,selected.empresa_id,selected.metodo_id)
  WHERE (p.tenant_id,p.empresa_id,p.id)=(tenant,store.empresa_id,order_id)
    AND (selected.tenant_id,selected.empresa_id,selected.tienda_id,selected.nodo_id)=
     (tenant,store.empresa_id,store.id,node.id)
    AND selected.metodo_id::text=p_entrega->>'methodId' AND selected.habilitado
    AND m.activo AND m.tipo='PICKUP';
  IF NOT FOUND THEN RAISE EXCEPTION 'Pickup selection required' USING ERRCODE='23514';END IF;
 END IF;
 INSERT INTO operaciones.pedido_lineas($new$);
  EXECUTE definition;
 END IF;

 definition:=pg_get_functiondef(pickup);
 IF position('pickup_without_geocoding' IN definition)>0 THEN RETURN;END IF;
 IF position(pickup_location_filter IN definition)=0 OR position(legacy_call IN definition)=0
 THEN RAISE EXCEPTION 'Unexpected pickup checkout definition';END IF;
 definition:=replace(definition,pickup_location_filter,'');
 definition:=replace(definition,legacy_call,$new$-- pickup_without_geocoding
 -- Keep the previous fingerprint when the older pickup request was valid.
 IF length(btrim(COALESCE(selection.ubicacion->>'address',''))) BETWEEN 5 AND 500
  AND (CASE WHEN COALESCE(selection.ubicacion->>'latitude','') ~ '^-?[0-9]{1,3}([.][0-9]{1,10})?$'
    THEN (selection.ubicacion->>'latitude')::numeric END) BETWEEN -90 AND 90
  AND (CASE WHEN COALESCE(selection.ubicacion->>'longitude','') ~ '^-?[0-9]{1,3}([.][0-9]{1,10})?$'
    THEN (selection.ubicacion->>'longitude')::numeric END) BETWEEN -180 AND 180 THEN
  legacy_delivery:=jsonb_build_object(
   'address',selection.ubicacion->>'address',
   'latitude',(selection.ubicacion->>'latitude')::numeric,
   'longitude',(selection.ubicacion->>'longitude')::numeric,
   'label','Punto de retiro');
  response:=ventas_digitales.checkout_crear(
   p_issuer,p_subject,p_dominio,p_items,legacy_delivery,'realtime',p_pago,
   p_idempotency_key,p_nodo);
 ELSE
  response:=ventas_digitales.checkout_crear(
   p_issuer,p_subject,p_dominio,p_items,
   jsonb_build_object('kind','PICKUP','methodId',selection.id),
   'pickup',p_pago,p_idempotency_key,p_nodo);
 END IF;$new$);
 EXECUTE definition;
END $transition$;
