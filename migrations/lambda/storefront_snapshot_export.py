"""Authorized READ ONLY export to a private Lambda response; never log the result.
Snapshot staging only: does not provision DynamoDB, copy credentials or switch traffic.
"""
import hashlib
import json
from pathlib import Path
import re
from dev_validation import _dev_guard

IDENTIFIER = re.compile(r'^[a-z][a-z0-9_]*$')
MAX_BYTES = 2 * 1024 * 1024
MAX_ROWS = 10000
OPERATION_PREFIXES = ('digital_sales.', 'catalog.', 'inventory.', 'operations.', 'administration.', 'transport.')


def identifier(value):
    if not isinstance(value, str) or not IDENTIFIER.fullmatch(value):
        raise ValueError('Invalid packaged identifier')
    return '"' + value + '"'


def direct_scope(table):
    fields = table['columns']
    clauses = []
    if 'tenant_id' in fields:
        clauses.append('t.tenant_id=:tenant::uuid')
    company = next((field for field in ('empresa_id', 'company_id') if field in fields), None)
    if company:
        clauses.append('t.' + identifier(company) + '=:company::uuid')
    if not clauses:
        raise ValueError('Missing direct scope')
    return ' AND '.join(clauses)


def scope_for(table, plan):
    mode = table['mode']
    if mode in ('tenant_company', 'tenant_single_company', 'company_only'):
        return direct_scope(table)
    if mode == 'currency_reference':
        return 't.codigo=ANY(:currencies)'
    if mode == 'currency_rates':
        return 't.moneda_base=ANY(:currencies) AND t.moneda_cotizada=ANY(:currencies)'
    if mode == 'payment_event_parent':
        return 'EXISTS (SELECT 1 FROM integraciones.proveedor_pago_intentos p WHERE p.id=t.intento_id AND p.tenant_id=:tenant::uuid AND p.empresa_id=:company::uuid)'
    if mode == 'operational_idempotency':
        references = []
        for source in plan['tables']:
            if source['mode'] not in ('tenant_company', 'tenant_single_company', 'company_only') or 'idempotency_key' not in source['columns']:
                continue
            name = identifier(source['schema']) + '.' + identifier(source['table'])
            references.append('SELECT t.idempotency_key FROM ' + name + ' t WHERE ' + direct_scope(source))
        if not references:
            raise ValueError('No operational idempotency references')
        patterns = ' OR '.join('t.operation LIKE :op' + str(index) for index in range(len(OPERATION_PREFIXES)))
        return '(t.request_tenant_id=:tenant::uuid AND (' + patterns + ')) OR t.idempotency_key IN (' + ' UNION '.join(references) + ')'
    raise ValueError('Unsupported packaged export scope')


