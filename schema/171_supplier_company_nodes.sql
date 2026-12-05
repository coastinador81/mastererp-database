-- Finance supplier/node membership, company scoped; no backfill or implicit "all nodes".
ALTER TABLE administracion.perfiles_tercero
 ADD COLUMN IF NOT EXISTS nodos_version bigint NOT NULL DEFAULT 0 CHECK(nodos_version>=0);
CREATE TABLE IF NOT EXISTS administracion.proveedor_nodos (
 tenant_id uuid NOT NULL,empresa_id uuid NOT NULL,proveedor_id uuid NOT NULL,nodo_id uuid NOT NULL,
 dia_visita smallint NOT NULL CHECK(dia_visita BETWEEN 1 AND 7),
 rol text NOT NULL DEFAULT 'proveedor' CHECK(rol='proveedor'),
 PRIMARY KEY(tenant_id,empresa_id,proveedor_id,nodo_id),
 FOREIGN KEY(tenant_id,empresa_id,proveedor_id,rol)
  REFERENCES administracion.perfiles_tercero(tenant_id,empresa_id,tercero_id,rol),
 FOREIGN KEY(tenant_id,empresa_id,nodo_id) REFERENCES operaciones.nodos(tenant_id,empresa_id,id)
);
CREATE INDEX IF NOT EXISTS proveedor_nodos_nodo_idx ON administracion.proveedor_nodos(tenant_id,empresa_id,nodo_id,proveedor_id);
ALTER TABLE administracion.proveedor_nodos ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS proveedor_nodos_read ON administracion.proveedor_nodos;
CREATE POLICY proveedor_nodos_read ON administracion.proveedor_nodos FOR SELECT TO mastererp_app
 USING(tenant_id=plataforma.current_app_tenant_id() AND empresa_id=NULLIF(current_setting('app.current_company_id',true),'')::uuid
 AND plataforma.has_current_tenant_capability('erp.finance','administration.parties.read',empresa_id) IS TRUE);
REVOKE ALL ON administracion.proveedor_nodos FROM PUBLIC,mastererp_app;
GRANT SELECT ON administracion.proveedor_nodos TO mastererp_app;

CREATE OR REPLACE FUNCTION administracion.proveedor_nodos_leer(p_company uuid,p_supplier uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,organizacion,plataforma,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); ids jsonb; revision bigint;
BEGIN
 IF p_company IS DISTINCT FROM NULLIF(current_setting('app.current_company_id',true),'')::uuid OR plataforma.has_current_tenant_capability('erp.finance','administration.parties.read',p_company) IS NOT TRUE
 THEN RAISE EXCEPTION 'Supplier node read denied' USING ERRCODE='42501'; END IF;
 SELECT nodos_version INTO revision FROM administracion.perfiles_tercero
 WHERE tenant_id=tenant AND empresa_id=p_company AND tercero_id=p_supplier AND rol='proveedor';
 SELECT COALESCE(jsonb_agg(nodo_id ORDER BY nodo_id),'[]'::jsonb) INTO ids FROM administracion.proveedor_nodos
 WHERE tenant_id=tenant AND empresa_id=p_company AND proveedor_id=p_supplier;
 RETURN jsonb_build_object('nodo_ids',ids,'nodos_version',COALESCE(revision,0),'profile_version',(SELECT version FROM administracion.perfiles_tercero WHERE tenant_id=tenant AND empresa_id=p_company AND tercero_id=p_supplier AND rol='proveedor'),'nodos',(SELECT COALESCE(jsonb_agg(jsonb_build_object('id',a.nodo_id,'nombre',b.name,'dia_visita',a.dia_visita) ORDER BY b.name),'[]'::jsonb) FROM administracion.proveedor_nodos a JOIN organizacion.branches b ON (b.tenant_id,b.company_id,b.id)=(a.tenant_id,a.empresa_id,a.nodo_id) WHERE a.tenant_id=tenant AND a.empresa_id=p_company AND a.proveedor_id=p_supplier));
END $$;

