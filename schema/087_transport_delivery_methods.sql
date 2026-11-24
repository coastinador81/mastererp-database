-- Company-scoped delivery methods. Quotes and Storefront integration are later gates.
CREATE SCHEMA IF NOT EXISTS transporte;

CREATE TABLE IF NOT EXISTS transporte.metodos_entrega (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id),
 empresa_id uuid NOT NULL,
 tipo text NOT NULL CHECK(tipo IN ('PICKUP','OWN_DELIVERY','EXTERNAL_CARRIER')),
 nombre text NOT NULL CHECK(length(btrim(nombre)) BETWEEN 2 AND 120),
 descripcion text,
 activo boolean NOT NULL DEFAULT false,
 prioridad integer NOT NULL DEFAULT 100 CHECK(prioridad BETWEEN 0 AND 10000),
 configuracion jsonb NOT NULL DEFAULT '{}' CHECK(jsonb_typeof(configuracion)='object'),
 creado_por uuid NOT NULL REFERENCES plataforma.users(id),
 creado_en timestamptz NOT NULL DEFAULT transaction_timestamp(),
 actualizado_en timestamptz NOT NULL DEFAULT transaction_timestamp(),
 version bigint NOT NULL DEFAULT 1 CHECK(version>0),
 UNIQUE(tenant_id,empresa_id,nombre),
 UNIQUE(tenant_id,empresa_id,id),
 FOREIGN KEY(tenant_id,empresa_id) REFERENCES organizacion.companies(tenant_id,id)
);

CREATE TABLE IF NOT EXISTS transporte.metodo_entrega_nodos (
 tenant_id uuid NOT NULL,
 empresa_id uuid NOT NULL,
 metodo_id uuid NOT NULL,
 nodo_id uuid NOT NULL,
 PRIMARY KEY(tenant_id,empresa_id,metodo_id,nodo_id),
 FOREIGN KEY(tenant_id,empresa_id,metodo_id)
  REFERENCES transporte.metodos_entrega(tenant_id,empresa_id,id) ON DELETE CASCADE,
 FOREIGN KEY(tenant_id,empresa_id,nodo_id)
  REFERENCES operaciones.nodos(tenant_id,empresa_id,id)
);

ALTER TABLE transporte.metodos_entrega ENABLE ROW LEVEL SECURITY;
ALTER TABLE transporte.metodo_entrega_nodos ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON transporte.metodos_entrega,transporte.metodo_entrega_nodos FROM PUBLIC,mastererp_app;
GRANT USAGE ON SCHEMA transporte TO mastererp_app;

INSERT INTO plataforma.permissions(code,description) VALUES
 ('transport.delivery_methods.read','Read company delivery methods'),
 ('transport.delivery_methods.write','Configure company delivery methods')
ON CONFLICT(code) DO NOTHING;

INSERT INTO plataforma.role_permissions(role_id,permission_code)
 SELECT r.id,p.code FROM plataforma.roles r CROSS JOIN plataforma.permissions p
 WHERE r.code='tenant.owner' AND p.code IN
 ('transport.delivery_methods.read','transport.delivery_methods.write')
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION transporte.metodo_entrega_respuesta(
 p_tenant uuid,p_empresa uuid,p_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,transporte,pg_temp AS $$
 SELECT jsonb_build_object(
  'id',m.id,'type',m.tipo,'name',m.nombre,'description',m.descripcion,
  'active',m.activo,'priority',m.prioridad,'version',m.version,
  'configuration',m.configuracion||jsonb_build_object('node_ids',(
   SELECT COALESCE(jsonb_agg(n.nodo_id ORDER BY n.nodo_id),'[]')
   FROM transporte.metodo_entrega_nodos n
   WHERE (n.tenant_id,n.empresa_id,n.metodo_id)=(m.tenant_id,m.empresa_id,m.id))),
  'created_at',m.creado_en,'updated_at',m.actualizado_en)
 FROM transporte.metodos_entrega m
 WHERE (m.tenant_id,m.empresa_id,m.id)=(p_tenant,p_empresa,p_id)
$$;

REVOKE ALL ON FUNCTION transporte.metodo_entrega_respuesta(uuid,uuid,uuid)
 FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION transporte.metodos_entrega_leer(
 p_empresa uuid,p_id uuid DEFAULT NULL,p_activo boolean DEFAULT NULL,p_limit integer DEFAULT 50)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,transporte,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); result jsonb;
