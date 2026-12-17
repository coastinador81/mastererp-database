"""Guarded staging import: dry-run by default, conditional inserts, full reconciliation.
Never changes application bindings or overwrites operational records.
"""
import argparse
from decimal import Context, Decimal
import hashlib
import json
import os
from pathlib import Path
import time
import boto3
from prepare_standard_snapshot import encode_snapshot

ACCOUNT = '277352717693'
REGION = 'us-west-1'
STACK = 'mastererp-dev-salascorreia-standard-staging'
TABLE = 'mastererp-dev-salascorreia-staging-20261216-operations'
MARKER = 'MIGRATION#MANIFEST'


def canonical(value):
    if isinstance(value, dict):
        if set(value) == {'N'}:
            number = Decimal(value['N'])
            return {'N': '0' if number == 0 else format(number.normalize(Context(prec=40)), 'f')}
        return {key: canonical(item) for key, item in sorted(value.items())}
    if isinstance(value, list):
        return [canonical(item) for item in value]
    return value


def digest(value):
    return hashlib.sha256(json.dumps(canonical(value), sort_keys=True, separators=(',', ':'), ensure_ascii=False).encode()).hexdigest()


def key_of(item):
    return item['PK']['S'], item['SK']['S']


def load_snapshot(directory):
    source = (directory / 'source.jsonl').read_text()
    origin = json.loads((directory / 'source.manifest.json').read_text())
    manifest = json.loads((directory / 'staging.manifest.json').read_text())
    body = (directory / 'staging.jsonl').read_text()
    if (hashlib.sha256(source.encode()).hexdigest() != origin['sha256']
            or len(source.encode()) != origin['bytes'] or len(source.splitlines()) != origin['rows']):
        raise ValueError('Source integrity guard rejected')
    expected_body, expected_manifest = encode_snapshot(source.splitlines(), manifest['tenant_id'], manifest['company_id'])
    if body != expected_body or manifest != expected_manifest or manifest['items'] != origin['rows']:
        raise ValueError('Staging differs from exact source conversion')
    if (origin['tenant_id'], origin['company_id']) != (manifest['tenant_id'], manifest['company_id']):
        raise ValueError('Source scope guard rejected')
    items = [json.loads(line)['Item'] for line in body.splitlines()]
    return manifest, origin, items


def scan(client, table):
    result, start = [], None
    while True:
        args = {'TableName': table, 'ConsistentRead': True}
        if start:
            args['ExclusiveStartKey'] = start
        page = client.scan(**args)
        result.extend(page.get('Items', []))
        start = page.get('LastEvaluatedKey')
        if not start:
            return result


def compare(existing, expected, marker_key, snapshot_sha):
    desired = {key_of(item): item for item in expected}
    if len(desired) != len(expected):
        raise ValueError('Duplicate expected keys')
    found, marker = set(), None
    for item in existing:
        key = key_of(item)
        if key == marker_key:
            if item.get('snapshot_sha256', {}).get('S') != snapshot_sha:
                raise ValueError('Table belongs to a different snapshot')
            marker = item
            continue
        if key not in desired or digest(item) != digest(desired[key]):
            raise ValueError('Unexpected or conflicting staging data; no overwrite allowed')
        found.add(key)
    if existing and marker is None:
        raise ValueError('Unmarked table is not an import target')
    return [item for item in expected if key_of(item) not in found], marker


