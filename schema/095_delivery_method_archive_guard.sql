CREATE OR REPLACE FUNCTION transporte.metodo_entrega_archivado_inmutable()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,transporte,pg_temp AS $$
BEGIN
 IF OLD.archivado_en IS NOT NULL THEN
  RAISE EXCEPTION 'Archived delivery methods are immutable' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS metodo_entrega_archivado_inmutable ON transporte.metodos_entrega;
CREATE TRIGGER metodo_entrega_archivado_inmutable
BEFORE UPDATE ON transporte.metodos_entrega
FOR EACH ROW EXECUTE FUNCTION transporte.metodo_entrega_archivado_inmutable();

REVOKE ALL ON FUNCTION transporte.metodo_entrega_archivado_inmutable() FROM PUBLIC,mastererp_app;
