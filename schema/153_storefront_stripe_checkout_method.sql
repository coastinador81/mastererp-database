-- Forward transition for databases where checkout_crear was installed before Stripe support.
DO $transition$
DECLARE definition text;signature regprocedure:=
 'ventas_digitales.checkout_crear(text,text,text,jsonb,jsonb,text,jsonb,character varying,uuid)'::regprocedure;
BEGIN
 definition:=pg_get_functiondef(signature);
 -- Migration 169 extends the Stripe checkout with PayPal. Preserve that newer
 -- definition when the operations batch is reapplied; never downgrade it.
 IF position($paypal$payment_method NOT IN ('cash','pos','mobile','transfer','custom','stripe','paypal')$paypal$ IN definition)>0
 AND (position($paypal$payment_method NOT IN ('cash','pos','stripe','paypal')$paypal$ IN definition)>0
  OR (position($manual$payment_method IN ('mobile','transfer') AND COALESCE(payment_reference,'')$manual$ IN definition)>0
   AND position('ventas_digitales.pago_manual_declaracion(custom_method,p_pago)' IN definition)>0))
 AND position($paypal$ELSIF payment_method='stripe' THEN$paypal$ IN definition)>0
 AND position($paypal$integraciones.paypal_tienda_disponible(store.id)$paypal$ IN definition)>0 THEN
  RETURN;
 END IF;
 IF position($new$payment_method NOT IN ('cash','pos','mobile','transfer','custom','stripe')$new$ IN definition)>0 THEN
  RETURN;
 END IF;
 IF position($old$payment_method NOT IN ('cash','pos','mobile','transfer','custom')$old$ IN definition)=0
 OR position($old$IF payment_method='cash' THEN$old$ IN definition)=0 THEN
  RAISE EXCEPTION 'Unexpected checkout_crear definition';
 END IF;
 definition:=replace(definition,
  $old$payment_method NOT IN ('cash','pos','mobile','transfer','custom')$old$,
  $new$payment_method NOT IN ('cash','pos','mobile','transfer','custom','stripe')$new$);
 definition:=replace(definition,
  $old$payment_method NOT IN ('cash','pos') AND COALESCE(payment_reference,'')$old$,
  $new$payment_method NOT IN ('cash','pos','stripe') AND COALESCE(payment_reference,'')$new$);
 definition:=replace(definition,$old$IF payment_method='cash' THEN$old$,
  $stripe$IF payment_method='stripe' THEN
  IF COALESCE(store.configuracion->'paymentProviders'->'stripe'->>'enabled','false')<>'true' THEN
   RAISE EXCEPTION 'Payment method unavailable' USING ERRCODE='22023';END IF;
  payment_snapshot:=jsonb_build_object('method','stripe','status','PENDING_PAYMENT','provider','stripe');
 ELSIF payment_method='cash' THEN$stripe$);
 EXECUTE definition;
END $transition$;
