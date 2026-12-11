BEGIN;
DO $$
DECLARE decimals integer; actual numeric; units bigint; sample record; definition text;
BEGIN
 SELECT decimales INTO decimals FROM catalogo.monedas WHERE codigo='EUR';
 IF decimals IS DISTINCT FROM 2 THEN RAISE EXCEPTION 'Unexpected EUR precision'; END IF;
 FOR sample IN SELECT * FROM (VALUES
  (2.933333::numeric,1,2.93::numeric,293::bigint),
  (2.933333::numeric,2,5.87::numeric,587::bigint),
  (2.933333::numeric,3,8.80::numeric,880::bigint),
  (0.01::numeric,3,0.03::numeric,3::bigint)) v(unit_price,quantity,total,minor_units)
 LOOP
  actual:=round(sample.unit_price*sample.quantity,decimals);
  units:=integraciones.pago_unidades('STRIPE','EUR',actual);
  IF actual<>sample.total OR units<>sample.minor_units THEN
   RAISE EXCEPTION 'Incorrect settlement subtotal or provider units'; END IF;
 END LOOP;
 BEGIN
  PERFORM integraciones.pago_unidades('STRIPE','EUR',2.933333);
  RAISE EXCEPTION 'Fractional cents accepted';
 EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
 END;
 definition:=pg_get_functiondef('ventas_digitales.checkout_crear(text,text,text,jsonb,jsonb,text,jsonb,character varying,uuid)'::regprocedure);
 IF position('SELECT round(subtotal_value, currency.decimales)' IN definition)=0 THEN
  RAISE EXCEPTION 'Checkout settlement precision guard missing'; END IF;
 definition:=pg_get_functiondef('integraciones.stripe_checkout_iniciar(text,text,text,uuid,character varying)'::regprocedure);
 IF position('integraciones.pago_unidades' IN definition)=0 THEN
  RAISE EXCEPTION 'Provider exact settlement validation missing'; END IF;
END $$;
ROLLBACK;
