"""Runtime helpers extracted from the migration handler to keep it maintainable."""
import base64
import hashlib
import json
import os
import re
import ssl

import boto3
import pg8000.native

PHASE6_SOURCE_SHA256 = "6a6d9c5030bd7c63070a91876b9114b0d8d36553cddf8c15bc103589084a212d"
PHASE6_ARTIFACTS = (
    ("catalog", "5f71a6bc3b340d057cdda6dae45ec639d9ab28ff06fbfbcb95201593f1d7a2a2"),
    ("customers", "2a6c2d3666f653a544b6fa8fb68389b8bdcc3dd99b0a2c502f2cbcfdb8a1dac0"),
    ("operations", "dce9404d080bfd4fa4d1bfef4bf158614ee7fff80c07ad4058c1c20e35f32ccb"),
    ("storefront", "dfbbf3b5f11773dd24c3853569f8d6b6ad064defc7707db2d9f3a804097a239e"),
)
PHASE6_SAFE_FAILURES = {
    "Customer not found", "Driver not found", "Inventory not found", "Node not found",
    "Driver unavailable", "Insufficient inventory", "Invalid node transition",
    "Invalid order transition", "Invalid preparation state", "Invalid route transition",
    "Invalid stop state", "Items pending", "Order not confirmed", "Order not preparing",
    "Order not route-ready", "Payment not ready", "Stock below reservations", "Stops pending",
    "Order not found", "Preparation item not found", "Preparation not found",
    "Product not found", "Reservation not found", "Route not found", "Stop not found",
}


def run_rollback_fixture(connection, path):
    text = path.read_text(encoding="utf-8").strip()
    if not text.startswith("BEGIN;") or not text.endswith("ROLLBACK;"):
        raise ValueError("Rollback fixture boundaries required")
    connection.run("SAVEPOINT rollback_fixture")
    try:
        connection.run(text[len("BEGIN;"):-len("ROLLBACK;")])
        connection.run("SET CONSTRAINTS ALL IMMEDIATE")
    except Exception:
        connection.run("ROLLBACK TO SAVEPOINT rollback_fixture")
        connection.run("RESET ROLE")
        connection.run("RELEASE SAVEPOINT rollback_fixture")
        raise
    connection.run("ROLLBACK TO SAVEPOINT rollback_fixture")
    connection.run("RESET ROLE")
    connection.run("RELEASE SAVEPOINT rollback_fixture")


def apply_phase6(connection, event, correlation_id):
    if (os.environ.get("ENVIRONMENT") != "dev" or os.environ.get("DB_NAME") != "mastererp"
            or event.get("source_sha256") != PHASE6_SOURCE_SHA256):
        raise ValueError("Phase 6 DEV guard rejected")
    supplied = event.get("artifacts")
    if not isinstance(supplied, dict) or set(supplied) != {name for name, _ in PHASE6_ARTIFACTS}:
        raise ValueError("Exact phase 6 artifact set required")
    applied = []
    for name, expected_hash in PHASE6_ARTIFACTS:
        try:
            body = base64.b64decode(supplied[name], validate=True)
            if len(body) > 150_000 or hashlib.sha256(body).hexdigest() != expected_hash:
                raise ValueError("Phase 6 artifact rejected: " + name)
            sql = body.decode("utf-8")
            sql = "\n".join(line for line in sql.splitlines() if not line.startswith("\\set"))
            if any(token in sql.upper() for token in ("INSERT INTO", "UPDATE ", "DELETE FROM", "TRUNCATE ", "DROP ")):
                raise ValueError("Direct DML/DDL rejected: " + name)
            connection.run(sql)
            applied.append({"name": name, "sha256": expected_hash})
        except Exception as error:
            try:
                connection.run("ROLLBACK")
            except Exception:
                pass
            details = error.args[0] if error.args and isinstance(error.args[0], dict) else {}
            reason = details.get("M", "unknown")
            if reason not in PHASE6_SAFE_FAILURES:
                reason = "unknown"
            constraint = str(details.get("n", "unknown"))
            if not re.fullmatch(r"[a-z0-9_]{1,100}", constraint):
                constraint = "unknown"
            raise RuntimeError("Phase 6 load failed; artifact=" + name + "; sqlstate="
                               + details.get("C", "unknown") + "; reason=" + reason
                               + "; constraint=" + constraint) from None
    return {"status": "succeeded", "source_sha256": PHASE6_SOURCE_SHA256,
            "artifacts": applied, "correlation_id": correlation_id}


def open_connection():
    secret = boto3.client("secretsmanager").get_secret_value(SecretId=os.environ["DB_SECRET_ARN"])
    settings = json.loads(secret["SecretString"])
    return pg8000.native.Connection(user=settings["username"],password=settings["password"],
        host=os.environ["DB_HOST"],port=int(settings.get("port",5432)),
        database=os.environ.get("DB_NAME","mastererp"),ssl_context=ssl.create_default_context())