CREATE OR REPLACE FUNCTION administracion.proveedor_nodos_guardar(
 p_company uuid,p_supplier uuid,p_nodes jsonb,p_expected bigint,p_key text DEFAULT NULL,p_days jsonb DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,operaciones,organizacion,plataforma,auditoria,pg_temp AS $$
DECLARE tenant uuid:=plataforma.current_app_tenant_id(); actor uuid:=plataforma.current_app_user_id();
 ids uuid[]; revision bigint; cache_key text; fingerprint text; operation text;
 cached plataforma.idempotency_keys%ROWTYPE; result jsonb; correlation uuid;
BEGIN
 operation:=current_setting('app.current_operation',true);
 correlation:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 IF p_company IS DISTINCT FROM NULLIF(current_setting('app.current_company_id',true),'')::uuid OR actor IS NULL OR tenant IS NULL OR correlation IS NULL OR operation IS NULL
 OR operation NOT IN ('administration.proveedor.create','administration.proveedor.update')
 OR plataforma.has_current_tenant_capability('erp.finance','administration.parties.write',p_company) IS NOT TRUE
 THEN RAISE EXCEPTION 'Supplier node write denied' USING ERRCODE='42501'; END IF;
 IF jsonb_typeof(p_nodes) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Supplier nodes required' USING ERRCODE='22023'; END IF;
 IF jsonb_array_length(p_nodes) NOT BETWEEN 1 AND 100 OR EXISTS(
 SELECT 1 FROM jsonb_array_elements(p_nodes) x WHERE jsonb_typeof(x)<>'string')
 THEN RAISE EXCEPTION 'Supplier nodes required' USING ERRCODE='22023'; END IF;
 SELECT array_agg(id ORDER BY id) INTO ids FROM (SELECT value::uuid id FROM jsonb_array_elements_text(p_nodes)) q;
 IF cardinality(ids)<>(SELECT count(DISTINCT id) FROM unnest(ids) id)
 THEN RAISE EXCEPTION 'Duplicate supplier nodes' USING ERRCODE='22023'; END IF;
 IF jsonb_typeof(p_days) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Node visit days required' USING ERRCODE='22023'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p_days))<>cardinality(ids) OR EXISTS(
 SELECT 1 FROM unnest(ids) id WHERE NOT(p_days ? id::text) OR COALESCE(p_days->>id::text,'') !~ '^[1-7]$')
 THEN RAISE EXCEPTION 'Invalid node visit days' USING ERRCODE='22023'; END IF;
 IF operation='administration.proveedor.create' THEN
  IF p_key IS NULL OR p_key !~ '^[A-Za-z0-9._:-]{1,128}$' THEN RAISE EXCEPTION 'Idempotency key required' USING ERRCODE='22023'; END IF;
  cache_key:=encode(sha256(convert_to(jsonb_build_array(actor,tenant,p_company,operation,'supplier.nodes',p_key)::text,'UTF8')),'hex');
  fingerprint:=encode(sha256(convert_to(jsonb_build_array(p_supplier,ids,p_days)::text,'UTF8')),'hex');
  PERFORM pg_advisory_xact_lock(hashtextextended(cache_key,0));
  SELECT * INTO cached FROM plataforma.idempotency_keys WHERE idempotency_key=cache_key;
  IF FOUND THEN
   IF cached.actor_user_id IS DISTINCT FROM actor OR cached.request_tenant_id IS DISTINCT FROM tenant
   OR cached.operation IS DISTINCT FROM operation OR cached.request_fingerprint IS DISTINCT FROM fingerprint
   OR cached.response_payload IS NULL THEN RAISE EXCEPTION 'Supplier nodes idempotency conflict' USING ERRCODE='23505'; END IF;
   RETURN cached.response_payload;
  END IF;
 END IF;
 SELECT nodos_version INTO revision FROM administracion.perfiles_tercero
 WHERE tenant_id=tenant AND empresa_id=p_company AND tercero_id=p_supplier AND rol='proveedor' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Supplier profile unavailable' USING ERRCODE='P0002'; END IF;
 IF (operation='administration.proveedor.update' AND (p_expected IS NULL OR p_expected<>revision))
 OR (operation='administration.proveedor.create' AND revision<>0)
 THEN RAISE EXCEPTION 'Supplier node version is stale' USING ERRCODE='40001'; END IF;
 -- Lock referenced nodes in stable order; reject foreign-company and inactive assignments.
 PERFORM n.id FROM operaciones.nodos n JOIN organizacion.branches b
 ON (b.tenant_id,b.company_id,b.id)=(n.tenant_id,n.empresa_id,n.id)
 WHERE n.tenant_id=tenant AND n.empresa_id=p_company AND n.id=ANY(ids) ORDER BY n.id FOR SHARE OF n,b;
 IF (SELECT count(*) FROM operaciones.nodos n JOIN organizacion.branches b
 ON (b.tenant_id,b.company_id,b.id)=(n.tenant_id,n.empresa_id,n.id)
 WHERE n.tenant_id=tenant AND n.empresa_id=p_company AND n.id=ANY(ids) AND n.estado='ACTIVE' AND b.status='active'
 AND plataforma.has_current_tenant_capability('erp.finance','administration.parties.write',p_company,n.id) IS TRUE)<>cardinality(ids)
 THEN RAISE EXCEPTION 'Supplier node unavailable or unauthorized' USING ERRCODE='42501'; END IF;
 DELETE FROM administracion.proveedor_nodos WHERE tenant_id=tenant AND empresa_id=p_company AND proveedor_id=p_supplier AND NOT(nodo_id=ANY(ids));
 INSERT INTO administracion.proveedor_nodos(tenant_id,empresa_id,proveedor_id,nodo_id,dia_visita)
 SELECT tenant,p_company,p_supplier,id,(p_days->>id::text)::smallint FROM unnest(ids) id
 ON CONFLICT(tenant_id,empresa_id,proveedor_id,nodo_id) DO UPDATE SET dia_visita=EXCLUDED.dia_visita;
 UPDATE administracion.perfiles_tercero SET nodos_version=nodos_version+1,version=version+1
 WHERE tenant_id=tenant AND empresa_id=p_company AND tercero_id=p_supplier AND rol='proveedor';
 result:=administracion.proveedor_nodos_leer(p_company,p_supplier);
 IF cache_key IS NOT NULL THEN
  INSERT INTO plataforma.idempotency_keys(idempotency_key,actor_user_id,operation,resource_id,request_fingerprint,request_tenant_id,response_payload)
  VALUES(cache_key,actor,operation,p_supplier,fingerprint,tenant,result);
 END IF;
 INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
 VALUES(tenant,actor,'2.2.1-administration','proveedor',p_supplier,'supplier.nodes.updated',correlation,
 jsonb_build_object('empresa_id',p_company,'nodos_asignados',cardinality(ids),'nodos_version',revision+1));
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION administracion.proveedor_nodos_leer(uuid,uuid),
 administracion.proveedor_nodos_guardar(uuid,uuid,jsonb,bigint,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION administracion.proveedor_nodos_leer(uuid,uuid),
 administracion.proveedor_nodos_guardar(uuid,uuid,jsonb,bigint,text,jsonb) TO mastererp_app;
