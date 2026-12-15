"""Classify push paths without reapplying a model for code-only Lambda updates."""
import os,re,subprocess,sys
from pathlib import Path

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'migrations/lambda'))
from migration_batches import migration_batch

OPERATIONS_PATHS={
    'schema/050_storefront_store_payment_methods.sql',
    'schema/052_operations_order_history_read.sql',
    'schema/053_operations_order_cancellation_notes.sql',
    'schema/054_finance_payment_review.sql',
    'schema/055_finance_receipts_history.sql',
    'schema/056_finance_receipt_exchange_rate.sql',
    'schema/057_storefront_payment_declaration.sql',
    'schema/057_operations_orders_search.sql',
    'schema/058_driver_delivery_flow.sql',
    'schema/059_delivery_contract_consistency.sql',
    'schema/063_operations_order_returns.sql',
    'schema/141_inventory_purchase_receipt_count.sql',
    'schema/143_inventory_receipt_close.sql',
    'schema/068_finance_cancelled_payment_trace.sql',
    'schema/069_finance_cancelled_order_refunds.sql',
    'schema/085_finance_payment_reference_conflicts.sql',
    'schema/086_operations_route_archive.sql',
    'schema/087_transport_delivery_methods.sql',
    'schema/088_storefront_pickup.sql',
    'schema/089_delivery_methods_public_query.sql',
    'schema/090_delivery_methods_publication_source.sql',
    'schema/091_checkout_payment_reference_uniqueness.sql',
    'schema/092_storefront_delivery_quotes.sql',
    'schema/093_delivery_quote_distance_requirements.sql',
    'schema/094_nodes_crud_delivery_method_archive.sql',
    'schema/095_delivery_method_archive_guard.sql',
    'schema/096_node_archive_guard.sql',
    'schema/097_archived_node_delete.sql',
    'schema/098_node_restore.sql',
    'schema/099_node_archive_default_filter.sql',
    'schema/100_delivery_method_restore.sql',
    'schema/111_nexus_shipping_provider_enforcement.sql',
    'schema/113_nexus_provider_onboarding.sql',
    'schema/118_nexus_provider_onboarding_completion.sql',
    'schema/148_nexus_provider_connection_read.sql',
    'schema/149_nexus_provider_connection_disconnect.sql',
    'schema/150_ecommerce_payment_provider_publication.sql',
    'schema/152_stripe_checkout_payment_attempts.sql',
    'schema/153_storefront_stripe_checkout_method.sql',
    'schema/154_transport_company_currency.sql',
    'schema/155_storefront_pickup_checkout_dispatch.sql',
    'schema/156_storefront_pickup_checkout_recursion.sql',
    'schema/157_eur_currency_reference.sql',
    'schema/158_stripe_store_payment_methods.sql',
    'schema/159_stripe_async_checkout_lifecycle.sql',
    'schema/160_stripe_detected_payment_methods.sql',
    'schema/161_delivery_pricing_company_currency.sql',
    'schema/162_frontend_context_company_currency.sql',
    'schema/163_user_company_store_preference.sql',
    'schema/164_delete_empty_draft_store.sql',
    'schema/165_storefront_domain_lifecycle.sql',
    'tests/operations_fulfillment_ecommerce_test.sql',
    'tests/operations_nodes_inventory_test.sql',
    'schema/192_storefront_manual_payment_fields.sql',
    'schema/193_storefront_international_bank_transfer.sql',
    'schema/194_ecommerce_manual_payment_review.sql',
    'tests/storefront_store_payment_methods_test.sql',
    'tests/storefront_manual_payment_fields_test.sql',
    'tests/finance_payment_reference_conflicts_test.sql',
    'tests/operations_route_archive_test.sql',
    'tests/storefront_delivery_quotes_test.sql',
    'tests/storefront_pickup_test.sql',
    'tests/checkout_payment_reference_uniqueness_test.sql',
    'tests/delivery_method_restore_test.sql',
    'tests/nexus_shipping_provider_enforcement_test.sql',
    'tests/nexus_provider_onboarding_test.sql',
    'tests/stripe_checkout_payment_attempts_test.sql',
    'tests/stripe_detected_payment_methods_test.sql',
    'tests/paypal_provider_connection_test.sql',
    'tests/payment_provider_currencies_test.sql',
    'tests/delivery_pricing_company_currency_test.sql',
}

