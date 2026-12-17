BEGIN;
SET LOCAL ROLE mastererp_app;
DO $$
BEGIN
 IF EXISTS(SELECT 1 FROM plataforma.storefront_public_binding('missing.invalid')) THEN
  RAISE EXCEPTION 'Unknown domain resolved';
 END IF;
 IF has_function_privilege('public','plataforma.storefront_public_binding(text)','EXECUTE') THEN
  RAISE EXCEPTION 'Unexpected PUBLIC privilege';
 END IF;
 BEGIN
  PERFORM plataforma.storefront_registration_actor('missing.invalid','https://issuer.invalid','test',
   'fixture@example.invalid','Fixture');
  RAISE EXCEPTION 'Registration allowed outside active storefront';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
END $$;
ROLLBACK;
