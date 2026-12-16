"""Read-only, metadata/counts-only inventory from the official DEV migrator VPC.
No SQL values supplied by callers are interpolated as identifiers or statements.
No credentials, customer rows or snapshots are returned or logged.
"""
import re
from uuid import UUID
from dev_validation import _dev_guard

SCHEMAS = ('ventas_digitales', 'catalogo', 'operaciones', 'administracion', 'organizacion', 'transporte')
IDENTIFIER = re.compile(r'^[a-z][a-z0-9_]*$')


def execute(connection, event, context):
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
        columns = connection.run("SELECT table_schema,table_name,column_name FROM information_schema.columns WHERE table_schema IN ('ventas_digitales','catalogo','operaciones','administracion','organizacion','transporte') ORDER BY table_schema,table_name,ordinal_position")
        tables = {}
        for schema, table, column in columns:
            if schema not in SCHEMAS or not IDENTIFIER.fullmatch(table) or not IDENTIFIER.fullmatch(column):
                raise ValueError('Unexpected source identifier')
            tables.setdefault((schema, table), []).append(column)
        inventory = []
        for (schema, table), fields in tables.items():
            entry = {'schema': schema, 'table': table, 'columns': fields}
            if 'tenant_id' not in fields:
                entry['scope'] = 'REFERENCE_REQUIRES_REVIEW'
            else:
                company_field = next((field for field in ('empresa_id', 'company_id') if field in fields), None)
                clause = 'tenant_id=:tenant::uuid'
                params = {'tenant': tenant}
                if company_field:
                    clause += f' AND "{company_field}"=:company::uuid'
                    params['company'] = company
                entry['scope'] = 'COMPANY' if company_field else 'TENANT_REQUIRES_MEMBERSHIP_REVIEW'
                entry['rows'] = connection.run(f'SELECT count(*) FROM "{schema}"."{table}" WHERE {clause}', **params)[0][0]
            inventory.append(entry)
        return {'status': 'succeeded', 'read_only': True, 'domain': event['domain'],
                'tenant_id': tenant, 'company_id': company, 'store_id': store, 'store_state': state,
                'companies_in_tenant': companies, 'tables': inventory, 'exported_rows': 0,
                'scope_complete': False, 'note': 'Counts only; dependencies outside listed schemas and tenant-only rows require review.'}
    finally:
        try:
            if begun:
                connection.run('ROLLBACK')
        finally:
            connection.close()
