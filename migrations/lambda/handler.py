"""Migration Lambda for the MasterERP DEV PostgreSQL database."""

import hashlib,json,os,re
from pathlib import Path
import boto3,pg8000.native
from migration_runtime import apply_phase6,open_connection,run_rollback_fixture
from migration_batches import FRONTEND_CONTEXT_SCHEMA, schema_files_for_batch
SCHEMA_FILES = (
    "001_extensions_and_schemas.sql", "002_platform_core.sql",
    "003_tenant_onboarding.sql", "004_tenant_security.sql",
    "005_onboarding_authorization.sql", "006_shared_identity_permissions.sql",
    "007_foundation_boundaries.sql", "008_active_session_context.sql",
    "009_shared_master_references.sql", "010_administration_documents.sql",
    "011_administration_treasury.sql", "012_administration_portfolio_expenses.sql",
    "013_administration_integrity_security.sql", "014_administration_parties.sql",
    "015_frontend_context.sql", "016_operations_orders.sql",
    "017_catalog_products.sql", "018_operations_nodes.sql",
    "019_catalog_inventory.sql", "020_transport_drivers.sql",
    "021_catalog_categories.sql", "022_catalog_attributes.sql",
    "023_catalog_brands.sql", "024_catalog_suppliers.sql",
    "025_operations_preparation.sql", "026_operations_routes.sql",
    "027_digital_sales_ecommerce.sql", "028_catalog_migration_lookup.sql",
    "029_administration_migration_lookup.sql", "030_operations_migration_lookup.sql",
    "031_transport_migration_lookup.sql", "032_party_details.sql",
    "033_canonical_owner_permissions.sql", "034_zero_inventory_initialization.sql",
    "035_ves_currency_reference.sql", "036_usd_currency_reference.sql",
    "037_purchase_drafts.sql", "038_purchase_idempotency_binding.sql",
    "039_storefront_customer_identity.sql", "040_storefront_checkout.sql",
    "041_common_party_code.sql", "042_storefront_customer_portal.sql",
    "043_storefront_tenant_payments.sql", "044_customer_administration_profile.sql",
    "045_customer_legacy_contact_projection.sql",
    "046_sales_order_command.sql",
    "047_sales_confirmation_contract.sql",
    "048_sales_read_model.sql",
    "049_storefront_customer_payment_methods.sql",
    "050_storefront_store_payment_methods.sql",
    "051_operations_preparation_flow.sql",
    "052_operations_order_history_read.sql",
    "053_operations_order_cancellation_notes.sql",
    "054_finance_payment_review.sql",
    "055_finance_receipts_history.sql",
    "056_finance_receipt_exchange_rate.sql",
    "057_storefront_payment_declaration.sql",
    "057_operations_orders_search.sql",
    "058_driver_delivery_flow.sql",
    "059_delivery_contract_consistency.sql",
    "060_operations_order_delivery_trace.sql",
    "061_driver_route_history.sql",
    "062_driver_route_start.sql",
    "063_operations_order_returns.sql",
    "064_finance_order_return_settlement.sql",
    "065_order_customer_snapshot_contact.sql",
    "066_operations_order_cancellation_matrix.sql",
    "067_sales_administrative_order_origin.sql",
    "068_finance_cancelled_payment_trace.sql",
    "069_finance_cancelled_order_refunds.sql",
    "070_operations_directories_pagination.sql",
    "071_catalog_product_relations.sql",
    "072_catalog_pagination.sql",
    "073_catalog_inventory_product_visibility.sql",
    "074_storefront_nodes_variants.sql",
    "075_canonical_exchange_rates.sql",
    "076_company_fiscal_frontend_context.sql",
    "077_company_fiscal_profile.sql",
    "078_finance_supplier_codes.sql",
    "079_inventory_product_category.sql",
    "080_inventory_product_preferred_supplier.sql",
    "081_storefront_zero_inventory_visibility.sql",
    "082_catalog_product_preferred_supplier_listing.sql",
    "083_storefront_customer_identity_reclaim.sql",
    "084_operations_orders_node_filter.sql",
    "085_finance_payment_reference_conflicts.sql",
    "086_operations_route_archive.sql",
    "087_transport_delivery_methods.sql",
    "088_storefront_pickup.sql",
    "089_delivery_methods_public_query.sql",
    "090_delivery_methods_publication_source.sql",
    "091_checkout_payment_reference_uniqueness.sql",
    "092_storefront_delivery_quotes.sql",
    "093_delivery_quote_distance_requirements.sql",
    "094_nodes_crud_delivery_method_archive.sql",
    "095_delivery_method_archive_guard.sql",
    "096_node_archive_guard.sql",
    "097_archived_node_delete.sql",
    "098_node_restore.sql",
    "099_node_archive_default_filter.sql",
    "100_delivery_method_restore.sql",
    "101_effective_module_catalog.sql",
    "102_installation_resource_sets.sql",
    "103_installation_plan_guards.sql",
    "104_installation_control_access.sql",
    "105_storefront_original_presentation.sql",
    "106_installation_deployment_runs.sql",
    "107_deployment_plan_supersession.sql",
    "108_deployment_run_superseded_status.sql",
    "109_no_mutation_adoption_completion.sql",
    "110_control_plane_service_access.sql",
    "111_nexus_shipping_provider_enforcement.sql",
    "112_finance_suppliers_tenant_catalog.sql",
    "113_nexus_provider_onboarding.sql",
    "114_finance_purchase_suggestions.sql",
    "115_finance_purchase_suggestion_commands.sql",
    "116_supplier_visit_frequency.sql",
    "117_supplier_first_visit.sql",
    "118_nexus_provider_onboarding_completion.sql",
    "119_purchase_order_origin.sql", "120_finance_chief_purchase_suggestions.sql",
    "121_chief_suggestion_replay_authorization.sql", "122_purchase_order_node_filter.sql",
    "123_chief_suggestion_editable_products.sql", "124_purchase_suggestion_edit_write_access.sql",
    "125_purchase_suggestion_write_approval.sql", "126_base_currency_only_purchase_approval.sql",
    "127_bcv_ves_purchase_approval.sql", "128_keep_usd_purchase_prices.sql",
    "129_usd_purchase_approval_rate_fallback.sql", "130_uonify_core_default_binding.sql",
    "131_purchase_suggestion_supplier_company_profile.sql",
    "132_purchase_suggestion_order_status.sql",
    "133_purchase_order_manual_status.sql",
    "134_purchase_order_status_listing.sql",
    "135_unify_purchase_order_status.sql",
    "136_purchase_order_status_open_write.sql",
    "137_purchase_suggestion_open_write.sql",
    "138_ecommerce_purchase_orders.sql",
    "139_ecommerce_purchase_cost_review.sql",
    "140_control_plane_customer_creation.sql",
    "141_inventory_purchase_receipt_count.sql",
    "142_tenant_owner_assignment.sql",
    "143_inventory_receipt_close.sql",
    "144_confirmed_tenant_owner_registration.sql",
    "145_frontend_context_company_visibility.sql",
    "146_frontend_context_company_projection.sql",
    "147_frontend_context_company_locale.sql",
    "148_nexus_provider_connection_read.sql",
    "149_nexus_provider_connection_disconnect.sql",
    "150_ecommerce_payment_provider_publication.sql",
    "151_customer_installation_activation_gate.sql",
    "152_stripe_checkout_payment_attempts.sql",
    "153_storefront_stripe_checkout_method.sql",
    "154_transport_company_currency.sql", "155_storefront_pickup_checkout_dispatch.sql", "156_storefront_pickup_checkout_recursion.sql", "157_eur_currency_reference.sql", "158_stripe_store_payment_methods.sql", "159_stripe_async_checkout_lifecycle.sql", "160_stripe_detected_payment_methods.sql", "161_delivery_pricing_company_currency.sql", "162_frontend_context_company_currency.sql", "163_user_company_store_preference.sql", "164_delete_empty_draft_store.sql", "165_storefront_domain_lifecycle.sql", "166_customer_connection_secret_references.sql",
    "167_paypal_provider_connection.sql", "168_paypal_payment_attempts.sql", "169_paypal_store_checkout.sql", "170_payment_provider_currencies.sql", "171_supplier_company_nodes.sql",
    "172_inventory_receipt_posts_stock_and_purchase_cost.sql",
    "173_inventory_catalog_pagination.sql", "174_purchase_order_auto_reference.sql",
    "175_storefront_catalog_pagination.sql",
    "175_inventory_receipt_uses_registered_supplier_invoice.sql",
    "176_purchase_completion_posts_inventory_and_cost.sql",
    "177_inventory_receipt_uses_supplier_invoice_cost.sql",
    "178_storefront_delivery_currency_diagnostic.sql",
    "179_storefront_pickup_checkout_contract.sql",
    "180_storefront_pickup_coordinate_normalization.sql",
    "181_storefront_pickup_without_geocoding.sql",
    "182_order_confirmation_payment_methods.sql",
    "183_storefront_delivery_quote_currency.sql",
    "184_block_cancellation_before_failed_delivery_receipt.sql",
    "185_sales_cancellation_accepts_reversed_reservation.sql",
    "186_damaged_returns_exclude_sellable_stock.sql",
    "187_return_receipt_zero_quantities.sql",
    "188_failed_delivery_partial_receipts.sql",
    "189_storefront_profile_international_phone.sql",
    "191_storefront_checkout_currency_precision.sql",
)
CONFIRMED_BASELINE_SCHEMAS = (
    '015_frontend_context.sql',
    '016_operations_orders.sql',
    '017_catalog_products.sql',
    '018_operations_nodes.sql',
    '019_catalog_inventory.sql',
    '020_transport_drivers.sql',
    '021_catalog_categories.sql',
    '022_catalog_attributes.sql',
    '023_catalog_brands.sql',
    '024_catalog_suppliers.sql',
    '025_operations_preparation.sql',
    '026_operations_routes.sql',
    '027_digital_sales_ecommerce.sql',
    '028_catalog_migration_lookup.sql',
    '029_administration_migration_lookup.sql',
    '030_operations_migration_lookup.sql',
    '031_transport_migration_lookup.sql',
    '032_party_details.sql',
    '033_canonical_owner_permissions.sql',
    '034_zero_inventory_initialization.sql',
    '035_ves_currency_reference.sql',
    '036_usd_currency_reference.sql',
    '037_purchase_drafts.sql',
    '038_purchase_idempotency_binding.sql',
)
SEED_FILES = ("001_module_catalog.sql",)
TEST_FILES = (
    "paypal_provider_connection_test.sql",
    "storefront_original_presentation_test.sql", "onboarding_model_test.sql",
    "onboarding_authorization_test.sql", "shared_identity_permissions_test.sql",
    "foundation_boundaries_test.sql", "active_session_context_test.sql",
    "foundation_idempotency_test.sql", "administration_parties_test.sql",
    "frontend_context_test.sql", "operations_orders_test.sql",
    "catalog_products_test.sql", "operations_nodes_inventory_test.sql",
    "transport_drivers_test.sql", "catalog_categories_test.sql",
    "catalog_attributes_test.sql", "catalog_brands_suppliers_test.sql",
    "operations_fulfillment_ecommerce_test.sql", "party_details_test.sql",
    "canonical_owner_permissions_test.sql", "ves_currency_reference_test.sql",
    "usd_currency_reference_test.sql",
    "purchase_drafts_test.sql",
    "storefront_customer_identity_test.sql",
    "storefront_customer_reclaim_test.sql",
    "common_party_code_test.sql",
    "customer_administration_test.sql",
    "customer_legacy_contact_test.sql",
    "sales_order_command_test.sql",
    "sales_confirmation_contract_test.sql",
    "sales_read_test.sql",
    "storefront_customer_payment_methods_test.sql",
    "storefront_store_payment_methods_test.sql",
    "operations_preparation_flow_test.sql",
    "operations_order_returns_test.sql",
    "finance_payment_reference_conflicts_test.sql",
    "checkout_payment_reference_uniqueness_test.sql",
    "storefront_delivery_quotes_test.sql",
    "operations_route_archive_test.sql",
    "storefront_pickup_test.sql",
    "delivery_method_restore_test.sql",
    "catalog_product_relations_test.sql",
    "catalog_pagination_test.sql",
    "catalog_inventory_product_visibility_test.sql",
    "canonical_exchange_rates_test.sql",
    "company_fiscal_profile_test.sql",
    "finance_supplier_codes_test.sql", "finance_purchase_suggestions_test.sql",
    "finance_chief_purchase_suggestions_test.sql", "installation_profiles_test.sql",
    "control_plane_service_access_test.sql", "nexus_shipping_provider_enforcement_test.sql",
    "nexus_provider_onboarding_test.sql", "uonify_core_default_binding_test.sql",
    "purchase_order_manual_status_test.sql",
    "purchase_order_status_listing_test.sql",
    "purchase_order_status_unification_test.sql",
    "ecommerce_purchase_orders_test.sql",
    "ecommerce_purchase_cost_review_test.sql",
    "control_plane_customer_creation_test.sql",
    "stripe_checkout_payment_attempts_test.sql",
    "stripe_detected_payment_methods_test.sql",
    "delivery_pricing_company_currency_test.sql",
    "user_company_store_preference_test.sql",
    "delete_empty_draft_store_test.sql",
    "storefront_domain_lifecycle_test.sql",
    "customer_connection_secret_references_test.sql",
    "payment_provider_currencies_test.sql",
    "storefront_checkout_currency_precision_test.sql",
    "storefront_phone_contract_test.sql",
    "supplier_company_nodes_test.sql",
)
SQL_FILES = SCHEMA_FILES + SEED_FILES + TEST_FILES