BEGIN
 IF p_empresa IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN
  RAISE EXCEPTION 'Invalid input' USING ERRCODE='22023'; END IF;
 IF plataforma.has_current_tenant_capability(
  'erp.transport','transport.delivery_methods.read',p_empresa) IS NOT TRUE THEN
  RAISE EXCEPTION 'Delivery method access denied' USING ERRCODE='42501'; END IF;
 SELECT COALESCE(jsonb_agg(item ORDER BY priority,name,id),'[]') INTO result FROM (
  SELECT m.prioridad priority,m.nombre name,m.id,
   transporte.metodo_entrega_respuesta(tenant,p_empresa,m.id) item
  FROM transporte.metodos_entrega m
  WHERE m.tenant_id=tenant AND m.empresa_id=p_empresa
   AND (p_id IS NULL OR m.id=p_id) AND (p_activo IS NULL OR m.activo=p_activo)
  ORDER BY m.prioridad,m.nombre,m.id LIMIT p_limit
 ) q;
 IF p_id IS NOT NULL AND jsonb_array_length(result)=0 THEN
  RAISE EXCEPTION 'Delivery method not found' USING ERRCODE='P0002'; END IF;
 RETURN CASE WHEN p_id IS NULL THEN result ELSE result->0 END;
END $$;

