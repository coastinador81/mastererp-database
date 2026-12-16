"""Offline staging encoder for a scoped operational snapshot; never connects to AWS/SQL.

Input JSONL envelopes: {tenant_id, company_id, table, key, record}.
The authorized exporter must resolve membership before producing each envelope.
Rows with tenant-only keys must not be gathered by an unscoped table scan.
This format preserves source rows; it is NOT a live repository schema or cutover.
"""
import argparse
from decimal import Decimal
import hashlib
import json
import os
from pathlib import Path
import re
from uuid import UUID

OPERATIONAL_SCHEMAS = frozenset({'ventas_digitales', 'catalogo', 'operaciones', 'administracion', 'organizacion', 'transporte', 'integraciones', 'auditoria'})
TABLE = re.compile(r'^[a-z][a-z0-9_]*\.[a-z][a-z0-9_]*$')
MAX_STAGED_ITEM_BYTES = 300 * 1024  # Conservative headroom below DynamoDB's 400KB item limit.


def typed(value):
    if value is None:
        return {'NULL': True}
    if isinstance(value, bool):
        return {'BOOL': value}
    if isinstance(value, (int, Decimal)):
        number = Decimal(value)
        if not number.is_finite():
            raise ValueError('Non-finite number')
        if number and (len(number.as_tuple().digits) > 38 or number.adjusted() < -130 or number.adjusted() > 125):
            raise ValueError('Number outside DynamoDB precision/range')
        return {'N': str(value)}
    if isinstance(value, str):
        return {'S': value}
    if isinstance(value, list):
        return {'L': [typed(item) for item in value]}
    if isinstance(value, dict) and all(isinstance(key, str) and key for key in value):
        return {'M': {key: typed(item) for key, item in sorted(value.items())}}
    raise ValueError('Unsupported snapshot value')


def canonical(value):
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(',', ':'))


def encode_snapshot(lines, tenant_id, company_id):
    tenant_id, company_id = str(UUID(tenant_id)), str(UUID(company_id))
    items, seen, counts = [], set(), {}
    for line_number, line in enumerate(lines, 1):
        try:
            envelope = json.loads(line, parse_float=Decimal, parse_int=Decimal,
                                  parse_constant=lambda _: (_ for _ in ()).throw(ValueError('Non-finite number')))
            if set(envelope) != {'tenant_id', 'company_id', 'table', 'key', 'record'}:
                raise ValueError('Unexpected envelope')
            if (envelope['tenant_id'], envelope['company_id']) != (tenant_id, company_id):
                raise ValueError('Snapshot crosses company scope')
            table, key, record = envelope['table'], envelope['key'], envelope['record']
            if not isinstance(table, str) or not TABLE.fullmatch(table) or (table.split('.')[0] not in OPERATIONAL_SCHEMAS and table != 'plataforma.idempotency_keys'):
                raise ValueError('Nonoperational table')
            if not isinstance(key, dict) or not key or not isinstance(record, dict) or not record:
                raise ValueError('Missing row or primary key')
            if any(field not in record or record[field] != value for field, value in key.items()):
                raise ValueError('Primary key differs from row')
            for field, expected in [('tenant_id', tenant_id), ('empresa_id', company_id), ('company_id', company_id)]:
                if field in record and record[field] != expected:
                    raise ValueError('Row crosses company scope')
            source_key = typed(key)
            digest = hashlib.sha256(canonical(source_key).encode()).hexdigest()
            identity = f'SNAPSHOT#{table}#{digest}'
            if identity in seen:
                raise ValueError('Duplicate source row')
            seen.add(identity)
            item = {'PK': {'S': f'TENANT#{tenant_id}#COMPANY#{company_id}'}, 'SK': {'S': identity},
                    'sourceTable': {'S': table}, 'sourceKey': source_key, 'record': typed(record),
                    'format': {'S': 'standard-snapshot-staging-v1'}}
            if len(canonical(item).encode()) > MAX_STAGED_ITEM_BYTES:
                raise ValueError('Row requires explicit large-object treatment')
            items.append(item)
            counts[table] = counts.get(table, 0) + 1
        except (ValueError, TypeError, KeyError, AttributeError):
            # No row contents or personal values in diagnostics.
            raise ValueError(f'Invalid scoped snapshot envelope at line {line_number}') from None
    if not items:
        raise ValueError('Empty snapshot is not a migration')
    items.sort(key=lambda item: item['SK']['S'])
    body = ''.join(canonical({'Item': item}) + '\n' for item in items)
    return body, {'format': 'standard-snapshot-staging-v1', 'tenant_id': tenant_id, 'company_id': company_id,
                  'items': len(items), 'tables': dict(sorted(counts.items())),
                  'sha256': hashlib.sha256(body.encode()).hexdigest(), 'live_ready': False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--input', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--tenant-id', required=True)
    parser.add_argument('--company-id', required=True)
    args = parser.parse_args()
    manifest_path = args.output.with_suffix(args.output.suffix + '.manifest.json')
    if args.output.exists() or manifest_path.exists():
        parser.error('Refusing to overwrite snapshot artifacts')
    with args.input.open(encoding='utf-8') as source:
        body, manifest = encode_snapshot(source, args.tenant_id, args.company_id)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with os.fdopen(os.open(args.output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'w', encoding='utf-8') as target:
        target.write(body)
    args.output.chmod(0o600)
    with os.fdopen(os.open(manifest_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'w', encoding='utf-8') as target:
        target.write(json.dumps(manifest, indent=2) + '\n')
    manifest_path.chmod(0o600)
    print(json.dumps({'items': manifest['items'], 'sha256': manifest['sha256'], 'live_ready': False}))


if __name__ == '__main__':
    main()
