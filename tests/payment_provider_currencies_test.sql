BEGIN;
DO $$ BEGIN
 IF integraciones.pago_unidades('STRIPE','USD',12.99)<>1299
 OR integraciones.pago_unidades('STRIPE','JPY',1299)<>1299
 OR integraciones.pago_unidades('PAYPAL','JPY',1299)<>1299
 OR integraciones.pago_unidades('STRIPE','HUF',12.99)<>1299
 OR integraciones.pago_unidades('PAYPAL','HUF',1299)<>1299
 OR integraciones.pago_unidades('STRIPE','ISK',12)<>1200
 OR integraciones.pago_unidades('STRIPE','KWD',12.99)<>12990 THEN
  RAISE EXCEPTION 'Incorrect provider denomination';END IF;
 BEGIN PERFORM integraciones.pago_unidades('PAYPAL','JPY',12.99);
  RAISE EXCEPTION 'Fractional JPY accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM integraciones.pago_unidades('STRIPE','ISK',12.99);
  RAISE EXCEPTION 'Fractional ISK accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM integraciones.pago_unidades('STRIPE','KWD',12.999);
  RAISE EXCEPTION 'Unsupported three decimal charge accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 IF NOT integraciones.paypal_moneda_admitida('MX','MXN')
 OR NOT integraciones.paypal_moneda_admitida('VE','USD')
 OR NOT integraciones.paypal_moneda_admitida('JP','JPY')
 OR NOT integraciones.paypal_moneda_admitida('BR','BRL')
 OR integraciones.paypal_moneda_admitida('US','BRL')
 OR integraciones.paypal_moneda_admitida('VE','VES')
 OR integraciones.paypal_moneda_admitida('ZZ','USD') THEN
  RAISE EXCEPTION 'Incorrect country/currency policy';END IF;
 IF has_function_privilege('mastererp_app','integraciones.pago_unidades(text,text,numeric)','EXECUTE') THEN
  RAISE EXCEPTION 'Internal amount helper exposed';END IF;
END $$;
ROLLBACK;
