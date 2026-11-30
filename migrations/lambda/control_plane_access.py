"""Provision or revoke one explicit Uonify control-plane tenant grant in DEV."""
import hashlib
import re
from uuid import NAMESPACE_URL, UUID, uuid4, uuid5

ACCOUNT = "277352717693"
CAPABILITY = "installation.control"
GLOBAL_CAPABILITY = "customer.create"
ARN = re.compile(r"^arn:aws:iam::277352717693:role/uonify/uonify-dev-backend-[A-Za-z0-9+=,.@_-]+$")
APPROVAL = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:/-]{7,199}$")


def service_identity(principal_arn):
    """Return stable, non-login identity data without embedding the ARN in the email."""
    if not isinstance(principal_arn, str) or not ARN.fullmatch(principal_arn):
        raise ValueError("Exact Uonify DEV role ARN required")
    digest = hashlib.sha256(principal_arn.encode("utf-8")).hexdigest()
    return str(uuid5(NAMESPACE_URL, "mastererp-control-plane|" + principal_arn)), f"control-plane+{digest[:24]}@service.invalid"


def _contract(event):
    operation = event.get("operation")
    if operation not in ("inspect", "apply", "revoke", "apply_customer_create", "revoke_customer_create"):
        raise ValueError("supported control-plane grant operation required")
    try:
        tenant_id = str(UUID(str(event.get("tenant_id", ""))))
    except (ValueError, TypeError, AttributeError):
        raise ValueError("Exact tenant UUID required") from None
    approval = str(event.get("approval_reference", ""))
    if operation != "inspect" and not APPROVAL.fullmatch(approval):
        raise ValueError("Traceable approval reference required")
    principal_arn = str(event.get("principal_arn", ""))
    actor_id, email = service_identity(principal_arn)
    return operation, tenant_id, approval, principal_arn, actor_id, email


def _grant_state(active, users, memberships, principals, grants):
    if active:
        return "active"
    if grants and grants[0][0] == "REVOKED":
        return "revoked"
    if users or memberships or principals or grants:
        return "partial"
    return "absent"


