BEGIN;
DO $$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM pg_trigger WHERE tgname='revisiones_pago_referencia_validada_guard') THEN
  RAISE EXCEPTION 'Validated payment reference guard missing';
 END IF;
 IF to_regclass('administracion.referencias_pago_validadas') IS NULL THEN
  RAISE EXCEPTION 'Validated payment reference ledger missing';
 END IF;
 IF to_regprocedure('administracion.referencia_pago_validacion_guard()') IS NULL THEN
  RAISE EXCEPTION 'Payment reference guard function missing';
 END IF;
 IF pg_get_functiondef('administracion.pagos_pendientes_leer(uuid,integer)'::regprocedure)
  NOT LIKE '%reference_matches%' THEN
  RAISE EXCEPTION 'Payment reference matches missing from Finance read model';
 END IF;
END $$;
ROLLBACK;
