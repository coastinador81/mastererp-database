import hashlib
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'migrations/lambda'))
from storefront_snapshot_export import execute, scope_for
from unpack_standard_snapshot import unpack

PLAN_FILE = Path(__file__).resolve().parents[1] / 'migrations/lambda/salas_snapshot_plan.json'
PLAN = json.loads(PLAN_FILE.read_text())
CONTEXT = SimpleNamespace(invoked_function_arn='arn:aws:lambda:us-west-1:277352717693:function:mastererp-dev-database-migrator')
EVENT = {'action': 'export_storefront_snapshot', 'domain': PLAN['domain'], 'expected_tenant_id': PLAN['tenant_id'], 'plan_sha256': hashlib.sha256(PLAN_FILE.read_bytes()).hexdigest()}


class ExportTests(unittest.TestCase):
    @patch.dict(os.environ, {'ENVIRONMENT': 'dev', 'DB_NAME': 'mastererp'})
    def test_consistent_snapshot_exact_sql_decimal_and_rollback(self):
        connection = Mock()
        columns = [[table['schema'], table['table'], column] for table in PLAN['tables'] for column in table['columns']]
        def run(query, **params):
            if query == 'SHOW transaction_read_only': return [['on']]
            if query.startswith('SELECT tenant_id::text'): return [[PLAN['tenant_id'], PLAN['company_id'], PLAN['store_id']]]
            if query.startswith('SELECT count(*) FROM organizacion.companies'): return [[1]]
            if query.startswith('SELECT table_schema'): return columns
            if query.startswith('SELECT base_currency_code'): return [['EUR']]
            if query.startswith('SELECT txid_current_snapshot'): return [['100:100:', '2026-12-16T00:00:00Z']]
            if query.startswith('SELECT jsonb_build_object'):
                if query.split(' FROM ', 1)[1].startswith('"operaciones"."pedidos" t'):
                    return [['{"id":"test-order"}', '{"id":"test-order","total":0.10000000000000000001}']]
                return []
        connection.run.side_effect = run
        result = execute(connection, EVENT, CONTEXT)
        self.assertIn('0.10000000000000000001', result['jsonl'])
        self.assertEqual(result['manifest']['rows'], 1)
        self.assertFalse(result['live_ready'])
        self.assertEqual(connection.run.call_args_list[-1].args, ('ROLLBACK',))
        connection.close.assert_called_once()

    @patch.dict(os.environ, {'ENVIRONMENT': 'dev', 'DB_NAME': 'mastererp'})
    def test_hash_scope_and_arbitrary_sql_rejected_before_queries(self):
        for event in [{**EVENT, 'plan_sha256': 'bad'}, {**EVENT, 'expected_tenant_id': PLAN['company_id']}, {**EVENT, 'sql': 'SELECT 1'}]:
            connection = Mock()
            with self.assertRaises(ValueError): execute(connection, event, CONTEXT)
            connection.run.assert_not_called()
            connection.close.assert_called_once()

    def test_unscoped_payment_events_join_owned_attempts(self):
        table = next(t for t in PLAN['tables'] if t['table'] == 'proveedor_pago_eventos')
        query = scope_for(table, PLAN)
        self.assertIn('p.tenant_id=:tenant::uuid', query)
        self.assertIn('p.empresa_id=:company::uuid', query)

    def test_private_unpack_integrity_and_no_overwrite(self):
        body = '{}\n'
        response = {'status':'succeeded','read_only':True,'live_ready':False,'jsonl':body,'manifest':{'tenant_id':'tenant','company_id':'company','sha256':hashlib.sha256(body.encode()).hexdigest(),'rows':1,'bytes':len(body)}}
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary) / 'snapshot'
            result = unpack(response, directory, 'tenant', 'company')
            self.assertEqual(result['rows'], 1)
            self.assertEqual((directory / 'source.jsonl').stat().st_mode & 0o777, 0o600)
            with self.assertRaises(FileExistsError): unpack(response, directory, 'tenant', 'company')
            response['jsonl'] = 'modified'
            with self.assertRaises(ValueError): unpack(response, Path(temporary) / 'bad', 'tenant', 'company')


if __name__ == '__main__': unittest.main()
