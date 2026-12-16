import json
import unittest
from prepare_standard_snapshot import encode_snapshot

TENANT = '00000000-0000-0000-0000-000000000001'
COMPANY = '00000000-0000-0000-0000-000000000002'


def row(table='operaciones.pedidos', record=None):
    return json.dumps({'tenant_id': TENANT, 'company_id': COMPANY, 'table': table,
                      'key': {'id': 'order-1'}, 'record': record or {'id': 'order-1', 'tenant_id': TENANT, 'empresa_id': COMPANY}})


class SnapshotTests(unittest.TestCase):
    def test_exact_decimals_null_nested_and_deterministic_output(self):
        line = row().replace('"record": {', '"record": {"total": 0.10000000000000000001, "optional": null, "fields": [true, "MB-PT"], ')
        body, manifest = encode_snapshot([line], TENANT, COMPANY)
        record = json.loads(body)['Item']['record']['M']
        self.assertEqual(record['total'], {'N': '0.10000000000000000001'})
        self.assertEqual(record['optional'], {'NULL': True})
        self.assertFalse(manifest['live_ready'])
        self.assertEqual(body, encode_snapshot([line], TENANT, COMPANY)[0])

    def test_cross_company_identity_tables_duplicates_and_bad_keys_rejected(self):
        invalid = [row().replace(COMPANY, TENANT), row('plataforma.users'), row(record={'id': 'other'}),
                   row(record={'id': 'order-1', 'tenant_id': COMPANY}), row(record={'id': 'order-1', 'empresa_id': TENANT})]
        for line in invalid:
            with self.assertRaises(ValueError):
                encode_snapshot([line], TENANT, COMPANY)
        with self.assertRaises(ValueError):
            encode_snapshot([row(), row()], TENANT, COMPANY)

    def test_large_or_unrepresentable_rows_require_explicit_handling(self):
        for line in [row(record={'id': 'order-1', 'data': 'x' * 310000}), row().replace('"record": {', '"record": {"total": 1e999, ')]:
            with self.assertRaises(ValueError):
                encode_snapshot([line], TENANT, COMPANY)
        with self.assertRaises(ValueError):
            encode_snapshot([], TENANT, COMPANY)

    def test_stable_hash_across_source_order(self):
        a, b = row(), row('catalogo.productos')
        self.assertEqual(encode_snapshot([a, b], TENANT, COMPANY), encode_snapshot([b, a], TENANT, COMPANY))


if __name__ == '__main__':
    unittest.main()