def batch_for_paths(requested,paths):
    if any(p in ('schema/171_supplier_company_nodes.sql','tests/supplier_company_nodes_test.sql') for p in paths):return 'supplier'
    if requested == 'customer_phone': return 'customer_phone'
    batch=requested or 'customer'
    numbered={migration_batch(p) for p in paths if p.startswith('schema/')}
    if 'customer_phone' in numbered or 'tests/storefront_phone_contract_test.sql' in paths:return 'customer_phone'
    if 'installation' in numbered:return 'installation'
    if 'operations' in numbered:return 'operations'
    if 'catalog' in numbered:return 'catalog'
    if any(p in ('tests/storefront_checkout_currency_precision_test.sql','tests/delivery_pricing_company_currency_test.sql','tests/user_company_store_preference_test.sql','tests/delete_empty_draft_store_test.sql','tests/storefront_domain_lifecycle_test.sql') for p in paths):return 'operations'
    if any(p in ('schema/141_inventory_purchase_receipt_count.sql','schema/143_inventory_receipt_close.sql','schema/172_inventory_receipt_posts_stock_and_purchase_cost.sql','schema/175_inventory_receipt_uses_registered_supplier_invoice.sql','schema/176_purchase_completion_posts_inventory_and_cost.sql','schema/177_inventory_receipt_uses_supplier_invoice_cost.sql') for p in paths):return 'inventory_receipts'
    if any(p in ('schema/130_uonify_core_default_binding.sql','tests/uonify_core_default_binding_test.sql') for p in paths):return 'core_binding'
    if any(p in ('schema/121_chief_suggestion_replay_authorization.sql','schema/120_finance_chief_purchase_suggestions.sql','tests/finance_chief_purchase_suggestions_test.sql','schema/114_finance_purchase_suggestions.sql','schema/115_finance_purchase_suggestion_commands.sql','tests/finance_purchase_suggestions_test.sql','schema/132_purchase_suggestion_order_status.sql','schema/133_purchase_order_manual_status.sql','tests/purchase_order_manual_status_test.sql','schema/134_purchase_order_status_listing.sql','tests/purchase_order_status_listing_test.sql','schema/135_unify_purchase_order_status.sql','tests/purchase_order_status_unification_test.sql','schema/136_purchase_order_status_open_write.sql','schema/137_purchase_suggestion_open_write.sql','schema/138_ecommerce_purchase_orders.sql','tests/ecommerce_purchase_orders_test.sql','schema/139_ecommerce_purchase_cost_review.sql','tests/ecommerce_purchase_cost_review_test.sql','schema/174_purchase_order_auto_reference.sql') for p in paths):return 'purchase_suggestions'
    if any(p in ('schema/105_storefront_original_presentation.sql','tests/storefront_original_presentation_test.sql') for p in paths):return 'original_presentation'
    if any(p in ('schema/102_installation_resource_sets.sql','schema/103_installation_plan_guards.sql',
                 'schema/104_installation_control_access.sql','schema/106_installation_deployment_runs.sql',
                 'schema/107_deployment_plan_supersession.sql','schema/108_deployment_run_superseded_status.sql',
                 'schema/109_no_mutation_adoption_completion.sql','schema/110_control_plane_service_access.sql',
                 'schema/140_control_plane_customer_creation.sql','schema/142_tenant_owner_assignment.sql','schema/144_confirmed_tenant_owner_registration.sql',
                 'schema/145_frontend_context_company_visibility.sql','schema/146_frontend_context_company_projection.sql','schema/147_frontend_context_company_locale.sql',
                 'schema/151_customer_installation_activation_gate.sql',
                 'schema/166_customer_connection_secret_references.sql',
                 'tests/installation_profiles_test.sql','tests/frontend_context_test.sql',
                 'tests/control_plane_service_access_test.sql','tests/control_plane_customer_creation_test.sql',
                 'tests/customer_connection_secret_references_test.sql') for p in paths):return 'installation'
    if any(p in ('schema/078_finance_supplier_codes.sql','schema/112_finance_suppliers_tenant_catalog.sql','tests/finance_supplier_codes_test.sql') for p in paths):return 'supplier'
    if any(p in ('schema/071_catalog_product_relations.sql','tests/catalog_product_relations_test.sql','schema/072_catalog_pagination.sql','tests/catalog_pagination_test.sql','schema/073_catalog_inventory_product_visibility.sql','tests/catalog_inventory_product_visibility_test.sql','schema/074_storefront_nodes_variants.sql','tests/storefront_customer_identity_test.sql','tests/storefront_customer_reclaim_test.sql','schema/075_canonical_exchange_rates.sql','tests/canonical_exchange_rates_test.sql','schema/076_company_fiscal_frontend_context.sql','schema/077_company_fiscal_profile.sql','schema/079_inventory_product_category.sql','schema/080_inventory_product_preferred_supplier.sql','schema/081_storefront_zero_inventory_visibility.sql','schema/082_catalog_product_preferred_supplier_listing.sql','schema/083_storefront_customer_identity_reclaim.sql','schema/101_effective_module_catalog.sql','schema/105_storefront_original_presentation.sql','schema/175_storefront_catalog_pagination.sql','tests/storefront_original_presentation_test.sql','tests/frontend_context_test.sql','tests/company_fiscal_profile_test.sql') for p in paths):return 'catalog'
    if any(p in OPERATIONS_PATHS for p in paths):return 'operations'
    if any(p in ('schema/046_sales_order_command.sql','tests/sales_order_command_test.sql',
                 'schema/047_sales_confirmation_contract.sql','tests/sales_confirmation_contract_test.sql',
                 'schema/048_sales_read_model.sql','tests/sales_read_test.sql',
                 'schema/067_sales_administrative_order_origin.sql')
           or p.startswith('migrations/lambda/sales_') for p in paths):return 'sales'
    return batch

