-- Pickup publicado por tienda: selección, snapshot de pedido y retiro sin ruta.

ALTER TABLE operaciones.pedidos
 ADD COLUMN IF NOT EXISTS metodo_entrega_id uuid,
 ADD COLUMN IF NOT EXISTS metodo_entrega_snapshot jsonb;

ALTER TABLE operaciones.pedidos DROP CONSTRAINT IF EXISTS pedidos_metodo_entrega_snapshot_check;
ALTER TABLE operaciones.pedidos ADD CONSTRAINT pedidos_metodo_entrega_snapshot_check
 CHECK(metodo_entrega_snapshot IS NULL OR jsonb_typeof(metodo_entrega_snapshot)='object');

CREATE INDEX IF NOT EXISTS pedidos_metodo_entrega_idx
 ON operaciones.pedidos(tenant_id,empresa_id,metodo_entrega_id)
 WHERE metodo_entrega_id IS NOT NULL;

-- Enrich the existing compatible response without removing node_ids.
CREATE OR REPLACE FUNCTION transporte.metodo_entrega_respuesta(
 p_tenant uuid,p_empresa uuid,p_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,transporte,operaciones,organizacion,pg_temp AS $$
 SELECT jsonb_build_object(
  'id',m.id,'type',m.tipo,'name',m.nombre,'description',m.descripcion,
  'active',m.activo,'priority',m.prioridad,'version',m.version,
  'configuration',m.configuracion||jsonb_build_object(
   'node_ids',(SELECT COALESCE(jsonb_agg(n.nodo_id ORDER BY n.nodo_id),'[]')
    FROM transporte.metodo_entrega_nodos n
    WHERE (n.tenant_id,n.empresa_id,n.metodo_id)=(m.tenant_id,m.empresa_id,m.id)),
   'nodes',(SELECT COALESCE(jsonb_agg(jsonb_build_object(
     'id',n.nodo_id,'name',branch.name,'status',node.estado,
     'accepts_orders',node.acepta_pedidos,'location',node.ubicacion)
     ORDER BY branch.name,n.nodo_id),'[]')
    FROM transporte.metodo_entrega_nodos n
    JOIN operaciones.nodos node
     ON (node.tenant_id,node.empresa_id,node.id)=(n.tenant_id,n.empresa_id,n.nodo_id)
    JOIN organizacion.branches branch
     ON (branch.tenant_id,branch.company_id,branch.id)=(node.tenant_id,node.empresa_id,node.id)
    WHERE (n.tenant_id,n.empresa_id,n.metodo_id)=(m.tenant_id,m.empresa_id,m.id))),
  'created_at',m.creado_en,'updated_at',m.actualizado_en)
 FROM transporte.metodos_entrega m
 WHERE (m.tenant_id,m.empresa_id,m.id)=(p_tenant,p_empresa,p_id)
$$;

REVOKE ALL ON FUNCTION transporte.metodo_entrega_respuesta(uuid,uuid,uuid)
 FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION ventas_digitales.metodos_entrega_publicos(
 p_dominio text,p_nodo uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,transporte,operaciones,organizacion,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); result jsonb;
BEGIN
 IF p_dominio IS NULL OR p_nodo IS NULL THEN
  RAISE EXCEPTION 'Store domain and node are required' USING ERRCODE='22023';
 END IF;
 SELECT COALESCE(jsonb_agg(jsonb_build_object(
  'id',m.id,'type',m.tipo,'name',m.nombre,'description',m.descripcion,
  'node_id',selection.nodo_id,'position',selection.orden,
  'default',selection.predeterminado,'configuration',
   (m.configuracion||selection.configuracion)-'internal')
  ORDER BY selection.orden,m.prioridad,m.nombre,m.id),'[]') INTO result
 FROM ventas_digitales.tiendas store
 JOIN ventas_digitales.tienda_metodos_entrega selection
  ON (selection.tenant_id,selection.empresa_id,selection.tienda_id)=
     (store.tenant_id,store.empresa_id,store.id)
 JOIN transporte.metodos_entrega m
  ON (m.tenant_id,m.empresa_id,m.id)=
     (selection.tenant_id,selection.empresa_id,selection.metodo_id)
 JOIN operaciones.nodos node
  ON (node.tenant_id,node.empresa_id,node.id)=
     (selection.tenant_id,selection.empresa_id,selection.nodo_id)
 WHERE store.tenant_id=tenant AND lower(store.dominio)=lower(p_dominio)
  AND store.estado='ACTIVE' AND selection.nodo_id=p_nodo
  AND selection.habilitado AND m.activo
  AND node.estado='ACTIVE'
  AND (m.tipo <> 'PICKUP' OR node.acepta_pedidos)
  AND (m.tipo <> 'PICKUP' OR (
    length(btrim(COALESCE(node.ubicacion->>'address',''))) BETWEEN 5 AND 500
    AND jsonb_typeof(node.ubicacion->'latitude')='number'
    AND (node.ubicacion->>'latitude')::numeric BETWEEN -90 AND 90
    AND jsonb_typeof(node.ubicacion->'longitude')='number'
    AND (node.ubicacion->>'longitude')::numeric BETWEEN -180 AND 180
  ));
 RETURN result;
END $$;

REVOKE ALL ON FUNCTION ventas_digitales.metodos_entrega_publicos(text,uuid)
 FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ventas_digitales.metodos_entrega_publicos(text,uuid)
 TO mastererp_app;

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

CREATE OR REPLACE FUNCTION operaciones.pedido_metodo_entrega_leer(
 p_empresa uuid,p_pedido uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,operaciones,plataforma,pg_temp AS $$
DECLARE result jsonb;
BEGIN
 IF plataforma.has_current_tenant_capability(
  'erp.operations','operations.orders.read',p_empresa) IS NOT TRUE THEN
  RAISE EXCEPTION 'Order access denied' USING ERRCODE='42501';
 END IF;
 SELECT metodo_entrega_snapshot INTO result FROM operaciones.pedidos
 WHERE tenant_id=plataforma.current_app_tenant_id()
  AND empresa_id=p_empresa AND id=p_pedido;
 IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE='P0002'; END IF;
 RETURN result;
END $$;

REVOKE ALL ON FUNCTION operaciones.pedido_metodo_entrega_leer(uuid,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.pedido_metodo_entrega_leer(uuid,uuid) TO mastererp_app;

CREATE OR REPLACE FUNCTION operaciones.bloquear_pickup_en_ruta()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,pg_temp AS $$
BEGIN
 IF EXISTS(SELECT 1 FROM operaciones.pedidos p
  WHERE (p.tenant_id,p.empresa_id,p.id)=(NEW.tenant_id,NEW.empresa_id,NEW.pedido_id)
   AND p.metodo_entrega_snapshot->>'type'='PICKUP') THEN
  RAISE EXCEPTION 'Pickup order cannot be assigned to a route' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS ruta_paradas_bloquear_pickup ON operaciones.ruta_paradas;
CREATE TRIGGER ruta_paradas_bloquear_pickup BEFORE INSERT OR UPDATE OF pedido_id
 ON operaciones.ruta_paradas FOR EACH ROW EXECUTE FUNCTION operaciones.bloquear_pickup_en_ruta();

REVOKE ALL ON FUNCTION operaciones.bloquear_pickup_en_ruta() FROM PUBLIC;

CREATE OR REPLACE FUNCTION operaciones.bloquear_pickup_en_reparto()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,operaciones,pg_temp AS $$
BEGIN
 IF NEW.estado='OUT_FOR_DELIVERY' AND OLD.estado IS DISTINCT FROM NEW.estado
  AND NEW.metodo_entrega_snapshot->>'type'='PICKUP' THEN
  RAISE EXCEPTION 'Pickup order cannot enter delivery' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS pedidos_bloquear_pickup_en_reparto ON operaciones.pedidos;
CREATE TRIGGER pedidos_bloquear_pickup_en_reparto BEFORE UPDATE OF estado
 ON operaciones.pedidos FOR EACH ROW EXECUTE FUNCTION operaciones.bloquear_pickup_en_reparto();

REVOKE ALL ON FUNCTION operaciones.bloquear_pickup_en_reparto() FROM PUBLIC;

CREATE OR REPLACE FUNCTION operaciones.pedido_pickup_entregar(
 p_empresa uuid,p_pedido uuid,p_version bigint,p_evidencia jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,operaciones,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();
 actor uuid:=plataforma.current_app_user_id(); current operaciones.pedidos%ROWTYPE;
 correlation uuid;
BEGIN
 IF jsonb_typeof(p_evidencia)<>'object'
  OR length(btrim(COALESCE(p_evidencia->>'received_by',''))) NOT BETWEEN 2 AND 120 THEN
  RAISE EXCEPTION 'Pickup recipient evidence is required' USING ERRCODE='22023';
 END IF;
 SELECT * INTO current FROM operaciones.pedidos
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_pedido FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE='P0002'; END IF;
 IF plataforma.has_current_tenant_capability(
  'digital_sales.ecommerce','operations.orders.write',p_empresa,current.sucursal_id) IS NOT TRUE
  OR NULLIF(current_setting('app.current_operation',true),'')
   IS DISTINCT FROM 'operations.orders.pickup.complete' THEN
  RAISE EXCEPTION 'Pickup completion denied' USING ERRCODE='42501';
 END IF;
 IF current.version<>p_version THEN
  RAISE EXCEPTION 'Stale order version' USING ERRCODE='40001'; END IF;
 IF current.estado<>'READY' OR current.ruta_ref IS NOT NULL
  OR current.metodo_entrega_snapshot->>'type'<>'PICKUP' THEN
  RAISE EXCEPTION 'Order is not ready for pickup' USING ERRCODE='23514';
 END IF;
 UPDATE operaciones.pedidos SET estado='DELIVERED',version=version+1,
  actualizado_en=transaction_timestamp(),
  entrega_snapshot=entrega_snapshot||jsonb_build_object('pickupEvidence',p_evidencia)
 WHERE id=p_pedido;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO operaciones.pedido_eventos(
  tenant_id,empresa_id,pedido_id,estado_anterior,estado_nuevo,motivo,detalle,actor_id,correlation_id)
 VALUES(tenant,p_empresa,p_pedido,'READY','DELIVERED','PICKUP_COLLECTED',
  format('Retirado por %s',p_evidencia->>'received_by'),actor,correlation);
 INSERT INTO auditoria.events(
  tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.3.1-orders','pedido',p_pedido,
  'operations.orders.pickup.complete',correlation,'{"resultado":"succeeded"}');
 RETURN operaciones.pedidos_leer(p_empresa,p_pedido,NULL,1);
END $$;

REVOKE ALL ON FUNCTION operaciones.pedido_pickup_entregar(uuid,uuid,bigint,jsonb)
 FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operaciones.pedido_pickup_entregar(uuid,uuid,bigint,jsonb)
 TO mastererp_app;
