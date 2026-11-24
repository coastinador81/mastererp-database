BEGIN;

DO $$ BEGIN
 IF to_regclass('administracion.referencias_pago_reportadas') IS NULL THEN
  RAISE EXCEPTION 'Reported payment reference ledger missing';
 END IF;
 IF to_regprocedure('administracion.referencia_pago_reportada_guard()') IS NULL THEN
  RAISE EXCEPTION 'Reported payment reference guard missing';
 END IF;
 IF NOT EXISTS(
  SELECT 1 FROM pg_trigger
  WHERE tgname='pedidos_referencia_pago_reportada_guard' AND NOT tgisinternal
 ) THEN
  RAISE EXCEPTION 'Order payment reference trigger missing';
 END IF;
 IF NOT EXISTS(
  SELECT 1 FROM pg_constraint
  WHERE conname='referencias_pago_reportadas_pkey'
 ) THEN
  RAISE EXCEPTION 'Reported payment reference uniqueness missing';
 END IF;
END $$;

ROLLBACK;
