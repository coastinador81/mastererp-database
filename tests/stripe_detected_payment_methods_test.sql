BEGIN;
DO $$
DECLARE publication text;checkout text;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM information_schema.columns WHERE table_schema='integraciones'
  AND table_name='proveedor_onboardings' AND column_name='payment_methods' AND data_type='jsonb') THEN
  RAISE EXCEPTION 'Detected Stripe payment methods column missing';END IF;
 IF to_regprocedure('integraciones.proveedor_metodos_actualizar(text,jsonb)') IS NULL THEN
  RAISE EXCEPTION 'Stripe payment-method refresh function missing';END IF;
 publication:=pg_get_functiondef(
  'ventas_digitales.proveedores_pago_publicables(uuid)'::regprocedure);
 checkout:=pg_get_functiondef('integraciones.stripe_metodos_tienda(text)'::regprocedure);
 IF position('current.payment_methods' IN publication)=0 THEN
  RAISE EXCEPTION 'Ecommerce still publishes a static Stripe catalogue';END IF;
 IF position('available_codes' IN checkout)=0 THEN
  RAISE EXCEPTION 'Checkout does not constrain selection to detected methods';END IF;
 IF has_function_privilege('public','integraciones.proveedor_metodos_actualizar(text,jsonb)','EXECUTE') THEN
  RAISE EXCEPTION 'Stripe payment-method refresh exposed to PUBLIC';END IF;
END $$;
ROLLBACK;
