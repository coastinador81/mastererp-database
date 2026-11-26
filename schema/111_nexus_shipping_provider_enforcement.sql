-- NEXUS attests provider connectivity; Transport owns operational activation and
-- Ecommerce owns store publication. No provider secret is stored in this model.
CREATE SCHEMA IF NOT EXISTS integraciones;
GRANT USAGE ON SCHEMA integraciones TO mastererp_app;

CREATE TABLE IF NOT EXISTS plataforma.control_plane_integration_grants (
 principal_id uuid NOT NULL REFERENCES plataforma.control_plane_principals(id),
 tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id),
 capability varchar(100) NOT NULL CHECK(capability='integrations.provider_connections.attest'),
 status varchar(20) NOT NULL DEFAULT 'ACTIVE' CHECK(status IN('ACTIVE','REVOKED')),
 created_at timestamptz NOT NULL DEFAULT now(),updated_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(principal_id,tenant_id,capability)
);
ALTER TABLE plataforma.control_plane_integration_grants ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON plataforma.control_plane_integration_grants FROM PUBLIC,mastererp_app;

CREATE TABLE IF NOT EXISTS integraciones.proveedor_conexiones (
 tenant_id uuid NOT NULL REFERENCES plataforma.tenants(id),
 empresa_id uuid NOT NULL,
 capability varchar(20) NOT NULL CHECK(capability IN('SHIPPING','PAYMENTS')),
 provider_code varchar(80) NOT NULL CHECK(provider_code ~ '^[A-Z][A-Z0-9_]{1,79}$'),
 connection_ref varchar(200) NOT NULL CHECK(length(btrim(connection_ref)) BETWEEN 8 AND 200),
 status varchar(20) NOT NULL CHECK(status IN('CONNECTED','DISCONNECTED','REAUTHORIZE','ERROR')),
 source_version bigint NOT NULL CHECK(source_version>0),
 attested_by uuid NOT NULL REFERENCES plataforma.control_plane_principals(id),
 attested_at timestamptz NOT NULL DEFAULT transaction_timestamp(),
 updated_at timestamptz NOT NULL DEFAULT transaction_timestamp(),
 PRIMARY KEY(tenant_id,empresa_id,capability,provider_code),
 UNIQUE(tenant_id,empresa_id,connection_ref),
 FOREIGN KEY(tenant_id,empresa_id) REFERENCES organizacion.companies(tenant_id,id)
);
ALTER TABLE integraciones.proveedor_conexiones ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON integraciones.proveedor_conexiones FROM PUBLIC,mastererp_app;

CREATE TABLE IF NOT EXISTS transporte.metodo_entrega_proveedor (
 tenant_id uuid NOT NULL,empresa_id uuid NOT NULL,metodo_id uuid NOT NULL,
 provider_code varchar(80) NOT NULL,connection_ref varchar(200) NOT NULL,
 vinculado_por uuid NOT NULL REFERENCES plataforma.users(id),
 vinculado_en timestamptz NOT NULL DEFAULT transaction_timestamp(),
 PRIMARY KEY(tenant_id,empresa_id,metodo_id),
 FOREIGN KEY(tenant_id,empresa_id,metodo_id)
  REFERENCES transporte.metodos_entrega(tenant_id,empresa_id,id) ON DELETE CASCADE,
 FOREIGN KEY(tenant_id,empresa_id,connection_ref)
  REFERENCES integraciones.proveedor_conexiones(tenant_id,empresa_id,connection_ref) ON UPDATE CASCADE
);
ALTER TABLE transporte.metodo_entrega_proveedor ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON transporte.metodo_entrega_proveedor FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION integraciones.control_plane_integration_principal(
 p_principal_arn text,p_tenant uuid)
RETURNS TABLE(principal_id uuid,actor_user_id uuid)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,plataforma,pg_temp AS $$
 SELECT p.id,p.actor_user_id FROM plataforma.control_plane_principals p
 JOIN plataforma.control_plane_integration_grants g ON g.principal_id=p.id
 JOIN plataforma.users u ON u.id=p.actor_user_id
 JOIN plataforma.user_tenants ut ON ut.user_id=p.actor_user_id AND ut.tenant_id=g.tenant_id
 WHERE p.principal_arn=p_principal_arn AND p.status='ACTIVE' AND u.status='active'
 AND g.tenant_id=p_tenant AND g.capability='integrations.provider_connections.attest'
 AND g.status='ACTIVE' AND ut.status='active'
