"""Read-only, metadata/counts-only inventory from the official DEV migrator VPC.
No SQL values supplied by callers are interpolated as identifiers or statements.
No credentials, customer rows or snapshots are returned or logged.
"""
import re
from uuid import UUID
from dev_validation import _dev_guard

SCHEMAS = ('ventas_digitales', 'catalogo', 'operaciones', 'administracion', 'organizacion', 'transporte', 'integraciones', 'auditoria', 'plataforma')
IDENTIFIER = re.compile(r'^[a-z][a-z0-9_]*$')


def execute(connection, event, context):
    if event.get("action") == "export_storefront_snapshot":
        from storefront_snapshot_export import execute as export
        return export(connection, event, context)
    begun = False
    try:
        _dev_guard(context)
        if set(event) != {'action', 'domain', 'expected_tenant_id'} or event['domain'] != 'salascorreia.pt':
            raise ValueError('Unsupported migration inventory scope')
        expected_tenant = str(UUID(event['expected_tenant_id']))
        connection.run('BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY')
        begun = True
        connection.run("SET LOCAL statement_timeout='10000ms'")
        readonly = connection.run('SHOW transaction_read_only')[0][0]
        if readonly != 'on':
            raise RuntimeError('Read-only guard rejected')
        stores = connection.run('SELECT tenant_id::text,empresa_id::text,id::text,estado FROM ventas_digitales.tiendas WHERE dominio=:domain', domain=event['domain'])
        if len(stores) != 1 or stores[0][0] != expected_tenant:
            raise ValueError('Store/tenant scope mismatch')
        tenant, company, store, state = stores[0]
        companies = connection.run('SELECT count(*) FROM organizacion.companies WHERE tenant_id=:tenant::uuid', tenant=tenant)[0][0]
        if event["action"] == "inspect_storefront_runtime_context":
            locale = connection.run(
                "SELECT datcollate,datctype FROM pg_database WHERE datname=current_database()"
            )[0]
            bindings = connection.run("""
                SELECT b.id::text,b.installation_id::text,b.resource_set_id::text,
                       b.version,b.status,r.resource_ref,r.profile,r.status,
                       r.contract_version,i.status,i.environment,i.region
                FROM plataforma.company_resource_bindings b
                JOIN plataforma.resource_sets r
                  ON (r.tenant_id,r.installation_id,r.id)=
                     (b.tenant_id,b.installation_id,b.resource_set_id)
                JOIN plataforma.customer_installations i
                  ON (i.tenant_id,i.id)=(b.tenant_id,b.installation_id)
                WHERE b.tenant_id=:tenant::uuid AND b.company_id=:company::uuid
                  AND b.status IN ('PLANNED','ACTIVE','MIGRATING')
            """, tenant=tenant, company=company)
            fields = (
                "binding_id","installation_id","resource_set_id","binding_version",
                "binding_status","resource_ref","profile","resource_status",
                "contract_version","installation_status","environment","region"
            )
            return {
                "status":"succeeded","read_only":True,
                "tenant_id":tenant,"company_id":company,"store_id":store,
                "companies_in_tenant":companies,
                "database_collation":locale[0],"database_ctype":locale[1],
                "bindings":[dict(zip(fields,row)) for row in bindings]
            }
        columns = connection.run("SELECT table_schema,table_name,column_name FROM information_schema.columns WHERE table_schema IN ('ventas_digitales','catalogo','operaciones','administracion','organizacion','transporte','integraciones','auditoria') OR (table_schema='plataforma' AND table_name='idempotency_keys') ORDER BY table_schema,table_name,ordinal_position")
        tables = {}
        for schema, table, column in columns:
            if schema not in SCHEMAS or not IDENTIFIER.fullmatch(table) or not IDENTIFIER.fullmatch(column):
                raise ValueError('Unexpected source identifier')
            tables.setdefault((schema, table), []).append(column)
        relations = connection.run("SELECT n.nspname,c.relname,c.relkind,ARRAY(SELECT a.attname FROM pg_index i CROSS JOIN LATERAL unnest(i.indkey) WITH ORDINALITY k(attnum,pos) JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum=k.attnum WHERE i.indrelid=c.oid AND i.indisprimary AND k.pos<=i.indnkeyatts ORDER BY k.pos) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname IN ('ventas_digitales','catalogo','operaciones','administracion','organizacion','transporte','integraciones','auditoria','plataforma') AND c.relkind IN ('r','p','v','m') AND NOT c.relispartition")
        metadata = {(schema, table): {'relation_kind': kind, 'primary_key': list(keys or [])} for schema, table, kind, keys in relations}
        foreign_keys = connection.run("SELECT ns.nspname,src.relname,c.conname,nt.nspname,dst.relname,pg_get_constraintdef(c.oid) FROM pg_constraint c JOIN pg_class src ON src.oid=c.conrelid JOIN pg_namespace ns ON ns.oid=src.relnamespace JOIN pg_class dst ON dst.oid=c.confrelid JOIN pg_namespace nt ON nt.oid=dst.relnamespace WHERE c.contype='f' AND ns.nspname IN ('ventas_digitales','catalogo','operaciones','administracion','organizacion','transporte','integraciones','auditoria') ORDER BY ns.nspname,src.relname,c.conname")
        inventory = []
        for (schema, table), fields in tables.items():
            entry = {'schema': schema, 'table': table, 'columns': fields}
            entry.update(metadata.get((schema, table), {'relation_kind': 'UNKNOWN', 'primary_key': []}))
            if entry['relation_kind'] not in ('r', 'p'):
                entry['scope'] = 'DERIVED_OR_UNKNOWN_NOT_EXPORTED'
                inventory.append(entry)
                continue
            company_field = next((field for field in ('empresa_id', 'company_id') if field in fields), None)
            if 'tenant_id' not in fields and not company_field and not (schema == 'plataforma' and table == 'idempotency_keys'):
                entry['scope'] = 'REFERENCE_REQUIRES_REVIEW'
            else:
                params, clauses = {}, []
                if 'tenant_id' in fields:
                    clauses.append('tenant_id=:tenant::uuid')
                    params['tenant'] = tenant
                elif schema == 'plataforma' and table == 'idempotency_keys':
                    clauses.append('request_tenant_id=:tenant::uuid')
                    params['tenant'] = tenant
                if company_field:
                    clauses.append(f'"{company_field}"=:company::uuid')
                    params['company'] = company
                entry['scope'] = 'COMPANY' if company_field else 'TENANT_REQUIRES_MEMBERSHIP_REVIEW'
                entry['rows'] = connection.run(f'SELECT count(*) FROM "{schema}"."{table}" WHERE ' + ' AND '.join(clauses), **params)[0][0]
            inventory.append(entry)
        return {'status': 'succeeded', 'read_only': True, 'domain': event['domain'],
                'tenant_id': tenant, 'company_id': company, 'store_id': store, 'store_state': state,
                'companies_in_tenant': companies, 'tables': inventory,
                'foreign_keys': [{'schema': row[0], 'table': row[1], 'constraint': row[2], 'target_schema': row[3], 'target_table': row[4], 'definition': row[5]} for row in foreign_keys], 'exported_rows': 0,
                'scope_complete': False, 'note': 'Counts/keys only; derived views excluded; shared references, tenant-only rows and legacy idempotency without request_tenant_id require review.'}
    finally:
        try:
            if begun:
                connection.run('ROLLBACK')
        finally:
            connection.close()
