BEGIN;

DO $$
BEGIN
 IF EXISTS (
  SELECT 1 FROM plataforma.tenants t
  WHERE t.deleted_at IS NULL
  AND NOT EXISTS (
   SELECT 1 FROM plataforma.tenant_modules tm
   JOIN plataforma.modules m ON m.id=tm.module_id
   WHERE tm.tenant_id=t.id AND m.code='uonify.core' AND tm.status='active'
  )
 THEN RAISE EXCEPTION 'A tenant is missing the active Uonify Core binding'; END IF;

 IF position(
  'INSERT INTO plataforma.tenant_modules' IN
  pg_get_functiondef('plataforma.create_tenant_with_owner(character varying,character varying,character varying,character varying,uuid,character varying)'::regprocedure)
 )=0
 THEN RAISE EXCEPTION 'Tenant creation does not assign Uonify Core'; END IF;
END $$;

ROLLBACK;
