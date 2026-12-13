"""Explicit owner-approved DEV identity link, invoked only through migration IAM."""
import hashlib
import json
from uuid import UUID,uuid4
from dev_validation import ISSUER,_dev_guard


def link(connection,event,context):
    _dev_guard(context)
    allowed={'action','operation','issuer','source_subject','target_subject','tenant_code','approved_link','inspection_fingerprint'}
    if (set(event)-allowed or event.get('tenant_code')!='tumandaito' or event.get('issuer')!=ISSUER
            or event.get('approved_link') is not True or event.get('operation') not in ('inspect','apply')):
        raise ValueError('Explicit DEV Tumandaito identity-link approval required')
    source=str(UUID(event['source_subject']));target=str(UUID(event['target_subject']))
    if source==target:raise ValueError('Distinct verified Cognito identities required')
    apply=event['operation']=='apply';correlation=str(uuid4());phase='inspect'
    connection.run('BEGIN' if apply else 'BEGIN READ ONLY')
    try:
        connection.run("SELECT pg_advisory_xact_lock(hashtextextended(:scope,0))",scope='mastererp-dev:identity-link:'+ISSUER)
        rows=connection.run("""SELECT e.user_id,t.id FROM plataforma.external_identities e
            JOIN plataforma.users u ON u.id=e.user_id
            JOIN plataforma.user_tenants m ON m.user_id=u.id
            JOIN plataforma.roles r ON r.id=m.role_id
            JOIN plataforma.tenants t ON t.id=m.tenant_id
            WHERE e.issuer=:issuer AND e.subject=:subject AND e.status='active'
            AND u.status='active' AND m.status='active' AND r.code='tenant.owner'
            AND t.code='tumandaito' AND t.slug='tumandaito' AND t.status='active' AND t.deleted_at IS NULL""",
            issuer=ISSUER,subject=source)
        if len(rows)!=1:raise ValueError('Unique existing active Tumandaito owner identity required')
        actor,tenant=map(str,rows[0])
        existing=connection.run('SELECT user_id,status FROM plataforma.external_identities WHERE issuer=:issuer AND subject=:subject',issuer=ISSUER,subject=target)
        if existing and (str(existing[0][0])!=actor or existing[0][1]!='active'):
            raise ValueError('Target identity already belongs to another user or is disabled; preserved unchanged')
        state=[ISSUER,source,target,actor,tenant,[[str(v) for v in row] for row in existing]]
        fingerprint=hashlib.sha256(json.dumps(state,sort_keys=True).encode()).hexdigest()
        changed=False
        if apply:
            if event.get('inspection_fingerprint')!=fingerprint:raise ValueError('Identity state changed; inspect again')
            if not existing:
                phase='link'
                connection.run("""INSERT INTO plataforma.external_identities(issuer,subject,user_id,status)
                    VALUES(:issuer,:subject,:actor,'active')""",issuer=ISSUER,subject=target,actor=actor)
                changed=True
        phase='verify'
        connection.run('SET LOCAL ROLE mastererp_app')
        if connection.run('SELECT current_user')[0][0]!='mastererp_app':raise ValueError('Application role verification required')
        resolved=connection.run('SELECT plataforma.resolve_external_identity(:issuer,:subject)',issuer=ISSUER,subject=source)[0][0]
        if str(resolved)!=actor:raise ValueError('Source identity resolution changed')
        target_verified=False
        if existing or apply:
            resolved=connection.run('SELECT plataforma.resolve_external_identity(:issuer,:subject)',issuer=ISSUER,subject=target)[0][0]
            if str(resolved)!=actor:raise ValueError('Target identity did not resolve to approved owner')
            target_verified=True
        connection.run("SELECT set_config('app.current_user_id',:actor,true),set_config('app.current_tenant_id',:tenant,true),set_config('app.correlation_id',:correlation,true)",actor=actor,tenant=tenant,correlation=correlation)
        if connection.run('SELECT plataforma.user_owns_current_tenant(:tenant)',tenant=tenant)[0][0] is not True:
            raise ValueError('Existing owner membership verification failed')
        context_data=connection.run('SELECT plataforma.current_frontend_context()')[0][0]
        permission_count=len(context_data['permissions'])
        connection.run('RESET ROLE')
        if changed:
            phase='audit'
            connection.run("""INSERT INTO auditoria.events(tenant_id,actor_user_id,module_code,entity_type,entity_id,action,correlation_id,metadata)
                VALUES(:tenant,:actor,'1.1-tenant-onboarding','external_identity',:actor,'dev.identity.explicitly_linked',:correlation,
                jsonb_build_object('resultado','succeeded','explicit_owner_approval',true,'target_identity_sha256',CAST(:digest AS text)))""",
                tenant=tenant,actor=actor,correlation=correlation,digest=hashlib.sha256((ISSUER+'|'+target).encode()).hexdigest())
            connection.run('SET CONSTRAINTS ALL IMMEDIATE')
        connection.run('COMMIT' if changed else 'ROLLBACK')
        return {'status':'succeeded','operation':event['operation'],'changed':changed,'tenant':'Tumandaito',
                'inspection_fingerprint':fingerprint,'target_linked':target_verified,'local_access_preserved':True,
                'membership_changed':False,'permissions_changed':False,'verified_as':'mastererp_app',
                'permission_count':permission_count,'correlation_id':correlation}
    except Exception as error:
        connection.run('ROLLBACK')
        details=error.args[0] if error.args and isinstance(error.args[0],dict) else {}
        return {'status':'failed','phase':phase,'changed':False,'sqlstate':details.get('C','unknown'),
                'reason':str(error)[:160] if isinstance(error,ValueError) else 'Identity link rejected; no changes committed',
                'correlation_id':correlation}
