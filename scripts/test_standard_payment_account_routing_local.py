"""Opt-in SQL contract smoke in disposable PostgreSQL, without AWS or host ports."""
import os
from pathlib import Path
import subprocess
import time
import unittest
from uuid import uuid4


ROOT = Path(__file__).resolve().parents[1]
TENANT = '00000000-0000-4000-8000-000000000001'
COMPANY = '00000000-0000-4000-8000-000000000002'
RESOURCE = '00000000-0000-4000-8000-000000000003'
ACTOR = '00000000-0000-4000-8000-000000000004'
INSTALLATION = '00000000-0000-4000-8000-000000000005'
OTHER_COMPANY = '00000000-0000-4000-8000-000000000006'


def expect_error(statement, state):
    return f"""DO $$ BEGIN BEGIN {statement};
      RAISE EXCEPTION 'Expected SQLSTATE {state}' USING ERRCODE='XX000';
      EXCEPTION WHEN SQLSTATE '{state}' THEN NULL; END; END $$;"""


@unittest.skipUnless(os.environ.get('STANDARD_PAYMENT_SQL_LOCAL') == '1', 'Opt-in disposable PostgreSQL test')
class PaymentRoutingSqlTests(unittest.TestCase):
    def test_migration_reapply_permissions_ownership_and_webhook_routing(self):
        container = 'salas-payment-sql-' + uuid4().hex[:12]
        subprocess.run(['docker', 'run', '--rm', '-d', '--network', 'none', '--name', container,
            '-e', 'POSTGRES_HOST_AUTH_METHOD=trust',
            'public.ecr.aws/docker/library/postgres:17.9-alpine'], check=True, capture_output=True)
        try:
            for _ in range(80):
                if subprocess.run(['docker', 'exec', container, 'pg_isready', '-U', 'postgres'],
                                  capture_output=True).returncode == 0:
                    break
                time.sleep(.25)
            else:
                self.fail('Disposable PostgreSQL did not start')
            fixture = f"""
CREATE ROLE mastererp_app;
CREATE SCHEMA plataforma; CREATE SCHEMA organizacion; CREATE SCHEMA integraciones;
GRANT USAGE ON SCHEMA plataforma,organizacion,integraciones TO mastererp_app;
CREATE TABLE plataforma.users(id uuid PRIMARY KEY);
CREATE TABLE organizacion.companies(tenant_id uuid,id uuid,PRIMARY KEY(tenant_id,id));
CREATE TABLE plataforma.customer_installations(tenant_id uuid,id uuid,status text,
 environment text,region text,PRIMARY KEY(tenant_id,id));
CREATE TABLE plataforma.resource_sets(tenant_id uuid,installation_id uuid,id uuid,
 resource_ref text,profile text,status text,contract_version integer,PRIMARY KEY(tenant_id,id));
CREATE TABLE plataforma.company_resource_bindings(tenant_id uuid,company_id uuid,
 installation_id uuid,resource_set_id uuid,status text,version integer);
CREATE TABLE integraciones.proveedor_onboardings(tenant_id uuid,empresa_id uuid,
 provider_code text,provider_account_ref text);
CREATE FUNCTION plataforma.current_app_tenant_id() RETURNS uuid LANGUAGE sql AS
 'SELECT NULLIF(current_setting(''app.current_tenant_id'',true),'''')::uuid';
CREATE FUNCTION plataforma.current_app_user_id() RETURNS uuid LANGUAGE sql AS
 'SELECT NULLIF(current_setting(''app.current_user_id'',true),'''')::uuid';
CREATE FUNCTION plataforma.has_current_tenant_capability(text,text,uuid) RETURNS boolean
 LANGUAGE sql AS 'SELECT COALESCE(current_setting(''app.test_permission'',true),''false'')=''true''';
INSERT INTO plataforma.users VALUES('{ACTOR}');
INSERT INTO organizacion.companies VALUES('{TENANT}','{COMPANY}'),('{TENANT}','{OTHER_COMPANY}');
INSERT INTO plataforma.customer_installations VALUES('{TENANT}','{INSTALLATION}','ACTIVE','DEV','us-west-1');
INSERT INTO plataforma.resource_sets VALUES('{TENANT}','{INSTALLATION}','{RESOURCE}',
 'salas-test','STANDARD_SERVERLESS','ACTIVE',1);
INSERT INTO plataforma.company_resource_bindings VALUES('{TENANT}','{COMPANY}','{INSTALLATION}',
 '{RESOURCE}','ACTIVE',2);
"""
            migration = (ROOT / 'schema/199_standard_payment_account_routing.sql').read_text()
            checks = f"""
SET ROLE mastererp_app;
SELECT set_config('app.current_tenant_id','{TENANT}',false);
SELECT set_config('app.current_user_id','{ACTOR}',false);
SELECT set_config('app.current_operation','integrations.provider_onboarding.action',false);
SELECT set_config('app.test_permission','true',false);
SELECT plataforma.standard_payment_account_reserve('{COMPANY}','test','acct_fixture');
SELECT plataforma.standard_payment_account_reserve('{COMPANY}','test','acct_fixture');
SELECT plataforma.standard_payment_account_reserve('{COMPANY}','live','acct_fixture');
"""
            checks += expect_error("SELECT * FROM plataforma.standard_payment_account_routes", '42501')
            checks += expect_error(f"SELECT plataforma.standard_payment_account_reserve('{COMPANY}','sandbox','acct_fixture')", '22023')
            checks += expect_error("SELECT * FROM plataforma.standard_payment_account_binding('test','acct_fixture')", '42501')
            checks += "SELECT set_config('app.test_permission','false',false);"
            checks += expect_error(f"SELECT plataforma.standard_payment_account_reserve('{COMPANY}','test','acct_denied')", '42501')
            checks += "SELECT set_config('app.test_permission','true',false);"
            checks += expect_error(f"SELECT plataforma.standard_payment_account_reserve('{OTHER_COMPANY}','test','acct_other')", '55000')
            checks += f"""
SELECT set_config('app.current_operation','integrations.payment.checkout.webhook',false);
SELECT set_config('app.current_tenant_id','',false);
DO $$ DECLARE found jsonb; BEGIN
 SELECT binding INTO found FROM plataforma.standard_payment_account_binding('live','acct_fixture') binding;
 IF found->>'tenant_id'<>'{TENANT}' OR found->>'company_id'<>'{COMPANY}'
 OR found->>'binding_status'<>'ACTIVE' THEN RAISE EXCEPTION 'Wrong canonical routing';END IF;
END $$;
RESET ROLE;
DO $$ BEGIN IF (SELECT count(*) FROM plataforma.standard_payment_account_routes)<>2
 THEN RAISE EXCEPTION 'Replay duplicated ownership';END IF;END $$;
"""
            checks += expect_error(f"INSERT INTO integraciones.proveedor_onboardings VALUES('{TENANT}','{OTHER_COMPANY}','STRIPE','acct_fixture')", '23505')
            checks += f"""
INSERT INTO integraciones.proveedor_onboardings VALUES('{TENANT}','{OTHER_COMPANY}','STRIPE','acct_legacy');
SET ROLE mastererp_app;
SELECT set_config('app.current_tenant_id','{TENANT}',false);
SELECT set_config('app.current_operation','integrations.provider_onboarding.complete',false);
"""
            checks += expect_error(f"SELECT plataforma.standard_payment_account_reserve('{COMPANY}','test','acct_legacy')", '23505')
            checks += f"""
RESET ROLE;
INSERT INTO plataforma.resource_sets VALUES('{TENANT}','{INSTALLATION}',
 '00000000-0000-4000-8000-000000000007','other-test','STANDARD_SERVERLESS','ACTIVE',1);
INSERT INTO plataforma.company_resource_bindings VALUES('{TENANT}','{OTHER_COMPANY}','{INSTALLATION}',
 '00000000-0000-4000-8000-000000000007','ACTIVE',1);
SET ROLE mastererp_app;
"""
            checks += expect_error(f"SELECT plataforma.standard_payment_account_reserve('{OTHER_COMPANY}','test','acct_fixture')", '23505')
            checks += expect_error(f"SELECT plataforma.standard_payment_account_reserve('{OTHER_COMPANY}','live','acct_fixture')", '23505')
            sql = fixture + migration + migration + checks
            result = subprocess.run(['docker', 'exec', '-i', container, 'psql', '-X', '-U', 'postgres',
                '--set', 'ON_ERROR_STOP=1'], input=sql, text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
        finally:
            subprocess.run(['docker', 'rm', '-f', container], check=True, capture_output=True)


if __name__ == '__main__':
    unittest.main()
