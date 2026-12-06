-- Pickup node coordinates may be stored as JSON numbers or numeric strings.
-- Normalize both forms before the shared checkout validates its delivery data.
DO $transition$
DECLARE
 definition text;
 signature regprocedure:=
  'ventas_digitales.checkout_pickup_crear(text,text,text,jsonb,uuid,jsonb,character varying,uuid)'::regprocedure;
 old_fragment text:=$old$AND jsonb_typeof(node.ubicacion->'latitude')='number'
  AND (node.ubicacion->>'latitude')::numeric BETWEEN -90 AND 90
  AND jsonb_typeof(node.ubicacion->'longitude')='number'
  AND (node.ubicacion->>'longitude')::numeric BETWEEN -180 AND 180;$old$;
 new_fragment text:=$new$AND CASE WHEN COALESCE(node.ubicacion->>'latitude','') ~ '^-?[0-9]{1,3}([.][0-9]{1,10})?$'
    THEN (node.ubicacion->>'latitude')::numeric END BETWEEN -90 AND 90
  AND CASE WHEN COALESCE(node.ubicacion->>'longitude','') ~ '^-?[0-9]{1,3}([.][0-9]{1,10})?$'
    THEN (node.ubicacion->>'longitude')::numeric END BETWEEN -180 AND 180;$new$;
BEGIN
 definition:=pg_get_functiondef(signature);
 IF position('^-?[0-9]{1,3}([.][0-9]{1,10})?$' IN definition)>0 THEN RETURN; END IF;
 IF position(old_fragment IN definition)=0 THEN
  RAISE EXCEPTION 'Unexpected pickup coordinate validation';
 END IF;
 definition:=replace(definition,old_fragment,new_fragment);
 EXECUTE definition;
END $transition$;
