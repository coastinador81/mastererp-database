-- Include both currency values in the delivery conflict so stale checkout
-- state can be distinguished from a delivery quote configuration problem.
DO $transition$
DECLARE
 definition text;
 signature regprocedure:=
  'ventas_digitales.checkout_metodo_entrega_crear(text,text,text,jsonb,jsonb,uuid,jsonb,character varying,uuid)'::regprocedure;
 old_fragment text:=$old$RAISE EXCEPTION 'Delivery quote currency mismatch' USING ERRCODE='23514';$old$;
 new_fragment text:=$new$RAISE EXCEPTION 'Delivery quote currency mismatch (quote currency %, order currency %)',
   quote->>'currency',order_row.moneda::text USING ERRCODE='23514';$new$;
BEGIN
 definition:=pg_get_functiondef(signature);
 IF position('Delivery quote currency mismatch (quote currency %' IN definition)>0 THEN RETURN; END IF;
 IF position(old_fragment IN definition)=0 THEN
  RAISE EXCEPTION 'Unexpected checkout currency guard'; END IF;
 definition:=replace(definition,old_fragment,new_fragment);
 EXECUTE definition;
END $transition$;
