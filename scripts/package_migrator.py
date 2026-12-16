"""Package only the official reviewed migration manifest, deterministically."""
import argparse
import ast
import pathlib
import zipfile


def package(destination, dependencies):
    root = pathlib.Path(__file__).resolve().parents[1]
    handler = root / "migrations/lambda/handler.py"
    tree = ast.parse(handler.read_text(encoding="utf-8-sig"))
    manifest = {node.targets[0].id: ast.literal_eval(node.value) for node in tree.body
                if isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name)
                and node.targets[0].id in ("SCHEMA_FILES", "SEED_FILES", "TEST_FILES")}
    files = {"handler.py": handler, "dev_validation.py": handler.with_name("dev_validation.py"),
             "phase6_validation.py": handler.with_name("phase6_validation.py"),
             "migration_runtime.py": handler.with_name("migration_runtime.py"),
             "migration_batches.py": handler.with_name("migration_batches.py")}
    for key, folder in (("SCHEMA_FILES", "schema"), ("SEED_FILES", "seeds"), ("TEST_FILES", "tests")):
        for name in manifest[key]:
            if "sql/" + name in files:
                raise ValueError("SQL basename collision")
            files["sql/" + name] = root / folder / name
    files["storefront_snapshot_export.py"] = handler.with_name("storefront_snapshot_export.py")
    files["salas_snapshot_plan.json"] = handler.with_name("salas_snapshot_plan.json")
    files["storefront_migration_inventory.py"] = handler.with_name("storefront_migration_inventory.py")
    files["dev_storefront_coverage.py"] = handler.with_name("dev_storefront_coverage.py")
    files["common_code_validation.py"] = handler.with_name("common_code_validation.py")
    files["business_samples.py"] = handler.with_name("business_samples.py")
    files["business_order_samples.py"] = handler.with_name("business_order_samples.py")
    files["business_owner_access.py"] = handler.with_name("business_owner_access.py")
    files["identity_link_access.py"] = handler.with_name("identity_link_access.py")
    files["control_plane_access.py"] = handler.with_name("control_plane_access.py")
    files["refund_test_fixture.py"] = handler.with_name("refund_test_fixture.py")
    files["party_validation.py"] = handler.with_name("party_validation.py")
    files["administration_validation.py"] = handler.with_name("administration_validation.py")
    files["sales_validation.py"] = handler.with_name("sales_validation.py")
    files["sales_concurrency.py"] = handler.with_name("sales_concurrency.py")
    files["purchase_suggestion_validation.py"] = handler.with_name("purchase_suggestion_validation.py")
    files["purchase_order_reference_backfill.py"] = handler.with_name("purchase_order_reference_backfill.py")
    files["sales_http_fixture.py"] = handler.with_name("sales_http_fixture.py")
    files["uonify_access.py"] = handler.with_name("uonify_access.py")
    for source in (root / "tests/administration").glob("*.sql"):
        files["administration_tests/" + source.name] = source
    allowed = {"pg8000", "scramp", "asn1crypto", "dateutil", "six.py"}
    for source in dependencies.rglob("*"):
        path = source.relative_to(dependencies)
        if source.is_file() and (path.parts[0] in allowed or path.parts[0].endswith(".dist-info")) and "__pycache__" not in path.parts:
            files[path.as_posix()] = source
    with zipfile.ZipFile(destination, "w") as archive:
        for name, source in sorted(files.items()):
            item = zipfile.ZipInfo(name, date_time=(2020, 1, 1, 0, 0, 0))
            item.compress_type = zipfile.ZIP_DEFLATED
            item.create_system = 3
            item.external_attr = 0o100644 << 16
            archive.writestr(item, source.read_bytes())
    print("Packaged manifest: " + ", ".join(manifest["SCHEMA_FILES"] + manifest["SEED_FILES"] + manifest["TEST_FILES"]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=pathlib.Path)
    parser.add_argument("--dependencies", type=pathlib.Path, required=True)
    args = parser.parse_args()
    package(args.destination, args.dependencies)
