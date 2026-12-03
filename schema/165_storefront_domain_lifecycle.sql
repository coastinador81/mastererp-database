-- Observable, provider-neutral lifecycle for storefront domains.
CREATE TABLE IF NOT EXISTS ventas_digitales.tienda_dominios(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 tenant_id uuid NOT NULL,empresa_id uuid NOT NULL,tienda_id uuid NOT NULL,
 dominio text NOT NULL CHECK(dominio=lower(dominio) AND dominio~'^[a-z0-9.-]+$'),
 tipo text NOT NULL CHECK(tipo IN('MANAGED_SUBDOMAIN','CUSTOM')),
 estado text NOT NULL DEFAULT 'DRAFT' CHECK(estado IN(
  'DRAFT','DNS_PENDING','CERTIFICATE_PENDING','PUBLISHING','READY','ACTIVE',
  'REMOVING','REMOVED','FAILED')),
 principal boolean NOT NULL DEFAULT true,
 instrucciones_dns jsonb NOT NULL DEFAULT '{}' CHECK(jsonb_typeof(instrucciones_dns)='object'),
 referencias_recursos jsonb NOT NULL DEFAULT '{}' CHECK(jsonb_typeof(referencias_recursos)='object'),
 ultimo_error text,verificado_en timestamptz,actualizado_en timestamptz NOT NULL DEFAULT transaction_timestamp(),
 version bigint NOT NULL DEFAULT 1 CHECK(version>0),
 UNIQUE(dominio),UNIQUE(tenant_id,empresa_id,tienda_id,dominio),
 FOREIGN KEY(tenant_id,empresa_id,tienda_id)
  REFERENCES ventas_digitales.tiendas(tenant_id,empresa_id,id) ON DELETE CASCADE
);
CREATE UNIQUE INDEX IF NOT EXISTS tienda_dominios_principal_idx
 ON ventas_digitales.tienda_dominios(tenant_id,empresa_id,tienda_id) WHERE principal;
ALTER TABLE ventas_digitales.tienda_dominios ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ventas_digitales.tienda_dominios FROM PUBLIC,mastererp_app;

CREATE OR REPLACE FUNCTION ventas_digitales.tienda_dominio_retirado_antes_de_borrar()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,pg_temp AS $$
BEGIN
 IF OLD.referencias_recursos<>'{}'::jsonb
 OR OLD.estado IN('CERTIFICATE_PENDING','PUBLISHING','READY','ACTIVE','REMOVING') THEN
  RAISE EXCEPTION 'Store domain infrastructure must be removed first' USING ERRCODE='55000';END IF;
 RETURN OLD;
END $$;
DROP TRIGGER IF EXISTS tienda_dominio_delete_guard ON ventas_digitales.tienda_dominios;
CREATE TRIGGER tienda_dominio_delete_guard BEFORE DELETE ON ventas_digitales.tienda_dominios
 FOR EACH ROW EXECUTE FUNCTION ventas_digitales.tienda_dominio_retirado_antes_de_borrar();

INSERT INTO ventas_digitales.tienda_dominios(
 tenant_id,empresa_id,tienda_id,dominio,tipo,estado,principal,verificado_en)
SELECT tenant_id,empresa_id,id,dominio,'CUSTOM',
 CASE estado WHEN 'ACTIVE' THEN 'ACTIVE' ELSE 'DRAFT' END,true,
 CASE WHEN estado='ACTIVE' THEN actualizado_en ELSE NULL END
FROM ventas_digitales.tiendas
ON CONFLICT(dominio) DO NOTHING;