def lambda_handler(event, context):
    """Apply the packaged database model only after an explicit invocation."""
    correlation_id = getattr(context, "aws_request_id", "unknown")
    sql_dir = Path(__file__).parent / "sql"
    connection = open_connection()
    if event.get("action") == "purchase_suggestion_fixture":
        from purchase_suggestion_validation import execute
        try:
            return execute(connection, event, context)
        finally:
            connection.close()
    if event.get("action") == "sales_http_fixture":
        from sales_http_fixture import execute
        try:
            return execute(connection, event, context)
        finally:
            connection.close()
    if event.get("action") in ("inspect_sales_candidate", "validate_sales_candidate", "apply_sales_model", "concurrency_sales", "validate_sales_regressions"):
        from sales_validation import execute
        try:
            return execute(connection, event, context, open_connection)
        finally:
            connection.close()
    if event.get("action") == "inspect_common_party_code":
        from dev_validation import _dev_guard
        _dev_guard(context)
        try:
            connection.run("BEGIN READ ONLY")
            rows = connection.run("SELECT t.tenant_id::text,t.id::text,t.codigo,s.codigo,o.tercero_id::text FROM catalogo.terceros t JOIN catalogo.proveedores_catalogo s ON (s.tenant_id,s.tercero_id)=(t.tenant_id,t.id) LEFT JOIN catalogo.proveedores_catalogo o ON o.tenant_id=t.tenant_id AND o.codigo=t.codigo AND o.tercero_id<>t.id WHERE s.codigo IS DISTINCT FROM t.codigo ORDER BY t.tenant_id,t.id")
            definitions = connection.run("SELECT p.proname,md5(pg_get_functiondef(p.oid)) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE (n.nspname='administracion' AND p.proname IN ('party_write','party_write_v2')) OR (n.nspname='catalogo' AND p.proname='proveedor_actualizar') ORDER BY 1")
            return {"status":"succeeded","read_only":True,"discrepancies":rows,"routine_hashes":definitions,"fixture_runs":[r[0] for r in connection.run("SELECT code FROM plataforma.tenants WHERE code ~ '^qa_code_[0-9a-f]{32}$'")]}
        finally:
            connection.run("ROLLBACK")
            connection.close()
    if event.get("action") == "common_code_http_fixture":
        from common_code_validation import http_fixture
        try:
            return http_fixture(connection,event,context)
        finally:
            connection.close()
    if event.get("action") == "cleanup_common_party_code":
        from common_code_validation import cleanup
        try:
            return cleanup(connection,context,event.get("run",""))
        finally:
            connection.close()
    if event.get("action") == "concurrency_common_party_code":
        from common_code_validation import concurrency
        try:
            return concurrency(connection, context, open_connection)
        finally:
            connection.close()

    if event.get("action") in ("validate_party_details_candidate", "validate_purchase_drafts_candidate"):
        from dev_validation import _dev_guard
        _dev_guard(context)
        try:
            connection.run("BEGIN")
            purchase_candidate = event["action"] == "validate_purchase_drafts_candidate"
            candidate=(sql_dir / ("038_purchase_idempotency_binding.sql" if purchase_candidate else "032_party_details.sql")).read_text(encoding="utf-8")
            connection.run(candidate)
            connection.run((sql_dir / ("purchase_drafts_test.sql" if purchase_candidate else "party_details_test.sql")).read_text(encoding="utf-8"))
            return {"status":"succeeded","validation_only":True,"tests":"passed","committed":False}
        except Exception as error:
            details=error.args[0] if error.args and isinstance(error.args[0],dict) else {}
            # This action only parses our bundled static SQL; never return row DETAIL or credentials.
            return {"status":"failed","validation_only":True,"committed":False,
                "sqlstate":details.get("C","unknown"),"position":details.get("P"),
                "parser_message":str(details.get("M","candidate validation failed"))[:160],
                "parser_context":str(details.get("W",""))[:160]}
        finally:
            connection.run("ROLLBACK")
            connection.close()
    if event.get("action") == "seed_tumandaito_suppliers":
        from business_samples import seed
        try:
            return seed(connection, event, context)
        finally:
            connection.close()
    if event.get("action") in ("seed_refund_trace_fixture","inspect_refund_trace_fixture"):
        from refund_test_fixture import execute
        try:
            return execute(connection,event,context)
        finally:
            connection.close()
    if event.get("action") == "apply_phase6":
        try:
            return apply_phase6(connection, event, correlation_id)
        finally:
            connection.close()
    if event.get("action") == "bootstrap_tumandaito_branches":
        from dev_validation import bootstrap_tumandaito_branches
        try:
            return bootstrap_tumandaito_branches(connection, event, context)
        finally:
            connection.close()
    if event.get("action") == "bootstrap_tumandaito":
        from dev_validation import bootstrap_tumandaito
        try:
            return bootstrap_tumandaito(connection, event, context)
        finally:
            connection.close()
    if event.get("action") == "inspect_business_tenant":
        from dev_validation import inspect_business_tenant
        try:
            return inspect_business_tenant(connection, event, context)
        finally:
            connection.close()
    if event.get("action") == "inspect_phase6":
        from phase6_validation import inspect_phase6
        try:
            return inspect_phase6(connection, event, context)
        finally:
            connection.close()
    if event.get("action") == "party_fixture":
        from party_validation import fixture
        try:
            return fixture(connection, event, context)
        finally:
            connection.close()
    if event.get("action") == "provision_phase8_owner":
        from phase8_access import provision
        try:
            return provision(connection, event, context)
        finally:
            connection.close()
    if event.get("action") == "provision_uonify_finance_member":
        from uonify_access import provision_finance_member
        try:
            return provision_finance_member(connection, event, context)
        finally:
            connection.close()
    if event.get("action") == "provision_business_owner":
        from business_owner_access import provision
        try:
            return provision(connection, event, context)
        finally:
            connection.close()
    if event.get("action") == "manage_control_plane_service_grant":
        from control_plane_access import manage
        try:
            return manage(connection, event, context)
        finally:
            connection.close()
    if event.get("action") == "validate_administration":
        from administration_validation import validate, concurrency
        try:
            if event.get("mode") == "concurrency":
                return concurrency(connection, context, open_connection)
            return validate(connection, event, context)
        finally:
            connection.close()
    if event.get("action") in ("configure_dev_validation", "verify_dev_identity", "qa_membership_state", "qa_foundation_state", "inspect_foundation", "qa_dual_tenant", "qa_phase8_membership"):
        from dev_validation import configure, verify, membership_state, foundation_state, inspect_foundation, dual_tenant, phase8_membership
        try:
            actions = {"configure_dev_validation": configure, "verify_dev_identity": verify,
                       "qa_membership_state": membership_state, "qa_foundation_state": foundation_state,
                       "inspect_foundation": inspect_foundation, "qa_dual_tenant": dual_tenant,
                       "qa_phase8_membership": phase8_membership}
            return actions[event["action"]](connection, event, context)
        finally:
            connection.close()
    if event.get("action") == "configure_dev_storefront_payments":
        from storefront_validation import configure_payments
        try:
            return configure_payments(connection, event, context)
        finally:
            connection.close()
    if event.get("action") == "purchase_order_reference_backfill":
        from purchase_order_reference_backfill import execute
        try:
            return execute(connection, event, context)
        finally:
            connection.close()
    if event.get("action", "apply_model") not in ("apply_model", "apply_purchase_suggestions_model", "validate_purchase_suggestions_candidate", "apply_core_binding_model", "validate_core_binding_candidate", "validate_common_party_code_candidate", "validate_customer_admin_candidate", "apply_operations_model", "validate_operations_candidate", "apply_catalog_model", "validate_catalog_candidate", "apply_customer_phone_model", "validate_customer_phone_candidate", "apply_supplier_model", "validate_supplier_candidate", "apply_installation_model", "validate_installation_candidate", "apply_original_presentation_model", "validate_original_presentation_candidate", "apply_inventory_receipts_model", "validate_inventory_receipts_candidate"):
        connection.close()
        raise ValueError("Unsupported migration action")
    phase = "lock"
    filename = "none"
    committed_passes = 0
    # Fixed reviewed manifests; no event can supply arbitrary SQL filenames.
    applied_schema = ("051_operations_preparation_flow.sql", "026_operations_routes.sql",
                      "050_storefront_store_payment_methods.sql", "052_operations_order_history_read.sql",
                      "053_operations_order_cancellation_notes.sql", "054_finance_payment_review.sql",
                      "055_finance_receipts_history.sql", "056_finance_receipt_exchange_rate.sql",
                      "057_storefront_payment_declaration.sql", "057_operations_orders_search.sql", "058_driver_delivery_flow.sql",
                      "059_delivery_contract_consistency.sql", "060_operations_order_delivery_trace.sql",
                      "061_driver_route_history.sql", "062_driver_route_start.sql",
                      "063_operations_order_returns.sql", "064_finance_order_return_settlement.sql",
                      "065_order_customer_snapshot_contact.sql",
                      "066_operations_order_cancellation_matrix.sql",
                      "068_finance_cancelled_payment_trace.sql",
                      "069_finance_cancelled_order_refunds.sql")
    applied_schema += ("070_operations_directories_pagination.sql", "084_operations_orders_node_filter.sql", "085_finance_payment_reference_conflicts.sql", "086_operations_route_archive.sql", "087_transport_delivery_methods.sql", "088_storefront_pickup.sql", "089_delivery_methods_public_query.sql", "090_delivery_methods_publication_source.sql", "091_checkout_payment_reference_uniqueness.sql", "092_storefront_delivery_quotes.sql", "093_delivery_quote_distance_requirements.sql", "094_nodes_crud_delivery_method_archive.sql", "095_delivery_method_archive_guard.sql", "096_node_archive_guard.sql", "097_archived_node_delete.sql", "098_node_restore.sql", "099_node_archive_default_filter.sql", "100_delivery_method_restore.sql", "111_nexus_shipping_provider_enforcement.sql", "113_nexus_provider_onboarding.sql", "118_nexus_provider_onboarding_completion.sql", "148_nexus_provider_connection_read.sql", "149_nexus_provider_connection_disconnect.sql", "150_ecommerce_payment_provider_publication.sql")
    applied_schema += schema_files_for_batch(SCHEMA_FILES, "operations")
    operations = event.get("action") in ("apply_operations_model", "validate_operations_candidate")
    catalog = event.get("action") in ("apply_catalog_model", "validate_catalog_candidate")
    installation = event.get("action") in ("apply_installation_model", "validate_installation_candidate")
    original_presentation = event.get("action") in ("apply_original_presentation_model", "validate_original_presentation_candidate")
    inventory_receipts = event.get("action") in ("apply_inventory_receipts_model", "validate_inventory_receipts_candidate")
    installation_schema = ("102_installation_resource_sets.sql","103_installation_plan_guards.sql","104_installation_control_access.sql","106_installation_deployment_runs.sql","107_deployment_plan_supersession.sql","108_deployment_run_superseded_status.sql","109_no_mutation_adoption_completion.sql","110_control_plane_service_access.sql","140_control_plane_customer_creation.sql","142_tenant_owner_assignment.sql","144_confirmed_tenant_owner_registration.sql","151_customer_installation_activation_gate.sql") + FRONTEND_CONTEXT_SCHEMA + schema_files_for_batch(SCHEMA_FILES, "installation")
    inventory_receipt_schema = ("141_inventory_purchase_receipt_count.sql", "143_inventory_receipt_close.sql", "172_inventory_receipt_posts_stock_and_purchase_cost.sql", "175_inventory_receipt_uses_registered_supplier_invoice.sql", "176_purchase_completion_posts_inventory_and_cost.sql", "177_inventory_receipt_uses_supplier_invoice_cost.sql")
    selected_schema = inventory_receipt_schema if inventory_receipts else installation_schema if installation else ("071_catalog_product_relations.sql","072_catalog_pagination.sql","073_catalog_inventory_product_visibility.sql","074_storefront_nodes_variants.sql","075_canonical_exchange_rates.sql","077_company_fiscal_profile.sql","079_inventory_product_category.sql","080_inventory_product_preferred_supplier.sql","081_storefront_zero_inventory_visibility.sql","082_catalog_product_preferred_supplier_listing.sql","083_storefront_customer_identity_reclaim.sql","173_inventory_catalog_pagination.sql","175_storefront_catalog_pagination.sql") + FRONTEND_CONTEXT_SCHEMA if catalog else applied_schema[1:] if operations else applied_schema[:1]
    selected_tests = (("catalog_products_test.sql","catalog_brands_suppliers_test.sql","catalog_product_relations_test.sql","catalog_pagination_test.sql","catalog_inventory_product_visibility_test.sql","storefront_customer_identity_test.sql","storefront_customer_reclaim_test.sql","canonical_exchange_rates_test.sql","company_fiscal_profile_test.sql","frontend_context_test.sql") if catalog else ("operations_orders_test.sql", "operations_fulfillment_ecommerce_test.sql", "operations_nodes_inventory_test.sql",
                       "storefront_store_payment_methods_test.sql", "operations_order_returns_test.sql", "sales_confirmation_contract_test.sql",
                       "finance_payment_reference_conflicts_test.sql", "checkout_payment_reference_uniqueness_test.sql", "storefront_delivery_quotes_test.sql", "operations_route_archive_test.sql", "storefront_pickup_test.sql", "delivery_method_restore_test.sql", "nexus_shipping_provider_enforcement_test.sql", "nexus_provider_onboarding_test.sql", "stripe_checkout_payment_attempts_test.sql", "stripe_detected_payment_methods_test.sql", "delivery_pricing_company_currency_test.sql", "user_company_store_preference_test.sql", "delete_empty_draft_store_test.sql", "storefront_domain_lifecycle_test.sql", "paypal_provider_connection_test.sql", "payment_provider_currencies_test.sql", "storefront_checkout_currency_precision_test.sql") if operations else ("installation_profiles_test.sql", "control_plane_service_access_test.sql", "control_plane_customer_creation_test.sql", "customer_connection_secret_references_test.sql", "frontend_context_test.sql") if installation else
        ("operations_preparation_flow_test.sql", "operations_orders_test.sql", "operations_fulfillment_ecommerce_test.sql", "storefront_store_payment_methods_test.sql", "storefront_customer_payment_methods_test.sql", "customer_legacy_contact_test.sql", "customer_administration_test.sql", "common_party_code_test.sql", "administration_parties_test.sql", "party_details_test.sql", "catalog_brands_suppliers_test.sql"))
    if inventory_receipts:
        selected_tests = ()
    if original_presentation:
        selected_schema = ("105_storefront_original_presentation.sql",)
        selected_tests = ("storefront_original_presentation_test.sql",)
    if event.get("action") in ("apply_supplier_model", "validate_supplier_candidate"):
        selected_schema = ("171_supplier_company_nodes.sql",)
        selected_tests = ("supplier_company_nodes_test.sql",)
    if event.get("action") in ("apply_purchase_suggestions_model", "validate_purchase_suggestions_candidate"):
        selected_schema = ("132_purchase_suggestion_order_status.sql", "133_purchase_order_manual_status.sql", "134_purchase_order_status_listing.sql", "135_unify_purchase_order_status.sql", "136_purchase_order_status_open_write.sql", "137_purchase_suggestion_open_write.sql", "138_ecommerce_purchase_orders.sql", "139_ecommerce_purchase_cost_review.sql", "174_purchase_order_auto_reference.sql")
        selected_tests = ("finance_purchase_suggestions_test.sql", "finance_chief_purchase_suggestions_test.sql", "purchase_order_manual_status_test.sql", "purchase_order_status_listing_test.sql", "purchase_order_status_unification_test.sql", "ecommerce_purchase_orders_test.sql", "ecommerce_purchase_cost_review_test.sql", "purchase_drafts_test.sql")
    if event.get("action") in ("apply_core_binding_model", "validate_core_binding_candidate"):
        selected_schema = ("130_uonify_core_default_binding.sql",)
        selected_tests = ("uonify_core_default_binding_test.sql",)
    if event.get("action") in ("apply_customer_phone_model", "validate_customer_phone_candidate"):
        # Deliberately isolated: never recreate catalog/checkout/payment functions.
        selected_schema = ("189_storefront_profile_international_phone.sql",)
        selected_tests = ("storefront_phone_contract_test.sql",)
    if connection.run("SELECT to_regclass('administracion.perfiles_tercero') IS NOT NULL AND to_regclass('catalogo.proveedores_catalogo') IS NOT NULL AND EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='ventas_digitales' AND p.proname='checkout_crear') AND to_regprocedure('administracion.party_write_v2(uuid,text,text,uuid,text,text,bigint,text,jsonb,bigint,bigint)') IS NOT NULL AND NOT has_table_privilege('mastererp_app','catalogo.terceros','UPDATE')")[0][0] is not True:
        connection.close()
        raise RuntimeError("Compatible 001-040 baseline required; no automatic bootstrap")
    try:
        connection.run("SELECT pg_advisory_lock(734561903)")
        # Validate this candidate and effective-app tests in a transaction BEFORE committing DDL.
        # The trusted test has a terminal ROLLBACK; it also undoes the candidate schema.
        phase = "preflight"
        connection.run("BEGIN")
        try:
            for filename in selected_schema:
                connection.run((sql_dir / filename).read_text(encoding="utf-8"))
            for filename in selected_tests:
                run_rollback_fixture(connection, sql_dir / filename)
        finally:
            connection.run("ROLLBACK")
        if event.get("action") in ("validate_purchase_suggestions_candidate", "validate_common_party_code_candidate", "validate_customer_admin_candidate", "validate_operations_candidate", "validate_catalog_candidate", "validate_customer_phone_candidate", "validate_supplier_candidate", "validate_installation_candidate", "validate_original_presentation_candidate", "validate_inventory_receipts_candidate"):
            return {"status":"succeeded","tests":"passed","validation_only":True,
                    "committed_passes":0,"files_applied":list(selected_schema),
                    "schemas":[],"table_count":None,"correlation_id":correlation_id}
        # Commit the model independently of rollback-only fixtures. A second
        # application exercises repeatability before checking effective ACLs.
        for _ in range(2):
            phase = "schema" if committed_passes == 0 else "reapply"
            connection.run("BEGIN")
            try:
                for filename in selected_schema:
                    connection.run((sql_dir / filename).read_text(encoding="utf-8"))
                connection.run("COMMIT")
                committed_passes += 1
            except Exception:
                connection.run("ROLLBACK")
                raise
        for filename in selected_tests:
            phase = "tests"
            connection.run("BEGIN")
            try:
                run_rollback_fixture(connection, sql_dir / filename)
            finally:
                connection.run("ROLLBACK")
        schemas = [row[0] for row in connection.run(
            "SELECT nspname FROM pg_namespace "
            "WHERE nspname IN ('plataforma', 'organizacion', 'auditoria', 'catalogo', 'administracion', 'operaciones', 'transporte', 'ventas_digitales') ORDER BY nspname"
        )]
        table_count = connection.run(
            "SELECT count(*) FROM information_schema.tables "
            "WHERE table_type = 'BASE TABLE' "
            "AND table_schema IN ('plataforma', 'organizacion', 'auditoria', 'catalogo', 'administracion', 'operaciones', 'transporte', 'ventas_digitales')"
        )[0][0]
        return {
            "status": "succeeded",
            "files_applied": list(selected_schema + selected_tests),
            "schemas": schemas,
            "table_count": table_count,
            "tests": "passed",
            "model_passes": committed_passes,
            "correlation_id": correlation_id,
        }
    except Exception as error:
        details = error.args[0] if error.args and isinstance(error.args[0], dict) else {}
        sqlstate = details.get("C", "unknown")
        raw_message = details.get("M") or str(error) or "migration failed"
        message = re.sub(r"[^A-Za-z0-9 _-]", "", raw_message)[:160]
        return {"status":"failed","tests":"failed","phase":phase,"file":filename,
                "sqlstate":sqlstate,"constraint":re.sub(r'[^A-Za-z0-9_]','',str(details.get('n','unknown'))),
                "candidate_message":message,"error_type":type(error).__name__,"committed_passes":committed_passes,
                "correlation_id":correlation_id}
    finally:
        try:
            connection.run("SELECT pg_advisory_unlock(734561903)")
        except Exception:
            pass
        connection.close()