CREATE OR REPLACE FUNCTION transporte.metodo_entrega_sincronizar_nodos(
 p_tenant uuid,p_empresa uuid,p_metodo uuid,p_configuracion jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,transporte,pg_temp AS $$
DECLARE node_value jsonb;
BEGIN
 IF jsonb_typeof(COALESCE(p_configuracion->'node_ids','[]'))<>'array'
 OR jsonb_array_length(COALESCE(p_configuracion->'node_ids','[]'))>100 THEN
  RAISE EXCEPTION 'Invalid nodes' USING ERRCODE='22023'; END IF;
 DELETE FROM transporte.metodo_entrega_nodos
 WHERE (tenant_id,empresa_id,metodo_id)=(p_tenant,p_empresa,p_metodo);
 FOR node_value IN SELECT value FROM jsonb_array_elements(COALESCE(p_configuracion->'node_ids','[]')) LOOP
  INSERT INTO transporte.metodo_entrega_nodos(tenant_id,empresa_id,metodo_id,nodo_id)
  VALUES(p_tenant,p_empresa,p_metodo,(node_value#>>'{}')::uuid);
 END LOOP;
END $$;

REVOKE ALL ON FUNCTION transporte.metodo_entrega_sincronizar_nodos(uuid,uuid,uuid,jsonb)
 FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION transporte.metodo_entrega_crear(
 p_empresa uuid,p_tipo text,p_nombre text,p_descripcion text,
 p_configuracion jsonb,p_idempotency_key varchar)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,transporte,plataforma,auditoria,pg_temp AS $$
DECLARE actor uuid:=plataforma.current_app_user_id(); tenant uuid:=plataforma.current_app_tenant_id();
 method_id uuid:=gen_random_uuid(); correlation uuid; fingerprint text;
 cached plataforma.idempotency_keys%ROWTYPE; response jsonb;
BEGIN
 IF p_tipo NOT IN ('PICKUP','OWN_DELIVERY','EXTERNAL_CARRIER')
 OR length(btrim(p_nombre)) NOT BETWEEN 2 AND 120
 OR jsonb_typeof(COALESCE(p_configuracion,'{}'))<>'object'
 OR jsonb_typeof(COALESCE(p_configuracion->'pricing_rules','[]'))<>'array'
 OR jsonb_array_length(COALESCE(p_configuracion->'pricing_rules','[]'))>100
 OR length(p_idempotency_key) NOT BETWEEN 1 AND 128 THEN
  RAISE EXCEPTION 'Invalid input' USING ERRCODE='22023'; END IF;
 IF plataforma.has_current_tenant_capability(
  'erp.transport','transport.delivery_methods.write',p_empresa) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'')
  IS DISTINCT FROM 'transport.delivery_methods.create' THEN
  RAISE EXCEPTION 'Delivery method creation denied' USING ERRCODE='42501'; END IF;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 fingerprint:=encode(public.digest(jsonb_build_array(
  p_empresa,p_tipo,btrim(p_nombre),p_descripcion,COALESCE(p_configuracion,'{}'))::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended(p_idempotency_key,0));
 SELECT * INTO cached FROM plataforma.idempotency_keys WHERE idempotency_key=p_idempotency_key;
 IF FOUND THEN
  IF cached.actor_user_id<>actor OR cached.request_tenant_id<>tenant
  OR cached.operation<>'transport.delivery_methods.create'
  OR cached.request_fingerprint<>fingerprint THEN
   RAISE EXCEPTION 'Idempotency conflict' USING ERRCODE='23505'; END IF;
  RETURN cached.response_payload;
 END IF;
 INSERT INTO plataforma.idempotency_keys(
  idempotency_key,actor_user_id,operation,resource_id,request_fingerprint,request_tenant_id)
 VALUES(p_idempotency_key,actor,'transport.delivery_methods.create',method_id,fingerprint,tenant);
 INSERT INTO transporte.metodos_entrega(
  id,tenant_id,empresa_id,tipo,nombre,descripcion,configuracion,creado_por)
 VALUES(method_id,tenant,p_empresa,p_tipo,btrim(p_nombre),NULLIF(btrim(p_descripcion),''),
  COALESCE(p_configuracion,'{}')-'node_ids',actor);
 PERFORM transporte.metodo_entrega_sincronizar_nodos(
  tenant,p_empresa,method_id,COALESCE(p_configuracion,'{}'));
 response:=transporte.metodo_entrega_respuesta(tenant,p_empresa,method_id);
 UPDATE plataforma.idempotency_keys SET response_payload=response
 WHERE idempotency_key=p_idempotency_key;
 INSERT INTO auditoria.events(
  tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.10.6-delivery-methods','metodo_entrega',method_id,
  'transport.delivery_methods.create',correlation,'{"resultado":"succeeded"}');
 RETURN response;
END $$;

CREATE OR REPLACE FUNCTION transporte.metodo_entrega_actualizar(
 p_empresa uuid,p_id uuid,p_version bigint,p_cambios jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,transporte,plataforma,auditoria,pg_temp AS $$
DECLARE actor uuid:=plataforma.current_app_user_id(); tenant uuid:=plataforma.current_app_tenant_id();
 current transporte.metodos_entrega%ROWTYPE; correlation uuid; config jsonb;
BEGIN
 IF jsonb_typeof(p_cambios)<>'object' OR p_cambios='{}'::jsonb THEN
  RAISE EXCEPTION 'Invalid changes' USING ERRCODE='22023'; END IF;
 IF plataforma.has_current_tenant_capability(
  'erp.transport','transport.delivery_methods.write',p_empresa) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'')
  IS DISTINCT FROM 'transport.delivery_methods.update' THEN
  RAISE EXCEPTION 'Delivery method update denied' USING ERRCODE='42501'; END IF;
 SELECT * INTO current FROM transporte.metodos_entrega
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Delivery method not found' USING ERRCODE='P0002'; END IF;
 IF current.version<>p_version THEN RAISE EXCEPTION 'Stale delivery method version' USING ERRCODE='40001'; END IF;
 config:=CASE WHEN p_cambios?'configuration' THEN p_cambios->'configuration' ELSE current.configuracion END;
 IF jsonb_typeof(config)<>'object' OR jsonb_typeof(COALESCE(config->'pricing_rules','[]'))<>'array'
 OR jsonb_array_length(COALESCE(config->'pricing_rules','[]'))>100 THEN
  RAISE EXCEPTION 'Invalid configuration' USING ERRCODE='22023'; END IF;
 UPDATE transporte.metodos_entrega SET
  nombre=COALESCE(NULLIF(btrim(p_cambios->>'name'),''),nombre),
  descripcion=CASE WHEN p_cambios?'description' THEN NULLIF(btrim(p_cambios->>'description'),'') ELSE descripcion END,
  activo=CASE WHEN p_cambios?'active' THEN (p_cambios->>'active')::boolean ELSE activo END,
  prioridad=CASE WHEN p_cambios?'priority' THEN (p_cambios->>'priority')::integer ELSE prioridad END,
  configuracion=config-'node_ids',version=version+1,actualizado_en=transaction_timestamp()
 WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_id;
 IF p_cambios?'configuration' THEN
  PERFORM transporte.metodo_entrega_sincronizar_nodos(tenant,p_empresa,p_id,config); END IF;
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(
  tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.10.6-delivery-methods','metodo_entrega',p_id,
  'transport.delivery_methods.update',correlation,'{"resultado":"succeeded"}');
 RETURN transporte.metodo_entrega_respuesta(tenant,p_empresa,p_id);
END $$;

REVOKE ALL ON FUNCTION transporte.metodos_entrega_leer(uuid,uuid,boolean,integer),
 transporte.metodo_entrega_crear(uuid,text,text,text,jsonb,varchar),
 transporte.metodo_entrega_actualizar(uuid,uuid,bigint,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION transporte.metodos_entrega_leer(uuid,uuid,boolean,integer),
 transporte.metodo_entrega_crear(uuid,text,text,text,jsonb,varchar),
 transporte.metodo_entrega_actualizar(uuid,uuid,bigint,jsonb) TO mastererp_app;

CREATE TABLE IF NOT EXISTS ventas_digitales.tienda_metodos_entrega(
 tenant_id uuid NOT NULL,empresa_id uuid NOT NULL,tienda_id uuid NOT NULL,
 metodo_id uuid NOT NULL,nodo_id uuid NOT NULL,habilitado boolean NOT NULL DEFAULT true,
 orden integer NOT NULL DEFAULT 100 CHECK(orden BETWEEN 0 AND 10000),
 predeterminado boolean NOT NULL DEFAULT false,configuracion jsonb NOT NULL DEFAULT '{}'
  CHECK(jsonb_typeof(configuracion)='object'),actualizado_en timestamptz NOT NULL DEFAULT transaction_timestamp(),
 version bigint NOT NULL DEFAULT 1,PRIMARY KEY(tenant_id,empresa_id,tienda_id,metodo_id,nodo_id),
 FOREIGN KEY(tenant_id,empresa_id,tienda_id) REFERENCES ventas_digitales.tiendas(tenant_id,empresa_id,id) ON DELETE CASCADE,
 FOREIGN KEY(tenant_id,empresa_id,metodo_id) REFERENCES transporte.metodos_entrega(tenant_id,empresa_id,id),
 FOREIGN KEY(tenant_id,empresa_id,nodo_id) REFERENCES operaciones.nodos(tenant_id,empresa_id,id)
);
CREATE UNIQUE INDEX IF NOT EXISTS tienda_metodo_predeterminado_uidx
 ON ventas_digitales.tienda_metodos_entrega(tenant_id,empresa_id,tienda_id)
 WHERE habilitado AND predeterminado;
ALTER TABLE ventas_digitales.tienda_metodos_entrega ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ventas_digitales.tienda_metodos_entrega FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION ventas_digitales.tienda_metodos_entrega_leer(p_empresa uuid,p_tienda uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,transporte,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();result jsonb;
BEGIN
 IF plataforma.has_current_tenant_capability('digital_sales.ecommerce','digital_sales.ecommerce.read',p_empresa) IS NOT TRUE
 THEN RAISE EXCEPTION 'Store delivery access denied' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM ventas_digitales.tiendas WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_tienda)
 THEN RAISE EXCEPTION 'Store not found' USING ERRCODE='P0002';END IF;
 SELECT COALESCE(jsonb_agg(jsonb_build_object('method_id',x.metodo_id,'node_id',x.nodo_id,
  'enabled',x.habilitado,'position',x.orden,'default',x.predeterminado,'configuration',x.configuracion,
  'version',x.version,'method',transporte.metodo_entrega_respuesta(tenant,p_empresa,x.metodo_id))
  ORDER BY x.orden,x.metodo_id,x.nodo_id),'[]') INTO result
 FROM ventas_digitales.tienda_metodos_entrega x
 WHERE x.tenant_id=tenant AND x.empresa_id=p_empresa AND x.tienda_id=p_tienda;
 RETURN result;
END $$;

CREATE OR REPLACE FUNCTION ventas_digitales.tienda_metodos_entrega_guardar(
 p_empresa uuid,p_tienda uuid,p_items jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,transporte,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();actor uuid:=plataforma.current_app_user_id();item jsonb;method_id uuid;node_id uuid;defaults integer:=0;corr uuid;
BEGIN
 IF jsonb_typeof(p_items)<>'array' OR jsonb_array_length(p_items)>50 THEN RAISE EXCEPTION 'Invalid delivery selection' USING ERRCODE='22023';END IF;
 IF plataforma.has_current_tenant_capability('digital_sales.ecommerce','digital_sales.ecommerce.write',p_empresa) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'digital_sales.store_delivery_methods.update'
 THEN RAISE EXCEPTION 'Store delivery update denied' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM ventas_digitales.tiendas WHERE tenant_id=tenant AND empresa_id=p_empresa AND id=p_tienda)
 THEN RAISE EXCEPTION 'Store not found' USING ERRCODE='P0002';END IF;
 FOR item IN SELECT value FROM jsonb_array_elements(p_items) LOOP
  method_id:=(item->>'method_id')::uuid;node_id:=(item->>'node_id')::uuid;
  IF COALESCE((item->>'enabled')::boolean,true) AND COALESCE((item->>'default')::boolean,false) THEN defaults:=defaults+1;END IF;
  IF NOT EXISTS(SELECT 1 FROM transporte.metodos_entrega m JOIN transporte.metodo_entrega_nodos n
   ON (n.tenant_id,n.empresa_id,n.metodo_id)=(m.tenant_id,m.empresa_id,m.id)
   WHERE m.tenant_id=tenant AND m.empresa_id=p_empresa AND m.id=method_id AND m.activo AND n.nodo_id=node_id)
  THEN RAISE EXCEPTION 'Delivery method or node is not eligible' USING ERRCODE='23514';END IF;
 END LOOP;
 IF defaults>1 OR (jsonb_array_length(p_items)>0 AND defaults=0) THEN RAISE EXCEPTION 'Exactly one default delivery method is required' USING ERRCODE='23514';END IF;
 DELETE FROM ventas_digitales.tienda_metodos_entrega WHERE tenant_id=tenant AND empresa_id=p_empresa AND tienda_id=p_tienda;
 FOR item IN SELECT value FROM jsonb_array_elements(p_items) LOOP
  INSERT INTO ventas_digitales.tienda_metodos_entrega(tenant_id,empresa_id,tienda_id,metodo_id,nodo_id,habilitado,orden,predeterminado,configuracion)
  VALUES(tenant,p_empresa,p_tienda,(item->>'method_id')::uuid,(item->>'node_id')::uuid,
   COALESCE((item->>'enabled')::boolean,true),COALESCE((item->>'position')::integer,100),
   COALESCE((item->>'default')::boolean,false),COALESCE(item->'configuration','{}'::jsonb));
 END LOOP;
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.3.2-stores','tienda',p_tienda,'digital_sales.store_delivery_methods.update',corr,jsonb_build_object('count',jsonb_array_length(p_items)));
 RETURN ventas_digitales.tienda_metodos_entrega_leer(p_empresa,p_tienda);
END $$;
REVOKE ALL ON FUNCTION ventas_digitales.tienda_metodos_entrega_leer(uuid,uuid),ventas_digitales.tienda_metodos_entrega_guardar(uuid,uuid,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ventas_digitales.tienda_metodos_entrega_leer(uuid,uuid),ventas_digitales.tienda_metodos_entrega_guardar(uuid,uuid,jsonb) TO mastererp_app;
