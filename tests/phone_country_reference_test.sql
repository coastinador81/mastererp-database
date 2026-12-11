BEGIN;
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE reference jsonb;
BEGIN
 reference:=catalogo.paises_telefono_leer();
 IF jsonb_array_length(reference->'items')<>245 THEN RAISE EXCEPTION 'Incomplete telephone country reference'; END IF;
 IF (SELECT count(*) FROM jsonb_array_elements(reference->'items') item
     WHERE item->>'country' IN ('US','CA') AND item->>'callingCode'='1')<>2 THEN
  RAISE EXCEPTION 'Shared calling codes must retain distinct countries';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(reference->'items') item
     WHERE item->>'country'='PT' AND item->>'callingCode'='351') THEN RAISE EXCEPTION 'Portugal missing'; END IF;
 IF has_table_privilege('mastererp_app','catalogo.paises_telefono','INSERT,UPDATE,DELETE') THEN
  RAISE EXCEPTION 'Application can mutate global reference';
 END IF;
END $$;
ROLLBACK;
