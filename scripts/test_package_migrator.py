"""Verify required migration modules are present in the deterministic artifact."""

import tempfile
import unittest
import zipfile
from pathlib import Path

from package_migrator import package


class PackageMigratorTest(unittest.TestCase):
    def test_phase6_validation_is_packaged(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder); destination = root / "function.zip"; dependencies = root / "deps"
            dependencies.mkdir(); package(destination, dependencies)
            with zipfile.ZipFile(destination) as archive:
                self.assertIn("phase6_validation.py", archive.namelist())
                self.assertIn("migration_batches.py", archive.namelist())
                self.assertIn("storefront_migration_inventory.py", archive.namelist())
                self.assertIn("storefront_snapshot_export.py", archive.namelist())
                self.assertIn("salas_snapshot_plan.json", archive.namelist())

    def test_purchase_suggestions_sql_is_packaged(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder); destination = root / "function.zip"; dependencies = root / "deps"
            dependencies.mkdir(); package(destination, dependencies)
            with zipfile.ZipFile(destination) as archive:
                self.assertIn("sql/114_finance_purchase_suggestions.sql", archive.namelist())
                self.assertIn("sql/115_finance_purchase_suggestion_commands.sql", archive.namelist())
                self.assertIn("sql/finance_purchase_suggestions_test.sql", archive.namelist())

    def test_confirmed_owner_registration_sql_is_packaged(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder); destination = root / "function.zip"; dependencies = root / "deps"
            dependencies.mkdir(); package(destination, dependencies)
            with zipfile.ZipFile(destination) as archive:
                self.assertIn("sql/144_confirmed_tenant_owner_registration.sql", archive.namelist())
                self.assertIn("sql/145_frontend_context_company_visibility.sql", archive.namelist())
                self.assertIn("sql/146_frontend_context_company_projection.sql", archive.namelist())
                self.assertIn("sql/147_frontend_context_company_locale.sql", archive.namelist())
                self.assertIn("sql/148_nexus_provider_connection_read.sql", archive.namelist())
                self.assertIn("sql/149_nexus_provider_connection_disconnect.sql", archive.namelist())
                self.assertIn("sql/150_ecommerce_payment_provider_publication.sql", archive.namelist())
                self.assertIn("sql/151_customer_installation_activation_gate.sql", archive.namelist())
                self.assertIn("sql/152_stripe_checkout_payment_attempts.sql", archive.namelist())
                self.assertIn("sql/153_storefront_stripe_checkout_method.sql", archive.namelist())
                self.assertIn("sql/154_transport_company_currency.sql", archive.namelist())
                self.assertIn("sql/155_storefront_pickup_checkout_dispatch.sql", archive.namelist())
                self.assertIn("sql/156_storefront_pickup_checkout_recursion.sql", archive.namelist())
                self.assertIn("sql/157_eur_currency_reference.sql", archive.namelist())
                self.assertIn("sql/158_stripe_store_payment_methods.sql", archive.namelist())
                self.assertIn("sql/159_stripe_async_checkout_lifecycle.sql", archive.namelist())
                self.assertIn("sql/160_stripe_detected_payment_methods.sql", archive.namelist())
                self.assertIn("sql/161_delivery_pricing_company_currency.sql", archive.namelist())
                self.assertIn("sql/162_frontend_context_company_currency.sql", archive.namelist())
                self.assertIn("sql/163_user_company_store_preference.sql", archive.namelist())
                self.assertIn("sql/164_delete_empty_draft_store.sql", archive.namelist())
                self.assertIn("sql/165_storefront_domain_lifecycle.sql", archive.namelist())
                self.assertIn("sql/166_customer_connection_secret_references.sql", archive.namelist())
                self.assertIn("sql/customer_connection_secret_references_test.sql", archive.namelist())
                self.assertIn("sql/frontend_context_test.sql", archive.namelist())

    def test_uonify_access_is_packaged(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder); destination = root / "function.zip"; dependencies = root / "deps"
            dependencies.mkdir(); package(destination, dependencies)
            with zipfile.ZipFile(destination) as archive:
                self.assertIn("uonify_access.py", archive.namelist())

    def test_nexus_provider_onboarding_is_packaged(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder); destination = root / "function.zip"; dependencies = root / "deps"
            dependencies.mkdir(); package(destination, dependencies)
            with zipfile.ZipFile(destination) as archive:
                names = archive.namelist()
                self.assertIn("sql/113_nexus_provider_onboarding.sql", names)
                self.assertIn("sql/118_nexus_provider_onboarding_completion.sql", names)
                self.assertIn("sql/149_nexus_provider_connection_disconnect.sql", names)
                self.assertIn("sql/150_ecommerce_payment_provider_publication.sql", names)
                self.assertIn("sql/152_stripe_checkout_payment_attempts.sql", names)
                self.assertIn("sql/153_storefront_stripe_checkout_method.sql", names)
                self.assertIn("sql/155_storefront_pickup_checkout_dispatch.sql", names)
                self.assertIn("sql/156_storefront_pickup_checkout_recursion.sql", names)
                self.assertIn("sql/157_eur_currency_reference.sql", names)
                self.assertIn("sql/158_stripe_store_payment_methods.sql", names)
                self.assertIn("sql/159_stripe_async_checkout_lifecycle.sql", names)
                self.assertIn("sql/160_stripe_detected_payment_methods.sql", names)
                self.assertIn("sql/161_delivery_pricing_company_currency.sql", names)
                self.assertIn("sql/162_frontend_context_company_currency.sql", names)
                self.assertIn("sql/163_user_company_store_preference.sql", names)
                self.assertIn("sql/164_delete_empty_draft_store.sql", names)
                self.assertIn("sql/165_storefront_domain_lifecycle.sql", names)
                self.assertIn("sql/166_customer_connection_secret_references.sql", names)
                self.assertIn("sql/nexus_provider_onboarding_test.sql", names)
                self.assertIn("sql/stripe_checkout_payment_attempts_test.sql", names)
                self.assertIn("sql/stripe_detected_payment_methods_test.sql", names)
                self.assertIn("sql/delivery_pricing_company_currency_test.sql", names)
                self.assertIn("sql/user_company_store_preference_test.sql", names)
                self.assertIn("sql/delete_empty_draft_store_test.sql", names)
                self.assertIn("sql/storefront_domain_lifecycle_test.sql", names)
                self.assertIn("sql/customer_connection_secret_references_test.sql", names)


if __name__ == "__main__": unittest.main()
