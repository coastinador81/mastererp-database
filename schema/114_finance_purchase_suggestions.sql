-- Unpublished candidate: empty Finance-owned headers and lines, no fixtures/backfill.
CREATE TABLE IF NOT EXISTS administracion.sugerencias_compra (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 tenant_id uuid NOT NULL, empresa_id uuid NOT NULL, sucursal_id uuid NOT NULL,
 nodo_id uuid NOT NULL, fecha date NOT NULL,
 origen_tipo text NOT NULL CHECK(origen_tipo IN ('jefe_compras','operador_nodo')),
 generada_por text NOT NULL DEFAULT 'manual' CHECK(generada_por IN ('manual','sistema_inventario')),
 referencia_origen text NOT NULL CHECK(length(btrim(referencia_origen)) BETWEEN 1 AND 200),
 proveedor_id uuid NOT NULL, rol_proveedor text NOT NULL DEFAULT 'proveedor' CHECK(rol_proveedor='proveedor'),
 motivo text NOT NULL CHECK(length(btrim(motivo)) BETWEEN 1 AND 2000),
 responsable_id uuid REFERENCES plataforma.users(id),
 estado text NOT NULL DEFAULT 'pendiente' CHECK(estado IN ('pendiente','aprobada','cancelada')),
 solicitud_compra_id uuid, orden_compra_id uuid,
 creado_por uuid NOT NULL DEFAULT plataforma.current_app_user_id() REFERENCES plataforma.users(id),
 creado_en timestamptz NOT NULL DEFAULT transaction_timestamp(), version bigint NOT NULL DEFAULT 1 CHECK(version>0),
 UNIQUE(tenant_id,empresa_id,id), UNIQUE(tenant_id,empresa_id,referencia_origen),
 CHECK((estado='aprobada')=(orden_compra_id IS NOT NULL)),
 CHECK(estado<>'aprobada' OR responsable_id IS NOT NULL),
 CHECK(sucursal_id=nodo_id),
 CHECK((solicitud_compra_id IS NULL)=(orden_compra_id IS NULL)),
 FOREIGN KEY(tenant_id,empresa_id) REFERENCES organizacion.companies(tenant_id,id),
 FOREIGN KEY(tenant_id,empresa_id,sucursal_id) REFERENCES organizacion.branches(tenant_id,company_id,id),
 FOREIGN KEY(tenant_id,empresa_id,nodo_id) REFERENCES operaciones.nodos(tenant_id,empresa_id,id),
 FOREIGN KEY(tenant_id,proveedor_id,rol_proveedor) REFERENCES catalogo.roles_tercero(tenant_id,tercero_id,rol),
 FOREIGN KEY(tenant_id,empresa_id,solicitud_compra_id) REFERENCES administracion.documentos(tenant_id,empresa_id,id),
 FOREIGN KEY(tenant_id,empresa_id,orden_compra_id) REFERENCES administracion.documentos(tenant_id,empresa_id,id)
);
CREATE TABLE IF NOT EXISTS administracion.detalles_sugerencia_compra (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 tenant_id uuid NOT NULL, empresa_id uuid NOT NULL, sucursal_id uuid NOT NULL,
 sugerencia_id uuid NOT NULL, posicion integer NOT NULL CHECK(posicion BETWEEN 1 AND 100),
 producto_id uuid NOT NULL, producto_version bigint NOT NULL CHECK(producto_version>0),
 cantidad_sistema administracion.cantidad, cantidad_operador administracion.cantidad,
 cantidad_final administracion.cantidad NOT NULL,
 costo_unitario administracion.importe, moneda char(3) REFERENCES catalogo.monedas(codigo),
 snapshot_sistema jsonb NOT NULL DEFAULT '{}'::jsonb CHECK(jsonb_typeof(snapshot_sistema)='object'),
 creado_por uuid NOT NULL DEFAULT plataforma.current_app_user_id() REFERENCES plataforma.users(id),
 creado_en timestamptz NOT NULL DEFAULT transaction_timestamp(), version bigint NOT NULL DEFAULT 1 CHECK(version>0),
 UNIQUE(tenant_id,empresa_id,id), UNIQUE(tenant_id,empresa_id,sugerencia_id,producto_id),
 UNIQUE(tenant_id,empresa_id,sugerencia_id,posicion),
 FOREIGN KEY(tenant_id,empresa_id) REFERENCES organizacion.companies(tenant_id,id),
 FOREIGN KEY(tenant_id,empresa_id,sucursal_id) REFERENCES organizacion.branches(tenant_id,company_id,id),
 FOREIGN KEY(tenant_id,empresa_id,sugerencia_id) REFERENCES administracion.sugerencias_compra(tenant_id,empresa_id,id),
 FOREIGN KEY(tenant_id,producto_id) REFERENCES catalogo.productos(tenant_id,id)
);
CREATE INDEX IF NOT EXISTS sugerencias_compra_bandeja_idx ON administracion.sugerencias_compra(tenant_id,empresa_id,fecha DESC,id);
CREATE INDEX IF NOT EXISTS sugerencias_compra_nodo_idx ON administracion.sugerencias_compra(tenant_id,empresa_id,nodo_id,estado,id);

