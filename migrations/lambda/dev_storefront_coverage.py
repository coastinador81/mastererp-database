"""Owner-authorized DEV store publication setting; no schema or global transport changes."""
import hashlib
import json
import os

TENANT = "9095f990-c1f7-4ccb-953d-f84083331bd6"
DOMAIN = "tienda-dev.uonify.com"
METHOD = "0cc5cb82-b53d-43d3-a599-86b29fc1857e"
FUNCTION = "arn:aws:lambda:us-west-1:277352717693:function:mastererp-dev-database-migrator"


def encode(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), default=str)


def digest(rows):
    return hashlib.sha256(encode(rows).encode()).hexdigest()


def without_limit(base, override):
    effective = {**base, **override}
    rules = effective.get("pricing_rules")
    if not isinstance(rules, list) or not rules:
        raise ValueError("Published pricing rules required")
    changed = []
    for rule in rules:
        if not isinstance(rule, dict):
            raise ValueError("Invalid published pricing rule")
        updated = dict(rule)
        if rule.get("kind") in ("DISTANCE", "MIXED"):
            updated.pop("maximum_km", None)
        changed.append(updated)
    return {**override, "pricing_rules": changed}


def execute(connection, event, context):
    if (os.environ.get("ENVIRONMENT") != "dev" or os.environ.get("DB_NAME") != "mastererp"
            or getattr(context, "invoked_function_arn", "") != FUNCTION):
        raise ValueError("DEV coverage guard rejected")
    mode = event.get("mode", "inspect")
    if mode not in ("inspect", "preflight", "apply", "restore"):
        raise ValueError("Unknown coverage operation")
    connection.run("BEGIN READ ONLY" if mode == "inspect" else "BEGIN")
    try:
        rows = connection.run("""SELECT p.tienda_id::text,p.nodo_id::text,p.version,
            p.configuracion,m.configuracion,p.empresa_id::text
          FROM ventas_digitales.tienda_metodos_entrega p
          JOIN ventas_digitales.tiendas s ON (s.tenant_id,s.empresa_id,s.id)=(p.tenant_id,p.empresa_id,p.tienda_id)
          JOIN transporte.metodos_entrega m ON (m.tenant_id,m.empresa_id,m.id)=(p.tenant_id,p.empresa_id,p.metodo_id)
          WHERE p.tenant_id=CAST(:tenant AS uuid) AND s.dominio=:domain AND s.estado='ACTIVE'
            AND p.metodo_id=CAST(:method AS uuid) AND p.habilitado AND m.activo
          ORDER BY p.nodo_id""" + (" FOR UPDATE OF p" if mode != "inspect" else ""),
          tenant=TENANT, domain=DOMAIN, method=METHOD)
        if not 1 <= len(rows) <= 10:
            raise ValueError("Expected limited active DEV publication set")
        before = [{"store":r[0], "node":r[1], "version":r[2], "configuration":r[3],
                   "base_configuration":r[4], "company":r[5]} for r in rows]
        source_hash = digest(before)
        if mode == "inspect":
            connection.run("ROLLBACK")
            return {"status":"succeeded", "read_only":True, "plan_hash":source_hash, "backup":before}
        if event.get("expected_hash") != source_hash:
            raise ValueError("Coverage configuration changed; inspect again")
        backup = event.get("backup", [])
        restore = {r["node"]:r for r in backup} if mode == "restore" else {}
        if mode == "restore" and (len(restore) != len(before) or set(restore) != {r["node"] for r in before}):
            raise ValueError("Exact original publication backup required")
        checks = []
        for row in before:
            updated = restore[row["node"]]["configuration"] if mode == "restore" else without_limit(row["base_configuration"], row["configuration"])
            result = connection.run("""UPDATE ventas_digitales.tienda_metodos_entrega
              SET configuracion=CAST(:configuration AS jsonb),version=version+1,actualizado_en=transaction_timestamp()
              WHERE tenant_id=CAST(:tenant AS uuid) AND tienda_id=CAST(:store AS uuid)
                AND nodo_id=CAST(:node AS uuid) AND metodo_id=CAST(:method AS uuid) AND version=:version
              RETURNING version""", configuration=encode(updated),tenant=TENANT,store=row["store"],
              node=row["node"],method=METHOD,version=row["version"])
            if len(result) != 1:
                raise ValueError("Concurrent publication modification")
            if mode != "restore":
                connection.run("SET LOCAL ROLE mastererp_app")
                role = connection.run("SELECT current_user")[0][0]
                rule = updated["pricing_rules"][0]
                quote = connection.run("SELECT transporte.tarifa_entrega_calcular(CAST(:rule AS jsonb),2,20)",rule=encode(rule))[0][0]
                connection.run("RESET ROLE")
                if role != "mastererp_app" or quote.get("eligible") is not True:
                    raise ValueError("Effective app role coverage validation failed")
                checks.append({"node":row["node"],"effective_role":role,"beyond_15km_eligible":True,"fee":quote.get("fee"),"currency":quote.get("currency")})
            connection.run("""INSERT INTO auditoria.events(tenant_id,module_code,entity_type,entity_id,action,metadata)
              VALUES(CAST(:tenant AS uuid),'digital_sales.ecommerce','tienda',CAST(:store AS uuid),
                'dev.storefront.coverage_configuration',CAST(:metadata AS jsonb))""",
              tenant=TENANT,store=row["store"],metadata=encode({"mode":mode,"node_id":row["node"],
              "source":"official-dev-migrator","owner_decision":"2026-12-15","before_hash":source_hash}))
        connection.run("SET CONSTRAINTS ALL IMMEDIATE")
        connection.run("ROLLBACK" if mode == "preflight" else "COMMIT")
        return {"status":"succeeded","mode":mode,"committed":mode!="preflight", "publications":len(before),
                "checks":checks,"backup":before,"plan_hash":source_hash}
    except Exception:
        connection.run("ROLLBACK")
        raise