CREATE OR REPLACE FUNCTION ventas_digitales.tienda_dominios_leer(
 p_empresa uuid,p_tienda uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,plataforma,pg_temp AS $$
DECLARE result jsonb;
BEGIN
 IF plataforma.has_current_tenant_capability(
  'digital_sales.ecommerce','digital_sales.ecommerce.read',p_empresa) IS NOT TRUE THEN
  RAISE EXCEPTION 'Store domain access denied' USING ERRCODE='42501';END IF;
 SELECT COALESCE(jsonb_agg(jsonb_build_object(
  'id',id,'domain',dominio,'type',tipo,'status',estado,'primary',principal,
  'dns_instructions',instrucciones_dns,'last_error',ultimo_error,
  'verified_at',verificado_en,'version',version) ORDER BY principal DESC,dominio),'[]')
 INTO result FROM ventas_digitales.tienda_dominios
 WHERE tenant_id=plataforma.current_app_tenant_id() AND empresa_id=p_empresa
  AND tienda_id=p_tienda AND estado<>'REMOVED';
 RETURN result;
END $$;

CREATE OR REPLACE FUNCTION ventas_digitales.tienda_dominio_solicitar(
 p_empresa uuid,p_tienda uuid,p_dominio text,p_tipo text,p_version bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,ventas_digitales,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id();actor uuid:=plataforma.current_app_user_id();
 store ventas_digitales.tiendas%ROWTYPE;domain_id uuid;corr uuid;
BEGIN
 SELECT * INTO store FROM ventas_digitales.tiendas WHERE tenant_id=tenant
  AND empresa_id=p_empresa AND id=p_tienda FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Store not found' USING ERRCODE='P0002';END IF;
 IF plataforma.has_current_tenant_capability(
  'digital_sales.ecommerce','digital_sales.ecommerce.write',p_empresa,store.nodo_id) IS NOT TRUE
 OR NULLIF(current_setting('app.current_operation',true),'')
  IS DISTINCT FROM 'digital_sales.ecommerce.configure' THEN
  RAISE EXCEPTION 'Store domain configuration denied' USING ERRCODE='42501';END IF;
 IF store.estado<>'DRAFT' THEN
  RAISE EXCEPTION 'Only a draft store can change its domain' USING ERRCODE='55000';END IF;
 IF store.version<>p_version OR p_tipo NOT IN('MANAGED_SUBDOMAIN','CUSTOM')
 OR lower(btrim(p_dominio))!~'^[a-z0-9][a-z0-9.-]{1,251}[a-z0-9]$'
 OR position('.' IN p_dominio)=0 THEN
  RAISE EXCEPTION 'Invalid store domain request' USING ERRCODE='22023';END IF;
 UPDATE ventas_digitales.tienda_dominios SET principal=false,actualizado_en=transaction_timestamp(),
  version=version+1 WHERE tenant_id=tenant AND empresa_id=p_empresa AND tienda_id=p_tienda
  AND principal AND dominio<>lower(btrim(p_dominio));
 INSERT INTO ventas_digitales.tienda_dominios(
  tenant_id,empresa_id,tienda_id,dominio,tipo,estado,principal)
 VALUES(tenant,p_empresa,p_tienda,lower(btrim(p_dominio)),p_tipo,'DNS_PENDING',true)
 ON CONFLICT(tenant_id,empresa_id,tienda_id,dominio) DO UPDATE SET
  tipo=EXCLUDED.tipo,estado=CASE WHEN tienda_dominios.estado='FAILED' THEN 'DNS_PENDING'
   ELSE tienda_dominios.estado END,principal=true,ultimo_error=NULL,
  actualizado_en=transaction_timestamp(),version=tienda_dominios.version+1
 RETURNING id INTO domain_id;
 UPDATE ventas_digitales.tiendas SET dominio=lower(btrim(p_dominio)),version=version+1,
  actualizado_en=transaction_timestamp() WHERE id=p_tienda;
 corr:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,
  entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.4.2-ecommerce','tienda_dominio',domain_id,
  'digital_sales.ecommerce.domain.request',corr,
  jsonb_build_object('company_id',p_empresa,'store_id',p_tienda,'domain',lower(btrim(p_dominio)),'type',p_tipo));
 RETURN (ventas_digitales.tienda_dominios_leer(p_empresa,p_tienda)->0);
END $$;

REVOKE ALL ON FUNCTION ventas_digitales.tienda_dominios_leer(uuid,uuid),
 ventas_digitales.tienda_dominio_solicitar(uuid,uuid,text,text,bigint),
 ventas_digitales.tienda_dominio_retirado_antes_de_borrar() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ventas_digitales.tienda_dominios_leer(uuid,uuid),
 ventas_digitales.tienda_dominio_solicitar(uuid,uuid,text,text,bigint) TO mastererp_app;
