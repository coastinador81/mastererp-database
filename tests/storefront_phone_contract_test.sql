BEGIN;
DO $$
DECLARE definition text;
BEGIN
 definition:=pg_get_functiondef('ventas_digitales.cliente_perfil_actualizar(text,text,text,text,text,date,text)'::regprocedure);
 IF position('[1-9][0-9]{6,14}' IN definition)=0
 OR position('digital_sales.storefront.customer.write' IN definition)=0
 OR position('ventas_digitales.cliente_contexto' IN definition)=0 THEN
  RAISE EXCEPTION 'International phone contract or authorization missing'; END IF;
 -- The isolated phone batch must leave the deployed settlement correction intact.
 definition:=pg_get_functiondef('ventas_digitales.checkout_crear(text,text,text,jsonb,jsonb,text,jsonb,character varying,uuid)'::regprocedure);
 IF position('Canonical settlement precision: preserve unit prices' IN definition)=0 THEN
  RAISE EXCEPTION 'Checkout precision 191 was lost or has not been applied'; END IF;
 IF NOT has_function_privilege('mastererp_app','ventas_digitales.cliente_perfil_actualizar(text,text,text,text,text,date,text)','EXECUTE') THEN
  RAISE EXCEPTION 'Profile command permission missing'; END IF;
END $$;
ROLLBACK;
