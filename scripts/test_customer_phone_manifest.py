import ast
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'migrations/lambda'))
from migration_batches import migration_batch, schema_files_for_batch

class CustomerPhoneManifestTests(unittest.TestCase):
    def test_phone_is_never_part_of_catalog_or_operations_batch(self):
        files = ('189_storefront_profile_international_phone.sql', '191_storefront_checkout_currency_precision.sql')
        self.assertEqual(migration_batch(files[0]), 'customer_phone')
        self.assertEqual(schema_files_for_batch(files, 'catalog'), ())
        self.assertEqual(schema_files_for_batch(files, 'operations'), (files[1],))

    def test_runtime_phone_batch_only_applies_profile_sql(self):
        tree = ast.parse((ROOT / 'migrations/lambda/handler.py').read_text())
        branches = [node for node in ast.walk(tree) if isinstance(node, ast.If)
                    and isinstance(node.test, ast.Compare) and isinstance(node.test.ops[0], ast.In) and isinstance(node.test.comparators[0], ast.Tuple)
                    and any(isinstance(item, ast.Constant) and item.value == 'apply_customer_phone_model' for item in node.test.comparators[0].elts)]
        self.assertEqual(len(branches), 1)
        values = {node.targets[0].id: ast.literal_eval(node.value) for node in branches[0].body
                  if isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name)}
        self.assertEqual(values['selected_schema'], ('189_storefront_profile_international_phone.sql',))
        self.assertEqual(values['selected_tests'], ('storefront_phone_contract_test.sql',))