CREATE OR REPLACE FUNCTION administracion.proteger_sugerencia_compra() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,administracion,plataforma,pg_temp AS $$
BEGIN
 IF TG_TABLE_NAME='sugerencias_compra' THEN
  IF TG_OP='UPDATE' AND (OLD.estado<>'pendiente' OR
   (NEW.nodo_id,NEW.fecha,NEW.origen_tipo,NEW.generada_por,NEW.referencia_origen,NEW.proveedor_id)
   IS DISTINCT FROM (OLD.nodo_id,OLD.fecha,OLD.origen_tipo,OLD.generada_por,OLD.referencia_origen,OLD.proveedor_id)) THEN
   RAISE EXCEPTION 'Suggestion identity or terminal state is immutable' USING ERRCODE='23514'; END IF;
  IF NEW.responsable_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM plataforma.user_tenants ut JOIN plataforma.users u ON u.id=ut.user_id
   WHERE ut.tenant_id=NEW.tenant_id AND ut.user_id=NEW.responsable_id AND ut.status='active' AND u.status='active') THEN
   RAISE EXCEPTION 'Responsible user must be an active tenant member' USING ERRCODE='23503'; END IF;
  IF NEW.orden_compra_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM administracion.documentos d JOIN administracion.documentos o
   ON (o.tenant_id,o.empresa_id,o.id)=(d.tenant_id,d.empresa_id,d.documento_origen_id)
   WHERE (d.tenant_id,d.empresa_id,d.id)=(NEW.tenant_id,NEW.empresa_id,NEW.orden_compra_id)
   AND d.clase='orden_compra' AND o.clase='solicitud_compra' AND o.id=NEW.solicitud_compra_id
   AND d.tercero_id=NEW.proveedor_id AND o.tercero_id=NEW.proveedor_id) THEN
   RAISE EXCEPTION 'Compatible request and purchase order required' USING ERRCODE='23503'; END IF;
 ELSE
  IF NOT EXISTS(SELECT 1 FROM administracion.sugerencias_compra s WHERE
   (s.tenant_id,s.empresa_id,s.id)=(NEW.tenant_id,NEW.empresa_id,NEW.sugerencia_id) AND s.estado='pendiente') THEN
   RAISE EXCEPTION 'Suggestion is not editable' USING ERRCODE='55000'; END IF;
  IF TG_OP='UPDATE' AND (NEW.sugerencia_id,NEW.posicion,NEW.producto_id,NEW.producto_version,
    NEW.cantidad_sistema,NEW.cantidad_operador,NEW.snapshot_sistema,NEW.costo_unitario,NEW.moneda)
   IS DISTINCT FROM (OLD.sugerencia_id,OLD.posicion,OLD.producto_id,OLD.producto_version,
    OLD.cantidad_sistema,OLD.cantidad_operador,OLD.snapshot_sistema,OLD.costo_unitario,OLD.moneda) THEN
   RAISE EXCEPTION 'Original proposals and cost snapshot are immutable' USING ERRCODE='23514'; END IF;
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION administracion.proteger_sugerencia_compra() FROM PUBLIC,mastererp_app;
DO $$ DECLARE name text; BEGIN
 FOREACH name IN ARRAY ARRAY['sugerencias_compra','detalles_sugerencia_compra'] LOOP
  EXECUTE format('ALTER TABLE administracion.%I ENABLE ROW LEVEL SECURITY',name);
  EXECUTE format('REVOKE ALL ON administracion.%I FROM PUBLIC,mastererp_app',name);
  EXECUTE format('GRANT SELECT ON administracion.%I TO mastererp_app',name);
  EXECUTE format('DROP POLICY IF EXISTS lectura_autorizada ON administracion.%I',name);
  EXECUTE format('CREATE POLICY lectura_autorizada ON administracion.%I FOR SELECT TO mastererp_app USING (tenant_id=plataforma.current_app_tenant_id() AND plataforma.has_current_tenant_capability(''erp.finance'',''administration.purchases.read'',empresa_id,sucursal_id))',name);
  EXECUTE format('DROP TRIGGER IF EXISTS proteger ON administracion.%I',name);
  EXECUTE format('CREATE TRIGGER proteger BEFORE INSERT OR UPDATE OR DELETE ON administracion.%I FOR EACH ROW EXECUTE FUNCTION administracion.proteger_fila()',name);
  EXECUTE format('DROP TRIGGER IF EXISTS conservar_recomendacion ON administracion.%I',name);
  EXECUTE format('CREATE TRIGGER conservar_recomendacion BEFORE INSERT OR UPDATE ON administracion.%I FOR EACH ROW EXECUTE FUNCTION administracion.proteger_sugerencia_compra()',name);
  EXECUTE format('DROP TRIGGER IF EXISTS auditar ON administracion.%I',name);
  EXECUTE format('CREATE TRIGGER auditar AFTER INSERT OR UPDATE OR DELETE ON administracion.%I FOR EACH ROW EXECUTE FUNCTION administracion.auditar_fila()',name);
 END LOOP;
END $$;
