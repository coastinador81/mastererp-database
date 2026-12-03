-- Route published pickup methods through the dedicated pickup checkout contract.
DO $transition$
DECLARE definition text;signature regprocedure:=
 'ventas_digitales.checkout_metodo_entrega_crear(text,text,text,jsonb,jsonb,uuid,jsonb,character varying,uuid)'::regprocedure;
BEGIN
 definition:=pg_get_functiondef(signature);
 IF position('RETURN ventas_digitales.checkout_pickup_crear(' IN definition)>0 THEN RETURN;END IF;
 IF position($old$legacy_delivery:=CASE WHEN selected.tipo='PICKUP' THEN jsonb_build_object(
  'address',selected.ubicacion->>'address','latitude',selected.ubicacion->'latitude',
  'longitude',selected.ubicacion->'longitude','label','Punto de retiro') ELSE p_entrega END;$old$ IN definition)=0 THEN
  RAISE EXCEPTION 'Unexpected checkout_metodo_entrega_crear definition';
 END IF;
 definition:=replace(definition,$old$legacy_delivery:=CASE WHEN selected.tipo='PICKUP' THEN jsonb_build_object(
  'address',selected.ubicacion->>'address','latitude',selected.ubicacion->'latitude',
  'longitude',selected.ubicacion->'longitude','label','Punto de retiro') ELSE p_entrega END;$old$,
 $new$IF selected.tipo='PICKUP' THEN
  RETURN ventas_digitales.checkout_pickup_crear(
   p_issuer,p_subject,p_dominio,p_items,p_metodo,p_pago,p_idempotency_key,p_nodo);
 END IF;
 legacy_delivery:=p_entrega;$new$);
 EXECUTE definition;
END $transition$;
