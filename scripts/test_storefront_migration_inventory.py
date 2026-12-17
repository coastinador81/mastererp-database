import os
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'migrations/lambda'))
from storefront_migration_inventory import execute

TENANT = '672a0493-5912-4a0d-8059-476f3289d631'
COMPANY = '00000000-0000-0000-0000-000000000002'
CONTEXT = SimpleNamespace(invoked_function_arn='arn:aws:lambda:us-west-1:277352717693:function:mastererp-dev-database-migrator')
EVENT = {'action': 'inspect_storefront_migration', 'domain': 'salascorreia.pt', 'expected_tenant_id': TENANT}


class InventoryTests(unittest.TestCase):
    @patch.dict(os.environ, {'ENVIRONMENT': 'dev', 'DB_NAME': 'mastererp'})
    def test_readonly_scope_counts_and_rollback(self):
        conn = Mock()
        conn.run.side_effect = [None, None, [['on']], [[TENANT, COMPANY, 'store', 'ACTIVE']], [[1]],
                                [['operaciones', 'pedidos', 'tenant_id'], ['operaciones', 'pedidos', 'empresa_id']], [['operaciones', 'pedidos', 'r', ['id']]], [], [[8]], None]
        result = execute(conn, EVENT, CONTEXT)
        self.assertEqual(result['tables'][0]['rows'], 8)
        self.assertEqual(result['exported_rows'], 0)
        query = conn.run.call_args_list[-2]
        self.assertEqual(query.kwargs, {'tenant': TENANT, 'company': COMPANY})
        self.assertEqual(conn.run.call_args_list[-1].args, ('ROLLBACK',))
        conn.close.assert_called_once()

    @patch.dict(os.environ, {'ENVIRONMENT': 'dev', 'DB_NAME': 'mastererp'})
    def test_mismatched_tenant_rolls_back_before_counting(self):
        conn = Mock()
        conn.run.side_effect = [None, None, [['on']], [['other', COMPANY, 'store', 'ACTIVE']], None]
        with self.assertRaises(ValueError):
            execute(conn, EVENT, CONTEXT)
        self.assertEqual(conn.run.call_args_list[-1].args, ('ROLLBACK',))
        conn.close.assert_called_once()

    @patch.dict(os.environ, {'ENVIRONMENT': 'dev', 'DB_NAME': 'mastererp'})
    def test_rejects_other_domain_or_extra_sql_before_transaction(self):
        for event in [{**EVENT, 'domain': 'other.example'}, {**EVENT, 'sql': 'SELECT 1'}]:
            conn = Mock()
            with self.assertRaises(ValueError):
                execute(conn, event, CONTEXT)
            conn.run.assert_not_called()
            conn.close.assert_called_once()

    @patch.dict(os.environ, {'ENVIRONMENT': 'dev', 'DB_NAME': 'mastererp'})
    def test_views_not_counted_and_company_only_tables_scoped(self):
        conn = Mock()
        conn.run.side_effect = [None, None, [['on']], [[TENANT, COMPANY, 'store', 'ACTIVE']], [[1]],
                                [['operaciones', 'orders_view', 'tenant_id'], ['operaciones', 'legacy_state', 'company_id']],
                                [['operaciones', 'orders_view', 'v', []], ['operaciones', 'legacy_state', 'r', ['company_id']]], [], [[3]], None]
        result = execute(conn, EVENT, CONTEXT)
        self.assertEqual(result['tables'][0]['scope'], 'DERIVED_OR_UNKNOWN_NOT_EXPORTED')
        self.assertNotIn('rows', result['tables'][0])
        self.assertEqual(conn.run.call_args_list[-2].kwargs, {'company': COMPANY})
        self.assertEqual(result['tables'][1]['primary_key'], ['company_id'])

    @patch.dict(os.environ, {'ENVIRONMENT': 'prod', 'DB_NAME': 'mastererp'})
    def test_rejects_other_environment(self):
        conn = Mock()
        with self.assertRaises(ValueError):
            execute(conn, EVENT, CONTEXT)
        conn.run.assert_not_called()
        conn.close.assert_called_once()


    @patch.dict(os.environ, {'ENVIRONMENT': 'dev', 'DB_NAME': 'mastererp'})
    def test_runtime_context_readonly(self):
        conn = Mock()
        binding = [
            'binding', 'installation', 'resource', 3, 'ACTIVE',
            'salas-resource', 'STANDARD_SERVERLESS', 'ACTIVE',
            1, 'ACTIVE', 'DEV', 'us-west-1'
        ]
        conn.run.side_effect = [
            None, None, [['on']],
            [[TENANT, COMPANY, 'store', 'ACTIVE']], [[1]],
            [['en_US.utf8', 'en_US.utf8']], [binding], None
        ]
        event = {**EVENT, 'action': 'inspect_storefront_runtime_context'}
        result = execute(conn, event, CONTEXT)
        self.assertTrue(result['read_only'])
        self.assertEqual(result['database_collation'], 'en_US.utf8')
        self.assertEqual(result['bindings'][0]['resource_set_id'], 'resource')
        self.assertEqual(result['bindings'][0]['binding_version'], 3)
        self.assertEqual(result['bindings'][0]['profile'], 'STANDARD_SERVERLESS')
        self.assertEqual(
            conn.run.call_args_list[-2].kwargs,
            {'tenant': TENANT, 'company': COMPANY}
        )
        self.assertEqual(conn.run.call_args_list[-1].args, ('ROLLBACK',))
        conn.close.assert_called_once()

    @patch.dict(os.environ, {'ENVIRONMENT': 'dev', 'DB_NAME': 'mastererp'})
    def test_runtime_context_failure_rolls_back(self):
        conn = Mock()
        conn.run.side_effect = [
            None, None, [['on']],
            [[TENANT, COMPANY, 'store', 'ACTIVE']], [[1]],
            RuntimeError('metadata unavailable'), None
        ]
        event = {**EVENT, 'action': 'inspect_storefront_runtime_context'}
        with self.assertRaises(RuntimeError):
            execute(conn, event, CONTEXT)
        self.assertEqual(conn.run.call_args_list[-1].args, ('ROLLBACK',))
        conn.close.assert_called_once()


if __name__ == '__main__':
    unittest.main()
