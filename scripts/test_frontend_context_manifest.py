"""Keep DEV batches from restoring obsolete frontend context functions."""
import ast
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
LAMBDA = ROOT / "migrations" / "lambda"
sys.path.insert(0, str(LAMBDA))
from migration_batches import FRONTEND_CONTEXT_SCHEMA, schema_files_for_batch


class FrontendContextManifestTests(unittest.TestCase):
    def test_effective_batches_apply_only_the_canonical_context(self):
        tree = ast.parse((LAMBDA / "handler.py").read_text())
        names = {"SCHEMA_FILES", "installation_schema", "selected_schema"}
        values = {}
        for node in ast.walk(tree):
            if isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name):
                name = node.targets[0].id
                if name in names:
                    values.setdefault(name, node.value)

        context_definitions = {
            path.name for path in (ROOT / "schema").glob("*.sql")
            if any(
                f"create or replace function plataforma.{function}(" in
                path.read_text().lower()
                for function in ("current_frontend_context", "current_tenant_company_context")
            )
        }
        scope = {
            "SCHEMA_FILES": ast.literal_eval(values["SCHEMA_FILES"]),
            "FRONTEND_CONTEXT_SCHEMA": FRONTEND_CONTEXT_SCHEMA,
            "schema_files_for_batch": schema_files_for_batch,
        }
        scope["installation_schema"] = self.evaluate(values["installation_schema"], scope)
        for batch in ("catalog", "installation"):
            with self.subTest(batch=batch):
                schema = self.evaluate(values["selected_schema"], {
                    **scope, "inventory_receipts": False,
                    "installation": batch == "installation", "catalog": batch == "catalog",
                })
                self.assertEqual(
                    tuple(name for name in schema if name in context_definitions),
                    FRONTEND_CONTEXT_SCHEMA,
                )

    @staticmethod
    def evaluate(expression, scope):
        return eval(compile(ast.Expression(expression), "<migration manifest>", "eval"), scope)
