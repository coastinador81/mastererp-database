BEGIN;
DO $$
DECLARE definition text;
BEGIN
 IF to_regprocedure('ventas_digitales.tienda_borrador_eliminar(uuid,uuid,bigint,text)') IS NULL THEN
  RAISE EXCEPTION 'Draft store deletion function missing';END IF;
 definition:=pg_get_functiondef(
  'ventas_digitales.tienda_borrador_eliminar(uuid,uuid,bigint,text)'::regprocedure);
 IF position('store.estado<>''DRAFT''' IN definition)=0
 OR position('digital_sales.storefront.checkout' IN definition)=0
 OR position('cliente_invitaciones' IN definition)=0
 OR position('proveedor_pago_intentos' IN definition)=0
 OR position('p_confirmacion IS DISTINCT FROM store.nombre' IN definition)=0 THEN
  RAISE EXCEPTION 'Draft store deletion guards incomplete';END IF;
 IF has_function_privilege('public',
  'ventas_digitales.tienda_borrador_eliminar(uuid,uuid,bigint,text)','EXECUTE') THEN
  RAISE EXCEPTION 'Draft store deletion exposed to PUBLIC';END IF;
END $$;
ROLLBACK;