$$;
REVOKE ALL ON FUNCTION integraciones.control_plane_integration_principal(text,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION integraciones.control_plane_integration_principal(text,uuid) TO mastererp_app;

CREATE OR REPLACE FUNCTION transporte.metodo_entrega_proveedor_valido(
 p_tenant uuid,p_empresa uuid,p_metodo uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,transporte,integraciones,pg_temp AS $$
 SELECT EXISTS(
  SELECT 1 FROM transporte.metodo_entrega_proveedor b
  JOIN integraciones.proveedor_conexiones c
   ON (c.tenant_id,c.empresa_id,c.connection_ref)=(b.tenant_id,b.empresa_id,b.connection_ref)
  WHERE (b.tenant_id,b.empresa_id,b.metodo_id)=(p_tenant,p_empresa,p_metodo)
   AND c.capability='SHIPPING' AND c.provider_code=b.provider_code AND c.status='CONNECTED')
$$;
REVOKE ALL ON FUNCTION transporte.metodo_entrega_proveedor_valido(uuid,uuid,uuid)
 FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION transporte.exigir_proveedor_externo_conectado()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,transporte,pg_temp AS $$
BEGIN
 IF NEW.tipo='EXTERNAL_CARRIER' AND NEW.activo
 AND transporte.metodo_entrega_proveedor_valido(NEW.tenant_id,NEW.empresa_id,NEW.id) IS NOT TRUE THEN
  RAISE EXCEPTION 'External carrier requires a connected NEXUS provider binding'
   USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION transporte.exigir_proveedor_externo_conectado() FROM PUBLIC,mastererp_app;
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='transporte.metodos_entrega'::regclass
  AND tgname='metodos_entrega_exigir_nexus' AND NOT tgisinternal) THEN
  CREATE TRIGGER metodos_entrega_exigir_nexus BEFORE INSERT OR UPDATE OF activo,tipo
   ON transporte.metodos_entrega FOR EACH ROW
   EXECUTE FUNCTION transporte.exigir_proveedor_externo_conectado();
 END IF;
END $$;

CREATE OR REPLACE FUNCTION ventas_digitales.exigir_proveedor_externo_publicable()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,ventas_digitales,transporte,pg_temp AS $$
DECLARE method_type text;
BEGIN
 IF NEW.habilitado THEN
  SELECT tipo INTO method_type FROM transporte.metodos_entrega
   WHERE (tenant_id,empresa_id,id)=(NEW.tenant_id,NEW.empresa_id,NEW.metodo_id);
  IF method_type='EXTERNAL_CARRIER'
  AND transporte.metodo_entrega_proveedor_valido(NEW.tenant_id,NEW.empresa_id,NEW.metodo_id) IS NOT TRUE THEN
   RAISE EXCEPTION 'External carrier requires a connected NEXUS provider binding'
    USING ERRCODE='23514';
  END IF;
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION ventas_digitales.exigir_proveedor_externo_publicable()
 FROM PUBLIC,mastererp_app;
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='ventas_digitales.tienda_metodos_entrega'::regclass
  AND tgname='tienda_metodos_entrega_exigir_nexus' AND NOT tgisinternal) THEN
  CREATE TRIGGER tienda_metodos_entrega_exigir_nexus BEFORE INSERT OR UPDATE OF habilitado,metodo_id
   ON ventas_digitales.tienda_metodos_entrega FOR EACH ROW
   EXECUTE FUNCTION ventas_digitales.exigir_proveedor_externo_publicable();
 END IF;
END $$;

CREATE OR REPLACE FUNCTION integraciones.proveedor_conexion_acreditar(
 p_principal_arn text,p_tenant uuid,p_empresa uuid,p_capability text,p_provider_code text,
 p_connection_ref text,p_status text,p_source_version bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,integraciones,plataforma,transporte,ventas_digitales,auditoria,pg_temp AS $$
DECLARE principal uuid;actor uuid;current_version bigint;corr uuid:=gen_random_uuid();
BEGIN
 IF p_capability NOT IN('SHIPPING','PAYMENTS') OR p_status NOT IN('CONNECTED','DISCONNECTED','REAUTHORIZE','ERROR')
 OR p_provider_code !~ '^[A-Z][A-Z0-9_]{1,79}$' OR length(btrim(p_connection_ref)) NOT BETWEEN 8 AND 200
 OR p_source_version<1 THEN RAISE EXCEPTION 'Invalid provider attestation' USING ERRCODE='22023';END IF;
 SELECT x.principal_id,x.actor_user_id INTO principal,actor
 FROM integraciones.control_plane_integration_principal(p_principal_arn,p_tenant) x;
 IF principal IS NULL THEN RAISE EXCEPTION 'Provider attestation denied' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM organizacion.companies WHERE tenant_id=p_tenant AND id=p_empresa) THEN
  RAISE EXCEPTION 'Company not found' USING ERRCODE='P0002';END IF;
 SELECT source_version INTO current_version FROM integraciones.proveedor_conexiones
 WHERE (tenant_id,empresa_id,capability,provider_code)=(p_tenant,p_empresa,p_capability,p_provider_code) FOR UPDATE;
 IF current_version IS NOT NULL AND p_source_version<=current_version THEN
  RAISE EXCEPTION 'Stale provider attestation' USING ERRCODE='40001';END IF;
 INSERT INTO integraciones.proveedor_conexiones(tenant_id,empresa_id,capability,provider_code,
  connection_ref,status,source_version,attested_by)
 VALUES(p_tenant,p_empresa,p_capability,p_provider_code,btrim(p_connection_ref),p_status,p_source_version,principal)
 ON CONFLICT(tenant_id,empresa_id,capability,provider_code) DO UPDATE SET
  connection_ref=EXCLUDED.connection_ref,status=EXCLUDED.status,source_version=EXCLUDED.source_version,
  attested_by=EXCLUDED.attested_by,attested_at=transaction_timestamp(),updated_at=transaction_timestamp();
 IF p_capability='SHIPPING' AND p_status<>'CONNECTED' THEN
  UPDATE transporte.metodos_entrega m SET activo=false,version=version+1,actualizado_en=transaction_timestamp()
  FROM transporte.metodo_entrega_proveedor b WHERE (b.tenant_id,b.empresa_id,b.metodo_id)=(m.tenant_id,m.empresa_id,m.id)
   AND (b.tenant_id,b.empresa_id,b.provider_code)=(p_tenant,p_empresa,p_provider_code) AND m.activo;
  UPDATE ventas_digitales.tienda_metodos_entrega x SET habilitado=false,predeterminado=false,
   version=version+1,actualizado_en=transaction_timestamp()
  FROM transporte.metodo_entrega_proveedor b WHERE (b.tenant_id,b.empresa_id,b.metodo_id)=(x.tenant_id,x.empresa_id,x.metodo_id)
   AND (b.tenant_id,b.empresa_id,b.provider_code)=(p_tenant,p_empresa,p_provider_code) AND x.habilitado;
 END IF;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(p_tenant,actor,'0.3-nexus','provider_connection',p_empresa,'integrations.provider_connection.attested',corr,
  jsonb_build_object('capability',p_capability,'provider_code',p_provider_code,'status',p_status,'source_version',p_source_version));
 RETURN jsonb_build_object('capability',p_capability,'provider_code',p_provider_code,'connection_ref',btrim(p_connection_ref),
  'status',p_status,'source_version',p_source_version,'correlation_id',corr);
