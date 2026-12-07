-- Accept the current and historical names of verified manual payments.
DO $transition$
DECLARE
 signature regprocedure:='operaciones.pedido_transicionar(uuid,uuid,bigint,text,text,text)'::regprocedure;
 definition text;
 old_rule text:=$old$AND NOT (
  current.pago_snapshot->>'method' IN ('cash','pos') AND current.pago_snapshot->>'status'='PENDING_COLLECTION'
  OR current.pago_snapshot->>'method' IN ('mobile_payment','bank_transfer','custom') AND current.pago_snapshot->>'status'='VALIDATED')$old$;
 new_rule text:=$new$AND (
  current.pago_snapshot->>'method' IN ('cash','pos') AND current.pago_snapshot->>'status'='PENDING_COLLECTION'
  OR current.pago_snapshot->>'method' IN ('mobile','transfer','mobile_payment','bank_transfer','custom')
     AND current.pago_snapshot->>'status'='VALIDATED'
  OR current.pago_snapshot->>'method' IN ('stripe','paypal') AND current.pago_snapshot->>'status'='PAID'
 ) IS NOT TRUE$new$;
BEGIN
 definition:=pg_get_functiondef(signature);
 IF position(new_rule IN definition)>0 THEN RETURN;END IF;
 IF position(old_rule IN definition)=0 THEN
  RAISE EXCEPTION 'Unexpected order confirmation payment rule';
 END IF;
 EXECUTE replace(definition,old_rule,new_rule);
END $transition$;
