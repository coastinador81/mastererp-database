-- Extend the existing custom manual method; no provider integration or paid state.
CREATE OR REPLACE FUNCTION ventas_digitales.pago_manual_declaracion(p_method jsonb,p_payment jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
DECLARE
 definitions jsonb:=COALESCE(p_method->'fields','[]'::jsonb);
 values_json jsonb:=COALESCE(p_payment->'fields','{}'::jsonb);
 reference_value text:=p_payment->>'reference';
 reference_format text:=COALESCE(p_method->>'referenceFormat','numeric');
 field jsonb; field_id text; value_text text; seen text[]:=ARRAY[]::text[];
BEGIN
 IF jsonb_typeof(definitions) IS DISTINCT FROM 'array' OR jsonb_typeof(values_json) IS DISTINCT FROM 'object'
  OR reference_format NOT IN ('numeric','text') OR length(COALESCE(reference_value,'')) NOT BETWEEN 4 AND 40
  OR (reference_format='numeric' AND reference_value!~'^[0-9]{4,40}$')
  OR (reference_format='text' AND reference_value!~'^[A-Za-z0-9][A-Za-z0-9 ._/-]{3,39}$') THEN
  RAISE EXCEPTION 'Invalid manual payment declaration' USING ERRCODE='22023';
 END IF;
 IF jsonb_array_length(definitions)>5 OR (SELECT count(*) FROM jsonb_object_keys(values_json))>5 THEN
  RAISE EXCEPTION 'Too many manual payment fields' USING ERRCODE='22023';
 END IF;
 FOR field IN SELECT value FROM jsonb_array_elements(definitions) LOOP
  field_id:=field->>'id';
  IF jsonb_typeof(field) IS DISTINCT FROM 'object' OR COALESCE(field_id,'')!~'^[a-z][a-z0-9_]{0,29}$'
   OR field_id=ANY(seen) OR jsonb_typeof(field->'label') IS DISTINCT FROM 'string'
   OR length(btrim(field->>'label')) NOT BETWEEN 2 AND 60
   OR COALESCE(field->>'type','') NOT IN ('text','tel') OR jsonb_typeof(field->'required') IS DISTINCT FROM 'boolean' THEN
   RAISE EXCEPTION 'Invalid manual payment field' USING ERRCODE='22023';
  END IF;
  seen:=array_append(seen,field_id);
  IF values_json ? field_id AND jsonb_typeof(values_json->field_id) IS DISTINCT FROM 'string' THEN
   RAISE EXCEPTION 'Invalid manual payment value' USING ERRCODE='22023';
  END IF;
  value_text:=btrim(COALESCE(values_json->>field_id,''));
  IF length(COALESCE(values_json->>field_id,''))>120 OR value_text~'[[:cntrl:]]'
   OR (field->'required'='true'::jsonb AND value_text='')
   OR (field->>'type'='tel' AND value_text<>'' AND value_text!~'^\+[1-9][0-9]{6,14}$') THEN
   RAISE EXCEPTION 'Invalid manual payment value' USING ERRCODE='22023';
  END IF;
 END LOOP;
 IF EXISTS(SELECT 1 FROM jsonb_object_keys(values_json) AS keys(key) WHERE NOT key=ANY(seen)) THEN
  RAISE EXCEPTION 'Unknown manual payment field' USING ERRCODE='22023';
 END IF;
 RETURN jsonb_build_object('fields',values_json,'fieldDefinitions',definitions,'referenceFormat',reference_format);
END $$;
REVOKE ALL ON FUNCTION ventas_digitales.pago_manual_declaracion(jsonb,jsonb) FROM PUBLIC;

-- Guarded upgrade of the current canonical function, preserving precision, PayPal,
-- tenant checks, stock reservation, idempotency and existing manual snapshots.
DO $transition$
DECLARE
 definition text; signature regprocedure; old_reference text;
 old_snapshot text:=$old$'instructions',btrim(custom_method->>'instructions'));$old$;
BEGIN
 -- Keep the historical eight-argument entry point compatible as well as the
 -- node-aware entry point used by the API. Never replace the whole function.
 FOREACH signature IN ARRAY ARRAY[
  'ventas_digitales.checkout_crear(text,text,text,jsonb,jsonb,text,jsonb,character varying)'::regprocedure,
  'ventas_digitales.checkout_crear(text,text,text,jsonb,jsonb,text,jsonb,character varying,uuid)'::regprocedure
 ] LOOP
  definition:=pg_get_functiondef(signature);
  IF position('ventas_digitales.pago_manual_declaracion(custom_method,p_pago)' IN definition)>0 THEN CONTINUE; END IF;
  old_reference:=CASE WHEN position($guard$payment_method NOT IN ('cash','pos','stripe','paypal') AND COALESCE(payment_reference,'')$guard$ IN definition)>0
   THEN $guard$payment_method NOT IN ('cash','pos','stripe','paypal') AND COALESCE(payment_reference,'')$guard$
   ELSE $guard$payment_method NOT IN ('cash','pos') AND COALESCE(payment_reference,'')$guard$ END;
  IF position(old_reference IN definition)=0 OR position(old_snapshot IN definition)=0 THEN
   RAISE EXCEPTION 'Unexpected checkout definition for manual payments: %',signature;
  END IF;
  definition:=replace(definition,old_reference,$new$payment_method IN ('mobile','transfer') AND COALESCE(payment_reference,'')$new$);
  definition:=replace(definition,old_snapshot,$new$'instructions',btrim(custom_method->>'instructions')) || ventas_digitales.pago_manual_declaracion(custom_method,p_pago);$new$);
  EXECUTE definition;
 END LOOP;
END $transition$;
