import unittest
from unittest.mock import patch
from types import SimpleNamespace
from database_apply_required import batch_for_paths,required
class ClassifierTests(unittest.TestCase):
    def test_chief_purchase_candidate_is_isolated(self):
        for path in ('schema/120_finance_chief_purchase_suggestions.sql','tests/finance_chief_purchase_suggestions_test.sql'):
            self.assertEqual(batch_for_paths('customer',[path]),'purchase_suggestions')
    def test_installation_control_has_its_own_reviewed_batch(self):
        for path in ('schema/102_installation_resource_sets.sql','schema/103_installation_plan_guards.sql',
                     'schema/104_installation_control_access.sql','schema/106_installation_deployment_runs.sql',
                     'schema/107_deployment_plan_supersession.sql','schema/108_deployment_run_superseded_status.sql',
                     'schema/109_no_mutation_adoption_completion.sql','schema/110_control_plane_service_access.sql','schema/142_tenant_owner_assignment.sql','schema/144_confirmed_tenant_owner_registration.sql',
                     'schema/145_frontend_context_company_visibility.sql','schema/146_frontend_context_company_projection.sql','schema/147_frontend_context_company_locale.sql',
                     'schema/151_customer_installation_activation_gate.sql',
                     'schema/166_customer_connection_secret_references.sql',
                     'tests/installation_profiles_test.sql',
                     'tests/control_plane_service_access_test.sql','tests/customer_connection_secret_references_test.sql','tests/frontend_context_test.sql'):
            self.assertEqual(batch_for_paths(None,[path]),'installation')
    def test_numbered_batch_catalog_prevents_manifest_drift(self):
        for number in range(152,166):
            self.assertEqual(batch_for_paths(None,[f'schema/{number:03d}_candidate.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/166_candidate.sql']),'installation')
    def test_finance_receipts_use_operations_batch(self):
        self.assertEqual(batch_for_paths(None,['schema/055_finance_receipts_history.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/085_finance_payment_reference_conflicts.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['tests/finance_payment_reference_conflicts_test.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/093_delivery_quote_distance_requirements.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/094_nodes_crud_delivery_method_archive.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/095_delivery_method_archive_guard.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/096_node_archive_guard.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/097_archived_node_delete.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/098_node_restore.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/099_node_archive_default_filter.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/100_delivery_method_restore.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/111_nexus_shipping_provider_enforcement.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/113_nexus_provider_onboarding.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/118_nexus_provider_onboarding_completion.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/148_nexus_provider_connection_read.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/149_nexus_provider_connection_disconnect.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/150_ecommerce_payment_provider_publication.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/152_stripe_checkout_payment_attempts.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/105_storefront_original_presentation.sql','schema/153_storefront_stripe_checkout_method.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/154_transport_company_currency.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/155_storefront_pickup_checkout_dispatch.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/156_storefront_pickup_checkout_recursion.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/157_eur_currency_reference.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/158_stripe_store_payment_methods.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/159_stripe_async_checkout_lifecycle.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/160_stripe_detected_payment_methods.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/161_delivery_pricing_company_currency.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/163_user_company_store_preference.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/164_delete_empty_draft_store.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['schema/165_storefront_domain_lifecycle.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['tests/delivery_method_restore_test.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['tests/nexus_shipping_provider_enforcement_test.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['tests/nexus_provider_onboarding_test.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['tests/stripe_checkout_payment_attempts_test.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['tests/stripe_detected_payment_methods_test.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['tests/delivery_pricing_company_currency_test.sql']),'operations')
        self.assertEqual(batch_for_paths(None,['tests/storefront_delivery_quotes_test.sql']),'operations')
    def test_catalog_relations_use_catalog_batch(self):
        self.assertEqual(batch_for_paths(None,['schema/071_catalog_product_relations.sql']),'catalog')
        self.assertEqual(batch_for_paths(None,['schema/072_catalog_pagination.sql']),'catalog')
        self.assertEqual(batch_for_paths(None,['schema/074_storefront_nodes_variants.sql']),'catalog')
        self.assertEqual(batch_for_paths(None,['schema/075_canonical_exchange_rates.sql']),'catalog')
        self.assertEqual(batch_for_paths(None,['schema/076_company_fiscal_frontend_context.sql']),'catalog')
        self.assertEqual(batch_for_paths(None,['schema/077_company_fiscal_profile.sql']),'catalog')
        self.assertEqual(batch_for_paths(None,['schema/081_storefront_zero_inventory_visibility.sql']),'catalog')
        self.assertEqual(batch_for_paths(None,['schema/083_storefront_customer_identity_reclaim.sql']),'catalog')
        self.assertEqual(batch_for_paths(None,['schema/101_effective_module_catalog.sql']),'catalog')
        self.assertEqual(batch_for_paths(None,['tests/company_fiscal_profile_test.sql']),'catalog')
    def test_purchase_suggestions_have_an_isolated_batch(self):
        for path in ('schema/114_finance_purchase_suggestions.sql','schema/115_finance_purchase_suggestion_commands.sql','tests/finance_purchase_suggestions_test.sql'):
            self.assertEqual(batch_for_paths(None,[path]),'purchase_suggestions')
        self.assertEqual(batch_for_paths('purchase_suggestions',[]),'purchase_suggestions')
        self.assertEqual(batch_for_paths(None,['modules/2.2-finance/README.md']),'customer')
    def test_manual_purchase_order_status_uses_purchase_batch(self):
        for path in ('schema/133_purchase_order_manual_status.sql','tests/purchase_order_manual_status_test.sql','schema/134_purchase_order_status_listing.sql','tests/purchase_order_status_listing_test.sql','schema/135_unify_purchase_order_status.sql','tests/purchase_order_status_unification_test.sql','schema/136_purchase_order_status_open_write.sql','schema/137_purchase_suggestion_open_write.sql'):
            self.assertEqual(batch_for_paths(None,[path]),'purchase_suggestions')
    def test_core_binding_has_an_isolated_batch(self):
        for path in ('schema/130_uonify_core_default_binding.sql','tests/uonify_core_default_binding_test.sql'):
            self.assertEqual(batch_for_paths(None,[path]),'core_binding')
        self.assertEqual(batch_for_paths('core_binding',[]),'core_binding')
    def test_explicit_dispatch(self):self.assertTrue(required('workflow_dispatch','','a'*40))
    def test_initial_push_fails_safe(self):self.assertTrue(required('push','0'*40,'a'*40))
    def test_code_only_skips_application(self):
        with patch('database_apply_required.subprocess.run',return_value=SimpleNamespace(stdout='')):self.assertFalse(required('push','a'*40,'b'*40))
    def test_sql_or_tests_require_application(self):
        for path in ('schema/009.sql','seeds/001.sql','tests/access.sql'):
            with patch('database_apply_required.subprocess.run',return_value=SimpleNamespace(stdout=path)):self.assertTrue(required('push','a'*40,'b'*40))
    def test_unknown_event_does_not_silently_skip(self):
        with self.assertRaises(ValueError):required('other','a'*40,'b'*40)
if __name__=='__main__':unittest.main()

class ManualPaymentBatchTests(unittest.TestCase):
    def test_manual_payment_schema_uses_operations_batch(self):
        self.assertEqual(batch_for_paths(None, ['schema/192_storefront_manual_payment_fields.sql']), 'operations')
