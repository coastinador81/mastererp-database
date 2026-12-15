-- The existing transfer method also supports international account instructions.
CREATE OR REPLACE FUNCTION ventas_digitales.transferencia_bancaria_snapshot(p_recipient jsonb,p_payment jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
BEGIN
 IF p_recipient->>'schemaVersion' IS DISTINCT FROM '2'
  OR jsonb_typeof(p_recipient->'accountHolder') IS DISTINCT FROM 'string'
  OR length(btrim(p_recipient->>'accountHolder')) NOT BETWEEN 2 AND 120
  OR jsonb_typeof(p_recipient->'accountDetails') IS DISTINCT FROM 'string'
  OR length(btrim(p_recipient->>'accountDetails')) NOT BETWEEN 5 AND 1500
  OR jsonb_typeof(p_recipient->'bankAddress') IS DISTINCT FROM 'string' OR length(p_recipient->>'bankAddress')>500
  OR jsonb_typeof(p_recipient->'customerInformation') IS DISTINCT FROM 'string' OR length(p_recipient->>'customerInformation')>1000
  OR jsonb_typeof(p_recipient->'showOnConfirmation') IS DISTINCT FROM 'boolean'
  OR (p_payment->'reference' IS NOT NULL AND p_payment->'reference'<>'null'::jsonb
      AND (jsonb_typeof(p_payment->'reference')<>'string' OR length(p_payment->>'reference')>80)) THEN
  RAISE EXCEPTION 'Invalid international bank transfer details' USING ERRCODE='22023';
 END IF;
 RETURN jsonb_build_object('method','transfer','format','bank-transfer-v2','status','PENDING_VERIFICATION',
  'reference',p_payment->>'reference','recipient',p_recipient);
END $$;
REVOKE ALL ON FUNCTION ventas_digitales.transferencia_bancaria_snapshot(jsonb,jsonb) FROM PUBLIC;

DO $transition$
DECLARE definition text; signature regprocedure; old_body text; new_body text;
 old_reference text:=$old$payment_method IN ('mobile','transfer') AND COALESCE(payment_reference,'')!~'^[0-9]{4,40}$'$old$;
BEGIN
 old_body:=$old$  IF COALESCE((store.configuracion->'payments'->>(CASE payment_method WHEN 'mobile' THEN 'pago-movil' ELSE 'transferencia' END))::boolean,false)=false
   OR jsonb_typeof(payment_recipient)<>'object'
   OR length(COALESCE(payment_recipient->>'document',''))<4
   OR length(COALESCE(payment_recipient->>'bankCode',''))<3
   OR (payment_method='mobile' AND length(COALESCE(payment_recipient->>'phone',''))<7)
   OR (payment_method='transfer' AND length(COALESCE(payment_recipient->>'accountNumber',''))<8)
  THEN RAISE EXCEPTION 'Payment method unavailable' USING ERRCODE='22023';END IF;
  payment_snapshot:=jsonb_build_object('method',payment_method,'status','PENDING_VERIFICATION',
   'reference',payment_reference,'recipient',payment_recipient);$old$;
 new_body:=$new$  IF p_pago->>'format'='bank-transfer-v2' THEN
   IF payment_method<>'transfer' OR store.configuracion->'payments'->'transferencia' IS DISTINCT FROM 'true'::jsonb THEN
    RAISE EXCEPTION 'Payment method unavailable' USING ERRCODE='22023'; END IF;
   payment_snapshot:=ventas_digitales.transferencia_bancaria_snapshot(payment_recipient,p_pago);
  ELSE
$new$ || old_body || $new$
  END IF;$new$;
 FOREACH signature IN ARRAY ARRAY[
  'ventas_digitales.checkout_crear(text,text,text,jsonb,jsonb,text,jsonb,character varying)'::regprocedure,
  'ventas_digitales.checkout_crear(text,text,text,jsonb,jsonb,text,jsonb,character varying,uuid)'::regprocedure
 ] LOOP
  definition:=pg_get_functiondef(signature);
  IF position('ventas_digitales.transferencia_bancaria_snapshot(payment_recipient,p_pago)' IN definition)>0 THEN CONTINUE; END IF;
  IF position(old_body IN definition)=0 OR position(old_reference IN definition)=0 THEN
   RAISE EXCEPTION 'Unexpected checkout definition for international bank transfer: %',signature;
  END IF;
  definition:=replace(definition,old_reference,old_reference || $new$ AND COALESCE(p_pago->>'format','')<>'bank-transfer-v2'$new$);
  definition:=replace(definition,old_body,new_body);
  IF position($response$'reservation_ref',reservation_id)$response$ IN definition)=0 THEN
   RAISE EXCEPTION 'Unexpected checkout response for bank instructions'; END IF;
  definition:=replace(definition,$response$'reservation_ref',reservation_id)$response$,
   $response$'reservation_ref',reservation_id,'payment',payment_snapshot)$response$);
  EXECUTE definition;
 END LOOP;
END $transition$;
