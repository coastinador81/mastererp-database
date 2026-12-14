BEGIN;
DO $$
DECLARE method jsonb; declaration jsonb; bad jsonb;
BEGIN
 method:='{"id":"mbway","name":"MB WAY manual","referenceFormat":"text","fields":[{"id":"phone","label":"Telefone","type":"tel","required":true}]}';
 declaration:=ventas_digitales.pago_manual_declaracion(method,'{"reference":"MB-001234","fields":{"phone":"+351912345678"}}');
 IF declaration->'fields'->>'phone'<>'+351912345678' THEN RAISE EXCEPTION 'Declared phone lost'; END IF;
 IF declaration ? 'status' OR declaration ? 'paid' THEN RAISE EXCEPTION 'Declaration cannot authorize payment'; END IF;
 PERFORM ventas_digitales.pago_manual_declaracion('{}','{"reference":"001234"}');
 FOREACH bad IN ARRAY ARRAY[
  '{"reference":"MB-001234"}'::jsonb,
  '{"reference":"MB-001234","fields":{"phone":"04121234567"}}'::jsonb,
  '{"reference":"MB-001234","fields":{"phone":"+351912345678","paid":"true"}}'::jsonb,
  '{"reference":"MB-001234","fields":{"phone":123}}'::jsonb
 ] LOOP
  BEGIN
   PERFORM ventas_digitales.pago_manual_declaracion(method,bad);
   RAISE EXCEPTION 'Invalid manual declaration accepted';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
 END LOOP;
 BEGIN
  PERFORM ventas_digitales.pago_manual_declaracion('{}','{"reference":"ABC-1234"}');
  RAISE EXCEPTION 'Legacy numeric contract changed';
 EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
 IF position('ventas_digitales.pago_manual_declaracion(custom_method,p_pago)' IN pg_get_functiondef(
  'ventas_digitales.checkout_crear(text,text,text,jsonb,jsonb,text,jsonb,character varying,uuid)'::regprocedure))=0 THEN
  RAISE EXCEPTION 'Canonical checkout is not wired to declaration validation';
 END IF;
END $$;
ROLLBACK;
