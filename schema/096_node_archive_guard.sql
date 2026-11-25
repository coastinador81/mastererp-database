CREATE OR REPLACE FUNCTION operaciones.nodo_archivado_inmutable()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,operaciones,pg_temp AS $$
BEGIN
 IF OLD.estado='ARCHIVED' THEN
  RAISE EXCEPTION 'Archived nodes are immutable' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS nodo_archivado_inmutable ON operaciones.nodos;
CREATE TRIGGER nodo_archivado_inmutable
BEFORE UPDATE ON operaciones.nodos
FOR EACH ROW EXECUTE FUNCTION operaciones.nodo_archivado_inmutable();

REVOKE ALL ON FUNCTION operaciones.nodo_archivado_inmutable() FROM PUBLIC,mastererp_app;