def execute(connection, event, context):
    begun = False
    try:
        _dev_guard(context)
        raw_plan = Path(__file__).with_name('salas_snapshot_plan.json').read_bytes()
        plan_hash = hashlib.sha256(raw_plan).hexdigest()
        plan = json.loads(raw_plan)
        if (set(event) != {'action', 'domain', 'expected_tenant_id', 'plan_sha256'}
                or event.get('plan_sha256') != plan_hash or event.get('domain') != plan['domain']
                or event.get('expected_tenant_id') != plan['tenant_id']):
            raise ValueError('Export does not match reviewed packaged plan')
        connection.run('BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY')
        begun = True
        connection.run("SET LOCAL statement_timeout='10000ms'")
        connection.run("SET LOCAL TIME ZONE 'UTC'")
        if connection.run('SHOW transaction_read_only')[0][0] != 'on':
            raise RuntimeError('Read-only guard rejected')
        params = {'tenant': plan['tenant_id'], 'company': plan['company_id']}
        store = connection.run('SELECT tenant_id::text,empresa_id::text,id::text FROM ventas_digitales.tiendas WHERE dominio=:domain', domain=plan['domain'])
        if store != [[plan['tenant_id'], plan['company_id'], plan['store_id']]]:
            raise ValueError('Store scope changed')
        if connection.run('SELECT count(*) FROM organizacion.companies WHERE tenant_id=:tenant::uuid', tenant=plan['tenant_id'])[0][0] != 1:
            raise ValueError('Tenant-only membership requires reassessment')
        source_columns = connection.run("SELECT table_schema,table_name,column_name FROM information_schema.columns WHERE table_schema IN ('ventas_digitales','catalogo','operaciones','administracion','organizacion','transporte','integraciones','auditoria') OR (table_schema='plataforma' AND table_name='idempotency_keys') ORDER BY table_schema,table_name,ordinal_position")
        actual = {}
        for schema, table, column in source_columns:
            actual.setdefault((schema, table), []).append(column)
        changed = [table['schema'] + '.' + table['table'] for table in plan['tables'] if set(actual.get((table['schema'], table['table']), [])) != set(table['columns'])]
        if changed:
            raise ValueError('Source schema differs from reviewed plan: ' + ','.join(changed))
        currencies = connection.run("SELECT base_currency_code::text FROM organizacion.companies WHERE tenant_id=:tenant::uuid AND id=:company::uuid UNION SELECT jsonb_array_elements_text(to_jsonb(secondary_currency_codes)) FROM organizacion.companies WHERE tenant_id=:tenant::uuid AND id=:company::uuid UNION SELECT moneda::text FROM operaciones.pedidos WHERE tenant_id=:tenant::uuid AND empresa_id=:company::uuid UNION SELECT moneda::text FROM administracion.documentos WHERE tenant_id=:tenant::uuid AND empresa_id=:company::uuid UNION SELECT configuracion->>'currency' FROM ventas_digitales.tiendas WHERE tenant_id=:tenant::uuid AND empresa_id=:company::uuid", **params)
        params['currencies'] = sorted({row[0] for row in currencies if row[0]})
        for index, prefix in enumerate(OPERATION_PREFIXES):
            params['op' + str(index)] = prefix + '%'
        snapshot = connection.run('SELECT txid_current_snapshot()::text,transaction_timestamp()::text')[0]
        lines, counts, size, total = [], {}, 0, 0
        for table in plan['tables']:
            name = identifier(table['schema']) + '.' + identifier(table['table'])
            fields = table['primary_key']
            if not fields:
                raise ValueError('No stable primary key')
            key = ','.join("'" + field + "',t." + identifier(field) for field in fields)
            order = ','.join('t.' + identifier(field) for field in fields)
            query = 'SELECT jsonb_build_object(' + key + ')::text,row_to_json(t)::text FROM ' + name + ' t WHERE (' + scope_for(table, plan) + ') ORDER BY ' + order + ' LIMIT 10001'
            rows = connection.run(query, **params)
            total += len(rows)
            if total > MAX_ROWS:
                raise ValueError('Snapshot requires a streamed export destination')
            counts[table['schema'] + '.' + table['table']] = len(rows)
            for source_key, record in rows:
                # Keep SQL numeric JSON exact; no parsing via Python float.
                metadata = json.dumps({'tenant_id': plan['tenant_id'], 'company_id': plan['company_id'], 'table': table['schema'] + '.' + table['table']}, separators=(',', ':'))
                line = metadata[:-1] + ',"key":' + source_key + ',"record":' + record + '}\n'
                size += len(line.encode())
                if size > MAX_BYTES:
                    raise ValueError('Snapshot requires a streamed export destination')
                lines.append(line)
        body = ''.join(lines)
        return {'status': 'succeeded', 'read_only': True, 'live_ready': False, 'jsonl': body,
                'manifest': {'format': 'salas-operational-source-snapshot-v1', 'tenant_id': plan['tenant_id'],
                             'company_id': plan['company_id'], 'domain': plan['domain'], 'plan_sha256': plan_hash,
                             'transaction_snapshot': snapshot[0], 'created_at': snapshot[1], 'rows': total,
                             'tables': counts, 'bytes': size, 'sha256': hashlib.sha256(body.encode()).hexdigest(),
                             'scope_complete': False, 'control_plane_external_references': plan['control_plane_external_references']}}
    finally:
        try:
            if begun:
                connection.run('ROLLBACK')
        finally:
            connection.close()