def import_items(client, table, manifest, origin, items, apply=False, progress=None):
    partition = f"TENANT#{manifest['tenant_id']}#COMPANY#{manifest['company_id']}"
    marker_key = (partition, MARKER)
    if any(item['PK']['S'] != partition or not item['SK']['S'].startswith('SNAPSHOT#') for item in items):
        raise ValueError('Partition scope guard rejected')
    missing, marker = compare(scan(client, table), items, marker_key, manifest['sha256'])
    if marker and marker.get('source_sha256', {}).get('S') != origin['sha256']:
        raise ValueError('Source snapshot differs from existing import')
    if not apply:
        return {'apply': False, 'expected': len(items), 'missing': len(missing), 'live_ready': False}
    if marker is None:
        client.put_item(TableName=table, Item={
            'PK': {'S': partition}, 'SK': {'S': MARKER},
            'snapshot_sha256': {'S': manifest['sha256']}, 'source_sha256': {'S': origin['sha256']},
            'status': {'S': 'IMPORTING'}, 'expected_items': {'N': str(len(items))}},
            ConditionExpression='attribute_not_exists(PK) AND attribute_not_exists(SK)')
    for offset in range(0, len(missing), 25):
        batch = missing[offset:offset + 25]
        token = hashlib.sha256((manifest['sha256'] + json.dumps([key_of(item) for item in batch])).encode()).hexdigest()[:32]
        client.transact_write_items(ClientRequestToken=token, TransactItems=[{'Put': {
            'TableName': table, 'Item': item, 'ConditionExpression': 'attribute_not_exists(PK) AND attribute_not_exists(SK)'}} for item in batch])
        if progress:
            progress(min(offset + len(batch), len(missing)), len(missing))
    remaining, marker = compare(scan(client, table), items, marker_key, manifest['sha256'])
    if remaining or marker is None:
        raise ValueError('Incomplete staging reconciliation')
    client.update_item(TableName=table, Key={'PK': {'S': partition}, 'SK': {'S': MARKER}},
                       UpdateExpression='SET #status=:verified', ConditionExpression='snapshot_sha256=:sha AND source_sha256=:source',
                       ExpressionAttributeNames={'#status': 'status'},
                       ExpressionAttributeValues={':verified': {'S': 'VERIFIED'}, ':sha': {'S': manifest['sha256']}, ':source': {'S': origin['sha256']}})
    return {'apply': True, 'reconciled': len(items), 'inserted': len(missing), 'live_ready': False,
            'snapshot_sha256': manifest['sha256'], 'source_sha256': origin['sha256']}


def validate_target(session, client, manifest):
    if session.client('sts').get_caller_identity()['Account'] != ACCOUNT:
        raise ValueError('AWS account guard rejected')
    resource = session.client('cloudformation').describe_stack_resource(StackName=STACK, LogicalResourceId='OperationalTable')['StackResourceDetail']
    if resource['PhysicalResourceId'] != TABLE:
        raise ValueError('CloudFormation ownership guard rejected')
    table = client.describe_table(TableName=TABLE)['Table']
    arn = table['TableArn']
    if (arn != f'arn:aws:dynamodb:{REGION}:{ACCOUNT}:table/{TABLE}' or table['TableStatus'] != 'ACTIVE'
            or not table.get('DeletionProtectionEnabled') or table.get('BillingModeSummary', {}).get('BillingMode') != 'PAY_PER_REQUEST'
            or table.get('SSEDescription', {}).get('Status') != 'ENABLED'
            or table['KeySchema'] != [{'AttributeName': 'PK', 'KeyType': 'HASH'}, {'AttributeName': 'SK', 'KeyType': 'RANGE'}]):
        raise ValueError('Dedicated staging table guard rejected')
    tags = {}
    start = None
    while True:
        args = {'ResourceArn': arn}
        if start:
            args['NextToken'] = start
        page = client.list_tags_of_resource(**args)
        tags.update({entry['Key']: entry['Value'] for entry in page['Tags']})
        start = page.get('NextToken')
        if not start:
            break
    required = {'TenantId': manifest['tenant_id'], 'CompanyId': manifest['company_id'],
                'Environment': 'dev', 'TrafficState': 'UNBOUND', 'Profile': 'STANDARD_SERVERLESS',
                'ResourceSet': 'salascorreia-staging-20261216'}
    if any(tags.get(key) != value for key, value in required.items()):
        raise ValueError('Staging ownership tags differ')
    if client.describe_continuous_backups(TableName=TABLE)['ContinuousBackupsDescription']['PointInTimeRecoveryDescription']['PointInTimeRecoveryStatus'] != 'ENABLED':
        raise ValueError('Point-in-time recovery is required before import')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--profile', required=True)
    parser.add_argument('--directory', type=Path, required=True)
    parser.add_argument('--expected-sha256', required=True)
    parser.add_argument('--apply', action='store_true')
    args = parser.parse_args()
    manifest, origin, items = load_snapshot(args.directory)
    if args.expected_sha256 != manifest['sha256']:
        parser.error('Staging SHA differs from reviewed snapshot')
    session = boto3.Session(profile_name=args.profile, region_name=REGION)
    client = session.client('dynamodb')
    validate_target(session, client, manifest)
    result = import_items(client, TABLE, manifest, origin, items, args.apply,
                          lambda count, total: print(json.dumps({'written_this_run': count, 'total_this_run': total}), flush=True))
    if args.apply:
        path = args.directory / f'import-report-{time.time_ns()}.json'
        with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'w') as target:
            target.write(json.dumps({**result, 'account': ACCOUNT, 'region': REGION, 'table': TABLE}, indent=2) + '\n')
    print(json.dumps(result))


if __name__ == '__main__':
    main()
