-- Restore the dedicated pickup checkout implementation. The implementation
-- validates and casts the node coordinates before calling the legacy checkout,
-- while the public delivery wrapper dispatches pickup here without recursion.
CREATE OR REPLACE FUNCTION ventas_digitales.checkout_pickup_crear(
 p_issuer text,p_subject text,p_dominio text,p_items jsonb,p_metodo uuid,
 p_pago jsonb,p_idempotency_key varchar,p_nodo uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,transporte,operaciones,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); selection record;
 delivery jsonb; legacy_delivery jsonb; response jsonb; order_id uuid;
BEGIN
 SELECT store.empresa_id,store.id tienda_id,m.id,m.tipo,m.nombre,m.descripcion,
  selected.nodo_id,branch.name node_name,node.ubicacion,m.configuracion,
  selected.configuracion selection_configuration
 INTO selection
 FROM ventas_digitales.tiendas store
 JOIN ventas_digitales.tienda_metodos_entrega selected
  ON (selected.tenant_id,selected.empresa_id,selected.tienda_id)=
     (store.tenant_id,store.empresa_id,store.id)
 JOIN transporte.metodos_entrega m
  ON (m.tenant_id,m.empresa_id,m.id)=
     (selected.tenant_id,selected.empresa_id,selected.metodo_id)
 JOIN operaciones.nodos node
  ON (node.tenant_id,node.empresa_id,node.id)=
     (selected.tenant_id,selected.empresa_id,selected.nodo_id)
 JOIN organizacion.branches branch
  ON (branch.tenant_id,branch.company_id,branch.id)=
     (node.tenant_id,node.empresa_id,node.id)
 WHERE store.tenant_id=tenant AND lower(store.dominio)=lower(p_dominio)
  AND store.estado='ACTIVE' AND selected.metodo_id=p_metodo
  AND selected.nodo_id=p_nodo AND selected.habilitado AND m.activo
  AND m.tipo='PICKUP' AND node.estado='ACTIVE' AND node.acepta_pedidos
  AND length(btrim(COALESCE(node.ubicacion->>'address',''))) BETWEEN 5 AND 500
  AND jsonb_typeof(node.ubicacion->'latitude')='number'
  AND (node.ubicacion->>'latitude')::numeric BETWEEN -90 AND 90
  AND jsonb_typeof(node.ubicacion->'longitude')='number'
  AND (node.ubicacion->>'longitude')::numeric BETWEEN -180 AND 180;
 IF NOT FOUND THEN
  RAISE EXCEPTION 'Pickup method is not available' USING ERRCODE='23514';
 END IF;

 delivery:=jsonb_build_object(
  'kind','PICKUP','methodId',selection.id,'methodName',selection.nombre,
  'nodeId',selection.nodo_id,'nodeName',selection.node_name,
  'pickupLocation',selection.ubicacion);
 legacy_delivery:=jsonb_build_object(
  'address',selection.ubicacion->>'address',
  'latitude',(selection.ubicacion->>'latitude')::numeric,
  'longitude',(selection.ubicacion->>'longitude')::numeric,
  'label','Punto de retiro');
 response:=ventas_digitales.checkout_crear(
  p_issuer,p_subject,p_dominio,p_items,legacy_delivery,'realtime',p_pago,
  p_idempotency_key,p_nodo);
 order_id:=(response->>'id')::uuid;

 UPDATE operaciones.pedidos SET
  metodo_entrega_id=selection.id,
  metodo_entrega_snapshot=jsonb_build_object(
   'id',selection.id,'type','PICKUP','name',selection.nombre,
   'description',selection.descripcion,'node_id',selection.nodo_id,
   'node_name',selection.node_name,'pickup_location',selection.ubicacion,
   'configuration',selection.configuracion||selection.selection_configuration),
  entrega_snapshot=delivery,tarifa_entrega=0,
  actualizado_en=transaction_timestamp()
 WHERE tenant_id=tenant AND empresa_id=selection.empresa_id AND id=order_id
  AND (metodo_entrega_id IS NULL OR metodo_entrega_id=selection.id);
 IF NOT FOUND THEN
  RAISE EXCEPTION 'Pickup checkout conflict' USING ERRCODE='40001';
 END IF;

 SELECT response||jsonb_build_object(
  'delivery_fee',p.tarifa_entrega,'total',p.total,
  'delivery_method',p.metodo_entrega_snapshot)
 INTO response FROM operaciones.pedidos p WHERE p.id=order_id;
 UPDATE plataforma.idempotency_keys SET response_payload=response
 WHERE idempotency_key=p_idempotency_key
  AND request_tenant_id=tenant
  AND operation='digital_sales.storefront.checkout';
 RETURN response;
END $$;

REVOKE ALL ON FUNCTION ventas_digitales.checkout_pickup_crear(
 text,text,text,jsonb,uuid,jsonb,varchar,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ventas_digitales.checkout_pickup_crear(
 text,text,text,jsonb,uuid,jsonb,varchar,uuid) TO mastererp_app;

DO $transition$
DECLARE definition text; signature regprocedure:=
 'ventas_digitales.checkout_metodo_entrega_crear(text,text,text,jsonb,jsonb,uuid,jsonb,character varying,uuid)'::regprocedure;
 old_fragment text:=$old$legacy_delivery:=CASE WHEN selected.tipo='PICKUP' THEN jsonb_build_object(
  'address',selected.ubicacion->>'address','latitude',selected.ubicacion->'latitude',
  'longitude',selected.ubicacion->'longitude','label','Punto de retiro') ELSE p_entrega END;$old$;
 new_fragment text:=$new$IF selected.tipo='PICKUP' THEN
  RETURN ventas_digitales.checkout_pickup_crear(
   p_issuer,p_subject,p_dominio,p_items,p_metodo,p_pago,p_idempotency_key,p_nodo);
 END IF;
 legacy_delivery:=p_entrega;$new$;
BEGIN
 definition:=pg_get_functiondef(signature);
 IF position('RETURN ventas_digitales.checkout_pickup_crear(' IN definition)>0 THEN RETURN; END IF;
 IF position(old_fragment IN definition)=0 THEN
  RAISE EXCEPTION 'Unexpected checkout_metodo_entrega_crear definition';
 END IF;
 definition:=replace(definition,old_fragment,new_fragment);
 EXECUTE definition;
END $transition$;
