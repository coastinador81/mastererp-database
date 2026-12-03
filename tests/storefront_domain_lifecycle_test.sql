BEGIN;
DO $$
DECLARE definition text;
BEGIN
 IF to_regclass('ventas_digitales.tienda_dominios') IS NULL THEN
  RAISE EXCEPTION 'Storefront domain lifecycle table missing';END IF;
 IF to_regprocedure('ventas_digitales.tienda_dominios_leer(uuid,uuid)') IS NULL
 OR to_regprocedure('ventas_digitales.tienda_dominio_solicitar(uuid,uuid,text,text,bigint)') IS NULL THEN
  RAISE EXCEPTION 'Storefront domain lifecycle functions missing';END IF;
 definition:=pg_get_functiondef(
  'ventas_digitales.tienda_dominio_solicitar(uuid,uuid,text,text,bigint)'::regprocedure);
 IF position('store.estado<>''DRAFT''' IN definition)=0
 OR position('DNS_PENDING' IN definition)=0
 OR position('has_current_tenant_capability' IN definition)=0 THEN
  RAISE EXCEPTION 'Storefront domain request guards incomplete';END IF;
 definition:=pg_get_functiondef(
  'ventas_digitales.tienda_dominio_retirado_antes_de_borrar()'::regprocedure);
 IF position('referencias_recursos' IN definition)=0 OR position('REMOVING' IN definition)=0 THEN
  RAISE EXCEPTION 'Provisioned domain deletion guard missing';END IF;
 IF has_table_privilege('mastererp_app','ventas_digitales.tienda_dominios','SELECT')
 OR has_function_privilege('public',
  'ventas_digitales.tienda_dominio_solicitar(uuid,uuid,text,text,bigint)','EXECUTE') THEN
  RAISE EXCEPTION 'Storefront domain lifecycle exposed directly';END IF;
END $$;
ROLLBACK;