def required(event,before,after):
    if event=='workflow_dispatch':return True  # Explicit Apply action retains its contract.
    if event!='push' or not re.fullmatch('[0-9a-f]{40}',before or '') or not re.fullmatch('[0-9a-f]{40}',after or ''):
        raise ValueError('Invalid workflow event or revision')
    if before=='0'*40:return True
    result=subprocess.run(['git','diff','--name-only',before,after,'--','schema/','seeds/','tests/'],capture_output=True,text=True,check=True)
    return bool(result.stdout.strip())

if __name__=='__main__':
    value='true' if required(os.environ['GITHUB_EVENT_NAME'],os.environ.get('BEFORE_SHA',''),os.environ['GITHUB_SHA']) else 'false'
    batch=os.environ.get('REQUESTED_BATCH') or 'customer'
    if os.environ['GITHUB_EVENT_NAME']=='push':
        before=os.environ['BEFORE_SHA']
        if before=='0'*40:raise ValueError('Initial push requires explicit reviewed batch')
        paths=subprocess.check_output(['git','diff','--name-only',before,os.environ['GITHUB_SHA']],text=True).splitlines()
        batch=batch_for_paths(batch,paths)
    if batch not in ('customer','sales','operations','catalog','supplier','installation','original_presentation','purchase_suggestions','core_binding','inventory_receipts','customer_phone'):raise ValueError('Unknown migration batch')
    with open(os.environ['GITHUB_OUTPUT'],'a',encoding='utf-8') as out:
        out.write('required='+value+'\n'+'batch='+batch+'\n')
    print('Database apply required: '+value)