def manage(connection, event, context):
    from dev_validation import _dev_guard
    _dev_guard(context)
    operation, tenant, approval, principal_arn, actor, email = _contract(event)
    correlation = str(uuid4())
    changed = False
    connection.run("BEGIN READ ONLY" if operation == "inspect" else "BEGIN")
    try:
        connection.run("SELECT pg_advisory_xact_lock(hashtextextended(:key,0))",
                       key="control-plane:" + principal_arn + ":" + tenant)
        tenant_rows = connection.run(
            "SELECT id FROM plataforma.tenants WHERE id=:tenant AND status='active' AND deleted_at IS NULL",
            tenant=tenant)
        roles = connection.run("SELECT id FROM plataforma.roles WHERE code='tenant.owner'")
        if len(tenant_rows) != 1 or len(roles) != 1:
            raise ValueError("Active tenant and unique owner role required")
        role = str(roles[0][0])
        users = connection.run(
            "SELECT email,status,identity_provider,external_identity_id FROM plataforma.users WHERE id=:actor",
            actor=actor)
        memberships = connection.run(
            "SELECT id,role_id,status,permissions_override FROM plataforma.user_tenants WHERE tenant_id=:tenant AND user_id=:actor",
            tenant=tenant, actor=actor)
        principals = connection.run(
            "SELECT id,status,principal_arn FROM plataforma.control_plane_principals WHERE actor_user_id=:actor OR principal_arn=:arn",
            actor=actor, arn=principal_arn)
        grants = []
        global_grants = []
        if principals:
            grants = connection.run(
                "SELECT status,capability FROM plataforma.control_plane_tenant_grants WHERE principal_id=:principal AND tenant_id=:tenant",
                principal=str(principals[0][0]), tenant=tenant)
            global_grants = connection.run(
                "SELECT status,capability FROM plataforma.control_plane_global_grants WHERE principal_id=:principal",
                principal=str(principals[0][0]))
        if users and (len(users) != 1 or str(users[0][0]) != email or users[0][2] != "service" or users[0][3] is not None):
            raise ValueError("Existing service identity differs; preserved unchanged")
        if memberships and (len(memberships) != 1 or str(memberships[0][1]) != role or memberships[0][3] != {}):
            raise ValueError("Existing service membership differs; preserved unchanged")
        if principals and (len(principals) != 1 or principals[0][2] != principal_arn):
            raise ValueError("Existing service principal differs; preserved unchanged")
        if grants and (len(grants) != 1 or grants[0][1] != CAPABILITY):
            raise ValueError("Existing tenant grant differs; preserved unchanged")
        if global_grants and (len(global_grants) != 1 or global_grants[0][1] != GLOBAL_CAPABILITY):
            raise ValueError("Existing global grant differs; preserved unchanged")
        active = bool(users and users[0][1] == "active" and memberships and memberships[0][2] == "active"
                      and principals and principals[0][1] == "ACTIVE" and grants and grants[0][0] == "ACTIVE")
        state = _grant_state(active, users, memberships, principals, grants)
        global_active = bool(active and global_grants and global_grants[0][0] == "ACTIVE")
        if operation == "apply_customer_create":
            if not active:
                raise ValueError("Active tenant control grant required before global grant")
            if not global_active:
                connection.run("""INSERT INTO plataforma.control_plane_global_grants(principal_id,capability,status)
                    VALUES(:principal,:capability,'ACTIVE') ON CONFLICT(principal_id,capability)
                    DO UPDATE SET status='ACTIVE',updated_at=transaction_timestamp()""",
                    principal=str(principals[0][0]), capability=GLOBAL_CAPABILITY)
                changed = True
            state = "active"
        elif operation == "revoke_customer_create":
            if global_active:
                connection.run("""UPDATE plataforma.control_plane_global_grants
                    SET status='REVOKED',updated_at=transaction_timestamp()
                    WHERE principal_id=:principal AND capability=:capability""",
                    principal=str(principals[0][0]), capability=GLOBAL_CAPABILITY)
                changed = True
            state = "revoked" if global_grants else "absent"
        elif operation == "apply" and not active:
            connection.run("""INSERT INTO plataforma.users(id,email,display_name,status,identity_provider)
                VALUES(:actor,CAST(:email AS citext),'Uonify control plane','active','service')
                ON CONFLICT(id) DO UPDATE SET status='active',updated_at=transaction_timestamp()""",
                actor=actor, email=email)
            connection.run("""INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status,permissions_override,joined_at)
                VALUES(:tenant,:actor,:role,'active','{}',transaction_timestamp())
                ON CONFLICT(tenant_id,user_id) DO UPDATE SET status='active',updated_at=transaction_timestamp()""",
                tenant=tenant, actor=actor, role=role)
            principal = str(connection.run("""INSERT INTO plataforma.control_plane_principals(actor_user_id,principal_arn,status)
                VALUES(:actor,:arn,'ACTIVE') ON CONFLICT(principal_arn) DO UPDATE SET status='ACTIVE',updated_at=transaction_timestamp()
                RETURNING id""", actor=actor, arn=principal_arn)[0][0])
            connection.run("""INSERT INTO plataforma.control_plane_tenant_grants(principal_id,tenant_id,capability,status)
                VALUES(:principal,:tenant,:capability,'ACTIVE') ON CONFLICT(principal_id,tenant_id,capability)
                DO UPDATE SET status='ACTIVE',updated_at=transaction_timestamp()""",
                principal=principal, tenant=tenant, capability=CAPABILITY)
            changed = True
            state = "active"
        elif operation == "revoke" and active:
            connection.run("UPDATE plataforma.control_plane_tenant_grants SET status='REVOKED',updated_at=transaction_timestamp() WHERE principal_id=:principal AND tenant_id=:tenant AND capability=:capability",
                           principal=str(principals[0][0]), tenant=tenant, capability=CAPABILITY)
            connection.run("UPDATE plataforma.user_tenants SET status='inactive',updated_at=transaction_timestamp() WHERE tenant_id=:tenant AND user_id=:actor",
                           tenant=tenant, actor=actor)
            changed = True
            state = "revoked"
        if changed:
            provisioned = operation in ("apply", "apply_customer_create")
            action = "control_plane.grant.provisioned" if provisioned else "control_plane.grant.revoked"
            audited_capability = GLOBAL_CAPABILITY if "customer_create" in operation else CAPABILITY
            connection.run("""INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
                VALUES(:tenant,:actor,'1.1-tenant-onboarding','control_plane_principal',:actor,:action,:correlation,
                jsonb_build_object('capability',CAST(:capability AS text),
                'approval_reference',CAST(:approval AS text),
                'principal_arn_sha256',CAST(:digest AS text)))""",
                tenant=tenant, actor=actor, action=action, correlation=correlation, capability=audited_capability,
                approval=approval, digest=hashlib.sha256(principal_arn.encode("utf-8")).hexdigest())
        connection.run("COMMIT" if changed else "ROLLBACK")
        return {"status": "succeeded", "operation": operation, "changed": changed,
                "tenant_id": tenant, "capability": GLOBAL_CAPABILITY if "customer_create" in operation else CAPABILITY, "grant": state,
                "correlation_id": correlation}
    except Exception:
        connection.run("ROLLBACK")
        raise