END $$;
REVOKE ALL ON FUNCTION integraciones.proveedor_conexion_acreditar(text,uuid,uuid,text,text,text,text,bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION integraciones.proveedor_conexion_acreditar(text,uuid,uuid,text,text,text,text,bigint) TO mastererp_app;

CREATE OR REPLACE FUNCTION transporte.metodo_entrega_vincular_proveedor(
 p_empresa uuid,p_metodo uuid,p_version bigint,p_provider_code text,p_connection_ref text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,transporte,integraciones,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();actor uuid:=plataforma.current_app_user_id();method_type text;method_version bigint;corr uuid;
BEGIN
 IF plataforma.has_current_tenant_capability('erp.transport','transport.delivery_methods.write',p_empresa) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'') IS DISTINCT FROM 'transport.delivery_methods.bind_provider' THEN
  RAISE EXCEPTION 'Provider binding denied' USING ERRCODE='42501';END IF;
 SELECT tipo,version INTO method_type,method_version FROM transporte.metodos_entrega
 WHERE (tenant_id,empresa_id,id)=(tenant,p_empresa,p_metodo) FOR UPDATE;
 IF method_type IS NULL THEN RAISE EXCEPTION 'Delivery method not found' USING ERRCODE='P0002';END IF;
 IF method_type<>'EXTERNAL_CARRIER' THEN RAISE EXCEPTION 'Only external carriers use NEXUS bindings' USING ERRCODE='23514';END IF;
 IF method_version<>p_version THEN RAISE EXCEPTION 'Stale delivery method version' USING ERRCODE='40001';END IF;
 IF NOT EXISTS(SELECT 1 FROM integraciones.proveedor_conexiones WHERE tenant_id=tenant AND empresa_id=p_empresa
  AND capability='SHIPPING' AND provider_code=p_provider_code AND connection_ref=p_connection_ref AND status='CONNECTED') THEN
  RAISE EXCEPTION 'Connected NEXUS provider not found' USING ERRCODE='23514';END IF;
 INSERT INTO transporte.metodo_entrega_proveedor(tenant_id,empresa_id,metodo_id,provider_code,connection_ref,vinculado_por)
 VALUES(tenant,p_empresa,p_metodo,p_provider_code,p_connection_ref,actor)
 ON CONFLICT(tenant_id,empresa_id,metodo_id) DO UPDATE SET provider_code=EXCLUDED.provider_code,
  connection_ref=EXCLUDED.connection_ref,vinculado_por=EXCLUDED.vinculado_por,vinculado_en=transaction_timestamp();
 UPDATE transporte.metodos_entrega SET activo=false,version=version+1,actualizado_en=transaction_timestamp()
 WHERE (tenant_id,empresa_id,id)=(tenant,p_empresa,p_metodo);
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.10.6-delivery-methods','metodo_entrega',p_metodo,'transport.delivery_methods.provider_bound',corr,
  jsonb_build_object('provider_code',p_provider_code,'previous_version',p_version));
 RETURN transporte.metodo_entrega_respuesta(tenant,p_empresa,p_metodo)||jsonb_build_object(
  'provider_binding',jsonb_build_object('provider_code',p_provider_code,'connection_ref',p_connection_ref,'status','CONNECTED'));
END $$;
REVOKE ALL ON FUNCTION transporte.metodo_entrega_vincular_proveedor(uuid,uuid,bigint,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION transporte.metodo_entrega_vincular_proveedor(uuid,uuid,bigint,text,text) TO mastererp_app;
