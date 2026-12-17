"""Opt-in disposable PostgreSQL contract checks; no AWS and no published ports."""
import json
import os
from pathlib import Path
import subprocess
import time
from unittest import TestCase, skipUnless
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[1]


@skipUnless(os.environ.get('STANDARD_ADOPTION_SQL_LOCAL') == '1', 'Opt-in local PostgreSQL')
class ManagedAdoptionSqlTests(TestCase):
    def test_isolation_legacy_gate_evidence_and_successful_run_are_required(self):
        tenant, actor, installation, plan, principal, other = [str(uuid4()) for _ in range(6)]
        receipt = {'schema_version': 'managed-standard-adoption-v1', 'tenant_id': tenant,
            'installation_id': installation, 'plan_sha256': 'a' * 64, 'account_id': '277352717693',
            'region': 'us-west-1', 'service_ref': 'mastererp-dev',
            'adoption': {'inventory_sha256': 'd' * 64, 'comparison_sha256': 'e' * 64},
            'repositories': [{'type': kind, 'owner': 'eticayservicios', 'name': 'mastererp-' + name,
                'commit': 'b' * 40, 'receipt_ref': 'https://github.com/eticayservicios/mastererp-' + name + '/commit/' + 'b' * 40}
                for kind, name in [('PLATFORM', 'platform'), ('INFRASTRUCTURE', 'infrastructure'),
                                   ('DATABASE', 'database'), ('DOCUMENTATION', 'documentation')]],
            'evidence': {kind: {'status': 'PASSED', 'sha256': 'c' * 64, 'receipt_ref': 'local-test-fixture'}
                         for kind in ('FUNCTIONAL', 'ISOLATION', 'BACKUP_RESTORE', 'ACCESS')}}
        schema = (ROOT / 'schema/102_installation_resource_sets.sql').read_text()
        plan_ddl = 'CREATE TABLE IF NOT EXISTS plataforma.deployment_plans' + schema.split(
            'CREATE TABLE IF NOT EXISTS plataforma.deployment_plans', 1)[1].split(
            'CREATE TABLE IF NOT EXISTS plataforma.deployment_plan_approvals', 1)[0]
        fixture = f"""
CREATE ROLE mastererp_app;
CREATE SCHEMA plataforma;
GRANT USAGE ON SCHEMA plataforma TO mastererp_app;
CREATE TABLE plataforma.tenants(id uuid PRIMARY KEY);
CREATE TABLE plataforma.users(id uuid PRIMARY KEY);
CREATE TABLE plataforma.customer_installations(tenant_id uuid,id uuid,status text,region text,PRIMARY KEY(tenant_id,id));
CREATE TABLE plataforma.capacity_assessments(tenant_id uuid,id uuid,PRIMARY KEY(tenant_id,id));
{plan_ddl}
CREATE TABLE plataforma.deployment_runs(tenant_id uuid,plan_id uuid,status text);
CREATE TABLE plataforma.control_plane_principals(id uuid PRIMARY KEY,actor_user_id uuid,status text);
CREATE TABLE plataforma.control_plane_tenant_grants(principal_id uuid,tenant_id uuid,capability text,status text);
CREATE TABLE plataforma.installation_connections(tenant_id uuid,installation_id uuid,connection_type text,status text);
CREATE TABLE plataforma.installation_repositories(tenant_id uuid,installation_id uuid,repository_type text,status text);
CREATE TABLE plataforma.installation_validation_evidence(tenant_id uuid,installation_id uuid,evidence_type text,status text);
CREATE FUNCTION plataforma.current_app_tenant_id() RETURNS uuid LANGUAGE sql AS
 'SELECT nullif(current_setting(''app.current_tenant_id'',true),'''')::uuid';
CREATE FUNCTION plataforma.current_app_user_id() RETURNS uuid LANGUAGE sql AS
 'SELECT nullif(current_setting(''app.current_user_id'',true),'''')::uuid';
INSERT INTO plataforma.tenants VALUES('{tenant}'),('{other}');
INSERT INTO plataforma.users VALUES('{actor}');
INSERT INTO plataforma.customer_installations VALUES('{tenant}','{installation}','AWAITING_APPROVAL','us-west-1');
INSERT INTO plataforma.deployment_plans(id,tenant_id,installation_id,manifest,status,plan_version,manifest_sha256,created_by)
 VALUES('{plan}','{tenant}','{installation}',
 '{{"schema_version":"mastererp-installation-v1","resource_sets":[{{"profile":"STANDARD_SERVERLESS"}}]}}',
 'AWAITING_APPROVAL',1,repeat('a',64),'{actor}');
INSERT INTO plataforma.control_plane_principals VALUES('{principal}','{actor}','ACTIVE');
INSERT INTO plataforma.control_plane_tenant_grants VALUES('{principal}','{tenant}','installation.control','ACTIVE');
"""
        connection_schema = (ROOT / 'schema/166_customer_connection_secret_references.sql').read_text()
        sanitized = connection_schema.split('CREATE OR REPLACE FUNCTION plataforma.connection_evidence_is_sanitized', 1)[1]
        sanitized = 'CREATE OR REPLACE FUNCTION plataforma.connection_evidence_is_sanitized' + sanitized.split('CREATE OR REPLACE FUNCTION plataforma.installation_connection_register', 1)[0]
        migration = (ROOT / 'schema/200_standard_managed_adoption.sql').read_text()
        checks = f"""
SET ROLE mastererp_app;
SELECT set_config('app.current_tenant_id','{tenant}',false);
SELECT set_config('app.current_user_id','{actor}',false);
DO $$ BEGIN
 IF (plataforma.installation_activation_readiness('{installation}')->>'ready')::boolean THEN
  RAISE EXCEPTION 'Legacy gate unexpectedly ready'; END IF;
 BEGIN PERFORM plataforma.standard_managed_adoption_attest('{installation}','{plan}', $receipt${json.dumps(receipt)}$receipt$);
 RAISE EXCEPTION 'Untrusted caller accepted'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
SELECT set_config('app.control_plane_principal_id','{principal}',false);
SELECT plataforma.standard_managed_adoption_attest('{installation}','{plan}', $receipt${json.dumps(receipt)}$receipt$);
DO $$ BEGIN
 IF (plataforma.installation_activation_readiness('{installation}')->>'ready')::boolean THEN
  RAISE EXCEPTION 'Unapproved plan unexpectedly ready'; END IF;
 BEGIN PERFORM plataforma.standard_managed_adoption_attest('{installation}','{plan}',
  jsonb_set($receipt${json.dumps(receipt)}$receipt$,'{{evidence,ACCESS,status}}','"PENDING"'));
 RAISE EXCEPTION 'Pending evidence accepted'; EXCEPTION WHEN check_violation THEN NULL; END;
END $$;
RESET ROLE;
UPDATE plataforma.deployment_plans SET status='APPROVED';
SET ROLE mastererp_app;
DO $$ BEGIN
 IF (plataforma.installation_activation_readiness('{installation}')->>'ready')::boolean THEN
  RAISE EXCEPTION 'Queued deployment unexpectedly ready'; END IF;
END $$;
RESET ROLE;
INSERT INTO plataforma.deployment_runs VALUES('{tenant}','{plan}','SUCCEEDED');
SET ROLE mastererp_app;
DO $$ BEGIN
 IF NOT (plataforma.installation_activation_readiness('{installation}')->>'ready')::boolean THEN
  RAISE EXCEPTION 'Complete Standard attestation not ready'; END IF;
END $$;
SELECT set_config('app.current_tenant_id','{other}',false);
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM plataforma.standard_managed_adoptions) THEN RAISE EXCEPTION 'Cross tenant read'; END IF;
 IF (plataforma.installation_activation_readiness('{installation}')->>'ready')::boolean THEN
  RAISE EXCEPTION 'Cross tenant ready'; END IF;
END $$;
RESET ROLE;
UPDATE plataforma.control_plane_tenant_grants SET status='REVOKED';
SET ROLE mastererp_app;
SELECT set_config('app.current_tenant_id','{tenant}',false);
DO $$ BEGIN
 IF (plataforma.installation_activation_readiness('{installation}')->>'ready')::boolean THEN
  RAISE EXCEPTION 'Revoked principal ready'; END IF;
END $$;
"""
        container = 'standard-adoption-' + uuid4().hex[:12]
        subprocess.run(['docker', 'run', '--rm', '-d', '--network', 'none', '--name', container,
            '-e', 'POSTGRES_HOST_AUTH_METHOD=trust', 'public.ecr.aws/docker/library/postgres:17.9-alpine'],
            check=True, capture_output=True)
        try:
            for _ in range(80):
                if subprocess.run(['docker', 'exec', container, 'pg_isready', '-U', 'postgres'], capture_output=True).returncode == 0:
                    break
                time.sleep(.25)
            sql = fixture + sanitized + migration + migration + checks
            result = subprocess.run(['docker', 'exec', '-i', container, 'psql', '-X', '-U', 'postgres',
                '--set', 'ON_ERROR_STOP=1'], input=sql, text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
        finally:
            subprocess.run(['docker', 'rm', '-f', container], check=True, capture_output=True)
