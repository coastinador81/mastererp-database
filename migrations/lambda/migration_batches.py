"""Canonical batch ownership for numbered migrations shared by CI and runtime."""
import re


OPERATIONS_MIGRATION_NUMBERS = frozenset(range(152, 166)) | frozenset({167, 168, 169, 170, 178, 179, 180, 181, 182, 183, 184, 185, 186, 187, 188, 191, 192, 193, 194})
INSTALLATION_MIGRATION_NUMBERS = frozenset({166})
CATALOG_MIGRATION_NUMBERS = frozenset({173})
CATALOG_MIGRATION_FILES = frozenset({"175_storefront_catalog_pagination.sql"})
FRONTEND_CONTEXT_SCHEMA = (
    "146_frontend_context_company_projection.sql",
    "162_frontend_context_company_currency.sql",
)


def migration_number(path):
    match = re.search(r"(?:^|/)([0-9]{3})_[^/]+\.sql$", path)
    return int(match.group(1)) if match else None


def migration_batch(path):
    if path.rsplit("/", 1)[-1] in CATALOG_MIGRATION_FILES:
        return "catalog"
    number = migration_number(path)
    if number == 189:
        return "customer_phone"
    if number in OPERATIONS_MIGRATION_NUMBERS:
        return "operations"
    if number in CATALOG_MIGRATION_NUMBERS:
        return "catalog"
    if number in INSTALLATION_MIGRATION_NUMBERS:
        return "installation"
    return None


def schema_files_for_batch(files, batch):
    return tuple(name for name in files if migration_batch(name) == batch)


def operations_model_schema(files):
    """Reviewed runtime order, also used by disposable PostgreSQL validation."""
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
    applied_schema += schema_files_for_batch(files, "operations")
    return applied_schema
