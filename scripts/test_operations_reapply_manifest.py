"""Disposable validation must consume the exact runtime operations manifest."""
import ast
from pathlib import Path
import unittest

from validate_foundation_disposable import operations_schema, operations_model_schema

ROOT = Path(__file__).resolve().parents[1]


class OperationsReapplyManifestTests(unittest.TestCase):
    def test_runtime_and_disposable_share_one_manifest_builder(self):
        tree = ast.parse((ROOT / 'migrations/lambda/handler.py').read_text())
        schema = next(ast.literal_eval(node.value) for node in tree.body if isinstance(node, ast.Assign)
                      and any(isinstance(target, ast.Name) and target.id == 'SCHEMA_FILES' for target in node.targets))
        self.assertEqual(operations_schema(), operations_model_schema(schema)[1:])
        calls = [node for node in ast.walk(tree) if isinstance(node, ast.Call)
                 and isinstance(node.func, ast.Name) and node.func.id == 'operations_model_schema']
        self.assertEqual(len(calls), 1)

    def test_operations_reapply_does_not_reset_node_aware_checkout_before_stripe(self):
        schema = operations_schema()
        self.assertIn('050_storefront_store_payment_methods.sql', schema)
        self.assertNotIn('074_storefront_nodes_variants.sql', schema)
        self.assertNotIn('105_storefront_original_presentation.sql', schema)
        for earlier, later in [('153_storefront_stripe_checkout_method.sql','169_paypal_store_checkout.sql'),
                               ('169_paypal_store_checkout.sql','192_storefront_manual_payment_fields.sql')]:
            self.assertLess(schema.index(earlier), schema.index(later))
        for name in schema:
            self.assertTrue((ROOT / 'schema' / name).is_file(), name)
