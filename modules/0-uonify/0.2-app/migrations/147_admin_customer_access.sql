-- Administrative projection for customer access and public-domain readiness.
ALTER TABLE admin_customer_intakes
 ADD COLUMN IF NOT EXISTS access_owner_email text,
 ADD COLUMN IF NOT EXISTS access_owner_status text NOT NULL DEFAULT 'NOT_CONFIGURED',
 ADD COLUMN IF NOT EXISTS access_owner_user_id uuid,
 ADD COLUMN IF NOT EXISTS dns_status text NOT NULL DEFAULT 'PENDING';

DO $$ BEGIN
 ALTER TABLE admin_customer_intakes ADD CONSTRAINT admin_customer_access_owner_status_check
  CHECK(access_owner_status IN ('NOT_CONFIGURED','PENDING_FIRST_ACCESS','ACTIVE'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
 ALTER TABLE admin_customer_intakes ADD CONSTRAINT admin_customer_dns_status_check
  CHECK(dns_status IN ('PENDING','VERIFYING','ACTIVE','FAILED'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
