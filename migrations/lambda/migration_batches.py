"""Canonical batch ownership for numbered migrations shared by CI and runtime."""
import re


OPERATIONS_MIGRATION_NUMBERS = frozenset(range(152, 166)) | frozenset({167, 168, 169, 170, 178, 179, 180, 181, 182, 183, 184, 185, 186, 187, 188, 191, 192})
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
