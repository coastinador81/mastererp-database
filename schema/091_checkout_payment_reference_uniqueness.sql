-- Una referencia reportada identifica un único pago dentro de una empresa.
-- Se reserva al crear el pedido, antes de la revisión de Finanzas, y la PK
-- hace que la regla sea segura también para checkouts concurrentes.
CREATE TABLE IF NOT EXISTS administracion.referencias_pago_reportadas(
 tenant_id uuid NOT NULL,
 empresa_id uuid NOT NULL,
 referencia text NOT NULL,
 pedido_id uuid NOT NULL,
 creado_en timestamptz NOT NULL DEFAULT transaction_timestamp(),
 PRIMARY KEY(tenant_id,empresa_id,referencia),
 FOREIGN KEY(tenant_id,empresa_id,pedido_id)
  REFERENCES operaciones.pedidos(tenant_id,empresa_id,id)
);

ALTER TABLE administracion.referencias_pago_reportadas ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON administracion.referencias_pago_reportadas FROM PUBLIC,mastererp_app;

-- Los pedidos históricos se conservan. Si ya existen duplicados, el primero
-- pasa a ser el propietario canónico de la referencia.
INSERT INTO administracion.referencias_pago_reportadas(
 tenant_id,empresa_id,referencia,pedido_id,creado_en)
SELECT DISTINCT ON (tenant_id,empresa_id,btrim(pago_snapshot->>'reference'))
 tenant_id,empresa_id,btrim(pago_snapshot->>'reference'),id,creado_en
FROM operaciones.pedidos
WHERE NULLIF(btrim(pago_snapshot->>'reference'),'') IS NOT NULL
ORDER BY tenant_id,empresa_id,btrim(pago_snapshot->>'reference'),creado_en,id
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION administracion.referencia_pago_reportada_guard()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,administracion,pg_temp AS $$
DECLARE payment_reference text:=NULLIF(btrim(NEW.pago_snapshot->>'reference'),'');
BEGIN
 IF payment_reference IS NULL THEN RETURN NEW; END IF;
 INSERT INTO administracion.referencias_pago_reportadas(
  tenant_id,empresa_id,referencia,pedido_id)
 VALUES(NEW.tenant_id,NEW.empresa_id,payment_reference,NEW.id);
 RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS pedidos_referencia_pago_reportada_guard ON operaciones.pedidos;
CREATE TRIGGER pedidos_referencia_pago_reportada_guard
 AFTER INSERT ON operaciones.pedidos FOR EACH ROW
 EXECUTE FUNCTION administracion.referencia_pago_reportada_guard();

REVOKE ALL ON FUNCTION administracion.referencia_pago_reportada_guard() FROM PUBLIC;
