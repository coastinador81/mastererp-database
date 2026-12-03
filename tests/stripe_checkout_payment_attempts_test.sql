BEGIN;
DO $$
DECLARE definition text;
BEGIN
 IF to_regclass('integraciones.proveedor_pago_intentos') IS NULL
 OR to_regclass('integraciones.proveedor_pago_eventos') IS NULL THEN
  RAISE EXCEPTION 'Stripe payment persistence missing';END IF;
 IF to_regprocedure('integraciones.stripe_checkout_iniciar(text,text,text,uuid,character varying)') IS NULL
 OR to_regprocedure('integraciones.stripe_checkout_sesion_adjuntar(uuid,text)') IS NULL
 OR to_regprocedure('integraciones.stripe_checkout_evento(text,text,text,text,timestamptz,text,bigint,text)') IS NULL
 OR to_regprocedure('integraciones.stripe_checkout_estado(text,text,uuid)') IS NULL THEN
  RAISE EXCEPTION 'Stripe payment functions missing';END IF;
 definition:=pg_get_functiondef(
  'ventas_digitales.checkout_crear(text,text,text,jsonb,jsonb,text,jsonb,character varying,uuid)'::regprocedure);
 IF position($source$payment_method='stripe'$source$ IN definition)=0
 OR position($source$'status','PENDING_PAYMENT'$source$ IN definition)=0 THEN
  RAISE EXCEPTION 'Storefront checkout does not create pending Stripe payments';END IF;
 IF has_table_privilege('mastererp_app','integraciones.proveedor_pago_intentos','SELECT')
 OR has_table_privilege('mastererp_app','integraciones.proveedor_pago_eventos','SELECT') THEN
  RAISE EXCEPTION 'Stripe payment tables exposed directly';END IF;
END $$;
ROLLBACK;
