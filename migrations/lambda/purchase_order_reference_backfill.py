"""One-time, audited DEV backfill for the two reported TuMandaito purchase orders."""
from uuid import uuid4

from dev_validation import _dev_guard


TENANT_ID = "9095f990-c1f7-4ccb-953d-f84083331bd6"
COMPANY_ID = "8a13adba-1594-46e3-a41b-488fd91ea896"
ORDER_IDS = (
    "0897d095-ffb0-407a-bc63-2f91e08116bc",
    "2354f5b8-7728-4194-8466-11daeda75ff3",
)


def execute(connection, event, context):
    _dev_guard(context)
    if set(event) - {"action", "operation", "tenant_id", "company_id", "order_ids"}:
        raise ValueError("Unexpected backfill arguments")
    if (event.get("tenant_id") != TENANT_ID or event.get("company_id") != COMPANY_ID
            or tuple(event.get("order_ids", ())) != ORDER_IDS):
        raise ValueError("Backfill is restricted to the approved TuMandaito orders")
    operation = event.get("operation")
    if operation not in ("inspect", "apply"):
        raise ValueError("Unsupported backfill operation")

    correlation = str(uuid4())
    connection.run("BEGIN READ ONLY" if operation == "inspect" else "BEGIN")
    try:
        scope = connection.run(
            "SELECT c.id::text,c.legal_name,c.status,t.code,t.slug,t.status,(t.deleted_at IS NULL) "
            "FROM organizacion.companies c "
            "JOIN plataforma.tenants t ON t.id=c.tenant_id "
            "WHERE c.id=:company AND c.tenant_id=:tenant",
            company=COMPANY_ID, tenant=TENANT_ID,
        )
        if len(scope) != 1:
            raise ValueError("Approved tenant/company UUID pair not found")
        scope_row = scope[0]
        scope_details = {"company_name": str(scope_row[1]), "company_status": str(scope_row[2]),
                         "tenant_code": str(scope_row[3]), "tenant_slug": str(scope_row[4]),
                         "tenant_status": str(scope_row[5]), "tenant_not_deleted": bool(scope_row[6])}
        if operation == "apply":
            if (scope_details["company_status"] != "active" or scope_details["tenant_status"] != "active"
                    or not scope_details["tenant_not_deleted"]):
                raise ValueError("Approved tenant/company UUID pair is not active")
            connection.run("SELECT pg_advisory_xact_lock(hashtextextended(:key,0))",
                           key="mastererp-dev:tumandaito:purchase-order-reference-backfill:v1")
            connection.run("SELECT id FROM organizacion.companies WHERE id=:company FOR UPDATE",
                           company=COMPANY_ID)

        orders = connection.run(
            "SELECT d.id::text,d.fecha::text,d.numero,d.serie,d.cerrado,d.version,"
            "COALESCE(b.name,b.code,'') AS node,"
            "(SELECT count(*) FROM administracion.documentos child WHERE child.tenant_id=d.tenant_id "
            "AND child.empresa_id=d.empresa_id AND child.documento_origen_id=d.id) AS downstream_count "
            "FROM administracion.documentos d "
            "LEFT JOIN organizacion.branches b ON b.id=d.sucursal_id AND b.tenant_id=d.tenant_id "
            "WHERE d.tenant_id=:tenant AND d.empresa_id=:company AND d.clase='orden_compra' "
            "AND d.id IN (:first,:second) ORDER BY d.fecha,d.id",
            tenant=TENANT_ID, company=COMPANY_ID,
            first=ORDER_IDS[0], second=ORDER_IDS[1],
        )
        if len(orders) != len(ORDER_IDS) or {str(row[0]) for row in orders} != set(ORDER_IDS):
            raise ValueError("The approved order set changed; no rows were modified")

        # Use the existing company/year sequence; references already assigned are never changed.
        years = sorted({str(row[1])[:4] for row in orders})
        if len(years) != 1:
            raise ValueError("Approved orders span unexpected calendar years")
        year = years[0]
        existing = connection.run(
            "SELECT numero FROM administracion.documentos WHERE tenant_id=:tenant "
            "AND empresa_id=:company AND clase='orden_compra' AND numero LIKE :prefix",
            tenant=TENANT_ID, company=COMPANY_ID, prefix=f"OC-{year}-%",
        )
        sequences = []
        for row in existing:
            value = str(row[0] or "")
            suffix = value.removeprefix(f"OC-{year}-")
            if len(suffix) == 6 and suffix.isdigit():
                sequences.append(int(suffix))
        next_sequence = max(sequences, default=0) + 1
        proposed = {}
        for row in orders:
            identifier, date, number = str(row[0]), str(row[1]), row[2]
            if number:
                proposed[identifier] = str(number)
            else:
                proposed[identifier] = f"OC-{year}-{next_sequence:06d}"
                next_sequence += 1

        if operation == "inspect":
            members = connection.run(
                "SELECT ut.user_id::text,COALESCE(r.code,''),ut.status,u.status "
                "FROM plataforma.user_tenants ut JOIN plataforma.users u ON u.id=ut.user_id "
                "LEFT JOIN plataforma.roles r ON r.id=ut.role_id "
                "WHERE ut.tenant_id=:tenant ORDER BY ut.user_id LIMIT 50", tenant=TENANT_ID)
            connection.run("ROLLBACK")
            return {"status": "succeeded", "inspection_only": True, "scope": scope_details,
                    "members": [{"user_id": str(row[0]), "role": str(row[1]),
                                 "membership_status": str(row[2]), "user_status": str(row[3])}
                                for row in members],
                    "orders": [
                {"id": str(row[0]), "date": str(row[1]), "reference": proposed[str(row[0])],
                 "already_assigned": bool(row[2]), "closed": bool(row[4]), "version": int(row[5]),
                 "node": str(row[6]), "downstream_documents": int(row[7])} for row in orders]}

        if any(bool(row[4]) for row in orders):
            raise ValueError("A target order is sealed; no rows were modified")
        owners = connection.run(
            "SELECT ut.user_id::text FROM plataforma.user_tenants ut "
            "JOIN plataforma.roles r ON r.id=ut.role_id "
            "JOIN plataforma.users u ON u.id=ut.user_id "
            "WHERE ut.tenant_id=:tenant AND ut.status='active' AND u.status='active' "
            "AND r.code='tenant.owner' ORDER BY ut.user_id LIMIT 2", tenant=TENANT_ID)
        if not owners:
            raise ValueError("An active tenant owner is required for the audited update")
        actor = str(owners[0][0])
        connection.run("SET LOCAL ROLE mastererp_app")
        connection.run(
            "SELECT set_config('app.current_user_id',:actor,true),"
            "set_config('app.current_tenant_id',:tenant,true),"
            "set_config('app.current_company_id',:company,true),"
            "set_config('app.correlation_id',:correlation,true),"
            "set_config('app.current_operation','administration.purchase.order_compra.reference_backfill',true)",
            actor=actor, tenant=TENANT_ID, company=COMPANY_ID, correlation=correlation)
        allowed = connection.run(
            "SELECT plataforma.has_current_tenant_capability('erp.finance',"
            "'administration.purchases.write',CAST(:company AS uuid))", company=COMPANY_ID)
        if not allowed or allowed[0][0] is not True:
            raise ValueError("Tenant owner lacks purchase write capability")
        connection.run("RESET ROLE")

        updated = []
        for row in orders:
            identifier, current = str(row[0]), row[2]
            reference = proposed[identifier]
            if current:
                if str(current) != reference:
                    raise ValueError("A target order has a conflicting reference; no rows modified")
                continue
            # This changes only the missing internal reference. Existing
            # receipts/invoices keep the same order id and their contents.
            result = connection.run(
                "UPDATE administracion.documentos SET numero=:reference,version=version+1 "
                "WHERE id=:id AND tenant_id=:tenant AND empresa_id=:company "
                "AND clase='orden_compra' AND NULLIF(btrim(numero),'') IS NULL AND cerrado=false "
                "AND version=:version RETURNING id::text",
                reference=reference, id=identifier, tenant=TENANT_ID, company=COMPANY_ID,
                version=row[5])
            if len(result) != 1:
                raise ValueError("A target order changed concurrently; transaction rolled back")
            connection.run(
                "INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,"
                "action,correlation_id,metadata) VALUES(:tenant,:actor,'2.2.1-administration',"
                "'documento',:id,'administration.purchase.order_compra.reference_backfill',:correlation,"
                "jsonb_build_object('empresa_id',CAST(:company AS text),"
                "'referencia',CAST(:reference AS text),'resultado','succeeded'))",
                tenant=TENANT_ID, actor=actor, id=identifier, correlation=correlation,
                company=COMPANY_ID, reference=reference)
            updated.append({"id": identifier, "reference": reference})

        connection.run("SET CONSTRAINTS ALL IMMEDIATE")
        connection.run("COMMIT")
        return {"status": "succeeded", "applied": True, "updated": updated,
                "already_assigned": len(orders) - len(updated), "correlation_id": correlation}
    except Exception:
        try:
            connection.run("ROLLBACK")
        except Exception:
            pass
        raise
